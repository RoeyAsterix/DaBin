import Combine
import Foundation

/// The recording transaction retains the exact helper generation it started.
/// A later manual retry of the same capture is a different owner.
struct VoiceAutomaticTranscriptionReceipt: Equatable, Sendable {
    let recordingSessionID: UUID
    let captureID: UUID
    let work: VoiceTranscriptionController.WorkIdentity
}

/// One optional, user-started local model job at a time. The helper exits after
/// each job, releasing its models rather than keeping them in DaBin's idle RAM.
@MainActor final class VoiceTranscriptionController: ObservableObject {
    struct WorkIdentity: Hashable, Sendable {
        enum Kind: Hashable, Sendable { case installing, transcribing(UUID), availability }
        let id: UUID
        let kind: Kind
    }

    enum Activity: Equatable { case idle, installing, transcribing(UUID) }
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var availability: VoiceTranscriptionAvailability?
    @Published private(set) var progress: VoiceTranscriptionProgress?
    @Published private(set) var errorMessage: String?
    @Published private var unavailableOriginalID: UUID?
    let modelsDirectory: URL
    let meetingAssistant: MeetingAssistant
    private let store: CaptureStore
    private let service: VoiceTranscriptionService
    private var job: Task<Void, Never>?
    private var jobIdentity: WorkIdentity?
    private var generation = UUID()
    private struct AvailabilityRefresh {
        let id: UUID
        let task: Task<VoiceTranscriptionAvailability, Never>
    }
    @Published private var availabilityRefresh: AvailabilityRefresh?

    init(store: CaptureStore, service: VoiceTranscriptionService = VoiceTranscriptionService(),
         modelsDirectory: URL? = nil) {
        self.store = store
        self.service = service
        meetingAssistant = MeetingAssistant(store: store)
        self.modelsDirectory = modelsDirectory ?? store.root.appendingPathComponent("VoiceModels", isDirectory: true)
    }

    var isBusy: Bool { activity != .idle || availabilityRefresh != nil }
    /// Includes a status helper while a model/transcription job waits for it.
    /// Identity disappears only after that exact task has finished its cleanup.
    var activeWork: Set<WorkIdentity> {
        var work = Set<WorkIdentity>()
        if let jobIdentity { work.insert(jobIdentity) }
        if let refresh = availabilityRefresh { work.insert(WorkIdentity(id: refresh.id, kind: .availability)) }
        return work
    }
    func isTranscribing(_ capture: Capture) -> Bool { activity == .transcribing(capture.id) }

    func hasUnavailableOriginal(for capture: Capture) -> Bool {
        unavailableOriginalID == capture.id
    }

    func refreshAvailability() async {
        guard activity == .idle else { return }
        let token = generation
        let refresh: AvailabilityRefresh
        if let current = availabilityRefresh { refresh = current }
        else {
            let task = Task { [service, modelsDirectory] in
                await service.availability(modelsAt: modelsDirectory)
            }
            refresh = AvailabilityRefresh(id: UUID(), task: task)
            availabilityRefresh = refresh
        }
        let value = await refresh.task.value
        guard availabilityRefresh?.id == refresh.id else { return }
        availabilityRefresh = nil
        guard generation == token, activity == .idle, !refresh.task.isCancelled else { return }
        availability = value
    }

    /// Model actions may arrive while a view is checking models. Finish that
    /// exact request before taking the service's single process slot. Cancelling
    /// the waiting action also cancels the status child and waits for cleanup.
    private func finishAvailabilityRefresh(_ refresh: AvailabilityRefresh?) async throws {
        if let refresh {
            _ = await withTaskCancellationHandler {
                await refresh.task.value
            } onCancel: { refresh.task.cancel() }
            if availabilityRefresh?.id == refresh.id { availabilityRefresh = nil }
        }
        try Task.checkCancellation()
    }

    func installModels() {
        guard activity == .idle else { return }
        let priorRefresh = availabilityRefresh
        activity = .installing; errorMessage = nil
        progress = VoiceTranscriptionProgress(phase: "preparing", message: "Preparing the English speech download…")
        let token = UUID(); generation = token
        jobIdentity = WorkIdentity(id: token, kind: .installing)
        job = Task { [weak self] in
            guard let self else { return }
            defer { finishJob(generation: token) }
            do {
                try await finishAvailabilityRefresh(priorRefresh)
                try OriginalFileStorage.ensurePrivateDirectory(modelsDirectory)
                let speakers: Bool
                if #available(macOS 15, *) { speakers = true } else { speakers = false }
                try await service.installModels(at: modelsDirectory, includeSpeakers: speakers,
                    progress: progressHandler(token: token))
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
            guard generation == token, !Task.isCancelled else { return }
            let current = await service.availability(modelsAt: modelsDirectory)
            guard generation == token, !Task.isCancelled else { return }
            availability = current
        }
    }

    @discardableResult
    func transcribe(_ capture: Capture, installHebrewModel: Bool = false) -> WorkIdentity? {
        guard activity == .idle, var metadata = capture.voiceMetadata,
              capture.deletedAt == nil else { return nil }
        guard let original = store.managedURL(for: capture) else {
            unavailableOriginalID = capture.id
            return nil
        }
        if unavailableOriginalID == capture.id { unavailableOriginalID = nil }
        // Do not discard a corrected transcript until a complete replacement
        // has been returned and durably saved.
        let priorRefresh = availabilityRefresh
        let previousState = metadata.transcriptState
        metadata.transcriptState = .transcribing; metadata.transcriptionError = nil
        do { try store.updateVoiceMetadata(metadata, for: capture) }
        catch { errorMessage = error.localizedDescription; return nil }
        activity = .transcribing(capture.id); errorMessage = nil
        progress = VoiceTranscriptionProgress(phase: "preparing", message: "Preparing local transcription…")
        let token = UUID(); generation = token
        let identity = WorkIdentity(id: token, kind: .transcribing(capture.id))
        jobIdentity = identity
        job = Task { [weak self, weak capture] in
            guard let self else { return }
            defer { finishJob(generation: token) }
            guard let capture else { return }
            do {
                try await finishAvailabilityRefresh(priorRefresh)
                let language = metadata.meeting?.language ?? .english
                let result: VoiceTranscriptionResult
                if language == .hebrew {
                    result = try await MeetingHebrewTranscription.transcribe(original, duration: metadata.duration,
                                                                             installModel: installHebrewModel)
                } else {
                    let current = await service.availability(modelsAt: modelsDirectory)
                    try Task.checkCancellation()
                    availability = current
                    guard current.helperAvailable && current.speechModelsReady else {
                        throw VoiceTranscriptionFailure(code: "models_missing",
                            message: "Download the English speech model to transcribe locally. Your recording is already saved.")
                    }
                    result = try await service.transcribe(audioURL: original, modelsAt: modelsDirectory,
                        detectSpeakers: current.supportsSpeakers && current.speakerModelsReady,
                        progress: progressHandler(token: token))
                }
                try Task.checkCancellation()
                guard generation == token, capture.deletedAt == nil,
                      var latest = capture.voiceMetadata else { return }
                if latest.editedTranscript == nil, latest.meeting?.recap != nil,
                   latest.transcript != result.text || latest.segments != result.segments {
                    latest.meeting?.recapNeedsRefresh = true
                }
                latest.transcript = result.text
                latest.segments = result.segments
                latest.diarizationPerformed = result.diarizationPerformed
                latest.transcriptState = .ready
                latest.transcriptionError = nil
                latest.warnings = result.warnings.prefix(20).map { String($0.prefix(4_000)) }
                // Existing manual edits remain the searchable, displayed text.
                try store.updateVoiceMetadata(latest, for: capture)
                meetingAssistant.queueRecap(for: capture)
            } catch {
                guard generation == token else { return }
                let cancelled = Task.isCancelled || error is CancellationError
                errorMessage = cancelled ? nil : error.localizedDescription
                if capture.deletedAt == nil, var latest = capture.voiceMetadata {
                    latest.transcriptState = cancelled
                        ? (previousState == .ready ? .ready : .notTranscribed) : .failed
                    latest.transcriptionError = cancelled ? nil : String(error.localizedDescription.prefix(4_000))
                    do { try store.updateVoiceMetadata(latest, for: capture) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
        }
        return identity
    }

    func cancel() {
        job?.cancel()
        availabilityRefresh?.task.cancel()
    }

    /// Quit waits for the exact helper's cancellation handler, including its
    /// five-second termination escalation and private temporary-file cleanup.
    func shutdown() async {
        // Preserve the existing command API while binding its cancellation to
        // the exact work present now, never jobs started during an await.
        _ = await shutdown(allowing: activeWork)
    }

    /// Refuse unrelated work before cancelling anything. Tasks admitted here
    /// are snapshotted together, then only those exact task handles are awaited.
    @discardableResult
    func shutdown(allowing admitted: Set<WorkIdentity>) async -> Bool {
        guard activeWork.isSubset(of: admitted) else { return false }
        let pending = job
        let refresh = availabilityRefresh
        pending?.cancel()
        refresh?.task.cancel()
        await pending?.value
        if let refresh {
            _ = await refresh.task.value
            if availabilityRefresh?.id == refresh.id { availabilityRefresh = nil }
        }
        return !isBusy && activeWork.isEmpty
    }

    func saveEditedTranscript(_ text: String, for capture: Capture) throws {
        guard var metadata = capture.voiceMetadata else { return }
        guard text.count <= ContentTextExtractor.maximumCharacters else {
            throw CaptureStoreError.invalidOriginal("The transcript is too long to save.")
        }
        if metadata.meeting?.recap != nil, text != metadata.searchableText {
            metadata.meeting?.recapNeedsRefresh = true
        }
        metadata.editedTranscript = text
        try store.updateVoiceMetadata(metadata, for: capture)
        if metadata.meeting?.recap == nil { meetingAssistant.queueRecap(for: capture) }
    }

    private func finishJob(generation token: UUID) {
        guard generation == token else { return }
        // Retire private handles before any completion observer can request
        // another job. Idle is the last publication; nothing in this old
        // cleanup may erase a newer generation after it becomes admissible.
        job = nil
        jobIdentity = nil
        progress = nil
        activity = .idle
    }

    private func progressHandler(token: UUID) -> @Sendable (VoiceTranscriptionProgress) -> Void {
        { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.progress = value
            }
        }
    }
}
