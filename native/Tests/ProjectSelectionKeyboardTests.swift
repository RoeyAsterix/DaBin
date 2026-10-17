import AppKit
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class ProjectSelectionNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ value: ScheduledReminder) async throws { }
    func removePending(_ values: [String]) { }
    func removeDelivered(_ values: [String]) { }
}
@MainActor private struct ProjectSelectionRoot: View {
    let state: AppState
    let board: NSPasteboard
    @ObservedObject var zoom: WorkspaceZoomSettings
    var body: some View {
        ProjectWorkspaceView(state: state, project: "Fictional Keyboard", pasteboard: board,
            chooseExportDestination: { _ in nil })
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: zoom.factor, isInteracting: zoom.isInteracting))
            .environment(\.daBinTooltipsEnabled, false)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}
@MainActor private final class ProjectSelectionHost: NSHostingView<ProjectSelectionRoot> {
    private var input: WorkspaceInputController!
    init(state: AppState, board: NSPasteboard) {
        super.init(rootView: ProjectSelectionRoot(state: state, board: board, zoom: state.workspaceZoom))
        sizingOptions = []
        input = WorkspaceInputController(state: state, host: self)
    }
    @MainActor required init(rootView: ProjectSelectionRoot) { fatalError("Use state initializer") }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("Unused fixture coder") }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if !input.key(event) { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        input.key(event) || super.performKeyEquivalent(with: event)
    }
    func stop() { input.cancel() }
}
@MainActor private final class ProjectSelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}


@MainActor private struct ProjectSelectionAX {
    let object: NSObject
    func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }
    var identifier: String {
        [value("accessibilityIdentifier") as? String, attribute("AXIdentifier") as? String]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }
    var focused: Bool? {
        let selector = NSSelectorFromString("isAccessibilityFocused")
        guard object.responds(to: selector) else { return attribute("AXFocused") as? Bool }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var frame: NSRect {
        if let view = object as? NSView, let window = view.window { return window.convertToScreen(view.convert(view.bounds, to: nil)) }
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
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

/// Real selector mouse/focus/Space dispatch in an owned key window. Keyboard
/// navigation follows the current system policy; no global preferences change.
@main @MainActor private final class ProjectSelectionKeyboardTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private static var checks = 0
    private static var keyboardNavigation = false
    private static var observedShiftTabFocus: [String] = []
    private static var shiftSpaceObservation: [String: Any] = [:]

    static func main() {
        let app = NSApplication.shared, delegate = ProjectSelectionKeyboardTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            let watchdog = DispatchWorkItem {
                FileHandle.standardError.write(Data("FAIL: project selector keyboard fixture exceeded90seconds\n".utf8))
                _exit(124)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 90, execute: watchdog)
            defer { watchdog.cancel() }
            do {
                try Self.writeResult(passed: false, error: "Project selector keyboard QA did not finish")
                try await Self.run()
                try Self.writeResult(passed: true)
                result = 0
            } catch {
                try? Self.writeResult(passed: false, error: String(describing: error))
                fputs("Project selector keyboard QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: ProjectSelectionKeyboardTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: true)
            }
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "ProjectSelectionKeyboardTests", code: checks,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func pause(_ milliseconds: Int = 60) async {
        await Task.yield(); try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    private static func writeResult(passed: Bool, error: String? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"] else { return }
        var value: [String: Any] = ["passed": passed, "checks": checks, "suite": "ProjectSelectionKeyboardTests",
            "pid": ProcessInfo.processInfo.processIdentifier, "keyboardNavigationEnabled": keyboardNavigation,
            "observedShiftTabFocus": observedShiftTabFocus, "shiftSpaceObservation": shiftSpaceObservation, "keyboardPolicyOverride": false]
        if let error { value["error"] = error }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        if let directory = ProcessInfo.processInfo.environment["DABIN_PROJECT_SELECTION_QA_OUTPUT"] {
            let output = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try data.write(to: output.appendingPathComponent("report.json"), options: .atomic)
        }
    }

    private static func nodes(in host: NSView) -> [ProjectSelectionAX] {
        var stack: [Any] = [host], seen = Set<ObjectIdentifier>(), result: [ProjectSelectionAX] = []
        stack += NSAccessibility.unignoredChildren(from: [host])
        while let value = stack.popLast(), result.count < 4000 {
            guard let object = value as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { continue }
            let node = ProjectSelectionAX(object: object); result.append(node); stack += node.children
        }
        return result
    }

    private static func key(_ type: NSEvent.EventType, window: NSWindow, text: String = " ", code: UInt16 = 49,
                            modifiers: NSEvent.ModifierFlags = []) async throws {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
            throw NSError(domain: "ProjectSelectionNativeKey", code: 1)
        }
        if code == 49 && modifiers.contains(.shift) {
            let phase = type == .keyDown ? "Down" : "Up"
            shiftSpaceObservation["sentEventModifiers" + phase] = event.modifierFlags.rawValue
            shiftSpaceObservation["systemModifiersBefore" + phase] = NSEvent.modifierFlags.rawValue
        }
        NSApp.postEvent(event, atStart: false); await pause()
    }

    private static func click(_ selector: ProjectSelectionAX, window: NSWindow, modifiers: NSEvent.ModifierFlags = []) async throws {
        let frame = selector.frame
        try expect(!frame.isEmpty && window.frame.contains(frame), "Selector rectangle is visible inside its own window")
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        let stamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: stamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: 700, clickCount: 1, pressure: 1),
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: modifiers, timestamp: stamp + 0.02,
            windowNumber: window.windowNumber, context: nil, eventNumber: 701, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "ProjectSelectionNativeMouse", code: 1)
        }
        if modifiers.contains(.shift) {
            shiftSpaceObservation["sentShiftClickModifiers"] = down.modifierFlags.rawValue
            shiftSpaceObservation["systemModifiersBeforeShiftClick"] = NSEvent.modifierFlags.rawValue
        }
        // Normal app-queue dispatch establishes the real NSApp.currentEvent;
        // the release is available before stock Button tracking can wait for it.
        NSApp.postEvent(down, atStart: false); NSApp.postEvent(up, atStart: false)
        await pause(120)
    }

    private static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-ProjectSelection-" + UUID().uuidString)
        let suite = "DaBin.ProjectSelection." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw NSError(domain: "IsolatedDefaults", code: 1) }
        let board = NSPasteboard(name: .init(suite))
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        var ids: [String] = []
        for index in 0..<3 {
            let capture: Capture
            if index == 1 { capture = try store.createTask(text: "Fictional selector task", projectName: "Fictional Keyboard") }
            else { capture = try store.createNote(text: "Fictional selector capture \(index)", projectName: "Fictional Keyboard") }
            ids.append(ProjectWorkspaceIdentity.capture(capture.id))
        }
        let previews = PreviewService(store: store, defaults: defaults), input = InputService(store: store)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: input,
            pasteboardProvider: { fatalError("No general clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectSelectionNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("No copy") }), manualInput: input)
        defer { auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); store.cancelArchiveRepair() }
        try state.workspace.setScratchpad(text: "Fictional selector project note", project: "Fictional Keyboard")
        ids.append("note:" + WorkspaceSnapshot.projectKey("Fictional Keyboard"))
        state.openLibrary(); state.navigateProject("Fictional Keyboard")
        guard let screen = NSScreen.screens.first else { throw NSError(domain: "NoDisplay", code: 1) }
        let rect = NSRect(x: screen.visibleFrame.midX - 470, y: screen.visibleFrame.midY - 375, width: 940, height: 750)
        let host = ProjectSelectionHost(state: state, board: board)
        host.frame = NSRect(origin: .zero, size: rect.size); host.autoresizingMask = [.width, .height]
        let window = ProjectSelectionWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.sharingType = .none
        defer { host.stop(); window.orderOut(nil); window.contentView = nil; window.close() }
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); state.isBoardVisible = true
        try expect(window.makeFirstResponder(host), "Only the root host receives initial native keyboard ownership")
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if NSApp.isActive && window.isKeyWindow { break }
            await pause(20)
        }
        try expect(NSApp.isActive && window.isKeyWindow && NSApp.keyWindow === window, "Actual key-window activation is required, not skipped")
        // SwiftUI creates its virtual AX tree lazily. Read only our own
        // process, as canonical ProjectWorkspaceView/Card fixtures already do.
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success, "Own-process accessibility activates for the synthetic project window")
        keyboardNavigation = NSApp.isFullKeyboardAccessEnabled
        let expected = Set(ids.map { "project-select-" + $0 }), deadline = ProcessInfo.processInfo.systemUptime + 3
        var ready = Set<String>()
        repeat {
            host.layoutSubtreeIfNeeded(); ready = Set(nodes(in: host).map(\.identifier)).intersection(expected)
            if ready == expected { break }
            await pause(40)
        } while ProcessInfo.processInfo.systemUptime < deadline
        try expect(ready == expected, "All four real selector AX identities finish native layout: \(ready.count)/4; host \(host.bounds)")
        func selected() -> Set<String> { state.projectPresentation["Fictional Keyboard"]?.selectedIDs ?? [] }
        func toggled(_ values: Set<String>, _ id: String) -> Set<String> {
            var result = values; if !result.insert(id).inserted { result.remove(id) }; return result
        }
        let taskStatus = store.captures.filter(\.isTask).map { ($0.id, $0.isCompleted) }
        for id in ids {
            guard let selector = nodes(in: host).first(where: { $0.identifier == "project-select-" + id }) else {
                throw NSError(domain: "MissingProjectSelector", code: 1)
            }
            let beforeMouse = selected(); try await click(selector, window: window)
            try expect(selected() == toggled(beforeMouse, id), "Mouse selector toggles exactly its own capture/task/note")
            try expect(state.projectPresentation["Fictional Keyboard"]?.focusedID == id
                && nodes(in: host).first(where: { $0.identifier == "project-select-" + id })?.focused == true,
                "Mouse selection establishes matching actual AX/model focus")
            let before = selected(), after = toggled(before, id)
            let route = String(describing: state.route), detail = state.workspace.selectedCaptureID
            try await key(.keyDown, window: window)
            try expect(selected() == after, "One Space-down toggles only the focused selector once: \(id)")
            try await key(.keyUp, window: window)
            try expect(selected() == after, "Space-up cannot deliver a duplicate native Button action")
            try await key(.keyDown, window: window)
            try expect(selected() == before, "Second Space-down restores the exact prior selection set")
            try await key(.keyUp, window: window)
            try expect(selected() == before, "Second Space-up preserves the restored selection")
            try expect(String(describing: state.route) == route && state.workspace.selectedCaptureID == detail, "Selector Space does not open content or navigate")
            for modifiers in [NSEvent.ModifierFlags.command, .option, .control] {
                let unchanged = selected()
                try await key(.keyDown, window: window, modifiers: modifiers); try await key(.keyUp, window: window, modifiers: modifiers)
                try expect(selected() == unchanged, "Command/Option/Control-Space cannot select the card")
            }
        }
        // All/default filters in this isolated model make these the actual
        // browser's visible identities; use current saved dates, not creation order.
        var visibleItems = ProjectWorkspaceContents.captures(in: "Fictional Keyboard", from: state.activeCaptures)
            .map(ProjectWorkspaceItem.capture)
        visibleItems.append(.note(state.workspace.scratchpadNote(project: "Fictional Keyboard")))
        visibleItems.sort { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        let visibleIDs = visibleItems.map(\.id)
        let presentation = state.projectPresentation["Fictional Keyboard"] ?? ProjectNavigationPresentation()
        try expect(Set(visibleIDs) == Set(ids) && visibleIDs.count == 4
            && presentation.filterRawValue == "All" && presentation.dateFilter == .anytime && presentation.selectedDateRange == nil,
            "Shift-Space uses the current unfiltered project model's complete visible order")
        guard let anchorID = visibleIDs.first,
              let anchorSelector = nodes(in: host).first(where: { $0.identifier == "project-select-" + anchorID }) else {
            throw NSError(domain: "MissingRangeAnchor", code: 1)
        }
        let beforeAnchorClick = selected()
        try await click(anchorSelector, window: window)
        try expect(selected() == toggled(beforeAnchorClick, anchorID)
            && state.projectPresentation["Fictional Keyboard"]?.selectionAnchor == anchorID,
            "Native anchor click creates the real selection anchor without a model setter")
        let beforeRange = selected(), routeBeforeRange = String(describing: state.route), detailBeforeRange = state.workspace.selectedCaptureID
        guard let rangeTarget = visibleIDs.last, rangeTarget != anchorID,
              let targetSelector = nodes(in: host).first(where: { $0.identifier == "project-select-" + rangeTarget }),
              let from = visibleIDs.firstIndex(of: anchorID), let to = visibleIDs.firstIndex(of: rangeTarget) else {
            throw NSError(domain: "MissingNativeRangeTarget", code: 1)
        }
        let expectedRange = beforeRange.union(visibleIDs[min(from, to)...max(from, to)])
        shiftSpaceObservation = ["visibleIDs": visibleIDs, "anchor": anchorID, "target": rangeTarget,
            "before": beforeRange.sorted(), "expected": expectedRange.sorted()]
        try await click(targetSelector, window: window, modifiers: [.shift])
        shiftSpaceObservation["afterShiftClick"] = selected().sorted()
        shiftSpaceObservation["anchorAfterShiftClick"] = state.projectPresentation["Fictional Keyboard"]?.selectionAnchor ?? "none"
        try expect(selected() == expectedRange && state.projectPresentation["Fictional Keyboard"]?.selectionAnchor == anchorID
            && state.projectPresentation["Fictional Keyboard"]?.focusedID == rangeTarget
            && nodes(in: host).first(where: { $0.identifier == "project-select-" + rangeTarget })?.focused == true,
            "Actual Shift-click selects the visible anchor-to-endpoint range and keeps its native endpoint focus")
        try expect(expectedRange != beforeRange && expectedRange != toggled(expectedRange, rangeTarget),
            "Range adds an unselected anchor and a later plain toggle would remove the focused endpoint")
        try await key(.keyDown, window: window, modifiers: [.shift])
        try expect(selected() == expectedRange && state.projectPresentation["Fictional Keyboard"]?.selectionAnchor == anchorID,
            "Actual Shift-Space-down selects the exact visible anchor-to-focus range without replacing its anchor")
        try expect(state.projectPresentation["Fictional Keyboard"]?.focusedID == rangeTarget
            && nodes(in: host).first(where: { $0.identifier == "project-select-" + rangeTarget })?.focused == true,
            "Range selection keeps the same actual native selector focus")
        try await key(.keyUp, window: window, modifiers: [.shift])
        try expect(selected() == expectedRange && state.projectPresentation["Fictional Keyboard"]?.selectionAnchor == anchorID,
            "Shift-Space-up delivers no duplicate toggle or range mutation")
        try expect(state.projectPresentation["Fictional Keyboard"]?.focusedID == rangeTarget
            && nodes(in: host).first(where: { $0.identifier == "project-select-" + rangeTarget })?.focused == true
            && String(describing: state.route) == routeBeforeRange && state.workspace.selectedCaptureID == detailBeforeRange,
            "Shift-Space preserves actual focus, route and open-detail ownership")
        try expect(ids.count == 4 && ids.last?.hasPrefix("note:") == true && taskStatus.count == 1, "Coverage includes two captures, one task and the authored project note")
        try expect(store.captures.filter(\.isTask).count == taskStatus.count
            && taskStatus.allSatisfy { id, completed in store.captures.first(where: { $0.id == id })?.isCompleted == completed },
            "Selecting a task does not complete, reopen or create another task")
        // Record default-policy traversal without imposing policy-on Tab reachability.
        for _ in 0..<8 {
            try await key(.keyDown, window: window, text: "\u{19}", code: 48, modifiers: [.shift])
            try await key(.keyUp, window: window, text: "\u{19}", code: 48, modifiers: [.shift])
            observedShiftTabFocus.append(state.projectPresentation["Fictional Keyboard"]?.focusedID ?? "none")
        }
        try expect(NSApp.isFullKeyboardAccessEnabled == keyboardNavigation, "The real system keyboard policy remains unchanged")
        let completed = checks
        try expect(completed >= 61, "All mandatory native mouse/focus/key/modifier/role checks must finish")
        print("PASS: \(checks) project selector keyboard checks passed")
    }
}
