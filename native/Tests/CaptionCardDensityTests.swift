import AppKit
import ApplicationServices
import CryptoKit
import ImageIO
import SwiftUI

@MainActor private final class CaptionDensityWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private final class CaptionDensityReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Real lobby cards, synthetic files, actual asynchronous decoding and native
/// controls. Never opens external applications or reads the personal archive.
@main @MainActor private final class CaptionCardDensityTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private static var checks = 0
    private static var reports: [[String: Any]] = []
    private static var seenNativeIDs = Set<String>()

    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared, delegate = CaptionCardDensityTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
                print("PASS: \(Self.checks) native caption density, preview fitting, selection, opening and original-preservation checks")
                print("COMPLETE: CaptionCardDensityTests finished every fixture and cleanup")
            } catch { fputs("Caption density QA: \(error.localizedDescription)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !condition() { throw NSError(domain: "CaptionCardDensityTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func frame(_ node: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard node.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(node.method(for: selector), to: Getter.self)(node, selector)
    }

    private static func nodes(_ host: NSView, id: String) -> [NSObject] {
        var found: [NSObject] = [], seen = Set<ObjectIdentifier>()
        func visit(_ value: Any, depth: Int) {
            guard depth < 65, let node = value as? NSObject,
                  seen.insert(ObjectIdentifier(node)).inserted else { return }
            let selector = NSSelectorFromString("accessibilityIdentifier")
            var identifier = node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() as? String : nil
            if identifier == nil, node.responds(to: NSSelectorFromString("accessibilityAttributeValue:")) {
                identifier = node.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: "AXIdentifier" as NSString)?.takeUnretainedValue() as? String
            }
            if let identifier { seenNativeIDs.insert(identifier) }
            if identifier == id { found.append(node) }
            for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                let selector = NSSelectorFromString(name)
                if node.responds(to: selector), let children = node.perform(selector)?.takeUnretainedValue() as? [Any] {
                    children.forEach { visit($0, depth: depth + 1) }
                }
            }
            if node.responds(to: NSSelectorFromString("accessibilityAttributeValue:")),
               let children = node.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: "AXChildren" as NSString)?.takeUnretainedValue() as? [Any] {
                children.forEach { visit($0, depth: depth + 1) }
            }
            if let view = node as? NSView { view.subviews.forEach { visit($0, depth: depth + 1) } }
        }
        visit(host, depth: 0)
        NSAccessibility.unignoredChildren(from: [host]).forEach { visit($0, depth: 0) }
        return found
    }

    private static func find(_ host: NSView, id: String) async throws -> NSObject {
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if let node = nodes(host, id: id).filter({ !frame($0).isEmpty }).max(by: {
                frame($0).width * frame($0).height < frame($1).width * frame($1).height
            }) { return node }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "CaptionCardDensityTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Missing native target: " + id + "; host=" + String(describing: host.bounds) + "; IDs=" + seenNativeIDs.sorted().joined(separator: ",")])
    }

    private static func press(_ node: NSObject) throws {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try expect(node.responds(to: selector), "Native action remains pressable")
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        try expect(unsafeBitCast(node.method(for: selector), to: Action.self)(node, selector), "Native action dispatch succeeds")
    }

    private static func png(width: Int, height: Int) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.systemBlue.cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.systemYellow.cgColor); context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height / 4))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        try expect(CGImageDestinationFinalize(destination), "Synthetic image encodes")
        return data as Data
    }

    private static func snapshot(_ host: NSView, window: NSWindow, card: NSRect, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["DABIN_CAPTION_DENSITY_OUTPUT"] else { return }
        let folder = URL(fileURLWithPath: directory); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rect = host.convert(window.convertFromScreen(card), from: nil).insetBy(dx: -5, dy: -5).intersection(host.bounds)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { return }
        host.cacheDisplay(in: rect, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try data.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
    }

    private static func paintedImage(_ host: NSView, window: NSWindow, preview: NSRect) throws -> NSRect {
        let rect = host.convert(window.convertFromScreen(preview), from: nil)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { return .zero }
        host.cacheDisplay(in: rect, to: bitmap)
        var minX = bitmap.pixelsWide, minY = bitmap.pixelsHigh, maxX = -1, maxY = -1
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let blue = color.redComponent < 0.5 && color.blueComponent > 0.75
                    && color.blueComponent - color.redComponent > 0.35 && color.greenComponent > 0.2
                let yellow = color.redComponent > 0.7 && color.greenComponent > 0.6 && color.blueComponent < 0.4
                if blue || yellow { minX = min(minX,x); minY = min(minY,y); maxX = max(maxX,x); maxY = max(maxY,y) }
            }
        }
        guard maxX >= minX, maxY >= minY else { return .zero }
        let scale = CGFloat(bitmap.pixelsWide) / preview.width
        return NSRect(x: preview.minX + CGFloat(minX) / scale, y: preview.minY + CGFloat(minY) / scale,
                      width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCaptionDensity-" + UUID().uuidString)
        let suite = "DaBin.CaptionDensity." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "fetchLinkPreviews")
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Density fixture must not read the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: CaptionDensityReminders()),
            autoCapture: auto, captureClipboard: CaptureClipboardService { _ in false }, workspaceZoom: WorkspaceZoomSettings(defaults: defaults),
            aiWorkSync: AIWorkSyncController(store: store, defaults: defaults))
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        let binary = try await store.importData(Data([0, 1, 2, 3]), filename: "Saved reference.bin")
        binary.previewState = "unavailable"
        let broken = try await store.importData(Data("Invalid image fixture".utf8), filename: "Unavailable image.png")
        broken.previewState = "unavailable"
        let document = try await store.importData(Data("Synthetic document".utf8), filename: "Meeting notes.docx")
        document.indexedText = "A short readable document excerpt."
        let portrait = try await store.importData(png(width: 300, height: 600), filename: "Portrait.png")
        let panorama = try await store.importData(png(width: 800, height: 200), filename: "Panorama.png")
        let text = try store.capture(text: "Keep the meeting notes together.")[0]
        let examples: [(String, Capture)] = [("binary", binary), ("broken-image", broken), ("document", document),
            ("portrait", portrait), ("panorama", panorama), ("text", text)]
        let configurations: [(CGFloat, DaBinTextSize)] = [(260, .standard), (380, .standard), (260, .extraLarge)]
        for style in [WorkspaceStyle.orbit, .devin, .classic, .bubble] {
            for dark in [false, true] {
                for (width, textSize) in configurations {
                    var heights: [String: CGFloat] = [:]
                    for (name, capture) in examples {
                        let tag = "\(style.rawValue)-\(dark ? "dark" : "light")-\(Int(width))-\(textSize.rawValue)-\(name)"
                        let selection = CaptionSelection()
                        let original = store.managedURL(for: capture).flatMap { try? Data(contentsOf: $0) }
                        let metadata = (capture.title, capture.originalFilename, capture.attachmentRelativePath)
                        let view = VStack(alignment: .leading, spacing: 0) {
                            CaptureRow(state: state, capture: capture, featured: false, compactCaptionLayout: true)
                        }.padding(12).frame(width: width + 24, height: 650, alignment: .topLeading)
                            .background(Palette.background).environment(\.daBinWorkspaceStyle, style)
                            .environment(\.captionSelection, selection).daBinTextSize(textSize)
                            .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2)
                            .preferredColorScheme(dark ? .dark : .light)
                            .transaction { $0.animation = nil; $0.disablesAnimations = true }
                            .accessibilityElement(children: .contain).accessibilityIdentifier("caption-density-fixture")
                        let host = NSHostingView(rootView: view); host.sizingOptions = []; host.frame = NSRect(x: 0, y: 0, width: width + 24, height: 650)
                        let window = CaptionDensityWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width + 24, height: 650),
                            styleMask: .borderless, backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false; window.contentView = host
                        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); host.appearance = window.appearance
                        window.orderBack(nil); window.displayIfNeeded()
                        defer { window.orderOut(nil); window.contentView = nil; window.close() }
                        _ = await Task.detached {
                            var windows: CFTypeRef?
                            return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &windows)
                        }.value
                        try await Task.sleep(for: .milliseconds(90)); host.layoutSubtreeIfNeeded()
                        if name == "binary" { try snapshot(host, window: window, card: window.convertToScreen(host.bounds), name: "diagnostic-host-" + tag) }
                        let id = capture.id.uuidString
                        let media = name == "text" ? nil : try await find(host, id: "card-media-open-" + id)
                        try await Task.sleep(for: .milliseconds(60)); host.layoutSubtreeIfNeeded()
                        let card = frame(try await find(host, id: "capture-card-" + id)), preview = media.map(frame) ?? .zero
                        try snapshot(host, window: window, card: card, name: tag)
                        reports.append(["case": tag, "cardWidth": card.width, "cardHeight": card.height, "previewWidth": preview.width, "previewHeight": preview.height])
                        if let directory = ProcessInfo.processInfo.environment["DABIN_CAPTION_DENSITY_OUTPUT"] {
                            try JSONSerialization.data(withJSONObject: reports, options: [.prettyPrinted, .sortedKeys])
                                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("metrics.json"), options: .atomic)
                        }
                        print("DENSITY \(tag): card=\(card.size), preview=\(preview.size)")
                        try expect(card.width > 32 && card.width <= width + 1 && card.height < 600, "\(tag): card stays inside its native column")
                        if ["binary", "broken-image", "document"].contains(name) {
                            try expect(preview.height < (textSize == .extraLarge ? 115 : 85), "\(tag): no preview or short document must not reserve a tall image canvas")
                        }
                        if name == "portrait" || name == "panorama" {
                            let ratio: CGFloat = name == "portrait" ? 0.5 : 4
                            let painted = try paintedImage(host, window: window, preview: preview)
                            print("PAINTED \(tag): \(painted), preview=\(preview), card=\(card)")
                            try snapshot(host, window: window, card: preview, name: "preview-" + tag)
                            try expect(!painted.isEmpty && abs(painted.width / painted.height - ratio) < 0.15,
                                "\(tag): actual retained image pixels keep their full aspect ratio")
                            try expect(preview.height - painted.height < 32,
                                "\(tag): preview does not reserve a tall blank canvas around the actual pixels")
                            try expect(abs(painted.midX - card.midX) < 3, "\(tag): preview stays centered")
                        }
                        let select = try await find(host, id: "caption-select-" + id), more = try await find(host, id: "capture-more-" + id)
                        for node in [select, more] {
                            let rect = frame(node)
                            try expect(rect.width >= 31.5 && rect.height >= 31.5 && card.insetBy(dx: -1, dy: -1).contains(rect), "\(tag): selection and More keep usable targets inside the card")
                        }
                        try expect(!frame(select).insetBy(dx: 1, dy: 1).intersects(frame(more)), "\(tag): compact controls remain separate")
                        if name == "text", width == 380, style.usesRoundedSurfaces, textSize == .standard {
                            var commands = ["capture-copy-", "capture-convert-to-task-", "capture-trash-"]
                            if LocalAssistancePreference.isEnabled() { commands.append("find-caption-actions-") }
                            else {
                                try expect(nodes(host, id: "find-caption-actions-" + id).isEmpty,
                                    "AI actions remain absent without Apple Intelligence consent")
                            }
                            var targets: [NSRect] = []
                            for command in commands { targets.append(frame(try await find(host, id: command + id))) }
                            try expect(targets.allSatisfy { $0.width >= 31 && $0.height >= 31
                                && abs($0.midY - targets[0].midY) < 2 },
                                "\(tag): the available compact actions retain full targets on one row")
                        }
                        try press(select); try expect(selection.selectedIDs == [capture.id], "\(tag): native selection still works")
                        try press(select); try expect(selection.selectedIDs.isEmpty, "\(tag): native deselection still works")
                        let open = try await find(host, id: name == "text" ? "capture-open-" + id : "card-media-open-" + id)
                        try press(open); try expect(state.route == .detail && state.selectedCapture?.id == capture.id, "\(tag): preview/content still opens the correct card")
                        state.back()
                        try expect(capture.title == metadata.0 && capture.originalFilename == metadata.1 && capture.attachmentRelativePath == metadata.2, "\(tag): layout and opening preserve metadata")
                        if let original, let url = store.managedURL(for: capture) {
                            try expect((try? Data(contentsOf: url)) == original, "\(tag): exact original bytes are preserved")
                        }
                        heights[name] = card.height
                    }
                    try expect(heights["portrait"]! - heights["binary"]! > 110,
                        "No-preview card is substantially smaller than a card with a real portrait preview")
                }
            }
        }
    }
}
