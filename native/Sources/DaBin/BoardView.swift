import SwiftUI

@MainActor
struct BoardView: View {
    static let searchPlaceholder = "Search everything saved in DaBin"
    // AppKit menus derive their accessible image label from NSImage itself.
    // SwiftUI's accessibilityLabel does not replace an SF Symbol's native name.
    private static let exportManagementImage: NSImage = {
        let image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Export and manage") ?? NSImage()
        image.accessibilityDescription = "Export and manage"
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
    @State private var settingsCategory = SettingsCategory.capture
    @State private var showCalendar = false
    @FocusState private var searchFocused: Bool
    @Namespace private var primaryTabBubble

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

    private var accent: Color { theme.accent }
    private var bubble: Bool { theme.workspaceStyle == .bubble }
    private var isTimeline: Bool { state.route == .daily || state.route == .weekly }
    private var isPrimary: Bool { isTimeline || state.route == .inbox || state.route == .library || state.route == .reminders }

    private var walkthroughExample: WalkthroughExample? {
        guard tutorial.isPresented else { return nil }
        switch tutorial.step {
        case .capture, .dragOut, .captureActions, .search, .filter:
            return WalkthroughExample(step: tutorial.step, beat: tutorial.displayBeat)
        default:
            return nil
        }
    }

    var body: some View {
        let example = walkthroughExample
        VStack(spacing: 0) {
            header(searchExample: [.search, .filter].contains(tutorial.step) ? example : nil)
            workspaceContent(example: example)
            BoardCaptureStatus(state: state, service: state.autoCapture, settings: state.autoCapture.settings,
                               exampleDestination: walkthroughProjectTitle == "All projects" ? "Unfiled" : walkthroughProjectTitle) {
                tutorial.start(in: state)
            }
        }
        .foregroundStyle(Palette.foreground).tint(accent).environment(\.daBinAccent, accent)
        .environment(\.daBinTooltipsEnabled, theme.showTooltips)
        .environment(\.timelineTooltipController, tooltipController)
        .environment(\.hoverTooltipActiveID, tooltipController.visible?.id)
        .environment(\.daBinTutorialTargets, tutorial.isPresented ? Set(tutorial.step.targetCandidates + [.demonstrationDestination]) : [])
        .background(WorkspaceInputRegion())
        .background { boardBackdrop }
        .daBinMenuAppearance(theme)
        .preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
        .clipShape(BoardWindowChrome.shape)
        .overlay { if !bubble { BoardWindowChrome.shape.strokeBorder(Palette.line, lineWidth: 1) } }
        .overlayPreferenceValue(HoverTooltipAnchorKey.self) { anchors in
            HoverTooltipOverlay(controller: tooltipController, anchors: anchors, isEnabled: theme.showTooltips)
        }
        .overlay {
            if state.isDailyDropTargeted && (state.route == .daily || state.route == .inbox || state.route == .reminders
                || (state.route == .detail && state.selectedCapture?.isTask == true)) {
                BoardWindowChrome.shape.fill(accent.opacity(0.06))
                    .overlay(BoardWindowChrome.shape.strokeBorder(accent, lineWidth: 2))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .overlayPreferenceValue(DaBinTutorialAnchorKey.self) { anchors in
            if tutorial.isPresented {
                DaBinTutorialOverlay(tutorial: tutorial, state: state, anchors: anchors, reduceMotion: reduceMotion)
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .sheet(isPresented: $state.showingVoiceRecording) {
            VoiceRecordingPanel(state: state).environment(\.daBinAccent, accent)
        }
        .sheet(isPresented: $state.showingArchivedCards) {
            ArchivedCardsView(state: state).environment(\.daBinAccent, accent)
        }
        .alert(state.pendingCardManagement?.title ?? "Manage selected items?", isPresented: Binding(
            get: { state.pendingCardManagement != nil },
            set: { if !$0 { state.pendingCardManagement = nil } }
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
        } message: { _ in
            Text("You can restore it from Recently Deleted. Files at their original locations are kept.")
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
            if tutorial.isPresented { tutorial.finish(in: state) }
            else if state.handleProjectManagementBack() { return }
            else if searchFocused { searchFocused = false }
            else { state.onDismiss?() }
        }
        .onChange(of: state.route) { _, route in
            tooltipController.dismiss()
            guard tutorial.isPresented else {
                if route != .settings { settingsCategory = .capture }
                searchFocused = route == .search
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
            if presented { searchFocused = false }
        }
        .onAppear { [weak state, weak tutorial] in
            tooltipController.setPresentationActive(true)
            state?.onTutorialEscape = { [weak state, weak tutorial] in
                guard let state, let tutorial, tutorial.isPresented else { return false }
                tutorial.finish(in: state)
                return true
            }
        }
        .onChange(of: state.isBoardVisible) { _, visible in
            tooltipController.setPresentationActive(visible)
            if !visible && tutorial.isPresented { tutorial.finish(in: state) }
        }
        .onDisappear {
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
        .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
    }

    @ViewBuilder private var boardBackdrop: some View {
        let solid = reduceTransparency || colorSchemeContrast == .increased
        let opacity = ThemeSettings.effectiveBoardOpacity(preferred: theme.boardOpacity, reduceTransparency: solid)
        if bubble && !solid {
            // A soft oval behind the content keeps text legible while letting
            // the actual desktop show around the cards at the compact size.
            GeometryReader { geometry in
                let edge = min(36.0, min(geometry.size.width, geometry.size.height) * 0.085)
                RoundedRectangle(cornerRadius: edge * 2.6, style: .continuous)
                    .fill(Palette.bubbleBackdrop)
                    .padding(edge * 0.18)
                    .blur(radius: edge * 0.86)
                    .opacity(opacity * 0.82)
            }
            .allowsHitTesting(false)
        } else {
            (bubble ? Palette.bubbleBackdrop : Palette.background).opacity(opacity)
        }
    }

    /// Keep the originating editors mounted while the manager owns the content
    /// area. Closing it restores the same draft, scroll views and route history.
    private func workspaceContent(example: WalkthroughExample?) -> some View {
        let managerVisible = state.showingProjectManagement && !tutorial.isPresented
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                routeControls
                if let message = state.notificationMessage { statusBanner(message) }
                if state.canUndoRemoval { undoBanner }
                if let error = state.draftPersistenceError {
                    Text(error).font(.system(size: 11)).foregroundStyle(Palette.task).padding(8)
                }
                routeContent(example: example)
                    .workspaceZoomEnvironment(state.workspaceZoom, enabled: state.route != .settings)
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
            SettingsScreen(state: state, theme: theme, runTutorial: { tutorial.start(in: state) },
                dayExportController: dayExportController, exportDay: Self.exportDay(for: state),
                exportContextIsWeekly: state.settingsReturnRoute == .weekly,
                exportContextAllowsTimelineActions: state.settingsReturnRoute != .library,
                tutorialTarget: tutorial.isPresented ? tutorial.step.targetCandidates.first : nil,
                tutorialBeat: tutorial.displayBeat, userCategory: $settingsCategory)
        case .trash: TrashScreen(state: state)
        }
    }

    private func header(searchExample: WalkthroughExample?) -> some View {
        VStack(spacing: 4) {
            headerToolbar
            // Keep the editor and its parents mounted on every route. Typing
            // the first character must not replace the native field editor.
            HStack(spacing: 6) {
                historyControls
                searchField(exampleQuery: searchExample?.query)
                windowDragHandle(showsGrip: true)
                    .frame(minWidth: 28, maxWidth: bubble ? .infinity : 28, alignment: .trailing)
                    .frame(height: 28).layoutPriority(-1)
            }
            HStack(spacing: 4) {
                navigationButton("Projects", symbol: "folder", selected: state.primaryBoardRoute == .library,
                                 identifier: "primary-workspace") { state.openLibrary() }
                navigationButton("Tasks", symbol: "sun.max", selected: state.primaryBoardRoute == .reminders,
                                 identifier: "primary-today") { state.showReminders() }
                navigationButton("Captions", symbol: "tray", selected: state.primaryBoardRoute == .inbox,
                                 identifier: "primary-inbox") { state.openInbox() }
            }
            .animation(bubble && !reduceMotion ? DaBinBubbleMotion.settle : nil, value: state.primaryBoardRoute)
            .accessibilityElement(children: .contain).accessibilityLabel("Main views")
                .daBinTutorialAnchor(.mainViews)
        }.padding(.horizontal, 12).padding(.vertical, 6)
            .fixedSize(horizontal: false, vertical: true)
            .background(bubble ? Color.clear : Palette.surface)
            .overlay(alignment: .bottom) { if !bubble { Rectangle().fill(Palette.line).frame(height: 1) } }
            .accessibilityElement(children: .contain).accessibilityIdentifier("board-header")
    }

    /// Route-specific controls live below the stable toolbar, search and tabs.
    /// They may wrap at narrow widths without moving any global control.
    @ViewBuilder private var routeControls: some View {
        if state.isInboxRoute {
            timelineControls.padding(.horizontal, 12).padding(.vertical, 6)
        } else if state.route == .search {
            HStack {
                Text("Search").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                SearchFiltersControl(state: state).daBinTutorialAnchor(.searchFilters)
            }.padding(.horizontal, 12).padding(.vertical, 6)
        } else if !isPrimary && state.route != .settings {
            Text(routeTitle).font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    /// Every global action keeps one slot even at the 400-point minimum width.
    /// Only the project title truncates; controls never migrate into a menu.
    private var headerToolbar: some View {
        HStack(spacing: bubble ? 1 : 3) {
            logoButton
            RecordingHeaderButton(state: state).daBinTutorialAnchor(.recordControl)
                .disabled(state.showingProjectManagement).fixedSize()
            ExplorerProjectPicker(state: state, workspace: state.workspace, compact: true,
                                  usesSearchScope: state.usesSearchProjectContext,
                                  presentationTitle: walkthroughProjectTitle)
                .frame(minWidth: bubble ? 80 : 72, idealWidth: bubble ? 110 : 160, maxWidth: bubble ? 142 : 240, alignment: .leading)
                .layoutPriority(1)
            windowDragHandle(showsGrip: false)
                .frame(minWidth: 4, maxWidth: .infinity).frame(height: 28).layoutPriority(-1)
            newTaskButton.daBinTutorialAnchor(.createMenu)
            BuddyIconButton(symbol: "gearshape", title: "Settings", tooltipID: "board-settings-tooltip") { state.showSettings() }
                .background(!bubble && state.route == .settings ? accent.opacity(0.10) : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .accessibilityAddTraits(state.route == .settings ? [.isSelected] : [])
                .accessibilityIdentifier("board-settings").disabled(state.isNavigationBlocked)
                .fixedSize()
            exportManagementMenu
            BuddyIconButton(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand or restore window",
                            tooltipID: "window-expand-tooltip") {
                state.onToggleExpandedWindow?()
            }.accessibilityIdentifier("window-expand").fixedSize()
            SmallIcon(symbol: "xmark", label: "Hide DaBin", size: 28) { state.onDismiss?() }
                .accessibilityIdentifier("window-close").fixedSize()
        }.frame(height: 36)
    }

    private func windowDragHandle(showsGrip: Bool, onClick: (() -> Void)? = nil) -> some View {
        WindowDragHandle(showsGrip: showsGrip, onClick: onClick, onDragStarted: { state.onBoardDragStarted?($0) },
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
                .frame(width: 68, height: 32, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(state.isNavigationBlocked)
            .overlay {
                if bubble {
                    // The button retains keyboard and accessibility activation.
                    // Its pointer surface distinguishes a title click from a drag.
                    windowDragHandle(showsGrip: false) {
                        if !state.isNavigationBlocked { state.openInbox() }
                    }
                }
            }
            .accessibilityLabel("Go to Captions").accessibilityIdentifier("board-logo")
            .buddyHelp(bubble ? "Click for Captions or drag to move DaBin" : "Go to Captions", id: "board-logo-tooltip")
    }

    private var historyControls: some View {
        HStack(spacing: 1) {
            Button { state.back() } label: {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 28)
                    .background { if bubble { DaBinBubbleSurface(tint: accent, role: .orb).padding(3).opacity(0.55) } }
                    .contentShape(Rectangle())
            }.disabled(state.showingProjectManagement ? !state.canReturnFromProjectManagement
                       : !state.canGoBack || state.isNavigationBlocked)
                .buddyHelp("Back (⌘[)").accessibilityLabel("Back")
                .accessibilityIdentifier("board-back")
            Button { state.forward() } label: {
                Image(systemName: "arrow.uturn.forward").font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 28)
                    .background { if bubble { DaBinBubbleSurface(tint: accent, role: .orb).padding(3).opacity(0.55) } }
                    .contentShape(Rectangle())
            }.disabled(!state.canGoForward || state.isNavigationBlocked)
                .buddyHelp("Forward (⌘])").accessibilityLabel("Forward")
                .accessibilityIdentifier("board-forward")
        }.buttonStyle(.plain).foregroundStyle(accent)
            .accessibilityElement(children: .contain).accessibilityLabel("View history")
    }

    private func searchField(exampleQuery: String?) -> some View {
        let value = exampleQuery ?? (state.route == .search ? state.query : "")
        return HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
                TextField(Self.searchPlaceholder, text: Binding(
                    get: { exampleQuery ?? (state.route == .search ? state.query : "") },
                    set: { if !tutorial.isPresented { state.updateGlobalSearch($0) } }))
                    .textFieldStyle(.plain).font(.system(size: bubble ? 12 : 13)).focused($searchFocused)
                    .accessibilityLabel("Search everything saved in DaBin, \(state.route == .search ? state.searchScopeTitle : "All dates")")
                    .accessibilityIdentifier("global-search")
                    .onSubmit {
                        guard !tutorial.isPresented else { return }
                        if state.route == .search { state.submitSearch() }
                        else { state.performSearchCommand() }
                    }
                Button {
                    guard !tutorial.isPresented else { return }
                    state.updateGlobalSearch("")
                    state.globalSearchFocusRequest &+= 1
                } label: { Image(systemName: "xmark.circle.fill").frame(width: 16, height: 16) }
                    .buttonStyle(.plain).foregroundStyle(Palette.muted)
                    .buddyHelp("Clear search").accessibilityLabel("Clear search")
                    .opacity(value.isEmpty ? 0 : 1)
                    .disabled(value.isEmpty)
                    .accessibilityHidden(value.isEmpty)
            }.padding(7)
                .background {
                    if bubble {
                        DaBinBubbleSurface(tint: accent, role: .control)
                            .opacity(searchFocused ? 0.9 : 0.43)
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(Palette.surface)
                    }
                }
                .frame(maxWidth: bubble ? 222 : .infinity, alignment: .leading)
                .disabled(state.showingProjectManagement)
                .overlay { if !bubble { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line) } }
                .daBinTutorialAnchor(.searchField)
    }

    private func navigationButton(_ title: String, symbol: String, selected: Bool,
                                  identifier: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: selected ? .semibold : .medium))
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, bubble ? 8 : 0)
                .padding(.vertical, bubble ? 3 : 0)
                .background {
                    if bubble && selected {
                        DaBinBubbleSurface(tint: accent, role: .control)
                            .matchedGeometryEffect(id: "selectedPrimaryTab", in: primaryTabBubble)
                    }
                }
                .frame(maxWidth: .infinity).frame(minHeight: 32)
                .overlay(alignment: .bottom) { if selected && !bubble { Capsule().fill(accent).frame(height: 2).padding(.horizontal, 5) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(selected ? Palette.foreground : Palette.muted)
            .disabled(state.isNavigationBlocked)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier(identifier ?? "primary-\(title.lowercased())")
    }

    private var newTaskButton: some View { NewCaptureMenuButton(state: state) }

    private var exportManagementMenu: some View {
        let archiveBusy = state.isArchiveOperationRunning || state.isImporting || state.removingCaptureID != nil
        return DaBinMenu(.export) {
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
                    DaBinMenuAction("Copy day · \(exportDay.formatted(.dateTime.month(.abbreviated).day()))", systemImage: "doc.on.doc") { dayExportController.copy(dayDocument) }.disabled(!hasDay)
                    DaBinMenuAction("Export day · \(exportDay.formatted(.dateTime.month(.abbreviated).day()))…", systemImage: "doc.badge.arrow.up") { reportExport(dayExportController.save(dayDocument)) }.disabled(!hasDay)
                    DaBinMenuAction("Copy selected week", systemImage: "doc.on.doc.fill") { dayExportController.copy(weekDocument) }.disabled(!hasWeek)
                    DaBinMenuAction("Export selected week…", systemImage: "square.and.arrow.up") { reportExport(dayExportController.save(weekDocument)) }.disabled(!hasWeek)
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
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
                Text("Export and manage")
            } icon: {
                Image(nsImage: Self.exportManagementImage)
                    .accessibilityLabel("Export and manage")
            }.labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .semibold)).frame(width: 28, height: 32)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(accent).buddyHelp("Export and manage")
        .accessibilityLabel("Export and manage").accessibilityIdentifier("board-more")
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
                timelineTypeControls
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                if isTimeline { timelineDateControls }
                HStack(spacing: 6) { timelineTypeControls; Spacer(minLength: 0) }
            }
        }.accessibilityElement(children: .contain)
            .accessibilityLabel("Captions date, view and type filters")
            .accessibilityIdentifier("captions-toolbar")
    }

    private var timelineTypeControls: some View {
        HStack(spacing: 6) {
            timelineModeToggle
            CaptureFilterStrip(selection: tutorial.isPresented ? .constant(tutorial.step == .week && tutorial.displayBeat == .result ? .tasks : .all) : $state.filter, spacing: 2)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var timelineDateControls: some View {
        HStack(spacing: 3) {
            SmallIcon(symbol: "chevron.left", label: state.route == .weekly ? "Previous week" : "Previous day", size: 32) {
                moveTimeline(-1)
            }.disabled(state.isNavigationBlocked).accessibilityIdentifier("timeline-previous-date")
            Button { showCalendar.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "calendar").foregroundStyle(accent)
                    Text(timelineDateLabel).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.muted)
                }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background {
                        if bubble { DaBinBubbleSurface(tint: accent, role: .control).padding(.vertical, 3) }
                        else { RoundedRectangle(cornerRadius: 7).fill(accent.opacity(0.07)) }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).accessibilityLabel("Choose date, \(timelineDateLabel)")
                .accessibilityIdentifier("timeline-date").disabled(state.isNavigationBlocked)
                .daBinTutorialAnchor(.calendarPicker)
                .daBinPopover(isPresented: $showCalendar, arrowEdge: .bottom, floatingChoices: true) {
                    TimelineCalendarPicker(state: state, weekly: state.route == .weekly) { showCalendar = false }
                        .environment(\.daBinAccent, accent)
                        .preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
                        .hoverTooltips()
                }
            SmallIcon(symbol: "chevron.right", label: state.route == .weekly ? "Next week" : "Next day", size: 32) {
                moveTimeline(1)
            }.disabled(state.isNavigationBlocked || Calendar.current.isDateInToday(state.route == .weekly ? state.weekEndingDay : state.selectedDay))
                .accessibilityIdentifier("timeline-next-date")
            if !Calendar.current.isDateInToday(state.route == .weekly ? state.weekEndingDay : state.selectedDay) {
                SmallIcon(symbol: "calendar.badge.clock", label: "Return to today", size: 32) {
                    if state.route == .weekly { state.showCurrentWeek() } else { state.openDaily() }
                }.foregroundStyle(accent).buddyHelp("Return to today")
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
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 38, height: 32)
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
                    .foregroundStyle(selected ? accent : Palette.muted)
                    .background {
                        if bubble {
                            DaBinBubbleSurface(tint: accent, role: .control)
                                .opacity(selected ? 1 : 0.4).padding(.vertical, 3)
                        } else {
                            RoundedRectangle(cornerRadius: 7).fill(selected ? accent.opacity(0.15) : Color.clear)
                        }
                    }
                    .accessibilityLabel(mode == .daily ? "Daily view" : "Weekly view")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(mode == .daily ? "timeline-mode-daily" : "timeline-mode-weekly")
                    .disabled(state.isNavigationBlocked)
                    .buddyHelp(mode == .daily ? "Captures for the selected day" : "Choose up to seven days with activity",
                               id: "timeline-mode-tooltip-\(mode == .daily ? "daily" : "weekly")")
            }
        }.padding(2).background(bubble ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 9))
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
        case .detail: return state.selectedCapture?.isTask == true ? "Task" : "Capture"
        case .settings: return "Settings"
        case .trash: return "Recently Deleted"
        default: return "DaBin"
        }
    }
    private var undoBanner: some View {
        HStack {
            Text("Moved to Recently Deleted").font(.system(size: 12))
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
            Text(message.text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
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

enum DaBinTutorialTarget: Hashable {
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
    static var defaultValue: [DaBinTutorialTarget: [Anchor<CGRect>]] = [:]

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
            Label(selection == .all ? "Type" : selection.title, systemImage: "line.3.horizontal.decrease").font(.system(size: 12))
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
                        .foregroundStyle(ThemeSettings.accentColor(for: ThemeSettings.defaultHex))
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isTutorialPresented)
                .accessibilityIdentifier("footer-start-walkthrough")
            } else {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8)).foregroundStyle(accent).accessibilityHidden(true)
                Text(service.overallStatusText).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto Capture: \(service.overallStatusText)")
                    .accessibilityIdentifier("auto-capture-status")
            }
            Spacer(minLength: 0)
            if let project = exampleDestination ?? state.libraryProject {
                Label("Destination: \(project)", systemImage: "folder.fill")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(accent).lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto Capture destination: \(project)")
                    .accessibilityIdentifier("auto-capture-destination")
            } else {
                Label("Destination: Unfiled", systemImage: "tray")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted).lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto Capture destination: Unfiled")
                    .accessibilityIdentifier("auto-capture-destination")
            }
        }.padding(.horizontal, 16).padding(.vertical, 2).frame(minHeight: 32)
            .background(workspaceStyle == .bubble ? Color.clear : Palette.background)
            .overlay(alignment: .top) {
                if workspaceStyle == .classic { Rectangle().fill(Palette.line).frame(height: 1) }
            }
            .daBinTutorialAnchor(.captureDestination)
    }
}
