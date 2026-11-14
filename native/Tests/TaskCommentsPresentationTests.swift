import AppKit
import ApplicationServices
import Darwin
import SwiftUI

@MainActor private final class TaskCommentsNotifications: ReminderNotificationClient {
    private(set) var calls = 0
    func authorization() async -> ReminderAuthorization { calls += 1; return .denied }
    func requestAuthorization() async throws -> Bool { calls += 1; return false }
    func pending() async -> [ScheduledReminder] { calls += 1; return [] }
    func add(_ reminder: ScheduledReminder) async throws { calls += 1 }
    func removePending(_ identifiers: [String]) { calls += 1 }
    func removeDelivered(_ identifiers: [String]) { calls += 1 }
}

/// Read only this process's native accessibility objects, on the main actor.
/// Native subviews are consulted only to locate the editor for an AX node;
/// visibility assertions use the accessibility tree, never hidden subviews.
@MainActor private struct TaskCommentsNode {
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
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"),
         value("accessibilityValue"), attribute("AXValue")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var children: [Any] {
        var result: [Any] = []
        for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(key) as? [Any] { result += values }
        }
        if let values = attribute("AXChildren") as? [Any] { result += values }
        return result
    }
}

@MainActor private struct TaskCommentsRoot: View {
    @ObservedObject var state: AppState
    var body: some View {
        if let capture = state.selectedCapture, let draft = state.selectedDraft {
            DetailScreen(state: state, capture: capture, draft: draft).id(capture.id)
        }
    }
}

/// Exercises the actual task page with fictional local records and own-window
/// native actions. It neither activates another app nor reads the clipboard,
/// personal archive, network or notification service. This is a focused UI
/// regression gate, not physical-keyboard or whole-product qualification.
@main @MainActor private final class TaskCommentsPresentationTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static var evidence: [[String: Any]] = []
    private var result: Int32 = 1

    @MainActor private final class Services {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinTaskCommentsQA-\(UUID())")
        let preferenceName = "DaBinTaskCommentsQA.\(UUID())"
        let defaults: UserDefaults
        let store: CaptureStore
        let previews: PreviewService
        let auto: AutoCaptureService
        let notifications = TaskCommentsNotifications()
        let state: AppState
        init() throws {
            defaults = UserDefaults(suiteName: preferenceName)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            store = try CaptureStore(root: root, repairArchiveOnOpen: false)
            previews = PreviewService(store: store, defaults: defaults)
            auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
                pasteboardProvider: { fatalError("Task comments QA must not read the clipboard") },
                sourceApplicationProvider: { nil })
            state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: notifications), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Task comments QA must not write the clipboard") }),
                folderOpener: { _ in fatalError("Task comments QA must not open Finder") })
        }
        func close() {
            store.failureInjector = nil
            previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown()
            state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
            defaults.removePersistentDomain(forName: preferenceName)
            try? FileManager.default.removeItem(at: root)
        }
    }

    static func main() {
        setbuf(stdout, nil)
        let application = NSApplication.shared, delegate = TaskCommentsPresentationTests()
        application.setActivationPolicy(.accessory); application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
                print("COMPLETE: TaskCommentsPresentationTests finished every fixture and cleanup")
            } catch { fputs("Task comments presentation QA failed: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TaskCommentsPresentationTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw failure(message) }
    }
    private static func nodes(_ host: NSView, native: Bool = false) -> [TaskCommentsNode] {
        host.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>(), result: [TaskCommentsNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 60, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = TaskCommentsNode(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
            if native, let view = object as? NSView { view.subviews.forEach { visit($0, depth: depth + 1) } }
        }
        visit(host, depth: 0)
        NSAccessibility.unignoredChildren(from: [host]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func settle(_ host: NSView) async throws {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(40)) }
    }
    private static func find(_ host: NSView, _ id: String) async throws -> TaskCommentsNode {
        for _ in 0..<8 {
            if let node = nodes(host).first(where: { $0.identifier == id }) { return node }
            try await settle(host)
        }
        throw failure("Missing accessible control \(id); visible identifiers: \(nodes(host).compactMap(\.identifier))")
    }
    private static func press(_ host: NSView, _ id: String) async throws {
        let target = try await find(host, id)
        try expect(target.press(), "\(id) accepts its native accessibility action")
        try await settle(host)
    }
    private static func screenFrame(_ view: NSView) -> NSRect {
        guard let window = view.window else { return .zero }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
    private static func composer(_ host: NSView) async throws -> NSTextView {
        let target = try await find(host, "capture-comment-composer")
        if let editor = target.object as? NSTextView { return editor }
        let editors = nodes(host, native: true).compactMap { $0.object as? NSTextView }
            .filter { $0.isEditable && !$0.isFieldEditor && !$0.isHiddenOrHasHiddenAncestor }
        guard let editor = editors.first(where: { view in
            let frame = screenFrame(view), overlap = frame.intersection(target.frame)
            let area = min(frame.width * frame.height, target.frame.width * target.frame.height)
            return area > 0 && !overlap.isNull && overlap.width * overlap.height / area > 0.5
        }) else { throw failure("The comment composer must map to its actual native text editor") }
        return editor
    }
    private static func enter(_ text: String, in host: NSView) async throws {
        let editor = try await composer(host)
        try expect(host.window?.makeFirstResponder(editor) == true,
            "The visible comment composer accepts own-window native editing focus")
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await settle(host)
        try expect(editor.string == text, "The native editor retains every entered Unicode character")
        _ = host.window?.makeFirstResponder(nil)
        try await settle(host)
    }
    private static func visible(_ node: TaskCommentsNode, in host: NSView, reason: String) throws {
        let viewport = screenFrame(host).insetBy(dx: -1, dy: -1), frame = node.frame
        try expect(frame.width > 0 && frame.height > 0 && viewport.contains(frame), reason)
    }
    private static func render(_ host: NSView, output: URL, name: String) throws {
        let size = host.bounds.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw failure("Cannot allocate screenshot")
        }
        bitmap.size = size; host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode screenshot") }
        try data.write(to: output.appendingPathComponent(name + "@2x.png"))
    }

    private static func fixture(width: CGFloat, output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let source = "Fictional brief: prepare the homepage concept and send the first draft on Friday."
        let task = try services.store.createTask(text: source)
        task.title = "Prepare the homepage concept"
        try services.store.save()
        let first = try services.store.appendComment(task, text: "Client approved the direction. Keep the next version simple.")
        let second = try services.store.appendComment(task, text: "Check the mobile layout before sharing.")
        let other = try services.store.createTask(text: "Another fictional project task")
        let savedTitle = task.title, receiptDate = task.capturedAt
        services.state.openCapture(task.id)
        guard let draft = services.state.selectedDraft else { throw failure("Opening a task must provide its recoverable draft") }
        let host = NSHostingView(rootView: TaskCommentsRoot(state: services.state)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 1))
            .environment(\.displayScale, 2).environment(\.daBinTooltipsEnabled, false)
            .preferredColorScheme(.light).background(Palette.background))
        let size = CGSize(width: width, height: 900)
        host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settle(host)
        // SwiftUI creates parts of its AX tree lazily. Ask the accessibility
        // server for this fixture's own windows before reading native nodes,
        // matching the established detail-navigation fixture. The detached
        // server request leaves MainActor available to service AppKit's reply.
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "This fixture exposes its own process accessibility hierarchy")
        try await settle(host)
        try expect(abs(host.bounds.width - width) < 1 && abs(window.contentLayoutRect.width - width) < 1,
            "The actual task viewport remains \(Int(width)) points wide")
        try render(host, output: output, name: "task-comments-\(Int(width))-before-assertions")
        let initialGeometry: [String: Any] = ["widthPoints": width, "hostFrame": NSStringFromRect(host.frame),
            "windowFrame": NSStringFromRect(window.frame), "windowKey": window.isKeyWindow,
            "applicationActive": NSApp.isActive, "nodes": nodes(host).map {
                ["identifier": $0.identifier ?? "", "label": $0.label, "frame": NSStringFromRect($0.frame)]
            }]
        try JSONSerialization.data(withJSONObject: initialGeometry, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("task-comments-\(Int(width))-initial-geometry.json"))
        let sourceNode = try await find(host, "task-source-text")
        // The task page supplies the outer AX container identity; SwiftUI
        // coalesces the shared panel's container rather than exposing both IDs.
        _ = try await find(host, "detail-pane-comments")
        let firstCard = try await find(host, "capture-comment-card-" + first.id.uuidString)
        let secondCard = try await find(host, "capture-comment-card-" + second.id.uuidString)
        try visible(firstCard, in: host, reason: "The first saved comment is readable on initial open, without pressing Add")
        try visible(secondCard, in: host, reason: "The second saved comment is readable on initial open, without pressing Add")
        try expect(sourceNode.frame.minY >= firstCard.frame.maxY - 1,
            "Saved comments appear after the task source, in document reading order")
        try expect(!nodes(host).contains { $0.identifier == "capture-comment-composer" },
            "A clean task initially shows its saved conversation without an empty editor")
        for entry in [first, second] {
            _ = try await find(host, "edit-comment-" + entry.id.uuidString)
            _ = try await find(host, "delete-comment-" + entry.id.uuidString)
        }
        try render(host, output: output, name: "task-comments-\(Int(width))-initial")

        try await press(host, "detail-section-comments")
        let added = "Send revised sketches tomorrow · שלום · 日本語"
        try await enter(added, in: host)
        try expect(draft.commentComposer == added, "Native input updates the recoverable comment draft")
        try await press(host, "capture-post-comment")
        try expect(task.commentThread.map(\.text) == [first.text, second.text, added]
            && draft.commentComposer.isEmpty, "Posting appends exactly one saved comment after the existing conversation")
        try expect(!nodes(host).contains { $0.identifier == "capture-comment-composer" },
            "A successful post returns the task to reading its saved conversation")
        let postedID = task.commentThread.last!.id
        _ = try await find(host, "capture-comment-card-" + postedID.uuidString)
        try await press(host, "edit-comment-" + first.id.uuidString)
        try expect(draft.editingCommentID == first.id && draft.commentComposer == first.text,
            "Edit opens the chosen saved entry in the composer")
        let revised = "Client approved the direction. Use a simpler navigation."
        try await enter(revised, in: host)
        try await press(host, "capture-post-comment")
        try expect(task.commentThread.map(\.id) == [first.id, second.id, postedID]
            && task.commentThread.first?.text == revised && draft.editingCommentID == nil,
            "Saving an edit updates its existing identity without changing conversation order or adding a reply")

        try await press(host, "detail-section-comments")
        let pending = "  Unposted next step\nKeep these spaces · Résumé  "
        try await enter(pending, in: host)
        let beforeClose = task.commentThread
        let closingEditor = try await composer(host)
        try expect(window.makeFirstResponder(closingEditor), "The composer owns editing focus before Close")
        try await press(host, "capture-close-comment-composer")
        try expect(!nodes(host).contains { $0.identifier == "capture-comment-composer" }
            && draft.commentComposer == pending && task.commentThread == beforeClose
            && window.firstResponder !== closingEditor,
            "Close releases hidden editing focus and retains unposted text verbatim without committing it")
        _ = try await find(host, "capture-comment-card-" + first.id.uuidString)
        try await press(host, "detail-section-comments")
        let continuedEditor = try await composer(host)
        try expect(continuedEditor.string == pending,
            "Continue comment reopens the exact unfinished text after Close")

        // Navigation uses the real state route; asserted comment actions above
        // still go through native controls rather than application commands.
        services.state.openCapture(other.id); try await settle(host)
        try expect(services.state.selectedDraft?.commentComposer.isEmpty == true,
            "Another task cannot inherit this task's unfinished reply")
        services.state.openCapture(task.id); try await settle(host)
        try expect(services.state.selectedDraft === draft && draft.commentComposer == pending,
            "Returning to the task restores its original comment draft owner")
        let returnedEditor = try await composer(host)
        try expect(returnedEditor.string == pending,
            "Returning to an unfinished comment opens its native editor automatically")

        services.store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        try await press(host, "capture-post-comment")
        try expect(draft.hasError && draft.commentComposer == pending && task.commentThread == beforeClose,
            "A failed comment save retains the exact draft and all committed entries")
        services.store.failureInjector = nil
        try await press(host, "capture-post-comment")
        try expect(task.commentCount == 4 && draft.commentComposer.isEmpty,
            "Retrying after storage recovers adds the pending comment exactly once")
        try expect(task.originalText == source && task.title == savedTitle && task.capturedAt == receiptDate,
            "Comment operations preserve the task's authored title, original source and capture date")
        services.state.persistDrafts()
        let reopened = try CaptureRepository(root: services.root).load()
        try expect(reopened.first { $0.id == task.id }?.commentEntries == task.commentThread,
            "Comments and edits survive reloading the committed metadata repository")
        try expect(services.notifications.calls == 0 && !NSApp.isActive && !window.isKeyWindow,
            "The focused fixture leaves notification permissions and desktop activation untouched")
        try render(host, output: output, name: "task-comments-\(Int(width))-saved")
        evidence.append(["widthPoints": Int(width), "heightPoints": Int(size.height),
            "savedCommentIDs": task.commentThread.map { $0.id.uuidString }, "checks": checks])
    }

    private static func click(_ node: TaskCommentsNode, in window: NSWindow) throws {
        let center = NSPoint(x: node.frame.midX, y: node.frame.midY)
        try expect(window.frame.contains(center), "The pointer action is inside the fixture")
        let point = window.convertPoint(fromScreen: center)
        let time = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: time + 0.01, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else { throw failure("Missing pointer events") }
        NSApp.postEvent(up, atStart: true); window.sendEvent(down)
        if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber, "The mouse-up targets the same panel")
            window.sendEvent(remaining)
        }
    }

    private static func key(_ text: String, code: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [],
                            in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
                else { throw failure("Missing keyboard event") }
            // NSApplication normally offers command shortcuts to the key
            // window before delivering unhandled keys to its responder.
            if type == .keyDown, modifiers.contains(.command), window.performKeyEquivalent(with: event) { continue }
            window.sendEvent(event)
        }
    }

    private static func taskPanelInput(width: CGFloat) async throws {
        let services = try Services(); defer { services.close() }
        let state = services.state
        let task = try services.store.createTask(text: "Review the bound proof")
        try expect(state.scheduleTask(task, day: state.currentDayKey), "Schedule the task in Today")
        state.isBoardVisible = true; state.showReminders()
        let host = DailyCaptureHostingView(state: state)
        let size = NSSize(width: width, height: 920)
        let window = DailyCapturePanel(contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        host.frame = NSRect(origin: .zero, size: size)
        window.isReleasedWhenClosed = false; window.becomesKeyOnlyIfNeeded = false
        window.captureHostingView = host; window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil)
        try await settle(host)
        let ax = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 3)
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        }.value
        try expect(ax == .success, "The fixture exposes its own native controls")
        let card = try await find(host, "today-task-card-" + task.id.uuidString)
        try expect(!card.frame.isEmpty, "The task is present in the Tasks page")
        state.openCapture(task.id)
        try await settle(host)
        try click(try await find(host, "detail-section-comments"), in: window)
        try await settle(host)
        let editor = try await composer(host)
        try expect(window.firstResponder === editor, "Clicking Add comment puts the caret directly in the visible editor, got \(String(describing: window.firstResponder))")
        guard let draft = state.selectedDraft else { throw failure("No draft for the open task") }
        try key(" ", code: 49, in: window); try await settle(host)
        try key("\r", code: 36, modifiers: .command, in: window); try await settle(host)
        try expect(task.commentThread.isEmpty && draft.commentComposer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "Whitespace cannot create a comment with the keyboard shortcut")
        editor.selectAll(nil)
        try key("a", in: window); try await settle(host)
        try expect(draft.commentComposer == "a", "Typing immediately after Add comment reaches the reply")
        try key("\r", code: 36, in: window); try key("b", code: 11, in: window)
        try await settle(host)
        try expect(draft.commentComposer == "a\nb", "Return adds a line to the current reply")
        try click(try await find(host, "capture-post-comment"), in: window); try await settle(host)
        try expect(task.commentThread.map(\.text) == ["a\nb"], "A pointer post commits the active text editor exactly once")

        state.showReminders(); try await settle(host)
        state.openCapture(task.id, focus: "comment"); try await settle(host)
        let deepLinkEditor = try await composer(host)
        try expect(window.firstResponder === deepLinkEditor, "The task card’s Add comment action opens a ready-to-type composer")
        try key("c", code: 8, in: window); try await settle(host)
        try expect(draft.commentComposer == "c", "Typing after the task menu action reaches the correct task")
        try key("\r", code: 36, modifiers: .command, in: window); try await settle(host)
        try expect(task.commentThread.map(\.text) == ["a\nb", "c"] && draft.commentComposer.isEmpty,
            "Command-Return posts the focused reply exactly once")
        let saved = try CaptureRepository(root: services.root).load()
        try expect(saved.first { $0.id == task.id }?.commentEntries == task.commentThread,
            "Both replies persist across reopening the task archive")
    }

    private static func run() async throws {
        let nativeDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let output = ProcessInfo.processInfo.environment["DABIN_TASK_COMMENTS_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? nativeDirectory.appendingPathComponent("build/qa/task-comments")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for width in [CGFloat(400), 1_000] { try await fixture(width: width, output: output) }
        for width in [CGFloat(400), 1_000] { try await taskPanelInput(width: width) }
        let report: [String: Any] = ["suite": "TaskCommentsPresentationTests", "checks": checks, "fixtures": evidence,
            "scope": "Native task detail presentation, accessibility actions, editable text, comment persistence and draft navigation; fictional local data only. Not physical keyboard or external accessibility qualification."]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("task-comments-report.json"))
        print("PASS: \(checks) task comment presentation, save, edit, draft and failure-retention checks; renders: \(output.path)")
    }
}
