import AppKit
import Darwin
import Foundation

@MainActor private final class WindowDraftReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { throw WindowDraftDurabilityTests.failure("No real notification permission in this fixture") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { throw WindowDraftDurabilityTests.failure("No reminders should be scheduled") }
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

/// Hidden native controllers and marked temporary archives only. Crash children
/// terminate themselves; cleanup reaps only Process handles created here.
@main @MainActor final class WindowDraftDurabilityTests: NSObject, NSApplicationDelegate {
    private static let files = FileManager.default
    private static let modes = ["pending-drag", "pending-resize", "save-note", "save-task", "save-detail",
                                "cancel-note", "cancel-task"]
    private static let project = "Fictional draft source"
    private static let otherProject = "Fictional unrelated destination"
    private static let noteText = "  Immediate note\nעברית 日本語 📝\n  "
    private static let taskText = "  Unfinished new task\n  "
    private static let detailTitle = String(repeating: "t", count: 2_001)
    private static let detailComment = "  Unfinished aggregate comment\n"
    private static let reply = "Unposted comment edit with exact trailing spaces  "
    private static let pendingStep = "  " + String(repeating: "x", count: 501) + "\n"
    private static let pendingNote = "  Project note rejected by its save\n📝  "
    private static let savedNote = "New note committed before the abrupt exit"
    private static let savedTask = "New task committed before the abrupt exit"
    private static let savedStep = "One committed checklist step"
    private static var checks = 0
    private var result: Int32 = 1

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "WindowDraftDurabilityTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw failure(message) }
    }
    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private static func records(_ store: CaptureStore) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: (store.captures + store.trashedCaptures).map {
            ($0.id.uuidString, try encoded(CaptureSnapshot($0)))
        })
    }
    private struct Baseline: Codable {
        let taskID: UUID
        let commentID: UUID
        let records: [String: Data]
        let workspace: Data
        let originalPath: String
        let originalBytes: Data
    }
    private struct FileVersion: Equatable {
        let inode: UInt64
        let modified: Date
        let bytes: Data
        init(_ url: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let inode = attributes[.systemFileNumber] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else {
                throw WindowDraftDurabilityTests.failure("Missing fixture file identity")
            }
            self.inode = inode.uint64Value; self.modified = modified
            bytes = try Data(contentsOf: url)
        }
    }

    @MainActor private final class Context {
        let store: CaptureStore
        let state: AppState
        let previews: PreviewService
        let auto: AutoCaptureService
        let controller: CornerController
        init(root: URL, defaults: UserDefaults) throws {
            store = try CaptureStore(root: root, repairArchiveOnOpen: false)
            previews = PreviewService(store: store, defaults: defaults)
            let input = InputService(store: store, stagingRoot: root.appendingPathComponent("OwnedStaging"))
            auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: input,
                pasteboardProvider: { fatalError("Window draft QA must never read the general clipboard") },
                sourceApplicationProvider: { nil })
            state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: WindowDraftReminderClient()),
                robotPlacement: RobotPlacementSettings(defaults: defaults), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Window draft QA must never write the general clipboard") }),
                quickAccessSettings: QuickAccessSettings(defaults: defaults),
                workspaceZoom: WorkspaceZoomSettings(defaults: defaults), manualInput: input,
                folderOpener: { _ in fatalError("Window draft QA must never open another app") })
            controller = CornerController(state: state, input: input, placementDefaults: defaults,
                theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
                animateRobotTransitions: false, robotReduceMotion: { true })
            controller.startWindowObservation()
            controller.board.sharingType = .none
            controller.bin.sharingType = .none
        }
        func stop() {
            controller.shutdown(); auto.shutdown(); previews.shutdown()
            state.clipboardRetention.shutdown(); state.focusSessions.shutdown()
            state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
        }
        func begin(_ resize: Bool) throws {
            if resize {
                guard let begin = controller.appFrame.onResizeStarted else {
                    throw WindowDraftDurabilityTests.failure("Missing real native resize callback")
                }
                begin()
            } else { controller.beginBoardDrag(pointer: .zero) }
        }
        func finish(_ resize: Bool) {
            if resize { controller.finishBoardResize() }
            else { controller.finishBoardDragIfReleased(pressedMouseButtons: 0, pointer: .zero) }
        }
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = WindowDraftDurabilityTests()
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await Self.run(); result = 0 }
            catch { fputs("Window draft durability QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: WindowDraftDurabilityTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func suite(_ token: String, _ mode: String) -> String { "DaBin.WindowDraftDurability.\(token).\(mode)" }
    private static func defaults(_ token: String, _ mode: String) throws -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: suite(token, mode)) else { throw failure("Missing isolated preferences") }
        defaults.set(false, forKey: AutoCaptureSettings.clipboardEnabledKey)
        defaults.set(false, forKey: AutoCaptureSettings.screenshotsEnabledKey)
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        return defaults
    }
    private static func validateOwner(_ root: URL, token: String) throws {
        let temporary = files.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let checked = root.standardizedFileURL.resolvingSymlinksInPath()
        let attributes = try files.attributesOfItem(atPath: root.path)
        let marker = checked.appendingPathComponent(".window-draft-owner")
        let markerAttributes = try files.attributesOfItem(atPath: marker.path)
        guard UUID(uuidString: token) != nil, checked.deletingLastPathComponent() == temporary,
              checked.lastPathComponent == "DaBinWindowDraftDurability-" + token,
              attributes[.type] as? FileAttributeType == .typeDirectory,
              markerAttributes[.type] as? FileAttributeType == .typeRegular,
              try String(contentsOf: marker, encoding: .utf8) == token else { throw failure("Refusing an unowned crash fixture") }
    }
    private static func baseline(_ root: URL, mode: String) throws -> Baseline {
        try JSONDecoder().decode(Baseline.self, from: Data(contentsOf: root.appendingPathComponent(mode + "/baseline.json")))
    }
    private static func prepare(_ root: URL, mode: String) async throws {
        let folder = root.appendingPathComponent(mode)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let archive = folder.appendingPathComponent("Archive")
        let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let workspace = WorkspaceStore(root: archive)
        try workspace.setScratchpad(text: "Committed project note remains exact", project: project)
        try workspace.createProject(name: otherProject, colorHex: "7568D8")
        workspace.selectedProject = project
        let task = try store.createTask(text: "Committed task remains exact", projectName: project)
        _ = try store.appendComment(task, text: "Committed comment remains exact")
        workspace.selectedCaptureID = task.id
        _ = try store.createNote(text: "Unrelated committed sentinel remains exact", projectName: otherProject)
        let bytes = Data((0..<8_192).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 9) })
        let source = folder.appendingPathComponent("Source.bin")
        try bytes.write(to: source, options: .withoutOverwriting)
        let original = try await store.importFile(source, parentTask: task)
        guard let path = original.attachmentRelativePath, let commentID = task.commentThread.first?.id else {
            throw failure("Incomplete synthetic baseline")
        }
        let data = Baseline(taskID: task.id, commentID: commentID, records: try records(store),
            workspace: try encoded(workspace.snapshot), originalPath: path, originalBytes: bytes)
        try encoded(data).write(to: folder.appendingPathComponent("baseline.json"), options: .withoutOverwriting)
    }

    private static func editPending(_ context: Context, baseline: Baseline, finalRoute: BoardRoute = .detail) throws {
        let state = context.state
        state.openLibrary()
        state.openNewNote()
        state.newNoteText = noteText
        try expect(state.route == .newNote && state.newNoteProject == project,
            "The real project note composer owns the intended destination before the crash")
        state.openCapture(baseline.taskID)
        guard let detail = state.selectedDraft else { throw failure("Missing observed detail draft") }
        // Choose the actual cancel-button route before introducing invalid
        // concurrent drafts; no navigation bypass is needed by the fixture.
        if finalRoute == .newNote { state.openNewNote() }
        else if finalRoute == .newTask { state.openNewTask() }
        try expect(state.route == finalRoute, "The fixture reaches its intended live editing route")
        state.newTaskDraft.destination = ComposerDestination(projectName: otherProject)
        state.newTaskDraft.text = taskText
        state.newTaskDraft.pendingChecklistText = pendingStep
        state.newTaskDraft.reminderEnabled = true; state.newTaskDraft.reminderMode = .countdown
        state.newTaskDraft.countdownHours = 0; state.newTaskDraft.countdownMinutes = 0
        state.newTaskDraft.validationFailed = true
        detail.title = detailTitle; detail.comment = detailComment
        detail.commentComposer = reply; detail.editingCommentID = baseline.commentID
        detail.pendingChecklistText = pendingStep
        state.workspace.failureInjector = { throw failure("Synthetic workspace write failure") }
        var failed = false
        do { try state.workspace.setScratchpad(text: pendingNote, project: project) } catch { failed = true }
        state.workspace.failureInjector = nil
        try expect(failed && state.workspace.pendingScratchpads[WorkspaceSnapshot.projectKey(project)] == pendingNote,
            "A failed project-note save keeps its exact pending text before the gesture")
    }

    private static func crash(_ root: URL, token: String, mode: String) throws -> Never {
        let baseline = try baseline(root, mode: mode)
        let context = try Context(root: root.appendingPathComponent(mode + "/Archive"), defaults: defaults(token, mode))
        let state = context.state
        switch mode {
        case "pending-drag", "pending-resize":
            // No await, run-loop pumping or explicit persistDrafts between the
            // live mutations and the real native interaction entry point.
            try editPending(context, baseline: baseline)
            try context.begin(mode == "pending-resize")
        case "save-note":
            state.newNoteText = savedNote
            state.persistDrafts() // Prior editing session's durable recovery file.
            try expect(state.draftPersistenceError == nil, "The pre-save note draft is durable")
            state.saveNewNote()
            try expect(state.newNoteText.isEmpty, "The note save succeeded before the crash")
        case "save-task":
            state.newTaskDraft.text = savedTask
            state.newTaskDraft.destination = ComposerDestination(projectName: otherProject)
            state.newTaskDraft.pendingChecklistText = savedStep
            state.persistDrafts()
            try expect(state.draftPersistenceError == nil, "The pre-save task draft is durable")
            state.saveNewTask()
            try expect(!state.newTaskDraft.hasChanges, "The task save succeeded before the crash")
        case "save-detail":
            state.openCapture(baseline.taskID)
            guard let capture = state.selectedCapture, let draft = state.selectedDraft else { throw failure("Missing detail save fixture") }
            draft.title = "Saved detail title"; draft.pendingChecklistText = savedStep
            state.persistDrafts()
            try expect(state.draftPersistenceError == nil, "The pre-save detail draft is durable")
            state.saveDetail(capture: capture, draft: draft)
            try expect(!draft.hasChanges && draft.pendingChecklistText.isEmpty, "The detail save succeeded before the crash")
        case "cancel-note":
            try editPending(context, baseline: baseline, finalRoute: .newNote)
            state.persistDrafts()
            try expect(state.draftPersistenceError == nil, "The pre-cancel note draft is durable")
            state.cancelNewNote()
            try expect(state.newNoteText.isEmpty && state.newNoteProject == nil,
                "Explicit note cancellation clears its live text and destination")
        case "cancel-task":
            try editPending(context, baseline: baseline, finalRoute: .newTask)
            state.persistDrafts()
            try expect(state.draftPersistenceError == nil, "The pre-cancel task draft is durable")
            state.cancelNewTask()
            try expect(!state.newTaskDraft.hasChanges && state.newTaskDraft.destination == nil,
                "Explicit task cancellation clears its live text, invalid checklist and destination")
        default: throw failure("Unknown owned crash boundary")
        }
        // No graceful teardown can mask the durability boundary. The child
        // accepts no PID and can terminate only itself after validating root.
        try Data(mode.utf8).write(to: root.appendingPathComponent(mode + "/checkpoint"), options: .atomic)
        guard Darwin.kill(Darwin.getpid(), SIGKILL) == 0 else { throw failure("Could not terminate owned child") }
        _exit(99)
    }

    private static func verify(_ root: URL, token: String, mode: String) throws {
        let baseline = try baseline(root, mode: mode)
        let archive = root.appendingPathComponent(mode + "/Archive")
        let context = try Context(root: archive, defaults: defaults(token, mode))
        defer { context.stop() }
        let state = context.state
        try expect(state.draftPersistenceError == nil, "The fresh UI owner reads a valid recovery sidecar")
        let current = try records(context.store)
        for (id, data) in baseline.records where !(mode == "save-detail" && id == baseline.taskID.uuidString) {
            try expect(current[id] == data, "Every unrelated committed receipt remains byte-for-byte equal after \(mode)")
        }
        try expect(try Data(contentsOf: archive.appendingPathComponent(baseline.originalPath)) == baseline.originalBytes
            && Data(contentsOf: root.appendingPathComponent(mode + "/Source.bin")) == baseline.originalBytes,
            "The managed original and independent source bytes survive abrupt UI termination")
        try expect(try encoded(state.workspace.snapshot) == baseline.workspace,
            "Committed workspace notes and references are unchanged by crash recovery")
        if mode.hasPrefix("pending-") || mode.hasPrefix("cancel-") {
            try expect(current == baseline.records, "Uncommitted edits never replace saved captures")
            if mode == "cancel-note" {
                try expect(state.newNoteText.isEmpty && state.newNoteProject == nil,
                    "An explicitly canceled note stays cleared after abrupt termination")
            } else {
                try expect(state.newNoteText == noteText && state.newNoteProject == project,
                    "Immediate note text and its destination survive the interaction/crash boundary")
            }
            if mode == "cancel-task" {
                try expect(!state.newTaskDraft.hasChanges && state.newTaskDraft.destination == nil
                    && state.newTaskDraft.pendingChecklistText.isEmpty,
                    "An explicitly canceled task and invalid checklist stay cleared after abrupt termination")
            } else {
                try expect(state.newTaskDraft.text == taskText && state.newTaskProject == otherProject
                    && state.newTaskDraft.pendingChecklistText == pendingStep
                    && state.newTaskDraft.reminderEnabled && state.newTaskDraft.reminderMode == .countdown
                    && state.newTaskDraft.countdownHours == 0 && state.newTaskDraft.countdownMinutes == 0,
                    "Invalid task and checklist drafts retain exact text and their unrelated destination")
            }
            state.openCapture(baseline.taskID)
            guard let draft = state.selectedDraft else { throw failure("Detail recovery did not resolve its parent") }
            try expect(draft.title == detailTitle && draft.comment == detailComment
                && draft.commentComposer == reply && draft.editingCommentID == baseline.commentID
                && draft.pendingChecklistText == pendingStep,
                "Detail, comment-edit identity and invalid checklist drafts survive before debounce")
            try expect(state.workspace.scratchpad(project: project) == pendingNote && state.workspace.hasUnsavedChanges,
                "Failed project-note text recovers separately from the unchanged committed note")
        } else if mode == "save-note" {
            try expect(state.newNoteText.isEmpty && state.newNoteProject == nil,
                "A committed note does not return as an unsaved composer")
            try expect(current.count == baseline.records.count + 1
                && context.store.captures.filter { $0.originalText == savedNote }.count == 1,
                "Exactly one committed note survives")
        } else if mode == "save-task" {
            try expect(!state.newTaskDraft.hasChanges && state.newTaskDraft.destination == nil,
                "A committed task and checklist do not return as an unsaved composer")
            let saved = context.store.captures.filter { $0.title == savedTask }
            try expect(current.count == baseline.records.count + 1 && saved.count == 1
                && saved[0].taskPlanning?.checklist.map(\.text) == [savedStep],
                "The task and one checklist step are committed exactly once")
        } else {
            state.openCapture(baseline.taskID)
            guard let capture = state.selectedCapture, let draft = state.selectedDraft else { throw failure("Missing recovered saved detail") }
            try expect(current.count == baseline.records.count && capture.title == "Saved detail title"
                && capture.taskPlanning?.checklist.map(\.text) == [savedStep],
                "The successful detail commit remains exact")
            try expect(!draft.hasRecoverableEdits && draft.pendingChecklistText.isEmpty,
                "A committed checklist step does not return as pending text")
        }
    }

    private static func noOpAndRetry(_ root: URL, token: String) async throws {
        try files.createDirectory(at: root.appendingPathComponent("no-op"), withIntermediateDirectories: false)
        let context = try Context(root: root.appendingPathComponent("no-op/Archive"), defaults: defaults(token, "no-op"))
        defer { context.stop() }
        let url = context.store.root.appendingPathComponent("Drafts.json")
        for index in 0..<12 { try context.begin(index.isMultiple(of: 2)); context.finish(index.isMultiple(of: 2)) }
        try expect(!files.fileExists(atPath: url.path), "Unchanged native drags/resizes never create an empty draft sidecar")
        context.state.newNoteText = noteText
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        try context.begin(false); context.finish(false)
        try expect(context.state.draftPersistenceError != nil && context.state.newNoteText == noteText,
            "A failed boundary write keeps pending text and reports the existing persistence error")
        try files.removeItem(at: url)
        try context.begin(true); context.finish(true)
        try expect(context.state.draftPersistenceError == nil && DraftArchive(root: context.store.root).load()?.note == noteText,
            "The next resize retries a failed write even without another edit")
        let version = try FileVersion(url)
        for index in 0..<12 { try context.begin(index.isMultiple(of: 2)); context.finish(index.isMultiple(of: 2)) }
        try expect(try FileVersion(url) == version, "Repeated unchanged native interactions do not replace or rewrite Drafts.json")
        try await Task.sleep(for: .milliseconds(300))
        try expect(try FileVersion(url) == version, "An already queued debounce skips the successful gesture flush")
        let pending = ["inbox:": "Fictional recovered workspace text"]
        context.state.workspace.restorePendingScratchpads(pending)
        try context.begin(false); context.finish(false)
        let pendingVersion = try FileVersion(url)
        context.state.workspace.restorePendingScratchpads(pending)
        try context.begin(true); context.finish(true)
        try expect(try FileVersion(url) == pendingVersion,
            "An equal pending-note publication does not dirty an already persisted recovery snapshot")
        try await Task.sleep(for: .milliseconds(300))
        try expect(try FileVersion(url) == pendingVersion,
            "Duplicate pending-note publications do not cause a later debounced rewrite")
    }

    private static func runOwned(_ root: URL, token: String, mode: String, verify: Bool) async throws {
        try validateOwner(root, token: token)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = [verify ? "--verify-window-draft" : "--crash-window-draft", mode, root.path, token]
        let log = root.appendingPathComponent(mode + (verify ? "/verify.log" : "/crash.log"))
        guard files.createFile(atPath: log.path, contents: nil) else { throw failure("Could not create owned child log") }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output; process.standardError = output
        try process.run()
        let deadline = Date().addingTimeInterval(25)
        while process.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        if process.isRunning {
            process.terminate()
            let stopDeadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < stopDeadline { try await Task.sleep(for: .milliseconds(10)) }
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw failure("Owned \(mode) child exceeded its deadline and was reaped")
        }
        process.waitUntilExit()
        let diagnostic = String(data: try Data(contentsOf: log), encoding: .utf8) ?? ""
        if verify {
            try expect(process.terminationReason == .exit && process.terminationStatus == 0
                && diagnostic.contains("COMPLETE: WindowDraftDurabilityTests"),
                "Fresh-process verification completed for \(mode): \(diagnostic.prefix(1_500))")
        } else {
            try expect(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL,
                "Only the owned child dies at its explicit crash boundary: \(diagnostic.prefix(1_500))")
            try expect(try String(contentsOf: root.appendingPathComponent(mode + "/checkpoint"), encoding: .utf8) == mode,
                "The native interaction or successful save reached the requested boundary")
        }
    }

    private static func run() async throws {
        let arguments = CommandLine.arguments
        if arguments.count == 5 {
            let command = arguments[1], mode = arguments[2]
            let root = URL(fileURLWithPath: arguments[3]).standardizedFileURL, token = arguments[4]
            guard modes.contains(mode), ["--crash-window-draft", "--verify-window-draft"].contains(command) else {
                throw failure("Unknown child request")
            }
            try validateOwner(root, token: token)
            if command == "--crash-window-draft" { try crash(root, token: token, mode: mode) }
            try verify(root, token: token, mode: mode)
            return
        }
        guard arguments.count == 1 else { throw failure("Unexpected arguments; refusing arbitrary paths or PIDs") }
        let token = UUID().uuidString
        let root = files.temporaryDirectory.appendingPathComponent("DaBinWindowDraftDurability-" + token).standardizedFileURL
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(token.utf8).write(to: root.appendingPathComponent(".window-draft-owner"), options: .withoutOverwriting)
        defer {
            for mode in modes + ["no-op"] { UserDefaults(suiteName: suite(token, mode))?.removePersistentDomain(forName: suite(token, mode)) }
            try? files.removeItem(at: root)
        }
        for mode in modes {
            try await prepare(root, mode: mode)
            try await runOwned(root, token: token, mode: mode, verify: false)
            try await runOwned(root, token: token, mode: mode, verify: true)
            try await runOwned(root, token: token, mode: mode, verify: true)
        }
        try await noOpAndRetry(root, token: token)
        print("PASS: \(checks) parent checks; 7 owned UI-process SIGKILL boundaries, fresh recovery twice, exact originals/sentinels, failed-write retry and unchanged-interaction no-write checks")
    }
}
