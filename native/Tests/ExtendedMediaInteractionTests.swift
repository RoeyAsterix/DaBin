import AppKit
import ApplicationServices
import ImageIO
import PDFKit
import QuickLookUI
import SwiftUI

/// Native canvas/state coverage with fictional files, genuine native buttons
/// and mouse events, and scoped synthetic production-handler input. Full OS
/// gesture classification and physical pinch retain an explicit manual gate.
private final class SyntheticCanvasEvent: NSEvent {
    private let eventType: NSEvent.EventType
    private weak var targetWindow: NSWindow?
    private let point: NSPoint
    private let zoomDelta: CGFloat
    private let scrollX: CGFloat
    private let scrollY: CGFloat
    private let precise: Bool
    private let clicks: Int
    private let movementX: CGFloat
    private let movementY: CGFloat
    private let flags: NSEvent.ModifierFlags
    private let eventPhase: NSEvent.Phase
    private let eventMomentum: NSEvent.Phase
    private let eventTimestamp = ProcessInfo.processInfo.systemUptime

    init(type: NSEvent.EventType, window: NSWindow?, location: NSPoint,
         magnification: CGFloat = 0, scrollX: CGFloat = 0, scrollY: CGFloat = 0,
         precise: Bool = false, clickCount: Int = 0, deltaX: CGFloat = 0,
         deltaY: CGFloat = 0, flags: NSEvent.ModifierFlags = [],
         phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) {
        eventType = type
        targetWindow = window
        point = location
        zoomDelta = magnification
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.precise = precise
        clicks = clickCount
        movementX = deltaX
        movementY = deltaY
        self.flags = flags
        eventPhase = phase
        eventMomentum = momentum
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used by this fixture") }
    override var type: NSEvent.EventType { eventType }
    override var window: NSWindow? { targetWindow }
    override var windowNumber: Int { targetWindow?.windowNumber ?? 0 }
    override var timestamp: TimeInterval { eventTimestamp }
    override var phase: NSEvent.Phase { eventPhase }
    override var momentumPhase: NSEvent.Phase { eventMomentum }
    override var locationInWindow: NSPoint { point }
    override var magnification: CGFloat { zoomDelta }
    override var scrollingDeltaX: CGFloat { scrollX }
    override var scrollingDeltaY: CGFloat { scrollY }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var clickCount: Int { clicks }
    override var deltaX: CGFloat { movementX }
    override var deltaY: CGFloat { movementY }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
}

/// Borderless fixture chrome still needs real native key eligibility for PDFKit.
/// The live key/active state is verified separately; neither property is faked.
@MainActor private final class MediaKeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private struct MediaAXNode {
    let object: NSObject

    private func value(_ selectorName: String) -> Any? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }

    var identifier: String? {
        (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String)
    }

    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), value("accessibilityValue"),
         attribute("AXTitle"), attribute("AXDescription"), attribute("AXValue")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }

    var textValue: String {
        (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? ""
    }

    var children: [Any] {
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let children = value(name) as? [Any] { result += children }
        }
        if let children = attribute("AXChildren") as? [Any] { result += children }
        if let view = object as? NSView { result += view.subviews }
        return result
    }

    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
}


/// Independent native TextKit2 geometry oracle. Query only a native viewport
/// line/selected character, without requesting a legacy compatibility manager.
@MainActor private enum NativeReaderGeometry {
    static func range(_ range: NSRange, content: NSTextContentStorage) -> NSTextRange? {
        let start = content.documentRange.location
        guard let a = content.location(start, offsetBy: range.location),
              let b = content.location(start, offsetBy: NSMaxRange(range)) else { return nil }
        return NSTextRange(location: a, end: b)
    }
    static func rect(_ range: NSRange, reader: NSTextView) -> CGRect? {
        guard let manager = reader.textLayoutManager, let content = reader.textContentStorage,
              let nativeRange = self.range(range, content: content) else { return nil }
        manager.ensureLayout(for: nativeRange)
        var result: CGRect?
        manager.enumerateTextSegments(in: nativeRange, type: .standard, options: []) { _, frame, _, _ in
            result = result.map { $0.union(frame) } ?? frame; return true
        }
        return result?.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }
    static func anchor(_ reader: NSTextView, character: Int? = nil) -> (Int, CGFloat)? {
        guard let manager = reader.textLayoutManager, let content = reader.textContentStorage,
              let storage = content.textStorage, storage.length > 0 else { return nil }
        var index = character
        if index == nil {
            let point = CGPoint(x: reader.textContainerOrigin.x,
                                y: max(reader.textContainerOrigin.y, reader.visibleRect.minY))
            let hit = reader.characterIndexForInsertion(at: point)
            guard reader.textLayoutManager === manager, hit != NSNotFound else { return nil }
            index = hit
        }
        guard let index else { return nil }
        let safe = min(max(0, index), storage.length - 1)
        guard let frame = rect(NSRange(location: safe, length: 1), reader: reader) else { return nil }
        return (safe, frame.minY - reader.visibleRect.minY)
    }
}

@MainActor private final class ReaderReuseProbe: NSObject, NSTextStorageDelegate {
    var layouts = 0
    var edits = 0
    private var observations: [NSKeyValueObservation] = []
    func connect(_ manager: NSTextLayoutManager) {
        // Observe the actual engine and its cached viewport fragments. Never
        // replace AppKit's native viewport/rendering delegate to count work.
        observations.append(manager.observe(\.usageBoundsForTextContainer, options: [.old, .new]) { [weak self] _, change in
            if change.oldValue != change.newValue { MainActor.assumeIsolated { self?.layouts += 1 } }
        })
        guard let viewport = manager.textViewportLayoutController.viewportRange else { return }
        _ = manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            if fragment.rangeInElement.location.compare(viewport.endLocation) != .orderedAscending { return false }
            observations.append(fragment.observe(\.state, options: [.old, .new]) { [weak self] _, change in
                if change.oldValue?.rawValue != change.newValue?.rawValue {
                    MainActor.assumeIsolated { self?.layouts += 1 }
                }
            })
            return true
        }
    }
    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        MainActor.assumeIsolated { edits += 1 }
    }
}

@MainActor private final class ReaderReuseContent: ObservableObject {
    @Published var capture = Capture(kind: .text, originalText: "Fictional reader", title: "Fictional reader reuse")
    @Published var text: String
    init(text: String) { self.text = text }
}

@MainActor private struct ReaderReuseHarness: View {
    let store: CaptureStore
    @ObservedObject var content: ReaderReuseContent
    @ObservedObject var zoom: CaptureZoomState
    var body: some View {
        VStack(spacing: 8) {
            CaptureZoomControls(zoom: zoom, contentKind: content.capture.kind)
            ExtendedCaptureCanvas(store: store, capture: content.capture, zoom: zoom, textContentOverride: content.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(8)
    }
}

@main @MainActor
private final class ExtendedMediaInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = ExtendedMediaInteractionTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(Int32(delegate.result))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch {
                result = 1
                fputs("Extended media interaction QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: ExtendedMediaInteractionTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func close(_ lhs: CGFloat, _ rhs: CGFloat, tolerance: CGFloat = 0.02) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private static func settle(_ view: NSView, rounds: Int = 5) async {
        for _ in 0..<rounds {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(45))
        }
    }

    private static func waitUntil(_ view: NSView, _ predicate: () -> Bool) async -> Bool {
        for _ in 0..<40 {
            view.layoutSubtreeIfNeeded()
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return predicate()
    }

    private static func descendants<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var result = view as? T == nil ? [] : [view as! T]
        for child in view.subviews { result += descendants(of: type, in: child) }
        return result
    }

    private static func view(named fragment: String, in root: NSView) -> NSView? {
        if String(describing: type(of: root)).contains(fragment) { return root }
        return root.subviews.lazy.compactMap { view(named: fragment, in: $0) }.first
    }

    private static func nodes(_ view: NSView) -> [MediaAXNode] {
        var seen = Set<ObjectIdentifier>()
        var result: [MediaAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 40, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = MediaAXNode(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    private static func node(_ id: String, in view: NSView) async -> MediaAXNode? {
        for _ in 0..<12 {
            if let match = nodes(view).first(where: { $0.identifier == id }) { return match }
            await settle(view, rounds: 1)
        }
        return nil
    }

    private static func withCanvas(store: CaptureStore, capture: Capture, zoom: CaptureZoomState,
                                   size: CGSize = CGSize(width: 680, height: 520),
                                   resizesWithWindow: Bool = false,
                                   requiresNativeKey: Bool = false,
                                   onOpenOriginal: (() -> Void)? = nil,
                                   body: (NSHostingView<AnyView>, NSWindow) async throws -> Void) async throws {
        let root = AnyView(VStack(spacing: 8) {
            CaptureZoomControls(zoom: zoom, contentKind: capture.kind)
            ExtendedCaptureCanvas(store: store, capture: capture, zoom: zoom, onOpenOriginal: onOpenOriginal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
        .frame(width: resizesWithWindow ? nil : size.width,
               height: resizesWithWindow ? nil : size.height))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: size)
        if resizesWithWindow {
            hosting.sizingOptions = []
            hosting.autoresizingMask = [.width, .height]
        }
        hosting.wantsLayer = true
        let window: NSWindow
        if requiresNativeKey {
            guard let screen = NSScreen.screens.first(where: {
                $0.visibleFrame.width >= size.width + 160 && $0.visibleFrame.height >= size.height + 120
            }) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 118,
                    userInfo: [NSLocalizedDescriptionKey: "Native PDF input requires an attached display that fits its visible fixture and coupled resize"])
            }
            let visible = screen.visibleFrame
            let frame = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                               width: size.width, height: size.height)
            window = MediaKeyWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.title = "DaBin isolated PDF gesture QA"
            window.sharingType = .none
        } else {
            window = NSWindow(contentRect: CGRect(x: -9_000, y: -9_000,
                                                   width: size.width, height: size.height),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        }
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        await settle(hosting)
        // SwiftUI creates several button accessibility proxies only after an
        // accessibility client requests this process's window hierarchy.
        let accessibility = await Task.detached {
            let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success,
                   "The ordered fixture exposes its own native accessibility hierarchy")
        await settle(hosting)
        if requiresNativeKey {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await requireNativeKey(window, context: "Visible PDF fixture")
        }
        try await body(hosting, window)
    }

    private static func requireNativeKey(_ window: NSWindow, context: String) async throws {
        for _ in 0..<200 {
            if NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow === window
                && window.isKeyWindow && window.isVisible { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow === window
            && window.isKeyWindow && window.isVisible && window.canBecomeKey
            && window.screen?.visibleFrame.contains(window.frame) == true,
            "\(context) requires an active app and real visible own-process key window; active=\(NSApp.isActive), key=\(window.isKeyWindow), appKeyMatches=\(NSApp.keyWindow === window), canBecomeKey=\(window.canBecomeKey), visible=\(window.isVisible), frame=\(window.frame)")
    }

    private static func fixture(store: CaptureStore, kind: CaptureKind, filename: String,
                                data: Data, contentType: String) throws -> Capture {
        let id = UUID()
        let relative = "Originals/\(id.uuidString)/\(CaptureClassifier.storageFilename(filename))"
        let capture = Capture(id: id, kind: kind, attachmentRelativePath: relative,
                              originalFilename: filename, contentType: contentType,
                              byteCount: Int64(data.count), title: filename)
        let url = store.root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url)
        return capture
    }

    private static func imageData() throws -> Data {
        let width = 800, height = 500
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 100)
        }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let markers: [(CGColor, CGRect)] = [
            (markerColors[0].cgColor, CGRect(x: 0, y: 0, width: 110, height: 110)),
            (markerColors[1].cgColor, CGRect(x: width - 110, y: 0, width: 110, height: 110)),
            (markerColors[2].cgColor, CGRect(x: 0, y: height - 110, width: 110, height: 110)),
            (markerColors[3].cgColor, CGRect(x: width - 110, y: height - 110, width: 110, height: 110))
        ]
        for (color, rect) in markers { context.setFillColor(color); context.fill(rect) }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: width / 2 - 30, y: height / 2 - 30, width: 60, height: 60))
        guard let image = context.makeImage() else { throw NSError(domain: "ExtendedMediaInteractionTests", code: 101) }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 102)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 103)
        }
        return output as Data
    }

    private static var markerColors: [NSColor] {
        [NSColor(srgbRed: 0.92, green: 0.08, blue: 0.10, alpha: 1),
         NSColor(srgbRed: 0.08, green: 0.76, blue: 0.20, alpha: 1),
         NSColor(srgbRed: 0.08, green: 0.30, blue: 0.92, alpha: 1),
         NSColor(srgbRed: 0.96, green: 0.78, blue: 0.05, alpha: 1)]
    }

    private static func pdfData() throws -> Data {
        let document = PDFDocument()
        for (index, size) in [CGSize(width: 640, height: 900), CGSize(width: 900, height: 640)].enumerated() {
            let image = NSImage(size: size, flipped: false) { bounds in
                NSColor.white.setFill(); bounds.fill()
                let colors = markerColors
                let points = [CGPoint(x: 0, y: 0), CGPoint(x: bounds.width - 72, y: 0),
                              CGPoint(x: 0, y: bounds.height - 72),
                              CGPoint(x: bounds.width - 72, y: bounds.height - 72)]
                for (color, point) in zip(colors, points) {
                    color.setFill(); CGRect(origin: point, size: CGSize(width: 72, height: 72)).fill()
                }
                let label = "MEDIA BOX PAGE \(index + 1)"
                label.draw(at: CGPoint(x: 90, y: bounds.midY),
                           withAttributes: [.font: NSFont.boldSystemFont(ofSize: 32),
                                            .foregroundColor: NSColor.black])
                return true
            }
            guard let page = PDFPage(image: image) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 104)
            }
            page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
            page.setBounds(CGRect(x: 42, y: 54, width: size.width - 84, height: size.height - 108),
                           for: .cropBox)
            document.insert(page, at: document.pageCount)
        }
        guard let data = document.dataRepresentation() else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 105)
        }
        return data
    }

    private static func rtfData() throws -> Data {
        let text = NSAttributedString(string: "LOCAL RTF PREVIEW\n\nSelectable native document text.",
            attributes: [.font: NSFont.systemFont(ofSize: 24),
                         .foregroundColor: NSColor.systemPurple])
        return try text.data(from: NSRange(location: 0, length: text.length),
                             documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    @discardableResult
    private static func render(_ view: NSView, name: String) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 106,
                          userInfo: [NSLocalizedDescriptionKey: "Could not allocate render for \(name)"])
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DABIN_EXTENDED_MEDIA_QA_OUTPUT"]
                            ?? "/private/tmp/dabin-extended-media-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 107)
        }
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        return bitmap
    }

    private static func markerPixelCounts(in bitmap: NSBitmapImageRep) throws -> [Int] {
        guard let image = bitmap.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 115,
                          userInfo: [NSLocalizedDescriptionKey: "The evidence render has no CGImage"])
        }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 116,
                          userInfo: [NSLocalizedDescriptionKey: "Could not normalize the render to 8-bit sRGB"])
        }
        let expected: [(Int, Int, Int)] = markerColors.map { color in
            let converted = color.usingColorSpace(.sRGB) ?? color
            return (Int((converted.redComponent * 255).rounded()),
                    Int((converted.greenComponent * 255).rounded()),
                    Int((converted.blueComponent * 255).rounded()))
        }
        var counts = [Int](repeating: 0, count: expected.count)
        for offset in stride(from: 0, to: pixels.count, by: 4) where pixels[offset + 3] > 220 {
            let red = Int(pixels[offset])
            let green = Int(pixels[offset + 1])
            let blue = Int(pixels[offset + 2])
            var nearest = -1
            var nearestDistance = Int.max
            for (index, target) in expected.enumerated() {
                let dr = red - target.0
                let dg = green - target.1
                let db = blue - target.2
                let distance = dr * dr + dg * dg + db * db
                if distance < nearestDistance { nearest = index; nearestDistance = distance }
            }
            // Marker interiors are exact. This tolerance includes only their
            // antialiased boundary, not similarly colored application chrome.
            if nearestDistance <= 32 * 32 { counts[nearest] += 1 }
        }
        return counts
    }

    private static func centerInWindow(_ view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    private static func checkImage(store: CaptureStore, capture: Capture) async throws {
        let settings = WorkspaceZoomSettings(defaults: nil)
        let zoom = CaptureZoomState(settings: settings)
        try await withCanvas(store: store, capture: capture, zoom: zoom) { hosting, window in
            let imageLoaded = await waitUntil(hosting) {
                close(zoom.contentSize.width, 800, tolerance: 0.5) &&
                    close(zoom.contentSize.height, 500, tolerance: 0.5) &&
                    nodes(hosting).contains { $0.identifier == "capture-extended-image" }
            }
            try expect(imageLoaded,
                "The image canvas displays decoded pixels in the complete 800 by 500 original extent")
            let expectedFit = min(zoom.viewportSize.width / 800, zoom.viewportSize.height / 500)
            try expect(zoom.mode == .fit && close(zoom.scale, expectedFit),
                       "Fit uses the complete original extent")
            try expect(zoom.scaledContentSize.width <= zoom.viewportSize.width + 1 &&
                       zoom.scaledContentSize.height <= zoom.viewportSize.height + 1,
                       "Fit never crops either image axis")
            let fit = try render(hosting, name: "image-fit-complete")
            let markerCounts = try markerPixelCounts(in: fit)
            try expect(markerCounts.allSatisfy { $0 > 500 },
                       "Fit render retains a substantial area from every colored corner marker: \(markerCounts)")
            let smallestMarker = markerCounts.min() ?? 0
            let largestMarker = markerCounts.max() ?? 0
            try expect(smallestMarker > 0 && CGFloat(largestMarker) / CGFloat(smallestMarker) <= 1.10,
                       "Fit renders all four equal corner markers without clipping an edge: \(markerCounts)")

            guard let interaction = descendants(of: CaptureZoomInteractionView.self, in: hosting).first else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 108,
                              userInfo: [NSLocalizedDescriptionKey: "Missing image interaction surface"])
            }
            let center = centerInWindow(interaction)
            sendMagnify(window: window, location: center, magnification: 0) {
                interaction.magnify(with: $0)
            }
            try expect(zoom.mode == .fit && close(zoom.scale, expectedFit),
                       "The mounted image handler keeps Fit through a zero-only pinch")
            let reversiblePinch: [(NSEvent.Phase, CGFloat)] = [(.began, 0.1), (.changed, 0.2), (.ended, -0.3)]
            for (phase, delta) in reversiblePinch {
                interaction.magnify(with: SyntheticCanvasEvent(type: .magnify, window: window,
                    location: center, magnification: delta, phase: phase))
            }
            try expect(close(zoom.scale, expectedFit), "The mounted image handler reverses a complete pinch without scale drift")
            zoom.fitToScreen()
            let wheel = SyntheticCanvasEvent(type: .scrollWheel, window: window, location: center,
                                             scrollY: 2, precise: false)
            let beforeWheel = zoom.scale
            interaction.scrollWheel(with: wheel)
            try expect(zoom.scale > beforeWheel && zoom.mode == .custom,
                       "A native mouse wheel event zooms the image")
            let beforePinch = zoom.scale
            sendMagnify(window: window, location: center, magnification: 0.2) {
                interaction.magnify(with: $0)
            }
            try expect(zoom.scale > beforePinch, "A native magnify event zooms around the pointer")

            interaction.mouseDown(with: SyntheticCanvasEvent(type: .leftMouseDown, window: window,
                location: center, clickCount: 2))
            try expect(zoom.mode == .fit, "Double-click returns a custom image view to Fit")
            interaction.mouseDown(with: SyntheticCanvasEvent(type: .leftMouseDown, window: window,
                location: center, clickCount: 2))
            try expect(zoom.mode == .native100 && close(zoom.scale, 1),
                       "A second double-click shows the original at 100 percent")
            try expect(zoom.canPan, "The complete original can pan at 100 percent when larger than the viewport")
            interaction.mouseDown(with: SyntheticCanvasEvent(type: .leftMouseDown, window: window,
                location: center, clickCount: 1))
            interaction.mouseDragged(with: SyntheticCanvasEvent(type: .leftMouseDragged, window: window,
                location: NSPoint(x: center.x + 44, y: center.y + 28), deltaX: 44, deltaY: 28))
            interaction.mouseUp(with: SyntheticCanvasEvent(type: .leftMouseUp, window: window,
                location: NSPoint(x: center.x + 44, y: center.y + 28)))
            try expect(abs(zoom.pan.width) > 1 || abs(zoom.pan.height) > 1,
                       "A native mouse drag pans the 100 percent image")
            _ = try render(hosting, name: "image-native-100-panned")
            settings.isZoomEnabled = false
            let lockedScale = zoom.scale, lockedMode = zoom.mode
            var disabledCallbacks = 0
            zoom.onUserZoom = { _ in disabledCallbacks += 1 }
            sendMagnify(window: window, location: center, magnification: 0.3) { interaction.magnify(with: $0) }
            interaction.scrollWheel(with: SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: center, scrollY: 4, flags: .command))
            interaction.mouseDown(with: SyntheticCanvasEvent(type: .leftMouseDown, window: window,
                location: center, clickCount: 2))
            try expect(zoom.scale == lockedScale && zoom.mode == lockedMode && disabledCallbacks == 0,
                "Disabled image pinch, modified wheel and double click preserve scale without resize callbacks")
            // The preceding drag may already reach the negative pan boundary.
            // Start centrally so the wheel has real room to move in its direction.
            zoom.setPan(.zero)
            try expect(zoom.scaledContentSize.height > zoom.viewportSize.height + 1,
                "The disabled-wheel fixture has actual vertical scrolling room")
            let previousPan = zoom.pan
            interaction.scrollWheel(with: SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: center, scrollY: -12, precise: false))
            try expect(zoom.pan != previousPan && zoom.pan.height < 0 && zoom.scale == lockedScale,
                "An ordinary mouse wheel pans the locked image instead of being swallowed as zoom")
            guard let fitControl = await node("capture-zoom-fit", in: hosting) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 141)
            }
            try expect(fitControl.press() && zoom.mode == .fit,
                "The native Fit control remains usable with image zoom disabled")
            zoom.onUserZoom = nil
            settings.isZoomEnabled = true
            sendMagnify(window: window, location: center, magnification: 0.2) { interaction.magnify(with: $0) }
            try expect(zoom.mode == .custom, "Reenabled image magnification accepts a fresh gesture")
        }
    }

    /// Exercise PDFKit's authored page drawing independently of its layer-backed
    /// screen composite. This proves the source/page renderer contains all four
    /// corner markers and title ink; it cannot qualify a live window screenshot.
    private static func checkAuthoredPDFPixels(_ page: PDFPage, name: String) throws {
        let box = page.bounds(for: .mediaBox)
        let width = Int(ceil(box.width)), height = Int(ceil(box.height))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let image = pixels.withUnsafeMutableBytes { bytes -> CGImage? in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: context)
            return context.makeImage()
        }
        guard let image else { throw NSError(domain: "ExtendedMediaInteractionTests", code: 142) }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let counts = try markerPixelCounts(in: bitmap)
        try expect(counts.allSatisfy { $0 > 4_000 }
            && Double(counts.max() ?? 0) / Double(max(1, counts.min() ?? 0)) <= 1.10,
            "Authored PDF page drawing retains all four complete equal corner markers: \(counts); not a screen-composite assertion")
        let titleInk = stride(from: 0, to: pixels.count, by: 4).filter {
            pixels[$0 + 3] > 220 && pixels[$0] < 40 && pixels[$0 + 1] < 40 && pixels[$0 + 2] < 40
        }.count
        try expect(titleInk > 200,
            "Authored PDF title has actual dark ink in PDFKit's page draw (\(titleInk) pixels); not text metadata alone")
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DABIN_EXTENDED_MEDIA_QA_OUTPUT"]
            ?? "/private/tmp/dabin-extended-media-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 143)
        }
        try png.write(to: output.appendingPathComponent(name + "-authored-page-draw.png"), options: .atomic)
    }

    private static func checkPDFInitialGeometry(store: CaptureStore, capture: Capture) async throws {
        for size in [CGSize(width: 380, height: 430), CGSize(width: 1_200, height: 760)] {
            let zoom = CaptureZoomState(settings: WorkspaceZoomSettings(defaults: nil))
            try await withCanvas(store: store, capture: capture, zoom: zoom, size: size) { hosting, _ in
                let loaded = await waitUntil(hosting) {
                    descendants(of: PDFView.self, in: hosting).first?.document?.pageCount == 2
                }
                guard loaded, let pdf = descendants(of: PDFView.self, in: hosting).first,
                      let document = pdf.document, let first = document.page(at: 0) else {
                    throw NSError(domain: "ExtendedMediaInteractionTests", code: 144)
                }
                let pageRect = pdf.convert(first.bounds(for: .mediaBox), from: first)
                try expect(pdf.autoScales && zoom.mode == .fit && pdf.currentPage === first
                    && pdf.bounds.width > 0 && pdf.bounds.height > 0
                    && pageRect.width > 10 && pageRect.height > 10
                    && pdf.bounds.insetBy(dx: -1, dy: -1).contains(pageRect),
                    "Initial PDF Fit keeps its complete authored media box inside the actual \(Int(size.width))pt viewport: \(pageRect); geometry only")
                try checkAuthoredPDFPixels(first, name: "pdf-\(Int(size.width))-initial-fit")
                _ = try render(hosting, name: "pdf-\(Int(size.width))-initial-fit-cache-unqualified")
            }
        }
        print("UNVERIFIED VISUAL GATE: PDF page-draw pixels and fitted viewport geometry do not prove PDFKit's live layer-backed window composite; cache-display snapshots are retained separately")
    }

    private static func checkPDF(store: CaptureStore, capture: Capture) async throws {
        let settings = WorkspaceZoomSettings(defaults: nil)
        let zoom = CaptureZoomState(settings: settings)
        try await withCanvas(store: store, capture: capture, zoom: zoom,
                             resizesWithWindow: true, requiresNativeKey: true) { hosting, window in
            let pdfLoaded = await waitUntil(hosting) {
                zoom.pdfPageCount == 2 && descendants(of: PDFView.self, in: hosting).first?.document?.pageCount == 2
            }
            try expect(pdfLoaded,
                "The native PDF canvas loads both pages")
            guard let pdf = descendants(of: PDFView.self, in: hosting).first,
                  let document = pdf.document, let first = document.page(at: 0) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 109)
            }
            try expect(pdf.displayBox == .mediaBox, "PDFKit displays the complete media box")
            try expect(first.bounds(for: .mediaBox) != first.bounds(for: .cropBox),
                       "The fixture proves media-box rendering is distinct from the crop box")
            try expect(close(first.bounds(for: .mediaBox).width, 640, tolerance: 1) &&
                       close(first.bounds(for: .mediaBox).height, 900, tolerance: 1),
                       "The first complete PDF page keeps its authored extent")
            try expect(pdf.autoScales && zoom.mode == .fit, "PDF starts in native Fit mode")
            sendMagnify(window: window, location: centerInWindow(pdf), magnification: 0) {
                pdf.magnify(with: $0)
            }
            try expect(pdf.autoScales && zoom.mode == .fit,
                       "Zero-only native PDF magnification leaves automatic fitting enabled")
            _ = try render(hosting, name: "pdf-page-1-media-box-fit")

            zoom.nextPDFPage()
            await settle(hosting)
            try expect(zoom.pdfPage == 1 && pdf.currentPage === document.page(at: 1),
                       "PDF page navigation keeps state and PDFKit on page two")
            try expect(close(zoom.contentSize.width, 900, tolerance: 1) &&
                       close(zoom.contentSize.height, 640, tolerance: 1),
                       "Page two Fit geometry uses its landscape media box")
            let beforeZoom = pdf.scaleFactor
            guard let zoomIn = await node("capture-zoom-in", in: hosting) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 114,
                              userInfo: [NSLocalizedDescriptionKey: "Missing PDF zoom control"])
            }
            var toolbarCallbacks = 0
            zoom.onUserZoom = { _ in toolbarCallbacks += 1 }
            try expect(zoomIn.press(), "The PDF zoom control is a native actionable button")
            await settle(hosting, rounds: 2)
            zoom.onUserZoom = nil
            try expect(toolbarCallbacks == 1,
                "Applying toolbar zoom to native PDFKit does not feed back a second user callback")
            try expect(!pdf.autoScales && pdf.scaleFactor > beforeZoom && zoom.mode == .custom,
                       "Native PDF zoom leaves Fit and increases the rendered page scale")
            try expect(close(zoom.scale, pdf.scaleFactor, tolerance: 0.03),
                       "The durable zoom state follows PDFKit magnification")
            _ = try render(hosting, name: "pdf-page-2-native-zoom")

            // Use a scrollable page in both dimensions so the requested point
            // can remain fixed without hitting the native scroll limits.
            zoom.showNative100()
            await settle(hosting)
            try expect(zoom.mode == .native100 && close(pdf.scaleFactor, 1),
                "Model-driven native 100 percent remains native100 instead of feeding back as custom zoom")
            zoom.zoom(by: 2)
            await settle(hosting)
            @MainActor func pagePoint(at screenPoint: CGPoint, on page: PDFPage) -> CGPoint {
                pdf.convert(pdf.convert(window.convertPoint(fromScreen: screenPoint), from: nil), to: page)
            }
            @MainActor func anchor() throws -> (PDFPage, CGPoint, CGPoint) {
                let local = CGPoint(x: pdf.bounds.width * 0.67, y: pdf.bounds.height * 0.38)
                guard let page = pdf.page(for: local, nearest: false) else {
                    throw NSError(domain: "ExtendedMediaInteractionTests", code: 117,
                                  userInfo: [NSLocalizedDescriptionKey: "Noncentral PDF anchor must land on its actual page"])
                }
                let screen = window.convertPoint(toScreen: pdf.convert(local, to: nil))
                return (page, pdf.convert(local, to: page), screen)
            }
            @MainActor func expectAnchor(_ target: (PDFPage, CGPoint, CGPoint), message: String) throws {
                let after = pagePoint(at: target.2, on: target.0)
                try expect(close(after.x, target.1.x, tolerance: 1.5)
                    && close(after.y, target.1.y, tolerance: 1.5),
                    "\(message): before=\(target.1), after=\(after)")
            }
            let wheelAnchor = try anchor()
            let wheelScale = zoom.scale
            try sendPassivePolicy(SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: window.convertPoint(fromScreen: wheelAnchor.2), scrollY: 2, precise: false), in: hosting)
            await settle(hosting)
            try expect(zoom.scale > wheelScale && zoom.pdfPage == 1,
                       "The production PDF wheel handler has one zoom owner and preserves its current page")
            try expectAnchor(wheelAnchor, message: "Off-center PDF wheel zoom keeps the same page point under the pointer")

            let coupledAnchor = try anchor()
            let beforeFrame = window.frame
            let beforeViewport = pdf.bounds.size
            var resizeRequests = 0
            zoom.onUserZoom = { change in
                guard !change.isFit else { return }
                resizeRequests += 1
                window.setFrame(NSRect(x: beforeFrame.minX - 25, y: beforeFrame.minY - 35,
                    width: beforeFrame.width + 80, height: beforeFrame.height + 60), display: true)
            }
            try sendPassivePolicy(SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: window.convertPoint(fromScreen: coupledAnchor.2), scrollY: 2, precise: false), in: hosting)
            await settle(hosting)
            zoom.onUserZoom = nil
            try expect(resizeRequests == 1 && window.frame != beforeFrame
                && pdf.bounds.width > beforeViewport.width && pdf.bounds.height > beforeViewport.height,
                "One PDF wheel zoom request resizes and moves the responsive fixture viewport")
            try expectAnchor(coupledAnchor, message: "Coupled PDF wheel zoom preserves its page point through window movement and resize")

            // PDFView inherits magnify(with:) from NSResponder on this host;
            // a bare synthetic event sent directly to that parent is not a
            // valid test of PDFKit's internal native gesture recipient. Test
            // its public zoom action independently of the app's wheel adapter.
            try await requireNativeKey(window, context: "Native PDFKit zoom command")
            let commandCenter = CGPoint(x: pdf.bounds.midX, y: pdf.bounds.midY)
            guard let commandPage = pdf.page(for: commandCenter, nearest: false) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 119,
                    userInfo: [NSLocalizedDescriptionKey: "Native PDF command center must land on its actual page"])
            }
            let commandAnchor = (commandPage, pdf.convert(commandCenter, to: commandPage),
                window.convertPoint(toScreen: pdf.convert(commandCenter, to: nil)))
            let beforeCommand = pdf.scaleFactor
            let commandFrame = window.frame
            let commandViewport = pdf.bounds.size
            var commandCallbacks = 0
            zoom.onUserZoom = { change in
                guard !change.isFit else { return }
                commandCallbacks += 1
                window.setFrame(NSRect(x: commandFrame.minX - 15, y: commandFrame.minY - 20,
                    width: commandFrame.width + 40, height: commandFrame.height + 30), display: true)
            }
            defer { zoom.onUserZoom = nil }
            try expect(zoom.mode == .custom && !pdf.autoScales && pdf.canZoomIn,
                "Native PDFKit command starts eligible in custom mode")
            pdf.zoomIn(nil)
            try expect(pdf.scaleFactor > beforeCommand && commandCallbacks == 1
                && close(pdf.scaleFactor, zoom.scale, tolerance: 0.03),
                "Native PDFKit zoomIn synchronously updates shared scale with exactly one owner callback")
            await settle(hosting)
            zoom.onUserZoom = nil
            try expect(commandCallbacks == 1 && pdf.scaleFactor > beforeCommand
                && close(pdf.scaleFactor, zoom.scale, tolerance: 0.03)
                && zoom.mode == .custom && zoom.pdfPage == 1 && pdf.currentPage === commandPage,
                "Native PDFKit command retains one callback, shared scale and current page after settling")
            try expect(window.frame != commandFrame && pdf.bounds.width > commandViewport.width
                && pdf.bounds.height > commandViewport.height,
                "Native PDFKit command couples to one responsive window and viewport resize")
            try expectAnchor(commandAnchor,
                message: "Coupled native PDFKit command preserves its center page point through window movement and resize")
            var fitCallbacks = 0
            zoom.onUserZoom = { _ in fitCallbacks += 1 }
            zoom.fitToScreen()
            await settle(hosting)
            zoom.onUserZoom = nil
            try expect(fitCallbacks == 1 && zoom.mode == .fit && pdf.autoScales
                && close(zoom.scale, pdf.scaleFactor, tolerance: 0.03) && zoom.pdfPage == 1,
                "Native fitted-scale observation keeps Fit and the current page without an extra user callback")
            zoom.showNative100(); await settle(hosting)
            settings.isZoomEnabled = false
            let lockedScale = pdf.scaleFactor
            var lockedCallbacks = 0
            zoom.onUserZoom = { _ in lockedCallbacks += 1 }
            pdf.zoomIn(nil); pdf.zoomOut(nil)
            sendMagnify(window: window, location: centerInWindow(pdf), magnification: 0.3) { pdf.magnify(with: $0) }
            try sendPassivePolicy(SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: centerInWindow(pdf), scrollY: 3, flags: .command), in: hosting)
            // Simulate PDFKit's internal responder changing scale without the
            // public zoom actions; its real notification must restore the lock.
            pdf.scaleFactor = lockedScale * 1.2
            await settle(hosting)
            try expect(close(pdf.scaleFactor, lockedScale) && close(zoom.scale, lockedScale)
                && !pdf.canZoomIn && !pdf.canZoomOut && lockedCallbacks == 0,
                "Disabled native PDF commands, gesture and internal scale notifications cannot magnify or expand the window")
            let ordinaryWheel = SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: centerInWindow(pdf), scrollY: -3, precise: false)
            try expect((pdf as? ExtendedNativePDFView)?.handleZoomWheel(ordinaryWheel) == false,
                "Disabled PDF zoom leaves ordinary mouse-wheel scrolling to PDFKit")
            zoom.previousPDFPage(); zoom.fitToScreen(); await settle(hosting)
            try expect(zoom.pdfPage == 0 && pdf.currentPage === first && pdf.autoScales && zoom.mode == .fit,
                "PDF pages and Fit remain available while magnification is disabled")
            zoom.onUserZoom = nil
            settings.isZoomEnabled = true
            pdf.zoomIn(nil); await settle(hosting)
            try expect(zoom.mode == .custom && !pdf.autoScales,
                "Native PDF zoom works again after reenabling the master setting")
            print("UNVERIFIED MANUAL GATE: physical off-center PDF trackpad pinch, with window coupling off/on, must retain the page point and one native owner; public-command and wheel checks do not satisfy this gate")
        }
    }

    /// Invoke the same mounted callbacks used by the production local monitors.
    /// Bare NSEvent subclasses must not enter NSApplication's private gesture
    /// classifier. This qualifies handler policy, not OS gesture delivery.
    private static func sendPassivePolicy(_ event: NSEvent, in host: NSView) throws {
        guard let window = host.window, event.window === window,
              event.windowNumber == window.windowNumber, window.isVisible,
              event.type == .scrollWheel || event.type == .magnify else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 140,
                userInfo: [NSLocalizedDescriptionKey: "Passive policy fixture requires its visible owned window and a zoom event"])
        }
        func contains(_ view: NSView) -> Bool {
            view.window === window && !view.isHiddenOrHasHiddenAncestor
                && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        }
        let passives = descendants(of: CaptureZoomPassiveInputView.self, in: host).filter { contains($0) }
        let pdfs = descendants(of: ExtendedNativePDFView.self, in: host).filter { contains($0) }
        try expect(passives.count == 1 && pdfs.count <= 1,
            "The zoom fixture targets exactly one mounted passive monitor and at most one real PDF monitor")
        // PDF includes a passive surface with zoom handling disabled. Its
        // unchanged handler forwards to the existing PDF wheel callback.
        var forwarded = passives[0].handle(event)
        if let remaining = forwarded, let pdf = pdfs.first {
            forwarded = pdf.handleZoomWheel(remaining) ? nil : remaining
        }
        try expect(forwarded == nil,
            "The exact mounted production monitor consumes this zoom input once; no direct model or native-dispatch fallback")
    }

    /// Scoped handler sequences retain beginning/change/release semantics.
    /// Synthetic phases do not certify AppKit's hardware gesture classifier.
    private static func sendMagnify(window: NSWindow, location: NSPoint, magnification: CGFloat,
                                    deliver: (NSEvent) throws -> Void) rethrows {
        let phases: [(NSEvent.Phase, CGFloat)] = [(.began, 0), (.changed, magnification), (.ended, 0)]
        for (phase, delta) in phases {
            try deliver(SyntheticCanvasEvent(type: .magnify, window: window, location: location,
                                         magnification: delta, phase: phase))
        }
    }

    /// A stationary screen pointer acquires new window coordinates when the
    /// coupled native callback moves the fixture between gesture phases.
    private static func sendMagnifyAtScreenPoint(window: NSWindow, screenPoint: NSPoint,
                                                magnification: CGFloat, deliver: (NSEvent) -> Void) {
        let phases: [(NSEvent.Phase, CGFloat)] = [(.began, 0), (.changed, magnification), (.ended, 0)]
        for (phase, delta) in phases {
            deliver(SyntheticCanvasEvent(type: .magnify, window: window,
                location: window.convertPoint(fromScreen: screenPoint), magnification: delta, phase: phase))
        }
    }

    private static func checkFailedVideo(store: CaptureStore) async throws {
        let original = Data("Fictional corrupt local movie: no playable media is present.".utf8)
        let capture = try fixture(store: store, kind: .video, filename: "fictional-corrupt.mov",
            data: original, contentType: "video/quicktime")
        let zoom = CaptureZoomState()
        var opens = 0
        try await withCanvas(store: store, capture: capture, zoom: zoom, onOpenOriginal: { opens += 1 }) { hosting, _ in
            @MainActor func failureArrives() async -> Bool {
                for _ in 0..<100 {
                    hosting.layoutSubtreeIfNeeded()
                    let current = nodes(hosting)
                    if current.contains(where: { $0.label == "This video could not be played." })
                        && current.contains(where: { $0.identifier == "capture-preview-retry" })
                        && current.contains(where: { $0.identifier == "capture-preview-open-original" }) {
                        return true
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return false
            }
            let failed = await failureArrives()
            try expect(failed && nodes(hosting).contains { $0.label.contains("This video could not be played") },
                "An actual corrupt local AVPlayerItem ends loading with a truthful video failure")
            guard let retry = await node("capture-preview-retry", in: hosting),
                  await node("capture-preview-open-original", in: hosting) != nil else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 118,
                    userInfo: [NSLocalizedDescriptionKey: "A failed video must retain Retry and explicit Open actions"])
            }
            zoom.zoom(by: 1.25)
            let scale = zoom.scale, pan = zoom.pan
            try expect(retry.press(), "Video Retry exposes its real native action")
            await settle(hosting, rounds: 2)
            let retryFailed = await failureArrives()
            try expect(retryFailed && zoom.scale == scale && zoom.pan == pan && opens == 0,
                "Retry rechecks the failed item without resetting preview state or opening externally")
            let currentOpen = await node("capture-preview-open-original", in: hosting)
            let opened = currentOpen?.press()
            await settle(hosting, rounds: 1)
            try expect(opened == true && opens == 1,
                "Only the explicit failed-video Open action invokes its injected local opener once")
            let retainedBytes = try Data(contentsOf: store.managedURL(for: capture)!)
            try expect(retainedBytes == original,
                "Video failure, retry and explicit opening preserve the original bytes")
        }
        try FileManager.default.removeItem(at: store.managedURL(for: capture)!)
        try await withCanvas(store: store, capture: capture, zoom: CaptureZoomState(), onOpenOriginal: { opens += 1 }) { hosting, _ in
            try expect(nodes(hosting).contains { $0.label.contains("The saved file is unavailable") },
                "A missing video ends with the managed-file failure instead of a blank player")
            let open = await node("capture-preview-open-original", in: hosting)
            let opened = open?.press()
            await settle(hosting, rounds: 1)
            try expect(opened == true && opens == 2,
                "A missing video's explicit Open action remains available without an implicit external launch")
        }
    }

    private static func checkText(store: CaptureStore) async throws {
        let sentinel = "VECTOR TEXT TAIL 9173"
        let text = (["Native vector text remains selectable and reflows while zooming."] +
                    Array(repeating: "A complete line with שלום and 日本語.", count: 22) + [sentinel])
            .joined(separator: "\n")
        let capture = Capture(kind: .text, originalText: text, title: "Native text fixture")
        let zoom = CaptureZoomState()
        try await withCanvas(store: store, capture: capture, zoom: zoom) { hosting, window in
            let textLoaded = await waitUntil(hosting) { zoom.isTextContent && zoom.viewportSize.width > 0 }
            try expect(textLoaded,
                       "Text canvas identifies native textual content")
            try expect(nodes(hosting).contains { $0.identifier == "capture-extended-text" ||
                $0.label.contains("Capture text") }, "The native text surface is accessible")
            guard let passive = view(named: "CaptureZoomPassiveInputView", in: hosting) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 110,
                              userInfo: [NSLocalizedDescriptionKey: "Missing text input monitor surface"])
            }
            let center = centerInWindow(passive)
            let beforeWheel = zoom.scale
            try sendPassivePolicy(SyntheticCanvasEvent(type: .scrollWheel, window: window, location: center,
                                             scrollY: 2, precise: false), in: hosting)
            await settle(hosting, rounds: 1)
            try expect(zoom.scale > beforeWheel && zoom.mode == .custom,
                       "The mounted text monitor wheel policy zooms reflowed text")
            let beforePinch = zoom.scale
            try sendMagnify(window: window, location: center, magnification: 0.15) {
                try sendPassivePolicy($0, in: hosting)
            }
            await settle(hosting, rounds: 1)
            try expect(zoom.scale > beforePinch, "The mounted text monitor pinch policy zooms text without a screenshot")
            let beforeSelectionScale = zoom.scale
            let clickTime = ProcessInfo.processInfo.systemUptime
            guard let doubleClick = NSEvent.mouseEvent(with: .leftMouseDown, location: center,
                modifierFlags: [], timestamp: clickTime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 91,
                clickCount: 2, pressure: 1),
                  let mouseUp = NSEvent.mouseEvent(with: .leftMouseUp, location: center,
                modifierFlags: [], timestamp: clickTime + 0.02,
                windowNumber: window.windowNumber, context: nil, eventNumber: 92,
                clickCount: 2, pressure: 0) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 113)
            }
            // NSTextView enters a native tracking loop for the forwarded
            // double-click. Queue its matching release before dispatching the
            // down event so that loop cannot block the fixture run.
            NSApplication.shared.postEvent(mouseUp, atStart: true)
            // This event is factory-created and natively backed. Keep the real
            // application/native text selection path, independent of policy fixtures.
            NSApplication.shared.sendEvent(doubleClick)
            if let remaining = NSApplication.shared.nextEvent(matching: .leftMouseUp, until: Date(),
                                                               inMode: .default, dequeue: true) {
                try expect(remaining.windowNumber == window.windowNumber,
                           "The text double-click release belongs to its fixture window")
                window.sendEvent(remaining)
            }
            await settle(hosting, rounds: 1)
            try expect(zoom.mode == .custom && close(zoom.scale, beforeSelectionScale),
                       "Native text double-click selection keeps the preview zoom unchanged")
            try expect(descendants(of: NSTextView.self, in: hosting).contains { $0.selectedRange().length > 0 },
                       "The forwarded double-click selects native text rather than triggering another zoom action")

            guard let largerText = await node("capture-zoom-in", in: hosting) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 111,
                              userInfo: [NSLocalizedDescriptionKey: "Missing visible text zoom control"])
            }
            let beforeFont = zoom.textFontSize * zoom.scale
            try expect(largerText.press(), "The compact native zoom-in control is actionable for text")
            await settle(hosting, rounds: 1)
            try expect(zoom.textFontSize * zoom.scale > beforeFont,
                       "Text zoom changes native font metrics independently of image pixels")
            try expect(descendants(of: NSTextView.self, in: hosting).contains { $0.string.contains(sentinel) && $0.isSelectable },
                       "The complete capture is a native selectable text reader")
            try expect(nodes(hosting).contains {
                $0.identifier == "capture-preview-text-body" &&
                    $0.textValue.contains(sentinel)
            },
                       "The complete text remains represented in the native accessibility tree")
            _ = try render(hosting, name: "text-native-font-and-zoom")
        }
    }


    private static func checkExactTextSourceComparisons() throws {
        let large = String(repeating: "Fictional exact-byte comparison — אבג 😀\n", count: 2_000)
        let shared = large
        let separate = String(decoding: Array(large.utf8), as: UTF8.self)
        func sharesStorage(_ left: String, _ right: String) -> Bool? {
            left.utf8.withContiguousStorageIfAvailable { leftBytes in
                right.utf8.withContiguousStorageIfAvailable { rightBytes in
                    leftBytes.baseAddress == rightBytes.baseAddress
                }
            } ?? nil
        }
        try expect(sharesStorage(large, shared) == true,
                   "The unchanged large-string fixture really shares contiguous storage")
        try expect(sharesStorage(large, separate) == false,
                   "The independently decoded large-string fixture has distinct contiguous storage")
        let composed = "Caf\u{00E9}", decomposed = "Cafe\u{0301}"
        let reorderedA = "a\u{0301}\u{0323}", reorderedB = "a\u{0323}\u{0301}"
        try expect(composed == decomposed && reorderedA == reorderedB
            && reorderedA.utf8.count == reorderedB.utf8.count,
                   "Canonical-equality fixtures include distinct bytes of equal UTF-8 length")
        let cases: [(String, String, String, Bool)] = [
            ("empty", "", "", true),
            ("one empty", "", "x", false),
            ("shared large source", large, shared, true),
            ("distinct equal large source", large, separate, true),
            ("same-size tail replacement", large + "A", large + "B", false),
            ("equal prefix with different length", large, large + "A", false),
            ("embedded NUL equality", "before\0after", "before\0after", true),
            ("embedded NUL suffix change", "before\0afterA", "before\0afterB", false),
            ("Unicode source", "שלום café 👩🏽‍💻 مرحبا", "שלום café 👩🏽‍💻 مرحبا", true),
            ("Unicode source replacement", "שלום café 👩🏽‍💻 مرحبا", "שלום café 👨🏽‍💻 مرحبا", false),
            ("NFC and NFD", composed, decomposed, false),
            ("same-size reordered combining marks", reorderedA, reorderedB, false)
        ]
        for (label, left, right, expected) in cases {
            try expect(CaptureTextSource.hasSameBytes(left, right) == expected
                && CaptureTextSource.hasSameBytes(right, left) == expected,
                       "Exact byte helper preserves \(label) in both directions")
            try expect((CaptureTextSource(left) == CaptureTextSource(right)) == expected
                && (CaptureTextSource(right) == CaptureTextSource(left)) == expected,
                       "SwiftUI source equality preserves \(label) in both directions")
        }

        // NSString bridging is not proof of unavailable storage: ask the
        // actual String view before claiming coverage of either fallback arm.
        let cocoaText = String(repeating: "FICTIONAL UTF-16 — \u{1F642} אבג Cafe\u{0301}\u{0323}\0 tail\n", count: 80)
        let cocoaReordered = String(repeating: "FICTIONAL UTF-16 — \u{1F642} אבג Cafe\u{0323}\u{0301}\0 tail\n", count: 80)
        try expect(cocoaText == cocoaReordered && cocoaText.utf8.count == cocoaReordered.utf8.count,
                   "Cocoa fallback fixtures include canonical equivalence with distinct equal-length bytes")
        let utf16 = Array(cocoaText.utf16)
        let fromCharacters = utf16.withUnsafeBufferPointer {
            NSString(characters: $0.baseAddress!, length: $0.count)
        }
        let fromData = NSString(data: cocoaText.data(using: .utf16LittleEndian)!,
                                encoding: String.Encoding.utf16LittleEndian.rawValue)!
        let cocoaStrings: [NSString] = [fromCharacters, fromData, NSMutableString(string: cocoaText)]
        var unavailableCount = 0
        for (index, cocoa) in cocoaStrings.enumerated() {
            let bridged = cocoa as String
            let available = bridged.utf8.withContiguousStorageIfAvailable { _ in true } ?? false
            if !available { unavailableCount += 1 }
            try expect(CaptureTextSource.hasSameBytes(bridged, cocoaText)
                && CaptureTextSource.hasSameBytes(cocoaText, bridged)
                && CaptureTextSource.hasSameBytes(bridged, bridged),
                       "Cocoa source \(index) retains equal exact bytes in both directions")
            try expect(!CaptureTextSource.hasSameBytes(bridged, cocoaText + "changed")
                && !CaptureTextSource.hasSameBytes(cocoaText + "changed", bridged)
                && !CaptureTextSource.hasSameBytes(bridged, "")
                && !CaptureTextSource.hasSameBytes("", bridged),
                       "Cocoa source \(index) rejects changed suffixes and empty sources")
            try expect(!CaptureTextSource.hasSameBytes(bridged, cocoaReordered)
                && !CaptureTextSource.hasSameBytes(cocoaReordered, bridged)
                && CaptureTextSource(bridged) != CaptureTextSource(cocoaReordered),
                       "Cocoa source \(index) keeps canonically equal, same-length original bytes distinct")
            try expect(CaptureTextSource(bridged) == CaptureTextSource(cocoaText)
                && CaptureTextSource(bridged) != CaptureTextSource(cocoaText + "changed"),
                       "Cocoa source \(index) uses the same exact semantics at the SwiftUI boundary")
        }
        try expect(unavailableCount > 0,
                   "At least one Cocoa fixture actually lacks contiguous UTF-8 storage; fallback coverage is never inferred from bridging alone")
        print("Exact text comparison: \(unavailableCount) verified noncontiguous Cocoa fixtures; both comparison directions covered")
    }

    private static func checkExactTextSourceIdentity(store: CaptureStore) async throws {
        let forms = ["Cafe\u{0301} — FICTIONAL EXACT SOURCE TAIL",
                     "Caf\u{00E9} — FICTIONAL EXACT SOURCE TAIL",
                     "Cafe\u{0301} — FICTIONAL EXACT SOURCE TAIL",
                     "Cafe\u{0301}\u{0323} — FICTIONAL EXACT SOURCE TAIL",
                     "Cafe\u{0323}\u{0301} — FICTIONAL EXACT SOURCE TAIL",
                     "Cafe\u{0301}\u{0323} — FICTIONAL EXACT SOURCE TAIL"]
        try expect(forms[0] == forms[1] && !forms[0].utf8.elementsEqual(forms[1].utf8),
                   "The native exact-source fixture is canonically equal but has different originalUTF8 bytes")
        try expect(forms[3] == forms[4] && forms[3].utf8.count == forms[4].utf8.count
            && !forms[3].utf8.elementsEqual(forms[4].utf8),
                   "Reordered combining marks remain canonically equal with the sameUTF8 length and distinct original bytes")
        let source = ReaderReuseContent(text: forms[0]), zoom = CaptureZoomState()
        let host = NSHostingView(rootView: ReaderReuseHarness(store: store, content: source, zoom: zoom))
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let window = NSWindow(contentRect: CGRect(x: -9_000, y: -9_000, width: 540, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.sharingType = .none
        window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let ready = await waitUntil(host) {
            descendants(of: NSTextView.self, in: host).contains {
                $0.accessibilityIdentifier() == "capture-preview-text-body"
                    && $0.string.utf8.elementsEqual(forms[0].utf8)
            }
        }
        try expect(ready, "The mounted native reader starts with exact decomposed source bytes")
        guard let reader = descendants(of: NSTextView.self, in: host).first(where: {
            $0.accessibilityIdentifier() == "capture-preview-text-body"
        }), let manager = reader.textLayoutManager, let nativeContent = reader.textContentStorage,
            let storage = nativeContent.textStorage else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 136,
                userInfo: [NSLocalizedDescriptionKey: "Missing actual native exact-source reader"])
        }
        let readerID = ObjectIdentifier(reader), engineID = ObjectIdentifier(manager)
        let contentID = ObjectIdentifier(nativeContent), storageID = ObjectIdentifier(storage)
        @MainActor func retained() -> Bool {
            descendants(of: NSTextView.self, in: host).contains { ObjectIdentifier($0) == readerID }
                && reader.textLayoutManager.map(ObjectIdentifier.init) == engineID
                && reader.textContentStorage.map(ObjectIdentifier.init) == contentID
                && reader.textContentStorage?.textStorage.map(ObjectIdentifier.init) == storageID
        }
        let oldStorageDelegate = storage.delegate
        let probe = ReaderReuseProbe(); probe.connect(manager); storage.delegate = probe
        defer { storage.delegate = oldStorageDelegate }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        reader.setSelectedRange(NSRange(location: 0, length: 3))
        await settle(host, rounds: 2)
        let selected = reader.selectedRanges, font = reader.font?.pointSize
        try expect(font == zoom.textFontSize * zoom.scale && reader.isSelectable && !reader.isEditable,
                   "The exact-source fixture retains a real readonly selectable native font and selection")
        for (index, text) in forms.enumerated() {
            source.text = text
            await settle(host, rounds: 2)
            try expect(retained() && reader.string.utf8.elementsEqual(text.utf8)
                && reader.selectedRanges == selected && reader.font?.pointSize == font,
                       "Source form\(index) replaces native bytes exactly while retaining reader/storage/engine/font/selection")
            board.clearContents()
            reader.selectAll(nil)
            let selectedAll = reader.selectedRange() == NSRange(location: 0, length: text.utf16.count)
            let written = reader.writeSelection(to: board, types: reader.writablePasteboardTypes)
            let copied = reader.writablePasteboardTypes.lazy.compactMap { board.string(forType: $0) }.first
            try expect(selectedAll && written && copied.map { $0.utf8.elementsEqual(text.utf8) } == true,
                       "Source form\(index) uses the native private-board serializer to copy its exact originalUTF8 bytes")
            reader.selectedRanges = selected
            await settle(host, rounds: 1)
            let noOpLayouts = probe.layouts, noOpEdits = probe.edits
            zoom.objectWillChange.send(); await settle(host, rounds: 1)
            try expect(retained() && reader.string.utf8.elementsEqual(text.utf8)
                && reader.selectedRanges == selected && reader.font?.pointSize == font,
                       "Source form\(index) keeps exact bytes and native ownership through a no-op state delivery")
            try expect(probe.layouts == noOpLayouts && probe.edits == noOpEdits,
                       "Source form\(index) no-op neither rewrites native attributes nor reflows text")
        }
    }

    private static func checkTextReaderReuse(store: CaptureStore) async throws {
        let tail = "FICTIONAL COMPLETE READER TAIL 8197"
        let paragraph = "Fictional line keeps exact selection and a stable visible character through font and width reflow.\n"
        let text = String(String(repeating: paragraph, count: 1_400).prefix(128 * 1_024 - tail.utf8.count - 1)) + "\n" + tail
        try expect(text.utf8.count == 128 * 1_024, "The fictional complete-text regression uses exactly128KiB")
        let content = ReaderReuseContent(text: text), zoom = CaptureZoomState()
        let host = NSHostingView(rootView: ReaderReuseHarness(store: store, content: content, zoom: zoom))
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let window = NSWindow(contentRect: CGRect(x: -9_000, y: -9_000, width: 680, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.sharingType = .none
        window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let ready = await waitUntil(host) {
            descendants(of: NSTextView.self, in: host).contains { $0.accessibilityIdentifier() == "capture-preview-text-body" && $0.string == text }
        }
        try expect(ready, "The production reader mounts the full128KiB fictional text and tail before reuse checks")
        guard let reader = descendants(of: NSTextView.self, in: host).first(where: { $0.accessibilityIdentifier() == "capture-preview-text-body" }),
              let scroll = reader.enclosingScrollView, let manager = reader.textLayoutManager,
              let container = manager.textContainer, let contentStorage = reader.textContentStorage,
              let storage = contentStorage.textStorage else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 130,
                          userInfo: [NSLocalizedDescriptionKey: "Missing actual native reader/layout manager/storage"])
        }
        let nativeIdentity = ObjectIdentifier(reader), storageIdentity = ObjectIdentifier(storage)
        let engineIdentity = ObjectIdentifier(manager), contentIdentity = ObjectIdentifier(contentStorage)
        let oldStorageDelegate = storage.delegate
        let probe = ReaderReuseProbe(); probe.connect(manager); storage.delegate = probe
        defer { storage.delegate = oldStorageDelegate }
        @MainActor func retained() -> Bool {
            descendants(of: NSTextView.self, in: host).contains { ObjectIdentifier($0) == nativeIdentity }
                && reader.textContentStorage?.textStorage.map(ObjectIdentifier.init) == storageIdentity
                && reader.textContentStorage.map(ObjectIdentifier.init) == contentIdentity
                && reader.textLayoutManager.map(ObjectIdentifier.init) == engineIdentity
        }
        @MainActor func scrollTo(_ y: CGFloat) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
        }
        @MainActor func anchor(_ character: Int? = nil) throws -> (Int, CGFloat) {
            guard let value = NativeReaderGeometry.anchor(reader, character: character) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 132,
                    userInfo: [NSLocalizedDescriptionKey: "The actual TextKit2 viewport has no visible native character"])
            }
            return value
        }
        await settle(host, rounds: 2)
        reader.setSelectedRange(NSRange(location: 4, length: 13))
        await settle(host, rounds: 1)
        let unchangedLayouts = probe.layouts, unchangedEdits = probe.edits
        for _ in 0..<5 { zoom.objectWillChange.send(); await settle(host, rounds: 1) }
        try expect(retained() && reader.string == text && reader.selectedRange() == NSRange(location: 4, length: 13),
                   "No-op state deliveries retain the actual reader/storage, complete text and selected range")
        try expect(probe.layouts == unchangedLayouts && probe.edits == unchangedEdits,
                   "No-op production reader updates neither rewrite attributes nor reflow native text")

        let originalWidth = container.containerSize.width, originalHeight = reader.frame.height
        let heightLayouts = probe.layouts, heightEdits = probe.edits
        window.setContentSize(CGSize(width: 680, height: 580)); await settle(host, rounds: 2)
        try expect(retained() && close(container.containerSize.width, originalWidth)
            && close(reader.frame.height, originalHeight) && reader.string == text,
                   "A height-only viewport change retains the measured long-text extent and native identities")
        try expect(probe.layouts == heightLayouts && probe.edits == heightEdits,
                   "A height-only change reuses native line layout without replacing text attributes")

        for y in [CGFloat(0), 8, 10, 19, 20] {
            scrollTo(y); await settle(host, rounds: 1)
            let selected = reader.selectedRange(), before = scroll.contentView.bounds.minY
            zoom.increaseTextSize(); await settle(host, rounds: 2)
            try expect(retained() && close(scroll.contentView.bounds.minY, before, tolerance: 0.5)
                && reader.selectedRange() == selected,
                       "Font reflow preserves top-inset offset\(y) without a spurious20pt scroll jump")
            try expect(close(reader.font?.pointSize ?? 0, zoom.textFontSize * zoom.scale),
                       "The requested native font metrics are actually applied at top-inset offset\(y)")
        }
        // Native serialization must use the actual types advertised by the
        // reader (including the legacy plain-string alias on some macOS builds).
        // Copy all128KiB to a private board; never write expected text directly.
        let privateBoard = NSPasteboard.withUniqueName()
        defer { privateBoard.releaseGlobally() }
        let beforeCopySelections = reader.selectedRanges, beforeCopyOrigin = scroll.contentView.bounds.origin
        reader.selectAll(nil)
        let nativeAllSelected = reader.selectedRange() == NSRange(location: 0, length: storage.length)
        let nativeWritten = reader.writeSelection(to: privateBoard, types: reader.writablePasteboardTypes)
        let nativeCopy = reader.writablePasteboardTypes.lazy.compactMap { privateBoard.string(forType: $0) }.first
        try expect(nativeAllSelected && nativeWritten && nativeCopy == text,
                   "Native TextKit2 SelectAll and its advertised copy serializer retain the complete128KiB including its tail")
        reader.selectedRanges = beforeCopySelections
        scroll.contentView.scroll(to: beforeCopyOrigin); scroll.reflectScrolledClipView(scroll.contentView)
        await settle(host, rounds: 1)
        try expect(retained() && reader.isSelectable && !reader.isEditable && !reader.allowsUndo,
                   "Copying the retained native reader preserves its TextKit2 engine and readonly selection/undo ownership")
        reader.setSelectedRange(NSRange(location: storage.length / 2, length: 24))
        reader.scrollRangeToVisible(NSRange(location: storage.length / 2, length: 1))
        await settle(host, rounds: 2)
        guard let selectedReaderRect = NativeReaderGeometry.rect(reader.selectedRange(), reader: reader) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 133,
                userInfo: [NSLocalizedDescriptionKey: "The actual selected native TextKit2 text has no geometry"])
        }
        let selectedClipRect = scroll.contentView.convert(selectedReaderRect, from: reader)
        let nativeReadingOrigin = scroll.contentView.bounds.origin
        try expect(reader.selectedRange().length > 0 && !selectedClipRect.isEmpty
            && selectedClipRect.intersects(scroll.contentView.bounds) && nativeReadingOrigin.y > 0
            && close(zoom.textReadingOrigin.x, nativeReadingOrigin.x, tolerance: 0.5)
            && close(zoom.textReadingOrigin.y, nativeReadingOrigin.y, tolerance: 0.5),
                   "Native scrollRangeToVisible reveals the selected glyphs and records its actual nonzero reading origin; selected=\(NSStringFromRect(selectedClipRect)), clip=\(NSStringFromRect(scroll.contentView.bounds)), model=\(NSStringFromPoint(zoom.textReadingOrigin))")
        let beforeAnchor = try anchor(), selected = reader.selectedRange(), beforeWidthLayouts = probe.layouts
        window.setContentSize(CGSize(width: 560, height: 580)); await settle(host, rounds: 2)
        let afterAnchor = try anchor(beforeAnchor.0)
        try expect(retained() && reader.string == text && reader.selectedRange() == selected
            && abs(afterAnchor.1 - beforeAnchor.1) <= 2,
                   "Width reflow retains complete text, native identity, selected words and the visible character anchor")
        try expect(container.containerSize.width < originalWidth && probe.layouts > beforeWidthLayouts,
                   "Real native width changes invalidate and complete line layout instead of reusing stale cached heights")
        // Check the settled, nonzero reading position after a real reflow. The
        // top-of-document no-op checks above do not exercise anchor restoration.
        let settledAnchor = try anchor(), settledOrigin = scroll.contentView.bounds.origin
        let settledFont = reader.font?.pointSize, settledEdits = probe.edits
        var noOpOrigins: [CGPoint] = []
        let boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView, queue: .main) { _ in
                MainActor.assumeIsolated { noOpOrigins.append(scroll.contentView.bounds.origin) }
            }
        for _ in 0..<5 {
            zoom.objectWillChange.send()
            scroll.setFrameSize(scroll.frame.size)
            scroll.needsLayout = true
            await settle(host, rounds: 1)
        }
        NotificationCenter.default.removeObserver(boundsObserver)
        let settledAfter = try anchor(settledAnchor.0)
        try expect(retained() && reader.string == text && reader.selectedRange() == selected
            && reader.font?.pointSize == settledFont && probe.edits == settledEdits
            && abs(settledAfter.1 - settledAnchor.1) <= 0.5,
                   "No-op deliveries after actual width reflow retain the native reading character, selection, font and complete text")
        try expect(close(scroll.contentView.bounds.minY, settledOrigin.y, tolerance: 0.5)
            && noOpOrigins.allSatisfy { close($0.x, settledOrigin.x, tolerance: 0.5)
                && close($0.y, settledOrigin.y, tolerance: 0.5) },
                   "An already restored reading anchor never takes a transient scroll away and back during unchanged native geometry")
        scrollTo(max(0, reader.frame.height - scroll.contentView.bounds.height)); await settle(host, rounds: 1)
        window.setContentSize(CGSize(width: 560, height: 640)); await settle(host, rounds: 2)
        try expect(scroll.contentView.bounds.minY >= 0
            && scroll.contentView.bounds.maxY <= reader.frame.maxY + 1 && reader.string.hasSuffix(tail),
                   "A taller viewport clamps a bottom-of-document reading origin without losing the complete tail")

        let fontBeforeTheme = reader.font?.pointSize, heightBeforeTheme = reader.frame.height
        var colors: [NSColor] = []
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = NSAppearance(named: name)!
            window.appearance = appearance; host.appearance = appearance
            zoom.objectWillChange.send(); await settle(host, rounds: 2)
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = (storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
            }
            if let resolved { colors.append(resolved) }
            try expect(retained() && reader.font?.pointSize == fontBeforeTheme
                && close(reader.frame.height, heightBeforeTheme) && reader.string == text,
                       "Theme changes retain native text metrics and all content while adaptive color resolves")
        }
        try expect(colors.count == 2 && abs(colors[0].redComponent - colors[1].redComponent) > 0.4,
                   "The actual native attributed foreground adapts between light and dark appearances")

        let firstURL = URL(string: "https://example.invalid/reader-first")!
        let secondURL = URL(string: "https://example.invalid/reader-second")!
        let linkedText = firstURL.absoluteString + "\n" + secondURL.absoluteString + "\nFICTIONAL LINK TAIL"
        reader.setSelectedRange(NSRange(location: 4, length: 8))
        content.text = linkedText
        content.capture = Capture(kind: .link, originalURL: firstURL.absoluteString, title: "Fictional link")
        await settle(host, rounds: 2)
        let firstRange = (linkedText as NSString).range(of: firstURL.absoluteString)
        let secondRange = (linkedText as NSString).range(of: secondURL.absoluteString)
        let firstAttribute = storage.attribute(.link, at: firstRange.location, effectiveRange: nil)
        try expect(retained() && reader.string == linkedText && firstAttribute != nil,
                   "Replacing full text and link applies native attributes on the retained reader/storage")
        content.capture = Capture(kind: .link, originalURL: secondURL.absoluteString, title: "Fictional replacement link")
        await settle(host, rounds: 2)
        try expect(retained() && reader.string == linkedText
            && storage.attribute(.link, at: firstRange.location, effectiveRange: nil) == nil
            && storage.attribute(.link, at: secondRange.location, effectiveRange: nil) != nil,
                   "A same-text link change removes the old native link and installs the new target without stale cache reuse")
        try expect(reader.selectedRange() == NSRange(location: 4, length: 8) && reader.isSelectable && !reader.isEditable,
                   "Text/link invalidation preserves native selection and readonly selectable ownership")
    }

    private static func checkCoupledTextReadingAnchor(store: CaptureStore) async throws {
        let tail = "FICTIONAL COUPLED READER TAIL"
        let paragraph = "Fictional local reading paragraph keeps selected words and the visible line while its actual window resizes.\n"
        let text = String(String(repeating: paragraph, count: 1_400).prefix(128 * 1_024 - tail.utf8.count - 1)) + "\n" + tail
        try expect(text.utf8.count == 128 * 1_024, "The coupled native text regression retains the full128KiB workload")
        let content = ReaderReuseContent(text: text), zoom = CaptureZoomState()
        let host = NSHostingView(rootView: ReaderReuseHarness(store: store, content: content, zoom: zoom))
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let baseSize = CGSize(width: 400, height: 620)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9_000, y: -9_000), size: baseSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.sharingType = .none
        window.contentView = host; window.orderFront(nil)
        defer { zoom.onUserZoom = nil; window.orderOut(nil); window.contentView = nil; window.close() }
        let ready = await waitUntil(host) {
            descendants(of: NSTextView.self, in: host).contains { $0.accessibilityIdentifier() == "capture-preview-text-body" && $0.string == text }
        }
        try expect(ready, "The coupled fixture mounts the complete actual native reader")
        guard let reader = descendants(of: NSTextView.self, in: host).first(where: { $0.accessibilityIdentifier() == "capture-preview-text-body" }),
              let scroll = reader.enclosingScrollView, reader.textLayoutManager != nil,
              reader.textContentStorage != nil else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 131)
        }
        let identity = ObjectIdentifier(reader), selected = NSRange(location: text.utf16.count / 2, length: 24)
        await settle(host, rounds: 2)
        reader.setSelectedRange(selected); reader.scrollRangeToVisible(NSRange(location: selected.location, length: 1))
        await settle(host, rounds: 2)
        @MainActor func currentAnchor(_ character: Int? = nil) throws -> (Int, CGFloat) {
            guard let value = NativeReaderGeometry.anchor(reader, character: character) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 134,
                    userInfo: [NSLocalizedDescriptionKey: "The coupled TextKit2 viewport has no native visible character"])
            }
            return value
        }
        var owners = 0
        zoom.onUserZoom = { change in
            owners += 1
            window.setContentSize(CGSize(width: baseSize.width * change.relativeScale,
                                         height: baseSize.height * change.relativeScale))
            // Match the production owner: native window resizing can finish its
            // child layout before the preview zoom callback returns.
            host.layoutSubtreeIfNeeded()
        }
        for factor in [CGFloat(1.25), 0.8, 1.25, 0.8] {
            let before = try currentAnchor(), previousOwners = owners
            zoom.zoom(by: factor)
            await settle(host, rounds: 2)
            let after = try currentAnchor(before.0)
            try expect(owners == previousOwners + 1
                && descendants(of: NSTextView.self, in: host).contains { ObjectIdentifier($0) == identity }
                && reader.string == text && reader.selectedRange() == selected,
                       "Each coupled128KiB resize retains its single preview owner, reader, full text and selection")
            guard let characterRect = NativeReaderGeometry.rect(NSRange(location: before.0, length: 1), reader: reader) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 135)
            }
            let lineY = characterRect.minY
            let desiredOrigin = lineY - before.1
            let maximumOrigin = max(0, reader.frame.height - scroll.contentView.bounds.height)
            try expect(desiredOrigin >= 0 && desiredOrigin <= maximumOrigin
                && abs(after.1 - before.1) <= 2
                && close(zoom.textReadingOrigin.y, scroll.contentView.bounds.minY, tolerance: 0.5),
                       "A reachable visible character stays within2pt through synchronous coupled window growth/shrink; factor=\(factor), character=\(before.0), before=\(before.1), after=\(after.1), desiredOrigin=\(desiredOrigin), maximumOrigin=\(maximumOrigin), clip=\(NSStringFromRect(scroll.contentView.bounds))")
        }
    }

    private static func checkQuickLookPanRecovery(_ preview: QLPreviewView,
        hosting: NSHostingView<AnyView>, zoom: CaptureZoomState) async throws {
        guard let scroll = preview.enclosingScrollView,
              scroll.documentView === preview.superview else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 145)
        }
        zoom.fitToScreen(); await settle(hosting)
        zoom.zoom(by: 2); await settle(hosting)
        zoom.setPan(.zero); await settle(hosting)
        // Shrink enough that the previous clip origin is outside its new scroll
        // range. NSClipView constrains that intermediate origin synchronously;
        // it must not feed an unintended edge pan back into the zoom model.
        zoom.zoom(by: 0.625)
        let requestedPan = zoom.pan
        await settle(hosting)
        let hostSize = scroll.documentView!.frame.size
        let center = CGPoint(x: max(0, (hostSize.width - scroll.contentView.bounds.width) / 2),
                             y: max(0, (hostSize.height - scroll.contentView.bounds.height) / 2))
        try expect(close(zoom.pan.width, requestedPan.width, tolerance: 0.5)
            && close(zoom.pan.height, requestedPan.height, tolerance: 0.5)
            && close(scroll.contentView.bounds.minX, center.x - requestedPan.width / zoom.scale, tolerance: 1)
            && close(scroll.contentView.bounds.minY, center.y + requestedPan.height / zoom.scale, tolerance: 1)
            && close(scroll.magnification, zoom.scale),
            "Quick Look shrink installs native scale and screen-point pan without intermediate clip-bound feedback")
        for direction in [CGFloat(1), -1] {
            zoom.setPan(CGSize(width: 10_000 * direction, height: 10_000 * direction))
            await settle(hosting)
            let limits = CGSize(width: max(0, scroll.documentView!.frame.width - scroll.contentView.bounds.width),
                                height: max(0, scroll.documentView!.frame.height - scroll.contentView.bounds.height))
            let expected = CGPoint(x: direction > 0 ? 0 : limits.width,
                                   y: direction > 0 ? limits.height : 0)
            try expect(close(scroll.contentView.bounds.minX, expected.x, tolerance: 1)
                && close(scroll.contentView.bounds.minY, expected.y, tolerance: 1),
                "Both document edges remain reachable after zoom via bounded pan: direction=\(direction)")
        }
        let limits = CGSize(width: max(0, scroll.documentView!.frame.width - scroll.contentView.bounds.width),
                            height: max(0, scroll.documentView!.frame.height - scroll.contentView.bounds.height))
        let nativeOrigin = CGPoint(x: limits.width * 0.25, y: limits.height * 0.75)
        scroll.contentView.scroll(to: nativeOrigin)
        scroll.reflectScrolledClipView(scroll.contentView)
        await settle(hosting)
        try expect(close(zoom.pan.width, (limits.width / 2 - nativeOrigin.x) * zoom.scale, tolerance: 1)
            && close(zoom.pan.height, (nativeOrigin.y - limits.height / 2) * zoom.scale, tolerance: 1)
            && close(scroll.contentView.bounds.minX, nativeOrigin.x, tolerance: 1)
            && close(scroll.contentView.bounds.minY, nativeOrigin.y, tolerance: 1),
            "Native document scrolling round-trips through screen-point pan at nonunit magnification without drift")
        zoom.fitToScreen(); await settle(hosting)
        try expect(zoom.pan == .zero && zoom.mode == .fit
            && close(scroll.magnification, 1)
            && close(scroll.contentView.bounds.minX, 0, tolerance: 1)
            && close(scroll.contentView.bounds.minY, 0, tolerance: 1)
            && close(preview.frame.minX, 0, tolerance: 1)
            && close(preview.frame.minY, 0, tolerance: 1)
            && close(preview.frame.width, zoom.viewportSize.width, tolerance: 1)
            && close(preview.frame.height, zoom.viewportSize.height, tolerance: 1),
            "Document Reset restores the native surface at 100% after zoom and edge pan without claiming internal page fit")
        _ = try render(hosting, name: "document-fit-after-edge-pan-cache")
        print("Quick Look pan/Reset assertions qualify native geometry, not DOCX helper pixels, native selection retention or physical trackpad delivery")
    }

    private static func checkQuickLook(store: CaptureStore, capture: Capture) async throws {
        let settings = WorkspaceZoomSettings(defaults: nil)
        let zoom = CaptureZoomState(settings: settings)
        try await withCanvas(store: store, capture: capture, zoom: zoom, resizesWithWindow: true) { hosting, window in
            let quickLookLoaded = await waitUntil(hosting) {
                !descendants(of: QLPreviewView.self, in: hosting).isEmpty
            }
            try expect(quickLookLoaded,
                       "A local RTF uses the native Quick Look document surface")
            guard let preview = descendants(of: QLPreviewView.self, in: hosting).first else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 112)
            }
            guard let scroll = preview.enclosingScrollView else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 146)
            }
            try expect(close(zoom.viewportSize.width, scroll.contentView.frame.width, tolerance: 0.5)
                && close(zoom.viewportSize.height, scroll.contentView.frame.height, tolerance: 0.5),
                "Document pan geometry uses the actual native viewport including scroller space")
            let reset = await node("capture-zoom-fit", in: hosting)
            try expect(reset?.label == "Reset document preview",
                "Documents expose an honest Reset preview action rather than generic page Fit")
            let initial = preview.frame.size
            let initialBounds = preview.bounds
            let initialItem = preview.previewItem as AnyObject?
            let initialScreen = preview.convert(preview.bounds, to: hosting)
            zoom.zoomIn()
            await settle(hosting)
            let enlargedScreen = preview.convert(preview.bounds, to: hosting)
            try expect(preview.frame.size == initial && preview.bounds == initialBounds
                && close(scroll.magnification, 1.25)
                && close(enlargedScreen.width, initialScreen.width * 1.25, tolerance: 1)
                && close(enlargedScreen.height, initialScreen.height * 1.25, tolerance: 1),
                "Quick Look keeps its logical viewport while real native content coordinates magnify by 125%")
            try expect(descendants(of: QLPreviewView.self, in: hosting).first === preview
                && (preview.previewItem as AnyObject?) === initialItem,
                "Zoom retains the exact native document and preview item that own text selection and reading position")
            try expect(!scroll.allowsMagnification,
                "DaBin retains one gesture owner while driving native document magnification programmatically")
            try expect(zoom.mode == .custom && zoom.scale > 1,
                       "Quick Look zoom is retained in the shared capture state")
            zoom.fitToScreen(); await settle(hosting)
            guard let passive = view(named: "CaptureZoomPassiveInputView", in: hosting) else {
                throw NSError(domain: "ExtendedMediaInteractionTests", code: 114)
            }
            let local = CGPoint(x: passive.bounds.width * 0.75, y: passive.bounds.height * 0.25)
            let anchor = passive.convert(local, to: nil)
            let fitted = zoom.scale
            try sendMagnify(window: passive.window!, location: anchor, magnification: 0.2) {
                try sendPassivePolicy($0, in: hosting)
            }
            await settle(hosting)
            let ratio = zoom.scale / fitted
            try expect(passive.isFlipped && zoom.pan.width < 0 && zoom.pan.height > 0
                && close(zoom.pan.width, (local.x - zoom.viewportSize.width / 2) * (1 - ratio), tolerance: 1)
                && close(zoom.pan.height, (local.y - zoom.viewportSize.height / 2) * (1 - ratio), tolerance: 1),
                "The mounted document monitor pinch policy uses top-left coordinates and retains the pointed content")

            let reference = zoom.contentSize
            let scaledSurface = preview.frame.size
            let customScale = zoom.scale
            var larger = window.frame
            larger.size.width += 100
            larger.size.height += 80
            window.setFrame(larger, display: true)
            await settle(hosting)
            try expect(zoom.viewportSize.width > reference.width && zoom.viewportSize.height > reference.height,
                       "The document fixture actually resizes its mounted viewport during custom zoom")
            try expect(zoom.contentSize == reference && close(zoom.scale, customScale)
                && close(scroll.magnification, customScale)
                && close(preview.frame.width, scaledSurface.width, tolerance: 1)
                && close(preview.frame.height, scaledSurface.height, tolerance: 1),
                       "Window growth retains Quick Look's source extent instead of magnifying it a second time")
            zoom.fitToScreen(); await settle(hosting)
            try expect(zoom.mode == .fit && close(zoom.scale, 1)
                && zoom.contentSize == zoom.viewportSize
                && close(preview.frame.width, zoom.viewportSize.width, tolerance: 1),
                       "Document Reset adopts the actual resized native viewport as its new 100% reference")
            for style in [NSScroller.Style.legacy, .overlay] {
                scroll.scrollerStyle = style
                for width in [CGFloat(380), 760] {
                    window.setContentSize(CGSize(width: width, height: 520))
                    zoom.fitToScreen(); await settle(hosting)
                    let reference = zoom.contentSize
                    zoom.zoom(by: 1.5); await settle(hosting)
                    let transformed = preview.convert(preview.bounds, to: hosting)
                    try expect(zoom.contentSize == reference && preview.bounds.size == reference
                        && close(scroll.magnification, 1.5)
                        && close(zoom.viewportSize.width, scroll.contentView.frame.width, tolerance: 0.5)
                        && close(zoom.viewportSize.height, scroll.contentView.frame.height, tolerance: 0.5)
                        && close(transformed.width, reference.width * 1.5, tolerance: 1),
                        "Document \(Int(width)) pt native scale/viewport stays exact with scroller style \(style.rawValue)")
                    zoom.fitToScreen(); await settle(hosting)
                    try expect(close(scroll.magnification, 1) && zoom.contentSize == zoom.viewportSize
                        && close(preview.frame.width, scroll.contentView.frame.width, tolerance: 1)
                        && close(preview.frame.height, scroll.contentView.frame.height, tolerance: 1),
                        "Document Reset resolves scroller space at \(Int(width)) pt without clipping its logical viewport")
                }
            }
            try await checkQuickLookPanRecovery(preview, hosting: hosting, zoom: zoom)
            settings.isZoomEnabled = false
            let lockedScale = zoom.scale, lockedFrame = preview.frame, lockedNativeScale = scroll.magnification
            try sendMagnify(window: window, location: centerInWindow(passive), magnification: 0.3) {
                try sendPassivePolicy($0, in: hosting)
            }
            try sendPassivePolicy(SyntheticCanvasEvent(type: .scrollWheel, window: window,
                location: centerInWindow(passive), scrollY: 3, flags: .command), in: hosting)
            await settle(hosting)
            try expect(zoom.scale == lockedScale && preview.frame == lockedFrame && zoom.mode == .fit
                && scroll.magnification == lockedNativeScale,
                "Disabled document pinch and modified wheel leave actual native magnification unchanged")
        }
    }

    private static func checkQuickLookReplacement(store: CaptureStore, capture: Capture) async throws {
        let replacement = try fixture(store: store, kind: .document, filename: "replacement-preview.rtf",
            data: Data("{\\rtf1\\ansi Fictional replacement document.}".utf8), contentType: "application/rtf")
        guard let originalURL = store.managedURL(for: capture), let replacementURL = store.managedURL(for: replacement) else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 147)
        }
        let window = NSWindow(contentRect: CGRect(x: -9_000, y: -9_000, width: 380, height: 520),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = ExtendedQuickLookScrollView(frame: CGRect(x: 0, y: 0, width: 380, height: 520))
        window.contentView = scroll; window.orderFront(nil)
        defer { scroll.stop(); window.orderOut(nil); window.contentView = nil; window.close() }
        let retired = CaptureZoomState(), current = CaptureZoomState()
        scroll.configure(url: originalURL, viewport: scroll.frame.size, zoom: retired)
        scroll.configure(url: originalURL, viewport: scroll.frame.size, zoom: current)
        await settle(scroll)
        try expect(retired.viewportSize == .zero && current.viewportSize.width > 0,
            "A replaced Quick Look owner cannot receive queued viewport publication")
        guard let preview = descendants(of: QLPreviewView.self, in: scroll).first else {
            throw NSError(domain: "ExtendedMediaInteractionTests", code: 148)
        }
        current.zoom(by: 2)
        scroll.configure(url: originalURL, viewport: scroll.frame.size, zoom: current)
        await settle(scroll)
        let logicalBounds = preview.bounds
        try expect(close(scroll.magnification, 2)
            && close(preview.convert(preview.bounds, to: window.contentView).width, logicalBounds.width * 2, tolerance: 1),
            "The direct native document bridge applies actual 200% coordinate scaling")
        let replacementOwner = CaptureZoomState()
        scroll.configure(url: replacementURL, viewport: scroll.frame.size, zoom: replacementOwner)
        await settle(scroll)
        try expect(descendants(of: QLPreviewView.self, in: scroll).first === preview
            && (preview.previewItem?.previewItemURL ?? nil) == replacementURL
            && close(scroll.magnification, 1)
            && replacementOwner.contentSize == replacementOwner.viewportSize,
            "Replacing the document updates the existing native item and owner at 100% without stale magnification")
        let stoppedOwner = CaptureZoomState()
        scroll.configure(url: originalURL, viewport: scroll.frame.size, zoom: stoppedOwner)
        scroll.stop(); scroll.stop()
        await settle(scroll)
        try expect(stoppedOwner.viewportSize == .zero,
            "Stopping a native document cancels queued geometry publication and remains idempotent")
    }

    private static func run() async throws {
        fputs("UNVERIFIED MANUAL GATE: full NSApplication/local-monitor registration and physical trackpad gesture delivery. Synthetic zoom input below exercises the exact mounted production handler policy; real native mouse-selection and button paths remain separate.\n", stderr)
        fputs("Extended media QA: fixtures\n", stderr)
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DaBinExtendedMedia-\(UUID().uuidString)", isDirectory: true)
        let store = try CaptureStore(root: temporaryRoot, repairArchiveOnOpen: false)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }

        let image = try fixture(store: store, kind: .image, filename: "complete-corners.png",
                                data: imageData(), contentType: "image/png")
        let pdf = try fixture(store: store, kind: .pdf, filename: "two-media-box-pages.pdf",
                              data: pdfData(), contentType: "application/pdf")
        let rtf = try fixture(store: store, kind: .document, filename: "local-preview.rtf",
                              data: rtfData(), contentType: "application/rtf")

        fputs("Extended media QA: exact text comparison\n", stderr)
        try checkExactTextSourceComparisons()
        fputs("Extended media QA: image\n", stderr)
        try await checkImage(store: store, capture: image)
        fputs("Extended media QA: exact native source identity\n", stderr)
        try await checkExactTextSourceIdentity(store: store)
        fputs("Extended media QA: native text reuse\n", stderr)
        try await checkTextReaderReuse(store: store)
        fputs("Extended media QA: coupled text reading anchor\n", stderr)
        try await checkCoupledTextReadingAnchor(store: store)
        fputs("Extended media QA: PDF\n", stderr)
        try await checkPDFInitialGeometry(store: store, capture: pdf)
        try await checkPDF(store: store, capture: pdf)
        fputs("Extended media QA: text\n", stderr)
        try await checkText(store: store)
        fputs("Extended media QA: failed local video\n", stderr)
        try await checkFailedVideo(store: store)
        fputs("Extended media QA: Quick Look\n", stderr)
        try await checkQuickLook(store: store, capture: rtf)
        try await checkQuickLookReplacement(store: store, capture: rtf)
        print("Extended media interaction QA passed (\(checks) checks); renders: /private/tmp/dabin-extended-media-qa")
    }
}
