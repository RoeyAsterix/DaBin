import AppKit
import AVKit
import PDFKit
import QuickLookUI
import SwiftUI

@MainActor
struct ExtendedCaptureCanvas: View {
    let store: CaptureStore
    @ObservedObject var capture: Capture
    @ObservedObject var zoom: CaptureZoomState
    var textContentOverride: String? = nil
    var onOpenOriginal: (() -> Void)? = nil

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
                ExtendedCaptureText(text: displayedText, zoom: zoom, link: capture.kind == .link ? contentLink : nil)
            }
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        if let textContentOverride { return textContentOverride }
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
                    ExtendedPDFView(document: document, zoom: zoom)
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
    @ObservedObject var zoom: CaptureZoomState

    func makeCoordinator() -> Coordinator { Coordinator(zoom: zoom) }

    func makeNSView(context: Context) -> ExtendedNativePDFView {
        let view = ExtendedNativePDFView()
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
    weak var zoom: CaptureZoomState?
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
              bounds.contains(convert(event.locationInWindow, from: nil)), let zoom else { return false }
        let forceZoom = !event.modifierFlags.intersection([.command, .option]).isEmpty
        guard case .zoom(let factor) = CaptureZoomNativeInput.wheelIntent(deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas, forceZoom: forceZoom) else {
            clearZoomAnchor()
            return false
        }
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native: return false
        case .consumed: return true
        case .preview: break
        }
        rememberZoomAnchor(event)
        zoom.zoom(by: factor, isContinuous: true)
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
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native, .consumed: return
        case .preview: break
        }
        rememberZoomAnchor(event)
        autoScales = false
        super.magnify(with: event)
        zoom?.adoptNativeScale(scaleFactor)
        finishAnchoredZoom()
    }
}

@MainActor
private struct ExtendedCaptureText: View {
    let text: String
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
                .onAppear { zoom.updateGeometry(viewport: geometry.size, content: geometry.size) }
                .onChange(of: geometry.size) { _, size in
                    zoom.updateGeometry(viewport: size, content: size)
                }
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
        let view = ExtendedQuickLookScrollView()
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

/// Quick Look has no public scale setter. Resizing its native preview surface
/// asks the generator to redraw at the requested size, avoiding a bitmap
/// `scaleEffect`; the enclosing native scroll view owns panning and scrollers.
@MainActor
private final class ExtendedQuickLookScrollView: NSScrollView, DaBinDocumentGestureOwner {
    private let documentHost = NSView()
    private let preview: QLPreviewView?
    var hasPreview: Bool { preview != nil }
    private weak var zoom: CaptureZoomState?
    private var loadedURL: URL?
    private var viewport = CGSize.zero
    private var applyingBounds = false
    private var stopped = false

    override init(frame frameRect: NSRect) {
        preview = QLPreviewView(frame: .zero, style: .normal)
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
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
        self.zoom = zoom
        self.viewport = CGSize(width: max(0, viewport.width), height: max(0, viewport.height))
        if loadedURL != url {
            loadedURL = url
            preview.previewItem = url as NSURL
            if let displayState = zoom.quickLookDisplayState { preview.displayState = displayState }
        }
        layoutDocument()
    }

    override func layout() {
        super.layout()
        layoutDocument()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        zoom?.quickLookDisplayState = preview?.displayState
        NotificationCenter.default.removeObserver(self)
        preview?.close()
        zoom = nil
    }

    private func layoutDocument() {
        guard !stopped, let preview, let zoom, viewport.width > 0, viewport.height > 0 else { return }
        let scaled = CGSize(width: max(1, viewport.width * zoom.scale),
                            height: max(1, viewport.height * zoom.scale))
        let hostSize = CGSize(width: max(viewport.width, scaled.width),
                              height: max(viewport.height, scaled.height))
        if documentHost.frame.size != hostSize { documentHost.frame = CGRect(origin: .zero, size: hostSize) }
        let previewFrame = CGRect(x: (hostSize.width - scaled.width) / 2,
                                  y: (hostSize.height - scaled.height) / 2,
                                  width: scaled.width, height: scaled.height)
        if preview.frame != previewFrame { preview.frame = previewFrame }
        let center = CGPoint(x: max(0, (hostSize.width - viewport.width) / 2),
                             y: max(0, (hostSize.height - viewport.height) / 2))
        let origin = CGPoint(x: center.x - zoom.pan.width, y: center.y + zoom.pan.height)
        if abs(contentView.bounds.origin.x - origin.x) > 0.5 ||
            abs(contentView.bounds.origin.y - origin.y) > 0.5 {
            applyingBounds = true
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
            applyingBounds = false
        }
    }

    @objc private func boundsChanged(_ notification: Notification) {
        guard !stopped, !applyingBounds, let zoom else { return }
        let hostSize = documentHost.frame.size
        let center = CGPoint(x: max(0, (hostSize.width - viewport.width) / 2),
                             y: max(0, (hostSize.height - viewport.height) / 2))
        zoom.setPan(CGSize(width: center.x - contentView.bounds.origin.x,
                           height: contentView.bounds.origin.y - center.y))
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
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    func configure(zoom: CaptureZoomState, handlesMagnification: Bool,
                   preciseScrollPansState: Bool, handlesWheelZoom: Bool) {
        self.zoom = zoom
        self.handlesMagnification = handlesMagnification
        self.preciseScrollPansState = preciseScrollPansState
        self.handlesWheelZoom = handlesWheelZoom
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil, !stopped else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) {
            [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        stopped = true
        removeMonitor()
        zoom = nil
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard !stopped, event.window === window, window?.isVisible == true,
              bounds.width > 0, bounds.height > 0, !hasHiddenAncestor,
              bounds.contains(convert(event.locationInWindow, from: nil)), let zoom else { return event }
        switch event.type {
        case .scrollWheel where handlesWheelZoom:
            let forceZoom = !event.modifierFlags.intersection([.command, .option]).isEmpty
            switch CaptureZoomNativeInput.wheelIntent(deltaX: event.scrollingDeltaX,
                                                      deltaY: event.scrollingDeltaY,
                                                      isPrecise: event.hasPreciseScrollingDeltas,
                                                      forceZoom: forceZoom) {
            case .zoom(let factor):
                switch CapturePreviewGestureAdmission.resolve(event, in: self) {
                case .native: return event
                case .consumed: return nil
                case .preview: break
                }
                zoom.zoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
                return nil
            case .pan(let translation):
                guard preciseScrollPansState else { return event }
                switch CapturePreviewGestureAdmission.resolve(event, in: self) {
                case .native: return event
                case .consumed: return nil
                case .preview: break
                }
                zoom.pan(by: translation)
                return nil
            }
        case .magnify where handlesMagnification:
            switch CapturePreviewGestureAdmission.resolve(event, in: self) {
            case .native: return event
            case .consumed: return nil
            case .preview: break
            }
            zoom.zoom(by: max(0.05, 1 + event.magnification),
                      anchor: convert(event.locationInWindow, from: nil))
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
    weak var zoom: CaptureZoomState?
    private var dragStart: CGSize?
    private var windowObservers: [NSObjectProtocol] = []
    private var originUpdateQueued = false
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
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
            zoom.zoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
        case .pan(let translation):
            zoom.pan(by: translation)
        }
    }

    override func magnify(with event: NSEvent) {
        guard let zoom else { return }
        switch CapturePreviewGestureAdmission.resolve(event, in: self) {
        case .native: super.magnify(with: event); return
        case .consumed: return
        case .preview: break
        }
        updateScreenOrigin()
        zoom.zoom(by: max(0.05, 1 + event.magnification),
                  anchor: convert(event.locationInWindow, from: nil))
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

/// Native selectable text reflows at a real font size. Its visible character,
/// selection and scroll state survive zoom and layout changes independently of
/// the inspector's editors, with no truncated "extended" reading gate.
@MainActor
private struct CaptureSelectableTextReader: NSViewRepresentable {
    let text: String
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
        let reader = NSTextView(frame: CGRect(origin: .zero, size: readerSize))
        reader.isEditable = false; reader.isSelectable = true; reader.isRichText = false
        reader.drawsBackground = false
        reader.isVerticallyResizable = true; reader.isHorizontallyResizable = false
        // The coordinator owns document geometry. Native clip autoresizing
        // would otherwise resize NSTextView outside the reading-state guard.
        reader.autoresizingMask = []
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
        context.coordinator.update(scroll, text: text, link: link, viewport: viewport, zoom: zoom)
    }

    static func dismantleNSView(_ view: CaptureTextScrollView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator {
        var zoom: CaptureZoomState
        var applying = false
        var renderedText: String?
        var renderedFontSize: CGFloat?
        var renderedLink: URL?
        var renderedViewport: CGSize?
        var measuredContainerWidth: CGFloat?
        var measuredTextHeight: CGFloat?
        private struct Request {
            let text: String
            let link: URL?
            let viewport: CGSize
        }
        private struct ReadingAnchor {
            let character: Int
            let lineOffset: CGFloat
        }
        private struct ReadingIntent {
            let anchor: ReadingAnchor
            let fontSize: CGFloat
            let origin: CGPoint
        }
        private var request: Request?
        private var hasPendingRequest = false
        private var nativeReadingAnchor: ReadingIntent?
        private var logicalReadingAnchor: ReadingIntent?
        private weak var scroll: CaptureTextScrollView?
        private var nativeGeometryDepth = 0
        private var applyingBeforeNativeGeometry = false
        private var tokens: [NSObjectProtocol] = []
        init(zoom: CaptureZoomState) { self.zoom = zoom }

        func update(_ scroll: CaptureTextScrollView, text: String, link: URL?, viewport: CGSize, zoom: CaptureZoomState) {
            if self.zoom !== zoom || request?.text != text { clearReadingAnchors() }
            self.zoom = zoom
            request = Request(text: text, link: link, viewport: viewport)
            // SwiftUI can publish the final viewport before AppKit commits the
            // corresponding native frame. Apply font and width together after
            // that native layout, including first mount and font-only changes.
            hasPendingRequest = true
            scroll.needsLayout = true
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

        private func readingAnchorBeforeNativeGeometry() -> ReadingIntent? {
            guard let request, renderedText == request.text,
                  let reader = scroll?.documentView as? NSTextView,
                  zoom.textReadingOrigin.y >= reader.textContainerInset.height,
                  let manager = reader.layoutManager, let container = reader.textContainer,
                  manager.numberOfGlyphs > 0 else { return nil }
            let fontSize = effectiveFontSize
            discardInvalidReadingAnchors(for: fontSize)
            // Font and width may settle in separate synchronous native steps.
            // Keep the same character, even if an intermediate line now starts
            // earlier and would yield a different leftmost glyph.
            if let logicalReadingAnchor { return logicalReadingAnchor }
            let point = CGPoint(x: 0, y: max(0, zoom.textReadingOrigin.y - reader.textContainerInset.height))
            let glyph = manager.glyphIndex(for: point, in: container)
            guard glyph < manager.numberOfGlyphs else { return nil }
            return ReadingIntent(anchor: ReadingAnchor(character: manager.characterIndexForGlyph(at: glyph),
                lineOffset: point.y - manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY),
                fontSize: fontSize, origin: zoom.textReadingOrigin)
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
            // its reading anchor until the final viewport, avoiding two full
            // text reflows for one resize/zoom input.
            if !applying, hasPendingRequest || renderedViewport != scroll.contentSize {
                hasPendingRequest = false
                applyCurrentRequest(to: scroll)
            }
        }

        private func applyCurrentRequest(to scroll: CaptureTextScrollView) {
            guard !applying, let request else { return }
            // A legacy scroller can appear while the document's height is set.
            // Finish that bounded native-width feedback now, rather than on an
            // unrelated state delivery. Nested native layout never re-enters.
            for _ in 0..<3 {
                apply(request, to: scroll)
                guard let reader = scroll.documentView as? NSTextView else { return }
                let content = scroll.contentSize
                let width = max(1, content.width.isFinite && content.width > 0 ? content.width : request.viewport.width)
                let height = max(1, content.height.isFinite && content.height > 0 ? content.height : request.viewport.height)
                if measuredContainerWidth == max(1, width - reader.textContainerInset.width * 2),
                   renderedViewport == CGSize(width: width, height: height) { break }
            }
        }

        private func apply(_ request: Request, to scroll: CaptureTextScrollView) {
            let text = request.text, link = request.link, viewport = request.viewport
            guard let reader = scroll.documentView as? NSTextView else { return }
            let fontSize = effectiveFontSize
            // The reader is noneditable. Retaining its last requested Swift String
            // avoids bridging the complete native text on unrelated state updates.
            let sameText = renderedText == text
            let fontChanged = renderedFontSize != fontSize
            let attributesChanged = !sameText || fontChanged || renderedLink != link
            // AppKit owns the scroller style. A legacy vertical scroller takes
            // width from the clip, so measure the native content width rather than
            // repeatedly imposing the representable's wider outer viewport.
            let contentWidth = scroll.contentSize.width
            let width = max(1, contentWidth.isFinite && contentWidth > 0 ? contentWidth : viewport.width)
            let containerSize = NSSize(width: max(1, width - reader.textContainerInset.width * 2),
                                       height: .greatestFiniteMagnitude)
            let widthChanged = measuredContainerWidth != containerSize.width
            let contentHeight = scroll.contentSize.height
            let height = max(1, contentHeight.isFinite && contentHeight > 0 ? contentHeight : viewport.height)
            let nativeViewport = CGSize(width: width, height: height)
            let viewportChanged = renderedViewport != nativeViewport
            let oldOrigin = zoom.textReadingOrigin
            discardInvalidReadingAnchors(for: fontSize)
            let preservedAnchor = sameText ? (nativeReadingAnchor ?? logicalReadingAnchor)?.anchor : nil
            nativeReadingAnchor = nil
            var anchor = preservedAnchor?.character
            var lineOffset = preservedAnchor?.lineOffset ?? 0
            // A viewport still inside the top inset has no scrolled text anchor.
            // Preserve that inset offset instead of adding it back as a new scroll.
            if anchor == nil, sameText, oldOrigin.y >= reader.textContainerInset.height,
               fontChanged || widthChanged, let manager = reader.layoutManager, let container = reader.textContainer,
               manager.numberOfGlyphs > 0 {
                let point = NSPoint(x: 0, y: max(0, oldOrigin.y - reader.textContainerInset.height))
                let glyph = manager.glyphIndex(for: point, in: container)
                if glyph < manager.numberOfGlyphs {
                    anchor = manager.characterIndexForGlyph(at: glyph)
                    lineOffset = point.y - manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                }
            }
            applying = true
            defer { applying = false }
            let selections = zoom.textSelections
            let foreground = NSColor(Palette.foreground)
            if attributesChanged {
                let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = fontSize * 0.25
                let attributed = NSMutableAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize),
                    .foregroundColor: foreground, .paragraphStyle: paragraph])
                if let link {
                    let range = (text as NSString).range(of: link.absoluteString)
                    if range.location != NSNotFound { attributed.addAttribute(.link, value: link, range: range) }
                }
                reader.textStorage?.setAttributedString(attributed)
                renderedText = text
                renderedFontSize = fontSize
                renderedLink = link
            }
            // Keep the adaptive NSColor itself, so appearance changes still redraw
            // text without rewriting its font or invalidating line layout.
            if reader.textColor?.isEqual(foreground) != true { reader.textColor = foreground }
            let count = reader.textStorage?.length ?? 0
            let desiredSelections = selections.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : selections.map {
                let range = $0.rangeValue, location = min(count, $0.rangeValue.location)
                return NSValue(range: NSRange(location: location, length: min(range.length, count - location)))
            }
            if reader.selectedRanges != desiredSelections { reader.selectedRanges = desiredSelections }
            var geometryChanged = false
            let widthFrame = NSSize(width: width, height: max(1, reader.frame.height))
            if reader.frame.size != widthFrame { reader.setFrameSize(widthFrame); geometryChanged = true }
            if let container = reader.textContainer, let manager = reader.layoutManager {
                let containerChanged = container.containerSize != containerSize
                if containerChanged { container.containerSize = containerSize }
                // Font/text/width changes require real reflow of the complete text.
                // Height-only, selection-only and no-op updates reuse that extent.
                if attributesChanged || widthChanged || containerChanged || measuredTextHeight == nil {
                    manager.ensureLayout(for: container)
                    measuredTextHeight = manager.usedRect(for: container).height + reader.textContainerInset.height * 2
                    measuredContainerWidth = containerSize.width
                }
            }
            let documentHeight = max(1, max(height, measuredTextHeight ?? reader.frame.height))
            let documentSize = NSSize(width: width, height: documentHeight)
            if reader.frame.size != documentSize { reader.setFrameSize(documentSize); geometryChanged = true }
            var y = oldOrigin.y
            if let anchor, let manager = reader.layoutManager, manager.numberOfGlyphs > 0 {
                let glyph = manager.glyphIndexForCharacter(at: min(max(0, count - 1), anchor))
                if glyph < manager.numberOfGlyphs {
                    y = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + reader.textContainerInset.height + lineOffset
                }
            }
            let origin = NSPoint(x: 0, y: max(0, min(y, reader.frame.height - height)))
            let originChanged = scroll.contentView.bounds.origin != origin
            if originChanged { scroll.contentView.scroll(to: origin) }
            if geometryChanged || originChanged || viewportChanged { scroll.reflectScrolledClipView(scroll.contentView) }
            if zoom.textReadingOrigin != origin { zoom.textReadingOrigin = origin }
            if sameText, let anchor, origin.y == y {
                logicalReadingAnchor = ReadingIntent(anchor: ReadingAnchor(character: anchor, lineOffset: lineOffset),
                    fontSize: fontSize, origin: origin)
            } else { logicalReadingAnchor = nil }
            renderedViewport = nativeViewport
        }

        func connect(_ scroll: CaptureTextScrollView, reader: NSTextView) {
            self.scroll = scroll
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
            scroll?.onNativeGeometryWillChange = nil
            scroll?.onNativeGeometryDidChange = nil
            scroll = nil; request = nil; hasPendingRequest = false; clearReadingAnchors()
            nativeGeometryDepth = 0; applyingBeforeNativeGeometry = false; applying = false
            tokens.forEach(NotificationCenter.default.removeObserver); tokens = []
        }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}

@MainActor
private final class CaptureTextScrollView: NSScrollView, DaBinDocumentGestureOwner {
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
