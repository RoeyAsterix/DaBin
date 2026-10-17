import CryptoKit
import Darwin
import Foundation

/// Existing generated files can contain arbitrarily large outside edits.
/// Keep their stable identity and streamed digest instead of their full bytes.
/// The caller still validates managed paths and coordinates each replacement.
struct GeneratedFileSnapshot: Equatable {
    private struct Identity: Equatable {
        let device: Int64
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64
    }
    private let identity: Identity
    let byteCount: Int64
    let sha256: String

    static func inspectIfPresent(_ url: URL) throws -> GeneratedFileSnapshot? {
        guard let before = try currentIdentity(url) else { return nil }
        let verification = try OriginalFileStorage.verify(url)
        guard try currentIdentity(url) == before, verification.byteCount == before.size else { throw changed() }
        return GeneratedFileSnapshot(identity: before, byteCount: verification.byteCount, sha256: verification.sha256)
    }

    func matches(_ bytes: Data) -> Bool {
        byteCount == Int64(bytes.count) && sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Only JSON decoding needs a complete buffer. Reuse the established
    /// metadata budget; larger outside files remain eligible for preservation.
    func metadataIfWithinLimit(at url: URL, maximumBytes: Int) throws -> Data? {
        guard maximumBytes > 0 && maximumBytes < Int.max else { throw LocalMetadataReader.ReadError.invalidLocationOrLimit }
        guard byteCount <= Int64(maximumBytes) else { return nil }
        let bytes = try LocalMetadataReader.read(url, maximumBytes: maximumBytes)
        guard try Self.currentIdentity(url) == identity, matches(bytes) else { throw Self.changed() }
        return bytes
    }

    static func require(_ expected: GeneratedFileSnapshot?, at url: URL) throws {
        guard let expected else {
            guard try currentIdentity(url) == nil else { throw changed() }
            return
        }
        // Reject an appearing/replaced/growing entry before reading its body.
        guard try currentIdentity(url) == expected.identity else { throw changed() }
        guard try inspectIfPresent(url) == expected else { throw changed() }
    }

    /// FileManager copies without overwriting the unique destination; existing
    /// verification streams at most 1 MiB per chunk. Verify both byte streams
    /// and the source identity before a caller is allowed to replace it.
    func preserve(from source: URL, to destination: URL) throws {
        try Self.require(self, at: source)
        try FileManager.default.copyItem(at: source, to: destination)
        let copied = try Self.inspectIfPresent(destination)
        guard copied?.byteCount == byteCount, copied?.sha256 == sha256 else { throw Self.changed() }
        try Self.require(self, at: source)
        // Failure leaves the original and any new recovery copy untouched.
        // A pathname alone is never authority to delete an interrupted copy.
    }

    private static func currentIdentity(_ url: URL) throws -> Identity? {
        guard url.isFileURL else { throw CaptureStoreError.invalidManagedPath }
        var entry = stat()
        guard url.path.withCString({ Darwin.lstat($0, &entry) }) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard entry.st_mode & S_IFMT == S_IFREG, entry.st_size >= 0 else {
            throw CaptureStoreError.invalidOriginal("The generated archive path is not a regular file. Its existing entry was preserved.")
        }
        return Identity(device: Int64(entry.st_dev), inode: UInt64(entry.st_ino), size: Int64(entry.st_size),
            modifiedSeconds: Int64(entry.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(entry.st_mtimespec.tv_nsec),
            changedSeconds: Int64(entry.st_ctimespec.tv_sec), changedNanoseconds: Int64(entry.st_ctimespec.tv_nsec))
    }

    private static func changed() -> CaptureStoreError {
        .invalidOriginal("A generated archive file changed during refresh. Its existing bytes were preserved; retry after finishing the outside edit.")
    }
}
