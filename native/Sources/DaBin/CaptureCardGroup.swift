import Foundation

/// A visual card boundary. Imported originals that share one immutable receipt
/// instant came from the same explicit paste or drop and stay together on the board.
struct CaptureCardGroup: Identifiable {
    enum ID: Hashable {
        case capture(UUID)
        case importedBatch(Date)
        case aiThreadDay(AIWorkDayKey)
    }

    let id: ID
    let captures: [Capture]

    var primary: Capture { captures[0] }
    var isImportedBatch: Bool {
        if case .importedBatch = id { return true }
        return false
    }
    var isAIThreadDay: Bool {
        if case .aiThreadDay = id { return true }
        return false
    }
    var isMinimized: Bool { captures.allSatisfy(\.isMinimized) }

    /// Tasks have their own visible status/carryover. Exports can retain the
    /// original receipt grouping independently of this presentation choice.
    static func cards(from captures: [Capture], separateTasks: Bool = true,
                      groupAIThreads: Bool = false) -> [CaptureCardGroup] {
        var threadDays: [AIWorkDayKey: [Capture]] = [:]
        if groupAIThreads {
            for capture in captures where !capture.isTask {
                if capture.showsWorkspaceCard, let day = AIWorkDayKey(capture) { threadDays[day, default: []].append(capture) }
            }
        }
        let imported = captures.filter { $0.aiWork == nil && $0.attachmentRelativePath != nil && (!separateTasks || !$0.isTask) }
        let byReceipt = Dictionary(grouping: imported, by: \.capturedAt)
        var emittedReceipts = Set<Date>()
        var result: [CaptureCardGroup] = []

        for capture in captures {
            if groupAIThreads && !capture.showsWorkspaceCard { continue }
            if groupAIThreads, !capture.isTask, let day = AIWorkDayKey(capture) {
                if let members = threadDays.removeValue(forKey: day) {
                    result.append(CaptureCardGroup(id: .aiThreadDay(day), captures: members))
                }
                continue
            }
            if capture.aiWork == nil, capture.attachmentRelativePath != nil, (!separateTasks || !capture.isTask),
               let batch = byReceipt[capture.capturedAt], batch.count > 1 {
                guard emittedReceipts.insert(capture.capturedAt).inserted else { continue }
                result.append(CaptureCardGroup(id: .importedBatch(capture.capturedAt), captures: batch))
            } else {
                result.append(CaptureCardGroup(id: .capture(capture.id), captures: [capture]))
            }
        }
        return result
    }
}
