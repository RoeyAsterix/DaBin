import AppKit
import Combine
import Foundation

@MainActor private final class ZoomReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ request: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class CoalescedZoomFrameWindow: NSWindow {
    var onSetFrame: (() -> Void)?
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        onSetFrame?()
        super.setFrame(frameRect, display: flag)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Isolated geometry/preferences and native panels; never imports clipboard
/// contents, touches a user archive, or posts input to another application.
@main private enum WorkspaceZoomTests {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw NSError(domain: "WorkspaceZoomTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func near(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 1.1 && abs(lhs.minY - rhs.minY) < 1.1
            && abs(lhs.width - rhs.width) < 1.1 && abs(lhs.height - rhs.height) < 1.1
    }
    @MainActor private static func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.13))
    }
    @MainActor private static func checkZoomAvailability() throws {
        let name = "DaBin.WorkspaceZoomAvailability.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let zoom = WorkspaceZoomSettings(defaults: defaults)
        try expect(zoom.isEnabled && zoom.canZoomIn && zoom.canZoomOut,
            "A missing workspace zoom preference preserves the enabled default")
        zoom.setFactor(1.25)
        zoom.trackpadNavigationEnabled = false
        zoom.resizeWindowWithZoom = false
        var callbacks: [String] = []
        zoom.onInteractionBegan = { callbacks.append("begin"); return true }
        zoom.onWillChangeFactor = { _ in callbacks.append("before") }
        zoom.onFactorChanged = { _ in callbacks.append("geometry") }
        zoom.onFactorApplied = { _ in callbacks.append("after") }
        zoom.onInteractionEnded = { [weak zoom] in callbacks.append("end"); zoom?.anchorInWindow = nil }
        let savedWrites = zoom.persistenceCount
        zoom.isEnabled = false
        try expect(!zoom.isEnabled && !zoom.canZoomIn && !zoom.canZoomOut && zoom.factor == 1.25,
            "Disabling workspace zoom locks the current nondefault scale without resetting it")
        try expect(callbacks.isEmpty && zoom.persistenceCount == savedWrites,
            "Disabling an idle zoom does not invoke geometry or save a redundant scale")
        try expect(defaults.object(forKey: WorkspaceZoomSettings.enabledKey) as? Bool == false,
            "The disabled preference is persisted locally")
        try expect(!zoom.beginInteraction(), "A disabled model rejects an interaction before calling its begin hook")
        zoom.update(to: 1.75); zoom.setFactor(1.75); zoom.stepIn(); zoom.stepOut(); zoom.reset()
        zoom.finishInteraction()
        try expect(zoom.factor == 1.25 && callbacks.isEmpty && zoom.persistenceCount == savedWrites,
            "Every direct workspace mutation remains inert while disabled, including Reset")
        let restored = WorkspaceZoomSettings(defaults: defaults)
        try expect(!restored.isEnabled && restored.factor == 1.25
            && !restored.trackpadNavigationEnabled && !restored.resizeWindowWithZoom,
            "Relaunch restores the disabled flag, scale and independent navigation/coupling preferences")
        zoom.isEnabled = true
        try expect(zoom.factor == 1.25 && callbacks.isEmpty && zoom.canZoomIn && zoom.canZoomOut,
            "Reenabling restores commands without changing scale or invoking geometry")
        zoom.anchorInWindow = CGPoint(x: 42, y: 63)
        try expect(zoom.beginInteraction(), "Reenabled workspace accepts a fresh interaction")
        zoom.update(to: 1.4)
        let beforeFinishWrites = zoom.persistenceCount
        zoom.isEnabled = false
        try expect(zoom.factor == 1.4 && !zoom.isInteracting && zoom.anchorInWindow == nil,
            "Disabling an active interaction retains the visible scale and releases its anchor")
        try expect(callbacks == ["begin", "before", "geometry", "after", "end"]
            && zoom.persistenceCount == beforeFinishWrites + 1,
            "Disable completes one active session and persists its last applied scale exactly once")
        zoom.isEnabled = false; zoom.update(to: 1.9); zoom.finishInteraction()
        try expect(callbacks.count == 5 && zoom.persistenceCount == beforeFinishWrites + 1 && zoom.factor == 1.4,
            "Repeated disable and delayed ticks cannot apply or complete another session")
        zoom.isEnabled = true
        zoom.stepOut()
        try expect(zoom.factor == 1.25 && !zoom.isInteracting,
            "A fresh command works after a disabled interaction without replaying its pending scale")
        try expect(defaults.object(forKey: WorkspaceZoomSettings.enabledKey) as? Bool == true,
            "Reenabled workspace zoom is persisted")
        let malformedValues: [Any] = ["broken", [true], Data([0, 1])]
        for malformed in malformedValues {
            defaults.set(malformed, forKey: WorkspaceZoomSettings.enabledKey)
            try expect(WorkspaceZoomSettings(defaults: defaults).isEnabled,
                "A malformed workspace zoom preference recovers the enabled default")
        }
    }
    @MainActor static func main() throws {
        try checkZoomAvailability()
        try checkMasterZoomAvailability()
        let suite = "DaBin.WorkspaceZoomTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let zoom = WorkspaceZoomSettings(defaults: defaults)
        try expect(zoom.factor == 1 && zoom.trackpadNavigationEnabled && zoom.resizeWindowWithZoom,
                   "Zoom starts at 100 percent with both optional input settings enabled")
        var callbacks: [String] = []
        zoom.onInteractionBegan = { callbacks.append("begin"); return true }
        zoom.onWillChangeFactor = { _ in callbacks.append("before") }
        zoom.onFactorChanged = { _ in callbacks.append("geometry") }
        zoom.onFactorApplied = { _ in callbacks.append("after") }
        zoom.onInteractionEnded = { callbacks.append("end") }
        try expect(zoom.beginInteraction() && zoom.beginInteraction(), "One accepted session can receive many ticks")
        for factor in [1.03, 1.12, 1.27] { zoom.update(to: factor) }
        try expect(defaults.object(forKey: WorkspaceZoomSettings.factorKey) == nil,
                   "Continuous zoom never persists per tick")
        try expect(callbacks == ["begin", "before", "geometry", "after", "before", "geometry", "after", "before", "geometry", "after"],
                   "Anchor capture precedes scale and geometry; one begin occurs")
        zoom.update(to: .nan); zoom.update(to: .infinity); zoom.update(to: -.infinity); zoom.update(to: 0)
        try expect(zoom.factor == 1.27, "Invalid events retain the last valid zoom")
        zoom.finishInteraction(); zoom.finishInteraction()
        try expect(!zoom.isInteracting && zoom.persistenceCount == 1 && defaults.double(forKey: WorkspaceZoomSettings.factorKey) == 1.27,
                   "Cancellation/completion persists the last visible scale exactly once")
        zoom.stepIn(); try expect(zoom.factor == 1.5, "In-between zoom steps up to the next configured stop")
        zoom.setFactor(1.27); zoom.stepOut(); try expect(zoom.factor == 1.25, "In-between zoom steps down to previous stop")
        zoom.setFactor(999); try expect(zoom.factor == 2 && !zoom.canZoomIn, "Upper scale limit is independent of window bounds")
        zoom.setFactor(0.001); try expect(zoom.factor == 0.75 && !zoom.canZoomOut, "Lower scale limit clamps finite input")
        zoom.reset(); try expect(zoom.factor == 1 && zoom.percentage == 100, "Reset uses 100 percent")
        zoom.onInteractionBegan = { false }
        zoom.stepIn(); try expect(zoom.factor == 1 && !zoom.isInteracting, "Busy window rejects commands without queued changes")
        zoom.onInteractionBegan = nil
        zoom.trackpadNavigationEnabled = false; zoom.resizeWindowWithZoom = false
        let restored = WorkspaceZoomSettings(defaults: defaults)
        try expect(restored.factor == 1 && !restored.trackpadNavigationEnabled && !restored.resizeWindowWithZoom,
                   "Only local validated preferences are restored")
        defaults.set(Double.nan, forKey: WorkspaceZoomSettings.factorKey)
        try expect(WorkspaceZoomSettings(defaults: defaults).factor == 1, "Invalid saved values recover a safe default")
        defaults.set("broken", forKey: WorkspaceZoomSettings.factorKey)
        try expect(WorkspaceZoomSettings(defaults: defaults).factor == 1, "Wrong persisted types are ignored")

        let visible = CGRect(x: -1280, y: 30, width: 1280, height: 800)
        let initial = CGRect(x: -1150, y: 240, width: 600, height: 540)
        var geometry = WorkspaceZoomGeometry(frame: initial, factor: 1)!
        let high = geometry.frame(at: 2, visible: visible)!
        try expect(visible.contains(high), "Growth fits an offset display's menu bar and Dock safe area")
        try expect(high.height == visible.height, "Fixture actually reaches the screen clamp")
        for cycle in 0..<50 {
            _ = geometry.frame(at: 2, visible: visible)
            try expect(geometry.frame(at: 1, visible: visible) == initial, "Clamp reversal has no drift at cycle \(cycle)")
        }
        let intermediate = geometry.frame(at: 1.5, visible: visible)!
        try expect(intermediate.width == (initial.width - RobotAppFrameView.extraWidth) * 1.5 + RobotAppFrameView.extraWidth,
                   "Scale changes the content, leaving robot chrome unscaled")
        let unclamped = geometry.frame(at: 1.1, visible: visible)!
        try expect(unclamped.minX == initial.minX && unclamped.maxY == initial.maxY,
                   "A zoom with sufficient room preserves the exact top-left")
        let expectedHeight = (initial.height - RobotAppFrameView.extraHeight) * 1.5 + RobotAppFrameView.extraHeight
        try expect(intermediate.minX == initial.minX && intermediate.minY == visible.minY
                   && intermediate.maxY == visible.minY + expectedHeight,
                   "Bottom-edge pressure shifts upward only enough to fit, without snapping to the display top")
        let minimum = geometry.frame(at: 0.75, visible: visible)!
        try expect(minimum.height >= BoardResizeGeometry.minimumSize.height, "Minimum size stops the window, not the scale")
        let compactFrame = CGRect(x: -1100, y: 480, width: 390, height: 250)
        let compactGeometry = WorkspaceZoomGeometry(frame: compactFrame, factor: 1)!
        let tinyGrowth = compactGeometry.frame(at: 1.001, visible: visible)!
        try expect(abs(tinyGrowth.width - compactFrame.width) < 1
            && abs(tinyGrowth.height - compactFrame.height) < 1,
            "A tiny pinch grows a valid compact board continuously instead of adopting the manual minimum")
        try expect(compactGeometry.frame(at: 1, visible: visible) == compactFrame
            && compactGeometry.frame(at: 0.75, visible: visible) == compactFrame,
            "Compact zoom returns exactly to its starting frame and never shrinks beneath that valid baseline")
        for _ in 0..<20 {
            _ = compactGeometry.frame(at: 2, visible: visible)
            try expect(compactGeometry.frame(at: 1, visible: visible) == compactFrame,
                "Compact clamp and reversal retain their immutable baseline")
        }
        let verySmall = CGRect(x: 100, y: 100, width: 310, height: 270)
        try expect(geometry.frame(at: 2, visible: verySmall) == verySmall, "Small displays keep all controls on the surviving screen")
        try expect(geometry.frame(at: .nan, visible: visible) == nil
                   && geometry.frame(at: 1, visible: .zero) == nil
                   && WorkspaceZoomGeometry(frame: CGRect(x: CGFloat.infinity, y: 0, width: 2, height: 2), factor: 1) == nil,
                   "Malformed geometry cannot reach native setFrame")
        let extreme = WorkspaceZoomGeometry(frame: CGRect(x: -1e308, y: -1e308, width: 1e308, height: 1e308), factor: 1)!
        try expect(extreme.frame(at: 2, visible: visible) == nil,
                   "Finite but corrupt huge dimensions cannot overflow during zoom multiplication")
        geometry.move(to: CGPoint(x: -1200, y: 750))
        let moved = geometry.frame(at: 1, visible: visible)!
        try expect(moved.size == initial.size && moved.minX == -1200 && moved.maxY == 750,
                   "Manual movement changes the position reference without changing size calibration")
        let manual = CGRect(x: -1250, y: 120, width: 700, height: 650)
        geometry.rebase(frame: manual, factor: 1.5)
        try expect(geometry.frame(at: 1.5, visible: visible) == manual, "Manual resize rebases at the current content factor")
        try expect(geometry.frame(at: 1, visible: visible)!.width == (manual.width - 20) / 1.5 + 20,
                   "Reset after manual sizing uses its new reference")
        let otherScreen = CGRect(x: 1280, y: -240, width: 900, height: 650)
        let relocated = geometry.frame(at: 1.5, visible: otherScreen)!
        geometry.rebase(frame: relocated, factor: 1.5)
        try expect(otherScreen.contains(relocated) && geometry.frame(at: 1.5, visible: otherScreen) == relocated,
                   "Display loss safely fits and rebases at unchanged zoom")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory); app.finishLaunching()
        try checkCoalescedWindowFrames()
        guard let screen = NSScreen.screens.first else { throw NSError(domain: "WorkspaceZoomTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Native window checks require an active display"] ) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-Zoom-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Staging"))
        let nativeZoom = WorkspaceZoomSettings(defaults: nil)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ZoomReminderClient()),
            workspaceZoom: nativeZoom, manualInput: input)
        var applicationChanges = 0
        let applicationSubscription = state.objectWillChange.sink { applicationChanges += 1 }
        defer { applicationSubscription.cancel() }
        try expect(nativeZoom.beginInteraction() && applicationChanges == 1,
                   "Beginning zoom invalidates navigation availability")
        nativeZoom.update(to: 1.1)
        nativeZoom.update(to: 1.2)
        try expect(applicationChanges == 1 && state.isNavigationBlocked,
                   "Continuous typography updates do not invalidate the entire application state")
        nativeZoom.finishInteraction()
        try expect(applicationChanges == 2 && !state.isNavigationBlocked,
                   "Ending zoom refreshes navigation availability")
        nativeZoom.reset()
        let controller = CornerController(state: state, input: input, placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
            animateRobotTransitions: false, robotReduceMotion: { true })
        controller.startWindowObservation()
        defer { controller.shutdown(); previews.shutdown() }
        controller.reveal(on: screen, corner: .topRight); state.openDaily(); controller.showBoard(immediate: true); settle()
        let automatic = controller.board.frame
        try expect(nativeZoom.beginInteraction(), "A visible board accepts a dedicated workspace gesture")
        try expect(controller.board.frame == automatic, "Gesture begin does not enforce the manual minimum")
        nativeZoom.finishInteraction()
        nativeZoom.setFactor(1.001); settle()
        try expect(abs(controller.board.frame.width - automatic.width) < 1.1
            && abs(controller.board.frame.height - automatic.height) < 1.1,
            "A tiny native coupled pinch keeps the compact frame continuous after deferred layout")
        nativeZoom.reset(); settle()
        try expect(near(controller.board.frame, automatic),
            "Reset after a tiny native pinch restores the exact compact frame")
        nativeZoom.setFactor(1.1); settle()
        let automaticGeometry = WorkspaceZoomGeometry(frame: automatic, factor: 1)!
        try expect(near(controller.board.frame, automaticGeometry.frame(at: 1.1, visible: screen.visibleFrame)!),
                   "Coupled growth follows the compact baseline without snapping to the manual minimum")
        let lockedFrame = controller.board.frame
        nativeZoom.isEnabled = false
        nativeZoom.stepIn(); nativeZoom.stepOut(); nativeZoom.reset(); settle()
        try expect(nativeZoom.factor == 1.1 && near(controller.board.frame, lockedFrame),
                   "Disabling workspace zoom preserves the native frame and nondefault content scale")
        nativeZoom.isEnabled = true
        try expect(nativeZoom.factor == 1.1 && near(controller.board.frame, lockedFrame),
                   "Reenabling workspace zoom does not resize the native window")
        try expect(defaults.bool(forKey: CornerController.boardZoomSizeKey), "Completed coupled zoom preserves explicit normal sizing")
        let normal = controller.board.frame
        controller.toggleExpandedWindow(); let expanded = controller.board.frame
        nativeZoom.setFactor(1.5); settle()
        try expect(near(controller.board.frame, expanded), "Expanded zoom remains expanded")
        controller.toggleExpandedWindow(); settle()
        try expect(near(controller.board.frame, normal) && nativeZoom.factor == 1.5,
                   "Restore returns the exact saved frame and retains current zoom; expected \(normal), actual \(controller.board.frame), factor \(nativeZoom.factor)")
        nativeZoom.setFactor(1.75); settle()
        try expect(controller.board.frame.width >= normal.width, "Restored geometry becomes the new reference without a jump")
        nativeZoom.resizeWindowWithZoom = false; let uncoupled = controller.board.frame
        nativeZoom.setFactor(0.9); settle()
        try expect(near(controller.board.frame, uncoupled), "Uncoupled zoom changes content only")
        nativeZoom.resizeWindowWithZoom = true
        try expect(near(controller.board.frame, uncoupled), "Enabling coupling does not immediately resize")
        let snapshot = WorkspaceZoomGeometry(frame: uncoupled, factor: 0.9)!
        nativeZoom.setFactor(1); settle()
        try expect(near(controller.board.frame, snapshot.frame(at: 1, visible: screen.visibleFrame)!),
                   "Next coupled command uses the current geometry and scale")
        let chosen = controller.board.frame
        state.showSettings(); settle()
        try expect(near(controller.board.frame, chosen), "Route-driven fitting retains an explicit coupled window size")
        state.openDaily(); settle()
        controller.beginBoardDrag(pointer: CGPoint(x: chosen.midX, y: chosen.maxY - 40))
        try expect(!nativeZoom.beginInteraction() && state.navigationWindowInteractionBlocked,
                   "Manual window movement blocks zoom and history")
        controller.finishBoardDragIfReleased(pressedMouseButtons: 0)
        try expect(!state.navigationWindowInteractionBlocked, "Finishing movement clears the busy state")
        try expect(nativeZoom.beginInteraction(), "A fresh session is accepted after movement")
        nativeZoom.update(to: 1.25)
        controller.dismiss()
        try expect(!nativeZoom.isInteracting && nativeZoom.factor == 1.25, "Closing retains the last valid factor and ends zoom")
        controller.showBoard(immediate: true); settle()
        try expect(nativeZoom.factor == 1.25, "Collapsing into and reopening from the robot preserves workspace zoom")
        state.openSearch(); state.query = "Before queued layout"; settle()
        let host = controller.captureHostingView
        func searchField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField,
               field.placeholderString == BoardView.searchPlaceholder { return field }
            return view.subviews.lazy.compactMap { searchField(in: $0) }.first
        }
        for reverseToCurrent in [false, true] {
            WorkspaceZoomViewport.begin(in: controller.board)
            let current = controller.board.frame
            WorkspaceZoomWindowRendering.apply(frame: current.insetBy(dx: -8, dy: -8), to: controller.board)
            try expect(WorkspaceZoomWindowRendering.deferLayoutIfResizing(host),
                "The real hosting view defers only an already queued native resize")
            let query = reverseToCurrent ? "After reversed resize" : "After cancelled resize"
            state.query = query
            host.needsLayout = true; host.layoutSubtreeIfNeeded()
            if reverseToCurrent {
                WorkspaceZoomWindowRendering.apply(frame: current, to: controller.board)
            } else { WorkspaceZoomWindowRendering.cancel(for: controller.board) }
            WorkspaceZoomViewport.end(in: controller.board)
            settle()
            try expect(searchField(in: host)?.stringValue == query,
                "Cancelled or reversed geometry still renders the latest real search field content")
            guard let field = searchField(in: host) else {
                throw NSError(domain: "WorkspaceZoomTests", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Search field missing after cancelled layout"])
            }
            try expect(controller.board.makeFirstResponder(field) && field.currentEditor() is NSTextView,
                "The real search field remains editable after deferred layout cancellation")
        }
        print("Workspace zoom: \(checks) checks passed")
    }

    @MainActor private static func checkCoalescedWindowFrames() throws {
        let original = CGRect(x: -20_000, y: -20_000, width: 420, height: 480)
        let window = CoalescedZoomFrameWindow(contentRect: original, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let layoutView = NSView(frame: CGRect(origin: .zero, size: original.size))
        window.contentView = layoutView
        defer { window.onSetFrame = nil; WorkspaceZoomViewport.end(in: window); window.close() }
        try expect(!WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView),
            "Ordinary content layout is never deferred without a pending native resize")
        WorkspaceZoomViewport.begin(in: window)
        var applications = 0
        var synchronousLayoutDeferrals: [Bool] = []
        window.onSetFrame = {
            synchronousLayoutDeferrals.append(WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView))
        }
        for step in 1...30 {
            let target = original.insetBy(dx: -CGFloat(step), dy: -CGFloat(step))
            WorkspaceZoomWindowRendering.apply(frame: target, to: window, didApply: { applications += 1 })
        }
        try expect(window.frame == original && WorkspaceZoomWindowRendering.hasPendingFrame(for: window),
            "A native event burst queues its latest frame without recursively resizing within the event")
        try expect(WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView),
            "Intermediate content layout joins the same pending native resize")
        settle()
        try expect(!WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView),
            "The final native resize releases content layout in the same main turn")
        try expect(window.frame == original.insetBy(dx: -30, dy: -30) && applications == 1
            && !WorkspaceZoomWindowRendering.hasPendingFrame(for: window),
            "The next main turn applies exactly the latest frame once")
        try expect(synchronousLayoutDeferrals == [true],
            "The native frame setter retains ownership while deferring intermediate host layout")
        window.onSetFrame = nil
        WorkspaceZoomWindowRendering.apply(frame: original, to: window, didApply: { applications += 1 })
        WorkspaceZoomViewport.end(in: window)
        try expect(window.frame == original && applications == 2
            && !WorkspaceZoomWindowRendering.hasPendingFrame(for: window),
            "Gesture completion flushes final geometry before releasing ownership")
        settle()
        try expect(applications == 2, "The obsolete queued callback cannot apply the flushed frame twice")
        WorkspaceZoomViewport.begin(in: window)
        WorkspaceZoomWindowRendering.apply(frame: original.insetBy(dx: -10, dy: -10), to: window)
        try expect(WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView),
            "A fresh resize owns only its own deferred content layout")
        layoutView.needsLayout = false
        WorkspaceZoomWindowRendering.cancel(for: window)
        try expect(layoutView.needsLayout && !WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView),
            "Cancelling native geometry re-invalidates deferred content instead of dropping its update")
        let manual = original.offsetBy(dx: 20, dy: 20)
        window.setFrame(manual, display: false)
        settle()
        try expect(window.frame == manual && !WorkspaceZoomWindowRendering.hasPendingFrame(for: window),
            "A superseding manual frame cannot be overwritten by a stale zoom callback")
        WorkspaceZoomWindowRendering.apply(frame: original, to: window)
        WorkspaceZoomWindowRendering.apply(frame: manual, to: window)
        settle()
        try expect(window.frame == manual && !WorkspaceZoomWindowRendering.hasPendingFrame(for: window),
            "Reversing to the current frame cancels an unapplied intermediate target")

        var queuedDuringFrame = false
        var layoutDeferredDuringFrame = false
        let intermediate = manual.insetBy(dx: -10, dy: -10)
        let latest = manual.insetBy(dx: -20, dy: -20)
        window.onSetFrame = {
            guard !queuedDuringFrame else { return }
            queuedDuringFrame = true
            layoutDeferredDuringFrame = WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView)
            WorkspaceZoomWindowRendering.apply(frame: latest, to: window, coalescing: true)
        }
        WorkspaceZoomWindowRendering.apply(frame: intermediate, to: window, coalescing: true)
        settle()
        try expect(layoutDeferredDuringFrame && window.frame == latest
            && !WorkspaceZoomWindowRendering.hasPendingFrame(for: window),
            "A frame queued reentrantly during native layout survives the previous commit and applies its final geometry")
        try expect(!WorkspaceZoomWindowRendering.deferLayoutIfResizing(layoutView),
            "Reentrant native commits release their layout ownership after the latest frame")
    }

    @MainActor private static func checkMasterZoomAvailability() throws {
        let name = "DaBin.MasterZoom.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: WorkspaceZoomSettings.enabledKey)
        let zoom = WorkspaceZoomSettings(defaults: defaults)
        try expect(zoom.isZoomEnabled && !zoom.isEnabled && !zoom.canZoomIn,
            "Upgrading retains the workspace-only choice without disabling existing preview zoom")
        zoom.isEnabled = true
        zoom.setFactor(1.25)
        zoom.isZoomEnabled = false
        zoom.stepIn(); zoom.stepOut(); zoom.reset(); zoom.setFactor(1.75)
        try expect(zoom.factor == 1.25 && !zoom.canZoomIn && !zoom.canZoomOut && !zoom.beginInteraction(),
            "The master switch locks every workspace zoom command at its visible scale")
        let restored = WorkspaceZoomSettings(defaults: defaults)
        try expect(!restored.isZoomEnabled && restored.isEnabled && restored.factor == 1.25,
            "Relaunch restores the master choice separately from the retained workspace choice")
        zoom.isZoomEnabled = true
        try expect(zoom.canZoomIn && zoom.factor == 1.25 && zoom.beginInteraction(),
            "Reenabling all zoom preserves scale and restores workspace input")
        zoom.update(to: 1.4)
        zoom.isZoomEnabled = false
        try expect(!zoom.isInteracting && zoom.factor == 1.4,
            "Disabling all zoom ends an applied workspace gesture without changing its visible scale")
        defaults.set("broken", forKey: WorkspaceZoomSettings.zoomEnabledKey)
        try expect(WorkspaceZoomSettings(defaults: defaults).isZoomEnabled,
            "A malformed master preference recovers the enabled default")
    }
}
