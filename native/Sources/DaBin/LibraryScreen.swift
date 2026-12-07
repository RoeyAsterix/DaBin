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
    @State private var reviewingRecap = false
    @State private var exportReview: [HandoffExportCandidate]?
    @State private var datePickerPresented = false
    @State private var showingAIChats = false
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = true
    @State private var recap: RecapSession?

    private struct RecapSession: Identifiable {
        let id = UUID()
        let project: String
        let sources: [LocalAssistanceSource]
    }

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
        workspace.sourceApplication != nil || workspace.hasDateFilter || workspace.originFilter != .all
    }

    var body: some View {
        VStack(spacing: 0) {
            if workspaceStyle.usesOrbitBehavior {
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
                if workspaceStyle.usesOrbitBehavior {
                    Button { state.openProjects() } label: {
                        Label("Back to Projects", systemImage: "chevron.left")
                            .daBinFont(12, weight: .semibold)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                    .disabled(state.isNavigationBlocked)
                    .accessibilityIdentifier("project-notes-back-to-projects")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                }
                if workspace.isNoteArchived(project: state.libraryProject) {
                    VStack(spacing: 12) {
                        EmptyMessage(symbol: "archivebox", title: "Notes archived", message: "Restore these notes to continue editing.")
                        Button("Open Archived cards") { state.presentArchivedCards() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { ScratchpadView(state: state, workspace: workspace) }
            } else if workspace.mode == .collection {
                if let project = state.libraryProject, !state.isTutorialPresented,
                   !workspace.isProjectArchived(project), state.projectPresentation[project]?.resumeBatch == nil || workspace.showsOrbitProjectBoard {
                    ProjectResumeStrip(state: state, project: project).id(project)
                }
                Group {
                    if workspaceStyle.usesOrbitBehavior && workspace.showsOrbitProjectBoard {
                        OrbitProjectBoard(state: state)
                    } else if let project = state.libraryProject {
                        ProjectWorkspaceView(state: state, project: project, showsSearchEntry: false).id(project)
                    } else {
                        ExplorerScreen(state: state, showsSearchEntry: false)
                    }
                }
                .overlay(alignment: .trailing) { if !showingAIChats { recapReader } }
            } else {
                // Shelf and clipboard share one membership snapshot across
                // their toolbar, cards, selection scope and inspector.
                let shown = items
                ProjectBrowserSplit { expanded in
                    itemList(shown, showsInspector: expanded)
                } inspector: { height in
                    if let selected = shown.first(where: { $0.id == workspace.selectedCaptureID }) {
                        ExplorerInspector(state: state, workspace: workspace, capture: selected, height: height, showsProjectDetails: true)
                    } else {
                        ProjectPreviewPlaceholder()
                    }
                }
            }
        }
        .onChange(of: state.libraryProject) { _, _ in recap = nil }
        .onChange(of: workspace.mode) { _, _ in recap = nil }
        .onChange(of: workspace.selectedCaptureID) { _, _ in recap = nil }
        .onChange(of: workspace.snapshot.archivedProjects) { _, _ in
            if let project = recap?.project, workspace.isProjectArchived(project) { recap = nil }
        }
        .onChange(of: assistanceEnabled) { _, enabled in if !enabled { recap = nil } }
        .environment(\.openAIProjectChats, { recap = nil; showingAIChats = true })
        .disabled(showingAIChats)
        .allowsHitTesting(!showingAIChats)
        .accessibilityHidden(showingAIChats)
        .overlay {
            if showingAIChats {
                AIProjectChatsView(state: state, project: state.libraryProject,
                    close: { showingAIChats = false })
                    .id(state.libraryProject)
                    .background(Palette.background)
                    .disabled(recap != nil)
                    .allowsHitTesting(recap == nil)
                    .accessibilityHidden(recap != nil)
                    .overlay(alignment: .trailing) { recapReader }
            }
        }
        .environment(\.projectRecapCommand, recapCommand)
        .sheet(isPresented: Binding(get: { exportReview != nil }, set: { if !$0 { exportReview = nil } })) {
            if let exportReview {
                HandoffExportReview(state: state, title: reviewingRecap ? "Project handoff" : "Shelf handoff",
                    scope: reviewingRecap ? "Project recap sources" : "Shown Shelf items · current filters applied", candidates: exportReview,
                    close: { self.exportReview = nil })
            }
        }
    }

    private var recapCommand: ProjectRecapCommand? {
        guard assistanceEnabled, !state.isTutorialPresented, let project = state.libraryProject,
              !workspace.isProjectArchived(project) else { return nil }
        return ProjectRecapCommand(open: {
            guard state.libraryProject == project, !state.isNavigationBlocked else { return }
            recap = RecapSession(project: project, sources: ProjectAssistanceContext.sources(in: state, project: project))
        }, isPresented: recap?.project == project, isDisabled: state.isNavigationBlocked)
    }

    @ViewBuilder private var recapReader: some View {
        if assistanceEnabled, let session = recap, session.project == state.libraryProject,
           !workspace.isProjectArchived(session.project) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    if ProjectBrowserLayout.showsInspector(at: geometry.size.width) { Divider() }
                    ProjectAssistanceReader(state: state, project: session.project, sources: session.sources,
                        close: { recap = nil },
                        reviewHandoff: { items in
                            recap = nil
                            reviewingRecap = true
                            exportReview = items.map { HandoffExportCandidate(capture: $0, store: state.store) }
                        })
                        .id(session.id)
                }
                .frame(width: ProjectBrowserLayout.readerWidth(at: geometry.size.width))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 4) {
            modeStrip
            if workspace.mode != .scratchpad {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        CaptureFilterStrip(selection: $state.filter, spacing: 2)
                        projectToolbarActions
                    }
                    HStack(spacing: 4) {
                        typeFilterMenu
                        projectToolbarActions
                    }
                }
            }
        }.padding(.horizontal, 12).padding(.vertical, 3)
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
            typeFilterMenu
            projectToolbarActions
        }
        .padding(.horizontal, 12).padding(.vertical, 2)
    }

    private var typeFilterMenu: some View {
        DaBinMenu(.filters) {
            ForEach(CaptureFilter.allCases) { filter in
                DaBinMenuAction(filter.title, systemImage: state.filter == filter ? "checkmark" : filter.buddySymbol) {
                    state.filter = filter
                }
            }
        } label: { Label(state.filter == .all ? "All types" : state.filter.title, systemImage: "line.3.horizontal.decrease") }
            .daBinActionMenuStyle(compact: true, selected: state.filter != .all, toolbar: true)
            .accessibilityLabel("Filter project cards by type").accessibilityValue(state.filter.title)
            .accessibilityIdentifier("workspace-type-filter")
    }

    @ViewBuilder private var projectToolbarActions: some View {
        filtersMenu.labelStyle(.iconOnly).menuIndicator(.hidden)
            .daBinActionMenuStyle(iconOnly: true, compact: true, selected: hasMetadataFilters, toolbar: true)
            .buddyHelp("Filter by date, source or capture origin")
        if workspace.mode == .clipboard {
            Button { workspace.snippetsOnly.toggle() } label: {
                Image(systemName: workspace.snippetsOnly ? "text.badge.star" : "clock.arrow.circlepath")
            }
                .buttonStyle(DaBinActionButtonStyle(selected: workspace.snippetsOnly, iconOnly: true, compact: true, toolbar: true))
                .accessibilityLabel(workspace.snippetsOnly ? "Show recent clipboard items" : "Show named snippets")
                .buddyHelp(workspace.snippetsOnly ? "Show recent clipboard items" : "Show named snippets")
                .accessibilityIdentifier("workspace-snippets-toggle")
        }
        Spacer(minLength: 0)
        ProjectConversationControls(allowsRecap: workspace.mode == .collection)
        ProjectFolderButton(state: state, project: state.libraryProject, toolbar: true)
    }

    private var filtersMenu: some View {
        DaBinMenu(.filters) {
            DaBinMenuAction { datePickerPresented = true } label: {
                Label("Date: \(workspace.dateFilterTitle)", systemImage: "calendar")
            }.accessibilityIdentifier("workspace-date-filter")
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
        }.menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Filter by date, source application or capture origin")
            .accessibilityIdentifier("workspace-extra-filters")
            .daBinPopover(isPresented: $datePickerPresented, arrowEdge: .bottom) {
                WorkspaceCalendarPicker(selection: workspace.selectedDateRange, dateFilter: workspace.dateFilter,
                    activityDays: Set(state.activeCaptures.map(\.captureDay)),
                    onSelect: { workspace.selectDates($0) },
                    onClear: { workspace.dateFilter = .anytime },
                    onPreset: { workspace.dateFilter = $0 },
                    dismiss: { datePickerPresented = false })
                    .environment(\.daBinAccent, accent)
                    .accessibilityLabel("Saved date")
                    .hoverTooltips()
            }
    }

    private func shelfToolbar(itemCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(shelfCapture.isBusy ? "Saving your items…" : "Drop items here to save them on the shelf.")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { exportShelf() } label: { Label("Handoff & export", systemImage: "arrow.down.to.line") }
                    .font(.system(size: 12)).fixedSize()
                    .disabled(itemCount == 0 || exportReview != nil)
                    .accessibilityLabel("Review and export shown Shelf items")
                    .accessibilityIdentifier("workspace-export-shelf")
                    .buddyHelp("Review the \(itemCount) shown Shelf items before copying or exporting")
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

    private func itemList(_ shown: [Capture], showsInspector: Bool) -> some View {
        CaptionSelectionScope(state: state, captures: shown,
            contextID: "workspace-" + workspace.mode.rawValue + "-" + (state.libraryProject ?? "all"),
            showsSelectionOverview: false) {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if workspace.mode == .shelf { shelfToolbar(itemCount: shown.count) }
                    if shown.isEmpty {
                        VStack(spacing: 8) {
                            EmptyMessage(symbol: workspace.mode.symbol, title: emptyTitle, message: emptyMessage)
                            if hasMetadataFilters || state.filter != .all {
                                Button("Clear filters") { clearFilters(); state.filter = .all }
                                    .font(.system(size: 12))
                            }
                        }.padding(.bottom, 14)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12, alignment: .top)], alignment: .leading, spacing: 10) {
                            ForEach(shown) { capture in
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
                if let selected = workspace.selectedCaptureID, self.items.contains(where: { $0.id == selected }) {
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
        reviewingRecap = false
        exportReview = shown.map { HandoffExportCandidate(capture: $0, store: state.store) }
    }
}


@MainActor struct ProjectFolderButton: View {
    let state: AppState
    let project: String?
    var toolbar = false

    var body: some View {
        Button {
            state.showProjectFiles(for: project, unfiledOnly: state.workspace.explorerUnfiledOnly)
        } label: {
            Image(systemName: "folder")
        }
        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: toolbar))
        .accessibilityLabel("Open folder")
        .buddyHelp("Open folder")
        .accessibilityIdentifier("project-open-folder")
        .accessibilityHint(project.map { "Open the Finder folder for " + $0 } ??
            (state.workspace.explorerUnfiledOnly ? "Open the Unfiled folder in Finder" : "Open the DaBin archive in Finder"))
    }
}
