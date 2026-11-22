import Darwin
import DaBinZstd
import Foundation

/// Positions are measured in decoded bytes, as expected by the rollout line reader.
protocol CodexHistoryInput: AnyObject {
    func read(upToCount count: Int) throws -> Data?
    func offset() throws -> UInt64
    func seek(toOffset offset: UInt64) throws
    func close() throws
    func snapshotLimit() throws -> UInt64
    var checkpointDescriptor: Int32? { get }
}

extension FileHandle: CodexHistoryInput {
    var checkpointDescriptor: Int32? { fileDescriptor }

    func snapshotLimit() throws -> UInt64 {
        var info = stat()
        guard fstat(fileDescriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_size >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        return UInt64(info.st_size)
    }
}

/// A frozen Codex .jsonl.zst can be many gigabytes. Keep the original open descriptor
/// and stream bounded chunks. No conversation content is written to a temporary file.
final class CodexZstdInput: CodexHistoryInput {
    private static let blockSize = 64 * 1024
    private let file: FileHandle
    private let compressedSize: UInt64
    private var decoder: OpaquePointer?
    private var compressed = Data()
    private var compressedPosition = 0
    private var compressedOffset: UInt64 = 0
    private var decodedOffset: UInt64 = 0
    private var endedFrame = false

    init(file: FileHandle) throws {
        self.file = file
        compressedSize = try file.snapshotLimit()
        guard let decoder = ZSTD_createDStream() else { throw CocoaError(.coderInvalidValue) }
        self.decoder = decoder
        // Bound the frame-declared working window independently of total history size.
        guard ZSTD_isError(ZSTD_DCtx_setParameter(decoder, ZSTD_d_windowLogMax, 27)) == 0 else {
            throw Self.invalidData
        }
    }

    deinit {
        if let decoder { ZSTD_freeDStream(decoder) }
    }

    private static var invalidData: NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError, userInfo: [
            NSLocalizedDescriptionKey: "The compressed Codex history is damaged, incomplete, or uses an unsupported compression setting."
        ])
    }

    // Plain-file append fingerprints use pread with logical offsets, which don't identify compressed bytes.
    var checkpointDescriptor: Int32? { nil }

    // Compressed input was bounded at open. Its decompressed length is optional in Zstandard.
    func snapshotLimit() throws -> UInt64 { .max }
    func offset() throws -> UInt64 { decodedOffset }

    func close() throws {
        guard let decoder else { return }
        self.decoder = nil
        ZSTD_freeDStream(decoder)
        try file.close()
    }

    func seek(toOffset target: UInt64) throws {
        guard let decoder else { throw CocoaError(.fileReadUnknown) }
        if target < decodedOffset {
            guard ZSTD_isError(ZSTD_DCtx_reset(decoder, ZSTD_reset_session_only)) == 0 else { throw Self.invalidData }
            compressed.removeAll(keepingCapacity: true)
            compressedPosition = 0
            compressedOffset = 0
            decodedOffset = 0
            endedFrame = false
        }
        while decodedOffset < target {
            let count = Int(min(target - decodedOffset, UInt64(Self.blockSize)))
            guard try read(upToCount: count) != nil else { throw Self.invalidData }
        }
    }

    private func refill() throws {
        guard compressedOffset < compressedSize, compressedPosition == compressed.count else { return }
        let count = Int(min(UInt64(Self.blockSize), compressedSize - compressedOffset))
        var data = Data(count: count)
        let bytes = try data.withUnsafeMutableBytes { buffer in
            while true {
                try Task.checkCancellation()
                let size = pread(file.fileDescriptor, buffer.baseAddress, count, off_t(compressedOffset))
                if size >= 0 { return size }
                if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }
        guard bytes > 0 else { throw Self.invalidData }
        data.count = bytes
        compressed = data
        compressedPosition = 0
        compressedOffset += UInt64(bytes)
    }

    func read(upToCount count: Int) throws -> Data? {
        guard let decoder, count >= 0 else { throw CocoaError(.fileReadUnknown) }
        if count == 0 { return Data() }
        var decoded = Data(count: min(count, Self.blockSize))
        while true {
            try Task.checkCancellation()
            try refill()
            let exhausted = compressedPosition == compressed.count && compressedOffset == compressedSize
            if exhausted && endedFrame { return nil }
            var consumed = 0
            var produced = 0
            let hint = compressed.withUnsafeBytes { source in
                decoded.withUnsafeMutableBytes { destination in
                    var input = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: compressedPosition)
                    var output = ZSTD_outBuffer(dst: destination.baseAddress, size: destination.count, pos: 0)
                    let remaining = ZSTD_decompressStream(decoder, &output, &input)
                    consumed = input.pos - compressedPosition
                    produced = output.pos
                    return remaining
                }
            }
            guard ZSTD_isError(hint) == 0 else { throw Self.invalidData }
            compressedPosition += consumed
            endedFrame = hint == 0
            if produced > 0 {
                decoded.count = produced
                decodedOffset += UInt64(produced)
                return decoded
            }
            guard consumed > 0 || (exhausted && endedFrame) else { throw Self.invalidData }
        }
    }
}
