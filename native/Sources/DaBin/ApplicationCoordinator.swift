import AppKit
import Foundation
import Combine

/// The application's composition root. One session owns the archive, services,
/// state, native panels and event observers; SwiftUI views never create storage.
@MainActor
final class ApplicationCoordinator {
    let store: CaptureStore
    let previews: PreviewService
    let contentIndex: ContentIndexService
    let reminders: ReminderService
    let updates: SoftwareUpdateService
    let input: InputService
    let autoCapture: AutoCaptureService
    let autoCaptureRobot: AutoCaptureRobotPresenter
    let taskTimerRobot: TaskTimerRobotPresenter
    let reminderAlerts: ReminderAlertCoordinator
    let extendedView: CaptureExtendedWindowController
    let state: AppState
    let voiceTermination: VoiceSessionTermination
    private let sessionEvents: ApplicationSessionEvents
    let theme: ThemeSettings
    let robotPlacement: RobotPlacementSettings
    let corners: CornerController
    let commands: ApplicationMenu
    let statusBar: StatusBarController
    let shortcuts: GlobalShortcutService
    private var quietSubscription: AnyCancellable?
    private var confirmationSubscription: AnyCancellable?
    private var voicePresentationSubscription: AnyCancellable?
    private var captureStartupHold = false
    private var captureStartupRevision: UInt = 0
    private var placementSubscription: AnyCancellable?
    private var captureToolObservers: [NSObjectProtocol] = []
    private var startupDerivativeTask: Task<Void, Never>?
    private(set) var pendingStartupDerivativeCount = 0
    private let lifecycle: ReminderLifecycle
    private let applicationEvents: NotificationCenter
    private let workspaceEvents: NotificationCenter
    private let defaults: UserDefaults
    private(set) var isStarted = false
    private(set) var isStopped = false

    convenience init() throws {
        let archiveRoot = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false).appendingPathComponent("DaBin", isDirectory: true)
        let newArchive = !FileManager.default.fileExists(atPath: archiveRoot.appendingPathComponent("metadata.store").path)
        try self.init(store: CaptureStore(repairArchiveOnOpen: false))
        state.consumeFirstJobIntro = { [weak state] in
            guard let state else { return false }
            return WalkthroughFirstRun.consume(defaults: .standard,
                newEmptyArchive: newArchive && state.store.captures.isEmpty && state.store.trashedCaptures.isEmpty)
        }
    }

    init(store: CaptureStore, defaults: UserDefaults = .standard,
         notificationClient: ReminderNotificationClient? = nil,
         applicationEvents: NotificationCenter = .default,
         workspaceEvents: NotificationCenter = NSWorkspace.shared.notificationCenter,
         taskTimerPrimaryScreen: TaskTimerRobotPresenter.PrimaryScreenProvider? = nil,
         voiceTermination: VoiceSessionTermination? = nil) {
        self.store = store
        self.defaults = defaults
        self.applicationEvents = applicationEvents
        self.workspaceEvents = workspaceEvents
        let previews = PreviewService(store: store, defaults: defaults)
        let contentIndex = ContentIndexService(store: store)
        let reminders = notificationClient.map { ReminderService(store: store, client: $0) }
            ?? ReminderService(store: store)
        let updates = SoftwareUpdateService()
        let input = InputService(store: store)
        let autoInput = InputService(store: store)
        let autoCaptureSettings = AutoCaptureSettings(defaults: defaults)
        let autoCapture = AutoCaptureService(settings: autoCaptureSettings, input: autoInput)
        let theme = ThemeSettings(defaults: defaults)
        let quickAccess = QuickAccessSettings(defaults: defaults)
        let robotPlacement = RobotPlacementSettings(defaults: defaults)
        let taskTimerRobot = TaskTimerRobotPresenter(primaryScreen: taskTimerPrimaryScreen ?? { [weak robotPlacement] in
            AutoCaptureRobotGeometry.livePrimaryScreen(preferCameraIsland: robotPlacement?.home == .cameraIsland)
        },
            reduceMotion: { [weak quickAccess] in
                quickAccess?.quietMode == true || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            })
        let state = AppState(store: store, previews: previews, contentIndex: contentIndex,
                             imageSearch: LocalImageSearchController(storeRoot: store.root, defaults: defaults), reminders: reminders,
                             updates: updates, robotPlacement: robotPlacement,
                             autoCapture: autoCapture, quickAccessSettings: quickAccess,
                             workspaceZoom: WorkspaceZoomSettings(defaults: defaults),
                             reMarkableSync: ReMarkableSyncController(store: store, defaults: defaults),
                             aiWorkSync: AIWorkSyncController(store: store, defaults: defaults),
                             focusSessions: TaskFocusCoordinator(store: store, applicationEvents: applicationEvents,
                                 workspaceEvents: workspaceEvents), voiceRecordingDefaults: defaults)
        state.reMarkableSync.onWillUpdate = { [weak previews, weak contentIndex] capture in
            await previews?.cancel(for: capture.id)
            await contentIndex?.cancel(for: capture.id)
        }
        state.reMarkableSync.onDidUpdate = { [weak previews, weak contentIndex] captures in
            previews?.process(captures)
            contentIndex?.process(captures)
        }
        state.aiWorkSync.onImport = state.reMarkableSync.onDidUpdate
        autoCapture.projectProvider = { [weak state] in
            state?.libraryProject
        }
        let corners = CornerController(state: state, input: input, placementDefaults: defaults, theme: theme,
            nativeEvents: applicationEvents, workspaceEvents: workspaceEvents)
        let autoCaptureRobot = AutoCaptureRobotPresenter(
            primaryScreen: { [weak corners] in
                guard let screen = corners?.recordingCompanionScreen() else { return nil }
                return AutoCaptureRobotGeometry.screenValue(screen)
            },
            reduceMotion: { [weak quickAccess] in
                quickAccess?.quietMode == true || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            },
            accent: { [weak theme] in ThemeSettings.accentNSColor(for: theme?.selectedHex ?? ThemeSettings.defaultHex) },
            appearance: { [weak theme] in NSAppearance(named: theme?.darkModeEnabled == true ? .darkAqua : .aqua) })
        let reminderAlerts = ReminderAlertCoordinator(store: store)
        let extendedView = CaptureExtendedWindowController(state: state, theme: theme)
        self.reminderAlerts = reminderAlerts
        self.extendedView = extendedView
        self.previews = previews
        self.contentIndex = contentIndex
        self.reminders = reminders
        self.updates = updates
        self.input = input
        self.autoCapture = autoCapture
        self.autoCaptureRobot = autoCaptureRobot
        self.taskTimerRobot = taskTimerRobot
        self.state = state
        self.voiceTermination = voiceTermination ?? VoiceSessionTermination(recording: state.voiceRecording,
            transcription: state.voiceTranscription)
        self.sessionEvents = ApplicationSessionEvents(applicationEvents: applicationEvents,
            workspaceEvents: workspaceEvents, refreshCalendar: { [weak state] in state?.refreshCurrentDay() },
            maintainArchive: { [weak state] in _ = await state?.clipboardRetention.cleanup() })
        self.theme = theme
        self.robotPlacement = robotPlacement
        self.corners = corners
        autoCaptureRobot.onOpen = { [weak corners] in corners?.showBoard(immediate: true) }
        let targetProvider: @MainActor (AutoCaptureRobotScreen) -> RobotRevealTarget = { [weak corners, weak robotPlacement] screen in
            robotPlacement?.target(on: screen, preferred: corners?.companionRevealTarget(on: screen)) ?? .corner(.topRight)
        }
        autoCaptureRobot.targetProvider = targetProvider
        taskTimerRobot.targetProvider = targetProvider
        taskTimerRobot.islandPerch = { [weak corners] in corners?.robot.orbitPerch ?? .right }
        corners.onPointerSample = { [weak autoCaptureRobot, weak taskTimerRobot] point in
            autoCaptureRobot?.updatePointerAcceptance(at: point)
            if taskTimerRobot?.presentationTarget == .cameraIsland { taskTimerRobot?.updatePointerAcceptance(at: point) }
        }
        autoCaptureRobot.setProjectRecordingActive(false)
        state.onTaskCompleted = { [weak corners] in corners?.celebrateTaskCompletion() }
        state.onTaskTimerExpired = { [weak reminderAlerts] _ in reminderAlerts?.reconcile() }
        state.onOpenExtendedCapture = { [weak extendedView] capture, draft in
            extendedView?.show(capture: capture, draft: draft)
        }
        extendedView.onReturn = { [weak corners] in corners?.showBoard(immediate: true) }
        reminderAlerts.onAlertsChanged = { [weak taskTimerRobot] alerts, captureIDs in
            taskTimerRobot?.reconcile(validTaskIDs: captureIDs,
                validReminderReceiptIDs: Set(alerts.filter { $0.reminderRevision != nil }.map(\.id)),
                validFocusReceiptIDs: Set(alerts.filter { $0.reminderRevision == nil }.map(\.id)))
            for alert in alerts { _ = taskTimerRobot?.present(task: alert) }
        }
        taskTimerRobot.onAcknowledge = { [weak store, weak state] receipts in
            guard let store else { return false }
            let reminders = receipts.compactMap { receipt -> CaptureReminderOccurrence? in
                guard let revision = receipt.reminderRevision, let due = receipt.dueAt else { return nil }
                return CaptureReminderOccurrence(captureID: receipt.taskID, revision: revision, dueAt: due)
            }
            let focus = receipts.filter { $0.reminderRevision == nil }.map {
                CaptureFocusOccurrence(captureID: $0.taskID, completionID: $0.id)
            }
            do {
                _ = try store.acknowledgeAlerts(reminders: reminders, focus: focus)
                let remains = store.captures.contains { capture in
                    guard capture.deletedAt == nil, !capture.isTask || !capture.isCompleted else { return false }
                    let reminderPending = capture.reminderOccurrence.map { reminders.contains($0) } == true
                        && !capture.isReminderAcknowledged
                    let focusPending = capture.focusOccurrence.map { focus.contains($0) } == true
                        && capture.taskPlanning?.focusSession?.acknowledgedAt == nil
                    return reminderPending || focusPending
                }
                if remains { state?.reportFailure("The reminder could not be acknowledged yet. It remains available.") }
                return !remains
            } catch {
                state?.reportFailure("Could not acknowledge the reminder. Your alert is still available. \(error.localizedDescription)")
                return false
            }
        }
        taskTimerRobot.onAcknowledged = { [weak state, weak corners, weak extendedView] receipts in
            // The alert itself never activates the app. This follows an explicit click.
            guard let state, !receipts.isEmpty else { return }
            if receipts.count == 1 { state.openCapture(receipts[0].taskID) }
            corners?.showBoard(immediate: true)
            extendedView?.showCompletedReminders(receipts)
        }
        state.onToggleExpandedWindow = { [weak corners] in corners?.toggleExpandedWindow() }
        lifecycle = ReminderLifecycle { await reminders.reconcile() }
        corners.onWillOpenBoard = { [weak autoCaptureRobot, weak taskTimerRobot] in
            autoCaptureRobot?.suspendForBoard()
            taskTimerRobot?.suspendForBoard()
        }
        corners.onDidCloseBoard = { [weak autoCaptureRobot, weak taskTimerRobot] in
            taskTimerRobot?.resumeAfterBoard()
            autoCaptureRobot?.resumeAfterBoard()
        }
        autoCaptureRobot.onPresentationChanged = { [weak corners] visible in
            if visible { corners?.captureAnimationWillAppear() }
            else { corners?.refreshProjectRecording() }
        }
        corners.onRobotInteractionBegan = { [weak autoCaptureRobot, weak taskTimerRobot] in
            autoCaptureRobot?.suspendForInteraction()
            taskTimerRobot?.suspendForInteraction()
        }
        corners.onRobotInteractionEnded = { [weak autoCaptureRobot, weak taskTimerRobot] in
            taskTimerRobot?.resumeAfterInteraction()
            autoCaptureRobot?.resumeAfterInteraction()
        }
        corners.isCaptureRobotVisible = { [weak autoCaptureRobot] in autoCaptureRobot?.panel.isVisible == true }
        corners.isTaskTimerRobotVisible = { [weak taskTimerRobot] in taskTimerRobot?.panel.isVisible == true }
        taskTimerRobot.onPresentationChanged = { [weak autoCaptureRobot, weak corners] visible in
            if visible {
                autoCaptureRobot?.suspendForTaskTimer()
                corners?.captureAnimationWillAppear()
            } else {
                autoCaptureRobot?.resumeAfterTaskTimer()
                corners?.refreshProjectRecording()
            }
        }
        autoCapture.onCommitted = { [weak state] action in
            state?.didAutoCapture(action.captures)
        }
        autoCapture.onSaved = { [weak autoCaptureRobot, weak autoCapture] action in
            // One receipt is one action, including a grouped multi-file paste.
            guard let autoCapture,
                  autoCapture.isRunning, autoCapture.settings.isEnabled, !autoCapture.settings.isPaused,
                  let confirmation = AutoCaptureSignReceipt(savedAction: action) else { return }
            autoCaptureRobot?.setScreenCaptureInProgress(AutoCaptureScreenshotActivity.isSystemCaptureTool(
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier))
            _ = autoCaptureRobot?.present(confirmation: confirmation)
        }
        autoCapture.onFailure = { [weak state] message in
            state?.status = AppStatusMessage(text: "Auto Capture: \(message)", severity: .warning)
        }
        commands = ApplicationMenu(
            openDaily: { [weak corners] in corners?.openDaily() },
            openSearch: { [weak corners] in corners?.openSearch() },
            focusRobot: { [weak corners] in corners?.focusRobot() },
            checkForUpdates: { [weak state, weak corners] in
                state?.showSettings(.access)
                corners?.showBoard()
                state?.updates.checkForUpdates()
            },
            showSettings: { [weak state, weak corners] in state?.showSettings(); corners?.showBoard() },
            autoCapture: autoCapture, workspaceZoom: state.workspaceZoom
        )
        statusBar = StatusBarController(
            openDaily: { [weak corners] in corners?.openDaily() },
            showSettings: { [weak state, weak corners] in state?.showSettings(); corners?.showBoard() },
            quit: { NSApplication.shared.terminate(nil) },
            autoCapture: autoCapture,
            theme: theme
        )
        shortcuts = GlobalShortcutService(settings: quickAccess,
            search: { [weak corners] in corners?.openSearch() },
            capture: { [weak state, weak corners] in
                state?.openDaily()
                corners?.showBoard(immediate: true)
                state?.pasteClipboard()
            },
            fullScreen: { [weak corners] in corners?.toggleExpandedWindowFromShortcut() },
            recording: { [weak corners] in corners?.toggleRecordingFromShortcut() },
            fileToProject: { [weak state, weak corners] name in
                guard let state, let corners else { return }
                state.fileFromProjectShortcut(to: name, source: .current(board: corners.board))
            })
        corners.onProjectRecordingChanged = { [weak self] project, paused in
            self?.applyRecordingPresentation(project: project, paused: paused)
        }
        quietSubscription = quickAccess.$quietMode.sink { [weak autoCaptureRobot, weak taskTimerRobot] quiet in
            if quiet {
                // Published preferences announce before their stored value.
                DispatchQueue.main.async { autoCaptureRobot?.refreshMotionPreference() }
                taskTimerRobot?.refreshMotionPreference()
            }
        }
        confirmationSubscription = Publishers.CombineLatest4(autoCaptureSettings.$isEnabled,
            autoCaptureSettings.$isPaused, autoCapture.$isRunning, quickAccess.$quietMode)
            .sink { [weak self, weak state, weak corners, weak autoCaptureRobot, weak taskTimerRobot] enabled, paused, running, _ in
                self?.updateCaptureStartupHold(enabled: enabled, running: running)
                // Acquire the hold before Corner can synchronously publish a
                // sign change from the new pause value and old runtime value.
                if paused || self?.captureStartupHold == true { taskTimerRobot?.setCapturePaused(true) }
                let voiceOwnsRobot = state?.voiceRecording.showsRecorder == true
                corners?.setCapturePaused(paused)
                autoCaptureRobot?.setCapturePaused(paused || voiceOwnsRobot)
                autoCaptureRobot?.setConfirmationEnabled(enabled && running && !paused && !voiceOwnsRobot)
            }
        voicePresentationSubscription = state.voiceRecording.$phase.removeDuplicates().dropFirst()
            .sink { [weak self, weak autoCaptureRobot, weak taskTimerRobot] phase in
                if phase == .recording || phase == .paused {
                    // @Published emits before storage changes. Reserve the
                    // single companion immediately, then read settled state.
                    autoCaptureRobot?.setCapturePaused(true)
                    autoCaptureRobot?.setConfirmationEnabled(false)
                    taskTimerRobot?.setProjectRecordingActive(true)
                }
                DispatchQueue.main.async { [weak self] in self?.refreshRecordingPresentation() }
            }
        placementSubscription = robotPlacement.objectWillChange.receive(on: RunLoop.main)
            .sink { [weak autoCaptureRobot, weak taskTimerRobot] _ in
                // Apply both stored preferences after @Published's willSet.
                autoCaptureRobot?.placementDidChange()
                taskTimerRobot?.placementDidChange()
            }
    }

    /// Returns true once for this preference domain. AppDelegate uses the result
    /// to make a normal first launch discoverable; subsequent launches retain
    /// DaBin's quiet, corner-only behavior after the board is dismissed.
    func start(showDaily: Bool = false, installMenu: Bool = true, installStatusItem: Bool = true,
               pointerPosition: @escaping @MainActor @Sendable () -> NSPoint = { NSEvent.mouseLocation }) {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        if installMenu { commands.install(); shortcuts.start() }
        if installStatusItem { statusBar.install() }
        corners.start(pointerPosition: pointerPosition)
        state.focusSessions.start()
        sessionEvents.start()
        autoCapture.start()
        refreshRecordingPresentation(releasingStartupHold: true)
        installCaptureToolObservers()
        lifecycle.start(applicationEvents: applicationEvents, workspaceEvents: workspaceEvents)
        reminderAlerts.start(applicationEvents: applicationEvents, workspaceEvents: workspaceEvents)
        if showDaily { corners.openDaily() }
        prepareStartupDerivatives()
        store.startArchiveRepair()
        state.reMarkableSync.start()
        state.aiWorkSync.start()
        state.aiWorkSync.exportWatch.start()
    }

    /// Runtime publishers announce before storage changes. Keep protection for
    /// that synchronous transition, then settle success or failure once rather
    /// than treating an enabled-but-unavailable source as an endless startup.
    private func updateCaptureStartupHold(enabled: Bool, running: Bool) {
        captureStartupRevision &+= 1
        captureStartupHold = enabled && (!running || running != autoCapture.isRunning)
        guard captureStartupHold, isStarted, !isStopped else { return }
        let revision = captureStartupRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isStarted, !self.isStopped,
                  self.captureStartupRevision == revision else { return }
            self.refreshRecordingPresentation(releasingStartupHold: true)
        }
    }

    private func refreshRecordingPresentation(releasingStartupHold: Bool = false) {
        guard isStarted, !isStopped else { return }
        // Only explicit startup/voice transitions use this synchronous refresh.
        // General state changes belong to Corner's deduplicated projection.
        let revision = captureStartupRevision
        corners.refreshProjectRecording()
        // Establish the actual sign/voice owner while protection is still held.
        // Reentrant publications can create a newer handoff during that call.
        if releasingStartupHold, captureStartupRevision == revision {
            captureStartupRevision &+= 1
            captureStartupHold = false
        }
        let voice = state.voiceRecording
        applyRecordingPresentation(project: corners.robot.recordingProjectName,
            paused: voice.showsRecorder ? voice.isPaused : autoCapture.settings.isPaused)
    }

    private func applyRecordingPresentation(project: String?, paused: Bool) {
        guard isStarted, !isStopped else { return }
        let voiceOwnsRobot = state.voiceRecording.showsRecorder || corners.hasPersistentVoiceRecording
        let hold = paused || captureStartupHold
        // Acquire a new protection before releasing its predecessor. Neither
        // a paused sign nor a starting runtime may flash an overdue alarm.
        if hold { taskTimerRobot.setCapturePaused(true) }
        taskTimerRobot.content.setProjectRecording(projectName: project, isPaused: paused)
        taskTimerRobot.setProjectRecordingActive(voiceOwnsRobot || corners.hasPersistentProjectRecording)
        if !hold { taskTimerRobot.setCapturePaused(false) }
        autoCaptureRobot.setProjectRecordingActive(project != nil && !paused && !voiceOwnsRobot)
        autoCaptureRobot.setCapturePaused(paused || voiceOwnsRobot)
        autoCaptureRobot.setConfirmationEnabled(autoCapture.settings.isEnabled && autoCapture.isRunning
            && !paused && !voiceOwnsRobot)
    }

    /// Showing saved metadata does not wait for thousands of derivative checks.
    /// Normal capture/save paths still process their changed records immediately.
    private func prepareStartupDerivatives() {
        let ids = store.captures.map(\.id)
        pendingStartupDerivativeCount = ids.count
        guard !ids.isEmpty else { return }
        startupDerivativeTask = Task { @MainActor [weak self] in
            var offset = 0
            while offset < ids.count {
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return }
                guard !Task.isCancelled, let self, self.isStarted, !self.isStopped else { return }
                let end = min(ids.count, offset + 8)
                let current = ids[offset..<end].compactMap { self.store.currentCapture(id: $0) }
                self.previews.process(current)
                self.contentIndex.process(current)
                offset = end
                self.pendingStartupDerivativeCount = ids.count - offset
            }
            self?.startupDerivativeTask = nil
        }
    }

    /// A stopped session cannot reopen UI through stale notification callbacks
    /// or timer events. Scheduled reminders intentionally survive normal quit.
    @discardableResult
    func shutdown() -> Bool {
        guard !isStopped else { return true }
        // Synchronous disposal cannot discard a recorder's pending save or a
        // speech helper's cleanup. All callers share this admission boundary.
        guard voiceTermination.isQuiescent else { return false }
        finishShutdown()
        return true
    }

    func prepareForTermination(timeout: Duration = .seconds(60)) async -> VoiceQuitCoordinator.Outcome {
        await voiceTermination.prepare(timeout: timeout)
    }

    @discardableResult
    func shutdownAndWait(timeout: Duration = .seconds(60)) async -> VoiceQuitCoordinator.Outcome {
        let outcome = await prepareForTermination(timeout: timeout)
        guard outcome == .completed(true) else { return outcome }
        return .completed(shutdown())
    }

    /// macOS has already committed to ending this process, so it cannot wait
    /// for asynchronous saving. Preserve the recording recovery journal, cancel
    /// any speech child immediately, and use the same idempotent final teardown.
    func processWillTerminate() {
        state.voiceTranscription.cancel()
        finishShutdown()
    }

    private func finishShutdown() {
        guard !isStopped else { return }
        isStopped = true
        isStarted = false
        startupDerivativeTask?.cancel()
        startupDerivativeTask = nil
        pendingStartupDerivativeCount = 0
        sessionEvents.stop()
        state.clipboardRetention.shutdown()
        state.reMarkableSync.stop()
        state.aiWorkSync.exportWatch.stop()
        state.aiWorkSync.stop()
        store.cancelArchiveRepair()
        lifecycle.stop()
        reminderAlerts.stop()
        state.onOpenExtendedCapture = nil
        extendedView.shutdown()
        autoCapture.shutdown()
        shortcuts.stop()
        quietSubscription?.cancel(); quietSubscription = nil
        confirmationSubscription?.cancel(); confirmationSubscription = nil
        voicePresentationSubscription?.cancel(); voicePresentationSubscription = nil
        placementSubscription?.cancel(); placementSubscription = nil
        for observer in captureToolObservers { workspaceEvents.removeObserver(observer) }
        captureToolObservers.removeAll()
        state.onTaskTimerExpired = nil
        state.onTaskCompleted = nil
        state.focusSessions.shutdown()
        state.shutdownNotificationPresentation()
        taskTimerRobot.onPresentationChanged = nil
        taskTimerRobot.shutdown()
        autoCaptureRobot.shutdown()
        corners.shutdown()
        previews.shutdown()
        contentIndex.shutdown()
        updates.cancel()
        commands.uninstall()
        statusBar.uninstall()
    }

    var terminationBlock: String? {
        if state.isArchiveOperationRunning || state.isImporting { return "DaBin is saving your archive. Give it a moment to finish, then quit again." }
        return state.removingCaptureID == nil ? nil : "The capture and its reminder are being updated. Give DaBin a moment to finish, then quit again."
    }

    private func installCaptureToolObservers() {
        guard captureToolObservers.isEmpty else { return }
        autoCaptureRobot.setScreenCaptureInProgress(AutoCaptureScreenshotActivity.isSystemCaptureTool(
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier))
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            let observer = workspaceEvents.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, !self.isStopped,
                          let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    let isTool = AutoCaptureScreenshotActivity.isSystemCaptureTool(app.bundleIdentifier)
                    if name == NSWorkspace.didActivateApplicationNotification {
                        self.autoCaptureRobot.setScreenCaptureInProgress(isTool)
                    } else if isTool {
                        self.autoCaptureRobot.setScreenCaptureInProgress(name != NSWorkspace.didTerminateApplicationNotification)
                    }
                }
            }
            captureToolObservers.append(observer)
        }
    }
}
