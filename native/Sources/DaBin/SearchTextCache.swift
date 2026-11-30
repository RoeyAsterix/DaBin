import Foundation
import AppKit
import Compression
import CryptoKit
import Darwin

/// Bounded expanded text plus bounded compressed backing. Overflow backing is
/// private, temporary derived data, so eviction never requires folding the full
/// archive again. Neither cache membership nor disk availability affects hits.
// Every entry/link/charge access is under lock; only immutable values and
// Sendable callbacks escape it. Callbacks execute after unlocking, so their
// compression and backing publication cannot nest another cache's lock.
final class SearchTextCache: @unchecked Sendable {
    static let shared = SearchTextCache()
    static let expandedLimit = 8 * 1_024 * 1_024
    private let maximumCost: Int
    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]
    private var first: Entry?
    private var last: Entry?
    private var bytes = 0

    private final class Entry {
        let key: UUID
        let value: PreparedSearchText
        let cost: Int
        let onEvict: (@Sendable (PreparedSearchText) -> Void)?
        weak var previous: Entry?
        var next: Entry?
        init(_ key: UUID, _ value: PreparedSearchText, cost: Int,
             onEvict: (@Sendable (PreparedSearchText) -> Void)?) {
            self.key = key; self.value = value; self.cost = cost; self.onEvict = onEvict
        }
    }

    init(maximumCost: Int = SearchTextCache.expandedLimit) { self.maximumCost = max(0, maximumCost) }

    var retainedBytes: Int { lock.lock(); defer { lock.unlock() }; return bytes }

    func value(for key: UUID) -> PreparedSearchText? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        detach(entry); append(entry)
        return entry.value
    }

    @discardableResult
    func insert(_ value: PreparedSearchText, for key: UUID,
                onEvict: (@Sendable (PreparedSearchText) -> Void)? = nil) -> Bool {
        let cost = value.cost
        guard cost <= maximumCost else { return false }
        var evicted: [Entry] = []
        lock.lock()
        if let existing = entries.removeValue(forKey: key) {
            detach(existing); bytes -= existing.cost
        }
        while bytes + cost > maximumCost, let oldest = first {
            detach(oldest); entries.removeValue(forKey: oldest.key); bytes -= oldest.cost
            evicted.append(oldest)
        }
        let entry = Entry(key, value, cost: cost, onEvict: onEvict)
        entries[key] = entry; append(entry); bytes += cost
        lock.unlock()
        // Compression and file I/O happen outside the expanded-cache lock.
        // A small archive that fits never pays this work during cold search.
        for entry in evicted { entry.onEvict?(entry.value) }
        return true
    }

    func remove(_ key: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries.removeValue(forKey: key) else { return }
        detach(entry); bytes -= entry.cost
    }

    private func detach(_ entry: Entry) {
        if let previous = entry.previous { previous.next = entry.next } else { first = entry.next }
        if let next = entry.next { next.previous = entry.previous } else { last = entry.previous }
        entry.previous = nil; entry.next = nil
    }

    private func append(_ entry: Entry) {
        entry.previous = last
        last?.next = entry
        last = entry
        if first == nil { first = entry }
    }
}

/// Immutable after construction; budget registration/release is synchronized.
final class SearchTextBacking: Sendable {
    private static let maximumSerializedBytes = 16 * 1_024 * 1_024
    private let data: Data?
    let file: URL?
    private let charge: Int
    private let serializedBytes: Int
    private let storedFileBytes: Int
    private let budget: SearchTextBackingBudget

    init?(_ value: PreparedSearchText, budget: SearchTextBackingBudget = .shared) {
        guard value.serializedByteCount > 0, value.serializedByteCount <= Self.maximumSerializedBytes else { return nil }
        let raw = value.serialized()
        guard let compressed = try? (raw as NSData).compressed(using: .lzfse) as Data else { return nil }
        self.budget = budget
        serializedBytes = raw.count
        if budget.reserve(compressed.count) {
            data = compressed; file = nil; charge = compressed.count; storedFileBytes = 0
        } else if let stored = budget.write(compressed) {
            data = nil; file = stored.url; charge = 0; storedFileBytes = stored.bytes
        } else {
            // A full/unwritable temporary volume only drops the optimization.
            // The immutable source remains available for an exact rebuild.
            return nil
        }
    }

    deinit { budget.release(charge, file: file) }

    func read() -> PreparedSearchText? {
        guard let compressed = data ?? file.flatMap({ budget.read($0, expectedBytes: storedFileBytes) }),
              !compressed.isEmpty, serializedBytes > 0,
              serializedBytes <= Self.maximumSerializedBytes else { return nil }
        // Allocate exactly the original serialized size. The decompressor can
        // never allocate based on a corrupt stream's advertised expansion size.
        var raw = Data(count: serializedBytes)
        let decoded = raw.withUnsafeMutableBytes { output in
            compressed.withUnsafeBytes { input in
                compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, serializedBytes,
                    input.bindMemory(to: UInt8.self).baseAddress!, compressed.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard decoded == serializedBytes else { return nil }
        return PreparedSearchText.decode(raw)
    }
}

// All byte/file/directory bookkeeping is under lock. The immutable encryption
// key is only read, and the notification token is assigned during init and
// removed during deinit; its callback enters the same locked cleanup path.
final class SearchTextBackingBudget: @unchecked Sendable {
    static let shared = SearchTextBackingBudget()
    private let limit: Int
    private let diskLimit: Int
    private let fileLimit: Int
    private let key = SymmetricKey(size: .bits256)
    private let lock = NSLock()
    private var bytes = 0
    private var directory: URL?
    private var files: [URL: Int] = [:]
    private var diskBytes = 0
    private var terminationObserver: NSObjectProtocol?

    init(limit: Int = 4 * 1_024 * 1_024, diskLimit: Int = 128 * 1_024 * 1_024, fileLimit: Int = 4_096) {
        self.limit = max(0, limit)
        self.diskLimit = max(0, diskLimit)
        self.fileLimit = max(0, fileLimit)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
                self?.removeOwnedFiles()
            }
    }

    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        removeOwnedFiles()
    }

    func removeOwnedFiles() {
        lock.lock(); defer { lock.unlock() }
        for url in files.keys { Darwin.unlink(url.path) }
        files.removeAll()
        diskBytes = 0
        if let directory, Darwin.rmdir(directory.path) == 0 { self.directory = nil }
    }

    var retainedBytes: Int { lock.lock(); defer { lock.unlock() }; return bytes }
    var retainedDiskBytes: Int { lock.lock(); defer { lock.unlock() }; return diskBytes }
    var retainedFileCount: Int { lock.lock(); defer { lock.unlock() }; return files.count }

    func reserve(_ count: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard count <= limit - bytes else { return false }
        bytes += count
        return true
    }

    func write(_ data: Data) -> (url: URL, bytes: Int)? {
        lock.lock(); defer { lock.unlock() }
        // AES-GCM's combined representation adds a 12-byte nonce and 16-byte tag.
        guard files.count < fileLimit, data.count <= 16 * 1_024 * 1_024,
              diskLimit - diskBytes >= 28, data.count <= diskLimit - diskBytes - 28 else { return nil }
        do {
            guard let ciphertext = try AES.GCM.seal(data, using: key).combined,
                  ciphertext.count <= diskLimit - diskBytes else { return nil }
            if directory == nil {
                let path = FileManager.default.temporaryDirectory
                    .appendingPathComponent("DaBin-search-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                directory = path
            }
            guard let directory else { return nil }
            let url = directory.appendingPathComponent(UUID().uuidString)
            let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard descriptor >= 0 else { return nil }
            var complete = false
            defer {
                Darwin.close(descriptor)
                if !complete { Darwin.unlink(url.path) }
            }
            complete = ciphertext.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < ciphertext.count {
                    let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), ciphertext.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            guard complete else { return nil }
            files[url] = ciphertext.count
            diskBytes += ciphertext.count
            return (url, ciphertext.count)
        } catch { return nil }
    }

    func read(_ url: URL, expectedBytes: Int) -> Data? {
        lock.lock()
        let owned = files[url] == expectedBytes
        lock.unlock()
        guard owned, expectedBytes > 0, expectedBytes <= 16 * 1_024 * 1_024 + 28 else { return nil }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0,
              status.st_mode & S_IFMT == S_IFREG, status.st_size == off_t(expectedBytes) else { return nil }
        var ciphertext = Data(count: expectedBytes)
        let complete = ciphertext.withUnsafeMutableBytes { buffer -> Bool in
            var offset = 0
            while offset < expectedBytes {
                let count = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), expectedBytes - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard complete, Darwin.fstat(descriptor, &status) == 0, status.st_size == off_t(expectedBytes),
              let sealed = try? AES.GCM.SealedBox(combined: ciphertext) else { return nil }
        return try? AES.GCM.open(sealed, using: key)
    }

    func release(_ count: Int, file: URL?) {
        lock.lock(); defer { lock.unlock() }
        bytes -= count
        if let file, let charge = files.removeValue(forKey: file) {
            Darwin.unlink(file.path)
            diskBytes -= charge
        }
        if files.isEmpty, let directory, Darwin.rmdir(directory.path) == 0 {
            self.directory = nil
        }
    }
}
