import AppKit
import Darwin
import SwiftUI

/// Exact source identity must survive SwiftUI value comparison before a native
/// update is requested. Keep the original String storage; never normalise, hash
/// by length, or recreate the native reader to notice canonically equal edits.
struct CaptureTextSource: Equatable {
    let value: String
    init(_ value: String) { self.value = value }
    static func == (left: Self, right: Self) -> Bool {
        hasSameBytes(left.value, right.value)
    }

    /// Keep exact source bytes while avoiding an element-by-element walk for
    /// the unchanged strings repeatedly compared by SwiftUI and native layout.
    /// Both pointers remain inside the storage-borrow closures. This helper
    /// allocates no explicit extra buffer and retains no text representation;
    /// a bridged String is never assumed to provide contiguous UTF-8 storage.
    static func hasSameBytes(_ left: String, _ right: String) -> Bool {
        let comparison = left.utf8.withContiguousStorageIfAvailable { leftBytes in
            right.utf8.withContiguousStorageIfAvailable { rightBytes in
                guard leftBytes.count == rightBytes.count else { return false }
                guard !leftBytes.isEmpty else { return true }
                guard let leftAddress = leftBytes.baseAddress,
                      let rightAddress = rightBytes.baseAddress else { return false }
                if leftAddress == rightAddress { return true }
                return memcmp(leftAddress, rightAddress, leftBytes.count) == 0
            }
        }
        if let buffered = comparison, let equal = buffered { return equal }
        // Contiguous UTF-8 storage is optional. Preserve the original exact
        // comparison for any String representation that cannot provide it.
        return left.utf8.elementsEqual(right.utf8)
    }
}

/// Native selectable text reflows at a real font size. Its visible character,
/// selection and scroll state survive zoom and layout changes independently of
/// the inspector's editors, with no truncated "extended" reading gate.
@MainActor
struct CaptureSelectableTextReader: NSViewRepresentable {
    let text: CaptureTextSource
    let link: URL?
    @ObservedObject var zoom: CaptureZoomState
    let viewport: CGSize

    func makeCoordinator() -> Coordinator { Coordinator(zoom: zoom) }
    func makeNSView(context: Context) -> CaptureTextScrollView {
        // Establish the clip geometry before mounting an autoresizing text
        // document. A zero-sized clip would add its first width delta to an
        // already viewport-sized reader and trigger native caret autoscroll.
        let scroll = CaptureTextScrollView(frame: CGRect(origin: .zero, size: viewport))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let content = scroll.contentSize
        let readerSize = NSSize(width: max(1, content.width), height: max(1, content.height))
        let reader = NSTextView(usingTextLayoutManager: true)
        reader.setFrameSize(readerSize)
        reader.isEditable = false; reader.isSelectable = true; reader.isRichText = false
        reader.drawsBackground = false
        reader.isVerticallyResizable = true; reader.isHorizontallyResizable = false
        // TextKit2 owns its complete document extent and viewport. Native
        // width tracking stays inside the scroll host's reading-state guard.
        reader.autoresizingMask = [.width]
        reader.minSize = NSSize(width: 0, height: readerSize.height)
        reader.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                height: CGFloat.greatestFiniteMagnitude)
        reader.textContainerInset = NSSize(width: 20, height: 20)
        reader.textContainer?.lineFragmentPadding = 0
        reader.textContainer?.widthTracksTextView = true
        reader.textContainer?.heightTracksTextView = false
        reader.setAccessibilityIdentifier("capture-preview-text-body")
        reader.setAccessibilityLabel("Complete capture text")
        scroll.documentView = reader
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.connect(scroll, reader: reader)
        return scroll
    }

    func updateNSView(_ scroll: CaptureTextScrollView, context: Context) {
        context.coordinator.update(scroll, text: text.value, link: link, viewport: viewport, zoom: zoom)
    }

    static func dismantleNSView(_ view: CaptureTextScrollView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator {
        var zoom: CaptureZoomState
        var applying = false
        var renderedText: String?
        var renderedFontSize: CGFloat?
        var renderedLink: URL?
        private var detectedWebLinks: [(NSRange, URL)] = []
        var renderedViewport: CGSize?
        var measuredContainerWidth: CGFloat?
        private struct Request {
            let text: String
            let link: URL?
            let viewport: CGSize
        }
        private struct ReadingAnchor {
            let character: Int
            let relativeY: CGFloat
        }
        private struct ReadingIntent {
            let anchor: ReadingAnchor
            let fontSize: CGFloat
            let origin: CGPoint
        }
        private var request: Request?
        private var hasPendingRequest = false
        private var hasPendingInitialExtent = false
        private var nativeReadingAnchor: ReadingIntent?
        private var logicalReadingAnchor: ReadingIntent?
        private weak var scroll: CaptureTextScrollView?
        private var nativeGeometryDepth = 0
        private var applyingBeforeNativeGeometry = false
        private var tokens: [NSObjectProtocol] = []
        private var textFontObservation: CaptureZoomState.TextFontObservation?
        init(zoom: CaptureZoomState) { self.zoom = zoom }

        /// Swift String equality treats NFC/NFD spellings as equal. A capture
        /// must retain the actual source bytes for native display and copying.
        private static func matchesSourceText(_ previous: String?, _ current: String) -> Bool {
            guard let previous else { return false }
            return CaptureTextSource.hasSameBytes(previous, current)
        }

        func update(_ scroll: CaptureTextScrollView, text: String, link: URL?, viewport: CGSize, zoom: CaptureZoomState) {
            let sameOwner = self.zoom === zoom
            if !sameOwner || !Self.matchesSourceText(request?.text, text) { clearReadingAnchors() }
            if !sameOwner { textFontObservation = nil }
            self.zoom = zoom
            if !sameOwner { observeTextFontInput() }
            request = Request(text: text, link: link, viewport: viewport)
            // SwiftUI can publish the final viewport before AppKit commits the
            // corresponding native frame. Apply font and width together after
            // that native layout, including first mount and font-only changes.
            hasPendingRequest = true
            scroll.needsLayout = true
        }

        private func observeTextFontInput() {
            textFontObservation = zoom.observeTextFontWillChange { [weak self] fontSize in
                guard let self, let scroll = self.scroll, let source = self.request?.text else { return }
                self.captureAnchorBeforeFontChange(in: scroll, source: source, fontSize: fontSize)
            }
        }

        /// The zoom owner calls before Published changes, while the old native
        /// font and unclipped viewport still describe this user input. Never
        /// query AppKit from updateNSView to establish this reading intent.
        private func captureAnchorBeforeFontChange(in scroll: CaptureTextScrollView, source: String, fontSize: CGFloat) {
            guard !applying, nativeGeometryDepth == 0,
                  Self.matchesSourceText(renderedText, source), let renderedFontSize,
                  renderedFontSize != fontSize,
                  let reader = scroll.documentView as? NSTextView,
                  zoom.textReadingOrigin.y >= reader.textContainerInset.height else { return }
            discardInvalidReadingAnchors(for: fontSize)
            // More than one update can describe the same input before layout.
            // Its first valid intent owns all of those native callbacks.
            guard nativeReadingAnchor == nil, let anchor = visibleAnchor(in: reader) else { return }
            nativeReadingAnchor = ReadingIntent(anchor: anchor, fontSize: fontSize, origin: zoom.textReadingOrigin)
        }

        private var effectiveFontSize: CGFloat {
            min(CaptureZoomState.maximumTextFontSize,
                max(CaptureZoomState.minimumTextFontSize, zoom.textFontSize * zoom.scale))
        }

        private func clearReadingAnchors() {
            nativeReadingAnchor = nil
            logicalReadingAnchor = nil
        }

        private func discardInvalidReadingAnchors(for fontSize: CGFloat) {
            // New font input and explicit model resets start a new reading
            // intent; a prior line's character must not override either one.
            if let value = nativeReadingAnchor,
               value.fontSize != fontSize || value.origin != zoom.textReadingOrigin { nativeReadingAnchor = nil }
            if let value = logicalReadingAnchor,
               value.fontSize != fontSize || value.origin != zoom.textReadingOrigin { logicalReadingAnchor = nil }
        }

        /// Resolve only one character/paragraph through TextKit2. Accessing
        /// NSTextView's legacy manager would switch the engine and defeat its
        /// native viewport layout, so all geometry stays on this network.
        private func characterRange(_ character: Int, in content: NSTextContentStorage) -> NSTextRange? {
            guard let storage = content.textStorage, storage.length > 0 else { return nil }
            let index = min(max(0, character), storage.length - 1), start = content.documentRange.location
            guard let a = content.location(start, offsetBy: index),
                  let b = content.location(start, offsetBy: index + 1) else { return nil }
            return NSTextRange(location: a, end: b)
        }

        private func characterRect(_ character: Int, in reader: NSTextView) -> CGRect? {
            guard let manager = reader.textLayoutManager, let content = reader.textContentStorage,
                  let range = characterRange(character, in: content) else { return nil }
            manager.ensureLayout(for: range)
            var frame: CGRect?
            manager.enumerateTextSegments(in: range, type: .standard, options: []) { _, rect, _, _ in
                frame = frame.map { $0.union(rect) } ?? rect
                return true
            }
            return frame?.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }

        private func visibleAnchor(in reader: NSTextView) -> ReadingAnchor? {
            guard let manager = reader.textLayoutManager, let storage = reader.textContentStorage?.textStorage,
                  storage.length > 0 else { return nil }
            let point = CGPoint(x: reader.textContainerOrigin.x,
                                y: max(reader.textContainerOrigin.y, reader.visibleRect.minY))
            // Use native insertion-point hit testing (view coordinates), which
            // handles actual Unicode/BiDi lines. Verify that the shared NSTextView
            // API did not switch this view to the legacy compatibility engine.
            let character = reader.characterIndexForInsertion(at: point)
            guard reader.textLayoutManager === manager, character != NSNotFound,
                  let frame = characterRect(min(character, storage.length - 1), in: reader) else { return nil }
            return ReadingAnchor(character: min(character, storage.length - 1),
                                 relativeY: frame.minY - reader.visibleRect.minY)
        }

        private func readingAnchorBeforeNativeGeometry() -> ReadingIntent? {
            guard let request, Self.matchesSourceText(renderedText, request.text),
                  let reader = scroll?.documentView as? NSTextView,
                  zoom.textReadingOrigin.y >= reader.textContainerInset.height else { return nil }
            let fontSize = effectiveFontSize
            discardInvalidReadingAnchors(for: fontSize)
            if let nativeReadingAnchor { return nativeReadingAnchor }
            if let logicalReadingAnchor { return logicalReadingAnchor }
            guard let anchor = visibleAnchor(in: reader) else { return nil }
            return ReadingIntent(anchor: anchor, fontSize: fontSize, origin: zoom.textReadingOrigin)
        }

        private func layoutViewport(in reader: NSTextView) {
            reader.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }

        /// AppKit can relocate fragment geometry as its native viewport moves.
        /// Re-read the actual residual after each synchronous native layout;
        /// cap the correction at three passes and never repair drift later.
        private func restore(_ anchor: ReadingAnchor, in reader: NSTextView, scroll: CaptureTextScrollView) -> Bool {
            guard let manager = reader.textLayoutManager, let content = reader.textContentStorage,
                  let range = characterRange(anchor.character, in: content) else { return false }
            // Native reflow may already have retained the requested character.
            // Verify its actual geometry before relocating: an unchanged state
            // delivery must not scroll away and back or rebuild the viewport.
            if let frame = characterRect(anchor.character, in: reader),
               abs(frame.minY - reader.visibleRect.minY - anchor.relativeY) <= 0.5 { return true }
            // Relocate the native viewport to this character before scrolling.
            // scrollRangeToVisible can apply its own selection/viewport intent
            // during a coupled shrink; this public API establishes ours first.
            let suggested = manager.textViewportLayoutController.relocateViewport(to: range.location)
            guard suggested.isFinite else { return false }
            var proposed = scroll.contentView.bounds
            proposed.origin.y = suggested + reader.textContainerOrigin.y - anchor.relativeY
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            layoutViewport(in: reader)
            for _ in 0..<3 {
                guard let frame = characterRect(anchor.character, in: reader) else { return false }
                let residual = frame.minY - reader.visibleRect.minY - anchor.relativeY
                if abs(residual) <= 0.5 { return true }
                var proposed = scroll.contentView.bounds
                proposed.origin.y = frame.minY - anchor.relativeY
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
                layoutViewport(in: reader)
                guard let after = characterRect(anchor.character, in: reader) else { return false }
                if abs(after.minY - reader.visibleRect.minY - anchor.relativeY) <= 0.5 { return true }
            }
            return false
        }

        private func beginNativeGeometry() {
            if nativeGeometryDepth == 0 {
                // Native clip sizing can reflow NSTextView before our next
                // render. Capture its current character before calling super.
                if !applying { nativeReadingAnchor = readingAnchorBeforeNativeGeometry() }
                applyingBeforeNativeGeometry = applying
                applying = true
            }
            nativeGeometryDepth += 1
        }

        private func endNativeGeometry(in scroll: CaptureTextScrollView) {
            guard nativeGeometryDepth > 0 else { return }
            nativeGeometryDepth -= 1
            guard nativeGeometryDepth == 0 else { return }
            applying = applyingBeforeNativeGeometry
            // Native tiling can finish before the clip actually resizes. Keep
            // the same character until font and final viewport are committed.
            if !applying, hasPendingRequest || renderedViewport != scroll.contentSize
                || (hasPendingInitialExtent && scroll.window != nil) {
                hasPendingRequest = false
                applyCurrentRequest(to: scroll)
            }
        }

        private func applyCurrentRequest(to scroll: CaptureTextScrollView) {
            guard !applying, let request else { return }
            // Native layout can introduce a legacy scroller. Resolve that
            // bounded width feedback now; nested native layout never re-enters.
            for _ in 0..<3 {
                apply(request, to: scroll)
                resolveInitialExtentIfReady(in: scroll)
                guard let reader = scroll.documentView as? NSTextView else { return }
                let content = scroll.contentSize
                let width = max(1, content.width.isFinite && content.width > 0 ? content.width : request.viewport.width)
                let height = max(1, content.height.isFinite && content.height > 0 ? content.height : request.viewport.height)
                if measuredContainerWidth == max(1, width - reader.textContainerInset.width * 2),
                   renderedViewport == CGSize(width: width, height: height) { break }
            }
        }

        /// A newly rendered document starts with its complete native extent so
        /// the first scrollbar and height-only resize have a stable baseline.
        /// Wait for the mounted native viewport/container, rather than doing a
        /// full reflow at an unmounted or one-point placeholder width. Later
        /// font/width inputs use TextKit2's native viewport layout and anchors.
        private func resolveInitialExtentIfReady(in scroll: CaptureTextScrollView) {
            guard hasPendingInitialExtent, scroll.window != nil,
                  let request, Self.matchesSourceText(renderedText, request.text),
                  let reader = scroll.documentView as? NSTextView,
                  let manager = reader.textLayoutManager, let content = reader.textContentStorage,
                  let container = manager.textContainer else { return }
            let clip = scroll.contentSize
            guard clip.width.isFinite, clip.height.isFinite, clip.width > 1, clip.height > 1,
                  request.viewport.width > 1, request.viewport.height > 1,
                  renderedViewport == clip,
                  measuredContainerWidth == container.containerSize.width,
                  container.containerSize.width == max(1, clip.width - reader.textContainerInset.width * 2)
            else { return }
            // Clear before native callbacks. A genuinely newer text request can
            // set the flag again; it must never be consumed by this document.
            hasPendingInitialExtent = false
            let wasApplying = applying, origin = scroll.contentView.bounds.origin
            let initialWidth = container.containerSize.width
            applying = true
            defer { applying = wasApplying }
            manager.ensureLayout(for: content.documentRange)
            layoutViewport(in: reader)
            var proposed = scroll.contentView.bounds; proposed.origin = origin
            let constrained = scroll.contentView.constrainBoundsRect(proposed).origin
            if scroll.contentView.bounds.origin != constrained {
                scroll.contentView.scroll(to: constrained)
                scroll.reflectScrolledClipView(scroll.contentView)
                layoutViewport(in: reader)
            }
            let actual = scroll.contentView.bounds.origin
            if zoom.textReadingOrigin != actual { zoom.textReadingOrigin = actual }
            // Initial full layout can reveal/hide a legacy native scroller.
            // Resolve that initial width feedback in the existing bounded
            // configure loop before considering this new document complete.
            // Once settled, later zoom/width changes never set this flag.
            let finalWidth = max(1, scroll.contentSize.width - reader.textContainerInset.width * 2)
            if Self.matchesSourceText(self.request?.text, request.text), Self.matchesSourceText(renderedText, request.text),
               initialWidth != finalWidth || container.containerSize.width != finalWidth {
                hasPendingInitialExtent = true
            }
        }

        private func apply(_ request: Request, to scroll: CaptureTextScrollView) {
            guard let reader = scroll.documentView as? NSTextView,
                  let manager = reader.textLayoutManager, let content = reader.textContentStorage,
                  let storage = content.textStorage, let container = manager.textContainer else { return }
            let fontSize = effectiveFontSize, text = request.text, link = request.link
            let sameText = Self.matchesSourceText(renderedText, text)
            if !sameText { hasPendingInitialExtent = true }
            let attributesChanged = !sameText || renderedFontSize != fontSize || renderedLink != link
            // Legacy native scrollers can take width from the clip even when
            // overlay is preferred. Track the actual available viewport.
            let clip = scroll.contentSize
            let width = max(1, clip.width.isFinite && clip.width > 0 ? clip.width : request.viewport.width)
            let height = max(1, clip.height.isFinite && clip.height > 0 ? clip.height : request.viewport.height)
            let viewport = CGSize(width: width, height: height)
            let widthChanged = measuredContainerWidth != max(1, width - reader.textContainerInset.width * 2)
            let viewportChanged = renderedViewport != viewport
            let oldOrigin = zoom.textReadingOrigin
            discardInvalidReadingAnchors(for: fontSize)
            var anchor = sameText ? (nativeReadingAnchor ?? logicalReadingAnchor)?.anchor : nil
            nativeReadingAnchor = nil
            if anchor == nil, sameText, oldOrigin.y >= reader.textContainerInset.height,
               attributesChanged || widthChanged || viewportChanged { anchor = visibleAnchor(in: reader) }
            applying = true
            defer { applying = false }
            let selections = zoom.textSelections
            let foreground = NSColor(Palette.foreground)
            if attributesChanged {
                if !sameText { detectedWebLinks = DetectedWebLinks.matches(text) }
                let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = fontSize * 0.25
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: foreground,
                    .paragraphStyle: paragraph]
                content.performEditingTransaction {
                    if sameText { storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length)) }
                    else { storage.setAttributedString(NSAttributedString(string: text, attributes: attributes)) }
                    for (range, url) in detectedWebLinks { storage.addAttribute(.link, value: url, range: range) }
                    if let link {
                        let range = (text as NSString).range(of: link.absoluteString)
                        if range.location != NSNotFound { storage.addAttribute(.link, value: link, range: range) }
                    }
                }
                renderedText = text; renderedFontSize = fontSize; renderedLink = link
            }
            // Keep the adaptive color object. Theme delivery must not rewrite
            // native metrics or replace the content/selection/viewport engine.
            if reader.textColor?.isEqual(foreground) != true { reader.textColor = foreground }
            let minimum = NSSize(width: 0, height: height)
            if reader.minSize != minimum { reader.minSize = minimum }
            if reader.frame.width != width {
                reader.setFrameSize(NSSize(width: width, height: reader.frame.height))
            }
            let count = storage.length
            let desired = selections.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : selections.map {
                let range = $0.rangeValue, location = min(count, $0.rangeValue.location)
                return NSValue(range: NSRange(location: location, length: min(range.length, count - location)))
            }
            if reader.selectedRanges != desired { reader.selectedRanges = desired }
            if attributesChanged || widthChanged { layoutViewport(in: reader) }
            var restored = false
            if let anchor { restored = restore(anchor, in: reader, scroll: scroll) }
            else {
                var proposed = scroll.contentView.bounds; proposed.origin = oldOrigin
                let origin = scroll.contentView.constrainBoundsRect(proposed).origin
                if scroll.contentView.bounds.origin != origin {
                    scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView)
                    layoutViewport(in: reader)
                }
            }
            let origin = scroll.contentView.bounds.origin
            if zoom.textReadingOrigin != origin { zoom.textReadingOrigin = origin }
            if sameText, let anchor, restored {
                logicalReadingAnchor = ReadingIntent(anchor: anchor, fontSize: fontSize, origin: origin)
            } else { logicalReadingAnchor = nil }
            measuredContainerWidth = container.containerSize.width
            renderedViewport = scroll.contentSize
        }

        func connect(_ scroll: CaptureTextScrollView, reader: NSTextView) {
            self.scroll = scroll
            observeTextFontInput()
            scroll.onNativeGeometryWillChange = { [weak self] in self?.beginNativeGeometry() }
            scroll.onNativeGeometryDidChange = { [weak self, weak scroll] in
                guard let self, let scroll else { return }
                self.endNativeGeometry(in: scroll)
            }
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView, queue: .main) { [weak self, weak scroll] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.applying, let scroll else { return }
                        let origin = scroll.contentView.bounds.origin
                        if self.zoom.textReadingOrigin != origin { self.clearReadingAnchors() }
                        self.zoom.textReadingOrigin = origin
                    }
                })
            tokens.append(center.addObserver(forName: NSTextView.didChangeSelectionNotification,
                object: reader, queue: .main) { [weak self, weak reader] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.applying, let reader else { return }
                        let selections = reader.selectedRanges
                        if self.zoom.textSelections != selections { self.clearReadingAnchors() }
                        self.zoom.textSelections = selections
                    }
                })
        }
        func stop() {
            textFontObservation = nil
            scroll?.onNativeGeometryWillChange = nil
            scroll?.onNativeGeometryDidChange = nil
            scroll = nil; request = nil; hasPendingRequest = false; clearReadingAnchors()
            nativeGeometryDepth = 0; applyingBeforeNativeGeometry = false; applying = false
            hasPendingInitialExtent = false
            tokens.forEach(NotificationCenter.default.removeObserver); tokens = []
        }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}

@MainActor
final class CaptureTextScrollView: NSScrollView, DaBinDocumentGestureOwner {
    var onNativeGeometryWillChange: (() -> Void)?
    var onNativeGeometryDidChange: (() -> Void)?

    // Only synchronous native geometry is guarded. Ordinary wheel, keyboard,
    // link and selection scrolling keeps its normal bounds/selection observers.
    override func layout() {
        onNativeGeometryWillChange?()
        super.layout()
        onNativeGeometryDidChange?()
    }

    override func tile() {
        onNativeGeometryWillChange?()
        super.tile()
        onNativeGeometryDidChange?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        onNativeGeometryWillChange?()
        super.setFrameSize(newSize)
        onNativeGeometryDidChange?()
    }
}
