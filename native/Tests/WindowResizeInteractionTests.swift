import AppKit
import Foundation

@MainActor private final class ResizeReminderClient: ReminderNotificationClient {
    private(set) var permissionRequests = 0
    private(set) var additions = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { permissionRequests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { additions += 1 }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// WindowServer ownership is checked with two overlapping private windows.
/// DABIN_WINDOWSERVER_RESIZE_QA=1 also exercises native pointer dispatch;
/// DABIN_WINDOWSERVER_CROSS_DISPLAY_QA=1 streams drags between two displays.
/// --preview leaves only the isolated, empty QA board.
@main private enum WindowResizeInteractionTests {
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "WindowResizeInteractionTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    @MainActor private static func event(_ type: NSEvent.EventType, at screenPoint: CGPoint,
                                        in window: NSWindow, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screenPoint),
            modifierFlags: [], timestamp: 10, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
    }

    @MainActor private static func screenPoint(_ point: CGPoint, in view: NSView) -> CGPoint {
        view.window!.convertPoint(toScreen: view.convert(point, to: nil))
    }

    private static func area(_ frame: CGRect) -> CGFloat {
        frame.isNull ? 0 : max(0, frame.width) * max(0, frame.height)
    }

    @MainActor private static func baseFrame(on screen: NSScreen) -> CGRect {
        let visible = screen.visibleFrame
        let width = min(600, visible.width - 120)
        let height = min(560, visible.height - 120)
        // Borderless AppKit windows resolve their origins to whole logical
        // points. Keep the fixture on that grid so exact opposite-anchor
        // checks measure the gesture rather than native origin rounding.
        return CGRect(x: floor(visible.midX - width / 2), y: floor(visible.midY - height / 2),
                      width: width, height: height)
    }

    @MainActor private static func settle() {
        let end = Date().addingTimeInterval(0.10)
        while Date() < end {
            _ = RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.01)))
        }
    }

    @MainActor static func main() {
        do {
            try verifyWindowInteractions()
        } catch {
            fputs("Window resize QA failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    @MainActor private static func verifyWindowInteractions() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-Resize-QA-\(UUID())")
        let suite = "DaBinResizeQA.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        let reminders = ResizeReminderClient()
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Promises"))
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: reminders),
            robotPlacement: RobotPlacementSettings(defaults: defaults),
            captureClipboard: CaptureClipboardService(writer: { _ in true }),
            quickAccessSettings: QuickAccessSettings(defaults: defaults), manualInput: input)
        #if DABIN_BUBBLE_QA
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        #else
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        #endif
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: theme,
            animateRobotTransitions: false, robotReduceMotion: { true })
        controller.startWindowObservation()
        defer { controller.shutdown(); previews.shutdown() }
        let screens = NSScreen.screens.filter {
            $0.visibleFrame.width >= BoardResizeGeometry.minimumSize.width + 120
                && $0.visibleFrame.height >= BoardResizeGeometry.minimumSize.height + 120
        }
        guard let screen = screens.first else {
            throw NSError(domain: "WindowResizeInteractionTests", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "A display with room around the minimum window size is required"])
        }
        controller.reveal(on: screen, corner: .topRight)
        state.openDaily()
        controller.openDaily()
        controller.board.title = "DaBin resize QA"
        controller.resizeBoardFromUser(to: baseFrame(on: screen))
        controller.finishBoardResize()
        settle()

        if CommandLine.arguments.contains("--preview") || Bundle.main.bundleIdentifier == "com.dabin.mac.qa.resize" {
            print("PREVIEW: isolated empty DaBin resize QA window; archive=\(root.path)")
            fflush(stdout)
            app.run()
            return
        }

        try verifyWindowServerResize(controller: controller, theme: theme, screen: screen)
        if ProcessInfo.processInfo.environment["DABIN_WINDOWSERVER_CROSS_DISPLAY_QA"] == "1" {
            try verifyWindowServerDisplayTransfer(controller: controller, screens: screens, theme: theme, defaults: defaults)
        }

        let frame = controller.appFrame
        let board = controller.board
        let initial = baseFrame(on: screen)
        let corners: [BoardResizeGeometry.Edge] = [[.left, .top], [.right, .top], [.left, .bottom], [.right, .bottom]]
        try verifyMenuDuringResize(controller: controller, screen: screen)
        for (index, corner) in corners.enumerated() {
            state.openDaily()
            controller.resizeBoardFromUser(to: initial)
            controller.finishBoardResize()
            frame.layoutSubtreeIfNeeded()
            let content = RobotAppFrameView.contentRect(in: frame.bounds)
            let local = CGPoint(x: corner.contains(.left) ? content.minX : content.maxX,
                                y: corner.contains(.top) ? content.maxY : content.minY)
            let start = screenPoint(local, in: frame)
            let change = CGPoint(x: corner.contains(.left) ? -25 : 25,
                                 y: corner.contains(.top) ? 20 : -20)
            let finish = CGPoint(x: start.x + change.x, y: start.y + change.y)
            let expected = BoardResizeGeometry.resized(initial, edge: corner, delta: change, visible: screen.visibleFrame)
            let hitPoint = frame.superview.map { frame.convert(local, to: $0) } ?? local
            try expect(frame.hitTest(hitPoint) === frame, "Visible corner \(index) is a native resize target")
            frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
            frame.mouseDragged(with: event(.leftMouseDragged, at: finish, in: board))
            try expect(board.frame == expected && expected.width > initial.width && expected.height > initial.height,
                       "Corner \(index) changes both dimensions through actual native drag events; actual=\(board.frame), expected=\(expected), initial=\(initial), bounds=\(frame.bounds), start=\(start), finish=\(finish), screen=\(screen.visibleFrame)")
            try expect((corner.contains(.left) ? board.frame.maxX == initial.maxX : board.frame.minX == initial.minX)
                       && (corner.contains(.top) ? board.frame.minY == initial.minY : board.frame.maxY == initial.maxY),
                       "Corner \(index) retains its opposite anchor")
            if index == 0 {
                state.showSettings()
                settle()
                controller.showBoard(immediate: true)
                try expect(board.frame == expected, "A route change during resize cannot reposition or resize the active gesture")
            }
            frame.mouseUp(with: event(.leftMouseUp, at: finish, in: board))
            try expect(defaults.array(forKey: CornerController.boardSizeKey) as? [Double]
                       == [Double(expected.width), Double(expected.height)], "Corner \(index) persists the released size")
            try expect(defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
                       == [Double(expected.minX), Double(expected.maxY)], "Corner \(index) persists its final top-left position")
            let released = board.frame
            frame.mouseDragged(with: event(.leftMouseDragged,
                at: CGPoint(x: finish.x + 50, y: finish.y + 50), in: board))
            try expect(board.frame == released, "Released corner \(index) ignores stale drag events")
        }

        // Deliver a continuous chrome drag without yielding to the fallback
        // OS-button polling timer: no physical mouse button is held by tests.
        state.openDaily()
        controller.resizeBoardFromUser(to: initial)
        controller.finishBoardResize()
        frame.layoutSubtreeIfNeeded()
        let band = BoardResizeGeometry.dragRegion(in: frame.bounds)
        let start = screenPoint(CGPoint(x: band.midX, y: band.midY), in: frame)
        let finish = CGPoint(x: start.x + 24, y: start.y - 18)
        frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
        frame.mouseDragged(with: event(.leftMouseDragged, at: finish, in: board))
        let moved = initial.offsetBy(dx: 24, dy: -18)
        try expect(board.frame == moved, "The robot's top chrome moves the actual window in both axes")
        state.showSettings()
        controller.showBoard(immediate: true)
        try expect(board.frame == moved && state.route == .daily,
                   "Navigation during a top-chrome drag is rejected while pointer control is retained")
        frame.mouseUp(with: event(.leftMouseUp, at: finish, in: board))
        settle()
        try expect(board.frame == moved && state.route == .daily,
                   "Releasing a chrome drag preserves the moved frame without replaying rejected navigation")
        state.showSettings()
        try expect(state.route == .settings, "A fresh navigation command succeeds after the drag ends")
        try expect(defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
                   == [Double(moved.minX), Double(moved.maxY)], "Top-chrome release persists the moved position")

        try verifyHeadDoubleClick(controller: controller, state: state, screen: screen, root: root)
        try verifyWatchdogCancellation(controller: controller, state: state, screen: screen)
        try verifyResizeWatchdogCancellation(controller: controller, state: state, screen: screen, defaults: defaults)
        try verifyDisplayCancellation(controller: controller, screen: screen)
        try verifyCrossDisplayRelease(controller: controller, screens: screens, defaults: defaults)
        let defaultSize = try verifyDefaultWorkspaceSize(controller: controller, state: state, screen: screen, defaults: defaults)
        try verifyResizeWatchdogShutdown(controller: controller, state: state)
        try verifyRestoredWorkspaceDefault(size: defaultSize, state: state, input: input, defaults: defaults)
        try expect(store.captures.isEmpty && reminders.permissionRequests == 0 && reminders.additions == 0,
                   "Window interactions neither mutate captures nor request notification access")
        print("PASS: \(checks) native window resize and movement interaction checks; \(NSScreen.screens.count) attached displays")
    }

    @MainActor private static func verifyWindowServerResize(controller: CornerController, theme: ThemeSettings,
                                                           screen: NSScreen) throws {
        let board = controller.board
        let frame = controller.appFrame
        let oldFrame = board.frame
        let oldLevel = board.level
        let oldStyle = theme.workspaceStyle
        let visible = screen.visibleFrame
        var fixture = CGRect(origin: CGPoint(x: floor(visible.minX + 45), y: floor(visible.minY + 45)),
                             size: BoardResizeGeometry.minimumSize)
        let backing = NSPanel(contentRect: fixture.insetBy(dx: -28, dy: -28),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backing.isReleasedWhenClosed = false
        backing.isOpaque = true
        backing.backgroundColor = .windowBackgroundColor
        backing.hasShadow = false
        backing.hidesOnDeactivate = false
        // The workspace can join a full-screen Space. Its hit-test backing
        // must accompany it there or even an unobstructed grip looks blocked.
        backing.collectionBehavior = board.collectionBehavior
        // Keep both overlapping windows owned by this fixture, even when the
        // developer has an unrelated floating window elsewhere on the screen.
        backing.level = .popUpMenu
        board.level = NSWindow.Level(rawValue: backing.level.rawValue + 1)
        let postDrags = ProcessInfo.processInfo.environment["DABIN_WINDOWSERVER_RESIZE_QA"] == "1"
        let originalCursor = CGEvent(source: nil)?.location
        defer {
            if postDrags, let originalCursor { CGWarpMouseCursorPosition(originalCursor) }
            backing.orderOut(nil)
            board.level = oldLevel
            theme.setWorkspaceStyle(oldStyle)
            controller.resizeBoardFromUser(to: oldFrame)
            controller.finishBoardResize()
        }
        backing.orderFrontRegardless()
        board.orderFrontRegardless()
        theme.setWorkspaceStyle(.bubble)
        controller.resizeBoardFromUser(to: fixture)
        controller.finishBoardResize()
        frame.layoutSubtreeIfNeeded()
        settle()
        try expect(theme.workspaceStyle == .bubble, "Native resize fixture presents Bubble chrome")
        if postDrags {
            try expect(CGPreflightPostEventAccess(), "End-to-end resize input needs event-posting permission")
            try expect(NSEvent.pressedMouseButtons == 0, "End-to-end resize begins with the pointer released")
        }
        typealias Edge = BoardResizeGeometry.Edge
        let b = frame.bounds
        let nearLeft = b.minX + 2, nearRight = b.maxX - 2
        let nearTop = b.maxY - 2, nearBottom = b.minY + 2
        let topX = b.midX - 64 // The centered robot face has its own action.
        let topDrag = BoardResizeGeometry.dragRegion(in: b)
        let content = RobotAppFrameView.contentRect(in: b)
        let grips: [(name: String, point: CGPoint, edge: Edge)] = [
            ("left", CGPoint(x: nearLeft, y: b.midY), .left),
            ("right", CGPoint(x: nearRight, y: b.midY), .right),
            ("bottom", CGPoint(x: b.midX, y: nearBottom), .bottom),
            ("top", CGPoint(x: topX, y: nearTop), .top),
            ("top left", CGPoint(x: nearLeft, y: nearTop), [.left, .top]),
            ("top right", CGPoint(x: nearRight, y: nearTop), [.right, .top]),
            ("bottom left", CGPoint(x: nearLeft, y: nearBottom), [.left, .bottom]),
            ("bottom right", CGPoint(x: nearRight, y: nearBottom), [.right, .bottom]),
            ("inner left", CGPoint(x: content.minX + 2, y: b.midY), .left),
            ("inner right", CGPoint(x: content.maxX - 2, y: b.midY), .right),
            ("inner bottom", CGPoint(x: b.midX, y: content.minY + 2), .bottom),
            ("inner top", CGPoint(x: topX, y: content.maxY - 2), .top),
            ("top drag band", CGPoint(x: topX, y: topDrag.midY), [])
        ]
        // Native prompts or notifications can cover one corner of an otherwise
        // visible fixture. Move only our two test windows. An exposed backing
        // panel is eligible here: the per-grip assertion below must still fail
        // if the app passes a mouse event through a transparent pixel.
        let right = floor(visible.maxX - fixture.width - 45), top = floor(visible.maxY - fixture.height - 45)
        let center = CGPoint(x: floor(visible.midX - fixture.width / 2), y: floor(visible.midY - fixture.height / 2))
        let locations = [fixture.origin, CGPoint(x: right, y: fixture.minY), CGPoint(x: fixture.minX, y: top),
                         CGPoint(x: right, y: top), center]
        func placeFixture(at origin: CGPoint) {
            if fixture.origin != origin || board.frame != fixture {
                fixture.origin = origin
                backing.setFrame(fixture.insetBy(dx: -28, dy: -28), display: true)
                controller.resizeBoardFromUser(to: fixture)
                controller.finishBoardResize()
                frame.layoutSubtreeIfNeeded()
                settle()
            }
        }
        for grip in grips {
            let dx: CGFloat = grip.edge.isEmpty || grip.edge.contains(.right) ? 13 : grip.edge.contains(.left) ? -13 : 0
            let dy: CGFloat = grip.edge.isEmpty || grip.edge.contains(.top) ? 11 : grip.edge.contains(.bottom) ? -11 : 0
            var blockedLocations: [String] = []
            func hit(at point: CGPoint, allowing windows: [Int]) -> Bool {
                let owner = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                guard !windows.contains(owner) else { return true }
                blockedLocations.append("\(point)=\(owner)")
                return false
            }
            let hasClearLocation = locations.contains { origin in
                placeFixture(at: origin)
                let owned = [board.windowNumber, backing.windowNumber]
                let outside = CGPoint(x: fixture.minX - 12, y: fixture.midY)
                guard hit(at: outside, allowing: [backing.windowNumber]) else { return false }
                let start = screenPoint(grip.point, in: frame)
                guard hit(at: start, allowing: owned) else { return false }
                guard postDrags else { return true }
                let end = CGPoint(x: start.x + dx, y: start.y + dy)
                return hit(at: end, allowing: owned)
            }
            try expect(hasClearLocation, "Resize QA needs an unobstructed location for the \(grip.name) grip. " +
                       "Board \(board.windowNumber) (active Space \(board.isOnActiveSpace)), " +
                       "backing \(backing.windowNumber) (active Space \(backing.isOnActiveSpace)), " +
                       "WindowServer hits \(blockedLocations.joined(separator: ", "))")
            let start = screenPoint(grip.point, in: frame)
            try expect(NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: board.windowNumber)
                       == backing.windowNumber, "The owned background covers the Bubble \(grip.name) target")
            let hit = NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: 0)
            if hit != board.windowNumber {
                let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(hit)) as? [[String: Any]]
                let owner = info?.first?[kCGWindowOwnerName as String] as? String ?? "unknown"
                print("Resize probe \(grip.name) at \(start): hit \(hit) (\(owner)), board \(board.windowNumber), backing \(backing.windowNumber), frame \(board.frame)")
                fflush(stdout)
            }
            try expect(hit == board.windowNumber, "The WindowServer selects DaBin over the owned window at its Bubble \(grip.name)")
            guard postDrags else { continue }
            let finish = CGPoint(x: start.x + dx, y: start.y + dy)
            let ownerAtFinish = NSWindow.windowNumber(at: finish, belowWindowWithWindowNumber: 0)
            try expect(ownerAtFinish == board.windowNumber || ownerAtFinish == backing.windowNumber,
                       "The native \(grip.name) drag stays within the two fixture windows")
            try postWindowServerDrag(from: start, to: finish, board: board)
            let expected = grip.edge.isEmpty ? fixture.offsetBy(dx: dx, dy: dy)
                : BoardResizeGeometry.resized(fixture, edge: grip.edge, delta: CGPoint(x: dx, y: dy),
                                              visible: visible)
            try expect(board.frame == expected,
                       "The system-delivered \(grip.name) drag produces \(expected); received \(board.frame)")
        }
    }

    /// Drive the production outside-click monitor and frame through the app's
    /// event dispatcher. The fixture owns the window and has no real cards.
    @MainActor private static func verifyMenuDuringResize(controller: CornerController, screen: NSScreen) throws {
        let board = controller.board
        let frame = controller.appFrame
        let original = baseFrame(on: screen)
        controller.resizeBoardFromUser(to: original)
        controller.finishBoardResize()
        frame.layoutSubtreeIfNeeded()
        let menu = BubbleMenuOutsideClick.Bounds(frame: NSRect(x: 36, y: 64, width: 64, height: 32))
        menu.regions = [menu.bounds]
        var dismissals = 0
        menu.dismiss = { dismissals += 1 }
        frame.addSubview(menu)
        defer { menu.removeFromSuperview() }
        let corner = CGPoint(x: frame.bounds.maxX - 2, y: frame.bounds.minY + 2)
        let start = screenPoint(corner, in: frame)
        let finish = CGPoint(x: start.x + 36, y: start.y - 24)
        NSApp.sendEvent(event(.leftMouseDown, at: start, in: board))
        NSApp.sendEvent(event(.leftMouseDragged, at: finish, in: board))
        NSApp.sendEvent(event(.leftMouseUp, at: finish, in: board))
        try expect(board.frame.width > original.width && board.frame.height > original.height,
                   "Dragging a corner with the menu open resizes both dimensions")
        try expect(dismissals == 0, "Starting a real corner resize must keep the open menu (dismissals=\(dismissals))")
        let band = BoardResizeGeometry.dragRegion(in: frame.bounds)
        let outside = screenPoint(CGPoint(x: band.minX + 10, y: band.midY), in: frame)
        NSApp.sendEvent(event(.leftMouseDown, at: outside, in: board))
        NSApp.sendEvent(event(.leftMouseUp, at: outside, in: board))
        try expect(dismissals == 1, "An ordinary outside click still dismisses the menu exactly once (dismissals=\(dismissals))")
        // This mounted monitor represents an open hover menu with no keyboard
        // selection. The first Escape still belongs to it before the whole board.
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: board.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        else { throw CocoaError(.coderValueNotFound) }
        NSApp.sendEvent(escape)
        try expect(dismissals == 2 && board.isVisible && controller.robotLifecycle.state == .fullScreen,
                   "Escape dismisses the active menu before hiding the board")
    }

    private static func postNativeMouse(_ type: CGEventType, at point: CGPoint, marker: Int64 = 0) throws {
        let location = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        guard let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                                  mouseType: type, mouseCursorPosition: location, mouseButton: .left) else {
            throw NSError(domain: "WindowServerResize", code: 1)
        }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.post(tap: .cghidEventTap)
    }

    @MainActor private static func postWindowServerDrag(from start: CGPoint, to end: CGPoint,
                                                        board: NSWindow) throws {
        try postNativeMouse(.leftMouseDown, at: start)
        try postNativeMouse(.leftMouseDragged, at: end)
        try postNativeMouse(.leftMouseUp, at: end)
        var received: [NSEvent.EventType] = []
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline && received.last != .leftMouseUp {
            if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                if [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) {
                    try expect(event.windowNumber == board.windowNumber, "The native resize event reached the board")
                    received.append(event.type)
                }
                NSApp.sendEvent(event)
            }
        }
        try expect(received == [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                   "WindowServer dispatches the complete press, drag and release")
    }

    /// Stream each native event separately so WindowServer captures the mouse
    /// and the release watchdog runs during a human-duration cross-screen drag.
    @MainActor private static func verifyWindowServerDisplayTransfer(controller: CornerController,
            screens: [NSScreen], theme: ThemeSettings, defaults: UserDefaults) throws {
        guard let source = screens.first, let destination = screens.dropFirst().first else {
            throw NSError(domain: "WindowResizeInteractionTests", code: 4, userInfo:
                [NSLocalizedDescriptionKey: "The requested WindowServer transfer check needs two displays"])
        }
        try expect(CGPreflightPostEventAccess() && NSEvent.pressedMouseButtons == 0,
                   "Display transfer starts with an idle pointer and event-posting access")
        let board = controller.board
        let frame = controller.appFrame
        let original = board.frame
        let originalLevel = board.level
        let priorStyle = theme.workspaceStyle
        let cursor = CGEvent(source: nil)?.location
        let zoom = controller.state.workspaceZoom, oldFactor = zoom.factor
        let oldCoupling = zoom.resizeWindowWithZoom
        zoom.resizeWindowWithZoom = false
        zoom.setFactor(2)
        let size = CGSize(width: BoardResizeGeometry.minimumSize.width,
                          height: min(949, source.visibleFrame.height, destination.visibleFrame.height))
        func centered(_ screen: NSScreen) -> CGRect {
            let area = screen.visibleFrame
            return CGRect(x: floor(area.midX - size.width / 2), y: floor(area.midY - size.height / 2),
                          width: size.width, height: size.height)
        }
        let sourceFrame = centered(source), targetFrame = centered(destination)
        let corridor = sourceFrame.union(targetFrame)
        let rear = [source,destination].map { display in
            let panel = NSPanel(contentRect: corridor.intersection(display.visibleFrame),
                                styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = true
            panel.backgroundColor = .windowBackgroundColor
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.level = .popUpMenu
            panel.orderFrontRegardless()
            return panel
        }
        defer {
            if let cursor { CGWarpMouseCursorPosition(cursor) }
            rear.forEach { $0.orderOut(nil) }
            zoom.setFactor(oldFactor)
            zoom.resizeWindowWithZoom = oldCoupling
            board.level = originalLevel
            theme.setWorkspaceStyle(priorStyle)
            controller.resizeBoardFromUser(to: original)
            controller.finishBoardResize()
        }
        board.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        board.orderFrontRegardless()
        theme.setWorkspaceStyle(.bubble)
        controller.resizeBoardFromUser(to: sourceFrame)
        controller.finishBoardResize()
        settle()
        try expect(theme.workspaceStyle == .bubble && board.frame == sourceFrame && zoom.factor == 2, "Present a 400-point-wide Bubble board at 200% on display one")

        func findHandle(_ view: NSView, wordmark: Bool) -> WindowDragHandleView? {
            if let handle = view as? WindowDragHandleView, (handle.onClick != nil) == wordmark,
               !handle.isHiddenOrHasHiddenAncestor, handle.visibleRect.width >= 12 { return handle }
            return view.subviews.lazy.compactMap { findHandle($0, wordmark: wordmark) }.first
        }
        for (handle, target, display) in [("header space", targetFrame, destination), ("header space", sourceFrame, source),
                                          ("robot head", targetFrame, destination), ("robot head", sourceFrame, source),
                                          ("DaBin wordmark", targetFrame, destination), ("DaBin wordmark", sourceFrame, source)] {
            frame.layoutSubtreeIfNeeded()
            let initial = board.frame
            let start: CGPoint
            if handle != "robot head" {
                guard let grip = findHandle(controller.captureHostingView, wordmark: handle == "DaBin wordmark") else {
                    throw NSError(domain: "WindowResizeInteractionTests", code: 5, userInfo:
                        [NSLocalizedDescriptionKey: "No visible \(handle) in compact Bubble"])
                }
                start = screenPoint(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), in: grip)
            } else {
                let head = frame.headInteractionBounds
                start = screenPoint(CGPoint(x: head.midX, y: head.midY), in: frame)
            }
            let dx = target.minX - initial.minX, dy = target.minY - initial.minY
            let end = CGPoint(x: start.x + dx, y: start.y + dy)
            let parts = 24
            let steps = (1...parts).map { step in
                CGPoint(x: start.x + (dx * CGFloat(step) / CGFloat(parts)).rounded(),
                        y: start.y + (dy * CGFloat(step) / CGFloat(parts)).rounded())
            }
            let owned = Set(rear.map(\.windowNumber) + [board.windowNumber])
            try expect(([start] + steps).allSatisfy { owned.contains(NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0)) },
                       "Every \(handle) input lies in the temporary two-display fixture")
            try expect(NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: 0) == board.windowNumber,
                       "The system selects the Bubble \(handle) before the cross-display press")
            let marker: Int64 = 0x446142696e
            func dispatch(_ type: CGEventType, at point: CGPoint, expected: NSEvent.EventType) throws {
                try postNativeMouse(type, at: point, marker: marker)
                let deadline = Date().addingTimeInterval(1)
                while Date() < deadline {
                    if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                        if event.type == expected, event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker {
                            try expect(event.windowNumber == board.windowNumber, "WindowServer delivers \(expected) to the Bubble board")
                            NSApp.sendEvent(event)
                            return
                        }
                        NSApp.sendEvent(event)
                    }
                }
                throw NSError(domain: "WindowResizeInteractionTests", code: 6, userInfo:
                    [NSLocalizedDescriptionKey: "No \(expected) for \(handle) on display \(display.frame)"])
            }
            var needsRelease = true
            var last = start
            defer { if needsRelease { try? postNativeMouse(.leftMouseUp, at: last, marker: marker) } }
            try dispatch(.leftMouseDown, at: start, expected: .leftMouseDown)
            for (index, point) in steps.enumerated() {
                last = point
                try dispatch(.leftMouseDragged, at: point, expected: .leftMouseDragged)
                if index % 6 == 0 { settle() }
                let expected = initial.offsetBy(dx: point.x - start.x, dy: point.y - start.y)
                try expect(abs(board.frame.minX - expected.minX) <= 1 && abs(board.frame.minY - expected.minY) <= 1
                           && board.frame.size == initial.size,
                           "\(handle) follows the held pointer at sample \(index + 1)/\(parts); expected=\(expected), actual=\(board.frame), buttons=\(NSEvent.pressedMouseButtons), watchdog=\(controller.isBoardReleaseWatchdogActive)")
            }
            try dispatch(.leftMouseUp, at: end, expected: .leftMouseUp)
            needsRelease = false
            settle()
            try expect(board.frame == target && board.screen == display && !controller.isBoardReleaseWatchdogActive,
                       "\(handle) release stays on the destination display at \(target), actual \(board.frame)")
            try expect(defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
                       == [Double(target.minX),Double(target.maxY)], "The transferred board persists the destination origin")
            controller.showBoard(immediate: true)
            settle()
            try expect(board.frame == target, "Subsequent layout retains the destination after dragging \(handle)")
            print("WindowServer cross-display \(handle): \(initial) -> \(board.frame), \(parts) held samples")
        }
    }

    @MainActor private static func verifyDefaultWorkspaceSize(controller: CornerController, state: AppState,
            screen: NSScreen, defaults: UserDefaults) throws -> CGSize {
        guard let sizing = state.workspaceWindowSizing else { throw NSError(domain: "missing native workspace sizing", code: 1) }
        state.showSettings()
        settle()
        let visible = controller.board.screen?.visibleFrame ?? screen.visibleFrame
        let minimum = BoardResizeGeometry.minimumSize
        try expect(sizing.defaultWorkspaceSize == nil, "Existing user geometry keeps its original policy until a default is chosen")
        try expect(sizing.setDefaultWorkspaceSize(CGSize(width: CGFloat.nan, height: 640)) == nil,
                   "Invalid settings input never reaches native geometry")
        try expect(sizing.setDefaultWorkspaceSize(CGSize(width: 1, height: 1)) == minimum,
                   "Dimensions are clamped to DaBin's supported minimum")
        try expect(sizing.setDefaultWorkspaceSize(CGSize(width: 99999, height: 99999)) == visible.size
                   && visible.contains(controller.board.frame), "A too-large default is fitted to the current display")
        let requested = CGSize(width: minimum.width + 40, height: minimum.height + 35)
        try expect(sizing.setDefaultWorkspaceSize(requested) == requested && controller.board.frame.size == requested,
                   "Applying dimensions updates the actual workspace immediately")
        var resized = controller.board.frame
        resized.size.width += 26
        resized.size.height += 24
        controller.resizeBoardFromUser(to: resized)
        controller.finishBoardResize()
        try expect(sizing.defaultWorkspaceSize == requested && sizing.currentWorkspaceSize == resized.size,
                   "Dragging changes the live dimensions without replacing the explicit default")
        controller.dismiss(); controller.showBoard(immediate: true)
        try expect(controller.board.frame.size == requested, "Reopening the workspace restores the requested dimensions")
        controller.resizeBoardFromUser(to: resized)
        controller.finishBoardResize()
        try expect(sizing.setDefaultWorkspaceSize(sizing.currentWorkspaceSize) == resized.size,
                   "Use current size saves the actual measured window, including manual changes")
        try expect(defaults.array(forKey: CornerController.defaultBoardSizeKey) as? [Double] ==
                   [Double(resized.width), Double(resized.height)], "Explicit default dimensions are persisted independently")
        controller.resizeBoardFromUser(to: CGRect(origin: resized.origin, size: requested))
        controller.finishBoardResize()
        return resized.size
    }

    @MainActor private static func verifyRestoredWorkspaceDefault(size: CGSize, state: AppState,
            input: InputService, defaults: UserDefaults) throws {
        let restored = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
            animateRobotTransitions: false, robotReduceMotion: { true })
        restored.startWindowObservation()
        defer { restored.shutdown() }
        restored.showBoard(immediate: true)
        try expect(restored.defaultWorkspaceSize == size && restored.board.frame.size == size,
                   "A new controller reopens at the explicit dimensions instead of a later temporary drag")
        restored.clearDefaultWorkspaceSize()
        let lastUsed = CGSize(width: size.width - 10, height: size.height - 10)
        restored.resizeBoardFromUser(to: CGRect(origin: restored.board.frame.origin, size: lastUsed))
        restored.finishBoardResize()
        restored.dismiss(); restored.showBoard(immediate: true)
        try expect(restored.board.frame.size == lastUsed && defaults.object(forKey: CornerController.defaultBoardSizeKey) == nil,
                   "Reset restores the normal last-used sizing policy")
    }

    @MainActor private static func verifyHeadDoubleClick(controller: CornerController,
        state: AppState, screen: NSScreen, root: URL) throws {
        let board = controller.board, frame = controller.appFrame
        let originalClose = controller.onDidCloseBoard
        var closes = 0
        controller.onDidCloseBoard = { closes += 1; originalClose?() }
        defer { controller.onDidCloseBoard = originalClose }
        let base = baseFrame(on: screen)

        // A real double click includes an initial down/up. Sending only a
        // clickCount=2 event misses the expanded-window jump on the first down.
        for expanded in [false, true] {
            for location in ["lower", "middle", "upper"] {
                state.openDaily()
                controller.showBoard(immediate: true)
                controller.resizeBoardFromUser(to: base)
                controller.finishBoardResize()
                if expanded { controller.toggleExpandedWindow() }
                frame.layoutSubtreeIfNeeded()
                let initial = board.frame
                let head = frame.headInteractionBounds
                let y = location == "lower" ? head.minY + 1 : location == "upper" ? head.maxY - 1 : head.midY
                let local = CGPoint(x: head.midX, y: y)
                let start = screenPoint(local, in: frame)
                let label = "\(expanded ? "expanded" : "compact") \(location) head"
                let count = closes
                let hit = frame.superview.map { frame.convert(local, to: $0) } ?? local
                try expect(frame.hitTest(hit) === frame, "\(label) is a native target even over the resize rim")
                frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
                frame.mouseDragged(with: event(.leftMouseDragged,
                    at: CGPoint(x: start.x + 1, y: start.y + 1), in: board))
                try expect(board.frame == initial && !state.navigationWindowInteractionBlocked
                    && !controller.isBoardReleaseWatchdogActive,
                    "\(label) first click and minor pointer jitter do not resize, restore, or start a drag timer")
                frame.mouseUp(with: event(.leftMouseUp, at: start, in: board))
                try expect(board.isVisible && board.frame == initial && closes == count,
                    "\(label) single click leaves the workspace open at the same size")
                frame.mouseDown(with: event(.leftMouseDown, at: start, in: board, clicks: 2))
                frame.mouseUp(with: event(.leftMouseUp, at: start, in: board, clicks: 2))
                try expect(!board.isVisible && closes == count + 1
                    && !state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
                    "\(label) second click collapses exactly once and leaves no interaction owner")
                let closedFrame = board.frame
                frame.mouseDragged(with: event(.leftMouseDragged,
                    at: CGPoint(x: start.x + 50, y: start.y - 30), in: board))
                frame.mouseUp(with: event(.leftMouseUp, at: start, in: board))
                try expect(!board.isVisible && board.frame == closedFrame && closes == count + 1,
                    "\(label) ignores stale movement and release after collapsing")
                controller.showBoard(immediate: true)
                try expect(board.isVisible && board.frame == initial && state.route == .daily,
                    "\(label) reopens the same route and exact compact or expanded geometry")
            }
        }

        controller.resizeBoardFromUser(to: base)
        controller.finishBoardResize()
        frame.layoutSubtreeIfNeeded()
        let band = BoardResizeGeometry.dragRegion(in: frame.bounds)
        let outside = screenPoint(CGPoint(x: band.minX + 24, y: band.midY), in: frame)
        let countBeforeExpansion = closes
        frame.mouseDown(with: event(.leftMouseDown, at: outside, in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: outside, in: board))
        frame.mouseDown(with: event(.leftMouseDown, at: outside, in: board, clicks: 2))
        frame.mouseUp(with: event(.leftMouseUp, at: outside, in: board, clicks: 2))
        try expect(board.isVisible && board.frame == screen.visibleFrame && closes == countBeforeExpansion,
            "A full double-click sequence beside the head still expands instead of collapsing")

        frame.layoutSubtreeIfNeeded()
        let expandedHead = frame.headInteractionBounds
        let expandedStart = screenPoint(CGPoint(x: expandedHead.midX, y: expandedHead.midY), in: frame)
        let end = CGPoint(x: expandedStart.x + 24, y: expandedStart.y - 18)
        var restored = base
        restored.origin = CGPoint(x: expandedStart.x - base.width / 2,
                                  y: board.frame.maxY - base.height)
        restored = BoardResizeGeometry.fitted(restored, visible: screen.visibleFrame)
        frame.mouseDown(with: event(.leftMouseDown, at: expandedStart, in: board))
        frame.mouseDragged(with: event(.leftMouseDragged, at: end, in: board))
        try expect(board.frame == restored.offsetBy(dx: 24, dy: -18)
            && state.navigationWindowInteractionBlocked && controller.isBoardReleaseWatchdogActive,
            "Dragging the expanded head restores the normal frame at the actual mouse grab and applies its movement")
        frame.mouseUp(with: event(.leftMouseUp, at: end, in: board))
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive
            && closes == countBeforeExpansion,
            "A head drag releases normally and never collapses the workspace")

        // The entire visible face moves the workspace. It overlaps portions
        // of the top resize rim, which remains available beside the face.
        for upper in [false, true] {
            controller.resizeBoardFromUser(to: base)
            controller.finishBoardResize()
            frame.layoutSubtreeIfNeeded()
            let head = frame.headInteractionBounds
            let local = CGPoint(x: head.midX, y: upper ? head.maxY - 1 : head.minY + 1)
            let start = screenPoint(local, in: frame)
            let end = CGPoint(x: start.x + 24, y: start.y + 15)
            try expect(BoardResizeGeometry.interactionEdge(at: local, in: frame.bounds) == .top,
                "The head drag fixture overlaps the \(upper ? "upper" : "lower") top-edge band")
            frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
            frame.mouseDragged(with: event(.leftMouseDragged, at: end, in: board))
            let expected = base.offsetBy(dx: 24, dy: 15)
            try expect(board.frame == expected && state.navigationWindowInteractionBlocked,
                "Dragging the forehead or chin moves the entire workspace without resizing it")
            frame.mouseUp(with: event(.leftMouseUp, at: end, in: board))
        }

        frame.layoutSubtreeIfNeeded()
        let head = frame.headInteractionBounds
        let pending = screenPoint(CGPoint(x: head.midX, y: head.midY), in: frame)
        frame.mouseDown(with: event(.leftMouseDown, at: pending, in: board))
        frame.cancelWindowInteraction()
        let cancelledFrame = board.frame
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: pending.x + 30, y: pending.y - 20), in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: pending, in: board))
        try expect(board.frame == cancelledFrame && !state.navigationWindowInteractionBlocked
            && !controller.isBoardReleaseWatchdogActive,
            "Cancelling a pending head click prevents stale drag events from starting a window interaction")

        state.openNewNote()
        settle()
        let draft = "Fictional unsaved note immediately before collapsing from the robot head."
        state.newNoteText = draft
        frame.layoutSubtreeIfNeeded()
        let draftHead = frame.headInteractionBounds
        let draftPoint = screenPoint(CGPoint(x: draftHead.midX, y: draftHead.midY), in: frame)
        frame.mouseDown(with: event(.leftMouseDown, at: draftPoint, in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: draftPoint, in: board))
        frame.mouseDown(with: event(.leftMouseDown, at: draftPoint, in: board, clicks: 2))
        frame.mouseUp(with: event(.leftMouseUp, at: draftPoint, in: board, clicks: 2))
        try expect(!board.isVisible && state.route == .newNote && state.newNoteText == draft
            && DraftArchive(root: root).load()?.note == draft,
            "Head collapse synchronously persists the latest draft without navigating or committing a capture")
        controller.showBoard(immediate: true)
        try expect(board.isVisible && state.route == .newNote && state.newNoteText == draft,
            "Reopening after head collapse retains the same unsaved note editor and text")
        state.newNoteText = ""
        state.openDaily()
        settle()
    }

    @MainActor private static func verifyResizeWatchdogCancellation(controller: CornerController,
        state: AppState, screen: NSScreen, defaults: UserDefaults) throws {
        let board = controller.board, frame = controller.appFrame
        @MainActor func begin() throws -> (start: CGPoint, finish: CGPoint) {
            state.openDaily()
            controller.resizeBoardFromUser(to: baseFrame(on: screen))
            controller.finishBoardResize()
            frame.layoutSubtreeIfNeeded()
            let initial = board.frame
            let content = RobotAppFrameView.contentRect(in: frame.bounds)
            let start = screenPoint(CGPoint(x: content.maxX, y: content.minY), in: frame)
            let finish = CGPoint(x: start.x + 24, y: start.y - 18)
            frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
            try expect(state.navigationWindowInteractionBlocked && controller.isBoardReleaseWatchdogActive,
                       "A real native corner owns navigation and an active-only release watchdog")
            frame.mouseDragged(with: event(.leftMouseDragged, at: finish, in: board))
            let expected = BoardResizeGeometry.resized(initial, edge: [.right, .bottom],
                delta: CGPoint(x: 24, y: -18), visible: screen.visibleFrame)
            try expect(board.frame == expected, "The lost-release fixture actually resizes through native corner events")
            return (start, finish)
        }

        let first = try begin()
        controller.finishBoardDragIfReleased(pressedMouseButtons: 0, pointer: first.finish)
        try expect(state.navigationWindowInteractionBlocked && controller.isBoardReleaseWatchdogActive,
                   "The ordinary drag-only completion API does not release an unrelated live resize")
        controller.finishBoardResizeIfReleased(pressedMouseButtons: 1)
        try expect(state.navigationWindowInteractionBlocked && controller.isBoardReleaseWatchdogActive,
                   "Resize watchdog keeps ownership while the physical left button remains pressed")
        let whileHeld = board.frame
        let applications = controller.boardFrameApplicationCount
        for delta in [2, 4, 6] {
            let pointer = CGPoint(x: first.finish.x + CGFloat(delta), y: first.finish.y - CGFloat(delta))
            frame.mouseDragged(with: event(.leftMouseDragged, at: pointer, in: board))
        }
        let later = CGPoint(x: first.finish.x + 8, y: first.finish.y - 6)
        frame.mouseDragged(with: event(.leftMouseDragged, at: later, in: board))
        try expect(board.frame == whileHeld && controller.boardFrameApplicationCount == applications
                   && WorkspaceZoomWindowRendering.hasPendingFrame(for: board),
                   "Four more native drag events in one turn queue a single resize")
        controller.finishBoardResizeIfReleased(pressedMouseButtons: 0)
        let released = board.frame
        let expected = BoardResizeGeometry.resized(whileHeld, edge: [.right, .bottom],
            delta: CGPoint(x: 8, y: -6), visible: screen.visibleFrame)
        try expect(released == expected && controller.boardFrameApplicationCount == applications + 1
                   && !WorkspaceZoomWindowRendering.hasPendingFrame(for: board),
                   "A missing mouse-up flushes just the latest native frame before persistence")
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
                   "Lost resize release clears native ownership, navigation blocker and watchdog")
        try expect(defaults.array(forKey: CornerController.boardSizeKey) as? [Double]
                   == [Double(released.width), Double(released.height)]
                   && defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
                   == [Double(released.minX), Double(released.maxY)],
                   "Resize watchdog persists the actual final size and top-left once released")
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: later.x + 40, y: later.y - 40), in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: later, in: board))
        try expect(board.frame == released && !controller.isBoardReleaseWatchdogActive,
                   "Stale corner drag and late mouse-up cannot revive a completed resize")
        state.showSettings()
        try expect(state.route == .settings, "Fresh navigation succeeds after a resize release without mouse-up")

        let automatic = try begin()
        try expect(NSEvent.pressedMouseButtons & 1 == 0,
                   "The timed watchdog fixture requires no physical left button held; it never synthesizes global input")
        // Synthetic events have no physical button; let the real active timer
        // observe the missing mouse-up, without invoking its helper directly.
        settle()
        let automaticallyReleased = board.frame
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
                   "The real50ms gesture timer releases a resize whose native mouse-up was lost")
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: automatic.finish.x + 35, y: automatic.finish.y - 35), in: board))
        try expect(board.frame == automaticallyReleased,
                   "Automatic watchdog completion cancels the native corner session before stale movement")
        frame.mouseUp(with: event(.leftMouseUp, at: automatic.finish, in: board))

        let clean = try begin()
        let lastDrawn = board.frame
        let beforeRelease = controller.boardFrameApplicationCount
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: clean.finish.x + 4, y: clean.finish.y - 3), in: board))
        let releasePoint = CGPoint(x: clean.finish.x + 10, y: clean.finish.y - 8)
        frame.mouseUp(with: event(.leftMouseUp, at: releasePoint, in: board))
        let cleanReleased = board.frame
        let expectedRelease = BoardResizeGeometry.resized(lastDrawn, edge: [.right, .bottom],
            delta: CGPoint(x: 10, y: -8), visible: screen.visibleFrame)
        try expect(cleanReleased == expectedRelease && controller.boardFrameApplicationCount == beforeRelease + 1
                   && !WorkspaceZoomWindowRendering.hasPendingFrame(for: board),
                   "Mouse-up uses its final pointer position even when a different drag frame was queued")
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
                   "A new normal corner gesture works after watchdog recovery and removes its timer at mouse-up")
        settle()
        try expect(board.frame == cleanReleased && !controller.isBoardReleaseWatchdogActive,
                   "A finished normal resize leaves no delayed watchdog activity")

        let cancelled = try begin()
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: cancelled.finish.x + 3, y: cancelled.finish.y - 3), in: board))
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        let afterDisplayChange = board.frame
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive
                   && !WorkspaceZoomWindowRendering.hasPendingFrame(for: board),
                   "Display cancellation clears the resize watchdog and navigation blocker")
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: cancelled.finish.x + 35, y: cancelled.finish.y - 35), in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: cancelled.finish, in: board))
        settle()
        try expect(board.frame == afterDisplayChange && !controller.isBoardReleaseWatchdogActive,
                   "Cancelled display resize ignores stale events and retains no timer")
    }

    @MainActor private static func verifyResizeWatchdogShutdown(controller: CornerController, state: AppState) throws {
        let frame = controller.appFrame, board = controller.board
        frame.layoutSubtreeIfNeeded()
        let content = RobotAppFrameView.contentRect(in: frame.bounds)
        let start = screenPoint(CGPoint(x: content.maxX, y: content.minY), in: frame)
        frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
        try expect(state.navigationWindowInteractionBlocked && controller.isBoardReleaseWatchdogActive,
                   "Shutdown fixture starts a real corner interaction with a live release timer")
        controller.shutdown()
        let stopped = board.frame
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
                   "Controller shutdown invalidates the corner release timer and navigation ownership")
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: start.x + 50, y: start.y - 50), in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: start, in: board))
        settle()
        try expect(board.frame == stopped && !controller.isBoardReleaseWatchdogActive,
                   "Shutdown rejects stale native corner events and leaves no orphan watchdog")
    }

    @MainActor private static func verifyWatchdogCancellation(controller: CornerController, state: AppState, screen: NSScreen) throws {
        let board = controller.board, frame = controller.appFrame
        for useHeader in [false, true] {
            controller.resizeBoardFromUser(to: baseFrame(on: screen))
            controller.finishBoardResize()
            frame.layoutSubtreeIfNeeded()
            let surface: NSView
            let local: CGPoint
            if useHeader {
                @MainActor func handles(in view: NSView) -> [WindowDragHandleView] {
                    (view as? WindowDragHandleView).map { [$0] } ?? view.subviews.flatMap { handles(in: $0) }
                }
                guard let header = handles(in: controller.captureHostingView).first(where: {
                    $0.window === board && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.width > 8
                }) else { throw NSError(domain: "WindowResizeInteractionTests", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Missing real header drag surface"]) }
                surface = header; local = CGPoint(x: header.visibleRect.midX, y: header.visibleRect.midY)
            } else {
                surface = frame
                let band = BoardResizeGeometry.dragRegion(in: frame.bounds)
                local = CGPoint(x: band.midX, y: band.midY)
            }
            let start = screenPoint(local, in: surface)
            let finish = CGPoint(x: start.x + 18, y: start.y - 12)
            surface.mouseDown(with: event(.leftMouseDown, at: start, in: board))
            surface.mouseDragged(with: event(.leftMouseDragged, at: finish, in: board))
            controller.finishBoardDragIfReleased(pressedMouseButtons: 0, pointer: finish)
            let released = board.frame
            try expect(!state.navigationWindowInteractionBlocked,
                       "Watchdog release clears the navigation blocker")
            surface.mouseDragged(with: event(.leftMouseDragged,
                at: CGPoint(x: finish.x + 50, y: finish.y - 40), in: board))
            try expect(board.frame == released,
                       "Watchdog release cancels the native \(useHeader ? "header" : "chrome") session before stale drag events")
            surface.mouseUp(with: event(.leftMouseUp, at: finish, in: board))
        }
    }

    @MainActor private static func verifyDisplayCancellation(controller: CornerController, screen: NSScreen) throws {
        let frame = controller.appFrame
        let board = controller.board
        controller.resizeBoardFromUser(to: baseFrame(on: screen))
        controller.finishBoardResize()
        frame.layoutSubtreeIfNeeded()
        let content = RobotAppFrameView.contentRect(in: frame.bounds)
        let start = screenPoint(CGPoint(x: content.maxX, y: content.minY), in: frame)
        let moved = CGPoint(x: start.x + 12, y: start.y - 10)
        frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
        frame.mouseDragged(with: event(.leftMouseDragged, at: moved, in: board))
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        let afterChange = board.frame
        frame.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: moved.x + 40, y: moved.y - 40), in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: moved, in: board))
        try expect(board.frame == afterChange && screen.visibleFrame.contains(board.frame),
                   "A display configuration notification cancels an active corner gesture without stale movement")

        frame.layoutSubtreeIfNeeded()
        let band = BoardResizeGeometry.dragRegion(in: frame.bounds)
        let dragStart = screenPoint(CGPoint(x: band.midX, y: band.midY), in: frame)
        let dragFinish = CGPoint(x: dragStart.x + 12, y: dragStart.y - 8)
        frame.mouseDown(with: event(.leftMouseDown, at: dragStart, in: board))
        frame.mouseDragged(with: event(.leftMouseDragged, at: dragFinish, in: board))
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        let nextPoint = CGPoint(x: dragFinish.x + 5, y: dragFinish.y - 5)
        let before = board.frame
        frame.mouseDragged(with: event(.leftMouseDragged, at: nextPoint, in: board))
        try expect(board.frame == before.offsetBy(dx: 5, dy: -5) && controller.isBoardReleaseWatchdogActive,
                   "Menu-bar and Dock notifications preserve the ongoing drag across unchanged display coordinates")
        var rearranged = NSScreen.screens.map(\.frame)
        rearranged[0] = rearranged[0].offsetBy(dx: 10, dy: 0)
        controller.displayConfigurationChanged(frames: rearranged)
        let afterDragChange = board.frame
        frame.mouseDragged(with: event(.leftMouseDragged,
            at: CGPoint(x: dragFinish.x + 60, y: dragFinish.y + 60), in: board))
        frame.mouseUp(with: event(.leftMouseUp, at: dragFinish, in: board))
        try expect(board.frame == afterDragChange && screen.visibleFrame.contains(board.frame),
                   "A rearranged display cancels top-chrome movement and clears the pending drag session")
    }

    @MainActor private static func verifyCrossDisplayRelease(controller: CornerController,
                                                             screens: [NSScreen], defaults: UserDefaults) throws {
        guard screens.count > 1 else {
            print("SKIP: physical cross-display gesture requires two attached displays; geometry remains unit-tested")
            return
        }
        // Find a real shared-boundary arrangement where the pointer has crossed
        // but most of the board still overlaps its old display. This handles
        // negative coordinates and vertically stacked displays as well.
        var candidate: (source: NSScreen, destination: NSScreen, grabX: CGFloat, pointer: CGPoint, raw: CGRect)?
        for source in screens {
            let size = baseFrame(on: source).size
            let localY = BoardResizeGeometry.dragRegion(in: CGRect(origin: .zero, size: size)).midY
            for destination in screens where destination !== source {
                let visible = destination.visibleFrame
                for x in [visible.minX + 12, visible.midX, visible.maxX - 12] {
                    for y in [visible.minY + 12, visible.midY, visible.maxY - 50] {
                        for grabX in [CGFloat(40), size.width / 2, size.width - 40] {
                            let raw = CGRect(x: x - grabX, y: y - localY, width: size.width, height: size.height)
                            let oldArea = area(raw.intersection(source.frame))
                            let newArea = area(raw.intersection(destination.frame))
                            if oldArea > newArea && newArea > 0 {
                                candidate = (source, destination, grabX, CGPoint(x: x, y: y), raw)
                                break
                            }
                        }
                        if candidate != nil { break }
                    }
                    if candidate != nil { break }
                }
                if candidate != nil { break }
            }
            if candidate != nil { break }
        }
        guard let candidate else {
            print("SKIP: attached display gaps do not permit an overlapping top-chrome gesture; geometry remains unit-tested")
            return
        }
        let board = controller.board
        let frame = controller.appFrame
        let base = baseFrame(on: candidate.source)
        // Establish the source display using the same release routing callback.
        frame.onDragStarted?(CGPoint(x: board.frame.midX, y: board.frame.maxY - 16))
        board.setFrame(base, display: true)
        frame.onDragEnded?(CGPoint(x: base.midX, y: base.maxY - 16))
        controller.resizeBoardFromUser(to: base)
        controller.finishBoardResize()
        frame.layoutSubtreeIfNeeded()
        let localY = BoardResizeGeometry.dragRegion(in: frame.bounds).midY
        let start = screenPoint(CGPoint(x: candidate.grabX, y: localY), in: frame)
        frame.mouseDown(with: event(.leftMouseDown, at: start, in: board))
        frame.mouseDragged(with: event(.leftMouseDragged, at: candidate.pointer, in: board))
        try expect(board.frame == candidate.raw, "A cross-display chrome drag is not clamped while held")
        try expect(area(board.frame.intersection(candidate.source.frame))
                   > area(board.frame.intersection(candidate.destination.frame)),
                   "Cross-display regression fixture leaves most of the actual board on its original screen")
        frame.mouseUp(with: event(.leftMouseUp, at: candidate.pointer, in: board))
        let expected = BoardResizeGeometry.fitted(candidate.raw, visible: candidate.destination.visibleFrame)
        try expect(board.frame == expected && candidate.destination.visibleFrame.contains(board.frame),
                   "Release follows the pointer's destination display despite majority overlap with the old screen")
        try expect(defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
                   == [Double(expected.minX), Double(expected.maxY)],
                   "Cross-display release saves the fitted destination position")
        controller.showBoard(immediate: true)
        try expect(board.frame == expected, "Later layout preserves the destination display instead of snapping back")
    }
}
