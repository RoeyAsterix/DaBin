import AppKit
import Foundation
import Combine
import QuartzCore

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

private final class RecordingDeferredPromise: InputFilePromise {
    let fileNames = ["Recording-transfer.txt"]
    private var destination: URL?
    private var reader: ((URL, Error?) -> Void)?
    func receive(at destination: URL, operationQueue: OperationQueue,
                 reader: @escaping (URL, Error?) -> Void) {
        self.destination = destination
        self.reader = reader
    }
    func deliver() throws {
        guard let destination, let reader else { throw NSError(domain: "RecordingDeferredPromise", code: 1) }
        let file = destination.appendingPathComponent(fileNames[0])
        try Data("Fictional recording transfer".utf8).write(to: file)
        reader(file, nil)
    }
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

    private static func recordingTransferOwnership(state: AppState, service: AutoCaptureService,
                                                   store: CaptureStore, screen: NSScreen,
                                                   defaults: UserDefaults, theme: ThemeSettings) async throws {
        let transferBoard = NSPasteboard(name: .init("DaBinRecordingTransfer.\(UUID())"))
        defer { transferBoard.releaseGlobally() }
        guard let promiseType = NSFilePromiseReceiver.readableDraggedTypes.first else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 3)
        }
        transferBoard.setString("Fictional promised file", forType: .init(promiseType))
        let promise = RecordingDeferredPromise()
        let input = InputService(store: store, promiseTimeout: 30, promiseReader: { _ in [promise] })
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
                                          theme: theme, animateRobotTransitions: false, robotReduceMotion: { true })
        controller.startWindowObservation()
        let capture = AutoCaptureRobotPresenter(dismissDelay: 60, reduceMotion: { true }, announce: { _ in })
        let reminder = TaskTimerRobotPresenter(reduceMotion: { true })
        defer { capture.shutdown(); reminder.shutdown(); controller.shutdown() }
        let targetProvider: @MainActor (AutoCaptureRobotScreen) -> RobotRevealTarget = { facts in
            state.robotPlacement.target(on: facts, preferred: controller.companionRevealTarget(on: facts))
        }
        capture.targetProvider = targetProvider
        reminder.targetProvider = targetProvider
        controller.onRobotInteractionBegan = { capture.suspendForInteraction(); reminder.suspendForInteraction() }
        controller.onRobotInteractionEnded = { reminder.resumeAfterInteraction(); capture.resumeAfterInteraction() }
        controller.onWillOpenBoard = { capture.suspendForBoard(); reminder.suspendForBoard() }
        controller.onDidCloseBoard = { reminder.resumeAfterBoard(); capture.resumeAfterBoard() }
        controller.isCaptureRobotVisible = { capture.panel.isVisible }
        controller.isTaskTimerRobotVisible = { reminder.panel.isVisible }
        capture.onPresentationChanged = { visible in
            if visible { controller.captureAnimationWillAppear() } else { controller.refreshProjectRecording() }
        }
        reminder.onPresentationChanged = { visible in
            if visible { capture.suspendForTaskTimer(); controller.captureAnimationWillAppear() }
            else { capture.resumeAfterTaskTimer(); controller.refreshProjectRecording() }
        }
        input.onBusy?(true)
        try expect(!controller.bin.isVisible && !capture.isSuspendedForInteraction
                   && !reminder.isSuspendedForInteraction,
                   "Workspace-only input cannot acquire a hidden companion's interaction ownership")
        input.onBusy?(false)
        state.robotPlacement.setHome(.corners)
        state.robotPlacement.setExternalCorner(.topRight)
        state.libraryProject = "Fictional Atlas"
        service.settings.setClipboardEnabled(true)
        service.setEnabled(true)
        await settle()
        controller.refreshProjectRecording()
        try expect(controller.bin.isVisible && controller.robot.motionState.entrance == .right,
                   "Passive top-right recording enters from the same edge as a manual corner reveal")
        input.onBusy?(true)
        controller.showBoard(immediate: true)
        try expect(controller.board.isVisible && !controller.bin.isVisible
                   && (controllerField(controller, "recordingInteractionActive") as? Bool) == false
                   && !reminder.isSuspendedForInteraction && reminder.isSuspendedForBoard,
                   "Opening the workspace during a save clears the companion latch while keeping board ownership")
        input.onBusy?(false)
        controller.dismiss()
        try expect(controller.bin.isVisible && !reminder.isSuspendedForBoard,
                   "Closing the workspace restores a recording robot that can acquire a fresh direct drag")
        let originalFrame = controller.bin.frame
        let drag = ProjectRecordingFixtureDrag(transferBoard)
        drag.draggingDestinationWindow = controller.bin
        let hit = controller.robot.interactionBounds
        drag.draggingLocation = controller.robot.convert(CGPoint(x: hit.midX, y: hit.midY), to: nil)
        try expect(controller.robot.draggingEntered(drag) == .copy
                   && capture.isSuspendedForInteraction && reminder.isSuspendedForInteraction,
                   "A direct file drag claims the passive recording robot before any hover callback")
        let receipt = TaskTimerCompletion(taskID: UUID(), title: "Fictional deadline during drop")
        _ = reminder.present(task: receipt)
        _ = capture.present(confirmation: AutoCaptureSignReceipt(kind: .clipboard))
        state.robotPlacement.setHome(.cameraIsland)
        state.robotPlacement.setExternalCorner(.bottomLeft)
        await settle()
        let away = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        controller.pollPointer(at: away, pressedMouseButtons: 1)
        try expect(controller.bin.frame == originalFrame && controller.bin.isVisible
                   && !reminder.panel.isVisible && !capture.panel.isVisible,
                   "Changing placement during a drag keeps its native destination and queues both automatic surfaces")
        try expect(controller.robot.performDragOperation(drag) && input.isBusy,
                   "Accepted drop acquires InputService busy ownership before the drag-ending callback")
        controller.robot.concludeDragOperation(drag)
        controller.pollPointer(at: away, pressedMouseButtons: 0)
        try expect(controller.bin.frame == originalFrame && !reminder.panel.isVisible && !capture.panel.isVisible,
                   "Ending native dragging does not release an asynchronous promised-file save")
        try expect(controller.robot.currentReceiptReaction == nil && controller.robot.motionState.result == nil,
                   "An undelivered file promise cannot trigger a positive robot reaction")
        var busyEndedBeforeResult = false
        let existingBusy = input.onBusy
        input.onBusy = { busy in
            existingBusy?(busy)
            if !busy {
                busyEndedBeforeResult = capture.isSuspendedForInteraction && reminder.isSuspendedForInteraction
                    && controller.bin.frame == originalFrame
            }
        }
        let countBefore = store.captures.count
        try promise.deliver()
        let deadline = Date().addingTimeInterval(5)
        while input.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(!input.isBusy && store.captures.count == countBefore + 1 && busyEndedBeforeResult
                   && controller.robot.motionState.result == .success,
                   "Busy=false before onResult cannot release ownership or discard durable success feedback")
        try expect(controller.robot.currentReceiptReaction == nil && controller.robot.recordingProjectName == "Fictional Atlas",
                   "The committed promise leaves the reduced-motion robot holding the recording destination")
        controller.pollPointer(at: away, pressedMouseButtons: 0)
        try expect(controller.bin.frame == originalFrame && controller.robot.motionState.result == .success
                   && !reminder.panel.isVisible && !capture.panel.isVisible,
                   "Pending placement waits through the readable result feedback instead of restarting the robot")
        controller.pollPointer(at: away, now: Date().addingTimeInterval(2), pressedMouseButtons: 0)
        try expect(reminder.panel.isVisible && !controller.bin.isVisible && !capture.panel.isVisible
                   && reminder.outstandingReceipts == [receipt]
                   && (controllerField(controller, "pendingRobotHomeChange") as? Bool) == false,
                   "After feedback the latest placement applies once and the queued reminder owns the only robot")
        controller.focusRobot()
        try expect(controller.bin.isVisible && !reminder.panel.isVisible
                   && reminder.isSuspendedForInteraction
                   && (controllerField(controller, "keyboardHold") as? Bool) == true,
                   "Keyboard robot access temporarily owns the surface over the outstanding reminder")
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.bin.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 4)
        }
        controller.robot.keyDown(with: escape)
        try expect(!controller.bin.isVisible && reminder.panel.isVisible
                   && !reminder.isSuspendedForInteraction && !capture.isSuspendedForInteraction
                   && (controllerField(controller, "keyboardHold") as? Bool) == false
                   && (controllerField(controller, "suppressUntilExit") as? Bool) == true,
                   "Native Escape releases companion ownership and keyboard hold so the queued reminder resumes")
        reminder.reconcile(validTaskIDs: [], validReminderReceiptIDs: [])
        try expect(capture.panel.isVisible && capture.state.visibleCount == 1
                   && !reminder.panel.isVisible && !controller.bin.isVisible,
                   "After the reminder is removed, Escape leaves the queued capture confirmation free to resume")
    }

    /// Exercise the production header action and coordinator subscriptions with
    /// real durable reminders. Only an empty temporary screenshot folder is
    /// monitored; the clipboard channel remains disabled throughout this test.
    private static func headerRecordingKeepsProjectSign(screen: NSScreen) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinRecordHeader-\(UUID())")
        let screenshots = root.appendingPathComponent("Empty Fictional Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: screenshots, withIntermediateDirectories: true)
        let suite = "DaBinRecordHeader.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defaults.set(true, forKey: QuickAccessSettings.quietKey)
        defaults.set(false, forKey: AutoCaptureSettings.clipboardEnabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.screenshotsEnabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.pausedKey)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let notifications = ProjectRecordingFixtureNotifications()
        let offscreen = AutoCaptureRobotScreen(displayID: 93,
            frame: CGRect(x: -10_000, y: -10_000, width: 1_200, height: 900),
            visibleFrame: CGRect(x: -10_000, y: -10_000, width: 1_200, height: 875),
            safeAreaTop: 0, isBuiltIn: false)
        let coordinator = ApplicationCoordinator(store: store, defaults: defaults, notificationClient: notifications,
            applicationEvents: NotificationCenter(), workspaceEvents: NotificationCenter(),
            taskTimerPrimaryScreen: { offscreen })
        defer {
            coordinator.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let state = coordinator.state
        let service = coordinator.autoCapture
        let reminder = coordinator.taskTimerRobot
        try state.workspace.createProject(name: "Fictional Atlas", colorHex: "318C9C")
        try state.workspace.createProject(name: "Fictional Beacon", colorHex: "8759C2")
        state.libraryProject = "Fictional Atlas"
        state.robotPlacement.setHome(.corners)
        try service.authorizeScreenshotFolder(screenshots)
        let first = try store.createNote(text: "Fictional overdue reminder before pressing Record")
        first.reminderAt = Date().addingTimeInterval(-120)
        try store.save(captures: [first])
        var visibleEvents = 0
        let originalPresentation = reminder.onPresentationChanged
        reminder.onPresentationChanged = { visible in
            if visible { visibleEvents += 1 }
            originalPresentation?(visible)
        }
        let away = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        coordinator.start(installMenu: false, installStatusItem: false, pointerPosition: { away })
        await settle()
        try expect(service.settings.isPaused && !service.isRunning && !reminder.panel.isVisible
                   && reminder.outstandingReceipts.map(\.taskID) == [first.id]
                   && visibleEvents == 0 && reminder.presentationCount == 0,
                   "A saved reminder waits intact while the actual coordinator starts with recording paused")

        // This is the same action invoked by the day/week Record button.
        state.toggleAutoCaptureFromHeader()
        try expect(visibleEvents == 0 && reminder.presentationCount == 0 && !reminder.panel.isVisible,
                   "Pressing Record never flashes the old alarm between pause publication and runtime startup")
        await settle()
        try expect(service.isRunning && service.isScreenshotsRunning && !service.isClipboardRunning
                   && service.settings.status == .monitoring && !service.settings.isPaused
                   && reminder.isSuspendedForProjectRecording && !reminder.panel.isVisible
                   && coordinator.corners.bin.isVisible && coordinator.corners.robot.recordingSignIsVisible
                   && coordinator.corners.robot.recordingProjectName == "Fictional Atlas"
                   && visibleEvents == 0 && reminder.presentationCount == 0 && !first.isReminderAcknowledged,
                   "Record reveals the real robot holding the selected project name while retaining the unacknowledged reminder")
        let second = try store.createNote(text: "Fictional reminder arriving during project recording")
        second.reminderAt = Date().addingTimeInterval(-60)
        try store.save(captures: [second])
        coordinator.reminderAlerts.reconcile()
        state.libraryProject = "Fictional Beacon"
        await settle()
        try expect(coordinator.corners.robot.recordingSignIsVisible
                   && coordinator.corners.robot.recordingProjectName == "Fictional Beacon"
                   && coordinator.corners.appFrame.recordingProjectName == "Fictional Beacon"
                   && Set(reminder.outstandingReceipts.map(\.taskID)) == Set([first.id, second.id])
                   && !reminder.panel.isVisible && visibleEvents == 0 && reminder.presentationCount == 0,
                   "A new reminder and project switch update the held name without ever replacing it with an alarm")
        first.reminderAt = nil
        try store.save(captures: [first])
        coordinator.reminderAlerts.reconcile()
        await settle()
        try expect(reminder.outstandingReceipts.map(\.taskID) == [second.id]
                   && !reminder.panel.isVisible && visibleEvents == 0 && !second.isReminderAcknowledged,
                   "Removing a reminder during recording reconciles its receipt without acknowledging the surviving one")

        state.libraryProject = nil
        await settle()
        try expect(!reminder.isSuspendedForProjectRecording && reminder.panel.isVisible
                   && reminder.current?.taskID == second.id && visibleEvents == 1
                   && reminder.presentationCount == 1 && !second.isReminderAcknowledged
                   && !coordinator.corners.robot.recordingSignIsVisible,
                   "Ending named-project recording releases its surviving reminder through the normal presenter")
        state.libraryProject = "Fictional Atlas"
        await settle()
        try expect(reminder.isSuspendedForProjectRecording && !reminder.panel.isVisible
                   && coordinator.corners.robot.recordingSignIsVisible
                   && coordinator.corners.robot.recordingProjectName == "Fictional Atlas"
                   && reminder.outstandingReceipts.map(\.taskID) == [second.id] && visibleEvents == 1,
                   "Selecting a named project while recording replaces the alarm with the correct held sign without clearing its receipt")
        state.toggleAutoCaptureFromHeader()
        try expect(!reminder.panel.isVisible && visibleEvents == 1,
                   "Header Pause cannot reveal a pending alarm while releasing project ownership")
        await settle()
        try expect(service.settings.isPaused && !service.isRunning
                   && !coordinator.corners.robot.recordingSignIsVisible && !reminder.panel.isVisible
                   && reminder.outstandingReceipts.map(\.taskID) == [second.id],
                   "Paused capture removes the recording claim while preserving the queued reminder")

        service.removeScreenshotFolderAuthorization()
        state.toggleAutoCaptureFromHeader()
        await settle()
        try expect(service.settings.isEnabled && !service.settings.isPaused && !service.isRunning
                   && !reminder.isSuspendedForProjectRecording && reminder.panel.isVisible
                   && !coordinator.corners.robot.recordingSignIsVisible && !coordinator.corners.hasPersistentProjectRecording
                   && reminder.current?.taskID == second.id && !second.isReminderAcknowledged,
                   "An enabled source without folder access cannot claim a recording sign or indefinitely hold a reminder")
        service.setEnabled(false)
        await settle()
        try expect(!service.settings.isEnabled && !service.isRunning && !service.isClipboardRunning
                   && !reminder.isSuspendedForProjectRecording && reminder.panel.isVisible
                   && !coordinator.corners.robot.recordingSignIsVisible && !second.isReminderAcknowledged
                   && notifications.permissionRequests == 0 && store.captures.count == 2,
                   "Disabled capture leaves reminders usable without reading the clipboard, importing files or requesting notifications")
    }

    /// Failed startup is a completed attempt, not a persistent presentation
    /// owner. These real coordinators select no clipboard and have no bookmark,
    /// so startup cannot read user content or request any folder permission.
    private static func unavailableScreenshotStartupReleasesReminders(screen: NSScreen) async throws {
        for restoredEnabled in [true, false] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinUnavailableRecord-\(UUID())")
            let suite = "DaBinUnavailableRecord.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            defaults.set(true, forKey: QuickAccessSettings.quietKey)
            defaults.set(false, forKey: AutoCaptureSettings.clipboardEnabledKey)
            defaults.set(restoredEnabled, forKey: AutoCaptureSettings.screenshotsEnabledKey)
            defaults.set(restoredEnabled, forKey: AutoCaptureSettings.enabledKey)
            defaults.set(false, forKey: AutoCaptureSettings.pausedKey)
            let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
            let notifications = ProjectRecordingFixtureNotifications()
            let offscreen = AutoCaptureRobotScreen(displayID: 94,
                frame: CGRect(x: -10_000, y: -10_000, width: 1_200, height: 900),
                visibleFrame: CGRect(x: -10_000, y: -10_000, width: 1_200, height: 875),
                safeAreaTop: 0, isBuiltIn: false)
            let coordinator = ApplicationCoordinator(store: store, defaults: defaults, notificationClient: notifications,
                applicationEvents: NotificationCenter(), workspaceEvents: NotificationCenter(),
                taskTimerPrimaryScreen: { offscreen })
            defer {
                coordinator.shutdown()
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: root)
            }
            try coordinator.state.workspace.createProject(name: "Fictional unavailable source", colorHex: "318C9C")
            coordinator.state.libraryProject = "Fictional unavailable source"
            let due = try store.createNote(text: "Keep this overdue reminder available after a failed capture start")
            due.reminderAt = Date().addingTimeInterval(-120)
            try store.save(captures: [due])
            let away = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            coordinator.start(installMenu: false, installStatusItem: false, pointerPosition: { away })
            await settle()
            let service = coordinator.autoCapture
            let reminder = coordinator.taskTimerRobot
            if restoredEnabled {
                try expect(service.settings.status == .permissionRequired && !service.isRunning
                           && !reminder.isCapturePaused && reminder.panel.isVisible
                           && !reminder.isSuspendedForProjectRecording && reminder.current?.taskID == due.id,
                           "A restored screenshot-only source without a bookmark releases its completed startup hold")
            } else {
                try expect(!service.settings.isEnabled && reminder.panel.isVisible && reminder.current?.taskID == due.id,
                           "The external-setting fixture begins with a usable overdue reminder")
                service.settings.setScreenshotsEnabled(true)
                await settle()
                try expect(service.settings.isEnabled && !service.isRunning
                           && !reminder.isCapturePaused && reminder.panel.isVisible,
                           "An external enable with no runtime cannot keep the transient startup hold indefinitely")
                service.start()
                await settle()
                try expect(service.settings.status == .permissionRequired && !service.isRunning
                           && !reminder.isCapturePaused && reminder.panel.isVisible
                           && reminder.current?.taskID == due.id,
                           "A later failed runtime start settles the same hold after its published state finishes")
            }
            try expect(!service.isClipboardRunning && !service.isScreenshotsRunning
                       && !coordinator.corners.hasPersistentProjectRecording && !coordinator.corners.robot.recordingSignIsVisible
                       && !due.isReminderAcknowledged && store.captures.count == 1
                       && notifications.permissionRequests == 0,
                       "Unavailable capture preserves the exact unacknowledged reminder without inventing a sign, capture or permission")
        }
    }

    /// Only this process's own plate layer moves. A frozen animation midpoint
    /// makes the result independent of compositor speed and elapsed wall time.
    private static func recordingSignHitGeometry() async throws {
        let robot = RobotView(frame: CGRect(x: 0, y: 0, width: 360, height: 240), reduceMotion: { true })
        robot.cornerCharacterFrame = CGRect(x: 144, y: 128, width: 72, height: 88)
        robot.setProjectRecording(projectName: "Fictional Atlas Project", color: .systemPurple, isEnabled: true)
        robot.present(from: .right)
        let window = NSWindow(contentRect: robot.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.contentView = robot
        window.orderFrontRegardless()
        defer {
            robot.stopFeedback()
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        robot.layoutSubtreeIfNeeded()
        guard let sign = robot.subviews.compactMap({ $0 as? RobotProjectSignView }).first,
              sign.subviews.count == 1, let plateView = sign.subviews.first,
              let plate = plateView.layer else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "The recording plate layer is missing"])
        }
        let layoutFrame = robot.recordingSignFrame
        try expect(plateView.frame == layoutFrame,
                   "The recording sign's native board view owns the expected plate geometry")
        let stationaryEdge = CGPoint(x: layoutFrame.minX + 3, y: layoutFrame.midY)
        let roundedCorner = CGPoint(x: layoutFrame.minX + 0.2, y: layoutFrame.minY + 0.2)
        let margin = CGPoint(x: layoutFrame.minX - 2, y: layoutFrame.midY)
        try expect(!robot.bodyBounds.contains(stationaryEdge) && robot.containsInteraction(stationaryEdge),
                   "The held plate's visible edge outside the robot accepts input")
        try expect(!sign.containsVisibleBoard(roundedCorner) && !sign.containsVisibleBoard(margin)
                   && !robot.containsInteraction(margin),
                   "Rendered plate geometry excludes rounded transparent corners and outside margins")
        try expect(robot.containsInteraction(roundedCorner),
                   "The established stationary destination remains available during first-peek input")
        try expect(robot.interactionBounds.contains(stationaryEdge) && robot.hoverBounds.contains(stationaryEdge),
                   "The native hover envelope includes the visible held plate")

        let position = plate.position
        let travel = CABasicAnimation(keyPath: "position")
        travel.fromValue = NSValue(point: position)
        travel.toValue = NSValue(point: CGPoint(x: position.x + 120, y: position.y))
        travel.duration = 1
        travel.timingFunction = CAMediaTimingFunction(name: .linear)
        travel.speed = 0; travel.timeOffset = 0.5
        travel.fillMode = .both; travel.isRemovedOnCompletion = false
        plate.add(travel, forKey: "qa.frozenRecordingPlate")
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(40))
        guard let rendered = plate.presentation() else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "The animated recording plate has no presentation layer"])
        }
        try expect(abs(rendered.position.x - position.x - 60) < 0.05 && robot.recordingSignFrame == layoutFrame,
                   "The fixture holds an actual rendered midpoint distinct from unchanged layout geometry")
        let movingEdge = CGPoint(x: layoutFrame.maxX + 60 - 3, y: layoutFrame.midY)
        try expect(!robot.bodyBounds.contains(movingEdge) && !layoutFrame.contains(movingEdge)
                   && robot.containsInteraction(movingEdge) && robot.containsInteraction(stationaryEdge),
                   "The drawn moving plate accepts input without withdrawing the stable destination")
        let movingCorner = CGPoint(x: layoutFrame.maxX + 60 - 0.2, y: layoutFrame.minY + 0.2)
        try expect(!robot.containsInteraction(movingCorner),
                   "The added moving region does not intercept a rounded transparent corner")
        try expect(robot.interactionBounds.contains(movingEdge) && robot.hoverBounds.contains(movingEdge),
                   "The hover envelope follows the same rendered plate as the exact hit test")
        try expect(!robot.containsInteraction(CGPoint(x: robot.bounds.maxX + 1, y: movingEdge.y)),
                   "Rendered plate input cannot escape the robot's native stage")
        plate.removeAnimation(forKey: "qa.frozenRecordingPlate")
        CATransaction.flush()
        try expect(robot.containsInteraction(stationaryEdge) && !robot.containsInteraction(movingEdge),
                   "Finishing attachment motion immediately restores the ordinary plate hit geometry")
        robot.setProjectRecording(projectName: nil, color: nil, isEnabled: false)
        try expect(sign.visibleBoardBounds.isEmpty && !sign.containsVisibleBoard(stationaryEdge)
                   && !robot.containsInteraction(stationaryEdge),
                   "Removing the sign also removes its native input region")
    }

    /// Runs the real screenshot watcher, save callback and coordinator while the pointer stays
    /// parked on the island. On multi-display Macs it repeats on a second display's corner.
    private static func savedCaptionAtRobotHome() async throws {
        let screens = NSScreen.screens
        guard let first = screens.first(where: { CornerGeometry.cameraIslandRect(on: $0) != nil }) ?? screens.first else {
            throw NSError(domain: "ProjectRecordingRobotTests", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "A display is required for the recording fixture"])
        }
        var homes = [first]
        if let other = screens.first(where: { $0 != first }) { homes.append(other) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinIslandReceipt-\(UUID())")
        let folder = root.appendingPathComponent("Fixture Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "DaBinIslandReceipt.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AutoCaptureSettings.clipboardEnabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.screenshotsEnabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.pausedKey)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let coordinator = ApplicationCoordinator(store: store, defaults: defaults,
            notificationClient: ProjectRecordingFixtureNotifications(), applicationEvents: NotificationCenter(),
            workspaceEvents: NotificationCenter())
        defer { coordinator.shutdown() }
        let project = "Fictional Paper Crane"
        try coordinator.state.workspace.createProject(name: project, colorHex: "318C9C")
        coordinator.state.robotPlacement.setHome(.cameraIsland)
        try coordinator.autoCapture.authorizeScreenshotFolder(folder)
        @MainActor final class FixturePointer {
            var location: CGPoint
            init(_ location: CGPoint) { self.location = location }
        }
        let pointer = FixturePointer(CGPoint(x: first.frame.midX, y: first.frame.midY))
        coordinator.start(installMenu: false, installStatusItem: false, pointerPosition: { pointer.location })
        let presenter = coordinator.autoCaptureRobot
        let corners = coordinator.corners
        let scenarios: [(NSScreen, String?)] = [(first, nil)] + homes.map { ($0, project) }

        for (index, scenario) in scenarios.enumerated() {
            let (screen, destination) = scenario
            coordinator.state.libraryProject = destination
            let trigger = CornerGeometry.cameraIslandTriggerFrame(on: screen)
            let target: RobotRevealTarget = trigger == nil ? .corner(.topRight) : .cameraIsland
            pointer.location = trigger.map { CGPoint(x: $0.midX, y: $0.midY) }
                ?? CGPoint(x: screen.frame.maxX - 1, y: screen.frame.maxY - 1)
            corners.pollPointer(at: pointer.location, pressedMouseButtons: 0)
            if index == 0 {
                try expect(coordinator.autoCapture.settings.isPaused && !coordinator.autoCapture.isRunning,
                           "The pointer arrives at the Unfiled robot before recording starts")
                coordinator.state.toggleAutoCaptureFromHeader()
            }
            await settle()
            try expect(coordinator.autoCapture.isScreenshotsRunning && !coordinator.autoCapture.isClipboardRunning,
                       "The header monitors only the isolated screenshot folder")
            let binVisible = corners.bin.isVisible
            let actualDestination = corners.robot.recordingProjectName
            let binFrame = corners.bin.frame
            let centerOnScreen = screen.frame.contains(CGPoint(x: binFrame.midX, y: binFrame.midY))
            try expect(binVisible && actualDestination == destination && centerOnScreen,
                       "The active display shows the robot for the selected destination before the save; "
                           + "scenario=\(index), expectedDestination=\(String(describing: destination)), "
                           + "actualDestination=\(String(describing: actualDestination)), "
                           + "binVisible=\(binVisible), centerOnScreen=\(centerOnScreen), "
                           + "binFrame=\(binFrame), screenFrame=\(screen.frame), target=\(target), pointer=\(pointer.location), "
                           + "boardVisible=\(corners.board.isVisible), appHidden=\(NSApp.isHidden), "
                           + "paused=\(coordinator.autoCapture.settings.isPaused), running=\(coordinator.autoCapture.isRunning)")

            let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
                (index == 0 ? NSColor.systemPurple : NSColor.systemOrange).setFill()
                rect.fill()
                return true
            }
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "ProjectRecordingRobotTests", code: 8)
            }
            let priorIDs = Set(store.captures.map(\.id))
            try png.write(to: folder.appendingPathComponent("Fictional sample \(index).png"), options: .atomic)
            let deadline = Date().addingTimeInterval(5)
            while store.captures.count == index && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let saved = store.captures.filter { !priorIDs.contains($0.id) }
            try expect(saved.count == 1 && saved.first?.captureOrigin == .automaticScreenshot
                       && saved.first?.projectName == destination,
                       "Each screenshot creates one new caption in the selected destination, including Unfiled")
            try expect(presenter.currentSignReceipt == AutoCaptureSignReceipt(kind: .screenshot)
                       && presenter.panel.isVisible && presenter.performanceStartCount == index + 1
                       && presenter.presentationTarget == target && presenter.presentationScreen?.frame == screen.frame,
                       "A saved \(destination ?? "Unfiled") caption plays immediately on the recording robot's display with the pointer parked over its trigger")
            try expect(presenter.currentSignPerformance?.reduceMotion == true || presenter.signHasActiveAnimations,
                       "Normal motion installs the animated sign performance for the saved caption")
            for _ in 0..<4 {
                corners.pollPointer(at: pointer.location, pressedMouseButtons: 0)
                try await Task.sleep(for: .milliseconds(35))
                try expect(presenter.panel.isVisible && presenter.currentSignReceipt?.kind == .screenshot
                           && !corners.bin.isVisible && !presenter.isSuspendedForInteraction,
                           "Pointer samples over the home trigger keep the one active receipt uninterrupted")
            }
            let end = Date().addingTimeInterval(8)
            while presenter.panel.isVisible && Date() < end { try await Task.sleep(for: .milliseconds(50)) }
            await settle()
            try expect(!presenter.panel.isVisible && corners.robot.recordingProjectName == destination,
                       "Finishing the receipt restores the named sign or clears it for Unfiled")
            if destination != nil {
                try expect(corners.bin.isVisible && screen.frame.contains(CGPoint(x: corners.bin.frame.midX, y: corners.bin.frame.midY)),
                           "The held project sign returns to the same display")
            }
        }
    }

    private static func runChecks() async throws {
        try await savedCaptionAtRobotHome()
        try await recordingSignHitGeometry()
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
        try await recordingTransferOwnership(state: state, service: service, store: store,
                                             screen: screen, defaults: defaults, theme: theme)
        try await headerRecordingKeepsProjectSign(screen: screen)
        try await unavailableScreenshotStartupReleasesReminders(screen: screen)
        print("PASS: \(checks) project recording robot checks passed")
    }
}
