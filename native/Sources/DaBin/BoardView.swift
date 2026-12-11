import SwiftUI

@MainActor
struct BoardView: View {
    static let searchPlaceholder = "Search DaBin"
    // AppKit menus derive their accessible image label from NSImage itself.
    // SwiftUI's accessibilityLabel does not replace an SF Symbol's native name.
    private static let exportManagementImage: NSImage = {
        let image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Handoff and manage") ?? NSImage()
        image.accessibilityDescription = "Handoff and manage"
        image.isTemplate = true
        return image
    }()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @ObservedObject var state: AppState
    @StateObject private var theme: ThemeSettings
    @StateObject private var dayExportController: DayExportActionController
    @StateObject private var tooltipController: TimelineTooltipController
    @StateObject private var tutorial: DaBinTutorialController
    @State private var showCalendar = false
    @State private var minimizingRecordingID: UUID?
    @State private var showingHandoff = false
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = false
    @State private var showsTaskActionPicker = false
    @State private var wideTaskHeader = false
    @State private var lastOrbitCaptionRoute: BoardRoute = .daily
    @FocusState private var searchFocused: Bool
    @State private var searchClearFocusReturn: SearchClearFocusReturn?
    @Namespace private var primaryTabBubble

    private struct SearchClearFocusReturn {
        let route: BoardRoute
        let navigationRevision: UInt
        let windowNumber: Int?
    }

    init(state: AppState, theme: ThemeSettings? = nil,
         dayExportController: DayExportActionController? = nil,
         tooltipController: TimelineTooltipController? = nil,
         tutorial: DaBinTutorialController? = nil) {
        self.state = state
        _tutorial = StateObject(wrappedValue: tutorial ?? DaBinTutorialController())
        _theme = StateObject(wrappedValue: theme ?? ThemeSettings())
        _dayExportController = StateObject(wrappedValue: dayExportController ?? .live())
        _tooltipController = StateObject(wrappedValue: tooltipController ?? TimelineTooltipController())
    }

    // Wait for AppKit to detach the sheet before collapsing its parent window.
    private func finishMinimizingRecording() {
        defer { minimizingRecordingID = nil }
        guard let id = minimizingRecordingID, state.voiceRecording.currentSessionID == id,
              !state.showingVoiceRecording, state.voiceRecording.showsRecorder else { return }
        state.onMinimizeRecording?()
    }

    private var accent: Color { theme.accent }
    private var devin: Bool { theme.workspaceStyle == .devin }
    private var searchPrompt: String { Self.searchPlaceholder }
    static func isWorkspaceSearchPrompt(_ value: String?) -> Bool {
        value == searchPlaceholder
    }
    private var bubble: Bool { theme.workspaceStyle.usesRoundedSurfaces }
    private var orbit: Bool { theme.workspaceStyle.usesOrbitBehavior }
    private let orbitToolbarInset: CGFloat = 8
    private var windowContour: BoardWindowContour { BoardWindowContour(bubble: bubble) }
    private var solidFrame: Bool { reduceTransparency || colorSchemeContrast == .increased }
    private var isTimeline: Bool { state.route == .daily || state.route == .weekly }
    private var isPrimary: Bool { isTimeline || state.route == .inbox || state.route == .library || state.route == .reminders }

    private var walkthroughExample: WalkthroughExample? {
        guard tutorial.isPresented else { return nil }
        switch tutorial.step {
        case .findApproved, .capture, .dragOut, .captureActions, .search, .filter:
            return WalkthroughExample(step: tutorial.step, beat: tutorial.displayBeat)
        default:
            return nil
        }
    }

    var body: some View {
        let example = walkthroughExample
        VStack(spacing: 0) {
            header(searchExample: [.findApproved, .search, .filter].contains(tutorial.step) ? example : nil)
                .daBinHeaderMenuHost()
            workspaceContent(example: example)
            BoardCaptureStatus(state: state, service: state.autoCapture, settings: state.autoCapture.settings,
                               exampleDestination: walkthroughProjectTitle == "All projects" ? "Unfiled" : walkthroughProjectTitle) {
                tutorial.start(in: state, style: theme.workspaceStyle)
            }
        }
        .modifier(AIWorkConversationPresentation(state: state))
        .sheet(isPresented: $showsTaskActionPicker) {
            TaskActionSourcePicker(state: state, scope: .init(project: state.libraryProject,
                                                               unfiledOnly: state.workspace.explorerUnfiledOnly))
        }
        .sheet(isPresented: $showingHandoff) {
            HandoffExportReview(state: state, title: "Handoff", scope: "Choose files for this handoff", candidates: [],
                                close: { showingHandoff = false })
        }
        .foregroundStyle(Palette.foreground).tint(accent).environment(\.daBinAccent, accent)
            .environment(\.daBinSearchHighlightHex, theme.searchHighlightHex)
        .environment(\.daBinTooltipsEnabled, theme.showTooltips)
        .environment(\.timelineTooltipController, tooltipController)
        .environment(\.hoverTooltipActiveID, tooltipController.visible?.id)
        .environment(\.daBinTutorialTargets, tutorial.isPresented ? Set(tutorial.step.targetCandidates + [.demonstrationDestination]) : [])
        .background(WorkspaceInputRegion())
        .background { boardBackdrop }
        .daBinMenuAppearance(theme)
        .preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
        .clipShape(windowContour)
        .overlay {
            if devin { windowContour.strokeBorder(Palette.line, lineWidth: 1).allowsHitTesting(false) }
            else if bubble { BubbleWindowRim(accent: accent, solid: solidFrame) }
            else { BoardWindowChrome.shape.strokeBorder(Palette.line, lineWidth: 1).allowsHitTesting(false) }
        }
        .overlayPreferenceValue(HoverTooltipAnchorKey.self) { anchors in
            HoverTooltipOverlay(controller: tooltipController, anchors: anchors, isEnabled: theme.showTooltips)
        }
        .overlay {
            if state.isDailyDropTargeted && (state.route == .daily || state.route == .inbox || state.route == .reminders
                || (state.route == .detail && state.selectedCapture?.isTask == true)) {
                windowContour.fill(accent.opacity(0.06))
                    .overlay(windowContour.strokeBorder(accent, lineWidth: 2))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .overlayPreferenceValue(DaBinTutorialAnchorKey.self) { anchors in
            if tutorial.isPresented {
                DaBinTutorialOverlay(tutorial: tutorial, state: state, anchors: anchors, reduceMotion: reduceMotion)
                    .environment(\.daBinTooltipsEnabled, theme.showTooltips)
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .sheet(isPresented: $state.showingVoiceRecording, onDismiss: finishMinimizingRecording) {
            VoiceRecordingPanel(state: state) {
                minimizingRecordingID = state.voiceRecording.currentSessionID
                state.showingVoiceRecording = false
            }.environment(\.daBinAccent, accent)
                .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
        }
        .sheet(isPresented: $state.showingArchivedCards) {
            ArchivedCardsView(state: state).environment(\.daBinAccent, accent)
        }
        .alert(state.pendingCardManagement?.title ?? "Manage selected items?", isPresented: Binding(
            get: { state.pendingCardManagement != nil },
            // The chosen action consumes the frozen request. Dismissal writes
            // can occur before SwiftUI dispatches that button's action.
            set: { _ in }
        ), presenting: state.pendingCardManagement) { request in
            Button("Cancel", role: .cancel) { state.pendingCardManagement = nil }
            Button(request.confirmTitle, role: request.action == .trash ? .destructive : nil) {
                state.confirmCardManagement()
            }
        } message: { request in Text(request.message) }
        .alert("Move this capture to Recently Deleted?", isPresented: Binding(
            get: { state.pendingRemoval != nil }, set: { if !$0 { state.pendingRemoval = nil } }
        ), presenting: state.pendingRemoval) { capture in
            Button("Cancel", role: .cancel) { state.pendingRemoval = nil }
            Button("Move to Recently Deleted", role: .destructive) {
                state.pendingRemoval = nil
                Task { await state.removeCapture(capture) }
            }
        } message: { capture in
            if state.removalDiscardsEdits(capture) {
                Text("Unsaved edits on this card or its attachments will be discarded. You can restore the saved content from Recently Deleted. Files at their original locations are kept.")
            } else {
                Text("You can restore it from Recently Deleted. Files at their original locations are kept.")
            }
        }
        .alert("Delete these notes?", isPresented: Binding(
            get: { state.pendingScratchpadRemoval != nil },
            set: { if !$0 { state.pendingScratchpadRemoval = nil } }
        ), presenting: state.pendingScratchpadRemoval) { _ in
            Button("Cancel", role: .cancel) { state.pendingScratchpadRemoval = nil }
            Button("Delete notes", role: .destructive) { state.confirmScratchpadRemoval() }
        } message: { _ in
            Text("The notes move to Recently Deleted, where you can restore them. Saved copies and other project items are kept.")
        }
        .onExitCommand {
            searchClearFocusReturn = nil
            if tutorial.isPresented { tutorial.finish(in: state) }
            else if state.handleProjectManagementBack() { return }
            else if state.handleAIWorkThreadBack() { return }
            else if searchFocused { searchFocused = false }
            else { state.onDismiss?() }
        }
        .onChange(of: state.aiWorkThreadCaptureID) { _, id in
            if id != nil { searchClearFocusReturn = nil; searchFocused = false; tooltipController.dismiss() }
        }
        .onChange(of: state.route) { _, route in
            let clearReturn = searchClearFocusReturn
            searchClearFocusReturn = nil
            let keepsSearchFocus = clearReturn.map { canRetainSearchFocus($0, arrivingAt: route) } ?? false
            if [.daily, .weekly, .inbox].contains(route) { lastOrbitCaptionRoute = route }
            tooltipController.dismiss()
            guard tutorial.isPresented else {
                searchFocused = route == .search || keepsSearchFocus
                return
            }
            searchFocused = false
            if route != tutorial.step.destination {
                Task { @MainActor in
                    guard tutorial.isPresented, state.route != tutorial.step.destination else { return }
                    tutorial.restoreCurrentStep(in: state)
                }
            }
        }
        .onChange(of: theme.showTooltips, initial: true) { _, enabled in tooltipController.setEnabled(enabled) }
        .onChange(of: state.showingProjectManagement) { _, presented in
            tooltipController.dismiss()
            if presented { searchClearFocusReturn = nil; searchFocused = false }
        }
        .onChange(of: tutorial.isPresented) { _, presented in
            if presented { searchClearFocusReturn = nil }
        }
        .onAppear { [weak state, weak tutorial] in
            tooltipController.setPresentationActive(true)
            state?.onTutorialEscape = { [weak state, weak tutorial] in
                guard let state, let tutorial, tutorial.isPresented else { return false }
                tutorial.finish(in: state)
                return true
            }
            if let state, let tutorial, state.isBoardVisible, state.consumeFirstJobIntro?() == true {
                tutorial.start(in: state, style: theme.workspaceStyle)
            }
        }
        .onChange(of: state.isBoardVisible) { _, visible in
            if !visible { searchClearFocusReturn = nil }
            tooltipController.setPresentationActive(visible)
            if !visible && tutorial.isPresented { tutorial.finish(in: state) }
            if visible && state.consumeFirstJobIntro?() == true {
                tutorial.start(in: state, style: theme.workspaceStyle)
            }
        }
        .onDisappear {
            searchClearFocusReturn = nil
            tooltipController.setPresentationActive(false)
            if tutorial.isPresented { tutorial.finish(in: state) }
            state.onTutorialEscape = nil
        }
        .onChange(of: dayExportController.feedbackRevision) { _, _ in
            guard let feedback = dayExportController.visibleFeedback else { return }
            if case .failed = feedback { state.reportFailure(feedback.message) }
            else { state.status = AppStatusMessage(text: feedback.message, severity: .success) }
        }
        .onChange(of: state.notifications.revision) { _, _ in
            if let message = state.notificationMessage { AccessibilityAnnouncement.post(message.text) }
        }
        .background {
            Group {
                Button("Search captures") {
                    guard !tutorial.isPresented else { return }
                    state.performSearchCommand()
                    searchFocused = true
                }
                    .disabled(state.showingProjectManagement)
                    .keyboardShortcut("k", modifiers: .command)
                Button("Open Tasks") { state.showReminders() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }.frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .daBinBubbleMenuHost()
        .coordinateSpace(.named(BubbleMenuCoordinateSpace.board))
        .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
        .daBinTextSize(theme.textSize)
    }

    @ViewBuilder private var boardBackdrop: some View {
        let opacity = ThemeSettings.effectiveBoardOpacity(preferred: theme.boardOpacity, reduceTransparency: solidFrame)
        if devin {
            Palette.background.opacity(opacity)
        } else if bubble && !solidFrame {
            LinearGradient(colors: [Palette.bubbleBackdropHighlight, Palette.bubbleBackdrop],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(opacity)
                .allowsHitTesting(false)
        } else {
            (bubble ? Palette.bubbleBackdrop : Palette.background).opacity(opacity)
        }
    }

    /// Keep the originating editors mounted while the manager owns the content
    /// area. Closing it restores the same draft, scroll views and route history.
    private func workspaceContent(example: WalkthroughExample?) -> some View {
        let managerVisible = state.showingProjectManagement && !tutorial.isPresented
        let detail = state.route == .detail
        let animateDetail = bubble && !reduceMotion
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                routeControls
                if let message = state.notificationMessage { statusBanner(message) }
                if state.canUndoRemoval { undoBanner }
                if let error = state.draftPersistenceError {
                    Text(error).daBinFont(11).foregroundStyle(Palette.task).padding(8)
                }
                ZStack {
                    routeContent(example: example)
                        .workspaceZoomEnvironment(state.workspaceZoom, enabled: state.route != .settings)
                        .id(detail)
                        .transition(animateDetail
                            ? .asymmetric(insertion: AnyTransition(CardDetailEntrance()), removal: .identity)
                            : .identity)
                }
                .animation(animateDetail ? .easeOut(duration: 0.14) : nil, value: detail)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .daBinTutorialAnchor(.routeBody)
            }
            .opacity(managerVisible ? 0 : 1)
            .disabled(managerVisible)
            .allowsHitTesting(!managerVisible && !tutorial.isPresented)
            .accessibilityHidden(managerVisible)
            if state.showingProjectManagement {
                ProjectManagementView(state: state)
                    .workspaceZoomEnvironment(state.workspaceZoom, enabled: false)
                    .opacity(managerVisible ? 1 : 0)
                    .disabled(!managerVisible)
                    .allowsHitTesting(managerVisible)
                    .accessibilityHidden(!managerVisible)
            }
        }.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    @ViewBuilder private func routeContent(example: WalkthroughExample?) -> some View {
        switch state.route {
        case _ where tutorial.isPresented && tutorial.step.isFirstJob:
            WalkthroughApprovedJobView(step: tutorial.step, beat: tutorial.displayBeat)
        case .inbox: InboxScreen(state: state, example: example, tourStep: tutorial.isPresented ? tutorial.step : nil, tourBeat: tutorial.displayBeat)
        case .daily where tutorial.isPresented && tutorial.step == .day,
             .weekly where tutorial.isPresented && tutorial.step == .week,
             .reminders where tutorial.isPresented && (tutorial.step == .today || tutorial.step == .voice),
             .library where tutorial.isPresented && (tutorial.step == .projects || tutorial.step == .createProject):
            WalkthroughSampleWorkspace(step: tutorial.step, beat: tutorial.displayBeat)
        case .daily: DailyScreen(state: state)
        case .weekly: WeeklyScreen(state: state)
        case .library: LibraryScreen(state: state)
        case .search: SearchScreen(state: state, example: example)
        case .searchNote: ScratchpadView(state: state, workspace: state.workspace, noteContext: state.selectedSearchNote)
        case .newTask: NewTaskScreen(state: state, draft: state.newTaskDraft)
        case .newNote: NewNoteScreen(state: state)
        case .detail:
            if let capture = state.selectedCapture, let draft = state.selectedDraft {
                DetailScreen(state: state, capture: capture, draft: draft).id(capture.id)
            } else {
                EmptyMessage(symbol: "tray", title: "Capture unavailable", message: "Open Projects to browse your saved captures.")
            }
        case .reminders: TodayPlanningScreen(state: state)
        case .settings:
            SettingsScreen(state: state, theme: theme, runTutorial: { tutorial.start(in: state, style: theme.workspaceStyle) },
                dayExportController: dayExportController, exportDay: Self.exportDay(for: state),
                exportContextIsWeekly: state.settingsReturnRoute == .weekly,
                exportContextAllowsTimelineActions: state.settingsReturnRoute != .library,
                tutorialTarget: tutorial.isPresented ? tutorial.step.targetCandidates.first : nil,
                tutorialBeat: tutorial.displayBeat)
        case .trash: TrashScreen(state: state)
        }
    }

    private func header(searchExample: WalkthroughExample?) -> some View {
        VStack(spacing: orbit ? 2 : 4) {
            headerToolbar
            // Keep this editor at the same structural position as its route changes.
            if orbit {
                OrbitQueryRow(minimumSearchWidth: minimumOrbitSearchWidth) {
                    projectPicker
                    searchField(exampleQuery: searchExample?.query)
                }
                OrbitSectionTabs(selected: orbitTab, activate: selectOrbitTab) {
                    if orbitTab == .tasks && assistanceEnabled && wideTaskHeader && !tutorial.isPresented {
                        TaskActionEntryButton { showsTaskActionPicker = true }
                    }
                    orbitViewMenu
                }
                .onGeometryChange(for: Bool.self) { $0.size.width >= 560 } action: { wideTaskHeader = $0 }
                .disabled(state.isNavigationBlocked)
            } else {
                HStack(spacing: 6) {
                    historyControls
                    searchField(exampleQuery: searchExample?.query)
                    settingsButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                classicTabs
            }
        }
        .padding(.horizontal, orbit ? orbitToolbarInset : 12).padding(.vertical, orbit ? 3 : 6)
        .fixedSize(horizontal: false, vertical: true)
        .background(devin ? Palette.surface : bubble ? Color.clear : Palette.surface)
        .overlay(alignment: .bottom) {
            if orbit || !bubble { Rectangle().fill(Palette.line).frame(height: 1) }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("board-header")
    }

    private var classicTabs: some View {
            HStack(spacing: bubble ? 2 : 4) {
                navigationButton("Projects", symbol: "folder", selected: state.primaryBoardRoute == .library,
                                 identifier: "primary-workspace") { state.openProjects() }
                navigationButton("Tasks", symbol: "sun.max", selected: state.primaryBoardRoute == .reminders,
                                 identifier: "primary-today") { state.showReminders() }
                navigationButton("Captions", symbol: "tray", selected: state.primaryBoardRoute == .inbox,
                                 identifier: "primary-inbox") { state.openInbox() }
            }
            .padding(bubble ? 3 : 0)
            .frame(maxWidth: .infinity)
            .background {
                if bubble { Capsule().fill(Palette.bubbleEdge.opacity(0.42)) }
            }
            .animation(bubble && !reduceMotion ? DaBinBubbleMotion.settle : nil, value: state.primaryBoardRoute)
            .accessibilityElement(children: .contain).accessibilityLabel("Main views")
                .daBinTutorialAnchor(.mainViews)
    }

    private var projectPicker: some View {
        ExplorerProjectPicker(state: state, workspace: state.workspace, compact: true,
                              usesSearchScope: state.usesSearchProjectContext,
                              presentationTitle: walkthroughProjectTitle)
    }

    private var orbitTab: OrbitWorkspaceTab {
        if state.route == .search, state.orbitSearchDestination == .library { return .projects }
        let route = state.route == .search ? (state.orbitSearchDestination ?? state.primaryBoardRoute) : state.primaryBoardRoute
        if route == .reminders { return .tasks }
        if route == .library, state.workspace.mode != .clipboard && state.workspace.mode != .shelf { return .projects }
        return .captions
    }

    private func selectOrbitTab(_ tab: OrbitWorkspaceTab) {
        guard !state.isNavigationBlocked, !tutorial.isPresented else { return }
        switch tab {
        case .projects: state.selectOrbitDestination(.library)
        case .tasks: state.selectOrbitDestination(.reminders)
        case .captions: state.selectOrbitDestination(lastOrbitCaptionRoute)
        }
    }

    private var orbitViewTitle: String {
        switch orbitTab {
        case .projects:
            if state.route == .search && state.orbitSearchDestination == .library { return "Board" }
            if state.workspace.mode == .scratchpad { return "Notes" }
            return state.workspace.showsOrbitProjectBoard ? "Board" : "Contents"
        case .tasks:
            return state.todayPlanningScope == "later" ? "Upcoming" : state.todayPlanningScope == "done" ? "Completed" : "Today"
        case .captions:
            if state.primaryBoardRoute == .library && state.orbitSearchDestination == nil { return state.workspace.mode.title }
            let route = state.isInboxRoute ? state.route : (state.orbitSearchDestination ?? lastOrbitCaptionRoute)
            return route == .weekly ? "Week" : route == .inbox ? "All" : "Day"
        }
    }

    private var orbitViewMenu: some View {
        DaBinMenu(.views) {
            switch orbitTab {
            case .captions:
                orbitModeAction("Day", "calendar", "timeline-mode-daily") { openOrbitView(.daily) }
                orbitModeAction("Week", "calendar.day.timeline.left", "timeline-mode-weekly") { openOrbitView(.weekly) }
                orbitModeAction("All captures", "tray", "timeline-mode-all", selectedTitle: "All") { openOrbitView(.inbox) }
                Divider()
                orbitModeAction("Clipboard", "doc.on.clipboard", "workspace-mode-clipboard") { openOrbitView(.library, mode: .clipboard) }
                orbitModeAction("Shelf", "pin", "workspace-mode-shelf") { openOrbitView(.library, mode: .shelf) }
            case .projects:
                orbitModeAction("Board", "rectangle.3.group", "orbit-mode-board") { openOrbitView(.library, mode: .collection, board: true) }
                orbitModeAction("Contents", "folder", "workspace-mode-collection") { openOrbitView(.library, mode: .collection, board: false) }
                orbitModeAction("Notes", "note.text", "workspace-mode-scratchpad") { openOrbitView(.library, mode: .scratchpad) }
                Divider()
                DaBinMenuAction("Manage projects…", systemImage: "folder.badge.gearshape") { state.presentProjectManagement() }
            case .tasks:
                orbitModeAction("Today", "sun.max", "today-scope-today") { openOrbitTaskScope("today") }
                orbitModeAction("Upcoming", "calendar", "today-scope-later") { openOrbitTaskScope("later") }
                orbitModeAction("Completed", "checkmark.circle", "today-scope-done") { openOrbitTaskScope("done") }
                if assistanceEnabled && !wideTaskHeader && !tutorial.isPresented {
                    Divider()
                    DaBinMenuAction("Find actions", systemImage: "sparkles") { showsTaskActionPicker = true }
                        .accessibilityIdentifier("task-find-actions")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(orbitViewTitle).daBinFont(11, weight: .medium).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Palette.muted)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("\(orbitTab.title) view, \(orbitViewTitle)")
        .daBinActionMenuStyle(compact: true, toolbar: true)
        .accessibilityIdentifier("orbit-view-menu")
        .daBinTutorialAnchor(.todayControls, when: orbitTab == .tasks)
        .daBinTutorialAnchor(.projectModes, when: orbitTab == .projects)
        .daBinTutorialAnchor(.timelineModes, when: orbitTab == .captions)
    }

    private func orbitModeAction(_ title: String, _ symbol: String, _ identifier: String,
                                 selectedTitle: String? = nil, action: @escaping () -> Void) -> some View {
        let selected = (selectedTitle ?? title) == orbitViewTitle
        return DaBinMenuAction(title, systemImage: selected ? "checkmark" : symbol, action: action)
            .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier(identifier)
    }

    private func openOrbitView(_ route: BoardRoute, mode: WorkspaceMode? = nil, board: Bool? = nil) {
        guard !state.isNavigationBlocked, !tutorial.isPresented else { return }
        if state.route == .search && !state.query.isEmpty { state.updateOrbitSearch("") }
        state.beginNavigation()
        defer { state.endNavigation() }
        if let mode { state.navigateWorkspaceMode(mode) }
        if let board { state.workspace.showsOrbitProjectBoard = board }
        if route == .weekly && state.route != .weekly { state.openWeekly() }
        else { state.navigate(to: route) }
    }

    private func openOrbitTaskScope(_ scope: String) {
        openOrbitView(.reminders)
        state.todayPlanningScope = scope
    }

    /// Route-specific controls live below the stable toolbar, search and tabs.
    /// They may wrap at narrow widths without moving any global control.
    @ViewBuilder private var routeControls: some View {
        if orbit && (state.isInboxRoute || state.route == .search) {
            orbitCaptionControls
        } else if state.isInboxRoute {
            timelineControls.padding(.horizontal, 12).padding(.vertical, 6)
        } else if state.route == .search {
            HStack {
                Spacer(minLength: 0)
                SearchFiltersControl(state: state).daBinTutorialAnchor(.searchFilters)
            }.padding(.horizontal, 12).padding(.vertical, 2)
        } else if !isPrimary && state.route != .settings {
            Text(routeTitle).daBinFont(14, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    private var orbitCaptionControls: some View {
        let searching = state.route == .search
        let ai = searching ? state.searchAIWorkFilter : state.timelineAIWorkFilter
        return OrbitCaptionToolbarLayout(spacing: 3) {
            if isTimeline { timelineDateControls.fixedSize(horizontal: true, vertical: false) }
            HStack(spacing: 3) {
                OrbitCaptureFilters(selection: Binding(get: { searching ? state.filter : state.captionFilter },
                                                        set: { state.filter = $0 }), aiActive: ai.isActive) {
                    if searching { state.searchAIWorkFilter = ai.isActive ? AIWorkFilter() : AIWorkFilter(onlyAIWork: true) }
                    else { state.timelineAIWorkFilter = ai.isActive ? AIWorkFilter() : AIWorkFilter(onlyAIWork: true) }
                }
                if searching {
                    SearchFiltersControl(state: state, iconOnly: true).daBinTutorialAnchor(.searchFilters)
                } else {
                    TimelineAIWorkFilterButton(state: state, accent: accent,
                                               darkModeEnabled: theme.darkModeEnabled, showsIconOnly: true)
                }
            }
        }
        .padding(.horizontal, orbitToolbarInset).padding(.vertical, 2)
        .accessibilityElement(children: .contain).accessibilityIdentifier("captions-toolbar")
    }

    /// Orbit's controls already include their touch targets. The free drag area
    /// yields first at compact widths, and the logo always remains draggable.
    private var headerToolbar: some View {
        HStack(spacing: orbit ? 0 : (bubble ? 1 : 3)) {
            logoButton
            if orbit {
                historyControls
                windowDragHandle().frame(minWidth: 0, maxWidth: .infinity).frame(height: 28)
            }
            RecordingHeaderButton(state: state).daBinTutorialAnchor(.recordControl)
                .disabled(state.showingProjectManagement).fixedSize()
            if !orbit {
                projectPicker.frame(minWidth: 80, idealWidth: 180, maxWidth: 300, alignment: .leading)
                    .layoutPriority(1)
                windowDragHandle().frame(minWidth: 12, maxWidth: .infinity).frame(height: 28).layoutPriority(-1)
            }
            newTaskButton.daBinTutorialAnchor(.createMenu)
            if orbit { settingsButton }
            exportManagementMenu
            BuddyIconButton(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand or restore window",
                            tooltipID: "window-expand-tooltip") {
                state.onToggleExpandedWindow?()
            }.accessibilityIdentifier("window-expand").fixedSize()
                .background { if bubble { BubbleMenuResizeButton().accessibilityHidden(true) } }
                .daBinTutorialAnchor(.expandWindow)
            SmallIcon(symbol: "xmark", label: "Hide DaBin", size: 28) { state.onDismiss?() }
                .accessibilityIdentifier("window-close").fixedSize()
        }.frame(height: orbit ? 30 : 36)
    }

    private var settingsButton: some View {
        BuddyIconButton(symbol: "gearshape", title: "Settings", tooltipID: "board-settings-tooltip") { state.showSettings() }
            .background(!bubble && state.route == .settings ? accent.opacity(0.10) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .accessibilityAddTraits(state.route == .settings ? [.isSelected] : [])
            .accessibilityIdentifier("board-settings").disabled(state.isNavigationBlocked)
            .fixedSize()
            .daBinTutorialAnchor(.settingsButton)
    }

    private func windowDragHandle(onClick: (() -> Void)? = nil) -> some View {
        WindowDragHandle(onClick: onClick, onDragStarted: { state.onBoardDragStarted?($0) },
                         onDragEnded: { state.onBoardDragEnded?($0) })
            .accessibilityHidden(true)
    }

    private var walkthroughProjectTitle: String? {
        guard tutorial.isPresented else { return nil }
        if tutorial.step == .createProject && tutorial.displayBeat != .result { return "All projects" }
        return WalkthroughExample.projectName
    }

    private var logoButton: some View {
        Button { state.openInbox() } label: {
            DaBinLogo(variant: .compact).accessibilityHidden(true)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: orbit ? nil : 68, minHeight: 32, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(state.isNavigationBlocked)
            .overlay {
                // The button retains keyboard and accessibility activation.
                // Its pointer surface distinguishes a title click from a drag.
                windowDragHandle {
                    if !state.isNavigationBlocked { state.openInbox() }
                }
            }
            .accessibilityLabel("Go to Captions").accessibilityIdentifier("board-logo")
            .buddyHelp("Click for Captions or drag to move DaBin", id: "board-logo-tooltip")
    }

    private var historyControls: some View {
        HStack(spacing: 1) {
            Button { state.back() } label: {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .semibold))
                    .frame(width: orbit ? 21 : 26, height: 28)
                    .contentShape(Rectangle())
            }.disabled(state.showingProjectManagement ? !state.canReturnFromProjectManagement
                       : !state.canGoBack || state.isNavigationBlocked)
                .buddyHelp("Back (⌘[)").accessibilityLabel("Back")
                .accessibilityIdentifier("board-back")
            Button { state.forward() } label: {
                Image(systemName: "arrow.uturn.forward").font(.system(size: 12, weight: .semibold))
                    .frame(width: orbit ? 21 : 26, height: 28)
                    .contentShape(Rectangle())
            }.disabled(!state.canGoForward || state.isNavigationBlocked)
                .buddyHelp("Forward (⌘])").accessibilityLabel("Forward")
                .accessibilityIdentifier("board-forward")
        }.buttonStyle(.plain).foregroundStyle(accent)
            .accessibilityElement(children: .contain).accessibilityLabel("View history")
    }

    private func updateSearchField(_ text: String, keepingFocus: Bool = false) {
        let previousRoute = state.route
        let clearsInput = keepingFocus && previousRoute == .search
            && !state.query.isEmpty
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        searchClearFocusReturn = nil
        if orbit { state.updateOrbitSearch(text) } else { state.updateGlobalSearch(text) }
        if clearsInput, state.route != previousRoute {
            // Clearing can restore Projects or an Orbit destination. Preserve
            // this editing interaction, without turning ordinary Back into focus.
            searchClearFocusReturn = SearchClearFocusReturn(route: state.route,
                navigationRevision: state.navigationTransitionRevision, windowNumber: NSApp.keyWindow?.windowNumber)
        }
    }

    private func canRetainSearchFocus(_ request: SearchClearFocusReturn, arrivingAt route: BoardRoute) -> Bool {
        guard route == state.route, route == request.route,
              state.navigationTransitionRevision == request.navigationRevision,
              state.query.isEmpty, state.isBoardVisible, !tutorial.isPresented,
              !state.showingProjectManagement, NSApp.isActive,
              NSApp.keyWindow?.windowNumber == request.windowNumber,
              NSApp.keyWindow?.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            let field = editor.delegate as? NSTextField
            // A newer, unrelated editor owns its input even if this route still matches.
            return editor.isFieldEditor && Self.isWorkspaceSearchPrompt(field?.placeholderString)
        }
        return true
    }

    private var minimumOrbitSearchWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: theme.textSize.points(13))
        let prompt = (searchPrompt as NSString).size(withAttributes: [.font: font]).width
        // Include the magnifier, clear target, gaps, padding and native text insets.
        return ceil(prompt) + 88
    }

    private func searchField(exampleQuery: String?) -> some View {
        let value = exampleQuery ?? (state.route == .search ? state.query : "")
        return HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
                TextField(searchPrompt, text: Binding(
                    get: { exampleQuery ?? (state.route == .search ? state.query : "") },
                    set: { if !tutorial.isPresented { updateSearchField($0, keepingFocus: searchFocused) } }))
                    .textFieldStyle(.plain).daBinFont(13).focused($searchFocused)
                    .accessibilityLabel("Search everything saved in DaBin, \(state.route == .search ? state.searchScopeTitle : "All dates")")
                    .accessibilityIdentifier("global-search")
                    .onSubmit {
                        guard !tutorial.isPresented else { return }
                        if state.route == .search { state.submitSearch() }
                        else { state.performSearchCommand() }
                    }
                Button {
                    guard !tutorial.isPresented else { return }
                    updateSearchField("", keepingFocus: true)
                    if state.route == .search { state.globalSearchFocusRequest &+= 1 }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                    .buttonStyle(.plain).foregroundStyle(Palette.muted)
                    .buddyHelp("Clear search").accessibilityLabel("Clear search")
                    .accessibilityIdentifier("global-search-clear")
                    .opacity(value.isEmpty ? 0 : 1)
                    .disabled(value.isEmpty).accessibilityHidden(value.isEmpty)
            }.padding(.horizontal, bubble ? 11 : 7).padding(.vertical, 4)
                .background {
                    if devin {
                        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                        shape.fill(Palette.background)
                            .overlay { shape.strokeBorder(searchFocused ? Palette.devLink : Palette.line,
                                                          lineWidth: searchFocused ? 1.5 : 1) }
                    } else if bubble {
                        Capsule().fill(Palette.bubbleField)
                            .overlay { Capsule().strokeBorder(searchFocused ? accent : Palette.bubbleEdge,
                                                              lineWidth: searchFocused ? 1.5 : 1) }
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(Palette.surface)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(state.showingProjectManagement)
                .overlay { if !bubble { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line) } }
                .daBinTutorialAnchor(.searchField)
    }

    private func navigationButton(_ title: String, symbol: String, selected: Bool,
                                  identifier: String? = nil, action: @escaping () -> Void) -> some View {
        let ink = selected ? (bubble ? Palette.bubbleTabLabel : Palette.foreground) : Palette.muted
        return Button(action: action) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).daBinSymbolInk(ink)
            }
                .daBinFont(12, weight: selected ? .semibold : .medium)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity).frame(minHeight: bubble ? 28 : 32)
                .foregroundStyle(ink)
                .background {
                    if bubble && selected {
                        Capsule().fill(Palette.bubbleTab)
                            .matchedGeometryEffect(id: "selectedPrimaryTab", in: primaryTabBubble)
                    }
                }
                .overlay(alignment: .bottom) { if selected && !bubble { Capsule().fill(accent).frame(height: 2).padding(.horizontal, 5) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(state.isNavigationBlocked)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier(identifier ?? "primary-\(title.lowercased())")
    }

    private var newTaskButton: some View { NewCaptureMenuButton(state: state) }

    private var exportManagementMenu: some View {
        let archiveBusy = state.isArchiveOperationRunning || state.isImporting || state.removingCaptureID != nil
        return DaBinMenu(.export) {
            DaBinMenuAction("New handoff…", systemImage: "square.and.arrow.up") { showingHandoff = true }
                .accessibilityIdentifier("board-new-handoff")
            Divider()
            if state.route == .weekly {
                Section("Search") {
                    DaBinMenuAction("Search selected day", systemImage: "calendar") { state.openSearch(day: state.weeklyActionDay) }
                    DaBinMenuAction("Search selected week", systemImage: "rectangle.stack") { state.openSearch(week: state.weeklyDays) }
                }
            }
            if state.route != .library {
                DaBinMenu(.timelineExport) {
                    let hasDay = DayExportDocument.hasCaptures(captures: state.store.captures, selectedDate: exportDay)
                    let hasWeek = WeekExportDocument.hasCaptures(captures: state.store.captures, selectedDays: state.weeklyDays)
                    Section(TimelineTextReportScope.title) {
                        Text(TimelineTextReportScope.explanation).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        DaBinMenuAction("Copy day · \(exportDay.formatted(.dateTime.month(.abbreviated).day()))", systemImage: "doc.on.doc") { dayExportController.copy(dayDocument) }.disabled(!hasDay)
                        DaBinMenuAction("Export day · \(exportDay.formatted(.dateTime.month(.abbreviated).day()))…", systemImage: "doc.badge.arrow.up") { reportExport(dayExportController.save(dayDocument)) }.disabled(!hasDay)
                        DaBinMenuAction("Copy selected week", systemImage: "doc.on.doc.fill") { dayExportController.copy(weekDocument) }.disabled(!hasWeek)
                        DaBinMenuAction("Export selected week…", systemImage: "square.and.arrow.up") { reportExport(dayExportController.save(weekDocument)) }.disabled(!hasWeek)
                    }
                } label: { Label("Capture history", systemImage: "doc.text") }
                Divider()
            }
            Section("Organize") {
                DaBinMenuAction("Manage projects…", systemImage: "folder") { state.presentProjectManagement() }
                DaBinMenuAction("Archived cards…", systemImage: "archivebox") { state.presentArchivedCards() }
                DaBinMenuAction("Recently Deleted", systemImage: "trash") { state.showTrash() }
            }
            Section("Archive backup") {
                DaBinMenuAction("Back up archive…", systemImage: "externaldrive") { state.exportArchiveBackup() }.disabled(archiveBusy)
                DaBinMenuAction("Restore archive backup…", systemImage: "arrow.counterclockwise") { state.restoreArchiveBackup() }.disabled(archiveBusy)
            }
            Section("App") {
                DaBinMenuAction("Settings", systemImage: "gearshape") { state.showSettings() }
                DaBinMenuAction("Expand or restore window", systemImage: "arrow.up.left.and.arrow.down.right") {
                    state.onToggleExpandedWindow?()
                }
            }
        } label: {
            Label {
                Text("Handoff and manage")
            } icon: {
                Image(nsImage: Self.exportManagementImage)
                    .accessibilityLabel("Handoff and manage")
            }.labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .semibold)).frame(width: 28, height: 32)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(accent).buddyHelp("Handoff and manage")
        .accessibilityLabel("Handoff and manage").accessibilityIdentifier("board-more")
        .disabled(state.isNavigationBlocked)
        .daBinTutorialAnchor(.boardMore)
    }

    static func exportDay(for state: AppState) -> Date {
        let route = state.route == .settings ? state.settingsReturnRoute : state.route
        if route == .weekly { return state.weeklyActionDay }
        guard route == .reminders else { return state.selectedDay }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: state.currentDayKey) ?? Date()
    }
    private var exportDay: Date { Self.exportDay(for: state) }
    private var dayDocument: DayExportDocument { DayExportDocument.make(captures: state.store.captures, selectedDate: exportDay) }
    private var weekDocument: WeekExportDocument { WeekExportDocument.make(captures: state.store.captures, selectedDays: state.weeklyDays) }
    private func reportExport(_ result: DayExportSaveOutcome) {
        if case .failed(let message) = result { state.reportFailure(message) }
    }

    private var timelineControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                if isTimeline { timelineDateControls.fixedSize(horizontal: true, vertical: false) }
                if bubble {
                    if isTimeline { Spacer(minLength: 0) }
                    timelineModeToggle
                    Spacer(minLength: 0)
                    timelineFilters
                } else {
                    timelineTypeControls
                    Spacer(minLength: 0)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if bubble && isTimeline {
                    HStack {
                        timelineDateControls
                        Spacer(minLength: 4)
                        timelineModeToggle
                    }
                    timelineFilters
                } else {
                    if isTimeline { timelineDateControls }
                    HStack(spacing: 6) { timelineTypeControls; Spacer(minLength: 0) }
                }
            }
        }.accessibilityElement(children: .contain)
            .accessibilityLabel("Captions date, view and type filters")
            .accessibilityIdentifier("captions-toolbar")
    }

    private var timelineTypeControls: some View {
        HStack(spacing: 6) {
            timelineModeToggle
            timelineFilters
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var timelineFilters: some View {
        let selection = tutorial.isPresented
            ? Binding.constant(tutorial.step == .week && tutorial.displayBeat == .result ? CaptureFilter.media : .all)
            : Binding(get: { state.captionFilter }, set: { state.filter = $0 })
        return HStack(spacing: 4) {
            CaptureFilterStrip(selection: selection, spacing: 2, showsTasks: false)
            if !tutorial.isPresented {
                TimelineAIWorkFilterButton(state: state, accent: accent, darkModeEnabled: theme.darkModeEnabled)
            }
        }
    }

    private var timelineDateControls: some View {
        HStack(spacing: 3) {
            Button {
                moveTimeline(-1)
            } label: { Image(systemName: "chevron.left") }
                .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                .accessibilityLabel(state.route == .weekly ? "Previous week" : "Previous day")
                .disabled(state.isNavigationBlocked).accessibilityIdentifier("timeline-previous-date")
            Button { showCalendar.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "calendar").foregroundStyle(accent)
                    Text(timelineDateLabel).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.muted)
                }
            }.buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
                .accessibilityLabel("Choose date, \(timelineDateLabel)")
                .accessibilityIdentifier("timeline-date").disabled(state.isNavigationBlocked)
                .daBinTutorialAnchor(.calendarPicker)
                .daBinPopover(isPresented: $showCalendar, arrowEdge: .bottom) {
                    TimelineCalendarPicker(state: state, weekly: state.route == .weekly) { showCalendar = false }
                        .environment(\.daBinAccent, accent)
                        .preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
                        .hoverTooltips()
                }
            Button {
                moveTimeline(1)
            } label: { Image(systemName: "chevron.right") }
                .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                .accessibilityLabel(state.route == .weekly ? "Next week" : "Next day")
                .disabled(state.isNavigationBlocked || Calendar.current.isDateInToday(state.route == .weekly ? state.weekEndingDay : state.selectedDay))
                .accessibilityIdentifier("timeline-next-date")
            if !Calendar.current.isDateInToday(state.route == .weekly ? state.weekEndingDay : state.selectedDay) {
                Button {
                    if state.route == .weekly { state.showCurrentWeek() } else { state.openDaily() }
                } label: { Image(systemName: "calendar.badge.clock") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                    .accessibilityLabel("Return to today").buddyHelp("Return to today")
                    .accessibilityIdentifier("timeline-today").disabled(state.isNavigationBlocked)
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Date navigation")
    }

    private var timelineModeToggle: some View {
        HStack(spacing: 2) {
            ForEach([BoardTimelineMode.daily, .weekly], id: \.self) { mode in
                let selected = isTimeline && (tutorial.isPresented ? (state.route == .weekly ? .weekly : .daily) : state.timelineMode) == mode
                Button { state.selectTimelineMode(mode) } label: {
                    Text(mode == .daily ? "Day" : "Week")
                        .daBinFont(12, weight: .semibold).fixedSize()
                        .frame(minWidth: 38, minHeight: 32)
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
                    .foregroundStyle(selected ? accent : Palette.muted)
                    .background {
                        if bubble {
                            if selected { Capsule().fill(Palette.bubbleField).padding(.vertical, 3) }
                        } else {
                            RoundedRectangle(cornerRadius: 7).fill(selected ? accent.opacity(0.15) : Color.clear)
                        }
                    }
                    .accessibilityLabel(mode == .daily ? "Daily view" : "Weekly view")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(mode == .daily ? "timeline-mode-daily" : "timeline-mode-weekly")
                    .disabled(state.isNavigationBlocked)
                    .buddyHelp(mode == .daily ? "Captures for the selected day" : "Browse captures across up to seven dates",
                               id: "timeline-mode-tooltip-\(mode == .daily ? "daily" : "weekly")")
            }
        }.padding(2).background {
            if bubble { Capsule().fill(Palette.bubbleEdge.opacity(0.42)).padding(.vertical, 2) }
            else { RoundedRectangle(cornerRadius: 9).fill(Palette.soft) }
        }
            .accessibilityElement(children: .contain).accessibilityLabel("Captions calendar view")
            .daBinTutorialAnchor(.timelineModes)
    }

    private var timelineDateLabel: String {
        if tutorial.isPresented {
            if tutorial.step == .day { return tutorial.displayBeat == .before ? "Mon, 11 May" : "Tue, 12 May" }
            if tutorial.step == .week { return "11–17 May" }
        }
        if state.route == .weekly, state.isCustomWeekSelection {
            let count = state.weeklyDays.count
            return count == 1 ? state.weeklyDays[0].formatted(.dateTime.month(.abbreviated).day()) : "\(count) selected days"
        }
        if state.route == .weekly, let first = state.weeklyDays.first {
            return "\(first.formatted(.dateTime.month(.abbreviated).day()))–\(state.weekEndingDay.formatted(.dateTime.month(.abbreviated).day()))"
        }
        return state.selectedDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
    private func moveTimeline(_ amount: Int) {
        if state.route == .weekly { state.moveWeek(amount) } else { state.moveDay(amount) }
    }
    private var routeTitle: String {
        switch state.route {
        case .search: return "Search"
        case .searchNote: return "Notes"
        case .newTask: return "New task"
        case .newNote: return "New note"
        case .detail:
            if state.selectedCapture?.isTask == true { return "Task" }
            if let voice = state.selectedCapture?.voiceMetadata { return voice.meeting == nil ? "Voice memo" : "Meeting" }
            return "Capture"
        case .settings: return "Settings"
        case .trash: return "Recently Deleted"
        default: return "DaBin"
        }
    }
    private var undoBanner: some View {
        HStack {
            Text("Moved to Recently Deleted").daBinFont(12)
            Spacer(minLength: 4)
            Button("Undo") { Task { await state.undoLastRemoval() } }.buttonStyle(.plain).foregroundStyle(accent)
                .accessibilityIdentifier("card-delete-undo")
        }.padding(9).background {
            if bubble { DaBinBubbleSurface(tint: accent, role: .control) }
            else { Palette.soft }
        }.accessibilityElement(children: .contain)
    }
    private func statusBanner(_ message: AppStatusMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: message.symbol).foregroundStyle(message.severity == .error ? Palette.task : accent)
            Text(message.text).daBinFont(12).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if state.isInboxRoute, let id = message.taskConversionCaptureID,
               id == state.lastConvertedCaptureID, state.canUndoTaskConversion {
                Button("Undo") { state.undoTaskConversion() }.buttonStyle(.plain).foregroundStyle(accent)
                    .accessibilityIdentifier("caption-conversion-undo")
            }
            Button { state.dismissNotification() } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                .buttonStyle(.plain).buddyHelp("Dismiss message").accessibilityLabel("Dismiss message")
        }.padding(10).background {
            if bubble { DaBinBubbleSurface(tint: accent, role: .control) }
            else { RoundedRectangle(cornerRadius: 11).fill(Palette.soft) }
        }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("app-notification-banner")
    }
}

/// Keep the board mounted so closing the reader restores the calendar or search
/// results at their original scroll position, including the user's card selection.
@MainActor struct AIWorkConversationPresentation: ViewModifier {
    @ObservedObject var state: AppState
    @State private var wide = false

    func body(content: Content) -> some View {
        let anchor = state.aiWorkThreadCaptureID.flatMap { state.store.currentCapture(id: $0) }
        let coveringBoard = anchor != nil && !wide
        return ZStack(alignment: .leading) {
            AIWorkBoardLayout(presentation: anchor == nil ? .board : (wide ? .sidebar : .covered)) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .disabled(coveringBoard)
                    .allowsHitTesting(!coveringBoard)
                    .accessibilityHidden(coveringBoard)
            }
            // Keep the board expandable when NSHostingView asks for its maximum size.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .leading)
            AIWorkReaderLayer(isPresented: anchor != nil) {
                if let anchor {
                    HStack(spacing: 0) {
                        if wide {
                            Color.clear.frame(width: AIWorkBoardLayout.sidebarWidth)
                                .allowsHitTesting(false).accessibilityHidden(true)
                            Divider()
                        }
                        AIWorkConversationView(state: state, anchor: anchor, onClose: state.closeAIWorkThread)
                            .id(anchor.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Palette.background)
                    }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= AIWorkBoardLayout.splitWidth } action: { wide = $0 }
        .onChange(of: anchor == nil && state.aiWorkThreadCaptureID != nil) { _, missing in
            if missing { state.closeAIWorkThread() }
        }
    }
}

struct AIWorkBoardLayout: Layout {
    static let sidebarWidth: CGFloat = 400
    static let splitWidth: CGFloat = 780

    enum Presentation { case board, sidebar, covered }
    let presentation: Presentation

    // Only placement records an actual width. SwiftUI also makes speculative
    // size proposals as the window and its native controls negotiate sizing.
    func makeCache(subviews: Subviews) -> CGFloat? { nil }
    func updateCache(_ cache: inout CGFloat?, subviews: Subviews) {}

    private func boardWidth(in container: CGFloat?, previous: CGFloat?) -> CGFloat? {
        switch presentation {
        case .board: return container
        case .sidebar: return Self.sidebarWidth
        case .covered: return previous ?? container
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CGFloat?) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        if let width, let height { return CGSize(width: width, height: height) }
        let childSize = subviews.first?.sizeThatFits(ProposedViewSize(width: boardWidth(in: width, previous: cache),
                                                                      height: height)) ?? .zero
        return CGSize(width: width ?? childSize.width, height: height ?? childSize.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CGFloat?) {
        guard let board = subviews.first else { return }
        let width = boardWidth(in: bounds.width, previous: cache) ?? bounds.width
        if width > 0 { cache = width }
        board.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

enum DaBinTutorialTarget: Hashable {
    case settingsButton, expandWindow
    case sampleDropZone, sampleDragSource, sampleReminder, recordControl
    case searchFilters, appearance, sampleProjectChip, demonstrationDestination
    case routeBody
    case settingsTutorial
    case robotHome
    case mainViews
    case createMenu
    case calendarPicker
    case notebookImport
    case storageActions
    case storageCategory
    case captureFeed
    case timelineModes
    case captureFilters
    case captureActions
    case todayControls
    case projectPicker
    case projectModes
    case searchField
    case automaticCapture
    case captureDestination
    case boardMore
}

private struct DaBinTutorialTargetsEnvironmentKey: EnvironmentKey {
    static let defaultValue: Set<DaBinTutorialTarget> = []
}

extension EnvironmentValues {
    var daBinTutorialTargets: Set<DaBinTutorialTarget> {
        get { self[DaBinTutorialTargetsEnvironmentKey.self] }
        set { self[DaBinTutorialTargetsEnvironmentKey.self] = newValue }
    }
}

private struct DaBinTutorialAnchorKey: PreferenceKey {
    static var defaultValue: [DaBinTutorialTarget: [Anchor<CGRect>]] { [:] }

    static func reduce(value: inout [DaBinTutorialTarget: [Anchor<CGRect>]],
                       nextValue: () -> [DaBinTutorialTarget: [Anchor<CGRect>]]) {
        for (target, anchors) in nextValue() {
            value[target, default: []].append(contentsOf: anchors)
        }
    }
}

private struct DaBinTutorialAnchorModifier: ViewModifier {
    @Environment(\.daBinTutorialTargets) private var activeTargets
    let target: DaBinTutorialTarget
    let enabled: Bool

    func body(content: Content) -> some View {
        // The workspace nests real controls inside section and route targets.
        // Append this target without replacing the more precise child anchors.
        content.transformAnchorPreference(key: DaBinTutorialAnchorKey.self, value: .bounds) { values, anchor in
            guard enabled, activeTargets.contains(target) else { return }
            values[target, default: []].append(anchor)
        }
    }
}

extension View {
    func daBinTutorialAnchor(_ target: DaBinTutorialTarget, when enabled: Bool = true) -> some View {
        modifier(DaBinTutorialAnchorModifier(target: target, enabled: enabled))
    }
}

@MainActor
struct CaptureFilterMenu: View {
    @Binding var selection: CaptureFilter
    var body: some View {
        DaBinMenu(.filters) {
            ForEach(CaptureFilter.selectableTypes) { filter in
                DaBinMenuAction { selection = filter.toggled(from: selection) } label: {
                    Label(filter.title, systemImage: selection == filter ? "checkmark" : filter.buddySymbol)
                }.accessibilityAddTraits(selection == filter ? .isSelected : [])
            }
            if selection != .all {
                Divider()
                DaBinMenuAction("Clear type filter", systemImage: "xmark.circle") { selection = .all }
            }
        } label: {
            Label(selection == .all ? "Type" : selection.title, systemImage: "line.3.horizontal.decrease").daBinFont(12)
        }.menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Filters, \(selection == .all ? "all capture types" : selection.title)")
    }
}

@MainActor
private struct BoardCaptureStatus: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject var service: AutoCaptureService
    @ObservedObject var settings: AutoCaptureSettings
    let exampleDestination: String?
    let startWalkthrough: @MainActor () -> Void
    @Environment(\.daBinAccent) private var accent
    var body: some View {
        HStack(spacing: 7) {
            if settings.isPaused || !settings.isEnabled {
                Button(action: startWalkthrough) {
                    Label("Start walkthrough", systemImage: "book")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(workspaceStyle == .devin ? Palette.devLink : ThemeSettings.accentColor(for: ThemeSettings.defaultHex))
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isTutorialPresented)
                .accessibilityIdentifier("footer-start-walkthrough")
            } else {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8)).foregroundStyle(accent).accessibilityHidden(true)
                Text(service.overallStatusText).daBinFont(11).foregroundStyle(Palette.muted)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto Capture: \(service.overallStatusText)")
                    .accessibilityIdentifier("auto-capture-status")
            }
            Spacer(minLength: 0)
            if let project = exampleDestination ?? state.libraryProject {
                Label("Destination: \(project)", systemImage: "folder.fill")
                    .daBinFont(11, weight: .medium).foregroundStyle(accent).lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto Capture destination: \(project)")
                    .accessibilityIdentifier("auto-capture-destination")
            } else {
                Label("Destination: Unfiled", systemImage: "tray")
                    .daBinFont(11, weight: .medium).foregroundStyle(Palette.muted).lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto Capture destination: Unfiled")
                    .accessibilityIdentifier("auto-capture-destination")
            }
        }.padding(.horizontal, 16).padding(.vertical, 2).frame(minHeight: 32)
            .background(workspaceStyle.usesRoundedSurfaces ? Palette.bubbleBackdrop.opacity(0.88) : Palette.background)
            .overlay(alignment: .top) {
                Rectangle().fill(workspaceStyle.usesRoundedSurfaces ? Palette.bubbleEdge.opacity(0.7) : Palette.line)
                    .frame(height: workspaceStyle.usesRoundedSurfaces ? 0.5 : 1)
            }
            .daBinTutorialAnchor(.captureDestination)
    }
}


/// Each responsive toolbar layout owns the popover anchored to its own button.
@MainActor
private struct TimelineAIWorkFilterButton: View {
    @ObservedObject var state: AppState
    let accent: Color
    let darkModeEnabled: Bool
    var showsIconOnly = false
    @State private var isPresented = false

    var body: some View {
        let filter = state.timelineAIWorkFilter
        let names = [filter.onlyAIWork ? "AI work only" : nil, filter.tool, filter.mcpServer,
                     filter.approvedOnly ? "Approved versions" : nil].compactMap { $0 }.joined(separator: " · ")
        return Button { isPresented.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                if !showsIconOnly { Text("AI") }
            }
        }
        .buttonStyle(DaBinActionButtonStyle(selected: filter.isActive, iconOnly: showsIconOnly, compact: true, toolbar: true))
        .buddyHelp(filter.isActive ? names : "Show AI work or filter by tool or MCP server")
        .accessibilityLabel("AI filters").accessibilityValue(filter.isActive ? names : "All saved items")
        .accessibilityIdentifier("timeline-ai-filters").disabled(state.isNavigationBlocked)
        .daBinPopover(isPresented: $isPresented, arrowEdge: .bottom, floatingChoices: true) {
            AIWorkFilterPanel(filter: $state.timelineAIWorkFilter,
                              servers: AIWorkFilter.availableServers(in: state.capturesInSelectedProject(state.activeCaptions),
                                                                     tool: filter.tool),
                              idPrefix: "timeline", dismiss: { isPresented = false })
            .environment(\.daBinAccent, accent)
            .preferredColorScheme(darkModeEnabled ? .dark : .light)
            .hoverTooltips()
        }
    }
}

/// Keep the destination readable from its first frame and leave native editor
/// frames, focus and hit regions in their final positions throughout navigation.
private struct CardDetailEntrance: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity ? 1 : 0.82)
    }
}
