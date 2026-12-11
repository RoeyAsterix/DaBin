import AppKit
import SwiftUI

struct CodexImportPresentation: Identifiable {
    let id = UUID()
    let folder: URL
    let workspace: String?
    let freshGrant: Bool
    let returnsToPreviousView: Bool
    var destination: String? = nil
    var review: CodexChatReview? = nil
    let chooseFolder: @MainActor (URL) async throws -> URL?

    func hasFreshGrant(for source: URL, reselectedPath: String?) -> Bool {
        let path = source.standardizedFileURL.path
        return (freshGrant && path == folder.standardizedFileURL.path) || path == reselectedPath
    }
}

@MainActor struct CodexImportPane: View {
    @ObservedObject var sync: AIWorkSyncController
    let projects: [String]
    let request: CodexImportPresentation
    let close: (String?) -> Void
    @State private var chosenFolderPath: String?

    var body: some View {
        CodexProjectImportView(history: request.folder, projects: projects, connection: sync.connection,
            legacyDestination: sync.selectedProject, preferredWorkspace: request.workspace,
            preferredDestination: request.destination,
            nittyGrittyEnabled: sync.nittyGrittyEnabled, showChatsOnOpen: true,
            initialReview: request.review,
            chooseHistoryFolder: { current in
                guard let selected = try await request.chooseFolder(current) else { return nil }
                chosenFolderPath = selected.standardizedFileURL.path
                return selected
            },
            save: { source, workspace, threads, destination, since, until, fileTypes in
                let path = source.standardizedFileURL.path
                let authorizedHere = request.hasFreshGrant(for: source, reselectedPath: chosenFolderPath)
                guard authorizedHere || sync.folderURL?.standardizedFileURL.path == path else {
                    throw CaptureStoreError.invalidOriginal("The connected history folder changed. Choose the folder again to save this import.")
                }
                try sync.connectProjectHistory(folder: source, workspace: workspace, threadIDs: threads,
                    destination: destination, since: since, until: until, fileTypes: fileTypes,
                    preserveProjectsOnFolderChange: authorizedHere)
            }, remove: { try sync.removeProjectHistory(workspace: $0) }, close: close)
            .daBinBubbleMenuHost()
    }
}

@MainActor
struct AIWorkSettingsSection: View {
    @ObservedObject var sync: AIWorkSyncController
    let projects: [String]
    let preferredProject: String?
    let unfiledOnly: Bool
    var presentCodex: ((CodexImportPresentation) -> Void)? = nil
    var returnFromFolderPicker: (() -> Void)? = nil
    let discovery: AIToolSettingsDiscovery
    @ObservedObject private var exportFolders: AIToolExportFolders
    let showWork: (String) -> Void
    private let archiveRevision: UInt
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = false
    @StateObject private var results: AIToolSettingsResults
    @StateObject private var session: AIToolSetupSession
    @State private var refresh: UUID?
    @State private var choosingFolder = false
    @State private var folderError: String?
    @State private var inlineCodex: CodexImportPresentation?
    @State private var sheet: ImportSheet?
    @State private var requestedDestination: String?
    @State private var projectProviders: Set<AIToolProvider> = []

    init(sync: AIWorkSyncController, projects: [String], preferredProject: String? = nil, unfiledOnly: Bool = false,
         presentCodex: ((CodexImportPresentation) -> Void)? = nil,
         returnFromFolderPicker: (() -> Void)? = nil,
         discovery: AIToolSettingsDiscovery = .init(),
         results: AIToolSettingsResults? = nil, session: AIToolSetupSession? = nil,
         archiveRevision: UInt = 0, showWork: @escaping (String) -> Void) {
        _results = StateObject(wrappedValue: results ?? AIToolSettingsResults())
        _session = StateObject(wrappedValue: session ?? AIToolSetupSession())
        self.archiveRevision = archiveRevision
        self.sync = sync
        self.projects = projects
        self.preferredProject = preferredProject.flatMap { projects.contains($0) ? $0 : nil }
        self.presentCodex = presentCodex
        self.returnFromFolderPicker = returnFromFolderPicker
        self.discovery = discovery
        self.unfiledOnly = unfiledOnly
        self.exportFolders = sync.exportFolders
        self.showWork = showWork
    }

    private enum ImportSheet: Identifiable {
        case manual(Provider, String?)
        enum Provider: String { case figma = "Figma Make", claude = "Claude" }
        var id: String {
            switch self {
            case .manual(let provider, _): provider.rawValue
            }
        }
    }

    @ViewBuilder
    var body: some View {
        if let inlineCodex {
            CodexImportPane(sync: sync, projects: projects, request: inlineCodex, close: { _ in self.inlineCodex = nil })
                .id(inlineCodex.id).frame(height: 550)
        } else {
            providers
        }
    }

    private var providers: some View {
        let catalog = orderedProviders
        let active = session.selectedProvider.flatMap { catalog.contains($0) ? $0 : nil } ?? catalog.first ?? .codex
        return VStack(alignment: .leading, spacing: 12) {
            discoveryHeader
            AIToolDiscoveryLayout { sidebar in
                VStack(alignment: .leading, spacing: 9) {
                    AIToolSourcePicker(tools: catalog, selection: active, results: visibleResults,
                        connected: Set(catalog.filter(hasConnection)), suggested: results.directSuggestion,
                        foundFolders: Set(exportSuggestions.map(\.provider)), compact: !sidebar) {
                            session.selectedProvider = $0
                        }
                    AIExportSearchControl(found: session.showFoundFolders)
                }
            } detail: {
                VStack(alignment: .leading, spacing: 9) {
                    if active == .claude || active == .figma { manualDestination }
                    setup(for: active).id(active)
                }
            }
        }
        .disabled(choosingFolder)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-work-settings")
        .task(id: ProjectEvidence(project: preferredProject, revision: archiveRevision)) {
            projectProviders = sync.providersPreviouslyUsed(in: preferredProject)
            if session.selectedProvider == nil {
                let known = AIToolProvider.allCases
                session.selectedProvider = known.first(where: projectProviders.contains) ?? known.first(where: hasConnection)
            }
        }
        .task(id: refresh) { await results.check(using: discovery, refreshID: refresh) }
        .task(id: AdditionalRequest(scanRevision: results.revision,
                                    enabled: assistanceEnabled && !results.checking)) {
            await results.identify(using: discovery, enabled: assistanceEnabled, scanRevision: results.revision)
        }
        .task(id: RecommendationRequest(scanRevision: results.revision, providers: eligibleSuggestions)) {
            await results.suggest(using: discovery, eligible: eligibleSuggestions)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = application.bundleIdentifier,
                  AIToolProvider.allCases.contains(where: { $0.bundleIdentifier == id }) || id == "com.exafunction.windsurfNext"
            else { return }
            refresh = UUID()
        }
        .onChange(of: sync.projectPickerRequest, initial: true) { _, request in
            guard let request else { return }
            sync.projectPickerRequest = nil
            if case .project(let project) = request {
                requestedDestination = project
                let mapped = sync.connection?.projects?.filter { $0.destination == project } ?? []
                openCodex(workspace: mapped.count == 1 ? mapped.first?.workspace : nil, returnsToPreviousView: true)
            } else {
                requestedDestination = nil
                openCodex(workspace: nil, returnsToPreviousView: request == .projects)
            }
        }
        .sheet(item: $sheet) { target in
            switch target {
            case .manual(let provider, let destination):
                let save: (AIWorkReceipt) async throws -> Void = { receipt in
                    guard receipt.source == provider.rawValue else {
                        throw CaptureStoreError.invalidOriginal("Choose an exchange from the selected source.")
                    }
                    try await sync.saveSelectedWork(receipt, project: destination)
                }
                switch provider {
                case .claude:
                    ClaudeChatImportView(project: destination,
                        suggestedFolder: exportSuggestions.first { $0.provider == .claude }?.folder,
                        runImport: sync.withSelectedWorkImport, save: save)
                case .figma: FigmaMakeImportView(project: destination, runImport: sync.withSelectedWorkImport, save: save)
                }
            }
        }
    }

    @ViewBuilder private func setup(for tool: AIToolProvider) -> some View {
                switch tool {
                case .codex: codexSection
                case .claude:
                    importControls(.claude, label: "Import chats…",
                                   detail: "Choose conversations from a Claude export. Reimport to add new exchanges.",
                                   identifier: "ai-work-import-claude")
                case .figma:
                    importControls(.figma, label: "Save a link…",
                                   detail: "Save a Figma Make link and its prompt, with an optional exported file.",
                                   identifier: "ai-work-save-figma")
                case .chatgpt, .cursor, .windsurf, .discovered:
                    providerCard {
                        providerHeading(tool, connectionStatus: exportFolders.isConnected(tool) ? "Export folder connected" : nil,
                                        detail: "Preview exports, import files, or watch for new files in a project.")
                        AIToolExportFolderControls(provider: tool, folders: exportFolders, sync: sync,
                            watch: sync.exportWatch, projects: projects, preferredProject: preferredProject,
                            suggestions: exportSuggestions.filter { $0.provider == tool }.map(\.folder),
                            manualDestination: importDestination)
                    }
                }
    }

    private var visibleResults: [AIToolDiscoveryResult] {
        results.tools + (assistanceEnabled ? results.additional : [])
    }

    private var exportSuggestions: [AIExportFolderSuggestion] {
        var seen = Set<AIExportFolderSuggestion>()
        return (session.foundFolders + results.exportSuggestions).filter { seen.insert($0).inserted }
    }

    private var orderedProviders: [AIToolProvider] {
        let found = Set(visibleResults.filter(\.isDetected).map(\.id)).union(exportSuggestions.map(\.provider))
        var displayed = Set(AIToolProvider.allCases)
        let extras = (visibleResults.map(\.id) + exportFolders.connectedProviders)
            .filter { displayed.insert($0).inserted }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        // A browser user can always connect an export, even when no matching app is installed.
        let searched = Set(session.foundFolders.map(\.provider))
        let providers = AIToolProvider.allCases + extras
        func priority(_ tool: AIToolProvider) -> Int {
            if searched.contains(tool) { return -1 }
            if tool == .codex && sync.needsHistoryAccess { return 0 }
            if projectProviders.contains(tool) { return 1 }
            if hasConnection(tool) { return 2 }
            if found.contains(tool) { return 3 }
            return 4
        }
        // Swift's stable sort keeps familiar ordering inside each group.
        return providers.sorted { priority($0) < priority($1) }
    }

    private struct ProjectEvidence: Equatable {
        let project: String?
        let revision: UInt
    }

    private struct AdditionalRequest: Equatable {
        let scanRevision: Int
        let enabled: Bool
    }

    private func hasConnection(_ tool: AIToolProvider) -> Bool {
        tool == .codex ? sync.connection != nil : exportFolders.isConnected(tool)
    }

    private struct RecommendationRequest: Equatable {
        let scanRevision: Int
        let providers: [AIToolProvider]
    }

    private var eligibleSuggestions: [AIToolProvider] {
        // Confirmed setup actions can appear while additional apps are being identified.
        guard assistanceEnabled, !results.checking else { return [] }
        let available = results.tools.filter {
            $0.isDetected && !hasConnection($0.id)
        }.map(\.id)
        let usedHere = available.filter(projectProviders.contains)
        let candidates = usedHere.isEmpty ? available : usedHere
        return results.canSuggest(for: candidates) ? candidates : []
    }

    private var discoveryHeader: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("AI chats & files").daBinFont(20, weight: .semibold, design: .rounded)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button {
                    refresh = UUID()
                    sync.refreshRecentCodexChats()
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .accessibilityLabel("Check for AI tools again").help("Check for AI tools again")
                    .accessibilityIdentifier("ai-tools-refresh").disabled(results.checking)
            }
            if results.checking {
                Text("Checking for supported apps and folders…").daBinFont(12).foregroundStyle(Palette.muted)
            } else if results.scanFailed {
                Text("DaBin couldn’t check this Mac. Try again or choose a tool below.")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            } else if results.identifying && assistanceEnabled {
                Text("Apple Intelligence is checking other installed apps…")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            } else if !visibleResults.contains(where: \.isDetected) && exportSuggestions.isEmpty && !orderedProviders.contains(where: hasConnection) {
                Text("No supported app or folder was detected. You can still choose a tool below.")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            } else {
                let folders = exportSuggestions.count + results.tools.filter { $0.folderURL != nil }.count
                if folders > 0 {
                    Label(folders == 1 ? "1 source folder found automatically" : "\(folders) source folders found automatically",
                          systemImage: "folder.badge.gearshape")
                        .daBinFont(12).foregroundStyle(Palette.muted)
                        .accessibilityIdentifier("ai-tools-automatic-folders")
                } else {
                    Text("Choose a tool to see what it can share with DaBin.").daBinFont(12).foregroundStyle(Palette.muted)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var importDestination: Binding<String?> {
        Binding(get: {
            session.destination(context: preferredProject, unfiledOnly: unfiledOnly, available: projects, global: sync.manualImportProject)
        }, set: { project in
            if preferredProject != nil || unfiledOnly { session.choose(project, in: preferredProject) }
            else { sync.manualImportProject = project }
        })
    }

    private var manualDestination: some View {
        destinationPicker("Import to", selection: importDestination, identifier: "ai-manual-destination")
    }

    private func destinationPicker(_ title: String, selection: Binding<String?>, identifier: String) -> some View {
        BuddyActionFlow(spacing: 8) {
            Text(title).daBinFont(12, weight: .semibold)
            DaBinChoiceMenu(title, heading: .fileProject, selection: selection,
                            values: [nil] + projects.map(Optional.some), symbol: "folder", showsTitle: false) {
                $0 ?? "Unfiled"
            }.labelsHidden().accessibilityLabel(title).accessibilityIdentifier(identifier)
        }
    }

    private var codexSection: some View {
        providerCard {
            let subtitle = sync.connection?.projects.map { choices in
                if sync.needsHistoryAccess { return choices.count == 1 ? "1 saved project" : "\(choices.count) saved projects" }
                return choices.count == 1 ? "1 connected project" : "\(choices.count) connected projects"
            }
            let status = sync.connection.map { config in
                if sync.needsHistoryAccess { return "Reconnect folder" }
                return config.paused ? "Sync paused" : "Connected"
            }
            providerHeading(.codex, connectionStatus: status, detail: subtitle ??
                            "Sync the projects and chats you choose. Saved files keep their prompts.")
            BuddyActionFlow(spacing: 8) {
                if let config = sync.connection {
                    if sync.needsHistoryAccess {
                        Button("Reconnect Codex history…") { chooseHistory(workspace: nil, showProjects: false) }
                            .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                            .accessibilityIdentifier("ai-work-change-history-folder")
                        editProjects(config).buttonStyle(DaBinActionButtonStyle(compact: true))
                    } else {
                        editProjects(config).buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    }
                } else {
                    Button("Connect Codex…") {
                        let folder = results.tools.first(where: { $0.id == .codex })?.folderURL
                        openCodex(workspace: nil, suggestedFolder: folder)
                    }
                    .accessibilityLabel("Connect Codex history folder")
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true)).accessibilityIdentifier("ai-work-connect-codex")
                }
                savedWorkButton("Codex")
            }.daBinFont(13, weight: .medium)
            if let config = sync.connection {
                Divider()
                if config.usesHistory, sync.folderURL != nil {
                    RecentCodexSettings(index: sync.recentCodexChats, connection: config, projects: projects,
                                        refresh: sync.refreshRecentCodexChats) { review in
                        openCodex(workspace: review.workspace, review: review)
                    }
                }
                if config.projects == nil {
                    destinationPicker("New Codex work goes to", selection: $sync.selectedProject, identifier: "ai-legacy-codex-destination")
                }
                syncControls(config)
                if let choices = config.projects {
                    connectedProjects(choices)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: config.workspace).daBinFont(13).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        Text(config.since.map { "Work since " + $0.formatted(date: .abbreviated, time: .shortened) }
                             ?? "Includes past work in this workspace").daBinFont(12).foregroundStyle(Palette.muted)
                    }
                }
                if config.usesHistory, let folder = sync.folderURL {
                    HStack(alignment: .center, spacing: 7) {
                        Image(systemName: "folder").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("History folder").daBinFont(12, weight: .medium).foregroundStyle(Palette.foreground)
                            let path = folder.path(percentEncoded: false)
                            Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button("Change…") { chooseHistory(workspace: nil, showProjects: false) }
                            .buttonStyle(.borderless).fixedSize().accessibilityLabel("Change history folder…")
                            .accessibilityIdentifier("ai-work-change-history-folder")
                    }.daBinFont(12).foregroundStyle(Palette.muted)
                }
            }
            if choosingFolder { ProgressView("Locating Codex history…").controlSize(.small).daBinFont(12) }
            if let message = folderError ?? sync.error {
                Label(message, systemImage: "exclamationmark.circle")
                    .daBinFont(12).foregroundStyle(Palette.task).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func editProjects(_ config: AIWorkSyncController.Connection) -> some View {
        Button(config.usesHistory ? "Add or edit projects…" : "Switch to automatic capture…") {
            openCodex(workspace: config.projects == nil ? config.workspace : nil)
        }.accessibilityIdentifier(config.usesHistory ? "ai-work-choose-projects" : "ai-work-switch-to-history")
    }

    private func connectedProjects(_ choices: [AIWorkSyncController.ProjectSelection]) -> some View {
        let byName = Dictionary(grouping: choices) { ($0.workspace as NSString).lastPathComponent }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(choices, id: \.workspace) { choice in
                let name = (choice.workspace as NSString).lastPathComponent
                let title = byName[name]?.count == 1 ? name : (choice.workspace as NSString).abbreviatingWithTildeInPath
                let scope = choice.threadIDs.map { ids in
                    ids.isEmpty ? "Sync off" : "\(ids.count) selected " + (ids.count == 1 ? "chat" : "chats")
                } ?? "All chats"
                Button { openCodex(workspace: choice.workspace) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder").foregroundStyle(Palette.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: title).daBinFont(13, weight: .medium).lineLimit(1).truncationMode(.middle)
                            Text(scope + " → " + (choice.destination ?? "Unfiled"))
                                .daBinFont(12).foregroundStyle(Palette.muted).lineLimit(2)
                            if let dates = AIImportDates(since: choice.since, until: choice.until).summary {
                                Text(dates).daBinFont(12).foregroundStyle(Palette.muted)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(choice.workspace).accessibilityHint("Edit this project’s import settings")
                if choice.workspace != choices.last?.workspace { Divider().padding(.leading, 32) }
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func syncControls(_ config: AIWorkSyncController.Connection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { sync.connection?.paused == false }, set: { sync.setPaused(!$0) })) {
                Text("Sync connected projects automatically").daBinFont(13, weight: .medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).disabled(sync.needsHistoryAccess)
            .accessibilityHint("Applies to all connected Codex projects")
            .accessibilityIdentifier("ai-work-automatic-imports")
            HStack(spacing: 6) {
                if sync.syncing { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Text(sync.status).daBinFont(12).foregroundStyle(Palette.muted).accessibilityIdentifier("ai-work-status")
            }
            if config.paused && !sync.needsHistoryAccess {
                Text("DaBin catches up on files when you resume.").daBinFont(12).foregroundStyle(Palette.muted)
            }
            BuddyActionFlow(spacing: 12) {
                Button("Check now") { sync.syncNow() }
                    .disabled(config.paused || !config.hasSelectedChats || sync.syncing || sync.needsHistoryAccess)
                Button("Disconnect") { sync.disconnect(); folderError = nil }
                    .accessibilityIdentifier("ai-work-disconnect-codex")
            }.buttonStyle(.link).daBinFont(12)
        }
    }

    private func importControls(_ provider: ImportSheet.Provider, label: String, detail: String,
                                identifier: String) -> some View {
        providerCard {
            let found = provider == .claude && exportSuggestions.contains { $0.provider == .claude }
            providerHeading(provider == .claude ? .claude : .figma,
                            connectionStatus: found ? "Export folder found" : nil, detail: detail)
            BuddyActionFlow(spacing: 8) {
                Button(label) { sheet = .manual(provider, importDestination.wrappedValue) }
                    .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier(identifier)
                savedWorkButton(provider.rawValue)
            }.daBinFont(13, weight: .medium)
        }
    }

    private func providerHeading(_ provider: AIToolProvider, connectionStatus: String? = nil,
                                 detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            AIToolProviderHeading(provider: provider, result: visibleResults.first { $0.id == provider },
                                  connectionStatus: connectionStatus,
                                  suggested: assistanceEnabled && results.suggested == provider, detail: detail)
            if projectProviders.contains(provider) {
                Label("Used in this project", systemImage: "folder")
                    .daBinFont(12, weight: .medium).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("ai-tool-project-history-" + provider.rawValue)
            }
        }
    }

    private func providerCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Palette.soft.opacity(0.65), in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line).allowsHitTesting(false) }
    }

    private func savedWorkButton(_ provider: String) -> some View {
        Button { showWork(provider) } label: { Label("View saved work", systemImage: "magnifyingglass") }
            .buttonStyle(.link).accessibilityLabel("View saved work from " + provider + (preferredProject.map { " in " + $0 } ?? ""))
            .accessibilityIdentifier("ai-work-browse-" + provider)
    }

    private func openCodex(workspace: String?, returnsToPreviousView: Bool = false, suggestedFolder: URL? = nil,
                           review: CodexChatReview? = nil) {
        if !returnsToPreviousView { requestedDestination = importDestination.wrappedValue }
        if sync.connection?.usesHistory == true, let folder = sync.folderURL {
            folderError = nil
            showCodex(folder: folder, workspace: workspace, freshGrant: false,
                      returnsToPreviousView: returnsToPreviousView, review: review)
            return
        }
        chooseHistory(workspace: workspace, suggestedFolder: suggestedFolder, returnsToPreviousView: returnsToPreviousView)
    }

    private func chooseHistory(workspace: String?, suggestedFolder: URL? = nil,
                               showProjects: Bool = true, returnsToPreviousView: Bool = false) {
        guard !choosingFolder else { return }
        choosingFolder = true
        folderError = nil
        let knownLocation = sync.folderURL ?? suggestedFolder
        Task { @MainActor in
            defer { choosingFolder = false }
            let reconnecting = sync.connection?.usesHistory == true
            do {
                let picker = CodexHistoryPicker()
                guard let folder = try await picker.choose(suggested: knownLocation,
                    purpose: reconnecting ? .reconnect : .connect) else {
                    if returnsToPreviousView { returnFromFolderPicker?() }
                    return
                }
                if showProjects {
                    showCodex(folder: folder, workspace: workspace, freshGrant: true,
                              returnsToPreviousView: returnsToPreviousView)
                } else if reconnecting {
                    try sync.reconnectHistory(folder: folder)
                }
            } catch { folderError = error.localizedDescription }
        }
    }

    private func showCodex(folder: URL, workspace: String?, freshGrant: Bool, returnsToPreviousView: Bool,
                           review: CodexChatReview? = nil) {
        let request = CodexImportPresentation(folder: folder, workspace: workspace, freshGrant: freshGrant,
            returnsToPreviousView: returnsToPreviousView, destination: review == nil ? requestedDestination : nil,
            review: review) { current in
                try await CodexHistoryPicker().choose(suggested: current, purpose: .preview)
            }
        if let presentCodex { presentCodex(request) } else { inlineCodex = request }
    }
}

@MainActor private struct RecentCodexSettings: View {
    @ObservedObject var index: CodexRecentChatIndex
    let connection: AIWorkSyncController.Connection
    let projects: [String]
    let refresh: () -> Void
    let review: (CodexChatReview) -> Void

    var body: some View {
        let choices = index.catalog.map { CodexChatReview.choices(in: $0, connection: connection,
                                                                projects: projects) } ?? []
        CodexRecentChatRows(choices: choices, review: review)
            .task { refresh() }
    }
}
