import AppKit
import Combine
import Foundation

private final class ManualPromiseFixture: InputFilePromise {
    private(set) var fileNames: [String] = []
    private let names: [String]
    private var destination: URL?
    private var reader: ((URL, Error?) -> Void)?
    private var queue: OperationQueue?

    init(_ names: [String]) { self.names = names }

    func receive(at destination: URL, operationQueue: OperationQueue,
                 reader: @escaping (URL, Error?) -> Void) {
        self.destination = destination
        self.queue = operationQueue
        self.reader = reader
        fileNames = names
    }

    func deliver(_ index: Int) {
        guard let destination, let reader, let queue else { fatalError("Promise was not requested") }
        let name = names[index]
        queue.addOperation {
            let url = destination.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                try Data(name.utf8).write(to: url)
                reader(url, nil)
            } catch { reader(url, error) }
        }
    }
}

/// Exercise the production robot destination callbacks with a private promise,
/// without activating a window, moving the cursor or reading the system board.
@MainActor private final class ManualRobotDragFixture: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation = NSPoint.zero
    var draggedImageLocation = NSPoint.zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
    func slideDraggedImage(to screenPoint: NSPoint) { }
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() { }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions,
        for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) { }
}

@MainActor private final class ManualReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { fatalError("No system permission in this fixture") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main struct ManualCaptureLifecycleTests {
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ condition: @autoclosure () throws -> Bool,
                                          _ message: String) throws {
        checks += 1
        if try !condition() {
            throw NSError(domain: "ManualCaptureLifecycleTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    @MainActor private static func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(condition(), message)
    }

    @MainActor private static func verifyBoardProjectPromises(root: URL) async throws {
        for scenario in ["browse", "rename", "archive"] {
            let archive = root.appendingPathComponent(scenario)
            let suite = "DaBinBoardProjectPromise.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
            defer { store.cancelArchiveRepair() }
            let promise = ManualPromiseFixture(["\(scenario)-original.fixture"])
            let pasteboard = NSPasteboard(name: .init("DaBin.BoardProjectPromise.\(UUID())"))
            pasteboard.clearContents()
            defer { pasteboard.releaseGlobally() }
            let input = InputService(store: store, promiseTimeout: 0.05, stagingRoot: archive,
                                     promiseReader: { board in board.name == pasteboard.name ? [promise] : [] })
            let previews = PreviewService(store: store, defaults: defaults)
            defer { previews.shutdown() }
            let state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: ManualReminderClient()), manualInput: input)
            defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
            try state.workspace.createProject(name: "Source", colorHex: "556677")
            try state.workspace.createProject(name: "Other", colorHex: "778899")
            state.openDaily(); state.libraryProject = "Source"
            let originalDay = Calendar.current.date(byAdding: .day, value: -4, to: Date())!
            state.selectedDay = originalDay; state.filter = .files
            let acceptedAfter = Date()
            state.pasteClipboard(from: pasteboard)
            try expect(state.isImporting && input.isBusy, "\(scenario): board promise owns the quit/management busy guard")
            var rejected = false
            do { _ = try await state.manageProject(name: "Source", action: .rename("Too early")) }
            catch { rejected = true }
            try expect(rejected && state.libraryProject == "Source", "Active board intake blocks project mutation before writes")
            try await wait("\(scenario): undelivered promise times out") { !state.isImporting }
            try expect(store.captures.isEmpty, "A timeout does not manufacture a project receipt")
            let changedAt = Date()
            let expectedProject: String?
            switch scenario {
            case "browse":
                try expect(state.navigateProject("Other"), "Choose another project after an accepted file promise")
                expectedProject = "Source"
            case "rename":
                _ = try await state.manageProject(name: "Source", action: .rename("Renamed"))
                expectedProject = "Renamed"
            default:
                _ = try await state.manageProject(name: "Source", action: .archive)
                expectedProject = nil
            }
            let retainedProject = state.libraryProject
            promise.deliver(0)
            try await wait("\(scenario): late board promise commits") { store.captures.count == 1 && !state.isImporting }
            let capture = store.captures[0]
            try expect(capture.projectName == expectedProject && capture.capturedAt >= acceptedAfter && capture.capturedAt <= changedAt,
                "\(scenario): late intake keeps its original timestamp and frozen or explicitly remapped destination")
            try expect(state.route == .daily && state.libraryProject == retainedProject
                && state.selectedDay == originalDay && state.filter == .files,
                "\(scenario): late completion cannot reset the newer project view, date or filter")
            guard let original = store.managedURL(for: capture) else {
                throw NSError(domain: "ManualCaptureLifecycleTests", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "The late board promise lost its original"])
            }
            let expectedBytes = Data("\(scenario)-original.fixture".utf8)
            try expect(try Data(contentsOf: original) == expectedBytes, "Late project intake preserves exact original bytes")
            let reopened = try CaptureStore(root: archive, repairArchiveOnOpen: false)
            defer { reopened.cancelArchiveRepair() }
            try expect(reopened.captures.count == 1 && reopened.captures[0].id == capture.id
                && reopened.captures[0].projectName == expectedProject,
                "\(scenario): the accepted project receipt survives a fresh store reopen exactly once")
            guard let reopenedOriginal = reopened.managedURL(for: reopened.captures[0]) else {
                throw NSError(domain: "ManualCaptureLifecycleTests", code: 4)
            }
            try expect(try Data(contentsOf: reopenedOriginal) == expectedBytes, "Reopened project intake retains the original bytes")
            if scenario == "rename" {
                try expect(!state.allProjectNames.contains("Source"), "A late promise cannot recreate the renamed project")
            } else if scenario == "archive" {
                try expect(state.workspace.isProjectArchived("Source") && !state.projectNames.contains("Source"),
                    "Late intake does not restore an archived project")
            }
        }
    }

    @MainActor private static func verifyRobotProjectPromises(root: URL) async throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        application.finishLaunching()
        for scenario in ["stable", "browse", "ai-filter", "rename", "archive"] {
            let archive = root.appendingPathComponent(scenario)
            let suite = "DaBinRobotProjectPromise.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
            defer { store.cancelArchiveRepair() }
            let filename = "robot-\(scenario)-original.fixture"
            let promise = ManualPromiseFixture([filename])
            let pasteboard = NSPasteboard(name: .init("DaBin.RobotProjectPromise.\(UUID())"))
            pasteboard.clearContents()
            defer { pasteboard.releaseGlobally() }
            guard let rawPromiseType = NSFilePromiseReceiver.readableDraggedTypes.first else {
                throw NSError(domain: "ManualCaptureLifecycleTests", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "Native file promise types are unavailable"])
            }
            let advertised = NSPasteboardItem()
            advertised.setString(filename, forType: .init(rawPromiseType))
            try expect(pasteboard.writeObjects([advertised]), "\(scenario): advertise one private promised file")
            let timesOut = scenario == "rename" || scenario == "archive"
            let robotInput = InputService(store: store, promiseTimeout: timesOut ? 0.05 : 5,
                stagingRoot: archive, promiseReader: { board in board.name == pasteboard.name ? [promise] : [] })
            let previews = PreviewService(store: store, defaults: defaults)
            defer { previews.shutdown() }
            // Do not inject robotInput as manualInput: production uses separate
            // services, which the controller must register with AppState itself.
            let state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: ManualReminderClient()))
            defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
            let controller = CornerController(state: state, input: robotInput, placementDefaults: nil,
                theme: ThemeSettings(defaults: defaults), animateRobotTransitions: false,
                robotReduceMotion: { true })
            controller.startWindowObservation()
            defer { controller.shutdown() }
            try state.workspace.createProject(name: "Source", colorHex: "556677")
            try state.workspace.createProject(name: "Other", colorHex: "778899")
            state.openDaily(); state.libraryProject = "Source"
            let originalDay = Calendar.current.date(byAdding: .day, value: -4, to: Date())!
            state.selectedDay = originalDay; state.filter = .media
            var busyNotifications: [Bool] = []
            let observation = state.objectWillChange.sink { busyNotifications.append(state.isImporting) }
            defer { observation.cancel() }
            var busyAtCommit: [Bool] = []
            store.failureInjector = { checkpoint in
                if checkpoint == .beforeMetadataSave { busyAtCommit.append(state.isImporting && robotInput.isBusy) }
            }
            defer { store.failureInjector = nil }

            let drag = ManualRobotDragFixture(pasteboard)
            drag.draggingDestinationWindow = controller.bin
            let target = controller.robot.interactionBounds
            drag.draggingLocation = controller.robot.convert(NSPoint(x: target.midX, y: target.midY), to: nil)
            let acceptedAfter = Date()
            try expect(controller.robot.draggingEntered(drag) == .copy
                && controller.robot.prepareForDragOperation(drag)
                && controller.robot.performDragOperation(drag),
                "\(scenario): the real robot callback accepts the project-scoped promise")
            controller.robot.concludeDragOperation(drag)
            let acceptedBefore = Date()
            try expect(robotInput.isBusy && state.isImporting && busyNotifications.contains(true),
                "\(scenario): separate robot intake immediately notifies and owns AppState's busy guard")
            try expect(store.captures.isEmpty, "Accepting a robot drop does not report an unsaved file as a capture")
            var rejected = false
            do { _ = try await state.manageProject(name: "Source", action: .rename("Too early")) }
            catch { rejected = true }
            try expect(rejected && state.libraryProject == "Source" && !state.allProjectNames.contains("Too early"),
                "\(scenario): active robot intake blocks project mutation before writes")

            let expectedProject: String?
            if timesOut {
                try await wait("\(scenario): the missing robot promise releases its busy hold") { !state.isImporting }
                try expect(!robotInput.isBusy && store.captures.isEmpty && state.status?.severity == .error,
                    "A timed-out robot promise reports failure without inventing a saved capture")
                if scenario == "rename" {
                    _ = try await state.manageProject(name: "Source", action: .rename("Renamed"))
                    expectedProject = "Renamed"
                } else {
                    _ = try await state.manageProject(name: "Source", action: .archive)
                    expectedProject = nil
                }
            } else {
                expectedProject = "Source"
                if scenario == "browse" {
                    try expect(state.navigateProject("Other"), "Browsing remains available while a robot file is pending")
                    try expect(robotInput.isBusy && state.isImporting,
                        "Changing the visible project does not release the accepted robot receive")
                } else if scenario == "ai-filter" {
                    let navigation = state.captureNavigationRevision
                    state.timelineAIWorkFilter = AIWorkFilter(tool: "Codex", onlyAIWork: true)
                    try expect(state.route == .daily && state.libraryProject == "Source"
                        && state.selectedDay == originalDay && state.captureNavigationRevision == navigation,
                        "AI refinement changes independently of the route, project, day and capture navigation revision")
                }
            }
            let retainedProject = state.libraryProject
            let retainedRoute = state.route
            let retainedDay = state.selectedDay
            let retainedFilter = state.filter
            let retainedAIWorkFilter = state.timelineAIWorkFilter
            busyNotifications.removeAll()
            promise.deliver(0)
            try await wait("\(scenario): the accepted robot file commits") {
                store.captures.count == 1 && !state.isImporting && !robotInput.isBusy
            }
            let capture = store.captures[0]
            try expect(capture.projectName == expectedProject
                && capture.capturedAt >= acceptedAfter && capture.capturedAt <= acceptedBefore,
                "\(scenario): robot delivery retains the acceptance time and frozen or explicitly remapped project")
            try expect(busyAtCommit == [true] && state.status?.severity == .success,
                "\(scenario): the durable robot commit is protected and then reports success")
            if timesOut {
                try expect(busyNotifications.contains(true), "Late robot delivery notifies busy state before committing")
            }
            if scenario == "stable" {
                try expect(state.route == .daily && state.libraryProject == "Source" && state.filter == .all
                    && Calendar.current.isDate(state.selectedDay, inSameDayAs: capture.capturedAt),
                    "An unchanged safe view reveals the saved robot caption despite its old date and incompatible filter")
            } else {
                try expect(state.route == retainedRoute && state.libraryProject == retainedProject
                    && state.selectedDay == retainedDay && state.filter == retainedFilter
                    && state.timelineAIWorkFilter == retainedAIWorkFilter,
                    "\(scenario): an older robot completion cannot hijack a newer project view, date or AI filter")
            }
            try expect(!controller.board.isVisible, "Robot completion does not activate or open a hidden workspace")
            guard let original = store.managedURL(for: capture) else {
                throw NSError(domain: "ManualCaptureLifecycleTests", code: 6,
                              userInfo: [NSLocalizedDescriptionKey: "The robot promise lost its managed original"])
            }
            let prefix = expectedProject.map { ProjectFileArchive.projectRelativePath($0) } ?? "Unfiled"
            let originalBytes = try Data(contentsOf: original)
            try expect(capture.attachmentRelativePath?.hasPrefix(prefix + "/") == true
                && originalBytes == Data(filename.utf8),
                "\(scenario): exact robot original bytes live under the accepted project destination")
            let reopened = try CaptureStore(root: archive, repairArchiveOnOpen: false)
            defer { reopened.cancelArchiveRepair() }
            try expect(reopened.captures.count == 1 && reopened.captures[0].id == capture.id
                && reopened.captures[0].projectName == expectedProject,
                "\(scenario): the robot capture survives reopening once with the correct project")
            if scenario == "rename" {
                try expect(!state.allProjectNames.contains("Source"), "Late robot delivery cannot recreate the old project name")
            } else if scenario == "archive" {
                try expect(state.workspace.isProjectArchived("Source") && !state.projectNames.contains("Source"),
                    "Late robot delivery cannot restore an archived project")
            }
        }
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinManualInput-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await verifyBoardProjectPromises(root: root.appendingPathComponent("BoardProjectPromises"))
        try await verifyRobotProjectPromises(root: root.appendingPathComponent("RobotProjectPromises"))
        let suite = "DaBinManualInput.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // These empty, named boards receive only fixture promises. The general
        // clipboard and native notification/shortcut services are never used.
        let firstBoard = NSPasteboard(name: .init("DaBinManualInput.First.\(UUID())"))
        let newerBoard = NSPasteboard(name: .init("DaBinManualInput.Newer.\(UUID())"))
        firstBoard.clearContents()
        newerBoard.clearContents()
        defer { firstBoard.releaseGlobally(); newerBoard.releaseGlobally() }
        let firstPromise = ManualPromiseFixture(["Late-first.fixture", "Late-second.fixture"])
        let newerPromise = ManualPromiseFixture(["Newer.fixture"])
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let input = InputService(store: store, promiseTimeout: 1, stagingRoot: root,
                                 promiseReader: { board in
            board.name == firstBoard.name ? [firstPromise] : [newerPromise]
        })
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: ManualReminderClient()),
                             manualInput: input)
        var results: [([Capture], [String])] = []
        input.onResult = { captures, failures in results.append((captures, failures)) }
        var busyNotifications: [Bool] = []
        let observation = state.objectWillChange.sink { busyNotifications.append(state.isImporting) }
        defer { observation.cancel() }

        state.openLibrary()
        state.pasteClipboard(from: firstBoard)
        try expect(input.isBusy && state.isImporting, "An explicit manual paste immediately protects active receiving work")
        try await wait("The missing-file timeout returns control to the user") { results.count == 1 && !input.isBusy }
        try expect(!state.isImporting && store.captures.isEmpty,
                   "A timed-out promise releases busy state without inventing a capture")
        try expect(results[0].0.isEmpty && results[0].1.count == 1 && state.status?.severity == .error,
                   "The incomplete manual paste reports its missing files")
        try expect(state.route == .library, "A timeout does not navigate away from the current view")

        var busyAtCommit: [Bool] = []
        store.failureInjector = { checkpoint in
            if checkpoint == .beforeMetadataSave { busyAtCommit.append(state.isImporting && input.isBusy) }
        }
        defer { store.failureInjector = nil }
        busyNotifications.removeAll()
        firstPromise.deliver(0)
        try await wait("The first late file completes independently") { results.count == 2 && !input.isBusy }
        try expect(busyAtCommit == [true], "A late file is busy before metadata commit, keeping the quit guard effective")
        try expect(busyNotifications.contains(true), "Late-file busy changes notify views through AppState")
        try expect(!state.isImporting && state.status?.severity == .success,
                   "Late completion reports success and releases its own busy work")
        try expect(results[1].0.count == 1 && results[1].1.isEmpty && store.captures.count == 1,
                   "Late completion reports only the newly saved capture")

        // A second late callback belongs to the older paste. It must not clear
        // the aggregate busy flag while a newer paste still awaits its file.
        state.pasteClipboard(from: newerBoard)
        try expect(state.isImporting && input.isBusy, "A newer manual paste owns an independent pending receive")
        firstPromise.deliver(1)
        try await wait("The older paste's second late file completes") { results.count >= 3 }
        try expect(results.count == 3 && results[2].0.count == 1 && results[2].1.isEmpty,
                   "The older late callback succeeds while the newer source remains pending")
        try expect(input.isBusy && state.isImporting,
                   "An older completion cannot release the newer paste's busy and quit protection")
        newerPromise.deliver(0)
        try await wait("The newer paste completes and releases the final receive") { results.count == 4 && !input.isBusy }
        try expect(!state.isImporting && busyAtCommit == [true, true, true],
                   "Every late or current import stays busy through its metadata commit")
        try expect(results.map { $0.0.count } == [0, 1, 1, 1] && store.captures.count == 3,
                   "Each promised file is reported once without replaying earlier successes")
        for capture in store.captures {
            guard let original = store.managedURL(for: capture), let name = capture.originalFilename else {
                throw NSError(domain: "ManualCaptureLifecycleTests", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "A saved promise has no managed original"])
            }
            try expect(try Data(contentsOf: original) == Data(name.utf8),
                       "Each reported capture has its exact durable original bytes")
        }
        print("PASS: \(checks) manual capture lifecycle checks (private named pasteboards)")
    }
}
