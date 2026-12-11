import AppKit
import ApplicationServices
import Darwin
import Foundation
import SwiftUI

@MainActor private final class CaptionDragFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class CaptionDragFixtureReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct ProjectTitleDragFixture: View {
    let state: AppState
    let task: Capture
    let selection: [Capture]
    let style: WorkspaceStyle
    @FocusState private var focus: String?

    var body: some View {
        ProjectWorkspaceCard(state: state, item: .capture(task), selected: true, compact: true,
            color: .teal, focus: $focus, open: {}, select: {}, details: {}, makeTask: {},
            drag: { try ExplorerTransfer.pasteboardWriters(for: selection, store: state.store) })
        .environment(\.daBinWorkspaceStyle, style)
    }
}

@MainActor private struct AISearchDragFixture: View {
    let state: AppState
    let capture: Capture
    let style: WorkspaceStyle
    @FocusState private var focus: String?

    var body: some View {
        SearchResultCard(state: state,
            item: .capture(SearchEntry(capture: capture, isMatch: true, indexedTextMatch: nil)),
            expanded: true, focus: $focus)
            .environment(\.daBinWorkspaceStyle, style)
    }
}

@MainActor private struct CaptionDragAX {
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
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var text: String { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? "" }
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
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let children = value(name) as? [Any] { result += children }
        }
        if let children = attribute("AXChildren") as? [Any] { result += children }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

/// Mounts actual production cards and inspectors with fictional local records.
/// Reads their installed native-source closures without beginning a drag,
/// pressing copy, activating a window, or touching the general clipboard.
@main @MainActor private final class CaptionDragTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = CaptionDragTests()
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
            catch { result = 1; fputs("Caption drag QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: CaptionDragTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "CaptionDragTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }
    private static func settle(_ view: NSView) async throws {
        for _ in 0..<6 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(35)) }
    }
    private static func nativeViews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { nativeViews(in: $0) }
    }
    private static func sources(in view: NSView) -> [NativeContentDragView] {
        nativeViews(in: view).compactMap { $0 as? NativeContentDragView }.filter {
            !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty && $0.bounds.width > 0 && $0.bounds.height > 0
        }
    }
    private static func nodes(in view: NSView) -> [CaptionDragAX] {
        var result: [CaptionDragAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 40, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = CaptionDragAX(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func find(in view: NSView, description: String,
                             where predicate: (CaptionDragAX) -> Bool) async throws -> CaptionDragAX {
        for _ in 0..<6 {
            if let node = nodes(in: view).first(where: { predicate($0) && $0.frame.width > 0 && $0.frame.height > 0 }) {
                return node
            }
            try await settle(view)
        }
        throw failure("Missing rendered \(description)")
    }
    private static func find(_ identifier: String, in view: NSView) async throws -> CaptionDragAX {
        try await find(in: view, description: identifier, where: { $0.identifier == identifier })
    }
    private static func pressEvent(at node: CaptionDragAX, in window: NSWindow) -> NSEvent {
        let center = window.convertPoint(fromScreen: NSPoint(x: node.frame.midX, y: node.frame.midY))
        return NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    private static func accepts(_ source: NativeContentDragView, node: CaptionDragAX, window: NSWindow) -> Bool {
        source.acceptsContentDrag(pressEvent(at: node, in: window))
    }
    private static func source(label: String, anchor: CaptionDragAX? = nil,
                               in view: NSView, window: NSWindow) throws -> NativeContentDragView {
        let matches = sources(in: view).filter { $0.dragLabel == label }
        if let anchor {
            if let source = matches.first(where: { accepts($0, node: anchor, window: window) }) { return source }
        } else if let source = matches.first { return source }
        throw failure("No native drag surface for \(label) at its visible caption")
    }
    private static func outsideSources(_ node: CaptionDragAX, in view: NSView, window: NSWindow, reason: String) throws {
        try expect(!sources(in: view).contains { accepts($0, node: node, window: window) }, reason)
    }

    private static func withView<V: View>(_ rootView: V, size: CGSize = CGSize(width: 760, height: 1_400),
                                          body: (NSView, NSWindow) async throws -> Void) async throws {
        let host = NSHostingView(rootView: rootView.environment(\.daBinTooltipsEnabled, false)
            .transaction { $0.animation = nil; $0.disablesAnimations = true })
        host.frame = NSRect(origin: .zero, size: size); host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let window = CaptionDragFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderBack(nil)
        try await settle(host)
        // SwiftUI materializes its virtual AX children lazily. This request is
        // scoped to the fixture's own process and never reads another app.
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success, "Own-process accessibility exposes the fictional production surface")
        try await settle(host)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow && !window.isMainWindow,
                   "Production fixture stays offscreen and never becomes a key or main window")
        try await body(host, window)
        try expect(sources(in: host).allSatisfy { $0.activeSession == nil }, "Inspecting captions never starts a native drag session")
    }

    private static func checkCapture(_ source: NativeContentDragView, expected: [Capture], store: CaptureStore) throws {
        let writers = try source.items()
        defer { source.onEnd() }
        let pasteboard = NSPasteboard(name: .init("DaBin.CaptionCaptureQA.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        try expect(writers.count == expected.count, "Actual caption closure emits one writer per whole capture")
        for (writer, capture) in zip(writers, expected) {
            let identity = writer.pasteboardPropertyList(forType: ExplorerTransfer.pasteboardType) as? Data
            try expect(identity.flatMap { try? ExplorerTransfer.decodeIDs($0) } == [capture.id],
                       "Caption retains each live capture's own identity and collection order")
        }
        try expect(pasteboard.writeObjects(writers), "Private native pasteboard accepts the production caption writers")
        let items = pasteboard.pasteboardItems ?? []
        try expect(items.count == expected.count, "Whole collections remain distinct native pasteboard items")
        for (item, capture) in zip(items, expected) {
            if let url = store.managedURL(for: capture) {
                guard let raw = item.string(forType: .fileURL), let snapshot = URL(string: raw), snapshot.isFileURL else {
                    throw failure("File caption must transfer a real native snapshot file URL")
                }
                let attributes = try FileManager.default.attributesOfItem(atPath: snapshot.path)
                let values = try snapshot.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey])
                try expect(snapshot.standardizedFileURL != url.standardizedFileURL
                    && snapshot.resolvingSymlinksInPath() != url.resolvingSymlinksInPath()
                    && attributes[.type] as? FileAttributeType == .typeRegular
                    && values.isRegularFile == true && values.isSymbolicLink != true && values.isAliasFile != true,
                    "File caption transfers an independent regular, nonalias snapshot rather than the mutable managed original")
                try expect(snapshot.lastPathComponent == (capture.originalFilename ?? url.lastPathComponent)
                    && snapshot.lastPathComponent.utf8.count <= 255,
                    "File caption snapshot preserves its safe recognizable original fixture filename")
                try expect(try Data(contentsOf: snapshot) == Data(contentsOf: url),
                    "File caption snapshot transfers every saved original byte rather than a filename or excerpt")
            } else if let work = capture.aiWork, work.path != nil, let original = work.originalSourceURL {
                try expect(item.string(forType: .URL) == original.absoluteString && item.string(forType: .fileURL) == nil,
                           "An AI file reference transfers its original link without inventing retained file bytes")
            } else if capture.kind == .link {
                try expect(item.string(forType: .URL) == capture.originalURL, "Link caption transfers its saved URL")
            } else {
                try expect(item.string(forType: .string) == (capture.originalText ?? capture.title), "Text/task caption transfers the full saved text")
            }
        }
    }

    private static func run() async throws {
        let clipboardRevision = NSPasteboard.general.changeCount
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCaptionDragQA-\(UUID().uuidString)")
        let suite = "DaBinCaptionDragQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        // Keep all four automatic actions in one civil-clock hour even when
        // this suite is eventually run near an hour or midnight boundary.
        let at = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3_600 + 1_200)
        let body = "Fictional detail body keeps its native text selection.\nSecond line: café שלום."
        let note = try store.capture(text: body, at: at)[0]
        note.title = "Fictional detail title"
        note.comment = "Fictional editable note comment"
        let task = try store.createTask(text: "Fictional full saved task body\nSecond task line", at: at)
        task.title = "Fictional task title"
        task.comment = "  Fictional weekly comment: café שלום.\n" + String(repeating: "Keep every word. ", count: 25) + "\n  "
        let file = try await store.importData(Data("Fictional owned file bytes\n".utf8), filename: "Fictional-caption.bin", at: at)
        file.comment = "  Fictional file comment: café שלום.\n" + String(repeating: "Comment is separate from its file. ", count: 20) + "\n  "
        file.indexedText = String(repeating: "Full fictional recognized text. ", count: 100)
        file.contentIndexState = "ready"
        // Terminal index metadata uses a completed extractor version, matching
        // the same schema validation applied to every saved capture.
        file.contentIndexVersion = ContentIndexService.currentVersion
        try store.save(captures: [note, task, file])
        // The same saved text and file must transfer from both Captions and
        // Tasks without converting or changing their reminder-only metadata.
        for followUp in [note, file] {
            try store.update(followUp, comment: followUp.comment, reminderAt: at.addingTimeInterval(3_600),
                             reminderTimeZoneID: TimeZone.current.identifier)
        }
        let batchAt = at.addingTimeInterval(-300)
        let firstBatch = try await store.importData(Data("First batch original".utf8), filename: "First-batch.bin", at: batchAt)
        let secondBatch = try await store.importData(Data("Second batch original".utf8), filename: "Second-batch.bin", at: batchAt)
        let batch = [firstBatch, secondBatch]
        firstBatch.comment = "  Fictional batch comment: café שלום.\n" + String(repeating: "Keep the complete batch note. ", count: 20) + "\n  "
        try store.save(captures: [firstBatch])
        let batchGroup = CaptureCardGroup(id: .importedBatch(batchAt), captures: batch)
        var automatic: [Capture] = []
        for index in 0..<4 {
            let receipt = CaptureReceiptContext.automatic(.automaticClipboard, actionID: UUID(), sourceApplicationName: "Fictional Fixture")
            automatic += try store.capture(text: "Fictional complete automatic action \(index).\nIts full second line.",
                at: at.addingTimeInterval(Double(-600 - index * 30)), receipt: receipt)
        }
        let hourly = HourlyCaptureFeed.cards(from: automatic, filter: .all, today: at)
        guard let hour = hourly.compactMap({ if case .automaticHour(let group) = $0 { return group }; return nil }).first else {
            throw failure("Four fictional automatic actions must form an actual hourly collection")
        }
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Caption QA must never read the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: CaptionDragFixtureReminders()),
            autoCapture: auto, captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Caption QA must never write the clipboard") }),
            folderOpener: { _ in fatalError("Caption QA must never open Finder") })
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        // Put AI fixtures outside the week used by the existing calendar tests.
        let aiDate = at.addingTimeInterval(-8 * 86_400)
        let aiThread = UUID().uuidString.lowercased()
        func receipt(_ turn: String, _ outputs: [AIWorkReceipt.Output], source: String = "Codex") -> AIWorkReceipt {
            AIWorkReceipt(schemaVersion: 1, source: source, workspace: source == "Claude" ? "/Claude" : "/Projects/Drag",
                threadID: aiThread, threadTitle: "Fictional file delivery", parentThreadID: nil, turnID: turn,
                occurredAt: aiDate, prompt: "Create the complete fictional guide.\nKeep the source context.", outputs: outputs)
        }
        let olderAI = try await store.importAIWork(receipt("older", [
            .init(id: "guide", path: "guide.txt", operation: "created", content: Data("Earlier guide".utf8))]), projectName: nil)[0]
        let aiFiles = try await store.importAIWork(receipt("latest", [
            .init(id: "guide", path: "guide.txt", operation: "updated", content: Data("Complete current guide".utf8)),
            .init(id: "slides", path: "slides.pdf", operation: "referenced", content: nil)]), projectName: nil)
        let aiPrompt = try await store.importAIWork(receipt("prompt", []), projectName: nil)[0]
        let claudeFile = try await store.importAIWork(receipt("claude-file", [
            .init(id: "attachment", path: "claude.txt", operation: "saved", content: Data("Claude file bytes".utf8))],
            source: "Claude"), projectName: nil)[0]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let snapshots = try Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, try encoder.encode(CaptureSnapshot($0))) })
        let fileBytes = try Data(contentsOf: store.managedURL(for: file)!)

        let projectSelection = [task, file]
        for style in [WorkspaceStyle.classic, .bubble] {
            try await withView(ProjectTitleDragFixture(state: state, task: task, selection: projectSelection, style: style)) { host, window in
                let title = try await find("capture-open-title-" + task.id.uuidString, in: host)
                try checkCapture(source(label: task.title, anchor: title, in: host, window: window),
                                 expected: projectSelection, store: store)
                let select = try await find("project-select-capture:" + task.id.uuidString, in: host)
                try outsideSources(select, in: host, window: window, reason: "Title dragging keeps project selection independent in \(style)")
            }
            for capture in aiFiles + [aiPrompt] {
                let members = capture.aiWork?.path == "guide.txt" ? [capture, olderAI] : [capture]
                let group = CaptureCardGroup(id: .aiThreadDay(AIWorkDayKey(capture)!), captures: members)
                try await withView(AIWorkDayCard(state: state, group: group).environment(\.daBinWorkspaceStyle, style),
                                   size: CGSize(width: 340, height: 600)) { host, window in
                    let preview = try await find("ai-day-open-" + capture.id.uuidString, in: host)
                    try checkCapture(source(label: capture.title, anchor: preview, in: host, window: window),
                                     expected: [capture], store: store)
                    let original = try await find("ai-original-file-" + capture.id.uuidString, in: host)
                    try outsideSources(original, in: host, window: window,
                                       reason: "Calendar original-link action stays outside the file drag surface in \(style)")
                    let chat = try await find("ai-card-chat-" + capture.id.uuidString, in: host)
                    try outsideSources(chat, in: host, window: window,
                                       reason: "Calendar Chat remains an independent action outside the visible lead-file drag in \(style)")
                    if AIWorkFileRetention(capture: capture).hasSavedCopy {
                        let download = try await find("ai-download-file-" + capture.id.uuidString, in: host)
                        try outsideSources(download, in: host, window: window,
                                           reason: "Calendar download stays independent of the visible lead-file drag")
                        let handle = try await find("ai-drag-file-" + capture.id.uuidString, in: host)
                        try checkCapture(source(label: capture.originalFilename ?? capture.title, anchor: handle,
                                                in: host, window: window), expected: [capture], store: store)
                    }
                }
                try await withView(AISearchDragFixture(state: state, capture: capture, style: style),
                                   size: CGSize(width: 340, height: 600)) { host, window in
                    let preview = try await find("search-select-" + capture.id.uuidString, in: host)
                    try checkCapture(source(label: capture.title, anchor: preview, in: host, window: window),
                                     expected: [capture], store: store)
                    let original = try await find("ai-original-file-" + capture.id.uuidString, in: host)
                    try outsideSources(original, in: host, window: window,
                                       reason: "Search original-link action stays outside the file drag surface in \(style)")
                    let chat = try await find("ai-card-chat-" + capture.id.uuidString, in: host)
                    try outsideSources(chat, in: host, window: window,
                                       reason: "Search Chat remains an independent action outside the file drag in \(style)")
                    if AIWorkFileRetention(capture: capture).hasSavedCopy {
                        let download = try await find("ai-download-file-" + capture.id.uuidString, in: host)
                        try outsideSources(download, in: host, window: window,
                                           reason: "Search download stays independent of the file drag")
                    }
                }
            }
            try await withView(CaptureCardMedia(state: state, capture: claudeFile)
                .environment(\.daBinWorkspaceStyle, style), size: CGSize(width: 340, height: 600)) { host, window in
                let preview = try await find("card-media-open-" + claudeFile.id.uuidString, in: host)
                try checkCapture(source(label: claudeFile.title, anchor: preview, in: host, window: window),
                                 expected: [claudeFile], store: store)
                for prefix in ["ai-original-file-", "ai-download-file-", "ai-card-chat-"] {
                    let control = try await find(prefix + claudeFile.id.uuidString, in: host)
                    try outsideSources(control, in: host, window: window,
                                       reason: "Claude media preview exposes independent original, download and Chat controls in \(style)")
                }
            }
            let conversationFile = aiFiles.first { $0.aiWork?.path == "guide.txt" }!
            try await withView(AIWorkConversationView(state: state, anchor: conversationFile, onClose: {})
                .environment(\.daBinWorkspaceStyle, style), size: CGSize(width: 560, height: 1_200)) { host, window in
                for prefix in ["ai-chat-preview-", "ai-chat-file-title-"] {
                    let anchor = try await find(prefix + conversationFile.id.uuidString, in: host)
                    try checkCapture(source(label: conversationFile.title, anchor: anchor, in: host, window: window),
                                     expected: [conversationFile], store: store)
                }
                for identifier in ["ai-original-file-" + conversationFile.id.uuidString,
                                   "ai-download-file-" + conversationFile.id.uuidString, "ai-chat-file-options"] {
                    let control = try await find(identifier, in: host)
                    try outsideSources(control, in: host, window: window,
                                       reason: "Conversation actions stay independent of file preview and title drags in \(style)")
                }
            }
        }

        state.openCapture(note.id)
        try await withView(DetailScreen(state: state, capture: note, draft: CaptureDraft(capture: note))) { host, window in
            let caption = try await find("detail-content-label", in: host)
            try checkCapture(source(label: note.title, anchor: caption, in: host, window: window), expected: [note], store: store)
            let reader = try await find("capture-preview-text-body", in: host)
            try expect(reader.text == body, "The native reader exposes the entire saved text rather than a clipped card excerpt")
            try outsideSources(reader, in: host, window: window,
                               reason: "The native preview keeps text selection separate from the secondary caption drag handle")
            let comments = try await find("detail-section-comments", in: host)
            try expect(comments.press(), "Detail Comments opens through its real native section action")
            try await settle(host)
            try expect(state.detailFocus == "comment", "The comment drag check uses the active Comments section")
            let editor = try await find("capture-comment-composer", in: host)
            try outsideSources(editor, in: host, window: window, reason: "Detail comment editor retains editing gestures outside all native sources")
        }
        state.openCapture(task.id)
        try await withView(DetailScreen(state: state, capture: task, draft: CaptureDraft(capture: task))) { host, window in
            let caption = try await find("detail-task-caption", in: host)
            try checkCapture(source(label: task.title, anchor: caption, in: host, window: window), expected: [task], store: store)
            let reader = try await find("task-source-text", in: host)
            let savedText = task.originalText ?? task.title
            try expect(reader.text == savedText || reader.label == savedText,
                       "Task source exposes every saved line independently of its editable title")
            try outsideSources(reader, in: host, window: window,
                               reason: "Task source retains native text selection outside the task-caption drag source")
            for identifier in ["detail-title", "capture-task-status-\(task.id.uuidString)",
                               "task-focus-duration-\(task.id.uuidString)", "capture-comment-composer", "capture-post-comment",
                               "detail-section-reminder"] {
                let control = try await find(identifier, in: host)
                try outsideSources(control, in: host, window: window,
                                   reason: "Task \(identifier) keeps its own input outside the static task-caption drag source")
            }
            let taskSection = try await find("detail-section-task", in: host)
            try outsideSources(taskSection, in: host, window: window,
                               reason: "Plan and steps disclosure remains independent of the task-caption drag source")
            try expect(taskSection.press(), "Plan and steps opens through the task page's actual disclosure")
            try await settle(host)
            try expect(state.detailFocus == "task", "The task editor drag check uses the explicitly opened Plan and steps section")
            let editor = try await find("detail-title", in: host)
            try outsideSources(editor, in: host, window: window, reason: "Editable task title stays outside the static task-caption drag source")
            let checklist = try await find("task-checklist-new", in: host)
            try outsideSources(checklist, in: host, window: window,
                               reason: "Checklist editing stays independent after opening Plan and steps")
        }
        for followUp in [note, file] {
            state.showReminders(); state.openCapture(followUp.id)
            try expect(state.route == .detail && state.primaryBoardRoute == .reminders
                && state.selectedCapture === followUp && followUp.reminderAt != nil && !followUp.isTask,
                "The actual Tasks route opens the same saved non-task follow-up")
            guard let draft = state.selectedDraft else { throw failure("Follow-up detail must own a draft") }
            try await withView(DetailScreen(state: state, capture: followUp, draft: draft)) { host, window in
                let caption = try await find("detail-follow-up-caption", in: host)
                try expect(caption.label == captureTypeLabel(followUp.kind) || caption.text == captureTypeLabel(followUp.kind),
                           "Follow-up drag metadata shows its content type rather than its original filename")
                try checkCapture(source(label: followUp.title, anchor: caption, in: host, window: window),
                                 expected: [followUp], store: store)
                for identifier in ["detail-follow-up-title", "detail-follow-up-complete", "detail-action-copy",
                                   "detail-section-comments", "detail-section-reminder"] {
                    let control = try await find(identifier, in: host)
                    try outsideSources(control, in: host, window: window,
                                       reason: "Follow-up \(identifier) retains input outside its saved-content drag handle")
                }
                if let savedText = followUp.originalText {
                    let reader = try await find("task-source-text", in: host)
                    try expect(reader.text == savedText || reader.label == savedText,
                               "Reminder-only text exposes its complete saved body")
                    try outsideSources(reader, in: host, window: window,
                                       reason: "Reminder-only source text keeps native selection independent of capture dragging")
                } else {
                    let original = try await find("detail-action-show-original", in: host)
                    try outsideSources(original, in: host, window: window,
                                       reason: "Opening a reminder-only original remains independent of capture dragging")
                }
                let comments = try await find("detail-section-comments", in: host)
                try expect(comments.press(), "Follow-up Add comment opens its composer below the persistent thread")
                try await settle(host)
                _ = try await find("detail-pane-comments", in: host)
                let editor = try await find("capture-comment-composer", in: host)
                try outsideSources(editor, in: host, window: window,
                                   reason: "Reminder-only comment editing remains outside the saved-content drag handle")
                let closeComposer = try await find("capture-close-comment-composer", in: host)
                try outsideSources(closeComposer, in: host, window: window,
                                   reason: "Hiding a follow-up composer remains independent of its saved-content drag handle")
            }
            try expect(try encoder.encode(CaptureSnapshot(followUp)) == snapshots[followUp.id],
                       "Follow-up dragging and comment controls preserve its source, reminder occurrence and non-task identity")
        }
        state.selectWeeklyDay(at)
        try await withView(ExplorerInspector(state: state, workspace: state.workspace, capture: task, height: 900)) { host, window in
            let title = try await find("explorer-inspector-title", in: host)
            try checkCapture(source(label: task.title, anchor: title, in: host, window: window), expected: [task], store: store)
            let text = try await find(in: host, description: "selectable inspector body", where: { $0.label == task.originalText || $0.text == task.originalText })
            try outsideSources(text, in: host, window: window, reason: "Inspector's selectable task body is independent of its draggable static title")
        }
        try await withView(CaptureRow(state: state, capture: task, featured: false)) { host, window in
            let title = try await find("capture-open-\(task.id.uuidString)", in: host)
            try checkCapture(source(label: task.title, anchor: title, in: host, window: window), expected: [task], store: store)
            let completion = try await find("capture-task-status-\(task.id.uuidString)", in: host)
            try outsideSources(completion, in: host, window: window, reason: "Static task title drags leave the completion control independent")
        }
        try await withView(CaptureRow(state: state, capture: file, featured: false, indexedTextMatch: "A short recognized excerpt")) { host, window in
            for identifier in ["capture-open-", "card-media-open-"] {
                let content = try await find(identifier + file.id.uuidString, in: host)
                try checkCapture(source(label: file.title, anchor: content, in: host, window: window), expected: [file], store: store)
            }
            let more = try await find("capture-more-\(file.id.uuidString)", in: host)
            try outsideSources(more, in: host, window: window,
                               reason: "Overflow actions remain independent of the file's content and preview drag surfaces")
        }
        state.filter = .all; state.weekEndingDay = at
        for width: CGFloat in [420, 1024] {
            try await withView(WeeklyScreen(state: state), size: CGSize(width: width, height: 900)) { host, window in
                // Week opens at the full display width in the app. A manually
                // narrowed fixture must scroll to the note's final date before
                // trying to drag its visible caption. Tasks live in Tasks now.
                for scroll in nativeViews(in: host).compactMap({ $0 as? NSScrollView }) {
                    guard let document = scroll.documentView,
                          document.bounds.width > scroll.contentView.bounds.width + 1 else { continue }
                    scroll.contentView.scroll(to: CGPoint(x: document.bounds.maxX - scroll.contentView.bounds.width,
                                                         y: scroll.contentView.bounds.minY))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                try await settle(host)
                let content = try await find("capture-open-\(note.id.uuidString)", in: host)
                try checkCapture(source(label: note.title, anchor: content, in: host, window: window), expected: [note], store: store)
                for prefix in ["capture-more-"] {
                    let control = try await find(prefix + note.id.uuidString, in: host)
                    try outsideSources(control, in: host, window: window,
                                       reason: "Weekly \(prefix) remains outside the content drag source at \(width) points")
                }
            }
        }
        state.filter = .all
        for compact in [false, true] {
            try await withView(GroupedCaptureCard(state: state, group: batchGroup, compact: compact), size: CGSize(width: compact ? 300 : 760, height: 1_000)) { host, window in
                for capture in batch {
                    let prefix = compact ? "capture-compact-open-" : "capture-open-"
                    let content = try await find(prefix + capture.id.uuidString, in: host)
                    try checkCapture(source(label: capture.title, anchor: content, in: host, window: window), expected: [capture], store: store)
                }
                for identifier in ["capture-more-batch-\(batchGroup.primary.id.uuidString)", "capture-more-\(firstBatch.id.uuidString)"] {
                    let more = try await find(identifier, in: host)
                    try outsideSources(more, in: host, window: window,
                                       reason: "Batch and child overflow controls remain independent of each child's full-content drag")
                }
            }
            // Mount the collapsed presentation without invoking a persisted
            // resize action; the payload checks themselves must not save data.
            let minimized = batch.map(\.isMinimized)
            do {
                defer { for (capture, original) in zip(batch, minimized) { capture.isMinimized = original } }
                batch.forEach { $0.isMinimized = true }
                try await withView(GroupedCaptureCard(state: state, group: batchGroup, compact: compact),
                                   size: CGSize(width: compact ? 300 : 760, height: 1_000)) { host, window in
                    let summary = try await find("collection-batch-summary", in: host)
                    try checkCapture(source(label: "\(batch.count) captures", anchor: summary, in: host, window: window),
                                     expected: batch, store: store)
                    let more = try await find("capture-more-batch-\(batchGroup.primary.id.uuidString)", in: host)
                    try outsideSources(more, in: host, window: window,
                                       reason: "Collapsed batch overflow remains separate from its whole-collection preview drag")
                }
            }
        }
        state.toggleHourlyGroup(hour.id)
        try await withView(HourlyCaptureCard(state: state, group: hour), size: CGSize(width: 760, height: 1_600)) { host, window in
            let count = try await find("collection-hour-count", in: host)
            let label = hour.displaysDate ? hour.summaryTitle : "\(prettyDay(hour.id.captureDay, includeWeekday: false)) · \(hour.summaryTitle)"
            try checkCapture(source(label: label, anchor: count, in: host, window: window), expected: hour.captures, store: store)
            let collapse = try await find(in: host, description: "hour collapse control", where: { $0.label == "Collapse actions" })
            try outsideSources(collapse, in: host, window: window, reason: "Expanded hour collapse remains outside whole-collection metadata drag source")
            let more = try await find("capture-more-action-\(hour.actions[0].id.uuidString)", in: host)
            try outsideSources(more, in: host, window: window, reason: "Per-action overflow remains independent of the expanded hour summary source")
        }
        for capture in store.captures {
            try expect(try encoder.encode(CaptureSnapshot(capture)) == snapshots[capture.id], "Resolving production caption writers never modifies source records")
        }
        try expect(try Data(contentsOf: store.managedURL(for: file)!) == fileBytes, "Caption payload inspection preserves the saved original bytes")
        try expect(NSPasteboard.general.changeCount == clipboardRevision, "Production caption inspection never replaces the general clipboard")
        print("PASS: \(checks) production caption drag checks; full capture/collection payloads, native text reading, independent controls and editors.")
    }
}
