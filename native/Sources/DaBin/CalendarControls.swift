import SwiftUI

/// Month navigation and date states are shared by the timeline, project filters and editable dates.
struct CalendarMonthHeader: View {
    let month: Date
    let previousID: String
    let nextID: String
    var canAdvance = true
    let move: (Int) -> Void
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "calendar")
                .daBinSymbolInk(accent)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 30, height: 30)
                .background {
                    if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .orb).padding(2) }
                    else { RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.12)) }
                }
                .accessibilityHidden(true)
            Text(month.formatted(.dateTime.month(.wide).year()))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            HStack(spacing: 1) {
                arrow(-1, id: previousID)
                arrow(1, id: nextID).disabled(!canAdvance).opacity(canAdvance ? 1 : 0.42)
            }
            .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func arrow(_ offset: Int, id: String) -> some View {
        Button { move(offset) } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .daBinSymbolInk(Palette.foreground)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .orb).padding(3) }
        }
        .accessibilityLabel(offset < 0 ? "Previous month" : "Next month")
        .accessibilityIdentifier(id)
    }
}

struct CalendarWeekdayHeader: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    var spacing: CGFloat = 0
    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(TimelineCalendarLayout.weekdays().enumerated()), id: \.offset) { _, name in
                Text(name).font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(Palette.muted).frame(width: 36, height: 22)
            }
        }
        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
    }
}

struct CalendarDayLabel: View {
    let day: Date
    var selected = false
    var today = false
    var focused = false
    var hovered = false
    var activity = false
    var adjacentMonth = false
    var highlightsCell = true
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Text(day.formatted(.dateTime.day()))
            .font(.system(size: 13, weight: selected || today ? .bold : .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(adjacentMonth && !selected ? Palette.muted : Palette.foreground)
            .frame(width: 36, height: 36)
            .background {
                if workspaceStyle.usesRoundedSurfaces {
                    if highlightsCell && (selected || hovered) {
                        DaBinBubbleSurface(tint: accent, role: .orb).padding(2).opacity(selected ? 1 : 0.5)
                    }
                } else {
                    shape.fill(highlightsCell && selected ? accent.opacity(0.23)
                        : highlightsCell && hovered ? accent.opacity(0.10) : Color.clear)
                }
            }
            .overlay {
                let border = focused ? accent : today ? accent.opacity(0.65) : Color.clear
                if workspaceStyle.usesRoundedSurfaces {
                    Circle().strokeBorder(border, lineWidth: focused ? 2 : 1).padding(1)
                } else {
                    shape.strokeBorder(border, lineWidth: focused ? 2 : 1)
                }
            }
            .overlay(alignment: .bottom) {
                if activity { Circle().fill(accent).frame(width: 4, height: 4).padding(.bottom, 3) }
            }
            .contentShape(shape)
    }
}

/// The date opens the workspace calendar. Optional time entry edits the same local instant.
struct DaBinDateField: View {
    let title: String
    @Binding var selection: Date
    let id: String
    var includesTime = false
    var hidesLabel = false
    var floatsInBoard = true
    @State private var presented = false
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent

    var body: some View {
        HStack(spacing: 6) {
            if !hidesLabel { Text(title).foregroundStyle(Palette.muted) }
            Button { presented.toggle() } label: {
                Label {
                    Text(selection, format: .dateTime.year().month(.abbreviated).day())
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "calendar")
                        .daBinSymbolInk(accent)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(accent)
            .background {
                if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control) }
                else { RoundedRectangle(cornerRadius: 7).fill(accent.opacity(0.09)) }
            }
            .accessibilityLabel("Choose date for \(title)")
            .accessibilityValue(Text(selection, format: .dateTime.year().month(.wide).day()))
            .accessibilityIdentifier(id)
            .daBinPopover(isPresented: $presented, arrowEdge: .bottom, floatingChoices: floatsInBoard) {
                WorkspaceCalendarPicker(date: selection, fieldTitle: title, isPresented: { presented }) { day in
                    selection = Self.replacingDay(in: selection, with: day)
                } dismiss: { presented = false }
                .environment(\.daBinAccent, accent)
            }
            if includesTime {
                DatePicker("Time", selection: $selection, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.field).controlSize(.small).labelsHidden()
                    .accessibilityLabel("\(title) time").accessibilityIdentifier(id + "-time")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    static func replacingDay(in date: Date, with day: Date, calendar: Calendar = .current) -> Date {
        if calendar.isDate(date, inSameDayAs: day) { return date }
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        return calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                             second: time.second ?? 0, of: day) ?? calendar.startOfDay(for: day)
    }
}
