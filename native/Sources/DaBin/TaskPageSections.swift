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

    struct ProjectSection: Identifiable {
        let project: String?
        let items: [Capture]
        var id: String { WorkspaceSnapshot.projectKey(project) }
    }

    /// Partition the chosen scope after its date, archive and ownership rules
    /// have run. Within a project each task keeps its existing planning order.
    static func projects(in sections: [Section], workspace: WorkspaceSnapshot) -> [ProjectSection] {
        var itemsByProject: [String?: [Capture]] = [:]
        for section in sections {
            for item in section.items { itemsByProject[item.projectName, default: []].append(item) }
        }
        let names = workspace.orderedProjectNames(Set(itemsByProject.keys.compactMap { $0 }))
        var projects = names.compactMap { name in
            itemsByProject[name].map { ProjectSection(project: name, items: $0) }
        }
        if let unfiled = itemsByProject[nil] {
            projects.append(ProjectSection(project: nil, items: unfiled))
        }
        return projects
    }

    private enum Group { case planned, undated, unfinished, reminder, upcomingTask, completed }
    private let captures: [Capture]
    private let project: String?
    private let unfiledOnly: Bool
    private let todayKey: String
    private let now: Date
    private let tomorrow: Date
    private let isVisible: (Capture) -> Bool

    init(captures: [Capture], project: String?, todayKey: String,
         now: Date = Date(), calendar: Calendar = .current, unfiledOnly: Bool = false,
         isVisible: @escaping (Capture) -> Bool = { _ in true }) {
        self.captures = captures
        self.project = project
        self.unfiledOnly = unfiledOnly
        self.todayKey = todayKey
        self.now = now
        self.tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        self.isVisible = isVisible
    }

    var today: [Section] { sections(for: "today") }
    var upcoming: [Section] { sections(for: "later") }
    var completed: [Section] { sections(for: "done") }

    // Every top-level card has at most one destination within a given scope.
    // Both window sizing and rendering use this rule, including deadline equality.
    private func group(for capture: Capture, scope: String) -> Group? {
        guard capture.deletedAt == nil, capture.parentTaskID == nil,
              capture.isTask || capture.reminderAt != nil else { return nil }
        if project != nil || unfiledOnly {
            guard capture.projectName == project else { return nil }
        }
        guard isVisible(capture) else { return nil }
        if scope != "today" && scope != "later" {
            return capture.isTask && capture.isCompleted ? .completed : nil
        }
        guard !capture.isCompleted else { return nil }
        let workDay = capture.taskPlanning?.plannedDay
        if scope == "later" {
            if capture.isTask {
                let upcoming = (workDay ?? "") > todayKey
                    || (capture.taskPlanning?.deadline ?? .distantPast) > now
                    || (capture.reminderAt ?? .distantPast) > now
                return upcoming ? .upcomingTask : nil
            }
            return (capture.reminderAt ?? .distantPast) > now ? .reminder : nil
        }
        if capture.isTask {
            if workDay == todayKey { return .planned }
            if workDay.map({ $0 < todayKey }) == true || TaskPlanningPolicy.isOverdue(capture, at: now) {
                return .unfinished
            }
            if workDay == nil { return .undated }
        }
        return capture.reminderAt.map { $0 < tomorrow } == true ? .reminder : nil
    }

    func sections(for scope: String) -> [Section] {
        var groups: [Group: [Capture]] = [:]
        for capture in captures {
            if let group = group(for: capture, scope: scope) { groups[group, default: []].append(capture) }
        }
        func items(_ group: Group) -> [Capture] { groups[group] ?? [] }
        func reminders() -> [Capture] {
            items(.reminder).sorted {
                let first = $0.reminderAt ?? .distantFuture
                let second = $1.reminderAt ?? .distantFuture
                if first != second { return first < second }
                if $0.capturedAt != $1.capturedAt { return $0.capturedAt > $1.capturedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        }
        switch scope {
        case "today":
            return Self.unique([
                Section(id: "planned", title: "Today",
                        items: TaskPlanningPolicy.sorted(items(.planned)) + TaskPlanningPolicy.sorted(items(.undated)),
                        reorderable: true),
                Section(id: "unfinished", title: "Needs another look", items: TaskPlanningPolicy.sorted(items(.unfinished))),
                Section(id: "reminders", title: "Reminders", items: reminders())
            ])
        case "later":
            return Self.unique([
                Section(id: "upcoming", title: "Coming up", items: TaskPlanningPolicy.sorted(items(.upcomingTask))),
                Section(id: "reminders", title: "Upcoming reminders", items: reminders())
            ])
        default:
            let completed = items(.completed).sorted {
                ($0.taskPlanning?.completedAt ?? $0.updatedAt) > ($1.taskPlanning?.completedAt ?? $1.updatedAt)
            }
            return Self.unique([Section(id: "completed", title: "Completed", items: completed)])
        }
    }

    func count(for scope: String, upTo limit: Int = .max) -> Int {
        guard limit > 0 else { return 0 }
        var seen = Set<UUID>()
        for capture in captures where group(for: capture, scope: scope) != nil {
            seen.insert(capture.id)
            if seen.count >= limit { break }
        }
        return seen.count
    }

    private static func unique(_ sections: [Section]) -> [Section] {
        var seen: Set<UUID> = []
        return sections.compactMap { section in
            let items = section.items.filter { seen.insert($0.id).inserted }
            return items.isEmpty ? nil : Section(id: section.id, title: section.title,
                                                 items: items, reorderable: section.reorderable)
        }
    }
}

@MainActor extension AppState {
    var taskPageSections: TaskPageSections {
        let records = store.captures
        return TaskPageSections(captures: records, project: libraryProject, todayKey: currentDayKey,
                                unfiledOnly: workspace.explorerUnfiledOnly) { [workspace] capture in
            // The section builder already excludes attachments. Checking a top-level
            // record only consults the workspace's archived ID and project sets.
            !workspace.isCaptureArchived(capture, in: records)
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
