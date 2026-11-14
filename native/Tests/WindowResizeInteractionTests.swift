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

/// Events are delivered directly to this process's real frame view. This suite
/// never posts system input, moves the cursor, opens user archives, or accesses
/// the general clipboard. --preview leaves only the isolated, empty QA board.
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

    @MainActor static func main() throws {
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
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
            animateRobotTransitions: false, robotReduceMotion: { true })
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

        let frame = controller.appFrame
        let board = controller.board
        let initial = baseFrame(on: screen)
        let corners: [BoardResizeGeometry.Edge] = [[.left, .top], [.right, .top], [.left, .bottom], [.right, .bottom]]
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
        let later = CGPoint(x: first.finish.x + 8, y: first.finish.y - 6)
        frame.mouseDragged(with: event(.leftMouseDragged, at: later, in: board))
        try expect(board.frame.width > whileHeld.width && board.frame.height > whileHeld.height,
                   "Pressed-button admission retains the actual native resize session")
        controller.finishBoardResizeIfReleased(pressedMouseButtons: 0)
        let released = board.frame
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
        frame.mouseUp(with: event(.leftMouseUp, at: clean.finish, in: board))
        let cleanReleased = board.frame
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
                   "A new normal corner gesture works after watchdog recovery and removes its timer at mouse-up")
        settle()
        try expect(board.frame == cleanReleased && !controller.isBoardReleaseWatchdogActive,
                   "A finished normal resize leaves no delayed watchdog activity")

        let cancelled = try begin()
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        let afterDisplayChange = board.frame
        try expect(!state.navigationWindowInteractionBlocked && !controller.isBoardReleaseWatchdogActive,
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
