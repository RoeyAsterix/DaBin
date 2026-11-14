import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Selection belongs to the visible destination, never to the open detail card.
@MainActor
final class CaptionSelection: ObservableObject {
    @Published private(set) var selectedIDs: Set<UUID> = []
    let isArchivedContext: Bool

    init(isArchivedContext: Bool = false) { self.isArchivedContext = isArchivedContext }

    static func orderedCaptures(_ captures: [Capture]) -> [Capture] {
        var seen: Set<UUID> = []
        return captures.filter { seen.insert($0.id).inserted }
    }

    func selectedCaptures(in captures: [Capture]) -> [Capture] {
        Self.orderedCaptures(captures).filter { selectedIDs.contains($0.id) }
    }

    func toggle(_ captures: [Capture]) {
        let ids = Set(captures.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedIDs) { selectedIDs.subtract(ids) }
        else { selectedIDs.formUnion(ids) }
    }

    func selectAll(in captures: [Capture]) { selectedIDs = Set(captures.map(\.id)) }

    func reconcile(with captures: [Capture]) {
        let surviving = selectedIDs.intersection(captures.map(\.id))
        if surviving != selectedIDs { selectedIDs = surviving }
    }

    func clear() { selectedIDs.removeAll() }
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
    private let pasteboard: NSPasteboard
    private let chooseDestination: ChooseDestination
    private let exportDocument: Export

    init(pasteboard: NSPasteboard = .general,
         chooseDestination: @escaping ChooseDestination = CaptionSelectionTransfer.chooseDestination,
         exportDocument: @escaping Export = { try await ProjectWorkspaceExport.export($0, to: $1) }) {
        self.pasteboard = pasteboard
        self.chooseDestination = chooseDestination
        self.exportDocument = exportDocument
    }

    func copy(_ captures: [Capture], store: CaptureStore) throws {
        try ProjectWorkspaceExport.copyItems(captures: captures, store: store, pasteboard: pasteboard)
    }

    /// The value-only document freezes exactly this selection before the panel
    /// opens. A later arrival cannot be added to an in-progress export.
    func export(_ captures: [Capture], store: CaptureStore) async throws -> Int? {
        guard !isExporting else { return nil }
        let document = try ProjectWorkspaceExport.document(project: nil, captures: captures, store: store, scope: .selection)
        guard let url = chooseDestination(document) else { return nil }
        isExporting = true
        defer { isExporting = false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try await exportDocument(document, url)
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
    @ObservedObject var state: AppState
    let captures: [Capture]
    let contextID: String
    let archivedItems: Bool
    let selectionToolbarMaxWidth: CGFloat?
    /// Compact lists start selection from a card and reveal bulk actions only
    /// while items are selected; other destinations retain their selection row.
    let showsSelectionPrompt: Bool
    let showsSelectionOverview: Bool
    let content: Content
    @StateObject private var selection: CaptionSelection
    @StateObject private var transfer: CaptionSelectionTransfer

    init(state: AppState, captures: [Capture], contextID: String, archivedItems: Bool = false,
         selectionToolbarMaxWidth: CGFloat? = nil, showsSelectionPrompt: Bool = true, showsSelectionOverview: Bool = true,
         transfer: CaptionSelectionTransfer? = nil, @ViewBuilder content: () -> Content) {
        self.state = state; self.captures = captures; self.contextID = contextID
        self.archivedItems = archivedItems
        self.selectionToolbarMaxWidth = selectionToolbarMaxWidth
        self.showsSelectionPrompt = showsSelectionPrompt
        self.showsSelectionOverview = showsSelectionOverview
        _selection = StateObject(wrappedValue: CaptionSelection(isArchivedContext: archivedItems))
        _transfer = StateObject(wrappedValue: transfer ?? CaptionSelectionTransfer())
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
                            Text("Select all").padding(.horizontal, workspaceStyle == .bubble ? 8 : 0)
                                .frame(minHeight: 32)
                                .background { if workspaceStyle == .bubble { DaBinBubbleSurface(tint: accent, role: .control) } }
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
                .padding(.horizontal, 14).padding(.vertical, workspaceStyle == .bubble ? 0 : 6)
                .frame(maxWidth: selectionToolbarMaxWidth ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(workspaceStyle == .bubble ? Color.clear : Palette.soft)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("caption-selection-actions")
            }
            content.environment(\.captionSelection, selection)
        }
        .onChange(of: captures.map(\.id), initial: true) { _, _ in selection.reconcile(with: captures) }
        .onChange(of: contextID) { _, _ in selection.clear() }
        .onChange(of: selection.selectedIDs) { _, ids in
            if !ids.isEmpty && !archivedItems {
                state.projectShortcutSelection = selection
                state.projectShortcutSelectionRoute = state.route
            }
        }
        .onDisappear {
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
        guard !unavailable, !selected.isEmpty else { return }
        let chosen = selected
        Task { @MainActor in
            do {
                if let count = try await transfer.export(chosen, store: state.store) {
                    state.status = AppStatusMessage(text: "\(count) selected \(count == 1 ? "item" : "items") saved as ZIP.", severity: .success)
                }
            } catch { state.reportFailure(error.localizedDescription) }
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
        Image(systemName: selected ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(selected || partial ? accent : Palette.muted)
            .frame(width: 32, height: 32)
            .background {
                if workspaceStyle == .bubble {
                    DaBinBubbleSurface(tint: selected || partial ? accent : Palette.muted, role: .orb)
                        .frame(width: 23, height: 23)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(selected || partial ? accent.opacity(0.15) : Palette.soft)
                }
            }
            .contentShape(Rectangle())
    }
}
