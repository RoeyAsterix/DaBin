import AppKit
import ApplicationServices
import SwiftUI

@MainActor private struct NotebookFixtureNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

/// Exercises the real settings card with synthetic PDFs and own-window AX
/// actions. No personal library, folder picker, clipboard or network is used.
@main @MainActor
private final class ReMarkableSettingsTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = ReMarkableSettingsTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
                print("COMPLETE: ReMarkableSettingsTests finished every fixture and cleanup")
            }
            catch { fputs("reMarkable settings QA: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ text: String) throws {
        checks += 1
        if !value() { throw NSError(domain: "ReMarkableSettingsTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: text]) }
    }

    private static func attribute(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
    }

    private static func legacy(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (attribute(object, "accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }

    private static func find(_ root: NSObject, id: String) -> NSObject? {
        var seen: Set<ObjectIdentifier> = []
        var queue: [NSObject] = [root] + NSAccessibility.unignoredChildren(from: [root]).compactMap { $0 as? NSObject }
        var offset = 0
        while offset < queue.count, offset < 3_000 {
            let object = queue[offset]; offset += 1
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            if (attribute(object, "accessibilityIdentifier") as? String ?? legacy(object, "AXIdentifier") as? String) == id { return object }
            for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                queue += (attribute(object, key) as? [NSObject]) ?? []
            }
            queue += (legacy(object, "AXChildren") as? [NSObject]) ?? []
            queue += (object as? NSView)?.subviews ?? []
        }
        if id == "remarkable-connect" {
            print("Settings AX diagnostics: \(queue.count) objects, \((root as? NSView)?.frame ?? .zero), identifiers: \(queue.compactMap { attribute($0, "accessibilityIdentifier") as? String ?? legacy($0, "AXIdentifier") as? String })")
        }
        return nil
    }

    private static func press(_ object: NSObject?) -> Bool {
        guard let object else { return false }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }

    private static func frame(_ object: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    private static func toggleDisclosure(_ object: NSObject?) -> Bool {
        guard let object else { return false }
        if press(object) { return true }
        // SwiftUI can expose the identifier on a group containing the native
        // disclosure triangle. Activate that same user-facing control.
        var queue: [NSObject] = [object], seen = Set<ObjectIdentifier>(), offset = 0
        while offset < queue.count, offset < 100 {
            let node = queue[offset]; offset += 1
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            let role = attribute(node, "accessibilityRole") as? String ?? legacy(node, "AXRole") as? String
            if role == "AXDisclosureTriangle", press(node) { return true }
            queue += (attribute(node, "accessibilityChildren") as? [NSObject]) ?? []
            queue += (legacy(node, "AXChildren") as? [NSObject]) ?? []
        }
        return false
    }

    private static func warningNode(_ root: NSObject, role expectedRole: String) -> NSObject? {
        var queue: [NSObject] = [root], seen = Set<ObjectIdentifier>(), offset = 0
        while offset < queue.count, offset < 3_000 {
            let node = queue[offset]; offset += 1
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            let role = attribute(node, "accessibilityRole") as? String ?? legacy(node, "AXRole") as? String
            let identifier = attribute(node, "accessibilityIdentifier") as? String ?? legacy(node, "AXIdentifier") as? String
            // SwiftUI propagates the outer warning container's identifier to
            // its disclosure/scroll nodes on some macOS versions. Keep the
            // exact warning identity and select the real native control role.
            if role == expectedRole && ["remarkable-error", "remarkable-error-details", "remarkable-error-scroll"].contains(identifier ?? "") {
                return node
            }
            for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                queue += (attribute(node, key) as? [NSObject]) ?? []
            }
            queue += (legacy(node, "AXChildren") as? [NSObject]) ?? []
        }
        return nil
    }

    private static func warningExpanded(_ root: NSObject) -> Bool? {
        guard let node = warningNode(root, role: "AXDisclosureTriangle") else { return nil }
        return (attribute(node, "accessibilityValue") as? NSNumber)?.boolValue
    }

    private static func settle(_ view: NSView) async {
        for _ in 0..<4 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
        view.displayIfNeeded()
    }

    private static func pdf(_ url: URL, text: String) throws {
        var media = CGRect(x: 0, y: 0, width: 600, height: 800)
        guard let consumer = CGDataConsumer(url: url as CFURL), let context = CGContext(consumer: consumer, mediaBox: &media, nil) else {
            throw NSError(domain: "ReMarkableSettingsTests", code: 0)
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(media)
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        context.fill(CGRect(x: 40, y: 650, width: CGFloat(120 + text.count), height: 10))
        context.endPDFPage(); context.closePDF()
    }

    private static func checkNotebookInProjects(store: CaptureStore, capture: Capture, project: String) async throws {
        func projectScrollView(in view: NSView) -> NSScrollView? {
            // The card column may use native lazy rows instead of NSTableView.
            // Read its real clip/scroller; do not infer behavior from a missing
            // table or from unrelated nested document readers.
            func contentsColumn(in current: NSView) -> NSScrollView? {
                if let viewport = current as? WorkspaceLazyViewportView,
                   viewport.logicalRowIDs.contains("capture:" + capture.id.uuidString) {
                    return viewport.scrollView
                }
                if let table = current as? NSTableView { return table.enclosingScrollView }
                return current.subviews.lazy.compactMap { contentsColumn(in: $0) }.first
            }
            if let column = contentsColumn(in: view) { return column }

            // Orbit's lobby is a plain SwiftUI ScrollView. Match its actual
            // mounted viewport to the semantic board containing this notebook,
            // rather than requiring a bounded Contents-column marker there.
            guard let window = view.window,
                  let board = find(view, id: "orbit-project-board"),
                  find(view, id: "project-card-capture:" + capture.id.uuidString) != nil else { return nil }
            let boardFrame = frame(board)
            guard !boardFrame.isEmpty else { return nil }
            var candidates: [NSScrollView] = []
            func visit(_ current: NSView) {
                if let scroll = current as? NSScrollView, scroll.window === window,
                   scroll.isDescendant(of: view), !scroll.isHiddenOrHasHiddenAncestor {
                    let screenFrame = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
                    if !screenFrame.isEmpty && boardFrame.insetBy(dx: -1, dy: -1).contains(screenFrame) {
                        candidates.append(scroll)
                    }
                }
                current.subviews.forEach(visit)
            }
            visit(view)
            // Ambiguous nested readers must fail the lookup, not accidentally
            // satisfy a scrollbar assertion using another document's viewport.
            return candidates.count == 1 ? candidates[0] : nil
        }
        let suite = "DaBin.QA.NotebookProject." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = ApplicationCoordinator(store: store, defaults: defaults, notificationClient: NotebookFixtureNotifications())
        defer { app.shutdown() }
        let state = app.state, panel = app.corners.board, host = app.corners.captureHostingView
        app.theme.setWorkspaceStyle(.classic)
        state.isBoardVisible = true
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        app.corners.appFrame.setVisible(true)
        defer { panel.orderOut(nil) }

        state.openCapture(capture.id)
        let size = CGSize(width: 760, height: 604)
        try expect(app.corners.setDefaultWorkspaceSize(size) == size, "Appearance applies a 760 × 604 workspace to the real panel")
        for pass in 0..<3 {
            await settle(host)
            try expect(press(find(host, id: "primary-workspace")), "The Projects tab accepts the return from notebook detail")
            try expect(state.navigateProject(project), "The imported notebook's project can be opened")
            state.navigateWorkspaceMode(.collection)
            await settle(host)
            try expect(panel.frame.size == size && state.route == .library, "The project grid settles at its saved size")
            let scroller = projectScrollView(in: host)
            try expect(scroller?.window === panel && (scroller?.scrollerStyle != .legacy || scroller?.autohidesScrollers == false),
                "A legacy scrollbar keeps its gutter as media cards approach the viewport height")
            if pass == 0, let scroller {
                scroller.scrollerStyle = .overlay
                try expect(scroller.scrollerStyle == .overlay && scroller.autohidesScrollers,
                    "Switching to overlay scrollbars restores automatic hiding immediately")
                // A SwiftUI update may now reapply this Mac's preferred style.
                // Exercise that transition without changing the user's preference.
                await settle(host)
                try expect(scroller.autohidesScrollers == (scroller.scrollerStyle == .overlay),
                    "After layout, scrollbar behavior matches the effective native style")
                scroller.scrollerStyle = .legacy
                await settle(host)
                try expect(!scroller.autohidesScrollers, "Switching back to legacy scrollbars reserves their gutter")
                app.theme.setWorkspaceStyle(.orbit)
                await settle(host)
                let orbitScroller = projectScrollView(in: host)
                try expect(scroller.autohidesScrollers && orbitScroller?.window === panel
                           && orbitScroller?.autohidesScrollers == true,
                    "Orbit releases the Classic gutter without overriding native scrollbar behavior")
                app.theme.setWorkspaceStyle(.classic)
                await settle(host)
                if app.theme.offersBubbleStyle {
                    app.theme.setWorkspaceStyle(.bubble)
                    await settle(host)
                    try expect(scroller.autohidesScrollers, "Bubble releases the Classic gutter")
                    app.theme.setWorkspaceStyle(.classic)
                    await settle(host)
                }
            }
            let itemID = "capture:" + capture.id.uuidString
            var presentation = state.projectPresentation[project] ?? ProjectNavigationPresentation()
            presentation.previewedItemID = itemID
            state.projectPresentation[project] = presentation
            await settle(host)
            try expect(press(find(host, id: "project-details-" + itemID)), "The notebook card opens from the native project grid")
            await settle(host)
            try expect(state.route == .detail && state.selectedCapture?.id == capture.id, "The saved PDF opens in the full reader")
            try expect(scroller?.autohidesScrollers == true, "Closing Projects restores native scrollbar behavior")
        }
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinReMarkableUI-\(UUID())")
        let library = root.appendingPathComponent("Exports")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("Store"))
        let workspace = WorkspaceStore(root: store.root)
        let sync = ReMarkableSyncController(store: store)
        defer { sync.stop(); store.cancelArchiveRepair() }
        var viewRequests = 0
        let content = ReMarkableSettingsSection(sync: sync, workspace: workspace, showNotes: { viewRequests += 1 })
            .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.background)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 560)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 560),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)
        // Prime only this fixture's lazy SwiftUI accessibility server. Keep
        // MainActor free while AppKit responds to the server request.
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "The fixture exposes its own native accessibility hierarchy")
        await settle(host)
        if let folder = ProcessInfo.processInfo.environment["DABIN_QA_ARTIFACT_ROOT"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent("remarkable-disconnected.png"))
        }
        try expect(find(host, id: "remarkable-connect") != nil, "Disconnected settings offer an explicit folder grant")
        try expect(find(host, id: "remarkable-disconnect") == nil, "Disconnected settings hide connected-only actions")
        try expect(!sync.isConnected && store.captures.isEmpty, "Displaying settings never reads or imports a library")
        let source = library.appendingPathComponent("Meeting notes.pdf")
        try pdf(source, text: "Initial fictional notes")
        let project = "Print studio"
        try workspace.createProject(name: project, colorHex: "397969")
        sync.selectedProject = project
        try sync.connect(folder: library)
        await sync.waitForSync()
        await settle(host)
        try expect(sync.isConnected && store.captures.count == 1, "The real settings observer receives the completed PDF import")
        try expect(find(host, id: "remarkable-sync-now") != nil && find(host, id: "remarkable-project") != nil,
            "Connected settings expose refresh and destination controls")
        try expect(find(host, id: "remarkable-last-sync") != nil, "The user can see the last completed check")
        try expect(press(find(host, id: "remarkable-view-notes")) && viewRequests == 1,
            "View notes provides a native action to find older imported notebooks")
        let originalID = store.captures.first!.id
        let originalPath = store.captures.first!.attachmentRelativePath
        try pdf(source, text: "A longer revised fictional meeting note for sync")
        try expect(press(find(host, id: "remarkable-sync-now")), "The visible Sync now button accepts native accessibility activation")
        await sync.waitForSync()
        await settle(host)
        try expect(store.captures.map(\.id) == [originalID] && store.captures.first!.attachmentRelativePath != originalPath,
            "Sync now updates the existing preview without creating another card")
        let output = ProcessInfo.processInfo.environment["DABIN_QA_ARTIFACT_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("remarkable_ui_qa_output")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for width in [400, 680] {
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.setContentSize(NSSize(width: width, height: 560))
                await settle(host)
                try expect(host.fittingSize.width <= CGFloat(width) + 1, "Settings fit the available \(width)-point width")
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw NSError(domain: "ReMarkableSettingsTests", code: 0)
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let name = "remarkable-connected-\(width)-\(dark ? "dark" : "light").png"
                try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
            }
        }
        try expect(press(find(host, id: "remarkable-disconnect")), "Disconnect accepts native accessibility activation")
        await settle(host)
        try expect(!sync.isConnected && !sync.isSyncing && store.captures.map(\.id) == [originalID],
            "Disconnect stops observation and preserves saved notes")
        try expect(find(host, id: "remarkable-connect") != nil, "The disconnected UI allows reconnecting")

        // Real companion warnings can contain very long notebook names. A
        // synthetic unsupported library tests the actual error path without
        // opening any user notebooks or setting controller internals.
        let unsupported = root.appendingPathComponent("Unsupported fictional notebooks", isDirectory: true)
        try FileManager.default.createDirectory(at: unsupported, withIntermediateDirectories: false)
        for index in 0..<3 {
            let name = "unsupported-\(index)"
            let title = String(repeating: "Fictional research notebook ", count: 100) + String(index)
            let metadata: [String: Any] = ["type": "DocumentType", "visibleName": title]
            let content: [String: Any] = ["fileType": "epub", "pages": []]
            try JSONSerialization.data(withJSONObject: metadata).write(to: unsupported.appendingPathComponent(name + ".metadata"))
            try JSONSerialization.data(withJSONObject: content).write(to: unsupported.appendingPathComponent(name + ".content"))
        }
        window.setContentSize(NSSize(width: 400, height: 560))
        try sync.connect(folder: unsupported)
        await sync.waitForSync()
        await settle(host)
        try expect(sync.error.map { $0.count > 2_000 } ?? false, "Unsupported synthetic notebooks generate genuine long sync diagnostics")
        try expect(warningExpanded(host) == false,
            "Long sync details start collapsed")
        try expect(host.fittingSize.width <= 401, "Collapsed long diagnostics preserve the compact settings width")
        try expect(toggleDisclosure(warningNode(host, role: "AXDisclosureTriangle")), "Sync details expand through the native disclosure control")
        await settle(host)
        guard warningExpanded(host) == true, let detailsScroll = warningNode(host, role: "AXScrollArea") else {
            throw NSError(domain: "ReMarkableSettingsTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: "Expanded diagnostics expose their bounded scroll area"])
        }
        try expect(frame(detailsScroll).height > 0 && frame(detailsScroll).height <= 161,
            "Expanded long diagnostics use at most 160 points of vertical space")
        try expect(host.fittingSize.width <= 401, "Expanded long diagnostics preserve the compact settings width")
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw NSError(domain: "ReMarkableSettingsTests", code: 0)
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("remarkable-long-diagnostics-expanded-400.png"))
        try expect(toggleDisclosure(warningNode(host, role: "AXDisclosureTriangle")), "Sync details collapse through the native disclosure control")
        await settle(host)
        try expect(warningExpanded(host) == false, "Collapsing diagnostics returns the native disclosure to its closed state")
        sync.disconnect()
        try expect(store.captures.map(\.id) == [originalID], "An unsupported source and its diagnostics preserve previously imported notebooks")
        window.orderOut(nil)
        guard let notebook = store.captures.first else { throw NSError(domain: "Missing imported notebook", code: checks) }
        try await checkNotebookInProjects(store: store, capture: notebook, project: project)
        print("PASS: \(checks) reMarkable settings, project navigation, refresh, layout and disconnect checks")
    }
}
