import Foundation
import CryptoKit
import Darwin

/// Every process reads only its marked synthetic fixture. A crash child kills
/// itself; timeout cleanup targets only its owned Process. Fresh children perform every reopen
/// and retry. Logical recovery does not claim to remove crash-orphaned copies.
@main @MainActor struct BackupRestoreRecoveryTests {
    private static let files = FileManager.default
    private static let marker = Data("DaBin additive restore synthetic fixture v1".utf8)
    private static var checks = 0
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw failure(message) }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "BackupRestoreRecoveryTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private static func records(_ snapshots: [CaptureSnapshot]) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id.uuidString, try encoded($0)) })
    }
    private static func snapshots(_ store: CaptureStore) -> [CaptureSnapshot] {
        (store.captures + store.trashedCaptures).map(CaptureSnapshot.init)
    }
    private static func workspaceBytes(_ root: URL) throws -> Data? {
        try WorkspaceStore.readSnapshot(at: root).map { try encoded($0) }
    }
    private static func hashInventory(_ root: URL) throws -> [String: String] {
        guard let enumerator = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw failure("Synthetic backup cannot be enumerated")
        }
        var result: [String: String] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw failure("Unexpected fixture symlink") }
            if values.isRegularFile == true {
                result[String(url.path.dropFirst(root.path.count + 1))] = SHA256.hash(data: try Data(contentsOf: url))
                    .map { String(format: "%02x", $0) }.joined()
            }
        }
        return result
    }
    private struct Baseline: Codable {
        let kind: String
        let oldRecords: [String: Data]
        let newRecords: [String: Data]
        let oldWorkspace: Data?
        let newWorkspace: Data?
        let oldRawWorkspace: Data?
        let newRawWorkspace: Data?
        let sentinelFiles: [String: Data]
        let incomingFiles: [String: Data]
        let backupInventory: [String: String]
        let oldWorkspaceIdentity: UInt64?
    }
    private static func inode(_ url: URL) throws -> UInt64 {
        guard let value = try files.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber else {
            throw failure("Missing synthetic file identity")
        }
        return value.uint64Value
    }
    private static func fixture(_ root: URL, kind: String = "mixed") async throws -> Baseline {
        guard !files.fileExists(atPath: root.path), root.deletingLastPathComponent().lastPathComponent.hasPrefix("DaBinBackupRecovery-") else {
            throw failure("Fixture must be a new child of the owned test directory")
        }
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try marker.write(to: root.appendingPathComponent(".owned-backup-qa"), options: .withoutOverwriting)
        let source = try CaptureStore(root: root.appendingPathComponent("Source"), repairArchiveOnOpen: false)
        defer { source.cancelArchiveRepair() }
        let sourceWorkspace = WorkspaceStore(root: source.root)
        let hasNotes = !["capture-only", "unchanged-workspace"].contains(kind)
        if hasNotes { try sourceWorkspace.setScratchpad(text: "Incoming note\nעברית 日本語 📝", project: "Incoming") }
        if kind == "unchanged-workspace" { try sourceWorkspace.save(WorkspaceSnapshot()) }
        var incomingFiles: [String: Data] = [:]
        if kind != "notes-only" {
            let task = try source.createTask(text: "Incoming task", projectName: "Incoming")
            let bytes = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 11) })
            let attached = try await source.importData(bytes, filename: "incoming.bin", parentTask: task)
            incomingFiles[attached.attachmentRelativePath!] = bytes
            if hasNotes {
                try sourceWorkspace.setOnShelf([task.id], included: true)
                try sourceWorkspace.setSnippetName("Incoming saved reply", for: task.id)
            }
        }
        let backup = root.appendingPathComponent("Fixture.dabinbackup")
        try source.exportBackup(to: backup)
        let target = try CaptureStore(root: root.appendingPathComponent("Target"), repairArchiveOnOpen: false)
        defer { target.cancelArchiveRepair() }
        let targetWorkspace = WorkspaceStore(root: target.root)
        if hasNotes && kind != "new-workspace" { try targetWorkspace.setScratchpad(text: "Existing authored note stays exact", project: "Existing") }
        if kind == "unchanged-workspace" { try targetWorkspace.save(WorkspaceSnapshot()) }
        _ = try target.createNote(text: "Existing capture stays exact", projectName: "Existing")
        let bytes = Data("Existing original stays exact".utf8)
        let file = try await target.importData(bytes, filename: "sentinel.bin", projectName: "Existing")
        if kind == "existing-parent" {
            // An additive restore can bring back only a child while its exact
            // parent is already present. The complete graph must remain valid.
            let parent = snapshots(source).first { $0.parentTaskID == nil && $0.kindRaw == CaptureKind.task.rawValue }!
            try CaptureRepository(root: target.root).saveSnapshots([parent])
            try target.refresh()
        }
        let editPath = "Sentinel user edit.txt", edited = Data("Independent local edit stays exact".utf8)
        try edited.write(to: target.root.appendingPathComponent(editPath), options: .withoutOverwriting)
        let original = try workspaceBytes(target.root)
        let originalRaw = original == nil ? nil : try Data(contentsOf: target.root.appendingPathComponent(WorkspaceStore.filename))
        var replacement = original, replacementRaw = originalRaw
        if let incoming = try WorkspaceStore.readSnapshot(at: source.root) {
            let merged = try WorkspaceSnapshot.merging(incoming,
                into: targetWorkspace.snapshot, existingCaptures: snapshots(target))
            replacement = try encoded(merged)
            if merged != (try WorkspaceStore.readSnapshot(at: target.root)) {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                replacementRaw = try encoder.encode(merged)
            }
        }
        let old = try records(snapshots(target))
        var new = old
        for (id, value) in try records(snapshots(source)) { new[id] = value }
        let baseline = Baseline(kind: kind, oldRecords: old, newRecords: new, oldWorkspace: original,
            newWorkspace: replacement, oldRawWorkspace: originalRaw, newRawWorkspace: replacementRaw, sentinelFiles: [file.attachmentRelativePath!: bytes, editPath: edited],
            incomingFiles: incomingFiles, backupInventory: try hashInventory(backup),
            oldWorkspaceIdentity: original == nil ? nil : try inode(target.root.appendingPathComponent(WorkspaceStore.filename)))
        try encoded(baseline).write(to: root.appendingPathComponent("baseline.json"), options: .withoutOverwriting)
        return baseline
    }
    private static func baseline(_ root: URL) throws -> Baseline {
        guard root.deletingLastPathComponent().lastPathComponent.hasPrefix("DaBinBackupRecovery-"),
              try Data(contentsOf: root.appendingPathComponent(".owned-backup-qa")) == marker else {
            throw failure("Refusing an unmarked archive")
        }
        return try JSONDecoder().decode(Baseline.self, from: Data(contentsOf: root.appendingPathComponent("baseline.json")))
    }
    private static func checkPreserved(_ root: URL, _ baseline: Baseline) throws {
        for (path, bytes) in baseline.sentinelFiles {
            try expect(try Data(contentsOf: root.appendingPathComponent("Target/" + path)) == bytes,
                       "Existing original and independent local edits remain exact")
        }
        for (path, bytes) in baseline.incomingFiles {
            try expect(try Data(contentsOf: root.appendingPathComponent("Source/" + path)) == bytes,
                       "Backup restore never changes source originals")
        }
        try expect(try hashInventory(root.appendingPathComponent("Fixture.dabinbackup")) == baseline.backupInventory,
                   "Every backup file retains its original bytes")
    }
    private static func verify(_ root: URL, committed: Bool, retry: Bool) throws {
        let b = try baseline(root)
        let store = try CaptureStore(root: root.appendingPathComponent("Target"), repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        if retry {
            let result = try store.restoreBackup(from: root.appendingPathComponent("Fixture.dabinbackup"))
            let expectedAdded = committed ? 0 : b.newRecords.count - b.oldRecords.count
            try expect(result.addedCount == expectedAdded && result.warning == nil, "Retry adds exactly the still-missing captures")
        }
        let expectNew = committed || retry
        let actual = try records(snapshots(store))
        try expect(actual == (expectNew ? b.newRecords : b.oldRecords), "All capture payloads match the complete logical old/new state")
        try expect(try workspaceBytes(store.root) == (expectNew ? b.newWorkspace : b.oldWorkspace),
                   "Workspace matches the same logical commit state as metadata")
        try expect((try? Data(contentsOf: store.root.appendingPathComponent(WorkspaceStore.filename)))
                   == (expectNew ? b.newRawWorkspace : b.oldRawWorkspace), "Recovery preserves exact workspace file bytes, including formatting")
        try expect(!store.hasPendingManagementRecovery, "Valid recovery retires its receipt")
        let workspace = WorkspaceStore(root: store.root)
        let ids = Set(actual.keys)
        try expect(workspace.shelfCaptureIDs.allSatisfy { ids.contains($0.uuidString) }, "No restored shelf reference points at missing metadata")
        for (id, bytes) in b.oldRecords { try expect(actual[id] == bytes, "Every pre-existing metadata payload remains exact") }
        if expectNew {
            for (path, bytes) in b.incomingFiles {
                try expect(try Data(contentsOf: store.root.appendingPathComponent(path)) == bytes, "Committed captures retain their exact originals")
            }
        }
        if ["capture-only", "unchanged-workspace"].contains(b.kind) {
            let url = store.root.appendingPathComponent(WorkspaceStore.filename)
            try expect(b.oldWorkspaceIdentity == (b.oldWorkspace == nil ? nil : try inode(url)),
                       "A restore without workspace changes does not publish a replacement workspace")
        }
        try checkPreserved(root, b)
    }
    private static func crash(_ root: URL, at point: ArchiveRestoreCheckpoint) throws {
        _ = try baseline(root)
        let store = try CaptureStore(root: root.appendingPathComponent("Target"), repairArchiveOnOpen: false)
        store.backupFailureInjector = { observed in
            guard observed == point else { return }
            try Data(point.rawValue.utf8).write(to: root.appendingPathComponent("checkpoint-reached"), options: .atomic)
            guard Darwin.kill(Darwin.getpid(), SIGKILL) == 0 else { throw failure("Could not terminate owned child") }
            fatalError("Owned child unexpectedly survived SIGKILL")
        }
        _ = try store.restoreBackup(from: root.appendingPathComponent("Fixture.dabinbackup"))
        throw failure("Production checkpoint was not reached")
    }
    private static func runChild(_ mode: String, root: URL, argument: String, killed: Bool = false) throws {
        _ = try baseline(root)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = [mode, root.path, argument]
        process.environment = ProcessInfo.processInfo.environment
        try process.run()
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        if process.isRunning {
            process.terminate()
            let stopDeadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < stopDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw failure("Owned test child exceeded its deadline")
        }
        process.waitUntilExit()
        if killed {
            try expect(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "Child terminated only at its own SIGKILL checkpoint")
            try expect(try Data(contentsOf: root.appendingPathComponent("checkpoint-reached")) == Data(argument.utf8), "Requested production boundary was reached")
        } else {
            try expect(process.terminationReason == .exit && process.terminationStatus == 0, "Fresh child completed \(mode)/\(argument)")
        }
    }
    private static func recoveryMatrix(_ root: URL) async throws {
        let checkpoints: [ArchiveRestoreCheckpoint] = [.afterJournalPrepared, .beforeWorkspacePublish, .afterWorkspacePublish,
            .beforeMetadataSave, .afterMetadataCommit, .afterCommitMarkerPublish, .beforeFinish]
        for kind in ["mixed", "notes-only", "new-workspace", "existing-parent"] {
            let boundaries: [ArchiveRestoreCheckpoint]
            if kind == "new-workspace" { boundaries = [.afterWorkspacePublish, .beforeMetadataSave, .afterMetadataCommit] }
            else if kind == "existing-parent" { boundaries = [.beforeMetadataSave, .afterMetadataCommit] }
            else { boundaries = kind == "mixed" ? [.afterFileCopy] + checkpoints : checkpoints }
            for checkpoint in boundaries {
                let folder = root.appendingPathComponent(kind + "-" + checkpoint.rawValue)
                _ = try await fixture(folder, kind: kind)
                try runChild("--crash", root: folder, argument: checkpoint.rawValue, killed: true)
                if checkpoint != .afterFileCopy {
                    let journal = folder.appendingPathComponent("Target/" + ManagementTransaction.directoryName)
                    let active = try files.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil)
                        .first { UUID(uuidString: $0.lastPathComponent) != nil }!
                    let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: active.appendingPathComponent("Transaction.json"))) as! [String: Any]
                    try expect(receipt["version"] as? Int == 2 && (receipt["metadataBefore"] as? [Any])?.isEmpty == true,
                               "Restore writes the additive version 2 receipt without replacement authority")
                }
                let committed = [.afterCommitMarkerPublish, .beforeFinish].contains(checkpoint)
                    || (kind != "notes-only" && checkpoint == .afterMetadataCommit)
                // Both observations and both retries run in genuinely fresh
                // processes, without cached Core Data/WorkspaceStore objects.
                for _ in 0..<2 { try runChild("--verify", root: folder, argument: committed ? "new" : "old") }
                try runChild("--retry", root: folder, argument: committed ? "new" : "old")
                try runChild("--retry", root: folder, argument: "new")
                try runChild("--verify", root: folder, argument: "new")
            }
        }
        for kind in ["capture-only", "unchanged-workspace"] {
            let folder = root.appendingPathComponent(kind)
            _ = try await fixture(folder, kind: kind)
            try runChild("--crash", root: folder, argument: ArchiveRestoreCheckpoint.beforeMetadataSave.rawValue, killed: true)
            try runChild("--verify", root: folder, argument: "old")
            try runChild("--retry", root: folder, argument: "old")
            try runChild("--retry", root: folder, argument: "new")
        }
    }
    private static func thrownFailure(_ root: URL, point: ArchiveRestoreCheckpoint, notesOnly: Bool = false,
                                      retireBeforeFailure: Bool = false) async throws {
        let b = try await fixture(root, kind: notesOnly ? "notes-only" : "mixed")
        let store = try CaptureStore(root: root.appendingPathComponent("Target"), repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        store.backupFailureInjector = { observed in
            guard observed == point else { return }
            if retireBeforeFailure {
                // Model the finish() boundary after atomic retirement but
                // before cleanup succeeds. Only this owned fixture is renamed.
                let directory = store.root.appendingPathComponent(ManagementTransaction.directoryName)
                let active = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .first { UUID(uuidString: $0.lastPathComponent) != nil }!
                try files.moveItem(at: active, to: directory.appendingPathComponent("Finished-" + active.lastPathComponent))
            }
            throw CaptureStoreError.injectedInterruption
        }
        let committed = [.afterCommitMarkerPublish, .beforeFinish].contains(point) || (!notesOnly && point == .afterMetadataCommit)
        var result: ArchiveRestoreResult?
        var rejected = false
        do { result = try store.restoreBackup(from: root.appendingPathComponent("Fixture.dabinbackup")) }
        catch { rejected = true }
        try expect(rejected != committed, "A throw before commit rejects; a throw after commit returns a saved result")
        let repository = try CaptureRepository(root: store.root)
        try expect(try records(repository.load()) == (committed ? b.newRecords : b.oldRecords), "Thrown error never partially saves or undoes committed metadata")
        try expect(try workspaceBytes(store.root) == (committed ? b.newWorkspace : b.oldWorkspace), "Thrown error preserves the matching workspace")
        if committed {
            try expect(result?.warning != nil && store.hasPendingManagementRecovery, "Postcommit warning keeps maintenance admission closed")
            if retireBeforeFailure {
                try expect(try !ManagementTransaction.hasPending(in: store.root), "Retired receipt fixture has no live journal; the session latch supplies admission")
            }
            var blocked = false
            do { try store.save(captures: store.captures) } catch { blocked = true }
            try expect(blocked, "Existing store admission refuses background metadata writes while recovery is pending")
            store.startArchiveRepair()
            try expect(try records(repository.load()) == b.newRecords, "Maintenance admission retains exact committed receipt payloads")
            for (path, bytes) in b.incomingFiles {
                try expect(try Data(contentsOf: store.root.appendingPathComponent(path)) == bytes, "Postcommit failures never delete committed originals")
            }
        } else {
            try expect(result == nil && !store.hasPendingManagementRecovery, "Successful rollback returns ordinary failure with no live receipt")
            for path in b.incomingFiles.keys {
                try expect(!files.fileExists(atPath: store.root.appendingPathComponent(path).path), "Precommit compensation removes this attempt's copied original")
            }
        }
        try checkPreserved(root, b)
        try runChild("--verify", root: root, argument: committed ? "new" : "old")
    }
    private static func refusedEvidence(_ root: URL, kind: String) async throws {
        let b = try await fixture(root)
        let boundary: ArchiveRestoreCheckpoint = kind == "marked-missing-metadata" ? .afterCommitMarkerPublish
            : (kind == "committed-workspace-edit" ? .afterMetadataCommit : .afterWorkspacePublish)
        try runChild("--crash", root: root, argument: boundary.rawValue, killed: true)
        let target = root.appendingPathComponent("Target")
        let journal = target.appendingPathComponent(ManagementTransaction.directoryName)
        let active = try files.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil).first { UUID(uuidString: $0.lastPathComponent) != nil }!
        let workspace = target.appendingPathComponent(WorkspaceStore.filename)
        if kind == "workspace-inode" {
            try Data(contentsOf: workspace).write(to: workspace, options: .atomic)
        } else if kind == "workspace-edit" || kind == "committed-workspace-edit" {
            var snapshot = try JSONDecoder().decode(WorkspaceSnapshot.self, from: Data(contentsOf: workspace))
            snapshot.scratchpads[WorkspaceSnapshot.projectKey("External")] = WorkspaceScratchpad(text: "Independent writer", projectName: "External", updatedAt: Date())
            try encoded(snapshot).write(to: workspace, options: .atomic)
        } else if kind == "receipt-inode" {
            let receipt = active.appendingPathComponent("Transaction.json")
            try Data(contentsOf: receipt).write(to: receipt, options: .atomic)
        } else {
            let repository = try CaptureRepository(root: target)
            let added = try b.newRecords.filter { b.oldRecords[$0.key] == nil }.values.map { try JSONDecoder().decode(CaptureSnapshot.self, from: $0) }
            if kind == "marked-missing-metadata" {
                try repository.remove(ids: Set(added.map(\.id)))
            } else if kind == "partial-metadata" {
                try repository.saveSnapshots([added.first { $0.parentTaskID == nil }!])
            } else {
                let changed = added.map { snapshot -> CaptureSnapshot in
                    let value = Capture(snapshot: snapshot); value.title += " external edit"; return CaptureSnapshot(value)
                }
                try repository.saveSnapshots(changed)
            }
        }
        let workspaceBefore = try Data(contentsOf: workspace), receiptBefore = try hashInventory(active)
        let metadataBefore = try records(CaptureRepository(root: target).load())
        try runChild("--expect-refusal", root: root, argument: kind)
        try expect(try Data(contentsOf: workspace) == workspaceBefore && hashInventory(active) == receiptBefore,
                   "Refused recovery preserves workspace bytes and every recovery artifact")
        try expect(try records(CaptureRepository(root: target).load()) == metadataBefore, "Refused recovery does not manufacture or delete metadata")
        for (path, bytes) in b.incomingFiles {
            try expect(try Data(contentsOf: target.appendingPathComponent(path)) == bytes, "Refused recovery retains every copied original")
        }
        try checkPreserved(root, b)
    }
    private static func legacyReceipt(_ root: URL, committed: Bool, notesOnly: Bool) async throws {
        let b = try await fixture(root)
        let target = root.appendingPathComponent("Target")
        let repository = try CaptureRepository(root: target)
        let before = try repository.load()
        let oldWorkspace = try Data(contentsOf: target.appendingPathComponent(WorkspaceStore.filename))
        var workspace = try JSONDecoder().decode(WorkspaceSnapshot.self, from: oldWorkspace)
        workspace.scratchpads[WorkspaceSnapshot.projectKey("Legacy")] = WorkspaceScratchpad(text: "Version 1 notes", projectName: "Legacy", updatedAt: Date())
        let changed = before.map { snapshot -> CaptureSnapshot in
            let value = Capture(snapshot: snapshot); value.projectName = "Version 1"; value.updatedAt = Date(); return CaptureSnapshot(value)
        }
        let transaction = try ManagementTransaction.begin(root: target, snapshots: notesOnly ? [] : changed,
            metadataBefore: notesOnly ? [] : before, originalWorkspace: oldWorkspace, replacementWorkspace: encoded(workspace))
        try transaction.publishWorkspace {}
        if committed {
            if notesOnly { try transaction.markCommitted {} }
            else { try repository.saveSnapshots(changed) }
        }
        let journal = target.appendingPathComponent(ManagementTransaction.directoryName)
        let active = try files.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil).first { UUID(uuidString: $0.lastPathComponent) != nil }!
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: active.appendingPathComponent("Transaction.json"))) as! [String: Any]
        try expect(receipt["version"] as? Int == 1, "Organization API continues writing unchanged version 1 receipts")
        try ManagementTransaction.recover(in: target, existing: repository.load(), validate: repository.validateSnapshots)
        try expect(try records(repository.load()) == records(committed && !notesOnly ? changed : before), "Version 1 metadata recovery retains its original old/new meaning")
        try expect(try workspaceBytes(target) == (committed ? encoded(workspace) : b.oldWorkspace), "Version 1 notes-only and mixed transactions retain their commit boundary")
        try expect(try !ManagementTransaction.hasPending(in: target), "Version 1 receipt retires normally")
        try checkPreserved(root, b)
    }
    private static func admissionValidation(_ root: URL) async throws {
        let b = try await fixture(root)
        let target = root.appendingPathComponent("Target")
        let existing = try CaptureRepository(root: target).load()
        let inserted = try b.newRecords.filter { b.oldRecords[$0.key] == nil }.values.map { try JSONDecoder().decode(CaptureSnapshot.self, from: $0) }
        let old = try Data(contentsOf: target.appendingPathComponent(WorkspaceStore.filename))
        for additions in [[inserted[0], inserted[0]], [existing[0]]] {
            var refused = false
            do { _ = try ManagementTransaction.beginRestore(root: target, snapshots: additions, existing: existing,
                originalWorkspace: old, replacementWorkspace: b.newWorkspace!) } catch { refused = true }
            try expect(refused && (try !ManagementTransaction.hasPending(in: target)), "Version 2 refuses duplicate and already-existing identities before publication")
        }
        let illegal = Capture(snapshot: existing[0]); illegal.title += " not an organization edit"
        var refused = false
        do { _ = try ManagementTransaction.begin(root: target, snapshots: [CaptureSnapshot(illegal)], metadataBefore: [existing[0]],
            originalWorkspace: old, replacementWorkspace: b.newWorkspace!) } catch { refused = true }
        try expect(refused, "Version 1 allowed-field validation remains strict")
    }
    static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 4 {
            let root = URL(fileURLWithPath: args[2]).standardizedFileURL
            switch args[1] {
            case "--crash":
                guard let point = ArchiveRestoreCheckpoint(rawValue: args[3]) else { throw failure("Unknown checkpoint") }
                try crash(root, at: point)
            case "--verify", "--retry": try verify(root, committed: args[3] == "new", retry: args[1] == "--retry")
            case "--expect-refusal":
                _ = try baseline(root)
                var refused = false
                do {
                    let store = try CaptureStore(root: root.appendingPathComponent("Target"), repairArchiveOnOpen: false)
                    store.cancelArchiveRepair(); refused = store.hasPendingManagementRecovery
                } catch { refused = true }
                try expect(refused, "Changed metadata/workspace/evidence fails closed on a fresh open")
            default: throw failure("Unknown test child mode")
            }
            return
        }
        guard args.count == 1 else { throw failure("Unexpected test arguments") }
        let root = files.temporaryDirectory.appendingPathComponent("DaBinBackupRecovery-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try await recoveryMatrix(root)
        let failurePoints: [ArchiveRestoreCheckpoint] = [.beforeMetadataSave, .afterMetadataCommit, .afterCommitMarkerPublish, .beforeFinish]
        for point in failurePoints {
            for notesOnly in [false, true] {
                try await thrownFailure(root.appendingPathComponent("throw-\(point.rawValue)-\(notesOnly)"), point: point, notesOnly: notesOnly)
            }
        }
        try await thrownFailure(root.appendingPathComponent("throw-after-retirement"), point: .beforeFinish, retireBeforeFailure: true)
        for kind in ["workspace-inode", "workspace-edit", "committed-workspace-edit", "receipt-inode", "partial-metadata", "changed-metadata", "marked-missing-metadata"] {
            try await refusedEvidence(root.appendingPathComponent(kind), kind: kind)
        }
        for committed in [false, true] {
            for notesOnly in [false, true] {
                try await legacyReceipt(root.appendingPathComponent("v1-\(committed)-\(notesOnly)"), committed: committed, notesOnly: notesOnly)
            }
        }
        try await admissionValidation(root.appendingPathComponent("admission"))
        print("PASS: \(checks) parent checks; fresh child assertions cover additive restore SIGKILL recovery, two retries, notes-only, exact sentinel/source preservation, changed-evidence refusal and version 1 compatibility.")
    }
}
