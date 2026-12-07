import SwiftUI

/// Days and weeks apply immediately. A Between range remains a local draft
/// until both boundaries are chosen and Apply is pressed.
@MainActor
struct WorkspaceCalendarPicker: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let selection: ProjectDateSelection?
    let dateFilter: WorkspaceDateFilter
    let activityDays: Set<String>
    let onSelect: (ProjectDateSelection) -> Void
    let onClear: (() -> Void)?
    let onPreset: ((WorkspaceDateFilter) -> Void)?
    let fieldTitle: String?
    private let fieldIsPresented: (() -> Bool)?
    let dismiss: () -> Void
    @Environment(\.daBinAccent) private var accent
    @State private var month: Date
    @State private var mode: ProjectDateSelection.Mode
    @State private var hoveredDay: Date?
    @State private var keyboardDay: Date?
    @State private var rangeStart: Date?
    @State private var rangeEnd: Date?
    @State private var choosingRangeEnd = false
    @FocusState private var focusedDay: Date?

    init(selection: ProjectDateSelection?, dateFilter: WorkspaceDateFilter,
         activityDays: Set<String>, onSelect: @escaping (ProjectDateSelection) -> Void,
         onClear: @escaping () -> Void, onPreset: ((WorkspaceDateFilter) -> Void)? = nil,
         dismiss: @escaping () -> Void) {
        self.fieldTitle = nil
        fieldIsPresented = nil
        self.selection = selection
        self.dateFilter = dateFilter
        self.activityDays = activityDays
        self.onSelect = onSelect
        self.onClear = onClear
        self.onPreset = onPreset
        self.dismiss = dismiss
        _month = State(initialValue: TimelineCalendarLayout.monthStart(selection?.date() ?? Date()))
        _mode = State(initialValue: selection?.mode ?? (dateFilter == .lastSevenDays ? .week : .day))
        _rangeStart = State(initialValue: selection?.mode == .range ? selection?.date() : nil)
        _rangeEnd = State(initialValue: selection?.mode == .range
            ? selection.flatMap { ProjectDateSelection.date(for: $0.endDay) } : nil)
    }

    init(date: Date, fieldTitle: String, isPresented: @escaping () -> Bool,
         onSelectDay: @escaping (Date) -> Void, dismiss: @escaping () -> Void) {
        self.fieldTitle = fieldTitle
        fieldIsPresented = isPresented
        selection = ProjectDateSelection(date: date, mode: .day)
        dateFilter = .anytime
        activityDays = []
        onClear = nil
        onPreset = nil
        onSelect = { if let day = $0.date() { onSelectDay(day) } }
        self.dismiss = dismiss
        _month = State(initialValue: TimelineCalendarLayout.monthStart(date))
        _mode = State(initialValue: .day)
    }

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var activeSelection: ProjectDateSelection? {
        if mode == .range, let rangeStart {
            return ProjectDateSelection(start: rangeStart, end: rangeEnd ?? rangeStart, calendar: calendar)
        }
        if let selection { return selection.mode == mode ? selection : nil }
        return dateFilter == .today && mode == .day ? ProjectDateSelection(date: today, mode: .day) : nil
    }
    private var cells: [Date] {
        let start = TimelineCalendarLayout.monthStart(month, calendar: calendar)
        guard let range = calendar.range(of: .day, in: .month, for: start) else { return [] }
        let leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let count = ((leading + range.count + 6) / 7) * 7
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0 - leading, to: start) }
    }
    private var weeks: [[Date]] {
        let days = cells
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }

    var body: some View {
        VStack(spacing: 12) {
            if let fieldTitle {
                HStack {
                    Text(fieldTitle).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 4)
                    Button(action: dismiss) {
                        Image(systemName: "xmark").daBinSymbolInk(Palette.muted)
                    }.buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                        .accessibilityLabel("Close calendar").accessibilityIdentifier("field-calendar-close")
                }
            } else {
                HStack(spacing: 3) {
                    modeButton(.day, title: "Day")
                    modeButton(.week, title: "Week")
                    modeButton(.range, title: "Between")
                }
                .padding(3)
                .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Choose a day, week or date range")
            }
            if mode == .range { rangeSummary }
            if let onPreset {
                HStack(spacing: 4) {
                    ForEach([WorkspaceDateFilter.today, .lastSevenDays, .lastThirtyDays]) { preset in
                        Button(preset.title) { onPreset(preset); dismiss() }
                            .buttonStyle(DaBinActionButtonStyle(selected: selection == nil && dateFilter == preset,
                                                               compact: true, toolbar: true))
                            .lineLimit(1).minimumScaleFactor(0.85)
                            .accessibilityIdentifier("project-date-preset-" + preset.rawValue)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            CalendarMonthHeader(month: month, previousID: "project-calendar-prev", nextID: "project-calendar-next") { offset in
                guard let next = calendar.date(byAdding: .month, value: offset, to: month) else { return }
                month = TimelineCalendarLayout.monthStart(next, calendar: calendar)
                hoveredDay = nil
                setCalendarFocus(month)
            }
            VStack(spacing: 4) {
                CalendarWeekdayHeader()
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    weekRow(week)
                }
            }
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack(spacing: 12) {
                if let onClear {
                    shortcut("Any date", id: "project-date-any", active: selection == nil && dateFilter == .anytime) {
                        onClear()
                        dismiss()
                    }
                }
                Spacer(minLength: 0)
                if mode != .range && onPreset == nil { shortcut("Today", id: "project-date-today") { choose(today, mode: .day) } }
                if fieldTitle == nil && mode != .range && onPreset == nil {
                    shortcut("This week", id: "project-date-this-week") { choose(today, mode: .week) }
                }
                if mode == .range {
                    Button("Cancel", action: dismiss)
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                        .accessibilityIdentifier("project-date-cancel")
                    Button("Apply") {
                        guard let rangeStart, let rangeEnd else { return }
                        onSelect(ProjectDateSelection(start: rangeStart, end: rangeEnd, calendar: calendar))
                        dismiss()
                    }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        .disabled(rangeStart == nil || rangeEnd == nil)
                        .accessibilityIdentifier("project-date-apply")
                }
            }
        }
        .padding(16).frame(width: 288)
        .background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
            else { Palette.surface }
        }.foregroundStyle(Palette.foreground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(fieldTitle ?? "Project date picker")
        .accessibilityIdentifier(fieldTitle == nil ? "project-date-picker" : "field-date-picker")
        .background {
            if let fieldIsPresented {
                DateFieldCalendarKeyboard(isPresented: fieldIsPresented, handle: handleCalendarKey)
                    .frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .onMoveCommand(perform: moveFocus)
        .onExitCommand(perform: dismiss)
        .onAppear { setCalendarFocus(calendar.startOfDay(for: selection?.date() ?? today)) }
    }

    private func modeButton(_ value: ProjectDateSelection.Mode, title: String) -> some View {
        let selected = mode == value
        return Button {
            mode = value
            hoveredDay = nil
        } label: {
            Text(title).font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 30)
                .foregroundStyle(selected ? accent : Palette.muted)
                .background {
                    if selected && workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control) }
                    else { RoundedRectangle(cornerRadius: 8).fill(selected ? Palette.surface : Color.clear) }
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected && workspaceStyle == .classic ? Palette.line : Color.clear, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain).accessibilityLabel(value == .range ? "Choose a date range" : "Choose a \(title.lowercased())")
        .accessibilityHint(value == .range ? "Choose an inclusive start and end date" : value == .day ? "Select one calendar day" : "Select a complete calendar week")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("project-date-mode-\(value.rawValue)")
    }

    private func weekRow(_ week: [Date]) -> some View {
        let selected = mode == .week && week.contains { activeSelection?.includes(day: dayKey($0)) == true }
        let preview = mode == .week && week.contains { $0 == hoveredDay || $0 == focusedDay }
        return HStack(spacing: 0) {
            ForEach(week, id: \.self) { day in dayButton(day) }
        }
        .background(selected ? accent.opacity(0.18) : preview ? accent.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8))
    }

    private func dayButton(_ day: Date) -> some View {
        let selected = activeSelection?.includes(day: dayKey(day)) == true
        let inMonth = calendar.isDate(day, equalTo: month, toGranularity: .month)
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let active = activityDays.contains(dayKey(day))
        return Button { choose(day, mode: mode) } label: {
            CalendarDayLabel(day: day, selected: selected, today: isToday, focused: (focusedDay ?? keyboardDay) == day,
                             hovered: hoveredDay == day, activity: active, adjacentMonth: !inMonth,
                             highlightsCell: mode != .week)
        }
        .buttonStyle(.plain).focused($focusedDay, equals: day)
        .onHover { if $0 { hoveredDay = day } else if hoveredDay == day { hoveredDay = nil } }
        .accessibilityLabel(mode != .week ? day.formatted(date: .complete, time: .omitted)
                            : "\(day.formatted(date: .complete, time: .omitted)), \(ProjectDateSelection(date: day, mode: .week).accessibilityLabel)")
        .accessibilityValue([selected ? "Selected" : "", isToday ? "Today" : "", active ? "Has saved items" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint(fieldTitle != nil ? "Set this date" : mode == .range
            ? (choosingRangeEnd ? "Choose the end of the date range" : "Choose the start of the date range")
            : mode == .day ? "Show project items saved on this day" : "Show project items saved during this week")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("project-calendar-day-\(dayKey(day))")
    }

    private func shortcut(_ title: String, id: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: active ? .semibold : .medium))
                .frame(minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(accent)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    private func choose(_ day: Date, mode: ProjectDateSelection.Mode) {
        if mode == .range {
            let day = calendar.startOfDay(for: day)
            if choosingRangeEnd, let start = rangeStart {
                rangeStart = min(start, day)
                rangeEnd = max(start, day)
                choosingRangeEnd = false
            } else {
                rangeStart = day
                rangeEnd = nil
                choosingRangeEnd = true
            }
            return
        }
        onSelect(ProjectDateSelection(date: day, mode: mode, calendar: calendar))
        dismiss()
    }

    private var rangeSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                rangeEndpoint("From", date: rangeStart, selected: !choosingRangeEnd,
                              id: "project-date-range-start") { choosingRangeEnd = false }
                rangeEndpoint("Through", date: rangeEnd, selected: choosingRangeEnd,
                              id: "project-date-range-end") { choosingRangeEnd = rangeStart != nil }
            }
            Text(rangeStart == nil ? "Choose the first date, then the last date."
                : rangeEnd == nil ? "Choose the last date. You can change months."
                : "Both dates are included. Apply to filter your items.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-date-range-draft")
    }

    private func rangeEndpoint(_ title: String, date: Date?, selected: Bool, id: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted)
                Text(date.map { $0.formatted(.dateTime.month(.abbreviated).day().year()) } ?? "Choose date")
                    .font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(DaBinActionButtonStyle(selected: selected, compact: true))
            .accessibilityLabel(title + " date")
            .accessibilityValue(date?.formatted(date: .complete, time: .omitted) ?? "Not selected")
            .accessibilityIdentifier(id)
    }

    private func dayKey(_ day: Date) -> String {
        CaptureCalendar.dayString(day, timeZone: calendar.timeZone)
    }

    private func setCalendarFocus(_ day: Date) {
        if fieldTitle != nil { keyboardDay = day }
        focusedDay = day
    }

    private func handleCalendarKey(_ key: UInt16) -> Bool {
        if key == 53 { dismiss(); return true }
        guard let day = focusedDay ?? keyboardDay else { return false }
        switch key {
        case 123: moveFocus(.left)
        case 124: moveFocus(.right)
        case 125: moveFocus(.down)
        case 126: moveFocus(.up)
        case 36, 49, 76: choose(day, mode: .day)
        default: return false
        }
        return true
    }

    private func moveFocus(_ direction: MoveCommandDirection) {
        let delta: Int
        switch direction {
        case .left: delta = -1
        case .right: delta = 1
        case .up: delta = -7
        case .down: delta = 7
        default: return
        }
        let start = calendar.startOfDay(for: focusedDay ?? keyboardDay ?? selection?.date() ?? month)
        guard let next = calendar.date(byAdding: .day, value: delta, to: start) else { return }
        month = TimelineCalendarLayout.monthStart(next, calendar: calendar)
        setCalendarFocus(next)
    }
}

/// A graphical popover can stay non-key when its date button is pressed.
/// Route only this calendar's commands from its owning Mac window.
private struct DateFieldCalendarKeyboard: NSViewRepresentable {
    let isPresented: () -> Bool
    let handle: (UInt16) -> Bool

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) {
        view.isPresented = isPresented
        view.handle = handle
    }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stopMonitoring() }

    final class KeyView: NSView {
        var isPresented: (() -> Bool)?
        var handle: ((UInt16) -> Bool)?
        private var monitor: Any?
        private var navigatingDays = true

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            navigatingDays = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, isPresented?() == true, let panel = window, panel.isVisible, !isHiddenOrHasHiddenAncestor,
                      let key = NSApp.keyWindow, event.window === key,
                      key.attachedSheet == nil, NSApp.modalWindow == nil,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
                if let editor = key.firstResponder as? NSTextView, editor.hasMarkedText() || event.keyCode != 53 { return event }
                var owner: NSWindow? = panel
                while let candidate = owner {
                    if candidate === key {
                        // Tab and Shift-Tab resume normal focus navigation. The
                        // newly focused control owns its own Space and Return.
                        if event.keyCode == 48 { navigatingDays = false; return event }
                        guard (navigatingDays || event.keyCode == 53), !event.modifierFlags.contains(.shift) else { return event }
                        return handle?(event.keyCode) == true ? nil : event
                    }
                    owner = candidate.parent
                }
                return event
            }
        }
    }
}
