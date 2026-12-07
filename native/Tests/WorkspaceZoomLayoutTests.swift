import AppKit
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class ZoomLayoutNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}
@MainActor private final class ZoomLayoutWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
@MainActor private final class ZoomTableRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { 40 }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? { "Row \(row)" }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: "Row \(row)")
    }
}


/// Native placeholder and populated-row fixture only. Notifications below are
/// actual NSScrollView boundary delivery, not a physical trackpad simulation.
@MainActor private final class ZoomContextTableRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var count = 1
    func numberOfRows(in tableView: NSTableView) -> Int { count }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        count == 1 ? "Empty project fixture" : "Context row \(row)"
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: count == 1 ? "Empty project fixture" : "Context row \(row)")
    }
}

@MainActor private final class ZoomFlippedView: NSView {
    override var isFlipped: Bool { true }
}
@MainActor private final class ZoomFocusPoint: NSView {
    override var acceptsFirstResponder: Bool { true }
}
/// Actual production item markers inside native nested scroll views. Geometry
/// is deterministic and the fixture never reads the archive or clipboard.
@MainActor private final class ZoomNestedScrollFixture {
    let window: ZoomLayoutWindow
    let root = ZoomFlippedView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
    let horizontal = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
    let document = ZoomFlippedView()
    let focus = ZoomFocusPoint()
    private(set) var columns: [NSScrollView] = []
    private var columnDocuments: [ZoomFlippedView] = []
    private var days: [NSHostingView<AnyView>] = []
    private var items: [[NSHostingView<AnyView>]] = []
    init() {
        window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: 500, height: 400),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        horizontal.hasHorizontalScroller = true; horizontal.scrollerStyle = .overlay
        horizontal.documentView = document; root.addSubview(horizontal); window.contentView = root
        for day in 0..<4 {
            let dayHost = NSHostingView(rootView: AnyView(Color.clear.workspaceZoomItem("day:\(day)", axis: .horizontal)))
            dayHost.sizingOptions = []; days.append(dayHost); document.addSubview(dayHost)
            let column = NSScrollView(); column.hasVerticalScroller = true; column.scrollerStyle = .overlay
            let content = ZoomFlippedView(); column.documentView = content
            columns.append(column); columnDocuments.append(content); document.addSubview(column)
            var hosts: [NSHostingView<AnyView>] = []
            for item in 0..<10 {
                let host = NSHostingView(rootView: AnyView(Color.clear.workspaceZoomItem("day:\(day)-item:\(item)")))
                host.sizingOptions = []; content.addSubview(host); hosts.append(host)
            }
            items.append(hosts)
        }
        columnDocuments[2].addSubview(focus)
        apply(1); window.orderFront(nil)
    }
    func apply(_ factor: CGFloat) {
        let width = 240 * factor, itemHeight = 160 * factor
        document.frame = CGRect(x: 0, y: 0, width: width * 4 + 36, height: 400)
        for day in 0..<4 {
            let rect = CGRect(x: CGFloat(day) * (width + 12), y: 0, width: width, height: 400)
            days[day].frame = rect
            days[day].rootView = AnyView(Color.clear.workspaceZoomItem("day:\(day)", axis: .horizontal)
                .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor)))
            columns[day].frame = rect
            columnDocuments[day].frame = CGRect(x: 0, y: 0, width: width, height: itemHeight * 10)
            for item in 0..<10 {
                items[day][item].frame = CGRect(x: 0, y: CGFloat(item) * itemHeight, width: width, height: itemHeight)
                items[day][item].rootView = AnyView(Color.clear.workspaceZoomItem("day:\(day)-item:\(item)")
                    .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor)))
                items[day][item].layoutSubtreeIfNeeded()
            }
            days[day].layoutSubtreeIfNeeded()
        }
        focus.frame = CGRect(x: 80 * factor, y: 695 * factor, width: 20 * factor, height: 20 * factor)
        root.layoutSubtreeIfNeeded()
    }
    func position(x: CGFloat = 300, y: CGFloat = 600) {
        horizontal.contentView.scroll(to: CGPoint(x: x, y: 0)); horizontal.reflectScrolledClipView(horizontal.contentView)
        for column in columns {
            column.contentView.scroll(to: CGPoint(x: 0, y: y)); column.reflectScrolledClipView(column.contentView)
        }
    }
    func focusCenter() -> CGPoint {
        let rect = focus.convert(focus.bounds, to: nil)
        return CGPoint(x: rect.midX, y: rect.midY)
    }
    func close() {
        window.orderOut(nil); window.contentView = nil; window.close()
    }
}

@MainActor private struct ZoomCompactProjectFixture: View {
    let state: AppState
    let capture: Capture
    @FocusState private var focus: String?
    var body: some View {
        ProjectWorkspaceCard(state: state, item: .capture(capture), selected: false, compact: true,
            color: ProjectColorChoice.color(for: "7568D8"), focus: $focus,
            open: {}, select: {}, details: {}, makeTask: {}, drag: { [] })
    }
}
@MainActor private struct ZoomLayoutAX {
    let object: NSObject
    func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
    }
    var identifier: String? { value("accessibilityIdentifier") as? String }
    var role: String { value("accessibilityRole") as? String ?? "" }
    var actions: [String] { value("accessibilityActionNames") as? [String] ?? [] }
    var supportsAccessiblePress: Bool {
        object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            || (actions.contains("AXPress") && object.responds(to: NSSelectorFromString("accessibilityPerformAction:")))
    }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func perform(_ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var frame: CGRect {
        if let cell = object as? NSCell, let view = cell.controlView, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var children: [Any] {
        ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"]
            .flatMap { value($0) as? [Any] ?? [] }
    }
}

@MainActor private final class ZoomLayoutMenuTracking {
    private let deadline = ProcessInfo.processInfo.systemUptime + 2
    private weak var window: NSWindow?
    private(set) var menus: [NSMenu] = []
    private(set) var ended = Set<ObjectIdentifier>()
    private(set) var timedOut = false
    init(window: NSWindow) { self.window = window }
    func began(_ menu: NSMenu) { if !menus.contains(where: { $0 === menu }) { menus.append(menu) } }
    func didEnd(_ menu: NSMenu) { ended.insert(ObjectIdentifier(menu)) }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        guard let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return }
        NSApp.postEvent(escape, atStart: true)
    }
}

private struct ZoomCardContentRegion {
    let identifier: String?
    let frame: CGRect
    let isLeafText: Bool
}

@main @MainActor final class WorkspaceZoomLayoutTests: NSObject, NSApplicationDelegate {
    // These control-geometry assertions name Classic/Bubble actions. Orbit's
    // summary/inline layout is qualified by the Orbit task and project suites.
    private static let fixtureStyle: WorkspaceStyle = EnvironmentValues().daBinWorkspaceStyle == .bubble ? .bubble : .classic
    private static let bubble = fixtureStyle == .bubble
    private static var checks = 0
    private var result: Int32 = 1
    static func main() {
        let app = NSApplication.shared
        let delegate = WorkspaceZoomLayoutTests(); app.delegate = delegate
        app.setActivationPolicy(.prohibited); app.run(); exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("Workspace zoom layout QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: WorkspaceZoomLayoutTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw NSError(domain: "WorkspaceZoomLayoutTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func settle() async { for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(30)) } }
    private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }
    private static func cardNodes(in host: NSView) -> [ZoomLayoutAX] {
        host.layoutSubtreeIfNeeded()
        return accessibilityNodes(startingAt: [host] + NSAccessibility.unignoredChildren(from: [host]))
    }
    private static func accessibilityNodes(startingAt roots: [Any]) -> [ZoomLayoutAX] {
        var seen = Set<ObjectIdentifier>(), nodes: [ZoomLayoutAX] = []
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ZoomLayoutAX(object: object)
            nodes.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        roots.forEach { visit($0, depth: 0) }
        return nodes
    }

    private static func bubbleMoreMenu(_ target: ZoomLayoutAX, host: NSView, state: AppState,
                                       capture: Capture, primary: [String], secondary: [String]) async throws {
        func menuNodes() throws -> [ZoomLayoutAX] {
            guard let menu = cardNodes(in: host).first(where: { $0.identifier == "bubble-action-menu" }) else {
                throw NSError(domain: "WorkspaceZoomLayoutTests", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "The active Bubble command list is missing"])
            }
            // The task card also exposes a 'Set focus time' button. Search only
            // the actual menu, so this test presses its navigation command
            // rather than the background card's inline duration popover.
            return accessibilityNodes(startingAt: menu.children)
        }
        func option(_ title: String, in nodes: [ZoomLayoutAX]) throws -> ZoomLayoutAX {
            for node in nodes where node.supportsAccessiblePress && node.isEnabled && !node.frame.isEmpty {
                let labels = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key -> String? in
                    let actual = node.value(key)
                    return actual as? String ?? (actual as? NSAttributedString)?.string
                }
                if labels.contains(title) { return node }
            }
            throw NSError(domain: "WorkspaceZoomLayoutTests", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "The Bubble menu is missing its enabled command '\(title)'"])
        }
        state.openWeekly()
        try expect(target.perform("accessibilityPerformPress"), "The real Bubble More opener accepts a press")
        await settle()
        let root = cardNodes(in: host)
        try expect(root.contains { $0.identifier == "bubble-action-menu" }, "More attaches the native Bubble command list")
        let commands = try menuNodes()
        let required = primary + secondary
        let editCommands = ["Comments…", "Add reminder", "Set focus time", "Plan for today"]
        let organizeCommands = ["Move up", "Move down"]
        let fileCommands = ["Source and file details"]
        for name in required where !(editCommands + organizeCommands + fileCommands).contains(name) {
            _ = try option(name, in: commands)
        }
        func openSection(_ section: String) async throws -> [ZoomLayoutAX] {
            let current = try menuNodes()
            guard let branch = current.first(where: { $0.identifier == "capture-menu-" + section + "-" + capture.id.uuidString }) else {
                throw NSError(domain: "WorkspaceZoomLayoutTests", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "Missing grouped menu section: " + section])
            }
            try expect(branch.perform("accessibilityPerformPress"), "The card opens its " + section + " actions")
            await settle()
            return try menuNodes()
        }
        func backToRoot() async throws {
            let back = try option("Back to previous menu", in: menuNodes())
            try expect(back.perform("accessibilityPerformPress"), "The grouped menu returns to its root")
            await settle()
        }
        for (section, names) in [("files", fileCommands), ("edit", editCommands)] {
            let child = try await openSection(section)
            for name in required where names.contains(name) { _ = try option(name, in: child) }
            try await backToRoot()
        }
        let organized = try await openSection("organize")
        for name in required where organizeCommands.contains(name) { _ = try option(name, in: organized) }
        if capture.isTask {
            try expect((try? option("Show capture day", in: organized)) == nil,
                       "Task actions do not send the user back to its old Captions day")
            try await backToRoot()
            let editing = try await openSection("edit")
            let focus = try option("Set focus time", in: editing)
            try expect(focus.perform("accessibilityPerformPress"), "Set focus time opens the task editor")
        } else {
            let showDay = try option("Show capture day", in: organized)
            try expect(showDay.perform("accessibilityPerformPress"), "Show capture day accepts a native press")
        }
        await settle()
        if capture.isTask {
            try expect(state.route == .detail && state.selectedCapture?.id == capture.id
                       && state.workspace.selectedCaptureID == capture.id && state.detailFocus == "task",
                       "The nested focus command opens this exact task in Detail with its task section focused")
        } else {
            let calendar = Calendar.current
            let expectedDay = ProjectDateSelection.date(for: capture.captureDay, calendar: calendar) ?? capture.capturedAt
            try expect(state.route == .daily && calendar.isDate(state.selectedDay, inSameDayAs: expectedDay)
                       && state.filter == .all,
                       "The nested Day command opens the capture's own day with all captions visible")
        }
        try expect(!cardNodes(in: host).contains { $0.identifier == "bubble-action-menu" },
                   "The nested command dismisses the Bubble menu after opening its destination")
    }

    private static func nativeMoreMenu(_ target: ZoomLayoutAX, window: NSWindow,
                                       requiredTitles: [String]) async throws {
        let tracking = ZoomLayoutMenuTracking(window: window), center = NotificationCenter.default
        let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.began(menu) }
        }
        let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.didEnd(menu) }
        }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { tracking.cancel() } }
        RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
        var accepted = target.actions.contains("AXShowMenu") ? target.perform("accessibilityPerformShowMenu") : false
        if !accepted && tracking.menus.isEmpty && target.supportsAccessiblePress {
            accepted = target.perform("accessibilityPerformPress")
        }
        if !accepted && tracking.menus.isEmpty {
            try expect(window.frame.insetBy(dx: -1, dy: -1).contains(target.frame),
                "Native More tracking starts inside the fixture's window")
            let point = window.convertPoint(fromScreen: CGPoint(x: target.frame.midX, y: target.frame.midY))
            let stamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: stamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: stamp + 0.02,
                windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
                throw NSError(domain: "WorkspaceZoomLayoutTests", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot create the owned native More click"])
            }
            NSApp.postEvent(down, atStart: false); NSApp.postEvent(up, atStart: false)
        }
        await settle()
        guard let menu = tracking.menus.first(where: { menuItems($0).contains { requiredTitles.contains($0.title) } }) else {
            throw NSError(domain: "WorkspaceZoomLayoutTests", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The real More target exposes no native menu; id=\(target.identifier ?? "nil"), role=\(target.role), frame=\(target.frame), legacyActions=\(target.actions)"])
        }
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)),
            "The fixture's native More menu closes before subsequent controls are exercised")
        let items = menuItems(menu)
        for title in requiredTitles {
            try expect(items.contains { $0.title == title && $0.isEnabled && !$0.isHidden && $0.action != nil },
                "Secondary \(title) remains reachable through an enabled native More action")
        }
    }
    private static func run() async throws {
        try expect(WorkspaceZoomLayout(factor: .nan).factor == 1, "NaN scale is safe")
        try expect(WorkspaceZoomLayout(factor: -.infinity).factor == 1, "Infinite scale is safe")
        try expect(WorkspaceZoomLayout(factor: 0).factor == 0.75, "Content stops at 75 percent")
        try expect(WorkspaceZoomLayout(factor: 3).factor == 2, "Content stops at 200 percent")
        for factor in [CGFloat(0.75), 1, 1.5, 2] {
            let metrics = WorkspaceZoomLayout(factor: factor)
            try expect(metrics.value(160) == 160 * factor, "Preview geometry retains the full content zoom")
            try expect(metrics.hitTarget(32) >= 32, "Zooming out keeps minimum pointer targets")
            try expect(metrics.columns(for: 700 * factor) == 2, "Coupled layout uses logical width")
            try expect(WorkspaceZoomLayout(factor: factor, gestureLogicalWidth: 700).columns(for: 400) == 2,
                       "Columns remain stable during an active gesture")
            try expect(metrics.columns(for: 1800, compact: true) == 1, "Compact view keeps one column")
        }
        try expect(WorkspaceZoomLayout().fontSize(16) == 16, "Default caption typography remains unchanged")
        try expect(WorkspaceZoomLayout(factor: 2).fontSize(16) <= 19.2001,
                   "200% workspace zoom keeps a 16-point caption at most 20% larger, not a 32-point headline")
        try expect(WorkspaceZoomLayout(factor: 0.75).fontSize(12) >= 11.3999,
                   "Zooming out preserves readable metadata rather than shrinking it to nine points")
        let liveFonts = (0...125).map {
            WorkspaceZoomLayout(factor: 0.75 + CGFloat($0) / 100, isInteracting: true, alignsLiveTypography: true).fontSize(13)
        }
        try expect(liveFonts == liveFonts.sorted() && Set(liveFonts).count > 2
                   && liveFonts.first == 13 * 0.95 && liveFonts.last == 13 * 1.2,
                   "Live Bubble type grows through shared, readable sizes across the supported zoom range")
        let liveMetric = WorkspaceZoomLayout(factor: 1.37, isInteracting: true, alignsLiveTypography: true)
        let settledMetric = WorkspaceZoomLayout(factor: 1.37, alignsLiveTypography: true)
        try expect(liveMetric.value(160) == 160 * 1.37 && settledMetric.fontSize(13) == WorkspaceZoomLayout(factor: 1.37).fontSize(13),
                   "Media follows every live factor and settled Bubble typography uses the exact native size")
        var previousFont: CGFloat = 0
        for step in 0...125 {
            let metrics = WorkspaceZoomLayout(factor: 0.75 + CGFloat(step) / 100)
            let font = metrics.fontSize(16)
            try expect(font >= previousFont && font <= 19.2001, "Typography remains monotonic and bounded throughout a pinch")
            try expect(abs(metrics.lineSpacing(4) / font - 0.25) < 0.0001,
                       "Caption leading follows typography rather than full preview scaling")
            previousFont = font
        }
        let anchor = WorkspaceZoomItemAnchor(itemID: "b", neighbors: ["c", "a"], logicalOffset: 30, viewportFraction: 0.5)
        try expect(anchor.row(in: [["a"], ["b", "c"]]) == 1, "Anchor follows item identity through reflow")
        try expect(anchor.row(in: [["a"], ["c"]]) == 1, "Deleted anchor uses known surviving neighbor")
        try expect(anchor.row(in: [["x"]]) == nil, "Never anchor unrelated item at old index")
        try expect(anchor.scrollOrigin(rowOrigin: 600, factor: 2, viewportHeight: 400, contentHeight: 2000) == 460, "Logical content offset preserves pointer location")
        try expect(anchor.scrollOrigin(rowOrigin: 0, factor: 0.75, viewportHeight: 400, contentHeight: 200) == 0, "Short content clamps safely")
        var pointerAnchor = anchor; pointerAnchor.pointerOffset = 150
        try expect(pointerAnchor.scrollOrigin(rowOrigin: 600, factor: 2, viewportHeight: 600, contentHeight: 2000) == 510,
                   "Coupled window growth keeps physical pointer offset rather than recentering it")
        let detail100 = DetailLayout(viewport: CGSize(width: 500, height: 700))
        let detail150 = DetailLayout(viewport: CGSize(width: 750, height: 1050), factor: 1.5)
        try expect(detail150.titleSize >= detail100.titleSize && detail150.titleSize <= 28,
                   "An enlarged capture detail retains a restrained native heading")
        for width in [CGFloat(380), 500, 750, 1200] {
            var lastTitle: CGFloat = 0, lastBody: CGFloat = 0
            for factor in [CGFloat(0.75), 1, 1.25, 1.5, 2] {
                let layout = DetailLayout(viewport: CGSize(width: width, height: 900), factor: factor)
                try expect(layout.titleSize >= lastTitle && layout.titleSize <= 28,
                           "Fixed-width detail zoom never shrinks or oversizes its title")
                try expect(layout.bodySize >= lastBody && layout.bodySize <= 17,
                           "Detail body text stays readable and within its normal reading size")
                lastTitle = layout.titleSize; lastBody = layout.bodySize
            }
        }
        try expect(abs(detail150.previewHeight - detail100.previewHeight * 1.5) < 0.01, "Detail preview scales with coupled viewport")
        try expect(DetailLayout(viewport: CGSize(width: 1200, height: 900), factor: 2).usesTaskColumns == false,
                   "Detail task columns use readable logical width")
        try await testNativeAnchor()
        try await testExplicitContextBoundsAndUserScroll()
        try await testDeferredInsertionAnchor()
        try await testNestedScrollAnchors()
        try await renderCards()
        print("PASS: \(checks) workspace zoom layout checks; finite metrics, logical columns, pointer/item anchoring, history offset, native cards at 75/100/150/200%")
    }
    private static func testNativeAnchor() async throws {
        let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let scroll = NSScrollView(frame: root.bounds); let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 4000))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("content")))
        table.headerView = nil; table.rowHeight = 100; table.intercellSpacing = .zero
        let source = ZoomTableRows(); table.dataSource = source; scroll.documentView = table
        root.addSubview(scroll); window.contentView = root; window.orderFront(nil); table.reloadData()
        let marker = NSView(frame: root.bounds); root.addSubview(marker)
        let coordinator = WorkspaceZoomViewport.Coordinator(); WorkspaceZoomViewport.register(coordinator)
        defer { coordinator.stop(); WorkspaceZoomViewport.unregister(coordinator) }
        var remembered: NavigationViewportAnchor?
        let groups = (0..<40).map { ["row:\($0)"] }
        coordinator.update(groups: groups, factor: 1, history: nil, onHistory: { remembered = $0 })
        coordinator.connect(marker); await settle()
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 800)); scroll.reflectScrolledClipView(scroll.contentView)
        let visibleRow = table.rows(in: table.visibleRect).location
        WorkspaceZoomViewport.flushHistory()
        try expect(remembered?.itemID == "row:\(visibleRow)", "History saves first visible stable row; got \(remembered?.itemID ?? "nil"), rows \(table.numberOfRows), clip \(scroll.contentView.bounds), visible \(table.visibleRect)")
        let point = scroll.contentView.convert(CGPoint(x: 250, y: 950), to: nil)
        let target = table.convert(point, from: nil)
        let targetRow = table.row(at: target)
        let initialLogicalOffset = target.y - table.rect(ofRow: targetRow).minY
        let pointerOffset = target.y - scroll.contentView.bounds.minY
        WorkspaceZoomViewport.begin(in: window, anchorInWindow: point)
        table.rowHeight = 150
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<40))
        coordinator.update(groups: groups, factor: 1.5, history: remembered, onHistory: { remembered = $0 })
        await settle()
        try expect(WorkspaceZoomViewport.isZooming(in: window), "Native gesture lifetime stays active")
        let expectedOrigin = table.rect(ofRow: targetRow).minY + initialLogicalOffset * 1.5 - pointerOffset
        try expect(abs(scroll.contentView.bounds.minY - expectedOrigin) < 3,
                   "Native list keeps stable row and logical offset under the pointer: \(scroll.contentView.bounds.minY), expected \(expectedOrigin)")
        WorkspaceZoomViewport.end(in: window)
        table.rowHeight = 160
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<40))
        coordinator.update(groups: groups, factor: 1.6, history: remembered, onHistory: { remembered = $0 })
        await settle()
        let finalOrigin = table.rect(ofRow: targetRow).minY + initialLogicalOffset * 1.6 - pointerOffset
        try expect(abs(scroll.contentView.bounds.minY - finalOrigin) < 3,
                   "Without user scrolling, the final native row layout still settles onto the zoom anchor")
        try expect(!WorkspaceZoomViewport.isZooming(in: window), "End clears transient anchoring ownership")

        // This coordinator deliberately has no historyContext. Scrolling must
        // cancel its zoom settle just as it does on a project-history screen.
        let nextPoint = scroll.contentView.convert(CGPoint(x: 250, y: scroll.contentView.bounds.minY + 150), to: nil)
        WorkspaceZoomViewport.begin(in: window, anchorInWindow: nextPoint)
        table.rowHeight = 200
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<40))
        coordinator.update(groups: groups, factor: 2, history: remembered, onHistory: { remembered = $0 })
        WorkspaceZoomViewport.end(in: window)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let userY: CGFloat = 650
        scroll.contentView.scroll(to: CGPoint(x: 0, y: userY)); scroll.reflectScrolledClipView(scroll.contentView)
        await settle()
        try expect(abs(scroll.contentView.bounds.minY - userY) < 0.5,
                   "A native user scroll immediately after zoom cancels queued and delayed table anchoring without a history context")
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: table)
        await settle()
        try expect(abs(scroll.contentView.bounds.minY - userY) < 0.5,
                   "Ending the native scroll and delivering another layout notification cannot restore the cancelled table anchor")
        withExtendedLifetime(source) {}
    }
    /// Real native bounds and observer delivery: the original Project fixture
    /// separately proves the natural late-shrink route with visible card/drag.
    private static func testExplicitContextBoundsAndUserScroll() async throws {
        let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let scroll = NSScrollView(frame: root.bounds)
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("context-content")))
        table.headerView = nil; table.rowHeight = 100; table.intercellSpacing = .zero
        let source = ZoomContextTableRows(); table.dataSource = source; table.delegate = source
        scroll.documentView = table; root.addSubview(scroll); window.contentView = root
        let marker = NSView(frame: root.bounds); root.addSubview(marker)
        window.orderFront(nil); table.reloadData(); root.layoutSubtreeIfNeeded()
        let coordinator = WorkspaceZoomViewport.Coordinator()
        defer {
            coordinator.stop(); window.orderOut(nil); window.contentView = nil; window.close()
            withExtendedLifetime(source) {}
        }
        func context(_ date: String) -> ExplorerViewportContext {
            ExplorerViewportContext(project: "Fictional context project", unfiledOnly: false, dailyFiles: false,
                query: "", filter: "all", pinnedOnly: false, dateFilter: date, source: nil, origin: "all",
                grouping: "project-navigation", selectedID: nil)
        }
        let clip = scroll.contentView
        table.setFrameSize(NSSize(width: table.frame.width, height: clip.bounds.height))
        let emptyContext = context("empty")
        let missingSaved = NavigationViewportAnchor(itemID: "context-row:20", offset: 90, neighbors: [])
        coordinator.update(groups: [], factor: 1, history: missingSaved,
            onHistory: nil, historyContext: emptyContext)
        coordinator.connect(marker)
        // A plain NSClipView constrains an invalid origin synchronously. The
        // actual SwiftUI Project fixture retains the natural late-shrink OOB
        // regression; this native fixture proves missing-history consumption.
        try expect(table.numberOfRows == 1 && table.bounds.height <= clip.bounds.height + 0.5
            && abs(clip.bounds.minY) < 0.25 && scroll.documentView === table,
            "Empty history fixture starts with zero item groups, one real native placeholder and its normal valid origin")
        await settle(); root.layoutSubtreeIfNeeded(); await settle()
        let placeholder = table.rowView(atRow: 0, makeIfNecessary: false)
        try expect(abs(clip.bounds.minY) < 0.25 && placeholder.map {
            $0.frame.intersects(table.visibleRect) && !$0.isHiddenOrHasHiddenAncestor
        } == true,
            "The empty explicit context retains a visible actual placeholder while consuming its missing saved identity")

        source.count = 40; table.reloadData()
        table.setFrameSize(NSSize(width: table.frame.width, height: 4000))
        let groups = (0..<40).map { ["context-row:\($0)"] }
        // No navigation/history change is allowed to erase the witness: an
        // unconsumed saved identity would now resolve at deep row20 and jump.
        coordinator.update(groups: groups, factor: 1, history: missingSaved,
            onHistory: nil, historyContext: emptyContext)
        coordinator.connect(marker); await settle(); root.layoutSubtreeIfNeeded(); await settle()
        let firstArrivalRow = table.rowView(atRow: 0, makeIfNecessary: false)
        try expect(table.numberOfRows == 40 && groups[20].first == missingSaved.itemID
            && table.rect(ofRow: 20).minY > clip.bounds.height
            && abs(clip.bounds.minY) < 0.25 && firstArrivalRow.map {
                $0.frame.intersects(table.visibleRect) && !$0.isHiddenOrHasHiddenAncestor
            } == true,
            "Same-context arrivals containing the formerly missing deep identity do not replay the consumed saved history or hide the first native row")
        let populated = context("populated")
        let firstSaved = NavigationViewportAnchor(itemID: "context-row:12", offset: 15, neighbors: [])
        coordinator.update(groups: groups, factor: 1, history: firstSaved, onHistory: nil,
            historyContext: populated)
        coordinator.connect(marker); await settle()
        let restoredY = min(max(0, table.bounds.height - clip.bounds.height), table.rect(ofRow: 12).minY + 15)
        try expect(table.numberOfRows == 40 && abs(clip.bounds.minY - restoredY) < 0.5 && restoredY > 100,
            "Populated context first proves that this connected native coordinator really restores a saved identity and offset")

        // A new saved offset is queued, then the actual NSScrollView observer
        // boundary arrives before the deferred callback can consume that offset.
        let nextSaved = NavigationViewportAnchor(itemID: "context-row:4", offset: 3, neighbors: [])
        coordinator.update(groups: groups, factor: 1, history: nextSaved, onHistory: nil,
            historyContext: populated)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let userY: CGFloat = 650
        clip.scroll(to: CGPoint(x: 0, y: userY)); scroll.reflectScrolledClipView(clip)
        try expect(userY <= max(0, table.bounds.height - clip.bounds.height)
            && abs(clip.bounds.minY - userY) < 0.5,
            "The native live-scroll boundary begins at a real valid user-selected offset")
        await settle()
        try expect(abs(clip.bounds.minY - userY) < 0.5,
            "Real willStartLiveScroll delivery cancels queued saved-history restoration while the user owns scrolling")
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await settle(); root.layoutSubtreeIfNeeded(); await settle()
        try expect(abs(clip.bounds.minY - userY) < 0.5,
            "Real didEndLiveScroll delivery keeps the user's valid offset instead of replaying the cancelled saved history")
        try expect(!window.isKeyWindow && !window.isMainWindow && window.frame.maxX < 0,
            "Context restoration and native scroll-notification checks remain in the owned offscreen non-key fixture")
        print("FIXTURE: explicit-context native placeholder/bounds and NSScrollView observer boundaries; no physical trackpad claim")
    }
    private static func testDeferredInsertionAnchor() async throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinDeferredViewport-\(UUID())")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let store = try CaptureStore(root: rootURL)
        let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let scroll = NSScrollView(frame: root.bounds)
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 4000))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("content")))
        table.headerView = nil; table.rowHeight = 100; table.intercellSpacing = .zero
        let source = ZoomTableRows(); table.dataSource = source; table.delegate = source
        scroll.documentView = table; root.addSubview(scroll); window.contentView = root; window.orderFront(nil)
        table.reloadData()
        let marker = ExplorerViewport.Marker(frame: root.bounds); root.addSubview(marker)
        let coordinator = ExplorerViewport.Coordinator(store: store)
        coordinator.update(rowIDs: (0..<40).map { "capture:\($0)" },
            context: ExplorerViewportContext(project: nil, unfiledOnly: false, dailyFiles: false, query: "", filter: "all",
                pinnedOnly: false, dateFilter: "anytime", source: nil, origin: "all", grouping: "all", selectedID: nil))
        coordinator.connect(from: marker); await settle()
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 800)); scroll.reflectScrolledClipView(scroll.contentView)
        await settle()
        let original = scroll.contentView.bounds.minY
        let firstVisible = table.rows(in: table.visibleRect).location
        try expect(firstVisible != NSNotFound && table.rowView(atRow: firstVisible, makeIfNecessary: false) != nil,
                   "Insertion fixture has a materialized first visible row before capture")
        store.objectWillChange.send()
        scroll.contentView.scroll(to: CGPoint(x: 0, y: original + 100))
        try expect(abs(scroll.contentView.bounds.minY - original - 100) < 1,
                   "Insertion guard never scrolls reentrantly from a clip bounds notification")
        await settle()
        try expect(abs(scroll.contentView.bounds.minY - original) < 1,
                   "Queued insertion correction restores the original visible capture; origin \(original), actual \(scroll.contentView.bounds.minY), first row \(firstVisible), visible \(table.rows(in: table.visibleRect))")
        scroll.contentView.scroll(to: CGPoint(x: 0, y: original + 150))
        coordinator.shutdown()
        await settle()
        try expect(abs(scroll.contentView.bounds.minY - original - 150) < 1,
                   "Teardown cancels queued correction instead of scrolling a departed viewport")
        withExtendedLifetime(source) {}
    }
    private static func testNestedScrollAnchors() async throws {
        let fixture = ZoomNestedScrollFixture()
        defer { fixture.close() }
        await settle(); fixture.position(); await settle()
        let pointer = fixture.root.convert(CGPoint(x: 264, y: 130), to: nil)
        WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: pointer)
        fixture.apply(1.5); await settle()
        try expect(abs(fixture.horizontal.contentView.bounds.minX - 570) < 2,
                   "Pointer zoom anchors the Week date horizontally; got \(fixture.horizontal.contentView.bounds.minX)")
        try expect(abs(fixture.columns[2].contentView.bounds.minY - 965) < 2,
                   "Pointer zoom anchors the nested capture vertically; got \(fixture.columns[2].contentView.bounds.minY)")
        fixture.apply(1); await settle()
        try expect(abs(fixture.horizontal.contentView.bounds.minX - 300) < 2
            && abs(fixture.columns[2].contentView.bounds.minY - 600) < 2,
                   "Nested two-axis zoom returns to its original date and capture offset")
        WorkspaceZoomScrollAnchors.end(in: fixture.window); await settle()

        // Final grid reflow remains anchored when the user has not started a
        // new scroll. The final-layout grace period is useful, not a lock.
        WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: pointer)
        WorkspaceZoomScrollAnchors.end(in: fixture.window)
        fixture.apply(1.5); await settle()
        try expect(abs(fixture.horizontal.contentView.bounds.minX - 570) < 2
            && abs(fixture.columns[2].contentView.bounds.minY - 965) < 2,
                   "Without a user scroll, delayed nested grid layout still preserves the date and capture anchors")

        for (label, scroll) in [("horizontal", fixture.horizontal), ("vertical", fixture.columns[2])] {
            fixture.apply(1); await settle(); fixture.position(); await settle()
            WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: pointer)
            fixture.apply(1.5)
            WorkspaceZoomScrollAnchors.end(in: fixture.window)
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            fixture.position(x: 450, y: 900)
            await settle()
            try expect(abs(fixture.horizontal.contentView.bounds.minX - 450) < 2
                && abs(fixture.columns[2].contentView.bounds.minY - 900) < 2,
                       "A native \(label) scroll after zoom retires both queued and delayed nested anchors")
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            WorkspaceZoomScrollAnchors.layoutChanged(in: fixture.window)
            await settle()
            try expect(abs(fixture.horizontal.contentView.bounds.minX - 450) < 2
                && abs(fixture.columns[2].contentView.bounds.minY - 900) < 2,
                       "Ending the \(label) scroll and a late layout cannot replay the cancelled nested anchors")
        }

        fixture.apply(1); await settle()
        fixture.position(); await settle()
        try expect(fixture.window.makeFirstResponder(fixture.focus), "Nested fixture accepts a real focused content view")
        let focusedBefore = fixture.focusCenter()
        WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: nil)
        fixture.apply(1.5); await settle()
        let focusedAfter = fixture.focusCenter()
        try expect(abs(focusedBefore.x - focusedAfter.x) < 2 && abs(focusedBefore.y - focusedAfter.y) < 2,
                   "Keyboard zoom anchors the focused date column on both axes, independent of marker registration order; before \(focusedBefore), after \(focusedAfter)")
        WorkspaceZoomScrollAnchors.end(in: fixture.window); await settle()

        fixture.window.makeFirstResponder(nil)
        fixture.apply(1); await settle(); fixture.position(); await settle()
        WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: pointer)
        fixture.position(x: 450, y: 900)
        WorkspaceZoomScrollAnchors.layoutChanged(in: fixture.window)
        WorkspaceZoomScrollAnchors.end(in: fixture.window)
        // Replacing a session before its queued correction is delivered must
        // invalidate both that correction and its delayed completion.
        WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: pointer)
        await settle()
        try expect(abs(fixture.horizontal.contentView.bounds.minX - 450) < 2
            && abs(fixture.columns[2].contentView.bounds.minY - 900) < 2,
                   "Replaced sessions cannot replay old horizontal or vertical corrections")
        WorkspaceZoomScrollAnchors.end(in: fixture.window); await settle()

        fixture.position(); await settle()
        WorkspaceZoomScrollAnchors.begin(in: fixture.window, point: pointer)
        fixture.position(x: 450, y: 900)
        WorkspaceZoomScrollAnchors.layoutChanged(in: fixture.window)
        let otherWindow = ZoomLayoutWindow(contentRect: NSRect(x: -11000, y: -11000, width: 500, height: 400),
                                           styleMask: [.borderless], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        defer {
            otherWindow.orderOut(nil); otherWindow.contentView = nil; otherWindow.close()
            fixture.window.contentView = fixture.root
        }
        fixture.window.contentView = nil; otherWindow.contentView = fixture.root; otherWindow.orderFront(nil)
        await settle()
        try expect(abs(fixture.horizontal.contentView.bounds.minX - 450) < 2
            && abs(fixture.columns[2].contentView.bounds.minY - 900) < 2,
                   "Queued corrections never reposition scroll views moved to a different window")
        WorkspaceZoomScrollAnchors.end(in: fixture.window); await settle()
    }
    private static func renderCards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinZoomLayout-\(UUID())")
        let suite = "DaBinZoomLayout.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Fixture must not read clipboard") }, sourceApplicationProvider: { nil })
        defer { auto.shutdown() }
        let state = AppState(store: store, previews: PreviewService(store: store, defaults: defaults),
                            reminders: ReminderService(store: store, client: ZoomLayoutNotifications()), autoCapture: auto,
                            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Zoom layout QA must not write a clipboard") }))
        let task = try store.createTask(text: "Review the spring launch with Alex", planning: TaskPlanning(priority: .high))
        try store.setOrganization(task, pinned: false, projectName: "North Studio")
        let note = try store.createNote(text: "Client feedback\nKeep the opening clear. Preserve the original wording and the project context.", projectName: "North Studio")
        let output = ProcessInfo.processInfo.environment["DABIN_ZOOM_LAYOUT_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-evidence")
        // The synthetic archive is removed by defer, including on assertion failure.
        // Keep PNG/AX evidence in an owned sibling so failed renders remain reviewable.
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        print("EVIDENCE: WorkspaceZoomLayoutTests renders and AX: \(output.path)"); fflush(stdout)
        try await renderCompactCaptureProfiles(state: state, output: output)
        for factor in [CGFloat(0.75), 1, 1.5, 2] {
            for dark in [false, true] {
                let width = max(380, 420 * factor), height = 600 * factor
                let content = ScrollView { VStack(alignment: .leading, spacing: 10) {
                    Text("WORKSPACE · \(Int(factor * 100))%").font(.system(size: 12, weight: .semibold))
                    TodayTaskCard(state: state, capture: task)
                    CaptureRow(state: state, capture: note, featured: false)
                }.padding(16) }.frame(width: width, height: height, alignment: .topLeading)
                    .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
                    .environment(\.daBinWorkspaceStyle, fixtureStyle)
                    .environment(\.displayScale, 2).environment(\.daBinTooltipsEnabled, false)
                    .preferredColorScheme(dark ? .dark : .light).background(Palette.background)
                let host = NSHostingView(rootView: content)
                let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: height),
                                              styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
                await settle(); host.layoutSubtreeIfNeeded()
                try expect(host.fittingSize.width <= width + 1, "Card content fits coupled width at \(factor)")
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * 2), pixelsHigh: Int(height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0) else { throw NSError(domain: "Bitmap", code: 1) }
                bitmap.size = NSSize(width: width, height: height); host.cacheDisplay(in: host.bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else { throw NSError(domain: "PNG", code: 1) }
                try data.write(to: output.appendingPathComponent("workspace-\(Int(factor * 100))-\(dark ? "dark" : "light")@2x.png"))
                window.orderOut(nil); window.contentView = nil; window.close()
            }
        }
        try await narrowFixture(AnyView(ZoomCompactProjectFixture(state: state, capture: task)),
            state: state, identifiers: ["project-select-capture:" + task.id.uuidString, (bubble ? "capture-open-title-" : "project-details-capture:") + task.id.uuidString,
                          "project-task-toggle-capture:" + task.id.uuidString, "task-priority-tag-" + task.id.uuidString],
            name: "project-compact-380-200", height: 440, output: output)
        for width in [CGFloat(320), 380, 760] {
            try await narrowFixture(AnyView(TodayTaskCard(state: state, capture: task, reorderIndex: 1, reorderCount: 3)),
                state: state, identifiers: ["capture-project-picker-", "task-priority-tag-", "capture-task-status-", bubble ? "capture-open-title-" : "today-plan-task-",
                              "capture-more-", "caption-select-", "capture-receipt-time-", "capture-receipt-category-"]
                    .map { $0 + task.id.uuidString }, name: "today-\(Int(width))-200", height: 720, output: output, width: width)
        }
    }
    /// The shared card keeps selection above its full-width content. Inspect
    /// actual native actions and bounded unavailable content, preserving
    /// the no-empty-slot check for short text cards.
    private static func renderCompactCaptureProfiles(state: AppState, output: URL) async throws {
        let compact = CGRect(x: 0, y: 0, width: 200, height: 94)
        let rows = [CGRect(x: 12, y: 14, width: 80, height: 32),
                    CGRect(x: 95, y: 14, width: 80, height: 32),
                    CGRect(x: 12, y: 52, width: 176, height: 28)]
        let legal = cardWhitespace(card: compact, content: rows)
        try expect(legal?.largestGap == 6 && legal?.leading == 14 && legal?.trailing == 14,
                   "Content measurement merges same-row controls without double-counting their height")
        let emptySlot = cardWhitespace(card: CGRect(x: 0, y: 0, width: 200, height: 174),
            content: [rows[0], rows[2].offsetBy(dx: 0, dy: 80)])
        try expect((emptySlot?.largestGap ?? 0) > 14,
                   "A reserved 80-point empty media slot fails the content-gap rule")
        let paddedCard = CGRect(x: 0, y: 0, width: 200, height: 174)
        let wrappedRows = [
            ZoomCardContentRegion(identifier: "unlisted-semantic-wrapper", frame: paddedCard, isLeafText: false),
            ZoomCardContentRegion(identifier: "known-action", frame: paddedCard.insetBy(dx: 12, dy: 14), isLeafText: false),
            ZoomCardContentRegion(identifier: nil, frame: rows[0], isLeafText: true),
            ZoomCardContentRegion(identifier: nil, frame: rows[2].offsetBy(dx: 0, dy: 80), isLeafText: true)
        ]
        let actualRows = measuredContent(card: paddedCard, regions: wrappedRows, allowedIDs: ["known-action"])
        try expect(actualRows.count == 2 && (cardWhitespace(card: paddedCard, content: actualRows)?.largestGap ?? 0) > 14,
                   "A full-card semantic wrapper and an action spanning separate painted rows cannot hide an empty slot")
        let note = try state.store.createNote(text: "Review the client feedback and keep the original wording", projectName: nil)
        let file = Capture(capturedAt: note.capturedAt, kind: .pdf,
                           title: "Quarterly proposal.pdf", captureDay: note.captureDay)
        var geometry: [[String: Any]] = []
        for capture in [note, file] {
            for width in [CGFloat(260), 380, 760] {
                for factor in [CGFloat(0.75), 1, 2] {
                    for dark in [false, true] {
                        let selection = CaptionSelection()
                        let content = VStack(spacing: 0) {
                            CaptureRow(state: state, capture: capture, featured: false)
                            Spacer(minLength: 0)
                        }.padding(8).frame(width: width, height: 560, alignment: .topLeading)
                            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
                            .environment(\.daBinWorkspaceStyle, fixtureStyle)
                            .environment(\.captionSelection, selection)
                            .environment(\.displayScale, 2).environment(\.daBinTooltipsEnabled, false)
                            .preferredColorScheme(dark ? .dark : .light).background(Palette.background)
                        let host = NSHostingView(rootView: content)
                        let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: 560),
                            styleMask: [.borderless], backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
                        defer { window.orderOut(nil); window.contentView = nil; window.close() }
                        await settle(); host.layoutSubtreeIfNeeded()
                        // SwiftUI materializes its native accessibility tree after
                        // the process receives an AX query, as in the existing
                        // narrow-card fixtures below. Query only this QA process.
                        _ = await Task.detached {
                            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
                            AXUIElementSetMessagingTimeout(process, 3)
                            var windows: CFTypeRef?
                            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
                        }.value
                        await settle()
                        let nodes = cardNodes(in: host)
                        let suffix = capture.id.uuidString
                        let name = "compact-\(capture.kind.rawValue)-\(Int(width))-\(Int(factor * 100))-\(dark ? "dark" : "light")"
                        let observedCard = nodes.first(where: { $0.identifier == "capture-card-" + suffix && $0.frame.height > 0 })
                        // Preserve the actual failing render and accessibility bounds
                        // before any geometry assertion can end this matrix.
                        try saveCardDiagnostic(host: host, window: window, card: observedCard?.frame,
                                               nodes: nodes, name: name, output: output)
                        guard let card = observedCard else {
                            throw NSError(domain: "CardDensity", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Missing native card bounds; available \(nodes.compactMap(\.identifier))"])
                        }
                        try expect(host.fittingSize.width <= width + 1 && window.frame.insetBy(dx: -1, dy: -1).contains(card.frame),
                                   "Shared card fits \(width) points at \(factor) in both appearances")
                        let targets = ["capture-open-", "capture-more-", "capture-project-picker-", "caption-select-"]
                            .compactMap { prefix in nodes.first { $0.identifier == prefix + suffix } }
                        try expect(targets.count == 4, "Content, More, project assignment and selection remain reachable")
                        for target in targets {
                            try expect(target.frame.width >= 31.5 && target.frame.height >= 31.5
                                && card.frame.insetBy(dx: -1, dy: -1).contains(target.frame),
                                "Compact native action stays at least 32 points and inside the card: \(target.identifier ?? "")")
                        }
                        let open = targets.first { $0.identifier == "capture-open-" + suffix }!
                        let more = targets.first { $0.identifier == "capture-more-" + suffix }!
                        let selectionTarget = targets.first { $0.identifier == "caption-select-" + suffix }!
                        let actionsAboveContent = more.frame.minY >= open.frame.maxY - 1
                        try expect(bubble ? !more.frame.intersects(open.frame) && !selectionTarget.frame.intersects(open.frame)
                            : actionsAboveContent && open.frame.width >= card.frame.width - 24 - 1,
                                   "Every card gives content its full padded width below independent upper controls")
                        let insets = bubble ? DaBinBubbleShape.contentInsets(for: .card) : EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
                        try expect(abs(selectionTarget.frame.minX - (card.frame.minX + insets.leading)) <= 1
                            // CaptureRow's accessible outer bounds include its
                            // existing two-point vertical inter-card spacing.
                            && abs(selectionTarget.frame.maxY - (card.frame.maxY - insets.top - 2)) <= 1
                            && abs(selectionTarget.frame.midY - more.frame.midY) <= 1
                            && !selectionTarget.frame.intersects(more.frame),
                            "Selection is always at the upper-left, independent from More at the upper-right")
                        let project = targets.first { $0.identifier == "capture-project-picker-" + suffix }!
                        try expect(project.frame.maxY <= open.frame.minY + 1,
                                   "Project metadata follows the captured content")
                        let actionIDs = ["capture-copy-", "capture-convert-to-task-", "capture-trash-"].map { $0 + suffix }
                        let inlineActions = nodes.filter { actionIDs.contains($0.identifier ?? "") && !$0.frame.isEmpty }
                        try expect(inlineActions.count == actionIDs.count
                                   && Set(inlineActions.compactMap(\.identifier)) == Set(actionIDs),
                                   "Copy, Make task and Delete each have one visible inline hit target")
                        let receiptIDs = ["capture-receipt-time-", "capture-receipt-category-"].map { $0 + suffix }
                        let receiptTop = nodes.filter { receiptIDs.contains($0.identifier ?? "") && !$0.frame.isEmpty }
                            .map(\.frame.maxY).max() ?? project.frame.maxY
                        for (index, action) in inlineActions.enumerated() {
                            try expect(action.frame.width >= 31.5 && action.frame.height >= 31.5
                                       && card.frame.insetBy(dx: -1, dy: -1).contains(action.frame)
                                       && action.frame.minY >= max(project.frame.maxY, receiptTop) - 1
                                       && targets.allSatisfy { !$0.frame.intersects(action.frame) }
                                       && inlineActions.prefix(index).allSatisfy { !$0.frame.intersects(action.frame) },
                                       "Caption commands precede the final receipt with separate in-card targets: \(action.identifier ?? "")")
                        }
                        try expect(!nodes.contains { node in
                            ["capture-trail-", "task-focus-duration-", "task-focus-play-"]
                                .contains { node.identifier == $0 + suffix && !node.frame.isEmpty }
                        }, "Caption cards reserve the More menu for history and omit task timers")
                        // SwiftUI exposes the preview Button as one AX action and
                        // combines its thumbnail child. Measure that actual action;
                        // validate the real fallback thumbnail separately below.
                        let mediaActions = nodes.filter { $0.identifier == "card-media-open-" + suffix }
                        if capture.kind == .pdf {
                            let expectedHeight = mediaActions.first.map {
                                bubble ? min(86 * factor, $0.frame.width / 0.75) : min(260, max(160, $0.frame.width * 0.67)) * min(1.15, factor)
                            } ?? 0
                            try expect(mediaActions.count == 1 && abs((mediaActions.first?.frame.height ?? 0) - expectedHeight) <= 1,
                                       "A missing PDF retains one bounded width-driven preview action")
                            try expect(CaptureCardPreviewPolicy.requests(store: state.store, capture: capture).isEmpty,
                                       "The missing PDF fixture has no original or thumbnail request")
                            if let media = mediaActions.first {
                                try expect(bubble ? !media.frame.intersects(open.frame) : media.frame.minY >= open.frame.maxY - 1,
                                    "The media preview leads its short content label and metadata")
                                try expect(media.frame.height > (targets.map(\.frame.height).max() ?? 0)
                                    && (bubble ? abs(media.frame.width / media.frame.height - 0.75) < 0.05 : media.frame.width >= card.frame.width - 25),
                                    "The width-filling media preview remains the card's largest content region")
                                try await assertUnavailableThumbnail(store: state.store, capture: capture,
                                    width: media.frame.width, height: media.frame.height, factor: factor, dark: dark,
                                    name: name + "-fallback", output: output)
                            }
                        } else {
                            try expect(!nodes.contains { $0.identifier?.hasPrefix("card-media-") == true },
                                       "Text-only cards do not reserve a media region")
                        }
                        // A card grows with its real project/header/receipt/text or
                        // fallback rows. Measure occupied vertical intervals rather
                        // than applying a pre-redesign total-height constant.
                        let measuredIDs = Set(["capture-open-", "capture-more-", "shelf-pin-",
                            "capture-project-picker-", "caption-select-",
                            "capture-receipt-time-", "capture-receipt-category-", "card-media-open-"]
                            .map { $0 + suffix } + actionIDs)
                        let regions = nodes.map { node in
                            ZoomCardContentRegion(identifier: node.identifier, frame: node.frame,
                                isLeafText: node.role == "AXStaticText" && node.children.isEmpty)
                        }
                        let contentFrames = measuredContent(card: card.frame, regions: regions, allowedIDs: measuredIDs)
                        let whitespace = cardWhitespace(card: card.frame, content: contentFrames)
                        // Production uses 6-point row gaps, 12-point padding and 2-point
                        // vertical exterior padding. An empty conditional row may
                        // leave two adjacent gaps; neither permits a preview slot.
                        try expect(whitespace != nil && whitespace!.largestGap <= 14
                            && whitespace!.leading <= 15 && whitespace!.trailing <= 15,
                            "Measured card content has no empty preview slot or excess edge padding: \(String(describing: whitespace))")
                        let ids = ["capture-receipt-time-", "capture-receipt-category-"].map { $0 + suffix }
                        try expect(ids.allSatisfy { id in nodes.contains { $0.identifier == id && card.frame.insetBy(dx: -1, dy: -1).contains($0.frame) } },
                                   "The compact card still shows original receipt date/time and category")
                        geometry.append(["kind": capture.kind.rawValue, "width": width, "zoom": factor,
                                         "appearance": dark ? "dark" : "light", "cardWidth": card.frame.width,
                                         "cardHeight": card.frame.height, "titleWidth": open.frame.width,
                                         "actionsAboveContent": actionsAboveContent, "file": name + ".png",
                                         "largestContentGap": whitespace?.largestGap ?? -1,
                                         "leadingPadding": whitespace?.leading ?? -1,
                                         "trailingPadding": whitespace?.trailing ?? -1])
                        // AX hides the menu immediately. Its visible attachment then retracts.
                        // Measure the idle card above, and require it to regain those exact bounds.
                        let idleFrame = card.frame
                        let routeBeforeSelection = state.route
                        let selected = selectionTarget.perform("accessibilityPerformPress")
                        await settle()
                        try expect(selected && selection.selectedIDs == [capture.id] && state.route == routeBeforeSelection,
                            "The real selection target selects this card without opening it")
                        let cleared = selectionTarget.perform("accessibilityPerformPress")
                        await settle()
                        try expect(cleared && selection.selectedIDs.isEmpty && state.route == routeBeforeSelection,
                            "The same native selection target clears selection without navigation")
                        let secondary = ["Source and file details", "Comments…", "Add reminder", "Move to Recently Deleted"]
                        if bubble {
                            try await bubbleMoreMenu(more, host: host, state: state, capture: capture,
                                                     primary: ["Copy"], secondary: secondary)
                            let clock = ContinuousClock()
                            let deadline = clock.now.advanced(by: .seconds(2))
                            var restored: CGRect?
                            repeat {
                                restored = cardNodes(in: host).first { $0.identifier == "capture-card-" + suffix }?.frame
                                if restored == idleFrame { break }
                                try await clock.sleep(for: .milliseconds(16))
                            } while clock.now < deadline
                            try expect(restored == idleFrame,
                                       "The dismissed menu gives back its layout space: \(idleFrame) → \(String(describing: restored))")
                        } else {
                            try await nativeMoreMenu(more, window: window, requiredTitles: ["Copy"] + secondary)
                        }
                    }
                }
            }
        }
        try JSONSerialization.data(withJSONObject: geometry, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("compact-card-geometry.json"))
    }

    /// The production preview Button combines its child in the native AX tree.
    /// Mount the same real thumbnail without that wrapper to verify the fallback
    /// identity and reason; the card fixture above still measures its actual action.
    private static func assertUnavailableThumbnail(store: CaptureStore, capture: Capture,
        width: CGFloat, height: CGFloat, factor: CGFloat, dark: Bool, name: String, output: URL) async throws {
        let content = CaptureCardThumbnail(store: store, capture: capture)
            .frame(width: width, height: height).padding(8)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
            .environment(\.daBinWorkspaceStyle, fixtureStyle)
            .environment(\.displayScale, 2).preferredColorScheme(dark ? .dark : .light)
        let host = NSHostingView(rootView: content)
        let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: width + 16, height: height + 16),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        await settle(); host.layoutSubtreeIfNeeded()
        _ = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        await settle()
        var seen = Set<ObjectIdentifier>(), nodes: [ZoomLayoutAX] = []
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ZoomLayoutAX(object: object); nodes.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(host, depth: 0)
        NSAccessibility.unignoredChildren(from: [host]).forEach { visit($0, depth: 0) }
        try saveCardDiagnostic(host: host, window: window, card: nil, nodes: nodes, name: name, output: output)
        let media = nodes.filter { $0.identifier == "card-media-unavailable-" + capture.id.uuidString }
        try expect(media.count == 1 && abs((media.first?.frame.height ?? 0) - height) <= 1,
                   "The real missing-file thumbnail exposes one bounded fallback")
        let label = media.first?.value("accessibilityLabel") as? String ?? ""
        try expect(label.contains("Preview unavailable") && label.contains(CaptureCardPreviewPolicy.fallbackFilename(capture)),
                   "The fallback thumbnail explicitly gives the filename and unavailable reason")
    }

    /// Only concrete card targets and actual leaf text contribute occupancy.
    /// Generic semantic containers do not establish that their area is painted.
    private static func measuredContent(card: CGRect, regions: [ZoomCardContentRegion], allowedIDs: Set<String>) -> [CGRect] {
        let eligible = regions.filter { region in
            (region.isLeafText || region.identifier.map(allowedIDs.contains) == true)
                && region.frame.width > 0 && region.frame.height > 0
                && region.frame != card && card.insetBy(dx: -1, dy: -1).contains(region.frame)
        }
        return eligible.filter { region in
            let contained = eligible.filter { other in
                other.frame != region.frame && region.frame.contains(other.frame)
            }.map(\.frame).sorted { $0.minY < $1.minY }
            // A semantic ancestor spanning distinct painted rows must not fill
            // their intervening whitespace for this density check.
            for (index, lower) in contained.enumerated() {
                if contained.dropFirst(index + 1).contains(where: { $0.minY > lower.maxY + 0.5 }) { return false }
            }
            return true
        }.map(\.frame)
    }

    private static func cardWhitespace(card: CGRect, content: [CGRect])
        -> (largestGap: CGFloat, leading: CGFloat, trailing: CGFloat)? {
        let intervals = content.filter { $0.height > 0 }.sorted { $0.minY < $1.minY }
        guard let first = intervals.first else { return nil }
        var end = first.maxY, largestGap: CGFloat = 0
        for frame in intervals.dropFirst() {
            largestGap = max(largestGap, frame.minY - end)
            end = max(end, frame.maxY)
        }
        return (largestGap, first.minY - card.minY, card.maxY - end)
    }

    private static func saveCardDiagnostic<V: View>(host: NSHostingView<V>, window: NSWindow,
        card: CGRect?, nodes: [ZoomLayoutAX], name: String, output: URL) throws {
        let rect = card.map { host.convert(window.convertFromScreen($0), from: nil).intersection(host.bounds) } ?? host.bounds
        guard rect.width > 0, rect.height > 0, let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(rect.width * 2)), pixelsHigh: Int(ceil(rect.height * 2)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw NSError(domain: "CardDensityBitmap", code: 1)
        }
        bitmap.size = rect.size; host.cacheDisplay(in: rect, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CardDensityPNG", code: 1)
        }
        try png.write(to: output.appendingPathComponent(name + ".png"))
        let bounds = nodes.map { node -> [String: Any] in
            ["identifier": node.identifier ?? "", "role": node.role,
             "label": node.value("accessibilityLabel") as? String ?? "",
             "value": node.value("accessibilityValue") as? String ?? "",
             "x": node.frame.minX, "y": node.frame.minY,
             "width": node.frame.width, "height": node.frame.height]
        }
        try JSONSerialization.data(withJSONObject: bounds, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(name + "-ax.json"))
    }

    private static func narrowFixture(_ card: AnyView, state: AppState, identifiers: [String], name: String, height: CGFloat, output: URL, width: CGFloat = 380) async throws {
        let content = VStack { card; Spacer(minLength: 0) }.padding(12).frame(width: width, height: height, alignment: .topLeading)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 2))
            .environment(\.daBinWorkspaceStyle, fixtureStyle)
            .environment(\.captionSelection, CaptionSelection())
            .environment(\.displayScale, 2).environment(\.daBinTooltipsEnabled, false)
            .preferredColorScheme(.dark).background(Palette.background)
        let host = NSHostingView(rootView: content)
        let window = ZoomLayoutWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: height),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        await settle(); host.layoutSubtreeIfNeeded()
        _ = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        await settle()
        let nodes = cardNodes(in: host)
        try saveCardDiagnostic(host: host, window: window, card: nil, nodes: nodes,
                               name: name + "-before-assertions", output: output)
        for id in identifiers {
            let node = nodes.first { $0.identifier == id }
            try expect(node != nil, "Narrow zoom fixture exposes \(id); available \(nodes.compactMap(\.identifier))")
            if let node {
                try expect(node.frame.width > 0 && window.frame.insetBy(dx: -1, dy: -1).contains(node.frame),
                           "200% control remains visible within \(Int(width))-point frame: \(id), \(node.frame)")
            }
        }
        if name.hasPrefix("today-") {
            let moreID = identifiers.first { $0.hasPrefix("capture-more-") }!
            let suffix = String(moreID.dropFirst("capture-more-".count))
            let more = nodes.first { $0.identifier == moreID }!
            let openPrefix = bubble ? "capture-open-title-" : "today-plan-task-"
            guard let open = nodes.first(where: { $0.identifier == openPrefix + suffix }) else {
                throw NSError(domain: "WorkspaceZoomLayoutTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing task opener \(openPrefix)\(suffix)"])
            }
            for prefix in [openPrefix, "capture-task-status-", "capture-more-", "caption-select-", "capture-project-picker-"] {
                let target = nodes.first { $0.identifier == prefix + suffix }
                try expect(target.map { $0.frame.width >= 31.5 && $0.frame.height >= 31.5 } == true,
                    "The native \(prefix) action retains its 32-point target at 200%")
            }
            try expect(!nodes.contains { node in
                ((bubble ? [] : ["task-focus-duration-", "task-focus-play-"]) + ["today-plan-day-", "capture-copy-", "capture-trash-"])
                    .contains { node.identifier == $0 + suffix && node.frame.width > 0 && node.frame.height > 0 }
            }, "Task scheduling, focus, copy and deletion remain secondary native More actions")
            let selection = nodes.first { $0.identifier == "caption-select-" + suffix }!
            let completion = nodes.first { $0.identifier == "capture-task-status-" + suffix }!
            let rail = selection.frame.union(more.frame)
            let project = nodes.first { $0.identifier == "capture-project-picker-" + suffix }!
            let heading = nodes.first { $0.identifier == "capture-open-title-" + suffix }
            try expect(heading.map { $0.role == "AXButton" && $0.frame.width > 0 && (bubble ? !selection.frame.intersects($0.frame) : selection.frame.maxX <= $0.frame.minX + 1
                && $0.frame.minY < selection.frame.maxY && selection.frame.minY < $0.frame.maxY) } == true,
                "At 200%, the selection circle still precedes the task title in the header")
            for prefix in ["capture-receipt-time-", "capture-receipt-category-"] {
                let receipt = nodes.first { $0.identifier == prefix + suffix }!
                let sameLine = project.frame.minY < receipt.frame.maxY && receipt.frame.minY < project.frame.maxY
                try expect(receipt.frame.maxY <= open.frame.minY + 1
                    && (sameLine ? project.frame.maxX <= receipt.frame.minX + 1 : receipt.frame.maxY <= project.frame.minY + 1)
                    && window.frame.insetBy(dx: -1, dy: -1).contains(receipt.frame),
                    "The task's \(prefix) receipt follows its project and fits below the content at 200%")
            }
            let separateCompletion = bubble ? !open.frame.intersects(completion.frame) && completion.frame.maxY <= rail.minY + 1
                : open.frame.maxY <= rail.minY + 1 && completion.frame.maxX <= open.frame.minX && abs(completion.frame.maxY - open.frame.maxY) <= 1
            try expect(separateCompletion && window.frame.insetBy(dx: -1, dy: -1).contains(completion.frame),
                "Readable task content follows the title row, with its completion action alongside the first line at 200%")
            for prefix in ["capture-project-picker-", "task-priority-tag-"] {
                let metadata = nodes.first { $0.identifier == prefix + suffix }!
                try expect(metadata.frame.maxY <= open.frame.minY + 1,
                    "The task's \(prefix) metadata follows its readable content at 200%")
            }
            let primary = ["Copy task", "Plan for today", "Move up", "Move down"]
            let secondary = ["Set focus time", "Move to Recently Deleted"]
            if bubble {
                guard let id = UUID(uuidString: suffix), let capture = state.store.currentCapture(id: id) else {
                    throw NSError(domain: "WorkspaceZoomLayoutTests", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "The task menu fixture must resolve its saved capture"])
                }
                try await bubbleMoreMenu(more, host: host, state: state, capture: capture,
                                         primary: primary, secondary: secondary)
            } else {
                try await nativeMoreMenu(more, window: window, requiredTitles: primary + secondary)
            }
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * 2), pixelsHigh: Int(height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { throw NSError(domain: "Bitmap", code: 1) }
        bitmap.size = NSSize(width: width, height: height); host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw NSError(domain: "PNG", code: 1) }
        try data.write(to: output.appendingPathComponent(name + "@2x.png"))
    }
}
