import Foundation

/// Exercise coalesced Finder deliveries and repeated names against the real archive.
@main @MainActor
struct AIExportBurstTests {
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("DaBin-export-burst-" + UUID().uuidString)
        let folder = base.appendingPathComponent("Exports", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "DaBin.ExportBurst." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: base) }
        let store = try CaptureStore(root: base.appendingPathComponent("Archive"), repairArchiveOnOpen: false)
        let links = AIToolExportFolders(defaults: defaults)
        try links.connect(folder, to: .cursor)
        let watch = AIExportWatchController(folders: links, store: store, defaults: defaults)
        defer { watch.stop() }
        try await watch.enable(.cursor, project: "Design")
        for number in 0..<48 {
            let bytes = Data("Final revision \(number % 24)".utf8)
            try bytes.write(to: folder.appendingPathComponent("Export-\(number).txt"), options: .atomic)
        }
        try Data("fixture".utf8).write(to: folder.appendingPathComponent("mcp_config.json"))
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (store.captures.count < 24 || watch.activeImports != 0) {
            try await Task.sleep(for: .milliseconds(100))
        }
        let actual = try Set(store.captures.map { capture in
            guard let url = store.managedURL(for: capture) else { throw CocoaError(.fileNoSuchFile) }
            return try String(contentsOf: url, encoding: .utf8)
        })
        precondition(actual == Set((0..<24).map { "Final revision \($0)" }))
        precondition(store.captures.count == 24 && store.captures.allSatisfy { $0.projectName == "Design" })
        watch.stop()
        let replay = AIExportWatchController(folders: links, store: store, defaults: defaults)
        defer { replay.stop() }
        replay.start()
        let accepted = try await replay.importOnce((0..<48).map { "Export-\($0).txt" }, from: .cursor, project: "Design")
        precondition(accepted == 0 && store.captures.count == 24)
        print("PASS burst of 48 files retained 24 distinct byte sequences in the correct project; replay after restart added zero duplicates.")
    }
}
