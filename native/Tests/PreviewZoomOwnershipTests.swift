import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit

@MainActor private final class PreviewOwnershipNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

private final class PreviewOwnershipEvent: NSEvent {
    let kind: NSEvent.EventType
    weak var target: NSWindow?
    let point: CGPoint
    let eventPhase: NSEvent.Phase
    let delta: CGFloat
    let scrollDelta: CGFloat
    let flags: NSEvent.ModifierFlags
    let stamp = ProcessInfo.processInfo.systemUptime
    init(window: NSWindow, point: CGPoint, phase: NSEvent.Phase, magnification: CGFloat = 0,
         type: NSEvent.EventType = .magnify, scrollDelta: CGFloat = 0, flags: NSEvent.ModifierFlags = []) {
        kind = type; target = window; self.point = point
        eventPhase = phase; delta = magnification
        self.scrollDelta = scrollDelta; self.flags = flags
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("Unused isolated fixture decoder") }
    override var type: NSEvent.EventType { kind }
    // AppKit routeGestureEvent queries subtype before the local/window path.
    // This synthetic event has no native backing: use the normal non-tablet subtype (0).
    override var subtype: NSEvent.EventSubtype { .mouseEvent }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: CGPoint { point }
    override var phase: NSEvent.Phase { eventPhase }
    override var momentumPhase: NSEvent.Phase { [] }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var magnification: CGFloat { delta }
    override var scrollingDeltaX: CGFloat { 0 }
    override var scrollingDeltaY: CGFloat { scrollDelta }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var timestamp: TimeInterval { stamp }
}

/// Native carrier scheduling precedes the exact production monitor callbacks
/// and real panel dispatcher. Payloads deliberately bypass NSApplication's
/// private gesture classifier: this is queued monitor/window policy coverage.
@objc(DaBinPreviewOwnershipApplication)
@MainActor private final class PreviewOwnershipApplication: NSApplication {
    private static let carrierSubtype: Int16 = 0x4442
    private static let carrierMarker = 0x505a
    private var nextCarrier = 0
    private struct QueuedGesture {
        let event: NSEvent
        let dispatch: @MainActor (NSEvent, Int) -> Void
    }
    private var queuedGestures: [Int: QueuedGesture] = [:]
    private var deliveryCounts: [Int: Int] = [:]
    private var attemptedDeliveries: [Int: Int] = [:]
    private var deliveryLabels: [Int: String] = [:]
    private var deliveryStages: [Int: String] = [:]
    private var enqueuedAt: [Int: TimeInterval] = [:]
    private var nativeEventWaits: [String] = []
    private var traceBudget = 240

    private func trace(_ stage: String, event: NSEvent? = nil, detail: String = "", force: Bool = false) {
        guard force || traceBudget > 0 else { return }
        if traceBudget > 0 { traceBudget -= 1 }
        let mode = RunLoop.current.currentMode?.rawValue ?? "none"
        let eventInfo: String
        if let event {
            eventInfo = " type=\(event.type.rawValue) window=\(event.windowNumber)"
                + (event.type == .applicationDefined
                    ? " subtype=\(event.subtype.rawValue) data1=\(event.data1) data2=\(event.data2)" : "")
        } else { eventInfo = "" }
        fputs("CARRIER \(stage) running=\(isRunning) active=\(isActive) mainThread=\(Thread.isMainThread) mode=\(mode) key=\(keyWindow?.windowNumber ?? 0) pending=\(queuedGestures.keys.sorted())\(eventInfo) \(detail)\n", stderr)
    }

    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?,
                            inMode mode: RunLoop.Mode, dequeue flag: Bool) -> NSEvent? {
        let request = "mask=\(mask.rawValue) requestedMode=\(mode.rawValue) dequeue=\(flag)"
        nativeEventWaits.append(request)
        defer { nativeEventWaits.removeLast() }
        if !queuedGestures.isEmpty {
            trace("NEXT-enter", detail: request)
        }
        let event = super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: flag)
        if !queuedGestures.isEmpty || event?.type == .applicationDefined {
            trace("NEXT-return", event: event,
                  detail: "mask=\(mask.rawValue) requestedMode=\(mode.rawValue) dequeue=\(flag)")
        }
        return event
    }

    func beginScenario(_ label: String) {
        // Keep diagnostics bounded, but do not let earlier text/image fixtures
        // consume all evidence before the PDF boundary-crossing cases run.
        traceBudget = 240
        trace("SCENARIO", detail: label)
    }

    func carrierDiagnostic(_ tokens: [Int]) -> String {
        let now = ProcessInfo.processInfo.systemUptime
        return tokens.map { token in
            let age = enqueuedAt[token].map { Int((now - $0) * 1_000) } ?? -1
            return "token=\(token) label=\(deliveryLabels[token] ?? "unknown") stage=\(deliveryStages[token] ?? "unknown")"
                + " attempts=\(attemptedDeliveries[token] ?? 0) completions=\(deliveryCounts[token] ?? 0)"
                + " stored=\(queuedGestures[token] != nil) ageMs=\(age)"
        }.joined(separator: "; ") + " nativeEventWaits=\(nativeEventWaits)"
    }

    func tracePending(_ tokens: [Int], stage: String, force: Bool = false) {
        trace(stage, detail: carrierDiagnostic(tokens), force: force)
    }

    func markPolicyStage(_ stage: String, token: Int) {
        deliveryStages[token] = stage
        trace("POLICY-stage", detail: "token=\(token) label=\(deliveryLabels[token] ?? "unknown") stage=\(stage)")
    }

    func enqueueGesture(_ gesture: NSEvent, label: String,
                        dispatch: @escaping @MainActor (NSEvent, Int) -> Void) throws -> Int {
        nextCarrier += 1
        let token = nextCarrier
        guard let carrier = NSEvent.otherEvent(with: .applicationDefined,
            location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: gesture.windowNumber, context: nil,
            subtype: Self.carrierSubtype, data1: token, data2: Self.carrierMarker) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 912,
                userInfo: [NSLocalizedDescriptionKey: "Unable to create a native queued gesture carrier"])
        }
        queuedGestures[token] = QueuedGesture(event: gesture, dispatch: dispatch)
        deliveryLabels[token] = label
        deliveryStages[token] = "queued"
        enqueuedAt[token] = ProcessInfo.processInfo.systemUptime
        trace("ENQUEUE-before", event: carrier,
              detail: "token=\(token) label=\(label) payloadType=\(gesture.type.rawValue) payloadWindow=\(gesture.windowNumber)"
                + " phase=\(gesture.phase.rawValue) point=\(gesture.locationInWindow)")
        postEvent(carrier, atStart: false)
        trace("ENQUEUE-after", event: carrier, detail: "token=\(token)")
        return token
    }

    override func sendEvent(_ event: NSEvent) {
        if !queuedGestures.isEmpty || event.type == .applicationDefined {
            trace("SEND-enter", event: event)
        }
        guard event.type == .applicationDefined,
              event.subtype.rawValue == Self.carrierSubtype, event.data2 == Self.carrierMarker else {
            super.sendEvent(event)
            return
        }
        let token = event.data1
        trace("SEND-carrier-match", event: event, detail: "token=\(token)")
        guard let queued = queuedGestures.removeValue(forKey: token) else {
            if let count = deliveryCounts[token] { deliveryCounts[token] = count + 1 }
            return
        }
        let gesture = queued.event
        // The only synthetic dispatch is the scoped production monitor/panel
        // chain. NSApplication's private gesture classifier is not exercised.
        attemptedDeliveries[token, default: 0] += 1
        deliveryStages[token] = "dispatch-entered"
        trace("POLICY-before", detail: "token=\(token) payloadType=\(gesture.type.rawValue) payloadWindow=\(gesture.windowNumber)")
        queued.dispatch(gesture, token)
        deliveryCounts[token, default: 0] += 1
        deliveryStages[token] = "dispatch-completed"
        trace("POLICY-after", detail: "token=\(token) completions=\(deliveryCounts[token] ?? 0)")
    }

    func deliveryCount(for token: Int) -> Int { deliveryCounts[token] ?? 0 }
    func finishCarriers(_ tokens: [Int]) {
        tracePending(tokens, stage: "FINISH")
        for token in tokens {
            queuedGestures[token] = nil; deliveryCounts[token] = nil; attemptedDeliveries[token] = nil
            deliveryLabels[token] = nil; deliveryStages[token] = nil; enqueuedAt[token] = nil
        }
    }
    func cancelQueuedGestures() {
        tracePending(Array(queuedGestures.keys).sorted(), stage: "CANCEL")
        queuedGestures.removeAll(); deliveryCounts.removeAll(); attemptedDeliveries.removeAll()
        deliveryLabels.removeAll(); deliveryStages.removeAll(); enqueuedAt.removeAll()
    }
}

private actor PreviewOwnershipLoader {
    private var metadataCalls = 0
    private var imageCalls = 0
    let pixels: DecodedCapturePreview
    init(pixels: DecodedCapturePreview) { self.pixels = pixels }
    func metadata(_ file: CapturePreviewFileReference) -> CapturePreviewImageMetadata? {
        metadataCalls += 1
        guard metadataCalls > 1 else { return nil }
        return CapturePreviewImageMetadata(size: CGSize(width: 800, height: 600), fileStamp: "fictional-retry")
    }
    func image(_ request: CapturePreviewImageRequest) -> DecodedCapturePreview? {
        imageCalls += 1
        return imageCalls > 1 ? pixels : nil
    }
}

/// Production AppState, native window controller and input dispatch, isolated
/// from the installed app. Only synthetic local input and generated images are
/// used; no permissions, real clipboard, user archive or external open action.
@main @MainActor private final class PreviewZoomOwnershipTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = PreviewOwnershipApplication.shared
        let delegate = PreviewZoomOwnershipTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try Self.writeResult(passed: false, error: "Preview ownership QA did not finish")
                try await Self.run()
                try Self.writeResult(passed: true)
                result = 0
            } catch {
                try? Self.writeResult(passed: false, error: String(describing: error))
                fputs("Preview zoom ownership QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: PreviewZoomOwnershipTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func writeResult(passed: Bool, error: String? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"] else { return }
        var result: [String: Any] = ["passed": passed, "checks": checks,
            "suite": "PreviewZoomOwnershipTests", "pid": ProcessInfo.processInfo.processIdentifier,
            "coverageScope": "native models and queued production monitor/window policy",
            "fullAppKitGestureClassificationVerified": false, "physicalTrackpadPinchVerified": false]
        if let error { result["error"] = error }
        try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            .write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "PreviewZoomOwnershipTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func near(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 1.1 && abs(lhs.minY - rhs.minY) < 1.1
            && abs(lhs.width - rhs.width) < 1.1 && abs(lhs.height - rhs.height) < 1.1
    }
    private static func settle(_ milliseconds: Int? = nil) async {
        let duration = milliseconds ?? Int((CornerController.filterResizeDuration + 0.12) * 1_000)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(duration))
    }
    private static func eligibleForNativeInput(_ window: NSWindow) -> Bool {
        NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow === window
            && window.isKeyWindow && window.isVisible
    }
    private static func eligibilityDiagnostic(_ window: NSWindow) -> String {
        "active=\(NSApp.isActive) hidden=\(NSApp.isHidden) appKey=\(NSApp.keyWindow?.windowNumber ?? 0) fixture=\(window.windowNumber) key=\(window.isKeyWindow) visible=\(window.isVisible) firstResponder=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")"
    }
    private static func requireNativeEligibility(_ window: NSWindow, stage: String) throws {
        guard eligibleForNativeInput(window) else {
            throw NSError(domain: "PreviewOwnershipFixtureEligibility", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Native fixture lost actual own-process key eligibility at \(stage); no policy event dispatched: \(eligibilityDiagnostic(window))"])
        }
    }
    private static func sourcePoint(zoom: CaptureZoomState, at point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - zoom.viewportSize.width / 2 - zoom.pan.width) / zoom.scale + zoom.contentSize.width / 2,
                y: (point.y - zoom.viewportSize.height / 2 - zoom.pan.height) / zoom.scale + zoom.contentSize.height / 2)
    }
    private static func imageSurface(in view: NSView) -> CaptureZoomInteractionView? {
        if let surface = view as? CaptureZoomInteractionView { return surface }
        return view.subviews.lazy.compactMap { imageSurface(in: $0) }.first
    }
    private static func visibleImageTarget(in controller: CornerController) async throws -> (CaptureZoomInteractionView, CGPoint) {
        let host = controller.captureHostingView
        host.layoutSubtreeIfNeeded()
        if let surface = imageSurface(in: host), surface.bounds.intersection(surface.visibleRect).isEmpty {
            surface.scrollToVisible(surface.bounds)
            await settle()
        }
        guard let surface = imageSurface(in: host), surface.window === controller.board else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 918,
                userInfo: [NSLocalizedDescriptionKey: "Image gesture surface disappeared after Fit"])
        }
        let visible = surface.visibleRect.intersection(surface.bounds)
        try expect(!visible.isEmpty && !surface.isHiddenOrHasHiddenAncestor,
            "The image is visible before targeting its noncentral pixel; bounds=\(surface.bounds), visible=\(visible), board=\(controller.board.frame)")
        return (surface, CGPoint(x: visible.minX + visible.width * 0.75, y: visible.minY + visible.height * 0.6))
    }
    private static func nativeView(named name: String, in view: NSView) -> NSView? {
        if String(describing: type(of: view)) == name { return view }
        return view.subviews.lazy.compactMap { nativeView(named: name, in: $0) }.first
    }
    private static func pixels() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8,
            bytesPerRow: 800 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 900)
        }
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        context.setFillColor(NSColor.systemOrange.cgColor)
        context.fill(CGRect(x: 500, y: 80, width: 220, height: 180))
        guard let image = context.makeImage() else { throw NSError(domain: "PreviewZoomOwnershipTests", code: 901) }
        return image
    }
    private static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 902)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "PreviewZoomOwnershipTests", code: 903) }
        return data as Data
    }

    private static func checkFramePolicy() throws {
        let display = CGRect(x: -1280, y: 30, width: 1280, height: 800)
        let initial = CGRect(x: -1150, y: 250, width: 600, height: 540)
        let id = UUID()
        guard let session = CapturePreviewWindowSession(captureID: id, frame: initial, relativeScale: 2) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 904)
        }
        try expect(session.captureID == id && session.restoreFrame == initial, "Preview frame retains its exact capture and restore reference")
        try expect(session.frame(relativeScale: 2, visible: display) == initial, "Preview reference can begin above 100 percent after history or manual resize")
        for cycle in 0..<30 {
            guard let high = session.frame(relativeScale: 32, visible: display) else {
                throw NSError(domain: "PreviewZoomOwnershipTests", code: 905)
            }
            try expect(display.contains(high) && high.height == display.height, "Preview growth reaches but never crosses the display edge")
            try expect(session.frame(relativeScale: 2, visible: display) == initial, "Fit/reference reversal has no screen-edge drift at cycle \(cycle)")
        }
        try expect(session.frame(relativeScale: .nan, visible: display) == nil
            && session.frame(relativeScale: .infinity, visible: display) == nil
            && session.frame(relativeScale: 0, visible: display) == nil
            && session.frame(relativeScale: 2, visible: .zero) == nil,
            "Malformed preview requests cannot produce a native window frame")
        try expect(CapturePreviewWindowSession(captureID: id, frame: initial, relativeScale: .nan) == nil,
            "Malformed preview baseline is rejected")
        var moved = session
        moved.move(by: CGPoint(x: -20, y: -15))
        try expect(moved.restoreFrame == initial.offsetBy(dx: -20, dy: -15)
            && moved.frame(relativeScale: 2, visible: display) == initial.offsetBy(dx: -20, dy: -15),
            "Moving a temporary preview relocates both its sizing reference and Fit restore position")
    }

    private static func checkModelAndHistory(state: AppState, first: Capture, second: Capture) throws {
        var changes: [(UUID, CapturePreviewZoomChange)] = []
        state.onCapturePreviewZoomChanged = { changes.append(($0, $1)) }
        let workspaceFactor = state.workspaceZoom.factor
        state.openCapture(first.id)
        let zoom = state.captureZoomState(for: first)
        zoom.updateGeometry(viewport: CGSize(width: 400, height: 300), content: CGSize(width: 800, height: 600))
        let before = changes.count
        zoom.zoomIn()
        try expect(changes.count == before + 1 && changes.last?.0 == first.id
            && changes.last?.1.relativeScale == 1.25 && state.workspaceZoom.factor == workspaceFactor,
            "A user preview zoom emits one selected-item request and never changes workspace scale")
        let afterZoom = changes.count
        zoom.updateGeometry(viewport: CGSize(width: 600, height: 450), content: zoom.contentSize)
        try expect(changes.count == afterZoom, "Viewport layout and preview refresh do not recursively emit user zoom")
        state.openCapture(second.id)
        let inactiveCount = changes.count
        zoom.zoomIn()
        try expect(changes.count == inactiveCount, "An inactive item's model cannot resize the selected preview")

        state.openInbox(); state.openCapture(first.id)
        zoom.updateGeometry(viewport: CGSize(width: 400, height: 300), content: CGSize(width: 800, height: 600))
        zoom.zoom(by: 3)
        zoom.setPan(CGSize(width: 70, height: -50))
        zoom.setPDFPageCount(4); zoom.showPDFPage(2)
        zoom.textReadingOrigin = CGPoint(x: 0, y: 420)
        let savedScale = zoom.scale, savedPan = zoom.pan
        state.openInbox()
        state.workspaceZoom.setFactor(1.25)
        state.back()
        try expect(state.route == .detail && state.selectedCapture?.id == first.id
            && state.captureZoomState(for: first) === zoom && zoom.scale == savedScale && zoom.pan == savedPan
            && zoom.pdfPage == 2 && zoom.textReadingOrigin.y == 420 && state.workspaceZoom.factor == 1.25,
            "Back restores per-item preview scale, pan, page and reading position without rewinding workspace zoom")
        state.forward()
        try expect(state.route == .inbox && state.workspaceZoom.factor == 1.25, "Forward retains independent global workspace zoom")
        state.openCapture(first.id)
        try expect(zoom.mode == .fit && zoom.pan == .zero && zoom.pdfPage == 0 && zoom.textReadingOrigin == .zero,
            "A fresh card open resets that preview to Fit and its first reading position")
        zoom.setPDFPageCount(0)
        state.onCapturePreviewZoomChanged = nil
        state.workspaceZoom.reset()
    }

    private static func checkCoupledPointerAnchor() throws {
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 400, height: 300), content: CGSize(width: 800, height: 600))
        zoom.updateViewportScreenOrigin(CGPoint(x: 100, y: 100))
        let pointer = CGPoint(x: 300, y: 180)
        let before = sourcePoint(zoom: zoom, at: pointer)
        zoom.zoom(by: 1.25, anchor: pointer)
        zoom.preservePointDuringViewportResize()
        zoom.updateGeometry(viewport: CGSize(width: 500, height: 375), content: zoom.contentSize)
        let after = sourcePoint(zoom: zoom, at: pointer)
        try expect(abs(before.x - after.x) < 0.001 && abs(before.y - after.y) < 0.001
            && abs(zoom.pan.width + 75) < 0.001 && abs(zoom.pan.height + 45) < 0.001,
            "Coupled growth preserves the noncentral source pixel even when enlarged content fits the new viewport; before=\(before), after=\(after), pan=\(zoom.pan)")
        zoom.updateViewportScreenOrigin(CGPoint(x: 80, y: 60))
        let afterMove = sourcePoint(zoom: zoom, at: CGPoint(x: pointer.x + 20, y: pointer.y + 40))
        try expect(abs(before.x - afterMove.x) < 0.001 && abs(before.y - afterMove.y) < 0.001,
            "Screen-edge movement compensates the origin delta as well as the viewport size")
        let retainedPan = zoom.pan
        zoom.updateViewportScreenOrigin(nil)
        zoom.updateViewportScreenOrigin(CGPoint(x: 500, y: 400))
        try expect(zoom.pan == retainedPan, "A detached/remounted native preview starts a new screen-origin baseline without a jump")
        zoom.pan(by: CGSize(width: 100_000, height: -100_000))
        let imageRect = CGRect(x: (zoom.viewportSize.width - zoom.scaledContentSize.width) / 2 + zoom.pan.width,
            y: (zoom.viewportSize.height - zoom.scaledContentSize.height) / 2 + zoom.pan.height,
            width: zoom.scaledContentSize.width, height: zoom.scaledContentSize.height)
        let reachable = imageRect.intersection(CGRect(origin: .zero, size: zoom.viewportSize))
        try expect(reachable.width >= 31.999 && reachable.height >= 31.999,
            "Origin-preserving pan remains bounded with a reachable part of the source on both axes")
        zoom.releaseViewportPreservation()
        try expect(zoom.pan == .zero, "Releasing coupling returns the fitted content to strict pan bounds")
        zoom.fitToScreen()
        try expect(zoom.pan == .zero && !zoom.canPan, "Fit releases temporary origin preservation and centers the complete image")
        zoom.updateGeometry(viewport: CGSize(width: 400, height: 300), content: zoom.contentSize)
        zoom.zoom(by: 1.25, anchor: pointer)
        zoom.updateGeometry(viewport: CGSize(width: 500, height: 375), content: zoom.contentSize)
        try expect(zoom.pan == .zero, "An ordinary uncoupled viewport refresh retains strict pan bounds")
    }

    private static func checkLoaderRetry(root: URL, pixels: CGImage) async throws {
        let fixture = PreviewOwnershipLoader(pixels: DecodedCapturePreview(image: pixels))
        let loader = CaptureProgressiveImageLoader(metadataLoader: { await fixture.metadata($0) },
            imageLoader: { await fixture.image($0) }, regionLoader: { _ in nil })
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 400, height: 300), content: CGSize(width: 800, height: 600))
        zoom.zoom(by: 3); zoom.setPan(CGSize(width: 40, height: 30))
        let oldScale = zoom.scale, oldPan = zoom.pan
        let file = CapturePreviewFileReference(root: root, relativePath: "Originals/fictional-retry.png")
        await loader.prepare(file, zoom: zoom)
        try expect(loader.image == nil && loader.loadError != nil, "Unreadable image metadata finishes with an honest failure state")
        await loader.prepare(file, zoom: zoom)
        try expect(loader.loadError == nil && loader.contentSize == CGSize(width: 800, height: 600), "Retry prepares valid source geometry and clears the prior error")
        let request = CapturePreviewImageRequest(file: file, maximumPixelSize: 600,
            revision: "fictional-retry", expectedFileStamp: loader.fileStamp)
        await loader.load(request, zoom: zoom)
        try expect(loader.image == nil && loader.loadError != nil, "An actual decode failure never reports a blank image as loaded")
        await loader.load(request, zoom: zoom)
        try expect(loader.image != nil && loader.loadError == nil && zoom.scale == oldScale && zoom.pan == oldPan,
            "A successful retry installs real pixels while retaining the existing zoom and pan")
    }

    private static func checkController(state: AppState, input: InputService,
                                         capture: Capture, defaults: UserDefaults, screen: NSScreen) async throws {
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
            animateRobotTransitions: false, robotReduceMotion: { false })
        controller.startWindowObservation()
        defer { controller.shutdown() }
        let resizePreview = state.onCapturePreviewZoomChanged
        var requests = 0
        state.onCapturePreviewZoomChanged = { id, change in
            requests += 1
            resizePreview?(id, change)
        }
        controller.reveal(on: screen, corner: .topRight)
        state.openCapture(capture.id); controller.showBoard(immediate: true)
        await settle(220)
        let zoom = state.captureZoomState(for: capture)
        zoom.fitToScreen()
        await settle()
        let baseline = controller.board.frame
        let workspaceFactor = state.workspaceZoom.factor
        let requestCount = requests
        let referenceScale = zoom.relativeWindowScale
        zoom.zoomIn()
        try expect(requests == requestCount + 1 && state.workspaceZoom.factor == workspaceFactor,
            "One preview command emits exactly one controller request and leaves workspace scale unchanged")
        guard let session = CapturePreviewWindowSession(captureID: capture.id, frame: baseline, relativeScale: referenceScale),
              let target = session.frame(relativeScale: zoom.relativeWindowScale, visible: screen.visibleFrame) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 909)
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try expect(near(controller.board.frame, target), "Reduce Motion applies the correct preview frame immediately")
        } else {
            await settle(100)
            let intermediate = controller.board.frame
            try expect(screen.visibleFrame.contains(intermediate) && intermediate.width > baseline.width
                && intermediate.width < target.width && !near(intermediate, target),
                "Discrete preview zoom shows a bounded intermediate frame during the declared smooth transition")
        }
        await settle()
        try expect(near(controller.board.frame, target) && requests == requestCount + 1,
            "The smooth preview transition reaches its correct frame without recursive owner callbacks")
        zoom.fitToScreen(); await settle()
        try expect(near(controller.board.frame, baseline), "Fit restores the exact temporary preview expansion baseline")

        state.workspaceZoom.resizeWindowWithZoom = false
        let uncoupled = controller.board.frame
        zoom.zoom(by: 2); await settle()
        try expect(near(controller.board.frame, uncoupled) && zoom.mode == .custom && state.workspaceZoom.factor == workspaceFactor,
            "Coupling off changes only preview content within the unchanged native window")
        zoom.fitToScreen()
        state.workspaceZoom.resizeWindowWithZoom = true
        try expect(near(controller.board.frame, uncoupled), "Enabling coupling does not create an immediate resize")

        controller.toggleExpandedWindow(); await settle()
        let expanded = controller.board.frame
        zoom.zoomIn(); zoom.zoomOut(); zoom.fitToScreen(); await settle()
        try expect(near(controller.board.frame, expanded), "Expanded windows retain their frame through preview zoom and Fit")
        controller.toggleExpandedWindow(); await settle()
        try expect(near(controller.board.frame, uncoupled), "Restore retains the original floating frame after expanded preview zoom")

        zoom.zoomIn(); await settle()
        controller.toggleExpandedWindow(); await settle()
        let expandedBorrowed = controller.board.frame
        zoom.fitToScreen(); await settle()
        try expect(near(controller.board.frame, expandedBorrowed), "Fit keeps the currently expanded frame when a temporary preview session preceded Expand")
        controller.toggleExpandedWindow(); await settle()
        try expect(near(controller.board.frame, uncoupled), "Restore after expanded Fit returns to the pre-preview floating baseline")

        zoom.zoomIn(); await settle()
        var requested = controller.board.frame
        requested.size.width = min(screen.visibleFrame.width, requested.width + 37)
        requested.size.height = min(screen.visibleFrame.height, requested.height + 29)
        requested.origin.y = min(screen.visibleFrame.maxY - requested.height, max(screen.visibleFrame.minY, requested.origin.y))
        controller.resizeBoardFromUser(to: requested); controller.finishBoardResize()
        let manual = controller.board.frame
        zoom.fitToScreen(); await settle()
        try expect(near(controller.board.frame, manual), "Fit respects an explicit manual resize after temporary preview growth")

        // Regression: navigation is allowed to happen before the controller's
        // deferred route sizing callback. A fresh open must still restore Fit.
        zoom.zoomIn(); await settle()
        state.openInbox(); state.openCapture(capture.id)
        await settle()
        try expect(zoom.mode == .fit && near(controller.board.frame, manual),
            "Rapid leave and fresh reopen clears the previous temporary expansion without waiting for route layout")

        let dragBaseline = controller.board.frame
        zoom.zoomIn(); await settle()
        let enlarged = controller.board.frame
        let panBeforeDrag = zoom.pan
        let delta = CGPoint(x: -min(12, max(0, enlarged.minX - screen.visibleFrame.minX)),
                            y: -min(12, max(0, enlarged.minY - screen.visibleFrame.minY)))
        controller.beginBoardDrag(pointer: CGPoint(x: enlarged.midX, y: enlarged.maxY - 40))
        controller.board.setFrameOrigin(CGPoint(x: enlarged.minX + delta.x, y: enlarged.minY + delta.y))
        controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
        await settle(50)
        try expect(abs(zoom.pan.width - panBeforeDrag.width) < 0.1 && abs(zoom.pan.height - panBeforeDrag.height) < 0.1,
            "A manual window drag takes the preview along without counter-panning the image")
        zoom.fitToScreen(); await settle()
        try expect(near(controller.board.frame, dragBaseline.offsetBy(dx: delta.x, dy: delta.y)),
            "Fit restores size at the newly dragged position; actual=\(controller.board.frame), expected=\(dragBaseline.offsetBy(dx: delta.x, dy: delta.y)), enlarged=\(enlarged), delta=\(delta)")

        let edgeBaseline = controller.board.frame
        for cycle in 0..<3 {
            zoom.zoom(by: 16); await settle()
            try expect(screen.visibleFrame.contains(controller.board.frame), "Native preview growth stays inside the active display at cycle \(cycle)")
            zoom.fitToScreen(); await settle()
            try expect(near(controller.board.frame, edgeBaseline), "Native screen-edge Fit reversal has no frame drift at cycle \(cycle)")
        }

        let dispatcher = controller.captureHostingView.workspaceInput!
        zoom.fitToScreen(); await settle()
        let beforeKeyboard = zoom.scale
        try expect(dispatcher.perform(.zoomIn) && zoom.scale > beforeKeyboard && state.workspaceZoom.factor == workspaceFactor,
            "The production keyboard-command dispatcher selects preview zoom rather than workspace zoom")
        try expect(dispatcher.perform(.resetZoom) && zoom.mode == .fit && state.workspaceZoom.factor == workspaceFactor,
            "The production reset command Fits the preview without changing workspace scale")
        await settle()
        state.workspaceZoom.resizeWindowWithZoom = false
        let previewScaleBeforeMenu = zoom.scale
        try expect(dispatcher.perform(.zoomIn, target: .workspace)
            && state.workspaceZoom.factor > workspaceFactor && zoom.scale == previewScaleBeforeMenu,
            "The explicitly named workspace menu command changes workspace scale while the preview keeps its own scale")
        try expect(dispatcher.perform(.resetZoom, target: .workspace)
            && state.workspaceZoom.factor == workspaceFactor && zoom.scale == previewScaleBeforeMenu,
            "The explicitly named workspace reset does not reset or zoom the document")
        state.workspaceZoom.resizeWindowWithZoom = true

        for _ in 0..<35 where imageSurface(in: controller.captureHostingView) == nil { await settle(40) }
        guard let keyboardSurface = imageSurface(in: controller.captureHostingView) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 906,
                userInfo: [NSLocalizedDescriptionKey: "Generated image did not mount its real native preview gesture surface"])
        }
        controller.board.makeKey()
        await settle()
        if controller.board.isKeyWindow {
            _ = controller.board.makeFirstResponder(keyboardSurface)
            let keyboardScale = zoom.scale
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.board.windowNumber,
                context: nil, characters: "+", charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24)!
            try expect(dispatcher.key(key) && zoom.scale > keyboardScale, "A native command-plus event over the document targets the preview")
            let afterKey = zoom.scale
            try expect(dispatcher.key(key) && zoom.scale == afterKey && state.workspaceZoom.factor == workspaceFactor,
                "A duplicate native command event cannot zoom a second owner or apply preview zoom twice")
            zoom.fitToScreen(); await settle()
            let (surface, local) = try await visibleImageTarget(in: controller)
            let point = surface.convert(local, to: nil)
            let fixedScreenPoint = controller.board.convertPoint(toScreen: point)
            let sourceBeforePinch = sourcePoint(zoom: zoom, at: local)
            let event = PreviewOwnershipEvent(window: controller.board, point: point, phase: .began, magnification: 0.1)
            let beforePinch = zoom.scale
            try expect(!dispatcher.handle(event) && dispatcher.owner == .child,
                "The mounted window routes a visible image pinch to its child; local=\(local), visible=\(surface.visibleRect), \(eligibilityDiagnostic(controller.board))")
            surface.magnify(with: event)
            let ended = PreviewOwnershipEvent(window: controller.board, point: point, phase: .ended, magnification: 0)
            try expect(!dispatcher.handle(ended) && dispatcher.owner == nil && zoom.scale > beforePinch
                && state.workspaceZoom.factor == workspaceFactor && !state.workspaceZoom.isInteracting,
                "The native preview handles the pinch once without starting or updating a workspace gesture")
            await settle()
            let movedPoint = controller.board.convertPoint(fromScreen: fixedScreenPoint)
            let movedLocal = surface.convert(movedPoint, from: nil)
            let sourceAfterPinch = sourcePoint(zoom: zoom, at: movedLocal)
            try expect(abs(sourceBeforePinch.x - sourceAfterPinch.x) <= 1
                && abs(sourceBeforePinch.y - sourceAfterPinch.y) <= 1,
                "A coupled preview pinch at the display edge preserves the source pixel under the same noncentral screen point; before=\(sourceBeforePinch), after=\(sourceAfterPinch), viewport=\(zoom.viewportSize), pan=\(zoom.pan)")
            let wheel = PreviewOwnershipEvent(window: controller.board, point: movedPoint, phase: .began,
                type: .scrollWheel, scrollDelta: 1, flags: .command)
            let beforeWheel = zoom.scale
            try expect(!dispatcher.handle(wheel), "Modified wheel input over the real preview remains with its child owner")
            surface.scrollWheel(with: wheel)
            _ = dispatcher.handle(PreviewOwnershipEvent(window: controller.board, point: movedPoint, phase: .ended,
                type: .scrollWheel, flags: .command))
            try expect(zoom.scale > beforeWheel && state.workspaceZoom.factor == workspaceFactor && !state.workspaceZoom.isInteracting,
                "The native preview owns modified mouse/trackpad wheel zoom without changing workspace scale")
        } else {
            print("NOT VERIFIED: macOS did not make the isolated controller window key; native pinch ownership requires a key eligible session.")
        }
        zoom.fitToScreen(); await settle()
        zoom.zoomIn(); await settle()
        let adopted = controller.board.frame
        state.workspaceZoom.resizeWindowWithZoom = false
        zoom.fitToScreen(); state.openInbox(); state.openCapture(capture.id)
        await settle()
        try expect(near(controller.board.frame, adopted) && zoom.mode == .fit,
            "Disabling coupling adopts the current floating frame through Fit and fresh detail refresh")
        state.workspaceZoom.resizeWindowWithZoom = true
        try expect(near(controller.board.frame, adopted), "Re-enabling coupling keeps the adopted current frame")
        // An explicit workspace command adopts the current preview-expanded
        // geometry, even if workspace zoom already established an older size.
        _ = dispatcher.perform(.zoomIn, target: .workspace); await settle()
        zoom.zoomIn(); await settle()
        let beforeWorkspaceStep = controller.board.frame
        let previewBeforeWorkspaceStep = zoom.scale
        try expect(dispatcher.perform(.zoomIn, target: .workspace),
            "An explicit workspace step remains available during a preview visit")
        await settle()
        try expect(controller.board.frame.width >= beforeWorkspaceStep.width - 1
            && controller.board.frame.height >= beforeWorkspaceStep.height - 1
            && zoom.mode == .custom && zoom.scale == previewBeforeWorkspaceStep,
            "Workspace Zoom In rebases from the current preview-expanded frame instead of shrinking to its older reference")
        try expect(!state.autoCapture.isRunning && !state.autoCapture.settings.isEnabled,
            "Zoom ownership fixtures never enable capture channels")
        try await checkClampedPreviewRestoration(state: state, controller: controller,
            capture: capture, defaults: defaults, screen: screen)
        try await checkQueuedPreviewOwnership(state: state, controller: controller, image: capture)
        try await checkContinuousPreviewFrameLifecycle(state: state, controller: controller,
                                                        capture: capture, screen: screen)
    }

    /// Exercise pending native frames with the actual controller/hosting view.
    /// These checks qualify cancellation policy, not physical display changes.
    private static func checkContinuousPreviewFrameLifecycle(state: AppState, controller: CornerController,
                                                             capture: Capture, screen: NSScreen) async throws {
        guard let other = state.store.captures.first(where: { $0.id != capture.id && $0.kind == .text }) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 917)
        }
        let input = controller.captureHostingView.workspaceInput!
        @MainActor func prepare() async -> (CaptureZoomState, CGRect) {
            input.cancel()
            state.showingProjectManagement = false
            state.workspaceZoom.isZoomEnabled = true
            state.workspaceZoom.resizeWindowWithZoom = true
            state.openCapture(capture.id); controller.showBoard(immediate: true)
            await settle()
            let zoom = state.captureZoomState(for: capture)
            zoom.fitToScreen(); await settle()
            let visible = screen.visibleFrame
            let size = CGSize(width: min(540, visible.width * 0.55), height: min(520, visible.height * 0.65))
            controller.resizeBoardFromUser(to: CGRect(x: visible.maxX - size.width - 8,
                y: visible.maxY - size.height - 12, width: size.width, height: size.height))
            controller.finishBoardResize(); await settle(80)
            return (zoom, controller.board.frame)
        }

        let (zoom, original) = await prepare()
        let originalScale = zoom.relativeWindowScale, applications = controller.boardFrameApplicationCount
        let workspaceScale = state.workspaceZoom.factor
        for _ in 0..<5 { zoom.zoom(by: 1.02, isContinuous: true) }
        try expect(WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board)
            && near(controller.board.frame, original) && controller.boardFrameApplicationCount == applications,
            "A continuous preview burst queues its final frame without five synchronous native resizes")
        controller.captureHostingView.layoutSubtreeIfNeeded()
        try expect(WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board)
            && state.workspaceZoom.factor == workspaceScale && !state.workspaceZoom.isInteracting,
            "Pending preview layout retains its independent document owner without starting workspace zoom")
        let session = CapturePreviewWindowSession(captureID: capture.id, frame: original, relativeScale: originalScale)!
        let target = session.frame(relativeScale: zoom.relativeWindowScale, visible: screen.visibleFrame)!
        await settle(80)
        try expect(!WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board)
            && near(controller.board.frame, target) && controller.boardFrameApplicationCount == applications + 1,
            "The next main turn commits the final continuous preview frame exactly once")

        let (refreshOwner, refreshBaseline) = await prepare()
        let refreshScale = refreshOwner.relativeWindowScale, refreshApplications = controller.boardFrameApplicationCount
        refreshOwner.zoom(by: 1.12, isContinuous: true)
        let refreshSession = CapturePreviewWindowSession(captureID: capture.id, frame: refreshBaseline,
                                                        relativeScale: refreshScale)!
        let refreshTarget = refreshSession.frame(relativeScale: refreshOwner.relativeWindowScale,
                                                 visible: screen.visibleFrame)!
        try expect(WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board),
            "The debounce-order regression starts before its queued preview frame commits")
        controller.resizeBoard()
        try expect(!WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board)
            && near(controller.board.frame, refreshTarget)
            && controller.boardFrameApplicationCount == refreshApplications + 1,
            "A due layout debounce commits the validated preview target before preserving its current native frame")
        await settle(80)
        try expect(near(controller.board.frame, refreshTarget)
            && controller.boardFrameApplicationCount == refreshApplications + 1,
            "The old queued callback cannot apply a second resize after layout consumed its preview request")

        for reason in ["route", "fresh-reopen", "capture", "disable-reenable", "coupling", "management",
                       "manual-resize", "manual-move", "hide", "expand", "fit", "display-notification"] {
            let (owner, baseline) = await prepare()
            owner.zoom(by: 1.12, isContinuous: true)
            try expect(WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board),
                "\(reason): the cancellation regression starts with an actual pending preview frame")
            switch reason {
            case "route": state.openInbox()
            case "fresh-reopen": state.openInbox(); state.openCapture(capture.id)
            case "capture": state.openCapture(other.id)
            case "disable-reenable":
                state.workspaceZoom.isZoomEnabled = false; state.workspaceZoom.isZoomEnabled = true
            case "coupling": state.workspaceZoom.resizeWindowWithZoom = false
            case "management": state.showingProjectManagement = true
            case "manual-resize":
                controller.resizeBoardFromUser(to: baseline.insetBy(dx: 3, dy: 4)); controller.finishBoardResize()
            case "manual-move":
                controller.beginBoardDrag(pointer: CGPoint(x: baseline.midX, y: baseline.maxY - 40))
                controller.board.setFrameOrigin(CGPoint(x: baseline.minX - 7, y: baseline.minY))
                controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
            case "hide": controller.dismiss()
            case "expand": controller.toggleExpandedWindow()
            case "fit": owner.fitToScreen()
            case "display-notification":
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
            default: preconditionFailure("Unhandled preview cancellation fixture")
            }
            try expect(!WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board),
                "\(reason): superseding ownership synchronously cancels the pending preview resize")
            let afterAction = controller.board.frame, countAfterAction = controller.boardFrameApplicationCount
            WorkspaceZoomWindowRendering.flush(for: controller.board)
            try expect(near(controller.board.frame, afterAction)
                && controller.boardFrameApplicationCount == countAfterAction,
                "\(reason): flushing cannot revive the superseded preview frame")
            await settle(80)
            try expect(!WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board),
                "\(reason): the obsolete main-queue callback cannot requeue its retired preview")
            if ["disable-reenable", "coupling", "manual-resize", "manual-move", "hide", "expand", "fit"].contains(reason) {
                try expect(near(controller.board.frame, afterAction)
                    && controller.boardFrameApplicationCount == countAfterAction,
                    "\(reason): the retired preview callback cannot silently resize the stable superseding frame")
            }
            if reason == "expand" { controller.toggleExpandedWindow(); await settle() }
        }

        let (lastOwner, _) = await prepare()
        lastOwner.zoom(by: 1.1, isContinuous: true)
        try expect(WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board),
            "Shutdown starts with a real pending continuous preview resize")
        controller.shutdown()
        let closedFrame = controller.board.frame, closedApplications = controller.boardFrameApplicationCount
        await settle(40)
        try expect(!WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board)
            && !controller.board.isVisible && controller.board.contentView == nil
            && near(controller.board.frame, closedFrame) && controller.boardFrameApplicationCount == closedApplications,
            "Shutdown releases pending preview layout without resizing or reviving its closed native window")
    }

    private static func checkClampedPreviewRestoration(state: AppState, controller: CornerController,
                                                       capture: Capture, defaults: UserDefaults, screen: NSScreen) async throws {
        guard let other = state.store.captures.first(where: { $0.id != capture.id && $0.kind == .text }) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 912)
        }
        let input = controller.captureHostingView.workspaceInput!
        state.workspaceZoom.resizeWindowWithZoom = true
        for path in ["fresh-other", "route-exit", "expanded-other", "expanded-exit"] {
            input.cancel(); state.workspaceZoom.setFactor(1)
            state.openCapture(capture.id); controller.showBoard(immediate: true); await settle()
            let visible = screen.visibleFrame
            let size = CGSize(width: min(620, max(BoardResizeGeometry.minimumSize.width, visible.width * 0.45)),
                height: min(560, max(BoardResizeGeometry.minimumSize.height, visible.height * 0.6)))
            controller.resizeBoardFromUser(to: CGRect(x: visible.maxX - size.width - 8,
                y: visible.maxY - size.height - 16, width: size.width, height: size.height))
            controller.finishBoardResize(); await settle()
            try expect(input.perform(.zoomIn, target: .workspace), "\(path): establish an actual owned workspace zoom reference")
            await settle()
            let normal = controller.board.frame
            let zoom = state.captureZoomState(for: capture)
            zoom.zoomIn(); await settle()
            let enlarged = controller.board.frame
            try expect(enlarged.width > normal.width && enlarged.minX < normal.minX - 2
                && enlarged.minX > visible.minX + 16 && visible.insetBy(dx: -1, dy: -1).contains(enlarged),
                "\(path): preview growth actually changes its header origin through screen clamping; normal=\(normal), enlarged=\(enlarged)")
            controller.beginBoardDrag(pointer: CGPoint(x: enlarged.midX, y: enlarged.maxY - 40))
            controller.board.setFrameOrigin(CGPoint(x: enlarged.minX - 12, y: enlarged.minY))
            controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
            let moved = controller.board.frame
            let delta = CGPoint(x: moved.minX - enlarged.minX, y: moved.maxY - enlarged.maxY)
            try expect(delta.x < -1, "\(path): the clamped enlarged native window really moves during the user drag")
            let restored = BoardResizeGeometry.fitted(normal.offsetBy(dx: delta.x, dy: delta.y), visible: visible)
            let expanded = path.hasPrefix("expanded-")
            if expanded { controller.toggleExpandedWindow() }
            let beforeNavigation = controller.board.frame
            if path.hasSuffix("other") { state.openCapture(other.id) } else { state.openInbox() }
            if path == "fresh-other" {
                try expect(near(controller.board.frame, restored),
                    "\(path): fresh item Fit immediately restores the dragged normal frame")
            }
            await settle(180)
            if expanded {
                try expect(near(controller.board.frame, beforeNavigation),
                    "\(path): retiring the borrowed preview session preserves the expanded native frame")
                controller.toggleExpandedWindow(); await settle(180)
            }
            try expect(near(controller.board.frame, restored),
                "\(path): debounced layout and expanded Restore use the normal dragged anchor; actual=\(controller.board.frame), expected=\(restored)")
            let persisted = defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
            try expect(persisted.map { $0.count == 2 && abs($0[0] - Double(restored.minX)) < 1.1
                && abs($0[1] - Double(restored.maxY)) < 1.1 } == true,
                "\(path): the saved header anchor follows the restored normal window")
            let reference = WorkspaceZoomGeometry(frame: restored, factor: state.workspaceZoom.factor)
            try expect(input.perform(.zoomOut, target: .workspace), "\(path): explicit workspace zoom remains available after session retirement")
            await settle()
            let expectedZoom = reference?.frame(at: state.workspaceZoom.factor, visible: visible)
            try expect(expectedZoom.map { near(controller.board.frame, $0) } == true,
                "\(path): later workspace zoom uses the restored reference rather than the temporary expanded header")
        }
        input.cancel(); state.workspaceZoom.setFactor(1)
        state.openCapture(capture.id); controller.showBoard(immediate: true); await settle()
        let normal = controller.board.frame
        let zoom = state.captureZoomState(for: capture)
        zoom.zoomIn(); await settle(60)
        state.openCapture(other.id)
        try expect(near(controller.board.frame, normal), "A different fresh item restores during an unfinished preview animation")
        await settle(25)
        try expect(near(controller.board.frame, normal), "The retired preview animation cannot overwrite the restored frame before layout debounce")
        await settle(180)
        try expect(near(controller.board.frame, normal), "The restored frame remains stable after the layout debounce")
    }

    /// Retains the public native constructor's strict failed targeting check.
    /// Opt in with --probe-native-event-targeting; it is not a fallback and
    /// never dispatches globally or overrides any native/private event fields.
    private static func nativeWheelTargetingProbe(window: NSWindow, point: CGPoint, phase: NSEvent.Phase, delta: Int32 = 1,
                     modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        guard let source = CGEventSource(stateID: .privateState),
              let cg = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                               wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 914,
                userInfo: [NSLocalizedDescriptionKey: "Public native scroll-wheel construction failed"])
        }
        // CGScrollPhase and NSEvent.Phase use different bit values.
        let cgPhase: Int64
        switch phase {
        case []: cgPhase = 0
        case .mayBegin: cgPhase = Int64(CGScrollPhase.mayBegin.rawValue)
        case .began: cgPhase = Int64(CGScrollPhase.began.rawValue)
        case .changed: cgPhase = Int64(CGScrollPhase.changed.rawValue)
        case .ended: cgPhase = Int64(CGScrollPhase.ended.rawValue)
        case .cancelled: cgPhase = Int64(CGScrollPhase.cancelled.rawValue)
        default:
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 915,
                userInfo: [NSLocalizedDescriptionKey: "Unsupported native fixture scroll phase"])
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: cgPhase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
                                value: Int64(window.windowNumber))
        cg.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(ProcessInfo.processInfo.processIdentifier))
        let screenPoint = window.convertPoint(toScreen: point)
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        cg.location = CGPoint(x: screenPoint.x, y: primaryHeight - screenPoint.y)
        cg.timestamp = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        var cgFlags: CGEventFlags = []
        if modifiers.contains(.command) { cgFlags.insert(.maskCommand) }
        if modifiers.contains(.control) { cgFlags.insert(.maskControl) }
        cg.flags = cgFlags
        guard let event = NSEvent(cgEvent: cg) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 916,
                userInfo: [NSLocalizedDescriptionKey: "AppKit could not bridge the public native wheel"])
        }
        let targetMatches = event.window === window && event.windowNumber == window.windowNumber
        let pointMatches = abs(event.locationInWindow.x - point.x) < 0.5
            && abs(event.locationInWindow.y - point.y) < 0.5
        fputs("NATIVE-WHEEL requestedWindow=\(window.windowNumber) actualWindow=\(event.windowNumber) identity=\(targetMatches) requestedPoint=\(point) actualPoint=\(event.locationInWindow) requestedPhase=\(phase.rawValue) actualPhase=\(event.phase.rawValue) precise=\(event.hasPreciseScrollingDeltas) delta=\(event.scrollingDeltaY)\n", stderr)
        try expect(event.cgEvent != nil && event.type == .scrollWheel && targetMatches && pointMatches
            && event.phase == phase && event.momentumPhase.isEmpty
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == modifiers
            && event.hasPreciseScrollingDeltas && abs(event.scrollingDeltaY - CGFloat(delta)) < 0.01,
            "Public native wheel preserves real backing, own window, local point, phase, flags and delta before any dispatch")
        return event
    }
    /// Native carrier dequeue runs the production monitor callback before the
    /// actual panel's sendEvent. This qualifies policy and ordering only, not
    /// NSApplication's private gesture classifier or hardware event generation.
    private static func checkQueuedPreviewOwnership(state: AppState, controller: CornerController,
                                                    image: Capture) async throws {
        let text = try state.store.capture(text: (0..<120).map {
            "Fictional native ownership line \($0): keep document scrolling and workspace gestures independent."
        }.joined(separator: "\n"))[0]
        let document = PDFDocument()
        guard let page = PDFPage(image: NSImage(cgImage: try pixels(), size: CGSize(width: 800, height: 600))) else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 909)
        }
        document.insert(page, at: 0)
        guard let data = document.dataRepresentation() else { throw NSError(domain: "PreviewZoomOwnershipTests", code: 910) }
        let pdf = try await state.store.importData(data, filename: "Fictional-monitor-ownership.pdf")
        let input = controller.captureHostingView.workspaceInput!
        let callback = state.onCapturePreviewZoomChanged
        var callbacks = 0
        state.onCapturePreviewZoomChanged = { id, change in callbacks += 1; callback?(id, change) }
        defer { state.onCapturePreviewZoomChanged = callback; input.cancel() }
        state.workspaceZoom.resizeWindowWithZoom = false
        guard let application = NSApp as? PreviewOwnershipApplication else {
            throw NSError(domain: "PreviewZoomOwnershipTests", code: 913,
                userInfo: [NSLocalizedDescriptionKey: "Queued gesture fixture must own its native carrier application"])
        }
        defer { application.cancelQueuedGestures() }
        var lifecycleTraceBudget = 12
        let lifecycleTokens = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                               NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    guard lifecycleTraceBudget > 0,
                          notification.object as AnyObject? === NSApp
                            || notification.object as AnyObject? === controller.board else { return }
                    lifecycleTraceBudget -= 1
                    fputs("ELIGIBILITY \(name.rawValue): \(eligibilityDiagnostic(controller.board))\n", stderr)
                }
            }
        }
        defer { lifecycleTokens.forEach(NotificationCenter.default.removeObserver) }
        print("UNVERIFIED MANUAL GATE: full NSApplication gesture classification and physical trackpad pinch. Automated coverage starts at the exact production monitor callbacks and real panel after native carrier dequeue. Public native targeting remains a separate strict --probe-native-event-targeting diagnostic.")
        func deliver(_ gesture: NSEvent, stage: String, copies: Int = 1) async throws {
            let label = "\(state.selectedCapture?.kind.rawValue ?? "none").\(stage)"
            // Eligibility is a live precondition, never inferred from an earlier
            // activation or substituted with a direct ownership/model call.
            try requireNativeEligibility(controller.board, stage: "before enqueue \(label)")
            // Resolve the actual mounted monitor instances; do not construct
            // an alternate admission function or change any production guard.
            let passive = nativeView(named: "CaptureZoomPassiveInputView", in: controller.captureHostingView)
                as? CaptureZoomPassiveInputView
            let pdfView = nativeView(named: "ExtendedNativePDFView", in: controller.captureHostingView)
                as? ExtendedNativePDFView
            let kind = state.selectedCapture?.kind
            try expect((kind != .text || passive?.window === controller.board)
                && (kind != .pdf || pdfView?.window === controller.board)
                && gesture.window === controller.board,
                "Queued policy input uses the actual mounted monitor and owned target panel")
            var monitorCalls = 0, panelCalls = 0
            var dispatchEligibilityFailure: String?
            let dispatch: @MainActor (NSEvent, Int) -> Void = { event, token in
                // The queue boundary can be later than setup. Refuse the event
                // if real AppKit activation/key ownership changed in between.
                guard eligibleForNativeInput(controller.board) else {
                    application.markPolicyStage("eligibility-lost", token: token)
                    dispatchEligibilityFailure = eligibilityDiagnostic(controller.board)
                    fputs("ELIGIBILITY LOST AT CARRIER: \(dispatchEligibilityFailure!)\n", stderr)
                    return
                }
                var forwarded: NSEvent? = event
                if let passive {
                    application.markPolicyStage("passive-monitor-entered", token: token)
                    monitorCalls += 1
                    forwarded = passive.handle(event) // Exact callback used by addLocalMonitorForEvents.
                    application.markPolicyStage(forwarded == nil ? "passive-monitor-consumed" : "passive-monitor-forwarded", token: token)
                }
                if let pdfView, let remaining = forwarded {
                    application.markPolicyStage("pdf-monitor-entered", token: token)
                    monitorCalls += 1
                    forwarded = pdfView.handleZoomWheel(remaining) ? nil : remaining
                    application.markPolicyStage(forwarded == nil ? "pdf-monitor-consumed" : "pdf-monitor-forwarded", token: token)
                }
                if let forwarded {
                    application.markPolicyStage("panel-entered", token: token)
                    panelCalls += 1
                    controller.board.sendEvent(forwarded) // Real panel; no input/model/child shortcut.
                    application.markPolicyStage("panel-returned", token: token)
                }
            }
            // Separate native carriers keep the same synthetic event identity
            // and timestamp for the intentional duplicate-delivery cases.
            var tokens: [Int] = []
            defer { application.finishCarriers(tokens) }
            for _ in 0..<copies {
                tokens.append(try application.enqueueGesture(gesture, label: label, dispatch: dispatch))
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while tokens.contains(where: { application.deliveryCount(for: $0) == 0 })
                    && ContinuousClock.now < deadline {
                await settle(20)
            }
            let deliveredExactlyOnce = tokens.allSatisfy { application.deliveryCount(for: $0) == 1 }
            application.tracePending(tokens, stage: "WAIT-finished \(label)", force: !deliveredExactlyOnce)
            if let failure = dispatchEligibilityFailure {
                throw NSError(domain: "PreviewOwnershipFixtureEligibility", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Native fixture lost actual own-process key eligibility at carrier dispatch; policy assertions were not qualified: \(failure)"])
            }
            try expect(deliveredExactlyOnce,
                "Each real native carrier executes its production monitor/window policy chain exactly once within 3 seconds: "
                    + application.carrierDiagnostic(tokens) + " owner=\(String(describing: input.owner))"
                    + " eligibility=\(eligibilityDiagnostic(controller.board))")
            let expectedMonitorCalls = ((passive == nil ? 0 : 1) + (pdfView == nil ? 0 : 1)) * copies
            try expect(monitorCalls == expectedMonitorCalls && panelCalls <= copies,
                "Each queued policy dispatch invokes its real monitor once and forwards to the panel at most once")
            fputs("QUEUED-POLICY label=\(label) copies=\(copies) monitorCalls=\(monitorCalls) panelCalls=\(panelCalls)\n", stderr)
            await settle(80)
            controller.board.contentView?.layoutSubtreeIfNeeded()
        }
        for capture in [text, image, pdf] {
            application.beginScenario(capture.kind.rawValue)
            input.cancel(); state.workspaceZoom.setFactor(1)
            state.openCapture(capture.id); controller.showBoard(immediate: true)
            let viewName = capture.kind == .text ? "CaptureZoomPassiveInputView"
                : capture.kind == .pdf ? "ExtendedNativePDFView" : "CaptureZoomInteractionView"
            for _ in 0..<80 {
                controller.board.contentView?.layoutSubtreeIfNeeded()
                if nativeView(named: viewName, in: controller.captureHostingView) != nil,
                   state.captureZoomState(for: capture).viewportSize.width > 0 { break }
                await settle(30)
            }
            guard let surface = nativeView(named: viewName, in: controller.captureHostingView) else {
                throw NSError(domain: "PreviewZoomOwnershipTests", code: 911,
                    userInfo: [NSLocalizedDescriptionKey: "Queued ownership needs its real \(viewName) surface"])
            }
            let zoom = state.captureZoomState(for: capture)
            zoom.fitToScreen(); await settle()
            // Complete initial Fit/layout work before the one activation request.
            // Never reacquire focus or retry after a queued gesture has failed.
            NSApp.activate(ignoringOtherApps: true); controller.board.makeKeyAndOrderFront(nil)
            for _ in 0..<200 {
                if eligibleForNativeInput(controller.board) { break }
                await settle(10)
            }
            try requireNativeEligibility(controller.board, stage: "after initial Fit/layout and activation")
            _ = controller.board.makeFirstResponder(controller.captureHostingView)
            try expect(eligibleForNativeInput(controller.board) && surface.window === controller.board,
                "Queued \(capture.kind.rawValue) gestures require the actual active AppKit key-window identity")
            func inside() -> CGPoint { surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil) }
            func outside() -> CGPoint {
                let host = controller.captureHostingView
                return host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.minY + (host.isFlipped ? 12 : host.bounds.height - 12)), to: nil)
            }
            if CommandLine.arguments.contains("--probe-native-event-targeting") {
                _ = try nativeWheelTargetingProbe(window: controller.board, point: inside(), phase: .began)
            }
            let kind: NSEvent.EventType = capture.kind == .pdf ? .scrollWheel : .magnify
            let flags: NSEvent.ModifierFlags = capture.kind == .pdf ? .command : []
            func event(_ phase: NSEvent.Phase, point: CGPoint, delta: CGFloat = 0.1,
                       modifiers: NSEvent.ModifierFlags? = nil) -> NSEvent {
                PreviewOwnershipEvent(window: controller.board, point: point, phase: phase,
                    magnification: delta, type: kind, scrollDelta: delta == 0 ? 0 : 1,
                    flags: modifiers ?? flags)
            }
            if capture.kind == .text,
               let scroll = nativeView(named: "CaptureTextScrollView", in: controller.captureHostingView) as? NSScrollView {
                let beforeScroll = scroll.contentView.bounds.origin, beforeScrollZoom = zoom.scale, beforeScrollCallbacks = callbacks
                try await deliver(PreviewOwnershipEvent(window: controller.board, point: inside(), phase: .began,
                    type: .scrollWheel, scrollDelta: -40), stage: "native-scroll-began")
                try expect(scroll.contentView.bounds.origin != beforeScroll && zoom.scale == beforeScrollZoom
                    && callbacks == beforeScrollCallbacks && input.owner == .child && state.workspaceZoom.factor == 1,
                    "Queued precise text scrolling reaches its native scroll view without becoming zoom")
                try await deliver(PreviewOwnershipEvent(window: controller.board, point: inside(), phase: .ended,
                    type: .scrollWheel), stage: "native-scroll-ended")
                try expect(input.owner == nil, "The native text scroll releases its existing document owner")
            }
            if capture.kind == .text {
                let beforeInside = callbacks, previewStart = zoom.scale
                for phase in [NSEvent.Phase.began, .changed, .ended] {
                    try await deliver(event(phase, point: inside()), stage: "fixed-text-pinch")
                }
                for kind in [NSEvent.EventType.smartMagnify, .scrollWheel] {
                    let inputEvent = PreviewOwnershipEvent(window: controller.board, point: inside(), phase: [],
                        type: kind, scrollDelta: 1, flags: kind == .scrollWheel ? .command : [])
                    try await deliver(inputEvent, stage: "fixed-text-smart-or-wheel")
                }
                try await deliver(event(.began, point: outside()), stage: "fixed-text-padding")
                try await deliver(event(.ended, point: inside(), delta: 0), stage: "fixed-text-padding-ended")
                try expect(!zoom.isEnabled && zoom.scale == previewStart && callbacks == beforeInside
                    && state.workspaceZoom.factor == 1 && input.owner == nil,
                    "Pinch, smart magnify and modified wheel over a text caption leave both reading and workspace scale intact")
                continue
            }
            // Workspace layout can recompute an image/PDF's Fit scale without
            // any preview gesture. Fix the preview at 100% for this exact-scale
            // ownership check; the following inside case still starts in Fit.
            zoom.showNative100(); await settle()
            try expect(zoom.mode == .native100 && zoom.scale == 1,
                "The outside-crossing ownership fixture starts with a stable 100% preview")
            let originalPreview = zoom.scale, beforeOutside = callbacks
            let workspaceBeforeGesture = state.workspaceZoom.factor
            let outsidePoint = outside()
            try expect(!surface.bounds.intersection(surface.visibleRect).contains(surface.convert(outsidePoint, from: nil)),
                "\(capture.kind.rawValue): the workspace gesture actually starts outside the visible document")
            try await deliver(event(.began, point: outsidePoint), stage: "workspace-began-outside")
            let workspaceAfterBegin = state.workspaceZoom.factor
            try expect(input.owner == .zoom && workspaceAfterBegin > 1 && zoom.scale == originalPreview,
                "\(capture.kind.rawValue): a gesture beginning outside the preview belongs to workspace zoom")
            let crossing = event(.changed, point: inside())
            try await deliver(crossing, stage: "workspace-crossed-inside", copies: 2)
            let expectedWorkspace = kind == .magnify
                ? workspaceAfterBegin + workspaceBeforeGesture * 0.1
                : workspaceAfterBegin * exp(0.006)
            try expect(input.owner == .zoom && abs(state.workspaceZoom.factor - expectedWorkspace) < 0.001
                && zoom.scale == originalPreview && callbacks == beforeOutside,
                "\(capture.kind.rawValue): entering a preview and duplicate delivery retain one workspace owner")
            try await deliver(event(.ended, point: inside(), delta: 0), stage: "workspace-ended-inside")
            if kind == .scrollWheel {
                // Wait for the existing production200ms wheel-release timer.
                for _ in 0..<30 {
                    if input.owner == nil && !state.workspaceZoom.isInteracting { break }
                    await settle(10)
                }
            }
            try expect(input.owner == nil && !state.workspaceZoom.isInteracting,
                "\(capture.kind.rawValue): the crossed workspace gesture releases its owner")

            input.cancel(); state.workspaceZoom.setFactor(1); zoom.fitToScreen(); await settle()
            let beforeInside = callbacks, previewStart = zoom.scale
            try await deliver(event(.mayBegin, point: inside(), delta: 0), stage: "preview-may-begin")
            try expect(input.owner == .child && callbacks == beforeInside && zoom.mode == .fit,
                "\(capture.kind.rawValue): mayBegin latches a document without leaving Fit or applying zoom")
            let previewBegin = event(.began, point: inside())
            try await deliver(previewBegin, stage: "preview-began-inside", copies: 2)
            let previewAfterBegin = zoom.scale
            try expect(input.owner == .child && previewAfterBegin > previewStart && callbacks == beforeInside + 1
                && state.workspaceZoom.factor == 1 && !state.workspaceZoom.isInteracting,
                "\(capture.kind.rawValue): queued preview input and its duplicate have one document owner")
            try await deliver(event(.changed, point: outside()), stage: "preview-crossed-outside")
            try expect(input.owner == .child && state.workspaceZoom.factor == 1 && !state.workspaceZoom.isInteracting,
                "\(capture.kind.rawValue): leaving a preview cannot turn the same gesture into workspace zoom")
            try await deliver(event(.ended, point: outside(), delta: 0), stage: "preview-ended-outside")
            try expect(input.owner == nil && state.workspaceZoom.factor == 1,
                "\(capture.kind.rawValue): the crossed document gesture releases its child owner")

            let blockedScale = zoom.scale, blockedCallbacks = callbacks
            state.navigationValidationBlocked = true
            try await deliver(event(.began, point: inside()), stage: "blocked-preview-began")
            try expect(zoom.scale == blockedScale && callbacks == blockedCallbacks && state.workspaceZoom.factor == 1
                && input.owner == nil, "\(capture.kind.rawValue): blocked queued input changes neither preview nor workspace")
            state.navigationValidationBlocked = false
            input.cancel()
            try await deliver(event(.began, point: inside(), modifiers: [.control, .command]), stage: "system-control-zoom")
            try expect(zoom.scale == blockedScale && callbacks == blockedCallbacks && state.workspaceZoom.factor == 1
                && input.owner == nil, "\(capture.kind.rawValue): Control/system zoom never becomes an app zoom owner")
            input.cancel()
            let beforePulse = zoom.scale, pulseCallbacks = callbacks
            let pulse = PreviewOwnershipEvent(window: controller.board, point: inside(), phase: [],
                type: .scrollWheel, scrollDelta: 1, flags: .command)
            try await deliver(pulse, stage: "preview-wheel-pulse", copies: 2)
            try expect(zoom.scale > beforePulse && callbacks == pulseCallbacks + 1 && input.owner == nil
                && state.workspaceZoom.factor == 1 && !state.workspaceZoom.isInteracting,
                "\(capture.kind.rawValue): a duplicate phase-less wheel pulse has one preview callback and no stale child owner")
        }
    }

    private static func run() async throws {
        try checkFramePolicy()
        try checkCoupledPointerAnchor()
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-PreviewOwnership-\(UUID())", isDirectory: true)
        let suite = "DaBin.PreviewOwnership.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw NSError(domain: "PreviewZoomOwnershipTests", code: 907) }
        defer { defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Staging"))
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: PreviewOwnershipNotifications()),
            workspaceZoom: WorkspaceZoomSettings(defaults: nil), manualInput: input,
            folderOpener: { _ in false })
        let image = try pixels()
        let first = try await store.importData(png(image), filename: "Fictional-preview-ownership.png")
        let second = try store.capture(text: "Fictional second capture for independent history state.")[0]
        for kind in CaptureKind.allCases {
            let sample = Capture(kind: kind, title: "Fictional eligibility fixture")
            sample.thumbnailRelativePath = "Previews/generated-thumbnail.png"
            let zoom = state.captureZoomState(for: sample)
            let expected = kind == .image || kind == .pdf
            try expect(zoom.isEnabled == expected && kind.supportsPreviewZoom == expected,
                "The original \(kind.rawValue) type determines zoom eligibility even when a generated thumbnail is present")
            if !expected {
                let initialScale = zoom.scale
                zoom.zoomIn()
                zoom.showNative100()
                zoom.zoom(by: 2, isContinuous: true)
                try expect(zoom.mode == .fit && zoom.scale == initialScale && !zoom.canZoomIn && !zoom.canZoomOut,
                    "Blocked preview actions cannot change the scale or mode of a \(kind.rawValue) capture")
            }
        }
        try checkModelAndHistory(state: state, first: first, second: second)
        try await checkLoaderRetry(root: root, pixels: image)
        guard let screen = NSScreen.screens.first else { throw NSError(domain: "PreviewZoomOwnershipTests", code: 908,
            userInfo: [NSLocalizedDescriptionKey: "Native preview controller checks require an active display"]) }
        try await checkController(state: state, input: input, capture: first, defaults: defaults, screen: screen)
        try expect(store.captures.count == 4 && store.trashedCaptures.isEmpty, "All generated captures survive preview, navigation, monitored gesture and retry checks")
        print("PASS: \(checks) preview zoom ownership, native frame, independent history, manual resize, coupling and retry checks")
    }
}
