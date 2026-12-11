import Foundation

/// Saved on the task itself, so editing its title or restarting DaBin cannot detach its source.
struct AssistanceTaskOrigin: Codable, Equatable, Sendable {
    let sourceID: UUID
    let suggestedTitle: String
    let evidence: String
    let revision: AssistanceTaskRevision?
    var meetingOwner: String?
    /// Older tasks only have the suggested title and source excerpt.
    var meetingActionID: UUID?

    var isValid: Bool {
        !suggestedTitle.isEmpty && suggestedTitle.utf8.count <= 240
            && !evidence.isEmpty && evidence.utf8.count <= 1_200
            && (meetingOwner.map { !$0.isEmpty && $0.utf8.count <= 160 } ?? true)
            && (revision?.isValid ?? true)
    }
}

struct AssistanceTaskRevision: Codable, Equatable, Sendable {
    let captureID: UUID
    let digest: String
    let name: String
    var isValid: Bool {
        digest.utf8.count == 64 && digest.allSatisfy(\.isHexDigit)
            && !name.isEmpty && name.count <= 1_024
    }

    @MainActor init?(_ capture: Capture) {
        guard capture.aiApproval != nil,
              let expected = AIWorkFileRetention(capture: capture).expectedVerification,
              let filename = capture.originalFilename else { return nil }
        captureID = capture.id
        digest = expected.sha256
        name = filename
    }
}

struct ReviewedAssistanceTask {
    let suggestion: LocalAssistanceTaskSuggestion
    var deadline: Date?
    var revision: AssistanceTaskRevision?
}

@MainActor
enum LocalAssistanceTasks {
    static func text(of capture: Capture) -> String? {
        guard !capture.isTask else { return nil }
        if let voice = capture.voiceMetadata { return voice.searchableText.isEmpty ? nil : voice.searchableText }
        guard capture.kind == .text, let text = capture.originalText, !text.isEmpty else { return nil }
        return text
    }

    static func project(of item: Capture, store: CaptureStore) -> String? {
        if let parent = item.parentTaskID, let task = store.currentCapture(id: parent) { return task.projectName }
        return item.projectName
    }

    static func isAvailable(_ item: Capture, store: CaptureStore, in project: String?) -> Bool {
        store.currentCapture(id: item.id) === item && item.deletedAt == nil
            && Self.project(of: item, store: store) == project
            && !store.workspace.isCaptureArchived(item, in: store.captures)
    }

    /// A deleted, moved or replaced revision never falls back to a path with the same filename.
    static func savedRevision(_ reference: AssistanceTaskRevision, project: String?, store: CaptureStore) -> Capture? {
        guard let item = store.currentCapture(id: reference.captureID),
              isAvailable(item, store: store, in: project),
              AIWorkFileRetention(capture: item).expectedVerification?.sha256 == reference.digest else { return nil }
        return item
    }

    static func titleKey(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                                       locale: Locale(identifier: "en_US_POSIX"))
    }

    static func existingTitles(for source: Capture, project: String?, store: CaptureStore) -> Set<String> {
        Set(store.captures.compactMap { item in
            guard item.isTask, item.projectName == project, let origin = item.taskPlanning?.assistanceOrigin,
                  origin.sourceID == source.id else { return nil }
            return titleKey(origin.suggestedTitle)
        })
    }

    /// Recheck every decision against live data, then commit the chosen tasks in one transaction.
    static func add(_ choices: [ReviewedAssistanceTask], source: Capture, project: String?,
                    store: CaptureStore) throws -> [Capture] {
        guard !choices.isEmpty, choices.count <= 4, let text = text(of: source),
              isAvailable(source, store: store, in: project) else {
            throw CaptureStoreError.invalidOriginal("This caption changed or moved. Open it again to review its actions.")
        }
        var seen = existingTitles(for: source, project: project, store: store)
        var pending: [Capture] = []
        let now = Date()
        for choice in choices {
            if let revision = choice.revision,
               savedRevision(revision, project: project, store: store)?.aiApproval == nil {
                throw CaptureStoreError.invalidOriginal("The chosen approved copy is unavailable. Review your file selection.")
            }
            let suggestion = choice.suggestion
            let title = suggestion.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let origin = AssistanceTaskOrigin(sourceID: source.id, suggestedTitle: title,
                                              evidence: suggestion.evidence, revision: choice.revision)
            guard suggestion.sourceID == source.id, origin.isValid,
                  text.range(of: origin.evidence, options: .literal) != nil else {
                throw CaptureStoreError.invalidOriginal("A source passage changed. Review suggestions again.")
            }
            guard seen.insert(titleKey(title)).inserted else { continue }
            var planning = TaskPlanning()
            planning.assistanceOrigin = origin
            planning.deadline = choice.deadline
            guard planning.isValid else { throw CaptureStoreError.invalidOriginal("Check the chosen deadline.") }
            let task = Capture(capturedAt: now, kind: .task, originalText: title, title: String(title.prefix(100)))
            task.projectName = project
            task.previewState = "ready"
            task.setTaskPlanning(planning)
            pending.append(task)
        }
        try store.insertReviewedTasks(pending)
        return pending
    }
}
