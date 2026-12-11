import SwiftUI

/// Calendar arithmetic stays in local civil days, including across DST and
/// locale-specific week starts. Only occupied weeks take vertical space.
enum TimelineCalendarLayout {
    static func monthStart(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    static func cells(in month: Date, calendar: Calendar = .current) -> [Date?] {
        let start = monthStart(month, calendar: calendar)
        guard let range = calendar.range(of: .day, in: .month, for: start) else { return [] }
        let leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let dates = range.compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: start) }
            .map { calendar.startOfDay(for: $0) }
        let cellCount = ((leading + dates.count + 6) / 7) * 7
        return Array(repeating: nil, count: leading) + dates.map(Optional.some)
            + Array(repeating: nil, count: cellCount - leading - dates.count)
    }

    static func weekdays(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return (0..<7).map { symbols[(calendar.firstWeekday - 1 + $0) % 7] }
    }
}

/// Weekly edits are staged until Apply. Dismissing the popover leaves the
/// current calendar and window untouched; a daily selection opens immediately.
@MainActor
struct TimelineCalendarPicker: View {
    @ObservedObject var state: AppState
    let weekly: Bool
    let dismiss: () -> Void
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @State private var month: Date
    @State private var selection: Set<Date>
    @State private var useCurrentWeek = false
    @State private var choosingRange = false
    @State private var rangeStart: Date?
    @State private var rangeEnd: Date?
    @State private var hoveredDay: Date?
    @FocusState private var focusedDay: Date?

    init(state: AppState, weekly: Bool, dismiss: @escaping () -> Void) {
        self.state = state
        self.weekly = weekly
        self.dismiss = dismiss
        let days = weekly ? state.weeklyDays : [state.selectedDay]
        _selection = State(initialValue: Set(days.map { Calendar.current.startOfDay(for: $0) }))
        _month = State(initialValue: TimelineCalendarLayout.monthStart(days.last ?? Date()))
    }

    private var today: Date { Calendar.current.startOfDay(for: Date()) }
    private var range: ProjectDateSelection? {
        guard let rangeStart else { return nil }
        return ProjectDateSelection(start: rangeStart, end: rangeEnd ?? rangeStart)
    }
    private var rangeDayCount: Int? {
        guard let rangeStart, let rangeEnd else { return nil }
        return (Calendar.current.dateComponents([.day], from: min(rangeStart, rangeEnd), to: max(rangeStart, rangeEnd)).day ?? 0) + 1
    }
    /// The weekly board stays bounded even when users choose distant months.
    private var rangeDays: [Date] {
        guard let rangeStart, let rangeEnd, let count = rangeDayCount, (1...7).contains(count) else { return [] }
        let first = min(rangeStart, rangeEnd)
        return (0..<count).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: first) }
    }
    private var appliedDays: [Date] { choosingRange ? rangeDays : selection.sorted() }
    private var draftCount: Int { choosingRange ? rangeDayCount ?? (rangeStart == nil ? 0 : 1) : selection.count }
    private var activityDays: Set<String> {
        // One scan supplies the activity markers for every date in the month.
        Set(state.capturesInSelectedProject(state.activeCaptions).lazy.filter(state.timelineAIWorkFilter.matches).map(\.captureDay))
    }

    var body: some View {
        let daysWithActivity = activityDays
        let visibleCount = appliedDays.filter { daysWithActivity.contains(CaptureCalendar.dayString($0)) }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(weekly ? "Choose your days" : "Jump to a day")
                    .font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if weekly {
                    Text("\(draftCount) / 7").monospacedDigit().font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(accent.opacity(0.12), in: Capsule())
                        .accessibilityLabel("\(draftCount) of 7 days selected")
                        .accessibilityIdentifier("calendar-selection-count")
                }
            }
            if weekly {
                HStack(spacing: 6) {
                    selectionMode("Days", range: false)
                    selectionMode("Between", range: true)
                }
                Text(choosingRange ? "Choose the first and last date. Week view shows up to 7 days."
                     : "Pick up to 7 days. Dates with saved captures appear side by side.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendar-selection-guidance")
            }
            CalendarMonthHeader(month: month, previousID: "calendar-previous-month",
                                nextID: "calendar-next-month", canAdvance: month < TimelineCalendarLayout.monthStart(today)) { offset in
                if let next = Calendar.current.date(byAdding: .month, value: offset, to: month) { month = next }
            }
            VStack(spacing: 4) {
                CalendarWeekdayHeader(spacing: 4)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: 7), spacing: 4) {
                    ForEach(Array(TimelineCalendarLayout.cells(in: month).enumerated()), id: \.offset) { _, day in
                        if let day { dayButton(day, active: daysWithActivity.contains(CaptureCalendar.dayString(day))) }
                        else { Color.clear.frame(width: 36, height: 36).accessibilityHidden(true) }
                    }
                }
                .onMoveCommand { direction in moveFocus(direction) }
            }
            HStack(spacing: 5) {
                Circle().fill(accent).frame(width: 4, height: 4).accessibilityHidden(true)
                Text("Saved activity").font(.system(size: 11)).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                Button(weekly ? "Last 7 days" : "Today") {
                    if weekly {
                        selection = Set(WeeklyDateSelection.trailingWeek(ending: today))
                        choosingRange = false
                        rangeStart = nil; rangeEnd = nil
                        month = TimelineCalendarLayout.monthStart(today)
                        useCurrentWeek = true
                    } else { state.selectWeeklyDay(today); dismiss() }
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("calendar-today")
            }
            if weekly {
                if workspaceStyle == .classic { Rectangle().fill(Palette.line).frame(height: 1) }
                Text(choosingRange ? rangeHint : selectionHint(daysWithActivity: visibleCount))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 28, alignment: .leading)
                HStack(spacing: 8) {
                    Button("Clear") {
                        if choosingRange { rangeStart = nil; rangeEnd = nil }
                        else { selection.removeAll() }
                        useCurrentWeek = false
                    }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                        .disabled(draftCount == 0).accessibilityIdentifier("calendar-clear")
                    Spacer(minLength: 4)
                    Button("Cancel", action: dismiss).buttonStyle(DaBinActionButtonStyle(compact: true))
                        .accessibilityIdentifier("calendar-cancel")
                    Button {
                        if useCurrentWeek { state.showCurrentWeek(); dismiss() }
                        else if !appliedDays.isEmpty, state.setWeeklyDays(appliedDays) { dismiss() }
                    } label: {
                        Text(appliedDays.isEmpty ? "Apply" : appliedDays.count == 1 ? "Show day" : "Show \(appliedDays.count) days")
                    }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        .disabled(appliedDays.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("calendar-apply")
                }.font(.system(size: 12))
            }
        }
        .padding(16).frame(width: 308).background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
            else { Palette.surface }
        }.foregroundStyle(Palette.foreground)
        .accessibilityElement(children: .contain).accessibilityLabel(weekly ? "Choose up to seven days" : "Choose date")
        .accessibilityIdentifier("timeline-calendar")
        .onExitCommand(perform: dismiss)
    }

    private func selectionHint(daysWithActivity: Int) -> String {
        if selection.count == 7 { return "7 days selected. Uncheck a day to choose another." }
        if selection.isEmpty { return "Choose up to seven dates." }
        if workspaceStyle.usesRoundedSurfaces {
            return "\(selection.count) \(selection.count == 1 ? "day" : "days") selected · \(daysWithActivity) with saved captures"
        }
        return "\(daysWithActivity) \(daysWithActivity == 1 ? "day has" : "days have") activity · empty days stay hidden"
    }

    private var rangeHint: String {
        guard let rangeStart else { return "Choose the first date, then the last. Week view shows up to 7 days." }
        guard let rangeEnd else { return "From \(rangeStart.formatted(date: .abbreviated, time: .omitted)). Choose the last date." }
        if let count = rangeDayCount, count > 7 {
            return "This range has \(count) days. Choose up to 7 for Week view; use Search or Projects for longer ranges."
        }
        return "\(min(rangeStart, rangeEnd).formatted(date: .abbreviated, time: .omitted)) through \(max(rangeStart, rangeEnd).formatted(date: .abbreviated, time: .omitted)). Both dates are included."
    }

    private func selectionMode(_ title: String, range: Bool) -> some View {
        Button {
            choosingRange = range
            useCurrentWeek = false
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }.buttonStyle(DaBinActionButtonStyle(selected: choosingRange == range, compact: true))
            .accessibilityAddTraits(choosingRange == range ? .isSelected : [])
            .accessibilityIdentifier(range ? "calendar-mode-range" : "calendar-mode-days")
    }

    private func dayButton(_ day: Date, active: Bool) -> some View {
        let selected = choosingRange ? range?.includes(day: CaptureCalendar.dayString(day)) == true : selection.contains(day)
        let future = day > today
        let full = weekly && !choosingRange && selection.count >= 7 && !selected
        return Button {
            if weekly {
                useCurrentWeek = false
                if choosingRange {
                    if rangeStart == nil || rangeEnd != nil { rangeStart = day; rangeEnd = nil }
                    else { rangeEnd = day }
                } else if selected { selection.remove(day) }
                else if selection.count < 7 { selection.insert(day) }
            } else { state.selectWeeklyDay(day); dismiss() }
        } label: {
            CalendarDayLabel(day: day, selected: selected, today: day == today, focused: focusedDay == day,
                             hovered: hoveredDay == day, activity: active)
                .opacity(future ? 0.45 : full ? 0.65 : 1)
        }.buttonStyle(.plain).disabled(future || full).focused($focusedDay, equals: day)
            .onHover { if $0 { hoveredDay = day } else if hoveredDay == day { hoveredDay = nil } }
            .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            .accessibilityValue(selected ? "Selected" : active ? "Has saved activity" : "No saved activity")
            .accessibilityHint(full ? "Seven days selected. Deselect a day to add another." : weekly
                ? choosingRange ? (rangeStart == nil || rangeEnd != nil ? "Choose the first date" : "Choose the last date") : "Toggle this day" : "Open this day")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("calendar-day-\(CaptureCalendar.dayString(day))")
    }

    private func moveFocus(_ direction: MoveCommandDirection) {
        let delta: Int
        switch direction { case .left: delta = -1; case .right: delta = 1; case .up: delta = -7; case .down: delta = 7; default: return }
        let start = focusedDay ?? (choosingRange ? rangeEnd ?? rangeStart : nil) ?? selection.sorted().last ?? min(month, today)
        let next: Date
        if weekly && !choosingRange && selection.count >= 7 {
            // Skip disabled dates instead of trapping keyboard focus at gaps.
            let candidates = selection.sorted()
            guard let selected = delta < 0 ? candidates.last(where: { $0 < start }) : candidates.first(where: { $0 > start }) else { return }
            next = selected
        } else {
            let calendar = Calendar.current
            guard let date = calendar.date(byAdding: .day, value: delta, to: start) else { return }
            next = calendar.startOfDay(for: date)
            guard next <= today else { return }
        }
        month = TimelineCalendarLayout.monthStart(next)
        focusedDay = next
    }
}
