import Foundation

/// Board selections are civil dates. A timezone change gives each date a new
/// local midnight, while a visit later than the destination's today maps to today.
struct BoardCalendarZoneChange {
    private let source: Calendar
    private let destination: Calendar
    private let today: Date

    init?(from previous: TimeZone, to current: TimeZone, now: Date) {
        guard previous != current else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = previous
        source = calendar
        calendar.timeZone = current
        destination = calendar
        today = calendar.startOfDay(for: now)
    }

    func day(_ date: Date) -> Date {
        let civilDate = source.dateComponents([.era, .year, .month, .day], from: date)
        let localDate = destination.date(from: civilDate) ?? date
        return min(destination.startOfDay(for: localDate), today)
    }

    func days(_ dates: [Date]) -> [Date] {
        Array(Set(dates.map(day))).sorted()
    }
}

/// Stable identities shared by saved-task layout and history reconciliation.
/// Only a live detail's own sections are eligible when restoring its viewport;
/// Tasks also presents reminder follow-ups without converting their capture.
enum TaskDetailScrollAnchor {
    static func heading(_ id: UUID) -> String { "capture:" + id.uuidString }
    static func preview(_ id: UUID) -> String { "task-preview:" + id.uuidString }
    static func attachments(_ id: UUID) -> String { "task-attachments:" + id.uuidString }
    static func section(_ id: UUID, _ name: String) -> String { "task-section:" + id.uuidString + ":" + name }

    static func identifiers(for id: UUID) -> Set<String> {
        Set([heading(id), preview(id), attachments(id)]
            + ["comments", "reminder", "task", "text", "details"].map { section(id, $0) })
    }
}

/// Presentation-only anchors. Neighbors let a deleted row fall back to an
/// adjacent surviving identity, never to whichever item occupies an old index.
struct NavigationViewportAnchor: Equatable {
    var itemID: String
    var offset: Double = 0
    var neighbors: [String] = []

    func resolving(against available: Set<String>) -> Self? {
        guard let id = ([itemID] + neighbors).first(where: available.contains) else { return nil }
        return Self(itemID: id, offset: offset.isFinite ? offset : 0,
                    neighbors: Array(neighbors.filter(available.contains).prefix(8)))
    }
}

/// Session presentation belongs to AppState, not a view's lifetime. It contains
/// no notes, comments, file bodies, clipboard contents, or draft copies.
struct ProjectNavigationPresentation: Equatable {
    var resumeBatch: ProjectResumeAction?
    var filterRawValue = "All"
    var dateFilter: WorkspaceDateFilter = .anytime
    var selectedDateRange: ProjectDateSelection?
    var compact = false
    var previewedItemID: String?
    var selectedIDs: Set<String> = []
    var selectionAnchor: String?
    var focusedID: String?
    var viewport: NavigationViewportAnchor?
}

struct NavigationWorkspacePresentation: Equatable {
    var mode: WorkspaceMode = .collection
    var selectedID: UUID?
    var source: String?
    var dateFilter: WorkspaceDateFilter = .anytime
    var selectedDateRange: ProjectDateSelection?
    var originFilter: WorkspaceOriginFilter = .all
    var snippetsOnly = false
    var unfiledOnly = false
    var grouping: ExplorerGrouping = .type
    var query = ""
    var dailyFiles = false
    var showsOrbitProjectBoard = true
}

struct NavigationReturnContext: Equatable {
    var origin: BoardRoute = .daily
    var attachmentTaskID: UUID?
    var creation: BoardRoute = .inbox
    var auxiliary: BoardRoute = .inbox
    var search: BoardRoute = .daily
    var searchFilter: CaptureFilter = .all
    var searchCreation: BoardRoute = .inbox
    var searchAuxiliary: BoardRoute = .inbox
    var searchCaptureID: UUID?
    var searchDetailID: UUID?
    var searchDetailOrigin: BoardRoute = .daily
    var searchDetailAttachmentID: UUID?
    var searchDetailFocus: String?
}

struct NavigationSnapshot: Equatable {
    var route: BoardRoute = .inbox
    var project: String?
    var selectedCaptureID: UUID?
    var selectedNoteProjectKey: String?
    var day = Date()
    var weekEndingDay = Date()
    var weeklyDays: [Date]?
    var timelineAIWorkFilter = AIWorkFilter()
    var filter: CaptureFilter = .all
    var pinnedOnly = false
    var query = ""
    var searchProject: String?
    var searchUnfiledOnly = false
    var searchSource: String?
    var searchAIWorkFilter = AIWorkFilter()
    var searchScope: CaptureSearchScope = .all
    var searchDay = Date()
    var searchWeekEndingDay = Date()
    var searchRangeStartDay = Date()
    var searchRangeEndDay = Date()
    var searchContext = false
    var searchSessionRevision: UInt = 0
    var dailyScrollID: CaptureFeedCardID?
    var searchScrollID: UUID?
    var searchDateAnchor: String?
    var searchSelectedResultID: String?
    var searchColumnScrollIDs: [String: String] = [:]
    var searchColumnViewports: [String: NavigationViewportAnchor] = [:]
    var weeklyColumnViewports: [String: NavigationViewportAnchor] = [:]
    var expandedHours: Set<AutomaticHourKey> = []
    var focus: String?
    var focusTarget: String?
    var workspace = NavigationWorkspacePresentation()
    var todayPlanningScope = "today"
    var workspaceViewport: NavigationViewportAnchor?
    var projectPresentation: ProjectNavigationPresentation?
    var returnContext = NavigationReturnContext()

    /// Only a Search destination owns the search session's query/refinements.
    /// Returning to an unrelated workspace keeps the user's latest search words.
    var belongsToSearchSession: Bool {
        var visited: [BoardRoute] = []
        var current = route
        while !visited.contains(current) {
            visited.append(current)
            switch current {
            case .search, .searchNote: return true
            case .detail: current = returnContext.origin
            case .newTask, .newNote: current = returnContext.creation
            case .settings, .trash: current = returnContext.auxiliary
            default: return false
            }
        }
        return false
    }

    /// Refinements update the current entry; only deliberate destinations can
    /// create a new branch. Dates compare by civil day, not incidental seconds.
    func hasSameDestination(as other: Self) -> Bool {
        guard route == other.route else { return false }
        switch route {
        case .detail: return selectedCaptureID == other.selectedCaptureID
        case .searchNote: return selectedNoteProjectKey == other.selectedNoteProjectKey
        case .library: return project == other.project && workspace.mode == other.workspace.mode
            && workspace.unfiledOnly == other.workspace.unfiledOnly
            && (workspace.mode != .collection || workspace.showsOrbitProjectBoard == other.workspace.showsOrbitProjectBoard)
        case .daily: return CaptureCalendar.dayString(day) == CaptureCalendar.dayString(other.day)
        case .weekly:
            let days = weeklyDays ?? WeeklyDateSelection.trailingWeek(ending: weekEndingDay)
            let otherDays = other.weeklyDays ?? WeeklyDateSelection.trailingWeek(ending: other.weekEndingDay)
            return days.map { CaptureCalendar.dayString($0) } == otherDays.map { CaptureCalendar.dayString($0) }
        default: return true
        }
    }
}

/// Resolves presentation-only history against one captured set of live identities.
/// AppState collects archive/workspace membership; this value never reads stores
/// or changes the navigation session while resolving individual visits.
struct NavigationReconciliation {
    let captureIDs: Set<UUID>
    let projects: Set<String>
    let activeProjects: Set<String>
    let presentationIDs: Set<String>
    let todayReceiptIDs: Set<String>
    let noteKeys: Set<String>
    let projectItemIDs: [String: Set<String>]
    let projectRenames: [String: String]

    func resolve(_ snapshot: NavigationSnapshot) -> NavigationSnapshot? {
        var next = snapshot
        func project(_ name: String?, includingArchived: Bool = true) -> String? {
            guard var name else { return nil }
            var seen = Set<String>()
            while let renamed = projectRenames[name], seen.insert(name).inserted { name = renamed }
            return (includingArchived ? projects : activeProjects).contains(name) ? name : nil
        }
        func noteKey(_ key: String) -> String {
            guard key.hasPrefix("project:"), let name = project(String(key.dropFirst(8))) else { return key }
            return WorkspaceSnapshot.projectKey(name)
        }
        func itemID(_ id: String) -> String {
            guard id.hasPrefix("note:") else { return id }
            return "note:" + noteKey(String(id.dropFirst(5)))
        }
        func anchor(_ value: NavigationViewportAnchor) -> NavigationViewportAnchor {
            NavigationViewportAnchor(itemID: itemID(value.itemID), offset: value.offset, neighbors: value.neighbors.map(itemID))
        }
        next.project = project(next.project, includingArchived: false); next.searchProject = project(next.searchProject)
        next.selectedNoteProjectKey = next.selectedNoteProjectKey.map(noteKey)
        next.searchSelectedResultID = next.searchSelectedResultID.map(itemID)
        next.searchColumnScrollIDs = next.searchColumnScrollIDs.mapValues(itemID)
        next.workspaceViewport = next.workspaceViewport.map(anchor)
        next.searchColumnViewports = next.searchColumnViewports.mapValues(anchor)
        next.weeklyColumnViewports = next.weeklyColumnViewports.mapValues(anchor)
        if var presentation = next.projectPresentation {
            presentation.selectedIDs = Set(presentation.selectedIDs.map(itemID))
            presentation.selectionAnchor = presentation.selectionAnchor.map(itemID)
            presentation.focusedID = presentation.focusedID.map(itemID)
            presentation.viewport = presentation.viewport.map(anchor)
            next.projectPresentation = presentation
        }
        if let id = next.selectedCaptureID, !captureIDs.contains(id) {
            if next.route == .detail { return nil }
            next.selectedCaptureID = nil; next.focus = nil
        }
        if let id = next.workspace.selectedID, !captureIDs.contains(id) { next.workspace.selectedID = nil }
        if let id = next.searchScrollID, !captureIDs.contains(id) { next.searchScrollID = nil }
        if let selected = next.searchSelectedResultID, !presentationIDs.contains(selected) { next.searchSelectedResultID = nil }
        next.searchColumnScrollIDs = next.searchColumnScrollIDs.filter { presentationIDs.contains($0.value) }
        next.searchColumnViewports = next.searchColumnViewports.compactMapValues { $0.resolving(against: presentationIDs) }
        next.weeklyColumnViewports = next.weeklyColumnViewports.compactMapValues { $0.resolving(against: presentationIDs) }
        var workspaceIDs = presentationIDs.union(todayReceiptIDs)
        if next.route == .detail, let id = next.selectedCaptureID,
           captureIDs.contains(id) {
            // captureIDs came from the command's captured live archive, so
            // membership already proves this detail exists without store access.
            // Reminder follow-ups use the same page when opened from Tasks.
            // Only identities belonging to this live detail may survive.
            workspaceIDs.formUnion(TaskDetailScrollAnchor.identifiers(for: id))
        }
        next.workspaceViewport = next.workspaceViewport?.resolving(against: workspaceIDs)
        if let key = next.selectedNoteProjectKey, !noteKeys.contains(key) {
            next.selectedNoteProjectKey = nil
            if next.route == .searchNote { next.route = .search }
        }
        if var presentation = next.projectPresentation {
            let projectIDs = projectItemIDs[WorkspaceSnapshot.projectKey(next.project)] ?? []
            presentation.selectedIDs.formIntersection(projectIDs)
            if let id = presentation.selectionAnchor, !projectIDs.contains(id) { presentation.selectionAnchor = nil }
            if let id = presentation.focusedID, !projectIDs.contains(id) { presentation.focusedID = nil }
            presentation.viewport = presentation.viewport?.resolving(against: projectIDs)
            next.projectPresentation = presentation
        }
        return next
    }
}

/// Bounded, session-only browser history. Callers refresh the current entry
/// before leaving; live arrivals never call visit and cannot cut a Forward branch.
struct NavigationHistory {
    static let maximumEntries = 100
    private(set) var entries: [NavigationSnapshot] = []
    private(set) var index = 0
    var current: NavigationSnapshot? { entries.indices.contains(index) ? entries[index] : nil }
    var canGoBack: Bool { index > 0 && !entries.isEmpty }
    var canGoForward: Bool { index + 1 < entries.count }

    mutating func rebaseBoardDays(for change: BoardCalendarZoneChange) {
        for position in entries.indices {
            entries[position].day = change.day(entries[position].day)
            if let days = entries[position].weeklyDays {
                let rebased = change.days(days)
                entries[position].weeklyDays = rebased
                if let last = rebased.last { entries[position].weekEndingDay = last }
            } else {
                entries[position].weekEndingDay = change.day(entries[position].weekEndingDay)
            }
        }
    }

    mutating func updateCurrent(_ snapshot: NavigationSnapshot) {
        if entries.isEmpty { entries = [snapshot]; index = 0 }
        else { entries[index] = snapshot }
    }

    mutating func visit(_ snapshot: NavigationSnapshot) {
        guard let current else { updateCurrent(snapshot); return }
        guard !current.hasSameDestination(as: snapshot) else { updateCurrent(snapshot); return }
        if canGoForward { entries.removeSubrange((index + 1)..<entries.count) }
        entries.append(snapshot)
        if entries.count > Self.maximumEntries { entries.removeFirst(entries.count - Self.maximumEntries) }
        index = entries.count - 1
    }

    mutating func back() -> NavigationSnapshot? {
        guard canGoBack else { return nil }
        index -= 1
        return current
    }

    mutating func forward() -> NavigationSnapshot? {
        guard canGoForward else { return nil }
        index += 1
        return current
    }

    /// Reopening the live Search session from a result/auxiliary page returns
    /// to its existing entry, preserving Forward instead of making a loop.
    mutating func returnToPreviousSearch() {
        guard index > 0, let previous = entries[..<index].lastIndex(where: { $0.route == .search }) else { return }
        index = previous
    }

    /// Resolve edits/deletions against current data. Nil removes an entry;
    /// adjacent destinations collapsing to one are coalesced without a loop.
    mutating func reconcile(_ resolve: (NavigationSnapshot) -> NavigationSnapshot?) {
        var next: [NavigationSnapshot] = []
        var nextIndex = 0
        for (oldIndex, old) in entries.enumerated() {
            guard let resolved = resolve(old) else { continue }
            if let previous = next.last, previous.hasSameDestination(as: resolved) {
                if oldIndex <= index { next[next.count - 1] = resolved; nextIndex = next.count - 1 }
            } else {
                next.append(resolved)
                if oldIndex <= index { nextIndex = next.count - 1 }
            }
        }
        entries = next
        index = min(nextIndex, max(0, entries.count - 1))
    }
}
