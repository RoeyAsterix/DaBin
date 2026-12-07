import Foundation

/// Small, project-local receipts. Never store file bytes, prompt text or external paths here.
struct ProjectResumeAction: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case reviewed, imported, approved, files, completed }
    let id: UUID
    let kind: Kind
    let actedAt: Date
    let targetIDs: [UUID]
    let title: String
    let savedDigest: String?

    static let historyLimit = 8
    var isValid: Bool {
        actedAt.timeIntervalSinceReferenceDate.isFinite && !title.isEmpty && title.count <= 280
            && !targetIDs.isEmpty && targetIDs.count <= 10_000 && Set(targetIDs).count == targetIDs.count
            && (kind == .files || targetIDs.count == 1)
            && (savedDigest.map { $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) } ?? true)
    }
    static func latest(_ actions: [Self]) -> [Self] {
        var seen = Set<UUID>()
        // A picker action can save an exchange and its attachment at the same instant.
        // Stable sorting preserves the incoming newest-first order for those receipts.
        return Array(actions.sorted { $0.actedAt > $1.actedAt }
            .filter { seen.insert($0.id).inserted }.prefix(historyLimit))
    }
}

extension WorkspaceSnapshot {
    var hasValidResumeHistory: Bool {
        guard let projectResumeHistory else { return true }
        let eventIDs = projectResumeHistory.values.flatMap { $0.map(\.id) }
        return Set(eventIDs).count == eventIDs.count && projectResumeHistory.count <= 5_000 && projectResumeHistory.allSatisfy { name, entries in
            WorkspaceStore.isValidProjectName(name) && entries.count <= ProjectResumeAction.historyLimit
                && Set(entries.map(\.id)).count == entries.count && entries.allSatisfy(\.isValid)
        }
    }
    mutating func mergeResumeHistory(_ incoming: WorkspaceSnapshot) throws {
        guard let incomingHistory = incoming.projectResumeHistory else { return }
        var history = projectResumeHistory ?? [:]
        // A renamed local project already owns its events. Restoring an old backup must not re-home them.
        let existing = Dictionary(history.values.flatMap { $0 }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (name, events) in incomingHistory {
            var newEntries: [ProjectResumeAction] = []
            for event in events {
                if let own = existing[event.id] {
                    guard own == event else { throw WorkspaceError.restoreConflict("Recent activity in " + name) }
                } else if !(projectDeletionDates?[name].map { event.actedAt <= $0 } ?? false) {
                    newEntries.append(event)
                }
            }
            if !newEntries.isEmpty { history[name] = ProjectResumeAction.latest((history[name] ?? []) + newEntries) }
        }
        projectResumeHistory = history.isEmpty ? nil : history
    }
}

