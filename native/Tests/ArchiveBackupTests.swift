import Foundation
import Darwin

/// Backup fixtures are synthetic; no application-support archive is opened.
@main
struct ArchiveBackupTests {
    @MainActor private static var checks = 0
    private static let files = FileManager.default
    @MainActor private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "ArchiveBackupTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func rejected(_ body: () throws -> Void, _ message: String) throws {
        var failed = false
        do { try body() } catch { failed = true }
        try expect(failed, message)
    }
    private static func inventory(_ root: URL) -> Set<String> {
        Set((files.enumerator(atPath: root.path)?.allObjects as? [String]) ?? [])
    }

    /// Shared recovery infrastructure may remain after a successful rollback.
    /// Exclude only the exact, empty root; any live receipt or extra file still
    /// makes the full inventory assertion fail.
    @MainActor private static func rollbackInventory(_ root: URL) throws -> Set<String> {
        var result = inventory(root)
        let journal = root.appendingPathComponent(ManagementTransaction.directoryName)
        if result.contains(ManagementTransaction.directoryName),
           try files.contentsOfDirectory(atPath: journal.path).isEmpty {
            result.remove(ManagementTransaction.directoryName)
        }
        return result
    }

    @MainActor private static func deletedNoteBackupTests(_ root: URL) throws {
        let source = try CaptureStore(root: root.appendingPathComponent("DeletedNoteSource"))
        let workspace = WorkspaceStore(root: source.root)
        try workspace.setScratchpad(text: "Recoverable note\nעברית 📝", project: "Recovery project")
        try workspace.setProjectColor(hex: "336699", for: "Recovery project")
        let copy = try source.capture(text: "Independent saved note copy", projectName: "Recovery project")[0]
        let receipt = try workspace.trashScratchpad(project: "Recovery project")
        try workspace.setScratchpad(text: "Newer live note stays live", project: "Recovery project")
        let backup = root.appendingPathComponent("DeletedNotes.dabinbackup")
        try source.exportBackup(to: backup)
        let target = try CaptureStore(root: root.appendingPathComponent("DeletedNoteTarget"))
        let targetWorkspace = WorkspaceStore(root: target.root)
        try targetWorkspace.setScratchpad(text: "Local recovery", project: "Local project")
        let local = try targetWorkspace.trashScratchpad(project: "Local project")
        _ = try target.restoreBackup(from: backup)
        try targetWorkspace.reload()
        try expect(Set(targetWorkspace.deletedScratchpads.map(\.id)) == Set([receipt.id, local.id])
            && targetWorkspace.deletedScratchpads.first { $0.id == receipt.id } == receipt,
                   "Backup restoration adds exact deleted-note content, edit/deletion dates and identity without discarding local recovery")
        try expect(targetWorkspace.scratchpad(project: "Recovery project") == "Newer live note stays live"
            && targetWorkspace.snapshot.projectColors == workspace.snapshot.projectColors
            && target.captures.first { $0.id == copy.id }?.originalText == copy.originalText,
                   "Live notes, project color and independently captured copies restore alongside recovery receipts")
        let beforeRepeat = targetWorkspace.snapshot
        _ = try target.restoreBackup(from: backup)
        try targetWorkspace.reload()
        try expect(targetWorkspace.snapshot == beforeRepeat && WorkspaceStore(root: target.root).snapshot == beforeRepeat,
                   "Repeated deleted-note backup restores are idempotent and survive restart")
        var conflicting = workspace.snapshot
        conflicting.deletedScratchpads = [WorkspaceDeletedScratchpad(id: receipt.id,
            note: WorkspaceScratchpad(text: "Different content under the same identity", projectName: receipt.note.projectName, updatedAt: receipt.note.updatedAt),
            deletedAt: receipt.deletedAt)]
        try workspace.save(conflicting)
        let conflictBackup = root.appendingPathComponent("ConflictingDeletedNotes.dabinbackup")
        try source.exportBackup(to: conflictBackup)
        let beforeInventory = inventory(target.root)
        let beforeBytes = try Data(contentsOf: target.root.appendingPathComponent(WorkspaceStore.filename))
        let beforeIDs = target.captures.map(\.id)
        try rejected({ _ = try target.restoreBackup(from: conflictBackup) }, "A conflicting deleted-note UUID requires explicit conflict resolution")
        try expect(inventory(target.root) == beforeInventory && target.captures.map(\.id) == beforeIDs
            && (try Data(contentsOf: target.root.appendingPathComponent(WorkspaceStore.filename))) == beforeBytes,
                   "Receipt conflict is detected before any capture, original or workspace bytes change")
        let legacy = try CaptureStore(root: root.appendingPathComponent("LegacyNotesSource"))
        try WorkspaceStore(root: legacy.root).setScratchpad(text: "Legacy workspace notes", project: "Legacy project")
        let legacyBackup = root.appendingPathComponent("LegacyNotes.dabinbackup")
        try legacy.exportBackup(to: legacyBackup)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyBackup.appendingPathComponent("Manifest.json"))) as! [String: Any]
        let legacyWorkspace = manifest["workspace"] as! [String: Any]
        try expect(legacyWorkspace["deletedScratchpads"] == nil, "An older-compatible workspace backup omits the additive recovery field")
        _ = try target.restoreBackup(from: legacyBackup)
        try targetWorkspace.reload()
        try expect(Set(targetWorkspace.deletedScratchpads.map(\.id)) == Set([receipt.id, local.id])
            && targetWorkspace.scratchpad(project: "Legacy project") == "Legacy workspace notes",
                   "Restoring a legacy workspace adds its notes and preserves all existing recovery receipts")
    }

    @MainActor private static func metadataBoundaryTests(_ root: URL) throws {
        let directory = root.appendingPathComponent("MetadataBounds")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let exact = directory.appendingPathComponent("exact.bin")
        let bytes = Data(repeating: 0x61, count: 4096)
        try bytes.write(to: exact)
        try expect(try ArchiveBackup.readMetadata(exact, maximumBytes: bytes.count, label: "Fixture") == bytes,
                   "Metadata at the exact byte budget is returned intact")
        try rejected({ _ = try ArchiveBackup.readMetadata(exact, maximumBytes: bytes.count - 1, label: "Fixture") },
                     "Metadata one byte above its budget is refused before parsing")
        let sparse = directory.appendingPathComponent("sparse.bin")
        let prefix = Data("Owned sparse metadata fixture".utf8)
        try prefix.write(to: sparse)
        let sparseWriter = try FileHandle(forWritingTo: sparse)
        try sparseWriter.truncate(atOffset: 64_000_001)
        try sparseWriter.close()
        let sparseBefore = try files.attributesOfItem(atPath: sparse.path)
        var rejectedBySize = false
        do { _ = try LocalMetadataReader.read(sparse, maximumBytes: bytes.count) }
        catch LocalMetadataReader.ReadError.tooLarge { rejectedBySize = true }
        let sparseAfter = try files.attributesOfItem(atPath: sparse.path)
        let sparseReader = try FileHandle(forReadingFrom: sparse)
        let retainedPrefix = try sparseReader.read(upToCount: prefix.count)
        try sparseReader.close()
        try expect(rejectedBySize, "A sparse metadata file is refused by its descriptor size before buffering or decoding")
        try expect(sparseBefore[.size] as? NSNumber == sparseAfter[.size] as? NSNumber
            && sparseBefore[.systemFileNumber] as? NSNumber == sparseAfter[.systemFileNumber] as? NSNumber
            && retainedPrefix == prefix, "Refusing sparse metadata preserves its inode, logical size and original prefix")
        let link = directory.appendingPathComponent("linked.bin")
        try files.createSymbolicLink(at: link, withDestinationURL: exact)
        try rejected({ _ = try ArchiveBackup.readMetadata(link, maximumBytes: bytes.count, label: "Fixture") },
                     "The bounded descriptor reader refuses a symbolic link")
        let fifo = directory.appendingPathComponent("pipe")
        try expect(fifo.path.withCString { Darwin.mkfifo($0, mode_t(0o600)) } == 0,
                   "Create an isolated special-file fixture")
        try rejected({ _ = try ArchiveBackup.readMetadata(fifo, maximumBytes: bytes.count, label: "Fixture") },
                     "Special metadata files are rejected without waiting for a writer")

        let source = try CaptureStore(root: directory.appendingPathComponent("Source"), repairArchiveOnOpen: false)
        let longText = String(repeating: "Saved authored text עברית 📝 ", count: 40_000)
        let capture = try source.createNote(text: longText)
        let sourceWorkspace = WorkspaceStore(root: source.root)
        let scratchpadText = String(repeating: "Saved workspace notes עברית 📝 ", count: 20_000)
        try sourceWorkspace.setScratchpad(text: scratchpadText, project: "Large notes")
        let backup = directory.appendingPathComponent("Large.dabinbackup")
        try source.exportBackup(to: backup)
        let manifestURL = backup.appendingPathComponent("Manifest.json")
        let checksumURL = backup.appendingPathComponent("Manifest.sha256")
        let manifestBytes = try Data(contentsOf: manifestURL)
        let checksumBytes = try Data(contentsOf: checksumURL)
        try expect(manifestBytes.count > 1024 * 1024 && manifestBytes.count < ArchiveBackup.maximumManifestBytes,
                   "The fixture includes legitimate multi-megabyte metadata with a scratchpad within its one-megabyte limit")
        let target = try CaptureStore(root: directory.appendingPathComponent("Target"), repairArchiveOnOpen: false)
        let sentinel = try target.createNote(text: "Keep this existing local note")
        _ = try target.restoreBackup(from: backup)
        try expect(target.captures.first { $0.id == capture.id }?.originalText == longText
            && WorkspaceStore(root: target.root).scratchpad(project: "Large notes") == scratchpadText
            && target.captures.first { $0.id == sentinel.id }?.originalText == sentinel.originalText,
                   "Large valid metadata restores exact authored text and preserves existing data")
        let baselineIDs = target.captures.map(\.id)
        let baselineWorkspace = try Data(contentsOf: target.root.appendingPathComponent(WorkspaceStore.filename))
        let baselineInventory = inventory(target.root)
        for name in ["Manifest.sha256", "Manifest.json"] {
            let file = backup.appendingPathComponent(name)
            let limit = name == "Manifest.json" ? ArchiveBackup.maximumManifestBytes : ArchiveBackup.maximumChecksumBytes
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(limit + 1))
            try handle.close()
            var sizeRejected = false
            do { _ = try target.restoreBackup(from: backup) }
            catch { sizeRejected = error.localizedDescription.contains("metadata limit") }
            try expect(sizeRejected, "Oversized \(name) is rejected at the file-size boundary")
            try expect(target.captures.map(\.id) == baselineIDs && inventory(target.root) == baselineInventory
                && (try Data(contentsOf: target.root.appendingPathComponent(WorkspaceStore.filename))) == baselineWorkspace,
                       "Oversized metadata leaves captures, workspace bytes and archive inventory unchanged")
            try (name == "Manifest.json" ? manifestBytes : checksumBytes).write(to: file)
        }
        for invalid in [Data(repeating: 0x66, count: 63), Data((String(repeating: "A", count: 64) + "\n").utf8),
                        Data([0xff, 0xfe])] {
            try invalid.write(to: checksumURL)
            try rejected({ _ = try target.restoreBackup(from: backup) }, "Malformed digest format cannot reach restore writes")
        }
        try checksumBytes.write(to: checksumURL)
        try expect(try Data(contentsOf: manifestURL) == manifestBytes,
                   "Rejected attempts never change the supplied backup manifest")
        try expect(try target.restoreBackup(from: backup).addedCount == 0,
                   "The unchanged valid version-one backup remains retryable after refused inputs")
    }

    @MainActor private static func storedWorkspaceBoundaryTests(_ root: URL, backup: URL) throws {
        let target = try CaptureStore(root: root.appendingPathComponent("StoredWorkspace"), repairArchiveOnOpen: false)
        defer { target.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: target.root)
        try workspace.setScratchpad(text: "Existing authored note עברית 📝", project: "Local notes")
        let originalSnapshot = workspace.snapshot
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        // Valid JSON with deliberately different whitespace must stay byte-exact
        // through read/rollback rather than being reconstructed from the model.
        let originalBytes = Data(" \n".utf8) + (try encoder.encode(originalSnapshot)) + Data("\n\t ".utf8)
        let url = target.root.appendingPathComponent(WorkspaceStore.filename)
        try originalBytes.write(to: url, options: .atomic)
        guard let stored = try WorkspaceStore.readStoredSnapshot(at: target.root) else {
            throw WorkspaceError.invalidArchive
        }
        try expect(stored.snapshot == originalSnapshot && stored.bytes == originalBytes,
                   "A stored workspace pairs its parsed notes with the exact bytes that were decoded")
        try expect(try WorkspaceStore.readSnapshot(at: target.root) == stored.snapshot,
                   "The legacy snapshot-only API retains the same validated workspace semantics")
        target.backupFailureInjector = { point in
            if point == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed }
        }
        try rejected({ _ = try target.restoreBackup(from: backup) }, "An interrupted merge reports its failed metadata commit")
        try expect(try Data(contentsOf: url) == originalBytes && target.captures.isEmpty,
                   "Failed restore rolls back the exact captured workspace bytes including original whitespace")

        var external = originalSnapshot
        external.scratchpads[WorkspaceSnapshot.projectKey("Local notes")] = WorkspaceScratchpad(
            text: "A later outside writer owns this note 日本語", projectName: "Local notes", updatedAt: Date())
        let externalBytes = Data("\n\n".utf8) + (try encoder.encode(external)) + Data("\t".utf8)
        let sentinel = target.root.appendingPathComponent("Preserved sentinel.txt")
        let sentinelBytes = Data("Independent original bytes".utf8)
        try sentinelBytes.write(to: sentinel, options: .withoutOverwriting)
        let manifestURL = backup.appendingPathComponent("Manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        var changed = false
        target.backupFailureInjector = { point in
            if point == .afterFileCopy, !changed {
                changed = true
                try externalBytes.write(to: url, options: .atomic)
            }
        }
        defer { target.backupFailureInjector = nil }
        var conflict = false
        do { _ = try target.restoreBackup(from: backup) }
        catch ArchiveBackupError.conflict(_) { conflict = true }
        try expect(changed && conflict && target.captures.isEmpty,
                   "An outside workspace change after planning is refused before workspace or metadata publication")
        try expect(try Data(contentsOf: url) == externalBytes && Data(contentsOf: sentinel) == sentinelBytes
                   && Data(contentsOf: manifestURL) == manifestBefore,
                   "Refused restore preserves exact outside-authored bytes, independent data and the backup")
        try expect(stored.snapshot == originalSnapshot && stored.bytes == originalBytes,
                   "A later file replacement cannot alter the snapshot/byte pair used to plan the merge")
        try expect(try !ManagementTransaction.hasPending(in: target.root),
                   "Refusing a changed prepublication workspace leaves no active organization receipt")
    }

    @MainActor private static func blankRichBackupNote(_ root: URL) throws {
        let source = try CaptureStore(root: root.appendingPathComponent("source"), repairArchiveOnOpen: false)
        let target = try CaptureStore(root: root.appendingPathComponent("target"), repairArchiveOnOpen: false)
        defer { source.cancelArchiveRepair(); target.cancelArchiveRepair() }
        let backupWorkspace = WorkspaceStore(root: source.root)
        let local = WorkspaceStore(root: target.root)
        let empty = try RichNoteDocument.encode(NSAttributedString(string: ""))
        let richText = "Fictional café meeting notes"
        let decomposedText = richText.decomposedStringWithCanonicalMapping
        let rich = try RichNoteDocument.encode(NSAttributedString(string: richText))
        try backupWorkspace.setScratchpad(text: "", richTextRTFD: empty, project: "Active")
        try backupWorkspace.setScratchpad(text: "", richTextRTFD: empty, project: "Archived")
        try backupWorkspace.setScratchpad(text: richText, richTextRTFD: rich, project: "Same text")
        try local.setScratchpad(text: "Original active brief", project: "Active")
        try local.setScratchpad(text: "Original archived brief", project: "Archived")
        try local.setScratchpad(text: richText, project: "Same text")
        try backupWorkspace.setScratchpad(text: richText, richTextRTFD: rich, project: "Normalized")
        try local.setScratchpad(text: decomposedText, project: "Normalized")
        let active = local.scratchpadNote(project: "Active"), archived = local.scratchpadNote(project: "Archived")
        _ = try target.manageCards(captureIDs: [], notes: [archived], action: .archive, workspace: local)
        let backup = root.appendingPathComponent("Rich notes.dabinbackup")
        try source.exportBackup(to: backup)
        _ = try target.restoreBackup(from: backup)
        let restored = WorkspaceStore(root: target.root)
        try expect(restored.scratchpadNote(project: "Active") == active && !restored.isNoteArchived(project: "Active"),
                   "Cleared RTFD from a backup cannot replace or hide an active plain-text note")
        try expect(restored.scratchpadNote(project: "Archived") == archived && restored.isNoteArchived(project: "Archived"),
                   "Cleared RTFD from a backup cannot replace or unarchive an existing archived note")
        try expect(restored.scratchpadNote(project: "Same text").richTextRTFD == rich,
                   "Matching authored text can still gain its backed-up formatting")
        let normalized = restored.scratchpadNote(project: "Normalized")
        try expect(!richText.utf8.elementsEqual(decomposedText.utf8) &&
                   normalized.text.utf8.elementsEqual(decomposedText.utf8) && normalized.richTextRTFD == nil,
                   "A canonically equivalent rich backup preserves the local authored bytes without applying mismatched formatting")
    }

    @MainActor private static func backupBeforeProjectRename(_ root: URL) throws {
        let store = try CaptureStore(root: root.appendingPathComponent("live"), repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: store.root)
        let oldName = "Café projects"
        let newName = "Studio projects"
        let text = "Discuss café samples"
        let rich = try RichNoteDocument.encode(NSAttributedString(string: text))
        try workspace.setScratchpad(text: text, richTextRTFD: rich, project: oldName)
        let note = workspace.scratchpadNote(project: oldName)
        _ = try store.manageCards(captureIDs: [], notes: [note], action: .archive, workspace: workspace)
        let receipt = try workspace.trashScratchpad(project: oldName)
        let previous = workspace.snapshot
        let backup = root.appendingPathComponent("Before rename.dabinbackup")
        try store.exportBackup(to: backup)
        _ = try store.manageProject(name: oldName, action: .rename(newName), workspace: workspace)
        try workspace.setScratchpad(text: "Current project brief", project: newName)
        _ = try store.restoreBackup(from: backup)
        let reopened = WorkspaceStore(root: store.root)
        let current = reopened.scratchpadNote(project: newName)
        guard let recovered = reopened.deletedScratchpads.first(where: { $0.id == receipt.id }) else {
            throw WorkspaceError.deletedScratchpadUnavailable
        }
        try expect(recovered.note.projectName == newName && recovered.wasArchived == true &&
                   recovered.note.text == text && recovered.note.richTextRTFD == rich,
                   "Restoring a pre-rename backup preserves the local placement and archive state of an identical receipt")
        try expect(current.text == "Current project brief" && !reopened.canRestoreDeletedScratchpad(id: receipt.id),
                   "The newer live note survives and cannot be overwritten by the reimported receipt")
        _ = try store.restoreBackup(from: backup)
        try expect(WorkspaceStore(root: store.root).snapshot == reopened.snapshot, "A second pre-rename backup import is idempotent")

        let sameRenderedText = text.decomposedStringWithCanonicalMapping
        let differentRich = try RichNoteDocument.encode(NSAttributedString(string: text, attributes: [.init("NSUnderline"): 1]))
        try expect(sameRenderedText == text && !sameRenderedText.utf8.elementsEqual(text.utf8) && differentRich != rich,
                   "The conflict fixtures distinguish changed Unicode bytes and formatting from a project rename")
        for (body, formatting, updatedAt, deletedAt) in [
            (sameRenderedText, rich, note.updatedAt, receipt.deletedAt),
            (text, differentRich, note.updatedAt, receipt.deletedAt),
            (text, rich, note.updatedAt.addingTimeInterval(1), receipt.deletedAt),
            (text, rich, note.updatedAt, receipt.deletedAt.addingTimeInterval(1))
        ] {
            var backupWithConflict = previous
            let alteredNote = WorkspaceScratchpad(text: body, projectName: oldName, updatedAt: updatedAt, richTextRTFD: formatting)
            backupWithConflict.deletedScratchpads = [WorkspaceDeletedScratchpad(id: receipt.id, note: alteredNote,
                                                                                 deletedAt: deletedAt, wasArchived: true)]
            try rejected({ _ = try WorkspaceSnapshot.merging(backupWithConflict, into: reopened.snapshot) },
                         "The same UUID cannot admit changed text bytes, formatted content or recovery timestamps")
        }
    }

    @MainActor static func main() throws {
        let root = files.temporaryDirectory.appendingPathComponent("DaBinWorkspaceBackup-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try blankRichBackupNote(root.appendingPathComponent("Blank rich note"))
        try backupBeforeProjectRename(root.appendingPathComponent("Renamed receipt"))
        let source = try CaptureStore(root: root.appendingPathComponent("Source"))
        let capture = try source.capture(text: "Reusable fictional client reply")[0]
        let workspace = WorkspaceStore(root: source.root)
        try workspace.setScratchpad(text: "A proposal to finish after lunch", project: "Client A")
        try workspace.setOnShelf([capture.id], included: true)
        try workspace.setSnippetName("Proposal reply", for: capture.id)
        try workspace.markInboxProcessed([capture.id])
        workspace.selectedProject = "Client A"
        let backup = root.appendingPathComponent("Complete.dabinbackup")
        try source.exportBackup(to: backup)
        try expect((try files.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700,
                   "The complete backup retains owner-only staging permissions inside any chosen parent folder")
        let manifest = try JSONDecoder().decode(ArchiveBackup.Manifest.self,
            from: Data(contentsOf: backup.appendingPathComponent("Manifest.json")))
        try expect(manifest.workspace == workspace.snapshot, "Backup records scratchpads, shelf references, snippet names, and processed Inbox IDs")

        let target = try CaptureStore(root: root.appendingPathComponent("Target"))
        let targetWorkspace = WorkspaceStore(root: target.root)
        try targetWorkspace.setScratchpad(text: "Keep my existing client work", project: "Client B")
        targetWorkspace.selectedProject = "Client B"
        let result = try target.restoreBackup(from: backup)
        try targetWorkspace.reload()
        try expect(result.addedCount == 1 && targetWorkspace.scratchpad(project: "Client A") == "A proposal to finish after lunch",
                   "Restore brings notes back with their project captures")
        try expect(targetWorkspace.scratchpad(project: "Client B") == "Keep my existing client work" && targetWorkspace.selectedProject == "Client B",
                   "Restore preserves unrelated authored text and the active workspace")
        try expect(targetWorkspace.shelfCaptureIDs.contains(capture.id)
                   && targetWorkspace.snippetName(for: capture.id) == "Proposal reply"
                   && targetWorkspace.processedInboxIDs.contains(capture.id), "Restored references point to the same capture identity")
        let beforeRepeat = targetWorkspace.snapshot
        let repeated = try target.restoreBackup(from: backup)
        try targetWorkspace.reload()
        try expect(repeated.addedCount == 0 && targetWorkspace.snapshot == beforeRepeat, "Workspace restoration is idempotent")
        try expect(WorkspaceStore(root: target.root).snapshot == beforeRepeat, "Restored workspace survives reopening")

        let notesOnlySource = try CaptureStore(root: root.appendingPathComponent("NotesOnlySource"))
        let notes = WorkspaceStore(root: notesOnlySource.root)
        try notes.setScratchpad(text: "A scratchpad survives without any captures", project: nil)
        let notesBackup = root.appendingPathComponent("NotesOnly.dabinbackup")
        try notesOnlySource.exportBackup(to: notesBackup)
        let notesOnlyTarget = try CaptureStore(root: root.appendingPathComponent("NotesOnlyTarget"))
        let notesResult = try notesOnlyTarget.restoreBackup(from: notesBackup)
        try expect(notesResult.addedCount == 0 && WorkspaceStore(root: notesOnlyTarget.root).scratchpad(project: nil) == notes.scratchpad(project: nil),
                   "A workspace-only backup restores even with zero new capture records")

        let conflicting = try CaptureStore(root: root.appendingPathComponent("Conflicting"))
        let conflictWorkspace = WorkspaceStore(root: conflicting.root)
        try conflictWorkspace.setScratchpad(text: "Newer authored text must survive", project: "Client A")
        let beforeConflict = inventory(conflicting.root)
        let conflictBytes = try Data(contentsOf: conflicting.root.appendingPathComponent(WorkspaceStore.filename))
        try rejected({ _ = try conflicting.restoreBackup(from: backup) }, "Different scratchpad contents require conflict resolution")
        try expect(conflicting.captures.isEmpty && inventory(conflicting.root) == beforeConflict
                   && (try Data(contentsOf: conflicting.root.appendingPathComponent(WorkspaceStore.filename))) == conflictBytes,
                   "Workspace conflict is found before files or metadata are written")
        let aliasConflict = try CaptureStore(root: root.appendingPathComponent("AliasConflict"))
        let aliasWorkspace = WorkspaceStore(root: aliasConflict.root)
        try aliasWorkspace.setSnippetName("My current name", for: capture.id)
        try rejected({ _ = try aliasConflict.restoreBackup(from: backup) }, "A backup never replaces a different named snippet")
        try expect(WorkspaceStore(root: aliasConflict.root).snippetName(for: capture.id) == "My current name", "The current snippet name remains intact")

        for hasExistingWorkspace in [false, true] {
            let failed = try CaptureStore(root: root.appendingPathComponent("Failure-\(hasExistingWorkspace)"))
            if hasExistingWorkspace { try WorkspaceStore(root: failed.root).setScratchpad(text: "Keep current text", project: "Client B") }
            let workspaceURL = failed.root.appendingPathComponent(WorkspaceStore.filename)
            let originalBytes = try? Data(contentsOf: workspaceURL)
            let before = inventory(failed.root)
            failed.backupFailureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
            try rejected({ _ = try failed.restoreBackup(from: backup) }, "A failure after writing workspace data is reported")
            try expect(failed.captures.isEmpty && (try rollbackInventory(failed.root)) == before && (try? Data(contentsOf: workspaceURL)) == originalBytes,
                       "Failed restore rolls back workspace bytes and capture files together")
        }
        let failedCommit = try CaptureStore(root: root.appendingPathComponent("FailedCommit"))
        let originalInventory = inventory(failedCommit.root)
        try rejected({
            _ = try ArchiveBackup.restore(from: backup, into: failedCommit.root, existing: [], validate: { _ in },
                checkpoint: { _ in }, commit: { _ in throw CaptureStoreError.importVerificationFailed })
        }, "A metadata transaction failure is reported after workspace staging")
        try expect((try rollbackInventory(failedCommit.root)) == originalInventory && (try WorkspaceStore.readSnapshot(at: failedCommit.root)) == nil,
                   "A failed metadata commit removes only this attempt's workspace data")

        let editedDuringRestore = try CaptureStore(root: root.appendingPathComponent("EditedDuringRestore"))
        editedDuringRestore.backupFailureInjector = { point in
            if point == .beforeMetadataSave {
                // An independent writer bypasses the app's correct pending-
                // transaction admission guard; preserve those external bytes.
                var external = WorkspaceStore(root: editedDuringRestore.root).snapshot
                external.scratchpads[WorkspaceSnapshot.projectKey("Client A")] = WorkspaceScratchpad(
                    text: "An external edit must survive rollback", projectName: "Client A", updatedAt: Date())
                try JSONEncoder().encode(external).write(
                    to: editedDuringRestore.root.appendingPathComponent(WorkspaceStore.filename), options: .atomic)
                throw CaptureStoreError.importVerificationFailed
            }
        }
        var preservedChange = false
        do { _ = try editedDuringRestore.restoreBackup(from: backup) }
        catch ArchiveBackupError.rollbackIncomplete(_) { preservedChange = true }
        try expect(preservedChange && WorkspaceStore(root: editedDuringRestore.root).scratchpad(project: "Client A") == "An external edit must survive rollback",
                   "Rollback preserves and reports workspace edits made after restore wrote its version")

        let legacySource = try CaptureStore(root: root.appendingPathComponent("LegacySource"))
        _ = try legacySource.capture(text: "A capture without a workspace")
        let legacyBackup = root.appendingPathComponent("Legacy.dabinbackup")
        try legacySource.exportBackup(to: legacyBackup)
        let legacyManifest = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyBackup.appendingPathComponent("Manifest.json"))) as! [String: Any]
        try expect(legacyManifest["workspace"] == nil, "Legacy backup manifest may omit workspace data")
        let beforeLegacy = targetWorkspace.snapshot
        _ = try target.restoreBackup(from: legacyBackup)
        try expect(try WorkspaceStore.readSnapshot(at: target.root) == beforeLegacy, "An older backup leaves all workspace notes and preferences untouched")

        let unsafe = try CaptureStore(root: root.appendingPathComponent("Unsafe"))
        let outside = root.appendingPathComponent("Outside.json")
        try Data("private outside text".utf8).write(to: outside)
        try files.createSymbolicLink(at: unsafe.root.appendingPathComponent(WorkspaceStore.filename), withDestinationURL: outside)
        try rejected({ _ = try unsafe.restoreBackup(from: backup) }, "Restore rejects a symbolic-link workspace")
        try rejected({ try unsafe.exportBackup(to: root.appendingPathComponent("Unsafe.dabinbackup")) }, "Export rejects a symbolic-link workspace")
        try expect(try String(contentsOf: outside, encoding: .utf8) == "private outside text", "Workspace backup never reads or changes the external link target")
        let dangling = try CaptureStore(root: root.appendingPathComponent("Dangling"))
        try files.createSymbolicLink(at: dangling.root.appendingPathComponent(WorkspaceStore.filename), withDestinationURL: root.appendingPathComponent("Missing.json"))
        try rejected({ _ = try dangling.restoreBackup(from: backup) }, "Restore rejects dangling workspace links before writing")
        try deletedNoteBackupTests(root)
        try metadataBoundaryTests(root)
        try storedWorkspaceBoundaryTests(root, backup: backup)
        print("PASS: \(checks) workspace backup, conflict, rollback, restart, and legacy checks.")
    }
}
