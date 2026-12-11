import SwiftUI
import Combine
import UniformTypeIdentifiers

/// The board and its handoff use the same visible capture identities. A child
/// file belongs to its parent task's project even when its own project is nil.
struct OrbitProjectGroup: Identifiable {
    let project: String?
    let captures: [Capture]
    let notebook: WorkspaceScratchpad?
    var id: String { WorkspaceSnapshot.projectKey(project) }
    var title: String { project ?? "Unfiled" }
    let taskCount: Int
    let countLabel: String

    init(project: String?, captures: [Capture], notebook: WorkspaceScratchpad?) {
        self.project = project
        self.captures = captures
        self.notebook = notebook
        taskCount = captures.reduce(into: 0) { count, capture in
            if capture.isTask { count += 1 }
        }
        countLabel = "\(captures.count) \(captures.count == 1 ? "card" : "cards") · \(taskCount) \(taskCount == 1 ? "task" : "tasks")"
    }

    @MainActor static func groups(state: AppState) -> [Self] {
        contents(state: state).groups
    }

    @MainActor static func contents(state: AppState) -> (groups: [Self], eligibleByProject: [String: Set<UUID>]) {
        let workspace = state.workspace
        let records = state.store.captures
        let now = Date()
        let dates = WorkspaceDateWindow(filter: workspace.dateFilter, selection: workspace.selectedDateRange, now: now)
        let visible = ExplorerQuery.items(records, workspace: workspace, project: state.libraryProject,
                                          filter: state.filter, pinnedOnly: false, now: now, query: "")
        let parents = Dictionary(uniqueKeysWithValues: records.filter(\.isTask).map { ($0.id, $0) })
        let grouped = Dictionary(grouping: visible) { item in
            if let parent = item.parentTaskID.flatMap({ parents[$0] }) { return parent.projectName }
            return item.projectName
        }
        let projects: [String?]
        if let project = state.libraryProject { projects = [project] }
        else if workspace.explorerUnfiledOnly { projects = [nil] }
        else { projects = state.projectNames.map(Optional.some) + [nil] }

        let acceptsNotes = (state.filter == .all || state.filter == .text)
            && workspace.sourceApplication == nil && workspace.originFilter == .all
        let unfiltered = state.filter == .all && !workspace.hasDateFilter
            && workspace.sourceApplication == nil && workspace.originFilter == .all
        let groups: [Self] = projects.compactMap { project in
            let items = (grouped[project] ?? []).map(ProjectWorkspaceItem.capture)
            let shown = ProjectWorkspaceItem.showingLatestDeliverables(items).compactMap(\.capture)
            let note = workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey(project)].flatMap { note -> WorkspaceScratchpad? in
                guard acceptsNotes, !note.text.isEmpty, !workspace.isNoteArchived(project: project),
                      dates.includes(day: CaptureCalendar.dayString(note.updatedAt, timeZone: dates.timeZone)) else { return nil }
                return note
            }
            guard !shown.isEmpty || note != nil || (unfiltered && project != nil) else { return nil }
            return Self(project: project, captures: shown, notebook: note)
        }
        // Prompt-only receipts intentionally have no standalone workspace card,
        // but remain saved context when their own project/filter scope agrees.
        let visibility = CardArchiveVisibility(workspace: workspace, records: records)
        let context = records.filter { capture in
            let parent = capture.parentTaskID.flatMap { parents[$0] }
            let project = parent == nil ? capture.projectName : parent?.projectName
            return capture.aiWork != nil && !capture.showsWorkspaceCard && capture.deletedAt == nil
                && !visibility.isArchived(capture)
                && (state.libraryProject == nil || project == state.libraryProject)
                && (!(workspace.explorerUnfiledOnly && state.libraryProject == nil) || project == nil)
                && state.filter.includes(capture)
                && (workspace.sourceApplication == nil || WorkspaceQuery.sourceName(capture) == workspace.sourceApplication)
                && dates.includes(day: capture.captureDay)
                && workspace.originFilter.includes(capture.captureOrigin)
        }
        let eligibleGroups = Dictionary(grouping: visible + context) { capture in
            if let parent = capture.parentTaskID.flatMap({ parents[$0] }) { return parent.projectName }
            return capture.projectName
        }
        let eligible = Dictionary(uniqueKeysWithValues: eligibleGroups.map { project, captures in
            (WorkspaceSnapshot.projectKey(project), Set(captures.filter { $0.deletedAt == nil }.map(\.id)))
        })
        return (groups, eligible)
    }
}

/// Computing archive membership is independent of disclosure, focus, mouse
/// position and window size. Existing native store publications invalidate it.
@MainActor private final class OrbitBoardCache {
    private struct Scope: Equatable {
        let project: String?
        let unfiledOnly: Bool
        let filter: CaptureFilter
        let dates: WorkspaceDateWindow
        let source: String?
        let origin: WorkspaceOriginFilter
        let order: [String]?
        let visibilityRevision: UInt
        let noteRevision: UInt

        @MainActor init(state: AppState) {
            let workspace = state.workspace
            project = state.libraryProject
            unfiledOnly = workspace.explorerUnfiledOnly
            filter = state.filter
            dates = WorkspaceDateWindow(filter: workspace.dateFilter, selection: workspace.selectedDateRange)
            source = workspace.sourceApplication
            origin = workspace.originFilter
            order = workspace.snapshot.projectOrder
            visibilityRevision = workspace.cardVisibilityRevision
            noteRevision = workspace.noteSearchRevision
        }
    }
    private var storeChanges: AnyCancellable?
    private var contents: (groups: [OrbitProjectGroup], eligibleByProject: [String: Set<UUID>])?
    private var scope: Scope?
    init(state: AppState) {
        storeChanges = state.store.objectWillChange.sink { [weak self] _ in self?.contents = nil }
    }
    func value(for state: AppState) -> (groups: [OrbitProjectGroup], eligibleByProject: [String: Set<UUID>]) {
        let scope = Scope(state: state)
        if let contents, self.scope == scope { return contents }
        let result = OrbitProjectGroup.contents(state: state)
        contents = result
        self.scope = scope
        return result
    }
}

@MainActor struct OrbitProjectBoard: View {
    @ObservedObject var state: AppState
    @ObservedObject private var store: CaptureStore
    @ObservedObject private var workspace: WorkspaceStore
    @StateObject private var selection = CaptionSelection()
    @State private var cache: OrbitBoardCache
    @State private var collapsed = Set<String>()
    @State private var limits: [String: Int] = [:]
    @State private var openThreadID: UUID?
    @State private var threadDisclosure = OrbitFileThreadDisclosure()
    @State private var targeted = false
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.daBinAccent) private var accent

    init(state: AppState) {
        self.state = state
        store = state.store
        workspace = state.workspace
        _cache = State(initialValue: OrbitBoardCache(state: state))
        _collapsed = State(initialValue: state.orbitBoardReadingState.collapsed)
        _limits = State(initialValue: state.orbitBoardReadingState.cardLimits)
        _openThreadID = State(initialValue: state.orbitBoardReadingState.anchorID)
        _threadDisclosure = State(initialValue: state.orbitBoardReadingState.disclosure)
    }

    private func cards(in group: OrbitProjectGroup) -> ArraySlice<Capture> {
        collapsed.contains(group.id) ? [] : group.captures.prefix(limits[group.id] ?? 4)
    }

    var body: some View {
        let context = cache.value(for: state)
        let groups = context.groups
        let topLevel = groups.flatMap { cards(in: $0) }
        let thread = openThreadID.flatMap { id -> OrbitFileThreadContents? in
            guard let anchor = topLevel.first(where: { $0.id == id }), let work = anchor.aiWork,
                  let group = groups.first(where: { $0.captures.contains(where: { $0.id == id }) }) else { return nil }
            return OrbitFileThreadContents(anchor: anchor, history: store.aiWorkThreadHistory(for: work),
                eligibleIDs: context.eligibleByProject[group.id] ?? [], disclosure: threadDisclosure)
        }
        let inlineFiles = thread?.visibleFiles ?? []
        let inlineIDs = Set(inlineFiles.map(\.id))
        var seen = Set<UUID>()
        let shown = topLevel.flatMap { item -> [Capture] in
            guard !inlineIDs.contains(item.id) else { return [] }
            return item.id == thread?.anchorID ? [item] + inlineFiles : [item]
        }.filter { seen.insert($0.id).inserted }
        let selected = workspace.selectedCaptureID.flatMap { id in shown.first { $0.id == id } }
        return CaptionSelectionScope(state: state, captures: shown, contextID: "orbit-board-" + WorkspaceSnapshot.projectKey(state.libraryProject),
                                     showsSelectionOverview: false, selection: selection) {
            ProjectBrowserSplit { expanded in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if groups.isEmpty {
                            EmptyMessage(symbol: "circle.hexagongrid", title: "No project cards here",
                                         message: "Choose another filter or add a capture to this project.")
                        }
                        ForEach(groups) { group in
                            projectGroup(group, expanded: expanded, shown: shown, thread: thread)
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 8)
                }
            } inspector: { height in
                if let selected {
                    ExplorerInspector(state: state, workspace: workspace, capture: selected,
                                      height: height, showsProjectDetails: true)
                } else { ProjectPreviewPlaceholder() }
            }
        }
        .overlay { if targeted { RoundedRectangle(cornerRadius: 14).strokeBorder(accent, lineWidth: 2).allowsHitTesting(false) } }
        .onDrop(of: ExplorerTransfer.acceptedTypeIdentifiers, isTargeted: $targeted) {
            state.explorerInput.receive($0, project: state.libraryProject)
        }
        .accessibilityElement(children: .contain)
        .onDisappear {
            state.orbitBoardReadingState = OrbitBoardReadingState(anchorID: openThreadID, collapsed: collapsed, cardLimits: limits, disclosure: threadDisclosure)
        }
        .accessibilityLabel("Orbit project board")
        .accessibilityIdentifier("orbit-project-board")
    }

    private func projectGroup(_ group: OrbitProjectGroup, expanded: Bool, shown: [Capture],
                              thread: OrbitFileThreadContents?) -> some View {
        let folded = collapsed.contains(group.id)
        let inlineIDs = Set(thread?.visibleFiles.map(\.id) ?? [])
        let colorHex = workspace.projectColorHex(for: group.project) ?? WorkspaceStore.defaultProjectColorHex
        let color = ProjectColorChoice.color(for: colorHex)
        let connectorInk = ThemeSettings.accentColor(for: colorHex)
        return OrbitProjectLines(id: group.id, tint: connectorInk) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            if folded { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(color)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: group.title).daBinFont(14, weight: .semibold)
                                    .lineLimit(1).truncationMode(.middle)
                                if folded {
                                    Text(group.countLabel).daBinFont(11).foregroundStyle(Palette.muted)
                                        .accessibilityIdentifier("orbit-project-count-" + group.id)
                                }
                            }
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(folded ? 0 : 90))
                        }.frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
                    }
                    .accessibilityLabel(group.title).accessibilityValue(folded ? "Collapsed" : "Expanded")
                    .accessibilityHint(group.countLabel + ", current filters")
                    .accessibilityIdentifier("orbit-project-toggle-" + group.id)
                    if let note = group.notebook {
                        Button {
                            if state.navigateProject(note.projectName, unfiledOnly: note.projectName == nil) {
                                state.navigateWorkspaceMode(.scratchpad)
                            }
                        } label: {
                            Image(systemName: "note.text").frame(width: 32, height: 32).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Project notes")
                        .accessibilityIdentifier("orbit-project-notes-" + group.id)
                        .buddyHelp("Open project notes")
                    }
                    Button {
                        state.navigateProject(group.project, unfiledOnly: group.project == nil, openContents: true)
                    } label: {
                        Image(systemName: "folder").frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Show contents of " + group.title)
                    .accessibilityIdentifier("orbit-project-contents-" + group.id)
                    .buddyHelp("Open project contents")
                }.buttonStyle(.plain).foregroundStyle(Palette.foreground)
                    .orbitProjectLineEndpoint(group: group.id, id: "project", role: .project)
                if !folded {
                    if group.captures.isEmpty && group.notebook == nil {
                        Text("No captures yet").font(.caption).foregroundStyle(Palette.muted).padding(.vertical, 6)
                    }
                    ForEach(Array(cards(in: group).filter { !inlineIDs.contains($0.id) })) { item in
                        let connected = thread?.anchorID == item.id
                        let producingGroup = "orbit-producing-" + item.id.uuidString
                        OrbitConnectedThread(id: producingGroup, tint: connectorInk, enabled: OrbitFileThreadContents.supports(item)) {
                            VStack(alignment: .leading, spacing: 8) {
                                if OrbitFileThreadContents.supports(item), let work = item.aiWork {
                                    OrbitPromptCard(prompt: work.prompt, source: work.source, tint: connectorInk,
                                        identifier: "orbit-file-thread-turn-" + item.id.uuidString + "-" + work.turnID)
                                        .id(item.id)
                                        .orbitThreadEndpoint(group: work.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : producingGroup,
                                                             id: "prompt-" + work.turnID, role: .prompt)
                                        .orbitProjectLineEndpoint(group: group.id, id: item.id.uuidString, role: .card)
                                }
                                let card = fileCard(item, color: color, expanded: expanded, shown: shown, allowsThread: true)
                                    .orbitThreadEndpoint(group: producingGroup, id: item.id.uuidString, role: .output)
                                if OrbitFileThreadContents.supports(item) { card }
                                else { card.orbitProjectLineEndpoint(group: group.id, id: item.id.uuidString, role: .card) }
                                if let thread, connected {
                                    OrbitFileThread(contents: thread, tint: connectorInk, disclosure: $threadDisclosure,
                                                    producingConnectionGroup: producingGroup) { child in
                                        fileCard(child, color: color, expanded: expanded, shown: shown, allowsThread: false)
                                    }
                                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                                }
                            }
                        }
                        .padding(.top, 12)
                    }
                    if group.captures.count > (limits[group.id] ?? 4) {
                        Button("Show more cards") { limits[group.id, default: 4] += 12 }
                            .buttonStyle(.plain).foregroundStyle(Palette.muted).font(.caption.weight(.semibold))
                            .frame(minHeight: 28).contentShape(Rectangle()).padding(.top, 10)
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(color.opacity(0.075), in: RoundedRectangle(cornerRadius: folded ? 22 : 19, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-project-group-" + group.id)
    }

    private func fileCard(_ item: Capture, color: Color, expanded: Bool, shown: [Capture], allowsThread: Bool) -> some View {
        let supported = allowsThread && OrbitFileThreadContents.supports(item)
        return ProjectWorkspaceCard(state: state, item: .capture(item), selected: selection.selectedIDs.contains(item.id),
            compact: true, color: color, focus: $focused, previewFocused: true,
            previewed: expanded && workspace.selectedCaptureID == item.id,
            inlineThreadExpanded: supported && openThreadID == item.id,
            onToggleInlineThread: supported ? { toggleThread(item.id) } : nil,
            showsProducingPrompt: allowsThread && !supported,
            open: {
                workspace.selectedCaptureID = item.id
                if !CaptureCardInteraction.previewsInInspector(expanded) {
                    if OrbitFileThreadContents.supports(item) { state.openCaptureDetails(item.id) }
                    else { state.openCapture(item.id) }
                }
            },
            select: { selection.toggle([item]) },
            details: { state.openCaptureDetails(item.id) },
            makeTask: { state.convertToTask(item) },
            drag: {
                let items = selection.selectedIDs.contains(item.id) ? selection.selectedCaptures(in: shown) : [item]
                return try ExplorerTransfer.pasteboardWriters(for: items, store: store)
            })
    }

    private func toggleThread(_ id: UUID) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
            if openThreadID == id { openThreadID = nil }
            else {
                workspace.selectedCaptureID = id
                openThreadID = id; threadDisclosure = OrbitFileThreadDisclosure()
                if let item = state.store.currentCapture(id: id) { state.recordAgentAction(item, kind: .reviewed) }
            }
        }
    }
}
