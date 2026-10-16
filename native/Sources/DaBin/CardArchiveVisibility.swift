import Foundation

/// Resolve attachment ownership once per query. Browsing a large archive must
/// not scan every capture again for each attachment's inherited archive state.
@MainActor struct CardArchiveVisibility {
    private let explicitIDs: Set<UUID>
    private let projects: Set<String>
    private let byID: [UUID: Capture]

    init(workspace: WorkspaceStore, records: [Capture]) {
        explicitIDs = Set(workspace.snapshot.archivedCaptureIDs ?? [])
        projects = Set(workspace.snapshot.archivedProjects ?? [])
        byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
    }

    func isArchived(_ capture: Capture) -> Bool {
        if explicitIDs.contains(capture.id) { return true }
        let parent = capture.parentTaskID.flatMap { byID[$0] }
        if let parent, explicitIDs.contains(parent.id) { return true }
        let project = parent == nil ? capture.projectName : parent?.projectName
        return project.map { projects.contains($0) } ?? false
    }
}

/// The confirmation owns a fixed selection. Newly arrived cards never join an
/// already presented batch, and note contents are checked again by storage.
struct CardManagementRequest: Identifiable {
    let id = UUID()
    let captureIDs: Set<UUID>
    let familyIDs: Set<UUID>
    let notes: [WorkspaceScratchpad]
    let action: CardManagementAction
    let itemCount: Int

    var title: String {
        let verb = action == .trash ? "Delete" : action == .archive ? "Archive" : "Restore"
        return "\(verb) \(itemCount) \(itemCount == 1 ? "item" : "items")?"
    }
    var message: String {
        switch action {
        case .trash: return "These cards and notes, including selected tasks’ attachments, will move to Recently Deleted. You can restore them there."
        case .archive: return "These cards and notes will leave your active workspace. They stay searchable and can be restored from Archived cards. Task dates and reminders are kept."
        case .restore: return "These cards and notes will return to your active workspace."
        }
    }
    var confirmTitle: String { action == .trash ? "Delete" : action == .archive ? "Archive" : "Restore" }
}
