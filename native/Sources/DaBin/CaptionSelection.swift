import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Selection belongs to the visible destination, never to the open detail card.
@MainActor
final class CaptionSelection: ObservableObject {
    @Published private(set) var selectedIDs: Set<UUID> = []
    private var offscreenIDs: Set<UUID> = []
    let isArchivedContext: Bool

    init(isArchivedContext: Bool = false) { self.isArchivedContext = isArchivedContext }

    static func orderedCaptures(_ captures: [Capture]) -> [Capture] {
        var seen: Set<UUID> = []
        return captures.filter { seen.insert($0.id).inserted }
    }

    func selectedCaptures(in captures: [Capture]) -> [Capture] {
        guard !selectedIDs.isEmpty else { return [] }
        return Self.orderedCaptures(captures.filter { selectedIDs.contains($0.id) })
    }

    func toggle(_ captures: [Capture]) {
        let ids = Set(captures.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedIDs) { selectedIDs.subtract(ids) }
        else { selectedIDs.formUnion(ids) }
    }

    func selectAll(in captures: [Capture]) { selectedIDs = Set(captures.map(\.id)) }

    /// A responsive week can briefly show one of its days. Keep previously checked
    /// week members for restoration while exposing only visible IDs to actions.
    func reconcile(with captures: [Capture], retainingWithin week: [Capture]? = nil) {
        guard !selectedIDs.isEmpty || !offscreenIDs.isEmpty else { return }
        let previous = selectedIDs.union(offscreenIDs)
        let visible = previous.intersection(captures.map(\.id))
        if let week {
            offscreenIDs = previous.subtracting(visible).intersection(week.map(\.id))
        } else { offscreenIDs.removeAll() }
        if visible != selectedIDs { selectedIDs = visible }
    }

    func clear() {
        offscreenIDs.removeAll()
        selectedIDs.removeAll()
    }
}

private struct CaptionSelectionKey: EnvironmentKey {
    static let defaultValue: CaptionSelection? = nil
}

extension EnvironmentValues {
    var captionSelection: CaptionSelection? {
        get { self[CaptionSelectionKey.self] }
        set { self[CaptionSelectionKey.self] = newValue }
    }
}

/// Native copy and ZIP export share the same original-preserving implementation
/// as project workspaces. The injected boundaries keep UI tests off the user's
/// clipboard and away from save panels or personal export destinations.
@MainActor
final class CaptionSelectionTransfer: ObservableObject {
    typealias ChooseDestination = @MainActor (ProjectWorkspaceExportDocument) -> URL?
    typealias Export = @Sendable (ProjectWorkspaceExportDocument, URL) async throws -> Void
    @Published private(set) var isExporting = false
    private let clipboard: CaptureClipboardService
    private let chooseDestination: ChooseDestination
    private let exportDocument: Export
    private let reviewDocument: ProjectExportReview.ReviewDocument?

    init(clipboard: CaptureClipboardService,
         chooseDestination: @escaping ChooseDestination = CaptionSelectionTransfer.chooseDestination,
         exportDocument: @escaping Export = { try await ProjectWorkspaceExport.export($0, to: $1) },
         reviewDocument: ProjectExportReview.ReviewDocument? = nil) {
        self.clipboard = clipboard
        self.chooseDestination = chooseDestination
        self.exportDocument = exportDocument
        self.reviewDocument = reviewDocument
    }

    func copy(_ captures: [Capture], store: CaptureStore) throws {
        try ProjectWorkspaceExport.validateLiveSelection(captures, in: store)
        try clipboard.copy(captures, managedURL: store.managedURL(for:))
    }

    /// The value-only document freezes exactly this selection before the panel
    /// opens. A later arrival cannot be added to an in-progress export.
    func export(_ captures: [Capture], store: CaptureStore, appearance: ExportReviewAppearance? = nil) async throws -> Int? {
        let appearance = appearance ?? ExportReviewAppearance()
        try Task.checkCancellation()
        guard !isExporting else { return nil }
        isExporting = true
        defer { isExporting = false }
        let requested = try ProjectWorkspaceExport.document(project: nil, captures: captures, store: store, scope: .selection)
        let review = reviewDocument ?? { try await ProjectExportReview.present($0, appearance: appearance) }
        guard let document = try await review(requested) else { return nil }
        try Task.checkCancellation()
        guard let url = chooseDestination(document) else { return nil }
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try await exportDocument(document, url)
        try Task.checkCancellation()
        return document.itemCount
    }

    static func chooseDestination(_ document: ProjectWorkspaceExportDocument) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = document.suggestedFilename
        panel.title = "Export selected items"
        panel.prompt = "Save ZIP"
        panel.message = "\(document.itemCount) selected items. Includes original files, text, links and task details."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// A request freezes only selected visible records. New arrivals and records
/// hidden by a filter cannot silently join a pending management operation.
@MainActor
struct CaptionSelectionScope<Content: View>: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinTextSize) private var textSize
    @ObservedObject var state: AppState
    let captures: [Capture]
    let contextID: String
    let retainedCaptures: [Capture]?
    let archivedItems: Bool
    let selectionToolbarMaxWidth: CGFloat?
    /// Compact lists start selection from a card and reveal bulk actions only
    /// while items are selected; other destinations retain their selection row.
    let showsSelectionPrompt: Bool
    let showsSelectionOverview: Bool
    let content: Content
    @StateObject private var selection: CaptionSelection
    @StateObject private var transfer: CaptionSelectionTransfer
    @State private var exportTask: Task<Void, Never>?

    init(state: AppState, captures: [Capture], contextID: String, archivedItems: Bool = false,
         selectionToolbarMaxWidth: CGFloat? = nil, showsSelectionPrompt: Bool = true, showsSelectionOverview: Bool = true,
         selection: CaptionSelection? = nil, retainedCaptures: [Capture]? = nil,
         transfer: CaptionSelectionTransfer? = nil, @ViewBuilder content: () -> Content) {
        self.state = state; self.captures = captures; self.contextID = contextID
        self.archivedItems = archivedItems
        self.retainedCaptures = retainedCaptures
        self.selectionToolbarMaxWidth = selectionToolbarMaxWidth
        self.showsSelectionPrompt = showsSelectionPrompt
        self.showsSelectionOverview = showsSelectionOverview
        _selection = StateObject(wrappedValue: selection ?? CaptionSelection(isArchivedContext: archivedItems))
        _transfer = StateObject(wrappedValue: transfer ?? CaptionSelectionTransfer(clipboard: state.captureClipboard))
        self.content = content()
    }

    private var selected: [Capture] { selection.selectedCaptures(in: captures) }
    private var selectionSummary: String {
        if !selected.isEmpty { return "\(selected.count) selected" }
        let count = CaptionSelection.orderedCaptures(captures).count
        return "\(count) \(count == 1 ? "item" : "items")"
    }
    private var unavailable: Bool {
        transfer.isExporting || state.isImporting || state.removingCaptureID != nil || state.isArchiveOperationRunning
            || state.cardSelectionIsBlocked(insideArchivedCards: archivedItems)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !captures.isEmpty && ((showsSelectionPrompt && showsSelectionOverview) || !selected.isEmpty) {
                BuddyActionFlow(spacing: 8) {
                    if showsSelectionOverview {
                        Text(selectionSummary)
                            .font(.system(size: 12, weight: .medium))
                            .accessibilityIdentifier("caption-selection-count")
                        Button { selection.selectAll(in: captures) } label: {
                            Text("Select all").padding(.horizontal, workspaceStyle.usesRoundedSurfaces ? 8 : 0)
                                .frame(minHeight: 32)
                                .background { if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control) } }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("caption-select-all")
                    }
                    if !selected.isEmpty {
                        BuddyIconButton(symbol: "doc.on.doc", title: "Copy selected items", visualLabel: "Copy") { copySelected() }
                            .accessibilityIdentifier("caption-copy-selected")
                        BuddyIconButton(symbol: "arrow.down.to.line", title: "Export selected items as ZIP", visualLabel: transfer.isExporting ? "Exporting…" : "Export") { exportSelected() }
                            .accessibilityIdentifier("caption-export-selected")
                        BuddyIconButton(symbol: archivedItems ? "arrow.uturn.backward" : "archivebox",
                            title: archivedItems ? "Restore selected items" : "Archive selected items",
                            visualLabel: archivedItems ? "Restore" : "Archive") {
                            if archivedItems {
                                let chosen = selected
                                Task { await state.restoreArchivedCards(captures: chosen) }
                            } else { request(.archive) }
                        }.accessibilityIdentifier(archivedItems ? "caption-restore-selected" : "caption-archive-selected")
                        BuddyIconButton(symbol: "trash", title: "Delete selected items", visualLabel: "Delete") { request(.trash) }
                            .accessibilityIdentifier("caption-delete-selected")
                            .accessibilityHint("Moves selected items and task attachments to Recently Deleted.")
                        Button { selection.clear() } label: {
                            Text("Clear selection").frame(minHeight: 32).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("caption-clear-selection")
                    }
                }
                .disabled(unavailable)
                .padding(.horizontal, 14).padding(.vertical, workspaceStyle.usesRoundedSurfaces ? 0 : 6)
                .frame(maxWidth: selectionToolbarMaxWidth ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("caption-selection-actions")
            }
            content.environment(\.captionSelection, selection)
        }
        .onChange(of: captures.map(\.id), initial: true) { _, _ in
            selection.reconcile(with: captures, retainingWithin: retainedCaptures)
        }
        .onChange(of: retainedCaptures?.map(\.id)) { _, _ in
            selection.reconcile(with: captures, retainingWithin: retainedCaptures)
        }
        .onChange(of: contextID) { _, _ in exportTask?.cancel(); selection.clear() }
        .onChange(of: selection.selectedIDs) { _, ids in
            if !ids.isEmpty && !archivedItems {
                state.projectShortcutSelection = selection
                state.projectShortcutSelectionRoute = state.route
            }
        }
        .onDisappear {
            exportTask?.cancel()
            if state.projectShortcutSelection === selection { state.projectShortcutSelection = nil }
        }
    }

    private func copySelected() {
        guard !unavailable, !selected.isEmpty else { return }
        do {
            try transfer.copy(selected, store: state.store)
            state.status = AppStatusMessage(text: "\(selected.count) items copied.", severity: .success)
        } catch { state.reportFailure(error.localizedDescription) }
    }

    private func exportSelected() {
        guard !unavailable, !selected.isEmpty, exportTask == nil else { return }
        let chosen = selected
        let appearance = ExportReviewAppearance(workspaceStyle: workspaceStyle, accent: accent,
                                                colorScheme: colorScheme, textSize: textSize)
        exportTask = Task { @MainActor in
            defer { exportTask = nil }
            do {
                if let count = try await transfer.export(chosen, store: state.store, appearance: appearance) {
                    try Task.checkCancellation()
                    state.status = AppStatusMessage(text: "\(count) selected \(count == 1 ? "item" : "items") saved as ZIP.", severity: .success)
                }
            } catch is CancellationError { }
            catch { state.reportFailure(error.localizedDescription) }
        }
    }

    private func request(_ action: CardManagementAction) {
        guard !unavailable, !selected.isEmpty else { return }
        state.requestCardManagement(captures: selected, notes: [], action: action)
        // The shared confirmation belongs to the board. Close this sheet first
        // so macOS can present it on the owning window without competing sheets.
        if archivedItems, state.pendingCardManagement != nil { state.showingArchivedCards = false }
    }
}

@MainActor
struct CaptionSelectionButton: View {
    @Environment(\.captionSelection) private var selection
    let state: AppState
    let captures: [Capture]
    var isGroup = false
    var groupID: String? = nil

    var body: some View {
        if let selection, !captures.isEmpty {
            ObservedCaptionSelectionButton(state: state, captures: captures, selection: selection,
                                          isGroup: isGroup, groupID: groupID)
        }
    }
}

@MainActor
private struct ObservedCaptionSelectionButton: View {
    @ObservedObject var state: AppState
    let captures: [Capture]
    @ObservedObject var selection: CaptionSelection
    let isGroup: Bool
    let groupID: String?

    private var ids: Set<UUID> { Set(captures.map(\.id)) }
    private var selected: Bool { ids.isSubset(of: selection.selectedIDs) }
    private var partial: Bool { !selected && !ids.isDisjoint(with: selection.selectedIDs) }
    private var itemDescription: String {
        ids.count == 1 ? (captures[0].title.isEmpty ? "item" : captures[0].title) : "\(ids.count) visible items"
    }

    var body: some View {
        Button { selection.toggle(captures) } label: {
            CaptionSelectionMark(selected: selected, partial: partial)
        }.buttonStyle(.plain)
            .disabled(state.cardSelectionIsBlocked(insideArchivedCards: selection.isArchivedContext) || state.isArchiveOperationRunning || state.removingCaptureID != nil)
            .accessibilityLabel("\(selected ? "Deselect" : "Select") \(itemDescription)")
            .accessibilityValue(selected ? "Selected" : partial ? "Partially selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("caption-select-\(isGroup ? "group-" + (groupID ?? captures[0].id.uuidString) : captures[0].id.uuidString)")
            .buddyHelp(selected ? "Deselect item" : "Select item")
    }
}


/// Shared by the actionable card button and the read-only walkthrough sample.
struct CaptionSelectionMark: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    let selected: Bool
    var partial = false

    var body: some View {
        Group {
            if workspaceStyle.usesRoundedSurfaces {
                ZStack {
                    if selected || partial {
                        Circle().fill(Palette.foreground)
                        Image(systemName: selected ? "checkmark" : "minus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Palette.surface)
                    } else {
                        Circle().strokeBorder(Palette.muted, lineWidth: 1.25)
                    }
                }
                .frame(width: 17, height: 17)
                .frame(width: 32, height: 32)
            } else {
                Image(systemName: selected ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected || partial ? accent : Palette.muted)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(selected || partial ? accent.opacity(0.15) : Palette.soft))
            }
        }
        .contentShape(Rectangle())
    }
}
