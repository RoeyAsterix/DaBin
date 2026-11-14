import Foundation
import Darwin

/// Renderer output is disposable, but cleanup must never recurse through an
/// unexpected folder or follow a link. A hard crash leaves only UUID-named
/// work folders containing UUID.pdf files. Active workers across controllers
/// are excluded from startup cleanup on the same main actor.
@MainActor enum ReMarkableSyncStaging {
    private struct DirectoryIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ state: stat) { device = state.st_dev; inode = state.st_ino }
    }
    private static var activeFolders: Set<DirectoryIdentity> = []
    static let maximumFoldersPerPass = 32
    static let maximumFilesPerFolder = 16

    static func makeWorkFolder(archiveRoot: URL) throws -> URL {
        let parent = try stagingRoot(archiveRoot: archiveRoot, create: true)!
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(folder, withIntermediateDirectories: false)
        var identity = stat()
        guard folder.path.withCString({ Darwin.lstat($0, &identity) }) == 0,
              identity.st_mode & S_IFMT == S_IFDIR else { throw CaptureStoreError.invalidManagedPath }
        activeFolders.insert(DirectoryIdentity(identity))
        return folder
    }

    static func finish(_ folder: URL) {
        var identity = stat()
        if folder.path.withCString({ Darwin.lstat($0, &identity) }) == 0,
           identity.st_mode & S_IFMT == S_IFDIR {
            activeFolders.remove(DirectoryIdentity(identity))
        }
        _ = try? removeOwnedFolder(folder)
    }

    @discardableResult
    static func pruneAbandoned(archiveRoot: URL) throws -> Int {
        guard let parent = try stagingRoot(archiveRoot: archiveRoot, create: false) else { return 0 }
        guard let entries = FileManager.default.enumerator(at: parent,
            includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]) else {
            throw CaptureStoreError.invalidManagedPath
        }
        var inspected = 0, removed = 0
        while inspected < maximumFoldersPerPass, let folder = entries.nextObject() as? URL {
            inspected += 1
            if try removeOwnedFolder(folder) { removed += 1 }
        }
        return removed
    }

    private static func stagingRoot(archiveRoot: URL, create: Bool) throws -> URL? {
        let parent = archiveRoot.appendingPathComponent("ReMarkable", isDirectory: true)
        let root = parent.appendingPathComponent("Staging", isDirectory: true)
        for directory in [parent, root] {
            var state = stat()
            let found = directory.path.withCString { Darwin.lstat($0, &state) } == 0
            if !found && !create {
                guard errno == ENOENT else { throw CaptureStoreError.invalidManagedPath }
                return nil
            }
            // Validate each ancestor itself before a descendant is created.
            try OriginalFileStorage.ensurePrivateDirectory(directory, withIntermediateDirectories: false)
        }
        return root
    }

    private static func removeOwnedFolder(_ folder: URL) throws -> Bool {
        guard let uuid = UUID(uuidString: folder.lastPathComponent),
              uuid.uuidString == folder.lastPathComponent else { return false }
        var before = stat()
        guard folder.path.withCString({ Darwin.lstat($0, &before) }) == 0,
              before.st_mode & S_IFMT == S_IFDIR, before.st_uid == Darwin.geteuid(),
              !activeFolders.contains(DirectoryIdentity(before)) else { return false }
        guard let listing = FileManager.default.enumerator(at: folder,
            includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]) else { return false }
        var files: [URL] = []
        while let file = listing.nextObject() as? URL {
            guard files.count < maximumFilesPerFolder, file.pathExtension == "pdf",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  id.uuidString + ".pdf" == file.lastPathComponent,
                  (try? OriginalFileStorage.validateRegularFile(file)) != nil else { return false }
            files.append(file)
        }
        var current = stat()
        guard folder.path.withCString({ Darwin.lstat($0, &current) }) == 0,
              before.st_dev == current.st_dev, before.st_ino == current.st_ino,
              current.st_mode & S_IFMT == S_IFDIR else { return false }
        for file in files { try FileManager.default.removeItem(at: file) }
        // rmdir refuses a newly arrived child. Never recursively remove a
        // directory whose contents changed after the inspection above.
        if folder.path.withCString({ Darwin.rmdir($0) }) == 0 { return true }
        if errno == ENOTEMPTY || errno == EEXIST { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
