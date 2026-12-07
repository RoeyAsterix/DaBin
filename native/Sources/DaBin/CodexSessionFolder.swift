import Darwin
import Foundation

/// The selected sessions folder is the only filesystem authority. Paths in a rollout
/// describe Codex outputs and never enter this directory walker.
enum CodexSessionFolder {
    enum ReadError: LocalizedError {
        case activityGrowing

        var errorDescription: String? {
            "Codex is still writing this conversation. DaBin will retry automatically."
        }
    }

    static func defaultLocation(
        configuredHome: String? = ProcessInfo.processInfo.environment["CODEX_HOME"],
        userHome: URL? = getpwuid(getuid())?.pointee.pw_dir.map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) }
    ) -> URL? {
        let standard = userHome?.appendingPathComponent(".codex/sessions", isDirectory: true)
        let configured = configuredHome.flatMap { raw -> URL? in
            if raw.hasPrefix("/") { return URL(fileURLWithPath: raw, isDirectory: true) }
            if raw == "~" { return userHome }
            if raw.hasPrefix("~/") { return userHome?.appendingPathComponent(String(raw.dropFirst(2)), isDirectory: true) }
            return nil
        }?.appendingPathComponent("sessions", isDirectory: true)

        var candidate = configured ?? standard
        // An explicit but missing installation should not hide an existing default.
        // EACCES is different: keep the configured location for the permission panel.
        if let configured, let standard, definitelyMissing(configured), directoryExists(standard) { candidate = standard }
        guard let candidate else { return nil }
        // Resolve an intentionally linked Codex home once at discovery. Subsequent
        // reads keep rejecting substitutions against the selected physical root.
        return canonicalDirectory(candidate) ?? candidate
    }

    private static func definitelyMissing(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) != 0 else { return info.st_mode & S_IFMT != S_IFDIR }
        return errno == ENOENT || errno == ENOTDIR
    }

    private static func directoryExists(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func canonicalDirectory(_ url: URL) -> URL? {
        guard url.isFileURL, directoryExists(url), let path = try? AIWorkExportFolder.workspacePath(url) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func readOnlyLocation(_ url: URL) throws -> URL {
        let fd = try openRoot(url)
        defer { close(fd) }
        let data = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                        includingResourceValuesForKeys: nil, relativeTo: nil)
        var stale = false
        let resolved = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                               relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw CaptureStoreError.invalidOriginal("Choose the current Codex sessions folder.") }
        guard resolved.startAccessingSecurityScopedResource() else {
            throw CaptureStoreError.invalidOriginal("Allow read access to the Codex sessions folder.")
        }
        defer { resolved.stopAccessingSecurityScopedResource() }
        let confirmed = try openRoot(resolved)
        defer { close(confirmed) }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, fstat(confirmed, &after) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino else {
            throw CaptureStoreError.invalidOriginal("The history folder changed. Choose it again.")
        }
        return resolved
    }

    /// Turn an explicitly selected directory into a URL that can authorize the
    /// sessions directory independently, including after the user closes setup.
    static func resolveSelection(_ selected: URL, retainingExistingGrant: Bool = false) throws -> URL {
        guard selected.isFileURL else { throw CaptureStoreError.invalidManagedPath }
        let granted = selected.startAccessingSecurityScopedResource()
        defer { if granted { selected.stopAccessingSecurityScopedResource() } }
        let fd: Int32
        do { fd = try openRoot(selected) }
        catch { throw CaptureStoreError.invalidOriginal("Choose a readable Codex sessions folder. If it’s a link, choose its destination in Finder.") }
        defer { close(fd) }
        if ["sessions", "archived_sessions"].contains(selected.lastPathComponent) {
            return retainingExistingGrant ? selected : try readOnlyLocation(selected)
        }

        // A grant for a day does not include its parent. Direct the next selection
        // to the actual history root instead of treating a partial archive as complete.
        var parent = selected.deletingLastPathComponent()
        for depth in 1...3 {
            if ["sessions", "archived_sessions"].contains(parent.lastPathComponent) {
                let pieces = Array(selected.pathComponents.suffix(depth))
                var date: [String] = []
                for piece in pieces where isDateDirectory(piece, under: date) { date.append(piece) }
                if date == pieces {
                    throw CaptureStoreError.invalidOriginal("Choose the whole Codex history folder at " + parent.path + ".")
                }
            }
            parent.deleteLastPathComponent()
        }
        // Probe only the two standard relative locations. A child symlink can
        // point outside a parent grant, so keep the same no-follow traversal as import.
        for relative in [".codex/sessions", "sessions"] {
            let child = selected.appendingPathComponent(relative, isDirectory: true)
            guard let directory = try? openRoot(child) else { continue }
            close(directory)
            do { return try readOnlyLocation(child) }
            catch { throw CaptureStoreError.invalidOriginal("Choose the sessions folder directly at " + child.path + ".") }
        }
        // A previously bookmarked custom history can be empty after the user
        // archives chats. Its stored working grant remains the source of authority.
        if retainingExistingGrant { return selected }
        // For a new custom location, stop at the first rollout in a supported layout.
        var evidence: [Entry] = []
        try collect(in: fd, date: [], since: nil, result: &evidence, firstOnly: true)
        guard !evidence.isEmpty else {
            throw CaptureStoreError.invalidOriginal("Choose the Codex sessions folder or the Codex home containing it.")
        }
        return try readOnlyLocation(selected)
    }

    struct Entry: Hashable, Sendable {
        let relativePath: String
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        var isCompressed: Bool { relativePath.hasSuffix(".jsonl.zst") }

        func canResume(after previous: Entry) -> Bool {
            !isCompressed && relativePath == previous.relativePath && device == previous.device && inode == previous.inode && size > previous.size
        }

        fileprivate init(path: String, info: stat) {
            relativePath = path
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// Older conversations can resume months later. Only a file's own modification
    /// time can rule it out here; the reader applies the exact cutoff to each turn.
    static func entries(in root: URL, since: Date?) throws -> [Entry] {
        try Task.checkCancellation()
        let rootFD = try openRoot(root)
        defer { close(rootFD) }
        var result: [Entry] = []
        try collect(in: rootFD, date: [], since: since, result: &result)
        return result.sorted { $0.relativePath < $1.relativePath }
    }

    @discardableResult
    static func read(_ entry: Entry, in root: URL, workspace: String, since: Date?, until: Date? = nil,
                     resumeAt checkpoint: CodexRolloutReader.Checkpoint? = nil, threadIDs: Set<String>? = nil,
                     threadTitles: [String: String] = [:], allowRelocated: Bool = false,
                     onFollowingPrompt: ([UUID], String) async throws -> Void = { _, _ in },
                     onReceipt: (AIWorkReceipt) async throws -> Void) async throws -> CodexRolloutReader.Checkpoint? {
        let file = try openEntry(entry, in: root)
        defer { try? file.close() }
        return try await CodexRolloutReader.read(file: file, workspace: workspace, since: since, until: until, resumeAt: checkpoint,
                                                 threadIDs: threadIDs, threadTitles: threadTitles, allowRelocated: allowRelocated,
                                                 onFollowingPrompt: onFollowingPrompt, onReceipt: onReceipt)
    }

    /// Reads only one selected conversation, including its still-open or interrupted turns.
    /// Capture cards and Codex's local history are untouched.
    static func visibleMessages(in root: URL, workspace: String, threadID: String,
                                since: Date?, until: Date? = nil) async throws -> [CodexVisibleMessage] {
        let entries = try entries(in: root, since: nil)
        var result = CodexVisibleHistory()
        var found = false
        for entry in entries {
            try Task.checkCancellation()
            let file: CodexHistoryInput
            do { file = try openEntry(entry, in: root) }
            catch is CancellationError { throw CancellationError() }
            catch { continue } // A different conversation may have been removed or archived.
            defer { try? file.close() }
            // Establish ownership before parsing the body. A damaged compressed
            // header elsewhere in the history must not break this selected chat.
            // Once a header identifies the chosen thread, body errors stay explicit.
            do {
                guard try CodexRolloutReader.owner(file: file)?.thread == threadID else { continue }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
            try file.seek(toOffset: 0)
            if try CodexRolloutReader.readVisible(file: file, workspace: workspace, threadID: threadID,
                                                  since: since, until: until, allowRelocated: true, into: &result) {
                found = true
            }
        }
        try Task.checkCancellation()
        guard found else {
            throw CaptureStoreError.invalidOriginal("This chat could not be found in the connected Codex history.")
        }
        return result.chronological
    }

    static func workspace(of entry: Entry, in root: URL) throws -> String? {
        try owner(of: entry, in: root)?.workspace
    }

    static func owner(of entry: Entry, in root: URL) throws -> (workspace: String, thread: String)? {
        let file = try openEntry(entry, in: root)
        defer { try? file.close() }
        return try CodexRolloutReader.owner(file: file)
    }

    static func projectChat(_ entry: Entry, in root: URL) throws -> (String, CodexProjectCatalog.Chat)? {
        let file = try openEntry(entry, in: root)
        defer { try? file.close() }
        guard let info = try CodexRolloutReader.chatInfo(file: file) else { return nil }
        let modified = Double(entry.modifiedSeconds) + Double(entry.modifiedNanoseconds) / 1_000_000_000
        return (info.workspace, CodexProjectCatalog.Chat(id: info.id, title: info.title,
                updatedAt: Date(timeIntervalSince1970: modified)))
    }

    static func verifyMembershipEntry(_ entry: Entry, in root: URL) throws {
        let file = try openEntry(entry, in: root, exact: true)
        try file.close()
    }

    static func additionalWorkspaces(of entry: Entry, in root: URL) throws -> Set<String> {
        let file = try openEntry(entry, in: root, exact: true)
        defer { try? file.close() }
        return try CodexRolloutReader.additionalWorkspaces(file: file)
    }

    private static func openEntry(_ entry: Entry, in root: URL, exact: Bool = false) throws -> CodexHistoryInput {
        try Task.checkCancellation()
        let parts = entry.relativePath.components(separatedBy: "/")
        guard let name = parts.last, isRollout(name), parts.count == 1 || parts.count == 4 else {
            throw CaptureStoreError.invalidManagedPath
        }
        var date: [String] = []
        var directory = try openRoot(root)
        defer { close(directory) }
        for component in parts.dropLast() {
            guard isDateDirectory(component, under: date) else { throw CaptureStoreError.invalidManagedPath }
            let next = openat(directory, component, directoryFlags)
            guard next >= 0 else { throw posixError() }
            close(directory)
            directory = next
            date.append(component)
        }

        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw posixError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError() }
        // An append to this file while it is open is normal. An atomic replacement
        // gets a fresh inventory entry, keeping the read tied to the enumerated inode.
        guard info.st_mode & S_IFMT == S_IFREG, info.st_dev == entry.device, info.st_ino == entry.inode else {
            throw CaptureStoreError.invalidOriginal("The Codex activity file changed during import.")
        }
        if exact, Entry(path: entry.relativePath, info: info) != entry {
            // Membership hints must still reject stale bytes. Growth of the
            // same plain rollout is normal live activity, not a failed original.
            // Replacements, same-size/shrinking writes and compressed revisions
            // retain their errors. No stale membership result is accepted here.
            if !entry.isCompressed, info.st_size > entry.size { throw ReadError.activityGrowing }
            throw CaptureStoreError.invalidOriginal("The Codex activity file changed during import.")
        }
        if entry.isCompressed { return try CodexZstdInput(file: file) }
        return file
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    private static func openRoot(_ root: URL) throws -> Int32 {
        guard root.isFileURL, root.path.hasPrefix("/") else { throw CaptureStoreError.invalidManagedPath }
        let fd = open(expandingSystemAlias(root.path), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw posixError() }
        return fd
    }

    static func expandingSystemAlias(_ path: String) -> String {
        let component = path.split(separator: "/", maxSplits: 1).first
        if path.hasPrefix("/"), component == "var" || component == "tmp" || component == "etc" { return "/private" + path }
        return path
    }

    private static func collect(in directory: Int32, date: [String], since: Date?,
                                result: inout [Entry], firstOnly: Bool = false) throws {
        let duplicate = dup(directory)
        guard duplicate >= 0 else { throw posixError() }
        guard let stream = fdopendir(duplicate) else {
            let error = posixError()
            close(duplicate)
            throw error
        }
        defer { closedir(stream) }

        while true {
            try Task.checkCancellation()
            errno = 0
            guard let item = readdir(stream) else {
                if errno != 0 { throw posixError() }
                return
            }
            let length = Int(item.pointee.d_namlen)
            let name = withUnsafeBytes(of: &item.pointee.d_name) { String(bytes: $0.prefix(length), encoding: .utf8) }
            guard let name else { continue }
            if (date.isEmpty || date.count == 3) && isRollout(name) {
                var info = stat()
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT { continue } // May be archived while enumerating.
                    throw posixError()
                }
                guard info.st_mode & S_IFMT == S_IFREG else { continue }
                if let since, Double(info.st_mtimespec.tv_sec) + 1 < since.timeIntervalSince1970 { continue }
                result.append(Entry(path: (date + [name]).joined(separator: "/"), info: info))
                if firstOnly { return }
            } else if isDateDirectory(name, under: date) {
                let child = openat(directory, name, directoryFlags)
                guard child >= 0 else {
                    if errno == ENOENT || errno == ENOTDIR || errno == ELOOP { continue }
                    throw posixError()
                }
                defer { close(child) }
                try collect(in: child, date: date + [name], since: since, result: &result, firstOnly: firstOnly)
                if firstOnly, !result.isEmpty { return }
            }
        }
    }

    private static func isRollout(_ name: String) -> Bool {
        let suffix = name.hasSuffix(".jsonl.zst") ? ".jsonl.zst" : ".jsonl"
        return name.hasPrefix("rollout-") && name.hasSuffix(suffix) && name.utf8.count > "rollout-".utf8.count + suffix.utf8.count
            && !name.contains("/") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func isDateDirectory(_ name: String, under parent: [String]) -> Bool {
        guard parent.count < 3, name.utf8.count == (parent.isEmpty ? 4 : 2),
              name.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(name), number > 0 else { return false }
        if parent.isEmpty { return true }
        if parent.count == 1 { return number <= 12 }
        guard let year = Int(parent[0]), let month = Int(parent[1]) else { return false }
        switch month {
        case 2:
            let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
            return number <= (leap ? 29 : 28)
        case 4, 6, 9, 11: return number <= 30
        default: return number <= 31
        }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
