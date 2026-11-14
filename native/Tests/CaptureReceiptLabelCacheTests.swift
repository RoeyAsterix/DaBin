import Foundation
import Dispatch

private func legacyClock(_ date: Date, _ offset: Int) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    formatter.timeZone = TimeZone(secondsFromGMT: offset)
    return formatter.string(from: date)
}

private func legacyDay(_ day: String, _ weekday: Bool) -> String {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy-MM-dd"
    guard let date = parser.date(from: day) else { return day }
    parser.locale = .current
    parser.dateFormat = weekday ? "EEE, d MMM yyyy" : "d MMM yyyy"
    return parser.string(from: date)
}

private func localizedDay(_ day: String, _ weekday: Bool, _ context: CaptureReceiptFormattingContext) -> String {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy-MM-dd"
    guard let date = parser.date(from: day) else { return day }
    parser.locale = context.locale
    parser.calendar = context.calendar
    parser.dateFormat = weekday ? "EEE, d MMM yyyy" : "d MMM yyyy"
    return parser.string(from: date)
}

// The test deliberately permits two miss builders to overlap. Keep its
// collected results synchronized independently from the cache under test.
private final class ReceiptConcurrentResults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        values.append(value)
    }

    var snapshot: [String] {
        lock.lock(); defer { lock.unlock() }
        return values
    }
}

@main struct CaptureReceiptLabelCacheTests {
    static func main() throws {
        var checks = 0
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            checks += 1
            if !value() { throw NSError(domain: "CaptureReceiptLabelCacheTests", code: checks,
                userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let notificationCenter = NotificationCenter()
        let cache = CaptureReceiptLabelCache(notifications: notificationCenter)
        let originalTimeZone = NSTimeZone.default
        defer { NSTimeZone.default = originalTimeZone }
        let stamp = Date(timeIntervalSinceReferenceDate: 815_025_900.123456)
        let days = ["2026-11-10", "2024-02-29", "2000-01-01", "1901-12-31", "invalid", "", "2026-13-35", "0000-01-01"]
        for zone in ["UTC", "Pacific/Auckland", "America/New_York"] {
            NSTimeZone.default = TimeZone(identifier: zone)!
            for day in days {
                for weekday in [false, true] {
                    let expected = legacyDay(day, weekday)
                    for _ in 0..<3 {
                        try expect(prettyDay(day, includeWeekday: weekday) == expected,
                                   "Production civil-date wrapper preserves exact legacy output")
                        try expect(cache.label(for: .day(day, weekday)) { legacyDay(day, weekday) } == expected,
                                   "Civil-date output must exactly match existing formatting and fallback")
                    }
                }
            }
            for offset in [-64_800, -18_000, -14_400, 0, 10_800, 19_800, 50_400, 999_999] {
                let expected = legacyClock(stamp, offset)
                let capture = Capture(capturedAt: stamp, kind: .text, originalText: "Fictional receipt",
                    title: "Receipt", captureDay: "2026-11-10", captureTimeZoneID: "UTC", captureUTCOffsetSeconds: offset)
                for _ in 0..<3 {
                    try expect(captureClock(capture) == expected,
                               "Production clock wrapper preserves exact legacy output")
                    try expect(captureReceiptText(capture) == "\(legacyDay(capture.captureDay, false)) · \(expected)",
                               "Production combined receipt preserves original civil day and clock")
                    try expect(cache.label(for: .clock(stamp, offset)) { legacyClock(stamp, offset) } == expected,
                               "Clock output must preserve fractional date, saved offset and invalid-zone fallback")
                }
            }
        }
        NSTimeZone.default = originalTimeZone
        for locale in ["en_US", "fr_FR", "ar_EG", "he_IL", "ja_JP", "th_TH"] {
            for calendarID in [Calendar.Identifier.gregorian, .hebrew, .buddhist] {
                let context = CaptureReceiptFormattingContext(locale: Locale(identifier: locale),
                    calendar: Calendar(identifier: calendarID), timeZone: TimeZone(secondsFromGMT: 0)!)
                for weekday in [false, true] {
                    let expected = localizedDay("2026-11-10", weekday, context)
                    let actual = cache.label(for: .day("2026-11-10", weekday), context: context) {
                        localizedDay("2026-11-10", weekday, context)
                    }
                    try expect(actual == expected, "Locale/calendar context changes must never reuse stale labels")
                }
            }
        }
        var calls = 0
        let key = CaptureReceiptLabelCache.Key.day("2026-11-10", false)
        let context = CaptureReceiptFormattingContext.current
        for _ in 0..<5 { _ = cache.label(for: key, context: context) { calls += 1; return "First" } }
        try expect(calls == 1, "A stable context reuses an immutable label")
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            notificationCenter.post(name: name, object: nil)
            _ = cache.label(for: key, context: context) { calls += 1; return "Refreshed" }
        }
        try expect(calls == 3, "Both preference notifications retire previously formatted labels")
        let reentrantNotifications = NotificationCenter()
        let reentrant = CaptureReceiptLabelCache(notifications: reentrantNotifications)
        let interrupted = reentrant.label(for: key, context: context) {
            reentrantNotifications.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            return "old context"
        }
        try expect(interrupted == "old context" && reentrant.snapshot.entryCount == 0,
                   "A notification during formatting cannot deadlock or repopulate an invalidated context")
        let refreshed = reentrant.label(for: key, context: context) { "new context" }
        try expect(refreshed == "new context" && reentrant.snapshot.entryCount == 1,
                   "The next request builds the current context after a reentrant invalidation")
        let small = CaptureReceiptLabelCache(maximumEntries: 4, maximumPayloadBytes: 48, notifications: NotificationCenter())
        for index in 0..<100 {
            _ = small.label(for: .day("day-\(index)", false)) { "label-\(index)" }
            try expect(small.snapshot.entryCount <= 4 && small.snapshot.retainedPayloadBytes <= 48,
                       "Every insertion stays inside both hard cache budgets")
        }
        let beforeOversize = small.snapshot
        for _ in 0..<3 {
            let huge = String(repeating: "x", count: 10_000)
            try expect(small.label(for: .day(huge, false)) { huge } == huge, "An oversized malformed day retains exact fallback")
            _ = small.label(for: .day("short", false)) { huge }
        }
        try expect(small.snapshot.entryCount == beforeOversize.entryCount && small.snapshot.retainedPayloadBytes == beforeOversize.retainedPayloadBytes,
                   "Oversized keys and labels are never retained")
        let overlapping = CaptureReceiptLabelCache(notifications: NotificationCenter())
        let missEntered = DispatchSemaphore(value: 0)
        let releaseMiss = DispatchSemaphore(value: 0)
        let workers = DispatchGroup()
        let results = ReceiptConcurrentResults()
        let overlappingKey = CaptureReceiptLabelCache.Key.day("forced", false)
        for _ in 0..<2 {
            workers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { workers.leave() }
                let label = overlapping.label(for: overlappingKey, context: context) {
                    missEntered.signal()
                    guard releaseMiss.wait(timeout: .now() + 5) == .success else { return "barrier timeout" }
                    return "shared-label"
                }
                results.append(label)
            }
        }
        // Always release both workers before asserting, including on admission
        // failure, so a failed regression cannot leave blocked owned work.
        let firstMissEntered = missEntered.wait(timeout: .now() + 2) == .success
        let secondMissEntered = missEntered.wait(timeout: .now() + 2) == .success
        releaseMiss.signal(); releaseMiss.signal()
        let workersFinished = workers.wait(timeout: .now() + 5) == .success
        try expect(firstMissEntered && secondMissEntered && workersFinished,
                   "Both same-key misses overlap and complete within bounded synchronization deadlines")
        try expect(results.snapshot == ["shared-label", "shared-label"],
                   "Concurrent same-key builders return identical immutable labels")
        try expect(overlapping.snapshot.entryCount == 1 && overlapping.snapshot.retainedPayloadBytes == 18,
                   "Overlapping insertion retains one six-byte key and one twelve-byte label, with no double accounting")
        let concurrent = CaptureReceiptLabelCache(notifications: NotificationCenter())
        DispatchQueue.concurrentPerform(iterations: 1000) { index in
            let result = concurrent.label(for: .clock(stamp, index % 4)) { "value-\(index % 4)" }
            precondition(result == "value-\(index % 4)")
        }
        try expect(concurrent.snapshot.entryCount == 4 && concurrent.snapshot.retainedPayloadBytes == 28,
                   "Concurrent requests retain exactly four seven-byte immutable labels without double accounting")
        print("PASS: \(checks) receipt-label cache exact-format, locale/calendar/timezone, immutable receipt, byte/count bounds, invalidation, reentrancy and concurrency checks")
    }
}
