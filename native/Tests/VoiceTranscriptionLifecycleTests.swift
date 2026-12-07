import Darwin
import Combine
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
        try await missingOriginalFeedback(root: root.appendingPathComponent("MissingOriginal"))
        try await shutdown(root: root.appendingPathComponent("NewTranscript"), priorTranscript: false)
        try await shutdown(root: root.appendingPathComponent("PriorTranscript"), priorTranscript: true)
        try await staleStateRecovery(root: root.appendingPathComponent("Interrupted"))
        try await partialModelSetup(root: root.appendingPathComponent("PartialModels"))
        try await queuedModelSetup(root: root.appendingPathComponent("QueuedStatus"))
        try await statusShutdown(root: root.appendingPathComponent("StatusShutdown"))
        try await queuedStatusShutdown(root: root.appendingPathComponent("QueuedStatusShutdown"))
        try await reentrantCompletion(root: root.appendingPathComponent("InstallCompletion"), oldTranscription: false)
        try await reentrantCompletion(root: root.appendingPathComponent("TranscriptCompletion"), oldTranscription: true)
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
        guard let identity = controller.transcribe(capture) else {
            throw NSError(domain: "VoiceTranscriptionLifecycleTests", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The synthetic transcription was not admitted"])
        }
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
        try expect(controller.activeWork == [identity] && identity.kind == .transcribing(capture.id),
                   "The live transcription exposes its exact capture and helper generation")
        let emptyAdmission = await controller.shutdown(allowing: [])
        let wrongIdentity = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .transcribing(capture.id))
        let wrongAdmission = await controller.shutdown(allowing: [wrongIdentity])
        try expect(!emptyAdmission && !wrongAdmission && controller.activeWork == [identity]
                   && controller.isBusy && Darwin.kill(receipt.pid, 0) == 0,
                   "Empty or same-capture wrong-generation admission refuses cancellation of a real transcription child")
        let started = Date()
        let shutdownCompleted = await controller.shutdown(allowing: [identity])
        let elapsed = Date().timeIntervalSince(started)
        try expect(shutdownCompleted && controller.activeWork.isEmpty,
                   "Exact generation admission awaits the real transcription controller's cleanup")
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
        if !priorTranscript {
            try FileManager.default.removeItem(at: receiptURL)
            guard let retry = controller.transcribe(capture) else {
                throw NSError(domain: "VoiceTranscriptionLifecycleTests", code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "The same-capture retry was not admitted"])
            }
            try expect(retry != identity && retry.kind == identity.kind,
                       "Retrying the same capture allocates a different helper generation")
            var retryChild: ChildReceipt?
            try await waitUntil("A real new child is active for the same-capture retry") {
                guard let data = try? Data(contentsOf: receiptURL),
                      let value = try? JSONDecoder().decode(ChildReceipt.self, from: data) else { return false }
                retryChild = value
                return true
            }
            let refused = await controller.shutdown(allowing: [identity])
            try expect(!refused && controller.activeWork == [retry]
                       && Darwin.kill(retryChild!.pid, 0) == 0,
                       "An old generation cannot cancel the real helper for a later retry of the same capture")
            let retryStarted = Date()
            let retryCompleted = await controller.shutdown(allowing: [retry])
            try expect(retryCompleted && Date().timeIntervalSince(retryStarted) < 8.5
                       && controller.activeWork.isEmpty && !controller.isBusy,
                       "The retry's exact generation still supports bounded owned cleanup")
            errno = 0
            let retryExists = Darwin.kill(retryChild!.pid, 0), retryErrno = errno
            try expect(retryExists == -1 && retryErrno == ESRCH
                       && !FileManager.default.fileExists(atPath: retryChild!.temporaryDirectory),
                       "The retried helper and its exact temporary directory are gone before strict shutdown returns")
            try expect(try Data(contentsOf: store.managedURL(for: capture)!) == original
                       && capture.voiceMetadata?.transcriptState == .notTranscribed,
                       "Refusal and exact retry cleanup preserve the retained audio and retryable metadata")
        }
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

    private static func missingOriginalFeedback(root: URL) async throws {
        let helperURL = try helper(in: root)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let capture = try await fixture(store: store, root: root, priorTranscript: true)
        let other = try await fixture(store: store, root: root, priorTranscript: false)
        guard let originalURL = store.managedURL(for: capture) else {
            throw NSError(domain: "VoiceTranscriptionLifecycleTests", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "Expected the fixture's retained recording"])
        }
        let originalAudio = try Data(contentsOf: originalURL)
        let metadata = capture.voiceMetadata
        try FileManager.default.removeItem(at: originalURL)

        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        await controller.refreshAvailability()
        try expect(controller.availability?.speechModelsReady == true, "Speech setup does not explain this unavailable original")
        try expect(controller.transcribe(capture) == nil && controller.activeWork.isEmpty && !controller.isBusy,
                   "A missing original does not start a transcription helper")
        try expect(controller.hasUnavailableOriginal(for: capture) && !controller.hasUnavailableOriginal(for: other),
                   "Only the caption whose recording is unavailable shows recovery guidance")
        try expect(controller.errorMessage == nil, "Model Settings does not report a caption's unavailable original")
        let reopened = try CaptureStore(root: store.root)
        try expect(capture.voiceMetadata == metadata && reopened.captures.first { $0.id == capture.id }?.voiceMetadata == metadata,
                   "Unavailable audio leaves the original transcript, edits and speaker labels intact")

        try originalAudio.write(to: originalURL, options: .withoutOverwriting)
        try expect(controller.transcribe(capture) != nil && !controller.hasUnavailableOriginal(for: capture),
                   "Restoring the retained recording clears its error when retrying")
        await controller.shutdown()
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
        let coexisting = controller.activeWork
        let installationOnly = Set(coexisting.filter { $0.kind == .installing })
        try expect(coexisting.count == 2 && installationOnly.count == 1
                   && coexisting.contains(where: { $0.kind == .availability }),
                   "Queued installation retains distinct identities for its job and the live availability request")
        let partialAdmission = await controller.shutdown(allowing: installationOnly)
        try expect(!partialAdmission && controller.activeWork == coexisting && controller.activity == .installing,
                   "Omitting the real availability request refuses shutdown without partially cancelling installation")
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
        let statusWork = controller.activeWork
        try expect(statusWork.count == 1 && statusWork.first?.kind == .availability,
                   "Status-only work exposes a distinct availability generation")
        let emptyAdmission = await controller.shutdown(allowing: [])
        let wrongAdmission = await controller.shutdown(allowing: [.init(id: UUID(), kind: .availability)])
        try expect(!emptyAdmission && !wrongAdmission && controller.activeWork == statusWork
                   && Darwin.kill(child!.pid, 0) == 0,
                   "Empty or wrong admission cannot cancel a real status helper")
        let started = Date()
        let completed = await controller.shutdown(allowing: statusWork)
        await refresh.value
        try expect(completed && controller.activeWork.isEmpty,
                   "The admitted status identity is retired only after its cleanup finishes")
        try expect(Date().timeIntervalSince(started) < 8.5, "Status-only shutdown also awaits bounded forced exit")
        errno = 0
        let status = Darwin.kill(child!.pid, 0), childErrno = errno
        try expect(status == -1 && childErrno == ESRCH, "Status helper is gone before shutdown finishes")
        try expect(!FileManager.default.fileExists(atPath: child!.temporaryDirectory), "Status shutdown clears its exact temporary directory")
        try expect(!controller.isBusy && controller.availability == nil,
                   "Cancelled status settles idle without publishing a false missing-model response")
    }

    private static func reentrantCompletion(root: URL, oldTranscription: Bool) async throws {
        let helperURL = try helper(in: root)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let capture = try await fixture(store: store, root: root, priorTranscript: false)
        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        let delayed = root.appendingPathComponent("delay-next-status")
        let started = root.appendingPathComponent("status-started")
        let release = root.appendingPathComponent("release-status")
        let child = root.appendingPathComponent("child.json")
        if oldTranscription { _ = controller.transcribe(capture) }
        else {
            try Data().write(to: delayed)
            controller.installModels()
        }
        let oldAdmission = controller.activeWork
        try expect(oldAdmission.count == 1, "The completion fixture admits one exact original helper owner")
        try await waitUntil("The original helper is suspended before its completion publication") {
            FileManager.default.fileExists(atPath: oldTranscription ? child.path : started.path)
        }
        var completionRequests = 0
        var replacement: VoiceTranscriptionController.WorkIdentity?
        var observerError: Error?
        func startReplacementIfIdle() {
            guard controller.activity == .idle, replacement == nil else { return }
            if oldTranscription {
                do { try Data().write(to: delayed) } catch { observerError = error; return }
                controller.installModels()
                replacement = controller.activeWork.first { $0.kind == .installing }
            } else { replacement = controller.transcribe(capture) }
        }
        let observation = controller.$progress.dropFirst().sink { value in
            guard value == nil, completionRequests == 0 else { return }
            completionRequests += 1
            // Former cleanup published idle before this nil, admitting a new
            // job synchronously and then erasing its handles. Correct cleanup
            // keeps the old activity busy until its final idle publication.
            startReplacementIfIdle()
        }
        defer {
            observation.cancel()
            controller.cancel()
            try? Data().write(to: release, options: .atomic)
        }
        if oldTranscription { _ = await controller.shutdown(allowing: oldAdmission) }
        else { try Data().write(to: release, options: .atomic) }
        try await waitUntil("Original completion reaches its synchronous observer") { completionRequests == 1 }
        if let observerError { throw observerError }
        // @Published emits in willSet. If the observer correctly still saw
        // busy storage, honor its request now that the final idle write settled.
        startReplacementIfIdle()
        if let observerError { throw observerError }
        guard let replacement else {
            throw NSError(domain: "VoiceTranscriptionLifecycleTests", code: -3,
                userInfo: [NSLocalizedDescriptionKey: "The completion observer's new work was not admitted"])
        }
        try await waitUntil("The replacement helper starts while preserving its new identity") {
            oldTranscription ? FileManager.default.fileExists(atPath: started.path)
                : FileManager.default.fileExists(atPath: child.path)
        }
        try expect(controller.isBusy && controller.activeWork == [replacement]
                   && !oldAdmission.contains(replacement),
                   "Old completion cannot erase the job handle or exact identity of observer-requested new work")
        let refused = await controller.shutdown(allowing: oldAdmission)
        try expect(!refused && controller.isBusy && controller.activeWork == [replacement],
                   "The original helper admission cannot cancel the new owner requested at completion")
        let completed = await controller.shutdown(allowing: [replacement])
        try expect(completed && controller.activeWork.isEmpty && !controller.isBusy,
                   "The retained replacement handle still permits exact owned cleanup")
    }

    private static func queuedStatusShutdown(root: URL) async throws {
        let helperURL = try helper(in: root)
        try Data().write(to: root.appendingPathComponent("resist-status"))
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let controller = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: helperURL), modelsDirectory: root.appendingPathComponent("Models"))
        let refresh = Task { await controller.refreshAvailability() }
        var child: ChildReceipt?
        try await waitUntil("The queued-shutdown status child is live") {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("child.json")),
                  let value = try? JSONDecoder().decode(ChildReceipt.self, from: data) else { return false }
            child = value
            return true
        }
        controller.installModels()
        let admitted = controller.activeWork
        try expect(admitted.count == 2 && admitted.contains(where: { $0.kind == .availability })
                   && admitted.contains(where: { $0.kind == .installing }),
                   "Exact queued shutdown admits both status and installation tasks")
        let started = Date()
        let completed = await controller.shutdown(allowing: admitted)
        await refresh.value
        try expect(completed && Date().timeIntervalSince(started) < 8.5
                   && controller.activeWork.isEmpty && !controller.isBusy,
                   "Exact simultaneous admission cancels and awaits both owned tasks within the existing cleanup bound")
        errno = 0
        let exists = Darwin.kill(child!.pid, 0), childErrno = errno
        try expect(exists == -1 && childErrno == ESRCH
                   && !FileManager.default.fileExists(atPath: child!.temporaryDirectory),
                   "Simultaneous shutdown removes its real status child and private process directory")
        try expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("speaker-models-ready").path),
                   "A cancelled queued installation never starts its fixture model-setup operation")
    }
}
