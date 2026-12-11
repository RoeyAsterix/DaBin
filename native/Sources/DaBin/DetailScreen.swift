import AppKit
import SwiftUI

/// Size from the visible viewport, never from the unbounded scroll content.
/// Resizing changes metrics without replacing editors, playback, or PDF state.
struct DetailLayout {
    let viewport: CGSize
    var factor: CGFloat = 1
    private var zoom: WorkspaceZoomLayout { WorkspaceZoomLayout(factor: factor) }
    private var logicalWidth: CGFloat { viewport.width / zoom.factor }
    var horizontalInset: CGFloat { zoom.value(min(24, max(16, 16 + (logicalWidth - 380) * 0.025))) }
    /// Align task commands, editor content and Save to the same readable column.
    static func taskInset(width: CGFloat, style: WorkspaceStyle) -> CGFloat {
        max(style.usesRoundedSurfaces ? 10 : 16, (width - 780) / 2)
    }

    var contentWidth: CGFloat { max(0, viewport.width - horizontalInset * 2) }
    var previewHeight: CGFloat { max(zoom.value(100), min(viewport.height - 70, contentWidth * 0.85)) }
    var commentHeight: CGFloat { min(zoom.value(260), max(zoom.value(108), viewport.height * 0.25)) }
    // Responsive typography follows the physical viewport, so zooming a fixed
    // window cannot shrink its font by reducing the logical layout width.
    // Keep the existing reading sizes as upper bounds even in expanded views.
    var titleSize: CGFloat { zoom.fontSize(min(28, max(21, 21 + (viewport.width - 380) / 110)), maximum: 28) }
    var bodySize: CGFloat { zoom.fontSize(min(17, max(15, 15 + (viewport.width - 380) / 360)), maximum: 17) }
    var usesTaskColumns: Bool { contentWidth / zoom.factor >= 860 }
    var sectionSpacing: CGFloat { zoom.value(usesTaskColumns ? 20 : 14) }
    private var taskColumnWidth: CGFloat { usesTaskColumns ? (contentWidth - sectionSpacing) / 2 : contentWidth }
    var attachmentMinimumWidth: CGFloat { min(zoom.value(220), max(zoom.value(125), taskColumnWidth * 0.3)) }
    var attachmentHeight: CGFloat { min(zoom.value(200), max(zoom.value(100), taskColumnWidth * 0.28)) }
    // The reading pane keeps most of a wide viewport. A narrow window stacks
    // the same two children instead of replacing/recreating the native canvas.
    var usesInspectorColumn: Bool { contentWidth / zoom.factor >= 900 }
    var inspectorWidth: CGFloat { usesInspectorColumn ? min(380, max(290, contentWidth * 0.31)) : contentWidth }
    var readingWidth: CGFloat { usesInspectorColumn ? contentWidth - inspectorWidth - 16 : contentWidth }
    var readingHeight: CGFloat { max(180, viewport.height - 24) }

    // The media toolbar and receipt share the preview's height. In short windows
    // let the page scroll instead of shrinking the image to a narrow strip.
    func originalHeight(for kind: CaptureKind) -> CGFloat {
        let minimum: CGFloat = kind.supportsPreviewZoom ? 240 : 132
        return max(minimum, readingHeight * 0.74)
    }

}

/// A text task reads its live draft, including an uncommitted checklist step.
/// Original text remains complete when it contains more than the short title.
@MainActor enum DetailTaskReadingContent {
    static func text(capture: Capture, draft: CaptureDraft) -> String {
        var paragraphs = [draft.title]
        if let original = capture.originalText, !original.isEmpty,
           original != capture.title, original != draft.title { paragraphs.append(original) }
        if !draft.comment.isEmpty { paragraphs.append(draft.comment) }
        let checklist = draft.planning.checklist.map { ($0.isCompleted ? "☑ " : "☐ ") + $0.text }
        if !checklist.isEmpty { paragraphs.append(checklist.joined(separator: "\n")) }
        if !draft.pendingChecklistText.isEmpty { paragraphs.append("☐ " + draft.pendingChecklistText) }
        return paragraphs.joined(separator: "\n\n")
    }
}

/// OCR is a reading surface, not metadata. Keep its native text container at
/// the actual content width and use the same body typography as the capture.
/// A bounded scroll viewport avoids growing the whole page for a long index.
@MainActor
struct CaptureRecognizedTextPanel: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var capture: Capture
    let layout: DetailLayout
    var copied = false
    let onCopy: () -> Void
    @State private var showAll = false

    private var inset: CGFloat { zoom.value(12) }
    private var readerWidth: CGFloat { max(0, layout.contentWidth - inset * 2) }
    private var preview: String { String(capture.indexedText.prefix(2_000)) }
    private var readingText: String { showAll ? capture.indexedText : preview }
    private var readerHeight: CGFloat {
        let measured = (preview as NSString).boundingRect(
            with: CGSize(width: max(1, readerWidth - 8), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: layout.bodySize)])
        let maximum = min(320, max(120, layout.viewport.height * 0.35))
        return min(maximum, max(40, ceil(measured.height) + 16))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Recognized text", systemImage: "text.viewfinder")
                .font(.system(size: zoom.fontSize(13), weight: .medium)).foregroundStyle(accent)
            CaptureRecognizedTextReader(text: readingText, fontSize: layout.bodySize,
                                        width: readerWidth, height: readerHeight)
                .frame(maxWidth: .infinity).frame(height: readerHeight)
            if capture.indexedText.count > 2_000 {
                Text(showAll ? "All \(capture.indexedText.count.formatted()) characters"
                     : "Preview · first 2,000 of \(capture.indexedText.count.formatted()) characters")
                    .font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            BuddyActionFlow {
                BuddyIconButton(symbol: copied ? "checkmark" : "doc.on.doc",
                                title: "Copy all recognized text", visualLabel: copied ? "Copied" : "Copy all text",
                                action: onCopy)
                    .accessibilityIdentifier("recognized-text-copy")
                if capture.indexedText.count > 2_000 {
                    BuddyIconButton(symbol: showAll ? "chevron.up" : "chevron.down",
                                    title: showAll ? "Show recognized text preview" : "Show all recognized text",
                                    visualLabel: showAll ? "Show preview" : "Show all text") { showAll.toggle() }
                        .accessibilityIdentifier("recognized-text-toggle")
                }
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if workspaceStyle == .classic { RoundedRectangle(cornerRadius: 10).fill(Palette.soft) } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recognized-text-panel")
        .onChange(of: capture.id) { _, _ in showAll = false }
    }
}

/// NSTextView wraps long tokens and mixed scripts within a finite container.
/// Its identity stays mounted through resize, zoom, and preview expansion.
@MainActor
private struct CaptureRecognizedTextReader: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let text: String
    let fontSize: CGFloat
    let width: CGFloat
    let height: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        // A legacy scrollbar removes its gutter when an inspector becomes
        // inactive, rewrapping the text and moving the saved reading position.
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let reader = NSTextView(frame: scroll.contentView.bounds)
        reader.isEditable = false
        reader.isSelectable = true
        reader.isRichText = false
        reader.drawsBackground = false
        reader.isVerticallyResizable = true
        reader.isHorizontallyResizable = false
        reader.autoresizingMask = [.width]
        reader.minSize = .zero
        reader.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        reader.textContainerInset = NSSize(width: 4, height: 4)
        reader.textContainer?.lineFragmentPadding = 0
        reader.textContainer?.widthTracksTextView = true
        reader.textContainer?.heightTracksTextView = false
        reader.textContainer?.containerSize = NSSize(width: max(1, width - 8), height: .greatestFiniteMagnitude)
        reader.setAccessibilityIdentifier("recognized-text-body")
        reader.setAccessibilityLabel("Recognized text")
        scroll.documentView = reader
        updateNSView(scroll, context: context)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let reader = scroll.documentView as? NSTextView else { return }
        let position = scroll.contentView.bounds.origin
        let selections = reader.selectedRanges
        let releasesFocus = !isEnabled && reader.window?.firstResponder === reader
        // Mounted inactive panes retain selection and reading position, but
        // cannot keep receiving keyboard input after navigation.
        if !isEnabled, let window = reader.window, window.firstResponder === reader {
            window.makeFirstResponder(nil)
        }
        if releasesFocus { reader.selectedRanges = selections }
        let font = NSFont.systemFont(ofSize: fontSize)
        if reader.string != text || reader.font?.pointSize != fontSize {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineSpacing = fontSize * 0.2
            reader.textStorage?.setAttributedString(NSAttributedString(string: text,
                attributes: [.font: font, .foregroundColor: NSColor(Palette.foreground), .paragraphStyle: paragraph]))
            let count = (text as NSString).length
            reader.selectedRanges = selections.map { value in
                let range = value.rangeValue, start = min(count, range.location)
                return NSValue(range: NSRange(location: start, length: min(range.length, count - start)))
            }
        }
        reader.textColor = NSColor(Palette.foreground)
        if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(position.y, max(0, reader.frame.height - scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// Preview is always the main reading surface. These destinations focus an
/// adjacent/below inspector without unmounting the native content reader.
enum CapturePageSection: String, CaseIterable, Identifiable {
    case preview, recap, task, comments, reminder, text, details
    var id: String { rawValue }
    var title: String {
        switch self {
        case .preview: return "Preview"
        case .recap: return "Recap"
        case .task: return "Task"
        case .comments: return "Comments"
        case .reminder: return "Reminder"
        case .text: return "Text"
        case .details: return "Details"
        }
    }
    var accessibilityTitle: String { self == .text ? "Recognized text" : title }
    var focus: String {
        switch self {
        case .preview: return "capture-preview"
        case .recap: return "meeting-recap"
        case .comments: return "comment"
        case .text: return "recognized-text"
        default: return rawValue
        }
    }
    static func from(focus: String?) -> Self? {
        if focus == "title" { return .task }
        if focus == "caption-title" { return .preview }
        return allCases.first { $0.focus == focus }
    }
}

private struct DetailInspectorFocus: Equatable {
    let target: String?
    let restorationRevision: UInt
}

@MainActor
struct DetailScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var draft: CaptureDraft
    private let inTaskPane: Bool

    init(state: AppState, capture: Capture, draft: CaptureDraft, inTaskPane: Bool = false) {
        self.state = state; self.capture = capture; self.draft = draft
        self.inTaskPane = inTaskPane
        let initialSection = inTaskPane ? .preview : CapturePageSection.from(focus: state.detailFocus) ?? .preview
        _pageSection = State(initialValue: initialSection == .task && !capture.isTask ? .preview : initialSection)
    }

    @State private var copiedSearchableText = false
    @State private var previewReloadRevision: UInt = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sectionActivation: UInt = 0
    @State private var pageSection: CapturePageSection = .preview
    @StateObject private var voiceSession = VoicePlaybackSession()
    @State private var taskValidationRevealRevision: UInt = 0
    @State private var paneFocus: String?

    private var currentFocus: String? {
        get { inTaskPane ? paneFocus : state.detailFocus }
        nonmutating set {
            if inTaskPane { paneFocus = newValue }
            else { state.detailFocus = newValue }
        }
    }

    private var sections: [CapturePageSection] {
        CapturePageSection.allCases.filter {
            ($0 != .task || capture.isTask) && ($0 != .text || ContentIndexService.isEligible(capture.kind))
                && ($0 != .recap || (capture.voiceMetadata?.meeting != nil && !usesTaskPresentation))
        }
    }
    private var controlFont: CGFloat { zoom.fontSize(13, maximum: 16) }
    private var usesTaskPresentation: Bool { inTaskPane || capture.isTask || state.primaryBoardRoute == .reminders }
    private var hasOriginal: Bool { capture.attachmentRelativePath != nil || capture.kind == .link }

    private var inspectorSection: CapturePageSection { pageSection }
    private var showsInspector: Bool { [.reminder, .text, .details].contains(pageSection) }
    private var readingAnchor: String {
        switch pageSection {
        case .preview, .recap: return "capture-preview"
        case .comments: return "capture-comments"
        default: return "capture-inspector"
        }
    }
    private var primaryCapture: Capture {
        CaptureCardPreviewPolicy.primaryReadingCapture(store: state.store, capture: capture)
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = DetailLayout(viewport: geometry.size, factor: zoom.factor)
            VStack(spacing: 0) {
                header(layout: layout)
                if !usesTaskPresentation { navigationBar(layout: layout) }
                if usesTaskPresentation {
                    TaskDetailContent(state: state, capture: capture, draft: draft,
                                      validationRevision: taskValidationRevealRevision,
                                      previewReloadRevision: previewReloadRevision,
                                      paneFocus: inTaskPane ? $paneFocus : nil)
                } else {
                    GeometryReader { paneGeometry in
                        let paneLayout = DetailLayout(viewport: paneGeometry.size, factor: zoom.factor)
                        ScrollViewReader { proxy in
                            ScrollView {
                                let arrangement = paneLayout.usesInspectorColumn
                                    ? AnyLayout(HStackLayout(alignment: .top, spacing: showsInspector ? 16 : 0))
                                    : AnyLayout(VStackLayout(alignment: .leading, spacing: showsInspector ? 16 : 0))
                                arrangement {
                                    VStack(alignment: .leading, spacing: 12) {
                                        if capture.voiceMetadata != nil {
                                            VoiceCaptionDetailView(state: state, capture: capture,
                                                pinnedPlayer: voiceSession.player, showRecap: pageSection == .recap)
                                                .id("capture-preview")
                                        } else {
                                            originalContent(layout: paneLayout)
                                                .frame(height: SavedFilePreviewPolicy.isHTML(filename: primaryCapture.originalFilename ?? primaryCapture.aiWork?.path)
                                                       ? nil : paneLayout.originalHeight(for: primaryCapture.kind))
                                                .id("capture-preview")
                                        }
                                        if let work = capture.aiWork, work.path != nil {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("Prompt").font(.caption.weight(.medium)).foregroundStyle(Palette.muted)
                                                Text(work.prompt).textSelection(.enabled)
                                            }
                                        }
                                        if workspaceStyle == .classic { Divider() }
                                        VStack(alignment: .leading, spacing: 12) {
                                            if pageSection != .recap, let metadata = capture.voiceMetadata,
                                               let notes = metadata.meeting?.notes ?? metadata.memoComments, !notes.isEmpty {
                                                RecordingComments(notes: notes) { seconds in
                                                    voiceSession.player.play(from: seconds) { state.store.managedURL(for: capture) }
                                                }
                                            }
                                            CaptureDetailPanels(state: state, capture: capture, draft: draft,
                                                selection: .constant(.comments), showsTabs: false, inlineComments: true,
                                                addCommentIdentifier: "capture-add-comment", compactComments: true)
                                                .accessibilityElement(children: .contain)
                                                .accessibilityIdentifier("detail-pane-comments")
                                        }.id("capture-comments")
                                        CaptureTrailView(state: state, capture: capture, compact: false)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.top, 4)
                                    }
                                    // A legacy vertical scroller reserves native width inside the viewport.
                                    // Let the reader take the space remaining beside the inspector.
                                    .frame(minWidth: 0, maxWidth: .infinity)
                                    .background(Color.clear.workspaceZoomItem("capture:" + capture.id.uuidString))
                                    inspector(layout: DetailLayout(viewport: CGSize(
                                        width: paneLayout.inspectorWidth, height: paneLayout.readingHeight), factor: zoom.factor))
                                        // Keep the reader's finite geometry and native selection
                                        // while its outer slot closes. A hidden panel owns no space
                                        // or keyboard input on Preview and Comments.
                                        .frame(width: paneLayout.usesInspectorColumn ? paneLayout.inspectorWidth : nil,
                                               height: paneLayout.readingHeight)
                                        .frame(width: paneLayout.usesInspectorColumn
                                               ? (showsInspector ? paneLayout.inspectorWidth : 0) : nil,
                                               height: showsInspector ? paneLayout.readingHeight : 0,
                                               alignment: .topLeading)
                                        .clipped().opacity(showsInspector ? 1 : 0)
                                        .disabled(!showsInspector).allowsHitTesting(showsInspector)
                                        .accessibilityHidden(!showsInspector)
                                        .id("capture-inspector")
                                }
                                .padding(.horizontal, paneLayout.horizontalInset).padding(.vertical, 8)
                            }
                            .background {
                                WorkspaceScrollHistory(anchor: state.workspaceViewport,
                                    contextID: "detail-" + capture.id.uuidString + "-reading",
                                    onAnchor: { state.workspaceViewport = $0 })
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                            .onAppear {
                                if state.workspaceViewport == nil {
                                    proxy.scrollTo(readingAnchor, anchor: .top)
                                }
                            }
                            .onChange(of: DetailInspectorFocus(target: state.detailFocus,
                                restorationRevision: state.navigationRestorationRevision)) { previous, current in
                                // History owns a saved anchor. A fresh card open or
                                // explicit inspector action owns only its destination.
                                guard previous.restorationRevision == current.restorationRevision else { return }
                                state.workspaceViewport = nil
                                let section = CapturePageSection.from(focus: current.target) ?? .preview
                                proxy.scrollTo(section == .comments ? "capture-comments" :
                                    section == .preview || section == .recap ? "capture-preview" : "capture-inspector", anchor: .top)
                            }
                            .onChange(of: sectionActivation) { _, _ in
                                proxy.scrollTo(readingAnchor, anchor: .top)
                            }
                            .onChange(of: state.capturePresentationRevision) { _, _ in
                                proxy.scrollTo("capture-preview", anchor: .top)
                            }
                        }
                    }
                }
                if !usesTaskPresentation && capture.voiceMetadata != nil {
                    VoiceCaptionPlaybackView(store: state.store, capture: capture,
                                             playback: voiceSession.player, compact: true)
                        .padding(.horizontal, layout.horizontalInset).padding(.vertical, 5)
                }
                if usesTaskPresentation || capture.voiceMetadata == nil || draft.hasChanges ||
                    draft.visibleMessage != nil || draft.hasUnresolvedValidation {
                    saveFooter(layout: layout)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
            .captureProjectAccent(workspace: state.workspace, projectName: ExplorerQuery.project(of: capture, in: state.store.captures))
                .accessibilityElement(children: .contain).accessibilityIdentifier("detail-content")
                .onAppear { restoreSection() }
                .onChange(of: currentFocus) { _, _ in restoreSection() }
                .onChange(of: capture.isTask) { _, _ in restoreSection() }
        }
    }

    private func inspector(layout: DetailLayout) -> some View {
        ZStack(alignment: .topLeading) {
            pane(.reminder, layout: layout) {
                CaptureDetailPanels(state: state, capture: capture, draft: draft,
                    selection: .constant(.reminder), showsTabs: false, isActive: inspectorSection == .reminder)
            }
            if ContentIndexService.isEligible(capture.kind) {
                pane(.text, layout: layout) {
                    Button { selectSection(.details) } label: {
                        Label("Back to details", systemImage: "chevron.backward")
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    .accessibilityIdentifier("detail-text-back")
                    searchableText(layout: layout)
                }
            }
            pane(.details, layout: layout) {
                if ContentIndexService.isEligible(capture.kind) {
                    Button { selectSection(.text) } label: {
                        HStack {
                            Label("Recognized text", systemImage: "text.viewfinder")
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 10).frame(minHeight: 36)
                        .taskControlSurface(bubble: workspaceStyle.usesRoundedSurfaces, tint: accent, classic: accent.opacity(0.08), radius: 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    .accessibilityIdentifier("detail-section-text")
                    .buddyHelp("Read or copy the text recognized in this capture")
                }
                CaptureSourceView(capture: capture)
                if let error = capture.previewError, !error.isEmpty {
                    Label(error, systemImage: "info.circle")
                        .font(.system(size: zoom.fontSize(12, maximum: 14))).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if capture.kind != .task { original }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { if workspaceStyle == .classic { RoundedRectangle(cornerRadius: 12).fill(Palette.soft.opacity(0.3)) } }
            .accessibilityElement(children: .contain).accessibilityLabel("Capture inspector")
            .accessibilityIdentifier("detail-inspector")
    }

    private func restoreSection() {
        if let section = CapturePageSection.from(focus: currentFocus), sections.contains(section) {
            pageSection = section
        } else { pageSection = .preview }
    }

    private func selectSection(_ section: CapturePageSection) {
        guard sections.contains(section) else { return }
        if !inTaskPane && pageSection != section { state.workspaceViewport = nil }
        if currentFocus == section.focus { sectionActivation &+= 1 }
        pageSection = section
        currentFocus = section.focus
    }

    private func header(layout: DetailLayout) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !usesTaskPresentation {
                CaptionTitleEditor(state: state, capture: capture, draft: draft,
                                   fontSize: min(layout.titleSize, zoom.fontSize(22, maximum: 26)))
            }
            // Reflow the existing controls so a resize keeps the open timer
            // popover and its unsaved duration attached to the same button.
            if !usesTaskPresentation && capture.aiWork == nil &&
                (capture.voiceMetadata != nil || layout.contentWidth < 470) {
                HStack(spacing: 5) {
                    CaptureProjectPickerButton(state: state, capture: capture, inlineReceipt: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 5) {
                        originalActions(iconOnly: true)
                        LocalAssistanceTaskButton(state: state, capture: capture, iconOnly: true)
                        moreActions(iconOnly: capture.voiceMetadata != nil || layout.contentWidth < 330 || zoom.factor > 1.2)
                    }.fixedSize().accessibilityElement(children: .contain)
                        .accessibilityLabel("Capture actions").accessibilityIdentifier("detail-actions")
                }
            } else {
                regularActions(layout: layout)
            }
            CaptureConversionUndo(state: state, capture: capture)
        }.padding(.horizontal, usesTaskPresentation ? DetailLayout.taskInset(width: layout.viewport.width, style: workspaceStyle) : layout.horizontalInset)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail-context-bar")
    }

    private func regularActions(layout: DetailLayout) -> some View {
        BuddyActionFlow(spacing: workspaceStyle.usesRoundedSurfaces ? 4 : 8) {
            CaptureProjectPickerButton(state: state, capture: capture, inlineReceipt: true)
                // When the actions wrap, the project can use the whole
                // preceding line instead of keeping a short wide-layout slot.
                .frame(maxWidth: layout.contentWidth < 470
                       ? nil : min(180, layout.contentWidth * 0.25), alignment: .leading)
            actionRail
            if capture.aiWork != nil {
                AIWorkThreadLink(state: state, capture: capture) {
                    compactActionLabel("View thread", symbol: "text.bubble")
                }
                if capture.aiWork?.path != nil && capture.attachmentRelativePath == nil {
                    Text(capture.aiWork?.operation == "referenced" ? "File mentioned in the reply" : "Version unavailable")
                        .font(.caption).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private var capturedDate: some View {
        Button { state.showCaptureDay(capture) } label: {
            Label(captureReceiptText(capture, includeWeekday: false), systemImage: "calendar")
                .monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }.font(.system(size: zoom.fontSize(11, maximum: 13), weight: .medium)).buttonStyle(.plain)
            .foregroundStyle(Palette.muted)
            .accessibilityLabel("Captured \(prettyDay(capture.captureDay)) at \(captureClock(capture))")
            .accessibilityIdentifier("detail-captured-at").buddyHelp("Show original capture day")
    }

    private func sectionNavigation(layout: DetailLayout) -> some View {
        let compact = layout.contentWidth < 470
        let tabs: [CapturePageSection] = capture.voiceMetadata?.meeting == nil
            ? [.preview, .reminder, .comments, .details] : [.preview, .recap, .reminder, .comments, .details]
        return HStack(spacing: 3) {
            ForEach(tabs) { section in
                let transcript = section == .preview && capture.voiceMetadata != nil
                let selected = pageSection == section || (section == .details && pageSection == .text)
                Button { selectSection(section) } label: {
                    Text(transcript ? "Transcript" : section.title)
                        .font(.system(size: compact ? 11 : controlFont, weight: selected ? .bold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, compact ? 2 : 8)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .foregroundStyle(selected ? accent : Palette.muted)
                        .background(selected ? accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(alignment: .bottom) {
                            if selected { Capsule().fill(accent).frame(height: 2).padding(.horizontal, 8) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(transcript ? "Transcript" : section.accessibilityTitle)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("detail-section-" + section.rawValue)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line.opacity(0.5)).frame(height: 0.5) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: pageSection)
        .accessibilityElement(children: .contain).accessibilityLabel("Capture sections")
        .accessibilityIdentifier("detail-section-navigation")
    }

    private func navigationBar(layout: DetailLayout) -> some View {
        sectionNavigation(layout: layout)
            .padding(.horizontal, layout.horizontalInset).padding(.bottom, 4)
    }

    private func pane<Content: View>(_ section: CapturePageSection, layout: DetailLayout,
                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        let active = inspectorSection == section
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) { content() }
                .padding(.horizontal, layout.horizontalInset).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Leave the scroll view mounted so OCR selection and scroll
                // position survive a visit to a different tab.
                .disabled(!active)
        }.opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
            .accessibilityIdentifier("detail-pane-" + section.rawValue)
    }

    private func saveFooter(layout: DetailLayout) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let message = draft.visibleMessage {
                    Text(message).foregroundStyle(draft.hasError ? Color.red : Palette.muted)
                        .accessibilityIdentifier("detail-save-feedback")
                } else {
                    Text(draft.hasChanges ? "Draft kept locally · Save to apply" : "Saved on this Mac").foregroundStyle(Palette.muted)
                }
                if !inTaskPane && draft.hasUnresolvedValidation {
                    Button { state.keepDetailDraftAndGoBack() } label: {
                        Text("Keep draft and go back")
                            .font(.system(size: zoom.fontSize(12, minimum: 12, maximum: 15), weight: .medium))
                            .frame(minHeight: 32, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(DaBinActionButtonStyle())
                        .disabled(!state.canKeepDetailDraftAndGoBack)
                        .accessibilityIdentifier("detail-keep-draft-back")
                        .accessibilityHint("Keep the unfinished edits locally and return to the previous page")
                }
            }.font(.system(size: zoom.fontSize(11, maximum: 13))).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Save changes", action: saveChanges)
                .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                .controlSize(.regular).disabled(!draft.hasChanges).keyboardShortcut("s", modifiers: .command)
                .accessibilityIdentifier("detail-save")
        }.padding(.horizontal, usesTaskPresentation ? DetailLayout.taskInset(width: layout.viewport.width, style: workspaceStyle) : layout.horizontalInset)
            .padding(.vertical, 4)
            .overlay(alignment: .top) { if workspaceStyle == .classic { Rectangle().fill(Palette.line).frame(height: 1) } }
    }

    private func saveChanges() {
        state.saveDetail(capture: capture, draft: draft)
        switch draft.validationIssue {
        case .title:
            selectSection(capture.isTask ? .task : .preview)
            currentFocus = capture.isTask ? "title" : "caption-title"
        case .planning: selectSection(.task)
        case .reminder: selectSection(.reminder)
        case nil: break
        }
        if draft.validationIssue != nil { taskValidationRevealRevision &+= 1 }
    }

    private func originalContent(layout: DetailLayout) -> some View {
        let primary = primaryCapture
        let captureZoom = state.captureZoomState(for: capture)
        return VStack(alignment: .leading, spacing: 8) {
            if primary.aiWork?.path != nil {
                AIWorkApprovalControl(state: state, capture: primary)
                AIWorkFilePreview(state: state, item: primary,
                    version: primary.aiWork.flatMap { state.store.aiWorkThreadHistory(for: $0).version(for: primary) },
                    expanded: true, openPreview: {})
            } else {
            if primary.kind.supportsPreviewZoom {
                CaptureZoomControls(zoom: captureZoom, contentKind: primary.kind)
            }
            ExtendedCaptureCanvas(store: state.store, capture: primary, zoom: captureZoom,
                onOpenOriginal: { state.openOriginal(primary) })
                .id(primary.id.uuidString + "-" + String(previewReloadRevision))
                .frame(maxWidth: .infinity,
                       maxHeight: SavedFilePreviewPolicy.isHTML(filename: primary.originalFilename ?? primary.aiWork?.path) ? nil : .infinity,
                       alignment: .topLeading)
            }
            VStack(alignment: .leading, spacing: 4) {
                if primary.kind != .task {
                    Text(primary.originalFilename ?? CaptureCardPreviewPolicy.title(primary))
                        .font(.system(size: zoom.fontSize(11, maximum: 12))).foregroundStyle(Palette.muted)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .accessibilityIdentifier("detail-content-label")
                        .captureDragSource(state: state, capture: primary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { capturedDate; contentType; Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 3) { capturedDate; contentType }
                }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Capture preview")
            .accessibilityIdentifier("detail-pane-preview")
    }

    private var contentType: some View {
        Text(capture.isTask ? (capture.isCompleted ? "Completed task" : "Task") : captureTypeLabel(capture.kind))
            .font(.system(size: zoom.fontSize(10, maximum: 12))).foregroundStyle(Palette.muted)
            .lineLimit(1).accessibilityIdentifier("detail-task-caption")
            .captureDragSource(state: state, capture: capture)
    }

    private var actionRail: some View {
        // Keep the two original-content actions adjacent while allowing the
        // secondary actions to wrap together in a narrow window.
        let spacing: CGFloat = workspaceStyle.usesRoundedSurfaces ? 4 : 6
        return BuddyActionFlow(spacing: spacing) {
            HStack(spacing: spacing) { originalActions() }.fixedSize()
            focusAction
            LocalAssistanceTaskButton(state: state, capture: capture)
            HStack(spacing: spacing) { moreActions() }.fixedSize()
        }.foregroundStyle(accent).accessibilityElement(children: .contain).accessibilityLabel("Capture actions")
            .accessibilityIdentifier("detail-actions")
    }

    @ViewBuilder private func originalActions(iconOnly: Bool = false) -> some View {
        compactAction("Copy", symbol: "doc.on.doc", title: "Copy capture", iconOnly: iconOnly) { state.copyCapturesToClipboard([capture]) }
            .accessibilityIdentifier("detail-action-copy")
        if hasOriginal {
            compactAction(workspaceStyle.usesRoundedSurfaces ? "Original" : "Show original", symbol: "arrow.up.forward.square", title: "Show original", iconOnly: iconOnly) {
                state.openOriginal(capture)
            }.accessibilityIdentifier("detail-action-show-original")
        }
    }

    @ViewBuilder private var focusAction: some View {
        if capture.isTask {
            TaskFocusControls(state: state, capture: capture, compact: true, showsSchedule: false, taskCardStyle: true)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder private func moreActions(iconOnly: Bool = false) -> some View {
        if !capture.isTask {
            compactAction("Make task", symbol: "checkmark.circle", title: "Turn \(capture.title) into a task", iconOnly: iconOnly) { state.convertToTask(capture) }
                .accessibilityIdentifier("capture-convert-to-task-" + capture.id.uuidString)
                .disabled(state.removingCaptureID == capture.id)
        }
        DaBinMenu(.capture) {
            CaptureActionMenuLayout(captureID: capture.id, showsEditing: capture.isTask,
                                    showsOrganizing: capture.parentTaskID != nil || state.canReturnCaptureToInbox(capture)) {
                DaBinMenuAction("Open Extended View", systemImage: "arrow.up.left.and.arrow.down.right") { state.openExtendedCapture(capture.id) }
            } editing: {
                if capture.isTask {
                    DaBinMenuAction("Reset focus", systemImage: "arrow.counterclockwise") { _ = state.resetTaskFocus(capture) }
                        .disabled(capture.taskPlanning?.effortMinutes == nil)
                        .accessibilityIdentifier("detail-reset-focus")
                }
            } organizing: {
                if let parent = capture.parentTaskID {
                    DaBinMenuAction("Back to task", systemImage: "arrow.turn.up.left") { state.openCapture(parent, focus: "task") }
                }
                CaptureReturnToInboxMenuItem(state: state, capture: capture)
            } files: {
                DaBinMenuAction("Reload preview", systemImage: "arrow.clockwise") { previewReloadRevision &+= 1 }
                    .accessibilityIdentifier("detail-action-reload-preview")
                if hasOriginal {
                    DaBinMenuAction("Open original", systemImage: "arrow.up.forward.square") { state.openOriginal(capture) }
                        .accessibilityIdentifier("detail-action-open-original")
                }
                DaBinMenuAction("Show saved folder", systemImage: "folder") { state.showArchiveFolder(for: capture) }
                    .accessibilityLabel("Show saved folder").accessibilityIdentifier("detail-action-folder")
            } removal: {
                Divider()
                DaBinMenuAction("Trash", systemImage: "trash", role: .destructive) { state.requestRemoval(capture) }
                    .accessibilityLabel("Move \(capture.title.isEmpty ? "capture" : capture.title) to Recently Deleted")
                    .accessibilityIdentifier("capture-trash-" + capture.id.uuidString)
                    .disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
            }
        } label: {
            Label {
                Text("More capture actions")
            } icon: {
                Image(systemName: "ellipsis").daBinSymbolInk(Palette.foreground)
            }.labelStyle(.iconOnly).frame(width: 34, height: 32)
        }
            .menuStyle(.button).buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
            .daBinActionMenuStyle(iconOnly: true, compact: true).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More capture actions").accessibilityIdentifier("detail-actions-more")
            .buddyHelp("Open, organize, locate or remove this capture")
    }

    private func compactAction(_ label: String, symbol: String, title: String, iconOnly: Bool, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            if iconOnly { Image(systemName: symbol).daBinSymbolInk(Palette.foreground).frame(width: 34, height: 32) }
            else { compactActionLabel(label, symbol: symbol) }
        }.buttonStyle(DaBinActionButtonStyle(iconOnly: iconOnly, compact: true)).accessibilityLabel(title).buddyHelp(title)
    }

    private func compactActionLabel(_ label: String, symbol: String) -> some View {
        Label { Text(label) } icon: { Image(systemName: symbol).daBinSymbolInk(Palette.foreground) }
    }

    @ViewBuilder
    private func searchableText(layout: DetailLayout) -> some View {
        switch capture.contentIndexState {
        case "indexing":
            Label("Making this capture searchable…", systemImage: "text.viewfinder")
                .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted)
                .accessibilityLabel("Recognizing text on this Mac")
        case "ready" where !capture.indexedText.isEmpty:
            VStack(alignment: .leading, spacing: 6) {
                CaptureRecognizedTextPanel(capture: capture, layout: layout,
                                          copied: copiedSearchableText, onCopy: copySearchableText)
                if let message = capture.contentIndexError {
                    Text(message).font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted)
                }
            }
            .accessibilityElement(children: .contain)
        case "ready":
            Label("No readable text found", systemImage: "text.viewfinder")
                .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted)
        case "unavailable":
            VStack(alignment: .leading, spacing: 5) {
                Label(capture.contentIndexError ?? "Text search is unavailable for this capture.",
                      systemImage: "text.viewfinder")
                    .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if state.contentIndex != nil, capture.contentIndexCanRetry {
                    Button("Try text recognition again") { state.retryContentIndex(capture) }
                        .buttonStyle(.plain).font(.system(size: zoom.fontSize(12))).foregroundStyle(accent)
                        .buddyHelp("Retry local text recognition")
                }
            }
        default:
            if state.contentIndex?.isBusy == true {
                Label("Waiting for local text recognition…", systemImage: "text.viewfinder")
                    .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted)
            }
        }
    }

    private func copySearchableText() {
        guard AppClipboard.writeString(capture.indexedText) else {
            state.reportFailure("Searchable text could not be copied.")
            return
        }
        copiedSearchableText = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            copiedSearchableText = false
        }
    }

    private var original: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(capture.originalURL ?? capture.originalFilename ?? "Text capture")
                    .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted).lineLimit(3).textSelection(.enabled)
                if let bytes = capture.byteCount { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted) }
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 11)
            .overlay(alignment: .top) { if workspaceStyle == .classic { Rectangle().fill(Palette.line).frame(height: 1) } }
            .overlay(alignment: .bottom) { if workspaceStyle == .classic { Rectangle().fill(Palette.line).frame(height: 1) } }
            .captureDragSource(state: state, capture: capture)
            .buddyHelp("Drag the saved content into another app")
    }

}
