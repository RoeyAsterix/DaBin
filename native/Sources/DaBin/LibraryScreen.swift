import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryScreen: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject private var workspace: WorkspaceStore
    @StateObject private var shelfCapture: ShelfCaptureController
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinTutorialTargets) private var tutorialTargets
    @State private var targeted = false
    @State private var exportReview: [HandoffExportCandidate]?

    private struct ScrollContext: Equatable {
        let project: String?
        let mode: WorkspaceMode
    }

    init(state: AppState) {
        self.state = state
        _workspace = ObservedObject(wrappedValue: state.workspace)
        _shelfCapture = StateObject(wrappedValue: ShelfCaptureController(state: state))
    }

    private var items: [Capture] {
        WorkspaceQuery.items(state.store.captures, workspace: workspace, project: state.libraryProject,
            filter: state.filter, query: "", pinnedOnly: false)
    }
    private var applications: [String] { Set(state.activeCaptures.compactMap(WorkspaceQuery.sourceName)).sorted() }
    private var hasMetadataFilters: Bool {
        workspace.sourceApplication != nil || workspace.dateFilter != .anytime || workspace.originFilter != .all
    }

    var body: some View {
        VStack(spacing: 0) {
            if workspaceStyle == .orbit {
                if tutorialTargets.contains(.projectModes) { modeStrip }
                if workspace.mode != .scratchpad && (workspace.mode != .collection || workspace.showsOrbitProjectBoard || state.libraryProject == nil) {
                    orbitFilters
                }
            } else if workspace.mode != .collection || state.libraryProject == nil || tutorialTargets.contains(.projectModes) { controls }
            if let error = workspace.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(Palette.task)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if workspace.mode == .scratchpad {
                if workspace.isNoteArchived(project: state.libraryProject) {
                    VStack(spacing: 12) {
                        EmptyMessage(symbol: "archivebox", title: "Notes archived", message: "Restore these notes to continue editing.")
                        Button("Open Archived cards") { state.presentArchivedCards() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { ScratchpadView(state: state, workspace: workspace) }
            } else if workspace.mode == .collection {
                if workspaceStyle == .orbit && workspace.showsOrbitProjectBoard {
                    OrbitProjectBoard(state: state)
                } else if let project = state.libraryProject {
                    ProjectWorkspaceView(state: state, project: project, showsSearchEntry: false).id(project)
                } else {
                    ExplorerScreen(state: state, showsSearchEntry: false)
                }
            } else {
                ProjectBrowserSplit { expanded in
                    itemList(showsInspector: expanded)
                } inspector: { height in
                    if let selected = items.first(where: { $0.id == workspace.selectedCaptureID }) {
                        ExplorerInspector(state: state, workspace: workspace, capture: selected, height: height, showsProjectDetails: true)
                    } else {
                        ProjectPreviewPlaceholder()
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { exportReview != nil }, set: { if !$0 { exportReview = nil } })) {
            if let exportReview {
                HandoffExportReview(state: state, title: "Shelf handoff",
                    scope: "Shown Shelf items · current filters applied", candidates: exportReview,
                    close: { self.exportReview = nil })
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            modeStrip
            if workspace.mode != .scratchpad {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        CaptureFilterStrip(selection: $state.filter, spacing: 2)
                        Spacer(minLength: 0)
                        metadataFilterControls
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        CaptureFilterStrip(selection: $state.filter, spacing: 2)
                        HStack(spacing: 4) { metadataFilterControls; Spacer(minLength: 0) }
                    }
                }
            }
        }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
    }

    private var modeStrip: some View {
        HStack(spacing: 4) {
                ForEach(WorkspaceMode.allCases) { mode in
                    Button { state.navigateWorkspaceMode(mode) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.symbol).font(.system(size: 13, weight: .medium)).accessibilityHidden(true)
                            Text(mode.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        }.padding(.horizontal, workspaceStyle.usesRoundedSurfaces ? 5 : 0)
                         .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).disabled(state.isNavigationBlocked)
                        .foregroundStyle(workspace.mode == mode ? Palette.foreground : Palette.muted)
                        .background {
                            if workspaceStyle.usesRoundedSurfaces {
                                if workspace.mode == mode { DaBinBubbleSurface(tint: accent, role: .control) }
                            } else { RoundedRectangle(cornerRadius: 7).fill(workspace.mode == mode ? Palette.surface : .clear) }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(workspaceStyle == .classic && workspace.mode == mode ? Palette.line : .clear, lineWidth: 0.6))
                        .accessibilityLabel(mode.title).accessibilityIdentifier("workspace-mode-\(mode.rawValue)")
                        .accessibilityAddTraits(workspace.mode == mode ? .isSelected : [])
                        .buddyHelp(mode == .scratchpad ? "Autosaving notes for this project" : "Open \(mode.title)")
                }
            }
            .padding(3).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 9))
            .daBinTutorialAnchor(.projectModes)
    }

    private var orbitFilters: some View {
        HStack(spacing: 6) {
            DaBinMenu(.filters) {
                ForEach(CaptureFilter.allCases) { filter in
                    DaBinMenuAction(filter.title, systemImage: state.filter == filter ? "checkmark" : filter.buddySymbol) {
                        state.filter = filter
                    }
                }
            } label: { Label(state.filter == .all ? "All types" : state.filter.title, systemImage: "line.3.horizontal.decrease") }
                .accessibilityLabel("Filter project cards by type")
            Spacer(minLength: 0)
            metadataFilterControls
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 12).padding(.vertical, 2)
    }

    private var metadataFilterControls: some View {
        HStack(spacing: 4) {
            filtersMenu.labelStyle(.iconOnly).menuIndicator(.hidden)
                .frame(width: 32, height: 32)
                .background(hasMetadataFilters ? accent.opacity(0.13) : .clear, in: Circle())
                .buddyHelp("Filter by date, source or capture origin")
            if workspace.mode == .clipboard {
                BuddyIconButton(symbol: workspace.snippetsOnly ? "text.badge.star" : "clock.arrow.circlepath",
                    title: workspace.snippetsOnly ? "Show recent clipboard items" : "Show named snippets",
                    isActive: workspace.snippetsOnly) { workspace.snippetsOnly.toggle() }
                    .accessibilityIdentifier("workspace-snippets-toggle")
            }
            ProjectFolderButton(state: state, project: state.libraryProject)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var filtersMenu: some View {
        DaBinMenu(.filters) {
            DaBinMenu(.date) {
                ForEach(WorkspaceDateFilter.allCases) { value in
                    DaBinMenuAction { workspace.dateFilter = value } label: {
                        Label(value.title, systemImage: workspace.dateFilter == value ? "checkmark" : "calendar")
                    }
                }
            } label: { Label("Date: \(workspace.dateFilter.title)", systemImage: "calendar") }
            DaBinMenu(.source) {
                DaBinMenuAction("All applications", systemImage: "square.grid.2x2") { workspace.sourceApplication = nil }
                ForEach(applications, id: \.self) { application in
                    DaBinMenuAction { workspace.sourceApplication = application } label: {
                        Label(application, systemImage: workspace.sourceApplication == application ? "checkmark" : "app")
                    }
                }
            } label: { Label(workspace.sourceApplication ?? "Source application", systemImage: "app") }
            DaBinMenu(.origin) {
                ForEach(WorkspaceOriginFilter.allCases) { origin in
                    DaBinMenuAction { workspace.originFilter = origin } label: {
                        Label(origin.title, systemImage: workspace.originFilter == origin ? "checkmark" : "arrow.down.doc")
                    }
                }
            } label: { Label(workspace.originFilter.title, systemImage: "arrow.down.doc") }
            if hasMetadataFilters {
                Divider()
                DaBinMenuAction("Clear extra filters", systemImage: "line.3.horizontal.decrease.circle") { clearFilters() }
            }
        } label: {
            Label(hasMetadataFilters ? "Filtered" : "Date & source", systemImage: "line.3.horizontal.decrease.circle")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
        }.menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Filter by date, source application or capture origin")
            .accessibilityIdentifier("workspace-extra-filters")
    }

    private var shelfToolbar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(shelfCapture.isBusy ? "Saving your items…" : "Drop items here to save them on the shelf.")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { exportShelf() } label: { Label("Handoff & export", systemImage: "arrow.down.to.line") }
                    .font(.system(size: 12)).fixedSize()
                    .disabled(items.isEmpty || exportReview != nil)
                    .accessibilityLabel("Review and export shown Shelf items")
                    .accessibilityIdentifier("workspace-export-shelf")
                    .buddyHelp("Review the \(items.count) shown Shelf items before copying or exporting")
            }.disabled(shelfCapture.isBusy)
        }.padding(workspaceStyle.usesRoundedSurfaces ? 8 : 12)
            .background {
                if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card).opacity(targeted ? 1 : 0.7) }
                else { RoundedRectangle(cornerRadius: 12).fill(accent.opacity(targeted ? 0.13 : 0.04)) }
            }
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : accent.opacity(targeted ? 0.7 : 0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            .padding(.horizontal, 16).padding(.bottom, 8)
            .onDrop(of: TaskAttachmentTypes.identifiers, isTargeted: $targeted) { shelfCapture.receive($0) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Collection shelf. Drop items here.")
    }

    private func itemList(showsInspector: Bool) -> some View {
        CaptionSelectionScope(state: state, captures: items,
            contextID: "workspace-" + workspace.mode.rawValue + "-" + (state.libraryProject ?? "all"),
            showsSelectionOverview: false) {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if workspace.mode == .shelf { shelfToolbar }
                    if items.isEmpty {
                        VStack(spacing: 8) {
                            EmptyMessage(symbol: workspace.mode.symbol, title: emptyTitle, message: emptyMessage)
                            if hasMetadataFilters || state.filter != .all {
                                Button("Clear filters") { clearFilters(); state.filter = .all }
                                    .font(.system(size: 12))
                            }
                        }.padding(.bottom, 14)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12, alignment: .top)], alignment: .leading, spacing: 10) {
                            ForEach(items) { capture in
                                WorkspaceItemCard(state: state, workspace: workspace, capture: capture,
                                                  showsInspector: showsInspector).id(capture.id)
                            }
                        }.padding(.horizontal, 16).padding(.bottom, 14)
                    }
                }.id("workspace-list-top")
            }.task(id: ScrollContext(project: state.libraryProject, mode: workspace.mode)) {
                // Restore only when navigating. Background copies must not pull
                // the user back to the selected card while they browse elsewhere.
                await Task.yield()
                guard !Task.isCancelled else { return }
                if let selected = workspace.selectedCaptureID, items.contains(where: { $0.id == selected }) {
                    proxy.scrollTo(selected, anchor: .center)
                } else {
                    proxy.scrollTo("workspace-list-top", anchor: .top)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyTitle: String {
        if hasMetadataFilters || state.filter != .all { return "No items match these filters" }
        switch workspace.mode {
        case .collection: return state.libraryProject == nil ? "Your work, easy to find" : "Give this project a home"
        case .clipboard: return workspace.snippetsOnly ? "Keep your best words handy" : "Ready for your next copy"
        case .shelf: return "Your shelf is empty"
        case .scratchpad: return ""
        }
    }
    private var emptyMessage: String {
        if hasMetadataFilters || state.filter != .all { return "Clear filters to see the rest of your saved work." }
        switch workspace.mode {
        case .collection: return "Capture a note, file or link, then choose its project. Projects are always optional."
        case .clipboard: return workspace.snippetsOnly ? "Choose Save as snippet on any text or link. Name it once, copy it whenever you need it."
                : "Paste text into DaBin, or enable Auto Capture to save future copies. Existing clipboard contents are never imported at startup."
        case .shelf: return "Click the pin on a saved card or drop a file here. Click a filled pin to remove the card from the shelf."
        case .scratchpad: return ""
        }
    }

    private func clearFilters() { workspace.dateFilter = .anytime; workspace.sourceApplication = nil; workspace.originFilter = .all }
    private func exportShelf() {
        let shown = items
        guard !shown.isEmpty else { return }
        exportReview = shown.map { HandoffExportCandidate(capture: $0, store: state.store) }
    }
}


@MainActor struct ProjectFolderButton: View {
    let state: AppState
    let project: String?

    var body: some View {
        BuddyIconButton(symbol: "folder", title: "Open folder") {
            state.showProjectFiles(for: project, unfiledOnly: state.workspace.explorerUnfiledOnly)
        }
        .accessibilityIdentifier("project-open-folder")
        .accessibilityHint(project.map { "Open the Finder folder for " + $0 } ??
            (state.workspace.explorerUnfiledOnly ? "Open the Unfiled folder in Finder" : "Open the DaBin archive in Finder"))
    }
}
