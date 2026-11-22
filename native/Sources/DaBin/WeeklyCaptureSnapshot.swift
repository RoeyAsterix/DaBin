import Foundation

/// A capture is a receipt, so it belongs to exactly one stored calendar day.
/// Task planning and reminder dates belong to the Tasks workspace; applying its
/// carryover rules here would make one receipt appear in several week columns.
/// Build the entire week once, then share its cards with selection and columns.
/// Day and Week share this receipt ordering, grouping and filtering.
struct WeeklyCaptureSnapshot {
    struct Day: Identifiable {
        let date: Date
        let id: String
        let allCaptures: [Capture]
        let captures: [Capture]
        let cards: [CaptureFeedCard]
    }

    let days: [Day]

    init(captures: [Capture], days: [Date], filter: CaptureFilter,
         includes: (Capture) -> Bool = { _ in true }) {
        let keys = Set(days.map { CaptureCalendar.dayString($0) })
        var receiptsByDay: [String: [Capture]] = [:]
        for capture in captures where keys.contains(capture.captureDay) && capture.showsWorkspaceCard && includes(capture) {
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

/// Keep only the most recently displayed timeline. Layout, scrolling, and card
/// selection can redraw it many times without changing any of its receipts.
@MainActor final class CaptureTimelineCache {
    private struct Selection: Equatable {
        let dates: [Date]
        let timeZone: TimeZone
        let filter: CaptureFilter
        let aiWork: AIWorkFilter
        let project: String?
        let unfiledOnly: Bool
        let captureListRevision: UInt
        let archivedProjects: [String]?
        let archivedCaptureIDs: [UUID]?
    }

    private var last: (selection: Selection, snapshot: WeeklyCaptureSnapshot)?

    func invalidate() { last = nil }

    func snapshot(days: [Date], filter: CaptureFilter, project: String?, store: CaptureStore,
                  workspace: WorkspaceStore, aiWork: AIWorkFilter = AIWorkFilter()) -> WeeklyCaptureSnapshot {
        let unfiledOnly = workspace.explorerUnfiledOnly
        let selection = Selection(dates: days, timeZone: .current, filter: filter, aiWork: aiWork,
                                  project: project, unfiledOnly: unfiledOnly,
                                  captureListRevision: store.captureListRevision,
                                  archivedProjects: workspace.snapshot.archivedProjects,
                                  archivedCaptureIDs: workspace.snapshot.archivedCaptureIDs)
        if let last, last.selection == selection { return last.snapshot }

        let visibility = CardArchiveVisibility(workspace: workspace, records: store.captures)
        let result = WeeklyCaptureSnapshot(captures: store.captures, days: days, filter: filter) { capture in
            guard !capture.isTask, !visibility.isArchived(capture), aiWork.matches(capture) else { return false }
            guard project != nil || unfiledOnly else { return true }
            return store.timelineProject(of: capture) == project
        }
        last = (selection, result)
        return result
    }
}

@MainActor private extension CaptureStore {
    /// Attachments follow their live task, including when it moves to Unfiled.
    func timelineProject(of capture: Capture) -> String? {
        let parent = capture.parentTaskID.flatMap { currentCapture(id: $0) }
        return parent?.isTask == true ? parent?.projectName : capture.projectName
    }
}

@MainActor extension AppState {
    func capturesInSelectedProject(_ captures: [Capture]) -> [Capture] {
        let project = libraryProject
        guard project != nil || workspace.explorerUnfiledOnly else { return captures }
        return captures.filter { store.timelineProject(of: $0) == project }
    }

    private func timeline(for days: [Date]) -> WeeklyCaptureSnapshot {
        captureTimelineCache.snapshot(days: days, filter: captionFilter, project: libraryProject,
                                      store: store, workspace: workspace, aiWork: timelineAIWorkFilter)
    }

    var dailyCaptureSnapshot: WeeklyCaptureSnapshot.Day {
        // The snapshot emits one column for every distinct input date, including empty dates.
        timeline(for: [selectedDay]).days[0]
    }

    func projectReceiptCaptures(for day: Date) -> [Capture] {
        timeline(for: [day]).days[0].allCaptures
    }

    var weeklyCaptureSnapshot: WeeklyCaptureSnapshot { timeline(for: weeklyDays) }
}
