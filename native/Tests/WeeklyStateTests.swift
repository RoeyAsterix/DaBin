import Foundation
import Combine
import Darwin

@MainActor
private final class WeeklyNotificationClient: ReminderNotificationClient {
    private(set) var permissionRequests = 0
    private(set) var scheduled: [ScheduledReminder] = []
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool {
        permissionRequests += 1
        throw NSError(domain: "UnexpectedWeeklyPermissionRequest", code: 1)
    }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { scheduled.append(reminder) }
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main
struct WeeklyStateTests {
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "DaBinWeeklyStateTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func date(_ value: String) -> Date {
        let parser = DateFormatter()
        parser.calendar = Calendar(identifier: .gregorian)
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = .current
        parser.dateFormat = "yyyy-MM-dd HH:mm"
        return parser.date(from: value)!
    }

    private static func ids(_ values: [Capture]) -> [UUID] { values.map(\.id) }
    private static func keys(_ values: [Date]) -> [String] { values.map { CaptureCalendar.dayString($0) } }

    @MainActor private static func encodedCaptures(_ store: CaptureStore) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(store.captures.sorted { $0.id.uuidString < $1.id.uuidString }.map(CaptureSnapshot.init))
    }

    @MainActor private static func checkCalendar(_ state: AppState) throws {
        let ranges: [(String, [String])] = [
            ("2024-01-03", ["2023-12-28", "2023-12-29", "2023-12-30", "2023-12-31", "2024-01-01", "2024-01-02", "2024-01-03"]),
            ("2024-03-03", ["2024-02-26", "2024-02-27", "2024-02-28", "2024-02-29", "2024-03-01", "2024-03-02", "2024-03-03"]),
            ("2024-03-31", ["2024-03-25", "2024-03-26", "2024-03-27", "2024-03-28", "2024-03-29", "2024-03-30", "2024-03-31"]),
            ("2024-10-27", ["2024-10-21", "2024-10-22", "2024-10-23", "2024-10-24", "2024-10-25", "2024-10-26", "2024-10-27"])
        ]
        for (ending, expected) in ranges {
            state.selectedDay = date("\(ending) 12:00")
            state.openWeekly()
            let days = state.weeklyDays
            try expect(state.route == .weekly && keys(days) == expected,
                       "Week ending \(ending) has exactly seven local dates in oldest-to-newest order")
            try expect(Set(keys(days)).count == 7 && CaptureCalendar.dayString(state.weekEndingDay) == ending,
                       "Week ending \(ending) has no repeated dates and retains its selected date anchor")
            if TimeZone.current.secondsFromGMT(for: days.first!) != TimeZone.current.secondsFromGMT(for: days.last!) {
                let intervals = zip(days, days.dropFirst()).map { $1.timeIntervalSince($0) }
                try expect(intervals.contains { abs($0 - 86400) > 1 },
                           "A local daylight-saving boundary uses calendar days rather than fixed 24-hour increments")
            }
        }
    }

    @MainActor private static func checkNavigation(_ state: AppState, capture: Capture) throws {
        let originalDay = date("2024-01-03 12:00")
        state.selectedDay = originalDay
        state.filter = .tasks
        state.dailyScrollID = .capture(.capture(capture.id))
        let hour = AutomaticHourKey(capture: capture)
        state.toggleHourlyGroup(hour)
        try expect(state.isHourlyGroupExpanded(hour)
                   && state.dailyScrollID == .capture(.capture(capture.id)),
                   "Expanding an hourly summary preserves the existing Daily scroll anchor")
        state.toggleHourlyGroup(hour)
        try expect(!state.isHourlyGroupExpanded(hour)
                   && state.dailyScrollID == .capture(.capture(capture.id)),
                   "Collapsing an hourly summary preserves the existing Daily scroll anchor")
        state.newTaskDraft.text = "An unfinished weekly task draft"
        state.selectTimelineMode(.daily)
        try expect(state.timelineMode == .daily, "The board starts with Daily selected")
        state.selectTimelineMode(.weekly)
        try expect(state.route == .weekly && state.timelineMode == .weekly
                   && state.selectedDay == originalDay && state.filter == .tasks,
                   "Selecting Weekly preserves the selected date and active filter")
        try expect(state.newTaskDraft.text == "An unfinished weekly task draft" && state.hasUnsavedDrafts,
                   "Selecting Weekly preserves an existing new-task draft")
        state.moveWeek(-1)
        try expect(keys(state.weeklyDays) == ["2023-12-21", "2023-12-22", "2023-12-23", "2023-12-24", "2023-12-25", "2023-12-26", "2023-12-27"],
                   "Previous week moves the seven-day range backward by seven calendar days")
        try expect(state.selectedDay == originalDay, "Browsing a week does not silently change the Daily date")
        state.moveWeek(1)
        try expect(CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-03",
                   "Next week reverses a previous-week step exactly")
        state.selectTimelineMode(.daily)
        try expect(state.route == .daily && state.timelineMode == .daily
                   && state.selectedDay == originalDay && state.filter == .tasks
                   && state.dailyScrollID == .capture(.capture(capture.id)),
                   "Selecting Daily restores the same date, filter and scroll target")
        state.selectTimelineMode(.daily)
        try expect(state.route == .daily && state.selectedDay == originalDay,
                   "Selecting the active Daily segment is idempotent")
        state.selectTimelineMode(.weekly)
        try expect(state.route == .weekly && CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-03",
                   "Selecting Weekly again anchors seven days to the preserved Daily date")
        state.openCapture(capture.id, focus: "comment")
        let draft = state.selectedDraft!
        draft.comment = "A comment not saved yet"
        try expect(state.route == .detail && state.detailFocus == "comment", "A weekly record opens its real detail editor")
        state.back()
        try expect(state.route == .weekly && CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-03",
                   "Back from a weekly record restores the same weekly range")
        state.openCapture(capture.id)
        try expect(state.selectedDraft === draft && state.selectedDraft?.comment == "A comment not saved yet",
                   "Reopening a weekly record retains its unsaved comment draft")
        state.back()
        state.back()
        try expect(state.route == .daily && state.selectedDay == originalDay && state.filter == .tasks,
                   "Back from Weekly returns to the original Daily date and filter")
        state.selectTimelineMode(.weekly)
        state.dailyScrollID = .capture(.capture(capture.id))
        let chosenDay = state.weeklyDays[2]
        state.selectWeeklyDay(chosenDay)
        try expect(state.route == .daily && state.dayKey == "2023-12-30" && state.dailyScrollID == nil,
                   "Choosing a column opens that day and clears an unrelated Daily scroll target")
        try expect(state.filter == .tasks && draft.comment == "A comment not saved yet" && state.newTaskDraft.hasChanges,
                   "Selecting a weekly day preserves both drafts and the active filter")
        state.openWeekly()
        state.showCurrentWeek()
        let todayKey = CaptureCalendar.dayString(Date())
        try expect(CaptureCalendar.dayString(state.weekEndingDay) == todayKey && keys(state.weeklyDays).last == todayKey,
                   "This week shows the seven dates ending today")
        state.moveWeek(1)
        try expect(CaptureCalendar.dayString(state.weekEndingDay) == todayKey,
                   "Advancing from the current week cannot reveal a future week")
        state.weekEndingDay = Calendar.current.date(byAdding: .day, value: -3, to: Date())!
        state.moveWeek(1)
        try expect(CaptureCalendar.dayString(state.weekEndingDay) == todayKey,
                   "An advance that would cross today clamps the range to today")
        let futureDay = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        state.selectWeeklyDay(futureDay)
        try expect(state.dayKey <= todayKey, "A direct weekly day selection cannot open a future Daily date")
    }

    @MainActor private static func checkInboxCalendarNavigation(_ state: AppState, capture: Capture) throws {
        let selected = date("2024-01-03 12:00")
        let expectedDays = ["2023-12-28", "2023-12-29", "2023-12-30", "2023-12-31", "2024-01-01", "2024-01-02", "2024-01-03"]
        state.openInbox()
        state.selectedDay = selected
        state.filter = .text
        state.dailyScrollID = .capture(.capture(capture.id))
        state.newNoteText = "Unfinished note from Inbox"
        state.newTaskDraft.text = "Unfinished task from Inbox"
        state.selectTimelineMode(.weekly)
        try expect(state.route == .weekly && state.selectedDay == selected && keys(state.weeklyDays) == expectedDays,
                   "Inbox opens Week directly with exactly seven local dates ending on the selected day")
        try expect(state.filter == .text && state.newNoteText == "Unfinished note from Inbox"
                   && state.newTaskDraft.text == "Unfinished task from Inbox"
                   && state.dailyScrollID == .capture(.capture(capture.id)),
                   "Inbox to Week preserves its filter, note and task drafts, and Daily scroll anchor")
        state.selectTimelineMode(.daily)
        try expect(state.route == .daily && state.selectedDay == selected && state.filter == .text,
                   "Day returns from Inbox's Week to the same date and filter")
        state.openInbox()
        state.selectTimelineMode(.daily)
        try expect(state.route == .daily && state.selectedDay == selected && state.filter == .text
                   && state.dailyScrollID == .capture(.capture(capture.id))
                   && state.newNoteText == "Unfinished note from Inbox"
                   && state.newTaskDraft.text == "Unfinished task from Inbox",
                   "Inbox opens Day directly without resetting the date, filter, drafts or scroll anchor")
        state.openInbox()
        try expect(state.route == .inbox && state.selectedDay == selected && state.filter == .text,
                   "Returning to Inbox triage retains the calendar date and filter")
        state.clearNewNoteDraft()
    }

    /// Only this test executable's timezone cache and TZ environment change.
    /// An explicit refresh exercises the same path as a wake/zone notification.
    @MainActor private static func checkCalendarTravel(root: URL) throws {
        let originalZone = ProcessInfo.processInfo.environment["TZ"]
        defer {
            if let originalZone { setenv("TZ", originalZone, 1) } else { unsetenv("TZ") }
            tzset()
            NSTimeZone.resetSystemTimeZone()
        }
        func travel(to zone: String) throws {
            setenv("TZ", zone, 1)
            tzset()
            NSTimeZone.resetSystemTimeZone()
            try expect(TimeZone.current.identifier == zone && Calendar.current.timeZone.identifier == zone,
                       "The isolated fixture uses the explicitly simulated zone \(zone)")
        }

        try travel(to: "Pacific/Auckland")
        let sameCivilToday = ISO8601DateFormatter().date(from: "2025-07-10T09:00:00Z")!
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let state = AppState(store: store, previews: PreviewService(store: store),
                             reminders: ReminderService(store: store, client: WeeklyNotificationClient()))
        let receipt = try store.capture(text: "Fictional travel reference", at: date("2025-07-03 00:10"))[0]
        let persisted = try encodedCaptures(store)
        state.refreshCurrentDay(at: sameCivilToday)
        state.selectedDay = date("2025-07-02 00:05")
        state.navigate(to: .daily)
        state.openWeekly()
        let trailingDates = keys(state.weeklyDays)
        let chosen = ["2025-07-03", "2025-07-07"]
        try expect(state.setWeeklyDays(chosen.map { date($0 + " 12:00") }),
                   "Auckland's historical nonconsecutive dates are accepted")
        let historyCount = state.navigationHistory.entries.count
        try travel(to: "America/Los_Angeles")
        state.refreshCurrentDay(at: sameCivilToday)
        let observed = "Day=\(state.dayKey), Week=\(keys(state.weeklyDays)), end=\(CaptureCalendar.dayString(state.weekEndingDay))"
        print("TRAVEL_OBSERVED \(observed)")
        try expect(state.currentDayKey == "2025-07-10" && state.dayKey == "2025-07-02"
                && keys(state.weeklyDays) == chosen && CaptureCalendar.dayString(state.weekEndingDay) == chosen.last,
                   "Historical Day and custom Week retain their civil dates when today is unchanged: \(observed)")
        try expect(state.weeklyCaptureSnapshot.visibleCaptures.map(\.id) == [receipt.id],
                   "A pre-travel receipt remains visible on its original selected calendar date")
        state.back()
        try expect(state.route == .weekly && !state.isCustomWeekSelection && keys(state.weeklyDays) == trailingDates,
                   "Back restores the original historical trailing week after travel")
        state.back()
        try expect(state.route == .daily && state.dayKey == "2025-07-02",
                   "Back restores the original historical Day in the new zone")
        state.forward(); state.forward()
        try expect(state.route == .weekly && keys(state.weeklyDays) == chosen
                && state.navigationHistory.entries.count == historyCount,
                   "Forward restores the exact sparse dates and does not create a new visit")

        // Cross the date line westward. Tomorrow in the old zone is no longer
        // a selectable capture day in the new one. Historical members stay put.
        try travel(to: "Pacific/Auckland")
        let acrossMidnight = ISO8601DateFormatter().date(from: "2025-07-10T18:00:00Z")!
        state.refreshCurrentDay(at: acrossMidnight)
        state.selectedDay = date("2025-07-11 00:10")
        try expect(state.setWeeklyDays([date("2025-07-03 12:00"), date("2025-07-10 12:00"), date("2025-07-11 12:00")]),
                   "The custom week can include the originating zone's current day")
        state.dailyScrollID = .capture(.capture(receipt.id))
        try travel(to: "America/Los_Angeles")
        state.refreshCurrentDay(at: acrossMidnight)
        try expect(state.currentDayKey == "2025-07-10" && state.dayKey == state.currentDayKey && state.dailyScrollID == nil,
                   "A previously current day follows local today and releases its obsolete scroll target")
        try expect(keys(state.weeklyDays) == ["2025-07-03", "2025-07-10"]
                && CaptureCalendar.dayString(state.weekEndingDay) == "2025-07-10",
                   "Future members clamp to today and deduplicate without losing older selected dates")
        let afterTravel = try encodedCaptures(store)
        try expect(afterTravel == persisted,
                   "Timezone changes and navigation leave stored receipts and their original timestamps unchanged")
    }

    @MainActor private static func checkRollover(_ state: AppState) throws {
        state.refreshCurrentDay(at: date("2024-01-31 23:58"))
        state.selectedDay = date("2024-01-31 12:00")
        state.openWeekly()
        state.refreshCurrentDay(at: date("2024-02-01 00:01"))
        try expect(state.route == .weekly && state.dayKey == "2024-02-01"
                   && keys(state.weeklyDays) == ["2024-01-26", "2024-01-27", "2024-01-28", "2024-01-29", "2024-01-30", "2024-01-31", "2024-02-01"],
                   "An open current week advances at midnight across a month boundary")
        state.refreshCurrentDay(at: date("2024-02-05 09:00"))
        try expect(state.dayKey == "2024-02-05" && CaptureCalendar.dayString(state.weekEndingDay) == "2024-02-05",
                   "Waking after several days advances a previously current weekly view")
        state.moveWeek(-1)
        let historicalRange = keys(state.weeklyDays)
        state.refreshCurrentDay(at: date("2024-02-06 09:00"))
        try expect(keys(state.weeklyDays) == historicalRange && state.route == .weekly,
                   "Midnight does not replace an intentionally browsed historical week")
        state.selectedDay = date("2023-12-31 12:00")
        state.weekEndingDay = date("2024-02-06 12:00")
        state.refreshCurrentDay(at: date("2024-02-07 09:00"))
        try expect(state.dayKey == "2023-12-31" && CaptureCalendar.dayString(state.weekEndingDay) == "2024-02-07",
                   "A current weekly range can advance without changing a historical Daily return date")
    }

    @MainActor private static func checkScopedSearchActions(_ state: AppState) throws {
        state.filter = .all
        state.query = "Weekly fictional note"
        state.selectedDay = date("2024-01-03 12:00")
        state.openWeekly()
        let visibleWeek = keys(state.weeklyDays)
        state.performSearchCommand()
        try expect(state.route == .search && state.searchScope == .all && state.searchProject == nil
                   && state.searchSource == nil && state.filter == .all && !state.showSearchContext
                   && keys(state.weeklyDays) == visibleWeek && !state.weeklySearchActionsPresented,
                   "The shared Search command starts globally without changing the visible seven-day context")
        state.back()
        try expect(CaptureCalendar.dayString(state.weeklyActionDay) == "2024-01-03",
                   "Weekly day actions use the preserved selected day when it is inside the range")

        state.moveWeek(-1)
        try expect(state.dayKey == "2024-01-03"
                   && CaptureCalendar.dayString(state.weeklyActionDay) == "2023-12-27",
                   "An off-screen Daily return date is preserved while Weekly actions resolve to the visible range end")
        let chosen = state.weeklyDays[2]
        state.selectWeeklyActionDay(chosen)
        try expect(state.route == .weekly && Calendar.current.isDate(state.selectedDay, inSameDayAs: chosen),
                   "The Weekly action picker changes its day without leaving Weekly")

        state.selectedDay = date("2024-01-03 12:00")
        state.openWeekly()
        state.openSearch(day: state.weeklyActionDay)
        try expect(state.route == .search && state.searchScope == .day("2024-01-03")
                   && state.searchScopeTitle.contains("2024"),
                   "Search Day records its exact receipt date and exposes a readable scope")
        try expect(state.searchGroups.map(\.day) == ["2024-01-03"],
                   "Search Day returns matches only from the selected day")
        state.performSearchCommand()
        try expect(state.route == .search && state.searchScope == .day("2024-01-03"),
                   "Refocusing Search preserves an explicitly chosen receipt date")
        state.back()
        try expect(state.route == .weekly && CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-03",
                   "Back from a day-scoped search restores the same Weekly range")

        let weekKeys = Set(keys(state.weeklyDays))
        state.openSearch(week: state.weeklyDays)
        try expect(state.searchScope == .week(weekKeys)
                   && Set(state.searchGroups.map(\.day)) == weekKeys,
                   "Search Week covers all seven fixed calendar dates, including across the year boundary")
        try expect(state.searchGroups.flatMap(\.entries).allSatisfy { weekKeys.contains($0.capture.captureDay) },
                   "Search Week context never leaks beyond its selected date set")
        state.back()
        try expect(state.route == .weekly,
                   "Back from a week-scoped search returns to Weekly")

        state.openSearch()
        try expect(state.searchScope == .all && state.route == .search && state.searchProject == nil
                   && state.searchSource == nil && state.filter == .all && !state.showSearchContext
                   && Set(keys(state.weeklyDays)) == weekKeys,
                   "A new Search session starts globally while preserving the Weekly return context")
        state.setSearchWeek(ending: state.weekEndingDay)
        try expect(state.searchScope == .week(weekKeys), "A deliberate week refinement narrows the current search")
        state.searchEverything()
        try expect(state.searchScope == .all && state.searchProject == nil && state.filter == .all,
                   "Search Everything explicitly broadens the search to the whole archive")
        state.back()
        try expect(state.route == .weekly,
                   "An explicitly broadened search opened from Weekly also restores Weekly")
    }

    @MainActor private static func checkEmptyWeek() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinEmptyWeek-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let client = WeeklyNotificationClient()
        let state = AppState(store: store, previews: PreviewService(store: store),
                             reminders: ReminderService(store: store, client: client))
        let before = try encodedCaptures(store)
        let today = CaptureCalendar.dayString(Date())
        let expected = (0..<7).reversed().map {
            CaptureCalendar.dayString(Calendar.current.date(byAdding: .day, value: -$0, to: Date())!)
        }
        state.newTaskDraft.text = "Unsubmitted empty-week draft"
        for filter in CaptureFilter.allCases {
            state.route = .daily
            state.selectedDay = date("2024-01-03 12:00")
            state.weekEndingDay = date("2024-01-03 12:00")
            state.filter = filter
            state.selectTimelineMode(.weekly)
            try expect(state.route == .weekly && state.dayKey == "2024-01-03",
                       "The toggle opens Weekly from a historical empty Daily with \(filter.title) selected")
            let historicalExpected = (0..<7).reversed().map {
                CaptureCalendar.dayString(Calendar.current.date(byAdding: .day, value: -$0,
                    to: date("2024-01-03 12:00"))!)
            }
            try expect(keys(state.weeklyDays) == historicalExpected
                       && CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-03",
                       "An empty \(filter.title) toggle keeps seven dates ending on the selected day")
            try expect(state.filter == filter && state.weeklyDays.count == 7
                       && state.weeklyVisibleDays.isEmpty && state.weeklyActiveDays.isEmpty,
                       "An empty \(filter.title) week hides all columns while retaining its seven selected dates")
            let emptyDay = state.weeklyDays[2]
            state.selectWeeklyDay(emptyDay)
            try expect(state.route == .daily && Calendar.current.isDate(state.selectedDay, inSameDayAs: emptyDay)
                       && state.dailyCaptures.isEmpty && state.filter == filter,
                       "Selecting an empty \(filter.title) day returns to its empty Daily view")
        }
        state.route = .daily
        state.refreshCurrentDay(at: date("2024-01-03 23:59"))
        state.showCurrentWeek()
        try expect(state.dayKey == today && keys(state.weeklyDays) == expected,
                   "The current-week command refreshes a stale clock before opening the empty current week")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        state.refreshCurrentDay(at: tomorrow)
        try expect(state.dayKey == CaptureCalendar.dayString(tomorrow)
                   && CaptureCalendar.dayString(state.weekEndingDay) == CaptureCalendar.dayString(tomorrow),
                   "The current week opened from a stale clock still advances at the next midnight")
        try expect(state.newTaskDraft.text == "Unsubmitted empty-week draft" && state.newTaskDraft.hasChanges,
                   "Opening and selecting empty days preserves an unsaved task draft")
        let after = try encodedCaptures(store)
        let reopened = try CaptureStore(root: root)
        try expect(after == before && reopened.captures.isEmpty,
                   "Empty weekly navigation creates no records or persisted capture changes")
        try expect(client.permissionRequests == 0 && client.scheduled.isEmpty,
                   "Empty weekly navigation never requests or schedules notifications")
    }

    @MainActor private static func checkSparseWeek(root: URL) throws {
        let store = try CaptureStore(root: root)
        _ = try store.capture(text: "Sparse first note", at: date("2023-12-28 09:00"))
        _ = try store.capture(text: "Sparse middle note", at: date("2024-01-01 09:00"))
        let task = try store.createTask(text: "Sparse completed task", at: date("2024-01-03 09:00"))
        try store.setTaskCompleted(task, completed: true)
        let state = AppState(store: store, previews: PreviewService(store: store),
                             reminders: ReminderService(store: store, client: WeeklyNotificationClient()))
        state.selectedDay = date("2024-01-03 12:00")
        state.openWeekly()
        try expect(keys(state.weeklyDays) == ["2023-12-28", "2023-12-29", "2023-12-30", "2023-12-31", "2024-01-01", "2024-01-02", "2024-01-03"],
                   "A sparse week retains the complete seven-date navigation range")
        let active = ["2023-12-28", "2024-01-01"]
        try expect(keys(state.weeklyActiveDays) == active,
                   "A date with only a task has no Captions calendar activity")
        try expect(keys(state.weeklyVisibleDays) == active,
                   "A sparse week renders its two caption dates in chronological order")
        try expect(state.dailyCaptureSnapshot.captures.isEmpty
                   && state.taskPageSections.completed.flatMap(\.items).contains { $0.id == task.id },
                   "A task-only day is empty in Captions and its task remains in Tasks")
        for filter in CaptureFilter.allCases {
            state.filter = filter
            let expected: [String]
            switch filter {
            case .all, .text, .tasks: expected = active
            case .links, .files, .media, .pdfs, .images, .voice: expected = []
            }
            try expect(keys(state.weeklyActiveDays) == active && keys(state.weeklyVisibleDays) == expected,
                       "The \(filter.title) filter shows only matching populated dates without changing the activity count")
        }

        let selectedDates = state.weeklyDays
        state.filter = .links
        let link = try store.capture(text: "https://example.invalid/sparse-week", at: date("2023-12-29 09:00"))[0]
        try expect(keys(state.weeklyVisibleDays) == ["2023-12-29"],
                   "Adding the first matching capture reveals its previously hidden day immediately")
        let note = try store.capture(text: "A note hidden by the links filter", at: date("2023-12-30 09:00"))[0]
        try expect(keys(state.weeklyVisibleDays) == ["2023-12-29"],
                   "Adding a nonmatching capture does not create an empty filtered column")
        _ = try store.remove(link)
        try expect(state.weeklyVisibleDays.isEmpty && state.weeklyDays == selectedDates,
                   "Removing the last matching capture hides its column without changing the selected dates")
        state.filter = .all
        try expect(keys(state.weeklyVisibleDays) == ["2023-12-28", "2023-12-30", "2024-01-01"],
                   "Clearing the filter restores the remaining populated dates")
        _ = try store.remove(note)
        try expect(keys(state.weeklyVisibleDays) == active,
                   "Removing a day's final capture hides that date from the unfiltered board")

        state.filter = .tasks
        let carry = try store.createTask(text: "Sparse carried task", at: date("2023-12-27 09:00"))
        try expect(keys(state.weeklyVisibleDays) == active && state.captionFilter == .all,
                   "A stale Tasks filter leaves Captions unfiltered, and older tasks add no activity")
        try store.setTaskCompleted(carry, completed: true)
        try expect(keys(state.weeklyVisibleDays) == active,
                   "Completing an older task does not change which dates have captured receipts")
        let scheduled = try store.createTask(text: "Sparse reminder task", at: date("2023-12-27 09:00"))
        try store.update(scheduled, comment: "Keep the reminder day visible", reminderAt: date("2024-01-02 10:00"),
                         reminderTimeZoneID: TimeZone.current.identifier)
        try expect(keys(state.weeklyVisibleDays) == active,
                   "An older task's reminder date adds no Captions activity")
        try store.setTaskCompleted(scheduled, completed: true)
        try expect(keys(state.weeklyVisibleDays) == active && state.weeklyDays == selectedDates,
                   "Completing the reminder task leaves receipt dates and calendar selection unchanged")
        state.openSearch()
        state.filter = .tasks
        state.query = "Sparse completed task"
        try expect(state.searchGroups.flatMap(\.entries).filter(\.isMatch).map(\.id) == [task.id],
                   "Global Search can still find a completed task by title")
    }

    @MainActor private static func checkDateSelectionModel() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func localDate(_ day: Int, hour: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: 2024, month: 3, day: day, hour: hour))!
        }
        let now = localDate(31)
        let selection = WeeklyDateSelection(days: [localDate(11), localDate(9), localDate(10), localDate(9, hour: 8)],
                                            calendar: calendar, now: now)!
        try expect(selection.days.count == 3 && selection.days == selection.days.sorted(),
                   "The selection normalizes duplicate timestamps to unique sorted local dates")
        try expect(selection.days.allSatisfy { calendar.startOfDay(for: $0) == $0 },
                   "Custom dates use local day boundaries rather than receipt times")
        let intervals = zip(selection.days, selection.days.dropFirst()).map { $1.timeIntervalSince($0) }
        try expect(intervals.contains(23 * 3600), "Selections retain distinct dates through spring DST")
        let forward = selection.shifted(weeks: 1, calendar: calendar, now: now)!
        try expect(forward.days.map { calendar.component(.day, from: $0) } == [16, 17, 18],
                   "Next week shifts each chosen date by seven local calendar days across DST")
        try expect(forward.shifted(weeks: -1, calendar: calendar, now: now) == selection,
                   "Backward navigation exactly restores a chosen pattern across DST")
        let sparse = WeeklyDateSelection(days: [localDate(24), localDate(28), localDate(30)], calendar: calendar, now: now)!
        let clamped = sparse.shifted(weeks: 1, calendar: calendar, now: now)!
        try expect(clamped.days.map { calendar.component(.day, from: $0) } == [25, 29, 31],
                   "Clamping at today shifts all selected dates equally and preserves their gaps")
        try expect(clamped.shifted(weeks: 1, calendar: calendar, now: now) == clamped,
                   "Advancing a custom selection ending today is idempotent")
        try expect(WeeklyDateSelection(days: [], calendar: calendar, now: now) == nil,
                   "The calendar model rejects an empty selection")
        try expect(WeeklyDateSelection(days: (1...8).map { localDate($0) }, calendar: calendar, now: now) == nil,
                   "The calendar model rejects more than seven unique days")
        try expect(WeeklyDateSelection(days: (1...7).map { localDate($0) }, calendar: calendar, now: now)?.days.count == 7,
                   "The calendar model accepts exactly seven days")
        try expect(WeeklyDateSelection(days: [localDate(32)], calendar: calendar, now: now) == nil,
                   "Future dates cannot be added to capture history")
        try expect(WeeklyDateSelection(days: [Date(timeIntervalSinceReferenceDate: .infinity)], calendar: calendar, now: now) == nil,
                   "Nonfinite dates are rejected without calendar arithmetic")
        try expect(selection.shifted(weeks: Int.max, calendar: calendar, now: now) == nil,
                   "An overflowing navigation amount leaves the valid selection available")
    }

    @MainActor private static func checkCustomDates(root: URL) throws {
        let store = try CaptureStore(root: root)
        let first = try store.capture(text: "Custom first receipt", at: date("2024-01-01 09:00"))[0]
        _ = try store.capture(text: "Excluded gap receipt", at: date("2024-01-02 09:00"))
        let last = try store.capture(text: "Custom last receipt", at: date("2024-01-04 09:00"))[0]
        let client = WeeklyNotificationClient()
        let state = AppState(store: store, previews: PreviewService(store: store),
                             reminders: ReminderService(store: store, client: client))
        let before = try encodedCaptures(store)
        state.selectedDay = date("2024-01-04 12:00")
        state.filter = .text
        state.newTaskDraft.text = "Keep this unfinished draft"
        state.dailyScrollID = .capture(.capture(last.id))
        state.openWeekly()
        let picked = [date("2024-01-04 09:00"), date("2024-01-01 12:00"), date("2024-01-03 08:00"), date("2024-01-01 17:00")]
        try expect(state.setWeeklyDays(picked), "The picker can apply nonconsecutive dates with duplicate timestamps")
        let expected = ["2024-01-01", "2024-01-03", "2024-01-04"]
        try expect(state.isCustomWeekSelection && keys(state.weeklyDays) == expected
                   && CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-04",
                   "The selected date set becomes the week source of truth with its latest day as anchor")
        try expect(keys(state.weeklyActiveDays) == ["2024-01-01", "2024-01-04"],
                   "Only selected populated dates contribute to the active-date count")
        try expect(keys(state.weeklyVisibleDays) == ["2024-01-01", "2024-01-04"],
                   "Only populated selected dates render; empty selected dates and unselected active dates stay hidden")
        for filter in CaptureFilter.allCases {
            state.filter = filter
            let visible = state.captionFilter == .all || state.captionFilter == .text ? ["2024-01-01", "2024-01-04"] : []
            try expect(keys(state.weeklyActiveDays) == ["2024-01-01", "2024-01-04"]
                       && keys(state.weeklyVisibleDays) == visible && keys(state.weeklyDays) == expected,
                       "\(filter.title) filtering hides dates without matching cards while preserving the selection and activity count")
        }
        state.filter = .text
        try expect(CaptureCalendar.dayString(state.weeklyActionDay) == "2024-01-04",
                   "Day-scoped actions retain an included selected day")
        state.selectTimelineMode(.daily)
        state.selectTimelineMode(.weekly)
        try expect(keys(state.weeklyDays) == expected && state.filter == .text
                   && state.dailyScrollID == .capture(.capture(last.id)) && state.newTaskDraft.hasChanges,
                   "Day/Week toggling preserves chosen dates, filtering, drafts and daily position")
        state.selectWeeklyDay(date("2024-01-01 12:00"))
        state.openWeekly()
        try expect(keys(state.weeklyDays) == expected && CaptureCalendar.dayString(state.weeklyActionDay) == "2024-01-01",
                   "Opening a selected day and returning to Week preserves the date collection")
        try expect(!state.setWeeklyDays([]) && keys(state.weeklyDays) == expected,
                   "Rejecting an empty picker selection leaves the current week untouched")
        try expect(!state.setWeeklyDays((1...8).map { date("2024-01-\(String(format: "%02d", $0)) 12:00") })
                   && keys(state.weeklyDays) == expected,
                   "An eighth selected date cannot silently remove another date")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        try expect(!state.setWeeklyDays([tomorrow]) && keys(state.weeklyDays) == expected,
                   "A future-only selection is rejected without changing the board")
        state.query = "receipt"
        state.openSearch(week: state.weeklyDays)
        try expect(state.searchScope == .week(Set(expected))
                   && Set(state.searchGroups.flatMap(\.entries).map { $0.capture.id }) == Set([first.id, last.id]),
                   "Search selected days covers exactly the selected dates and excludes captures in the gaps")
        try expect(state.searchScopeTitle == "3 selected days",
                   "A sparse search scope names the selected day count rather than implying a continuous range")
        state.back()
        try expect(state.route == .weekly && keys(state.weeklyDays) == expected,
                   "Returning from scoped search keeps the selected dates")
        state.moveWeek(-1)
        try expect(keys(state.weeklyDays) == ["2023-12-25", "2023-12-27", "2023-12-28"],
                   "Previous week shifts a sparse selection across the year boundary without filling gaps")
        state.moveWeek(1)
        try expect(keys(state.weeklyDays) == expected, "Next week restores the same sparse dates")
        state.refreshCurrentDay(at: date("2024-01-04 23:59"))
        state.refreshCurrentDay(at: date("2024-01-05 00:01"))
        try expect(keys(state.weeklyDays) == expected && CaptureCalendar.dayString(state.weekEndingDay) == "2024-01-04",
                   "Midnight never moves an explicitly chosen collection of dates")
        state.setWeekEndingDay(date("2024-01-04 12:00"))
        try expect(!state.isCustomWeekSelection && state.weeklyDays.count == 7,
                   "Choosing a conventional week ending resets explicit dates to a trailing seven-day range")
        try expect(state.setWeeklyDays([date("2024-01-03 12:00")]) && state.weeklyDays.count == 1
                   && state.weeklyVisibleDays.isEmpty && state.weeklyActiveDays.isEmpty,
                   "One chosen empty day remains selected without rendering an empty column")
        state.openSearch(week: state.weeklyDays)
        try expect(state.searchScopeTitle == prettyDay("2024-01-03"),
                   "A single selected day has one readable search date without a repeated range")
        state.back()
        state.showCurrentWeek()
        try expect(!state.isCustomWeekSelection && state.weeklyDays.count == 7
                   && Calendar.current.isDateInToday(state.weeklyDays.last!),
                   "Last seven days restores the current default range after a custom selection")
        let after = try encodedCaptures(store)
        try expect(before == after && client.permissionRequests == 0 && client.scheduled.isEmpty,
                   "Custom week selection never mutates captures or requests notifications")
    }

    @MainActor private static func checkReceiptScopeAndUpdates(root: URL) async throws {
        let store = try CaptureStore(root: root)
        let client = WeeklyNotificationClient()
        let state = AppState(store: store, previews: PreviewService(store: store),
                             reminders: ReminderService(store: store, client: client))
        let firstDay = date("2024-01-01 12:00")
        state.selectedDay = date("2024-01-07 12:00")
        state.openWeekly()
        try state.workspace.createProject(name: "Luma", colorHex: "6699CC")
        try state.workspace.createProject(name: "Northstar", colorHex: "CC9966")
        let pdf = try await store.importData(Data("Fictional document bytes".utf8),
            filename: "Project brief.pdf", at: firstDay, projectName: "Luma")
        state.selectedDay = firstDay
        try expect(ids(state.inboxCaptions) == [pdf.id]
                   && ids(state.dailyCaptureSnapshot.captures) == [pdf.id]
                   && ids(state.weeklyCaptureSnapshot.visibleCaptures) == [pdf.id],
                   "Inbox, Day and Week initially show the new caption")
        try store.convertToTask(pdf)
        try expect(state.inboxCaptions.isEmpty && state.dailyCaptureSnapshot.captures.isEmpty
                   && state.weeklyCaptureSnapshot.visibleCaptures.isEmpty
                   && state.taskPageSections.today.flatMap(\.items).contains { $0.id == pdf.id && $0.kind == .pdf },
                   "In-place conversion immediately removes the caption from all three modes and lists it in Tasks")
        try store.undoTaskConversion(pdf, previousParentID: nil)
        try expect(ids(state.inboxCaptions) == [pdf.id]
                   && ids(state.dailyCaptureSnapshot.captures) == [pdf.id]
                   && ids(state.weeklyCaptureSnapshot.visibleCaptures) == [pdf.id],
                   "Undo restores the same caption to Inbox, Day and Week")
        try store.convertToTask(pdf)
        try store.setTaskPlanning(pdf, planning: TaskPlanning(plannedDay: "2024-01-03", deadline: date("2024-01-05 14:00")))
        try store.update(pdf, comment: "Fictional project context", reminderAt: date("2024-01-04 10:00"),
                         reminderTimeZoneID: TimeZone.current.identifier)
        let attachment = try await store.importData(Data("Fictional attachment".utf8), filename: "Reference.txt",
            at: date("2024-01-02 10:00"), projectName: "Luma", parentTask: pdf)
        let unfiled = try store.capture(text: "Unfiled reference", at: date("2024-01-03 09:00"))[0]
        let other = try store.createTask(text: "Northstar sprint", at: date("2024-01-04 11:00"), projectName: "Northstar")
        let before = try encodedCaptures(store)
        let expectedIDs = Set([attachment.id, unfiled.id])
        for _ in 0..<25 {
            let snapshot = state.weeklyCaptureSnapshot
            try expect(Set(ids(snapshot.visibleCaptures)) == expectedIDs && snapshot.visibleCaptures.count == expectedIDs.count,
                       "Repeated weekly renders show each non-task receipt once")
            try expect(snapshot.days.allSatisfy { day in day.captures.allSatisfy { $0.captureDay == day.id } },
                       "Planned, deadline and reminder dates never move or repeat a saved receipt")
        }
        let afterReading = try encodedCaptures(store)
        try expect(afterReading == before, "Reading the grouped week never mutates stored records")

        state.libraryProject = "Luma"
        try expect(ids(state.weeklyCaptureSnapshot.visibleCaptures) == [attachment.id],
                   "The shared project scope keeps the attachment caption in its task's project")
        try expect(state.projectReceiptCaptures(for: firstDay).isEmpty,
                   "Day and Week both omit the converted PDF")
        try store.setOrganization(pdf, pinned: false, projectName: "Northstar")
        try expect(state.weeklyCaptureSnapshot.visibleCaptures.isEmpty,
                   "Moving a task out of the selected project immediately moves its attachment receipts too")
        state.libraryProject = "Northstar"
        try expect(ids(state.weeklyCaptureSnapshot.visibleCaptures) == [attachment.id]
                   && Set(state.taskPageSections.today.flatMap(\.items).map(\.id)) == [pdf.id, other.id],
                   "Changing projects moves the attachment caption and keeps both parent tasks in Tasks")
        _ = try store.manageCards(captureIDs: [pdf.id], notes: [], action: .archive, workspace: state.workspace)
        try expect(state.weeklyCaptureSnapshot.visibleCaptures.isEmpty,
                   "Archiving a task removes its attachment from Week immediately")
        _ = try store.manageCards(captureIDs: [pdf.id], notes: [], action: .restore, workspace: state.workspace)
        try expect(ids(state.weeklyCaptureSnapshot.visibleCaptures) == [attachment.id],
                   "Restoring a task returns its attachment caption to its original date")
        state.libraryProject = nil
        state.workspace.explorerUnfiledOnly = true
        try expect(ids(state.weeklyCaptureSnapshot.visibleCaptures) == [unfiled.id],
                   "Unfiled scope shows only unfiled receipts, with no named-project attachments")
        state.workspace.explorerUnfiledOnly = false
        try expect(Set(ids(state.weeklyCaptureSnapshot.visibleCaptures)) == expectedIDs,
                   "Returning to All projects restores all active weekly receipts immediately")
        _ = try store.manageProject(name: "Northstar", action: .archive, workspace: state.workspace)
        try expect(ids(state.weeklyCaptureSnapshot.visibleCaptures) == [unfiled.id],
                   "Archiving a project hides its receipts and task attachments throughout Week")
        _ = try store.manageProject(name: "Northstar", action: .restore, workspace: state.workspace)
        try expect(Set(ids(state.weeklyCaptureSnapshot.visibleCaptures)) == expectedIDs,
                   "Restoring a project repopulates the week without duplicate cards")
        try expect(client.permissionRequests == 0 && client.scheduled.isEmpty,
                   "Receipt filtering never requests notification access or reschedules tasks")
        // Window sizing and Daily must use the same project-scoped feed.
        let isolatedDay = date("2025-02-05 12:00")
        _ = try store.capture(text: "One visible receipt", at: isolatedDay, projectName: "Frame A")
        state.selectedDay = isolatedDay
        state.libraryProject = "Frame A"
        state.filter = .all
        let height = CornerGeometry.dailyPanelHeight(for: state)
        // Mimic a synchronous layout listener reading the old @Published array.
        let listener = state.objectWillChange.sink { _ in _ = state.dailyCaptureSnapshot }
        defer { listener.cancel() }
        _ = try store.capture(text: "Receipt in a hidden project", at: isolatedDay, projectName: "Frame B")
        _ = try store.capture(text: "Another hidden receipt", at: isolatedDay, projectName: "Frame B")
        try expect(state.dailyCaptureSnapshot.cards.count == 1 && height < 560
                   && CornerGeometry.dailyPanelHeight(for: state) == height,
                   "Receipts in another project neither add Daily cards nor enlarge the window")
        _ = try store.capture(text: "New receipt in the visible project", at: isolatedDay, projectName: "Frame A")
        try expect(state.dailyCaptureSnapshot.cards.count == 2,
                   "Synchronous layout during insertion cannot preserve the old project feed")
        state.libraryProject = nil
        try expect(state.dailyCaptureSnapshot.cards.count == 4 && CornerGeometry.dailyPanelHeight(for: state) == 560,
                   "All projects includes all four rows and respects the window height cap")
    }

    @MainActor private static func checkLargeReceiptSnapshot() throws {
        let dayKeys = ["2024-01-01", "2024-01-02", "2024-01-03", "2024-01-04", "2024-01-05", "2024-01-06", "2024-01-07"]
        let days = dayKeys.map { date("\($0) 12:00") }
        let receipts = (0..<5_000).map { index in
            Capture(capturedAt: days[index % days.count].addingTimeInterval(Double(index)),
                    kind: index.isMultiple(of: 3) ? .task : .text,
                    originalText: "Fictional stress receipt \(index)", title: "Receipt \(index)",
                    captureDay: dayKeys[index % dayKeys.count])
        }
        let start = Date()
        let snapshot = WeeklyCaptureSnapshot(captures: receipts, days: days + [days[0]], filter: .all)
        let milliseconds = Date().timeIntervalSince(start) * 1_000
        try expect(snapshot.days.count == 7 && snapshot.visibleCaptures.count == receipts.count
                   && Set(ids(snapshot.visibleCaptures)).count == receipts.count,
                   "A 5,000-receipt week retains every record once even if a caller repeats a selected date")
        try expect(snapshot.days.allSatisfy { day in day.captures.allSatisfy { $0.captureDay == day.id } },
                   "Large weekly membership follows stored dates without unfinished-task carryover")
        let sourceZone = TimeZone(secondsFromGMT: 14 * 3_600)!
        let travelReceipt = Capture(capturedAt: ISO8601DateFormatter().date(from: "2024-01-01T12:30:00Z")!,
                                    timeZone: sourceZone, kind: .task, title: "Receipt saved while travelling")
        let travelled = WeeklyCaptureSnapshot(captures: [travelReceipt], days: days, filter: .all)
        try expect(travelled.visibleDays.map(\.id) == ["2024-01-02"] && travelled.visibleCaptures.count == 1,
                   "Travelling across time zones keeps the receipt's stored date and never duplicates it")
        let sparse = WeeklyCaptureSnapshot(captures: receipts, days: [days[0], days[3], days[6]], filter: .all)
        try expect(Set(sparse.visibleCaptures.map(\.captureDay)) == [dayKeys[0], dayKeys[3], dayKeys[6]]
                   && Set(ids(sparse.visibleCaptures)).count == sparse.visibleCaptures.count,
                   "Sparse custom dates exclude gaps while preserving unique membership")
        print(String(format: "Weekly 5,000-receipt grouping: %.3f ms (diagnostic, not a hardware qualification)", milliseconds))
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinWeeklyState-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let client = WeeklyNotificationClient()
        let reminders = ReminderService(store: store, client: client)
        let state = AppState(store: store, previews: PreviewService(store: store), reminders: reminders)
        let dayKeys = ["2023-12-28", "2023-12-29", "2023-12-30", "2023-12-31", "2024-01-01", "2024-01-02", "2024-01-03"]
        let notes = try dayKeys.map { try store.capture(text: "Weekly fictional note for \($0)", at: date("\($0) 17:00"))[0] }
        let carry = try store.createTask(text: "Unscheduled unfinished weekly task", at: date("2023-12-27 09:00"))
        let scheduled = try store.createTask(text: "Task due only on New Year's Day", at: date("2023-12-28 09:00"))
        try store.update(scheduled, comment: "Original planned context", reminderAt: date("2024-01-01 10:00"), reminderTimeZoneID: TimeZone.current.identifier)
        let completed = try store.createTask(text: "Completed weekly task", at: date("2023-12-29 10:00"))
        try store.setTaskCompleted(completed, completed: true)
        let sameDay = try store.createTask(text: "Created and due on the same day", at: date("2024-01-01 12:00"))
        try store.update(sameDay, comment: "Same-day context", reminderAt: date("2024-01-01 14:00"), reminderTimeZoneID: TimeZone.current.identifier)
        _ = try store.createTask(text: "Task after the viewed range", at: date("2024-01-04 09:00"))
        let link = try store.capture(text: "https://example.invalid/weekly", at: date("2023-12-30 16:00"))[0]
        let document = try await store.importData(Data("Fictional weekly document".utf8), filename: "Weekly-fixture.txt", at: date("2023-12-31 16:00"))
        let imageBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl6pAAAAABJRU5ErkJggg==")!
        let image = try await store.importData(imageBytes, filename: "Weekly-fixture.png", at: date("2024-01-02 16:00"))
        let expected: [[UUID]] = [
            [notes[0].id],
            [notes[1].id],
            [notes[2].id, link.id],
            [notes[3].id, document.id],
            [notes[4].id],
            [notes[5].id, image.id],
            [notes[6].id]
        ]
        let savedSnapshots = try encodedCaptures(store)
        let folders = Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, store.archiveURL(for: $0)) })
        let archivedRecords = try Dictionary(uniqueKeysWithValues: store.captures.map { capture in
            (capture.id, try Data(contentsOf: store.archiveURL(for: capture)!.appendingPathComponent("Capture.json")))
        })
        state.selectedDay = date("2024-01-03 12:00")
        state.openWeekly()
        try expect(keys(state.weeklyVisibleDays) == dayKeys && keys(state.weeklyActiveDays) == dayKeys,
                   "A fully active week renders all seven dates")
        let selectedBeforeReading = state.selectedDay
        let rangeBeforeReading = state.weekEndingDay
        let week = state.weeklyCaptureSnapshot
        try expect(Set(ids(week.visibleCaptures)).count == week.visibleCaptures.count,
                   "The complete weekly board shows each receipt exactly once across all dates")
        for (index, day) in state.weeklyDays.enumerated() {
            let captures = week.days[index].captures
            try expect(ids(captures) == expected[index], "Weekly \(dayKeys[index]) shows its receipts in capture-time order")
            try expect(captures.allSatisfy { $0.captureDay == dayKeys[index] },
                       "Every card belongs to the date printed above its column")
            try expect(Set(ids(captures)).count == captures.count, "Weekly \(dayKeys[index]) never duplicates a record within a column")
            try expect(state.isTaskAtTop(carry, on: day), "The separate daily task helper still carries unfinished tasks to \(dayKeys[index])")
            try expect(state.isTaskAtTop(scheduled, on: day) == (dayKeys[index] == "2024-01-01"),
                       "The scheduled task is promoted only on its reminder date")
            try expect(!captures.contains(where: \.isTask) && !state.isTaskAtTop(completed, on: day),
                       "Weekly captions exclude all tasks and the daily task helper never promotes completed tasks")
        }
        try expect(state.selectedDay == selectedBeforeReading && state.weekEndingDay == rangeBeforeReading,
                   "Reading all seven columns does not mutate Daily or Weekly navigation")
        for filter in CaptureFilter.allCases {
            state.filter = filter
            let visible: [String]
            switch filter {
            case .all, .text, .tasks: visible = dayKeys
            case .links: visible = ["2023-12-30"]
            case .files: visible = ["2023-12-31"]
            case .media, .images: visible = ["2024-01-02"]
            case .pdfs, .voice: visible = []
            }
            try expect(keys(state.weeklyVisibleDays) == visible && keys(state.weeklyActiveDays) == dayKeys
                       && keys(state.weeklyDays) == dayKeys,
                       "The \(filter.title) filter shows only matching columns while preserving selected and active dates")
            let values = state.weeklyCaptureSnapshot.visibleCaptures
            try expect(Set(ids(values)).count == values.count,
                       "The \(filter.title) filter never repeats a capture in multiple columns")
            switch filter {
            case .all: try expect(values.count == expected.flatMap { $0 }.count, "All filter restores all seven columns")
            case .text: try expect(ids(values) == notes.map(\.id), "Text filter applies across the whole week")
            case .links: try expect(ids(values) == [link.id], "Links filter applies across the whole week")
            case .files: try expect(ids(values) == [document.id], "Files filter applies across the whole week")
            case .media, .images: try expect(ids(values) == [image.id], "Image and media filters find the sample image across the whole week")
            case .pdfs, .voice: try expect(values.isEmpty, "Unmatched exact file types leave the week empty")
            case .tasks:
                try expect(ids(values) == expected.flatMap { $0 } && state.filter == .tasks,
                           "Captions ignore the shared Tasks filter without changing it for other surfaces")
            }
        }
        state.filter = .all
        try checkScopedSearchActions(state)
        try checkCalendar(state)
        try checkNavigation(state, capture: scheduled)
        try checkInboxCalendarNavigation(state, capture: scheduled)
        try checkRollover(state)
        try checkEmptyWeek()
        try checkSparseWeek(root: root.appendingPathComponent("Sparse"))
        try checkDateSelectionModel()
        try checkCustomDates(root: root.appendingPathComponent("Custom"))
        try await checkReceiptScopeAndUpdates(root: root.appendingPathComponent("ReceiptScope"))
        try checkLargeReceiptSnapshot()
        let snapshotsAfterBrowsing = try encodedCaptures(store)
        try expect(snapshotsAfterBrowsing == savedSnapshots, "Weekly browsing leaves every persisted capture field unchanged")
        try expect(store.captures.allSatisfy { store.archiveURL(for: $0) == folders[$0.id]! },
                   "Weekly browsing never relocates original archive folders")
        let recordsAfterBrowsing = try Dictionary(uniqueKeysWithValues: store.captures.map { capture in
            (capture.id, try Data(contentsOf: store.archiveURL(for: capture)!.appendingPathComponent("Capture.json")))
        })
        try expect(recordsAfterBrowsing == archivedRecords, "Weekly browsing leaves readable archive records byte-for-byte unchanged")
        let reopened = try CaptureStore(root: root)
        let reopenedSnapshots = try encodedCaptures(reopened)
        try expect(reopenedSnapshots == savedSnapshots, "Reopening storage confirms Weekly created no duplicates or mutations")
        try expect(client.permissionRequests == 0 && client.scheduled.isEmpty,
                   "Weekly browsing never asks for notifications or schedules an alert")
        try checkCalendarTravel(root: root.appendingPathComponent("Travel"))
        print("PASS: \(checks) weekly state checks; isolated store, local calendar, fake notifications.")
    }
}
