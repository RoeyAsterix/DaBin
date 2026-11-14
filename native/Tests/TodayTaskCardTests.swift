import AppKit
import ApplicationServices
import Foundation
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
    private static func nodes(_ view: NSView) -> [TodayCardAX] {
        var seen = Set<ObjectIdentifier>(), result: [TodayCardAX] = []
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = TodayCardAX(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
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
    private static func fixture<V: View>(_ root: V, size: NSSize, dark: Bool = false) async throws -> Fixture {
        let selection = CaptionSelection()
        let content = root.frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Palette.background).environment(\.displayScale, 2)
            .environment(\.captionSelection, selection)
            .environment(\.daBinTooltipsEnabled, false).preferredColorScheme(dark ? .dark : .light)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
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
    private static func selectMenu(_ fixture: Fixture, id: String, title: String) async throws {
        let menu = try await nativeMenu(fixture, id: id, containing: title)
        guard let item = menuItems(menu).first(where: { $0.title == title }), let owner = item.menu else {
            throw failure("Native More menu is missing \(title)")
        }
        try expect(item.isEnabled && !item.isHidden && item.action != nil, "Native \(title) menu item remains actionable")
        owner.performActionForItem(at: owner.index(of: item)); await settle(fixture.hosting)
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
        try expect(controls[0].interactionFrame.maxX <= title.interactionFrame.minX
            && abs(controls[0].interactionFrame.maxY - title.interactionFrame.maxY) <= 1,
            "Completion sits beside the task content's first line with an independent target")
        try expect(title.readableText.contains(task.title), "The clickable title retains its complete accessible text")
        try expect(title.interactionFrame.height <= 220,
                   "Task title and actual checklist share a bounded readable content surface")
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
        let heading = try await find(fixture.hosting, id: "capture-card-title-\(task.id.uuidString)")
        try expect(heading.readableText.contains(task.title)
            && container.frame.insetBy(dx: -1, dy: -1).contains(heading.frame)
            && heading.frame.width > 0 && choose.frame.maxX <= heading.frame.minX + 1
            && heading.frame.minY < choose.frame.maxY && choose.frame.minY < heading.frame.maxY
            && choose.frame.minY >= title.interactionFrame.maxY - 1,
            "Task selection occupies the upper-left corner before the saved title and above the content")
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
        let budget: CGFloat = factor <= 1 ? 310 : 420
        try expect(container.frame.height > 0 && container.frame.height <= budget,
                   "Populated task card stays within its \(Int(budget))-point density budget: \(container.frame)")
        geometry.append(["width": width, "zoom": factor, "card": NSStringFromRect(container.frame),
                         "title": NSStringFromRect(title.interactionFrame), "heightBudget": budget,
                         "controls": Dictionary(uniqueKeysWithValues: zip(ids, controls).map { ($0.0, NSStringFromRect($0.1.interactionFrame)) })])
    }

    private static func assertToolbar(_ fixture: Fixture, project: String) async throws {
        let toolbar = try await find(fixture.hosting, id: "today-toolbar")
        let visible = fixture.window.frame.insetBy(dx: -1, dy: -1)
        var controls: [TodayCardAX] = []
        let tabIDs = ["task-view-today", "task-view-later", "task-view-done"]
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
        try expect((horizontal.map(\.width).max()! - horizontal.map(\.width).min()!) <= 2,
                   "Task views have equal, stable targets rather than shifting with their label lengths")
        try expect(zip(horizontal, horizontal.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
                   "Labeled task tabs remain distinct without overlap")
        try expect(toolbar.frame.height >= 32 && toolbar.frame.height <= 42
            && tabs.allSatisfy { toolbar.frame.insetBy(dx: -1, dy: -1).contains($0.frame) },
                   "Task-specific toolbar keeps the named tabs on one compact row")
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
                         "toolbar": NSStringFromRect(toolbar.frame), "idleSelectionToolbarVisible": false,
                         "controls": Dictionary(uniqueKeysWithValues: controls.map { ($0.identifier!, NSStringFromRect($0.frame)) })])
    }

    private static func checkToolbar(state: AppState, todayTask: Capture, unfiledTask: Capture,
                                     evidence: URL, captured: Date, tomorrow: String) async throws {
        let suite = "DaBinTodaySharedToolbar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        theme.setShowTooltips(false)
        let project = todayTask.projectName!
        let future = try state.store.createTask(text: "Fictional future project review", at: captured,
                                                planning: TaskPlanning(plannedDay: tomorrow))
        try state.store.setOrganization(future, pinned: false, projectName: project)
        let finished = try state.store.createTask(text: "Fictional approved project handover", at: captured)
        try state.store.setOrganization(finished, pinned: false, projectName: project)
        try state.store.setTaskCompleted(finished, completed: true)
        state.showReminders(); state.libraryProject = project; state.todayPlanningScope = "today"
        for width in [CGFloat(380), 400, 760, 1200] { for dark in [false, true] {
            theme.setDarkMode(dark)
            let screen = try await fixture(BoardView(state: state, theme: theme), size: NSSize(width: width, height: 1100), dark: dark)
            do {
                try await assertToolbar(screen, project: project)
                try snapshot(screen.hosting, at: evidence.appendingPathComponent("task-toolbar-\(Int(width))-\(dark ? "dark" : "light")@2x.png"))
                screen.close()
            } catch {
                try? snapshot(screen.hosting, at: evidence.appendingPathComponent("task-toolbar-\(Int(width))-\(dark ? "dark" : "light")-failure@2x.png"))
                screen.close(); throw error
            }
        } }
        theme.setDarkMode(false)
        let screen = try await fixture(BoardView(state: state, theme: theme), size: NSSize(width: 380, height: 1400))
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

        let unknown = try await fixture(TodayTaskCard(state: state, capture: second).padding(14)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 2)), size: NSSize(width: 320, height: 380), dark: true)
        do {
            let menu = try await nativeMenu(unknown, id: "capture-more-\(second.id.uuidString)", containing: "Set focus time")
            try expect(menuItems(menu).contains { $0.title == "Set focus time" && $0.isEnabled },
                       "Unconfigured focus remains explicitly accessible through overflow")
            try expect(!nodes(unknown.hosting).contains { $0.identifier == "task-focus-play-\(second.id.uuidString)" },
                       "A task with no duration does not add a redundant play control above its content")
            try expect(second.taskPlanning?.effortMinutes == nil && second.taskPlanning?.focusSession == nil,
                       "Rendering and opening overflow never configure or start a focus session")
            try snapshot(unknown.hosting, at: evidence.appendingPathComponent("task-card-unconfigured-320-zoom200-dark@2x.png"))
            unknown.close()
        } catch { unknown.close(); throw error }

        let actions = try await fixture(TodayTaskCard(state: state, capture: task).padding(14), size: NSSize(width: 380, height: 640))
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
        let archiveMenu = try await nativeMenu(actions, id: moreID, containing: "Copy task")
        let receiptText = "Captured \(captureReceiptText(task)) · Task"
        try expect(menuItems(archiveMenu).contains { $0.title == receiptText }, "More preserves the immutable capture receipt and Task category")
        guard let copy = menuItems(archiveMenu).first(where: { $0.title == "Copy task" }), let copyOwner = copy.menu else {
            throw failure("Copy task must be present in the actual native menu")
        }
        try expect(copy.isEnabled && !copy.isHidden && copy.action != nil, "Copy task stays actionable in More")
        copyOwner.performActionForItem(at: copyOwner.index(of: copy)); await settle(actions.hosting)
        try expect(copied.count == 1 && copied[0].items == [.text(task.originalText!)], "More copies the saved task through the private writer exactly once")
        try await selectMenu(actions, id: moreID, title: "Start focus")
        try expect(task.taskPlanning?.focusSession?.isRunning == true && !task.isCompleted, "Starting focus through overflow keeps the task open")
        try await selectMenu(actions, id: moreID, title: "Minimize capture")
        try expect(task.isMinimized, "More preserves saved capture minimization")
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
                try expect(complete.interactionFrame.maxX <= open.interactionFrame.minX
                    && abs(complete.interactionFrame.maxY - open.interactionFrame.maxY) <= 1,
                    "Screenshot task completion belongs to its visible task title, below the image")
                try expect(progress.readableText.contains("0 of 1 steps"),
                           "A preview-first task keeps its checklist progress visible")
                try snapshot(imageFixture.hosting, at: evidence.appendingPathComponent("task-card-pasted-image-\(Int(width))@2x.png"))
                imageFixture.close()
            } catch { imageFixture.close(); throw error }
        }
        try expect(imageTask.originalFilename == originalName && imageTask.title == originalTitle,
                   "Rendering the new task card never rewrites imported file metadata")

        let attachmentParent = try store.createTask(text: "Review both fictional source attachments", at: captured)
        let firstAttachment = try await store.importData(Data("First exact attachment".utf8), filename: "first-source.bin", at: captured, parentTask: attachmentParent)
        let secondAttachment = try await store.importData(Data("Second exact attachment".utf8), filename: "second-source.bin", at: captured, parentTask: attachmentParent)
        let attached = try await fixture(TodayTaskCard(state: state, capture: attachmentParent).padding(14),
                                         size: NSSize(width: 380, height: 700))
        do {
            let attachmentID = "card-attachments-\(attachmentParent.id.uuidString)"
            let menu = try await nativeMenu(attached, id: attachmentID, containing: "second-source.bin")
            try expect(menuItems(menu).filter { ["first-source.bin", "second-source.bin"].contains($0.title) }.count == 2,
                       "The real attachment menu retains every child, including the non-primary one")
            try await selectMenu(attached, id: attachmentID, title: "second-source.bin")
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
        let screen = try await fixture(TodayPlanningScreen(state: state), size: NSSize(width: 380, height: 1400))
        defer { screen.close() }
        state.showReminders(); try store.reorderTasks([task, second], on: today); await settle(screen.hosting)
        let firstMenu = try await nativeMenu(screen, id: moreID, containing: "Move down")
        let up = menuItems(firstMenu).first { $0.title == "Move up" }
        let down = menuItems(firstMenu).first { $0.title == "Move down" }
        try expect(up?.isEnabled == false && down?.isEnabled == true, "Native reorder menu preserves the first-task boundary")
        guard let down, let owner = down.menu else { throw failure("Native Move down item is missing") }
        owner.performActionForItem(at: owner.index(of: down)); await settle(screen.hosting)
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
        let followupFixture = try await fixture(TodayTaskCard(state: state, capture: followup).padding(14),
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
        try JSONSerialization.data(withJSONObject: ["checks": checks, "fixtures": geometry,
            "scope": "Fictional own-process native task cards; private copy writer; bounded owned More menu tracking; no general clipboard, global input or notifications"], options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent("today-card-geometry.json"), options: .atomic)
        print("PASS: \(checks) modern task card and toolbar checks; 320/380/760,75/100/200%,light/dark,compact hierarchy,focus/minimization,title/checklist,native More dispatch,receipt and reorder persistence,single-line task toolbar,native task scopes/project menu/plus. Evidence: \(evidence.path)")
    }
}
