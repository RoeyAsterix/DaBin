import SwiftUI

@MainActor
struct CodexImportProjectChoices: View {
    struct Project: Identifiable {
        let path: String
        let name: String
        let count: Int?
        let connected: Bool

        var id: String { path }
        var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }
        var chatCount: String? {
            count.map { $0 == 1 ? String(localized: "1 chat") : String(localized: "\($0) chats") }
        }
    }

    let projects: [Project]
    let selected: String?
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinTextSize) private var textSize
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var search = ""
    @State private var keyboardPath: String?

    private var rowHeight: CGFloat { max(48, textSize.points(37) + 10) }

    private var matches: [Project] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return projects }
        return projects.filter {
            $0.name.localizedStandardContains(query) || $0.path.localizedStandardContains(query)
                || (query.hasPrefix("~") && $0.displayPath.localizedStandardContains(query))
        }
    }

    var body: some View {
        let choices = matches
        let current = keyboardPath.flatMap { path in choices.first { $0.path == path } } ?? choices.first
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.muted).accessibilityHidden(true)
                ProjectSearchField(text: $search, wantsFocus: true,
                    move: { step in move(step, from: current, in: choices) },
                    submit: { if let current { select(current) } }, cancel: { dismiss() },
                    placeholder: String(localized: "Search projects"), accessibilityID: "codex-project-project-search")
                    .frame(height: max(22, textSize.points(22)))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background {
                if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .command) }
                else { RoundedRectangle(cornerRadius: 8).fill(Palette.soft) }
            }

            if choices.isEmpty {
                Text(projects.isEmpty ? "No Codex projects found" : "No matching projects")
                    .daBinFont(12).foregroundStyle(Palette.muted)
                    .padding(.vertical, 12).frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(choices) { project in
                                row(project, highlighted: current?.path == project.path)
                                    .id(project.path)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(choices.count, 6)) * rowHeight)
                    .onAppear {
                        if let selected, choices.contains(where: { $0.path == selected }) {
                            keyboardPath = selected
                            proxy.scrollTo(selected)
                        }
                    }
                    .onChange(of: current?.path) { _, path in if let path { proxy.scrollTo(path) } }
                }
            }
        }
        .padding(9).frame(width: 332)
        .background(Palette.surface)
        .onChange(of: search) { _, _ in keyboardPath = matches.first?.path }
        .onExitCommand { dismiss() }
    }

    private func row(_ project: Project, highlighted: Bool) -> some View {
        Button { select(project) } label: {
            HStack(spacing: 9) {
                Image(systemName: project.connected ? "link" : "folder")
                    .foregroundStyle(project.connected ? accent : Palette.muted)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: project.name).daBinFont(13, weight: .medium).lineLimit(1)
                        .foregroundStyle(Palette.foreground)
                    Text(verbatim: project.displayPath).daBinFont(12)
                        .foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let count = project.chatCount {
                    Text(verbatim: count).daBinFont(12).monospacedDigit()
                        .foregroundStyle(Palette.muted).fixedSize()
                }
                if selected == project.path {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 9).frame(height: rowHeight).contentShape(Rectangle())
        }
        .buttonStyle(DaBinMenuRowButtonStyle(highlighted: highlighted, grouped: workspaceStyle.usesRoundedSurfaces))
        .accessibilityLabel(Text(verbatim: project.name))
        .accessibilityValue(Text(verbatim: [project.connected ? String(localized: "Connected") : nil, project.chatCount]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityHint(Text(verbatim: project.path))
        .accessibilityAddTraits(selected == project.path ? .isSelected : [])
        .accessibilityIdentifier("codex-project-workspace-" + project.path)
        .help(Text(verbatim: project.path))
    }

    private func move(_ step: Int, from current: Project?, in choices: [Project]) {
        guard let current, let index = choices.firstIndex(where: { $0.path == current.path }) else { return }
        keyboardPath = choices[max(0, min(choices.count - 1, index + step))].path
    }

    private func select(_ project: Project) {
        choose(project.path)
        dismiss()
    }
}
