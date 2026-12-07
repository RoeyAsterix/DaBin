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

/// Floating forms own their surface: the in-board popover host provides
/// placement and dismissal, but deliberately does not paint behind content.
@MainActor
struct AIWorkFilterPanel: View {
    @Binding var filter: AIWorkFilter
    let servers: [String]
    let idPrefix: String
    let dismiss: () -> Void
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @Environment(\.bubbleMenuWidth) private var availableWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("AI filters", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                    .accessibilityLabel("Close AI filters")
                    .accessibilityIdentifier(idPrefix + "-ai-filter-close")
            }
            AIWorkFilterControls(filter: $filter, servers: servers, idPrefix: idPrefix)
            Button { filter = AIWorkFilter() } label: {
                Label("Clear AI filters", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
            .disabled(!filter.isActive)
            .accessibilityIdentifier(idPrefix + "-ai-filter-clear")
        }
        .font(.system(size: 12))
        .foregroundStyle(Palette.foreground)
        .padding(12)
        .frame(width: availableWidth > 0 ? min(280, availableWidth) : 280, alignment: .leading)
        .background {
            if workspaceStyle.usesRoundedSurfaces {
                DaBinBubbleSurface(tint: accent, role: .card)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.surface)
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line) }
            }
        }
        .environment(\.opaqueBubbleMenuFaces, true)
        .onExitCommand(perform: dismiss)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(idPrefix + "-ai-filter-panel")
        .daBinFormMenuHost()
    }
}
