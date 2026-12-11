import CryptoKit
import Darwin
import Foundation

/// Only the user-selected export folder is opened. Paths inside a receipt are descriptive metadata.
enum AIWorkExportFolder {
    static let suffix = ".dabin-ai.json"

    struct Revision: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        fileprivate init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// The exporter uses POSIX realpath, including macOS's /private prefix. Foundation
    /// removes that prefix from /tmp and /var, so a URL.path comparison can drop valid turns.
    static func workspacePath(_ folder: URL) throws -> String {
        guard folder.isFileURL, let path = realpath(folder.path, nil) else {
            throw CaptureStoreError.invalidOriginal("Choose an existing Codex workspace.")
        }
        defer { free(path) }
        return FileManager.default.string(withFileSystemRepresentation: path, length: strlen(path))
    }

    static func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") && $0.hasSuffix(suffix) }.sorted()
    }

    private static func openDirectory(_ folder: URL) throws -> Int32 {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(.EACCES) }
        return directory
    }

    static func revisions(in folder: URL) throws -> [(name: String, revision: Revision?)] {
        let directory = try openDirectory(folder)
        defer { close(directory) }
        return try entries(in: folder).map { name in
            try Task.checkCancellation()
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { return (name, nil) }
            return (name, Revision(info))
        }
    }

    static func receipt(named name: String, in folder: URL, revision: Revision? = nil) throws -> AIWorkReceipt {
        guard name == (name as NSString).lastPathComponent, name.hasSuffix(suffix) else {
            throw CaptureStoreError.invalidManagedPath
        }
        let directory = try openDirectory(folder)
        defer { close(directory) }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CaptureStoreError.invalidOriginal("Could not read the activity file.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= AIWorkReceipt.maximumBytes else {
            throw CaptureStoreError.invalidOriginal("Activity must be a regular file within the import size limit.")
        }
        let before = Revision(info)
        if let revision, revision != before { throw CocoaError(.fileReadUnknown) }
        let data = try file.read(upToCount: AIWorkReceipt.maximumBytes + 1) ?? Data()
        guard fstat(fd, &info) == 0, Revision(info) == before, data.count == before.size else {
            throw CocoaError(.fileReadUnknown)
        }
        return try AIWorkReceipt.decode(data)
    }

    // A completed turn stays imported after its last capture is permanently deleted.
    // Store a marker only after every output has committed. Partial turns retry by output identity.
    static func completionMarker(for receipt: AIWorkReceipt, in directory: URL) throws -> URL {
        let key = try JSONEncoder().encode([receipt.source, receipt.workspace, receipt.threadID, receipt.turnID])
        let digest = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest)
    }
}
