import SwiftUI

/// A work card has one clear title, a compact summary and a small action rail.
/// Archive operations stay in the shared menu; task timing keeps its existing
/// coordinator, persistence and editor rather than introducing a second flow.
@MainActor
struct TodayTaskCard: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var reorderIndex: Int? = nil
    var reorderCount = 0
    var onMove: (Int, Int) -> Void = { _, _ in }
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    private var plannedToday: Bool { capture.taskPlanning?.plannedDay == state.currentDayKey }
    private var running: Bool { capture.taskPlanning?.focusSession?.isRunning == true && !capture.isCompleted }
    private var checklist: [TaskChecklistItem] { capture.taskPlanning?.checklist ?? [] }
    private var attachments: [Capture] { state.store.attachments(for: capture) }
    private var hasMedia: Bool { CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: attachments) != nil }
    private var title: String { CaptureCardPreviewPolicy.title(capture) }
    private var hasSummary: Bool {
        capture.taskPlanning?.deadline != nil || capture.reminderAt != nil || (hasMedia && !checklist.isEmpty)
            || capture.taskPlanning?.plannedTime != nil
            || (capture.taskPlanning?.plannedDay != nil && !plannedToday)
    }

    var body: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle == .bubble) { cardContent }
        .captureCardPadding(style: workspaceStyle, role: capture.isTask ? .task : .card, classic: 12)
        .captureCardOpenBackground(state: state, capture: capture)
        .projectCardBackground(workspace: state.workspace,
                               projectName: workspaceStyle == .bubble ? ExplorerQuery.project(of: capture, in: state.store.captures) : nil,
                               cornerRadius: 12, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
        .overlay {
            if workspaceStyle == .classic {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(running ? accent.opacity(0.55) : Palette.line,
                                  lineWidth: running ? 1 : 0.7)
            }
        }
        .workspaceZoomItem("capture:" + capture.id.uuidString)
        .captureProjectAccent(workspace: state.workspace, projectName: ExplorerQuery.project(of: capture, in: state.store.captures))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today-task-card-\(capture.id.uuidString)")
        .daBinContextMenu(.task) { menuItems }
        .taskAttachmentDropTarget(state: state, task: capture)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: capture.isCompleted)
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: workspaceStyle == .bubble ? 3 : 7) {
            CaptureCardHeader(state: state, capture: capture) {
                CaptionSelectionButton(state: state, captures: [capture])
            } actions: {
                more
            }
            let mediaLayout = workspaceStyle == .bubble && hasMedia
                ? AnyLayout(BuddyActionFlow(spacing: 7))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: workspaceStyle == .bubble ? 3 : 7))
            mediaLayout {
                CaptureCardMedia(state: state, capture: capture, compact: capture.isMinimized, attachments: attachments)
                HStack(alignment: .top, spacing: 6) {
                    completion
                    CaptureCardContent(state: state, capture: capture, compact: capture.isMinimized,
                        showsMedia: false, showsAttachments: false,
                        openIdentifier: "\(capture.isTask ? "today-plan-task" : "today-follow-up-open")-\(capture.id.uuidString)")
                }
            }
            CaptureProjectPriorityHeader(state: state, capture: capture,
                category: capture.isTask ? (capture.isCompleted ? "Completed task" : "Task") : captureTypeLabel(capture.kind)) {}
            CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments)
            if !capture.isMinimized && hasSummary { summary }
            if workspaceStyle == .bubble && capture.isTask && !capture.isCompleted && !capture.isMinimized {
                TaskFocusControls(state: state, capture: capture, showsSchedule: false, taskCardStyle: true)
            }
            CaptureConversionUndo(state: state, capture: capture)
        }
    }

    private var completion: some View {
        Button {
            if capture.isTask { state.toggleTaskCompletion(capture) }
            else { state.completeFollowUp(capture) }
        } label: {
            if capture.isTask {
                TaskCompletionSwitchLabel(isCompleted: capture.isCompleted)
            } else {
                ZStack {
                    Circle().strokeBorder(Palette.muted.opacity(0.7), lineWidth: 1.4)
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                }.frame(width: 21, height: 21).frame(width: 32, height: 32).contentShape(Rectangle())
            }
        }.buttonStyle(.plain)
            .accessibilityLabel(capture.isTask ? "\(capture.isCompleted ? "Completed" : "Task"): \(title)" : "Complete follow-up: \(title)")
            .accessibilityHint(capture.isTask ? (capture.isCompleted ? "Mark incomplete" : "Mark completed") : "Clear this reminder")
            .accessibilityValue(capture.isCompleted ? "Completed" : "Open")
            .accessibilityIdentifier("\(capture.isTask ? "capture-task-status" : "today-follow-up-done")-\(capture.id.uuidString)")
            .buddyHelp(capture.isCompleted ? "Reopen task" : capture.isTask ? "Complete task" : "Complete follow-up")
    }

    private var summary: some View {
        BuddyActionFlow(spacing: 8) {
            if let deadline = capture.taskPlanning?.deadline {
                Text("Due \(deadline.formatted(date: .abbreviated, time: .omitted))")
                    .foregroundStyle(TaskPlanningPolicy.isOverdue(capture) ? .red : Palette.muted)
                    .lineLimit(1).fixedSize().frame(minHeight: 32)
                    .accessibilityIdentifier("today-task-deadline-\(capture.id.uuidString)")
            }
            if let day = capture.taskPlanning?.plannedDay, !plannedToday {
                Text("Planned \(prettyDay(day))\(capture.taskPlanning?.plannedTime.map { " · \($0)" } ?? "")")
                    .lineLimit(1).fixedSize().frame(minHeight: 32)
                    .accessibilityLabel("Planned for \(prettyDay(day))")
                    .accessibilityIdentifier("today-task-planned-day-\(capture.id.uuidString)")
            } else if let time = capture.taskPlanning?.plannedTime {
                Text("Today \(time)").lineLimit(1).fixedSize().frame(minHeight: 32)
                    .accessibilityLabel("Planned today at \(time)")
                    .accessibilityIdentifier("today-task-planned-time-\(capture.id.uuidString)")
            }
            if let reminder = capture.reminderAt {
                Label(reminder.formatted(date: .abbreviated, time: .shortened), systemImage: "bell")
                    .lineLimit(1).accessibilityLabel("Reminder, \(reminder.formatted(date: .complete, time: .shortened))")
            }
            if hasMedia && !checklist.isEmpty {
                Label("\(checklist.filter(\.isCompleted).count) of \(checklist.count) steps", systemImage: "checklist")
                    .lineLimit(1).fixedSize().frame(minHeight: 32)
                    .accessibilityIdentifier("today-task-checklist-summary-\(capture.id.uuidString)")
            }
        }.font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("today-planning-metadata-\(capture.id.uuidString)")
    }

    private var more: some View {
        DaBinMenu(.task) { menuItems } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Palette.muted).buddyHelp("More task actions")
            .accessibilityLabel("More actions for \(title)")
            .accessibilityIdentifier("capture-more-\(capture.id.uuidString)")
            .disabled(state.removingCaptureID == capture.id)
            .daBinTutorialAnchor(.captureActions)
    }

    @ViewBuilder private var menuItems: some View {
        Text("Captured \(captureReceiptText(capture)) · \(captureTypeLabel(capture.kind))")
        DaBinMenuAction(copied ? "Copied" : "Copy \(capture.isTask ? "task" : "capture")", systemImage: "doc.on.doc") {
            if state.copyCapturesToClipboard([capture]) {
                copied = true
                Task { @MainActor in try? await Task.sleep(for: .seconds(1.25)); copied = false }
            }
        }.accessibilityIdentifier(CaptureCopyButton.accessibilityIdentifier(for: [capture]))
        if capture.isTask {
            if !capture.isCompleted {
                DaBinMenuAction(plannedToday ? "Move to tomorrow" : "Plan for today", systemImage: "calendar") { schedule(offset: plannedToday ? 1 : 0) }
                DaBinMenuAction("Remove from work plan", systemImage: "calendar.badge.minus") { _ = state.scheduleTask(capture, day: nil) }
                    .disabled(capture.taskPlanning?.plannedDay == nil)
                DaBinMenuAction("Reset focus", systemImage: "arrow.counterclockwise") { _ = state.resetTaskFocus(capture) }
                    .disabled(capture.taskPlanning?.effortMinutes == nil)
                if let index = reorderIndex {
                    DaBinMenuAction("Move up", systemImage: "arrow.up") { onMove(index, -1) }
                        .disabled(index == 0).accessibilityIdentifier("today-move-up-\(capture.id.uuidString)")
                    DaBinMenuAction("Move down", systemImage: "arrow.down") { onMove(index, 1) }
                        .disabled(index >= reorderCount - 1).accessibilityIdentifier("today-move-down-\(capture.id.uuidString)")
                }
            }
            Divider()
        } else if capture.reminderAt != nil {
            DaBinMenuAction("Snooze until tomorrow", systemImage: "bell.badge") { state.snoozeFollowUp(capture) }
            Divider()
        }
        CaptureActionMenuItems(state: state, capture: capture, includesRemoval: true,
                               openingLabel: "Open capture", includesCopy: false)
    }

    private func schedule(offset: Int) {
        guard let today = TaskPlanningPolicy.date(for: state.currentDayKey),
              let day = Calendar.current.date(byAdding: .day, value: offset, to: today) else { return }
        _ = state.scheduleTask(capture, day: CaptureCalendar.dayString(day), time: capture.taskPlanning?.plannedTime)
    }
}
