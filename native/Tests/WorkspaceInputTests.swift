import AppKit
import Foundation

private final class WorkspaceTestEvent: NSEvent {
    let kind: NSEvent.EventType
    weak var target: NSWindow?
    let point: CGPoint
    let eventPhase: NSEvent.Phase
    let momentum: NSEvent.Phase
    let flags: NSEvent.ModifierFlags
    let dx: CGFloat
    let dy: CGFloat
    let magnificationValue: CGFloat
    let button: Int
    let precise: Bool
    let stamp: TimeInterval
    init(_ kind: NSEvent.EventType, window: NSWindow, point: CGPoint = CGPoint(x: 250, y: 150),
         phase: NSEvent.Phase = [], momentum: NSEvent.Phase = [], flags: NSEvent.ModifierFlags = [],
         x: CGFloat = 0, y: CGFloat = 0, magnification: CGFloat = 0, button: Int = 0, precise: Bool = true) {
        self.kind = kind; target = window; self.point = point; eventPhase = phase; self.momentum = momentum
        self.flags = flags; dx = x; dy = y; magnificationValue = magnification; self.button = button
        self.precise = precise; stamp = ProcessInfo.processInfo.systemUptime
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("Unused fixture decoder") }
    override var type: NSEvent.EventType { kind }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: CGPoint { point }
    override var phase: NSEvent.Phase { eventPhase }
    override var momentumPhase: NSEvent.Phase { momentum }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var scrollingDeltaX: CGFloat { dx }
    override var scrollingDeltaY: CGFloat { dy }
    override var deltaX: CGFloat { dx }
    override var deltaY: CGFloat { dy }
    override var magnification: CGFloat { magnificationValue }
    override var buttonNumber: Int { button }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var timestamp: TimeInterval { stamp }
}

@MainActor private final class InputNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { fatalError("Input QA never requests permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}
@MainActor private final class InputHost: NSView { override var acceptsFirstResponder: Bool { true } }
@MainActor private final class InputDocument: NSView, DaBinDocumentGestureOwner {
    override var acceptsFirstResponder: Bool { true }
}
@MainActor private final class InputEditor: NSTextView {
    var claimsKey = true
    var hasComposition = false
    var equivalents = 0
    override func hasMarkedText() -> Bool { hasComposition }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { equivalents += 1; return claimsKey }
}

/// Native windows and own-process synthetic events. No global event posting,
/// user archive, personal clipboard, hardware gesture simulation or permissions.
@main @MainActor private final class WorkspaceInputTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1
    static func main() {
        let app = NSApplication.shared
        let delegate = WorkspaceInputTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try Self.writeResult(passed: false, error: "Native Workspace Input QA did not finish")
                try await Self.run()
                try Self.writeResult(passed: true)
                result = 0
            }
            catch {
                result = 1
                try? Self.writeResult(passed: false, error: String(describing: error))
                fputs("Workspace input QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: WorkspaceInputTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func expect(_ pass: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard pass() else { throw NSError(domain: "WorkspaceInputTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func settle(_ milliseconds: Int = 50) async {
        await Task.yield(); try? await Task.sleep(for: .milliseconds(milliseconds))
    }
    private static func writeResult(passed: Bool, error: String? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"] else { return }
        var result: [String: Any] = ["passed": passed, "checks": checks,
            "suite": "WorkspaceInputTests", "pid": ProcessInfo.processInfo.processIdentifier]
        if let error { result["error"] = error }
        try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            .write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    private static func activationDiagnostic(_ window: NSWindow) -> String {
        "active=\(NSApp.isActive) hidden=\(NSApp.isHidden) key=\(window.isKeyWindow) visible=\(window.isVisible) appKey=\(NSApp.keyWindow?.windowNumber ?? -1) fixture=\(window.windowNumber) buttons=\(NSEvent.pressedMouseButtons)"
    }
    private static func waitForActivation(_ window: NSWindow) async -> Bool {
        // Wait for native activation already requested by the fixture. Do not
        // substitute flags, resend input, or bypass an unavailable desktop.
        for _ in 0..<200 {
            if NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow === window
                && window.isKeyWindow && window.isVisible { return true }
            await settle(10)
        }
        return false
    }
    private static func key(_ text: String, window: NSWindow, modifiers: NSEvent.ModifierFlags = .command,
                            repeatKey: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: 42)!
    }

    private static func checkProjectManagementInput(state: AppState, input: WorkspaceInputController,
                                                     window: NSWindow, host: InputHost) async throws {
        input.cancel()
        try expect(window.makeFirstResponder(host), "Manager input starts with its own native background responder")
        let project = "Fictional manager input"
        try state.workspace.createProject(name: project, colorHex: "556677")
        state.openNewTask()
        let draft = state.newTaskDraft
        draft.text = "An unfinished manager input task"
        draft.reminderEnabled = true; draft.reminderMode = .countdown
        draft.countdownHours = 0; draft.countdownMinutes = 0; draft.validationFailed = true
        try expect(draft.hasUnresolvedValidation, "Manager input retains an actually invalid task draft")
        state.presentProjectManagement(project: project)
        let historyIndex = state.navigationHistory.index
        let factor = state.workspaceZoom.factor
        let editor = InputEditor(frame: NSRect(x: 20, y: 20, width: 100, height: 80))
        defer {
            state.workspace.failureInjector = nil
            state.navigationWindowInteractionBlocked = false
            editor.hasComposition = false
            window.makeFirstResponder(host); editor.removeFromSuperview()
            state.showingProjectManagement = false
            state.cancelNewTask()
            input.cancel()
        }
        func unchanged(_ context: String) throws {
            try expect(state.showingProjectManagement && state.route == .newTask
                && state.newTaskDraft === draft && draft.hasUnresolvedValidation
                && draft.text == "An unfinished manager input task"
                && state.navigationHistory.index == historyIndex && state.workspaceZoom.factor == factor,
                "\(context): management retains the exact invalid task, route, history and zoom")
        }
        try expect(input.blocked && input.enabled(.back) && input.enabled(.back, target: .workspace),
            "Embedded management exposes only its own Back despite the underlying invalid task")
        var request = state.projectManagementBackRequest
        let back = key("[", window: window)
        try expect(input.key(back) && input.key(back) && input.perform(.back, event: back)
            && state.projectManagementBackRequest == request + 1,
            "Native manager Back and duplicate key/menu dispatch request exactly one return")
        request = state.projectManagementBackRequest
        try expect(input.perform(.back, target: .workspace) && state.projectManagementBackRequest == request + 1,
            "The explicit View Back command uses the manager's return request")
        request = state.projectManagementBackRequest
        let mouseDown = WorkspaceTestEvent(.otherMouseDown, window: window, button: 3)
        try expect(input.handle(mouseDown) && input.handle(mouseDown)
            && input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 3))
            && state.projectManagementBackRequest == request + 1,
            "Manager mouse Back consumes its paired release without another return")
        request = state.projectManagementBackRequest
        let swipe = WorkspaceTestEvent(.swipe, window: window, phase: .ended, x: -1)
        try expect(input.handle(swipe) && input.handle(swipe)
            && state.projectManagementBackRequest == request + 1 && input.owner == nil,
            "A completed native manager Back swipe requests one return and releases its owner")
        for (command, text) in [(WorkspaceCommand.forward, "]"), (.zoomIn, "+"), (.zoomOut, "-"), (.resetZoom, "0")] {
            try expect(!input.enabled(command) && !input.perform(command) && !input.key(key(text, window: window)),
                "The manager keeps \(command) blocked rather than dispatching behind its screen")
        }
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.2))
            && !input.handle(WorkspaceTestEvent(.scrollWheel, window: window, flags: .command, y: 20))
            && !state.workspaceZoom.isInteracting && input.owner == nil,
            "The manager cannot start a hidden workspace zoom through pinch or modified wheel")
        try unchanged("Ordinary manager commands")

        func rejectsBack(_ context: String) throws {
            let before = state.projectManagementBackRequest
            try expect(!input.enabled(.back) && !input.perform(.back)
                && !input.key(key("[", window: window))
                && !input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 3))
                && state.projectManagementBackRequest == before,
                "\(context): native manager Back cannot bypass its admission guard")
            try unchanged(context)
        }
        state.navigationWindowInteractionBlocked = true
        try rejectsBack("Active window interaction")
        state.navigationWindowInteractionBlocked = false
        host.addSubview(editor); editor.hasComposition = true
        try expect(window.makeFirstResponder(editor), "Manager IME fixture owns a real native editor")
        try rejectsBack("Marked-text composition")
        try expect(editor.equivalents == 0, "Blocked manager Back leaves the composing editor's key-equivalent path untouched")
        editor.hasComposition = false; window.makeFirstResponder(host); editor.removeFromSuperview()

        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 150, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet, completionHandler: { _ in })
        await settle()
        try expect(window.attachedSheet === sheet, "The manager modal fixture uses an actual attached native sheet")
        try rejectsBack("Attached modal sheet")
        window.endSheet(sheet); sheet.orderOut(nil); sheet.close()
        window.makeKeyAndOrderFront(nil)
        let active = await waitForActivation(window)
        try expect(active, "Manager input regains its real key window after the sheet; \(activationDiagnostic(window))")

        var checkedBusy = false
        state.workspace.failureInjector = {
            guard !checkedBusy else { return }
            checkedBusy = true
            let before = state.projectManagementBackRequest
            try expect(state.isArchiveOperationRunning && !input.enabled(.back),
                "A real archive transaction disables the manager's Back command")
            try expect(input.perform(.back) && input.key(key("[", window: window))
                && input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 3)),
                "Busy manager Back is consumed through menu, key and mouse paths")
            state.back()
            try expect(state.projectManagementBackRequest == before,
                "Busy native and direct Back never enqueue a dismissal for after the transaction")
            try unchanged("Archive transaction owns management")
        }
        _ = try await state.manageProject(name: project, action: .archive)
        state.workspace.failureInjector = nil
        try expect(checkedBusy && !state.isArchiveOperationRunning && input.enabled(.back),
            "The real archive transaction exercises and then releases busy manager Back admission")
        try unchanged("Archive transaction completed")
    }

    private static func checkZoomAvailability(state: AppState, input: WorkspaceInputController,
                                              window: NSWindow, host: InputHost) async throws {
        input.cancel()
        window.makeFirstResponder(host)
        state.openLibrary(); state.showReminders()
        let zoom = state.workspaceZoom
        zoom.isEnabled = true
        zoom.setFactor(1.25)
        let lockedFrame = window.frame
        let initialWrites = zoom.persistenceCount
        let originalApplied = zoom.onFactorChanged
        let originalEnded = zoom.onInteractionEnded
        let originalTrackSwipe = input.trackSwipe
        var applied = 0
        var ended = 0
        zoom.onFactorChanged = { factor in applied += 1; originalApplied?(factor) }
        zoom.onInteractionEnded = { ended += 1; originalEnded?() }
        defer {
            input.cancel()
            zoom.onFactorChanged = originalApplied
            zoom.onInteractionEnded = originalEnded
            input.trackSwipe = originalTrackSwipe
            zoom.isEnabled = true
            zoom.reset()
        }
        zoom.isEnabled = false
        try expect(!input.blocked && !state.isNavigationBlocked && zoom.factor == 1.25,
            "Disabling only workspace zoom leaves normal window input and navigation available")
        for (command, characters) in [(WorkspaceCommand.zoomIn, "+"), (.zoomOut, "-"), (.resetZoom, "0")] {
            try expect(!input.enabled(command, target: .workspace)
                && !input.perform(command, target: .workspace) && !input.key(key(characters, window: window)),
                "Disabled workspace \(command) rejects both menu and native keyboard dispatch")
        }
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window,
            phase: .began, magnification: 0.4)) && input.owner == nil,
            "Disabled workspace consumes a pinch without reserving its owner")
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, flags: .command, y: 40))
            && input.owner == nil, "Disabled workspace consumes Command wheel without starting zoom")
        input.flush()
        await settle(260)
        try expect(zoom.factor == 1.25 && !zoom.isInteracting && applied == 0 && ended == 0
            && zoom.persistenceCount == initialWrites && window.frame == lockedFrame,
            "Disabled inputs cannot apply a delayed frame, change window geometry or persist a scale")
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, y: 12, precise: false))
            && input.owner == nil, "A plain wheel keeps native scrolling while workspace zoom is off")
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, y: 12))
            && input.owner == .scrolling, "A precise vertical wheel still owns native scrolling with zoom off")
        zoom.isEnabled = true; zoom.isEnabled = false
        try expect(input.owner == .scrolling,
            "Changing workspace zoom availability does not interrupt an existing native scroll")
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .ended))
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window,
            flags: [.control, .command], y: 30)) && input.owner == nil,
            "Control plus Command wheel remains system accessibility input with workspace zoom off")
        try expect(input.key(key("[", window: window)) && state.route == .library
            && input.key(key("]", window: window)) && state.route == .reminders,
            "Back and Forward keyboard commands remain available with workspace zoom off")
        try expect(input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 3))
            && state.route == .library
            && input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 4))
            && state.route == .reminders, "Mouse history remains available with workspace zoom off")
        let editor = InputEditor(frame: NSRect(x: 20, y: 20, width: 100, height: 80))
        host.addSubview(editor); window.makeFirstResponder(editor)
        try expect(input.key(key("+", window: window)) && editor.equivalents == 1 && zoom.factor == 1.25,
            "Disabling workspace zoom preserves the editor's first refusal for its native shortcut")
        window.makeFirstResponder(host); editor.removeFromSuperview()

        zoom.isEnabled = true
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window,
            phase: .began, magnification: 0.2)) && zoom.isInteracting && input.owner == .zoom,
            "Reenabled workspace starts a fresh pinch before its coalesced frame")
        zoom.isEnabled = false
        try expect(!zoom.isInteracting && input.owner == nil && zoom.anchorInWindow == nil,
            "Disabling a queued pinch immediately releases the interaction, owner and anchor")
        input.flush(); await settle(260)
        try expect(zoom.factor == 1.25 && applied == 0 && ended == 1 && zoom.persistenceCount == initialWrites,
            "Disabling before the first frame drops the queued pinch without a scale write or geometry hook")
        zoom.isEnabled = true
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, flags: .command, y: 20)),
            "Reenabled workspace can queue a Command wheel pulse")
        zoom.isEnabled = false
        zoom.isEnabled = true
        await settle(260)
        try expect(zoom.factor == 1.25 && applied == 0 && ended == 2 && input.owner == nil
            && !zoom.isInteracting && zoom.persistenceCount == initialWrites,
            "A cancelled wheel's display and inactivity timers cannot replay after immediate reenabling")
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window,
            phase: .began, magnification: 0.1)), "A new pinch starts after discarded wheel work")
        input.flush()
        let visibleFactor = zoom.factor
        try expect(visibleFactor > 1.25 && applied == 1, "The fresh pinch applies exactly one visible frame")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .changed, magnification: 0.2))
        zoom.isEnabled = false
        zoom.isEnabled = true
        await settle(260)
        try expect(zoom.factor == visibleFactor && applied == 1 && ended == 3 && input.owner == nil
            && !zoom.isInteracting && zoom.persistenceCount == initialWrites + 1,
            "Disable after an applied tick persists that visible factor once and drops the later queued tick")
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window,
            phase: .began, magnification: 0.05)), "A fresh gesture works after disabling an applied pinch")
        input.flush(); input.finish()
        try expect(zoom.factor > visibleFactor && applied == 2 && ended == 4,
            "Reenabled gesture applies normally without a stale pending frame")

        typealias SwipeCallback = (CGFloat, NSEvent.Phase, Bool, UnsafeMutablePointer<ObjCBool>) -> Void
        var swipeCallback: SwipeCallback?
        input.trackSwipe = { _, _, _, callback in swipeCallback = callback }
        let historyIndex = state.navigationHistory.index
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15))
            && input.owner == .swipe, "A native history swipe can start before changing zoom availability")
        zoom.isEnabled = false
        try expect(input.owner == .swipe, "Disabling workspace zoom preserves an active history swipe owner")
        var stop = ObjCBool(false)
        swipeCallback?(1, .ended, true, &stop)
        try expect(state.navigationHistory.index == historyIndex - 1 && state.route == .library && input.owner == nil,
            "An admitted history callback still commits after workspace zoom is disabled")
        try expect(input.perform(.forward) && state.route == .reminders,
            "The disabled workspace still permits Forward after a fluid Back gesture")

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let capture = try await state.store.importData(png, filename: "Workspace zoom preference.png")
        state.openCapture(capture.id)
        let preview = state.captureZoomState(for: capture)
        preview.updateGeometry(viewport: CGSize(width: 200, height: 160), content: CGSize(width: 800, height: 600))
        let document = InputDocument(frame: NSRect(x: 10, y: 10, width: 110, height: 90))
        host.addSubview(document)
        defer { window.makeFirstResponder(host); document.removeFromSuperview() }
        zoom.isEnabled = true
        let documentBegin = WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .began, magnification: 0.1)
        try expect(input.admitPreviewGesture(documentBegin) == .preview && input.owner == .child,
            "Preview magnification owns its document before the workspace setting changes")
        zoom.isEnabled = false
        try expect(input.owner == .child && input.admitPreviewGesture(WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .changed, magnification: 0.1)) == .preview,
            "Disabling workspace zoom neither cancels nor steals an active preview gesture")
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .ended)) == .preview && input.owner == nil,
            "Preview completion remains admitted and releases its original child owner")
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.scrollWheel, window: window,
            point: CGPoint(x: 50, y: 50), flags: .command, y: 12)) == .preview,
            "Command wheel still reaches its independent preview while workspace zoom is off")
        try expect(CapturePreviewGestureAdmission.resolve(WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .began, magnification: 0.1), in: document) == .preview,
            "A standalone preview's admission is unaffected by the workspace setting")
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.scrollWheel, window: window,
            point: CGPoint(x: 50, y: 50), flags: [.control, .command], y: 12)) == .native,
            "System Control scrolling retains native preview admission with workspace zoom off")
        window.makeFirstResponder(document)
        let previewScale = preview.scale
        let workspaceFactor = zoom.factor
        try expect(input.enabled(.zoomIn) && !input.enabled(.zoomIn, target: .workspace)
            && input.key(key("+", window: window)) && preview.scale > previewScale && zoom.factor == workspaceFactor,
            "Automatic native preview zoom remains enabled while explicit workspace zoom stays locked")
        try expect(input.key(key("0", window: window)) && preview.mode == .fit && zoom.factor == workspaceFactor,
            "Preview Reset remains independent of the disabled workspace preference")
        preview.zoomIn()
        let lockedPreviewScale = preview.scale
        zoom.isZoomEnabled = false
        try expect(!preview.isEnabled && !input.enabled(.zoomIn) && !input.enabled(.zoomOut)
            && input.key(key("+", window: window)) && preview.scale == lockedPreviewScale,
            "The master switch disables preview commands and consumes the shortcut before a native document can zoom")
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .began, magnification: 0.3)) == .consumed,
            "Disabled preview pinch never reaches its native magnification owner")
        _ = input.admitPreviewGesture(WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .ended))
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.scrollWheel, window: window,
            point: CGPoint(x: 50, y: 50), flags: .command, y: 12)) == .consumed,
            "Disabled modified preview wheel cannot bypass the master setting")
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.scrollWheel, window: window,
            point: CGPoint(x: 50, y: 50), y: -12)) == .preview,
            "Ordinary preview scrolling remains admitted while all zoom is off")
        try expect(input.key(key("0", window: window)) && preview.mode == .fit,
            "The explicit preview reset shortcut remains available while magnification is locked")
        zoom.isZoomEnabled = true
        try expect(preview.isEnabled && input.enabled(.zoomIn), "Cached preview input follows reenabling immediately")
        let caption = try state.store.createNote(text: "Fixed-scale text caption")
        state.openCapture(caption.id)
        let captionZoom = state.captureZoomState(for: caption)
        let fixedScale = captionZoom.scale
        for command in ["+", "-", "0"] {
            try expect(input.key(key(command, window: window)) && captionZoom.scale == fixedScale
                && zoom.factor == workspaceFactor, "A native document responder cannot magnify a text caption using ⌘\(command)")
        }
        try expect(!input.enabled(.zoomIn) && !input.enabled(.zoomOut) && !input.enabled(.resetZoom),
            "The automatic zoom commands are unavailable for a text caption")
        for phase in [NSEvent.Phase.began, .changed, .ended] {
            let pinch = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 50, y: 50),
                phase: phase, magnification: 0.2)
            try expect(input.admitPreviewGesture(pinch) == .consumed,
                "The caption consumes a native pinch through its complete gesture lifecycle")
        }
        try expect(input.owner == nil && !captionZoom.isEnabled && zoom.factor == workspaceFactor,
            "A blocked pinch leaves neither a workspace scale change nor a pending gesture")
        document.removeFromSuperview(); window.makeFirstResponder(host); input.cancel()
        state.openLibrary(); zoom.isEnabled = true
        let beforeQueuedMasterDisable = zoom.factor
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window,
            phase: .began, magnification: 0.2)), "A fresh workspace pinch queues before turning all zoom off")
        zoom.isZoomEnabled = false
        try expect(input.owner == nil && !zoom.isInteracting,
            "The master switch immediately retires queued workspace input")
        zoom.isZoomEnabled = true
        await settle(260)
        try expect(zoom.factor == beforeQueuedMasterDisable,
            "Reenabling cannot replay the workspace frame queued before master disable")
    }

    private static func checkNonKeyPointerInput(state: AppState, otherWindow: NSWindow, defaults: UserDefaults) async throws {
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        let host = DailyCaptureHostingView(state: state, theme: theme)
        let panel = DailyCapturePanel(contentRect: NSRect(x: -8_000, y: -8_000, width: 400, height: 480),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.captureHostingView = host
        panel.contentView = host
        panel.orderFront(nil)
        defer { host.workspaceInput.cancel(); panel.orderOut(nil); panel.contentView = nil; panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        // Register an isolated content surface, as the board does for its scroll area.
        let surface = WorkspaceInputRegionView(frame: host.bounds)
        host.addSubview(surface)
        let input = host.workspaceInput!, zoom = state.workspaceZoom
        let original = zoom.factor
        defer { zoom.setFactor(original) }
        try expect(panel.isVisible && !panel.isKeyWindow, "The floating board remains non-key during pointer-owned input")
        panel.sendEvent(WorkspaceTestEvent(.magnify, window: panel, phase: .began, magnification: 0.15))
        panel.sendEvent(WorkspaceTestEvent(.magnify, window: panel, phase: .ended))
        try expect(zoom.factor > original && !zoom.isInteracting && !panel.isKeyWindow,
                   "Pinching over the non-key board reaches its native panel without taking keyboard focus")
        let afterPinch = zoom.factor
        panel.sendEvent(WorkspaceTestEvent(.scrollWheel, window: panel, flags: .command, y: 20))
        input.finish()
        try expect(zoom.factor > afterPinch && !panel.isKeyWindow,
                   "A modified wheel event delivered to the non-key panel zooms its own workspace")
        let afterWheel = zoom.factor
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: panel, y: 12, precise: false)),
                   "An ordinary wheel remains available to the panel's native scroll view")
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: otherWindow, phase: .began, magnification: 0.3))
            && !input.handle(WorkspaceTestEvent(.swipe, window: panel, phase: .ended, x: -1))
            && zoom.factor == afterWheel, "Other windows' zoom and key-only history input keep their normal owners")
        let document = InputDocument(frame: NSRect(x: 225, y: 125, width: 75, height: 75))
        host.addSubview(document)
        let insideDocument = document.convert(CGPoint(x: document.bounds.midX, y: document.bounds.midY), to: nil)
        let pinch = WorkspaceTestEvent(.magnify, window: panel, point: insideDocument, phase: .began, magnification: 0.1)
        try expect(input.admitPreviewGesture(pinch, in: document) == .preview
            && input.ownsPreviewGesture(pinch, in: document) && zoom.factor == afterWheel,
            "The child preview owns a non-key document pinch without the board also zooming")
        input.cancel()
        theme.setWorkspaceStyle(.classic)
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: panel, phase: .began, magnification: 0.1))
            && !input.handle(WorkspaceTestEvent(.scrollWheel, window: panel, flags: .command, y: 20))
            && zoom.factor == afterWheel, "Classic retains its key-window requirement after switching the same panel")
    }

    private static func run() async throws {
        try expect(WorkspaceInputPolicy.command(characters: "[", modifiers: .command) == .back, "Command bracket goes Back")
        try expect(WorkspaceInputPolicy.command(characters: "]", modifiers: [.command, .capsLock]) == .forward, "Caps Lock does not remove Forward")
        try expect(WorkspaceInputPolicy.command(characters: "+", modifiers: [.command, .shift]) == .zoomIn, "Shifted plus supports layout-independent Zoom In")
        try expect(WorkspaceInputPolicy.command(characters: "=", modifiers: .command) == .zoomIn, "Equals supports Zoom In")
        try expect(WorkspaceInputPolicy.command(characters: "א", modifiers: .command) == nil, "Non-US characters are not mapped from a hard-coded keycode")
        try expect(WorkspaceInputPolicy.command(characters: "-", modifiers: [.command, .control]) == nil, "Control combinations remain system/editor input")
        for number in [0, 1, 2, 5, 8] { try expect(WorkspaceInputPolicy.auxiliaryButton(number) == nil, "Button \(number) retains native behavior") }
        try expect(WorkspaceInputPolicy.completedSwipe(amount: 1, cancelled: true) == nil, "Cancelled recognizer never commits")
        try expect(WorkspaceInputPolicy.completedSwipe(amount: 0.7, cancelled: false) == nil, "Incomplete recognizer never commits")
        try expect(WorkspaceInputPolicy.completedSwipe(amount: -.infinity, cancelled: false) == nil, "Nonfinite swipe is ignored")
        try expect(WorkspaceInputPolicy.completedSwipe(amount: -1, cancelled: false) == .forward, "Fluid recognizer negative completion is Forward")
        try expect(!WorkspaceInputPolicy.qualifiesForWheelZoom(modifiers: [.command, .control], momentum: []), "Control-scroll cannot zoom workspace")
        try expect(!WorkspaceInputPolicy.qualifiesForWheelZoom(modifiers: .command, momentum: .changed), "Momentum cannot zoom workspace")

        let savedFocus = NativeNavigationFocus(identifier: "search", location: 2, length: 3)
        let decodedFocus = NativeNavigationFocus.decode(savedFocus.encoded!)
        try expect(decodedFocus.identifier == "search" && decodedFocus.selection(clampedTo: 10) == NSRange(location: 2, length: 3),
                   "Focus stores native insertion/selection offsets without text")
        try expect(decodedFocus.selection(clampedTo: 3) == NSRange(location: 2, length: 1), "Shorter current text clamps old selection")
        try expect(NativeNavigationFocus(identifier: "editor", location: -4, length: -2).selection(clampedTo: 8) == NSRange(location: 0, length: 0),
                   "Malformed negative offsets cannot select outside editor")
        try expect(NativeNavigationFocus.decode("legacy-control").identifier == "legacy-control", "Legacy focus identity remains readable")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinInputQA-\(UUID())")
        let defaultsName = "DaBinInputQA.\(UUID())"
        let defaults = UserDefaults(suiteName: defaultsName)!
        let pasteboard = NSPasteboard(name: .init(defaultsName))
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Input QA never reads clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: InputNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(pasteboard: pasteboard))
        let host = InputHost(frame: NSRect(x: 0, y: 0, width: 440, height: 360))
        let window = NSWindow(contentRect: NSRect(x: 180, y: 180, width: 440, height: 360),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.title = "DaBin isolated input QA"; window.contentView = host
        let region = WorkspaceInputRegionView(frame: host.bounds); host.addSubview(region)
        let input = WorkspaceInputController(state: state, host: host)
        input.attach(to: window); input.swipePreference = { true }
        defer {
            input.cancel(); input.attach(to: nil); window.orderOut(nil); window.contentView = nil; window.close()
            auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown()
            pasteboard.releaseGlobally(); defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: root)
        }
        try await checkNonKeyPointerInput(state: state, otherWindow: window, defaults: defaults)
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        let initiallyActive = await waitForActivation(window)
        window.makeFirstResponder(host)
        try expect(initiallyActive && window.isKeyWindow && window.isVisible,
            "Fixture obtains real own-process key window; \(activationDiagnostic(window))")
        state.openLibrary(); state.showReminders()
        let before = state.navigationHistory.index
        let back = key("[", window: window)
        try expect(input.key(back) && state.route == .library, "Native key dispatcher goes Back")
        try expect(input.key(back) && state.navigationHistory.index == before - 1, "Responder duplicate does not navigate twice")
        try expect(input.perform(.back, event: back) && state.navigationHistory.index == before - 1, "Menu duplicate shares suppression")
        try expect(input.key(key("]", window: window)) && state.route == .reminders, "Native Forward uses visited view")
        try expect(input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 3)) && state.route == .library, "Mouse Back uses same history")
        try expect(input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 4)) && state.route == .reminders, "Mouse Forward uses same history")
        try expect(!input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 2)), "Middle click is untouched")
        let mouseIndex = state.navigationHistory.index
        let mouseBackDown = WorkspaceTestEvent(.otherMouseDown, window: window, button: 3)
        try expect(input.handle(mouseBackDown) && state.route == .library && state.navigationHistory.index == mouseIndex - 1,
                   "Mouse Back commits on button Down")
        try expect(input.handle(mouseBackDown)
            && input.handle(WorkspaceTestEvent(.otherMouseDown, window: window, button: 3))
            && state.navigationHistory.index == mouseIndex - 1, "Duplicate or held Back Down cannot navigate again")
        let mouseBackUp = WorkspaceTestEvent(.otherMouseUp, window: window, button: 3)
        state.navigationValidationBlocked = true
        try expect(input.handle(mouseBackUp) && input.handle(mouseBackUp) && state.navigationHistory.index == mouseIndex - 1,
                   "Paired Back release is consumed even when navigation becomes validation-blocked")
        state.navigationValidationBlocked = false
        let mouseForwardDown = WorkspaceTestEvent(.otherMouseDown, window: window, button: 4)
        try expect(input.handle(mouseForwardDown) && state.route == .reminders && state.navigationHistory.index == mouseIndex,
                   "Mouse Forward commits on button Down")
        let mouseForwardUp = WorkspaceTestEvent(.otherMouseUp, window: window, button: 4)
        try expect(input.handle(mouseForwardUp) && input.handle(mouseForwardUp) && state.navigationHistory.index == mouseIndex,
                   "Forward release and its duplicate cannot navigate twice")
        try expect(input.handle(WorkspaceTestEvent(.otherMouseDown, window: window, button: 3))
            && state.navigationHistory.index == mouseIndex - 1, "Back press before focus loss navigates once")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        guard await waitForActivation(window) else {
            throw NSError(domain: "WorkspaceInputActivation", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Reactivation requires the real fixture key window; \(activationDiagnostic(window))"])
        }
        let releasedAfterFocus = WorkspaceTestEvent(.otherMouseUp, window: window, button: 3)
        try expect(input.handle(releasedAfterFocus) && state.navigationHistory.index == mouseIndex - 1,
                   "Reactivated window consumes the release of a press interrupted by focus loss")
        try expect(input.handle(WorkspaceTestEvent(.otherMouseUp, window: window, button: 4)) && state.route == .reminders,
                   "Up-only Forward driver remains supported after interrupted Back pairing")
        try expect(!input.handle(WorkspaceTestEvent(.otherMouseDown, window: window, button: 2)), "Middle button Down stays native")
        try expect(input.key(key("[", window: window, repeatKey: true)) && state.route == .reminders, "Held shortcut does not cascade")

        let editor = InputEditor(frame: NSRect(x: 20, y: 20, width: 100, height: 80)); host.addSubview(editor)
        window.makeFirstResponder(editor)
        let editorEvent = key("[", window: window)
        try expect(input.key(editorEvent) && editor.equivalents == 1 && state.route == .reminders, "Editor first refusal retains its command")
        try expect(input.key(editorEvent) && editor.equivalents == 1, "Claimed editor command is also deduplicated")
        editor.hasComposition = true
        try expect(!input.key(key("[", window: window)) && editor.equivalents == 1, "IME composition blocks navigation without invoking editor shortcut")
        editor.hasComposition = false; editor.claimsKey = false
        try expect(input.key(key("[", window: window)) && state.route == .library, "Unclaimed editor shortcut reaches shared history")
        window.makeFirstResponder(host); editor.removeFromSuperview()
        state.showReminders()
        let doc = InputDocument(frame: NSRect(x: 10, y: 10, width: 110, height: 90)); host.addSubview(doc)
        try expect(CapturePreviewGestureAdmission.resolve(WorkspaceTestEvent(.magnify, window: window,
            phase: .mayBegin), in: doc) == .consumed,
            "A standalone canvas preface cannot leave Fit without a zoom action")
        try expect(CapturePreviewGestureAdmission.resolve(WorkspaceTestEvent(.magnify, window: window,
            phase: .cancelled, magnification: -0.8), in: doc) == .consumed,
            "A standalone canvas ignores cancelled terminal magnification")
        window.makeFirstResponder(doc)
        try expect(!input.key(key("+", window: window)), "Document owns generic zoom shortcuts")
        window.makeFirstResponder(host)
        let childSwipeIndex = state.navigationHistory.index
        try expect(!input.handle(WorkspaceTestEvent(.swipe, window: window, point: CGPoint(x: 50, y: 50), x: -1))
            && input.owner == nil && state.navigationHistory.index == childSwipeIndex,
                   "One-shot recognized child swipe releases ownership without stealing navigation")
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 50, y: 50), phase: .mayBegin)), "Document owns initial gesture surface")
        try expect(input.owner == .child, "Child owner latched at mayBegin")
        try expect(!input.handle(WorkspaceTestEvent(.swipe, window: window, phase: .began, x: -1))
            && input.owner == .child && state.navigationHistory.index == childSwipeIndex,
                   "Moved-pointer recognized began duplicate cannot steal an existing child gesture")
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.4))
                   && input.owner == .child && state.workspaceZoom.factor == 1, "Moved pointer on began cannot steal document gesture")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .ended))
        try expect(input.owner == nil, "Child gesture clears when ended")
        let monitoredMayBegin = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 50, y: 50), phase: .mayBegin)
        try expect(input.admitPreviewGesture(monitoredMayBegin, in: doc) == .consumed && input.owner == .child
            && !input.handle(monitoredMayBegin), "A monitored mayBegin reserves its child once without applying zoom")
        let monitoredBegin = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 50, y: 50),
            phase: .began, magnification: 0.1)
        try expect(input.admitPreviewGesture(monitoredBegin, in: doc) == .preview && input.owner == .child,
            "An early document monitor latches the existing controller's child owner")
        try expect(!input.handle(monitoredBegin) && input.owner == .child,
            "Later panel dispatch reuses the same native began instead of resetting ownership")
        try expect(input.admitPreviewGesture(monitoredBegin, in: doc) == .consumed && input.owner == .child,
            "The exact same native event cannot be admitted to its preview twice")
        let monitoredEnd = WorkspaceTestEvent(.magnify, window: window, phase: .ended)
        try expect(input.ownsPreviewGesture(monitoredEnd, in: doc)
            && !input.ownsPreviewGesture(monitoredEnd, in: host),
            "An outside terminal event remains reserved for its exact original preview")
        try expect(input.admitPreviewGesture(monitoredEnd, in: doc) == .preview && input.owner == nil,
            "The document's terminal decision survives releasing its child owner")
        try expect(input.ownsPreviewGesture(monitoredEnd, in: doc),
            "The exact terminal cache retains preview identity after live ownership clears")
        try expect(!input.handle(monitoredEnd) && input.owner == nil,
            "Duplicate terminal panel dispatch cannot start a replacement gesture")
        let otherDocument = InputDocument(frame: NSRect(x: 130, y: 10, width: 100, height: 90))
        host.addSubview(otherDocument)
        let unfinishedBegin = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 50, y: 50),
            phase: .began, magnification: 0.1)
        try expect(input.admitPreviewGesture(unfinishedBegin, in: doc) == .preview,
            "The original preview owns an unfinished native gesture")
        let crossesIntoOther = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 160, y: 50),
            phase: .changed, magnification: 0.1)
        try expect(input.admitPreviewGesture(crossesIntoOther, in: otherDocument) == .native
            && input.ownsPreviewGesture(crossesIntoOther, in: doc),
            "A second preview passes a crossing event through to its original owner")
        let replacementBegin = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 160, y: 50),
            phase: .began, magnification: 0.1)
        try expect(input.admitPreviewGesture(replacementBegin, in: otherDocument) == .preview
            && input.ownsPreviewGesture(replacementBegin, in: otherDocument)
            && !input.ownsPreviewGesture(replacementBegin, in: doc),
            "A genuinely fresh began replaces an unfinished gesture with the new preview owner")
        let outsideCancellation = WorkspaceTestEvent(.magnify, window: window,
            phase: .cancelled, magnification: -0.5)
        try expect(input.ownsPreviewGesture(outsideCancellation, in: otherDocument)
            && input.admitPreviewGesture(outsideCancellation, in: otherDocument) == .consumed
            && input.owner == nil && input.ownsPreviewGesture(outsideCancellation, in: otherDocument)
            && input.admitPreviewGesture(outsideCancellation, in: doc) == .native,
            "Outside cancellation clears live ownership while retaining only the original preview's terminal decision")
        input.cancel(); otherDocument.removeFromSuperview()
        let outsideBegin = WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.1)
        func outsideDiagnostic(_ stage: String, handled: Bool? = nil) {
            func surface(_ view: NSView) -> [String: Any] {
                let point = view.convert(outsideBegin.locationInWindow, from: nil)
                return ["frame": NSStringFromRect(view.frame), "bounds": NSStringFromRect(view.bounds),
                    "visibleRect": NSStringFromRect(view.visibleRect), "localPoint": NSStringFromPoint(point),
                    "containsPoint": view.visibleRect.contains(point), "hidden": view.isHiddenOrHasHiddenAncestor,
                    "sameWindow": view.window === window]
            }
            var payload: [String: Any] = ["stage": stage, "activation": activationDiagnostic(window),
                "eventWindowMatches": outsideBegin.window === window, "eventWindowNumber": outsideBegin.windowNumber,
                "point": NSStringFromPoint(outsideBegin.locationInWindow), "owner": String(describing: input.owner),
                "blocked": input.blocked, "stateBlocked": state.isWorkspaceInputBlocked,
                "attachedSheet": window.attachedSheet != nil, "modalWindow": NSApp.modalWindow != nil,
                "markedText": (window.firstResponder as? NSTextView)?.hasMarkedText() ?? false,
                "responderType": window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil",
                "route": String(describing: state.route), "workspaceInteracting": state.workspaceZoom.isInteracting,
                "workspaceFactor": Double(state.workspaceZoom.factor),
                "hasInteractionGate": state.workspaceZoom.onInteractionBegan != nil,
                "host": surface(host), "region": surface(region), "document": surface(doc)]
            if let handled { payload["handled"] = handled }
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) { fputs("OUTSIDE_GESTURE \(text)\n", stderr) }
        }
        // Observe the original single dispatch without yielding, reacquiring
        // focus, clearing ownership, or retrying the failed gesture.
        outsideDiagnostic("before")
        let outsideHandled = input.handle(outsideBegin)
        outsideDiagnostic("after", handled: outsideHandled)
        try expect(outsideHandled && input.owner == .zoom, "A gesture outside the document starts its workspace owner")
        let entersDocument = WorkspaceTestEvent(.magnify, window: window, point: CGPoint(x: 50, y: 50),
            phase: .changed, magnification: 0.1)
        try expect(input.admitPreviewGesture(entersDocument) == .consumed && input.owner == .zoom,
            "An early monitor cannot steal a workspace gesture after the pointer enters a document")
        try expect(input.handle(entersDocument), "The panel shares the monitor's consumed workspace decision")
        input.flush()
        try expect(abs(state.workspaceZoom.factor - 1.2) < 0.001,
            "The native changed event updates workspace zoom once across both dispatch stages")
        input.cancel(); _ = input.perform(.resetZoom, target: .workspace)
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, y: 12))
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.scrollWheel, window: window,
            point: CGPoint(x: 50, y: 50), phase: .changed, flags: .command, y: 12)) == .consumed
            && input.owner == .scrolling && state.workspaceZoom.factor == 1,
            "A latched native scroll cannot become preview or workspace zoom when modifiers change")
        input.cancel()
        state.navigationValidationBlocked = true
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.magnify, window: window,
            point: CGPoint(x: 50, y: 50), phase: .began, magnification: 0.2)) == .consumed && input.owner == nil,
            "An early preview interceptor honors the same application input blocker")
        state.navigationValidationBlocked = false
        try expect(input.admitPreviewGesture(WorkspaceTestEvent(.scrollWheel, window: window,
            point: CGPoint(x: 50, y: 50), flags: [.control, .command], y: 12)) == .native && input.owner == nil,
            "Control/system accessibility remains on the native path before preview admission")
        let discrete = WorkspaceTestEvent(.scrollWheel, window: window, point: CGPoint(x: 50, y: 50), flags: .command, y: 12)
        try expect(input.admitPreviewGesture(discrete) == .preview && input.owner == nil,
            "A phase-less document wheel is one pulse and cannot reserve later workspace gestures")
        try expect(input.admitPreviewGesture(discrete) == .consumed,
            "A duplicate phase-less event cannot zoom the document twice")
        input.cancel()

        @MainActor func expectSurfaceOwner(at point: CGPoint, document: Bool, _ message: String) throws {
            let initialFactor = state.workspaceZoom.factor
            let handled = input.handle(WorkspaceTestEvent(.magnify, window: window,
                point: point, phase: .began, magnification: 0.05))
            try expect(document ? (!handled && input.owner == .child && !state.workspaceZoom.isInteracting)
                                : (handled && input.owner == .zoom && state.workspaceZoom.isInteracting), message)
            _ = input.handle(WorkspaceTestEvent(.magnify, window: window, point: point, phase: .ended))
            try expect(input.owner == nil && !state.workspaceZoom.isInteracting
                && (document ? state.workspaceZoom.factor == initialFactor : state.workspaceZoom.factor > initialFactor),
                "\(message): native terminal phase releases only that owner")
            if !document { _ = input.perform(.resetZoom, target: .workspace) }
        }
        // Actual NSViews expose the expansive visibleRect that caused check 59;
        // do not substitute a mocked document or infer its bounds from that rect.
        let insideEdges = [CGPoint(x: 0.25, y: 45), CGPoint(x: 109.75, y: 45),
                           CGPoint(x: 55, y: 0.25), CGPoint(x: 55, y: 89.75)]
        let outsideEdges = [CGPoint(x: -0.25, y: 45), CGPoint(x: 110.25, y: 45),
                            CGPoint(x: 55, y: -0.25), CGPoint(x: 55, y: 90.25)]
        for (index, local) in insideEdges.enumerated() {
            try expectSurfaceOwner(at: doc.convert(local, to: nil), document: true,
                "A pinch just inside document edge \(index) remains native document input")
        }
        for (index, local) in outsideEdges.enumerated() {
            try expectSurfaceOwner(at: doc.convert(local, to: nil), document: false,
                "A pinch just outside document edge \(index) belongs to the workspace")
        }
        doc.removeFromSuperview()

        let regionFrame = region.frame
        region.frame = NSRect(x: 40, y: 40, width: 120, height: 100)
        let outsideRegion = region.convert(CGPoint(x: 128, y: 50), to: nil)
        try expect(host.bounds.contains(host.convert(outsideRegion, from: nil))
            && !input.handle(WorkspaceTestEvent(.magnify, window: window, point: outsideRegion,
                phase: .began, magnification: 0.05)) && input.owner == nil,
            "The workspace region cannot claim a point beyond its own bounds within the host")
        input.cancel()
        try expectSurfaceOwner(at: region.convert(CGPoint(x: 60, y: 50), to: nil), document: false,
            "A point inside the bounded workspace region still starts workspace zoom")
        region.frame = regionFrame

        let ancestor = NSView(frame: NSRect(x: 200, y: 60, width: 60, height: 60))
        ancestor.clipsToBounds = false
        let nested = InputDocument(frame: NSRect(x: 45, y: 10, width: 80, height: 40))
        ancestor.addSubview(nested); host.addSubview(ancestor)
        let extendedChildPoint = nested.convert(CGPoint(x: 60, y: 20), to: nil)
        try expect(!ancestor.bounds.contains(ancestor.convert(extendedChildPoint, from: nil))
            && nested.visibleRect.intersection(nested.bounds).contains(nested.convert(extendedChildPoint, from: nil)),
            "The nested document really extends visibly beyond a non-clipping ancestor")
        try expectSurfaceOwner(at: nested.convert(CGPoint(x: 10, y: 20), to: nil), document: true,
            "A nested document owns its visible content within the ancestor")
        try expectSurfaceOwner(at: extendedChildPoint, document: true,
            "Traversal retains a visible nested document beyond a non-clipping ancestor's bounds")
        try expectSurfaceOwner(at: nested.convert(CGPoint(x: 80.25, y: 20), to: nil), document: false,
            "The nested document cannot claim workspace past its own right edge")
        ancestor.removeFromSuperview()

        let clip = NSClipView(frame: NSRect(x: 200, y: 180, width: 100, height: 80))
        clip.clipsToBounds = true
        let clippedDocument = InputDocument(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        clip.documentView = clippedDocument; host.addSubview(clip)
        clip.scroll(to: CGPoint(x: 40, y: 30))
        let visibleClipPoint = clip.convert(CGPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        let clippedPoint = clip.convert(CGPoint(x: clip.bounds.maxX + 20, y: clip.bounds.midY), to: nil)
        try expect(clippedDocument.bounds.contains(clippedDocument.convert(clippedPoint, from: nil))
            && !clippedDocument.visibleRect.intersection(clippedDocument.bounds)
                .contains(clippedDocument.convert(clippedPoint, from: nil)),
            "The native clip hides part of a document that still lies inside its authored bounds")
        try expectSurfaceOwner(at: visibleClipPoint, document: true,
            "The document retains its visible native clipped area")
        try expectSurfaceOwner(at: clippedPoint, document: false,
            "Clipped document content cannot steal a workspace pinch")
        clip.isHidden = true
        try expectSurfaceOwner(at: visibleClipPoint, document: false,
            "A hidden ancestor cannot reserve document gesture ownership")
        clip.removeFromSuperview()

        let scroll = NSScrollView(frame: NSRect(x: 10, y: 10, width: 110, height: 90))
        scroll.hasHorizontalScroller = true; scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 70))
        host.addSubview(scroll)
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, point: CGPoint(x: 50, y: 50), phase: .began, x: 12))
                   && input.owner == .child, "Horizontal scroller retains swipe even at its edge")
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .ended))
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, point: CGPoint(x: 50, y: 50), phase: .mayBegin))
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.1)),
                   "A zero scroll preface over week columns does not reserve a later pinch")
        input.flush(); input.finish()
        try expect(abs(state.workspaceZoom.factor - 1.1) < 0.001, "Pinch over a horizontal scroller changes workspace content")
        _ = input.perform(.resetZoom)
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, point: CGPoint(x: 50, y: 50), flags: .command, y: 10)),
                   "Command wheel over a horizontal scroller belongs to workspace zoom")
        input.flush(); input.finish(); _ = input.perform(.resetZoom)
        scroll.removeFromSuperview()
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, y: 12, precise: false)), "Ordinary wheel is never page navigation")
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, y: 12))
                   && input.owner == .scrolling, "Vertical intent keeps scrolling ownership")
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .changed, x: 50)), "Horizontal drift cannot reclassify existing vertical scroll")
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .ended))
        input.cancel()

        let noOpWrites = state.workspaceZoom.persistenceCount
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began))
            && !state.workspaceZoom.isInteracting, "A zero pinch began does not start a layout interaction")
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .ended))
            && input.owner == nil && !state.workspaceZoom.isInteracting
            && state.workspaceZoom.persistenceCount == noOpWrites,
            "A stationary pinch ends without changing layout or persisting a preference")
        let pulseWrites = state.workspaceZoom.persistenceCount
        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window, magnification: 0.1))
            && abs(state.workspaceZoom.factor - 1.1) < 0.000_001
            && !state.workspaceZoom.isInteracting && input.owner == nil
            && state.workspaceZoom.persistenceCount == pulseWrites + 1,
            "A phase-less magnification pulse applies and finishes without leaving a gesture owner")
        state.workspaceZoom.setFactor(1.25)
        let reversalWrites = state.workspaceZoom.persistenceCount
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.1))
        input.flush()
        try expect(abs(state.workspaceZoom.factor - 1.375) < 0.000_001,
            "Pinch sensitivity follows the scale at gesture start")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .changed, magnification: -0.1))
        input.flush()
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .ended))
        try expect(abs(state.workspaceZoom.factor - 1.25) < 0.000_001
            && state.workspaceZoom.persistenceCount == reversalWrites + 1,
            "Equal opposite native pinch movements return exactly to the starting scale and finish once")
        let terminalWrites = state.workspaceZoom.persistenceCount
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.1))
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .changed, magnification: 0.05))
        let finalPinch = WorkspaceTestEvent(.magnify, window: window, phase: .ended, magnification: 0.05)
        try expect(input.handle(finalPinch) && input.handle(finalPinch)
            && abs(state.workspaceZoom.factor - 1.5) < 0.000_001
            && !state.workspaceZoom.isInteracting && input.owner == nil
            && state.workspaceZoom.persistenceCount == terminalWrites + 1,
            "A nonzero terminal pinch delta joins pending movement exactly once before finishing")
        state.workspaceZoom.setFactor(1.9)
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.2))
        input.flush()
        try expect(state.workspaceZoom.factor == 2, "A large positive pinch clamps at the upper scale")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .changed, magnification: -0.05))
        input.flush()
        try expect(abs(state.workspaceZoom.factor - 1.905) < 0.000_001,
            "Reversing at the upper bound responds immediately without invisible accumulated overshoot")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .ended))
        state.workspaceZoom.setFactor(0.8)
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: -0.2))
        input.flush()
        try expect(state.workspaceZoom.factor == 0.75, "A large negative pinch clamps at the lower scale")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .changed, magnification: 0.05))
        input.flush()
        try expect(abs(state.workspaceZoom.factor - 0.79) < 0.000_001,
            "Reversing at the lower bound responds immediately")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .ended))
        _ = input.perform(.resetZoom)

        try expect(input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.2)), "Workspace begins pinch")
        input.flush()
        try expect(abs(state.workspaceZoom.factor - 1.2) < 0.001 && state.workspaceZoom.isInteracting, "Pinch scales once after coalescing")
        let zoomIndex = state.navigationHistory.index
        try expect(input.handle(WorkspaceTestEvent(.swipe, window: window, x: 1)) && input.owner == .zoom
            && state.workspaceZoom.isInteracting, "Secondary swipe cannot clear the active pinch owner or leave zoom stuck")
        try expect(!input.perform(.back), "Navigation is rejected during zoom")
        state.openLibrary()
        try expect(state.navigationHistory.index == zoomIndex && state.route == .reminders, "Mouse navigation uses same zoom blocker")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .cancelled, magnification: -0.8))
        try expect(abs(state.workspaceZoom.factor - 1.2) < 0.001 && !state.workspaceZoom.isInteracting && input.owner == nil,
                   "Cancelled pinch retains last visible factor, ends flags, ignores terminal delta")
        let writes = state.workspaceZoom.persistenceCount
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .ended)), "Stray terminal event does not begin gesture")
        try expect(state.workspaceZoom.persistenceCount == writes, "Empty end writes no preference")
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, flags: [.control, .command], y: 20)), "Control-scroll stays system input")
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, flags: .command, y: 20)), "Command wheel starts workspace zoom")
        input.flush(); let wheelFactor = state.workspaceZoom.factor
        await settle(260)
        try expect(!state.workspaceZoom.isInteracting && input.owner == nil && wheelFactor > 1.2, "Wheel finishes after 200 ms inactivity")
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, momentum: .changed, flags: .command, y: 50))
                   && state.workspaceZoom.factor == wheelFactor, "Zoom momentum is consumed without zooming or falling through into panning")
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, momentum: .ended))
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, y: 5, precise: false)),
                   "A later independent plain wheel returns to native scrolling")
        try expect(input.perform(.resetZoom) && state.workspaceZoom.factor == 1, "Explicit workspace reset uses same controller")

        input.swipePreference = { false }
        let recognizedBack = WorkspaceTestEvent(.swipe, window: window, phase: .ended, x: -1)
        try expect(input.handle(recognizedBack) && state.route == .library,
                   "Recognized right swipe (-1) goes Back even when scroll tracking preference is off")
        let recognizedIndex = state.navigationHistory.index
        try expect(input.handle(recognizedBack) && state.navigationHistory.index == recognizedIndex,
                   "Duplicate recognized Back cannot consume another history entry")
        let recognizedForward = WorkspaceTestEvent(.swipe, window: window, x: 1)
        try expect(input.handle(recognizedForward) && state.route == .reminders,
                   "Recognized left swipe (+1) goes Forward with scroll tracking preference off")
        try expect(input.handle(recognizedForward) && state.navigationHistory.index == recognizedIndex + 1,
                   "Duplicate recognized Forward cannot navigate twice")
        state.workspaceZoom.trackpadNavigationEnabled = false
        try expect(!input.handle(WorkspaceTestEvent(.swipe, window: window, x: -1))
            && input.owner == nil && state.navigationHistory.index == recognizedIndex + 1,
                   "Explicit app navigation preference still disables recognized swipes")
        state.workspaceZoom.trackpadNavigationEnabled = true
        input.swipePreference = { true }

        typealias Callback = (CGFloat, NSEvent.Phase, Bool, UnsafeMutablePointer<ObjCBool>) -> Void
        var tracked: Callback?
        var calls = 0
        input.trackSwipe = { _, _, _, callback in calls += 1; tracked = callback }
        state.workspaceZoom.trackpadNavigationEnabled = false
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15)) && calls == 0,
                   "App preference disables native swipe tracking")
        input.cancel(); state.workspaceZoom.trackpadNavigationEnabled = true; input.swipePreference = { false }
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15)) && calls == 0,
                   "User macOS preference remains authoritative")
        input.cancel(); input.swipePreference = { true }
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .mayBegin, x: 15)) && calls == 0,
                   "mayBegin is not passed to recognizer requiring began/changed")
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15)) && calls == 1,
                   "Dominant horizontal began starts native recognizer")
        let activeFluidIndex = state.navigationHistory.index
        try expect(input.handle(WorkspaceTestEvent(.swipe, window: window, phase: .began, x: -1))
            && input.owner == .swipe && calls == 1 && state.navigationHistory.index == activeFluidIndex,
                   "Recognized began duplicate cannot reset or independently commit the fluid swipe owner")
        var stop = ObjCBool(false)
        tracked?(1, .cancelled, true, &stop)
        try expect(state.route == .reminders && input.owner == nil, "Cancelled native recognizer leaves route unchanged")
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15)), "Next gesture can start after cancellation")
        tracked?(1, .ended, true, &stop)
        let committed = state.navigationHistory.index
        try expect(state.route == .library, "Completed native recognizer commits Back")
        tracked?(1, .ended, true, &stop)
        try expect(state.navigationHistory.index == committed, "Repeated completion callback cannot commit twice")
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: -15))
        let stale = tracked
        input.cancel(); stale?(-1, .ended, true, &stop)
        try expect(state.navigationHistory.index == committed, "Cancelled gesture generation rejects delayed callback")
        state.forward()
        state.showSettings()
        try expect(!input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.5)), "Settings does not inherit workspace zoom")
        try expect(input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15)), "Settings still allows native Back gesture")
        tracked?(1, .ended, true, &stop)
        try expect(state.route == .reminders, "Settings swipe restores previous route")
        _ = input.handle(WorkspaceTestEvent(.scrollWheel, window: window, phase: .began, x: 15))
        let interrupted = tracked
        let interruptionIndex = state.navigationHistory.index
        state.navigationValidationBlocked = true
        stop = false
        interrupted?(0.5, .changed, false, &stop)
        try expect(stop.boolValue && input.owner == nil && state.navigationHistory.index == interruptionIndex,
                   "A newly blocked swipe releases its owner when AppKit tracking is stopped")
        try expect(!input.key(key("[", window: window)), "Editor validation gate blocks commands")
        state.navigationValidationBlocked = false
        try expect(!input.handle(WorkspaceTestEvent(.scrollWheel, window: window, y: 5, precise: false)),
                   "Plain wheel works after an aborted swipe instead of remaining swallowed")
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.05))
        interrupted?(1, .ended, true, &stop)
        try expect(input.owner == .zoom && state.workspaceZoom.isInteracting && state.navigationHistory.index == interruptionIndex,
                   "A stale aborted callback cannot clear a newer pinch or navigate")
        input.cancel()
        state.isDailyDropTargeted = true
        try expect(!input.perform(.back), "Active drop blocks navigation")
        state.isDailyDropTargeted = false
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 150, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet, completionHandler: { _ in })
        await settle()
        try expect(input.blocked && !input.perform(.back), "Attached sheet blocks window commands")
        window.endSheet(sheet); sheet.orderOut(nil); sheet.close(); window.makeKeyAndOrderFront(nil)
        await settle()
        _ = input.handle(WorkspaceTestEvent(.magnify, window: window, phase: .began, magnification: 0.1))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try expect(!state.workspaceZoom.isInteracting && input.owner == nil, "Focus loss resolves active interaction")
        input.cancel()
        try await checkProjectManagementInput(state: state, input: input, window: window, host: host)
        try await checkZoomAvailability(state: state, input: input, window: window, host: host)
        print("PASS: \(checks) native workspace command, owner, cancellation, child precedence, IME, modal and dedup checks; synthetic device coverage only")
    }
}
