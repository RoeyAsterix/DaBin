import Combine
import Foundation

/// Append after a membership scan but before its final stamp verification,
/// making the live-writer race deterministic without touching real history.
private final class GrowingCodexFixture: @unchecked Sendable {
    private let lock = NSLock()
    private let file: URL
    private let bytes: Data
    private var appended = false

    init(file: URL, bytes: Data) { self.file = file; self.bytes = bytes }

    func appendOnce() throws {
        try lock.withLock {
            guard !appended else { return }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: bytes)
            appended = true
        }
    }
}

/// Exercises the default native connection, in-place appends, restart and migration with
/// disposable session files. It never discovers the user's actual Codex folders.
@main @MainActor
struct CodexAutomaticCaptureTests {
    typealias Row = [String: Any]
    struct Failure: Error { let message: String }

    static func expect(_ value: Bool, _ reason: String) throws {
        guard value else { throw Failure(message: reason) }
    }

    static func main() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-Automatic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await exerciseHistory(base: base)
        try await exerciseRecoveredConnection(base: base)
        try await exercisePlainScanAndStagedChange(base: base)
        try await exerciseDeliveryContext(base: base)
        try await exerciseDateWindow(base: base)
        try await exerciseCompressedHistory(base: base)
        try await exerciseMovedChat(base: base)
        try await exerciseGrowingMembership(base: base)
        try await exerciseFileTypes(base: base)
        try await exerciseProjectChoices(base: base)
        try await exerciseChatSyncSwitches(base: base)
        for recovered in [false, true] {
            try await exerciseLegacyReferences(base: base.appendingPathComponent(recovered ? "recovered" : "legacy"),
                                               recovered: recovered)
        }
        try await exerciseLegacyReferences(base: base.appendingPathComponent("markdown-legacy"), recovered: false, markdown: true)
        if let external = ProcessInfo.processInfo.environment["DABIN_AI_WORK_TEST_EXPORT"] {
            try await compareNativeWithExports(fixture: URL(fileURLWithPath: external), base: base)
        }
        print("PASS: Automatic Codex opt-in, nested appends, scope, pause, restart, and source migration.")
    }

    private static func line(_ value: Row) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(10)
        return data
    }

    private static func date(_ epoch: Int) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    private static func header(_ id: String, workspace: String, time: Int) throws -> Data {
        try line(["timestamp": date(time), "type": "session_meta", "payload": [
            "id": id, "cwd": workspace, "timestamp": date(time), "source": "cli", "cli_version": "0.153.4"]])
    }

    private static func turn(_ id: String, _ prompt: String, time: Int, server: String? = nil,
                             createsFile: Bool = true) throws -> Data {
        var events: [Row] = [
            ["type": "task_started", "turn_id": id, "started_at": time],
            ["type": "user_message", "message": prompt, "kind": "plain"],
            ["type": "task_complete", "turn_id": id, "started_at": time, "completed_at": time]
        ]
        if createsFile {
            events.insert(["type": "patch_apply_end", "turn_id": id, "success": true, "status": "completed",
                           "changes": [id + ".md": ["type": "add", "content": "Saved " + id]]], at: 2)
        }
        if let server {
            events.insert(["type": "mcp_tool_call_end", "turn_id": id, "invocation": ["server": server, "tool": "read"]], at: 2)
        }
        var data = Data()
        for payload in events { data.append(try line(["timestamp": date(time), "type": "event_msg", "payload": payload])) }
        return data
    }

    private static func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// A small standards-compliant Zstandard frame with a raw block permits dynamic
    /// fixture workspace paths without making the app or its tests depend on a compressor.
    private static func zstdFrame(_ data: Data) -> Data {
        precondition(data.count < 128 * 1024)
        var result = Data([0x28, 0xb5, 0x2f, 0xfd, 0xa0])
        for shift in [0, 8, 16, 24] { result.append(UInt8(truncatingIfNeeded: data.count >> shift)) }
        let lastBlock = (data.count << 3) | 1
        for shift in [0, 8, 16] { result.append(UInt8(truncatingIfNeeded: lastBlock >> shift)) }
        result.append(data)
        return result
    }

    private static func exerciseChatSyncSwitches(base: URL) async throws {
        let history = base.appendingPathComponent("chat-switch-history")
        let dated = history.appendingPathComponent("2025/09/01")
        let sourceWorkspace = base.appendingPathComponent("Chat switch project")
        for folder in [dated, sourceWorkspace] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let workspace = try AIWorkExportFolder.workspacePath(sourceWorkspace)
        let date = 1_750_000_000
        let since = Date(timeIntervalSince1970: TimeInterval(date))
        let selected = dated.appendingPathComponent("rollout-selected.jsonl")
        let other = dated.appendingPathComponent("rollout-other.jsonl")
        var first = try header("selected", workspace: workspace, time: date)
        first += try turn("first", "Save the draft", time: date + 1)
        try first.write(to: selected)
        var unrelated = try header("other", workspace: workspace, time: date)
        unrelated += try turn("other", "Keep outside the selection", time: date + 2)
        try unrelated.write(to: other)

        let store = try CaptureStore(root: base.appendingPathComponent("chat-switch-archive"))
        let suite = "DaBin.QA.ChatSwitches." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        sync.setNittyGrittyEnabled(true)
        func select(_ threads: Set<String>) throws {
            try sync.connectProjectHistory(folder: history, workspace: workspace, threadIDs: threads,
                                           destination: "Drafts", since: since, fileTypes: [.markdown])
        }
        try select(["selected"])
        await sync.waitForSync()
        let firstID = store.captures.first?.id
        try expect(store.captures.map(\.aiWork?.turnID) == ["first"], "Sync on imports the enabled chat")
        try select([])
        try append(turn("later", "Save the revised draft", time: date + 3), to: selected)
        sync.syncNow()
        await sync.waitForSync()
        try expect(!sync.syncing && sync.status == "Sync is off for all chats" && store.captures.count == 1,
                   "Turning all chats off keeps saved cards and waits for a selection")
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        await sync.waitForSync()
        let restored = sync.connection?.projects?.first
        try expect(restored?.threadIDs == Set<String>() && restored?.destination == "Drafts"
            && restored?.since == since && restored?.fileTypes == [.markdown] && store.captures.count == 1,
            "Relaunch preserves the disabled chat scope, destination, date, and file-type filter")
        try select(["selected"])
        await sync.waitForSync()
        try expect(Set(store.captures.compactMap(\.aiWork?.turnID)) == ["first", "later"]
            && store.captures.first(where: { $0.aiWork?.turnID == "first" })?.id == firstID,
            "Re-enabling the chat catches up once while preserving the original card")

        let olderWorkspace = base.appendingPathComponent("Older chat switch project")
        let fm = FileManager.default
        try fm.createDirectory(at: olderWorkspace, withIntermediateDirectories: true)
        let olderPath = try AIWorkExportFolder.workspacePath(olderWorkspace)
        func selectOlder(_ threads: Set<String>?) throws {
            try sync.connectProjectHistory(folder: history, workspace: olderPath, threadIDs: threads,
                                           destination: "Older drafts", since: nil, fileTypes: [.markdown])
        }
        try selectOlder(nil)
        try selectOlder([])
        let older = dated.appendingPathComponent("rollout-older.jsonl")
        let malformed = dated.appendingPathComponent("rollout-malformed.jsonl")
        let olderDate = date - 100
        var pending = try header("older", workspace: olderPath, time: olderDate)
        pending += try turn("older-draft", "Save the older draft", time: olderDate + 1)
        try pending.write(to: older)
        try Data("{}\n".utf8).write(to: malformed)
        for file in [older, malformed] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(olderDate))],
                                 ofItemAtPath: file.path)
        }
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 2,
                   "A disabled all-dates project keeps older rollouts outside the active project's dated scan")
        try fm.removeItem(at: malformed)
        try selectOlder(nil)
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 3
            && store.captures.first(where: { $0.aiWork?.turnID == "older-draft" })?.projectName == "Older drafts",
            "Turning the all-dates project on catches up older work in its saved destination")
    }

    private static func exerciseCompressedHistory(base: URL) async throws {
        let sessions = base.appendingPathComponent("compressed-sessions")
        let workspace = base.appendingPathComponent("Creative work")
        let dated = sessions.appendingPathComponent("2025/09/01")
        for folder in [workspace, dated] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let stamp = 1_750_000_000
        let thread = "archived-chat"
        let url = dated.appendingPathComponent("rollout-archive.jsonl.zst")
        var bytes = try header(thread, workspace: path, time: stamp)
        bytes += try turn("before", "Use the green cover", time: stamp + 1, createsFile: false)
        bytes += try turn("guide", "Deliver the field guide", time: stamp + 2)
        bytes += try turn("after", "Approved for print", time: stamp + 3, createsFile: false)
        try zstdFrame(bytes).write(to: url)
        let catalog = try await CodexProjectCatalog.discover(in: sessions)
        try expect(catalog.projects.first?.chats.map(\.id) == [thread], "The picker discovers a compressed-only chat")
        let visible = try await CodexSessionFolder.visibleMessages(in: sessions, workspace: path, threadID: thread, since: nil)
        try expect(visible.map(\.text) == ["Use the green cover", "Deliver the field guide", "Approved for print"],
                   "Original chat reads the same public messages from a dated compressed rollout")

        let suite = "DaBin.QA.Compressed." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("compressed-archive"))
        var sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        sync.setNittyGrittyEnabled(true)
        func select(_ types: Set<AIWorkFileType>) throws {
            try sync.connectProjectHistory(folder: sessions, workspace: path, threadIDs: [thread],
                                           destination: "Creative outputs", since: nil, fileTypes: types)
        }
        try select([.pdf])
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.isEmpty, "A mismatched type filter skips a compressed output")
        try select([.markdown])
        await sync.waitForSync()
        let item = store.captures.first
        try expect(sync.error == nil && store.captures.count == 1 && item?.projectName == "Creative outputs"
                   && item?.aiWork?.path == "guide.md" && item?.aiWork?.precedingPrompts == ["Use the green cover"]
                   && item?.aiWork?.followingPrompt == "Approved for print",
                   "Widening a completed compressed scan saves its file and neighboring prompts once")
        let ledger = store.root.appendingPathComponent("AIWorkImported")
        let markers = try FileManager.default.contentsOfDirectory(at: ledger, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("compressed-") }
        try expect(markers.count == 1, "The completed scan keeps one source stamp for the compressed file")
        let before = try Data(contentsOf: markers[0])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: markers[0].path)
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        await sync.waitForSync()
        // The URL returned by contentsOfDirectory can retain pre-fetched metadata.
        let stampDate = try FileManager.default.attributesOfItem(atPath: markers[0].path)[.modificationDate] as? Date
        let afterRestart = try FileManager.default.contentsOfDirectory(atPath: ledger.path).filter { $0.hasPrefix("compressed-") }
        try expect(afterRestart == [markers[0].lastPathComponent] && stampDate == Date(timeIntervalSince1970: 100)
                   && sync.error == nil && store.captures.map(\.id) == item.map { [$0.id] },
                   "Restart skips a completed compressed scan and preserves the original card")

        bytes += try turn("poster", "Also deliver a poster", time: stamp + 4)
        try zstdFrame(bytes).write(to: url, options: .atomic)
        sync.syncNow()
        await sync.waitForSync()
        let renewed = try Data(contentsOf: markers[0])
        try expect(before != renewed && Set(store.captures.compactMap { $0.aiWork?.path }) == ["guide.md","poster.md"],
                   "Replacing an archive invalidates its stamp and imports only the new output")
    }

    private static func exerciseMovedChat(base: URL) async throws {
        let history = base.appendingPathComponent("mixed-project-history")
        let origin = base.appendingPathComponent("First project")
        let destination = base.appendingPathComponent("Second project")
        for url in [history, origin, destination] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let a = try AIWorkExportFolder.workspacePath(origin)
        let b = try AIWorkExportFolder.workspacePath(destination)
        let thread = "moving-between-projects"
        let stamp = 1_760_000_000
        func scopedTurn(_ id: String, _ project: String, _ offset: Int) throws -> Data {
            let bytes = try turn(id, "Prompt " + id, time: stamp + offset)
            let boundary = bytes.firstIndex(of: 10)! + 1
            let context = try line(["type": "turn_context", "payload": ["turn_id": id, "cwd": project]])
            return bytes.prefix(boundary) + context + bytes.suffix(from: boundary)
        }
        var data = try header(thread, workspace: a, time: stamp)
        data += try scopedTurn("first-private", a, 1)
        data += try scopedTurn("moved-guide", b, 2)
        data += try scopedTurn("back-home", a, 3)
        try zstdFrame(data).write(to: history.appendingPathComponent("rollout-moving.jsonl.zst"))
        let store = try CaptureStore(root: base.appendingPathComponent("mixed-project-archive"))
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        try sync.connectProjectHistory(folder: history, workspace: b, threadIDs: nil, destination: "Moved work", since: nil)
        await sync.waitForSync()
        let picked = store.captures.first?.aiWork
        try expect(sync.error == nil && store.captures.count == 1 && picked?.path == "moved-guide.md"
                   && picked?.workspace == b && picked?.prompt == "Prompt moved-guide"
                   && picked?.precedingPrompts?.isEmpty == true && picked?.followingPrompt == nil,
                   "An all-chats watch includes moved work and excludes neighboring foreign prompts")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: [thread], destination: "Origin work", since: nil)
        await sync.waitForSync()
        let filed = Dictionary(grouping: store.captures, by: { $0.projectName ?? "" })
        try expect(sync.error == nil && filed["Origin work"]?.count == 2 && filed["Moved work"]?.count == 1,
                   "A single compressed chat can deliver independently to both connected projects")
    }

    private static func waitForAutomaticImport(_ id: String, _ store: CaptureStore,
                                               _ sync: AIWorkSyncController) async throws {
        let deadline = Date().addingTimeInterval(14)
        while !store.captures.contains(where: { $0.aiWork?.turnID == id }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try expect(store.captures.contains { $0.aiWork?.turnID == id },
                   "Expected automatic append import without manual refresh. \(sync.error ?? sync.status)")
        await sync.waitForSync()
    }

    private static func exerciseGrowingMembership(base: URL) async throws {
        let history = base.appendingPathComponent("growing-membership-history")
        let origin = base.appendingPathComponent("Growing origin")
        let destination = base.appendingPathComponent("Growing destination")
        for folder in [history, origin, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let a = try AIWorkExportFolder.workspacePath(origin)
        let b = try AIWorkExportFolder.workspacePath(destination)
        let thread = "active-moving-chat", epoch = 1_760_000_000
        func movedTurn(_ id: String, offset: Int) throws -> Data {
            let bytes = try turn(id, "Prompt " + id, time: epoch + offset)
            let boundary = bytes.firstIndex(of: 10)! + 1
            let context = try line(["type": "turn_context", "payload": ["turn_id": id, "cwd": b]])
            return bytes.prefix(boundary) + context + bytes.suffix(from: boundary)
        }
        let file = history.appendingPathComponent("rollout-active.jsonl")
        let initial = try header(thread, workspace: a, time: epoch)
            + turn("origin-delivery", "Keep this original", time: epoch + 1)
            + movedTurn("moved-first", offset: 2)
        try initial.write(to: file)
        let growth = GrowingCodexFixture(file: file, bytes: try movedTurn("moved-later", offset: 3))
        let membership = CodexSessionMembership { entry, root in
            let workspaces = try CodexSessionFolder.additionalWorkspaces(of: entry, in: root)
            try growth.appendOnce()
            return workspaces
        }
        let store = try CaptureStore(root: base.appendingPathComponent("growing-membership-archive"))
        let sync = AIWorkSyncController(store: store, sessionMembership: membership)
        var errors: [String] = [], statuses: [String] = []
        let errorObserver = sync.$error.compactMap { $0 }.sink { errors.append($0) }
        let statusObserver = sync.$status.sink { statuses.append($0) }
        defer { errorObserver.cancel(); statusObserver.cancel(); sync.disconnect() }
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: [thread],
                                       destination: "Growing originals", since: nil)
        await sync.waitForSync()
        let retained = store.captures.map(\.id)
        try expect(retained.count == 1, "The origin deliverable is committed before membership changes")
        try sync.connectProjectHistory(folder: history, workspace: b, threadIDs: [thread],
                                       destination: "Growing moved work", since: nil)
        await sync.waitForSync()
        try expect(errors.isEmpty && statuses.contains("Codex is still writing · Sync will retry automatically"),
                   "A same-inode append during membership verification remains retryable without a failed-original alert")
        // No Check now call: the existing watcher must converge after the append.
        try await waitForAutomaticImport("moved-later", store, sync)
        try expect(errors.isEmpty && sync.error == nil && sync.status == "Watching Codex activity"
                   && sync.connection?.paused == false && store.captures.count == 3
                   && retained.allSatisfy({ id in store.captures.contains { $0.id == id } }),
                   "Automatic retry returns to watching, retains committed originals and creates no duplicate cards")
        let moved = store.captures.filter { $0.projectName == "Growing moved work" }
        try expect(Set(moved.compactMap { $0.aiWork?.turnID }) == ["moved-first", "moved-later"],
                   "Fresh membership routes both completed deliverables to the selected project")
    }

    private static func exerciseHistory(base: URL) async throws {
        let files = FileManager.default
        let workspace = base.appendingPathComponent("Cost report")
        let sessions = base.appendingPathComponent("local-codex/sessions")
        let day = sessions.appendingPathComponent("2025/09/01")
        try files.createDirectory(at: workspace, withIntermediateDirectories: true)
        try files.createDirectory(at: day, withIntermediateDirectories: true)
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let thread = UUID().uuidString
        let source = day.appendingPathComponent("rollout-2025-09-01T12-00-00-\(thread).jsonl")
        let origin = Int(Date().timeIntervalSince1970) - 100
        var seed = try header(thread, workspace: path, time: origin)
        seed.append(try turn("early", "Outside the selected period", time: origin))
        seed.append(try turn("first", "Draft the cost report", time: origin + 10))
        try seed.write(to: source)
        let foreign = UUID().uuidString
        let other = day.appendingPathComponent("rollout-2025-09-01T12-00-01-\(foreign).jsonl")
        var foreignData = try header(foreign, workspace: base.path, time: origin)
        foreignData.append(try turn("another-project", "Private in another workspace", time: origin + 12))
        try foreignData.write(to: other)
        let suite = "DaBin.CodexAutomaticCaptureTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("Archive"))
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        sync.start()
        try expect(sync.connection == nil && store.captures.isEmpty, "History capture starts off.")
        sync.selectedProject = "Client"
        try sync.connectHistory(folder: sessions, workspace: workspace,
                                since: Date(timeIntervalSince1970: TimeInterval(origin + 1)))
        await sync.waitForSync()
        try expect(sync.connection?.usesHistory == true && sync.error == nil, "Native history connection should succeed.")
        try expect(store.captures.map(\.aiWork?.turnID) == ["first"] && store.captures.first?.projectName == "Client",
                   "Initial scan must respect the selected workspace, time and project.")
        let update = try turn("second", "Shorten the pricing section", time: origin + 20)
        // Leave the final newline unwritten until the next filesystem event.
        try append(Data(update.dropLast()), to: source)
        sync.syncNow()
        await sync.waitForSync()
        try expect(store.captures.count == 1, "A partial completion record cannot commit.")
        try append(Data([10]), to: source)
        try await waitForAutomaticImport("second", store, sync)
        try expect(store.captures.count == 2, "The completed turn is imported once.")
        sync.setPaused(true)
        try append(try turn("paused", "Saved during the pause", time: origin + 30), to: source)
        sync.stop()
        sync.start()
        await sync.waitForSync()
        try expect(sync.connection?.usesHistory == true && sync.connection?.paused == true && store.captures.count == 2,
                   "A restored bookmark retains the native source and pause choice.")
        sync.setPaused(false)
        await sync.waitForSync()
        try expect(store.captures.count == 3, "Resume catches up without a helper process.")
        sync.stop()
        let newDay = sessions.appendingPathComponent("2025/09/02")
        try files.createDirectory(at: newDay, withIntermediateDirectories: true)
        let newThread = UUID().uuidString
        let newFile = newDay.appendingPathComponent("rollout-2025-09-02T12-00-00-\(newThread).jsonl")
        var offline = try header(newThread, workspace: path, time: origin + 40)
        offline.append(try turn("offline", "Captured while closed", time: origin + 50))
        try offline.write(to: newFile)
        sync.start()
        await sync.waitForSync()
        try expect(store.captures.count == 4 && sync.error == nil, "Reopening catches up across date buckets.")
        sync.stop()
        let existing = store.captures.first { $0.aiWork?.turnID == "first" }!
        let removed = store.captures.first { $0.aiWork?.turnID == "second" }!
        try store.convertToTask(existing)
        try store.moveToTrash(removed)
        guard let trashed = store.trashedCaptures.first(where: { $0.id == removed.id }) else {
            throw Failure(message: "Expected a retained trash fixture")
        }
        _ = try store.permanentlyRemove(trashed)
        var richerHistory = try header(thread, workspace: path, time: origin)
        richerHistory.append(try turn("first", "Draft the cost report", time: origin + 10, server: "linear"))
        richerHistory.append(try turn("second", "Shorten the pricing section", time: origin + 20, server: "figma"))
        try richerHistory.write(to: source)
        sync.start()
        await sync.waitForSync()
        try expect(existing.isTask && existing.projectName == "Client" && existing.aiWork?.mcpServers == ["linear"],
                   "Existing ledger markers allow enrichment of retained cards on restart")
        try expect(store.currentCapture(id: removed.id) == nil && store.captures.count == 3,
                   "Reading MCP evidence never resurrects an explicitly removed turn")
        sync.disconnect()
        try append(try turn("disconnected", "Leave in Codex", time: origin + 60), to: source)
        sync.start()
        await sync.waitForSync()
        try expect(store.captures.count == 3 && sync.connection == nil, "Disconnect removes the history grant.")
    }

    private static func exerciseRecoveredConnection(base: URL) async throws {
        let root = base.appendingPathComponent("connection-recovery")
        let original = root.appendingPathComponent("custom-history", isDirectory: true)
        let replacementHome = root.appendingPathComponent("replacement/.codex", isDirectory: true)
        let replacement = replacementHome.appendingPathComponent("sessions", isDirectory: true)
        let files = FileManager.default
        for folder in [original, replacement] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let suite = "DaBin.CodexGrant.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root.appendingPathComponent("archive"))
        var sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        let epoch = 1_756_728_000
        let canonicalRoot = try AIWorkExportFolder.workspacePath(root)
        let first = canonicalRoot + "/Atlas"
        let second = canonicalRoot + "/Paper"
        let chosen = UUID().uuidString
        sync.setNittyGrittyEnabled(true)
        try sync.connectProjectHistory(folder: original, workspace: first, threadIDs: [chosen], destination: "Atlas board",
                                       since: Date(timeIntervalSince1970: Double(epoch)), fileTypes: [.markdown])
        sync.setPaused(true)
        // File URLs may differ only by a directory hint after a bookmark resolves.
        let withoutSlash = URL(fileURLWithPath: original.path, isDirectory: false)
        try sync.connectProjectHistory(folder: withoutSlash, workspace: second, threadIDs: nil, destination: "Paper board",
                                       since: nil, until: Date(timeIntervalSince1970: Double(epoch + 100)), fileTypes: [.markdown])
        let selections = sync.connection?.projects
        try expect(selections?.count == 2, "Editing the same folder with a different URL spelling preserves all projects")
        let bookmark = sync.connection?.bookmark
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        try expect(sync.folderURL != nil && sync.connection?.bookmark == bookmark && sync.connection?.paused == true,
                   "An empty previously granted custom history folder reopens without replacing its valid bookmark")
        sync.stop()

        let key = "DaBin.aiWork.connection.v1"
        guard let data = defaults.data(forKey: key) else { throw Failure(message: "Missing saved grant") }
        let saved = try JSONDecoder().decode(AIWorkSyncController.Connection.self, from: data)
        func replaceGrant(_ data: Data) throws {
            let changed = AIWorkSyncController.Connection(bookmark: data, workspace: saved.workspace, since: saved.since,
                                                          paused: saved.paused, source: saved.source, projects: saved.projects)
            defaults.set(try JSONEncoder().encode(changed), forKey: key)
        }
        // An old parent grant can still give the app a durable, narrower sessions grant.
        try replaceGrant(replacementHome.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                      includingResourceValuesForKeys: nil, relativeTo: nil))
        sync.start()
        var stale = false
        guard let narrower = sync.connection?.bookmark else { throw Failure(message: "Missing migrated grant") }
        let migrated = try URL(resolvingBookmarkData: narrower, options: [.withSecurityScope, .withoutUI],
                               relativeTo: nil, bookmarkDataIsStale: &stale)
        try expect(migrated.standardizedFileURL.path == replacement.standardizedFileURL.path && !stale,
                   "An older home grant is migrated to the actual sessions directory")
        sync.stop()
        try replaceGrant(Data("unreadable-bookmark".utf8))
        sync.start()
        try expect(sync.needsHistoryAccess && sync.connection?.projects == selections && sync.connection?.paused == true,
                   "An expired grant leaves the exact projects, chat and file filters, dates and pause choice available")
        var denied = false
        do { try sync.reconnectHistory(folder: root.appendingPathComponent("absent")) } catch { denied = true }
        try expect(denied && sync.needsHistoryAccess && sync.connection?.projects == selections,
                   "A failed repair preserves the saved settings for another attempt")

        func session(_ thread: String, _ workspace: String, _ name: String) throws -> URL {
            let file = replacement.appendingPathComponent("rollout-" + thread + ".jsonl")
            try (header(thread, workspace: workspace, time: epoch) + turn(name, name, time: epoch + 1)).write(to: file)
            return file
        }
        let live = try session(chosen, first, "selected")
        _ = try session(UUID().uuidString, first, "excluded")
        _ = try session(UUID().uuidString, second, "paper")
        try sync.reconnectHistory(folder: replacementHome)
        await sync.waitForSync()
        try expect(!sync.needsHistoryAccess && sync.connection?.projects == selections && sync.error == nil
                   && sync.connection?.paused == true && store.captures.isEmpty, "Reauthorizing retains pause and imports no work")
        sync.setPaused(false)
        await sync.waitForSync()
        try expect(Set(store.captures.compactMap { $0.aiWork?.turnID }) == ["selected", "paper"],
                   "The replacement source enforces the original project and chat policies")
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        try append(try turn("offline", "Written while closed", time: epoch + 2), to: live)
        sync.start()
        await sync.waitForSync()
        try expect(store.captures.first(where: { $0.aiWork?.turnID == "offline" })?.projectName == "Atlas board",
                   "A fresh controller automatically catches up using the repaired bookmark and original destination")
        try append(try turn("live", "Written after relaunch", time: epoch + 3), to: live)
        try await waitForAutomaticImport("live", store, sync)

        sync.stop()
        let moved = root.appendingPathComponent("renamed/sessions", isDirectory: true)
        try files.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: replacement, to: moved)
        sync.start()
        await sync.waitForSync()
        try expect(sync.folderURL?.standardizedFileURL.path == moved.standardizedFileURL.path && !sync.needsHistoryAccess,
                   "A stale grant follows the same directory after a genuine rename while the app is closed")

        let kept = root.appendingPathComponent("kept/sessions", isDirectory: true)
        try files.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: moved, to: kept)
        try files.createDirectory(at: moved, withIntermediateDirectories: true)
        let lookalike = moved.appendingPathComponent("rollout-" + chosen + ".jsonl")
        try (header(chosen, workspace: first, time: epoch) + turn("lookalike", "Different source", time: epoch + 4)).write(to: lookalike)
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.needsHistoryAccess && !store.captures.contains { $0.aiWork?.turnID == "lookalike" },
                   "A watcher never switches to a different directory occupying the previous path")
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        await sync.waitForSync()
        try expect(sync.needsHistoryAccess && sync.connection?.projects == selections
                   && !store.captures.contains { $0.aiWork?.turnID == "lookalike" },
                   "Cold startup checks the original identity embedded in a stale grant before reading any work")
        try sync.reconnectHistory(folder: kept)
        await sync.waitForSync()
        try expect(!sync.needsHistoryAccess && store.captures.count == 4,
                   "Explicitly choosing the kept source resumes imports and preserves the original four cards")
        sync.setPaused(true)
        let pausedOriginal = root.appendingPathComponent("paused-original", isDirectory: true)
        try files.moveItem(at: kept, to: pausedOriginal)
        try files.createDirectory(at: kept, withIntermediateDirectories: true)
        try files.copyItem(at: lookalike, to: kept.appendingPathComponent(lookalike.lastPathComponent))
        sync.setPaused(false)
        await sync.waitForSync()
        try expect(sync.needsHistoryAccess && !store.captures.contains { $0.aiWork?.turnID == "lookalike" },
                   "Pausing and resuming cannot transfer the previously established grant to a replacement directory")
    }

    private static func exercisePlainScanAndStagedChange(base: URL) async throws {
        let fm = FileManager.default
        let first = base.appendingPathComponent("scan-current/sessions", isDirectory: true)
        let next = base.appendingPathComponent("scan-staged/sessions", isDirectory: true)
        for directory in [first, next] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        let root = try AIWorkExportFolder.workspacePath(base)
        let a = root + "/Atlas", b = root + "/Paper"
        let epoch = 1_760_000_000
        let file = first.appendingPathComponent("rollout-plain.jsonl")
        try (header("selected", workspace: a, time: epoch) + turn("first", "First", time: epoch)).write(to: file)
        let suite = "DaBin.ScanAndChange.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("scan-archive"))
        var sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        func selectFirst() throws {
            try sync.connectProjectHistory(folder: first, workspace: a, threadIDs: ["selected"], destination: "Atlas", since: nil)
        }
        try selectFirst()
        await sync.waitForSync()
        let ledger = store.root.appendingPathComponent("AIWorkImported")
        let files = try fm.contentsOfDirectory(at: ledger, includingPropertiesForKeys: nil)
        guard let stamp = files.first(where: { $0.lastPathComponent.hasPrefix("rollout-") }) else {
            throw Failure(message: "Missing durable plain rollout stamp")
        }
        let untouched = Date(timeIntervalSince1970: 100)
        try fm.setAttributes([.modificationDate: untouched], ofItemAtPath: stamp.path)
        var folderUpdates = 0
        let listener = sync.$folderURL.sink { _ in folderUpdates += 1 }
        try selectFirst()
        await sync.waitForSync()
        try expect(folderUpdates == 1 && store.captures.count == 1, "An unchanged Save keeps its active watcher and cards")
        listener.cancel()
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        await sync.waitForSync()
        let date = try fm.attributesOfItem(atPath: stamp.path)[.modificationDate] as? Date
        try expect(date == untouched && store.captures.count == 1, "Relaunch skips a completed unchanged plain rollout")
        try append(try turn("appended", "A new version", time: epoch + 1), to: file)
        try await waitForAutomaticImport("appended", store, sync)

        let damaged = first.appendingPathComponent("rollout-damaged.jsonl")
        try Data("broken header\n".utf8).write(to: damaged)
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error != nil, "An unreadable history header appears in connection status")
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error != nil, "Polling retains the issue until the source changes")
        try (header("selected", workspace: a, time: epoch) + turn("fixed", "Recovered", time: epoch + 2)).write(to: damaged)
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 3, "A repaired header automatically clears the issue and imports its file")

        let before = sync.connection?.projects
        var rejected = false
        do {
            try sync.connectProjectHistory(folder: next, workspace: b, threadIDs: [], destination: "Other", since: nil,
                                           preserveProjectsOnFolderChange: true)
        } catch { rejected = true }
        try expect(rejected && sync.connection?.projects == before && sync.folderURL?.standardizedFileURL.path == first.standardizedFileURL.path,
                   "An invalid staged replacement preserves the working connection")
        try (header("other", workspace: b, time: epoch) + turn("other", "New source", time: epoch)).write(to: next.appendingPathComponent("rollout-next.jsonl"))
        try sync.connectProjectHistory(folder: next, workspace: b, threadIDs: nil, destination: "Other", since: nil,
                                       preserveProjectsOnFolderChange: true)
        await sync.waitForSync()
        try expect(sync.connection?.projects?.count == 2 && sync.connection?.projects?.first == before?.first
                   && store.captures.first(where: { $0.aiWork?.turnID == "other" })?.projectName == "Other",
                   "Committing the staged source preserves the earlier scope and activates the new project")
    }

    private static func exerciseDeliveryContext(base: URL) async throws {
        let fm = FileManager.default
        let folder = base.appendingPathComponent("context-history")
        let workspace = base.appendingPathComponent("Context project")
        for url in [folder, workspace] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let source = folder.appendingPathComponent("rollout-context.jsonl")
        let stamp = 1_750_150_000
        var content = try header("context", workspace: path, time: stamp)
        for (n, words) in ["Not retained", "Plan the deck", "Use our brand"].enumerated() {
            content.append(try turn("plan-\(n)", words, time: stamp + n, createsFile: false))
        }
        content.append(try turn("deck", "Create the deck", time: stamp + 4))
        try content.write(to: source)
        let store = try CaptureStore(root: base.appendingPathComponent("context-archive"))
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        try sync.connectProjectHistory(folder: folder, workspace: path, threadIDs: ["context"], destination: "Client", since: nil)
        await sync.waitForSync()
        guard let card = store.captures.first else { throw Failure(message: "Missing delivery") }
        try expect(sync.error == nil && store.captures.count == 1 && card.aiWork?.precedingPrompts == ["Plan the deck", "Use our brand"]
                   && card.aiWork?.prompt == "Create the deck" && card.aiWork?.followingPrompt == nil,
                   "Only the file is a card; bounded context excludes earlier chat")
        try append(try turn("next", "Looks good", time: stamp + 5, createsFile: false), to: source)
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 1 && card.aiWork?.followingPrompt == "Looks good",
                   "A later completed prompt attaches to the same card across an incremental scan")
        try store.convertToTask(card)
        sync.stop()
        try append(try turn("extra", "No further changes", time: stamp + 6, createsFile: false), to: source)
        sync.start()
        await sync.waitForSync()
        let restored = try CaptureStore(root: store.root)
        try expect(sync.error == nil && restored.captures.count == 1 && restored.captures[0].id == card.id
                   && restored.captures[0].aiWork?.followingPrompt == "Looks good" && restored.captures[0].isTask,
                   "Replay and reopen preserve the first follow-up, file, and task")
    }

    private static func exerciseDateWindow(base: URL) async throws {
        let fm = FileManager.default
        let history = base.appendingPathComponent("range-history")
        let source = base.appendingPathComponent("Range project")
        for folder in [source, history] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let workspace = try AIWorkExportFolder.workspacePath(source)
        let file = history.appendingPathComponent("rollout-range.jsonl.zst")
        let start = 1_750_000_000
        func instant(_ offset: Int) -> Date { Date(timeIntervalSince1970: Double(start + offset)) }
        var bytes = try header("range", workspace: workspace, time: start - 1)
        for (id, offset) in [("before", -1), ("first", 0), ("inside", 1), ("end", 2)] {
            bytes += try turn(id, "Prompt " + id, time: start + offset)
        }
        try zstdFrame(bytes).write(to: file)
        try fm.setAttributes([.modificationDate: instant(-100)], ofItemAtPath: file.path)
        let suite = "DaBin.DateWindow." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("range-archive"))
        var sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        func select(until: Date) throws {
            try sync.connectProjectHistory(folder: history, workspace: workspace, threadIDs: nil, destination: "Date range",
                                           since: instant(0), until: until)
        }
        try select(until: instant(2))
        await sync.waitForSync()
        guard let first = store.captures.first(where: { $0.aiWork?.turnID == "first" }),
              let second = store.captures.first(where: { $0.aiWork?.turnID == "inside" }) else {
            throw Failure(message: "Missing in-range captures")
        }
        try expect(store.captures.count == 2 && first.aiWork?.precedingPrompts == []
                   && first.aiWork?.followingPrompt == "Prompt inside" && second.aiWork?.followingPrompt == nil,
                   "Only in-range files, preceding prompts and following prompts are attached")
        if let work = first.aiWork {
            let messages = try await sync.readOriginalChat(work)
            try expect(messages.map(\.text) == ["Prompt before", "Prompt first", "Prompt inside", "Prompt end"],
                       "Full Codex chat shows the connected thread outside the import date range")
            let outside = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: workspace,
                                        threadID: "range", threadTitle: "Range", parentThreadID: nil,
                                        turnID: "before", occurredAt: instant(-1), prompt: "Prompt before",
                                        outputs: []).provenance(for: nil)
            try expect(!sync.canReadOriginalChat(outside),
                       "An exchange outside the import remains ineligible to open the reader itself")
        }
        do { try select(until: instant(0)); throw Failure(message: "Accepted an empty date interval") }
        catch CaptureStoreError.invalidOriginal {}
        try expect(sync.connection?.projects?.first?.until == instant(2),
                   "An inverted or empty window never replaces the saved connection")
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        await sync.waitForSync()
        try expect(sync.connection?.projects?.first?.until == instant(2) && store.captures.count == 2,
                   "Relaunch restores and enforces the saved upper bound")
        try select(until: instant(3))
        await sync.waitForSync()
        try expect(store.captures.count == 3 && store.currentCapture(id: first.id) === first
                   && second.aiWork?.followingPrompt == "Prompt end",
                   "Widening the compressed scan imports the omitted boundary revision and fills context once")
        try sync.connectProjectHistory(folder: history, workspace: workspace, threadIDs: nil, destination: "Date range",
                                       since: instant(1), until: instant(2))
        await sync.waitForSync()
        try expect(second.aiWork?.precedingPrompts == ["Prompt first"] && second.aiWork?.followingPrompt == "Prompt end",
                   "Editing dates leaves the previously saved card's surrounding context intact")
        try select(until: instant(1))
        await sync.waitForSync()
        try expect(store.captures.count == 3 && second.aiWork.map(sync.canReadOriginalChat) == false,
                   "Narrowing the window preserves earlier imports and limits source access")
        bytes += try turn("appended", "Prompt outside", time: start + 9)
        try zstdFrame(bytes).write(to: file)
        sync.syncNow()
        await sync.waitForSync()
        try expect(store.captures.count == 3 && sync.error == nil,
                   "New source activity outside a closed window stays out")
    }

    private static func exerciseFileTypes(base: URL) async throws {
        let fm = FileManager.default
        let folder = base.appendingPathComponent("types-history")
        let workspace = base.appendingPathComponent("File types")
        for url in [folder, workspace] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let session = folder.appendingPathComponent("rollout-types.jsonl")
        let stamp = 1_750_150_000
        func deliver(_ id: String, _ offset: Int) throws -> Data {
            let files = Dictionary(uniqueKeysWithValues: ["PDF", "png", "txt"].map { ext in
                (id + "." + ext, ["type": "add", "content": ext])
            })
            let events: [Row] = [
                ["type": "task_started", "turn_id": id, "started_at": stamp + offset],
                ["type": "user_message", "message": "Deliver the " + id + " files"],
                ["type": "patch_apply_end", "turn_id": id, "success": true, "status": "completed", "changes": files],
                ["type": "task_complete", "turn_id": id, "completed_at": stamp + offset]
            ]
            var data = Data()
            for event in events { data.append(try line(["timestamp": date(stamp + offset), "type":"event_msg", "payload":event])) }
            return data
        }
        try (header("types", workspace: path, time: stamp) + deliver("first", 1)).write(to: session)
        let suite = "DaBin.QA.Types." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("types-archive"))
        var sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        func names() -> Set<String> { Set(store.captures.compactMap { $0.aiWork?.path }) }
        func choose(_ types: Set<AIWorkFileType>?) throws {
            try sync.connectProjectHistory(folder: folder, workspace: path, threadIDs: ["types"],
                                           destination: "Exports", since: nil, fileTypes: types)
        }
        sync.setNittyGrittyEnabled(true)
        try choose([.pdf])
        await sync.waitForSync()
        try expect(names() == ["first.PDF"] && sync.error == nil, "The archive receives only the matching PDF in a mixed turn")
        let pdf = store.captures[0]
        try store.moveToTrash(pdf)
        _ = try store.permanentlyRemove(store.trashedCaptures[0])
        sync.stop()
        sync = AIWorkSyncController(store: store, defaults: defaults)
        sync.start()
        await sync.waitForSync()
        try expect(sync.nittyGrittyEnabled && sync.connection?.projects?.first?.fileTypes == [.pdf] && names().isEmpty,
                   "Relaunch restores both controls without resurrecting a deleted output")
        try choose([.png])
        await sync.waitForSync()
        try expect(names() == ["first.png"], "A different type from the same completed turn is still importable")
        try append(try deliver("second", 2), to: session)
        sync.syncNow()
        await sync.waitForSync()
        try expect(names() == ["first.png", "second.png"], "New turns obey the same project filter")
        sync.setPaused(true)
        sync.setNittyGrittyEnabled(false)
        await sync.waitForSync()
        try expect(names().count == 2 && sync.connection?.paused == true, "Changing mode respects pause")
        sync.setPaused(false)
        await sync.waitForSync()
        try expect(names() == ["first.png", "first.txt", "second.PDF", "second.png", "second.txt"],
                   "Disabling advanced mode imports deferred types but preserves the user's deleted PDF")
        sync.setNittyGrittyEnabled(true)
        try append(try deliver("third", 3), to: session)
        sync.syncNow()
        await sync.waitForSync()
        try expect(names().contains("third.png") && !names().contains("third.PDF") && !names().contains("third.txt")
                   && names().count == 6, "Re-enabling restores the remembered filter; previously imported files remain")
        var interrupted: Capture?
        sync.onImport = { cards in
            if cards.first?.aiWork?.turnID == "fourth", interrupted == nil {
                interrupted = cards.first
                sync.setPaused(true)
            }
        }
        try choose([.pdf, .png])
        await sync.waitForSync()
        try append(try deliver("fourth", 4), to: session)
        sync.syncNow()
        await sync.waitForSync()
        guard let interrupted else { throw Failure(message: "Missing interrupted partial output") }
        _ = try store.remove(interrupted)
        sync.onImport = nil
        sync.setPaused(false)
        await sync.waitForSync()
        try expect(store.currentCapture(id: interrupted.id) == nil && store.captures.filter { $0.aiWork?.turnID == "fourth" }.count == 1,
                   "A deleted member of an interrupted batch stays deleted while its sibling finishes")
        let legacy = Data(#"{"workspace":"/repo","destination":"Old"}"#.utf8)
        let decoded = try JSONDecoder().decode(AIWorkSyncController.ProjectSelection.self, from: legacy)
        try expect(decoded.includesFile(path: "book.pdf", nittyGrittyEnabled: true), "Legacy subscriptions default to all file types")
    }

    private static func exerciseProjectChoices(base: URL) async throws {
        let history = base.appendingPathComponent("picker-history")
        let day = history.appendingPathComponent("2026/11/20")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let atlas = base.appendingPathComponent("Atlas")
        let paper = base.appendingPathComponent("Paper")
        for folder in [atlas, paper] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let a = try AIWorkExportFolder.workspacePath(atlas), b = try AIWorkExportFolder.workspacePath(paper)
        let first = UUID().uuidString, hidden = UUID().uuidString, second = UUID().uuidString
        let epoch = 1_750_000_000
        func session(_ project: String, _ thread: String, _ key: String) throws -> URL {
            let file = day.appendingPathComponent("rollout-2026-11-20T08-00-00-" + thread + ".jsonl")
            let bytes = try header(thread, workspace: project, time: epoch) + turn(key, key, time: epoch)
            try bytes.write(to: file)
            return file
        }
        let selected = try session(a, first, "chosen")
        _ = try session(a, hidden, "not-selected")
        _ = try session(b, second, "another-project")
        let suite = "DaBin.ProjectSources." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("picker-archive"))
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        sync.selectedProject = "Manual imports"
        var seed: AIWorkReceipt?
        let handle = try FileHandle(forReadingFrom: selected)
        defer { try? handle.close() }
        try await CodexRolloutReader.read(file: handle, workspace: a, since: nil) { seed = $0 }
        guard let seed else { throw Failure(message: "Missing existing delivery fixture") }
        let existing = try await store.importAIWork(seed, projectName: nil)[0]
        try store.convertToTask(existing)
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: [first], destination: "Atlas board", since: nil)
        await sync.waitForSync()
        try expect(sync.error == nil && existing.isTask && existing.projectName == "Atlas board" && existing.aiWork?.threadTitle == "chosen" && store.captures.count == 1,
                   "Only the selected chat is filed, preserving its existing task and stable ID")
        guard let metadata = existing.aiWork else { throw Failure(message: "Expected saved Codex work") }
        let outside = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: a, threadID: hidden,
                                    threadTitle: "Outside", parentThreadID: nil, turnID: "not-selected",
                                    occurredAt: metadata.occurredAt, prompt: "not-selected", outputs: []).provenance(for: nil)
        try expect(sync.canReadOriginalChat(metadata) && !sync.canReadOriginalChat(outside),
                   "The live transcript follows the specific chat selection")
        let original = try await sync.readOriginalChat(metadata)
        try expect(original.contains(where: { $0.role == .user && $0.text == "chosen" }),
                   "Read-only transcript returns the saved project's user prompt")
        do {
            _ = try await sync.readOriginalChat(outside)
            throw Failure(message: "An unselected chat was opened")
        } catch CaptureStoreError.invalidOriginal { }
        try sync.connectProjectHistory(folder: history, workspace: b, threadIDs: nil, destination: "Paper board", since: nil)
        await sync.waitForSync()
        try expect(sync.connection?.projects?.count == 2 && store.workspace.projectNames.contains("Atlas board")
                    && store.workspace.projectNames.contains("Paper board"), "Both project connections and project markers coexist")
        try expect(store.captures.first(where: { $0.aiWork?.threadID == second })?.projectName == "Paper board",
                   "A second workspace is filed separately")
        sync.stop()
        _ = try session(b, UUID().uuidString, "new-chat-in-all")
        _ = try session(a, UUID().uuidString, "new-chat-in-selected-only")
        try append(try turn("follow-up", "Change the cover", time: epoch + 2), to: selected)
        sync.start()
        await sync.waitForSync()
        try expect(sync.error == nil && Set(store.captures.compactMap { $0.aiWork?.turnID }) ==
                   ["chosen", "another-project", "new-chat-in-all", "follow-up"], "Restart restores both subscriptions and scopes")
        try expect(sync.selectedProject == "Manual imports", "Codex subscriptions preserve the manual import destination")
        try sync.removeProjectHistory(workspace: b)
        _ = try session(b, UUID().uuidString, "after-stopping")
        try append(try turn("still-watched", "Revise the cover", time: epoch + 3), to: selected)
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.connection?.projects?.count == 1 && store.captures.contains(where: { $0.aiWork?.turnID == "still-watched" })
                   && !store.captures.contains(where: { $0.aiWork?.turnID == "after-stopping" }),
                   "Stopping one project preserves previous files and the other project's live import")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: nil, destination: "Atlas board", since: nil)
        await sync.waitForSync()
        try expect(store.captures.filter({ $0.aiWork?.turnID == "chosen" }).count == 1 &&
                   store.captures.first(where: { $0.aiWork?.threadID == hidden })?.projectName == "Atlas board",
                   "Widening the selection picks up existing chats without duplicating the first one")
    }

    private static func exerciseLegacyReferences(base: URL, recovered: Bool, markdown: Bool = false) async throws {
        let workspace = base.appendingPathComponent("Delivery")
        let history = base.appendingPathComponent("delivery-history")
        let day = history.appendingPathComponent("2026/11/20")
        let fm = FileManager.default
        for folder in [workspace, day] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let store = try CaptureStore(root: base.appendingPathComponent("delivery-archive"))
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        let thread = UUID().uuidString
        let epoch = 1_750_100_000
        let reply = markdown ? "[Download cover](<\(path)/cover.pdf>)" :
            ":codex-file-citation{path=\"" + path + "/cover.pdf\" purpose=\"output\"}"
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: path, threadID: thread,
                                    threadTitle: "Codex conversation", parentThreadID: nil, turnID: "deliver",
                                    occurredAt: Date(timeIntervalSince1970: Double(epoch)), prompt: "Make the cover",
                                    outputs: [], assistantReply: recovered ? nil : reply)
        let saved = try await store.importAIWork(receipt, projectName: nil)
        let original = saved[0]
        try store.convertToTask(original)
        let ledger = store.root.appendingPathComponent("AIWorkImported")
        try OriginalFileStorage.ensurePrivateDirectory(ledger)
        let marker = try AIWorkExportFolder.completionMarker(for: receipt, in: ledger)
        try (recovered || markdown ? Data([1]) : Data()).write(to: marker)
        let events: [Row] = [
            ["type": "task_started", "turn_id": "deliver", "started_at": epoch],
            ["type": "user_message", "message": "Make the cover", "kind": "plain"],
            ["type": "agent_message", "message": recovered ? "Working on it" : reply,
             "phase": recovered ? "commentary" : "final_answer"],
            ["type": "task_complete", "turn_id": "deliver", "started_at": epoch, "completed_at": epoch, "last_agent_message": reply]
        ]
        var bytes = try header(thread, workspace: path, time: epoch)
        for event in events { bytes.append(try line(["timestamp": date(epoch), "type":"event_msg", "payload":event])) }
        try bytes.write(to: day.appendingPathComponent("rollout-2026-11-20T08-00-00-" + thread + ".jsonl"))
        if recovered {
            store.failureInjector = { point in
                if point == .beforeMetadataSave { throw Failure(message: "Injected reference save failure") }
            }
        }
        try sync.connectProjectHistory(folder: history, workspace: path, threadIDs: [thread], destination: "Deliverables", since: nil)
        await sync.waitForSync()
        if recovered {
            try expect(sync.error != nil && store.captures.count == 1 && original.aiWork?.assistantReply == reply,
                       "An interrupted reference backfill must retain the enriched original")
            store.failureInjector = nil
            sync.syncNow()
            await sync.waitForSync()
        }
        try expect(original.isTask && original.aiWork?.assistantReply == reply && sync.error == nil,
                   "The saved task keeps its identity and gains the final reply")
        guard let reference = store.captures.first(where: { $0.aiWork?.operation == "referenced" }) else {
            throw Failure(message: "An existing exchange must pick up its newly supported output citation")
        }
        try expect(reference.aiWork?.path == "cover.pdf" && reference.projectName == "Deliverables"
            && CaptureFilter.files.includes(reference) && !CaptureFilter.text.includes(reference),
                   "The citation is a file result and belongs to the selected project")
        try expect(reference.aiWork?.snapshotSHA256 == nil && store.captures.count == 2,
                   "The old prompt stays available without inventing a historical PDF")
        try store.moveToTrash(reference)
        if let trashed = store.trashedCaptures.first(where: { $0.id == reference.id }) { _ = try store.permanentlyRemove(trashed) }
        try sync.connectProjectHistory(folder: history, workspace: path, threadIDs: nil, destination: "Deliverables", since: nil)
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 1 && store.currentCapture(id: reference.id) == nil,
                   "Rereading the original history never resurrects a permanently removed file reference")
    }

    private static func compareNativeWithExports(fixture: URL, base: URL) async throws {
        let workspace = fixture.appendingPathComponent("workspace")
        let exports = fixture.appendingPathComponent("receipts")
        let history = fixture.appendingPathComponent("isolated-codex/sessions")
        let store = try CaptureStore(root: base.appendingPathComponent("CompareArchive"))
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        var expected: [UUID: AIWorkMetadata] = [:]
        for name in try AIWorkExportFolder.entries(in: exports) {
            let receipt = try AIWorkExportFolder.receipt(named: name, in: exports)
            for output in receipt.outputs {
                let metadata = receipt.provenance(for: output)
                expected[metadata.captureID] = metadata
            }
        }
        try expect(expected.count == 3, "The real Codex fixture has three reported file versions.")
        try sync.connectHistory(folder: history, workspace: workspace, since: nil)
        await sync.waitForSync()
        try expect(Set(store.captures.map(\.id)) == Set(expected.keys), "Native output IDs must match Codex exports.")
        for item in store.captures {
            guard let actual = item.aiWork, let exported = expected[item.id] else { throw Failure(message: "Missing identity") }
            try expect(actual.matchesReceipt(exported), "Native and exported prompts, version digest and time should agree.")
        }
        try sync.connect(folder: exports, workspace: workspace, since: nil)
        await sync.waitForSync()
        sync.setPaused(true)
        sync.selectedProject = "Migration project"
        try sync.connectHistory(folder: history, workspace: workspace, since: nil)
        try expect(sync.connection?.paused == true && sync.selectedProject == "Migration project", "Keep migration choices.")
        sync.setPaused(false)
        await sync.waitForSync()
        try expect(store.captures.count == 3 && sync.error == nil, "Switching input sources must preserve exact versions once.")
        print("Verified native local history against both turns returned by the installed Codex CLI.")
    }
}
