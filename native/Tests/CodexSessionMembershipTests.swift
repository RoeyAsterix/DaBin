import Foundation

@main
struct CodexSessionMembershipTests {
    typealias Row = [String: Any]

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func record() { lock.lock(); defer { lock.unlock() }; count += 1 }
        var total: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    private static func expect(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "CodexSessionMembershipTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func lines(_ rows: [Row]) throws -> Data {
        try rows.reduce(into: Data()) { data, row in
            data.append(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]))
            data.append(10)
        }
    }

    private final class ParallelReads: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0
        private var peak = 0
        func start() {
            lock.withLock {
                active += 1
                peak = max(peak, active)
            }
        }
        func finish() { lock.withLock { active -= 1 } }
        var maximum: Int { lock.withLock { peak } }
    }

    @MainActor private static func checkMovedDiscovery(in history: URL) async throws {
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        let here = "/Fictional/Target", foreign = "/Fictional/Other"
        // The failed older duplicate must not shadow a newer matching copy or inflate the failure count.
        let sources = [("picked", "picked", foreign, 50), ("new-copy", "shared", foreign, 80),
                       ("bad-copy", "shared", foreign, 75), ("unreadable", "lost", foreign, 45),
                       ("elsewhere", "other", foreign, 40), ("native", "local", here, 30),
                       ("already-known", "local", foreign, 25)]
        for (name, thread, workspace, time) in sources {
            let file = history.appendingPathComponent("rollout-" + name + ".jsonl")
            try lines([["type": "session_meta", "payload": ["id": thread, "cwd": workspace, "source": "cli",
                                                              "thread_name": "Private source title"]]]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(time))], ofItemAtPath: file.path)
        }
        let catalog = try await CodexProjectCatalog.discover(in: history)
        let calls = ParallelReads()
        let membership = CodexSessionMembership { entry, _ in
            calls.start()
            defer { calls.finish() }
            Thread.sleep(forTimeInterval: 0.025)
            switch entry.relativePath {
            case "rollout-picked.jsonl", "rollout-new-copy.jsonl": return [here]
            case "rollout-elsewhere.jsonl": return []
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
        var found: [CodexProjectCatalog.Chat] = []
        let failures = try await catalog.discoverMovedChats(for: here, in: history, selected: ["picked"], membership: membership) {
            found.append($0)
        }
        try expect(found.map(\.id) == ["picked", "shared"] && found.allSatisfy { !$0.title.contains("Private") } &&
                   found.last?.updatedAt == Date(timeIntervalSince1970: 80) && failures == 1,
                   "Moved discovery preserves selection priority, latest matching copy, failure counts, and title privacy")
        try expect((2...3).contains(calls.maximum), "Large histories scan concurrently within the three-stream ceiling")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DaBin-ChangedWorkspace-" + UUID().uuidString, isDirectory: true)
        let history = root.appendingPathComponent("history")
        let cache = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await checkMovedDiscovery(in: root.appendingPathComponent("parallel"))
        let origin = root.appendingPathComponent("origin").path
        let next = root.appendingPathComponent("next").path
        let third = root.appendingPathComponent("third").path
        // The recorded workspace paths may use /var, while the picker and cache use /private/var.
        let expectedNext = CodexSessionFolder.expandingSystemAlias(next)
        let expectedThird = CodexSessionFolder.expandingSystemAlias(third)
        let thread = "example"
        func row(_ type: String, _ payload: Row) -> Row { ["type": type, "payload": payload] }
        func header(_ extra: Row = [:]) -> Row {
            row("session_meta", ["id": thread, "cwd": origin, "source": "vscode",
                                 "history_mode": "paginated"].merging(extra) { _, adjusted in adjusted })
        }
        func event(_ kind: String, _ id: String, thread owner: String? = nil) -> Row {
            var payload: Row = ["type": kind, "turn_id": id]
            if let owner { payload["thread_id"] = owner }
            return row("event_msg", payload)
        }
        func context(_ path: String, _ id: String, thread owner: String? = nil) -> Row {
            var payload: Row = ["turn_id": id, "cwd": path]
            if let owner { payload["thread_id"] = owner }
            return row("turn_context", payload)
        }
        let marker = "Unrelated tool text must never be stored."
        let file = history.appendingPathComponent("rollout-membership.jsonl")
        var bytes = try lines([header(), context(third, "no owner"), event("task_started", "a", thread: thread),
                               context(third, "a", thread: "another"), context(third, "wrong"),
                               context("relative", "a"), context(origin, "a"), context(next, "a"), event("task_complete", "a"),
                               context(third, "late")])
        // A large ordinary raw row contains an embedded string resembling a metadata record.
        bytes.append(Data(("{\"timestamp\":\"2026-11-20T12:00:00Z\",\"type\":\"response_item\",\"payload\":{\"text\":\""
                           + String(repeating: marker, count: 80_000) + "\"}}\n").utf8))
        try bytes.write(to: file)
        func entry() throws -> CodexSessionFolder.Entry {
            guard let entry = try CodexSessionFolder.entries(in: history, since: nil).first(where: { $0.relativePath == file.lastPathComponent }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return entry
        }

        let calls = Calls()
        let membership = CodexSessionMembership(directory: cache) { entry, directory in
            calls.record()
            return try CodexSessionFolder.additionalWorkspaces(of: entry, in: directory)
        }
        let first = try entry()
        async let a = membership.additionalWorkspaces(for: first, in: history)
        async let b = membership.additionalWorkspaces(for: first, in: history)
        let answers = try await [a, b]
        try expect(answers == [[expectedNext], [expectedNext]] && calls.total == 1, "Concurrent project and picker scans share one verified read")
        let restored = CodexSessionMembership(directory: cache) { entry, directory in
            calls.record()
            return try CodexSessionFolder.additionalWorkspaces(of: entry, in: directory)
        }
        try expect(try await restored.additionalWorkspaces(for: first, in: history) == [expectedNext] && calls.total == 1,
                   "Restart retrieves the matching cache without re-reading the history")
        let files = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
        try expect(files.count == 1, "One private metadata cache per source")
        let saved = try String(contentsOf: files[0], encoding: .utf8)
        try expect(!saved.contains(marker) && !saved.contains(thread) && !saved.contains("session_meta"),
                   "The cache holds workspace memberships without authored or tool content")

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: lines([event("task_started", "b"), context(third, "b")]))
        try handle.close()
        do {
            _ = try await membership.additionalWorkspaces(for: first, in: history)
            throw NSError(domain: "WrongStampAccepted", code: 1)
        } catch CodexSessionFolder.ReadError.activityGrowing {}
        let grown = try entry()
        let changed = try await restored.additionalWorkspaces(for: grown, in: history)
        try expect(changed == [expectedNext, expectedThird] && calls.total == 2, "An append invalidates the old result")

        let stable = try entry()
        let rewrite = try FileHandle(forWritingTo: file)
        try rewrite.write(contentsOf: Data([0x5b]))
        try rewrite.close()
        do {
            _ = try await membership.additionalWorkspaces(for: stable, in: history)
            throw NSError(domain: "SameSizeRewriteAccepted", code: 1)
        } catch CaptureStoreError.invalidOriginal {}
        let rewritten = try entry()
        try lines([header(), event("task_started", "a"), context(next, "a")]).write(to: file, options: .atomic)
        do {
            _ = try await membership.additionalWorkspaces(for: rewritten, in: history)
            throw NSError(domain: "ReplacementTreatedAsAppend", code: 1)
        } catch CaptureStoreError.invalidOriginal {}

        for blocked in [header(["source": ["subagent": "review"]]), header(["parent_thread_id": "parent"]),
                        header(["forked_from_id": "parent", "timestamp": "2026-11-20T12:00:00Z"])] {
            try lines([blocked, event("task_started", "a"), context(next, "a")]).write(to: file, options: .atomic)
            try expect(try await membership.additionalWorkspaces(for: entry(), in: history).isEmpty,
                       "Subagent and inherited histories cannot establish another workspace")
        }
        try lines([header(), event("task_started", "a"), context(next, "a"), header(["id": "different"])]).write(to: file, options: .atomic)
        try expect(try await membership.additionalWorkspaces(for: entry(), in: history).isEmpty,
                   "A conflicting source identity invalidates the routing metadata")

        // Even identical underlying files have distinct authority under different granted roots.
        let alternate = root.appendingPathComponent("second-history")
        let emptyRoot = root.appendingPathComponent("unrelated-history")
        try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: emptyRoot, withIntermediateDirectories: false)
        try FileManager.default.linkItem(at: file, to: alternate.appendingPathComponent(file.lastPathComponent))
        let sharedEntry = try entry()
        let before = calls.total
        _ = try await restored.additionalWorkspaces(for: sharedEntry, in: history)
        _ = try await restored.additionalWorkspaces(for: sharedEntry, in: alternate)
        try expect(calls.total == before + 2, "Root identity separates cache entries for the same hard-linked inode")
        do {
            _ = try await restored.additionalWorkspaces(for: sharedEntry, in: emptyRoot)
            throw NSError(domain: "UnverifiedRootCacheHit", code: 1)
        } catch where (error as NSError).domain != "UnverifiedRootCacheHit" {}

        let cancelCalls = Calls()
        let waiting = CodexSessionMembership { _, _ in
            cancelCalls.record()
            while !Task.isCancelled { Thread.sleep(forTimeInterval: 0.005) }
            throw CancellationError()
        }
        let current = try entry()
        let scan = Task { try await waiting.additionalWorkspaces(for: current, in: history) }
        while cancelCalls.total == 0 { try await Task.sleep(for: .milliseconds(5)) }
        scan.cancel()
        do {
            _ = try await scan.value
            throw NSError(domain: "CanceledMembershipScanContinued", code: 1)
        } catch is CancellationError {}
        print("PASS: Codex moved-workspace metadata, strict turn ownership, private cache/restoration, invalidation, coalescing and cancellation")
    }
}
