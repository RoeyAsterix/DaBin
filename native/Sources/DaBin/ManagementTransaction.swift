import Foundation
import CryptoKit
import Darwin

/// Only coordinates Workspace.json and one atomic metadata update. Originals
/// are never changed here. Prepared and retired receipts retain crash evidence;
/// every live artifact is verified by bytes and inode before publication or
/// cleanup, and displaced external edits are preserved rather than overwritten.
enum ManagementCheckpoint: String, CaseIterable, Sendable {
    case afterJournalPrepared, beforeWorkspacePublish, afterWorkspacePublish
    case beforeMetadataSave, afterMetadataCommit, afterCommitMarkerPublish
    case beforeFinish, beforeWorkspaceRollback
}

@MainActor struct ManagementTransaction {
    private struct Identity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64
    }
    private struct Workspace: Codable {
        let original: Data?
        let originalIdentity: Identity?
        let replacement: Data
        let newIdentity: Identity
        let rollbackIdentity: Identity?
    }
    private struct Receipt: Codable {
        let version: Int
        let id: UUID
        let rootIdentity: Identity
        let directoryIdentity: Identity
        let receiptIdentity: Identity
        let checksumIdentity: Identity
        let commitMarkerIdentity: Identity
        let snapshots: [CaptureSnapshot]
        let metadataBefore: [CaptureSnapshot]
        let workspace: Workspace?
    }

    static let directoryName = "ManagementTransactions"
    private static let manager = FileManager.default
    private static let workspaceLimit = 64_000_000
    private let root: URL
    private let directory: URL
    private let receipt: Receipt
    private let receiptBytes: Data
    private let receiptIdentity: Identity
    private let checksumIdentity: Identity

    private static func error(_ reason: String) -> ProjectManagementError {
        .invalid("Interrupted organization recovery needs attention. " + reason + " Recovery files were preserved.")
    }

    private static func identity(_ url: URL, directory: Bool = false) throws -> Identity {
        let values = try manager.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
              let device = values[.systemNumber] as? NSNumber,
              let inode = values[.systemFileNumber] as? NSNumber else {
            throw error("A recovery path was replaced or is not a regular \(directory ? "directory" : "file").")
        }
        if !directory { try OriginalFileStorage.validateRegularFile(url) }
        return Identity(device: device.uint64Value, inode: inode.uint64Value)
    }

    private static func exists(_ url: URL) -> Bool {
        (try? manager.attributesOfItem(atPath: url.path)) != nil
    }

    /// Absence is distinct from permission or traversal failures. In particular,
    /// unreadable journal directories must never reopen mutation admission.
    private static func recoveryDirectoryExists(_ url: URL) throws -> Bool {
        var attributes = stat()
        guard Darwin.lstat(url.path, &attributes) == 0 else {
            let code = errno
            if code == ENOENT { return false }
            throw error("The recovery directory cannot be inspected safely.")
        }
        return true
    }

    /// Keep changed recovery artifacts intact, but reject their size before
    /// reading. Exact byte/inode comparisons below still decide ownership.
    private static func readRecoveryFile(_ url: URL) throws -> Data {
        try readRecoveryFile(url, maximumBytes: workspaceLimit)
    }

    private static func readRecoveryFile(_ url: URL, maximumBytes: Int) throws -> Data {
        do { return try LocalMetadataReader.read(url, maximumBytes: maximumBytes) }
        catch is LocalMetadataReader.ReadError {
            throw error("A recovery file could not be read safely within its supported size.")
        }
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func syncDirectory(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw error("The recovery directory could not be synchronized.") }
        defer { Darwin.close(fd) }
        guard Darwin.fsync(fd) == 0 else { throw error("The recovery directory could not be synchronized.") }
    }

    private static func writeNew(_ bytes: Data, to url: URL) throws -> Identity {
        try bytes.write(to: url, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        return try identity(url)
    }

    private static func writeOwned(_ bytes: Data, to url: URL, expected: Identity) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw error("A prepared recovery file cannot be opened safely.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard Darwin.fstat(fd, &attributes) == 0,
              UInt64(attributes.st_dev) == expected.device,
              UInt64(attributes.st_ino) == expected.inode,
              attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw error("A prepared recovery file was replaced.")
        }
        try handle.write(contentsOf: bytes)
        try handle.truncate(atOffset: UInt64(bytes.count))
        try handle.synchronize()
    }

    static func hasPending(in root: URL) throws -> Bool {
        let url = try DailyArchive(root: root).safeURL(directoryName)
        guard try recoveryDirectoryExists(url) else { return false }
        _ = try identity(url, directory: true)
        for name in try manager.contentsOfDirectory(atPath: url.path) {
            if try isInactive(name, under: root) { continue }
            return true
        }
        return false
    }

    /// Preparation has never published originals or notes; retirement happens
    /// only after a consistent commit/rollback. Abandoned private directories
    /// at these two boundaries are harmless evidence, never deletion authority.
    private static func isInactive(_ name: String, under root: URL) throws -> Bool {
        for prefix in ["Preparing-", "Finished-"] where name.hasPrefix(prefix) {
            let suffix = String(name.dropFirst(prefix.count))
            guard let id = UUID(uuidString: suffix), id.uuidString == suffix else {
                throw error("An unknown recovery directory was found.")
            }
            _ = try identity(DailyArchive(root: root).safeURL(directoryName + "/" + name), directory: true)
            return true
        }
        return false
    }

    static func begin(root: URL, snapshots: [CaptureSnapshot], metadataBefore: [CaptureSnapshot],
                      originalWorkspace: Data?, replacementWorkspace: Data) throws -> ManagementTransaction {
        try validateMetadata(before: metadataBefore, after: snapshots)
        return try prepare(root: root, snapshots: snapshots, metadataBefore: metadataBefore,
                           originalWorkspace: originalWorkspace, replacementWorkspace: replacementWorkspace, version: 1)
    }

    /// Additive backup restores never edit or remove existing metadata. Version 2
    /// records only the new identities; recovery accepts none or all exact rows.
    static func beginRestore(root: URL, snapshots: [CaptureSnapshot], existing: [CaptureSnapshot],
                             originalWorkspace: Data?, replacementWorkspace: Data) throws -> ManagementTransaction {
        try validateAdditions(before: [], after: snapshots)
        guard Set(existing.map(\.id)).isDisjoint(with: snapshots.map(\.id)) else {
            throw error("A restored capture identity is already present.")
        }
        return try prepare(root: root, snapshots: snapshots, metadataBefore: [],
                           originalWorkspace: originalWorkspace, replacementWorkspace: replacementWorkspace, version: 2)
    }

    private static func prepare(root: URL, snapshots: [CaptureSnapshot], metadataBefore: [CaptureSnapshot],
                                originalWorkspace: Data?, replacementWorkspace: Data, version: Int) throws -> ManagementTransaction {
        let archive = DailyArchive(root: root)
        try archive.ensureDirectory(directoryName)
        guard try !hasPending(in: root) else { throw error("Another organization transaction is still pending.") }
        try validateWorkspace(replacementWorkspace)
        if let originalWorkspace { try validateWorkspace(originalWorkspace) }
        let workspaceURL = try archive.safeURL(WorkspaceStore.filename)
        let oldIdentity = try originalWorkspace.map { original -> Identity in
            let value = try identity(workspaceURL)
            guard try readRecoveryFile(workspaceURL) == original else { throw error("Workspace notes changed before organization.") }
            return value
        }
        if originalWorkspace == nil, exists(workspaceURL) {
            throw error("Workspace notes appeared before organization.")
        }
        let id = UUID()
        let preparing = try archive.safeURL(directoryName + "/Preparing-" + id.uuidString)
        let directory = try archive.safeURL(directoryName + "/" + id.uuidString)
        try manager.createDirectory(at: preparing, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let directoryIdentity = try identity(preparing, directory: true)
        var workspace: Workspace?
        do {
            let newIdentity = try writeNew(replacementWorkspace, to: preparing.appendingPathComponent("NewWorkspace.json"))
            let rollbackIdentity = try originalWorkspace.map {
                try writeNew($0, to: preparing.appendingPathComponent("OldWorkspace.json"))
            }
            workspace = Workspace(original: originalWorkspace, originalIdentity: oldIdentity,
                                  replacement: replacementWorkspace, newIdentity: newIdentity,
                                  rollbackIdentity: rollbackIdentity)
        }
        // Persist the identities of the receipt, checksum and commit marker
        // inside the receipt itself, so byte-identical path replacements are
        // rejected across process boundaries as well as within this attempt.
        let receiptURL = preparing.appendingPathComponent("Transaction.json")
        let checksumURL = preparing.appendingPathComponent("Transaction.sha256")
        let markerURL = preparing.appendingPathComponent("Commit.pending")
        let receiptIdentity = try writeNew(Data(), to: receiptURL)
        let checksumIdentity = try writeNew(Data(), to: checksumURL)
        let markerIdentity = try writeNew(Data(), to: markerURL)
        let receipt = Receipt(version: version, id: id, rootIdentity: try identity(root, directory: true),
                              directoryIdentity: directoryIdentity, receiptIdentity: receiptIdentity,
                              checksumIdentity: checksumIdentity, commitMarkerIdentity: markerIdentity,
                              snapshots: snapshots, metadataBefore: metadataBefore, workspace: workspace)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(receipt)
        guard bytes.count <= 512_000_000 else { throw Self.error("The recovery receipt exceeds the supported size.") }
        try writeOwned(bytes, to: receiptURL, expected: receiptIdentity)
        try writeOwned(Data(digest(bytes).utf8), to: checksumURL, expected: checksumIdentity)
        try writeOwned(Data(digest(bytes).utf8), to: markerURL, expected: markerIdentity)
        try syncDirectory(preparing)
        // Same-parent rename publishes the complete receipt before any restore
        // data is written. A crash during preparation cannot need rollback.
        try manager.moveItem(at: preparing, to: directory)
        try syncDirectory(directory.deletingLastPathComponent())
        return ManagementTransaction(root: root, directory: directory, receipt: receipt,
                                         receiptBytes: bytes, receiptIdentity: receiptIdentity,
                                         checksumIdentity: checksumIdentity)
    }

    /// Exact payload equality, including optional fields and schema version.
    /// Recovery must not treat a migrated or otherwise edited record as proof
    /// of this project's atomic metadata commit.
    static func exactSnapshot(_ snapshot: CaptureSnapshot) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    private static func validateAdditions(before: [CaptureSnapshot], after: [CaptureSnapshot]) throws {
        guard before.isEmpty, Set(after.map(\.id)).count == after.count else {
            throw error("The additive receipt has inconsistent capture identities.")
        }
    }

    private static func validateMetadata(before: [CaptureSnapshot], after: [CaptureSnapshot]) throws {
        guard before.count == after.count, Set(before.map(\.id)).count == before.count,
              Set(after.map(\.id)) == Set(before.map(\.id)) else {
            throw error("The receipt has inconsistent capture identities.")
        }
        let old = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        for next in after {
            let previous = old[next.id]!
            var oldObject = try JSONSerialization.jsonObject(with: exactSnapshot(previous)) as! [String: Any]
            var newObject = try JSONSerialization.jsonObject(with: exactSnapshot(next)) as! [String: Any]
            var allowed = ["updatedAt"]
            if previous.projectName != next.projectName {
                guard next.projectName.map(WorkspaceStore.isValidProjectName) ?? true else { throw error("Invalid project name.") }
                allowed.append("projectName")
            } else {
                guard previous.deletedAt == nil, next.deletedAt != nil,
                      previous.reminderRevision < Int.max,
                      next.reminderRevision == previous.reminderRevision + 1,
                      next.notificationState == "trashed" else { throw error("The receipt has no supported capture change.") }
                allowed += ["deletedAt", "reminderRevision", "notificationState"]
            }
            for key in allowed { oldObject.removeValue(forKey: key); newObject.removeValue(forKey: key) }
            guard try JSONSerialization.data(withJSONObject: oldObject, options: [.sortedKeys])
                    == JSONSerialization.data(withJSONObject: newObject, options: [.sortedKeys]) else {
                throw error("The receipt changes capture content or original-file ownership.")
            }
        }
    }

    private static func validateWorkspace(_ bytes: Data) throws {
        guard bytes.count <= workspaceLimit else { throw error("Workspace notes exceed the supported archive size.") }
        _ = try JSONDecoder().decode(WorkspaceSnapshot.self, from: bytes).validated()
    }

    private func checkedDirectory() throws -> URL {
        guard try Self.identity(root, directory: true) == receipt.rootIdentity else { throw Self.error("The archive directory changed.") }
        let checked = try DailyArchive(root: root).safeURL(Self.directoryName + "/" + receipt.id.uuidString)
        guard try Self.identity(checked, directory: true) == receipt.directoryIdentity else {
            throw Self.error("The recovery directory identity changed.")
        }
        // Foundation may add a directory URL's trailing slash once the path
        // exists. The precreation URL and a fresh URL can therefore compare
        // unequal while naming the exact same inode. Compare canonical paths
        // so macOS /var and /private/var aliases above the configured root are
        // equivalent too. safeURL has already rejected links beneath the root;
        // the persisted directory inode must still match exactly.
        guard checked.standardizedFileURL.resolvingSymlinksInPath().path
                == directory.standardizedFileURL.resolvingSymlinksInPath().path else {
            throw Self.error("The recovery directory location changed.")
        }
        return checked
    }

    private func expectedArtifacts() -> [String: [(Data, Identity)]] {
        let digest = Data(Self.digest(receiptBytes).utf8)
        var result: [String: [(Data, Identity)]] = [
            "Transaction.json": [(receiptBytes, receiptIdentity)],
            "Transaction.sha256": [(digest, checksumIdentity)],
            "Commit.pending": [(digest, receipt.commitMarkerIdentity)],
            "Committed": [(digest, receipt.commitMarkerIdentity)]
        ]
        if let workspace = receipt.workspace {
            result["NewWorkspace.json"] = [(workspace.replacement, workspace.newIdentity)]
            if let original = workspace.original, let originalIdentity = workspace.originalIdentity,
               let rollbackIdentity = workspace.rollbackIdentity {
                // Atomic exchanges retain the displaced inode. Both states
                // are known in advance, so recovery survives either boundary.
                result["NewWorkspace.json", default: []].append((original, originalIdentity))
                result["OldWorkspace.json"] = [(original, rollbackIdentity), (workspace.replacement, workspace.newIdentity)]
            } else {
                result["RemovedWorkspace.json"] = [(workspace.replacement, workspace.newIdentity)]
            }
        }
        return result
    }

    private func validateArtifact(_ url: URL, against expected: [(Data, Identity)]) throws {
        let actualIdentity = try Self.identity(url)
        let actual = try Self.readRecoveryFile(url, maximumBytes: expected.map { $0.0.count }.max() ?? 0)
        guard expected.contains(where: { $0.0 == actual && $0.1 == actualIdentity }) else {
            throw Self.error("A recovery artifact was externally changed.")
        }
    }

    /// Validate every remaining artifact, including originals displaced by
    /// workspace exchanges, before any mutation or cleanup. Unexpected bytes
    /// or inodes are evidence belonging to an external writer and are retained.
    private func validateArtifacts() throws {
        let checked = try checkedDirectory()
        let expected = expectedArtifacts()
        let entries = Set(try Self.manager.contentsOfDirectory(atPath: checked.path))
        guard entries.isSubset(of: Set(expected.keys)),
              entries.contains("Transaction.json"), entries.contains("Transaction.sha256"),
              entries.contains("Commit.pending") != entries.contains("Committed") else {
            throw Self.error("The recovery directory has unexpected content or no unambiguous commit marker.")
        }
        for name in entries {
            try validateArtifact(checked.appendingPathComponent(name), against: expected[name]!)
        }
    }

    /// Pin both directories before rename. A parent path replaced by a symlink
    /// cannot redirect an otherwise valid workspace exchange outside this archive.
    private func renameWorkspace(stage: String, publishing: Bool, flags: UInt32) throws {
        let checked = try checkedDirectory()
        func openDirectory(_ url: URL, expected: Identity) throws -> Int32 {
            let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw Self.error("A workspace directory cannot be opened safely.") }
            var attributes = stat()
            guard Darwin.fstat(fd, &attributes) == 0,
                  UInt64(attributes.st_dev) == expected.device,
                  UInt64(attributes.st_ino) == expected.inode else {
                Darwin.close(fd)
                throw Self.error("A workspace directory was replaced.")
            }
            return fd
        }
        let rootFD = try openDirectory(root, expected: receipt.rootIdentity)
        defer { Darwin.close(rootFD) }
        let stageFD = try openDirectory(checked, expected: receipt.directoryIdentity)
        defer { Darwin.close(stageFD) }
        let status = publishing
            ? Darwin.renameatx_np(stageFD, stage, rootFD, WorkspaceStore.filename, flags)
            : Darwin.renameatx_np(rootFD, WorkspaceStore.filename, stageFD, stage, flags)
        guard status == 0 else { throw Self.error("Workspace notes could not be moved without replacing another writer's file.") }
    }

    func publishWorkspace(beforePublication: () throws -> Void) throws {
        guard let workspace = receipt.workspace else { return }
        try validateArtifacts()
        let target = try DailyArchive(root: root).safeURL(WorkspaceStore.filename)
        if let expected = workspace.originalIdentity, let original = workspace.original {
            guard try Self.identity(target) == expected, try Self.readRecoveryFile(target) == original else {
                throw Self.error("Workspace notes changed during organization.")
            }
        } else if Self.exists(target) { throw Self.error("Workspace notes appeared during organization.") }
        let staged = try checkedDirectory().appendingPathComponent("NewWorkspace.json")
        guard try Self.identity(staged) == workspace.newIdentity,
              try Self.readRecoveryFile(staged) == workspace.replacement else { throw Self.error("The staged workspace changed.") }
        try beforePublication()
        // Exclusive rename cannot clobber a workspace that appeared after the
        // check. Exchange preserves an existing writer's displaced bytes even
        // if it races the check; unexpected displaced data is never deleted.
        let flags = workspace.original == nil ? RENAME_EXCL : RENAME_SWAP
        try renameWorkspace(stage: "NewWorkspace.json", publishing: true, flags: UInt32(flags))
        if let original = workspace.original, let expected = workspace.originalIdentity {
            guard try Self.identity(staged) == expected, try Self.readRecoveryFile(staged) == original else {
                throw Self.error("An external workspace change was preserved beside the organization receipt.")
            }
        }
        guard try Self.identity(target) == workspace.newIdentity,
              try Self.readRecoveryFile(target) == workspace.replacement else {
            throw Self.error("The installed workspace changed during publication.")
        }
        try Self.syncDirectory(root)
        try Self.syncDirectory(directory)
    }

    func verifyPublishedWorkspace() throws {
        try validateArtifacts()
        guard let workspace = receipt.workspace else { throw Self.error("Missing workspace receipt.") }
        let target = try DailyArchive(root: root).safeURL(WorkspaceStore.filename)
        guard try Self.identity(target) == workspace.newIdentity,
              try Self.readRecoveryFile(target) == workspace.replacement else {
            throw Self.error("The published workspace changed outside this operation.")
        }
    }

    func markCommitted(onPublished: () throws -> Void) throws {
        try verifyPublishedWorkspace()
        let checked = try checkedDirectory()
        let prepared = checked.appendingPathComponent("Commit.pending")
        guard try Self.identity(prepared) == receipt.commitMarkerIdentity else {
            throw Self.error("The prepared commit marker changed.")
        }
        try Self.manager.moveItem(at: prepared, to: checked.appendingPathComponent("Committed"))
        // A successful marker publication is the notes-only commit boundary.
        // Even a following sync error must never compensate that workspace.
        try onPublished()
        try Self.syncDirectory(directory)
    }

    func rollbackWorkspace(beforePublication: () throws -> Void = {}) throws {
        try validateArtifacts()
        guard let workspace = receipt.workspace else { return }
        let target = try DailyArchive(root: root).safeURL(WorkspaceStore.filename)
        if !Self.exists(target), workspace.original == nil { return }
        let currentIdentity = try Self.identity(target)
        let current = try Self.readRecoveryFile(target)
        if let original = workspace.original,
           current == original && (currentIdentity == workspace.originalIdentity || currentIdentity == workspace.rollbackIdentity) {
            return // Never published, or a previous recovery already rolled back.
        }
        guard currentIdentity == workspace.newIdentity, current == workspace.replacement else {
            throw Self.error("Workspace notes were changed outside the interrupted organization.")
        }
        if let original = workspace.original, let expected = workspace.rollbackIdentity {
            let staged = try checkedDirectory().appendingPathComponent("OldWorkspace.json")
            guard try Self.identity(staged) == expected, try Self.readRecoveryFile(staged) == original else {
                throw Self.error("The original workspace recovery copy changed.")
            }
            try beforePublication()
            try renameWorkspace(stage: "OldWorkspace.json", publishing: true, flags: UInt32(RENAME_SWAP))
            guard try Self.identity(staged) == currentIdentity,
                  try Self.readRecoveryFile(staged) == workspace.replacement else {
                throw Self.error("A concurrent workspace edit was retained beside the recovery receipt.")
            }
        } else {
            let displaced = try checkedDirectory().appendingPathComponent("RemovedWorkspace.json")
            try beforePublication()
            try renameWorkspace(stage: "RemovedWorkspace.json", publishing: false, flags: UInt32(RENAME_EXCL))
            guard try Self.identity(displaced) == currentIdentity,
                  try Self.readRecoveryFile(displaced) == workspace.replacement else {
                throw Self.error("A concurrent workspace edit was retained beside the recovery receipt.")
            }
        }
        try Self.syncDirectory(root)
        try Self.syncDirectory(directory)
    }

    func finish() throws {
        try validateArtifacts()
        let checked = try checkedDirectory()
        let archive = DailyArchive(root: root)
        let retiredRelative = Self.directoryName + "/Finished-" + receipt.id.uuidString
        let retired = try archive.safeURL(retiredRelative)
        // Retire atomically before removing any receipt artifacts. A second
        // crash during housekeeping leaves a consistent archive, with no live
        // receipt that falsely requires rollback or a missing checksum.
        try Self.manager.moveItem(at: checked, to: retired)
        try Self.syncDirectory(retired.deletingLastPathComponent())
        for (name, expected) in expectedArtifacts() {
            guard try Self.identity(root, directory: true) == receipt.rootIdentity,
                  try Self.identity(archive.safeURL(retiredRelative), directory: true) == receipt.directoryIdentity else {
                throw Self.error("The retired recovery directory changed.")
            }
            let url = try archive.safeURL(retiredRelative + "/" + name)
            if Self.exists(url) {
                try validateArtifact(url, against: expected)
                try Self.manager.removeItem(at: url)
            }
        }
        let final = try archive.safeURL(retiredRelative)
        guard try Self.identity(final, directory: true) == receipt.directoryIdentity,
              try Self.manager.contentsOfDirectory(atPath: final.path).isEmpty else {
            throw Self.error("Unexpected recovery files appeared during cleanup.")
        }
        try Self.manager.removeItem(at: final)
        try Self.syncDirectory(final.deletingLastPathComponent())
    }

    static func recover(in root: URL, existing: [CaptureSnapshot], validate: ([CaptureSnapshot]) throws -> Void) throws {
        let archive = DailyArchive(root: root)
        let pending = try archive.safeURL(directoryName)
        guard try recoveryDirectoryExists(pending) else { return }
        _ = try identity(pending, directory: true)
        let live = try manager.contentsOfDirectory(atPath: pending.path).sorted().filter { try !isInactive($0, under: root) }
        guard live.count <= 1 else { throw error("Several conflicting recovery receipts were found.") }
        for name in live {
            guard let id = UUID(uuidString: name), id.uuidString == name else { throw error("An unknown recovery receipt was found.") }
            let directory = try archive.safeURL(directoryName + "/" + name)
            let directoryIdentity = try identity(directory, directory: true)
            let receiptURL = directory.appendingPathComponent("Transaction.json")
            let checksumURL = directory.appendingPathComponent("Transaction.sha256")
            let receiptIdentity = try identity(receiptURL), checksumIdentity = try identity(checksumURL)
            let attributes = try manager.attributesOfItem(atPath: receiptURL.path)
            guard ((attributes[.size] as? NSNumber)?.int64Value ?? .max) <= 512_000_000 else { throw error("The recovery receipt is too large.") }
            let bytes = try readRecoveryFile(receiptURL, maximumBytes: 512_000_000)
            guard try readRecoveryFile(checksumURL, maximumBytes: 64) == Data(digest(bytes).utf8) else { throw error("The recovery checksum differs.") }
            let receipt = try JSONDecoder().decode(Receipt.self, from: bytes)
            guard (receipt.version == 1 || receipt.version == 2), receipt.id == id, receipt.directoryIdentity == directoryIdentity,
                  receipt.receiptIdentity == receiptIdentity, receipt.checksumIdentity == checksumIdentity,
                  receipt.rootIdentity == (try identity(root, directory: true)), let workspace = receipt.workspace else {
                throw error("The recovery identity is invalid.")
            }
            if receipt.version == 1 {
                try validateMetadata(before: receipt.metadataBefore, after: receipt.snapshots)
            } else {
                try validateAdditions(before: receipt.metadataBefore, after: receipt.snapshots)
            }
            try validateWorkspace(workspace.replacement)
            if let old = workspace.original { try validateWorkspace(old) }
            guard (workspace.original == nil) == (workspace.originalIdentity == nil),
                  (workspace.original == nil) == (workspace.rollbackIdentity == nil) else { throw error("The workspace receipt is incomplete.") }
            let replacements = Dictionary(uniqueKeysWithValues: receipt.snapshots.map { ($0.id, $0) })
            let old = Dictionary(uniqueKeysWithValues: receipt.metadataBefore.map { ($0.id, $0) })
            if receipt.version == 1 {
                try validate(existing.map { replacements[$0.id] ?? $0 })
                try validate(existing.map { old[$0.id] ?? $0 })
            } else {
                // Validate both complete graphs, including relationships to
                // untouched captures, before classifying an atomic insert.
                try validate(existing)
                let before = existing.filter { replacements[$0.id] == nil }
                try validate(before)
                try validate(before + receipt.snapshots)
            }
            let transaction = ManagementTransaction(root: root, directory: directory, receipt: receipt,
                receiptBytes: bytes, receiptIdentity: receiptIdentity, checksumIdentity: checksumIdentity)
            try transaction.validateArtifacts()
            let saved = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
            var oldCount = 0, newCount = 0
            for snapshot in receipt.snapshots {
                if receipt.version == 2 {
                    guard let actual = saved[snapshot.id] else { oldCount += 1; continue }
                    guard try exactSnapshot(actual) == exactSnapshot(snapshot) else {
                        throw error("Restored capture metadata changed outside recovery.")
                    }
                    newCount += 1
                } else {
                    guard let actual = saved[snapshot.id] else { throw error("Capture metadata is missing.") }
                    let value = try exactSnapshot(actual)
                    if value == (try exactSnapshot(snapshot)) { newCount += 1 }
                    else if value == (try exactSnapshot(old[snapshot.id]!)) { oldCount += 1 }
                    else { throw error("Capture metadata changed outside recovery.") }
                }
            }
            guard receipt.snapshots.isEmpty || oldCount == receipt.snapshots.count || newCount == receipt.snapshots.count else {
                throw error("Only part of the capture metadata was committed.")
            }
            let marked = exists(directory.appendingPathComponent("Committed"))
            guard !marked || receipt.snapshots.isEmpty || newCount == receipt.snapshots.count else {
                throw error("The commit marker has no matching metadata.")
            }
            let committed = receipt.snapshots.isEmpty ? marked : newCount == receipt.snapshots.count
            if committed {
                let installed = try archive.safeURL(WorkspaceStore.filename)
                guard try identity(installed) == workspace.newIdentity, try readRecoveryFile(installed) == workspace.replacement else {
                    throw error("The committed workspace changed outside recovery.")
                }
            } else { try transaction.rollbackWorkspace() }
            try transaction.finish()
        }
    }
}
