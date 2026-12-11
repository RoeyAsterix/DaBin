import SwiftUI

@MainActor
struct MCPWorkspaceDiscoveryButton: View {
    let onSelected: (MCPHost, URL) -> Void
    @State private var matches: [MCPWorkspaceConfiguration] = []
    @State private var message: String?
    @State private var search: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                search = Task { await findConfigurations() }
            } label: {
                Label("Find in project folder…", systemImage: "magnifyingglass")
            }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .disabled(search != nil)
            .accessibilityIdentifier("mcp-find-in-project")
            if let message {
                Text(message).daBinFont(12).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(matches) { match in
                Button { onSelected(match.host, match.file) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review " + match.host.title + " configuration")
                        Text(verbatim: match.relativePath).daBinFont(12).foregroundStyle(Palette.muted)
                    }
                }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("mcp-project-source-" + match.host.rawValue)
            }
        }
        .onDisappear { search?.cancel(); search = nil }
    }

    private func findConfigurations() async {
        defer { search = nil }
        guard let folder = await AIExportFolderPanel.select(title: "Find project integrations",
            message: "Choose a project folder. DaBin checks the settings locations for Codex, Cursor and VS Code.",
            prompt: "Find configurations") else { return }
        defer { folder.stopAccessingSecurityScopedResource() }
        do {
            try Task.checkCancellation()
            let found = try await Task.detached(priority: .utility) {
                try MCPWorkspaceConfiguration.find(in: folder)
            }.value
            try Task.checkCancellation()
            matches = found
            message = found.isEmpty ? "No supported project configurations found in " + folder.lastPathComponent + "."
                : "Choose a configuration to review in " + folder.lastPathComponent + "."
        } catch is CancellationError {
            return
        } catch {
            matches = []
            message = "DaBin couldn’t check this folder. Choose it again to allow access."
        }
    }
}
