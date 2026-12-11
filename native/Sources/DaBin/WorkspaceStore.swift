import Foundation
import Combine

enum WorkspaceMode: String, CaseIterable, Codable, Identifiable {
    case collection, clipboard, shelf, scratchpad
    var id: String { rawValue }
    var title: String {
        switch self {
        case .collection: return "Explorer"
        case .clipboard: return "Clipboard"
        case .shelf: return "Shelf"
        case .scratchpad: return "Notes"
        }
    }
    var symbol: String {
        switch self {
        case .collection: return "folder"
        case .clipboard: return "doc.on.clipboard"
        case .shelf: return "tray.full"
        case .scratchpad: return "note.text"
        }
    }
}

enum WorkspaceDateFilter: String, CaseIterable, Codable, Identifiable {
    case anytime, today, lastSevenDays, lastThirtyDays
    var id: String { rawValue }
    var title: String {
        switch self {
        case .anytime: return "Any date"
        case .today: return "Today"
        case .lastSevenDays: return "Last 7 days"
        case .lastThirtyDays: return "Last 30 days"
        }
    }
    func includes(_ day: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        WorkspaceDateWindow(filter: self, now: now, calendar: calendar).includes(day: day)
    }
}

enum WorkspaceOriginFilter: String, CaseIterable, Codable, Identifiable {
    case all, clipboard, manual, screenshots
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "Every source"
        case .clipboard: return "Automatic copies"
        case .manual: return "Manual captures"
        case .screenshots: return "Screenshots"
        }
    }
    func includes(_ origin: CaptureOrigin) -> Bool {
        switch self {
        case .all: return true
        case .clipboard: return origin == .automaticClipboard
        case .manual: return origin == .manual
        case .screenshots: return origin == .automaticScreenshot
        }
    }
}

struct WorkspaceScratchpad: Codable, Equatable {
    var text: String
    var projectName: String?
    var updatedAt: Date
    /// Flat RTFD keeps formatting and embedded attachments in one local value.
    /// Text remains the searchable, readable compatibility projection.
    var richTextRTFD: Data? = nil
    static let maximumRichTextBytes = 16 * 1_024 * 1_024
}

struct WorkspaceDeletedScratchpad: Codable, Equatable, Identifiable {
    let id: UUID
    let note: WorkspaceScratchpad
    let deletedAt: Date

    /// Older workspaces kept this choice on the project, even while a note was in the trash.
    var wasArchived: Bool?

    init(id: UUID = UUID(), note: WorkspaceScratchpad, deletedAt: Date = Date(), wasArchived: Bool = false) {
        self.id = id; self.note = note; self.deletedAt = deletedAt; self.wasArchived = wasArchived
    }
}

/// Supplemental organization references existing immutable captures. Shelf and
/// snippet removal never removes a capture, its managed copy, or an external file.
struct WorkspaceSnapshot: Codable, Equatable {
    var schemaVersion = 1
    var scratchpads: [String: WorkspaceScratchpad] = [:]
    /// Additive recovery data; older workspaces omit this field.
    var deletedScratchpads: [WorkspaceDeletedScratchpad]?
    /// The deletion commits before the draft sidecar is rewritten. Keep recent
    /// deletion dates so stale autosave drafts cannot recreate removed projects.
    var projectDeletionDates: [String: Date]?
    /// Optional so workspaces written before project colors remain readable.
    /// Keys are the exact persisted project names; values are six RGB hex digits.
    var projectColors: [String: String]?
    /// Global key chords are opt-in for each project on this Mac.
    var projectShortcuts: [String: GlobalShortcutBinding]?
    /// Optional organization flags keep older workspace snapshots readable.
    var archivedProjects: [String]?
    /// Personal ordering of project names across scopes. Missing in older archives.
    var projectOrder: [String]?
    var archivedCaptureIDs: [UUID]?
    var archivedNoteProjectKeys: [String]?
    var shelfCaptureIDs: [UUID] = []
    var snippetNames: [String: String] = [:]
    var processedInboxIDs: [UUID] = []
    var mode: WorkspaceMode = .collection
    var selectedProject: String?
    var selectedCaptureID: UUID?
    /// Optional so the first workspace schema remains readable after upgrade.
    var projectSelections: [String: UUID]?
    var sourceApplication: String?
    var dateFilter: WorkspaceDateFilter = .anytime
    var originFilter: WorkspaceOriginFilter = .all
    var snippetsOnly = false
    // Optional fields keep older workspace archives readable.
    var explorerUnfiledOnly: Bool?
    var explorerGrouping: ExplorerGrouping?
    var explorerQuery: String?
    var explorerShowsDailyFiles: Bool?
    /// Optional for older workspaces. Each complete project order can include
    /// both capture identities and that project's scratchpad identity.
    var projectResumeHistory: [String: [ProjectResumeAction]]?
    var projectItemOrders: [String: [String]]?

    static func projectKey(_ name: String?) -> String { name.map { "project:" + $0 } ?? "inbox:" }

    func orderedProjectNames(_ names: Set<String>) -> [String] {
        var remaining = names
        let saved = (projectOrder ?? []).filter { remaining.remove($0) != nil }
        return saved + remaining.sorted {
            let comparison = $0.localizedStandardCompare($1)
            return comparison == .orderedSame ? $0 < $1 : comparison == .orderedAscending
        }
    }

    func validated() throws -> WorkspaceSnapshot {
        guard schemaVersion == 1, hasValidResumeHistory, scratchpads.count <= 5_000,
              (projectDeletionDates?.count ?? 0) <= 5_000,
              projectDeletionDates?.allSatisfy({
                  WorkspaceStore.isValidProjectName($0.key) && $0.value.timeIntervalSinceReferenceDate.isFinite
              }) != false,
              (deletedScratchpads?.count ?? 0) <= 5_000,
              Set((deletedScratchpads ?? []).map(\.id)).count == (deletedScratchpads?.count ?? 0),
              deletedScratchpads?.allSatisfy({ deleted in
                  !deleted.note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && deleted.note.text.utf8.count <= 1_000_000
                    && (deleted.note.richTextRTFD?.count ?? 0) <= WorkspaceScratchpad.maximumRichTextBytes
                    && (deleted.note.projectName?.count ?? 0) <= 180
                    && deleted.note.updatedAt.timeIntervalSinceReferenceDate.isFinite
                    && deleted.deletedAt.timeIntervalSinceReferenceDate.isFinite
              }) != false,
              (selectedProject?.count ?? 0) <= 180, (sourceApplication?.count ?? 0) <= 250,
              (explorerQuery?.count ?? 0) <= 2_000,
              ProjectWorkspaceOrdering.isValid(projectItemOrders),
              (projectSelections?.count ?? 0) <= 5_001,
              projectSelections?.keys.allSatisfy({ $0 == "inbox:" || ($0.hasPrefix("project:") && $0.count <= 188) }) != false,
              (projectOrder?.count ?? 0) <= 500_000,
              Set(projectOrder ?? []).count == (projectOrder?.count ?? 0),
              projectOrder?.allSatisfy({ !$0.isEmpty && $0.count <= 180 }) != false,
              (archivedProjects?.count ?? 0) <= 5_000,
              Set(archivedProjects ?? []).count == (archivedProjects?.count ?? 0),
              archivedProjects?.allSatisfy({ name in
                  WorkspaceStore.isValidProjectName(name) && scratchpads[Self.projectKey(name)]?.projectName == name
              }) != false,
              (archivedCaptureIDs?.count ?? 0) <= 100_000,
              Set(archivedCaptureIDs ?? []).count == (archivedCaptureIDs?.count ?? 0),
              (archivedNoteProjectKeys?.count ?? 0) <= 5_001,
              Set(archivedNoteProjectKeys ?? []).count == (archivedNoteProjectKeys?.count ?? 0),
              archivedNoteProjectKeys?.allSatisfy({ key in
                  key == "inbox:" || (key.hasPrefix("project:") && WorkspaceStore.isValidProjectName(String(key.dropFirst(8))))
              }) != false,
              (projectShortcuts?.count ?? 0) <= 5_000,
              projectShortcuts?.keys.allSatisfy({ name in
                  WorkspaceStore.isValidProjectName(name) && scratchpads[Self.projectKey(name)]?.projectName == name
              }) != false,
              (projectColors?.count ?? 0) <= 5_000,
              projectColors?.allSatisfy({ name, hex in
                  WorkspaceStore.isValidProjectName(name)
                    && WorkspaceStore.isValidProjectColorHex(hex)
                    && scratchpads[Self.projectKey(name)]?.projectName == name
              }) != false,
              shelfCaptureIDs.count <= 100_000, snippetNames.count <= 100_000,
              Set(snippetNames.keys.compactMap(UUID.init(uuidString:))).count == snippetNames.count,
              processedInboxIDs.count <= 500_000,
              Set(shelfCaptureIDs).count == shelfCaptureIDs.count,
              Set(processedInboxIDs).count == processedInboxIDs.count,
              scratchpads.allSatisfy({ key, value in
                  key == Self.projectKey(value.projectName) && value.text.utf8.count <= 1_000_000
                    && (value.richTextRTFD?.count ?? 0) <= WorkspaceScratchpad.maximumRichTextBytes
                    && (value.projectName?.count ?? 0) <= 180
                    && value.updatedAt.timeIntervalSinceReferenceDate.isFinite
              }), snippetNames.allSatisfy({ UUID(uuidString: $0.key) != nil && !$0.value.isEmpty && $0.value.count <= 120 }) else {
            throw WorkspaceError.invalidArchive
        }
        return resolvingNoteArchiveOwnership()
    }

    mutating func recordProjectDeletion(_ project: String, at date: Date) {
        var dates = projectDeletionDates ?? [:]
        if dates.count == 5_000, dates[project] == nil,
           let oldest = dates.min(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key {
            dates.removeValue(forKey: oldest)
        }
        dates[project] = max(date, dates[project] ?? date)
        projectDeletionDates = dates
    }

    private func resolvingNoteArchiveOwnership() -> WorkspaceSnapshot {
        var value = self
        let archivedKeys = Set(archivedNoteProjectKeys ?? [])
        if let receipts = deletedScratchpads, receipts.contains(where: { $0.wasArchived == nil }) {
            // Legacy receipts had only a per-project archive flag. Preserve its
            // original restore behavior before releasing any empty project slot.
            value.deletedScratchpads = receipts.map { old in
                var receipt = old
                if receipt.wasArchived == nil {
                    receipt.wasArchived = archivedKeys.contains(Self.projectKey(receipt.note.projectName))
                }
                return receipt
            }
        }
        if let keys = archivedNoteProjectKeys {
            let authored = keys.filter { scratchpads[$0]?.text.isEmpty == false }
            value.archivedNoteProjectKeys = authored.isEmpty ? nil : authored
        }
        return value
    }

    /// Restore is additive and refuses ambiguous replacements of authored text.
    static func merging(_ backup: WorkspaceSnapshot, into workspace: WorkspaceSnapshot,
                        existingCaptures: [CaptureSnapshot] = []) throws -> WorkspaceSnapshot {
        let incoming = try backup.validated()
        let current = try workspace.validated()
        let existingByID = Dictionary(existingCaptures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existingProjects = Set(existingCaptures.filter { $0.deletedAt == nil }.compactMap { capture in
            if let parent = capture.parentTaskID.flatMap({ existingByID[$0] }) { return parent.projectName }
            return capture.projectName
        })
        // A restored library must not install global key bindings on this Mac.
        // Keep the shortcuts already chosen here through the additive merge.
        var result = current
        try result.mergeResumeHistory(incoming)
        for (key, note) in incoming.scratchpads {
            guard let existing = current.scratchpads[key], !existing.text.isEmpty else {
                result.scratchpads[key] = note
                continue
            }
            // Clearing the rich editor leaves an encoded, empty RTFD. A blank
            // backup note cannot replace text already authored in this workspace.
            guard !note.text.isEmpty else { continue }
            guard existing.text == note.text,
                  existing.richTextRTFD == nil || note.richTextRTFD == nil || existing.richTextRTFD == note.richTextRTFD else {
                throw WorkspaceError.restoreConflict(note.projectName ?? "Inbox scratchpad")
            }
            // Formatting carries its original text. Canonically equivalent
            // Unicode can still have different bytes from the local note.
            if existing.richTextRTFD == nil, note.richTextRTFD != nil,
               existing.text.utf8.elementsEqual(note.text.utf8) {
                result.scratchpads[key] = note
            }
        }
        var deleted = result.deletedScratchpads ?? []
        var deletedByID = Dictionary(uniqueKeysWithValues: deleted.map { ($0.id, $0) })
        for receipt in incoming.deletedScratchpads ?? [] {
            if let existing = deletedByID[receipt.id] {
                // Renaming a project rehomes its deleted notes. Keep the local
                // placement and visibility when the same receipt still owns
                // the exact authored content and both original timestamps.
                guard existing.note.text.utf8.elementsEqual(receipt.note.text.utf8),
                      existing.note.richTextRTFD == receipt.note.richTextRTFD,
                      existing.note.updatedAt == receipt.note.updatedAt,
                      existing.deletedAt == receipt.deletedAt else {
                    throw WorkspaceError.restoreConflict((receipt.note.projectName ?? "Unfiled") + " deleted notes")
                }
            } else {
                deleted.append(receipt); deletedByID[receipt.id] = receipt
            }
        }
        if !deleted.isEmpty { result.deletedScratchpads = deleted }
        for (id, name) in incoming.snippetNames {
            if let existing = result.snippetNames[id], existing != name { throw WorkspaceError.restoreConflict("Snippet: " + existing) }
            result.snippetNames[id] = name
        }
        var shelf = Set(result.shelfCaptureIDs)
        result.shelfCaptureIDs += incoming.shelfCaptureIDs.filter { shelf.insert($0).inserted }
        var processed = Set(result.processedInboxIDs)
        result.processedInboxIDs += incoming.processedInboxIDs.filter { processed.insert($0).inserted }
        if let selections = incoming.projectSelections {
            var currentSelections = result.projectSelections ?? [:]
            for (key, value) in selections where currentSelections[key] == nil { currentSelections[key] = value }
            result.projectSelections = currentSelections
        }
        if let incomingColors = incoming.projectColors {
            var currentColors = result.projectColors ?? [:]
            for (name, color) in incomingColors where currentColors[name] == nil {
                currentColors[name] = color
            }
            result.projectColors = currentColors
        }
        var archived = Set(result.archivedProjects ?? [])
        for name in incoming.archivedProjects ?? [] where current.scratchpads[Self.projectKey(name)] == nil
            && !existingProjects.contains(name) {
            archived.insert(name)
        }
        result.archivedProjects = archived.isEmpty ? nil : archived.sorted()
        // A backup adds missing content. It must not reverse a later Restore
        // action for a capture already present in this archive.
        let incomingArchives = (incoming.archivedCaptureIDs ?? []).filter { existingByID[$0] == nil }
        let captureArchives = Set(result.archivedCaptureIDs ?? []).union(incomingArchives)
        result.archivedCaptureIDs = captureArchives.isEmpty ? nil : captureArchives.sorted { $0.uuidString < $1.uuidString }
        var noteArchives = Set(result.archivedNoteProjectKeys ?? [])
        // An empty project marker is not an existing authored note. When the
        // backup fills that empty slot, retain the incoming note's visibility.
        for key in incoming.archivedNoteProjectKeys ?? [] where current.scratchpads[key]?.text.isEmpty != false {
            noteArchives.insert(key)
        }
        result.archivedNoteProjectKeys = noteArchives.isEmpty ? nil : noteArchives.sorted()
        if let restoredOrder = incoming.projectOrder {
            let currentNames = existingProjects.union(current.scratchpads.values.compactMap(\.projectName))
            let existingOrder = current.orderedProjectNames(currentNames)
            result.projectOrder = existingOrder + restoredOrder.filter { !currentNames.contains($0) }
        }
        if let incomingOrders = incoming.projectItemOrders {
            var orders = result.projectItemOrders ?? [:]
            for (scope, incomingIDs) in incomingOrders {
                let currentIDs = orders[scope] ?? []
                let existing = Set(currentIDs)
                orders[scope] = currentIDs + incomingIDs.filter { !existing.contains($0) }
            }
            result.projectItemOrders = orders
        }
        return try result.validated()
    }
}

enum WorkspaceError: LocalizedError {
    case invalidArchive, unavailable(String), restoreConflict(String), missingContent, emptyCollection
    case invalidProjectName, invalidProjectColor
    case deletedScratchpadUnavailable, scratchpadRestoreConflict(String)
    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "The saved workspace could not be read safely. Your existing file has been preserved."
        case .unavailable(let message): return "The workspace could not be saved. " + message
        case .restoreConflict(let name): return "The backup contains different workspace text for \(name). Your current notes were kept."
        case .missingContent: return "This item has no available text to copy."
        case .emptyCollection: return "Add items to the shelf before exporting."
        case .invalidProjectName: return "Enter a project name between 1 and 180 characters without line breaks."
        case .invalidProjectColor: return "Choose a valid six-digit RGB project color."
        case .deletedScratchpadUnavailable: return "This deleted note is no longer available."
        case .scratchpadRestoreConflict(let project):
            return "\(project) already has notes. Keep or clear them before restoring this note. Your deleted note was kept."
        }
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    /// A navigation choice for this session. Both presentations use the same archive.
    @Published var showsOrbitProjectBoard = true
    /// Exact calendar dates are browsing state, like a project's date selection.
    /// Keep them in session history instead of changing the workspace schema.
    @Published private(set) var selectedDateRange: ProjectDateSelection?

    /// Keep parsed state and its exact stored representation together when a
    /// transaction must later prove that the same authored workspace remains.
    struct StoredSnapshot {
        let snapshot: WorkspaceSnapshot
        let bytes: Data
    }

    static let filename = "Workspace.json"
    static let maximumSnapshotBytes = 64_000_000
    nonisolated static let defaultProjectColorHex = "7568D8"
    let root: URL
    // A shelf pin or navigation change leaves the searchable content intact.
    private(set) var snippetSearchRevision: UInt = 0
    private(set) var noteSearchRevision: UInt = 0
    private(set) var cardVisibilityRevision: UInt = 0
    @Published private(set) var snapshot = WorkspaceSnapshot() {
        didSet {
            if oldValue.snippetNames != snapshot.snippetNames { snippetSearchRevision &+= 1 }
            if oldValue.scratchpads != snapshot.scratchpads { noteSearchRevision &+= 1 }
            if oldValue.archivedCaptureIDs != snapshot.archivedCaptureIDs
                || oldValue.archivedProjects != snapshot.archivedProjects
                || oldValue.archivedNoteProjectKeys != snapshot.archivedNoteProjectKeys {
                cardVisibilityRevision &+= 1
            }
            if oldValue.archivedCaptureIDs != snapshot.archivedCaptureIDs {
                archivedCaptureIDs = Set(snapshot.archivedCaptureIDs ?? [])
            }
            if oldValue.archivedProjects != snapshot.archivedProjects {
                archivedProjects = Set(snapshot.archivedProjects ?? [])
            }
            if oldValue.shelfCaptureIDs != snapshot.shelfCaptureIDs {
                shelfCaptureIDs = Set(snapshot.shelfCaptureIDs)
            }
            if oldValue.processedInboxIDs != snapshot.processedInboxIDs {
                processedInboxIDs = Set(snapshot.processedInboxIDs)
            }
        }
    }
    @Published private(set) var error: String?
    /// The legacy draft format also stores plain text. Project it from the
    /// editable document so both representations always describe the same edit.
    var pendingScratchpads: [String: String] { pendingScratchpadNotes.mapValues(\.text) }
    @Published private(set) var pendingScratchpadNotes: [String: WorkspaceScratchpad] = [:] {
        didSet {
            if oldValue != pendingScratchpadNotes { noteSearchRevision &+= 1 }
        }
    }
    private var scratchpadSaveTask: Task<Void, Never>?
    private var unreadable = false
    var failureInjector: (() throws -> Void)?

    init(root: URL) {
        self.root = root
        do {
            snapshot = try Self.readSnapshot(at: root) ?? WorkspaceSnapshot()
            archivedCaptureIDs = Set(snapshot.archivedCaptureIDs ?? [])
            archivedProjects = Set(snapshot.archivedProjects ?? [])
            shelfCaptureIDs = Set(snapshot.shelfCaptureIDs)
            processedInboxIDs = Set(snapshot.processedInboxIDs)
        }
        catch { self.error = error.localizedDescription; unreadable = true }
        // Restored older workspaces may select a now-archived project. Keep
        // ordinary browsing in a visible scope, after recovery has completed.
        if !unreadable, let selected = snapshot.selectedProject, isProjectArchived(selected) {
            do {
                if try !ManagementTransaction.hasPending(in: root) {
                    var next = snapshot
                    next.selectedProject = nil; next.selectedCaptureID = nil; next.explorerUnfiledOnly = true
                    try save(next)
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    var mode: WorkspaceMode {
        get { snapshot.mode }
        set { updatePreference { $0.mode = newValue } }
    }
    var selectedProject: String? {
        get { snapshot.selectedProject }
        set {
            do { try selectProject(newValue, unfiledOnly: explorerUnfiledOnly) }
            catch { self.error = error.localizedDescription }
        }
    }

    /// Project and Unfiled are one browsing destination. Publish it only after
    /// the complete selection scope has been written successfully.
    func selectProject(_ project: String?, unfiledOnly: Bool) throws {
        let next = projectScope(project, unfiledOnly: unfiledOnly)
        guard next != snapshot else { return }
        try save(next)
    }

    /// Back/Forward restores the destination and its selection/preferences in
    /// one write, before AppState moves the history cursor or displayed route.
    func restoreNavigationScope(project: String?, presentation: NavigationWorkspacePresentation) throws {
        var next = projectScope(project, unfiledOnly: presentation.unfiledOnly)
        next.mode = presentation.mode; next.sourceApplication = presentation.source
        next.dateFilter = presentation.selectedDateRange == nil ? presentation.dateFilter : .anytime
        next.originFilter = presentation.originFilter
        next.snippetsOnly = presentation.snippetsOnly; next.explorerGrouping = presentation.grouping
        next.explorerQuery = String(presentation.query.prefix(2_000)); next.explorerShowsDailyFiles = presentation.dailyFiles
        var selections = next.projectSelections ?? [:]
        selections[WorkspaceSnapshot.projectKey(project)] = presentation.selectedID
        next.projectSelections = selections; next.selectedCaptureID = presentation.selectedID
        if next != snapshot { try save(next) }
        if selectedDateRange != presentation.selectedDateRange { selectedDateRange = presentation.selectedDateRange }
        if showsOrbitProjectBoard != presentation.showsOrbitProjectBoard {
            showsOrbitProjectBoard = presentation.showsOrbitProjectBoard
        }
    }

    private func projectScope(_ project: String?, unfiledOnly: Bool) -> WorkspaceSnapshot {
        var next = snapshot
        if next.projectSelections == nil, let current = next.selectedCaptureID {
            next.projectSelections = [WorkspaceSnapshot.projectKey(next.selectedProject): current]
        }
        next.selectedProject = project
        if unfiledOnly || next.explorerUnfiledOnly != nil { next.explorerUnfiledOnly = unfiledOnly }
        return next
    }
    var selectedCaptureID: UUID? {
        get {
            if let selections = snapshot.projectSelections { return selections[WorkspaceSnapshot.projectKey(snapshot.selectedProject)] }
            return snapshot.selectedCaptureID
        }
        set { updatePreference {
            var selections = $0.projectSelections ?? [:]
            selections[WorkspaceSnapshot.projectKey($0.selectedProject)] = newValue
            $0.projectSelections = selections
            $0.selectedCaptureID = newValue
        } }
    }
    var sourceApplication: String? {
        get { snapshot.sourceApplication }
        set { updatePreference { $0.sourceApplication = newValue } }
    }
    var dateFilter: WorkspaceDateFilter {
        get { snapshot.dateFilter }
        set {
            var next = snapshot
            next.dateFilter = newValue
            do {
                if next != snapshot { try save(next) }
                if selectedDateRange != nil { selectedDateRange = nil }
            } catch { self.error = error.localizedDescription }
        }
    }
    var hasDateFilter: Bool { selectedDateRange != nil || dateFilter != .anytime }
    var dateFilterTitle: String { selectedDateRange?.displayTitle ?? dateFilter.title }
    var dateFilterKey: String { selectedDateRange?.cacheKey ?? dateFilter.rawValue }

    /// Commit the preference before publishing the exact selection. If its
    /// write fails, the existing date scope remains active and an error is shown.
    func selectDates(_ selection: ProjectDateSelection) {
        var next = snapshot
        next.dateFilter = .anytime
        do {
            if next != snapshot { try save(next) }
            if selectedDateRange != selection { selectedDateRange = selection }
        } catch { self.error = error.localizedDescription }
    }

    func includesDate(_ day: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        selectedDateRange?.includes(day: day) ?? dateFilter.includes(day, now: now, calendar: calendar)
    }
    var originFilter: WorkspaceOriginFilter {
        get { snapshot.originFilter }
        set { updatePreference { $0.originFilter = newValue } }
    }
    var snippetsOnly: Bool {
        get { snapshot.snippetsOnly }
        set { updatePreference { $0.snippetsOnly = newValue } }
    }
    var explorerUnfiledOnly: Bool {
        get { snapshot.explorerUnfiledOnly ?? false }
        set { updatePreference { $0.explorerUnfiledOnly = newValue } }
    }
    var explorerGrouping: ExplorerGrouping {
        get { snapshot.explorerGrouping ?? .type }
        set { updatePreference { $0.explorerGrouping = newValue } }
    }
    var explorerQuery: String {
        get { snapshot.explorerQuery ?? "" }
        set { updatePreference { $0.explorerQuery = String(newValue.prefix(2_000)) } }
    }
    var explorerShowsDailyFiles: Bool {
        get { snapshot.explorerShowsDailyFiles ?? false }
        set { updatePreference { $0.explorerShowsDailyFiles = newValue } }
    }
    private var archivedCaptureIDs = Set<UUID>()
    private var archivedProjects = Set<String>()
    private(set) var shelfCaptureIDs = Set<UUID>()
    private(set) var processedInboxIDs = Set<UUID>()
    var allProjectNames: [String] { snapshot.orderedProjectNames(Set(snapshot.scratchpads.values.compactMap(\.projectName))) }
    var projectNames: [String] { allProjectNames.filter { !isProjectArchived($0) } }
    func isProjectArchived(_ name: String) -> Bool { archivedProjects.contains(name) }

    /// Callers validate that the destination is an independent task.
    func allowsNewAttachments(to task: Capture) -> Bool {
        !unreadable && !archivedCaptureIDs.contains(task.id) && task.projectName.map(isProjectArchived) != true
    }
    func isCaptureArchived(_ capture: Capture, in records: [Capture]) -> Bool {
        if archivedCaptureIDs.contains(capture.id) { return true }
        if let parentID = capture.parentTaskID, let parent = records.first(where: { $0.id == parentID }) {
            return archivedCaptureIDs.contains(parentID) || parent.projectName.map(isProjectArchived) == true
        }
        return capture.projectName.map(isProjectArchived) == true
    }
    func isNoteArchived(project: String?) -> Bool {
        snapshot.archivedNoteProjectKeys?.contains(WorkspaceSnapshot.projectKey(project)) == true
            || project.map(isProjectArchived) == true
    }
    var scratchpads: [WorkspaceScratchpad] {
        var notes = snapshot.scratchpads
        notes.merge(pendingScratchpadNotes) { _, pending in pending }
        return notes.values.filter { !$0.text.isEmpty }.sorted { $0.updatedAt > $1.updatedAt }
    }
    var deletedScratchpads: [WorkspaceDeletedScratchpad] {
        (snapshot.deletedScratchpads ?? []).sorted {
            $0.deletedAt == $1.deletedAt ? $0.id.uuidString < $1.id.uuidString : $0.deletedAt > $1.deletedAt
        }
    }
    var hasUnsavedChanges: Bool { !pendingScratchpadNotes.isEmpty }

    func projectColorHex(for name: String?) -> String? {
        guard let name, Self.isValidProjectName(name) else { return nil }
        return snapshot.projectColors?[name]?.uppercased() ?? Self.defaultProjectColorHex
    }

    /// Creates the project marker and its appearance in one atomic workspace write.
    func createProject(name: String, colorHex: String) throws {
        guard let normalizedName = Self.normalizedProjectName(name) else {
            throw WorkspaceError.invalidProjectName
        }
        guard let normalizedColor = Self.normalizedProjectColorHex(colorHex) else {
            throw WorkspaceError.invalidProjectColor
        }
        var next = snapshot
        let key = WorkspaceSnapshot.projectKey(normalizedName)
        if next.scratchpads[key] == nil {
            next.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: normalizedName, updatedAt: Date())
        }
        var colors = next.projectColors ?? [:]
        colors[normalizedName] = normalizedColor
        next.projectColors = colors
        try save(next)
    }

    /// Assigning a color also persists an empty scratchpad marker so the project
    /// remains available even when its last capture is later moved elsewhere.
    func setProjectColor(hex: String, for name: String) throws {
        guard let normalizedName = Self.normalizedProjectName(name) else {
            throw WorkspaceError.invalidProjectName
        }
        guard let normalizedColor = Self.normalizedProjectColorHex(hex) else {
            throw WorkspaceError.invalidProjectColor
        }
        var next = snapshot
        let key = WorkspaceSnapshot.projectKey(normalizedName)
        if next.scratchpads[key] == nil {
            next.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: normalizedName, updatedAt: Date())
        }
        var colors = next.projectColors ?? [:]
        colors[normalizedName] = normalizedColor
        next.projectColors = colors
        try save(next)
    }

    func scratchpad(project: String?) -> String {
        scratchpadNote(project: project).text
    }
    func scratchpadNote(project: String?) -> WorkspaceScratchpad {
        let key = WorkspaceSnapshot.projectKey(project)
        return pendingScratchpadNotes[key] ?? snapshot.scratchpads[key]
            ?? WorkspaceScratchpad(text: "", projectName: project, updatedAt: Date())
    }
    func snippetName(for captureID: UUID) -> String? { snapshot.snippetNames[captureID.uuidString] }

    func setScratchpad(text: String, project: String?) throws {
        try setScratchpad(text: text, richTextRTFD: nil, project: project)
    }

    func setScratchpad(text: String, richTextRTFD: Data?, project: String?) throws {
        let name = project.map { String($0.prefix(180)) }
        try setScratchpad(note: WorkspaceScratchpad(text: text, projectName: name, updatedAt: Date(), richTextRTFD: richTextRTFD))
    }

    func setScratchpad(note: WorkspaceScratchpad) throws {
        stageScratchpad(note: note, scheduleSave: false)
        let key = WorkspaceSnapshot.projectKey(note.projectName)
        if let pending = pendingScratchpadNotes[key] { try commitScratchpads([key: pending]) }
    }

    func stageScratchpad(text: String, richTextRTFD: Data?, project: String?) {
        stageScratchpad(note: WorkspaceScratchpad(text: text, projectName: project,
                                                updatedAt: Date(), richTextRTFD: richTextRTFD), scheduleSave: true)
    }

    /// Own the complete edit immediately; coalesce disk IO without making the
    /// view own recovery data. A failed write leaves the full document pending.
    private func stageScratchpad(note: WorkspaceScratchpad, scheduleSave: Bool) {
        let key = WorkspaceSnapshot.projectKey(note.projectName)
        let current = scratchpadNote(project: note.projectName)
        guard current.text != note.text || current.richTextRTFD != note.richTextRTFD
                || pendingScratchpadNotes[key] != nil || snapshot.scratchpads[key] == nil else { return }
        pendingScratchpadNotes[key] = note
        // A single-project save must not retire another project's queued autosave.
        guard scheduleSave else { return }
        scratchpadSaveTask?.cancel()
        scratchpadSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            do { try self.flushPendingScratchpads() } catch { self.error = error.localizedDescription }
        }
    }

    func flushPendingScratchpads() throws {
        scratchpadSaveTask?.cancel(); scratchpadSaveTask = nil
        guard !pendingScratchpadNotes.isEmpty else { return }
        try commitScratchpads(pendingScratchpadNotes)
    }

    private func commitScratchpads(_ pending: [String: WorkspaceScratchpad]) throws {
        var next = snapshot
        next.scratchpads.merge(pending) { _, edited in edited }
        try save(next)
        pendingScratchpadNotes = pendingScratchpadNotes.filter { pending[$0.key] != $0.value }
        cancelScratchpadSaveIfIdle()
    }

    private func cancelScratchpadSaveIfIdle() {
        guard !hasUnsavedChanges else { return }
        scratchpadSaveTask?.cancel()
        scratchpadSaveTask = nil
    }

    nonisolated static func isValidScratchpadDraftKey(_ key: String) -> Bool {
        key == "inbox:" || (key.hasPrefix("project:") && isValidProjectName(String(key.dropFirst("project:".count))))
    }

    /// Recovery restores drafts without applying commit validation or replacing
    /// saved notes. A previously saved exact match needs no pending draft.
    func restorePendingScratchpads(_ drafts: [String: String]) {
        for (key, text) in drafts where Self.isValidScratchpadDraftKey(key) {
            let project = key == "inbox:" ? nil : String(key.dropFirst(8))
            guard canRecoverScratchpadDraft(project: project, editedAt: nil) else { continue }
            guard snapshot.scratchpads[key]?.text != text,
                  pendingScratchpadNotes[key]?.text != text else { continue }
            pendingScratchpadNotes[key] = WorkspaceScratchpad(text: text, projectName: project,
                updatedAt: snapshot.scratchpads[key]?.updatedAt ?? Date())
        }
        if hasUnsavedChanges {
            error = "Unsaved project notes were recovered. Your draft text is kept separately from saved notes."
        }
    }

    func restorePendingScratchpadNotes(_ drafts: [String: WorkspaceScratchpad]) {
        for (key, note) in drafts where Self.isValidScratchpadDraftKey(key)
            && key == WorkspaceSnapshot.projectKey(note.projectName) {
            guard canRecoverScratchpadDraft(project: note.projectName, editedAt: note.updatedAt) else { continue }
            guard snapshot.scratchpads[key]?.text != note.text
                    || snapshot.scratchpads[key]?.richTextRTFD != note.richTextRTFD else { continue }
            pendingScratchpadNotes[key] = note
        }
        if hasUnsavedChanges { error = "Unsaved project notes were recovered. Your draft is kept separately from saved notes." }
    }

    func canRecoverScratchpadDraft(project: String?, editedAt: Date?) -> Bool {
        guard let project, let deletion = snapshot.projectDeletionDates?[project] else { return true }
        return editedAt.map { $0 > deletion } ?? false
    }

    func discardDraftForDeletedProject(_ project: String) {
        let key = WorkspaceSnapshot.projectKey(project)
        pendingScratchpadNotes.removeValue(forKey: key)
        cancelScratchpadSaveIfIdle()
        if !hasUnsavedChanges {
            error = nil
        }
    }

    /// Recovery and the empty project marker commit together. A failed delete
    /// must not replace a pending live edit with an empty autosave draft.
    @discardableResult
    func trashScratchpad(project: String?) throws -> WorkspaceDeletedScratchpad {
        let key = WorkspaceSnapshot.projectKey(project)
        let currentNote = scratchpadNote(project: project)
        let text = currentNote.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError.deletedScratchpadUnavailable
        }
        let now = Date()
        let note = WorkspaceScratchpad(text: text, projectName: project,
                                       updatedAt: snapshot.scratchpads[key]?.updatedAt ?? now,
                                       richTextRTFD: currentNote.richTextRTFD)
        let receipt = WorkspaceDeletedScratchpad(note: note, deletedAt: now, wasArchived: isNoteArchived(project: project))
        var next = snapshot
        next.deletedScratchpads = (next.deletedScratchpads ?? []) + [receipt]
        next.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: project, updatedAt: now)
        try save(next)
        pendingScratchpadNotes.removeValue(forKey: key)
        cancelScratchpadSaveIfIdle()
        return receipt
    }

    func canRestoreDeletedScratchpad(id: UUID) -> Bool {
        (try? restorableDeletedScratchpad(id: id)) != nil
    }

    func restoreDeletedScratchpad(id: UUID) throws {
        let receipt = try restorableDeletedScratchpad(id: id)
        let key = WorkspaceSnapshot.projectKey(receipt.note.projectName)
        var next = snapshot
        next.scratchpads[key] = receipt.note
        if receipt.wasArchived == true {
            var archived = Set(next.archivedNoteProjectKeys ?? [])
            archived.insert(key)
            next.archivedNoteProjectKeys = archived.sorted()
        }
        next.deletedScratchpads = (next.deletedScratchpads ?? []).filter { $0.id != id }
        try save(next)
        pendingScratchpadNotes.removeValue(forKey: key)
        cancelScratchpadSaveIfIdle()
    }

    private func restorableDeletedScratchpad(id: UUID) throws -> WorkspaceDeletedScratchpad {
        guard let receipt = snapshot.deletedScratchpads?.first(where: { $0.id == id }) else {
            throw WorkspaceError.deletedScratchpadUnavailable
        }
        let key = WorkspaceSnapshot.projectKey(receipt.note.projectName)
        guard (snapshot.scratchpads[key]?.text ?? "").isEmpty,
              pendingScratchpadNotes[key]?.text.isEmpty != false else {
            throw WorkspaceError.scratchpadRestoreConflict(receipt.note.projectName ?? "Unfiled")
        }
        return receipt
    }

    func permanentDeleteScratchpad(id: UUID) throws {
        guard snapshot.deletedScratchpads?.contains(where: { $0.id == id }) == true else {
            throw WorkspaceError.deletedScratchpadUnavailable
        }
        var next = snapshot
        next.deletedScratchpads = (next.deletedScratchpads ?? []).filter { $0.id != id }
        try save(next)
    }

    func setOnShelf(_ ids: [UUID], included: Bool) throws {
        var next = snapshot
        let incoming = Set(ids)
        next.shelfCaptureIDs.removeAll { incoming.contains($0) }
        if included { next.shelfCaptureIDs.insert(contentsOf: Array(Set(ids)).sorted { $0.uuidString < $1.uuidString }, at: 0) }
        try save(next)
    }

    func setSnippetName(_ name: String?, for captureID: UUID) throws {
        var next = snapshot
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        next.snippetNames[captureID.uuidString] = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
        try save(next)
    }

    func markInboxProcessed(_ ids: [UUID], processed: Bool = true) throws {
        var next = snapshot
        var existing = Set(next.processedInboxIDs)
        if processed { ids.forEach { existing.insert($0) } }
        else { ids.forEach { existing.remove($0) } }
        next.processedInboxIDs = existing.sorted { $0.uuidString < $1.uuidString }
        try save(next)
    }

    func managementSnapshot(preservingDrafts: Bool = false) throws -> WorkspaceSnapshot {
        guard !unreadable else { throw WorkspaceError.invalidArchive }
        guard preservingDrafts || !hasUnsavedChanges else {
            throw ProjectManagementError.invalid("Save or discard your open notes before managing content.")
        }
        return try snapshot.validated()
    }
    func checkManagementPublication(preservingDrafts: Bool = false) throws {
        _ = try managementSnapshot(preservingDrafts: preservingDrafts)
        try failureInjector?()
    }
    func acceptManagement(_ value: WorkspaceSnapshot) {
        snapshot = value
        if !hasUnsavedChanges { error = nil }
    }

    func reload() throws { snapshot = try Self.readSnapshot(at: root) ?? WorkspaceSnapshot(); error = nil; unreadable = false }

    func save(_ value: WorkspaceSnapshot) throws {
        guard try !ManagementTransaction.hasPending(in: root) else { throw ProjectManagementError.invalid("Reopen DaBin to finish recovering the previous organization change.") }
        guard !unreadable else { throw WorkspaceError.invalidArchive }
        do {
            let checked = try value.validated()
            try failureInjector?()
            try Self.writeSnapshot(checked, at: root)
            snapshot = checked
            error = nil
        } catch { self.error = error.localizedDescription; throw error }
    }

    static func readSnapshot(at root: URL) throws -> WorkspaceSnapshot? {
        try readStoredSnapshot(at: root)?.snapshot
    }

    static func readStoredSnapshot(at root: URL) throws -> StoredSnapshot? {
        let url = root.appendingPathComponent(filename)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw WorkspaceError.invalidArchive }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let bytes: Data
        do { bytes = try LocalMetadataReader.read(url, maximumBytes: maximumSnapshotBytes) }
        catch is LocalMetadataReader.ReadError { throw WorkspaceError.invalidArchive }
        let snapshot = try JSONDecoder().decode(WorkspaceSnapshot.self, from: bytes).validated()
        return StoredSnapshot(snapshot: snapshot, bytes: bytes)
    }

    static func writeSnapshot(_ value: WorkspaceSnapshot, at root: URL) throws {
        guard try !ManagementTransaction.hasPending(in: root) else { throw ProjectManagementError.invalid("An organization recovery is still pending.") }
        let checked = try value.validated()
        let url = root.appendingPathComponent(filename)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw WorkspaceError.invalidArchive }
        if FileManager.default.fileExists(atPath: url.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw WorkspaceError.invalidArchive }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(checked)
        guard bytes.count <= maximumSnapshotBytes else { throw WorkspaceError.invalidArchive }
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func updatePreference(_ change: (inout WorkspaceSnapshot) -> Void) {
        var next = snapshot; change(&next)
        guard next != snapshot else { return }
        do { try save(next) } catch { self.error = error.localizedDescription }
    }

    nonisolated static func isValidProjectName(_ name: String) -> Bool {
        normalizedProjectName(name) == name
    }

    nonisolated static func isValidProjectColorHex(_ hex: String) -> Bool {
        normalizedProjectColorHex(hex) != nil
    }

    // Unicode character sets are immutable. Build the union once, not once
    // per scalar for every project validation and visible card color lookup.
    nonisolated private static let invalidProjectNameCharacters = CharacterSet.newlines.union(.controlCharacters)

    nonisolated private static func normalizedProjectName(_ value: String) -> String? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        guard !normalized.isEmpty, normalized.count <= 180,
              !normalized.unicodeScalars.contains(where: {
                  invalidProjectNameCharacters.contains($0)
              }) else { return nil }
        return normalized
    }

    nonisolated static func normalizedProjectColorHex(_ value: String) -> String? {
        guard value.utf8.count == 6,
              value.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
              }) else { return nil }
        return value.uppercased()
    }
}
