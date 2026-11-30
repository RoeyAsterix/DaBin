import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct ClaudeChatImportView: View {
    let project: String?
    let runImport: AIWorkManualImportRunner
    let save: (AIWorkReceipt) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ClaudeChatImport.Preview?
    @State private var selection: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var attachments: [UUID: URL] = [:]
    @State private var busy = false
    @State private var status = ""
    @State private var error: String?

    init(project: String?, runImport: @escaping AIWorkManualImportRunner = { try await $0() },
         save: @escaping (AIWorkReceipt) async throws -> Void) {
        self.project = project
        self.runImport = runImport
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Claude chats")
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text("In Claude, open Settings, then Privacy, and choose Export data. Download the export from the email.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose Claude export…", action: chooseExport)
                .accessibilityIdentifier("claude-choose-export")
            if let preview {
                if preview.conversations.isEmpty {
                    Text("This export has no completed text exchanges to import.").font(.callout)
                } else {
                    Text("Choose the conversations to save to " + (project ?? "Unfiled") + ".")
                        .font(.callout)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(preview.conversations) { conversation in
                                conversationRow(conversation)
                                Divider()
                            }
                        }.padding(.vertical, 4)
                    }.frame(minHeight: 100, maxHeight: 280)
                }
                if preview.skippedReplies > 0 {
                    Text("Skipped \(preview.skippedReplies) replies with missing, unsupported, or oversized exchange data.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(Palette.task).textSelection(.enabled) }
            if !status.isEmpty { Text(status).font(.callout).accessibilityIdentifier("claude-import-status") }
            if busy { ProgressView().controlSize(.small) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import selected chats", action: importSelection)
                    .disabled(selection.isEmpty).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("claude-import-selected")
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .padding(18)
        .frame(idealWidth: 420, maxWidth: 520, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("claude-chat-import")
    }

    private func conversationRow(_ chat: ClaudeChatImport.Conversation) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Toggle(isOn: selected(chat.id)) { Text(verbatim: chat.title).lineLimit(2) }
                    .toggleStyle(.checkbox)
                Spacer(minLength: 6)
                Button {
                    if !expanded.insert(chat.id).inserted { expanded.remove(chat.id) }
                } label: {
                    Image(systemName: expanded.contains(chat.id) ? "chevron.up" : "chevron.down")
                        .frame(minWidth: 18, minHeight: 18)
                }.buttonStyle(.borderless)
                    .accessibilityLabel(expanded.contains(chat.id) ? "Hide exchanges" : "Show exchanges")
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
            guard let url = await Self.choose(panel) else { return }
            busy = true
            error = nil
            status = ""
            preview = nil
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
        guard !busy, let preview, !selection.isEmpty else { return }
        busy = true
        error = nil
        status = ""
        Task { @MainActor in
            defer { busy = false }
            var completed = 0
            do {
                try await runImport {
                    for chat in preview.conversations where selection.contains(chat.id) {
                        for exchange in chat.exchanges {
                            let work = exchange.provenance(for: nil)
                            if let file = attachments[work.captureID] {
                                let attachment = try await ClaudeChatImport.attachmentReceipt(for: work, file: file)
                                try await save(exchange)
                                try await save(attachment)
                            } else {
                                try await save(exchange)
                            }
                        }
                        selection.remove(chat.id)
                        completed += 1
                    }
                }
                status = completed == 1 ? "Selected chat is saved in DaBin." : "Selected chats are saved in DaBin."
            } catch {
                self.error = error.localizedDescription
                status = "Previously saved exchanges are preserved. You can retry the remaining chats."
            }
        }
    }
}
