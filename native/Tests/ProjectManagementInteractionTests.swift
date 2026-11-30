import AppKit
import ApplicationServices
import Darwin
import SwiftUI

private final class ManagementLatePromise: InputFilePromise {
    private(set) var fileNames = [String]()
    private var destination: URL?
    private var reader: ((URL, Error?) -> Void)?
    func receive(at destination: URL, operationQueue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        self.destination = destination; self.reader = reader; fileNames = ["Owned late original.bin"]
    }
    func deliver() throws {
        guard let destination, let reader else { throw NSError(domain: "ManagementLatePromise", code: 1) }
        let url = destination.appendingPathComponent(fileNames[0])
        try Data("Exact accepted late original".utf8).write(to: url)
        reader(url, nil)
    }
}

@MainActor private final class ProjectManagementReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { fatalError("Project browsing QA never requests permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct ProjectManagementAXNode {
    let object: NSObject
    func value(_ name: String) -> Any? {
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
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var label: String? {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription"),
         value("accessibilityValue"), attribute("AXValue")].compactMap { $0 as? String }.first { !$0.isEmpty }
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var interactionFrame: NSRect {
        if let cell = object as? NSCell, let view = cell.controlView, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return frame
    }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func setText(_ text: String) -> Bool {
        if let field = object as? NSTextField {
            // Editing through AppKit's field editor sends the same change
            // notifications as typing. A bare AX value setter may only change
            // the backing value without notifying SwiftUI's text binding.
            field.selectText(nil)
            guard let editor = field.currentEditor() as? NSTextView else { return false }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return true
        }
        let selector = NSSelectorFromString("setAccessibilityValue:")
        guard object.responds(to: selector) else { return false }
        _ = object.perform(selector, with: text as NSString)
        return true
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



@MainActor private final class ManagementMenuTracking {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    weak var window: NSWindow?
    private(set) var menus: [NSMenu] = []
    private(set) var ended = Set<ObjectIdentifier>()
    private(set) var timedOut = false
    init(window: NSWindow?) { self.window = window }
    func began(_ menu: NSMenu) {
        if !menus.contains(where: { $0 === menu }) { menus.append(menu) }
        fputs("MENU tracking began: \(menu.items.map(\.title))\n", stderr)
    }
    func didEnd(_ menu: NSMenu) {
        ended.insert(ObjectIdentifier(menu)); fputs("MENU tracking ended\n", stderr)
    }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        // A bounded fallback for a menu implementation that hasn't delivered
        // its notification yet. This event is queued only in the test process
        // and carries the fixture's own window number; no global input is sent.
        guard let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return }
        NSApp.postEvent(escape, atStart: true)
    }
}

/// Real project controls on an owned window and synthetic archive only.
/// The test never reads the general clipboard, opens Finder or requests capture permission.
@main @MainActor private final class ProjectManagementInteractionTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    static func main() {
        let app = NSApplication.shared, delegate = ProjectManagementInteractionTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try Self.writeResult(passed: false, error: "Project manager QA did not finish")
                try await Self.run()
                try Self.writeResult(passed: true)
                print("COMPLETE: ProjectManagementInteractionTests finished every fixture and cleanup")
                result = 0
            } catch {
                try? Self.writeResult(passed: false, error: String(describing: error))
                fputs("FAIL: Project management QA: \(error)\n", stderr)
            }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    @MainActor private static var checks = 0
    private static func writeResult(passed: Bool, error: String? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"] else { return }
        var receipt: [String: Any] = ["passed": passed, "checks": checks,
                                     "suite": "ProjectManagementInteractionTests", "pid": getpid()]
        if let error { receipt["error"] = error }
        let data = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    @MainActor private static func expect(_ condition: Bool, _ message: String) throws {
        checks += 1
        if !condition { throw NSError(domain: "ProjectManagementInteractionTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func settle() async {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(100))
        pumpRunLoop()
    }
    @MainActor private static func pumpRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    }
    @MainActor private static func nodes(_ view: NSView) -> [ProjectManagementAXNode] {
        view.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>(), result: [ProjectManagementAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 50, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ProjectManagementAXNode(object: object)
            result.append(node); node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    @MainActor private static func allNodes() -> [ProjectManagementAXNode] {
        NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(nodes)
    }
    @MainActor private static func find(id: String? = nil, label: String? = nil) async throws -> ProjectManagementAXNode {
        for _ in 0..<10 {
            let matches = allNodes().filter { node in
                if let id { return node.identifier == id }
                return node.label == label || (node.object as? NSTextField)?.placeholderString == label
            }
            // SwiftUI can propagate a button's identifier to its decorative
            // descendants. Prefer the actual button for identifier lookups;
            // placeholder searches still prefer the editable AppKit field.
            let button = id == nil ? nil : matches.first(where: { ["AXButton", "AXMenuButton", "AXPopUpButton"].contains($0.role) })
            if let match = button ?? matches.first(where: { $0.object is NSTextField })
                ?? matches.first(where: { $0.object.responds(to: NSSelectorFromString("accessibilityPerformPress")) })
                ?? matches.first { return match }
            await settle()
        }
        throw NSError(domain: "ProjectManagementInteractionTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Missing owned native control \(id ?? label ?? "unknown"); \(allNodes().compactMap { $0.identifier ?? $0.label }.joined(separator: "; "))"])
    }
    @MainActor private static func press(id: String? = nil, label: String? = nil) async throws {
        let node = try await revealManagementControl(id: id, label: label)
        try expect(node.isEnabled && node.press(), "Enabled real native action activates: \(id ?? label ?? "")")
        await settle()
    }
    @MainActor private static func type(_ text: String, placeholder: String) async throws {
        let field = try await revealManagementControl(label: placeholder)
        try expect(field.object is NSTextField && field.setText(text), "Native field editor accepts \(placeholder)")
        await settle()
    }
    /// The embedded manager scrolls inside the board. Reveal real controls
    /// through their native ancestors instead of invoking clipped AX actions.
    @MainActor private static func revealManagementControl(id: String? = nil, label: String? = nil) async throws -> ProjectManagementAXNode {
        let target = try await find(id: id, label: label)
        guard let window = NSApp.windows.first(where: { candidate in
            candidate.isVisible && candidate.contentView.map {
                nodes($0).contains { $0.identifier == "project-management-screen" }
            } == true
        }), let host = window.contentView else { return target }
        let direct = (target.object as? NSView) ?? (target.object as? NSCell)?.controlView
        var nativeTarget: NSView?
        if let direct, direct.window === window, direct.isDescendant(of: host) {
            nativeTarget = direct
        } else {
            var seen = Set<ObjectIdentifier>()
            let candidates = nodes(host).compactMap { $0.object as? NSScrollView }.filter {
                $0.window === window && !$0.isHiddenOrHasHiddenAncestor
                    && seen.insert(ObjectIdentifier($0)).inserted
            }.compactMap { scroll -> (NSView, CGFloat)? in
                guard let document = scroll.documentView,
                      nodes(document).contains(where: { node in
                          if let id { return node.identifier == id }
                          return node.object === target.object || node.label == label
                      }) else { return nil }
                let rect = document.convert(window.convertFromScreen(target.frame), from: nil)
                guard document.bounds.insetBy(dx: -1, dy: -1).contains(rect) else { return nil }
                return (document, document.bounds.width * document.bounds.height)
            }
            nativeTarget = candidates.min(by: { $0.1 < $1.1 })?.0
        }
        var scrolls: [NSScrollView] = []
        var ancestor = nativeTarget?.superview
        while let current = ancestor {
            if let scroll = current as? NSScrollView { scrolls.append(scroll) }
            ancestor = current.superview
        }
        for scroll in scrolls {
            guard let document = scroll.documentView, document.window === window else { continue }
            let current = try await find(id: id, label: label)
            let rect = document.convert(window.convertFromScreen(current.frame), from: nil)
            _ = document.scrollToVisible(rect)
            await settle()
        }
        let revealed = try await find(id: id, label: label)
        let viewport = window.convertToScreen(window.contentLayoutRect).insetBy(dx: -1, dy: -1)
        try expect(revealed.frame.width > 0 && revealed.frame.height > 0 && viewport.contains(revealed.frame),
            "Management control \(id ?? label ?? "unknown") is visible in its own board after native scrolling; control=\(revealed.frame), viewport=\(viewport)")
        for scroll in scrolls {
            let clip = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil)).insetBy(dx: -1, dy: -1)
            try expect(clip.contains(revealed.frame),
                "Management control \(id ?? label ?? "unknown") is visible inside every ancestor clip; control=\(revealed.frame), clip=\(clip)")
        }
        return revealed
    }
    @MainActor private static func assertEmbeddedManager(_ state: AppState, window: NSWindow,
                                                         origin: BoardRoute, context: String) async throws {
        _ = try await find(id: "project-management-screen")
        guard let content = window.contentView,
              let manager = nodes(content).first(where: { $0.identifier == "project-management-screen" }) else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 15,
                userInfo: [NSLocalizedDescriptionKey: "Management must be in the originating board's content view"])
        }
        let owners = NSApp.windows.filter { candidate in
            candidate.isVisible && candidate.contentView.map {
                nodes($0).contains { $0.identifier == "project-management-screen" }
            } == true
        }
        let viewport = window.convertToScreen(window.contentLayoutRect).insetBy(dx: -1, dy: -1)
        try expect(state.showingProjectManagement && state.route == origin && window.attachedSheet == nil
            && owners.count == 1 && owners.first === window && viewport.contains(manager.frame),
            "\(context): management uses the same board window and route, with no sheet or separate manager window; manager=\(manager.frame), viewport=\(viewport)")
        let done = try await find(id: "project-management-done")
        try expect(viewport.contains(done.frame), "\(context): Done remains visible without scrolling")
    }
    @MainActor private static func install(_ view: AnyView, in window: NSWindow) async {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        window.contentView = hosting; window.makeKeyAndOrderFront(nil)
        await settle()
        _ = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        await settle()
    }
    @MainActor private static func waitUntil(_ reason: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            await settle()
        }
        throw NSError(domain: "ProjectManagementInteractionTests", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for \(reason)"])
    }
    /// Earlier activation requests do not prove keyboard eligibility. Acquire
    /// the already-visible fixture at a real keyboard boundary; never send
    /// synthetic keys to a nonkey or unrelated window.
    @MainActor private static func acquireKeyboardWindow(_ window: NSWindow) async throws {
        guard window.isVisible, window.canBecomeKey, NSApp.windows.contains(where: { $0 === window }) else {
            throw ProjectManagementError.invalid("Native keyboard input requires the fixture's visible, key-capable board window.")
        }
        if !NSApp.isActive || NSApp.keyWindow !== window || !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKey()
        }
        try await waitUntil("the fixture app and its exact board acquire native keyboard focus") {
            NSApp.isActive && NSApp.keyWindow === window && window.isKeyWindow
        }
    }
    @MainActor private static func exerciseProjectShortcut(_ state: AppState, in window: NSWindow) async throws {
        let name = "Fictional Alpha"
        try expect(state.workspace.snapshot.projectShortcuts?[name] == nil, "The manager opens with the shortcut disabled")
        let control = try await revealManagementControl(id: "project-management-shortcut")
        guard let recorder = (control.object as? ShortcutRecorderButton)
                ?? (control.object as? NSCell)?.controlView as? ShortcutRecorderButton else {
            throw ProjectManagementError.invalid("The manager must expose the native project shortcut recorder.")
        }
        try await acquireKeyboardWindow(window)
        try expect(recorder.window === window && window.isKeyWindow && recorder.isEnabled
            && !recorder.isHiddenOrHasHiddenAncestor && !recorder.visibleRect.isEmpty,
                   "The visible, enabled project recorder belongs to the key board window")
        // AppKit can execute the press while returning false on the raw view.
        // The focused recorder and the published editing state are the result.
        _ = control.press()
        await settle()
        try expect(window.firstResponder === recorder && recorder.isRecording && state.quickAccessSettings.isEditingShortcut,
                   "Pressing the manager control starts key capture and suspends DaBin's shortcuts")
        let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift]
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "j", charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38) else {
                throw ProjectManagementError.invalid("The fixture could not construct its local key event.")
            }
            NSApp.sendEvent(event)
        }
        await settle()
        try expect(state.workspace.snapshot.projectShortcuts?[name]?.label == "⌃⌥⇧J"
            && !state.quickAccessSettings.isEditingShortcut, "The recorded chord persists on key release")
        try await press(id: "project-management-disable-shortcut")
        try expect(state.workspace.snapshot.projectShortcuts?[name] == nil, "The manager clears the chord with its disable control")
    }

    @MainActor private static func key(_ characters: String, code: UInt16, in window: NSWindow) async throws {
        try expect(window.attachedSheet == nil, "Management keyboard actions stay in the board instead of a sheet")
        try expect(window.isVisible && NSApp.windows.contains { $0 === window },
                   "Keyboard input targets a visible window owned by the fixture")
        try await acquireKeyboardWindow(window)
        // Queue one complete keystroke so AppKit updates its current event before
        // menu monitors, key equivalents and the focused editor receive it.
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
                throw NSError(domain: "ProjectManagementInteractionTests", code: 4)
            }
            NSApp.postEvent(event, atStart: false)
        }
        await settle()
    }
    @MainActor private static func snapshot(_ window: NSWindow, name: String) throws {
        guard let view = window.contentView else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 7)
        }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 8)
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 9)
        }
        let directory = ProcessInfo.processInfo.environment["DABIN_PROJECT_MANAGEMENT_QA_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/qa")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("project-management-" + name + ".png"), options: .atomic)
    }

    /// Post a complete press/drag/release sequence to this process's fixture window.
    /// The tracking run loop can consume the queued mouse-up even while a row owns the drag.
    private static func dragProject(from start: NSPoint, through waypoint: NSPoint? = nil,
                                    to end: NSPoint, in window: NSWindow) async throws {
        let viewport = window.convertToScreen(window.contentLayoutRect)
        let path = [start] + (waypoint.map { [$0] } ?? []) + [end]
        try expect(window.isVisible && window.isKeyWindow && path.allSatisfy(viewport.contains(_:)),
                   "The reorder gesture begins and ends inside the owned management window")
        let baseTime = ProcessInfo.processInfo.systemUptime
        var events: [NSEvent] = []
        let segments = path.count - 1, release = 12 * segments + 1
        for step in 0...release {
            let segment = min(step / 12, segments - 1)
            let from = path[segment], to = path[segment + 1]
            let progress = CGFloat(min(step - segment * 12, 12)) / 12
            let screenPoint = NSPoint(x: from.x + (to.x - from.x) * progress,
                                      y: from.y + (to.y - from.y) * progress)
            let type: NSEvent.EventType = step == 0 ? .leftMouseDown : (step == release ? .leftMouseUp : .leftMouseDragged)
            guard let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screenPoint),
                modifierFlags: [], timestamp: baseTime + Double(step) * 0.04, windowNumber: window.windowNumber,
                context: nil, eventNumber: step + 1, clickCount: 1, pressure: step == release ? 0 : 1) else {
                throw NSError(domain: "ProjectManagementInteractionTests", code: 19)
            }
            events.append(event)
        }
        for (index, event) in events.enumerated() {
            // Common run-loop modes include AppKit's event-tracking mode.
            let post: @MainActor @Sendable () -> Void = { NSApp.postEvent(event, atStart: false) }
            let timer = Timer(timeInterval: 0, repeats: false) { _ in MainActor.assumeIsolated { post() } }
            timer.fireDate = Date().addingTimeInterval(Double(index) * 0.04)
            RunLoop.main.add(timer, forMode: .common)
        }
        try await Task.sleep(for: .milliseconds(40 * release + 300))
        await settle()
    }

    private static func reorderRows(_ state: AppState, window: NSWindow) async throws {
        let alpha = "Fictional Alpha", beta = "Fictional Beta"
        let rowID = "project-management-row-"
        let initial = state.projectNames
        try expect(initial == [alpha, beta], "The fixture has two active rows and a separate archived project")
        let gripID = "project-reorder-grip-"
        let a = try await revealManagementControl(id: gripID + alpha).interactionFrame
        let b = try await revealManagementControl(id: rowID + beta).interactionFrame
        let origin = NSPoint(x: a.midX, y: a.midY)
        let afterBeta = NSPoint(x: b.midX, y: b.midY - min(7, b.height / 4))
        let done = try await find(id: "project-management-done").frame
        try await dragProject(from: origin, through: afterBeta, to: NSPoint(x: done.midX, y: done.midY), in: window)
        try expect(state.showingProjectManagement && state.projectNames == initial,
                   "Crossing a valid target and releasing outside the project list cancels the reorder")
        try await dragProject(from: origin, to: afterBeta, in: window)
        try await waitUntil("dropping Alpha below Beta updates the active project list") {
            state.projectNames == [beta, alpha]
        }
        let first = try await find(id: rowID + beta)
        let last = try await find(id: rowID + alpha)
        try expect(first.frame.midY > last.frame.midY, "Rendered rows follow the order committed by the drop")
        let selected = try await find(id: "project-management-selected-name")
        try expect(selected.label == alpha, "Dragging retains the selected project's details")
        let actions = last.value("accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        try expect(!actions.contains { $0.name == "Move down" } &&
                   actions.first(where: { $0.name == "Move up" })?.handler?() == true,
                   "VoiceOver can move the final row up and offers no move beyond the list boundary")
        try await waitUntil("VoiceOver Move up updates the order") { state.projectNames == initial }
        let top = try await find(id: rowID + alpha)
        let topActions = top.value("accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        try expect(topActions.first(where: { $0.name == "Move down" })?.handler?() == true,
                   "VoiceOver can move the top row down")
        try await waitUntil("VoiceOver Move down updates the order") { state.projectNames == [beta, alpha] }
        let grip = try await find(id: gripID + alpha).interactionFrame
        let target = try await find(id: rowID + beta).interactionFrame
        try await dragProject(from: NSPoint(x: grip.midX, y: grip.midY),
                              to: NSPoint(x: target.midX, y: target.midY + min(7, target.height / 4)),
                              in: window)
        try await waitUntil("dropping Alpha above Beta restores the initial order") { state.projectNames == initial }
    }

    @MainActor private static func verifyPickerFooter(includesImport: Bool, context: String) async throws -> NSWindow {
        let ids = ["project-picker-new"] + (includesImport ? ["project-picker-import-codex"] : []) + ["project-picker-manage"]
        var controls: [ProjectManagementAXNode] = []
        for id in ids { controls.append(try await find(id: id)) }
        guard let window = NSApp.windows.first(where: { candidate in
            candidate.isVisible && candidate.contentView.map { nodes($0).contains { $0.identifier == ids.first } } == true
        }) else { throw NSError(domain: "ProjectManagementInteractionTests", code: 11) }
        let bounds = window.frame.insetBy(dx: -1, dy: -1)
        for (id, node) in zip(ids, controls) {
            let frame = node.interactionFrame
            try expect(node.isEnabled && ["AXButton", "AXMenuButton", "AXPopUpButton"].contains(node.role)
                && node.object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
                && frame.width > 0 && frame.height > 0 && bounds.contains(frame),
                       "\(context): \(id) is a separate visible, enabled button in its own picker")
        }
        for (above, below) in zip(controls, controls.dropFirst()) {
            let first = above.interactionFrame, second = below.interactionFrame
            try expect(first.minY - second.maxY >= -0.5 && first.midY - second.midY <= 48
                && abs(first.minX - second.minX) < 4,
                       "\(context): \(above.label ?? "") sits directly above and aligns with \(below.label ?? "")")
        }
        if !includesImport {
            try expect(!allNodes().contains { $0.identifier == "project-picker-import-codex" },
                       "A destination-only picker keeps New project and Manage projects adjacent")
        }
        return window
    }

    @MainActor private static func managerFlows(_ state: AppState, window: NSWindow, defaults: UserDefaults,
                                                captureID: UUID) async throws {
        state.openLibrary()
        try expect(state.navigateProject("Fictional Alpha"), "The fixture selects its source project")
        state.isBoardVisible = true
        let destination = ProjectPickerPanel(state: state, selectedProject: "Fictional Alpha",
                                             onSelect: { _, _ in }, onDismiss: {})
        await install(AnyView(destination), in: window)
        _ = try await verifyPickerFooter(includesImport: false, context: "Destination picker")
        await install(AnyView(BoardView(state: state, theme: ThemeSettings(defaults: defaults))), in: window)
        try await press(id: "workspace-project-picker")
        let popover = try await verifyPickerFooter(includesImport: true, context: "Board picker")
        try snapshot(popover, name: "picker-footer")
        let originalFrame = window.frame, originalContent = window.contentView
        try await press(id: "project-picker-manage")
        try await assertEmbeddedManager(state, window: window, origin: .library, context: "Project picker entry")
        try expect(window.frame == originalFrame && window.contentView === originalContent,
            "Opening management preserves the existing board frame and content host")
        try expect(state.showingProjectManagement && state.managedProjectName == "Fictional Alpha",
                   "The picker opens the board-owned manager for its current project")
        for _ in 0..<12 where allNodes().contains(where: { $0.identifier == "project-picker-search" }) { await settle() }
        try expect(!allNodes().contains { $0.identifier == "project-picker-search" },
                   "The source popover is dismissed before presenting management")
        _ = try await find(id: "project-management-row-Fictional Alpha")
        try expect(!allNodes().contains { $0.identifier == "project-management-row-Fictional Dormant" },
                   "The Active management list excludes archived projects")
        try await exerciseProjectShortcut(state, in: window)
        try await reorderRows(state, window: window)
        try snapshot(window, name: "active")
        for size in [NSSize(width: 380, height: 430), NSSize(width: 760, height: 760), NSSize(width: 420, height: 700)] {
            window.setContentSize(size)
            await settle()
            let context = "embedded-\(Int(size.width))x\(Int(size.height))"
            try await assertEmbeddedManager(state, window: window, origin: .library, context: context)
            let fixedDone = try await find(id: "project-management-done").frame
            _ = try await revealManagementControl(id: "project-management-search")
            _ = try await revealManagementControl(id: "project-management-archive")
            let afterScroll = try await find(id: "project-management-done").frame
            try expect(afterScroll == fixedDone && window.contentView === originalContent,
                "\(context): scrolling to management options preserves Done and the original content host")
            try snapshot(window, name: context)
        }

        try await type("Alpha", placeholder: "Find a project")
        try expect(allNodes().contains { $0.identifier == "project-management-row-Fictional Alpha" }
            && !allNodes().contains { $0.identifier == "project-management-row-Fictional Beta" },
            "The manager's native search field filters project rows")
        try await type("", placeholder: "Find a project")

        state.newNoteText = "Fictional unsaved draft must survive"
        let draftDestination = state.newNoteProject
        try await press(id: "project-management-archive")
        try await waitUntil("archive with an unfinished note committed") {
            state.workspace.isProjectArchived("Fictional Alpha") && !state.isArchiveOperationRunning
        }
        try expect(state.newNoteText == "Fictional unsaved draft must survive"
            && draftDestination == "Fictional Alpha" && state.newNoteProject == draftDestination
            && !allNodes().contains { $0.identifier == "project-management-error" },
            "Archiving succeeds without saving, discarding or redirecting the unfinished note")
        try await press(id: "project-management-restore")
        try await waitUntil("restore with an unfinished note committed") {
            !state.workspace.isProjectArchived("Fictional Alpha") && !state.isArchiveOperationRunning
        }
        try expect(state.newNoteText == "Fictional unsaved draft must survive" && state.newNoteProject == draftDestination,
            "Restoring also preserves the exact unfinished note and its destination")
        state.clearNewNoteDraft()
        state.libraryProject = "Fictional Alpha"

        try await press(id: "project-management-rename")
        try await type("Fictional Beta", placeholder: "Project name")
        try await press(id: "project-management-confirm")
        _ = try await find(id: "project-management-error")
        let rejected = try await find(label: "Project name")
        try expect((rejected.object as? NSTextField)?.stringValue == "Fictional Beta"
            && state.allProjectNames.contains("Fictional Alpha"),
            "Duplicate rename keeps the typed draft and the original project")
        try await type("Fictional Alpha revised", placeholder: "Project name")
        try snapshot(window, name: "rename")
        try await key("\r", code: 36, in: window)
        try await waitUntil("keyboard rename committed") {
            state.allProjectNames.contains("Fictional Alpha revised") && !state.isArchiveOperationRunning
        }
        try expect(!state.allProjectNames.contains("Fictional Alpha")
            && state.store.captures.first(where: { $0.id == captureID })?.projectName == "Fictional Alpha revised"
            && state.workspace.projectColorHex(for: "Fictional Alpha revised") == "7568D8"
            && state.libraryProject == "Fictional Alpha revised",
            "Return submits the actual rename form, preserving content, color and current selection")

        try await press(id: "project-management-archive")
        try await waitUntil("archival committed") {
            state.workspace.isProjectArchived("Fictional Alpha revised") && !state.isArchiveOperationRunning
        }
        _ = try await find(id: "project-management-restore")
        _ = try await find(id: "project-management-row-Fictional Dormant")
        try snapshot(window, name: "archived")
        try expect(!state.projectNames.contains("Fictional Alpha revised")
            && state.allProjectNames.contains("Fictional Alpha revised")
            && state.store.captures.contains { $0.id == captureID },
            "Archived management view remains accessible while normal project menus hide the preserved project")
        try await press(id: "project-management-restore")
        try await waitUntil("restoration committed") {
            !state.workspace.isProjectArchived("Fictional Alpha revised") && !state.isArchiveOperationRunning
        }
        _ = try await find(id: "project-management-archive")
        try expect(state.projectNames.contains("Fictional Alpha revised"), "Restore returns the project to active menus")

        try await press(id: "project-management-move")
        let moveSummary = try await find(id: "project-management-move-summary")
        try expect(moveSummary.label?.contains("Fictional Beta") == true
            && moveSummary.label?.contains("stays as an empty project") == true,
            "Move confirmation names its concrete destination and explains the retained empty source")
        try snapshot(window, name: "move")
        try await press(id: "project-management-cancel")
        try expect(state.store.captures.first(where: { $0.id == captureID })?.projectName == "Fictional Alpha revised",
                   "Canceling a move keeps source content unchanged")
        try await press(id: "project-management-move")
        let blockedDone = try await find(id: "project-management-done")
        try expect(!blockedDone.isEnabled, "Done cannot bypass a pending move confirmation")
        try await press(id: "board-back")
        try expect(state.showingProjectManagement && state.route == .library
            && !allNodes().contains { $0.identifier == "project-management-move-summary" }
            && state.store.captures.first(where: { $0.id == captureID })?.projectName == "Fictional Alpha revised",
            "Back cancels the inner move form and retains the manager and source content")
        try await press(id: "project-management-move")
        try await press(id: "project-management-confirm")
        try await waitUntil("content moved") {
            state.store.captures.first(where: { $0.id == captureID })?.projectName == "Fictional Beta"
                && !state.isArchiveOperationRunning
        }
        let combined = state.workspace.scratchpad(project: "Fictional Beta")
        try expect(state.allProjectNames.contains("Fictional Alpha revised")
            && state.projectManagementItemCount("Fictional Alpha revised") == 0
            && combined.contains("Alpha project notes") && combined.contains("Beta project notes"),
            "Move preserves the empty source and combines both projects' authored notes")

        try await press(id: "project-management-row-Fictional Beta")
        try await press(id: "project-management-remove")
        let removeSummary = try await find(id: "project-management-remove-summary")
        try expect(removeSummary.label?.contains("Unfiled") == true && removeSummary.label?.contains("No content is deleted") == true,
                   "Remove explains its Unfiled destination and content preservation before mutation")
        try snapshot(window, name: "remove")
        try await key("\u{1b}", code: 53, in: window)
        let afterEscape = allNodes().filter { $0.identifier?.hasPrefix("project-management-") == true }
        fputs("After Escape: showing=\(state.showingProjectManagement) sourceExists=\(state.allProjectNames.contains("Fictional Beta")) sheet=\(window.attachedSheet?.windowNumber ?? -1) key=\(NSApp.keyWindow?.windowNumber ?? -1) controls=\(afterEscape.compactMap(\.identifier).joined(separator: ","))\n", stderr)
        try snapshot(window, name: "after-remove-escape")
        try expect(state.showingProjectManagement && state.allProjectNames.contains("Fictional Beta")
            && !allNodes().contains { $0.identifier == "project-management-remove-summary" },
            "Escape cancels the inner confirmation and keeps the manager open")
        try await press(id: "project-management-remove")
        try await press(id: "project-management-confirm")
        try await waitUntil("project removed") { !state.allProjectNames.contains("Fictional Beta") && !state.isArchiveOperationRunning }
        let unfiled = state.workspace.scratchpad(project: nil)
        let movedCapture = state.store.captures.first { $0.id == captureID }
        try expect(movedCapture != nil && movedCapture?.projectName == nil
            && unfiled.contains("Alpha project notes") && unfiled.contains("Beta project notes")
            && unfiled.contains("Existing Unfiled notes"),
            "Removing the project preserves captures and all prior authored notes in Unfiled")
        // Exercise the separate destructive action through its real form.
        // Remove above keeps content in Unfiled; Delete preserves recovery receipts.
        try state.workspace.createProject(name: "Fictional Recovery", colorHex: "556677")
        try state.workspace.setScratchpad(text: "Exact recovery note\n日本語 🦉", project: "Fictional Recovery")
        let recoveryNote = state.workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Fictional Recovery")]!
        let recoveryTask = try state.store.createTask(text: "Recover this task", projectName: "Fictional Recovery")
        let original = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 17) })
        let recoveryChild = try await state.store.importData(original, filename: "Owned-original.bin", projectName: "Fictional Recovery", parentTask: recoveryTask)
        try await press(id: "project-management-done")
        try expect(state.navigateProject("Fictional Recovery"), "The fixture selects the project with the open task")
        state.openCapture(recoveryTask.id)
        guard let recoveryDraft = state.selectedDraft else { throw NSError(domain: "ProjectManagementInteractionTests", code: 16) }
        recoveryDraft.commentComposer = "Unsaved comment on the open task"
        recoveryDraft.validationIssue = .title
        state.newNoteText = "Unfinished note that must stay as a draft"
        state.newTaskDraft.destination = ComposerDestination(projectName: "Fictional Alpha revised")
        state.newTaskDraft.text = "Unrelated unfinished task"
        try expect(state.route == .detail && state.newNoteProject == "Fictional Recovery" && state.hasUnsavedDrafts,
                   "The project deletion starts over an open task with unsaved changes and two unfinished composers")
        state.presentProjectManagement(project: "Fictional Recovery")
        try await assertEmbeddedManager(state, window: window, origin: .detail, context: "Delete over an open task")
        try await press(id: "project-management-delete")
        let deleteSummary = try await find(id: "project-management-delete-summary")
        try expect(deleteSummary.label?.contains("Fictional Recovery") == true
            && deleteSummary.label?.contains("Recently Deleted") == true,
            "Delete confirmation names the project and its recovery destination")
        _ = try await find(id: "project-management-delete-unsaved-edits")
        _ = try await find(id: "project-management-delete-unfiled-drafts")
        try snapshot(window, name: "delete-confirmation")
        try await press(id: "project-management-cancel")
        try expect(state.store.captures.contains { $0.id == recoveryTask.id }
            && state.workspace.scratchpad(project: "Fictional Recovery") == recoveryNote.text
            && state.selectedDraft === recoveryDraft && recoveryDraft.commentComposer == "Unsaved comment on the open task",
            "Canceling project deletion preserves the open task, its pending edit and the authored note")
        try await press(id: "project-management-delete")
        try await press(id: "project-management-confirm")
        try await waitUntil("project deletion committed") {
            !state.allProjectNames.contains("Fictional Recovery") && !state.isArchiveOperationRunning
        }
        try expect(Set(state.store.trashedCaptures.map(\.id)).isSuperset(of: [recoveryTask.id, recoveryChild.id])
            && state.workspace.deletedScratchpads.contains { $0.note == recoveryNote },
            "The real Delete action preserves complete task-family and note recovery receipts")
        let draftsAfterDeletion = DraftArchive(root: state.store.root).load()
        try expect(state.selectedDraft == nil && state.route == .library
            && state.newNoteText == "Unfinished note that must stay as a draft" && state.newNoteProject == nil
            && state.newTaskDraft.text == "Unrelated unfinished task" && state.newTaskProject == "Fictional Alpha revised"
            && draftsAfterDeletion?.noteDestination == ComposerDestination(projectName: nil)
            && draftsAfterDeletion?.details.contains { $0.captureID == recoveryTask.id } == false,
            "Deleting closes the task, retires its confirmed edit, and preserves new drafts and unrelated destinations")
        guard let savedChild = state.store.trashedCaptures.first(where: { $0.id == recoveryChild.id }),
              let originalURL = state.store.managedURL(for: savedChild) else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 12)
        }
        let savedBytes = try Data(contentsOf: originalURL)
        try expect(savedBytes == original, "Native project deletion preserves the saved attachment bytes")
        try snapshot(window, name: "deleted")
        try await press(id: "project-management-done")
        try await waitUntil("embedded management dismissed") { !state.showingProjectManagement && window.attachedSheet == nil }
        state.clearNewNoteDraft()
        state.newTaskDraft.reset()
        let reopened = WorkspaceStore(root: state.store.root)
        try expect(reopened.scratchpad(project: nil) == unfiled
            && reopened.projectNames.contains("Fictional Alpha revised") && !reopened.allProjectNames.contains("Fictional Beta"),
            "The completed project changes survive reopening the workspace")
    }

    @MainActor private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }
    @MainActor private static func projectManagementMenu(id: String, window: NSWindow, context: String) async throws
        -> (menu: NSMenu, owner: NSMenu, index: Int) {
        let target = try await find(id: id)
        try expect(target.isEnabled, "\(context): The project menu remains enabled")
        let tracking = ManagementMenuTracking(window: window)
        let center = NotificationCenter.default
        let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.began(menu) }
        }
        let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.didEnd(menu) }
        }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { tracking.cancel() } }
        RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
        _ = target.press()
        if tracking.menus.isEmpty {
            let frame = target.interactionFrame
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            try expect(frame.width > 0 && frame.height > 0, "\(context): The project control has an accessible native frame")
            let now = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: now,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: now + 0.02,
                windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
                throw NSError(domain: "ProjectManagementInteractionTests", code: 5)
            }
            NSApp.postEvent(up, atStart: true); window.sendEvent(down)
            if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                try expect(remaining.windowNumber == window.windowNumber, "Menu input remains owned by the fixture")
                window.sendEvent(remaining)
            }
        }
        await settle()
        guard let menu = tracking.menus.first(where: { menuItems($0).contains { $0.title == "Manage projects…" } }),
              let item = menuItems(menu).first(where: { $0.title == "Manage projects…" }), let owner = item.menu else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "\(context): The menu must expose Manage projects"])
        }
        let index = owner.index(of: item)
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)),
            "\(context): The actual native menu closes before dispatch")
        try expect(index >= 0 && item.isEnabled && !item.isHidden && item.action != nil,
            "\(context): The management entry is actionable")
        return (menu, owner, index)
    }

    @MainActor private static func taskMenuEntry(_ state: AppState, defaults: UserDefaults) async throws {
        state.navigate(to: .reminders)
        try expect(state.navigateProject(nil, unfiledOnly: true), "Tasks fixture starts with an explicit Unfiled scope")
        // Reenter from the real panel. Its controller owns the Escape monitor and
        // the responder chain, and its chrome surrounds the 400-point workspace.
        let size = RobotAppFrameView.outerSize(forContentSize: CGSize(width: 400, height: 700))
        defaults.set([size.width, size.height], forKey: CornerController.boardSizeKey)
        let controller = CornerController(state: state, input: InputService(store: state.store),
            placementDefaults: defaults, theme: ThemeSettings(defaults: defaults), animateRobotTransitions: false)
        controller.startWindowObservation()
        defer { controller.shutdown() }
        controller.showBoard(immediate: true)
        let window = controller.board
        try await waitUntil("400-point Tasks workspace is ready for keyboard input") {
            NSApp.keyWindow === window && abs(controller.captureHostingView.bounds.width - 400) <= 1
        }
        let project = try await find(id: "workspace-project-picker")
        let projectFrame = project.frame
        let taskScope: ProjectManagementAXNode
        if let viewMenu = allNodes().first(where: { $0.identifier == "orbit-view-menu" }) {
            try expect(viewMenu.isEnabled && viewMenu.press(), "The Orbit Tasks view menu opens from its actual control")
            await settle()
            taskScope = try await find(id: "today-scope-today")
        } else {
            taskScope = try await find(id: "task-view-today")
        }
        try expect(project.frame.minY >= taskScope.frame.maxY
            && window.frame.insetBy(dx: -1, dy: -1).contains(project.frame),
                   "The shared Tasks project choice stays above the tab options in the 400-point Board")
        if taskScope.identifier == "today-scope-today" {
            try expect(taskScope.isEnabled && taskScope.press(), "The real Tasks menu selects Today before project management")
            try await waitUntil("The Tasks view menu finishes closing") {
                !allNodes().contains { $0.identifier == "bubble-action-menu" }
            }
        }
        try expect(!allNodes().contains { $0.identifier == "today-project-picker" },
                   "Tasks exposes only the shared project chooser")
        try await press(id: "workspace-project-picker")
        _ = try await verifyPickerFooter(includesImport: true, context: "Tasks picker")
        try await press(label: "Project All projects")
        try expect(state.libraryProject == nil && !state.workspace.explorerUnfiledOnly && state.route == .reminders,
                   "Tasks All projects clears a prior Unfiled scope without leaving Tasks")
        try await press(id: "workspace-project-picker")
        let named = try await find(label: "Project Fictional Alpha revised")
        state.navigationWindowInteractionBlocked = true
        try expect(named.press(), "The already-presented project choice dispatches through its native action")
        await settle()
        try expect(state.libraryProject == nil && state.route == .reminders,
                   "A late navigation blocker prevents a stale Tasks picker selection")
        _ = try await find(id: "project-picker-error")
        state.navigationWindowInteractionBlocked = false
        try await press(label: "Project Fictional Alpha revised")
        try expect(state.libraryProject == "Fictional Alpha revised" && !state.workspace.explorerUnfiledOnly
            && state.route == .reminders, "Named project selection also preserves the Tasks route")
        let selected = try await find(id: "workspace-project-picker")
        try expect(abs(selected.frame.minX - projectFrame.minX) <= 1 && abs(selected.frame.minY - projectFrame.minY) <= 1
            && abs(selected.frame.width - projectFrame.width) <= 1,
                   "Switching from Unfiled to a named project keeps the shared header slot fixed")
        try await press(id: "workspace-project-picker")
        try await press(id: "project-picker-manage")
        try expect(state.showingProjectManagement && state.managedProjectName == "Fictional Alpha revised",
                   "Tasks invokes the same management presentation with its selected project")
        try await assertEmbeddedManager(state, window: window, origin: .reminders, context: "Tasks entry")
        try await press(id: "board-back")
        try await waitUntil("Tasks management dismissed") {
            !state.showingProjectManagement && window.attachedSheet == nil
        }
        try expect(state.route == .reminders && state.libraryProject == "Fictional Alpha revised",
            "Back closes management without changing the originating Tasks route or project")
        for _ in 0..<2 {
            try await press(id: "workspace-project-picker")
            let manageAction = try await find(id: "project-picker-manage")
            try expect(manageAction.isEnabled && manageAction.press(), "The Tasks picker opens management on the same panel")
            try await assertEmbeddedManager(state, window: window, origin: .reminders, context: "Tasks reentry")
            let searchNode = try await find(id: "project-management-search")
            guard let search = searchNode.object as? NSTextField else {
                throw NSError(domain: "ProjectManagementInteractionTests", code: 7)
            }
            try await waitUntil("Find a project receives the key window's field editor") {
                NSApp.keyWindow === window && search.currentEditor() != nil && search.currentEditor() === window.firstResponder
            }
            try expect(BubbleMenuOutsideClick.Bounds.current(in: window) == nil,
                "The closed source picker releases native input before the embedded manager handles Escape")
            let previousBackRequest = state.projectManagementBackRequest
            try await key("\u{1b}", code: 53, in: window)
            try await waitUntil("One queued Escape closes embedded management") { !state.showingProjectManagement }
            try expect(state.projectManagementBackRequest == previousBackRequest &+ 1,
                "A single focused Escape reaches the production panel's management handler once")
            try expect(state.route == .reminders && state.libraryProject == "Fictional Alpha revised"
                && window.isVisible && window.attachedSheet == nil, "Escape without a form returns to the same Tasks view")
        }
    }

    @MainActor private static func newTaskMenuArchive(_ state: AppState, window: NSWindow, defaults: UserDefaults) async throws {
        let source = "Fictional unfinished task"
        try state.workspace.createProject(name: source, colorHex: "7568D8")
        state.libraryProject = source
        state.openNewTask()
        try expect(state.route == .newTask && state.newTaskProject == source,
            "The native new-task fixture starts with its explicit project destination")
        await install(AnyView(BoardView(state: state, theme: ThemeSettings(defaults: defaults))), in: window)
        let draft = state.newTaskDraft
        let text = "  \n", pendingStep = "  " + String(repeating: "x", count: 501) + "\n"
        let reminderDate = Date(timeIntervalSince1970: 1_700_000_000)
        var planning = TaskPlanning(); planning.plannedTime = "29:75"; planning.priority = .high
        draft.text = text; draft.planning = planning; draft.pendingChecklistText = pendingStep
        draft.reminderEnabled = true; draft.reminderMode = .countdown; draft.reminderDate = reminderDate
        draft.countdownHours = 0; draft.countdownMinutes = 0; draft.validationFailed = true
        await settle()
        let message = "Unfinished task validation must remain visible"
        draft.message = message
        let originalCount = state.store.captures.count
        try expect(draft.hasUnresolvedValidation && state.isNavigationBlocked,
            "The native menu fixture deliberately blocks ordinary navigation with an invalid task")
        func assertDraft(_ context: String) throws {
            try expect(state.route == .newTask && state.newTaskDraft === draft && state.newTaskProject == source
                && draft.text == text && draft.planning == planning && draft.pendingChecklistText == pendingStep
                && draft.reminderEnabled && draft.reminderMode == .countdown && draft.reminderDate == reminderDate
                && draft.countdownHours == 0 && draft.countdownMinutes == 0
                && draft.validationFailed && draft.hasUnresolvedValidation && draft.message == message
                && state.store.captures.count == originalCount,
                "\(context): The invalid new-task draft, destination, validation and live editor remain exact without saving a task")
        }
        let editorNode = try await find(label: "Task text")
        guard let editor = editorNode.object as? NSTextView, editor.isEditable, editor.window === window else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 16,
                userInfo: [NSLocalizedDescriptionKey: "The originating task must retain a native editor"])
        }
        try expect(window.makeFirstResponder(editor), "The originating task editor accepts its native focus")
        let selection = NSRange(location: 1, length: 1)
        editor.setSelectedRange(selection)
        let editorIdentity = ObjectIdentifier(editor), originalFrame = window.frame, originalContent = window.contentView
        if ThemeSettings(defaults: defaults).workspaceStyle.usesRoundedSurfaces {
            try await press(id: "new-task-project-menu")
            try await press(label: "Manage projects…")
        } else {
            let (_, owner, index) = try await projectManagementMenu(id: "new-task-project-menu", window: window, context: "New Task")
            owner.performActionForItem(at: index)
        }
        try await assertEmbeddedManager(state, window: window, origin: .newTask, context: "Unfinished task entry")
        func presentationDiagnostic() -> String {
            "frameUnchanged=\(window.frame == originalFrame), frame=\(window.frame), originalFrame=\(originalFrame), "
                + "contentUnchanged=\(window.contentView === originalContent), "
                + "content=\(String(describing: window.contentView.map(ObjectIdentifier.init))), "
                + "originalContent=\(String(describing: originalContent.map(ObjectIdentifier.init))), "
                + "hiddenEditorHasFocus=\(window.firstResponder === editor), "
                + "responder=\(String(describing: window.firstResponder)), editor=\(editorIdentity), "
                + "editorEditable=\(editor.isEditable), selection=\(NSStringFromRange(editor.selectedRange())), "
                + "windowKey=\(window.isKeyWindow), manager=\(state.showingProjectManagement)"
        }
        fputs("Management presentation before focus settlement: \(presentationDiagnostic())\n", stderr)
        // Native menu dispatch returns before SwiftUI's queued FocusState
        // handoff. Observe that handoff without assigning focus ourselves.
        for _ in 0..<12 where window.firstResponder === editor { await settle() }
        let settledPresentation = presentationDiagnostic()
        fputs("Management presentation after focus settlement: \(settledPresentation)\n", stderr)
        try expect(window.frame == originalFrame && window.contentView === originalContent
            && window.firstResponder !== editor,
            "Embedded management retains the task host while releasing its hidden editor's keyboard focus; \(settledPresentation)")
        try expect(state.showingProjectManagement && state.managedProjectName == source,
            "The actual New Task footer menu opens the board-owned manager for the draft's destination")
        try assertDraft("Manager opened from the native footer")
        let managementSearch = try await find(id: "project-management-search")
        guard let search = managementSearch.object as? NSTextField else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 17)
        }
        try expect(search.currentEditor() === window.firstResponder,
            "The manager search owns the native field editor after menu dismissal")
        try await key("u", code: 32, in: window)
        try expect(search.stringValue == "u" && editor.string == text,
            "Immediate native typing edits the visible project search and never the hidden task")
        try await key("\u{7f}", code: 51, in: window)
        try expect(search.stringValue.isEmpty && editor.string == text,
            "Native Backspace clears only the management search")
        try assertDraft("After typing in management")
        try await press(id: "project-management-archive")
        try await waitUntil("native new-task destination archived") {
            state.workspace.isProjectArchived(source) && !state.isArchiveOperationRunning
        }
        try expect(!state.projectNames.contains(source)
            && !allNodes().contains { $0.identifier == "project-management-error" },
            "Native Archive succeeds while the unfinished task remains invalid")
        try assertDraft("After native Archive")
        try await press(id: "project-management-restore")
        try await waitUntil("native new-task destination restored") {
            !state.workspace.isProjectArchived(source) && !state.isArchiveOperationRunning
        }
        try assertDraft("After native Restore")
        try await press(id: "project-management-done")
        try await waitUntil("new-task management dismissed") { !state.showingProjectManagement && window.attachedSheet == nil }
        try assertDraft("After returning to the untouched editor")
        let restored = try await find(label: "Task text")
        try expect((restored.object as? NSTextView).map(ObjectIdentifier.init) == editorIdentity
            && editor.isEditable && editor.string == text && editor.selectedRange() == selection
            && window.frame == originalFrame && window.contentView === originalContent,
            "Done restores the same editable task text view, selection and window without recreating the draft")
        state.cancelNewTask()
    }

    @MainActor private static func archivedCreationGuard(_ state: AppState, window: NSWindow) async throws {
        let before = state.workspace.snapshot
        var selected = false, dismissed = false
        await install(AnyView(ProjectPickerPanel(state: state, selectedProject: nil, startCreating: true,
            onSelect: { _, _ in selected = true }, onDismiss: { dismissed = true })), in: window)
        try await type("fictional DORMANT", placeholder: "Client or project name")
        try await press(id: "project-picker-create")
        _ = try await find(id: "project-picker-error")
        try expect(!selected && !dismissed && state.workspace.snapshot == before
            && state.workspace.isProjectArchived("Fictional Dormant"),
            "Creation rejects a case-insensitive archived duplicate without overwriting or restoring it")
    }

    @MainActor private static func controllerGuards(_ state: AppState) async throws {
        state.openDaily()
        let selected = try state.store.createNote(text: "Frozen selected card")
        state.requestCardManagement(captures: [selected], action: .trash)
        try expect(state.pendingCardManagement?.captureIDs == [selected.id], "Confirmation owns the explicit selected identities")
        let arrival = try state.store.createNote(text: "Arrived after confirmation opened")
        state.confirmCardManagement()
        try await waitUntil("frozen card batch completed") {
            state.store.trashedCaptures.contains { $0.id == selected.id } && !state.isArchiveOperationRunning
        }
        try expect(state.store.captures.contains { $0.id == arrival.id }, "New arrivals are excluded from the frozen delete batch")

        let task = try state.store.createTask(text: "Attachment family is frozen")
        state.requestCardManagement(captures: [task], action: .trash)
        let child = try await state.store.importData(Data("new child".utf8), filename: "Late.bin", parentTask: task)
        state.confirmCardManagement()
        await settle()
        try await waitUntil("changed-family request rejected") { !state.isArchiveOperationRunning && state.pendingCardManagement == nil }
        try expect(state.store.captures.contains { $0.id == task.id } && state.store.captures.contains { $0.id == child.id }
            && state.status?.severity == .error, "A newly attached child invalidates the confirmed family instead of being deleted without review")

        state.openCapture(task.id)
        guard let draft = state.selectedDraft else { throw NSError(domain: "ProjectManagementInteractionTests", code: 13) }
        draft.commentComposer = "Unsent comment must survive"
        state.requestCardManagement(captures: [task], action: .trash)
        state.confirmCardManagement()
        await settle()
        try expect(state.store.captures.contains { $0.id == task.id } && draft.commentComposer == "Unsent comment must survive"
            && state.status?.severity == .error, "Unsent detail comments block bulk deletion without losing the draft")
        draft.commentComposer = ""
        state.openDaily()

        state.openCapture(child.id)
        let attachmentDraft = state.selectedDraft!
        attachmentDraft.commentComposer = "Unposted attachment comment"
        state.openDaily()
        state.requestCardManagement(captures: [task], action: .trash)
        state.confirmCardManagement()
        await settle()
        try expect(state.store.captures.contains { $0.id == task.id } && state.store.captures.contains { $0.id == child.id }
            && attachmentDraft.commentComposer == "Unposted attachment comment" && state.status?.severity == .error,
            "A parent deletion protects its attachment’s pending edits")
        let different = try state.store.createNote(text: "A separate card")
        state.newTaskDraft.text = "Pending task composition"
        state.requestCardManagement(captures: [different], action: .trash)
        state.confirmCardManagement()
        try await waitUntil("unrelated drafts survive card deletion") {
            state.store.trashedCaptures.contains { $0.id == different.id } && !state.isArchiveOperationRunning
        }
        try expect(state.newTaskDraft.text == "Pending task composition" && attachmentDraft.commentComposer == "Unposted attachment comment",
            "A confirmed card deletion retains both an unrelated task composition and another card's draft")
        state.newTaskDraft.text = ""
        attachmentDraft.commentComposer = ""

        let replacedReference = Capture(snapshot: CaptureSnapshot(arrival))
        state.requestRemoval(replacedReference)
        try expect(state.pendingRemoval === arrival, "A retained view requests confirmation for the current card with the same identity")
        state.pendingRemoval = nil

        try state.workspace.createProject(name: "Stale notes", colorHex: "123456")
        try state.workspace.setScratchpad(text: "Selected note snapshot", project: "Stale notes")
        let note = state.workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Stale notes")]!
        state.requestCardManagement(captures: [arrival], notes: [note], action: .trash)
        try state.workspace.setScratchpad(text: "Newer authored note must survive", project: "Stale notes")
        state.confirmCardManagement()
        await settle()
        try expect(state.store.captures.contains { $0.id == arrival.id }
            && state.workspace.scratchpad(project: "Stale notes") == "Newer authored note must survive",
            "An edited note rejects the complete mixed selection without partially deleting its capture")
    }

    @MainActor private static func emptyComposerRecovery(_ state: AppState, defaults: UserDefaults) throws {
        var snapshot = DraftArchiveSnapshot()
        snapshot.noteDestination = ComposerDestination(projectName: "Fictional removed identity")
        snapshot.task.destination = ComposerDestination(projectName: "Fictional removed identity")
        try DraftArchive(root: state.store.root).save(snapshot)
        let previews = PreviewService(store: state.store, defaults: defaults)
        defer { previews.shutdown() }
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: state.store),
            pasteboardProvider: { fatalError("Recovery QA never reads user clipboard") }, sourceApplicationProvider: { nil })
        defer { auto.shutdown() }
        let reopened = AppState(store: state.store, previews: previews,
            reminders: ReminderService(store: state.store, client: ProjectManagementReminderClient()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Recovery QA never writes user clipboard") }),
            folderOpener: { _ in fatalError("Recovery QA never opens Finder") })
        defer { reopened.shutdownNotificationPresentation(); reopened.focusSessions.shutdown() }
        try expect(reopened.newNoteProject == nil && reopened.newTaskProject == nil
            && !reopened.allProjectNames.contains("Fictional removed identity"),
            "Empty composer destinations in an older draft file cannot resurrect a removed project on reopen")
    }

    @MainActor private static func archiveDraftRecovery(_ root: URL) async throws {
        let suite = "DaBinProjectArchiveDrafts.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        func makeState(_ backingStore: CaptureStore) -> (AppState, PreviewService, AutoCaptureService) {
            let previews = PreviewService(store: backingStore, defaults: defaults)
            let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: backingStore),
                pasteboardProvider: { fatalError("Draft archive QA never reads user clipboard") }, sourceApplicationProvider: { nil })
            let state = AppState(store: backingStore, previews: previews,
                reminders: ReminderService(store: backingStore, client: ProjectManagementReminderClient()), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Draft archive QA never writes user clipboard") }),
                folderOpener: { _ in fatalError("Draft archive QA never opens Finder") })
            return (state, previews, auto)
        }
        let (state, previews, auto) = makeState(store)
        defer {
            state.shutdownNotificationPresentation(); state.focusSessions.shutdown()
            auto.shutdown(); previews.shutdown()
        }
        let source = "Fictional draft archive source", unrelated = "Fictional unrelated draft destination"
        for name in [source, unrelated] { try state.workspace.createProject(name: name, colorHex: "7568D8") }
        try state.workspace.setScratchpad(text: "Committed source notes stay exact", project: source)
        let sourceKey = WorkspaceSnapshot.projectKey(source)
        let committedNote = state.workspace.snapshot.scratchpads[sourceKey]
        let pendingNote = "  " + String(repeating: "📝", count: 300_000) + "\n  "
        var rejectedNoteCommit = false
        do { try state.workspace.setScratchpad(text: pendingNote, project: source) }
        catch { rejectedNoteCommit = true }
        try expect(rejectedNoteCommit && pendingNote.utf8.count > 1_000_000
            && state.workspace.pendingScratchpads[sourceKey] == pendingNote
            && state.workspace.snapshot.scratchpads[sourceKey] == committedNote,
            "An oversized project note fails commit validation but retains every typed byte as a separate pending draft")
        let task = try store.createTask(text: "Committed task original remains exact", projectName: source)
        _ = try store.appendComment(task, text: "Committed comment remains exact")
        let commentID = task.commentThread[0].id
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let savedCapture = try encoder.encode(CaptureSnapshot(task))
        let noteText = "  Unfinished note\nעברית 日本語 📝\n  "
        let newTaskText = "  \n"
        let pendingStep = "  " + String(repeating: "x", count: 501) + "\n"
        let detailTitle = String(repeating: "t", count: 2_001)
        let detailComment = "  Unfinished aggregate comment\n"
        let commentEdit = "Unposted comment edit with exact trailing spaces  "
        var newPlanning = TaskPlanning(); newPlanning.plannedTime = "29:75"; newPlanning.priority = .high
        var detailPlanning = TaskPlanning(); detailPlanning.plannedTime = "27:88"; detailPlanning.priority = .low

        state.openLibrary(); state.libraryProject = source
        state.newNoteText = noteText
        state.newTaskDraft.destination = ComposerDestination(projectName: unrelated)
        state.newTaskDraft.text = newTaskText
        state.newTaskDraft.planning = newPlanning
        state.newTaskDraft.pendingChecklistText = pendingStep
        state.newTaskDraft.reminderEnabled = true; state.newTaskDraft.reminderMode = .countdown
        state.newTaskDraft.countdownHours = 0; state.newTaskDraft.countdownMinutes = 0
        state.newTaskDraft.validationFailed = true
        state.openCapture(task.id)
        guard let detail = state.selectedDraft else { throw NSError(domain: "ProjectManagementInteractionTests", code: 14) }
        detail.title = detailTitle; detail.comment = detailComment; detail.planning = detailPlanning
        detail.commentComposer = commentEdit; detail.editingCommentID = commentID
        detail.pendingChecklistText = pendingStep; detail.validationIssue = .title
        try expect(state.hasUnsavedDrafts && detail.hasUnresolvedValidation && state.newTaskDraft.hasUnresolvedValidation,
            "Archive fixture contains simultaneous note, invalid task, detail, comment-edit and checklist drafts")

        func assertDrafts(_ candidate: AppState, detail draft: CaptureDraft, context: String) throws {
            try expect(candidate.newNoteText == noteText && candidate.newNoteProject == source,
                "\(context): The unfinished note retains every character and its archived project destination")
            try expect(candidate.newTaskDraft.text == newTaskText && candidate.newTaskProject == unrelated
                && candidate.newTaskDraft.planning == newPlanning && candidate.newTaskDraft.pendingChecklistText == pendingStep
                && candidate.newTaskDraft.reminderEnabled && candidate.newTaskDraft.reminderMode == .countdown
                && candidate.newTaskDraft.countdownHours == 0 && candidate.newTaskDraft.countdownMinutes == 0,
                "\(context): The unrelated new-task destination and invalid unfinished fields are preserved exactly")
            try expect(draft.title == detailTitle && draft.comment == detailComment && draft.planning == detailPlanning
                && draft.commentComposer == commentEdit && draft.editingCommentID == commentID
                && draft.pendingChecklistText == pendingStep && draft.hasChanges,
                "\(context): Detail text, pending comment identity and invalid checklist/title/planning remain drafts")
            try expect(candidate.workspace.scratchpad(project: source) == pendingNote
                && candidate.workspace.pendingScratchpads[sourceKey] == pendingNote
                && candidate.workspace.snapshot.scratchpads[sourceKey] == committedNote,
                "\(context): The oversized pending project note remains exact and separate from the unchanged committed note")
        }

        state.presentProjectManagement(project: source)
        try expect(state.showingProjectManagement && state.managedProjectName == source
            && state.route == .detail && state.selectedDraft === detail && detail.hasUnresolvedValidation,
            "Project management opens over an invalid Detail draft without leaving or changing its editor")
        try assertDrafts(state, detail: detail, context: "Manager opened over invalid Detail")
        state.showingProjectManagement = false
        // Exercise the other admission branch without submitting or repairing
        // either owner's deliberately invalid fields.
        state.route = .newTask
        state.presentProjectManagement(project: source)
        try expect(state.showingProjectManagement && state.route == .newTask
            && state.newTaskDraft.hasUnresolvedValidation && state.selectedDraft === detail,
            "Project management opens over an invalid new-task draft without changing either editor")
        try assertDrafts(state, detail: detail, context: "Manager opened over invalid new task")
        state.showingProjectManagement = false; state.route = .detail

        _ = try await state.manageProject(name: source, action: .archive)
        try expect(state.workspace.isProjectArchived(source) && !state.projectNames.contains(source)
            && state.projectNames.contains(unrelated) && state.selectedDraft === detail && detail.hasUnresolvedValidation,
            "Project archive succeeds with invalid drafts and keeps the live detail editor identity")
        try assertDrafts(state, detail: detail, context: "After archive")
        try expect(DraftArchive(root: root).load()?.pendingScratchpads?[sourceKey] == pendingNote,
            "Archiving persists the invalid pending project note in draft recovery without requiring it to commit")
        try expect(try encoder.encode(CaptureSnapshot(task)) == savedCapture,
            "Archiving does not commit any unfinished title, comment, planning or checklist into the capture")
        var rejectedRelocation = false
        do { _ = try await state.manageProject(name: source, action: .rename("Fictional blocked relocation")) }
        catch { rejectedRelocation = true }
        try expect(rejectedRelocation && state.workspace.isProjectArchived(source) && state.allProjectNames.contains(source),
            "The archive exception keeps the existing unsaved-draft guard for relocating project actions")
        try assertDrafts(state, detail: detail, context: "After rejected relocation")

        let reopenedStore = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopenedStore.cancelArchiveRepair() }
        let (reopened, recoveredPreviews, recoveredAuto) = makeState(reopenedStore)
        defer {
            reopened.shutdownNotificationPresentation(); reopened.focusSessions.shutdown()
            recoveredAuto.shutdown(); recoveredPreviews.shutdown()
        }
        try expect(reopened.workspace.isProjectArchived(source) && !reopened.projectNames.contains(source)
            && reopened.allProjectNames.contains(source) && reopened.libraryProject != source,
            "Reopening recovers authored drafts without silently restoring their archived project")
        reopened.openCapture(task.id)
        guard let recovered = reopened.selectedDraft, let recoveredTask = reopened.selectedCapture else {
            throw NSError(domain: "ProjectManagementInteractionTests", code: 15)
        }
        try assertDrafts(reopened, detail: recovered, context: "After reopen while archived")
        try expect(try encoder.encode(CaptureSnapshot(recoveredTask)) == savedCapture,
            "Reopening preserves the exact committed capture alongside its separate unfinished draft")

        _ = try await reopened.manageProject(name: source, action: .restore)
        try expect(!reopened.workspace.isProjectArchived(source) && reopened.projectNames.contains(source)
            && reopened.selectedDraft === recovered && reopened.newTaskProject == unrelated,
            "Explicit restoration succeeds with simultaneous drafts and preserves their live identities and destinations")
        try assertDrafts(reopened, detail: recovered, context: "After explicit restore")
        try expect(try encoder.encode(CaptureSnapshot(recoveredTask)) == savedCapture
            && !WorkspaceStore(root: root).isProjectArchived(source)
            && WorkspaceStore(root: root).snapshot.scratchpads[sourceKey] == committedNote,
            "Only explicit restoration changes the durable archive flag; original capture data remains exact")
    }

    @MainActor private static func lateControllerPromises(_ root: URL) async throws {
        let actions: [(ProjectManagementAction, String?)] = [(.rename("Renamed"), "Renamed"),
            (.moveAll(to: "Destination"), "Destination"), (.remove, nil), (.delete, nil)]
        for surface in ["Explorer", "Shelf"] {
            for (index, change) in actions.enumerated() {
                let store = try CaptureStore(root: root.appendingPathComponent(surface + "-" + String(index)), repairArchiveOnOpen: false)
                defer { store.cancelArchiveRepair() }
                let defaultsName = "DaBinManagementLate.\(UUID())"
                let defaults = UserDefaults(suiteName: defaultsName)!
                defer { defaults.removePersistentDomain(forName: defaultsName) }
                let promise = ManagementLatePromise()
                var acceptsPromise = true
                let input = InputService(store: store, promiseTimeout: 0.03, stagingRoot: store.root,
                    promiseReader: { _ in if acceptsPromise { acceptsPromise = false; return [promise] }; return [] })
                let previews = PreviewService(store: store, defaults: defaults)
                defer { previews.shutdown() }
                let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
                    pasteboardProvider: { fatalError("Late intake QA never reads the user clipboard") }, sourceApplicationProvider: { nil })
                defer { auto.shutdown() }
                let state = AppState(store: store, previews: previews,
                    reminders: ReminderService(store: store, client: ProjectManagementReminderClient()), autoCapture: auto,
                    captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Late intake QA never writes the user clipboard") }),
                    manualInput: surface == "Explorer" ? input : InputService(store: store),
                    folderOpener: { _ in fatalError("Late intake QA never opens Finder") })
                defer { state.shutdownNotificationPresentation(); state.focusSessions.shutdown() }
                if surface == "Shelf" { state.shelfInput = input }
                let shelf = ShelfCaptureController(state: state)
                try state.workspace.createProject(name: "Source", colorHex: "556677")
                try state.workspace.createProject(name: "Destination", colorHex: "778899")
                state.libraryProject = "Source"
                let board = NSPasteboard(name: .init("DaBin.ManagementLate.\(UUID())"))
                defer { board.releaseGlobally() }
                let acceptedAfter = Date()
                if surface == "Explorer" { state.explorerInput.paste(project: "Source", from: board) }
                else { shelf.paste(from: board) }
                try expect(state.isImporting, "\(surface) accepted intake participates in project-mutation admission")
                var rejected = false
                do { _ = try await state.manageProject(name: "Source", action: change.0) } catch { rejected = true }
                try expect(rejected && state.allProjectNames.contains("Source"), "An active \(surface) import blocks project management before writes")
                try await waitUntil("accepted promise timeout") { !state.isImporting }
                let changedAt = Date()
                _ = try await state.manageProject(name: "Source", action: change.0)
                try promise.deliver()
                try await waitUntil("late managed promise saved") { store.captures.count == 1 && !state.isImporting }
                let capture = store.captures[0]
                try expect(capture.projectName == change.1 && capture.capturedAt >= acceptedAfter && capture.capturedAt <= changedAt,
                    "A timed-out \(surface) promise follows the managed destination and preserves its original receipt time")
                guard let saved = store.managedURL(for: capture) else { throw NSError(domain: "ProjectManagementInteractionTests", code: 14) }
                let bytes = try Data(contentsOf: saved)
                try expect(bytes == Data("Exact accepted late original".utf8), "Late \(surface) delivery keeps its exact saved original")
                if surface == "Shelf" {
                    try expect(state.workspace.shelfCaptureIDs.contains(capture.id), "Late shelf completion adds the preserved capture to the shelf")
                }
                if index != 1 {
                    try expect(!state.allProjectNames.contains("Source"), "Late completion cannot recreate a removed or renamed source project")
                }
                board.clearContents()
                try expect(board.setString("Newly accepted source content", forType: .string), "Owned follow-up pasteboard accepts fixture text")
                state.libraryProject = "Source"
                if surface == "Explorer" { state.explorerInput.paste(project: "Source", from: board) }
                else { shelf.paste(from: board) }
                try await waitUntil("new destination intake saved") { store.captures.count == 2 && !state.isImporting }
                try expect(store.captures.first { $0.id != capture.id }?.projectName == "Source",
                    "Project remapping applies only to already accepted \(surface) deliveries, not future intake using the same name")
            }
        }
    }

    @MainActor private static func run() async throws {
        let application = NSApplication.shared
        application.activate(ignoringOtherApps: true)
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-ProjectManagement-Interaction-\(UUID())")
        let suite = "DaBinProjectManagementInteraction.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Project management QA never reads user clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectManagementReminderClient()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Project management QA never writes user clipboard") }),
            quickAccessSettings: QuickAccessSettings(defaults: defaults, systemShortcuts: { [] }),
            folderOpener: { _ in fatalError("Project management QA never opens Finder") })
        defer {
            state.shutdownNotificationPresentation(); state.focusSessions.shutdown(); store.cancelArchiveRepair()
            auto.shutdown(); previews.shutdown(); defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        for name in ["Fictional Alpha", "Fictional Beta", "Fictional Dormant"] {
            try state.workspace.createProject(name: name, colorHex: "7568D8")
        }
        try state.workspace.setScratchpad(text: "Alpha project notes", project: "Fictional Alpha")
        try state.workspace.setScratchpad(text: "Beta project notes", project: "Fictional Beta")
        try state.workspace.setScratchpad(text: "Existing Unfiled notes", project: nil)
        let capture = try store.createNote(text: "Fictional capture retained through management", projectName: "Fictional Alpha")
        _ = try await state.manageProject(name: "Fictional Dormant", action: .archive)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        application.activate(ignoringOtherApps: true)
        try await managerFlows(state, window: window, defaults: defaults, captureID: capture.id)
        window.orderOut(nil)
        window.contentView = nil
        try await taskMenuEntry(state, defaults: defaults)
        try await newTaskMenuArchive(state, window: window, defaults: defaults)
        try await archivedCreationGuard(state, window: window)
        await install(AnyView(EmptyView()), in: window)
        try await controllerGuards(state)
        try emptyComposerRecovery(state, defaults: defaults)
        try await archiveDraftRecovery(root.appendingPathComponent("archive-drafts"))
        try await lateControllerPromises(root.appendingPathComponent("late-intake"))
        state.isBoardVisible = false
        print("PASS: \(checks) owned-window project management checks; shared entries, draft-preserving archive/restore and reopen, keyboard rename, relocation/duplicate guards, move/remove/delete confirmation, exact originals and recoverable notes")
    }
}
