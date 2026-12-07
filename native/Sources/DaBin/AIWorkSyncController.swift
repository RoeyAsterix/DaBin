import Combine
import CryptoKit
import Darwin
import Foundation

/// Only the user-selected export folder is opened. Paths inside a receipt are descriptive metadata.
enum AIWorkExportFolder {
    static let suffix = ".dabin-ai.json"

    struct Revision: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        fileprivate init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// The exporter uses POSIX realpath, including macOS's /private prefix. Foundation
    /// removes that prefix from /tmp and /var, so a URL.path comparison can drop valid turns.
    static func workspacePath(_ folder: URL) throws -> String {
        guard folder.isFileURL, let path = realpath(folder.path, nil) else {
            throw CaptureStoreError.invalidOriginal("Choose an existing Codex workspace.")
        }
        defer { free(path) }
        return FileManager.default.string(withFileSystemRepresentation: path, length: strlen(path))
    }

    static func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") && $0.hasSuffix(suffix) }.sorted()
    }

    private static func openDirectory(_ folder: URL) throws -> Int32 {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(.EACCES) }
        return directory
    }

    static func revisions(in folder: URL) throws -> [(name: String, revision: Revision?)] {
        let directory = try openDirectory(folder)
        defer { close(directory) }
        return try entries(in: folder).map { name in
            try Task.checkCancellation()
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { return (name, nil) }
            return (name, Revision(info))
        }
    }

    static func receipt(named name: String, in folder: URL, revision: Revision? = nil) throws -> AIWorkReceipt {
        guard name == (name as NSString).lastPathComponent, name.hasSuffix(suffix) else {
            throw CaptureStoreError.invalidManagedPath
        }
        let directory = try openDirectory(folder)
        defer { close(directory) }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CaptureStoreError.invalidOriginal("Could not read the activity file.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= AIWorkReceipt.maximumBytes else {
            throw CaptureStoreError.invalidOriginal("Activity must be a regular file within the import size limit.")
        }
        let before = Revision(info)
        if let revision, revision != before { throw CocoaError(.fileReadUnknown) }
        let data = try file.read(upToCount: AIWorkReceipt.maximumBytes + 1) ?? Data()
        guard fstat(fd, &info) == 0, Revision(info) == before, data.count == before.size else {
            throw CocoaError(.fileReadUnknown)
        }
        return try AIWorkReceipt.decode(data)
    }

    // A completed turn stays imported after its last capture is permanently deleted.
    // Store a marker only after every output has committed. Partial turns retry by output identity.
    static func completionMarker(for receipt: AIWorkReceipt, in directory: URL) throws -> URL {
        let key = try JSONEncoder().encode([receipt.source, receipt.workspace, receipt.threadID, receipt.turnID])
        let digest = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest)
    }
}

/// Provider sheets keep one operation alive while preparing files and saving
/// multiple exchanges. The same runner also works for one already-built receipt.
typealias AIWorkManualImportOperation = @MainActor () async throws -> Void
typealias AIWorkManualImportRunner = @MainActor (@escaping AIWorkManualImportOperation) async throws -> Void

@MainActor final class AIWorkSyncController: ObservableObject {
    struct ProjectSelection: Codable, Equatable, Sendable {
        let workspace: String
        let threadIDs: Set<String>?
        var destination: String?
        let since: Date?
        var until: Date? = nil
        var fileTypes: Set<AIWorkFileType>? = nil

        func includesFile(path: String, nittyGrittyEnabled: Bool) -> Bool {
            !nittyGrittyEnabled || fileTypes?.contains(AIWorkFileType.type(for: path)) != false
        }

        func includes(threadID: String, date: Date) -> Bool {
            (threadIDs?.contains(threadID) ?? true) && CodexImportWindow(since: since, until: until).contains(date)
        }
    }

    struct Connection: Codable {
        let bookmark: Data?
        let workspace: String
        let since: Date?
        var paused: Bool
        // Existing bookmarks refer to exported receipts and must retain that scope.
        var source: Source?
        var projects: [ProjectSelection]?
        var usesHistory: Bool { source == .codexSessions }
        var hasSelectedChats: Bool { projects?.contains { $0.threadIDs?.isEmpty != true } ?? true }

        enum Source: String, Codable { case codexSessions }
    }

    @Published private(set) var nittyGrittyEnabled: Bool
    enum ProjectPickerRequest: Equatable { case projects, settings, project(String) }
    @Published var projectPickerRequest: ProjectPickerRequest?
    @Published private(set) var connection: Connection?
    @Published private(set) var folderURL: URL?
    var needsHistoryAccess: Bool { connection?.usesHistory == true && folderURL == nil }
    @Published private(set) var syncing = false
    @Published private(set) var isImportingSelectedWork = false
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    @Published var selectedProject: String? {
        didSet {
            defaults?.set(selectedProject, forKey: Self.projectKey)
            if syncing && oldValue != selectedProject { checkAgain = true }
        }
    }
    // Kept separate from the destination of legacy automatic Codex connections.
    @Published var manualImportProject: String? {
        didSet { defaults?.set(manualImportProject ?? "", forKey: Self.manualProjectKey) }
    }
    @TaskLocal private static var selectedActionDate: Date?
    var onSelectedActivity: (([Capture], Date) -> Void)? {
        didSet { exportWatch.onSelectedActivity = onSelectedActivity }
    }
    var onSelectedImport: ((Capture) -> Void)? {
        didSet { exportWatch.onSelectedImport = onSelectedImport }
    }
    var onImport: (([Capture]) -> Void)? {
        didSet { exportWatch.onImport = onImport }
    }

    let exportFolders: AIToolExportFolders
    let exportWatch: AIExportWatchController
    private let store: CaptureStore
    private let defaults: UserDefaults?
    private let sessionMembership: CodexSessionMembership
    private static let connectionKey = "DaBin.aiWork.connection.v1"
    private static let nittyGrittyKey = "DaBin.aiWork.nittyGritty.v1"
    private static let manualProjectKey = "DaBin.aiWork.manualProject.v1"
    private static let projectKey = "DaBin.aiWork.project.v1"
    private var observer: DispatchSourceFileSystemObject?
    private var historyObservation: CodexHistoryObservation?
    private var historyRefresh: DispatchSourceTimer?
    private struct HistoryDirectory: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) {
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }
    private var observedDirectory: HistoryDirectory?
    private var directoryToRecover: HistoryDirectory?
    private static let directoryIdentityKeys: Set<URLResourceKey> = [.fileIdentifierKey, .volumeUUIDStringKey]
    private struct SessionScan {
        let entry: CodexSessionFolder.Entry
        let owner: (workspace: String, thread: String)?
        var checkpoints: [String: CodexRolloutReader.Checkpoint]
        var checkedMoves = false
        var headerIssue: String?
    }

    /// Reuse completed plain and compressed scans only for the same source identity,
    /// import policy and date window. Appends change the stamp and can use a live checkpoint.
    private struct CompletedScan {
        let marker: URL
        let digest: Data

        init(entry: CodexSessionFolder.Entry, root: URL, ledger: URL, selection: ProjectSelection,
             filterEnabled: Bool) throws {
            let encoder = JSONEncoder()
            // A security-scoped bookmark can resolve the same granted directory through
            // /private/var after the picker initially supplied /var.
            let canonicalRoot = try AIWorkExportFolder.workspacePath(root)
            let location = try encoder.encode([canonicalRoot, entry.relativePath, selection.workspace])
            let key = SHA256.hash(data: location).map { String(format: "%02x", $0) }.joined()
            marker = ledger.appendingPathComponent((entry.isCompressed ? "compressed-" : "rollout-") + key)
            let types = filterEnabled ? selection.fileTypes?.map(\.rawValue).sorted() : nil
            var stamp = ["v2-inputs", String(entry.device), String(entry.inode), String(entry.size),
                         String(entry.modifiedSeconds), String(entry.modifiedNanoseconds),
                         String(entry.changedSeconds), String(entry.changedNanoseconds),
                         selection.workspace, selection.destination ?? "",
                         selection.since.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "all dates"]
            // Keep the existing completion stamp for projects with an open upper bound.
            if let until = selection.until { stamp.append("until=" + String(until.timeIntervalSinceReferenceDate.bitPattern)) }
            stamp.append(contentsOf: types ?? ["all formats"])
            digest = Data(SHA256.hash(data: try encoder.encode(stamp)))
        }

        var completed: Bool { (try? LocalMetadataReader.read(marker, maximumBytes: digest.count)) == digest }
    }
    private var scannedSessions: [String: SessionScan] = [:]
    private var worker: Task<Void, Never>?
    // The store may still be cleaning up a staged file after cancellation.
    // A new generation waits for that commit or rollback before reopening the same turn.
    private var drainingWorker: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var generation: UInt = 0
    private var checkAgain = false
    private var scopeURL: URL?
    private var processedReceipts: [String: AIWorkExportFolder.Revision] = [:]
    private var manualImportCount = 0

    init(store: CaptureStore, defaults: UserDefaults? = nil,
         sessionMembership: CodexSessionMembership = .shared) {
        self.store = store
        self.defaults = defaults
        let folders = AIToolExportFolders(defaults: defaults)
        self.exportFolders = folders
        self.exportWatch = AIExportWatchController(folders: folders, store: store, defaults: defaults)
        self.sessionMembership = sessionMembership
        let previousProject = defaults?.string(forKey: Self.projectKey)
        selectedProject = previousProject
        let manual = defaults?.string(forKey: Self.manualProjectKey) ?? previousProject
        manualImportProject = manual.flatMap { $0.isEmpty ? nil : $0 }
        nittyGrittyEnabled = defaults?.bool(forKey: Self.nittyGrittyKey) ?? false
    }

    deinit {
        observer?.cancel()
        historyRefresh?.cancel()
        debounce?.cancel()
        worker?.cancel()
        scopeURL?.stopAccessingSecurityScopedResource()
    }

    func start() {
        guard folderURL == nil, let data = defaults?.data(forKey: Self.connectionKey) else { return }
        do {
            let saved = try JSONDecoder().decode(Connection.self, from: data)
            // Keep the user's choices available even when a volume is offline or
            // the OS requires a fresh grant after an update.
            connection = saved
            guard let bookmark = saved.bookmark else {
                throw CaptureStoreError.invalidOriginal("No saved access to the source folder is available.")
            }
            var stale = false
            let granted = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
            let accessing = granted.startAccessingSecurityScopedResource()
            defer { if accessing { granted.stopAccessingSecurityScopedResource() } }
            if saved.usesHistory, stale {
                // A stale bookmark can resolve to a newly created directory at the old
                // path. Only follow it when its original directory can be identified.
                let keys = Self.directoryIdentityKeys
                let stored = URL.resourceValues(forKeys: keys, fromBookmarkData: bookmark)?.allValues
                let current = try granted.resourceValues(forKeys: keys).allValues
                if let volume = stored?[.volumeUUIDStringKey] as? String, let file = stored?[.fileIdentifierKey] as? NSNumber {
                    guard current[.volumeUUIDStringKey] as? String == volume, current[.fileIdentifierKey] as? NSNumber == file else {
                        throw CaptureStoreError.invalidOriginal("The folder at the previous location has changed.")
                    }
                } else if directoryToRecover == nil {
                    throw CaptureStoreError.invalidOriginal("Choose the location of your previously connected history folder.")
                }
            }
            let folder = saved.usesHistory ? try CodexSessionFolder.resolveSelection(granted, retainingExistingGrant: true) : granted
            if let directoryToRecover, HistoryDirectory(folder) != directoryToRecover {
                throw CaptureStoreError.invalidOriginal("The folder at the previous location has changed.")
            }
            let sameRoot = folder.standardizedFileURL.path == granted.standardizedFileURL.path
            try establish(folder: folder, workspace: saved.workspace, since: saved.since, paused: saved.paused,
                          source: saved.source, projects: saved.projects, existingBookmark: !stale && sameRoot ? bookmark : nil)
        } catch {
            status = "Folder access needed"
            self.error = "Reconnect the source folder to restore access. \(error.localizedDescription)"
            if let saved = connection, saved.usesHistory, !saved.paused, saved.bookmark != nil, historyRefresh == nil {
                // A removable or temporarily unavailable history volume may return
                // after launch. Retry the saved grant without displaying a picker.
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now() + .seconds(60), repeating: .seconds(60), leeway: .seconds(1))
                timer.setEventHandler { [weak self] in self?.start() }
                historyRefresh = timer
                timer.resume()
            }
        }
    }

    /// A new grant changes the source directory without changing the saved import policy.
    func reconnectHistory(folder: URL) throws {
        guard let saved = connection, saved.usesHistory else {
            throw CaptureStoreError.invalidOriginal("Choose a Codex project to connect first.")
        }
        let source = try CodexSessionFolder.resolveSelection(folder)
        try establish(folder: source, workspace: saved.workspace, since: saved.since, paused: saved.paused,
                      source: .codexSessions, projects: saved.projects)
    }

    func connect(folder: URL, workspace: URL, since: Date?) throws {
        let path = try AIWorkExportFolder.workspacePath(workspace)
        try establish(folder: folder, workspace: path, since: since, paused: false, source: nil)
    }

    func connectHistory(folder: URL, workspace: URL, since: Date?) throws {
        let path = try AIWorkExportFolder.workspacePath(workspace)
        try establish(folder: folder, workspace: path, since: since, paused: connection?.paused ?? false,
                      source: .codexSessions)
    }

    /// A source workspace and a DaBin filing destination are separate choices.
    /// Multiple selected workspaces share one read-only history bookmark.
    func connectProjectHistory(folder: URL, workspace: String, threadIDs: Set<String>?, destination: String, since: Date?,
                               until: Date? = nil, fileTypes: Set<AIWorkFileType>? = nil,
                               preserveProjectsOnFolderChange: Bool = false) throws {
        guard workspace.hasPrefix("/"), workspace.utf8.count <= 4096,
              workspace.rangeOfCharacter(from: .controlCharacters) == nil,
              WorkspaceStore.isValidProjectName(destination), !store.workspace.isProjectArchived(destination) else {
            throw CaptureStoreError.invalidOriginal("Choose an active DaBin project or enter a valid new project name.")
        }
        if let threadIDs, !threadIDs.allSatisfy({
            !$0.isEmpty && $0.utf8.count <= 512 && $0.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        }) { throw CaptureStoreError.invalidOriginal("Choose at least one chat to import.") }

        guard CodexImportWindow(since: since, until: until).isValid else {
            throw CaptureStoreError.invalidOriginal("Choose an end date on or after the start date.")
        }
        if nittyGrittyEnabled, fileTypes?.isEmpty == true {
            throw CaptureStoreError.invalidOriginal("Choose at least one file type.")
        }
        let samePath = folderURL?.standardizedFileURL.path == folder.standardizedFileURL.path
        let sameFolder = samePath && (observedDirectory == nil || HistoryDirectory(folder) == observedDirectory)
        if samePath, !sameFolder, !preserveProjectsOnFolderChange, let current = connection, current.usesHistory {
            _ = recoverChangedHistory(folder, config: current)
            throw CaptureStoreError.invalidOriginal("The connected source moved. Reopen the Codex project picker to continue.")
        }
        var projects: [ProjectSelection] = []
        if let old = connection, old.usesHistory, folderURL == nil || sameFolder || preserveProjectsOnFolderChange {
            projects = old.projects ?? [ProjectSelection(workspace: old.workspace, threadIDs: nil,
                                                         destination: selectedProject, since: old.since)]
        }
        // An explicit empty scope stops imports without disconnecting an existing
        // ongoing project. A nil scope still includes current and future chats.
        if threadIDs?.isEmpty == true, until != nil || !projects.contains(where: { $0.workspace == workspace && $0.until == nil }) {
            throw CaptureStoreError.invalidOriginal("Choose at least one chat to import.")
        }
        let existingTypes = projects.first { $0.workspace == workspace }?.fileTypes
        let selection = ProjectSelection(workspace: workspace, threadIDs: threadIDs, destination: destination, since: since, until: until,
                                         fileTypes: nittyGrittyEnabled ? fileTypes : existingTypes)
        if sameFolder, let current = connection, current.usesHistory {
            if current.projects?.contains(selection) == true {
                try store.prepareCodexProject(destination, for: selection, nittyGrittyEnabled: nittyGrittyEnabled)
                if !current.paused { syncNow() }
                return
            }
        }
        projects.removeAll { $0.workspace == workspace }
        projects.append(selection)
        try establish(folder: folder, workspace: workspace, since: since, paused: connection?.paused ?? false,
                      source: .codexSessions, projects: projects, existingBookmark: sameFolder ? connection?.bookmark : nil) {
            try self.store.prepareCodexProject(destination, for: selection, nittyGrittyEnabled: self.nittyGrittyEnabled)
        }
    }

    func removeProjectHistory(workspace: String) throws {
        guard let config = connection, var projects = config.projects,
              projects.contains(where: { $0.workspace == workspace }) else { return }
        projects.removeAll { $0.workspace == workspace }
        guard let last = projects.last else { disconnectCodex(); return }
        if let folder = folderURL {
            try establish(folder: folder, workspace: last.workspace, since: last.since, paused: config.paused,
                          source: .codexSessions, projects: projects, existingBookmark: config.bookmark)
        } else {
            let saved = Connection(bookmark: config.bookmark, workspace: last.workspace, since: last.since,
                                   paused: config.paused, source: .codexSessions, projects: projects)
            defaults?.set(try JSONEncoder().encode(saved), forKey: Self.connectionKey)
            connection = saved
        }
    }

    private func originalChatSelection(for work: AIWorkMetadata) -> ProjectSelection? {
        guard work.source == "Codex", let config = connection, config.usesHistory, folderURL != nil else { return nil }
        let selection: ProjectSelection?
        if let projects = config.projects { selection = projects.first { $0.workspace == work.workspace } }
        else if config.workspace == work.workspace {
            selection = ProjectSelection(workspace: config.workspace, threadIDs: nil, destination: selectedProject, since: config.since)
        } else { return nil }
        guard let selection, selection.includes(threadID: work.threadID, date: work.occurredAt) else { return nil }
        return selection
    }

    func canReadOriginalChat(_ work: AIWorkMetadata) -> Bool { originalChatSelection(for: work) != nil }

    /// A project's chat list is independent of delivered file cards and their
    /// date/type filters. Only explicitly connected scopes may contribute rows.
    func projectChats(destination: String?) async throws -> [AIProjectChat] {
        if let config = connection, config.usesHistory, let folder = folderURL {
            _ = recoverChangedHistory(folder, config: config)
        }
        guard let config = connection, config.usesHistory, let folder = folderURL else { return [] }
        let selections = projectChatSelections(config).filter {
            $0.threadIDs?.isEmpty != true && (destination == nil || $0.destination == destination)
        }
        let token = generation
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        let chats = try await AIProjectChatCatalog.discover(in: folder, selections: selections,
                                                           membership: sessionMembership)
        try checkCurrent(token)
        return chats.filter { canReadProjectChat($0) }
    }

    private func projectChatSelections(_ config: Connection) -> [ProjectSelection] {
        config.projects ?? [ProjectSelection(workspace: config.workspace, threadIDs: nil,
                                            destination: selectedProject, since: config.since)]
    }

    /// Only an explicit selection can establish that a particular chat is missing.
    /// Unreadable or excluded history belonging to other projects is not a warning here.
    func unavailableProjectChatCount(in chats: [AIProjectChat], destination: String?) -> Int {
        guard let config = connection, config.usesHistory, folderURL != nil else { return 0 }
        return projectChatSelections(config).reduce(into: 0) { count, selection in
            guard destination == nil || selection.destination == destination,
                  let requested = selection.threadIDs else { return }
            let available = Set(chats.lazy.filter {
                $0.source == "Codex" && $0.workspace == selection.workspace && $0.destination == selection.destination
            }.map(\.threadID))
            count += requested.subtracting(available).count
        }
    }

    func canReadProjectChat(_ chat: AIProjectChat) -> Bool {
        projectChatSelection(for: chat) != nil
    }

    func projectChatDates(_ chat: AIProjectChat) -> AIImportDates? {
        guard let selection = projectChatSelection(for: chat) else { return nil }
        return AIImportDates(since: selection.since, until: selection.until)
    }

    private func projectChatSelection(for chat: AIProjectChat) -> ProjectSelection? {
        guard chat.source == "Codex", let config = connection, config.usesHistory, folderURL != nil else { return nil }
        return projectChatSelections(config).first {
            $0.workspace == chat.workspace && $0.destination == chat.destination
                && $0.threadIDs?.contains(chat.threadID) != false
        }
    }

    /// Uses recorded workspace/thread identity, never text or a path embedded in
    /// a prompt. Revoking or changing the connection cancels the result after IO.
    func readProjectChat(_ chat: AIProjectChat) async throws -> [CodexVisibleMessage] {
        if let config = connection, config.usesHistory, let folder = folderURL {
            _ = recoverChangedHistory(folder, config: config)
        }
        guard let selection = projectChatSelection(for: chat), let folder = folderURL else {
            throw CaptureStoreError.invalidOriginal("This chat is no longer connected to this DaBin project. Choose its chat again in AI imports.")
        }
        let token = generation
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        let messages = try await Self.inBackground {
            try await CodexSessionFolder.visibleMessages(in: folder, workspace: chat.workspace,
                threadID: chat.threadID, since: selection.since, until: selection.until)
        }
        try checkCurrent(token)
        guard canReadProjectChat(chat) else { throw CaptureStoreError.captureCancelled }
        return messages
    }

    func readOriginalChat(_ work: AIWorkMetadata) async throws -> [CodexVisibleMessage] {
        if let active = connection, active.usesHistory, let folder = folderURL {
            _ = recoverChangedHistory(folder, config: active)
        }
        guard originalChatSelection(for: work) != nil, let folder = folderURL else {
            throw CaptureStoreError.invalidOriginal("Connect this Codex project and chat to read its original history.")
        }
        let token = generation
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        let messages = try await Self.inBackground {
            // The date range chooses which deliveries become cards. Once a user opens
            // a connected, selected chat, show its full context in the read-only reader.
            try await CodexSessionFolder.visibleMessages(in: folder, workspace: work.workspace,
                                                        threadID: work.threadID, since: nil)
        }
        try checkCurrent(token)
        return messages
    }

    /// Project management can change filing destinations while a source scan is in flight.
    func remapDestination(from source: String, to destination: String?) {
        if let destination { exportWatch.projectRenamed(from: source, to: destination) }
        else { exportWatch.projectRemoved(source) }
        if selectedProject == source { selectedProject = destination }
        if manualImportProject == source { manualImportProject = destination }
        guard var config = connection, var projects = config.projects,
              projects.contains(where: { $0.destination == source }) else { return }
        for index in projects.indices where projects[index].destination == source { projects[index].destination = destination }
        config.projects = projects
        guard let data = try? JSONEncoder().encode(config) else { return }
        connection = config
        defaults?.set(data, forKey: Self.connectionKey)
        guard let folder = folderURL else { return }
        cancelWork()
        scannedSessions.removeAll()
        if !config.paused { beginWatching(folder) }
    }

    /// Only explicitly recorded provider provenance can influence a project's
    /// setup suggestions. Ordinary imported filenames do not identify an AI tool.
    func providersPreviouslyUsed(in project: String?) -> Set<AIToolProvider> {
        guard let project else { return [] }
        let names = Set(store.captures.lazy.filter { $0.projectName == project && $0.deletedAt == nil }
            .compactMap { $0.aiWork?.source })
        return Set(AIToolProvider.allCases.filter { names.contains($0.title) })
    }

    private func establish(folder: URL, workspace: String, since: Date?, paused: Bool, source: Connection.Source?,
                           projects: [ProjectSelection]? = nil, existingBookmark: Data? = nil,
                           prepare: () throws -> Void = {}) throws {
        guard folder.isFileURL, workspace.hasPrefix("/") else { throw CaptureStoreError.invalidManagedPath }
        let granted = folder.startAccessingSecurityScopedResource()
        do {
            if source == .codexSessions, existingBookmark != nil, let observedDirectory, HistoryDirectory(folder) != observedDirectory {
                throw CaptureStoreError.invalidOriginal("The connected source moved. Reconnect its history folder to continue.")
            }
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  FileManager.default.isReadableFile(atPath: folder.path) else {
                throw CaptureStoreError.invalidOriginal("Choose a readable source folder.")
            }
            if source == .codexSessions,
               folder.lastPathComponent == ".codex" ||
               (FileManager.default.fileExists(atPath: folder.appendingPathComponent("sessions").path) &&
                FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.toml").path)) {
                throw CaptureStoreError.invalidOriginal("Choose the sessions folder inside your Codex folder.")
            }
            let archive = store.root.standardizedFileURL.resolvingSymlinksInPath().path
            let directory = folder.standardizedFileURL.resolvingSymlinksInPath().path
            guard directory != archive, !directory.hasPrefix(archive + "/") else {
                throw CaptureStoreError.invalidOriginal("Choose a source folder outside the DaBin archive.")
            }
            let bookmark = try existingBookmark ?? defaults.map { _ in
                try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                        includingResourceValuesForKeys: source == .codexSessions ? Self.directoryIdentityKeys : nil,
                                        relativeTo: nil)
            }
            let candidate = Connection(bookmark: bookmark, workspace: workspace, since: since, paused: paused, source: source, projects: projects)
            let saved = try JSONEncoder().encode(candidate)
            try prepare()
            stop()
            scopeURL = granted ? folder : nil
            folderURL = folder
            observedDirectory = source == .codexSessions ? HistoryDirectory(folder) : nil
            connection = candidate
            defaults?.set(saved, forKey: Self.connectionKey)
            if paused { status = "Paused" } else { beginWatching(folder) }
        } catch {
            if granted { folder.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func setNittyGrittyEnabled(_ enabled: Bool) {
        guard nittyGrittyEnabled != enabled else { return }
        nittyGrittyEnabled = enabled
        defaults?.set(enabled, forKey: Self.nittyGrittyKey)
        guard let config = connection, config.projects != nil, let folder = folderURL else { return }
        cancelWork()
        scannedSessions.removeAll()
        if !config.paused { beginWatching(folder) }
    }

    func setPaused(_ paused: Bool) {
        guard var current = connection, paused != current.paused else { return }
        current.paused = paused
        guard let data = try? JSONEncoder().encode(current) else { return }
        cancelWork()
        connection = current
        defaults?.set(data, forKey: Self.connectionKey)
        if paused { status = "Paused" }
        else if let folder = folderURL { beginWatching(folder) }
        else { start() }
    }

    func disconnect() {
        let legacy = connection?.projects == nil
        disconnectCodex()
        if legacy { selectedProject = nil }
    }

    private func disconnectCodex() {
        stop()
        defaults?.removeObject(forKey: Self.connectionKey)
    }

    func stop() {
        cancelWork()
        directoryToRecover = nil
        observedDirectory = nil
        scopeURL?.stopAccessingSecurityScopedResource()
        scopeURL = nil
        connection = nil
        folderURL = nil
        processedReceipts.removeAll()
        scannedSessions.removeAll()
        status = ""
        error = nil
    }

    private func cancelWork() {
        generation &+= 1
        observer?.cancel()
        observer = nil
        historyObservation = nil
        historyRefresh?.cancel()
        historyRefresh = nil
        debounce?.cancel()
        debounce = nil
        if let worker {
            worker.cancel()
            drainingWorker = worker
            self.worker = nil
        }
        checkAgain = false
        syncing = false
    }

    private func beginWatching(_ folder: URL) {
        if let connection, connection.usesHistory {
            guard connection.hasSelectedChats else {
                status = "Sync is off for all chats"
                return
            }
            let token = generation
            historyObservation = CodexHistoryObservation(folder: folder) { [weak self] in
                guard let self, self.generation == token else { return }
                self.scheduleScan()
            }
            // Catch up if this filesystem drops/coalesces notifications, or the Mac sleeps.
            // Fingerprints keep unchanged sessions out of the reader.
            let timer = DispatchSource.makeTimerSource(queue: .main)
            let interval: DispatchTimeInterval = historyObservation?.isWatching == true ? .seconds(60) : .seconds(5)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(1))
            timer.setEventHandler { [weak self] in
                guard let self, self.generation == token else { return }
                self.syncNow()
            }
            historyRefresh = timer
            timer.resume()
            syncNow()
            return
        }
        let fd = open(folder.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 {
            let stream = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .revoke], queue: .main)
            stream.setCancelHandler { close(fd) }
            let token = generation
            stream.setEventHandler { [weak self] in
                guard let self, self.generation == token, let event = self.observer?.data else { return }
                if !event.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.setPaused(true)
                    self.error = "The activity folder moved or became unavailable. Reconnect it to continue."
                    return
                }
                self.scheduleScan()
            }
            observer = stream
            stream.resume()
        }
        syncNow()
    }

    private func scheduleScan() {
        guard debounce == nil else { return }
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self else { return }
            self.debounce = nil
            self.syncNow()
        }
    }

    private func recoverChangedHistory(_ folder: URL, config: Connection) -> Bool {
        if config.usesHistory, let observedDirectory, HistoryDirectory(folder) != observedDirectory {
            // Following the old path after a rename could read a different folder.
            // Resolve the saved grant to the original folder, which can have moved.
            stop()
            directoryToRecover = observedDirectory
            if config.bookmark != nil { start() }
            else {
                connection = config
                status = "Folder access needed"
                error = "Reconnect the Codex history folder to continue automatic imports."
            }
            return true
        }
        return false
    }

    func syncNow() {
        guard let config = connection, !config.paused, config.hasSelectedChats, let folder = folderURL else { return }
        guard worker == nil else { checkAgain = true; return }
        guard !recoverChangedHistory(folder, config: config) else { return }
        let token = generation
        syncing = true
        error = nil
        status = "Checking for AI work…"
        let previous = drainingWorker
        drainingWorker = nil
        worker = Task { [weak self] in
            await previous?.value
            guard let self, self.generation == token, !Task.isCancelled else { return }
            await self.readFolder(folder, config: config, token: token)
            guard self.generation == token else { return }
            self.syncing = false
            self.worker = nil
            if self.checkAgain { self.checkAgain = false; self.syncNow() }
        }
    }

    func waitForSync() async {
        while true {
            if let worker { await worker.value }
            else if let drainingWorker {
                await drainingWorker.value
                if worker == nil { return }
            } else { return }
        }
    }

    /// Keep the quit/management guard across provider preparation, gaps between
    /// exchanges and rollback. Nested receipt saves cannot release their batch's
    /// hold. Codex pause/disconnect affects its watcher, not user-picked work.
    func withSelectedWorkImport(_ operation: AIWorkManualImportOperation) async throws {
        try Task.checkCancellation()
        manualImportCount += 1
        if manualImportCount == 1 { isImportingSelectedWork = true }
        defer {
            manualImportCount -= 1
            if manualImportCount == 0 { isImportingSelectedWork = false }
        }
        // Nested receipt saves share their picker action time. Concurrent imports keep independent dates.
        try await Self.$selectedActionDate.withValue(Self.selectedActionDate ?? Date()) {
            try await operation()
        }
    }

    /// User-picked exports use the same archive, search indexing and preview pipeline as watched Codex turns.
    func saveSelectedWork(_ receipt: AIWorkReceipt, project: String?, commitGuard: @escaping () -> Bool = { true }) async throws {
        try await withSelectedWorkImport {
            guard receipt.source == "Claude" || receipt.source == "Figma Make" else {
                throw CaptureStoreError.invalidOriginal("Choose a Claude chat or Figma Make export.")
            }
            let added = try await store.importAIWork(receipt, projectName: project,
                didImport: { [weak self] capture in self?.onImport?([capture]) },
                commitGuard: { !Task.isCancelled && commitGuard() })
            if let first = added.first {
                onSelectedImport?(first)
                onSelectedActivity?([first], Self.selectedActionDate ?? Date())
            }
        }
    }

    /// Import only files the user picked from this tool's linked export folder.
    func importExportFiles(_ urls: [URL], from provider: AIToolProvider, project: String?) async throws -> AIToolExportImportResult {
        let acceptedAt = Date()
        var savedFiles: [Capture] = []
        defer { if !savedFiles.isEmpty { onSelectedActivity?(savedFiles, acceptedAt) } }
        var result = AIToolExportImportResult()
        let link = exportFolders.id(for: provider)
        try await withSelectedWorkImport {
            try await exportFolders.withFolder(for: provider) { folder in
                let current = { self.exportFolders.id(for: provider) == link && !Task.isCancelled }
                for url in urls {
                    guard current() else {
                        result.interruption = "Import stopped before all selected files were saved."
                        break
                    }
                    do {
                        guard AIToolExportFolders.contains(url, in: folder) else {
                            throw CaptureStoreError.invalidOriginal("Choose a file inside the linked export folder.")
                        }
                        if let saved = try await exportWatch.importPicked(url, folder: folder,
                            from: provider, project: project, onSaved: { savedFiles.append($0) }, isCurrent: current) {
                            if saved { result.saved += 1 } else { result.alreadySaved += 1 }
                            continue
                        }
                        let capture = try await store.importFile(url, projectName: project) {
                            current() && AIToolExportFolders.contains(url, in: folder)
                        }
                        result.saved += 1
                        savedFiles.append(capture)
                        onImport?([capture])
                        onSelectedImport?(capture)
                    } catch {
                        guard current() else {
                            result.interruption = "Import stopped before all selected files were saved."
                            break
                        }
                        result.failures.append(url.lastPathComponent + " — " + error.localizedDescription)
                    }
                }
            }
        }
        return result
    }

    private func readFolder(_ folder: URL, config: Connection, token: UInt) async {
        let workerScope = folder.startAccessingSecurityScopedResource()
        defer { if workerScope { folder.stopAccessingSecurityScopedResource() } }
        do {
            let ledger = store.root.appendingPathComponent("AIWorkImported", isDirectory: true)
            try OriginalFileStorage.ensurePrivateDirectory(ledger)
            if config.usesHistory {
                let history = try await readHistory(in: folder, config: config, ledger: ledger, token: token)
                try checkCurrent(token)
                if error != nil { status = "Some Codex activity needs attention" }
                else if history.activityGrowing { status = "Codex is still writing · Sync will retry automatically" }
                else { status = history.foundSessions ? "Watching Codex activity" : "Waiting for Codex activity in this folder" }
            } else {
                try await readExports(in: folder, config: config, ledger: ledger, token: token)
                try checkCurrent(token)
                status = observer == nil ? "Use Check now to refresh" : "Listening for new activity"
            }
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            status = "Could not read activity"
        }
    }

    private struct HistoryScanResult {
        let foundSessions: Bool
        let activityGrowing: Bool
    }

    private func readHistory(in folder: URL, config: Connection, ledger: URL, token: UInt) async throws -> HistoryScanResult {
        let configured = config.projects ?? [ProjectSelection(workspace: config.workspace, threadIDs: nil,
                                                             destination: selectedProject, since: config.since)]
        // Disabled projects retain their settings for catch-up but need no history on this pass.
        let selections = configured.filter { $0.threadIDs?.isEmpty != true }
        let byWorkspace = Dictionary(selections.map { ($0.workspace, $0) }, uniquingKeysWith: { _, new in new })
        // A historical window is based on recorded exchange time. A backed-up or
        // copied rollout can have a different filesystem date and still contribute.
        let canSkipOldFiles = selections.allSatisfy { $0.until == nil && $0.since != nil }
        let earliest = canSkipOldFiles ? selections.compactMap(\.since).min() : nil
        let entries = try await Self.inBackground {
            try CodexSessionFolder.entries(in: folder, since: earliest).sorted {
                if $0.isCompressed != $1.isCompressed { return !$0.isCompressed }
                if $0.isCompressed, $0.size != $1.size { return $0.size < $1.size }
                return $0.relativePath < $1.relativePath
            }
        }
        try checkCurrent(token)
        let names = Set(entries.map(\.relativePath))
        scannedSessions = scannedSessions.filter { names.contains($0.key) }
        var firstError: Error?
        var activityGrowing = false
        // Import primary projects first. Checking older chats for a project move
        // happens afterwards, so small and newly completed files appear promptly.
        for entry in entries {
            try checkCurrent(token)
            let prior = scannedSessions[entry.relativePath]
            if prior?.entry == entry { continue }
            do {
                let owner: (workspace: String, thread: String)?
                do {
                    owner = try await Self.inBackground { try CodexSessionFolder.owner(of: entry, in: folder) }
                } catch CaptureStoreError.invalidOriginal(let reason) {
                    // A partial header is retried as soon as the file changes. Keep
                    // its diagnosis across polling passes without reading it again.
                    try checkCurrent(token)
                    scannedSessions[entry.relativePath] = SessionScan(entry: entry, owner: nil, checkpoints: [:],
                                                                     headerIssue: entry.size > 0 ? reason : nil)
                    continue
                }
                var scan = SessionScan(entry: entry, owner: owner,
                                       checkpoints: prior.flatMap { entry.canResume(after: $0.entry) ? $0.checkpoints : nil } ?? [:])
                if let owner, let selection = byWorkspace[owner.workspace], selection.threadIDs?.contains(owner.thread) != false {
                    scan.checkpoints[selection.workspace] = try await readSelectedSession(entry, in: folder, selection: selection,
                        thread: owner.thread, relocated: false, checkpoint: scan.checkpoints[selection.workspace], ledger: ledger,
                        fixedDestination: config.projects != nil, token: token)
                }
                try checkCurrent(token)
                scannedSessions[entry.relativePath] = scan
            } catch {
                try checkCurrent(token)
                if firstError == nil { firstError = error }
            }
        }
        for entry in entries {
            try checkCurrent(token)
            guard var scan = scannedSessions[entry.relativePath], scan.entry == entry, !scan.checkedMoves,
                  let owner = scan.owner else { continue }
            do {
                let candidates = selections.filter { $0.workspace != owner.workspace && $0.threadIDs?.contains(owner.thread) != false }
                if !candidates.isEmpty {
                    let additional = try await sessionMembership.additionalWorkspaces(for: entry, in: folder)
                    for selection in candidates where additional.contains(selection.workspace) {
                        try checkCurrent(token)
                        scan.checkpoints[selection.workspace] = try await readSelectedSession(entry, in: folder, selection: selection,
                            thread: owner.thread, relocated: true, checkpoint: scan.checkpoints[selection.workspace], ledger: ledger,
                            fixedDestination: config.projects != nil, token: token)
                    }
                }
                try checkCurrent(token)
                scan.checkedMoves = true
                scannedSessions[entry.relativePath] = scan
            } catch CodexSessionFolder.ReadError.activityGrowing {
                try checkCurrent(token)
                // Keep checkedMoves false. The existing filesystem watcher and
                // fallback timer retry with a fresh entry after the writer settles.
                activityGrowing = true
            } catch {
                try checkCurrent(token)
                if firstError == nil { firstError = error }
            }
        }
        if let message = firstError?.localizedDescription ?? scannedSessions.values.compactMap(\.headerIssue).first {
            error = "Some Codex activity could not be read. " + message
        }
        return HistoryScanResult(foundSessions: !entries.isEmpty, activityGrowing: activityGrowing)
    }

    private func readSelectedSession(_ entry: CodexSessionFolder.Entry, in folder: URL, selection: ProjectSelection,
                                     thread: String, relocated: Bool, checkpoint: CodexRolloutReader.Checkpoint?,
                                     ledger: URL, fixedDestination: Bool, token: UInt) async throws -> CodexRolloutReader.Checkpoint? {
        let filterEnabled = nittyGrittyEnabled
        return try await Self.inBackground {
            let scan = try CompletedScan(entry: entry, root: folder, ledger: ledger, selection: selection, filterEnabled: filterEnabled)
            if checkpoint == nil, scan.completed { return nil }
            let next = try await CodexSessionFolder.read(entry, in: folder, workspace: selection.workspace, since: selection.since,
                until: selection.until, resumeAt: checkpoint, threadIDs: [thread], allowRelocated: relocated, onFollowingPrompt: { ids, prompt in
                    try await self.recordFollowingPrompt(prompt, for: ids, selection: selection, token: token)
                }) { receipt in
                    try await self.importReceipt(receipt, selection: selection, fixedDestination: fixedDestination,
                                                 ledger: ledger, token: token)
                }
            try Task.checkCancellation()
            if entry.isCompressed || next != nil { try scan.digest.write(to: scan.marker, options: .atomic) }
            return next
        }
    }

    private func readExports(in folder: URL, config: Connection, ledger: URL, token: UInt) async throws {
        let entries = try await Self.inBackground { try AIWorkExportFolder.revisions(in: folder) }
        try checkCurrent(token)
        let names = Set(entries.map(\.name))
        processedReceipts = processedReceipts.filter { names.contains($0.key) }
        var failures = 0
        var firstError: Error?
        // The exporter atomically rewrites a receipt when the same turn has new metadata.
        for (name, revision) in entries {
            if let revision, processedReceipts[name] == revision { continue }
            try checkCurrent(token)
            do {
                let receipt = try await Self.inBackground {
                    try AIWorkExportFolder.receipt(named: name, in: folder, revision: revision)
                }
                let selection = ProjectSelection(workspace: config.workspace, threadIDs: nil, destination: selectedProject, since: config.since)
                try await importReceipt(receipt, selection: selection, fixedDestination: false, ledger: ledger, token: token)
                try checkCurrent(token)
                processedReceipts[name] = revision
            } catch {
                try checkCurrent(token)
                failures += 1
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { error = "\(failures) activity file(s) need attention. " + firstError.localizedDescription }
    }

    private func recordFollowingPrompt(_ prompt: String, for ids: [UUID], selection: ProjectSelection, token: UInt) throws {
        try checkCurrent(token)
        let eligible = ids.filter { id in
            guard let path = store.currentCapture(id: id)?.aiWork?.path else { return false }
            return selection.includesFile(path: path, nittyGrittyEnabled: nittyGrittyEnabled)
        }
        try store.addFollowingPrompt(prompt, to: eligible)
    }

    private func importReceipt(_ receipt: AIWorkReceipt, selection: ProjectSelection, fixedDestination: Bool,
                               ledger: URL, token: UInt) async throws {
        try checkCurrent(token)
        guard receipt.source == "Codex", receipt.workspace == selection.workspace,
              selection.includes(threadID: receipt.threadID, date: receipt.occurredAt) else { return }
        let deliveries = receipt.deliverableOutputs
        let allowed = deliveries.filter { selection.includesFile(path: $0.path, nittyGrittyEnabled: nittyGrittyEnabled) }
        let scopedIDs: Set<UUID>? = nittyGrittyEnabled && selection.fileTypes != nil
            ? Set(allowed.map { receipt.provenance(for: $0).captureID }) : nil
        guard !allowed.isEmpty else {
            if scopedIDs == nil, !receipt.outputs.isEmpty || store.currentCapture(id: receipt.provenance(for: nil).captureID) != nil {
                try store.enrichRecordedAIWork(receipt)
            }
            return
        }
        let marker = try AIWorkExportFolder.completionMarker(for: receipt, in: ledger)
        let project = fixedDestination ? selection.destination : selectedProject
        var remaining: Set<String>
        if FileManager.default.fileExists(atPath: marker.path) {
            guard let size = try marker.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 128 * 1024 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if size > 2 {
                // The pending subset includes eligible outputs deliberately deferred by a
                // type selection, plus outputs of an interrupted import or legacy backfill.
                remaining = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: marker))
            } else {
                remaining = legacyReferences(for: receipt, among: deliveries, markerSize: size)
                guard !remaining.isEmpty else {
                    try store.enrichRecordedAIWork(receipt, only: scopedIDs)
                    return
                }
                try JSONEncoder().encode(remaining).write(to: marker, options: .atomic)
            }
        } else {
            remaining = Set(deliveries.map(\.id))
            try JSONEncoder().encode(remaining).write(to: marker, options: .atomic)
        }
        let pending = allowed.filter { remaining.contains($0.id) }
        guard !pending.isEmpty else {
            try store.enrichRecordedAIWork(receipt, only: scopedIDs)
            return
        }
        var incoming = receipt
        incoming.outputs = try pending.filter { try !store.wasRemovedAIOutput(receipt.provenance(for: $0).captureID) }
        if !incoming.outputs.isEmpty {
            _ = try await store.importAIWork(incoming, projectName: project, enrichOnly: scopedIDs,
                didImport: { [weak self] capture in self?.onImport?([capture]) },
                commitGuard: { self.generation == token && !Task.isCancelled && (fixedDestination || self.selectedProject == project) })
        }
        try checkCurrent(token)
        remaining.subtract(pending.map(\.id))
        let state = remaining.isEmpty ? Data([2, 0]) : try JSONEncoder().encode(remaining)
        try state.write(to: marker, options: .atomic)
    }

    private func legacyReferences(for receipt: AIWorkReceipt, among deliveries: [AIWorkReceipt.Output],
                                  markerSize: Int) -> Set<String> {
        let references = deliveries.filter { $0.operation == "referenced" }
        guard !references.isEmpty else { return [] }
        let anchor = receipt.provenance(for: nil)
        let ids = [anchor.captureID] + receipt.outputs.filter { $0.operation != "referenced" }
            .map { receipt.provenance(for: $0).captureID }
        let retained = ids.compactMap { store.currentCapture(id: $0) }.filter {
            $0.aiWork?.matchesTurn(anchor) == true && !store.workspace.isCaptureArchived($0, in: store.captures)
        }
        guard !retained.isEmpty else { return [] }
        let recovered = receipt.recoveredCompletionAfterCommentary && retained.allSatisfy { $0.aiWork?.assistantReply == nil }
        return Set(references.filter {
            markerSize == 0 || recovered || (markerSize == 1 && receipt.newlyLinkedOutputIDs.contains($0.id))
        }.map(\.id))
    }

    private func checkCurrent(_ token: UInt) throws {
        guard generation == token else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private nonisolated static func inBackground<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: .utility) { try Task.checkCancellation(); return try await work() }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }
}
