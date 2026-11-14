import Foundation

/// A capture is a receipt, so it belongs to exactly one stored calendar day.
/// Task planning and reminder dates belong to the Tasks workspace; applying its
/// carryover rules here would make one receipt appear in several week columns.
/// Build the entire week once, then share its cards with selection and columns.
/// Nothing is cached across state changes, so new captures, archive changes,
/// project moves and type filters are reflected in the next render.
struct WeeklyCaptureSnapshot {
    struct Day: Identifiable {
        let date: Date
        let id: String
        let allCaptures: [Capture]
        let captures: [Capture]
        let cards: [CaptureFeedCard]
    }

    let days: [Day]

    init(captures: [Capture], days: [Date], filter: CaptureFilter) {
        let keys = Set(days.map { CaptureCalendar.dayString($0) })
        var receiptsByDay: [String: [Capture]] = [:]
        for capture in captures where keys.contains(capture.captureDay) {
            receiptsByDay[capture.captureDay, default: []].append(capture)
        }
        var emittedDays = Set<String>()
        self.days = days.sorted().compactMap { date in
            let key = CaptureCalendar.dayString(date)
            guard emittedDays.insert(key).inserted else { return nil }
            let receipts = (receiptsByDay[key] ?? []).sorted {
                $0.capturedAt == $1.capturedAt
                    ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt
            }
            let cards = HourlyCaptureFeed.cards(from: receipts, filter: filter)
            return Day(date: date, id: key, allCaptures: receipts,
                       captures: cards.flatMap(\.captures), cards: cards)
        }
    }

    var visibleDays: [Day] { days.filter { !$0.cards.isEmpty } }
    var activeDays: [Date] { days.filter { !$0.allCaptures.isEmpty }.map(\.date) }
    var visibleCaptures: [Capture] { days.flatMap(\.captures) }
}

@MainActor extension AppState {
    /// The shared project selector applies to receipts and task attachments,
    /// whose live parent owns their project even after that task is moved.
    func capturesInSelectedProject(_ captures: [Capture]) -> [Capture] {
        guard libraryProject != nil || workspace.explorerUnfiledOnly else { return captures }
        let byID = Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, $0) })
        return captures.filter { capture in
            let parent = capture.parentTaskID.flatMap { byID[$0] }
            let project = parent?.isTask == true ? parent?.projectName : capture.projectName
            return libraryProject.map { project == $0 } ?? (project == nil)
        }
    }

    func projectReceiptCaptures(for day: Date) -> [Capture] {
        capturesInSelectedProject(receiptCaptures(for: day))
    }

    var weeklyCaptureSnapshot: WeeklyCaptureSnapshot {
        WeeklyCaptureSnapshot(captures: capturesInSelectedProject(activeCaptures),
                              days: weeklyDays, filter: filter)
    }
}
