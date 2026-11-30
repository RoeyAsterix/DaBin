import Foundation

@main @MainActor struct TaskPagePolicyTests {
    private static var checks = 0
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !condition() { throw NSError(domain: "TaskPagePolicyTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() throws {
        let now = ISO8601DateFormatter().date(from: "2026-10-12T12:00:00Z")!
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        func task(_ title: String, day: String? = nil, deadline: Date? = nil, project: String? = "Studio") -> Capture {
            let capture = Capture(capturedAt: now, timeZone: .gmt, kind: .task, originalText: title, title: title)
            capture.projectName = project
            capture.setTaskPlanning(TaskPlanning(plannedDay: day, deadline: deadline))
            return capture
        }
        let planned = task("Plan", day: "2026-10-12", deadline: now.addingTimeInterval(-60))
        planned.reminderAt = now.addingTimeInterval(-120)
        let overdue = task("Overdue without date", deadline: now.addingTimeInterval(-60))
        overdue.reminderAt = now.addingTimeInterval(-120)
        let past = task("Unfinished past work", day: "2026-10-11")
        let unplanned = task("Unplanned")
        let future = task("Future work", day: "2026-10-13")
        let futureDeadline = task("Future deadline without work date", deadline: now.addingTimeInterval(86_400))
        let dueBeforeWork = task("Reminder before future work", day: "2026-10-14")
        dueBeforeWork.reminderAt = now.addingTimeInterval(-60)
        let completed = task("Done"); completed.isCompleted = true
        let unfiled = task("Unfiled", project: nil)
        let other = task("Other project", project: "Other")
        let deleted = task("Trash"); deleted.deletedAt = now
        let child = task("Child"); child.setParentTaskID(planned.id)
        let receipt = Capture(capturedAt: now, timeZone: .gmt, kind: .text, originalText: "Ordinary receipt", title: "Receipt")
        receipt.projectName = "Studio"
        let followUp = Capture(capturedAt: now, timeZone: .gmt, kind: .text, originalText: "Follow-up", title: "Follow-up")
        followUp.projectName = "Studio"; followUp.reminderAt = now.addingTimeInterval(-60)
        let upcomingFollowUp = Capture(capturedAt: now, timeZone: .gmt, kind: .text, originalText: "Upcoming follow-up", title: "Upcoming follow-up")
        upcomingFollowUp.projectName = "Studio"; upcomingFollowUp.reminderAt = now.addingTimeInterval(86_400)
        let values = [planned, overdue, past, unplanned, future, futureDeadline, dueBeforeWork, completed,
                      unfiled, other, deleted, child, receipt, followUp, upcomingFollowUp]
        let page = TaskPageSections(captures: values, project: "Studio", todayKey: "2026-10-12", now: now, calendar: calendar)
        func ids(_ sections: [TaskPageSections.Section]) -> [UUID] { sections.flatMap { $0.items.map(\.id) } }
        try expect(Set(ids(page.today)) == Set([planned, overdue, past, unplanned, futureDeadline, dueBeforeWork, followUp].map(\.id)),
            "Today retains planned, overdue, past, unplanned and due reminder records without the receipt-only list")
        try expect(Set(ids(page.upcoming)) == Set([future, futureDeadline, dueBeforeWork, upcomingFollowUp].map(\.id)),
            "Upcoming retains future work, deadlines and reminders even when work is also actionable today")
        try expect(ids(page.completed) == [completed.id], "Completed shows only finished tasks in the selected project")
        try expect(page.today.first?.items.filter { TaskPlanningPolicy.isPlanned($0, for: "2026-10-12") }.map(\.id) == [planned.id]
            && page.today.first?.reorderable == true,
            "Today retains the explicit planned order independently of undated tasks")
        try expect(page.today.first?.title == "Today"
            && Set(page.today.first?.items.map(\.id) ?? []) == Set([planned.id, unplanned.id, futureDeadline.id])
            && !page.today.contains { $0.id == "unplanned" },
            "Undated tasks join Today without a separate Unplanned tasks section")
        try expect(unplanned.taskPlanning?.plannedDay == nil && unplanned.taskPlanning?.order == nil,
            "Displaying an undated task in Today does not schedule or reorder it")
        var workspace = WorkspaceSnapshot()
        workspace.projectOrder = ["Other", "Studio"]
        let allProjects = TaskPageSections(captures: values + [planned], project: nil, todayKey: "2026-10-12",
                                          now: now, calendar: calendar, isVisible: { $0.id != overdue.id })
        let projectGroups = TaskPageSections.projects(in: allProjects.today, workspace: workspace)
        try expect(projectGroups.map(\.project) == ["Other", "Studio", nil],
                   "Orbit honors Manage Projects order and keeps Unfiled last")
        try expect(projectGroups.first?.items.map(\.id) == [other.id] && projectGroups.last?.items.map(\.id) == [unfiled.id],
                   "Each task or reminder is filed under its real owner")
        let studio = projectGroups[1]
        try expect(studio.items.map(\.id) == ids(allProjects.today).filter { id in
            values.first { $0.id == id }?.projectName == "Studio"
        }, "Orbit preserves planning priority and original UUIDs inside a project")
        try expect(!studio.items.contains { $0.id == deleted.id || $0.id == child.id || $0.id == overdue.id }
                   && studio.items.filter { $0.id == planned.id }.count == 1,
                   "Archived, deleted, child and duplicate records cannot enter a second project group")
        for scope in ["today", "later", "done"] {
            let section = allProjects.sections(for: scope)
            let rows = TaskPageSections.projects(in: section, workspace: workspace).flatMap { $0.items.map(\.id) }
            try expect(Set(rows) == Set(ids(section)) && rows.count == ids(section).count,
                       "Grouping preserves the exact membership of the \(scope) view")
        }
        let selection = CaptionSelection()
        selection.selectAll(in: projectGroups.flatMap(\.items))
        let visible = projectGroups.filter { $0.id != studio.id }.flatMap(\.items)
        selection.reconcile(with: visible)
        try expect(selection.selectedIDs == Set([other.id, unfiled.id]),
                   "Folding Studio removes its rows from copy, export, archive and delete")
        try expect(TaskPageSections.projects(in: page.upcoming, workspace: workspace).map(\.id) == [studio.id],
                   "The project picker and Upcoming tab restrict groups before rendering")
        let undatedOnly = TaskPageSections(captures: [unplanned], project: "Studio", todayKey: "2026-10-12", now: now, calendar: calendar)
        try expect(undatedOnly.today.count == 1 && undatedOnly.today.first?.title == "Today"
            && ids(undatedOnly.today) == [unplanned.id], "Today remains populated when there are only undated tasks")
        for scope in ["today", "later", "done"] {
            let shown = ids(page.sections(for: scope))
            try expect(Set(shown).count == shown.count && page.count(for: scope) == shown.count,
                "\(scope) has unique cards and an exact displayed count")
            try expect(!shown.contains(receipt.id) && !shown.contains(deleted.id) && !shown.contains(child.id),
                "\(scope) excludes ordinary receipts, trash and attached child rows")
        }
        let all = TaskPageSections(captures: values, project: nil, todayKey: "2026-10-12", now: now, calendar: calendar)
        let reachable = Set(ids(all.today) + ids(all.upcoming) + ids(all.completed))
        let tasks = Set(values.filter { $0.isTask && $0.deletedAt == nil && $0.parentTaskID == nil }.map(\.id))
        try expect(tasks.isSubset(of: reachable), "Removing captured receipts does not hide any top-level task from all task views")
        try expect(reachable.contains(unfiled.id) && reachable.contains(other.id), "All projects includes both Unfiled and named projects")
        let duplicates = TaskPageSections(captures: values + [planned, followUp], project: "Studio", todayKey: "2026-10-12", now: now, calendar: calendar)
        try expect(Set(ids(duplicates.today)) == Set(ids(page.today)) && duplicates.count(for: "today") == page.count(for: "today"),
            "A repeated input identity cannot duplicate its rendered card or count")
        for scope in ["today", "later", "done"] {
            let total = ids(duplicates.sections(for: scope)).count
            for limit in [0, 1, 2, 20] {
                try expect(duplicates.count(for: scope, upTo: limit) == min(limit, total),
                           "Compact window sizing counts only distinct visible rows up to its limit")
            }
        }
        var inspected: [UUID] = []
        let capped = TaskPageSections(captures: [planned, planned, other, receipt, overdue, unplanned, past],
                                     project: "Studio", todayKey: "2026-10-12", now: now, calendar: calendar) { item in
            inspected.append(item.id)
            return item.id != overdue.id
        }
        try expect(capped.count(for: "today", upTo: 2) == 2 && inspected == [planned.id, planned.id, overdue.id, unplanned.id],
                   "Sizing skips other projects and receipts, preserves archive visibility, and stops after the second distinct card")
        let onlyUnfiled = TaskPageSections(captures: values, project: nil, todayKey: "2026-10-12", now: now,
                                          calendar: calendar, unfiledOnly: true)
        try expect(ids(onlyUnfiled.today) == [unfiled.id] && onlyUnfiled.count(for: "done", upTo: 2) == 0,
                   "Unfiled and the active Tasks scope determine what occupies the compact window")
        let tomorrow = calendar.startOfDay(for: now).addingTimeInterval(86_400)
        let boundary = task("Work in the future", day: "2026-10-14", deadline: now)
        boundary.reminderAt = tomorrow
        let exact = TaskPageSections(captures: [boundary], project: "Studio", todayKey: "2026-10-12", now: now, calendar: calendar)
        try expect(exact.today.isEmpty && ids(exact.upcoming) == [boundary.id],
                   "A deadline exactly now is not overdue and a midnight reminder belongs to the next day")

        let laterReminder = Capture(capturedAt: now.addingTimeInterval(60), timeZone: .gmt,
                                    kind: .text, originalText: "Later", title: "Later")
        laterReminder.projectName = "Studio"; laterReminder.reminderAt = now.addingTimeInterval(3_600)
        let nextReminder = Capture(capturedAt: now, timeZone: .gmt,
                                   kind: .text, originalText: "Next", title: "Next")
        nextReminder.projectName = "Studio"; nextReminder.reminderAt = now.addingTimeInterval(600)
        let chronological = TaskPageSections(captures: [laterReminder, nextReminder], project: "Studio",
                                              todayKey: "2026-10-12", now: now, calendar: calendar)
        try expect(ids(chronological.today) == [nextReminder.id, laterReminder.id]
            && ids(chronological.upcoming) == [nextReminder.id, laterReminder.id],
            "Today and Upcoming put the next reminder first, regardless of archive input or capture time")

        var plan = TaskPlanning(plannedDay: "2026-10-13", plannedTime: "10:30", deadline: now.addingTimeInterval(86_400),
                                priority: .high, effortMinutes: 25, recurrence: .weekly,
                                checklist: [TaskChecklistItem(text: "Saved step")])
        let before = plan
        let summary = TaskPlanningSummary.text(plan, pendingStep: "  Pending step  ")
        try expect(summary.contains("10:30") && summary.contains("High priority") && summary.contains("Deadline set")
            && summary.contains("Every week") && summary.contains("25 min focus") && summary.contains("2 steps"),
            "Collapsed planning still describes every populated optional field, including a pending checklist step")
        try expect(plan == before && !TaskPlanningSummary.needsAttention(plan, pendingStep: "Pending step"),
            "Summary and disclosure validation do not mutate valid draft values")
        plan.plannedTime = "25:70"
        try expect(TaskPlanningSummary.needsAttention(plan, pendingStep: ""), "An invalid hidden work time forces its controls visible")
        try expect(TaskPlanningSummary.needsAttention(before, pendingStep: String(repeating: "x", count: 501)),
            "An invalid pending checklist step cannot stay hidden behind a collapsed section")
        let committed = try ChecklistDraftPolicy.committing("  Pending step  ", to: before)
        try expect(committed.checklist.map(\.text) == ["Saved step", "Pending step"] && before.checklist.count == 1,
            "Existing save policy commits a collapsed pending step once without changing the draft prematurely")
        print("PASS: \(checks) task-view membership, count, disclosure and pending-step checks.")
    }
}
