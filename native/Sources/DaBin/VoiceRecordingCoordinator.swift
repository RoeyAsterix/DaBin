import Combine
import Foundation

/// Owns the recording-to-caption transaction. Navigation never owns a recording:
/// hiding a panel is harmless, and a completed/interrupted session saves once.
@MainActor final class VoiceRecordingCoordinator: ObservableObject {
    let recorder: VoiceAudioRecorder
    let transcription: VoiceTranscriptionController
    @Published private(set) var phase: VoiceAudioRecorder.State = .idle
    @Published var title = ""
    @Published var includeMicrophone = true
    @Published var transcribeAfterSaving = true
    @Published private(set) var projectName: String?
    @Published private(set) var parentTaskID: UUID?
    @Published private(set) var isSaving = false
    @Published private(set) var savedCaptureID: UUID?
    @Published private(set) var errorMessage: String?
    @Published private(set) var recoverableSessions: [VoicePendingSession] = []
    var onSaved: ((Capture) -> Void)?
    private let store: CaptureStore
    private let pending: VoicePendingArchive
    private var session: VoicePendingSession?
    private var sessionGeneration: UUID?
    private(set) var automaticTranscriptionReceipt: VoiceAutomaticTranscriptionReceipt?
    private var subscriptions = Set<AnyCancellable>()
    private var savingDirectory: URL?
    // A failed receipt write must not undo a project move in this running app.
    // Originals remain untouched; the visible error asks the user to retry.
    private var remappedSessions: [UUID: VoicePendingSession] = [:]

    init(store: CaptureStore, transcription: VoiceTranscriptionController, recorder: VoiceAudioRecorder? = nil) {
        self.store = store; self.transcription = transcription
        self.recorder = recorder ?? VoiceAudioRecorder()
        pending = VoicePendingArchive(archiveRoot: store.root)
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
    var hasActiveSession: Bool { [.preparing, .recording, .paused, .stopping].contains(phase) || isSaving }
    var showsRecorder: Bool { phase == .recording || phase == .paused }
    var statusText: String {
        if isSaving { return "Saving voice caption…" }
        switch phase {
        case .preparing: return "Preparing audio recording…"
        case .recording: return "Recording Mac audio\(includeMicrophone ? " and microphone" : "")"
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
        parentTaskID = parentTask?.id
        title = ""; savedCaptureID = nil; errorMessage = nil; session = nil; sessionGeneration = nil; phase = .idle
        refreshRecovery()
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

    func start() async {
        guard !hasActiveSession else { return }
        // Allocate before publishing preparation: a quit attempt must bind to
        // this owner even while permission/device setup has not returned yet.
        automaticTranscriptionReceipt = nil
        sessionGeneration = UUID()
        phase = .preparing
        savedCaptureID = nil; errorMessage = nil
        do {
            let receipt = try pending.create(title: title, project: projectName,
                parentTaskID: parentTaskID, includeMicrophone: includeMicrophone)
            session = receipt
            // Speech analysis can be retried from its saved original; capture
            // gets priority over an earlier CPU/ANE-heavy transcription job.
            if case .transcribing = transcription.activity { transcription.cancel() }
            try await recorder.start(in: pending.directory(for: receipt.id), includeMicrophone: includeMicrophone)
            if var receipt = session, let directory = recorder.recoverableDirectoryURL {
                receipt.audioDirectoryName = directory.lastPathComponent
                session = receipt
                try pending.save(receipt)
            }
        } catch {
            phase = recorder.state
            errorMessage = error.localizedDescription
            if let receipt = session, recorder.recoverableDirectoryURL == nil {
                do { if try pending.removeEmptySetup(receipt) { session = nil } }
                catch { errorMessage = "\(errorMessage ?? "Recording could not start.") The empty setup could not be cleared." }
            }
        }
    }

    func pauseOrResume() async {
        do {
            if recorder.state == .paused { try await recorder.resume() }
            else if recorder.state == .recording { try await recorder.pause() }
        } catch { errorMessage = error.localizedDescription }
    }

    func stopAndSave() async {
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
            if session?.id != receipt.id || sessionGeneration == nil { sessionGeneration = UUID() }
            session = receipt; title = receipt.title; projectName = receipt.projectName
            parentTaskID = receipt.parentTaskID; includeMicrophone = receipt.includeMicrophone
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
        savingDirectory = result.directoryURL; isSaving = true
        defer { savingDirectory = nil; isSaving = false }
        do {
            var metadata = VoiceCaptionMetadata(duration: result.duration,
                sources: [.macAudio] + (receipt.includeMicrophone ? [.microphone] : []))
            metadata.recordingID = receipt.id
            metadata.interruptionReason = result.interruption
            let zone = TimeZone(identifier: result.timeZoneIdentifier) ?? .current
            let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .short
            formatter.timeZone = zone
            let name = receipt.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = receipt.parentTaskID.flatMap { id in store.captures.first { $0.id == id && $0.isTask } }
            let capture = try await store.importVoiceCaption(result.url, metadata: metadata,
                title: name.isEmpty ? "Voice caption · \(formatter.string(from: result.startDate))" : name,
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
            if transcribeAfterSaving, transcription.availability?.speechModelsReady == true,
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
