import Darwin
import Foundation

/// Real controller/store/process boundaries with a deliberately SIGTERM-resistant
/// fixture helper. No models, network, audio codec, device, GUI or personal data.
@main @MainActor struct VoiceTranscriptionLifecycleTests {
    private static var checks = 0
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw NSError(domain: "VoiceTranscriptionLifecycleTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private struct ChildReceipt: Codable {
        let pid: Int32
        let temporaryDirectory: String
        let ignoresTermination: Bool
    }

    static func main() async throws {
        // Executed through an owned script by the actual production service.
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--helper-fixture" {
            try helperFixture(control: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--unrelated-fixture" {
            unrelatedFixture()
            return
        }
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceLifecycle-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try await shutdown(root: root.appendingPathComponent("NewTranscript"), priorTranscript: false)
        try await shutdown(root: root.appendingPathComponent("PriorTranscript"), priorTranscript: true)
        try await staleStateRecovery(root: root.appendingPathComponent("Interrupted"))
        try await partialModelSetup(root: root.appendingPathComponent("PartialModels"))
        try await queuedModelSetup(root: root.appendingPathComponent("QueuedStatus"))
        try await statusShutdown(root: root.appendingPathComponent("StatusShutdown"))
        print("PASS: \(checks) voice shutdown, exact-child cancellation, cleanup, durable interrupted-state and partial-model checks")
    }

    private static func executable() -> URL {
        URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    }

    private static func unrelatedFixture() { Thread.sleep(forTimeInterval: 30) }

    private static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func helper(in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("FictionalSpeechHelper")
        let script = "#!/bin/sh\nexec \(quote(executable().path)) --helper-fixture \(quote(root.path))\n"
        try Data(script.utf8).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private static func emit(_ event: VoiceHelperEvent) throws {
        var bytes = try JSONEncoder().encode(event); bytes.append(10)
        try FileHandle.standardOutput.write(contentsOf: bytes)
    }

    private static func helperFixture(control: URL) throws {
        let request = try JSONDecoder().decode(VoiceHelperRequest.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let speakerReceipt = control.appendingPathComponent("speaker-models-ready")
        switch request.command {
        case "install":
            try Data("fictional setup only".utf8).write(to: speakerReceipt, options: .atomic)
            fallthrough
        case "status":
            // Install returns a status-shaped receipt, but is not another
            // status request. Count and delay only independently requested reads.
            if request.command == "status" {
                let countURL = control.appendingPathComponent("status-count")
                let count = (try? String(contentsOf: countURL, encoding: .utf8)).flatMap(Int.init) ?? 0
                try Data(String(count + 1).utf8).write(to: countURL, options: .atomic)
            }
            if request.command == "status" && FileManager.default.fileExists(atPath: control.appendingPathComponent("resist-status").path) {
                try parkCancellationResistant(control: control)
                return
            }
            let speakersReady = FileManager.default.fileExists(atPath: speakerReceipt.path)
            let delayed = control.appendingPathComponent("delay-next-status")
            if request.command == "status" && FileManager.default.fileExists(atPath: delayed.path) {
                try FileManager.default.removeItem(at: delayed)
                try Data("started".utf8).write(to: control.appendingPathComponent("status-started"), options: .atomic)
                let release = control.appendingPathComponent("release-status")
                let deadline = Date().addingTimeInterval(10)
                while !FileManager.default.fileExists(atPath: release.path) && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
            try emit(VoiceHelperEvent(kind: "status", availability: VoiceTranscriptionAvailability(
                helperAvailable: true, speechModelsReady: true,
                speakerModelsReady: speakersReady,
                supportsSpeakers: true, estimatedDownloadBytes: 21_599_417, installedBytes: 464_413_247)))
        case "transcribe":
            try parkCancellationResistant(control: control)
        default: exit(92)
        }
    }

    private static func parkCancellationResistant(control: URL) throws {
        // Install the ignored signal before admitting the child as running.
        // Its own deadline guarantees no indefinite orphan on a broken test.
        Darwin.signal(SIGTERM, SIG_IGN)
        let receipt = ChildReceipt(pid: getpid(), temporaryDirectory: ProcessInfo.processInfo.environment["TMPDIR"] ?? "",
                                   ignoresTermination: true)
        try JSONEncoder().encode(receipt).write(to: control.appendingPathComponent("child.json"), options: .atomic)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        exit(91)
    }

    private static func waitUntil(_ message: String, seconds: Double = 5, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        try expect(condition(), message)
    }

    private static func fixture(store: CaptureStore, root: URL, priorTranscript: Bool) async throws -> Capture {
        let source = root.appendingPathComponent("Fictional-audio.m4a")
        try Data("Opaque immutable recording; the fixture helper never decodes it".utf8).write(to: source)
        var metadata = VoiceCaptionMetadata(duration: 5, sources: [.macAudio])
        if priorTranscript {
            metadata.transcriptState = .ready
            metadata.transcript = "Original fictional transcript"
            metadata.editedTranscript = "Keep this manually corrected wording"
            metadata.segments = [VoiceTranscriptSegment(startTime: 0, endTime: 4, speaker: "Speaker 1",
                                                        text: metadata.transcript)]
            metadata.diarizationPerformed = true
        }
        return try await store.importVoiceCaption(source, metadata: metadata, title: "Fictional meeting",
            at: Date(timeIntervalSinceReferenceDate: 815_000_000.12345), timeZone: TimeZone(secondsFromGMT: 0)!,
            projectName: "Sample project")
    }

    private static func shutdown(root: URL, priorTranscript: Bool) async throws {
        let helperURL = try helper(in: root)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let capture = try await fixture(store: store, root: root, priorTranscript: priorTranscript)
        let original = try Data(contentsOf: store.managedURL(for: capture)!)
        let originalMetadata = capture.voiceMetadata!
        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        let unrelated = Process()
        unrelated.executableURL = executable(); unrelated.arguments = ["--unrelated-fixture"]
        unrelated.standardOutput = FileHandle.nullDevice; unrelated.standardError = FileHandle.nullDevice
        try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate(); unrelated.waitUntilExit() } }
        controller.transcribe(capture)
        try expect(controller.isBusy && capture.voiceMetadata?.transcriptState == .transcribing,
                   "Starting transcription immediately publishes its durable running state")
        let receiptURL = root.appendingPathComponent("child.json")
        var admittedChild: ChildReceipt?
        try await waitUntil("The real service launches its cancellation-resistant child") {
            guard let bytes = try? Data(contentsOf: receiptURL),
                  let value = try? JSONDecoder().decode(ChildReceipt.self, from: bytes) else { return false }
            admittedChild = value
            return true
        }
        let receipt = admittedChild!
        try expect(receipt.ignoresTermination && Darwin.kill(receipt.pid, 0) == 0, "The owned fixture process is live and ignores SIGTERM")
        try expect(URL(fileURLWithPath: receipt.temporaryDirectory).lastPathComponent.hasPrefix("DaBinVoiceJob-"),
                   "The child receives an isolated production job directory")
        let started = Date()
        await controller.shutdown()
        let elapsed = Date().timeIntervalSince(started)
        try expect(elapsed < 8.5, "Shutdown waits for bounded forced exit rather than leaving a worker running")
        errno = 0
        let childExists = Darwin.kill(receipt.pid, 0)
        let childErrno = errno
        try expect(childExists == -1 && childErrno == ESRCH, "The owned child has exited before shutdown returns")
        try expect(unrelated.isRunning, "Cancellation leaves another owned fixture process running")
        try expect(!FileManager.default.fileExists(atPath: receipt.temporaryDirectory), "Shutdown removes its exact temporary job directory")
        try expect(!controller.isBusy && controller.progress == nil && controller.errorMessage == nil,
                   "Cancelled controller settles to idle without a spurious failure")
        let expected: VoiceCaptionMetadata.TranscriptState = priorTranscript ? .ready : .notTranscribed
        try expect(capture.voiceMetadata?.transcriptState == expected, "Cancellation restores the prior usable transcript state")
        try expect(capture.voiceMetadata?.transcript == originalMetadata.transcript &&
                   capture.voiceMetadata?.editedTranscript == originalMetadata.editedTranscript &&
                   capture.voiceMetadata?.segments == originalMetadata.segments,
                   "Cancelling a new or replacement transcript preserves saved words, corrections and speaker segments")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == original, "Cancellation preserves original audio bytes")
        let reopened = try CaptureStore(root: store.root)
        let saved = reopened.captures.first { $0.id == capture.id }!
        try expect(saved.voiceMetadata == capture.voiceMetadata && saved.indexedText == originalMetadata.searchableText,
                   "Settled cancellation state and searchable corrections survive reopen")
        await controller.shutdown()
        await controller.refreshAvailability()
        try expect(controller.availability?.speechModelsReady == true, "Repeated shutdown is harmless and the real service can be reused")
        print("shutdown priorTranscript=\(priorTranscript) seconds=\(elapsed)")
    }

    private static func staleStateRecovery(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let empty = try await fixture(store: store, root: root, priorTranscript: false)
        let ready = try await fixture(store: store, root: root, priorTranscript: true)
        let original = try Data(contentsOf: store.managedURL(for: ready)!)
        var before: [UUID: VoiceCaptionMetadata] = [:]
        for capture in [empty, ready] {
            var value = capture.voiceMetadata!
            value.transcriptState = .transcribing
            try store.updateVoiceMetadata(value, for: capture)
            before[capture.id] = value
        }
        let ordinary = try store.capture(text: "An unrelated saved caption")[0]
        let ordinarySnapshot = CaptureSnapshot(ordinary)
        let reopened = try CaptureStore(root: store.root)
        for capture in [empty, ready] {
            let restored = reopened.captures.first { $0.id == capture.id }!
            let previous = before[capture.id]!
            let expected: VoiceCaptionMetadata.TranscriptState = capture.id == empty.id ? .notTranscribed : .ready
            try expect(restored.voiceMetadata?.transcriptState == expected, "Startup converts a stale running state into a retryable or retained transcript")
            try expect(!(restored.voiceMetadata?.transcriptionError?.isEmpty ?? true), "An interrupted transcription explains why it stopped")
            try expect(restored.voiceMetadata?.recordingID == previous.recordingID &&
                       restored.voiceMetadata?.transcript == previous.transcript &&
                       restored.voiceMetadata?.editedTranscript == previous.editedTranscript &&
                       restored.voiceMetadata?.segments == previous.segments && restored.capturedAt == capture.capturedAt,
                       "Startup repair preserves voice identity, meeting date and all authored/generated words")
        }
        let plain = reopened.captures.first { $0.id == ordinary.id }!
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try expect(try encoder.encode(CaptureSnapshot(plain)) == encoder.encode(ordinarySnapshot), "Startup voice repair leaves ordinary captures unchanged")
        let again = try CaptureStore(root: store.root)
        try expect(again.captures.first { $0.id == ready.id }?.voiceMetadata == reopened.captures.first { $0.id == ready.id }?.voiceMetadata,
                   "Interrupted-state repair is durably persisted and stable across another reopen")
        try expect(try Data(contentsOf: again.managedURL(for: again.captures.first { $0.id == ready.id }!)!) == original,
                   "Startup state repair leaves immutable audio untouched")
    }

    private static func partialModelSetup(root: URL) async throws {
        let helperURL = try helper(in: root)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        await controller.refreshAvailability()
        try expect(controller.availability?.speechModelsReady == true &&
                   controller.availability?.speakerModelsReady == false && controller.availability?.supportsSpeakers == true,
                   "A real helper response exposes partial speech-ready/speaker-missing availability")
        controller.installModels()
        try await waitUntil("Existing setup action can finish missing speaker models without replacing ASR") {
            !controller.isBusy && controller.availability?.speakerModelsReady == true
        }
        try expect(controller.errorMessage == nil, "Completing partial setup leaves no failure")
    }

    private static func queuedModelSetup(root: URL) async throws {
        let helperURL = try helper(in: root)
        try Data().write(to: root.appendingPathComponent("delay-next-status"))
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        let first = Task { await controller.refreshAvailability() }
        try await waitUntil("A real status child is held before publishing its stale partial-model result") {
            (try? Data(contentsOf: root.appendingPathComponent("status-started"))) == Data("started".utf8)
        }
        try expect(controller.isBusy, "Availability owns its helper lifecycle and participates in quit admission")
        let second = Task { await controller.refreshAvailability() }
        await Task.yield()
        controller.installModels()
        try expect(controller.activity == .installing, "An explicit setup action is admitted while its initial status is pending")
        // Keep status blocked long enough for an incorrectly concurrent install
        // to hit the production service's busy guard before releasing the fixture.
        try await Task.sleep(nanoseconds: 150_000_000)
        try expect(controller.activity == .installing && controller.errorMessage == nil,
                   "Setup waits for status instead of failing or being silently discarded")
        try Data("release".utf8).write(to: root.appendingPathComponent("release-status"), options: .atomic)
        await first.value; await second.value
        try await waitUntil("Queued setup publishes the newly installed speaker availability") {
            !controller.isBusy && controller.availability?.speakerModelsReady == true
        }
        try expect(controller.errorMessage == nil && controller.availability?.speechModelsReady == true,
                   "A stale pre-install response cannot overwrite the post-install ready state")
        let count = try String(contentsOf: root.appendingPathComponent("status-count"), encoding: .utf8)
        try expect(count == "2",
                   "Overlapping view refreshes coalesce; expected 2 actual status requests, got \(count)")
    }

    private static func statusShutdown(root: URL) async throws {
        let helperURL = try helper(in: root)
        try Data().write(to: root.appendingPathComponent("resist-status"))
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        let refresh = Task { await controller.refreshAvailability() }
        var child: ChildReceipt?
        try await waitUntil("The actual status child is live before shutdown") {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("child.json")),
                  let receipt = try? JSONDecoder().decode(ChildReceipt.self, from: data) else { return false }
            child = receipt
            return true
        }
        try expect(controller.isBusy, "A status-only operation keeps quit aware of its owned helper")
        let started = Date()
        await controller.shutdown()
        await refresh.value
        try expect(Date().timeIntervalSince(started) < 8.5, "Status-only shutdown also awaits bounded forced exit")
        errno = 0
        let status = Darwin.kill(child!.pid, 0), childErrno = errno
        try expect(status == -1 && childErrno == ESRCH, "Status helper is gone before shutdown finishes")
        try expect(!FileManager.default.fileExists(atPath: child!.temporaryDirectory), "Status shutdown clears its exact temporary directory")
        try expect(!controller.isBusy && controller.availability == nil,
                   "Cancelled status settles idle without publishing a false missing-model response")
    }
}
