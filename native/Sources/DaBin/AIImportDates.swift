import Foundation

/// Dates filter source exchanges, using an inclusive first instant and an
/// exclusive end. A chosen end day includes that whole local calendar day.
/// Saved bounds are absolute instants; reopening a preset never moves them.
struct AIImportDates: Equatable, Sendable {
    enum Period: String, CaseIterable, Sendable {
        case all = "All dates", week = "Last 7 days", month = "Last 30 days"
        case custom = "Custom range", future = "From now on"

        static func options(allowsFuture: Bool) -> [Self] {
            allCases.filter { allowsFuture || $0 != .future }
        }
    }

    private(set) var period: Period
    private(set) var since: Date?
    private(set) var until: Date?
    var effectiveStart: Date? { period == .future ? since ?? .now : since }
    var lastDay: Date? { until.map { $0.addingTimeInterval(-1) } }

    var isValid: Bool {
        guard since?.timeIntervalSinceReferenceDate.isFinite != false,
              until?.timeIntervalSinceReferenceDate.isFinite != false else { return false }
        if let since, let until { return since < until }
        return true
    }

    init(since: Date? = nil, until: Date? = nil) {
        self.since = since
        self.until = until
        period = until != nil ? .custom : since != nil ? .future : .all
    }

    /// `now` is injectable for deterministic filtering before a future-only
    /// connection is saved. Once saved, its recorded `since` remains the boundary.
    func includes(_ date: Date, now: Date = .now) -> Bool {
        guard isValid, date.timeIntervalSinceReferenceDate.isFinite else { return false }
        let start = period == .future ? since ?? now : since
        guard start?.timeIntervalSinceReferenceDate.isFinite != false else { return false }
        return (start.map { date >= $0 } ?? true) && (until.map { date < $0 } ?? true)
    }

    func label(for choice: Period) -> String {
        if choice == .future && period == .future && since != nil { return "Since connection" }
        return choice.rawValue
    }

    var summary: String? {
        guard isValid else { return "Invalid date range" }
        if let since, let lastDay {
            let formatter = DateIntervalFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter.string(from: since, to: lastDay)
        }
        if let since { return "Since " + since.formatted(date: .abbreviated, time: .shortened) }
        return lastDay.map { "Through " + $0.formatted(date: .abbreviated, time: .omitted) }
    }

    var detail: String {
        switch period {
        case .all: return "Includes exchanges from any date."
        case .future:
            if let summary { return summary + " · New exchanges continue to sync." }
            return "Includes exchanges from the time you save."
        case .custom: return "Includes both dates. Later exchanges are outside this import."
        case .week, .month:
            return (summary ?? "") + " · Fixed dates. Later exchanges are outside this import."
        }
    }

    mutating func select(_ choice: Period, now: Date = .now, calendar: Calendar = .current) {
        guard choice != period else { return }
        let today = calendar.startOfDay(for: now)
        switch choice {
        case .all, .future:
            since = nil
            until = nil
        case .week, .month:
            guard let start = calendar.date(byAdding: .day, value: choice == .week ? -6 : -29, to: today),
                  let end = calendar.dateInterval(of: .day, for: today)?.end else { return }
            since = start
            until = end
        case .custom:
            let start = calendar.startOfDay(for: since ?? today)
            guard let end = calendar.dateInterval(of: .day, for: max(start, lastDay ?? today))?.end else { return }
            since = start
            until = end
        }
        period = choice
    }

    mutating func setFirstDay(_ day: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.dateInterval(of: .day, for: max(start, lastDay ?? day))?.end else { return }
        since = start
        until = end
    }

    mutating func setLastDay(_ day: Date, calendar: Calendar = .current) {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return }
        since = min(since ?? interval.start, interval.start)
        until = interval.end
    }
}
