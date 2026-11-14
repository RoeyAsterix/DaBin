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

    func body(content: Content) -> some View {
        content.font(.system(size: zoom.fontSize(size), weight: weight))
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

    var body: some View {
        CaptureCardMediaLayout(compact: compact, factor: zoom.factor,
            bubbleAspect: workspaceStyle == .bubble ? loadedAspect ?? fallbackAspect : nil) { content }
            .onPreferenceChange(CaptureThumbnailAspect.self) { loadedAspect = $0 }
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
    var previewed = false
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-card-\(item.id)")
    }

    fileprivate var content: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle == .bubble) { cardContent }
    }

    private var cardContent: some View {
        let dateText = item.capture.map { captureReceiptText($0) } ?? item.date.formatted(date: .abbreviated, time: .shortened)
        let category = item.capture.map { $0.kind == .text ? "Text" : captureTypeLabel($0.kind) } ?? "Notes"
        let attachments = item.capture.flatMap { $0.isTask ? state.store.attachments(for: $0) : nil } ?? []
        let media = item.capture.flatMap { CaptureCardPreviewPolicy.primaryCapture(capture: $0, attachments: attachments) }
        let text = item.capture.map { CaptureCardPreviewPolicy.contentText($0, attachments: attachments) } ?? self.excerpt
        let heading = item.capture.flatMap { CaptureCardPreviewPolicy.heading(for: $0, hasPreview: media != nil, excerpt: text) }
        let primaryText = heading ?? (text.isEmpty ? item.title : text)
        return VStack(alignment: .leading, spacing: 7) {
            CaptureCardHeader(state: state, capture: item.capture,
                              customTitleDrag: NativeCardDrag(identity: item.id, items: drag, ended: dragEnded),
                              resolvedTitleExcerpt: text, open: open, select: select) {
                selectionButton
            } actions: {
                actionsMenu
            }
            let hasCopy = item.capture.flatMap(CaptureCardPreviewPolicy.cardTitle) == nil
                || (media == nil && (!text.isEmpty && text != heading || role == .task && !checklist.isEmpty))
            let layout = workspaceStyle == .bubble && media != nil
                ? AnyLayout(BuddyActionFlow(spacing: 7))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
            layout {
                if let media { preview(media: media) }
                if workspaceStyle == .classic || hasCopy {
                    Button { CaptureCardInteraction.perform(select: select, open: open) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            if case .note(let note) = item, note.richTextRTFD != nil {
                                RichNotePreview(note: note).frame(height: compact ? 104 : 168)
                                    .clipped().allowsHitTesting(false)
                            } else if item.capture.flatMap(CaptureCardPreviewPolicy.cardTitle) == nil {
                                Text(primaryText)
                                    .modifier(ProjectWorkspaceZoomFont(size: media == nil ? 15 : 13,
                                        weight: role == .task || item.capture?.hasCustomTitle == true ? .semibold : .regular))
                                    .modifier(ProjectWorkspaceZoomLineSpacing(points: 2))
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
                        }.frame(minWidth: workspaceStyle == .bubble ? 32 : nil, maxWidth: workspaceStyle == .bubble ? nil : .infinity, minHeight: 32, alignment: .leading)
                            .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Open \(item.title)")
                        .accessibilityValue(text)
                        .accessibilityIdentifier("project-details-\(item.id)")
                        .nativeContentDrag(identity: item.id, label: item.title, items: drag,
                            onError: { state.reportFailure($0.localizedDescription) }, onEnd: dragEnded)
                }
            }
            if let capture = item.capture {
                CaptureCardCommentPreview(state: state, capture: capture)
                CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments)
            }
            BuddyActionFlow(spacing: 6) {
                if let projectName, !projectName.isEmpty {
                    ProjectReceiptLayout {
                        Label(projectName, systemImage: "folder.fill")
                            .modifier(ProjectWorkspaceZoomFont(size: 11, weight: .medium)).foregroundStyle(color)
                            .lineLimit(1).truncationMode(.middle).buddyHelp(projectName)
                            .accessibilityIdentifier("project-task-project-\(item.id)")
                        receiptLabel(dateText, category: category)
                    }
                } else {
                    receiptLabel(dateText, category: category)
                }
                Text(category).modifier(ProjectWorkspaceZoomFont(size: 10)).foregroundStyle(Palette.muted)
                    .lineLimit(1).fixedSize().accessibilityHidden(true)
                if let capture = item.capture, capture.isTask {
                    CaptureTaskPriorityTag(capture: capture)
                    taskCompletionButton(capture)
                }
                roleBadge
            }
        }
        .captureCardPadding(style: workspaceStyle, role: role == .task ? .task : .card, classic: 12)
        .background {
            // Padding is a pointer target; the visible content and selection
            // controls already provide keyboard and accessibility actions.
            Button { CaptureCardInteraction.perform(select: select, open: open) } label: {
                Color.clear.contentShape(workspaceStyle == .bubble
                    ? AnyShape(DaBinBubbleShape(role: role == .task ? .task : .card)) : AnyShape(Rectangle()))
            }.buttonStyle(.plain).focusable(false).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(role == .task ? "project-task-content-\(item.id)" : "project-content-\(item.id)")
        .background {
            if workspaceStyle == .bubble {
                DaBinBubbleSurface(tint: color, role: role == .task ? .task : .card)
                    .modifier(BubbleCardMotionModifier(completed: completed, task: role == .task, tint: color))
            }
            else { (selected || previewed ? color.opacity(0.055) : Palette.surface) }
        }
        .overlay(alignment: .leading) {
            if workspaceStyle == .classic, role == .task { Rectangle().fill(roleAccent).frame(width: 3).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .clipShape(RoundedRectangle(cornerRadius: workspaceStyle == .bubble ? 0 : 12))
        .overlay {
            if workspaceStyle == .classic {
                RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(selected ? 0.9 : 0.22), lineWidth: selected ? 2 : 0.8)
            }
        }
        .daBinContextMenu(.project) { itemActions }
    }

    private func receiptLabel(_ dateText: String, category: String) -> some View {
        let fullReceipt = dateText + " · " + category
        return Text(dateText).modifier(ProjectWorkspaceZoomFont(size: 10)).foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(fullReceipt).buddyHelp(fullReceipt).allowsHitTesting(false)
            .accessibilityIdentifier("project-receipt-\(item.id)")
    }

    private var selectionButton: some View {
        Button(action: select) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 19, weight: .medium)).foregroundStyle(selected ? color : Palette.muted)
                .frame(width: 32, height: 32).contentShape(Rectangle())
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
        let activate = { CaptureCardInteraction.perform(select: select, open: open) }
        return Button(action: activate) {
            ProjectWorkspaceZoomPreview(content: CaptureCardThumbnail(store: state.store, capture: media,
                                                                       compactFallback: compact), compact: compact,
                                        fallbackAspect: media.kind == .pdf ? 0.75 : 1.32)
                .clipShape(RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .modifier(CaptureCardPreviewAccessibility(activate: activate))
            .accessibilityLabel("Open \(role.title.lowercased()), \(item.title)\(completed ? ", completed" : "")")
            .accessibilityIdentifier("project-preview-\(item.id)")
            .buddyHelp("Open content in DaBin")
            .nativeContentDrag(identity: item.id, label: item.title, items: drag,
                onError: { state.reportFailure($0.localizedDescription) }, onEnd: dragEnded)
    }

    private var roleBadge: some View {
        Label(completed ? "Task · Done" : role.title, systemImage: completed ? "checkmark.square.fill" : role.symbol)
            .modifier(ProjectWorkspaceZoomFont(size: 10, weight: .medium)).foregroundStyle(roleAccent)
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore).accessibilityLabel(role.title)
            .accessibilityValue(role == .task ? (completed ? "Completed" : "To do") : "")
            .accessibilityIdentifier("project-kind-\(item.id)").allowsHitTesting(false)
    }

    private func taskCompletionButton(_ capture: Capture) -> some View {
        Button { state.toggleTaskCompletion(capture) } label: {
            TaskCompletionSwitchLabel(isCompleted: capture.isCompleted)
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
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Palette.muted)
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
