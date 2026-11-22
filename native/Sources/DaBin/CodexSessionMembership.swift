import Darwin
import Foundation

/// Cached routing hints for sessions that changed workspace. The actual import and original-chat
/// reader independently verify the owning thread, active turn and workspace before using any text.
actor CodexSessionMembership {
    static let shared: CodexSessionMembership = {
        let live = Bundle.main.bundleIdentifier == "com.dabin.mac"
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        return CodexSessionMembership(directory: live ? caches?.appendingPathComponent("DaBin/CodexMembership-v1") : nil)
    }()

    private struct ResultRecord: Codable {
        let stamp: String
        let workspaces: Set<String>
    }

    private struct Key: Hashable {
        let location: String
        let stamp: String
    }

    private struct Flight {
        let id: UUID
        let work: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Set<String>, Error>]
    }

    private let directory: URL?
    private let scan: @Sendable (CodexSessionFolder.Entry, URL) throws -> Set<String>
    private var records: [String: ResultRecord] = [:]
    private var flights: [Key: Flight] = [:]

    init(directory: URL? = nil,
         scan: @escaping @Sendable (CodexSessionFolder.Entry, URL) throws -> Set<String> = {
             try CodexSessionFolder.additionalWorkspaces(of: $0, in: $1)
         }) {
        self.directory = directory
        self.scan = scan
    }

    func additionalWorkspaces(for entry: CodexSessionFolder.Entry, in root: URL) async throws -> Set<String> {
        try Task.checkCancellation()
        // A stale entry or a revoked folder grant cannot retrieve previously scanned metadata.
        try CodexSessionFolder.verifyMembershipEntry(entry, in: root)
        let canonicalRoot = try AIWorkExportFolder.workspacePath(root)
        let location = CodexCacheDigest.filename([canonicalRoot, entry.relativePath, String(entry.device), String(entry.inode)])
        let stamp = "\(entry.size):\(entry.modifiedSeconds):\(entry.modifiedNanoseconds):\(entry.changedSeconds):\(entry.changedNanoseconds)"
        let key = Key(location: location, stamp: stamp)
        if let record = records[location], record.stamp == stamp { return record.workspaces }
        if let record = readRecord(key) {
            records[location] = record
            return record.workspaces
        }

        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if flights[key] != nil {
                    flights[key]?.waiters[waiter] = continuation
                    return
                }
                let id = UUID()
                let scan = self.scan
                let work = Task.detached(priority: .utility) {
                    let result = Result { () throws -> Set<String> in
                        let workspaces = try scan(entry, root)
                        try Task.checkCancellation()
                        try CodexSessionFolder.verifyMembershipEntry(entry, in: root)
                        return workspaces
                    }
                    await self.finish(key, id: id, result: result)
                }
                flights[key] = Flight(id: id, work: work, waiters: [waiter: continuation])
            }
        } onCancel: {
            Task { await self.cancel(waiter, key: key) }
        }
    }

    private func cancel(_ waiter: UUID, key: Key) {
        guard let continuation = flights[key]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if flights[key]?.waiters.isEmpty == true { flights.removeValue(forKey: key)?.work.cancel() }
    }

    private func finish(_ key: Key, id: UUID, result: Result<Set<String>, Error>) {
        guard flights[key]?.id == id, let flight = flights.removeValue(forKey: key) else { return }
        if case let .success(workspaces) = result {
            let record = ResultRecord(stamp: key.stamp, workspaces: workspaces)
            records[key.location] = record
            if let directory {
                // Directory owner access also protects intermediate files created by the atomic rename.
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
                let file = directory.appendingPathComponent(key.location)
                if privateCacheDirectory(directory), let bytes = try? JSONEncoder().encode(record) {
                    do {
                        try bytes.write(to: file, options: .atomic)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                    } catch { /* Cache failures do not affect the authorized source result. */ }
                }
            }
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }

    private func privateCacheDirectory(_ directory: URL) -> Bool {
        var info = stat()
        return lstat(directory.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    private func readRecord(_ key: Key) -> ResultRecord? {
        guard let directory, privateCacheDirectory(directory) else { return nil }
        let file = directory.appendingPathComponent(key.location)
        guard
              let bytes = try? LocalMetadataReader.read(file, maximumBytes: 1024 * 1024),
              let record = try? JSONDecoder().decode(ResultRecord.self, from: bytes),
              record.stamp == key.stamp, record.workspaces.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= 4096 })
        else { return nil }
        return record
    }
}

/// Discard the body of long tool/message rows while reading their surrounding newline-delimited
/// control records. Only complete metadata rows are decoded and passed to the scope validator.
enum CodexMembershipRows {
    private static let maximumControlBytes = 1024 * 1024
    private static let ordinary = try! NSRegularExpression(pattern:
        #"^\{"timestamp":"[0-9T:.Z+\-]{1,48}",(?:"ordinal":[0-9]{1,20},)?"type":"(?:response_item|token_usage_record|compacted|world_state|inter_agent_communication_metadata|event_msg","payload":\{"type":"(?:item_completed|token_count|agent_message|user_message|patch_apply_end))""#)

    static func scan(_ file: CodexHistoryInput, consume: ([String: Any]?) throws -> Bool) throws -> Bool {
        var row = Data()
        var skipping = false
        var uncertain = false
        var examined = false
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            let keepGoing = try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> Bool in
                guard let address = raw.baseAddress else { return true }
                var start = 0
                while start < raw.count {
                    let found = memchr(address.advanced(by: start), 10, raw.count - start)
                    let end = found.map { address.distance(to: $0) } ?? raw.count
                    let segment = UnsafeRawBufferPointer(rebasing: raw[start..<end])
                    if !skipping {
                        if !examined && row.count + segment.count >= 2048 {
                            examined = true
                            var prefix = Data(row.prefix(240))
                            prefix.append(contentsOf: segment.prefix(240 - prefix.count))
                            let text = String(decoding: prefix, as: UTF8.self)
                            skipping = ordinary.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                        }
                        if !skipping, row.count + segment.count > maximumControlBytes {
                            skipping = true
                            uncertain = true
                        }
                        if !skipping { row.append(contentsOf: segment) }
                    }
                    guard found != nil else { break }
                    let keep = try autoreleasepool {
                        if uncertain { return try consume(nil) }
                        if skipping { return true }
                        let parsed = (try? JSONSerialization.jsonObject(with: row)) as? [String: Any]
                        return try consume(parsed)
                    }
                    if !keep { return false }
                    start = end + 1
                    row.removeAll(keepingCapacity: true)
                    skipping = false
                    uncertain = false
                    examined = false
                }
                return true
            }
            if !keepGoing { return false }
        }
        // The writer can still append to an unfinished last row. A changed file stamp invalidates this result.
        return true
    }
}
