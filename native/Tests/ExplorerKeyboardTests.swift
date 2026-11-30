import AppKit
import ApplicationServices
import Darwin
import Foundation
import SwiftUI

@MainActor private final class ExplorerKeyboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class ExplorerKeyboardNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct ExplorerKeyboardAX {
    let object: NSObject
    func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    var identifier: String? {
        if let value = value("accessibilityIdentifier") as? String { return value }
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector, with: "AXIdentifier" as NSString)?.takeUnretainedValue() as? String
    }
    var frame: NSRect {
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
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

/// Native grouped-scroll keyboard integration, not direct state/handler invocation.
/// The only key/mouse events are sent to this process's synthetic window. All
/// captures/preferences are temporary; no real clipboard or user archive.
@main @MainActor private final class ExplorerKeyboardTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = ExplorerKeyboardTests()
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
            }
            catch { result = 1; fputs("Explorer keyboard QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: ExplorerKeyboardTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "ExplorerKeyboardTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func settle(_ view: NSView, milliseconds: Int = 120) async throws {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(milliseconds))
        view.layoutSubtreeIfNeeded()
    }

    private static func viewport(in view: NSView) -> WorkspaceLazyViewportView? {
        if let viewport = view as? WorkspaceLazyViewportView { return viewport }
        return view.subviews.lazy.compactMap { viewport(in: $0) }.first
    }

    private static func rowID(_ id: UUID) -> String { "capture:" + id.uuidString }

    private static func nodes(in view: NSView) -> [ExplorerKeyboardAX] {
        var seen = Set<ObjectIdentifier>()
        var result: [ExplorerKeyboardAX] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 36, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ExplorerKeyboardAX(object: object)
            result.append(node)
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    /// Inspect only the mounted lazy subtree after its semantic marker exists.
    /// Unlike asking a List for every AX row, this does not request offscreen
    /// groups. Visibility and realization are measured from native frames.
    private static func control(for id: UUID, in viewport: WorkspaceLazyViewportView,
                                prefix: String = "workspace-item-") -> ExplorerKeyboardAX? {
        guard viewport.materializedRows[rowID(id)] != nil,
              let document = viewport.scrollView?.documentView else { return nil }
        // SwiftUI exposes descendants through the owning host, not necessarily
        // through NSScrollView.documentView's native accessibility wrapper.
        let host = viewport.window?.contentView ?? document
        return nodes(in: host).first { $0.identifier == prefix + id.uuidString }
    }

    private static func visible(_ id: UUID, in viewport: WorkspaceLazyViewportView) -> Bool {
        guard let frame = viewport.materializedRows[rowID(id)], let scroll = viewport.scrollView else { return false }
        return frame.intersects(scroll.contentView.bounds)
    }

    private static func click(_ control: ExplorerKeyboardAX, in window: NSWindow,
                              modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1) throws {
        let point = window.convertPoint(fromScreen: NSPoint(x: control.frame.midX, y: control.frame.midY))
        let now = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: modifiers,
            timestamp: now, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: modifiers,
            timestamp: now + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: clickCount, pressure: 0) else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 900)
        }
        // Let NSApplication dispatch both owned events, including its current
        // event and local-monitor provenance. The queued release is available
        // if native button tracking consumes it in a nested event loop.
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
    }

    private static func key(_ characters: String, code: UInt16, in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
                throw NSError(domain: "ExplorerKeyboardTests", code: 901)
            }
            // Deliberately use the application dispatch path: it executes the
            // viewport helper's local input monitor before native key handling.
            NSApp.sendEvent(event)
        }
    }

    private static func ordered(_ state: AppState) -> [Capture] {
        ExplorerQuery.sections(ExplorerQuery.items(state.store.captures, workspace: state.workspace,
            project: state.libraryProject, filter: state.filter, pinnedOnly: state.libraryPinnedOnly),
            grouping: state.workspace.explorerGrouping).flatMap(\.captures)
    }

    private static func run() async throws {
        let watchdog = DispatchWorkItem {
            FileHandle.standardError.write(Data("FAIL: Explorer keyboard regression exceeded 45 seconds\n".utf8))
            _exit(124)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 45, execute: watchdog)
        defer { watchdog.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinExplorerKeyboard-\(UUID().uuidString)")
        let suite = "DaBinExplorerKeyboard.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 1_791_000_000)
        let fixtures = (0..<96).map { index in
            let link = index < 16
            let capture = Capture(capturedAt: date.addingTimeInterval(Double(96 - index)),
                timeZone: TimeZone(secondsFromGMT: 0)!, kind: link ? .link : .text,
                originalURL: link ? "https://example.invalid/keyboard/\(index)" : nil,
                originalText: "Fictional keyboard receipt \(index)", title: "Keyboard fixture \(index)")
            capture.projectName = "Keyboard fixture project"
            capture.previewState = link ? "unavailable" : "ready"
            return capture
        }
        try CaptureRepository(root: root).save(fixtures)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Keyboard QA must not read a clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ExplorerKeyboardNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Keyboard QA must not write a clipboard") }))
        defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown(); auto.shutdown() }
        state.route = .library
        state.isBoardVisible = true
        state.libraryProject = "Keyboard fixture project"
        state.workspace.explorerGrouping = .type
        state.workspace.explorerShowsDailyFiles = false
        let initialOrder = ordered(state)
        let restored = initialOrder[38]
        restored.hasCustomTitle = true
        let initial = initialOrder[39]
        state.workspace.selectedCaptureID = restored.id
        let hosting = NSHostingView(rootView: ExplorerScreen(state: state).environment(\.daBinWorkspaceStyle, .classic))
        hosting.sizingOptions = []
        hosting.frame = NSRect(x: 0, y: 0, width: 1_000, height: 560)
        let window = ExplorerKeyboardWindow(contentRect: NSRect(x: 100, y: 100, width: 1_000, height: 560),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await settle(hosting, milliseconds: 250)
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "Own-process native row accessibility initializes")
        try await settle(hosting)
        window.makeKey()
        try await settle(hosting)
        try expect(window.isKeyWindow, "The synthetic fixture receives keyboard focus (active: \(NSApp.isActive), responder: \(String(describing: window.firstResponder)))")
        guard let viewport = viewport(in: hosting), let scroll = viewport.scrollView else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 902,
                          userInfo: [NSLocalizedDescriptionKey: "Project restoration did not materialize its selected capture in the bounded native viewport"])
        }
        try expect(visible(restored.id, in: viewport), "Restored project selection is visible")
        guard let restoredControl = control(for: restored.id, in: viewport) else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 903,
                userInfo: [NSLocalizedDescriptionKey: "The visible restored row has no native content-opening target"])
        }
        let project = state.libraryProject
        let filter = state.filter
        let historyIndex = state.navigationHistory.index
        try click(restoredControl, in: window)
        try await settle(hosting)
        try expect(state.route == .library && state.workspace.selectedCaptureID == restored.id
            && state.navigationHistory.index == historyIndex,
            "One native click previews the capture without leaving the wide Explorer or adding history")
        try click(restoredControl, in: window, clickCount: 2)
        try await settle(hosting)
        try expect(state.route == .detail && state.selectedCapture?.id == restored.id
            && state.workspace.selectedCaptureID == restored.id,
            "The second click opens the previewed capture in full detail")
        state.back()
        try await settle(hosting)
        try expect(state.route == .library && state.libraryProject == project && state.filter == filter
            && state.workspace.selectedCaptureID == restored.id && state.navigationHistory.index == historyIndex,
            "Back restores the Explorer scope and selected capture after an ordinary content open")
        try expect(Self.viewport(in: hosting) === viewport && visible(restored.id, in: viewport),
            "The restored Explorer retains its native bounded viewport and visible selected row")
        guard let initialControl = control(for: initial.id, in: viewport) else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 904,
                userInfo: [NSLocalizedDescriptionKey: "The current restored viewport has no adjacent selection target"])
        }
        try click(initialControl, in: window, modifiers: .command)
        try await settle(hosting)
        try expect(state.workspace.selectedCaptureID == initial.id && state.route == .library,
                   "A real Command-click selects the expanded row without opening details; route=\(state.route), selected=\(state.workspace.selectedCaptureID?.uuidString ?? "none")")
        print("FOCUS after click: \(String(describing: window.firstResponder)); active \(NSApp.isActive); materialized rows \(viewport.materializedRows.count); selected \(state.workspace.selectedCaptureID?.uuidString ?? "none")")

        var measuredKeyboardFrames: [UUID: NSRect] = [:]
        for index in 40...59 {
            try key("\u{F701}", code: 125, in: window)
            try await settle(hosting, milliseconds: 70)
            try expect(state.workspace.selectedCaptureID == initialOrder[index].id,
                       "Arrow Down selects logical capture \(index) through the actual native responder (selected: \(state.workspace.selectedCaptureID?.uuidString ?? "none"), expected: \(initialOrder[index].id), responder: \(String(describing: window.firstResponder)), materialized rows: \(viewport.materializedRows.count))")
            try expect(visible(initialOrder[index].id, in: viewport),
                       "Arrow Down scrolls capture \(index) into the recycled native viewport")
            measuredKeyboardFrames[initialOrder[index].id] = viewport.materializedRows[rowID(initialOrder[index].id)]
        }
        try expect(!visible(initial.id, in: viewport) && viewport.materializedRows.count <= 64,
                   "Keyboard traversal leaves the original row offscreen while grouped native realization stays bounded")
        for index in stride(from: 58, through: 39, by: -1) {
            try key("\u{F700}", code: 126, in: window)
            try await settle(hosting, milliseconds: 70)
            try expect(state.workspace.selectedCaptureID == initialOrder[index].id,
                       "Arrow Up restores logical capture \(index), including a previously recycled row")
        }
        try expect(visible(initial.id, in: viewport), "Returning with Arrow Up rematerializes and reveals the original row")

        // A store mutation arms viewport preservation. A subsequent real local
        // key event must cancel it so the requested row stays in view after the
        // entire 0.6-second restoration window, not snap back to the old anchor.
        let beforeMoveY = scroll.contentView.bounds.minY
        let formerViewportHeight = scroll.contentView.bounds.height
        // Reuse real frames measured during the first native Down traversal.
        // Five short cards may legitimately fit without any scroll. A target
        // beyond two viewports cannot stay fully visible unless the clip moves
        // beyond the entire former viewport, even with minimal reveal behavior.
        guard let farTarget = initialOrder[40...59].first(where: {
            measuredKeyboardFrames[$0.id].map { $0.minY - beforeMoveY > formerViewportHeight * 2 } == true
        }), let measuredFarFrame = measuredKeyboardFrames[farTarget.id] else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 905,
                userInfo: [NSLocalizedDescriptionKey: "Native fixture has no measured far target beyond two viewports: beforeY=\(beforeMoveY), height=\(formerViewportHeight), frames=\(measuredKeyboardFrames)"])
        }
        let mutationStarted = ProcessInfo.processInfo.systemUptime
        _ = try store.capture(text: "An automatic fixture arriving during keyboard reading", at: date.addingTimeInterval(200),
                              receipt: .automatic(.automaticClipboard), projectName: state.libraryProject)
        let currentOrder = ordered(state)
        let selectedIndex = currentOrder.firstIndex { $0.id == initial.id }!
        let targetIndex = currentOrder.firstIndex { $0.id == farTarget.id }!
        let moveCount = targetIndex - selectedIndex
        let afterInsertionTarget = currentOrder[targetIndex]
        try expect(moveCount > 0 && moveCount <= 20
                   && measuredFarFrame.minY - beforeMoveY > formerViewportHeight * 2,
            "The native measured destination lies beyond two complete viewports before insertion")
        // Move farther than the entire former viewport, during the guard's
        // 0.6-second lifetime. The native viewport need not center its row exactly;
        // the real contract is honoring navigation without snapping back.
        for offset in 1...moveCount {
            try key("\u{F701}", code: 125, in: window)
            try await settle(hosting, milliseconds: 20)
            try expect(state.workspace.selectedCaptureID == currentOrder[selectedIndex + offset].id,
                       "A real keyboard move wins over the pending insertion anchor (step \(offset))")
        }
        let issuedWithin = ProcessInfo.processInfo.systemUptime - mutationStarted
        try expect(issuedWithin < 0.6,
            "All \(moveCount) deliberate native keys reach the far destination before the 0.6-second insertion guard expires (\(issuedWithin)s)")
        try await settle(hosting, milliseconds: 750)
        let finalViewport = [
            "selected=\(state.workspace.selectedCaptureID?.uuidString ?? "none"), expected=\(afterInsertionTarget.id)",
            "visible=\(visible(afterInsertionTarget.id, in: viewport)), clip=\(scroll.contentView.bounds)",
            "targetFrame=\(String(describing: viewport.materializedRows[rowID(afterInsertionTarget.id)]))",
            "formerFrame=\(String(describing: viewport.materializedRows[rowID(initial.id)])), beforeY=\(beforeMoveY), deltaY=\(scroll.contentView.bounds.minY - beforeMoveY), formerViewportHeight=\(formerViewportHeight)",
            "nativeMeasuredFarFrame=\(measuredFarFrame), keyCount=\(moveCount), keySeconds=\(issuedWithin)",
            "anchor=\(String(describing: WorkspaceZoomScrollAnchors.remember(near: viewport)))",
            "history=\(String(describing: state.workspaceViewport))"
        ].joined(separator: "; ")
        try expect(state.workspace.selectedCaptureID == afterInsertionTarget.id
                   && visible(afterInsertionTarget.id, in: viewport),
                   "Intentional keyboard selection remains visible after the viewport guard expires; " + finalViewport)
        try expect(scroll.contentView.bounds.minY - beforeMoveY > scroll.contentView.bounds.height
                   && !visible(initial.id, in: viewport),
                   "After guard expiry navigation stays beyond the entire former viewport, with the former selection offscreen; " + finalViewport)
        try key("\r", code: 36, in: window)
        try await settle(hosting)
        try expect(state.route == .detail && state.selectedCapture?.id == afterInsertionTarget.id,
                   "Return opens the keyboard-selected recycled capture, not a stale row")
        let availableRows = viewport.materializedRows.count
        try expect(availableRows > 0 && availableRows <= 64,
                   "Keyboard traversal keeps grouped native realization bounded")
        try expect(Set(viewport.logicalRowIDs.filter { $0.hasPrefix("capture:") }) == Set(store.captures.map { rowID($0.id) }),
                   "The bounded viewport preserves every logical capture after live insertion")
        state.back()
        state.workspace.selectedCaptureID = restored.id
        hosting.rootView = ExplorerScreen(state: state).environment(\.daBinWorkspaceStyle, .bubble)
        try await settle(hosting, milliseconds: 200)
        guard let bubbleViewport = Self.viewport(in: hosting) else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 905)
        }
        // The bounded group may have been released during keyboard traversal.
        if !visible(restored.id, in: bubbleViewport) {
            bubbleViewport.reveal(rowID: rowID(restored.id))
            try await settle(hosting, milliseconds: 250)
        }
        guard let title = control(for: restored.id, in: bubbleViewport, prefix: "capture-open-title-"),
              title.frame.width > 0, title.frame.height > 0 else {
            throw NSError(domain: "ExplorerKeyboardTests", code: 906,
                          userInfo: [NSLocalizedDescriptionKey: "The Bubble title has no usable native open target"])
        }
        state.workspace.selectedCaptureID = nil
        try click(title, in: window, modifiers: .command)
        try await settle(hosting)
        try expect(state.route == .library && state.workspace.selectedCaptureID == restored.id,
                   "Command-click on the Bubble title selects the owning Explorer row")
        // A visible native field editor must hand focus back on an explicit
        // row click; delayed mounts must still defer to ongoing text entry.
        let editor = NSTextField(string: "input")
        editor.frame = NSRect(x: 750, y: 15, width: 180, height: 24)
        hosting.addSubview(editor)
        defer { editor.removeFromSuperview() }
        try click(ExplorerKeyboardAX(object: editor), in: window)
        try await settle(hosting)
        try expect(window.firstResponder is NSTextView, "A real text-field click owns the native field editor before the row handoff")
        try key("x", code: 7, in: window)
        try await settle(hosting, milliseconds: 70)
        try expect(editor.stringValue.contains("x") && editor.stringValue != "input",
                   "Real typing stays in the active native text field before a deliberate card click")
        try click(title, in: window)
        try await settle(hosting)
        try expect(state.route == .library && state.workspace.selectedCaptureID == restored.id,
                   "Single-click on the Bubble title previews the item in the wide Inspector")
        try expect(!(window.firstResponder is NSTextView),
                   "The explicit card click hands native focus back from the field editor to the card")
        let bubbleOrder = ordered(state)
        let restoredIndex = bubbleOrder.firstIndex { $0.id == restored.id }!
        let next = bubbleOrder[restoredIndex + 1]
        try key("\u{F701}", code: 125, in: window)
        try await settle(hosting, milliseconds: 70)
        try expect(state.workspace.selectedCaptureID == next.id && visible(next.id, in: bubbleViewport),
                   "Real Arrow Down after text-field-to-card handoff reaches the next logical card")
        try key("\u{F700}", code: 126, in: window)
        try await settle(hosting, milliseconds: 70)
        try expect(state.workspace.selectedCaptureID == restored.id && visible(restored.id, in: bubbleViewport),
                   "Real Arrow Up returns focus to the clicked card before Return")
        editor.removeFromSuperview()
        try key("\r", code: 36, in: window)
        try await settle(hosting)
        try expect(state.route == .detail && state.selectedCapture?.id == restored.id,
                   "Return opens the capture after a Bubble title click")
        print("PASS: \(checks) native Explorer keyboard checks; ordinary content open/Back, Command-click selection, \(40 + moveCount) Up/Down transitions, bounded grouped rows, project restoration, incoming capture, viewport-guard cancellation, and Return. Available rows: \(availableRows). Intake keys: \(moveCount), seconds: \(issuedWithin).")
    }
}
