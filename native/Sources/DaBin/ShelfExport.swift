import Darwin
import Foundation

struct ShelfExportEntry: Sendable {
    let name: String
    let source: URL?
    let text: String?
    var expected: OriginalVerification? = nil
}

enum ShelfExportError: LocalizedError {
    case existingDestination, changedOriginal, failed(String)
    var errorDescription: String? {
        switch self {
        case .existingDestination: return "A file already has this name. Choose a new ZIP filename."
        case .changedOriginal: return "A saved original changed during export. Your source files were kept; please try again."
        case .failed(let message): return "Couldn’t create the ZIP. " + message
        }
    }
}

/// Publishes a verified file without replacing a file another app has created.
/// Foundation creates an empty destination placeholder when the replacement
/// directory is requested for a missing file. Keep its identity so only that
/// placeholder is removed, including on an export failure.
enum ExportPublication {
    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            mode = info.st_mode
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }

        var isEmptyRegularFile: Bool { mode & S_IFMT == S_IFREG && size == 0 }
    }

    private static func identity(at url: URL) throws -> FileIdentity? {
        guard url.isFileURL else { throw ShelfExportError.failed("Choose a local ZIP destination.") }
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.lstat($0, &info) } ?? -1
        }
        if result == 0 { return FileIdentity(info) }
        if errno == ENOENT { return nil }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    static func ensureVacant(_ destination: URL) throws {
        guard try identity(at: destination) == nil else { throw ShelfExportError.existingDestination }
    }

    static func publish(_ zip: URL, to destination: URL,
                        checkpoint: (() throws -> Void)? = nil) throws {
        try publish(to: destination, preparedSource: { _ in zip }, checkpoint: checkpoint)
    }

    static func publish(to destination: URL,
                        preparedSource: (URL) throws -> URL,
                        checkpoint: (() throws -> Void)? = nil) throws {
        let files = FileManager.default
        try ensureVacant(destination)
        // NSSavePanel grants the chosen file. This API supplies private staging
        // on its volume, but also creates an empty placeholder at that file URL.
        let publication = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        var placeholder: FileIdentity?
        defer {
            if let placeholder, (try? identity(at: destination)) == placeholder {
                try? files.removeItem(at: destination)
            }
            try? files.removeItem(at: publication)
        }
        placeholder = try identity(at: destination)
        guard placeholder == nil || placeholder?.isEmptyRegularFile == true else {
            throw ShelfExportError.existingDestination
        }
        let source = try preparedSource(publication)
        let pending = publication.appendingPathComponent("Verified copy")
        let expected = try OriginalFileStorage.verify(source)
        try files.copyItem(at: source, to: pending)
        let copied = try OriginalFileStorage.verify(pending)
        guard expected.sha256 == copied.sha256, expected.byteCount == copied.byteCount else {
            throw ShelfExportError.changedOriginal
        }
        try Task.checkCancellation()
        try checkpoint?()
        try Task.checkCancellation()
        guard try identity(at: destination) == placeholder else { throw ShelfExportError.existingDestination }
        if placeholder != nil { try files.removeItem(at: destination) }
        // moveItem fails if a different file appears after placeholder removal.
        try files.moveItem(at: pending, to: destination)
    }
}

enum ShelfExport {
    enum Checkpoint { case beforePublish }

    /// Sanitize the stem and extension separately. Trimming the entire native
    /// filename can remove its type, making an exported PDF or text file hard
    /// to recognize or open even though its saved contents remain intact.
    static func safeFilename(_ original: String) -> String {
        let path = original as NSString
        guard !path.pathExtension.isEmpty else { return CaptureClassifier.storageFilename(original) }
        let stem = CaptureClassifier.storageFilename(path.deletingPathExtension)
        let ext = CaptureClassifier.storageFilename(path.pathExtension)
        return OutgoingFileSnapshot.boundedFilename(stem + "." + ext)
    }

    @MainActor static func entries(for captures: [Capture], store: CaptureStore) throws -> [ShelfExportEntry] {
        guard !captures.isEmpty else { throw WorkspaceError.emptyCollection }
        var used = Set<String>()
        return try captures.map { capture in
            let source = store.managedURL(for: capture)
            if capture.attachmentRelativePath != nil, source == nil {
                throw CaptureClipboardError.missingSavedOriginal(capture.originalFilename ?? capture.title)
            }
            let plain = WorkspaceQuery.plainText(capture) ?? capture.title
            let suggested = source == nil ? String(capture.title.prefix(70)) + ".txt" : capture.originalFilename ?? source!.lastPathComponent
            let base = safeFilename(suggested)
            var name = base
            var suffix = 2
            while !used.insert(name.lowercased()).inserted {
                name = OutgoingFileSnapshot.boundedFilename(base, suffix: " (\(suffix))")
                suffix += 1
            }
            let retention = AIWorkFileRetention(capture: capture)
            if retention.isFileOutput, !retention.hasSavedCopy {
                throw CaptureClipboardError.missingSavedOriginal(capture.originalFilename ?? capture.title)
            }
            return ShelfExportEntry(name: name, source: source, text: source == nil ? plain : nil,
                                    expected: retention.expectedVerification)
        }
    }

    /// Works on immutable values in a utility task. ZIP contains copies of saved
    /// originals and UTF-8 text, without private absolute source paths or deletion.
    static func write(_ entries: [ShelfExportEntry], to destination: URL,
                      checkpoint: ((Checkpoint) throws -> Void)? = nil) throws {
        guard !entries.isEmpty else { throw WorkspaceError.emptyCollection }
        let files = FileManager.default
        try ExportPublication.ensureVacant(destination)
        let directory = files.temporaryDirectory.appendingPathComponent("DaBin-ShelfExport-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let contents = directory.appendingPathComponent("DaBin collection", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: false)
        var names = Set<String>()
        for entry in entries {
            guard entry.name == (entry.name as NSString).lastPathComponent, !entry.name.isEmpty,
                  entry.name != ".", entry.name != "..", names.insert(entry.name.lowercased()).inserted else {
                throw ShelfExportError.failed("An item has an invalid or duplicate name.")
            }
            let target = contents.appendingPathComponent(entry.name)
            if let source = entry.source {
                let before = try OriginalFileStorage.verify(source)
                guard entry.expected == nil || before == entry.expected else { throw ShelfExportError.changedOriginal }
                try files.copyItem(at: source, to: target)
                let copied = try OriginalFileStorage.verify(target)
                let after = try OriginalFileStorage.verify(source)
                guard before.sha256 == copied.sha256, before.sha256 == after.sha256,
                      before.byteCount == copied.byteCount, before.byteCount == after.byteCount else { throw ShelfExportError.changedOriginal }
            } else { try Data((entry.text ?? "").utf8).write(to: target, options: .withoutOverwriting) }
        }
        let zip = directory.appendingPathComponent("Collection.zip")
        let process = Process()
        // Explicit UTF-8 ZIP headers keep names readable in non-Apple readers.
        // These native bsdtar options are present in macOS 14's libarchive-121.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["--format=zip", "--options", "zip:hdrcharset=UTF-8",
            "--no-xattrs", "--no-acls", "--no-mac-metadata", "-cf", zip.path,
            "-C", directory.path, "--", contents.lastPathComponent]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ShelfExportError.failed(String(data: errorData, encoding: .utf8) ?? "Archive creation failed.")
        }
        try ExportPublication.publish(zip, to: destination) { try checkpoint?(.beforePublish) }
    }
}
