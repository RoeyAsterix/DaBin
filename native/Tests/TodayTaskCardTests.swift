import AppKit
import ApplicationServices
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin
import SwiftUI

@MainActor private final class TodayCardReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class TodayCardFixtureWindow: NSWindow {
    var allowsNativeMenuFocus = false
    override var canBecomeKey: Bool { allowsNativeMenuFocus }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// SwiftUI virtual nodes expose public AppKit accessibility selectors without
/// always conforming to the whole NSAccessibility protocol. Inspect only the
/// hierarchy retained by this test's own isolated hosting view.
@MainActor private struct TodayCardAX {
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
    // Native menu titles can expose attributed text on newer macOS versions.
    static func plainText(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { Self.plainText($0) }.first { !$0.isEmpty } ?? ""
    }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var enabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return attribute("AXEnabled") as? Bool ?? false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var accessibleValue: String? { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) }
    /// Native static-text nodes put their displayed text in AXValue. Labels
    /// may instead expose the phrase on a contained text child.
    var readableText: String {
        var seen = Set<ObjectIdentifier>()
        func collect(_ node: TodayCardAX, depth: Int) -> [String] {
            guard depth < 6, seen.insert(ObjectIdentifier(node.object)).inserted else { return [] }
            return [node.label, node.accessibleValue ?? ""] + node.children.flatMap { child in
                guard let object = child as? NSObject else { return [String]() }
                return collect(TodayCardAX(object: object), depth: depth + 1)
            }
        }
        return collect(self, depth: 0).filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    /// SwiftUI Menu bridges to an NSPopUpButtonCell. Its AX frame encloses the
    /// glyph; the backing control view owns the complete clickable target.
    var interactionFrame: NSRect {
        if let cell = object as? NSCell, let view = cell.controlView, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return frame
    }
    func assertUsable(in bounds: CGRect) throws {
        let r = interactionFrame
        guard r.width > 0, r.height > 0, bounds.insetBy(dx: -1, dy: -1).contains(r) else {
            throw NSError(domain: "TodayCardAX", code: 4, userInfo: [NSLocalizedDescriptionKey: "Outside container: \(identifier ?? role) \(r) in \(bounds)"])
        }
    }
    var actions: [String] { (value("accessibilityActionNames") as? [String]) ?? [] }
    func showMenu() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformShowMenu")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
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
            if let values = value(name) as? [Any] { result += values }
        }
        if let values = attribute("AXChildren") as? [Any] { result += values }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

/// Real Today planning actions, compact card geometry and persistence. Fictional
/// temporary archive; card/layout windows are offscreen and non-key. Creation-menu actions
/// briefly admit their same native host on-screen, then restore it. Native More menus use bounded own-process
/// tracking; Copy is routed to a private payload writer. No personal data,
/// general clipboard, notification authorization, network or global pointer events.
@main @MainActor private final class TodayTaskCardTests: NSObject, NSApplicationDelegate {
    // The legacy geometry matrix explicitly covers Classic/Bubble. Orbit has
    // its own disclosure/inline-detail matrix below and a dedicated run mode.
    private static let fixtureStyle: WorkspaceStyle = EnvironmentValues().daBinWorkspaceStyle == .bubble ? .bubble : .classic
    private static var checks = 0
    private static var geometry: [[String: Any]] = []
    private var result: Int32 = 1
    @MainActor private struct Fixture {
        let hosting: NSHostingView<AnyView>
        let window: NSWindow
        let selection: CaptionSelection
        func close() { window.orderOut(nil); window.contentView = nil; window.close() }
    }

    static func main() {
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 90)
        watchdog.setEventHandler { fputs("Today task card QA exceeded 90 seconds\n", stderr); Darwin._exit(2) }
        watchdog.resume()
        defer { watchdog.cancel() }
        let app = NSApplication.shared
        let delegate = TodayTaskCardTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("Today task card QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: TodayTaskCardTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TodayTaskCardTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }
    private static func nodes(_ root: NSObject) -> [TodayCardAX] {
        var seen = Set<ObjectIdentifier>(), result: [TodayCardAX] = []
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = TodayCardAX(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(root, depth: 0)
        if let view = root as? NSView {
            NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        }
        return result
    }
    private static func settle(_ view: NSView) async {
        for _ in 0..<5 { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(35)) }
    }
    private static func find(_ view: NSView, id: String) async throws -> TodayCardAX {
        for _ in 0..<6 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            await settle(view)
        }
        throw failure("Missing Today card control \(id): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))")
    }
    private static func chooseNewTaskFromPlus(_ fixture: Fixture, entryMessage: String) async throws {
        if fixtureStyle == .bubble {
            let plus = try await find(fixture.hosting, id: "timeline-action-add")
            try expect(plus.press(), entryMessage)
            let newTask = try await find(fixture.hosting, id: "new-menu-task")
            try expect(newTask.press(), "The in-board creation menu activates New task")
            await settle(fixture.hosting)
            try expect(!fixture.window.isKeyWindow && !nodes(fixture.hosting).contains { $0.identifier == "new-menu-task" },
                "Choosing New task closes the Bubble menu in the same compact board")
            return
        }
        guard let window = fixture.window as? TodayCardFixtureWindow,
              let screen = NSScreen.screens.first else { throw failure("Native creation needs its owned fixture and a display") }
        let originalFrame = window.frame, wasVisible = window.isVisible
        let previousKeyWindow = NSApp.keyWindow
        let initialPlus = try await find(fixture.hosting, id: "timeline-action-add")
        let visible = screen.visibleFrame
        let target = NSPoint(x: visible.midX, y: visible.maxY - 60)
        let move = NSPoint(x: originalFrame.minX + target.x - initialPlus.interactionFrame.midX,
                           y: originalFrame.minY + target.y - initialPlus.interactionFrame.midY)
        var restored = false
        func restore() {
            guard !restored else { return }; restored = true
            window.orderOut(nil)
            window.allowsNativeMenuFocus = false
            window.setFrame(originalFrame, display: false)
            if wasVisible { window.orderFront(nil) }
            if let previousKeyWindow, previousKeyWindow !== window, previousKeyWindow.isVisible {
                previousKeyWindow.makeKey()
            }
        }
        defer { restore() }
        // Keep content size/identity intact; only place the real Plus anchor on
        // a display and permit key admission for this native popover interaction.
        window.allowsNativeMenuFocus = true
        window.setFrameOrigin(move)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let admissionDeadline = Date().addingTimeInterval(2)
        while (!NSApp.isActive || !window.isKeyWindow) && Date() < admissionDeadline {
            await settle(fixture.hosting)
        }
        try expect(NSApp.isActive && NSApp.keyWindow === window && window.isKeyWindow,
                   "The actual creation menu uses an active owned key window")
        let add = try await find(fixture.hosting, id: "timeline-action-add")
        try expect(add.interactionFrame.width > 0 && add.interactionFrame.height > 0
            && visible.contains(add.interactionFrame), "The actual Plus target is fully on the display before activation")
        try expect(add.press(), entryMessage)
        var task: TodayCardAX?
        let menuDeadline = Date().addingTimeInterval(2)
        repeat {
            await settle(fixture.hosting)
            task = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { nodes($0) }
                .first(where: { $0.identifier == "new-menu-task" })
        } while task == nil && Date() < menuDeadline
        guard let task else { throw failure("Plus did not expose New task in its native popover") }
        try expect(task.press(), "The Plus menu retains the native New task action")
        await settle(fixture.hosting)
        restore()
        await settle(fixture.hosting)
        try expect(window.frame == originalFrame && window.isVisible == wasVisible
            && window.frame.maxX < 0 && !window.isKeyWindow && !window.canBecomeKey,
                   "After the native creation action, the same card/layout host returns offscreen and non-key at its original size")
    }
    private static func fixture<V: View>(_ root: V, size: NSSize, dark: Bool = false, liveMotion: Bool = false,
                                         resizesWidth: Bool = false) async throws -> Fixture {
        let selection = CaptionSelection()
        let content = root.frame(width: resizesWidth ? nil : size.width, height: size.height, alignment: .topLeading)
            .environment(\.daBinWorkspaceStyle, fixtureStyle)
            .background(Palette.background).environment(\.displayScale, 2)
            .environment(\.captionSelection, selection)
            .environment(\.daBinTooltipsEnabled, false).preferredColorScheme(dark ? .dark : .light)
            .transaction {
                if !liveMotion { $0.animation = nil; $0.disablesAnimations = true }
            }
        let hosting = NSHostingView(rootView: AnyView(content))
        hosting.frame = NSRect(origin: .zero, size: size); hosting.wantsLayer = true
        let window = TodayCardFixtureWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.appearance = appearance; hosting.appearance = appearance; window.contentView = hosting
        window.orderFront(nil)
        await settle(hosting)
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        if activation != .success {
            window.orderOut(nil); window.contentView = nil; window.close()
            throw failure("Own-process accessibility activation failed: \(activation.rawValue)")
        }
        await settle(hosting)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow, "Today fixtures remain offscreen and non-key")
        return Fixture(hosting: hosting, window: window, selection: selection)
    }
    private static func bitmap(_ view: NSView, rect: NSRect) throws -> NSBitmapImageRep {
        let bounds = rect.intersection(view.bounds).integral
        guard bounds.width > 0, bounds.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
                pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw failure("Cannot allocate Today evidence bitmap: \(rect)")
        }
        bitmap.size = bounds.size; view.cacheDisplay(in: bounds, to: bitmap)
        return bitmap
    }
    private static func snapshot(_ view: NSView, at url: URL) throws {
        guard let png = try bitmap(view, rect: view.bounds).representation(using: .png, properties: [:]) else {
            throw failure("Cannot encode Today card PNG")
        }
        try png.write(to: url, options: .atomic)
    }
    /// Native frames verify reading order even when the compact footer wraps.
    private static func assertProjectPriority(_ capture: Capture, fixture: Fixture) async throws {
        let project = try await find(fixture.hosting, id: "capture-project-picker-\(capture.id.uuidString)")
        let header = try await find(fixture.hosting, id: "capture-project-priority-\(capture.id.uuidString)")
        try expect(project.accessibleValue == (capture.projectName ?? "Unfiled"),
                   "Project remains fully named to accessibility even when visually truncated")
        try expect(project.frame.width > 24 && project.frame.height >= 28 && project.frame.height <= 32,
                   "Project chip has a usable target and stays on one compact line")
        try expect(header.frame.insetBy(dx: -1, dy: -1).contains(project.frame),
                   "Project stays inside its metadata row at compact and expanded widths")
        let clock = try await find(fixture.hosting, id: "capture-receipt-time-\(capture.id.uuidString)")
        let category = try await find(fixture.hosting, id: "capture-receipt-category-\(capture.id.uuidString)")
        let sameLine = project.frame.minY < clock.frame.maxY && clock.frame.minY < project.frame.maxY
        try expect(sameLine ? project.frame.maxX <= clock.frame.minX + 1 : clock.frame.maxY <= project.frame.minY + 1,
                   "Date and time follow the project horizontally or on the next row at compact widths")
        try expect(header.frame.insetBy(dx: -1, dy: -1).contains(clock.frame),
                   "The original capture date and time fit inside the same metadata footer")
        let priority = capture.taskPlanning?.priority ?? .none
        if capture.isTask && priority != .none {
            let badge = try await find(fixture.hosting, id: "task-priority-tag-\(capture.id.uuidString)")
            let categoryBesidePriority = category.frame.minY < badge.frame.maxY && badge.frame.minY < category.frame.maxY
            try expect(categoryBesidePriority ? category.frame.maxX <= badge.frame.minX + 1 : badge.frame.maxY <= category.frame.minY + 1,
                       "Priority follows the capture receipt and remains distinct when it wraps")
            try expect(header.frame.insetBy(dx: -1, dy: -1).contains(badge.frame),
                       "Long project names reserve room for the complete priority label")
        } else {
            try expect(!nodes(fixture.hosting).contains { $0.identifier == "task-priority-tag-\(capture.id.uuidString)" },
                       "No priority and ordinary captures add no inactive priority target")
        }
        if let name = capture.projectName, name.count > 100 {
            let intrinsic = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
            try expect(intrinsic > project.frame.width,
                       "Long-project fixture exercises genuine horizontal compression while retaining its accessible name")
        }
    }


    @MainActor private final class MenuTracking {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        weak var window: NSWindow?
        private(set) var menus: [NSMenu] = []
        private(set) var ended = Set<ObjectIdentifier>()
        private(set) var timedOut = false
        init(window: NSWindow?) { self.window = window }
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
    private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }
    private static func nativeMenu(_ fixture: Fixture, id: String, containing title: String) async throws -> NSMenu {
        let target = try await find(fixture.hosting, id: id), tracking = MenuTracking(window: fixture.window)
        let center = NotificationCenter.default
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
        var accepted = target.actions.contains("AXShowMenu") ? target.showMenu() : false
        if !accepted && tracking.menus.isEmpty && target.actions.contains("AXPress") { accepted = target.press() }
        if !accepted && tracking.menus.isEmpty {
            let frame = target.interactionFrame
            try expect(fixture.window.frame.insetBy(dx: -1, dy: -1).contains(frame), "More tracking starts inside its own window")
            let point = fixture.window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let stamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: stamp,
                windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: stamp + 0.02,
                windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
                throw failure("Cannot create the owned More menu click")
            }
            NSApp.postEvent(up, atStart: true); fixture.window.sendEvent(down)
            if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                try expect(remaining.windowNumber == fixture.window.windowNumber, "More release belongs only to its fixture")
                fixture.window.sendEvent(remaining)
            }
        }
        await settle(fixture.hosting)
        guard let menu = tracking.menus.first(where: { menuItems($0).contains { $0.title == title } }) else {
            throw failure("Actual More control must expose the native menu containing \(title)")
        }
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)), "More menu closes before item dispatch")
        return menu
    }
    private struct MenuEntry {
        let title: String
        let enabled: Bool
        let activate: () -> Bool
    }

    // Standalone task cards get the same floating menu host that BoardView
    // supplies in the app. Classic still uses its actual AppKit menu tracking.
    private static func menuFixture<V: View>(_ content: V, size: NSSize, dark: Bool = false) async throws -> Fixture {
        try await fixture(content.frame(width: size.width, height: size.height, alignment: .topLeading)
            .daBinBubbleMenuHost(), size: size, dark: dark)
    }

    private static func openMenu(_ fixture: Fixture, id: String, containing title: String) async throws -> [MenuEntry] {
        if fixtureStyle == .classic {
            let menu = try await nativeMenu(fixture, id: id, containing: title)
            return menuItems(menu).map { item in
                MenuEntry(title: item.title, enabled: item.isEnabled && !item.isHidden) { [owner = item.menu] in
                    guard let owner, item.isEnabled && !item.isHidden && item.action != nil else { return false }
                    owner.performActionForItem(at: owner.index(of: item))
                    return true
                }
            }
        }
        let trigger = try await find(fixture.hosting, id: id)
        try expect(trigger.press(), "The Bubble menu opens from its actual card control")
        let root = try await find(fixture.hosting, id: "bubble-action-menu")
        let section: String?
        switch title {
        case "Set focus time", "Move to tomorrow", "Plan for today", "Focus and schedule task",
             "Start focus", "Pause focus", "Resume focus", "Reset focus", "Snooze until tomorrow": section = "edit"
        case "Minimize capture", "Expand capture", "Move up", "Move down": section = "organize"
        default: section = title.hasPrefix("Captured ") ? "files" : nil
        }
        if let section {
            guard let submenu = nodes(root.object).first(where: { $0.identifier?.hasPrefix("capture-menu-" + section + "-") == true }) else {
                throw failure("Missing grouped task menu section " + section)
            }
            try expect(submenu.press(), "The Bubble task menu opens its " + section + " page")
            await settle(fixture.hosting)
        }
        return try await bubbleMenuEntries(fixture)
    }

    private static func bubbleMenuEntries(_ fixture: Fixture) async throws -> [MenuEntry] {
        let panel = try await find(fixture.hosting, id: "bubble-action-menu")
        return nodes(panel.object).compactMap { entry in
            guard entry.role == "AXButton" || entry.role == "AXStaticText" else { return nil }
            return MenuEntry(title: entry.label.isEmpty ? entry.accessibleValue ?? "" : entry.label,
                             enabled: entry.role == "AXButton" && entry.enabled, activate: entry.press)
        }
    }

    private static func select(_ title: String, from entries: [MenuEntry], in fixture: Fixture) async throws {
        guard let command = entries.first(where: { $0.title == title && $0.enabled }) else {
            throw failure("Missing enabled menu command " + title + ": " + entries.map(\.title).joined(separator: ", "))
        }
        try expect(command.activate(), "The menu dispatches " + title)
        await settle(fixture.hosting)
    }

    private static func selectMenu(_ fixture: Fixture, id: String, title: String) async throws {
        let entries = try await openMenu(fixture, id: id, containing: title)
        try await select(title, from: entries, in: fixture)
    }
    private static func assertGeometry(_ task: Capture, fixture: Fixture, width: CGFloat, factor: CGFloat) async throws {
        let ids = ["capture-task-status", "today-plan-task", "capture-more", "caption-select"].map { $0 + "-" + task.id.uuidString }
        var controls: [TodayCardAX] = []
        for id in ids {
            let node = try await find(fixture.hosting, id: id), target = node.interactionFrame
            try expect(target.width >= 31.5 && target.height >= 31.5,
                       "\(id) keeps a 32-point native target at \(Int(width)) / \(Int(factor * 100))%: \(target)")
            try expect(target.origin.x.isFinite && target.origin.y.isFinite
                && fixture.window.frame.insetBy(dx: -1, dy: -1).contains(target), "\(id) is finite and fully inside its viewport")
            controls.append(node)
        }
        for index in controls.indices { for other in controls.indices where other > index {
            let overlap = controls[index].interactionFrame.intersection(controls[other].interactionFrame)
            try expect(overlap.isNull || overlap.width <= 1 || overlap.height <= 1,
                       "Visible task targets never overlap: \(ids[index]), \(ids[other]), \(overlap)")
        } }
        let title = controls[1]
        let isBubble = fixtureStyle == .bubble
        let complete = controls[0].interactionFrame
        if isBubble {
            let focus = try await find(fixture.hosting, id: "task-focus-play-\(task.id.uuidString)").interactionFrame
            let sharesRow = abs(focus.midY - complete.midY) <= 1
            try expect(complete.maxY <= title.interactionFrame.minY
                && (sharesRow ? focus.maxX <= complete.minX : complete.maxY <= focus.minY),
                "Bubble completion follows the focus control beside it or on the next row below the content")
        } else {
            try expect(complete.maxX <= title.interactionFrame.minX
                && abs(complete.maxY - title.interactionFrame.maxY) <= 1,
                "Classic completion sits beside the task content's first line with an independent target")
        }
        try expect(title.readableText.contains(task.title), "The clickable title retains its complete accessible text")
        try expect(title.interactionFrame.height <= 220,
                   "The task title and description retain a bounded readable open target")
        let visible = nodes(fixture.hosting)
        for id in ["today-move-up-", "today-move-down-", "capture-collapse-", "capture-trash-"].map({ $0 + task.id.uuidString })
            + [CaptureCopyButton.accessibilityIdentifier(for: [task])] {
            try expect(!visible.contains { $0.identifier == id }, "Secondary control \(id) is not duplicated on the card surface")
        }
        try expect(visible.filter { $0.identifier == ids[1] && $0.role == "AXButton" }.count == 1, "The title is the single visible Task-plan entry point")
        try await assertProjectPriority(task, fixture: fixture)
        let due = try await find(fixture.hosting, id: "today-task-deadline-\(task.id.uuidString)")
        let date = task.taskPlanning!.deadline!.formatted(date: .abbreviated, time: .omitted)
        try expect(due.readableText.contains("Due") && due.readableText.contains(date), "Due date retains its explicit deadline meaning")
        let plannedTime = try await find(fixture.hosting, id: "today-task-planned-time-\(task.id.uuidString)")
        let time = task.taskPlanning!.plannedTime!
        let plannedTimeSemantic = "Planned today at \(time)"
        try expect(plannedTime.label == plannedTimeSemantic || plannedTime.accessibleValue == plannedTimeSemantic,
                   "Planned-today time retains its complete semantic accessibility label: label=\(plannedTime.label), value=\(plannedTime.accessibleValue ?? "nil"), role=\(plannedTime.role), frame=\(plannedTime.frame), id=\(plannedTime.identifier ?? "nil")")
        let metadataOverlap = plannedTime.frame.intersection(due.frame)
        try expect(plannedTime.role == "AXStaticText" && due.role == "AXStaticText"
                   && plannedTime.identifier != due.identifier
                   && (metadataOverlap.isNull || metadataOverlap.width <= 1 || metadataOverlap.height <= 1),
                   "Planned time and deadline remain separate, non-overlapping metadata roles")
        try expect(plannedTime.frame.width > 0 && plannedTime.frame.height > 0
                   && fixture.window.frame.insetBy(dx: -1, dy: -1).contains(plannedTime.frame),
                   "Explicit planned-today time remains fully readable inside every viewport")
        try expect(title.readableText.contains(captureClock(task)),
                   "Open content retains the original receipt time in accessibility")
        let container = try await find(fixture.hosting, id: "today-task-card-\(task.id.uuidString)")
        let choose = controls[3]
        let disclosure = try await find(fixture.hosting, id: "today-task-checklist-summary-" + task.id.uuidString)
        let selectionAboveContent = choose.frame.minY >= title.interactionFrame.maxY - 1
        // Bubble keeps the selection in its upper-left rail when the reading
        // column fits beside it; narrower proposals move the content below.
        // Classic retains a dedicated header row above the description.
        let selectionBesideContent = choose.frame.maxX <= title.interactionFrame.minX
            && abs(choose.frame.maxY - title.interactionFrame.maxY) <= 1
        try expect((selectionAboveContent || (isBubble && selectionBesideContent)) &&
                   disclosure.frame.maxY <= title.interactionFrame.minY + 1 &&
                   container.frame.insetBy(dx: -1, dy: -1).contains(disclosure.frame),
                   "Selection remains at the upper left without covering the description, with subtasks directly below at \(width) / \(factor): selection \(choose.frame), title \(title.interactionFrame), subtasks \(disclosure.frame), card \(container.frame)")
        try expect(abs(choose.frame.midY - controls[2].interactionFrame.midY) <= 1
            && choose.frame.maxX <= controls[2].interactionFrame.minX,
            "Task selection and overflow retain distinct targets in the top row")
        try expect(choose.press(), "The permanent Task selection target is actionable")
        await settle(fixture.hosting)
        try expect(fixture.selection.selectedIDs == [task.id], "Task selection enters the bulk-action scope")
        let deselect = try await find(fixture.hosting, id: "caption-select-\(task.id.uuidString)")
        try expect(deselect.press(), "A selected Task remains directly deselectable")
        await settle(fixture.hosting)
        try expect(fixture.selection.selectedIDs.isEmpty, "Task deselection clears its bulk-action scope")
        // Bubble exposes its timer and completion below the reading column,
        // unlike Classic's inline completion. The populated normal-size Bubble
        // fixture reaches 315 pt; 320 keeps those controls while still rejecting
        // an extra 32-point row. Classic and enlarged-text caps stay unchanged.
        let budget: CGFloat = factor <= 1 ? (isBubble ? 320 : 310) : 420
        try expect(container.frame.height > 0 && container.frame.height <= budget,
                   "Populated task card stays within its \(Int(budget))-point density budget: \(container.frame)")
        geometry.append(["width": width, "zoom": factor, "card": NSStringFromRect(container.frame),
                         "title": NSStringFromRect(title.interactionFrame), "heightBudget": budget,
                         "controls": Dictionary(uniqueKeysWithValues: zip(ids, controls).map { ($0.0, NSStringFromRect($0.1.interactionFrame)) })])
    }

    private static func assertToolbar(_ fixture: Fixture, project: String, assistanceEnabled: Bool) async throws {
        let toolbar = try await find(fixture.hosting, id: "today-toolbar")
        let visible = fixture.window.frame.insetBy(dx: -1, dy: -1)
        var controls: [TodayCardAX] = []
        let tabIDs = ["task-view-today", "task-view-later", "task-view-done"]
        let scope: TodayCardAX?
        if assistanceEnabled { scope = try await find(fixture.hosting, id: "task-view-scope") }
        else { scope = nodes(fixture.hosting).first { $0.identifier == "task-view-scope" } }
        // With no adjacent action, SwiftUI can merge the sole child group into
        // its toolbar AX element. Its real tab children must still be present.
        try expect(scope != nil || (!assistanceEnabled && Set(nodes(toolbar.object).compactMap(\.identifier)).isSuperset(of: tabIDs)),
                   "The task-view group remains dedicated beside assistance, or exposes its complete merged toolbar children")
        let scopeFrame = scope?.frame ?? toolbar.frame
        for id in tabIDs + ["workspace-project-picker"] {
            _ = try await find(fixture.hosting, id: id)
            let matches = nodes(fixture.hosting).filter { $0.identifier == id }
            guard let control = matches.first(where: {
                ["AXButton", "AXMenuButton", "AXPopUpButton"].contains($0.role)
                    || $0.actions.contains("AXPress") || $0.actions.contains("AXShowMenu")
            }) else { throw failure("Task toolbar needs an actionable native control for \(id)") }
            try expect(control.frame.width > 0 && control.frame.height > 0 && visible.contains(control.frame)
                && visible.contains(control.interactionFrame), "Task toolbar control \(id) stays inside its compact viewport")
            let minimumHeight: CGFloat = id == "workspace-project-picker" ? 32 : 28
            try expect(control.interactionFrame.width >= 28 && control.interactionFrame.height >= minimumHeight,
                       "Task toolbar control \(id) retains a usable native target: \(NSStringFromRect(control.interactionFrame)), minimum height \(minimumHeight)")
            controls.append(control)
        }
        let tabs = controls.filter { tabIDs.contains($0.identifier ?? "") }
        try expect(tabs.allSatisfy { abs($0.frame.midY - tabs[0].frame.midY) <= 2 },
                   "The three visibly named task tabs share one row at \(Int(fixture.hosting.bounds.width)) points")
        let horizontal = tabs.map(\.interactionFrame).sorted { $0.minX < $1.minX }
        for tab in tabs {
            let labelWidth = (tab.label as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
            ]).width
            try expect(tab.interactionFrame.width >= labelWidth + 11,
                       "Each task tab fits its complete label and horizontal padding")
        }
        try expect(horizontal.count == tabIDs.count && horizontal.allSatisfy { abs($0.width - horizontal[0].width) <= 2 }
            && abs(horizontal[0].minX - scopeFrame.minX) <= 3
            && abs(horizontal[horizontal.count - 1].maxX - scopeFrame.maxX) <= 3,
                   "Today, Upcoming and Completed fill their own task-view group with equal-width targets")
        try expect(zip(horizontal, horizontal.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
                   "Labeled task tabs remain distinct without overlap")
        try expect(toolbar.frame.height >= 32 && toolbar.frame.height <= 42
            && toolbar.frame.insetBy(dx: -1, dy: -1).contains(scopeFrame)
            && tabs.allSatisfy { scopeFrame.insetBy(dx: -1, dy: -1).contains($0.interactionFrame) },
                   "Task-specific toolbar keeps the named tabs on one compact row")
        var actionFrame: NSRect?
        if assistanceEnabled {
            let action = try await find(fixture.hosting, id: "task-find-actions")
            try expect(action.enabled && (action.role == "AXButton" || action.actions.contains("AXPress"))
                && action.label == "Find actions", "The adjacent task-assistance action stays independently named and actionable")
            try expect(action.interactionFrame.width >= 28 && action.interactionFrame.height >= 28
                && visible.contains(action.interactionFrame)
                && toolbar.frame.insetBy(dx: -1, dy: -1).contains(action.interactionFrame),
                       "Find actions keeps its own usable native target inside the task toolbar")
            try expect(scopeFrame.maxX <= action.interactionFrame.minX - 4
                && abs(action.interactionFrame.midY - scopeFrame.midY) <= 2,
                       "Find actions occupies separate space beside the equal-width task-view group without overlap")
            actionFrame = action.interactionFrame
        } else {
            try expect(!nodes(fixture.hosting).contains { $0.identifier == "task-find-actions" }
                && abs(scopeFrame.minX - toolbar.frame.minX) <= 3,
                       "With assistance off, the toolbar retains its task-view group without an empty action target")
        }
        let projectControl = controls.first { $0.identifier == "workspace-project-picker" }!
        let header = try await find(fixture.hosting, id: "board-header")
        try expect(header.frame.insetBy(dx: -1, dy: -1).contains(projectControl.frame)
            && toolbar.frame.maxY <= header.frame.minY + 1,
                   "The shared project chooser stays in the fixed header above task-specific controls")
        try expect(!nodes(fixture.hosting).contains { $0.identifier == "today-project-picker" },
                   "Tasks does not repeat the global project chooser below the header")
        try expect(projectControl.label.contains(project), "Project filter exposes its complete selected project name")
        try expect(projectControl.interactionFrame.width >= 72,
                   "The compact project chooser reserves space for its name rather than just a folder glyph")
        let idleSelectionIDs: Set<String> = ["today-plan-summary", "caption-selection-count",
                                             "caption-select-all", "caption-selection-actions"]
        try expect(!nodes(fixture.hosting).contains { idleSelectionIDs.contains($0.identifier ?? "") },
                   "Unselected Tasks has no item-count or Select all section at any tested width and appearance")
        try expect(!nodes(fixture.hosting).contains { $0.identifier == "today-add-task" },
                   "Tasks adds no duplicate creation action beneath the shared BoardView plus")
        for (id, label) in [("task-view-today", "Today"), ("task-view-later", "Upcoming"), ("task-view-done", "Completed")] {
            try expect(controls.first { $0.identifier == id }?.label == label,
                       "Named task tab \(id) retains its complete accessibility label")
        }
        geometry.append(["surface": "task-toolbar", "width": fixture.hosting.bounds.width,
                         "toolbar": NSStringFromRect(toolbar.frame), "scope": NSStringFromRect(scopeFrame),
                         "scopeAccessibility": scope == nil ? "mergedIntoToolbar" : "dedicatedGroup",
                         "assistanceEnabled": assistanceEnabled, "findActions": actionFrame.map(NSStringFromRect) ?? "absent",
                         "idleSelectionToolbarVisible": false,
                         "controls": Dictionary(uniqueKeysWithValues: controls.map { ($0.identifier!, NSStringFromRect($0.frame)) })])
    }

    private static func checkInlineSteps(state: AppState, root: URL) async throws {
        let steps = [
            TaskChecklistItem(text: "Compare the two map legends", isCompleted: true),
            TaskChecklistItem(text: "Confirm the trail names"),
            TaskChecklistItem(text: "Add the date"),
            TaskChecklistItem(text: "Review the map scale"),
            TaskChecklistItem(text: "Send the approved map")
        ]
        let description = "Use the revised field notes for the published map."
        let task = try state.store.createTask(text: description, planning: TaskPlanning(checklist: steps))
        try state.store.renameCaption(task, to: "Publish the field map")
        state.showReminders()
        let host = try await fixture(TodayTaskCard(state: state, capture: task).padding(14),
                                     size: NSSize(width: 380, height: 840), dark: true)
        defer { host.close() }
        let suffix = task.id.uuidString
        let summaryID = "today-task-checklist-summary-" + suffix
        let prefix = "today-task-step-" + suffix + "-"
        let content = try await find(host.hosting, id: "today-plan-task-" + suffix)
        let summary = try await find(host.hosting, id: summaryID)
        try expect(content.readableText.contains(description) && summary.frame.maxY <= content.frame.minY + 1,
                   "The subtask disclosure sits below the task's own description")
        var top = summary.frame.minY
        for step in steps {
            let row = try await find(host.hosting, id: prefix + step.id.uuidString)
            try expect(row.readableText.contains(step.text) && row.frame.height > 0 && row.frame.maxY <= top + 1 &&
                       host.window.frame.insetBy(dx: -1, dy: -1).contains(row.frame),
                       "All five subtasks are visible in their saved order, including " + step.text)
            top = row.frame.minY
        }
        let last = try await find(host.hosting, id: prefix + steps[4].id.uuidString)
        try expect(last.press(), "The last subtask can be checked directly on its card")
        await settle(host.hosting)
        var expected = steps
        expected[4].isCompleted = true
        try expect(task.taskPlanning?.checklist == expected && !task.isCompleted && state.route == .reminders &&
                   host.selection.selectedIDs.isEmpty, "Checking one subtask leaves the parent open and unselected")
        let expanded = try await find(host.hosting, id: summaryID)
        try expect(expanded.press(), "The user can collapse the inline checklist")
        await settle(host.hosting)
        try expect(!nodes(host.hosting).contains { $0.identifier?.hasPrefix(prefix) == true },
                   "Collapsing the checklist hides every row")
        let collapsed = try await find(host.hosting, id: summaryID)
        try expect(collapsed.press(), "The user can reopen the checklist from its summary")
        await settle(host.hosting)
        _ = try await find(host.hosting, id: prefix + steps[4].id.uuidString)
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopened.cancelArchiveRepair() }
        try expect(reopened.currentCapture(id: task.id)?.taskPlanning?.checklist == expected,
                   "Checking a subtask preserves its order, siblings and completion after reopening the archive")
    }

    private static func checkToolbar(state: AppState, todayTask: Capture, unfiledTask: Capture,
                                     evidence: URL, captured: Date, tomorrow: String) async throws {
        let suite = "DaBinTodaySharedToolbar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        theme.setWorkspaceStyle(.classic)
        theme.setShowTooltips(false)
        let project = todayTask.projectName!
        let future = try state.store.createTask(text: "Fictional future project review", at: captured,
                                                planning: TaskPlanning(plannedDay: tomorrow))
        try state.store.setOrganization(future, pinned: false, projectName: project)
        let finished = try state.store.createTask(text: "Fictional approved project handover", at: captured)
        try state.store.setOrganization(finished, pinned: false, projectName: project)
        try state.store.setTaskCompleted(finished, completed: true)
        state.showReminders(); state.libraryProject = project; state.todayPlanningScope = "today"
        for width in [CGFloat(380), 400, 760, 1200] { for dark in [false, true] { for assistanceEnabled in [true, false] {
            defaults.set(assistanceEnabled, forKey: LocalAssistancePreference.enabledKey)
            theme.setDarkMode(dark)
            let screen = try await fixture(BoardView(state: state, theme: theme).defaultAppStorage(defaults),
                                           size: NSSize(width: width, height: 1100), dark: dark)
            let suffix = assistanceEnabled ? "" : "-assistance-off"
            do {
                try await assertToolbar(screen, project: project, assistanceEnabled: assistanceEnabled)
                try snapshot(screen.hosting, at: evidence.appendingPathComponent("task-toolbar-\(Int(width))-\(dark ? "dark" : "light")\(suffix)@2x.png"))
                screen.close()
            } catch {
                try? snapshot(screen.hosting, at: evidence.appendingPathComponent("task-toolbar-\(Int(width))-\(dark ? "dark" : "light")\(suffix)-failure@2x.png"))
                screen.close(); throw error
            }
        } } }
        theme.setDarkMode(false)
        defaults.set(true, forKey: LocalAssistancePreference.enabledKey)
        let screen = try await fixture(BoardView(state: state, theme: theme).defaultAppStorage(defaults), size: NSSize(width: 380, height: 1400))
        defer { screen.close() }
        let cardID: (Capture) -> String = { "today-task-card-" + $0.id.uuidString }
        _ = try await find(screen.hosting, id: cardID(todayTask))
        try expect(!nodes(screen.hosting).contains { $0.identifier == cardID(unfiledTask) },
                   "The selected project filters today's task cards")
        let selectTask = try await find(screen.hosting, id: "caption-select-" + todayTask.id.uuidString)
        try expect(selectTask.press(), "The task card selects itself without an idle Select all section")
        await settle(screen.hosting)
        let selectedCount = try await find(screen.hosting, id: "caption-selection-count")
        try expect(selectedCount.readableText.contains("1 selected") && state.route == .reminders,
                   "Card selection reveals its selected count without opening the task")
        let visible = screen.window.frame.insetBy(dx: -1, dy: -1)
        for id in ["caption-select-all", "caption-copy-selected", "caption-export-selected",
                   "caption-archive-selected", "caption-delete-selected", "caption-clear-selection"] {
            let action = try await find(screen.hosting, id: id)
            try expect(action.role == "AXButton"
                && action.object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
                && visible.contains(action.interactionFrame)
                && action.interactionFrame.width > 0 && action.interactionFrame.height >= 28,
                       "Selected Tasks retains the accessible bulk action \(id) in the compact viewport: role=\(action.role), actions=\(action.actions), frame=\(action.interactionFrame), viewport=\(visible)")
        }
        let selectAll = try await find(screen.hosting, id: "caption-select-all")
        try expect(selectAll.press(), "The contextual Select all button supports native activation")
        await settle(screen.hosting)
        let allSelectedCount = try await find(screen.hosting, id: "caption-selection-count")
        try expect(allSelectedCount.readableText.contains("1 selected"),
                   "Select all retains exactly the visible task selection")
        try snapshot(screen.hosting, at: evidence.appendingPathComponent("task-selected-actions-380-light@2x.png"))
        let clearSelection = try await find(screen.hosting, id: "caption-clear-selection")
        try expect(clearSelection.press(), "Clear selection supports native activation")
        await settle(screen.hosting)
        try expect(!nodes(screen.hosting).contains { $0.identifier == "caption-selection-actions"
            || $0.identifier == "caption-selection-count" || $0.identifier == "caption-select-all" },
                   "Clearing task selection removes the entire bulk row again")
        let deselectedTask = try await find(screen.hosting, id: "caption-select-" + todayTask.id.uuidString)
        try expect(deselectedTask.accessibleValue == "Not selected",
                   "Clearing the contextual toolbar leaves the permanent card selector available and unselected")
        let upcoming = try await find(screen.hosting, id: "task-view-later")
        try expect(upcoming.press(), "Upcoming icon supports native activation")
        await settle(screen.hosting)
        try expect(state.todayPlanningScope == "later", "Upcoming icon selects the future task scope")
        _ = try await find(screen.hosting, id: cardID(future))
        try expect(!nodes(screen.hosting).contains { $0.identifier == cardID(finished) },
                   "Upcoming excludes completed tasks")
        let completed = try await find(screen.hosting, id: "task-view-done")
        try expect(completed.press(), "Completed icon supports native activation")
        await settle(screen.hosting)
        try expect(state.todayPlanningScope == "done", "Completed icon selects the finished task scope")
        _ = try await find(screen.hosting, id: cardID(finished))
        try expect(!nodes(screen.hosting).contains { $0.identifier == cardID(future) },
                   "Completed excludes unfinished future tasks")
        let today = try await find(screen.hosting, id: "task-view-today")
        try expect(today.press(), "Today icon supports native activation")
        await settle(screen.hosting)
        try expect(state.todayPlanningScope == "today", "Today icon restores the current plan")
        _ = try await find(screen.hosting, id: cardID(todayTask))
        try await selectSharedProject(screen, title: "All projects")
        try expect(state.libraryProject == nil, "The shared project popover restores all projects")
        _ = try await find(screen.hosting, id: cardID(unfiledTask))
        try await selectSharedProject(screen, title: project)
        try expect(state.libraryProject == project, "The shared project popover selects the complete project name")
        try expect(!nodes(screen.hosting).contains { $0.identifier == cardID(unfiledTask) },
                   "Project selection immediately filters the displayed task cards")
        try expect(!nodes(screen.hosting).contains { $0.identifier == "today-add-task" },
                   "The integrated task page has no duplicate Add action")
        try await chooseNewTaskFromPlus(screen,
            entryMessage: "The single shared BoardView plus retains its native creation action")
        try expect(state.route == .newTask && state.newTaskProject == project,
                   "Shared plus creates a task in the selected project")
        try expect(state.newTaskDraft.planning.plannedDay == nil,
                   "The shared creation action leaves optional planning for the user")
    }

    /// Exercise the actual shared popover, including native activation and
    /// dismissal, rather than substituting a direct project-state assignment.
    private static func selectSharedProject(_ fixture: Fixture, title: String) async throws {
        let picker = try await find(fixture.hosting, id: "workspace-project-picker")
        try expect(picker.press(), "The shared project picker supports native activation")
        if fixtureStyle == .bubble {
            _ = try await find(fixture.hosting, id: "project-picker-search")
            guard let choice = nodes(fixture.hosting).first(where: { $0.label == "Project " + title && $0.role == "AXButton" }) else {
                throw failure("The in-board project picker did not present Project \(title)")
            }
            try expect(choice.press(), "The in-board project choice \(title) supports native activation")
            await settle(fixture.hosting)
            try expect(!nodes(fixture.hosting).contains { $0.identifier == "project-picker-search" },
                "Selecting \(title) dismisses the in-board project chooser")
            return
        }
        var popover: NSWindow?
        for _ in 0..<6 {
            await settle(fixture.hosting)
            popover = NSApp.windows.first { candidate in
                guard candidate !== fixture.window, candidate.isVisible,
                      let content = candidate.contentView else { return false }
                return nodes(content).contains { $0.identifier == "project-picker-search" }
            }
            if popover != nil { break }
        }
        guard let popover, let content = popover.contentView else {
            throw failure("The shared project picker must present its actual popover")
        }
        defer { if popover.isVisible { popover.close() } }
        guard let choice = nodes(content).first(where: { $0.label == "Project " + title && $0.role == "AXButton" }) else {
            throw failure("The shared project popover is missing Project \(title)")
        }
        try expect(choice.press(), "The shared project choice \(title) supports native activation")
        for _ in 0..<6 where popover.isVisible { await settle(fixture.hosting) }
        try expect(!popover.isVisible, "Selecting \(title) dismisses the shared project popover")
        await settle(fixture.hosting)
    }

    /// The global chooser distinguishes Unfiled from All projects even though
    /// both use a nil project name. Verify rendered task identities and controls,
    /// rather than deriving expected membership from the production policy.
    private static func checkSharedUnfiledTaskScopes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinTaskScopeCards-\(UUID())", isDirectory: true)
        let suite = "DaBinTaskScopeCards.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Task scope QA must not access the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: TodayCardReminderClient()), autoCapture: auto)
        defer {
            auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            store.cancelArchiveRepair(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root)
        }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        theme.setWorkspaceStyle(.classic)
        theme.setShowTooltips(false)
        let project = "Fictional Scope Client"
        let today = CaptureCalendar.dayString(Date())
        let tomorrow = CaptureCalendar.dayString(Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        var unfiled: [String: Capture] = [:], named: [String: Capture] = [:]
        for (scope, day) in [("today", today), ("later", tomorrow), ("done", today)] {
            let loose = try store.createTask(text: "Fictional unfiled \(scope) task", planning: TaskPlanning(plannedDay: day))
            let filed = try store.createTask(text: "Fictional named \(scope) task", planning: TaskPlanning(plannedDay: day))
            try store.setOrganization(filed, pinned: false, projectName: project)
            if scope == "done" {
                try store.setTaskCompleted(loose, completed: true)
                try store.setTaskCompleted(filed, completed: true)
            }
            unfiled[scope] = loose; named[scope] = filed
        }
        state.showReminders()
        try expect(state.navigateProject(project), "Task scope fixture starts in its named project")
        let screen = try await fixture(BoardView(state: state, theme: theme), size: NSSize(width: 760, height: 1500))
        defer { screen.close() }
        try await selectSharedProject(screen, title: "Unfiled")
        try expect(state.libraryProject == nil && state.workspace.explorerUnfiledOnly,
                   "The native global project choice distinguishes Unfiled from All projects on Tasks")
        try await chooseNewTaskFromPlus(screen,
            entryMessage: "Global plus opens creation choices from the Unfiled scope")
        let draftText = "Keep this explicitly unfiled fictional draft"
        state.newTaskDraft.text = draftText
        try expect(state.route == .newTask && state.newTaskDraft.destination != nil && state.newTaskProject == nil,
                   "A task started in global Unfiled owns an explicit Unfiled destination")
        state.showReminders()
        await settle(screen.hosting)

        for choice in ["Unfiled", "All projects", project] {
            try await selectSharedProject(screen, title: choice)
            try expect(state.route == .reminders && state.libraryProject == (choice == project ? project : nil)
                && state.workspace.explorerUnfiledOnly == (choice == "Unfiled"),
                       "Selecting \(choice) changes only the shared Tasks project scope")
            for scope in ["today", "later", "done"] {
                let tab = try await find(screen.hosting, id: "task-view-" + scope)
                try expect(tab.press(), "The native \(scope) task tab activates within \(choice)")
                await settle(screen.hosting)
                let expected = choice == "All projects" ? Set([unfiled[scope]!.id, named[scope]!.id])
                    : Set([(choice == "Unfiled" ? unfiled[scope]! : named[scope]!).id])
                let rendered = Set(nodes(screen.hosting).compactMap { node -> UUID? in
                    guard let identifier = node.identifier, identifier.hasPrefix("today-task-card-") else { return nil }
                    return UUID(uuidString: String(identifier.dropFirst("today-task-card-".count)))
                })
                try expect(rendered == expected,
                           "\(choice)/\(scope) renders exactly its fictional task identities; actual=\(rendered), expected=\(expected)")
                try expect(!nodes(screen.hosting).contains { $0.identifier == "caption-selection-count"
                    || $0.identifier == "caption-select-all" || $0.identifier == "caption-selection-actions" },
                           "\(choice)/\(scope) keeps its idle item-count and Select all section removed")
                try expect(state.newTaskDraft.text == draftText && state.newTaskDraft.destination != nil && state.newTaskProject == nil,
                           "Changing global project and task scope preserves the existing explicit Unfiled draft")
            }
        }
        try await chooseNewTaskFromPlus(screen,
            entryMessage: "The shared plus exposes the original task action from the later named scope")
        try expect(state.route == .newTask && state.libraryProject == project
            && state.newTaskDraft.text == draftText && state.newTaskProject == nil,
                   "Resuming the draft retains its Unfiled destination while the shared header shows the named browsing scope")
    }

    /// Send local pointer events through AppKit's hit-testing path without
    /// moving the physical pointer or posting clicks to other applications.
    private static func click(_ button: TodayCardAX, in fixture: Fixture) throws {
        let center = CGPoint(x: button.interactionFrame.midX, y: button.interactionFrame.midY)
        let location = fixture.window.convertPoint(fromScreen: center)
        let localPoint = fixture.hosting.convert(location, from: nil)
        try expect(fixture.hosting.hitTest(localPoint) != nil, "Native window hit test reaches the Bubble control")
        let clock = ProcessInfo.processInfo.systemUptime
        if let hover = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: clock,
            windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            fixture.window.sendEvent(hover)
        }
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: clock,
            windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: clock + 0.02,
            windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw failure("Cannot create local pointer events for the Bubble control")
        }
        NSApp.postEvent(up, atStart: true); fixture.window.sendEvent(down)
        if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == fixture.window.windowNumber, "Mouse release belongs to the fixture")
            fixture.window.sendEvent(remaining)
        }
    }

    /// The cards below are the same capture views and action-menu host as the
    /// compact board. Only the fixture store, window and clipboard are private.
    private static func checkBubbleWorkspace(_ state: AppState, defaults: UserDefaults, evidence: URL,
                                             original: URL, copiedCount: () -> Int) async throws {
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        let project = "Juniper"
        let short = try state.store.createNote(text: "Use ivory.", projectName: project)
        let long = try state.store.createNote(text: "Check the contrast on uncoated stock before sending the final colour proof to the printer.", projectName: "Studio")
        try state.workspace.setProjectColor(hex: "368865", for: project)
        try state.workspace.setProjectColor(hex: "9068BD", for: "Studio")
        // A populated destination list must remain usable beside a compact card.
        for name in ["Tide Almanac", "Vista Brochure", "Wayfinding", "Web Portfolio",
                     "Wedding Stationery", "West Pier", "Winter Catalogue", "Workshop Notes"] {
            try state.workspace.createProject(name: name, colorHex: "5A8691")
        }

        let file = original.appendingPathComponent("Print proof.pdf")
        let paper = NSImage(size: .init(width: 240, height: 160), flipped: false) { bounds in
            NSColor(red: 0.96, green: 0.91, blue: 0.79, alpha: 1).setFill(); bounds.fill()
            let ink = NSColor(red: 0.14, green: 0.28, blue: 0.23, alpha: 1)
            let title: NSString = "Print proof"
            title.draw(at: NSPoint(x: 17, y: 103), withAttributes: [
                .font: NSFont(name: "TimesNewRomanPSMT", size: 31) ?? .systemFont(ofSize: 31),
                .foregroundColor: ink
            ])
            let swatches = [ink, NSColor(red: 0.56, green: 0.63, blue: 0.49, alpha: 1),
                            NSColor(red: 0.80, green: 0.49, blue: 0.34, alpha: 1)]
            for (index, color) in swatches.enumerated() {
                color.setFill()
                NSRect(x: 18 + CGFloat(index) * 68, y: 24, width: 62, height: 55).fill()
            }
            return true
        }
        let paperView = NSImageView(frame: NSRect(origin: .zero, size: paper.size))
        paperView.image = paper; paperView.imageScaling = .scaleProportionallyUpOrDown
        try paperView.dataWithPDF(inside: paperView.bounds).write(to: file)
        let fileTask = try await state.store.importData(Data(contentsOf: file), filename: file.lastPathComponent)
        try state.store.convertToTask(fileTask)
        try state.store.renameCaption(fileTask, to: "Review the print proof")
        try state.store.setOrganization(fileTask, pinned: false, projectName: project)
        for dark in [false, true] {
            for isTaskPage in [false, true] {
                let work = isTaskPage ? [fileTask] : [short, long]
                let page = isTaskPage ? "file-task" : "captions"
                let mode = dark ? "dark" : "light"
                let content = VStack(alignment: .leading, spacing: 8) {
                    ForEach(work) { item in
                        CaptureRow(state: state, capture: item, featured: false)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.top, 5)
                .frame(width: 400, height: 480, alignment: .topLeading)
                .daBinBubbleMenuHost()
                .environment(\.daBinWorkspaceStyle, .bubble)
                .environment(\.daBinAccent, theme.accent)
                let view = try await fixture(content, size: NSSize(width: 400, height: 480), dark: dark)
                defer { view.close() }
                let hosting = view.hosting
                await settle(hosting)
                let screenBounds = view.window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
                try snapshot(hosting, at: evidence.appendingPathComponent("bubbles-400-\(page)-\(mode)@2x.png"))
                var measured: [CGRect] = []
                for item in work {
                    let suffix = item.id.uuidString
                    let card = try await find(hosting, id: "capture-card-" + suffix)
                    let screenCard = card.frame.insetBy(dx: 0, dy: 2)
                    let local = hosting.convert(view.window.convertFromScreen(screenCard), from: nil)
                    measured.append(local)
                    let film = DaBinBubbleShape(role: item.isTask ? .task : .card).path(in: local)
                    try expect(screenBounds.insetBy(dx: -1, dy: -1).contains(screenCard),
                        "Bubble \(mode) entire card visible in the 400 × 480 window: \(screenCard)")
                    let ids = ["caption-select-", "capture-more-", "capture-project-picker-"]
                        + (item.isTask ? ["capture-task-status-", "task-focus-duration-"] : ["capture-open-"])
                    for id in ids {
                        let action = try await find(hosting, id: id + suffix)
                        try action.assertUsable(in: screenCard)
                        let box = hosting.convert(view.window.convertFromScreen(action.interactionFrame), from: nil)
                        let middle = CGPoint(x: box.midX, y: box.midY)
                        try expect(film.contains(middle), "Bubble \(mode) \(id) visible center is inside the membrane: \(box) in \(local)")
                    }
                    for label in nodes(hosting) where label.role == "AXStaticText" && label.frame.width > 0
                        && screenCard.contains(NSPoint(x: label.frame.midX, y: label.frame.midY)) {
                        let rect = hosting.convert(view.window.convertFromScreen(label.frame), from: nil)
                        // Static text AX covers the font's layout bounds, including
                        // unused line height; use its baseline region and both ends.
                        for x in [rect.minX + min(2, rect.width / 2), rect.maxX - min(2, rect.width / 2)] {
                            try expect(film.contains(CGPoint(x: x, y: rect.midY)),
                                       "Bubble \(mode) text extends beyond its film: \(label.label) \(rect) in \(local)")
                        }
                    }
                }
                if isTaskPage {
                    let preview = try await find(hosting, id: "card-media-open-" + fileTask.id.uuidString)
                    let title = try await find(hosting, id: "capture-open-title-" + fileTask.id.uuidString)
                    try expect(preview.interactionFrame.maxX <= title.interactionFrame.minX + 1
                               && preview.interactionFrame.maxY >= title.interactionFrame.minY,
                               "The compact PDF preview and its title occupy separate adjacent reading areas")
                    let complete = try await find(hosting, id: "capture-task-status-" + fileTask.id.uuidString)
                    try expect(complete.press(), "The file task completion control is operable")
                    await settle(hosting)
                    try expect(fileTask.isCompleted, "Completion reaches the actual file task")
                    let reopen = try await find(hosting, id: "capture-task-status-" + fileTask.id.uuidString)
                    try expect(reopen.press(), "The completed file task has a reopen action")
                    await settle(hosting)
                    try expect(!fileTask.isCompleted && fileTask.attachmentRelativePath != nil,
                               "Reopening the task preserves its original file")
                    continue
                }
                try expect(measured[0].width < measured[1].width || measured[0].height < measured[1].height,
                           "The short caption occupies less space than the long caption")
                let closedCard = try await find(hosting, id: "capture-card-" + short.id.uuidString).frame
                let trigger = try await find(hosting, id: "capture-more-" + short.id.uuidString)
                try click(trigger, in: view)
                let menu = try await find(hosting, id: "bubble-action-menu")
                guard let primaryCopy = nodes(menu.object).first(where: { $0.identifier == "capture-copy-" + short.id.uuidString }) else {
                    throw failure("The menu root needs its own Copy action")
                }
                try snapshot(hosting, at: evidence.appendingPathComponent("bubbles-menu-400-\(mode)@2x.png"))
                // A narrow row attaches the menu below the card when its
                // remaining side lane cannot fit the commands. Capture the
                // closed bounds because the open AX container includes both.
                let beside = menu.frame.minX >= closedCard.maxX - 1
                let below = menu.frame.maxY <= closedCard.minY + 1
                try expect((beside || below) && screenBounds.insetBy(dx: -1, dy: -1).contains(menu.frame),
                           "The caption menu fits beside or below its source without covering it or leaving the viewport")
                try primaryCopy.assertUsable(in: menu.frame.intersection(screenBounds))
                try expect(primaryCopy.enabled && primaryCopy.interactionFrame.height >= 32,
                           "The first caption command remains fully visible and actionable")
                try click(try await find(hosting, id: "capture-menu-edit-" + short.id.uuidString), in: view)
                await settle(hosting)
                let editPanel = try await find(hosting, id: "bubble-action-menu")
                let rename = try await find(hosting, id: "capture-edit-title-" + short.id.uuidString)
                try rename.assertUsable(in: editPanel.frame.intersection(screenBounds))
                try expect(rename.enabled && rename.interactionFrame.height >= 32,
                           "Rename remains fully visible and actionable in Edit & plan")
                guard let editBack = nodes(hosting).first(where: { $0.label == "Back to previous menu" }) else {
                    throw failure("Edit & plan needs a back action")
                }
                try click(editBack, in: view)
                await settle(hosting)
                try click(try await find(hosting, id: "capture-menu-organize-" + short.id.uuidString), in: view)
                await settle(hosting)
                guard let projectChoice = nodes(hosting).first(where: {
                    $0.role == "AXButton" && $0.label == DaBinMenuHeading.projectChoice.rawValue
                }) else { throw failure("The nested project choice needs an accessible button label") }
                try click(projectChoice, in: view)
                await settle(hosting)
                guard let back = nodes(hosting).first(where: { $0.label == "Back to previous menu" }) else {
                    throw failure("The nested project menu needs a back action")
                }
                let nested = try await find(hosting, id: "bubble-action-menu")
                try expect(nested.frame.height <= 180 && screenBounds.insetBy(dx: -1, dy: -1).contains(nested.frame),
                           "The project submenu stays compact with eleven destinations in a 400 pt window")
                try snapshot(hosting, at: evidence.appendingPathComponent("bubbles-nested-menu-400-\(mode)@2x.png"))
                try click(back, in: view)
                await settle(hosting)
                guard let organizeBack = nodes(hosting).first(where: { $0.label == "Back to previous menu" }) else {
                    throw failure("Organize needs a back action")
                }
                try click(organizeBack, in: view)
                await settle(hosting)
                let copyMenu = try await find(hosting, id: "bubble-action-menu")
                guard let copy = nodes(copyMenu.object).first(where: { $0.identifier == "capture-copy-" + short.id.uuidString }) else {
                    throw failure("Returning to the menu root must restore Copy")
                }
                try copy.assertUsable(in: copyMenu.frame.intersection(screenBounds))
                let start = copiedCount()
                if dark {
                    try expect(copy.press(), "VoiceOver can activate Copy in the bubble menu")
                } else {
                    try click(copy, in: view)
                }
                await settle(hosting)
                let menusRemaining = nodes(hosting).filter { $0.identifier == "bubble-action-menu" }.count
                try expect(copiedCount() == start + 1 && menusRemaining == 0,
                           "Bubble menu Copy wrote \(copiedCount() - start) payload(s) and left \(menusRemaining) menu(s) open")
                if dark {
                    let receipt = (short.originalText, short.capturedAt, short.captureDay)
                    try click(try await find(hosting, id: "capture-more-" + short.id.uuidString), in: view)
                    await settle(hosting)
                    try click(try await find(hosting, id: "capture-menu-organize-" + short.id.uuidString), in: view)
                    await settle(hosting)
                    guard let file = nodes(hosting).first(where: {
                        $0.role == "AXButton" && $0.label == DaBinMenuHeading.projectChoice.rawValue
                    }) else { throw failure("Reopened Bubble menu is missing its filing action") }
                    try click(file, in: view)
                    await settle(hosting)
                    let branch = try await find(hosting, id: "bubble-action-menu")
                    guard let destination = nodes(hosting).first(where: {
                        $0.role == "AXButton" && $0.label == "Studio" && branch.frame.contains($0.interactionFrame)
                    }) else { throw failure("The filing submenu is missing the Studio project") }
                    try click(destination, in: view)
                    await settle(hosting)
                    try expect(short.projectName == "Studio" && receipt == (short.originalText, short.capturedAt, short.captureDay)
                               && !nodes(hosting).contains { $0.identifier == "bubble-action-menu" },
                               "Filing from the nested Bubble menu moves the original caption and closes the menu")
                }
                let open = try await find(hosting, id: "capture-open-" + long.id.uuidString)
                try click(open, in: view)
                await settle(hosting)
                try expect(state.route == .detail && state.selectedCapture?.id == long.id,
                           "Clicking the caption opens its native detail page")
            }
        }
    }

    /// One native board, sampled against the monotonic clock. cacheDisplay
    /// includes SwiftUI/AppKit's intermediate presentation, not just endpoints.
    private static func checkBubbleMotion(_ state: AppState, defaults: UserDefaults, evidence: URL) async throws {
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        theme.setShowTooltips(false)
        let task = try state.store.createTask(text: "Review the print proof", projectName: "Juniper")
        let note = try state.store.createNote(text: "Use ivory paper.", projectName: "Studio")
        try state.workspace.setProjectColor(hex: "368865", for: "Juniper")
        try state.workspace.setProjectColor(hex: "9068BD", for: "Studio")
        state.openInbox()
        let view = try await fixture(BoardView(state: state, theme: theme),
                                     size: NSSize(width: 400, height: 520), liveMotion: true)
        defer { view.close() }
        let h = view.hosting
        var captureHost: NSView = h
        let clock = ContinuousClock()
        var frames: [(at: ContinuousClock.Instant, image: CGImage, signature: [UInt8])] = []
        func sample() throws {
            let time = clock.now
            captureHost.layoutSubtreeIfNeeded()
            captureHost.displayIfNeeded()
            CATransaction.flush()
            guard let bitmap = captureHost.bitmapImageRepForCachingDisplay(in: captureHost.bounds) else {
                throw failure("Cannot allocate native animation frame")
            }
            captureHost.cacheDisplay(in: captureHost.bounds, to: bitmap)
            guard let image = bitmap.cgImage else { throw failure("Cannot read the rendered board") }
            let width = 96, height = 124
            var values = [UInt8](repeating: 0, count: width * height)
            let drew = values.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            try expect(drew, "The native animation sample has readable pixels")
            frames.append((time, image, values))
        }
        func distance(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
            zip(lhs, rhs).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) >= 5 ? 1 : 0) }
        }
        @discardableResult
        func action(_ name: String, requiresIntermediate: Bool = true, _ perform: () throws -> Void) async throws -> Int {
            try sample()
            let start = frames.count - 1
            try perform()
            let began = clock.now
            for index in 0...13 {
                try await clock.sleep(until: began.advanced(by: .milliseconds(30 * index)))
                try sample()
            }
            try await clock.sleep(until: began.advanced(by: .milliseconds(610)))
            try sample()
            let last = frames.count - 1
            let movement = (start + 1..<last).map { index in
                min(distance(frames[start].signature, frames[index].signature),
                    distance(frames[index].signature, frames[last].signature))
            }.max() ?? 0
            print("Bubble motion \(name): \(movement) intermediate pixels, \(distance(frames[start].signature, frames[last].signature)) endpoint pixels")
            if requiresIntermediate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try expect(movement >= 16, "\(name) must visibly cross an intermediate frame independent of both endpoints (\(movement))")
            }
            return movement
        }
        let prefix = "capture-more-" + note.id.uuidString
        let more = try await find(h, id: prefix)
        try snapshot(h, at: evidence.appendingPathComponent("bubble-motion-board.png"))
        try await action("Open capture menu") { try click(more, in: view) }
        let organize = try await find(h, id: "capture-menu-organize-" + note.id.uuidString)
        try await action("Open organization actions") { try click(organize, in: view) }
        let choose = try nodes(h).first { $0.label == DaBinMenuHeading.projectChoice.rawValue }
            ?? { throw failure("The capture menu needs its native Choose a project action") }()
        try await action("Open project choices") { try click(choose, in: view) }
        let back = try nodes(h).first { $0.label == "Back to previous menu" }
            ?? { throw failure("The project menu needs its Back action") }()
        try await action("Return to organization actions") { try click(back, in: view) }
        let organizeBack = try nodes(h).first { $0.label == "Back to previous menu" }
            ?? { throw failure("The Organize menu needs its Back action") }()
        try await action("Return to actions") { try click(organizeBack, in: view) }
        let copyMenu = try await find(h, id: "bubble-action-menu")
        guard let copy = nodes(copyMenu.object).first(where: { $0.identifier == "capture-copy-" + note.id.uuidString }) else {
            throw failure("The capture menu root needs its own Copy action")
        }
        try await action("Dismiss capture menu") { try click(copy, in: view) }
        try expect(!nodes(h).contains { $0.identifier == "bubble-action-menu" }, "Menu dismissal restores the board")
        let open = try await find(h, id: "capture-open-" + note.id.uuidString)
        try await action("Open caption") { try click(open, in: view) }
        try expect(state.route == .detail && state.selectedCapture?.id == note.id, "Settled caption detail remains usable")
        let backToBoard = try await find(h, id: "board-back")
        try await action("Return to captions", requiresIntermediate: false) { try click(backToBoard, in: view) }
        let taskStatusID = "capture-task-status-" + task.id.uuidString
        try expect(!nodes(h).contains { $0.identifier == taskStatusID }, "The Captions board excludes task controls")
        let tasksTab = try await find(h, id: "primary-today")
        try await action("Open Tasks", requiresIntermediate: false) { try click(tasksTab, in: view) }
        let complete = try await find(h, id: "capture-task-status-" + task.id.uuidString)
        try await action("Complete the task", requiresIntermediate: false) { try click(complete, in: view) }
        try expect(task.isCompleted && state.route == .reminders, "Completing the visible task updates the real archive in Tasks")

        let recording = frames
        // Compare the same persistent card in a stable feed. Completing a task
        // removes it from the Today list immediately.
        func compareCard(_ style: WorkspaceStyle, dark: Bool = false, reduced: Bool = false,
                         today: Bool = false, runningFocus: Bool = false) async throws -> Int {
            if task.isCompleted { state.toggleTaskCompletion(task) }
            if runningFocus {
                try expect(state.configureTaskFocus(task, hours: 0, minutes: 25, start: true),
                           "The timing fixture starts the real task focus session")
            }
            let width: CGFloat = runningFocus ? 470 : 350
            let row = Group {
                if today { TodayTaskCard(state: state, capture: task) }
                else { CaptureRow(state: state, capture: task, featured: false) }
            }.padding(12)
                .frame(width: width, height: 220, alignment: .topLeading)
                .environment(\.daBinWorkspaceStyle, style)
            let window = try await fixture(row, size: NSSize(width: width, height: 220), dark: dark, liveMotion: true)
            defer { window.close() }
            captureHost = window.hosting
            frames.removeAll()
            try await Task.sleep(for: .milliseconds(450))
            let id = "capture-task-status-" + task.id.uuidString
            let control = try await find(captureHost, id: id)
            let before = control.interactionFrame
            let movement = try await action(style.rawValue + (reduced ? " reduced" : "") + " stable task",
                                            requiresIntermediate: style == .bubble && !reduced) {
                try click(control, in: window)
            }
            let after = try await find(captureHost, id: id)
            try expect(task.isCompleted && before.equalTo(after.interactionFrame),
                       "The completion target stays fixed: \(before) → \(after.interactionFrame)")
            try click(after, in: window)
            await settle(captureHost)
            let reopened = try await find(captureHost, id: id)
            try expect(!task.isCompleted && reopened.interactionFrame == before,
                       "A second click at the same location reopens the saved task")
            return movement
        }
        let classic = try await compareCard(.classic)
        let bubble = try await compareCard(.bubble)
        _ = try await compareCard(.bubble, dark: true)
        for dark in [false, true] { _ = try await compareCard(.bubble, dark: dark, today: true) }
        let systemReduces = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !systemReduces {
            // SwiftUI exposes Reduce Motion as a read-only environment. Limit
            // the simulated AppKit preference to this disposable test process.
            let selector = #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion)
            guard let method = class_getInstanceMethod(NSWorkspace.self, selector) else { throw failure("Missing AppKit Reduce Motion preference") }
            let enabled: @convention(block) (AnyObject) -> Bool = { _ in true }
            let implementation = imp_implementationWithBlock(enabled)
            let previous = method_setImplementation(method, implementation)
            let center = NSWorkspace.shared.notificationCenter
            let changed = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
            defer {
                method_setImplementation(method, previous)
                imp_removeBlock(implementation)
                // SwiftUI refreshes its cached preference on the AppKit notification.
                center.post(name: changed, object: nil)
            }
            center.post(name: changed, object: nil)
            let reduced = try await compareCard(.bubble, reduced: true)
            _ = try await compareCard(.bubble, dark: true, reduced: true)
            for dark in [false, true] { _ = try await compareCard(.bubble, dark: dark, reduced: true, today: true) }
            try expect(bubble > max(classic, reduced) + 10, "The project colour wave is visible in Bubble and settles under Reduce Motion")
        }

        // Completing a running timer changes its neighbour from Pause to Resume.
        _ = try await compareCard(.bubble, runningFocus: true)

        let url = evidence.appendingPathComponent("dabin-bubble-motion.gif")
        guard let gif = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, recording.count, nil)
        else { throw failure("Cannot create the Bubble recording") }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (index, frame) in recording.enumerated() {
            let elapsed = index + 1 == recording.count ? Duration.milliseconds(700) : frame.at.duration(to: recording[index + 1].at)
            let c = elapsed.components
            let delay = Double(c.seconds) + Double(c.attoseconds) / 1e18
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: max(0.02, delay)]]
            CGImageDestinationAddImage(gif, frame.image, properties as CFDictionary)
        }
        try expect(CGImageDestinationFinalize(gif), "The native Bubble motion recording was finalized")
    }

    private static func checkResizingOrbitTaskFooter(state: AppState) async throws {
        let subject = "Inspect the colour separations and compare both paper stocks before approving the final proof"
        let task = try state.store.createTask(text: subject, projectName: "Print")
        try expect(state.configureTaskFocus(task, hours: 0, minutes: 25, start: false),
                   "The task footer fixture has a configured focus timer")
        let height: CGFloat = 670
        func render(_ item: Capture) async throws -> Fixture {
            let card = TodayTaskCard(state: state, capture: item, showsInlineOrbitDetail: true)
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .daBinBubbleMenuHost().environment(\.daBinWorkspaceStyle, .orbit)
            return try await fixture(card, size: NSSize(width: 320, height: height), resizesWidth: true)
        }
        let compact = try await render(task)
        defer { compact.close() }
        func resize(_ fixture: Fixture, to width: CGFloat) async {
            let size = NSSize(width: width, height: height)
            fixture.window.setContentSize(size)
            fixture.hosting.setFrameSize(size)
            await settle(fixture.hosting)
        }
        func targets(_ prefixes: [String], for item: Capture, in fixture: Fixture) async throws -> [CGRect] {
            var frames: [CGRect] = []
            for prefix in prefixes {
                let id = prefix + item.id.uuidString
                let control = try await find(fixture.hosting, id: id)
                try control.assertUsable(in: fixture.window.frame)
                let bounds = control.interactionFrame
                try expect(bounds.height >= 37 && bounds.width >= 32 && control.enabled,
                           "Footer target \(id) is usable at \(fixture.window.frame.width) points: \(bounds)")
                try expect(frames.allSatisfy { !$0.intersects(bounds) },
                           "Distinct footer actions keep separate hit regions")
                frames.append(bounds)
            }
            return frames
        }
        let nav = ["orbit-task-action-open-", "orbit-task-action-plan-", "orbit-task-action-reminder-"]
        let duration = "task-focus-duration-", play = "task-focus-play-"
        for width: CGFloat in [320, 400, 600] {
            await resize(compact, to: width)
            let f = try await targets(nav + [duration, play], for: task, in: compact)
            try expect(abs(f[3].midY - f[4].midY) <= 1 && f[4].minX >= f[3].maxX,
                       "Timer duration and Start remain neighbours")
            if width == 320 {
                try expect(f[0].midY > f[1].midY && f[1].midY > f[2].midY && f[2].midY > f[3].midY
                           && f[1...2].allSatisfy { abs($0.minX - f[0].minX) <= 1 && abs($0.maxX - f[0].maxX) <= 1 }
                           && abs(f[3].minX - f[0].minX) <= 1,
                           "At minimum width the three navigation actions align above the timer pair: \(f)")
            } else if width == 400 {
                try expect(abs(f[0].midY - f[1].midY) <= 1 && abs(f[2].midY - f[3].midY) <= 1
                           && f[2].midY < f[0].midY && abs(f[0].minX - f[2].minX) <= 1
                           && abs(f[1].minX - f[3].minX) <= 1,
                           "The configured timer shares the second row of an aligned compact grid: \(f)")
            } else {
                try expect(f.allSatisfy { abs($0.midY - f[0].midY) <= 1 },
                           "Task commands fit in one row at an intermediate width")
            }
            let title = try await find(compact.hosting, id: "today-plan-task-" + task.id.uuidString)
            try expect(title.readableText.contains(subject), "The compact task retains its full accessible title")
            let more = try await find(compact.hosting, id: "capture-more-" + task.id.uuidString)
            let select = try await find(compact.hosting, id: "caption-select-" + task.id.uuidString)
            let complete = try await find(compact.hosting, id: "capture-task-status-" + task.id.uuidString)
            try expect(select.interactionFrame.maxX <= title.interactionFrame.minX + 1
                       && title.interactionFrame.maxX <= complete.interactionFrame.minX + 1
                       && complete.interactionFrame.maxX <= more.interactionFrame.minX + 1,
                       "A long task heading stays clear of selection, completion and More")
        }
        let durationButton = try await find(compact.hosting, id: duration + task.id.uuidString)
        try expect(durationButton.press(), "The configured timer opens its duration editor")
        let form = try await find(compact.hosting, id: "bubble-focus-form")
        guard let preset = nodes(form.object).first(where: { $0.label == "45m" && $0.role == "AXButton" }),
              preset.press() else { throw failure("The live duration editor needs its 45-minute preset") }
        await resize(compact, to: 320)
        let resized = try await find(compact.hosting, id: "bubble-focus-form")
        try resized.assertUsable(in: compact.window.frame)
        guard let save = nodes(resized.object).first(where: { $0.label == "Save" && $0.role == "AXButton" }),
              save.press() else { throw failure("The resized duration editor needs its Save action") }
        await settle(compact.hosting)
        try expect(task.taskPlanning?.effortMinutes == 45, "An unsaved focus duration survives a footer reflow")

        let followUp = try state.store.createNote(text: "Check whether the signed print proof has arrived", projectName: "Print")
        try state.store.update(followUp, comment: "", reminderAt: Date().addingTimeInterval(3600),
                               reminderTimeZoneID: TimeZone.current.identifier)
        let reminder = try await render(followUp)
        defer { reminder.close() }
        for width: CGFloat in [320, 600] {
            await resize(reminder, to: width)
            let frames = try await targets(["orbit-task-action-open-", "orbit-task-action-reminder-"],
                                           for: followUp, in: reminder)
            try expect(abs(frames[0].midY - frames[1].midY) <= 1 && frames[1].minX >= frames[0].maxX,
                       "Follow-up cards put Open and Reminder together")
            let ids = Set(nodes(reminder.hosting).compactMap(\.identifier))
            try expect(!ids.contains(duration + followUp.id.uuidString)
                       && !ids.contains("orbit-task-action-plan-" + followUp.id.uuidString),
                       "Reminder-only cards expose their own commands")
        }
        let edit = try await find(reminder.hosting, id: "orbit-task-action-reminder-" + followUp.id.uuidString)
        try expect(edit.press() && state.selectedCapture?.id == followUp.id && state.detailFocus == "reminder",
                   "The resized follow-up opens its own reminder")
        state.back()
    }

    private static func checkOrbitProjectTasks(state: AppState, evidence: URL) async throws {
        let cover = try state.store.createTask(text: "Send the cover proof", projectName: "Print")
        let site = try state.store.createTask(text: "Review the home page", projectName: "Web")
        let tomorrow = CaptureCalendar.dayString(Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        let launch = try state.store.createTask(text: "Publish the home page", planning: TaskPlanning(plannedDay: tomorrow), projectName: "Web")
        state.navigate(to: .reminders)
        func render(width: CGFloat) async throws -> Fixture {
            try await fixture(TodayPlanningScreen(state: state).environment(\.daBinWorkspaceStyle, .orbit),
                              size: NSSize(width: width, height: 760))
        }
        func press(_ view: NSView, _ id: String) async throws {
            let button = try await find(view, id: id)
            try expect(button.press(), "\(id) activates through its native accessibility action")
            await settle(view)
        }
        func present(_ view: NSView, _ id: String) -> Bool { nodes(view).contains { $0.identifier == id } }
        let group = "orbit-task-group-" + WorkspaceSnapshot.projectKey("Print")
        let card = "today-task-card-" + cover.id.uuidString
        let compact = try await render(width: 400)
        defer { compact.close() }
        let content = compact.hosting
        _ = try await find(content, id: card)
        _ = try await find(content, id: "today-task-card-" + site.id.uuidString)
        try expect(!present(content, "today-toolbar"), "The shared header owns the Orbit task scope")
        try await press(content, "caption-select-" + cover.id.uuidString)
        _ = try await find(content, id: "caption-delete-selected")
        try await press(content, group)
        try expect(!present(content, card) && !present(content, "caption-delete-selected"),
                   "Folding removes a project's task from layout and the destructive selection")
        _ = try await find(content, id: "today-task-card-" + site.id.uuidString)
        try await press(content, group)
        try await press(content, "today-plan-task-" + cover.id.uuidString)
        _ = try await find(content, id: "orbit-task-detail-" + cover.id.uuidString)
        try expect(state.route == .reminders && state.taskPaneSelectionID == cover.id,
                   "Compact task activation reveals that exact task inline")
        try snapshot(content, at: evidence.appendingPathComponent("orbit-tasks-compact@2x.png"))
        try await press(content, "capture-task-status-" + cover.id.uuidString)
        try expect(cover.isCompleted && !present(content, card), "Completing the task removes only that row from Today")
        state.todayPlanningScope = "done"; await settle(content)
        _ = try await find(content, id: card)
        try expect(!present(content, "today-task-card-" + site.id.uuidString), "Completed excludes open tasks")
        state.todayPlanningScope = "later"; await settle(content)
        _ = try await find(content, id: "today-task-card-" + launch.id.uuidString)
        try expect(!present(content, card), "Upcoming shows the project containing the future work")
        state.todayPlanningScope = "today"
        let wide = try await render(width: 1000)
        defer { wide.close() }
        try await press(wide.hosting, "today-plan-task-" + site.id.uuidString)
        _ = try await find(wide.hosting, id: "tasks-detail-pane")
        try expect(state.taskPaneSelectionID == site.id && !present(wide.hosting, "orbit-task-detail-" + site.id.uuidString),
                   "Expanded Tasks shows the same selected record in one native detail pane")
        try snapshot(wide.hosting, at: evidence.appendingPathComponent("orbit-tasks-expanded@2x.png"))
        try await checkResizingOrbitTaskFooter(state: state)
        print("PASS: \(checks) Orbit project task membership, disclosure, selection, inline reading and inspector checks.")
    }

    private static func run() async throws {
        let fullAXTitle = "Fictional project — שלום / 日本語"
        try expect(TodayCardAX.plainText(fullAXTitle) == fullAXTitle
            && TodayCardAX.plainText(NSAttributedString(string: fullAXTitle)) == fullAXTitle
            && TodayCardAX.plainText(NSNull()) == nil,
            "AX label extraction preserves complete plain and attributed titles without inventing non-text labels")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinTodayCards-\(UUID())", isDirectory: true)
        let suite = "DaBinTodayCards.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Today QA must not access the clipboard") }, sourceApplicationProvider: { nil })
        var copied: [CaptureClipboardPayload] = []
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: TodayCardReminderClient()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { copied.append($0); return true }))
        defer {
            auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            store.cancelArchiveRepair(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root)
        }
        let evidence = ProcessInfo.processInfo.environment["DABIN_TODAY_CARD_QA_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["DABIN_ORBIT_TASKS_ONLY"] == "1" {
            try await checkOrbitProjectTasks(state: state, evidence: evidence)
            return
        }
        if ProcessInfo.processInfo.environment["DABIN_BUBBLE_MOTION_ONLY"] == "1" {
            try await checkBubbleMotion(state, defaults: defaults, evidence: evidence)
            return
        }
        // The Bubble scene owns three records and a separate clipboard run. Keep
        // the classic suite's existing task ordering and payload counts intact.
        if ProcessInfo.processInfo.environment["DABIN_BUBBLE_FIXTURES_ONLY"] == "1" {
            try await checkBubbleWorkspace(state, defaults: defaults, evidence: evidence, original: root) { copied.count }
            return
        }
        let today = CaptureCalendar.dayString(Date())
        let tomorrow = CaptureCalendar.dayString(Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        let deadline = Date().addingTimeInterval(7 * 24 * 60 * 60)
        let captured = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let task = try store.createTask(text: "Review the client’s final presentation and send the approved artwork", at: captured, planning: TaskPlanning(
            plannedDay: today, plannedTime: "09:30", deadline: deadline, priority: .high, effortMinutes: 25,
            checklist: [TaskChecklistItem(text: "Check the final captions"), TaskChecklistItem(text: "Approve the export")]))
        try store.setOrganization(task, pinned: false,
            projectName: "Fictional North Studio — International client launch, approvals, campaign deliverables and follow-up with the creative team")
        let receipt = (task.capturedAt, task.captureDay, task.originalText)
        let second = try store.createTask(text: "Prepare the project handover", at: captured, planning: TaskPlanning(plannedDay: today))
        try store.reorderTasks([task, second], on: today)

        for width in [CGFloat(320), 380, 760] { for factor in [CGFloat(0.75), 1, 2] { for dark in [false, true] {
            let card = TodayTaskCard(state: state, capture: task, reorderIndex: 0, reorderCount: 2)
                .padding(.horizontal, 14).environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
            let rendered = try await fixture(card, size: NSSize(width: width, height: 620), dark: dark)
            do {
                try snapshot(rendered.hosting, at: evidence.appendingPathComponent("today-card-\(Int(width))-zoom\(Int(factor * 100))-\(dark ? "dark" : "light")@2x.png"))
                try await assertGeometry(task, fixture: rendered, width: width, factor: factor)
                if width == 380 && factor == 1 {
                    let container = try await find(rendered.hosting, id: "today-task-card-\(task.id.uuidString)")
                    let nativeRect = rendered.hosting.convert(rendered.window.convertFromScreen(container.frame), from: nil)
                    guard let png = try bitmap(rendered.hosting, rect: nativeRect).representation(using: .png, properties: [:]) else {
                        throw failure("Cannot capture the actual native card bounds")
                    }
                    try png.write(to: evidence.appendingPathComponent("task-card-preview-380-\(dark ? "dark" : "light").png"), options: .atomic)
                }
                rendered.close()
            } catch { rendered.close(); throw error }
        } } }

        for width: CGFloat in [400, 760] { for dark in [false, true] {
            let card = TodayTaskCard(state: state, capture: task)
                .padding(.horizontal, 14)
                .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 2, textSize: .extraLarge))
            let rendered = try await fixture(card, size: NSSize(width: width, height: 900), dark: dark)
            do {
                let container = try await find(rendered.hosting, id: "today-task-card-" + task.id.uuidString)
                let planning = try await find(rendered.hosting, id: "today-planning-metadata-" + task.id.uuidString)
                let deadline = try await find(rendered.hosting, id: "today-task-deadline-" + task.id.uuidString)
                let time = try await find(rendered.hosting, id: "today-task-planned-time-" + task.id.uuidString)
                let title = try await find(rendered.hosting, id: "today-plan-task-" + task.id.uuidString)
                try expect(container.frame.insetBy(dx: -1, dy: -1).contains(planning.frame)
                    && planning.frame.insetBy(dx: -1, dy: -1).contains(deadline.frame)
                    && planning.frame.insetBy(dx: -1, dy: -1).contains(time.frame)
                    && !deadline.frame.intersects(time.frame) && planning.frame.maxY <= title.frame.minY + 1,
                    "Planning metadata wraps below the reading area without clipping or overlap at 140% text and 200% zoom")
                for prefix in ["caption-select-", "capture-more-", "capture-task-status-"] {
                    let control = try await find(rendered.hosting, id: prefix + task.id.uuidString)
                    try control.assertUsable(in: container.frame.insetBy(dx: -1, dy: -1))
                    try expect(!control.interactionFrame.intersects(title.interactionFrame),
                        "Larger task text stays clear of selection, completion and More")
                }
                try snapshot(rendered.hosting, at: evidence.appendingPathComponent(
                    "today-card-\(Int(width))-text140-zoom200-\(dark ? "dark" : "light")@2x.png"))
                rendered.close()
            } catch { rendered.close(); throw error }
        } }

        let unknown = try await menuFixture(TodayTaskCard(state: state, capture: second).padding(14)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 2)), size: NSSize(width: 320, height: 380), dark: true)
        do {
            let menu = try await openMenu(unknown, id: "capture-more-\(second.id.uuidString)", containing: "Set focus time")
            try expect(menu.contains { $0.title == "Set focus time" && $0.enabled },
                       "Unconfigured focus remains explicitly accessible through overflow")
            try expect(!nodes(unknown.hosting).contains { $0.identifier == "today-task-checklist-summary-" + second.id.uuidString },
                       "An empty checklist adds no disclosure to the task")
            try expect(!nodes(unknown.hosting).contains { $0.identifier == "task-focus-play-\(second.id.uuidString)" },
                       "A task with no duration does not add a redundant play control above its content")
            try expect(second.taskPlanning?.effortMinutes == nil && second.taskPlanning?.focusSession == nil,
                       "Rendering and opening overflow never configure or start a focus session")
            try await select("Set focus time", from: menu, in: unknown)
            try expect(state.selectedCapture?.id == second.id && state.detailFocus == "task",
                       "Set focus time opens planning for the selected unconfigured task")
            state.back()
            await settle(unknown.hosting)
            try snapshot(unknown.hosting, at: evidence.appendingPathComponent("task-card-unconfigured-320-zoom200-dark@2x.png"))
            unknown.close()
        } catch { unknown.close(); throw error }

        let actions = try await menuFixture(TodayTaskCard(state: state, capture: task).padding(14), size: NSSize(width: 380, height: 640))
        defer { actions.close() }
        let moreID = "capture-more-\(task.id.uuidString)"
        try await selectMenu(actions, id: moreID, title: "Move to tomorrow")
        try expect(task.taskPlanning?.plannedDay == tomorrow && task.taskPlanning?.plannedTime == "09:30", "Overflow rescheduling preserves local work time")
        try expect(task.taskPlanning?.deadline == deadline && task.taskPlanning?.priority == .high, "Workday change preserves deadline and priority")
        let planned = try await find(actions.hosting, id: "today-task-planned-day-\(task.id.uuidString)")
        try expect(planned.readableText.contains("Planned") && !planned.readableText.contains("Due"), "Future workday stays distinct from a deadline")
        try await selectMenu(actions, id: moreID, title: "Plan for today")
        try expect(task.taskPlanning?.plannedDay == today, "The Today menu action persists its workday")
        let title = try await find(actions.hosting, id: "today-plan-task-\(task.id.uuidString)")
        try expect(title.press(), "The actual task content opens in DaBin")
        await settle(actions.hosting)
        try expect(state.route == .detail && state.selectedCapture?.id == task.id && state.detailFocus == nil,
                   "Ordinary task opening starts at content without focusing planning controls")
        try await selectMenu(actions, id: moreID, title: "Focus and schedule task")
        try expect(state.selectedCapture?.id == task.id && state.detailFocus == "task",
                   "The explicit planning action still focuses this same task's inspector")
        let receiptText = "Captured \(captureReceiptText(task)) · Task"
        var archiveMenu = try await openMenu(actions, id: moreID, containing: receiptText)
        try expect(archiveMenu.contains { $0.title == receiptText }, "File & details preserves the immutable capture receipt and Task category")
        if fixtureStyle != .classic {
            try await select("Back to previous menu", from: archiveMenu, in: actions)
            archiveMenu = try await bubbleMenuEntries(actions)
        }
        try await select("Copy task", from: archiveMenu, in: actions)
        try expect(copied.count == 1 && copied[0].items == [.text(task.originalText!)], "More copies the saved task through the private writer exactly once")
        try await selectMenu(actions, id: moreID, title: "Start focus")
        try expect(task.taskPlanning?.focusSession?.isRunning == true && !task.isCompleted, "Starting focus through overflow keeps the task open")
        try await selectMenu(actions, id: moreID, title: "Minimize capture")
        try expect(task.isMinimized && !nodes(actions.hosting).contains {
            $0.identifier?.hasPrefix("today-task-step-" + task.id.uuidString + "-") == true
        }, "Minimizing the card hides its subtask rows and preserves the saved minimized state")
        for prefix in ["today-plan-task", "capture-more", "capture-project-picker"] {
            let node = try await find(actions.hosting, id: prefix + "-" + task.id.uuidString)
            try expect(node.interactionFrame.width > 0 && node.interactionFrame.height > 0, "Minimized running task retains \(prefix)")
        }
        try await selectMenu(actions, id: moreID, title: "Pause focus")
        let paused = task.taskPlanning?.focusSession?.remainingSeconds ?? 0
        try expect(task.taskPlanning?.focusSession?.isRunning == false && paused > 0 && paused < 1500,
                   "Pausing the minimized task retains remaining time without completing it")
        try await selectMenu(actions, id: moreID, title: "Expand capture")
        try expect(!task.isMinimized, "More expands this same saved task")
        try await selectMenu(actions, id: moreID, title: "Resume focus")
        try expect(task.taskPlanning?.focusSession?.isRunning == true && !task.isCompleted,
                   "Resuming continues the saved focus without completing the task")
        try await selectMenu(actions, id: moreID, title: "Reset focus")
        try expect(task.taskPlanning?.focusSession?.remainingSeconds == 1500 && task.taskPlanning?.focusSession?.isRunning == false,
                   "Reset focus returns to the configured duration without completing the task")
        let complete = try await find(actions.hosting, id: "capture-task-status-\(task.id.uuidString)")
        try snapshot(actions.hosting, at: evidence.appendingPathComponent("task-switch-open@2x.png"))
        try expect(complete.press(), "Native completion remains on the task header")
        await settle(actions.hosting)
        try expect(task.isCompleted && !nodes(actions.hosting).contains { $0.identifier == "today-plan-day-\(task.id.uuidString)" },
                   "Completed task removes its inapplicable rescheduling control")
        _ = try await find(actions.hosting, id: "today-plan-task-\(task.id.uuidString)")
        let reopen = try await find(actions.hosting, id: "capture-task-status-\(task.id.uuidString)")
        try snapshot(actions.hosting, at: evidence.appendingPathComponent("task-switch-completed@2x.png"))
        try expect(reopen.press(), "Completed task can be reopened through its original control")
        await settle(actions.hosting)
        try expect(!task.isCompleted, "Reopening restores its active task state")

        let screenshot = NSImage(size: NSSize(width: 640, height: 400), flipped: false) { rect in
            NSColor.systemIndigo.setFill(); rect.fill()
            NSColor.white.setFill(); rect.insetBy(dx: 50, dy: 70).fill()
            return true
        }
        guard let tiff = screenshot.tiffRepresentation,
              let bytes = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw failure("Cannot encode fictional screenshot task")
        }
        let imageTask = try await store.importData(bytes, filename: "Pasted image.png", at: captured)
        try store.convertToTask(imageTask)
        imageTask.setTaskPlanning(TaskPlanning(checklist: [TaskChecklistItem(text: "Review the layout")]))
        let originalName = imageTask.originalFilename, originalTitle = imageTask.title
        for width in [CGFloat(400), 760] {
            let imageFixture = try await fixture(TodayTaskCard(state: state, capture: imageTask).padding(14),
                                                 size: NSSize(width: width, height: 640))
            do {
                _ = try await find(imageFixture.hosting, id: "card-media-ready-\(imageTask.id.uuidString)")
                let open = try await find(imageFixture.hosting, id: "today-plan-task-\(imageTask.id.uuidString)")
                let complete = try await find(imageFixture.hosting, id: "capture-task-status-\(imageTask.id.uuidString)")
                let progress = try await find(imageFixture.hosting, id: "today-task-checklist-summary-\(imageTask.id.uuidString)")
                try expect(open.label == "Open Image task" && !open.readableText.contains("Pasted image"),
                           "A real pasted screenshot renders as a preview-first task without repeating its generated filename")
                try expect(!nodes(imageFixture.hosting).contains { $0.identifier == "card-filename-\(imageTask.id.uuidString)" },
                           "The ready image contains no unavailable-file fallback")
                if fixtureStyle == .bubble {
                    try expect(complete.interactionFrame.maxY <= open.interactionFrame.minY,
                               "Bubble screenshot completion stays in the action row below the task content")
                } else {
                    try expect(complete.interactionFrame.maxX <= open.interactionFrame.minX
                        && abs(complete.interactionFrame.maxY - open.interactionFrame.maxY) <= 1,
                        "Classic screenshot completion belongs to its title below the image")
                }
                let step = imageTask.taskPlanning!.checklist[0]
                let row = try await find(imageFixture.hosting, id: "today-task-step-" + imageTask.id.uuidString + "-" + step.id.uuidString)
                try expect(row.readableText.contains(step.text) && progress.frame.maxY <= open.frame.minY + 1 &&
                           row.frame.maxY <= progress.frame.minY + 1,
                           "A preview-first task shows the saved subtask beneath its description and checklist summary")
                try snapshot(imageFixture.hosting, at: evidence.appendingPathComponent("task-card-pasted-image-\(Int(width))@2x.png"))
                imageFixture.close()
            } catch { imageFixture.close(); throw error }
        }
        try expect(imageTask.originalFilename == originalName && imageTask.title == originalTitle,
                   "Rendering the new task card never rewrites imported file metadata")

        let attachmentParent = try store.createTask(text: "Review both fictional source attachments", at: captured)
        let firstAttachment = try await store.importData(Data("First exact attachment".utf8), filename: "first-source.bin", at: captured, parentTask: attachmentParent)
        let secondAttachment = try await store.importData(Data("Second exact attachment".utf8), filename: "second-source.bin", at: captured, parentTask: attachmentParent)
        let attached = try await menuFixture(TodayTaskCard(state: state, capture: attachmentParent).padding(14),
                                         size: NSSize(width: 380, height: 700))
        do {
            let attachmentID = "card-attachments-\(attachmentParent.id.uuidString)"
            let menu = try await openMenu(attached, id: attachmentID, containing: "second-source.bin")
            try expect(menu.filter { $0.enabled && ["first-source.bin", "second-source.bin"].contains($0.title) }.count == 2,
                       "The real attachment menu retains every child, including the non-primary one")
            try await select("second-source.bin", from: menu, in: attached)
            try expect(state.selectedCapture?.id == secondAttachment.id && state.detailFocus == nil,
                       "An explicit non-primary attachment opens its own in-app content page")
            try await selectMenu(attached, id: attachmentID, title: "first-source.bin")
            try expect(state.selectedCapture?.id == firstAttachment.id,
                       "Each attachment has its own native destination")
            let primary = try await find(attached.hosting, id: "card-media-open-\(attachmentParent.id.uuidString)")
            try expect(primary.press(), "The task's primary attachment preview activates")
            await settle(attached.hosting)
            try expect(state.selectedCapture?.id == attachmentParent.id && state.detailFocus == nil,
                       "Ordinary primary-preview opening retains task context and starts at its content")
            attached.close()
        } catch { attached.close(); throw error }

        // Remove today's receipt duplicates from this fixture by anchoring these
        // synthetic tasks to yesterday; planning remains today's explicit date.
        let screen = try await menuFixture(TodayPlanningScreen(state: state), size: NSSize(width: 380, height: 1400))
        defer { screen.close() }
        state.showReminders(); try store.reorderTasks([task, second], on: today); await settle(screen.hosting)
        let firstMenu = try await openMenu(screen, id: moreID, containing: "Move down")
        try expect(firstMenu.first { $0.title == "Move up" }?.enabled == false
                   && firstMenu.first { $0.title == "Move down" }?.enabled == true,
                   "The actual reorder menu preserves the first-task boundary")
        try await select("Move down", from: firstMenu, in: screen)
        try expect(TaskPlanningPolicy.today(store.captures).map(\.id) == [second.id, task.id], "Actual Today More callback durably reorders tasks")
        try await selectMenu(screen, id: moreID, title: "Move up")
        try expect(TaskPlanningPolicy.today(store.captures).map(\.id) == [task.id, second.id], "Move up restores the actual Today order")
        let restored = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try expect(TaskPlanningPolicy.today(restored.captures).map(\.id) == [task.id, second.id], "Native reorder survives archive reopening")
        restored.cancelArchiveRepair()
        try expect(task.capturedAt == receipt.0 && task.captureDay == receipt.1 && task.originalText == receipt.2,
                   "Every planning/focus/menu action preserves the immutable capture receipt and content")
        let followup = try store.capture(text: "Fictional review follow-up", at: captured)[0]
        try store.update(followup, comment: "Keep the original note", reminderAt: Date().addingTimeInterval(3600),
                         reminderTimeZoneID: TimeZone.current.identifier)
        try store.setMinimized(followup, minimized: true)
        let followupReceipt = (followup.capturedAt, followup.captureDay, followup.originalText)
        let followupFixture = try await menuFixture(TodayTaskCard(state: state, capture: followup).padding(14),
                                               size: NSSize(width: 320, height: 280), dark: true)
        defer { followupFixture.close() }
        let doneID = "today-follow-up-done-\(followup.id.uuidString)"
        let followupMore = "capture-more-\(followup.id.uuidString)"
        for id in [doneID, followupMore, "today-follow-up-open-\(followup.id.uuidString)"] {
            let node = try await find(followupFixture.hosting, id: id)
            try expect(node.interactionFrame.width >= 31.5 && node.interactionFrame.height >= 31.5
                && followupFixture.window.frame.insetBy(dx: -1, dy: -1).contains(node.interactionFrame),
                       "Minimized follow-up keeps its actual title, Done and More targets visible at320: \(id)")
        }
        try await selectMenu(followupFixture, id: followupMore, title: "Snooze until tomorrow")
        let snoozed = followup.reminderAt!
        let clock = Calendar.current.dateComponents([.hour, .minute], from: snoozed)
        try expect(CaptureCalendar.dayString(snoozed) == tomorrow && clock.hour == 9 && clock.minute == 0
            && followup.reminderTimeZoneID == TimeZone.current.identifier,
                   "Minimized follow-up More snoozes to tomorrow at9local without navigation")
        let done = try await find(followupFixture.hosting, id: doneID)
        try expect(done.press(), "Minimized follow-up Done invokes its native header action")
        await settle(followupFixture.hosting)
        try expect(followup.reminderAt == nil && !followup.isTask && !followup.isCompleted,
                   "Follow-up Done clears its reminder without converting or completing a task")
        try expect(followup.capturedAt == followupReceipt.0 && followup.captureDay == followupReceipt.1
            && followup.originalText == followupReceipt.2 && followup.comment == "Keep the original note",
                   "Follow-up snooze/Done preserve the original note, comment and receipt")
        try snapshot(followupFixture.hosting, at: evidence.appendingPathComponent("follow-up-minimized-320-dark@2x.png"))
        try await checkToolbar(state: state, todayTask: task, unfiledTask: second,
                               evidence: evidence, captured: captured, tomorrow: tomorrow)
        try await checkSharedUnfiledTaskScopes()
        try await checkGoogleTaskAttachment(state: state)
        try await checkInlineSteps(state: state, root: root)
        try JSONSerialization.data(withJSONObject: ["checks": checks, "fixtures": geometry,
            "scope": "Fictional own-process native task cards; private copy writer; bounded owned More menu tracking; no general clipboard, global input or notifications"], options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent("today-card-geometry.json"), options: .atomic)
        print("PASS: \(checks) modern task card and toolbar checks; 320/380/760,75/100/200%,light/dark,compact hierarchy,focus/minimization,title/checklist,native More dispatch,receipt and reorder persistence,single-line task toolbar,native task scopes/project menu/plus. Evidence: \(evidence.path)")
    }

    private static func checkGoogleTaskAttachment(state: AppState) async throws {
        let url = URL(string: "https://docs.google.com/spreadsheets/d/fictional_budget/edit?resourcekey=test#gid=29")!
        let task = try state.store.createTask(text: "Check the sample budget")
        let sheet = try state.store.capture(text: url.absoluteString, parentTask: task)[0]
        var opened: [URL] = []
        var openedTask = false
        let opener = OpenURLAction { destination in opened.append(destination); return .handled }
        let route = state.route
        let card = try await fixture(
            TodayTaskCard(state: state, capture: task, onOpen: { openedTask = true })
                .environment(\.daBinWorkspaceStyle, .devin).environment(\.openURL, opener),
            size: NSSize(width: 400, height: 200), dark: true)
        defer { card.close() }
        let icon = try await find(card.hosting, id: "today-task-link-thumbnail-" + task.id.uuidString)
        let taskTitle = try await find(card.hosting, id: "today-plan-task-" + task.id.uuidString)
        try expect(!icon.interactionFrame.intersects(taskTitle.interactionFrame), "Sheet icon and task title have separate targets")
        try click(icon, in: card); await settle(card.hosting)
        try expect(opened == [url] && !openedTask && state.route == route,
                   "Clicking the compact task icon opens exactly its saved sheet tab")
        try click(taskTitle, in: card); await settle(card.hosting)
        try expect(openedTask && opened == [url], "Clicking the adjacent title still opens the task")

        let grid = try await fixture(TaskAttachmentsView(state: state, task: task).environment(\.openURL, opener),
                                     size: NSSize(width: 400, height: 400))
        defer { grid.close() }
        let preview = try await find(grid.hosting, id: "google-workspace-open-" + sheet.id.uuidString)
        let attachmentTitle = try await find(grid.hosting, id: "task-open-attachment-" + sheet.id.uuidString)
        try expect(!preview.interactionFrame.intersects(attachmentTitle.interactionFrame), "Attachment preview and title have separate targets")
        try click(preview, in: grid); await settle(grid.hosting)
        try expect(opened == [url, url] && state.route == route, "Attachment preview opens the same sheet and preserves the DaBin route")
        try click(attachmentTitle, in: grid); await settle(grid.hosting)
        try expect(state.route == .detail && state.selectedCapture?.id == sheet.id && opened == [url, url],
                   "Attachment title opens its DaBin details without reopening the sheet")
    }
}
