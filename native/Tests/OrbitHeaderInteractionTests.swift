import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class OrbitHeaderFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private final class OrbitHeaderNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main @MainActor
final class OrbitHeaderInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0

    private static func expect(_ condition: Bool, _ message: String) throws {
        checks += 1
        guard condition else { throw NSError(domain: "Orbit header QA", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func property(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private static func attribute(_ node: NSObject, _ key: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard node.responds(to: selector),
              (property(node, "accessibilityAttributeNames") as? [String])?.contains(key) == true else { return nil }
        return node.perform(selector, with: key as NSString)?.takeUnretainedValue()
    }

    private static func controls(in host: NSView) -> [String: NSObject] {
        var visited = Set<ObjectIdentifier>(), result = [String: NSObject]()
        func visit(_ element: Any) {
            guard let node = element as? NSObject, visited.insert(ObjectIdentifier(node)).inserted else { return }
            let id = (property(node, "accessibilityIdentifier") as? String) ?? (attribute(node, "AXIdentifier") as? String)
            if let id, result[id] == nil { result[id] = node }
            for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                for next in property(node, name) as? [Any] ?? [] { visit(next) }
            }
            for child in attribute(node, "AXChildren") as? [Any] ?? [] { visit(child) }
            if let view = node as? NSView { for child in view.subviews { visit(child) } }
        }
        visit(host)
        NSAccessibility.unignoredChildren(from: [host]).forEach(visit)
        return result
    }

    private static func frame(_ id: String, in elements: [String: NSObject]) throws -> CGRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard let node = elements[id], node.responds(to: selector) else {
            throw NSError(domain: "Orbit header QA", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing control \(id), available: \(elements.keys.sorted())"])
        }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(node.method(for: selector), to: Getter.self)(node, selector)
    }

    private static func press(_ id: String, in host: NSView) throws {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        let node = controls(in: host)[id]
        try expect(node?.responds(to: selector) == true, "A native action is available on \(id)")
        guard let node else { return }
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        let handled = unsafeBitCast(node.method(for: selector), to: Press.self)(node, selector)
        try expect(handled, "AppKit handled the action on \(id)")
    }

    private static func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
    }

    private static func writeSnapshot(of host: NSView, to url: URL) throws {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url, options: .atomic)
    }

    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = OrbitHeaderInteractionTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await Self.run()
                result = 0
                print("COMPLETE: OrbitHeaderInteractionTests finished every fixture and cleanup")
            }
            catch { fputs("Orbit header QA failed: \(error)\n", stderr) }
            NSApp.stop(nil)
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: false)
            }
        }
    }

    private static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DaBinOrbitHeader-\(UUID().uuidString)", isDirectory: true)
        let output = ProcessInfo.processInfo.environment["DABIN_ORBIT_HEADER_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/qa/orbit-header")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let name = "DaBinOrbitHeader.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name); try? fm.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Orbit header fixture must not read a clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: OrbitHeaderNotifications()), autoCapture: auto)
        defer { auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown() }
        let theme = ThemeSettings(defaults: defaults)
        theme.setWorkspaceStyle(.orbit)
        try expect(theme.workspaceStyle == .orbit, "Orbit is available in this native distribution")
        try state.workspace.createProject(name: "Brand identity", colorHex: "9566BF")
        let task = try store.createTask(text: "Review the mobile layout", reminderAt: nil)
        let text = try store.capture(text: "Check the spacing on the identity proof before handoff.")[0]
        let fileView = NSTextField(labelWithString: "Brand identity · Approved proof")
        fileView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        let pdf = try await store.importData(fileView.dataWithPDF(inside: fileView.bounds), filename: "Identity proof.pdf")
        state.openDaily()
        let window = OrbitHeaderFixtureWindow(contentRect: NSRect(x: -9000, y: -9000, width: 400, height: 650),
                                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(.light))
        host.frame = NSRect(origin: .zero, size: window.frame.size)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // SwiftUI enables its accessibility bridge on a query from an AX client.
        // Calling off the main actor lets this test's own application answer.
        _ = await Task.detached {
            let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows)
        }.value
        let wordmarkWidth = NSHostingView(rootView: DaBinLogo(variant: .compact)).fittingSize.width
        for width: CGFloat in [320, 400, 1024] {
            let size = CGSize(width: width, height: 640)
            window.setContentSize(size)
            host.frame = CGRect(origin: .zero, size: size)
            try await settle(host)
            var elements = controls(in: host)
            for _ in 0..<40 where elements["workspace-project-picker"] == nil {
                try await settle(host)
                elements = controls(in: host)
            }
            let logo = try frame("board-logo", in: elements), back = try frame("board-back", in: elements)
            try expect(wordmarkWidth > 0 && logo.width + 1 >= wordmarkWidth && logo.minX + wordmarkWidth <= back.minX + 1,
                       "Wordmark width \(wordmarkWidth) must fit the logo control \(logo) before Back \(back) at \(width)")
            let picker = try frame("workspace-project-picker", in: elements), field = try frame("global-search", in: elements)
            try expect(!picker.isEmpty && !field.isEmpty && field.minX >= picker.maxX - 1 &&
                       abs(field.midY - picker.midY) <= 5, "Search and picker must share one line at \(width)")
            let projects = try frame("primary-workspace", in: elements), tasks = try frame("primary-today", in: elements)
            let captions = try frame("primary-inbox", in: elements), mode = try frame("orbit-view-menu", in: elements)
            try expect(projects.minX < tasks.minX && tasks.minX < captions.minX && captions.maxX <= mode.minX + 2 &&
                       abs(projects.midY - captions.midY) < 2, "Three tabs and the current mode fit at \(width)")
            try expect(projects.maxY <= picker.minY + 2, "Primary tabs appear below the picker at \(width)")
            let chips = try CaptureFilter.orbitTypes.map { try frame("capture-filter-\($0.rawValue)", in: elements) }
            try expect(chips.allSatisfy { !$0.isEmpty && $0.maxY <= captions.minY + 2 }, "Caption type filters appear below tabs at \(width)")
            try expect(chips.last!.maxX <= window.frame.maxX + 2, "Visible filters fit the window at \(width)")
            try await writeAfterLayout(host, url: output.appendingPathComponent("captions-day-\(Int(width)).png"))
        }
        try await checkMenuClicks(in: host, window: window, state: state)
        try await checkCaptionSelection(in: host, first: pdf, second: text)
        try press("capture-filter-pdfs", in: host)
        try await settle(host)
        try expect(state.captionFilter == .pdfs && state.dailyCaptureSnapshot.captures.map(\.id) == [pdf.id],
                   "PDF filters the real Day receipt list")
        state.openWeekly()
        try await settle(host)
        try expect(state.weeklyCaptureSnapshot.days.count == 7 && state.weeklyCaptureSnapshot.visibleCaptures.map(\.id) == [pdf.id], "The same PDF appears only once across seven weekly dates")
        try await writeAfterLayout(host, url: output.appendingPathComponent("captions-week-1024.png"))
        state.updateOrbitSearch("proof")
        try expect(state.route == .search && state.filter == .all, "A new global query can find items of every type")
        try await settle(host)
        try press("capture-filter-pdfs", in: host)
        try await settle(host)
        try expect(state.filter == .pdfs, "The visible file-type chip refines an active global query")
        try press("primary-today", in: host)
        try await settle(host)
        try expect(state.route == .search && state.query == "proof" && state.orbitSearchDestination == .reminders, "Switching to Tasks preserves typed search and selects its return destination")
        state.updateOrbitSearch("")
        try expect(state.route == .reminders && state.query.isEmpty, "Clearing typed search reveals the selected Tasks tab")
        try pressAfterRoutingToCaptions(state, task: task, text: text, pdf: pdf)
        print("PASS: \(checks) native Orbit header, real control activation, filter, search return and responsive layout checks. \(output.path)")
    }

    /// Exercise the production header and full board through AppKit's event
    /// queue. Coordinates stay inside this fixture's offscreen window.
    private static func checkMenuClicks(in host: NSView, window: NSWindow, state: AppState) async throws {
        func click(_ point: CGPoint) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { throw CocoaError(.coderValueNotFound) }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(320))
            host.layoutSubtreeIfNeeded()
        }
        func clickControl(_ id: String) async throws {
            let rect = try frame(id, in: controls(in: host))
            try expect(!rect.isEmpty, "Menu control has a pointer target: " + id)
            try await click(window.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY)))
        }
        for width: CGFloat in [400, 1024] {
            window.setContentSize(CGSize(width: width, height: 640))
            try await settle(host)
            for (opener, marker) in [("orbit-view-menu", "timeline-mode-weekly"),
                                      ("board-more", "bubble-action-menu"),
                                      ("timeline-action-add", "new-menu-task"),
                                      ("workspace-project-picker", "project-picker-search")] {
                try await clickControl(opener)
                try expect(controls(in: host)[marker] != nil, "Pointer opens " + opener)
                try await click(CGPoint(x: width - 50, y: 18))
                try expect(controls(in: host)[marker] == nil && state.route == .daily,
                           "An outside click closes \(opener) at \(width) points and preserves the current screen")
            }
            try await clickControl("timeline-action-add")
            try await clickControl("orbit-view-menu")
            let swapped = controls(in: host)
            try expect(swapped["new-menu-task"] == nil && swapped["timeline-mode-weekly"] != nil,
                       "Clicking a second toolbar menu replaces the first in one click")
            try await clickControl("orbit-view-menu")
            try expect(controls(in: host)["timeline-mode-weekly"] == nil, "A second click on the trigger closes its menu")
        }
    }

    private static func checkCaptionSelection(in host: NSView, first: Capture, second: Capture) async throws {
        let firstID = "caption-select-" + first.id.uuidString, secondID = "caption-select-" + second.id.uuidString
        var elements = controls(in: host)
        try expect(elements["caption-selection-count"] == nil && elements["caption-select-all"] == nil
                   && elements[firstID] != nil && elements[secondID] != nil, "Idle cards keep their selection dots without a count row")
        try press(firstID, in: host)
        try await settle(host)
        elements = controls(in: host)
        let actions = ["caption-selection-count", "caption-select-all", "caption-copy-selected",
                       "caption-export-selected", "caption-delete-selected", "caption-archive-selected"]
        try expect(actions.allSatisfy { elements[$0] != nil }, "Selecting a card reveals all native bulk actions")
        try press("caption-select-all", in: host)
        try await settle(host)
        elements = controls(in: host)
        try expect([firstID, secondID].allSatisfy { id in
            guard let node = elements[id] else { return false }
            return (property(node, "accessibilityValue") as? String ?? attribute(node, "AXValue") as? String) == "Selected"
        }, "Select all checks each card shown")
        try press("caption-clear-selection", in: host)
        try await settle(host)
        try expect(controls(in: host)["caption-selection-actions"] == nil, "Clearing the last selection removes the bulk toolbar")
    }

    private static func writeAfterLayout(_ host: NSView, url: URL) async throws {
        try await settle(host)
        try writeSnapshot(of: host, to: url)
    }

    private static func pressAfterRoutingToCaptions(_ state: AppState, task: Capture, text: Capture, pdf: Capture) throws {
        state.selectOrbitDestination(.inbox)
        state.filter = .text
        try expect(state.inboxCaptions.map(\.id) == [text.id], "All captures uses the same exact type predicate")
        state.filter = .all
        let ids = Set(state.inboxCaptions.map(\.id))
        try expect(ids.contains(text.id) && ids.contains(pdf.id) && !ids.contains(task.id), "All captures excludes tasks")
    }
}
