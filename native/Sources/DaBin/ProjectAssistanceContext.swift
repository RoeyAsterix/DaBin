import Foundation

/// Take a small snapshot only when the user requests a recap. The first two
/// activity receipts reserve space for deliberate work among newer captures.
@MainActor
enum ProjectAssistanceContext {
    static func sources(in state: AppState, project: String) -> [LocalAssistanceSource] {
        guard state.libraryProject == project, !state.workspace.isProjectArchived(project) else { return [] }
        let history = state.workspace.snapshot.projectResumeHistory?[project] ?? []
        var seen = Set<UUID>()
        var sources: [LocalAssistanceSource] = []

        func include(_ id: UUID) {
            guard seen.insert(id).inserted, let item = state.resumeItem(id, project: project) else { return }
            sources.append(source(for: item))
        }

        for event in history.prefix(2) {
            if let first = event.targetIDs.first { include(first) }
        }
        for item in state.store.captures where item.projectName == project && item.parentTaskID == nil {
            if sources.count >= 6 { break }
            include(item.id)
        }
        return sources
    }

    static func source(for item: Capture) -> LocalAssistanceSource {
        var lines = ["Saved " + item.capturedAt.formatted(date: .abbreviated, time: .shortened)]
        if let work = item.aiWork {
            let retention = AIWorkFileRetention(capture: item)
            lines.append("Retention: " + (retention.hasSavedCopy ? "Saved copy recorded. Verified when opened." : retention.label))
            if let approval = item.aiApproval {
                lines.append("Approved " + approval.approvedAt.formatted(date: .abbreviated, time: .shortened))
            }
            lines.append("Recorded prompt: " + work.prompt.prefix(450))
        } else {
            let excerpt = item.originalText ?? item.previewDescription
            lines.append(String(excerpt.prefix(550)))
        }
        if item.isTask {
            lines.append(item.isCompleted ? "Task completed." : "Open task.")
            if let deadline = item.taskPlanning?.deadline {
                lines.append("Deadline: " + deadline.formatted(date: .abbreviated, time: .shortened))
            }
        }
        if let last = item.commentThread.last {
            lines.append("Latest comment: " + last.text.prefix(220))
        }
        return LocalAssistanceSource(id: item.id, title: String(item.title.prefix(120)),
                                     text: lines.joined(separator: "\n"), savedDigest: item.aiWork?.snapshotSHA256)
    }
}
