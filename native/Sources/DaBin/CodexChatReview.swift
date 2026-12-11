import Foundation

struct CodexChatReview: Identifiable {
    let workspace: String
    let workspaceName: String
    let chat: CodexProjectCatalog.Chat
    let destination: String?
    var id: [String] { [workspace, chat.id] }

    static func choices(in catalog: CodexProjectCatalog, connection: AIWorkConnection?,
                        projects: [String], limit: Int = 4, now: Date = Date()) -> [Self] {
        let selections = Dictionary(connection?.projects?.map { ($0.workspace, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        let names = Dictionary(grouping: catalog.projects) { normalizedName($0.name) }
        let destinations = Dictionary(grouping: projects, by: normalizedName)
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        return catalog.projects.flatMap { source -> [Self] in
            let saved = selections[source.workspace]
            let legacy = connection?.projects == nil && connection?.usesHistory == true && connection?.workspace == source.workspace
            // Whole-project sync already covers current and future chats.
            guard !legacy, saved.map({ $0.threadIDs != nil }) ?? true else { return [] }
            let name = normalizedName(source.name)
            let matches = destinations[name] ?? []
            let uniqueMatch = names[name]?.count == 1 && matches.count == 1 ? matches.first : nil
            let destination = saved?.destination ?? uniqueMatch
            return source.chats.compactMap { chat in
                guard chat.updatedAt >= cutoff, saved?.threadIDs?.contains(chat.id) != true else { return nil }
                return Self(workspace: source.workspace, workspaceName: source.name, chat: chat, destination: destination)
            }
        }.sorted {
            if $0.chat.updatedAt != $1.chat.updatedAt { return $0.chat.updatedAt > $1.chat.updatedAt }
            if $0.workspace != $1.workspace { return $0.workspace < $1.workspace }
            return $0.chat.id < $1.chat.id
        }.prefix(limit).map { $0 }
    }

    static func matchingWorkspace(in catalog: CodexProjectCatalog, for destination: String) -> String? {
        let matches = catalog.projects.filter { normalizedName($0.name) == normalizedName(destination) }
        return matches.count == 1 ? matches.first?.workspace : nil
    }

    private static func normalizedName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
