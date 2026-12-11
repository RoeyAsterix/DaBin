import AppKit
import ApplicationServices
import SwiftUI

@MainActor private struct SearchDesignReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}
@MainActor private final class SearchDesignWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}
@MainActor private struct SearchDesignContent: View {
    @ObservedObject var state: AppState
    @ObservedObject var theme: ThemeSettings
    var body: some View {
        SearchScreen(state: state).background(Palette.background)
            .environment(\.daBinAccent, theme.accent)
            .environment(\.daBinSearchHighlightHex, theme.searchHighlightHex)
            .environment(\.daBinWorkspaceStyle, theme.workspaceStyle).daBinTextSize(theme.textSize)
            .preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
    }
}
@main @MainActor final class SmartSearchUITests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        let app = NSApplication.shared, delegate = SmartSearchUITests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }; exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                for width in [CGFloat(380), 740, 1_200] { try await Self.run(width: width, large: false) }
                try await Self.run(width: 380, large: true)
                print("PASS: native smart-search chips, clear filters, ranking, persisted live highlight colors, 380/740/1200pt and 140% text")
                print("COMPLETE: SmartSearchUITests finished every fixture and cleanup")
                result = 0
            } catch { fputs("Smart Search UI QA: \(error.localizedDescription)\n", stderr) }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        }
    }
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(errorDescription: message) }
    }
    static func nodes(_ root: Any) -> [NSObject] {
        var result: [NSObject] = [], seen = Set<ObjectIdentifier>()
        func visit(_ value: Any) {
            guard let node = value as? NSObject, seen.insert(ObjectIdentifier(node)).inserted else { return }
            result.append(node)
            for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                let selector = NSSelectorFromString(key)
                if node.responds(to: selector), let values = node.perform(selector)?.takeUnretainedValue() as? [Any] { values.forEach(visit) }
            }
            if let view = node as? NSView { view.subviews.forEach(visit) }
        }
        visit(root)
        if let view = root as? NSView { NSAccessibility.unignoredChildren(from: [view]).forEach(visit) }
        return result
    }
    static func node(_ id: String, in host: NSView) throws -> NSObject {
        let selector = NSSelectorFromString("accessibilityIdentifier")
        guard let found = nodes(host).first(where: { $0.responds(to: selector) && ($0.perform(selector)?.takeUnretainedValue() as? String) == id }) else {
            let available = nodes(host).compactMap { item -> String? in
                guard item.responds(to: selector) else { return nil }
                return item.perform(selector)?.takeUnretainedValue() as? String
            }
            let evidence = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-SearchUI-failure-"+UUID().uuidString+".png")
            if let picture = try? bitmap(host), let png = picture.representation(using: .png, properties: [:]) { try? png.write(to: evidence) }
            throw Failure(errorDescription: "Missing native search control: "+id+"; IDs: "+available.joined(separator: ", ")+"; screenshot: "+evidence.path)
        }
        return found
    }
    static func press(_ id: String, in host: NSView) throws {
        let control = try node(id, in: host), selector = NSSelectorFromString("accessibilityPerformPress")
        guard control.responds(to: selector) else { throw Failure(errorDescription: "Search control is not pressable: "+id) }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        _ = unsafeBitCast(control.method(for: selector), to: Action.self)(control, selector)
    }
    static func settle(_ host: NSView) async throws {
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); try await Task.sleep(for: .milliseconds(60)) }
    }
    static func bitmap(_ host: NSView) throws -> NSBitmapImageRep {
        let scale = host.window?.backingScaleFactor ?? 2
        guard let raw = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: max(1, Int((host.bounds.width * scale).rounded())),
            pixelsHigh: max(1, Int((host.bounds.height * scale).rounded())),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let value = raw.retagging(with: .sRGB) else {
            throw Failure(errorDescription: "Cannot create sRGB search evidence")
        }
        value.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: value); return value
    }
    static func colorPixels(_ bitmap: NSBitmapImageRep, green: Bool) -> Int {
        var count = 0
        for y in stride(from: 0,to: bitmap.pixelsHigh,by: 2) {
            for x in stride(from: 0,to: bitmap.pixelsWide,by: 2) {
                guard let color = bitmap.colorAt(x: x,y: y)?.usingColorSpace(.sRGB) else { continue }
                if green ? (color.greenComponent > 0.7 && color.redComponent < 0.15 && color.blueComponent > 0.4 && color.blueComponent < 0.65)
                    : (color.blueComponent > 0.9 && color.greenComponent > 0.7 && color.redComponent < 0.4) { count += 1 }
            }
        }
        return count
    }
    static func run(width: CGFloat, large: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-SmartSearchUI-"+UUID().uuidString)
        let suite = "DaBin.SmartSearchUI."+UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let date = Date()
        let pdf = Capture(capturedAt: date, kind: .pdf, originalFilename: "Launch brief.pdf", title: "Launch brief")
        let text = Capture(capturedAt: date.addingTimeInterval(-120), kind: .text, originalText: "Notes for the launch brief", title: "Notes")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = try CaptureRepository(root: root); try repository.save([pdf,text])
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let images = LocalImageSearchController(storeRoot: root, defaults: defaults,
            modelRoot: root.appendingPathComponent("models"), cacheURL: root.appendingPathComponent("vectors.sqlite"))
        let state = AppState(store: store, previews: previews, imageSearch: images, reminders: ReminderService(store: store, client: SearchDesignReminderClient()))
        defer { previews.shutdown(); state.autoCapture.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        state.searchEverything(); state.query = "launch pdf"
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        let environment = ProcessInfo.processInfo.environment
        let style = environment["DABIN_QA_WORKSPACE_STYLE"].flatMap(WorkspaceStyle.init(rawValue:)) ?? .orbit
        let dark = environment["DABIN_QA_COLOR_SCHEME"] == "dark"
        // Explicitly include the local-only Bubble persona in UI qualification.
        theme.setWorkspaceStyle(style); theme.setDarkMode(dark)
        theme.setSearchHighlightHex("44CCFF"); if large { theme.setTextSize(.extraLarge) }
        let host = NSHostingView(rootView: SearchDesignContent(state: state, theme: theme)); host.sizingOptions = []
        let frame = NSRect(x: -20_000,y: -20_000,width: width,height: 730)
        let window = SearchDesignWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        print("THEME: \(style.rawValue) \(dark ? "dark" : "light") search at \(Int(width))pt")
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false; window.contentView = host; host.frame = NSRect(origin: .zero,size: frame.size)
        window.setFrame(frame, display: true); window.orderFront(nil); defer { window.orderOut(nil); window.close() }
        // Asking for this fixture process's own windows activates SwiftUI's
        // native accessibility tree; no other application is inspected.
        _ = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows).rawValue
        }.value
        try await settle(host)
        _ = try node("search-result-order", in: host)
        _ = try node("search-order-best", in: host)
        _ = try node("search-date-column-best-matches", in: host)
        _ = try node("search-chip-inferred-type", in: host)
        try expect(state.rankedSearchItems.count == 1 && state.rankedSearchItems.first?.captureEntry?.id == pdf.id, "Inferred type must apply to the actual result cards")
        let first = try bitmap(host)
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DABIN_SEARCH_DESIGN_QA_OUTPUT"] ?? "build/qa/smart-search-design")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try first.representation(using: .png,properties: [:])!.write(to: output.appendingPathComponent("search-\(Int(width))-\(large ? 140 : 100).png"))
        try expect(colorPixels(first,green: false) > 15, "Matching text must visibly use the chosen blue highlight")
        try press("search-order-date", in: host); try await settle(host)
        try expect(!state.searchBestMatches, "The native By date control must select chronological mode")
        _ = try node("search-date-column-"+pdf.captureDay, in: host)
        try press("search-order-best", in: host); try await settle(host)
        try expect(state.searchBestMatches, "The native Best matches control must restore ranked mode")
        _ = try node("search-date-column-best-matches", in: host)
        try press("search-image-setup", in: host); try await settle(host)
        _ = try node("search-image-download", in: host)
        let setup = try bitmap(host)
        try setup.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("image-setup-\(Int(width))-\(large ? 140 : 100).png"))
        try expect(!images.downloading && !images.enabled, "Viewing setup must not download or enable the model")
        try press("search-image-later", in: host); try await settle(host)
        try press("search-chip-inferred-type", in: host); try await settle(host)
        try expect(state.smartSearch.facets.isEmpty && state.query == "launch" && state.rankedSearchItems.count == 2, "Removing an inferred chip preserves words and refreshes results")
        state.query = "launch pdf"; try await settle(host)
        try press("search-clear-filters", in: host); try await settle(host)
        try expect(state.query == "launch" && state.smartSearch.facets.isEmpty, "Clear filters must also clear inferred chips without clearing the searched word")
        theme.setSearchHighlightHex("00CC88"); try await settle(host)
        let greenBitmap = try bitmap(host)
        try expect(colorPixels(greenBitmap,green: true) > 15, "Appearance highlight changes must reach mounted result cards")
        state.query = ""; try await settle(host)
        let clearedBitmap = try bitmap(host)
        try expect(colorPixels(clearedBitmap,green: true) == 0 && colorPixels(clearedBitmap,green: false) == 0,
                   "Clearing the query removes both highlight colors; unrelated chrome cannot satisfy the pixel oracle")
    }
}
