import AppKit
import Foundation

@MainActor private final class DesktopFixtureNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { fatalError("No permission prompts in desktop fixtures") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { fatalError("No system reminders in desktop fixtures") }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Hidden native surfaces and private notification centers qualify observation
/// ownership without activating DaBin, moving the pointer or reading a clipboard.
@main @MainActor final class DesktopPresentationTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = DesktopPresentationTests()
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            } catch {
                fputs("Desktop presentation QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: DesktopPresentationTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(wake, atStart: true) }
        }
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else {
            throw NSError(domain: "DesktopPresentationTests", code: checks,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(condition(), message)
    }

    /// Allow the production 40 ms layout debounce and ordinary main-loop work
    /// to settle. This is scheduling eligibility, not a frame-time benchmark.
    private static func settle() async throws { try await Task.sleep(for: .milliseconds(180)) }

    private static func syntheticImage() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32) else {
            throw NSError(domain: "DesktopPresentationTests", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Could not create the synthetic image fixture"])
        }
        for y in 0..<2 { for x in 0..<2 { bitmap.setColor(.purple, atX: x, y: y) } }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DesktopPresentationTests", code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Could not encode the synthetic image fixture"])
        }
        return data
    }

    private static func sessionEventOwnership() async throws {
        let applicationEvents = NotificationCenter(), workspaceEvents = NotificationCenter()
        var calendarRefreshes = 0, maintenanceStarts = 0, maintenanceCancellations = 0
        let events = ApplicationSessionEvents(applicationEvents: applicationEvents, workspaceEvents: workspaceEvents,
            refreshCalendar: { calendarRefreshes += 1 }, maintainArchive: {
                maintenanceStarts += 1
                do { try await Task.sleep(for: .seconds(60)) }
                catch { maintenanceCancellations += 1 }
            })
        defer { events.stop() }
        applicationEvents.post(name: .NSCalendarDayChanged, object: nil)
        workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await settle()
        try expect(calendarRefreshes == 0 && maintenanceStarts == 0,
                   "Construction and pre-start events cannot refresh the calendar or start maintenance")

        events.start(); events.start()
        try await wait("Explicit start runs one startup maintenance operation") { maintenanceStarts == 1 }
        try expect(calendarRefreshes == 1, "Idempotent start refreshes the calendar once")
        for name in [Notification.Name.NSCalendarDayChanged, NSApplication.didBecomeActiveNotification,
                     Notification.Name.NSSystemTimeZoneDidChange] {
            applicationEvents.post(name: name, object: nil)
        }
        workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await wait("Each private application/workspace event is delivered exactly once") { calendarRefreshes == 5 }

        // Delivery is queued on the main run loop. Terminal stop must cancel
        // both this pending event and an already-started maintenance operation.
        applicationEvents.post(name: .NSCalendarDayChanged, object: nil)
        events.stop(); events.stop(); events.start()
        try await wait("Stopping cancels the owned in-flight maintenance task") { maintenanceCancellations == 1 }
        workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await settle()
        try expect(calendarRefreshes == 5 && maintenanceStarts == 1,
                   "Stopped session events ignore queued/new deliveries and cannot restart")

        var queuedMaintenanceStarts = 0, queuedCalendarRefreshes = 0
        let queued = ApplicationSessionEvents(applicationEvents: applicationEvents, workspaceEvents: workspaceEvents,
            refreshCalendar: { queuedCalendarRefreshes += 1 }, maintainArchive: { queuedMaintenanceStarts += 1 })
        queued.start(); queued.stop()
        applicationEvents.post(name: .NSCalendarDayChanged, object: nil)
        try await settle()
        try expect(queuedCalendarRefreshes == 1 && queuedMaintenanceStarts == 0,
                   "Stop invalidates startup maintenance before its first main-actor turn")
    }

    private static func receiptScopeAndAutomaticExpansion(state: AppState, store: CaptureStore,
                                                          controller: CornerController) async throws {
        let calendar = Calendar.current
        state.route = .daily; state.filter = .all
        state.selectedDay = calendar.startOfDay(for: state.selectedDay)
        state.libraryProject = nil
        try state.workspace.selectProject(nil, unfiledOnly: false)
        let filed = try store.createNote(text: "Fictional filed reference", at: state.selectedDay, projectName: "Second")
        let unfiled = try store.createNote(text: "Fictional unfiled reference", at: state.selectedDay)
        try await settle()
        let allIDs = Set(state.dailyCaptureSnapshot.captures.map(\.id))
        try expect(allIDs.contains(filed.id) && allIDs.contains(unfiled.id),
                   "All projects includes both filed and unfiled receipts on the selected day")
        let route = state.route, date = state.selectedDay
        let allProjectLayout = state.desktopLayoutInputs
        let beforeScopeLayout = controller.layoutRequestCount
        try state.workspace.selectProject(nil, unfiledOnly: true)
        let unfiledIDs = Set(state.dailyCaptureSnapshot.captures.map(\.id))
        try expect(state.libraryProject == nil && state.route == route && state.selectedDay == date
                   && unfiledIDs.contains(unfiled.id) && !unfiledIDs.contains(filed.id)
                   && state.desktopLayoutInputs != allProjectLayout,
                   "All projects to Unfiled changes real receipt membership and layout identity with the same nil project and date")
        try await wait("The Unfiled-only scope requests native layout without a project or route change") {
            controller.layoutRequestCount > beforeScopeLayout
        }

        try state.workspace.selectProject(nil, unfiledOnly: false)
        guard let isolatedDay = calendar.date(byAdding: .day, value: -2, to: state.selectedDay),
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: isolatedDay) else {
            throw NSError(domain: "DesktopPresentationTests", code: -4,
                userInfo: [NSLocalizedDescriptionKey: "Could not construct the fictional automatic-hour date"])
        }
        state.selectedDay = calendar.startOfDay(for: isolatedDay)
        var automatic: [Capture] = []
        for index in 0..<4 {
            let receipt = CaptureReceiptContext.automatic(.automaticClipboard)
            automatic += try store.capture(text: "Fictional automatic reference \(index)",
                at: noon.addingTimeInterval(Double(index * 60)), receipt: receipt)
        }
        try await settle()
        guard let target = automatic.first else {
            throw NSError(domain: "DesktopPresentationTests", code: -5,
                userInfo: [NSLocalizedDescriptionKey: "The automatic fixture did not create its receipts"])
        }
        let hour = AutomaticHourKey(capture: target)
        let collapsedIDs = Set(state.dailyCaptureSnapshot.captures.map(\.id))
        let grouped = state.dailyCaptureSnapshot.cards.contains { card in
            if case .automaticHour(let group) = card { return group.id == hour && group.actions.count == 4 }
            return false
        }
        try expect(grouped && !state.isHourlyGroupExpanded(hour)
                   && collapsedIDs == Set(automatic.map(\.id)),
                   "Four fictional receipt actions form one collapsed hour on an otherwise empty day")
        let collapsedHeight = CornerGeometry.dailyPanelHeight(for: state)
        let collapsedLayout = state.desktopLayoutInputs
        let originalDay = state.selectedDay
        let originalRevision = state.captureLayoutRevision
        let beforeExpansionLayout = controller.layoutRequestCount
        state.showCaptureDay(target)
        let expandedHeight = CornerGeometry.dailyPanelHeight(for: state)
        try expect(state.route == .daily && state.selectedDay == originalDay && state.filter == .all
                   && state.libraryProject == nil && state.captureLayoutRevision == originalRevision
                   && state.isHourlyGroupExpanded(hour)
                   && Set(state.dailyCaptureSnapshot.captures.map(\.id)) == collapsedIDs
                   && expandedHeight > collapsedHeight && state.desktopLayoutInputs != collapsedLayout,
                   "Showing an already selected automatic receipt expands real hour geometry without changing membership, destination or layout revision")
        try await wait("The expanded-hour presentation requests native layout with otherwise identical inputs") {
            controller.layoutRequestCount > beforeExpansionLayout
        }
    }

    private static func desktopObservation(root: URL) async throws {
        let suite = "DaBin.DesktopPresentation.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw NSError(domain: "DesktopPresentationTests", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Could not create isolated preferences"])
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let previews = PreviewService(store: store, defaults: defaults)
        let input = InputService(store: store)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Desktop fixtures never read the user clipboard") },
            sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: DesktopFixtureNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Desktop fixtures never write the clipboard") }),
            quickAccessSettings: QuickAccessSettings(defaults: defaults),
            workspaceZoom: WorkspaceZoomSettings(defaults: defaults),
            folderOpener: { _ in fatalError("Desktop fixtures never open Finder") })
        let nativeEvents = NotificationCenter(), workspaceEvents = NotificationCenter()
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults), animateRobotTransitions: false,
            nativeEvents: nativeEvents, workspaceEvents: workspaceEvents, robotReduceMotion: { true })
        defer {
            controller.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            auto.shutdown(); previews.shutdown()
        }
        try state.workspace.createProject(name: "First", colorHex: "556677")
        try state.workspace.createProject(name: "Second", colorHex: "778899")
        state.libraryProject = "First"
        let beforeStartLayout = controller.layoutRequestCount
        let beforeStartRecording = controller.recordingPresentationRefreshCount
        nativeEvents.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        state.route = .daily; state.filter = .text
        controller.refreshProjectRecording()
        try await settle()
        try expect(controller.screenChangeEventCount == 0
                   && controller.layoutRequestCount == beforeStartLayout
                   && controller.recordingPresentationRefreshCount == beforeStartRecording,
                   "Before start, private display events and state changes cannot queue native presentation work")
        try expect(!controller.board.isVisible && !controller.bin.isVisible,
                   "Construction and pre-start state changes keep both panels hidden")

        controller.startWindowObservation(); controller.startWindowObservation()
        try await wait("Observation start seeds one settled layout input") { controller.layoutRequestCount > beforeStartLayout }
        try await settle()
        let initialScreens = controller.screenChangeEventCount
        nativeEvents.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await wait("Idempotent start owns exactly one private display observer") {
            controller.screenChangeEventCount == initialScreens + 1
        }
        try expect(!controller.board.isVisible && !controller.bin.isVisible,
                   "Native observation and a private display change do not activate or show a panel")

        state.status = AppStatusMessage(text: "First fictional status", severity: .success)
        try await settle()
        let quietLayout = controller.layoutRequestCount
        let quietRecording = controller.recordingPresentationRefreshCount
        let layoutIdentity = state.desktopLayoutInputs
        state.query = "Unrelated draft query"
        state.newNoteText = "Unrelated fictional note draft"
        state.status = AppStatusMessage(text: "Replacement fictional status", severity: .success)
        try await settle()
        try expect(state.notificationMessage != nil && state.desktopLayoutInputs == layoutIdentity,
                   "Query/note/status text edits retain the same layout identity while notification presence is unchanged")
        try expect(controller.layoutRequestCount == quietLayout
                   && controller.recordingPresentationRefreshCount == quietRecording,
                   "Unrelated draft and status text edits do not request native layout or recording refresh")
        state.status = nil; state.query = ""; state.newNoteText = ""
        try await settle()

        var count = controller.layoutRequestCount
        state.route = .library
        try await wait("Changing route requests native layout") { controller.layoutRequestCount > count }
        count = controller.layoutRequestCount
        state.route = .daily
        try await wait("Returning to Day requests native layout") { controller.layoutRequestCount > count }
        count = controller.layoutRequestCount
        state.selectedDay = Calendar.current.date(byAdding: .day, value: -1, to: state.selectedDay)!
        try await wait("Changing the displayed day requests native layout") { controller.layoutRequestCount > count }
        count = controller.layoutRequestCount
        state.filter = .all
        try await wait("Changing the displayed type filter requests native layout") { controller.layoutRequestCount > count }

        count = controller.layoutRequestCount
        let capture = try store.createNote(text: "A fictional project reference", at: state.selectedDay, projectName: "First")
        try await wait("A newly committed timeline capture requests native layout") { controller.layoutRequestCount > count }
        count = controller.layoutRequestCount
        state.togglePinned(capture)
        try await wait("A persisted pin change requests native layout") { controller.layoutRequestCount > count }
        try expect(capture.isPinned, "The pin action changes the retained capture")
        count = controller.layoutRequestCount
        state.toggleMinimized(capture)
        try await wait("A persisted minimize change requests native layout") { controller.layoutRequestCount > count }
        try expect(capture.isMinimized, "The minimize action changes the retained capture")

        count = controller.layoutRequestCount
        let visibilityBefore = state.workspace.cardVisibilityRevision
        _ = try store.manageCards(captureIDs: [capture.id], notes: [], action: .archive, workspace: state.workspace)
        try await wait("Archiving a timeline card requests native layout") { controller.layoutRequestCount > count }
        try expect(state.workspace.cardVisibilityRevision > visibilityBefore
                   && state.workspace.snapshot.archivedCaptureIDs?.contains(capture.id) == true,
                   "A committed archive operation invalidates the card visibility identity")

        count = controller.layoutRequestCount
        let recordingBeforeProject = controller.recordingPresentationRefreshCount
        state.libraryProject = "Second"
        try await wait("Project selection refreshes native layout and the recording destination") {
            controller.layoutRequestCount > count && controller.recordingPresentationRefreshCount > recordingBeforeProject
        }
        try await settle()
        let layoutBeforeColor = controller.layoutRequestCount
        let recordingBeforeColor = controller.recordingPresentationRefreshCount
        try state.workspace.setProjectColor(hex: "4455AA", for: "Second")
        try await wait("The selected project's color refreshes recording presentation") {
            controller.recordingPresentationRefreshCount > recordingBeforeColor
        }
        try await settle()
        try expect(controller.layoutRequestCount == layoutBeforeColor,
                   "A recording-sign color change does not request window geometry")
        let recordingBeforeOtherColor = controller.recordingPresentationRefreshCount
        try state.workspace.setProjectColor(hex: "223344", for: "First")
        try await settle()
        try expect(controller.layoutRequestCount == layoutBeforeColor
                   && controller.recordingPresentationRefreshCount == recordingBeforeOtherColor,
                   "Changing another project's color cannot refresh the current window or recording sign")

        try await receiptScopeAndAutomaticExpansion(state: state, store: store, controller: controller)

        let parent = try store.createTask(text: "Task with a retained image", projectName: "Second")
        let clock = Date()
        let focus = TaskFocusSession(remainingSeconds: 60, endAt: clock.addingTimeInterval(60))
        try store.setTaskFocus(parent, session: focus, durationMinutes: 1)
        let image = try await store.importData(syntheticImage(), filename: "Synthetic attachment.png", projectName: "Second")
        try store.attachCapture(image, to: parent)
        count = controller.layoutRequestCount
        state.openCaptureDetails(parent.id)
        try await wait("Opening the parent task reconciles its native detail layout") { controller.layoutRequestCount > count }
        try await settle()
        let reader = state.captureZoomState(for: parent)
        try expect(state.route == .detail && state.selectedCapture?.id == parent.id
                   && CaptureCardPreviewPolicy.primaryReadingCapture(store: store, capture: parent).id == image.id
                   && reader.allowsMagnification,
                   "The unchanged parent task initially reads its retained image attachment")
        let detailIdentity = state.desktopLayoutInputs
        let detailLayout = controller.layoutRequestCount
        let detailRecording = controller.recordingPresentationRefreshCount
        state.selectedDraft?.title = "Unsaved fictional task title"
        state.selectedDraft?.commentComposer = "Unsaved fictional comment"
        reader.textSelections = [NSValue(range: NSRange(location: 2, length: 0))]
        reader.textReadingOrigin = CGPoint(x: 0, y: 20)
        let firstClock = TaskFocusSession.clock(focus.remaining(at: clock))
        let nextClock = TaskFocusSession.clock(focus.remaining(at: clock.addingTimeInterval(1)))
        try await settle()
        try expect(firstClock != nextClock && state.desktopLayoutInputs == detailIdentity
                   && controller.layoutRequestCount == detailLayout
                   && controller.recordingPresentationRefreshCount == detailRecording,
                   "Unsaved task text, local reader selection and derived countdown text leave native presentation quiet")

        count = controller.layoutRequestCount
        try store.moveToTrash(image)
        try expect(state.route == .detail && state.selectedCapture?.id == parent.id
                   && state.desktopLayoutInputs != detailIdentity,
                   "Removing the primary attachment invalidates detail layout without changing parent or route")
        try await wait("Primary attachment removal requests native detail reconciliation") { controller.layoutRequestCount > count }
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(store: store, capture: parent).id == parent.id
                   && !state.captureZoomState(for: parent).allowsMagnification,
                   "The same task falls back to its nonmagnifiable text when its image is removed")

        state.route = .weekly
        controller.shutdown()
        let stoppedLayout = controller.layoutRequestCount
        let stoppedRecording = controller.recordingPresentationRefreshCount
        let stoppedScreens = controller.screenChangeEventCount
        state.route = .daily; state.filter = .links
        nativeEvents.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        controller.startWindowObservation()
        try await settle()
        try expect(controller.layoutRequestCount == stoppedLayout
                   && controller.recordingPresentationRefreshCount == stoppedRecording
                   && controller.screenChangeEventCount == stoppedScreens,
                   "Terminal shutdown cancels queued layout and rejects new native events or observation startup")
        try expect(!controller.board.isVisible && !controller.bin.isVisible,
                   "Every desktop fixture remains hidden through cleanup")
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinDesktopPresentation-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try await sessionEventOwnership()
        try await desktopObservation(root: root.appendingPathComponent("Archive"))
        print("PASS: \(checks) desktop observation, selective native presentation and session-event lifecycle checks; hidden fictional fixtures only.")
    }
}
