import Foundation

/// Selected cards and authored notes are one transaction. Fixtures never use
/// the personal archive, clipboard, notifications or external file locations.
@main @MainActor struct CardManagementTests {
    private static var checks = 0
    private static let files = FileManager.default
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "CardManagementTests", code: checks,
                                        userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func rejects(_ action: () throws -> Void, _ message: String) throws {
        var rejected = false
        do { try action() } catch { rejected = true }
        try expect(rejected, message)
    }
    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private static func snapshots(_ store: CaptureStore) throws -> [UUID: Data] {
        try Dictionary(uniqueKeysWithValues: (store.captures + store.trashedCaptures).map {
            ($0.id, try encoded(CaptureSnapshot($0)))
        })
    }
    private static func capture(_ id: UUID, _ store: CaptureStore) throws -> Capture {
        guard let value = (store.captures + store.trashedCaptures).first(where: { $0.id == id }) else {
            throw NSError(domain: "CardManagementTests", code: -1)
        }
        return value
    }
    private struct Fixture {
        let store: CaptureStore
        let workspace: WorkspaceStore
        let task: UUID
        let child: UUID
        let caption: UUID
        let unrelated: UUID
        let priorTrash: UUID
        let note: WorkspaceScratchpad
        let bytes: Data
    }
    private static func fixture(_ root: URL) async throws -> Fixture {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let workspace = WorkspaceStore(root: root)
        try workspace.createProject(name: "Source", colorHex: "6699CC")
        try workspace.createProject(name: "Other", colorHex: "CC9966")
        try workspace.setScratchpad(text: " Exact source notes\nעברית 日本語 🦉\n", project: "Source")
        try workspace.setScratchpad(text: "Unrelated authored note", project: "Other")
        let note = workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Source")]!
        let task = try store.createTask(text: "Plan next week", reminderAt: Date().addingTimeInterval(86_400),
            planning: TaskPlanning(plannedDay: CaptureCalendar.dayString(Date()), priority: .high,
                effortMinutes: 25, checklist: [TaskChecklistItem(text: "Keep checklist café")]), projectName: "Source")
        _ = try store.appendComment(task, text: "Keep comment thread")
        let bytes = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 9) })
        let child = try await store.importData(bytes, filename: "Original.bin", projectName: "Source", parentTask: task)
        let caption = try store.createNote(text: "Selected caption", projectName: "Source")
        let unrelated = try store.createNote(text: "Unrelated capture", projectName: "Other")
        let prior = try store.createNote(text: "Earlier deleted capture", projectName: "Source")
        try store.moveToTrash(prior)
        return Fixture(store: store, workspace: workspace, task: task.id, child: child.id,
            caption: caption.id, unrelated: unrelated.id, priorTrash: prior.id, note: note, bytes: bytes)
    }
    private static func original(_ f: Fixture, store: CaptureStore? = nil) throws {
        let store = store ?? f.store
        try expect(try store.managedURL(for: capture(f.child, store)).map { try Data(contentsOf: $0) } == f.bytes,
                   "The saved original is byte-identical after card management")
    }
    private static func archiveFamilies(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store)
        let result = try f.store.manageCards(captureIDs: [f.task, f.child, f.caption], notes: [f.note], action: .archive, workspace: f.workspace)
        try expect(Set(result.affectedCaptureIDs) == [f.task, f.child, f.caption]
                   && result.affectedCaptureIDs.count == 3 && result.affectedNoteProjectKeys == [WorkspaceSnapshot.projectKey("Source")],
                   "Mixed selection reports each family member and note exactly once")
        try expect(Set(f.workspace.snapshot.archivedCaptureIDs ?? []) == [f.task, f.caption],
                   "Selecting a task and its child archives the parent without a redundant child flag")
        for id in [f.task, f.child, f.caption] {
            try expect(try f.workspace.isCaptureArchived(capture(id, f.store), in: f.store.captures), "Selected family and caption are effectively archived")
        }
        try expect(try !f.workspace.isCaptureArchived(capture(f.unrelated, f.store), in: f.store.captures)
                   && !f.workspace.isProjectArchived("Source") && f.workspace.isNoteArchived(project: "Source"),
                   "Card archive leaves unrelated cards and its containing project active")
        try expect(try snapshots(f.store) == before && f.workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Source")] == f.note,
                   "Archive preserves exact reminders, planning, comments, dates and authored note bytes")
        try expect(Set([f.task, f.child, f.caption]).isSubset(of: f.workspace.processedInboxIDs), "Explicitly archived content is protected from automatic retention")
        let reopenedWorkspace = WorkspaceStore(root: root)
        try expect(reopenedWorkspace.snapshot == f.workspace.snapshot, "Mixed archive metadata persists")
        _ = try f.store.manageCards(captureIDs: [f.task, f.caption], notes: [f.note], action: .restore, workspace: f.workspace)
        try expect(f.workspace.snapshot.archivedCaptureIDs?.isEmpty ?? true, "Parent restoration clears inherited family archive state")
        try expect(!f.workspace.isNoteArchived(project: "Source"), "Selected notes are restored independently")
        _ = try f.store.manageCards(captureIDs: [f.child], notes: [], action: .archive, workspace: f.workspace)
        _ = try f.store.manageCards(captureIDs: [f.task, f.child], notes: [], action: .archive, workspace: f.workspace)
        try rejects({ _ = try f.store.manageCards(captureIDs: [f.child], notes: [], action: .restore, workspace: f.workspace) },
                    "An attachment cannot restore itself through an archived parent")
        _ = try f.store.manageCards(captureIDs: [f.task], notes: [], action: .restore, workspace: f.workspace)
        try expect(Set(f.workspace.snapshot.archivedCaptureIDs ?? []) == [f.child], "Restoring a parent preserves its child's preexisting independent archive flag")
        _ = try f.store.manageProject(name: "Source", action: .archive, workspace: f.workspace)
        try rejects({ _ = try f.store.manageCards(captureIDs: [f.child], notes: [], action: .restore, workspace: f.workspace) },
                    "A card cannot restore through an archived project")
        try rejects({ _ = try f.store.manageCards(captureIDs: [], notes: [f.note], action: .restore, workspace: f.workspace) },
                    "A note cannot restore through an archived project")
        _ = try f.store.manageProject(name: "Source", action: .restore, workspace: f.workspace)
        _ = try f.store.manageCards(captureIDs: [f.child], notes: [], action: .restore, workspace: f.workspace)
        try expect(try snapshots(f.store) == before, "Archive and restore never mutate stored capture payloads")
        try original(f)
    }
    private static func mixedTrashAndRestore(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store)
        let unrelatedNote = f.workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Other")]
        let result = try f.store.manageCards(captureIDs: [f.task, f.child, f.caption], notes: [f.note], action: .trash, workspace: f.workspace)
        try expect(Set(result.affectedCaptureIDs) == [f.task, f.child, f.caption] && result.changedCaptureCount == 3, "Trash deduplicates selected parent and attachment")
        try expect(f.store.captures.map(\.id) == [f.unrelated]
                   && Set(f.store.trashedCaptures.map(\.id)) == [f.task, f.child, f.caption, f.priorTrash], "Mixed deletion is recoverable and preserves earlier trash")
        let receipt = f.workspace.deletedScratchpads.first { $0.note == f.note }
        try expect(receipt != nil && f.workspace.scratchpad(project: "Source").isEmpty
                   && f.workspace.allProjectNames.contains("Source"), "Card deletion retains its project and stores an exact note recovery receipt")
        try expect(try encoded(CaptureSnapshot(capture(f.priorTrash, f.store))) == before[f.priorTrash]
                   && encoded(CaptureSnapshot(capture(f.unrelated, f.store))) == before[f.unrelated]
                   && f.workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Other")] == unrelatedNote,
                   "Earlier trash and unrelated capture/note are byte-identical")
        let parent = try capture(f.task, f.store), child = try capture(f.child, f.store)
        let previous = try JSONDecoder().decode(CaptureSnapshot.self, from: before[f.task]!)
        try expect(parent.deletedAt == child.deletedAt && parent.deletedAt != nil && child.parentTaskID == f.task
                   && parent.reminderRevision == previous.reminderRevision + 1 && parent.reminderAt == previous.reminderAt,
                   "Family deletion shares a recovery timestamp and invalidates delayed notifications without losing the reminder")
        try original(f)
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        try expect(try snapshots(reopened) == snapshots(f.store) && workspace.snapshot == f.workspace.snapshot, "All parts of a mixed delete survive reopening")
        try reopened.restoreFromTrash(capture(f.task, reopened))
        try workspace.restoreDeletedScratchpad(id: receipt!.id)
        try expect(Set(reopened.captures.map(\.id)) == [f.task, f.child, f.unrelated]
                   && Set(reopened.trashedCaptures.map(\.id)) == [f.caption, f.priorTrash], "Restoring a task restores its family without unrelated selections or earlier trash")
        try expect(workspace.scratchpad(project: "Source") == f.note.text && workspace.deletedScratchpads.isEmpty, "Authored notes restore exactly once")
        try original(f, store: reopened)
    }
    private static func validationAndRollback(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store), originalWorkspace = f.workspace.snapshot
        let stale = WorkspaceScratchpad(text: "Stale editor text", projectName: "Source", updatedAt: f.note.updatedAt)
        for notes in [[stale], [f.note, f.note]] {
            try rejects({ _ = try f.store.manageCards(captureIDs: [f.task], notes: notes, action: .trash, workspace: f.workspace) },
                        "Stale or duplicated note selection rejects the entire batch")
        }
        let invalidSelections: [Set<UUID>] = [[f.task, UUID()], [f.task, f.priorTrash]]
        for ids in invalidSelections {
            try rejects({ _ = try f.store.manageCards(captureIDs: ids, notes: [f.note], action: .trash, workspace: f.workspace) },
                        "Missing or already-trashed selection rejects the entire batch")
        }
        try expect(try snapshots(f.store) == before && f.workspace.snapshot == originalWorkspace, "Invalid mixed selection makes no partial writes")
        for action in [CardManagementAction.archive, .trash] {
            for checkpoint in [ManagementCheckpoint.afterJournalPrepared, .beforeWorkspacePublish, .afterWorkspacePublish, .beforeMetadataSave] {
                let bytes = try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))
                f.store.managementFailureInjector = { if $0 == checkpoint { throw CaptureStoreError.importVerificationFailed } }
                try rejects({ _ = try f.store.manageCards(captureIDs: [f.task, f.caption], notes: [f.note], action: action, workspace: f.workspace) },
                            "Injected precommit mixed selection failure throws at \(checkpoint)")
                f.store.managementFailureInjector = nil
                try expect(try snapshots(f.store) == before && f.workspace.snapshot == originalWorkspace
                           && Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename)) == bytes,
                           "Failed mixed operation rolls back capture metadata and exact workspace bytes together")
                try expect(!f.store.hasPendingManagementRecovery, "Successful rollback permits the next operation")
                try original(f)
            }
        }
        var object = try JSONSerialization.jsonObject(with: encoded(originalWorkspace)) as! [String: Any]
        for key in ["archivedProjects", "archivedCaptureIDs", "archivedNoteProjectKeys"] { object.removeValue(forKey: key) }
        let old = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        try expect(try old.validated().scratchpads == originalWorkspace.scratchpads
                   && old.archivedCaptureIDs == nil && old.archivedNoteProjectKeys == nil,
                   "Older workspace files decode with no invented archived items or lost notes")
    }
    private static func backupArchiveChoices(_ root: URL) async throws {
        let f = try await fixture(root.appendingPathComponent("source")); defer { f.store.cancelArchiveRepair() }
        let activeBackup = root.appendingPathComponent("Active.dabinbackup")
        try f.store.exportBackup(to: activeBackup)
        _ = try f.store.manageCards(captureIDs: [f.task, f.caption], notes: [f.note], action: .archive, workspace: f.workspace)
        _ = try f.store.manageProject(name: "Source", action: .archive, workspace: f.workspace)
        let archivedBackup = root.appendingPathComponent("Archived.dabinbackup")
        try f.store.exportBackup(to: archivedBackup)
        _ = try f.store.manageProject(name: "Source", action: .restore, workspace: f.workspace)
        _ = try f.store.manageCards(captureIDs: [f.task, f.caption], notes: [f.note], action: .restore, workspace: f.workspace)
        _ = try f.store.restoreBackup(from: archivedBackup)
        try f.workspace.reload()
        try expect(!f.workspace.isProjectArchived("Source") && !f.workspace.isNoteArchived(project: "Source")
                   && (f.workspace.snapshot.archivedCaptureIDs?.isEmpty ?? true),
                   "An older backup cannot rearchive existing cards, notes or projects explicitly restored by the user")
        _ = try f.store.manageCards(captureIDs: [f.task], notes: [], action: .archive, workspace: f.workspace)
        _ = try f.store.restoreBackup(from: activeBackup)
        try f.workspace.reload()
        try expect(Set(f.workspace.snapshot.archivedCaptureIDs ?? []) == [f.task],
                   "An active older backup cannot unarchive an existing intentionally archived task")
        try original(f)

        for existingMarker in [true, false] {
            let target = try CaptureStore(root: root.appendingPathComponent("target-\(existingMarker)"), repairArchiveOnOpen: false)
            defer { target.cancelArchiveRepair() }
            let workspace = WorkspaceStore(root: target.root)
            if existingMarker { try workspace.createProject(name: "Source", colorHex: "123456") }
            let local = try target.createNote(text: "Local active capture", projectName: "Source")
            _ = try target.restoreBackup(from: archivedBackup)
            try workspace.reload()
            try expect(!workspace.isProjectArchived("Source") && !workspace.isCaptureArchived(local, in: target.captures),
                       "A currently active project stays active whether represented by a marker or only live content")
            try expect(workspace.isNoteArchived(project: "Source") && workspace.scratchpad(project: "Source") == f.note.text,
                       "A newly restored authored note retains its backup archive flag even when its destination marker was empty")
            try expect(try workspace.isCaptureArchived(capture(f.task, target), in: target.captures)
                       && workspace.isCaptureArchived(capture(f.child, target), in: target.captures),
                       "Newly imported archived task families retain their independent archive flags")
            try original(f, store: target)
            let beforeRepeat = workspace.snapshot
            _ = try target.restoreBackup(from: archivedBackup)
            try workspace.reload()
            try expect(workspace.snapshot == beforeRepeat, "Repeated archived restore is idempotent")
        }
    }

    private static func archivedNoteDeletion(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        try workspace.setScratchpad(text: "Independently archived note", project: "Notes")
        let note = workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Notes")]!
        _ = try store.manageCards(captureIDs: [], notes: [note], action: .archive, workspace: workspace)
        _ = try store.manageProject(name: "Notes", action: .delete, workspace: workspace)
        let receipt = workspace.deletedScratchpads.first { $0.note == note }!
        try workspace.restoreDeletedScratchpad(id: receipt.id)
        try expect(workspace.scratchpad(project: "Notes") == note.text && workspace.isNoteArchived(project: "Notes")
                   && !workspace.isProjectArchived("Notes"),
                   "Restoring a deleted project's independently archived note keeps that note archived without archiving its restored project")
    }

    private static func pendingProjectNotes(_ root: URL) async throws {
        let f = try await fixture(root)
        defer { f.store.cancelArchiveRepair() }
        let text = "Unpublished changes to the Source project notes"
        f.workspace.stageScratchpad(text: text, richTextRTFD: nil, project: "Source")
        try rejects({
            _ = try f.store.manageCards(captureIDs: [f.task], notes: [f.note], action: .trash, workspace: f.workspace)
        }, "A mixed delete protects a selected project note with pending edits")
        try expect(f.store.captures.contains { $0.id == f.task } && f.workspace.scratchpad(project: "Source") == text,
                   "A rejected delete preserves the whole selection and pending text")
        for action in [CardManagementAction.archive, .restore, .trash] {
            _ = try f.store.manageCards(captureIDs: [f.caption], notes: [], action: action, workspace: f.workspace)
            try expect(f.workspace.scratchpad(project: "Source") == text && f.workspace.hasUnsavedChanges,
                       "Unrelated card actions retain the original pending note")
        }
        try f.workspace.flushPendingScratchpads()
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopened.cancelArchiveRepair() }
        try expect(reopened.trashedCaptures.contains { $0.id == f.caption }
            && WorkspaceStore(root: root).scratchpad(project: "Source") == text,
                   "Reopening recovers the deleted card and the independently saved note")
    }

    private static func deletedNoteVisibility(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        let project = "Field guide"
        let key = WorkspaceSnapshot.projectKey(project)
        try workspace.setScratchpad(text: "Original field notes", project: project)
        let original = workspace.scratchpadNote(project: project)
        _ = try store.manageCards(captureIDs: [], notes: [original], action: .archive, workspace: workspace)
        _ = try store.manageProject(name: project, action: .delete, workspace: workspace)
        let receipt = try requireDeletedNote(workspace.deletedScratchpads.first)
        try expect(!workspace.isNoteArchived(project: project), "The empty project slot is free of the deleted note's archive flag")
        let reopened = WorkspaceStore(root: root)
        try reopened.restoreDeletedScratchpad(id: receipt.id)
        try expect(reopened.scratchpadNote(project: project) == original && reopened.isNoteArchived(project: project),
                   "Restoring an archived note after a restart restores its text and archive choice")
        let again = try reopened.trashScratchpad(project: project)
        try reopened.setScratchpad(text: "New brief under the same name", project: project)
        try expect(!reopened.isNoteArchived(project: project), "A replacement note is immediately visible")
        try rejects({ try reopened.restoreDeletedScratchpad(id: again.id) }, "The original cannot overwrite a replacement note")
        let current = reopened.scratchpadNote(project: project)
        _ = try store.manageCards(captureIDs: [], notes: [current], action: .archive, workspace: reopened)
        try reopened.permanentDeleteScratchpad(id: again.id)
        let final = WorkspaceStore(root: root)
        try expect(final.scratchpadNote(project: project) == current && final.isNoteArchived(project: project),
                   "Permanently deleting the old note preserves the new note and its own archive choice")
        _ = try store.manageProject(name: project, action: .delete, workspace: final)
        try final.permanentDeleteScratchpad(id: requireDeletedNote(final.deletedScratchpads.first).id)
        try final.createProject(name: project, colorHex: "AB1234")
        try final.setScratchpad(text: "Fresh notebook", project: project)
        let recreated = WorkspaceStore(root: root)
        try expect(recreated.snapshot.scratchpads[key]?.text == "Fresh notebook" && !recreated.isNoteArchived(project: project),
                   "Recreating a deleted project by name leaves its newly authored note visible after restart")
    }

    private static func requireDeletedNote(_ item: WorkspaceDeletedScratchpad?) throws -> WorkspaceDeletedScratchpad {
        guard let item else { throw NSError(domain: "CardManagementTests", code: -2) }
        return item
    }

    private static func transferredNoteVisibility(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        for (source, destination, text, archivedTarget) in [
            ("Brief A", "Client A", "Original working brief", false),
            ("Brief B", "Client B", "", false),
            ("Brief C", "Client C", "Archived destination brief", true)
        ] {
            try workspace.setScratchpad(text: "Material from " + source, project: source)
            try workspace.setScratchpad(text: text, project: destination)
            let archived = archivedTarget ? [workspace.scratchpadNote(project: destination)] : [workspace.scratchpadNote(project: source)]
            _ = try store.manageCards(captureIDs: [], notes: archived, action: .archive, workspace: workspace)
            _ = try store.manageProject(name: source, action: .moveAll(to: destination), workspace: workspace)
            let result = WorkspaceStore(root: root)
            try expect(result.scratchpad(project: destination).contains("Material from " + source) &&
                       (text.isEmpty || result.scratchpad(project: destination).contains(text)), "Moving notes retains both texts")
            try expect(result.isNoteArchived(project: destination) == (text.isEmpty || archivedTarget),
                       "Existing destination notes retain their own visibility; an empty destination inherits the moved note's choice")
            try expect(!result.isNoteArchived(project: source), "Moving notes frees the source project slot")
        }
    }

    private static func legacyDeletedNoteVisibility(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        let project = "Legacy field guide"
        try workspace.setScratchpad(text: "Recovered legacy note", project: project)
        let old = try workspace.trashScratchpad(project: project)
        let file = root.appendingPathComponent(WorkspaceStore.filename)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        var receipts = json["deletedScratchpads"] as! [[String: Any]]
        receipts[0].removeValue(forKey: "wasArchived")
        json["deletedScratchpads"] = receipts
        json["archivedNoteProjectKeys"] = [WorkspaceSnapshot.projectKey(project), WorkspaceSnapshot.projectKey("Removed without a receipt")]
        try JSONSerialization.data(withJSONObject: json).write(to: file, options: .atomic)
        let migrated = WorkspaceStore(root: root)
        try expect(!migrated.isNoteArchived(project: project) && !migrated.isNoteArchived(project: "Removed without a receipt"),
                   "Opening a legacy file frees archived slots without a live note")
        try expect(migrated.deletedScratchpads.first?.wasArchived == true, "A legacy deleted note keeps its old archive choice")
        let legacyBackup = try JSONDecoder().decode(WorkspaceSnapshot.self, from: Data(contentsOf: file))
        let imported = try WorkspaceSnapshot.merging(legacyBackup, into: WorkspaceSnapshot())
        try expect(imported.deletedScratchpads?.first?.wasArchived == true && imported.archivedNoteProjectKeys == nil,
                   "Importing an older backup restores the receipt's visibility without hiding an empty project slot")
        var local = imported
        local.deletedScratchpads?[0].wasArchived = false
        let merged = try WorkspaceSnapshot.merging(legacyBackup, into: local)
        try expect(merged == local, "A repeated backup preserves the local visibility of an otherwise identical deleted note")
        try migrated.restoreDeletedScratchpad(id: old.id)
        try expect(migrated.scratchpadNote(project: project) == old.note && migrated.isNoteArchived(project: project),
                   "Restoring a migrated note restores its contents and legacy visibility")
    }

    static func main() async throws {
        let root = files.temporaryDirectory.appendingPathComponent("DaBinCardManagement-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try await archiveFamilies(root.appendingPathComponent("archive"))
        try await mixedTrashAndRestore(root.appendingPathComponent("trash"))
        try await pendingProjectNotes(root.appendingPathComponent("drafts"))
        try await validationAndRollback(root.appendingPathComponent("rollback"))
        try await backupArchiveChoices(root.appendingPathComponent("backups"))
        try archivedNoteDeletion(root.appendingPathComponent("deleted-archive"))
        try deletedNoteVisibility(root.appendingPathComponent("note-ownership"))
        try transferredNoteVisibility(root.appendingPathComponent("move-note-visibility"))
        try legacyDeletedNoteVisibility(root.appendingPathComponent("legacy-note-visibility"))
        print("PASS: \(checks) mixed-card archive/trash/restore, family inheritance, note validation, rollback and original preservation checks; synthetic archives only.")
    }
}
