import AppKit
import Foundation
import QuartzCore

@MainActor private final class IslandPointerNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

/// Fictional native views and synthetic pointer samples. Never reads the real
/// clipboard, moves the user's pointer, records the desktop or imports files.
@main @MainActor private final class IslandPointerInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = IslandPointerInteractionTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await Self.runChecks(); result = 0 }
            catch { fputs("FAIL: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "IslandPointerInteractionTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func waitUntil(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !predicate(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return predicate()
    }

    private static func checkPointerDelivery() async throws {
        var delivered: [CGPoint] = []
        let driver = RobotPointerDriver { delivered.append($0) }
        let initial = CGPoint(x: 1, y: 1)
        driver.submit(initial)
        try expect(delivered == [initial], "The first native pointer sample is delivered immediately")
        for i in 2...1_001 { driver.submit(CGPoint(x: i, y: -i)) }
        try expect(delivered.count == 1 && driver.hasPendingUpdate,
                   "A thousand native events coalesce into one pending frame")
        try await Task.sleep(for: .milliseconds(80))
        try expect(delivered.count == 2 && delivered.last == CGPoint(x: 1_001, y: -1_001),
                   "The last point in a burst is delivered without waiting for another event")
        try expect(!driver.hasPendingUpdate, "A still pointer leaves no scheduled work")
        driver.submit(CGPoint(x: CGFloat.nan, y: 1))
        try expect(!driver.hasPendingUpdate && delivered.count == 2, "Non-finite input never reaches the native renderer")
        driver.submit(CGPoint(x: 2, y: 2))
        driver.submit(CGPoint(x: 3, y: 3))
        let count = delivered.count
        driver.cancel()
        try await Task.sleep(for: .milliseconds(50))
        try expect(delivered.count == count && !driver.hasPendingUpdate,
                   "Cancellation removes a pending update without a late callback")
    }

    private static func checkIsland(on screen: NSScreen, camera: CGRect) async throws {
        let name = "DaBin.IslandPointerTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let placement = RobotPlacementSettings(defaults: defaults)
        placement.setHome(.cameraIsland)
        let service = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("No clipboard reads") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: IslandPointerNotifications()),
            robotPlacement: placement, autoCapture: service,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("No clipboard writes") }),
            quickAccessSettings: QuickAccessSettings(defaults: defaults), workspaceZoom: WorkspaceZoomSettings(defaults: defaults),
            folderOpener: { _ in fatalError("No external apps") })
        let controller = CornerController(state: state, input: InputService(store: store), placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults), animateRobotTransitions: false, robotReduceMotion: { false })
        controller.startWindowObservation()
        defer {
            controller.shutdown(); previews.shutdown(); service.shutdown()
            state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let start = Date().addingTimeInterval(-1)
        let leftEdge = CGPoint(x: camera.minX + 4, y: camera.minY - 1)
        for tick in 0...10 { controller.pollPointer(at: leftEdge, now: start.addingTimeInterval(Double(tick) * 0.1), pressedMouseButtons: 0) }
        try expect(controller.bin.isVisible && controller.robot.companionProgress == 1,
                   "Approaching the real camera edge reveals a fully interactive companion")
        let body = controller.robot.bodyBounds
        func screenPoint(_ local: CGPoint) -> CGPoint {
            controller.bin.convertPoint(toScreen: controller.robot.convert(local, to: nil))
        }
        let leftEye = CGPoint(x: body.midX - 8, y: body.midY)
        let rightEye = CGPoint(x: body.midX + 8, y: body.midY)
        try expect(controller.robot.containsInteraction(leftEye) && controller.robot.containsInteraction(rightEye),
                   "Both gaze probes are on the actual clickable robot")
        controller.handleNativePointer(at: screenPoint(leftEye))
        let gaze = controller.robot.motionState.pointer
        controller.handleNativePointer(at: screenPoint(rightEye))
        let gazeChanged = await waitUntil { controller.robot.motionState.pointer != gaze }
        try expect(gazeChanged,
                   "Native cursor motion changes gaze without the fallback timer")
        try expect(controller.robot.bodyBounds == body,
                   "Gaze reacts while the hovered click target stays fixed")
        guard let character = controller.robot.subviews.compactMap({ $0 as? RobotCharacterView }).first,
              let pose = character.currentCompanionPose, let rootLayer = controller.robot.layer,
              let artwork = character.layer?.sublayers?.first(where: { $0.name == "robot.artwork" }) else {
            throw NSError(domain: "IslandPointerInteractionTests", code: 2)
        }
        let grip = pose.grippingHandIndex == 0 ? pose.leftHand : pose.rightHand
        let hand = screenPoint(artwork.convert(grip, to: rootLayer))
        try expect(abs(hand.y - controller.bin.frame.maxY) < 1 && hand.x >= camera.minX && hand.x <= camera.maxX,
                   "The visible gripping hand stays attached to the island's safe underside: hand \(hand), stage \(controller.bin.frame)")
        try expect(controller.bin.frame.maxY <= min(camera.minY, screen.visibleFrame.maxY),
                   "The stage never covers the macOS menu bar")

        // Edge tracing moves the body, but an actual hover above kept it still.
        let before = controller.robot.bodyBounds.midX
        let rightEdge = CGPoint(x: camera.maxX - 4, y: camera.minY - 1)
        let tracing = Date()
        for tick in 0...10 { controller.pollPointer(at: rightEdge, now: tracing.addingTimeInterval(Double(tick) * 0.1), pressedMouseButtons: 0) }
        try expect(controller.robot.bodyBounds.midX > before + 10,
                   "Tracing the camera edge leads the robot across the island")
        let outside = CGPoint(x: screen.visibleFrame.minX + 100, y: screen.visibleFrame.minY + 100)
        controller.pollPointer(at: outside, now: tracing.addingTimeInterval(2), pressedMouseButtons: 0)
        controller.pollPointer(at: outside, now: tracing.addingTimeInterval(3), pressedMouseButtons: 0)
        try expect(!controller.bin.isVisible, "Leaving the island completes a finite retreat")

        // Keyboard reveal owns focus until the user actually moves the cursor.
        // That movement must hand control to the same anchored companion pose.
        let parked = NSEvent.mouseLocation
        controller.reveal(on: screen, target: .cameraIsland, focus: true, pointer: leftEdge)
        try expect(controller.bin.isVisible, "A stationary keyboard reveal stays available for pasting")
        try expect(character.currentCompanionPose?.handOpacity == 1 && controller.robot.companionProgress == 1,
                   "Keyboard reveal already grips the island instead of showing a floating idle sprite")
        let focusedBody = controller.robot.bodyBounds
        let candidate = screenPoint(CGPoint(x: focusedBody.midX + 8, y: focusedBody.midY))
        let approached = hypot(candidate.x - parked.x, candidate.y - parked.y) > 5 ? candidate
            : screenPoint(CGPoint(x: focusedBody.midX - 8, y: focusedBody.midY))
        controller.handleNativePointer(at: approached)
        let handedOff = await waitUntil {
            character.currentCompanionPose != nil && controller.robot.companionProgress == 1
                && controller.robot.motionState.pointer != .zero
        }
        try expect(handedOff,
                   "Moving after a keyboard reveal releases focus hold and restores the island's anchored cursor interaction")
        try expect(controller.robot.bodyBounds == focusedBody,
                   "Keyboard-to-cursor handoff preserves the visible perch and click target")
        var sampledPoints = 0
        controller.onPointerSample = { _ in sampledPoints += 1 }
        controller.handleNativePointer(at: rightEdge)
        controller.handleNativePointer(at: leftEdge)
        controller.showBoard(immediate: true)
        let atOpen = sampledPoints
        try await Task.sleep(for: .milliseconds(50))
        try expect(controller.board.isVisible && !controller.bin.isVisible && sampledPoints == atOpen,
                   "Opening the workspace cancels stale pointer delivery and leaves one visible surface")
        controller.dismiss()
        controller.handleNativePointer(at: rightEdge)
        controller.handleNativePointer(at: leftEdge)
        controller.shutdown()
        try await Task.sleep(for: .milliseconds(50))
        try expect(!controller.bin.isVisible && !controller.board.isVisible,
                   "A queued cursor frame cannot resurrect windows after shutdown")
    }

    private static func runChecks() async throws {
        try await checkPointerDelivery()
        var displays = 0
        for screen in NSScreen.screens {
            guard let camera = CornerGeometry.cameraIslandRect(on: screen) else { continue }
            try await checkIsland(on: screen, camera: camera)
            displays += 1
        }
        print("ISLAND_POINTER_HARDWARE_COVERAGE notchedDisplays=\(displays)")
        if displays == 0 { print("NOT VERIFIED: Native island cursor interaction requires a notched display.") }
        print("PASS: \(checks) island native pointer, coalescing, grip, click-target and shutdown checks")
        print("COMPLETE: IslandPointerInteractionTests finished every fixture and cleanup")
    }
}
