import Foundation
import Darwin

/// Serializes expensive work outside the UI process. No microphone or network
/// access occurs here; only the explicit install command enables helper downloads.
actor VoiceTranscriptionService {
    private let helperURL: URL?
    private var running: VoiceHelperProcess?

    init(helperURL: URL? = nil) {
        self.helperURL = helperURL ?? Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/DaBinVoiceHelper")
    }

    func availability(modelsAt directory: URL) async -> VoiceTranscriptionAvailability {
        guard let helperURL, FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            return VoiceTranscriptionAvailability(helperAvailable: false, speechModelsReady: false,
                speakerModelsReady: false, supportsSpeakers: Self.supportsSpeakers,
                message: "The local speech helper is not installed in this build.")
        }
        do {
            let event = try await execute(VoiceHelperRequest(command: "status", modelDirectory: directory.path),
                                          progress: { _ in }, timeout: 20)
            guard let status = event.availability else { throw Self.invalidResponse }
            return status
        } catch {
            return VoiceTranscriptionAvailability(helperAvailable: true, speechModelsReady: false,
                speakerModelsReady: false, supportsSpeakers: Self.supportsSpeakers,
                message: error.localizedDescription)
        }
    }

    func installModels(at directory: URL, includeSpeakers: Bool,
                       progress: @escaping @Sendable (VoiceTranscriptionProgress) -> Void = { _ in }) async throws {
        _ = try await execute(VoiceHelperRequest(command: "install", modelDirectory: directory.path,
            detectSpeakers: includeSpeakers), progress: progress, timeout: 3_600)
    }

    func transcribe(audioURL: URL, modelsAt directory: URL, detectSpeakers: Bool,
                    progress: @escaping @Sendable (VoiceTranscriptionProgress) -> Void = { _ in }) async throws -> VoiceTranscriptionResult {
        guard audioURL.isFileURL, directory.isFileURL else {
            throw VoiceTranscriptionFailure(code: "invalid_path", message: "Choose a saved local recording.")
        }
        let event = try await execute(VoiceHelperRequest(command: "transcribe", modelDirectory: directory.path,
            audioPath: audioURL.path, detectSpeakers: detectSpeakers), progress: progress, timeout: 7_200)
        guard let result = event.result else { throw Self.invalidResponse }
        guard result.duration.isFinite, result.duration >= 0, result.language == "en",
              result.segments.allSatisfy({ $0.startTime.isFinite && $0.endTime.isFinite
                  && $0.startTime >= 0 && $0.endTime >= $0.startTime && $0.endTime <= result.duration + 1 }) else {
            throw Self.invalidResponse
        }
        return result
    }

    func cancel() { running?.cancel() }

    private static var supportsSpeakers: Bool {
        if #available(macOS 15, *) { return true }; return false
    }
    private static var invalidResponse: VoiceTranscriptionFailure {
        VoiceTranscriptionFailure(code: "invalid_response", message: "The local speech helper returned an invalid result. Your recording is still saved.")
    }

    private func execute(_ request: VoiceHelperRequest,
                         progress: @escaping @Sendable (VoiceTranscriptionProgress) -> Void,
                         timeout: TimeInterval) async throws -> VoiceHelperEvent {
        guard running == nil else { throw VoiceTranscriptionFailure(code: "busy", message: "Another local speech operation is still running.") }
        guard let helperURL, FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw VoiceTranscriptionFailure(code: "helper_missing", message: "The local speech helper is missing from this build.")
        }
        let job = VoiceHelperProcess(); running = job
        defer { running = nil }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await Task.detached(priority: .utility) {
                try job.run(helper: helperURL, request: request, progress: progress, timeout: timeout)
            }.value
        } onCancel: { job.cancel() }
    }
}

/// Blocking pipe IO lives on a utility task. A lock handles cancellation before,
/// during and after launch; only this exact child PID can ever be terminated.
private final class VoiceHelperProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; let process = child; lock.unlock()
        guard let process, process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self, weak process] in
            guard let self, let process else { return }
            self.lock.lock(); let current = self.child === process; self.lock.unlock()
            if current && process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
        }
    }

    func run(helper: URL, request: VoiceHelperRequest,
             progress: @escaping @Sendable (VoiceTranscriptionProgress) -> Void,
             timeout: TimeInterval) throws -> VoiceHelperEvent {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("DaBinVoiceJob-" + UUID().uuidString)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = helper; process.standardInput = input; process.standardOutput = output
        // SDK diagnostics can include local filenames; don't retain them in logs.
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        for key in ["HF_TOKEN", "HUGGING_FACE_HUB_TOKEN", "HUGGINGFACEHUB_API_TOKEN", "REGISTRY_URL", "MODEL_REGISTRY_URL"] { environment.removeValue(forKey: key) }
        environment["TMPDIR"] = temporary.path + "/"; environment["OS_ACTIVITY_MODE"] = "disable"
        process.environment = environment
        lock.lock()
        guard !cancelled else { lock.unlock(); throw CancellationError() }
        child = process
        do { try process.run() } catch { child = nil; lock.unlock(); throw error }
        lock.unlock()
        defer {
            if process.isRunning { cancel(); process.waitUntilExit() }
            lock.lock(); child = nil; lock.unlock()
        }
        let watchdog = DispatchWorkItem { [weak self] in self?.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try input.fileHandleForWriting.close()
        var pending = Data(), final: VoiceHelperEvent?, received = 0
        while let chunk = try output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
            received += chunk.count
            guard received <= 32 * 1024 * 1024 else { cancel(); throw VoiceTranscriptionFailure(code: "output_limit", message: "The local transcript exceeded the supported size. Your recording is still saved.") }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                let line = pending.prefix(upTo: newline); pending.removeSubrange(...newline)
                guard !line.isEmpty else { continue }
                let event = try JSONDecoder().decode(VoiceHelperEvent.self, from: line)
                guard event.version == 1 else { throw VoiceTranscriptionFailure(code: "protocol_version", message: "The speech helper version does not match this app.") }
                if let update = event.progress { progress(update) }
                if event.kind == "result" || event.kind == "status" || event.kind == "error" { final = event }
            }
        }
        process.waitUntilExit()
        lock.lock(); let wasCancelled = cancelled; lock.unlock()
        if wasCancelled { throw CancellationError() }
        if let failure = final?.failure { throw failure }
        guard process.terminationStatus == 0, pending.isEmpty, let final else {
            throw VoiceTranscriptionFailure(code: "helper_failed", message: "Local transcription stopped before it finished. Your recording is still saved; you can retry.")
        }
        return final
    }
}
