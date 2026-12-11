import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class ReviewWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private final class ReviewNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor private struct ReviewNode {
    let object: NSObject

    func value(_ selectorName: String) -> Any? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    var labels: [String] {
        ["accessibilityIdentifier", "accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap {
            let object = value($0)
            return object as? String ?? (object as? NSAttributedString)?.string
        }
    }

    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }

    static func all(_ host: NSView) -> [Self] {
        var found = [Self](), seen = Set<ObjectIdentifier>()
        func visit(_ object: NSObject) {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = Self(object: object)
            found.append(node)
            for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                (node.value(key) as? [NSObject])?.forEach(visit)
            }
            if let view = object as? NSView { view.subviews.forEach(visit) }
        }
        visit(host)
        for case let item as NSObject in NSAccessibility.unignoredChildren(from: [host]) { visit(item) }
        return found
    }
}

/// Exercises native review controls with an injected model and a private archive.
@main @MainActor private final class LocalAssistanceReviewUITests: NSObject, NSApplicationDelegate {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared, delegate = LocalAssistanceReviewUITests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.exercise()
                result = 0
                print("COMPLETE: LocalAssistanceReviewUITests finished every fixture and cleanup")
            }
            catch { fputs("Task review UI failed: \(error.localizedDescription)\n", stderr) }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        }
    }

    private static func exercise() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-Review-UI-" + UUID().uuidString)
        let name = "DaBin.ReviewUITests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: name) else { throw Failure("Missing fixture defaults") }
        defaults.set(true, forKey: LocalAssistancePreference.enabledKey)
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: name) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: ReviewNotifications()),
            captureClipboard: CaptureClipboardService { _ in false })
        defer { previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        let project = "Mock print studio"
        try store.workspace.createProject(name: project, colorHex: "7568D8")
        let first = "Send proof by 2026-12-09."
        let second = "Write a summary."
        let source = try store.createNote(text: first + "\n" + second, projectName: project)
        let size = NSSize(width: 400, height: 475)
        let window = ReviewWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        var calls = 0
        func hostReview() -> NSView {
            let view = LocalAssistanceTaskReview(state: state, source: source, project: project, suggest: { inputs in
                guard inputs.map(\.id) == [source.id] else { throw Failure("Reader supplied a different caption") }
                calls += 1
                if calls == 1 { throw LocalAssistanceError.unavailable("Fixture model is unavailable") }
                return [.init(title: "Send proof", sourceID: source.id, evidence: first),
                        .init(title: "Write a summary", sourceID: source.id, evidence: second)]
            }).defaultAppStorage(defaults)
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            window.orderFront(nil)
            return host
        }
        let host = hostReview()
        _ = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 2)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows).rawValue
        }.value
        func node(in host: NSView, matching label: String) async throws -> ReviewNode {
            for _ in 0..<65 {
                host.layoutSubtreeIfNeeded()
                if let found = ReviewNode.all(host).first(where: { $0.labels.contains(where: { $0.hasPrefix(label) }) }) { return found }
                try await Task.sleep(for: .milliseconds(30))
            }
            throw Failure("Missing \(label). Found \(ReviewNode.all(host).flatMap(\.labels))")
        }
        func press(_ label: String) async throws {
            let target = try await node(in: host, matching: label)
            guard target.press() else { throw Failure("Control refused press: " + label) }
        }
        _ = try await node(in: host, matching: "Fixture model is unavailable")
        try await press("Try again")
        _ = try await node(in: host, matching: "Write a summary")
        guard store.captures.filter(\.isTask).isEmpty else { throw Failure("Drafting created a task before review") }
        try await press("Send proof")
        try await press("Use stated deadline")
        try await press("add-reviewed-caption-tasks")
        _ = try await node(in: host, matching: "Added 1 task")
        let tasks = store.captures.filter(\.isTask)
        guard tasks.count == 1, tasks[0].title == "Send proof", tasks[0].projectName == project,
              tasks[0].taskPlanning?.assistanceOrigin?.evidence == first,
              tasks[0].taskPlanning?.deadline == AssistanceTaskDeadline.stated(in: first) else {
            throw Failure("User selection, date or evidence changed during commit")
        }
        let again = hostReview()
        _ = try await node(in: again, matching: "Already added")
        guard store.captures.filter(\.isTask).count == 1, calls == 3 else { throw Failure("Reopening duplicated tasks or requests") }
        print("PASS: native review at 400 pt, model error and retry, citation, explicit deadline, selected task only and safe reopening.")
    }
}
