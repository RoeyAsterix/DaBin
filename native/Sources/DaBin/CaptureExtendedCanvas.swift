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
    private struct SavedFileRequest: Equatable {
        let required: Bool
        let file: AIWorkConversationFile?
    }
    private struct SavedFileResult {
        let request: SavedFileRequest
        let snapshot: OutgoingFileSnapshot?
    }
    private enum OriginalSource {
        case managed
        case verified(OutgoingFileSnapshot)
    }
    @State private var savedFile: SavedFileResult?

    init(store: CaptureStore, capture: Capture, zoom: CaptureZoomState,
         textContentOverride: String? = nil, onOpenOriginal: (() -> Void)? = nil) {
        self.store = store
        _capture = ObservedObject(wrappedValue: capture)
        _zoom = ObservedObject(wrappedValue: zoom)
        textSourceOverride = textContentOverride.map(CaptureTextSource.init)
        self.onOpenOriginal = onOpenOriginal
    }

    var body: some View {
        let request = SavedFileRequest(required: AIWorkFileRetention(capture: capture).isFileOutput,
                                      file: capture.aiWork == nil ? nil : AIWorkConversationFile(store: store, item: capture))
        Group {
            if request.required {
                if let result = savedFile, result.request == request {
                    if let snapshot = result.snapshot { originalContent(source: .verified(snapshot)) }
                    else { unavailable }
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking saved file")
                }
            } else {
                originalContent(source: .managed)
            }
        }
        .background {
            if !capture.kind.supportsPreviewZoom {
                CaptureZoomPassiveInputSurface(zoom: zoom, isPDF: false)
            }
        }
        .padding(workspaceStyle.usesRoundedSurfaces ? DaBinBubbleShape.contentInsets(for: .card) : EdgeInsets())
        .background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
            else { Palette.surface }
        }
        .clipShape(workspaceStyle.usesRoundedSurfaces ? AnyShape(DaBinBubbleShape(role: .card))
                   : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extended capture: \(capture.title)")
        .accessibilityIdentifier("capture-extended-canvas")
        .onAppear { configureContentKind() }
        .onChange(of: capture.kind) { _, _ in configureContentKind() }
        .task(id: request) {
            guard request.required else { savedFile = nil; return }
            let snapshot: OutgoingFileSnapshot?
            do { snapshot = try await request.file?.prepareSnapshot() }
            catch { snapshot = nil }
            guard !Task.isCancelled else { return }
            let current = store.currentCapture(id: capture.id) === capture
                && AIWorkConversationFile(store: store, item: capture) == request.file
            savedFile = SavedFileResult(request: request, snapshot: current ? snapshot : nil)
        }
    }

    private func originalURL(_ source: OriginalSource) -> URL? {
        switch source {
        case .managed: store.managedURL(for: capture)
        case .verified(let snapshot): snapshot.url
        }
    }

    private func originalReference(_ source: OriginalSource) -> CapturePreviewFileReference? {
        switch source {
        case .managed: CapturePreviewFileReference.original(store: store, capture: capture)
        case .verified(let snapshot):
            CapturePreviewFileReference(root: snapshot.url.deletingLastPathComponent(),
                                        relativePath: snapshot.url.lastPathComponent)
        }
    }

    @ViewBuilder private func originalContent(source: OriginalSource) -> some View {
        Group {
            if let file = GoogleWorkspaceFile(capture: capture) {
                VStack(alignment: .leading, spacing: 8) {
                    GoogleWorkspacePreview(store: store, capture: capture, file: file)
                        .frame(maxHeight: capture.thumbnailRelativePath == nil ? 78 : 250)
                    if capture.kind == .link {
                        ExtendedCaptureText(text: CaptureTextSource(displayedText), zoom: zoom, link: contentLink)
                    }
                }
            } else if SavedFilePreviewPolicy.isHTML(filename: capture.originalFilename ?? capture.aiWork?.path) {
                HTMLFileDetails(capture: capture, originalAvailable: originalURL(source) != nil,
                                onOpenOriginal: onOpenOriginal)
                    .padding(12)
            } else {
                switch capture.kind {
                case .image:
                    if let file = originalReference(source) {
                        ExtendedCaptureImage(file: file, title: capture.title, zoom: zoom, onOpenOriginal: onOpenOriginal)
                    } else { unavailable }
                case .pdf:
                    if let url = originalURL(source) {
                        ExtendedCapturePDF(url: url, zoom: zoom, onOpenOriginal: onOpenOriginal)
                    } else { unavailable }
                case .video:
                    if let url = originalURL(source) {
                        ExtendedCaptureVideo(url: url, onOpenOriginal: onOpenOriginal)
                    } else { unavailable }
                case .document, .ai, .file:
                    if let url = originalURL(source) {
                        ExtendedCaptureQuickLook(url: url, zoom: zoom, onOpenOriginal: onOpenOriginal)
                    } else { unavailable }
                case .text, .task, .link:
                    ExtendedCaptureText(text: CaptureTextSource(displayedText), zoom: zoom, link: capture.kind == .link ? contentLink : nil)
                }
            }
        }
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
        CapturePreviewFailure(message: AIWorkFileRetention(capture: capture).isFileOutput
                              ? AIWorkFileRetention.unavailable.detail
                              : "The saved file is unavailable. Its capture details are still kept.",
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
            .background(CaptureZoomPassiveInputSurface(zoom: zoom, isPDF: true))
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
            .onAppear { updateGeometry(geometry.size) }
            .onChange(of: geometry.size) { _, size in updateGeometry(size) }
        }
        .accessibilityLabel("Capture text")
        .accessibilityIdentifier("capture-extended-text")
    }

    private func updateGeometry(_ viewport: CGSize) {
        // The native reader wraps text when the window width changes.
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
    var onOpenOriginal: (() -> Void)? = nil
    @StateObject private var model = CaptureVideoPreviewModel()

    var body: some View {
        ZStack {
            if model.phase == .failed {
                CapturePreviewFailure(message: "This video could not be played.",
                    retry: { model.load(url) }, openOriginal: onOpenOriginal)
            } else {
                VideoPlayer(player: model.player)
                if model.phase == .loading {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading video")
                }
            }
        }
        .onAppear { model.load(url) }
        .onChange(of: url) { _, current in model.load(current) }
        .onDisappear { model.stop() }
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

/// Quick Look owns document selection, scrolling and playback. Fit it directly
/// to the available viewport so resizing a window reflows the original file.
@MainActor
final class ExtendedQuickLookScrollView: NSScrollView, DaBinDocumentGestureOwner {
    private let preview = QLPreviewView(frame: .zero, style: .normal)
    var hasPreview: Bool { preview != nil }
    private weak var readingState: CaptureZoomState?
    private var loadedURL: URL?
    private var stopped = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        allowsMagnification = false
        if let preview {
            preview.frame = contentView.bounds
            preview.autostarts = false
            preview.shouldCloseWithWindow = false
            documentView = preview
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(url: URL, viewport: CGSize, zoom: CaptureZoomState) {
        guard !stopped, let preview else { return }
        let ownerChanged = readingState !== zoom
        let itemChanged = loadedURL != url
        if ownerChanged { readingState?.quickLookDisplayState = preview.displayState }
        readingState = zoom
        if preview.frame.isEmpty { preview.frame = CGRect(origin: .zero, size: viewport) }
        if itemChanged {
            loadedURL = url
            preview.previewItem = url as NSURL
        }
        if (ownerChanged || itemChanged), let saved = zoom.quickLookDisplayState {
            preview.displayState = saved
        }
    }

    override func layout() {
        super.layout()
        if let preview, preview.frame != contentView.bounds {
            preview.frame = contentView.bounds
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        readingState?.quickLookDisplayState = preview?.displayState
        readingState = nil
        preview?.close()
    }
}

/// Observes only events that occur over its own visible canvas while returning
/// native text/PDF/Quick Look scrolling and selection events unchanged. The
/// monitor is removed as soon as SwiftUI detaches this surface from a window.
@MainActor
private struct CaptureZoomPassiveInputSurface: NSViewRepresentable {
    @ObservedObject var zoom: CaptureZoomState
    let isPDF: Bool

    func makeNSView(context: Context) -> CaptureZoomPassiveInputView {
        let view = CaptureZoomPassiveInputView()
        view.configure(zoom: zoom, isPDF: isPDF)
        return view
    }

    func updateNSView(_ view: CaptureZoomPassiveInputView, context: Context) {
        view.configure(zoom: zoom, isPDF: isPDF)
    }

    static func dismantleNSView(_ view: CaptureZoomPassiveInputView, coordinator: ()) { view.stop() }
}

@MainActor
final class CaptureZoomPassiveInputView: NSView, DaBinDocumentGestureOwner {
    private weak var zoom: CaptureZoomState?
    private var isPDF = false
    private var monitor: Any?
    private var stopped = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(zoom: CaptureZoomState, isPDF: Bool) {
        self.zoom = zoom
        self.isPDF = isPDF
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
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
        removeMonitor()
        zoom = nil
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard !stopped, let window, event.window === window, window.isVisible,
              !isHiddenOrHasHiddenAncestor, let zoom,
              !event.modifierFlags.contains(.control) else { return event }
        let inside = visibleRect.contains(convert(event.locationInWindow, from: nil))
        // PDFKit handles its own pinch and wheel. Intercept its smart zoom
        // only when the global switch locks the preview.
        if event.type == .smartMagnify {
            return inside && (!isPDF || !zoom.isEnabled) ? nil : event
        }
        guard !isPDF, inside || CapturePreviewGestureAdmission.ownsGesture(event, in: self) else { return event }
        let modifiedWheel = event.type == .scrollWheel && !event.modifierFlags.intersection([.command, .option]).isEmpty
        guard event.type == .magnify || modifiedWheel else { return event }
        return CapturePreviewGestureAdmission.resolve(event, in: self) == .native ? event : nil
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
