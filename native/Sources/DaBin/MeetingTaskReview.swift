import SwiftUI

@MainActor
enum MeetingTaskCreation {
    /// Resolve the whole recap in one archive pass. A sentence can contain several assignments.
    static func linkedTasks(source: Capture, store: CaptureStore) -> [UUID: Capture] {
        guard let actions = source.voiceMetadata?.meeting?.recap?.followUps, !actions.isEmpty else { return [:] }
        let ids = Set(actions.map(\.id))
        var links: [UUID: Capture] = [:]
        var previous: [(Capture, AssistanceTaskOrigin)] = []
        for task in store.captures where task.isTask && task.deletedAt == nil {
            guard let origin = task.taskPlanning?.assistanceOrigin, origin.sourceID == source.id else { continue }
            if let id = origin.meetingActionID, ids.contains(id) {
                links[id] = task
            } else {
                previous.append((task, origin))
            }
        }
        // A regenerated recap has new IDs. Match old saves only when both the action
        // and its source agree, consuming each match once.
        for action in actions where links[action.id] == nil {
            if let index = previous.firstIndex(where: { _, origin in
                origin.evidence == action.evidence && origin.meetingOwner == action.owner
                    && LocalAssistanceTasks.titleKey(origin.suggestedTitle) == LocalAssistanceTasks.titleKey(action.title)
            }) {
                links[action.id] = previous.remove(at: index).0
            }
        }
        return links
    }

    static func create(_ suggestion: MeetingFollowUp, title: String, deadline: Date?, reminder: Date?,
                       source: Capture, store: CaptureStore) throws -> Capture {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard suggestion.needsClarification != true || !MeetingDraft.needsClarification(title) else {
            throw CaptureStoreError.invalidOriginal("Give this task a specific object instead of an unresolved reference such as ‘it’.")
        }
        let project = LocalAssistanceTasks.project(of: source, store: store)
        let origin = AssistanceTaskOrigin(sourceID: source.id, suggestedTitle: suggestion.title,
                                          evidence: suggestion.evidence, revision: nil, meetingOwner: suggestion.owner,
                                          meetingActionID: suggestion.id)
        guard origin.isValid, !title.isEmpty, title.count <= 100,
              let metadata = source.voiceMetadata, metadata.meeting?.recapNeedsRefresh != true,
              metadata.meeting?.recap?.followUps.contains(suggestion) == true,
              LocalAssistanceTasks.isAvailable(source, store: store, in: project),
              metadata.searchableText.range(of: suggestion.evidence, options: .literal) != nil
                || (metadata.editedTranscript == nil && metadata.segments.contains {
                    $0.text.range(of: suggestion.evidence, options: .literal) != nil
                }) else {
            throw CaptureStoreError.invalidOriginal("This follow-up or its source changed. Review the latest meeting recap.")
        }
        if let existing = linkedTasks(source: source, store: store)[suggestion.id] { return existing }
        var plan = TaskPlanning()
        plan.deadline = deadline
        plan.assistanceOrigin = origin
        return try store.createTask(text: title, reminderAt: reminder, planning: plan, projectName: project)
    }

    /// A user-written task can also start from a summary without inferred actions.
    /// Keep the actual summary as its source, never invent a transcript quote or due date.
    static func createFromSummary(_ summary: String, title: String, deadline: Date?, reminder: Date?,
                                  source: Capture, store: CaptureStore) throws -> Capture {
        let project = LocalAssistanceTasks.project(of: source, store: store)
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 100, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let meeting = source.voiceMetadata?.meeting, meeting.recapNeedsRefresh != true,
              meeting.recap?.summary == summary, LocalAssistanceTasks.isAvailable(source, store: store, in: project)
        else { throw CaptureStoreError.invalidOriginal("Review the latest meeting recap before creating this task.") }
        var plan = TaskPlanning()
        plan.deadline = deadline
        plan.assistanceOrigin = AssistanceTaskOrigin(sourceID: source.id, suggestedTitle: excerpt(text, bytes: 240),
            evidence: excerpt(summary, bytes: 1_200), revision: nil)
        return try store.createTask(text: text, reminderAt: reminder, planning: plan, projectName: project)
    }

    private static func excerpt(_ text: String, bytes: Int) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + character.utf8.count <= bytes else { break }
            result.append(character)
        }
        return result
    }
}

@MainActor
struct MeetingFollowUpReview: View {
    let state: AppState
    let capture: Capture
    let suggestion: MeetingFollowUp?
    @State private var excerpt: String
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var hasDeadline = false
    @State private var hasReminder = false
    @State private var deadline = Date()
    @State private var reminder = Date().addingTimeInterval(3_600)
    @State private var error: String?

    init(state: AppState, capture: Capture, suggestion: MeetingFollowUp?) {
        self.state = state; self.capture = capture; self.suggestion = suggestion
        _excerpt = State(initialValue: suggestion?.evidence ?? capture.voiceMetadata?.meeting?.recap?.summary ?? "")
        _title = State(initialValue: String((suggestion?.title ?? "").prefix(100)))
        if let suggestion, let date = AssistanceTaskDeadline.stated(in: suggestion.evidence, timeZone: TimeZone(identifier: capture.captureTimeZoneID) ?? .current) {
            _deadline = State(initialValue: date)
            _hasDeadline = State(initialValue: true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(suggestion == nil ? "New meeting task" : "Plan task").font(.headline)
            Text(capture.title).font(.caption).foregroundStyle(Palette.muted).lineLimit(2)
            if suggestion?.needsClarification == true {
                Text("Name what this task refers to before creating it. Use the original evidence below.")
                    .font(.caption).foregroundStyle(Palette.muted)
            }
            TextField("Task title", text: $title).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("meeting-follow-up-title")
            ScrollView {
                ClickableWebText(text: excerpt).font(.callout).foregroundStyle(Palette.muted).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 96).scrollBounceBehavior(.basedOnSize)
            Toggle("Deadline", isOn: $hasDeadline)
            if hasDeadline {
                DaBinDateField(title: "Deadline", selection: $deadline, id: "meeting-follow-up-deadline",
                               hidesLabel: true, floatsInBoard: false)
            }
            Toggle("Reminder", isOn: $hasReminder)
            if hasReminder {
                DaBinDateField(title: "Reminder", selection: $reminder, id: "meeting-follow-up-reminder",
                               includesTime: true, hidesLabel: true, floatsInBoard: false)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Palette.muted) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                Spacer()
                Button("Create task") { create() }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 100
                              || (suggestion?.needsClarification == true && MeetingDraft.needsClarification(title)))
                    .accessibilityIdentifier("meeting-create-follow-up")
            }
        }.padding(18).frame(width: 340)
    }

    private func create() {
        do {
            let task: Capture
            if let suggestion {
                task = try MeetingTaskCreation.create(suggestion, title: title, deadline: hasDeadline ? deadline : nil,
                    reminder: hasReminder ? reminder : nil, source: capture, store: state.store)
            } else {
                task = try MeetingTaskCreation.createFromSummary(excerpt, title: title, deadline: hasDeadline ? deadline : nil,
                    reminder: hasReminder ? reminder : nil, source: capture, store: state.store)
            }
            if task.reminderAt != nil { Task { await state.saveReminderAndReport(for: task) } }
            dismiss()
            if suggestion == nil { state.openCapture(task.id) }
        } catch { self.error = error.localizedDescription }
    }
}
