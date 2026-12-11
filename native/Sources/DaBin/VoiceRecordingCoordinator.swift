import Combine
import Foundation

/// Both recording surfaces edit one draft. Typing only invalidates the composer.
@MainActor final class RecordingCommentDraft: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var seconds: TimeInterval?
    @Published var error: String?

    func update(_ value: String, at time: @autoclosure () -> TimeInterval) {
        error = nil
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { seconds = nil }
        else if seconds == nil { seconds = time() }
        text = value
    }

    func reset() { update("", at: 0) }
}

/// Owns the recording-to-caption transaction. Navigation never owns a recording:
/// hiding a panel is harmless, and a completed/interrupted session saves once.
@MainActor final class VoiceRecordingCoordinator: ObservableObject {
    let recorder: VoiceAudioRecorder
    let transcription: VoiceTranscriptionController
    @Published private(set) var phase: VoiceAudioRecorder.State = .idle
    @Published var title = ""
    @Published var includeMicrophone = true
    @Published var includeSystemAudio = true
    @Published private(set) var accessIssue: AccessIssue?
    @Published private(set) var audioCheckResult: String?
    @Published private(set) var checkingAudio = false
    private var checkRecorder: VoiceAudioRecorder?
    enum AccessIssue { case microphone, system }

    var inputSummary: String {
        if !includeSystemAudio { return includeMicrophone ? "Microphone" : "Choose audio sources" }
        return includeMicrophone ? "Mac audio + microphone" : "Mac audio"
    }
    private var configuration: VoiceAudioRecordingConfiguration {
        VoiceAudioRecordingConfiguration(captureSystemAudio: includeSystemAudio, captureMicrophone: includeMicrophone)
    }
    func selectSources(system: Bool, microphone: Bool) {
        guard !hasActiveSession, system || microphone else { return }
        includeMicrophone = microphone
        includeSystemAudio = system
        if accessIssue != nil { errorMessage = nil; accessIssue = nil }
        audioCheckResult = nil
    }
    @Published var transcribeAfterSaving = true
    @Published var makeMeeting = true
    @Published var meetingLanguage: MeetingLanguage = .english
    @Published var automaticallyRecap = true
    @Published var useProjectContext = true
    @Published var contextBrief = ""
    @Published private(set) var meetingNotes: [MeetingNote] = []
    let commentDraft = RecordingCommentDraft()
    @Published private(set) var projectName: String?
    @Published private(set) var parentTaskID: UUID?
    @Published private(set) var isSaving = false
    @Published private(set) var savedCaptureID: UUID?
    @Published private(set) var errorMessage: String?
    @Published private(set) var recoverableSessions: [VoicePendingSession] = []
    var onSaved: ((Capture) -> Void)?
    private let store: CaptureStore
    private let defaults: UserDefaults?
    private static let preferencesKey = "DaBin.VoiceRecording.options"
    private let pending: VoicePendingArchive
    private var session: VoicePendingSession?
    private var sessionGeneration: UUID?
    private(set) var automaticTranscriptionReceipt: VoiceAutomaticTranscriptionReceipt?
    private var subscriptions = Set<AnyCancellable>()
    private var savingDirectory: URL?
    // A failed receipt write must not undo a project move in this running app.
    // Originals remain untouched; the visible error asks the user to retry.
    private var remappedSessions: [UUID: VoicePendingSession] = [:]

    private struct Preferences: Codable {
        let includeMicrophone: Bool
        let includeSystemAudio: Bool?
        let transcribeAfterSaving: Bool
        let language: MeetingLanguage
        let automaticallyRecap: Bool
        let useProjectContext: Bool?
    }

    init(store: CaptureStore, transcription: VoiceTranscriptionController, recorder: VoiceAudioRecorder? = nil,
         defaults: UserDefaults? = nil) {
        self.store = store; self.transcription = transcription
        self.defaults = defaults
        self.recorder = recorder ?? VoiceAudioRecorder()
        pending = VoicePendingArchive(archiveRoot: store.root)
        restoreRecordingPreferences()
        self.recorder.$state.removeDuplicates().sink { [weak self] value in
            self?.phase = value
        }.store(in: &subscriptions)
        self.recorder.$result.compactMap { $0 }.sink { [weak self] result in
            Task { @MainActor [weak self] in await self?.saveRecording(result) }
        }.store(in: &subscriptions)
    }

    var isRecording: Bool { phase == .recording }
    var isPaused: Bool { phase == .paused }
    /// Stable owner identity lets a suspended disposal attempt distinguish a
    /// newly started recording without exposing its mutable pending receipt.
    var currentSessionID: UUID? { sessionGeneration }
    var hasActiveSession: Bool { checkingAudio || [.preparing, .recording, .paused, .stopping].contains(phase) || isSaving }
    var showsRecorder: Bool { phase == .recording || phase == .paused }
    var statusText: String {
        if checkingAudio { return "Checking audio…" }
        if isSaving { return "Saving voice caption…" }
        switch phase {
        case .preparing: return "Preparing audio recording…"
        case .recording: return "Recording " + inputSummary
        case .paused: return "Audio recording paused"
        case .stopping: return "Finishing voice recording…"
        case .finished: return savedCaptureID == nil ? "Recording ready to save" : "Voice caption saved"
        case .failed: return "Recording needs attention"
        case .idle: return "Record a voice caption"
        }
    }

    func prepare(project: String?, parentTask: Capture? = nil) {
        guard !hasActiveSession else { return }
        automaticTranscriptionReceipt = nil
        projectName = parentTask?.projectName ?? project
        makeMeeting = parentTask == nil
        restoreRecordingPreferences()
        meetingNotes = []
        contextBrief = ""
        commentDraft.reset()
        accessIssue = nil; audioCheckResult = nil
        parentTaskID = parentTask?.id
        title = ""; savedCaptureID = nil; errorMessage = nil; session = nil; sessionGeneration = nil; phase = .idle
        refreshRecovery()
    }

    private func restoreRecordingPreferences() {
        guard let data = defaults?.data(forKey: Self.preferencesKey),
              let preferences = try? JSONDecoder().decode(Preferences.self, from: data) else { return }
        includeMicrophone = preferences.includeMicrophone
        includeSystemAudio = !includeMicrophone || (preferences.includeSystemAudio ?? true)
        transcribeAfterSaving = preferences.transcribeAfterSaving
        automaticallyRecap = preferences.automaticallyRecap
        useProjectContext = preferences.useProjectContext ?? true
        if #available(macOS 26, *) { meetingLanguage = preferences.language }
    }

    private func rememberRecordingPreferences() {
        guard let defaults else { return }
        let preferences = Preferences(includeMicrophone: includeMicrophone, includeSystemAudio: includeSystemAudio, transcribeAfterSaving: transcribeAfterSaving,
                                      language: meetingLanguage, automaticallyRecap: automaticallyRecap, useProjectContext: useProjectContext)
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.preferencesKey) }
    }

    func refreshRecovery() {
        do {
            var receipts = Dictionary(uniqueKeysWithValues: try pending.discover().map { ($0.id, $0) })
            for (id, receipt) in remappedSessions where (try? pending.audioDirectory(for: receipt)) != nil {
                receipts[id] = receipt
            }
            recoverableSessions = receipts.values.filter { $0.id != session?.id }.sorted { $0.createdAt < $1.createdAt }
        }
        catch { errorMessage = error.localizedDescription }
    }

    func remapPendingProject(from source: String, to destination: String?) {
        if projectName == source { projectName = destination }
        var receipts = Dictionary(uniqueKeysWithValues: recoverableSessions.map { ($0.id, $0) })
        do {
            for receipt in try pending.discover() where receipts[receipt.id] == nil { receipts[receipt.id] = receipt }
        } catch { errorMessage = "The recording is kept, but its project destination could not be read. \(error.localizedDescription)" }
        for (id, receipt) in remappedSessions { receipts[id] = receipt }
        if let session { receipts[session.id] = session }
        for (id, var receipt) in receipts where receipt.projectName == source {
            receipt.projectName = destination
            remappedSessions[id] = receipt
            if session?.id == id { session = receipt }
            if let index = recoverableSessions.firstIndex(where: { $0.id == id }) { recoverableSessions[index] = receipt }
            do { try pending.save(receipt) }
            catch { errorMessage = "The recording is kept. Its new project destination could not be saved yet. \(error.localizedDescription)" }
        }
        refreshRecovery()
    }

    private func reportFailure(_ error: Error) {
        errorMessage = error.localizedDescription
        switch error as? VoiceAudioRecorderError {
        case .microphonePermission, .noMicrophone: accessIssue = .microphone
        case .systemPermission, .systemDevice, .noDisplay: accessIssue = .system
        default: accessIssue = nil
        }
    }

    /// Separate recorder, no archive receipt or transcription subscription. The
    /// app's normal stop/quit path can cancel a check even during authorization.
    func checkAudio() async {
        guard !hasActiveSession, savedCaptureID == nil else { return }
        let checker = VoiceAudioRecorder()
        checkRecorder = checker
        sessionGeneration = UUID()
        checkingAudio = true
        errorMessage = nil; accessIssue = nil; audioCheckResult = nil
        var options = configuration
        options.maximumDuration = 5
        do {
            try await checker.start(in: FileManager.default.temporaryDirectory, configuration: options)
            try await Task.sleep(for: .seconds(3))
            guard checkRecorder === checker, let result = try await checker.stop() else {
                throw VoiceAudioRecorderError.cancelled
            }
            let report = try await VoiceAudioCheck.report(for: result, configuration: options)
            if checkRecorder === checker { audioCheckResult = report }
        } catch {
            if checkRecorder === checker { reportFailure(error) }
        }
        if checkRecorder === checker { await cancelAudioCheck() }
    }

    func cancelAudioCheck() async {
        guard let checker = checkRecorder else { return }
        await checker.cancel()
        guard checkRecorder === checker else { return }
        checkRecorder = nil
        checkingAudio = false
        phase = .idle
    }

    func start() async {
        guard !hasActiveSession else { return }
        // Allocate before publishing preparation: a quit attempt must bind to
        // this owner even while permission/device setup has not returned yet.
        automaticTranscriptionReceipt = nil
        sessionGeneration = UUID()
        phase = .preparing
        accessIssue = nil; audioCheckResult = nil; meetingNotes = []
        commentDraft.reset()
        savedCaptureID = nil; errorMessage = nil
        rememberRecordingPreferences()
        do {
            let meeting = makeMeeting ? MeetingNotes(language: meetingLanguage, automaticRecap: automaticallyRecap,
                useProjectContext: useProjectContext,
                contextBrief: contextBrief.isEmpty ? nil : MeetingContextDocument.prefix(contextBrief, bytes: 2_000)) : nil
            let receipt = try pending.create(title: title, project: projectName,
                parentTaskID: parentTaskID, includeMicrophone: includeMicrophone, includeSystemAudio: includeSystemAudio, meeting: meeting)
            session = receipt
            // Speech analysis can be retried from its saved original; capture
            // gets priority over an earlier CPU/ANE-heavy transcription job.
            if case .transcribing = transcription.activity { transcription.cancel() }
            transcription.meetingAssistant.cancel(clearQueue: true)
            try await recorder.start(in: pending.directory(for: receipt.id), configuration: configuration)
            if var receipt = session, let directory = recorder.recoverableDirectoryURL {
                receipt.audioDirectoryName = directory.lastPathComponent
                session = receipt
                try pending.save(receipt)
            }
        } catch {
            phase = recorder.state
            reportFailure(error)
            if let receipt = session, recorder.recoverableDirectoryURL == nil {
                do { if try pending.removeEmptySetup(receipt) { session = nil } }
                catch { errorMessage = "\(errorMessage ?? "Recording could not start.") The empty setup could not be cleared." }
            }
        }
    }

    @discardableResult
    func saveComment() -> Bool {
        guard showsRecorder else { return false }
        return persistDraft()
    }

    private func persistDraft() -> Bool {
        guard var receipt = session, let seconds = commentDraft.seconds else { return false }
        let text = commentDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = meetingNotes + [MeetingNote(text: text, seconds: seconds)]
        guard MeetingNote.validList(notes) else {
            commentDraft.error = notes.count > 32 ? "32 comments saved. Copy this draft before closing."
                : "Shorten this comment. Limit 1,200 bytes each and 12 KB total."
            return false
        }
        if receipt.meeting != nil { receipt.meeting?.notes = notes }
        else { receipt.memoComments = notes }
        do {
            try pending.save(receipt)
            session = receipt
            if remappedSessions[receipt.id] != nil { remappedSessions[receipt.id] = receipt }
            meetingNotes = notes
            commentDraft.reset()
            return true
        } catch {
            commentDraft.error = "Couldn’t save this comment. Try again or copy the text."
            return false
        }
    }

    func pauseOrResume() async {
        do {
            if recorder.state == .paused { try await recorder.resume() }
            else if recorder.state == .recording { try await recorder.pause() }
        } catch { errorMessage = error.localizedDescription }
    }

    func stopAndSave() async {
        if checkingAudio { await cancelAudioCheck(); return }
        if showsRecorder, commentDraft.seconds != nil { _ = persistDraft() }
        do {
            if let result = try await recorder.stop() { await saveRecording(result) }
        } catch { errorMessage = error.localizedDescription; refreshRecovery() }
    }

    func recover(_ receipt: VoicePendingSession) async {
        guard !hasActiveSession else { return }
        let receipt = remappedSessions[receipt.id] ?? receipt
        do {
            guard let directory = try pending.audioDirectory(for: receipt) else { return }
            automaticTranscriptionReceipt = nil
            if session?.id != receipt.id || sessionGeneration == nil {
                sessionGeneration = UUID()
                commentDraft.reset()
            }
            session = receipt; title = receipt.title; projectName = receipt.projectName
            parentTaskID = receipt.parentTaskID; includeMicrophone = receipt.includeMicrophone
            includeSystemAudio = receipt.includeSystemAudio ?? true
            accessIssue = nil; audioCheckResult = nil
            makeMeeting = receipt.meeting != nil
            meetingLanguage = receipt.meeting?.language ?? .english
            meetingNotes = receipt.meeting?.notes ?? receipt.memoComments ?? []
            savedCaptureID = nil; errorMessage = nil
            // The recorder publishes .stopping during recovery. isSaving belongs
            // solely to saveRecording: its result subscriber may win the race
            // with this explicit await, and must retain transaction ownership.
            let result = try await recorder.recover(in: directory)
            await saveRecording(result)
        } catch { errorMessage = error.localizedDescription }
    }

    func retrySaving() async {
        if let result = recorder.result { await saveRecording(result) }
        else if let session { await recover(session) }
    }

    private func saveRecording(_ result: VoiceAudioRecording) async {
        guard savingDirectory != result.directoryURL, savedCaptureID == nil,
              var receipt = session else { return }
        guard result.directoryURL.deletingLastPathComponent().standardizedFileURL ==
              pending.directory(for: receipt.id).standardizedFileURL else { return }
        // Device interruptions and time limits can bypass the Stop button.
        if commentDraft.seconds != nil, persistDraft(), let updated = session { receipt = updated }
        savingDirectory = result.directoryURL; isSaving = true
        defer { savingDirectory = nil; isSaving = false }
        do {
            // Report the tracks that actually arrived. Old recovered mixes may
            // have no original CAFs, in which case the receipt is authoritative.
            var sources: [VoiceCaptionMetadata.Source] = []
            if result.systemAudioURL != nil { sources.append(.macAudio) }
            if result.microphoneAudioURL != nil { sources.append(.microphone) }
            if sources.isEmpty {
                if receipt.includeSystemAudio ?? true { sources.append(.macAudio) }
                if receipt.includeMicrophone { sources.append(.microphone) }
            }
            var metadata = VoiceCaptionMetadata(duration: result.duration, sources: sources)
            metadata.recordingID = receipt.id
            metadata.meeting = receipt.meeting
            metadata.memoComments = receipt.memoComments
            metadata.interruptionReason = result.interruption
            let zone = TimeZone(identifier: result.timeZoneIdentifier) ?? .current
            let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .short
            formatter.timeZone = zone
            let name = receipt.title.trimmingCharacters(in: .whitespacesAndNewlines)
            metadata.meeting?.allowsAutomaticTitle = name.isEmpty
            let parent = receipt.parentTaskID.flatMap { id in store.captures.first { $0.id == id && $0.isTask } }
            let capture = try await store.importVoiceCaption(result.url, metadata: metadata,
                title: name.isEmpty ? "\(metadata.meeting == nil ? "Voice caption" : "Meeting") · \(formatter.string(from: result.startDate))" : name,
                at: result.startDate, timeZone: zone, projectName: receipt.projectName, parentTask: parent)
            // A project can move while immutable audio is being copied. Keep the
            // latest accepted destination instead of restoring a stale receipt.
            if let current = session, current.id == receipt.id { receipt = current }
            if capture.deletedAt == nil {
                let currentParent = capture.parentTaskID.flatMap { id in store.captures.first { $0.id == id && $0.isTask } }
                let destination = currentParent.map(\.projectName) ?? receipt.projectName
                if capture.projectName != destination {
                    try store.setOrganization(capture, pinned: capture.isPinned, projectName: destination)
                }
            }
            savedCaptureID = capture.id
            receipt.savedCaptureID = capture.id; session = receipt
            errorMessage = nil
            do {
                try pending.save(receipt)
                try pending.removeCommitted(receipt)
                remappedSessions.removeValue(forKey: receipt.id)
            } catch {
                errorMessage = "Your voice caption is saved. Its temporary recording files could not be cleared yet."
            }
            phase = .finished
            onSaved?(capture)
            refreshRecovery()
            if transcribeAfterSaving, metadata.meeting?.language == .hebrew || transcription.availability?.speechModelsReady == true,
               !transcription.isBusy, capture.deletedAt == nil {
                if let work = transcription.transcribe(capture), let recordingSessionID = sessionGeneration {
                    automaticTranscriptionReceipt = VoiceAutomaticTranscriptionReceipt(
                        recordingSessionID: recordingSessionID, captureID: capture.id, work: work)
                }
            }
        } catch {
            errorMessage = "The recording is kept for recovery. \(error.localizedDescription)"
            refreshRecovery()
        }
    }
}
