import Accelerate
import Foundation
import SQLite3

/// Rebuildable, private vectors. No original image or query is stored here.
/// SQLite streams one 2 KB vector at a time, including for large libraries.
actor LocalImageIndex {
    enum IndexError: LocalizedError {
        case unavailable
        var errorDescription: String? { "The local image index could not be read or updated. Rebuild it from Image search options, or check available disk space." }
    }
    private let url: URL
    private var database: OpaquePointer?
    private var opened = false
    init(url: URL) { self.url = url }
    deinit { if let database { sqlite3_close(database) } }
    private func open() throws -> OpaquePointer {
        if let database { return database }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }; throw IndexError.unavailable
        }
        database = handle; opened = true
        guard sqlite3_exec(handle, "PRAGMA secure_delete=ON; CREATE TABLE IF NOT EXISTS vectors (id TEXT PRIMARY KEY, stamp TEXT NOT NULL, vector BLOB NOT NULL)", nil, nil, nil) == SQLITE_OK else { sqlite3_close(handle); database = nil; throw IndexError.unavailable }
        return handle
    }
    private func bind(_ value: String, to statement: OpaquePointer, at position: Int32) {
        _ = value.withCString { sqlite3_bind_text(statement, position, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
    }
    func contains(_ id: UUID, stamp: String) throws -> Bool {
        let db = try open(); var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT stamp FROM vectors WHERE id = ?", -1, &statement, nil) == SQLITE_OK, let statement else { throw IndexError.unavailable }
        defer { sqlite3_finalize(statement) }; bind(id.uuidString, to: statement, at: 1)
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return false }
        guard status == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else { throw IndexError.unavailable }
        return String(cString: value) == stamp
    }
    func insert(_ id: UUID, stamp: String, vector: [Float]) throws {
        try Task.checkCancellation()
        guard vector.count == 512, vector.allSatisfy(\.isFinite) else { throw LocalImageModel.ModelError.invalidAsset }
        let db = try open(); var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO vectors VALUES (?, ?, ?)", -1, &statement, nil) == SQLITE_OK, let statement else { throw IndexError.unavailable }
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, to: statement, at: 1); bind(stamp, to: statement, at: 2)
        _ = vector.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw IndexError.unavailable }
    }
    func matches(_ vector: [Float], eligible: Set<UUID>, limit: Int = 40, threshold: Float = 0.22) throws -> [UUID: Float] {
        guard vector.count == 512 else { return [:] }
        let db = try open(); var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, vector FROM vectors", -1, &statement, nil) == SQLITE_OK, let statement else { throw IndexError.unavailable }
        defer { sqlite3_finalize(statement) }
        var best: [(UUID, Float)] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw IndexError.unavailable }
            try Task.checkCancellation()
            guard let identifier = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: identifier)), eligible.contains(id),
                  sqlite3_column_bytes(statement, 1) == 512*MemoryLayout<Float>.stride,
                  let blob = sqlite3_column_blob(statement, 1) else { continue }
            let values = blob.assumingMemoryBound(to: Float.self)
            var score: Float = 0
            vector.withUnsafeBufferPointer { input in vDSP_dotpr(input.baseAddress!, 1, values, 1, &score, 512) }
            if score.isFinite, score >= threshold {
                best.append((id,score))
                best.sort { $0.1 == $1.1 ? $0.0.uuidString < $1.0.uuidString : $0.1 > $1.1 }
                if best.count > max(1, min(100,limit)) { best.removeLast() }
            }
        }
        return Dictionary(uniqueKeysWithValues: best)
    }
    func prune(keeping ids: Set<UUID>) throws {
        try Task.checkCancellation()
        guard database != nil || FileManager.default.fileExists(atPath: url.path) else { return }
        let db = try open()
        var removed: [String] = []
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT id FROM vectors", -1, &statement, nil) == SQLITE_OK, let statement else { throw IndexError.unavailable }
            defer { sqlite3_finalize(statement) }
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw IndexError.unavailable }
                try Task.checkCancellation()
                if let value = sqlite3_column_text(statement, 0) {
                    let text = String(cString: value)
                    if UUID(uuidString: text).map({ !ids.contains($0) }) ?? true { removed.append(text) }
                }
            }
        }
        for id in removed {
            try Task.checkCancellation()
            var deletion: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM vectors WHERE id = ?", -1, &deletion, nil) == SQLITE_OK, let deletion else { throw IndexError.unavailable }
            defer { sqlite3_finalize(deletion) }
            bind(id, to: deletion, at: 1)
            guard sqlite3_step(deletion) == SQLITE_DONE else { throw IndexError.unavailable }
        }
    }
    func remove() throws {
        if let database { sqlite3_close(database); self.database = nil }
        if opened || FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        opened = false
    }
}
