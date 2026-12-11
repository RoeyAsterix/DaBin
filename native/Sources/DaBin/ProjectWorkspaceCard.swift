import SwiftUI

/// Visual role is separate from the immutable file/content type. A PDF turned
/// into a task stays a PDF; pasted text is not inferred to be an authored note.
enum ProjectCardRole: String {
    case task, note, capture

    @MainActor init(item: ProjectWorkspaceItem) {
        switch item {
        case .note: self = .note
        case .capture(let capture): self = capture.isTask ? .task : .capture
        }
    }

    var title: String {
        switch self { case .task: return "Task"; case .note: return "Note"; case .capture: return "Capture" }
    }

    var symbol: String {
        switch self { case .task: return "checklist"; case .note: return "square.and.pencil"; case .capture: return "viewfinder" }
    }
}

/// Only typography and the media proposal depend on a zoom tick. Keep that
/// observation below the card's controls and content resolution, so changing
/// scale does not recreate their actions, focus bindings or receipt text.
private struct ProjectWorkspaceZoomFont: ViewModifier {
    @Environment(\.workspaceZoom) private var zoom
    let size: CGFloat
    var weight: Font.Weight? = nil
    var design: Font.Design = .default

    func body(content: Content) -> some View {
        content.font(.system(size: zoom.fontSize(size), weight: weight, design: design))
    }
}

private struct ProjectWorkspaceZoomLineSpacing: ViewModifier {
    @Environment(\.workspaceZoom) private var zoom
    let points: CGFloat

    func body(content: Content) -> some View {
        content.lineSpacing(zoom.lineSpacing(points))
    }
}

private struct ProjectWorkspaceZoomPreview<Content: View>: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var loadedAspect: CGFloat?
    let content: Content
    var compact = false
    let fallbackAspect: CGFloat
    var previewFocused = false

    var body: some View {
        CaptureCardMediaLayout(compact: compact, factor: zoom.factor,
            bubbleAspect: workspaceStyle.usesRoundedSurfaces ? loadedAspect ?? fallbackAspect : nil,
            previewFocused: previewFocused) { content }
            .onPreferenceChange(CaptureThumbnailAspect.self) { loadedAspect = $0 }
    }
}

/// Keep one set of header controls mounted as the title gains its own line.
/// Narrow columns with enlarged type must not split filenames into fragments.
private struct ProjectLobbyHeader<Content: View>: View {
    @Environment(\.workspaceZoom) private var zoom
    @ViewBuilder let content: () -> Content
    var body: some View {
        ProjectLobbyHeaderLayout(minimumTitleWidth: max(120, zoom.fontSize(120))) { content() }
    }
}

private struct ProjectLobbyHeaderLayout: Layout {
    let minimumTitleWidth: CGFloat
    private let spacing: CGFloat = 4

    private func frames(_ proposal: ProposedViewSize, _ views: Subviews) -> [CGRect] {
        guard views.count == 4 else { return [] }
        var sizes = views.map { $0.sizeThatFits(.unspecified) }
        let ideal = sizes.reduce(CGFloat.zero) { $0 + $1.width } + spacing * 3
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
        let available = max(0, width - sizes[0].width - sizes[2].width - sizes[3].width - spacing * 3)
        let stacked = available < minimumTitleWidth
        sizes[1] = views[1].sizeThatFits(.init(width: stacked ? width : available, height: nil))
        let controlsHeight = max(sizes[0].height, sizes[2].height, sizes[3].height)
        let rowHeight = stacked ? controlsHeight : max(controlsHeight, sizes[1].height)
        return [
            CGRect(x: 0, y: (rowHeight - sizes[0].height) / 2, width: sizes[0].width, height: sizes[0].height),
            CGRect(x: stacked ? 0 : sizes[0].width + spacing, y: stacked ? rowHeight + spacing : (rowHeight - sizes[1].height) / 2,
                   width: stacked ? width : available, height: sizes[1].height),
            CGRect(x: width - sizes[3].width - spacing - sizes[2].width, y: (rowHeight - sizes[2].height) / 2,
                   width: sizes[2].width, height: sizes[2].height),
            CGRect(x: width - sizes[3].width, y: (rowHeight - sizes[3].height) / 2, width: sizes[3].width, height: sizes[3].height)
        ]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let boxes = frames(proposal, subviews)
        return CGSize(width: boxes.map(\.maxX).max() ?? 0, height: boxes.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, box) in zip(subviews, frames(.init(bounds.size), subviews)) {
            view.place(at: CGPoint(x: bounds.minX + box.minX, y: bounds.minY + box.minY),
                       anchor: .topLeading, proposal: .init(box.size))
        }
    }
}

/// Title, selection and completion are independent 32-point targets. Real
/// media has a bounded preview; text grows only to the lines it actually uses.
@MainActor struct ProjectWorkspaceCard: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let state: AppState
    let item: ProjectWorkspaceItem
    let selected: Bool
    let compact: Bool
    let color: Color
    var focus: FocusState<String?>.Binding
    /// The project lobby leads with saved content; dense Contents rows keep
    /// their existing typography, packing and controls.
    var previewFocused = false
    var previewed = false
    var relatedApproval: Capture? = nil
    var inlineThreadExpanded = false
    var onToggleInlineThread: (() -> Void)? = nil
    var showsProducingPrompt = true
    let open: () -> Void
    let select: () -> Void
    let details: () -> Void
    let makeTask: () -> Void
    let drag: () throws -> [NSPasteboardWriting]
    var dragEnded: () -> Void = {}

    private var role: ProjectCardRole { ProjectCardRole(item: item) }
    private var completed: Bool { item.capture?.isTask == true && item.capture?.isCompleted == true }
    private var roleAccent: Color {
        switch role {
        case .task: return completed ? Palette.completed : Palette.task
        case .note: return Color(nsColor: .systemOrange)
        case .capture: return Palette.muted
        }
    }
    private var projectName: String? {
        switch item {
        case .capture(let capture): return ExplorerQuery.project(of: capture, in: state.store.captures)
        case .note(let note): return note.projectName
        }
    }
    private var excerpt: String {
        switch item {
        case .note(let note): return String(note.text.prefix(900)).trimmingCharacters(in: .whitespacesAndNewlines)
        case .capture(let capture): return CaptureCardPreviewPolicy.contentText(capture)
        }
    }
    private var checklist: [TaskChecklistItem] {
        item.capture?.isTask == true ? Array((item.capture?.taskPlanning?.checklist ?? []).prefix(2)) : []
    }

    var body: some View {
        Group {
            if let capture = item.capture {
                ObservedProjectCaptureCard(capture: capture, card: self)
                    .taskAttachmentDropTarget(state: state, task: capture)
            }
            else { content }
        }
        .environment(\.unifiedTaskActionControls, true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-card-\(item.id)")
    }

    fileprivate var content: some View {
        CaptureCardWidthLayout(fitsContent: !previewFocused && workspaceStyle.usesRoundedSurfaces && item.capture?.aiWork == nil) { cardContent }
    }

    private var cardContent: some View {
        let dateText = item.capture.map { captureReceiptText($0) } ?? item.date.formatted(date: .abbreviated, time: .shortened)
        let work = item.capture?.aiWork
        let deliverablePath = work?.path
        let category = item.capture.map { capture in
            if deliverablePath != nil && work?.operation == "referenced" { return "File reference" }
            if deliverablePath != nil && capture.kind == .text { return "File" }
            return capture.kind == .text ? "Text" : captureTypeLabel(capture.kind)
        } ?? "Notes"
        let attachments = item.capture.flatMap { $0.isTask ? state.store.attachments(for: $0) : nil } ?? []
        let media = item.capture.flatMap { CaptureCardPreviewPolicy.primaryCapture(capture: $0, attachments: attachments) }
        let text: String
        if deliverablePath != nil, let work { text = String(work.prompt.prefix(900)) }
        else { text = item.capture.map { CaptureCardPreviewPolicy.contentText($0, attachments: attachments) } ?? self.excerpt }
        let heading = deliverablePath.map { ($0 as NSString).lastPathComponent }
            ?? item.capture.flatMap { CaptureCardPreviewPolicy.heading(for: $0, hasPreview: media != nil, excerpt: text) }
        let primaryText = heading ?? (text.isEmpty ? item.title : text)
        let header = CaptureCardHeader(state: state, capture: item.capture,
                              customTitleDrag: NativeCardDrag(identity: item.id, items: drag, ended: dragEnded),
                              resolvedTitleExcerpt: text, open: open, select: select) {
                selectionButton
            } actions: {
                actionsMenu
            }
        return Group {
            if previewFocused {
                VStack(alignment: .leading, spacing: 6) {
                    ProjectLobbyHeader {
                        selectionButton
                        if item.capture.flatMap(CaptureCardPreviewPolicy.cardTitle) != nil {
                            header.identityLabel
                        } else if let capture = item.capture {
                            // The lobby always names its content before the preview,
                            // including imported files and captures converted to tasks.
                            let title = capture.isTask ? item.title
                                : capture.originalFilename ?? work?.cardHeading ?? item.title
                            lobbyTitle(title, isFilename: !capture.isTask && title == capture.originalFilename, identifier: (work == nil ? "project-lobby-title-" : "orbit-file-name-")
                                       + capture.id.uuidString)
                        } else if case .note = item {
                            lobbyTitle(item.title, identifier: "project-note-title-" + item.id)
                        }
                        HStack(spacing: 0) { header.shelfPin }
                        actionsMenu
                    }
                    lobbyControls(attachments: attachments, media: media)
                    if let capture = item.capture, let work, workspaceStyle.usesOrbitBehavior {
                        OrbitReceiptNodes(state: state, capture: capture, work: work,
                            tint: ThemeSettings.accentColor(for: state.workspace.projectColorHex(for: projectName) ?? WorkspaceStore.defaultProjectColorHex),
                            unframedOutput: true, showsPrompt: showsProducingPrompt && onToggleInlineThread == nil,
                            showsLinkedTask: false) { preview(media: capture) }
                    } else if let capture = item.capture, work != nil {
                        preview(media: capture)
                    } else if let media { preview(media: media) }
                    cardDetails(dateText: dateText, category: category, attachments: attachments, media: media,
                                text: text, heading: heading, primaryText: primaryText, includesControlsAndReceipt: false)
                    lobbyFooter(dateText: dateText, category: category)
                }
            } else if let capture = item.capture, let work, workspaceStyle.usesOrbitBehavior {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: previewFocused ? .top : .center, spacing: 4) {
                        selectionButton
                        header.identityLabel
                        Spacer(minLength: 0)
                        header.shelfPin
                        actionsMenu
                    }
                    OrbitReceiptNodes(state: state, capture: capture, work: work,
                                      tint: ThemeSettings.accentColor(for: state.workspace.projectColorHex(for: projectName) ?? WorkspaceStore.defaultProjectColorHex),
                                      unframedOutput: previewFocused,
                                      showsPrompt: showsProducingPrompt && onToggleInlineThread == nil) {
                        preview(media: capture)
                    }
                    if previewFocused && !showsProducingPrompt || onToggleInlineThread != nil {
                        if let filename = capture.originalFilename ?? work.path.map({ ($0 as NSString).lastPathComponent }) {
                            Button { CaptureCardInteraction.perform(select: select, open: open) } label: {
                                Text(verbatim: filename).daBinFont(14, weight: .semibold, design: workspaceStyle == .devin ? .monospaced : .default)
                                    .foregroundStyle(workspaceStyle == .devin ? Palette.devLink : .primary)
                                    .lineLimit(2).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .buddyHelp("Preview this saved file · Drag to copy the file")
                                .nativeContentDrag(identity: item.id, label: filename, items: drag,
                                    onError: { state.reportFailure($0.localizedDescription) }, onEnd: dragEnded)
                                .accessibilityIdentifier("orbit-file-name-" + capture.id.uuidString)
                        }
                    }
                    if let approved = capture.aiApproval != nil ? capture : relatedApproval {
                        AIWorkApprovalBadge(state: state, displayed: capture, approved: approved)
                    }
                    AIWorkCardActions(state: state, capture: capture,
                                      conversationTitle: onToggleInlineThread == nil ? "Chat" : "Full conversation")
                    BuddyActionFlow(spacing: 6) {
                        receiptLabel(dateText, category: category)
                        aiTaskAction(capture, work: work)
                        if let onToggleInlineThread {
                            Button(action: onToggleInlineThread) {
                                Label(inlineThreadExpanded ? "Close thread" : "Open thread",
                                      systemImage: inlineThreadExpanded ? "chevron.up" : "chevron.down")
                                    .daBinFont(13, weight: .medium)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(DaBinActionButtonStyle(selected: inlineThreadExpanded, compact: true))
                            .accessibilityLabel(inlineThreadExpanded ? "Close thread" : "Open thread")
                            .accessibilityValue(inlineThreadExpanded ? "Expanded" : "Collapsed")
                            .accessibilityIdentifier("orbit-file-thread-toggle-" + capture.id.uuidString)
                        }
                    }
                    if capture.isTask {
                        cardDetails(dateText: dateText, category: category, attachments: attachments, media: media,
                                    text: text, heading: heading, primaryText: primaryText)
                    }
                }
            } else if let capture = item.capture, let work {
                VStack(alignment: .leading, spacing: 8) {
                    header
                    preview(media: capture)
                    AIWorkCardActions(state: state, capture: capture)
                    if let approved = capture.aiApproval != nil ? capture : relatedApproval {
                        AIWorkApprovalBadge(state: state, displayed: capture, approved: approved)
                    }
                    cardDetails(dateText: dateText, category: category, attachments: attachments, media: media,
                                text: text, heading: heading, primaryText: primaryText)
                    HStack(spacing: 2) {
                        ViewThatFits(in: .horizontal) {
                            receiptLabel(dateText, category: category).fixedSize()
                            Text(verbatim: compactAIReceipt(capture))
                                .modifier(ProjectWorkspaceZoomFont(size: 11))
                                .foregroundStyle(Palette.muted)
                                .lineLimit(1)
                                .accessibilityLabel(dateText)
                                .accessibilityIdentifier("project-receipt-\(item.id)")
                        }
                        .buddyHelp(dateText)
                        Spacer(minLength: 0)
                        aiTaskAction(capture, work: work)
                    }
                }
            } else if workspaceStyle.usesRoundedSurfaces {
                BubbleCardFace(header: header) {
                    if let media { preview(media: media) }
                } details: {
                    cardDetails(dateText: dateText, category: category, attachments: attachments, media: media,
                                text: text, heading: heading, primaryText: primaryText)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    header
                    if let media { preview(media: media) }
                    cardDetails(dateText: dateText, category: category, attachments: attachments, media: media,
                                text: text, heading: heading, primaryText: primaryText)
                }
            }
        }
        .captureCardPadding(style: workspaceStyle, role: role == .task ? .task : .card, classic: 12)
        .background {
            // Padding is a pointer target; the visible content and selection
            // controls already provide keyboard and accessibility actions.
            Button { CaptureCardInteraction.perform(select: select, open: open) } label: {
                Color.clear.contentShape(workspaceStyle.usesRoundedSurfaces
                    ? AnyShape(DaBinBubbleShape(role: role == .task ? .task : .card)) : AnyShape(Rectangle()))
            }.buttonStyle(.plain).focusable(false).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(role == .task ? "project-task-content-\(item.id)" : "project-content-\(item.id)")
        .background {
            if workspaceStyle.usesRoundedSurfaces {
                DaBinBubbleSurface(tint: color, role: role == .task ? .task : .card, highlighted: selected || previewed)
                    .modifier(BubbleCardMotionModifier(completed: completed, task: role == .task, tint: color))
            }
            else { (selected || previewed ? color.opacity(0.055) : Palette.surface) }
        }
        .overlay(alignment: .leading) {
            if workspaceStyle == .classic, role == .task { Rectangle().fill(roleAccent).frame(width: 3).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .clipShape(RoundedRectangle(cornerRadius: workspaceStyle.usesRoundedSurfaces ? 0 : 12))
        .overlay {
            if workspaceStyle == .classic {
                RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(selected ? 0.9 : 0.22), lineWidth: selected ? 2 : 0.8)
            }
        }
        .daBinContextMenu(.project) { itemActions }
        .bubbleMenuCard(item.id)
    }

    @ViewBuilder private func cardDetails(dateText: String, category: String, attachments: [Capture],
                                          media: Capture?, text: String, heading: String?, primaryText: String,
                                          includesControlsAndReceipt: Bool = true) -> some View {
            let hasCopy = item.capture.flatMap(CaptureCardPreviewPolicy.cardTitle) == nil
                || (media == nil && (!text.isEmpty && text != heading || role == .task && !checklist.isEmpty))
                if item.capture?.aiWork == nil && (workspaceStyle == .classic || hasCopy)
                    && (!previewFocused || media == nil) {
                    Button { CaptureCardInteraction.perform(select: select, open: open) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            if case .note(let note) = item, note.richTextRTFD != nil {
                                RichNotePreview(note: note).frame(height: compact ? 104 : 168)
                                    .clipped().allowsHitTesting(false)
                            } else if item.capture.flatMap(CaptureCardPreviewPolicy.cardTitle) == nil {
                                Text(primaryText)
                                    .modifier(ProjectWorkspaceZoomFont(size: media == nil ? 15 : 13,
                                        weight: role == .task || item.capture?.hasCustomTitle == true ? .semibold : .regular))
                                    .modifier(ProjectWorkspaceZoomLineSpacing(points: workspaceStyle.usesRoundedSurfaces && role == .note ? 1 : 2))
                                    .lineLimit(compact ? 4 : 6).strikethrough(completed)
                                    .foregroundStyle(completed ? Palette.muted : Palette.foreground)
                            }
                            if media == nil, let heading, !text.isEmpty, text != heading {
                                Text(text).modifier(ProjectWorkspaceZoomFont(size: 12)).lineLimit(compact ? 3 : 5)
                            }
                            if role == .task && media == nil {
                                ForEach(checklist) { entry in
                                    Label(entry.text, systemImage: entry.isCompleted ? "checkmark.square" : "square")
                                        .modifier(ProjectWorkspaceZoomFont(size: 12)).foregroundStyle(Palette.muted).lineLimit(2)
                                }
                            }
                        }.frame(minWidth: workspaceStyle.usesRoundedSurfaces ? 32 : nil, maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, minHeight: 32, alignment: .leading)
                            .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Open \(item.title)")
                        .accessibilityValue(text)
                        .accessibilityIdentifier("project-details-\(item.id)")
                        .nativeContentDrag(identity: item.id, label: item.title, items: drag,
                            onError: { state.reportFailure($0.localizedDescription) }, onEnd: dragEnded)
                }
            if item.capture?.aiWork != nil, media == nil {
                ForEach(checklist) { entry in
                    Label(entry.text, systemImage: entry.isCompleted ? "checkmark.square" : "square")
                        .modifier(ProjectWorkspaceZoomFont(size: 12)).foregroundStyle(Palette.muted).lineLimit(2)
                }
            }
            if let capture = item.capture {
                if capture.aiWork == nil || capture.isTask {
                    CaptureCardCommentPreview(state: state, capture: capture)
                }
                if includesControlsAndReceipt {
                    CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments)
                }
            }
            if includesControlsAndReceipt && (item.capture?.aiWork == nil || role == .task || projectName != state.libraryProject) {
                BuddyActionFlow(spacing: 6) {
                    if item.capture?.aiWork != nil {
                        if let projectName, projectName != state.libraryProject {
                            projectLabel(projectName)
                        }
                    } else if let projectName, !projectName.isEmpty {
                        ProjectReceiptLayout {
                            projectLabel(projectName)
                            receiptLabel(dateText, category: category)
                        }
                    } else {
                        receiptLabel(dateText, category: category)
                    }
                    if workspaceStyle == .classic, item.capture?.aiWork == nil {
                        Text(category).modifier(ProjectWorkspaceZoomFont(size: 10)).foregroundStyle(Palette.muted)
                            .lineLimit(1).fixedSize().accessibilityHidden(true)
                    }
                    if let capture = item.capture, capture.isTask {
                        CaptureTaskPriorityTag(capture: capture)
                        taskCompletionButton(capture)
                    }
                    if item.capture?.aiWork == nil { roleBadge }
                }
            }
    }

    /// The lobby has three stable regions: identity/actions, saved content, receipt.
    /// Controls wrap at narrow widths without creating empty full-width rows.
    private func lobbyTitle(_ title: String, isFilename: Bool = false, identifier: String) -> some View {
        Button { CaptureCardInteraction.perform(select: select, open: open) } label: {
            Text(verbatim: title)
                .modifier(ProjectWorkspaceZoomFont(size: 14, weight: .semibold, design: workspaceStyle == .devin && isFilename ? .monospaced : .default))
                .foregroundStyle(workspaceStyle == .devin && isFilename ? Palette.devLink : .primary)
                .lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .nativeContentDrag(identity: item.id, label: title, items: drag,
                onError: { state.reportFailure($0.localizedDescription) }, onEnd: dragEnded)
            .accessibilityIdentifier(identifier).buddyHelp(title)
    }

    private func lobbyControls(attachments: [Capture], media: Capture?) -> some View {
        BuddyActionFlow(spacing: 4) {
            if let capture = item.capture {
                if let work = capture.aiWork {
                    AIWorkCardActionItems(state: state, capture: capture, iconOnly: true)
                    aiTaskAction(capture, work: work, iconOnly: true)
                    if let onToggleInlineThread {
                        Button(action: onToggleInlineThread) {
                            Label(inlineThreadExpanded ? "Close thread" : "Open thread",
                                  systemImage: inlineThreadExpanded ? "chevron.up" : "chevron.down")
                        }
                        .labelStyle(CardActionLabelStyle(iconOnly: true))
                        .buttonStyle(DaBinActionButtonStyle(selected: inlineThreadExpanded, iconOnly: true, compact: true))
                        .accessibilityLabel(inlineThreadExpanded ? "Close thread" : "Open thread")
                        .accessibilityValue(inlineThreadExpanded ? "Expanded" : "Collapsed")
                        .accessibilityIdentifier("orbit-file-thread-toggle-" + capture.id.uuidString)
                        .buddyHelp(inlineThreadExpanded ? "Close saved thread" : "Open saved thread")
                    }
                    if let approved = capture.aiApproval != nil ? capture : relatedApproval {
                        AIWorkApprovalBadge(state: state, displayed: capture, approved: approved, compactControl: true)
                    }
                    if !capture.isTask { OrbitReceiptLinkedTask(state: state, capture: capture, tint: color) }
                }
                if capture.isTask {
                    CaptureTaskPriorityTag(capture: capture)
                    taskCompletionButton(capture)
                }
                CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments,
                                          compact: true)
                if capture.aiWork == nil, let media {
                    CaptureOriginalFolderButton(state: state, capture: media, compact: true)
                }
            }
            if item.capture?.aiWork == nil { roleBadge }
        }
        .modifier(ProjectWorkspaceZoomFont(size: 12, weight: .medium))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-card-controls-" + item.id)
    }

    private func lobbyFooter(dateText: String, category: String) -> some View {
        ProjectReceiptLayout(stacksWrappedReceipt: true) {
            projectLabel(projectName ?? "Unfiled")
            Text(verbatim: dateText)
                .modifier(ProjectWorkspaceZoomFont(size: 11))
                .foregroundStyle(Palette.muted).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(dateText + " · " + category).buddyHelp(dateText + " · " + category)
                .accessibilityIdentifier("project-receipt-" + item.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-card-footer-" + item.id)
    }

    private func projectLabel(_ name: String) -> some View {
        Group {
            if workspaceStyle.usesRoundedSurfaces { Text(name) }
            else { Label(name, systemImage: "folder.fill") }
        }
        .modifier(ProjectWorkspaceZoomFont(size: 11, weight: .medium))
        .foregroundStyle(workspaceStyle.usesRoundedSurfaces ? Palette.foreground : color)
        .lineLimit(1).truncationMode(.middle).buddyHelp(name)
        .accessibilityIdentifier("project-task-project-\(item.id)")
    }

    private func aiTaskAction(_ capture: Capture, work: AIWorkMetadata, iconOnly: Bool = false) -> some View {
        let promotesAttachment = !capture.isTask && capture.parentTaskID != nil
        let title = capture.isTask ? "Open task" : promotesAttachment ? "Make standalone task" : "Make task"
        let help = promotesAttachment ? "Make a standalone task. Moves this attachment out of its current task." : title
        let symbol = capture.isTask ? "checklist" : "checkmark.square"
        return Button(action: capture.isTask ? details : makeTask) {
            Group {
                if iconOnly { Image(systemName: symbol).frame(width: 16, height: 16) }
                else {
                    ViewThatFits(in: .horizontal) {
                        Label(title, systemImage: symbol).fixedSize()
                        Image(systemName: symbol)
                    }
                }
            }
            .modifier(ProjectWorkspaceZoomFont(size: 12, weight: .medium))
            .frame(minWidth: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(DaBinActionButtonStyle(iconOnly: iconOnly, compact: true))
        .accessibilityLabel(capture.isTask ? "Open task" : "Turn " + work.cardHeading + " into " + (promotesAttachment ? "a standalone task" : "a task"))
        .accessibilityHint(promotesAttachment ? "Moves this attachment out of its current task." : "")
        .accessibilityIdentifier((capture.isTask ? "project-ai-open-task-" : "project-ai-make-task-") + capture.id.uuidString)
        .buddyHelp(help)
    }

    private func compactAIReceipt(_ capture: Capture) -> String {
        let today = CaptureCalendar.dayString(Date())
        if capture.captureDay == today { return captureClock(capture) }
        let zone = TimeZone(secondsFromGMT: capture.captureUTCOffsetSeconds) ?? .current
        let format = Date.FormatStyle(calendar: Calendar(identifier: .gregorian), timeZone: zone).month(.abbreviated).day()
        return capture.capturedAt.formatted(capture.captureDay.prefix(4) == today.prefix(4) ? format : format.year())
    }

    private func receiptLabel(_ dateText: String, category: String) -> some View {
        let fullReceipt = dateText + " · " + category
        let visibleDate = workspaceStyle.usesRoundedSurfaces
            ? item.date.formatted(date: item.capture?.aiWork == nil ? .omitted : .abbreviated, time: .shortened)
            : dateText
        return Text(visibleDate).modifier(ProjectWorkspaceZoomFont(size: item.capture?.aiWork == nil ? 10 : 11)).foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(fullReceipt).buddyHelp(fullReceipt).allowsHitTesting(false)
            .accessibilityIdentifier("project-receipt-\(item.id)")
    }

    private var selectionButton: some View {
        Button(action: select) {
            if workspaceStyle.usesRoundedSurfaces {
                CaptionSelectionMark(selected: selected)
            } else {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19, weight: .medium)).foregroundStyle(selected ? color : Palette.muted)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
        }.buttonStyle(.plain).focusable().focused(focus, equals: item.id)
            .onKeyPress(.space, phases: .down) { press in
                guard press.modifiers.isSubset(of: [.shift]) else { return .ignored }
                select(); return .handled
            }
            .accessibilityLabel("Select \(item.title)").accessibilityValue(selected ? "Selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("project-select-\(item.id)")
            .buddyHelp(selected ? "Deselect item" : "Select item · Shift-click for a range")
    }

    private func preview(media: Capture) -> some View {
        Group {
            if previewFocused && media.aiWork == nil {
                ProjectLobbyMediaSurface(state: state, capture: media, ownerID: item.id,
                    drag: NativeCardDrag(identity: item.id, items: drag, ended: dragEnded)) { previewControl(media: media) }
                    .id(media.id)
            }
            else {
                previewControl(media: media).nativeContentDrag(identity: item.id, label: item.title, items: drag,
                    onError: { state.reportFailure($0.localizedDescription) }, onEnd: dragEnded)
            }
        }
    }

    @ViewBuilder private func previewControl(media: Capture) -> some View {
        if let file = GoogleWorkspaceFile(capture: media) {
            GoogleWorkspacePreview(store: state.store, capture: media, file: file, compact: compact, select: select)
                .frame(height: media.thumbnailRelativePath == nil ? (compact ? 54 : 78) : (compact ? 92 : 150))
        } else {
            localPreview(media: media)
        }
    }

    private func localPreview(media: Capture) -> some View {
        let activate = { CaptureCardInteraction.perform(select: select, open: open) }
        let previewsFile = previewFocused && workspaceStyle.usesOrbitBehavior && OrbitFileThreadContents.supports(media)
        let compactFile = CaptureCardPreviewPolicy.usesCompactFileFallback(media)
        let visualPreview = !compactFile && (CaptureCardPreviewPolicy.canPreviewOriginal(media) || media.kind == .video || media.thumbnailRelativePath != nil)
        return Group {
            if media.aiWork != nil {
                AIWorkCardButton(action: {
                    if !workspaceStyle.usesOrbitBehavior && item.capture?.id == media.id && media.isTask {
                        CaptureCardInteraction.perform(select: select, open: { state.openAIWorkThread(media.id) })
                    } else {
                        activate()
                    }
                }) {
                    AIWorkCardTile(store: state.store, capture: media, compact: compact,
                                   showsFallbackPrompt: !workspaceStyle.usesOrbitBehavior, showsRetentionStatus: workspaceStyle.usesOrbitBehavior,
                                   previewFocused: previewFocused,
                                   showsCardIdentity: !previewFocused || media.id != item.capture?.id)
                }
                .accessibilityHint(previewsFile ? "Preview this saved file in DaBin" : "Open the conversation that produced this file")
            } else {
                Button(action: activate) {
                    Group {
                        if compactFile {
                            CaptureCardThumbnail(store: state.store, capture: media)
                        } else {
                            ProjectWorkspaceZoomPreview(content: CaptureCardThumbnail(store: state.store, capture: media,
                                compactFallback: compact, fitsMedia: previewFocused), compact: compact,
                                fallbackAspect: media.kind == .pdf ? 0.75 : 1.32, previewFocused: previewFocused && visualPreview)
                        }
                    }
                        .clipShape(RoundedRectangle(cornerRadius: workspaceStyle.usesRoundedSurfaces ? 14 : 8)).contentShape(Rectangle())
                }.buttonStyle(.plain).modifier(CaptureCardPreviewAccessibility(activate: activate))
            }
        }
            .accessibilityLabel("Open \(role.title.lowercased()), \(item.title)\(completed ? ", completed" : "")")
            .accessibilityIdentifier("project-preview-\(item.id)")
            .buddyHelp(previewsFile ? "Preview saved file" : media.aiWork != nil ? "Open conversation" : "Open content in DaBin")
    }

    private var roleBadge: some View {
        let label = Label(completed ? "Task · Done" : role.title, systemImage: completed ? "checkmark.square.fill" : role.symbol)
        return Group {
            if workspaceStyle.usesRoundedSurfaces && role == .capture { label.labelStyle(.iconOnly) }
            else { label }
        }.modifier(ProjectWorkspaceZoomFont(size: 10, weight: .medium)).foregroundStyle(roleAccent)
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore).accessibilityLabel(role.title)
            .accessibilityValue(role == .task ? (completed ? "Completed" : "To do") : "")
            .accessibilityIdentifier("project-kind-\(item.id)").allowsHitTesting(false)
    }

    private func taskCompletionButton(_ capture: Capture) -> some View {
        Button { state.toggleTaskCompletion(capture) } label: {
            TaskCompletionSwitchLabel(isCompleted: capture.isCompleted, showsActionLabel: !previewFocused)
        }.buttonStyle(.plain)
            .accessibilityLabel(capture.isCompleted ? "Reopen task" : "Complete task")
            .accessibilityValue(capture.isCompleted ? "Completed" : "Open")
            .accessibilityIdentifier("project-task-toggle-\(item.id)")
            .buddyHelp(capture.isCompleted ? "Reopen task" : "Complete task")
    }

    private var actionsMenu: some View {
        DaBinMenu(.project) {
            itemActions
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(DaBinActionButtonStyle(iconOnly: true))
            .daBinActionMenuStyle(iconOnly: true).menuIndicator(.hidden).foregroundStyle(Palette.muted)
            .accessibilityLabel("Actions for \(item.title)").accessibilityIdentifier("project-more-\(item.id)")
            .buddyHelp("Item actions")
    }

    @ViewBuilder private var itemActions: some View {
        if let capture = item.capture {
            ExplorerCaptureActions(state: state, workspace: state.workspace, capture: capture, taskConversion: makeTask)
        } else if case .note(let note) = item {
            DaBinMenuAction("Edit project notes", systemImage: "note.text", action: details)
            Divider()
            DaBinMenuAction("Delete notes…", systemImage: "trash", role: .destructive) {
                state.requestScratchpadRemoval(note)
            }
        }
    }
}

@MainActor private struct ObservedProjectCaptureCard: View {
    @ObservedObject var capture: Capture
    let card: ProjectWorkspaceCard
    var body: some View { card.content }
}
