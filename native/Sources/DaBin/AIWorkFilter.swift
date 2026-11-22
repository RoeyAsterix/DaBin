import SwiftUI

/// Source app includes ordinary clipboard captures. These refinements match
/// provenance on AI work only, so a copied URL or prompt cannot imply MCP use.
struct AIWorkFilter: Hashable {
    static let tools = ["Claude", "Codex", "Figma Make"]

    var tool: String?
    var mcpServer: String?
    var approvedOnly = false
    var onlyAIWork = false
    var isActive: Bool { onlyAIWork || tool != nil || mcpServer != nil || approvedOnly }

    func matches(_ capture: Capture) -> Bool {
        guard isActive else { return true }
        guard let work = capture.aiWork else { return false }
        if approvedOnly && capture.aiApproval == nil { return false }
        if let tool, work.source != tool { return false }
        if let mcpServer { return work.mcpServers?.contains(mcpServer) == true }
        return true
    }

    static func availableServers(in captures: [Capture], tool: String? = nil) -> [String] {
        var names = Set<String>()
        for capture in captures where capture.deletedAt == nil {
            guard let work = capture.aiWork, tool == nil || tool == work.source else { continue }
            if let servers = work.mcpServers { names.formUnion(servers) }
        }
        return names.sorted()
    }
}

@MainActor
struct AIWorkFilterControls: View {
    @Binding var filter: AIWorkFilter
    let servers: [String]
    let idPrefix: String
    @Environment(\.colorScheme) private var scheme

    private var serverChoices: [String] {
        // Keep a stale selection removable after the last matching card is deleted.
        if let selected = filter.mcpServer, !servers.contains(selected) { return (servers + [selected]).sorted() }
        return servers
    }

    var body: some View {
        Toggle("AI work only", isOn: $filter.onlyAIWork)
            .toggleStyle(.checkbox).accessibilityIdentifier(idPrefix + "-ai-work-only")
        DaBinChoiceMenu("AI tool", heading: .aiTool, selection: $filter.tool,
                        values: [nil] + AIWorkFilter.tools.map(Optional.some), symbol: "sparkles",
                        image: { tool in
                            guard let tool,
                                  let icon = AIWorkSpeakerIcons.image(user: false, source: tool, scheme: scheme) else { return nil }
                            return Image(nsImage: icon)
                        }) { $0 ?? "All tools" }
            .accessibilityIdentifier(idPrefix + "-ai-tool-picker")
        let values = serverChoices
        DaBinChoiceMenu("MCP server", heading: .mcpServer, selection: $filter.mcpServer,
                        values: [nil] + values.map(Optional.some), symbol: "puzzlepiece.extension") {
            $0 ?? (values.isEmpty ? "No recorded servers" : "All servers")
        }
        .disabled(values.isEmpty)
        .accessibilityIdentifier(idPrefix + "-mcp-server-picker")
        Toggle("Approved versions only", isOn: $filter.approvedOnly)
            .toggleStyle(.checkbox).accessibilityIdentifier(idPrefix + "-approved-only")
    }
}
