import Foundation

@MainActor
private final class AssistanceTestNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main @MainActor
struct LocalAssistanceTaskTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message) }
    }

    private static func required<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(label) }
        return value
    }

    private static func expectRejected(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw Failure("Expected invalid or stale input to be rejected")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-reviewed-actions-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await verifyTaskSourcePicker(root.appendingPathComponent("picker"))
        let store = try CaptureStore(root: root)
        let project = "Cedar"
        for name in [project, "Other"] { try store.workspace.createProject(name: name, colorHex: "7462B1") }
        let first = "Shorten the introduction."
        let second = "Send the revised proof."
        let feedback = try store.createNote(text: first + "\n" + second, projectName: project)
        let foreign = try store.createNote(text: first, projectName: "Other")
        func choice(_ title: String, _ evidence: String, sourceID: UUID? = nil, deadline: Date? = nil) -> ReviewedAssistanceTask {
            .init(suggestion: .init(title: title, sourceID: sourceID ?? feedback.id, evidence: evidence), deadline: deadline)
        }
        func add(_ choices: [ReviewedAssistanceTask], projectName: String? = nil,
                 revision: AssistanceTaskRevision? = nil) throws -> [Capture] {
            let reviewed = choices.map { choice in
                ReviewedAssistanceTask(suggestion: choice.suggestion, deadline: choice.deadline, revision: revision ?? choice.revision)
            }
            return try LocalAssistanceTasks.add(reviewed, source: feedback, project: projectName ?? project, store: store)
        }
        let absolute = try required(AssistanceTaskDeadline.stated(in: "Deliver by 2026-12-09."), "ISO deadline not recognized")
        try check(AssistanceTaskDeadline.stated(in: "The deadline is 9 December 2026.") == absolute, "Explicit English date changed")
        try check(AssistanceTaskDeadline.stated(in: "It is due December 9, 2026.") == absolute, "Explicit month-first date changed")
        for ambiguous in ["By Wednesday, 9 December.", "Due tomorrow.", "Due 12/9/26.", "Due 2026-02-31.",
                          "Due 2027-05-01 or due 2027-05-08.", "Sent on 2026-12-09."] {
            try check(AssistanceTaskDeadline.stated(in: ambiguous) == nil, "A deadline was guessed for " + ambiguous)
        }
        let shorten = choice("Shorten the introduction", first)
        let explicitDate = Date(timeIntervalSince1970: 1_800_000_000)
        let send = choice("Send the proof", second, deadline: explicitDate)
        try expectRejected { _ = try add([shorten], projectName: "Other") }
        try expectRejected { _ = try add([shorten, choice("Foreign", first, sourceID: foreign.id)]) }
        try expectRejected { _ = try add([shorten, choice("Invented", "Never said this.")]) }
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.injectedInterruption } }
        try expectRejected { _ = try add([shorten, send]) }
        store.failureInjector = nil
        try check(!store.captures.contains(where: \.isTask), "A failed review must not publish partial tasks")
        let afterFailure = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try check(!afterFailure.captures.contains(where: \.isTask), "A failed review must not persist partial tasks")

        let made = try add([shorten])
        let task = try required(made.first, "Missing selected task")
        try check(made.count == 1 && store.captures.filter(\.isTask).count == 1, "Only the selected suggestion is added")
        try check(task.projectName == project && task.taskPlanning?.deadline == nil && !feedback.isTask,
                  "The task must keep its source project and gain no automatic date")
        try check(task.taskPlanning?.assistanceOrigin?.evidence == first && task.taskPlanning?.assistanceOrigin?.revision == nil,
                  "An unrelated or unselected file was attached")
        try check(LocalAssistanceTasks.text(of: task) == nil, "Created tasks cannot recursively generate suggestions")
        try check(try add([choice("SHORTEN THE INTRODUCTION", first)]).isEmpty, "Retry added the same task twice")
        task.title = "My edited title"
        try store.save(captures: [task])
        try store.setTaskPlanning(task, planning: TaskPlanningPolicy.editedPlanning(TaskPlanning(), for: task))
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let persistedSource = try required(reopened.currentCapture(id: feedback.id), "Missing reopened feedback")
        let persistedTask = try required(reopened.currentCapture(id: task.id), "Missing reopened task")
        try check(persistedTask.taskPlanning?.assistanceOrigin?.sourceID == feedback.id, "Edit or restart lost the task's source")
        try check(LocalAssistanceTasks.existingTitles(for: persistedSource, project: project, store: reopened)
                    .contains(LocalAssistanceTasks.titleKey(shorten.suggestion.title)), "Renaming a task defeated duplicate detection")
        let legacypayload = Data(#"{"priority":"none","recurrence":"none","checklist":[]}"#.utf8)
        try check(try JSONDecoder().decode(TaskPlanning.self, from: legacypayload).assistanceOrigin == nil,
                  "Legacy planning without source provenance must still decode")

        let projectFiles = root.appendingPathComponent("fictional-workspace")
        try FileManager.default.createDirectory(at: projectFiles, withIntermediateDirectories: true)
        let original = projectFiles.appendingPathComponent("proposal.txt")
        let monday = Data("Monday approved file".utf8)
        let tuesday = Data("Tuesday newer file".utf8)
        func record(_ id: String, bytes: Data?, day: Int) async throws -> Capture {
            let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: projectFiles.path,
                threadID: "3b221d4f-9c6b-4c90-a649-cd7b2b043ae8", threadTitle: "Proposal", parentThreadID: nil,
                turnID: id, occurredAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(day * 86_400)), prompt: "Revise the proposal",
                outputs: [.init(id: id, path: "proposal.txt", operation: "updated", content: bytes)])
            let results = try await store.importAIWork(receipt, projectName: project)
            return try required(results.first, "Missing imported revision")
        }
        try monday.write(to: original)
        let retained = try await record("approved", bytes: monday, day: 0)
        try check(AssistanceTaskRevision(retained) == nil, "An unapproved copy was offered as approved")
        try store.setAIApproval(AIWorkApproval(), for: retained, replacing: nil)
        let approved = try required(AssistanceTaskRevision(retained), "Missing approved saved revision")
        let reference = try await record("reference", bytes: nil, day: 1)
        try store.setAIApproval(AIWorkApproval(), for: reference, replacing: nil)
        try check(AssistanceTaskRevision(reference) == nil, "A reference-only revision was offered as retained")
        try tuesday.write(to: original, options: .atomic)
        let newer = try await record("newer", bytes: tuesday, day: 2)
        try check(newer.id != retained.id, "The fixture needs two distinct same-name revisions")
        try store.setAIApproval(AIWorkApproval(), for: newer, replacing: nil)
        let otherRevision = try required(AssistanceTaskRevision(newer), "Missing second approved revision")
        var withFirst = send
        withFirst.revision = approved
        var withSecond = choice("Prepare the updated proof", second)
        withSecond.revision = otherRevision
        let separate = try add([withFirst, withSecond])
        let attached = try required(separate.first, "Missing task with attached copy")
        try check(separate.count == 2 && separate[1].taskPlanning?.assistanceOrigin?.revision == otherRevision,
                  "Choosing two revisions attached a shared file to different tasks")
        try check(attached.taskPlanning?.assistanceOrigin?.revision == approved && attached.taskPlanning?.deadline == explicitDate,
                  "Task lost the explicitly chosen revision or deadline")
        try check(LocalAssistanceTasks.savedRevision(approved, project: "Other", store: store) == nil,
                  "A file in a different project was exposed")
        let exact = try required(LocalAssistanceTasks.savedRevision(approved, project: project, store: store), "Missing exact saved copy")
        let state = AppState(store: store, previews: PreviewService(store: store),
            reminders: ReminderService(store: store, client: AssistanceTestNotifications()), captureClipboard: CaptureClipboardService { _ in true })
        let staging = root.appendingPathComponent("stage")
        var opened: Data?
        await state.openAIWorkVersion(exact, stagingRoot: staging) { url in
            opened = try? Data(contentsOf: url)
            return opened != nil
        }
        try check(opened == monday, "Task opened newer contents with the same filename")
        let savedURL = try required(store.managedURL(for: retained), "Missing retained local file")
        try tuesday.write(to: savedURL, options: .atomic)
        var openedChangedBytes = false
        await state.openAIWorkVersion(exact, stagingRoot: staging) { _ in openedChangedBytes = true; return true }
        try check(!openedChangedBytes, "A changed or unverified saved file was opened")
        retained.projectName = "Other"
        try store.save(captures: [retained])
        try check(LocalAssistanceTasks.savedRevision(approved, project: project, store: store) == nil, "Moved revision still leaked")
        try expectRejected { _ = try add([choice("New selection", first)], revision: approved) }
        let unfiled = try store.createNote(text: first)
        let unfiledTask = try LocalAssistanceTasks.add([.init(suggestion: .init(title: "Unfiled task", sourceID: unfiled.id, evidence: first))],
            source: unfiled, project: nil, store: store)
        try check(unfiledTask.count == 1 && unfiledTask.first?.projectName == nil, "Unfiled caption changed projects")
        print("PASS: source-scoped task review, atomic selection, retry and reopen, manual dates, exact approved bytes and stale-copy refusal.")
    }

    private static func verifyTaskSourcePicker(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        for name in ["Cedar", "Other", "Retired"] {
            try store.workspace.createProject(name: name, colorHex: "7462B1")
        }
        let note = try store.createNote(text: "Revise the layout", projectName: "Cedar")
        let foreign = try store.createNote(text: "Prepare the invoice", projectName: "Other")
        let unfiled = try store.createNote(text: "An unfiled idea")
        let archived = try store.createNote(text: "Archived feedback", projectName: "Cedar")
        _ = try store.manageCards(captureIDs: [archived.id], notes: [], action: .archive, workspace: store.workspace)
        _ = try store.createNote(text: "An archived project", projectName: "Retired")
        _ = try store.manageProject(name: "Retired", action: .archive, workspace: store.workspace)
        let removed = try store.createNote(text: "Was deleted", projectName: "Cedar")
        _ = try store.remove(removed)
        let task = try store.createTask(text: "An existing task", projectName: "Cedar")
        let audio = root.appendingPathComponent("recording.m4a")
        try Data("fixture".utf8).write(to: audio)
        func voice(_ text: String, parent: Capture? = nil) async throws -> Capture {
            var metadata = VoiceCaptionMetadata(duration: 5, sources: [.microphone])
            metadata.transcript = text
            return try await store.importVoiceCaption(audio, metadata: metadata, title: "Meeting",
                at: .now, timeZone: .current, projectName: "Cedar", parentTask: parent)
        }
        _ = try await voice("")
        _ = try await voice("A task attachment", parent: task)
        let transcript = try await voice("Send the proposal.")
        let cedar = TaskActionSourceScope(project: "Cedar", unfiledOnly: false)
        let first = cedar.page(store: store, limit: 1)
        try check(first.rows.map(\.id) == [transcript.id] && first.hasMore, "Picker paging lost the newest source")
        let next = cedar.page(store: store, limit: 2)
        try check(next.rows.map(\.id) == [transcript.id, note.id] && !next.hasMore, "Picker leaked archived, unrelated, or ineligible sources")
        let selectedUnfiled = TaskActionSourceScope(project: nil, unfiledOnly: true)
        try check(selectedUnfiled.page(store: store, limit: 20).rows.map(\.id) == [unfiled.id], "Unfiled widened to All projects")
        let all = TaskActionSourceScope(project: nil, unfiledOnly: false)
        try check(Set(all.page(store: store, limit: 20).rows.map(\.id)) == [note.id, foreign.id, unfiled.id, transcript.id],
                  "All projects did not match the eligible visible captions")
        print("PASS: Tasks source picker respects project, Unfiled, All, saved transcripts, archive boundaries, and pagination.")
    }
}
