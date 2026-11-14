import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Resolve the live saved content when dragging begins. The native session
    /// owns its pasteboard; starting a drag never replaces the user's clipboard.
    @MainActor
    func captureDragSource(state: AppState, capture: Capture) -> some View {
        captureDragSource(state: state, captures: [capture], label: capture.title)
    }

    @MainActor
    func captureDragSource(state: AppState, captures: [Capture], label: String) -> some View {
        nativeContentDrag(identity: captures.map(\.id), label: label, items: {
            try ExplorerTransfer.pasteboardWriters(for: captures, store: state.store)
        }, onError: { state.reportFailure($0.localizedDescription) })
    }

    /// Static captions transfer their exact text independently of the saved
    /// capture. Resolving a drag does not replace the general clipboard.
    @MainActor
    func readableTextDragSource(text: String, label: String, state: AppState) -> some View {
        nativeContentDrag(identity: text, label: label, items: {
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [text as NSString]
        }, onError: { state.reportFailure($0.localizedDescription) })
    }
}

@MainActor
struct CaptureRow: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    let featured: Bool
    var isMatch: Bool? = nil
    var indexedTextMatch: String? = nil
    var taskAtTop = false
    var showsCopyButton = true
    var embeddedInCard = false
    var showsProject = true
    var planningActions: AnyView? = nil
    var planningMetadata: AnyView? = nil
    var navigationItemID: String? = nil
    /// A receipt summary for Today; it never changes saved minimization state.
    var compactReceipt = false

    private var projectName: String? { ExplorerQuery.project(of: capture, in: state.store.captures) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            CaptureCardHeader(state: state, capture: capture) {
                CaptionSelectionButton(state: state, captures: [capture])
            } actions: {
                CaptureControls(state: state, capture: capture, includesRemoval: true)
            }
            CaptureCardContent(state: state, capture: capture,
                compact: compactReceipt || capture.isMinimized,
                openIdentifier: "capture-\(compactReceipt ? "compact-open" : "open")-\(capture.id.uuidString)")
            if let indexedTextMatch, !capture.isMinimized {
                Label(indexedTextMatch, systemImage: "text.viewfinder")
                    .font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted).lineLimit(2)
                    .accessibilityLabel("Matched recognized text: \(indexedTextMatch)")
                    .accessibilityIdentifier("capture-indexed-match-\(capture.id.uuidString)")
                    .allowsHitTesting(false)
            }
            if let isMatch {
                Label(isMatch ? "Match" : "Nearby capture", systemImage: isMatch ? "magnifyingglass" : "clock")
                    .font(.system(size: zoom.fontSize(10))).foregroundStyle(Palette.muted).allowsHitTesting(false)
            }
            CaptureProjectPriorityHeader(state: state, capture: capture,
                                        category: captureTypeLabel(capture.kind), showsProject: showsProject) {
                if capture.isTask { TaskStatusButton(state: state, capture: capture) }
            }
            CaptureConversionUndo(state: state, capture: capture)
        }
        .padding(embeddedInCard ? 2 : compactReceipt ? 8 : 12)
        .captureCardOpenBackground(state: state, capture: capture)
        .workspaceZoomItem(navigationItemID ?? "capture:" + capture.id.uuidString)
        .projectCardBackground(workspace: state.workspace, projectName: projectName,
                               cornerRadius: 12, enabled: !embeddedInCard)
        .projectCardFrame(workspace: state.workspace, projectName: projectName, activeProject: nil,
                          cornerRadius: 12,
                          fallbackColor: embeddedInCard ? .clear : taskAtTop ? accent.opacity(0.55) : Palette.line,
                          fallbackWidth: embeddedInCard ? 0 : 0.7)
        .padding(.vertical, embeddedInCard ? 0 : 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-card-\(capture.id.uuidString)")
        .daBinContextMenu(.capture) { CaptureActionMenuItems(state: state, capture: capture, includesRemoval: true, allowsMinimization: !compactReceipt, showsParentTask: compactReceipt) }
        .taskAttachmentDropTarget(state: state, task: capture)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: capture.isTask)
    }

}

/// Each card supplies its own selection and menu actions. Their positions stay
/// fixed when a title is added, wraps to a second line, or is removed.
@MainActor struct CaptureCardHeader<Selection: View, Actions: View>: View {
    let state: AppState?
    let capture: Capture?
    var spacing: CGFloat = 6
    @ViewBuilder let selection: () -> Selection
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            selection().fixedSize()
            if let capture { CaptureCardTitle(capture: capture) }
            Spacer(minLength: 0)
            if let state, let capture {
                ShelfPinButton(state: state, workspace: state.workspace, captures: [capture])
            }
            actions()
        }
    }
}

@MainActor struct CaptureCardTitle: View {
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var capture: Capture

    var body: some View {
        if let title = CaptureCardPreviewPolicy.cardTitle(capture) {
            Text(title)
                .font(.system(size: min(22, zoom.fontSize(14)), weight: .semibold))
                .strikethrough(capture.isTask && capture.isCompleted)
                .foregroundStyle(capture.isCompleted ? Palette.muted : Palette.foreground)
                .lineLimit(2).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 32, alignment: .leading)
                .accessibilityIdentifier("capture-card-title-\(capture.id.uuidString)")
                .buddyHelp(title)
        }
    }
}

/// Keep a readable project beside its saved date and clock. The surrounding
/// flow can move type and actions to another line before squeezing this pair.
struct ProjectReceiptLayout: Layout {
    private let spacing: CGFloat = 6

    private struct Arrangement {
        let size: CGSize
        let project: CGRect
        let receipt: CGRect
    }

    private func arrangement(width proposedWidth: CGFloat?, views: Subviews) -> Arrangement {
        guard views.count == 2 else { return Arrangement(size: .zero, project: .zero, receipt: .zero) }
        let project = views[0].sizeThatFits(.unspecified)
        let receipt = views[1].sizeThatFits(.unspecified)
        let idealWidth = project.width + spacing + receipt.width
        let width = min(max(0, proposedWidth ?? idealWidth), idealWidth)
        // A normal name can use its full width alongside a two-line receipt.
        // Long names still leave room for the date and retain their full AX value.
        let projectWidth = min(project.width, max(width * 0.62, width - spacing - receipt.width))
        let receiptWidth = max(0, width - spacing - projectWidth)
        let beside = receiptWidth >= min(70, receipt.width) && projectWidth >= min(84, project.width)
        let leftWidth = beside ? projectWidth : width
        let rightWidth = beside ? receiptWidth : width
        let left = views[0].sizeThatFits(.init(width: leftWidth, height: nil))
        let right = views[1].sizeThatFits(.init(width: rightWidth, height: nil))
        let height = beside ? max(left.height, right.height) : left.height + 2 + right.height
        let leftY = beside ? (height - left.height) / 2 : 0
        let rightY = beside ? (height - right.height) / 2 : left.height + 2
        return Arrangement(size: .init(width: width, height: height),
            project: CGRect(x: 0, y: leftY, width: leftWidth, height: left.height),
            receipt: CGRect(x: beside ? leftWidth + spacing : 0, y: rightY, width: rightWidth, height: right.height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, views: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, views: subviews)
        // Place with the width measured above, including the spare space at the
        // end of short lines. Shrinking the proposal again can wrap the date twice.
        for (view, frame) in zip(subviews, [layout.project, layout.receipt]) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Keep the capture date and time to the left of its category on every card.
/// Keep the category intact; the receipt may wrap in narrow columns instead of
/// dropping the date or replacing it with an edit timestamp.
@MainActor
struct CaptureReceiptView: View {
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var capture: Capture
    let category: String
    var fontSize: CGFloat = 11
    var showsCategory = true

    var body: some View {
        ViewThatFits(in: .horizontal) {
            receiptRow(stacked: false)
            receiptRow(stacked: true)
        }
        .font(.system(size: zoom.fontSize(fontSize))).foregroundStyle(Palette.muted)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-receipt-\(capture.id.uuidString)")
    }

    private func receiptRow(stacked: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(prettyDay(capture.captureDay, includeWeekday: false))
                        Text(captureClock(capture))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(captureReceiptText(capture))
                } else {
                    Text(captureReceiptText(capture)).fixedSize()
                }
            }
                .monospacedDigit().layoutPriority(1)
                .accessibilityIdentifier("capture-receipt-time-\(capture.id.uuidString)")
            if showsCategory {
                Text("·").accessibilityHidden(true)
                CaptureReceiptCategory(capture: capture, category: category, fontSize: fontSize)
            }
        }
    }
}

@MainActor struct CaptureReceiptCategory: View {
    @Environment(\.workspaceZoom) private var zoom
    let capture: Capture
    let category: String
    var fontSize: CGFloat = 11

    var body: some View {
        Text(category).font(.system(size: zoom.fontSize(fontSize))).foregroundStyle(Palette.muted)
            .lineLimit(1).fixedSize()
            .accessibilityIdentifier("capture-receipt-category-\(capture.id.uuidString)")
    }
}

/// Every card uses the same recoverable removal and confirmation flow.
@MainActor
struct CaptureTrashButton: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var visualLabel: String? = nil

    var body: some View {
        BuddyIconButton(symbol: "trash", title: "Move to Recently Deleted", visualLabel: visualLabel) {
            state.requestRemoval(capture)
        }
        .accessibilityLabel("Move \(capture.title.isEmpty ? "capture" : capture.title) to Recently Deleted")
        .accessibilityHint("You can restore this capture. Files at their original locations are kept.")
        .accessibilityIdentifier("capture-trash-\(capture.id.uuidString)")
        .disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
    }
}

/// Feedback stays with the same capture identity so conversion does not navigate
/// away or replace the user's selected card.
@MainActor
struct CaptureConversionUndo: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var body: some View {
        if state.lastConvertedCaptureID == capture.id, state.canUndoTaskConversion {
            ExplorerCaptureActionsLayout {
                Label("Task ready", systemImage: "checkmark").foregroundStyle(Palette.muted)
                Button { state.undoTaskConversion() } label: {
                    Text("Undo").frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("capture-conversion-undo-action-\(capture.id.uuidString)")
            }.font(.system(size: 11))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("capture-conversion-undo-\(capture.id.uuidString)")
        }
    }
}

@MainActor
struct CaptureControls: View {
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var includesRemoval = false

    var body: some View {
        DaBinMenu(.capture) { CaptureActionMenuItems(state: state, capture: capture, includesRemoval: includesRemoval) } label: {
            Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        // The borderless native menu shrinks its hit target to the ellipsis
        // glyph. A plain button menu retains the full matching icon target.
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(accent).buddyHelp("More capture actions")
            .accessibilityLabel("More actions for \(capture.title)")
            .accessibilityIdentifier("capture-more-\(capture.id.uuidString)")
            .disabled(state.removingCaptureID == capture.id)
            .daBinTutorialAnchor(.captureActions, when: !capture.isTask)
    }
}

@MainActor
struct CaptureProjectMenu: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture

    var body: some View {
        if capture.parentTaskID == nil {
            DaBinMenu(.projectChoice) {
                Button("Unfiled", systemImage: capture.projectName == nil ? "checkmark" : "tray") {
                    state.assignProject(capture, name: nil)
                }
                ForEach(state.projectNames, id: \.self) { project in
                    Button(project, systemImage: capture.projectName == project ? "checkmark" : "folder") {
                        state.assignProject(capture, name: project)
                    }
                }
            } label: { Label("File to project", systemImage: "folder") }
        }
    }
}

@MainActor
struct CaptionTitleMenuItem: View {
    let state: AppState
    @ObservedObject var capture: Capture

    var body: some View {
        if !capture.isTask {
            Button("Edit caption title…", systemImage: "pencil") {
                state.openCapture(capture.id, focus: "caption-title")
            }
            .accessibilityIdentifier("capture-edit-title-\(capture.id.uuidString)")
        }
    }
}

@MainActor
struct CaptureActionMenuItems: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    let includesRemoval: Bool
    var allowsMinimization = true
    var showsParentTask = false
    var openingLabel = "Open capture"
    var includesCopy = true
    var body: some View {
        Button(openingLabel, systemImage: "arrow.up.forward.square") { state.openCapture(capture.id) }
        CaptionTitleMenuItem(state: state, capture: capture)
        if includesCopy {
            Button("Copy", systemImage: "doc.on.doc") { state.copyCapturesToClipboard([capture]) }
                .accessibilityIdentifier(CaptureCopyButton.accessibilityIdentifier(for: [capture]))
        }
        if capture.attachmentRelativePath != nil || capture.kind == .link {
            Button("Open in default app", systemImage: "arrow.up.forward.app") { state.openOriginal(capture) }
        }
        if capture.attachmentRelativePath != nil {
            Button("Show original folder", systemImage: "folder") { state.openOriginalFolder(capture) }
        }
        Button("Source and file details", systemImage: "info.circle") { state.openCapture(capture.id, focus: "details") }
        Button(capture.comment.isEmpty ? "Add comment" : "Edit comment", systemImage: "text.bubble") { state.openCapture(capture.id, focus: "comment") }
        Button(capture.reminderAt == nil ? "Add reminder" : "Edit reminder", systemImage: "bell") { state.openCapture(capture.id, focus: "reminder") }
        CaptureReturnToInboxMenuItem(state: state, capture: capture)
        CaptureTaskConversionMenu(state: state, capture: capture)
        CaptureProjectMenu(state: state, capture: capture)
        if capture.isTask {
            CaptureTaskFocusMenuItems(state: state, capture: capture)
            Button("Add task attachments", systemImage: "paperclip") { state.openCapture(capture.id, focus: "task") }
            Button(capture.isCompleted ? "Mark incomplete" : "Complete task", systemImage: "checkmark.circle") { state.toggleTaskCompletion(capture) }
        }
        Divider()
        if showsParentTask, let parentID = capture.parentTaskID {
            Button("Open parent task", systemImage: "arrow.turn.up.left") { state.openCapture(parentID, focus: "task") }
                .accessibilityIdentifier("capture-parent-task-menu-\(capture.id.uuidString)")
        }
        if allowsMinimization {
            Button(capture.isMinimized ? "Expand capture" : "Minimize capture", systemImage: capture.isMinimized ? "chevron.down" : "chevron.up") { state.toggleMinimized(capture) }
        }
        Button("Show capture day", systemImage: "calendar") { state.showCaptureDay(capture) }
        CaptureArchiveMenuItem(state: state, capture: capture)
        if includesRemoval {
            Button("Move to Recently Deleted", systemImage: "trash", role: .destructive) { state.requestRemoval(capture) }
        }
    }
}

/// Project and parent archives are inherited. Offer the owning restoration
/// route rather than claiming a child-only restore can make the card active.
@MainActor
struct CaptureArchiveMenuItem: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject private var workspace: WorkspaceStore

    init(state: AppState, capture: Capture) {
        self.state = state; self.capture = capture
        _workspace = ObservedObject(wrappedValue: state.workspace)
    }

    private var archived: Bool { workspace.isCaptureArchived(capture, in: state.store.captures) }
    private var unavailable: Bool {
        state.isNavigationBlocked || state.isArchiveOperationRunning || state.removingCaptureID != nil
    }

    var body: some View {
        Group {
            if let project = ExplorerQuery.project(of: capture, in: state.store.captures),
               workspace.isProjectArchived(project) {
                Button("Manage archived project…", systemImage: "archivebox") {
                    state.presentProjectManagement(project: project)
                }
            } else if let parentID = capture.parentTaskID,
                      let parent = state.store.captures.first(where: { $0.id == parentID }),
                      workspace.isCaptureArchived(parent, in: state.store.captures) {
                Button("Restore parent task…", systemImage: "arrow.uturn.backward") {
                    state.requestCardManagement(captures: [parent], notes: [], action: .restore)
                }
            } else {
                Button(archived ? "Restore from archive…" : "Archive…", systemImage: archived ? "arrow.uturn.backward" : "archivebox") {
                    state.requestCardManagement(captures: [capture], notes: [], action: archived ? .restore : .archive)
                }
            }
        }.disabled(unavailable)
            .accessibilityIdentifier("capture-archive-menu-" + capture.id.uuidString)
    }
}

@MainActor
struct CaptureTaskConversionButton: View {
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var visualLabel: String? = nil
    var body: some View {
        BuddyIconButton(symbol: "checkmark.square", title: "Turn into task", visualLabel: visualLabel) { state.convertToTask(capture) }
            .accessibilityLabel("Turn \(capture.title) into a task")
            .accessibilityHint("Keeps the captured content, note and reminder")
            .accessibilityIdentifier("capture-convert-to-task-\(capture.id.uuidString)")
            .disabled(state.removingCaptureID == capture.id)
    }
}

@MainActor
struct CaptureTaskConversionMenu: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var body: some View {
        if !capture.isTask {
            Button { state.convertToTask(capture) } label: { Label("Turn into task", systemImage: "checkmark.circle") }
                .accessibilityLabel("Turn \(capture.title) into a task")
                .accessibilityIdentifier("capture-convert-to-task-menu-\(capture.id.uuidString)")
                .disabled(state.removingCaptureID == capture.id)
        }
    }
}

@MainActor
struct TaskStatusButton: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    private var label: String { capture.isCompleted ? "Completed" : "Task" }
    var body: some View {
        Button { state.toggleTaskCompletion(capture) } label: {
            TaskCompletionSwitchLabel(isCompleted: capture.isCompleted)
        }.buttonStyle(.plain).buddyHelp(capture.isCompleted ? "Mark incomplete" : "Mark completed")
            .accessibilityLabel("\(label): \(capture.title)")
            .accessibilityHint(capture.isCompleted ? "Mark this task incomplete" : "Mark this task completed")
            .accessibilityValue(label).accessibilityIdentifier("capture-task-status-\(capture.id.uuidString)")
            .accessibilityAddTraits(capture.isCompleted ? .isSelected : [])
    }
}

/// Existing focus operations move with the secondary actions; this menu never
/// creates another timer, session coordinator, or persistent editing state.
@MainActor struct CaptureTaskFocusMenuItems: View {
    let state: AppState
    @ObservedObject var capture: Capture
    private var running: Bool { capture.taskPlanning?.focusSession?.isRunning == true }
    private var title: String {
        if running { return "Pause focus" }
        if let session = capture.taskPlanning?.focusSession,
           let duration = capture.taskPlanning?.effortMinutes,
           session.remainingSeconds > 0 && session.remainingSeconds < TimeInterval(duration * 60) { return "Resume focus" }
        return "Start focus"
    }
    var body: some View {
        Button(capture.taskPlanning?.effortMinutes == nil ? "Set focus time" : "Focus and schedule task", systemImage: "timer") {
            state.openCapture(capture.id, focus: "task")
        }
        if capture.taskPlanning?.effortMinutes != nil, !capture.isCompleted {
            Button(title, systemImage: running ? "pause" : "play") { _ = state.toggleTaskFocus(capture) }
                .accessibilityIdentifier("task-focus-menu-\(capture.id.uuidString)")
        }
    }
}
