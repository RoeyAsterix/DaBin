import AppKit
import Foundation

@MainActor
private final class FilterResizeNotificationClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Own-process panels, fictional temporary records, and isolated preferences.
/// These checks do not move the system pointer, read the clipboard, send
/// notifications, or open the user's archive.
@main struct FilterResizeTests {
    private struct FrameSample {
        let elapsed: TimeInterval
        let frame: NSRect
    }

    @MainActor private static var checks = 0
    @MainActor private static var failures: [String] = []

    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { failures.append(message); fputs("FAIL: \(message)\n", stderr) }
    }

    private static func near(_ first: CGFloat, _ second: CGFloat, tolerance: CGFloat = 1.01) -> Bool {
        abs(first - second) <= tolerance
    }

    @MainActor private static func settle(_ seconds: TimeInterval = 0.55) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Deliver one short run-loop turn at a time so a reversal happens on an
    /// observed native frame even when initial SwiftUI layout runs late.
    @MainActor private static func waitForFrame(of board: NSWindow, matching predicate: (NSRect) -> Bool) -> NSRect {
        let deadline = Date().addingTimeInterval(1)
        while !predicate(board.frame), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.004)))
        }
        return board.frame
    }

    @MainActor private static func sample(_ board: NSWindow, for seconds: TimeInterval = 0.55,
                                          action: () -> Void) -> [FrameSample] {
        let started = ProcessInfo.processInfo.systemUptime
        var frames = [FrameSample(elapsed: 0, frame: board.frame)]
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
            object: board, queue: nil) { _ in
            MainActor.assumeIsolated {
                frames.append(FrameSample(elapsed: ProcessInfo.processInfo.systemUptime - started,
                                          frame: board.frame))
            }
        }
        action()
        settle(seconds)
        NotificationCenter.default.removeObserver(observer)
        frames.append(FrameSample(elapsed: ProcessInfo.processInfo.systemUptime - started, frame: board.frame))
        return frames
    }

    @MainActor private static func expectFixedHeader(_ frames: [FrameSample], anchor: NSRect, label: String) {
        expect(frames.allSatisfy { near($0.frame.maxY, anchor.maxY) }, "\(label): the header stays at the same height in every sampled frame")
        expect(frames.allSatisfy { near($0.frame.minX, anchor.minX) }, "\(label): the panel does not shift horizontally")
        expect(frames.allSatisfy { near($0.frame.width, anchor.width) }, "\(label): the panel keeps its width")
    }

    @MainActor private static func expectStableSearchFrame(_ frames: [FrameSample], anchor: NSRect,
                                                           controller: CornerController, applicationCount: Int,
                                                           label: String) {
        expectFixedHeader(frames, anchor: anchor, label: label)
        expect(frames.allSatisfy { $0.frame == anchor }, "\(label): every sampled native frame preserves the complete date-board viewport")
        expect(controller.boardFrameApplicationCount == applicationCount,
               "\(label): changing result count never reapplies or animates the native panel frame")
    }

    @MainActor private static func expectTransition(_ frames: [FrameSample], from start: NSRect, to end: NSRect,
                                                    reducedMotion: Bool, label: String) {
        expectFixedHeader(frames, anchor: start, label: label)
        let low = min(start.height, end.height), high = max(start.height, end.height)
        let intermediate = frames.filter { $0.frame.height > low + 1 && $0.frame.height < high - 1 }
        expect(frames.allSatisfy { $0.frame.height >= low - 1 && $0.frame.height <= high + 1 },
               "\(label): resizing does not overshoot either endpoint")
        if reducedMotion {
            expect(intermediate.isEmpty, "\(label): Reduce Motion skips intermediate panel frames")
        } else {
            expect(intermediate.count >= 3, "\(label): resizing visibly passes through intermediate native frames")
            if let first = intermediate.first, let last = intermediate.last {
                expect(last.elapsed - first.elapsed >= 0.24, "\(label): the bottom edge has a deliberate transition instead of snapping")
            }
        }
        expect(near(frames.last!.frame.height, end.height), "\(label): resizing reaches the intended content height")
    }

    @MainActor static func main() throws {
        let visible = NSRect(x: -1440, y: -100, width: 1440, height: 900)
        let full = NSRect(x: -430, y: 100, width: 380, height: 500)
        let compact = CornerGeometry.filterPanelFrame(current: full, visible: visible, preferredHeight: 273)
        expect(compact == NSRect(x: -430, y: 327, width: 380, height: 273),
               "Filter shrink retains the existing top edge on a display with negative coordinates")
        expect(CornerGeometry.filterPanelFrame(current: compact, visible: visible, preferredHeight: 500) == full,
               "Filter growth returns to the original frame without header drift")
        let low = NSRect(x: -430, y: -73, width: 380, height: 273)
        let constrained = CornerGeometry.filterPanelFrame(current: low, visible: visible, preferredHeight: 500)
        expect(constrained.maxY == low.maxY && constrained.minY == visible.minY && constrained.height == 300,
               "Growth stops at the display bottom and leaves scrolling to the board")
        expect(constrained.minX == low.minX && constrained.width == low.width,
               "Constrained growth preserves horizontal placement and width")

        for route: BoardRoute in [.daily, .search] {
            expect(CornerGeometry.shouldAnimateFilterTransition(from: route, to: route,
                previousFilter: .all, filter: .tasks, visible: true, reduceMotion: false),
                   "A visible \(route) filter change animates")
            expect(!CornerGeometry.shouldAnimateFilterTransition(from: route, to: route,
                previousFilter: .all, filter: .tasks, visible: true, reduceMotion: true),
                   "A \(route) filter change respects Reduce Motion")
            expect(!CornerGeometry.shouldAnimateFilterTransition(from: route, to: route,
                previousFilter: .all, filter: .tasks, visible: false, reduceMotion: false),
                   "A hidden \(route) panel does not animate")
            expect(!CornerGeometry.shouldAnimateFilterTransition(from: route, to: route,
                previousFilter: .tasks, filter: .tasks, visible: true, reduceMotion: false),
                   "An unchanged \(route) filter does not start a new animation")
        }
        expect(!CornerGeometry.shouldAnimateFilterTransition(from: nil, to: .daily,
            previousFilter: nil, filter: .all, visible: true, reduceMotion: false), "First presentation does not animate as a filter change")
        expect(!CornerGeometry.shouldAnimateFilterTransition(from: .daily, to: .search,
            previousFilter: .all, filter: .tasks, visible: true, reduceMotion: false), "Changing routes is not treated as a filter resize")
        expect(!CornerGeometry.shouldAnimateFilterTransition(from: .weekly, to: .weekly,
            previousFilter: .all, filter: .tasks, visible: true, reduceMotion: false), "Week filters keep the established weekly frame")

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.finishLaunching()
        guard let screen = NSScreen.screens.first else {
            fputs("FAIL: An attached screen is required for native filter resize checks\n", stderr)
            exit(1)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinFilterResize-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "DaBinFilterResize.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root)
        let now = Date()
        for number in 1...4 { _ = try store.capture(text: "Filter fixture note \(number)", at: now) }
        _ = try store.createTask(text: "Filter fixture task")
        let caption = try store.capture(text: "https://example.invalid/workshop", at: now)[0]
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let previousDayLink = try store.capture(text: "https://example.invalid/fixture", at: yesterday)[0]
        let previews = PreviewService(store: store)
        let reminders = ReminderService(store: store, client: FilterResizeNotificationClient())
        let state = AppState(store: store, previews: previews, reminders: reminders)
        state.robotPlacement.setExternalCorner(.bottomRight)
        let controller = CornerController(state: state, input: InputService(store: store), placementDefaults: defaults, animateRobotTransitions: false)
        controller.startWindowObservation()
        defer { controller.shutdown(); previews.cancelNetwork() }
        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Reproduce the original issue without any remembered user placement:
        // the robot first appears at a bottom corner, then opens a full Daily.
        let corner = NSPoint(x: screen.frame.maxX - 1, y: screen.frame.minY + 1)
        controller.pollPointer(at: corner, now: now, pressedMouseButtons: 0)
        state.openDaily()
        controller.openDaily()
        settle()
        let initial = controller.board.frame
        expect(state.todayTimelineCaptures.count == 5, "Today starts with five captions and excludes the task")
        expect(near(initial.height, 610), "The unplaced bottom-corner Today reserves 560 points of content plus its outer frame")
        expect(defaults.object(forKey: CornerController.boardPlacementKey) == nil, "Opening an unplaced Daily does not persist a user drag")

        let initialFrameApplicationCount = controller.boardFrameApplicationCount
        for _ in 0..<3 {
            state.objectWillChange.send()
            settle(0.12)
        }
        expect(controller.board.frame == initial
               && controller.boardFrameApplicationCount == initialFrameApplicationCount,
               "Content-only state notifications preserve geometry without reapplying the same native frame")

        let shrink = sample(controller.board) { state.filter = .links }
        let linkFrame = controller.board.frame
        expect(state.todayTimelineCaptures.count == 1 && linkFrame.height >= 429 && linkFrame.height < 609,
               "Links leaves one receipt in a compact panel between the 430-point shell minimum and the full 610-point height")
        expectTransition(shrink, from: initial, to: linkFrame, reducedMotion: reducedMotion, label: "Daily shrink")
        expect(controller.boardFrameApplicationCount > initialFrameApplicationCount,
               "A real filter resize still applies its changed native frames")
        expect(defaults.object(forKey: CornerController.boardPlacementKey) == nil, "Filter animation does not become a saved user placement")

        expect(state.todayTimelineCaptures.map(\.id) == [caption.id], "The sole link on this date is the caption fixture")
        // A comment and reminder leave a visible transition above the shell
        // minimum, without endpoint pixel rounding dominating its duration.
        try store.update(caption, comment: "Keep this detailed context visible while reviewing the workshop notes and the next steps for tomorrow.",
                         reminderAt: Date().addingTimeInterval(3600), reminderTimeZoneID: TimeZone.current.identifier)
        settle()
        let expandedLinkFrame = controller.board.frame
        let collapsed = sample(controller.board) { state.toggleMinimized(caption) }
        let minimizedFrame = controller.board.frame
        expect(caption.isMinimized && minimizedFrame.height < expandedLinkFrame.height,
               "Minimizing a capture reduces the actual Daily panel height")
        expectTransition(collapsed, from: expandedLinkFrame, to: minimizedFrame, reducedMotion: reducedMotion, label: "Capture minimize")
        let expanded = sample(controller.board) { state.toggleMinimized(caption) }
        expect(!caption.isMinimized && near(controller.board.frame.height, expandedLinkFrame.height),
               "Expanding restores the actual Daily content height")
        expectTransition(expanded, from: minimizedFrame, to: expandedLinkFrame, reducedMotion: reducedMotion, label: "Capture expand")
        expect(defaults.object(forKey: CornerController.boardPlacementKey) == nil,
               "Minimizing a capture never overwrites the user's window placement")
        try store.update(caption, comment: "", reminderAt: nil, reminderTimeZoneID: nil)
        settle()

        let empty = sample(controller.board) { state.filter = .files }
        expect(state.todayTimelineCaptures.isEmpty && near(controller.board.frame.height, 430),
               "An empty filter retains the labeled shell and its 380-point content minimum")
        expectFixedHeader(empty, anchor: initial, label: "Empty Daily filter")
        let beforeGrowth = controller.board.frame
        let growth = sample(controller.board) { state.filter = .all }
        expectTransition(growth, from: beforeGrowth, to: initial, reducedMotion: reducedMotion, label: "Daily growth")
        expect(near(controller.board.frame.minY, initial.minY), "Returning to All restores the original bottom edge")

        if !reducedMotion {
            let rapid = sample(controller.board, for: 0.65) {
                state.filter = .links
                let minimumTravel = (initial.height - linkFrame.height) * 0.15
                let partial = waitForFrame(of: controller.board) {
                    $0.height <= initial.height - minimumTravel && $0.height > linkFrame.height + 1
                }
                expect(partial.height <= initial.height - minimumTravel && partial.height > linkFrame.height + 1,
                       "Rapid reversal starts while the previous resize is in flight (\(initial.height) → \(partial.height) → \(linkFrame.height))")
                state.filter = .all
                expect(controller.board.frame == partial, "Reversing a filter does not snap synchronously to an endpoint")
            }
            expectFixedHeader(rapid, anchor: initial, label: "Rapid filter reversal")
            expect(near(controller.board.frame.height, initial.height), "Rapid reversal reaches the latest selected filter height")
            let deltas = zip(rapid, rapid.dropFirst()).map { abs($0.frame.height - $1.frame.height) }
            expect((deltas.max() ?? 0) < 90, "Rapid reversal continues through native frames without a large endpoint jump (largest \(deltas.max() ?? 0)pt)")
        }

        // Dismissing must cancel the pending frame timer rather than continue
        // moving an invisible window or save its intermediate location.
        state.filter = .links
        settle(0.16)
        controller.dismiss()
        let dismissed = controller.board.frame
        settle()
        expect(controller.board.frame == dismissed, "Dismissal stops all pending filter frame updates")
        expect(!controller.board.isVisible, "Dismissed filter panel stays hidden")
        expect(defaults.object(forKey: CornerController.boardPlacementKey) == nil, "Dismissal does not persist an animation frame")

        state.openDaily()
        controller.openDaily()
        settle()
        state.query = "fixture"
        controller.openSearch()
        // Search's date columns retain a stable viewport as matches change.
        // Include yesterday's lone link to exercise an actual date-page change.
        state.searchEverything()
        settle()
        expect(state.searchScope == .all, "Archive-wide resize fixtures explicitly select Search everything")
        let searchFull = controller.board.frame
        expect(near(searchFull.height, 610), "Search reserves its stable date-board viewport plus the outer frame")
        let searchFrameApplicationCount = controller.boardFrameApplicationCount
        let searchLinks = sample(controller.board) { state.filter = .links }
        expect(state.searchDateGroups.count == 1
               && state.searchDateGroups.first?.day == previousDayLink.captureDay
               && state.searchDateGroups.first?.matchCount == 1
               && state.searchDateGroups.first?.captureEntries.map(\.id) == [previousDayLink.id],
               "Search Links presents exactly the previous-day link in its original receipt-date column")
        expectStableSearchFrame(searchLinks, anchor: searchFull, controller: controller,
                                applicationCount: searchFrameApplicationCount, label: "Single-result Search filter")
        let searchEmpty = sample(controller.board) { state.filter = .media }
        expect(state.searchDateGroups.isEmpty, "The Media filter genuinely produces Search's empty state")
        expectStableSearchFrame(searchEmpty, anchor: searchFull, controller: controller,
                                applicationCount: searchFrameApplicationCount, label: "Empty Search filter")
        let searchRestored = sample(controller.board) { state.filter = .all }
        expect(state.searchDateGroups.count == 2
               && state.searchDateGroups.reduce(0, { $0 + $1.matchCount }) == 6
               && Set(state.searchDateGroups.flatMap(\.captureEntries).map(\.id)) == Set(store.captures.filter { $0.id != caption.id }.map(\.id)),
               "Returning to All restores all six matches across both original receipt dates")
        expectStableSearchFrame(searchRestored, anchor: searchFull, controller: controller,
                                applicationCount: searchFrameApplicationCount, label: "Restored Search filter")
        expect(defaults.object(forKey: CornerController.boardPlacementKey) == nil,
               "Search result-count changes never become a persisted user placement")

        state.openDaily()
        controller.openDaily()
        settle()
        state.filter = .links
        settle(0.16)
        state.onBoardDragStarted?(controller.board.frame.origin)
        let dragged = controller.board.frame.offsetBy(dx: -25, dy: 20)
        controller.board.setFrame(dragged, display: true)
        controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
        let afterDrag = sample(controller.board) { }
        expectFixedHeader(afterDrag, anchor: dragged, label: "Header drag interrupts filter motion")
        expect(defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
               == [Double(dragged.minX), Double(dragged.maxY)], "Only the actual header drag persists the chosen position")

        // Put the compact board near the display bottom, then ask for more
        // content. Its header should remain where it was deliberately placed.
        let lowTop = screen.visibleFrame.minY + 470
        state.onBoardDragStarted?(controller.board.frame.origin)
        let lowFrame = NSRect(x: controller.board.frame.minX,
                              y: lowTop - controller.board.frame.height,
                              width: controller.board.frame.width, height: controller.board.frame.height)
        controller.board.setFrame(lowFrame, display: true)
        controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
        settle()
        let lowAnchor = controller.board.frame
        let constrainedGrowth = sample(controller.board) { state.filter = .all }
        expectFixedHeader(constrainedGrowth, anchor: lowAnchor, label: "Growth near the screen bottom")
        expect(near(controller.board.frame.minY, screen.visibleFrame.minY), "Available height stops at the screen bottom")
        expect(near(controller.board.frame.height, 470), "Overflowing records use a constrained panel instead of moving its header")
        expect(defaults.array(forKey: CornerController.boardPlacementKey) as? [Double]
               == [Double(lowFrame.minX), Double(lowFrame.maxY)], "Constrained animation preserves the saved user anchor")

        // A drag is allowed to cross the screen edge while held, but releasing
        // there must restore a usable panel rather than retain a zero-height
        // or header-only result from the filter geometry path.
        state.filter = .links
        settle()
        for topOffset: CGFloat in [24, -30] {
            state.onBoardDragStarted?(controller.board.frame.origin)
            let offscreen = NSRect(x: controller.board.frame.minX,
                                   y: screen.visibleFrame.minY + topOffset - controller.board.frame.height,
                                   width: controller.board.frame.width, height: controller.board.frame.height)
            controller.board.setFrame(offscreen, display: true)
            controller.finishBoardDragIfReleased(pressedMouseButtons: 1)
            expect(controller.board.frame == offscreen,
                   "A held header drag remains under pointer control with its top \(topOffset)pt from the screen bottom")
            controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
            settle()
            expect(screen.visibleFrame.contains(controller.board.frame),
                   "Releasing the header near the bottom recovers the entire panel on screen (\(topOffset)pt); visible=\(screen.visibleFrame), board=\(controller.board.frame)")
            expect(near(controller.board.frame.height, linkFrame.height),
                   "Offscreen drag recovery restores the full one-link height (\(topOffset)pt)")
            expect(controller.board.frame.maxY >= screen.visibleFrame.minY + 430,
                   "Offscreen drag recovery leaves an accessible header and usable content (\(topOffset)pt)")
        }

        if !reducedMotion {
            // Interrupt a weekly collapse while it is still wider than Daily.
            // The manual drag must not leave the compact route permanently
            // stretched to an intermediate animation width.
            state.onBoardDragStarted?(controller.board.frame.origin)
            let safeCompact = NSRect(x: screen.visibleFrame.maxX - 410,
                                     y: screen.visibleFrame.maxY - 35 - controller.board.frame.height,
                                     width: controller.board.frame.width, height: controller.board.frame.height)
            controller.board.setFrame(safeCompact, display: true)
            controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
            settle()
            state.openWeekly()
            controller.showBoard()
            settle()
            let fullWeek = controller.board.frame
            state.back()
            controller.showBoard()
            let folding = waitForFrame(of: controller.board) { $0.width > 401 && $0.width < fullWeek.width - 1 }
            expect(folding.width > 401 && folding.width < fullWeek.width - 1,
                   "Weekly-collapse drag regression begins at an actual intermediate width (Week \(fullWeek.width), \(state.route) \(folding.width))")
            state.onBoardDragStarted?(controller.board.frame.origin)
            controller.board.setFrame(folding.offsetBy(dx: 0, dy: -10), display: true)
            controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
            settle()
            expect(near(controller.board.frame.width, 400),
                   "Dragging during a weekly collapse restores the standard compact width")
            expect(screen.visibleFrame.contains(controller.board.frame),
                   "The interrupted weekly collapse recovers a fully visible Daily panel")
            expect(near(controller.board.frame.height, linkFrame.height),
                   "The interrupted weekly collapse retains the selected Links content height")
        }
        expect(store.captures.count == 7, "Filtering and resizing leave all seven archived fixtures intact")

        print("Filter resize checks: \(checks), failures: \(failures.count)")
        if !failures.isEmpty { exit(1) }
    }
}
