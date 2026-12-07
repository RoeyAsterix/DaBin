import Combine
import Foundation

/// A typed next step is part of its owner's draft until an explicit Add or
/// successful primary save. Build a candidate so failed writes cannot eat it.
enum ChecklistDraftPolicy {
    static func isValid(_ text: String, planning: TaskPlanning) -> Bool {
        let step = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return step.isEmpty || (step.count <= 500 && planning.checklist.count < 100)
    }
    static func committing(_ text: String, to planning: TaskPlanning) throws -> TaskPlanning {
        let step = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !step.isEmpty else { return planning }
        guard step.count <= 500 else {
            throw NSError(domain: "ChecklistDraft", code: 1, userInfo: [NSLocalizedDescriptionKey: "Keep the new step within 500 characters."])
        }
        guard planning.checklist.count < 100 else {
            throw NSError(domain: "ChecklistDraft", code: 2, userInfo: [NSLocalizedDescriptionKey: "This checklist has 100 steps. Remove a step before adding another."])
        }
        var committed = planning
        committed.checklist.append(TaskChecklistItem(text: step))
        return committed
    }
}

@MainActor
final class NewTaskDraft: ObservableObject {
    @Published var text = ""
    @Published var planning = TaskPlanning()
    @Published var pendingChecklistText = ""
    @Published var reminderEnabled = false
    @Published var reminderMode: ReminderScheduleMode = .date
    @Published var countdownHours = 0
    @Published var countdownMinutes = 30
    @Published var reminderDate = Date().addingTimeInterval(3600)
    @Published var message: String?
    @Published var destination: ComposerDestination?
    /// Choosing a destination is an edit even before the task text is entered.
    @Published var projectWasChosen = false
    @Published var validationFailed = false

    var hasUnresolvedValidation: Bool {
        guard validationFailed else { return false }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !planning.isValid
            || !ChecklistDraftPolicy.isValid(pendingChecklistText, planning: planning) { return true }
        if reminderEnabled {
            return (try? ReminderSchedule.resolve(mode: reminderMode, date: reminderDate,
                hours: countdownHours, minutes: countdownMinutes)) == nil
        }
        return false
    }

    var hasChanges: Bool { projectWasChosen || !text.isEmpty || !pendingChecklistText.isEmpty || reminderEnabled || planning != TaskPlanning() }

    func reset() {
        text = ""
        planning = TaskPlanning()
        pendingChecklistText = ""
        reminderEnabled = false
        reminderMode = .date
        countdownHours = 0
        countdownMinutes = 30
        reminderDate = Date().addingTimeInterval(3600)
        message = nil
        destination = nil
        projectWasChosen = false
        validationFailed = false
    }
}

/// Drafts live outside the view hierarchy, so closing the panel never loses an edit.
@MainActor
final class CaptureDraft: ObservableObject {
    // Presentation survives Back/Forward with the draft, but is not capture
    // metadata and does not create unsaved edits or disk writes.
    var taskDetailExpandedSections: Set<String> = []
    // Remember one resolved media ratio, not pixels. Returning through history
    // must not first lay out a different placeholder above the saved viewport.
    var taskPreviewAspect: (source: String, aspect: CGFloat)?
    @Published var title: String
    private var savedTitle: String
    // A filename may be hidden behind a naming prompt. Typing that exact
    // filename is an authored title even though its stored text is identical.
    private var adoptingGeneratedTitle = false
    @Published var comment: String
    @Published var commentComposer = ""
    @Published var editingCommentID: UUID?
    @Published var reminderEnabled: Bool
    @Published var reminderMode: ReminderScheduleMode = .date
    @Published var countdownHours = 0
    @Published var countdownMinutes = 30
    @Published var reminderDate: Date
    @Published var message: String? {
        didSet { feedback.present(message) }
    }
    @Published var hasError = false
    enum ValidationIssue { case title, planning, reminder }
    @Published var validationIssue: ValidationIssue?
    var hasUnresolvedValidation: Bool {
        switch validationIssue {
        case .title:
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || name.count > 2_000
        case .planning: return !planning.isValid || !ChecklistDraftPolicy.isValid(pendingChecklistText, planning: planning)
        case .reminder:
            guard reminderChanged else { return false }
            do { _ = try resolvedReminder(); return false } catch { return true }
        case nil: return false
        }
    }
    let feedback = TransientMessagePresentation<String>()
    private var feedbackSubscription: AnyCancellable?
    @Published var planning: TaskPlanning
    @Published var pendingChecklistText = ""
    private var savedPlanning: TaskPlanning
    private var savedComment: String
    private var savedReminder: Date?
    private(set) var committedReminderRevisionForRecovery: Int

    init(capture: Capture) {
        title = capture.title; savedTitle = capture.title
        planning = capture.taskPlanning ?? TaskPlanning()
        savedPlanning = capture.taskPlanning ?? TaskPlanning()
        comment = capture.comment
        reminderEnabled = capture.reminderAt != nil
        reminderDate = capture.reminderAt ?? Date().addingTimeInterval(3600)
        savedComment = capture.comment
        savedReminder = capture.reminderAt
        committedReminderRevisionForRecovery = capture.reminderRevision
        feedbackSubscription = feedback.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var visibleMessage: String? { hasError ? message : feedback.visibleMessage }

    var committedPlanningForRecovery: TaskPlanning { savedPlanning }
    var committedTitleForRecovery: String { savedTitle }
    var hasTitleChanges: Bool { adoptingGeneratedTitle || title != savedTitle }
    var reminder: Date? { reminderEnabled ? reminderDate : nil }
    var hasChanges: Bool { hasTitleChanges || comment != savedComment || reminderChanged || planning != savedPlanning || !pendingChecklistText.isEmpty }
    var hasRecoverableEdits: Bool { hasChanges || !commentComposer.isEmpty || editingCommentID != nil }
    var reminderChanged: Bool { (reminderEnabled && reminderMode == .countdown) || reminder != savedReminder }

    func resolvedReminder(at now: Date = Date()) throws -> Date? {
        guard reminderEnabled else { return nil }
        return try ReminderSchedule.resolve(mode: reminderMode, date: reminderDate,
            hours: countdownHours, minutes: countdownMinutes, now: now)
    }

    func didSave() {
        savedTitle = title
        adoptingGeneratedTitle = false
        savedPlanning = planning
        savedComment = comment
        savedReminder = reminder
        message = "Changes saved."
        hasError = false
        validationIssue = nil
    }

    func setCaptionTitleInput(_ proposed: String, for capture: Capture) {
        if !hasTitleChanges { savedTitle = capture.title }
        adoptingGeneratedTitle = !capture.isTask && !capture.hasCustomTitle && proposed == savedTitle
        title = proposed
    }

    func discardTitleEdit(from capture: Capture) {
        savedTitle = capture.title
        adoptingGeneratedTitle = false
        title = capture.title
        if validationIssue == .title {
            validationIssue = nil
            message = nil
            hasError = false
        }
    }

    func adoptSavedComments(from capture: Capture) {
        comment = capture.comment
        savedComment = capture.comment
        commentComposer = ""
        editingCommentID = nil
        message = "Comment saved."
        hasError = false
    }

    func adoptSavedPlanning(from capture: Capture) {
        let committed = capture.taskPlanning ?? TaskPlanning()
        if planning == savedPlanning { planning = committed }
        else {
            // Completing from the card owns lifecycle fields only. Keep the
            // user's unfinished deadline/checklist/priority edits in the draft.
            planning.completedAt = committed.completedAt
            planning.previousOccurrenceID = committed.previousOccurrenceID
            planning.nextOccurrenceID = committed.nextOccurrenceID
            planning.focusSession = committed.focusSession
            planning.order = committed.order
        }
        savedPlanning = committed
        committedReminderRevisionForRecovery = capture.reminderRevision
    }

    /// A crash can leave Drafts.json older than a successful immediate action.
    /// Compare its committed baseline with live metadata before recovering edits.
    /// Legacy recovery files omit the baseline and retain their pending work plan.
    func restorePlanning(_ recovered: TaskPlanning, baseline: TaskPlanning?, from capture: Capture) {
        let committed = capture.taskPlanning ?? TaskPlanning()
        planning = recovered
        if let baseline {
            if baseline.plannedDay != committed.plannedDay || baseline.plannedTime != committed.plannedTime {
                planning.plannedDay = committed.plannedDay
                planning.plannedTime = committed.plannedTime
            }
            if baseline.effortMinutes != committed.effortMinutes { planning.effortMinutes = committed.effortMinutes }
            let previousSteps = Dictionary(baseline.checklist.map { ($0.id, $0.isCompleted) },
                                           uniquingKeysWith: { previous, _ in previous })
            for item in committed.checklist {
                if let wasCompleted = previousSteps[item.id], wasCompleted != item.isCompleted {
                    adoptImmediateChecklistCompletion(itemID: item.id, completed: item.isCompleted)
                }
            }
        }
        planning.focusSession = committed.focusSession
        planning.order = committed.order
        planning.recurrenceAnchor = committed.recurrenceAnchor
        planning.completedAt = committed.completedAt
        planning.previousOccurrenceID = committed.previousOccurrenceID
        planning.nextOccurrenceID = committed.nextOccurrenceID
        savedPlanning = committed
    }

    /// Immediate timing actions own only their fields. Pending notes, priority,
    /// deadline, repeat and checklist edits remain in this recoverable draft.
    func adoptImmediateTiming(from capture: Capture, schedule: Bool, duration: Bool) {
        let committed = capture.taskPlanning ?? TaskPlanning()
        planning.focusSession = committed.focusSession
        savedPlanning.focusSession = committed.focusSession
        if schedule {
            planning.plannedDay = committed.plannedDay; planning.plannedTime = committed.plannedTime
            planning.order = committed.order; planning.recurrenceAnchor = committed.recurrenceAnchor
            savedPlanning.plannedDay = committed.plannedDay; savedPlanning.plannedTime = committed.plannedTime
            savedPlanning.order = committed.order; savedPlanning.recurrenceAnchor = committed.recurrenceAnchor
        }
        if duration {
            planning.effortMinutes = committed.effortMinutes
            savedPlanning.effortMinutes = committed.effortMinutes
        }
    }

    func adoptImmediateChecklistCompletion(itemID: UUID, completed: Bool) {
        // A card can complete a saved step while the editor has a pending rename
        // or removal. Only the step's completion bit belongs to that action.
        if let index = planning.checklist.firstIndex(where: { $0.id == itemID }) {
            planning.checklist[index].isCompleted = completed
        }
        if let index = savedPlanning.checklist.firstIndex(where: { $0.id == itemID }) {
            savedPlanning.checklist[index].isCompleted = completed
        }
    }

    /// A newer Complete/Snooze action owns the reminder, while an unfinished
    /// comment remains the user's draft until they save or discard it.
    func adoptSavedReminder(from capture: Capture) {
        reminderEnabled = capture.reminderAt != nil
        reminderMode = .date
        if let date = capture.reminderAt { reminderDate = date }
        savedReminder = capture.reminderAt
        committedReminderRevisionForRecovery = capture.reminderRevision
        message = nil
        hasError = false
    }
}
