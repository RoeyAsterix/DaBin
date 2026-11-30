import AppKit
import CoreGraphics
import Foundation

@MainActor private final class PlacementFixtureNotifications: ReminderNotificationClient {
    private(set) var writes = 0
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { writes += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { writes += 1 }
    func removePending(_ identifiers: [String]) { writes += identifiers.count }
    func removeDelivered(_ identifiers: [String]) { writes += identifiers.count }
}

/// Settings and target policy are tested independently of the host's hardware.
/// Native panels then verify the same policy on every connected display. All
/// data/preferences belong to this fixture; no clipboard or archive is read.
@main @MainActor private final class RobotPlacementTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = RobotPlacementTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try Self.preferences()
                try Self.policyMatrix()
                try await Self.livePanels()
                print("PASS: \(Self.checks) robot placement checks")
                result = 0
            } catch {
                fputs("Robot placement QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: RobotPlacementTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "RobotPlacementTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func preferences() throws {
        let name = "DaBin.RobotPlacementTests.Preferences.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = RobotPlacementSettings(defaults: defaults)
        try expect(settings.home == .corners && settings.externalCorner == .topRight,
                   "Unset preferences preserve corners and the top-right external default")
        try expect(defaults.persistentDomain(forName: name) == nil,
                   "Reading defaults does not create a persisted profile")
        defaults.set("Fictional unrelated setting", forKey: "unrelated")
        for home in RobotHome.allCases {
            settings.setHome(home)
            for corner in ScreenCorner.allCases {
                settings.setExternalCorner(corner)
                let reopened = RobotPlacementSettings(defaults: defaults)
                try expect(settings.home == home && settings.externalCorner == corner
                           && reopened.home == home && reopened.externalCorner == corner,
                           "Every home/corner combination survives reopening: \(home)/\(corner)")
                try expect(defaults.string(forKey: RobotPlacementSettings.defaultsKey) == home.rawValue
                           && defaults.string(forKey: RobotPlacementSettings.externalCornerDefaultsKey) == corner.rawValue,
                           "Each choice has its own persisted key: \(home)/\(corner)")
            }
        }
        try expect(defaults.string(forKey: "unrelated") == "Fictional unrelated setting",
                   "Changing robot placement preserves unrelated preferences")

        defaults.removeObject(forKey: RobotPlacementSettings.externalCornerDefaultsKey)
        defaults.set(RobotHome.cameraIsland.rawValue, forKey: RobotPlacementSettings.defaultsKey)
        let legacy = RobotPlacementSettings(defaults: defaults)
        try expect(legacy.home == .cameraIsland && legacy.externalCorner == .topRight,
                   "A legacy island choice remains island-only without requiring migration")
        for invalid: Any in ["unknown-future-choice", 42, true, ["invalid": "value"]] {
            defaults.set(invalid, forKey: RobotPlacementSettings.defaultsKey)
            defaults.set(invalid, forKey: RobotPlacementSettings.externalCornerDefaultsKey)
            let before = defaults.persistentDomain(forName: name)! as NSDictionary
            let fallback = RobotPlacementSettings(defaults: defaults)
            try expect(fallback.home == .corners && fallback.externalCorner == .topRight,
                       "Malformed choices fall back to usable placement")
            try expect(before.isEqual(to: defaults.persistentDomain(forName: name)!),
                       "Reading malformed preferences does not rewrite the user's profile")
        }
        let isolated = RobotPlacementSettings(defaults: nil)
        isolated.setHome(.both)
        isolated.setExternalCorner(.bottomLeft)
        try expect(isolated.home == .both && isolated.externalCorner == .bottomLeft,
                   "Previews and tests can keep both choices entirely in memory")
    }

    private static func expectedTargets(home: RobotHome, externalCorner: ScreenCorner,
                                        island: Bool, builtIn: Bool) -> [RobotRevealTarget] {
        if !builtIn { return [.corner(externalCorner)] }
        switch home {
        case .corners: return ScreenCorner.allCases.map(RobotRevealTarget.corner)
        case .cameraIsland: return island ? [.cameraIsland] : [.corner(externalCorner)]
        case .both:
            return (island ? [.cameraIsland] : []) + ScreenCorner.allCases.map(RobotRevealTarget.corner)
        }
    }

    private static func policyMatrix() throws {
        let allTargets: [RobotRevealTarget] = [.cameraIsland] + ScreenCorner.allCases.map(RobotRevealTarget.corner)
        for home in RobotHome.allCases {
            for corner in ScreenCorner.allCases {
                let policy = RobotPlacementPolicy(home: home, externalCorner: corner)
                for builtIn in [false, true] {
                    for island in [false, true] {
                        let label = "\(home)/\(corner)/builtIn=\(builtIn)/island=\(island)"
                        let expected = expectedTargets(home: home, externalCorner: corner, island: island, builtIn: builtIn)
                        let actual = policy.targets(hasCameraIsland: island, isBuiltIn: builtIn)
                        try expect(actual.count == expected.count && expected.allSatisfy(actual.contains),
                                   "Only the chosen placement targets are available: \(label)")
                        let fallback = policy.target(hasCameraIsland: island, isBuiltIn: builtIn)
                        try expect(expected.contains(fallback), "Default access always reaches an allowed target: \(label)")
                        if !builtIn || home == .cameraIsland && !island {
                            try expect(fallback == .corner(corner), "Fallback honors the chosen external corner: \(label)")
                        } else if island && home != .corners {
                            try expect(fallback == .cameraIsland, "Island modes use the island as their default access target: \(label)")
                        }
                        for preferred in allTargets {
                            let target = policy.target(hasCameraIsland: island, isBuiltIn: builtIn, preferred: preferred)
                            try expect(expected.contains(target), "A stale preferred target cannot bypass the policy: \(label)/\(preferred)")
                            if expected.contains(preferred) {
                                try expect(target == preferred, "An allowed explicit target is preserved: \(label)/\(preferred)")
                            }
                        }
                    }
                }
            }
        }

        // Nonzero and negative desktop coordinates must not change the policy.
        let frame = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
        let visible = frame.insetBy(dx: 12, dy: 24)
        let housing = CGRect(x: frame.midX - 70, y: frame.maxY - 32, width: 140, height: 32)
        let trigger = CornerGeometry.cameraIslandTriggerFrame(cameraIsland: housing, visible: visible)
        try expect(trigger.minX == housing.minX && trigger.maxX == housing.maxX
                   && !trigger.contains(CGPoint(x: housing.minX - 1, y: housing.midY))
                   && !trigger.contains(CGPoint(x: housing.maxX + 1, y: housing.midY)),
                   "Approaching an app shortcut on either side cannot reveal the island robot")
        try expect(trigger.contains(CGPoint(x: housing.midX, y: housing.midY))
                   && trigger.contains(CGPoint(x: housing.midX, y: housing.minY - 6)),
                   "The physical island and its centered underside remain discoverable")
        for builtIn in [false, true] {
            let screen = AutoCaptureRobotScreen(displayID: 42, frame: frame, visibleFrame: visible,
                safeAreaTop: 32, isBuiltIn: builtIn, cameraIslandRect: housing)
            let settings = RobotPlacementSettings(defaults: nil)
            settings.setHome(.cameraIsland)
            settings.setExternalCorner(.bottomLeft)
            try expect(settings.target(on: screen, preferred: .corner(.topRight))
                       == (builtIn ? .cameraIsland : .corner(.bottomLeft)),
                       "Screen-value placement distinguishes physical built-in housing from external geometry")
        }
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(70)) }

    private static func livePanels() async throws {
        try expect(!NSScreen.screens.isEmpty, "A native display is required for live placement checks")
        let name = "DaBin.RobotPlacementTests.Panels.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinRobotPlacement-\(UUID())")
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let notifications = PlacementFixtureNotifications()
        let placement = RobotPlacementSettings(defaults: defaults)
        let service = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Placement QA must not read a clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: notifications),
            robotPlacement: placement, autoCapture: service,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Placement QA must not write a clipboard") }),
            quickAccessSettings: QuickAccessSettings(defaults: defaults), workspaceZoom: WorkspaceZoomSettings(defaults: defaults),
            folderOpener: { _ in fatalError("Placement QA must not open another application") })
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        let controller = CornerController(state: state, input: InputService(store: store), placementDefaults: defaults,
            theme: theme, animateRobotTransitions: false, robotReduceMotion: { true })
        controller.startWindowObservation()
        defer {
            controller.shutdown(); previews.shutdown(); service.shutdown()
            state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        var externalDisplays = 0
        for screen in NSScreen.screens {
            let builtIn = isBuiltIn(screen)
            if !builtIn { externalDisplays += 1 }
            let island = CornerGeometry.cameraIslandRect(on: screen) != nil
            for home in RobotHome.allCases {
                placement.setHome(home)
                for corner in ScreenCorner.allCases {
                    placement.setExternalCorner(corner)
                    await settle()
                    let expected = expectedTargets(home: home, externalCorner: corner, island: island, builtIn: builtIn)
                    try expect(!controller.bin.isVisible || expected.contains(controller.companionRevealTarget),
                               "A settings change cannot leave the prior forbidden robot visible")
                    // Deliberately request a target that may now be forbidden.
                    // This exercises controller normalization, not only policy helpers.
                    controller.reveal(on: screen, target: .cameraIsland)
                    try expect(controller.bin.isVisible && !controller.board.isVisible,
                               "Placement reveals exactly the robot without opening the board")
                    try expect(expected.contains(controller.companionRevealTarget),
                               "Live reveal obeys \(home)/\(corner) on \(screen.localizedName)")
                    if !builtIn || home == .cameraIsland && !island {
                        try expect(controller.companionRevealTarget == .corner(corner),
                                   "The live fallback uses the selected corner, including after switching")
                    }
                    let frame = CornerGeometry.robotFrame(target: controller.companionRevealTarget, on: screen)
                    try expect(controller.bin.frame == frame,
                               "The actual native panel matches the normalized target geometry")
                    if controller.companionRevealTarget == .cameraIsland,
                       let housing = CornerGeometry.cameraIslandRect(on: screen) {
                        let menuBottom = min(housing.minY, screen.visibleFrame.maxY)
                        try expect(controller.bin.frame.maxY <= menuBottom && controller.bin.level == .floating,
                                   "The real island window never covers or outranks a menu-bar app shortcut")
                        let region = controller.bin.convertToScreen(controller.robot.convert(
                            controller.robot.interactionBounds, to: nil))
                        try expect(region.maxY <= menuBottom,
                                   "The actual robot's click/drop regions stay below the macOS menu bar")
                    }
                    if controller.companionRevealTarget != .cameraIsland {
                        try expect(controller.robot.orbitLayout == nil,
                                   "A corner reveal removes stale camera-island artwork")
                    }
                    let requestedCorner = builtIn ? corner : (corner == .topLeft ? ScreenCorner.bottomRight : .topLeft)
                    controller.reveal(on: screen, corner: requestedCorner)
                    let cornerTarget: RobotRevealTarget = expected.contains(.corner(requestedCorner))
                        ? .corner(requestedCorner) : expected.contains(.cameraIsland) ? .cameraIsland : .corner(corner)
                    try expect(controller.companionRevealTarget == cornerTarget
                               && controller.bin.frame == CornerGeometry.robotFrame(target: cornerTarget, on: screen),
                               "Explicit corner access honors Island-only, Both and the external corner override")
                    try expect(controller.bin.isVisible && !controller.board.isVisible,
                               "Moving between allowed targets keeps one robot surface")
                    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
                    await settle()
                    try expect(!controller.bin.isVisible || expected.contains(controller.companionRevealTarget),
                               "Screen-change reconciliation preserves the selected placement")
                    try expect(!controller.board.isVisible, "Display reconciliation cannot unexpectedly open the board")
                }
            }
        }
        if externalDisplays == 0 {
            print("NOT VERIFIED: native external-corner switching requires an attached external display; pure external geometry/policy checks ran.")
        }
        try expect(store.captures.isEmpty && notifications.writes == 0,
                   "Placement changes never create captures or request notifications")
        controller.shutdown()
        try expect(controller.isShutDown && !controller.bin.isVisible && !controller.board.isVisible,
                   "Controller shutdown removes every owned native panel")
    }
}
