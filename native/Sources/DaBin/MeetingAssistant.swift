import Combine
import Foundation

/// Separates recording and transcript durability from the optional generation job.
@MainActor final class MeetingAssistant: ObservableObject {
    @Published private(set) var activeID: UUID?
    @Published private(set) var error: String?
    private(set) var errorID: UUID?
    private let store: CaptureStore
    private let generateRecap: @Sendable (MeetingRecapInput) async throws -> MeetingRecap
    private var job: Task<Void, Never>?
    private var queued: [UUID] = []

    init(store: CaptureStore, generate: (@Sendable (MeetingRecapInput) async throws -> MeetingRecap)? = nil) {
        self.store = store
        generateRecap = generate ?? { input in
            guard #available(macOS 26, *) else { throw LocalAssistanceError.unavailable("Meeting recaps require macOS 26 or later.") }
            return try await MeetingRecapService.generate(input)
        }
    }

    func promote(_ capture: Capture) throws {
        guard var metadata = capture.voiceMetadata, metadata.meeting == nil else { return }
        metadata.meeting = MeetingNotes(notes: metadata.memoComments ?? [], useProjectContext: true)
        metadata.memoComments = nil
        try store.updateVoiceMetadata(metadata, for: capture)
        queueRecap(for: capture)
    }

    func queueRecap(for capture: Capture) {
        guard capture.voiceMetadata?.meeting?.automaticRecap == true, capture.voiceMetadata?.meeting?.recap == nil,
              LocalAssistancePreference.isEnabled() else { return }
        if activeID == nil { generate(for: capture) }
        else if !queued.contains(capture.id) { queued.append(capture.id) }
    }

    func generate(for capture: Capture) {
        guard activeID == nil, let metadata = capture.voiceMetadata, let meeting = metadata.meeting,
              LocalAssistancePreference.isEnabled(),
              !metadata.searchableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        errorID = capture.id
        error = LocalAssistanceService.unavailableReason
        guard error == nil else { return }
        let project = capture.projectName
        let documents = meeting.useProjectContext == true
            ? MeetingContextSnapshot.documents(store: store, project: project, excluding: capture.id, before: capture.capturedAt) : []
        activeID = capture.id
        job = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { finish() }
            do {
                let input = await Task.detached(priority: .utility) {
                    MeetingRecapInput(metadata: metadata, meeting: meeting, contextDocuments: documents)
                }.value
                try Task.checkCancellation()
                let recap = try await generateRecap(input)
                try Task.checkCancellation()
                guard store.currentCapture(id: capture.id) === capture, var latest = capture.voiceMetadata,
                      var current = latest.meeting, current == meeting, latest.searchableText == metadata.searchableText,
                      latest.segments == metadata.segments, capture.projectName == project,
                      (recap.contextSources ?? []).allSatisfy({ reference in
                          documents.contains { $0.sourceKey == reference.sourceKey && $0.project == reference.project
                              && $0.revision == reference.revision && $0.fragments.contains { $0.text.contains(reference.excerpt) && $0.seconds == reference.seconds } }
                              && MeetingContextSnapshot.isCurrent(reference, store: self.store)
                      }) else {
                    error = "The meeting or its context changed while the recap was prepared. Generate it again to use the latest saved sources."
                    return
                }
                current.recap = recap
                current.recapNeedsRefresh = nil
                latest.meeting = current
                try store.updateVoiceMetadata(latest, for: capture)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel(clearQueue: Bool = false) {
        if clearQueue { queued.removeAll() }
        else if let activeID { queued.removeAll { $0 == activeID } }
        job?.cancel()
    }

    func saveSummary(_ summary: String, for capture: Capture) throws {
        guard var metadata = capture.voiceMetadata, var meeting = metadata.meeting else { return }
        if meeting.recap == nil { meeting.recap = .init(summary: "", decisions: [], followUps: []) }
        meeting.recap?.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        metadata.meeting = meeting
        try store.updateVoiceMetadata(metadata, for: capture)
    }

    func setContext(enabled: Bool, brief: String, for capture: Capture) throws {
        guard var metadata = capture.voiceMetadata, var meeting = metadata.meeting else { return }
        let brief = MeetingContextDocument.prefix(brief, bytes: 2_000)
        guard meeting.useProjectContext != enabled || (meeting.contextBrief ?? "") != brief else { return }
        meeting.useProjectContext = enabled
        meeting.contextBrief = brief.isEmpty ? nil : brief
        if meeting.recap != nil { meeting.recapNeedsRefresh = true }
        metadata.meeting = meeting
        try store.updateVoiceMetadata(metadata, for: capture)
    }

    private func finish() {
        job = nil
        activeID = nil
        while activeID == nil, !queued.isEmpty {
            if let next = store.currentCapture(id: queued.removeFirst()) { queueRecap(for: next) }
        }
    }
}
