import Foundation

/// The Tasks page owns task/reminder sections; ordinary captured receipts stay
/// in Captions. Each selected view contains an item once, even when its work
/// date, deadline and reminder all overlap.
struct TaskPageSections {
    struct Section: Identifiable {
        let id: String
        let title: String
        let items: [Capture]
        var reorderable = false
    }

    let today: [Section]
    let upcoming: [Section]
    let completed: [Section]

    init(captures: [Capture], project: String?, todayKey: String,
         now: Date = Date(), calendar: Calendar = .current) {
        let active = captures.filter {
            $0.deletedAt == nil && $0.parentTaskID == nil && (project == nil || $0.projectName == project)
        }
        let planned = TaskPlanningPolicy.sorted(active.filter { TaskPlanningPolicy.isPlanned($0, for: todayKey) })
        let unfinished = TaskPlanningPolicy.sorted(active.filter {
            $0.isTask && !$0.isCompleted && $0.taskPlanning?.plannedDay != todayKey
                && (($0.taskPlanning?.plannedDay.map { $0 < todayKey } ?? false)
                    || TaskPlanningPolicy.isOverdue($0, at: now))
        })
        let inbox = TaskPlanningPolicy.inbox(active)
        let unfinishedIDs = Set(unfinished.map(\.id))
        let taskIDs = Set((planned + unfinished + inbox).map(\.id))
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let reminders = active.filter {
            !$0.isCompleted && ($0.reminderAt.map { $0 < nextDay } ?? false) && !taskIDs.contains($0.id)
        }
        today = Self.unique([
            Section(id: "planned", title: "Today's plan", items: planned, reorderable: true),
            Section(id: "unfinished", title: "Needs another look", items: unfinished),
            Section(id: "reminders", title: "Reminders", items: reminders),
            Section(id: "unplanned", title: "Unplanned tasks", items: inbox.filter { !unfinishedIDs.contains($0.id) })
        ])
        let later = TaskPlanningPolicy.sorted(active.filter {
            $0.isTask && !$0.isCompleted && (($0.taskPlanning?.plannedDay ?? "") > todayKey
                || ($0.taskPlanning?.deadline ?? .distantPast) > now || ($0.reminderAt ?? .distantPast) > now)
        })
        upcoming = Self.unique([
            Section(id: "upcoming", title: "Coming up", items: later),
            Section(id: "reminders", title: "Upcoming reminders", items: active.filter {
                !$0.isCompleted && !$0.isTask && ($0.reminderAt ?? .distantPast) > now
            })
        ])
        completed = Self.unique([Section(id: "completed", title: "Completed", items: active.filter {
            $0.isTask && $0.isCompleted
        }.sorted { ($0.taskPlanning?.completedAt ?? $0.updatedAt) > ($1.taskPlanning?.completedAt ?? $1.updatedAt) })])
    }

    func sections(for scope: String) -> [Section] {
        scope == "today" ? today : scope == "later" ? upcoming : completed
    }

    func count(for scope: String) -> Int { sections(for: scope).reduce(0) { $0 + $1.items.count } }

    private static func unique(_ sections: [Section]) -> [Section] {
        var seen: Set<UUID> = []
        return sections.compactMap { section in
            let items = section.items.filter { seen.insert($0.id).inserted }
            return items.isEmpty ? nil : Section(id: section.id, title: section.title,
                                                 items: items, reorderable: section.reorderable)
        }
    }
}

enum TaskPlanningSummary {
    static func text(_ planning: TaskPlanning, pendingStep: String = "") -> String {
        var parts: [String] = []
        if let day = planning.plannedDay {
            let label = TaskPlanningPolicy.date(for: day)?.formatted(date: .abbreviated, time: .omitted) ?? day
            parts.append(label + (planning.plannedTime.map { " at " + $0 } ?? ""))
        }
        if planning.priority != .none { parts.append(planning.priority.title + " priority") }
        if planning.deadline != nil { parts.append("Deadline set") }
        if planning.recurrence != .none { parts.append(planning.recurrence.title) }
        if let minutes = planning.effortMinutes { parts.append("\(minutes) min focus") }
        let steps = planning.checklist.count + (pendingStep.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
        if steps > 0 { parts.append("\(steps) \(steps == 1 ? "step" : "steps")") }
        return parts.isEmpty ? "Add dates, priority or steps" : parts.joined(separator: " · ")
    }

    static func needsAttention(_ planning: TaskPlanning, pendingStep: String) -> Bool {
        !planning.isValid || !ChecklistDraftPolicy.isValid(pendingStep, planning: planning)
    }
}
