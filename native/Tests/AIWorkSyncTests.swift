import Foundation

@main @MainActor
struct AIWorkSyncTests {
    private static func expect(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "AIWorkSyncTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("DaBin-AI-sync-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let workspace = base.appendingPathComponent("Project O'Brien")
        let exports = base.appendingPathComponent("Activity")
        for folder in [workspace, exports] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let suite = "DaBin.AIWorkSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("Archive"))
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        let since = ISO8601DateFormatter().date(from: "2026-11-10T00:00:00Z")!

        func write(_ id: String, _ workspace: String, _ timestamp: String, fileName: String? = nil,
                   reply: String? = nil) throws {
            var value: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": workspace,
                "threadID": "fixture", "threadTitle": "Proposal", "turnID": id, "prompt": "Prompt for " + id,
                "occurredAt": timestamp, "outputs": [["id": "file", "path": id + ".md", "operation": "created",
                    "contentBase64": Data(id.utf8).base64EncodedString()]]]
            if let reply { value["assistantReply"] = reply }
            try JSONSerialization.data(withJSONObject: value).write(
                to: exports.appendingPathComponent((fileName ?? id) + ".dabin-ai.json"), options: .atomic)
        }
        try write("old", path, "2026-11-09T23:00:00Z")
        let oldURL = exports.appendingPathComponent("old.dabin-ai.json")
        guard var exportedFields = try JSONSerialization.jsonObject(with: Data(contentsOf: oldURL)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        exportedFields["recoveredCompletionAfterCommentary"] = true
        let replayed = try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: exportedFields))
        try expect(!replayed.recoveredCompletionAfterCommentary,
                   "An export cannot mark a previously deleted file reference for recovery.")
        try write("other", base.path, "2026-11-11T00:00:00Z")
        try write("first", path, "2026-11-11T00:00:00Z")
        sync.start()
        try expect(sync.connection == nil && store.captures.isEmpty, "Capture must start disconnected.")
        sync.selectedProject = "Acme"
        try sync.connect(folder: exports, workspace: workspace, since: since)
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.map(\.aiWork?.turnID) == ["first"],
                   "Only the chosen workspace and selected period should import. \(sync.error ?? "")")
        try expect(store.captures.first?.projectName == "Acme", "Use the configured destination.")

        let firstID = store.captures.first?.id
        try write("first", path, "2026-11-11T00:00:00Z", reply: "The saved proposal is ready.")
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 1 && store.captures.first?.id == firstID
                   && store.captures.first?.aiWork?.assistantReply == "The saved proposal is ready.",
                   "Replacing the receipt in place should enrich the same card without reconnecting.")

        try write("watched", path, "2026-11-12T00:00:00Z")
        let deadline = Date().addingTimeInterval(8)
        while store.captures.count == 1 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try expect(store.captures.count == 2, "Atomic publication should import without a manual refresh.")
        await sync.waitForSync()
        sync.setPaused(true)
        try write("paused", path, "2026-11-13T00:00:00Z")
        sync.syncNow()
        await sync.waitForSync()
        try expect(store.captures.count == 2, "Pause prevents imports.")
        sync.stop()
        sync.start()
        await sync.waitForSync()
        try expect(sync.connection?.paused == true && store.captures.count == 2, "Pause survives relaunch.")
        sync.selectedProject = "Second project"
        sync.setPaused(false)
        await sync.waitForSync()
        let paused = store.captures.first { $0.aiWork?.turnID == "paused" }
        try expect(paused?.projectName == "Second project" && store.captures.count == 3, "Resume imports once.")
        try expect(store.captures.first { $0.aiWork?.turnID == "first" }?.projectName == "Acme", "Keep previous assignments.")
        guard let first = store.captures.first(where: { $0.aiWork?.turnID == "first" }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        _ = try store.remove(first)
        try write("first", path, "2026-11-11T00:00:00Z", fileName: "renamed")
        sync.stop()
        sync.start()
        await sync.waitForSync()
        try expect(store.captures.count == 2, "Replaying or renaming a receipt cannot resurrect deleted work.")

        let invalid = exports.appendingPathComponent("invalid.dabin-ai.json")
        try fm.createSymbolicLink(at: invalid, withDestinationURL: exports.appendingPathComponent("first.dabin-ai.json"))
        try write("valid", path, "2026-11-14T00:00:00Z")
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error != nil && store.captures.count == 3, "Reject a linked input and import other valid turns.")
        try fm.removeItem(at: invalid)
        sync.disconnect()
        try write("after", path, "2026-11-15T00:00:00Z")
        sync.start()
        await sync.waitForSync()
        try expect(sync.connection == nil && store.captures.count == 3, "Disconnect revokes automatic import.")
        try await checkInterruptedImport(base: base, workspace: workspace, path: path)
        if let fixture = ProcessInfo.processInfo.environment["DABIN_AI_WORK_TEST_EXPORT"] {
            try await checkCodexExport(URL(fileURLWithPath: fixture), archive: base.appendingPathComponent("CodexArchive"))
        }
        print("AI work sync checks passed.")
    }

    private static func checkInterruptedImport(base: URL, workspace: URL, path: String) async throws {
        for pause in [true, false] {
            let mode = pause ? "pause" : "project"
            let folder = base.appendingPathComponent("switch-" + mode)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let store = try CaptureStore(root: base.appendingPathComponent("store-" + mode))
            let sync = AIWorkSyncController(store: store)
            defer { sync.disconnect() }
            sync.selectedProject = "First"
            let contents: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": path,
                "threadID": "fixture", "threadTitle": "Switch", "turnID": "one", "prompt": "Draft it",
                "occurredAt": "2026-11-10T00:00:00Z", "outputs": [
                    ["id": "file", "operation": "created", "path": "draft.txt", "contentBase64": "dGVzdA=="]]]
            try JSONSerialization.data(withJSONObject: contents).write(to: folder.appendingPathComponent("one.dabin-ai.json"))
            var interrupted = false
            store.failureInjector = { point in
                guard point == .beforeCopy, !interrupted else { return }
                interrupted = true
                if pause { sync.setPaused(true); sync.setPaused(false) }
                else { sync.selectedProject = "Second" }
            }
            try sync.connect(folder: folder, workspace: workspace, since: nil)
            await sync.waitForSync()
            try expect(interrupted && store.captures.count == 1 && sync.error == nil,
                       "Recovery after a mid-import \(mode) change should finish automatically. \(sync.error ?? "")")
            try expect(store.captures.first?.projectName == (pause ? "First" : "Second"),
                       "A retried file must use the intended project.")
        }
    }

    // The companion Python fixture uses the installed Codex executable with an isolated
    // history. An explicitly supplied export lets QA exercise both sides in one run.
    private static func checkCodexExport(_ fixture: URL, archive: URL) async throws {
        let store = try CaptureStore(root: archive)
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        let folder = fixture.appendingPathComponent("receipts")
        let workspace = fixture.appendingPathComponent("workspace")
        try sync.connect(folder: folder, workspace: workspace, since: nil)
        await sync.waitForSync()
        try expect(sync.error == nil && !store.captures.isEmpty, "Codex output must reach ordinary saved captures. \(sync.error ?? sync.status)")
        var versions = 0
        for name in try AIWorkExportFolder.entries(in: folder) {
            let receipt = try AIWorkExportFolder.receipt(named: name, in: folder)
            for output in receipt.outputs {
                let key = receipt.provenance(for: output).captureID
                guard let capture = store.currentCapture(id: key) else { throw CocoaError(.fileReadCorruptFile) }
                try expect(capture.aiWork?.prompt == receipt.prompt && capture.capturedAt == receipt.occurredAt,
                           "The source prompt and time must reach the matching saved version.")
                if let expected = output.contentBase64 {
                    guard let original = store.managedURL(for: capture) else { throw CocoaError(.fileNoSuchFile) }
                    let bytes = try Data(contentsOf: original)
                    try expect(bytes == expected, "The saved historical version must match the Codex file change.")
                    versions += 1
                } else {
                    try expect(store.managedURL(for: capture) == nil, "Unproven historical bytes stay unavailable.")
                }
            }
        }
        try expect(versions > 0, "The real exporter test must exercise a recoverable file version.")
        print("Passed Codex CLI export to native folder watcher, archive, timestamp, prompt and file contents.")
    }

}
