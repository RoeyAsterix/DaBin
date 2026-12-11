import Foundation

@main struct AIExportDiscoveryTests {
    struct Failure: Error {}

    static func checkFileSelection() {
        let names = (1...4096).map { "Export-\($0).md" }
        var picker = AIExportFileSelection(files: names)
        precondition(picker.pageFiles.count == 5 && picker.pageCount == 820 && picker.selectedMatches.isEmpty)
        picker.togglePageSelection()
        picker.movePage(by: 1)
        picker.togglePageSelection()
        precondition(picker.selectedMatches == Array(names.prefix(10)), "Select shown stays on its own page")
        picker.updateQuery("export-10.")
        precondition(picker.page == 0 && picker.selectedMatches == [names[9]] && picker.selected.count == 10)
        picker.finishedImport([names[9]])
        precondition(picker.selected.count == 9 && picker.selectedMatches.isEmpty, "Filtered imports preserve unsubmitted selections")
        picker.updateQuery("   ")
        precondition(picker.selectedMatches == Array(names.prefix(9)))
        picker.movePage(by: 9999)
        precondition(Array(picker.pageFiles) == [names.last!])
        picker.refresh(Array(names.dropFirst(2).prefix(3)))
        precondition(picker.page == 0 && picker.selectedMatches == Array(names[2...4]))
        picker.togglePageSelection()
        precondition(picker.selectedMatches.isEmpty, "Clear shown releases the current page")
        picker.updateQuery("missing")
        precondition(picker.matches.isEmpty && picker.pageFiles.isEmpty)
        picker.refresh([])
        precondition(picker.files.isEmpty && picker.pageFiles.isEmpty)
    }

    static func main() async throws {
        checkFileSelection()
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("dabin-export-discovery-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: base) }
        let source = base.appendingPathComponent("Downloads", isDirectory: true)
        func make(_ relative: String, _ files: [String]) throws -> URL {
            let folder = source.appendingPathComponent(relative, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files { try Data("fixture".utf8).write(to: folder.appendingPathComponent(file)) }
            return folder
        }

        let named = try make("Cursor Exports", ["work.md"])
        let nested = try make("Windsurf/Exports", ["layout.pdf"])
        let paired = try make("unpacked-download-123", ["chat.html", "conversations.json"])
        _ = try make("ChatGPT Exports", ["auth.json", ".prompt.md", "install.sh"])
        _ = try make("cursor project", ["spec.md"])
        _ = try make("missing-marker", ["chat.html"])
        _ = try make("fixture.app/ChatGPT Exports", ["work.md"])
        _ = try make("node_modules/Cursor Exports", ["work.md"])
        _ = try make("deeper/second/ChatGPT Exports", ["work.md"])
        _ = try make(".hidden/ChatGPT Exports", ["work.md"])
        for marker in ["chat.html", "conversations.json"] {
            try Data().write(to: source.appendingPathComponent(marker))
        }
        let outside = base.appendingPathComponent("unrelated", isDirectory: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data().write(to: outside.appendingPathComponent("private.pdf"))
        try manager.createSymbolicLink(at: source.appendingPathComponent("Devin Exports"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: source.appendingPathComponent("ChatGPT Exports/linked.pdf"),
                                       withDestinationURL: outside.appendingPathComponent("private.pdf"))
        let defaultSuggestions = try AIToolExportDiscovery.suggestions(inCommonParents: [source, source])
        precondition(Set(defaultSuggestions) == Set([
            AIExportFolderSuggestion(provider: .cursor, folder: named), .init(provider: .windsurf, folder: nested)
        ]), "Default probe must stay inside the named folders")
        let all = try await AIToolExportDiscovery.search(source)
        precondition(!all.truncated)
        precondition(Set(all.suggestions) == Set(defaultSuggestions + [.init(provider: .chatgpt, folder: paired)]),
                     "Must find a web export with no installed app and exclude broad, private and symlinked folders")
        let grouped = try make("AI exports/ChatGPT", ["brief.pdf"])
        let hyphenated = try make("Cursor-exports", ["outline.md"])
        let underscored = try make("Devin_exports", ["draft.txt"])
        let claude = try make("Claude Exports", ["conversations.json"])
        _ = try make("Claude/Exports", ["unrelated.md"])
        _ = try make("AIExports/ChatGPT", ["auth.json", "credentials.json"])
        let automatic = try AIToolExportDiscovery.suggestions(inCommonParents: [source, source])
        precondition(Set(automatic) == Set(defaultSuggestions + [
            .init(provider: .chatgpt, folder: grouped), .init(provider: .cursor, folder: hyphenated),
            .init(provider: .windsurf, folder: underscored), .init(provider: .claude, folder: claude)
        ]), "Automatic discovery must find dedicated grouped/hyphenated folders without private-file evidence")
        // Discovery uses names/metadata: even unreadable export contents are never opened.
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: grouped.appendingPathComponent("brief.pdf").path)
        let metadataOnly = try AIToolExportDiscovery.suggestions(inCommonParents: [source])
        precondition(metadataOnly == automatic)
        // Simulate standard Documents being inaccessible until a user chooses it.
        let denied = base.appendingPathComponent("Documents", isDirectory: true)
        let hiddenExport = denied.appendingPathComponent("Cursor Exports", isDirectory: true)
        try manager.createDirectory(at: hiddenExport, withIntermediateDirectories: true)
        try Data().write(to: hiddenExport.appendingPathComponent("known.md"))
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let availableOnly = try AIToolExportDiscovery.suggestions(inCommonParents: [denied, source])
        precondition(availableOnly == automatic, "Unreadable standard folders must leave other sources available")
        if ProcessInfo.processInfo.environment["DABIN_QA_SANDBOX_BOOKMARK"] == "1" {
            try await checkExplicitFolderGrant(named)
        }
        let wrong = source.appendingPathComponent("conversations.json")
        do { _ = try await AIToolExportDiscovery.search(wrong); throw Failure() }
        catch is CaptureStoreError {}

        let crowded = try make("crowded", [])
        for n in 1...260 { try Data().write(to: crowded.appendingPathComponent("f" + String(n) + ".txt")) }
        let limited = try await AIToolExportDiscovery.search(crowded)
        precondition(limited.truncated && limited.suggestions.isEmpty)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AIToolExportDiscovery.search(source)
        }
        do { _ = try await task.value; throw Failure() } catch is CancellationError {}
        print("PASS verified automatic suggestions, permission-scoped folder search, browser-only ChatGPT exports, duplicate elimination, broad-folder rejection, symlinks, protected names, search limits and cancellation")
    }
    @MainActor private static func checkExplicitFolderGrant(_ folder: URL) async throws {
        let suite = "DaBin.ExportDiscoveryQA." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure() }
        defer { defaults.removePersistentDomain(forName: suite) }
        let folders = AIToolExportFolders(defaults: defaults)
        guard !folders.isConnected(.cursor) else { throw Failure() }
        try folders.connect(folder, to: .cursor)
        let restored = AIToolExportFolders(defaults: defaults)
        try await restored.withFolder(for: .cursor) { granted in
            guard Data("fixture".utf8) == (try Data(contentsOf: granted.appendingPathComponent("work.md"))) else {
                throw Failure()
            }
        }
        try restored.disconnect(.cursor)
        do { try await restored.withFolder(for: .cursor) { _ in throw Failure() }; throw Failure() }
        catch is CaptureStoreError {}
        print("PASS discovered sources start disconnected; explicit scoped connection persists across reload and is revocable")
    }

}
