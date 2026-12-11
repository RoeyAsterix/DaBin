import Combine
import CryptoKit
import Foundation

/// A folder grant alone never enables importing. Only a confirmed watch has a
/// destination and an initial inventory. New revisions are caught up on launch.
@MainActor
final class AIExportWatchController: ObservableObject {
    private struct Watch: Codable {
        let id: UUID
        let link: UUID
        var project: String
        var seen: [String: AIExportWatchFiles.Stamp]
    }

    private final class Session {
        let access: AIToolExportFolders.Access
        let directory: AIExportWatchFiles.Directory
        var events: CodexHistoryObservation?
        var work: Task<Void, Never>?
        var scanAgain = false

        init(access: AIToolExportFolders.Access) throws {
            self.access = access
            directory = try AIExportWatchFiles.Directory(access.url)
        }
    }

    private static let key = "DaBin.aiTools.exportWatches.v1"
    private static let destinationKey = "DaBin.aiTools.exportDestinationIDs.v1"
    private var destinations: [String: [UUID]]
    private let folders: AIToolExportFolders
    private let store: CaptureStore
    private let defaults: UserDefaults?
    @Published private var watches: [String: Watch]
    @Published private var issues: [String: String] = [:]
    @Published private(set) var activeImports = 0
    var onImport: (([Capture]) -> Void)?
    var onSelectedImport: ((Capture) -> Void)?
    var onSelectedActivity: (([Capture], Date) -> Void)?
    var isProjectAvailable: ((String) -> Bool)?
    private var sessions: [AIToolProvider: Session] = [:]
    private var inFlight: [UUID: Task<Bool, Error>] = [:]
    private var lifetime = UUID()

    init(folders: AIToolExportFolders, store: CaptureStore, defaults: UserDefaults?) {
        self.folders = folders
        self.store = store
        self.defaults = defaults
        destinations = defaults?.data(forKey: Self.destinationKey).flatMap { try? JSONDecoder().decode([String: [UUID]].self, from: $0) } ?? [:]
        watches = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Watch].self, from: $0) } ?? [:]
        folders.onLinkChanged = { [weak self] provider in try? self?.disable(provider) }
    }

    func project(for provider: AIToolProvider) -> String? { watches[provider.rawValue]?.project }
    func issue(for provider: AIToolProvider) -> String? { issues[provider.rawValue] }

    func start() {
        for provider in folders.connectedProviders where sessions[provider] == nil {
            guard let watch = watches[provider.rawValue], watch.link == folders.id(for: provider) else { continue }
            do { try attach(provider) } catch { issues[provider.rawValue] = error.localizedDescription }
        }
    }

    func stop() {
        lifetime = UUID()
        for provider in Array(sessions.keys) { detach(provider) }
    }

    func projectRenamed(from oldName: String, to newName: String) {
        guard oldName != newName else { return }
        if let old = destinations.removeValue(forKey: oldName) {
            // A merge keeps both prior identities, so already imported files in
            // either project remain recognised when the next export arrives.
            let current = destinations[newName] ?? []
            destinations[newName] = current + old.filter { !current.contains($0) }
            persistDestinations()
        }
        for provider in folders.connectedProviders where project(for: provider) == oldName {
            detach(provider)
            watches[provider.rawValue]?.project = newName
            do { try persist(); try attach(provider) } catch { issues[provider.rawValue] = error.localizedDescription }
        }
    }

    func projectRemoved(_ name: String) {
        destinations.removeValue(forKey: name)
        persistDestinations()
        for provider in folders.connectedProviders where project(for: provider) == name { try? disable(provider) }
    }

    func validateFolder(_ folder: URL) throws {
        try AIExportWatchFiles.checkScope(folder, archive: store.root)
    }

    func preview(_ provider: AIToolProvider) async throws -> [String] {
        let link = folders.id(for: provider)
        return try await folders.withFolder(for: provider) { folder in
            try validateFolder(folder)
            let directory = try AIExportWatchFiles.Directory(folder)
            let names = try await offMain { try directory.files().keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
            guard folders.id(for: provider) == link, directory.isCurrent else { throw CancellationError() }
            return names
        }
    }

    func enable(_ provider: AIToolProvider, project: String) async throws {
        guard let link = folders.id(for: provider), available(project) else {
            throw CaptureStoreError.invalidOriginal("Choose a connected folder and an active project.")
        }
        let token = lifetime
        let initialID = watches[provider.rawValue]?.id
        let access = try folders.accessFolder(for: provider)
        try validateFolder(access.url)
        let session = try Session(access: access)
        let baseline = try await offMain { [directory = session.directory] in try directory.files() }
        guard folders.id(for: provider) == link, available(project), lifetime == token,
              watches[provider.rawValue]?.id == initialID, session.directory.isCurrent else { throw CancellationError() }
        detach(provider)
        let prior = watches[provider.rawValue]
        watches[provider.rawValue] = Watch(id: UUID(), link: link, project: project, seen: baseline)
        do {
            try attach(provider, session: session)
            try persist()
        } catch {
            detach(provider)
            watches[provider.rawValue] = prior
            if prior != nil { try? attach(provider) }
            throw error
        }
    }

    func disable(_ provider: AIToolProvider) throws {
        detach(provider)
        watches.removeValue(forKey: provider.rawValue)
        issues.removeValue(forKey: provider.rawValue)
        try persist()
    }

    func importOnce(_ names: [String], from provider: AIToolProvider, project: String?,
                    didReview: (String, Bool) -> Void = { _, _ in }) async throws -> Int {
        guard !names.isEmpty else { return 0 }
        let acceptedAt = Date()
        var savedFiles: [Capture] = []
        defer { if !savedFiles.isEmpty { onSelectedActivity?(savedFiles, acceptedAt) } }
        guard available(project), let link = folders.id(for: provider) else {
            throw CaptureStoreError.invalidOriginal("Choose a connected folder and an active project.")
        }
        let token = lifetime
        activeImports += 1
        defer { activeImports -= 1 }
        return try await folders.withFolder(for: provider) { folder in
            try validateFolder(folder)
            let directory = try AIExportWatchFiles.Directory(folder)
            let eligible = try await offMain { try directory.files() }
            var count = 0
            for name in Set(names).sorted() {
                guard let revision = eligible[name] else {
                    throw CaptureStoreError.invalidOriginal("An export is no longer in the preview. Refresh the list.")
                }
                let imported = try await save(name, revision: revision, directory: directory, provider: provider,
                                              link: link, project: project, onSaved: { capture in
                    savedFiles.append(capture)
                    self.onSelectedImport?(capture)
                }) { self.lifetime == token }
                didReview(name, imported)
                if imported { count += 1 }
            }
            return count
        }
    }

    /// The native picker still allows other files and subfolders. Only eligible
    /// top-level exports share the preview/watch receipt and duplicate policy.
    func importPicked(_ file: URL, folder: URL, from provider: AIToolProvider, project: String?,
                      onSaved: ((Capture) -> Void)? = nil, isCurrent: @escaping @MainActor () -> Bool) async throws -> Bool? {
        guard AIExportWatchFiles.acceptsFilename(file.lastPathComponent),
              file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                folder.resolvingSymlinksInPath().standardizedFileURL.path,
              (try? validateFolder(folder)) != nil else { return nil }
        guard available(project), let link = folders.id(for: provider) else {
            throw CaptureStoreError.invalidOriginal("Choose a connected folder and an active project.")
        }
        try OriginalFileStorage.validateRegularFile(file)
        let directory = try AIExportWatchFiles.Directory(folder)
        guard let revision = directory.stamp(file.lastPathComponent) else { throw CocoaError(.fileReadUnknown) }
        return try await save(file.lastPathComponent, revision: revision, directory: directory, provider: provider,
                              link: link, project: project, onSaved: { capture in
            onSaved?(capture)
            self.onSelectedImport?(capture)
        }, isCurrent: isCurrent)
    }

    private func attach(_ provider: AIToolProvider, session existing: Session? = nil) throws {
        guard let watch = watches[provider.rawValue], available(watch.project),
              watch.link == folders.id(for: provider) else {
            throw CaptureStoreError.invalidOriginal("Reconnect this folder to an active project.")
        }
        let session = try existing ?? Session(access: folders.accessFolder(for: provider))
        try validateFolder(session.access.url)
        session.events = CodexHistoryObservation(folder: session.access.url) { [weak self] in self?.requestScan(provider) }
        guard session.events?.isWatching == true else {
            throw CaptureStoreError.invalidOriginal("macOS could not watch this folder. Reconnect it to try again.")
        }
        sessions[provider] = session
        issues.removeValue(forKey: provider.rawValue)
        requestScan(provider)
    }

    private func detach(_ provider: AIToolProvider) {
        guard let session = sessions.removeValue(forKey: provider) else { return }
        session.events = nil
        session.work?.cancel()
    }

    private func requestScan(_ provider: AIToolProvider) {
        guard let session = sessions[provider] else { return }
        if session.work != nil { session.scanAgain = true; return }
        session.work = Task { [weak self, weak session] in
            guard let self, let session else { return }
            defer { session.work = nil }
            repeat {
                session.scanAgain = false
                // Coalesce bursts and avoid copying a file still being saved.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard sessions[provider] === session else { return }
                await scan(provider, session: session)
            } while session.scanAgain && !Task.isCancelled
        }
    }

    private func scan(_ provider: AIToolProvider, session: Session) async {
        guard let watch = watches[provider.rawValue] else { return }
        let current = { self.sessions[provider] === session && self.watches[provider.rawValue]?.id == watch.id }
        do {
            guard session.directory.isCurrent else {
                throw CaptureStoreError.invalidOriginal("The watched folder moved. Reconnect it to resume.")
            }
            let entries = try await offMain { [directory = session.directory] in try directory.files() }
            var seen = watch.seen.filter { entries[$0.key] != nil }
            var firstError: Error?
            let changed = entries.keys.filter { watch.seen[$0] != entries[$0] }.sorted()
            let recent = Date().timeIntervalSince1970 - 2
            if changed.contains(where: { Double(entries[$0]!.modifiedSeconds) >= recent }) {
                try await Task.sleep(for: .milliseconds(800))
            }
            if !changed.isEmpty { activeImports += 1 }
            defer { if !changed.isEmpty { activeImports -= 1 } }
            for name in changed {
                guard current(), !Task.isCancelled, let revision = entries[name] else { return }
                do {
                    _ = try await save(name, revision: revision, directory: session.directory, provider: provider,
                                       link: watch.link, project: watch.project, receipt: .watchedExport, isCurrent: current)
                    seen[name] = revision
                } catch {
                    if session.directory.isCurrent && session.directory.stamp(name) != revision {
                        session.scanAgain = true
                    } else if firstError == nil { firstError = error }
                }
            }
            guard current(), !Task.isCancelled else { return }
            if watch.seen != seen {
                watches[provider.rawValue]?.seen = seen
                try persist()
            }
            if let firstError { throw firstError }
            issues.removeValue(forKey: provider.rawValue)
        } catch {
            if current() && !Task.isCancelled { issues[provider.rawValue] = error.localizedDescription }
        }
    }

    private func save(_ name: String, revision: AIExportWatchFiles.Stamp, directory: AIExportWatchFiles.Directory,
                      provider: AIToolProvider, link: UUID, project: String?,
                      receipt: CaptureReceiptContext = .manual, onSaved: ((Capture) -> Void)? = nil,
                      isCurrent: @escaping @MainActor () -> Bool) async throws -> Bool {
        let current = { !Task.isCancelled && isCurrent() && self.available(project) && self.folders.id(for: provider) == link
            && directory.isCurrent && directory.stamp(name) == revision }
        guard current(), !Task.isCancelled else { throw CancellationError() }
        let hash = try await offMain { try directory.verification(name, revision: revision) }
        guard current(), !Task.isCancelled else { throw CancellationError() }
        // Content identity prevents retransmitting a renamed export or a copy
        // delivered under a second filename, even across process restarts.
        let sourceID = folders.sourceIdentity(for: provider) ?? link.uuidString
        // Named projects retain their persisted UUIDs. Unfiled has its own stable key,
        // including when a user has a named project literally called “Unfiled”.
        let destinationKeys = project.map { destinationIDs(for: $0).map(\.uuidString) } ?? ["unfiled"]
        let ids = try destinationKeys.map { destination in
            let key = try JSONEncoder().encode(["export-v1", provider.rawValue, sourceID, destination, hash.sha256])
            return SHA256.hash(data: key).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        }
        let id = ids[0]
        for candidate in ids {
            if let previous = inFlight[candidate] {
                _ = try await previous.value
                return false
            }
        }
        let ledger = store.root.appendingPathComponent("AIWorkImported", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(ledger)
        let marker = ledger.appendingPathComponent("export-" + id.uuidString)
        for candidate in ids {
            let prior = ledger.appendingPathComponent("export-" + candidate.uuidString)
            if FileManager.default.fileExists(atPath: prior.path) { return false }
        }
        let job = Task { @MainActor in
            let existing = self.store.captures.contains { ids.contains($0.id) }
            if !existing {
                let capture = try await self.store.importWatchedExport(directory.url.appendingPathComponent(name),
                    id: id, verification: hash, project: project, receipt: receipt, commitGuard: current) { output in
                    try directory.copy(name, revision: revision, to: output)
                }
                self.onImport?([capture])
                onSaved?(capture)
            }
            try Data().write(to: marker, options: .atomic)
            return !existing
        }
        inFlight[id] = job
        defer { inFlight.removeValue(forKey: id) }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private func destinationIDs(for project: String) -> [UUID] {
        if let existing = destinations[project], !existing.isEmpty { return existing }
        let ids = [UUID()]
        destinations[project] = ids
        persistDestinations()
        return ids
    }

    private func persistDestinations() {
        defaults?.set(try? JSONEncoder().encode(destinations), forKey: Self.destinationKey)
    }

    private func available(_ project: String?) -> Bool {
        guard let project else { return true }
        return !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (isProjectAvailable?(project) ?? true)
    }

    private func persist() throws { defaults?.set(try JSONEncoder().encode(watches), forKey: Self.key) }

    private func offMain<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: operation)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
