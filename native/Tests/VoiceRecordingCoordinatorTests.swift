import AVFoundation
import Combine
import Foundation

/// Actual recovery -> recorder publication -> journalled archive import, using
/// only synthetic PCM in an owned temporary archive. No audio devices,
/// playback, model helper, personal preferences, GUI, network or personal archive.
/// The rejected setup probe fails before any device or permission request.
@main @MainActor struct VoiceRecordingCoordinatorTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "VoiceRecordingCoordinatorTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private struct Fixture {
        let receipt: VoicePendingSession
        let directory: URL
        let playback: Data
        let manifest: Data
        let files: [String: Data]
        let startDate: Date
        let duration: TimeInterval
    }

    static func main() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceCoordinator-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await recoveryAndSubscriberRace(root.appendingPathComponent("Normal"))
        try await permissionRecovery(root.appendingPathComponent("Access"))
        try await micOnlyRecovery(root.appendingPathComponent("MicOnly"))
        try await preparationIdentityBeforeDevices(root.appendingPathComponent("PreparationIdentity"))
        try await remembersRecordingChoices(root.appendingPathComponent("Preferences"))
        try await interruptedSaveAndRetry(root.appendingPathComponent("Retry"))
        try await commentDurability(root.appendingPathComponent("Comments"))
        try await liveTimestampReplay(root.appendingPathComponent("LiveReplay"))
        try await taskAndProjectDestinations(root.appendingPathComponent("Projects"))
        try emptySetupCleanup(root.appendingPathComponent("EmptySetups"))
        print("PASS: \(checks) voice coordinator recovery, subscriber race, retry, deduplication and project/task transaction assertions")
    }

    private static func coordinator(_ store: CaptureStore) -> VoiceRecordingCoordinator {
        let unavailableHelper = store.root.appendingPathComponent("Never-launch-a-helper")
        let transcription = VoiceTranscriptionController(store: store,
            service: VoiceTranscriptionService(helperURL: unavailableHelper),
            modelsDirectory: store.root.appendingPathComponent("UnusedModels"))
        let value = VoiceRecordingCoordinator(store: store, transcription: transcription)
        value.transcribeAfterSaving = false
        return value
    }

    private static func fixture(_ store: CaptureStore, title: String = "Fictional client review",
                                project: String? = "Acorn redesign", parent: Capture? = nil,
                                microphone: Bool = true, system: Bool = true) async throws -> Fixture {
        let pending = VoicePendingArchive(archiveRoot: store.root)
        var receipt = try pending.create(title: title, project: project,
            parentTaskID: parent?.id, includeMicrophone: microphone, includeSystemAudio: system)
        var configuration = VoiceAudioRecordingConfiguration()
        configuration.captureMicrophone = microphone
        configuration.captureSystemAudio = system
        let writer = try VoiceAudioFileWriter(parent: pending.directory(for: receipt.id), configuration: configuration)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12_000)!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][frame] = Float(0.1 * sin(2 * Double.pi * 440 * Double(frame) / 48_000))
        }
        let clock = VoiceAudioFileWriter.hostTime
        writer.begin(at: clock)
        if system { writer.append(buffer, source: .system, hostTime: clock) }
        if microphone { writer.append(buffer, source: .microphone, hostTime: clock) }
        writer.pause(at: clock + 0.25)
        let tracks = try await writer.finish(interruption: "Synthetic recording interruption")
        let recording = try await VoiceAudioFileWriter.mix(tracks)
        let start = ISO8601DateFormatter().date(from: "2026-11-08T23:59:58Z")!.addingTimeInterval(0.12345)
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: recording.manifestURL)) as! [String: Any]
        manifest["startDate"] = ISO8601DateFormatter().string(from: start)
        manifest["startTimeIntervalSinceReferenceDate"] = start.timeIntervalSinceReferenceDate
        manifest["timeZoneIdentifier"] = "UTC"
        let manifestBytes = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try manifestBytes.write(to: recording.manifestURL, options: .atomic)
        receipt.audioDirectoryName = recording.directoryURL.lastPathComponent
        try pending.save(receipt)
        let files = try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: recording.directoryURL,
            includingPropertiesForKeys: nil).map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        return Fixture(receipt: receipt, directory: recording.directoryURL, playback: try Data(contentsOf: recording.url),
                       manifest: manifestBytes, files: files, startDate: start, duration: recording.duration)
    }

    private static func settle(_ value: VoiceRecordingCoordinator) async throws {
        // Recorder.result's subscriber and recover's explicit continuation both
        // call saveRecording. Allow that actual race to finish before inspection.
        let deadline = Date().addingTimeInterval(3)
        while value.hasActiveSession && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        for _ in 0..<3 { await Task.yield() }
        try expect(!value.hasActiveSession && !value.isSaving, "Coordinator finishes its owned save transaction")
    }

    private static func recoveryAndSubscriberRace(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let pending = VoicePendingArchive(archiveRoot: store.root)
        let source = try await fixture(store)
        try expect(try pending.discover().map(\.id) == [source.receipt.id], "The actual engine's Voice-UUID directory is discoverable")
        let value = coordinator(store)
        var callbacks = 0, commits = 0
        var savedOwnerIDs: [UUID] = []
        var busyAtCommit = true
        value.onSaved = { [weak value] _ in
            callbacks += 1
            if let id = value?.currentSessionID { savedOwnerIDs.append(id) }
        }
        store.failureInjector = { stage in
            if stage == .beforeMetadataSave {
                commits += 1
                busyAtCommit = busyAtCommit && value.isSaving && value.hasActiveSession
            }
        }
        await value.recover(source.receipt)
        await value.stopAndSave()
        await value.retrySaving()
        try await settle(value)
        let firstOwnerID = value.currentSessionID
        try expect(firstOwnerID != nil && savedOwnerIDs == [firstOwnerID!],
                   "Recovery retains one admitted owner identity through publication, save and retry")
        try expect(store.captures.count == 1 && commits == 1 && callbacks == 1,
                   "Result publication plus explicit recover/stop/retry commits and announces exactly one caption")
        try expect(busyAtCommit, "Recovery never clears busy state while its result subscriber is committing")
        let capture = store.captures[0]
        try expect(value.savedCaptureID == capture.id && value.phase == .finished && value.errorMessage == nil,
                   "Successful import publishes one finished saved identity")
        try expect(capture.voiceMetadata?.recordingID == source.receipt.id && capture.voiceMetadata?.sources == [.macAudio, .microphone],
                   "Receipt identity and microphone selection reach durable voice metadata")
        try expect(capture.capturedAt == source.startDate && capture.captureDay == "2026-11-08" && capture.captureTimeZoneID == TimeZone(identifier: "UTC")!.identifier,
                   "Saving on a later day retains the meeting's start date and timezone")
        try expect(capture.projectName == "Acorn redesign" && capture.title == source.receipt.title,
                   "Recovery preserves the original project and title")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == source.playback, "Archive original exactly matches recovered M4A")
        try expect(!FileManager.default.fileExists(atPath: pending.directory(for: source.receipt.id).path),
                   "Temporary tracks are removed only after normal archive import succeeds")
        try expect(value.transcription.activity == .idle && !FileManager.default.fileExists(atPath: value.transcription.modelsDirectory.path),
                   "Recovery neither starts inference nor creates model files")

        // An older receipt may reappear after an interrupted cleanup. Restore
        // precisely that owned fixture and exercise the normal recovery flow.
        try FileManager.default.createDirectory(at: source.directory, withIntermediateDirectories: true)
        for (name, bytes) in source.files { try bytes.write(to: source.directory.appendingPathComponent(name)) }
        try pending.save(source.receipt)
        let replay = coordinator(store)
        await replay.recover(source.receipt)
        try await settle(replay)
        try expect(store.captures.count == 1 && replay.savedCaptureID == capture.id && commits == 1,
                   "Replayed recovery returns the existing receipt without another archive transaction")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == source.playback, "Replay cannot overwrite the saved original")

        let second = try await fixture(store, title: "A separate meeting", microphone: false)
        await value.recover(second.receipt)
        try await settle(value)
        try expect(value.currentSessionID != nil && value.currentSessionID != firstOwnerID
                   && savedOwnerIDs.last == value.currentSessionID,
                   "A different recovered recording has a fresh owner identity before its save callback")
        try expect(store.captures.count == 2 && value.savedCaptureID != capture.id && callbacks == 2,
                   "The same coordinator can recover a second meeting after the first finishes")
        let secondCapture = store.captures.first { $0.voiceMetadata?.recordingID == second.receipt.id }!
        try expect(secondCapture.voiceMetadata?.sources == [.macAudio], "Microphone-off metadata stays off after another recovery")
    }

    private actor SyntheticInput: VoiceSystemAudioInput {
        func start() {}
        func pause() {}
        func close() {}
    }

    private static func commentDurability(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        var writer: VoiceAudioFileWriter?
        let recorder = VoiceAudioRecorder(microphoneAccess: { fatalError("No devices in QA") },
            systemRoute: { _ in .audioTap }, makeSystemInput: { writer = $0; return SyntheticInput() })
        let session = VoiceRecordingCoordinator(store: store, transcription: coordinator(store).transcription, recorder: recorder)
        session.prepare(project: "Budget")
        session.selectSources(system: true, microphone: false)
        session.transcribeAfterSaving = false
        await session.start()
        guard let writer else { throw CocoaError(.coderValueNotFound) }
        let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!,
                                      frameCapacity: 4_800)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].initialize(repeating: 0, count: 4_800)
        writer.append(buffer, source: .system, hostTime: VoiceAudioFileWriter.hostTime)
        let draft = session.commentDraft
        draft.update("  \n", at: recorder.commentTime)
        try expect(draft.seconds == nil && !session.saveComment(), "Whitespace never starts or saves a timestamp")
        draft.update("First", at: recorder.commentTime)
        let first = draft.seconds
        draft.update("First point", at: 99)
        try expect(draft.seconds == first && session.saveComment() && !session.saveComment(),
                   "Comment submission is idempotent and typing holds the original audio offset")
        draft.update("Second point", at: recorder.commentTime)
        let second = draft.seconds
        writer.append(buffer, source: .system, hostTime: VoiceAudioFileWriter.hostTime)
        writer.fail(VoiceAudioRecorderError.systemDevice)
        let deadline = Date().addingTimeInterval(5)
        while session.savedCaptureID == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try await settle(session)
        let saved = try CaptureStore(root: root).captures.first?.voiceMetadata
        try expect(saved?.interruptionReason != nil && saved?.meeting?.notes.map(\.text) == ["First point", "Second point"]
                   && saved?.meeting?.notes.last?.seconds == second, "An interrupted session retains the last unfinished valid draft")

        let pending = VoicePendingArchive(archiveRoot: root)
        var receipt = try await fixture(store).receipt
        let comment = MeetingNote(text: "ביקורת תקציב", seconds: 0.1)
        receipt.memoComments = [comment]
        try pending.save(receipt)
        guard let recovered = try pending.discover().first else { throw CocoaError(.coderValueNotFound) }
        let replay = coordinator(store)
        await replay.recover(recovered)
        try await settle(replay)
        let restored = replay.savedCaptureID.flatMap { store.currentCapture(id: $0) }
        try expect(restored?.voiceMetadata?.memoComments == [comment]
                   && restored?.indexedText.trimmingCharacters(in: .whitespacesAndNewlines) == comment.text
                   && restored?.voiceMetadata?.meeting == nil, "A memo recovered after restart keeps searchable timestamped comments")
        try expect(!MeetingNote.validList([comment, comment]) && !MeetingNote.validList(
            (0..<33).map { MeetingNote(text: "Note \($0)", seconds: 0.1) }), "Duplicate IDs and over-limit lists are rejected")
    }

    private static func interruptedSaveAndRetry(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let pending = VoicePendingArchive(archiveRoot: store.root)
        let source = try await fixture(store)
        let value = coordinator(store)
        var callbacks = 0
        value.onSaved = { _ in callbacks += 1 }
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        await value.recover(source.receipt)
        try await settle(value)
        let interruptedOwnerID = value.currentSessionID
        try expect(store.captures.isEmpty && value.savedCaptureID == nil && callbacks == 0, "A failed metadata commit does not pretend the voice caption is saved")
        try expect(value.errorMessage?.contains("kept for recovery") == true, "The user can see that retryable audio was retained")
        try expect(value.statusText == "Recording ready to save", "A failed save never claims that its caption was saved")
        try expect(try Data(contentsOf: source.directory.appendingPathComponent("Recording.m4a")) == source.playback,
                   "A failed archive save retains exact playable audio")
        try expect(try Data(contentsOf: source.directory.appendingPathComponent("recording.json")) == source.manifest,
                   "A failed archive save retains the validated recovery manifest")
        try expect(try pending.discover().map(\.id) == [source.receipt.id], "Restart can discover a failed save")
        store.failureInjector = nil
        await value.retrySaving()
        try await settle(value)
        try expect(interruptedOwnerID != nil && value.currentSessionID == interruptedOwnerID,
                   "A failed import and its successful retry remain the same recording owner")
        try expect(store.captures.count == 1 && callbacks == 1 && value.errorMessage == nil,
                   "Retry commits once and clears the obsolete failure message")
        try expect(!FileManager.default.fileExists(atPath: source.directory.path), "Retry clears temporary audio only after its successful commit")
        let reopened = try CaptureStore(root: store.root)
        try expect(reopened.captures.count == 1 && reopened.captures[0].voiceMetadata?.recordingID == source.receipt.id,
                   "Successful retry survives reopening the real store")
    }

    private static func liveTimestampReplay(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let source = try await fixture(store)
        var metadata = VoiceCaptionMetadata(duration: source.duration, sources: [.macAudio, .microphone])
        metadata.recordingID = source.receipt.id
        // Model the exact transaction boundary of a live import that committed
        // before its pending receipt could be updated/removed. No device needed.
        let saved = try await store.importVoiceCaption(source.directory.appendingPathComponent("Recording.m4a"),
            metadata: metadata, title: source.receipt.title, at: source.startDate,
            timeZone: TimeZone(identifier: "UTC")!, projectName: source.receipt.projectName)
        try expect(saved.capturedAt == source.startDate && saved.capturedAt.timeIntervalSince1970.rounded(.towardZero) != saved.capturedAt.timeIntervalSince1970,
                   "Live-first import commits the deliberately fractional start date")
        let reopened = try CaptureStore(root: store.root)
        let value = coordinator(reopened)
        await value.recover(source.receipt)
        try await settle(value)
        try expect(value.errorMessage == nil && value.savedCaptureID == saved.id && reopened.captures.count == 1,
                   "Recovery after a live commit deduplicates using the exact fractional timestamp")
        try expect(reopened.captures[0].capturedAt == source.startDate,
                   "Cleanup recovery cannot truncate the meeting start time")
    }

    private static func preparationIdentityBeforeDevices(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let value = coordinator(store)
        let obstruction = root.appendingPathComponent("VoicePending")
        let sentinel = Data("Reject setup before any audio device is requested".utf8)
        try sentinel.write(to: obstruction)
        var preparingOwnerID: UUID?
        let observation = value.$phase.sink { [weak value] phase in
            if phase == .preparing { preparingOwnerID = value?.currentSessionID }
        }
        await value.start()
        observation.cancel()
        try expect(preparingOwnerID != nil && preparingOwnerID == value.currentSessionID,
                   "The recording owner exists before the preparing publication and never changes as setup fails")
        try expect(!value.hasActiveSession && value.recorder.result == nil
                   && value.recorder.recoverableDirectoryURL == nil && value.errorMessage != nil,
                   "Rejected setup starts no device recording and retains a visible setup error")
        try expect(try Data(contentsOf: obstruction) == sentinel,
                   "Rejected setup preserves the synthetic filesystem obstruction verbatim")
        value.prepare(project: nil)
        try expect(value.currentSessionID == nil,
                   "Explicitly preparing another recording releases the completed or rejected owner identity")
    }

    private static func permissionRecovery(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let recorder = VoiceAudioRecorder(microphoneAccess: { false }, systemRoute: { _ in .audioTap },
            makeSystemInput: { _ in throw VoiceAudioRecorderError.systemPermission })
        let controller = VoiceRecordingCoordinator(store: store, transcription: VoiceTranscriptionController(store: store),
                                                   recorder: recorder)
        controller.prepare(project: "Demo")
        await controller.start()
        try expect(controller.accessIssue == .microphone && !controller.hasActiveSession,
                   "Denied microphone explains the correct privacy control")
        controller.selectSources(system: true, microphone: false)
        try expect(controller.errorMessage == nil && controller.inputSummary == "Mac audio",
                   "A user can explicitly switch to Mac-only and retry")
        await controller.start()
        try expect(controller.accessIssue == .system && !controller.hasActiveSession && recorder.recoverableDirectoryURL == nil,
                   "Mac audio denial returns to setup instead of showing a phantom pending recording")
        controller.selectSources(system: false, microphone: true)
        controller.selectSources(system: false, microphone: false)
        try expect(controller.inputSummary == "Microphone" && controller.accessIssue == nil,
                   "Mic-only remains selected if asked to disable the last input")
        try expect(try FileManager.default.contentsOfDirectory(atPath: VoicePendingArchive(archiveRoot: store.root).root.path).isEmpty
                   && store.captures.isEmpty, "Permission changes leave no orphaned setup or caption")
    }

    private static func micOnlyRecovery(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let sample = try await fixture(store, system: false)
        let controller = coordinator(store)
        controller.refreshRecovery()
        guard let receipt = controller.recoverableSessions.first, receipt.id == sample.receipt.id else {
            throw VoiceAudioRecorderError.noAudio
        }
        await controller.recover(receipt)
        try await settle(controller)
        try expect(controller.savedCaptureID != nil && store.captures.first?.voiceMetadata?.sources == [.microphone],
                   "Recovered microphone-only clips never claim to contain Mac audio")
        var legacy = receipt
        legacy.includeSystemAudio = nil
        let bytes = try JSONEncoder().encode(legacy)
        let read = try JSONDecoder().decode(VoicePendingSession.self, from: bytes)
        try expect(read.includeSystemAudio == nil, "Older receipts without source flags remain readable")
    }

    private static func remembersRecordingChoices(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let obstruction = root.appendingPathComponent("VoicePending")
        try Data("Reject setup before requesting devices".utf8).write(to: obstruction)
        let suite = "DaBinVoiceOptionsQA." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let transcription = VoiceTranscriptionController(store: store)
        let recording = VoiceRecordingCoordinator(store: store, transcription: transcription, defaults: defaults)
        recording.meetingLanguage = .hebrew
        recording.includeMicrophone = false
        recording.automaticallyRecap = false
        recording.transcribeAfterSaving = false
        recording.title = "Private title stays with this session"
        await recording.start()
        try expect(recording.errorMessage != nil, "The options test never opens recording devices")
        let reopened = VoiceRecordingCoordinator(store: store, transcription: transcription, defaults: defaults)
        reopened.prepare(project: "Fictional project")
        try expect(!reopened.includeMicrophone && !reopened.automaticallyRecap && !reopened.transcribeAfterSaving,
                   "Audio and recap choices carry into the next app session")
        if #available(macOS 26, *) {
            try expect(reopened.meetingLanguage == .hebrew, "The selected language carries into the next session")
        }
        try expect(reopened.makeMeeting && reopened.title.isEmpty && reopened.projectName == "Fictional project",
                   "New meetings use the active project and do not carry forward a previous title")
    }

    private static func taskAndProjectDestinations(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let task = try store.capture(text: "Fictional deliverable")[0]
        try store.convertToTask(task)
        try store.setOrganization(task, pinned: false, projectName: "Task project")
        let attached = try await fixture(store, project: "Stale project selection", parent: task)
        let value = coordinator(store)
        await value.recover(attached.receipt)
        try await settle(value)
        let attachment = store.attachments(for: task).first!
        try expect(attachment.parentTaskID == task.id && attachment.projectName == task.projectName,
                   "A recovered task recording follows its actual parent task project")
        try expect(try Data(contentsOf: store.managedURL(for: attachment)!) == attached.playback,
                   "Task attachment retains the same immutable audio")

        let renamed = try await fixture(store, project: "Before rename")
        value.refreshRecovery()
        value.remapPendingProject(from: "Before rename", to: "After rename")
        let pending = VoicePendingArchive(archiveRoot: store.root)
        try expect(try pending.discover().first(where: { $0.id == renamed.receipt.id })?.projectName == "After rename",
                   "Project rename durably remaps a pending recording before recovery")
        await value.recover(renamed.receipt) // Deliberately stale UI receipt.
        try await settle(value)
        try expect(store.captures.first(where: { $0.voiceMetadata?.recordingID == renamed.receipt.id })?.projectName == "After rename",
                   "A stale recovery action cannot resurrect the old project")

        let removed = try await fixture(store, project: "Removed project")
        value.remapPendingProject(from: "Removed project", to: nil)
        await value.recover(removed.receipt)
        try await settle(value)
        let unfiled = store.captures.first { $0.voiceMetadata?.recordingID == removed.receipt.id }!
        try expect(unfiled.projectName == nil, "Removing a project saves its pending meeting to Unfiled without losing audio")

        let moving = try await fixture(store, project: "Copying project")
        var remappedDuringCopy = false
        store.failureInjector = { stage in
            if stage == .beforeCopy && !remappedDuringCopy {
                remappedDuringCopy = true
                value.remapPendingProject(from: "Copying project", to: "Moved during copy")
            }
        }
        await value.recover(moving.receipt)
        try await settle(value)
        store.failureInjector = nil
        try expect(remappedDuringCopy && store.captures.first(where: { $0.voiceMetadata?.recordingID == moving.receipt.id })?.projectName == "Moved during copy",
                   "A project remap during asynchronous import cannot be overwritten by the old destination receipt")

        let deferred = try await fixture(store, project: "Write failure project")
        value.refreshRecovery()
        let destination = pending.directory(for: deferred.receipt.id).appendingPathComponent("Destination.json")
        let destinationBytes = try Data(contentsOf: destination)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        value.remapPendingProject(from: "Write failure project", to: "Retained destination")
        try expect(value.errorMessage?.contains("could not be saved") == true,
                   "A pending destination write failure is visible")
        try expect(value.recoverableSessions.first(where: { $0.id == deferred.receipt.id })?.projectName == "Retained destination",
                   "A failed receipt write retains the new destination and recoverable session in memory")
        try expect(try Data(contentsOf: deferred.directory.appendingPathComponent("Recording.m4a")) == deferred.playback,
                   "Project-remap persistence failure does not alter audio")
        try FileManager.default.removeItem(at: destination)
        try destinationBytes.write(to: destination)
        await value.recover(deferred.receipt)
        try await settle(value)
        try expect(store.captures.first(where: { $0.voiceMetadata?.recordingID == deferred.receipt.id })?.projectName == "Retained destination",
                   "Retry uses the retained destination after a receipt write failure")
    }

    private static func emptySetupCleanup(_ root: URL) throws {
        let pending = VoicePendingArchive(archiveRoot: root)
        let empty = try pending.create(title: "Permission refused", project: nil, parentTaskID: nil, includeMicrophone: true)
        try expect(try pending.removeEmptySetup(empty), "A proven empty permission-denied setup is removed")
        try expect(!FileManager.default.fileExists(atPath: pending.directory(for: empty.id).path), "Empty cleanup cannot consume the pending discovery limit")
        let unknown = try pending.create(title: "Unknown content", project: nil, parentTaskID: nil, includeMicrophone: true)
        let unknownFile = pending.directory(for: unknown.id).appendingPathComponent("Keep-me.txt")
        let bytes = Data("Fictional unknown file, preserve exactly".utf8)
        try bytes.write(to: unknownFile)
        try expect(try !pending.removeEmptySetup(unknown), "Unknown setup content prevents deletion")
        try expect(try Data(contentsOf: unknownFile) == bytes, "Empty cleanup preserves unknown bytes")
        let audio = try pending.create(title: "Audio child", project: nil, parentTaskID: nil, includeMicrophone: true)
        let child = pending.directory(for: audio.id).appendingPathComponent("Voice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try expect(try !pending.removeEmptySetup(audio), "Even an empty engine child prevents setup deletion")
        try expect(FileManager.default.fileExists(atPath: child.path), "A recording child remains available for recovery")
    }
}
