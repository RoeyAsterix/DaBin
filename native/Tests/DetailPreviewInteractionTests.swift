import AppKit
import ApplicationServices
import ImageIO
import PDFKit
import SwiftUI

@MainActor private final class DetailPreviewReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Uses only own-process accessibility actions and synthetic window-local
/// clicks in offscreen fixture windows. It never opens an external app.
@MainActor private struct DetailPreviewAXNode {
    let object: NSObject

    private func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }

    var identifier: String? { (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String) }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var help: String {
        [value("accessibilityHelp"), attribute("AXHelp")].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var textValue: String {
        [value("accessibilityValue"), attribute("AXValue")].compactMap { $0 as? String }.first ?? label
    }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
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
}

@main @MainActor private final class DetailPreviewInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = DetailPreviewInteractionTests()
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
                fputs("Detail preview interaction QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: DetailPreviewInteractionTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func nodes(_ view: NSView) -> [DetailPreviewAXNode] {
        view.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>()
        var result: [DetailPreviewAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 50, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = DetailPreviewAXNode(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    private static func settle(_ view: NSView) async {
        for _ in 0..<6 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private static func pdfView(in view: NSView) -> PDFView? {
        if let pdf = view as? PDFView { return pdf }
        return view.subviews.lazy.compactMap { pdfView(in: $0) }.first
    }

    private static func find(_ view: NSView, id: String) async throws -> DetailPreviewAXNode {
        for _ in 0..<12 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            await settle(view)
        }
        throw NSError(domain: "DetailPreviewInteractionTests", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing native preview control \(id): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))"])
    }

    private static func find(_ view: NSView, label: String) async throws -> DetailPreviewAXNode {
        for _ in 0..<12 {
            if let node = nodes(view).first(where: { $0.label == label }) { return node }
            await settle(view)
        }
        throw NSError(domain: "DetailPreviewInteractionTests", code: 8,
            userInfo: [NSLocalizedDescriptionKey: "Missing native preview control \(label)"])
    }

    private static func withPreview(store: CaptureStore, capture: Capture, opener: (() -> Void)?,
                                    body: (NSView, NSWindow) async throws -> Void) async throws {
        try await withContent(DetailPreview(store: store, capture: capture, height: 220,
                                           onOpenOriginal: opener), body: body)
    }

    private static func withContent<Content: View>(_ content: Content,
                                    width: CGFloat = 360, height: CGFloat = 240,
                                    appearance: NSAppearance.Name? = nil,
                                    body: (NSView, NSWindow) async throws -> Void) async throws {
        let hosting = NSHostingView(rootView: content
            .frame(width: width, height: height))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        if let appearance {
            window.appearance = NSAppearance(named: appearance)
            hosting.appearance = NSAppearance(named: appearance)
        }
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // SwiftUI materializes native accessibility only for an ordered window.
        // Render offscreen without makeKey, activation, or a global pointer event.
        window.orderFront(nil)
        await settle(hosting)
        // SwiftUI exposes virtual AX nodes lazily, after a client requests the
        // application hierarchy. Ask only this test process while the AppKit
        // run loop remains available to serve that own-process request.
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success,
                   "The offscreen fixture exposes its own native accessibility hierarchy")
        await settle(hosting)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow && !NSApplication.shared.isActive,
                   "Preview fixtures stay offscreen, non-key and inactive")
        try await body(hosting, window)
    }

    private static func click(_ button: DetailPreviewAXNode, in window: NSWindow) throws {
        let screenPoint = NSPoint(x: button.frame.midX, y: button.frame.midY)
        let point = window.convertPoint(fromScreen: screenPoint)
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 9)
        }
        // Native NSButton tracking can consume the matching mouse-up while
        // mouseDown runs. Queue it only in this test process, for this window;
        // otherwise dispatch the unconsumed event directly to the same window.
        NSApplication.shared.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let remaining = NSApplication.shared.nextEvent(matching: .leftMouseUp, until: Date(),
                                                          inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber,
                       "The synthetic preview click belongs only to its own fixture window")
            window.sendEvent(remaining)
        }
    }

    private static func fixture(store: CaptureStore, kind: CaptureKind, filename: String,
                                data: Data, thumbnail: Data? = nil) throws -> Capture {
        let id = UUID()
        let path = "Originals/\(id.uuidString)/\(CaptureClassifier.storageFilename(filename))"
        let capture = Capture(id: id, kind: kind, attachmentRelativePath: path,
                              originalFilename: filename, title: filename)
        let url = store.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let thumbnail {
            let path = "Previews/\(id.uuidString)/thumbnail.png"
            let url = store.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try thumbnail.write(to: url)
            capture.thumbnailRelativePath = path
            capture.previewState = "ready"
        }
        return capture
    }

    private static func png() throws -> Data {
        guard let context = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8,
            bytesPerRow: 480, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 3)
        }
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 4)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "DetailPreviewInteractionTests", code: 5) }
        return data as Data
    }

    private static func pdf() throws -> Data {
        let document = PDFDocument()
        for color in [NSColor.systemPurple, .systemBlue] {
            let image = NSImage(size: NSSize(width: 300, height: 420), flipped: false) { bounds in
                NSColor.white.setFill(); bounds.fill()
                color.setFill(); bounds.insetBy(dx: 20, dy: 20).fill()
                return true
            }
            guard let page = PDFPage(image: image) else { throw NSError(domain: "DetailPreviewInteractionTests", code: 6) }
            document.insert(page, at: document.pageCount)
        }
        guard let data = document.dataRepresentation() else { throw NSError(domain: "DetailPreviewInteractionTests", code: 7) }
        return data
    }

    private static func checkOpener(store: CaptureStore, capture: Capture, label: String) async throws {
        var opens = 0
        try await withPreview(store: store, capture: capture, opener: { opens += 1 }) { hosting, window in
            let container = try await find(hosting, id: "detail-preview")
            let button = try await find(hosting, id: "detail-preview-open-original")
            try expect(container.frame.width > 0 && container.frame.height > 0,
                       "\(label) keeps the existing preview geometry identifier")
            try expect(button.role == NSAccessibility.Role.button.rawValue && button.frame.width > 0 && button.frame.height > 0,
                       "\(label) exposes its visible preview as a real native accessible button")
            try expect(button.label.localizedCaseInsensitiveContains("open")
                && button.label.localizedCaseInsensitiveContains("original"),
                       "\(label) describes the open-original action to assistive technology")
            try expect(button.help.localizedCaseInsensitiveContains("open"),
                       "\(label) provides discoverable open-file hover help")
            try expect(opens == 0, "Rendering the \(label) preview does not open a file")
            try expect(button.press(), "\(label) preview supports the native accessibility press action")
            await settle(hosting)
            try expect(opens == 1, "One \(label) preview press invokes its opener exactly once")
            opens = 0
            try click(button, in: window)
            await settle(hosting)
            try expect(opens == 1, "One \(label) preview mouse click invokes its opener exactly once")
            try expect(!window.isKeyWindow && !NSApplication.shared.isActive,
                       "The \(label) fixture click never activates the app or takes focus")
        }
    }

    private static func readerWindows() -> [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue == "dabin-task-media-full-screen" && $0.contentView != nil }
    }

    private static func readerBitmap(_ content: NSView) throws -> NSBitmapImageRep {
        content.layoutSubtreeIfNeeded()
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 11,
                userInfo: [NSLocalizedDescriptionKey: "Cannot render the actual full-screen reader"])
        }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        return bitmap
    }

    private static func readerLayerBitmap(_ content: NSView) throws -> NSBitmapImageRep {
        content.layoutSubtreeIfNeeded()
        guard let layer = content.layer?.presentation() ?? content.layer,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(content.bounds.width.rounded(.up))),
                pixelsHigh: max(1, Int(content.bounds.height.rounded(.up))), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 18,
                userInfo: [NSLocalizedDescriptionKey: "Cannot render the reader's actual compositing layers"])
        }
        bitmap.size = content.bounds.size
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        context.cgContext.clear(content.bounds)
        layer.render(in: context.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private static func pixelDiagnostics(_ content: NSView, original: URL, output: URL, name: String) throws {
        var results: [[String: Any]] = []
        let bitmaps = [("cache-display", try readerBitmap(content)), ("layer-render", try readerLayerBitmap(content))]
        for (mechanism, bitmap) in bitmaps {
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: output.appendingPathComponent(name + "-" + mechanism + ".png"))
            }
            let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            let rgba = center.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? []
            let result: [String: Any] = ["mechanism": mechanism, "pixelsWide": bitmap.pixelsWide,
                "pixelsHigh": bitmap.pixelsHigh, "colorSpace": bitmap.colorSpaceName.rawValue, "centerRGBA": rgba]
            results.append(result)
            fputs("PROJECT_READER_PIXELS \(result)\n", stderr)
        }
        let originalBitmap = NSBitmapImageRep(data: try Data(contentsOf: original))
        let sourceColor = originalBitmap.flatMap {
            $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
        }
        let report: [String: Any] = ["captures": results, "contentFrame": NSStringFromRect(content.frame),
            "contentBounds": NSStringFromRect(content.bounds), "backingScale": content.window?.backingScaleFactor ?? 0,
            "sourceCenterRGBA": sourceColor.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? [],
            "accessibility": nodes(content).map { ["id": $0.identifier ?? "", "label": $0.label, "role": $0.role,
                "frame": NSStringFromRect($0.frame)] }]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(name + "-pixels.json"))
    }

    /// Optional visual evidence for PDFKit's live, tiled compositor. AppKit's
    /// cacheDisplay omits these tiles, so capture only this fictional QA window.
    /// Capture permissions/instrumentation failures are an unverified visual
    /// gate, independently of the native URL, page, visibility and focus checks.
    private static func capturePDFReaderWindow(_ reader: NSWindow, content: NSView,
                                               original: URL, output: URL) async throws {
        guard ProcessInfo.processInfo.environment["DABIN_DETAIL_PREVIEW_WINDOW_CAPTURE"] == "1" else { return }
        guard let view = pdfView(in: content), let document = view.document else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 19)
        }
        var receipts: [[String: Any]] = []
        for index in 0..<2 {
            if index == 1 {
                let next = try await find(content, label: "Next PDF page")
                try expect(next.press(),
                    "The live PDF reader advances through its actual Next page button")
            }
            await settle(content)
            try await Task.sleep(for: .milliseconds(600))
            try expect(view.currentPage.map { document.index(for: $0) } == index,
                "The actual PDF reader displays page \(index + 1) before window capture")
            try expect(reader.isVisible && reader.isKeyWindow && NSApp.isActive
                && document.documentURL?.resolvingSymlinksInPath() == original.resolvingSymlinksInPath(),
                "Live PDF capture retains the correct file and visible foreground reader")
            let filename = "project-pdf-page-\(index + 1)-window.png"
            let destination = output.appendingPathComponent(filename)
            let errorURL = output.appendingPathComponent("project-pdf-page-\(index + 1)-capture.stderr")
            var receipt: [String: Any] = ["page": index + 1, "expectedColor": index == 0 ? "purple" : "blue",
                "windowID": reader.windowNumber, "processID": ProcessInfo.processInfo.processIdentifier,
                "frame": NSStringFromRect(reader.frame), "backingScale": reader.backingScaleFactor,
                "visible": reader.isVisible, "key": reader.isKeyWindow, "appActive": NSApp.isActive,
                "exactManagedURLVerified": true, "file": filename,
                "method": "screencapture -x -o -l <this QA reader window ID>"]
            do {
                _ = FileManager.default.createFile(atPath: errorURL.path, contents: nil)
                let errors = try FileHandle(forWritingTo: errorURL)
                defer { try? errors.close() }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-x", "-o", "-l", String(reader.windowNumber), destination.path]
                process.standardError = errors
                try process.run()
                let deadline = Date().addingTimeInterval(8)
                while process.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
                if process.isRunning {
                    process.terminate()
                    receipt["status"] = "unverified-capture-timeout"
                } else {
                    receipt["exitCode"] = process.terminationStatus
                    if process.terminationStatus == 0,
                       let data = try? Data(contentsOf: destination),
                       let bitmap = NSBitmapImageRep(data: data) {
                        receipt["pixelsWide"] = bitmap.pixelsWide; receipt["pixelsHigh"] = bitmap.pixelsHigh
                        let expectedWidth = Int((reader.frame.width * reader.backingScaleFactor).rounded())
                        let expectedHeight = Int((reader.frame.height * reader.backingScaleFactor).rounded())
                        receipt["dimensionsMatchWindow"] = bitmap.pixelsWide == expectedWidth && bitmap.pixelsHigh == expectedHeight
                        let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
                        receipt["centerRGBA"] = center.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? []
                        receipt["status"] = "captured-pending-visual-review"
                    } else { receipt["status"] = "unverified-capture-unavailable" }
                }
                receipt["captureDiagnostic"] = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            } catch {
                receipt["status"] = "unverified-capture-error"
                receipt["captureDiagnostic"] = String(describing: error)
            }
            fputs("PROJECT_PDF_WINDOW_CAPTURE \(receipt)\n", stderr)
            receipts.append(receipt)
        }
        let previous = try await find(content, label: "Previous PDF page")
        try expect(previous.press(),
            "The live PDF capture restores page one through the actual Previous page button")
        await settle(content)
        try expect(view.currentPage.map { document.index(for: $0) } == 0,
            "Optional PDF visual capture preserves the reader's initial page")
        try JSONSerialization.data(withJSONObject: ["captures": receipts,
            "scope": "Only the actual fictional QA PDF reader window; no desktop or user-data capture.",
            "qualification": "Review actual page pixels before claiming a live PDF visual pass. Capture errors are instrumentation limitations, not product failures."],
            options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("project-pdf-window-capture.json"))
    }

    private static func snapshot(_ capture: Capture) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(CaptureSnapshot(capture))
    }

    private static func awaitInactiveProjectPanel(_ origin: NSPanel, host: NSView, phase: String) async throws {
        // Ordering a nonactivating surface does not require making it key.
        // In particular, do not immediately undo deactivation with a key-window
        // request: AX activation can legitimately start from a non-key panel.
        origin.orderFrontRegardless()
        await settle(host)
        NSApp.deactivate()
        await settle(host)
        if NSApp.isActive {
            // Accessory test processes can resign key status without relinquishing
            // app activation through deactivate(). Hide/unhide only this app;
            // this never chooses or launches an external focus destination.
            NSApp.hide(nil); await settle(host)
            NSApp.unhideWithoutActivation(); origin.orderFrontRegardless()
        }
        var status = ""
        for attempt in 0..<10 {
            await settle(host)
            status = "phase=\(phase) attempt=\(attempt) appActive=\(NSApp.isActive) visible=\(origin.isVisible) key=\(origin.isKeyWindow) nonactivating=\(origin.styleMask.contains(.nonactivatingPanel)) style=\(origin.styleMask.rawValue) onActiveSpace=\(origin.isOnActiveSpace) appKeyWindow=\(NSApp.keyWindow?.windowNumber ?? -1) originWindow=\(origin.windowNumber)"
            fputs("PROJECT_READER_ADMISSION \(status)\n", stderr)
            if !NSApp.isActive && origin.isVisible && origin.styleMask.contains(.nonactivatingPanel) { return }
        }
        try expect(false, "Cannot establish the required inactive nonactivating project-panel fixture: " + status)
    }

    /// Unlike the offscreen preview fixtures, this phase deliberately exercises
    /// the user's explicit open-reader action, including foreground activation.
    /// Only the QA process is activated/deactivated; no external app is opened.
    private static func projectPreviewReaderActions(root: URL, defaults: UserDefaults) async throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 12,
                userInfo: [NSLocalizedDescriptionKey: "A native display is required for reader activation QA"])
        }
        let repository = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent()
        let output = ProcessInfo.processInfo.environment["DABIN_DETAIL_PREVIEW_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? repository.appendingPathComponent("docs/qa/project-preview-reader-2026-11-08/native")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var evidence: [[String: Any]] = []
        for kind in [CaptureKind.image, .pdf] {
            let store = try CaptureStore(root: root.appendingPathComponent("ProjectReader-" + kind.rawValue),
                repairArchiveOnOpen: false)
            let bytes = try (kind == .pdf ? pdf() : png())
            let sourceBitmap = kind == .image ? NSBitmapImageRep(data: bytes) : nil
            let expectedImageColor = sourceBitmap.flatMap {
                $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            }
            let capture = try await store.importData(bytes,
                filename: kind == .pdf ? "Fictional project brief.pdf" : "Fictional blue concept.png",
                projectName: "Fictional preview project")
            try store.convertToTask(capture)
            guard let original = store.managedURL(for: capture) else {
                throw NSError(domain: "DetailPreviewInteractionTests", code: 13,
                    userInfo: [NSLocalizedDescriptionKey: "The project fixture needs its own managed original"])
            }
            let saved = try snapshot(capture)
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            let previews = PreviewService(store: store, defaults: defaults)
            let state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: DetailPreviewReminderClient()),
                captureClipboard: CaptureClipboardService(writer: { _ in
                    fatalError("Preview reader QA must not write the clipboard")
                }), folderOpener: { _ in fatalError("Preview reader QA must not open Finder") })
            defer {
                previews.shutdown(); state.focusSessions.shutdown()
                state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
            }
            state.libraryProject = "Fictional preview project"
            state.workspace.mode = .collection; state.openLibrary()
            let theme = ThemeSettings(defaults: defaults)
            theme.setShowTooltips(false); theme.setDarkMode(false)
            let host = NSHostingView(rootView: BoardView(state: state, theme: theme))
            let size = NSSize(width: 400, height: min(800, screen.visibleFrame.height - 40))
            host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
            let origin = DaBinPanel(contentRect: NSRect(x: screen.visibleFrame.minX + 20,
                y: screen.visibleFrame.maxY - size.height - 20, width: size.width, height: size.height),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            origin.isReleasedWhenClosed = false; origin.hidesOnDeactivate = false
            origin.level = .floating; origin.contentView = host
            defer {
                for reader in readerWindows() { reader.close() }
                origin.orderOut(nil); origin.contentView = nil; origin.close()
            }
            origin.orderFrontRegardless()
            await settle(host)
            let accessibility = await Task.detached {
                let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
                AXUIElementSetMessagingTimeout(process, 3)
                var windows: CFTypeRef?
                return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
            }.value
            try expect(accessibility == .success, "The project fixture exposes its own native accessibility tree")
            await settle(host)
            let projectCard = try await find(host, id: "project-preview-capture:" + capture.id.uuidString)
            try expect(projectCard.press(), "The real project preview opens its saved \(kind.rawValue) task")
            await settle(host)
            try expect(state.selectedCapture?.id == capture.id && state.selectedCapture?.isTask == true,
                "Project navigation reaches the chosen image/PDF task without opening another file")
            guard let draft = state.selectedDraft else {
                throw NSError(domain: "DetailPreviewInteractionTests", code: 14,
                    userInfo: [NSLocalizedDescriptionKey: "Project navigation must own a recoverable detail draft"])
            }
            draft.commentComposer = "Unposted project reader QA reply · שלום"
            let route = state.route, originFrame = origin.frame
            let factor = state.workspaceZoom.factor
            let expand = try await find(host, id: "task-preview-full-screen")
            try await awaitInactiveProjectPanel(origin, host: host, phase: kind.rawValue + "-before-expand")
            try expect(!NSApp.isActive && origin.isVisible && origin.styleMask.contains(.nonactivatingPanel),
                "The preview expand action starts with an inactive app and a visible nonactivating project panel")
            try expect(readerWindows().isEmpty, "No reader exists before pressing the image/PDF expand arrows")
            if kind == .image { try expect(expand.press(), "Image expand accepts its actual native AX press") }
            else { try click(expand, in: origin) }
            await settle(host)
            guard let reader = readerWindows().first, let content = reader.contentView else {
                throw NSError(domain: "DetailPreviewInteractionTests", code: 15,
                    userInfo: [NSLocalizedDescriptionKey: "The project preview expand action must mount a reader"])
            }
            await settle(content)
            fputs("PROJECT_READER_OPEN kind=\(kind.rawValue) count=\(readerWindows().count) appActive=\(NSApp.isActive) visible=\(reader.isVisible) key=\(reader.isKeyWindow) originKey=\(origin.isKeyWindow) readerFrame=\(reader.frame) originScreen=\(String(describing: origin.screen?.frame))\n", stderr)
            try expect(readerWindows().count == 1 && NSApp.isActive && reader.isVisible
                && reader.isKeyWindow && NSApp.keyWindow === reader && !content.isHiddenOrHasHiddenAncestor,
                "Expanding from the inactive project panel creates one visible foreground reader that receives keyboard input")
            try expect(reader.frame == origin.screen?.frame,
                "The reader occupies the originating project panel's display")
            _ = try await find(content, id: "task-full-screen-reader")
            var contentVerified = false
            for _ in 0..<20 {
                if kind == .pdf {
                    let document = pdfView(in: content)?.document
                    contentVerified = document?.pageCount == 2
                        && document?.documentURL?.resolvingSymlinksInPath() == original.resolvingSymlinksInPath()
                } else {
                    let bitmap = try readerBitmap(content)
                    // The PNG and window cache carry different color profiles.
                    // Compare both decoded colors in the same AppKit space;
                    // CGContext construction literals are not display RGB.
                    if let expected = expectedImageColor,
                       let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) {
                        contentVerified = abs(color.redComponent - expected.redComponent) < 0.08
                            && abs(color.greenComponent - expected.greenComponent) < 0.08
                            && abs(color.blueComponent - expected.blueComponent) < 0.08
                            && color.alphaComponent > 0.99
                    }
                }
                if contentVerified { break }
                await settle(content)
            }
            if kind == .image {
                try pixelDiagnostics(content, original: original, output: output, name: "project-image-content-check")
            }
            try expect(contentVerified, kind == .pdf
                ? "The full-screen PDF is the exact managed project file with both pages loaded"
                : "The full-screen image renders the known blue fixture pixels, rather than an empty reader")
            try await Task.sleep(for: .milliseconds(400)); await settle(content)
            try expect(NSApp.isActive && reader.isVisible && reader.isKeyWindow && reader.contentView === content,
                "The reader remains visible and key after activation and SwiftUI lifecycle updates settle")
            if kind == .pdf {
                try await capturePDFReaderWindow(reader, content: content, original: original, output: output)
            }
            let bitmap = try readerBitmap(content)
            guard let rendered = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "DetailPreviewInteractionTests", code: 16)
            }
            try rendered.write(to: output.appendingPathComponent("project-" + kind.rawValue + "-full-screen.png"))
            let initialDisplayFrame = origin.screen?.frame ?? screen.frame
            let alternateScreen = NSScreen.screens.first { $0.frame != initialDisplayFrame }
            if let alternateScreen {
                var moved = origin.frame
                moved.origin = NSPoint(x: alternateScreen.visibleFrame.minX + 20,
                    y: alternateScreen.visibleFrame.maxY - moved.height - 20)
                origin.setFrame(moved, display: true)
            }
            let retryOriginFrame = origin.frame
            let retryDisplayFrame = origin.screen?.frame ?? screen.frame
            let movedDisplays = retryDisplayFrame != initialDisplayFrame
            try expect(alternateScreen == nil || movedDisplays,
                "The cross-display retry fixture actually moves to a different physical display frame")
            NSApp.deactivate()
            await settle(host)
            if NSApp.isActive {
                NSApp.hide(nil); await settle(host)
                NSApp.unhideWithoutActivation(); origin.orderFrontRegardless()
            }
            for attempt in 0..<10 {
                await settle(host)
                fputs("PROJECT_READER_RETRY_ADMISSION kind=\(kind.rawValue) attempt=\(attempt) active=\(NSApp.isActive) retained=\(readerWindows().first === reader) count=\(readerWindows().count) visible=\(reader.isVisible) key=\(reader.isKeyWindow) contentRetained=\(reader.contentView === content) originalDisplay=\(initialDisplayFrame) retryDisplay=\(retryDisplayFrame) originFrame=\(retryOriginFrame)\n", stderr)
                if !NSApp.isActive { break }
            }
            try expect(!NSApp.isActive && readerWindows().first === reader,
                "Deactivation retains the owned reader for the existing-window presentation path")
            let represented = try await find(host, id: "task-preview-full-screen")
            try expect(represented.press(), "Pressing the preview again re-presents its existing reader")
            await settle(content)
            try expect(readerWindows().count == 1 && readerWindows().first === reader
                && NSApp.isActive && reader.isVisible && reader.isKeyWindow
                && reader.frame == origin.screen?.frame && origin.frame == retryOriginFrame,
                "An existing reader follows its current host display and becomes visible, active and key without duplicating or moving the workspace")
            let close = try await find(content, id: "task-full-screen-close")
            try expect(close.press(), "The visible full-screen Close button accepts its native action")
            await settle(host)
            try expect(readerWindows().isEmpty && !reader.isVisible && reader.contentView == nil
                && origin.isVisible && origin.isKeyWindow,
                "Close releases the reader and returns keyboard focus to the same project detail panel")
            if alternateScreen != nil { origin.setFrame(originFrame, display: true) }

            for (name, key, modifiers, characters) in [("Escape", UInt16(53), NSEvent.ModifierFlags(), "\u{1b}"),
                                                        ("Command-W", UInt16(13), NSEvent.ModifierFlags.command, "w")] {
                // AX activation need not make the source window key first.
                // The actual preview host, not a global key-window guess,
                // must determine reader placement and the return destination.
                let hostDisplayFrame = origin.screen?.frame ?? screen.frame
                let decoyScreen = NSScreen.screens.first { $0.frame != hostDisplayFrame } ?? screen
                let decoy = DaBinPanel(contentRect: NSRect(x: decoyScreen.visibleFrame.minX + 10,
                    y: decoyScreen.visibleFrame.minY + 10, width: 80, height: 60),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                decoy.isReleasedWhenClosed = false; decoy.hidesOnDeactivate = false
                decoy.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 60))
                decoy.makeKeyAndOrderFront(nil)
                defer { decoy.orderOut(nil); decoy.contentView = nil; decoy.close() }
                await settle(host)
                try expect(decoy.isKeyWindow && origin.isVisible,
                    "An unrelated own-process window is key while the real preview remains in its project panel")
                let reopen = try await find(host, id: "task-preview-full-screen")
                try expect(reopen.press(), "The preview expand arrows reopen after \(name == "Escape" ? "Close" : "Escape")")
                await settle(host)
                guard let reopened = readerWindows().first, let reopenedContent = reopened.contentView else {
                    throw NSError(domain: "DetailPreviewInteractionTests", code: 17)
                }
                await settle(reopenedContent)
                try expect(reopened !== reader && reopened.isVisible && reopened.isKeyWindow
                    && reopened.frame == origin.screen?.frame,
                    "Reopening creates a live reader on the preview host's display despite an unrelated key window")
                if let pdf = pdfView(in: reopenedContent) { _ = reopened.makeFirstResponder(pdf) }
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: reopened.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: key)!
                try expect(reopened.performKeyEquivalent(with: event), "\(name) is handled by the actual reader window")
                await settle(host)
                try expect(readerWindows().isEmpty && reopened.contentView == nil
                    && origin.isVisible && origin.isKeyWindow,
                    "\(name) closes only the reader and returns to the existing project detail")
            }
            let after = try snapshot(capture)
            let originalAfter = try Data(contentsOf: original)
            try expect(after == saved && originalAfter == bytes && state.selectedCapture?.id == capture.id
                && state.selectedDraft === draft && draft.commentComposer == "Unposted project reader QA reply · שלום"
                && state.route == route && state.workspaceZoom.factor == factor && origin.frame == originFrame,
                "Reading, closing and reopening preserve the original file, task metadata, draft, route, zoom and workspace geometry")
            evidence.append(["kind": kind.rawValue, "captureID": capture.id.uuidString,
                "originWasInactiveNonactivatingPanel": true, "readerVisibleAndKey": true,
                "correctContentVerified": contentVerified, "closeEscapeCommandWReopen": true,
                "existingReaderMovedToAnotherDisplay": movedDisplays,
                "initialDisplayFrame": NSStringFromRect(initialDisplayFrame),
                "retryDisplayFrame": NSStringFromRect(retryDisplayFrame),
                "initialOriginFrame": NSStringFromRect(originFrame),
                "retryOriginFrame": NSStringFromRect(retryOriginFrame)])
        }
        try JSONSerialization.data(withJSONObject: ["suite": "DetailPreviewInteractionTests",
            "projectReaderFixtures": evidence, "scope": "Actual project card and preview-arrow native actions; fictional local data. No external app or user files."],
            options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("project-preview-reader-report.json"))
    }

    private static func checkHTMLFallback(store: CaptureStore, thumbnail: Data) async throws {
        let examples = [
            ("Freelance proposal.html", "<html><body><h1>A proposal</h1></body></html>"),
            ("Interactive estimate.HTM", "<script>document.body.innerHTML='Requires JavaScript'</script>"),
            ("Empty export.xhtml", "")
        ]
        for (filename, markup) in examples {
            let bytes = Data(markup.utf8)
            let capture = try fixture(store: store, kind: .file, filename: filename,
                                      data: bytes, thumbnail: thumbnail)
            var opens = 0
            for expanded in [false, true] {
                let view: AnyView = expanded
                    ? AnyView(ExtendedCaptureCanvas(store: store, capture: capture, zoom: CaptureZoomState(),
                                                    onOpenOriginal: { opens += 1 }))
                    : AnyView(DetailPreview(store: store, capture: capture, height: 280,
                                            onOpenOriginal: { opens += 1 }))
                try await withContent(view) { hosting, _ in
                    // The containing preview intentionally owns the root AX ID.
                    let summary = try await find(hosting, id: expanded ? "capture-extended-canvas" : "detail-preview")
                    let action = try await find(hosting, id: "html-file-show-original")
                    try expect(summary.frame.height > 30 && summary.frame.height < 180,
                               "HTML details stay compact instead of reserving a blank media canvas")
                    try expect(nodes(hosting).contains { $0.textValue == filename || $0.label == filename },
                               "HTML details identify the actual saved file")
                    try expect(!nodes(hosting).contains { $0.identifier == "capture-extended-document" },
                               "HTML must never mount a blank Quick Look reader")
                    let before = opens
                    try expect(action.press(), "HTML exposes a working Show original action")
                    try expect(opens == before + 1, "Showing HTML invokes only its explicit file action")
                }
            }
            try expect(opens == 2, "Displaying HTML does not automatically open a browser")
            let retained = try Data(contentsOf: store.root.appendingPathComponent(capture.attachmentRelativePath!))
            try expect(retained == bytes, "HTML fallback preserves original bytes, including empty and scripted files")

            if filename.hasSuffix(".html"),
               let path = ProcessInfo.processInfo.environment["DABIN_DETAIL_PREVIEW_QA_OUTPUT"] {
                let output = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                for dark in [false, true] {
                    for width: CGFloat in [400, 1024] {
                        let view = ExtendedCaptureCanvas(store: store, capture: capture, zoom: CaptureZoomState(),
                                                         onOpenOriginal: {})
                            .environment(\.colorScheme, dark ? .dark : .light)
                            .padding(16)
                        try await withContent(view, width: width, height: 200,
                                              appearance: dark ? .darkAqua : .aqua) { hosting, _ in
                            let bitmap = try readerBitmap(hosting)
                            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                                throw NSError(domain: "DetailPreviewInteractionTests", code: 30)
                            }
                            try png.write(to: output.appendingPathComponent("html-details-\(dark ? "dark" : "light")-\(Int(width)).png"))
                        }
                    }
                }
            }
        }
        let missing = Capture(kind: .file, originalFilename: "Missing original.html", title: "Missing original")
        try await withPreview(store: store, capture: missing, opener: {}) { hosting, _ in
            _ = try await find(hosting, id: "detail-preview")
            try expect(!nodes(hosting).contains { $0.identifier == "html-file-show-original" },
                       "HTML without an original does not advertise a dead opener")
            try expect(nodes(hosting).contains { $0.textValue.contains("saved file is unavailable") || $0.label.contains("saved file is unavailable") },
                       "Missing HTML distinguishes missing bytes from an unavailable visual preview")
        }
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinDetailPreviewInteraction-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "DaBinDetailPreviewInteraction.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let thumbnail = try png()
        try await checkHTMLFallback(store: store, thumbnail: thumbnail)
        let image = try fixture(store: store, kind: .image, filename: "Synthetic preview.png", data: thumbnail)
        let document = try fixture(store: store, kind: .document, filename: "Synthetic document.rtf",
                                   data: Data("{\\rtf1 A synthetic document}".utf8), thumbnail: thumbnail)
        let generic = try fixture(store: store, kind: .file, filename: "Synthetic original.bin",
                                  data: Data([0, 1, 2, 3]))
        let pdfCapture = try fixture(store: store, kind: .pdf, filename: "Synthetic two-page.pdf", data: pdf())
        let illustrator = try fixture(store: store, kind: .ai, filename: "Synthetic vector.ai",
                                      data: Data("A synthetic vector placeholder".utf8), thumbnail: thumbnail)
        let video = try fixture(store: store, kind: .video, filename: "Synthetic thumbnail.mov",
                                data: Data([0, 1, 2, 3]), thumbnail: thumbnail)

        try await checkOpener(store: store, capture: image, label: "Image")
        try await checkOpener(store: store, capture: document, label: "Document thumbnail")
        try await checkOpener(store: store, capture: generic, label: "Generic file placeholder")
        try await checkOpener(store: store, capture: pdfCapture, label: "PDF")
        try await checkOpener(store: store, capture: illustrator, label: "Vector document thumbnail")
        try await checkOpener(store: store, capture: video, label: "Video thumbnail")

        try await withPreview(store: store, capture: pdfCapture, opener: {}) { hosting, _ in
            let pageControls = nodes(hosting).filter { ["Previous PDF page", "Next PDF page"].contains($0.label) }
            try expect(pageControls.isEmpty,
                       "The open-file PDF preview has no inaccessible inline pagination buttons")
        }
        try await withPreview(store: store, capture: pdfCapture, opener: nil) { hosting, _ in
            let next = try await find(hosting, label: "Next PDF page")
            let controls = nodes(hosting)
            try expect(!controls.contains { $0.identifier == "detail-preview-open-original" },
                       "An unconfigured PDF preview remains passive instead of inventing an open action")
            try expect(controls.contains { $0.label == "Previous PDF page" } && next.press(),
                       "Passive PDF previews retain usable native page navigation")
            await settle(hosting)
            let pdf = pdfView(in: hosting)
            let pageIndex = pdf?.currentPage.flatMap { pdf?.document?.index(for: $0) }
            try expect(pageIndex == 1,
                       "Passive PDF navigation still reaches the next page")
        }
        try await withPreview(store: store, capture: image, opener: nil) { hosting, _ in
            try expect(!nodes(hosting).contains { $0.identifier == "detail-preview-open-original" },
                       "A preview without an opener callback does not expose a dead button")
        }

        for capture in [image, pdfCapture] {
            try await withContent(TaskAttachmentPreview(store: store, capture: capture, height: 220)) { hosting, _ in
                let button = try await find(hosting, id: "task-preview-full-screen")
                let preview = try await find(hosting, id: "task-attachment-preview")
                try expect(button.label == "View full screen" && button.role == NSAccessibility.Role.button.rawValue,
                           "Task \(capture.kind.rawValue) has an explicit accessible full-screen button")
                try expect(button.frame.midX > preview.frame.midX && button.frame.midY < preview.frame.midY,
                           "Task \(capture.kind.rawValue) keeps its full-screen button at the preview's bottom right")
                try expect(!nodes(hosting).contains { ["Previous PDF page", "Next PDF page"].contains($0.label) },
                           "Inline task media has no inaccessible pagination controls or competing reading toolbar")
            }
        }

        let pdfReference = CapturePreviewFileReference.original(store: store, capture: pdfCapture)!
        var fullScreenCloses = 0
        try await withContent(TaskMediaFullScreenContent(file: pdfReference, kind: .pdf,
            onClose: { fullScreenCloses += 1 })) { hosting, _ in
            let next = try await find(hosting, label: "Next PDF page")
            try expect(next.press(), "The separate full-screen PDF reader retains page navigation")
            await settle(hosting)
            let pdf = pdfView(in: hosting)
            try expect(pdf?.currentPage.flatMap { pdf?.document?.index(for: $0) } == 1,
                       "The full-screen reader reaches PDF page two")
            let close = try await find(hosting, id: "task-full-screen-close")
            try expect(close.press(), "The full-screen reader exposes an accessible Close action")
            try expect(fullScreenCloses == 1, "Closing the reader calls its dismissal exactly once")
        }

        let corruptPDF = try fixture(store: store, kind: .pdf, filename: "Synthetic unreadable.pdf",
                                     data: Data("This is not a PDF document".utf8))
        let corruptReference = CapturePreviewFileReference.original(store: store, capture: corruptPDF)!
        try await withContent(TaskMediaFullScreenContent(file: corruptReference, kind: .pdf,
            onClose: {})) { hosting, _ in
            let failure = try await find(hosting, id: "task-full-screen-unavailable")
            try expect(failure.label.localizedCaseInsensitiveContains("could not be read"),
                       "An unreadable PDF shows a useful reader error instead of a blank page")
            try expect(pdfView(in: hosting) == nil,
                       "An unreadable PDF does not mount an empty PDFKit reader")
        }

        var invalidOpens = 0
        let note = Capture(kind: .text, originalText: "A synthetic plain note", title: "Plain note")
        let noOriginal = Capture(kind: .image, title: "Thumbnail without original")
        noOriginal.thumbnailRelativePath = "Previews/\(noOriginal.id.uuidString)/thumbnail.png"
        let invalidOriginal = Capture(kind: .image, attachmentRelativePath: "../outside.png",
                                      originalFilename: "outside.png", title: "Invalid attachment")
        for capture in [note, noOriginal, invalidOriginal] {
            try await withPreview(store: store, capture: capture, opener: { invalidOpens += 1 }) { hosting, _ in
                try expect(!nodes(hosting).contains { $0.identifier == "detail-preview-open-original" },
                           "\(capture.title) has no actionable file preview without an owned original")
            }
        }
        try expect(invalidOpens == 0, "Missing and invalid attachment metadata cannot invoke the file opener")

        // File existence is checked by the open action, not by view-body I/O.
        // An owned original that vanished still offers an action so AppState can
        // show its normal missing-file message rather than silently doing nothing.
        try FileManager.default.removeItem(at: store.root.appendingPathComponent(image.attachmentRelativePath!))
        try await checkOpener(store: store, capture: image, label: "Missing owned image")
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: DetailPreviewReminderClient()))
        try await withPreview(store: store, capture: image, opener: { state.openOriginal(image) }) { hosting, _ in
            let button = try await find(hosting, id: "detail-preview-open-original")
            try expect(button.press(), "A missing-file preview still reaches the normal open-original action")
            await settle(hosting)
            try expect(state.status?.severity == .error && !(state.status?.text.isEmpty ?? true),
                       "The normal open-original action reports a missing file instead of silently doing nothing")
            try expect(image.attachmentRelativePath != nil && image.title == "Synthetic preview.png",
                       "A failed open preserves the capture and its original metadata")
        }

        // Start the explicit button-launch cohort before any direct presenter
        // lifecycle call can change this process's initial activation state.
        try await projectPreviewReaderActions(root: root, defaults: defaults)

        // Exercise the actual reader lifecycle after the inactive fixtures.
        // It owns its window but never changes an underlying task window.
        let presenter = TaskMediaFullScreenPresenter()
        presenter.show(store: store, capture: pdfCapture, from: nil)
        guard let reader = presenter.window, let screen = reader.screen else {
            throw NSError(domain: "DetailPreviewInteractionTests", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "Full-screen reader did not open"])
        }
        try expect(reader.frame == screen.frame,
                   "The full-screen reader uses the complete originating display")
        reader.cancelOperation(nil)
        try expect(presenter.window == nil && reader.contentView == nil,
                   "Escape releases the reader window and its PDF content")
        presenter.show(store: store, capture: pdfCapture, from: nil)
        try expect(presenter.window != nil, "A closed full-screen reader can reopen cleanly")
        presenter.close(restoreFocus: false)
        try expect(presenter.window == nil, "Task navigation can close the reader without restoring focus")
        print("PASS: \(checks) detail-preview native open-action checks; no external app launched")
    }
}
