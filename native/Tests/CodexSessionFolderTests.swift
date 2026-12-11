import Darwin
import Foundation

@main
struct CodexSessionFolderTests {
    struct Failure: Error, CustomStringConvertible { let description: String }

    private static func expect(_ condition: Bool, _ description: String) throws {
        if !condition { throw Failure(description: description) }
    }

    private static func expectReadFailure(_ entry: CodexSessionFolder.Entry, in root: URL) async throws {
        do {
            try await CodexSessionFolder.read(entry, in: root, workspace: "/fictional-workspace", since: nil) { _ in }
        } catch {
            return
        }
        throw Failure(description: "Traversal must reject a replaced file or directory: " + entry.relativePath)
    }

    static func checkCatalog(in root: URL) async throws {
        typealias Row = [String: Any]
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        func write(_ name: String, _ rows: [Row], modified: Int) throws {
            let url = root.appendingPathComponent("rollout-" + name + ".jsonl")
            var bytes = Data()
            for row in rows { bytes.append(try JSONSerialization.data(withJSONObject: row)); bytes.append(10) }
            try bytes.write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(modified))], ofItemAtPath: url.path)
        }
        func metadata(_ id: String, workspace: String, extra: Row = [:]) -> Row {
            ["type": "session_meta", "payload": ["id": id, "cwd": workspace, "source": "vscode"]
                .merging(extra) { _, new in new }]
        }
        func event(_ kind: String, _ payload: Row) -> Row {
            ["type": "event_msg", "payload": ["type": kind].merging(payload) { _, new in new }]
        }
        let one = "/example/one/Atlas", two = "/example/two/Atlas"
        let oldTurn = [event("task_started", ["turn_id": "t"]),
                       event("user_message", ["message": "Initial   design\nreview"]),
                       event("task_complete", ["turn_id": "t"])]
        let deliverable = [event("task_started", ["turn_id": "cover", "started_at": 1_750_100_000]),
                          event("user_message", ["message": "Make the cover"]),
                          event("patch_apply_end", ["turn_id": "cover", "success": true, "status": "completed",
                                "changes": ["cover.svg": ["type": "add", "content": "<svg/>"]]]),
                          event("task_complete", ["turn_id": "cover", "last_agent_message": "The cover is ready"])]
        try write("old", [metadata("same", workspace: one)] + oldTurn + deliverable, modified: 100)
        let secondDeliverable = [event("task_started", ["turn_id": "page", "started_at": 1_750_100_500]),
                                 event("user_message", ["message": "Export the brochure"]),
                                 event("patch_apply_end", ["turn_id": "page", "success": true, "status": "completed",
                                       "changes": ["brochure.pdf": ["type": "add", "content": "fixture"]]]),
                                 event("task_complete", ["turn_id": "page", "last_agent_message": "Exported"])]
        try write("copy", [metadata("same", workspace: one)] + oldTurn + secondDeliverable, modified: 300)
        try write("other", [metadata("other", workspace: two, extra: ["history_mode": "paginated"]),
              event("task_started", ["turn_id": "t"]),
              event("item_completed", ["thread_id": "foreign", "turn_id": "t", "item": [
                "type": "UserMessage", "content": [["type": "text", "text": "private parent"]]]]),
              event("item_completed", ["thread_id": "other", "turn_id": "t", "item": [
                "type": "UserMessage", "content": [["type": "text", "text": "Public prompt"]]]]),
              event("turn_complete", ["turn_id": "t"])], modified: 200)
        try write("named", [metadata("named", workspace: one),
              event("session_configured", ["thread_id": "named", "thread_name": "Review assets"])], modified: 400)
        try write("child", [metadata("subagent", workspace: one, extra: ["source": ["subagent": "review"]])] + oldTurn,
                  modified: 600)
        try write("child2", [metadata("subagent2", workspace: one, extra: ["parent_thread_id": "same"])] + oldTurn,
                  modified: 601)
        try write("agent-classified", [metadata("internal", workspace: one, extra: ["thread_source": "subagent"])] + oldTurn,
                  modified: 602)
        try write("guardian", [metadata("review", workspace: one, extra: ["thread_source": "guardian_review"])] + oldTurn,
                  modified: 603)
        try write("invalid", [["type": "turn_context", "payload": ["cwd": one]]], modified: 700)
        try Data(#"{"type":"session_meta""#.utf8).write(to: root.appendingPathComponent("rollout-incomplete.jsonl"))
        let catalog = try await CodexProjectCatalog.discover(in: root)
        try expect(catalog.projects.map(\.workspace) == [one, two] && catalog.projects.map(\.name) == ["Atlas","Atlas"],
                   "Workspace paths disambiguate same-named projects; sort by most recent chat")
        try expect(catalog.projects[0].chats.map(\.id) == ["named", "same"] &&
                   catalog.projects[0].chats.map(\.title) == ["Review assets", "Initial design review"] &&
                   catalog.projects[0].chats[1].updatedAt == Date(timeIntervalSince1970: 300),
                   "Deduplicate resumed chats, skip children, preserve recent source activity and useful titles")
        try expect(catalog.projects[1].chats.map(\.title) == ["Public prompt"] && catalog.unreadableFiles == 2,
                   "Malformed files leave healthy chats available and foreign user items cannot supply labels")
        let entries = try CodexSessionFolder.entries(in: root, since: nil)
        guard let named = entries.first(where: { $0.relativePath == "rollout-named.jsonl" }) else {
            throw Failure(description: "Missing routing fixture")
        }
        try expect(try CodexSessionFolder.workspace(of: named, in: root) == one,
                   "One verified header routes a file without streaming its conversation")
        let cache = root.appendingPathComponent("picker-cache")
        let inventoryEntries = catalog.rollouts.filter { $0.threadID == "same" }.map(\.entry)
        let inventory = try await CodexChatInventory.read(thread: "same", workspace: one, in: root,
                                                         entries: inventoryEntries, cache: cache)
        let total = inventory.counts(since: nil, types: nil)
        let filtered = inventory.counts(since: nil, types: [.png])
        let recent = inventory.counts(since: Date(timeIntervalSince1970: 1_750_100_250), types: [.pdf])
        try expect(total.total == 2 && total.matching == 2 && filtered.inDateRange == 2 && filtered.matching == 0
                   && recent.inDateRange == 1 && recent.matching == 1,
                   "The preview groups complete deliveries, combines duplicate rollouts and evaluates date/type choices independently")
        let cached = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
        guard cached.count == 1 else { throw Failure(description: "Missing cached chat summary") }
        let cacheText = try String(contentsOf: cached[0], encoding: .utf8)
        try expect(!cacheText.contains("cover.svg") && !cacheText.contains("Make the cover") && !cacheText.contains(one),
                   "The persistent preview cache omits paths, titles and prompt content")
        let replay = try await CodexChatInventory.read(thread: "same", workspace: one, in: root,
                                                      entries: inventoryEntries, cache: cache)
        try expect(replay.counts(since: nil, types: [.pdf]).matching == 1, "Cached counts respect the current file filter")
        let unrelated = try await CodexChatInventory.read(thread: "same", workspace: two, in: root,
                                                         entries: inventoryEntries, cache: cache)
        try expect(unrelated.files.isEmpty, "Other workspace turns stay out of this project's summary")
        let namedEntries = catalog.rollouts.filter { $0.threadID == "named" }.map(\.entry)
        let empty = try await CodexChatInventory.read(thread: "named", workspace: one, in: root, entries: namedEntries, cache: cache)
        try expect(empty.files.isEmpty && empty.counts(since: nil, types: []).description == "No deliverables found",
                   "A checked chat with no deliverables is distinct from a filtered chat")

        let laterRevision = [event("task_started", ["turn_id": "revise", "started_at": 1_750_100_800]),
                             event("user_message", ["message": "Revise the cover"]),
                             event("patch_apply_end", ["turn_id": "revise", "success": true, "status": "completed",
                                   "changes": ["cover.svg": ["type": "add", "content": "<svg/>"]]]),
                             event("task_complete", ["turn_id": "revise"])]
        try write("copy", [metadata("same", workspace: one)] + deliverable + laterRevision, modified: 400)
        let updatedEntries = try CodexSessionFolder.entries(in: root, since: nil)
            .filter { $0.relativePath == "rollout-old.jsonl" || $0.relativePath == "rollout-copy.jsonl" }
        let revised = try await CodexChatInventory.read(thread: "same", workspace: one, in: root,
                                                       entries: updatedEntries, cache: cache)
        try expect(revised.counts(since: nil, types: nil).matching == 1 && revised.counts(since: nil, types: [.pdf]).matching == 0,
                   "Replacing a cached rollout updates its counts and merges duplicate paths across copies")
        let firstDate = Date(timeIntervalSince1970: 1_750_100_000)
        let laterDate = Date(timeIntervalSince1970: 1_750_100_800)
        try expect(revised.counts(since: firstDate, until: firstDate.addingTimeInterval(1), types: [.svg]).matching == 1
                   && revised.counts(since: firstDate.addingTimeInterval(1), until: laterDate, types: nil).matching == 0
                   && revised.counts(since: laterDate, until: nil, types: nil).matching == 1,
                   "A grouped path counts once when any revision falls in the selected window; gaps have no matching cards")

        try expect(CodexCacheDigest.filename(["a", "b"]) == "59b271ae1bbcb1d31d41929817f4b16fb439eb4f31520b5ad1d5ce98920a7138",
                   "Existing private cache names retain NUL field separation and lowercase SHA-256")
        try fm.removeItem(at: root.appendingPathComponent("rollout-old.jsonl"))
        var accessDenied = false
        do {
            _ = try await CodexChatInventory.read(thread: "same", workspace: one, in: root,
                                                  entries: updatedEntries, cache: cache)
        } catch { accessDenied = true }
        try expect(accessDenied, "A removed source cannot return a previously cached inventory")

        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await CodexProjectCatalog.discover(in: root); return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        try expect(cancelled, "The picker can cancel discovery")
    }

    private static func checkFolderPermissions(in fixtures: URL) throws {
        let fm = FileManager.default
        let account = fixtures.appendingPathComponent("account", isDirectory: true)
        let codex = account.appendingPathComponent(".codex", isDirectory: true)
        let sessions = codex.appendingPathComponent("sessions", isDirectory: true)
        let day = sessions.appendingPathComponent("2026/11/22", isDirectory: true)
        try fm.createDirectory(at: day, withIntermediateDirectories: true)
        try Data().write(to: day.appendingPathComponent("rollout-synthetic.jsonl"))
        let path = try AIWorkExportFolder.workspacePath(sessions)
        func check(_ selection: URL, expected: String) throws {
            let picked = try CodexSessionFolder.resolveSelection(selection)
            let grant = picked.startAccessingSecurityScopedResource()
            defer { if grant { picked.stopAccessingSecurityScopedResource() } }
            let pickedPath = try AIWorkExportFolder.workspacePath(picked)
            try expect(grant && pickedPath == expected,
                       "The resolved sessions URL can activate independently of the original picker URL")
            _ = try CodexSessionFolder.entries(in: picked, since: nil)
        }
        for choice in [account, codex, sessions] { try check(choice, expected: path) }
        let afterMove = CodexSessionFolder.defaultLocation(configuredHome: fixtures.appendingPathComponent("removed").path,
                                                           userHome: account)
        try expect(try afterMove.map(AIWorkExportFolder.workspacePath) == path,
                   "A configured location known to be missing does not hide a working default")
        let link = account.appendingPathComponent("My Codex")
        try fm.createSymbolicLink(at: link, withDestinationURL: codex)
        let configured = CodexSessionFolder.defaultLocation(configuredHome: "~/My Codex", userHome: account)
        try expect(try configured.map(AIWorkExportFolder.workspacePath) == path,
                   "A configured tilde path through a linked home resolves once to the real sessions directory")
        for wrong in [day, day.deletingLastPathComponent(), day.deletingLastPathComponent().deletingLastPathComponent()] {
            do { _ = try CodexSessionFolder.resolveSelection(wrong); throw Failure(description: "A date folder cannot authorize the entire history") }
            catch CaptureStoreError.invalidOriginal(let message) {
                try expect(message.contains("sessions"), "A date-folder error identifies the correct parent")
            }
        }
        let custom = fixtures.appendingPathComponent("renamed")
        try fm.createDirectory(at: custom.appendingPathComponent("2026"), withIntermediateDirectories: true)
        do { _ = try CodexSessionFolder.resolveSelection(custom); throw Failure(description: "An arbitrary directory must not look like a Codex project") }
        catch CaptureStoreError.invalidOriginal { }
        try expect(try CodexSessionFolder.resolveSelection(custom, retainingExistingGrant: true) == custom,
                   "A prior named source can remain empty when its saved grant restores")
        try Data().write(to: custom.appendingPathComponent("rollout-record.jsonl"))
        try check(custom, expected: try AIWorkExportFolder.workspacePath(custom))
        let unsafe = fixtures.appendingPathComponent("unsafe-home")
        try fm.createDirectory(at: unsafe, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: unsafe.appendingPathComponent("sessions"), withDestinationURL: sessions)
        do { _ = try CodexSessionFolder.resolveSelection(unsafe); throw Failure(description: "A parent must not authorize a linked child outside its scope") }
        catch CaptureStoreError.invalidOriginal { }
        try expect(CodexSessionFolder.expandingSystemAlias("/var/old/project") == "/private/var/old/project" &&
                   CodexSessionFolder.expandingSystemAlias("/tmp/work") == "/private/tmp/work" &&
                   CodexSessionFolder.expandingSystemAlias("/variant/work") == "/variant/work",
                   "Offline macOS workspace aliases match the canonical paths saved while they existed")
    }

    private final class HeaderReads: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        func record() { lock.withLock { calls += 1 } }
        var count: Int { lock.withLock { calls } }
    }

    private static func checkHeaderReuse(in directory: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        func write(_ id: String, _ title: String) throws {
            let header: [String: Any] = ["type": "session_meta", "payload": ["id": id, "cwd": "/synthetic/project",
                                                                             "source": "cli", "thread_name": title]]
            var line = try JSONSerialization.data(withJSONObject: header)
            line.append(10)
            try line.write(to: directory.appendingPathComponent("rollout-" + id + ".jsonl"), options: .atomic)
        }
        let reads = HeaderReads()
        let headers = CodexCatalogHeaders { entry, folder in
            reads.record()
            return try CodexSessionFolder.projectChat(entry, in: folder)
        }
        func titles() async throws -> Set<String> {
            let result = try await CodexProjectCatalog.discover(in: directory, headers: headers)
            return Set(result.projects.flatMap(\.chats).map(\.title))
        }
        try write("alpha", "Alpha"); try write("beta", "Beta")
        try expect(try await titles() == ["Alpha", "Beta"] && reads.count == 2, "Warm the picker cache from real headers")
        try expect(try await titles() == ["Alpha", "Beta"] && reads.count == 2, "Unchanged entries do not reread headers")
        try write("alpha", "Amended alpha"); try write("gamma", "Gamma")
        try expect(try await titles() == ["Amended alpha", "Beta", "Gamma"] && reads.count == 4,
                   "Only changed and new entries incur a header read")
        try fm.removeItem(at: directory.appendingPathComponent("rollout-beta.jsonl"))
        try expect(try await titles() == ["Amended alpha", "Gamma"] && reads.count == 4, "Removed entries disappear immediately")
        try fm.removeItem(at: directory)
        do { _ = try await titles(); throw Failure(description: "A missing or inaccessible root must never return old chat titles") }
        catch is POSIXError { }
    }

    static func checkSelectedChatWithDamagedHistory(in root: URL) async throws {
        typealias Row = [String: Any]
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = "/fictional/selected-chat"
        func encoded(_ rows: [Row]) throws -> Data {
            var data = Data()
            for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
            return data
        }
        func session(_ thread: String, prompt: String) throws -> Data {
            try encoded([
                ["type": "session_meta", "payload": ["id": thread, "cwd": workspace, "source": "cli"]],
                ["type": "event_msg", "payload": ["type": "task_started", "turn_id": "turn", "started_at": 1_780_000_000]],
                ["type": "event_msg", "payload": ["type": "user_message", "turn_id": "turn", "message": prompt]],
                ["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "turn"]]
            ])
        }
        let broken = root.appendingPathComponent("rollout-000-unreadable.jsonl.zst")
        try Data([0x28, 0xb5]).write(to: broken)
        let decoder = try CodexZstdInput(file: FileHandle(forReadingFrom: broken))
        defer { try? decoder.close() }
        do {
            _ = try decoder.read(upToCount: 64)
            throw Failure(description: "The isolated damaged header must reproduce a decoder error")
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadCorruptFileError { }

        let healthy = root.appendingPathComponent("rollout-healthy.jsonl")
        try session("healthy", prompt: "Visible selected conversation").write(to: healthy)
        try session("other", prompt: "UNRELATED_PRIVATE_CONVERSATION").write(to: root.appendingPathComponent("rollout-other.jsonl"))
        let messages = try await CodexSessionFolder.visibleMessages(in: root, workspace: workspace, threadID: "healthy", since: nil)
        try expect(messages.map(\.text) == ["Visible selected conversation"],
                   "A damaged unrelated compressed header does not hide a healthy selected chat or expose other threads")
        do {
            _ = try await CodexSessionFolder.visibleMessages(in: root, workspace: workspace, threadID: "unreadable", since: nil)
            throw Failure(description: "A selected chat with no readable identity must report unavailable")
        } catch CaptureStoreError.invalidOriginal { }

        var damagedBody = try session("damaged-body", prompt: "Readable prefix must not become a partial success")
        damagedBody.append(contentsOf: "unreadable-record\n".utf8)
        try damagedBody.write(to: root.appendingPathComponent("rollout-damaged-body.jsonl"))
        do {
            _ = try await CodexSessionFolder.visibleMessages(in: root, workspace: workspace, threadID: "damaged-body", since: nil)
            throw Failure(description: "An identified selected chat with damaged content must fail explicitly")
        } catch CaptureStoreError.invalidOriginal { }
        let after = try await CodexSessionFolder.visibleMessages(in: root, workspace: workspace, threadID: "healthy", since: nil)
        try expect(after.map(\.text) == messages.map(\.text), "An unrelated damaged body is never parsed for the selected chat")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await CodexSessionFolder.visibleMessages(in: root, workspace: workspace, threadID: "healthy", since: nil)
        }
        do { try await cancelled.value; throw Failure(description: "Cancelled conversation discovery must not continue") }
        catch is CancellationError { }
    }

    static func checkExchangeInventory(in root: URL) async throws {
        typealias Row = [String: Any]
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = "/fictional/exchange-dates", other = "/fictional/other-project"
        func header(_ thread: String = "chosen-chat", workspace path: String? = nil, extra: Row = [:]) -> Row {
            let metadata: Row = ["id": thread, "cwd": path ?? workspace, "source": "cli"]
            return ["type": "session_meta", "payload": metadata.merging(extra) { _, new in new }]
        }
        func event(_ type: String, _ fields: Row) -> Row {
            ["type": "event_msg", "payload": ["type": type].merging(fields) { _, new in new }]
        }
        func turn(_ id: String, at time: Int?, fields: Row = [:], file: Bool = false,
                  context: String? = nil, completion: String? = "task_complete") -> [Row] {
            var start: Row = ["turn_id": id]
            if let time { start["started_at"] = time }
            var rows = [event("task_started", start)]
            if let context { rows.append(["type": "turn_context", "payload": ["turn_id": id, "cwd": context]]) }
            let prompt: Row = ["turn_id": id, "message": "PRIVATE_TEST_PROMPT_" + id]
            rows.append(event("user_message", prompt.merging(fields) { _, new in new }))
            if file {
                rows.append(event("patch_apply_end", ["turn_id": id, "success": true, "status": "completed",
                    "changes": ["private-output.md": ["type": "add", "content": "fixture bytes"]]]))
            }
            if let completion { rows.append(event(completion, ["turn_id": id])) }
            return rows
        }
        func write(_ name: String, _ rows: [Row]) throws {
            var data = Data()
            for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
            let path = root.appendingPathComponent("rollout-" + name + ".jsonl")
            try data.write(to: path)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_900_000_000)], ofItemAtPath: path.path)
        }
        let discussion = turn("discussion", at: 100)
        let delivery = turn("delivery", at: 200, file: true)
        let tied = turn("another-at-same-time", at: 200)
        try write("first", [header()] + discussion + delivery + tied
            + turn("internal", at: 300, fields: ["delivery": "async"])
            + turn("moderated", at: 400, fields: ["moderation": ["moderated": true]])
            + turn("aborted", at: 500, completion: "task_aborted")
            + turn("undated", at: nil)
            + turn("unfinished", at: 600, completion: nil))
        try write("copied", [header()] + discussion + delivery)
        try write("foreign-thread", [header("other-chat")] + turn("foreign", at: 150))
        try write("subagent", [header("child", extra: ["source": ["subagent": "review"]])] + turn("child", at: 150))
        try write("moved", [header(workspace: other)] + turn("other-project", at: 150)
            + turn("moved-discussion", at: 800, context: workspace))
        let entries = try CodexSessionFolder.entries(in: root, since: nil)
        let cache = root.appendingPathComponent("cache")
        let inventory = try await CodexChatInventory.read(thread: "chosen-chat", workspace: workspace,
                                                          in: root, entries: entries, cache: cache)
        let all = inventory.exchangeCounts(since: nil)
        try expect(all.total == 4 && all.matching == 4,
                   "Completed discussion-only turns count, duplicate rollouts deduplicate by turn ID, and distinct tied turns remain separate")
        let first = Date(timeIntervalSince1970: 100), tiedDate = Date(timeIntervalSince1970: 200)
        let last = Date(timeIntervalSince1970: 800)
        try expect(inventory.exchangeCounts(since: first, until: tiedDate).matching == 1
                   && inventory.exchangeCounts(since: tiedDate, until: tiedDate.addingTimeInterval(1)).matching == 2
                   && inventory.exchangeCounts(since: tiedDate.addingTimeInterval(1), until: last).matching == 0
                   && inventory.exchangeCounts(since: last).matching == 1,
                   "Exchange windows use source dates with inclusive start and exclusive end, independently of filesystem modification times")
        try expect(inventory.files.count == 1 && inventory.counts(since: nil, types: [.png]).matching == 0
                   && inventory.exchangeCounts(since: first, until: tiedDate).matching == 1,
                   "File type filters cannot hide a matching discussion-only exchange")
        let cached = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
        guard cached.count == 1 else { throw Failure(description: "Expected one private exchange inventory cache") }
        let cacheText = try String(contentsOf: cached[0], encoding: .utf8)
        try expect(!cacheText.contains("PRIVATE_TEST_PROMPT") && !cacheText.contains("chosen-chat")
                   && !cacheText.contains("discussion") && !cacheText.contains("private-output.md") && !cacheText.contains(workspace),
                   "Persistent exchange summaries contain only source dates and file types, without prompts or source identifiers")
        let warm = try await CodexChatInventory.read(thread: "chosen-chat", workspace: workspace, in: root, entries: entries, cache: cache)
        try expect(warm.exchangeCounts(since: tiedDate, until: tiedDate.addingTimeInterval(1)).matching == 2,
                   "A warm cache preserves exact exchange counts when the date range changes")
        guard var stale = try JSONSerialization.jsonObject(with: Data(contentsOf: cached[0])) as? Row,
              var staleInventory = stale["inventory"] as? Row else { throw Failure(description: "Expected versioned cache JSON") }
        stale["schemaVersion"] = 3
        staleInventory["exchangeDates"] = []
        stale["inventory"] = staleInventory
        try JSONSerialization.data(withJSONObject: stale).write(to: cached[0], options: .atomic)
        let rebuilt = try await CodexChatInventory.read(thread: "chosen-chat", workspace: workspace, in: root, entries: entries, cache: cache)
        try expect(rebuilt.exchangeCounts(since: nil).total == 4,
                   "An older inventory schema cannot silently report no exchanges even when source fingerprints match")
        try write("conflicting", [header()] + turn("discussion", at: 101))
        do {
            let changed = try CodexSessionFolder.entries(in: root, since: nil)
            _ = try await CodexChatInventory.read(thread: "chosen-chat", workspace: workspace, in: root, entries: changed, cache: cache)
            throw Failure(description: "Conflicting dates for the same exchange must not silently choose one")
        } catch CaptureStoreError.invalidOriginal { }
    }

    @MainActor
    private static func checkRecentChatReview(in root: URL) async throws {
        guard case .seconds(15) = CodexHistoryObservation.catchUpInterval(watching: false, importsSelected: false),
              case .seconds(60) = CodexHistoryObservation.catchUpInterval(watching: true, importsSelected: false),
              case .seconds(5) = CodexHistoryObservation.catchUpInterval(watching: false, importsSelected: true) else {
            throw Failure(description: "Recent chats catch up even without native events or active imports")
        }
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let now = Date()
        let first = "/test/one/Atlas", second = "/test/two/Atlas", mapped = "/test/Design"
        func write(_ id: String, workspace: String, date: Date) throws {
            let url = root.appendingPathComponent("rollout-\(id).jsonl")
            let row = #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"\#(workspace)","source":"cli"}}"#
            try (row + "\n").write(to: url, atomically: true, encoding: .utf8)
            try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        try write("old", workspace: mapped, date: now.addingTimeInterval(-31 * 86_400))
        try write("first", workspace: first, date: now.addingTimeInterval(-10))
        try write("second", workspace: second, date: now.addingTimeInterval(-30))
        try write("saved", workspace: mapped, date: now.addingTimeInterval(-20))
        let connection = AIWorkSyncController.Connection(bookmark: nil, workspace: mapped, since: nil, paused: false,
            source: .codexSessions, projects: [.init(workspace: mapped, threadIDs: ["saved"], destination: "Client work", since: nil)])
        let index = CodexRecentChatIndex(interval: .zero)
        var authorized = true
        func refresh() { index.refresh(folder: root) { authorized } }
        func wait(until condition: @escaping () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try expect(condition(), "Read-only recent chat index did not settle")
        }
        refresh()
        try await wait { index.catalog != nil }
        guard let initial = index.catalog else { throw Failure(description: "Missing initial chat catalog") }
        let initialChoices = CodexChatReview.choices(in: initial, connection: connection, projects: ["Atlas", "Client work"], now: now)
        try expect(initialChoices.map(\.chat.id) == ["first", "second"]
                   && initialChoices.allSatisfy { $0.destination == nil },
                   "Discovery excludes older and already selected chats and leaves duplicate source names unmapped")
        try write("new", workspace: mapped, date: now)
        refresh()
        try await wait { index.catalog?.projects.contains { $0.chats.contains { $0.id == "new" } } == true }
        guard let updated = index.catalog else { throw Failure(description: "Missing updated chat catalog") }
        let pending = CodexChatReview.choices(in: updated, connection: connection, projects: ["Atlas", "Client work"], now: now)
        try expect(pending.first?.chat.id == "new" && pending.first?.destination == "Client work",
                   "A new chat appears first and inherits its existing project mapping")
        try write("watched", workspace: mapped, date: now)
        refresh()
        authorized = false
        try await wait { index.catalog == nil }
        try expect(index.catalog == nil, "Revoking source authorization erases the prepared chat list")
    }

    @MainActor
    private static func checkSuggestedFolderConsent(in base: URL) async throws {
        let detected = base.appendingPathComponent("detected/sessions")
        let alternate = base.appendingPathComponent("alternate/sessions")
        let unexpected = base.appendingPathComponent("unselected/sessions")
        var hints: [URL?] = []
        var resolved: [URL] = []
        var selection: URL?
        let picker = CodexHistoryPicker(present: { hint, _ in
            hints.append(hint)
            return selection
        }, resolve: { chosen in
            resolved.append(chosen)
            return chosen
        })
        let cancelled = try await picker.choose(suggested: detected, purpose: .connect)
        try expect(cancelled == nil && hints == [detected] && resolved.isEmpty,
                   "Cancelling a detected tool's picker never resolves or opens its history")
        selection = alternate
        let accepted = try await picker.choose(suggested: detected, purpose: .connect)
        try expect(accepted == alternate && resolved == [alternate],
                   "A changed selection authorizes only the chosen folder, never the suggestion")
        let request = CodexImportPresentation(folder: alternate, workspace: nil, freshGrant: true,
                                               returnsToPreviousView: false, chooseFolder: { _ in nil })
        try expect(request.hasFreshGrant(for: alternate, reselectedPath: nil) &&
                   !request.hasFreshGrant(for: detected, reselectedPath: nil),
                   "The initial picker grant is tied to the selected history")
        try expect(request.hasFreshGrant(for: detected, reselectedPath: detected.standardizedFileURL.path) &&
                   !request.hasFreshGrant(for: unexpected, reselectedPath: detected.standardizedFileURL.path),
                   "An explicit folder change grants only that additional folder")
    }

    static func main() async throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("DaBin-codex-folder-" + UUID().uuidString)
        let root = base.appendingPathComponent("sessions")
        let outside = base.appendingPathComponent("elsewhere")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        try await checkSuggestedFolderConsent(in: base)
        try await checkRecentChatReview(in: base.appendingPathComponent("recent"))
        try checkFolderPermissions(in: base.appendingPathComponent("location"))
        try await checkHeaderReuse(in: base.appendingPathComponent("header-cache"))
        try await checkCatalog(in: base.appendingPathComponent("catalog"))
        try await checkSelectedChatWithDamagedHistory(in: base.appendingPathComponent("damaged-history"))
        try await checkExchangeInventory(in: base.appendingPathComponent("exchange-inventory"))
        let year = "2024/02/29"
        let name = "rollout-2024-02-29T09-00-00-ffcc7ad5-29d6-43c2-ba54-0bd5b3757076.jsonl"
        let testDay = root.appendingPathComponent(year)
        let dayFile = testDay.appendingPathComponent(name)
        let flat = root.appendingPathComponent(name)
        let compressedDay = dayFile.appendingPathExtension("zst")
        let compressedFlat = flat.appendingPathExtension("zst")
        for path in [year, "2023/02/29", "2024/13/01", "2024/04/31", "0000/01/01", "2024/2/09",
                     "extra/11/19", "2024/02/29/sub"] {
            let date = root.appendingPathComponent(path)
            try files.createDirectory(at: date, withIntermediateDirectories: true)
            try Data().write(to: date.appendingPathComponent(name))
        }
        try Data().write(to: flat)
        try Data().write(to: root.appendingPathComponent("unrelated.jsonl"))
        try Data().write(to: root.appendingPathComponent("rollout-.jsonl"))
        let emptyZstdFrame = Data([0x28, 0xb5, 0x2f, 0xfd, 0x20, 0x00, 0x01, 0x00, 0x00])
        for file in [compressedDay, compressedFlat, root.appendingPathComponent("2023/02/29/" + name + ".zst")] {
            try emptyZstdFrame.write(to: file)
        }
        try Data().write(to: root.appendingPathComponent("rollout-.jsonl.zst"))
        try Data().write(to: root.appendingPathComponent(name + ".zst.backup"))
        try Data().write(to: root.appendingPathComponent("2024/" + name))
        try Data().write(to: root.appendingPathComponent("2024/02/" + name))
        try files.createSymbolicLink(at: root.appendingPathComponent("2025"), withDestinationURL: outside)
        try files.createSymbolicLink(at: testDay.appendingPathComponent("rollout-symlink.jsonl"), withDestinationURL: flat)
        try files.createSymbolicLink(at: testDay.appendingPathComponent("rollout-symlink.jsonl.zst"), withDestinationURL: compressedFlat)
        let fifo = testDay.appendingPathComponent("rollout-pipe.jsonl")
        try expect(mkfifo(fifo.path, 0o600) == 0, "Could not prepare a named pipe")

        let initial = try CodexSessionFolder.entries(in: root, since: nil)
        let relativeDay = year + "/" + name
        try expect(initial.map(\.relativePath) == [relativeDay, relativeDay + ".zst", name, name + ".zst"]
                   && initial.filter(\.isCompressed).count == 2,
                   "Discover plain and compressed regular rollouts only at the root or a valid Gregorian day")
        guard let scheduled = initial.first else { throw Failure(description: "Missing day fixture") }

        let cutoff = Date().addingTimeInterval(-300)
        for file in [flat, compressedFlat, compressedDay] {
            try files.setAttributes([.modificationDate: cutoff.addingTimeInterval(-300)], ofItemAtPath: file.path)
        }
        let recent = try CodexSessionFolder.entries(in: root, since: cutoff)
        try expect(recent.map(\.relativePath) == [relativeDay], "Old calendar buckets must include recently resumed chats")

        let meta: [String: Any] = ["id": "ffcc7ad5-29d6-43c2-ba54-0bd5b3757076", "cwd": "/fictional-workspace",
                                   "source": "cli", "originator": "codex", "cli_version": "0.153.4", "timestamp": "2024-02-29T09:00:00Z"]
        let id = "07023cfb-5e25-4142-afee-0c86f9054fec"
        let payloads: [[String: Any]] = [
            ["type": "task_started", "turn_id": id, "started_at": 1_709_197_200],
            ["type": "user_message", "message": "Revise the proposal", "kind": "plain"],
            ["type": "task_complete", "turn_id": id, "started_at": 1_709_197_200, "completed_at": 1_709_197_250]
        ]
        let records: [[String: Any]] = [["timestamp": "2024-02-29T09:00:00Z", "type": "session_meta", "payload": meta]]
            + payloads.map { ["timestamp": "2024-02-29T09:01:00Z", "type": "event_msg", "payload": $0] }
        let writer = try FileHandle(forWritingTo: dayFile)
        for record in records {
            var data = try JSONSerialization.data(withJSONObject: record)
            data.append(10)
            try writer.write(contentsOf: data)
        }
        try writer.close()
        var prompts: [String] = []
        let checkpoint = try await CodexSessionFolder.read(scheduled, in: root, workspace: "/fictional-workspace", since: nil) {
            prompts.append($0.prompt)
        }
        try expect(prompts == ["Revise the proposal"], "A normal append after listing must reach the parser")
        let appended = try CodexSessionFolder.entries(in: root, since: nil)
        guard let first = appended.first else { throw Failure(description: "Lost appended session") }
        try expect(first != scheduled && first.canResume(after: scheduled) && !first.canResume(after: first),
                   "Only a growing file on the same identity can resume a checkpoint")
        try expect(checkpoint != nil, "A completed turn must checkpoint its verified boundary")

        let secondID = "b1cf15e3-4970-47ab-a894-d4b34051a868"
        let second = try FileHandle(forWritingTo: dayFile)
        try second.seekToEnd()
        for var payload in payloads {
            if payload["turn_id"] != nil { payload["turn_id"] = secondID }
            if payload["message"] != nil { payload["message"] = "Prepare the final" }
            let row: [String: Any] = ["timestamp": "2024-02-29T09:01:00Z", "type": "event_msg", "payload": payload]
            var data = try JSONSerialization.data(withJSONObject: row)
            data.append(10)
            try second.write(contentsOf: data)
        }
        try second.close()
        guard let latest = try CodexSessionFolder.entries(in: root, since: nil).first else {
            throw Failure(description: "Missing updated history")
        }
        var freshPrompts: [String] = []
        try await CodexSessionFolder.read(latest, in: root, workspace: "/fictional-workspace", since: nil,
                                          resumeAt: checkpoint) { freshPrompts.append($0.prompt) }
        try expect(freshPrompts == ["Prepare the final"], "A resumed stream must skip the unchanged completed prefix")

        let saved = outside.appendingPathComponent(name)
        try files.moveItem(at: dayFile, to: saved)
        try files.createSymbolicLink(at: dayFile, withDestinationURL: saved)
        try await expectReadFailure(scheduled, in: root)
        try files.removeItem(at: dayFile)
        try Data(repeating: 32, count: Int(latest.size) + 1).write(to: dayFile)
        let replaced = try CodexSessionFolder.entries(in: root, since: nil).first
        try expect(replaced?.canResume(after: latest) == false, "A larger replacement at the same path must restart")
        try await expectReadFailure(scheduled, in: root)
        try files.removeItem(at: dayFile)
        try files.moveItem(at: saved, to: dayFile)
        let moved = outside.appendingPathComponent("actual-day")
        try files.moveItem(at: testDay, to: moved)
        try files.createSymbolicLink(at: testDay, withDestinationURL: moved)
        try await expectReadFailure(scheduled, in: root)
        let unsafeRoot = base.appendingPathComponent("alias")
        try files.createSymbolicLink(at: unsafeRoot, withDestinationURL: root)
        try expect((try? CodexSessionFolder.entries(in: unsafeRoot, since: nil)) == nil, "Reject a replaced root directory")
        let expected = base.appendingPathComponent(".codex/sessions", isDirectory: true)
        try expect(CodexSessionFolder.defaultLocation(configuredHome: nil, userHome: base)?.path == expected.path &&
                   CodexSessionFolder.defaultLocation(configuredHome: "relative", userHome: base)?.path == expected.path,
                   "The automatic permission flow targets the local user's hidden sessions folder")
        try expect(CodexSessionFolder.defaultLocation(configuredHome: outside.path, userHome: base)?.path ==
                   outside.appendingPathComponent("sessions").path, "Use the configured absolute Codex home when present")
        try expect((try? CodexSessionFolder.resolveSelection(unsafeRoot)) == nil &&
                   (try? CodexSessionFolder.resolveSelection(expected)) == nil,
                   "Missing or linked history locations cannot authorize a source")

        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try CodexSessionFolder.entries(in: root, since: nil); return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        try expect(cancelled, "Cancellation must stop enumeration")
        print("PASS: Codex history stamps, resumed turns, dated directories, cancellation, substitutions and scoped streaming")
    }
}
