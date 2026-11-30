import Foundation

@main
struct TaskPlanningTests {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "TaskPlanningTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    @MainActor private static func verifyReminderRevisionBoundaries(in store: CaptureStore) throws {
        let due = Date().addingTimeInterval(86_400)
        let task = try store.createTask(text: "Preserve the restored task", reminderAt: due,
            reminderTimeZoneID: "UTC", planning: TaskPlanning(recurrence: .daily,
                checklist: [TaskChecklistItem(text: "Keep the existing step")]))
        task.reminderRevision = Int.max
        try store.save(captures: [task])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(CaptureSnapshot(task))
        let repository = try CaptureRepository(root: store.root)
        let durableBefore = try encoder.encode(repository.load().sorted { $0.id.uuidString < $1.id.uuidString })
        func rejectsRevision(_ action: () throws -> Void, _ message: String) throws {
            var reason: String?
            do { try action() } catch CaptureStoreError.invalidOriginal(let value) { reason = value }
            try expect(reason == "This capture's reminder state cannot be updated safely.", message)
        }
        try rejectsRevision({ _ = try store.setTaskCompleted(task, completed: true) },
            "Completing an exhausted restored revision reports a recoverable error instead of trapping")
        try rejectsRevision({
            try store.update(task, comment: "Do not save this reply", reminderAt: due.addingTimeInterval(60),
                reminderTimeZoneID: "UTC", planning: TaskPlanning(priority: .high), title: "Do not replace the title")
        }, "Editing an exhausted reminder rejects the whole draft before any field changes")
        let after = try encoder.encode(CaptureSnapshot(task))
        let durableAfter = try encoder.encode(repository.load().sorted { $0.id.uuidString < $1.id.uuidString })
        try expect(after == before && durableAfter == durableBefore && store.captures.count == 1,
            "Rejected completion and reminder edits preserve every live/durable field and create no recurrence")
        try store.update(task, comment: "Annotations remain editable", reminderAt: due,
            reminderTimeZoneID: "UTC", title: "Retained task")
        try expect(task.comment == "Annotations remain editable" && task.title == "Retained task"
                   && task.reminderRevision == Int.max,
            "An unchanged reminder permits ordinary annotation/title edits at the revision boundary")

        task.reminderRevision = Int.max - 1
        try store.save(captures: [task])
        let previousOccurrence = task.reminderOccurrence
        let successor = try store.setTaskCompleted(task, completed: true)
        try expect(task.reminderRevision == Int.max && previousOccurrence != task.reminderOccurrence
                   && successor != nil && task.isCompleted,
            "The final representable completion advances to a distinct occurrence exactly once")
        let completed = try encoder.encode(CaptureSnapshot(task))
        try rejectsRevision({ _ = try store.setTaskCompleted(task, completed: false) },
            "Reopening a task cannot wrap its exhausted notification revision")
        let completedAfterRejection = try encoder.encode(CaptureSnapshot(task))
        try expect(completedAfterRejection == completed,
            "Rejected reopening leaves the completed task and final notification occurrence intact")
    }

    @MainActor private static func verifyPlanningEditOwnership(in store: CaptureStore) throws {
        let now = date("2026-09-30T12:00:00Z")
        let task = try store.createTask(text: "Review the recurring handoff", at: now, timeZone: .gmt,
            planning: TaskPlanning(plannedDay: "2026-09-30", effortMinutes: 25, recurrence: .weekly))
        try store.setTaskFocus(task, session: TaskFocusSession(remainingSeconds: 1_500,
            endAt: now.addingTimeInterval(1_500)))
        var stalePlan = task.taskPlanning!
        _ = try store.setTaskCompleted(task, completed: true, at: now.addingTimeInterval(60))
        let completed = task.taskPlanning!
        try expect(completed.nextOccurrenceID != nil && completed.focusSession?.isRunning == false,
            "The completed occurrence owns its successor and paused focus state")

        stalePlan.priority = .high
        stalePlan.order = 4
        try store.setTaskPlanning(task, planning: stalePlan)
        try expect(task.taskPlanning?.priority == .high && task.taskPlanning?.order == 4
                   && task.taskPlanning?.completedAt == completed.completedAt
                   && task.taskPlanning?.previousOccurrenceID == completed.previousOccurrenceID
                   && task.taskPlanning?.nextOccurrenceID == completed.nextOccurrenceID
                   && task.taskPlanning?.focusSession == completed.focusSession
                   && task.taskPlanning?.recurrenceAnchor == completed.recurrenceAnchor,
            "A direct plan edit retains committed completion, lineage, timer, and recurrence anchor")

        stalePlan.priority = .low
        stalePlan.order = 8
        try store.update(task, comment: "Keep the completed handoff", reminderAt: nil,
            reminderTimeZoneID: nil, planning: stalePlan)
        try expect(task.taskPlanning?.priority == .low && task.taskPlanning?.order == 4
                   && task.taskPlanning?.completedAt == completed.completedAt
                   && task.taskPlanning?.previousOccurrenceID == completed.previousOccurrenceID
                   && task.taskPlanning?.nextOccurrenceID == completed.nextOccurrenceID
                   && task.taskPlanning?.focusSession == completed.focusSession
                   && task.taskPlanning?.recurrenceAnchor == completed.recurrenceAnchor,
            "An older detail draft preserves committed lifecycle, timer, anchor, and Today order")

        stalePlan.plannedDay = "2026-10-02"
        try store.update(task, comment: task.comment, reminderAt: nil,
            reminderTimeZoneID: nil, planning: stalePlan)
        try expect(task.taskPlanning?.plannedDay == "2026-10-02" && task.taskPlanning?.order == nil
                   && task.taskPlanning?.recurrenceAnchor == date("2026-10-02T12:00:00Z")
                   && task.taskPlanning?.nextOccurrenceID == completed.nextOccurrenceID,
            "Moving a detail draft to another workday resets its order and cadence anchor while retaining lineage")
        let reopened = try CaptureStore(root: store.root)
        try expect(reopened.currentCapture(id: task.id)?.taskPlanning == task.taskPlanning,
            "The edit policies persist the same committed plan across restart")
    }

    @MainActor private static func verifyChecklistDraftRecovery(in store: CaptureStore) throws {
        let changed = TaskChecklistItem(text: "Mark up the route")
        let removed = TaskChecklistItem(text: "Replace the placeholder")
        let baseline = TaskPlanning(checklist: [changed, removed])
        let task = try store.createTask(text: "Review the route map", planning: baseline)
        let draft = CaptureDraft(capture: task)
        draft.planning.checklist[0].text = "Mark up the final route"
        draft.planning.checklist.removeLast()
        draft.pendingChecklistText = "Share the revised map"
        let pendingBeforeSave = draft.planning

        var committed = baseline
        committed.checklist[0].isCompleted = true
        committed.checklist[1].isCompleted = true
        try store.setTaskPlanning(task, planning: committed)
        draft.adoptImmediateChecklistCompletion(itemID: changed.id, completed: true)
        draft.adoptImmediateChecklistCompletion(itemID: removed.id, completed: true)
        try expect(draft.planning.checklist.count == 1 && draft.planning.checklist.first?.isCompleted == true
                   && draft.planning.checklist.first?.text == "Mark up the final route"
                   && draft.pendingChecklistText == "Share the revised map" && draft.hasChanges,
                   "A card check-off preserves a pending rename, removal, and new step")

        let recovered = CaptureDraft(capture: task)
        recovered.restorePlanning(pendingBeforeSave, baseline: baseline, from: task)
        try expect(recovered.planning == draft.planning,
                   "A recovered draft keeps newer saved check-offs without reviving a removed step")
    }

    @MainActor private static func archivedAttachmentDestinations(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let workspace = store.workspace
        let task = try store.createTask(text: "Finish draft")
        let other = try store.createTask(text: "Published draft")
        _ = try store.setTaskCompleted(other, completed: true)
        let source = try store.capture(text: "Design changes")[0]
        let existing = try store.capture(text: "Existing attachment", parentTask: task)[0]
        try store.setOrganization(task, pinned: false, projectName: "Design")
        try expect(store.attachmentMenuTasks.map(\.id) == [task.id] && store.canAttach(to: other),
                   "The chooser offers open tasks; completed tasks retain direct attachment access")

        try store.manageCards(captureIDs: [task.id], notes: [], action: .archive, workspace: workspace)
        try expect(store.attachmentMenuTasks.isEmpty && !store.canAttach(to: task),
                   "Archiving a task removes it from both the chooser and drop targets")
        do { try store.attachCapture(source, to: task); throw NSError(domain: "ArchivedTaskAcceptedAttachment", code: 1) }
        catch CaptureStoreError.invalidOriginal {}
        do { _ = try store.capture(text: "New paste", parentTask: task); throw NSError(domain: "ArchivedTaskAcceptedPaste", code: 1) }
        catch CaptureStoreError.invalidOriginal {}
        _ = try store.appendComment(existing, text: "Still on file")
        try expect(source.parentTaskID == nil && store.attachments(for: task).map(\.id) == [existing.id],
                   "Rejected attachments preserve the independent source and existing attachment")
        try store.manageCards(captureIDs: [task.id], notes: [], action: .restore, workspace: workspace)
        try expect(store.canAttach(to: task), "Restored tasks accept attachments again")

        try store.manageProject(name: "Design", action: .archive, workspace: workspace)
        let file = root.deletingLastPathComponent().appendingPathComponent("Mock brief.txt")
        try Data("Sample file".utf8).write(to: file)
        do { _ = try await store.importFile(file, parentTask: task); throw NSError(domain: "ArchivedProjectAcceptedFile", code: 1) }
        catch CaptureStoreError.invalidOriginal {}
        let reopened = try CaptureStore(root: root)
        let saved = reopened.captures.first { $0.id == task.id }!
        try expect(reopened.attachmentMenuTasks.isEmpty && !reopened.canAttach(to: saved),
                   "An archived project's tasks stay unavailable after restart")
        try store.manageProject(name: "Design", action: .restore, workspace: workspace)
        try store.attachCapture(source, to: task)
        try expect(source.parentTaskID == task.id && store.attachmentMenuTasks.map(\.id) == [task.id],
                   "Restoring the project permits ordinary attachment again")
    }

    @MainActor static func main() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinTaskPlanning-\(UUID().uuidString)")
        let root = workspace.appendingPathComponent("Live")
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await archivedAttachmentDestinations(workspace.appendingPathComponent("ArchiveChecks"))
        try verifyChecklistDraftRecovery(in: CaptureStore(root: workspace.appendingPathComponent("ChecklistDrafts")))
        try verifyPlanningEditOwnership(in: CaptureStore(root: workspace.appendingPathComponent("PlanningEdits")))
        try verifyReminderRevisionBoundaries(in: CaptureStore(root: workspace.appendingPathComponent("RevisionBoundaries")))
        let store = try CaptureStore(root: root)
        let now = date("2026-09-30T12:00:00Z")
        let zone = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var plan = TaskPlanning(plannedDay: "2026-09-30", deadline: date("2026-10-02T17:00:00Z"),
                                priority: .high, effortMinutes: 45, recurrence: .weekly,
                                checklist: [TaskChecklistItem(text: "Review the client notes"), TaskChecklistItem(text: "Send a reply")])
        let task = try store.createTask(text: "Fictional client follow-up", at: now, timeZone: zone, planning: plan)
        try store.setOrganization(task, pinned: false, projectName: "Studio Example")
        let reminder = Date().addingTimeInterval(86_400)
        try store.update(task, comment: "Keep original feedback", reminderAt: reminder, reminderTimeZoneID: zone.identifier)
        let receipt = (task.capturedAt, task.captureDay, task.originalText)
        try expect(task.taskPlanning?.plannedDay == plan.plannedDay && task.taskPlanning?.deadline == plan.deadline
                   && task.reminderAt == reminder, "Planned day, deadline, and reminder are independent")
        try expect(TaskPlanningPolicy.today(store.captures, at: now, calendar: calendar).map(\.id) == [task.id], "Today contains the chosen work date")
        let inbox = try store.createTask(text: "Unplanned commitment", at: now, timeZone: zone)
        try expect(TaskPlanningPolicy.inbox(store.captures).map(\.id) == [inbox.id], "Legacy and unplanned tasks remain in the task inbox")
        let gathered = try store.capture(text: "Collected project research", at: now)[0]
        let gatheredReceipt = CaptureSnapshot(gathered)
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        do { try store.attachCapture(gathered, to: task); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(gathered.parentTaskID == nil && gathered.projectName == nil, "A failed attachment preserves its independent identity and project")
        store.failureInjector = nil
        try store.attachCapture(gathered, to: task)
        try expect(gathered.parentTaskID == task.id && gathered.projectName == task.projectName
                   && gathered.id == gatheredReceipt.id && gathered.capturedAt == gatheredReceipt.capturedAt
                   && gathered.originalText == gatheredReceipt.originalText,
                   "Attaching a collection item keeps its original receipt and inherits an unset project")
        do { try store.attachCapture(gathered, to: inbox); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.invalidOriginal {}
        try expect(gathered.parentTaskID == task.id, "An existing attachment cannot be silently moved between tasks")
        try store.planTask(task, on: "2026-10-01")
        try expect(task.taskPlanning?.plannedDay == "2026-10-01" && task.taskPlanning?.deadline == plan.deadline && task.reminderAt == reminder,
                   "Rescheduling work never silently changes a deadline or reminder")
        try expect(task.capturedAt == receipt.0 && task.captureDay == receipt.1 && task.originalText == receipt.2, "Rescheduling preserves the immutable receipt")
        try store.planTask(task, on: "2026-09-30")
        try store.planTask(inbox, on: "2026-09-30")
        try store.reorderTasks([inbox, task], on: "2026-09-30")
        try expect(TaskPlanningPolicy.today(store.captures, at: now, calendar: calendar).map(\.id) == [inbox.id, task.id], "Today follows a persisted manual order")

        let priorPlan = task.taskPlanning
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        do { try store.planTask(task, on: "2026-10-05"); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(task.taskPlanning == priorPlan, "A failed reschedule restores the plan")
        do { try store.reorderTasks([task, inbox], on: "2026-09-30"); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(TaskPlanningPolicy.today(store.captures, at: now, calendar: calendar).map(\.id) == [inbox.id, task.id], "A failed reorder rolls back every task")
        plan.plannedDay = "2026-10-10"
        do {
            try store.update(task, comment: "Do not persist", reminderAt: nil, reminderTimeZoneID: nil, planning: plan)
            throw NSError(domain: "ExpectedFailure", code: 1)
        } catch CaptureStoreError.importVerificationFailed {}
        try expect(task.comment == "Keep original feedback" && task.reminderAt == reminder && task.taskPlanning == priorPlan,
                   "Task detail saves comment, reminder, and plan atomically")
        let countBeforeCompletion = store.captures.count
        do { try store.setTaskCompleted(task, completed: true, at: now); throw NSError(domain: "ExpectedFailure", code: 1) }
        catch CaptureStoreError.importVerificationFailed {}
        try expect(!task.isCompleted && task.taskPlanning == priorPlan && store.captures.count == countBeforeCompletion,
                   "Failed recurring completion creates no successor and restores the task")
        store.failureInjector = nil

        let attachment = try store.capture(text: "A linked brief stays with its original occurrence", at: now, parentTask: task)[0]
        var checked = task.taskPlanning!
        checked.checklist[0].isCompleted = true
        try store.setTaskPlanning(task, planning: checked)
        guard let next = try store.setTaskCompleted(task, completed: true, at: now) else {
            throw NSError(domain: "MissingNextOccurrence", code: 1)
        }
        try expect(task.isCompleted && task.taskPlanning?.nextOccurrenceID == next.id, "Completion atomically connects the next occurrence")
        try expect(next.taskPlanning?.plannedDay == "2026-10-07" && next.taskPlanning?.deadline == date("2026-10-09T17:00:00Z"),
                   "Weekly recurrence advances the work date and relative deadline")
        try expect(next.projectName == task.projectName && next.comment == task.comment && next.originalText == task.originalText,
                   "Recurring routines retain the client's text, project, and notes")
        try expect(next.taskPlanning?.previousOccurrenceID == task.id && store.attachments(for: next).isEmpty && attachment.parentTaskID == task.id,
                   "Recurrence links the previous occurrence and never duplicates attachment originals")
        try expect(next.taskPlanning?.checklist.allSatisfy { !$0.isCompleted } == true, "A new occurrence starts with unchecked steps")
        let countAfterCompletion = store.captures.count
        try store.setTaskCompleted(task, completed: false, at: now)
        try store.setTaskCompleted(task, completed: true, at: now)
        try expect(store.captures.count == countAfterCompletion, "Reopening and completing an occurrence cannot duplicate its successor")

        let reopened = try CaptureStore(root: root)
        let restored = reopened.captures.first { $0.id == next.id }!
        try expect(restored.taskPlanning == next.taskPlanning && restored.projectName == "Studio Example", "Plans, recurrence, estimates, and checklist survive restart")
        let backup = workspace.appendingPathComponent("TaskPlanningBackup.dabinbackup", isDirectory: true)
        try store.exportBackup(to: backup)
        let backupStore = try CaptureStore(root: workspace.appendingPathComponent("RestoredBackup"))
        _ = try backupStore.restoreBackup(from: backup)
        try expect(backupStore.captures.first { $0.id == next.id }?.taskPlanning == next.taskPlanning,
                   "Portable backup and restore preserve the complete work plan and recurrence lineage")
        let snapshot = CaptureSnapshot(task)
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
        legacy.removeValue(forKey: "taskPlanning")
        for version in 1...8 {
            legacy["schemaVersion"] = version
            let decoded = try JSONDecoder().decode(CaptureSnapshot.self, from: JSONSerialization.data(withJSONObject: legacy))
            try expect(Capture(snapshot: decoded).taskPlanning == nil, "Schema \(version) opens without a planning migration")
        }
        try expect(TaskPlanningPolicy.date(for: "2026-02-31") == nil && TaskPlanningPolicy.date(for: "2026-9-30") == nil,
                   "Invalid or ambiguous work dates are rejected")
        try expect(TaskPlanning(plannedDay: "2026-09-30", effortMinutes: 0).isValid == false, "Invalid estimates do not persist")
        try expect(TaskPlanning(checklist: [TaskChecklistItem(text: "   ")]).isValid == false, "Empty checklist steps do not persist")
        let friday = date("2026-10-02T12:00:00Z")
        try expect(TaskRecurrence.weekdays.nextDate(after: friday, notBefore: friday, calendar: calendar) == date("2026-10-05T12:00:00Z"),
                   "Weekday routines skip the weekend")
        try expect(TaskRecurrence.weekly.nextDate(after: now, notBefore: date("2026-11-10T12:00:00Z"), calendar: calendar) == date("2026-11-11T12:00:00Z"),
                   "Late completion produces one future occurrence, not a backlog")
        let january = date("2026-01-31T12:00:00Z")
        try expect(TaskRecurrence.monthly.nextDate(after: january, notBefore: date("2026-03-01T12:00:00Z"), calendar: calendar) == date("2026-03-31T12:00:00Z"),
                   "Monthly recurrence preserves the anchor day after short months")
        let monthly = try store.createTask(text: "Monthly invoice routine", at: january, timeZone: zone,
            planning: TaskPlanning(plannedDay: "2026-01-31", recurrence: .monthly))
        let february = try store.setTaskCompleted(monthly, completed: true, at: january)!
        let march = try store.setTaskCompleted(february, completed: true, at: date("2026-02-28T12:00:00Z"))!
        try expect(february.taskPlanning?.plannedDay == "2026-02-28" && march.taskPlanning?.plannedDay == "2026-03-31",
                   "Successive stored occurrences preserve the original monthly cadence")
        let april = try store.setTaskCompleted(march, completed: true, at: date("2026-03-01T12:00:00Z"))!
        try expect(april.taskPlanning?.plannedDay == "2026-04-30", "Early completion advances beyond the occurrence that was completed")
        let afternoon = try store.createTask(text: "Friday afternoon review", at: now, timeZone: zone,
            planning: TaskPlanning(deadline: date("2026-10-02T17:00:00Z"), recurrence: .weekly))
        let firstFriday = try store.setTaskCompleted(afternoon, completed: true, at: date("2026-10-02T12:00:00Z"))!
        let secondFriday = try store.setTaskCompleted(firstFriday, completed: true, at: date("2026-10-09T12:00:00Z"))!
        try expect(firstFriday.taskPlanning?.plannedDay == "2026-10-09"
                   && secondFriday.taskPlanning?.plannedDay == "2026-10-16"
                   && secondFriday.taskPlanning?.deadline == date("2026-10-16T17:00:00Z"),
                   "Finishing before an afternoon cadence advances to the next day occurrence without duplicating today's task")
        var dstCalendar = calendar
        dstCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        let beforeDST = date("2026-03-07T14:00:00Z")
        try expect(TaskRecurrence.daily.nextDate(after: beforeDST, notBefore: beforeDST, calendar: dstCalendar) == date("2026-03-08T13:00:00Z"),
                   "Recurrence retains the local time through daylight-saving changes")
        let pendingPlan = TaskPlanning(checklist: [TaskChecklistItem(text: "Already added")])
        let appended = try ChecklistDraftPolicy.committing("  Pending typed step \n", to: pendingPlan)
        try expect(appended.checklist.count == 2 && appended.checklist.last?.text == "Pending typed step"
            && pendingPlan.checklist.count == 1, "Primary commit builds a trimmed candidate without mutating the pending plan")
        let whitespacePlan = try ChecklistDraftPolicy.committing(" \n\t", to: pendingPlan)
        try expect(whitespacePlan == pendingPlan,
            "Whitespace-only pending text does not create an empty step")
        let boundaryStep = String(repeating: "x", count: 500)
        try expect(ChecklistDraftPolicy.isValid(boundaryStep, planning: pendingPlan), "A 500-character pending step remains valid")
        try expect(!ChecklistDraftPolicy.isValid(boundaryStep + "x", planning: pendingPlan), "A 501-character pending step cannot be committed")
        let fullPlan = TaskPlanning(checklist: (0..<100).map { TaskChecklistItem(text: "Step \($0)") })
        try expect(!ChecklistDraftPolicy.isValid("One more", planning: fullPlan), "Pending text cannot silently exceed 100 checklist steps")
        var rejectedPending = false
        do { _ = try ChecklistDraftPolicy.committing("One more", to: fullPlan) } catch { rejectedPending = true }
        try expect(rejectedPending && fullPlan.checklist.count == 100, "Rejected pending append leaves every existing step intact")
        print("PASS: \(checks) task planning checks; synthetic local archive only.")
    }
}
