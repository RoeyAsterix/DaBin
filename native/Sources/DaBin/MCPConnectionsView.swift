import AppKit
import SwiftUI

@MainActor
struct MCPConnectionsView: View {
    @ObservedObject var state: AppState
    var defaults = UserDefaults.standard
    @State private var expanded = false
    @State private var revision = 0
    @State private var suggestions: [MCPHost: URL] = [:]
    @State private var reviews: [MCPConfigurationReview] = []
    @State private var linkedCount = 0
    @State private var query = ""
    @State private var shown: [UUID: Int] = [:]
    @State private var adding = false
    @State private var host = MCPHost.codex
    @State private var choosing = false
    @State private var status: String?
    @State private var review: ServerSelection?

    struct ServerSelection: Identifiable {
        let source: MCPConfigurationLink
        let server: MCPServerDeclaration
        var id: String { source.id.uuidString + "/" + server.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
                if !expanded { review = nil; adding = false; query = ""; shown = [:] }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("MCP connections", systemImage: "puzzlepiece.extension").daBinFont(14, weight: .semibold)
                        if !expanded, linkedCount > 0 || !suggestions.isEmpty {
                            Text(linkedCount > 0
                                 ? (linkedCount == 1 ? "1 linked configuration" : "\(linkedCount) linked configurations")
                                 : (suggestions.count == 1 ? "1 configuration found" : "\(suggestions.count) configurations found"))
                                .daBinFont(12).foregroundStyle(Palette.muted)
                        }
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("ai-tools-mcp-connections")
            if expanded, let review {
                MCPServerReview(state: state, selection: review, defaults: defaults) { self.review = nil }
                    .id(review.id)
            } else if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if !reviews.isEmpty {
                        directory
                        Button(adding ? "Hide setup options" : "Add a configuration…") { adding.toggle() }
                            .buttonStyle(DaBinActionButtonStyle(compact: true))
                            .accessibilityValue(adding ? "Expanded" : "Collapsed")
                            .accessibilityIdentifier("mcp-add-configuration")
                    }
                    if reviews.isEmpty && linkedCount > 0 {
                        ProgressView("Reading linked configurations…").controlSize(.small)
                    } else if reviews.isEmpty || adding { setup }
                    if let status { Text(verbatim: status).daBinFont(12).foregroundStyle(Palette.task) }
                }
                .disabled(choosing)
                .padding(.top, 6)
            }
        }
        .task(id: revision) {
            linkedCount = MCPConfigurationAccess.load(from: defaults).count
            let found = await Task.detached(priority: .utility) { MCPConfiguration.suggestions() }.value
            if !Task.isCancelled { suggestions = found }
        }
        .task(id: Reload(expanded: expanded, revision: revision)) {
            if expanded { await refresh() }
        }
    }

    private struct Reload: Equatable {
        let expanded: Bool
        let revision: Int
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Choose an AI app’s settings file to review its integrations.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(MCPHost.allCases) { found in
                if let url = suggestions[found],
                   !reviews.contains(where: { $0.link.host == found && $0.link.selectedPath == url.standardizedFileURL.path }) {
                    Button { choose(found, suggested: url) } label: {
                        Label("Review " + found.title + " configuration…", systemImage: "doc.text.magnifyingglass")
                    }.buttonStyle(DaBinActionButtonStyle(compact: true))
                        .accessibilityIdentifier("mcp-suggestion-" + found.rawValue)
                }
            }
            BuddyActionFlow(spacing: 8) {
                DaBinChoiceMenu("Configuration source", heading: .aiTool, selection: $host,
                                values: MCPHost.allCases, symbol: "app.connected.to.app.below.fill") { $0.title }
                Button("Choose configuration…") { choose(host, suggested: suggestions[host]) }
                    .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("mcp-choose-file")
                if reviews.isEmpty { refreshButton }
            }
            MCPWorkspaceDiscoveryButton { host, url in choose(host, suggested: url) }
        }
    }

    private var refreshButton: some View {
        Button("Refresh") { revision += 1 }.buttonStyle(.link)
            .accessibilityLabel("Refresh MCP configurations")
    }

    private var directory: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = reviews.compactMap { $0.matching(term) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Linked configurations").daBinFont(13, weight: .semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                refreshButton
            }
            if reviews.count > 1 || reviews.contains(where: { $0.servers.count > 5 }) || !query.isEmpty {
                TextField("Find a server or source", text: $query).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Find a server or source").accessibilityIdentifier("mcp-find-server")
            }
            if matches.isEmpty {
                Text("No matching servers or sources.").daBinFont(12).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("mcp-no-server-matches")
            }
            ForEach(matches) { item in configuration(item) }
        }
        .onChange(of: query) { _, _ in shown = [:] }
    }

    private func refresh() async {
        let links = MCPConfigurationAccess.load(from: defaults)
        let found = await Task.detached(priority: .utility) { links.map(MCPConfigurationAccess.review) }.value
        if !Task.isCancelled { reviews = found }
    }

    private func configuration(_ item: MCPConfigurationReview) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(item.link.host.title + " · " + item.link.fileName).daBinFont(13, weight: .semibold)
            Text(verbatim: (item.link.selectedPath as NSString).abbreviatingWithTildeInPath)
                .daBinFont(11).lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.muted).help(item.link.selectedPath)
            if let error = item.error {
                Text(error).daBinFont(12).foregroundStyle(Palette.task)
                Button("Reconnect…") {
                    choose(item.link.host, suggested: URL(fileURLWithPath: item.link.selectedPath), replace: item.link.id)
                }.buttonStyle(.link)
            } else if item.servers.isEmpty {
                Text("No server declarations in this file.").daBinFont(12).foregroundStyle(Palette.muted)
            } else {
                ForEach(item.servers.prefix(shown[item.id] ?? 5)) { server in
                    Button { review = ServerSelection(source: item.link, server: server) } label: {
                        HStack {
                            Text(verbatim: server.name).daBinFont(13, weight: .medium).lineLimit(2)
                            Spacer(minLength: 4)
                            Text(server.disabled ? "Disabled" : "Review").daBinFont(12).foregroundStyle(Palette.muted)
                            Image(systemName: "chevron.right").font(.caption2)
                        }.contentShape(Rectangle()).padding(.vertical, 2)
                    }.buttonStyle(.plain).accessibilityLabel("Review " + server.name + " in " + item.link.host.title)
                        .accessibilityIdentifier("mcp-review-" + item.link.host.rawValue + "-" + server.name)
                }
                if item.servers.count > (shown[item.id] ?? 5) {
                    Button("Show more servers") { shown[item.id, default: 5] += 10 }
                        .buttonStyle(.link)
                        .accessibilityLabel("Show more servers in " + item.link.host.title + " " + item.link.fileName)
                        .accessibilityIdentifier("mcp-more-" + item.id.uuidString)
                }
            }
            Button("Forget configuration") {
                persist(MCPConfigurationAccess.load(from: defaults).filter { $0.id != item.id })
            }.buttonStyle(.link).daBinFont(12).accessibilityIdentifier("mcp-forget-" + item.link.id.uuidString)
        }.padding(10).background(Palette.soft.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
    }

    private func persist(_ links: [MCPConfigurationLink]) {
        do {
            try MCPConfigurationAccess.save(links, to: defaults)
            status = nil
            revision += 1
        } catch { status = "DaBin could not save this configuration choice." }
    }

    private func choose(_ host: MCPHost, suggested: URL?, replace: UUID? = nil) {
        guard !choosing else { return }
        let panel = NSOpenPanel()
        panel.title = "Review " + host.title + " configuration"
        panel.prompt = "Allow read access"
        panel.message = "Choose the MCP settings file. DaBin can read server names and remember this file until you forget it."
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.directoryURL = suggested?.deletingLastPathComponent()
        if let suggested { panel.nameFieldStringValue = suggested.lastPathComponent }
        choosing = true
        status = nil
        Task {
            defer { choosing = false }
            let accepted: Bool = await withCheckedContinuation { continuation in
                let done: (NSApplication.ModalResponse) -> Void = { continuation.resume(returning: $0 == .OK) }
                if let window = NSApp.keyWindow?.attachedSheet ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: done) }
                else { panel.begin(completionHandler: done) }
            }
            guard accepted, let url = panel.url else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            do {
                let original = MCPConfigurationAccess.load(from: defaults)
                let id = replace ?? original.first { $0.host == host && $0.selectedPath == url.standardizedFileURL.path }?.id ?? UUID()
                let link = try await Task.detached(priority: .userInitiated) {
                    try MCPConfigurationAccess.makeLink(host: host, selected: url, id: id)
                }.value
                var links = MCPConfigurationAccess.load(from: defaults)
                if let replace, !links.contains(where: { $0.id == replace }) { return }
                links.removeAll { $0.id == id || ($0.host == host && $0.selectedPath == link.selectedPath) }
                links.append(link)
                persist(links)
            } catch {
                status = (error as? MCPConfigError)?.localizedDescription ?? "DaBin could not remember this file. Choose it again."
            }
        }
    }
}
