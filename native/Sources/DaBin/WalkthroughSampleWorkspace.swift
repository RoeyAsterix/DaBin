import SwiftUI

/// The walkthrough can change days, projects and task scopes without driving
/// the user's selectors, card actions, scroll restoration or attachment store.
@MainActor
struct WalkthroughSampleWorkspace: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var selectedSampleDay: String?
    let step: DaBinTutorialStep
    let beat: WalkthroughBeat
    private let example: WalkthroughExample
    @Environment(\.daBinAccent) private var accent

    init(step: DaBinTutorialStep, beat: WalkthroughBeat) {
        self.step = step
        self.beat = beat
        example = WalkthroughExample(step: step, beat: beat)
    }

    var body: some View {
        Group {
            switch step {
            case .day: day(showTuesday: beat != .before)
            case .week: week
            case .today, .voice: tasks
            case .createProject, .projects: projects
            default: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("walkthrough-workspace-" + step.rawValue)
    }

    private func day(showTuesday: Bool) -> some View {
        let snapshot = example.week
        let monday = snapshot.days.first?.id
        let selectedDay = showTuesday ? example.screenshot.captureDay : monday
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let day = snapshot.days.first(where: { $0.id == selectedDay }) {
                    ForEach(day.captures) { capture in
                        receipt(capture).daBinTutorialAnchor(.demonstrationDestination, when: capture.id == example.screenshot.id)
                    }
                }
            }.padding(14).frame(maxWidth: 680)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var week: some View {
        let snapshot = example.week
        let days = workspaceStyle.usesRoundedSurfaces ? snapshot.days : snapshot.visibleDays
        return GeometryReader { geometry in
            let layout = WeeklyBoardLayout(viewportWidth: geometry.size.width, dayCount: days.count)
            if workspaceStyle.usesRoundedSurfaces && layout.contentWidth > geometry.size.width + 0.5,
               let selection = days.first(where: { $0.id == (selectedSampleDay ?? example.proof.captureDay) }) {
                VStack(spacing: 4) {
                    WeeklyDayStrip(days: days, selection: selection.id) { date in
                        selectedSampleDay = CaptureCalendar.dayString(date)
                    }
                    ScrollView { sampleDayColumn(selection) }
                }.padding(8)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: layout.gap) {
                        ForEach(days) { day in
                            sampleDayColumn(day).frame(width: layout.columnWidth, alignment: .leading)
                        }
                    }.padding(.horizontal, layout.horizontalPadding).padding(.vertical, 8)
                        .frame(width: layout.contentWidth)
                }
            }
        }.onChange(of: beat) { _, _ in selectedSampleDay = nil }
    }

    private func sampleDayColumn(_ day: WeeklyCaptureSnapshot.Day) -> some View {
        let highlighted = beat == .action && day.id == example.proof.captureDay
        return VStack(alignment: .leading, spacing: 8) {
            Text(day.date, format: .dateTime.weekday(.wide).day().month(.abbreviated))
                .font(.headline).foregroundStyle(highlighted ? accent : Palette.foreground)
                .daBinTutorialAnchor(.demonstrationDestination, when: day.id == example.proof.captureDay)
            ForEach(day.captures) { capture in receipt(capture) }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : (highlighted ? accent.opacity(0.07) : Palette.soft), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : (highlighted ? accent : Palette.line)) }
    }

    private var tasks: some View {
        let date = example.voice.capturedAt
        let sections = TaskPageSections(captures: example.captures, project: WalkthroughExample.projectName,
                                        todayKey: CaptureCalendar.dayString(date), now: date)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                ForEach(["Today", "Upcoming", "Completed"], id: \.self) { title in
                    let selected = title == "Today"
                    Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? accent : Palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if selected && workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control) }
                            else { RoundedRectangle(cornerRadius: 7).fill(selected ? Palette.surface : Color.clear) }
                        }
                }
            }.padding(2).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 10))
                .daBinTutorialAnchor(.todayControls)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if step == .today {
                        Label(example.proof.reminderAt == nil ? "Add reminder" : "Reminder · Wednesday at 10:00", systemImage: "bell")
                            .foregroundStyle(accent).padding(6)
                            .accessibilityIdentifier("walkthrough-reminder")
                            .daBinTutorialAnchor(.sampleReminder)
                            .daBinTutorialAnchor(.demonstrationDestination)
                    }
                    if step == .voice && beat == .result {
                        Text("Saved voice caption").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                        receipt(example.voice).daBinTutorialAnchor(.demonstrationDestination)
                    }
                    ForEach(sections.sections(for: "today")) { section in
                        Text(section.title).font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                        ForEach(section.items) { capture in receipt(capture, showsCompletion: true) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 14).padding(.top, 8).frame(maxWidth: 860)
    }

    private var projects: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if step == .createProject {
                    ForEach(example.projectOrder, id: \.self) { name in
                        Label(name, systemImage: "folder.fill").font(.headline)
                            .foregroundStyle(name == WalkthroughExample.projectName ? accent : Palette.muted)
                            .padding(8)
                            .accessibilityIdentifier("walkthrough-project-row-" + name)
                            .daBinTutorialAnchor(.demonstrationDestination, when: name == WalkthroughExample.projectName)
                    }
                    if beat == .action {
                        Label("New project · " + WalkthroughExample.projectName, systemImage: "folder.badge.plus")
                            .font(.callout).foregroundStyle(accent)
                    }
                } else {
                    Text(example.paper.projectName ?? "Unfiled").font(.headline)
                    receipt(example.paper).daBinTutorialAnchor(.demonstrationDestination)
                    Label(WalkthroughExample.noteTitle, systemImage: "note.text").font(.headline)
                    Text(WalkthroughExample.noteText).font(.callout)
                        .accessibilityIdentifier("walkthrough-project-note")
                }
            }.padding(14).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func receipt(_ capture: Capture, showsCompletion: Bool = false) -> some View {
        let excerpt: String? = if showsCompletion, let due = capture.taskPlanning?.deadline {
            "Due " + due.formatted(date: .abbreviated, time: .omitted)
        } else {
            capture.voiceMetadata?.searchableText ?? capture.originalText
        }
        return WalkthroughReceiptRow(capture: capture, excerpt: excerpt, selected: example.selectedIDs.contains(capture.id),
                                     highlightProject: step == .projects && capture.id == example.paper.id) {
            if showsCompletion { TaskCompletionSwitchLabel(isCompleted: capture.isCompleted) }
        }
        .accessibilityIdentifier("walkthrough-receipt-" + capture.id.uuidString)
    }
}
