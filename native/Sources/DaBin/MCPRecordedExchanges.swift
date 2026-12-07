import Foundation

/// An exchange can create several file cards. Group by receipt identity and project so that
/// opening a result always targets a live card in the project the user is reviewing.
struct MCPRecordedExchanges {
    struct Exchange: Identifiable {
        let id: UUID
        let title: String
        let prompt: String
        let date: Date
        let source: String
        let project: String?

        func matches(_ query: String) -> Bool {
            query.isEmpty || title.localizedStandardContains(query) || prompt.localizedStandardContains(query)
                || source.localizedStandardContains(query) || (project ?? "Unfiled").localizedStandardContains(query)
        }
    }

    private struct Turn: Hashable {
        let source: String
        let workspace: String
        let thread: String
        let turn: String
        let project: String?
    }

    let sameSource: [Exchange]
    let otherSources: [Exchange]
    var count: Int { sameSource.count + otherSources.count }

    init(captures: [Capture], server: String, host: MCPHost, project: String?) {
        var turns: [Turn: Capture] = [:]
        for capture in captures {
            guard let work = capture.aiWork,
                  MCPRecordedUse.matches(server: server, selectedProject: project, recordedProject: capture.projectName,
                                         deleted: capture.deletedAt != nil, names: work.mcpServers) else { continue }
            let key = Turn(source: work.source, workspace: work.workspace, thread: work.threadID,
                           turn: work.turnID, project: capture.projectName)
            if let previous = turns[key], let previousWork = previous.aiWork {
                // Prefer the prompt card. When only outputs remain, pick a stable representative.
                if (previousWork.outputID == nil) != (work.outputID == nil) {
                    if previousWork.outputID == nil { continue }
                } else if previous.id.uuidString <= capture.id.uuidString { continue }
            }
            turns[key] = capture
        }
        let chronological = turns.values.compactMap { capture -> Exchange? in
            guard let work = capture.aiWork else { return nil }
            return Exchange(id: capture.id, title: work.threadTitle, prompt: work.prompt,
                date: work.occurredAt, source: work.source, project: capture.projectName)
        }.sorted { lhs, rhs in lhs.date == rhs.date ? lhs.id.uuidString < rhs.id.uuidString : lhs.date > rhs.date }
        let source = host.recordedSource
        sameSource = chronological.filter { $0.source == source }
        otherSources = chronological.filter { $0.source != source }
    }
}
