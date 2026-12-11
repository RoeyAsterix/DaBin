import AppKit
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class ProjectChatsFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class ProjectChatsReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct ProjectChatsAX {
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
    var accessibleValue: String? { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) }
    var switchIsOn: Bool? {
        if let toggle = object as? NSSwitch { return toggle.state == .on }
        if let number = (value("accessibilityValue") as? NSNumber) ?? (attribute("AXValue") as? NSNumber) {
            return number.boolValue
        }
        switch accessibleValue?.lowercased() {
        case "on", "1": return true
        case "off", "0": return false
        default: return nil
        }
    }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), value("accessibilityValue"),
         attribute("AXTitle"), attribute("AXDescription"), attribute("AXValue")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    func press() -> Bool {
        if let toggle = object as? NSSwitch, toggle.isEnabled {
            toggle.performClick(nil)
            return true
        }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var enabled: Bool? {
        if let control = object as? NSControl { return control.isEnabled }
        if let number = attribute("AXEnabled") as? NSNumber { return number.boolValue }
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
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

/// Isolated native UI qualification. No real history, clipboard, app activation,
/// network, notifications, or user archive is used by this suite.
@main @MainActor private final class AIProjectChatsUITests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = AIProjectChatsUITests()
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
                print("PASS: \(Self.checks) project-chat UI assertions.")
            } catch { fputs("Project chat UI QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: AIProjectChatsUITests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "AIProjectChatsUITests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try value() else { throw failure(message) }
    }
    private static func settle(_ host: NSView) async {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(30)) }
    }
    private static func nodes(_ view: NSView) -> [ProjectChatsAX] {
        var result: [ProjectChatsAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 55, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ProjectChatsAX(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func wait(in host: NSView, until condition: () -> Bool) async throws {
        for _ in 0..<50 {
            await settle(host)
            if condition() { return }
        }
        try snapshot(host, name: "failure-wait")
        let observed = nodes(host).compactMap { node -> String? in
            guard node.identifier != nil || !node.label.isEmpty else { return nil }
            return (node.identifier ?? "text") + ": " + String(node.label.prefix(140))
        }.prefix(70).joined(separator: " | ")
        throw failure("Timed out waiting for the isolated chat UI. Observed: " + observed)
    }
    private static func press(_ id: String, in host: NSView) async throws {
        try await wait(in: host) { nodes(host).contains { $0.identifier == id && $0.press() } }
        await settle(host)
    }
    private static func verifyToolbar(_ ids: [String], in host: NSView, window: NSWindow, scene: String) throws {
        let controls = nodes(host)
        var previous: NSRect?
        for id in ids {
            guard let control = controls.first(where: { $0.identifier == id && !$0.frame.isEmpty }) else {
                throw failure("\(scene) is missing \(id)")
            }
            let rect = control.frame
            try expect(window.frame.insetBy(dx: -1, dy: -1).contains(rect) && rect.width >= 24 && rect.height >= 20,
                       "\(scene) shows a reachable \(id) inside its window: \(rect), \(window.frame)")
            if let previous {
                try expect(rect.minX >= previous.maxX - 1 && abs(rect.midY - previous.midY) <= 3,
                           "\(scene) keeps \(id) in reading order on the same line: \(previous), \(rect)")
            }
            previous = rect
        }
    }

    private static func enter(_ text: String, in host: NSView) async throws {
        let element = nodes(host).first { $0.identifier == "project-ai-chats-search" }?.object
        guard let field = (element as? NSTextField) ?? ((element as? NSCell)?.controlView as? NSTextField) else {
            throw failure("Missing native chat-name search field")
        }
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        await settle(host)
    }
    private static func snapshot(_ host: NSView, name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["DABIN_AI_PROJECT_CHATS_QA_OUTPUT"] else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("Missing chat render") }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Missing chat PNG") }
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }
    private static func surface<Content: View>(_ content: Content, width: CGFloat, dark: Bool,
                                               style: WorkspaceStyle = .orbit, textSize: DaBinTextSize = .standard,
                                               body: (NSView, NSWindow) async throws -> Void) async throws {
        let height: CGFloat = 720
        let host = NSHostingView(rootView: content.background(Palette.background).daBinBubbleMenuHost()
            .environment(\.daBinWorkspaceStyle, style).environment(\.displayScale, 2)
            .environment(\.daBinAccent, ThemeSettings.accentColor(for: style == .devin ? ThemeSettings.devInDefaultHex : ThemeSettings.defaultHex))
            .daBinTextSize(textSize).environment(\.workspaceZoom, WorkspaceZoomLayout(factor: 1, textSize: textSize))
            .environment(\.daBinTooltipsEnabled, false)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .preferredColorScheme(dark ? .dark : .light))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.appearance = appearance
        let window = ProjectChatsFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderBack(nil)
        await settle(host)
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        print("Own project-chat fixture AX status", activation.rawValue)
        await settle(host)
        try expect(!window.isKeyWindow && !window.isMainWindow && window.frame.maxX < 0,
                   "Project-chat QA stays offscreen and never takes user focus")
        try expect(abs(host.bounds.width - width) < 1, "Project-chat QA retains its requested width")
        try await body(host, window)
    }

    private static func session(in folder: URL, workspace: String, thread: String, title: String, prompt: String) throws {
        let epoch = 1_780_000_000
        let rows: [(String, [String: Any])] = [
            ("session_meta", ["id": thread, "cwd": workspace, "source": "cli", "thread_name": title]),
            ("event_msg", ["type": "task_started", "turn_id": "discuss", "started_at": epoch]),
            ("event_msg", ["type": "user_message", "turn_id": "discuss", "message": prompt, "kind": "plain"]),
            ("response_item", ["type": "reasoning", "text": "PRIVATE_REASONING_NOT_VISIBLE"]),
            ("event_msg", ["type": "agent_message", "turn_id": "discuss", "phase": "final_answer", "message": "Visible answer: " + prompt]),
            ("event_msg", ["type": "task_complete", "turn_id": "discuss", "started_at": epoch, "completed_at": epoch])
        ]
        var bytes = Data()
        for (type, payload) in rows {
            bytes.append(try JSONSerialization.data(withJSONObject: ["timestamp": "2026-05-28T20:26:40Z", "type": type, "payload": payload]))
            bytes.append(10)
        }
        try bytes.write(to: folder.appendingPathComponent("rollout-" + thread + ".jsonl"))
    }

    private static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("DaBin-ProjectChatUI-" + UUID().uuidString)
        let history = root.appendingPathComponent("history")
        try fm.createDirectory(at: history, withIntermediateDirectories: true)
        let suite = "DaBin.ProjectChatUI." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw failure("Missing fixture preferences") }
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("archive"))
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Unexpected user clipboard access") }, sourceApplicationProvider: { nil })
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectChatsReminders()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in false }), aiWorkSync: sync, folderOpener: { _ in false })
        defer {
            sync.disconnect(); previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown()
            state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
        }
        let first = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("client-a").path)
        let second = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("client-b").path)
        let project = "Cedar client", otherProject = "Other client"
        try session(in: history, workspace: first, thread: "chosen", title: "Launch planning", prompt: "Discuss the cedar launch plan")
        try session(in: history, workspace: first, thread: "excluded", title: "PRIVATE unselected chat", prompt: "UNSELECTED_PROMPT")
        try session(in: history, workspace: second, thread: "other", title: "Other client conversation", prompt: "OTHER_CLIENT_PROMPT")
        try sync.connectProjectHistory(folder: history, workspace: first, threadIDs: ["chosen"], destination: project, since: nil)
        sync.setPaused(true)
        try sync.connectProjectHistory(folder: history, workspace: second, threadIDs: ["other"], destination: otherProject, since: nil)
        await sync.waitForSync()
        try expect(store.captures.isEmpty, "Discussion-only chat connections do not create capture/file cards")
        guard let chat = try await sync.projectChats(destination: project).first else { throw failure("Missing selected discussion-only chat") }
        let readID = "project-ai-chat-read-" + chat.id
        let savedThread = UUID().uuidString.lowercased()
        func imported(_ turn: String, project destination: String, title: String) async throws -> Capture {
            let receipt = AIWorkReceipt(schemaVersion: 1, source: "Claude", workspace: "/Claude", threadID: savedThread,
                threadTitle: title, parentThreadID: nil, turnID: turn, occurredAt: Date(timeIntervalSince1970: turn == "latest" ? 1_780_000_020 : 1_780_000_010),
                prompt: "Prepare the saved client brief", outputs: [.init(id: "brief", path: "brief.txt", operation: "saved", content: Data(turn.utf8))])
            guard let item = try await store.importAIWork(receipt, projectName: destination).first else { throw failure("Missing manual import fixture") }
            return item
        }
        _ = try await imported("earlier", project: project, title: "Saved design conversation")
        let latestSaved = try await imported("latest", project: project, title: "Saved design conversation")
        _ = try await imported("other", project: otherProject, title: "PRIVATE saved other project")
        let savedRows = AIProjectSavedChat.rows(in: store, project: project)
        try expect(savedRows.count == 1 && savedRows[0].latest.id == latestSaved.id && savedRows[0].fileCount == 2,
                   "Saved imports group by conversation within the chosen destination")
        try expect(AIProjectSavedChat.rows(in: store, project: nil).count == 2,
                   "The same source thread saved to another project remains a separate destination group")
        guard let savedURL = store.managedURL(for: latestSaved) else { throw failure("Missing exact saved file") }
        let originalBytes = try Data(contentsOf: savedURL)
        let originalIDs = Set(store.captures.map(\.id))

        for width in [CGFloat(400), CGFloat(1024)] {
            var closed = false
            var opened: [URL] = []
            try await surface(AIProjectChatsView(state: state, project: project, close: { closed = true })
                                .environment(\.openURL, OpenURLAction { opened.append($0); return .handled }),
                              width: width, dark: width == 400) { host, window in
                try await wait(in: host) { nodes(host).contains { $0.identifier == readID } }
                try expect(nodes(host).contains { $0.identifier == "project-ai-chats-destination" && $0.label == project },
                           "The chat overview states its destination")
                try expect(!nodes(host).contains { $0.label.contains("PRIVATE") || $0.label.contains("Other client conversation") },
                           "Unselected source chats and saved imports from another destination are absent")
                let savedID = "project-ai-chat-saved-" + savedRows[0].id
                let originalID = "project-ai-chat-original-" + savedRows[0].id
                for id in ["project-ai-chats-search", readID, savedID, originalID, "project-ai-chats-import-menu"] {
                    guard let control = nodes(host).first(where: { $0.identifier == id && !$0.frame.isEmpty }) else {
                        throw failure("Missing chat control " + id)
                    }
                    try expect(control.frame.minX >= window.frame.minX - 1 && control.frame.maxX <= window.frame.maxX + 1,
                               "Chat commands fit the \(Int(width))-point window: \(id)")
                    if id == readID || id == savedID { try expect(control.frame.height >= 32, "Reading chat actions retain a 32-point target") }
                }
                try await press(originalID, in: host)
                try expect(opened.map(\.absoluteString) == ["https://claude.ai/chat/" + savedThread],
                           "The original-chat button opens the matching Claude conversation")
                try snapshot(host, name: "chat-overview-\(Int(width))-" + (width == 400 ? "dark" : "light"))
                try await enter("Launch", in: host)
                try expect(nodes(host).contains { $0.identifier == readID } && !nodes(host).contains { $0.identifier == savedID },
                           "Name search filters chat rows without expanding project scope")
                try await enter("no matching conversation", in: host)
                try expect(nodes(host).contains { $0.label.contains("No chat names match") } && !nodes(host).contains { $0.identifier == readID },
                           "A no-results search clears old chat actions")
                try await enter("Launch", in: host)
                try await press(readID, in: host)
                try await wait(in: host) { nodes(host).contains { $0.label.contains("Visible answer: Discuss the cedar launch plan") } }
                let reading = nodes(host)
                let ready = !closed
                    && reading.contains { $0.identifier == "codex-original-close" && $0.enabled == true }
                    && reading.contains { $0.identifier == "codex-original-refresh" && $0.enabled == true }
                    && reading.contains { $0.identifier == "codex-original-title" && $0.label == "Launch planning" }
                    && reading.contains { $0.label.contains("Visible answer: Discuss the cedar launch plan") }
                    && !reading.contains { $0.label.contains("PRIVATE_REASONING") || $0.label.contains("UNSELECTED_PROMPT") }
                // The outer overview owns its accessibility container; validate
                // the reader's visible actions and text rather than a nested root ID.
                try snapshot(host, name: ready ? "chat-reader-\(Int(width))" : "failure-chat-reader-\(Int(width))")
                try expect(ready, "Read chat exposes its Back, Refresh, selected title and visible answer without private text; closed=\(closed), controls=\(reading.compactMap(\.identifier))")
                try await press("codex-original-close", in: host)
                try expect(!closed && nodes(host).contains { $0.identifier == readID }, "Back returns to the chat list, preserving its name search")
                try await enter("", in: host)
                try await press(savedID, in: host)
                try expect(closed && state.aiWorkThreadCaptureID == latestSaved.id,
                           "Open saved thread opens the latest saved receipt only from this destination")
                state.closeAIWorkThread()
            }
        }

        // Revoking selection while its transcript is open must remove loaded text,
        // not merely disable the next Read button.
        try await surface(AIProjectChatsView(state: state, project: project, close: {}), width: 400, dark: false) { host, _ in
            try await wait(in: host) { nodes(host).contains { $0.identifier == readID } }
            try await press(readID, in: host)
            try await wait(in: host) { nodes(host).contains { $0.label.contains("Visible answer: Discuss the cedar launch plan") } }
            try sync.connectProjectHistory(folder: history, workspace: first, threadIDs: [], destination: project, since: nil)
            try await wait(in: host) { !nodes(host).contains { $0.identifier == "codex-original-close" || $0.identifier == readID } }
            try expect(!nodes(host).contains { $0.label.contains("Discuss the cedar launch plan") },
                       "Changing the connected grant clears already-loaded visible conversation text")
            try expect(nodes(host).contains { $0.identifier == "project-ai-chat-saved-" + savedRows[0].id },
                       "Revoking a source selection keeps the independent saved imports available")
        }
        try sync.connectProjectHistory(folder: history, workspace: first, threadIDs: ["chosen"], destination: project, since: nil)

        defaults.set(true, forKey: LocalAssistancePreference.enabledKey)
        for board in [true, false] {
            for (width, style, textSize) in [(CGFloat(320), WorkspaceStyle.devin, DaBinTextSize.extraLarge),
                                              (400, .orbit, .standard), (1024, .devin, .standard)] {
                state.openLibrary()
                _ = state.navigateProject(project)
                state.navigateWorkspaceMode(.collection)
                state.workspace.showsOrbitProjectBoard = board
                let scene = "\(style.rawValue)-\(board ? "board" : "contents")-\(Int(width))-\(textSize.rawValue)"
                try await surface(LibraryScreen(state: state).defaultAppStorage(defaults), width: width,
                                  dark: style == .devin, style: style, textSize: textSize) { host, window in
                    let filters = board ? ["workspace-type-filter", "workspace-extra-filters"] : ["project-filter-menu", "project-date-filter"]
                    try verifyToolbar(filters + ["project-ai-chats", "project-catch-me-up", "project-open-folder"],
                                      in: host, window: window, scene: scene)
                    try snapshot(host, name: scene + "-workspace-toolbar")
                    try await press("project-ai-chats", in: host)
                    try await wait(in: host) { nodes(host).contains { $0.identifier == readID } }
                    try expect(nodes(host).contains { $0.identifier == "project-ai-chats-destination" && $0.label == project },
                               scene + " opens the chat list scoped to its current project")
                    try verifyToolbar(["project-ai-chats-search", "project-catch-me-up", "project-ai-chats-import-menu", "project-ai-chats-refresh"],
                                      in: host, window: window, scene: scene + " chat")
                    try snapshot(host, name: scene + "-chat-toolbar")
                    try await press("project-ai-chats-close", in: host)
                    try expect(!nodes(host).contains { $0.identifier == "project-ai-chats-view" } && state.libraryProject == project,
                               scene + " restores the same workspace after closing chats")
                }
            }
        }
        // A real project named like the old all-projects sentinel must receive
        // a distinct SwiftUI identity and must never inherit the union's rows.
        let sentinelProject = "all-projects"
        try state.workspace.createProject(name: sentinelProject, colorHex: "7665CD")
        state.openLibrary()
        _ = state.navigateProject(nil)
        state.navigateWorkspaceMode(.collection)
        state.workspace.showsOrbitProjectBoard = true
        try await surface(LibraryScreen(state: state).defaultAppStorage(defaults), width: 400, dark: false) { host, _ in
            try expect(!nodes(host).contains { $0.identifier == "project-catch-me-up" }, "All projects has no unscoped recap action")
            try await press("project-ai-chats", in: host)
            try await wait(in: host) { nodes(host).contains { $0.identifier == readID } }
            try expect(!nodes(host).contains { $0.identifier == "project-catch-me-up" }, "The all-project chat list has no unscoped recap action")
            try await enter("Launch", in: host)
            _ = state.navigateProject(sentinelProject)
            try await wait(in: host) {
                nodes(host).contains { $0.identifier == "project-ai-chats-destination" && $0.label == sentinelProject }
                    && !nodes(host).contains { $0.identifier == readID }
                    && nodes(host).contains { $0.label.contains("No chats connected to this project yet") }
            }
            try expect(!nodes(host).contains { $0.label.contains("Launch planning") || $0.label.contains("Saved design conversation") },
                       "A project literally named all-projects cannot inherit the all-projects chat list")
            try await enter("Keep my chat filter", in: host)
            try await press("project-catch-me-up", in: host)
            try await wait(in: host) { nodes(host).contains { $0.label.contains("Add a capture or task") } }
            guard let close = nodes(host).first(where: {
                $0.identifier == "project-recap-close" && $0.label == "Close project recap"
            }), close.press() else {
                throw failure("The displayed project recap does not expose an operable Close button")
            }
            try await wait(in: host) { !nodes(host).contains { $0.label == "Close project recap" } }
            try expect(nodes(host).contains { $0.identifier == "project-ai-chats-search" && $0.accessibleValue == "Keep my chat filter" }
                        && nodes(host).contains { $0.identifier == "project-ai-chats-destination" && $0.label == sentinelProject },
                       "Closing this project's recap returns to its chat list with the original search")
            defaults.set(false, forKey: LocalAssistancePreference.enabledKey)
            try await wait(in: host) { !nodes(host).contains { $0.identifier == "project-catch-me-up" } }
            try expect(nodes(host).contains { $0.identifier == "project-ai-chats-search" }, "Disabling assistance leaves chat filtering available")
            defaults.set(true, forKey: LocalAssistancePreference.enabledKey)
            try await wait(in: host) { nodes(host).contains { $0.identifier == "project-catch-me-up" } }
            _ = state.navigateProject(nil)
            try await wait(in: host) {
                nodes(host).contains { $0.identifier == "project-ai-chats-destination" && $0.label == "All projects" }
                    && nodes(host).contains { $0.identifier == readID }
            }
            try expect(nodes(host).contains { $0.identifier == "project-ai-chat-saved-" + savedRows[0].id },
                       "Returning to all projects restores its union with a fresh search state")
            try await press("project-ai-chats-close", in: host)
        }
        try await surface(AIProjectChatsView(state: state, project: project, close: {}), width: 400, dark: false) { host, _ in
            try await wait(in: host) { nodes(host).contains { $0.identifier == readID } }
            try await press("project-ai-chats-import-menu", in: host)
            try await press("project-ai-chats-connect-codex", in: host)
            try expect(state.route == .settings && state.aiWorkSync.projectPickerRequest == .project(project),
                       "Choose Codex chats carries the current destination into the Settings import request")
            state.aiWorkSync.projectPickerRequest = nil
        }
        _ = state.navigateProject(project)
        try await surface(AIProjectChatsView(state: state, project: project, close: {}), width: 400, dark: false) { host, _ in
            try await press("project-ai-chats-import-menu", in: host)
            try await press("project-ai-chats-browse-tools", in: host)
            try expect(state.route == .settings && state.settingsCategory == .aiTools && state.libraryProject == project &&
                       state.aiWorkSync.projectPickerRequest == nil, "Browsing other tools preserves the project without opening a Codex picker")
        }
        state.openSavedAIWork(source: "Codex", project: project)
        try expect(state.route == .search && state.searchProject == project && state.searchAIWorkFilter.tool == "Codex" &&
                   state.query.isEmpty, "View saved work opens the project and provider together")
        state.openSavedAIWork(source: "Claude", project: project)
        let scopedFiles = state.searchGroups.flatMap(\.entries).map(\.capture)
        try expect(scopedFiles.contains(where: { $0.id == latestSaved.id }) && scopedFiles.allSatisfy { $0.projectName == project },
                   "Search returns the saved client brief and excludes another client's files")
        state.openSavedAIWork(source: "Claude", project: nil)
        try expect(state.searchGroups.flatMap(\.entries).contains(where: { $0.capture.projectName == otherProject }),
                   "Searching all projects restores the other client's Claude results")
        try expect(state.searchProject == nil && state.searchAIWorkFilter.tool == "Claude", "All projects opens the global provider scope")
        state.openSavedAIWork(source: "Claude", project: nil, unfiledOnly: true)
        try expect(state.searchUnfiledOnly && state.searchProject == nil, "An explicit Unfiled source search cannot include another project")
        let finalBytes = try Data(contentsOf: savedURL)
        try expect(Set(store.captures.map(\.id)) == originalIDs && finalBytes == originalBytes,
                   "Browsing, filtering, source revocation and import navigation never replace saved receipts or exact file bytes")
    }
}
