import AppKit
import Combine
import SwiftUI

struct CapturePreviewZoomChange {
    let previousRelativeScale: CGFloat
    let relativeScale: CGFloat
    let isFit: Bool
    var isContinuous: Bool = false
}

enum CaptureZoomMode: String, Sendable {
    case fit
    case native100
    case custom
}

/// Durable, content-independent state for the extended capture canvas. The owner
/// keeps one instance for as long as the capture tab should retain its position.
@MainActor
final class CaptureZoomState: ObservableObject {
    static let minimumScale: CGFloat = 0.05
    static let maximumScale: CGFloat = 16
    static let defaultTextFontSize: CGFloat = 16
    static let minimumTextFontSize: CGFloat = 11
    static let maximumTextFontSize: CGFloat = 40

    @Published private(set) var mode: CaptureZoomMode
    @Published private(set) var scale: CGFloat
    @Published private(set) var pan: CGSize = .zero
    @Published private(set) var viewportSize: CGSize = .zero
    @Published private(set) var contentSize: CGSize = .zero
    @Published private(set) var pdfPage = 0
    @Published private(set) var pdfPageCount = 0
    @Published private(set) var textFontSize: CGFloat
    @Published private(set) var isTextContent = false
    @Published private(set) var isEnabled = true
    private var availabilitySubscription: AnyCancellable?
    var quickLookDisplayState: Any?
    var onUserZoom: ((CapturePreviewZoomChange) -> Void)?
    private(set) var relativeWindowScale: CGFloat = 1
    private var retainsViewportOrigin = false
    private var compensatesScreenMovement = false
    private var viewportScreenOrigin: CGPoint?
    var textReadingOrigin = CGPoint.zero
    var textSelections: [NSValue] = []

    /// A mounted native reader owns this token. The zoom state holds it weakly,
    /// so dismantling or changing owners releases only that reader's callback.
    final class TextFontObservation {
        let willChange: (CGFloat) -> Void
        fileprivate init(_ willChange: @escaping (CGFloat) -> Void) { self.willChange = willChange }
    }
    private struct WeakTextFontObservation { weak var value: TextFontObservation? }
    private var textFontObservations: [WeakTextFontObservation] = []

    func observeTextFontWillChange(_ action: @escaping (CGFloat) -> Void) -> TextFontObservation {
        textFontObservations.removeAll { $0.value == nil }
        let token = TextFontObservation(action)
        textFontObservations.append(WeakTextFontObservation(value: token))
        return token
    }

    /// Resolve the old native reading position before any Published property
    /// starts a SwiftUI update or the owner's synchronous window resize.
    private func prepareTextFontChange(scale nextScale: CGFloat? = nil, fontSize nextFontSize: CGFloat? = nil) {
        let target = Self.clampTextFont((nextFontSize ?? textFontSize) * (nextScale ?? scale))
        guard target != Self.clampTextFont(textFontSize * scale) else { return }
        textFontObservations.removeAll { $0.value == nil }
        for token in textFontObservations.compactMap(\.value) { token.willChange(target) }
    }

    func preservePointDuringViewportResize() {
        retainsViewportOrigin = true
        compensatesScreenMovement = true
    }

    /// A user moving the window takes its content along. Retain the readable
    /// pan offset, but stop compensating for automatic zoom-driven movement.
    func suspendScreenOriginCompensation() { compensatesScreenMovement = false }

    func releaseViewportPreservation() {
        retainsViewportOrigin = false
        compensatesScreenMovement = false
        pan = clampedPan(pan)
    }

    /// Native image input reports its top-left screen origin. Window fitting
    /// can move that origin as well as resize the preview at a display edge.
    func updateViewportScreenOrigin(_ origin: CGPoint?) {
        defer { viewportScreenOrigin = origin }
        guard let origin, let previous = viewportScreenOrigin, origin != previous,
              retainsViewportOrigin, compensatesScreenMovement, mode == .custom else { return }
        let next = clampedPan(CGSize(width: pan.width + previous.x - origin.x,
                                    height: pan.height + previous.y - origin.y))
        if next != pan { pan = next }
    }
    private func publishUserZoom(previousScale: CGFloat, previousRelativeScale: CGFloat,
                                 isFit: Bool = false, isContinuous: Bool = false) {
        relativeWindowScale = isFit ? 1 : max(0.001, previousRelativeScale * scale / max(0.000001, previousScale))
        onUserZoom?(CapturePreviewZoomChange(previousRelativeScale: previousRelativeScale,
                                             relativeScale: relativeWindowScale, isFit: isFit,
                                             isContinuous: isContinuous))
    }

    init(mode: CaptureZoomMode = .fit, textFontSize: CGFloat = 16, settings: WorkspaceZoomSettings? = nil) {
        self.mode = mode
        self.scale = 1
        self.textFontSize = Self.clampTextFont(textFontSize)
        if let settings {
            isEnabled = settings.isZoomEnabled
            availabilitySubscription = settings.$isZoomEnabled.dropFirst().sink { [weak self] enabled in
                self?.isEnabled = enabled
            }
        }
    }

    var zoomPercent: Int { Int((scale * 100).rounded()) }
    private var maximumContentScale: CGFloat { isTextContent ? Self.maximumTextFontSize / textFontSize : Self.maximumScale }
    private var minimumContentScale: CGFloat { isTextContent ? Self.minimumTextFontSize / textFontSize : min(Self.minimumScale, fittedScale) }
    private var hasContentGeometry: Bool { contentSize.width > 0 && contentSize.height > 0 }
    var canZoomIn: Bool { isEnabled && hasContentGeometry && scale < maximumContentScale }
    var canZoomOut: Bool { isEnabled && hasContentGeometry && scale > minimumContentScale }
    var canPan: Bool {
        scaledContentSize.width > viewportSize.width + 0.5 ||
            scaledContentSize.height > viewportSize.height + 0.5
    }
    var scaledContentSize: CGSize {
        CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
    }

    /// Geometry can change while a tab is hidden or the board is resized. Fit
    /// follows the new viewport; custom and 100% views retain their zoom and
    /// clamp only the now-unreachable part of their pan.
    func updateGeometry(viewport: CGSize, content: CGSize) {
        let viewport = Self.validSize(viewport), content = Self.validSize(content)
        guard viewport != viewportSize || content != contentSize else { return }
        let nextScale: CGFloat
        switch mode {
        case .fit: nextScale = Self.fittedScale(viewport: viewport, content: content)
        case .native100: nextScale = 1
        case .custom: nextScale = Self.clampScale(scale, minimum: min(Self.minimumScale, scale))
        }
        prepareTextFontChange(scale: nextScale)
        let oldViewport = viewportSize
        if retainsViewportOrigin, mode == .custom, oldViewport.width > 0, oldViewport.height > 0 {
            pan = CGSize(width: pan.width + (oldViewport.width - viewport.width) / 2,
                         height: pan.height + (oldViewport.height - viewport.height) / 2)
        }
        viewportSize = viewport
        contentSize = content
        switch mode {
        case .fit:
            scale = nextScale
            pan = .zero
        case .native100, .custom:
            scale = nextScale
            pan = clampedPan(pan)
        }
    }

    func fitToScreen() {
        let previousScale = scale, previousRelativeScale = relativeWindowScale
        let nextScale = fittedScale
        prepareTextFontChange(scale: nextScale)
        mode = .fit
        scale = nextScale
        pan = .zero
        retainsViewportOrigin = false
        compensatesScreenMovement = false
        publishUserZoom(previousScale: previousScale, previousRelativeScale: previousRelativeScale, isFit: true)
    }

    func showNative100() {
        guard isEnabled else { return }
        let previousScale = scale, previousRelativeScale = relativeWindowScale
        prepareTextFontChange(scale: 1)
        mode = .native100
        scale = 1
        pan = .zero
        publishUserZoom(previousScale: previousScale, previousRelativeScale: previousRelativeScale)
    }

    func reset() {
        pdfPage = 0
        textReadingOrigin = .zero
        textSelections = []
        quickLookDisplayState = nil
        setTextFontSize(Self.defaultTextFontSize)
        fitToScreen()
    }

    func toggleFitAnd100() {
        guard isEnabled else { return }
        if mode == .fit { showNative100() }
        else { fitToScreen() }
    }

    func zoomIn(anchor: CGPoint? = nil) { zoom(by: 1.25, anchor: anchor) }
    func zoomOut(anchor: CGPoint? = nil) { zoom(by: 0.8, anchor: anchor) }

    /// `anchor` uses viewport coordinates with a top-left origin, matching AppKit
    /// input events after their coordinate conversion. The content under that
    /// point stays under the pointer while zoom changes.
    func zoom(by factor: CGFloat, anchor: CGPoint? = nil, isContinuous: Bool = false) {
        guard isEnabled, factor.isFinite, factor > 0 else { return }
        let oldScale = max(CGFloat.leastNormalMagnitude, scale)
        let previousRelativeScale = relativeWindowScale
        let minimum = isTextContent ? minimumContentScale : min(Self.minimumScale, fittedScale, oldScale)
        let nextScale = min(maximumContentScale, Self.clampScale(oldScale * factor, minimum: minimum))
        // Gesture boundaries often carry zero movement. They must not turn a
        // fitted reader into a custom view or discard its centered position.
        guard nextScale != oldScale else { return }
        prepareTextFontChange(scale: nextScale)
        mode = .custom
        let preservedViewportBeforeCallback = retainsViewportOrigin
        var anchoredPan: CGSize?
        if let anchor, viewportSize.width > 0, viewportSize.height > 0 {
            let relative = CGPoint(x: anchor.x - viewportSize.width / 2,
                                   y: anchor.y - viewportSize.height / 2)
            let ratio = nextScale / oldScale
            let proposed = CGSize(width: relative.x - (relative.x - pan.width) * ratio,
                                  height: relative.y - (relative.y - pan.height) * ratio)
            anchoredPan = proposed
            pan = proposed
        }
        scale = nextScale
        pan = clampedPan(pan)
        let missingAnchorPan = anchoredPan.map {
            CGSize(width: $0.width - pan.width, height: $0.height - pan.height)
        }
        publishUserZoom(previousScale: oldScale, previousRelativeScale: previousRelativeScale,
                        isContinuous: isContinuous || anchor != nil)
        if !preservedViewportBeforeCallback, retainsViewportOrigin, mode == .custom,
           let missingAnchorPan, missingAnchorPan != .zero {
            // The first coupled callback opts into viewport preservation only
            // after the old letterboxed viewport has clamped its anchor pan.
            // Restore just that lost delta, retaining any synchronous viewport
            // resize/screen-origin compensation already applied by the owner.
            let corrected = clampedPan(CGSize(width: pan.width + missingAnchorPan.width,
                                              height: pan.height + missingAnchorPan.height))
            if corrected != pan { pan = corrected }
        }
    }

    /// Keeps native PDFKit magnification in the same durable state as toolbar
    /// and image-canvas zoom without replacing the user's current page.
    func adoptNativeScale(_ value: CGFloat) {
        guard isEnabled, value.isFinite, value > 0 else { return }
        let next = Self.clampScale(value, minimum: min(Self.minimumScale, fittedScale, scale))
        guard abs(next - scale) > 0.0001 || mode != .custom else { return }
        let previousScale = scale, previousRelativeScale = relativeWindowScale
        prepareTextFontChange(scale: next)
        mode = .custom
        scale = next
        pan = clampedPan(pan)
        publishUserZoom(previousScale: previousScale, previousRelativeScale: previousRelativeScale,
                        isContinuous: true)
    }

    /// PDFKit computes fit using its own page insets. Keep that exact native
    /// result visible in the toolbar without turning Fit into custom zoom.
    func adoptFittedScale(_ value: CGFloat) {
        guard mode == .fit, value.isFinite, value > 0 else { return }
        let next = Self.clampScale(value, minimum: .leastNormalMagnitude)
        guard abs(next - scale) > 0.0001 else { return }
        prepareTextFontChange(scale: next)
        scale = next
        pan = .zero
    }

    func setPan(_ value: CGSize) {
        guard value.width.isFinite, value.height.isFinite else { return }
        pan = clampedPan(value)
    }

    func pan(by translation: CGSize) {
        guard translation.width.isFinite, translation.height.isFinite else { return }
        setPan(CGSize(width: pan.width + translation.width,
                      height: pan.height + translation.height))
    }

    func setPDFPageCount(_ count: Int) {
        pdfPageCount = max(0, count)
        pdfPage = clampedPDFPage(pdfPage)
    }

    func showPDFPage(_ page: Int) { pdfPage = clampedPDFPage(page) }
    func previousPDFPage() { showPDFPage(pdfPage - 1) }
    func nextPDFPage() { showPDFPage(pdfPage + 1) }

    func setTextFontSize(_ value: CGFloat) {
        let next = Self.clampTextFont(value)
        prepareTextFontChange(fontSize: next)
        textFontSize = next
    }
    func increaseTextSize() { setTextFontSize(textFontSize + 1) }
    func decreaseTextSize() { setTextFontSize(textFontSize - 1) }
    func setTextContent(_ value: Bool) { isTextContent = value }

    private var fittedScale: CGFloat { Self.fittedScale(viewport: viewportSize, content: contentSize) }

    private static func fittedScale(viewport: CGSize, content: CGSize) -> CGFloat {
        guard viewport.width > 0, viewport.height > 0,
              content.width > 0, content.height > 0 else { return 1 }
        return Self.clampScale(min(viewport.width / content.width,
                                   viewport.height / content.height), minimum: .leastNormalMagnitude)
    }

    private func clampedPan(_ candidate: CGSize) -> CGSize {
        let scaled = scaledContentSize
        var xLimit = max(0, (scaled.width - viewportSize.width) / 2)
        var yLimit = max(0, (scaled.height - viewportSize.height) / 2)
        if retainsViewportOrigin, mode == .custom {
            // Keep the old anchor when growth makes the content fit. The user
            // can still pan it, with at least a small part remaining reachable.
            xLimit = max(xLimit, (scaled.width + viewportSize.width) / 2 - min(32, scaled.width))
            yLimit = max(yLimit, (scaled.height + viewportSize.height) / 2 - min(32, scaled.height))
        }
        return CGSize(width: min(xLimit, max(-xLimit, candidate.width)),
                      height: min(yLimit, max(-yLimit, candidate.height)))
    }

    private func clampedPDFPage(_ page: Int) -> Int {
        guard pdfPageCount > 0 else { return 0 }
        return min(pdfPageCount - 1, max(0, page))
    }

    private static func validSize(_ size: CGSize) -> CGSize {
        CGSize(width: size.width.isFinite ? max(0, size.width) : 0,
               height: size.height.isFinite ? max(0, size.height) : 0)
    }

    private static func clampScale(_ value: CGFloat, minimum: CGFloat) -> CGFloat {
        min(maximumScale, max(minimum, value.isFinite ? value : 1))
    }

    private static func clampTextFont(_ value: CGFloat) -> CGFloat {
        min(maximumTextFontSize, max(minimumTextFontSize, value.isFinite ? value : defaultTextFontSize))
    }
}

enum CaptureZoomWheelIntent: Equatable {
    case zoom(CGFloat)
    case pan(CGSize)
}

/// Native magnification values are signed changes, not independent scale
/// multipliers. Use one sensitivity for the whole pinch, including its final
/// delta. Reading the actual scale each time makes reversal immediate at bounds.
/// A fitted 10,000-pixel image then responds like a small one, without adding a
/// raw 0.1 to a source-pixel scale that may start below 0.05.
struct CapturePinchInput {
    private var referenceScale: CGFloat?

    mutating func reset() { referenceScale = nil }

    mutating func factor(magnification: CGFloat, phase: NSEvent.Phase, scale: CGFloat) -> CGFloat? {
        if phase.contains(.cancelled) { reset(); return nil }
        if phase.contains(.mayBegin) { return nil }
        guard scale.isFinite, scale > 0 else { reset(); return nil }
        if phase.contains(.began) || referenceScale == nil { referenceScale = scale }
        defer { if phase.contains(.ended) || phase.isEmpty { reset() } }
        guard magnification.isFinite, magnification != 0, let referenceScale else { return nil }
        let target = scale + referenceScale * magnification
        guard target.isFinite else { return nil }
        return max(CGFloat.leastNormalMagnitude, target) / scale
    }
}

/// Pure mapping kept separate from NSEvent so both pointer behavior and bounds
/// can be covered without synthesizing global input.
struct CaptureZoomNativeInput {
    static func wheelIntent(deltaX: CGFloat, deltaY: CGFloat, isPrecise: Bool,
                            forceZoom: Bool = false) -> CaptureZoomWheelIntent {
        if forceZoom || !isPrecise {
            let exponent = min(4, max(-4, deltaY)) * 0.08
            return .zoom(exp(exponent))
        }
        return .pan(CGSize(width: -deltaX, height: deltaY))
    }
}

@MainActor
struct CaptureZoomControls: View {
    @ObservedObject var zoom: CaptureZoomState
    var contentKind: CaptureKind? = nil

    private var resetsDocumentPreview: Bool {
        switch contentKind {
        case .document, .ai, .file: return true
        default: return false
        }
    }

    var body: some View {
        BuddyActionFlow(spacing: 6) {
            HStack(spacing: 6) {
                Button(action: { zoom.zoomOut() }) { Image(systemName: "minus").frame(width: 32, height: 32) }
                    .disabled(!zoom.canZoomOut)
                    .accessibilityLabel("Zoom out")
                    .accessibilityIdentifier("capture-zoom-out")
                Text("\(zoom.zoomPercent)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .frame(minWidth: 44)
                    .accessibilityLabel("Zoom \(zoom.zoomPercent) percent")
                    .accessibilityIdentifier("capture-zoom-value")
                Button(action: { zoom.zoomIn() }) { Image(systemName: "plus").frame(width: 32, height: 32) }
                    .disabled(!zoom.canZoomIn)
                    .accessibilityLabel("Zoom in")
                    .accessibilityIdentifier("capture-zoom-in")
                Divider().frame(height: 18)
                Button { zoom.fitToScreen() } label: {
                    Text(resetsDocumentPreview ? "Reset" : "Fit").frame(minWidth: 32, minHeight: 32)
                }
                    .accessibilityLabel(resetsDocumentPreview ? "Reset document preview" : "Fit to Screen")
                    .accessibilityHint(resetsDocumentPreview
                        ? "Restore the preview size; document scrolling stays available"
                        : "Restore the fitted preview")
                    .accessibilityIdentifier("capture-zoom-fit")
                DaBinMenu(.zoom) {
                    DaBinMenuAction("100%") { zoom.showNative100() }
                        .disabled(!zoom.isEnabled)
                        .accessibilityIdentifier("capture-zoom-100")
                    DaBinMenuAction("Reset View") { zoom.reset() }
                        .accessibilityIdentifier("capture-zoom-reset")
                    if zoom.isTextContent {
                        DaBinMenuAction("Decrease text size") { zoom.decreaseTextSize() }
                            .disabled(zoom.textFontSize <= CaptureZoomState.minimumTextFontSize)
                            .accessibilityIdentifier("capture-text-size-decrease")
                        DaBinMenuAction("Increase text size") { zoom.increaseTextSize() }
                            .disabled(zoom.textFontSize >= CaptureZoomState.maximumTextFontSize)
                            .accessibilityIdentifier("capture-text-size-increase")
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32) }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("More preview zoom options")
                .accessibilityIdentifier("capture-zoom-more")
            }.fixedSize()
            if zoom.pdfPageCount > 1 {
                HStack(spacing: 6) {
                    Button(action: { zoom.previousPDFPage() }) { Image(systemName: "chevron.left").frame(width: 32, height: 32) }
                        .disabled(zoom.pdfPage == 0)
                        .accessibilityLabel("Previous PDF page")
                        .accessibilityIdentifier("capture-pdf-previous")
                    Text("\(zoom.pdfPage + 1) / \(zoom.pdfPageCount)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .accessibilityLabel("Page \(zoom.pdfPage + 1) of \(zoom.pdfPageCount)")
                        .accessibilityIdentifier("capture-pdf-page")
                    Button(action: { zoom.nextPDFPage() }) { Image(systemName: "chevron.right").frame(width: 32, height: 32) }
                        .disabled(zoom.pdfPage + 1 >= zoom.pdfPageCount)
                        .accessibilityLabel("Next PDF page")
                        .accessibilityIdentifier("capture-pdf-next")
                }.fixedSize()
            }
        }
        .readerButtonStyle(.borderless, iconOnly: true)
        .controlSize(.small)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture zoom controls")
    }
}


/// A temporary preview expansion is owned by the native window controller. It
/// uses the workspace frame policy and an immutable baseline to avoid drift at
/// display limits. The controller discards it on an explicit manual resize.
@MainActor
struct CapturePreviewWindowSession {
    let captureID: UUID
    private(set) var restoreFrame: CGRect
    let referenceScale: CGFloat
    private var geometry: WorkspaceZoomGeometry

    init?(captureID: UUID, frame: CGRect, relativeScale: CGFloat) {
        guard relativeScale.isFinite, relativeScale > 0,
              let geometry = WorkspaceZoomGeometry(frame: frame, factor: 1) else { return nil }
        self.captureID = captureID
        self.restoreFrame = frame
        self.referenceScale = relativeScale
        self.geometry = geometry
    }

    mutating func move(by delta: CGPoint) {
        guard delta.x.isFinite, delta.y.isFinite else { return }
        restoreFrame.origin.x += delta.x
        restoreFrame.origin.y += delta.y
        geometry.move(to: CGPoint(x: restoreFrame.minX, y: restoreFrame.maxY))
    }

    func frame(relativeScale: CGFloat, visible: CGRect) -> CGRect? {
        geometry.frame(relativeScale: relativeScale / referenceScale, visible: visible)
    }
}
