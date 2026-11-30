import Foundation

/// Synthetic archives only; shared project transactions preserve authored data and saved originals.
@main @MainActor struct ProjectManagementTests {
    private static var checks = 0
    private static let files = FileManager.default
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "ProjectManagementTests", code: checks,
                                        userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func rejects(_ operation: () async throws -> Void, _ message: String) async throws {
        var rejected = false
        do { try await operation() } catch { rejected = true }
        try expect(rejected, message)
    }
    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private static func preservedFields(_ snapshot: CaptureSnapshot) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: encoded(snapshot)) as! [String: Any]
        object.removeValue(forKey: "projectName"); object.removeValue(forKey: "updatedAt")
        // The postcommit mirror phase can move the same managed original.
        object.removeValue(forKey: "attachmentRelativePath")
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    private static func snapshots(_ store: CaptureStore) throws -> [UUID: Data] {
        try Dictionary(uniqueKeysWithValues: (store.captures + store.trashedCaptures).map {
            ($0.id, try encoded(CaptureSnapshot($0)))
        })
    }
    private static func all(_ store: CaptureStore) -> [Capture] { store.captures + store.trashedCaptures }
    private static func record(_ id: UUID, in store: CaptureStore) throws -> Capture {
        guard let result = all(store).first(where: { $0.id == id }) else {
            throw NSError(domain: "ProjectManagementTests", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Missing original capture \(id)"])
        }
        return result
    }
    @discardableResult private static func manage(_ store: CaptureStore, _ workspace: WorkspaceStore,
                                                 _ source: String, _ action: ProjectManagementAction) async throws -> ProjectManagementResult {
        try store.manageProject(name: source, action: action, workspace: workspace)
    }
    private struct Fixture {
        let store: CaptureStore
        let workspace: WorkspaceStore
        let task: UUID
        let child: UUID
        let trash: UUID
        let unrelated: UUID
        let original: Data
        let deletedNote: WorkspaceDeletedScratchpad
    }
    private static func fixture(_ root: URL) async throws -> Fixture {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let workspace = WorkspaceStore(root: root)
        try workspace.createProject(name: "Source", colorHex: "AABBCC")
        try workspace.createProject(name: "Destination", colorHex: "112233")
        try workspace.setScratchpad(text: "Recover deleted source note\nעברית 🦉", project: "Source")
        let deleted = try workspace.trashScratchpad(project: "Source")
        try workspace.setScratchpad(text: " Source notes verbatim\n日本語\n", project: "Source")
        try workspace.setScratchpad(text: "Destination notes remain first", project: "Destination")
        let task = try store.createTask(text: "Source task", reminderAt: Date().addingTimeInterval(86_400),
            planning: TaskPlanning(plannedDay: CaptureCalendar.dayString(Date()), priority: .high, effortMinutes: 25,
                checklist: [TaskChecklistItem(text: "Keep this exact step café")]), projectName: "Source")
        try store.setOrganization(task, pinned: true, projectName: "Source")
        _ = try store.appendComment(task, text: "Keep the complete authored thread\nעברית")
        let original = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 19 &+ 3) })
        let child = try await store.importData(original, filename: "Attachment.bin", projectName: "Stale child project")
        try store.attachCapture(child, to: task)
        let trash = try store.createNote(text: "Trashed source content", projectName: "Source")
        try store.moveToTrash(trash)
        let unrelated = try store.createNote(text: "Unrelated content remains byte exact", projectName: "Destination")
        try workspace.setOnShelf([task.id, child.id], included: true)
        try workspace.setSnippetName("Attachment snippet", for: child.id)
        var snapshot = workspace.snapshot
        snapshot.selectedProject = "Source"; snapshot.selectedCaptureID = task.id
        snapshot.projectSelections = [WorkspaceSnapshot.projectKey("Source"): task.id,
                                      WorkspaceSnapshot.projectKey("Destination"): unrelated.id]
        snapshot.projectItemOrders = [WorkspaceSnapshot.projectKey("Source"):
            [ProjectWorkspaceIdentity.note(project: "Source"), ProjectWorkspaceIdentity.capture(task.id), ProjectWorkspaceIdentity.capture(child.id)],
            WorkspaceSnapshot.projectKey("Destination"):
            [ProjectWorkspaceIdentity.capture(unrelated.id), ProjectWorkspaceIdentity.note(project: "Destination")]]
        try workspace.save(snapshot)
        return Fixture(store: store, workspace: workspace, task: task.id, child: child.id,
                       trash: trash.id, unrelated: unrelated.id, original: original, deletedNote: deleted)
    }
    private static func assertPreserved(_ f: Fixture, before: [UUID: Data], movedTo project: String?) throws {
        try expect(Set(all(f.store).map(\.id)) == Set(before.keys), "A project action neither deletes nor duplicates captures")
        for capture in all(f.store) {
            let previous = try JSONDecoder().decode(CaptureSnapshot.self, from: before[capture.id]!)
            try expect(try preservedFields(CaptureSnapshot(capture)) == preservedFields(previous),
                       "Original, reminder, task, attachment, trash and annotation fields stay exact for \(capture.id)")
            if capture.id != f.unrelated {
                try expect(capture.projectName == project, "Task, stale-project child and trashed capture move together")
            } else {
                try expect(try encoded(CaptureSnapshot(capture)) == before[capture.id], "Unrelated capture metadata is byte exact")
            }
        }
        let child = try record(f.child, in: f.store)
        try expect(child.parentTaskID == f.task, "Attachment retains its parent identity")
        try expect(try f.store.managedURL(for: child).map { try Data(contentsOf: $0) } == f.original,
                   "Managed attachment bytes survive the project operation")
        try expect(f.store.trashedCaptures.map(\.id) == [f.trash], "Project changes do not restore or erase trash")
        try expect(f.workspace.shelfCaptureIDs.contains(f.task) && f.workspace.shelfCaptureIDs.contains(f.child)
                   && f.workspace.snippetName(for: f.child) == "Attachment snippet", "Shelf and snippet references remain intact")
    }
    private static func rename(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store), oldWorkspace = f.workspace.snapshot
        let result = try await manage(f.store, f.workspace, "Source", .rename("Renamed עברית"))
        try expect(result.changedCaptureCount == 3 && Set(result.affectedCaptureIDs) == [f.task, f.child, f.trash],
                   "Rename reports exactly the effective source family, including trash")
        try expect(result.warning == nil, "Successful rename has no recovery warning")
        try assertPreserved(f, before: before, movedTo: "Renamed עברית")
        try expect(!f.workspace.allProjectNames.contains("Source") && f.workspace.allProjectNames.contains("Renamed עברית"),
                   "Rename replaces the marker without retaining a phantom source project")
        try expect(f.workspace.projectColorHex(for: "Renamed עברית") == "AABBCC"
                   && f.workspace.projectColorHex(for: "Destination") == "112233", "Rename transfers only its color")
        try expect(f.workspace.scratchpad(project: "Renamed עברית") == oldWorkspace.scratchpads[WorkspaceSnapshot.projectKey("Source")]?.text,
                   "Rename preserves exact source note text")
        let deleted = f.workspace.snapshot.deletedScratchpads?.first { $0.id == f.deletedNote.id }
        try expect(deleted?.note.projectName == "Renamed עברית" && deleted?.note.text == f.deletedNote.note.text
                   && deleted?.deletedAt == f.deletedNote.deletedAt && deleted?.note.updatedAt == f.deletedNote.note.updatedAt,
                   "Rename rehomes deleted notes without losing identity, text or timestamps")
        try expect(f.workspace.selectedProject == "Renamed עברית" && f.workspace.selectedCaptureID == f.task,
                   "Selected project and capture follow rename")
        let key = WorkspaceSnapshot.projectKey("Renamed עברית")
        try expect(f.workspace.snapshot.projectSelections?[key] == f.task
                   && f.workspace.snapshot.projectSelections?[WorkspaceSnapshot.projectKey("Source")] == nil,
                   "Scoped selection is renamed with no stale source key")
        try expect(f.workspace.snapshot.projectItemOrders?[key] == [ProjectWorkspaceIdentity.note(project: "Renamed עברית"),
            ProjectWorkspaceIdentity.capture(f.task), ProjectWorkspaceIdentity.capture(f.child)], "Rename preserves order and remaps the note identity")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
        let reopenedWorkspace = WorkspaceStore(root: root)
        try expect(try snapshots(reopened) == snapshots(f.store), "Renamed capture metadata survives reopening")
        try expect(reopenedWorkspace.snapshot == f.workspace.snapshot, "Complete renamed workspace survives reopening")
    }
    private static func moveAndRemove(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store), sourceText = f.workspace.scratchpad(project: "Source")
        let result = try await manage(f.store, f.workspace, "Source", .moveAll(to: "Destination"))
        try expect(result.changedCaptureCount == 3 && result.warning == nil, "Move-all commits exactly the source family")
        try assertPreserved(f, before: before, movedTo: "Destination")
        try expect(f.workspace.allProjectNames.contains("Source") && f.workspace.scratchpad(project: "Source").isEmpty
                   && f.workspace.projectColorHex(for: "Source") == "AABBCC", "Move-all retains an empty colored source project")
        try expect(f.workspace.scratchpad(project: "Destination") == "Destination notes remain first\n\n---\n\nNotes moved from Source:\n\n" + sourceText,
                   "Move-all appends source notes verbatim without overwriting destination notes")
        try expect(f.workspace.projectColorHex(for: "Destination") == "112233", "Destination color wins a merge")
        let order = f.workspace.snapshot.projectItemOrders?[WorkspaceSnapshot.projectKey("Destination")] ?? []
        try expect(Array(order.prefix(2)) == [ProjectWorkspaceIdentity.capture(f.unrelated), ProjectWorkspaceIdentity.note(project: "Destination")]
                   && Set(order) == [ProjectWorkspaceIdentity.capture(f.unrelated), ProjectWorkspaceIdentity.note(project: "Destination"),
                                     ProjectWorkspaceIdentity.capture(f.task), ProjectWorkspaceIdentity.capture(f.child)],
                   "Destination order stays first and moved identities appear exactly once")
        try expect(f.workspace.snapshot.projectSelections?[WorkspaceSnapshot.projectKey("Destination")] == f.unrelated,
                   "Move-all preserves an existing destination selection")
        try expect(f.workspace.snapshot.deletedScratchpads?.first { $0.id == f.deletedNote.id }?.note.projectName == "Destination",
                   "Move-all retains deleted notes in the destination")
        _ = try await manage(f.store, f.workspace, "Source", .remove)
        try expect(!f.workspace.allProjectNames.contains("Source") && f.workspace.snapshot.projectColors?["Source"] == nil,
                   "Removing the now-empty source deletes only its project marker and color")
        let beforeRemove = try snapshots(f.store)
        let removed = try await manage(f.store, f.workspace, "Destination", .remove)
        try expect(removed.changedCaptureCount == 4, "Remove moves all remaining content to Unfiled")
        try expect(all(f.store).allSatisfy { $0.projectName == nil }, "Removing a project clears project ownership without deleting content")
        for capture in all(f.store) {
            let previous = try JSONDecoder().decode(CaptureSnapshot.self, from: beforeRemove[capture.id]!)
            try expect(try preservedFields(CaptureSnapshot(capture)) == preservedFields(previous), "Remove preserves every content field")
        }
        try expect(!f.workspace.allProjectNames.contains("Destination") && f.workspace.selectedProject == nil,
                   "Removed project disappears and selected scope becomes Unfiled")
        try expect(f.workspace.scratchpad(project: nil).contains(sourceText)
                   && f.workspace.scratchpad(project: nil).contains("Destination notes remain first"), "Remove preserves merged notes in Unfiled")
        try expect(f.workspace.snapshot.deletedScratchpads?.first { $0.id == f.deletedNote.id }?.note.projectName == nil,
                   "Remove preserves recoverable deleted notes in Unfiled")
    }
    private static func archiveAndSparse(_ root: URL) async throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        let capture = try store.createNote(text: "Unique searchable archived payload", projectName: "Capture only")
        let before = try snapshots(store)
        _ = try await manage(store, workspace, "Capture only", .archive)
        try expect(workspace.isProjectArchived("Capture only") && workspace.allProjectNames.contains("Capture only")
                   && !workspace.projectNames.contains("Capture only"), "Capture-only project can be archived and leaves active pickers")
        try expect(try snapshots(store) == before, "Archiving changes no capture metadata")
        try expect(CaptureSearch.groups(captures: store.captures, query: "Unique searchable archived payload", filter: .all, includeContext: false).flatMap(\.entries).contains { $0.capture.id == capture.id },
                   "Archived captures remain searchable")
        let reopened = WorkspaceStore(root: root)
        try expect(reopened.isProjectArchived("Capture only") && !reopened.projectNames.contains("Capture only"), "Archived state survives reopening")
        _ = try await manage(store, workspace, "Capture only", .rename("Archived renamed"))
        try expect(workspace.isProjectArchived("Archived renamed") && !workspace.isProjectArchived("Capture only"), "Rename preserves archive status")
        _ = try await manage(store, workspace, "Archived renamed", .restore)
        try expect(workspace.projectNames.contains("Archived renamed") && !workspace.isProjectArchived("Archived renamed"), "Restore returns project to active pickers")
        try workspace.createProject(name: "Empty", colorHex: "ABCDEF")
        _ = try await manage(store, workspace, "Empty", .rename("Empty renamed"))
        _ = try await manage(store, workspace, "Empty renamed", .archive)
        _ = try await manage(store, workspace, "Empty renamed", .restore)
        _ = try await manage(store, workspace, "Empty renamed", .remove)
        try expect(!workspace.allProjectNames.contains("Empty renamed") && store.captures.count == 1, "Empty projects support all lifecycle operations without fabricating captures")
        try workspace.createProject(name: "Trash only", colorHex: "556677")
        let trash = try store.createNote(text: "Only trashed record", projectName: "Trash only")
        try store.moveToTrash(trash)
        _ = try await manage(store, workspace, "Trash only", .rename("Trash renamed"))
        try expect(store.trashedCaptures.first { $0.id == trash.id }?.projectName == "Trash renamed", "A retained empty project marker allows its earlier trash to follow a rename without being restored")
    }

    @MainActor private final class OrderingReminderClient: ReminderNotificationClient {
        func authorization() async -> ReminderAuthorization { .denied }
        func requestAuthorization() async throws -> Bool { preconditionFailure("Project ordering never requests notifications") }
        func pending() async -> [ScheduledReminder] { [] }
        func add(_ reminder: ScheduledReminder) async throws { }
        func removePending(_ identifiers: [String]) { }
        func removeDelivered(_ identifiers: [String]) { }
    }

    private static func orderingState(_ root: URL, defaults: UserDefaults) throws -> AppState {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        return AppState(store: store, previews: PreviewService(store: store, defaults: defaults),
                        reminders: ReminderService(store: store, client: OrderingReminderClient()))
    }

    private static func stopOrderingState(_ state: AppState) {
        state.shutdownNotificationPresentation()
        state.focusSessions.shutdown()
        state.autoCapture.shutdown()
        state.previews.shutdown()
        state.store.cancelArchiveRepair()
    }

    private static func projectOrdering(_ root: URL) async throws {
        let suite = "DaBin.ProjectOrder." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspaceURL = root.appendingPathComponent(WorkspaceStore.filename)
        let state = try orderingState(root, defaults: defaults)
        defer { stopOrderingState(state) }
        for name in ["Elm", "Delta", "Boreal", "Aster"] {
            try state.workspace.createProject(name: name, colorHex: "336699")
        }
        let cedar = try state.store.createNote(text: "Capture-only project", projectName: "Cedar")
        _ = try await state.manageProject(name: "Boreal", action: .archive)
        let original = try Data(contentsOf: workspaceURL)
        let legacy = try JSONSerialization.jsonObject(with: original) as? [String: Any]
        try expect(legacy != nil && legacy?["projectOrder"] == nil, "An unreordered workspace still has the legacy on-disk shape")
        try expect(state.allProjectNames == ["Aster", "Boreal", "Cedar", "Delta", "Elm"],
                   "Legacy archives start in alphabetical order and include capture-only projects")

        let filtered = ["Aster", "Delta", "Elm"]
        state.workspace.failureInjector = { throw WorkspaceError.unavailable("Injected reorder write failure") }
        try await rejects({ try state.reorderProject("Elm", relativeTo: "Aster", after: false, visibleProjects: filtered) },
                          "A failed reorder save must be surfaced")
        state.workspace.failureInjector = nil
        try expect(try state.allProjectNames.first == "Aster" && Data(contentsOf: workspaceURL) == original,
                   "A save failure leaves both the displayed and persisted order alone")
        try state.reorderProject("Elm", relativeTo: "Aster", after: false, visibleProjects: filtered)
        try expect(state.allProjectNames == ["Elm", "Boreal", "Cedar", "Aster", "Delta"],
                   "A filtered move before the first row preserves the archived and filtered-out slots")

        let active = state.projectNames
        let beforeInvalidDrop = try Data(contentsOf: workspaceURL)
        try await rejects({ try state.reorderProject("Elm", relativeTo: "Aster", after: false, visibleProjects: filtered) },
                          "A stale visible-row order is rejected")
        try await rejects({ try state.reorderProject("Elm", relativeTo: "Boreal", after: true, visibleProjects: state.allProjectNames) },
                          "Dragging between active and archived sections is rejected")
        try state.reorderProject("Elm", relativeTo: "Elm", after: true, visibleProjects: active)
        try expect(try Data(contentsOf: workspaceURL) == beforeInvalidDrop, "Rejected and self drops do not rewrite the archive")
        try state.reorderProject("Elm", relativeTo: "Delta", after: true, visibleProjects: active)
        let reordered = ["Cedar", "Boreal", "Aster", "Delta", "Elm"]
        try expect(state.allProjectNames == reordered, "Dropping after the last visible row keeps the archived row's position")

        let backup = state.workspace.snapshot
        let restored = try WorkspaceSnapshot.merging(backup, into: WorkspaceSnapshot())
        try expect(restored.projectOrder == reordered, "Restoring into an empty workspace preserves the saved project order")
        var newer = backup
        newer.projectOrder = Array(reordered.reversed())
        let merged = try WorkspaceSnapshot.merging(backup, into: newer, existingCaptures: [CaptureSnapshot(cedar)])
        try expect(merged.projectOrder == newer.projectOrder,
                   "Restoring an older order preserves the current order and capture-only project")

        let reopened = try orderingState(root, defaults: defaults)
        defer { stopOrderingState(reopened) }
        try expect(reopened.allProjectNames == reordered && reopened.projectNames == ["Cedar", "Aster", "Delta", "Elm"],
                   "A new store and app state reopen with the exact project order and visibility")
        _ = try await reopened.manageProject(name: "Aster", action: .rename("Zinnia"))
        _ = try await reopened.manageProject(name: "Zinnia", action: .archive)
        try expect(reopened.projectNames == ["Cedar", "Delta", "Elm"], "Archiving a renamed project hides its row")
        _ = try await reopened.manageProject(name: "Zinnia", action: .restore)
        try expect(reopened.allProjectNames == ["Cedar", "Boreal", "Zinnia", "Delta", "Elm"],
                   "Renaming and restoring a project preserve its original slot")
        _ = try await reopened.manageProject(name: "Zinnia", action: .delete)
        try reopened.workspace.createProject(name: "Zinnia", colorHex: "006633")
        try expect(reopened.allProjectNames == ["Cedar", "Boreal", "Delta", "Elm", "Zinnia"],
                   "A deleted name recreated as a new project does not inherit a stale slot")
        try expect(try record(cedar.id, in: reopened.store).projectName == "Cedar",
                   "Reordering and management preserve the capture-only project's content")
    }

    private static func stageFailedScratchpads(_ workspace: WorkspaceStore,
        drafts: [(project: String?, text: String)]) async throws -> [String: String] {
        let committed = workspace.snapshot
        workspace.failureInjector = { throw WorkspaceError.unavailable("Injected note autosave failure") }
        defer { workspace.failureInjector = nil }
        for draft in drafts {
            try await rejects({ try workspace.setScratchpad(text: draft.text, project: draft.project) },
                              "A failed autosave leaves the new note pending")
            try expect(workspace.scratchpad(project: draft.project) == draft.text,
                       "Failed autosave keeps exact authored text available in memory")
        }
        let pending = Dictionary(uniqueKeysWithValues: drafts.map { (WorkspaceSnapshot.projectKey($0.project), $0.text) })
        try expect(workspace.pendingScratchpads == pending && workspace.snapshot == committed,
                   "Failed autosaves preserve every draft without changing committed workspace state")
        return pending
    }

    private static func archiveAndRestorePendingScratchpads(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store)
        for (index, action) in [ProjectManagementAction.archive, .restore].enumerated() {
            let committed = f.workspace.snapshot
            let workspaceBytes = try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))
            let drafts: [(project: String?, text: String)] = [
                ("Source", "  Pending source \(index)\nעברית 日本語\n" + String(repeating: "🦉", count: 250_001) + "\n\t"),
                ("Destination", "Destination pending \(index)\nKeep both projects’ exact text.\n"),
                (nil, " Unfiled pending \(index)\n\n")
            ]
            try expect(drafts[0].text.utf8.count > 1_000_000,
                       "The source draft exceeds committed note limits but must remain recoverable")
            let pending = try await stageFailedScratchpads(f.workspace, drafts: drafts)
            let pendingError = f.workspace.error
            try expect(try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename)) == workspaceBytes,
                       "Invalid or failed note autosaves leave the committed workspace file exact")
            if action == .archive {
                for guarded in [ProjectManagementAction.rename("Renamed pending"), .moveAll(to: "Destination"), .remove] {
                    try await rejects({ _ = try f.store.manageProject(name: "Source", action: guarded, workspace: f.workspace) },
                                      "Project actions that refile content still reject pending notes")
                    try expect(try f.workspace.pendingScratchpads == pending && f.workspace.snapshot == committed
                               && snapshots(f.store) == before
                               && Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename)) == workspaceBytes,
                               "A guarded project action neither flushes drafts nor changes committed data")
                }
            }
            var draftSaveAttempts = 0, publicationAttempts = 0
            f.workspace.failureInjector = {
                if try ManagementTransaction.hasPending(in: f.store.root) { publicationAttempts += 1 }
                else { draftSaveAttempts += 1 }
            }
            defer { f.workspace.failureInjector = nil }
            let result = try f.store.manageProject(name: "Source", action: action, workspace: f.workspace)
            f.workspace.failureInjector = nil
            try expect(draftSaveAttempts == 0 && publicationAttempts == 1 && f.workspace.pendingScratchpads == pending
                       && f.workspace.hasUnsavedChanges && pendingError != nil && f.workspace.error == pendingError,
                       "Archive and restore publish only project visibility while preserving every pending note and its error")
            try expect(result.changedCaptureCount == 0 && result.warning == nil
                       && f.workspace.isProjectArchived("Source") == (action == .archive)
                       && f.workspace.projectNames.contains("Source") == (action == .restore),
                       "Project visibility changes even when a pending note is too large to commit")
            for draft in drafts {
                try expect(f.workspace.scratchpad(project: draft.project) == draft.text,
                           "Every pending project and Unfiled note remains verbatim in its original scope")
            }
            try expect(try snapshots(f.store) == before
                       && f.workspace.snapshot.scratchpads == committed.scratchpads
                       && f.workspace.snapshot.deletedScratchpads == committed.deletedScratchpads,
                       "Project visibility changes preserve exact committed notes, capture fields and deleted notes")
            let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
            let reopenedWorkspace = WorkspaceStore(root: root)
            try expect(try snapshots(reopened) == before && reopenedWorkspace.snapshot == f.workspace.snapshot
                       && !reopened.hasPendingManagementRecovery,
                       "Archived or restored visibility and all exact committed notes survive reopening")
            reopenedWorkspace.restorePendingScratchpads(pending)
            try expect(reopenedWorkspace.pendingScratchpads == pending && reopenedWorkspace.error != nil
                       && reopenedWorkspace.snapshot == f.workspace.snapshot,
                       "Recovering pending notes restores exact oversized text without changing the committed archived workspace")
            try expect(try reopened.managedURL(for: record(f.child, in: reopened)).map { try Data(contentsOf: $0) } == f.original,
                       "Preserving drafts through archive or restore keeps original attachment bytes exact")
        }
    }

    private static func pendingScratchpadPublicationFailure(_ root: URL) async throws {
        for (index, action) in [ProjectManagementAction.archive, .restore].enumerated() {
            let f = try await fixture(root.appendingPathComponent("case-\(index)")); defer { f.store.cancelArchiveRepair() }
            if action == .restore { _ = try f.store.manageProject(name: "Source", action: .archive, workspace: f.workspace) }
            let before = try snapshots(f.store), committed = f.workspace.snapshot
            let workspaceURL = f.store.root.appendingPathComponent(WorkspaceStore.filename)
            let workspaceBytes = try Data(contentsOf: workspaceURL)
            let pending = try await stageFailedScratchpads(f.workspace, drafts: [
                ("Source", "Keep this pending source note exactly\nעברית 🦉\n"),
                ("Destination", "Keep this other pending note too\n")
            ])
            let pendingError = f.workspace.error
            var draftSaveAttempts = 0, publicationAttempts = 0
            f.workspace.failureInjector = {
                if try ManagementTransaction.hasPending(in: f.store.root) { publicationAttempts += 1 }
                else { draftSaveAttempts += 1 }
                throw WorkspaceError.unavailable("Injected workspace publication failure")
            }
            defer { f.workspace.failureInjector = nil }
            try await rejects({ _ = try f.store.manageProject(name: "Source", action: action, workspace: f.workspace) },
                              "Archive and restore surface a genuine committed-workspace publication failure")
            f.workspace.failureInjector = nil
            try expect(draftSaveAttempts == 0 && publicationAttempts == 1 && f.workspace.pendingScratchpads == pending
                       && f.workspace.hasUnsavedChanges && f.workspace.error == pendingError,
                       "A failed visibility publication retains all pending text and its existing unsaved-note error")
            try expect(try f.workspace.snapshot == committed && Data(contentsOf: workspaceURL) == workspaceBytes
                       && snapshots(f.store) == before && !f.store.hasPendingManagementRecovery,
                       "A publication failure leaves project visibility, captures and workspace bytes unchanged")
            let reopened = try CaptureStore(root: f.store.root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
            try expect(try snapshots(reopened) == before && WorkspaceStore(root: f.store.root).snapshot == committed
                       && reopened.managedURL(for: record(f.child, in: reopened)).map { try Data(contentsOf: $0) } == f.original,
                       "Reopening after failed visibility publication retains the committed archive and exact originals")
        }
    }

    private static func scratchpadDraftRecovery(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let committed = f.workspace.snapshot
        let workspaceURL = root.appendingPathComponent(WorkspaceStore.filename)
        let workspaceBytes = try Data(contentsOf: workspaceURL)
        let sourceKey = WorkspaceSnapshot.projectKey("Source"), unfiledKey = WorkspaceSnapshot.projectKey(nil)
        let sourceDraft = " Oversized recovered source\n" + String(repeating: "🦉", count: 250_001) + "\n"
        let pending = [sourceKey: sourceDraft, unfiledKey: " Unfiled recovered notes\nעברית\n"]
        var recovered = pending
        recovered[WorkspaceSnapshot.projectKey("Destination")] = f.workspace.scratchpad(project: "Destination")
        recovered["project:"] = "Invalid empty project"
        recovered["project: Source "] = "Invalid project name"
        recovered["other:Source"] = "Invalid key prefix"
        var saveAttempts = 0
        f.workspace.failureInjector = { saveAttempts += 1 }
        defer { f.workspace.failureInjector = nil }
        f.workspace.restorePendingScratchpads(recovered)
        try expect(saveAttempts == 0 && f.workspace.pendingScratchpads == pending && f.workspace.error != nil,
                   "Draft recovery keeps oversized valid drafts, skips invalid keys and already committed text, and never saves")
        try expect(try f.workspace.snapshot == committed && Data(contentsOf: workspaceURL) == workspaceBytes,
                   "Recovering pending notes never overwrites committed workspace notes or metadata")
    }

    private static func pendingScratchpadExternalEdit(_ root: URL) async throws {
        for (index, action) in [ProjectManagementAction.archive, .restore].enumerated() {
            let f = try await fixture(root.appendingPathComponent("case-\(index)")); defer { f.store.cancelArchiveRepair() }
            if action == .restore { _ = try f.store.manageProject(name: "Source", action: .archive, workspace: f.workspace) }
            let before = try snapshots(f.store), committed = f.workspace.snapshot
            let pending = try await stageFailedScratchpads(f.workspace, drafts: [
                ("Source", "Unsaved local source text\nעברית\n"),
                (nil, "Unsaved local Unfiled text\n")
            ])
            let external = WorkspaceStore(root: f.store.root)
            try external.setScratchpad(text: "External source edit must survive\n日本語 🦉\n", project: "Source")
            try external.setScratchpad(text: "External unrelated project edit", project: "Destination")
            let workspaceURL = f.store.root.appendingPathComponent(WorkspaceStore.filename)
            let externalBytes = try Data(contentsOf: workspaceURL)
            var saveAttempts = 0
            f.workspace.failureInjector = { saveAttempts += 1 }
            defer { f.workspace.failureInjector = nil }
            try await rejects({ _ = try f.store.manageProject(name: "Source", action: action, workspace: f.workspace) },
                              "A changed workspace file rejects pending-note archive and restore before overwriting external edits")
            f.workspace.failureInjector = nil
            try expect(saveAttempts == 0 && f.workspace.pendingScratchpads == pending
                       && f.workspace.snapshot == committed,
                       "External edit conflicts retain local drafts and committed memory without attempting publication")
            try expect(try Data(contentsOf: workspaceURL) == externalBytes && snapshots(f.store) == before
                       && !f.store.hasPendingManagementRecovery,
                       "Rejected archive or restore preserves exact external workspace bytes and capture metadata")
            let reopened = try CaptureStore(root: f.store.root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
            try expect(try snapshots(reopened) == before && WorkspaceStore(root: f.store.root).snapshot == external.snapshot
                       && reopened.managedURL(for: record(f.child, in: reopened)).map { try Data(contentsOf: $0) } == f.original,
                       "External notes, unchanged project visibility and original attachment bytes survive reopening")
        }
    }

    private static func pendingScratchpadWorkspaceOwnership(_ root: URL) async throws {
        for (index, action) in [ProjectManagementAction.archive, .restore].enumerated() {
            let caseRoot = root.appendingPathComponent("case-\(index)")
            let f = try await fixture(caseRoot.appendingPathComponent("owned")); defer { f.store.cancelArchiveRepair() }
            if action == .restore { _ = try f.store.manageProject(name: "Source", action: .archive, workspace: f.workspace) }
            let foreignRoot = caseRoot.appendingPathComponent("foreign")
            try files.createDirectory(at: foreignRoot, withIntermediateDirectories: false)
            let foreign = WorkspaceStore(root: foreignRoot)
            try foreign.setScratchpad(text: "Committed foreign project notes", project: "Source")
            let foreignCommitted = foreign.snapshot
            let foreignURL = foreignRoot.appendingPathComponent(WorkspaceStore.filename)
            let foreignBytes = try Data(contentsOf: foreignURL)
            let ownedURL = f.store.root.appendingPathComponent(WorkspaceStore.filename)
            let ownedBytes = try Data(contentsOf: ownedURL), before = try snapshots(f.store)
            let pending = try await stageFailedScratchpads(foreign, drafts: [
                ("Source", "Foreign pending notes stay with their owner\nעברית 🦉\n"),
                (nil, "Foreign Unfiled draft\n")
            ])
            var saveAttempts = 0
            foreign.failureInjector = { saveAttempts += 1 }
            defer { foreign.failureInjector = nil }
            try await rejects({ _ = try f.store.manageProject(name: "Source", action: action, workspace: foreign) },
                              "Archive and restore reject a workspace owned by another archive before saving its drafts")
            foreign.failureInjector = nil
            try expect(saveAttempts == 0 && foreign.pendingScratchpads == pending && foreign.snapshot == foreignCommitted,
                       "Wrong-workspace admission neither attempts a note save nor clears another archive's pending text")
            try expect(try Data(contentsOf: foreignURL) == foreignBytes && Data(contentsOf: ownedURL) == ownedBytes
                       && snapshots(f.store) == before && !f.store.hasPendingManagementRecovery,
                       "Rejected wrong-workspace archive or restore leaves both workspace files and capture metadata exact")
            try expect(try f.store.managedURL(for: record(f.child, in: f.store)).map { try Data(contentsOf: $0) } == f.original,
                       "Workspace-ownership rejection preserves original attachment bytes")
        }
    }

    private static func pendingScratchpadRecoveryAdmission(_ root: URL) async throws {
        for (index, action) in [ProjectManagementAction.archive, .restore].enumerated() {
            let caseRoot = root.appendingPathComponent("case-\(index)")
            let f = try await fixture(caseRoot.appendingPathComponent("target")); defer { f.store.cancelArchiveRepair() }
            if action == .restore { _ = try f.store.manageProject(name: "Source", action: .archive, workspace: f.workspace) }
            let donor = try CaptureStore(root: caseRoot.appendingPathComponent("donor"), repairArchiveOnOpen: false)
            defer { donor.cancelArchiveRepair() }
            _ = try donor.createNote(text: "Capture-only backup for interrupted recovery admission")
            let backup = caseRoot.appendingPathComponent("CaptureOnly.dabinbackup")
            try donor.exportBackup(to: backup)
            // A capture-only restore has no workspace journal. Its committed
            // warning still closes this store's mutation admission until reopen.
            f.store.backupFailureInjector = {
                if $0 == .afterMetadataCommit { throw CaptureStoreError.injectedInterruption }
            }
            defer { f.store.backupFailureInjector = nil }
            let restored = try f.store.restoreBackup(from: backup)
            f.store.backupFailureInjector = nil
            try expect(try restored.addedCount == 1 && restored.warning != nil && f.store.hasPendingManagementRecovery
                       && !ManagementTransaction.hasPending(in: f.store.root),
                       "The recovery fixture requires reopening even though no active workspace journal blocks saving")
            let committed = f.workspace.snapshot, before = try snapshots(f.store)
            let workspaceURL = f.store.root.appendingPathComponent(WorkspaceStore.filename)
            let workspaceBytes = try Data(contentsOf: workspaceURL)
            let pending = try await stageFailedScratchpads(f.workspace, drafts: [
                ("Source", "Pending source notes during recovery\n日本語 🦉\n"),
                (nil, "Pending Unfiled notes during recovery\n")
            ])
            var saveAttempts = 0
            f.workspace.failureInjector = { saveAttempts += 1 }
            defer { f.workspace.failureInjector = nil }
            try await rejects({ _ = try f.store.manageProject(name: "Source", action: action, workspace: f.workspace) },
                              "Archive and restore reject unfinished recovery before attempting to save pending notes")
            f.workspace.failureInjector = nil
            try expect(saveAttempts == 0 && f.workspace.pendingScratchpads == pending && f.workspace.snapshot == committed,
                       "Recovery admission preserves every pending note without attempting a workspace save")
            try expect(try Data(contentsOf: workspaceURL) == workspaceBytes && snapshots(f.store) == before
                       && f.store.hasPendingManagementRecovery,
                       "Rejected archive or restore preserves committed workspace bytes, captures and the recovery requirement")
            try expect(try f.store.managedURL(for: record(f.child, in: f.store)).map { try Data(contentsOf: $0) } == f.original,
                       "Recovery admission preserves exact original attachment bytes")
        }
    }

    private static func notesLimitAndRetention(_ root: URL) async throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        try workspace.setScratchpad(text: String(repeating: "s", count: 600_000), project: "Source")
        try workspace.setScratchpad(text: String(repeating: "d", count: 600_000), project: "Destination")
        let workspaceBefore = try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))
        try await rejects({ _ = try await manage(store, workspace, "Source", .moveAll(to: "Destination")) }, "Merged note over the storage limit is rejected before writes")
        try expect(try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename)) == workspaceBefore, "Oversize note merge preserves both complete originals")
        try workspace.setScratchpad(text: "", project: "Source")
        let old = Date().addingTimeInterval(-100 * 86_400)
        let automatic = try store.capture(text: "Old automatic item explicitly kept by removing its project", at: old,
                                          receipt: .automatic(.automaticClipboard))[0]
        try store.setOrganization(automatic, pinned: false, projectName: "Source")
        _ = try await manage(store, workspace, "Source", .remove)
        try expect(workspace.processedInboxIDs.contains(automatic.id), "Removed project protects automatic content from unfiled retention")
        let service = ClipboardRetentionService(store: store, workspace: workspace)
        try service.setPeriod(.days7)
        try expect(!service.retentionCandidates(at: Date().addingTimeInterval(200 * 86_400)).contains { $0.id == automatic.id },
                   "Preserved automatic content remains retention-protected even after its new timestamp ages")
    }

    private static func deleteAndRecover(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store), workspaceBefore = f.workspace.snapshot
        let liveNote = workspaceBefore.scratchpads[WorkspaceSnapshot.projectKey("Source")]!
        let priorTrash = try encoded(CaptureSnapshot(record(f.trash, in: f.store)))
        let result = try f.store.manageProject(name: "Source", action: .delete, workspace: f.workspace)
        try expect(Set(result.affectedCaptureIDs) == [f.task, f.child], "Project deletion targets exactly its active task family")
        try expect(Set(f.store.captures.map(\.id)) == [f.unrelated]
                   && Set(f.store.trashedCaptures.map(\.id)) == [f.task, f.child, f.trash],
                   "Project deletion moves active originals to recoverable trash and leaves previous trash separate")
        try expect(!f.workspace.allProjectNames.contains("Source") && f.workspace.snapshot.projectColors?["Source"] == nil
                   && f.workspace.projectColorHex(for: "Destination") == "112233", "Delete removes only the selected marker and color")
        try expect(try encoded(CaptureSnapshot(record(f.trash, in: f.store))) == priorTrash,
                   "Previously deleted content is byte-identical after project deletion")
        let deleted = f.workspace.deletedScratchpads
        try expect(deleted.contains(f.deletedNote), "Previously deleted authored note retains its exact receipt")
        guard let receipt = deleted.first(where: { $0.id != f.deletedNote.id && $0.note == liveNote }) else {
            throw NSError(domain: "ProjectManagementTests", code: checks, userInfo: [NSLocalizedDescriptionKey: "Live note must have an exact recoverable receipt"])
        }
        let child = try record(f.child, in: f.store), task = try record(f.task, in: f.store)
        try expect(task.deletedAt != nil && task.deletedAt == child.deletedAt && child.parentTaskID == task.id,
                   "Task and attachment retain one deletion batch and their original relationship")
        try expect(task.projectName == "Source" && child.projectName != nil,
                   "Recently Deleted retains original project metadata for recovery")
        try expect(try f.store.managedURL(for: child).map { try Data(contentsOf: $0) } == f.original,
                   "Project deletion never removes saved binary originals")
        try expect(try encoded(CaptureSnapshot(record(f.unrelated, in: f.store))) == before[f.unrelated]
                   && f.workspace.scratchpad(project: "Destination") == workspaceBefore.scratchpads[WorkspaceSnapshot.projectKey("Destination")]?.text,
                   "Unrelated project captures and authored notes stay exact")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
        let reopenedWorkspace = WorkspaceStore(root: root)
        try expect(try snapshots(reopened) == snapshots(f.store) && reopenedWorkspace.snapshot == f.workspace.snapshot,
                   "Complete recoverable project deletion survives reopening")
        try reopened.restoreFromTrash(record(f.task, in: reopened))
        try reopenedWorkspace.restoreDeletedScratchpad(id: receipt.id)
        try expect(Set(reopened.captures.map(\.id)) == [f.task, f.child, f.unrelated]
                   && reopened.trashedCaptures.map(\.id) == [f.trash],
                   "Restoring the deleted task returns its children without restoring earlier trash")
        try expect(reopenedWorkspace.scratchpad(project: "Source") == liveNote.text
                   && reopenedWorkspace.deletedScratchpads == [f.deletedNote], "Restoring the live note preserves its exact text and earlier recovery receipt")
        try expect(try reopened.managedURL(for: record(f.child, in: reopened)).map { try Data(contentsOf: $0) } == f.original,
                   "Restored family retains exact saved original bytes")
    }

    private static func deleteWithPendingNotes(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        let source = "Source", sourceKey = WorkspaceSnapshot.projectKey(source)
        let workspaceURL = root.appendingPathComponent(WorkspaceStore.filename)
        let committed = f.workspace.snapshot
        let committedBytes = try Data(contentsOf: workspaceURL)
        let records = try snapshots(f.store)
        let oversized = "Unfinished source notes\n" + String(repeating: "🦉", count: 250_001) + "\n"
        let pending = try await stageFailedScratchpads(f.workspace, drafts: [
            (source, oversized),
            ("Destination", "Unfinished destination notes\n日本語\n"),
            (nil, "Unfiled draft stays in Unfiled\nעברית\n")
        ])
        let pendingNotes = f.workspace.pendingScratchpadNotes
        let otherDrafts = pending.filter { $0.key != sourceKey }
        let otherNotes = pendingNotes.filter { $0.key != sourceKey }
        let pendingError = f.workspace.error
        guard let savedSourceNote = committed.scratchpads[sourceKey], let sourceDraft = pendingNotes[sourceKey] else {
            throw NSError(domain: "ProjectManagementTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: "Missing saved and pending source note fixtures"])
        }
        try expect(sourceDraft.text.utf8.count > 1_000_000
                   && f.workspace.canRecoverScratchpadDraft(project: source, editedAt: sourceDraft.updatedAt),
                   "An oversized source draft is recoverable before the project is deleted")

        // An interrupted app can reopen with this sidecar even though the workspace
        // and capture records have already committed the eventual deletion.
        var staleSidecar = DraftArchiveSnapshot()
        staleSidecar.pendingScratchpads = pending
        staleSidecar.pendingScratchpadNotes = pendingNotes
        try DraftArchive(root: root).save(staleSidecar)

        var publicationAttempts = 0
        f.workspace.failureInjector = {
            if try ManagementTransaction.hasPending(in: root) { publicationAttempts += 1 }
            throw WorkspaceError.unavailable("Injected project deletion publication failure")
        }
        defer { f.workspace.failureInjector = nil }
        try await rejects({ _ = try f.store.manageProject(name: source, action: .delete, workspace: f.workspace) },
                          "A genuine delete publication failure is surfaced while project drafts are open")
        f.workspace.failureInjector = nil
        try expect(publicationAttempts == 1 && f.workspace.snapshot == committed
                   && f.workspace.pendingScratchpads == pending && f.workspace.pendingScratchpadNotes == pendingNotes
                   && f.workspace.error == pendingError, "Failed deletion preserves every draft and its existing error")
        try expect(try snapshots(f.store) == records && Data(contentsOf: workspaceURL) == committedBytes
                   && !f.store.hasPendingManagementRecovery,
                   "Failed deletion rolls back the workspace and capture records before draft retirement")

        let result = try f.store.manageProject(name: source, action: .delete, workspace: f.workspace)
        try expect(result.warning == nil && result.movedNote && Set(result.affectedCaptureIDs) == [f.task, f.child],
                   "Project deletion succeeds with oversized pending notes and moves its task family to Recently Deleted")
        try expect(!f.workspace.allProjectNames.contains(source) && f.workspace.scratchpad(project: source).isEmpty
                   && f.workspace.pendingScratchpads == otherDrafts && f.workspace.pendingScratchpadNotes == otherNotes,
                   "Committed deletion retires only the selected project’s scratchpad draft")
        try expect(f.workspace.deletedScratchpads.contains(f.deletedNote)
                   && f.workspace.deletedScratchpads.contains { $0.note == savedSourceNote },
                   "Recently Deleted contains the committed source note and keeps its older recovery receipt")
        try expect(try encoded(CaptureSnapshot(record(f.unrelated, in: f.store))) == records[f.unrelated]
                   && f.workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey("Destination")]
                    == committed.scratchpads[WorkspaceSnapshot.projectKey("Destination")],
                   "Unrelated committed captures and notes are unchanged")
        try expect(try f.store.managedURL(for: record(f.child, in: f.store)).map { try Data(contentsOf: $0) } == f.original,
                   "An open note draft does not change preservation of the deleted task’s attachment")

        let suite = "DaBin.ProjectDeleteDraft." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let reopened = try orderingState(root, defaults: defaults)
        defer { stopOrderingState(reopened) }
        try expect(!reopened.workspace.canRecoverScratchpadDraft(project: source, editedAt: sourceDraft.updatedAt)
                   && !reopened.workspace.canRecoverScratchpadDraft(project: source, editedAt: nil),
                   "The durable deletion prevents stale rich and legacy plain-text draft recovery")
        try expect(!reopened.allProjectNames.contains(source)
                   && reopened.workspace.pendingScratchpads == otherDrafts
                   && reopened.workspace.pendingScratchpadNotes == otherNotes,
                   "Reopening with an older sidecar recovers unrelated drafts without resurrecting the deleted project")
        try reopened.workspace.flushPendingScratchpads()
        try expect(!reopened.allProjectNames.contains(source)
                   && reopened.workspace.scratchpad(project: "Destination") == otherDrafts[WorkspaceSnapshot.projectKey("Destination")]
                   && reopened.workspace.scratchpad(project: nil) == otherDrafts[WorkspaceSnapshot.projectKey(nil)],
                   "Autosave after reopening saves the surviving drafts in their original destinations")
    }

    private static func validationAndRollback(_ root: URL) async throws {
        let f = try await fixture(root); defer { f.store.cancelArchiveRepair() }
        for action in [ProjectManagementAction.rename(""), .rename(" \n"), .rename(String(repeating: "x", count: 181)),
                       .rename("Destination"), .moveAll(to: "Source"), .moveAll(to: "Missing")] {
            let before = try snapshots(f.store), workspace = try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))
            try await rejects({ _ = try f.store.manageProject(name: "Source", action: action, workspace: f.workspace) }, "Invalid project action rejects before writing")
            try expect(try snapshots(f.store) == before && Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename)) == workspace,
                       "Rejected project action leaves exact capture and workspace bytes unchanged")
        }
        _ = try f.store.manageProject(name: "Destination", action: .archive, workspace: f.workspace)
        try await rejects({ _ = try f.store.manageProject(name: "Source", action: .moveAll(to: "Destination"), workspace: f.workspace) },
                          "An archived destination cannot silently receive a move")
        _ = try f.store.manageProject(name: "Destination", action: .restore, workspace: f.workspace)
        for checkpoint in [ManagementCheckpoint.afterJournalPrepared, .beforeWorkspacePublish, .afterWorkspacePublish, .beforeMetadataSave] {
            let before = try snapshots(f.store), workspace = try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))
            f.store.managementFailureInjector = { if $0 == checkpoint { throw CaptureStoreError.importVerificationFailed } }
            try await rejects({ _ = try f.store.manageProject(name: "Source", action: .rename("Failed rename"), workspace: f.workspace) },
                              "Precommit failure is surfaced at \(checkpoint)")
            f.store.managementFailureInjector = nil
            try expect(try snapshots(f.store) == before && Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename)) == workspace,
                       "Precommit rollback restores exact captures and workspace at \(checkpoint)")
            try expect(!f.store.hasPendingManagementRecovery, "Successful rollback releases mutation admission")
            let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
            try expect(try snapshots(reopened) == before && WorkspaceStore(root: root).snapshot == f.workspace.snapshot,
                       "Rolled-back transaction stays rolled back after reopening")
        }
    }

    private static func failedRollbackAndPostcommit(_ root: URL) async throws {
        let f = try await fixture(root.appendingPathComponent("rollback")); defer { f.store.cancelArchiveRepair() }
        let before = try snapshots(f.store), workspaceBefore = f.workspace.snapshot
        f.store.managementFailureInjector = { checkpoint in
            if checkpoint == .beforeMetadataSave || checkpoint == .beforeWorkspaceRollback { throw CaptureStoreError.importVerificationFailed }
        }
        try await rejects({ _ = try f.store.manageProject(name: "Source", action: .rename("Incomplete rollback"), workspace: f.workspace) },
                          "An incomplete rollback is reported")
        f.store.managementFailureInjector = nil
        try expect(f.store.hasPendingManagementRecovery, "Incomplete rollback retains its journal and fails closed")
        try await rejects({ _ = try f.store.manageProject(name: "Source", action: .delete, workspace: f.workspace) },
                          "No second mutation starts over an unresolved management journal")
        let reopened = try CaptureStore(root: f.store.root, repairArchiveOnOpen: false); defer { reopened.cancelArchiveRepair() }
        try expect(try !reopened.hasPendingManagementRecovery && snapshots(reopened) == before
                   && WorkspaceStore(root: f.store.root).snapshot == workspaceBefore,
                   "Next open recovers exact old state from a failed rollback journal")
        for (index, checkpoint) in [ManagementCheckpoint.afterMetadataCommit, .afterCommitMarkerPublish, .beforeFinish].enumerated() {
            let current = try await fixture(root.appendingPathComponent("committed-\(index)")); defer { current.store.cancelArchiveRepair() }
            current.store.managementFailureInjector = { if $0 == checkpoint { throw CaptureStoreError.importVerificationFailed } }
            let result = try current.store.manageProject(name: "Source", action: .rename("Committed"), workspace: current.workspace)
            current.store.managementFailureInjector = nil
            try expect(result.warning != nil, "Postcommit failure returns a committed warning at \(checkpoint)")
            let reread = try CaptureStore(root: current.store.root, repairArchiveOnOpen: false); defer { reread.cancelArchiveRepair() }
            try expect(try record(current.task, in: reread).projectName == "Committed"
                       && WorkspaceStore(root: current.store.root).allProjectNames.contains("Committed")
                       && !reread.hasPendingManagementRecovery, "Postcommit recovery keeps complete new state at \(checkpoint)")
            try expect(try reread.managedURL(for: record(current.child, in: reread)).map { try Data(contentsOf: $0) } == current.original,
                       "Postcommit recovery preserves exact originals")
        }
    }

    private static func legacyCapturePayloads() throws {
        let capture = Capture(capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            kind: .text, originalText: "Keep / exact café 日本語", title: "Legacy reference")
        guard var object = try JSONSerialization.jsonObject(with: encoded(CaptureSnapshot(capture))) as? [String: Any] else {
            throw CaptureStoreError.invalidOriginal("Missing synthetic capture payload")
        }
        object["schemaVersion"] = 1
        let absent = ["captureOriginRaw", "convertedToTask", "isCompleted", "isMinimized", "isPinned",
                      "commentEntries", "taskPlanning", "pasteHistory", "contentIndexState", "indexedText"]
        for field in absent { object.removeValue(forKey: field) }
        let original = try JSONDecoder().decode(CaptureSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
        let now = Date(timeIntervalSince1970: 1_700_086_400)
        let reassigned = try ProjectManagementPlan.reassigned(original, project: "Client 日本語", updatedAt: now)
        try expect(reassigned.schemaVersion == 1 && reassigned.convertedToTask == nil
                   && reassigned.isCompleted == nil && reassigned.commentEntries == nil
                   && reassigned.taskPlanning == nil && reassigned.captureOriginRaw == nil,
                   "Reassigning a legacy capture does not migrate its schema or populate absent optional fields")
        try expect(try preservedFields(reassigned) == preservedFields(original)
                   && reassigned.projectName == "Client 日本語" && reassigned.updatedAt == now,
                   "Project reassignment keeps legacy receipt and content fields exact")
        let removed = try CaptureSnapshotPayload.trashed(original, at: now)
        try expect(removed.schemaVersion == 1 && removed.convertedToTask == nil
                   && removed.originalText == original.originalText && removed.capturedAt == original.capturedAt
                   && removed.deletedAt == now && removed.reminderRevision == original.reminderRevision + 1,
                   "Trash retains legacy content and receipt time while advancing only deletion state")
        try expect(try ManagementTransaction.exactSnapshot(original) == encoded(original),
                   "Exact management receipt bytes retain the established encoder format")
        object["reminderRevision"] = Int.max
        let exhausted = try JSONDecoder().decode(CaptureSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
        var rejected = false
        do { _ = try CaptureSnapshotPayload.trashed(exhausted, at: now) } catch { rejected = true }
        try expect(rejected, "An exhausted reminder revision is rejected without arithmetic overflow")
    }

    static func main() async throws {
        let root = files.temporaryDirectory.appendingPathComponent("DaBinProjectActions-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try legacyCapturePayloads()
        try await rename(root.appendingPathComponent("rename"))
        try await moveAndRemove(root.appendingPathComponent("move-remove"))
        try await archiveAndSparse(root.appendingPathComponent("archive"))
        try await projectOrdering(root.appendingPathComponent("project-order"))
        try await archiveAndRestorePendingScratchpads(root.appendingPathComponent("pending-archive"))
        try await pendingScratchpadPublicationFailure(root.appendingPathComponent("pending-failure"))
        try await scratchpadDraftRecovery(root.appendingPathComponent("pending-recovered"))
        try await pendingScratchpadExternalEdit(root.appendingPathComponent("pending-external"))
        try await pendingScratchpadWorkspaceOwnership(root.appendingPathComponent("pending-ownership"))
        try await pendingScratchpadRecoveryAdmission(root.appendingPathComponent("pending-recovery"))
        try await deleteAndRecover(root.appendingPathComponent("delete"))
        try await deleteWithPendingNotes(root.appendingPathComponent("delete-pending"))
        try await validationAndRollback(root.appendingPathComponent("validation"))
        try await failedRollbackAndPostcommit(root.appendingPathComponent("recovery"))
        try await notesLimitAndRetention(root.appendingPathComponent("retention"))
        print("PASS: \(checks) project lifecycle, pending-note preservation/recovery/conflict protection, exact-family/original/note preservation, recoverable deletion, reopen and journal failure checks; synthetic archives only.")
    }
}
