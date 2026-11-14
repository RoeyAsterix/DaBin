import Foundation
import Darwin
import Carbon

/// Kills only a child copy of this test, inside a marked disposable archive.
/// Production recovery must distinguish precommit from committed metadata and
/// fail closed when externally replaced evidence cannot be trusted.
@main @MainActor struct ManagementRecoveryTests {
    private static let files = FileManager.default
    private static var checks = 0
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "ManagementRecoveryTests", code: checks,
                                        userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private static func snapshots(_ store: CaptureStore) throws -> [UUID: Data] {
        try Dictionary(uniqueKeysWithValues: (store.captures + store.trashedCaptures).map { ($0.id, try encoded(CaptureSnapshot($0))) })
    }
    private static let checkpoints: [(String, ManagementCheckpoint)] = [
        ("prepared", .afterJournalPrepared), ("before-workspace", .beforeWorkspacePublish),
        ("workspace", .afterWorkspacePublish), ("before-metadata", .beforeMetadataSave),
        ("metadata", .afterMetadataCommit), ("marker", .afterCommitMarkerPublish), ("finish", .beforeFinish)
    ]
    private struct Fixture {
        let root: URL
        let task: UUID
        let child: UUID
        let unrelated: UUID
        let priorTrash: UUID
        let originalURL: URL
        let bytes: Data
        let captures: [UUID: Data]
        let workspace: WorkspaceSnapshot
    }
    private static func fixture(_ root: URL) async throws -> Fixture {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        try workspace.createProject(name: "Source", colorHex: "556677")
        try workspace.createProject(name: "Other", colorHex: "8899AA")
        var bindings = workspace.snapshot
        bindings.projectShortcuts = ["Source": GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_J),
            modifiers: UInt32(optionKey | controlKey), keyLabel: "J")]
        try workspace.save(bindings)
        try workspace.setScratchpad(text: "Crash-safe authored notes\nעברית 日本語", project: "Source")
        let task = try store.createTask(text: "Owned child-process fixture", reminderAt: Date().addingTimeInterval(86_400), projectName: "Source")
        let bytes = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
        let child = try await store.importData(bytes, filename: "Owned.bin", projectName: "Source", parentTask: task)
        let unrelated = try store.createNote(text: "Unrelated content stays exact", projectName: "Other")
        let prior = try store.createNote(text: "Earlier trash stays separate", projectName: "Other")
        try store.moveToTrash(prior)
        try Data("owned management crash fixture".utf8).write(to: root.appendingPathComponent(".management-qa-owned"))
        return Fixture(root: root, task: task.id, child: child.id, unrelated: unrelated.id, priorTrash: prior.id,
            originalURL: store.managedURL(for: child)!, bytes: bytes, captures: try snapshots(store), workspace: workspace.snapshot)
    }
    private static func child(_ arguments: [String]) throws {
        guard arguments.count == 5 else { throw NSError(domain: "ManagementRecoveryTests", code: -1) }
        let root = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let checkpoint = arguments[3], operation = arguments[4]
        guard root.deletingLastPathComponent().lastPathComponent.hasPrefix("DaBinManagementRecovery-"),
              try Data(contentsOf: root.appendingPathComponent(".management-qa-owned")) == Data("owned management crash fixture".utf8),
              let hook = checkpoints.first(where: { $0.0 == checkpoint })?.1 else {
            throw NSError(domain: "ManagementRecoveryTests", code: -2)
        }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let workspace = WorkspaceStore(root: root)
        store.managementFailureInjector = { value in
            if value == hook {
                try Data(checkpoint.utf8).write(to: root.appendingPathComponent(".checkpoint-reached"), options: .atomic)
                guard Darwin.kill(Darwin.getpid(), SIGKILL) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                fatalError("SIGKILL returned without terminating the owned child")
            }
        }
        switch operation {
        case "rename": _ = try store.manageProject(name: "Source", action: .rename("Renamed"), workspace: workspace)
        case "archive":
            _ = try store.manageCards(captureIDs: Set(store.captures.filter { $0.projectName == "Source" }.map(\.id)),
                notes: [workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Source")]!], action: .archive, workspace: workspace)
        case "trash":
            _ = try store.manageCards(captureIDs: Set(store.captures.filter { $0.projectName == "Source" }.map(\.id)),
                notes: [workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Source")]!], action: .trash, workspace: workspace)
        default: throw NSError(domain: "ManagementRecoveryTests", code: -3)
        }
        throw NSError(domain: "ManagementRecoveryTests", code: -4,
                      userInfo: [NSLocalizedDescriptionKey: "Requested crash checkpoint was never reached"])
    }
    private static func crash(_ f: Fixture, checkpoint: String, operation: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--owned-crash", f.root.path, checkpoint, operation]
        process.environment = ProcessInfo.processInfo.environment
        try process.run()
        let deadline = Date().addingTimeInterval(12)
        while process.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        if process.isRunning { process.terminate(); throw NSError(domain: "ManagementRecoveryTests", code: -5) }
        process.waitUntilExit()
        try expect(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL,
                   "Owned child exits by actual SIGKILL at \(operation)/\(checkpoint)")
        try expect(try Data(contentsOf: f.root.appendingPathComponent(".checkpoint-reached")) == Data(checkpoint.utf8),
                   "Child reached the requested production transaction boundary")
    }
    private static func recover(_ f: Fixture, operation: String, committed: Bool) throws {
        let store = try CaptureStore(root: f.root, repairArchiveOnOpen: false); defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: f.root)
        try expect(!store.hasPendingManagementRecovery, "Valid interrupted organization automatically recovers")
        let captures = try snapshots(store)
        try expect(captures[f.unrelated] == f.captures[f.unrelated] && captures[f.priorTrash] == f.captures[f.priorTrash],
                   "Recovery leaves unrelated live and deleted content exact")
        if !committed {
            try expect(captures == f.captures && workspace.snapshot == f.workspace, "Precommit crash restores complete old capture and workspace state")
        } else if operation == "rename" {
            try expect(store.captures.filter { [f.task, f.child].contains($0.id) }.allSatisfy { $0.projectName == "Renamed" }
                       && !workspace.allProjectNames.contains("Source") && workspace.allProjectNames.contains("Renamed")
                       && workspace.snapshot.projectShortcuts?["Source"] == nil
                       && workspace.snapshot.projectShortcuts?["Renamed"] == f.workspace.projectShortcuts?["Source"]
                       && workspace.scratchpad(project: "Renamed") == f.workspace.scratchpads[WorkspaceSnapshot.projectKey("Source")]?.text,
                       "Committed rename recovers complete family and exact authored note under the new identity")
        } else if operation == "trash" {
            try expect(store.captures.map(\.id) == [f.unrelated] && Set(store.trashedCaptures.map(\.id)) == [f.task, f.child, f.priorTrash]
                       && workspace.scratchpad(project: "Source").isEmpty
                       && workspace.deletedScratchpads.contains { $0.note == f.workspace.scratchpads[WorkspaceSnapshot.projectKey("Source")] },
                       "Committed mixed deletion recovers both task family and exact note receipt")
        } else {
            try expect(captures == f.captures && Set(workspace.snapshot.archivedCaptureIDs ?? []) == [f.task]
                       && workspace.isNoteArchived(project: "Source"), "Committed workspace-only archive keeps its flags and leaves all capture payloads exact")
        }
        let child = (store.captures + store.trashedCaptures).first { $0.id == f.child }!
        try expect(try child.parentTaskID == f.task && store.managedURL(for: child) != nil
                   && store.managedURL(for: child).map { try Data(contentsOf: $0) } == f.bytes,
                   "Recovery retains attachment membership and exact managed original bytes")
        let reopened = try CaptureStore(root: f.root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
        try expect(try snapshots(reopened) == captures && WorkspaceStore(root: f.root).snapshot == workspace.snapshot
                   && !reopened.hasPendingManagementRecovery, "Recovery is idempotent on the next open")
    }
    private static func tamperedReceipt(_ root: URL, kind: String) async throws {
        let f = try await fixture(root)
        try crash(f, checkpoint: "workspace", operation: "rename")
        let pending = root.appendingPathComponent(ManagementTransaction.directoryName)
        let active = try files.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil).first { UUID(uuidString: $0.lastPathComponent) != nil }!
        let receipt = active.appendingPathComponent("Transaction.json")
        let original = try Data(contentsOf: receipt)
        let workspaceURL = root.appendingPathComponent(WorkspaceStore.filename)
        switch kind {
        case "receipt-inode":
            // Byte-identical replacement has a different inode.
            try original.write(to: receipt, options: .atomic)
        case "receipt-payload":
            let handle = try FileHandle(forWritingTo: receipt)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("{malformed external recovery bytes".utf8))
            try handle.close()
        case "external-workspace":
            var external = try JSONDecoder().decode(WorkspaceSnapshot.self, from: Data(contentsOf: workspaceURL))
            external.scratchpads[WorkspaceSnapshot.projectKey("Renamed")] = WorkspaceScratchpad(
                text: "A separate writer owns this exact note", projectName: "Renamed", updatedAt: Date())
            try encoded(external).write(to: workspaceURL, options: .atomic)
        default: throw NSError(domain: "ManagementRecoveryTests", code: -6)
        }
        let preservedReceipt = try Data(contentsOf: receipt)
        let workspaceBytes = try Data(contentsOf: workspaceURL)
        var refused = false
        var opened: CaptureStore?
        do { opened = try CaptureStore(root: root, repairArchiveOnOpen: false) }
        catch { refused = true }
        defer { opened?.cancelArchiveRepair() }
        if let store = opened {
            refused = store.hasPendingManagementRecovery
            if refused {
                var blocked = false
                do { _ = try store.manageProject(name: "Source", action: .delete, workspace: WorkspaceStore(root: root)) }
                catch { blocked = true }
                try expect(blocked, "Unverified journal prevents later organization mutations")
            }
        }
        try expect(refused, "Recovery fails closed on unverified \(kind) evidence")
        try expect(try Data(contentsOf: receipt) == preservedReceipt && Data(contentsOf: workspaceURL) == workspaceBytes
                   && Data(contentsOf: f.originalURL) == f.bytes,
                   "Refused recovery preserves the complete evidence, workspace and saved original")
    }
    /// No process kill or large buffer is needed to reject malformed recovery
    /// sizes. Sparse receipt growth is checked from metadata before any read.
    private static func boundedRecoveryFiles(_ root: URL) throws {
        for (name, length) in [("Transaction.sha256", UInt64(65)),
                               ("Commit.pending", UInt64(65)),
                               ("Transaction.json", UInt64(512_000_001))] {
            let archive = root.appendingPathComponent(name)
            try files.createDirectory(at: archive, withIntermediateDirectories: true)
            let saved = WorkspaceSnapshot()
            try WorkspaceStore.writeSnapshot(saved, at: archive)
            let workspaceURL = archive.appendingPathComponent(WorkspaceStore.filename)
            let workspaceBytes = try Data(contentsOf: workspaceURL)
            var replacement = saved
            replacement.mode = .scratchpad
            _ = try ManagementTransaction.begin(root: archive, snapshots: [], metadataBefore: [],
                originalWorkspace: workspaceBytes, replacementWorkspace: encoded(replacement))
            let pending = archive.appendingPathComponent(ManagementTransaction.directoryName)
            let active = try files.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)
                .first { UUID(uuidString: $0.lastPathComponent) != nil }!
            let changed = active.appendingPathComponent(name)
            let prefix = try Data(contentsOf: changed)
            let writer = try FileHandle(forWritingTo: changed)
            try writer.truncate(atOffset: length)
            try writer.close()
            let before = try files.attributesOfItem(atPath: changed.path)
            let entries = try files.contentsOfDirectory(atPath: active.path).sorted()
            var rejected = false
            do { try ManagementTransaction.recover(in: archive, existing: [], validate: { _ in }) }
            catch { rejected = true }
            let after = try files.attributesOfItem(atPath: changed.path)
            let reader = try FileHandle(forReadingFrom: changed)
            let retained = try reader.read(upToCount: prefix.count)
            try reader.close()
            let stillPending = try ManagementTransaction.hasPending(in: archive)
            let entriesAfter = try files.contentsOfDirectory(atPath: active.path).sorted()
            try expect(rejected && stillPending,
                       "Over-budget \(name) remains a blocking recovery receipt")
            try expect(before[.size] as? NSNumber == after[.size] as? NSNumber
                && before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber
                && retained == prefix && entriesAfter == entries,
                       "Rejected \(name) preserves its inode, size, original prefix and all recovery artifacts")
            try expect(try Data(contentsOf: workspaceURL) == workspaceBytes,
                       "An over-budget recovery file cannot publish or roll back workspace notes")
        }
    }

    /// Exercise the exact workspace re-read used by transaction planning,
    /// including a later external replacement after the initial live snapshot.
    /// Sparse growth never materializes a metadata-sized Data fixture.
    private static func boundedManagementWorkspace(_ root: URL) async throws {
        let f = try await fixture(root)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        let url = root.appendingPathComponent(WorkspaceStore.filename)
        let exact = Data("\n\t".utf8) + (try Data(contentsOf: url)) + Data(" \n".utf8)
        try exact.write(to: url, options: .atomic)
        try expect(try store.managementWorkspaceBytes(matching: workspace.snapshot) == exact,
            "Management planning retains exact noncanonical JSON bytes from the same validated workspace read")
        var prepared = false
        store.managementFailureInjector = { checkpoint in
            guard checkpoint == .afterJournalPrepared else { return }
            let pending = root.appendingPathComponent(ManagementTransaction.directoryName)
            guard let active = try files.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)
                    .first(where: { UUID(uuidString: $0.lastPathComponent) != nil }),
                  let object = try JSONSerialization.jsonObject(with: Data(contentsOf: active.appendingPathComponent("Transaction.json"))) as? [String: Any],
                  let saved = object["workspace"] as? [String: Any],
                  let original = saved["original"] as? String else {
                throw NSError(domain: "ManagementRecoveryTests", code: -7,
                    userInfo: [NSLocalizedDescriptionKey: "The real management transaction must retain its original workspace bytes"])
            }
            try expect(Data(base64Encoded: original) == exact,
                "The real management receipt receives exactly the bounded-read original, including JSON whitespace")
            prepared = true
            throw CaptureStoreError.injectedInterruption
        }
        do {
            _ = try store.manageProject(name: "Source", action: .rename("Must roll back"), workspace: workspace)
            throw NSError(domain: "ExpectedFailure", code: 1)
        } catch CaptureStoreError.injectedInterruption { }
        try expect(try prepared && Data(contentsOf: url) == exact && snapshots(store) == f.captures
            && !ManagementTransaction.hasPending(in: root),
            "A refused pre-publication management operation keeps exact workspace/captures and retires only its own receipt")
        store.managementFailureInjector = nil

        var external = workspace.snapshot
        external.scratchpads[WorkspaceSnapshot.projectKey("Source")]?.text = "Fictional outside writer's retained note"
        let externalBytes = try encoded(external)
        try externalBytes.write(to: url, options: .atomic)
        do {
            _ = try store.managementWorkspaceBytes(matching: workspace.snapshot)
            throw NSError(domain: "ExpectedFailure", code: 1)
        } catch let error as ProjectManagementError {
            try expect(error.localizedDescription == "Project notes changed before the operation could start.",
                "A changed management snapshot retains the existing user-facing conflict reason")
        }
        try expect(try Data(contentsOf: url) == externalBytes && snapshots(store) == f.captures,
            "A later outside workspace change is preserved without a metadata commit")

        let length = UInt64(WorkspaceStore.maximumSnapshotBytes) + 1
        let tail = Data("Fictional oversized external workspace tail".utf8)
        let writer = try FileHandle(forWritingTo: url)
        do {
            try writer.truncate(atOffset: length)
            try writer.seek(toOffset: length - UInt64(tail.count)); try writer.write(contentsOf: tail)
            try writer.close()
        } catch { try? writer.close(); throw error }
        let before = try files.attributesOfItem(atPath: url.path)
        var checkpointsReached = 0
        store.managementFailureInjector = { _ in checkpointsReached += 1 }
        do {
            _ = try store.managementWorkspaceBytes(matching: workspace.snapshot)
            throw NSError(domain: "ExpectedFailure", code: 1)
        } catch WorkspaceError.invalidArchive { }
        do {
            _ = try store.manageProject(name: "Source", action: .delete, workspace: workspace)
            throw NSError(domain: "ExpectedFailure", code: 1)
        } catch WorkspaceError.invalidArchive { }
        let protected = WorkspaceStore(root: root)
        try expect(protected.error != nil,
            "Reopening an oversized workspace reports its preserved unreadable state")
        do {
            try protected.setScratchpad(text: "Must not wipe original", project: "Source")
            throw NSError(domain: "ExpectedFailure", code: 1)
        } catch WorkspaceError.invalidArchive { }
        let after = try files.attributesOfItem(atPath: url.path)
        let reader = try FileHandle(forReadingFrom: url)
        let header = try reader.read(upToCount: externalBytes.count)
        try reader.seek(toOffset: length - UInt64(tail.count))
        let preservedTail = try reader.read(upToCount: tail.count)
        try reader.close()
        try expect((before[.size] as? NSNumber)?.uint64Value == length
            && (after[.size] as? NSNumber)?.uint64Value == length
            && before[.systemFileNumber] as? NSNumber != nil && before[.systemNumber] as? NSNumber != nil
            && before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber
            && before[.systemNumber] as? NSNumber == after[.systemNumber] as? NSNumber
            && header == externalBytes && preservedTail == tail,
            "Oversized management input keeps its exact inode, logical size, original header and tail without a full-body read")
        try expect(try checkpointsReached == 0 && snapshots(store) == f.captures
            && workspace.snapshot == f.workspace && !ManagementTransaction.hasPending(in: root)
            && Data(contentsOf: f.originalURL) == f.bytes,
            "Oversized workspace refusal creates no transaction or capture commit and preserves live notes and original bytes")
    }

    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--owned-crash" { try child(CommandLine.arguments); return }
        let root = files.temporaryDirectory.appendingPathComponent("DaBinManagementRecovery-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try boundedRecoveryFiles(root.appendingPathComponent("Bounded"))
        try await boundedManagementWorkspace(root.appendingPathComponent("BoundedManagementWorkspace"))
        for (checkpoint, _) in checkpoints {
            let f = try await fixture(root.appendingPathComponent("rename-" + checkpoint))
            try crash(f, checkpoint: checkpoint, operation: "rename")
            try recover(f, operation: "rename", committed: ["metadata", "marker", "finish"].contains(checkpoint))
        }
        for operation in ["trash", "archive"] {
            for checkpoint in ["workspace", "metadata", "marker"] {
                let f = try await fixture(root.appendingPathComponent(operation + "-" + checkpoint))
                try crash(f, checkpoint: checkpoint, operation: operation)
                try recover(f, operation: operation, committed: checkpoint == "marker" || (operation == "trash" && checkpoint == "metadata"))
            }
        }
        for kind in ["receipt-inode", "receipt-payload", "external-workspace"] {
            try await tamperedReceipt(root.appendingPathComponent(kind), kind: kind)
        }
        print("PASS: \(checks) checks across 16 owned SIGKILL interruptions, complete old/new recovery, note/original preservation, idempotence and changed-evidence fail-closed behavior.")
    }
}
