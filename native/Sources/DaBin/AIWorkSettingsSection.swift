import AppKit
import SwiftUI

struct CodexImportPresentation: Identifiable {
    let id = UUID()
    let folder: URL
    let workspace: String?
    let freshGrant: Bool
    let returnsToPreviousView: Bool
    let chooseFolder: @MainActor (URL) async throws -> URL?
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
            nittyGrittyEnabled: sync.nittyGrittyEnabled, showChatsOnOpen: request.workspace != nil,
            chooseHistoryFolder: { current in
                guard let selected = try await request.chooseFolder(current) else { return nil }
                chosenFolderPath = selected.standardizedFileURL.path
                return selected
            },
            save: { source, workspace, threads, destination, since, until, fileTypes in
                let path = source.standardizedFileURL.path
                let authorizedHere = request.freshGrant || chosenFolderPath == path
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
    var projects: [String]
    var presentCodex: ((CodexImportPresentation) -> Void)? = nil
    var returnFromFolderPicker: (() -> Void)? = nil
    let showWork: (String) -> Void
    @State private var choosingFolder = false
    @State private var folderError: String?
    @State private var inlineCodex: CodexImportPresentation?
    @State private var sheet: ImportSheet?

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
        VStack(alignment: .leading, spacing: 12) {
            Label("AI Files", systemImage: "calendar.badge.clock")
                .daBinFont(20, weight: .semibold, design: .rounded)
                .accessibilityAddTraits(.isHeader)
            codexSection
            manualDestination
            importControls(.figma, label: "Save Figma Make work…",
                           detail: "Save an editor link and prompt. Add an exported file if you have one.",
                           identifier: "ai-work-save-figma")
            importControls(.claude, label: "Import Claude chats…",
                           detail: "Choose chats from a Claude data export and attach their downloaded files.",
                           identifier: "ai-work-import-claude")
        }
        .disabled(choosingFolder)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-work-settings")
        .onChange(of: sync.projectPickerRequest, initial: true) { _, request in
            guard let request else { return }
            sync.projectPickerRequest = nil
            openCodex(workspace: nil, returnsToPreviousView: request == .projects)
        }
        .sheet(item: $sheet) { target in
            switch target {
            case .manual(let provider, let destination):
                let save: (AIWorkReceipt) async throws -> Void = { receipt in
                    guard receipt.source == provider.rawValue else {
                        throw CaptureStoreError.invalidOriginal("Choose an exchange from the selected source.")
                    }
                    // The accepted sheet owns its destination. Its manual import
                    // hold blocks project mutations; changing/disconnecting the
                    // Codex picker must not revoke explicitly selected AI files.
                    try await sync.saveSelectedWork(receipt, project: destination)
                }
                switch provider {
                case .claude: ClaudeChatImportView(project: destination, runImport: sync.withSelectedWorkImport, save: save)
                case .figma: FigmaMakeImportView(project: destination, runImport: sync.withSelectedWorkImport, save: save)
                }
            }
        }
    }

    private var manualDestination: some View {
        let title = sync.connection?.projects == nil && sync.connection != nil
            ? "New AI work goes to" : "Figma and Claude imports go to"
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).daBinFont(12, weight: .semibold)
            DaBinChoiceMenu(title, heading: .fileProject, selection: $sync.selectedProject,
                            values: [nil] + projects.map(Optional.some), symbol: "folder", showsTitle: false) {
                $0 ?? "Unfiled"
            }.labelsHidden()
        }
    }

    private var codexSection: some View {
        providerCard {
            let subtitle = sync.connection?.projects.map { choices in
                if sync.needsHistoryAccess { return choices.count == 1 ? "1 saved project" : "\(choices.count) saved projects" }
                return choices.count == 1 ? "1 connected project" : "\(choices.count) connected projects"
            }
            providerHeading("Codex", detail: subtitle ?? "Import delivered files with the prompts that produced them.")
            BuddyActionFlow(spacing: 8) {
                if let config = sync.connection {
                    if sync.needsHistoryAccess {
                        Button("Reconnect Codex history…") { chooseHistory(workspace: nil, showProjects: false) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("ai-work-change-history-folder")
                        editProjects(config).buttonStyle(.bordered)
                    } else {
                        editProjects(config).buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Import from Codex…") { openCodex(workspace: nil) }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("ai-work-connect-codex")
                }
                savedWorkButton("Codex")
            }.daBinFont(13, weight: .medium)
            if let config = sync.connection {
                Divider()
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
                            if let dates = CodexImportDates(since: choice.since, until: choice.until).summary {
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
            }.buttonStyle(.link).daBinFont(12)
        }
    }

    private func importControls(_ provider: ImportSheet.Provider, label: String, detail: String,
                                identifier: String) -> some View {
        providerCard {
            providerHeading(provider.rawValue, detail: detail)
            BuddyActionFlow(spacing: 8) {
                Button(label) { sheet = .manual(provider, sync.selectedProject) }
                    .buttonStyle(.bordered).accessibilityIdentifier(identifier)
                savedWorkButton(provider.rawValue)
            }.daBinFont(13, weight: .medium)
        }
    }

    private func providerHeading(_ name: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            AIWorkSourceIcon(source: name, size: 27).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).daBinFont(15, weight: .semibold).accessibilityAddTraits(.isHeader)
                Text(detail).daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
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
            .buttonStyle(.link).accessibilityLabel("View saved work from " + provider)
            .accessibilityIdentifier("ai-work-browse-" + provider)
    }

    private func openCodex(workspace: String?, returnsToPreviousView: Bool = false) {
        if sync.connection?.usesHistory == true, let folder = sync.folderURL {
            folderError = nil
            showCodex(folder: folder, workspace: workspace, freshGrant: false,
                      returnsToPreviousView: returnsToPreviousView)
            return
        }
        chooseHistory(workspace: workspace, autoDiscover: !sync.needsHistoryAccess && folderError == nil,
                      returnsToPreviousView: returnsToPreviousView)
    }

    private func chooseHistory(workspace: String?, autoDiscover: Bool = false,
                               showProjects: Bool = true, returnsToPreviousView: Bool = false) {
        guard !choosingFolder else { return }
        choosingFolder = true
        folderError = nil
        let knownLocation = sync.folderURL
        Task { @MainActor in
            defer { choosingFolder = false }
            let (location, readable) = await Task.detached(priority: .userInitiated) {
                let location = knownLocation ?? CodexSessionFolder.defaultLocation()
                let readable = autoDiscover ? location.flatMap(CodexSessionFolder.automaticallyAccessibleLocation) : nil
                return (location, readable)
            }.value
            if let readable {
                showCodex(folder: readable, workspace: workspace, freshGrant: true,
                          returnsToPreviousView: returnsToPreviousView)
                return
            }
            let reconnecting = sync.connection?.usesHistory == true
            guard let selected = await pickHistory(suggested: location, reconnecting: reconnecting) else {
                if returnsToPreviousView { returnFromFolderPicker?() }
                return
            }
            do {
                let folder = try await resolveHistoryFolder(selected)
                if showProjects {
                    showCodex(folder: folder, workspace: workspace, freshGrant: true,
                              returnsToPreviousView: returnsToPreviousView)
                }
                else if reconnecting { try sync.reconnectHistory(folder: folder) }
            } catch { folderError = error.localizedDescription }
        }
    }

    private func showCodex(folder: URL, workspace: String?, freshGrant: Bool, returnsToPreviousView: Bool) {
        let request = CodexImportPresentation(folder: folder, workspace: workspace, freshGrant: freshGrant,
            returnsToPreviousView: returnsToPreviousView) { current in
                guard let selection = await pickHistory(suggested: current, reconnecting: false, previewOnly: true) else { return nil }
                return try await resolveHistoryFolder(selection)
            }
        if let presentCodex { presentCodex(request) } else { inlineCodex = request }
    }

    private func resolveHistoryFolder(_ selected: URL) async throws -> URL {
        // Powerbox granted the selection for this transaction. Keep only the sessions bookmark.
        defer { selected.stopAccessingSecurityScopedResource() }
        return try await Task.detached(priority: .userInitiated) {
            try CodexSessionFolder.resolveSelection(selected)
        }.value
    }

    private func pickHistory(suggested: URL?, reconnecting: Bool, previewOnly: Bool = false) async -> URL? {
        let panel = NSOpenPanel()
        if previewOnly {
            panel.title = "Choose a Codex history folder"
            panel.message = "Choose the Codex home or sessions folder to preview its projects. Your connection changes when you save the import."
            panel.prompt = "Preview folder"
        } else if reconnecting {
            panel.title = "Reconnect Codex history"
            panel.message = "Choose the Codex sessions folder to use with your saved projects and chats."
            panel.prompt = "Use this folder"
        } else {
            panel.title = "Allow access to Codex history"
            panel.message = "If the sessions folder is open, click Allow read access. You can also choose your Codex home folder. DaBin will show the projects and chats in its sessions folder."
            panel.prompt = "Allow read access"
        }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = suggested
        return await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { result in
                continuation.resume(returning: result == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow?.attachedSheet ?? NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else { panel.begin(completionHandler: finish) }
        }
    }
}
