import AppKit
import SwiftUI

@MainActor
struct MCPServerReview: View {
    @ObservedObject var state: AppState
    let selection: MCPConnectionsView.ServerSelection
    let defaults: UserDefaults
    let close: () -> Void
    @ObservedObject private var store: CaptureStore
    @State private var project: String?
    @State private var available: [String]?
    @State private var message: String?
    @State private var request: Task<Void, Never>?
    @State private var opening = false
    @State private var shownCount = 12
    @State private var catalogQuery = ""

    init(state: AppState, selection: MCPConnectionsView.ServerSelection, defaults: UserDefaults, close: @escaping () -> Void) {
        self.state = state
        self.store = state.store
        self.selection = selection
        self.defaults = defaults
        self.close = close
        _project = State(initialValue: state.libraryProject ?? state.aiWorkSync.selectedProject)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(Palette.muted)
                Text(verbatim: selection.server.name).daBinFont(18, weight: .semibold).lineLimit(2)
                Spacer()
                Button("Back", action: close)
                    .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("mcp-close-review")
            }
            VStack(alignment: .leading, spacing: 12) {
                Label("Configured in " + selection.source.host.title, systemImage: "app.connected.to.app.below.fill")
                    .daBinFont(14, weight: .medium)
                if selection.server.disabled {
                    Text("Disabled in its source configuration.").daBinFont(13).foregroundStyle(Palette.muted)
                        .accessibilityIdentifier("mcp-disabled")
                } else if let endpoint = selection.server.endpoint {
                    catalogSection(endpoint)
                } else {
                    Text("Use this integration in " + selection.source.host.title + " with its existing connection settings.")
                        .daBinFont(13).foregroundStyle(Palette.muted)
                }
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: selection.source.host.bundleID) {
                    Button("Open " + selection.source.host.title) {
                        opening = true
                        Task {
                            defer { opening = false }
                            do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                            catch { message = "The source app could not be opened." }
                        }
                    }.buttonStyle(DaBinActionButtonStyle(compact: true)).disabled(opening)
                }
                if let message { Text(message).daBinFont(12).foregroundStyle(Palette.task) }
                Divider()
                Text("Recorded use").daBinFont(14, weight: .semibold)
                DaBinChoiceMenu("Project", heading: .projectChoice, selection: $project,
                                values: [nil] + state.projectNames.map(Optional.some), symbol: "folder") { $0 ?? "All projects" }
                    .accessibilityIdentifier("mcp-review-project")
                MCPRecordedExchangeList(exchanges: MCPRecordedExchanges(captures: store.captures,
                    server: selection.server.name, host: selection.source.host, project: project), project: project) { id in
                    state.openAIWorkThread(id)
                    if state.aiWorkThreadCaptureID == id { close() }
                }.id(project)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { request?.cancel() }
    }

    private func catalogSection(_ endpoint: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: endpoint.absoluteString).daBinFont(12).textSelection(.enabled)
            Text("List the tool names this server offers. It receives an anonymous request from your Mac.")
                .daBinFont(13).foregroundStyle(Palette.muted)
            Button(request != nil ? "Checking…" : (available == nil ? "List available tools" : "Refresh tool list")) {
                guard request == nil else { return }
                message = nil
                request = Task {
                    defer { request = nil }
                    do {
                        let id = selection.source.id
                        let grant = selection.source.bookmark
                        guard let current = MCPConfigurationAccess.load(from: defaults).first(where: { $0.id == id && $0.bookmark == grant }) else {
                            throw MCPConfigError.stale
                        }
                        let fresh = await Task.detached(priority: .userInitiated) { MCPConfigurationAccess.review(current) }.value
                        try Task.checkCancellation()
                        guard fresh.error == nil,
                              fresh.servers.contains(where: { $0 == selection.server && $0.endpoint == endpoint }),
                              MCPConfigurationAccess.load(from: defaults).contains(where: { $0.id == id && $0.bookmark == grant }) else {
                            throw MCPConfigError.stale
                        }
                        let names = try await MCPToolCatalog.list(endpoint: endpoint)
                        guard !Task.isCancelled else { return }
                        available = names
                    } catch {
                        guard !Task.isCancelled else { return }
                        available = nil
                        message = (error as? MCPConfigError)?.localizedDescription ?? (error as? MCPCatalogError)?.localizedDescription ?? "The server could not be reached. Try again or open the source app."
                    }
                }
            }.buttonStyle(DaBinActionButtonStyle(compact: true)).disabled(request != nil)
                .accessibilityIdentifier("mcp-list-tools")
            if let available {
                if available.isEmpty { Text("This server currently lists no tools.").daBinFont(12) }
                if available.count > 12 || !catalogQuery.isEmpty {
                    TextField("Find a tool", text: $catalogQuery)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("Find a tool in this catalog")
                        .accessibilityIdentifier("mcp-find-tool")
                        .onChange(of: catalogQuery) { _, _ in shownCount = 12 }
                }
                let query = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                let matches = query.isEmpty ? available : available.filter { $0.localizedStandardContains(query) }
                if !available.isEmpty && matches.isEmpty { Text("No matching tools.").daBinFont(12) }
                ForEach(matches.prefix(shownCount), id: \.self) { name in
                    Label(name, systemImage: "wrench").daBinFont(12).textSelection(.enabled)
                }
                if matches.count > shownCount { Button("Show more tools") { shownCount += 12 }.buttonStyle(.link) }
            }
        }
    }
}
