import Foundation

/// Project-return routing validates current ownership before opening any saved work.
@MainActor extension AppState {
    func saveProjectApproval(_ approval: AIWorkApproval?, for item: Capture, replacing previous: AIWorkApproval?) throws {
        try store.setAIApproval(approval, for: item, replacing: previous)
        if let approval { recordAgentAction(item, kind: .approved, at: approval.approvedAt) }
    }

    func recordAgentAction(_ capture: Capture, kind: ProjectResumeAction.Kind, at: Date = Date()) {
        guard !isTutorialPresented, let work = capture.aiWork, let project = resumeProject(for: capture) else { return }
        let filename = capture.originalFilename ?? work.path.map { ($0 as NSString).lastPathComponent } ?? work.threadTitle
        let label = switch kind {
        case .approved: "Approved"
        case .reviewed: "Reviewed"
        case .imported: "Imported"
        default: ""
        }
        guard !label.isEmpty else { return }
        remember(kind, project: project, title: "\(label) \(work.source)’s \(filename)", ids: [capture.id],
                 digest: AIWorkFileRetention(capture: capture).expectedVerification?.sha256, at: at)
    }

    func recordManualFiles(_ captures: [Capture], at acceptedAt: Date? = nil) {
        let files = captures.filter { !$0.captureOrigin.isAutomatic && $0.originalFilename != nil && $0.attachmentRelativePath != nil && $0.aiWork == nil && $0.parentTaskID == nil }
        for (project, batch) in Dictionary(grouping: files, by: \.projectName) {
            guard let project, let first = batch.first else { continue }
            let extra = batch.count - 1
            let tail = extra == 0 ? "" : " and \(extra) more " + (extra == 1 ? "file" : "files")
            // A promised file can arrive after a later user action. The manual capture
            // receipts share the time their picker, paste or drop was accepted.
            remember(.files, project: project, title: "Added " + (first.originalFilename ?? first.title) + tail,
                     ids: batch.map(\.id), at: acceptedAt ?? first.capturedAt)
        }
    }

    func remember(_ kind: ProjectResumeAction.Kind, project: String, title: String, ids: [UUID],
                  digest: String? = nil, at: Date = Date()) {
        guard !isTutorialPresented, !ids.isEmpty else { return }
        let action = ProjectResumeAction(id: UUID(), kind: kind, actedAt: at, targetIDs: ids,
                                         title: String(title.prefix(280)), savedDigest: digest)
        var next = workspace.snapshot
        var collection = next.projectResumeHistory ?? [:]
        collection[project] = ProjectResumeAction.latest([action] + (collection[project] ?? []))
        next.projectResumeHistory = collection
        do { try workspace.save(next) }
        catch { reportFailure("The work was saved, but its recent activity could not be saved. " + error.localizedDescription) }
    }

    func resumeProject(for item: Capture) -> String? {
        if let parent = item.parentTaskID { return store.currentCapture(id: parent)?.projectName }
        return item.projectName
    }

    func resumeItem(_ id: UUID, project: String) -> Capture? {
        guard let item = store.currentCapture(id: id), item.deletedAt == nil, resumeProject(for: item) == project else { return nil }
        // At most one parent is needed; avoid scanning the archive for each recent action.
        let parent = item.parentTaskID.flatMap { store.currentCapture(id: $0) }
        guard item.parentTaskID == nil || parent != nil,
              !workspace.isCaptureArchived(item, in: parent.map { [$0] } ?? []) else { return nil }
        return item
    }

    enum ResumeDestination {
        case unavailable(String), files, task(UUID, followUp: Bool), revision, prompt
        var button: String? {
            switch self {
            case .unavailable: nil
            case .files: "Open files"
            case .task(_, let followUp): followUp ? "Open follow-up" : "View completed task"
            case .revision: "Open saved copy"
            case .prompt: "Saved details"
            }
        }
    }

    func resumeDestination(_ event: ProjectResumeAction, project: String) -> ResumeDestination {
        guard let id = event.targetIDs.first, let item = resumeItem(id, project: project) else {
            return .unavailable("Item removed, moved or archived")
        }
        switch event.kind {
        case .files:
            return event.targetIDs.dropFirst().allSatisfy { resumeItem($0, project: project) != nil }
                ? .files : .unavailable("A file in this batch was removed, moved or archived")
        case .completed:
            guard item.isTask, item.isCompleted, item.taskPlanning?.completedAt == event.actedAt else {
                return .unavailable("Task was reopened")
            }
            if let next = item.taskPlanning?.followUpTaskID, next != id,
               let follow = resumeItem(next, project: project), follow.isTask, !follow.isCompleted {
                return .task(next, followUp: true)
            }
            return .task(id, followUp: false)
        case .approved, .reviewed, .imported:
            guard item.aiWork != nil else { return .unavailable("Recorded exchange unavailable") }
            if event.kind == .approved && item.aiApproval?.approvedAt != event.actedAt {
                return .unavailable("Approval was changed or removed")
            }
            guard let expected = event.savedDigest else { return .prompt }
            guard expected == AIWorkFileRetention(capture: item).expectedVerification?.sha256 else {
                return .unavailable("Exact saved revision unavailable")
            }
            return .revision
        }
    }

    /// Provider URLs come only from the receipt's validated thread identity.
    /// Opening a live conversation never changes the retained revision's target.
    func resumeSource(_ event: ProjectResumeAction, project: String) -> (name: String, url: URL)? {
        switch event.kind {
        case .approved, .reviewed, .imported: break
        case .files, .completed: return nil
        }
        guard let id = event.targetIDs.first, let work = resumeItem(id, project: project)?.aiWork,
              let url = work.sourceConversationURL else { return nil }
        if case .unavailable = resumeDestination(event, project: project) { return nil }
        return (work.source, url)
    }

    func openResumeBatch(_ event: ProjectResumeAction, project: String) -> Bool {
        guard libraryProject == project, case .files = resumeDestination(event, project: project),
              navigateProject(project, openContents: true) else { return false }
        var page = ProjectNavigationPresentation()
        page.resumeBatch = event
        page.selectedIDs = Set(event.targetIDs.map(ProjectWorkspaceIdentity.capture))
        page.previewedItemID = event.targetIDs.first.map(ProjectWorkspaceIdentity.capture)
        projectPresentation[project] = page
        return true
    }
}
