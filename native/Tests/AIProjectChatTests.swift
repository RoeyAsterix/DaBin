import Foundation

/// Blocks only an isolated fixture's membership read so connection revocation
/// can be tested while discovery is in flight, without timing-dependent sleeps.
private final class ProjectChatMembershipGate: @unchecked Sendable {
    private let lock = NSLock()
    private let releaseSignal = DispatchSemaphore(value: 0)
    private var entered = false

    var hasEntered: Bool { lock.withLock { entered } }
    func wait() throws {
        lock.withLock { entered = true }
        guard releaseSignal.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
    }
    func release() { releaseSignal.signal() }
}

@main @MainActor struct AIProjectChatTests {
    typealias Row = [String: Any]
    struct Failure: Error { let message: String }
    private static var checks = 0

    static func expect(_ condition: Bool, _ message: String) throws {
        checks += 1
        guard condition else { throw Failure(message: message) }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DaBin-ProjectChats-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await selectionAndRead(in: root.appendingPathComponent("selected"))
        try await relocatedAndRevoked(in: root.appendingPathComponent("moved"))
        print("PASS: \(checks) project-chat discussion-only, selection, destination, visible-text, moved-workspace and revocation checks.")
    }

    private static func row(_ type: String, _ payload: Row, at epoch: Int = 1_780_000_000) throws -> Data {
        let timestamp = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(epoch)))
        var bytes = try JSONSerialization.data(withJSONObject: ["timestamp": timestamp, "type": type, "payload": payload])
        bytes.append(10)
        return bytes
    }

    private static func turn(_ id: String, prompt: String, workspace: String? = nil,
                             at epoch: Int = 1_780_000_000) throws -> Data {
        var bytes = try row("event_msg", ["type": "task_started", "turn_id": id, "started_at": epoch], at: epoch)
        if let workspace {
            bytes.append(try row("turn_context", ["turn_id": id, "cwd": workspace], at: epoch))
        }
        bytes.append(try row("event_msg", ["type": "user_message", "turn_id": id, "message": prompt, "kind": "plain"], at: epoch))
        bytes.append(try row("response_item", ["type": "reasoning", "text": "PRIVATE_REASONING_MUST_NOT_APPEAR"], at: epoch))
        bytes.append(try row("event_msg", ["type": "agent_message", "turn_id": id,
            "phase": "analysis", "message": "PRIVATE_ANALYSIS_MUST_NOT_APPEAR"], at: epoch))
        bytes.append(try row("event_msg", ["type": "agent_message", "turn_id": id,
            "phase": "final_answer", "message": "Visible reply to " + prompt], at: epoch))
        bytes.append(try row("event_msg", ["type": "task_complete", "turn_id": id,
            "started_at": epoch, "completed_at": epoch], at: epoch))
        return bytes
    }

    @discardableResult private static func session(in folder: URL, workspace: String, thread: String,
                                                   prompt: String, at epoch: Int = 1_780_000_000) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var bytes = try row("session_meta", ["id": thread, "cwd": workspace, "source": "cli", "cli_version": "0.153.4"], at: epoch)
        bytes.append(try turn(thread + "-turn", prompt: prompt, at: epoch))
        let file = folder.appendingPathComponent("rollout-" + thread + ".jsonl")
        try bytes.write(to: file)
        return file
    }

    private static func append(_ bytes: Data, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: bytes)
    }

    private static func selectionAndRead(in root: URL) async throws {
        let history = root.appendingPathComponent("history")
        // Catalog workspace identities retain the POSIX /private prefix even
        // when Foundation shortens fixture URLs and the source workspace is absent.
        let a = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("client-a").path)
        let b = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("client-b").path)
        let c = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("unrelated").path)
        let first = try session(in: history, workspace: a, thread: "selected-a", prompt: "Discuss the launch plan")
        _ = try session(in: history, workspace: a, thread: "excluded-a", prompt: "UNSELECTED_PRIVATE_CHAT")
        _ = try session(in: history, workspace: b, thread: "selected-b", prompt: "Discuss the delivery dates")
        _ = try session(in: history, workspace: c, thread: "foreign-c", prompt: "FOREIGN_PRIVATE_CHAT")
        let store = try CaptureStore(root: root.appendingPathComponent("archive"))
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        let future = Date(timeIntervalSince1970: 1_900_000_000)
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"], destination: "Client", since: future)
        sync.setPaused(true)
        try sync.connectProjectHistory(folder: history, workspace: b, threadIDs: ["selected-b"], destination: "Client", since: nil)
        let chats = try await sync.projectChats(destination: "Client")
        try expect(Set(chats.map(\.threadID)) == ["selected-a", "selected-b"], "Multiple workspaces may contribute only selected chats to one destination")
        try expect(sync.unavailableProjectChatCount(in: chats, destination: "Client") == 1,
                   "One missing explicitly selected log is reported without hiding readable chats")
        try expect(sync.unavailableProjectChatCount(in: [], destination: "Other") == 0,
                   "Missing selections from an unrelated project do not produce a warning")
        try expect(chats.allSatisfy { $0.source == "Codex" && $0.destination == "Client" }, "Chat rows carry their source and destination")
        try expect(store.captures.isEmpty, "Discussion-only discovery does not create file or prompt capture cards")
        let other = try await sync.projectChats(destination: "Other")
        try expect(other.isEmpty, "A different project cannot see this project's selected conversations")
        let all = try await sync.projectChats(destination: nil)
        try expect(Set(all.map(\.id)) == Set(chats.map(\.id)), "All-projects discovery returns the union of configured destinations")
        try expect(sync.unavailableProjectChatCount(in: all, destination: nil) == 1,
                   "All-projects discovery counts only known missing selections")
        guard let chosen = chats.first(where: { $0.threadID == "selected-a" }) else { throw Failure(message: "Missing selected discussion") }
        let futureMessages = try await sync.readProjectChat(chosen)
        try expect(futureMessages.isEmpty, "A project chat obeys its selected import start even when older source history exists")
        try expect(sync.projectChatDates(chosen)?.since == future && sync.projectChatDates(chosen)?.until == nil,
                   "The project chat exposes the saved absolute date bounds")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"], destination: "Client", since: nil)
        let messages = try await sync.readProjectChat(chosen)
        try expect(messages.map(\.text) == ["Discuss the launch plan", "Visible reply to Discuss the launch plan"],
                   "Changing the same selected thread to All dates restores its visible user and assistant context")
        try expect(sync.projectChatDates(chosen)?.period == .all, "All dates is reported for the current selection")
        try expect(sync.canReadProjectChat(chosen), "Paused imports still permit reading an explicitly connected conversation")
        _ = try session(in: history, workspace: a, thread: "new-a", prompt: "NEW_CHAT_NOT_SELECTED")
        try append(try turn("follow-up", prompt: "Refine the launch plan", at: 1_780_000_010), to: first)
        let updated = try await sync.projectChats(destination: "Client")
        try expect(Set(updated.map(\.threadID)) == ["selected-a", "selected-b"], "New chats do not silently expand an explicit selection")
        try expect(updated.first(where: { $0.threadID == chosen.threadID })?.id == chosen.id, "Appending a visible turn preserves the stable chat identity")
        let latest = try await sync.readProjectChat(chosen)
        try expect(latest.last?.text == "Visible reply to Refine the launch plan", "Reopening a selected chat reads its appended visible activity")
        try append(try turn("at-end", prompt: "Plan the next meeting", at: 1_780_000_020), to: first)
        let earliest = Date(timeIntervalSince1970: 1_780_000_000)
        let later = Date(timeIntervalSince1970: 1_780_000_010)
        let end = Date(timeIntervalSince1970: 1_780_000_020)
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"],
                                       destination: "Client", since: earliest, until: end)
        let bounded = try await sync.readProjectChat(chosen)
        try expect(bounded.map(\.text) == messages.map(\.text) + ["Refine the launch plan", "Visible reply to Refine the launch plan"],
                   "A bounded project chat includes its earliest exchange and later in-range exchange, excluding the end instant")
        try expect(sync.projectChatDates(chosen)?.since == earliest && sync.projectChatDates(chosen)?.until == end,
                   "A previously discovered chat resolves updated date bounds without a stale handle")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"],
                                       destination: "Client", since: later, until: end)
        let narrowed = try await sync.readProjectChat(chosen)
        try expect(narrowed.map(\.text) == ["Refine the launch plan", "Visible reply to Refine the launch plan"],
                   "Narrowing the start excludes earlier exchanges immediately")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"],
                                       destination: "Client", since: end, until: end.addingTimeInterval(1))
        let boundary = try await sync.readProjectChat(chosen)
        try expect(boundary.map(\.text) == ["Plan the next meeting", "Visible reply to Plan the next meeting"],
                   "An exchange exactly at the start is included when it becomes the next range")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"],
                                       destination: "Client", since: end.addingTimeInterval(1), until: end.addingTimeInterval(2))
        let emptyRange = try await sync.readProjectChat(chosen)
        try expect(emptyRange.isEmpty, "An empty date range never falls back to unrestricted chat history")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: ["selected-a", "missing-a"], destination: "Client", since: nil)
        let forged = AIProjectChat(source: "Codex", workspace: a, threadID: "excluded-a", title: "Excluded", updatedAt: .now, destination: "Client")
        try expect(!sync.canReadProjectChat(forged), "A known but unselected thread does not receive read access")
        try expect(sync.projectChatDates(forged) == nil, "Unselected chats cannot expose a connected scope's date metadata")
        do { _ = try await sync.readProjectChat(forged); throw Failure(message: "An unselected chat was read") }
        catch CaptureStoreError.invalidOriginal { checks += 1 }
        let wrongProject = AIProjectChat(source: chosen.source, workspace: chosen.workspace, threadID: chosen.threadID,
                                        title: chosen.title, updatedAt: chosen.updatedAt, destination: "Other")
        try expect(!sync.canReadProjectChat(wrongProject), "The same thread cannot be relabeled into an unrelated destination")
        try sync.connectProjectHistory(folder: history, workspace: a, threadIDs: [], destination: "Client", since: nil)
        try expect(!sync.canReadProjectChat(chosen), "Turning off a chat immediately revokes its existing row")
        do { _ = try await sync.readProjectChat(chosen); throw Failure(message: "A removed selection remained readable") }
        catch CaptureStoreError.invalidOriginal { checks += 1 }
        let remaining = try await sync.projectChats(destination: "Client")
        try expect(remaining.map(\.threadID) == ["selected-b"], "Stopping one workspace leaves the other selected scope intact")
        try expect(sync.unavailableProjectChatCount(in: remaining, destination: "Client") == 0,
                   "Stopping the unavailable selection removes its warning")
        sync.remapDestination(from: "Client", to: "Renamed")
        try expect(!sync.canReadProjectChat(chats.first(where: { $0.threadID == "selected-b" })!), "Project remapping invalidates old destination handles")
        let renamed = try await sync.projectChats(destination: "Renamed")
        try expect(renamed.count == 1 && renamed[0].destination == "Renamed", "The renamed project discovers its own chat")
        try sync.connectProjectHistory(folder: history, workspace: b, threadIDs: nil, destination: "Renamed", since: nil)
        try expect(sync.unavailableProjectChatCount(in: [], destination: "Renamed") == 0,
                   "All-current-and-future-chat mode makes no false claim about a missing explicit selection")
        sync.disconnect()
        try expect(!sync.canReadProjectChat(renamed[0]), "Disconnect immediately revokes chat access")
        try expect(sync.projectChatDates(renamed[0]) == nil, "Disconnect also revokes the chat's date-scope metadata")
        let disconnected = try await sync.projectChats(destination: nil)
        try expect(disconnected.isEmpty && store.captures.isEmpty, "Disconnected discovery is empty and leaves archive data unchanged")
    }

    private static func relocatedAndRevoked(in root: URL) async throws {
        let history = root.appendingPathComponent("history")
        let old = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("old-client").path)
        let moved = CodexSessionFolder.expandingSystemAlias(root.appendingPathComponent("moved-client").path)
        let thread = "moved-discussion"
        let file = try session(in: history, workspace: old, thread: thread, prompt: "OLD_CLIENT_PRIVATE_PROMPT")
        try append(try turn("moved-turn", prompt: "Plan this client launch", workspace: moved, at: 1_780_000_010), to: file)
        let store = try CaptureStore(root: root.appendingPathComponent("archive"))
        let sync = AIWorkSyncController(store: store, sessionMembership: CodexSessionMembership())
        defer { sync.disconnect() }
        try sync.connectProjectHistory(folder: history, workspace: moved, threadIDs: [thread], destination: "Moved", since: nil)
        sync.setPaused(true)
        let chats = try await sync.projectChats(destination: "Moved")
        try expect(chats.count == 1 && !chats[0].title.contains("OLD_CLIENT"), "Moved chat discovery does not reveal the previous workspace's title")
        let visible = try await sync.readProjectChat(chats[0])
        try expect(visible.map(\.text) == ["Plan this client launch", "Visible reply to Plan this client launch"],
                   "Moved chat reading includes only the matching workspace's visible turns")

        let gate = ProjectChatMembershipGate()
        defer { gate.release() }
        let membership = CodexSessionMembership(scan: { entry, folder in
            try gate.wait()
            return try CodexSessionFolder.additionalWorkspaces(of: entry, in: folder)
        })
        let delayed = AIWorkSyncController(store: store, sessionMembership: membership)
        defer { delayed.disconnect() }
        try delayed.connectProjectHistory(folder: history, workspace: moved, threadIDs: [thread], destination: "Moved", since: nil)
        delayed.setPaused(true)
        let pending = Task { try await delayed.projectChats(destination: "Moved") }
        let deadline = Date().addingTimeInterval(3)
        while !gate.hasEntered && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try expect(gate.hasEntered, "The isolated discovery reached its controlled membership read")
        delayed.disconnect()
        gate.release()
        do { _ = try await pending.value; throw Failure(message: "Disconnected discovery returned stale rows") }
        catch is CancellationError { checks += 1 }

        let dateGate = ProjectChatMembershipGate()
        defer { dateGate.release() }
        let datedMembership = CodexSessionMembership(scan: { entry, folder in
            try dateGate.wait()
            return try CodexSessionFolder.additionalWorkspaces(of: entry, in: folder)
        })
        let dated = AIWorkSyncController(store: store, sessionMembership: datedMembership)
        defer { dated.disconnect() }
        try dated.connectProjectHistory(folder: history, workspace: moved, threadIDs: [thread], destination: "Moved", since: nil)
        dated.setPaused(true)
        let oldDates = Task { try await dated.projectChats(destination: "Moved") }
        let dateDeadline = Date().addingTimeInterval(3)
        while !dateGate.hasEntered && Date() < dateDeadline { try await Task.sleep(for: .milliseconds(5)) }
        try expect(dateGate.hasEntered, "Date-narrowing fixture reached its controlled membership read")
        let narrowedStart = Date(timeIntervalSince1970: 1_780_000_011)
        let narrowedEnd = Date(timeIntervalSince1970: 1_780_000_020)
        try dated.connectProjectHistory(folder: history, workspace: moved, threadIDs: [thread], destination: "Moved",
                                        since: narrowedStart, until: narrowedEnd)
        dateGate.release()
        do { _ = try await oldDates.value; throw Failure(message: "Discovery returned a stale pre-narrowing result") }
        catch is CancellationError { checks += 1 }
        try expect(dated.projectChatDates(chats[0])?.since == narrowedStart && dated.projectChatDates(chats[0])?.until == narrowedEnd,
                   "The surviving selected chat reads its current narrowed dates after a generation change")
        let narrowedMessages = try await dated.readProjectChat(chats[0])
        try expect(narrowedMessages.isEmpty, "The next read applies narrowed dates and cannot return the prior full-history text")
    }
}
