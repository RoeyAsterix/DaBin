import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

enum SettingsCategory: String, CaseIterable, Identifiable {
    case capture, buddy, appearance, access, storage, privacy
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .capture: return "tray"
        case .buddy: return "face.smiling"
        case .appearance: return "eye"
        case .access: return "keyboard"
        case .storage: return "archivebox"
        case .privacy: return "checkmark.shield"
        }
    }
    static func category(for target: DaBinTutorialTarget?) -> Self? {
        switch target {
        case .settingsTutorial: return .access
        case .robotHome: return .buddy
        case .recordControl, .automaticCapture: return .capture
        case .appearance: return .appearance
        case .notebookImport, .storageActions: return .storage
        default: return nil
        }
    }
}

@MainActor private struct CodexFileStorageSettings: View {
    @ObservedObject var sync: AIWorkSyncController
    let chooseTypes: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Filter imported Codex file types", isOn: Binding(get: { sync.nittyGrittyEnabled },
                                                     set: { sync.setNittyGrittyEnabled($0) }))
                .toggleStyle(.switch)
                .accessibilityIdentifier("settings-nitty-gritty-mode")
            Text("Choose which file types DaBin imports from each Codex project. Turn this off to import all eligible types again. DaBin remembers your choices.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if sync.nittyGrittyEnabled {
                Button("Choose project file types…", action: chooseTypes)
                    .buttonStyle(.link)
                    .accessibilityIdentifier("settings-codex-file-types")
            }
        }
    }
}

@MainActor
struct SettingsScreen: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @ObservedObject var state: AppState
    @ObservedObject var theme: ThemeSettings
    @ObservedObject private var updates: SoftwareUpdateService
    @ObservedObject private var robotPlacement: RobotPlacementSettings
    @ObservedObject private var autoCapture: AutoCaptureService
    @ObservedObject private var autoCaptureSettings: AutoCaptureSettings
    @ObservedObject private var workspaceZoom: WorkspaceZoomSettings
    @ObservedObject private var dayExportController: DayExportActionController
    private let suppliedExportDay: Date?
    private let exportContextIsWeekly: Bool
    private let exportContextAllowsTimelineActions: Bool
    private let tutorialTarget: DaBinTutorialTarget?
    private let tutorialBeat: WalkthroughBeat
    private let userCategory: Binding<SettingsCategory>?
    @State private var localCategory = SettingsCategory.capture
    private var selectedCategory: SettingsCategory {
        get { SettingsCategory.category(for: tutorialTarget) ?? userCategory?.wrappedValue ?? localCategory }
        nonmutating set {
            if let userCategory { userCategory.wrappedValue = newValue }
            else { localCategory = newValue }
        }
    }
    private let quitApplication: @MainActor () -> Void
    private let runTutorial: @MainActor () -> Void
    @State private var showPrivacyPolicy = false
    @State private var showAutoCaptureExplanation = false
    @State private var pendingCaptureChannel: AutoCaptureChannel = .clipboard
    @State private var showExcludedApplications = false
    @State private var codexImport: CodexImportPresentation?

    init(state: AppState, theme: ThemeSettings,
         quitApplication: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) },
         runTutorial: @escaping @MainActor () -> Void = {},
         dayExportController: DayExportActionController? = nil,
         exportDay: Date? = nil,
         exportContextIsWeekly: Bool = false,
         exportContextAllowsTimelineActions: Bool = true,
         tutorialTarget: DaBinTutorialTarget? = nil,
         tutorialBeat: WalkthroughBeat = .before,
         userCategory: Binding<SettingsCategory>? = nil) {
        self.state = state
        self.theme = theme
        self.quitApplication = quitApplication
        self.runTutorial = runTutorial
        self.dayExportController = dayExportController ?? .live()
        suppliedExportDay = exportDay
        self.exportContextIsWeekly = exportContextIsWeekly
        self.exportContextAllowsTimelineActions = exportContextAllowsTimelineActions
        self.tutorialTarget = tutorialTarget
        self.tutorialBeat = tutorialBeat
        self.userCategory = userCategory
        updates = state.updates
        robotPlacement = state.robotPlacement
        autoCapture = state.autoCapture
        autoCaptureSettings = state.autoCapture.settings
        workspaceZoom = state.workspaceZoom
    }

    private var selectedName: String {
        ThemePreset.allCases.first(where: { $0.hex == theme.selectedHex })?.name ?? "Custom"
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    settingsHeader.id("settings-top")
                    categoryTabs
                    if theme.workspaceStyle == .classic { Divider() }
                    categoryContent
                }
                .padding(18)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .onChange(of: selectedCategory) { _, _ in
                // When the tour changes category it scrolls to a specific control below.
                guard tutorialTarget == nil else { return }
                scroll.scrollTo("settings-top", anchor: .top)
            }
            .onChange(of: tutorialBeat) { _, beat in
                guard tutorialTarget == .appearance, state.workspaceWindowSizing != nil else { return }
                scroll.scrollTo(beat == .before ? "settings-appearance" : "settings-workspace-size", anchor: .top)
            }
            .onChange(of: tutorialTarget, initial: true) { _, target in
                guard SettingsCategory.category(for: target) != nil else { return }
                Task { @MainActor in
                    await Task.yield()
                    scroll.scrollTo(tutorialScrollID(for: target), anchor: .top)
                }
            }
        }
        .disabled(codexImport != nil)
        .allowsHitTesting(codexImport == nil)
        .accessibilityHidden(codexImport != nil)
        .overlay {
            if let codexImport {
                CodexImportPane(sync: state.aiWorkSync, projects: state.projectNames, request: codexImport) { destination in
                    closeCodexImport(codexImport, destination: destination)
                }
                .id(codexImport.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
            }
        }
        .sheet(isPresented: $showPrivacyPolicy) {
            PrivacyPolicySheet(dataFolder: state.store.root)
                .environment(\.daBinAccent, accent)
                .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
                .hoverTooltips()
        }
        .sheet(isPresented: $showAutoCaptureExplanation) {
            AutoCaptureExplanationSheet(channel: pendingCaptureChannel) {
                autoCaptureSettings.acknowledgePrivacyExplanation()
                showAutoCaptureExplanation = false
                let channel = pendingCaptureChannel
                DispatchQueue.main.async { enableCapture(channel) }
            } cancel: {
                showAutoCaptureExplanation = false
            }
            .environment(\.daBinAccent, accent)
            .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
            .hoverTooltips()
        }
        .sheet(isPresented: $showExcludedApplications) {
            ExcludedApplicationsSheet(settings: autoCaptureSettings)
                .environment(\.daBinAccent, accent)
                .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
                .hoverTooltips()
        }
        .daBinTextSize(theme.textSize)
        .onAppear { beginRequestedAutoCaptureSetup() }
        .onChange(of: state.autoCaptureSetupRequested) { _, requested in
            if requested { beginRequestedAutoCaptureSetup() }
        }
    }

    private func closeCodexImport(_ request: CodexImportPresentation, destination: String?) {
        guard codexImport?.id == request.id else { return }
        codexImport = nil
        guard let destination else {
            if request.returnsToPreviousView { state.back() }
            return
        }
        state.beginNavigation()
        defer { state.endNavigation() }
        guard state.navigateProject(destination) else { return }
        state.navigateWorkspaceMode(.collection)
        state.openLibrary()
        if state.aiWorkSync.syncing {
            state.status = AppStatusMessage(text: "Importing Codex files into \(destination)…", severity: .success)
        } else if state.aiWorkSync.connection?.paused == true {
            state.status = AppStatusMessage(text: "Project saved. Automatic Codex imports are paused.", severity: .success)
        }
    }

    private var settingsHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Settings").daBinFont(25, weight: .semibold, design: .rounded)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("settings-title")
            Spacer(minLength: 0)
            Button { state.back() } label: {
                Label("Back", systemImage: "arrow.left")
                    .daBinFont(14, weight: .medium)
                    .frame(minHeight: 32).contentShape(Rectangle())
            }.readerButtonStyle(.plain).foregroundStyle(Palette.foreground)
                .disabled(!state.canGoBack || state.isNavigationBlocked)
                .accessibilityIdentifier("settings-back")
                .buddyHelp("Return to the previous view")
        }.accessibilityElement(children: .contain)
    }

    private var categoryTabs: some View {
        ViewThatFits(in: .horizontal) {
            categoryGrid(columnCount: 3).frame(minWidth: max(320, theme.textSize.points(320)))
            categoryGrid(columnCount: 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-categories")
    }

    private func categoryGrid(columnCount: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount), spacing: 8) {
            ForEach(SettingsCategory.allCases) { category in
                let selected = selectedCategory == category
                Button {
                    guard !state.isNavigationBlocked, NSApp.modalWindow == nil,
                          !NSApp.windows.contains(where: { $0.isVisible && $0.sheetParent != nil }) else { return }
                    selectedCategory = category
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: category.symbol).font(.system(size: 15))
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Text(category.title).daBinFont(13).lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(selected ? Palette.foreground : Palette.muted)
                    .padding(.horizontal, theme.workspaceStyle.usesRoundedSurfaces ? 7 : 2)
                    .padding(.vertical, theme.workspaceStyle.usesRoundedSurfaces ? 4 : 0)
                    .background {
                        if theme.workspaceStyle.usesRoundedSurfaces {
                            DaBinBubbleSurface(tint: accent, role: .control, highlighted: selected)
                                .opacity(selected ? 1 : 0.65)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: theme.workspaceStyle.usesRoundedSurfaces ? 32 : 42)
                    .background {
                        if theme.workspaceStyle == .classic, selected {
                            RoundedRectangle(cornerRadius: 11).fill(Palette.surface)
                                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line, lineWidth: 1))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain)
                    .disabled(state.isNavigationBlocked || showPrivacyPolicy || showAutoCaptureExplanation || showExcludedApplications)
                    .accessibilityLabel(category.title)
                    .accessibilityValue(selected ? "Selected" : "Not selected")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityRemoveTraits(selected ? [] : .isSelected)
                    .accessibilityIdentifier("settings-tab-" + category.rawValue)
                    .daBinTutorialAnchor(.storageCategory, when: category == .storage)
            }
        }.accessibilityElement(children: .contain)
    }

    @ViewBuilder private var categoryContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch selectedCategory {
            case .capture:
                settingsCard { automaticCaptureSection }.id("settings-capture-content")
                settingsCard {
                    AIWorkSettingsSection(sync: state.aiWorkSync, projects: state.projectNames,
                        presentCodex: { codexImport = $0 }, returnFromFolderPicker: { state.back() }) { source in
                        state.searchEverything()
                        state.query = ""
                        state.searchAIWorkFilter.tool = source
                    }
                }
                settingsCard { ClipboardRetentionSettings(service: state.clipboardRetention, store: state.store) }
            case .buddy:
                settingsCard { robotHomeSection.daBinTutorialAnchor(.robotHome) }.id("settings-robot-home")
                settingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Quiet mode").daBinFont(22, weight: .semibold, design: .rounded)
                        Toggle("Quiet mode", isOn: Binding(
                            get: { state.quickAccessSettings.quietMode },
                            set: { state.quickAccessSettings.setQuietMode($0) }
                        ))
                        .toggleStyle(.switch).controlSize(.small).daBinFont(14)
                        Text("Open quickly and keep robot confirmations still.")
                            .daBinFont(12).foregroundStyle(Palette.muted)
                    }
                }
            case .appearance:
                settingsCard { appearanceSection }.id("settings-appearance")
                if let sizing = state.workspaceWindowSizing {
                    settingsCard { SettingsWorkspaceSize(sizing: sizing) }.id("settings-workspace-size")
                }
                settingsCard { themeColorSection }
            case .access:
                settingsCard { navigationSection }
                settingsCard { quickAccessSection }
                settingsCard { notificationSection }
                SettingsSoftwareUpdateSection(updates: updates)
                SettingsTutorialSection(runTutorial: runTutorial).id("settings-tutorial-content")
                settingsCard { SettingsQuitSection(quitApplication: quitApplication) }
            case .storage:
                settingsCard {
                    CodexFileStorageSettings(sync: state.aiWorkSync) {
                        state.aiWorkSync.projectPickerRequest = .settings
                        selectedCategory = .capture
                    }
                }.disabled(state.isNavigationBlocked)
                settingsCard { storageActions }
                settingsCard { localArchiveSection }
                settingsCard {
                    if tutorialTarget == .notebookImport {
                        WalkthroughNotebookImport(beat: tutorialBeat)
                    } else {
                        ReMarkableSettingsSection(sync: state.reMarkableSync, workspace: state.workspace,
                                                  projectNames: state.projectNames, showNotes: {
                            state.searchEverything()
                            state.query = ""
                            state.searchSource = "reMarkable"
                        })
                    }
                }.id("settings-notebooks")
            case .privacy:
                settingsCard { linkPreviewSection }
                settingsCard { privacySection }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-content-" + selectedCategory.rawValue)
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .padding(theme.workspaceStyle.usesRoundedSurfaces ? 8 : 18)
            .background {
                if theme.workspaceStyle == .classic {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface)
                }
            }
            .overlay {
                if theme.workspaceStyle == .classic {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line, lineWidth: 1)
                }
            }
    }

    private func informationBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "shield.lefthalf.filled").font(.system(size: 17)).accessibilityHidden(true)
            Text(text).daBinFont(14).fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(Palette.muted).frame(maxWidth: .infinity, alignment: .leading)
            .padding(theme.workspaceStyle.usesRoundedSurfaces ? 9 : 14)
            .background {
                if theme.workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
                else { RoundedRectangle(cornerRadius: 12).fill(Palette.soft) }
            }
    }

    private func tutorialScrollID(for target: DaBinTutorialTarget?) -> String {
        switch target {
        case .settingsTutorial: return "settings-tutorial-content"
        case .robotHome: return "settings-robot-home"
        case .recordControl, .automaticCapture: return "settings-capture-content"
        case .appearance: return "settings-appearance"
        case .notebookImport: return "settings-notebooks"
        case .storageActions: return "settings-storage-actions"
        default: return "settings-top"
        }
    }

    private var effectiveExportDay: Date { suppliedExportDay ?? BoardView.exportDay(for: state) }
    private var dayDocument: DayExportDocument { DayExportDocument.make(captures: state.store.captures, selectedDate: effectiveExportDay) }
    private var weekDocument: WeekExportDocument { WeekExportDocument.make(captures: state.store.captures, selectedDays: state.weeklyDays) }
    private func reportExport(_ result: DayExportSaveOutcome) {
        if case .failed(let message) = result { state.reportFailure(message) }
    }

    private var storageActions: some View {
        let hasDay = DayExportDocument.hasCaptures(captures: state.store.captures, selectedDate: effectiveExportDay)
        let hasWeek = WeekExportDocument.hasCaptures(captures: state.store.captures, selectedDays: state.weeklyDays)
        let archiveBusy = state.isArchiveOperationRunning || state.isImporting || state.removingCaptureID != nil
        return VStack(alignment: .leading, spacing: 8) {
            Text("Saved items & exports").daBinFont(22, weight: .semibold, design: .rounded)
            if exportContextIsWeekly {
                settingsAction("Search selected day", symbol: "calendar", id: "settings-search-day") { state.openSearch(day: state.weeklyActionDay) }
                settingsAction("Search selected week", symbol: "rectangle.stack", id: "settings-search-week") { state.openSearch(week: state.weeklyDays) }
                Divider()
            }
            if exportContextAllowsTimelineActions {
                Text("Capture history · text reports").daBinFont(14, weight: .semibold)
                TimelineTextReportScopeDisclosure()
                settingsAction("Copy day · \(effectiveExportDay.formatted(.dateTime.month(.abbreviated).day()))", symbol: "doc.on.doc", id: "settings-copy-day", disabled: !hasDay) { dayExportController.copy(dayDocument) }
                settingsAction("Export day · \(effectiveExportDay.formatted(.dateTime.month(.abbreviated).day()))…", symbol: "doc.badge.arrow.up", id: "settings-export-day", disabled: !hasDay) { reportExport(dayExportController.save(dayDocument)) }
                settingsAction("Copy selected week", symbol: "doc.on.doc.fill", id: "settings-copy-week", disabled: !hasWeek) { dayExportController.copy(weekDocument) }
                settingsAction("Export selected week…", symbol: "square.and.arrow.up", id: "settings-export-week", disabled: !hasWeek) { reportExport(dayExportController.save(weekDocument)) }
                if let feedback = dayExportController.visibleFeedback {
                    Label(feedback.message, systemImage: feedback.symbol)
                        .daBinFont(13).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-export-feedback")
                }
                Divider()
            }
            settingsAction("Manage projects…", symbol: "folder", id: "settings-manage-projects") { state.presentProjectManagement() }
            settingsAction("Archived cards…", symbol: "archivebox", id: "settings-archived-cards") { state.presentArchivedCards() }
            settingsAction("Recently Deleted", symbol: "trash", id: "settings-recently-deleted") { state.showTrash() }
            settingsAction("Back up archive…", symbol: "externaldrive", id: "settings-backup-archive", disabled: archiveBusy) { state.exportArchiveBackup() }
                .daBinTutorialAnchor(.storageActions)
                .id("settings-storage-actions")
            settingsAction("Restore archive backup…", symbol: "tray.and.arrow.up", id: "settings-restore-archive", disabled: archiveBusy) { state.restoreArchiveBackup() }
        }
        .disabled(state.isNavigationBlocked)
    }

    private func settingsAction(_ title: String, symbol: String, id: String, disabled: Bool = false,
                                action: @escaping @MainActor () -> Void) -> some View {
        Button {
            guard !disabled, !state.isNavigationBlocked, NSApp.modalWindow == nil,
                  !NSApp.windows.contains(where: { $0.isVisible && $0.sheetParent != nil }) else { return }
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15)).frame(width: 20).accessibilityHidden(true)
                Text(title).daBinFont(14).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Palette.muted).accessibilityHidden(true)
            }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(accent).disabled(disabled)
            .accessibilityLabel(title).accessibilityIdentifier(id)
    }

    private var navigationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Navigation and zoom", systemImage: "arrow.left.arrow.right")
                .daBinFont(22, weight: .semibold, design: .rounded)
            Toggle(isOn: $workspaceZoom.isZoomEnabled) {
                Text("Enable zoom").frame(maxWidth: .infinity, alignment: .leading)
            }
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Enable zoom")
                .accessibilityIdentifier("settings-enable-zoom")
            Text("Zoom into image and PDF previews. You can still scroll and turn PDF pages with zoom off.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle(isOn: $workspaceZoom.isEnabled) {
                Text("Workspace zoom").frame(maxWidth: .infinity, alignment: .leading)
            }
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Workspace zoom")
                .disabled(!workspaceZoom.isZoomEnabled)
                .accessibilityIdentifier("settings-workspace-zoom")
            Text("Also allow the workspace cards and text to zoom.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $workspaceZoom.resizeWindowWithZoom) {
                Text("Resize window with zoom").frame(maxWidth: .infinity, alignment: .leading)
            }
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Resize window with zoom")
                .disabled(!workspaceZoom.isZoomEnabled)
                .accessibilityIdentifier("settings-workspace-resize")
            Text("Make room for workspace and preview zoom. Expanded windows keep their size.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text("Pinch or use ⌘+ and ⌘− in the workspace. Reset with ⌘0.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle(isOn: $workspaceZoom.trackpadNavigationEnabled) {
                Text("Trackpad Back and Forward").frame(maxWidth: .infinity, alignment: .leading)
            }
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Trackpad Back and Forward")
                .accessibilityIdentifier("settings-trackpad-navigation")
            Text("Use your Mac's page-swipe gesture to revisit views.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }.daBinFont(14)
    }

    private var automaticCaptureSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Auto capture", systemImage: "tray")
                .daBinFont(22, weight: .semibold, design: .rounded)
                .accessibilityAddTraits(.isHeader)
            if tutorialTarget == .recordControl, tutorialBeat == .result {
                let example = WalkthroughExample(step: .automation, beat: .result)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Sample captures").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                    Label(example.copiedFile.title, systemImage: "doc.richtext")
                    Label(example.screenshot.title, systemImage: "photo")
                }
                .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(Palette.soft, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine).accessibilityIdentifier("tutorial-automatic-receipts")
                .daBinTutorialAnchor(.demonstrationDestination)
            }
            informationBanner("Optional sources. Existing content is never imported when enabling or resuming.")
            Toggle(isOn: Binding(
                get: { tutorialTarget == .recordControl ? tutorialBeat != .before : autoCaptureSettings.isClipboardEnabled },
                set: { if tutorialTarget == nil { requestCapture(.clipboard, enabled: $0) } }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Clipboard").daBinFont(14, weight: .semibold)
                    Text("Save future copied text, links, images and files.")
                        .daBinFont(12).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Clipboard")
            .accessibilityHint("Save future copied text, links, images and files.")
            .accessibilityIdentifier("settings-capture-clipboard")
            .daBinTutorialAnchor(.automaticCapture)
            Toggle(isOn: Binding(
                get: { tutorialTarget == .recordControl ? tutorialBeat != .before : autoCaptureSettings.isScreenshotsEnabled },
                set: { if tutorialTarget == nil { requestCapture(.screenshots, enabled: $0) } }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Screenshots").daBinFont(14, weight: .semibold)
                    Text("Save new images from the screenshot folder you choose.")
                        .daBinFont(12).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Screenshots")
            .accessibilityHint("Save new images from the screenshot folder you choose.")
            .accessibilityIdentifier("settings-capture-screenshots")
            if tutorialTarget != .recordControl {
                HStack(spacing: 7) {
                    Circle().fill(autoCaptureStatusColor).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(autoCaptureStatusText).daBinFont(12, weight: .medium)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if autoCaptureSettings.isScreenshotsEnabled {
                    HStack(spacing: 8) {
                        if let folder = autoCaptureSettings.screenshotFolderDisplayName {
                            Label(folder, systemImage: "folder")
                                .daBinFont(12).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        Button {
                            chooseScreenshotFolder(enableAfterSelection: false)
                        } label: {
                            Text(needsScreenshotPermission ? "Choose screenshot folder…" : "Change folder…")
                                .frame(minHeight: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).daBinFont(14).foregroundStyle(accent)
                    }
                }
                if autoCaptureSettings.isEnabled {
                    Button {
                        autoCapture.setPaused(!autoCaptureSettings.isPaused)
                    } label: {
                        Text(autoCaptureSettings.isPaused ? "Resume capture" : "Pause capture")
                            .frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).daBinFont(13, weight: .medium).foregroundStyle(accent)
                    .buddyHelp("Pause or resume your selected capture sources together")
                }
                Button { showExcludedApplications = true } label: {
                    Text("Excluded applications…").frame(minHeight: 32).contentShape(Rectangle())
                }
                    .buttonStyle(.plain).daBinFont(14).foregroundStyle(accent)
                Text("Existing clipboard contents and screenshots are never imported when capture starts. DaBin and common password managers are excluded by default. Captures stay in your local archive. Both are off until you turn them on.")
                    .daBinFont(12).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Appearance").daBinFont(22, weight: .semibold, design: .rounded)
                .daBinTutorialAnchor(.appearance)
            SettingsControlRowLayout {
                Text("Workspace style").daBinFont(14).accessibilityHidden(true)
                Picker("Workspace style", selection: Binding(get: { theme.workspaceStyle }, set: { theme.setWorkspaceStyle($0) })) {
                    ForEach(theme.availableWorkspaceStyles) { style in Text(style.title).tag(style) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityLabel("Workspace style")
                .accessibilityIdentifier("settings-workspace-style")
            }.frame(minHeight: 28)
            SettingsControlRowLayout {
                Text("Font size").daBinFont(14).accessibilityHidden(true)
                Picker("Font size", selection: Binding(get: { theme.textSize }, set: { theme.setTextSize($0) })) {
                    ForEach(DaBinTextSize.allCases) { size in Text("\(size.rawValue)%").tag(size) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityLabel("Font size")
                .accessibilityIdentifier("settings-font-size")
            }.frame(minHeight: 28)
            Toggle(isOn: Binding(get: { theme.darkModeEnabled }, set: { theme.setDarkMode($0) })) {
                Text("Dark mode").daBinFont(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).frame(minHeight: 28)
            .accessibilityLabel("Dark mode")
            .accessibilityHint("Switches DaBin between dark and light appearance")
            Toggle(isOn: Binding(get: { theme.showTooltips }, set: { theme.setShowTooltips($0) })) {
                Text("Show tooltips").daBinFont(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).frame(minHeight: 28)
            .accessibilityLabel("Show tooltips")
            .accessibilityIdentifier("settings-show-tooltips")
            .accessibilityHint("Shows names when hovering over icons; accessibility labels are always available")
            Text("Show helpful labels when hovering over controls. Turn off to hide them; accessibility labels stay available.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Transparency").daBinFont(14)
                    Spacer()
                    Text("\(Int((theme.boardOpacity * 100).rounded()))% opacity")
                        .daBinFont(12).monospacedDigit().foregroundStyle(Palette.muted)
                }
                Slider(value: Binding(
                    get: { theme.boardOpacity },
                    set: { theme.setBoardOpacity($0) }
                ), in: ThemeSettings.minimumBoardOpacity...ThemeSettings.maximumBoardOpacity, step: 0.05) {
                    Text("Background opacity")
                } minimumValueLabel: {
                    Image(systemName: "circle.dotted").accessibilityLabel("More transparent")
                } maximumValueLabel: {
                    Image(systemName: "circle.fill").accessibilityLabel("More solid")
                }
                .controlSize(.small)
                .accessibilityValue("\(Int((theme.boardOpacity * 100).rounded())) percent opaque")
                if reduceTransparency || colorSchemeContrast == .increased {
                    Text("macOS accessibility contrast or transparency settings are using a solid background. Your opacity preference is kept.")
                        .daBinFont(12)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Lower opacity lets the desktop show through and can make text harder to read. Cards and navigation stay solid.")
                    .daBinFont(14).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if theme.boardOpacity < 1 {
                    Button { theme.setBoardOpacity(1) } label: {
                        Label("Use solid background", systemImage: "circle.fill")
                            .frame(minHeight: 32).contentShape(Rectangle())
                    }
                        .buttonStyle(.plain).daBinFont(14).foregroundStyle(accent)
                        .accessibilityIdentifier("settings-solid-background")
                }
            }
        }
    }

    private var themeColorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Theme color").daBinFont(22, weight: .semibold, design: .rounded)
                Spacer()
                Text(selectedName).daBinFont(14).foregroundStyle(Palette.muted)
            }
            HStack(spacing: 8) {
                ForEach(ThemePreset.allCases) { preset in
                    let selected = theme.selectedHex == preset.hex
                    Button { theme.select(preset) } label: {
                        Circle().fill(preset.swatch)
                            .padding(4)
                            .overlay {
                                Circle().strokeBorder(selected ? accent : .clear, lineWidth: 2)
                            }
                            .frame(width: 28, height: 28)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .buddyHelp(preset.name)
                    .accessibilityLabel("\(preset.name) theme")
                    .accessibilityValue(selected ? "Selected" : "Not selected")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityRemoveTraits(selected ? [] : .isSelected)
                }
            }
            HStack(spacing: 8) {
                ColorPicker("Custom color", selection: Binding(get: { theme.selection }, set: { theme.setColor($0) }), supportsOpacity: false)
                    .daBinFont(14).controlSize(.small)
                    .accessibilityLabel("Custom theme color")
                Button { theme.select(.purple) } label: {
                    Text("Reset").frame(minHeight: 32).contentShape(Rectangle())
                }
                    .daBinFont(14).buttonStyle(.plain).foregroundStyle(accent)
                    .disabled(theme.selectedHex == ThemeSettings.defaultHex)
                    .buddyHelp("Reset theme color to Purple")
            }
        }
    }

    private var localArchiveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Local archive").daBinFont(22, weight: .semibold, design: .rounded)
            Text("Saved on this Mac, organized by year, month and day. Images, PDFs and supported text documents are made searchable on this Mac; recognized text is never sent to a service.")
                .daBinFont(14).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { localArchiveActions }
                VStack(alignment: .leading, spacing: 8) { localArchiveActions }
            }
            .buttonStyle(.plain).daBinFont(14).foregroundStyle(accent)
            if let index = state.contentIndex, index.isBusy {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(index.pendingCount == 1
                         ? "Making 1 capture searchable…"
                         : "Making \(index.pendingCount) captures searchable…")
                }
                .daBinFont(12).foregroundStyle(Palette.muted)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var linkPreviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Fetch link previews", isOn: Binding(get: { state.previews.enabled }, set: { state.setLinkPreviews($0) }))
                .toggleStyle(.switch).controlSize(.small).daBinFont(22, weight: .semibold, design: .rounded)
            Text("Off by default. Turning this on contacts websites for earlier manually saved links that need previews and for new manual links. Websites receive the requested URL and your IP address. Automatically captured links never fetch previews. Links still save without previews. Turn it off to stop further preview requests.")
                .daBinFont(14).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Privacy & your data").daBinFont(22, weight: .semibold, design: .rounded)
            Text("DaBin has no account or developer analytics. Your captures stay in your local archive until you remove them.")
                .daBinFont(14).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Button { showPrivacyPolicy = true } label: {
                Label("Privacy policy & data controls", systemImage: "hand.raised")
                    .frame(minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).daBinFont(14).foregroundStyle(accent)
            if let url = PrivacyInformation.configuredURL(for: PrivacyInformation.supportURLKey) {
                Link(destination: url) {
                    Text("Contact & support").frame(minHeight: 32).contentShape(Rectangle())
                }
                    .daBinFont(14).foregroundStyle(accent)
            }
        }
    }

    private var notificationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notifications").daBinFont(22, weight: .semibold, design: .rounded)
            Text(state.reminders.visibleStatus ?? "Permission is requested when you first save a reminder. Alerts keep capture contents private.")
                .daBinFont(14).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-reminder-feedback")
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
            } label: {
                Text("Open notification settings").frame(minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).daBinFont(14).foregroundStyle(accent)
        }
    }

    private var robotHomeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Where DaBin appears").daBinFont(22, weight: .semibold, design: .rounded)
            Text("Robot home").daBinFont(14)
            ViewThatFits(in: .horizontal) {
                robotHomePicker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                DaBinChoiceMenu("Robot home", heading: .robot, selection: robotHomeSelection,
                                values: RobotHome.allCases, showsTitle: false, name: \.title)
                    .labelsHidden().accessibilityLabel("Robot home")
                    .accessibilityIdentifier("settings-robot-home")
                    .accessibilityHint("Choose corners, the camera island, or both approach locations")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(robotHomeDescription)
                .daBinFont(14).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 4)
            Text("External display corner").daBinFont(14)
            DaBinChoiceMenu("External display corner", heading: .corner, selection: Binding(
                get: { robotPlacement.externalCorner },
                set: { robotPlacement.setExternalCorner($0) }
            ), values: ScreenCorner.allCases, showsTitle: false, name: \.title)
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("External display corner")
            .accessibilityIdentifier("settings-external-robot-corner")
            Text("Used on external displays for the robot, capture feedback and reminders. It is also the fallback when Camera island is selected on a Mac without one.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Text("Drop onto the robot, or hover over it and press ⌃V or ⌘V. Click opens DaBin.")
                .daBinFont(14).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var robotHomeSelection: Binding<RobotHome> {
        Binding(get: { robotPlacement.home }, set: { robotPlacement.setHome($0) })
    }

    private var robotHomeOptions: some View {
        ForEach(RobotHome.allCases) { home in Text(home.title).tag(home) }
    }

    private var robotHomePicker: some View {
        Picker("Robot home", selection: robotHomeSelection) { robotHomeOptions }
        .labelsHidden()
        .accessibilityLabel("Robot home")
        .accessibilityIdentifier("settings-robot-home")
        .accessibilityHint("Choose corners, the camera island, or both approach locations")
    }

    @ViewBuilder
    private var localArchiveActions: some View {
        Button { state.showArchiveFolder() } label: {
            Label("Open local archive", systemImage: "folder")
                .frame(minHeight: 32).contentShape(Rectangle())
        }.accessibilityIdentifier("settings-open-local-archive")
        if let index = state.contentIndex {
            Button { state.rebuildContentIndex() } label: {
                Label("Rebuild text search", systemImage: "arrow.clockwise")
                    .frame(minHeight: 32).contentShape(Rectangle())
            }
            .disabled(index.isBusy)
            .buddyHelp(index.isBusy ? "Local text search is already running" : "Recognize text in saved images and documents again")
        }
    }

    private var needsScreenshotPermission: Bool {
        guard autoCaptureSettings.isScreenshotsEnabled else { return false }
        switch autoCapture.screenshotStatus {
        case .permissionRequired, .permissionRevoked: return true
        default: return autoCaptureSettings.screenshotFolderBookmark == nil
        }
    }

    private var autoCaptureStatusText: String {
        if case .sourceApplicationExcluded(let name) = autoCaptureSettings.status {
            return "\(autoCapture.overallStatusText) · skipping \(name)"
        }
        return autoCapture.overallStatusText
    }

    private var autoCaptureStatusColor: Color {
        if needsScreenshotPermission && !autoCaptureSettings.isPaused { return .orange }
        switch autoCaptureSettings.status {
        case .monitoring, .sourceApplicationExcluded: return accent
        case .paused: return .orange
        case .permissionRequired, .permissionRevoked, .failed: return Palette.task
        case .disabled, .ready: return Palette.muted
        }
    }

    private func chooseScreenshotFolder(enableAfterSelection: Bool) {
        let panel = NSOpenPanel()
        panel.title = "Choose Screenshot Folder"
        panel.message = "Choose the folder selected in macOS Screenshot Options. DaBin treats new image files there as screenshots, so use a dedicated screenshot folder."
        panel.prompt = "Choose Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try autoCapture.authorizeScreenshotFolder(url)
            if enableAfterSelection {
                autoCaptureSettings.acknowledgePrivacyExplanation()
                autoCapture.setScreenshotsEnabled(true)
            }
        } catch {
            state.reportFailure("Could not authorize the screenshot folder: \(error.localizedDescription)")
        }
    }

    private func beginRequestedAutoCaptureSetup() {
        // Opening setup shows the two independent choices; it never selects a
        // source or requests folder access on the user's behalf.
        if state.consumeAutoCaptureSetupRequest() { selectedCategory = .capture }
    }

    private func requestCapture(_ channel: AutoCaptureChannel, enabled: Bool) {
        guard enabled else {
            switch channel {
            case .clipboard: autoCapture.setClipboardEnabled(false)
            case .screenshots: autoCapture.setScreenshotsEnabled(false)
            }
            return
        }
        if !autoCaptureSettings.hasAcknowledgedPrivacyExplanation {
            pendingCaptureChannel = channel
            showAutoCaptureExplanation = true
        } else {
            enableCapture(channel)
        }
    }

    private func enableCapture(_ channel: AutoCaptureChannel) {
        switch channel {
        case .clipboard:
            autoCapture.setClipboardEnabled(true)
        case .screenshots:
            if autoCaptureSettings.screenshotFolderBookmark == nil || needsScreenshotPermission {
                chooseScreenshotFolder(enableAfterSelection: true)
            } else {
                autoCapture.setScreenshotsEnabled(true)
            }
        }
    }

    private var quickAccessSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick access").daBinFont(22, weight: .semibold, design: .rounded)
            Toggle("Global shortcuts", isOn: Binding(
                get: { state.quickAccessSettings.isEnabled },
                set: { state.quickAccessSettings.setEnabled($0) }
            ))
            .toggleStyle(.switch).controlSize(.small).daBinFont(14)
            Text("Search and clipboard keys").daBinFont(14)
            DaBinChoiceMenu("Search and clipboard keys", heading: .shortcut, selection: Binding(
                get: { state.quickAccessSettings.shortcutStyle },
                set: { state.quickAccessSettings.setShortcutStyle($0) }
            ), values: GlobalShortcutStyle.allCases, showsTitle: false, name: \.title)
            .daBinFont(14).controlSize(.small)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Search and clipboard keys")
            Text("Search: \(state.quickAccessSettings.shortcutStyle.searchLabel) · Save clipboard: \(state.quickAccessSettings.shortcutStyle.captureLabel)")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(ConfigurableShortcutAction.allCases) { action in
                SettingsControlRowLayout {
                    Text(action.title).daBinFont(13)
                        .fixedSize(horizontal: true, vertical: false)
                    HStack(spacing: 8) {
                        ShortcutRecorderControl(
                            shortcut: state.quickAccessSettings.binding(for: action),
                            actionTitle: action.title,
                            identifier: action == .fullScreen ? "settings-shortcut-full-screen" : "settings-shortcut-recording",
                            onCommit: { state.quickAccessSettings.setShortcut($0, for: action) },
                            onEditingChanged: {
                                state.quickAccessSettings.isEditingShortcut = $0
                                if $0 { state.quickAccessSettings.shortcutEditError = nil }
                            },
                            onInvalidKey: {
                                state.quickAccessSettings.shortcutEditError = "Use a key with Command, Control or Option. Esc cancels."
                            }
                        ).frame(width: 126, height: 32)
                        Button {
                            _ = state.quickAccessSettings.setShortcut(nil, for: action)
                        } label: {
                            Image(systemName: "xmark.circle").frame(width: 32, height: 32)
                        }.buttonStyle(.plain).foregroundStyle(Palette.muted)
                            .disabled(state.quickAccessSettings.binding(for: action) == nil)
                            .accessibilityLabel("Disable \(action.title.lowercased()) shortcut")
                            .accessibilityIdentifier(action == .fullScreen ? "settings-shortcut-disable-full-screen" : "settings-shortcut-disable-recording")
                            .buddyHelp("Disable this shortcut")
                    }
                }
            }
            Text("Click a shortcut and press your new keys. Esc cancels. Full screen expands or restores the window. Recording uses your selected capture sources.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button { state.quickAccessSettings.resetActionShortcuts() } label: {
                Text("Reset these shortcuts").frame(minHeight: 32).contentShape(Rectangle())
            }
                .daBinFont(12).buttonStyle(.plain).foregroundStyle(accent)
                .accessibilityIdentifier("settings-shortcut-reset-actions")
            if let error = state.quickAccessSettings.shortcutEditError {
                Text(error).daBinFont(12).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-shortcut-edit-error")
            }
            if let error = state.quickAccessSettings.registrationError {
                Text(error).daBinFont(12).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true)
            }

        }
    }

    private var robotHomeDescription: String {
        switch robotPlacement.home {
        case .corners:
            return "Approach a corner on your built-in screen, or the chosen corner on an external display. Capture feedback and reminders use corners too."
        case .cameraIsland:
            if NSScreen.screens.contains(where: { CornerGeometry.cameraIslandRect(on: $0) != nil }) {
                return "Approach the camera island to meet DaBin. Capture feedback and reminders use the island too; external displays use your chosen corner."
            }
            return "No camera island is detected, so DaBin uses your chosen fallback corner. Your island preference is kept."
        case .both:
            return "Approach the camera island or a built-in screen corner. DaBin appears where you approach. External displays use your chosen corner."
        }
    }
}

/// Align the trailing edges of native settings controls and move a control below
/// its label when the pair no longer fits, retaining the same focused control.
private struct SettingsControlRowLayout: Layout {
    private let horizontalSpacing: CGFloat = 8
    private let verticalSpacing: CGFloat = 6

    private func metrics(width: CGFloat?, subviews: Subviews) -> (width: CGFloat, title: CGSize, controls: CGSize, stacked: Bool) {
        let title = subviews[0].sizeThatFits(.unspecified)
        let controls = subviews[1].sizeThatFits(.unspecified)
        let requiredWidth = title.width + horizontalSpacing + controls.width
        let availableWidth = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? requiredWidth
        return (availableWidth, title, controls, availableWidth < max(280, requiredWidth))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let row = metrics(width: proposal.width, subviews: subviews)
        return CGSize(width: row.width, height: row.stacked
            ? row.title.height + verticalSpacing + row.controls.height
            : max(row.title.height, row.controls.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let row = metrics(width: bounds.width, subviews: subviews)
        let titleY = row.stacked ? bounds.minY : bounds.midY - row.title.height / 2
        let controlsX = row.stacked ? bounds.minX : bounds.maxX - row.controls.width
        let controlsY = row.stacked ? bounds.minY + row.title.height + verticalSpacing : bounds.midY - row.controls.height / 2
        subviews[0].place(at: CGPoint(x: bounds.minX, y: titleY), anchor: .topLeading,
                          proposal: ProposedViewSize(row.title))
        subviews[1].place(at: CGPoint(x: controlsX, y: controlsY), anchor: .topLeading,
                          proposal: ProposedViewSize(row.controls))
    }
}

@MainActor
private struct SettingsTutorialSection: View {
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.daBinAccent) private var accent
    let runTutorial: @MainActor () -> Void

    var body: some View {
        Button(action: runTutorial) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Run tutorial")
                        .daBinFont(15, weight: .semibold, design: .rounded)
                    Text("Follow DaBin on a print job. See a proof become a task and find the client’s words in a voice caption.")
                        .daBinFont(12)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
            }
            .padding(11)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .background {
            if style.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
            else {
                RoundedRectangle(cornerRadius: 12).fill(Palette.background)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 0.75) }
            }
        }
        .accessibilityLabel("Run DaBin tutorial")
        .accessibilityHint("Shows an animated guide over the real DaBin interface")
        .accessibilityIdentifier("settings-run-tutorial")
        .buddyHelp("Learn DaBin with the robot")
        .daBinTutorialAnchor(.settingsTutorial)
    }
}

@MainActor
struct SettingsSoftwareUpdateSection: View {
    @Environment(\.daBinWorkspaceStyle) private var style
    static let title = "Get updates"
    static let accessibilityIdentifier = "settings-software-updates"
    static let checkAccessibilityLabel = "Check for DaBin updates"
    static let installAccessibilityLabel = "Download and install the DaBin update"
    static let releaseAccessibilityLabel = "View the latest DaBin release on GitHub"

    @Environment(\.daBinAccent) private var accent
    @ObservedObject var updates: SoftwareUpdateService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(Self.title)
                    .daBinFont(16, weight: .semibold, design: .rounded)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(updates.versionLabel)
                    .daBinFont(12)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .accessibilityLabel("Installed version, \(updates.versionLabel)")
            }

            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(updates.message)
                    .daBinFont(14)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Update status: \(updates.message)")
            }

            if updates.isDirectChannel {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { updateButtons }
                    VStack(alignment: .leading, spacing: 7) { updateButtons }
                }
                if let release = updates.releasePageURL {
                    Link(destination: release) {
                        Label("Latest release on GitHub", systemImage: "arrow.up.right.square")
                            .frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .daBinFont(12, weight: .medium)
                    .foregroundStyle(accent)
                    .accessibilityLabel(Self.releaseAccessibilityLabel)
                    .buddyHelp("Open the latest DaBin release on GitHub")
                }
            }
        }
        .padding(11)
        .background {
            if style.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
            else {
                RoundedRectangle(cornerRadius: 12).fill(Palette.background)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 0.75) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(Self.accessibilityIdentifier)
    }

    @ViewBuilder
    private var updateButtons: some View {
        Button {
            updates.checkForUpdates()
        } label: {
            Text(updates.phase == .checking ? "Checking…" : "Check for updates")
                .frame(minHeight: 32).contentShape(Rectangle())
        }
        .readerButtonStyle(.bordered)
        .controlSize(.small)
        .disabled(!updates.canCheck)
        .accessibilityLabel(Self.checkAccessibilityLabel)
        .accessibilityHint("Checks DaBin’s official GitHub release feed")
        .buddyHelp("Check GitHub for a newer DaBin release")

        if updates.canInstall {
            Button { updates.downloadAndInstall() } label: {
                Text("Download & install").frame(minHeight: 32).contentShape(Rectangle())
            }
                .readerButtonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel(Self.installAccessibilityLabel)
                .accessibilityHint("Downloads, verifies, and opens the DaBin updater")
                .buddyHelp("Download and install this verified DaBin update")
        }

        if updates.isBusy {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(updates.phase == .checking ? "Checking for updates" : "Downloading update")
        }
    }

    private var statusColor: Color {
        switch updates.phase {
        case .updateAvailable: return accent
        case .installerOpened, .upToDate: return .green
        case .failed: return Palette.task
        case .checking, .downloading: return accent
        case .idle, .storeManaged: return Palette.muted
        }
    }
}

@MainActor
struct SettingsQuitSection: View {
    static let buttonTitle = "Quit DaBin"
    static let accessibilityLabel = "Quit DaBin completely"
    static let accessibilityHint = "Stops Auto Capture and closes DaBin so it is no longer running in the background"

    let quitApplication: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Application").daBinFont(16, weight: .semibold, design: .rounded)
            Text("Quit DaBin to stop Auto Capture and remove the robot from every screen. Your local archive and saved reminders remain available when you open DaBin again.")
                .daBinFont(14).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button(role: .destructive, action: quitApplication) {
                Label(Self.buttonTitle, systemImage: "power")
                    .frame(minHeight: 32).contentShape(Rectangle())
            }
            .readerButtonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(Self.accessibilityLabel)
            .accessibilityHint(Self.accessibilityHint)
            .accessibilityIdentifier("settings-quit-dabin")
            .buddyHelp("Quit DaBin completely")
        }
    }
}

private enum AutoCaptureChannel {
    case clipboard
    case screenshots
}

@MainActor
private struct AutoCaptureExplanationSheet: View {
    @Environment(\.daBinAccent) private var accent
    let channel: AutoCaptureChannel
    let continueAction: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 28)).foregroundStyle(accent).accessibilityHidden(true)
            Text(channel == .clipboard ? "Turn on clipboard capture?" : "Turn on screenshot capture?")
                .daBinFont(21, weight: .semibold, design: .rounded)
            Text(channel == .clipboard
                 ? "DaBin will save future copied text, links, images and files. It will not import what is already on your clipboard. Screenshot capture stays as you set it."
                 : "DaBin will save new images from a folder you choose. Existing files will not be imported. Clipboard capture stays as you set it.")
                .daBinFont(14).fixedSize(horizontal: false, vertical: true)
            Label("Everything is stored only in DaBin’s local archive on this Mac.", systemImage: "lock.fill")
                .daBinFont(13, weight: .medium).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(channel == .clipboard
                 ? "DaBin and common password managers are excluded by default. You can add exclusions or pause capture at any time. No folder access is needed."
                 : "Choose the folder set in macOS Screenshot Options. DaBin treats new images there as screenshots, so use a dedicated folder. You can pause capture at any time.")
                .daBinFont(14).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not now", action: cancel).readerButtonStyle(.automatic).keyboardShortcut(.cancelAction)
                Spacer()
                Button(channel == .clipboard ? "Turn on clipboard capture" : "Choose screenshot folder…", action: continueAction)
                    .readerButtonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 390)
    }
}

@MainActor
private struct ExcludedApplicationsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var settings: AutoCaptureSettings

    private var ownBundleIdentifier: String { Bundle.main.bundleIdentifier ?? "com.dabin.mac" }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Excluded applications")
                    .daBinFont(20, weight: .semibold, design: .rounded)
                Spacer()
                Button("Done") { dismiss() }.readerButtonStyle(.automatic).keyboardShortcut(.defaultAction)
            }
            Text("DaBin consumes clipboard changes from these apps without reading their contents.")
                .daBinFont(14).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(settings.excludedBundleIdentifiers.sorted(), id: \.self) { identifier in
                        HStack(spacing: 9) {
                            Image(systemName: identifier == ownBundleIdentifier ? "shippingbox.fill" : "lock.app.dashed")
                                .foregroundStyle(accent).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(applicationName(for: identifier)).daBinFont(13, weight: .medium)
                                Text(identifier).daBinFont(11).foregroundStyle(Palette.muted)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 6)
                            if identifier == ownBundleIdentifier {
                                Text("Always").daBinFont(11).foregroundStyle(Palette.muted)
                            } else {
                                Button {
                                    settings.setApplication(bundleIdentifier: identifier, excluded: false)
                                } label: {
                                    Image(systemName: "minus.circle").frame(width: 26, height: 26)
                                }
                                .buttonStyle(.plain).buddyHelp("Remove exclusion")
                                .accessibilityLabel("Remove \(applicationName(for: identifier)) from excluded applications")
                            }
                        }
                        .padding(.vertical, 7)
                        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 0.5) }
                    }
                }
            }
            HStack {
                Button("Add application…", action: addApplication)
                    .buttonStyle(.plain).foregroundStyle(accent)
                Spacer()
                Button("Restore defaults") {
                    settings.replaceExcludedBundleIdentifiers(with: AutoCaptureSettings.defaultExcludedBundleIdentifiers)
                }
                .buttonStyle(.plain).foregroundStyle(accent)
            }
            .daBinFont(13, weight: .medium)
        }
        .padding(18).frame(width: 430, height: 420)
    }

    private func addApplication() {
        let panel = NSOpenPanel()
        panel.title = "Exclude an Application"
        panel.message = "Choose an app whose clipboard changes DaBin should ignore."
        panel.prompt = "Exclude"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url,
              let identifier = Bundle(url: url)?.bundleIdentifier else { return }
        settings.setApplication(bundleIdentifier: identifier, excluded: true)
    }

    private func applicationName(for identifier: String) -> String {
        if identifier == ownBundleIdentifier { return "DaBin" }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
           let value = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleName") as? String {
            return value
        }
        return identifier.split(separator: ".").last.map(String.init) ?? identifier
    }
}

/// Key capture exists only while this explicit Settings control owns focus.
/// DaBin's global hotkeys remain suspended until the recorded key is released.
struct ShortcutRecorderControl: NSViewRepresentable {
    let shortcut: GlobalShortcutBinding?
    let actionTitle: String
    let identifier: String
    let onCommit: (GlobalShortcutBinding?) -> Bool
    let onEditingChanged: (Bool) -> Void
    let onInvalidKey: () -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton(frame: .zero)
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.displayTitle = shortcut?.label ?? "Set shortcut"
        button.actionTitle = actionTitle
        button.setAccessibilityIdentifier(identifier)
        button.onCommit = onCommit
        button.onEditingChanged = onEditingChanged
        button.onInvalidKey = onInvalidKey
        button.refreshTitle()
    }

    static func dismantleNSView(_ button: ShortcutRecorderButton, coordinator: ()) {
        button.cancelRecording()
    }
}

@MainActor
final class ShortcutRecorderButton: NSButton {
    var displayTitle = "Set shortcut"
    var actionTitle = "Shortcut"
    var onCommit: ((GlobalShortcutBinding?) -> Bool)?
    var onEditingChanged: ((Bool) -> Void)?
    var onInvalidKey: (() -> Void)?
    private(set) var isRecording = false
    private var pendingReleaseKey: UInt16?
    private var monitor: Any?
    private var keyWindowObserver: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { true }
    // Shortcut entry is a form input, so it belongs to the native key loop
    // even when macOS limits ordinary button navigation to text fields.
    override var canBecomeKeyView: Bool {
        isEnabled && !isHiddenOrHasHiddenAncestor && window != nil
    }
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: max(126, size.width), height: max(32, size.height))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureButton()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureButton()
    }

    private func configureButton() {
        bezelStyle = .rounded
        controlSize = .small
        font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        target = self
        action = #selector(beginRecording)
        setAccessibilityHelp("Click and press a shortcut. Escape cancels; Delete clears it.")
        refreshTitle()
    }

    func refreshTitle() {
        title = isRecording ? (pendingReleaseKey == nil ? "Press shortcut…" : "Release keys…") : displayTitle
        setAccessibilityLabel("\(actionTitle) shortcut, \(title)")
    }

    @objc func beginRecording() {
        guard !isRecording, let window, window.isKeyWindow,
              window.makeFirstResponder(self) else { return }
        isRecording = true
        pendingReleaseKey = nil
        onEditingChanged?(true)
        refreshTitle()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, self.isRecording, let window = self.window,
                  window.isKeyWindow, window.firstResponder === self,
                  event.windowNumber == window.windowNumber else { return event }
            return self.handleRecordingEvent(event) ? nil : event
        }
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRecording() }
        }
    }

    /// Use AppKit's eligible key views for Tab navigation; a button's default
    /// handling can restart the window's loop instead of leaving this input.
    private func handleRecordingEvent(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            if pendingReleaseKey == event.keyCode { cancelRecording() }
            return true
        }
        guard event.type == .keyDown else { return false }
        guard !event.isARepeat, pendingReleaseKey == nil else { return true }
        if event.keyCode == UInt16(kVK_Escape) { cancelRecording(); return true }
        if event.keyCode == UInt16(kVK_Tab) {
            let targetWindow = window
            let next = event.modifierFlags.contains(.shift) ? previousValidKeyView : nextValidKeyView
            cancelRecording()
            guard let next else { return false }
            return targetWindow?.makeFirstResponder(next) == true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty && (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) {
            if onCommit?(nil) == true {
                displayTitle = "Set shortcut"
                pendingReleaseKey = event.keyCode
                refreshTitle()
            }
            return true
        }
        guard let binding = GlobalShortcutBinding.from(event: event) else { onInvalidKey?(); return true }
        guard onCommit?(binding) == true else { return true }
        displayTitle = binding.label
        pendingReleaseKey = event.keyCode
        refreshTitle()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !isRecording || !handleRecordingEvent(event) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if !isRecording || !handleRecordingEvent(event) { super.keyUp(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRecording, window?.firstResponder === self {
            return handleRecordingEvent(event)
        }
        return super.performKeyEquivalent(with: event)
    }

    func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        pendingReleaseKey = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let keyWindowObserver { NotificationCenter.default.removeObserver(keyWindowObserver) }
        keyWindowObserver = nil
        refreshTitle()
        onEditingChanged?(false)
    }

    override func resignFirstResponder() -> Bool {
        cancelRecording()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelRecording() }
        super.viewWillMove(toWindow: newWindow)
    }
}
