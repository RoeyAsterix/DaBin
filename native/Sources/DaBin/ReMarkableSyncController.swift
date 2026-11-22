import AppKit
import Combine
import Foundation

/// A read-only bridge from a user-granted local library into ordinary DaBin
/// captures. It owns permission/lifecycle, source identity and reconciliation;
/// the reader renders files, and CaptureStore owns durable originals.
@MainActor final class ReMarkableSyncController: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var isSyncing = false
    @Published private(set) var folderURL: URL?
    @Published private(set) var status = "Not connected"
    @Published private(set) var error: String?
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var importedCount = 0
    @Published var selectedProject: String? {
        didSet { defaults?.set(selectedProject, forKey: Self.projectKey) }
    }
    var onWillUpdate: (@MainActor (Capture) async -> Void)?
    var onDidUpdate: (@MainActor ([Capture]) -> Void)?

    private static let bookmarkKey = "DaBin.reMarkable.libraryBookmark"
    private static let namespaceKey = "DaBin.reMarkable.libraryNamespace"
    private static let projectKey = "DaBin.reMarkable.project"
    private static let resourceKey = "DaBin.reMarkable.directoryResource"
    private let store: CaptureStore
    private let defaults: UserDefaults?
    private var namespace: String?
    private var hasScope = false
    private var scopeURL: URL?
    private var started = false
    private var generation: UInt64 = 0
    private var observation: ReMarkableDirectoryObservation?
    private var activationObserver: NSObjectProtocol?
    private var worker: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var resyncRequested = false

    init(store: CaptureStore, defaults: UserDefaults? = nil) {
        self.store = store; self.defaults = defaults
        selectedProject = defaults?.string(forKey: Self.projectKey)
    }

    deinit {
        worker?.cancel(); debounce?.cancel()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        if hasScope, let scopeURL { scopeURL.stopAccessingSecurityScopedResource() }
    }

    /// Construction is inert so fixtures never discover a personal library.
    func start() {
        guard !started else { return }
        started = true
        do {
            try ReMarkableSyncStaging.pruneAbandoned(archiveRoot: store.root)
            guard let bookmark = defaults?.data(forKey: Self.bookmarkKey) else { return }
            var stale = false
            let folder = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                relativeTo: nil, bookmarkDataIsStale: &stale)
            try establish(folder: folder, savedNamespace: defaults?.string(forKey: Self.namespaceKey), saveBookmark: stale)
        } catch { stopRuntime(); self.error = "Reconnect your reMarkable folder to restore access. \(error.localizedDescription)"; status = "Access needed" }
    }

    func connect(folder: URL) throws {
        guard folder.isFileURL else { throw CaptureStoreError.invalidManagedPath }
        try ReMarkableSyncStaging.pruneAbandoned(archiveRoot: store.root)
        try establish(folder: folder, savedNamespace: nil, saveBookmark: true)
        started = true
    }

    func disconnect() {
        stopRuntime()
        defaults?.removeObject(forKey: Self.bookmarkKey)
        defaults?.removeObject(forKey: Self.namespaceKey)
        defaults?.removeObject(forKey: Self.resourceKey)
        namespace = nil; folderURL = nil; isConnected = false
        importedCount = 0; lastSyncedAt = nil; error = nil; status = "Not connected"
    }

    func stop() { stopRuntime(); started = false }

    func syncNow() {
        guard isConnected, let folder = folderURL, let namespace else { return }
        guard worker == nil else { resyncRequested = true; return }
        debounce?.cancel(); debounce = nil
        isSyncing = true; error = nil; status = "Checking notebooks…"
        let token = generation
        worker = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performSync(folder: folder, library: namespace, token: token)
            guard self.generation == token else { return }
            self.worker = nil; self.isSyncing = false
            if self.resyncRequested { self.resyncRequested = false; self.syncNow() }
        }
    }

    func waitForSync() async { while let current = worker { await current.value } }

    private func establish(folder: URL, savedNamespace: String?, saveBookmark: Bool) throws {
        // Validate the candidate and create its bookmark while the current
        // observer and library grant are still available.
        let candidateHasScope = folder.startAccessingSecurityScopedResource()
        let candidateNamespace: String
        do {
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  FileManager.default.isReadableFile(atPath: folder.path) else {
                throw CaptureStoreError.invalidOriginal("Choose a readable reMarkable library or PDF export folder.")
            }
            let resource = ReMarkableSyncPersistence.namespace(for: folder)
            if let savedNamespace {
                candidateNamespace = savedNamespace
            } else if folderURL?.standardizedFileURL == folder.standardizedFileURL ||
                        resource == defaults?.string(forKey: Self.resourceKey) {
                candidateNamespace = namespace ?? defaults?.string(forKey: Self.namespaceKey) ?? resource
            } else {
                candidateNamespace = resource
            }
            if saveBookmark, let defaults {
                let bookmark = try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil, relativeTo: nil)
                defaults.set(bookmark, forKey: Self.bookmarkKey)
                defaults.set(candidateNamespace, forKey: Self.namespaceKey)
                defaults.set(resource, forKey: Self.resourceKey)
            }
        } catch {
            if candidateHasScope { folder.stopAccessingSecurityScopedResource() }
            throw error
        }

        stopRuntime()
        hasScope = candidateHasScope
        scopeURL = folder
        // Preserve the URL carrying the grant. Standardization is for identity comparisons only.
        folderURL = folder
        namespace = candidateNamespace
        isConnected = true; error = nil; status = "Connected"
        observation = ReMarkableDirectoryObservation(folder: folder) { [weak self] in self?.scheduleSync() }
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.scheduleSync() } }
        syncNow()
    }

    private func stopRuntime() {
        generation &+= 1
        debounce?.cancel(); debounce = nil
        worker?.cancel(); worker = nil
        observation?.stop(); observation = nil
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        if hasScope, let scopeURL { scopeURL.stopAccessingSecurityScopedResource() }
        scopeURL = nil; hasScope = false; isSyncing = false; isConnected = false; resyncRequested = false
    }

    private func scheduleSync() {
        guard isConnected else { return }
        debounce?.cancel()
        debounce = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard !Task.isCancelled else { return }; self?.syncNow()
        }
    }

    private nonisolated static func inBackground<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility) { try Task.checkCancellation(); return try body() }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func performSync(folder: URL, library: String, token: UInt64) async {
        let current = { [weak self] in self?.generation == token && self?.isConnected == true && !Task.isCancelled }
        let workerScope = folder.startAccessingSecurityScopedResource()
        var staging: URL?
        defer {
            if let staging { ReMarkableSyncStaging.finish(staging) }
            if workerScope { folder.stopAccessingSecurityScopedResource() }
        }
        do {
            let snapshot = try await Self.inBackground { try ReMarkableLibrary.scan(root: folder) }
            guard current() else { return }
            var manifest = try ReMarkableSyncPersistence.load(root: store.root, library: library)
            var warnings: [String] = []
            var warningKeys = Set<String>()
            let appendWarning: (String) -> Void = { value in
                let text = String(value.prefix(4_000))
                guard warnings.count < 100, warningKeys.insert(text).inserted else { return }
                warnings.append(text)
            }
            for warning in snapshot.warnings { appendWarning(warning) }
            if observation?.isWatching != true {
                appendWarning("Automatic folder watching is unavailable. Use Sync now to refresh notebooks.")
            }
            var saved = 0
            let work = try ReMarkableSyncStaging.makeWorkFolder(archiveRoot: store.root)
            staging = work
            for (index, notebook) in snapshot.notebooks.enumerated() {
                guard current() else { return }
                let marker = ReMarkableSyncPersistence.marker(library: library, notebookID: notebook.id)
                var entry = manifest.entries[notebook.id]
                let existing: Capture?
                if let entry {
                    // A committed receipt is authoritative. Another copy with
                    // the same provenance cannot undo a removal tombstone.
                    existing = store.currentCapture(id: entry.captureID)
                        ?? store.trashedCaptures.first { $0.id == entry.captureID }
                } else {
                    let candidates = (store.captures + store.trashedCaptures).filter { $0.sourceURL == marker }
                    existing = candidates.first { $0.parentTaskID == nil } ?? candidates.first
                }
                if let existing, existing.sourceURL != marker {
                    throw CaptureStoreError.invalidOriginal("A reMarkable sync receipt points to another notebook. The saved captures were preserved.")
                }
                if entry != nil, existing == nil { continue } // A user-deleted notebook stays removed.
                if let existing, existing.deletedAt != nil {
                    if entry == nil {
                        // Backups can contain an older PDF. Keep its removal identity
                        // and leave the version unknown until sync copies the source.
                        manifest.entries[notebook.id] = ReMarkableSyncEntry(captureID: existing.id, fingerprint: "")
                        try ReMarkableSyncPersistence.save(manifest, root: store.root, library: library)
                    }
                    continue
                }
                if entry?.fingerprint == notebook.fingerprint { saved += 1; continue }
                var quiesced: Capture?
                var importing = false
                var importProject: String?
                defer {
                    if let quiesced, store.containsCurrentCapture(quiesced) { onDidUpdate?([quiesced]) }
                }
                do {
                    status = "Syncing notebook \(index + 1) of \(snapshot.notebooks.count)…"
                    let output = work.appendingPathComponent(UUID().uuidString + ".pdf")
                    defer { try? FileManager.default.removeItem(at: output) }
                    let result = try await Self.inBackground {
                        try ReMarkableLibrary.render(notebook: notebook, to: output)
                    }
                    guard current() else { return }
                    for warning in result.warnings { appendWarning(warning) }
                    let capture: Capture
                    if let existing {
                        await onWillUpdate?(existing)
                        quiesced = existing
                        guard current(), store.containsCurrentCapture(existing) else { continue }
                        try await store.replaceReMarkablePDF(result.url, for: existing, title: notebook.title, commitGuard: current)
                        capture = existing
                    } else {
                        let project = selectedProject
                        importProject = project; importing = true
                        capture = try await store.importFile(result.url, at: notebook.createdAt ?? notebook.modifiedAt,
                            originalName: "Notebook.pdf", source: CaptureSource(filePath: nil, url: marker),
                            receipt: CaptureReceiptContext(origin: .manual, automaticActionID: nil,
                                sourceApplicationName: "reMarkable", sourceApplicationBundleIdentifier: "com.remarkable.desktop"),
                            projectName: project, commitGuard: { [weak self] in
                                current() && self?.selectedProject == project
                            })
                        quiesced = capture
                        capture.title = String(notebook.title.prefix(2_000)); capture.hasCustomTitle = false
                        try store.save(captures: [capture])
                    }
                    // Notify immediately: later cancellation or a receipt-write
                    // failure must not strand an already committed preview.
                    onDidUpdate?([capture]); quiesced = nil
                    entry = ReMarkableSyncEntry(captureID: capture.id, fingerprint: notebook.fingerprint)
                    manifest.entries[notebook.id] = entry
                    try ReMarkableSyncPersistence.save(manifest, root: store.root, library: library)
                    saved += 1
                } catch {
                    guard current() else { return }
                    if importing, selectedProject != importProject { resyncRequested = true }
                    appendWarning("\(notebook.title): \(error.localizedDescription)")
                }
            }
            guard current() else { return }
            importedCount = saved
            lastSyncedAt = Date()
            error = warnings.isEmpty ? nil : warnings.prefix(5).joined(separator: "\n")
            status = saved == 1 ? "1 notebook up to date" : "\(saved) notebooks up to date"
            if !warnings.isEmpty { status += " · Review sync details" }
        } catch {
            guard current() else { return }
            self.error = error.localizedDescription; status = "Could not sync notebooks"
        }
    }
}
