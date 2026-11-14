import AppKit
import AVKit
import Combine
import PDFKit
import QuickLookUI
import SwiftUI

@MainActor
struct ExtendedCaptureCanvas: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let store: CaptureStore
    @ObservedObject var capture: Capture
    @ObservedObject var zoom: CaptureZoomState
    private let textSourceOverride: CaptureTextSource?
    var onOpenOriginal: (() -> Void)? = nil

    init(store: CaptureStore, capture: Capture, zoom: CaptureZoomState,
         textContentOverride: String? = nil, onOpenOriginal: (() -> Void)? = nil) {
        self.store = store
        _capture = ObservedObject(wrappedValue: capture)
        _zoom = ObservedObject(wrappedValue: zoom)
        textSourceOverride = textContentOverride.map(CaptureTextSource.init)
        self.onOpenOriginal = onOpenOriginal
    }

    var body: some View {
        Group {
            switch capture.kind {
            case .image:
                if let file = CapturePreviewFileReference.original(store: store, capture: capture) {
                    ExtendedCaptureImage(file: file, title: capture.title, zoom: zoom, onOpenOriginal: onOpenOriginal)
                } else { unavailable }
            case .pdf:
                if let url = store.managedURL(for: capture) {
                    ExtendedCapturePDF(url: url, zoom: zoom, onOpenOriginal: onOpenOriginal)
                } else { unavailable }
            case .video:
                if let url = store.managedURL(for: capture) {
                    ExtendedCaptureVideo(url: url, zoom: zoom, onOpenOriginal: onOpenOriginal)
                } else { unavailable }
            case .document, .ai, .file:
                if let url = store.managedURL(for: capture) {
                    ExtendedCaptureQuickLook(url: url, zoom: zoom, onOpenOriginal: onOpenOriginal)
                } else { unavailable }
            case .text, .task, .link:
                ExtendedCaptureText(text: CaptureTextSource(displayedText), zoom: zoom, link: capture.kind == .link ? contentLink : nil)
            }
        }
        .padding(workspaceStyle == .bubble ? DaBinBubbleShape.contentInsets(for: .card) : EdgeInsets())
        .background {
            if workspaceStyle == .bubble { DaBinBubbleSurface(tint: accent, role: .card) }
            else { Palette.surface }
        }
        .clipShape(workspaceStyle == .bubble ? AnyShape(DaBinBubbleShape(role: .card))
                   : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extended capture: \(capture.title)")
        .accessibilityIdentifier("capture-extended-canvas")
        .onAppear { configureContentKind() }
        .onChange(of: capture.kind) { _, _ in configureContentKind() }
    }

    private var isTextual: Bool { capture.kind == .text || capture.kind == .task || capture.kind == .link }

    private func configureContentKind() {
        zoom.setTextContent(isTextual)
        if capture.kind != .pdf { zoom.setPDFPageCount(0) }
    }

    private var contentLink: URL? {
        guard let value = capture.originalURL, let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private var displayedText: String {
        if let textSourceOverride { return textSourceOverride.value }
        if capture.kind == .link {
            return [capture.title, capture.originalURL].compactMap { value in
                guard let value, !value.isEmpty else { return nil }
                return value
            }.joined(separator: "\n\n")
        }
        return capture.originalText.flatMap { $0.isEmpty ? nil : $0 }
            ?? (capture.indexedText.isEmpty ? nil : capture.indexedText)
            ?? (capture.previewDescription.isEmpty ? capture.title : capture.previewDescription)
    }

    private var unavailable: some View {
        CapturePreviewFailure(message: "The saved file is unavailable. Its capture details are still kept.",
                              retry: nil, openOriginal: onOpenOriginal)
            .accessibilityIdentifier("capture-extended-unavailable")
    }
}

@MainActor
private struct ExtendedCaptureImage: View {
    let file: CapturePreviewFileReference
    let title: String
    @ObservedObject var zoom: CaptureZoomState
    var onOpenOriginal: (() -> Void)? = nil
    @State private var retryRevision = 0
    private struct LoadKey: Hashable { let file: CapturePreviewFileReference; let retry: Int }
    @Environment(\.displayScale) private var displayScale
    @StateObject private var loader = CaptureProgressiveImageLoader()

    private var request: CapturePreviewImageRequest? {
        guard loader.file == file, let stamp = loader.fileStamp,
              zoom.viewportSize.width > 0, zoom.viewportSize.height > 0,
              let pixels = CaptureImageResolution.maximumPixelSize(content: loader.contentSize,
                  scale: min(zoom.scale, min(zoom.viewportSize.width / loader.contentSize.width,
                                            zoom.viewportSize.height / loader.contentSize.height)),
                  displayScale: displayScale) else { return nil }
        return CapturePreviewImageRequest(file: file, maximumPixelSize: pixels, revision: "extended-original",
                                          expectedFileStamp: stamp)
    }

    private var regionRequest: CaptureImageRegionRequest? {
        guard let request, let stamp = loader.fileStamp,
              let plan = CaptureImageRegionPlan.make(content: loader.contentSize, viewport: zoom.viewportSize,
                  scale: zoom.scale, pan: zoom.pan, displayScale: displayScale,
                  basePixelSize: request.maximumPixelSize) else { return nil }
        return CaptureImageRegionRequest(file: file, expectedFileStamp: stamp, plan: plan)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Palette.soft
                if loader.file == file, let image = loader.image {
                    CaptureImageViewport(image: image, contentSize: loader.contentSize,
                        scale: zoom.scale, pan: zoom.pan, title: title, region: loader.region)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else if let error = loader.loadError {
                    CapturePreviewFailure(message: error, retry: { retryRevision += 1 }, openOriginal: onOpenOriginal)
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading image")
                }
                if loader.image != nil { CaptureZoomInteractionSurface(zoom: zoom)
                    .accessibilityHidden(true) }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .clipped()
            .onAppear { updateGeometry(geometry.size) }
            .onChange(of: geometry.size) { _, size in updateGeometry(size) }
        }
        .task(id: LoadKey(file: file, retry: retryRevision)) { await loader.prepare(file, zoom: zoom) }
        .task(id: request) {
            guard let request else { return }
            await loader.load(request, zoom: zoom)
        }
        .task(id: regionRequest) { await loader.loadRegion(regionRequest, zoom: zoom) }
    }

    private func updateGeometry(_ viewport: CGSize) {
        zoom.updateGeometry(viewport: viewport, content: loader.file == file ? loader.contentSize : .zero)
    }
}

@MainActor
private struct ExtendedCapturePDF: View {
    let url: URL
    @ObservedObject var zoom: CaptureZoomState
    var onOpenOriginal: (() -> Void)? = nil
    @State private var loadFailed = false
    @State private var retryRevision = 0
    private struct LoadKey: Hashable { let url: URL; let retry: Int }
    @State private var document: PDFDocument?
    @State private var pageSize = CGSize.zero

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let document {
                    ExtendedPDFView(document: document, viewport: geometry.size, zoom: zoom)
                } else if loadFailed {
                    CapturePreviewFailure(message: "This PDF could not be opened.",
                        retry: { retryRevision += 1 }, openOriginal: onOpenOriginal)
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading PDF")
                }
            }
            .background(CaptureZoomPassiveInputSurface(zoom: zoom,
                handlesMagnification: false, preciseScrollPansState: false, handlesWheelZoom: false))
            .onAppear { updateGeometry(geometry.size) }
            .onChange(of: geometry.size) { _, size in updateGeometry(size) }
            .onChange(of: pageSize) { _, _ in updateGeometry(geometry.size) }
        }
        .task(id: LoadKey(url: url, retry: retryRevision)) {
            loadFailed = false
            let loaded = PDFDocument(url: url)
            guard !Task.isCancelled else { return }
            document = loaded.flatMap { $0.pageCount > 0 ? $0 : nil }
            loadFailed = document == nil
            zoom.setPDFPageCount(loaded?.pageCount ?? 0)
            updatePageSize(loaded)
        }
        .onChange(of: zoom.pdfPage) { _, _ in updatePageSize(document) }
    }

    private func updatePageSize(_ document: PDFDocument?) {
        guard let document, let page = document.page(at: zoom.pdfPage) else {
            pageSize = .zero
            return
        }
        pageSize = page.bounds(for: .mediaBox).size
    }

    private func updateGeometry(_ viewport: CGSize) {
        zoom.updateGeometry(viewport: viewport, content: pageSize)
    }
}

@MainActor
private struct ExtendedPDFView: NSViewRepresentable {
    let document: PDFDocument
    let viewport: CGSize
    @ObservedObject var zoom: CaptureZoomState

    func makeCoordinator() -> Coordinator { Coordinator(zoom: zoom) }

    func makeNSView(context: Context) -> ExtendedNativePDFView {
        // PDFKit lays out the document synchronously when it is assigned.
        // Give that first layout the real viewport instead of a zero-size view;
        // SwiftUI will continue to own subsequent frame changes normally.
        let view = ExtendedNativePDFView(frame: CGRect(origin: .zero, size: viewport))
        view.zoom = zoom
        view.displayMode = .singlePage
        view.displayBox = .mediaBox
        view.displaysPageBreaks = false
        view.backgroundColor = .clear
        view.minScaleFactor = CaptureZoomState.minimumScale
        view.maxScaleFactor = CaptureZoomState.maximumScale
        view.document = document
        context.coordinator.connect(view)
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: ExtendedNativePDFView, context: Context) {
        context.coordinator.zoom = zoom
        view.zoom = zoom
        apply(to: view, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ view: ExtendedNativePDFView, coordinator: Coordinator) {
        coordinator.stop()
        view.stop()
    }

    private func apply(to view: ExtendedNativePDFView, coordinator: Coordinator) {
        // PDFKit posts scale notifications synchronously from these setters.
        // A model-driven update must not become another user zoom callback.
        coordinator.applying = true
        defer { coordinator.applying = false }
        if view.document !== document {
            view.clearZoomAnchor()
            view.document = document
        }
        if zoom.mode == .fit {
            view.clearZoomAnchor()
            view.autoScales = true
        } else {
            view.autoScales = false
            if abs(view.scaleFactor - zoom.scale) > 0.001 { view.scaleFactor = zoom.scale }
        }
        guard let page = document.page(at: zoom.pdfPage), view.currentPage !== page else { return }
        view.clearZoomAnchor()
        view.go(to: page)
    }

    @MainActor
    final class Coordinator: NSObject {
        var zoom: CaptureZoomState
        var applying = false
        private weak var view: ExtendedNativePDFView?
        private var observers: [NSObjectProtocol] = []

        init(zoom: CaptureZoomState) { self.zoom = zoom }

        func connect(_ view: ExtendedNativePDFView) {
            self.view = view
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) {
                [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.applying, let view, self.view === view else { return }
                    view.nativeScaleDidChange()
                }
            })
            observers.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) {
                [weak self, weak view] _ in
                Task { @MainActor [weak self, weak view] in
                    guard let self, let view, self.view === view,
                          let document = view.document, let page = view.currentPage else { return }
                    let index = document.index(for: page)
                    if index != NSNotFound { self.zoom.showPDFPage(index) }
                }
            })
        }

        func stop() {
            view = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }

        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

@MainActor
final class ExtendedNativePDFView: PDFView, DaBinDocumentGestureOwner {
    weak var zoom: CaptureZoomState? {
        didSet {
            guard oldValue !== zoom else { return }
            zoomAvailabilitySubscription = zoom?.$isEnabled.dropFirst().sink { [weak self] enabled in
                guard !enabled, let self else { return }
                self.nativePinchHasMovement = false
                self.clearZoomAnchor()
            }
        }
    }
    private var zoomAvailabilitySubscription: AnyCancellable?
    private var lastReportedFit: CGFloat = 0
    private struct ZoomAnchor {
        weak var page: PDFPage?
        let pagePoint: CGPoint
        let screenPoint: CGPoint
    }
    private var pendingAnchor: ZoomAnchor?
    private var anchorGeneration = 0
    private var wheelMonitor: Any?
    private var stopped = false
    private var nativePinchHasMovement = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWheelMonitor()
        clearZoomAnchor()
        guard window != nil, !stopped else { return }
        // PDFKit's internal scroll view can consume wheel events before they
        // reach PDFView. This monitor owns only zoom wheels over this PDF.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleZoomWheel(event) == true ? nil : event
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        nativePinchHasMovement = false
        removeWheelMonitor()
        clearZoomAnchor()
        zoom = nil
    }

    private func removeWheelMonitor() {
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
    }

    func clearZoomAnchor() {
        anchorGeneration &+= 1
        pendingAnchor = nil
    }

    override var canZoomIn: Bool { zoom?.isEnabled != false && super.canZoomIn }
    override var canZoomOut: Bool { zoom?.isEnabled != false && super.canZoomOut }

    override func zoomIn(_ sender: Any?) {
        guard zoom?.isEnabled != false else { return }
        super.zoomIn(sender)
    }

    override func zoomOut(_ sender: Any?) {
        guard zoom?.isEnabled != false else { return }
        super.zoomOut(sender)
    }

    private func rememberZoomAnchor(_ event: NSEvent) {
        clearZoomAnchor()
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: true) else { return }
        pendingAnchor = ZoomAnchor(page: page, pagePoint: convert(point, to: page),
            screenPoint: window.convertPoint(toScreen: event.locationInWindow))
    }

    /// Native PDFKit commands and its internal scroll view can change scale
    /// without passing through PDFView.magnify(with:). Preserve PDFKit's current
    /// center before the owner synchronously changes the surrounding window.
    func nativeScaleDidChange() {
        guard !stopped, let zoom, scaleFactor.isFinite, scaleFactor > 0 else { return }
        // Fit notifications can occur inside PDFKit's layout. The existing
        // guarded layout callback publishes its fitted scale on the next turn.
        // PDFKit's internal responder can magnify without entering our public
        // handlers. Restore the locked scale before publishing or resizing.
        if !zoom.isEnabled {
            clearZoomAnchor()
            if zoom.mode == .fit {
                if !autoScales { autoScales = true }
            } else if abs(scaleFactor - zoom.scale) > 0.0001 { scaleFactor = zoom.scale }
            return
        }
        guard !autoScales else { return }
        guard abs(scaleFactor - zoom.scale) > 0.0001 || zoom.mode != .custom else { return }
        if pendingAnchor == nil, let window {
            let point = CGPoint(x: bounds.midX, y: bounds.midY)
            if let page = page(for: point, nearest: true) {
                pendingAnchor = ZoomAnchor(page: page, pagePoint: convert(point, to: page),
                    screenPoint: window.convertPoint(toScreen: convert(point, to: nil)))
            }
        }
        zoom.adoptNativeScale(scaleFactor)
        finishAnchoredZoom()
    }

    private func restoreZoomAnchor() {
        guard !stopped, let anchor = pendingAnchor, let page = anchor.page,
              page.document === document, let window,
              let scroll = documentView?.enclosingScrollView else { return }
        let clip = scroll.contentView
        let current = clip.convert(convert(anchor.pagePoint, from: page), from: self)
        let desired = clip.convert(window.convertPoint(fromScreen: anchor.screenPoint), from: nil)
        let proposed = clip.bounds.offsetBy(dx: current.x - desired.x, dy: current.y - desired.y)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func finishAnchoredZoom() {
        let generation = anchorGeneration
        // The preview callback can resize the host synchronously while SwiftUI
        // lays out its new viewport on the next turn. Both native layout passes
        // restore the same page point, then release the short-lived anchor.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, self.anchorGeneration == generation else { return }
            self.layoutSubtreeIfNeeded()
            self.layoutDocumentView()
            self.restoreZoomAnchor()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped, self.anchorGeneration == generation else { return }
                self.layoutSubtreeIfNeeded()
                self.restoreZoomAnchor()
                self.clearZoomAnchor()
            }
        }
    }

    func handleZoomWheel(_ event: NSEvent) -> Bool {
        guard !stopped, event.type == .scrollWheel, event.window === window,
              window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
              !event.modifierFlags.contains(.control),
              let zoom else { return false }
        let forceZoom = !event.modifierFlags.intersection([.command, .option]).isEmpty
        guard case .zoom(let factor) = CaptureZoomNativeInput.wheelIntent(deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas, forceZoom: forceZoom) else {
            clearZoomAnchor()
            return false
        }
        guard bounds.contains(convert(event.locationInWindow, from: nil))
            || CapturePreviewGestureAdmission.ownsGesture(event, in: self) else { return false }
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native: return false
        case .consumed: return true
        case .preview: break
        }
        guard zoom.isEnabled else {
            clearZoomAnchor()
            return forceZoom
        }
        guard factor.isFinite, factor > 0, factor != 1 else { return true }
        rememberZoomAnchor(event)
        let previousScale = zoom.scale
        zoom.zoom(by: factor, isContinuous: true)
        guard zoom.scale != previousScale else { clearZoomAnchor(); return true }
        autoScales = false
        scaleFactor = zoom.scale
        finishAnchoredZoom()
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        if !handleZoomWheel(event) { super.scrollWheel(with: event) }
    }

    override func layout() {
        super.layout()
        guard let zoom, zoom.mode == .fit, scaleFactor.isFinite, scaleFactor > 0,
              abs(scaleFactor - lastReportedFit) > 0.0001 else { return }
        lastReportedFit = scaleFactor
        DispatchQueue.main.async { [weak self, weak zoom] in
            guard let self, let zoom, !self.stopped, self.zoom === zoom,
                  self.window != nil, self.document != nil else { return }
            zoom.adoptFittedScale(self.scaleFactor)
        }
    }

    override func magnify(with event: NSEvent) {
        guard !stopped else { return }
        guard zoom?.isEnabled != false else {
            nativePinchHasMovement = false
            clearZoomAnchor()
            return
        }
        if event.phase.contains(.began) { nativePinchHasMovement = false }
        defer {
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) || event.phase.isEmpty {
                nativePinchHasMovement = false
            }
        }
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native, .consumed: return
        case .preview: break
        }
        // PDFKit must keep fitting on a zero-only pinch. The native handler
        // still owns nonzero magnification and its page-point anchoring.
        guard event.magnification.isFinite else { return }
        guard event.magnification != 0 else {
            if nativePinchHasMovement { super.magnify(with: event) }
            return
        }
        nativePinchHasMovement = true
        rememberZoomAnchor(event)
        autoScales = false
        super.magnify(with: event)
        zoom?.adoptNativeScale(scaleFactor)
        finishAnchoredZoom()
    }

    override func smartMagnify(with event: NSEvent) {
        guard zoom?.isEnabled != false else { return }
        super.smartMagnify(with: event)
    }
}

@MainActor
private struct ExtendedCaptureText: View {
    let text: CaptureTextSource
    @ObservedObject var zoom: CaptureZoomState
    var link: URL? = nil

    var body: some View {
        GeometryReader { geometry in
            CaptureSelectableTextReader(text: text, link: link, zoom: zoom, viewport: geometry.size)
            .background(CaptureZoomPassiveInputSurface(zoom: zoom,
                handlesMagnification: true, preciseScrollPansState: false))
            .onAppear { updateGeometry(geometry.size) }
            .onChange(of: geometry.size) { _, size in updateGeometry(size) }
        }
        .accessibilityLabel("Capture text")
        .accessibilityIdentifier("capture-extended-text")
    }

    private func updateGeometry(_ viewport: CGSize) {
        // Text remains vector and reflows to the current viewport. Zoom changes
        // its native font metrics rather than scaling a bitmap snapshot.
        zoom.updateGeometry(viewport: viewport, content: viewport)
    }
}

/// One selected video's player and public readiness signal. Observation is
/// local to this detail view and is invalidated before replacement or close.
@MainActor private final class CaptureVideoPreviewModel: ObservableObject {
    enum Phase { case loading, ready, failed }
    @Published private(set) var player: AVPlayer?
    @Published private(set) var phase = Phase.loading
    private var statusObservation: NSKeyValueObservation?
    private var generation = 0

    func load(_ url: URL) {
        stop()
        phase = .loading
        let request = generation
        let item = AVPlayerItem(url: url), identity = ObjectIdentifier(item)
        player = AVPlayer(playerItem: item)
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            let status = observed.status.rawValue
            Task { @MainActor [weak self] in
                guard let self, self.generation == request,
                      self.player?.currentItem.map(ObjectIdentifier.init) == identity else { return }
                switch AVPlayerItem.Status(rawValue: status) {
                case .readyToPlay: self.phase = .ready
                case .failed:
                    self.player?.pause()
                    self.phase = .failed
                default: self.phase = .loading
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        player = nil
    }
}

@MainActor private struct ExtendedCaptureVideo: View {
    let url: URL
    @ObservedObject var zoom: CaptureZoomState
    var onOpenOriginal: (() -> Void)? = nil
    @StateObject private var model = CaptureVideoPreviewModel()

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if model.phase == .failed {
                    CapturePreviewFailure(message: "This video could not be played.",
                        retry: { model.load(url) }, openOriginal: onOpenOriginal)
                } else {
                    VideoPlayer(player: model.player)
                        .scaleEffect(zoom.scale).offset(zoom.pan).clipped()
                    if model.phase == .loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading video")
                    }
                }
            }
                .background(CaptureZoomPassiveInputSurface(zoom: zoom,
                    handlesMagnification: true, preciseScrollPansState: true))
                .onAppear {
                    model.load(url)
                    zoom.updateGeometry(viewport: geometry.size, content: geometry.size)
                }
                .onChange(of: url) { _, current in model.load(current) }
                .onChange(of: geometry.size) { _, size in
                    zoom.updateGeometry(viewport: size, content: size)
                }
                .onDisappear { model.stop() }
        }
        .accessibilityLabel("Video capture")
        .accessibilityIdentifier("capture-extended-video")
    }

}

@MainActor
private struct ExtendedCaptureQuickLook: View {
    let url: URL
    @ObservedObject var zoom: CaptureZoomState
    var onOpenOriginal: (() -> Void)? = nil
    @State private var loadFailed = false
    @State private var retryRevision = 0

    var body: some View {
        GeometryReader { geometry in
            Group {
                if loadFailed {
                    CapturePreviewFailure(message: "A document preview is unavailable.", retry: {
                        loadFailed = false; retryRevision += 1
                    }, openOriginal: onOpenOriginal)
                } else {
                    QuickLookCaptureView(url: url, viewport: geometry.size, zoom: zoom,
                                         onUnavailable: { loadFailed = true })
                        .id(retryRevision)
                }
            }
                // The local monitor only consumes zoom gestures. Precise
                // scrolling still reaches the native scroll view and text
                // selection remains owned by Quick Look.
                .background(CaptureZoomPassiveInputSurface(zoom: zoom,
                    handlesMagnification: true, preciseScrollPansState: false))
        }
        .accessibilityLabel("Document preview")
        .accessibilityIdentifier("capture-extended-document")
    }

}

@MainActor
private struct QuickLookCaptureView: NSViewRepresentable {
    let url: URL
    let viewport: CGSize
    @ObservedObject var zoom: CaptureZoomState
    let onUnavailable: () -> Void

    func makeNSView(context: Context) -> ExtendedQuickLookScrollView {
        let view = ExtendedQuickLookScrollView(frame: CGRect(origin: .zero, size: viewport))
        if !view.hasPreview { DispatchQueue.main.async { onUnavailable() } }
        view.configure(url: url, viewport: viewport, zoom: zoom)
        return view
    }

    func updateNSView(_ view: ExtendedQuickLookScrollView, context: Context) {
        view.configure(url: url, viewport: viewport, zoom: zoom)
    }

    static func dismantleNSView(_ view: ExtendedQuickLookScrollView, coordinator: ()) {
        view.stop()
    }
}

/// Quick Look owns document selection and its internal reading position. Keep
/// its logical viewport stable while NSScrollView magnifies the native content;
/// changing QLPreviewView.frame alone merely reflows many document generators.
/// Reset restores this surface, not an unknown document's internal page extent.
@MainActor
final class ExtendedQuickLookScrollView: NSScrollView, DaBinDocumentGestureOwner {
    private let documentHost = NSView()
    private let preview: QLPreviewView?
    var hasPreview: Bool { preview != nil }
    private weak var zoom: CaptureZoomState?
    private var loadedURL: URL?
    private var viewport = CGSize.zero
    private var applyingBounds = false
    private var stopped = false
    private var geometryRevision: UInt64 = 0
    private var scheduledGeometryRevision: UInt64?

    override init(frame frameRect: NSRect) {
        preview = QLPreviewView(frame: .zero, style: .normal)
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        // DaBin's existing local input policy owns pinch/wheel gestures. Native
        // magnification is driven programmatically so one gesture applies once.
        allowsMagnification = false
        minMagnification = CaptureZoomState.minimumScale
        maxMagnification = CaptureZoomState.maximumScale
        contentView.postsBoundsChangedNotifications = true
        documentView = documentHost
        if let preview {
            documentHost.addSubview(preview)
            preview.autostarts = false
            preview.shouldCloseWithWindow = false
        }
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
            name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    func configure(url: URL, viewport: CGSize, zoom: CaptureZoomState) {
        guard !stopped, let preview else { return }
        let ownerChanged = self.zoom !== zoom
        let itemChanged = loadedURL != url
        if ownerChanged || itemChanged {
            if ownerChanged { self.zoom?.quickLookDisplayState = preview.displayState }
            geometryRevision &+= 1
            scheduledGeometryRevision = nil
        }
        self.zoom = zoom
        self.viewport = CGSize(width: max(0, viewport.width), height: max(0, viewport.height))
        // Loading is asynchronous, but the generator can inspect its initial
        // frame immediately. Size its surface before assigning a new item.
        layoutDocument()
        if itemChanged {
            loadedURL = url
            preview.previewItem = url as NSURL
        }
        // Two captures can refer to the same file while owning independent
        // saved reading positions. Restoring must follow the owner too.
        if ownerChanged || itemChanged {
            if let displayState = zoom.quickLookDisplayState { preview.displayState = displayState }
        }
    }

    override func layout() {
        super.layout()
        layoutDocument()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        geometryRevision &+= 1
        scheduledGeometryRevision = nil
        zoom?.quickLookDisplayState = preview?.displayState
        NotificationCenter.default.removeObserver(self)
        preview?.close()
        zoom = nil
    }

    private func layoutDocument() {
        guard !stopped, !applyingBounds, let preview, let zoom,
              viewport.width > 0, viewport.height > 0 else { return }
        let requestedPan = zoom.pan
        // Resizing the document can itself move NSClipView's bounds. Suppress
        // that intermediate notification until both size and pan are installed,
        // or it feeds a spurious pan back into the model during zoom/reflow.
        applyingBounds = true
        defer { applyingBounds = false }
        let scale = zoom.mode == .fit ? 1 : zoom.scale
        let minimum = min(CaptureZoomState.minimumScale, scale)
        if minMagnification != minimum { minMagnification = minimum }
        // Scroller visibility can change the actual clip viewport during a
        // scale/reset. Resolve that native geometry without growing QL's source
        // extent with each scale update. The second pass settles scroller space.
        for _ in 0..<2 {
            var geometryChanged = false
            let visible = actualViewport
            let hasReference = zoom.contentSize.width > 0 && zoom.contentSize.height > 0
            let extent = zoom.mode == .fit || !hasReference ? visible : zoom.contentSize
            let hostSize = CGSize(width: max(extent.width, visible.width / scale),
                                  height: max(extent.height, visible.height / scale))
            if documentHost.frame.size != hostSize {
                documentHost.frame = CGRect(origin: .zero, size: hostSize)
                geometryChanged = true
            }
            let previewFrame = CGRect(x: (hostSize.width - extent.width) / 2,
                                      y: (hostSize.height - extent.height) / 2,
                                      width: extent.width, height: extent.height)
            if preview.frame != previewFrame { preview.frame = previewFrame; geometryChanged = true }
            if abs(magnification - scale) > 0.000001 { magnification = scale; geometryChanged = true }
            guard geometryChanged else { break }
            tile()
        }
        let center = centeredClipOrigin
        let proposed = CGRect(origin: CGPoint(x: center.x - requestedPan.width / scale,
                                              y: center.y + requestedPan.height / scale),
                              size: contentView.bounds.size)
        let origin = contentView.constrainBoundsRect(proposed).origin
        if abs(contentView.bounds.origin.x - origin.x) * scale > 0.5 ||
            abs(contentView.bounds.origin.y - origin.y) * scale > 0.5 {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        }
        scheduleViewportPublication()
    }

    private var actualViewport: CGSize {
        let size = contentView.frame.size
        return size.width > 0 && size.height > 0 ? size : viewport
    }

    private var centeredClipOrigin: CGPoint {
        CGPoint(x: max(0, (documentHost.frame.width - contentView.bounds.width) / 2),
                y: max(0, (documentHost.frame.height - contentView.bounds.height) / 2))
    }

    private func scheduleViewportPublication() {
        guard let zoom, scheduledGeometryRevision != geometryRevision else { return }
        let visible = actualViewport
        let hasReference = zoom.contentSize.width > 0 && zoom.contentSize.height > 0
        let extent = zoom.mode == .fit || !hasReference ? visible : zoom.contentSize
        guard zoom.viewportSize != visible || zoom.contentSize != extent else { return }
        let revision = geometryRevision
        scheduledGeometryRevision = revision
        DispatchQueue.main.async { [weak self, weak zoom] in
            guard let self, let zoom, !self.stopped, self.geometryRevision == revision,
                  self.zoom === zoom else { return }
            self.scheduledGeometryRevision = nil
            // Read fresh geometry after native tiling. Publishing from layout
            // itself would update SwiftUI while it is laying out this view.
            let visible = self.actualViewport
            let hasReference = zoom.contentSize.width > 0 && zoom.contentSize.height > 0
            let extent = zoom.mode == .fit || !hasReference ? visible : zoom.contentSize
            zoom.updateGeometry(viewport: visible, content: extent)
        }
    }

    @objc private func boundsChanged(_ notification: Notification) {
        guard !stopped, !applyingBounds, let zoom else { return }
        let center = centeredClipOrigin
        let next = CGSize(width: (center.x - contentView.bounds.origin.x) * magnification,
                          height: (contentView.bounds.origin.y - center.y) * magnification)
        if abs(next.width - zoom.pan.width) > 0.01 || abs(next.height - zoom.pan.height) > 0.01 {
            zoom.setPan(next)
        }
    }
}

/// Observes only events that occur over its own visible canvas while returning
/// native text/PDF/Quick Look scrolling and selection events unchanged. The
/// monitor is removed as soon as SwiftUI detaches this surface from a window.
@MainActor
private struct CaptureZoomPassiveInputSurface: NSViewRepresentable {
    @ObservedObject var zoom: CaptureZoomState
    let handlesMagnification: Bool
    let preciseScrollPansState: Bool
    var handlesWheelZoom = true

    func makeNSView(context: Context) -> CaptureZoomPassiveInputView {
        let view = CaptureZoomPassiveInputView()
        view.configure(zoom: zoom, handlesMagnification: handlesMagnification,
                       preciseScrollPansState: preciseScrollPansState, handlesWheelZoom: handlesWheelZoom)
        return view
    }

    func updateNSView(_ view: CaptureZoomPassiveInputView, context: Context) {
        view.configure(zoom: zoom, handlesMagnification: handlesMagnification,
                       preciseScrollPansState: preciseScrollPansState, handlesWheelZoom: handlesWheelZoom)
    }

    static func dismantleNSView(_ view: CaptureZoomPassiveInputView, coordinator: ()) { view.stop() }
}

@MainActor
final class CaptureZoomPassiveInputView: NSView, DaBinDocumentGestureOwner {
    private weak var zoom: CaptureZoomState?
    private var handlesMagnification = true
    private var preciseScrollPansState = false
    private var handlesWheelZoom = true
    private var monitor: Any?
    private var stopped = false
    private var pinch = CapturePinchInput()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    func configure(zoom: CaptureZoomState, handlesMagnification: Bool,
                   preciseScrollPansState: Bool, handlesWheelZoom: Bool) {
        if self.zoom !== zoom { pinch.reset() }
        self.zoom = zoom
        self.handlesMagnification = handlesMagnification
        self.preciseScrollPansState = preciseScrollPansState
        self.handlesWheelZoom = handlesWheelZoom
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pinch.reset()
        removeMonitor()
        guard window != nil, !stopped else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) {
            [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        stopped = true
        pinch.reset()
        removeMonitor()
        zoom = nil
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        defer {
            if event.type == .magnify && (event.phase.contains(.ended) || event.phase.contains(.cancelled)) {
                pinch.reset()
            }
        }
        guard !stopped, event.window === window, window?.isVisible == true,
              bounds.width > 0, bounds.height > 0, !hasHiddenAncestor,
              let zoom else { return event }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        switch event.type {
        case .smartMagnify where !zoom.isEnabled:
            // Quick Look may implement its own double-tap smart zoom beneath
            // this passive surface. Lock it without intercepting other input.
            return inside && !event.modifierFlags.contains(.control) ? nil : event
        case .scrollWheel where handlesWheelZoom:
            let forceZoom = !event.modifierFlags.intersection([.command, .option]).isEmpty
            switch CaptureZoomNativeInput.wheelIntent(deltaX: event.scrollingDeltaX,
                                                      deltaY: event.scrollingDeltaY,
                                                      isPrecise: event.hasPreciseScrollingDeltas,
                                                      forceZoom: forceZoom) {
            case .zoom(let factor):
                guard inside || CapturePreviewGestureAdmission.ownsGesture(event, in: self) else { return event }
                switch CapturePreviewGestureAdmission.resolve(event, in: self) {
                case .native: return event
                case .consumed: return nil
                case .preview: break
                }
                guard zoom.isEnabled else {
                    if forceZoom { return nil }
                    guard preciseScrollPansState else { return event }
                    zoom.pan(by: CGSize(width: -event.scrollingDeltaX, height: event.scrollingDeltaY))
                    return nil
                }
                zoom.zoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
                return nil
            case .pan(let translation):
                guard inside, preciseScrollPansState else { return event }
                switch CapturePreviewGestureAdmission.resolve(event, in: self) {
                case .native: return event
                case .consumed: return nil
                case .preview: break
                }
                zoom.pan(by: translation)
                return nil
            }
        case .magnify where handlesMagnification:
            guard inside || CapturePreviewGestureAdmission.ownsGesture(event, in: self) else { return event }
            switch CapturePreviewGestureAdmission.resolve(event, in: self) {
            case .native: return event
            case .consumed: return nil
            case .preview: break
            }
            guard zoom.isEnabled else { pinch.reset(); return nil }
            if let factor = pinch.factor(magnification: event.magnification, phase: event.phase, scale: zoom.scale) {
                zoom.zoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
            }
            return nil
        default:
            return event
        }
    }

    private var hasHiddenAncestor: Bool {
        var candidate: NSView? = self
        while let view = candidate {
            if view.isHidden { return true }
            candidate = view.superview
        }
        return false
    }
}

@MainActor
private struct CaptureZoomInteractionSurface: NSViewRepresentable {
    @ObservedObject var zoom: CaptureZoomState

    func makeNSView(context: Context) -> CaptureZoomInteractionView {
        let view = CaptureZoomInteractionView()
        view.zoom = zoom
        return view
    }

    func updateNSView(_ view: CaptureZoomInteractionView, context: Context) { view.zoom = zoom }

    static func dismantleNSView(_ view: CaptureZoomInteractionView, coordinator: ()) { view.stop() }
}

@MainActor
final class CaptureZoomInteractionView: NSView, DaBinDocumentGestureOwner {
    weak var zoom: CaptureZoomState? {
        didSet { if oldValue !== zoom { pinch.reset() } }
    }
    private var dragStart: CGSize?
    private var pinch = CapturePinchInput()
    private var windowObservers: [NSObjectProtocol] = []
    private var originUpdateQueued = false
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pinch.reset()
        removeWindowObservers()
        zoom?.updateViewportScreenOrigin(nil)
        guard let window else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.queueOriginUpdate() }
            })
        }
        queueOriginUpdate()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        queueOriginUpdate()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        queueOriginUpdate()
    }

    func stop() {
        pinch.reset()
        removeWindowObservers()
        zoom?.updateViewportScreenOrigin(nil)
        zoom = nil
    }

    deinit { for observer in windowObservers { NotificationCenter.default.removeObserver(observer) } }

    private func removeWindowObservers() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers.removeAll()
    }

    private func queueOriginUpdate() {
        guard !originUpdateQueued else { return }
        originUpdateQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.originUpdateQueued = false
            self.updateScreenOrigin()
        }
    }

    private func updateScreenOrigin() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        let point = window.convertPoint(toScreen: convert(.zero, to: nil))
        zoom?.updateViewportScreenOrigin(CGPoint(x: point.x, y: -point.y))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let zoom else { return }
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native: super.scrollWheel(with: event); return
        case .consumed: return
        case .preview: break
        }
        updateScreenOrigin()
        let forceZoom = !event.modifierFlags.intersection([.command, .option]).isEmpty
        switch CaptureZoomNativeInput.wheelIntent(deltaX: event.scrollingDeltaX,
                                                  deltaY: event.scrollingDeltaY,
                                                  isPrecise: event.hasPreciseScrollingDeltas,
                                                  forceZoom: forceZoom) {
        case .zoom(let factor):
            guard zoom.isEnabled else {
                if !forceZoom { zoom.pan(by: CGSize(width: -event.scrollingDeltaX, height: event.scrollingDeltaY)) }
                return
            }
            zoom.zoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
        case .pan(let translation):
            zoom.pan(by: translation)
        }
    }

    override func magnify(with event: NSEvent) {
        defer {
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { pinch.reset() }
        }
        guard let zoom else { return }
        guard zoom.isEnabled else { pinch.reset(); return }
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native: super.magnify(with: event); return
        case .consumed: return
        case .preview: break
        }
        updateScreenOrigin()
        if let factor = pinch.factor(magnification: event.magnification, phase: event.phase, scale: zoom.scale) {
            zoom.zoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
        }
    }

    override func smartMagnify(with event: NSEvent) {
        guard zoom?.isEnabled != false else { return }
        super.smartMagnify(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let zoom else { return }
        if event.clickCount == 2 {
            zoom.toggleFitAnd100()
            dragStart = nil
        } else {
            dragStart = zoom.pan
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let zoom, let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        let initial = convert(event.locationInWindow.applying(
            CGAffineTransform(translationX: -event.deltaX, y: -event.deltaY)), from: nil)
        zoom.setPan(CGSize(width: start.width + current.x - initial.x,
                           height: start.height + current.y - initial.y))
        dragStart = zoom.pan
    }

    override func mouseUp(with event: NSEvent) { dragStart = nil }
}

@MainActor
private struct CapturePreviewFailure: View {
    let message: String
    let retry: (() -> Void)?
    let openOriginal: (() -> Void)?
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.questionmark").font(.system(size: 24)).foregroundStyle(Palette.muted)
            Text(message).font(.system(size: 13)).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                if let retry { Button("Retry", action: retry).accessibilityIdentifier("capture-preview-retry") }
                if let openOriginal {
                    Button("Open in default app", action: openOriginal)
                        .accessibilityIdentifier("capture-preview-open-original")
                }
            }.buttonStyle(.bordered).controlSize(.small)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain).accessibilityIdentifier("capture-preview-failure")
    }
}
