import Foundation
import Darwin

/// One operation per process keeps models out of DaBin when not in use.
@main struct DaBinVoiceHelper {
    static func main() async {
        // Keep SDK diagnostics/prints off the JSON protocol pipe. The duplicate
        // retains the original pipe while ordinary stdout is redirected to stderr.
        let protocolOutput = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
        _ = dup2(STDERR_FILENO, STDOUT_FILENO)
        let writer = VoiceEventWriter(output: protocolOutput)
        let operation = Task {
            do {
                let input = try FileHandle.standardInput.readToEnd() ?? Data()
                guard input.count <= 32_768 else { throw VoiceTranscriptionFailure(code: "invalid_request", message: "The voice request is too large.") }
                let request = try JSONDecoder().decode(VoiceHelperRequest.self, from: input)
                guard request.version == 1, request.modelDirectory.hasPrefix("/") else {
                    throw VoiceTranscriptionFailure(code: "invalid_request", message: "A supported local voice request is required.")
                }
                VoiceModelStorage.configure(allowDownloads: request.command == "install")
                let directory = URL(fileURLWithPath: request.modelDirectory, isDirectory: true)
                switch request.command {
                case "status": writer.emit(VoiceHelperEvent(kind: "status", availability: VoiceModelStorage.status(directory)))
                case "install":
                    try await VoiceModelStorage.install(directory, speakers: request.detectSpeakers, emit: { writer.emit($0) })
                    writer.emit(VoiceHelperEvent(kind: "status", availability: VoiceModelStorage.status(directory)))
                case "transcribe":
                    let result = try await VoiceInference.transcribe(request, emit: { writer.emit($0) })
                    writer.emit(VoiceHelperEvent(kind: "result", result: result))
                default: throw VoiceTranscriptionFailure(code: "invalid_command", message: "Unknown local voice operation.")
                }
                return Int32(0)
            } catch is CancellationError {
                writer.emit(VoiceHelperEvent(kind: "error", failure: VoiceTranscriptionFailure(code: "cancelled", message: "Local transcription was cancelled. Your recording is still saved.")))
                return Int32(2)
            } catch {
                let failure = (error as? VoiceTranscriptionFailure) ?? VoiceTranscriptionFailure(code: "local_processing_failed",
                    message: "Local speech processing could not finish: " + error.localizedDescription)
                writer.emit(VoiceHelperEvent(kind: "error", failure: failure)); return Int32(1)
            }
        }
        signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
        let signals = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .utility))
            source.setEventHandler { operation.cancel() }; source.resume(); return source
        }
        let code = await operation.value
        signals.forEach { $0.cancel() }
        exit(code)
    }
}

final class VoiceEventWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let output: FileHandle
    private var lastProgressTime: TimeInterval = 0
    private var lastProgressPhase: String?
    init(output: FileHandle) { self.output = output }
    func emit(_ event: VoiceHelperEvent) {
        lock.lock(); defer { lock.unlock() }
        if let progress = event.progress {
            let now = ProcessInfo.processInfo.systemUptime
            if progress.phase == lastProgressPhase, now - lastProgressTime < 0.1, progress.fraction != 1 { return }
            lastProgressTime = now; lastProgressPhase = progress.phase
        }
        guard var data = try? JSONEncoder().encode(event) else { return }
        data.append(10)
        try? output.write(contentsOf: data)
    }
}
