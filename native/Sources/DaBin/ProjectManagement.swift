import Foundation

enum ProjectManagementAction: Equatable, Sendable {
    case rename(String)
    case archive
    case restore
    case moveAll(to: String)
    case remove
    case delete

    var allowsOpenDrafts: Bool {
        self == .archive || self == .restore || self == .delete
    }
}

struct ProjectManagementResult: Sendable {
    let sourceProject: String
    let destinationProject: String?
    let action: ProjectManagementAction
    let affectedCaptureIDs: [UUID]
    let movedNote: Bool
    var warning: String?
    var changedCaptureCount: Int { affectedCaptureIDs.count }
}

enum ProjectManagementError: LocalizedError {
    case invalid(String), missingProject(String), archivedDestination(String), sameProject, notesTooLarge
    var errorDescription: String? {
        switch self {
        case .invalid(let reason): return reason
        case .missingProject(let name): return "The project \(name) is no longer available."
        case .archivedDestination(let name): return "Restore \(name) before moving content into it."
        case .sameProject: return "Choose a different destination project."
        case .notesTooLarge: return "The combined project notes exceed the supported size. Your notes and projects were kept unchanged."
        }
    }
}

/// A pure, validated change. Capture payloads keep every field except their
/// project and modification date; no original, task, reminder or receipt moves
/// until the metadata/workspace transaction has committed.
@MainActor struct ProjectManagementPlan {
    let before: [CaptureSnapshot]
    let after: [CaptureSnapshot]
    let workspace: WorkspaceSnapshot
    let result: ProjectManagementResult

    static func make(name: String, action: ProjectManagementAction, captures: [CaptureSnapshot],
                     workspace original: WorkspaceSnapshot, now: Date = Date()) throws -> Self {
        _ = try original.validated()
        guard now.timeIntervalSinceReferenceDate.isFinite,
              WorkspaceStore.isValidProjectName(name),
              Set(captures.map(\.id)).count == captures.count else {
            throw ProjectManagementError.invalid("The project change could not be prepared safely.")
        }
        let byID = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0) })
        let names = Set(captures.filter { $0.deletedAt == nil }.compactMap { capture in
            if let parentID = capture.parentTaskID, let parent = byID[parentID] { return parent.projectName }
            return capture.projectName
        }
            + original.scratchpads.values.compactMap(\.projectName))
        guard names.contains(name) else { throw ProjectManagementError.missingProject(name) }
        if action == .delete {
            let members = Set(captures.filter { capture in
                let parent = capture.parentTaskID.flatMap { byID[$0] }
                let effective = parent.map { $0.projectName } ?? capture.projectName
                return capture.deletedAt == nil && effective == name
            }.map(\.id))
            let note = original.scratchpads[WorkspaceSnapshot.projectKey(name)]
            let notes = note.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [$0] } ?? []
            let deleted = try CardManagementPlan.make(captureIDs: members, notes: notes, action: .trash,
                                                      captures: captures, workspace: original, now: now)
            var workspace = deleted.workspace
            let key = WorkspaceSnapshot.projectKey(name)
            workspace.projectResumeHistory?.removeValue(forKey: name)
            workspace.recordProjectDeletion(name, at: now)
            workspace.scratchpads.removeValue(forKey: key)
            workspace.projectShortcuts?.removeValue(forKey: name)
            workspace.projectColors?.removeValue(forKey: name)
            workspace.projectOrder?.removeAll { $0 == name }
            workspace.archivedProjects?.removeAll { $0 == name }
            workspace.projectSelections?.removeValue(forKey: key)
            workspace.projectItemOrders?.removeValue(forKey: key)
            if workspace.selectedProject == name {
                workspace.selectedProject = nil; workspace.selectedCaptureID = nil; workspace.explorerUnfiledOnly = true
            }
            return Self(before: deleted.before, after: deleted.after, workspace: try workspace.validated(),
                result: ProjectManagementResult(sourceProject: name, destinationProject: nil, action: action,
                    affectedCaptureIDs: deleted.result.affectedCaptureIDs, movedNote: !notes.isEmpty, warning: nil))
        }
        let destination: String?
        let changesContent: Bool
        switch action {
        case .rename(let requested):
            let target = ProjectNamePolicy.normalized(requested)
            if let message = ProjectNamePolicy.validationMessage(target, existing: Array(names.filter { $0 != name })) {
                throw ProjectManagementError.invalid(message)
            }
            destination = target; changesContent = target != name
        case .moveAll(let target):
            guard target != name else { throw ProjectManagementError.sameProject }
            guard names.contains(target), WorkspaceStore.isValidProjectName(target) else {
                throw ProjectManagementError.missingProject(target)
            }
            guard original.archivedProjects?.contains(target) != true else {
                throw ProjectManagementError.archivedDestination(target)
            }
            destination = target; changesContent = true
        case .remove: destination = nil; changesContent = true
        case .delete: throw ProjectManagementError.invalid("The deletion plan could not be prepared.")
        case .archive, .restore: destination = name; changesContent = false
        }
        let removesSourceIdentity: Bool
        switch action { case .rename, .remove: removesSourceIdentity = changesContent; default: removesSourceIdentity = false }
        var before: [CaptureSnapshot] = [], after: [CaptureSnapshot] = []
        var affected: [CaptureSnapshot] = []
        if changesContent {
            for capture in captures {
                let parent = capture.parentTaskID.flatMap { byID[$0] }
                let effective = parent.map { $0.projectName } ?? capture.projectName
                let target: String?
                if effective == name { target = destination }
                else if removesSourceIdentity, capture.projectName == name, let parent {
                    // A child follows its parent. Clean a stale raw project
                    // without moving another project's task or attachment.
                    target = parent.projectName
                } else { continue }
                affected.append(capture)
                guard capture.projectName != target else { continue }
                before.append(capture)
                after.append(try reassigned(capture, project: target, updatedAt: now))
            }
        }
        let transformed = try original.managingProject(name: name, action: action,
            destination: destination, affectedCaptures: affected, now: now)
        let hasNote = !(original.scratchpads[WorkspaceSnapshot.projectKey(name)]?.text.isEmpty ?? true)
        return Self(before: before, after: after, workspace: transformed,
                    result: ProjectManagementResult(sourceProject: name, destinationProject: destination,
                        action: action, affectedCaptureIDs: affected.map(\.id), movedNote: changesContent && hasNote, warning: nil))
    }

    /// Round-trip the versioned payload, rather than rebuilding a Capture,
    /// which would migrate optional legacy fields as an unrelated side effect.
    static func reassigned(_ snapshot: CaptureSnapshot, project: String?, updatedAt: Date) throws -> CaptureSnapshot {
        try CaptureSnapshotPayload.reassigned(snapshot, project: project, updatedAt: updatedAt)
    }
}

@MainActor extension AppState {
    /// Replace only the positions shown in Manage Projects. Filtered and archived
    /// rows keep their slots, even when a visible project moves across them.
    func reorderProject(_ project: String, relativeTo target: String, after: Bool, visibleProjects: [String]) throws {
        guard !isArchiveOperationRunning else { throw ArchiveBackupError.busy }
        let allNames = allProjectNames
        let visible = Set(visibleProjects)
        let current = allNames.filter { visible.contains($0) }
        let archived = Set(workspace.snapshot.archivedProjects ?? [])
        let movingArchivedProject = archived.contains(project)
        guard current == visibleProjects, current.contains(project), let targetIndex = current.firstIndex(of: target),
              current.allSatisfy({ archived.contains($0) == movingArchivedProject }) else {
            throw ProjectManagementError.invalid("The project list changed. Try moving the project again.")
        }
        guard project != target else { return }
        let insertion = after ? current.index(after: targetIndex) : targetIndex
        let before = insertion == current.endIndex ? nil : current[insertion]
        let moved = ProjectWorkspaceOrdering.moving(current, selected: [project], before: before)
        guard moved != current else { return }

        var next = workspace.snapshot
        var reordered = allNames
        var movedIndex = moved.startIndex
        for index in reordered.indices where visible.contains(reordered[index]) {
            reordered[index] = moved[movedIndex]
            moved.formIndex(after: &movedIndex)
        }
        next.projectOrder = reordered
        try workspace.save(next)
    }
}

@MainActor extension WorkspaceSnapshot {
    /// Rename is an identity change. Move keeps an empty source project;
    /// removal keeps all content under Unfiled. Authored text is never replaced.
    func managingProject(name: String, action: ProjectManagementAction, destination: String?,
                         affectedCaptures: [CaptureSnapshot], now: Date) throws -> WorkspaceSnapshot {
        var value = self
        let sourceKey = Self.projectKey(name)
        let destinationKey = Self.projectKey(destination)
        var archived = Set(value.archivedProjects ?? [])
        func ensureMarker(_ project: String?) {
            let key = Self.projectKey(project)
            if value.scratchpads[key] == nil {
                value.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: project, updatedAt: now)
            }
        }
        switch action {
        case .archive:
            ensureMarker(name); archived.insert(name)
            if value.selectedProject == name {
                value.selectedProject = nil; value.selectedCaptureID = nil; value.explorerUnfiledOnly = true
            }
        case .restore:
            ensureMarker(name); archived.remove(name)
        case .rename:
            guard name != destination else { return try value.validated() }
            if let entries = value.projectResumeHistory?.removeValue(forKey: name), let destination {
                value.projectResumeHistory?[destination] = entries
            }
            let sourceNote = value.scratchpads[sourceKey] ?? WorkspaceScratchpad(text: "", projectName: name, updatedAt: now)
            value.scratchpads.removeValue(forKey: sourceKey)
            value.scratchpads[destinationKey] = WorkspaceScratchpad(text: sourceNote.text, projectName: destination,
                updatedAt: sourceNote.updatedAt, richTextRTFD: sourceNote.richTextRTFD)
            if let destination, let order = value.projectOrder {
                value.projectOrder = order.filter { $0 != destination }.map { $0 == name ? destination : $0 }
            }
            if let shortcut = value.projectShortcuts?.removeValue(forKey: name), let destination {
                value.projectShortcuts?[destination] = shortcut
            }
            if let color = value.projectColors?.removeValue(forKey: name), let destination {
                value.projectColors?[destination] = color
            }
            if archived.remove(name) != nil, let destination { archived.insert(destination) }
            value = value.rehomingProjectReferences(from: name, to: destination, keepSource: false)
        case .delete: throw ProjectManagementError.invalid("Delete requires a recoverable content plan.")
        case .moveAll, .remove:
            let sourceNote = value.scratchpads[sourceKey] ?? WorkspaceScratchpad(text: "", projectName: name, updatedAt: now)
            let sourceText = sourceNote.text
            ensureMarker(destination)
            if !sourceText.isEmpty {
                let targetNote = value.scratchpads[destinationKey]!
                let targetText = targetNote.text
                let separator = "\n\n---\n\nNotes moved from \(name):\n\n"
                let merged = targetText.isEmpty ? sourceText
                    : targetText + separator + sourceText
                guard merged.utf8.count <= 1_000_000 else { throw ProjectManagementError.notesTooLarge }
                let rich = targetText.isEmpty ? sourceNote.richTextRTFD
                    : RichNoteDocument.merging(targetNote, sourceNote, separator: separator)
                guard (targetNote.richTextRTFD == nil && sourceNote.richTextRTFD == nil) || rich != nil else {
                    throw ProjectManagementError.notesTooLarge
                }
                value.scratchpads[destinationKey] = WorkspaceScratchpad(text: merged, projectName: destination,
                    updatedAt: now, richTextRTFD: rich)
            }
            value.projectResumeHistory?.removeValue(forKey: name)
            let keepSource = action != .remove
            if keepSource {
                value.scratchpads[sourceKey] = WorkspaceScratchpad(text: "", projectName: name, updatedAt: now)
            } else {
                value.scratchpads.removeValue(forKey: sourceKey)
                value.projectShortcuts?.removeValue(forKey: name)
                value.projectColors?.removeValue(forKey: name)
                value.projectOrder?.removeAll { $0 == name }
                archived.remove(name)
            }
            let destinationHadNote = scratchpads[destinationKey]?.text.isEmpty == false
            value = value.rehomingProjectReferences(from: name, to: destination, keepSource: keepSource,
                                                     destinationHadNote: destinationHadNote)
            if destination == nil {
                // Project content deliberately kept by Remove must never turn
                // into an unattended automatic copy eligible for retention.
                var protected = Set(value.processedInboxIDs)
                value.processedInboxIDs += affectedCaptures.filter {
                    $0.captureOriginRaw == CaptureOrigin.automaticClipboard.rawValue && protected.insert($0.id).inserted
                }.map(\.id)
            }
        }
        value.archivedProjects = archived.isEmpty ? nil : archived.sorted()
        return try value.validated()
    }

    private func rehomingProjectReferences(from source: String, to destination: String?, keepSource: Bool,
                                            destinationHadNote: Bool = false) -> WorkspaceSnapshot {
        var value = self
        let sourceKey = Self.projectKey(source), destinationKey = Self.projectKey(destination)
        if value.archivedNoteProjectKeys?.contains(sourceKey) == true {
            value.archivedNoteProjectKeys?.removeAll { $0 == sourceKey }
            if !destinationHadNote, value.archivedNoteProjectKeys?.contains(destinationKey) != true {
                value.archivedNoteProjectKeys = (value.archivedNoteProjectKeys ?? []) + [destinationKey]
            }
        }
        if let deleted = value.deletedScratchpads {
            value.deletedScratchpads = deleted.map { receipt in
                guard receipt.note.projectName == source else { return receipt }
                return WorkspaceDeletedScratchpad(id: receipt.id,
                    note: WorkspaceScratchpad(text: receipt.note.text, projectName: destination,
                        updatedAt: receipt.note.updatedAt, richTextRTFD: receipt.note.richTextRTFD),
                    deletedAt: receipt.deletedAt, wasArchived: receipt.wasArchived == true)
            }
        }
        if value.selectedProject == source {
            value.selectedProject = destination
            value.explorerUnfiledOnly = destination == nil
        }
        if let selected = value.projectSelections?.removeValue(forKey: sourceKey),
           value.projectSelections?[destinationKey] == nil {
            value.projectSelections?[destinationKey] = selected
        }
        if let order = value.projectItemOrders?.removeValue(forKey: sourceKey) {
            let sourceNoteID = ProjectWorkspaceIdentity.note(project: source)
            let destinationNoteID = ProjectWorkspaceIdentity.note(project: destination)
            let moved = order.map { $0 == sourceNoteID ? destinationNoteID : $0 }
            var seen = Set(value.projectItemOrders?[destinationKey] ?? [])
            value.projectItemOrders?[destinationKey, default: []] += moved.filter { seen.insert($0).inserted }
            if keepSource { value.projectItemOrders?[sourceKey] = [] }
        }
        return value
    }
}
