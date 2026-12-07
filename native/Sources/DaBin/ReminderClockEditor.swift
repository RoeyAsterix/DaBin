import SwiftUI

/// Both editors resolve countdowns only when their draft is saved.
@MainActor
struct ReminderClockEditor: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var enabled: Bool
    @Binding var mode: ReminderScheduleMode
    @Binding var date: Date
    @Binding var hours: Int
    @Binding var minutes: Int

    private var controlFont: CGFloat { zoom.fontSize(13, minimum: 12, maximum: 15) }
    private var summary: String {
        if mode == .date { return date.formatted(date: .abbreviated, time: .shortened) }
        return hours == 0 ? "In \(minutes) minutes" : "In \(hours)h \(minutes)m"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if enabled {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        reminderLabel
                        Spacer(minLength: 4)
                        modeChoices
                        reminderToggle
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) { reminderLabel; Spacer(minLength: 4); reminderToggle }
                        modeChoices
                    }
                }
            } else {
                HStack(spacing: 4) { reminderLabel; Spacer(minLength: 4); reminderToggle }
            }
            BuddyActionFlow(spacing: 6) {
                preset("15 min", identifier: "reminder-preset-15") { chooseCountdown(hours: 0, minutes: 15) }
                preset("1 hour", identifier: "reminder-preset-60") { chooseCountdown(hours: 1, minutes: 0) }
                preset("Tomorrow", identifier: "reminder-preset-tomorrow", action: chooseTomorrow)
            }
            if enabled {
                if mode == .countdown {
                    HStack(alignment: .top, spacing: 8) {
                        durationField("Hours", value: $hours, identifier: "reminder-countdown-hours")
                        durationField("Minutes", value: $minutes, identifier: "reminder-countdown-minutes")
                    }
                } else {
                    // Date and time can wrap independently in a narrow task pane.
                    BuddyActionFlow(spacing: 6) {
                        DaBinDateField(title: "Reminder date", selection: $date,
                                       id: "reminder-date-time", hidesLabel: true)
                        DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.field).labelsHidden().controlSize(.regular)
                            .fixedSize().frame(minHeight: 32)
                            .accessibilityLabel("Reminder time")
                            .accessibilityIdentifier("reminder-time")
                    }
                }
                Text(mode == .countdown ? "Countdown starts when saved." : TimeZone.current.identifier)
                    .font(.system(size: zoom.fontSize(11, minimum: 11, maximum: 13))).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Reminder")
            .accessibilityValue(enabled ? summary : "Off")
            .accessibilityIdentifier("reminder-editor")
    }

    private var reminderLabel: some View {
        Button { enabled.toggle() } label: {
            Label("Reminder", systemImage: "clock")
                .font(.system(size: controlFont, weight: .medium))
                .frame(minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(enabled ? accent : Palette.muted)
            .accessibilityLabel("Reminder")
            .accessibilityValue(enabled ? "On" : "Off")
            .accessibilityHint("Turn the reminder on or off")
            .accessibilityIdentifier("reminder-label-toggle")
    }

    private var reminderToggle: some View {
        Toggle("Reminder", isOn: $enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            .frame(minHeight: 32)
            .accessibilityLabel("Reminder")
            .accessibilityIdentifier("reminder-enabled")
    }

    private var modeChoices: some View {
        HStack(spacing: 3) {
            modeButton(.countdown, title: "Countdown")
            modeButton(.date, title: "Date")
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line.opacity(0.5)).frame(height: 0.5) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: mode)
    }

    private func preset(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title) }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .accessibilityLabel(title == "Tomorrow" ? "Remind me tomorrow at 9 AM" : "Remind me in \(title)")
            .accessibilityIdentifier(identifier)
    }

    private func chooseCountdown(hours: Int, minutes: Int) {
        self.hours = hours; self.minutes = minutes
        mode = .countdown; enabled = true
    }

    private func chooseTomorrow() {
        let calendar = Calendar.current
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())),
              let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) else { return }
        date = morning; mode = .date; enabled = true
    }

    private func modeButton(_ target: ReminderScheduleMode, title: String) -> some View {
        let selected = mode == target
        return Button { mode = target } label: {
            Text(title)
                .font(.system(size: controlFont, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .padding(.horizontal, 8).frame(minHeight: 28)
                .foregroundStyle(selected ? accent : Palette.muted)
                .background(selected ? accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(accent).frame(height: 2).padding(.horizontal, 8) }
                }
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .accessibilityAddTraits(mode == target ? .isSelected : [])
            .accessibilityIdentifier("reminder-mode-\(target == .date ? "date" : "countdown")")
    }

    private func durationField(_ title: String, value: Binding<Int>, identifier: String) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: controlFont)).foregroundStyle(Palette.muted)
            TextField(title, value: value, format: .number.grouping(.never))
                .font(.system(size: zoom.fontSize(16, maximum: 18), design: .rounded)).monospacedDigit()
                .textFieldStyle(ReminderNumberFieldStyle(bubble: workspaceStyle.usesRoundedSurfaces, accent: accent))
                .multilineTextAlignment(.center).frame(width: 56, height: 32)
                .accessibilityLabel("Countdown \(title.lowercased())")
                .accessibilityIdentifier(identifier)
        }
    }
}

private struct ReminderNumberFieldStyle: TextFieldStyle {
    let bubble: Bool
    let accent: Color

    @ViewBuilder func _body(configuration: TextField<Self._Label>) -> some View {
        if bubble {
            configuration.textFieldStyle(.plain).padding(.horizontal, 5).frame(minHeight: 28)
                .background { DaBinBubbleSurface(tint: accent, role: .control) }
        } else {
            configuration.textFieldStyle(.roundedBorder)
        }
    }
}
