import CryptoKit
import Darwin
import Foundation

/// Only direct children of a dedicated, user-selected export folder qualify.
enum AIExportWatchFiles {
    private static let extensions: Set<String> = ["pdf", "png", "jpg", "jpeg", "webp", "gif", "heic", "svg",
        "txt", "md", "csv", "json", "html", "htm", "rtf", "docx", "pptx", "xlsx"]
    private static let privateNames: Set<String> = ["auth", "credentials", "secrets", "secret", "token", "tokens",
        "oauth", "password", "passwords", "keychain", "key", "apikey", "config", "settings", "env", "keyring", "mcp", "mcpservers", "mcpconfig"]
    static let maximumEntries = 4096

    static func acceptsFilename(_ filename: String) -> Bool {
        guard !filename.isEmpty, !filename.hasPrefix("."), !filename.hasPrefix("~"),
              !filename.contains("/"), !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              extensions.contains((filename as NSString).pathExtension.lowercased()) else { return false }
        let stem = (filename as NSString).deletingPathExtension.lowercased()
        let components = stem.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return privateNames.isDisjoint(with: components)
    }

    static func checkScope(_ folder: URL, archive: URL) throws {
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let managed = archive.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let home = URL(fileURLWithPath: NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory())
            .resolvingSymlinksInPath().standardizedFileURL
        let broad = ["", "Downloads", "Documents", "Desktop", "Library", "iCloud Drive"].map {
            $0.isEmpty ? home.pathComponents : home.appendingPathComponent($0).pathComponents
        }
        guard path.count > 2, !path.starts(with: managed), !managed.starts(with: path), !broad.contains(path),
              !path.contains(where: { $0.hasPrefix(".") || $0.lowercased().hasSuffix(".app") }) else {
            throw CaptureStoreError.invalidOriginal("Choose a dedicated export folder outside DaBin’s archive.")
        }
    }

    struct Stamp: Codable, Equatable, Sendable {
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init(_ s: stat) {
            inode = s.st_ino
            size = s.st_size
            modifiedSeconds = s.st_mtimespec.tv_sec
            modifiedNanos = s.st_mtimespec.tv_nsec
            changedSeconds = s.st_ctimespec.tv_sec
            changedNanos = s.st_ctimespec.tv_nsec
        }
    }

    /// openat keeps reads bound to the selected directory across asynchronous import
    /// and refuses replacement links, pipes and devices even during a rename.
    final class Directory: Sendable {
        let url: URL
        private let fd: Int32
        private let device: dev_t
        private let inode: ino_t

        init(_ url: URL) throws {
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { close(fd); throw CocoaError(.fileReadUnknown) }
            self.fd = fd
            self.url = url
            device = info.st_dev
            inode = info.st_ino
        }

        deinit { close(fd) }

        var isCurrent: Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
                && info.st_dev == device && info.st_ino == inode
        }

        func stamp(_ name: String) -> Stamp? {
            guard AIExportWatchFiles.acceptsFilename(name) else { return nil }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size >= 0 else { return nil }
            return Stamp(info)
        }

        func files() throws -> [String: Stamp] {
            guard isCurrent else { throw CocoaError(.fileReadNoSuchFile) }
            // Use a fresh stream so concurrent previews and watches do not share offsets.
            let streamFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard streamFD >= 0 else { throw CocoaError(.fileReadNoPermission) }
            guard let stream = fdopendir(streamFD) else { close(streamFD); throw CocoaError(.fileReadUnknown) }
            defer { closedir(stream) }
            var found: [String: Stamp] = [:]
            var count = 0
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw CocoaError(.fileReadUnknown) }
                    break
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                guard name != ".", name != ".." else { continue }
                count += 1
                guard count <= AIExportWatchFiles.maximumEntries else {
                    throw CaptureStoreError.invalidOriginal("Choose a smaller export folder with at most 4,096 items.")
                }
                guard let revision = stamp(name), revision.size > 0 else { continue }
                let child = url.appendingPathComponent(name)
                let values = try? child.resourceValues(forKeys: [.isAliasFileKey, .isHiddenKey])
                guard values?.isAliasFile == false, values?.isHidden != true else { continue }
                found[name] = revision
            }
            guard isCurrent else { throw CocoaError(.fileReadNoSuchFile) }
            return found
        }

        func verification(_ name: String, revision: Stamp) throws -> OriginalVerification {
            var hash = SHA256()
            try read(name, revision: revision) { hash.update(data: $0) }
            return OriginalVerification(byteCount: revision.size, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
        }

        func copy(_ name: String, revision: Stamp, to destination: URL) throws {
            let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? output.close() }
            try read(name, revision: revision) { try output.write(contentsOf: $0) }
        }

        private func read(_ name: String, revision: Stamp, consume: (Data) throws -> Void) throws {
            guard isCurrent, stamp(name) == revision else { throw CocoaError(.fileReadNoSuchFile) }
            let fd = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Stamp(info) == revision else {
                throw CocoaError(.fileReadUnknown)
            }
            var count: Int64 = 0
            while true {
                try Task.checkCancellation()
                let chunk = try input.read(upToCount: 256 * 1024) ?? Data()
                guard !chunk.isEmpty else { break }
                count += Int64(chunk.count)
                guard count <= revision.size else { throw CocoaError(.fileReadUnknown) }
                try consume(chunk)
            }
            guard count == revision.size, isCurrent, stamp(name) == revision else { throw CocoaError(.fileReadUnknown) }
        }
    }
}
