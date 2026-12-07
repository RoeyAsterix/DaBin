import SwiftUI

@MainActor
struct NewTaskScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var draft: NewTaskDraft
    @FocusState private var textFocused: Bool
    @State private var planningExpanded = false
    @State private var reminderExpanded = false
    @State private var projectPickerPresented = false
    @FocusState private var projectPickerFocused: Bool

    private var isEmpty: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var reminderSummary: String {
        guard draft.reminderEnabled else { return "Get a notification when it matters" }
        if draft.reminderMode == .date { return draft.reminderDate.formatted(date: .abbreviated, time: .shortened) }
        return draft.countdownHours == 0 ? "In \(draft.countdownMinutes) minutes"
            : "In \(draft.countdownHours)h \(draft.countdownMinutes)m"
    }
    private var reminderNeedsAttention: Bool {
        draft.validationFailed && draft.reminderEnabled
            && (try? ReminderSchedule.resolve(mode: draft.reminderMode, date: draft.reminderDate,
                hours: draft.countdownHours, minutes: draft.countdownMinutes)) == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("What needs doing?", systemImage: "checkmark.square").font(.system(size: 14, weight: .semibold))
                        TextEditor(text: $draft.text)
                            .background(NavigationEditorRegion(target: .newTask))
                            .font(.system(size: zoom.fontSize(18), weight: .medium, design: .rounded)).scrollContentBackground(.hidden)
                            .padding(zoom.value(8)).frame(height: zoom.value(82)).background(Palette.soft.opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                            .focused($textFocused).accessibilityLabel("Task text")
                            .onChange(of: draft.text) { _, _ in draft.message = nil }
                    }
                    TaskOptionalDetails(title: "Plan & steps", symbol: "checklist",
                        summary: TaskPlanningSummary.text(draft.planning, pendingStep: draft.pendingChecklistText),
                        identifier: "task-planning-disclosure",
                        needsAttention: TaskPlanningSummary.needsAttention(draft.planning, pendingStep: draft.pendingChecklistText),
                        isExpanded: $planningExpanded) {
                        TaskPlanningEditor(planning: $draft.planning, pendingChecklistText: $draft.pendingChecklistText)
                    }
                    TaskOptionalDetails(title: "Reminder", symbol: "bell", summary: reminderSummary,
                        identifier: "new-task-reminder-disclosure", needsAttention: reminderNeedsAttention,
                        isExpanded: $reminderExpanded) {
                    ReminderClockEditor(enabled: $draft.reminderEnabled, mode: $draft.reminderMode,
                        date: $draft.reminderDate, hours: $draft.countdownHours, minutes: $draft.countdownMinutes)
                        .onChange(of: draft.reminderEnabled) { _, _ in draft.message = nil }
                        .onChange(of: draft.reminderMode) { _, _ in draft.message = nil }
                        .onChange(of: draft.reminderDate) { _, _ in draft.message = nil }
                        .onChange(of: draft.countdownHours) { _, _ in draft.message = nil }
                        .onChange(of: draft.countdownMinutes) { _, _ in draft.message = nil }
                    }
                    if let message = draft.message {
                        Text(message).font(.system(size: 12)).foregroundStyle(Palette.task)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: 780, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 10)
                    .frame(maxWidth: .infinity)
            }
            HStack(spacing: 10) {
                Button { projectPickerPresented.toggle() } label: {
                    HStack(spacing: 5) {
                        Label(state.newTaskProject ?? "Unfiled", systemImage: state.newTaskProject == nil ? "tray" : "folder")
                            .lineLimit(2)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                            .accessibilityHidden(true)
                    }.font(.system(size: 11)).foregroundStyle(Palette.muted).frame(minHeight: 32)
                        .contentShape(Rectangle())
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                    .focused($projectPickerFocused)
                    .accessibilityIdentifier("new-task-project-menu")
                    .accessibilityLabel("Save task to \(state.newTaskProject ?? "Unfiled")")
                    .buddyHelp("Save task to \(state.newTaskProject ?? "Unfiled")")
                    .daBinPopover(isPresented: $projectPickerPresented, arrowEdge: .bottom,
                        floatingChoices: true, handlesMenuKeys: true) {
                        ProjectPickerPanel(state: state, selectedProject: state.newTaskProject,
                            onSelect: { project, _ in try state.chooseNewTaskProject(project) },
                            onDismiss: { projectPickerPresented = false; projectPickerFocused = true })
                            .hoverTooltips()
                    }
                Spacer(minLength: 0)
                Button("Cancel") { state.cancelNewTask() }.buttonStyle(DaBinActionButtonStyle(compact: true))
                Button("Add task") { state.saveNewTask() }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(isEmpty || !draft.planning.isValid
                        || !ChecklistDraftPolicy.isValid(draft.pendingChecklistText, planning: draft.planning))
                    .keyboardShortcut(.return, modifiers: .command)
            }.controlSize(.regular).frame(maxWidth: 780).padding(.horizontal, 16).padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
        }.onAppear { textFocused = true }
    }
}
