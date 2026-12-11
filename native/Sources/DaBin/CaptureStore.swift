import Foundation
import Combine
import Darwin
import UniformTypeIdentifiers

/// Undo owns one exact reply, never a snapshot of the whole conversation.
/// Binding the receipt to its capture prevents restoring it into another card.
struct CaptureCommentRemovalReceipt: Equatable, Sendable {
    let captureID: UUID
    let entry: CaptureCommentEntry
}

@MainActor final class CaptureStore: ObservableObject {
    // Generous budgets cover legacy receipts and optional AI/voice metadata,
    // while rejecting oversized/sparse files before buffering during recovery.
    static let maximumImportJournalBytes = 16 * 1_024 * 1_024
    static let maximumRemovalJournalBytes = 64 * 1_024
    @Published private(set) var captures: [Capture] = [] {
        didSet {
            currentCaptureLookup = nil
            liveAttachmentIndex.invalidate()
            captureListRevision &+= 1
        }
    }
    // @Published notifies before replacing the array. A query made inside that
    // notification must not be reused after the new membership takes effect.
    private(set) var captureListRevision: UInt = 0 {
        didSet { cachedAIThread = nil }
    }
    private var cachedAIThread: (source: String, workspace: String, threadID: String, history: AIWorkThreadHistory)?
    private var currentCaptureLookup: [UUID: Capture]?
    private var importingAITurns = Set<UUID>()
    private var liveAttachmentIndex = CaptureAttachmentIndex()
    private var trashAttachmentIndex = CaptureAttachmentIndex()
    @Published private(set) var trashedCaptures: [Capture] = [] {
        didSet { trashAttachmentIndex.invalidate() }
    }
    @Published var error: String?
    let root: URL
    private var loadedWorkspace: WorkspaceStore?
    var workspace: WorkspaceStore {
        if let loadedWorkspace { return loadedWorkspace }
        let workspace = WorkspaceStore(root: root)
        loadedWorkspace = workspace
        return workspace
    }
    private let repository: CaptureRepository
    private let archive: DailyArchive
    private let projectArchive: ProjectFileArchive
    private var lastArchiveWarning: String?
    private var archiveFailures: [UUID: String] = [:]
    var failureInjector: ((ImportCheckpoint) throws -> Void)?
    /// Tests place an external edit precisely after hashing and before the
    /// main-actor cleanup continuation. Production uses the real verifier.
    var reMarkableCleanupVerifier: @Sendable (URL) throws -> OriginalFileStorage.VerifiedRevision? = {
        guard FileManager.default.fileExists(atPath: $0.path) else { return nil }
        return try OriginalFileStorage.verifyWithRevision($0)
    }
    var removalFailureInjector: ((RemovalCheckpoint) throws -> Void)?
    var backupFailureInjector: ((ArchiveRestoreCheckpoint) throws -> Void)?
    var managementFailureInjector: ((ManagementCheckpoint) throws -> Void)?
    /// A display signal, never filesystem authorization. Writer entry points
    /// still inspect the journal freshly; SwiftUI can read this without I/O.
    @Published private(set) var hasPendingManagementRecovery = false
    // A cleanup error can occur after atomic receipt retirement. Keep this
    // session's maintenance paused even when no live receipt remains on disk.
    private var requiresRestoreRecovery = false
    private var pendingRemovalIDs: Set<UUID> = []
    private var archiveRepairTask: Task<Void, Never>?
    private var archiveRepairGeneration: UInt = 0
    private var archiveRepairIDs: [UUID] = []
    private var pendingArchiveRepairIDs: Set<UUID> = []
    var pendingArchiveRepairCount: Int { pendingArchiveRepairIDs.count }

    init(root requestedRoot: URL? = nil, repairArchiveOnOpen: Bool = true) throws {
        let manager = FileManager.default
        let base = try requestedRoot ?? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true).appendingPathComponent("DaBin", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(base)
        self.root = base.standardizedFileURL.resolvingSymlinksInPath()
        for directory in ["Originals", "Staging", "Imports", "Deletions"] {
            let url = self.root.appendingPathComponent(directory, isDirectory: true)
            try OriginalFileStorage.ensurePrivateDirectory(url, withIntermediateDirectories: false)
        }
        self.repository = try CaptureRepository(root: self.root)
        self.archive = DailyArchive(root: self.root)
        self.projectArchive = ProjectFileArchive(root: self.root)
        // Recover the shared workspace before any model, maintenance writer,
        // or subsequently constructed WorkspaceStore can observe half a change.
        if try ManagementTransaction.hasPending(in: self.root) {
            try ManagementTransaction.recover(in: self.root, existing: repository.load(),
                                              validate: repository.validateSnapshots)
        }
        try refresh()
        try recoverPendingRemovals()
        let recoveredNewImports = try recoverInterruptedImports()
        try recoverReMarkableReplacements()
        // Only recovered imports append new models to the already ordered feed.
        // A clean launch can keep its validated records without decoding them again.
        if recoveredNewImports {
            try refresh()
        } else {
            try requireManagementReady()
        }
        recoverInterruptedVoiceTranscriptions()
        if repairArchiveOnOpen {
            synchronizeArchive(captures + trashedCaptures)
        } else {
            let records = captures + trashedCaptures
            archiveRepairIDs = Array(Self.groupedStartupArchiveRepairIDs(records).reversed())
            pendingArchiveRepairIDs = Set(archiveRepairIDs)
        }
    }

    /// No speech worker survives a new archive owner. Normalize only at launch,
    /// never during a live refresh/organization transaction. Originals and any
    /// earlier completed transcript remain intact and available for retry.
    private func recoverInterruptedVoiceTranscriptions() {
        var changed: [Capture] = []
        for capture in captures + trashedCaptures {
            guard var voice = capture.voiceMetadata, voice.transcriptState == .transcribing else { continue }
            voice.transcriptState = voice.transcript.isEmpty ? .notTranscribed : .ready
            voice.transcriptionError = "Transcription was interrupted. Your recording is saved; you can transcribe it again."
            capture.setVoiceMetadata(voice)
            changed.append(capture)
        }
        guard !changed.isEmpty else { return }
        do { try repository.save(changed) }
        catch { self.error = "Your recordings are kept. The interrupted transcription status could not be saved: \(error.localizedDescription)" }
    }

    /// Startup resolves a small queued batch repeatedly. Cache only the current
    /// live models and discard the map whenever array membership changes, so a
    /// removed or restored record is never resolved through a launch snapshot.
    func currentCapture(id: UUID) -> Capture? {
        if currentCaptureLookup == nil {
            currentCaptureLookup = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0) })
        }
        return currentCaptureLookup?[id]
    }

    /// Keep one reader snapshot across card changes. Imports, removals and edits
    /// to AI context invalidate both its turn index and its related threads.
    func aiWorkThreadHistory(for work: AIWorkMetadata) -> AIWorkThreadHistory {
        if let cachedAIThread, cachedAIThread.source == work.source,
           cachedAIThread.workspace == work.workspace, cachedAIThread.threadID == work.threadID {
            return cachedAIThread.history
        }
        let history = AIWorkThreadHistory(anchor: work, captures: captures)
        cachedAIThread = (work.source, work.workspace, work.threadID, history)
        return history
    }

    /// Reuse a batch lookup when available. Ordinary one-item arrivals retain
    /// the cheap existing scan instead of rebuilding a whole map after every
    /// insertion. Identity, not merely UUID equality, admits service results.
    func containsCurrentCapture(_ capture: Capture) -> Bool {
        if let currentCaptureLookup { return currentCaptureLookup[capture.id] === capture }
        return captures.contains { $0 === capture }
    }

    private struct StartupRepairScope: Hashable {
        let project: String?
        let day: String
    }

    /// Reorder maintenance IDs once, without retaining models or filesystem
    /// trust. Consecutive IDs share the exact scope used by the existing export
    /// writer, so a small slice usually generates one day document instead of
    /// several. This is a scheduling hint: each slice still resolves live data.
    static func groupedStartupArchiveRepairIDs(_ records: [Capture]) -> [UUID] {
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var ordered: [UUID] = []
        ordered.reserveCapacity(records.count)
        // Parents run first because synchronizing one also repairs its children
        // and discharges their old-scope obligations before advancing receipts.
        // A successfully repaired child is later skipped by the pending-ID set.
        for attachments in [false, true] {
            var scopes: [StartupRepairScope] = []
            var grouped: [StartupRepairScope: [UUID]] = [:]
            for record in records {
                let parent = record.parentTaskID.flatMap { byID[$0] }
                guard (parent != nil) == attachments else { continue }
                let project: String?
                if let parent { project = parent.projectName }
                else { project = record.projectName }
                let scope = StartupRepairScope(project: project, day: record.captureDay)
                if grouped[scope] == nil { scopes.append(scope) }
                grouped[scope, default: []].append(record.id)
            }
            for scope in scopes { ordered.append(contentsOf: grouped[scope] ?? []) }
        }
        return ordered
    }

    /// Metadata and original files are ready before this maintenance begins.
    /// Each short slice uses the current record so UI edits, trash, and deletion
    /// cannot be overwritten by a stale launch snapshot.
    func startArchiveRepair() {
        guard archiveRepairTask == nil, !pendingArchiveRepairIDs.isEmpty, managementReadyForMaintenance() else { return }
        archiveRepairGeneration &+= 1
        let generation = archiveRepairGeneration
        archiveRepairTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Let the first window present, then leave time for interaction
                // between bounded slices instead of blocking on the archive.
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { break }
                guard !Task.isCancelled, let self, self.archiveRepairGeneration == generation else { break }
                guard self.repairNextArchiveBatch() else { break }
            }
            guard let self, self.archiveRepairGeneration == generation else { return }
            self.archiveRepairTask = nil
        }
    }

    func cancelArchiveRepair() {
        archiveRepairGeneration &+= 1
        archiveRepairTask?.cancel()
        archiveRepairTask = nil
    }

    /// Tests and explicit maintenance can wait without blocking the main actor.
    func waitForArchiveRepair() async { await archiveRepairTask?.value }

    /// One synchronous slice coalesces project/day exports through the existing
    /// repair transaction. Keep the bound small: a record may include children,
    /// verified original relocation, and both its former and current day files.
    /// Internal visibility permits deterministic slice checks without timers.
    func repairNextArchiveBatch(maximumRecords: Int = 4) -> Bool {
        guard managementReadyForMaintenance() else { return false }
        let limit = min(4, max(1, maximumRecords))
        var records: [Capture] = []
        records.reserveCapacity(limit)
        while records.count < limit, let id = archiveRepairIDs.popLast() {
            guard pendingArchiveRepairIDs.remove(id) != nil else { continue }
            guard !pendingRemovalIDs.contains(id),
                  let capture = currentCapture(id: id) ?? trashedCaptures.first(where: { $0.id == id }) else { continue }
            records.append(capture)
        }
        guard !records.isEmpty else { return false }
        // No actor suspension between live-record selection and synchronization.
        // This retains all fresh path checks, move journals, outside-edit guards,
        // and the rule that receipts advance only after affected exports succeed.
        synchronizeArchive(records)
        return true
    }

    func capture(text: String, at: Date = Date(), timeZone: TimeZone = .current,
                 source: CaptureSource = .unknown,
                 receipt: CaptureReceiptContext = .manual, projectName: String? = nil,
                 parentTask: Capture? = nil,
                 commitGuard: () -> Bool = { true }) throws -> [Capture] {
        try validateAttachmentDestination(parentTask)
        let effectiveProject: String?
        if let parentTask { effectiveProject = normalizedProjectName(parentTask.projectName) }
        else { effectiveProject = normalizedProjectName(projectName) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureStoreError.emptyInput }
        let nonemptyLines = text.components(separatedBy: .newlines).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let originals = nonemptyLines.count > 1 && nonemptyLines.allSatisfy({ CaptureClassifier.textKind($0) == .link })
            ? nonemptyLines : [text]
        let newCaptures = originals.map { original -> Capture in
            let value = original.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = CaptureClassifier.textKind(original)
            let title = kind == .link ? (URL(string: value)?.host ?? value) : String(value.prefix(100))
            let capture = Capture(capturedAt: at, timeZone: timeZone, kind: kind,
                                  originalURL: kind == .link ? value : nil, originalText: original, title: title,
                                  sourceFilePath: source.filePath, sourceURL: source.url, receipt: receipt,
                                  parentTaskID: parentTask?.id)
            capture.projectName = effectiveProject
            // Plain text is already its own preview. Commit that state with
            // the original instead of making the preview service save twice.
            if kind == .text { capture.previewState = "ready" }
            return capture
        }
        // URL-only multiline pastes commit as one transaction. Mixed prose remains one exact text original.
        guard commitGuard() else { throw CaptureStoreError.captureCancelled }
        try validateAttachmentDestination(parentTask)
        try failureInjector?(.beforeMetadataSave)
        try repository.save(newCaptures)
        insertCommittedCaptures(newCaptures)
        synchronizeArchive(newCaptures)
        return newCaptures
    }

    /// Advance one imported notebook using a fresh owned PDF and an atomic
    /// metadata pointer change. A crash leaves either the old or new complete
    /// file reachable; startup retires the other file through a bounded journal.
    func replaceReMarkablePDF(_ source: URL, for capture: Capture, title: String,
                              commitGuard: @escaping () -> Bool = { true }) async throws {
        try recoverReMarkableReplacements()
        try requireCurrent(capture)
        guard capture.sourceURL?.hasPrefix("dabin-remarkable://") == true,
              capture.kind == .pdf, let oldFilename = capture.originalFilename,
              oldFilename.lowercased().hasSuffix(".pdf"),
              let oldPath = capture.attachmentRelativePath,
              let oldURL = managedURL(for: capture) else { throw CaptureStoreError.invalidManagedPath }
        try OriginalFileStorage.validateRegularFile(source)
        let sizeLimit = 128 * 1_024 * 1_024
        guard (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= sizeLimit,
              (try oldURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= sizeLimit else {
            throw CaptureStoreError.invalidOriginal("This notebook exceeds the 128 MiB mirror limit.")
        }
        let oldVerificationTask = Task.detached(priority: .utility) { try OriginalFileStorage.verify(oldURL) }
        let oldVerification = try await withTaskCancellationHandler(
            operation: { try await oldVerificationTask.value }, onCancel: { oldVerificationTask.cancel() })
        guard commitGuard(), !Task.isCancelled else { throw CaptureStoreError.captureCancelled }
        try requireCurrent(capture)
        guard capture.attachmentRelativePath == oldPath else { throw CaptureStoreError.captureCancelled }
        let token = UUID()
        let filename = "Notebook-\(token.uuidString).pdf"
        let newPath = try ProjectFileArchive.originalRelativePath(id: capture.id, project: capture.projectName,
            day: capture.captureDay, kind: capture.kind, filename: filename)
        let stagingPath = "Staging/\(token.uuidString)/Notebook.pdf"
        let staging = try safeURL(stagingPath)
        let destination = try safeURL(newPath)
        let journalFolder = root.appendingPathComponent("ReMarkable/Replacements", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(journalFolder)
        let journalURL = journalFolder.appendingPathComponent(token.uuidString + ".json")
        var journal = ReMarkableReplacementReceipt(id: token, captureID: capture.id,
            capturedAt: capture.capturedAt, captureDay: capture.captureDay, utcOffset: capture.captureUTCOffsetSeconds,
            oldPath: oldPath, oldFilename: oldFilename, newPath: newPath, newFilename: filename,
            stagingPath: stagingPath, oldSHA256: oldVerification.sha256)
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
        var rollbackModel: (() -> Void)?
        var committed = false
        do {
            try OriginalFileStorage.ensurePrivateDirectory(staging.deletingLastPathComponent(), withIntermediateDirectories: false)
            try failureInjector?(.beforeCopy)
            let copyTask = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                try FileManager.default.copyItem(at: source, to: staging)
                try Task.checkCancellation()
                return try OriginalFileStorage.verify(staging)
            }
            let verification = try await withTaskCancellationHandler(
                operation: { try await copyTask.value }, onCancel: { copyTask.cancel() })
            journal.newSHA256 = verification.sha256
            try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
            try failureInjector?(.afterCopy)
            guard commitGuard() else { throw CaptureStoreError.captureCancelled }
            try requireCurrent(capture)
            // A project move while copying invalidates the prepared destination.
            guard capture.attachmentRelativePath == oldPath else { throw CaptureStoreError.captureCancelled }
            try archive.ensureDirectory((newPath as NSString).deletingLastPathComponent)
            try FileManager.default.moveItem(at: staging, to: destination)
            try failureInjector?(.afterMove)
            let previous = (capture.attachmentRelativePath!, oldFilename, capture.byteCount,
            capture.title, capture.previewState, capture.previewError, capture.thumbnailRelativePath,
            capture.previewDescription, capture.indexedText, capture.contentIndexState,
            capture.contentIndexError, capture.contentIndexVersion, capture.contentIndexCanRetry, capture.updatedAt)
            rollbackModel = {
                capture.setReMarkableOriginal(path: previous.0, filename: previous.1, byteCount: previous.2)
                capture.title = previous.3; capture.previewState = previous.4; capture.previewError = previous.5
                capture.thumbnailRelativePath = previous.6; capture.previewDescription = previous.7
                capture.indexedText = previous.8; capture.contentIndexState = previous.9
                capture.contentIndexError = previous.10; capture.contentIndexVersion = previous.11
                capture.contentIndexCanRetry = previous.12; capture.updatedAt = previous.13
            }
            capture.setReMarkableOriginal(path: newPath, filename: filename, byteCount: verification.byteCount)
            if !capture.hasCustomTitle { capture.title = String(title.prefix(2_000)) }
            capture.previewState = "idle"; capture.previewError = nil
            capture.thumbnailRelativePath = nil; capture.previewDescription = ""
            capture.indexedText = ""; capture.contentIndexState = "idle"
            capture.contentIndexError = nil; capture.contentIndexVersion = 0; capture.contentIndexCanRetry = false
            capture.updatedAt = Date()
            try failureInjector?(.beforeMetadataSave)
            try requireManagementReady()
            try repository.save([capture])
            committed = true
            try failureInjector?(.afterMetadataSave)
            try await finishReMarkableReplacementOffMain(journal, committed: true)
            try FileManager.default.removeItem(at: journalURL)
            synchronizeLiveReMarkableCapture(id: capture.id)
            objectWillChange.send()
        } catch {
            if !committed { rollbackModel?() }
            if case CaptureStoreError.injectedInterruption = error { throw error }
            if committed {
                if case CaptureStoreError.importVerificationFailed = error {
                    // Match interrupted-replacement recovery: the new original
                    // is committed, while changed obsolete bytes are user work.
                    // Retire the receipt so reopening cannot delete those bytes.
                    do {
                        try FileManager.default.removeItem(at: journalURL)
                        self.error = "An earlier notebook PDF changed outside DaBin and was preserved in its folder."
                    } catch {
                        self.error = "The notebook is updated. Temporary file cleanup will be retried on launch."
                    }
                } else {
                    self.error = "The notebook is updated. Temporary file cleanup will be retried on launch."
                }
                synchronizeLiveReMarkableCapture(id: capture.id); objectWillChange.send()
            } else {
                do {
                    try await finishReMarkableReplacementOffMain(journal, committed: false)
                    try FileManager.default.removeItem(at: journalURL)
                } catch {
                    self.error = "An interrupted notebook update was preserved for recovery when DaBin opens."
                }
                throw error
            }
        }
    }

    private func recoverReMarkableReplacements() throws {
        let folder = root.appendingPathComponent("ReMarkable/Replacements", isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try OriginalFileStorage.ensurePrivateDirectory(folder)
        let journals = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        guard !journals.isEmpty else { return }
        let snapshots = try repository.load()
        let records = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
        for url in journals {
            try OriginalFileStorage.validateRegularFile(url)
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 16_384 else {
                throw CaptureStoreError.invalidManagedPath
            }
            let receipt = try JSONDecoder().decode(ReMarkableReplacementReceipt.self, from: LocalMetadataReader.read(url, maximumBytes: 16_384))
            guard url.lastPathComponent == receipt.id.uuidString + ".json",
                  receipt.stagingPath == "Staging/\(receipt.id.uuidString)/Notebook.pdf",
                  receipt.newFilename == "Notebook-\(receipt.id.uuidString).pdf",
                  ProjectFileArchive.ownsOriginal(receipt.newPath, id: receipt.captureID, day: receipt.captureDay,
                    kind: .pdf, filename: receipt.newFilename),
                  isOwnedOriginalPath(receipt.oldPath, id: receipt.captureID, capturedAt: receipt.capturedAt,
                    captureDay: receipt.captureDay, utcOffset: receipt.utcOffset,
                    filename: receipt.oldFilename, kind: .pdf) else {
                throw CaptureStoreError.invalidManagedPath
            }
            guard let record = records[receipt.captureID] else {
                // Permanent removal owns the live original's deletion. Retire
                // any obsolete pre-update copy without resurrecting its card.
                do { try finishReMarkableReplacement(receipt, committed: true) }
                catch CaptureStoreError.importVerificationFailed {
                    self.error = "An earlier notebook PDF changed outside DaBin and was preserved in its folder."
                }
                do { try finishReMarkableReplacement(receipt, committed: false) }
                catch CaptureStoreError.importVerificationFailed {
                    self.error = "An earlier notebook PDF changed outside DaBin and was preserved in its folder."
                }
                try FileManager.default.removeItem(at: url)
                continue
            }
            guard record.sourceURL?.hasPrefix("dabin-remarkable://") == true else { throw CaptureStoreError.invalidManagedPath }
            let committed = record.originalFilename == receipt.newFilename
            guard committed || record.originalFilename == receipt.oldFilename else { throw CaptureStoreError.invalidManagedPath }
            if committed {
                guard let currentPath = record.attachmentRelativePath,
                      isOwnedOriginalPath(currentPath, id: record.id, capturedAt: record.capturedAt,
                        captureDay: record.captureDay, utcOffset: record.captureUTCOffsetSeconds,
                        filename: receipt.newFilename, kind: .pdf), let expected = receipt.newSHA256,
                      try OriginalFileStorage.verify(safeURL(currentPath)).sha256 == expected else {
                    throw CaptureStoreError.importVerificationFailed
                }
            }
            do { try finishReMarkableReplacement(receipt, committed: committed) }
            catch CaptureStoreError.importVerificationFailed where committed {
                // The live PDF was verified above. An obsolete file edited by
                // another app is user work: keep it, retire only its receipt,
                // and let the remaining archive open normally.
                self.error = "An earlier notebook PDF changed outside DaBin and was preserved in its folder."
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func synchronizeLiveReMarkableCapture(id: UUID) {
        // File verification suspends after commit. Resolve the current model
        // so concurrent trash/project management never receives a stale object.
        if let live = currentCapture(id: id) ?? trashedCaptures.first(where: { $0.id == id }) {
            synchronizeArchive([live])
        }
    }

    private enum ReMarkableCleanupVerification: Sendable {
        case absent
        case file(OriginalFileStorage.VerifiedRevision)
    }

    private func finishReMarkableReplacementOffMain(_ receipt: ReMarkableReplacementReceipt, committed: Bool) async throws {
        let obsolete = try safeURL(committed ? receipt.oldPath : receipt.newPath)
        let verifier = reMarkableCleanupVerifier
        let task = Task.detached(priority: .utility) { () throws -> ReMarkableCleanupVerification in
            if let verified = try verifier(obsolete) { return .file(verified) }
            return .absent
        }
        let verification = try await withTaskCancellationHandler(
            operation: { try await task.value }, onCancel: { task.cancel() })
        try finishReMarkableReplacement(receipt, committed: committed, verifiedObsolete: verification)
    }

    private func finishReMarkableReplacement(_ receipt: ReMarkableReplacementReceipt, committed: Bool,
                                             verifiedObsolete: ReMarkableCleanupVerification? = nil) throws {
        let obsoletePath = committed ? receipt.oldPath : receipt.newPath
        let obsolete = try safeURL(obsoletePath)
        if FileManager.default.fileExists(atPath: obsolete.path) {
            let expected = committed ? receipt.oldSHA256 : receipt.newSHA256
            let verified: OriginalFileStorage.VerifiedRevision
            if let verifiedObsolete {
                switch verifiedObsolete {
                case .file(let value): verified = value
                case .absent: throw CaptureStoreError.importVerificationFailed
                }
            } else {
                verified = try OriginalFileStorage.verifyWithRevision(obsolete)
            }
            guard let expected, verified.verification.sha256 == expected,
                  try OriginalFileStorage.revisionIfPresent(obsolete) == verified.revision else {
                throw CaptureStoreError.importVerificationFailed
            }
            // Re-resolve after hashing and require the same inode AND stamps;
            // a late replacement or in-place edit belongs to its new writer.
            let checked = try safeURL(obsoletePath)
            guard try OriginalFileStorage.revisionIfPresent(checked) == verified.revision else {
                throw CaptureStoreError.importVerificationFailed
            }
            try FileManager.default.removeItem(at: checked)
        }
        let staging = try safeURL(receipt.stagingPath)
        if FileManager.default.fileExists(atPath: staging.path) {
            try OriginalFileStorage.validateRegularFile(staging)
            try FileManager.default.removeItem(at: staging)
        }
        let directory = staging.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: directory.path),
           try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty {
            try FileManager.default.removeItem(at: directory)
        }
    }

    /// Recording date belongs to the start of the meeting, even when saving or
    /// transcription finishes after midnight. The audio and initial metadata
    /// share the normal journalled import transaction.
    func importVoiceCaption(_ source: URL, metadata: VoiceCaptionMetadata, title: String,
                            at: Date, timeZone: TimeZone, projectName: String?,
                            parentTask: Capture? = nil) async throws -> Capture {
        guard metadata.isValid else { throw CaptureStoreError.invalidOriginal("The voice caption metadata is invalid.") }
        if let existing = (captures + trashedCaptures).first(where: {
            $0.voiceMetadata?.recordingID == metadata.recordingID
        }) {
            guard existing.capturedAt == at, existing.voiceMetadata?.duration == metadata.duration else {
                throw CaptureStoreError.invalidOriginal("A different voice caption already owns this recording receipt.")
            }
            return existing
        }
        try OriginalFileStorage.validateRegularFile(source)
        return try await importOriginal(filename: "Voice recording.m4a", contentType: .mpeg4Audio,
            at: at, timeZone: timeZone, source: .unknown, receipt: .manual,
            projectName: projectName, parentTask: parentTask, voiceMetadata: metadata,
            voiceTitle: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)),
            commitGuard: { true }) { destination in
                try FileManager.default.copyItem(at: source, to: destination)
            }
    }

    func updateVoiceMetadata(_ metadata: VoiceCaptionMetadata, for capture: Capture) throws {
        try requireCurrent(capture)
        guard let original = capture.voiceMetadata, metadata.isValid,
              metadata.recordingID == original.recordingID, metadata.duration == original.duration,
              metadata.sources == original.sources else {
            throw CaptureStoreError.invalidOriginal("The voice caption could not be updated.")
        }
        let old = (capture.voiceMetadata, capture.indexedText, capture.updatedAt, capture.title)
        var metadata = metadata
        if !capture.hasCustomTitle, !capture.isTask, let heading = metadata.meeting?.recap?.headline,
           heading != original.meeting?.recap?.headline,
           original.meeting?.allowsAutomaticTitle == true || Self.hasDefaultRecordingTitle(capture) {
            capture.title = heading
            metadata.meeting?.allowsAutomaticTitle = true
        }
        capture.setVoiceMetadata(metadata)
        capture.indexedText = metadata.searchIndexText
        capture.updatedAt = Date()
        do {
            try failureInjector?(.beforeMetadataSave)
            try persist(capture)
            objectWillChange.send()
        } catch {
            capture.setVoiceMetadata(old.0)
            capture.indexedText = old.1
            capture.updatedAt = old.2
            capture.title = old.3
            throw error
        }
    }

    /// Recognize older timestamp titles exactly so authored meeting names survive an upgrade.
    private static func hasDefaultRecordingTitle(_ capture: Capture) -> Bool {
        guard capture.voiceMetadata?.meeting?.allowsAutomaticTitle == nil else { return false }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = TimeZone(identifier: capture.captureTimeZoneID) ?? .current
        let stamp = formatter.string(from: capture.capturedAt)
        return capture.title == "Meeting · " + stamp || capture.title == "Voice caption · " + stamp
    }

    func importFile(_ source: URL, at: Date = Date(), timeZone: TimeZone = .current,
                    originalName: String? = nil, source provenance: CaptureSource? = nil,
                    receipt: CaptureReceiptContext = .manual, projectName: String? = nil,
                    parentTask: Capture? = nil,
                    commitGuard: @escaping () -> Bool = { true }) async throws -> Capture {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        // Scope failure alone does not mean unreadable; resources already in the container need no grant.
        try OriginalFileStorage.validateRegularFile(source)
        let filename = originalName ?? source.lastPathComponent
        let type = (try? source.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: source.pathExtension)
        let origin = provenance ?? CaptureSource(filePath: source.standardizedFileURL.path)
        return try await importOriginal(filename: filename, contentType: type, at: at, timeZone: timeZone,
                                        source: origin, receipt: receipt, projectName: projectName,
                                        parentTask: parentTask, commitGuard: commitGuard) { destination in
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    /// A watched export commits with the same identity after a restart. Its source
    /// reader pins the selected directory and verifies the file bytes before commit.
    func importWatchedExport(_ file: URL, id: UUID, verification: OriginalVerification, project: String?,
                             receipt: CaptureReceiptContext,
                             commitGuard: @escaping () -> Bool,
                             copy: @escaping @Sendable (URL) throws -> Void) async throws -> Capture {
        let type = UTType(filenameExtension: file.pathExtension)
        return try await importOriginal(filename: file.lastPathComponent, contentType: type, at: Date(), timeZone: .current,
                                        source: CaptureSource(filePath: file.path), receipt: receipt, projectName: project,
                                        parentTask: nil, stableImportID: id, expectedBytes: verification,
                                        commitGuard: commitGuard, copy: copy)
    }

    /// Authored notes remain one exact text original even when every line is a URL.
    func createNote(text: String, at: Date = Date(), projectName: String? = nil) throws -> Capture {
        try requireManagementReady()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureStoreError.emptyInput }
        let note = Capture(capturedAt: at, kind: .text, originalText: text, title: String(trimmed.prefix(100)))
        note.projectName = normalizedProjectName(projectName)
        note.previewState = "ready"
        try failureInjector?(.beforeMetadataSave)
        try persist(note)
        captures.append(note)
        captures.sort { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
        return note
    }

    func createTask(text: String, reminderAt: Date? = nil, reminderTimeZoneID: String? = nil,
                    at: Date = Date(), timeZone: TimeZone = .current, planning: TaskPlanning? = nil,
                    projectName: String? = nil) throws -> Capture {
        try requireManagementReady()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureStoreError.emptyInput }
        if let reminderAt, reminderAt <= Date() { throw CaptureStoreError.reminderNotFuture }
        guard planning?.isValid ?? true else { throw CaptureStoreError.invalidOriginal("Check the task dates, estimate, and checklist before saving.") }
        let task = Capture(capturedAt: at, timeZone: timeZone, kind: .task,
                           originalText: trimmed, title: String(trimmed.prefix(100)))
        task.reminderAt = reminderAt
        task.reminderTimeZoneID = reminderAt == nil ? nil : (reminderTimeZoneID ?? timeZone.identifier)
        task.reminderRevision = reminderAt == nil ? 0 : 1
        task.notificationState = reminderAt == nil ? "none" : "pending"
        task.projectName = normalizedProjectName(projectName)
        task.previewState = "ready"
        if let planning { task.setTaskPlanning(TaskPlanningPolicy.normalizingRecurrence(planning, for: task)) }
        // The task and desired reminder are committed together before becoming visible.
        try failureInjector?(.beforeMetadataSave)
        try persist(task)
        captures.append(task)
        captures.sort { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
        return task
    }

    /// Publish the whole reviewed selection after its single durable metadata save.
    func insertReviewedTasks(_ tasks: [Capture]) throws {
        guard !tasks.isEmpty else { return }
        try requireManagementReady()
        try failureInjector?(.beforeMetadataSave)
        try repository.save(tasks)
        insertCommittedCaptures(tasks)
        synchronizeArchive(tasks)
    }

    /// Converts in place. Content type and receipt identity stay immutable, so
    /// previews, originals, clipboard copies and reminders retain their meaning.
    func convertToTask(_ capture: Capture) throws {
        try requireCurrent(capture)
        guard !capture.isTask else { return }
        let previous = (capture.convertedToTask, capture.isCompleted, capture.updatedAt, capture.parentTaskID)
        // Promoting an attached item makes it independently actionable; nesting tasks is not supported.
        setAttachmentParent(of: capture, to: nil)
        capture.setConvertedToTask(true)
        capture.isCompleted = false
        capture.updatedAt = Date()
        do {
            try failureInjector?(.beforeMetadataSave)
            try persist(capture)
            objectWillChange.send()
        } catch {
            capture.setConvertedToTask(previous.0)
            capture.isCompleted = previous.1
            capture.updatedAt = previous.2
            setAttachmentParent(of: capture, to: previous.3)
            throw error
        }
    }

    @discardableResult
    func setTaskCompleted(_ capture: Capture, completed: Bool, at now: Date = Date()) throws -> Capture? {
        guard capture.isTask, capture.isCompleted != completed else { return nil }
        try requireCurrent(capture)
        try requireReminderRevisionAdvance(capture)
        let old = (capture.isCompleted, capture.reminderRevision, capture.notificationState, capture.updatedAt, capture.taskPlanning)
        let successor = completed ? TaskPlanningPolicy.recurrenceSuccessor(for: capture, at: now) : nil
        var planning = capture.taskPlanning ?? TaskPlanning()
        planning.completedAt = completed ? now : nil
        if completed { planning.focusSession = planning.focusSession?.paused(at: now) }
        if let successor { planning.nextOccurrenceID = successor.id }
        capture.setTaskPlanning(planning)
        capture.isCompleted = completed
        // Invalidate an in-flight schedule even when its reminder date is unchanged.
        capture.reminderRevision += 1
        capture.notificationState = completed ? "completed" : (capture.reminderAt == nil ? "none" : "pending")
        capture.updatedAt = now
        do {
            try failureInjector?(.beforeMetadataSave)
            let changed = [capture] + (successor.map { [$0] } ?? [])
            // Completion and its next occurrence are one transaction. A failed
            // write can never leave a completed routine without its next task.
            try repository.save(changed)
            if let successor {
                captures.append(successor)
                captures.sort { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
            }
            synchronizeArchive(changed)
            objectWillChange.send()
            return successor
        }
        catch {
            capture.isCompleted = old.0; capture.reminderRevision = old.1
            capture.notificationState = old.2; capture.updatedAt = old.3
            capture.setTaskPlanning(old.4)
            throw error
        }
    }

    /// Change the work plan without changing receipt dates, originals, or reminders.
    func setTaskPlanning(_ capture: Capture, planning: TaskPlanning) throws {
        try requireCurrent(capture)
        guard capture.isTask, planning.isValid else {
            throw CaptureStoreError.invalidOriginal("Check the task dates, estimate, and checklist before saving.")
        }
        let value = TaskPlanningPolicy.editedPlanning(planning, for: capture)
        guard capture.taskPlanning != value else { return }
        let old = (capture.taskPlanning, capture.updatedAt)
        capture.setTaskPlanning(value)
        capture.updatedAt = Date()
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch { capture.setTaskPlanning(old.0); capture.updatedAt = old.1; throw error }
    }

    func planTask(_ capture: Capture, on day: String?, time: String? = nil) throws {
        var planning = capture.taskPlanning ?? TaskPlanning()
        planning.plannedDay = day
        planning.plannedTime = day == nil ? nil : time
        planning.order = nil
        try setTaskPlanning(capture, planning: planning)
    }

    /// Timer mutations are independent transactions and never touch reminders.
    func setTaskFocus(_ capture: Capture, session: TaskFocusSession?, durationMinutes: Int? = nil) throws {
        try requireCurrent(capture)
        var planning = capture.taskPlanning ?? TaskPlanning()
        if let durationMinutes { planning.effortMinutes = durationMinutes }
        planning.focusSession = session
        guard capture.isTask, planning.isValid,
              !capture.isCompleted || session?.isRunning != true else {
            throw CaptureStoreError.invalidOriginal("Choose a duration from 1 minute to 168 hours for an open task.")
        }
        guard planning != capture.taskPlanning else { return }
        let old = (capture.taskPlanning, capture.updatedAt)
        capture.setTaskPlanning(planning); capture.updatedAt = Date()
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch { capture.setTaskPlanning(old.0); capture.updatedAt = old.1; throw error }
    }

    /// Only reverses the promotion flag and its former attachment relationship.
    /// Later annotations, project choices and provenance remain untouched.
    func undoTaskConversion(_ capture: Capture, previousParentID: UUID?) throws {
        try requireCurrent(capture)
        guard capture.convertedToTask, capture.kind != .task, !capture.isCompleted,
              (capture.taskPlanning == nil || capture.taskPlanning == TaskPlanning()), attachments(for: capture).isEmpty else {
            throw CaptureStoreError.invalidOriginal("This task has new planning or attachments. Keep it as a task to preserve that work.")
        }
        if let id = previousParentID {
            guard captures.contains(where: { $0.id == id && $0.isTask }) else {
                throw CaptureStoreError.invalidOriginal("The original parent task is unavailable.")
            }
        }
        let old = (capture.updatedAt, capture.parentTaskID, capture.taskPlanning)
        capture.setConvertedToTask(false); setAttachmentParent(of: capture, to: previousParentID); capture.setTaskPlanning(nil); capture.updatedAt = Date()
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch { capture.setConvertedToTask(true); setAttachmentParent(of: capture, to: old.1); capture.setTaskPlanning(old.2); capture.updatedAt = old.0; throw error }
    }

    /// A project-filtered reorder preserves the positions of other projects.
    func reorderTasks(_ tasks: [Capture], on day: String) throws {
        guard TaskPlanningPolicy.date(for: day) != nil,
              Set(tasks.map(\.id)).count == tasks.count else {
            throw CaptureStoreError.invalidOriginal("The task order could not be saved.")
        }
        for task in tasks {
            try requireCurrent(task)
            guard TaskPlanningPolicy.isPlanned(task, for: day) else {
                throw CaptureStoreError.invalidOriginal("Only open tasks planned for this day can be reordered.")
            }
        }
        guard !tasks.isEmpty else { return }
        let ids = Set(tasks.map(\.id))
        var ordered = tasks.makeIterator()
        let all = TaskPlanningPolicy.sorted(captures.filter { TaskPlanningPolicy.isPlanned($0, for: day) })
            .map { ids.contains($0.id) ? ordered.next()! : $0 }
        let previous = all.map { ($0, $0.taskPlanning, $0.updatedAt) }
        for (index, task) in all.enumerated() {
            var planning = task.taskPlanning ?? TaskPlanning()
            planning.order = index
            task.setTaskPlanning(planning)
            task.updatedAt = Date()
        }
        do {
            try failureInjector?(.beforeMetadataSave)
            try repository.save(all)
            synchronizeArchive(all)
            objectWillChange.send()
        } catch {
            for (task, planning, updatedAt) in previous { task.setTaskPlanning(planning); task.updatedAt = updatedAt }
            throw error
        }
    }

    func setMinimized(_ capture: Capture, minimized: Bool) throws {
        try requireCurrent(capture)
        guard capture.isMinimized != minimized else { return }
        let previous = (capture.isMinimized, capture.updatedAt)
        capture.isMinimized = minimized
        capture.updatedAt = Date()
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch {
            capture.isMinimized = previous.0
            capture.updatedAt = previous.1
            throw error
        }
    }

    func setOrganization(_ capture: Capture, pinned: Bool, projectName: String?) throws {
        try requireCurrent(capture)
        let project = normalizedProjectName(projectName)
        guard capture.isPinned != pinned || capture.projectName != project else { return }
        let old = (capture.isPinned, capture.projectName, capture.updatedAt)
        capture.isPinned = pinned
        capture.projectName = project
        capture.updatedAt = Date()
        do {
            try failureInjector?(.beforeMetadataSave)
            try persist(capture)
            objectWillChange.send()
        } catch {
            capture.isPinned = old.0
            capture.projectName = old.1
            capture.updatedAt = old.2
            throw error
        }
    }

    private func normalizedProjectName(_ name: String?) -> String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(180))
    }

    private func refreshManagementRecoverySignal() {
        let pending = requiresRestoreRecovery || ((try? ManagementTransaction.hasPending(in: root)) ?? true)
        if hasPendingManagementRecovery != pending { hasPendingManagementRecovery = pending }
    }

    private func requireManagementReady() throws {
        do {
            let pending = try requiresRestoreRecovery || ManagementTransaction.hasPending(in: root)
            if hasPendingManagementRecovery != pending { hasPendingManagementRecovery = pending }
            guard !pending else {
                throw ProjectManagementError.invalid("Reopen DaBin to finish recovering the previous organization change.")
            }
        } catch {
            if !hasPendingManagementRecovery { hasPendingManagementRecovery = true }
            throw error
        }
    }

    private func managementReadyForMaintenance() -> Bool {
        do { try requireManagementReady(); return true }
        catch { return false }
    }

    @discardableResult
    func manageProject(name: String, action: ProjectManagementAction,
                       workspace: WorkspaceStore) throws -> ProjectManagementResult {
        defer { refreshManagementRecoverySignal() }
        let current = try managementInputs(workspace, preservingDrafts: action.allowsOpenDrafts)
        let plan = try ProjectManagementPlan.make(name: name, action: action,
                                                  captures: current.records, workspace: current.workspace)
        var result = plan.result
        result.warning = try commitManagement(before: plan.before, after: plan.after,
            oldWorkspace: current.workspace, newWorkspace: plan.workspace, workspace: workspace,
            records: current.records, preservingDrafts: action.allowsOpenDrafts)
        if action == .delete {
            workspace.discardDraftForDeletedProject(name)
            if let loadedWorkspace, loadedWorkspace !== workspace {
                loadedWorkspace.discardDraftForDeletedProject(name)
            }
        }
        return result
    }

    @discardableResult
    func manageCards(captureIDs: Set<UUID>, notes: [WorkspaceScratchpad], action: CardManagementAction,
                     workspace: WorkspaceStore) throws -> CardManagementResult {
        defer { refreshManagementRecoverySignal() }
        if action == .trash, let note = notes.first(where: {
            workspace.pendingScratchpadNotes[WorkspaceSnapshot.projectKey($0.projectName)] != nil
        }) {
            throw ProjectManagementError.invalid("Save the edits to the \(note.projectName ?? "Unfiled") project notes before deleting them.")
        }
        let current = try managementInputs(workspace, preservingDrafts: true)
        let plan = try CardManagementPlan.make(captureIDs: captureIDs, notes: notes, action: action,
                                               captures: current.records, workspace: current.workspace)
        var result = plan.result
        result.warning = try commitManagement(before: plan.before, after: plan.after,
            oldWorkspace: current.workspace, newWorkspace: plan.workspace, workspace: workspace,
            records: current.records, preservingDrafts: true)
        return result
    }

    private func requireManagementContext(_ workspace: WorkspaceStore) throws {
        try requireStableArchiveForBackup()
        guard workspace.root.standardizedFileURL.resolvingSymlinksInPath().path == root.path else {
            throw ProjectManagementError.invalid("The workspace does not belong to this archive.")
        }
    }

    private func managementInputs(_ workspace: WorkspaceStore, preservingDrafts: Bool = false) throws
        -> (records: [CaptureSnapshot], workspace: WorkspaceSnapshot) {
        try requireManagementContext(workspace)
        let value = try workspace.managementSnapshot(preservingDrafts: preservingDrafts)
        guard (try WorkspaceStore.readSnapshot(at: root) ?? WorkspaceSnapshot()) == value else {
            throw ProjectManagementError.invalid("Project notes changed outside DaBin. Reopen the app before managing content.")
        }
        return (try repository.load(), value)
    }

    /// Re-read the exact authored workspace at the transaction boundary. The
    /// shared reader binds its validated model and bytes to one bounded read;
    /// the transaction still verifies byte/inode ownership before publication.
    func managementWorkspaceBytes(matching expected: WorkspaceSnapshot) throws -> Data? {
        let workspaceURL = try safeURL(WorkspaceStore.filename)
        guard FileManager.default.fileExists(atPath: workspaceURL.path) else { return nil }
        try OriginalFileStorage.validateRegularFile(workspaceURL)
        guard let stored = try WorkspaceStore.readStoredSnapshot(at: root), stored.snapshot == expected else {
            throw ProjectManagementError.invalid("Project notes changed before the operation could start.")
        }
        return stored.bytes
    }

    /// Synchronous MainActor execution admits no in-app writer between workspace
    /// publication and Core Data's single atomic save. A receipt covers crashes
    /// across these two durable stores; originals move only after retirement.
    private func commitManagement(before: [CaptureSnapshot], after: [CaptureSnapshot],
                                  oldWorkspace: WorkspaceSnapshot, newWorkspace: WorkspaceSnapshot,
                                  workspace: WorkspaceStore, records: [CaptureSnapshot],
                                  preservingDrafts: Bool = false) throws -> String? {
        guard !after.isEmpty || oldWorkspace != newWorkspace else { return nil }
        let replacement = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
        try repository.validateSnapshots(records.map { replacement[$0.id] ?? $0 })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let originalBytes = try managementWorkspaceBytes(matching: oldWorkspace)
        let transaction = try ManagementTransaction.begin(root: root, snapshots: after, metadataBefore: before,
            originalWorkspace: originalBytes, replacementWorkspace: encoder.encode(newWorkspace))
        var committed = false
        var warning: String?
        do {
            try managementFailureInjector?(.afterJournalPrepared)
            try transaction.publishWorkspace {
                try workspace.checkManagementPublication(preservingDrafts: preservingDrafts)
                try self.managementFailureInjector?(.beforeWorkspacePublish)
            }
            try managementFailureInjector?(.afterWorkspacePublish)
            try managementFailureInjector?(.beforeMetadataSave)
            try transaction.verifyPublishedWorkspace()
            if !after.isEmpty {
                try repository.saveSnapshots(after)
                committed = true
            }
            try managementFailureInjector?(.afterMetadataCommit)
            try transaction.markCommitted {
                committed = true
                try self.managementFailureInjector?(.afterCommitMarkerPublish)
            }
            try managementFailureInjector?(.beforeFinish)
            try transaction.finish()
        } catch {
            if committed {
                warning = "The change was saved. Reopen DaBin to finish its recovery cleanup. " + error.localizedDescription
            } else {
                do {
                    try transaction.rollbackWorkspace { try self.managementFailureInjector?(.beforeWorkspaceRollback) }
                    try transaction.finish()
                } catch let recoveryError {
                    cancelArchiveRepair()
                    let message = "The organization change needs recovery before more edits. " + recoveryError.localizedDescription
                    self.error = message
                    throw ProjectManagementError.invalid(message)
                }
                throw error
            }
        }
        // Publish only committed values. Existing cards retain their identity
        // for project changes; newly trashed records use the established fresh
        // object policy so delayed preview jobs cannot mutate trash objects.
        let existing = Dictionary(uniqueKeysWithValues: (captures + trashedCaptures).map { ($0.id, $0) })
        var changed: [Capture] = []
        var newTrash: [Capture] = []
        for snapshot in after {
            guard let model = existing[snapshot.id] else { continue }
            if model.deletedAt == nil, snapshot.deletedAt != nil {
                let trashed = Capture(snapshot: snapshot)
                newTrash.append(trashed); changed.append(trashed)
            } else {
                model.projectName = snapshot.projectName
                model.updatedAt = snapshot.updatedAt
                changed.append(model)
            }
        }
        if !newTrash.isEmpty {
            let ids = Set(newTrash.map(\.id))
            captures.removeAll { ids.contains($0.id) }
            trashedCaptures.append(contentsOf: newTrash)
            trashedCaptures.sort { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        }
        workspace.acceptManagement(newWorkspace)
        if let loadedWorkspace {
            if loadedWorkspace !== workspace { loadedWorkspace.acceptManagement(newWorkspace) }
        } else {
            loadedWorkspace = workspace
        }
        objectWillChange.send()
        refreshManagementRecoverySignal()
        if hasPendingManagementRecovery {
            cancelArchiveRepair()
        } else {
            synchronizeArchive(changed)
            if let archiveWarning = lastArchiveWarning { warning = [warning, archiveWarning].compactMap { $0 }.joined(separator: "\n") }
        }
        if let warning { self.error = warning }
        return warning
    }

    /// A logical snapshot and verified owned files, never a copy of live SQLite.
    func exportBackup(to destination: URL) throws {
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        try requireStableArchiveForBackup()
        // External edits to the readable daily file may not have triggered an
        // app save yet. Preserve them into owned recovery sidecars first.
        synchronizeArchive(captures + trashedCaptures)
        guard archiveFailures.isEmpty else {
            throw ArchiveBackupError.invalid("Some project documents could not be refreshed safely. Resolve the archive warning before creating a backup.")
        }
        try requireStableArchiveForBackup()
        let snapshots = try repository.load()
        try repository.validateSnapshots(snapshots)
        try ArchiveBackup.export(snapshots: snapshots, archiveRoot: root, to: destination)
    }

    func restoreBackup(from source: URL) throws -> ArchiveRestoreResult {
        let scoped = source.startAccessingSecurityScopedResource()
        defer {
            if scoped { source.stopAccessingSecurityScopedResource() }
            refreshManagementRecoverySignal()
            if hasPendingManagementRecovery { cancelArchiveRepair() }
        }
        try requireStableArchiveForBackup()
        let result = try ArchiveBackup.restore(from: source, into: root,
            existing: repository.load(), validate: repository.validateSnapshots,
            checkpoint: { try self.backupFailureInjector?($0) },
            commit: { try self.repository.saveSnapshots($0) })
        if result.warning != nil { requiresRestoreRecovery = true }
        // Publish admission before models so observers cannot start metadata
        // maintenance against a committed receipt awaiting fresh recovery.
        refreshManagementRecoverySignal()
        let restored = result.addedSnapshots.map(Capture.init(snapshot:))
        captures.append(contentsOf: restored.filter { $0.deletedAt == nil })
        trashedCaptures.append(contentsOf: restored.filter { $0.deletedAt != nil })
        captures.sort { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
        trashedCaptures.sort { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        if hasPendingManagementRecovery { cancelArchiveRepair() }
        else { synchronizeArchive(restored) }
        var warning = result.warning
        do { try loadedWorkspace?.reload() }
        catch {
            warning = [warning, "The backup was restored, but its workspace could not be refreshed. " + error.localizedDescription]
                .compactMap { $0 }.joined(separator: "\n")
        }
        if let warning { error = warning }
        return ArchiveRestoreResult(addedCount: restored.count, existingCount: result.existingCount, warning: warning)
    }

    private func requireStableArchiveForBackup() throws {
        try requireManagementReady()
        let imports = try FileManager.default.contentsOfDirectory(at: safeURL("Imports"), includingPropertiesForKeys: nil)
        let moves = try safeURL("ExplorerMoves")
        let pendingMoves = FileManager.default.fileExists(atPath: moves.path)
            ? try FileManager.default.contentsOfDirectory(at: moves, includingPropertiesForKeys: nil) : []
        guard pendingRemovalIDs.isEmpty, !imports.contains(where: { $0.pathExtension == "json" }),
              !pendingMoves.contains(where: { $0.pathExtension == "json" }) else {
            throw ArchiveBackupError.busy
        }
    }

    /// The caller first cancels and awaits the capture's preview and local text-index
    /// work. Notification cancellation follows this committed removal, so delayed schedules see no record.
    /// No owned files are removed until the database deletion has committed.
    func remove(_ capture: Capture) throws -> CaptureRemovalResult {
        try requireCurrent(capture)
        return try removeOwnedCapture(capture)
    }

    /// Recoverable removal retains all originals and annotations. Replace the
    /// visible object after commit so a delayed service cannot mutate the trash.
    func moveToTrash(_ capture: Capture) throws {
        try requireCurrent(capture)
        let family = captureFamily(for: capture)
        for member in family { try requireReminderRevisionAdvance(member) }
        let before = family.map(CaptureSnapshot.init)
        let timestamp = Date()
        for member in family {
            member.deletedAt = timestamp
            member.reminderRevision += 1
            member.notificationState = "trashed"
            member.updatedAt = timestamp
        }
        do {
            try failureInjector?(.beforeMetadataSave)
            try repository.save(family)
        } catch {
            rollbackTrashState(family, snapshots: before)
            throw error
        }
        let ids = Set(family.map(\.id))
        let retained = family.map { Capture(snapshot: CaptureSnapshot($0)) }
        captures.removeAll { ids.contains($0.id) }
        trashedCaptures.append(contentsOf: retained)
        trashedCaptures.sort { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        synchronizeArchive(retained)
    }

    func restoreFromTrash(_ capture: Capture) throws {
        try requireTrashed(capture)
        if let parentID = capture.parentTaskID {
            guard let parent = captures.first(where: { $0.id == parentID }) else {
                throw CaptureStoreError.invalidOriginal("Restore the task before restoring its attachment.")
            }
            try requireAttachmentParent(parent)
        }
        // Only restore children trashed together with this task. Earlier individual
        // removals remain in Recently Deleted until the user restores them.
        let family = [capture] + trashedCaptures.filter {
            $0.parentTaskID == capture.id && $0.deletedAt == capture.deletedAt
        }
        for member in family { try requireReminderRevisionAdvance(member) }
        let before = family.map(CaptureSnapshot.init)
        for member in family {
            member.deletedAt = nil
            member.reminderRevision += 1
            member.notificationState = member.isTask && member.isCompleted ? "completed"
                : (member.reminderAt == nil ? "none" : "pending")
            member.updatedAt = Date()
        }
        do {
            try failureInjector?(.beforeMetadataSave)
            try repository.save(family)
        } catch {
            rollbackTrashState(family, snapshots: before)
            throw error
        }
        let ids = Set(family.map(\.id))
        let restored = family.map { Capture(snapshot: CaptureSnapshot($0)) }
        trashedCaptures.removeAll { ids.contains($0.id) }
        captures.append(contentsOf: restored)
        captures.sort { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
        synchronizeArchive(restored)
    }

    private func rollbackTrashState(_ family: [Capture], snapshots: [CaptureSnapshot]) {
        for (member, previous) in zip(family, snapshots) {
            member.deletedAt = previous.deletedAt
            member.reminderRevision = previous.reminderRevision
            member.notificationState = previous.notificationState
            member.updatedAt = previous.updatedAt
        }
    }

    /// Destructive deletion is available only for an explicitly selected trash
    /// record. Legacy remove() retains its existing active-record semantics.
    func permanentlyRemove(_ capture: Capture) throws -> CaptureRemovalResult {
        try requireTrashed(capture)
        return try removeOwnedCapture(capture)
    }

    private static let removedAIOutputDirectory = "AIWorkImported/Removed"

    func wasRemovedAIOutput(_ id: UUID) throws -> Bool {
        let marker = try safeURL(Self.removedAIOutputDirectory + "/" + id.uuidString)
        return FileManager.default.fileExists(atPath: marker.path)
    }

    private func removeOwnedCapture(_ capture: Capture) throws -> CaptureRemovalResult {
        let family = captureFamily(for: capture, includingTrashed: true)
        for member in family {
            if FileManager.default.fileExists(atPath: try safeURL("ExplorerMoves/\(member.id.uuidString).json").path) {
                throw CaptureStoreError.invalidOriginal("A project file move needs recovery before this item can be removed. Retry Explorer synchronization first.")
            }
        }
        // A filtered turn may still be retrying when the user removes a committed
        // sibling. Retain only its stable ID so a wider selection cannot recreate it.
        let codexOutputs = family.filter { $0.aiWork?.source == "Codex" && $0.aiWork?.outputID != nil }
        if !codexOutputs.isEmpty {
            try OriginalFileStorage.ensurePrivateDirectory(try safeURL(Self.removedAIOutputDirectory))
            for item in codexOutputs {
                try Data().write(to: safeURL(Self.removedAIOutputDirectory + "/" + item.id.uuidString), options: .atomic)
            }
        }
        let journals = family.map { CaptureRemovalJournal($0, projectName: explorerProject(for: $0)) }
        let ids = Set(family.map(\.id))
        try archive.ensureDirectory("Deletions")
        var prepared: [(CaptureRemovalJournal, URL)] = []
        do {
            // Every deletion intent is durable before the one metadata transaction.
            // A crash during preparation retains the entire task and all originals.
            for journal in journals {
                for path in try journal.ownedPaths() { try validateRemovalPath(path) }
                let journalURL = try safeURL("Deletions/\(journal.id.uuidString).json")
                guard !FileManager.default.fileExists(atPath: journalURL.path) else {
                    throw CaptureStoreError.invalidOriginal("An earlier removal needs recovery. Reopen DaBin before trying again.")
                }
                let temporary = try safeURL("Deletions/.\(journal.id.uuidString)-\(UUID().uuidString).pending")
                do {
                    let bytes = try JSONEncoder().encode(journal)
                    guard bytes.count <= Self.maximumRemovalJournalBytes else {
                        throw CaptureStoreError.invalidOriginal("The removal recovery receipt exceeds the supported 64 KiB metadata limit. The capture and its originals were kept.")
                    }
                    try bytes.write(to: temporary, options: .atomic)
                    try FileManager.default.moveItem(at: temporary, to: journalURL)
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    throw error
                }
                prepared.append((journal, journalURL))
                pendingRemovalIDs.insert(journal.id)
            }
        } catch {
            for (journal, url) in prepared {
                if (try? FileManager.default.removeItem(at: url)) != nil { pendingRemovalIDs.remove(journal.id) }
            }
            throw error
        }
        var committed = false
        do {
            try removalFailureInjector?(.afterJournal)
            try removalFailureInjector?(.beforeMetadataDelete)
            try repository.remove(ids: ids)
            committed = true
            captures.removeAll { ids.contains($0.id) }
            trashedCaptures.removeAll { ids.contains($0.id) }
            ids.forEach { archiveFailures.removeValue(forKey: $0) }
            synchronizeArchive([], removed: family)
            try removalFailureInjector?(.afterMetadataDelete)
        } catch {
            if case CaptureStoreError.injectedInterruption = error { throw error }
            if !committed {
                for (journal, url) in prepared {
                    do {
                        try FileManager.default.removeItem(at: url)
                        pendingRemovalIDs.remove(journal.id)
                    } catch {
                        self.error = "The capture was kept. Removal preparation will be cleared when DaBin reopens."
                    }
                }
                throw error
            }
        }
        do {
            try removalFailureInjector?(.beforeFileCleanup)
            for (journal, url) in prepared { try finishRemoval(journal, journalURL: url) }
            try removalFailureInjector?(.afterFileCleanup)
            return CaptureRemovalResult(warning: nil)
        } catch {
            if case CaptureStoreError.injectedInterruption = error { throw error }
            let warning = "Capture removed. Some of its local files could not be removed and will be retried when DaBin opens. \(error.localizedDescription)"
            self.error = [self.error, warning].compactMap { $0 }.joined(separator: "\n")
            return CaptureRemovalResult(warning: warning)
        }
    }

    /// Explicitly importing a project files its matching, previously unfiled work.
    /// User-filed cards, archived items and attachments keep their existing owner.
    func prepareCodexProject(_ name: String, for selection: AIWorkSyncController.ProjectSelection,
                             nittyGrittyEnabled: Bool = false) throws {
        try requireManagementReady()
        let workspace = self.workspace
        let visibility = CardArchiveVisibility(workspace: workspace, records: captures)
        let ids = Set(captures.compactMap { item -> UUID? in
            guard item.projectName == nil, item.parentTaskID == nil, !visibility.isArchived(item),
                  let work = item.aiWork, work.source == "Codex", work.workspace == selection.workspace,
                  selection.includes(threadID: work.threadID, date: work.occurredAt),
                  !nittyGrittyEnabled || selection.fileTypes == nil ||
                    work.path.map({ selection.includesFile(path: $0, nittyGrittyEnabled: true) }) == true else { return nil }
            return item.id
        })
        let key = WorkspaceSnapshot.projectKey(name)
        if ids.isEmpty {
            if workspace.snapshot.scratchpads[key] == nil {
                try workspace.createProject(name: name, colorHex: workspace.projectColorHex(for: name) ?? WorkspaceStore.defaultProjectColorHex)
            }
            return
        }
        let current = try managementInputs(workspace, preservingDrafts: true)
        var next = current.workspace
        let now = Date()
        if next.scratchpads[key] == nil {
            next.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: name, updatedAt: now)
        }
        let before = current.records.filter { ids.contains($0.id) }
        let after = try before.map { try ProjectManagementPlan.reassigned($0, project: name, updatedAt: now) }
        if let warning = try commitManagement(before: before, after: after, oldWorkspace: current.workspace,
                                              newWorkspace: next, workspace: workspace, records: current.records,
                                              preservingDrafts: true) { error = warning }
    }

    /// Enrich only retained captures. Replaying a completed import must never recreate
    /// a deleted output, or replace a saved revision, project assignment or task.
    @discardableResult
    func enrichRecordedAIWork(_ receipt: AIWorkReceipt, only ids: Set<UUID>? = nil) throws -> [String]? {
        let incoming = receipt.mcpServers ?? []
        let discoveredTitle = receipt.source == "Codex" && receipt.threadTitle != "Codex conversation"
        let recoveredReply = receipt.source == "Codex" ? receipt.assistantReply : nil
        guard discoveredTitle || recoveredReply != nil || receipt.recordedInputNames != nil || receipt.figmaEditorLocation != nil || !incoming.isEmpty || receipt.deliveredOutputIDs != nil ||
                receipt.precedingPrompts != nil || (receipt.source == "Claude" && !receipt.outputs.isEmpty) else { return nil }
        let anchor = receipt.provenance(for: nil)
        let matching: [Capture]
        if receipt.source == "Figma Make" {
            // A manual Make replay can have a different save time. Its content-derived IDs are stable.
            let ids = receipt.outputs.isEmpty ? [anchor.captureID] : receipt.outputs.map { receipt.provenance(for: $0).captureID }
            matching = ids.compactMap { currentCapture(id: $0) }.filter { $0.aiWork?.matchesTurn(anchor) == true }
        } else {
            // The feed is newest first. Inspect only this timestamp even in a long account export.
            var lower = captures.startIndex
            var upper = captures.endIndex
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if captures[middle].capturedAt > receipt.occurredAt { lower = middle + 1 } else { upper = middle }
            }
            matching = captures[lower...].prefix(while: { $0.capturedAt == receipt.occurredAt })
                .filter { $0.aiWork?.matchesTurn(anchor) == true }
        }
        let eligible = ids.map { ids in matching.filter { ids.contains($0.id) } } ?? matching
        let combined = Set(incoming).union(eligible.flatMap { $0.aiWork?.mcpServers ?? [] })
        guard combined.count <= AIWorkMetadata.maximumMCPServers else {
            throw CaptureStoreError.invalidOriginal("This exchange already has the maximum number of recorded MCP servers.")
        }
        let names = combined.isEmpty ? nil : combined.sorted()
        var updates: [(Capture, AIWorkMetadata)] = []
        for item in eligible {
            guard var work = item.aiWork else { continue }
            if discoveredTitle && work.threadTitle == "Codex conversation" { work.threadTitle = receipt.threadTitle }
            if work.assistantReply == nil { work.assistantReply = recoveredReply }
            if let names = receipt.recordedInputNames {
                work.recordedInputNames = AIWorkMetadata.inputNames((work.recordedInputNames ?? []) + names)
            }
            if work.figmaEditorLocation == nil { work.figmaEditorLocation = receipt.figmaEditorLocation }
            if let names { work.mcpServers = names }
            if let outputID = work.outputID, let delivered = receipt.deliveredOutputIDs {
                work.codexDelivery = delivered.contains(outputID)
            }
            if work.isCodexDeliverable, let preceding = receipt.precedingPrompts {
                let saved = work.precedingPrompts ?? []
                let isPartialReplay = receipt.precedingContextIsDateLimited && saved.count > preceding.count
                    && saved.suffix(preceding.count).elementsEqual(preceding)
                if !isPartialReplay { work.precedingPrompts = preceding }
            }
            if work != item.aiWork { updates.append((item, work)) }
        }
        try saveAIWorkContext(updates)
        return names
    }

    func addFollowingPrompt(_ prompt: String, to deliveries: [UUID]) throws {
        guard AIWorkMetadata.validReply(prompt) else { return }
        let updates: [(Capture, AIWorkMetadata)] = deliveries.compactMap { id in
            guard let item = currentCapture(id: id), var work = item.aiWork, work.isCodexDeliverable,
                  work.followingPrompt != prompt else { return nil }
            work.followingPrompt = prompt
            return (item, work)
        }
        try saveAIWorkContext(updates)
    }

    func linkAIInput(_ input: Capture, to output: Capture) throws {
        try requireCurrent(input)
        try requireCurrent(output)
        guard var work = output.aiWork else { throw CaptureStoreError.invalidOriginal("Choose an AI work card.") }
        var ids = work.confirmedInputIDs ?? []
        guard !ids.contains(input.id) else { return }
        // A linked revision can have its own inputs. Do not let a chain point back to itself.
        var pending = [input.id]
        var visited = Set<UUID>()
        while let id = pending.popLast() {
            guard id != output.id else { throw CaptureStoreError.invalidOriginal("That link would make this card its own input.") }
            if visited.insert(id).inserted {
                let item = currentCapture(id: id) ?? trashedCaptures.first { $0.id == id }
                pending.append(contentsOf: item?.aiWork?.confirmedInputIDs ?? [])
            }
        }
        ids.append(input.id)
        work.confirmedInputIDs = ids
        try saveAIWorkContext([(output, work)])
    }

    func unlinkAIInput(_ id: UUID, from output: Capture) throws {
        try requireCurrent(output)
        guard var work = output.aiWork, var ids = work.confirmedInputIDs, ids.contains(id) else { return }
        ids.removeAll { $0 == id }
        work.confirmedInputIDs = ids.isEmpty ? nil : ids
        try saveAIWorkContext([(output, work)])
    }

    private func saveAIWorkContext(_ updates: [(Capture, AIWorkMetadata)]) throws {
        guard !updates.isEmpty else { return }
        try requireManagementReady()
        let snapshots = try updates.map { item, metadata in
            try requireCurrent(item)
            var snapshot = CaptureSnapshot(item)
            snapshot.setEnrichedAIWork(metadata)
            return snapshot
        }
        try repository.saveSnapshots(snapshots)
        for (item, metadata) in updates { item.setEnrichedAIWork(metadata) }
        captureListRevision &+= 1
        objectWillChange.send()
        synchronizeArchive(updates.map { $0.0 })
    }

    func setAIApproval(_ approval: AIWorkApproval?, for capture: Capture, replacing previous: AIWorkApproval?) throws {
        try requireCurrent(capture)
        guard capture.aiWork?.canApproveVersion == true, approval?.isValid != false else {
            throw CaptureStoreError.invalidOriginal("Choose a file revision and enter a reason of up to 2,000 characters.")
        }
        guard capture.aiApproval != approval else { return }
        guard capture.aiApproval == previous else {
            throw CaptureStoreError.invalidOriginal("The approval changed. Reopen this version to review it.")
        }
        let updatedAt = capture.updatedAt
        capture.setAIApproval(approval)
        capture.updatedAt = Date()
        do {
            try failureInjector?(.beforeMetadataSave)
            try persist(capture)
        } catch {
            capture.setAIApproval(previous)
            capture.updatedAt = updatedAt
            throw error
        }
        captureListRevision &+= 1
        objectWillChange.send()
    }

    /// Keep the original content-derived ID for the first Make location (including legacy cards).
    /// A second explicit location for otherwise identical content gets its own stable exchange.
    private func resolvingFigmaLocation(_ receipt: AIWorkReceipt) throws -> AIWorkReceipt {
        guard receipt.source == "Figma Make", let location = receipt.figmaEditorLocation else { return receipt }
        // Figma uses both forms of a node coordinate, e.g. 4-7 and 4:7.
        func target(_ location: String) -> String {
            (URLComponents(string: location)?.query ?? location).replacingOccurrences(of: ":", with: "-")
        }
        let coordinate = target(location)
        var located = receipt
        let identity = try JSONEncoder().encode([receipt.turnID, coordinate])
        located.turnID = "located-" + OriginalVerification.forBytes(identity).sha256
        let outputs: [AIWorkReceipt.Output?] = receipt.outputs.isEmpty ? [nil] : receipt.outputs.map { $0 }
        let baseIDs = outputs.map { receipt.provenance(for: $0).captureID }
        let locatedIDs = outputs.map { located.provenance(for: $0).captureID }
        let saved = try repository.load(ids: baseIDs + locatedIDs)
        // Check the location-specific ID even when the original card was permanently removed.
        if locatedIDs.contains(where: { saved[$0] != nil }) { return located }
        let previousTargets = baseIDs.compactMap { saved[$0]?.aiWork?.figmaEditorLocation }.map(target)
        return previousTargets.contains(where: { $0 != coordinate }) ? located : receipt
    }

    func importAIWork(_ incoming: AIWorkReceipt, projectName: String?, enrichOnly ids: Set<UUID>? = nil, didImport: (Capture) -> Void = { _ in },
                      commitGuard: @escaping () -> Bool = { true }) async throws -> [Capture] {
        try incoming.validate()
        try requireManagementReady()
        let turnID = incoming.provenance(for: nil).captureID
        guard importingAITurns.insert(turnID).inserted else {
            throw CaptureStoreError.invalidOriginal("This AI turn is already being imported. Retry after it finishes.")
        }
        defer { importingAITurns.remove(turnID) }
        let receipt = try resolvingFigmaLocation(incoming)
        let origin = CaptureReceiptContext(origin: .aiWork, automaticActionID: nil,
                                          sourceApplicationName: receipt.source, sourceApplicationBundleIdentifier: nil)
        let outputs: [AIWorkReceipt.Output?] = receipt.outputs.isEmpty ? [nil] : receipt.outputs.map { $0 }
        let pending = outputs.map { (output: $0, metadata: receipt.provenance(for: $0)) }
        let existing = try repository.load(ids: pending.map { $0.metadata.captureID })
        for (_, metadata) in pending {
            if let saved = existing[metadata.captureID], saved.aiWork?.matchesReceipt(metadata) != true {
                throw CaptureStoreError.invalidOriginal("This AI receipt conflicts with a previously saved turn.")
            }
        }
        guard commitGuard() else { throw CaptureStoreError.captureCancelled }
        let serverNames = try enrichRecordedAIWork(receipt, only: ids)
        var inserted: [Capture] = []
        for (output, receivedMetadata) in pending {
            guard commitGuard() else { throw CaptureStoreError.captureCancelled }
            var metadata = receivedMetadata
            metadata.mcpServers = serverNames
            let id = metadata.captureID
            if existing[id] != nil { continue }
            let capture: Capture
            if let output, let data = output.contentBase64 {
                let filename = (output.path as NSString).lastPathComponent
                capture = try await importOriginal(filename: filename,
                    contentType: UTType(filenameExtension: (filename as NSString).pathExtension),
                    at: receipt.occurredAt, timeZone: .current, source: .unknown, receipt: origin,
                    projectName: projectName, parentTask: nil, aiWork: metadata,
                    expectedBytes: output.verification, commitGuard: commitGuard) { target in
                        try data.write(to: target, options: .atomic)
                    }
            } else {
                let filename = metadata.path.map { ($0 as NSString).lastPathComponent }
                capture = Capture(id: id, capturedAt: receipt.occurredAt, kind: filename == nil ? .text : .file,
                                      originalText: filename == nil ? receipt.prompt : nil, originalFilename: filename,
                                      title: filename ?? String(receipt.prompt.prefix(100)), receipt: origin, aiWork: metadata)
                capture.projectName = normalizedProjectName(projectName)
                capture.previewState = "ready"
                try failureInjector?(.beforeMetadataSave)
                try persist(capture)
                insertCommittedCaptures([capture])
            }
            inserted.append(capture)
            didImport(capture)
        }
        return inserted
    }

    func importData(_ data: Data, filename: String, at: Date = Date(), timeZone: TimeZone = .current,
                    source: CaptureSource = .unknown,
                    receipt: CaptureReceiptContext = .manual, projectName: String? = nil,
                    parentTask: Capture? = nil,
                    commitGuard: @escaping () -> Bool = { true }) async throws -> Capture {
        try await importOriginal(filename: filename,
                                 contentType: UTType(filenameExtension: (filename as NSString).pathExtension),
                                 at: at, timeZone: timeZone, source: source, receipt: receipt,
                                 projectName: projectName, parentTask: parentTask,
                                 commitGuard: commitGuard) { destination in
            try data.write(to: destination, options: [.atomic])
        }
    }

    private func importOriginal(filename: String, contentType: UTType?, at: Date, timeZone: TimeZone,
                                source: CaptureSource, receipt: CaptureReceiptContext, projectName: String?,
                                parentTask: Capture?,
                                voiceMetadata: VoiceCaptionMetadata? = nil, voiceTitle: String? = nil,
                                stableImportID: UUID? = nil,
                                aiWork: AIWorkMetadata? = nil, expectedBytes: OriginalVerification? = nil,
                                commitGuard: @escaping () -> Bool,
                                copy: @escaping @Sendable (URL) throws -> Void) async throws -> Capture {
        try validateAttachmentDestination(parentTask)
        let effectiveProject: String?
        if let parentTask { effectiveProject = normalizedProjectName(parentTask.projectName) }
        else { effectiveProject = normalizedProjectName(projectName) }
        let id = aiWork?.captureID ?? stableImportID ?? UUID()
        let safeName = CaptureClassifier.storageFilename(filename)
        var journal = ImportJournal(id: id, capturedAt: at, captureDay: CaptureCalendar.dayString(at, timeZone: timeZone),
                                    timeZoneID: timeZone.identifier, utcOffset: timeZone.secondsFromGMT(for: at),
                                    originalFilename: filename, sourceFilePath: source.filePath, sourceURL: source.url,
                                    parentTaskID: parentTask?.id,
                                    projectName: effectiveProject,
                                    voiceMetadata: voiceMetadata, voiceTitle: voiceTitle, aiWork: aiWork,
                                    captureOriginRaw: receipt.origin.compatibleBase,
                                    fromWatchedExportFolder: receipt.origin == .watchedExport ? true : nil,
                                    automaticActionID: receipt.origin.isAutomatic ? receipt.automaticActionID : nil,
                                    sourceApplicationName: receipt.sourceApplicationName,
                                    sourceApplicationBundleIdentifier: receipt.sourceApplicationBundleIdentifier,
                                    relativePath: try ProjectFileArchive.originalRelativePath(id: id, project: effectiveProject,
                                        day: CaptureCalendar.dayString(at, timeZone: timeZone),
                                        kind: CaptureClassifier.fileKind(filename: filename, contentType: contentType), filename: filename),
                                    stagingRelativePath: "Staging/\(id.uuidString)/\(safeName)",
                                    kind: CaptureClassifier.fileKind(filename: filename, contentType: contentType),
                                    contentType: contentType?.identifier, phase: "receiving",
                                    byteCount: expectedBytes?.byteCount, sha256: expectedBytes?.sha256)
        let staging = try safeURL(journal.stagingRelativePath)
        let original = try safeURL(journal.relativePath)
        let journalURL = root.appendingPathComponent("Imports/\(id.uuidString).json")
        let stageDirectory = staging.deletingLastPathComponent()
        if stableImportID != nil, [original, journalURL, stageDirectory].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            throw CaptureStoreError.invalidOriginal("An interrupted export is waiting for recovery when DaBin opens.")
        }
        if let aiWork {
            // The source identity is stable across retries. Only reuse a pre-commit stage when
            // the new receipt can supply the same bytes. Never compensate another import's files.
            guard !FileManager.default.fileExists(atPath: original.path) else {
                throw CaptureStoreError.invalidOriginal("A saved AI version awaits recovery when DaBin opens.")
            }
            let hasJournal = FileManager.default.fileExists(atPath: journalURL.path)
            if hasJournal {
                try OriginalFileStorage.validateRegularFile(journalURL)
                let pending = try JSONDecoder().decode(ImportJournal.self, from: LocalMetadataReader.read(journalURL, maximumBytes: Self.maximumImportJournalBytes))
                guard pending.phase == "receiving", pending.id == id, pending.aiWork?.matchesReceipt(aiWork) == true,
                      pending.stagingRelativePath == journal.stagingRelativePath,
                      pending.sha256 == journal.sha256, pending.byteCount == journal.byteCount else {
                    throw CaptureStoreError.invalidOriginal("An interrupted AI version awaits recovery when DaBin opens.")
                }
            }
            if FileManager.default.fileExists(atPath: stageDirectory.path) {
                let children = try FileManager.default.contentsOfDirectory(atPath: stageDirectory.path)
                guard children.isEmpty || (hasJournal && children == [safeName]) else {
                    throw CaptureStoreError.invalidOriginal("An interrupted AI staging folder needs recovery.")
                }
            }
        }
        var inserted: Capture?
        var ownedStage: OriginalFileStorage.Identity?
        var publishedJournal = false
        var verifiedOriginal: OriginalFileStorage.VerifiedFile?
        var movedOriginal = false
        var committed = false
        do {
            if aiWork != nil { try archive.ensureDirectory("Staging/\(id.uuidString)") }
            else { try FileManager.default.createDirectory(at: stageDirectory, withIntermediateDirectories: false) }
            ownedStage = try OriginalFileStorage.identityIfPresent(stageDirectory, directory: true)
            guard ownedStage != nil else { throw CaptureStoreError.invalidManagedPath }
            try writeJournal(journal, at: journalURL)
            publishedJournal = true
            try failureInjector?(.beforeCopy)
            let file = try await Task.detached(priority: .utility) {
                try copy(staging)
                return try OriginalFileStorage.verifyWithIdentity(staging)
            }.value
            verifiedOriginal = file
            let verification = file.verification
            guard expectedBytes == nil || expectedBytes == verification else { throw CaptureStoreError.importVerificationFailed }
            journal.byteCount = verification.byteCount
            journal.sha256 = verification.sha256
            journal.phase = "copied"
            try writeJournal(journal, at: journalURL)
            try failureInjector?(.afterCopy)
            try archive.ensureDirectory((journal.relativePath as NSString).deletingLastPathComponent)
            try FileManager.default.moveItem(at: staging, to: original)
            movedOriginal = true
            journal.phase = "moved"
            try writeJournal(journal, at: journalURL)
            try failureInjector?(.afterMove)
            guard commitGuard() else { throw CaptureStoreError.captureCancelled }
            try validateAttachmentDestination(parentTask)
            let capture = model(for: journal)
            inserted = capture
            try failureInjector?(.beforeMetadataSave)
            try persist(capture)
            committed = true
            insertCommittedCaptures([capture])
            try failureInjector?(.afterMetadataSave)
            cleanupCompleted(journal, journalURL: journalURL)
            return capture
        } catch {
            // An interruption fixture models abrupt process exit, leaving the journal for next launch.
            if case CaptureStoreError.injectedInterruption = error { throw error }
            if !committed {
                if let ownedStage {
                    compensateOwnedImport(journal, journalURL: journalURL, publishedJournal: publishedJournal,
                                          ownedStage: ownedStage, verifiedOriginal: verifiedOriginal,
                                          movedOriginal: movedOriginal)
                }
                throw error
            }
            // A committed original remains successful even if housekeeping fails afterwards.
            self.error = "The capture was saved. Import cleanup will be retried when DaBin opens."
            return inserted!
        }
    }

    @discardableResult
    func appendComment(_ capture: Capture, text: String, at date: Date = Date()) throws -> CaptureCommentEntry {
        try requireCurrent(capture)
        try validateCommentText(text, at: date)
        var entries = capture.commentThread
        guard entries.count < CaptureCommentThread.maximumEntries else {
            throw CaptureStoreError.invalidOriginal("This capture has reached its comment limit. Edit an existing comment instead.")
        }
        let entry = CaptureCommentEntry(createdAt: date, text: text)
        entries.append(entry)
        try persistComments(CaptureCommentThread.ordered(entries), for: capture, at: date)
        return entry
    }

    @discardableResult
    func updateComment(_ capture: Capture, id: UUID, text: String, at date: Date = Date()) throws -> CaptureCommentEntry {
        try requireCurrent(capture)
        try validateCommentText(text, at: date)
        var entries = capture.commentThread
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw CaptureStoreError.invalidOriginal("This comment is no longer available. Reopen the capture and try again.")
        }
        guard entries[index].text != text else { return entries[index] }
        entries[index].text = text
        entries[index].editedAt = max(date, entries[index].createdAt ?? date)
        try persistComments(entries, for: capture, at: date)
        return entries[index]
    }

    @discardableResult
    func removeComment(_ capture: Capture, id: UUID, at date: Date = Date()) throws -> CaptureCommentRemovalReceipt {
        try requireCurrent(capture)
        guard date.timeIntervalSinceReferenceDate.isFinite else {
            throw CaptureStoreError.invalidOriginal("The comment deletion time is invalid.")
        }
        var entries = capture.commentThread
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw CaptureStoreError.invalidOriginal("This comment is no longer available. Reopen the capture and try again.")
        }
        let removed = entries.remove(at: index)
        try persistComments(entries, for: capture, at: date)
        return CaptureCommentRemovalReceipt(captureID: capture.id, entry: removed)
    }

    /// Add back only the removed reply. Later replies and edits stay intact;
    /// an identity now owned by different text is never overwritten by Undo.
    @discardableResult
    func restoreComment(_ capture: Capture, receipt: CaptureCommentRemovalReceipt, at date: Date = Date()) throws -> Bool {
        try requireCurrent(capture)
        guard receipt.captureID == capture.id, date.timeIntervalSinceReferenceDate.isFinite else {
            throw CaptureStoreError.invalidOriginal("This comment belongs to another capture or has an invalid restoration time.")
        }
        var entries = capture.commentThread
        if let existing = entries.first(where: { $0.id == receipt.entry.id }) {
            guard existing == receipt.entry else {
                throw CaptureStoreError.invalidOriginal("This comment changed after deletion. Your current comment was kept.")
            }
            return false
        }
        guard entries.count < CaptureCommentThread.maximumEntries else {
            throw CaptureStoreError.invalidOriginal("Remove a comment before restoring this reply; this capture has reached its comment limit.")
        }
        entries.append(receipt.entry)
        guard CaptureCommentThread.isValid(entries, aggregate: CaptureCommentThread.text(entries)) else {
            throw CaptureStoreError.invalidOriginal("The saved comment cannot be restored safely. Your current comments were kept.")
        }
        try persistComments(entries, for: capture, at: date)
        return true
    }

    private func validateCommentText(_ text: String, at date: Date) throws {
        guard date.timeIntervalSinceReferenceDate.isFinite,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= CaptureCommentThread.maximumNewCommentCharacters else {
            throw CaptureStoreError.invalidOriginal("Write a comment of 1–100,000 characters before saving.")
        }
    }

    private func persistComments(_ entries: [CaptureCommentEntry], for capture: Capture, at date: Date) throws {
        let old = (capture.commentEntries, capture.comment, capture.updatedAt)
        capture.setCommentEntries(CaptureCommentThread.ordered(entries))
        capture.comment = CaptureCommentThread.text(entries)
        capture.updatedAt = date
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch {
            capture.setCommentEntries(old.0); capture.comment = old.1; capture.updatedAt = old.2
            throw error
        }
    }

    /// Acknowledges only the exact due occurrences shown by a popup. Stale,
    /// removed, completed or rescheduled occurrences are safely ignored.
    /// All eligible acknowledgments commit as one metadata transaction.
    @discardableResult
    func acknowledgeReminders(_ occurrences: [CaptureReminderOccurrence], at date: Date = Date()) throws -> Int {
        try acknowledgeAlerts(reminders: occurrences, focus: [], at: date)
    }

    /// Persists reminder and focus-completion acknowledgments together. A
    /// failure leaves every occurrence unacknowledged and available to retry.
    @discardableResult
    func acknowledgeAlerts(reminders: [CaptureReminderOccurrence], focus: [CaptureFocusOccurrence],
                           at date: Date = Date()) throws -> Int {
        try requireManagementReady()
        guard date.timeIntervalSinceReferenceDate.isFinite else {
            throw CaptureStoreError.invalidOriginal("The alert acknowledgment time is invalid.")
        }
        let requestedReminders = Set(reminders)
        let requestedFocus = Set(focus)
        var updates: [(capture: Capture, reminder: CaptureReminderAcknowledgment?, planning: TaskPlanning?, count: Int)] = []
        for capture in captures where !capture.isCompleted && capture.deletedAt == nil && !pendingRemovalIDs.contains(capture.id) {
            var reminder: CaptureReminderAcknowledgment?
            var planning: TaskPlanning?
            var count = 0
            if !capture.isReminderAcknowledged, let occurrence = capture.reminderOccurrence,
               occurrence.revision >= 0, occurrence.dueAt.timeIntervalSinceReferenceDate.isFinite,
               occurrence.dueAt <= date, requestedReminders.contains(occurrence) {
                reminder = CaptureReminderAcknowledgment(revision: occurrence.revision,
                    dueAt: occurrence.dueAt, acknowledgedAt: date)
                count += 1
            }
            if capture.isTask, let occurrence = capture.focusOccurrence, requestedFocus.contains(occurrence),
               var value = capture.taskPlanning, var session = value.focusSession,
               session.acknowledgedAt == nil, let completedAt = session.completedAt,
               completedAt.timeIntervalSinceReferenceDate.isFinite, completedAt <= date,
               session.remainingSeconds == 0, session.endAt == nil {
                session.acknowledgedAt = date
                value.focusSession = session
                planning = value
                count += 1
            }
            if count > 0 { updates.append((capture, reminder, planning, count)) }
        }
        guard !updates.isEmpty else { return 0 }
        let old = updates.map { ($0.capture, $0.capture.reminderAcknowledgment, $0.capture.taskPlanning, $0.capture.updatedAt) }
        for update in updates {
            if let reminder = update.reminder { update.capture.setReminderAcknowledgment(reminder) }
            if let planning = update.planning { update.capture.setTaskPlanning(planning) }
            update.capture.updatedAt = date
        }
        do {
            try failureInjector?(.beforeMetadataSave)
            try repository.save(updates.map(\.capture))
            objectWillChange.send()
            synchronizeArchive(updates.map(\.capture))
            return updates.reduce(0) { $0 + $1.count }
        } catch {
            for (capture, acknowledgment, planning, updatedAt) in old {
                capture.setReminderAcknowledgment(acknowledgment)
                capture.setTaskPlanning(planning)
                capture.updatedAt = updatedAt
            }
            throw error
        }
    }

    /// Convenience for immediate acknowledgment. A displayed popup should keep
    /// immutable occurrence values instead, so later edits cannot change its target.
    @discardableResult
    func acknowledgeReminders(captures records: [Capture], at date: Date = Date()) throws -> Int {
        try acknowledgeReminders(records.compactMap(\.reminderOccurrence), at: date)
    }

    func renameCaption(_ capture: Capture, to title: String) throws {
        try update(capture, comment: capture.comment, reminderAt: capture.reminderAt,
                   reminderTimeZoneID: capture.reminderTimeZoneID, title: title)
    }

    func update(_ capture: Capture, comment: String, reminderAt: Date?, reminderTimeZoneID: String?,
                planning: TaskPlanning? = nil, title: String? = nil) throws {
        try requireCurrent(capture)
        let editedTitle = try title.map(capture.validatedTitle)
        guard planning == nil || (capture.isTask && planning!.isValid) else {
            throw CaptureStoreError.invalidOriginal("Check the task dates, estimate, and checklist before saving.")
        }
        let old = (capture.comment, capture.reminderAt, capture.reminderTimeZoneID,
                   capture.reminderRevision, capture.notificationState, capture.updatedAt, capture.taskPlanning, capture.title)
        let oldCommentEntries = capture.commentEntries
        let previouslyCustomTitle = capture.hasCustomTitle
        let zone = reminderAt == nil ? nil : reminderTimeZoneID
        if capture.reminderAt != reminderAt || capture.reminderTimeZoneID != zone {
            try requireReminderRevisionAdvance(capture)
            capture.reminderRevision += 1
            capture.notificationState = capture.isTask && capture.isCompleted ? "completed" : (reminderAt == nil ? "none" : "pending")
        }
        if capture.comment != comment {
            // Compatibility for the older single-comment editor. New thread
            // UI uses appendComment/updateComment and never flattens replies.
            var replacement: [CaptureCommentEntry] = []
            if !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let existing = capture.commentThread
                if existing.count == 1 {
                    var entry = existing[0]
                    entry.text = comment
                    entry.editedAt = max(Date(), entry.createdAt ?? .distantPast)
                    replacement = [entry]
                } else { replacement = [CaptureCommentEntry(createdAt: Date(), text: comment)] }
            }
            capture.setCommentEntries(replacement)
            capture.comment = comment
        }
        if let editedTitle {
            capture.title = editedTitle
            capture.hasCustomTitle = true
        }
        capture.reminderAt = reminderAt
        capture.reminderTimeZoneID = zone
        if let planning {
            capture.setTaskPlanning(TaskPlanningPolicy.editedPlanning(planning, for: capture, preservingManualOrder: true))
        }
        capture.updatedAt = Date()
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch {
            capture.comment = old.0; capture.reminderAt = old.1; capture.reminderTimeZoneID = old.2
            capture.reminderRevision = old.3; capture.notificationState = old.4; capture.updatedAt = old.5
            capture.setTaskPlanning(old.6)
            capture.title = old.7
            capture.hasCustomTitle = previouslyCustomTitle
            capture.setCommentEntries(oldCommentEntries)
            throw error
        }
    }

    func save() throws {
        try save(captures: captures)
    }

    /// Service updates touch only their changed records. Saving a preview or
    /// notification must not rewrite every capture in a long-lived archive.
    func save(captures records: [Capture]) throws {
        guard !records.isEmpty else { return }
        for capture in records { try requireCurrent(capture) }
        try repository.save(records)
        objectWillChange.send()
        synchronizeArchive(records)
    }

    private func persist(_ capture: Capture) throws {
        try requireManagementReady()
        guard !pendingRemovalIDs.contains(capture.id), capture.deletedAt == nil,
              !trashedCaptures.contains(where: { $0.id == capture.id }) else {
            throw CaptureStoreError.invalidOriginal("This capture is being removed.")
        }
        if let parentID = capture.parentTaskID {
            guard let parent = captures.first(where: { $0.id == parentID }) else {
                throw CaptureStoreError.invalidOriginal("The task is no longer available for this attachment.")
            }
            try requireAttachmentParent(parent)
        }
        try repository.save([capture])
        // Metadata is already durable. A folder-write failure is retryable and
        // must not turn a successful capture into a misleading failed save.
        synchronizeArchive([capture])
    }

    func refresh() throws {
        try requireManagementReady()
        let existing = Dictionary(uniqueKeysWithValues: (captures + trashedCaptures).map { ($0.id, $0) })
        let records = try repository.load().map { existing[$0.id] ?? Capture(snapshot: $0) }
        captures = records.filter { $0.deletedAt == nil }
            .sorted { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
        trashedCaptures = records.filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    /// Newly committed records are already the canonical live objects. Merge
    /// them into the ordered feed once, rather than fetching and decoding the
    /// entire repository after each automatic capture. Full refresh remains the
    /// explicit load/recovery path; ordinary inserts do not republish the trash.
    private func insertCommittedCaptures(_ records: [Capture]) {
        guard !records.isEmpty else { return }
        func precedes(_ lhs: Capture, _ rhs: Capture) -> Bool {
            lhs.capturedAt == rhs.capturedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.capturedAt > rhs.capturedAt
        }
        let incoming = records.sorted(by: precedes)
        var merged: [Capture] = []
        merged.reserveCapacity(captures.count + incoming.count)
        var currentIndex = 0
        var incomingIndex = 0
        while currentIndex < captures.count, incomingIndex < incoming.count {
            if precedes(incoming[incomingIndex], captures[currentIndex]) {
                merged.append(incoming[incomingIndex])
                incomingIndex += 1
            } else {
                merged.append(captures[currentIndex])
                currentIndex += 1
            }
        }
        merged.append(contentsOf: captures[currentIndex...])
        merged.append(contentsOf: incoming[incomingIndex...])
        captures = merged
    }

    var archiveRoot: URL { root.appendingPathComponent("Archive", isDirectory: true) }

    var explorerRootURL: URL { root }
    func explorerFolderURL(project: String?) throws -> URL { try projectArchive.folderURL(project: project) }
    func explorerDayURL(project: String?, day: String) throws -> URL { try projectArchive.dayURL(project: project, day: day) }
    func explorerFileURL(for capture: Capture) -> URL? { managedURL(for: capture) }
    func explorerProject(for capture: Capture) -> String? {
        projectArchive.effectiveProject(for: capture, records: captures + trashedCaptures)
    }
    func explorerDocuments(project: String? = nil, unfiledOnly: Bool = false) throws -> [ProjectArchiveDay] {
        try projectArchive.documents(records: captures, project: project, unfiledOnly: unfiledOnly)
    }
    /// Explicit maintenance retries failed moves without changing source files.
    func synchronizeExplorer() { synchronizeArchive(captures + trashedCaptures) }

    func prepareArchiveFolder(for capture: Capture? = nil) throws -> URL {
        try requireManagementReady()
        if let capture {
            try requireCurrent(capture)
            try archive.synchronize(capture)
            guard let url = archiveURL(for: capture) else { throw CaptureStoreError.invalidManagedPath }
            return url
        }
        return try archive.ensureDirectory("Archive")
    }

    /// Finder opens the current saved files, independent of receipt sidecars
    /// and the historical source path from which a file was imported.
    func localArchiveFolderURL(for capture: Capture? = nil) throws -> URL {
        guard let capture else { return try archive.rootFolderURL() }
        try requireCurrent(capture)
        if capture.attachmentRelativePath != nil {
            guard let file = managedURL(for: capture) else {
                throw CaptureStoreError.invalidOriginal("The saved original is unavailable. Its capture details are still kept.")
            }
            return file.deletingLastPathComponent()
        }
        return try archive.ensureDirectory(ProjectFileArchive.dayRelativePath(
            project: explorerProject(for: capture), day: capture.captureDay))
    }

    func archiveURL(for capture: Capture) -> URL? {
        guard let path = try? DailyArchive.captureRelativePath(id: capture.id, capturedAt: capture.capturedAt,
            captureDay: capture.captureDay, utcOffset: capture.captureUTCOffsetSeconds) else { return nil }
        return try? safeURL(path)
    }

    func managedURL(for capture: Capture) -> URL? {
        guard let relative = capture.attachmentRelativePath,
              isOwnedOriginalPath(relative, id: capture.id, capturedAt: capture.capturedAt,
                  captureDay: capture.captureDay, utcOffset: capture.captureUTCOffsetSeconds,
                  filename: capture.originalFilename ?? "", kind: capture.kind),
              let url = try? safeURL(relative), (try? OriginalFileStorage.validateRegularFile(url)) != nil else { return nil }
        return url
    }

    func previewURL(for capture: Capture) -> URL? {
        guard let relative = capture.thumbnailRelativePath,
              relative == "Previews/\(capture.id.uuidString)/thumbnail.png" else { return nil }
        return try? safeURL(relative)
    }

    private func isOwnedOriginalPath(_ relative: String, id: UUID, capturedAt: Date,
                                    captureDay: String, utcOffset: Int, filename: String, kind: CaptureKind? = nil) -> Bool {
        let legacy = "Originals/\(id.uuidString)/\(CaptureClassifier.storageFilename(filename))"
        let current = try? DailyArchive.originalRelativePath(id: id, capturedAt: capturedAt,
            captureDay: captureDay, utcOffset: utcOffset, filename: filename)
        return relative == legacy || relative == current || kind.map {
            ProjectFileArchive.ownsOriginal(relative, id: id, day: captureDay, kind: $0, filename: filename)
        } == true
    }

    private func safeURL(_ relative: String) throws -> URL { try archive.safeURL(relative) }

    /// Hover admission is memory-only. The actual drop revalidates the durable
    /// archive state before importing or changing an existing receipt.
    func canAttach(to task: Capture) -> Bool {
        allowsAttachmentsForCurrentRecord(task) && containsCurrentCapture(task)
    }

    private func allowsAttachmentsForCurrentRecord(_ task: Capture) -> Bool {
        task.isTask && task.parentTaskID == nil && task.deletedAt == nil
            && !hasPendingManagementRecovery && !requiresRestoreRecovery
            && !pendingRemovalIDs.contains(task.id) && workspace.allowsNewAttachments(to: task)
    }

    var attachmentMenuTasks: [Capture] {
        captures.filter { !$0.isCompleted && allowsAttachmentsForCurrentRecord($0) }
    }

    func validateAttachmentDestination(_ task: Capture?) throws {
        try requireAttachmentParent(task)
        if let task, !workspace.allowsNewAttachments(to: task) {
            throw CaptureStoreError.invalidOriginal("Choose an active task or restore its archived task or project first.")
        }
    }

    /// Excludes the task's original: that content stays on the task itself.
    func attachments(for task: Capture, includingTrashed: Bool = false) -> [Capture] {
        let live = liveAttachmentIndex.children(of: task.id) { captures }
        guard includingTrashed else { return live }
        let trash = trashAttachmentIndex.children(of: task.id) { trashedCaptures }
        return CaptureAttachmentIndex.merge(live, trash)
    }

    /// Every existing-record parent change, including transaction rollback,
    /// goes through this boundary. Published observers may query synchronously
    /// before the setter finishes, so invalidate again after it returns.
    func setAttachmentParent(of capture: Capture, to parentID: UUID?) {
        guard capture.parentTaskID != parentID else { return }
        liveAttachmentIndex.invalidate()
        trashAttachmentIndex.invalidate()
        capture.setParentTaskID(parentID)
        liveAttachmentIndex.invalidate()
        trashAttachmentIndex.invalidate()
    }

    /// Callers cancel preview/index/reminder jobs for these records before removing a task.
    func captureFamily(for capture: Capture, includingTrashed: Bool = false) -> [Capture] {
        [capture] + attachments(for: capture, includingTrashed: includingTrashed)
    }

    /// Attach an existing receipt without recopying its file or changing source history.
    /// Moving an existing task attachment requires explicit detachment first.
    func attachCapture(_ capture: Capture, to task: Capture) throws {
        try requireCurrent(capture)
        try validateAttachmentDestination(task)
        guard !capture.isTask, capture.id != task.id, capture.parentTaskID == nil else {
            throw CaptureStoreError.invalidOriginal("Choose an independent capture to attach to this task.")
        }
        let previous = (capture.parentTaskID, capture.projectName, capture.updatedAt)
        setAttachmentParent(of: capture, to: task.id)
        if capture.projectName == nil { capture.projectName = task.projectName }
        capture.updatedAt = Date()
        do { try failureInjector?(.beforeMetadataSave); try persist(capture); objectWillChange.send() }
        catch {
            setAttachmentParent(of: capture, to: previous.0)
            capture.projectName = previous.1
            capture.updatedAt = previous.2
            throw error
        }
    }

    private func requireAttachmentParent(_ task: Capture?) throws {
        try requireManagementReady()
        guard let task else { return }
        try requireCurrent(task)
        guard task.isTask, task.parentTaskID == nil else {
            throw CaptureStoreError.invalidOriginal("Choose an existing task before adding attachments.")
        }
    }

    private func requireCurrent(_ capture: Capture) throws {
        try requireManagementReady()
        guard capture.deletedAt == nil, captures.contains(where: { $0 === capture }), !pendingRemovalIDs.contains(capture.id) else {
            throw CaptureStoreError.invalidOriginal("This capture is no longer in the current archive.")
        }
    }

    /// A restored revision may already use the largest representable value.
    /// Never wrap and reuse an old notification occurrence, or partly mutate
    /// a task family before discovering that one member cannot advance.
    private func requireReminderRevisionAdvance(_ capture: Capture) throws {
        guard capture.reminderRevision < Int.max else {
            throw CaptureStoreError.invalidOriginal("This capture's reminder state cannot be updated safely.")
        }
    }

    private func requireTrashed(_ capture: Capture) throws {
        try requireManagementReady()
        guard capture.deletedAt != nil, trashedCaptures.contains(where: { $0 === capture }),
              !pendingRemovalIDs.contains(capture.id) else {
            throw CaptureStoreError.invalidOriginal("This capture is no longer in Recently Deleted.")
        }
    }

    /// Recovery runs before import recovery. A retained intent blocks any import
    /// receipt with the same ID even when file cleanup needs another retry.
    private func recoverPendingRemovals() throws {
        let directory = try safeURL("Deletions")
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        pendingRemovalIDs = Set(urls.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
        for url in urls {
            do {
                _ = try safeURL("Deletions/\(url.lastPathComponent)")
                try OriginalFileStorage.validateRegularFile(url)
                let journal = try JSONDecoder().decode(CaptureRemovalJournal.self, from: LocalMetadataReader.read(url, maximumBytes: Self.maximumRemovalJournalBytes))
                guard url.lastPathComponent == "\(journal.id.uuidString).json" else { throw CaptureStoreError.invalidManagedPath }
                _ = try journal.ownedPaths()
                if (captures + trashedCaptures).contains(where: { $0.id == journal.id }) {
                    // A crash before metadata commit leaves every file intact.
                    try FileManager.default.removeItem(at: url)
                    pendingRemovalIDs.remove(journal.id)
                } else {
                    try finishRemoval(journal, journalURL: url)
                }
            } catch {
                let warning = "A capture removal could not finish safely. Its remaining local files were preserved for retry. \(error.localizedDescription)"
                self.error = [self.error, warning].compactMap { $0 }.joined(separator: "\n")
            }
        }
    }

    private func finishRemoval(_ journal: CaptureRemovalJournal, journalURL: URL) throws {
        // A committed removal may have been interrupted before refreshing its
        // shared daily document. Retain the journal until that view is current.
        let removed = Capture(id: journal.id, capturedAt: journal.capturedAt,
            timeZone: TimeZone(secondsFromGMT: journal.utcOffset) ?? .gmt,
            kind: journal.kindRaw.flatMap(CaptureKind.init(rawValue:)) ?? .text, title: "Removed capture",
            captureDay: journal.captureDay, captureUTCOffsetSeconds: journal.utcOffset)
        removed.projectName = journal.projectName
        try projectArchive.synchronize([removed], records: captures + trashedCaptures, removingIDs: [journal.id]) { _ in }
        var firstFailure: Error?
        for relative in try journal.ownedPaths() {
            do {
                try validateRemovalPath(relative)
                let url = try safeURL(relative)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } catch { if firstFailure == nil { firstFailure = error } }
        }
        if let firstFailure { throw firstFailure }
        _ = try safeURL("Deletions/\(journal.id.uuidString).json")
        try FileManager.default.removeItem(at: journalURL)
        pendingRemovalIDs.remove(journal.id)
    }

    private func validateRemovalPath(_ relative: String) throws {
        let url = try safeURL(relative)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return }
        if relative.hasPrefix("Imports/") || relative.hasPrefix("ExplorerMoves/")
            || relative.hasPrefix("Projects/") || relative.hasPrefix("Unfiled/") || relative.hasPrefix(".Recently Deleted/") {
            try OriginalFileStorage.validateRegularFile(url)
        } else if !directory.boolValue {
            // A file obstructing an owned folder is not a normal DaBin object.
            throw CaptureStoreError.invalidManagedPath
        }
    }

    private func synchronizeArchive(_ records: [Capture], removed: [Capture] = []) {
        guard managementReadyForMaintenance() else { return }
        let changedIDs = Set(records.map(\.id))
        let children = (captures + trashedCaptures).filter { $0.parentTaskID.map(changedIDs.contains) == true }
        let changed = Array(Dictionary((records + children).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest }).values)
        let all = Array(Dictionary((captures + trashedCaptures + changed).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest }).values)
        var explorerFailures = projectArchive.synchronizeResults(changed + removed, records: all, removingIDs: Set(removed.map(\.id))) {
            try self.repository.save([$0])
        }
        // An attached record's former scope can depend on its parent's old
        // receipt. Keep that parent receipt until every expanded child's export
        // succeeds, even when the parent's own project/day writes succeeded.
        for child in changed {
            guard let parentID = child.parentTaskID, changedIDs.contains(parentID),
                  let failure = explorerFailures[child.id] else { continue }
            if explorerFailures[parentID] == nil { explorerFailures[parentID] = failure }
        }
        for capture in changed {
            do {
                if let explorerFailure = explorerFailures[capture.id] { throw CaptureStoreError.invalidOriginal(explorerFailure) }
                try archive.synchronize(capture)
                archiveFailures.removeValue(forKey: capture.id)
                pendingArchiveRepairIDs.remove(capture.id)
            }
            catch { archiveFailures[capture.id] = error.localizedDescription }
        }
        if let explorerFailure = removed.compactMap({ explorerFailures[$0.id] }).first {
            error = "The capture was removed. Its daily document could not be refreshed. \(explorerFailure)"
        }
        if let previous = lastArchiveWarning, let current = error {
            let remaining = current.replacingOccurrences(of: previous, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            error = remaining.isEmpty ? nil : remaining
        }
        lastArchiveWarning = nil
        if let first = archiveFailures.values.first {
            let warning = "Saved locally. \(archiveFailures.count) capture folder(s) could not be refreshed and will be retried when DaBin opens. \(first)"
            lastArchiveWarning = warning
            error = [error, warning].compactMap { $0 }.joined(separator: "\n")
        }
    }

    private func writeJournal(_ journal: ImportJournal, at url: URL) throws {
        let bytes = try JSONEncoder().encode(journal)
        guard bytes.count <= Self.maximumImportJournalBytes else {
            throw CaptureStoreError.invalidOriginal("The import recovery receipt exceeds the supported 16 MiB metadata limit. The source file was not changed.")
        }
        try bytes.write(to: url, options: .atomic)
    }

    private func model(for journal: ImportJournal) -> Capture {
        let origin = CaptureOrigin.resolvedRaw(journal.captureOriginRaw, fromWatchedExportFolder: journal.fromWatchedExportFolder)
        let capture = Capture(id: journal.id, capturedAt: journal.capturedAt,
                              timeZone: TimeZone(identifier: journal.timeZoneID) ?? TimeZone(secondsFromGMT: journal.utcOffset) ?? TimeZone(secondsFromGMT: 0)!,
                              kind: journal.kind, attachmentRelativePath: journal.relativePath,
                              originalFilename: journal.originalFilename, contentType: journal.contentType,
                              byteCount: journal.byteCount, title: journal.originalFilename,
                              captureDay: journal.captureDay, captureTimeZoneID: journal.timeZoneID,
                              captureUTCOffsetSeconds: journal.utcOffset,
                              sourceFilePath: journal.sourceFilePath, sourceURL: journal.sourceURL,
                              receipt: CaptureReceiptContext(
                                origin: CaptureOrigin(rawValue: origin) ?? .manual,
                                automaticActionID: journal.automaticActionID,
                                sourceApplicationName: journal.sourceApplicationName,
                                sourceApplicationBundleIdentifier: journal.sourceApplicationBundleIdentifier),
                              parentTaskID: journal.parentTaskID, aiWork: journal.aiWork)
        capture.projectName = normalizedProjectName(journal.projectName)
        if let voice = journal.voiceMetadata {
            capture.setVoiceMetadata(voice)
            capture.title = journal.voiceTitle?.isEmpty == false ? journal.voiceTitle! : "Voice caption"
            capture.indexedText = voice.searchIndexText
            capture.previewState = "ready"
        }
        return capture
    }

    private func cleanupCompleted(_ journal: ImportJournal, journalURL: URL) {
        if let staging = try? safeURL("Staging/\(journal.id.uuidString)") {
            try? removeEmptyImportStage(staging)
        }
        try? FileManager.default.removeItem(at: journalURL)
    }

    private func removeEmptyImportStage(_ directory: URL) throws {
        // Remove only the empty staging directory. A concurrent sibling file
        // or an unknown file left by a prior interruption remains untouched.
        guard directory.path.withCString({ Darwin.rmdir($0) }) == 0 || errno == ENOENT else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func compensateOwnedImport(_ journal: ImportJournal, journalURL: URL,
                                       publishedJournal: Bool, ownedStage: OriginalFileStorage.Identity,
                                       verifiedOriginal: OriginalFileStorage.VerifiedFile?, movedOriginal: Bool) {
        let manager = FileManager.default
        do {
            if publishedJournal {
                // A later launch must not commit an import whose rollback was
                // interrupted. Leave its receipt until all owned cleanup succeeds.
                var aborted = journal
                aborted.phase = "aborted"
                aborted.byteCount = nil
                aborted.sha256 = nil
                try writeJournal(aborted, at: journalURL)
            }
            let stage = try safeURL("Staging/\(journal.id.uuidString)")
            if let currentStage = try OriginalFileStorage.identityIfPresent(stage, directory: true) {
                guard currentStage == ownedStage else { throw CaptureStoreError.invalidManagedPath }
                if !movedOriginal {
                    let stagedFile = try safeURL(journal.stagingRelativePath)
                    try removeFailedImportFile(stagedFile, matching: verifiedOriginal)
                }
                try removeEmptyImportStage(stage)
            }
            if movedOriginal {
                let original = try safeURL(journal.relativePath)
                try removeFailedImportFile(original, matching: verifiedOriginal)
            }
            if publishedJournal { try manager.removeItem(at: journalURL) }
        } catch {
            self.error = "An interrupted import was preserved for recovery. Your existing captures are unchanged."
        }
    }

    private func removeFailedImportFile(_ url: URL, matching expected: OriginalFileStorage.VerifiedFile?) throws {
        guard let found = try OriginalFileStorage.identityIfPresent(url) else { return }
        guard let expected, found == expected.identity, try OriginalFileStorage.verifyWithIdentity(url) == expected,
              try OriginalFileStorage.identityIfPresent(url) == found else {
            throw CaptureStoreError.importVerificationFailed
        }
        try FileManager.default.removeItem(at: url)
    }

    private func recoverInterruptedImports() throws -> Bool {
        let manager = FileManager.default
        let journalFiles = try manager.contentsOfDirectory(at: root.appendingPathComponent("Imports"),
                                                            includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        var warnings: [String] = []
        var recoveredNewImports = false
        for journalURL in journalFiles {
            do {
                if let id = UUID(uuidString: journalURL.deletingPathExtension().lastPathComponent), pendingRemovalIDs.contains(id) {
                    warnings.append("A pending removal blocks recovery of the deleted capture's import receipt.")
                    continue
                }
                try OriginalFileStorage.validateRegularFile(journalURL)
                let journal = try JSONDecoder().decode(ImportJournal.self, from: LocalMetadataReader.read(journalURL, maximumBytes: Self.maximumImportJournalBytes))
                // Treat journal paths as untrusted persisted input; IDs bind ownership and filenames.
                guard journalURL.lastPathComponent == "\(journal.id.uuidString).json",
                      journal.captureOriginRaw.map({ CaptureOrigin(rawValue: $0) != nil }) ?? true,
                      !(journal.captureOriginRaw.flatMap(CaptureOrigin.init(rawValue:))?.isAutomatic ?? false)
                        || journal.automaticActionID != nil,
                      isOwnedOriginalPath(journal.relativePath, id: journal.id, capturedAt: journal.capturedAt,
                          captureDay: journal.captureDay, utcOffset: journal.utcOffset, filename: journal.originalFilename, kind: journal.kind),
                      journal.stagingRelativePath == "Staging/\(journal.id.uuidString)/\(CaptureClassifier.storageFilename(journal.originalFilename))" else {
                    throw CaptureStoreError.invalidManagedPath
                }
                guard journal.phase != "aborted" else {
                    warnings.append("A canceled import could not finish cleanup. Its remaining files were preserved.")
                    continue
                }
                let original = try safeURL(journal.relativePath)
                let staging = try safeURL(journal.stagingRelativePath)
                if let capture = (captures + trashedCaptures).first(where: { $0.id == journal.id }) {
                    guard let managed = managedURL(for: capture) else { throw CaptureStoreError.importVerificationFailed }
                    // Explorer may have committed its verified project path
                    // before interruption left this older import receipt behind.
                    if capture.attachmentRelativePath != journal.relativePath {
                        let verification = try OriginalFileStorage.verify(managed)
                        guard verification.byteCount == journal.byteCount, verification.sha256 == journal.sha256 else {
                            throw CaptureStoreError.importVerificationFailed
                        }
                    }
                    cleanupCompleted(journal, journalURL: journalURL)
                    continue
                }
                if let aiWork = journal.aiWork, aiWork.isValid, aiWork.captureID == journal.id,
                   journal.phase == "receiving", !manager.fileExists(atPath: original.path),
                   !manager.fileExists(atPath: staging.path) {
                    let directory = staging.deletingLastPathComponent()
                    if manager.fileExists(atPath: directory.path) {
                        guard try manager.contentsOfDirectory(atPath: directory.path).isEmpty else {
                            throw CaptureStoreError.importVerificationFailed
                        }
                        try manager.removeItem(at: directory)
                    }
                    try manager.removeItem(at: journalURL)
                    continue
                }
                guard let expectedSize = journal.byteCount, let expectedHash = journal.sha256 else {
                    warnings.append("An incomplete import remains in Staging; its bytes have been preserved.")
                    continue
                }
                let hasOriginal = manager.fileExists(atPath: original.path)
                let hasStaging = manager.fileExists(atPath: staging.path)
                // A move on the archive volume cannot leave both files.
                // Matching bytes alone do not make a destination collision ours.
                guard !(hasOriginal && hasStaging) else { throw CaptureStoreError.importVerificationFailed }
                let candidate = hasOriginal ? original : staging
                let verification = try OriginalFileStorage.verify(candidate)
                guard verification.byteCount == expectedSize, verification.sha256 == expectedHash else {
                    throw CaptureStoreError.importVerificationFailed
                }
                if candidate == staging {
                    try archive.ensureDirectory((journal.relativePath as NSString).deletingLastPathComponent)
                    try manager.moveItem(at: staging, to: original)
                }
                let capture = model(for: journal)
                try persist(capture)
                captures.append(capture)
                recoveredNewImports = true
                cleanupCompleted(journal, journalURL: journalURL)
            } catch {
                warnings.append("An interrupted import could not be recovered automatically. Its files were preserved. \(error.localizedDescription)")
            }
        }
        // Unknown files are never deleted. They may be the only surviving copy after an interrupted import.
        let remainingJournalIDs = Set((try manager.contentsOfDirectory(at: root.appendingPathComponent("Imports"), includingPropertiesForKeys: nil)).map { $0.deletingPathExtension().lastPathComponent })
        for directory in ["Staging", "Originals"] {
            let children = try manager.contentsOfDirectory(at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil)
            guard !children.isEmpty else { continue }
            let savedIDs = directory == "Originals" ? Set((captures + trashedCaptures).map { $0.id.uuidString }) : []
            let hasUnclaimedFile = children.contains {
                !remainingJournalIDs.contains($0.lastPathComponent) && !savedIDs.contains($0.lastPathComponent)
            }
            if hasUnclaimedFile {
                warnings.append("Unclaimed files in \(directory) were preserved for manual recovery.")
            }
        }
        if !warnings.isEmpty { error = [error, warnings.joined(separator: "\n")].compactMap { $0 }.joined(separator: "\n") }
        return recoveredNewImports
    }
}
