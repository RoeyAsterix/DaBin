import CryptoKit
import Foundation

/// Transient picker data derived only from the history folder the user granted.
struct CodexProjectCatalog: Sendable {
    struct Chat: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let updatedAt: Date
    }

    struct Project: Identifiable, Hashable, Sendable {
        let workspace: String
        let chats: [Chat]
        var id: String { workspace }
        var name: String { workspace == "/" ? "/" : (workspace as NSString).lastPathComponent }
    }

    struct Rollout: Sendable {
        let workspace: String
        let threadID: String
        let updatedAt: Date
        let entry: CodexSessionFolder.Entry
    }

    let projects: [Project]
    let unreadableFiles: Int
    var rollouts: [Rollout] = []

    private enum MembershipResult {
        case matching, elsewhere, unreadable
    }

    /// Primary rows come directly from session headers. Additional membership
    /// comes only from scoped records inside the user's granted history folder.
    func discoverMovedChats(for workspace: String, in directory: URL, selected: Set<String>,
                            membership: CodexSessionMembership = .shared,
                            onChat: @MainActor (Chat) -> Void) async throws -> Int {
        var known = Set(projects.first(where: { $0.workspace == workspace })?.chats.map(\.id) ?? [])
        let candidates = rollouts.filter { $0.workspace != workspace && !known.contains($0.threadID) }
            .sorted { first, second in
                if selected.contains(first.threadID) != selected.contains(second.threadID) {
                    return selected.contains(first.threadID)
                }
                return first.updatedAt > second.updatedAt
            }
        var unreadable = 0
        // Each scan can open a compressed stream. Keep only three in flight and
        // deliver results in the same priority order, even for duplicated rollouts.
        let limit = 3
        for start in stride(from: 0, to: candidates.count, by: limit) {
            try Task.checkCancellation()
            let pending = candidates[start..<min(start + limit, candidates.count)].filter { !known.contains($0.threadID) }
            let results = try await withThrowingTaskGroup(of: (Int, MembershipResult).self) { group in
                for (index, candidate) in pending.enumerated() {
                    group.addTask(priority: .utility) {
                        do {
                            let paths = try await membership.additionalWorkspaces(for: candidate.entry, in: directory)
                            return (index, paths.contains(workspace) ? .matching : .elsewhere)
                        } catch is CancellationError { throw CancellationError() }
                        catch { return (index, .unreadable) }
                    }
                }
                var ordered = Array(repeating: MembershipResult.elsewhere, count: pending.count)
                for try await (index, result) in group { ordered[index] = result }
                return ordered
            }
            for (candidate, result) in zip(pending, results) where !known.contains(candidate.threadID) {
                try Task.checkCancellation()
                switch result {
                case .matching:
                    known.insert(candidate.threadID)
                    // A foreign header title can contain a prompt from another project.
                    let title = String(localized: "Moved chat") + " · " + String(candidate.threadID.suffix(8))
                    await onChat(Chat(id: candidate.threadID, title: title, updatedAt: candidate.updatedAt))
                case .unreadable: unreadable += 1
                case .elsewhere: continue
                }
            }
        }
        try Task.checkCancellation()
        return unreadable
    }

    static func discover(in directory: URL) async throws -> Self {
        try await discover(in: directory, headers: .shared)
    }

    static func discover(in directory: URL, headers: CodexCatalogHeaders) async throws -> Self {
        try await discover(in: directory, headers: headers, modifiedSince: nil, limit: nil)
    }

    static func recent(in directory: URL, headers: CodexCatalogHeaders, now: Date = Date()) async throws -> Self {
        try await discover(in: directory, headers: headers,
                           modifiedSince: now.addingTimeInterval(-30 * 86_400), limit: 400)
    }

    private static func discover(in directory: URL, headers: CodexCatalogHeaders,
                                 modifiedSince: Date?, limit: Int?) async throws -> Self {
        let records = try await headers.load(in: directory, modifiedSince: modifiedSince, limit: limit)
        var grouped: [String: [String: Chat]] = [:]
        var rollouts: [Rollout] = []
        var unreadable = 0
        for (entry, header) in records {
            try Task.checkCancellation()
            switch header {
            case let .chat(workspace, chat):
                rollouts.append(Rollout(workspace: workspace, threadID: chat.id, updatedAt: chat.updatedAt, entry: entry))
                if let previous = grouped[workspace]?[chat.id], previous.updatedAt >= chat.updatedAt { continue }
                grouped[workspace, default: [:]][chat.id] = chat
            case .unreadable:
                unreadable += 1
            case .excluded:
                continue
            }
        }
        try Task.checkCancellation()
        let projects = grouped.map { workspace, byID in
            Project(workspace: workspace, chats: byID.values.sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id < $1.id
            })
        }.sorted {
            let first = $0.chats.first?.updatedAt ?? .distantPast
            let second = $1.chats.first?.updatedAt ?? .distantPast
            if first != second { return first > second }
            return $0.workspace < $1.workspace
        }
        return Self(projects: projects, unreadableFiles: unreadable, rollouts: rollouts)
    }
}

/// Re-enumerate the authorized tree on every visit, and reuse headers only for
/// unchanged file identities. Keep transient chat names for one folder in memory.
actor CodexCatalogHeaders {
    enum Header: Sendable {
        case chat(String, CodexProjectCatalog.Chat)
        case excluded
        case unreadable
    }

    static let shared = CodexCatalogHeaders()
    private typealias Entry = CodexSessionFolder.Entry
    private let read: @Sendable (CodexSessionFolder.Entry, URL) throws -> (String, CodexProjectCatalog.Chat)?
    private var cachedDirectory: String?
    private var cached: [Entry: Header] = [:]
    private var latestRequest = UUID()

    init(read: @escaping @Sendable (CodexSessionFolder.Entry, URL) throws -> (String, CodexProjectCatalog.Chat)? = {
        try CodexSessionFolder.projectChat($0, in: $1)
    }) {
        self.read = read
    }

    func load(in directory: URL, modifiedSince: Date? = nil, limit: Int? = nil) async throws -> [(CodexSessionFolder.Entry, Header)] {
        let request = UUID()
        latestRequest = request
        let found = try CodexSessionFolder.entries(in: directory, since: modifiedSince)
        let entries = limit.map { limit in
            Array(found.sorted {
                if $0.modifiedSeconds != $1.modifiedSeconds { return $0.modifiedSeconds > $1.modifiedSeconds }
                if $0.modifiedNanoseconds != $1.modifiedNanoseconds { return $0.modifiedNanoseconds > $1.modifiedNanoseconds }
                return $0.relativePath < $1.relativePath
            }.prefix(limit))
        } ?? found
        let location = directory.standardizedFileURL.path
        var records: [Entry: Header] = [:]
        var changed: [Entry] = []
        for entry in entries {
            if cachedDirectory == location, let header = cached[entry] {
                records[entry] = header
            } else {
                changed.append(entry)
            }
        }

        let read = self.read
        // A few workers overlap reads and decompression without opening the whole history at once.
        let workers = 4
        try await withThrowingTaskGroup(of: [(Entry, Header)].self) { group in
            for index in 0..<min(workers, changed.count) {
                let batch = stride(from: index, to: changed.count, by: workers).map { changed[$0] }
                group.addTask {
                    try batch.map { entry in
                        try Task.checkCancellation()
                        return try autoreleasepool {
                            do {
                                if let (workspace, chat) = try read(entry, directory) { return (entry, .chat(workspace, chat)) }
                                return (entry, .excluded)
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                return (entry, .unreadable)
                            }
                        }
                    }
                }
            }
            for try await batch in group {
                for (entry, header) in batch { records[entry] = header }
            }
        }
        try Task.checkCancellation()
        if latestRequest == request {
            cachedDirectory = location
            // A writer can finish an incomplete header after we read it.
            cached = records.filter { _, header in
                if case .unreadable = header { return false }
                return true
            }
        }
        return entries.compactMap { entry in records[entry].map { (entry, $0) } }
    }
}

/// Retain completed exchange dates independently of delivered files, including discussion-only
/// turns. A file keeps its type and revision dates so a range can match any saved version.
struct CodexChatInventory: Codable, Sendable {
    struct File: Codable, Sendable {
        let type: AIWorkFileType
        let dates: [Date]
    }

    struct Counts {
        let total: Int
        let inDateRange: Int
        let matching: Int

        var description: String {
            if total == 0 { return "No deliverables found" }
            if inDateRange == 0 { return "Outside the import date range" }
            if matching == 0 { return "Filtered by file type" }
            let count = matching == 1 ? "1 file" : "\(matching) files"
            return matching == total ? count : "Matches \(matching) of \(total) files"
        }
    }

    struct ExchangeCounts {
        let total: Int
        let matching: Int
    }

    let files: [File]
    let exchangeDates: [Date]

    /// The receipt reader admits only completed, scoped exchanges with a source date.
    /// File modification times, unfinished turns and undated records cannot establish a match.
    func exchangeCounts(since: Date?, until: Date? = nil) -> ExchangeCounts {
        let window = CodexImportWindow(since: since, until: until)
        return ExchangeCounts(total: exchangeDates.count,
                              matching: exchangeDates.reduce(0) { $0 + (window.contains($1) ? 1 : 0) })
    }

    func counts(since: Date?, until: Date? = nil, types: Set<AIWorkFileType>?) -> Counts {
        var dated = 0
        var matching = 0
        let window = CodexImportWindow(since: since, until: until)
        for file in files where file.dates.contains(where: { window.contains($0) }) {
            dated += 1
            if types?.contains(file.type) != false { matching += 1 }
        }
        return Counts(total: files.count, inDateRange: dated, matching: matching)
    }

    private struct Record: Codable {
        let schemaVersion: Int
        let fingerprint: String
        let inventory: CodexChatInventory
    }

    static var cacheDirectory: URL? {
        guard Bundle.main.bundleIdentifier == "com.dabin.mac" else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DaBin/CodexDeliverables-v4", isDirectory: true)
    }

    static func read(thread: String, workspace: String, in root: URL, entries: [CodexSessionFolder.Entry],
                     cache: URL? = cacheDirectory) async throws -> Self {
        guard !entries.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        let entries = entries.sorted { $0.relativePath < $1.relativePath }
        for entry in entries { try CodexSessionFolder.verifyMembershipEntry(entry, in: root) }
        let cached: (url: URL, fingerprint: String)? = try cache.flatMap { directory in
            guard (try? OriginalFileStorage.ensurePrivateDirectory(directory)) != nil else { return nil }
            let rootPath = try AIWorkExportFolder.workspacePath(root)
            let key = CodexCacheDigest.filename([rootPath, workspace, thread])
            let fingerprint = CodexCacheDigest.filename(entries.flatMap { entry in
                [entry.relativePath, String(entry.device), String(entry.inode), String(entry.size),
                 String(entry.modifiedSeconds), String(entry.modifiedNanoseconds), String(entry.changedSeconds), String(entry.changedNanoseconds)]
            })
            return (directory.appendingPathComponent(key), fingerprint)
        }
        if let cached, let bytes = try? LocalMetadataReader.read(cached.url, maximumBytes: 8 * 1024 * 1024),
           let record = try? JSONDecoder().decode(Record.self, from: bytes), record.schemaVersion == 4,
           record.fingerprint == cached.fingerprint {
            return record.inventory
        }

        var datesByPath: [String: Set<Date>] = [:]
        var datesByTurn: [String: Date] = [:]
        for entry in entries {
            try await CodexSessionFolder.read(entry, in: root, workspace: workspace, since: nil,
                                             threadIDs: [thread], allowRelocated: true) { receipt in
                if let previous = datesByTurn[receipt.turnID] {
                    guard previous == receipt.occurredAt else {
                        throw CaptureStoreError.invalidOriginal("Two local copies of this chat disagree about an exchange date.")
                    }
                } else {
                    guard datesByTurn.count < 100_000 else {
                        throw CaptureStoreError.invalidOriginal("This chat has too many exchanges to preview its import dates.")
                    }
                    datesByTurn[receipt.turnID] = receipt.occurredAt
                }
                for output in receipt.deliverableOutputs {
                    datesByPath[output.path, default: []].insert(receipt.occurredAt)
                }
            }
        }
        try Task.checkCancellation()
        for entry in entries { try CodexSessionFolder.verifyMembershipEntry(entry, in: root) }
        let result = Self(files: datesByPath.map { path, dates in
            File(type: AIWorkFileType.type(for: path), dates: dates.sorted())
        }, exchangeDates: datesByTurn.values.sorted())
        if let cached, let data = try? JSONEncoder().encode(Record(schemaVersion: 4, fingerprint: cached.fingerprint, inventory: result)) {
            try? data.write(to: cached.url, options: .atomic)
        }
        return result
    }
}

/// Keep the established lowercase SHA-256 cache names without constructing a
/// Foundation formatter for every byte on each history lookup.
enum CodexCacheDigest {
    private static let hexPairs = (0..<256).map { String(format: "%02x", $0) }

    static func filename(_ fields: [String]) -> String {
        let data = Data(fields.joined(separator: "\u{0}").utf8)
        return SHA256.hash(data: data).map { hexPairs[Int($0)] }.joined()
    }
}
