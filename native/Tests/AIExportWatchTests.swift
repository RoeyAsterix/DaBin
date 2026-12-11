import Foundation

@main @MainActor
struct AIExportWatchTests {
    // Builds 254 and 255 only accept these four raw origin values.
    private struct LegacyReceipt: Decodable {
        enum Origin: String, Decodable { case manual, automaticClipboard, automaticScreenshot, aiWork }
        let id: UUID
        let captureOriginRaw: Origin?
        let sourceFilePath: String?
    }

    private static func checkSnapshot(_ capture: Capture, expected: CaptureOrigin) throws {
        let data = try JSONEncoder().encode(CaptureSnapshot(capture))
        let old = try JSONDecoder().decode(LegacyReceipt.self, from: data)
        let current = Capture(snapshot: try JSONDecoder().decode(CaptureSnapshot.self, from: data))
        try require(old.id == capture.id && old.captureOriginRaw == .manual && old.sourceFilePath == capture.sourceFilePath
                    && current.captureOrigin == expected, "Legacy snapshots open while current readers preserve the actual origin")
    }

    static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw NSError(domain: "AIExportWatchTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func waitFor(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try require(condition(), message)
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DaBin-export-watch-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Exports", isDirectory: true)
        let nested = folder.appendingPathComponent("Private", isDirectory: true)
        let archive = root.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let domain = "DaBin.ExportWatchTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let folders = AIToolExportFolders(defaults: defaults)
        let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
        let watch = AIExportWatchController(folders: folders, store: store, defaults: defaults)
        watch.isProjectAvailable = { ["Alpha", "Beta", "Gamma"].contains($0) }
        defer { watch.stop() }
        let baseline = folder.appendingPathComponent("previous.md")
        try Data("Earlier report".utf8).write(to: baseline)
        for name in ["mcp.json", "mcp_config.json", "claude_desktop_config.json", "credentials.json",
                     "AUTH.TXT", ".env.txt", "readme.sh", "~partial.md", "notes.md.part"] {
            try require(!AIExportWatchFiles.acceptsFilename(name), "Excluded file \(name)")
            try Data("Private settings".utf8).write(to: folder.appendingPathComponent(name))
        }
        let outside = root.appendingPathComponent("outside.txt")
        try Data("hidden data".utf8).write(to: outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("report.txt"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("escape"), withDestinationURL: root)
        try Data("Nested file".utf8).write(to: nested.appendingPathComponent("file.txt"))
        for danger in [root, archive, archive.appendingPathComponent("Originals")] {
            do {
                try AIExportWatchFiles.checkScope(danger, archive: archive)
                throw NSError(domain: "Unrestricted watch", code: 2)
            } catch is CaptureStoreError {}
        }
        try folders.connect(folder, to: .cursor)
        let sample = try await watch.preview(.cursor)
        try require(sample == ["previous.md"], "Preview must exclude nested, settings, alias and hidden files")
        try require(store.captures.isEmpty && watch.project(for: .cursor) == nil, "Preview is passive")
        do {
            try await watch.enable(.cursor, project: "Archived")
            throw NSError(domain: "Unavailable project", code: 3)
        } catch is CaptureStoreError {}
        try await watch.enable(.cursor, project: "Alpha")
        let new = folder.appendingPathComponent("report.pdf")
        try Data("sample V1".utf8).write(to: new, options: .atomic)
        try await waitFor("Native directory event should import a new file") { store.captures.count == 1 }
        let imported = store.captures[0]
        try require(imported.originalFilename == "report.pdf" && imported.projectName == "Alpha" && imported.aiWork == nil,
                    "Watched exports are ordinary originals filed to the confirmed project")
        try require(imported.captureOrigin == .watchedExport && imported.captureOrigin.displayName == "Watched export folder"
                    && imported.sourceApplicationName == nil && imported.sourceFilePath?.hasSuffix("/Exports/report.pdf") == true,
                    "Receipt shows a watched folder without claiming an application produced the file")
        try checkSnapshot(imported, expected: .watchedExport)
        let actual = try Data(contentsOf: store.managedURL(for: imported)!)
        try require(actual == Data("sample V1".utf8), "Archive preserves source bytes")
        try Data("sample V2".utf8).write(to: new, options: .atomic)
        try await waitFor("Native events should preserve a changed revision") { store.captures.count == 2 }
        let renamed = folder.appendingPathComponent("duplicate.pdf")
        try fm.copyItem(at: new, to: renamed)
        let skipped = try await watch.importOnce(["duplicate.pdf"], from: .cursor, project: "Alpha")
        try require(skipped == 0 && store.captures.count == 2, "Same bytes never import twice in one project")
        let independent = try await watch.importOnce(["duplicate.pdf"], from: .cursor, project: "Beta")
        try require(independent == 1 && store.captures.count == 3, "Distinct projects can save the same bytes")
        let other = try await watch.importOnce(["previous.md"], from: .cursor, project: "Beta")
        try require(other == 1 && store.captures.first(where: { $0.originalFilename == "previous.md" })?.captureOrigin == .manual,
                    "The initial inventory can be explicitly imported with a manual receipt")
        try checkSnapshot(store.captures.first(where: { $0.originalFilename == "previous.md" })!, expected: .manual)
        watch.projectRenamed(from: "Alpha", to: "Beta")
        let merged = try await watch.importOnce(["duplicate.pdf", "previous.md"], from: .cursor, project: "Beta")
        try require(merged == 0 && watch.project(for: .cursor) == "Beta", "Merge keeps both destinations' receipts")
        watch.stop()
        try Data("Offline report".utf8).write(to: folder.appendingPathComponent("offline.md"))
        let reopenedFolders = AIToolExportFolders(defaults: defaults)
        let reopened = AIExportWatchController(folders: reopenedFolders, store: store, defaults: defaults)
        reopened.isProjectAvailable = { $0 == "Gamma" || $0 == "Beta" }
        defer { reopened.stop() }
        reopened.start()
        try await waitFor("Restore must catch up exactly one offline export") {
            store.captures.contains { $0.originalFilename == "offline.md" && $0.projectName == "Beta" }
        }
        try require(store.captures.count == 5, "Restart should skip unchanged and renamed files")
        reopened.projectRenamed(from: "Beta", to: "Gamma")
        let afterRename = try await reopened.importOnce(["previous.md"], from: .cursor, project: "Gamma")
        try require(afterRename == 0, "Rename preserves import-once and watch identity")
        reopened.projectRemoved("Gamma")
        try require(reopened.project(for: .cursor) == nil, "Removed projects immediately lose their watch")
        let concurrentFile = folder.appendingPathComponent("concurrent.md")
        try Data("Concurrent export".utf8).write(to: concurrentFile)
        async let a = reopened.importOnce(["concurrent.md"], from: .cursor, project: "Beta")
        async let b = reopened.importOnce(["concurrent.md"], from: .cursor, project: "Beta")
        let counts = try await [a, b]
        try require(counts.sorted() == [0, 1], "Concurrent manual imports must commit exactly once")
        try await reopened.enable(.cursor, project: "Beta")
        try reopenedFolders.disconnect(.cursor)
        try require(reopened.project(for: .cursor) == nil, "Disconnect stops the watch and clears its destination")
        try require(store.captures.count == 6, "Expected only the explicitly eligible captures")
        // The process can stop after publishing verified bytes and before writing
        // the watch ledger. Recovery must use the committed capture's stable ID.
        try reopenedFolders.connect(folder, to: .cursor)
        try await reopened.enable(.cursor, project: "Beta")
        store.failureInjector = { if $0 == .afterMove { throw CaptureStoreError.injectedInterruption } }
        try Data("Crash recovery bytes".utf8).write(to: folder.appendingPathComponent("recover.txt"))
        try await waitFor("Synthetic interruption leaves a recoverable import") { reopened.issue(for: .cursor) != nil }
        let journals = try fm.contentsOfDirectory(at: archive.appendingPathComponent("Imports"), includingPropertiesForKeys: nil)
        try require(journals.count == 1, "Interrupted import has one private journal")
        let bytes = try Data(contentsOf: journals[0])
        let prior = try JSONDecoder().decode(LegacyReceipt.self, from: bytes)
        let pending = try JSONDecoder().decode(ImportJournal.self, from: bytes)
        try require(prior.captureOriginRaw == .manual && prior.sourceFilePath?.hasSuffix("/Exports/recover.txt") == true
                    && pending.fromWatchedExportFolder == true, "A legacy reader can open the unfinished watch journal")
        store.failureInjector = nil
        reopened.stop()
        let recoveredStore = try CaptureStore(root: archive, repairArchiveOnOpen: false)
        let newFolders = AIToolExportFolders(defaults: defaults)
        let recoveredController = AIExportWatchController(folders: newFolders, store: recoveredStore, defaults: defaults)
        let recoveredCount = try await recoveredController.importOnce(["recover.txt"], from: .cursor, project: "Beta")
        try require(recoveredCount == 0 && recoveredStore.captures.filter { $0.originalFilename == "recover.txt" }.count == 1,
                    "An interruption between save and watch acknowledgement never duplicates the capture")
        try checkSnapshot(recoveredStore.captures.first(where: { $0.originalFilename == "recover.txt" })!, expected: .watchedExport)
        var reviewed: [String] = []
        let unfiled = try await recoveredController.importOnce(["recover.txt"], from: .cursor, project: nil) { name, saved in
            if saved { reviewed.append(name) }
        }
        try require(unfiled == 1 && reviewed == ["recover.txt"] && recoveredStore.captures.contains {
            $0.originalFilename == "recover.txt" && $0.projectName == nil && $0.captureOrigin == .manual
        }, "An explicit one-time import into Unfiled keeps its exact file and origin")
        let replay = AIExportWatchController(folders: newFolders, store: recoveredStore, defaults: defaults)
        let alreadySaved = try await replay.importPicked(folder.appendingPathComponent("recover.txt"),
            folder: folder, from: .cursor, project: nil) { true }
        try require(alreadySaved == false, "Reopening and choosing the same Unfiled export skips its duplicate")
        let namedUnfiled = try await replay.importOnce(["recover.txt"], from: .cursor, project: "Unfiled")
        try require(namedUnfiled == 1, "A project named Unfiled has a separate identity")
        do {
            try await replay.enable(.cursor, project: "")
            throw NSError(domain: "Unfiled watch enabled", code: 9)
        } catch is CaptureStoreError {}
        let directory = try AIExportWatchFiles.Directory(folder)
        let moved = root.appendingPathComponent("Moved exports")
        try fm.moveItem(at: folder, to: moved)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("Unrelated replacement folder".utf8).write(to: folder.appendingPathComponent("private.txt"))
        try require(!directory.isCurrent, "A replaced watched folder invalidates old access")
        do {
            _ = try directory.files()
            throw NSError(domain: "Replacement folder was enumerated", code: 5)
        } catch is CocoaError {}
        print("PASS verified folder scope, passive preview, native FSEvents, changed content, durable dedupe, merge/rename, reconnect, concurrent import, and disconnect")
    }
}
