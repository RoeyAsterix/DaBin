import AppKit
import SwiftUI

@MainActor
struct CodexProjectImportView: View {
    let history: URL
    let projects: [String]
    let connection: AIWorkSyncController.Connection?
    let legacyDestination: String?
    let preferredWorkspace: String?
    var preferredDestination: String? = nil
    var nittyGrittyEnabled = false
    var showChatsOnOpen = true
    var initialReview: CodexChatReview?
    var discover: (URL) async throws -> CodexProjectCatalog = { try await CodexProjectCatalog.discover(in: $0) }
    var chooseHistoryFolder: ((URL) async throws -> URL?)? = nil
    let save: (URL, String, Set<String>?, String, Date?, Date?, Set<AIWorkFileType>?) throws -> Void
    let remove: (String) throws -> Void
    var close: ((String?) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinTextSize) private var textSize
    @Environment(\.daBinWorkspaceStyle) private var style
    @State private var catalog: CodexProjectCatalog?
    @State private var proposedHistory: URL?
    @State private var choosingHistory = false
    @State private var folderError: String?
    @State private var loadPhase: LoadPhase = .loading
    @State private var workspace: String?
    @State private var manualWorkspaces: [String: Set<String>] = [:]
    @State private var lastWorkspaceByFolder: [String: String] = [:]
    @State private var draft = ProjectDraft()
    @State private var unsavedProjects: [DraftKey: ProjectDraft] = [:]
    @State private var attempts = 0
    @State private var error: String?
    @State private var confirmRemoval = false
    @State private var choosingWorkspace = false
    @State private var choosingProject = false
    @State private var handledInitialReview = false
    private enum LoadPhase {
        case loading, ready, failed(String)
    }

    private struct PreviewRequest: Equatable {
        let workspace: String
        let revision: Int
    }

    private struct DraftKey: Hashable {
        let folder: String
        let workspace: String
    }

    private struct ProjectDraft {
        var individual = true
        var selected: Set<String> = []
        var query = ""
        var destination: String?
        var newName = ""
        var dates = AIImportDates()
        var choosingChats = false
        var selectedTypes = Set(AIWorkFileType.allCases)
        var editingTypes = false
        var typeQuery = ""
    }

    private enum ChatCheck {
        case ready(CodexChatInventory)
        case unreadable
    }

    @State private var checks: [String: ChatCheck] = [:]
    @State private var checkedRequest: PreviewRequest?
    @State private var movedChats: [String: [CodexProjectCatalog.Chat]] = [:]
    @State private var completedMovedScans: [String: Int] = [:]
    private var source: URL { proposedHistory ?? history }
    private var sourcePath: String { source.standardizedFileURL.path }
    private var didChangeFolder: Bool { sourcePath != history.standardizedFileURL.path }
    private var previewRequest: PreviewRequest? {
        guard case .ready = loadPhase, let workspace else { return nil }
        return PreviewRequest(workspace: workspace, revision: attempts)
    }

    private var fileTypeSelection: Set<AIWorkFileType>? {
        draft.selectedTypes.count == AIWorkFileType.allCases.count ? nil : draft.selectedTypes
    }

    private var canSaveEmptyChatSelection: Bool {
        guard let connection, connection.usesHistory, let workspace, draft.dates.until == nil else { return false }
        if let projects = connection.projects {
            return projects.contains { $0.workspace == workspace && $0.until == nil }
        }
        return connection.workspace == workspace
    }

    private var hasEmptyChatSelection: Bool { draft.individual && draft.selected.isEmpty }

    private var canSave: Bool {
        previewRequest != nil && !choosingHistory && !choosingWorkspace && (!hasEmptyChatSelection || canSaveEmptyChatSelection)
            && destinationError == nil && (!nittyGrittyEnabled || !draft.selectedTypes.isEmpty)
    }

    private var configuredWorkspaces: [String] {
        connection?.projects?.map(\.workspace) ?? connection.map { [$0.workspace] } ?? []
    }

    private var workspaces: [String] {
        let found = catalog?.projects.map(\.workspace) ?? []
        let extra = Set(configuredWorkspaces).union(manualWorkspaces[sourcePath] ?? []).subtracting(found).sorted()
        return found + extra
    }

    private func name(for path: String) -> String {
        catalog?.projects.first(where: { $0.workspace == path })?.name
            ?? URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
    }

    private var chats: [CodexProjectCatalog.Chat] {
        guard let workspace else { return [] }
        let primary = catalog?.projects.first(where: { $0.workspace == workspace })?.chats ?? []
        guard let previewRequest, checkedRequest == previewRequest,
              let moved = movedChats[workspace], !moved.isEmpty else { return primary }
        return (primary + moved).sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
    }

    private var selectedDestination: String { draft.destination ?? ProjectNamePolicy.normalized(draft.newName) }
    private var hasExistingMapping: Bool {
        guard let workspace, let connection else { return false }
        return connection.projects?.contains { $0.workspace == workspace } ?? (connection.workspace == workspace)
    }
    private var existingDestination: String? {
        guard let workspace else { return nil }
        if let saved = connection?.projects?.first(where: { $0.workspace == workspace }) { return saved.destination }
        return connection?.projects == nil && connection?.workspace == workspace ? legacyDestination : nil
    }
    private var destinationContextConflict: Bool {
        guard let preferredDestination, let existingDestination else { return false }
        return preferredDestination.caseInsensitiveCompare(existingDestination) != .orderedSame
    }
    private var destinationError: String? {
        guard draft.destination == nil else { return nil }
        return ProjectNamePolicy.validationMessage(draft.newName, existing: projects)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            importHeader
            Rectangle().fill(Palette.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let folderError {
                        Label(folderError, systemImage: "exclamationmark.circle")
                            .daBinFont(12, weight: .medium).foregroundStyle(Palette.task)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .accessibilityIdentifier("codex-project-history-error")
                    } else if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .daBinFont(12, weight: .medium).foregroundStyle(Palette.task)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if case let .failed(message) = loadPhase {
                        Label(message, systemImage: "exclamationmark.circle")
                            .daBinFont(12, weight: .medium).foregroundStyle(Palette.task)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Button("Try again", action: refresh)
                            .buttonStyle(DaBinActionButtonStyle(compact: true))
                            .accessibilityIdentifier("codex-project-retry")
                    }
                    if let catalog {
                        importForm
                        if catalog.unreadableFiles > 0 {
                            Label("Couldn’t read \(catalog.unreadableFiles) history files.", systemImage: "info.circle")
                                .daBinFont(11).foregroundStyle(Palette.muted)
                        }
                    } else if case .loading = loadPhase {
                        ProgressView("Finding Codex projects and chats…").controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: 180)
                            .accessibilityIdentifier("codex-project-loading")
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("codex-project-form-scroll")
            Rectangle().fill(Palette.line).frame(height: 1)
            importFooter
        }
        .frame(minWidth: close == nil ? 350 : 0, idealWidth: 718, maxWidth: 810,
               minHeight: close == nil ? 370 : 0, idealHeight: 584, maxHeight: close == nil ? 720 : .infinity)
        .background(style.usesRoundedSurfaces ? Palette.bubbleBackdrop : Palette.background)
        .foregroundStyle(Palette.foreground)
        .tint(accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("codex-project-import")
        .task(id: attempts) { await load() }
        .task(id: previewRequest) {
            guard let request = previewRequest else { return }
            await checkWorkspace(request)
        }
        .alert("Stop syncing this project?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Stop syncing") {
                guard let workspace else { return }
                do { try remove(workspace); closeImport() } catch { self.error = error.localizedDescription }
            }
        } message: { Text("Your saved chats and files stay in DaBin.") }
    }

    private var importHeader: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center, spacing: 12) {
                AIWorkSourceIcon(source: "Codex", size: 32)
                    .frame(width: 46, height: 46)
                    .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Import from Codex").daBinFont(23, weight: .semibold, design: .rounded)
                        .accessibilityAddTraits(.isHeader)
                    Text("Connect a project, choose its chats, and keep delivered files with their prompts.")
                        .daBinFont(13).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 7) {
                Image(systemName: "externaldrive").foregroundStyle(Palette.muted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("History folder").daBinFont(12, weight: .medium).foregroundStyle(Palette.foreground)
                        .accessibilityHidden(true)
                    Text(verbatim: (source.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .accessibilityLabel("History folder")
                        .accessibilityValue(source.path(percentEncoded: false))
                        .accessibilityIdentifier("codex-project-history-path")
                        .help(source.path(percentEncoded: false))
                }.layoutPriority(1)
                Spacer(minLength: 4)
                if case .loading = loadPhase {
                    ProgressView().controlSize(.small).accessibilityLabel("Refreshing Codex history")
                } else {
                    Button(action: refresh) { Image(systemName: "arrow.clockwise").frame(width: 24, height: 24) }
                        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true)).help("Refresh projects and chats")
                        .accessibilityLabel("Refresh projects and chats")
                        .accessibilityIdentifier("codex-project-refresh")
                        .disabled(choosingHistory)
                }
                if chooseHistoryFolder != nil {
                    Button("Change…") { Task { await changeFolder() } }
                        .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityLabel("Choose Codex history folder")
                        .accessibilityIdentifier("codex-project-history-folder")
                        .disabled(choosingHistory || choosingWorkspace)
                }
            }
            .daBinFont(12).foregroundStyle(Palette.muted)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Palette.soft, in: RoundedRectangle(cornerRadius: 7))
            if didChangeFolder {
                HStack {
                    Text("The new folder will be used when you save.")
                        .accessibilityIdentifier("codex-project-history-staged")
                    Spacer(minLength: 6)
                    Button("Undo") { selectHistory(nil) }.buttonStyle(.link).disabled(choosingHistory)
                        .accessibilityIdentifier("codex-project-history-undo")
                }
                .daBinFont(12).foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface)
    }

    @ViewBuilder private var importForm: some View {
        if workspace == nil {
            panel { projectPicker }
            if let catalog {
                let choices = CodexChatReview.choices(in: catalog, connection: connection, projects: projects)
                if !choices.isEmpty {
                    panel { CodexRecentChatRows(choices: choices) { chooseReview($0, in: catalog) } }
                }
            }
        } else {
            // Preserve one scrollable form at compact widths while keeping the chat list
            // and the destination visible together on a desktop.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    panel { chatAndProject }.frame(minWidth: 320, maxWidth: .infinity)
                    panel { options }.frame(minWidth: 254, idealWidth: 254, maxWidth: 284)
                }.frame(minWidth: textSize == .extraLarge ? 700 : 606)
                VStack(alignment: .leading, spacing: 12) {
                    panel { chatAndProject }
                    panel { options }
                }
            }
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line.opacity(0.65), lineWidth: 0.75).allowsHitTesting(false) }
    }

    private var chatAndProject: some View {
        VStack(alignment: .leading, spacing: 12) {
            projectPicker
            Divider()
            datePicker
            Divider()
            chatPicker
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            destinationPicker
            if nittyGrittyEnabled {
                Divider()
                fileTypesPicker
            }
            if let workspace, configuredWorkspaces.contains(workspace), connection?.projects != nil {
                Divider()
                Button("Stop syncing this project…") { confirmRemoval = true }
                    .buttonStyle(.link).daBinFont(11).accessibilityIdentifier("codex-project-stop")
            }
        }
    }

    private var projectPicker: some View {
        let discovered = Dictionary(uniqueKeysWithValues: (catalog?.projects ?? []).map { ($0.workspace, $0) })
        let connected = Set(configuredWorkspaces)
        let choices = workspaces.map { path in
            CodexImportProjectChoices.Project(path: path, name: name(for: path),
                count: discovered[path]?.chats.count, connected: connected.contains(path))
        }
        return VStack(alignment: .leading, spacing: 7) {
            Text("Codex project").daBinFont(13, weight: .semibold)
            if choices.isEmpty {
                Text("No projects found. Choose a workspace to sync files from its future chats.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Button { choosingProject.toggle() } label: {
                    controlRow(workspace.map(name(for:)) ?? "Choose a project…",
                               icon: "folder", expanded: choosingProject)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Codex project")
                .accessibilityValue(workspace.map(name(for:)) ?? "Choose a project")
                .accessibilityIdentifier("codex-project-picker")
                .popover(isPresented: $choosingProject, arrowEdge: .bottom) {
                    CodexImportProjectChoices(projects: choices, selected: workspace) { path in
                        choose(path)
                        choosingProject = false
                    }
                }
            }
            if let workspace {
                Text(verbatim: (workspace as NSString).abbreviatingWithTildeInPath)
                    .daBinFont(11).foregroundStyle(Palette.muted).lineLimit(2).truncationMode(.middle)
                    .help(workspace).accessibilityLabel("Source workspace")
                    .accessibilityValue(workspace).accessibilityIdentifier("codex-project-workspace-path")
            }
            Button("Choose workspace folder…", action: chooseWorkspace)
                .buttonStyle(.link).daBinFont(12).accessibilityIdentifier("codex-project-workspace-folder")
        }
    }

    private func controlRow(_ text: String, icon: String, expanded: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(accent).accessibilityHidden(true)
            Text(verbatim: text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 5)
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.muted)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Palette.foreground)
        .daBinFont(13, weight: .medium)
        .padding(.horizontal, 9).padding(.vertical, 8).frame(minHeight: 34)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Save to DaBin").daBinFont(13, weight: .semibold)
            optionMenu("DaBin project", value: draft.destination ?? "Create a project…", symbol: "tray",
                       identifier: "codex-project-destination") {
                Button { draft.destination = nil } label: { optionLabel("Create a project…", selected: draft.destination == nil) }
                ForEach(projects, id: \.self) { project in
                    Button { draft.destination = project } label: { optionLabel(project, selected: project == draft.destination) }
                }
            }
            if draft.destination == nil {
                TextField("New DaBin project name", text: $draft.newName)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("New DaBin project name")
                    .accessibilityIdentifier("codex-project-new-name")
                if let message = destinationError {
                    Text(message).daBinFont(12).foregroundStyle(Palette.task)
                }
            }
            destinationReview
        }
    }

    private var destinationReview: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let workspace, !selectedDestination.isEmpty {
                Label(name(for: workspace) + " → " + selectedDestination, systemImage: "arrow.triangle.branch")
                    .daBinFont(12, weight: .medium).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("codex-project-mapping-review")
            }
            if destinationContextConflict, let existingDestination, let preferredDestination {
                Text("Already connected to \(existingDestination). Your current project, \(preferredDestination), won’t replace it unless you change the destination.")
                    .foregroundStyle(Palette.task)
                    .accessibilityIdentifier("codex-project-destination-conflict")
            }
            if hasExistingMapping, !selectedDestination.isEmpty,
               (existingDestination ?? "").caseInsensitiveCompare(selectedDestination) != .orderedSame {
                Text("Existing captures keep their projects (currently \(existingDestination ?? "Unfiled")); future imports go to \(selectedDestination).")
                    .accessibilityIdentifier("codex-project-destination-change")
            } else {
                Text("Each Codex project connects to one DaBin project.")
            }
        }
        .daBinFont(12).foregroundStyle(Palette.muted)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var datePicker: some View {
        VStack(alignment: .leading, spacing: 5) {
            AIImportDatePicker(selection: $draft.dates, allowsFuture: true,
                idPrefix: "codex-project-date", floatsInBoard: close == nil)
            Text("Imports only exchanges in these dates. File types limit file cards; completed chats without files are included too.")
                .daBinFont(11).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("codex-project-file-scope-help")
        }
    }

    private func optionMenu<Items: View>(_ title: String, value: String, symbol: String, identifier: String,
                                         @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) { controlRow(value, icon: symbol, expanded: false) }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel(title).accessibilityValue(value).accessibilityIdentifier(identifier)
    }

    @ViewBuilder private func optionLabel(_ text: String, selected: Bool) -> some View {
        if selected { Label { Text(verbatim: text) } icon: { Image(systemName: "checkmark") } }
        else { Text(verbatim: text) }
    }

    private var chatPicker: some View {
        let summary: String
        if !draft.individual { summary = "All chats selected" }
        else if !draft.selected.isEmpty { summary = "\(draft.selected.count) selected" }
        else { summary = canSaveEmptyChatSelection ? "No chats selected · sync off" : "Choose chats…" }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Chats in this project").daBinFont(13, weight: .semibold)
            Text("Read selected chats in DaBin, with delivered files linked to their prompts.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("codex-project-chat-access-help")
            Toggle(isOn: Binding(get: { !draft.individual }, set: { all in
                draft.individual = !all
                draft.choosingChats = true
            })) {
                Text("All current and future chats").daBinFont(12, weight: .medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch).controlSize(.small)
            .accessibilityIdentifier("codex-project-all-chats")
            Button {
                draft.choosingChats.toggle()
            } label: {
                controlRow(summary, icon: "bubble.left.and.bubble.right", expanded: draft.choosingChats)
            }
            .buttonStyle(.plain).accessibilityLabel("Choose which chats to import").accessibilityValue(summary)
            .accessibilityIdentifier("codex-project-choose-chats")
            Text(draft.individual ? "Only selected chats are included. New chats stay off."
                                 : "Includes new chats in this Codex project automatically.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("codex-project-new-chat-policy")
            if draft.choosingChats { chatChoices }
        }
    }

    private func counts(_ inventory: CodexChatInventory) -> CodexChatInventory.Counts {
        inventory.counts(since: draft.dates.effectiveStart, until: draft.dates.until,
                         types: nittyGrittyEnabled ? fileTypeSelection : nil)
    }

    private func exchangeCounts(_ inventory: CodexChatInventory) -> CodexChatInventory.ExchangeCounts {
        inventory.exchangeCounts(since: draft.dates.effectiveStart, until: draft.dates.until)
    }

    private func rowStatus(_ id: String) -> String? {
        guard let previewRequest, checkedRequest == previewRequest, let check = checks[id] else { return nil }
        switch check {
        case .ready(let inventory):
            let exchanges = exchangeCounts(inventory)
            if exchanges.total > 0 && exchanges.matching == 0 { return "Outside the import date range" }
            return "\(exchanges.matching) \(exchanges.matching == 1 ? "exchange" : "exchanges") · " + counts(inventory).description
        case .unreadable: return "Couldn’t check this chat"
        }
    }

    private var importFooter: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                importSummary.frame(minWidth: 188, maxWidth: .infinity, alignment: .leading)
                footerActions
            }
            VStack(alignment: .trailing, spacing: 9) {
                importSummary.frame(maxWidth: .infinity, alignment: .leading)
                footerActions
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background(Palette.surface)
    }

    private var footerActions: some View {
        HStack(spacing: 8) {
            Button("Cancel") { closeImport() }
                .buttonStyle(DaBinActionButtonStyle(compact: true)).keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("codex-project-cancel")
            Button(actionTitle, action: submit)
                .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .accessibilityIdentifier("codex-project-confirm")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var importSummary: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: workspace == nil ? "folder" : "tray.and.arrow.down")
                .daBinFont(13, weight: .medium).foregroundStyle(accent)
                .frame(width: 21, height: 19).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if case .loading = loadPhase {
                    Text("Refreshing projects and chats…")
                } else if case .failed = loadPhase {
                    Text("Check the Codex folder to continue")
                } else if workspace == nil {
                    Text("Choose a Codex project")
                } else if choosingHistory || choosingWorkspace {
                    Text("Finish choosing the folder")
                } else if hasEmptyChatSelection && !canSaveEmptyChatSelection {
                    Text("Choose chats or turn on All chats")
                } else if let destinationError {
                    Text(destinationError).foregroundStyle(Palette.task)
                } else if nittyGrittyEnabled && draft.selectedTypes.isEmpty {
                    Text("Choose at least one file type.").foregroundStyle(Palette.task)
                } else if hasEmptyChatSelection {
                    Text("Sync off for all chats")
                        .accessibilityIdentifier("codex-project-sync-off-summary")
                } else {
                    selectionSummary
                }
            }
            .daBinFont(13, weight: .semibold)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("codex-project-import-summary")
    }

    private var selectionSummary: some View {
        let knownIDs = Set(chats.map(\.id))
        let ids = draft.individual ? draft.selected : knownIDs
        let current = previewRequest != nil && checkedRequest == previewRequest
        let selectedChecks = current ? ids.compactMap { checks[$0] } : []
        let ready = selectedChecks.compactMap { check -> CodexChatInventory.Counts? in
            guard case .ready(let inventory) = check else { return nil }
            return counts(inventory)
        }
        let exchanges = selectedChecks.compactMap { check -> CodexChatInventory.ExchangeCounts? in
            guard case .ready(let inventory) = check else { return nil }
            return exchangeCounts(inventory)
        }
        let matchingChats = exchanges.filter { $0.matching > 0 }.count
        let matchingExchanges = exchanges.reduce(0) { $0 + $1.matching }
        let producing = ready.filter { $0.inDateRange > 0 }.count
        let match = ready.reduce(0) { $0 + $1.matching }
        let moves = current ? workspace.flatMap { completedMovedScans[$0] } : nil
        let unresolved = moves == nil ? 0 : ids.subtracting(knownIDs).count
        let unavailable = moves == 0 ? unresolved : 0
        let unreadable = selectedChecks.count - ready.count + unresolved - unavailable
        let checking = selectedChecks.count + unresolved < ids.count || (!draft.individual && moves == nil)
        return VStack(alignment: .leading, spacing: 3) {
            if draft.dates.period == .future && draft.dates.since == nil {
                Text("Future exchanges")
            } else if checking {
                Text("Checking exchanges…")
            } else if !exchanges.isEmpty {
                Text("\(matchingChats) \(matchingChats == 1 ? "chat" : "chats") · \(matchingExchanges) \(matchingExchanges == 1 ? "completed exchange" : "completed exchanges") in these dates")
                    .accessibilityIdentifier("codex-project-exchange-date-summary")
            } else if unreadable > 0 {
                Text("Couldn’t verify matching exchanges")
            } else {
                Text("No completed exchanges in these dates")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(match == 1 ? "1 matching file card" : "\(match) matching file cards")
                if !ids.isEmpty {
                    Text(draft.dates.period == .all ? "\(ready.count) of \(ids.count) chats checked · \(producing) with deliverables"
                         : "\(ready.count) of \(ids.count) chats checked · \(producing) with files in this time frame")
                }
                if unreadable > 0 || unavailable > 0 {
                    let details = [
                        unavailable > 0 ? "\(unavailable) selected chats unavailable" : nil,
                        unreadable > 0 ? "\(unreadable) chats could not be checked" : nil
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(details)
                } else if !checking && match == 0 && !ready.isEmpty && draft.dates.period != .future {
                    let recovery = producing > 0 ? "Choose a different file type."
                        : ready.contains { $0.total > 0 } ? "Extend the date range."
                        : "Read selected conversations in Projects → AI chats. File cards appear when files are delivered."
                    Text(recovery)
                }
                Text(selectedDestination.isEmpty ? syncDescription : selectedDestination + " · " + syncDescription)
            }.daBinFont(12).foregroundStyle(Palette.muted)
        }
    }

    private var syncDescription: String {
        if connection?.paused == true { return "Automatic imports are paused." }
        if draft.dates.until != nil { return "Imports files within this date range." }
        return draft.individual ? "Keeps these chats in sync." : "Keeps current and future chats in sync."
    }

    private var chatChoices: some View {
        let search = draft.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = chats.filter { chat in
            guard search.isEmpty || chat.title.localizedStandardContains(search) else { return false }
            // Keep selected chats editable even if a narrower range currently
            // contains none of their exchanges. A new connection does not offer
            // a known out-of-range chat as though it will be imported.
            guard draft.individual, draft.dates.until != nil, !draft.selected.contains(chat.id),
                  previewRequest != nil, checkedRequest == previewRequest,
                  case .ready(let inventory) = checks[chat.id] else { return true }
            let exchanges = exchangeCounts(inventory)
            return exchanges.total == 0 || exchanges.matching > 0
        }
        let unavailable = draft.selected.subtracting(chats.map(\.id))
        let movedScan = previewRequest != nil && checkedRequest == previewRequest
            ? workspace.flatMap { completedMovedScans[$0] } : nil
        return VStack(alignment: .leading, spacing: 8) {
            if !chats.isEmpty || !draft.query.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
                    TextField("Find a chat", text: $draft.query).textFieldStyle(.plain)
                        .accessibilityIdentifier("codex-project-find-chat")
                    if !draft.query.isEmpty {
                        Button { draft.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear chat search")
                    }
                }
                .daBinFont(13).padding(.horizontal, 8).padding(.vertical, 7)
                .background(Palette.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line).allowsHitTesting(false) }
            }
            if chats.isEmpty {
                Text("No chats here yet. Turn on All chats to include future work.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            } else if visible.isEmpty {
                Text("No chats match this search and date range.").daBinFont(12).foregroundStyle(Palette.muted)
            } else {
                Text("Choose \(actionTitle) to apply the selection.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("codex-project-chat-sync-help")
                if !draft.individual {
                    Text("Turning off a chat switches to selected chats. Use All chats to include future chats.")
                        .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("codex-project-chat-scope-hint")
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(visible, content: chatRow)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(1)
                }.frame(height: min(236, CGFloat(visible.count) * textSize.points(61) + 5))
            }
            if movedScan == nil {
                ProgressView("Looking for chats moved to this project…").controlSize(.small)
                    .daBinFont(12)
            } else if movedScan != 0 {
                Text("Some chat history could not be checked.").daBinFont(12).foregroundStyle(Palette.muted)
            }
            if draft.individual && !unavailable.isEmpty && movedScan == 0 {
                Button("Remove \(unavailable.count) unavailable from selection") { draft.selected.subtract(unavailable) }
                    .daBinFont(12).buttonStyle(.link)
            }
        }
    }

    private func chatRow(_ chat: CodexProjectCatalog.Chat) -> some View {
        let syncing = !draft.individual || draft.selected.contains(chat.id)
        return HStack(spacing: 8) {
            chatLabel(chat)
            Toggle(isOn: Binding(get: { !draft.individual || draft.selected.contains(chat.id) }, set: { enabled in
                if !draft.individual {
                    draft.selected = Set(chats.map(\.id))
                    draft.individual = true
                }
                if enabled { draft.selected.insert(chat.id) } else { draft.selected.remove(chat.id) }
            })) {
                Text(syncing ? "Selected" : "Not selected")
                    .daBinFont(12, weight: .medium)
                    .frame(minWidth: textSize.points(51), alignment: .trailing)
            }
            .toggleStyle(.switch).controlSize(.small).fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(Text(verbatim: "Include chat " + chat.title))
            .accessibilityValue(syncing ? "On" : "Off")
            .accessibilityIdentifier("codex-project-chat-" + chat.id)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(syncing ? accent.opacity(0.09) : Palette.soft, in: RoundedRectangle(cornerRadius: 7))
    }

    private func chatLabel(_ chat: CodexProjectCatalog.Chat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: chat.title).daBinFont(13, weight: .medium).lineLimit(2)
            let date = chat.updatedAt.formatted(date: .abbreviated, time: .omitted)
            Text(rowStatus(chat.id).map { date + " · " + $0 } ?? date)
                .daBinFont(12).foregroundStyle(Palette.muted).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var fileTypesPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { draft.editingTypes.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: draft.editingTypes ? "chevron.down" : "chevron.right").daBinFont(11)
                        .accessibilityHidden(true)
                    Text("File types").daBinFont(13, weight: .semibold)
                    Spacer()
                    Text(fileTypeSummary).daBinFont(12).foregroundStyle(Palette.muted).lineLimit(2)
                }.frame(minHeight: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("codex-project-file-types")
            if draft.editingTypes {
                TextField("Find a file type or extension", text: $draft.typeQuery)
                    .daBinFont(13)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("codex-project-type-search")
                BuddyActionFlow(spacing: 10) {
                    Button("Select all") { draft.selectedTypes = Set(AIWorkFileType.allCases) }
                        .accessibilityIdentifier("codex-project-types-all")
                    Button("Clear") { draft.selectedTypes.removeAll() }
                        .accessibilityLabel("Clear selected file types").accessibilityIdentifier("codex-project-types-none")
                    Button("Done") { draft.editingTypes = false }
                        .accessibilityLabel("Done choosing file types")
                        .accessibilityIdentifier("codex-project-types-done")
                }.buttonStyle(.link).daBinFont(12)
                fileTypeList
            }
            if draft.selectedTypes.isEmpty {
                Text("Choose at least one file type.").daBinFont(12).foregroundStyle(Palette.task)
            }
        }.padding(.vertical, 3)
    }

    private var fileTypeList: some View {
        let query = draft.typeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = AIWorkFileType.allCases.filter { type in
            query.isEmpty || ([type.title, type.category] + type.extensions.map { "." + $0 })
                .contains { $0.localizedStandardContains(query) }
        }
        let groups = Dictionary(grouping: matching, by: \.category)
        return ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                if matching.isEmpty { Text("No matching file types.").daBinFont(12).foregroundStyle(Palette.muted) }
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    let types = groups[group] ?? []
                    let allSelected = types.allSatisfy(draft.selectedTypes.contains)
                    Button {
                        if allSelected { draft.selectedTypes.subtract(types) } else { draft.selectedTypes.formUnion(types) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: allSelected ? "checkmark.square.fill" :
                                (draft.selectedTypes.isDisjoint(with: types) ? "square" : "minus.square"))
                            Text(group).fontWeight(.semibold)
                        }.daBinFont(12)
                    }.buttonStyle(.plain)
                        .accessibilityLabel((allSelected ? "Clear " : "Select ") + group + (query.isEmpty ? "" : " matching types"))
                        .accessibilityIdentifier("codex-project-typegroup-" + group)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.points(116)), alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(types) { type in
                            Toggle(isOn: Binding(get: { draft.selectedTypes.contains(type) }, set: { enabled in
                                if enabled { draft.selectedTypes.insert(type) } else { draft.selectedTypes.remove(type) }
                            })) {
                                Text(type.title).daBinFont(12).lineLimit(2)
                            }.toggleStyle(.checkbox)
                                .help(type.extensions.isEmpty ? type.title : type.extensions.map { "." + $0 }.joined(separator: ", "))
                                .accessibilityIdentifier("codex-project-filetype-" + type.title)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
        }.frame(height: min(172, CGFloat(matching.count + groups.count + 1) * textSize.points(24)))
    }

    private var fileTypeSummary: String {
        if draft.selectedTypes.isEmpty { return "None selected" }
        guard let selection = fileTypeSelection else { return "All file types" }
        if selection.count <= 2 { return AIWorkFileType.allCases.filter(selection.contains).map(\.title).joined(separator: ", ") }
        return String(selection.count) + " selected"
    }

    private var actionTitle: String {
        if let workspace, configuredWorkspaces.contains(workspace) { return "Save changes" }
        return draft.dates.until == nil ? "Connect project" : "Import files"
    }

    private func choose(_ path: String?) {
        guard workspace != path else { return }
        let folder = sourcePath
        if let workspace { unsavedProjects[DraftKey(folder: folder, workspace: workspace)] = draft }
        workspace = path
        error = nil
        guard let path else { return }
        lastWorkspaceByFolder[folder] = path
        if let previous = unsavedProjects[DraftKey(folder: folder, workspace: path)] {
            draft = previous
            return
        }
        let saved = connection?.projects?.first { $0.workspace == path }
        let legacy = connection?.projects == nil && connection?.workspace == path
        let newSelection = saved == nil && !legacy
        let suggested = saved?.destination ?? (legacy ? legacyDestination : nil)
            ?? (newSelection ? preferredDestination : nil) ?? name(for: path)
        draft = ProjectDraft(
            individual: saved.map { $0.threadIDs != nil } ?? !legacy,
            selected: saved?.threadIDs ?? [],
            destination: projects.first { $0.caseInsensitiveCompare(suggested) == .orderedSame },
            newName: suggested,
            dates: AIImportDates(since: saved?.since ?? (legacy ? connection?.since : nil), until: saved?.until),
            choosingChats: newSelection || showChatsOnOpen,
            selectedTypes: saved?.fileTypes ?? (nittyGrittyEnabled && newSelection ? [] : Set(AIWorkFileType.allCases)),
            editingTypes: nittyGrittyEnabled && newSelection)
    }

    private func chooseReview(_ review: CodexChatReview, in catalog: CodexProjectCatalog) {
        let source = catalog.projects.first { $0.workspace == review.workspace }
        guard source?.chats.contains(where: { $0.id == review.chat.id }) == true else {
            error = "This chat is no longer in the source folder. Choose another chat to review."
            return
        }
        choose(review.workspace)
        guard draft.individual else { return }
        draft.selected.insert(review.chat.id)
        draft.choosingChats = true
        guard let source, !hasExistingMapping else { return }
        // Verify a suggested name against the complete catalog. Two different
        // source paths can have the same folder name.
        if CodexChatReview.matchingWorkspace(in: catalog, for: source.name) == nil {
            draft.destination = nil
            draft.newName = ""
        } else if let destination = review.destination, projects.contains(destination) {
            draft.destination = destination
            draft.newName = destination
        }
    }

    private func refresh() {
        error = nil
        folderError = nil
        loadPhase = .loading
        attempts += 1
    }

    private func selectHistory(_ replacement: URL?) {
        let candidate = replacement ?? history
        if candidate.standardizedFileURL.path != sourcePath {
            choose(nil)
            catalog = nil
        }
        proposedHistory = replacement
        refresh()
    }

    private func changeFolder() async {
        guard let chooseHistoryFolder, !choosingHistory, !choosingWorkspace else { return }
        choosingHistory = true
        folderError = nil
        defer { choosingHistory = false }
        do {
            if let replacement = try await chooseHistoryFolder(source) { selectHistory(replacement) }
        } catch {
            folderError = error.localizedDescription
        }
    }

    private func load() async {
        let folder = source
        let revision = attempts
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        do {
            let result = try await discover(folder)
            try Task.checkCancellation()
            guard revision == attempts else { return }
            catalog = result
            if workspace == nil {
                if let initialReview, !didChangeFolder, !handledInitialReview {
                    handledInitialReview = true
                    chooseReview(initialReview, in: result)
                } else {
                    let preferred = lastWorkspaceByFolder[sourcePath] ?? (didChangeFolder ? nil : preferredWorkspace)
                    if let preferred, workspaces.contains(preferred) {
                        choose(preferred)
                    } else if !didChangeFolder, let preferredDestination,
                              let match = CodexChatReview.matchingWorkspace(in: result, for: preferredDestination) {
                        choose(match)
                    } else if result.projects.count == 1 {
                        choose(result.projects.first?.workspace)
                    } else if workspaces.count == 1 {
                        choose(workspaces.first)
                    }
                }
            }
            loadPhase = .ready
        } catch {
            if !Task.isCancelled && attempts == revision { loadPhase = .failed(error.localizedDescription) }
        }
    }

    private func isChecking(_ request: PreviewRequest) -> Bool {
        !Task.isCancelled && previewRequest == request && checkedRequest == request
    }

    private func checkWorkspace(_ request: PreviewRequest) async {
        guard !Task.isCancelled, previewRequest == request, let catalog else { return }
        let path = request.workspace
        let folder = source
        checkedRequest = request
        checks.removeAll()
        completedMovedScans[path] = nil
        movedChats[path] = []
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        let entries = Dictionary(grouping: catalog.rollouts, by: \.threadID).mapValues { $0.map(\.entry) }
        let primary = catalog.projects.first(where: { $0.workspace == path })?.chats ?? []
        async let primaryChecks: Void = checkFiles(in: primary, request: request, folder: folder, entries: entries)
        do {
            let failures = try await catalog.discoverMovedChats(for: path, in: folder, selected: draft.selected) { chat in
                guard isChecking(request) else { return }
                movedChats[path, default: []].append(chat)
            }
            guard isChecking(request) else { return }
            completedMovedScans[path] = failures
        } catch is CancellationError { return }
        catch { if isChecking(request) { completedMovedScans[path] = 1 } }
        await primaryChecks
        guard isChecking(request) else { return }
        await checkFiles(in: movedChats[path] ?? [], request: request, folder: folder, entries: entries)
    }

    private func checkFiles(in chats: [CodexProjectCatalog.Chat], request: PreviewRequest, folder: URL,
                            entries: [String: [CodexSessionFolder.Entry]]) async {
        let sizes: [(id: String, bytes: Int64)] = chats.map { chat in
            let bytes = entries[chat.id]?.map(\.size).max() ?? 0
            return (chat.id, bytes)
        }
        let work = sizes.sorted { first, second in
            first.bytes == second.bytes ? first.id < second.id : first.bytes < second.bytes
        }
        let ranks = Dictionary(uniqueKeysWithValues: work.enumerated().map { ($0.element.id, $0.offset) })
        var pending = Set(ranks.keys)
        var fallback = work.makeIterator()
        var updates: [String: ChatCheck] = [:]
        let clock = ContinuousClock()
        var publishedAt = clock.now - .milliseconds(120)
        while !pending.isEmpty {
            guard isChecking(request) else { return }
            // New selections jump ahead of the remaining background checks.
            let selected = draft.individual ? draft.selected.intersection(pending) : []
            var next = selected.min { ranks[$0, default: .max] < ranks[$1, default: .max] }
            while next == nil, let (candidate, _) = fallback.next() {
                if pending.contains(candidate) { next = candidate }
            }
            guard let next else { return }
            pending.remove(next)
            let check: ChatCheck
            do {
                let inventory = try await CodexChatInventory.read(thread: next, workspace: request.workspace, in: folder,
                                                                 entries: entries[next] ?? [])
                check = .ready(inventory)
            } catch is CancellationError { return }
            catch { check = .unreadable }
            guard isChecking(request) else { return }
            updates[next] = check
            // Batch warm cache hits so a large project doesn't redraw for every chat.
            if pending.isEmpty || draft.individual && draft.selected.contains(next)
                || publishedAt.duration(to: clock.now) >= .milliseconds(120) {
                checks.merge(updates) { _, new in new }
                updates.removeAll(keepingCapacity: true)
                publishedAt = clock.now
            }
        }
    }

    private func submit() {
        guard let workspace, canSave else { return }
        do {
            let destination = selectedDestination
            try save(source, workspace, draft.individual ? draft.selected : nil, destination,
                     draft.dates.effectiveStart, draft.dates.until, fileTypeSelection)
            closeImport(destination: destination)
        }
        catch { self.error = error.localizedDescription }
    }

    private func closeImport(destination: String? = nil) {
        if let close { close(destination) }
        else { dismiss() }
    }

    private func chooseWorkspace() {
        guard !choosingWorkspace, !choosingHistory else { return }
        choosingWorkspace = true
        let panel = NSOpenPanel()
        panel.title = "Choose your Codex workspace"
        panel.prompt = "Choose workspace"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { result in
            choosingWorkspace = false
            guard result == .OK, let url = panel.url else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            do {
                let path = try AIWorkExportFolder.workspacePath(url)
                if !workspaces.contains(path) { manualWorkspaces[sourcePath, default: []].insert(path) }
                choose(path)
            } catch { self.error = error.localizedDescription }
        }
        if let window = NSApp.keyWindow?.attachedSheet ?? NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else { panel.begin(completionHandler: finish) }
    }
}
