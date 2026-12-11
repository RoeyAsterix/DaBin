import AppKit
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class SearchInputReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { fatalError("Search input QA must not request notification permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// The unrelated editable control has its own Paste action, which deliberately
/// never consults the general clipboard. Production Search must defer to it.
@MainActor private final class SearchInputEditorProbe: NSTextView {
    var pastes = 0
    var pasteValidations = 0
    var keyEvents = 0
    var equivalents = 0
    override func paste(_ sender: Any?) { pastes += 1 }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        // NSTextView's standard Paste validation reads NSPasteboard.general.
        // This probe has a deliberately private Paste action instead.
        if item.action == #selector(NSText.paste(_:)) { pasteValidations += 1; return true }
        return super.validateUserInterfaceItem(item)
    }
    override func keyDown(with event: NSEvent) { keyEvents += 1; super.keyDown(with: event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        equivalents += 1
        // Receiving this own-process event is the routing assertion. Execute
        // the probe's private action instead of NSTextView's clipboard reader.
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v" {
            paste(nil); return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor private struct SearchInputAX {
    let object: NSObject
    func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), value("accessibilityDescription")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var identifier: String? { value("accessibilityIdentifier") as? String }
    var role: String { value("accessibilityRole") as? String ?? "" }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return true }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var frame: NSRect {
        if let cell = object as? NSCell, let control = cell.controlView, let window = control.window {
            return window.convertToScreen(control.convert(control.bounds, to: nil))
        }
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var children: [Any] {
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let children = value(name) as? [Any] { result += children }
        }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
}

/// Actual production controller, panel, host and Search field editor. Native
/// key events stay in this process; paste fallback reads a named private
/// pasteboard. No global events, personal store, user clipboard, network or
/// permission prompts. Lack of native focus is a failure, never a skipped pass.
@main @MainActor private final class SearchInputTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static var timestamp: TimeInterval = 10_000
    private static var lastKeyDown: NSEvent?
    private static var lastHitTarget = "No pointer event dispatched"
    private static var lastHiddenPanelStack = ""
    private static var requestedScreen: NSScreen?
    private static var displayViolations = Set<String>()
    private static var searchFocusTrace: [String] = []
    private static var searchFocusObservers: [NSObjectProtocol] = []
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = SearchInputTests()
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
            catch { result = 1; fputs("Search input QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: SearchInputTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "SearchInputTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message + "; last hit: " + lastHitTarget + lastHiddenPanelStack])
    }
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw failure(message) }
    }
    private static func displayID(_ screen: NSScreen?) -> CGDirectDisplayID? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    private static func seedBoardPlacement(_ defaults: UserDefaults) {
        guard let screen = requestedScreen else { return }
        let frame = screen.visibleFrame
        defaults.set([Double(frame.midX - 200), Double(frame.maxY - 24)], forKey: CornerController.boardPlacementKey)
    }

    private static func fixtureTheme(_ defaults: UserDefaults) -> ThemeSettings {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["DABIN_QA_WORKSPACE_STYLE"], let style = WorkspaceStyle(rawValue: raw) else {
            return ThemeSettings(defaults: defaults)
        }
        let theme = ThemeSettings(defaults: defaults, offersBubbleStyle: true)
        theme.setWorkspaceStyle(style)
        if let mode = environment["DABIN_QA_COLOR_SCHEME"] { theme.setDarkMode(mode == "dark") }
        print("THEME: native keyboard/search \(style.rawValue), \(theme.darkModeEnabled ? "dark" : "light")")
        return theme
    }
    private static func checkOwnWindows() throws {
        guard let screen = requestedScreen, let id = displayID(screen) else { return }
        for window in NSApp.windows where window.isVisible && window.windowNumber > 0 {
            if displayID(window.screen) != id {
                displayViolations.insert("window \(window.windowNumber), display \(String(describing: displayID(window.screen))), frame \(window.frame)")
            }
        }
        guard displayViolations.isEmpty else {
            throw failure("Built-in display \(id) scope escaped: \(displayViolations.sorted())")
        }
    }
    private static func settle(_ milliseconds: Int = 100) async {
        await Task.yield(); try? await Task.sleep(for: .milliseconds(milliseconds))
    }
    private static func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { await settle(30) }
        try expect(condition(), message)
    }
    private static func textFields(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { textFields(in: $0) }
    }
    private static func searchField(_ controller: CornerController) throws -> NSTextField {
        guard let field = textFields(in: controller.captureHostingView).first(where: {
            $0.isEditable && BoardView.isWorkspaceSearchPrompt($0.placeholderString)
        }) else { throw failure("Production Search has no mounted native query NSTextField") }
        return field
    }
    private static func hasSearchEditor(_ controller: CornerController) -> Bool {
        guard let field = try? searchField(controller), let editor = field.currentEditor() as? NSTextView else { return false }
        return editor.isFieldEditor && controller.board.firstResponder === editor
    }
    private static func searchFocusDiagnostic(_ controller: CornerController) -> String {
        let hostState = Mirror(reflecting: controller.captureHostingView).children.compactMap { child -> String? in
            guard let label = child.label, ["pendingSearchFocus", "searchFocusQueued"].contains(label) else { return nil }
            return "\(label)=\(child.value)"
        }.joined(separator: ", ")
        let field = try? searchField(controller)
        let editor = field?.currentEditor() as? NSTextView
        let responder = controller.board.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nil"
        return "host={\(hostState.isEmpty ? "private focus state unavailable to Mirror" : hostState)}"
            + "; active=\(NSApp.isActive), keyWindow=\(NSApp.keyWindow?.windowNumber ?? -1), board=\(controller.board.windowNumber), visible=\(controller.board.isVisible), key=\(controller.board.isKeyWindow)"
            + "; fieldMounted=\(field != nil), fieldHidden=\(field?.isHiddenOrHasHiddenAncestor ?? true), fieldEnabled=\(field?.isEnabled ?? false), editorPresent=\(editor != nil), ownsEditor=\(hasSearchEditor(controller)), responder=\(responder)"
            + "; navigationBlocked=\(controller.state.isNavigationBlocked), windowInteractionBlocked=\(controller.state.navigationWindowInteractionBlocked), zoomInteracting=\(controller.state.workspaceZoom.isInteracting)"
            + "; sheet=\(controller.board.attachedSheet != nil), modal=\(NSApp.modalWindow != nil), tutorial=\(controller.state.isTutorialPresented), archiveBusy=\(controller.state.isArchiveOperationRunning)"
            + "; route=\(controller.state.route), focusRequest=\(controller.state.globalSearchFocusRequest), queryLength=\(controller.state.query.count)"
    }
    private static func stopSearchFocusTrace() {
        searchFocusObservers.forEach(NotificationCenter.default.removeObserver)
        searchFocusObservers.removeAll()
    }
    private static func startSearchFocusTrace(_ controller: CornerController) {
        stopSearchFocusTrace()
        searchFocusTrace = ["Before Clear: \(searchFocusDiagnostic(controller))"]
        let started = ProcessInfo.processInfo.systemUptime
        let names = [NSControl.textDidBeginEditingNotification, NSControl.textDidEndEditingNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification]
        searchFocusObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak controller] notification in
                MainActor.assumeIsolated {
                    guard let controller else { return }
                    let ownControl = (notification.object as? NSView)?.window === controller.board
                    let ownWindow = notification.object as? NSWindow === controller.board
                    let ownApplication = notification.object as? NSApplication === NSApp
                    guard ownControl || ownWindow || ownApplication else { return }
                    let elapsed = ProcessInfo.processInfo.systemUptime - started
                    if searchFocusTrace.count >= 24 { searchFocusTrace.remove(at: 1) }
                    searchFocusTrace.append("\(String(format: "%.4f", elapsed))s \(notification.name.rawValue): \(searchFocusDiagnostic(controller))")
                    if name == NSWindow.didResignKeyNotification && !controller.board.isVisible {
                        lastHiddenPanelStack = "\nHidden panel call stack: " + Thread.callStackSymbols.prefix(48).joined(separator: "\n")
                    }
                }
            }
        }
    }
    private static func requireSearchFocus(_ controller: CornerController, _ context: String) async throws {
        try checkOwnWindows()
        let deadline = Date().addingTimeInterval(5)
        while !hasSearchEditor(controller), Date() < deadline { await settle(30) }
        try expect(hasSearchEditor(controller),
                   "\(context) focuses the mounted production Search field editor; \(searchFocusDiagnostic(controller)); Clear events=\(searchFocusTrace)")
        try expect(NSApp.isActive && NSApp.keyWindow === controller.board && controller.board.isKeyWindow,
                   "\(context) owns real native keyboard focus; \(searchFocusDiagnostic(controller)); Clear events=\(searchFocusTrace)")
    }
    private static func sendKey(_ window: NSWindow, text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        timestamp += 1
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            if type == .keyDown { lastKeyDown = event }
            NSApp.sendEvent(event)
        }
    }
    private static func key(_ window: NSWindow, text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) async {
        sendKey(window, text: text, code: code, modifiers: modifiers)
        await settle(45)
    }
    private static func type(_ text: String, in controller: CornerController) async throws {
        // Character events exercise AppKit's text-input path and SwiftUI's
        // binding; no AppState query assignment or direct insertText shortcut.
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
            "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
            "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
            "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49
        ]
        for character in text {
            guard let code = codes[character] else { throw failure("No real ANSI key code for fixture character \(character)") }
            await key(controller.board, text: String(character), code: code)
        }
        await settle()
    }
    private static func nodes(in root: NSView) -> [SearchInputAX] {
        root.layoutSubtreeIfNeeded()
        var result: [SearchInputAX] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 40, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = SearchInputAX(object: object)
            result.append(node)
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return result
    }
    /// A moving menu can expose both the incoming row and a clipped outgoing row.
    /// Keep the largest visible intersection and wait for its position to settle.
    private static func visibleControl(_ identifier: String, in controller: CornerController,
                                       requireButton: Bool = false) async throws -> (SearchInputAX, NSRect) {
        let window = controller.board, host = controller.captureHostingView
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var lastFrame = NSRect.zero, stableSince = ContinuousClock.now, observed = ""
        while ContinuousClock.now < deadline {
            guard let root = window.contentView else { throw failure("Fixture window has no content view") }
            let content = window.convertToScreen(root.convert(root.visibleRect, to: nil))
            let viewport = window.convertToScreen(host.convert(host.visibleRect, to: nil)).intersection(content)
            let candidates = nodes(in: host).filter { $0.identifier == identifier }
            let visible = candidates.compactMap { node -> (SearchInputAX, NSRect)? in
                guard !requireButton || (node.role == "AXButton" && node.isEnabled) else { return nil }
                let clipped = viewport.intersection(node.frame)
                guard !clipped.isNull, clipped.width >= 4, clipped.height >= 4 else { return nil }
                return (node, clipped)
            }.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
            if let visible {
                if visible.1 != lastFrame { lastFrame = visible.1; stableSince = .now }
                if stableSince.duration(to: .now) >= .milliseconds(120) { return visible }
            } else { lastFrame = .zero }
            observed = "viewport=\(viewport) candidates=\(candidates.map { "\($0.role) \($0.frame)" })"
            await settle(30)
        }
        throw failure("\(identifier) has no stable visible target. \(observed); \(searchFocusDiagnostic(controller))")
    }
    private static func control(_ identifier: String, in controller: CornerController) async throws -> SearchInputAX {
        try await visibleControl(identifier, in: controller).0
    }
    /// Dispatch through the production window and its complete content-view
    /// hit path. A tracking button can dequeue this own-window mouse-up itself.
    private static func click(_ screenPoint: NSPoint, in controller: CornerController,
                              context: String, queryField: NSTextField? = nil,
                              afterMouseUp: (() -> Void)? = nil) async throws {
        let window = controller.board
        if let screen = requestedScreen {
            try expect(displayID(window.screen) == displayID(screen) && screen.frame.contains(screenPoint),
                       "\(context) dispatches only on the chosen built-in display \(String(describing: displayID(screen)))")
            try checkOwnWindows()
        }
        guard let root = window.contentView else { throw failure("\(context) has no window content view") }
        let point = window.convertPoint(fromScreen: screenPoint)
        let local = root.convert(point, from: nil)
        let geometry = "point=\(screenPoint) local=\(local) bounds=\(root.bounds) board=\(window.frame)"
        try expect(root.bounds.contains(local), "\(context) click remains inside its own fixture window; \(geometry); \(searchFocusDiagnostic(controller))")
        let parentPoint = root.superview.map { $0.convert(point, from: nil) } ?? point
        guard let recipient = root.hitTest(parentPoint) else { throw failure("\(context) has no native hit-test recipient; \(geometry); \(searchFocusDiagnostic(controller))") }
        lastHitTarget = "\(context) recipient=\(Swift.type(of: recipient)) \(geometry) active=\(NSApp.isActive) key=\(window.isKeyWindow)"
        try expect(recipient.window === window, "\(context) resolves a hit recipient in the production panel; \(Swift.type(of: recipient)); \(geometry); \(searchFocusDiagnostic(controller))")
        if let queryField {
            let currentEditor = queryField.currentEditor()
            try expect(recipient === queryField || recipient.isDescendant(of: queryField)
                       || recipient === currentEditor,
                       "\(context) reaches the native query field/editor rather than chrome: \(Swift.type(of: recipient))")
        }
        timestamp += 1
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else { throw failure("Could not create \(context) click") }
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber, "\(context) drains only its own mouse-up")
            window.sendEvent(remaining)
        }
        afterMouseUp?()
        await settle(150)
    }
    private static func clickControl(_ identifier: String, in controller: CornerController) async throws {
        if identifier.hasPrefix("timeline-mode-") {
            let existing = nodes(in: controller.captureHostingView).compactMap(\.identifier)
            if existing.contains("orbit-view-menu") {
                // SwiftUI may retain the outgoing menu's accessibility rows until
                // its closing transition completes. Reopen the live menu before
                // targeting a row, as the user does for each independent change.
                try await wait("The previous view menu finished closing") {
                    !nodes(in: controller.captureHostingView).contains { $0.identifier == identifier }
                }
                try await clickControl("orbit-view-menu", in: controller)
            }
        }
        let (_, rect) = try await visibleControl(identifier, in: controller)
        try await click(NSPoint(x: rect.midX, y: rect.midY), in: controller, context: identifier)
    }
    private static func clickQuery(_ controller: CornerController, context: String,
                                   afterMouseUp: (() -> Void)? = nil) async throws {
        let field = try searchField(controller)
        let frame = controller.board.convertToScreen(field.convert(field.bounds, to: nil))
        try await click(NSPoint(x: frame.midX, y: frame.midY), in: controller, context: context, queryField: field, afterMouseUp: afterMouseUp)
        try await requireSearchFocus(controller, context)
    }
    private static func expectMatches(_ controller: CornerController, query: String, capture: Capture,
                                      context: String) throws {
        let matches = Set(controller.state.searchDateGroups.flatMap(\.captureEntries).filter(\.isMatch).map(\.id))
        try expect(controller.state.query == query && matches == [capture.id],
                   "\(context) updates real Search text and returns exactly its fictional capture; query=\(String(reflecting: controller.state.query)), matches=\(matches)")
    }
    private static func replaceQuery(_ text: String, in controller: CornerController) async throws {
        await key(controller.board, text: "a", code: 0, modifiers: .command)
        try await type(text, in: controller)
    }
    /// Human typing can arrive before an asynchronous focus handoff finishes.
    /// Keep the first key immediately adjacent to Command-K, then let pending
    /// focus work run before the remaining characters. Per-key settling would
    /// mask a handoff that selects or overwrites that first character.
    private static func checkRapidSearchCommandTyping(_ controller: CornerController, atlas: Capture) async throws {
        func editorDiagnostic() -> String {
            guard let editor = (try? searchField(controller))?.currentEditor() as? NSTextView else { return "no query editor" }
            return "text=\(String(reflecting: editor.string)), selection=\(NSStringFromRange(editor.selectedRange()))"
        }
        for delay in [0, 1, 10] {
            try await clear(controller)
            try await requireSearchFocus(controller, "Rapid Command-K fixture at \(delay) ms")
            let revision = controller.state.globalSearchFocusRequest
            sendKey(controller.board, text: "k", code: 40, modifiers: .command)
            sendKey(controller.board, text: "a", code: 0)
            let afterFirst = editorDiagnostic()
            await Task.yield()
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            let beforeRemainder = editorDiagnostic()
            let remainder: [(String, UInt16)] = [("t", 17), ("l", 37), ("a", 0), ("s", 1)]
            for (text, code) in remainder {
                sendKey(controller.board, text: text, code: code)
            }
            await settle(150)
            try expect(controller.state.globalSearchFocusRequest > revision,
                       "Rapid Command-K at \(delay) ms invokes the real production Search command")
            try expectMatches(controller, query: "atlas", capture: atlas,
                context: "Rapid Command-K typing at \(delay) ms retains every character; first: \(afterFirst); before remaining keys: \(beforeRemainder); final: \(editorDiagnostic())")
        }
    }
    private static func clear(_ controller: CornerController) async throws {
        startSearchFocusTrace(controller)
        let (clear, rect) = try await visibleControl("global-search-clear", in: controller, requireButton: true)
        try expect(clear.label == "Clear search", "The visible search action retains its native accessible name")
        try expect(clear.press(), "Clear search exposes its real native press action")
        try await wait("The production Clear search action clears the query; target=\(rect); \(searchFocusDiagnostic(controller))") {
            controller.state.query.isEmpty
        }
        searchFocusTrace.append("After Clear: \(searchFocusDiagnostic(controller))")
    }
    private static func loseFocus(_ controller: CornerController) throws {
        try expect(controller.board.makeFirstResponder(controller.captureHostingView), "Production host can receive non-editor focus")
        try expect(!hasSearchEditor(controller), "Paste regression starts without an active Search editor")
    }

    /// The focus request is made while AppKit cannot grant this panel keyboard
    /// ownership. A later native show/key transition must complete that same
    /// request even after its SwiftUI task has already finished while hidden.
    private static func checkDeferredSearchFocus(_ controller: CornerController, atlas: Capture) async throws {
        let state = controller.state
        let helper = DaBinPanel(contentRect: NSRect(x: controller.board.frame.minX + 20,
            y: controller.board.frame.minY + 20, width: 220, height: 90),
            styleMask: [.titled], backing: .buffered, defer: false)
        helper.isReleasedWhenClosed = false
        helper.level = .floating
        let helperField = NSTextField(string: "")
        helperField.frame = NSRect(x: 12, y: 25, width: 190, height: 24)
        helper.contentView?.addSubview(helperField)
        defer { helper.close() }

        func focusSnapshot() -> String {
            let key = NSApp.keyWindow.map { "\(Swift.type(of: $0))#\($0.windowNumber)" } ?? "nil"
            return "board#\(controller.board.windowNumber) visible=\(controller.board.isVisible) key=\(controller.board.isKeyWindow)"
                + "; helper#\(helper.windowNumber) visible=\(helper.isVisible) key=\(helper.isKeyWindow)"
                + "; application active=\(NSApp.isActive) keyWindow=\(key) queryEditor=\(hasSearchEditor(controller))"
                + "; focusRequest=\(state.globalSearchFocusRequest) route=\(state.route)"
        }
        var focusEvents: [String] = []
        let observationStart = ProcessInfo.processInfo.systemUptime
        let focusObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    guard let window = notification.object as? NSWindow,
                          window === controller.board || window === helper else { return }
                    let elapsed = ProcessInfo.processInfo.systemUptime - observationStart
                    focusEvents.append("\(String(format: "%.4f", elapsed))s \(name.rawValue) #\(window.windowNumber): \(focusSnapshot())")
                }
            }
        }
        defer { focusObservers.forEach(NotificationCenter.default.removeObserver) }

        controller.board.orderOut(nil)
        helper.makeKeyAndOrderFront(nil)
        try expect(helper.makeFirstResponder(helperField), "Hidden Search fixture gives its helper real native editor focus")
        await settle(100)
        try expect(!controller.board.isVisible && NSApp.keyWindow === helper && helper.isKeyWindow,
                   "Deferred Search focus starts with its production panel hidden and another native window key; \(focusSnapshot()); events=\(focusEvents)")
        let beforeRequest = state.globalSearchFocusRequest
        let beforeRequestSnapshot = focusSnapshot()
        state.performSearchCommand()
        await settle(250)
        try expect(state.globalSearchFocusRequest == beforeRequest + 1 && state.route == .search,
                   "Hidden Search receives exactly one explicit production focus request")
        try expect(!controller.board.isVisible && !controller.board.isKeyWindow
                   && NSApp.keyWindow === helper && helper.isKeyWindow,
                   "A hidden Search focus request does not show the panel or take the helper's keyboard ownership; before=\(beforeRequestSnapshot); after=\(focusSnapshot()); events=\(focusEvents)")
        // AppKit can discard a stale field editor while a window is detached.
        // Do this only after the initial request's queued SwiftUI work settles.
        try expect(controller.board.makeFirstResponder(nil), "Hidden panel releases its stale native responder")
        try expect(!hasSearchEditor(controller), "Hidden Search has no attached query editor before the key-ready transition")
        let consumedRequest = state.globalSearchFocusRequest
        controller.board.orderFront(nil)
        await settle(80)
        try expect(controller.board.isVisible && !controller.board.isKeyWindow
                   && NSApp.keyWindow === helper,
                   "Showing the existing Search panel alone does not take keyboard ownership")
        controller.board.makeKey()
        try await requireSearchFocus(controller, "Deferred hidden Search request when its native panel becomes key")
        try expect(state.globalSearchFocusRequest == consumedRequest,
                   "Native key readiness completes the original Search request without reopening or issuing another one")
        try await replaceQuery("atlas", in: controller)
        try expectMatches(controller, query: "atlas", capture: atlas, context: "Typing after deferred native Search focus")

        // A fulfilled request must not remain armed and steal another editor
        // when the host later lays out or its panel regains key status.
        let unrelated = NSTextView(frame: NSRect(x: 20, y: 20, width: 200, height: 40))
        unrelated.isEditable = true
        unrelated.string = "fixture"
        controller.captureHostingView.addSubview(unrelated)
        defer { unrelated.removeFromSuperview() }
        try expect(controller.board.makeFirstResponder(unrelated), "A different native editor takes focus after Search fulfillment")
        unrelated.setSelectedRange(NSRange(location: (unrelated.string as NSString).length, length: 0))
        controller.captureHostingView.needsLayout = true
        controller.captureHostingView.layoutSubtreeIfNeeded()
        await settle(150)
        try expect(controller.board.firstResponder === unrelated && !hasSearchEditor(controller),
                   "Ordinary host layout does not replay a fulfilled Search focus request")
        helper.makeKeyAndOrderFront(nil)
        try expect(helper.makeFirstResponder(helperField), "The helper retakes native key ownership after Search fulfillment")
        await settle(80)
        try expect(NSApp.keyWindow === helper && !controller.board.isKeyWindow,
                   "No pending Search request steals a later helper key transition")
        controller.board.makeKey()
        await settle(150)
        try expect(NSApp.keyWindow === controller.board && controller.board.firstResponder === unrelated,
                   "Returning key ownership preserves the unrelated native editor after Search fulfillment")
        await key(controller.board, text: "x", code: 7)
        try expect(unrelated.string == "fixturex" && state.query == "atlas",
                   "Real character input remains with the unrelated editor rather than a replayed Search request")
        try expect(state.globalSearchFocusRequest == consumedRequest,
                   "Layout and key-window changes create no extra Search focus commands")
        unrelated.removeFromSuperview()
    }

    /// Real Arrow events can request a row before its lazy group mounts. New
    /// Search intent must cancel that focus request rather than lose typing to it.
    private static func checkExplorerPendingFocusSearch(_ controller: CornerController,
                                                        theme: ThemeSettings, fixtures: [Capture],
                                                        atlas: Capture, nebula: Capture) async throws {
        let state = controller.state
        let originalStyle = theme.workspaceStyle
        let originalFrame = controller.board.frame
        defer {
            theme.setWorkspaceStyle(originalStyle)
            controller.board.setFrame(originalFrame, display: true)
        }
        theme.setWorkspaceStyle(.classic)
        let fixtureIDs = Set(fixtures.map { "capture:" + $0.id.uuidString })
        func viewport(in view: NSView) -> WorkspaceLazyViewportView? {
            if let candidate = view as? WorkspaceLazyViewportView,
               fixtureIDs.isSubset(of: Set(candidate.logicalRowIDs)),
               let scroll = candidate.scrollView, scroll.window === controller.board,
               !scroll.isHiddenOrHasHiddenAncestor { return candidate }
            return view.subviews.lazy.compactMap { viewport(in: $0) }.first
        }
        func requestUnmaterializedRow(_ context: String) async throws -> NSTextField {
            state.libraryProject = nil
            state.workspace.mode = .collection
            state.workspace.showsOrbitProjectBoard = false
            state.workspace.explorerGrouping = .type
            state.workspace.explorerShowsDailyFiles = false
            state.workspace.dateFilter = .anytime
            state.workspace.sourceApplication = nil
            state.workspace.originFilter = .all
            state.workspace.selectedCaptureID = nil
            state.workspaceViewport = nil
            state.filter = .text
            state.openLibrary()
            controller.openDaily()
            var frame = controller.board.frame
            frame.size = NSSize(width: 1_000, height: 600)
            if let screen = controller.board.screen?.visibleFrame {
                frame.origin = NSPoint(x: screen.midX - frame.width / 2, y: screen.midY - frame.height / 2)
            }
            controller.board.setFrame(frame, display: true)
            await settle(250)
            guard let column = viewport(in: controller.captureHostingView), let scroll = column.scrollView else {
                throw failure("\(context) has no real All Projects Explorer viewport")
            }
            let ordered = ExplorerQuery.sections(ExplorerQuery.items(state.store.captures, workspace: state.workspace,
                project: nil, filter: state.filter, pinnedOnly: false, query: ""),
                grouping: state.workspace.explorerGrouping).flatMap(\.captures)
            guard let origin = ordered.first(where: {
                column.materializedRows["capture:" + $0.id.uuidString]?.intersects(scroll.contentView.bounds) == true
            }) else { throw failure("\(context) has no actually visible Explorer row") }
            try await clickControl("workspace-item-" + origin.id.uuidString, in: controller)
            try expect(state.route == .library && state.workspace.selectedCaptureID == origin.id
                       && !(controller.board.firstResponder is NSTextView),
                       "\(context) starts with a real focused Explorer card")
            guard let originIndex = ordered.firstIndex(where: { $0.id == origin.id }),
                  let targetIndex = ordered.indices.first(where: {
                      $0 > originIndex && column.materializedRows["capture:" + ordered[$0].id.uuidString] == nil
                  }) else { throw failure("\(context) has no unmaterialized successor after its visible row") }
            let field = try searchField(controller)
            try expect(field.stringValue.isEmpty, "\(context) starts with the actual empty permanent Search field")
            let steps = targetIndex - originIndex
            try expect(steps > 0 && steps <= fixtures.count,
                       "\(context) uses a bounded logical Arrow destination outside the real mounted rows")
            // Deliberately do not yield or traverse AX between these events and
            // the new Search intent: doing so would fulfill the pending mount.
            for _ in 0..<steps { sendKey(controller.board, text: "\u{F701}", code: 125) }
            try expect(state.workspace.selectedCaptureID == ordered[targetIndex].id
                       && column.materializedRows["capture:" + ordered[targetIndex].id.uuidString] == nil,
                       "\(context) reaches an actual unmaterialized row using native Arrow events before Search takes over")
            return field
        }
        let entries: [(String, Int)] = [("Command-K", 0), ("empty-field click", 0),
            ("empty-field click after 1ms", 1), ("empty-field click after 10ms", 10),
            ("empty-field click after 30ms", 30), ("empty-field click with immediate first key", 0)]
        for (entry, delay) in entries {
            let field = try await requestUnmaterializedRow(entry)
            // Start each measured delay only after proving the native Arrow
            // destination is unmaterialized; never fabricate a focus state.
            if delay > 0 { await settle(delay) }
            if entry == "Command-K" {
                sendKey(controller.board, text: "k", code: 40, modifiers: .command)
                sendKey(controller.board, text: "a", code: 0)
                await Task.yield()
                let remainder: [(String, UInt16)] = [("t", 17), ("l", 37), ("a", 0), ("s", 1)]
                for (text, code) in remainder { sendKey(controller.board, text: text, code: code) }
            } else {
                if entry == "empty-field click with immediate first key" {
                    try await clickQuery(controller, context: "\(entry) beats pending Explorer focus", afterMouseUp: {
                        sendKey(controller.board, text: "a", code: 0)
                    })
                    try await type("tlas", in: controller)
                } else {
                    try await clickQuery(controller, context: "\(entry) beats pending Explorer focus")
                    try await type("atlas", in: controller)
                }
            }
            await settle(750)
            try await requireSearchFocus(controller, "\(entry) after pending Explorer focus settles")
            let afterPending = try searchField(controller)
            try expect(afterPending === field,
                       "\(entry) retains the exact permanent native Search field")
            try expectMatches(controller, query: "atlas", capture: atlas,
                             context: "\(entry) keeps every character after pending Explorer work")
            guard let editor = field.currentEditor() as? NSTextView else {
                throw failure("\(entry) lost the native Search field editor after settling")
            }
            try expect(editor.string == "atlas" && controller.board.firstResponder === editor,
                       "\(entry) leaves the actual query text and native focus in Search")
            try await clear(controller)
            try await requireSearchFocus(controller, "Clear after \(entry)")
            try await type("nebula", in: controller)
            await settle(750)
            try expectMatches(controller, query: "nebula", capture: nebula,
                             context: "Typing immediately after Clear following \(entry)")
            let result = try await control("search-select-" + nebula.id.uuidString, in: controller)
            try expect(result.press(), "\(entry) opens the exact matched capture through its real native action")
            await settle(150)
            try expect(state.route == .detail && state.selectedCapture?.id == nebula.id,
                       "\(entry) opens the requested result before checking native Back")
            try await clickControl("board-back", in: controller)
            try expect(state.route == .search && state.query == "nebula",
                       "\(entry) native Back restores the same Search session")
            try await requireSearchFocus(controller, "Back after \(entry)")
            let afterBack = try searchField(controller)
            try expect(afterBack === field,
                       "\(entry) Back retains the permanent native field identity")
            try await replaceQuery("atlas", in: controller)
            await settle(750)
            try expectMatches(controller, query: "atlas", capture: atlas,
                             context: "Actual typing after Back following \(entry)")
            try await clear(controller)
            try expect(state.route == .library && state.libraryProject == nil && state.query.isEmpty,
                       "\(entry) Clear restores the original All Projects Explorer")
        }
    }

    private static func checkNativeClickAndMatching(_ controller: CornerController,
                                                     atlas: Capture, nebula: Capture) async throws {
        let state = controller.state
        for route in [BoardRoute.inbox, .reminders, .library] {
            switch route {
            case .inbox: state.openInbox()
            case .reminders: state.showReminders()
            default: state.openLibrary()
            }
            controller.openDaily()
            await settle(200)
            try expect(state.route == route, "Native Search entry starts in \(route)")
            try await clickQuery(controller, context: "Permanent \(route) query entry")
            await key(controller.board, text: "\r", code: 36)
            try expect(state.route == .search, "Native Search entry opens Search from \(route)")
            try await requireSearchFocus(controller, "Clicked Search from \(route)")
            try await replaceQuery("atlas", in: controller)
            try expectMatches(controller, query: "atlas", capture: atlas, context: "Typing from \(route)")
            try loseFocus(controller)
            try await clickQuery(controller, context: "Query click after blur from \(route)")
            try await replaceQuery("nebula", in: controller)
            try expectMatches(controller, query: "nebula", capture: nebula, context: "Selection replacement from \(route)")
            await key(controller.board, text: "\u{7f}", code: 51)
            try expectMatches(controller, query: "nebul", capture: nebula, context: "Native Backspace from \(route)")
            try await type("a", in: controller)
            await key(controller.board, text: "\r", code: 36)
            try await requireSearchFocus(controller, "Return from \(route)")
            try expectMatches(controller, query: "nebula", capture: nebula, context: "Return preserves live matches from \(route)")
        }

        let result = try await control("search-select-\(nebula.id.uuidString)", in: controller)
        try expect(result.press(), "The exact live match exposes its native Open action")
        await settle(150)
        try expect(state.route == .detail && state.selectedCapture?.id == nebula.id,
                   "The exact live match's native Open action opens its production capture detail")
        try await clickControl("board-back", in: controller)
        try expect(state.route == .search, "Native Back returns from the matched capture to Search")
        try await clickQuery(controller, context: "Query click after Back from the matched capture")
        try expectMatches(controller, query: "nebula", capture: nebula, context: "Back restores the exact matching query")

        let originalZoom = state.workspaceZoom.factor
        defer { state.workspaceZoom.setFactor(originalZoom) }
        for factor in [CGFloat(0.75), 1, 1.5] {
            state.workspaceZoom.setFactor(factor)
            await settle(180)
            try expect(abs(state.workspaceZoom.factor - factor) < 0.000_001,
                       "Search click regression uses actual workspace scale \(factor)")
            try loseFocus(controller)
            try await clickQuery(controller, context: "Search field at workspace scale \(factor)")
            try await replaceQuery("atlas", in: controller)
            try expectMatches(controller, query: "atlas", capture: atlas, context: "Search at workspace scale \(factor)")
        }

        let helper = DaBinPanel(contentRect: NSRect(x: controller.board.frame.minX + 20,
            y: controller.board.frame.minY + 20, width: 220, height: 90),
            styleMask: [.titled], backing: .buffered, defer: false)
        helper.isReleasedWhenClosed = false
        helper.level = .floating
        let helperField = NSTextField(string: "")
        helperField.frame = NSRect(x: 12, y: 25, width: 190, height: 24)
        helper.contentView?.addSubview(helperField)
        defer { helper.close() }
        state.openInbox()
        await settle(150)
        helper.makeKeyAndOrderFront(nil)
        try expect(helper.makeFirstResponder(helperField), "A separate native helper field can own focus")
        await settle(100)
        try expect(NSApp.keyWindow === helper && helper.isKeyWindow && !controller.board.isKeyWindow,
                   "Search reentry starts with verified keyboard ownership in another native window")
        await key(helper, text: "x", code: 7)
        try expect((helperField.currentEditor() as? NSTextView)?.string == "x" && state.query == "atlas",
                   "Actual ordinary input reaches only the key helper window")
        try await clickQuery(controller, context: "Permanent Inbox query after another key window")
        try expect(state.route == .inbox, "Clicking the non-key Inbox query focuses its blank field without navigation")
        try await replaceQuery("atlas", in: controller)
        try expect(state.route == .search, "Typing into the non-key board's permanent field enters Search")
        try await requireSearchFocus(controller, "Permanent Search after another key window")
        try expectMatches(controller, query: "atlas", capture: atlas, context: "Permanent Search after native key-window reentry")
        helper.makeKeyAndOrderFront(nil)
        try expect(helper.makeFirstResponder(helperField), "The native helper retakes editable focus before a query click")
        await settle(100)
        try expect(NSApp.keyWindow === helper && helper.isKeyWindow && !controller.board.isKeyWindow,
                   "Direct query reentry starts with the other native window key")
        try await clickQuery(controller, context: "Search click after another key window")
        try await replaceQuery("nebula", in: controller)
        try expectMatches(controller, query: "nebula", capture: nebula, context: "Search after native key-window reentry")
        helper.close()

        if requestedScreen != nil {
            print("DISPLAY SCOPE: built-in only; cross-display movement intentionally excluded from this run.")
            return
        }
        let displays = NSScreen.screens
        if displays.count > 1 {
            func displayID(_ screen: NSScreen?) -> UInt32? {
                (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            }
            func moveBoard(to frame: NSRect, pointer: NSPoint) {
                // Use the same synchronous lifecycle as the real header drag.
                // It cancels pending layout and commits the destination before
                // the release watchdog or a delayed layout can restore it.
                controller.beginBoardDrag(pointer: NSPoint(x: controller.board.frame.midX,
                                                           y: controller.board.frame.maxY - 20))
                controller.board.setFrame(frame, display: true)
                controller.finishBoardDragIfReleased(pressedMouseButtons: 0, pointer: pointer)
            }
            let originalFrame = controller.board.frame
            guard let originalDisplayID = displayID(controller.board.screen),
                  let destination = displays.first(where: { displayID($0).map { $0 != originalDisplayID } == true }),
                  let destinationID = displayID(destination) else {
                throw failure("Cross-display Search requires distinct attached source and destination display IDs")
            }
            defer {
                moveBoard(to: originalFrame, pointer: NSPoint(x: originalFrame.midX, y: originalFrame.maxY - 20))
            }
            let fitted = BoardResizeGeometry.fitted(controller.board.frame, visible: destination.visibleFrame)
            moveBoard(to: fitted, pointer: NSPoint(x: fitted.midX, y: fitted.maxY - 20))
            var stableFrame: NSRect?
            var stableSince = ProcessInfo.processInfo.systemUptime
            try await wait("Search's real header drag settles on the other attached display with its correct frame and backing scale") {
                let frame = controller.board.frame
                let now = ProcessInfo.processInfo.systemUptime
                guard displayID(controller.board.screen) == destinationID,
                      destination.visibleFrame.contains(frame),
                      abs(controller.board.backingScaleFactor - destination.backingScaleFactor) < 0.01 else {
                    stableFrame = nil; stableSince = now
                    return false
                }
                if stableFrame != frame { stableFrame = frame; stableSince = now }
                // Observe stability through delayed native layout, rather than
                // accepting only the immediate setFrame result.
                return now - stableSince >= 0.5
            }
            print("DISPLAY: Search header drag source=\(originalDisplayID), destination=\(destinationID), frame=\(controller.board.frame), backingScale=\(controller.board.backingScaleFactor); stable for 0.5s")
            try loseFocus(controller)
            try await clickQuery(controller, context: "Search field after cross-display frame movement")
            try await replaceQuery("atlas", in: controller)
            try expectMatches(controller, query: "atlas", capture: atlas, context: "Search after cross-display frame movement")
        } else {
            print("NOT VERIFIED: Search click after cross-display movement requires a second attached display.")
        }
    }

    /// Every primary view keeps a real query editor before Search starts.
    /// The first character changes routes, so it must retain that same native
    /// field and its active editor while immediately following keys arrive.
    /// The displayed dates deliberately exclude both fictional matches: this
    /// remains global Search, with Back restoring the exact calendar context.
    private static func checkPermanentTimelineSearch(_ controller: CornerController,
                                                     atlas: Capture, nebula: Capture) async throws {
        let state = controller.state
        let originalProject = state.libraryProject
        let originalDraft = state.newNoteText
        let originalCaptureIDs = Set(state.store.captures.map(\.id))
        let historicalDay = Calendar.current.startOfDay(for:
            Calendar.current.date(byAdding: .day, value: -30, to: Date())!)
        let otherHistoricalDay = Calendar.current.date(byAdding: .day, value: -2, to: historicalDay)!
        defer {
            state.libraryProject = originalProject
            if originalDraft.isEmpty { state.clearNewNoteDraft() }
            else { state.newNoteText = originalDraft }
        }
        state.libraryProject = "Southbank"

        func requireVisibleField(_ context: String) throws -> NSTextField {
            let field = try searchField(controller)
            let fieldRect = field.convert(field.bounds, to: controller.captureHostingView)
            let bounds = controller.captureHostingView.bounds.insetBy(dx: -1, dy: -1)
            try expect(field.isEditable && !field.isHiddenOrHasHiddenAncestor
                       && fieldRect.width >= 120 && fieldRect.height >= 12 && bounds.contains(fieldRect),
                       "\(context) permanently mounts an editable, fully visible native Search field; field=\(fieldRect), host=\(bounds)")
            let identifiers = nodes(in: controller.captureHostingView).compactMap(\.identifier)
            try expect(identifiers.filter { $0 == "global-search" }.count == 1
                       && !identifiers.contains("board-search"),
                       "\(context) exposes one permanent query field without a duplicate launch-Search button")
            try expect(identifiers.filter { $0 == "board-back" }.count == 1
                       && identifiers.filter { $0 == "board-forward" }.count == 1,
                       "\(context) exposes exactly one Back/Forward pair beside permanent Search")
            return field
        }

        for contentSize in [NSSize(width: 400, height: 600), NSSize(width: 760, height: 600)] {
            for route in [BoardRoute.inbox, .daily, .weekly, .library, .reminders] {
                for delay in [0, 1, 10] {
                    state.openDaily()
                    state.selectedDay = historicalDay
                    try expect(state.setWeeklyDays([otherHistoricalDay, historicalDay]),
                               "Permanent timeline Search starts with a real historical two-date selection")
                    if route == .weekly {
                        state.openWeekly()
                    } else if route == .library {
                        state.openLibrary()
                    } else if route == .reminders {
                        state.showReminders()
                    } else if route == .inbox {
                        // Exercise both user entry points; assigning route alone
                        // previously missed the installed Captions/Inbox gap.
                        state.openLibrary()
                        controller.openDaily()
                        await settle(120)
                        let entry = delay == 1 ? "board-logo" : "primary-inbox"
                        try await clickControl(entry, in: controller)
                        // Orbit returns to the previous Captions view. Choose the actual
                        // All captures entry to exercise the native Inbox field as well.
                        if entry == "primary-inbox", state.isInboxRoute, state.route != .inbox,
                           nodes(in: controller.captureHostingView).contains(where: { $0.identifier == "orbit-view-menu" }) {
                            try await clickControl("timeline-mode-all", in: controller)
                        }
                        try expect(state.route == .inbox, "Native \(entry) opens Captions/Inbox")
                    }
                    state.filter = .files
                    controller.openDaily()
                    await settle(200)
                    let outerSize = RobotAppFrameView.outerSize(forContentSize: contentSize)
                    let oldFrame = controller.board.frame
                    // The real resize-start callback cancels Week's opening
                    // animation before its native corner changes the frame.
                    controller.appFrame.onResizeStarted?()
                    controller.resizeBoardFromUser(to: NSRect(x: oldFrame.minX, y: oldFrame.maxY - outerSize.height,
                                                              width: outerSize.width, height: outerSize.height))
                    controller.finishBoardResize()
                    await settle(180)
                    let context = "Permanent \(route) Search at \(Int(contentSize.width))×\(Int(contentSize.height)), \(delay) ms"
                    try expect(state.route == route
                               && abs(controller.captureHostingView.bounds.width - contentSize.width) <= 1
                               && abs(controller.captureHostingView.bounds.height - contentSize.height) <= 1,
                               "\(context) uses the requested real native content size; frame=\(controller.board.frame), host=\(controller.captureHostingView.bounds)")
                    let dates = state.weeklyDays
                    try expect(CaptureCalendar.dayString(historicalDay) != atlas.captureDay
                               && !dates.contains(where: { CaptureCalendar.dayString($0) == atlas.captureDay }),
                               "\(context) deliberately starts outside the matching capture's displayed dates")
                    let field = try requireVisibleField(context)
                    try expect(field.stringValue.isEmpty,
                               "\(context) displays a blank entry while retaining earlier global words in the model")
                    var inboxDraftProject: String?
                    if route == .inbox {
                        let queryBeforeCapture = state.query
                        state.openNewNote()
                        await settle(150)
                        try await clickControl("new-note-text", in: controller)
                        await key(controller.board, text: "a", code: 0, modifiers: .command)
                        try await type("draft", in: controller)
                        inboxDraftProject = state.newNoteProject
                        try expect(state.route == .newNote && state.newNoteText == "draft"
                                   && state.query == queryBeforeCapture
                                   && Set(state.store.captures.map(\.id)) == originalCaptureIDs,
                                   "\(context) native note editing changes only its unsaved draft, without searching or saving")
                        try await clickControl("board-back", in: controller)
                        try expect(state.route == .inbox && state.newNoteText == "draft"
                                   && state.newNoteProject == inboxDraftProject,
                                   "\(context) native Back returns from the note editor with its unsaved draft and destination intact")
                        let afterDraft = try requireVisibleField("\(context) after native note editing and Back")
                        try expect(afterDraft === field, "\(context) native note editing and Back retain the permanent query field")
                    }
                    let retainedQuery = state.query
                    let focusRequest = state.globalSearchFocusRequest
                    try await clickQuery(controller, context: context)
                    try expect(state.route == route && state.query == retainedQuery
                               && state.globalSearchFocusRequest == focusRequest,
                               "\(context) clicking the blank field focuses it without navigation or a new Search command")
                    let initialEditor = field.currentEditor()
                    let initialFieldFrame = field.convert(field.bounds, to: controller.captureHostingView)
                    sendKey(controller.board, text: "a", code: 0)
                    await Task.yield()
                    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                    for (text, code) in [("t", UInt16(17)), ("l", 37), ("a", 0), ("s", 1)] {
                        sendKey(controller.board, text: text, code: code)
                    }
                    await settle(150)
                    try expect(state.route == .search && state.searchScope == .all && state.filter == .all
                               && state.searchProject == nil && state.searchSource == nil,
                               "\(context) first-character entry starts archive-wide Search instead of inheriting date, type or project filters")
                    let activeField = try searchField(controller)
                    try expect(activeField === field && field.currentEditor() === initialEditor,
                               "\(context) preserves the exact native query field and editor through first-character navigation")
                    let activeFieldFrame = field.convert(field.bounds, to: controller.captureHostingView)
                    try expect(abs(initialFieldFrame.minX - activeFieldFrame.minX) <= 1
                        && abs(initialFieldFrame.minY - activeFieldFrame.minY) <= 1
                        && abs(initialFieldFrame.width - activeFieldFrame.width) <= 1,
                               "\(context) keeps the native Search editor in place while results appear")
                    let expectedPrimary: BoardRoute = [.inbox, .daily, .weekly].contains(route) ? .inbox : route
                    try expect(state.primaryBoardRoute == expectedPrimary,
                               "\(context) retains the originating main-tab highlight in Search")
                    try await requireSearchFocus(controller, context)
                    try expectMatches(controller, query: "atlas", capture: atlas, context: context)
                    _ = try await control("search-select-\(atlas.id.uuidString)", in: controller)
                    try await clickControl("board-back", in: controller)
                    try expect(state.route == route && state.selectedDay == historicalDay && state.filter == .files
                               && state.libraryProject == "Southbank" && state.weeklyDays == dates,
                               "\(context) native Back restores its exact calendar, custom dates, type and project context. "
                               + "Route=\(state.route) expected=\(route), dayMatches=\(state.selectedDay == historicalDay), "
                               + "type=\(state.filter), project=\(state.libraryProject ?? "All"), "
                               + "weekMatches=\(state.weeklyDays == dates), panelKey=\(controller.board.isKeyWindow), active=\(NSApp.isActive)")
                    let returnedField = try requireVisibleField("\(context) after Back")
                    try expect(returnedField === field && returnedField.stringValue.isEmpty && state.query == "atlas",
                               "\(context) Back retains global words without displaying them in the permanent blank calendar entry")
                    if route == .inbox {
                        try expect(state.newNoteText == "draft" && state.newNoteProject == inboxDraftProject
                                   && Set(state.store.captures.map(\.id)) == originalCaptureIDs,
                                   "\(context) Search and native Back preserve the note editor's unsaved draft, destination and archive")
                    }
                }
            }
        }

        // An explicit Day/Week switch must also retain the permanent field and
        // calendar state without accidentally submitting the retained query.
        state.openWeekly()
        await settle(150)
        let field = try requireVisibleField("Week before the native Day/Week switches")
        let selectedDates = state.weeklyDays
        for (identifier, route) in [("timeline-mode-daily", BoardRoute.daily), ("timeline-mode-weekly", .weekly)] {
            try await clickControl(identifier, in: controller)
            try expect(state.route == route && state.selectedDay == historicalDay && state.filter == .files
                       && state.weeklyDays == selectedDates && state.query == "atlas",
                       "Native \(identifier) preserves calendar selections, filter and the retained global query: route=\(state.route), day=\(state.selectedDay) expected \(historicalDay), filter=\(state.filter), dates=\(state.weeklyDays) expected \(selectedDates), query=\(String(reflecting: state.query))")
            let switchedField = try requireVisibleField("After native \(identifier)")
            try expect(switchedField === field && switchedField.stringValue.isEmpty,
                       "Native \(identifier) keeps the same permanent blank field without starting Search")
        }
        try await clickQuery(controller, context: "Week Search after switching Day and Week")
        try await type("nebula", in: controller)
        try expectMatches(controller, query: "nebula", capture: nebula,
                          context: "Reusing the permanent field after Day/Week navigation")
        for cycle in 1...20 {
            let text = cycle.isMultiple(of: 2) ? "atlas" : "nebula"
            let expected = cycle.isMultiple(of: 2) ? atlas : nebula
            let context = "Week Search Clear/retype cycle \(cycle)/20"
            try await clear(controller)
            try await requireSearchFocus(controller, "Clearing Search entered directly from Week, cycle \(cycle)/20")
            let clearedField = try searchField(controller)
            let clearedEditor = clearedField.currentEditor() as? NSTextView
            try expect(clearedField === field && clearedEditor != nil && clearedEditor?.string.isEmpty == true,
                       "\(context) clears the mounted native editor without replacing the permanent field; \(searchFocusDiagnostic(controller))")
            try await type(text, in: controller)
            try await requireSearchFocus(controller, context)
            try expectMatches(controller, query: text, capture: expected, context: context)
            try expect(clearedField.currentEditor() === clearedEditor && clearedEditor?.string == text,
                       "\(context) retains every actual native text character in the same editor; \(searchFocusDiagnostic(controller))")
            try expect(state.route == .search && state.searchScope == .all && state.weeklyDays == selectedDates
                && state.selectedDay == historicalDay && state.libraryProject == "Southbank"
                && Set(state.store.captures.map(\.id)) == originalCaptureIDs,
                       "\(context) preserves the originating Week dates/project and archive while searching all dates")
        }
        try await clickControl("board-back", in: controller)
        try expect(state.route == .weekly && state.weeklyDays == selectedDates && state.filter == .files,
                   "Clear and subsequent real typing retain the originating custom Week for native Back")
        _ = try requireVisibleField("Week after clear, retyping and Back")
        try await clickQuery(controller, context: "Return from the permanent Week search field")
        await key(controller.board, text: "\r", code: 36)
        try await requireSearchFocus(controller, "Return opens global Search from Week")
        try expect(state.route == .search && state.searchScope == .all,
                   "Return in the permanent field explicitly opens global Search without typing")
        try await clickControl("board-back", in: controller)
        try expect(state.route == .weekly && state.weeklyDays == selectedDates && state.filter == .files,
                   "Return-only Search also preserves the originating Week for Back")
        _ = try requireVisibleField("Week after Return-only Search and Back")

        state.openLibrary()
        state.filter = .all
        state.workspace.selectedCaptureID = nebula.id
        state.projectPresentation["Southbank", default: ProjectNavigationPresentation()].compact = true
        await settle(150)
        let projectField = try requireVisibleField("Projects before clearing a query")
        for usesClearButton in [false, true] {
            try await clickQuery(controller, context: "Clearing Search returns to the open project")
            let text = usesClearButton ? "atlas" : "a"
            try await type(text, in: controller)
            try expect(state.route == .search && state.query == text, "Typing from Projects opens live Search")
            state.selectSearchProject("Northstar")
            state.filter = .text
            if usesClearButton { try await clear(controller) }
            else { await key(controller.board, text: "\u{7f}", code: 51) }
            await settle(150)
            try expect(state.route == .library && state.query.isEmpty && state.libraryProject == "Southbank"
                       && state.workspace.selectedCaptureID == nebula.id && state.filter == .all
                       && state.projectPresentation["Southbank"]?.compact == true,
                       "Clearing all characters restores the original project, selection, filter and layout")
            let returnedField = try requireVisibleField("Projects after clearing the query")
            try expect(returnedField === projectField && returnedField.stringValue.isEmpty,
                       "An empty field stays in the restored project and is ready to search again")
            let action = usesClearButton ? "Clear" : "Backspace"
            try expect(hasSearchEditor(controller),
                       "\(action) keeps the restored Projects field's actual native editor without focus repair")
            // First character is adjacent to the ownership check; no direct
            // query assignment or manual refocus can conceal a dropped key.
            sendKey(controller.board, text: "n", code: 45)
            try await type("ebula", in: controller)
            try expectMatches(controller, query: "nebula", capture: nebula,
                             context: "Immediate real typing after \(action) restores Projects")
            try expect(hasSearchEditor(controller),
                       "\(action) continuation keeps native ownership after actual query typing")
            try await clear(controller)
            await settle(150)
            try expect(state.route == .library && state.query.isEmpty && state.libraryProject == "Southbank"
                       && state.workspace.selectedCaptureID == nebula.id && state.filter == .all
                       && state.projectPresentation["Southbank"]?.compact == true,
                       "\(action) typing continuation returns to the same Projects context before the next branch")
        }
    }

    /// The project browser owns card commands; the permanent Search field and
    /// task editor keep the native text-selection meaning of the same keys.
    /// These events use the actual panel/responder chain, never the Select all
    /// button action or a direct call to the browser's command implementation.
    private static func checkProjectCommandSelection(_ controller: CornerController,
                                                     notes: [Capture], tasks: [Capture]) async throws {
        func selectAllFromNativeMenu() async throws {
            guard let menu = NSApp.mainMenu?.item(withTitle: "Edit")?.submenu else {
                throw failure("Project command scope requires the real application Edit menu")
            }
            let index = menu.indexOfItem(withTitle: "Select All")
            guard index >= 0, let item = menu.item(at: index) else {
                throw failure("The native Edit menu has no Select All action")
            }
            menu.update()
            try expect(item.isEnabled && item.action == #selector(NSText.selectAll(_:)),
                       "The real Select All menu retains its enabled standard macOS action")
            menu.performActionForItem(at: index)
            await settle(45)
        }
        let state = controller.state
        let project = "Keyboard scope fixture"
        guard let focusedNote = notes.last, let focusedTask = tasks.last else {
            throw failure("Project command scope needs capture and task fixtures")
        }
        let noteID = ProjectWorkspaceIdentity.capture(focusedNote.id)
        let noteIDs = Set(notes.map { ProjectWorkspaceIdentity.capture($0.id) })
        let taskIDs = Set(tasks.map { ProjectWorkspaceIdentity.capture($0.id) })
        let originalTitles = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.title) })
        state.libraryProject = project; state.workspace.mode = .collection
        // This matrix exercises keyboard selection in the filtered Contents browser.
        // Orbit also provides a project Board, with its own multi-selection scope.
        state.workspace.showsOrbitProjectBoard = false
        state.projectPresentation[project, default: ProjectNavigationPresentation()].compact = true
        state.projectPresentation[project, default: ProjectNavigationPresentation()].filterRawValue = "Captures & notes"
        state.openLibrary(); controller.openDaily()
        await settle(200)
        try expect(controller.board.isKeyWindow && NSApp.isActive,
                   "Project card Command-A starts in the active real production panel")
        try await clickControl("project-select-" + noteID, in: controller)
        try await wait("A real project selection click focuses its card") {
            state.projectPresentation[project]?.focusedID == noteID
                && state.projectPresentation[project]?.selectedIDs == [noteID]
        }
        await key(controller.board, text: "a", code: 0, modifiers: .command)
        try expect(state.route == .library && state.projectPresentation[project]?.selectedIDs == noteIDs,
                   "Focused-card Command-A selects exactly the current project's visible capture filter, excluding tasks and other projects")
        await key(controller.board, text: " ", code: 49)
        try expect(state.projectPresentation[project]?.selectedIDs == noteIDs.subtracting([noteID]),
                   "Space removes the focused capture once before exercising the actual Edit menu")
        try await selectAllFromNativeMenu()
        try expect(state.projectPresentation[project]?.selectedIDs == noteIDs,
                   "The real Edit Select All action restores exactly the current filtered project captures")

        state.projectPresentation[project, default: ProjectNavigationPresentation()].filterRawValue = "Tasks"
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = []
        state.projectPresentation[project, default: ProjectNavigationPresentation()].focusedID = nil
        await settle(150)
        let taskID = ProjectWorkspaceIdentity.capture(focusedTask.id)
        try await clickControl("project-select-" + taskID, in: controller)
        try await wait("Task-filter selection owns its real card focus") {
            state.projectPresentation[project]?.focusedID == taskID
        }
        await key(controller.board, text: "a", code: 0, modifiers: .command)
        try expect(state.projectPresentation[project]?.selectedIDs == taskIDs,
                   "The same native Command-A follows the new Tasks filter instead of stale capture IDs")
        await key(controller.board, text: " ", code: 49)
        try expect(state.projectPresentation[project]?.selectedIDs == taskIDs.subtracting([taskID]),
                   "Space still toggles only the focused selection control exactly once")
        await key(controller.board, text: " ", code: 49)
        try expect(state.projectPresentation[project]?.selectedIDs == taskIDs,
                   "A second native Space restores only that card's selection")

        state.performSearchCommand(); await settle(150)
        try await requireSearchFocus(controller, "Search after project Command-A")
        try await replaceQuery("scope", in: controller)
        guard let searchEditor = try searchField(controller).currentEditor() as? NSTextView else {
            throw failure("Project command scope requires the real Search field editor")
        }
        searchEditor.setSelectedRange(NSRange(location: 1, length: 0))
        await key(controller.board, text: "a", code: 0, modifiers: .command)
        try expect(searchEditor.selectedRange() == NSRange(location: 0, length: (searchEditor.string as NSString).length)
                   && searchEditor.string == "scope" && state.projectPresentation[project]?.selectedIDs == taskIDs,
                   "Search Command-A selects its actual query text without changing project card selection")
        searchEditor.setSelectedRange(NSRange(location: 1, length: 0))
        try await selectAllFromNativeMenu()
        try expect(searchEditor.selectedRange() == NSRange(location: 0, length: (searchEditor.string as NSString).length)
                   && searchEditor.string == "scope" && state.projectPresentation[project]?.selectedIDs == taskIDs,
                   "Edit Select All also belongs to the native Search text editor")

        state.openCapture(focusedTask.id); controller.openDaily(); await settle(200)
        _ = try await control("detail-title", in: controller)
        guard let titleField = textFields(in: controller.captureHostingView).first(where: {
            $0.identifier?.rawValue == "detail-title"
        }) else { throw failure("Task detail command scope requires its real native title field") }
        try expect(controller.board.makeFirstResponder(titleField), "The actual task title accepts native editing focus")
        try await wait("Task title owns its actual field editor") {
            titleField.currentEditor().map { controller.board.firstResponder === $0 } == true
        }
        guard let titleEditor = titleField.currentEditor() as? NSTextView else {
            throw failure("Task detail has no owned title editor")
        }
        titleEditor.setSelectedRange(NSRange(location: 1, length: 0))
        await key(controller.board, text: "a", code: 0, modifiers: .command)
        try expect(titleEditor.selectedRange() == NSRange(location: 0, length: (titleEditor.string as NSString).length)
                   && !titleEditor.string.isEmpty && state.projectPresentation[project]?.selectedIDs == taskIDs,
                   "Task-editor Command-A selects text and never reaches the project browser command")
        titleEditor.setSelectedRange(NSRange(location: 1, length: 0))
        try await selectAllFromNativeMenu()
        try expect(titleEditor.selectedRange() == NSRange(location: 0, length: (titleEditor.string as NSString).length)
                   && !titleEditor.string.isEmpty && state.projectPresentation[project]?.selectedIDs == taskIDs,
                   "Edit Select All also belongs to the native task title editor")
        try expect(tasks.allSatisfy { originalTitles[$0.id] == $0.title } && state.store.error == nil,
                   "Native command routing preserves every fictional task title and reports no persistence error")
    }

    private static func run() async throws {
        let displayObserver: NSObjectProtocol?
        if ProcessInfo.processInfo.environment["DABIN_QA_DISPLAY"] == "builtin" {
            guard let screen = NSScreen.screens.first(where: {
                guard let id = displayID($0) else { return false }
                return CGDisplayIsBuiltin(id) != 0
            }), let id = displayID(screen) else { throw failure("The requested built-in display is unavailable") }
            requestedScreen = screen
            print("DISPLAY SCOPE: built-in \(screen.localizedName), id=\(id), frame=\(screen.frame), scale=\(screen.backingScaleFactor).")
            displayObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    guard let window = notification.object as? NSWindow, window.isVisible,
                          window.windowNumber > 0, window.occlusionState.contains(.visible),
                          displayID(window.screen) != id else { return }
                    displayViolations.insert("window \(window.windowNumber), display \(String(describing: displayID(window.screen))), frame \(window.frame)")
                }
            }
        } else { displayObserver = nil }
        defer { if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) } }
        defer { stopSearchFocusTrace() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinSearchInputQA-\(UUID().uuidString)")
        let suite = "DaBinSearchInputQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let privateBoard = NSPasteboard(name: .init("DaBin.SearchInputQA.\(UUID().uuidString)"))
        let previousMenu = NSApp.mainMenu
        defer {
            NSApp.mainMenu = previousMenu; privateBoard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: scratch)
        }
        let store = try CaptureStore(root: scratch)
        let atlas = try store.createNote(text: "atlas northstar fictional search content", projectName: "Northstar")
        let nebula = try store.createNote(text: "nebula southbank distinctive fictional search content", projectName: "Southbank")
        let commandNotes = try (0..<2).map {
            try store.createNote(text: "Fictional keyboard capture \($0)", projectName: "Keyboard scope fixture")
        }
        let commandTasks = try (0..<2).map {
            try store.createTask(text: "Fictional keyboard task \($0)", projectName: "Keyboard scope fixture")
        }
        let pendingFocusCaptures = try (0..<48).map {
            try store.createNote(text: "Pending keyboard reference \($0)", projectName: "Pending focus fixture")
        }
        let originalIDs = Set(store.captures.map(\.id))
        let previews = PreviewService(store: store, defaults: defaults)
        let input = InputService(store: store)
        let autoCapture = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: input,
            pasteboardProvider: { fatalError("Search input QA must not read the general clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: SearchInputReminderClient()), autoCapture: autoCapture,
            manualInput: input)
        defer { autoCapture.shutdown(); previews.shutdown(); state.shutdownNotificationPresentation(); store.cancelArchiveRepair() }
        let searchTheme = fixtureTheme(defaults)
        seedBoardPlacement(defaults)
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: searchTheme, animateRobotTransitions: false, robotReduceMotion: { false })
        controller.startWindowObservation()
        defer { controller.shutdown() }
        var privateReads = 0, capturePastes = 0
        controller.captureHostingView.searchPasteboardProvider = { privateReads += 1; return privateBoard }
        controller.captureHostingView.onPaste = { capturePastes += 1 }
        let menu = ApplicationMenu(openDaily: { controller.openDaily() }, openSearch: { controller.openSearch() },
            focusRobot: {}, showSettings: { state.showSettings() })
        menu.install(); defer { menu.uninstall() }
        NSApp.activate(ignoringOtherApps: true)
        controller.openSearch()
        await settle(200)
        let accessibilityActivation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibilityActivation == .success, "Own-process accessibility activates the production Clear search action")
        try await requireSearchFocus(controller, "Initial Search entry")
        try await type("atlas", in: controller)
        try expect(state.query == "atlas", "Real character key events update the query immediately")
        try await checkRapidSearchCommandTyping(controller, atlas: atlas)
        try await checkDeferredSearchFocus(controller, atlas: atlas)

        try loseFocus(controller)
        await key(controller.board, text: "k", code: 40, modifiers: .command)
        try await requireSearchFocus(controller, "Repeated native Search command")
        try expect(state.query == "atlas", "Refocusing Search preserves the existing query")
        try await clear(controller)
        try await requireSearchFocus(controller, "Clear search")
        try await type("north", in: controller)
        try expect(state.query == "north", "Typing after Clear does not require clicking the field")

        state.selectSearchProject("Northstar"); state.filter = .text
        let retained = (state.query, state.searchProject, state.filter, state.searchScope)
        controller.dismiss(); await settle()
        try expect(!controller.board.isVisible, "Immediate close hides the production panel")
        controller.openDaily(); await settle(200)
        try await requireSearchFocus(controller, "Immediate resume of retained Search")
        try expect(state.query == retained.0 && state.searchProject == retained.1 && state.filter == retained.2 && state.searchScope == retained.3,
                   "Immediate hide/reopen retains the query and deliberate search refinements")
        try await clear(controller)
        try await type("resume", in: controller)
        try expect(state.query == "resume", "Resumed Search receives actual typing without a manual focus repair")

        try await clear(controller)
        try expect(privateBoard.setString("private direct paste", forType: .string), "Private direct-paste fixture is written")
        try loseFocus(controller)
        let beforeDirect = privateReads
        controller.board.paste(nil)
        await settle(200)
        try expect(state.query == "private direct paste" && privateReads == beforeDirect + 1,
                   "Native direct Paste without an editor focuses Search and reads its private text once; query=\(state.query), reads=\(privateReads - beforeDirect), canPaste=\(controller.captureHostingView.canPasteSearch), fieldID=\(String(describing: try? searchField(controller).accessibilityIdentifier()))")
        try await requireSearchFocus(controller, "Direct Search paste")
        try expect(capturePastes == 0 && Set(store.captures.map(\.id)) == originalIDs,
                   "Search Paste creates no capture and never reaches capture intake")

        try await clear(controller)
        privateBoard.clearContents()
        try expect(privateBoard.setString("private shortcut paste", forType: .string), "Private shortcut-paste fixture is written")
        try loseFocus(controller)
        let beforeShortcut = privateReads
        await key(controller.board, text: "v", code: 9, modifiers: .command)
        await settle(150)
        try expect(state.query == "private shortcut paste" && privateReads == beforeShortcut + 1,
                   "A real Command V event without an editor pastes into Search exactly once")
        try await requireSearchFocus(controller, "Command V Search paste")
        try expect(capturePastes == 0 && Set(store.captures.map(\.id)) == originalIDs,
                   "Command V changes only Search text, never archive records")

        guard let handledShortcut = lastKeyDown else { throw failure("Search shortcut event was not retained") }
        let guardedReads = privateReads
        state.route = .weekly
        try expect(!controller.captureHostingView.handleSearchPasteShortcut(handledShortcut),
                   "A previously handled Search event is rejected after navigating to another route")
        try expect(privateReads == guardedReads && capturePastes == 0,
                   "Wrong-route event rejection never reads Search or captures content")
        state.route = .search; await settle(150)
        let foreignOrigin = requestedScreen.map { CGPoint(x: $0.visibleFrame.midX, y: $0.visibleFrame.midY) }
            ?? CGPoint(x: -5_000, y: -5_000)
        let foreignWindow = DaBinPanel(contentRect: NSRect(origin: foreignOrigin, size: .init(width: 80, height: 80)),
            styleMask: [.borderless], backing: .buffered, defer: false)
        foreignWindow.isReleasedWhenClosed = false
        defer { foreignWindow.close() }
        let foreignEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: handledShortcut.timestamp, windowNumber: foreignWindow.windowNumber, context: nil,
            characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        try expect(!controller.captureHostingView.handleSearchPasteShortcut(foreignEvent),
                   "Another native window's Command V never reaches this Search host")
        try expect(privateReads == guardedReads && capturePastes == 0,
                   "Wrong-window event rejection leaves Search's private pasteboard untouched")

        let otherEditor = SearchInputEditorProbe(frame: NSRect(x: 8, y: 8, width: 180, height: 36))
        otherEditor.isEditable = true; otherEditor.string = "Another editor keeps its own text"
        controller.captureHostingView.addSubview(otherEditor)
        defer { otherEditor.removeFromSuperview() }
        try expect(controller.board.makeFirstResponder(otherEditor), "An unrelated editable native control can own focus")
        let beforeOther = (state.query, privateReads, capturePastes)
        let pasteSelector = #selector(NSText.paste(_:))
        try expect(NSApp.target(forAction: pasteSelector, to: nil, from: nil) as? NSTextView === otherEditor,
                   "Native Paste target stays with the active unrelated editor")
        try expect(NSApp.sendAction(pasteSelector, to: nil, from: nil), "Native direct Paste dispatches through the actual responder chain")
        let editMenu = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
        editMenu?.update()
        let pasteMenuItem = editMenu?.items.first { $0.action == pasteSelector }
        let afterDirectOther = "pastes=\(otherEditor.pastes), text=\(String(reflecting: otherEditor.string)), query=\(String(reflecting: state.query)), reads=\(privateReads), captures=\(capturePastes), first=\(String(describing: controller.board.firstResponder)), key=\(String(describing: NSApp.keyWindow))"
        await key(controller.board, text: "v", code: 9, modifiers: .command)
        try expect(otherEditor.pastes == 2 && otherEditor.equivalents == 1 && otherEditor.string == "Another editor keeps its own text",
                   "Direct Paste and Command V remain the unrelated editor's own actions. After direct: \(afterDirectOther). After Cmd V: pastes=\(otherEditor.pastes), pasteValidations=\(otherEditor.pasteValidations), keyEvents=\(otherEditor.keyEvents), equivalents=\(otherEditor.equivalents), menuEnabled=\(String(describing: pasteMenuItem?.isEnabled)), menuKey=\(String(describing: pasteMenuItem?.keyEquivalent)), menuModifiers=\(String(describing: pasteMenuItem?.keyEquivalentModifierMask)), text=\(String(reflecting: otherEditor.string)), query=\(String(reflecting: state.query)), reads=\(privateReads), captures=\(capturePastes), first=\(String(describing: controller.board.firstResponder)), key=\(String(describing: NSApp.keyWindow))")
        try expect(state.query == beforeOther.0 && privateReads == beforeOther.1 && capturePastes == beforeOther.2,
                   "Other-editor Paste never reads Search text or creates a capture")
        otherEditor.removeFromSuperview()
        try await checkPermanentTimelineSearch(controller, atlas: atlas, nebula: nebula)
        try await checkNativeClickAndMatching(controller, atlas: atlas, nebula: nebula)
        controller.shutdown()

        let animatedTheme = fixtureTheme(defaults)
        seedBoardPlacement(defaults)
        let animated = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: animatedTheme, animateRobotTransitions: true, robotReduceMotion: { false })
        animated.startWindowObservation()
        defer { animated.shutdown() }
        animated.captureHostingView.searchPasteboardProvider = { privateReads += 1; return privateBoard }
        animated.captureHostingView.onPaste = { capturePastes += 1 }
        state.performSearchCommand(); animated.openDaily()
        try await wait("Animated Search opening completes") { animated.robotLifecycle.state == .fullScreen && !animated.appFrame.isTransitioning }
        try await requireSearchFocus(animated, "Animated Search opening")
        state.selectSearchProject("Northstar"); state.filter = .text
        let beforeAnimated = (state.query, state.searchProject, state.filter, state.searchScope)
        animated.dismiss()
        try await wait("Animated Search closing completes") { !animated.board.isVisible && animated.robotLifecycle.state == .hidden }
        animated.openDaily()
        try await wait("Animated retained Search reopens") { animated.robotLifecycle.state == .fullScreen && !animated.appFrame.isTransitioning }
        try await requireSearchFocus(animated, "Animated resume of retained Search")
        try expect(state.query == beforeAnimated.0 && state.searchProject == beforeAnimated.1 && state.filter == beforeAnimated.2 && state.searchScope == beforeAnimated.3,
                   "Animated hide/reopen retains the query and deliberate search refinements")
        try await clear(animated)
        try await type("animated", in: animated)
        try expect(state.query == "animated", "Actual character events still type after the native transition stage is removed")
        try await clear(animated)
        privateBoard.clearContents(); _ = privateBoard.setString("animated private paste", forType: .string)
        try loseFocus(animated)
        await key(animated.board, text: "v", code: 9, modifiers: .command)
        try expect(state.query == "animated private paste", "Command V also routes to Search after animated reopen and focus loss")
        try expect(capturePastes == 0 && Set(store.captures.map(\.id)) == originalIDs,
                   "Every typing and paste scenario leaves the capture archive unchanged")
        try await checkProjectCommandSelection(animated, notes: commandNotes, tasks: commandTasks)
        try expect(capturePastes == 0 && Set(store.captures.map(\.id)) == originalIDs,
                   "Project commands and editor selection create or remove no archive records")
        // Run the independent Explorer fixture after every original scenario.
        // Its deliberate blank-query/project/history changes cannot alter the
        // retained-query premises of the preceding animated reopen checks.
        try await checkExplorerPendingFocusSearch(animated, theme: animatedTheme, fixtures: pendingFocusCaptures,
                                                  atlas: atlas, nebula: nebula)
        try expect(capturePastes == 0 && Set(store.captures.map(\.id)) == originalIDs,
                   "Pending Explorer focus and real Search typing preserve every archive record")

        try checkOwnWindows()
        print("PASS: \(checks) production Search permanent Projects/Tasks/Captions/Day/Week fields, rapid native entry, exact matches, editing, calendar/detail Back, zoom/display/key-window reentry, typing, private paste, scoped project Command-A/Space and immediate/animated reopen checks")
    }
}
