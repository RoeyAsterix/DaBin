import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct FigmaMakeImportView: View {
    let project: String?
    let runImport: AIWorkManualImportRunner
    let save: (AIWorkReceipt) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var title = ""
    @State private var prompt = ""
    @State private var reply = ""
    @State private var mcpServerNames = ""
    @State private var date = Date()
    @State private var usesExplicitTime = false
    @State private var file: URL?
    @State private var choosingFile = false
    @State private var saving = false
    @State private var message: String?

    init(project: String?, runImport: @escaping AIWorkManualImportRunner = { try await $0() },
         save: @escaping (AIWorkReceipt) async throws -> Void) {
        self.project = project
        self.runImport = runImport
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AIWorkSourceIcon(source: "Figma Make", size: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Save Figma Make work").daBinFont(21, weight: .semibold, design: .rounded)
                        .accessibilityAddTraits(.isHeader)
                    Text("Save one exchange · No automatic sync").daBinFont(12).foregroundStyle(Palette.muted)
                }
            }
            Label("DaBin project: " + (project ?? "Unfiled"), systemImage: "folder")
                .daBinFont(13, weight: .medium).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("figma-make-destination")
            Text("Save the link and messages you choose. Attach the exported ZIP or asset to keep that exact file version.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    field("Figma Make link") {
                        TextField("https://www.figma.com/make/…", text: $link)
                            .accessibilityIdentifier("figma-make-link")
                    }
                    field("Title") {
                        TextField(FigmaMakeImport.editorFile(link)?.title ?? "Use the file title from the link", text: $title)
                            .accessibilityIdentifier("figma-make-title")
                    }
                    field("Prompt (optional)") {
                        TextField("Paste your prompt", text: $prompt, axis: .vertical).lineLimit(2...5)
                            .accessibilityIdentifier("figma-make-prompt")
                    }
                    field("Reply (optional)") {
                        TextField("Paste the Make reply", text: $reply, axis: .vertical).lineLimit(2...5)
                            .accessibilityIdentifier("figma-make-reply")
                    }
                    field("MCP servers used (optional)") {
                        TextField("Server names, separated by commas", text: $mcpServerNames)
                            .accessibilityIdentifier("figma-make-mcp-servers")
                    }
                    DaBinDateField(title: "Date", selection: Binding(get: { date }, set: {
                        date = $0
                        usesExplicitTime = true
                    }), id: "figma-make-date", includesTime: true, floatsInBoard: false)
                    if let file {
                        HStack {
                            Image(systemName: "paperclip")
                            Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove file") { self.file = nil }
                        }
                    } else {
                        Button("Choose exported file…") { choosingFile = true }
                            .accessibilityIdentifier("figma-make-choose-export")
                    }
                    Text("Optional · One export up to 10 MiB. In Figma Make, choose Download code from File actions to get a ZIP.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("DaBin won’t read later edits automatically. Existing saved exchanges keep their projects.")
                        .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("figma-make-import-policy")
                }.padding(2)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("figma-make-error")
            }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save to DaBin", action: submit)
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("figma-make-save")
            }
        }
        .disabled(saving)
        .buttonStyle(DaBinActionButtonStyle(compact: true))
        .interactiveDismissDisabled(saving)
        .padding(18)
        .frame(minWidth: 330, idealWidth: 420, maxWidth: 480, minHeight: 365, idealHeight: 575, maxHeight: 660)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let selected): file = selected; message = nil
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription }
            }
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout.weight(.medium))
            content().textFieldStyle(.roundedBorder).accessibilityLabel(label)
        }
    }

    private func submit() {
        guard !saving else { return }
        let draft = FigmaMakeImport(link: link, title: title, prompt: prompt, reply: reply,
                                    occurredAt: usesExplicitTime ? date : Date(), usesExplicitTime: usesExplicitTime,
                                    file: file,
                                    mcpServerNames: mcpServerNames)
        saving = true
        message = nil
        Task {
            defer { saving = false }
            do {
                try await runImport {
                    let receipt = try await Task.detached(priority: .utility) { try draft.receipt() }.value
                    try await save(receipt)
                }
                dismiss()
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
