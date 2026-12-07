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
    let choose: (AIToolProvider) -> Void
    @Environment(\.daBinAccent) private var accent
    @State private var expanded = false
    @State private var query = ""
    private let limit = 4

    private var visibleTools: [AIToolProvider] {
        if expanded {
            let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return filter.isEmpty ? tools : tools.filter { $0.title.localizedStandardContains(filter) }
        }
        var first = Array(tools.prefix(limit))
        if !first.contains(selection), !first.isEmpty {
            first[first.count - 1] = selection
        }
        return first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if expanded && tools.count > limit {
                TextField("Find a tool", text: $query)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Find an AI tool")
                    .accessibilityIdentifier("ai-tools-find-provider")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(visibleTools) { tool in
                    let selected = tool == selection
                    Button {
                        choose(tool)
                        query = ""
                        expanded = false
                    } label: {
                        HStack(spacing: 5) {
                            AIToolProviderIcon(provider: tool, result: results.first { $0.id == tool })
                                .scaleEffect(0.65).frame(width: 22, height: 24).accessibilityHidden(true)
                            Text(tool.title).daBinFont(12, weight: selected ? .semibold : .regular)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if connected.contains(tool) || suggested == tool {
                                Image(systemName: connected.contains(tool) ? "link" : "sparkles")
                                    .font(.caption2).foregroundStyle(accent).accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .background(selected ? accent.opacity(0.16) : Palette.soft, in: RoundedRectangle(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent : Palette.line) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(tool.title)
                    .accessibilityValue(connected.contains(tool) ? "Connected" : (suggested == tool ? "Suggested" : ""))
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
}
