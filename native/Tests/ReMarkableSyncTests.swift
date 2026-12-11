import Foundation
import CoreGraphics

/// Uses generated PDFs and isolated stores. Never opens the companion app,
/// a real reMarkable account, personal notebooks or the system clipboard.
@main @MainActor
struct ReMarkableSyncTests {
    private static var checks = 0
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw NSError(domain: "ReMarkableSyncTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinReMarkableSync-" + UUID().uuidString)
        try OriginalFileStorage.ensurePrivateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        try await reconciliation(root)
        try await failedFolderChange(root)
        try await replacementRecovery(root)
        try await obsoletePDFConflict(root)
        try await obsoletePDFChangedAfterVerification(root)
        try await cancelledReplacementRetainsRecovery(root)
        try stagingCleanup(root)
        try await backup(root)
        try await restoredTrashedNotebook(root)
        print("PASS: \(checks) reMarkable one-way sync, removal, restart, replacement recovery and backup checks")
    }

    private static func pdf(_ url: URL, tone: CGFloat) throws {
        var media = CGRect(x: 0, y: 0, width: 300, height: 400)
        guard let context = CGContext(url as CFURL, mediaBox: &media, nil) else { throw CaptureStoreError.invalidManagedPath }
        context.beginPDFPage(nil)
        context.setFillColor(gray: tone, alpha: 1)
        context.fill(CGRect(x: 24, y: 30, width: 250, height: 70))
        context.endPDFPage(); context.closePDF()
    }

    private static func failedFolderChange(_ root: URL) async throws {
        let original = root.appendingPathComponent("Current library", isDirectory: true)
        let replacement = root.appendingPathComponent("Replacement library", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(original)
        let store = try CaptureStore(root: root.appendingPathComponent("Folder switch archive"))
        let sync = ReMarkableSyncController(store: store)
        defer { sync.stop() }
        try sync.connect(folder: original)
        await sync.waitForSync()
        var refused = false
        do { try sync.connect(folder: replacement) } catch { refused = true }
        try expect(refused && sync.isConnected && sync.folderURL == original,
            "A folder that disappears after selection leaves the original notebook connection active")
        try pdf(original.appendingPathComponent("New note.pdf"), tone: 0.4)
        sync.syncNow()
        await sync.waitForSync()
        try expect(store.captures.map(\.title) == ["New note"],
            "The original library still syncs new notebooks after a failed change")
        try OriginalFileStorage.ensurePrivateDirectory(replacement)
        try pdf(replacement.appendingPathComponent("Another note.pdf"), tone: 0.6)
        try sync.connect(folder: replacement)
        await sync.waitForSync()
        try expect(sync.folderURL == replacement && Set(store.captures.map(\.title)) == ["New note", "Another note"],
            "Retry with a valid replacement switches folders and keeps imported notebooks")
    }

    private static func reconciliation(_ root: URL) async throws {
        let source = root.appendingPathComponent("FictionalLibrary", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(source)
        let sourcePDF = source.appendingPathComponent("Planning.pdf")
        try pdf(sourcePDF, tone: 0.2)
        let firstBytes = try Data(contentsOf: sourcePDF)
        let store = try CaptureStore(root: root.appendingPathComponent("SyncArchive"))
        let sync = ReMarkableSyncController(store: store)
        try expect(!sync.isConnected && !sync.isSyncing && store.captures.isEmpty, "Constructing a controller is inert")
        var updates = 0; var cancellations = 0
        sync.onDidUpdate = { values in updates += values.count }
        sync.onWillUpdate = { _ in cancellations += 1 }
        sync.selectedProject = "Fictional client"
        try sync.connect(folder: source)
        await sync.waitForSync()
        try expect(sync.error == nil && sync.importedCount == 1, "A selected PDF folder imports one notebook")
        try expect(store.captures.count == 1 && updates == 1, "One PDF creates one ordinary capture with preview callback")
        guard let capture = store.captures.first else { throw CaptureStoreError.emptyInput }
        let originalDate = capture.capturedAt
        try expect(capture.title == "Planning" && capture.projectName == "Fictional client", "Source title and chosen project are applied")
        try expect(capture.sourceURL?.hasPrefix("dabin-remarkable://") == true, "Durable external identity belongs to the capture")
        try expect(capture.kind == .pdf && capture.sourceApplicationName == "reMarkable" && capture.sourceApplicationBundleIdentifier == "com.remarkable.desktop",
            "Mirrors retain PDF classification and discoverable reMarkable source provenance")
        try expect(try Data(contentsOf: sourcePDF) == firstBytes, "Import leaves source bytes unchanged")
        sync.syncNow(); await sync.waitForSync()
        try expect(store.captures.count == 1 && updates == 1 && cancellations == 0, "Unchanged scans skip rendering, saving and preview work")
        try store.convertToTask(capture)
        _ = try store.appendComment(capture, text: "A user-authored follow-up")
        try store.renameCaption(capture, to: "My own task title")
        try store.setOrganization(capture, pinned: true, projectName: "Changed project")
        let firstManaged = store.managedURL(for: capture)!
        try pdf(sourcePDF, tone: 0.8)
        let secondBytes = try Data(contentsOf: sourcePDF)
        sync.syncNow(); await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 1 && store.captures[0] === capture, "Changed notebook updates the same capture instance")
        try expect(capture.title == "My own task title" && capture.projectName == "Changed project" && capture.isPinned,
            "Manual title, project and pinned state survive an external update")
        try expect(capture.isTask && capture.commentThread.map(\.text) == ["A user-authored follow-up"], "Task conversion and comment thread survive")
        try expect(capture.capturedAt == originalDate && cancellations == 1 && updates == 2, "Receipt date is fixed and old preview/index work is quiesced")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == secondBytes, "Updated PDF is complete")
        try expect(!FileManager.default.fileExists(atPath: firstManaged.path), "Obsolete original is retired after metadata commit")
        sync.stop()
        let second = ReMarkableSyncController(store: store)
        try second.connect(folder: source); await second.waitForSync()
        try expect(store.captures.count == 1 && second.importedCount == 1, "Reconnect uses durable manifest identity")
        try store.moveToTrash(capture)
        second.syncNow(); await second.waitForSync()
        try expect(store.captures.isEmpty && store.trashedCaptures.count == 1, "Sync respects Recently Deleted")
        _ = try store.permanentlyRemove(store.trashedCaptures.first { $0.id == capture.id }!)
        second.syncNow(); await second.waitForSync()
        try expect(store.captures.isEmpty && store.trashedCaptures.isEmpty, "Permanent removal leaves a sync tombstone")
        second.disconnect()
        try expect(!second.isConnected && !second.isSyncing, "Disconnect stops observation and ongoing sync")
        let third = ReMarkableSyncController(store: store)
        try third.connect(folder: source); await third.waitForSync()
        try expect(store.captures.isEmpty, "Removal tombstone survives reconnect and controller restart")
        third.stop()
        let clone = try await store.importFile(sourcePDF, originalName: "Notebook.pdf",
            source: .init(url: capture.sourceURL))
        let clonedBytes = try Data(contentsOf: store.managedURL(for: clone)!)
        let cloneDate = clone.updatedAt
        try pdf(sourcePDF, tone: 0.6)
        let cloneSync = ReMarkableSyncController(store: store)
        var cloneUpdates = 0
        cloneSync.onDidUpdate = { cloneUpdates += $0.count }
        try cloneSync.connect(folder: source); await cloneSync.waitForSync()
        try expect(cloneUpdates == 0 && clone.updatedAt == cloneDate,
            "A second copy with the same source marker cannot override a permanent-removal tombstone")
        try expect(try Data(contentsOf: store.managedURL(for: clone)!) == clonedBytes,
            "An authoritative removed notebook never updates a different capture's PDF")
        cloneSync.stop()

        // If an import committed before the manifest write, the durable source
        // marker recovers its identity instead of creating a second caption.
        let recoveryStore = try CaptureStore(root: root.appendingPathComponent("ReceiptRecovery"))
        let notebook = try ReMarkableLibrary.scan(root: source).notebooks[0]
        let marker = ReMarkableSyncPersistence.marker(library: ReMarkableSyncPersistence.namespace(for: source), notebookID: notebook.id)
        let imported = try await recoveryStore.importFile(sourcePDF, originalName: "Notebook.pdf", source: .init(url: marker))
        let recoveredSync = ReMarkableSyncController(store: recoveryStore)
        try recoveredSync.connect(folder: source); await recoveredSync.waitForSync()
        try expect(recoveryStore.captures.count == 1 && recoveryStore.captures[0].id == imported.id,
            "An interrupted receipt save recovers the already imported external ID")
        recoveredSync.stop()
        try FileManager.default.removeItem(at: sourcePDF)
        let removalSync = ReMarkableSyncController(store: recoveryStore)
        try removalSync.connect(folder: source); await removalSync.waitForSync()
        try expect(recoveryStore.captures.count == 1 && recoveryStore.managedURL(for: imported) != nil,
            "Removing a source document never removes the saved DaBin original")
        removalSync.stop()
        try pdf(sourcePDF, tone: 0.8)
        let otherLibrary = root.appendingPathComponent("OtherFictionalLibrary", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(otherLibrary)
        try pdf(otherLibrary.appendingPathComponent("Planning.pdf"), tone: 0.6)
        let otherSync = ReMarkableSyncController(store: recoveryStore)
        try otherSync.connect(folder: otherLibrary); await otherSync.waitForSync()
        try expect(recoveryStore.captures.count == 2,
            "Equal notebook filenames in separate source libraries have independent identities")
        otherSync.stop()

        // Disconnect between rendering and replacement must suppress the commit.
        let cancellationStore = try CaptureStore(root: root.appendingPathComponent("Cancellation"))
        let cancellationSync = ReMarkableSyncController(store: cancellationStore)
        try cancellationSync.connect(folder: source); await cancellationSync.waitForSync()
        let retained = cancellationStore.captures[0]
        let retainedBytes = try Data(contentsOf: cancellationStore.managedURL(for: retained)!)
        cancellationSync.onWillUpdate = { _ in cancellationSync.disconnect() }
        try pdf(sourcePDF, tone: 0.4)
        cancellationSync.syncNow(); await cancellationSync.waitForSync()
        try expect(!cancellationSync.isConnected && !cancellationSync.isSyncing, "Disconnect cancels a suspended update")
        try expect(try Data(contentsOf: cancellationStore.managedURL(for: retained)!) == retainedBytes,
            "A disconnected generation cannot commit late rendered bytes")
        let identityBefore = ReMarkableSyncPersistence.namespace(for: source)
        let renamed = root.appendingPathComponent("RenamedFictionalLibrary", isDirectory: true)
        try FileManager.default.moveItem(at: source, to: renamed)
        try expect(ReMarkableSyncPersistence.namespace(for: renamed) == identityBefore,
            "Renaming the same physical library retains its filesystem namespace")
        let renameSync = ReMarkableSyncController(store: recoveryStore)
        try renameSync.connect(folder: renamed); await renameSync.waitForSync()
        try expect(recoveryStore.captures.count == 2 && recoveryStore.currentCapture(id: imported.id) != nil,
            "Reconnect after a library rename updates the same notebook without duplication")
        renameSync.stop()
    }

    private static func replacementRecovery(_ root: URL) async throws {
        for checkpoint in ImportCheckpoint.allCases {
            let folder = root.appendingPathComponent("Checkpoint-" + checkpoint.rawValue)
            let source = root.appendingPathComponent(UUID().uuidString + ".pdf")
            try pdf(source, tone: 0.3)
            let before = try Data(contentsOf: source)
            let store = try CaptureStore(root: folder)
            let capture = try await store.importFile(source, originalName: "Notebook.pdf",
                source: .init(url: "dabin-remarkable://fictional/source"))
            try store.convertToTask(capture)
            _ = try store.appendComment(capture, text: "Retained comment")
            let stamp = capture.capturedAt
            try pdf(source, tone: 0.9)
            let after = try Data(contentsOf: source)
            store.failureInjector = { point in if point == checkpoint { throw CaptureStoreError.injectedInterruption } }
            do {
                try await store.replaceReMarkablePDF(source, for: capture, title: "Updated")
                try expect(false, "Each injected checkpoint must stop the update")
            } catch CaptureStoreError.injectedInterruption { checks += 1 }
            store.failureInjector = nil
            let reopened = try CaptureStore(root: folder)
            let value = reopened.captures[0]
            let bytes = try Data(contentsOf: reopened.managedURL(for: value)!)
            try expect(bytes == (checkpoint == .afterMetadataSave ? after : before),
                "\(checkpoint.rawValue) reopens one complete durable PDF")
            try expect(value.id == capture.id && value.isTask && value.commentCount == 1 && value.capturedAt == stamp,
                "\(checkpoint.rawValue) preserves receipt and user work")
            let journals = folder.appendingPathComponent("ReMarkable/Replacements")
            try expect(try FileManager.default.contentsOfDirectory(atPath: journals.path).isEmpty,
                "\(checkpoint.rawValue) retires its replacement journal")
            try expect(try Data(contentsOf: source) == after, "\(checkpoint.rawValue) never writes the source")
        }
    }

    private static func obsoletePDFChangedAfterVerification(_ root: URL) async throws {
        for mode in ["unchanged", "atomic-same-bytes", "in-place", "reappeared"] {
            let source = root.appendingPathComponent("Late edit source-" + mode + ".pdf")
            try pdf(source, tone: 0.2)
            let folder = root.appendingPathComponent("Late obsolete edit-" + mode)
            let store = try CaptureStore(root: folder)
            let capture = try await store.importFile(source, originalName: "Notebook.pdf",
                source: .init(url: "dabin-remarkable://fictional/late-edit-" + mode))
            let obsolete = store.managedURL(for: capture)!
            let originalBytes = try Data(contentsOf: obsolete)
            let originalIdentity = try OriginalFileStorage.identityIfPresent(obsolete)
            var editedBytes = originalBytes
            editedBytes[editedBytes.startIndex] ^= 1
            let externalBytes = mode == "in-place" ? editedBytes : originalBytes
            if mode != "unchanged" {
                store.reMarkableCleanupVerifier = { url in
                    // Exercise the real hash, then place the external mutation
                    // in the exact worker-to-main-actor handoff being protected.
                    let verified = try OriginalFileStorage.verifyWithRevision(url)
                    if mode == "reappeared" {
                        try FileManager.default.removeItem(at: url)
                        try originalBytes.write(to: url, options: .atomic)
                        // The worker observed absence; the newly appeared path
                        // must not be adopted through synchronous fallback.
                        return nil
                    } else if mode == "atomic-same-bytes" {
                        try originalBytes.write(to: url, options: .atomic)
                        guard try OriginalFileStorage.identityIfPresent(url) != originalIdentity else {
                            throw CaptureStoreError.invalidOriginal("The replacement fixture must use a new inode.")
                        }
                    } else {
                        let handle = try FileHandle(forWritingTo: url)
                        defer { try? handle.close() }
                        try handle.write(contentsOf: externalBytes)
                        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
                        guard try OriginalFileStorage.identityIfPresent(url) == originalIdentity else {
                            throw CaptureStoreError.invalidOriginal("The edit fixture must retain its inode.")
                        }
                    }
                    return verified
                }
            }
            try pdf(source, tone: 0.8)
            let latest = try Data(contentsOf: source)
            try await store.replaceReMarkablePDF(source, for: capture, title: "Latest notebook")
            try expect(try Data(contentsOf: store.managedURL(for: capture)!) == latest,
                "\(mode) cleanup keeps the newly committed PDF selected and exact")
            if mode == "unchanged" {
                try expect(!FileManager.default.fileExists(atPath: obsolete.path),
                    "An unchanged obsolete PDF is removed after background verification")
            } else {
                try expect(try Data(contentsOf: obsolete) == externalBytes && store.error?.contains("preserved") == true,
                    "\(mode) after hashing preserves the current obsolete pathname instead of deleting another writer's file")
            }
            let journals = folder.appendingPathComponent("ReMarkable/Replacements")
            try expect(try FileManager.default.contentsOfDirectory(atPath: journals.path).isEmpty,
                "\(mode) cleanup retires the committed receipt without reauthorizing deletion on reopen")
            let reopened = try CaptureStore(root: folder, repairArchiveOnOpen: false)
            try expect(try Data(contentsOf: reopened.managedURL(for: reopened.captures[0])!) == latest,
                "\(mode) cleanup survives restart with the committed current original intact")
            if mode != "unchanged" {
                try expect(try Data(contentsOf: obsolete) == externalBytes,
                    "\(mode) externally owned obsolete bytes remain preserved after restart")
            }
        }
    }

    private static func cancelledReplacementRetainsRecovery(_ root: URL) async throws {
        let source = root.appendingPathComponent("Cancelled replacement source.pdf")
        try pdf(source, tone: 0.2)
        let folder = root.appendingPathComponent("Cancelled replacement recovery")
        let store = try CaptureStore(root: folder)
        let capture = try await store.importFile(source, originalName: "Notebook.pdf",
            source: .init(url: "dabin-remarkable://fictional/cancelled-replacement"))
        let oldPath = capture.attachmentRelativePath
        let oldBytes = try Data(contentsOf: store.managedURL(for: capture)!)
        try pdf(source, tone: 0.8)
        let newBytes = try Data(contentsOf: source)
        store.failureInjector = { checkpoint in
            if checkpoint == .afterMove {
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
        }
        // Force compensation failure regardless of whether the detached worker
        // starts before or after its cancelled parent cancels the verifier.
        store.reMarkableCleanupVerifier = { _ in throw CancellationError() }
        let operation = Task { @MainActor in
            try await store.replaceReMarkablePDF(source, for: capture, title: "Cancelled update")
        }
        var cancelled = false
        do { try await operation.value }
        catch is CancellationError { cancelled = true }
        store.failureInjector = nil
        try expect(cancelled && operation.isCancelled && capture.attachmentRelativePath == oldPath,
            "Cancellation after moving the new PDF retains the old metadata pointer")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == oldBytes,
            "Failed cancellation cleanup leaves the committed original exact")
        let journals = folder.appendingPathComponent("ReMarkable/Replacements")
        let receipts = try FileManager.default.contentsOfDirectory(at: journals, includingPropertiesForKeys: nil)
        try expect(receipts.count == 1 && store.error?.contains("preserved for recovery") == true,
            "A failed compensation retains its recovery receipt instead of stranding uncommitted bytes")
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: receipts[0])) as! [String: Any]
        let uncommitted = folder.appendingPathComponent(payload["newPath"] as! String)
        try expect(try Data(contentsOf: uncommitted) == newBytes,
            "The retained receipt still owns the complete uncommitted new original")
        let reopened = try CaptureStore(root: folder, repairArchiveOnOpen: false)
        try expect(reopened.captures[0].attachmentRelativePath == oldPath
            && (try Data(contentsOf: reopened.managedURL(for: reopened.captures[0])!)) == oldBytes,
            "Restart keeps the old committed PDF after a cancelled replacement")
        try expect(!FileManager.default.fileExists(atPath: uncommitted.path)
            && (try FileManager.default.contentsOfDirectory(atPath: journals.path)).isEmpty,
            "Restart completes the retained rollback and retires only its owned bytes and receipt")
    }

    private static func obsoletePDFConflict(_ root: URL) async throws {
        let source = root.appendingPathComponent("ConflictSource.pdf")
        try pdf(source, tone: 0.2)
        let folder = root.appendingPathComponent("OutsideEditRecovery")
        let store = try CaptureStore(root: folder)
        let capture = try await store.importFile(source, originalName: "Notebook.pdf",
            source: .init(url: "dabin-remarkable://fictional/outside-edit"))
        let obsolete = store.managedURL(for: capture)!
        try pdf(source, tone: 0.8)
        let latest = try Data(contentsOf: source)
        store.failureInjector = { if $0 == .afterMetadataSave { throw CaptureStoreError.injectedInterruption } }
        do { try await store.replaceReMarkablePDF(source, for: capture, title: "Latest notebook") }
        catch CaptureStoreError.injectedInterruption { checks += 1 }
        store.failureInjector = nil
        try pdf(obsolete, tone: 0.5)
        let editedObsolete = try Data(contentsOf: obsolete)
        let reopened = try CaptureStore(root: folder)
        try expect(reopened.currentCapture(id: capture.id) != nil && reopened.error?.contains("preserved") == true,
            "An outside edit to an obsolete PDF warns without preventing the archive from opening")
        try expect(try Data(contentsOf: obsolete) == editedObsolete, "Recovery preserves externally edited obsolete bytes")
        try expect(try Data(contentsOf: reopened.managedURL(for: reopened.captures[0])!) == latest,
            "Recovery keeps the verified current PDF selected")
        try expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("ReMarkable/Replacements").path).isEmpty,
            "A safe obsolete-file conflict retires its journal")

        let corruptFolder = root.appendingPathComponent("CorruptLiveRecovery")
        let corruptStore = try CaptureStore(root: corruptFolder)
        let other = try await corruptStore.importFile(source, originalName: "Notebook.pdf",
            source: .init(url: "dabin-remarkable://fictional/corrupt-live"))
        try pdf(source, tone: 0.1)
        corruptStore.failureInjector = { if $0 == .afterMetadataSave { throw CaptureStoreError.injectedInterruption } }
        do { try await corruptStore.replaceReMarkablePDF(source, for: other, title: "Latest") }
        catch CaptureStoreError.injectedInterruption { checks += 1 }
        try pdf(corruptStore.managedURL(for: other)!, tone: 0.4)
        do {
            _ = try CaptureStore(root: corruptFolder)
            try expect(false, "A changed live PDF must not be silently accepted during interrupted-update recovery")
        } catch CaptureStoreError.importVerificationFailed { checks += 1 }
        try expect(try FileManager.default.contentsOfDirectory(atPath: corruptFolder.appendingPathComponent("ReMarkable/Replacements").path).count == 1,
            "A live-file integrity failure preserves its recovery journal")
    }

    private static func stagingCleanup(_ root: URL) throws {
        let archive = root.appendingPathComponent("StageCleanup")
        try OriginalFileStorage.ensurePrivateDirectory(archive)
        let active = try ReMarkableSyncStaging.makeWorkFolder(archiveRoot: archive)
        let parent = active.deletingLastPathComponent()
        let activePDF = active.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data("active fixture".utf8).write(to: activePDF)
        let abandoned = parent.appendingPathComponent(UUID().uuidString)
        try OriginalFileStorage.ensurePrivateDirectory(abandoned, withIntermediateDirectories: false)
        try Data("abandoned fixture".utf8).write(to: abandoned.appendingPathComponent(UUID().uuidString + ".pdf"))
        let unexpected = parent.appendingPathComponent(UUID().uuidString)
        try OriginalFileStorage.ensurePrivateDirectory(unexpected, withIntermediateDirectories: false)
        let unexpectedFile = unexpected.appendingPathComponent("Keep this.txt")
        try Data("user fixture".utf8).write(to: unexpectedFile)
        let outside = root.appendingPathComponent("OutsideStages")
        try OriginalFileStorage.ensurePrivateDirectory(outside)
        let outsideFile = outside.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data("outside fixture".utf8).write(to: outsideFile)
        let linked = parent.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        let unsafeChild = parent.appendingPathComponent(UUID().uuidString)
        try OriginalFileStorage.ensurePrivateDirectory(unsafeChild, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: unsafeChild.appendingPathComponent(UUID().uuidString + ".pdf"),
            withDestinationURL: outsideFile)
        try expect(try ReMarkableSyncStaging.pruneAbandoned(archiveRoot: archive) == 1,
            "Startup pruning removes only an abandoned owned renderer folder")
        try expect(!FileManager.default.fileExists(atPath: abandoned.path), "Abandoned render bytes are reclaimed")
        try expect(FileManager.default.fileExists(atPath: activePDF.path), "A second controller cannot prune an active worker")
        _ = try ReMarkableSyncStaging.pruneAbandoned(archiveRoot: archive.standardizedFileURL.resolvingSymlinksInPath())
        try expect(FileManager.default.fileExists(atPath: activePDF.path),
            "An active worker is protected through both /var and /private/var aliases")
        try expect(FileManager.default.fileExists(atPath: unexpectedFile.path), "Unknown children preserve the entire folder")
        try expect(FileManager.default.fileExists(atPath: outsideFile.path) && FileManager.default.fileExists(atPath: linked.path),
            "Cleanup never follows a symlinked work folder")
        try expect(FileManager.default.fileExists(atPath: unsafeChild.path), "A linked child prevents removal of its folder")
        ReMarkableSyncStaging.finish(active)
        try expect(!FileManager.default.fileExists(atPath: active.path), "Normal worker completion removes its owned output")
        for _ in 0..<(ReMarkableSyncStaging.maximumFoldersPerPass + 4) {
            try OriginalFileStorage.ensurePrivateDirectory(parent.appendingPathComponent(UUID().uuidString), withIntermediateDirectories: false)
        }
        try expect(try ReMarkableSyncStaging.pruneAbandoned(archiveRoot: archive) <= ReMarkableSyncStaging.maximumFoldersPerPass,
            "One cleanup pass has a fixed folder budget")
    }

    private static func backup(_ root: URL) async throws {
        let source = root.appendingPathComponent("BackupSource.pdf")
        try pdf(source, tone: 0.1)
        let store = try CaptureStore(root: root.appendingPathComponent("BackupArchive"))
        let capture = try await store.importFile(source, originalName: "Notebook.pdf",
            source: .init(url: "dabin-remarkable://fictional/backup"))
        try pdf(source, tone: 0.7)
        try await store.replaceReMarkablePDF(source, for: capture, title: "Current notebook")
        let expected = try Data(contentsOf: source)
        let backup = root.appendingPathComponent("Mirror.dabinbackup")
        try store.exportBackup(to: backup)
        let restored = try CaptureStore(root: root.appendingPathComponent("Restored"))
        _ = try restored.restoreBackup(from: backup)
        let restoredCapture = restored.captures[0]
        try expect(restoredCapture.id == capture.id && restoredCapture.sourceURL == capture.sourceURL,
            "Backup retains stable notebook identity")
        try expect(try Data(contentsOf: restored.managedURL(for: restoredCapture)!) == expected,
            "Backup restores the current versioned PDF")
    }

    private static func restoredTrashedNotebook(_ root: URL) async throws {
        let source = root.appendingPathComponent("Restored notebook library")
        try OriginalFileStorage.ensurePrivateDirectory(source)
        let pdfURL = source.appendingPathComponent("Proof.pdf")
        try pdf(pdfURL, tone: 0.2)
        let originalBytes = try Data(contentsOf: pdfURL)
        let store = try CaptureStore(root: root.appendingPathComponent("Original notebook archive"))
        let sync = ReMarkableSyncController(store: store)
        try sync.connect(folder: source)
        await sync.waitForSync()
        sync.disconnect()
        guard let notebook = store.captures.first else { throw CaptureStoreError.emptyInput }
        try store.moveToTrash(notebook)
        let backup = root.appendingPathComponent("Recently Deleted.dabinbackup")
        try store.exportBackup(to: backup)

        try pdf(pdfURL, tone: 0.8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: pdfURL.path)
        let newBytes = try Data(contentsOf: pdfURL)
        let restored = try CaptureStore(root: root.appendingPathComponent("Restored notebook archive"))
        _ = try restored.restoreBackup(from: backup)
        let reconnected = ReMarkableSyncController(store: restored)
        defer { reconnected.stop() }
        try reconnected.connect(folder: source)
        await reconnected.waitForSync()
        guard let removed = restored.trashedCaptures.first, let removedURL = restored.managedURL(for: removed)
        else { throw CaptureStoreError.emptyInput }
        try expect(restored.captures.isEmpty && removed.id == notebook.id,
            "Reconnecting after backup keeps the previously deleted notebook in Recently Deleted")
        try expect(try Data(contentsOf: removedURL) == originalBytes,
            "Sync keeps the trashed copy intact while its source changes")
        try restored.restoreFromTrash(removed)
        reconnected.syncNow()
        await reconnected.waitForSync()
        guard let active = restored.currentCapture(id: notebook.id), let activeURL = restored.managedURL(for: active)
        else { throw CaptureStoreError.emptyInput }
        try expect(try Data(contentsOf: activeURL) == newBytes,
            "The first sync after restoring the deleted notebook picks up edits made to its source")
    }
}
