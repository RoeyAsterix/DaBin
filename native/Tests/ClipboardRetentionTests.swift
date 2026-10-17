import Foundation

@MainActor private final class RetentionReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { fatalError("Retention QA never requests permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class RetentionSuspension {
    private(set) var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered = true
        }
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@main
struct ClipboardRetentionTests {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "ClipboardRetentionTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinRetention-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("Live"))
        let workspace = WorkspaceStore(root: store.root)
        let service = ClipboardRetentionService(store: store, workspace: workspace)
        let now = Date()
        let old = now.addingTimeInterval(-95 * 86_400)
        func copy(_ text: String, at date: Date? = nil, origin: CaptureOrigin = .automaticClipboard) throws -> Capture {
            let stamp = date ?? old
            let capture = try store.capture(text: text, at: stamp, receipt: .automatic(origin))[0]
            capture.updatedAt = stamp
            try store.save(captures: [capture])
            return capture
        }
        let eligible = try copy("Unfiled old automatic text")
        let recent = try copy("A recent automatic copy", at: now)
        let task = try copy("A client commitment")
        try store.convertToTask(task)
        let attached = try copy("Task source material")
        try store.attachCapture(attached, to: task)
        let pinned = try copy("A pinned reply")
        try store.setOrganization(pinned, pinned: true, projectName: nil)
        let project = try copy("Client project resource")
        try store.setOrganization(project, pinned: false, projectName: "Client Example")
        let snippet = try copy("Named reusable reply")
        try workspace.setSnippetName("Reply", for: snippet.id)
        let shelf = try copy("Material waiting on the shelf")
        try workspace.setOnShelf([shelf.id], included: true)
        let intentionallyKept = try copy("A copy deliberately kept from Inbox")
        try workspace.markInboxProcessed([intentionallyKept.id])
        let reminder = try copy("Remind me about this copy")
        try store.update(reminder, comment: "", reminderAt: now.addingTimeInterval(86_400), reminderTimeZoneID: "UTC")
        let screenshot = try copy("Automatic screenshot fixture", origin: .automaticScreenshot)
        let manual = try store.capture(text: "Intentional manually saved note", at: old)[0]
        try expect(service.period == .never && service.retentionCandidates(at: now).isEmpty, "Retention is disabled by default")
        _ = await service.cleanup(at: now)
        try expect(store.trashedCaptures.isEmpty && !FileManager.default.fileExists(atPath: store.root.appendingPathComponent(ClipboardRetentionService.filename).path),
                   "Default startup cleanup does not move data or create a preference")
        try service.setPeriod(.days7)
        try expect(service.retentionCandidates(at: now).map(\.id) == [eligible.id], "Age-based cleanup excludes every protected kind of work")
        let result = await service.cleanup(at: now)
        try expect(result.movedCount == 1 && result.error == nil && store.trashedCaptures.contains { $0.id == eligible.id }, "Opt-in cleanup moves only eligible copies to recoverable trash")
        try expect([recent, task, attached, pinned, project, snippet, shelf, intentionallyKept, reminder, screenshot, manual].allSatisfy { expected in store.captures.contains { $0.id == expected.id } },
                   "Tasks, attachments, pins, projects, snippets, shelf, deliberately kept items, reminders, screenshots, and manual notes stay active")
        try store.restoreFromTrash(store.trashedCaptures.first { $0.id == eligible.id }!)
        try expect(service.retentionCandidates(at: now).isEmpty, "Restoring an old copy restarts retention instead of immediately trashing it again")
        try expect(ClipboardRetentionService(store: store, workspace: workspace).period == .days7, "Retention preference persists per local archive")
        let reopened = try CaptureStore(root: store.root)
        try expect(reopened.captures.contains { $0.id == eligible.id }, "Recovered copies survive restart")
        service.settingsFailureInjector = { throw CaptureStoreError.importVerificationFailed }
        do { try service.setPeriod(.days30); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(service.period == .days7 && ClipboardRetentionService(store: store, workspace: workspace).period == .days7,
                   "A failed settings write retains both in-memory and saved retention")
        service.settingsFailureInjector = nil

        let confirmed = service.clearCandidates.map(\.id)
        let arrivedLater = try copy("A copy arriving after confirmation", at: now)
        try store.setOrganization(recent, pinned: true, projectName: nil)
        let cleared = await service.clearUnfiledHistory(confirmedIDs: confirmed)
        try expect(cleared.movedCount == 1 && store.captures.contains { $0.id == arrivedLater.id } && store.captures.contains { $0.id == recent.id },
                   "Explicit clearing affects only confirmed IDs and rechecks protections")
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        let failed = await service.clearUnfiledHistory(confirmedIDs: [arrivedLater.id])
        try expect(failed.error != nil && failed.movedCount == 0 && store.captures.contains { $0.id == arrivedLater.id },
                   "A failed trash write reports failure and keeps the copy active")
        store.failureInjector = nil

        let protectedDuringCancel = try copy("Protected while indexing is being cancelled")
        service.onWillTrash = { capture in
            try? store.setOrganization(capture, pinned: true, projectName: nil)
            await Task.yield()
        }
        let protectedResult = await service.clearUnfiledHistory(confirmedIDs: [protectedDuringCancel.id])
        try expect(protectedResult.movedCount == 0 && store.captures.contains { $0.id == protectedDuringCancel.id },
                   "A copy pinned while background work is cancelled stays active")
        service.onWillTrash = nil
        let editedDuringCancel = try copy("Edited while cleanup cancels indexing")
        service.onWillTrash = { capture in
            try? store.update(capture, comment: "Just edited", reminderAt: nil, reminderTimeZoneID: nil)
            await Task.yield()
        }
        let editedResult = await service.cleanup(at: now)
        try expect(editedResult.movedCount == 0 && store.captures.contains { $0.id == editedDuringCancel.id },
                   "Automatic retention rechecks last activity after cancellation")
        service.onWillTrash = nil
        let cancelledCopy = try copy("Kept when cleanup is cancelled while stopping indexing")
        service.onWillTrash = { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            await Task.yield()
        }
        let cancelledOperation = Task { await service.clearUnfiledHistory(confirmedIDs: [cancelledCopy.id]) }
        let cancelledResult = await cancelledOperation.value
        try expect(cancelledResult.movedCount == 0 && cancelledResult.error != nil
                   && store.captures.contains { $0.id == cancelledCopy.id },
                   "Cancellation during an awaited callback prevents the pending trash commit")
        service.onWillTrash = nil

        let noteText = "  https://example.invalid/first\nhttps://example.invalid/second\n"
        let beforeNotes = store.captures.count
        let note = try store.createNote(text: noteText, projectName: "  Client A \n")
        try expect(store.captures.count == beforeNotes + 1 && note.kind == .text && note.originalText == noteText && note.originalURL == nil,
                   "An authored multi-link note stays one exact text record")
        try expect(note.projectName == "Client A", "A new note saves its normalized project in the same transaction")
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        do { _ = try store.createNote(text: "Keep this failed draft", projectName: "Client A"); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(store.captures.count == beforeNotes + 1, "Failed note creation leaves no partial capture")
        do { _ = try store.createTask(text: "Failed project task", projectName: "Client A"); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(store.captures.count == beforeNotes + 1, "Failed project task creation leaves no unfiled partial task")
        store.failureInjector = nil
        let projectTask = try store.createTask(text: "Project task", projectName: "Client B")
        try expect(try CaptureStore(root: store.root).captures.first { $0.id == projectTask.id }?.projectName == "Client B",
                   "A new task's project survives reopening without a second organization save")

        let boundedStore = try CaptureStore(root: root.appendingPathComponent("Bounded"))
        let boundedWorkspace = WorkspaceStore(root: boundedStore.root)
        let batch = try boundedStore.capture(text: (0..<205).map { "https://example.invalid/item-\($0)" }.joined(separator: "\n"),
                                            at: old, receipt: .automatic(.automaticClipboard))
        batch.forEach { $0.updatedAt = old }
        try boundedStore.save(captures: batch)
        let bounded = ClipboardRetentionService(store: boundedStore, workspace: boundedWorkspace)
        try bounded.setPeriod(.days90)
        let boundedResult = await bounded.cleanup(at: now)
        try expect(boundedResult.movedCount == 200 && boundedResult.remainingCount == 5 && boundedStore.captures.count == 5,
                   "Automatic cleanup is bounded to 200 records per pass")
        try bounded.setPeriod(.never)
        _ = await bounded.cleanup(at: now)
        try expect(boundedStore.captures.count == 5, "Turning retention off immediately stops future automatic passes")

        let unsafeStore = try CaptureStore(root: root.appendingPathComponent("Unreadable"))
        let unsafeWorkspaceURL = unsafeStore.root.appendingPathComponent(WorkspaceStore.filename)
        try Data("unreadable workspace".utf8).write(to: unsafeWorkspaceURL)
        let unknownWorkspace = WorkspaceStore(root: unsafeStore.root)
        let unknown = ClipboardRetentionService(store: unsafeStore, workspace: unknownWorkspace)
        _ = try unsafeStore.capture(text: "Protected because references are unreadable", at: old, receipt: .automatic(.automaticClipboard))
        try expect(unknown.clearCandidates.isEmpty, "Unreadable workspace references fail closed and protect clipboard history")
        let unsafeSettingsURL = unsafeStore.root.appendingPathComponent(ClipboardRetentionService.filename)
        let bytes = Data("unknown settings".utf8)
        try bytes.write(to: unsafeSettingsURL)
        let unknownSettings = ClipboardRetentionService(store: unsafeStore, workspace: unknownWorkspace)
        try expect(unknownSettings.period == .never && unknownSettings.error != nil, "Unreadable retention settings disable cleanup with visible feedback")
        let unreadableError = unknownSettings.error
        let unreadableCleanup = await unknownSettings.cleanup(at: now)
        try expect(unreadableCleanup.error == unreadableError && unknownSettings.error == unreadableError
                   && unknownSettings.lastResult == nil && unsafeStore.trashedCaptures.isEmpty,
                   "Automatic startup cleanup preserves unreadable-settings feedback without suggesting successful cleanup")
        do { try unknownSettings.setPeriod(.days7); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch WorkspaceError.invalidArchive {}
        try expect(try Data(contentsOf: unsafeSettingsURL) == bytes, "Unreadable retention settings are preserved")
        try await boundedSettings(root.appendingPathComponent("BoundedSettings"), now: now)
        try await liveDraftProtection(root.appendingPathComponent("LiveDrafts"), now: now)
        try await shutdownDuringCleanup(root.appendingPathComponent("Shutdown"), now: now)
        print("PASS: \(checks) clipboard retention, recovery, protected-work, and note-capture checks.")
    }

    /// The saved preference may be supplied by an imported or externally
    /// edited archive. Rejected metadata must never enable cleanup or be
    /// overwritten while the user is being told that the original was kept.
    @MainActor private static func boundedSettings(_ root: URL, now: Date) async throws {
        let files = FileManager.default
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"), repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: store.root)
        let settingsURL = store.root.appendingPathComponent(ClipboardRetentionService.filename)
        let old = now.addingTimeInterval(-95 * 86_400)
        let capture = try store.capture(text: "Fictional automatic copy protected by rejected settings",
            at: old, receipt: .automatic(.automaticClipboard))[0]
        capture.updatedAt = old
        try store.save(captures: [capture])
        let json = Data(#"{"version":1,"period":30}"#.utf8)
        func paddedSettings(_ count: Int) -> Data {
            json + Data(repeating: 0x20, count: count - json.count)
        }

        let exact = paddedSettings(65_536)
        try exact.write(to: settingsURL)
        let accepted = ClipboardRetentionService(store: store, workspace: workspace)
        try expect(accepted.period == .days30 && accepted.error == nil
            && accepted.retentionCandidates(at: now).map(\.id) == [capture.id],
            "A valid retention preference at the exact byte limit loads and admits the expected old copy")
        try expect(try Data(contentsOf: settingsURL) == exact,
            "Loading exact-limit settings preserves their original JSON whitespace and bytes")
        try accepted.setPeriod(.days7)
        let changed = try Data(contentsOf: settingsURL)
        let written = try JSONSerialization.jsonObject(with: changed) as? [String: Int]
        try expect(written == ["version": 1, "period": 7]
            && ClipboardRetentionService(store: store, workspace: workspace).period == .days7,
            "A user change after an exact-limit load retains the current JSON format and reopens correctly")

        func requireReadOnly(_ rejected: ClipboardRetentionService, label: String) async throws {
            let message = rejected.error
            try expect(rejected.period == .never && message != nil,
                "\(label): rejected settings keep retention off and report the read failure")
            let result = await rejected.cleanup(at: now)
            try expect(result.movedCount == 0 && result.error == message && rejected.lastResult == nil
                && store.captures.contains { $0.id == capture.id } && store.trashedCaptures.isEmpty,
                "\(label): startup cleanup preserves the eligible original and the failure feedback")
            do {
                try rejected.setPeriod(.days7)
                throw NSError(domain: "ExpectedFailure", code: 1)
            } catch WorkspaceError.invalidArchive { }
            try expect(rejected.period == .never && rejected.error == message,
                "\(label): a preference mutation cannot overwrite unreadable original settings")
        }

        let over = paddedSettings(65_537)
        try over.write(to: settingsURL)
        try await requireReadOnly(ClipboardRetentionService(store: store, workspace: workspace), label: "One byte over limit")
        try expect(try Data(contentsOf: settingsURL) == over,
            "One-byte-over-limit settings remain byte-for-byte intact after rejected cleanup and preference writes")

        // This file has an 8 MiB logical extent but only two tiny written
        // ranges. Do not read its body into Data to prove it was preserved.
        try files.removeItem(at: settingsURL)
        try Data().write(to: settingsURL)
        let sparseSize: UInt64 = 8 * 1_024 * 1_024
        let head = Data("Fictional oversized retention settings header".utf8)
        let tail = Data("Fictional untouched tail".utf8)
        let writer = try FileHandle(forWritingTo: settingsURL)
        do {
            try writer.truncate(atOffset: sparseSize)
            try writer.seek(toOffset: 0); try writer.write(contentsOf: head)
            try writer.seek(toOffset: sparseSize - UInt64(tail.count)); try writer.write(contentsOf: tail)
            try writer.close()
        } catch { try? writer.close(); throw error }
        let before = try files.attributesOfItem(atPath: settingsURL.path)
        try await requireReadOnly(ClipboardRetentionService(store: store, workspace: workspace), label: "Sparse over-limit file")
        let after = try files.attributesOfItem(atPath: settingsURL.path)
        let reader = try FileHandle(forReadingFrom: settingsURL)
        defer { try? reader.close() }
        let preservedHead = try reader.read(upToCount: head.count)
        try reader.seek(toOffset: sparseSize - UInt64(tail.count))
        let preservedTail = try reader.read(upToCount: tail.count)
        try expect((before[.size] as? NSNumber)?.uint64Value == sparseSize
            && (after[.size] as? NSNumber)?.uint64Value == sparseSize
            && before[.systemFileNumber] as? NSNumber != nil && before[.systemNumber] as? NSNumber != nil
            && (before[.systemFileNumber] as? NSNumber) == (after[.systemFileNumber] as? NSNumber)
            && (before[.systemNumber] as? NSNumber) == (after[.systemNumber] as? NSNumber)
            && preservedHead == head && preservedTail == tail,
            "Sparse rejected settings keep the same file identity, logical extent, header and tail without reading the body")

        try files.removeItem(at: settingsURL)
        let target = root.appendingPathComponent("Fictional-external-retention.json")
        let externalBytes = Data(#"{"version":1,"period":90}"#.utf8)
        try externalBytes.write(to: target)
        try files.createSymbolicLink(atPath: settingsURL.path, withDestinationPath: target.path)
        try await requireReadOnly(ClipboardRetentionService(store: store, workspace: workspace), label: "Symbolic-link settings")
        try expect(try files.destinationOfSymbolicLink(atPath: settingsURL.path) == target.path,
            "Rejected settings leave the symbolic link itself intact")
        try expect(try Data(contentsOf: target) == externalBytes,
            "Rejected cleanup and preference writes preserve the symbolic link target exactly")
    }

    @MainActor private static func liveDraftProtection(_ root: URL, now: Date) async throws {
        let suite = "DaBinRetentionDrafts.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        func makeState(_ backingStore: CaptureStore) -> AppState {
            let previews = PreviewService(store: backingStore, defaults: defaults)
            let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: backingStore),
                pasteboardProvider: { fatalError("Retention QA never reads user clipboard") }, sourceApplicationProvider: { nil })
            return AppState(store: backingStore, previews: previews,
                reminders: ReminderService(store: backingStore, client: RetentionReminderClient()), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Retention QA never writes user clipboard") }),
                folderOpener: { _ in fatalError("Retention QA never opens Finder") })
        }
        func stop(_ state: AppState) {
            state.clipboardRetention.shutdown(); state.shutdownNotificationPresentation()
            state.focusSessions.shutdown(); state.autoCapture.shutdown(); state.previews.shutdown()
        }
        let state = makeState(store)
        defer { stop(state) }
        let old = now.addingTimeInterval(-95 * 86_400)
        func copy(_ text: String) throws -> Capture {
            let capture = try store.capture(text: text, at: old, receipt: .automatic(.automaticClipboard))[0]
            capture.updatedAt = old
            try store.save(captures: [capture])
            return capture
        }
        let detail = try copy("Old copy with an unfinished detail")
        let composer = try copy("Old copy with a new comment")
        let editing = try copy("Old copy editing a saved comment")
        let clean = try copy("Old copy with an unchanged open detail")
        let entry = try store.appendComment(editing, text: "Saved comment", at: old)
        let detailText = "  Unfinished detail — עברית 日本語 📝\n"
        let composerText = "  New unsaved comment\n"
        state.openCapture(detail.id)
        state.selectedDraft?.comment = detailText
        state.openCapture(composer.id)
        state.selectedDraft?.commentComposer = composerText
        try expect(state.selectedDraft?.hasChanges == false, "Comment-only composition exercises protection beyond hasChanges")
        state.openCapture(editing.id)
        state.selectedDraft?.editingCommentID = entry.id
        try expect(state.selectedDraft?.hasChanges == false && state.selectedDraft?.commentComposer.isEmpty == true,
                   "An unfinished empty comment edit exercises its separate recoverable identity")
        state.openCapture(clean.id)
        try state.clipboardRetention.setPeriod(.days7)
        try expect(Set(state.clipboardRetention.retentionCandidates(at: now).map(\.id)) == [clean.id],
                   "Live details, comment composition and empty comment edits are protected even after navigating away")
        let automatic = await state.clipboardRetention.cleanup(at: now)
        try expect(automatic.movedCount == 1 && store.trashedCaptures.contains { $0.id == clean.id },
                   "An unchanged open detail remains eligible while authored drafts survive automatic retention")
        let explicit = await state.clipboardRetention.clearUnfiledHistory(confirmedIDs: [detail.id, composer.id, editing.id])
        try expect(explicit.movedCount == 0 && [detail, composer, editing].allSatisfy { $0.deletedAt == nil },
                   "Explicit history clearing also honors every live recoverable draft")

        let late = try copy("Draft begins while derivative work is being cancelled")
        let lateText = "Typed during cleanup suspension"
        state.clipboardRetention.onWillTrash = { capture in
            state.openCapture(capture.id)
            state.selectedDraft?.commentComposer = lateText
            await Task.yield()
        }
        let lateResult = await state.clipboardRetention.clearUnfiledHistory(confirmedIDs: [late.id])
        state.clipboardRetention.onWillTrash = nil
        try expect(lateResult.movedCount == 0 && late.deletedAt == nil && state.selectedDraft?.commentComposer == lateText,
                   "Cleanup re-reads live draft protection after its awaited cancellation callback")
        state.persistDrafts()
        let reopenedStore = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopenedStore.cancelArchiveRepair() }
        let reopened = makeState(reopenedStore)
        defer { stop(reopened) }
        try expect(reopened.clipboardRetention.retentionCandidates(at: now).isEmpty,
                   "Recovered drafts are protected before startup cleanup can admit their captures")
        reopened.openCapture(detail.id)
        try expect(reopened.selectedDraft?.comment == detailText, "Detail text survives cleanup and reopening exactly")
        reopened.openCapture(composer.id)
        try expect(reopened.selectedDraft?.commentComposer == composerText, "Comment composition survives cleanup and reopening exactly")
        reopened.openCapture(editing.id)
        try expect(reopened.selectedDraft?.editingCommentID == entry.id && reopened.selectedDraft?.commentComposer.isEmpty == true,
                   "An empty unfinished comment edit survives reopening with its original comment identity")
        reopened.openCapture(late.id)
        try expect(reopened.selectedDraft?.commentComposer == lateText, "The draft started during cleanup is recoverable on reopening")
    }

    @MainActor private static func shutdownDuringCleanup(_ root: URL, now: Date) async throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: root)
        let service = ClipboardRetentionService(store: store, workspace: workspace)
        let old = now.addingTimeInterval(-95 * 86_400)
        let capture = try store.capture(text: "Keep this copy when shutdown interrupts cleanup", at: old,
                                        receipt: .automatic(.automaticClipboard))[0]
        capture.updatedAt = old
        try store.save(captures: [capture])
        try service.setPeriod(.days7)
        let settingsURL = root.appendingPathComponent(ClipboardRetentionService.filename)
        let savedSettings = try Data(contentsOf: settingsURL)
        let suspension = RetentionSuspension()
        var callbacks = 0
        service.onWillTrash = { _ in callbacks += 1; await suspension.wait() }
        let operation = Task { await service.cleanup(at: now) }
        defer { suspension.release(); operation.cancel(); service.shutdown() }
        let deadline = Date().addingTimeInterval(2)
        while !suspension.entered && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try expect(suspension.entered && service.isRunning, "Cleanup is suspended at its real awaited derivative teardown boundary")
        service.shutdown()
        service.shutdown()
        suspension.release()
        let result = await operation.value
        try expect(result.movedCount == 0 && result.error != nil && capture.deletedAt == nil && store.trashedCaptures.isEmpty,
                   "Idempotent shutdown prevents the suspended cleanup from committing trash after it resumes")
        try expect(!service.isRunning && service.lastResult == nil && service.error == nil && service.visibleResultMessage == nil,
                   "A stopped cleanup releases its running state without publishing late feedback")
        let restarted = await service.cleanup(at: now)
        let cleared = await service.clearUnfiledHistory(confirmedIDs: [capture.id])
        try expect(restarted.movedCount == 0 && restarted.error != nil && cleared.movedCount == 0 && cleared.error != nil
                   && callbacks == 1 && service.clearCandidates.isEmpty,
                   "Shutdown rejects both automatic and explicit cleanup without invoking teardown again")
        do { try service.setPeriod(.days30); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch let error as NSError { try expect(error.domain == "DaBin.ClipboardRetention", "Stopped retention rejects settings mutations") }
        let settingsAfterShutdown = try Data(contentsOf: settingsURL)
        try expect(service.period == .days7 && settingsAfterShutdown == savedSettings && capture.deletedAt == nil,
                   "No settings or capture mutation can restart a stopped service")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopened.cancelArchiveRepair() }
        try expect(reopened.captures.contains { $0.id == capture.id } && reopened.trashedCaptures.isEmpty,
                   "The copy protected by shutdown remains active after reopening")
    }
}
