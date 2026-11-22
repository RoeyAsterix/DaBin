import Foundation
import Darwin

/// Reads local metadata through one bounded regular-file descriptor, before
/// any decoder or recovery comparison can allocate from an untrusted file size.
/// Callers keep their own payload limits, path policy and user-facing errors.
enum LocalMetadataReader {
    enum ReadError: Error {
        case invalidLocationOrLimit, notRegularFile, tooLarge, grewBeyondLimit, changed
    }

    static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        var data = Data()
        try scan(url, maximumBytes: maximumBytes, prepare: { data.reserveCapacity($0) }) { chunk in
            data.append(chunk.bindMemory(to: UInt8.self))
        }
        return data
    }

    /// Iterate a stable, bounded file without keeping a second full-size buffer.
    /// Chunks are valid only until the consumer returns.
    @discardableResult
    static func scan(_ url: URL, maximumBytes: Int, prepare: (Int) -> Void = { _ in },
                     consume: (UnsafeRawBufferPointer) throws -> Void) throws -> Int {
        guard url.isFileURL, maximumBytes > 0, maximumBytes < Int.max else {
            throw ReadError.invalidLocationOrLimit
        }
        let descriptor = url.path.withCString { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(descriptor) }
        var before = stat()
        guard Darwin.fstat(descriptor, &before) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size >= 0 else {
            throw ReadError.notRegularFile
        }
        guard before.st_size <= Int64(maximumBytes) else { throw ReadError.tooLarge }
        prepare(Int(before.st_size))
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            // Read one extra byte at the boundary to detect a growing file,
            // without ever extending the returned buffer beyond its budget.
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress, min($0.count, maximumBytes - total + 1))
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if count == 0 { break }
            guard count <= maximumBytes - total else { throw ReadError.grewBeyondLimit }
            try buffer.withUnsafeBytes { bytes in
                try consume(UnsafeRawBufferPointer(rebasing: bytes[..<count]))
            }
            total += count
        }
        var after = stat()
        var current = stat()
        guard Darwin.fstat(descriptor, &after) == 0,
              url.path.withCString({ Darwin.lstat($0, &current) }) == 0,
              current.st_dev == before.st_dev, current.st_ino == before.st_ino,
              current.st_mode & S_IFMT == S_IFREG,
              after.st_size == before.st_size, after.st_size == Int64(total),
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else {
            throw ReadError.changed
        }
        return total
    }
}
