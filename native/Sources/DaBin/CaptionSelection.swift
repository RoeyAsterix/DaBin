import SwiftUI

/// Selection belongs to the visible destination, never to the open detail card.
@MainActor
final class CaptionSelection: ObservableObject {
    @Published private(set) var selectedIDs: Set<UUID> = []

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

/// A request freezes only selected visible records. New arrivals and records
/// hidden by a filter cannot silently join a pending management operation.
@MainActor
struct CaptionSelectionScope<Content: View>: View {
    @ObservedObject var state: AppState
    let captures: [Capture]
    let contextID: String
    let content: Content
    @StateObject private var selection = CaptionSelection()

    init(state: AppState, captures: [Capture], contextID: String,
         @ViewBuilder content: () -> Content) {
        self.state = state; self.captures = captures; self.contextID = contextID
        self.content = content()
    }

    private var selected: [Capture] { selection.selectedCaptures(in: captures) }
    private var unavailable: Bool {
        state.isImporting || state.removingCaptureID != nil || state.isArchiveOperationRunning || state.isNavigationBlocked
    }

    var body: some View {
        VStack(spacing: 0) {
            if !selected.isEmpty {
                BuddyActionFlow(spacing: 8) {
                    Text("\(selected.count) selected")
                        .font(.system(size: 12, weight: .medium))
                        .accessibilityIdentifier("caption-selection-count")
                    BuddyIconButton(symbol: "archivebox", title: "Archive selected items", visualLabel: "Archive") {
                        request(.archive)
                    }.accessibilityIdentifier("caption-archive-selected")
                    BuddyIconButton(symbol: "trash", title: "Delete selected items", visualLabel: "Delete") {
                        request(.trash)
                    }.accessibilityIdentifier("caption-delete-selected")
                        .accessibilityHint("Moves selected items and task attachments to Recently Deleted.")
                    Button("Select all") { selection.selectAll(in: captures) }
                        .frame(minHeight: 32).buttonStyle(.plain)
                        .accessibilityIdentifier("caption-select-all")
                    Button("Clear selection") { selection.clear() }
                        .frame(minHeight: 32).buttonStyle(.plain)
                        .accessibilityIdentifier("caption-clear-selection")
                }
                .disabled(unavailable)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.soft)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("caption-selection-actions")
            }
            content.environment(\.captionSelection, selection)
        }
        .onChange(of: captures.map(\.id), initial: true) { _, _ in selection.reconcile(with: captures) }
        .onChange(of: contextID) { _, _ in selection.clear() }
    }

    private func request(_ action: CardManagementAction) {
        guard !unavailable, !selected.isEmpty else { return }
        state.requestCardManagement(captures: selected, notes: [], action: action)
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
    @Environment(\.daBinAccent) private var accent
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
            Image(systemName: selected ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(selected || partial ? accent : Palette.muted)
                .frame(width: 32, height: 32)
                .background(selected || partial ? accent.opacity(0.15) : Palette.soft,
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(state.isNavigationBlocked || state.isArchiveOperationRunning || state.removingCaptureID != nil)
            .accessibilityLabel("\(selected ? "Deselect" : "Select") \(itemDescription)")
            .accessibilityValue(selected ? "Selected" : partial ? "Partially selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("caption-select-\(isGroup ? "group-" + (groupID ?? captures[0].id.uuidString) : captures[0].id.uuidString)")
            .buddyHelp(selected ? "Deselect item" : "Select item")
    }
}
