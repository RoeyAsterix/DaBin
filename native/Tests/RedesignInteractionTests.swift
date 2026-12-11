import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class RedesignReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct RedesignAXNode {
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


@MainActor private final class SettingsWindowFixture: WorkspaceWindowSizing {
    var currentWorkspaceSize = CGSize(width: 500, height: 575)
    var defaultWorkspaceSize: CGSize?
    func setDefaultWorkspaceSize(_ size: CGSize) -> CGSize? {
        currentWorkspaceSize = size
        defaultWorkspaceSize = size
        return size
    }
    func clearDefaultWorkspaceSize() { defaultWorkspaceSize = nil }
}

@MainActor private final class RedesignSelection {
    var project: String?
    var all = false
    var dismissals = 0
}

/// Native, own-process controls only. This harness uses fictional captures,
/// temporary storage and an injected clipboard writer/notification client.
@main @MainActor private final class RedesignInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = RedesignInteractionTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
                print("COMPLETE: RedesignInteractionTests finished every fixture and cleanup")
            } catch {
                fputs("Redesign interaction QA failed: \(error)\n", stderr)
            }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    @MainActor private static func expect(_ condition: Bool, _ message: String) throws {
        checks += 1
        if !condition { throw NSError(domain: "RedesignInteractionTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func settle() async {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(140))
        pumpRunLoop()
    }
    @MainActor private static func pumpRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
    @MainActor private static func nodes(_ root: NSObject) -> [RedesignAXNode] {
        (root as? NSView)?.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>(); var result: [RedesignAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 50, let object = value as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = RedesignAXNode(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(root, depth: 0)
        NSAccessibility.unignoredChildren(from: [root]).forEach { visit($0, depth: 0) }
        return result
    }
    @MainActor private static func allNodes() -> [RedesignAXNode] {
        // Popovers are separate native windows owned by this test process.
        NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(nodes)
    }
    @MainActor private static func find(id: String) async throws -> RedesignAXNode {
        for _ in 0..<8 {
            if let value = allNodes().first(where: { $0.identifier == id }) { return value }
            await settle()
        }
        throw missing(id)
    }
    @MainActor private static func find(label: String, in view: NSView? = nil) async throws -> RedesignAXNode {
        for _ in 0..<8 {
            let available = view.map(nodes) ?? allNodes()
            if let field = available.first(where: { ($0.object as? NSTextField)?.placeholderString == label }) { return field }
            if let value = available.first(where: { $0.label == label && $0.object.responds(to: NSSelectorFromString("accessibilityPerformPress")) }) { return value }
            if let value = available.first(where: { $0.label == label }) { return value }
            await settle()
        }
        throw missing(label)
    }
    @MainActor private static func missing(_ name: String) -> NSError {
        fputs("Redesign controls: \(allNodes().compactMap { $0.identifier ?? $0.label }.joined(separator: "; "))\n", stderr)
        return NSError(domain: "RedesignInteractionTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Missing native redesign control: \(name)"])
    }
    @MainActor private static func press(id: String) async throws {
        try expect(try await find(id: id).press(), "Native action activates: \(id)")
        await settle()
    }
    @MainActor private static func press(label: String, in view: NSView? = nil) async throws {
        try expect(try await find(label: label, in: view).press(), "Native action activates: \(label)")
        await settle()
    }
    @MainActor private static func type(_ text: String, label: String) async throws {
        try expect(try await find(label: label).setText(text), "Native editor accepts \(label)")
        await settle()
    }
    @MainActor private static func key(_ characters: String, code: UInt16, in window: NSWindow) async throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code) else { throw missing("synthetic own-window key event") }
        window.sendEvent(event)
        await settle()
    }
    @MainActor private static func snapshot(_ view: NSView, at url: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw missing("snapshot bitmap") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw missing("snapshot PNG") }
        try data.write(to: url, options: .atomic)
    }
    @MainActor private static func install(_ view: AnyView, in window: NSWindow) async -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: view)
        // The real workspace owns its frame. A bare host otherwise resizes
        // the test window when the fixture swaps its Settings panel for a card.
        hosting.sizingOptions = []
        hosting.frame = CGRect(origin: .zero, size: window.contentLayoutRect.size)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        await settle()
        // Request our own application AX windows to initialize SwiftUI's virtual
        // accessibility children alongside native NSTextField subviews.
        _ = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        await settle()
        return hosting
    }

    @MainActor private final class MenuTracking {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        weak var window: NSWindow?
        var menus: [NSMenu] = []
        var ended = Set<ObjectIdentifier>()
        var timedOut = false
        init(window: NSWindow) { self.window = window }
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

    private static func click(_ frame: NSRect, in window: NSWindow) throws {
        try expect(frame.width > 0 && frame.height > 0 && window.frame.insetBy(dx: -1, dy: -1).contains(frame),
                   "The pointer target is visible in the fixture: \(frame)")
        let location = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else { throw missing("Own-window pointer click") }
        NSApp.postEvent(up, atStart: true); window.sendEvent(down)
        if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber, "Pointer click stays in its fictional fixture")
            window.sendEvent(remaining)
        }
    }

    private static func clickDuration(_ capture: Capture, in window: NSWindow) async throws {
        let target = try await find(id: "task-focus-duration-\(capture.id.uuidString)")
        try click(target.interactionFrame, in: window)
        await settle()
    }

    private enum CardMenu {
        case classic(NSMenu)
        case bubble
    }

    /// Open the card’s own More control. Classic tracks an NSMenu; Bubble exposes
    /// an in-board menu whose nested pages have their own accessible buttons.
    @MainActor private static func cardMenu(_ capture: Capture, window: NSWindow) async throws -> CardMenu {
        let target = try await find(id: "capture-more-\(capture.id.uuidString)")
        let frame = target.interactionFrame
        try expect(frame.width >= 31.5 && frame.height >= 31.5
            && window.frame.insetBy(dx: -1, dy: -1).contains(frame),
            "The card's native More target remains visible and at least 32 points")
        if EnvironmentValues().daBinWorkspaceStyle.usesRoundedSurfaces {
            try click(frame, in: window)
            _ = try await find(id: "bubble-action-menu")
            return .bubble
        }
        let tracking = MenuTracking(window: window)
        let center = NotificationCenter.default
        let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                if !tracking.menus.contains(where: { $0 === menu }) { tracking.menus.append(menu) }
            }
        }
        let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { _ = tracking.ended.insert(ObjectIdentifier(menu)) }
        }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated { tracking.cancel() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
        try click(frame, in: window)
        await settle()
        guard let menu = tracking.menus.first(where: { menuItems($0).contains { $0.title == "Source and file details" } }) else {
            throw missing("The card's real native More menu")
        }
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)),
            "Native More tracking ends before a menu item is invoked")
        return .classic(menu)
    }

    @MainActor private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }

    @MainActor private static func menuItem(_ menu: NSMenu, title: String, id: String? = nil) throws -> NSMenuItem {
        guard let item = menuItems(menu).first(where: { $0.title == title }) else { throw missing("More item: " + title) }
        try expect(item.isEnabled && !item.isHidden && item.action != nil,
            "The real More item is enabled and actionable: \(title)")
        if let id {
            try expect(item.identifier?.rawValue == id || RedesignAXNode(object: item).identifier == id,
                "The native \(title) item retains its stable action identity")
        }
        return item
    }

    /// Search only the current Bubble page: project controls and Copy may also
    /// occur on the card underneath it.
    private static func bubbleMenuButton(_ title: String, id: String? = nil) async throws -> RedesignAXNode {
        let panel = try await find(id: "bubble-action-menu")
        let buttons = nodes(panel.object).filter { ($0.value("accessibilityRole") as? String) == "AXButton" }
        guard let button = buttons.first(where: { id == nil ? $0.label == title : $0.identifier == id }) else {
            throw missing("Bubble menu item " + title + "; available " + buttons.map { ($0.label ?? "") + "/" + ($0.identifier ?? "") }.joined(separator: ", "))
        }
        try expect(button.isEnabled && button.interactionFrame.width > 0 && button.interactionFrame.height > 0,
                   "The Bubble menu item is enabled and actionable: \(title)")
        return button
    }

    private static func moreAction(_ menu: CardMenu, title: String, id: String? = nil) async throws -> () throws -> Void {
        switch menu {
        case .classic(let native):
            let item = try menuItem(native, title: title, id: id)
            guard let owner = item.menu else { throw missing("Owning menu for " + title) }
            return { owner.performActionForItem(at: owner.index(of: item)) }
        case .bubble:
            let section: String?
            switch title {
            case "Source and file details": section = "File & details"
            case "Focus and schedule task", "Start focus", "Pause focus", "Resume focus": section = "Edit & plan"
            case "Minimize capture", "Expand capture": section = "Organize"
            default: section = nil
            }
            try await bubbleMenuPage(section)
            let button = try await bubbleMenuButton(title, id: id)
            return { try expect(button.press(), "The Bubble menu button dispatches \(title)") }
        }
    }

    private static func bubbleMenuPage(_ section: String?) async throws {
        while true {
            let panel = try await find(id: "bubble-action-menu")
            guard let back = nodes(panel.object).first(where: { $0.label == "Back to previous menu" }) else { break }
            try expect(back.press(), "Return to the capture menu root")
            await settle()
        }
        if let section {
            try expect(try await bubbleMenuButton(section).press(), "Open the Bubble " + section + " page")
            await settle()
        }
    }

    @MainActor private static func cardAction(_ capture: Capture, title: String, id: String? = nil,
                                              window: NSWindow) async throws {
        let menu = try await cardMenu(capture, window: window)
        let perform = try await moreAction(menu, title: title, id: id)
        try perform()
        await settle()
    }

    @MainActor private static func installCard(state: AppState, capture: Capture, window: NSWindow,
                                               showsCopy: Bool = true) async -> NSHostingView<AnyView> {
        await install(AnyView(ScrollView {
            CaptureRow(state: state, capture: capture, featured: false, showsCopyButton: showsCopy).padding(12)
        }.background(Palette.background)), in: window)
    }

    @MainActor private static func openInspector(state: AppState, capture: Capture, focus: String,
                                                window: NSWindow) async throws -> NSHostingView<AnyView> {
        try await cardAction(capture, title: focus == "task" ? "Focus and schedule task" : "Source and file details", window: window)
        try expect(state.route == .detail && state.selectedCapture === capture && state.detailFocus == focus,
            "The card's More action opens this capture's actual \(focus) inspector")
        guard let draft = state.selectedDraft else { throw missing("Owned detail draft") }
        let host = await install(AnyView(DetailScreen(state: state, capture: capture, draft: draft)), in: window)
        _ = try await find(id: "detail-pane-" + focus)
        if capture.isTask {
            _ = try await find(id: "detail-title")
            _ = try await find(id: "task-detail-scroll")
        } else {
            _ = try await find(id: "capture-preview-text-body")
        }
        return host
    }

    @MainActor private static func projectPanel(state: AppState, result: RedesignSelection,
                                                startCreating: Bool = false) -> AnyView {
        AnyView(ProjectPickerPanel(state: state, selectedProject: nil, startCreating: startCreating,
            onSelect: { name, all in result.project = name; result.all = all },
            onDismiss: { result.dismissals += 1 })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(8)
            .background(Palette.background))
    }

    @MainActor private static func checkWorkspaceSizeFields(in window: NSWindow) async throws {
        let sizing = SettingsWindowFixture()
        _ = await install(AnyView(SettingsWorkspaceSize(sizing: sizing).padding()), in: window)
        try await type("655", label: "Width")
        try await type("bad", label: "Height")
        try expect(!(try await find(id: "settings-workspace-size-apply")).isEnabled && sizing.defaultWorkspaceSize == nil,
                   "Invalid dimensions disable Apply without changing the current preference")
        let guidance = try await find(id: "settings-workspace-size-validation")
        try expect(guidance.label?.contains("whole numbers greater than zero") == true && !guidance.frame.isEmpty,
                   "Invalid dimensions show an accessible, visible explanation beside the fields")
        try await type("600", label: "Height")
        try expect(!allNodes().contains { $0.identifier == "settings-workspace-size-validation" },
                   "Correcting the dimensions removes the error without changing Apply behavior")
        try await press(id: "settings-workspace-size-apply")
        try expect(sizing.defaultWorkspaceSize == CGSize(width: 655, height: 600),
                   "Native width and height fields pass both edits when Apply is clicked")
        sizing.currentWorkspaceSize = CGSize(width: 580, height: 550)
        try await press(id: "settings-workspace-size-use-current")
        try expect(sizing.defaultWorkspaceSize == sizing.currentWorkspaceSize,
                   "Use current size reads the live window after the form was opened")
        try await press(id: "settings-workspace-size-reset")
        try expect(sizing.defaultWorkspaceSize == nil, "Reset removes the explicit dimensions")
    }

    @MainActor private static func checkProjectPicker(state: AppState, window: NSWindow, evidence: URL) async throws {
        try state.workspace.setScratchpad(text: "", project: "Client Alpha")
        try state.workspace.setScratchpad(text: "", project: "Client Beta")
        let chosen = RedesignSelection()
        let hosting = await install(projectPanel(state: state, result: chosen), in: window)
        try await type("Client", label: "Find a project")
        let matches = allNodes().contains { $0.label == "Project Client Alpha" }
            && allNodes().contains { $0.label == "Project Client Beta" }
        if !matches { fputs("Project search diagnostics: \(allNodes().compactMap(\.label).joined(separator: "; "))\n", stderr) }
        try snapshot(hosting, at: evidence.appendingPathComponent("project-picker-search.png"))
        try expect(matches, "Project search shows matching projects")
        try await key("\u{F701}", code: 125, in: window)
        try await key("\r", code: 36, in: window)
        try expect(chosen.project == "Client Beta" && chosen.dismissals == 1,
            "Arrow Down and Return choose the next matching project and dismiss")
        try snapshot(hosting, at: evidence.appendingPathComponent("project-picker-keyboard.png"))

        let created = RedesignSelection()
        _ = await install(projectPanel(state: state, result: created), in: window)
        try await press(id: "project-picker-new")
        try await type("  Client Gamma  ", label: "Client or project name")
        try await press(id: "project-picker-create")
        try expect(created.project == "Client Gamma" && state.workspace.projectNames.contains("Client Gamma"),
            "Inline creation trims the name, persists the project and selects it")
        try expect(created.dismissals == 1, "Successful project creation dismisses exactly once")

        let duplicate = RedesignSelection()
        let duplicateView = await install(projectPanel(state: state, result: duplicate, startCreating: true), in: window)
        try await type("client ALPHA", label: "Client or project name")
        try await press(id: "project-picker-create")
        _ = try await find(id: "project-picker-error")
        try expect(duplicate.dismissals == 0 && duplicate.project == nil,
            "Duplicate names show inline feedback without selecting or closing")
        try snapshot(duplicateView, at: evidence.appendingPathComponent("project-picker-duplicate.png"))
        try await press(label: "Cancel")
        _ = try await find(id: "project-picker-search")
        try expect(duplicate.dismissals == 0, "Cancel creation returns to project search")
        try await press(id: "project-picker-new")
        try await key("\u{1b}", code: 53, in: window)
        _ = try await find(id: "project-picker-search")
        try expect(duplicate.dismissals == 0, "Escape dismisses the inner creation form first")
        try await key("\u{1b}", code: 53, in: window)
        try expect(duplicate.dismissals == 1, "Escape closes project search after its inner form (dismissals: \(duplicate.dismissals), responder: \(String(describing: window.firstResponder)))")
    }

    @MainActor private static func checkNoManualPasteAddition(context: String) throws {
        let controls = allNodes()
        try expect(!controls.contains { $0.identifier?.hasPrefix("capture-trail-add-") == true
            || $0.identifier == "capture-trail-custom-app" },
            "\(context) has no manual-paste plus button or custom destination editor")
        try expect(!controls.contains {
            guard let label = $0.label else { return false }
            return label.hasPrefix("Record a paste") || label.hasPrefix("Record paste to ")
                || label == "Record custom paste destination" || label.hasPrefix("Another app or product")
        }, "\(context) has no Record-paste action or destination picker")
    }

    @MainActor private static func encodedSnapshot(_ capture: Capture) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(CaptureSnapshot(capture))
    }

    @MainActor private static func checkCapture(state: AppState, window: NSWindow, evidence: URL,
                                               clipboardWrites: () -> [CaptureClipboardPayload]) async throws {
        let capture = try state.store.createNote(text: "Review the fictional client’s design feedback", projectName: nil)
        let original = (id: capture.id, originalText: capture.originalText, captureDay: capture.captureDay)
        state.openInbox(); state.isBoardVisible = true
        let route = state.route
        var hosting = await installCard(state: state, capture: capture, window: window)
        try checkNoManualPasteAddition(context: "The ordinary capture card")
        let compactSize = window.contentLayoutRect.size
        try expect(compactSize == NSSize(width: 380, height: 430), "The compact conversion fixture opens at 380 × 430; measured \(compactSize)")
        try snapshot(hosting, at: evidence.appendingPathComponent("capture-before-conversion-380.png"))
        try await cardAction(capture, title: "Turn into task",
            id: "capture-convert-to-task-menu-\(capture.id.uuidString)", window: window)
        try expect(capture.isTask && capture.id == original.id && capture.originalText == original.originalText
            && capture.captureDay == original.captureDay && state.route == route,
            "Task conversion preserves capture identity, original content, receipt and current route")
        try expect(window.contentLayoutRect.size == compactSize,
            "In-place conversion preserves the compact size \(compactSize); measured \(window.contentLayoutRect.size)")
        _ = try await find(id: "capture-conversion-undo-\(capture.id.uuidString)")
        let conversionUndo = try await find(id: "capture-conversion-undo-action-\(capture.id.uuidString)")
        try expect(conversionUndo.interactionFrame.width >= 31.5 && conversionUndo.interactionFrame.height >= 31.5,
                   "Conversion Undo has a 32-point native pointer target")
        try await press(id: "capture-conversion-undo-action-\(capture.id.uuidString)")
        try expect(!capture.isTask && capture.originalText == original.originalText && capture.captureDay == original.captureDay
            && state.route == route, "The visible Undo restores the original note in place without losing its receipt")
        try await cardAction(capture, title: "Turn into task",
            id: "capture-convert-to-task-menu-\(capture.id.uuidString)", window: window)
        try expect(capture.isTask && capture.id == original.id, "Reconversion keeps the same capture identity")
        try expect(state.configureTaskFocus(capture, hours: 1, minutes: 30, start: false), "Saved duration fixture commits")
        hosting = try await openInspector(state: state, capture: capture, focus: "task", window: window)
        let durationDraft = state.selectedDraft
        try await clickDuration(capture, in: window)
        guard let initialHours = try await find(label: "Hours").object as? NSTextField,
              let initialMinutes = try await find(label: "Minutes").object as? NSTextField else {
            throw missing("Native duration fields")
        }
        try expect(initialHours.stringValue == "1" && initialMinutes.stringValue == "30",
            "First duration opening shows the persisted hours and minutes")
        try await type("0", label: "Hours")
        try await type("2", label: "Minutes")
        for width: CGFloat in [760, 260, 380] {
            window.setContentSize(NSSize(width: width, height: 430)); await settle()
            let hours = try await find(label: "Hours")
            let minutes = try await find(label: "Minutes")
            guard let hoursField = hours.object as? NSTextField, let minutesField = minutes.object as? NSTextField,
                  let popover = hoursField.window, popover.isVisible, let content = popover.contentView else {
                throw missing("Visible native duration editor after resize")
            }
            try expect(hoursField.stringValue == "0" && minutesField.stringValue == "2"
                && state.selectedDraft === durationDraft,
                "Unsaved duration text and the owning Detail draft survive the \(Int(width))-point layout breakpoint")
            try expect(capture.taskPlanning?.effortMinutes == 90
                && capture.taskPlanning?.focusSession?.isRunning != true,
                "Resizing an open duration editor never commits or starts its pending values")
            for name in ["Save", "Start"] {
                let control = try await find(label: name, in: content)
                try expect(control.isEnabled && control.interactionFrame.width > 0
                    && control.interactionFrame.height > 0
                    && popover.frame.insetBy(dx: -1, dy: -1).contains(control.interactionFrame),
                    "The actionable native duration \(name) control survives resize")
            }
            try snapshot(content, at: evidence.appendingPathComponent("duration-draft-resize-\(Int(width)).png"))
        }
        guard let durationContent = initialHours.window?.contentView else { throw missing("Duration form before Save") }
        try await press(label: "Save", in: durationContent)
        try expect(capture.taskPlanning?.effortMinutes == 2 && capture.taskPlanning?.focusSession?.isRunning != true,
            "The actual Detail duration form saves without starting a timer")
        try await clickDuration(capture, in: window)
        try await type("3", label: "Minutes")
        guard let cancelField = try await find(label: "Minutes").object as? NSTextField,
              let cancelContent = cancelField.window?.contentView else { throw missing("Duration Cancel form") }
        let inlineBubble = nodes(cancelContent).contains { $0.identifier == "bubble-focus-form" }
        try await press(label: inlineBubble ? "Close focus duration" : "Cancel", in: cancelContent)
        try expect(capture.taskPlanning?.effortMinutes == 2 && capture.taskPlanning?.focusSession?.isRunning != true,
            "Cancelling the native duration form preserves its saved duration and paused state")
        state.back(); await settle()
        try expect(state.route == route, "Leaving the Task inspector restores the capture-card destination")
        hosting = await installCard(state: state, capture: capture, window: window)
        try await cardAction(capture, title: "Start focus", id: "task-focus-menu-\(capture.id.uuidString)", window: window)
        try expect(capture.taskPlanning?.focusSession?.isRunning == true, "The native More Start action starts the persisted focus session")
        try await cardAction(capture, title: "Minimize capture", window: window)
        let minimizedMenu = try await cardMenu(capture, window: window)
        let minimizedPause = try await moreAction(minimizedMenu, title: "Pause focus", id: "task-focus-menu-\(capture.id.uuidString)")
        try expect(capture.isMinimized, "A minimized running capture retains its enabled native More Pause action")
        try snapshot(hosting, at: evidence.appendingPathComponent("task-running-minimized-380.png"))
        try minimizedPause()
        await settle()
        let pausedSeconds = capture.taskPlanning?.focusSession?.remainingSeconds ?? 0
        try expect(capture.taskPlanning?.focusSession?.isRunning == false
            && pausedSeconds > 0 && pausedSeconds < 120,
            "Minimized task Pause stores elapsed remaining time without completing the task")
        let pausedStore = try CaptureStore(root: state.store.root)
        let persistedPaused = pausedStore.captures.first { $0.id == capture.id }
        try expect(persistedPaused?.isMinimized == true && persistedPaused?.isCompleted == false
            && persistedPaused?.taskPlanning?.effortMinutes == 2
            && persistedPaused?.taskPlanning?.focusSession?.isRunning == false
            && persistedPaused?.taskPlanning?.focusSession?.remainingSeconds == pausedSeconds,
            "Restart restores the exact paused remaining time and saved minimization")
        try await cardAction(capture, title: "Expand capture", window: window)
        try expect(!capture.isCompleted && capture.reminderAt == nil, "Focus controls do not complete work or create a reminder")
        try await checkNarrowTask(state: state, capture: capture, window: window, evidence: evidence)
        hosting = await installCard(state: state, capture: capture, window: window)
        let workday = CaptureCalendar.dayString(Date().addingTimeInterval(2 * 86_400))
        try expect(state.scheduleTask(capture, day: workday, time: "09:30"), "Saved schedule fixture commits")
        hosting = try await openInspector(state: state, capture: capture, focus: "task", window: window)
        guard let scheduleDraft = state.selectedDraft,
              let plannedTime = try await find(label: "Time (optional)").object as? NSTextField else {
            throw missing("Actual Task inspector schedule field")
        }
        _ = plannedTime.scrollToVisible(plannedTime.bounds); await settle()
        try expect(plannedTime.stringValue == "09:30", "Opening the Task inspector shows the persisted local work time")
        try await type("10:45", label: "Time (optional)")
        try expect(scheduleDraft.planning.plannedTime == "10:45" && scheduleDraft.hasChanges
            && capture.taskPlanning?.plannedDay == workday && capture.taskPlanning?.plannedTime == "09:30",
            "Inline schedule edits remain a draft until the Detail Save action")
        state.back(); await settle()
        hosting = await installCard(state: state, capture: capture, window: window)
        hosting = try await openInspector(state: state, capture: capture, focus: "task", window: window)
        try expect(state.selectedDraft === scheduleDraft && scheduleDraft.planning.plannedTime == "10:45"
            && capture.taskPlanning?.plannedTime == "09:30",
            "Leaving and reopening the actual inspector retains the unfinished schedule without changing the saved plan")
        let restoredTime = try await find(label: "Time (optional)")
        if let field = restoredTime.object as? NSTextField { _ = field.scrollToVisible(field.bounds); await settle() }
        try await type("09:30", label: "Time (optional)")
        try expect(scheduleDraft.planning.plannedTime == capture.taskPlanning?.plannedTime,
            "Restoring the native schedule field to its original value abandons only that pending time edit")
        state.back(); await settle()
        hosting = await installCard(state: state, capture: capture, window: window)
        try snapshot(hosting, at: evidence.appendingPathComponent("task-after-conversion-380.png"))

        try expect(capture.pasteHistory.isEmpty, "A capture begins without fabricated paste history")
        try checkNoManualPasteAddition(context: "The task card")
        let manual = try state.store.recordPasteDestination(for: capture,
            applicationName: "Fictional proofing tool", at: capture.capturedAt.addingTimeInterval(1))
        // Seed historical confirmed evidence directly in this fictional fixture.
        // The user-facing record API remains unable to fabricate confirmation.
        let confirmed = CapturePasteEvent(applicationName: "Notes",
            applicationBundleIdentifier: "com.apple.Notes", recordedAt: capture.capturedAt.addingTimeInterval(2),
            evidence: .confirmed)
        capture.setPasteHistory(capture.pasteHistory + [confirmed])
        try state.store.save(captures: [capture])
        let existingHistory = capture.pasteHistory
        let existingSnapshot = try encodedSnapshot(capture)
        hosting = try await openInspector(state: state, capture: capture, focus: "details", window: window)
        try await press(id: "capture-trail-\(capture.id.uuidString)")
        for (index, visible) in NSApp.windows.filter(\.isVisible).enumerated() {
            if let content = visible.contentView { try snapshot(content, at: evidence.appendingPathComponent("trail-history-window-\(index).png")) }
        }
        try checkNoManualPasteAddition(context: "The content-trail history")
        try expect(allNodes().contains { $0.label == CaptureSourcePresentation.origin(for: capture).name },
            "Opening the content trail still displays the capture's recorded source")
        try expect(allNodes().contains { $0.label?.contains("Recorded by you") == true }
            && allNodes().contains { $0.label?.contains("Confirmed paste") == true },
            "History retains both legacy manual and confirmed evidence labels")
        try expect(capture.pasteHistory == existingHistory && (try encodedSnapshot(capture)) == existingSnapshot,
            "Viewing history does not add, remove or rewrite existing capture receipts")
        try await press(label: "Close content trail")
        let reopened = try CaptureStore(root: state.store.root)
        guard let persisted = reopened.captures.first(where: { $0.id == capture.id }) else {
            throw missing("Persisted read-only trail fixture")
        }
        try expect(persisted.pasteHistory == existingHistory && (try encodedSnapshot(persisted)) == existingSnapshot,
            "Opening and closing history leaves the complete persisted capture record untouched")

        try await press(id: "capture-trail-\(capture.id.uuidString)")
        try expect(!allNodes().contains { $0.label == "Remove recorded paste to Notes" },
            "Confirmed evidence cannot be removed through the manual receipt action")
        try await press(label: "Remove recorded paste to Fictional proofing tool")
        try expect(capture.pasteHistory == [confirmed] && !capture.pasteHistory.contains(manual),
            "Removing an old manual receipt preserves the confirmed paste")
        _ = try await find(id: "capture-trail-success")
        try checkNoManualPasteAddition(context: "The history after a manual receipt removal")
        try await press(label: "Close content trail")
        let remainingHistory = capture.pasteHistory
        state.back(); await settle()
        hosting = await installCard(state: state, capture: capture, window: window)
        let writesBeforeCopy = clipboardWrites().count
        try await cardAction(capture, title: "Copy", id: CaptureCopyButton.accessibilityIdentifier(for: [capture]), window: window)
        try expect(clipboardWrites().count == writesBeforeCopy + 1
            && clipboardWrites().last?.items == [.text(original.originalText ?? "")],
            "The card's native More Copy action copies its original content exactly once")
        try expect(capture.pasteHistory == remainingHistory,
            "Copying content does not fabricate a paste destination receipt")
        window.setContentSize(NSSize(width: 1000, height: 700)); await settle()
        try expect(capture.pasteHistory == remainingHistory && capture.isTask && !capture.isCompleted,
            "Expanding the card preserves task and provenance state")
        try snapshot(hosting, at: evidence.appendingPathComponent("task-expanded-1000.png"))
        window.setContentSize(NSSize(width: 380, height: 430)); await settle()
        try expect(window.contentLayoutRect.width == 380, "Resizing back restores compact content width")

        for (minimized, showsCopy) in [(false, true), (true, true), (false, false)] {
            if capture.isMinimized != minimized { state.toggleMinimized(capture) }
            _ = await installCard(state: state, capture: capture, window: window, showsCopy: showsCopy)
            try await cardAction(capture, title: "Move to Recently Deleted", window: window)
            try expect(state.pendingRemoval === capture && state.store.captures.contains { $0 === capture },
                "The native More removal action only requests confirmation; minimized=\(minimized), copy=\(showsCopy)")
            state.pendingRemoval = nil
            await settle()
            try expect(state.store.captures.contains { $0 === capture } && capture.deletedAt == nil,
                "Cancelling removal keeps the capture intact")
        }
        let otherIDs = Set(state.store.captures.map(\.id)).subtracting([capture.id])
        try await cardAction(capture, title: "Move to Recently Deleted", window: window)
        state.confirmRemoval()
        for _ in 0..<12 {
            if state.removingCaptureID == nil && !state.store.captures.contains(where: { $0.id == capture.id }) { break }
            await settle()
        }
        try expect(Set(state.store.captures.map(\.id)) == otherIDs
            && state.store.trashedCaptures.contains { $0.id == capture.id } && state.canUndoRemoval,
            "Confirming native-menu removal moves only the selected record to recoverable trash")
        await state.undoLastRemoval()
        await settle()
        let restored = state.store.captures.first { $0.id == capture.id }
        try expect(restored?.originalText == original.originalText && restored?.isTask == true
            && restored?.pasteHistory == remainingHistory && restored?.deletedAt == nil
            && !state.store.trashedCaptures.contains { $0.id == capture.id },
            "Undo restores the removed task with its original content and remaining confirmed provenance")
    }

    @MainActor private static func checkNarrowTask(state: AppState, capture: Capture,
                                                 window: NSWindow, evidence: URL) async throws {
        let previousPlanning = capture.taskPlanning ?? TaskPlanning()
        let previousPinned = capture.isPinned
        let selection = CaptionSelection()
        var highPriority = previousPlanning; highPriority.priority = .high
        try state.store.setTaskPlanning(capture, planning: highPriority)
        try state.store.setOrganization(capture, pinned: true, projectName: capture.projectName)
        for width: CGFloat in [260, 320] {
            window.setContentSize(NSSize(width: width, height: 640))
            let hosting = await install(AnyView(ScrollView {
                CaptureRow(state: state, capture: capture, featured: false).padding(12)
            }.environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 2))
                .environment(\.captionSelection, selection)
                .background(Palette.background)), in: window)
            let card = try await find(id: "capture-card-\(capture.id.uuidString)")
            try expect(card.interactionFrame.width > 0 && card.interactionFrame.height > 0
                && window.frame.insetBy(dx: -1, dy: -1).contains(card.interactionFrame),
                "Pinned high-priority task fits its \(Int(width))-point native card at 200%")
            for prefix in ["capture-open-", "capture-more-", "caption-select-", "capture-task-status-"] {
                let control = try await find(id: prefix + capture.id.uuidString)
                try expect(control.interactionFrame.width >= 31.5 && control.interactionFrame.height >= 31.5
                    && card.interactionFrame.insetBy(dx: -1, dy: -1).contains(control.interactionFrame),
                    "The \(prefix) action remains 32 points and inside the narrow enlarged task")
            }
            let title = try await find(id: "capture-open-\(capture.id.uuidString)")
            try expect(title.interactionFrame.width >= 120,
                "Narrow enlarged task keeps at least 120 points for its readable title")
            let priority = try await find(id: "task-priority-tag-\(capture.id.uuidString)")
            try expect(priority.interactionFrame.width > 0 && priority.interactionFrame.height > 0
                && card.interactionFrame.insetBy(dx: -1, dy: -1).contains(priority.interactionFrame),
                "High priority keeps a visible native label alongside project assignment")
            let route = state.route
            try await press(id: "caption-select-\(capture.id.uuidString)")
            try expect(selection.selectedIDs == [capture.id] && state.route == route,
                "The independent native selection control selects the narrow task without opening it")
            try await press(id: "caption-select-\(capture.id.uuidString)")
            try expect(selection.selectedIDs.isEmpty && state.route == route,
                "Deselecting the narrow task preserves its current destination")
            for prefix in ["capture-copy-", "capture-trash-", "capture-trail-"] {
                try expect(!nodes(hosting).contains { $0.identifier == prefix + capture.id.uuidString },
                    "Secondary action \(prefix) is not duplicated across the narrow content area")
            }
            for prefix in ["task-focus-duration-", "task-focus-play-"] {
                let id = prefix + capture.id.uuidString
                if EnvironmentValues().daBinWorkspaceStyle.usesRoundedSurfaces {
                    let control = try await find(id: id)
                    try expect(card.interactionFrame.insetBy(dx: -1, dy: -1).contains(control.interactionFrame)
                               && control.interactionFrame.width >= 25 && control.interactionFrame.height >= 24,
                               "The compact Bubble task keeps its \(prefix) button accessible inside the card")
                } else {
                    try expect(!nodes(hosting).contains { $0.identifier == id },
                               "The narrow Classic task keeps its \(prefix) action in More")
                }
            }
            let menu = try await cardMenu(capture, window: window)
            _ = try await moreAction(menu, title: "Copy", id: CaptureCopyButton.accessibilityIdentifier(for: [capture]))
            _ = try await moreAction(menu, title: "Source and file details")
            _ = try await moreAction(menu, title: "Focus and schedule task")
            _ = try await moreAction(menu, title: "Resume focus", id: "task-focus-menu-\(capture.id.uuidString)")
            _ = try await moreAction(menu, title: "Move to Recently Deleted")
            switch menu {
            case .classic(let native):
                try expect(menuItems(native).contains { $0.title == "File to project" && $0.isEnabled && !$0.isHidden && $0.submenu != nil },
                           "The narrow Classic More menu retains its native project-assignment submenu")
            case .bubble:
                try await bubbleMenuPage("Organize")
                try expect(try await bubbleMenuButton(DaBinMenuHeading.projectChoice.rawValue).press(), "Open the Bubble project choices")
                await settle()
                let originalProject = capture.projectName
                try expect(try await bubbleMenuButton(originalProject ?? "Unfiled").press(), "Choose the task’s current project in the actual submenu")
                await settle()
                try expect(capture.projectName == originalProject && !allNodes().contains { $0.identifier == "bubble-action-menu" },
                           "Filing from the narrow Bubble menu returns to the same card")
            }
            try expect(capture.isPinned && capture.taskPlanning?.priority == .high
                && capture.taskPlanning?.focusSession == previousPlanning.focusSession,
                "Narrow reflow preserves pin, priority and the exact paused focus session")
            try snapshot(hosting, at: evidence.appendingPathComponent("task-pinned-high-\(Int(width))-200.png"))
        }
        try state.store.setTaskPlanning(capture, planning: previousPlanning)
        try state.store.setOrganization(capture, pinned: previousPinned, projectName: capture.projectName)
        window.setContentSize(NSSize(width: 380, height: 430)); await settle()
    }

    private static func checkBoardDeletion(root: URL, defaults: UserDefaults) async throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let app = ApplicationCoordinator(store: store, defaults: defaults, notificationClient: RedesignReminderClient())
        defer { app.shutdown() }
        let state = app.state
        let panel = app.corners.board
        let host = app.corners.captureHostingView
        let target = try store.capture(text: "A disposable caption")[0]
        let other = try store.createTask(text: "Keep this task")
        state.openCapture(other.id)
        let draft = state.selectedDraft!
        draft.commentComposer = "Still writing this reply"
        state.newTaskDraft.text = "Unfinished second task"
        state.openDaily()
        state.isBoardVisible = true
        app.corners.appFrame.setVisible(true)
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        await settle()

        func clickControl(_ id: String) async throws {
            let target = try await find(id: id)
            try click(target.interactionFrame, in: panel)
            await settle()
        }
        func answer(_ title: String) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            var confirmation: (NSWindow, NSButton)?
            while ContinuousClock.now < deadline {
                if let sheet = panel.attachedSheet, let content = sheet.contentView,
                   let button = nodes(content).compactMap({ $0.object as? NSButton }).first(where: {
                       $0.title == title && $0.window === sheet && $0.isEnabled && $0.cell?.isEnabled != false
                           && $0.action != nil && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                   }) {
                    confirmation = (sheet, button)
                    break
                }
                try await Task.sleep(for: .milliseconds(35))
            }
            guard let (sheet, button) = confirmation else { throw missing("Enabled confirmation button " + title) }
            button.performClick(nil)
            let dismissal = ContinuousClock.now + .seconds(3)
            while (panel.attachedSheet === sheet || sheet.isVisible) && ContinuousClock.now < dismissal {
                try await Task.sleep(for: .milliseconds(35))
            }
            try expect(panel.attachedSheet !== sheet && !sheet.isVisible, "The \(title) button dismisses its own sheet")
            await settle()
        }

        try await clickControl("caption-select-" + target.id.uuidString)
        try await clickControl("caption-delete-selected")
        try await answer("Cancel")
        try expect(state.pendingCardManagement == nil && store.trashedCaptures.isEmpty, "Cancel keeps the selected card")
        try await clickControl("caption-delete-selected")
        try await answer("Delete")
        for _ in 0..<10 where !store.trashedCaptures.contains(where: { $0.id == target.id }) { await settle() }
        try expect(store.captures.map(\.id) == [other.id] && store.trashedCaptures.map(\.id) == [target.id],
                   "Clicking the confirmation moves only the intended card")
        try expect(draft.commentComposer == "Still writing this reply" && state.newTaskDraft.text == "Unfinished second task",
                   "Both unrelated drafts survive the confirmation")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopened.cancelArchiveRepair() }
        try expect(reopened.trashedCaptures.map(\.id) == [target.id], "The deletion survives an archive reopen")
        state.showTrash()
        await settle()
        try await clickControl("trash-restore-" + target.id.uuidString)
        for _ in 0..<10 where !store.trashedCaptures.isEmpty { await settle() }
        try expect(store.trashedCaptures.isEmpty && store.captures.contains { $0.id == target.id },
                   "The native Recently Deleted restore button returns the same card")
        state.openCapture(target.id)
        let restored = state.selectedCapture!
        state.selectedDraft?.commentComposer = "Unposted reply on the card being deleted"
        state.requestRemoval(restored)
        await settle()
        guard let warning = panel.attachedSheet?.contentView else { throw missing("single-card confirmation") }
        try expect(nodes(warning).contains { $0.label?.contains("Unsaved edits on this card or its attachments will be discarded") == true },
                   "Single-card deletion explains the effect on unfinished edits before committing")
        try await answer("Move to Recently Deleted")
        for _ in 0..<10 where !store.trashedCaptures.contains(where: { $0.id == target.id }) { await settle() }
        state.persistDrafts()
        try expect(store.trashedCaptures.map(\.id) == [target.id], "The single-card confirmation deletes its intended card")
        guard let recoveredDrafts = DraftArchive(root: root).load() else { throw missing("Saved draft archive after deletion") }
        try expect(!recoveredDrafts.details.contains { $0.captureID == target.id }, "Deleting a card discards its unfinished edits")
        try expect(recoveredDrafts.details.contains { $0.captureID == other.id && $0.commentComposer == "Still writing this reply" },
                   "The unrelated card’s unfinished reply survives on disk")
        try expect(draft.commentComposer == "Still writing this reply" && state.newTaskDraft.text == "Unfinished second task",
                   "The unrelated reply and unfinished task survive in memory")
        try expect(host.window === panel, "The production host survives cancel, delete and restore")
    }

    private static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-Redesign-\(UUID())")
        let suite = "DaBinRedesign.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        var clipboardPayloads: [CaptureClipboardPayload] = []
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: RedesignReminderClient()),
            captureClipboard: CaptureClipboardService(writer: { clipboardPayloads.append($0); return true }))
        let evidence = URL(fileURLWithPath: files.currentDirectoryPath)
            .appendingPathComponent("build/qa/redesign-interactions", isDirectory: true)
        try files.createDirectory(at: evidence, withIntermediateDirectories: true)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 380, height: 430),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        NSApp.activate(ignoringOtherApps: true)
        try await checkWorkspaceSizeFields(in: window)
        try await checkProjectPicker(state: state, window: window, evidence: evidence)
        try await checkCapture(state: state, window: window, evidence: evidence,
                               clipboardWrites: { clipboardPayloads })
        window.orderOut(nil)
        try await checkBoardDeletion(root: root.appendingPathComponent("Confirmations"), defaults: defaults)
        state.isBoardVisible = false
        print("PASS: \(checks) native redesign interaction checks")
        print("Redesign screenshots: \(evidence.path)")
    }
}
