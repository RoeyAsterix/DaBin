import Foundation

/// Resolve relative dates once for a filtering pass. The same civil boundaries
/// identify cached results, so Today advances after midnight without an archive
/// write and every row in one pass uses the same clock and time zone.
struct WorkspaceDateWindow: Equatable {
    let timeZone: TimeZone
    private let startDay: String?
    private let endDay: String?
    private let selectionKey: String

    init(filter: WorkspaceDateFilter, selection: ProjectDateSelection? = nil,
         now: Date = Date(), calendar: Calendar = .current) {
        timeZone = calendar.timeZone
        if let selection {
            startDay = selection.startDay
            endDay = selection.endDay
            selectionKey = selection.cacheKey
        } else if filter == .anytime {
            startDay = nil
            endDay = nil
            selectionKey = filter.rawValue
        } else {
            let distance = filter == .today ? 0 : filter == .lastSevenDays ? 6 : 29
            let start = calendar.date(byAdding: .day, value: -distance, to: now) ?? now
            startDay = CaptureCalendar.dayString(start, timeZone: calendar.timeZone)
            endDay = CaptureCalendar.dayString(now, timeZone: calendar.timeZone)
            selectionKey = filter.rawValue
        }
    }

    var isUnrestricted: Bool { startDay == nil }

    /// Notes derive their civil day from their timestamp, so the zone matters
    /// even for an explicit range whose saved day strings have not changed.
    var cacheKey: String {
        "\(selectionKey):\(startDay ?? ""):\(endDay ?? ""):\(timeZone.identifier)"
    }

    func includes(day: String) -> Bool {
        guard let startDay, let endDay else { return true }
        return day >= startDay && day <= endDay
    }
}
