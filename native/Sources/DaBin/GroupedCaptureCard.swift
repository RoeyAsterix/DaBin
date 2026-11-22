import SwiftUI

@MainActor
struct GroupedCaptureCard: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    let group: CaptureCardGroup
    var compact = false
    var showsCopyButton = true
    var showsProject = true
    @State private var confirmsRemoval = false
    @State private var removalCaptures: [Capture] = []

    private var primary: Capture { group.primary }
    private var title: String { "\(group.captures.count) captures" }
    private var resolvedProjects: [String?] {
        group.captures.map { ExplorerQuery.project(of: $0, in: state.store.captures) }
    }
    private var hasMixedProjects: Bool { Set(resolvedProjects).count > 1 }
    private var resolvedProject: String? { hasMixedProjects ? nil : (resolvedProjects.first ?? nil) }
    private var resolvedProjectColor: String? {
        resolvedProject.map { state.workspace.projectColorHex(for: $0) ?? WorkspaceStore.defaultProjectColorHex }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                CaptionSelectionButton(state: state, captures: group.captures, isGroup: true, groupID: "batch-" + primary.id.uuidString)
                Spacer(minLength: 0)
                ShelfPinButton(state: state, workspace: state.workspace, captures: group.captures,
                               groupID: "batch-" + primary.id.uuidString)
                cardActions
            }
            if group.isMinimized {
                collapsedOverview
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(group.captures.enumerated()), id: \.element.id) { index, capture in
                        GroupedCaptureItem(state: state, capture: capture, compact: compact,
                                           showsProjectBackground: hasMixedProjects)
                        if workspaceStyle == .classic && index < group.captures.count - 1 {
                            Rectangle().fill(Palette.line).frame(height: 0.5)
                                .padding(.horizontal, 6)
                        }
                    }
                }
            }

            HStack(alignment: .center, spacing: 6) {
                if showsProject {
                    ProjectChipLabel(name: hasMixedProjects ? "Multiple projects" : resolvedProject,
                                     colorHex: hasMixedProjects ? nil : resolvedProjectColor)
                }
            }

        }
        .padding(workspaceStyle == .bubble ? 7 : compact ? 10 : 12)
        .projectCardBackground(workspace: state.workspace, projectName: resolvedProject, cornerRadius: 12)
        .overlay {
            if workspaceStyle == .classic {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.7)
            }
        }
        .alert("Delete \(removalCaptures.count) visible \(removalCaptures.count == 1 ? "capture" : "captures") from this batch?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) { removalCaptures = [] }
            Button("Delete \(removalCaptures.count) visible \(removalCaptures.count == 1 ? "capture" : "captures")", role: .destructive) {
                let captures = removalCaptures
                removalCaptures = []
                Task { await state.removeCaptures(captures) }
            }.disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning || removalCaptures.isEmpty)
        } message: {
            Text("Only these captures will move to Recently Deleted, where you can restore them. Hidden and newly saved captures are kept. Files at their original locations are kept.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Batch of \(group.captures.count) captured items")
    }

    private var cardActions: some View {
        DaBinMenu(.selection) {
            if showsCopyButton {
                DaBinMenuAction("Copy visible captures", systemImage: "doc.on.doc") { state.copyCapturesToClipboard(group.captures) }
            }
            DaBinMenuAction(group.isMinimized ? "Expand batch items" : "Collapse batch items",
                   systemImage: group.isMinimized ? "chevron.down" : "chevron.up") { state.toggleMinimized(group.captures) }
            CaptureCollectionOriginalFolders(state: state, captures: group.captures)
            DaBinMenuAction("Archive visible captures…", systemImage: "archivebox") {
                state.requestCardManagement(captures: group.captures, notes: [], action: .archive)
            }.disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
            DaBinMenuAction(primary.comment.isEmpty ? "Add comment" : "Edit comment", systemImage: "text.bubble") { state.openCapture(primary.id, focus: "comment") }
            DaBinMenuAction(primary.reminderAt == nil ? "Add reminder" : "Edit reminder", systemImage: "clock") { state.openCapture(primary.id, focus: "reminder") }
            DaBinMenuAction("Move batch to Recently Deleted…", systemImage: "trash", role: .destructive, action: requestRemoval)
                .accessibilityIdentifier("capture-trash-batch-\(primary.id.uuidString)")
                .disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }.bubbleFloatingMenuSource("batch-" + primary.id.uuidString)
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(accent).accessibilityLabel("More batch actions").buddyHelp("More batch actions")
            .accessibilityIdentifier("capture-more-batch-\(primary.id.uuidString)")
    }

    private func requestRemoval() {
        guard state.removingCaptureID == nil, !state.isArchiveOperationRunning else { return }
        let liveIDs = Set(state.store.captures.map(\.id))
        removalCaptures = group.captures.filter { liveIDs.contains($0.id) }
        guard !removalCaptures.isEmpty else { return }
        confirmsRemoval = true
    }

    private var collapsedOverview: some View {
        Button { state.toggleMinimized(group.captures) } label: {
            VStack(alignment: .leading, spacing: 8) {
                CollectionPreviewMosaic(store: state.store, captures: group.captures, compact: compact)
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: compact ? 3 : 4) {
                        Text(title)
                            .font(.system(size: zoom.fontSize(compact ? 13 : 14), weight: .semibold))
                            .foregroundStyle(Palette.foreground)
                            .accessibilityIdentifier("collection-batch-count")
                        CaptureReceiptView(capture: primary, category: "Batch", fontSize: compact ? 10 : 11)
                            .accessibilityIdentifier("collection-batch-time")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: zoom.fontSize(11), weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 32, height: 32)
                        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Expand batch items")
        .accessibilityValue("\(title), \(captureReceiptText(primary))")
        .accessibilityHint("Shows every saved item without changing the originals")
        .accessibilityIdentifier("collection-batch-summary")
        .captureDragSource(state: state, captures: group.captures, label: title)
        .buddyHelp("Open collection")
    }


}

@MainActor
private struct GroupedCaptureItem: View {
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    let compact: Bool
    var showsProjectBackground = false

    var body: some View {
        Group {
            if compact { compactContent }
            else {
                CaptureRow(state: state, capture: capture, featured: false,
                           embeddedInCard: true, showsProject: false).padding(6)
            }
        }
        .projectCardBackground(workspace: state.workspace,
                               projectName: ExplorerQuery.project(of: capture, in: state.store.captures),
                               cornerRadius: 8, baseColor: Palette.surface.opacity(0.72),
                               enabled: showsProjectBackground)
    }

    private var compactContent: some View {
        CaptureRow(state: state, capture: capture, featured: false,
                   embeddedInCard: true, showsProject: false, compactReceipt: true)
            .padding(6)
    }
}
