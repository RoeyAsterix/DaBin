import AppKit
import ApplicationServices
import CryptoKit
import Darwin
import PDFKit
import SwiftUI

private struct TaskAXRequest: Codable {
    let ownerPID: Int32
    let phase: String
    let actionID: String?
    let requiredIDs: [String]
    let forbiddenIDs: [String]
    var disabledAfter: String? = nil
}

private struct TaskAXReport: Codable {
    let clientPID: Int32
    let ownerPID: Int32
    let phase: String
    let checks: Int
    let nodeCount: Int
}

private enum TaskAXReader {
    static func read(_ request: TaskAXRequest, retries: Int = 5) throws -> TaskAXReport {
        var checks = 0
        func failure(_ message: String) -> NSError {
            NSError(domain: "TaskExternalAccessibilityTests", code: checks,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            checks += 1
            guard value() else { throw failure(message) }
        }
        let application = AXUIElementCreateApplication(request.ownerPID)
        AXUIElementSetMessagingTimeout(application, 3)
        func value(_ element: AXUIElement, _ attribute: String, leafRole: String? = nil) throws -> CFTypeRef? {
            var result: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
            // AppKit leaf controls, including the window titlebar buttons, can
            // report generic failure instead of unsupported for child lists.
            // Only traversal permits this; all label/value reads remain strict.
            if status == .failure, let leafRole,
               ["AXButton", "AXCheckBox", "AXRadioButton", "AXStaticText", "AXImage", "AXSlider", "AXProgressIndicator"].contains(leafRole) {
                print("AX_LEAF_NO_CHILDREN phase=\(request.phase) role=\(leafRole) attribute=\(attribute)")
                return nil
            }
            guard status == .success || status == .attributeUnsupported || status == .noValue else {
                throw failure("AX read \(attribute) returned \(status.rawValue) in \(request.phase)")
            }
            return result
        }
        func hierarchy() throws -> [(AXUIElement, String)] {
            var queue: [(AXUIElement, Int)] = [(application, 0)], visited: [AXUIElement] = [], result: [(AXUIElement, String)] = []
            var cursor = 0
            while cursor < queue.count {
                let (element, depth) = queue[cursor]; cursor += 1
                if visited.contains(where: { CFEqual($0, element) }) { continue }
                try expect(depth <= 60 && visited.count < 3_000, "External AX hierarchy remains bounded")
                visited.append(element)
                let role = try value(element, kAXRoleAttribute) as? String ?? ""
                let identifier = try value(element, kAXIdentifierAttribute) as? String ?? ""
                print("AX_NODE phase=\(request.phase) depth=\(depth) role=\(role) id=\(identifier)")
                // Flush before each label path so a native recursion leaves a
                // useful last-node trace instead of a false successful snapshot.
                for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute, kAXTitleUIElementAttribute] {
                    print("AX_ATTRIBUTE \(attribute)")
                    _ = try value(element, attribute)
                }
                result.append((element, identifier))
                for attribute in [kAXWindowsAttribute, kAXChildrenAttribute, kAXContentsAttribute, "AXVisibleChildren", "AXChildrenInNavigationOrder"] {
                    if let children = try value(element, attribute, leafRole: role) as? [AXUIElement] {
                        queue += children.map { ($0, depth + 1) }
                    }
                }
            }
            return result
        }
        func hasExpectedState(_ nodes: [(AXUIElement, String)]) throws -> Bool {
            let identifiers = Set(nodes.map(\.1))
            guard Set(request.requiredIDs).isSubset(of: identifiers),
                  Set(request.forbiddenIDs).isDisjoint(with: identifiers) else { return false }
            if let id = request.disabledAfter {
                guard let control = nodes.first(where: { $0.1 == id })?.0 else { return false }
                return try value(control, kAXEnabledAttribute) as? Bool == false
            }
            return true
        }
        if let action = request.actionID {
            let before = try hierarchy()
            guard let target = before.first(where: { $0.1 == action })?.0 else { throw failure("External AX cannot find action \(action)") }
            guard try !hasExpectedState(before) else { throw failure("The expected AX transition already occurred before pressing \(action)") }
            var names: CFArray?
            let namesStatus = AXUIElementCopyActionNames(target, &names)
            let isEnabled = try value(target, kAXEnabledAttribute) as? Bool
            try expect(namesStatus == .success && (names as? [String])?.contains(kAXPressAction as String) == true && isEnabled == true,
                       "The external control is enabled and advertises AXPress")
            // SwiftUI can return the generic AXFailure after dispatching
            // a press. Issue the action exactly once and verify the actual
            // transition below. Retrying could toggle or submit twice.
            let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
            try expect(result == .success || result == .failure, "External AXPress on \(action) returned \(result.rawValue)")
            print("AX_PRESS phase=\(request.phase) id=\(action) status=\(result.rawValue)")
            Thread.sleep(forTimeInterval: 0.35)
        }
        var after = try hierarchy()
        for _ in 0..<retries {
            if try hasExpectedState(after) { break }
            Thread.sleep(forTimeInterval: 0.2); after = try hierarchy()
        }
        let reachedExpectedState = try hasExpectedState(after)
        try expect(reachedExpectedState, "External AX did not reach its expected state in \(request.phase)")
        let identifiers = Set(after.map(\.1))
        for required in request.requiredIDs { try expect(identifiers.contains(required), "External AX exposes \(required) in \(request.phase)") }
        for forbidden in request.forbiddenIDs { try expect(!identifiers.contains(forbidden), "External AX omits obsolete \(forbidden) in \(request.phase)") }
        return TaskAXReport(clientPID: getpid(), ownerPID: request.ownerPID, phase: request.phase, checks: checks, nodeCount: after.count)
    }
}

@MainActor private final class TaskAXWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class TaskAXNotifications: ReminderNotificationClient {
    private(set) var requests = 0
    private(set) var additions = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { requests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { additions += 1 }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// The default gate uses the own-process AX API on MainActor. Its local fast
/// path calls SwiftUI synchronously, so it must never run on a detached thread.
/// Actions yield before the next read. Optional external-client mode targets
/// only its parent and never requests a new accessibility grant.
@main @MainActor private final class TaskExternalAccessibilityTests: NSObject, NSApplicationDelegate {
    private static let prefix = "DaBinTaskExternalAX-"
    private static var checks = 0
    private static var accessibilityChecks = 0
    private var result: Int32 = 1

    static func main() {
        setbuf(stdout, nil)
        if CommandLine.arguments.dropFirst().first == "--ax-trust" {
            print(AXIsProcessTrusted() ? "AX_TRUSTED" : "AX_PERMISSION_DENIED: no prompt requested")
            exit(AXIsProcessTrusted() ? 0 : 77)
        }
        if CommandLine.arguments.dropFirst().first == "--ax-client" {
            alarm(30)
            do { try client(); alarm(0); exit(0) }
            catch { fputs("EXTERNAL_AX_FAILURE: \(error)\n", stderr); exit((error as NSError).code == 77 ? 77 : 1) }
        }
        let application = NSApplication.shared
        let delegate = TaskExternalAccessibilityTests()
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
                print("COMPLETE: TaskExternalAccessibilityTests finished every fixture and cleanup")
            } catch { fputs("Task external accessibility QA failed: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TaskExternalAccessibilityTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }
    private static func settle(_ host: NSView) async throws {
        for _ in 0..<6 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(40)) }
    }

    private static func imageData() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 120,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let bytes = bitmap.bitmapData else {
            throw failure("Cannot allocate fictional artwork")
        }
        for y in 0..<120 { for x in 0..<160 {
            let at = y * bitmap.bytesPerRow + x * 3
            bytes[at] = x < 80 ? 24 : 240; bytes[at + 1] = x < 80 ? 180 : 120; bytes[at + 2] = 160
        } }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode artwork") }
        return data
    }

    private static func run() async throws {
        for style in [WorkspaceStyle.classic, .orbit] {
            for (kind, width) in [(CaptureKind.image, CGFloat(400)), (.pdf, CGFloat(980))] {
                try await fixture(kind: kind, width: width, style: style)
            }
        }
        print("PASS: \(checks + accessibilityChecks) task accessibility checks; Classic and Orbit image/PDF paths, real Orbit full-screen readers, MainActor own-process AX API by default, optional separate client, native open/disclosure actions, Captions preview labels, immutable source/reminder preservation and explicit follow-up completion")
    }

    private static func fixture(kind: CaptureKind, width: CGFloat, style: WorkspaceStyle) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "DaBin.TaskExternalAX." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let board = NSPasteboard(name: .init(suite))
        let store = try CaptureStore(root: root.appendingPathComponent("archive"))
        let previews = PreviewService(store: store, defaults: defaults)
        let notifications = TaskAXNotifications()
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("External AX QA never reads the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: notifications), autoCapture: auto,
            captureClipboard: CaptureClipboardService(pasteboard: board))
        defer {
            auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown()
            board.releaseGlobally(); defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let png = try imageData()
        let data: Data
        if kind == .pdf {
            guard let image = NSImage(data: png), let page = PDFPage(image: image) else { throw failure("Cannot create fictional PDF page") }
            let document = PDFDocument(); document.insert(page, at: 0)
            guard let result = document.dataRepresentation() else { throw failure("Cannot encode fictional PDF") }
            data = result
        } else { data = png }
        let capture = try await store.importData(data, filename: kind == .pdf ? "Fictional reference.pdf" : "Pasted image.png")
        capture.reminderAt = Date().addingTimeInterval(-300)
        capture.reminderTimeZoneID = TimeZone.current.identifier
        capture.reminderRevision = 1
        capture.notificationState = "delivered"
        let reminder = capture.reminderAt, originalKind = capture.kind, originalTitle = capture.title
        let sourceHash = SHA256.hash(data: data)
        state.showReminders()
        let theme = ThemeSettings(defaults: defaults)
        theme.setWorkspaceStyle(style)
        let host = NSHostingView(rootView: BoardView(state: state, theme: theme)
            .environment(\.daBinTooltipsEnabled, false))
        host.sizingOptions = []; host.frame = NSRect(x: 0, y: 0, width: width, height: 820)
        let hold = ProcessInfo.processInfo.environment["DABIN_TASK_AX_QA_HOLD"]
            ?? (CommandLine.arguments.contains("--hold-captions") ? "captions" : CommandLine.arguments.contains("--hold-tasks") ? "tasks" : nil)
        let window = TaskAXWindow(contentRect: NSRect(x: hold == nil ? -10_000 : 80,
            y: hold == nil ? -10_000 : 80, width: width, height: 820), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "DaBin Task Accessibility QA — Fictional"
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settle(host)
        if let hold {
            if hold == "captions" { state.selectWeeklyDay(capture.capturedAt); state.openCapture(capture.id) }
            print("HELD_FICTIONAL_AX_FIXTURE pid=\(getpid()) stage=\(hold) captureID=\(capture.id) width=\(width)")
            for _ in 0..<180 { try await Task.sleep(for: .seconds(1)) }
            throw failure("Manual AX fixture ended without an automated acceptance receipt")
        }
        let usesTaskPane = width >= 700
        if style == .orbit && !usesTaskPane {
            try await query(root: root, host: host, phase: "orbit-\(kind.rawValue)-inline-preview",
                action: "today-follow-up-open-" + capture.id.uuidString,
                required: ["orbit-task-detail-" + capture.id.uuidString, "card-media-open-" + capture.id.uuidString],
                forbidden: ["task-detail-scroll", "task-full-screen-reader"])
            try expect(state.route == .reminders && state.taskPaneSelectionID == capture.id,
                "Orbit's compact summary opens the same source's inline media preview")
        }
        // Classic retains its original media action. Orbit's wide summary
        // selects the detail pane directly; compact Orbit first reveals media.
        let openAction = style == .orbit && usesTaskPane ? "today-follow-up-open-" : "card-media-open-"
        try await query(root: root, host: host, phase: "\(style.rawValue)-\(kind.rawValue)-tasks-open", action: openAction + capture.id.uuidString,
            required: ["task-detail-scroll", "detail-follow-up-heading", "detail-follow-up-caption", "detail-follow-up-title", "detail-follow-up-complete",
                "task-preview-full-screen", "detail-pane-comments", "detail-section-comments", "detail-section-reminder"],
            forbidden: ["detail-content-label", "detail-section-picker", "capture-extended-canvas", "detail-title",
                "detail-section-task", "task-attachments-section", "capture-comment-composer"])
        let draft = state.detailDraft(for: capture)
        try expect(state.primaryBoardRoute == .reminders && (usesTaskPane
            ? state.route == .reminders && state.taskPaneSelectionID == capture.id
            : state.route == .detail && state.selectedCapture === capture && state.selectedDraft === draft),
            "External native card action selects the same follow-up in the wide Tasks pane or compact task page")
        if style == .orbit {
            let frame = window.frame, factor = state.workspaceZoom.factor
            try await query(root: root, host: host, phase: "orbit-\(kind.rawValue)-full-screen",
                action: "task-preview-full-screen", required: ["task-full-screen-reader", "task-full-screen-close"],
                forbidden: ["task-full-screen-unavailable"])
            guard let reader = NSApp.windows.first(where: {
                $0.identifier?.rawValue == "dabin-task-media-full-screen" && $0.isVisible
            }), let readerHost = reader.contentView else { throw failure("Orbit did not present its native media reader") }
            try expect(reader !== window && reader.screen.map { $0.frame == reader.frame } == true,
                "Orbit opens the actual image/PDF reader in a separate display-sized window")
            if kind == .pdf {
                func pdf(in view: NSView) -> PDFView? {
                    if let view = view as? PDFView { return view }
                    return view.subviews.lazy.compactMap { pdf(in: $0) }.first
                }
                for _ in 0..<20 where pdf(in: readerHost)?.document == nil { try await settle(readerHost) }
                guard let document = pdf(in: readerHost)?.document, let url = document.documentURL else {
                    throw failure("Orbit's full-screen PDF reader did not load the saved document")
                }
                try expect(try document.pageCount == 1 && SHA256.hash(data: Data(contentsOf: url)) == sourceHash,
                    "Orbit's native full-screen PDF reads the exact retained source bytes")
            }
            try await query(root: root, host: readerHost, phase: "orbit-\(kind.rawValue)-close-full-screen",
                action: "task-full-screen-close", required: ["task-detail-scroll", "task-preview-full-screen"],
                forbidden: ["task-full-screen-reader"])
            try expect(window.frame == frame && state.workspaceZoom.factor == factor
                       && (usesTaskPane ? state.taskPaneSelectionID == capture.id : state.selectedCapture === capture),
                "Closing Orbit's full-screen reader preserves the source selection, workspace geometry and scale")
        }
        try await query(root: root, host: host, phase: "\(kind.rawValue)-comments", action: "detail-section-comments",
            required: ["detail-pane-comments", "capture-comment-composer", "capture-close-comment-composer",
                "detail-follow-up-title", "task-preview-full-screen"], forbidden: ["detail-section-picker"])
        draft.commentComposer = "Fictional pending context · שלום · 日本語"
        try await query(root: root, host: host, phase: "\(kind.rawValue)-hide-composer", action: "capture-close-comment-composer",
            required: ["detail-pane-comments", "detail-section-comments", "detail-follow-up-title", "task-preview-full-screen"],
            forbidden: ["capture-comment-composer", "detail-section-picker"])
        try await query(root: root, host: host, phase: "\(kind.rawValue)-continue-comment", action: "detail-section-comments",
            required: ["detail-pane-comments", "capture-comment-composer", "detail-follow-up-title", "task-preview-full-screen"],
            forbidden: ["detail-section-picker"])
        try expect(draft.commentComposer == "Fictional pending context · שלום · 日本語", "External AX reads preserve the unposted multilingual draft")
        try expect(capture.kind == originalKind && !capture.convertedToTask && !capture.isTask && capture.reminderAt == reminder
            && capture.title == originalTitle && !capture.isCompleted, "Opening and inspecting a follow-up never converts, renames or completes its source")
        state.selectWeeklyDay(capture.capturedAt); state.openCapture(capture.id)
        try await settle(host)
        try await query(root: root, host: host, phase: "\(kind.rawValue)-captions-preview", action: nil,
            required: ["detail-pane-preview", "detail-content-label"], forbidden: ["detail-follow-up-heading"])
        try expect(state.selectedCapture === capture && state.primaryBoardRoute == .inbox,
            "The separate Captions path retains its original capture preview")
        try expect(capture.kind == originalKind && !capture.convertedToTask && capture.reminderAt == reminder,
            "External Captions hierarchy reads preserve the same source and reminder")
        state.showReminders(); state.openCapture(capture.id)
        try await settle(host)
        try await query(root: root, host: host, phase: "\(kind.rawValue)-complete-follow-up", action: "detail-follow-up-complete",
            required: ["detail-follow-up-complete", "detail-follow-up-caption", "detail-follow-up-title"], forbidden: ["detail-section-task"], disabledAfter: "detail-follow-up-complete")
        try expect(capture.reminderAt == nil && capture.kind == originalKind && !capture.convertedToTask && !capture.isCompleted,
            "Explicit follow-up completion clears its reminder without creating or completing a task")
        try expect(draft.commentComposer == "Fictional pending context · שלום · 日本語", "Follow-up completion preserves unposted context")
        state.showReminders(); try await settle(host); state.openCapture(capture.id); try await settle(host)
        try await query(root: root, host: host, phase: "\(kind.rawValue)-unreminded-attachment", action: nil,
            required: ["detail-follow-up-caption", "detail-follow-up-title", "task-preview-full-screen"],
            forbidden: ["detail-follow-up-complete", "detail-section-task", "task-attachments-section"])
        try expect(capture.reminderAt == nil && !capture.isTask,
            "An ordinary unreminded attachment has no invented completed-follow-up state")
        if let relative = capture.attachmentRelativePath {
            try expect(try SHA256.hash(data: Data(contentsOf: store.root.appendingPathComponent(relative))) == sourceHash,
                "External accessibility and follow-up actions preserve original file bytes")
        } else { throw failure("Media fixture must retain its owned original file") }
        try expect(notifications.requests == 0 && notifications.additions == 0,
            "Fictional AX flows never request notification permission or schedule notifications")
    }

    private static func pressOwnedControl(_ identifier: String, in host: NSView) throws -> Bool {
        func value(_ object: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        func attribute(_ object: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            guard object.responds(to: selector),
                  (value(object, "accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
            return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
        }
        var queue: [(NSObject, Int)] = [(host, 0)], visited: Set<ObjectIdentifier> = [], cursor = 0
        while cursor < queue.count {
            let (object, depth) = queue[cursor]; cursor += 1
            guard visited.insert(ObjectIdentifier(object)).inserted else { continue }
            try expect(depth <= 60 && visited.count < 3_000, "Owned native action hierarchy remains bounded")
            let id = value(object, "accessibilityIdentifier") as? String ?? attribute(object, "AXIdentifier") as? String
            if id == identifier {
                let selector = NSSelectorFromString("accessibilityPerformPress")
                guard object.responds(to: selector) else { return false }
                typealias Press = @convention(c) (AnyObject, Selector) -> Bool
                return unsafeBitCast(object.method(for: selector), to: Press.self)(object, selector)
            }
            var children: [Any] = []
            for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                children += value(object, name) as? [Any] ?? []
            }
            children += attribute(object, "AXChildren") as? [Any] ?? []
            if let view = object as? NSView { children += view.subviews }
            queue += children.compactMap { ($0 as? NSObject).map { ($0, depth + 1) } }
        }
        throw failure("Cannot find owned native action \(identifier)")
    }

    private static func query(root: URL, host: NSView, phase: String, action: String?, required: [String], forbidden: [String], disabledAfter: String? = nil) async throws {
        let request = TaskAXRequest(ownerPID: getpid(), phase: phase, actionID: action, requiredIDs: required, forbiddenIDs: forbidden, disabledAfter: disabledAfter)
        if ProcessInfo.processInfo.environment["DABIN_TASK_AX_QA_EXTERNAL"] != "1" {
            if action != nil {
                let before = TaskAXRequest(ownerPID: getpid(), phase: phase, actionID: nil,
                    requiredIDs: [action!], forbiddenIDs: [])
                accessibilityChecks += try TaskAXReader.read(before, retries: 0).checks
                try expect(try pressOwnedControl(action!, in: host), "Native own-process accessibility action activates its visible control")
                try await Task.sleep(for: .milliseconds(350))
            }
            let readRequest = TaskAXRequest(ownerPID: getpid(), phase: phase, actionID: nil,
                requiredIDs: required, forbiddenIDs: forbidden, disabledAfter: disabledAfter)
            let report = try TaskAXReader.read(readRequest, retries: 0)
            try expect(report.clientPID == getpid() && report.ownerPID == getpid()
                && report.phase == phase && report.nodeCount > 5,
                "MainActor own-process AX receipt belongs to this fictional app and phase")
            accessibilityChecks += report.checks
            return
        }
        let url = root.appendingPathComponent("request.json"), reportURL = root.appendingPathComponent("report.json")
        try JSONEncoder().encode(request).write(to: url, options: .atomic)
        try? FileManager.default.removeItem(at: reportURL)
        let logURL = root.appendingPathComponent("client.log"); try Data().write(to: logURL)
        let log = try FileHandle(forWritingTo: logURL); defer { try? log.close() }
        let child = Process()
        child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--ax-client", url.path]; child.standardOutput = log; child.standardError = log
        defer { if child.isRunning { child.terminate(); _ = kill(child.processIdentifier, SIGKILL) } }
        try child.run()
        let deadline = Date().addingTimeInterval(35)
        while child.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        if child.isRunning { throw failure("Owned external AX client exceeded its deadline for \(phase)") }
        let output = String(decoding: try Data(contentsOf: logURL), as: UTF8.self)
        let childLines = output.split(whereSeparator: \.isNewline)
        // Keep child receipts visible without presenting them as the parent runner's receipts.
        for line in childLines {
            print("AX_CLIENT pid=\(child.processIdentifier) phase=\(phase) \(line)")
        }
        try expect(child.terminationReason == .exit && child.terminationStatus == 0,
            "Separate AX client for \(phase) exited with status \(child.terminationStatus). See its AX_CLIENT log above.")
        let report = try JSONDecoder().decode(TaskAXReport.self, from: Data(contentsOf: reportURL))
        let completion = "EXTERNAL_AX_COMPLETE phase=\(phase) nodes=\(report.nodeCount) checks=\(report.checks)"
        try expect(report.clientPID == child.processIdentifier && report.ownerPID == getpid() && report.phase == phase
            && report.nodeCount > 5 && childLines.contains(Substring(completion)),
            "External AX receipt belongs to exactly this child, fixture and phase")
        accessibilityChecks += report.checks
    }

    private static func client() throws {
        guard CommandLine.arguments.count == 3 else { throw failure("AX client requires its fixture manifest") }
        let url = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let root = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard url.lastPathComponent == "request.json", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil,
              root.deletingLastPathComponent() == FileManager.default.temporaryDirectory.resolvingSymlinksInPath() else {
            throw failure("AX client only accepts its UUID-scoped synthetic fixture")
        }
        let request = try JSONDecoder().decode(TaskAXRequest.self, from: Data(contentsOf: url))
        try expect(request.ownerPID == getppid() && request.ownerPID != getpid(), "AX target is only this external client's direct fixture parent")
        guard AXIsProcessTrusted() else { throw NSError(domain: "TaskExternalAccessibilityTests", code: 77, userInfo: [NSLocalizedDescriptionKey: "AX_PERMISSION_DENIED: no authorization prompt requested; target is fictional parent PID \(request.ownerPID)"]) }
        let report = try TaskAXReader.read(request)
        try JSONEncoder().encode(report).write(to: root.appendingPathComponent("report.json"), options: .atomic)
        print("EXTERNAL_AX_COMPLETE phase=\(request.phase) nodes=\(report.nodeCount) checks=\(report.checks)")
    }
}
