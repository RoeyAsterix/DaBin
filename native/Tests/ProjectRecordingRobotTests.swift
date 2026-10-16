import AppKit
import Foundation
import Combine

@MainActor private final class ProjectRecordingFixtureNotifications: ReminderNotificationClient {
    private(set) var permissionRequests = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { permissionRequests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class ProjectRecordingFixtureScreenshotMonitor: ScreenshotFolderMonitoring {
    var sourceApplicationAtDirectoryActivity: (() -> AutoCaptureSourceApplication?)?
    var projectAtDirectoryActivity: (() -> String?)?
    var onNewScreenshot: ((URL, AutoCaptureSourceApplication?, String?) -> Void)?
    var onFailure: ((Error) -> Void)?
    private(set) var isRunning = false
    func start() throws { isRunning = true }
    func stop() { isRunning = false }
}

/// A copied text drag from a private pasteboard, without moving the system cursor.
@MainActor private final class ProjectRecordingFixtureDrag: NSObject, NSDraggingInfo {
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

/// Real native panels with a fictional, empty archive, isolated preferences and
/// a private pasteboard. A brief runtime check observes only that empty private
/// pasteboard. No general clipboard, permissions or notifications are used.
@main @MainActor private final class ProjectRecordingRobotTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = ProjectRecordingRobotTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await Self.runChecks()
                result = 0
            }
            catch {
                result = 1
                fputs("Project recording robot QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: ProjectRecordingRobotTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func settle() async {
        // Preferences and selected destinations are observed after their
        // published will-set notifications have finished on the main run loop.
        try? await Task.sleep(for: .milliseconds(160))
    }

    /// Reflection stays in the fixture: the production controller exposes no
    /// additional timer/monitor API solely for these lifecycle assertions.
    private static func controllerField(_ controller: CornerController, _ name: String) -> Any? {
        guard let value = Mirror(reflecting: controller).children.first(where: { $0.label == name })?.value else { return nil }
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .optional ? mirror.children.first?.value : value
    }

    private static func controllerIdentity(_ controller: CornerController, _ name: String) -> ObjectIdentifier? {
        controllerField(controller, name).map { ObjectIdentifier($0 as AnyObject) }
    }

    private static func runChecks() async throws {
        guard let screen = NSScreen.screens.first else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "An unlocked display is required"])
        }
        let fixtureRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DaBinProjectRecording-\(UUID().uuidString)")
        let suite = "DaBinProjectRecording.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let board = NSPasteboard(name: NSPasteboard.Name("DaBinProjectRecording.\(UUID().uuidString)"))
        let store = try CaptureStore(root: fixtureRoot)
        let settings = AutoCaptureSettings(defaults: defaults)
        let autoInput = InputService(store: store)
        let healthySource = AutoCaptureSourceApplication(name: "Fictional Editor", bundleIdentifier: "example.dabin.fixture-editor")
        var source = healthySource
        var staleBookmark = false
        var automaticPasteboardReads = 0
        let screenshotMonitor = ProjectRecordingFixtureScreenshotMonitor()
        let service = AutoCaptureService(settings: settings, input: autoInput,
            pasteboardProvider: { automaticPasteboardReads += 1; return board }, sourceApplicationProvider: { source },
            screenshotMonitorFactory: { _ in screenshotMonitor },
            bookmarkCreator: { _ in Data([0x42]) },
            bookmarkResolver: { _ in (fixtureRoot.appendingPathComponent("Fictional Screenshots"), staleBookmark) },
            pollInterval: 60)
        let previews = PreviewService(store: store, defaults: defaults)
        let notifications = ProjectRecordingFixtureNotifications()
        let reminders = ReminderService(store: store, client: notifications)
        let quickAccess = QuickAccessSettings(defaults: defaults)
        let placement = RobotPlacementSettings(defaults: defaults)
        placement.setHome(.cameraIsland)
        let state = AppState(store: store, previews: previews, reminders: reminders,
            robotPlacement: placement, autoCapture: service, quickAccessSettings: quickAccess)
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        let manualInput = InputService(store: store)
        var reduceMotion = true
        let controller = CornerController(state: state, input: manualInput,
            placementDefaults: defaults, theme: theme, animateRobotTransitions: false,
            robotReduceMotion: { reduceMotion })
        let timerRobot = TaskTimerRobotView(frame: CGRect(origin: .zero, size: TaskTimerRobotView.stageSize),
                                           reduceMotion: { true })
        controller.onProjectRecordingChanged = { project, paused in
            timerRobot.setProjectRecording(projectName: project, isPaused: paused)
        }
        let captureFeedback = AutoCaptureRobotPresenter(primaryScreen: { AutoCaptureRobotGeometry.livePrimaryScreen() },
                                                       reduceMotion: { true })
        let timerFeedback = TaskTimerRobotPresenter(primaryScreen: { AutoCaptureRobotGeometry.livePrimaryScreen() },
                                                   reduceMotion: { true })
        captureFeedback.onPresentationChanged = { visible in
            if !visible { controller.refreshProjectRecording() }
        }
        timerFeedback.onPresentationChanged = { visible in
            if !visible { controller.refreshProjectRecording() }
        }
        var immediateAutomaticPauseStayedHidden = false
        let pauseRouting = Publishers.CombineLatest4(settings.$isEnabled, settings.$isPaused,
            service.$isRunning, quickAccess.$quietMode).sink { enabled, paused, running, _ in
                controller.setCapturePaused(paused)
                captureFeedback.setCapturePaused(paused)
                timerFeedback.setCapturePaused(paused)
                captureFeedback.setConfirmationEnabled(enabled && running && !paused)
                if paused {
                    immediateAutomaticPauseStayedHidden = !captureFeedback.panel.isVisible && !timerFeedback.panel.isVisible
                }
            }
        defer {
            pauseRouting.cancel(); captureFeedback.shutdown(); timerFeedback.shutdown()
            controller.shutdown()
            service.shutdown()
            previews.shutdown()
            state.focusSessions.shutdown()
            state.shutdownNotificationPresentation()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: fixtureRoot)
        }

        let away = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        controller.start(pointerPosition: { away })
        await settle()
        try expect(!controller.hasPersistentProjectRecording && !controller.bin.isVisible,
                   "An off capture preference does not reveal a recording robot")
        try expect(!controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible,
                   "Both native surfaces start without a recording sign")

        try state.workspace.createProject(name: "Fictional Atlas", colorHex: "318C9C")
        state.libraryProject = "Fictional Atlas"
        // A saved channel choice can exist before launch starts its service.
        settings.setClipboardEnabled(true)
        service.shutdown()
        await settle()
        try expect(settings.isEnabled && settings.status == .ready && !service.isRunning,
                   "The selected channel remains ready before its runtime starts")
        try expect(!controller.hasPersistentProjectRecording && !controller.bin.isVisible
                   && !controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible
                   && timerRobot.recordingProjectName == nil,
                   "An enabled preference without an active runtime never displays a recording sign")
        try expect(state.libraryProject == "Fictional Atlas",
                   "Suppressing a ready sign retains the selected project preference")

        service.setEnabled(true)
        await settle()
        try expect(controller.hasPersistentProjectRecording && controller.bin.isVisible,
                   "A selected project and active monitoring reveal a persistent robot without a save")
        try expect(controller.robot.recordingSignIsVisible
                   && controller.robot.recordingProjectName == "Fictional Atlas",
                   "The ordinary robot displays the current capture destination")
        try expect(controller.robot.recordingSignFontSize == 12,
                   "The project name uses the requested twelve-point font")
        try expect(!controller.robot.recordingSignFrame.isEmpty
                   && controller.robot.bounds.contains(controller.robot.recordingSignFrame),
                   "The held sign has usable bounds within the robot's native stage")
        try expect(service.isRunning && settings.status == .monitoring
                   && controller.robot.recordingStatusLabel == "Capturing to"
                   && timerRobot.recordingProjectName == "Fictional Atlas",
                   "The injected private-pasteboard runtime activates the capturing label")
        service.shutdown()
        await settle()
        try expect(!service.isRunning && settings.status == .ready
                   && !controller.hasPersistentProjectRecording
                   && !controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible
                   && timerRobot.recordingProjectName == nil && state.libraryProject == "Fictional Atlas",
                   "Stopping monitoring hides every project sign while retaining the destination")
        service.setEnabled(true)
        await settle()

        source = AutoCaptureSourceApplication(name: "Fictional Password Manager", bundleIdentifier: "com.bitwarden.desktop")
        try expect(settings.isExcluded(bundleIdentifier: source.bundleIdentifier), "The privacy fixture uses an excluded source")
        service.applicationDidActivate(source)
        await settle()
        try expect(service.isRunning && settings.status == .sourceApplicationExcluded("Fictional Password Manager")
                   && !controller.hasPersistentProjectRecording
                   && !controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible
                   && timerRobot.recordingProjectName == nil,
                   "An excluded source hides project signs even while the monitor runtime is running")
        source = healthySource
        service.applicationDidActivate(source)
        await settle()
        try expect(settings.status == .monitoring && controller.robot.recordingSignIsVisible
                   && controller.robot.recordingProjectName == "Fictional Atlas",
                   "Returning to an allowed source restores the existing project sign")

        service.setClipboardEnabled(false)
        service.setScreenshotsEnabled(true)
        await settle()
        try expect(!service.isRunning && settings.status == .permissionRequired
                   && !controller.hasPersistentProjectRecording
                   && !controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible,
                   "Screenshot-only monitoring without folder access has no recording sign")
        service.setClipboardEnabled(true)
        await settle()
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning
                   && service.screenshotStatus == .permissionRequired && settings.status == .monitoring
                   && controller.robot.recordingSignIsVisible,
                   "A healthy clipboard channel keeps the sign while screenshots await access")
        service.setClipboardEnabled(false)
        staleBookmark = true
        try service.authorizeScreenshotFolder(fixtureRoot.appendingPathComponent("Fictional Screenshots"))
        await settle()
        try expect(!service.isRunning && settings.status == .permissionRevoked
                   && !controller.hasPersistentProjectRecording
                   && !controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible
                   && timerRobot.recordingProjectName == nil && state.libraryProject == "Fictional Atlas",
                   "Revoked screenshot-only access hides all signs and retains the selected project")
        service.setClipboardEnabled(true)
        await settle()
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning
                   && service.screenshotStatus == .permissionRevoked && settings.status == .monitoring
                   && controller.robot.recordingSignIsVisible,
                   "Clipboard monitoring remains visibly active when screenshot access was revoked")
        service.removeScreenshotFolderAuthorization()
        service.setScreenshotsEnabled(false)
        await settle()

        controller.pollPointer(at: away, now: Date().addingTimeInterval(5), pressedMouseButtons: 0)
        await settle()
        try expect(controller.bin.isVisible && controller.robot.recordingSignIsVisible,
                   "Moving away beyond the ordinary retreat grace keeps the destination visible")
        try expect(!controller.bin.isKeyWindow,
                   "A passive recording robot does not take keyboard focus")

        try state.workspace.createProject(name: "Fictional Beacon", colorHex: "C06B48")
        state.libraryProject = "Fictional Beacon"
        await settle()
        try expect(controller.robot.recordingProjectName == "Fictional Beacon"
                   && controller.appFrame.recordingProjectName == "Fictional Beacon",
                   "Changing the selected destination updates both surfaces without a new capture")
        // Pausing automatic capture must not interrupt an in-flight manual save or drag.
        manualInput.onBusy?(true)
        controller.robot.onDragState?(true)
        _ = captureFeedback.present(confirmation: AutoCaptureSignReceipt(kind: .clipboard, count: 1))
        _ = timerFeedback.present(task: TaskTimerCompletion(taskID: UUID(), title: "Fictional paused reminder"))
        try expect(captureFeedback.panel.isVisible && timerFeedback.panel.isVisible,
                   "Active receipt and alarm exercise synchronous hide callbacks when Pause publishes")
        service.pause()
        try expect(immediateAutomaticPauseStayedHidden
                   && !captureFeedback.panel.isVisible && !timerFeedback.panel.isVisible
                   && timerFeedback.outstandingReceipts.count == 1,
                   "The emitted Pause value hides automatic receipts before returning or awaiting the run loop")
        timerFeedback.reconcile(validTaskIDs: [], validReminderReceiptIDs: [])
        await settle()
        try expect(!service.isRunning && settings.isPaused && settings.status == .paused
                   && controller.bin.isVisible && !controller.hasPersistentProjectRecording
                   && !controller.robot.recordingSignIsVisible && !controller.appFrame.recordingSignIsVisible
                   && controller.robot.recordingProjectName == nil && controller.robot.isPresented
                   && timerRobot.recordingProjectName == nil,
                   "Pause removes recording signs while preserving the robot during a manual save and drag")
        manualInput.onBusy?(false)
        controller.robot.onDragState?(false)
        let readsWhilePaused = automaticPasteboardReads
        try expect(state.libraryProject == "Fictional Beacon",
                   "Pausing preserves the selected capture destination")
        for home in [RobotHome.cameraIsland, .corners] {
            placement.setHome(home)
            for quiet in [false, true] {
                quickAccess.setQuietMode(quiet)
                for reduced in [false, true] {
                    reduceMotion = reduced
                    await settle()
                    controller.dismiss()
                    controller.pollPointer(at: away, pressedMouseButtons: 0)
                    let islandTrigger = home == .cameraIsland ? CornerGeometry.cameraIslandTriggerFrame(on: screen) : nil
                    let trigger = islandTrigger.map { NSPoint(x: $0.midX, y: $0.midY) }
                        ?? NSPoint(x: screen.frame.maxX - 1, y: screen.frame.maxY - 1)
                    controller.pollPointer(at: trigger, now: Date().addingTimeInterval(5), pressedMouseButtons: 0)
                    try expect(controller.bin.isVisible && controller.robot.isPresented
                               && !controller.robot.recordingSignIsVisible,
                               "Paused hover reveals the manual robot for either placement, Quiet and Reduce Motion")
                    controller.pollPointer(at: trigger, now: Date().addingTimeInterval(6), pressedMouseButtons: 1)
                    controller.reveal(on: screen, target: .corner(.topRight), companion: true)
                    controller.reveal(on: screen, target: .cameraIsland)
                    controller.refreshProjectRecording()
                    controller.setCapturePaused(true)
                    try expect(controller.bin.isVisible && controller.robot.isPresented
                               && !controller.robot.recordingSignIsVisible,
                               "Repeated paused refreshes preserve manual drag and explicit robot presentation")
                }
            }
        }
        quickAccess.setQuietMode(false)
        reduceMotion = true
        controller.focusRobot()
        await settle()
        try expect(controller.bin.isVisible && controller.robot.isPresented && !controller.board.isVisible
                   && controller.bin.firstResponder === controller.robot,
                   "Explicit paused access focuses the manual robot without changing capture state")
        try expect(controller.robot.accessibilityPerformPress(), "The paused robot retains its native open action")
        await settle()
        try expect(controller.board.isVisible && !controller.bin.isVisible
                   && !controller.appFrame.robotCharacterIsSuppressed
                   && !controller.appFrame.recordingSignIsVisible,
                   "The paused robot opens usable content with the app-frame artwork intact")
        service.pollNow()
        try expect(settings.isPaused && !service.isRunning && !service.isClipboardRunning && !service.isScreenshotsRunning
                   && !screenshotMonitor.isRunning && automaticPasteboardReads == readsWhilePaused
                   && notifications.permissionRequests == 0 && store.captures.isEmpty
                   && !captureFeedback.panel.isVisible && !timerFeedback.panel.isVisible,
                   "Manual paused interaction never resumes automatic polling, capture, permissions or receipt presenters")
        controller.dismiss()
        await settle()
        try expect(!controller.board.isVisible && !controller.bin.isVisible && settings.status == .paused,
                   "Closing paused content keeps the companion hidden and readable Paused service state")
        service.resume()
        await settle()
        try expect(service.isRunning && settings.status == .monitoring
                   && controller.robot.recordingSignIsVisible
                   && controller.robot.recordingProjectName == "Fictional Beacon"
                   && controller.appFrame.recordingProjectName == "Fictional Beacon"
                   && timerRobot.recordingProjectName == "Fictional Beacon",
                   "Resuming restores the same project across every recording surface")

        quickAccess.setQuietMode(true)
        await settle()
        try expect(controller.bin.isVisible && controller.robot.recordingSignIsVisible,
                   "Quiet mode retains the persistent destination instead of suppressing information")
        quickAccess.setQuietMode(false)
        await settle()

        var timerOwnsRobot = true
        controller.isTaskTimerRobotVisible = { timerOwnsRobot }
        controller.refreshProjectRecording()
        await settle()
        try expect(!controller.bin.isVisible,
                   "A task-timer acknowledgement owns the robot without a duplicate recording window")
        timerOwnsRobot = false
        controller.refreshProjectRecording()
        await settle()
        try expect(controller.bin.isVisible && controller.robot.recordingProjectName == "Fictional Beacon",
                   "Acknowledging the timer restores the persistent destination")

        var captureOwnsRobot = true
        controller.isCaptureRobotVisible = { captureOwnsRobot }
        controller.refreshProjectRecording()
        await settle()
        try expect(!controller.bin.isVisible,
                   "A saved-capture performance temporarily owns the robot")
        captureOwnsRobot = false
        controller.refreshProjectRecording()
        await settle()
        try expect(controller.bin.isVisible && controller.robot.recordingSignIsVisible,
                   "Finishing saved-capture feedback restores the persistent sign")

        controller.showBoard(immediate: true)
        await settle()
        try expect(controller.board.isVisible && !controller.bin.isVisible,
                   "Opening the board uses one native surface")
        try expect(controller.appFrame.recordingSignIsVisible
                   && controller.appFrame.recordingProjectName == "Fictional Beacon",
                   "The expanded robot frame retains the current destination")
        try expect(controller.appFrame.recordingSignFontSize == 12,
                   "The expanded frame retains the twelve-point project-name font")
        try expect(!controller.appFrame.recordingSignFrame.isEmpty
                   && !controller.appFrame.recordingSignFrame.intersects(
                    RobotAppFrameView.contentRect(in: controller.appFrame.bounds)),
                   "The expanded sign stays outside the application's content and controls")
        service.pause()
        await settle()
        try expect(controller.board.isVisible && !controller.appFrame.recordingSignIsVisible
                   && controller.appFrame.recordingProjectName == nil
                   && !controller.appFrame.robotCharacterIsSuppressed && timerRobot.recordingProjectName == nil
                   && state.libraryProject == "Fictional Beacon",
                   "Pausing an open workspace removes the recording sign while preserving robot artwork and usable content")
        service.resume()
        await settle()
        try expect(controller.board.isVisible && controller.appFrame.recordingSignIsVisible
                   && controller.appFrame.recordingProjectName == "Fictional Beacon",
                   "Resuming an open workspace restores the compact frame sign")
        let rememberedRoute = state.route
        controller.dismiss()
        await settle()
        try expect(!controller.board.isVisible && controller.bin.isVisible
                   && controller.robot.recordingProjectName == "Fictional Beacon",
                   "Closing the board restores the persistent recording robot")
        try expect(state.route == rememberedRoute && state.libraryProject == "Fictional Beacon",
                   "Recording presentation does not reset navigation or the selected project")

        state.libraryProject = nil
        await settle()
        try expect(!controller.hasPersistentProjectRecording
                   && !controller.robot.recordingSignIsVisible
                   && !controller.appFrame.recordingSignIsVisible,
                   "Unfiled capture has no named-project recording sign")
        state.libraryProject = "Fictional Atlas"
        await settle()
        try expect(controller.bin.isVisible && controller.robot.recordingProjectName == "Fictional Atlas",
                   "Selecting a named project restores the enabled sign")
        service.setEnabled(false)
        await settle()
        try expect(!controller.hasPersistentProjectRecording && !controller.bin.isVisible
                   && !controller.robot.recordingSignIsVisible
                   && !controller.appFrame.recordingSignIsVisible,
                   "Turning Auto Capture off removes the sign and persistent window")
        try expect(!service.isRunning && store.captures.isEmpty && notifications.permissionRequests == 0,
                   "The private monitor is stopped, no content was captured and no permission was requested")

        controller.shutdown()
        service.setClipboardEnabled(true)
        state.libraryProject = "Fictional Beacon"
        await settle()
        try expect(!controller.bin.isVisible && !controller.board.isVisible,
                   "Shutdown subscriptions cannot reveal a stale recording surface")
        service.pause()
        await settle()
        let restoredSettings = AutoCaptureSettings(defaults: defaults)
        var restoredPasteboardReads = 0
        let restoredService = AutoCaptureService(settings: restoredSettings, input: InputService(store: store),
            pasteboardProvider: { restoredPasteboardReads += 1; return board },
            sourceApplicationProvider: { healthySource }, pollInterval: 60)
        let restoredState = AppState(store: store, previews: previews, reminders: reminders,
            robotPlacement: placement, autoCapture: restoredService, quickAccessSettings: quickAccess)
        let restored = CornerController(state: restoredState, input: InputService(store: store),
            placementDefaults: defaults, theme: theme, animateRobotTransitions: false,
            robotReduceMotion: { false })
        defer {
            restored.shutdown(); restoredService.shutdown()
            restoredState.focusSessions.shutdown(); restoredState.shutdownNotificationPresentation()
        }
        var pointerReads = 0
        var unexpectedProviderRead = false
        restoredService.start()
        restored.start(pointerPosition: { pointerReads += 1; return away })
        await settle()
        try expect(restoredSettings.isPaused && !restored.bin.isVisible && !restored.robot.isPresented
                   && !restored.robot.recordingSignIsVisible && !restored.appFrame.recordingSignIsVisible
                   && !restoredService.isRunning && restoredPasteboardReads == 0 && store.captures.isEmpty,
                   "Persisted Pause survives normal service and controller startup without reading or capturing clipboard content")

        // Observe the owned native resources without adding shipping test APIs.
        // Mouse monitors deliberately remain live during Pause; real pointer
        // events can call this provider, so zero raw reads is not asserted.
        guard let pausedClock = controllerField(restored, "timer") as? Timer else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "The started controller must own its pointer clock"])
        }
        // Core Foundation clamps extreme timer deadlines on this host. Test
        // practical dormancy, while exact captured deadlines below still prove
        // repeated refreshes do not reschedule the clock.
        let localMonitor = controllerIdentity(restored, "localPointerMonitor")
        let globalMonitor = controllerIdentity(restored, "globalPointerMonitor")
        try expect(localMonitor != nil && pausedClock.isValid && pausedClock.fireDate.timeIntervalSinceNow > 365 * 24 * 60 * 60,
                   "Starting with persisted Pause retains a valid, dormant clock and native pointer monitor")
        let pausedDeadline = pausedClock.fireDate
        restored.refreshProjectRecording()
        restored.setCapturePaused(true)
        try expect(pausedClock.fireDate == pausedDeadline,
                   "Unchanged paused recording refreshes do not reschedule the dormant timer")
        restored.start(pointerPosition: { unexpectedProviderRead = true; return away })
        try expect((controllerField(restored, "timer") as? Timer) === pausedClock
                   && controllerIdentity(restored, "localPointerMonitor") == localMonitor
                   && controllerIdentity(restored, "globalPointerMonitor") == globalMonitor,
                   "Starting twice while paused retains the exact timer and monitor tokens")

        // The native-event entry point wakes a hidden paused companion without
        // an always-running clock or an Auto Capture resume operation.
        let restoredTrigger = CornerGeometry.cameraIslandTriggerFrame(on: screen)
            .flatMap { placement.home == .cameraIsland ? NSPoint(x: $0.midX, y: $0.midY) : nil }
            ?? NSPoint(x: screen.frame.maxX - 1, y: screen.frame.maxY - 1)
        restored.handleNativePointer(at: restoredTrigger)
        try expect(restored.bin.isVisible && restored.robot.isPresented && !restored.board.isVisible
                   && pausedClock.isValid && pausedClock.fireDate <= Date(),
                   "A native pointer event reveals the persisted-paused robot and wakes its original retreat clock")
        restored.refreshProjectRecording()
        restored.setCapturePaused(true)
        try expect(restored.bin.isVisible && restored.robot.isPresented
                   && !restored.robot.recordingSignIsVisible && pausedClock.fireDate <= Date(),
                   "Repeated persisted-Pause notifications preserve the manually revealed robot and active clock")
        restored.pollPointer(at: away, now: Date().addingTimeInterval(2), pressedMouseButtons: 0)
        try expect(!restored.bin.isVisible && pausedClock.fireDate.timeIntervalSinceNow > 365 * 24 * 60 * 60,
                   "Normal pointer retreat hides the paused companion and parks its original clock")
        restored.handleNativePointer(at: restoredTrigger)
        restored.dismiss()
        try expect(!restored.bin.isVisible && !restored.board.isVisible
                   && pausedClock.fireDate.timeIntervalSinceNow > 365 * 24 * 60 * 60,
                   "Dismissing the paused manual robot immediately parks its existing clock")
        restored.handleNativePointer(at: away)
        try expect(!restored.bin.isVisible && pausedClock.fireDate.timeIntervalSinceNow > 365 * 24 * 60 * 60,
                   "An event away from the hidden paused robot does not restart idle polling")
        restored.focusRobot()
        try expect(restored.bin.isVisible && restored.robot.isPresented && !restored.board.isVisible
                   && restored.bin.firstResponder === restored.robot && pausedClock.fireDate <= Date(),
                   "Keyboard focus recovers the persisted-paused robot with the original clock")
        restored.openDaily()
        try expect(restored.board.isVisible && !restored.bin.isVisible
                   && !restored.appFrame.robotCharacterIsSuppressed
                   && !restored.appFrame.recordingSignIsVisible,
                   "Opening the persisted-paused workspace preserves its robot frame without a recording sign")
        restored.refreshProjectRecording()
        restored.setCapturePaused(true)
        restoredService.pollNow()
        try expect(restored.board.isVisible && !restored.appFrame.robotCharacterIsSuppressed
                   && !restoredService.isRunning && !restoredService.isClipboardRunning && !restoredService.isScreenshotsRunning
                   && restoredSettings.isPaused && restoredPasteboardReads == 0
                   && notifications.permissionRequests == 0 && store.captures.isEmpty,
                   "Manual focus, pointer and board access never resume capture, clipboard reads or permissions")
        restored.dismiss()
        try expect(!restored.board.isVisible && !restored.bin.isVisible
                   && pausedClock.fireDate.timeIntervalSinceNow > 365 * 24 * 60 * 60
                   && (controllerField(restored, "timer") as? Timer) === pausedClock
                   && controllerIdentity(restored, "localPointerMonitor") == localMonitor
                   && controllerIdentity(restored, "globalPointerMonitor") == globalMonitor,
                   "Closing the paused workspace parks the same clock and retains both original native monitors")

        restoredSettings.setPaused(false)
        restored.setCapturePaused(false)
        try expect(pausedClock.fireDate <= Date() && pausedClock.isValid,
                   "Resume schedules the same pointer clock immediately")
        let resumedDeadline = pausedClock.fireDate
        restored.refreshProjectRecording()
        try expect(pausedClock.fireDate == resumedDeadline,
                   "An unchanged active recording refresh leaves the existing clock schedule intact")
        let readsBeforeResume = pointerReads
        await settle()
        try expect(pointerReads > readsBeforeResume && !unexpectedProviderRead,
                   "The resumed controller samples the unchanged injected pointer without a duplicate start provider")
        try expect(!restored.bin.isVisible && !restored.board.isVisible && store.captures.isEmpty,
                   "Resuming polling with the pointer away does not reveal a panel or capture content")

        restoredSettings.setPaused(true)
        restored.setCapturePaused(true)
        try expect(pausedClock.fireDate.timeIntervalSinceNow > 365 * 24 * 60 * 60 && pausedClock.isValid,
                   "Pausing an already running pointer clock makes the same timer dormant again")
        try expect(controllerIdentity(restored, "localPointerMonitor") == localMonitor
                   && controllerIdentity(restored, "globalPointerMonitor") == globalMonitor,
                   "Pause and resume preserve the original native event monitor tokens")

        let dropBoard = NSPasteboard(name: NSPasteboard.Name("DaBinPausedRobotDrop.\(UUID().uuidString)"))
        defer { dropBoard.releaseGlobally() }
        let droppedText = "A fictional manual drop while Auto Capture remains paused.\nOriginal second line."
        try expect(dropBoard.setString(droppedText, forType: .string), "The private manual drop fixture writes")
        restored.reveal(on: screen, corner: .topRight, focus: true)
        let drag = ProjectRecordingFixtureDrag(dropBoard)
        drag.draggingDestinationWindow = restored.bin
        let hit = restored.robot.interactionBounds
        drag.draggingLocation = restored.robot.convert(NSPoint(x: hit.midX, y: hit.midY), to: nil)
        try expect(restored.robot.draggingEntered(drag) == .copy
                   && restored.robot.prepareForDragOperation(drag)
                   && restored.robot.performDragOperation(drag),
                   "The visible paused robot accepts an explicit copied text drop")
        restored.robot.concludeDragOperation(drag)
        let dropDeadline = Date().addingTimeInterval(5)
        while (store.captures.isEmpty || restored.robot.isSaving) && Date() < dropDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(store.captures.count == 1 && store.captures.first?.originalText == droppedText
                   && !restored.robot.isSaving
                   && restoredSettings.isPaused && !restoredService.isRunning && restoredPasteboardReads == 0
                   && notifications.permissionRequests == 0,
                   "One manual paused drop saves its exact text without resuming automatic reads or permissions")
        restored.shutdown()
        try expect(!pausedClock.isValid && controllerField(restored, "timer") == nil
                   && controllerIdentity(restored, "localPointerMonitor") == nil
                   && controllerIdentity(restored, "globalPointerMonitor") == nil,
                   "Shutdown disposes the owned timer and both native pointer monitors")
        let readsAfterShutdown = pointerReads
        restored.start(pointerPosition: { unexpectedProviderRead = true; return away })
        restored.setCapturePaused(false)
        restored.refreshProjectRecording()
        await settle()
        try expect(pointerReads == readsAfterShutdown && !unexpectedProviderRead
                   && controllerField(restored, "timer") == nil,
                   "Starting or resuming after shutdown cannot reinstall pointer work")
        print("PASS: \(checks) project recording robot checks passed")
    }
}
