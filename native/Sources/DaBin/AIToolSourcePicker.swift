import SwiftUI

/// Kept for the lifetime of Settings so changing a tab doesn't reset an explicit
/// tool or destination. Entering a different project supplies a fresh default.
@MainActor
final class AIToolSetupSession: ObservableObject {
    @Published var selectedProvider: AIToolProvider?
    @Published private(set) var foundFolders: [AIExportFolderSuggestion] = []

    func showFoundFolders(_ folders: [AIExportFolderSuggestion]) {
        foundFolders = folders
        guard let first = folders.first else { return }
        if !folders.contains(where: { $0.provider == selectedProvider }) {
            selectedProvider = first.provider
        }
    }
    @Published private var chosenDestination: Destination?

    private struct Destination {
        let context: String?
        let project: String?
    }

    func destination(context: String?, unfiledOnly: Bool = false, available: [String], global: String?) -> String? {
        guard context != nil || unfiledOnly else { return global.flatMap { available.contains($0) ? $0 : nil } }
        guard context.map(available.contains) ?? true else { return nil }
        guard let chosenDestination, chosenDestination.context == context else { return context }
        return chosenDestination.project.flatMap { available.contains($0) ? $0 : nil }
    }

    func choose(_ project: String?, in context: String?) {
        chosenDestination = Destination(context: context, project: project)
    }
}

@MainActor
struct AIToolSourcePicker: View {
    let tools: [AIToolProvider]
    let selection: AIToolProvider
    let results: [AIToolDiscoveryResult]
    let connected: Set<AIToolProvider>
    let suggested: AIToolProvider?
    var foundFolders: Set<AIToolProvider> = []
    var compact = false
    let choose: (AIToolProvider) -> Void
    @Environment(\.daBinAccent) private var accent
    @State private var expanded = false
    @State private var query = ""
    private let limit = 4

    private var visibleTools: [AIToolProvider] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !filter.isEmpty { return tools.filter { $0.title.localizedStandardContains(filter) } }
        if expanded { return tools }
        var first = Array(tools.prefix(limit))
        if !first.contains(selection), !first.isEmpty {
            first[first.count - 1] = selection
        }
        return first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if tools.count > limit {
                TextField("Find a tool", text: $query)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Find an AI tool")
                    .accessibilityIdentifier("ai-tools-find-provider")
            }
            LazyVGrid(columns: compact ? [GridItem(.adaptive(minimum: 118), spacing: 6)]
                      : [GridItem(.flexible())], alignment: .leading, spacing: 5) {
                ForEach(visibleTools) { tool in
                    let selected = tool == selection
                    Button {
                        choose(tool)
                        query = ""
                        expanded = false
                    } label: {
                        HStack(spacing: 8) {
                            AIToolProviderIcon(provider: tool, result: results.first { $0.id == tool })
                                .scaleEffect(0.65).frame(width: 22, height: 24).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.title).daBinFont(12, weight: selected ? .semibold : .medium)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                Text(status(tool)).daBinFont(11).foregroundStyle(Palette.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if connected.contains(tool) || suggested == tool {
                                Image(systemName: connected.contains(tool) ? "link" : "sparkles")
                                    .font(.caption2).foregroundStyle(accent).accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                        .background(selected ? accent.opacity(0.16) : Palette.soft, in: RoundedRectangle(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent : Palette.line) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(tool.title)
                    .accessibilityValue(status(tool))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("ai-tool-choose-" + tool.rawValue)
                }
            }
            if visibleTools.isEmpty {
                Text("No tools match your search.").daBinFont(12).foregroundStyle(Palette.muted)
            }
            if tools.count > limit {
                Button(expanded ? "Show fewer tools" : "All tools (\(tools.count))") {
                    expanded.toggle()
                    query = ""
                }
                .buttonStyle(.link).daBinFont(12)
                .accessibilityIdentifier("ai-tools-toggle-catalog")
            }
        }
    }

    private func status(_ tool: AIToolProvider) -> String {
        if connected.contains(tool) { return "Connection saved" }
        if foundFolders.contains(tool) { return "Export folder found" }
        if results.contains(where: { $0.id == tool && $0.folderURL != nil }) { return "History folder found" }
        if results.contains(where: { $0.id == tool && $0.applicationURL != nil }) { return "App detected" }
        switch tool {
        case .codex: return "Select history"
        case .claude: return "Import conversations"
        case .figma: return "Save a Make link"
        case .chatgpt, .cursor, .windsurf, .discovered: return "Import exported files"
        }
    }
}
