import Foundation

enum TaskPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, low, medium, high
    var id: String { rawValue }
    var title: String { self == .none ? "No priority" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .none: return "minus.circle"
        case .low: return "arrow.down.circle"
        case .medium: return "equal.circle"
        case .high: return "exclamationmark.circle"
        }
    }
    var rank: Int {
        switch self { case .none: return 0; case .low: return 1; case .medium: return 2; case .high: return 3 }
    }
}

enum TaskRecurrence: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, daily, weekdays, weekly, monthly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Does not repeat"
        case .daily: return "Every day"
        case .weekdays: return "Every weekday"
        case .weekly: return "Every week"
        case .monthly: return "Every month"
        }
    }

    /// One future occurrence after completion. Missed periods never produce a backlog.
    /// Calendar arithmetic preserves local clock time across daylight-saving changes.
    func nextDate(after anchor: Date, notBefore now: Date, calendar: Calendar = .current) -> Date? {
        guard self != .none else { return nil }
        let component: Calendar.Component = self == .weekly ? .weekOfYear : self == .monthly ? .month : .day
        let elapsed = max(0, calendar.dateComponents([component], from: anchor, to: now).value(for: component) ?? 0)
        // Start near now even for a years-old imported task. Eight candidates
        // cover calendar rounding and weekends without unbounded background work.
        let first = max(1, elapsed)
        for increment in first...(first + 8) {
            guard let candidate = calendar.date(byAdding: component, value: increment, to: anchor) else { return nil }
            if self == .weekdays && calendar.isDateInWeekend(candidate) { continue }
            if candidate > now { return candidate }
        }
        return nil
    }
}

struct TaskChecklistItem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var text: String
    var isCompleted = false
}

struct TaskPlanning: Codable, Equatable, Sendable {
    var plannedDay: String?
    /// A local wall-clock label paired with plannedDay, independent of reminders.
    var plannedTime: String?
    var focusSession: TaskFocusSession?
    var deadline: Date?
    var priority: TaskPriority = .none
    var effortMinutes: Int?
    var order: Int?
    var recurrence: TaskRecurrence = .none
    var checklist: [TaskChecklistItem] = []
    var completedAt: Date?
    var previousOccurrenceID: UUID?
    var nextOccurrenceID: UUID?
    var followUpTaskID: UUID?
    var assistanceOrigin: AssistanceTaskOrigin?
    /// Retains the original cadence, so a January 31 routine returns to March 31 after February.
    var recurrenceAnchor: Date?

    var isValid: Bool {
        (plannedDay.map { TaskPlanningPolicy.date(for: $0) != nil } ?? true)
        && (plannedTime.map { plannedDay != nil && TaskPlanningPolicy.isValidLocalTime($0) } ?? true)
        && (focusSession.map { $0.isValid && effortMinutes != nil } ?? true)
        && (deadline.map { $0.timeIntervalSinceReferenceDate.isFinite } ?? true)
        && (effortMinutes.map { (1...10_080).contains($0) } ?? true)
        && (order.map { (0...1_000_000).contains($0) } ?? true)
        && (assistanceOrigin?.isValid ?? true)
        && checklist.count <= 100
        && Set(checklist.map(\.id)).count == checklist.count
        && checklist.allSatisfy { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.text.count <= 500 }
        && (completedAt.map { $0.timeIntervalSinceReferenceDate.isFinite } ?? true)
        && (recurrenceAnchor.map { $0.timeIntervalSinceReferenceDate.isFinite } ?? true)
    }
}

enum TaskPlanningPolicy {
    /// Apply editable fields while retaining committed lifecycle and timer state.
    /// Detail drafts also retain Today's order until their planned day changes.
    @MainActor static func editedPlanning(_ planning: TaskPlanning, for capture: Capture,
                                          preservingManualOrder: Bool = false) -> TaskPlanning {
        var value = normalizingRecurrence(planning, for: capture)
        value.assistanceOrigin = capture.taskPlanning?.assistanceOrigin
        value.completedAt = capture.taskPlanning?.completedAt
        value.previousOccurrenceID = capture.taskPlanning?.previousOccurrenceID
        value.nextOccurrenceID = capture.taskPlanning?.nextOccurrenceID
        value.focusSession = capture.taskPlanning?.focusSession
        if preservingManualOrder {
            value.order = value.plannedDay == capture.taskPlanning?.plannedDay ? capture.taskPlanning?.order : nil
        }
        return value
    }

    /// Build one future task without mutating its completed predecessor.
    @MainActor static func recurrenceSuccessor(for capture: Capture, at now: Date) -> Capture? {
        guard let previous = capture.taskPlanning, previous.recurrence != .none,
              previous.nextOccurrenceID == nil else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: capture.captureTimeZoneID) ?? .current
        let plannedDate = previous.plannedDay.flatMap { TaskPlanningPolicy.date(for: $0, calendar: calendar) }
        let currentAnchor = plannedDate
            ?? previous.deadline ?? capture.reminderAt ?? capture.capturedAt
        let anchor = previous.recurrenceAnchor ?? currentAnchor
        // A completed occurrence represents its entire planned day. An afternoon
        // cadence must not recreate that same day when the user finishes at noon.
        let occurrenceEnd = plannedDate.flatMap {
            calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0))?.addingTimeInterval(-0.001)
        } ?? currentAnchor
        guard let nextDate = previous.recurrence.nextDate(after: anchor, notBefore: max(now, occurrenceEnd), calendar: calendar) else { return nil }
        let dayOffset = calendar.dateComponents([.day], from: calendar.startOfDay(for: currentAnchor),
                                                to: calendar.startOfDay(for: nextDate)).day ?? 1
        func shifted(_ date: Date?) -> Date? { date.flatMap { calendar.date(byAdding: .day, value: dayOffset, to: $0) } }
        var next = previous
        next.plannedDay = CaptureCalendar.dayString(nextDate, timeZone: calendar.timeZone)
        next.deadline = shifted(previous.deadline)
        next.order = nil
        next.followUpTaskID = nil
        next.completedAt = nil
        next.focusSession = nil
        next.previousOccurrenceID = capture.id
        next.nextOccurrenceID = nil
        next.recurrenceAnchor = anchor
        next.checklist = previous.checklist.map { TaskChecklistItem(text: $0.text) }
        // The next occurrence reuses known content provenance, but is a new
        // manual task, never another automatic capture or a duplicated file.
        let receipt = CaptureReceiptContext(origin: .manual, automaticActionID: nil,
            sourceApplicationName: capture.sourceApplicationName,
            sourceApplicationBundleIdentifier: capture.sourceApplicationBundleIdentifier)
        let successor = Capture(capturedAt: now, timeZone: calendar.timeZone, kind: .task,
                                originalURL: capture.originalURL,
                                originalText: capture.originalText ?? capture.title, title: capture.title,
                                sourceFilePath: capture.sourceFilePath, sourceURL: capture.sourceURL,
                                receipt: receipt)
        successor.previewState = "ready"
        successor.comment = capture.comment
        successor.setCommentEntries(capture.commentThread)
        successor.projectName = capture.projectName
        successor.setTaskPlanning(next)
        let reminder = shifted(capture.reminderAt)
        successor.reminderAt = reminder.flatMap { $0 > now ? $0 : nil }
        successor.reminderTimeZoneID = successor.reminderAt == nil ? nil : capture.reminderTimeZoneID
        successor.reminderRevision = successor.reminderAt == nil ? 0 : 1
        successor.notificationState = successor.reminderAt == nil ? "none" : "pending"
        return successor
    }

    /// A changed cadence or workday starts a new anchor; other edits retain it.
    @MainActor static func normalizingRecurrence(_ planning: TaskPlanning, for capture: Capture) -> TaskPlanning {
        var value = planning
        if value.recurrence == .none { value.recurrenceAnchor = nil }
        else if capture.taskPlanning?.recurrence != value.recurrence
            || capture.taskPlanning?.plannedDay != value.plannedDay
            || capture.taskPlanning?.recurrenceAnchor == nil {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: capture.captureTimeZoneID) ?? .current
            value.recurrenceAnchor = value.plannedDay.flatMap { TaskPlanningPolicy.date(for: $0, calendar: calendar) }
                ?? value.deadline ?? capture.reminderAt ?? capture.capturedAt
        } else { value.recurrenceAnchor = capture.taskPlanning?.recurrenceAnchor }
        return value
    }

    static func isValidLocalTime(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard value.utf8.count == 5, parts.count == 2,
              parts.allSatisfy({ $0.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]) else { return false }
        return (0...23).contains(hour) && (0...59).contains(minute)
    }

    /// Planned time is a floating local label. DST gaps advance to the next valid
    /// local time and repeated hours select the first occurrence. No OS alarm is made.
    static func scheduledDate(day: String, time: String, calendar: Calendar = .current) -> Date? {
        guard isValidLocalTime(time), let date = date(for: day, calendar: calendar) else { return nil }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: date,
            matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }

    /// Strict parsing avoids accepting normalized invalid dates such as February 31.
    static func date(for day: String, calendar: Calendar = .current) -> Date? {
        let pieces = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.count == 10, pieces.count == 3, pieces[0].count == 4,
              pieces[1].count == 2, pieces[2].count == 2,
              let year = Int(pieces[0]), let month = Int(pieces[1]), let dayNumber = Int(pieces[2]),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(dayNumber) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: dayNumber, hour: 12)),
              CaptureCalendar.dayString(date, timeZone: calendar.timeZone) == day else { return nil }
        return date
    }

    static func isPlanned(_ capture: Capture, for day: String) -> Bool {
        capture.isTask && !capture.isCompleted && capture.deletedAt == nil
        && capture.parentTaskID == nil && capture.taskPlanning?.plannedDay == day
    }

    static func isOverdue(_ capture: Capture, at now: Date = Date()) -> Bool {
        capture.isTask && !capture.isCompleted && capture.deletedAt == nil
        && (capture.taskPlanning?.deadline.map { $0 < now } ?? false)
    }

    static func today(_ captures: [Capture], at now: Date = Date(), calendar: Calendar = .current) -> [Capture] {
        let day = CaptureCalendar.dayString(now, timeZone: calendar.timeZone)
        return sorted(captures.filter { isPlanned($0, for: day) })
    }

    static func inbox(_ captures: [Capture]) -> [Capture] {
        sorted(captures.filter { $0.isTask && !$0.isCompleted && $0.deletedAt == nil
            && $0.parentTaskID == nil && $0.taskPlanning?.plannedDay == nil })
    }

    static func sorted(_ captures: [Capture]) -> [Capture] {
        captures.sorted {
            let first = $0.taskPlanning ?? TaskPlanning()
            let second = $1.taskPlanning ?? TaskPlanning()
            if first.order != second.order { return (first.order ?? Int.max) < (second.order ?? Int.max) }
            if first.priority != second.priority { return first.priority.rank > second.priority.rank }
            if first.deadline != second.deadline { return (first.deadline ?? .distantFuture) < (second.deadline ?? .distantFuture) }
            if $0.capturedAt != $1.capturedAt { return $0.capturedAt > $1.capturedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}
