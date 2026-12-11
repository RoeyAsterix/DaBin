import SwiftUI
import Combine
import UniformTypeIdentifiers

/// One project, including task attachments and its live scratchpad. The grid
/// uses bounded lazy card groups; no hidden inspector or offscreen thumbnails.
enum ProjectWorkspaceItem: Identifiable {
    case capture(Capture), note(WorkspaceScratchpad)
    var id: String {
        switch self {
        case .capture(let capture): return "capture:" + capture.id.uuidString
        case .note(let note): return "note:" + WorkspaceSnapshot.projectKey(note.projectName)
        }
    }
    var date: Date {
        switch self { case .capture(let capture): return capture.capturedAt; case .note(let note): return note.updatedAt }
    }
    var capture: Capture? { if case .capture(let capture) = self { return capture }; return nil }
    /// Keep full project membership for ZIPs. The browser shows the latest
    /// in-scope revision and any cards the user has organized individually.
    static func showingLatestDeliverables(_ items: [Self]) -> [Self] {
        struct Revision {
            let date: Date
            let isChange: Bool

            func supersedes(_ other: Self) -> Bool {
                isChange == other.isChange ? date > other.date : isChange
            }
        }
        var latest: [CodexDeliverableKey: Revision] = [:]
        for item in items {
            guard let capture = item.capture, let key = CodexDeliverableKey(capture) else { continue }
            let revision = Revision(date: capture.capturedAt, isChange: capture.aiWork?.operation != "referenced")
            if latest[key].map({ revision.supersedes($0) }) ?? true { latest[key] = revision }
        }
        guard !latest.isEmpty else { return items }
        return items.filter { item in
            guard let capture = item.capture, !capture.hasUserCardActivity, let key = CodexDeliverableKey(capture),
                  let revision = latest[key] else { return true }
            return capture.capturedAt == revision.date && (capture.aiWork?.operation != "referenced") == revision.isChange
        }
    }

    /// A separately organized card or a tied latest revision has no implied
    /// ownership of other records when the user archives or deletes it.
    static func collapsedRecords(in items: [Self], showing visible: [Self]) -> [UUID: [Capture]] {
        let visibleIDs = Set(visible.compactMap { $0.capture?.id })
        var byDeliverable: [CodexDeliverableKey: [Capture]] = [:]
        for item in visible {
            guard let capture = item.capture, let key = CodexDeliverableKey(capture) else { continue }
            byDeliverable[key, default: []].append(capture)
        }
        let owners = byDeliverable.compactMapValues { rows -> UUID? in
            let changes = rows.filter { $0.aiWork?.operation != "referenced" }
            let candidates = changes.isEmpty ? rows : changes
            guard let newest = candidates.map(\.capturedAt).max() else { return nil }
            let latest = candidates.filter { $0.capturedAt == newest }
            guard latest.count == 1, let owner = latest.first, !owner.hasUserCardActivity else { return nil }
            return owner.id
        }
        var records: [UUID: [Capture]] = [:]
        for item in items {
            guard let capture = item.capture, !visibleIDs.contains(capture.id),
                  let key = CodexDeliverableKey(capture), let id = owners[key] else { continue }
            records[id, default: []].append(capture)
        }
        return records
    }

    var title: String {
        switch self {
        case .capture(let capture): return capture.title.isEmpty ? "Untitled capture" : capture.title
        case .note: return "Project notes"
        }
    }
}

@MainActor extension AppState {
    func requestProjectCardManagement(_ items: [ProjectWorkspaceItem], collapsed: [UUID: [Capture]], action: CardManagementAction) {
        let captures = items.compactMap(\.capture)
        let notes = items.compactMap { item -> WorkspaceScratchpad? in
            if case .note(let note) = item { return note }
            return nil
        }
        requestCardManagement(captures: captures, notes: notes, action: action,
                              related: captures.flatMap { collapsed[$0.id] ?? [] })
    }
}

enum ProjectWorkspaceFilter: String, CaseIterable, Identifiable {
    case all = "All", files = "Files", captures = "Captures & notes", links = "Links", tasks = "Tasks", approved = "Approved versions"
    var id: String { rawValue }
    static var selectableTypes: [Self] { allCases.filter { $0 != .all } }
    @MainActor func includes(_ item: ProjectWorkspaceItem) -> Bool {
        guard self != .all else { return true }
        guard let capture = item.capture else { return self == .captures }
        let codexFile = capture.aiWork?.source == "Codex" && capture.aiWork?.path != nil
        switch self {
        case .all: return true
        case .files: return codexFile || ![CaptureKind.text, .task, .link].contains(capture.kind)
        case .captures: return capture.kind == .text && !codexFile
        case .links: return capture.kind == .link
        case .tasks: return capture.isTask
        case .approved: return capture.aiApproval != nil
        }
    }
}

private struct ProjectWorkspaceRow: Identifiable {
    let id: String
    let items: [ProjectWorkspaceItem]
}

private struct ProjectWorkspaceRows {
    let rows: [ProjectWorkspaceRow]
    let rowIDs: [String]
    let groups: [[String]]
    let byID: [String: ProjectWorkspaceRow]
    let rowByItemID: [String: String]
}

/// Grid columns have equal widths. Propose that final width directly to each
/// card so a native row resize does not negotiate complete card layouts at
/// multiple minimum/maximum widths. The tallest real card determines the row.
private struct ProjectWorkspaceRowLayout: Layout {
    let spacing: CGFloat

    struct Cache {
        var idealColumnWidth: CGFloat?
        var measuredHeights: [CGFloat: CGFloat] = [:]
        var measuredWidths: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    // SwiftUI invalidates this cache when this layout or its subviews change.
    // Reuse only repeated width proposals in that revision, never a height
    // inferred from capture identity or a store-wide revision.
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func dimensions(proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> (width: CGFloat, columnWidth: CGFloat) {
        let gaps = spacing * CGFloat(max(0, subviews.count - 1))
        let width: CGFloat
        if let proposedWidth, proposedWidth.isFinite {
            width = max(gaps, proposedWidth)
        } else {
            let ideal: CGFloat
            if let cachedWidth = cache.idealColumnWidth { ideal = cachedWidth }
            else {
                ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.filter(\.isFinite).max() ?? 0
                cache.idealColumnWidth = ideal
            }
            width = max(0, ideal) * CGFloat(subviews.count) + gaps
        }
        return (width, max(0, width - gaps) / CGFloat(max(1, subviews.count)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let dimensions = dimensions(proposedWidth: proposal.width, subviews: subviews, cache: &cache)
        if let height = cache.measuredHeights[dimensions.columnWidth] {
            return CGSize(width: dimensions.width, height: height)
        }
        let cardProposal = ProposedViewSize(width: dimensions.columnWidth, height: nil)
        let height = subviews.map { $0.sizeThatFits(cardProposal).height }.max() ?? 0
        if cache.measuredWidths.count == 4 {
            cache.measuredHeights.removeValue(forKey: cache.measuredWidths.removeFirst())
        }
        cache.measuredWidths.append(dimensions.columnWidth)
        cache.measuredHeights[dimensions.columnWidth] = height
        return CGSize(width: dimensions.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let dimensions = dimensions(proposedWidth: bounds.width, subviews: subviews, cache: &cache)
        let cardProposal = ProposedViewSize(width: dimensions.columnWidth, height: nil)
        for index in subviews.indices {
            let offset = CGFloat(index) * (dimensions.columnWidth + spacing)
            // Layout uses logical left-to-right coordinates. SwiftUI mirrors
            // placement for RTL; a second manual flip would undo that order.
            let x = bounds.minX + offset
            subviews[index].place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: cardProposal)
        }
    }
}

/// Keep sorting/filtering work tied to archive/workspace changes, not every
/// magnification tick. Cached rows retain Capture identities and bounded lazy
/// groups; thumbnail requests remain independent of layout scale.
@MainActor private final class ProjectWorkspaceContentCache {
    private var storeChanges: AnyCancellable?
    private let workspace: WorkspaceStore
    private var cardVisibilityRevision: UInt?
    private var noteRevision: UInt?
    private var key: String?
    private var value: [ProjectWorkspaceItem] = []
    private(set) var approvedRevisions: [CodexDeliverableKey: Capture] = [:]
    private var visibleKey: String?
    private var visibleValue: [ProjectWorkspaceItem] = []
    private(set) var visibleIDs: [String] = []
    private(set) var visibleRevision: UInt64 = 0
    private var visibleLookup: [String: ProjectWorkspaceItem] = [:]
    private var selectedIDs: Set<String>?
    private var selectedItems: [ProjectWorkspaceItem] = []
    private struct LayoutKey: Hashable {
        let columns: Int
        let packsSmallCards: Bool
    }
    private var layouts: [LayoutKey: ProjectWorkspaceRows] = [:]
    init(store: CaptureStore, workspace: WorkspaceStore) {
        self.workspace = workspace
        storeChanges = store.objectWillChange.sink { [weak self] _ in self?.key = nil }
    }
    func items(key: String, build: () -> [ProjectWorkspaceItem]) -> [ProjectWorkspaceItem] {
        if self.key != key || cardVisibilityRevision != workspace.cardVisibilityRevision
            || noteRevision != workspace.noteSearchRevision {
            value = build()
            approvedRevisions.removeAll(keepingCapacity: true)
            for item in value {
                guard let capture = item.capture, let approval = capture.aiApproval,
                      let family = CodexDeliverableKey(capture) else { continue }
                if let previous = approvedRevisions[family]?.aiApproval, previous.approvedAt >= approval.approvedAt { continue }
                approvedRevisions[family] = capture
            }
            self.key = key
            cardVisibilityRevision = workspace.cardVisibilityRevision
            noteRevision = workspace.noteSearchRevision
            visibleKey = nil
        }
        return value
    }
    func visible(key: String, build: () -> [ProjectWorkspaceItem]) -> [ProjectWorkspaceItem] {
        if visibleKey != key {
            visibleValue = build(); visibleKey = key
            visibleRevision &+= 1
            // UUID string formatting is surprisingly expensive at archive
            // scale. Build identity/lookup storage once, not for every pinch.
            visibleIDs = visibleValue.map(\.id)
            visibleLookup = Dictionary(uniqueKeysWithValues: zip(visibleIDs, visibleValue))
            layouts.removeAll(keepingCapacity: true)
            selectedIDs = nil; selectedItems = []
        }
        return visibleValue
    }
    func item(withID id: String?) -> ProjectWorkspaceItem? { id.flatMap { visibleLookup[$0] } }

    func selected(_ ids: Set<String>) -> [ProjectWorkspaceItem] {
        guard !ids.isEmpty else { return [] }
        if selectedIDs != ids {
            selectedIDs = ids
            selectedItems = visibleIDs.compactMap { ids.contains($0) ? visibleLookup[$0] : nil }
        }
        return selectedItems
    }
    func layout(columns: Int, bubble: Bool) -> ProjectWorkspaceRows {
        let key = LayoutKey(columns: min(3, max(1, columns)), packsSmallCards: bubble && columns == 1)
        if let cached = layouts[key] { return cached }
        let groups: [[String]]
        if key.packsSmallCards {
            let runs = BubbleCardPacking.ranges(count: visibleValue.count, columns: 1) { i in
                guard let capture = self.visibleValue[i].capture, !capture.isTask else { return false }
                return capture.kind == .text || capture.kind == .link
            }
            groups = runs.map { Array(visibleIDs[$0]) }
        } else {
            groups = ProjectWorkspaceOrdering.rows(ids: visibleIDs, columns: key.columns, newestFirst: true)
        }
        let rows = groups.map { group in
            let anchor = key.packsSmallCards ? group[group.count - 1] : group[0]
            return ProjectWorkspaceRow(id: anchor, items: group.compactMap { visibleLookup[$0] })
        }
        let result = ProjectWorkspaceRows(rows: rows, rowIDs: rows.map(\.id), groups: groups,
            byID: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }),
            rowByItemID: Dictionary(uniqueKeysWithValues: rows.flatMap { row in row.items.map { ($0.id, row.id) } }))
        layouts[key] = result
        return result
    }
}

/// Actions resolve the latest project snapshot at invocation time. Keeping
/// this holder stable avoids rebuilding rich card content just to replace
/// closures during a zoom. Bindings preserve the parent's focus and sheets;
/// the context does not retain the view or this holder through a callback.
@MainActor private final class ProjectWorkspaceBrowserActions {
    @MainActor private struct Context {
        let state: AppState
        let project: String
        let visible: [ProjectWorkspaceItem]
        let visibleIDs: [String]
        let approvedRevisions: [CodexDeliverableKey: Capture]
        let focus: FocusState<String?>.Binding
        let notePresented: Binding<Bool>
        let undoReceipt: Binding<ProjectTaskConversionReceipt?>

        var presentation: ProjectNavigationPresentation {
            get { state.projectPresentation[project] ?? ProjectNavigationPresentation() }
            nonmutating set { state.projectPresentation[project] = newValue }
        }
    }

    private var context: Context?
    private var current: Context {
        guard let context else { preconditionFailure("Project browser actions must be configured before use") }
        return context
    }

    func update(state: AppState, project: String, visible: [ProjectWorkspaceItem], visibleIDs: [String],
                approvedRevisions: [CodexDeliverableKey: Capture], focus: FocusState<String?>.Binding, notePresented: Binding<Bool>,
                undoReceipt: Binding<ProjectTaskConversionReceipt?>) {
        context = Context(state: state, project: project, visible: visible, visibleIDs: visibleIDs,
                          approvedRevisions: approvedRevisions, focus: focus, notePresented: notePresented, undoReceipt: undoReceipt)
    }

    func relatedApproval(for item: ProjectWorkspaceItem) -> Capture? {
        guard let capture = item.capture, let key = CodexDeliverableKey(capture) else { return nil }
        return current.approvedRevisions[key]
    }

    /// Event modifiers belong to the activation being delivered. Keyboard
    /// navigation and synthetic native input need not change physical key state.
    private var activationModifiers: NSEvent.ModifierFlags {
        guard let event = NSApp?.currentEvent else { return NSEvent.modifierFlags }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .keyDown, .keyUp: return event.modifierFlags
        default: return []
        }
    }

    func select(_ item: ProjectWorkspaceItem) {
        let context = current
        var presentation = context.presentation
        if activationModifiers.contains(.shift), let anchor = presentation.selectionAnchor,
           let from = context.visibleIDs.firstIndex(of: anchor), let to = context.visibleIDs.firstIndex(of: item.id) {
            presentation.selectedIDs.formUnion(context.visibleIDs[min(from, to)...max(from, to)])
        } else {
            if !presentation.selectedIDs.insert(item.id).inserted { presentation.selectedIDs.remove(item.id) }
            presentation.selectionAnchor = item.id
        }
        context.presentation = presentation
        context.focus.wrappedValue = item.id
    }

    func open(_ item: ProjectWorkspaceItem, showsInspector: Bool, inspectsAI: Bool) {
        let modifiers = activationModifiers
        if modifiers.contains(.command) || modifiers.contains(.shift) { select(item); return }
        let context = current
        let opensConversation = item.capture.map { $0.aiWork != nil && !$0.isTask } ?? false
        if (!opensConversation || inspectsAI) && CaptureCardInteraction.previewsInInspector(showsInspector) {
            if context.presentation.previewedItemID != item.id { context.presentation.previewedItemID = item.id }
            return
        }
        guard let capture = item.capture else {
            if showsInspector { context.state.navigateWorkspaceMode(.scratchpad) }
            else { context.notePresented.wrappedValue = true }
            return
        }
        context.state.workspace.selectedCaptureID = capture.id
        context.state.openCapture(capture.id)
    }

    func details(_ item: ProjectWorkspaceItem) {
        let context = current
        if let capture = item.capture {
            context.state.openCaptureDetails(capture.id)
        } else { context.notePresented.wrappedValue = true }
    }

    func makeTasks(_ items: [ProjectWorkspaceItem]) {
        let context = current
        do {
            let receipt = try context.state.convertProjectItemsToTasks(items.compactMap(\.capture))
            context.undoReceipt.wrappedValue = receipt
            let count = receipt.count
            let hasNotes = items.contains { if case .note = $0 { return true }; return false }
            context.state.status = AppStatusMessage(text: (count == 1 ? "1 capture is now a task. Originals are kept." : "\(count) captures are now tasks. Originals are kept.")
                + (hasNotes ? " Live project notes remain notes." : ""), severity: .success)
        } catch { context.state.reportFailure(error.localizedDescription) }
    }

    func drag(_ item: ProjectWorkspaceItem) throws -> [NSPasteboardWriting] {
        let context = current
        let selection = context.presentation.selectedIDs
        let identities = selection.contains(item.id) ? selection : [item.id]
        // Selection and transfer order always come from the current visible
        // project, including after a filter, date or scratchpad change.
        let items = context.visible.filter { identities.contains($0.id) }
        let captures = items.compactMap(\.capture)
        let captureWriters = captures.isEmpty ? [] : try ExplorerTransfer.pasteboardWriters(for: captures, store: context.state.store)
        var iterator = captureWriters.makeIterator()
        return try items.map { value in
            switch value {
            case .capture: return iterator.next()!
            case .note(let note):
                return try ProjectWorkspaceExport.notePasteboardWriter(text: note.text, richTextRTFD: note.richTextRTFD)
            }
        }
    }

    func selectAll() {
        let context = current
        var presentation = context.presentation
        presentation.selectedIDs = Set(context.visibleIDs)
        presentation.selectionAnchor = context.visibleIDs.first
        context.presentation = presentation
    }

    func selectAllFromKeyboard() {
        let context = current
        guard let focusedID = context.focus.wrappedValue,
              context.visibleIDs.contains(focusedID),
              !(NSApp.keyWindow?.firstResponder is NSText) else { return }
        selectAll()
    }

    func resetFilters() {
        let context = current
        let previous = context.presentation
        var presentation = previous
        presentation.filterRawValue = ProjectWorkspaceFilter.all.rawValue
        presentation.selectedDateRange = nil
        presentation.dateFilter = .anytime
        presentation.selectedIDs.removeAll()
        presentation.selectionAnchor = nil
        if presentation != previous { context.presentation = presentation }
    }

    func recordHistory(_ anchor: NavigationViewportAnchor) { current.presentation.viewport = anchor }
}

/// These are all non-zoom inputs to the browser. The revision changes whenever
/// archive/workspace content is rebuilt, including replacement captures and
/// scratchpad text. Independent Capture observers still deliver live edits.
private struct ProjectWorkspaceBrowserInputs: Equatable {
    let actionsID: ObjectIdentifier
    let stateID: ObjectIdentifier
    let storeID: ObjectIdentifier
    let revision: UInt64
    let project: String
    let filter: String
    let dateFilter: String
    let columns: Int
    let packsSmallCards: Bool
    let compact: Bool
    let showsInspector: Bool
    let previewedItemID: String?
    let selection: Set<String>
    let selectionAnchor: String?
    let focusedItem: String?
    let historyAnchor: NavigationViewportAnchor?
    let color: Color
    let emptyProject: Bool
    let busy: Bool
    let navigationBlocked: Bool
}

@MainActor private struct EmptyProjectMessage: View {
    let project: String
    @ObservedObject var sync: AIWorkSyncController

    var body: some View {
        if let connection = sync.connection, connection.usesHistory,
           connection.projects?.contains(where: { $0.destination == project }) == true {
            if connection.paused {
                EmptyMessage(symbol: "pause.circle", title: "Codex sync is off",
                    message: "Open Settings → AI Tools to connect Codex and choose the chats to import into this project.")
            } else if sync.syncing {
                EmptyMessage(symbol: "arrow.triangle.2.circlepath", title: "Checking Codex history…",
                    message: "Files appear here as DaBin finds deliverables in your selected chats.")
            } else if let error = sync.error {
                EmptyMessage(symbol: "exclamationmark.circle", title: "Codex import needs attention", message: error)
            } else {
                EmptyMessage(symbol: "folder", title: "No matching Codex files yet",
                    message: "DaBin is watching for deliverables. You can change the selected chats or file types in Settings.")
            }
        } else {
            EmptyMessage(symbol: "folder", title: "Make room for your next idea",
                message: "Drop a file or paste something into this project. Your notes, links and tasks will live here too.")
        }
    }
}

/// Font/preview scaling remains inside ProjectWorkspaceCard. The equality
/// boundary only keeps the row's zoom spacing from replacing card callbacks
/// and focus controls that have otherwise retained the same content/state.
@MainActor private struct ProjectWorkspaceBrowserCard: View, Equatable {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let item: ProjectWorkspaceItem
    let itemID: String
    let inputs: ProjectWorkspaceBrowserInputs
    let state: AppState
    let actions: ProjectWorkspaceBrowserActions
    let focus: FocusState<String?>.Binding

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.itemID == rhs.itemID else { return false }
        let left = lhs.inputs
        let right = rhs.inputs
        return left.actionsID == right.actionsID && left.stateID == right.stateID
            && left.storeID == right.storeID && left.project == right.project && left.revision == right.revision
            && left.columns == right.columns && left.packsSmallCards == right.packsSmallCards
            && left.compact == right.compact && left.color == right.color
            && left.showsInspector == right.showsInspector
            && (left.previewedItemID == lhs.itemID) == (right.previewedItemID == rhs.itemID)
            && left.selection.contains(lhs.itemID) == right.selection.contains(rhs.itemID)
    }

    var body: some View {
        ProjectWorkspaceCard(state: state, item: item, selected: inputs.selection.contains(itemID),
            compact: inputs.compact, color: inputs.color, focus: focus,
            previewed: inputs.showsInspector && inputs.previewedItemID == itemID, relatedApproval: actions.relatedApproval(for: item),
            open: { actions.open(item, showsInspector: inputs.showsInspector, inspectsAI: workspaceStyle.usesOrbitBehavior) }, select: { actions.select(item) }, details: { actions.details(item) },
            makeTask: { actions.makeTasks([item]) }, drag: { try actions.drag(item) })
    }
}

@MainActor private struct ProjectWorkspaceBrowserRow: View {
    let row: ProjectWorkspaceRow
    let inputs: ProjectWorkspaceBrowserInputs
    let state: AppState
    let actions: ProjectWorkspaceBrowserActions
    let focus: FocusState<String?>.Binding
    @Environment(\.workspaceZoom) private var zoom

    var body: some View {
        // A packed singleton has no gutter. Keep its row layout unchanged
        // when only the child's live zoom metrics change.
        let columnSpacing: CGFloat = inputs.packsSmallCards ? 0 : zoom.value(12)
        let rowLayout = inputs.packsSmallCards && row.items.count > 1
            ? AnyLayout(BuddyActionFlow(spacing: 4, topAligned: true))
            : AnyLayout(ProjectWorkspaceRowLayout(spacing: columnSpacing))
        return rowLayout {
            ForEach(row.items) { item in
                ProjectWorkspaceBrowserCard(item: item, itemID: item.id, inputs: inputs,
                    state: state, actions: actions, focus: focus).equatable()
                    .workspaceZoomItem(item.id)
            }
            if !inputs.packsSmallCards {
                ForEach(0..<max(0, inputs.columns - row.items.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
        }
        // Keep Select All in the card's responder chain, where focus and
        // the project's visible selection identities are available.
        .onCommand(#selector(NSText.selectAll(_:))) {
            actions.selectAllFromKeyboard()
        }
    }
}

/// Bounded lazy groups keep rich cards scoped to the viewport. Each card keeps
/// its own semantic anchor, focus and actions through column reflow and zoom.
@MainActor private struct ProjectWorkspaceBrowser: View, Equatable {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let layout: ProjectWorkspaceRows
    let inputs: ProjectWorkspaceBrowserInputs
    let state: AppState
    let store: CaptureStore
    let actions: ProjectWorkspaceBrowserActions
    let focus: FocusState<String?>.Binding

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.inputs == rhs.inputs }

    @State private var scrollPosition: String?

    private var navigationContext: String {
        "project-\(inputs.project)-\(inputs.filter)-\(inputs.dateFilter)-\(state.navigationRestorationRevision)"
    }

    var body: some View {
        BoundedLazyColumn(rowIDs: layout.rowIDs.isEmpty ? ["project-empty"] : layout.rowIDs,
            position: $scrollPosition, contextID: navigationContext, historyAnchor: inputs.historyAnchor,
            store: store, onAnchor: { actions.recordHistory($0) }, marksRows: false,
            rowIDForAnchor: { layout.rowByItemID[$0] }, revealID: inputs.focusedItem,
            // Each lazy group contains eagerly laid-out rich cards. Keep the
            // group small while retaining the same row IDs and viewport owner.
            reservesLegacyScroller: workspaceStyle == .classic,
            estimatesUnplacedGroupsDuringZoom: true, batchConfiguration: .compact) { id in
                if let row = layout.byID[id] {
                    ProjectWorkspaceBrowserRow(row: row, inputs: inputs, state: state, actions: actions, focus: focus)
                        .padding(inputs.packsSmallCards ? EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10)
                                                      : EdgeInsets(top: 5, leading: 16, bottom: 7, trailing: 16))
                } else {
                    VStack(spacing: 8) {
                        if inputs.emptyProject {
                            EmptyProjectMessage(project: inputs.project, sync: state.aiWorkSync)
                        } else {
                            EmptyMessage(symbol: "folder", title: "No matching items", message: "Try another filter or show the complete project.")
                            Button("Show all items") { actions.resetFilters() }
                                .frame(minHeight: 32).accessibilityIdentifier("project-reset-filters")
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 5)
                }
            }
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .accessibilityIdentifier("project-items")
    }

}

/// Only a change in column count regroups the card rows. The cards still
/// receive every width proposal for text wrapping and preview sizing.
@MainActor struct ProjectGridColumns<Content: View>: View {
    let compact: Bool
    @ViewBuilder let content: (Int) -> Content
    @State private var columns = 1

    var body: some View {
        content(compact ? 1 : columns)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(ProjectColumnMeasurement(compact: compact, columns: $columns))
    }
}

private struct ProjectColumnMeasurement: ViewModifier {
    let compact: Bool
    @Binding var columns: Int
    @Environment(\.workspaceZoom) private var zoom

    func body(content: Content) -> some View {
        let zoom = zoom
        return content.onGeometryChange(for: Int?.self) { geometry in
            guard !zoom.isInteracting else { return nil }
            return zoom.columns(for: geometry.size.width, compact: compact)
        } action: { value in
            if let value, columns != value { columns = value }
        }
    }
}

@MainActor private struct ProjectWorkspaceGrid<Content: View>: View {
    let contentCache: ProjectWorkspaceContentCache
    let compact: Bool
    let content: (ProjectWorkspaceRows, Int) -> Content
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var cardMenus = BubbleCardMenuContinuity()

    var body: some View {
        ProjectGridColumns(compact: compact) { columns in
            let layout = contentCache.layout(columns: columns, bubble: workspaceStyle.usesRoundedSurfaces && !compact)
            content(layout, columns)
                .bubbleMenuGrid(cardMenus)
        }
    }
}

@MainActor struct ProjectWorkspaceView: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinTextSize) private var textSize
    @ObservedObject var state: AppState
    @ObservedObject private var workspace: WorkspaceStore
    @ObservedObject private var store: CaptureStore
    @ObservedObject private var intake: ExplorerCaptureController
    let project: String
    let showsSearchEntry: Bool
    private let chooseExportDestination: @MainActor (ProjectWorkspaceExportDocument) -> URL?
    private let pasteboard: NSPasteboard
    private let reviewDocument: ProjectExportReview.ReviewDocument?
    private var presentation: ProjectNavigationPresentation {
        get { state.projectPresentation[project] ?? ProjectNavigationPresentation() }
        nonmutating set { state.projectPresentation[project] = newValue }
    }
    private var filter: ProjectWorkspaceFilter {
        get { ProjectWorkspaceFilter(rawValue: presentation.filterRawValue) ?? .all }
        nonmutating set { presentation.filterRawValue = newValue.rawValue }
    }
    private var dateFilter: WorkspaceDateFilter { presentation.dateFilter }
    private var dateFilterTitle: String { presentation.selectedDateRange?.displayTitle ?? dateFilter.title }
    private var dateWindow: WorkspaceDateWindow {
        WorkspaceDateWindow(filter: dateFilter, selection: presentation.selectedDateRange)
    }
    private var dateFilterKey: String { dateWindow.cacheKey }
    private var hasDateFilter: Bool { presentation.selectedDateRange != nil || dateFilter != .anytime }
    private var usesCompactList: Bool { workspaceStyle == .classic && presentation.compact }
    private var selection: Set<String> {
        get { presentation.selectedIDs }
        nonmutating set { presentation.selectedIDs = newValue }
    }
    private var selectionAnchor: String? {
        get { presentation.selectionAnchor }
        nonmutating set { presentation.selectionAnchor = newValue }
    }
    @State private var contentCache: ProjectWorkspaceContentCache
    @State private var browserActions = ProjectWorkspaceBrowserActions()
    @State private var targeted = false
    @State private var exporting = false
    @State private var handoffSelection: [HandoffExportCandidate]?
    @State private var exportTask: Task<Void, Never>?
    @State private var notePresented = false
    @State private var datePickerPresented = false
    @State private var undoReceipt: ProjectTaskConversionReceipt?
    @FocusState private var focusedItem: String?

    init(state: AppState, project: String, showsSearchEntry: Bool = true, pasteboard: NSPasteboard = .general,
         chooseExportDestination: @escaping @MainActor (ProjectWorkspaceExportDocument) -> URL? = { document in
             let panel = NSSavePanel()
             panel.allowedContentTypes = [.zip]
             panel.nameFieldStringValue = document.suggestedFilename
             panel.title = document.scope == .project ? "Export project" : "Export selected items"
             panel.prompt = "Save ZIP"
             let count = document.itemCount
             panel.message = "\(document.scope.title) · \(count) \(count == 1 ? "item" : "items") from \(document.project ?? "DaBin").\nIncludes original files, text, links, notes and task details."
             return panel.runModal() == .OK ? panel.url : nil
         }, reviewDocument: ProjectExportReview.ReviewDocument? = nil) {
        self.state = state; self.project = project; self.showsSearchEntry = showsSearchEntry
        _contentCache = State(initialValue: ProjectWorkspaceContentCache(store: state.store, workspace: state.workspace))
        self.chooseExportDestination = chooseExportDestination
        self.reviewDocument = reviewDocument
        self.pasteboard = pasteboard
        _workspace = ObservedObject(wrappedValue: state.workspace)
        _store = ObservedObject(wrappedValue: state.store)
        _intake = ObservedObject(wrappedValue: state.explorerInput)
    }

    private var color: Color {
        ProjectColorChoice.color(for: workspace.projectColorHex(for: project) ?? WorkspaceStore.defaultProjectColorHex)
    }
    private var busy: Bool { exporting || intake.isBusy || state.isArchiveOperationRunning }
    private var allItems: [ProjectWorkspaceItem] {
        contentCache.items(key: project) { buildAllItems() }
    }
    private func buildAllItems() -> [ProjectWorkspaceItem] {
        var items = ProjectWorkspaceContents.captures(in: project, from: state.activeCaptures).map(ProjectWorkspaceItem.capture)
        let text = workspace.scratchpad(project: project)
        if !workspace.isNoteArchived(project: project), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(.note(workspace.scratchpadNote(project: project)))
        }
        items.sort { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        return items
    }
    private func matchingItems(_ all: [ProjectWorkspaceItem], dates: WorkspaceDateWindow? = nil) -> [ProjectWorkspaceItem] {
        let type = filter
        let dates = dates ?? dateWindow
        if dates.isUnrestricted { return type == .all ? all : all.filter { type.includes($0) } }
        return all.filter { item in
            guard type.includes(item) else { return false }
            let day = item.capture?.captureDay ?? CaptureCalendar.dayString(item.date, timeZone: dates.timeZone)
            return dates.includes(day: day)
        }
    }

    private func visibleItems(_ all: [ProjectWorkspaceItem]) -> [ProjectWorkspaceItem] {
        let dates = dateWindow
        return contentCache.visible(key: "\(filter.rawValue)-\(dates.cacheKey)-\(presentation.resumeBatch?.id.uuidString ?? "")") {
            let matching = matchingItems(all, dates: dates)
            if let batch = presentation.resumeBatch {
                let byID = Dictionary(uniqueKeysWithValues: matching.compactMap { item in item.capture.map { ($0.id, item) } })
                return batch.targetIDs.compactMap { byID[$0] }
            }
            return filter == .approved ? matching : ProjectWorkspaceItem.showingLatestDeliverables(matching)
        }
    }

    var body: some View {
        let all = allItems
        let visible = visibleItems(all)
        let selected = contentCache.selected(selection)
        let visibleIDs = contentCache.visibleIDs
        browserActions.update(state: state, project: project, visible: visible, visibleIDs: visibleIDs,
                              approvedRevisions: contentCache.approvedRevisions, focus: $focusedItem, notePresented: $notePresented, undoReceipt: $undoReceipt)
        return VStack(spacing: 0) {
            header(all: all, selected: selected)
            if presentation.resumeBatch != nil {
                HStack(spacing: 8) {
                    Text("Added together").daBinFont(12, weight: .semibold)
                    Spacer(minLength: 0)
                    Button("Show all project items") {
                        var next = presentation
                        next.resumeBatch = nil
                        next.selectedIDs.removeAll()
                        next.previewedItemID = nil
                        presentation = next
                    }.buttonStyle(DaBinActionButtonStyle(compact: true))
                        .accessibilityIdentifier("project-resume-show-all")
                }.padding(.horizontal, 14).padding(.bottom, 6)
            }
            if !selected.isEmpty { selectionActions(selected) }
            ProjectBrowserSplit { expanded in
                ProjectWorkspaceGrid(contentCache: contentCache, compact: usesCompactList) { layout, columns in
                    browser(layout: layout, columns: columns, emptyProject: all.isEmpty, showsInspector: expanded)
                }
            } inspector: { height in
                switch contentCache.item(withID: presentation.previewedItemID) {
                case .capture(let capture):
                    ExplorerInspector(state: state, workspace: workspace, capture: capture, height: height, showsProjectDetails: true)
                case .note(let note):
                    ScratchpadView(state: state, workspace: workspace, noteContext: note)
                        .accessibilityIdentifier("project-note-inspector")
                case nil:
                    ProjectPreviewPlaceholder()
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "lock").accessibilityHidden(true)
                Text(intake.isBusy ? "Saving into \(project)…" : "Saved on this Mac")
                Spacer(minLength: 0)
                if intake.canUndoMove {
                    Button("Undo move") { intake.undoLastMove() }
                        .frame(minHeight: 32).disabled(busy)
                        .accessibilityLabel("Undo project move").accessibilityIdentifier("project-undo-move")
                }
                if let receipt = undoReceipt, state.canUndoProjectTaskConversion(receipt) {
                    Button("Undo tasks") { undoTasks() }.frame(minHeight: 32).disabled(busy)
                        .accessibilityLabel("Undo task conversion").accessibilityIdentifier("project-undo-tasks")
                }
            }.daBinFont(11).foregroundStyle(Palette.muted).padding(.horizontal, 18).padding(.vertical, 8)
        }
        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.background)
        .sheet(isPresented: Binding(get: { handoffSelection != nil }, set: { if !$0 { handoffSelection = nil } })) {
            if let handoffSelection {
                HandoffExportReview(state: state, title: "Handoff", scope: "Selected project items", candidates: handoffSelection,
                                    close: { self.handoffSelection = nil })
            }
        }
        .overlay { if targeted { RoundedRectangle(cornerRadius: 12).strokeBorder(color, lineWidth: 2).allowsHitTesting(false) } }
        .onDrop(of: ExplorerTransfer.acceptedTypeIdentifiers, isTargeted: $targeted) { intake.receive($0, project: project) }
        .onChange(of: visibleIDs) { _, ids in
            let visible = Set(ids)
            let previous = presentation
            var next = previous
            next.selectedIDs.formIntersection(visible)
            if let previewedID = next.previewedItemID, !visible.contains(previewedID) { next.previewedItemID = nil }
            if let anchor = next.selectionAnchor, !visible.contains(anchor) { next.selectionAnchor = nil }
            // Keep selection and its range anchor consistent in one observed
            // snapshot. Arrivals with an unchanged selection need no publish.
            if next != previous { presentation = next }
        }
        .onAppear { focusedItem = presentation.focusedID }
        .onDisappear { exportTask?.cancel() }
        .onChange(of: project) { _, _ in exportTask?.cancel() }
        .onChange(of: focusedItem) { _, value in presentation.focusedID = value }
        .onChange(of: presentation.focusedID) { _, value in if focusedItem != value { focusedItem = value } }
        .onCopyCommand {
            do { return try visible.filter { selection.contains($0.id) }.map { item in
                switch item {
                case .capture(let capture): return try ExplorerTransfer.itemProvider(for: capture, store: store, includeInternalReference: false)
                case .note(let note): return try ProjectWorkspaceExport.noteItemProvider(note)
                }
            } } catch { state.reportFailure(error.localizedDescription); return [] }
        }
        .sheet(isPresented: $notePresented) {
            VStack(spacing: 8) {
                HStack { Text("Project notes").font(.headline); Spacer(); Button("Done") { notePresented = false }.keyboardShortcut(.cancelAction)
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("project-notes-done") }.padding()
                ScratchpadView(state: state, workspace: workspace,
                    noteContext: workspace.scratchpadNote(project: project))
            }.frame(minWidth: 400, idealWidth: 680, minHeight: 450, idealHeight: 680)
                .daBinBubbleMenuHost()
                .transformEnvironment(\.workspaceZoom) { $0 = WorkspaceZoomLayout(textSize: $0.textSize) }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Project workspace")
        .accessibilityIdentifier("project-workspace")
    }

    private func header(all: [ProjectWorkspaceItem], selected: [ProjectWorkspaceItem]) -> some View {
        HStack(spacing: 4) {
            headerActions(selected: selected)
            projectActions(all: all, selected: selected)
        }.daBinFont(12).controlSize(.regular)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-toolbar")
    }

    private func projectActions(all: [ProjectWorkspaceItem], selected: [ProjectWorkspaceItem]) -> some View {
        let items = selected.isEmpty ? all : selected
        let scope: ProjectWorkspaceExportScope = selected.isEmpty ? .project : .selection
        let copyTitle = selected.isEmpty ? "Copy project items" : "Copy selected items"
        let summaryTitle = selected.isEmpty ? "Copy project summary" : "Copy selection summary"
        return DaBinMenu(.project) {
            DaBinMenuAction("Project notes", systemImage: "note.text") { notePresented = true }
            DaBinMenuAction("Select all", systemImage: "checklist") { browserActions.selectAll() }
                .disabled(contentCache.visibleIDs.isEmpty)
            Divider()
            DaBinMenuAction(copyTitle, systemImage: "doc.on.doc") { copy(items, summary: false, scope: scope) }
                .disabled(items.isEmpty)
            DaBinMenuAction(summaryTitle, systemImage: "text.alignleft") { copy(items, summary: true, scope: scope) }
                .disabled(items.isEmpty)
            DaBinMenuAction("Export project as ZIP…", systemImage: "arrow.down.to.line") { export(all, scope: .project) }
                .disabled(all.isEmpty)
                .accessibilityIdentifier("project-menu-export-project")
            Divider()
            DaBinMenuAction("Clipboard view") { state.navigateWorkspaceMode(.clipboard) }.disabled(state.isNavigationBlocked)
            DaBinMenuAction("Shelf view") { state.navigateWorkspaceMode(.shelf) }.disabled(state.isNavigationBlocked)
        } label: {
            Label { Text("Project actions") } icon: {
                Image(systemName: "ellipsis").daBinSymbolInk(Palette.foreground)
            }.labelStyle(.iconOnly).frame(width: 32, height: 32).contentShape(Rectangle())
        }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Project actions")
            .accessibilityIdentifier("project-actions")
            .disabled(busy)
    }

    private func headerActions(selected: [ProjectWorkspaceItem]) -> some View {
        let canExport = !selected.isEmpty && !busy
        return HStack(spacing: 4) {
            if showsSearchEntry {
                Button { state.performSearchCommand() } label: {
                    Image(systemName: "magnifyingglass").frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Palette.muted).accessibilityLabel("Search everything saved in DaBin")
                    .accessibilityIdentifier("project-search").buddyHelp("Search across DaBin; refine by project in Filters")
            }
            filterMenu
            viewOptions
            ProjectConversationControls(allowsRecap: presentation.resumeBatch == nil)
            ProjectFolderButton(state: state, project: project)
            Spacer(minLength: 0)
            Button { export(selected, scope: .selection) } label: {
                ViewThatFits(in: .horizontal) {
                    Label(exporting ? "Exporting…" : "Export Selected", systemImage: "arrow.down.to.line")
                        .fixedSize()
                    Label("Export", systemImage: "arrow.down.to.line").fixedSize()
                    Image(systemName: "arrow.down.to.line").frame(width: 20)
                }
                    .daBinFont(11, weight: .medium)
                    .padding(.horizontal, 6).frame(minHeight: 28)
                    .foregroundStyle(canExport ? color : Palette.muted)
                    .background(color.opacity(canExport ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(color.opacity(canExport ? 0.24 : 0.1), lineWidth: 1))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!canExport)
                .accessibilityLabel("Export Selected").accessibilityIdentifier("project-export")
                .buddyHelp(selected.isEmpty ? "Select items to export a ZIP" : "Save \(selected.count) selected \(selected.count == 1 ? "item" : "items") as a ZIP with original files, notes and task details")
        }
    }

    private var filterMenu: some View {
        DaBinMenu(.filters) {
            ForEach(ProjectWorkspaceFilter.selectableTypes) { value in
                DaBinMenuAction { selectFilter(value) } label: {
                    Label(value.rawValue, systemImage: filter == value ? "checkmark" : "line.3.horizontal.decrease")
                }.accessibilityIdentifier("project-filter-\(value.id)")
                    .accessibilityAddTraits(filter == value ? .isSelected : [])
            }
            if filter != .all {
                Divider()
                DaBinMenuAction("Clear type filter", systemImage: "xmark.circle") { selectFilter(.all) }
                    .accessibilityIdentifier("project-filter-clear")
            }
        } label: {
            Label { Text("Project item type: \(filter.rawValue)") } icon: {
                Image(systemName: "line.3.horizontal.decrease").daBinSymbolInk(filter == .all ? Palette.muted : color)
            }.labelStyle(.iconOnly).frame(width: 32, height: 32)
                .background(filter == .all ? Color.clear : color.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(filter == .all ? Palette.muted : color)
            .accessibilityLabel("Project item type: \(filter.rawValue)")
            .accessibilityIdentifier("project-filter-menu").buddyHelp("Filter items: \(filter.rawValue)")
    }

    private var viewOptions: some View {
        HStack(spacing: 6) {
            Button { datePickerPresented.toggle() } label: {
                Image(systemName: "calendar").frame(width: 32, height: 32)
                    .background(hasDateFilter ? color.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).fixedSize()
                .foregroundStyle(hasDateFilter ? color : Palette.muted)
                .accessibilityLabel("Project date: \(presentation.selectedDateRange?.accessibilityLabel ?? dateFilter.title)")
                .accessibilityIdentifier("project-date-filter").buddyHelp("Date: \(dateFilterTitle)")
                .daBinPopover(isPresented: $datePickerPresented, arrowEdge: .bottom) {
                    WorkspaceCalendarPicker(selection: presentation.selectedDateRange, dateFilter: dateFilter,
                        activityDays: Set(allItems.map { $0.capture?.captureDay ?? CaptureCalendar.dayString($0.date) }),
                        onSelect: selectDate, onClear: clearDate,
                        dismiss: { datePickerPresented = false })
                        .environment(\.daBinAccent, color)
                        .hoverTooltips()
                }
            if workspaceStyle == .classic {
                Button { presentation.compact.toggle() } label: {
                    Image(systemName: usesCompactList ? "square.grid.2x2" : "list.bullet")
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(usesCompactList ? "Show preview grid" : "Show compact list")
                    .accessibilityIdentifier("project-view-toggle").buddyHelp(usesCompactList ? "Show preview grid" : "Show compact list")
            }
        }.daBinFont(12).foregroundStyle(Palette.muted).fixedSize()
    }

    private func selectDate(_ range: ProjectDateSelection) {
        var next = presentation
        next.selectedDateRange = range
        next.dateFilter = .anytime
        next.selectedIDs.removeAll()
        next.selectionAnchor = nil
        presentation = next
    }

    private func clearDate() {
        var next = presentation
        next.selectedDateRange = nil
        next.dateFilter = .anytime
        next.selectedIDs.removeAll()
        next.selectionAnchor = nil
        presentation = next
    }

    private func selectionActions(_ selected: [ProjectWorkspaceItem]) -> some View {
        BuddyActionFlow(spacing: 8) {
            Button { selection.removeAll(); selectionAnchor = nil } label: {
                Image(systemName: "xmark")
            }.buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true)).accessibilityLabel("Clear selection")
                .accessibilityIdentifier("project-clear-selection")
            Button("Copy", systemImage: "doc.on.doc") { copy(selected, summary: false, scope: .selection) }
                .disabled(busy)
                .accessibilityLabel("Copy selected items").accessibilityIdentifier("project-copy-selected")
            Button("Handoff", systemImage: "square.and.arrow.up") {
                handoffSelection = selected.compactMap(\.capture).map { HandoffExportCandidate(capture: $0, store: store) }
            }
            .disabled(busy || selected.contains { $0.capture == nil })
            .buddyHelp(selected.contains { $0.capture == nil } ? "Export project notes using project actions" : "Review selected items for a handoff")
            .accessibilityIdentifier("project-handoff-selected")
            Button(selected.lazy.filter { $0.capture?.isTask == false }.count == 1 ? "Make task" : "Make tasks", systemImage: "checkmark.circle") { makeTasks(selected) }
                .disabled(busy || !selected.contains { $0.capture?.isTask == false })
                .buddyHelp("Keeps each capture and file. Edit live project notes before saving them as a task.")
                .accessibilityIdentifier("project-make-tasks")
            Button("Archive", systemImage: "archivebox") { requestManagement(selected, action: .archive) }
                .disabled(busy || state.removingCaptureID != nil || state.isNavigationBlocked)
                .accessibilityIdentifier("project-archive-selected")
            Button("Delete", systemImage: "trash", role: .destructive) { requestManagement(selected, action: .trash) }
                .disabled(busy || state.removingCaptureID != nil || state.isNavigationBlocked)
                .accessibilityHint("Moves selected items and task attachments to Recently Deleted.")
                .accessibilityIdentifier("project-delete-selected")
        }.buttonStyle(DaBinActionButtonStyle(compact: true))
            .daBinFont(12).padding(.horizontal, 14).padding(.bottom, 6)
    }

    private func requestManagement(_ items: [ProjectWorkspaceItem], action: CardManagementAction) {
        guard !busy, state.removingCaptureID == nil, !state.isNavigationBlocked else { return }
        let all = allItems
        let collapsed = ProjectWorkspaceItem.collapsedRecords(in: matchingItems(all), showing: visibleItems(all))
        state.requestProjectCardManagement(items, collapsed: collapsed, action: action)
    }

    private func browser(layout: ProjectWorkspaceRows, columns: Int, emptyProject: Bool, showsInspector: Bool) -> some View {
        let inputs = ProjectWorkspaceBrowserInputs(actionsID: ObjectIdentifier(browserActions),
            stateID: ObjectIdentifier(state), storeID: ObjectIdentifier(store), revision: contentCache.visibleRevision,
            project: project, filter: filter.rawValue, dateFilter: dateFilterKey, columns: columns,
            packsSmallCards: workspaceStyle.usesRoundedSurfaces && !usesCompactList && columns == 1, compact: usesCompactList,
            showsInspector: showsInspector, previewedItemID: presentation.previewedItemID, selection: selection, selectionAnchor: selectionAnchor, focusedItem: focusedItem,
            historyAnchor: presentation.viewport, color: color, emptyProject: emptyProject,
            busy: busy, navigationBlocked: state.isNavigationBlocked)
        return ProjectWorkspaceBrowser(layout: layout, inputs: inputs, state: state, store: store,
            actions: browserActions, focus: $focusedItem).equatable()
    }
    private func selectFilter(_ value: ProjectWorkspaceFilter) {
        let previous = presentation
        var next = previous
        next.filterRawValue = (filter == value ? ProjectWorkspaceFilter.all : value).rawValue
        next.selectedIDs.removeAll()
        next.selectionAnchor = nil
        // Filter changes clear checked items, while retaining the user's
        // viewport and focused identity for the existing restoration logic.
        if next != previous { presentation = next }
    }
    private func makeTasks(_ items: [ProjectWorkspaceItem]) {
        browserActions.makeTasks(items)
    }
    private func undoTasks() {
        guard let receipt = undoReceipt else { return }
        if state.undoProjectTaskConversion(receipt) { undoReceipt = nil }
    }

    private func notes(in items: [ProjectWorkspaceItem]) -> String? {
        items.compactMap { if case .note(let note) = $0 { return note.text }; return nil }.first
    }
    private func richNote(in items: [ProjectWorkspaceItem]) -> WorkspaceScratchpad? {
        items.compactMap { if case .note(let note) = $0 { return note }; return nil }.first
    }
    private func copy(_ items: [ProjectWorkspaceItem], summary: Bool, scope: ProjectWorkspaceExportScope) {
        do {
            if summary {
                let document = try ProjectWorkspaceExport.document(project: project, captures: items.compactMap(\.capture), store: store,
                    notes: notes(in: items), scope: scope, orderedItemIDs: items.map(\.id), richNotes: richNote(in: items),
                    workspace: workspace)
                try WorkspaceClipboard.write(document.summary, to: pasteboard)
            } else {
                try ProjectWorkspaceExport.copyItems(captures: items.compactMap(\.capture), store: store, notes: notes(in: items),
                    orderedItemIDs: items.map(\.id), pasteboard: pasteboard, richNotes: richNote(in: items))
            }
            state.status = AppStatusMessage(text: "\(items.count) items copied\(summary ? " as a summary" : "").", severity: .success)
        } catch { state.reportFailure(error.localizedDescription) }
    }
    private func export(_ items: [ProjectWorkspaceItem], scope: ProjectWorkspaceExportScope) {
        guard !items.isEmpty && !busy else { return }
        do {
            let document = try ProjectWorkspaceExport.document(project: project, captures: items.compactMap(\.capture), store: store,
                notes: notes(in: items), scope: scope, orderedItemIDs: items.map(\.id), richNotes: richNote(in: items),
                workspace: workspace)
            let appearance = ExportReviewAppearance(workspaceStyle: workspaceStyle, accent: accent,
                                                    colorScheme: colorScheme, textSize: textSize)
            let review = reviewDocument ?? { try await ProjectExportReview.present($0, appearance: appearance) }
            exporting = true
            exportTask = Task { @MainActor in
                defer { exporting = false; exportTask = nil }
                do {
                    guard let reviewed = try await review(document) else { return }
                    try Task.checkCancellation()
                    guard let url = chooseExportDestination(reviewed) else { return }
                    try Task.checkCancellation()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    try await ProjectWorkspaceExport.export(reviewed, to: url)
                    let message = scope == .project ? "Project saved as ZIP." :
                        "\(document.itemCount) selected \(document.itemCount == 1 ? "item" : "items") saved as ZIP."
                    state.status = AppStatusMessage(text: message, severity: .success)
                } catch is CancellationError { }
                catch { state.reportFailure(error.localizedDescription) }
            }
        } catch { state.reportFailure(error.localizedDescription) }
    }
}
