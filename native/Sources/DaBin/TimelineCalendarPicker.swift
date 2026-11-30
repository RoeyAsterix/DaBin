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
    private var activityDays: Set<String> {
        // One scan supplies the activity markers for every date in the month.
        Set(state.capturesInSelectedProject(state.activeCaptions).lazy.filter(state.timelineAIWorkFilter.matches).map(\.captureDay))
    }

    var body: some View {
        let daysWithActivity = activityDays
        let visibleCount = selection.filter { daysWithActivity.contains(CaptureCalendar.dayString($0)) }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(weekly ? "Choose your days" : "Jump to a day")
                    .font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if weekly {
                    Text("\(selection.count) / 7").monospacedDigit().font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(accent.opacity(0.12), in: Capsule())
                        .accessibilityLabel("\(selection.count) of 7 days selected")
                        .accessibilityIdentifier("calendar-selection-count")
                }
            }
            if weekly {
                Text("Pick up to 7 days. Dates with saved captures appear side by side.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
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
                        month = TimelineCalendarLayout.monthStart(today)
                        useCurrentWeek = true
                    } else { state.selectWeeklyDay(today); dismiss() }
                }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
                    .frame(minHeight: 28).accessibilityIdentifier("calendar-today")
            }
            if weekly {
                if workspaceStyle == .classic { Rectangle().fill(Palette.line).frame(height: 1) }
                Text(selectionHint(daysWithActivity: visibleCount))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 28, alignment: .leading)
                HStack(spacing: 8) {
                    Button("Clear") { selection.removeAll(); useCurrentWeek = false }
                        .buttonStyle(.plain).foregroundStyle(Palette.muted).frame(minHeight: 32)
                        .disabled(selection.isEmpty).accessibilityIdentifier("calendar-clear")
                    Spacer(minLength: 4)
                    Button("Cancel", action: dismiss).buttonStyle(.plain).frame(minHeight: 32)
                        .accessibilityIdentifier("calendar-cancel")
                    Button {
                        if useCurrentWeek { state.showCurrentWeek(); dismiss() }
                        else if state.setWeeklyDays(Array(selection)) { dismiss() }
                    } label: {
                        Text(selection.count == 1 ? "Show day" : "Show \(selection.count) days")
                            .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 32)
                            .background {
                                if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control) }
                                else {
                                    RoundedRectangle(cornerRadius: 8).fill(accent.opacity(selection.isEmpty ? 0.05 : 0.18))
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.35), lineWidth: 1))
                                }
                            }
                    }.buttonStyle(.plain).foregroundStyle(accent).disabled(selection.isEmpty)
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

    private func dayButton(_ day: Date, active: Bool) -> some View {
        let selected = selection.contains(day)
        let future = day > today
        let full = weekly && selection.count >= 7 && !selected
        return Button {
            if weekly {
                useCurrentWeek = false
                if selected { selection.remove(day) }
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
            .accessibilityHint(full ? "Seven days selected. Deselect a day to add another." : weekly ? "Toggle this day" : "Open this day")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("calendar-day-\(CaptureCalendar.dayString(day))")
    }

    private func moveFocus(_ direction: MoveCommandDirection) {
        let delta: Int
        switch direction { case .left: delta = -1; case .right: delta = 1; case .up: delta = -7; case .down: delta = 7; default: return }
        let start = focusedDay ?? selection.sorted().last ?? min(month, today)
        let next: Date
        if weekly && selection.count >= 7 {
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
