import Combine
import Foundation

@MainActor private final class WeakCachedDraft {
    weak var draft: CaptureDraft?
    weak var publisher: ObservableObjectPublisher?
    init(_ draft: CaptureDraft) { self.draft = draft; publisher = draft.objectWillChange }
}

@MainActor private final class CommentDraftNotifications: ReminderNotificationClient {
    private(set) var calls = 0
    private(set) var permissionRequests = 0
    private(set) var additions = 0
    func authorization() async -> ReminderAuthorization { calls += 1; return .denied }
    func requestAuthorization() async throws -> Bool { calls += 1; permissionRequests += 1; return false }
    func pending() async -> [ScheduledReminder] { calls += 1; return [] }
    func add(_ reminder: ScheduledReminder) async throws { calls += 1; additions += 1 }
    func removePending(_ identifiers: [String]) { calls += 1 }
    func removeDelivered(_ identifiers: [String]) { calls += 1 }
}

@main struct CommentDraftArchiveTests {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw NSError(domain: "CommentDraftArchiveTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCommentDraftTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try boundedRecoveryFiles(root.appendingPathComponent("Bounded"))
        try archiveCompatibility(root.appendingPathComponent("Archive"))
        try scratchpadCompatibility(root.appendingPathComponent("Scratchpads"))
        try composerIntegration(root.appendingPathComponent("AppState"))
        try await captionTitleIntegration(root.appendingPathComponent("CaptionTitles"))
        try pendingChecklistIntegration(root.appendingPathComponent("Checklist"))
        try await cleanDraftCacheIntegration(root.appendingPathComponent("CleanDraftCache"))
        print("PASS: \(checks) draft recovery checks; legacy compatibility, oversized project-note recovery, malformed-key preservation, composer/edit identity, posting/failure and unrelated task-draft preservation.")
    }

    @MainActor private static func cleanDraftCacheIntegration(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let captures = (0..<600).map { index in
            Capture(capturedAt: Date(timeIntervalSince1970: 1_760_000_000 + Double(index)),
                kind: index.isMultiple(of: 2) ? .text : .task,
                originalText: "Fictional cache record \(index)", title: "Fictional cache record \(index)")
        }
        try CaptureRepository(root: root).save(captures)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let suite = "DaBin.CleanDraftCache.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); store.cancelArchiveRepair() }
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        let client = CommentDraftNotifications()
        func makeState() -> AppState {
            AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: client),
                reMarkableSync: ReMarkableSyncController(store: store, defaults: defaults),
                aiWorkSync: AIWorkSyncController(store: store, defaults: defaults))
        }
        let state = makeState()
        defer { state.shutdownNotificationPresentation(); state.focusSessions.shutdown(); state.autoCapture.shutdown() }
        let weakDrafts = store.captures.map { WeakCachedDraft(state.detailDraft(for: $0)) }
        try expect(weakDrafts.filter { $0.draft != nil }.count <= 100 && weakDrafts[0].draft == nil,
                   "Browsing clean records retains only a bounded recent editor cache")
        try expect(weakDrafts.filter { $0.draft == nil }.allSatisfy { $0.publisher == nil },
                   "Evicted clean editors release their Combine publishers instead of retaining session-long subscriptions")
        try expect(!state.hasUnsavedDrafts, "Cache retirement never invents authored edits")
        let reserved = Array(store.captures.prefix(20))
        let externalCapture = reserved[0]
        let externalEditor = state.detailDraft(for: externalCapture)
        let dirtyCapture = reserved.first { $0.isTask && $0.id != externalCapture.id }!
        let pendingTitle = String(repeating: "x", count: 2_001)
        let pendingChecklist = String(repeating: "s", count: 501)
        let pendingComment = "  Pending reply — café שלום\nSecond line"
        let expectedCommentID = UUID()
        let weakDirty: WeakCachedDraft
        do {
            let dirty = state.detailDraft(for: dirtyCapture)
            dirty.title = pendingTitle
            dirty.pendingChecklistText = pendingChecklist
            dirty.commentComposer = pendingComment
            dirty.editingCommentID = expectedCommentID
            dirty.reminderEnabled = true
            dirty.reminderDate = Date().addingTimeInterval(3_600)
            weakDirty = WeakCachedDraft(dirty)
        }
        let historyCapture = reserved[4]
        state.openCaptureDetails(historyCapture.id)
        let historyDraft = WeakCachedDraft(state.selectedDraft!)
        state.selectedDraft!.taskDetailExpandedSections = ["comments"]
        state.openCaptureDetails(reserved[5].id)
        let conversion = reserved.first { !$0.isTask && ![externalCapture.id, dirtyCapture.id,
            historyCapture.id, reserved[5].id].contains($0.id) }!
        state.convertToTask(conversion)
        let convertedDraft = WeakCachedDraft(state.detailDraft(for: conversion))
        func churn() {
            for capture in store.captures.dropFirst(20) { _ = state.detailDraft(for: capture) }
        }
        churn()
        try expect(state.detailDraft(for: externalCapture) === externalEditor,
                   "An externally retained task or extended editor keeps its identity across cache pressure")
        state.back()
        try expect(historyDraft.draft != nil && state.selectedDraft === historyDraft.draft
                   && state.selectedDraft?.taskDetailExpandedSections == ["comments"],
                   "Clean history restores the same editor and disclosure state after cache pressure")
        try expect(convertedDraft.draft != nil && state.canUndoTaskConversion,
                   "The last conversion keeps its clean undo owner outside the recent cache")
        convertedDraft.draft!.pendingChecklistText = "Pending conversion step"
        try expect(!state.canUndoTaskConversion, "Pending edits still block conversion undo after cache pressure")
        externalEditor.commentComposer = "An edit made after the other clean records were visited"
        state.flushPendingDraftsForWindowInteraction()
        let recovery = DraftArchive(root: root).load()!
        let recoveredExternal = recovery.details.first { $0.captureID == externalCapture.id }
        let recoveredDirty = recovery.details.first { $0.captureID == dirtyCapture.id }
        try expect(recoveredExternal?.commentComposer == externalEditor.commentComposer,
                   "The retained editor's observers still persist edits made after cache pressure")
        try expect(weakDirty.draft != nil && recoveredDirty?.title?.count == 2_001
                   && recoveredDirty?.pendingChecklistText?.count == 501
                   && recoveredDirty?.commentComposer == pendingComment
                   && recoveredDirty?.editingCommentID == expectedCommentID
                   && recoveredDirty?.reminderEnabled == true && state.removalDiscardsEdits(dirtyCapture),
                   "Dirty, invalid, comment-edit and reminder work stays recoverable and deletion-protected")
        let reopened = makeState()
        defer { reopened.shutdownNotificationPresentation(); reopened.focusSessions.shutdown(); reopened.autoCapture.shutdown() }
        let restored = reopened.detailDraft(for: dirtyCapture)
        try expect(restored.title == pendingTitle && restored.pendingChecklistText == pendingChecklist
                   && restored.commentComposer == pendingComment && restored.editingCommentID == expectedCommentID,
                   "Cache pressure does not change exact draft recovery after restart")
        let retiredCapture = reserved[19]
        let retiredEditor = state.detailDraft(for: retiredCapture)
        await state.removeCapture(retiredCapture)
        state.persistDrafts()
        let recoveryURL = root.appendingPathComponent("Drafts.json")
        let before = try FileManager.default.attributesOfItem(atPath: recoveryURL.path)[.systemFileNumber] as? NSNumber
        retiredEditor.commentComposer = "A detached deleted editor must not schedule another archive write"
        state.flushPendingDraftsForWindowInteraction()
        try await Task.sleep(for: .milliseconds(200))
        let after = try FileManager.default.attributesOfItem(atPath: recoveryURL.path)[.systemFileNumber] as? NSNumber
        try expect(before != nil && before == after
                   && DraftArchive(root: root).load()?.details.contains { $0.captureID == retiredCapture.id } == false,
                   "Deleting an externally held editor retires its observers and queued persistence without resurrection")
        try expect(client.permissionRequests == 0 && client.additions == 0,
                   "Draft-cache checks never request notification permission or schedule reminders")
    }

    @MainActor private static func boundedRecoveryFiles(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var snapshot = DraftArchiveSnapshot()
        snapshot.note = "Keep this complete synthetic draft"
        try DraftArchive(root: root).save(snapshot)
        let draftURL = root.appendingPathComponent("Drafts.json")
        let draftBytes = try Data(contentsOf: draftURL)
        let writer = try FileHandle(forWritingTo: draftURL)
        try writer.truncate(atOffset: UInt64(DraftArchive.maximumBytes + 1))
        try writer.close()
        let before = try FileManager.default.attributesOfItem(atPath: draftURL.path)
        let damaged = DraftArchive(root: root)
        try expect(damaged.load() == nil && damaged.recoveryError != nil,
                   "An over-budget sparse draft reports recovery failure without decoding or replacing it")
        var rejected = false
        do { try damaged.save(DraftArchiveSnapshot()) } catch { rejected = true }
        let after = try FileManager.default.attributesOfItem(atPath: draftURL.path)
        let reader = try FileHandle(forReadingFrom: draftURL)
        let retained = try reader.read(upToCount: draftBytes.count)
        try reader.close()
        try expect(rejected && before[.size] as? NSNumber == after[.size] as? NSNumber
            && before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber
            && retained == draftBytes, "Oversized draft recovery keeps exact original bytes and refuses a later overwrite")

        let workspaceURL = root.appendingPathComponent(WorkspaceStore.filename)
        try WorkspaceStore.writeSnapshot(WorkspaceSnapshot(), at: root)
        let workspaceBytes = try Data(contentsOf: workspaceURL)
        let workspaceWriter = try FileHandle(forWritingTo: workspaceURL)
        try workspaceWriter.truncate(atOffset: UInt64(WorkspaceStore.maximumSnapshotBytes + 1))
        try workspaceWriter.close()
        let workspaceBefore = try FileManager.default.attributesOfItem(atPath: workspaceURL.path)
        let workspace = WorkspaceStore(root: root)
        try expect(workspace.error != nil, "An over-budget sparse workspace is a protected recovery error")
        rejected = false
        do { try workspace.setScratchpad(text: "Must not replace recovery data", project: nil) } catch { rejected = true }
        let workspaceAfter = try FileManager.default.attributesOfItem(atPath: workspaceURL.path)
        let workspaceReader = try FileHandle(forReadingFrom: workspaceURL)
        let retainedWorkspace = try workspaceReader.read(upToCount: workspaceBytes.count)
        try workspaceReader.close()
        try expect(rejected && workspaceBefore[.size] as? NSNumber == workspaceAfter[.size] as? NSNumber
            && workspaceBefore[.systemFileNumber] as? NSNumber == workspaceAfter[.systemFileNumber] as? NSNumber
            && retainedWorkspace == workspaceBytes, "An oversized workspace remains intact and blocks authored-note replacement")
    }

    @MainActor private static func scratchpadCompatibility(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = DraftArchive(root: root), file = root.appendingPathComponent("Drafts.json")
        var snapshot = DraftArchiveSnapshot()
        let text = "  " + String(repeating: "🦉", count: 250_001) + "\n\t"
        snapshot.pendingScratchpads = ["project:Fictional notes": text, "inbox:": " Unfiled draft\n"]
        try archive.save(snapshot)
        try expect(DraftArchive(root: root).load()?.pendingScratchpads == snapshot.pendingScratchpads,
                   "Oversized project notes recover verbatim without applying committed-note validation")
        let saved = try Data(contentsOf: file)
        snapshot.pendingScratchpads = ["not-a-project-key": "Invalid fixture"]
        var rejected = false
        do { try archive.save(snapshot) } catch { rejected = true }
        let afterRejectedSave = try Data(contentsOf: file)
        try expect(rejected && afterRejectedSave == saved, "Invalid recovery keys cannot replace a valid draft archive")
        var json = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        json.removeValue(forKey: "pendingScratchpads")
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        try expect(DraftArchive(root: root).load()?.pendingScratchpads == nil,
                   "Existing draft archives without project-note recovery remain readable")
        json["pendingScratchpads"] = ["project:": "Invalid project name"]
        let malformed = try JSONSerialization.data(withJSONObject: json)
        try malformed.write(to: file)
        let damaged = DraftArchive(root: root)
        try expect(damaged.load() == nil && damaged.recoveryError != nil,
                   "Malformed project-note recovery keys report a recoverable archive error")
        rejected = false
        do { try damaged.save(DraftArchiveSnapshot()) } catch { rejected = true }
        let afterRejectedRecovery = try Data(contentsOf: file)
        try expect(rejected && afterRejectedRecovery == malformed,
                   "Malformed note recovery data stays intact for recovery instead of being overwritten")
    }

    @MainActor private static func archiveCompatibility(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID(), commentID = UUID()
        var snapshot = DraftArchiveSnapshot()
        snapshot.task.pendingChecklistText = "Pending composer step"
        snapshot.details = [DetailDraftSnapshot(captureID: id, title: "Pending title", comment: "Saved aggregate", planning: TaskPlanning(),
            reminderEnabled: false, reminderMode: "date", countdownHours: 0, countdownMinutes: 30, reminderDate: Date(),
            commentComposer: "  Unsaved reply\n    with indentation", editingCommentID: commentID,
            pendingChecklistText: "  Pending detail step\n")]
        let archive = DraftArchive(root: root)
        try archive.save(snapshot)
        let loaded = DraftArchive(root: root).load()!
        try expect(loaded.details[0].commentComposer == snapshot.details[0].commentComposer && loaded.details[0].editingCommentID == commentID,
                   "Pending reply text and edited-entry identity survive draft restart")
        try expect(loaded.details[0].comment == "Saved aggregate" && loaded.details[0].title == "Pending title", "New draft fields retain existing pending data")
        try expect(loaded.task.pendingChecklistText == "Pending composer step"
            && loaded.details[0].pendingChecklistText == "  Pending detail step\n", "Both checklist composers recover exact unsubmitted text")
        let file = root.appendingPathComponent("Drafts.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        var detail = (json["details"] as! [[String: Any]])[0]
        detail.removeValue(forKey: "commentComposer"); detail.removeValue(forKey: "editingCommentID")
        detail.removeValue(forKey: "pendingChecklistText")
        var task = json["task"] as! [String: Any]
        task.removeValue(forKey: "pendingChecklistText"); json["task"] = task
        json["details"] = [detail]
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let legacy = DraftArchive(root: root).load()!
        try expect(legacy.details[0].commentComposer == nil && legacy.details[0].editingCommentID == nil && legacy.details[0].comment == "Saved aggregate",
                   "Legacy drafts decode absent composer fields without changing the aggregate")
        try expect(legacy.task.pendingChecklistText == nil && legacy.details[0].pendingChecklistText == nil,
            "Legacy checklist drafts decode missing pending text without changing saved steps")
        snapshot.details[0].title = String(repeating: "x", count: 2_001)
        snapshot.details.append(DetailDraftSnapshot(captureID: UUID(), title: "Other pending task", comment: "Other draft remains readable", planning: TaskPlanning(),
            reminderEnabled: false, reminderMode: "date", countdownHours: 0, countdownMinutes: 30, reminderDate: Date(),
            pendingChecklistText: "Other pending step"))
        try archive.save(snapshot)
        let invalidTypedTitle = DraftArchive(root: root).load()!
        try expect(invalidTypedTitle.details[0].title?.count == 2_001
            && invalidTypedTitle.details[1].pendingChecklistText == "Other pending step"
            && invalidTypedTitle.task.pendingChecklistText == "Pending composer step",
            "An invalid 2001-character typed title recovers alongside every unrelated draft")
        let broken = Data("{preserve this damaged fixture".utf8)
        try broken.write(to: file)
        let damaged = DraftArchive(root: root)
        try expect(damaged.load() == nil && damaged.recoveryError != nil, "Damaged drafts report recovery failure")
        var rejected = false
        do { try damaged.save(snapshot) } catch { rejected = true }
        let preserved = try Data(contentsOf: file)
        try expect(rejected && preserved == broken, "A failed recovery cannot overwrite the original draft file")
    }

    @MainActor private static func pendingChecklistIntegration(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let task = try store.createTask(text: "Fictional checklist draft task")
        let preferencesName = "DaBinChecklistDraft.\(UUID())"
        let preferences = UserDefaults(suiteName: preferencesName)!
        defer { preferences.removePersistentDomain(forName: preferencesName) }
        let previews = PreviewService(store: store, defaults: preferences)
        defer { previews.shutdown() }
        let notifications = CommentDraftNotifications()
        func makeState() -> AppState {
            AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: notifications))
        }
        let state = makeState()
        defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        state.openCapture(task.id)
        let draft = state.selectedDraft!
        draft.pendingChecklistText = "  Pending detail step\n"
        state.newTaskDraft.pendingChecklistText = "Pending new task step"
        try expect(draft.hasChanges && state.newTaskDraft.hasChanges, "Unsubmitted checklist text makes each owner a recoverable changed draft")
        state.persistDrafts()
        let recovered = makeState()
        defer { recovered.focusSessions.shutdown(); recovered.shutdownNotificationPresentation() }
        recovered.openCapture(task.id)
        let restored = recovered.selectedDraft!
        try expect(restored.pendingChecklistText == draft.pendingChecklistText
            && recovered.newTaskDraft.pendingChecklistText == "Pending new task step", "Both owning models restore unsubmitted checklist text after restart")
        restored.pendingChecklistText = String(repeating: "x", count: 501)
        recovered.saveDetail()
        try expect(restored.validationIssue == .planning && restored.hasUnresolvedValidation
            && restored.pendingChecklistText.count == 501 && task.taskPlanning?.checklist.isEmpty != false,
            "Oversized pending Detail step is rejected without mutation or lost input")
        restored.pendingChecklistText = "  Pending detail step\n"
        restored.title = String(repeating: "x", count: 2_001)
        recovered.saveDetail()
        try expect(restored.validationIssue == .title && restored.pendingChecklistText == "  Pending detail step\n",
            "Unrelated invalid task title never consumes the pending checklist entry")
        restored.title = task.title
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        recovered.saveDetail()
        try expect(restored.hasError && restored.pendingChecklistText == "  Pending detail step\n"
            && restored.planning.checklist.isEmpty && task.taskPlanning?.checklist.isEmpty != false,
            "Failed Detail persistence retains pending text without inserting a candidate into either plan")
        store.failureInjector = nil
        recovered.saveDetail()
        let firstID = task.taskPlanning!.checklist[0].id
        try expect(task.taskPlanning?.checklist.map(\.text) == ["Pending detail step"]
            && restored.pendingChecklistText.isEmpty && !restored.hasChanges, "Successful Detail save includes and clears exactly one pending step")
        recovered.saveDetail()
        try expect(task.taskPlanning?.checklist.count == 1 && task.taskPlanning?.checklist[0].id == firstID,
            "Repeated Detail save cannot duplicate a previously included pending step")
        restored.pendingChecklistText = "Keep this pending through immediate focus"
        _ = recovered.configureTaskFocus(task, hours: 0, minutes: 25)
        try expect(restored.pendingChecklistText == "Keep this pending through immediate focus"
            && task.taskPlanning?.checklist.count == 1, "Immediate focus saves do not consume or commit pending checklist text")
        recovered.openNewTask(); recovered.newTaskDraft.text = "Fictional task with pending step"
        recovered.newTaskDraft.pendingChecklistText = "Pending new task step"
        let before = store.captures.count
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        recovered.saveNewTask()
        try expect(store.captures.count == before && recovered.newTaskDraft.pendingChecklistText == "Pending new task step"
            && recovered.newTaskDraft.planning.checklist.isEmpty, "Failed Add task preserves its unsubmitted step without mutating the candidate plan")
        store.failureInjector = nil
        recovered.saveNewTask()
        let created = store.captures.first { $0.originalText == "Fictional task with pending step" }!
        try expect(store.captures.count == before + 1 && created.taskPlanning?.checklist.map(\.text) == ["Pending new task step"]
            && recovered.newTaskDraft.pendingChecklistText.isEmpty, "Successful Add task includes the typed pending step exactly once")
        let converted = try store.capture(text: "Fictional capture to promote")[0]
        recovered.openCapture(converted.id); recovered.convertToTask(converted)
        let convertedDraft = recovered.selectedDraft!
        try expect(recovered.canUndoTaskConversion, "Clean conversion offers Undo")
        convertedDraft.pendingChecklistText = "Pending conversion step"
        try expect(!recovered.canUndoTaskConversion, "A pending step makes conversion Undo unavailable")
        recovered.undoTaskConversion()
        try expect(converted.isTask && convertedDraft.pendingChecklistText == "Pending conversion step",
            "Direct conversion Undo cannot silently discard unsubmitted checklist text")
        convertedDraft.pendingChecklistText = ""; convertedDraft.title = "Pending converted title"
        try expect(!recovered.canUndoTaskConversion, "A pending title makes conversion Undo unavailable")
        convertedDraft.title = converted.title; convertedDraft.planning.priority = .high
        try expect(!recovered.canUndoTaskConversion, "A pending work plan makes conversion Undo unavailable")
        convertedDraft.planning = TaskPlanning()
        try expect(recovered.canUndoTaskConversion, "Returning to the committed conversion restores valid Undo availability")
        try expect(notifications.calls == 0, "Checklist commit and recovery never request or schedule notifications")
    }

    @MainActor private static func captionTitleIntegration(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let link = try store.capture(text: "https://example.invalid/client")[0]
        let suite = "DaBinTitleDraft.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        let notifications = CommentDraftNotifications()
        func makeState() -> AppState {
            AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: notifications))
        }
        let state = makeState()
        defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        state.openCapture(link.id)
        let draft = state.selectedDraft!
        draft.comment = "Pending discussion"
        draft.commentComposer = "Unposted reply"
        state.persistDrafts()
        let archive = DraftArchive(root: root)
        let commentOnly = archive.load()!
        try expect(commentOnly.details.first?.title == nil, "A comment-only draft never persists a generated caption title")

        link.title = "Later website preview"
        try store.save(captures: [link])
        let recovered = makeState()
        defer { recovered.focusSessions.shutdown(); recovered.shutdownNotificationPresentation() }
        recovered.openCapture(link.id)
        try expect(recovered.selectedDraft?.title == link.title && recovered.selectedDraft?.comment == draft.comment,
                   "Restoring a comment-only draft retains a newer website title")
        state.saveDetail()
        try expect(link.title == "Later website preview" && !link.hasCustomTitle && link.comment == "Pending discussion",
                   "Saving an older open draft changes the comment and preserves the newer generated title")

        draft.comment = "Separate unsaved change"
        draft.title = " \t "
        state.saveDetail()
        try expect(draft.validationIssue == .title && draft.hasError && link.comment == "Pending discussion",
                   "A blank caption title blocks the aggregate save without a partial commit")
        try expect(!state.renameCaption(link, to: draft.title) && link.title == "Later website preview",
                   "An invalid title-only save leaves the committed title intact")
        draft.discardTitleEdit(from: link)
        try expect(!draft.hasError && !draft.hasTitleChanges && draft.comment == "Separate unsaved change",
                   "Discarding a title clears title feedback and preserves other pending edits")

        draft.title = "  New title  "
        state.persistDrafts()
        let pending = archive.load()!
        let pendingState = makeState()
        defer { pendingState.focusSessions.shutdown(); pendingState.shutdownNotificationPresentation() }
        pendingState.openCapture(link.id)
        try expect(pendingState.selectedDraft?.title == draft.title && pendingState.selectedDraft?.hasTitleChanges == true,
                   "A real pending caption rename remains editable after draft recovery")
        try expect(state.renameCaption(link, to: draft.title) && link.title == "New title" && link.hasCustomTitle,
                   "Return commits and normalizes the caption title")
        try expect(draft.title == link.title && !draft.hasTitleChanges && draft.hasChanges
            && link.comment == "Pending discussion" && draft.commentComposer == "Unposted reply",
            "A title-only commit preserves pending comments and reconciles only the title")
        try store.renameCaption(link, to: "Newer durable title")
        try archive.save(pending)
        let staleState = makeState()
        defer { staleState.focusSessions.shutdown(); staleState.shutdownNotificationPresentation() }
        staleState.openCapture(link.id)
        try expect(staleState.selectedDraft?.title == link.title && staleState.selectedDraft?.hasTitleChanges == false,
                   "An older sidecar cannot resurrect a pending rename over a newer committed one")
        let current = staleState.selectedDraft!
        current.title = "Final title"
        staleState.saveDetail()
        try expect(link.title == "Final title" && link.comment == "Separate unsaved change",
                   "Save changes commits a caption title and pending detail edits together")

        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let image = try await store.importData(png, filename: "fixture.png")
        state.openCapture(image.id)
        let imageDraft = state.selectedDraft!
        try expect(CaptureCardPreviewPolicy.isFilenameTitle(image) && !imageDraft.hasTitleChanges,
                   "Opening an unrenamed image leaves the generated filename unedited")
        imageDraft.setCaptionTitleInput("fixture.pn", for: image)
        imageDraft.setCaptionTitleInput("fixture.png", for: image)
        try expect(imageDraft.hasTitleChanges && imageDraft.title == image.title,
                   "Finishing the hidden filename marks it as an intentional rename")
        state.persistDrafts()
        let imageState = makeState()
        defer { imageState.focusSessions.shutdown(); imageState.shutdownNotificationPresentation() }
        imageState.openCapture(image.id)
        try expect(imageState.selectedDraft?.hasTitleChanges == true,
                   "An intentional filename-equivalent edit survives draft recovery")
        imageState.saveDetail()
        try expect(image.hasCustomTitle && !CaptureCardPreviewPolicy.isFilenameTitle(image)
            && imageState.selectedDraft?.hasTitleChanges == false,
            "Saving promotes the chosen filename into a visible authored caption title")
    }

    @MainActor private static func composerIntegration(_ root: URL) throws {
        let store = try CaptureStore(root: root)
        let task = try store.createTask(text: "Comment fixture task")
        _ = try store.appendComment(task, text: "Existing reply")
        let preferencesName = "DaBinCommentDraft.\(UUID())"
        let preferences = UserDefaults(suiteName: preferencesName)!
        defer { preferences.removePersistentDomain(forName: preferencesName) }
        let previews = PreviewService(store: store, defaults: preferences)
        defer { previews.shutdown() }
        let notifications = CommentDraftNotifications()
        func makeState() -> AppState {
            AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: notifications))
        }
        let state = makeState()
        defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        state.openCapture(task.id)
        let draft = state.selectedDraft!
        draft.commentComposer = "Pending reply only"
        try expect(!draft.hasChanges, "Reply composer is independent of the task's Save edits operation")
        state.persistDrafts()
        let recovered = makeState()
        defer { recovered.focusSessions.shutdown(); recovered.shutdownNotificationPresentation() }
        recovered.openCapture(task.id)
        let recoveredDraft = recovered.selectedDraft!
        try expect(recoveredDraft.commentComposer == "Pending reply only" && recoveredDraft.editingCommentID == nil,
                   "A reply-only draft is persisted and restored even without other edits")
        recoveredDraft.title = "Unrelated pending task title"
        recoveredDraft.planning.priority = .high
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        let count = task.commentCount
        try expect(!recovered.postDetailComment(task, draft: recoveredDraft), "A failed reply save is surfaced")
        try expect(recoveredDraft.commentComposer == "Pending reply only" && recoveredDraft.hasError && task.commentCount == count,
                   "Failure preserves the composer and every committed reply")
        store.failureInjector = nil
        try expect(recovered.postDetailComment(task, draft: recoveredDraft), "Posting a valid reply succeeds")
        try expect(task.commentCount == count + 1 && recoveredDraft.commentComposer.isEmpty && recoveredDraft.editingCommentID == nil,
                   "Successful posting updates the thread and clears only the composer")
        try expect(recoveredDraft.title == "Unrelated pending task title" && recoveredDraft.planning.priority == .high && recoveredDraft.hasChanges,
                   "Posting retains unrelated pending task title and planning edits")
        let entry = task.commentThread[0]
        recoveredDraft.editingCommentID = entry.id
        recoveredDraft.commentComposer = "Edited but not yet posted"
        recovered.persistDrafts()
        let editingState = makeState()
        defer { editingState.focusSessions.shutdown(); editingState.shutdownNotificationPresentation() }
        editingState.openCapture(task.id)
        let editingDraft = editingState.selectedDraft!
        try expect(editingDraft.editingCommentID == entry.id && editingDraft.commentComposer == "Edited but not yet posted", "Pending per-entry edit survives restart with its target identity")
        try expect(editingState.postDetailComment(task, draft: editingDraft), "Recovered per-entry edit can be posted")
        try expect(task.commentCount == count + 1 && task.commentThread[0].id == entry.id && task.commentThread[0].createdAt == entry.createdAt
                   && task.commentThread[0].text == "Edited but not yet posted", "Editing updates one reply without appending or changing its original identity/date")
        editingDraft.comment = "Pending legacy aggregate edit"
        editingDraft.commentComposer = "Separate reply waiting"
        try expect(!editingState.postDetailComment(task, draft: editingDraft) && editingDraft.commentComposer == "Separate reply waiting", "An unresolved legacy aggregate edit is retained rather than silently overwritten")
        try expect(notifications.calls == 0, "Comment actions never request or schedule system notifications")
    }
}
