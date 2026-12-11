import Darwin
import Foundation

struct AIExportFolderSuggestion: Hashable, Sendable {
    let provider: AIToolProvider
    let folder: URL

    init(provider: AIToolProvider, folder: URL) {
        self.provider = provider
        self.folder = folder.resolvingSymlinksInPath().standardizedFileURL
    }
}

struct AIExportFolderSearch: Sendable {
    var suggestions: [AIExportFolderSuggestion] = []
    var truncated = false
}

/// Discovery inspects directory and file names only. A suggestion conveys no ongoing access.
enum AIToolExportDiscovery {
    private static let brands: [(AIToolProvider, String)] = [
        (.chatgpt, "ChatGPT"), (.claude, "Claude"), (.cursor, "Cursor"), (.windsurf, "Windsurf"), (.windsurf, "Devin")
    ]
    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        .isAliasFileKey, .isPackageKey, .isHiddenKey]
    private static let ignored = Set([".git", "node_modules", "vendor", "library", "applications", "build",
                                      "deriveddata", "dist", "cache", "caches", "target"])
    private static let broadNames = Set(["downloads", "documents", "desktop", "users", "library", "applications"])
    private static let entryLimit = 250

    /// Standard exports have no universal location. Check only exact, explicitly named
    /// candidates that are accessible; an unavailable path is never a recommendation.
    static func defaultSuggestions() async throws -> [AIExportFolderSuggestion] {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return [] }
        let homeURL = URL(fileURLWithPath: String(cString: home), isDirectory: true)
        return try suggestions(inCommonParents: ["Downloads", "Documents"].map {
            homeURL.appendingPathComponent($0, isDirectory: true)
        })
    }

    static func suggestions(inCommonParents parents: [URL]) throws -> [AIExportFolderSuggestion] {
        var found = Set<AIExportFolderSuggestion>()
        var checked = Set<URL>()
        var remaining = 1_500
        for parent in parents where isDirectory(parent) {
            for (provider, brand) in brands {
                let nested = parent.appendingPathComponent(brand, isDirectory: true)
                var candidates = [" Exports", "-exports", "_exports"].map {
                    parent.appendingPathComponent(brand + $0, isDirectory: true)
                }
                if isDirectory(nested) { candidates.append(nested.appendingPathComponent("Exports", isDirectory: true)) }
                for name in ["AI exports", "AI Exports", "AIExports", "Exports"] {
                    let grouped = parent.appendingPathComponent(name, isDirectory: true)
                    if isDirectory(grouped) { candidates.append(grouped.appendingPathComponent(brand, isDirectory: true)) }
                }
                for folder in candidates {
                    try Task.checkCancellation()
                    guard remaining > 0 else { return sort(found) }
                    guard checked.insert(folder.standardizedFileURL).inserted, isDirectory(folder) else { continue }
                    let entry = try inspect(folder, provider: provider, lookForChildren: false, remaining: &remaining)
                    if let suggestion = entry.suggestion { found.insert(suggestion) }
                }
            }
        }
        return sort(found)
    }

    /// Search one explicitly chosen parent, no more than two levels below it. Stop
    /// before archives, dependencies, symlinks or packages and keep a total I/O budget.
    static func search(_ selected: URL) async throws -> AIExportFolderSearch {
        guard selected.isFileURL, isDirectory(selected) else {
            throw CaptureStoreError.invalidOriginal("Choose a readable folder to find exports.")
        }
        var queue = [(folder: selected, depth: 0)]
        var next = 0
        var remaining = 1_500
        var found = Set<AIExportFolderSuggestion>()
        var truncated = false
        while next < queue.count, next < 80, remaining > 0 {
            try Task.checkCancellation()
            let (folder, depth) = queue[next]
            next += 1
            let entry = try inspect(folder, provider: brandedProvider(folder), lookForChildren: depth < 2,
                                    remaining: &remaining)
            if !entry.accessible && depth == 0 {
                throw CaptureStoreError.invalidOriginal("DaBin couldn’t read this folder. Choose it again to allow access.")
            }
            truncated = truncated || entry.truncated
            if let suggestion = entry.suggestion {
                found.insert(suggestion)
            } else {
                queue.append(contentsOf: entry.children.map { ($0, depth + 1) })
            }
        }
        return .init(suggestions: sort(found), truncated: truncated || next < queue.count)
    }

    private struct DirectoryEvidence {
        var accessible = false
        var suggestion: AIExportFolderSuggestion?
        var children: [URL] = []
        var truncated = false
    }

    private static func inspect(_ folder: URL, provider: AIToolProvider?, lookForChildren: Bool,
                                remaining: inout Int) throws -> DirectoryEvidence {
        var readError = false
        guard let children = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants, .skipsHiddenFiles],
            errorHandler: { _, _ in readError = true; return false }) else { return .init() }
        var result = DirectoryEvidence()
        var count = 0
        var exports = false, conversations = false, chatHTML = false, claudeArchive = false
        for case let child as URL in children {
            try Task.checkCancellation()
            guard remaining > 0, count < entryLimit else { result.truncated = true; break }
            remaining -= 1
            count += 1
            guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true,
                  values.isAliasFile != true, values.isPackage != true, values.isHidden != true else { continue }
            let name = child.lastPathComponent
            if values.isRegularFile == true {
                exports = exports || AIExportWatchFiles.acceptsFilename(name)
                conversations = conversations || name == "conversations.json"
                chatHTML = chatHTML || name == "chat.html"
                let filename = name.lowercased()
                claudeArchive = claudeArchive || ((filename.hasPrefix("claude-export") || filename.hasPrefix("claude-data-export"))
                                                 && filename.hasSuffix(".zip"))
            } else if lookForChildren, values.isDirectory == true, !ignored.contains(name.lowercased()) {
                result.children.append(child)
            }
        }
        result.accessible = !readError
        guard !readError, !broadNames.contains(folder.lastPathComponent.lowercased()) else { return result }
        // OpenAI's paired export filenames are useful even when the unzipped folder
        // has an opaque download name. A vendor name alone is insufficient evidence.
        if conversations && chatHTML {
            result.suggestion = .init(provider: .chatgpt, folder: folder)
        } else if (provider == .claude && conversations) || claudeArchive {
            result.suggestion = .init(provider: .claude, folder: folder)
        } else if let provider, provider != .claude, exports {
            result.suggestion = .init(provider: provider, folder: folder)
        }
        result.children.sort { $0.path < $1.path }
        return result
    }

    private static func brandedProvider(_ folder: URL) -> AIToolProvider? {
        let name = folder.lastPathComponent.lowercased()
        let parent = folder.deletingLastPathComponent().lastPathComponent.lowercased()
        return brands.first { _, brand in
            let tool = brand.lowercased()
            return [tool + " exports", tool + "-exports", tool + "_exports"].contains(name) ||
                (name == "exports" && parent == tool)
        }?.0
    }

    private static func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true && values.isAliasFile != true &&
            values.isPackage != true && values.isHidden != true
    }

    private static func sort(_ values: Set<AIExportFolderSuggestion>) -> [AIExportFolderSuggestion] {
        values.sorted { lhs, rhs in
            lhs.provider == rhs.provider ? lhs.folder.path < rhs.folder.path : lhs.provider.rawValue < rhs.provider.rawValue
        }
    }
}
