import SwiftUI

private struct OpenAIProjectChatsKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

struct ProjectRecapCommand: Sendable {
    let open: @MainActor @Sendable () -> Void
    let isPresented: Bool
    let isDisabled: Bool
}

private struct ProjectRecapKey: EnvironmentKey {
    static let defaultValue: ProjectRecapCommand? = nil
}

extension EnvironmentValues {
    var openAIProjectChats: (@MainActor @Sendable () -> Void)? {
        get { self[OpenAIProjectChatsKey.self] }
        set { self[OpenAIProjectChatsKey.self] = newValue }
    }

    var projectRecapCommand: ProjectRecapCommand? {
        get { self[ProjectRecapKey.self] }
        set { self[ProjectRecapKey.self] = newValue }
    }
}

/// Keep the same button and focus identity as its title yields to the symbol.
private struct ProjectToolbarLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: symbol).fixedSize()
            Image(systemName: symbol)
        }
    }
}

private struct ProjectCatchUpButton: View {
    @Environment(\.projectRecapCommand) private var recap
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool
    @State private var returnFocus = false

    var body: some View {
        if let recap {
            let open = {
                returnFocus = true
                recap.open()
            }
            Button(action: open) {
                ProjectToolbarLabel(title: "Catch me up", symbol: "sparkles")
            }
            .buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
            .disabled(recap.isDisabled)
            .focusable(true, interactions: .edit)
            .focused($focused).accessibilityFocused($accessibilityFocused)
            .onKeyPress(keys: [.return, .space]) { press in
                guard focused, press.modifiers.isEmpty, !recap.isDisabled, !recap.isPresented else { return .ignored }
                open()
                return .handled
            }
            .accessibilityLabel("Catch me up")
            .accessibilityHint("Read a recap of saved work in this project")
            .accessibilityIdentifier("project-catch-me-up")
            .buddyHelp("Catch me up on this project")
            .onChange(of: recap.isPresented) { wasPresented, isPresented in
                if returnFocus && wasPresented && !isPresented {
                    returnFocus = false
                    focused = true
                    accessibilityFocused = true
                }
            }
        }
    }
}

/// Board and Contents use the same order and the same project-scoped actions.
struct ProjectConversationControls: View {
    @Environment(\.openAIProjectChats) private var open
    var allowsRecap = true

    var body: some View {
        if let open {
            Button(action: open) {
                ProjectToolbarLabel(title: "AI chats", symbol: "bubble.left.and.bubble.right")
            }
            .buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
            .accessibilityLabel("AI chats").accessibilityIdentifier("project-ai-chats")
            .buddyHelp("Read this project’s AI conversations and choose chats to sync")
            if allowsRecap { ProjectCatchUpButton() }
        }
    }
}

/// A conversation is one row, regardless of how many files it produced.
/// Imported records retain their own project; a new sync destination never moves them.
struct AIProjectSavedChat: Identifiable {
    let source: String
    let workspace: String
    let threadID: String
    let destination: String?
    let title: String
    let latest: Capture
    let fileCount: Int
    var id: String { CodexCacheDigest.filename([source, workspace, threadID, destination ?? ""]) }

    @MainActor static func rows(in store: CaptureStore, project: String?) -> [Self] {
        let parents = Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, $0) })
        let visibility = CardArchiveVisibility(workspace: store.workspace, records: store.captures)
        func destination(_ item: Capture) -> String? {
            if let parent = item.parentTaskID.flatMap({ parents[$0] }) { return parent.projectName }
            return item.projectName
        }
        let items = store.captures.filter {
            $0.deletedAt == nil && $0.aiWork != nil && !visibility.isArchived($0)
                && (project == nil || destination($0) == project)
        }
        let groups = Dictionary(grouping: items) { item in
            let work = item.aiWork!
            return CodexCacheDigest.filename([work.source, work.workspace, work.threadID,
                destination(item) ?? ""])
        }
        return groups.values.compactMap { values in
            guard let item = values.max(by: { $0.capturedAt < $1.capturedAt }), let work = item.aiWork else { return nil }
            return Self(source: work.source, workspace: work.workspace, threadID: work.threadID,
                destination: destination(item), title: work.threadTitle,
                latest: item, fileCount: values.filter { AIWorkFileTransfer.representsFile($0) }.count)
        }.sorted { $0.latest.capturedAt > $1.latest.capturedAt }
    }
}

@MainActor struct AIProjectChatsView: View {
    @Environment(\.openURL) private var openURL
    @ObservedObject private var state: AppState
    @ObservedObject private var sync: AIWorkSyncController
    @ObservedObject private var store: CaptureStore
    @ObservedObject private var workspace: WorkspaceStore
    let project: String?
    let close: () -> Void
    @State private var chats: [AIProjectChat] = []
    @State private var selected: AIProjectChat?
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?
    @State private var revision = 0
    @State private var provider: ManualProvider?
    @State private var importMenuPresented = false
    @State private var savedChats: [AIProjectSavedChat] = []
    @State private var unavailableChatCount = 0
    @Environment(\.daBinAccent) private var accent
    private enum ManualProvider: String, Identifiable {
        case claude, figma
        var id: String { rawValue }
    }

    init(state: AppState, project: String?, close: @escaping () -> Void) {
        self.state = state
        self.project = project
        self.close = close
        _sync = ObservedObject(wrappedValue: state.aiWorkSync)
        _store = ObservedObject(wrappedValue: state.store)
        _workspace = ObservedObject(wrappedValue: state.workspace)
    }

    var body: some View {
        Group {
            if let selected, sync.canReadProjectChat(selected) {
                CodexVisibleChatView(load: { try await sync.readProjectChat(selected) },
                    close: { self.selected = nil }, title: selected.title,
                    scopeDescription: sync.projectChatDates(selected)?.summary.map { "Import dates · " + $0 })
                    .id(selected.id)
            } else {
                overview
            }
        }
        .background(Palette.background)
        .onAppear(perform: refreshSavedChats)
        .onChange(of: store.captureListRevision) { _, _ in refreshSavedChats() }
        .onChange(of: workspace.snapshot.archivedCaptureIDs) { _, _ in refreshSavedChats() }
        .onChange(of: workspace.snapshot.archivedProjects) { _, _ in refreshSavedChats() }
        .onReceive(sync.$connection.dropFirst()) { _ in
            // Clear already-loaded content immediately when its grant or scope changes.
            selected = nil
            chats = []
            unavailableChatCount = 0
            revision += 1
        }
        .onChange(of: sync.folderURL) { _, _ in selected = nil; chats = []; revision += 1 }
        .task(id: revision) {
            loading = true
            error = nil
            do {
                let result = try await sync.projectChats(destination: project)
                try Task.checkCancellation()
                chats = result
                unavailableChatCount = sync.unavailableProjectChatCount(in: result, destination: project)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
        .sheet(item: $provider) { provider in
            if provider == .claude {
                ClaudeChatImportView(project: project, runImport: sync.withSelectedWorkImport) { receipt in
                    guard receipt.source == "Claude" else { throw CaptureStoreError.invalidOriginal("Choose a Claude exchange.") }
                    try await sync.saveSelectedWork(receipt, project: project)
                }
            } else {
                FigmaMakeImportView(project: project, runImport: sync.withSelectedWorkImport) { receipt in
                    guard receipt.source == "Figma Make" else { throw CaptureStoreError.invalidOriginal("Choose a Figma Make exchange.") }
                    try await sync.saveSelectedWork(receipt, project: project)
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-ai-chats-view")
    }

    private var overview: some View {
        let saved = savedChats
        let savedByID = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        let connectedIDs = Set(chats.map(\.id))
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let connected = chats.filter { phrase.isEmpty || $0.title.localizedStandardContains(phrase) }
        let imported = saved.filter { !connectedIDs.contains($0.id) && (phrase.isEmpty || $0.title.localizedStandardContains(phrase)) }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button(action: close) { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
                        .accessibilityIdentifier("project-ai-chats-close")
                        .keyboardShortcut(importMenuPresented ? nil : .cancelAction)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AI chats").daBinFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
                        Text(project ?? "All projects").daBinFont(12, weight: .medium).foregroundStyle(Palette.muted)
                            .lineLimit(2).accessibilityIdentifier("project-ai-chats-destination")
                    }
                }
                HStack(spacing: 6) {
                    TextField("Find a chat by name", text: $query).textFieldStyle(.roundedBorder)
                        .frame(minWidth: 104)
                        .accessibilityLabel("Find a chat by name")
                        .accessibilityIdentifier("project-ai-chats-search")
                    if project != nil { ProjectCatchUpButton() }
                    connectMenu
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                        .focusable(true, interactions: .edit)
                        .onKeyPress(keys: [.return, .space]) { press in
                            guard press.modifiers.isEmpty, !loading else { return .ignored }
                            refresh()
                            return .handled
                        }
                        .accessibilityLabel("Refresh connected chats").accessibilityIdentifier("project-ai-chats-refresh")
                        .buddyHelp("Refresh connected chats").disabled(loading)
                }
            }.padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if loading { ProgressView("Finding selected chats…").controlSize(.small) }
                    if let error { Text(error).daBinFont(12).foregroundStyle(Palette.task).textSelection(.enabled) }
                    if unavailableChatCount > 0 {
                        Text("\(unavailableChatCount) selected \(unavailableChatCount == 1 ? "chat is" : "chats are") unavailable in this history folder. Refresh or review your Codex selection.")
                            .daBinFont(12).foregroundStyle(Palette.muted)
                            .accessibilityIdentifier("project-ai-chats-unavailable")
                    }
                    if sync.needsHistoryAccess {
                        Text("Reconnect Codex to read its local chats. Previously saved files and exchanges remain available below.")
                            .daBinFont(12).foregroundStyle(Palette.muted)
                    }
                    ForEach(connected) { chat in connectedRow(chat, saved: savedByID[chat.id]) }
                    ForEach(imported) { savedRow($0) }
                    if !loading && connected.isEmpty && imported.isEmpty {
                        Text(phrase.isEmpty ? "No chats connected to this project yet." : "No chat names match your search.")
                            .daBinFont(14).foregroundStyle(Palette.muted).padding(.vertical, 18)
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func refresh() { revision += 1 }

    private func refreshSavedChats() {
        savedChats = AIProjectSavedChat.rows(in: store, project: project)
    }

    private var connectMenu: some View {
        DaBinMenu(.source, keyboardToolbarPresentation: $importMenuPresented) {
            DaBinMenuAction("Choose Codex chats…", systemImage: "arrow.triangle.2.circlepath") {
                let request: AIWorkSyncController.ProjectPickerRequest = project.map { .project($0) } ?? .projects
                close()
                state.showSettings()
                if state.route == .settings { sync.projectPickerRequest = request }
            }.accessibilityIdentifier("project-ai-chats-connect-codex")
            DaBinMenuAction("Import Claude export…", systemImage: "square.and.arrow.down") { provider = .claude }
                .accessibilityIdentifier("project-ai-chats-import-claude")
            DaBinMenuAction("Save Figma Make work…", systemImage: "link") { provider = .figma }
                .accessibilityIdentifier("project-ai-chats-import-figma")
            DaBinMenuAction("Browse AI tools and integrations…", systemImage: "puzzlepiece.extension") {
                guard !state.isNavigationBlocked else { return }
                close()
                state.showSettings(.aiTools)
            }.accessibilityIdentifier("project-ai-chats-browse-tools")
        } label: { ProjectToolbarLabel(title: "Connect or import", symbol: "plus") }
            .daBinActionMenuStyle(compact: true, toolbar: true)
            .accessibilityLabel("Connect or import").buddyHelp("Connect or import chats")
            .accessibilityIdentifier("project-ai-chats-import-menu")
    }

    private func connectedRow(_ chat: AIProjectChat, saved: AIProjectSavedChat?) -> some View {
        row(title: chat.title, source: "Codex", destination: chat.destination,
            detail: (sync.connection?.paused == true ? "File updates paused" : "Local sync")
                + " · History updated " + chat.updatedAt.formatted(date: .abbreviated, time: .omitted), id: chat.id,
            footnote: chatScopeDescription(chat, hasSavedWork: saved != nil)) {
            Button("Read chat") { selected = chat }
                .accessibilityIdentifier("project-ai-chat-read-" + chat.id)
            if let saved {
                Button("Open saved thread") { close(); state.openAIWorkThread(saved.latest.id) }
                    .accessibilityIdentifier("project-ai-chat-saved-" + chat.id)
            }
            if let url = AIWorkMetadata.conversationURL(source: chat.source, workspace: chat.workspace,
                                                        threadID: chat.threadID, provider: "Codex") {
                originalChatButton(url: url, source: chat.source, id: chat.id)
            }
        }
    }

    private func chatScopeDescription(_ chat: AIProjectChat, hasSavedWork: Bool) -> String? {
        let dates = sync.projectChatDates(chat)?.summary.map { "Import dates · " + $0 }
        let saved = hasSavedWork && project != nil ? "The full saved thread can include work filed in other projects." : nil
        let parts = [dates, saved].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func savedRow(_ chat: AIProjectSavedChat) -> some View {
        row(title: chat.title, source: chat.source, destination: chat.destination,
            detail: "Saved import · " + chat.latest.capturedAt.formatted(date: .abbreviated, time: .omitted), id: chat.id,
            footnote: project != nil ? "The full saved thread can include work filed in other projects." : nil) {
            Button("Open saved thread") { close(); state.openAIWorkThread(chat.latest.id) }
                .accessibilityIdentifier("project-ai-chat-saved-" + chat.id)
            if let url = chat.latest.aiWork?.sourceConversationURL {
                originalChatButton(url: url, source: chat.source, id: chat.id)
            }
        }
    }

    private func originalChatButton(url: URL, source: String, id: String) -> some View {
        Button {
            openURL(url) { accepted in
                if !accepted { state.reportFailure("macOS couldn’t open the original chat. Check that \(source) is available on this Mac.") }
            }
        } label: {
            Image(systemName: "arrow.up.forward.square")
        }
        .accessibilityLabel("Open original chat in " + source)
        .accessibilityIdentifier("project-ai-chat-original-" + id)
        .buddyHelp("Open original chat in " + source)
    }

    private func row<Actions: View>(title: String, source: String, destination: String?, detail: String,
                                    id: String, footnote: String? = nil, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 9) {
                AIWorkSourceIcon(source: source, size: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).daBinFont(14, weight: .semibold).lineLimit(3)
                    Text(source + " · " + detail).daBinFont(11).foregroundStyle(Palette.muted)
                    if project == nil { Text(destination ?? "Unfiled").daBinFont(11).foregroundStyle(accent) }
                }
                Spacer(minLength: 0)
            }
            BuddyActionFlow(spacing: 6) { actions() }
                .buttonStyle(DaBinActionButtonStyle(compact: true)).daBinFont(12, weight: .medium)
            if let footnote { Text(footnote).daBinFont(11).foregroundStyle(Palette.muted) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.line).allowsHitTesting(false))
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-ai-chat-" + id)
    }
}
