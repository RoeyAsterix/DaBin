import Foundation

/// Deterministic source-date tests. No files, permissions, history or GUI needed.
@main struct AIImportDateTests {
    private struct Failure: Error { let message: String }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        guard value() else { throw Failure(message: message) }
    }

    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let now = day(2026, 12, 3)
        let all = AIImportDates()
        try expect(all.period == .all && all.since == nil && all.until == nil && all.effectiveStart == nil,
                   "All dates has no implicit future start or hidden bounds")
        try expect(all.includes(day(2020, 1, 1)) && all.includes(day(2030, 1, 1)), "All dates accepts every finite exchange date")
        try expect(AIImportDates.Period.options(allowsFuture: false) == [.all, .week, .month, .custom],
                   "Manual imports never offer an accidental future-only option")
        try expect(AIImportDates.Period.options(allowsFuture: true).last == .future,
                   "Future-only selection is available only when the caller opts in")

        for (period, span) in [(AIImportDates.Period.week, 7), (.month, 30)] {
            var dates = AIImportDates()
            dates.select(period, now: now, calendar: calendar)
            let expectedStart = calendar.date(byAdding: .day, value: -(span - 1), to: calendar.startOfDay(for: now))!
            let expectedEnd = calendar.dateInterval(of: .day, for: now)!.end
            try expect(dates.since == expectedStart && dates.until == expectedEnd, "Presets include today and the preceding local calendar days")
            try expect(dates.includes(expectedStart) && !dates.includes(expectedStart.addingTimeInterval(-0.001)),
                       "The first instant is inclusive and earlier exchanges are excluded")
            try expect(dates.includes(expectedEnd.addingTimeInterval(-0.001)) && !dates.includes(expectedEnd),
                       "The chosen final day is inclusive but next midnight is excluded")
            try expect(!dates.includes(day(2026, 12, 4)) && dates.summary != nil && dates.detail.contains("Fixed dates"),
                       "A bounded preset does not invent future days or imply ongoing sync")
            dates.select(period, now: day(2027, 1, 10), calendar: calendar)
            try expect(dates.since == expectedStart && dates.until == expectedEnd, "Re-rendering an already selected preset never slides its saved dates")
            let reopened = AIImportDates(since: dates.since, until: dates.until)
            try expect(reopened.period == .custom && reopened.since == expectedStart && reopened.until == expectedEnd,
                       "Reopening a preset retains exact instants as a custom range")
        }

        // Selecting only a DST transition day must cover 23 or 25 actual hours,
        // while the user's calendar continues to show one complete local day.
        for (date, hours) in [(day(2026, 3, 8), 23.0), (day(2026, 11, 1), 25.0)] {
            var dates = AIImportDates()
            dates.select(.custom, now: date, calendar: calendar)
            let interval = calendar.dateInterval(of: .day, for: date)!
            try expect(dates.since == interval.start && dates.until == interval.end,
                       "Custom dates use real local day boundaries through DST")
            try expect(dates.until!.timeIntervalSince(dates.since!) == hours * 3600,
                       "The calendar preserves the actual DST day length")
            try expect(dates.includes(interval.start) && dates.includes(interval.end.addingTimeInterval(-0.001)) && !dates.includes(interval.end),
                       "No message leaks across either DST-day boundary")
            try expect(calendar.isDate(dates.lastDay!, inSameDayAs: date), "The Through date stays on the selected DST calendar day")
            var week = AIImportDates()
            week.select(.week, now: date, calendar: calendar)
            try expect(calendar.dateComponents([.day], from: week.since!, to: week.until!).day == 7,
                       "A last-week preset counts seven calendar days across DST")
        }

        var custom = AIImportDates()
        custom.select(.custom, now: day(2026, 3, 7), calendar: calendar)
        custom.setLastDay(day(2026, 3, 10), calendar: calendar)
        custom.setFirstDay(day(2026, 3, 12), calendar: calendar)
        try expect(custom.since == calendar.startOfDay(for: day(2026, 3, 12))
                   && custom.until == calendar.dateInterval(of: .day, for: day(2026, 3, 12))!.end,
                   "Moving From after Through advances Through to the same complete day")
        custom.setLastDay(day(2026, 3, 6), calendar: calendar)
        try expect(custom.since == calendar.startOfDay(for: day(2026, 3, 6))
                   && custom.until == calendar.dateInterval(of: .day, for: day(2026, 3, 6))!.end,
                   "Moving Through before From retreats From to the same complete day")
        try expect(custom.isValid && custom.includes(day(2026, 3, 6)), "Editing reversed bounds leaves a valid inclusive-day range")
        for invalid in [AIImportDates(since: now, until: now), AIImportDates(since: now.addingTimeInterval(1), until: now),
                        AIImportDates(since: Date(timeIntervalSince1970: .infinity))] {
            try expect(!invalid.isValid && !invalid.includes(now), "Invalid restored bounds cannot match an exchange")
        }
        try expect(!all.includes(Date(timeIntervalSince1970: .nan)) && !all.includes(Date(timeIntervalSince1970: .infinity)),
                   "Nonfinite exchange dates never match even without a filter")

        var future = AIImportDates()
        future.select(.future, now: now, calendar: calendar)
        try expect(future.since == nil && future.until == nil && future.period == .future,
                   "Future-only mode defers its persistent boundary to the explicit save")
        try expect(!future.includes(now.addingTimeInterval(-1), now: now) && future.includes(now, now: now),
                   "A pending future-only choice never treats its nil since as All dates")
        let connected = AIImportDates(since: now)
        try expect(connected.includes(now, now: now.addingTimeInterval(3600)) && connected.label(for: .future) == "Since connection",
                   "A saved future subscription keeps its original connection instant")
        future.select(.all, now: now, calendar: calendar)
        try expect(future.effectiveStart == nil && future.includes(now.addingTimeInterval(-1)),
                   "Returning to All dates clears the future-only boundary")
        print("PASS: AIImportDateTests verified half-open boundaries, calendar presets, DST, reversed ranges and explicit future mode.")
    }
}
