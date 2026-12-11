import Foundation

@MainActor private final class FoundationNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { true }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ request: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main struct ProductFoundationTests {
    @MainActor static func main() async throws {
        var checks = 0
        func expect(_ pass: Bool, _ text: String) throws {
            checks += 1
            if !pass { throw NSError(domain: "ProductFoundationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinProduct-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let preferenceName = "DaBinProduct.\(UUID())"
        let preferences = UserDefaults(suiteName: preferenceName)!
        defer { preferences.removePersistentDomain(forName: preferenceName) }
        let previews = PreviewService(store: store, defaults: preferences)
        defer { previews.shutdown() }
        let reminders = ReminderService(store: store, client: FoundationNotifications())
        let state = AppState(store: store, previews: previews, reminders: reminders)
        try expect(state.route == .inbox, "New sessions begin at the discoverable Inbox")
        let feedback = try store.capture(text: "Please deliver the revised client brief")[0]
        state.assignProject(feedback, name: "Client Amber")
        state.libraryProject = "Client Amber"; state.filter = .text; state.openLibrary()
        state.showSettings()
        try expect(state.route == .settings && state.settingsCategory == .aiTools, "Settings opens AI Tools")
        state.showSettings(.access)
        try expect(state.settingsCategory == .access, "A targeted Settings command opens its own section")
        state.settingsCategory = .storage
        state.showTrash(); state.back()
        try expect(state.route == .settings && state.settingsCategory == .storage,
                   "Back from Recently Deleted restores the Storage section that opened it")
        state.showSettings()
        try expect(state.settingsCategory == .aiTools, "Invoking Settings again returns to AI Tools")
        state.back()
        try expect(state.route == .library && state.libraryProject == "Client Amber" && state.filter == .text,
                   "Settings returns to the current workspace context")
        state.openCapture(feedback.id)
        state.selectedDraft?.comment = "Keep the original feedback in context"
        state.back()
        try expect(state.route == .library && state.libraryProject == "Client Amber" && state.filter == .text,
                   "Details return to the same project and filter")
        state.performSearchCommand(); state.query = "revised"
        try expect(state.searchGroups.flatMap(\.entries).contains { $0.capture.id == feedback.id }, "Global search finds project feedback")
        state.back()
        try expect(state.route == .library && state.filter == .text && state.libraryProject == "Client Amber",
                   "Search returns to project and type filter")
        try state.workspace.setSnippetName("Client signoff template", for: feedback.id)
        state.performSearchCommand(); state.query = "signoff template"
        try expect(state.searchGroups.flatMap(\.entries).count == 1, "Named snippets are in universal search")
        state.query = "unfindable"
        try expect(state.searchGroups.isEmpty, "Search cache invalidates for query changes")
        state.query = "signoff"; state.searchProject = "Other client"
        try expect(state.searchGroups.isEmpty, "Explicit project filter constrains results")
        state.searchProject = nil
        try expect(state.searchGroups.flatMap(\.entries).count == 1, "Clearing project scope restores results")
        state.newNoteText = "Unfinished idea — שלום — 日本語"
        state.newTaskDraft.text = "Follow up after lunch"
        state.newTaskDraft.planning.priority = .high
        state.newTaskDraft.planning.plannedDay = CaptureCalendar.dayString(Date())
        state.persistDrafts()
        try expect(state.draftPersistenceError == nil, "Drafts commit locally without becoming captures")
        let restarted = AppState(store: store, previews: previews, reminders: reminders)
        try expect(restarted.newNoteText == state.newNoteText && restarted.newTaskDraft.text == state.newTaskDraft.text,
                   "Restart restores both composer drafts")
        try expect(restarted.newTaskDraft.planning.priority == .high && restarted.libraryProject == "Client Amber",
                   "Restart restores task planning and active project")
        restarted.openCapture(feedback.id)
        try expect(restarted.selectedDraft?.comment == "Keep the original feedback in context" && restarted.selectedDraft?.hasChanges == true,
                   "Unsaved detail edits recover without silently committing")
        restarted.saveDetail()
        try expect(feedback.comment == "Keep the original feedback in context", "Recovered detail commits through normal Save")
        restarted.persistDrafts()
        let restartedAgain = AppState(store: store, previews: previews, reminders: reminders)
        restartedAgain.openCapture(feedback.id)
        try expect(restartedAgain.selectedDraft?.hasChanges == false, "Committed drafts do not reappear as unsaved")
        state.convertToTask(feedback)
        state.openCapture(feedback.id)
        let completionDraft = state.selectedDraft!
        let savedCommentBeforeCompletion = feedback.comment
        completionDraft.comment = "Unsaved comment survives completion"
        state.toggleTaskCompletion(feedback)
        try expect(state.selectedDraft === completionDraft && completionDraft.hasChanges
            && completionDraft.comment == "Unsaved comment survives completion"
            && feedback.comment == savedCommentBeforeCompletion,
            "Completing a task retains its dirty draft and cannot commit the unsaved comment")
        let planningTask = try store.createTask(text: "A planning-only draft")
        state.openCapture(planningTask.id)
        let unfinishedDeadline = Date().addingTimeInterval(172_800)
        state.selectedDraft?.planning.priority = .high
        state.selectedDraft?.planning.deadline = unfinishedDeadline
        state.selectedDraft?.planning.checklist = [TaskChecklistItem(text: "Review before sending")]
        state.toggleTaskCompletion(planningTask)
        try expect(planningTask.isCompleted && state.selectedDraft?.comment == planningTask.comment
            && state.selectedDraft?.planning.priority == .high && state.selectedDraft?.planning.deadline == unfinishedDeadline
            && state.selectedDraft?.planning.checklist.first?.text == "Review before sending"
            && state.selectedDraft?.planning.completedAt == planningTask.taskPlanning?.completedAt
            && state.selectedDraft?.hasChanges == true && planningTask.taskPlanning?.priority != .high,
            "Completion preserves a dirty planning-only draft while adopting only saved lifecycle fields")
        let unfinishedStep = TaskChecklistItem(text: "")
        state.newTaskDraft.text = "An unfinished checklist draft"
        state.newTaskDraft.planning.checklist = [unfinishedStep]
        state.persistDrafts()
        let resumedPlanning = AppState(store: store, previews: previews, reminders: reminders)
        resumedPlanning.openCapture(planningTask.id)
        try expect(resumedPlanning.selectedDraft?.planning.priority == .high
            && resumedPlanning.selectedDraft?.planning.deadline == unfinishedDeadline
            && resumedPlanning.selectedDraft?.hasChanges == true,
            "Restart recovers unfinished planning after task completion without committing it")
        try expect(resumedPlanning.newTaskDraft.text == "An unfinished checklist draft"
            && resumedPlanning.newTaskDraft.planning.checklist == [unfinishedStep]
            && !resumedPlanning.newTaskDraft.planning.isValid && resumedPlanning.draftPersistenceError == nil
            && !store.captures.contains { $0.originalText == "An unfinished checklist draft" },
            "Restart preserves an incomplete invalid checklist as an editable draft, not a committed capture")
        resumedPlanning.openNewTask()
        resumedPlanning.performSearchCommand(); resumedPlanning.query = "revised"
        resumedPlanning.openCapture(feedback.id); resumedPlanning.back(); resumedPlanning.back()
        try expect(resumedPlanning.route == .newTask && resumedPlanning.newTaskDraft.planning.checklist == [unfinishedStep]
            && resumedPlanning.selectedCapture?.id == planningTask.id,
            "Inspecting search results returns to an unfinished task composer with its checklist and originating task intact")
        resumedPlanning.back()
        resumedPlanning.openNewNote(); resumedPlanning.newNoteText = "A note paused for a lookup"
        resumedPlanning.performSearchCommand(); resumedPlanning.back()
        try expect(resumedPlanning.route == .newNote && resumedPlanning.newNoteText == "A note paused for a lookup",
            "A quick lookup returns to the same unfinished note composer")
        let navigation = AppState(store: store, previews: previews, reminders: reminders)
        func openResultFromTask() {
            navigation.openLibrary()
            navigation.openCapture(planningTask.id)
            navigation.selectedDraft?.comment = "Keep this edit while browsing nested search"
            navigation.performSearchCommand()
            navigation.openCapture(feedback.id)
        }
        for useTrash in [false, true] {
            openResultFromTask()
            if useTrash { navigation.showTrash() } else { navigation.showSettings() }
            navigation.performSearchCommand(); navigation.back()
            try expect(navigation.route == .detail && navigation.selectedCapture?.id == planningTask.id
                && navigation.selectedDraft?.comment == "Keep this edit while browsing nested search"
                && navigation.selectedDraft?.hasChanges == true,
                "Search from an auxiliary page over a result resumes the original task and dirty draft")
            navigation.back()
            try expect(navigation.route == .library, "Nested auxiliary search retains the original task's back destination without a loop")
        }
        for useNote in [false, true] {
            openResultFromTask()
            if useNote { navigation.openNewNote(); navigation.newNoteText = "Keep the nested note draft" }
            else { navigation.openNewTask(); navigation.newTaskDraft.text = "Keep the nested task draft" }
            navigation.performSearchCommand(); navigation.back()
            try expect(navigation.route == .detail && navigation.selectedCapture?.id == planningTask.id
                && (useNote ? navigation.newNoteText == "Keep the nested note draft"
                    : navigation.newTaskDraft.text == "Keep the nested task draft"),
                "Search from a composer over a result resumes the original task while preserving its composer draft")
            navigation.back()
            try expect(navigation.route == .library, "Nested composer search cannot cycle back into its old search session")
        }
        navigation.showSettings(); navigation.showTrash(); navigation.showSettings(); navigation.back()
        try expect(navigation.route == .trash, "Back retraces the most recently visited auxiliary page")
        navigation.back()
        try expect(navigation.route == .settings, "Back retains the earlier Settings visit")
        navigation.back()
        try expect(navigation.route == .library, "The auxiliary history returns to its original library")
        navigation.openCapture(planningTask.id)
        let navigationTaskDraft = navigation.selectedDraft!
        navigation.showTrash(); navigation.showSettings(); navigation.showTrash(); navigation.back()
        try expect(navigation.route == .settings, "Task auxiliary history retraces Settings")
        navigation.back()
        try expect(navigation.route == .trash, "Task auxiliary history retraces Recently Deleted")
        navigation.back()
        try expect(navigation.route == .detail && navigation.selectedCapture?.id == planningTask.id,
            "The auxiliary history returns to its original task")
        try expect(navigation.selectedDraft === navigationTaskDraft && navigationTaskDraft.hasChanges,
            "Retracing auxiliary pages preserves the same dirty task draft")
        for useTrash in [false, true] {
            navigation.openLibrary(); navigation.performSearchCommand()
            if useTrash { navigation.showTrash() } else { navigation.showSettings() }
            navigation.performSearchCommand(); navigation.back()
            try expect(navigation.route == .library,
                "Search opened directly from an auxiliary page over Search returns to the original library")
        }
        for useNote in [false, true] {
            navigation.openLibrary(); navigation.performSearchCommand()
            if useNote { navigation.openNewNote() } else { navigation.openNewTask() }
            navigation.performSearchCommand(); navigation.back()
            try expect(navigation.route == .library,
                "Search opened directly from a composer over Search returns to the original library")
        }
        for composerFirst in [false, true] {
            openResultFromTask()
            if composerFirst { navigation.openNewTask(); navigation.showSettings() }
            else { navigation.showSettings(); navigation.openNewTask() }
            navigation.performSearchCommand(); navigation.back()
            try expect(navigation.route == .detail && navigation.selectedCapture?.id == planningTask.id,
                "A composer and Settings layered over a search result still resume the original task")
            navigation.back()
            try expect(navigation.route == .library, "A nested return-route chain leaves search without cycling")
        }
        navigation.openLibrary(); navigation.showSettings(); navigation.openNewTask(); navigation.showSettings(); navigation.back()
        try expect(navigation.route == .newTask, "Settings retraces the task composer that opened it")
        navigation.back()
        try expect(navigation.route == .settings, "The task composer retains its preceding Settings visit")
        navigation.back()
        try expect(navigation.route == .library, "Composer and auxiliary history returns to Library")
        navigation.openNewTask(); navigation.showSettings(); navigation.openNewNote(); navigation.back()
        try expect(navigation.route == .settings, "Note composer retraces its preceding Settings visit")
        navigation.back()
        try expect(navigation.route == .newTask, "Switching composers retains the earlier task composer visit")
        navigation.back()
        try expect(navigation.route == .library, "Both composer visits return to the original work destination")
        navigation.openNewTask(); navigation.openNewNote(); navigation.back()
        try expect(navigation.route == .newTask, "Back from Note retraces the visited Task composer")
        navigation.back()
        try expect(navigation.route == .library, "Composer history reaches Library without a self-return loop")
        navigation.openCapture(planningTask.id); navigation.showSettings(); navigation.openCapture(feedback.id); navigation.back()
        try expect(navigation.route == .settings, "A capture opened through Settings returns to that visited page")
        navigation.back()
        try expect(navigation.route == .detail && navigation.selectedCapture?.id == planningTask.id
            && navigation.selectedDraft === navigationTaskDraft && navigationTaskDraft.hasChanges,
            "Back restores the original task and its same unfinished draft")
        navigation.back()
        try expect(navigation.route == .library, "The capture and Settings history returns to its original Library")
        navigation.openNewTask(); navigation.newTaskDraft.text = "Original composer before a lookup"
        navigation.performSearchCommand(); navigation.openCapture(feedback.id)
        navigation.openNewNote(); navigation.newNoteText = "New idea during the lookup"
        navigation.performSearchCommand(); navigation.back()
        try expect(navigation.route == .newTask && navigation.newTaskDraft.text == "Original composer before a lookup"
            && navigation.newNoteText == "New idea during the lookup",
            "Search restores its original composer and retains an additional composer draft opened while browsing")
        navigation.back()
        try expect(navigation.route == .library, "Search restores the original creation return slot after result navigation replaces it")
        navigation.showSettings(); navigation.performSearchCommand(); navigation.openCapture(feedback.id)
        navigation.showTrash(); navigation.performSearchCommand(); navigation.back()
        try expect(navigation.route == .settings, "An auxiliary page opened while browsing does not replace the original search return page")
        navigation.back()
        try expect(navigation.route == .library, "Search restores the original auxiliary return slot after result navigation replaces it")
        // Fresh composers follow the visible shared project; authored drafts
        // keep that destination. Use an independent archive for recovery.
        let composerStore = try CaptureStore(root: root.appendingPathComponent("ComposerDestinations"))
        let composerPreviews = PreviewService(store: composerStore, defaults: preferences)
        defer { composerPreviews.shutdown() }
        let composerReminders = ReminderService(store: composerStore, client: FoundationNotifications())
        let composer = AppState(store: composerStore, previews: composerPreviews, reminders: composerReminders)
        composer.libraryProject = "Client Amber"; composer.openLibrary(); composer.openInbox()
        composer.openNewTask(); composer.newTaskDraft.text = "An Amber Inbox task"
        try expect(composer.newTaskProject == "Client Amber", "Inbox task composer follows the visible shared project")
        composer.saveNewTask()
        try expect(composerStore.captures.first?.projectName == "Client Amber" && composer.route == .inbox,
            "Inbox task saves to its visible project and returns to Inbox")
        composer.openNewNote(); composer.newNoteText = "An Amber Inbox note"
        try expect(composer.newNoteProject == "Client Amber", "Inbox note composer follows the visible shared project")
        composer.saveNewNote()
        try expect(composerStore.captures.first { $0.originalText == "An Amber Inbox note" }?.projectName == "Client Amber",
            "Inbox note saves to the project shown in the shared header")
        composer.openLibrary(); composer.openNewNote(); composer.newNoteText = "Amber draft"
        composer.back(); composer.libraryProject = "Client Blue"; composer.openNewNote()
        try expect(composer.newNoteProject == "Client Amber", "Returning to an unfinished note cannot retarget its project")
        composer.newNoteText = ""; composer.openNewNote()
        try expect(composer.newNoteProject == "Client Amber", "An empty intermediate edit or repeated New note action keeps the open draft's destination")
        composer.newNoteText = "Amber draft"
        try expect(composer.newNoteProject == "Client Amber", "Replacing an entire note after browsing another project cannot retarget it")
        composer.openNewTask(); composer.newTaskDraft.text = "Blue draft"
        try expect(composer.newTaskProject == "Client Blue", "A separate task composer freezes its own project")
        composer.openInbox(); composer.openNewTask()
        try expect(composer.newTaskProject == "Client Blue", "Returning to an unfinished task from Inbox preserves its destination")
        composer.persistDrafts()
        let recoveredComposer = AppState(store: composerStore, previews: composerPreviews, reminders: composerReminders)
        try expect(recoveredComposer.newNoteProject == "Client Amber" && recoveredComposer.newTaskProject == "Client Blue",
            "Restart restores independent note and task destinations")
        recoveredComposer.libraryProject = "Client Green"
        recoveredComposer.openNewNote(); recoveredComposer.saveNewNote()
        recoveredComposer.openNewTask(); recoveredComposer.saveNewTask()
        try expect(composerStore.captures.first { $0.originalText == "Amber draft" }?.projectName == "Client Amber"
            && composerStore.captures.first { $0.originalText == "Blue draft" }?.projectName == "Client Blue",
            "Recovered drafts save to their original projects after navigation changes")
        recoveredComposer.showReminders(); recoveredComposer.openNewNote()
        recoveredComposer.newNoteText = "Cancel this project note"; recoveredComposer.cancelNewNote()
        recoveredComposer.openInbox()
        try expect(recoveredComposer.navigateProject(nil, unfiledOnly: true), "The fresh Inbox note explicitly selects Unfiled")
        recoveredComposer.openNewNote()
        try expect(recoveredComposer.newNoteProject == nil, "Cancel clears the former note destination before a fresh Unfiled composer")
        try expect(recoveredComposer.navigateProject("Client Green"), "Tasks explicitly restores its named shared project")
        recoveredComposer.showReminders(); recoveredComposer.openNewTask()
        try expect(recoveredComposer.newTaskProject == "Client Green", "Today uses its visible selected project for a fresh task")
        recoveredComposer.newTaskDraft.text = "Canceled"; recoveredComposer.cancelNewTask()
        recoveredComposer.openInbox()
        try expect(recoveredComposer.navigateProject(nil, unfiledOnly: true), "The fresh Inbox task explicitly selects Unfiled")
        recoveredComposer.openNewTask()
        try expect(recoveredComposer.newTaskProject == nil, "Cancel clears the former task destination before a fresh Unfiled composer")
        recoveredComposer.newTaskDraft.text = "Inbox recovery"
        recoveredComposer.newNoteText = "Inbox inline recovery"
        try expect(recoveredComposer.navigateProject("Client Green"), "Browsing changes to a named project after both Unfiled drafts are authored")
        try expect(recoveredComposer.newTaskProject == nil && recoveredComposer.newNoteProject == nil,
            "Changing the shared project cannot retarget authored Unfiled task or note drafts")
        recoveredComposer.persistDrafts()
        let recoveredInbox = AppState(store: composerStore, previews: composerPreviews, reminders: composerReminders)
        try expect(recoveredInbox.newNoteProject == nil && recoveredInbox.newTaskProject == nil
            && recoveredInbox.libraryProject == "Client Green",
            "Explicit Unfiled Inbox destinations survive restart despite a different saved shared project")
        var legacyDraft = DraftArchiveSnapshot()
        legacyDraft.note = "Legacy note"; legacyDraft.task.text = "Legacy task"
        try DraftArchive(root: composerStore.root).save(legacyDraft)
        let migratedComposer = AppState(store: composerStore, previews: composerPreviews, reminders: composerReminders)
        try expect(migratedComposer.newNoteProject == "Client Green" && migratedComposer.newTaskProject == "Client Green",
            "Version-one drafts without destination metadata preserve their former selected-project behavior")
        migratedComposer.libraryProject = "Client Blue"
        try expect(migratedComposer.quickCaptureProject == "Client Green"
            && migratedComposer.quickCapturePlaceholder == "An Idea/Task for Client Green",
            "The Captions composer discloses a recovered legacy draft's frozen project instead of the newly selected project")

        // Exercise the task project's explicit override independently of the
        // shared browsing scope, including a choice made before typing.
        let choiceStore = try CaptureStore(root: root.appendingPathComponent("ExplicitTaskDestinations"))
        let choicePreviews = PreviewService(store: choiceStore, defaults: preferences)
        defer { choicePreviews.shutdown() }
        let choiceReminders = ReminderService(store: choiceStore, client: FoundationNotifications())
        var chooser = AppState(store: choiceStore, previews: choicePreviews, reminders: choiceReminders)
        let choiceA = "Fictional task default", choiceB = "Fictional chosen destination", choiceC = "Fictional later scope"
        for project in [choiceA, choiceB, choiceC] {
            try chooser.workspace.createProject(name: project, colorHex: WorkspaceStore.defaultProjectColorHex)
        }
        for origin in [BoardRoute.library, .reminders, .inbox, .daily, .weekly] {
            chooser.libraryProject = choiceA; chooser.route = origin
            chooser.openNewTask()
            try expect(chooser.newTaskProject == choiceA,
                "A fresh task from \(origin) starts in the current project")
            try chooser.chooseNewTaskProject(choiceB)
            try expect(chooser.newTaskProject == choiceB && chooser.libraryProject == choiceA
                && chooser.workspace.selectedProject == choiceA && chooser.route == .newTask,
                "Choosing the task destination overrides its default without changing \(origin)'s browsing scope")
            let text = "Explicit destination from \(origin)"
            chooser.newTaskDraft.text = text; chooser.saveNewTask()
            try expect(choiceStore.captures.contains { $0.isTask && $0.originalText == text && $0.projectName == choiceB }
                && chooser.route == origin && !chooser.newTaskDraft.hasChanges,
                "The task commits to its explicit project and returns to \(origin)")
        }
        chooser.route = .library; chooser.performSearchCommand(); chooser.query = "fictional scope query"
        chooser.selectSearchProject(choiceB); chooser.openNewTask()
        try expect(chooser.newTaskProject == choiceB && chooser.libraryProject == choiceA,
            "A fresh task defaults to the visible Search project without borrowing the hidden library project")
        try chooser.chooseNewTaskProject(choiceC)
        try expect(chooser.newTaskProject == choiceC && chooser.searchProject == choiceB
            && chooser.libraryProject == choiceA && chooser.query == "fictional scope query",
            "The task's explicit project overrides Search while preserving the query and both browsing scopes")
        chooser.newTaskDraft.text = "Follow up from scoped search"; chooser.saveNewTask()
        try expect(choiceStore.captures.contains { $0.originalText == "Follow up from scoped search" && $0.projectName == choiceC }
            && chooser.route == .search && chooser.searchProject == choiceB,
            "Saving a project-overridden Search task preserves the chosen project and returns to Search")

        chooser.route = .library; chooser.libraryProject = choiceA; chooser.openNewTask()
        try chooser.chooseNewTaskProject(choiceB)
        chooser.showSettings(); chooser.libraryProject = choiceC; chooser.back(); chooser.openNewTask()
        try expect(chooser.newTaskDraft.text.isEmpty && chooser.newTaskProject == choiceB
            && chooser.newTaskDraft.hasChanges,
            "A project choice made before typing survives Settings, shared project changes and repeated Plus")
        // Back restores its saved browsing scope. Deliberately choose a new
        // scope through navigation before testing independent draft recovery.
        try expect(chooser.navigateProject(choiceC) && chooser.libraryProject == choiceC
            && chooser.newTaskProject == choiceB,
            "A separate browsing-project change leaves the explicit task destination intact")
        chooser.persistDrafts()
        chooser = AppState(store: choiceStore, previews: choicePreviews, reminders: choiceReminders)
        chooser.openNewTask()
        try expect(chooser.newTaskDraft.text.isEmpty && chooser.newTaskProject == choiceB
            && chooser.libraryProject == choiceC && chooser.newTaskDraft.hasChanges,
            "Restart retains a destination-only task draft independently of the current project")
        chooser.newTaskDraft.text = "Destination chosen before typing"; chooser.saveNewTask()
        try expect(choiceStore.captures.contains { $0.originalText == "Destination chosen before typing" && $0.projectName == choiceB },
            "The recovered destination-only choice remains authoritative when the task is finally written")

        chooser.route = .library; chooser.libraryProject = choiceC; chooser.openNewTask()
        try chooser.chooseNewTaskProject(nil)
        chooser.openInbox(); chooser.openNewTask(); chooser.persistDrafts()
        chooser = AppState(store: choiceStore, previews: choicePreviews, reminders: choiceReminders)
        chooser.openNewTask()
        try expect(chooser.newTaskDraft.destination != nil && chooser.newTaskProject == nil
            && chooser.libraryProject == choiceC && chooser.newTaskDraft.hasChanges,
            "An explicit Unfiled choice survives reopen and restart without falling back to the named shared project")
        chooser.newTaskDraft.text = "Explicitly unfiled follow-up"; chooser.saveNewTask()
        let unfiledTask = choiceStore.captures.first { $0.originalText == "Explicitly unfiled follow-up" }
        try expect(unfiledTask != nil && unfiledTask?.projectName == nil,
            "The explicit Unfiled override commits without an invisible project assignment")

        chooser.route = .library; chooser.openNewTask(); try chooser.chooseNewTaskProject(choiceB)
        chooser.cancelNewTask(); chooser.persistDrafts()
        chooser = AppState(store: choiceStore, previews: choicePreviews, reminders: choiceReminders)
        try expect(!chooser.newTaskDraft.hasChanges && chooser.newTaskDraft.destination == nil,
            "Cancel clears a destination-only choice durably")
        chooser.route = .library; chooser.openNewTask()
        try expect(chooser.newTaskProject == choiceC,
            "A fresh task after cancellation follows the current project again")
        chooser.saveNewTask()
        try expect(chooser.newTaskDraft.validationFailed, "An empty task remains a visible validation error")
        try chooser.chooseNewTaskProject(choiceA)
        try expect(chooser.newTaskProject == choiceA && chooser.newTaskDraft.text.isEmpty,
            "The project dropdown remains usable while task text still needs correction")
        chooser.cancelNewTask()

        chooser.route = .library; chooser.openNewTask(); try chooser.chooseNewTaskProject(choiceB)
        _ = try await chooser.manageProject(name: choiceB, action: .archive)
        try expect(chooser.newTaskProject == choiceB && chooser.newTaskDraft.hasChanges
            && chooser.newTaskDraft.text.isEmpty,
            "Archiving preserves the explicit project choice of a destination-only task draft")
        var rejectedArchivedChoice = false
        do { try chooser.chooseNewTaskProject(choiceB) } catch { rejectedArchivedChoice = true }
        try expect(rejectedArchivedChoice && chooser.newTaskProject == choiceB,
            "Choosing an archived project is rejected without replacing the retained draft destination")
        _ = try await chooser.manageProject(name: choiceB, action: .restore)
        try expect(chooser.newTaskProject == choiceB && chooser.newTaskDraft.hasChanges,
            "Restoring the project preserves the destination-only draft")
        _ = try await chooser.manageProject(name: choiceB, action: .delete)
        try expect(chooser.newTaskDraft.destination != nil && chooser.newTaskProject == nil
            && chooser.newTaskDraft.hasChanges,
            "Deleting the chosen project remaps its retained task draft explicitly to Unfiled")
        chooser.persistDrafts()
        chooser = AppState(store: choiceStore, previews: choicePreviews, reminders: choiceReminders)
        chooser.openNewTask()
        try expect(chooser.newTaskDraft.destination != nil && chooser.newTaskProject == nil
            && chooser.newTaskDraft.hasChanges,
            "The deletion-remapped destination survives restart without adopting an unrelated project")
        chooser.cancelNewTask()

        // Inline and standalone Captions composers follow the shared project
        // for fresh drafts while preserving an authored draft's destination.
        let inlineStore = try CaptureStore(root: root.appendingPathComponent("InlineComposerDestinations"))
        let inlinePreviews = PreviewService(store: inlineStore, defaults: preferences)
        defer { inlinePreviews.shutdown() }
        let inlineReminders = ReminderService(store: inlineStore, client: FoundationNotifications())
        let inline = AppState(store: inlineStore, previews: inlinePreviews, reminders: inlineReminders)
        inline.libraryProject = "Client Green"
        try expect(inline.route == .inbox && inline.newNoteText.isEmpty && inline.newNoteProject == nil
            && inline.quickCaptureProject == "Client Green"
            && inline.quickCapturePlaceholder == "An Idea/Task for Client Green",
            "A fresh inline Captions input names its selected Projects destination before typing")
        inline.newNoteText = "Green inline idea"
        inline.libraryProject = "Client Blue"
        try expect(inline.newNoteProject == "Client Green" && inline.quickCaptureProject == "Client Green"
            && inline.quickCapturePlaceholder == "An Idea/Task for Client Green",
            "Typing an inline idea freezes its advertised project when another project is selected")
        inline.newNoteText = ""
        try expect(inline.quickCaptureProject == "Client Green"
            && inline.quickCapturePlaceholder == "An Idea/Task for Client Green",
            "Replacing all inline text keeps the draft's original project visible during the empty edit")
        inline.newNoteText = "Green inline idea"
        inline.persistDrafts()
        let recoveredInline = AppState(store: inlineStore, previews: inlinePreviews, reminders: inlineReminders)
        try expect(recoveredInline.libraryProject == "Client Blue" && recoveredInline.newNoteProject == "Client Green"
            && recoveredInline.quickCaptureProject == "Client Green"
            && recoveredInline.quickCapturePlaceholder == "An Idea/Task for Client Green",
            "Restart restores the inline draft and its advertised destination independently of the selected project")
        recoveredInline.saveNewNote()
        try expect(inlineStore.captures.first { $0.originalText == "Green inline idea" }?.projectName == "Client Green",
            "A recovered inline idea commits to the project advertised when typing began")
        try expect(recoveredInline.newNoteText.isEmpty && recoveredInline.quickCaptureProject == "Client Blue"
            && recoveredInline.quickCapturePlaceholder == "An Idea/Task for Client Blue",
            "Saving clears the inline draft so the next placeholder follows the selected project")
        recoveredInline.newNoteText = "Blue inline draft"
        recoveredInline.libraryProject = "Client Amber"
        recoveredInline.clearNewNoteDraft()
        try expect(recoveredInline.newNoteText.isEmpty && recoveredInline.quickCaptureProject == "Client Amber"
            && recoveredInline.quickCapturePlaceholder == "An Idea/Task for Client Amber",
            "Explicitly clearing an inline draft lets the next idea use the current project")
        recoveredInline.newNoteText = "Amber inline draft"
        try expect(recoveredInline.newNoteProject == "Client Amber",
            "The next inline draft freezes the newly disclosed project after clearing")

        var unfiledDraft = DraftArchiveSnapshot()
        unfiledDraft.note = "Explicit unfiled inline recovery"
        unfiledDraft.noteDestination = ComposerDestination(projectName: nil)
        try DraftArchive(root: inlineStore.root).save(unfiledDraft)
        let unfiledInline = AppState(store: inlineStore, previews: inlinePreviews, reminders: inlineReminders)
        try expect(unfiledInline.libraryProject == "Client Amber" && unfiledInline.quickCaptureProject == nil
            && unfiledInline.quickCapturePlaceholder == "An Idea/Task for Unfiled",
            "An explicitly unfiled recovered draft remains visibly unfiled despite a selected project")
        unfiledInline.libraryProject = "Client Blue"
        unfiledInline.newNoteText += " — continued"
        try expect(unfiledInline.quickCaptureProject == nil && unfiledInline.newNoteProject == nil,
            "Continuing an explicitly unfiled draft cannot silently retarget it to the selected project")
        unfiledInline.saveNewNote()
        let savedUnfiledInline = inlineStore.captures.first {
            $0.originalText == "Explicit unfiled inline recovery — continued"
        }
        try expect(savedUnfiledInline != nil && savedUnfiledInline?.projectName == nil,
            "The explicit unfiled recovery commits without a hidden project assignment")

        var emptyDraft = DraftArchiveSnapshot()
        emptyDraft.noteDestination = ComposerDestination(projectName: "Client Green")
        try DraftArchive(root: inlineStore.root).save(emptyDraft)
        let recoveredEmptyInline = AppState(store: inlineStore, previews: inlinePreviews, reminders: inlineReminders)
        try expect(recoveredEmptyInline.newNoteText.isEmpty && recoveredEmptyInline.newNoteProject == nil
            && recoveredEmptyInline.quickCaptureProject == "Client Blue"
            && recoveredEmptyInline.quickCapturePlaceholder == "An Idea/Task for Client Blue",
            "Recovery discards an empty note's stale destination so a fresh inline input names the current project")
        recoveredEmptyInline.libraryProject = "Client Amber"
        try expect(recoveredEmptyInline.quickCaptureProject == "Client Amber",
            "An empty recovered composer follows project selection until typing begins")
        recoveredEmptyInline.newNoteText = "A fresh idea after empty recovery"
        recoveredEmptyInline.libraryProject = "Client Green"
        try expect(recoveredEmptyInline.newNoteProject == "Client Amber"
            && recoveredEmptyInline.quickCaptureProject == "Client Amber",
            "The first text after empty recovery freezes the project shown by the fresh placeholder")
        let broken = root.appendingPathComponent("CorruptDrafts")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        let corruptData = Data("invalid preserved data".utf8)
        try corruptData.write(to: broken.appendingPathComponent("Drafts.json"))
        let recovery = DraftArchive(root: broken)
        try expect(recovery.load() == nil && recovery.recoveryError != nil, "Corrupt recovery data is reported")
        do { try recovery.save(DraftArchiveSnapshot()); throw NSError(domain: "UnexpectedWrite", code: 1) }
        catch { try expect(try Data(contentsOf: broken.appendingPathComponent("Drafts.json")) == corruptData, "Invalid draft file is never overwritten") }
        print("PASS: \(checks) connected product foundation checks")
    }
}
