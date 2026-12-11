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
    var onOpen: (() -> Void)? = nil
    var isPreviewed = false
    var showsInlineOrbitDetail = false
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.captionSelection) private var selection
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    private var plannedToday: Bool { capture.taskPlanning?.plannedDay == state.currentDayKey }
    private var running: Bool { capture.taskPlanning?.focusSession?.isRunning == true && !capture.isCompleted }
    private var checklist: [TaskChecklistItem] { capture.taskPlanning?.checklist ?? [] }
    private var attachments: [Capture] { state.store.attachments(for: capture) }
    private var hasSteps: Bool { capture.isTask && !checklist.isEmpty }
    private var title: String { CaptureCardPreviewPolicy.title(capture) }
    private var hasSummary: Bool {
        capture.taskPlanning?.deadline != nil || capture.reminderAt != nil
            || capture.taskPlanning?.plannedTime != nil
            || (capture.taskPlanning?.plannedDay != nil && !plannedToday)
    }

    var body: some View {
        Group {
            if workspaceStyle.usesOrbitBehavior {
                orbitCard
            } else {
                standardCard
            }
        }
        .environment(\.unifiedTaskActionControls, true)
        .workspaceZoomItem("capture:" + capture.id.uuidString)
        .captureProjectAccent(workspace: state.workspace, projectName: ExplorerQuery.project(of: capture, in: state.store.captures))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isPreviewed ? .isSelected : [])
        .accessibilityIdentifier("today-task-card-\(capture.id.uuidString)")
        .daBinContextMenu(.task) { menuItems }
        .taskAttachmentDropTarget(state: state, task: capture)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: capture.isCompleted)
    }

    private var standardCard: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle.usesRoundedSurfaces) { cardContent }
        .captureCardPadding(style: workspaceStyle, role: capture.isTask ? .task : .card, classic: 12)
        .captureCardOpenBackground(state: state, capture: capture, open: onOpen)
        .projectCardBackground(workspace: state.workspace,
                               projectName: workspaceStyle.usesRoundedSurfaces ? ExplorerQuery.project(of: capture, in: state.store.captures) : nil,
                               cornerRadius: 12, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
        .overlay {
            if workspaceStyle == .classic {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isPreviewed ? accent : running ? accent.opacity(0.55) : Palette.line,
                                  lineWidth: isPreviewed ? 1.8 : running ? 1 : 0.7)
                    .allowsHitTesting(false)
            } else if isPreviewed {
                DaBinBubbleShape(role: capture.isTask ? .task : .card)
                    .strokeBorder(accent, lineWidth: 1.8).allowsHitTesting(false)
            }
        }
    }

    private var orbitCard: some View {
        let media = CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: attachments)
        let googleFile = media.flatMap { GoogleWorkspaceFile(capture: $0) }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 6) {
                CaptionSelectionButton(state: state, captures: [capture])
                if let media, let googleFile {
                    GoogleWorkspacePreview(store: state.store, capture: media, file: googleFile, compact: true) {
                        selection?.toggle([capture])
                    }
                    .frame(width: zoom.value(34), height: zoom.value(36))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("today-task-link-thumbnail-" + capture.id.uuidString)
                    .captureDragSource(state: state, capture: media)
                }
                Button {
                    if let onOpen { onOpen() } else { state.openCapture(capture.id) }
                } label: {
                    orbitSummary(media: googleFile == nil ? media : nil)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 35, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).layoutPriority(1)
                .accessibilityValue(isPreviewed ? "Showing details" : "")
                .accessibilityIdentifier("\(capture.isTask ? "today-plan-task" : "today-follow-up-open")-\(capture.id.uuidString)")
                HStack(spacing: 4) {
                    completion
                    more
                }.fixedSize()
            }
            if showsInlineOrbitDetail {
                Divider()
                OrbitTaskInlineDetail(state: state, capture: capture)
            }
            CaptureConversionUndo(state: state, capture: capture)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .captureCardOpenBackground(state: state, capture: capture, open: onOpen)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isPreviewed ? accent.opacity(0.7) : Palette.line.opacity(0.6))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func orbitSummary(media: Capture?) -> some View {
        if let media, media.aiWork?.path != nil {
            AIWorkSavedCardFile(store: state.store, capture: media, showsRetention: false) { content, retention in
                HStack(spacing: 8) {
                    Group {
                        if case .image(let decoded) = content {
                            Image(decorative: decoded.image, scale: 1).resizable().scaledToFit()
                        } else { Image(systemName: "doc").foregroundStyle(Palette.muted) }
                    }
                    .frame(width: zoom.value(34), height: zoom.value(36)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        orbitHeading
                        if case .loading = content {
                            Text("Checking saved copy…").daBinFont(11).foregroundStyle(Palette.muted)
                        } else {
                            Text(verbatim: retention.label).daBinFont(11).foregroundStyle(Palette.muted)
                        }
                        if media.aiApproval != nil {
                            Label("Approved", systemImage: "checkmark.seal").daBinFont(11).foregroundStyle(Palette.completed)
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                if let media {
                    CaptureCardThumbnail(store: state.store, capture: media, compactFallback: true)
                        .frame(width: zoom.value(34), height: zoom.value(36))
                        .clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
                }
                orbitHeading
            }
        }
    }

    private var orbitHeading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).daBinFont(14, weight: .semibold)
                .foregroundStyle(capture.isCompleted ? Palette.muted : Palette.foreground)
                .strikethrough(capture.isCompleted).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let schedule = orbitSchedule {
                Text(verbatim: schedule).daBinFont(12).foregroundStyle(Palette.muted)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var orbitSchedule: String? {
        if let deadline = capture.taskPlanning?.deadline {
            return "Due " + deadline.formatted(date: .abbreviated, time: .shortened)
        }
        if let day = capture.taskPlanning?.plannedDay {
            let label = plannedToday ? "Today" : prettyDay(day)
            return label + (capture.taskPlanning?.plannedTime.map { " · " + $0 } ?? "")
        }
        if let reminder = capture.reminderAt {
            return "Reminder · " + reminder.formatted(date: .abbreviated, time: .shortened)
        }
        return nil
    }

    private var cardContent: some View {
        let header = CaptureCardHeader(state: state, capture: capture, showsIdentity: !hasSteps, open: onOpen) {
            CaptionSelectionButton(state: state, captures: [capture])
        } actions: { more }
        let preview = CaptureCardMedia(state: state, capture: capture, compact: capture.isMinimized,
            open: onOpen.map { action in { _ in action() } }, attachments: attachments)
        let text = CaptureCardContent(state: state, capture: capture, compact: capture.isMinimized,
            showsMedia: false, showsAttachments: false, hasInlineTaskSteps: hasSteps,
            openIdentifier: "\(capture.isTask ? "today-plan-task" : "today-follow-up-open")-\(capture.id.uuidString)",
            open: onOpen, openComments: onOpen)
        return VStack(alignment: .leading, spacing: workspaceStyle.usesRoundedSurfaces ? 2 : 7) {
            if workspaceStyle.usesRoundedSurfaces {
                BubbleCardFace(header: header) { preview } details: {
                    text
                    if hasSteps { steps }
                    metadata
                    BuddyActionFlow(spacing: 4) {
                        if capture.isTask && !capture.isMinimized {
                            TaskFocusControls(state: state, capture: capture, showsSchedule: false, taskCardStyle: true)
                                .disabled(capture.isCompleted)
                        }
                        completion
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    header
                    if !hasSteps { preview }
                    HStack(alignment: .top, spacing: 6) {
                        completion
                        VStack(alignment: .leading, spacing: 5) {
                            text
                            if hasSteps { steps }
                        }
                    }
                    if hasSteps { preview }
                    metadata
                }
            }
            CaptureConversionUndo(state: state, capture: capture)
        }
    }

    private var steps: some View {
        TaskCardSteps(capture: capture, items: checklist) { id, completed in
            state.setTaskChecklistItem(capture, itemID: id, completed: completed)
        }
    }

    @ViewBuilder private var metadata: some View {
        CaptureProjectPriorityHeader(state: state, capture: capture,
            category: capture.isTask ? (capture.isCompleted ? "Completed task" : "Task") : captureTypeLabel(capture.kind)) {}
        CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments)
        if !capture.isMinimized && hasSummary { summary }
    }

    private var completion: some View {
        Button {
            if capture.isTask { state.toggleTaskCompletion(capture) }
            else { state.completeFollowUp(capture) }
        } label: {
            if capture.isTask {
                TaskCompletionSwitchLabel(isCompleted: capture.isCompleted, showsActionLabel: !workspaceStyle.usesOrbitBehavior)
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
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(minHeight: 32)
                    .accessibilityIdentifier("today-task-deadline-\(capture.id.uuidString)")
            }
            if let day = capture.taskPlanning?.plannedDay, !plannedToday {
                Text("Planned \(prettyDay(day))\(capture.taskPlanning?.plannedTime.map { " · \($0)" } ?? "")")
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(minHeight: 32)
                    .accessibilityLabel("Planned for \(prettyDay(day))")
                    .accessibilityIdentifier("today-task-planned-day-\(capture.id.uuidString)")
            } else if let time = capture.taskPlanning?.plannedTime {
                Text("Today \(time)").lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(minHeight: 32)
                    .accessibilityLabel("Planned today at \(time)")
                    .accessibilityIdentifier("today-task-planned-time-\(capture.id.uuidString)")
            }
            if let reminder = capture.reminderAt {
                Label(reminder.formatted(date: .abbreviated, time: .shortened), systemImage: "bell")
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Reminder, \(reminder.formatted(date: .complete, time: .shortened))")
            }
        }.font(.system(size: zoom.fontSize(11))).monospacedDigit().foregroundStyle(Palette.muted)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("today-planning-metadata-\(capture.id.uuidString)")
    }

    private var more: some View {
        DaBinMenu(.task) { menuItems } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(DaBinActionButtonStyle(iconOnly: true)).daBinActionMenuStyle(iconOnly: true).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Palette.muted).buddyHelp("More task actions")
            .accessibilityLabel("More actions for \(title)")
            .accessibilityIdentifier("capture-more-\(capture.id.uuidString)")
            .disabled(state.removingCaptureID == capture.id)
            .daBinTutorialAnchor(.captureActions)
    }

    @ViewBuilder private var menuItems: some View {
        CaptureActionMenuItems(state: state, capture: capture, includesRemoval: true,
            openingLabel: onOpen == nil ? "Open capture" : capture.isTask ? "Open full task" : "Open full capture",
            copyTitle: copied ? "Copied" : "Copy \(capture.isTask ? "task" : "capture")",
            copyAction: {
                if state.copyCapturesToClipboard([capture]) {
                    copied = true
                    Task { @MainActor in try? await Task.sleep(for: .seconds(1.25)); copied = false }
                }
            }, extraPlanningActions: AnyView(planningMenuItems), extraOrganizationActions: AnyView(orderingMenuItems),
            fileSummary: "Captured \(captureReceiptText(capture)) · \(captureTypeLabel(capture.kind))")
    }

    @ViewBuilder private var planningMenuItems: some View {
        if capture.isTask {
            if !capture.isCompleted {
                DaBinMenuAction(plannedToday ? "Move to tomorrow" : "Plan for today", systemImage: "calendar") { schedule(offset: plannedToday ? 1 : 0) }
                DaBinMenuAction("Remove from work plan", systemImage: "calendar.badge.minus") { _ = state.scheduleTask(capture, day: nil) }
                    .disabled(capture.taskPlanning?.plannedDay == nil)
                DaBinMenuAction("Reset focus", systemImage: "arrow.counterclockwise") { _ = state.resetTaskFocus(capture) }
                    .disabled(capture.taskPlanning?.effortMinutes == nil)
            }
        } else if capture.reminderAt != nil {
            DaBinMenuAction("Snooze until tomorrow", systemImage: "bell.badge") { state.snoozeFollowUp(capture) }
        }
    }

    @ViewBuilder private var orderingMenuItems: some View {
        if capture.isTask, !capture.isCompleted, let index = reorderIndex {
            DaBinMenuAction("Move up", systemImage: "arrow.up") { onMove(index, -1) }
                .disabled(index == 0).accessibilityIdentifier("today-move-up-\(capture.id.uuidString)")
            DaBinMenuAction("Move down", systemImage: "arrow.down") { onMove(index, 1) }
                .disabled(index >= reorderCount - 1).accessibilityIdentifier("today-move-down-\(capture.id.uuidString)")
        }
    }

    private func schedule(offset: Int) {
        guard let today = TaskPlanningPolicy.date(for: state.currentDayKey),
              let day = Calendar.current.date(byAdding: .day, value: offset, to: today) else { return }
        _ = state.scheduleTask(capture, day: CaptureCalendar.dayString(day), time: capture.taskPlanning?.plannedTime)
    }
}

/// Only the expanded row mounts a comment draft. It shares the native task
/// editor's recoverable draft and opens the same originals as the detail pane.
@MainActor private struct OrbitTaskInlineDetail: View {
    let state: AppState
    @ObservedObject var capture: Capture
    @State private var draft: CaptureDraft?

    var body: some View {
        let children = state.store.attachments(for: capture)
        let text = CaptureCardPreviewPolicy.contentText(capture, attachments: children)
        VStack(alignment: .leading, spacing: 10) {
            if let media = CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: children) {
                VStack(alignment: .leading, spacing: 6) {
                    CaptureCardMedia(state: state, capture: capture, attachments: children, previewFocused: true)
                    if media.aiWork?.path != nil || !children.isEmpty {
                        BuddyActionFlow(spacing: 6) {
                            if media.aiWork?.path != nil {
                                AIWorkCardActions(state: state, capture: media)
                            }
                            if !children.isEmpty {
                                CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: children)
                            }
                        }
                    }
                }
            } else if !children.isEmpty {
                CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: children)
            }
            if !text.isEmpty && text != CaptureCardPreviewPolicy.title(capture) {
                Text(verbatim: text).daBinFont(13).textSelection(.enabled)
                    .lineLimit(6).fixedSize(horizontal: false, vertical: true)
            }
            if let checklist = capture.taskPlanning?.checklist, !checklist.isEmpty {
                TaskCardSteps(capture: capture, items: checklist) { item, done in
                    state.setTaskChecklistItem(capture, itemID: item, completed: done)
                }
            }
            Divider()
            TaskCardFooterLayout {
                navigationButton(capture.isTask ? "Open task" : "Open follow-up",
                                 icon: "arrow.up.right", actionID: "open")
                if capture.isTask {
                    navigationButton("Plan & steps", icon: "checklist", actionID: "plan", focus: "task")
                }
                navigationButton("Reminder", icon: "bell", actionID: "reminder", focus: "reminder")
                if capture.isTask && !capture.isCompleted {
                    TaskFocusControls(state: state, capture: capture, compact: false,
                                      showsSchedule: false, taskCardStyle: true, fillsFooterCell: true)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            if let draft {
                CaptureDetailPanels(state: state, capture: capture, draft: draft,
                                    selection: .constant(.comments), showsTabs: false, inlineComments: true,
                                    persistentCommentComposer: capture.isTask)
            }
        }
        .task(id: capture.id) { draft = state.detailDraft(for: capture) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-task-detail-" + capture.id.uuidString)
    }

    private func navigationButton(_ title: String, icon: String, actionID: String, focus: String? = nil) -> some View {
        Button {
            state.openCapture(capture.id, focus: focus)
        } label: {
            Label(title, systemImage: icon)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(DaBinActionButtonStyle())
        .accessibilityIdentifier("orbit-task-action-" + actionID + "-" + capture.id.uuidString)
    }
}

/// Use the commands' measured widths so a configured timer, localization and
/// larger text all participate in the choice of columns. Four commands wrap
/// as two pairs; native controls and their popovers stay mounted on resize.
private struct TaskCardFooterLayout: Layout {
    private let gap: CGFloat = 6

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard !ideal.isEmpty else { return [] }
        for count in [ideal.count, (ideal.count + 1) / 2, 1] {
            var widths = Array(repeating: CGFloat.zero, count: count)
            for (index, size) in ideal.enumerated() {
                let column = index % count
                widths[column] = max(widths[column], size)
            }
            let required = widths.reduce(0, +) + CGFloat(count - 1) * gap
            guard required <= width || count == 1 else { continue }
            let extra = (width - required) / CGFloat(count)
            widths = widths.map { max(0, $0 + extra) }

            var result: [CGRect] = []
            var y: CGFloat = 0
            for first in stride(from: 0, to: ideal.count, by: count) {
                let end = min(first + count, ideal.count)
                var rowHeight: CGFloat = 0
                var x: CGFloat = 0
                for index in first..<end {
                    let cellWidth = widths[index - first]
                    let size = subviews[index].sizeThatFits(.init(width: cellWidth, height: nil))
                    result.append(CGRect(x: x, y: y, width: cellWidth, height: size.height))
                    rowHeight = max(rowHeight, size.height)
                    x += cellWidth + gap
                }
                y += rowHeight + gap
            }
            return result
        }
        return []
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let intrinsic = subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width }
            + CGFloat(max(0, subviews.count - 1)) * gap
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? intrinsic
        return CGSize(width: width, height: frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

@MainActor private struct TaskCardSteps: View {
    @ObservedObject var capture: Capture
    let items: [TaskChecklistItem]
    let setCompleted: (UUID, Bool) -> Void
    @Environment(\.workspaceZoom) private var zoom
    @State private var expanded: Bool?

    var body: some View {
        let showsItems = expanded ?? !capture.isMinimized
        let progress = "\(items.filter(\.isCompleted).count) of \(items.count) steps"
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded = !showsItems } label: {
                HStack(spacing: 5) {
                    Image(systemName: showsItems ? "chevron.down" : "chevron.right").font(.caption2)
                    Text("Subtasks").fontWeight(.semibold)
                    Text(progress).foregroundStyle(Palette.muted)
                }
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(DaBinActionButtonStyle(selected: showsItems, compact: true))
            .accessibilityLabel("Subtasks")
            .accessibilityValue(progress + (showsItems ? ", expanded" : ", collapsed"))
            .accessibilityIdentifier("today-task-checklist-summary-" + capture.id.uuidString)
            if showsItems {
                ForEach(items) { item in
                    Toggle(isOn: Binding(get: { item.isCompleted }, set: { setCompleted(item.id, $0) })) {
                        Text(verbatim: item.text).strikethrough(item.isCompleted)
                            .foregroundStyle(item.isCompleted ? Palette.muted : Palette.foreground)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("today-task-step-" + capture.id.uuidString + "-" + item.id.uuidString)
                }
            }
        }
        .font(.system(size: zoom.fontSize(12, maximum: 18)))
        .onChange(of: capture.isMinimized) { _, _ in expanded = nil }
        .accessibilityElement(children: .contain)
    }
}
