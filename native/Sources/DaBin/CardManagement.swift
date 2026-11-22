import Foundation

enum CardManagementAction: Equatable, Sendable { case archive, restore, trash }

struct CardManagementResult: Sendable {
    let action: CardManagementAction
    let affectedCaptureIDs: [UUID]
    let affectedNoteProjectKeys: [String]
    var warning: String?
    var changedCaptureCount: Int { affectedCaptureIDs.count }
}

/// One selection is resolved against current saved values before any write.
/// Parent tasks own their attachment family; independent child archive flags
/// remain independent when a parent or project is restored.
@MainActor struct CardManagementPlan {
    let before: [CaptureSnapshot]
    let after: [CaptureSnapshot]
    let workspace: WorkspaceSnapshot
    let result: CardManagementResult

    static func make(captureIDs: Set<UUID>, notes: [WorkspaceScratchpad], action: CardManagementAction,
                     captures: [CaptureSnapshot], workspace original: WorkspaceSnapshot,
                     now: Date = Date()) throws -> Self {
        _ = try original.validated()
        guard now.timeIntervalSinceReferenceDate.isFinite, Set(captures.map(\.id)).count == captures.count else {
            throw ProjectManagementError.invalid("The selected items could not be resolved safely.")
        }
        let current = Dictionary(uniqueKeysWithValues: captures.filter { $0.deletedAt == nil }.map { ($0.id, $0) })
        guard captureIDs.allSatisfy({ current[$0] != nil }) else {
            throw ProjectManagementError.invalid("A selected capture changed or was removed. Select the items again.")
        }
        let noteKeys = notes.map { WorkspaceSnapshot.projectKey($0.projectName) }
        guard Set(noteKeys).count == notes.count, zip(noteKeys, notes).allSatisfy({ key, note in
            original.scratchpads[key] == note && !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw ProjectManagementError.invalid("Selected notes changed. Save your edits and select the notes again.") }
        var next = original
        let familyIDs = captureIDs.union(current.values.filter { $0.parentTaskID.map(captureIDs.contains) == true }.map(\.id))
        var archivedIDs = Set(next.archivedCaptureIDs ?? [])
        var archivedNotes = Set(next.archivedNoteProjectKeys ?? [])
        var before: [CaptureSnapshot] = [], after: [CaptureSnapshot] = []
        switch action {
        case .archive:
            // Selecting parent and child together does not create a redundant
            // child flag that would prevent the family from restoring later.
            archivedIDs.formUnion(captureIDs.filter { id in
                current[id]?.parentTaskID.map { !captureIDs.contains($0) } ?? true
            })
            archivedNotes.formUnion(noteKeys)
        case .restore:
            for id in captureIDs {
                let capture = current[id]!
                let parent = capture.parentTaskID.flatMap { current[$0] }
                let project = parent.map { $0.projectName } ?? capture.projectName
                guard project.map({ !(next.archivedProjects ?? []).contains($0) }) ?? true else {
                    throw ProjectManagementError.invalid("Restore the project before restoring its cards.")
                }
                if let parent, archivedIDs.contains(parent.id), !captureIDs.contains(parent.id) {
                    throw ProjectManagementError.invalid("Restore the parent task before restoring this attachment.")
                }
            }
            guard notes.allSatisfy({ note in
                note.projectName.map { !(next.archivedProjects ?? []).contains($0) } ?? true
            }) else { throw ProjectManagementError.invalid("Restore the project before restoring its notes.") }
            archivedIDs.subtract(captureIDs)
            archivedNotes.subtract(noteKeys)
        case .trash:
            for id in familyIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                let previous = current[id]!
                guard previous.reminderRevision < Int.max else {
                    throw ProjectManagementError.invalid("This capture's reminder state cannot be updated safely.")
                }
                var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(previous)) as! [String: Any]
                object["deletedAt"] = now.timeIntervalSinceReferenceDate
                object["updatedAt"] = now.timeIntervalSinceReferenceDate
                object["reminderRevision"] = previous.reminderRevision + 1
                object["notificationState"] = "trashed"
                before.append(previous)
                after.append(try JSONDecoder().decode(CaptureSnapshot.self,
                    from: JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])))
            }
            for (key, note) in zip(noteKeys, notes) {
                let receipt = WorkspaceDeletedScratchpad(note: note, deletedAt: now, wasArchived: archivedNotes.remove(key) != nil)
                next.deletedScratchpads = (next.deletedScratchpads ?? []) + [receipt]
                next.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: note.projectName, updatedAt: now)
            }
            if let selected = next.selectedCaptureID, familyIDs.contains(selected) { next.selectedCaptureID = nil }
        }
        next.archivedCaptureIDs = archivedIDs.isEmpty ? nil : archivedIDs.sorted { $0.uuidString < $1.uuidString }
        next.archivedNoteProjectKeys = archivedNotes.isEmpty ? nil : archivedNotes.sorted()
        // Explicit organization is a keep decision, including automatic
        // clipboard receipts filed only through this card action.
        if action == .archive {
            var kept = Set(next.processedInboxIDs)
            next.processedInboxIDs += familyIDs.sorted { $0.uuidString < $1.uuidString }.filter { kept.insert($0).inserted }
        }
        return Self(before: before, after: after, workspace: try next.validated(),
            result: CardManagementResult(action: action,
                affectedCaptureIDs: familyIDs.sorted { $0.uuidString < $1.uuidString },
                affectedNoteProjectKeys: noteKeys.sorted(), warning: nil))
    }
}
