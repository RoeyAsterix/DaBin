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

private struct BubbleStackIndexKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    var bubbleStackIndex: Int? {
        get { self[BubbleStackIndexKey.self] }
        set { self[BubbleStackIndexKey.self] = newValue }
    }
}

/// The visible perimeter and every control stay anchored. A second curved
/// reflection spreads out through the film, then disappears into the rim.
struct BubbleCardMotionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceGestureActive) private var zooming
    @Environment(\.bubbleStackIndex) private var index
    @Environment(\.daBinAccent) private var accent
    let completed: Bool
    let task: Bool
    var tint: Color? = nil
    @State private var impulse = 0
    @State private var entry = true
    @State private var energy: CGFloat = 1
    @State private var impulseX: CGFloat = 0.84
    @State private var impulseY: CGFloat = 0.86
    @State private var impulseOffset: CGFloat = 6

    func body(content: Content) -> some View {
        let shape = DaBinBubbleShape(role: task ? .task : .card)
        let color = tint ?? accent
        content
            .environment(\.bubbleRipple, reduceMotion || zooming ? 0 : energy)
            .overlay {
                if !reduceMotion && !zooming {
                    ZStack {
                        shape.inset(by: 1.6).fill(LinearGradient(colors: [
                            .white.opacity(0.22), color.opacity(0.09), .clear, color.opacity(0.25)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing))
                        shape.inset(by: 1.6).strokeBorder(LinearGradient(colors: [
                            .white.opacity(0.86), color.opacity(0.46), .white.opacity(0.23)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.6)
                    }
                    .scaleEffect(x: impulseX, y: impulseY)
                    .offset(y: impulseOffset)
                    .opacity(energy)
                    .clipShape(shape.inset(by: 1.5))
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onChange(of: completed) { _, _ in pulse(x: 0.89, y: 0.82, offset: 0) }
            .onChange(of: task) { _, _ in pulse(x: 0.90, y: 0.91, offset: 0) }
            .onChange(of: index) { old, new in
                guard let old, let new, old != new else { return }
                pulse(x: 0.98, y: 0.86, offset: new > old ? -6 : 6)
            }
            .task(id: zooming ? nil : impulse) {
                // Present the compressed reflection for a refresh before releasing
                // it. A recycled card or a newer click cancels a pending release.
                if zooming || reduceMotion {
                    impulseX = 1; impulseY = 1; impulseOffset = 0; energy = 0; entry = false
                    return
                }
                guard energy > 0 else { return }
                let stagger = entry ? min(3, max(0, index ?? 0)) * 18 : 0
                do { try await Task.sleep(for: .milliseconds(24 + stagger)) }
                catch { return }
                withAnimation(DaBinBubbleMotion.settle) {
                    impulseX = 1; impulseY = 1; impulseOffset = 0; energy = 0; entry = false
                }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced {
                    impulseX = 1; impulseY = 1; impulseOffset = 0; energy = 0; entry = false
                }
            }
    }

    private func pulse(x: CGFloat, y: CGFloat, offset: CGFloat) {
        guard !reduceMotion, !zooming else { return }
        var immediate = Transaction(animation: nil)
        immediate.disablesAnimations = true
        withTransaction(immediate) {
            impulseX = x; impulseY = y; impulseOffset = offset; energy = 1; entry = false
            impulse &+= 1
        }
    }
}

/// Bubble cards measure their real controls and text, then wrap to the available
/// column width. Both themes keep the same child identity and scroll anchor.
struct CaptureCardWidthLayout: Layout {
    var fitsContent: Bool

    struct Cache {
        var idealWidth: CGFloat?
        var measuredProposal: ProposedViewSize?
        var measuredSize: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard fitsContent else { return child.sizeThatFits(proposal) }
        // AppKit asks for several widths as a row resizes. The ideal width is
        // identical within one child-layout revision, even when its text wraps.
        let idealWidth = cache.idealWidth ?? child.sizeThatFits(.unspecified).width
        cache.idealWidth = idealWidth
        let available = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let wrapped = ProposedViewSize(width: min(available, idealWidth), height: proposal.height)
        if let measured = cache.measuredProposal, measured.width == wrapped.width, measured.height == wrapped.height {
            return cache.measuredSize
        }
        cache.measuredSize = child.sizeThatFits(wrapped)
        cache.measuredProposal = wrapped
        return cache.measuredSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

@MainActor private struct CaptureProjectAccent: ViewModifier {
    @ObservedObject var workspace: WorkspaceStore
    let projectName: String?
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle

    func body(content: Content) -> some View {
        let projectAccent = projectName.flatMap { workspace.projectColorHex(for: $0) }
        content.environment(\.daBinAccent, workspaceStyle == .bubble ? projectAccent.map {
            ThemeSettings.accentColor(for: $0)
        } ?? accent : accent)
    }
}

extension View {
    func captureCardPadding(style: WorkspaceStyle, role: DaBinBubbleSurface.Role, classic: CGFloat) -> some View {
        let insets = style == .bubble ? DaBinBubbleShape.contentInsets(for: role)
            : EdgeInsets(top: classic, leading: classic, bottom: classic, trailing: classic)
        return padding(insets)
    }

    @MainActor func captureProjectAccent(workspace: WorkspaceStore, projectName: String?) -> some View {
        modifier(CaptureProjectAccent(workspace: workspace, projectName: projectName))
    }

    /// The optional background is the only thing which changes identity.
    /// Editable content and open popovers stay mounted when switching style.
    func taskControlSurface(bubble: Bool, tint: Color, classic: Color, radius: CGFloat) -> some View {
        background {
            if bubble { DaBinBubbleSurface(tint: tint, role: .control) }
            else { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(classic) }
        }
    }
}

@MainActor
struct CaptureRow: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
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
        CaptureCardWidthLayout(fitsContent: workspaceStyle == .bubble && !embeddedInCard) {
            cardContent
        }
        .captureCardPadding(style: embeddedInCard ? .classic : workspaceStyle, role: capture.isTask ? .task : .card,
                            classic: embeddedInCard ? 2 : compactReceipt ? 8 : 12)
        .captureCardOpenBackground(state: state, capture: capture)
        .workspaceZoomItem(navigationItemID ?? "capture:" + capture.id.uuidString)
        .projectCardBackground(workspace: state.workspace, projectName: projectName,
                               cornerRadius: 12, enabled: !embeddedInCard, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
        .projectCardFrame(workspace: state.workspace, projectName: projectName, activeProject: nil,
                          cornerRadius: 12,
                          fallbackColor: embeddedInCard ? .clear : taskAtTop ? accent.opacity(0.55) : Palette.line,
                          fallbackWidth: embeddedInCard ? 0 : 0.7)
        .captureProjectAccent(workspace: state.workspace, projectName: projectName)
        .padding(.vertical, embeddedInCard ? 0 : 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-card-\(capture.id.uuidString)")
        .daBinContextMenu(.capture) { CaptureActionMenuItems(state: state, capture: capture, includesRemoval: true, allowsMinimization: !compactReceipt, showsParentTask: compactReceipt) }
        .taskAttachmentDropTarget(state: state, task: capture)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: capture.isTask)
    }

    private var inlineExcerpt: String? {
        guard workspaceStyle == .bubble, capture.kind == .text, !capture.isTask,
              CaptureCardPreviewPolicy.cardTitle(capture) == nil,
              !CaptureCardPreviewPolicy.hasMedia(capture) else { return nil }
        let text = CaptureCardPreviewPolicy.contentText(capture)
        return text.isEmpty ? nil : text
    }

    private var cardContent: some View {
        let excerpt = inlineExcerpt
        let identifier = "capture-\(compactReceipt ? "compact-open" : "open")-\(capture.id.uuidString)"
        return VStack(alignment: .leading, spacing: workspaceStyle == .bubble ? 3 : 7) {
            CaptureCardHeader(state: state, capture: capture, inlineExcerpt: excerpt,
                              excerptLines: compactReceipt || capture.isMinimized ? 4 : 6,
                              excerptIdentifier: identifier) {
                CaptionSelectionButton(state: state, captures: [capture])
            } actions: {
                CaptureControls(state: state, capture: capture, includesRemoval: true)
            }
            if excerpt == nil {
                CaptureCardContent(state: state, capture: capture,
                    compact: compactReceipt || capture.isMinimized, openIdentifier: identifier)
            } else {
                CaptureCardCommentPreview(state: state, capture: capture)
            }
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
                if capture.isTask && workspaceStyle == .classic { TaskStatusButton(state: state, capture: capture) }
            }
            if workspaceStyle == .bubble && capture.isTask {
                BuddyActionFlow(spacing: 4) {
                    TaskStatusButton(state: state, capture: capture)
                    if !capture.isCompleted && !capture.isMinimized {
                        TaskFocusControls(state: state, capture: capture, showsSchedule: false, taskCardStyle: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            CaptureConversionUndo(state: state, capture: capture)
        }
    }

}

/// Project selections can represent multiple mixed exports. Their title and
/// their preview must vend exactly the same pasteboard items when dragged.
struct NativeCardDrag {
    let identity: AnyHashable
    let items: @MainActor () throws -> [NSPasteboardWriting]
    let ended: @MainActor () -> Void
}

private struct CaptureHeaderTitle: LayoutValueKey {
    static let defaultValue = false
}

/// Retain the native control sizes. If they leave too little space for the
/// title, move the title below the controls instead of squeezing their targets.
private struct BubbleCardHeaderLayout: Layout {
    let spacing: CGFloat
    let favorsFullExcerpt: Bool

    private func frames(width proposal: CGFloat?, views: Subviews) -> [CGRect] {
        var sizes = views.map { $0.sizeThatFits(.unspecified) }
        let intrinsic = sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
        let width = min(intrinsic, proposal.flatMap { $0.isFinite ? max(0, $0) : nil } ?? intrinsic)
        var order = Array(views.indices)
        var titleOwnRow: Int?
        if let title = views.indices.first(where: { views[$0][CaptureHeaderTitle.self] }) {
            let available = max(0, width - (intrinsic - sizes[title].width))
            if available < min(sizes[title].width, 86) || (favorsFullExcerpt && sizes[title].width > 1.4 * available) {
                order.removeAll { $0 == title }; order.append(title)
                titleOwnRow = title
            }
            sizes[title] = views[title].sizeThatFits(.init(width: titleOwnRow == nil ? available : width, height: nil))
        }
        var frames = Array(repeating: CGRect.zero, count: views.count)
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        for index in order {
            let size = sizes[index]
            if x > 0 && (x + size.width > width + 0.5 || index == titleOwnRow) {
                y += height + spacing; x = 0; height = 0
            }
            frames[index] = CGRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + spacing; height = max(height, size.height)
        }
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let boxes = frames(width: proposal.width, views: subviews)
        return CGSize(width: boxes.map(\.maxX).max() ?? 0, height: boxes.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let boxes = frames(width: bounds.width, views: subviews)
        for (index, box) in boxes.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + box.minX, y: bounds.minY + box.minY),
                                  anchor: .topLeading, proposal: ProposedViewSize(box.size))
        }
    }
}

@MainActor struct CaptureCardHeader<Selection: View, Actions: View>: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let state: AppState?
    let capture: Capture?
    var spacing: CGFloat = 6
    var inlineExcerpt: String? = nil
    var excerptLines = 6
    var excerptIdentifier: String? = nil
    var customTitleDrag: NativeCardDrag? = nil
    var resolvedTitleExcerpt: String? = nil
    var open: (() -> Void)? = nil
    var select: (() -> Void)? = nil
    @ViewBuilder let selection: () -> Selection
    @ViewBuilder let actions: () -> Actions

    // A retained row can receive edits on the same Capture before its store
    // publishes. Recompute the outer button's accessibility label and drag
    // description together with the title drawn by CaptureCardTitle.
    private struct ObservedHeader: View {
        @ObservedObject var capture: Capture
        let header: CaptureCardHeader
        var body: some View { header.content }
    }

    @ViewBuilder var body: some View {
        if let capture { ObservedHeader(capture: capture, header: self) }
        else { content }
    }

    private var content: some View {
        let layout = workspaceStyle == .bubble ? AnyLayout(BubbleCardHeaderLayout(spacing: spacing, favorsFullExcerpt: inlineExcerpt != nil))
            : AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
        return layout {
            selection().fixedSize()
            if let inlineExcerpt, let capture, let state {
                CaptureCardOpenButton(state: state, capture: capture, open: open, select: select) {
                    Text(inlineExcerpt)
                        .font(.system(size: min(22, zoom.fontSize(14))))
                        .lineSpacing(2).lineLimit(excerptLines).foregroundStyle(Palette.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 32, minHeight: 32, alignment: .leading)
                        .multilineTextAlignment(.leading).contentShape(Rectangle())
                }
                .accessibilityLabel("Open " + CaptureCardPreviewPolicy.title(capture))
                .accessibilityValue([inlineExcerpt, captureReceiptText(capture), captureTypeLabel(capture.kind)].joined(separator: ", "))
                .accessibilityIdentifier(excerptIdentifier ?? "capture-open-" + capture.id.uuidString)
                .captureDragSource(state: state, capture: capture)
                .layoutValue(key: CaptureHeaderTitle.self, value: true)
            } else if let capture, CaptureCardPreviewPolicy.cardTitle(capture) != nil {
                if workspaceStyle == .bubble, let state {
                    let button = CaptureCardOpenButton(state: state, capture: capture, open: open, select: select) {
                        CaptureCardTitle(capture: capture)
                    }
                    .accessibilityLabel("Open " + CaptureCardPreviewPolicy.title(capture))
                    .accessibilityValue([String((resolvedTitleExcerpt ?? CaptureCardPreviewPolicy.contentText(capture,
                        attachments: capture.kind == .task ? state.store.attachments(for: capture) : [])).prefix(900)),
                        captureReceiptText(capture), capture.isTask ? "Task" : captureTypeLabel(capture.kind)]
                        .filter { !$0.isEmpty }.joined(separator: ", "))
                    .accessibilityIdentifier("capture-open-title-" + capture.id.uuidString)
                    Group {
                        if let customTitleDrag {
                            button.nativeContentDrag(identity: customTitleDrag.identity, label: CaptureCardPreviewPolicy.title(capture),
                                items: customTitleDrag.items, onError: { state.reportFailure($0.localizedDescription) },
                                onEnd: customTitleDrag.ended)
                        } else {
                            button.captureDragSource(state: state, capture: capture)
                        }
                    }.layoutValue(key: CaptureHeaderTitle.self, value: true)
                } else {
                    CaptureCardTitle(capture: capture)
                        .layoutValue(key: CaptureHeaderTitle.self, value: true)
                }
            }
            if workspaceStyle == .classic { Spacer(minLength: 0) }
            if let state, let capture {
                ShelfPinButton(state: state, workspace: state.workspace, captures: [capture])
            }
            actions()
        }
    }
}

@MainActor struct CaptureCardTitle: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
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
                .frame(minWidth: workspaceStyle == .bubble ? 32 : nil, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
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
                DaBinMenuAction("Unfiled", systemImage: capture.projectName == nil ? "checkmark" : "tray") {
                    state.assignProject(capture, name: nil)
                }
                ForEach(state.projectNames, id: \.self) { project in
                    DaBinMenuAction(project, systemImage: capture.projectName == project ? "checkmark" : "folder") {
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
            DaBinMenuAction("Edit caption title…", systemImage: "pencil") {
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
        DaBinMenuAction(openingLabel, systemImage: "arrow.up.forward.square") { state.openCapture(capture.id) }
        CaptionTitleMenuItem(state: state, capture: capture)
        if includesCopy {
            DaBinMenuAction("Copy", systemImage: "doc.on.doc") { state.copyCapturesToClipboard([capture]) }
                .accessibilityIdentifier(CaptureCopyButton.accessibilityIdentifier(for: [capture]))
        }
        if capture.attachmentRelativePath != nil || capture.kind == .link {
            DaBinMenuAction("Open in default app", systemImage: "arrow.up.forward.app") { state.openOriginal(capture) }
        }
        if capture.attachmentRelativePath != nil {
            DaBinMenuAction("Show original folder", systemImage: "folder") { state.openOriginalFolder(capture) }
        }
        DaBinMenuAction("Source and file details", systemImage: "info.circle") { state.openCapture(capture.id, focus: "details") }
        DaBinMenuAction(capture.comment.isEmpty ? "Add comment" : "Edit comment", systemImage: "text.bubble") { state.openCapture(capture.id, focus: "comment") }
        DaBinMenuAction(capture.reminderAt == nil ? "Add reminder" : "Edit reminder", systemImage: "bell") { state.openCapture(capture.id, focus: "reminder") }
        CaptureReturnToInboxMenuItem(state: state, capture: capture)
        CaptureTaskConversionMenu(state: state, capture: capture)
        CaptureProjectMenu(state: state, capture: capture)
        if capture.isTask {
            CaptureTaskFocusMenuItems(state: state, capture: capture)
            DaBinMenuAction("Add task attachments", systemImage: "paperclip") { state.openCapture(capture.id, focus: "task") }
            DaBinMenuAction(capture.isCompleted ? "Mark incomplete" : "Complete task", systemImage: "checkmark.circle") { state.toggleTaskCompletion(capture) }
        }
        Divider()
        if showsParentTask, let parentID = capture.parentTaskID {
            DaBinMenuAction("Open parent task", systemImage: "arrow.turn.up.left") { state.openCapture(parentID, focus: "task") }
                .accessibilityIdentifier("capture-parent-task-menu-\(capture.id.uuidString)")
        }
        if allowsMinimization {
            DaBinMenuAction(capture.isMinimized ? "Expand capture" : "Minimize capture", systemImage: capture.isMinimized ? "chevron.down" : "chevron.up") { state.toggleMinimized(capture) }
        }
        DaBinMenuAction("Show capture day", systemImage: "calendar") { state.showCaptureDay(capture) }
        CaptureArchiveMenuItem(state: state, capture: capture)
        if includesRemoval {
            DaBinMenuAction("Move to Recently Deleted", systemImage: "trash", role: .destructive) { state.requestRemoval(capture) }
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
                DaBinMenuAction("Manage archived project…", systemImage: "archivebox") {
                    state.presentProjectManagement(project: project)
                }
            } else if let parentID = capture.parentTaskID,
                      let parent = state.store.captures.first(where: { $0.id == parentID }),
                      workspace.isCaptureArchived(parent, in: state.store.captures) {
                DaBinMenuAction("Restore parent task…", systemImage: "arrow.uturn.backward") {
                    state.requestCardManagement(captures: [parent], notes: [], action: .restore)
                }
            } else {
                DaBinMenuAction(archived ? "Restore from archive…" : "Archive…", systemImage: archived ? "arrow.uturn.backward" : "archivebox") {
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
            DaBinMenuAction { state.convertToTask(capture) } label: { Label("Turn into task", systemImage: "checkmark.circle") }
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
        DaBinMenuAction(capture.taskPlanning?.effortMinutes == nil ? "Set focus time" : "Focus and schedule task", systemImage: "timer") {
            state.openCapture(capture.id, focus: "task")
        }
        if capture.taskPlanning?.effortMinutes != nil, !capture.isCompleted {
            DaBinMenuAction(title, systemImage: running ? "pause" : "play") { _ = state.toggleTaskFocus(capture) }
                .accessibilityIdentifier("task-focus-menu-\(capture.id.uuidString)")
        }
    }
}
