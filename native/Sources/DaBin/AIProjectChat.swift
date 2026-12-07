import Foundation

/// A connection-scoped conversation, including chats which have not produced a file.
/// This is transient browsing metadata, not a new capture or a file retention claim.
struct AIProjectChat: Identifiable, Equatable, Sendable {
    let source: String
    let workspace: String
    let threadID: String
    let title: String
    let updatedAt: Date
    let destination: String?

    var id: String { CodexCacheDigest.filename([source, workspace, threadID, destination ?? ""]) }
}

/// Uses the same scoped catalog as the import picker. A chat moved between
/// workspaces has a neutral label until its matching visible history is opened.
@MainActor enum AIProjectChatCatalog {
    static func discover(in folder: URL, selections: [AIWorkSyncController.ProjectSelection],
                         membership: CodexSessionMembership) async throws -> [AIProjectChat] {
        guard !selections.isEmpty else { return [] }
        let catalog = try await CodexProjectCatalog.discover(in: folder)
        var result: [AIProjectChat] = []
        for selection in selections {
            try Task.checkCancellation()
            var chats = catalog.projects.first { $0.workspace == selection.workspace }?.chats ?? []
            // Explicit selection needs no membership reads for unrelated chats.
            let scoped = CodexProjectCatalog(projects: catalog.projects, unreadableFiles: catalog.unreadableFiles,
                rollouts: catalog.rollouts.filter { selection.threadIDs?.contains($0.threadID) != false })
            _ = try await scoped.discoverMovedChats(for: selection.workspace, in: folder,
                selected: selection.threadIDs ?? [], membership: membership) { chats.append($0) }
            for chat in chats where selection.threadIDs?.contains(chat.id) != false {
                result.append(AIProjectChat(source: "Codex", workspace: selection.workspace,
                    threadID: chat.id, title: chat.title, updatedAt: chat.updatedAt,
                    destination: selection.destination))
            }
        }
        try Task.checkCancellation()
        return result.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
    }
}
