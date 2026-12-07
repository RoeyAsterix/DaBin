import SwiftUI

/// Media keeps its preview when promoted to a task or attached to one.
/// Text-only notes remain compact rather than gaining an empty hero.
enum ExplorerCaptureCardPresentation {
    @MainActor static func hasLargePreview(capture: Capture, store: CaptureStore) -> Bool {
        CaptureCardPreviewPolicy.primaryCapture(store: store, capture: capture) != nil
    }

    static func previewHeight(for width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return 112 }
        return min(160, max(96, width * 0.5))
    }
}

/// A real width-dependent height without GeometryReader state or a resize loop.
/// The single cached thumbnail fits its complete content inside this surface.
struct ExplorerCapturePreviewLayout: Layout {
    var factor: CGFloat = 1
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width ?? 320
        let width = proposedWidth.isFinite ? max(0, proposedWidth) : 320
        let safeFactor = factor.isFinite && factor > 0 ? factor : 1
        let height = ExplorerCaptureCardPresentation.previewHeight(for: width / safeFactor) * safeFactor
        return CGSize(width: width, height: min(192, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
        }
    }
}

/// Preserves one lifetime for native actions. Caption cards place them above
/// full-width content; shelf cards can keep an adaptive inline header.
struct CaptureCardHeaderLayout: Layout {
    var minimumLeadingWidth: CGFloat = 120
    var spacing: CGFloat = 6
    var actionsAboveContent = false

    private func arrangement(width proposed: CGFloat?, subviews: Subviews)
        -> (width: CGFloat, leading: CGSize, actions: CGSize, stacked: Bool) {
        guard subviews.count == 2 else {
            return (proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0, .zero, .zero, false)
        }
        let idealActions = subviews[1].sizeThatFits(.unspecified)
        let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil }
            ?? (minimumLeadingWidth + spacing + idealActions.width)
        let stacked = actionsAboveContent || width - idealActions.width - spacing < minimumLeadingWidth
        let actions = subviews[1].sizeThatFits(ProposedViewSize(width: min(width, idealActions.width), height: nil))
        let leading = subviews[0].sizeThatFits(ProposedViewSize(
            width: stacked ? width : max(0, width - actions.width - spacing), height: nil))
        return (width, leading, actions, stacked)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let value = arrangement(width: proposal.width, subviews: subviews)
        return CGSize(width: value.width, height: value.stacked
            ? value.leading.height + spacing + value.actions.height
            : max(value.leading.height, value.actions.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let value = arrangement(width: bounds.width, subviews: subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX,
                                     y: bounds.minY + (actionsAboveContent ? value.actions.height + spacing : 0)), anchor: .topLeading,
                          proposal: ProposedViewSize(value.leading))
        subviews[1].place(at: CGPoint(x: bounds.maxX - value.actions.width,
                                     y: value.stacked && !actionsAboveContent ? bounds.minY + value.leading.height + spacing : bounds.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(value.actions))
    }
}

/// Measure and place one set of controls. Alternate ViewThatFits branches
/// created separate trail/popover lifetimes inside the live lazy capture list.
struct ExplorerCaptureActionsLayout: Layout {
    private let spacing: CGFloat = 6

    private func arrangement(width proposedWidth: CGFloat?, subviews: Subviews)
        -> (width: CGFloat, sizes: [CGSize], stacked: Bool) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let intrinsic = ideal.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, ideal.count - 1))
        let width = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil } ?? intrinsic
        let stacked = ideal.count > 1 && intrinsic > width
        let sizes = subviews.enumerated().map { index, view in
            view.sizeThatFits(ProposedViewSize(width: stacked ? width : min(width, ideal[index].width), height: nil))
        }
        return (width, sizes, stacked)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = arrangement(width: proposal.width, subviews: subviews)
        let height = layout.stacked
            ? layout.sizes.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, layout.sizes.count - 1))
            : layout.sizes.map(\.height).max() ?? 0
        return CGSize(width: layout.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (index, view) in subviews.enumerated() {
            let size = layout.sizes[index]
            let x = index == 0 ? bounds.minX : bounds.maxX - size.width
            view.place(at: CGPoint(x: x, y: layout.stacked ? y : bounds.midY - size.height / 2),
                       anchor: .topLeading, proposal: ProposedViewSize(size))
            if layout.stacked { y += size.height + spacing }
        }
    }
}

@MainActor struct ExplorerCaptureRow: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var workspace: WorkspaceStore
    @ObservedObject var capture: Capture
    var focus: FocusState<UUID?>.Binding
    var showsInspector = false
    let select: () -> Void
    @Environment(\.daBinAccent) private var accent
    private var projectName: String? { ExplorerQuery.project(of: capture, in: state.store.captures) }
    private var title: String { CaptureCardPreviewPolicy.title(capture) }

    private func openContent() {
        select()
        if !CaptureCardInteraction.previewsInInspector(showsInspector) { state.openCapture(capture.id) }
    }

    var body: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle.usesRoundedSurfaces) { cardContent }
    }

    private var cardContent: some View {
        let header = CaptureCardHeader(state: state, capture: capture,
                              open: openContent, select: select) {
                CaptionSelectionButton(state: state, captures: [capture])
            } actions: {
                DaBinMenu(.capture) { ExplorerCaptureActions(state: state, workspace: workspace, capture: capture) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .foregroundStyle(Palette.muted).accessibilityLabel("Actions for \(title)")
                    .accessibilityIdentifier("explorer-more-\(capture.id.uuidString)").buddyHelp("Item actions")
            }
        return Group {
            if workspaceStyle.usesRoundedSurfaces {
                BubbleCardFace(header: header) {
                    CaptureCardMedia(state: state, capture: capture, compact: capture.isMinimized,
                        previewIdentifier: "explorer-preview-\(capture.id.uuidString)",
                        open: { _ in openContent() }, select: select)
                } details: { cardDetails(includeMedia: false) }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    header
                    cardDetails(includeMedia: true)
                }
            }
        }.captureCardPadding(style: workspaceStyle, role: capture.isTask ? .task : .card, classic: 12)
            .captureCardOpenBackground(state: state, capture: capture,
                                      open: openContent, select: select)
            .projectCardBackground(workspace: workspace, projectName: projectName, cornerRadius: 12,
                                   baseColor: workspace.selectedCaptureID == capture.id ? Palette.soft : Palette.surface, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
            .projectCardFrame(workspace: workspace, projectName: projectName, activeProject: state.libraryProject,
                              cornerRadius: 12, fallbackColor: workspace.selectedCaptureID == capture.id ? accent.opacity(0.45) : Palette.line,
                              fallbackWidth: 1)
            .daBinContextMenu(.capture) { ExplorerCaptureActions(state: state, workspace: workspace, capture: capture) }
            .taskAttachmentDropTarget(state: state, task: capture)
    }

    @ViewBuilder private func cardDetails(includeMedia: Bool) -> some View {
            CaptureCardContent(state: state, capture: capture, compact: capture.isMinimized, showsMedia: includeMedia,
                openIdentifier: "workspace-item-\(capture.id.uuidString)",
                previewIdentifier: "explorer-preview-\(capture.id.uuidString)",
                open: openContent, select: select)
                .focusable().focused(focus, equals: capture.id)
                .accessibilityAddTraits(workspace.selectedCaptureID == capture.id ? .isSelected : [])
            CaptureProjectPriorityHeader(state: state, capture: capture, category: category) {
                if capture.isTask { taskCompletion }
            }
            if capture.parentTaskID != nil {
                Label("Task attachment", systemImage: "paperclip")
                    .font(.system(size: zoom.fontSize(10))).foregroundStyle(Palette.muted).allowsHitTesting(false)
            }
            CaptureConversionUndo(state: state, capture: capture)
    }

    private var category: String {
        capture.isTask ? (capture.isCompleted ? "Completed" : "Task") : captureTypeLabel(capture.kind)
    }

    private var taskCompletion: some View {
        Button { state.toggleTaskCompletion(capture) } label: {
            TaskCompletionSwitchLabel(isCompleted: capture.isCompleted, showsActionLabel: true)
        }.buttonStyle(.plain).accessibilityLabel(capture.isCompleted ? "Reopen task" : "Complete task")
            .accessibilityValue(capture.isCompleted ? "Completed" : "Open")
            .accessibilityIdentifier("explorer-task-status-\(capture.id.uuidString)")
    }
}

@MainActor struct ExplorerInspector: View {
    @ObservedObject var state: AppState
    @ObservedObject var workspace: WorkspaceStore
    @ObservedObject var capture: Capture
    let height: CGFloat
    var compactHeader = false
    var showsProjectDetails = false
    @Environment(\.daBinAccent) private var accent

    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle

    private var inspectedExchange: AIWorkMetadata? {
        workspaceStyle.usesOrbitBehavior && showsProjectDetails ? capture.aiWork : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CaptureProjectPickerButton(state: state, capture: capture)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .top) {
                    Text(capture.title).font(.system(size: compactHeader ? 18 : 26, weight: .semibold, design: .rounded))
                        .lineLimit(compactHeader ? 3 : nil)
                        .accessibilityIdentifier("explorer-inspector-title")
                        .buddyHelp(capture.title)
                        .captureDragSource(state: state, capture: capture)
                    Spacer(minLength: 6)
                    DaBinMenu(.capture) {
                        ExplorerCaptureActions(state: state, workspace: workspace, capture: capture,
                                               includesInspectorButtons: false)
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 19)).frame(width: 28, height: 28)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Actions for selected capture").buddyHelp("Item actions")
                }
                CaptureTaskPriorityTag(capture: capture)
                HStack(spacing: 6) {
                    CaptureTrailView(state: state, capture: capture)
                    Spacer(minLength: 0)
                    Text(captureClock(capture))
                }.font(.system(size: 11)).foregroundStyle(Palette.muted)
                if capture.isTask { TaskFocusControls(state: state, capture: capture, compact: false) }
                if let work = inspectedExchange {
                    OrbitProjectReceiptInspector(state: state, capture: capture, work: work,
                        previewHeight: max(120, min(520, height * 0.6)))
                } else if showsProjectDetails, capture.voiceMetadata != nil {
                    VoiceCaptionDetailView(state: state, capture: capture)
                } else if capture.attachmentRelativePath != nil {
                    if state.store.managedURL(for: capture) != nil {
                        let previewHeight = max(120, min(520, height * 0.6))
                        Group {
                            if showsProjectDetails {
                                TaskAttachmentPreview(store: state.store, capture: capture, height: previewHeight,
                                                      onOpenOriginal: { state.openOriginal(capture) })
                            } else {
                                DetailPreview(store: state.store, capture: capture, height: previewHeight,
                                              onOpenOriginal: { state.openOriginal(capture) })
                            }
                        }.captureDragSource(state: state, capture: capture)
                    } else {
                        Label("Saved file unavailable. Your capture details are still here.", systemImage: "doc.badge.ellipsis")
                            .font(.system(size: 13)).foregroundStyle(Palette.muted)
                    }
                }
                if inspectedExchange == nil, !showsProjectDetails || capture.voiceMetadata == nil,
                   let text = WorkspaceQuery.plainText(capture) {
                    Text(text).font(.system(size: 14)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                if !capture.comment.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Comment", systemImage: "text.bubble").font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                        Text(capture.comment).font(.system(size: 13)).textSelection(.enabled)
                    }
                }
                if showsProjectDetails, let plan = capture.taskPlanning, !plan.checklist.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(plan.checklist) { step in
                            Label(step.text, systemImage: step.isCompleted ? "checkmark.square" : "square")
                        }
                    }.font(.system(size: 13))
                }
                if showsProjectDetails, capture.isTask {
                    let attachments = state.store.attachments(for: capture)
                    if capture.attachmentRelativePath == nil,
                       let media = CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: attachments),
                       media.id != capture.id {
                        let previewHeight = max(120, min(520, height * 0.6))
                        if workspaceStyle.usesOrbitBehavior, let work = media.aiWork, AIWorkFileRetention(capture: media).isFileOutput {
                            AIWorkFilePreview(state: state, item: media, version: state.store.aiWorkThreadHistory(for: work).version(for: media),
                                expanded: true, openPreview: { state.openAIWorkThread(media.id) }, maximumMediaHeight: previewHeight)
                        } else {
                            TaskAttachmentPreview(store: state.store, capture: media, height: previewHeight,
                                                  onOpenOriginal: { state.openOriginal(media) })
                        }
                    }
                    CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments)
                }
                HStack {
                    if capture.isTask { TaskStatusButton(state: state, capture: capture) }
                    Button("Details", systemImage: "slider.horizontal.3") { state.openCaptureDetails(capture.id) }
                        .accessibilityIdentifier("explorer-open-details")
                    Spacer(minLength: 0)
                    CaptureCopyButton(state: state, captures: [capture])
                }.font(.system(size: 12)).foregroundStyle(accent)
                if let reminder = capture.reminderAt {
                    Label(reminder.formatted(date: .abbreviated, time: .shortened), systemImage: "bell")
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                if let parentID = capture.parentTaskID, let parent = state.store.captures.first(where: { $0.id == parentID }) {
                    Button { state.openCapture(parentID) } label: { Label("Attached to \(parent.title)", systemImage: "paperclip") }
                        .font(.system(size: 12)).lineLimit(2)
                }
                if let url = state.store.managedURL(for: capture) {
                    VStack(alignment: .leading, spacing: 5) {
                        Button("Reveal saved file", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .font(.system(size: 12))
                        DisclosureGroup("Saved location") {
                            Text(url.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted).textSelection(.enabled)
                                .accessibilityLabel("Saved path, \(url.path)")
                        }.font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                }
                Text("Captured \(prettyDay(capture.captureDay))")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }.padding(compactHeader ? 14 : 20).frame(maxWidth: .infinity, alignment: .leading)
        }.id(capture.id)
    }
}

@MainActor struct ExplorerCaptureActions: View {
    @ObservedObject var state: AppState
    @ObservedObject var workspace: WorkspaceStore
    @ObservedObject var capture: Capture
    var includesInspectorButtons = true
    var taskConversion: (() -> Void)? = nil
    var body: some View {
        CaptureActionMenuLayout(captureID: capture.id) {
            if includesInspectorButtons {
                DaBinMenuAction("Copy", systemImage: "doc.on.doc") { state.copyCapturesToClipboard([capture]) }
            }
            if capture.isTask {
                DaBinMenuAction(capture.isCompleted ? "Mark incomplete" : "Complete task", systemImage: "checkmark.circle") { state.toggleTaskCompletion(capture) }
            } else {
                DaBinMenuAction("Make task", systemImage: "checkmark.circle") {
                    if let taskConversion { taskConversion() } else { state.convertToTask(capture) }
                }
            }
        } editing: {
            CaptionTitleMenuItem(state: state, capture: capture)
            DaBinMenuAction("Comment", systemImage: "text.bubble") { state.openCapture(capture.id, focus: "comment") }
            DaBinMenuAction("Reminder", systemImage: "bell") { state.openCapture(capture.id, focus: "reminder") }
            if capture.isTask {
                CaptureTaskFocusMenuItems(state: state, capture: capture)
            } else if capture.parentTaskID == nil {
                TaskAttachmentMenu(state: state, capture: capture)
            }
        } organizing: {
            CaptureProjectMenu(state: state, capture: capture)
            CaptureReturnToInboxMenuItem(state: state, capture: capture)
            DaBinMenuAction(workspace.shelfCaptureIDs.contains(capture.id) ? "Remove from shelf; keep capture" : "Add to shelf", systemImage: "tray") {
                do { try workspace.setOnShelf([capture.id], included: !workspace.shelfCaptureIDs.contains(capture.id)) }
                catch { state.reportFailure(error.localizedDescription) }
            }
            CaptureArchiveMenuItem(state: state, capture: capture)
        } files: {
            if includesInspectorButtons {
                DaBinMenuAction("Open details", systemImage: "rectangle.and.text.magnifyingglass") { state.openCaptureDetails(capture.id) }
            }
            if let work = capture.aiWork {
                AIWorkSourceAction(state: state, work: work)
                CodexCurrentFileAction(state: state, capture: capture)
            }
            if capture.attachmentRelativePath != nil || capture.kind == .link {
                DaBinMenuAction("Open in default app", systemImage: "arrow.up.forward.square") { state.openOriginal(capture) }
            }
            if capture.attachmentRelativePath != nil {
                DaBinMenuAction("Reveal saved file", systemImage: "folder") {
                    guard let url = state.store.managedURL(for: capture) else {
                        state.reportFailure("The saved file is unavailable. Your capture details are kept."); return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                DaBinMenuAction("Copy saved path", systemImage: "link") {
                    do { try WorkspaceClipboard.copyManagedPath(capture, store: state.store); state.status = AppStatusMessage(text: "Saved path copied.", severity: .success) }
                    catch { state.reportFailure(error.localizedDescription) }
                }
            }
            if WorkspaceQuery.plainText(capture) != nil {
                DaBinMenuAction("Copy as plain text", systemImage: "text.alignleft") {
                    do { try WorkspaceClipboard.copyPlainText(capture); state.status = AppStatusMessage(text: "Plain text copied.", severity: .success) }
                    catch { state.reportFailure(error.localizedDescription) }
                }
            }
            DaBinMenuAction("Source and file details", systemImage: "info.circle") { state.openCapture(capture.id, focus: "details") }
        } removal: {
            Divider()
            DaBinMenuAction("Move to Recently Deleted…", systemImage: "trash", role: .destructive) { state.requestRemoval(capture) }
        }
    }

}

@MainActor struct ExplorerProjectPicker: View {
    @ObservedObject var state: AppState
    @ObservedObject var workspace: WorkspaceStore
    @State private var summaryCache: ProjectWorkspaceSummaryCache
    @State private var presented = false
    @State private var dragHovered = false
    @FocusState private var focused: Bool
    private let compact: Bool
    private let usesSearchScope: Bool
    private let presentationTitle: String?
    private var selectedProject: String? { usesSearchScope ? state.searchProject : state.libraryProject }
    private var unfiledOnly: Bool { usesSearchScope ? state.searchUnfiledOnly : workspace.explorerUnfiledOnly }
    private var title: String { presentationTitle ?? selectedProject ?? (unfiledOnly ? "Unfiled" : "All projects") }
    private var headerColorHex: String? {
        if let presentationTitle {
            // Walkthrough examples never read the user's real project color.
            return presentationTitle == WalkthroughExample.projectName ? WorkspaceStore.defaultProjectColorHex : nil
        }
        return workspace.projectColorHex(for: selectedProject)
    }
    private var symbol: String {
        selectedProject != nil ? "folder.fill" : unfiledOnly ? "tray" : "square.stack.3d.up"
    }
    init(state: AppState, workspace: WorkspaceStore, compact: Bool = false, usesSearchScope: Bool = false,
         presentationTitle: String? = nil) {
        self.state = state; self.workspace = workspace
        self.compact = compact; self.usesSearchScope = usesSearchScope
        self.presentationTitle = presentationTitle
        _summaryCache = State(initialValue: ProjectWorkspaceSummaryCache(store: state.store, workspace: workspace))
    }
    var body: some View {
        let summary = presentationTitle == nil ? selectedProject.map { summaryCache.summary(for: $0) } : nil
        let projectColor = summary.map { ProjectColorChoice.color(for: $0.colorHex) }
        let countLabel = workspace.mode == .collection ? summary.map {
            "\($0.itemCount.formatted()) \($0.itemCount == 1 ? "item" : "items")"
        } : nil
        Button { presented.toggle() } label: {
            if compact {
                HeaderProjectChipLabel(title: title, colorHex: headerColorHex,
                    unfiled: presentationTitle == nil && unfiledOnly, highlighted: presented || dragHovered)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 14)).foregroundStyle(projectColor ?? Palette.muted)
                        .frame(width: 29, height: 29)
                        .background((projectColor ?? Palette.surface).opacity(projectColor == nil ? 1 : 0.14),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder((projectColor ?? Palette.line).opacity(projectColor == nil ? 1 : 0.7)))
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(title).font(.system(size: 18, weight: .semibold, design: .rounded))
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Palette.muted)
                        }
                        if let countLabel {
                            Text(countLabel).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
        }.buttonStyle(.plain).foregroundStyle(Palette.foreground).focused($focused)
            .buddyHelp("\(title) · Choose a project or drag items onto a project")
            .accessibilityLabel("Project, \(title)").accessibilityIdentifier("workspace-project-picker")
            .disabled(state.isNavigationBlocked)
            .accessibilityValue(countLabel ?? "")
            .onDrop(of: ExplorerTransfer.acceptedTypeIdentifiers, isTargeted: $dragHovered) { _ in false }
            .task(id: dragHovered) {
                guard dragHovered, !state.isNavigationBlocked else { return }
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled && dragHovered && !state.isNavigationBlocked { presented = true }
            }
            .daBinPopover(isPresented: $presented, arrowEdge: .bottom, floatingChoices: true, handlesMenuKeys: true) {
                ProjectPickerPanel(state: state, selectedProject: selectedProject, allowsAll: true,
                    allSelected: selectedProject == nil && !unfiledOnly, allowsDrop: true,
                    validateSelection: {
                        guard !state.isNavigationBlocked else {
                            throw WorkspaceError.unavailable("Finish the current interaction before choosing a project.")
                        }
                    }, onSelect: { name, all in
                        if usesSearchScope {
                            if name == nil && !all { state.searchUnfiledProject() }
                            else { state.selectSearchProject(name) }
                            return
                        }
                        guard state.navigateProject(name, unfiledOnly: name == nil && !all) else {
                            throw WorkspaceError.unavailable(workspace.error
                                ?? "Finish the current interaction before choosing a project.")
                        }
                    }, onDismiss: { presented = false; focused = true })
                    .hoverTooltips()
            }
            .daBinTutorialAnchor(.projectPicker)
    }
}
