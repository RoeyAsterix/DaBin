import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Dates limit actual imported exchanges; title search only narrows the chooser.
/// One immutable snapshot serves the rows, counts, buttons and final import.
struct ClaudeImportChatSelection {
    let conversations: [ClaudeChatImport.Conversation]
    let query: String
    let selected: Set<String>
    let dates: AIImportDates
    let inRange: [ClaudeChatImport.Conversation]
    let visible: [ClaudeChatImport.Conversation]
    let selectedChats: [ClaudeChatImport.Conversation]
    let selectedExchangeCount: Int
    let selectedIDs: Set<String>
    let visibleIDs: Set<String>
    /// Only selections hidden by text search qualify; date-excluded chats never import.
    let hiddenSelectionCount: Int
    let dateExcludedSelectionCount: Int
    private let knownSelectedIDs: Set<String>

    init(conversations: [ClaudeChatImport.Conversation], query: String, selected: Set<String>,
         dates: AIImportDates = AIImportDates()) {
        self.conversations = conversations
        self.query = query
        self.selected = selected
        self.dates = dates
        let now = Date()
        let inRange = conversations.compactMap { chat -> ClaudeChatImport.Conversation? in
            let exchanges = chat.exchanges.filter { dates.includes($0.occurredAt, now: now) }
            guard !exchanges.isEmpty else { return nil }
            return ClaudeChatImport.Conversation(id: chat.id, title: chat.title, exchanges: exchanges)
        }
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = inRange.filter { phrase.isEmpty || $0.title.localizedStandardContains(phrase) }
        let selectedChats = inRange.filter { selected.contains($0.id) }
        let selectedIDs = Set(selectedChats.map(\.id))
        let visibleIDs = Set(visible.map(\.id))
        let knownSelectedIDs = selected.intersection(conversations.map(\.id))
        self.inRange = inRange
        self.visible = visible
        self.selectedChats = selectedChats
        self.selectedExchangeCount = selectedChats.reduce(0) { $0 + $1.exchanges.count }
        self.selectedIDs = selectedIDs
        self.visibleIDs = visibleIDs
        self.knownSelectedIDs = knownSelectedIDs
        self.hiddenSelectionCount = selectedIDs.subtracting(visibleIDs).count
        self.dateExcludedSelectionCount = knownSelectedIDs.subtracting(selectedIDs).count
    }

    func selectingVisible(_ on: Bool) -> Set<String> {
        on ? knownSelectedIDs.union(visibleIDs) : knownSelectedIDs.subtracting(visibleIDs)
    }
}

@MainActor struct ClaudeChatImportView: View {
    let project: String?
    let suggestedFolder: URL?
    let runImport: AIWorkManualImportRunner
    let save: (AIWorkReceipt) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ClaudeChatImport.Preview?
    @State private var query = ""
    @State private var dates = AIImportDates()
    @State private var selection: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var attachments: [UUID: URL] = [:]
    @State private var busy = false
    @State private var status = ""
    @State private var error: String?

    init(project: String?, suggestedFolder: URL? = nil, runImport: @escaping AIWorkManualImportRunner = { try await $0() },
         save: @escaping (AIWorkReceipt) async throws -> Void) {
        self.project = project
        self.suggestedFolder = suggestedFolder
        self.runImport = runImport
        self.save = save
    }

    private var importScope: ClaudeImportChatSelection {
        ClaudeImportChatSelection(conversations: preview?.conversations ?? [], query: query,
                                  selected: selection, dates: dates)
    }

    var body: some View {
        let scope = importScope
        let selectedChats = scope.selectedChats
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AIWorkSourceIcon(source: "Claude", size: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Import Claude chats").daBinFont(21, weight: .semibold, design: .rounded)
                        .accessibilityAddTraits(.isHeader)
                    Text("One-time import · No automatic sync").daBinFont(12).foregroundStyle(Palette.muted)
                }
            }
            Label("DaBin project: " + (project ?? "Unfiled"), systemImage: "folder")
                .daBinFont(13, weight: .medium).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("claude-import-destination")
            Text("In Claude, choose Settings → Privacy → Export data, then download the export from the email.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button(preview == nil ? "Choose Claude export…" : "Choose another export…", action: chooseExport)
                .accessibilityIdentifier("claude-choose-export")
            AIImportDatePicker(selection: $dates, idPrefix: "claude-import-dates", floatsInBoard: false)
            Text("Only completed exchanges in this date range will be imported, using each reply’s recorded date.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("claude-import-date-policy")
            if let preview {
                if preview.conversations.isEmpty {
                    Text("This export has no completed text exchanges to import.").font(.callout)
                } else {
                    chatChoices(scope)
                }
                if preview.skippedReplies > 0 {
                    Text("Skipped \(preview.skippedReplies) replies with missing, unsupported, or oversized exchange data.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Import a newer export to add later exchanges. Existing saved exchanges keep their projects.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("claude-import-reimport-policy")
            if let error { Text(error).font(.callout).foregroundStyle(Palette.task).textSelection(.enabled) }
            if !status.isEmpty { Text(status).font(.callout).accessibilityIdentifier("claude-import-status") }
            if busy { ProgressView().controlSize(.small) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selectedChats.isEmpty ? "Import selected chats" : "Import \(selectedChats.count) \(selectedChats.count == 1 ? "chat" : "chats")", action: importSelection)
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(selectedChats.isEmpty).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("claude-import-selected")
            }
        }
        .disabled(busy)
        .buttonStyle(DaBinActionButtonStyle(compact: true))
        .interactiveDismissDisabled(busy)
        .padding(18)
        .frame(idealWidth: 420, maxWidth: 520, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("claude-chat-import")
        // Sheet content inherits the board's menu environment, but its anchor
        // preferences cannot reach that board. Resolve choices in this sheet.
        .daBinBubbleMenuHost()
    }

    private func chatChoices(_ scope: ClaudeImportChatSelection) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Find chats by title", text: $query)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("claude-import-chat-search")
            BuddyActionFlow(spacing: 7) {
                Text("\(scope.selectedIDs.count) chats · \(scope.selectedExchangeCount) exchanges selected")
                    .daBinFont(12, weight: .medium).accessibilityIdentifier("claude-import-selection-summary")
                Button("Select shown") { selection = scope.selectingVisible(true) }
                    .disabled(scope.visibleIDs.isEmpty || scope.visibleIDs.isSubset(of: scope.selectedIDs))
                    .accessibilityIdentifier("claude-import-select-visible")
                Button("Clear shown") { selection = scope.selectingVisible(false) }
                    .disabled(scope.visibleIDs.isDisjoint(with: scope.selectedIDs))
                    .accessibilityIdentifier("claude-import-clear-visible")
            }
            Text("\(scope.visible.count) \(scope.visible.count == 1 ? "chat" : "chats") shown in this date range")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .accessibilityIdentifier("claude-import-shown-summary")
            if scope.hiddenSelectionCount > 0 {
                Text("\(scope.hiddenSelectionCount) selected outside this title search will also be imported, within the chosen dates.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("claude-import-hidden-selection")
            }
            if scope.dateExcludedSelectionCount > 0 {
                Text("\(scope.dateExcludedSelectionCount) selected outside this date range will not be imported.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("claude-import-date-excluded-selection")
            }
            if scope.visible.isEmpty {
                Text(scope.inRange.isEmpty ? "No completed exchanges in this date range." : "No chats match this title.")
                    .daBinFont(13).foregroundStyle(Palette.muted)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(scope.visible) { conversation in
                        conversationRow(conversation)
                        Divider()
                    }
                }.padding(.vertical, 4)
            }.frame(minHeight: 100, maxHeight: 280)
        }
    }

    private func conversationRow(_ chat: ClaudeChatImport.Conversation) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Toggle(isOn: selected(chat.id)) { Text(verbatim: chat.title).lineLimit(2) }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("claude-import-chat-" + chat.id)
                Spacer(minLength: 6)
                Button {
                    if !expanded.insert(chat.id).inserted { expanded.remove(chat.id) }
                } label: {
                    Image(systemName: expanded.contains(chat.id) ? "chevron.up" : "chevron.down")
                }.buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .accessibilityLabel(expanded.contains(chat.id) ? "Hide exchanges" : "Show exchanges")
                    .accessibilityIdentifier("claude-import-expand-" + chat.id)
                    .accessibilityValue(expanded.contains(chat.id) ? "Expanded" : "Collapsed")
            }
            if let date = chat.exchanges.last?.occurredAt {
                Text("\(chat.exchanges.count) \(chat.exchanges.count == 1 ? "exchange" : "exchanges") · \(date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 19)
            }
            if expanded.contains(chat.id) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(chat.exchanges, id: \.turnID) { exchange in
                        attachmentRow(exchange)
                    }
                }.padding(.leading, 20)
            }
        }
    }

    private func attachmentRow(_ exchange: AIWorkReceipt) -> some View {
        let key = exchange.provenance(for: nil).captureID
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: exchange.prompt).lineLimit(3)
            if let reply = exchange.assistantReply {
                Text(verbatim: reply).lineLimit(2).foregroundStyle(.secondary)
            }
            if let file = attachments[key] {
                HStack {
                    Text(verbatim: file.lastPathComponent).lineLimit(1)
                    Button("Remove") { attachments.removeValue(forKey: key) }
                }
            } else {
                Button("Attach downloaded file…") {
                    Task { @MainActor in
                        if let file = await Self.chooseAttachment() {
                            attachments[key] = file
                            selection.insert(exchange.threadID)
                        }
                    }
                }
            }
        }.font(.caption)
    }

    private func selected(_ id: String) -> Binding<Bool> {
        Binding(get: { selection.contains(id) }, set: { on in
            if on { selection.insert(id) } else { selection.remove(id) }
        })
    }

    private func chooseExport() {
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.title = "Choose Claude export"
            panel.message = "Select your Claude export ZIP or the extracted conversations.json file."
            panel.allowedContentTypes = [.zip, .json]
            panel.directoryURL = suggestedFolder
            guard let url = await Self.choose(panel) else { return }
            busy = true
            error = nil
            status = ""
            preview = nil
            query = ""
            selection.removeAll()
            expanded.removeAll()
            attachments.removeAll()
            defer { busy = false }
            do {
                preview = try await ClaudeChatImport.open(url)
            } catch { self.error = error.localizedDescription }
        }
    }

    static func chooseAttachment() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Attach downloaded file"
        panel.message = "Choose the exact file you downloaded for this Claude reply (up to 10 MB)."
        panel.prompt = "Attach"
        return await choose(panel)
    }

    private static func choose(_ panel: NSOpenPanel) async -> URL? {
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { result in
                continuation.resume(returning: result == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow, window.attachedSheet == nil {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else { panel.begin(completionHandler: finish) }
        }
    }

    private func importSelection() {
        guard !busy else { return }
        // Freeze the same date-filtered receipts shown in the chooser before saving.
        // A title search may hide consented chats; a date filter may never widen it.
        let selectedChats = importScope.selectedChats
        guard !selectedChats.isEmpty else { return }
        busy = true
        error = nil
        status = ""
        Task { @MainActor in
            defer { busy = false }
            var completed = 0
            var completedExchanges = 0
            do {
                try await runImport {
                    for chat in selectedChats {
                        status = "Importing chat \(completed + 1) of \(selectedChats.count)…"
                        for exchange in chat.exchanges {
                            let work = exchange.provenance(for: nil)
                            if let file = attachments[work.captureID] {
                                let attachment = try await ClaudeChatImport.attachmentReceipt(for: work, file: file)
                                try await save(exchange)
                                try await save(attachment)
                            } else {
                                try await save(exchange)
                            }
                            completedExchanges += 1
                        }
                        selection.remove(chat.id)
                        completed += 1
                    }
                }
                status = "Import finished for \(completed) \(completed == 1 ? "chat" : "chats") · \(completedExchanges) \(completedExchanges == 1 ? "exchange" : "exchanges"). Existing saved exchanges were kept."
            } catch {
                self.error = error.localizedDescription
                status = "Previously saved exchanges are preserved. You can retry the remaining chats."
            }
        }
    }
}
