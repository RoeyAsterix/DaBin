import AppKit
import Foundation

/// Private pasteboards and destination callbacks exercise the real import path
/// without touching the user's clipboard, synthesizing a cursor, or opening files.
@MainActor private final class DailyDropFixture: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation = NSPoint(x: 100, y: 150)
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

@MainActor private final class DailyNotificationClient: ReminderNotificationClient {
    var permissionRequests = 0
    var additions = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { permissionRequests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { additions += 1 }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Records responder fallback without consulting NSPasteboard.general.
@MainActor private final class DailyEditorProbe: NSTextView {
    var keyEvents = 0
    var equivalents = 0
    var pastes = 0
    override func keyDown(with event: NSEvent) { keyEvents += 1 }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { equivalents += 1; return false }
    override func paste(_ sender: Any?) { pastes += 1 }
}

/// Focus eligibility is injected without activating another application window.
@MainActor private final class NavigationFocusFixtureWindow: NSWindow {
    var rejectFocus = false
    override var isKeyWindow: Bool { true }
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        !rejectFocus && super.makeFirstResponder(responder)
    }
}

@main @MainActor private final class DailyCaptureTests: NSObject, NSApplicationDelegate {
    @MainActor private static var checks = 0
    private var result: Int32 = 1
    @MainActor private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "DaBinDailyCaptureTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(condition(), message)
    }
    @MainActor private static func board(_ items: [NSPasteboardItem]) throws -> NSPasteboard {
        let result = NSPasteboard(name: .init("DaBin.DailyCaptureTests.\(UUID().uuidString)"))
        result.clearContents()
        if !items.isEmpty { try expect(result.writeObjects(items), "Private Daily fixture writes") }
        return result
    }
    @MainActor private static func item(_ text: String, type: NSPasteboard.PasteboardType = .string) -> NSPasteboardItem {
        let result = NSPasteboardItem(); result.setString(text, forType: type); return result
    }
    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw NSError(domain: "DaBinDailyCaptureTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: message]) }
        return value
    }
    @MainActor private static func shortcut(_ flags: NSEvent.ModifierFlags, time: TimeInterval,
        window: NSWindow, repeatKey: Bool = false, characters: String = "v",
        ignoringModifiers: String = "v", type: NSEvent.EventType = .keyDown) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: time,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: ignoringModifiers, isARepeat: repeatKey, keyCode: 9)!
    }

    @MainActor private static func verifyFocusRestoration(_ state: AppState) async throws {
        let host = DailyCaptureHostingView(state: state)
        let window = NavigationFocusFixtureWindow(contentRect: NSRect(x: -4000, y: -4000, width: 380, height: 500),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        let first = NSTextView(frame: NSRect(x: 0, y: 0, width: 140, height: 40))
        let second = NSTextView(frame: NSRect(x: 0, y: 50, width: 140, height: 40))
        first.identifier = .init("focus-first"); first.string = "Original editor"
        second.identifier = .init("focus-second"); second.string = "Returning editor"
        host.addSubview(first); host.addSubview(second)
        try expect(window.makeFirstResponder(first), "Focus fixture accepts its first editor")
        first.setSelectedRange(NSRange(location: 1, length: 0))
        let restoreSecond = NativeNavigationFocus(identifier: "focus-second", location: 2, length: 3).encoded
        state.onRestoreNavigationFocus?(restoreSecond)
        state.navigate(to: .settings)
        try await Task.sleep(for: .milliseconds(30))
        try expect(window.firstResponder === first && first.selectedRange() == NSRange(location: 1, length: 0),
                   "A newer deliberate navigation cancels queued focus and selection restoration")
        state.onRestoreNavigationFocus?(restoreSecond)
        try await Task.sleep(for: .milliseconds(30))
        try expect(window.firstResponder === second && second.selectedRange() == NSRange(location: 2, length: 3),
                   "Current navigation restores the identified editor and its insertion range")
        window.rejectFocus = true
        state.onRestoreNavigationFocus?(NativeNavigationFocus(identifier: "focus-first", location: 5, length: 0).encoded)
        try await Task.sleep(for: .milliseconds(30))
        try expect(window.firstResponder === second && second.selectedRange() == NSRange(location: 2, length: 3),
                   "A rejected focus transfer cannot change the current editor's selection")
        window.rejectFocus = false
        state.onRestoreNavigationFocus?(NativeNavigationFocus(identifier: "focus-first", location: 5, length: 0).encoded)
        state.onRestoreNavigationFocus?(nil)
        try await Task.sleep(for: .milliseconds(30))
        try expect(window.firstResponder === second, "A newer empty focus destination cancels the previous request")
        state.navigate(to: .daily)
    }

    @MainActor private static func verifyProductionEditorRestoration(root: URL) async throws {
        let suite = "DaBinProductionEditorQA.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Editor QA never reads the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: DailyNotificationClient()), autoCapture: auto)
        let host = DailyCaptureHostingView(state: state, theme: ThemeSettings(defaults: defaults))
        let window = DailyCapturePanel(contentRect: NSRect(x: 120, y: 120, width: 680, height: 950),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer {
            window.orderOut(nil); window.contentView = nil; window.close()
            auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            store.cancelArchiveRepair(); defaults.removePersistentDomain(forName: suite)
        }
        func nativeControls(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(nativeControls) }
        // Locate the actual mounted input independently of the production
        // region resolver; fixture text is unique and never from a user store.
        func input(_ text: String) -> NSView? {
            nativeControls(host).first {
                if let editor = $0 as? NSTextView { return editor.isEditable && !editor.isFieldEditor && editor.string == text }
                if let field = $0 as? NSTextField { return field.isEditable && field.stringValue == text }
                return false
            }
        }
        func settle() async throws {
            for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(25)) }
        }
        func checkRoundTrip(text: String, target: NavigationEditorTarget) async throws {
            try await settle()
            func responderDiagnostic() -> String {
                let responder = window.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nil"
                let editor = window.firstResponder as? NSTextView
                let field = editor?.delegate as? NSTextField
                let range = editor.map { NSStringFromRange($0.selectedRange()) } ?? "nil"
                let activeRegions = NavigationEditorRegionView.regions(in: host).filter { $0.target == target }.map {
                    "active=\($0.isActive), hidden=\($0.isHiddenOrHasHiddenAncestor), bounds=\($0.bounds), mounted=\($0.editor(in: host) != nil)"
                }
                return "active=\(NSApp.isActive), windowKey=\(window.isKeyWindow), appKeyWindow=\(NSApp.keyWindow?.windowNumber ?? -1), fixture=\(window.windowNumber)"
                    + "; responder=\(responder), field=\(field?.identifier?.rawValue ?? "nil"), range=\(range)"
                    + "; route=\(state.route), transition=\(state.navigationTransitionRevision), restoration=\(state.navigationRestorationRevision), regions=\(activeRegions)"
            }
            var phase = "initial focus"
            var focusEvents: [String] = []
            let started = ProcessInfo.processInfo.systemUptime
            let observedNames = [NSControl.textDidBeginEditingNotification, NSControl.textDidEndEditingNotification,
                                 NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                 NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification]
            let observers = observedNames.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                    MainActor.assumeIsolated {
                        let ownControl = (notification.object as? NSView)?.window === window
                        let ownWindow = notification.object as? NSWindow === window
                        let ownApplication = notification.object as? NSApplication === NSApp
                        guard ownControl || ownWindow || ownApplication else { return }
                        let source = notification.object.map { "\(Swift.type(of: $0))" } ?? "nil"
                        let elapsed = ProcessInfo.processInfo.systemUptime - started
                        focusEvents.append("\(String(format: "%.4f", elapsed))s \(phase) \(notification.name.rawValue) source=\(source): \(responderDiagnostic())")
                    }
                }
            }
            defer { observers.forEach(NotificationCenter.default.removeObserver) }
            let control = try unwrap(input(text), "Production \(target) editor is mounted")
            try expect(window.makeFirstResponder(control), "Production \(target) accepts native focus")
            let editor = try unwrap(window.firstResponder as? NSTextView, "Production editor owns the native insertion point")
            editor.setSelectedRange(NSRange(location: 4, length: 3))
            let encoded = try unwrap(state.onCaptureNavigationFocus?(), "Production \(target) captures a stable focus identity")
            try expect(NativeNavigationFocus.decode(encoded).identifier == target.rawValue,
                       "Production editor binds its explicit identity without matching labels or field order")
            try expect(NativeNavigationFocus.decode(encoded).selection(clampedTo: text.utf16.count) == NSRange(location: 4, length: 3),
                       "Production \(target.rawValue) captures its actual selected range before navigation: \(encoded)")
            let beforeNavigation = responderDiagnostic()
            phase = "Settings"
            state.showSettings()
            try await settle()
            let inSettings = responderDiagnostic()
            phase = "Back"
            state.back()
            let immediateBack = responderDiagnostic()
            try await settle()
            let afterBack = responderDiagnostic()
            let diagnostics = "target=\(target.rawValue); before={\(beforeNavigation)}; Settings={\(inSettings)}; immediate Back={\(immediateBack)}; settled Back={\(afterBack)}; events=\(focusEvents)"
            let restored = try unwrap(input(text), "Returning production editor retains its exact draft text")
            let current = window.firstResponder as? NSTextView
            try expect(current != nil && (current === restored || (restored as? NSTextField)?.currentEditor() === current),
                       "Back restores the same production editor role after the page remounts; \(diagnostics)")
            try expect(current?.selectedRange() == NSRange(location: 4, length: 3),
                       "Back restores \(target.rawValue) selection 4:3; actual \(String(describing: current?.selectedRange())), captured \(encoded), restored history \(state.navigationHistory.current?.focusTarget ?? "nil"); \(diagnostics)")
        }
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        try await wait("Production editor fixture has native key-window focus") { window.isKeyWindow }
        state.openNewTask(); state.newTaskDraft.text = "Fictional task composer keeps its selection"
        try await checkRoundTrip(text: state.newTaskDraft.text, target: .newTask)
        state.openNewNote(); state.newNoteText = "Fictional note composer keeps its selection"
        try await checkRoundTrip(text: state.newNoteText, target: .newNote)
        let task = try store.createTask(text: "Fictional editable task title retains its selection")
        state.openCapture(task.id)
        try await checkRoundTrip(text: task.title, target: .detailTitle)
        let draft = try unwrap(state.selectedDraft, "Production task owns a draft")
        // Detail panes stay mounted across section changes. Select Comments
        // before focusing its native editor so this fixture exercises a visible
        // production destination rather than an inactive mounted text view.
        state.openCapture(task.id, focus: "comment")
        try await settle()
        try expect(NavigationEditorRegionView.regions(in: host).contains {
            $0.target == .commentComposer && $0.isActive
        }, "Production Comments destination exposes its active composer region")
        draft.commentComposer = "Fictional unfinished reply retains its selection"
        try await checkRoundTrip(text: draft.commentComposer, target: .commentComposer)
        try expect(state.selectedDraft === draft && task.comment.isEmpty && draft.commentComposer.hasPrefix("Fictional unfinished"),
                   "Focus restoration retains the live draft without posting or saving its text")
    }

    @MainActor private static func verifyTodayCaptures(root: URL) async throws {
        let suite = "DaBinTodayDropQA.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root)
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Promises"))
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: DailyNotificationClient()), manualInput: input)
        // Match production: board lifecycle feedback and passive robot feedback
        // belong to separate services, so each batch is reported only once.
        let robotInput = InputService(store: store, stagingRoot: root.appendingPathComponent("RobotPromises"))
        let controller = CornerController(state: state, input: robotInput, placementDefaults: nil, animateRobotTransitions: false)
        controller.startWindowObservation()
        defer {
            controller.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            defaults.removePersistentDomain(forName: suite)
        }
        state.showReminders(); state.todayPlanningScope = "later"
        state.libraryProject = "Other project"; state.filter = .files
        let browsedDay = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        state.selectedDay = browsedDay
        controller.openDaily()
        let host = try unwrap(controller.board.captureHostingView, "Today uses the native capture host")
        try expect(controller.board.makeFirstResponder(host), "Today background accepts native focus")
        try expect(host.canPasteCapture, "Today enables background Paste without an active editor")
        let textBoard = try board([item("Fictional Today drop")])
        defer { textBoard.releaseGlobally() }
        let drag = DailyDropFixture(textBoard); drag.draggingDestinationWindow = controller.board
        try expect(host.draggingEntered(drag) == .copy && state.isDailyDropTargeted,
            "Today exposes the native drop target")
        try expect(host.prepareForDragOperation(drag) && host.performDragOperation(drag), "Today accepts a direct native text drop")
        host.concludeDragOperation(drag)
        try await wait("Today text drop persists") { store.captures.count == 1 && !input.isBusy }
        try expect(state.route == .reminders && state.selectedDay == browsedDay && state.filter == .files
            && state.todayPlanningScope == "later" && !state.isDailyDropTargeted,
            "A successful Today drop retains Today, task scope and browsed history")
        try expect(state.currentTodayCaptures.map(\.id) == store.captures.map(\.id),
            "The current receipt feed includes text despite the task page's file filter")
        try expect(store.captures.allSatisfy { $0.projectName == "Other project" },
            "Tasks background intake uses the project shown in the shared header")
        let source = root.appendingPathComponent("Older original.txt")
        let bytes = Data("Fictional old original received today".utf8)
        try bytes.write(to: source)
        try FileManager.default.setAttributes([.modificationDate: browsedDay], ofItemAtPath: source.path)
        let fileBoard = try board([item(source.absoluteString, type: .fileURL)])
        defer { fileBoard.releaseGlobally() }
        let fileDrag = DailyDropFixture(fileBoard); fileDrag.draggingDestinationWindow = controller.board
        try expect(host.performDragOperation(fileDrag), "Today accepts a file drop with an older modification date")
        try await wait("Today file drop persists") { store.captures.count == 2 && !input.isBusy }
        let file = try unwrap(store.captures.first { $0.originalFilename == source.lastPathComponent }, "Today file receipt exists")
        try expect(file.captureDay == state.currentDayKey && state.currentTodayCaptures.contains { $0.id == file.id }
            && state.route == .reminders, "Today includes the file by receipt date and retains its route")
        let managed = try unwrap(store.managedURL(for: file), "Today file has an archived original")
        try expect(try Data(contentsOf: source) == bytes && Data(contentsOf: managed) == bytes,
            "Today file drop preserves both source and managed bytes")
        let pasteBoard = try board([item("Fictional Today paste")])
        defer { pasteBoard.releaseGlobally() }
        state.pasteClipboard(from: pasteBoard)
        try await wait("Today private Paste persists") { store.captures.count == 3 && !input.isBusy }
        try expect(state.route == .reminders && state.currentTodayCaptures.count == 3 && state.selectedDay == browsedDay,
            "Today Paste stays on the complete current receipt feed")
        try expect(host.performDragOperation(drag), "A slow Today capture starts before a new draft")
        state.openNewNote(); state.newNoteText = "Keep the later draft open"
        try await wait("Today capture finishes after navigation") { store.captures.count == 4 && !input.isBusy }
        try expect(state.route == .newNote && state.newNoteText == "Keep the later draft open",
            "A completing Today capture cannot pull the user out of a later draft")
        state.cancelNewNote(); state.showReminders()
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 140, height: 40))
        editor.isEditable = true; editor.string = "An editor keeps its text"
        host.addSubview(editor)
        try expect(controller.board.makeFirstResponder(editor), "Today editor receives native focus")
        try expect(!host.canPasteCapture && host.draggingEntered(drag).isEmpty && !host.performDragOperation(drag),
            "Today background capture yields Paste and drops to an active native editor")
        try expect(store.captures.count == 4 && editor.string == "An editor keeps its text",
            "Editor refusal preserves content and creates no additional receipt")
        editor.removeFromSuperview()
    }

    @MainActor private static func verifyBoardCaptureAdmission(root: URL) async throws {
        let suite = "DaBinBoardAdmission.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Promises"))
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: DailyNotificationClient()), manualInput: input)
        let task = try store.createTask(text: "Fictional existing attachment target")
        try state.workspace.createProject(name: "Admission fixture", colorHex: "556677")
        state.selectedCapture = task
        let host = DailyCaptureHostingView(state: state)
        let panel = DailyCapturePanel(contentRect: NSRect(x: -4000, y: -4000, width: 380, height: 500),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.contentView = host
        defer {
            panel.contentView = nil; panel.close()
            state.workspace.failureInjector = nil
            previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            store.cancelArchiveRepair(); defaults.removePersistentDomain(forName: suite)
        }
        let pasteboard = try board([item("Fictional native admission receipt")])
        defer { pasteboard.releaseGlobally() }
        let drag = DailyDropFixture(pasteboard); drag.draggingDestinationWindow = panel
        var callbacks = 0
        func receive(_ board: NSPasteboard) {
            callbacks += 1
            switch state.route {
            case .inbox, .library: state.pasteClipboard(from: board)
            case .detail: state.pasteAttachments(to: task, from: board)
            default: state.receiveBoardCapture(from: board) { _, _ in }
            }
        }
        host.onDrop = { receive($0) }
        host.onPaste = { receive(pasteboard) }
        let routes: [BoardRoute] = [.inbox, .daily, .reminders, .library, .detail]
        var eventTime: TimeInterval = 100
        func rejects(_ reason: String, routes: [BoardRoute]) throws {
            let beforeCallbacks = callbacks, beforeIDs = store.captures.map(\.id)
            for route in routes {
                state.route = route
                try expect(panel.makeFirstResponder(host), "\(reason): native background owns focus")
                try expect(!host.canPasteCapture, "\(reason): \(route) disables background Paste")
                try expect(host.draggingEntered(drag).isEmpty && host.draggingUpdated(drag).isEmpty,
                    "\(reason): \(route) advertises no native drop acceptance")
                try expect(!host.prepareForDragOperation(drag) && !host.performDragOperation(drag),
                    "\(reason): \(route) rejects the final drop callback")
                eventTime += 1
                try expect(!host.handlePasteShortcut(shortcut(.command, time: eventTime, window: panel)),
                    "\(reason): \(route) does not consume the capture shortcut")
                host.pasteCapture(nil)
            }
            try expect(callbacks == beforeCallbacks && store.captures.map(\.id) == beforeIDs,
                "\(reason): rejected drops and shortcuts neither dispatch nor save items")
        }
        state.setTutorialPresented(true)
        try rejects("Walkthrough", routes: routes)
        state.setTutorialPresented(false)
        state.route = .daily

        // The existing workspace publication hook executes inside the real
        // management transaction, with no test-only product state setter.
        var checkedArchiveAdmission = false
        state.workspace.failureInjector = {
            guard !checkedArchiveAdmission else { return }
            checkedArchiveAdmission = true
            try expect(state.isArchiveOperationRunning, "The production management operation owns archive admission")
            try rejects("Archive operation", routes: routes)
        }
        _ = try await state.manageProject(name: "Admission fixture", action: .archive)
        state.workspace.failureInjector = nil
        try expect(checkedArchiveAdmission && !state.isArchiveOperationRunning && callbacks == 0,
            "Real project archival rejects intake and releases its admission guard")

        // Starting a real input batch sets busy synchronously. Stay in this
        // actor turn while checking admission, before its queued save executes.
        state.route = .daily
        state.receiveBoardCapture(from: pasteboard) { _, _ in }
        try expect(input.isBusy && state.isImporting, "An accepted board batch owns the active-import guard")
        try rejects("Active import", routes: [.inbox, .library, .detail])
        for route in [BoardRoute.daily, .reminders] {
            state.route = route
            try expect(panel.makeFirstResponder(host), "Concurrent \(route) intake owns background focus")
            try expect(host.canPasteCapture && host.draggingEntered(drag) == .copy
                && host.prepareForDragOperation(drag) && host.performDragOperation(drag),
                "\(route) keeps accepting independent native batches")
            eventTime += 1
            try expect(host.handlePasteShortcut(shortcut(.command, time: eventTime, window: panel)),
                "\(route) keeps its independent native paste path")
        }
        try expect(callbacks == 4, "Only the two supported concurrent destinations dispatch drops and shortcuts")
        try await wait("Accepted native batches finish") { !state.isImporting }
        try expect(store.captures.count == 6
            && store.captures.filter { $0.originalText == "Fictional native admission receipt" }.count == 5,
            "Exactly the initial and four accepted batches save; all rejected inputs remain absent")
    }

    @MainActor private static func verifyProjectScopedBoardIntake(root: URL) async throws {
        let suite = "DaBinProjectBoardIntake.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        // Match production: passive robot intake and board intake are distinct
        // services. Board imports must participate in AppState's busy/remap path.
        let boardInput = InputService(store: store, stagingRoot: root.appendingPathComponent("BoardPromises"))
        let robotInput = InputService(store: store, stagingRoot: root.appendingPathComponent("RobotPromises"))
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: DailyNotificationClient()), manualInput: boardInput)
        let controller = CornerController(state: state, input: robotInput, placementDefaults: nil, animateRobotTransitions: false)
        controller.startWindowObservation()
        defer {
            controller.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            store.cancelArchiveRepair(); defaults.removePersistentDomain(forName: suite)
        }
        try state.workspace.createProject(name: "Luma", colorHex: "556677")
        try state.workspace.createProject(name: "Northstar", colorHex: "778899")
        controller.openDaily()
        let host = try unwrap(controller.board.captureHostingView, "Project intake has the production native host")
        func drop(_ pasteboard: NSPasteboard) throws {
            try expect(controller.board.makeFirstResponder(host), "Project intake keeps background responder ownership")
            let drag = DailyDropFixture(pasteboard); drag.draggingDestinationWindow = controller.board
            try expect(host.performDragOperation(drag), "The native host accepts a project-scoped board drop")
        }
        for route in [BoardRoute.inbox, .daily, .reminders] {
            state.route = route; state.filter = .all
            try expect(state.navigateProject("Luma"), "Choose the shared project before \(route) intake")
            let text = "Fictional named-project \(route) receipt"
            let pasteboard = try board([item(text)])
            defer { pasteboard.releaseGlobally() }
            let before = store.captures.count
            try drop(pasteboard)
            try expect(state.isImporting && boardInput.isBusy && !robotInput.isBusy,
                "\(route) intake uses the board lifecycle service without changing the passive robot")
            try await wait("Named-project \(route) drop finishes") { store.captures.count == before + 1 && !state.isImporting }
            let saved = try unwrap(store.captures.first { $0.originalText == text }, "The scoped receipt is durable")
            try expect(saved.projectName == "Luma" && state.projectReceiptCaptures(for: Date()).contains { $0.id == saved.id },
                "\(route) saves into the visible project instead of silently hiding an Unfiled receipt")
        }
        // The global capture command also uses pasteClipboard after opening Day;
        // direct Week callers should retain the same explicit working project.
        for route in [BoardRoute.daily, .weekly] {
            state.route = route
            let text = "Fictional direct \(route) paste"
            let pasteboard = try board([item(text)])
            defer { pasteboard.releaseGlobally() }
            state.pasteClipboard(from: pasteboard)
            try await wait("Direct project-scoped paste finishes") { !state.isImporting && store.captures.contains { $0.originalText == text } }
            try expect(store.captures.first { $0.originalText == text }?.projectName == "Luma",
                "Explicit \(route) paste freezes the visible workspace project")
        }

        let oldDay = Calendar.current.date(byAdding: .day, value: -5, to: Date())!
        state.openDaily(); state.selectedDay = oldDay; state.filter = .files
        let delayed = try board([item("Fictional accepted before project switch")])
        defer { delayed.releaseGlobally() }
        try drop(delayed)
        try expect(state.isImporting, "The accepted batch is pending before the next project selection")
        let revision = state.captureNavigationRevision
        try expect(state.navigateProject("Northstar") && state.captureNavigationRevision > revision,
            "A project change invalidates only the old completion's navigation ownership")
        try await wait("Accepted receipt finishes after project switch") { !state.isImporting }
        try expect(store.captures.first { $0.originalText == "Fictional accepted before project switch" }?.projectName == "Luma",
            "A newer project choice cannot retarget an already accepted capture")
        try expect(state.route == .daily && state.libraryProject == "Northstar" && state.selectedDay == oldDay && state.filter == .files,
            "An older completion cannot reset the new project's date, type filter or view")

        try expect(state.navigateProject(nil), "Choose All projects")
        let allRevision = state.captureNavigationRevision
        try expect(state.navigateProject(nil, unfiledOnly: true) && state.captureNavigationRevision > allRevision,
            "All projects to Unfiled is a navigation change even though both use a nil project name")
        for unfiledOnly in [false, true] {
            try expect(state.navigateProject(nil, unfiledOnly: unfiledOnly), "Choose nil-project intake scope")
            state.openInbox()
            let text = "Fictional nil-project paste \(unfiledOnly)"
            let pasteboard = try board([item(text)])
            defer { pasteboard.releaseGlobally() }
            state.pasteClipboard(from: pasteboard)
            try await wait("Nil-project paste finishes") { !state.isImporting && store.captures.contains { $0.originalText == text } }
            try expect(store.captures.first { $0.originalText == text }?.projectName == nil,
                "All projects and Unfiled keep explicit manual capture in Unfiled")
        }

        try expect(state.navigateProject("Northstar"), "A named board project remains selected for the robot drop check")
        let robotBoard = try board([item("Fictional passive robot drop")])
        defer { robotBoard.releaseGlobally() }
        controller.robot.onDrop?(robotBoard)
        try await wait("Passive robot drop finishes") { !robotInput.isBusy && store.captures.contains { $0.originalText == "Fictional passive robot drop" } }
        let robotCapture = store.captures.first { $0.originalText == "Fictional passive robot drop" }
        try expect(robotCapture?.projectName == "Northstar" && robotCapture?.isTask == false
            && robotCapture?.parentTaskID == nil && state.libraryProject == "Northstar",
            "An explicit robot drop creates a new caption in the project selected in the shared header")
    }

    static func main() {
        let application = NSApplication.shared
        let delegate = DailyCaptureTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("Daily capture QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: DailyCaptureTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func run() async throws {
        let application = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinDailyCaptureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("ArchiveFixture"))
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Promises"))
        let notifications = DailyNotificationClient()
        let previews = PreviewService(store: store)
        let reminders = ReminderService(store: store, client: notifications)
        let state = AppState(store: store, previews: previews, reminders: reminders)
        defer { previews.cancelNetwork() }
        try await verifyFocusRestoration(state)
        try await verifyProductionEditorRestoration(root: root.appendingPathComponent("ProductionEditors"))
        try await verifyTodayCaptures(root: root.appendingPathComponent("TodayInputs"))
        try await verifyProjectScopedBoardIntake(root: root.appendingPathComponent("ProjectBoardInputs"))
        try await verifyBoardCaptureAdmission(root: root.appendingPathComponent("BoardAdmission"))
        let hosting = DailyCaptureHostingView(state: state)
        hosting.sizingOptions = []
        let panel = DailyCapturePanel(contentRect: NSRect(x: 60, y: 60, width: 380, height: 500),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        defer { panel.orderOut(nil) }
        var dropCount = 0
        var dragStates: [Bool] = []
        var batches: [([Capture], [String])] = []
        hosting.onDrop = { dropCount += 1; input.receive($0) }
        hosting.onDragState = { dragStates.append($0) }
        input.onResult = { batches.append(($0, $1)) }
        try expect(hosting.registeredDraggedTypes.contains(.string) && hosting.registeredDraggedTypes.contains(.fileURL),
                   "Daily registers text and Finder file representations")
        try expect(hosting.registeredDraggedTypes.contains(.png) && hosting.registeredDraggedTypes.contains(.URL),
                   "Daily registers images and links")

        // Unlike the decorative robot, the board must preserve its controls.
        let button = NSButton(title: "Fixture control", target: nil, action: nil)
        button.frame = NSRect(x: 30, y: 30, width: 120, height: 30)
        hosting.addSubview(button, positioned: .above, relativeTo: nil)
        let hitPoint = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: hosting.superview)
        let hit = hosting.hitTest(hitPoint)
        try expect(hit === button || hit?.isDescendant(of: button) == true,
                   "Daily drop support preserves native control hit testing")
        try expect(hosting.hitTest(NSPoint(x: -1, y: -1)) == nil,
                   "Drop support does not create an invisible area outside the panel")
        button.removeFromSuperview()

        let text = "A fictional Daily note.\nKeep this second line."
        let textBoard = try board([item(text)]); defer { textBoard.releaseGlobally() }
        let textDrag = DailyDropFixture(textBoard); textDrag.draggingDestinationWindow = panel
        try expect(hosting.draggingEntered(textDrag) == .copy, "Daily accepts text as copy")
        try expect(dragStates.last == true, "Accepted Daily drag publishes targeting feedback")
        try expect(hosting.draggingUpdated(textDrag) == .copy, "Daily remains a destination while drag moves")
        try expect(dropCount == 0 && store.captures.isEmpty && !input.isBusy, "Hover never captures data")
        try expect(hosting.prepareForDragOperation(textDrag), "Daily text drop prepares")
        try expect(hosting.performDragOperation(textDrag), "Daily text drop dispatches")
        hosting.concludeDragOperation(textDrag)
        try expect(dragStates.last == false, "Successful Daily drop clears targeting feedback")
        try await wait("Daily text reaches local archive") { batches.count == 1 && !input.isBusy }
        let textCapture = try unwrap(batches[0].0.first, "Text capture exists")
        try expect(dropCount == 1 && batches[0].0.count == 1 && batches[0].1.isEmpty, "A Daily drop creates one successful capture")
        try expect(textCapture.kind == .text && textCapture.originalText == text, "Daily text preserves exact contents")
        try expect(textCapture.sourceFilePath == nil && textCapture.sourceURL == nil, "Daily text does not invent its source")
        let textArchive = try unwrap(store.archiveURL(for: textCapture), "Daily text archive exists")
        try expect(try String(contentsOf: textArchive.appendingPathComponent("Content.txt"), encoding: .utf8) == text,
                   "Daily text original is persisted under its dated folder")

        let source = root.appendingPathComponent("Fictional Daily document.pdf")
        let original = Data("%PDF-1.4\nDaBin fictional Daily drop\n%%EOF\n".utf8)
        try original.write(to: source)
        let modified = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let fileBoard = try board([item(source.absoluteString, type: .fileURL)]); defer { fileBoard.releaseGlobally() }
        let fileDrag = DailyDropFixture(fileBoard); fileDrag.draggingDestinationWindow = panel
        fileDrag.draggingSourceOperationMask = [.copy, .move]
        try expect(hosting.draggingEntered(fileDrag) == .copy, "Daily only offers copy for a copy/move file source")
        try expect(hosting.prepareForDragOperation(fileDrag) && hosting.performDragOperation(fileDrag), "Daily file drop dispatches")
        hosting.concludeDragOperation(fileDrag)
        try await wait("Daily file import completes") { batches.count == 2 && !input.isBusy }
        let fileCapture = try unwrap(batches[1].0.first, "Daily file capture exists")
        try expect(fileCapture.kind == .pdf && fileCapture.originalFilename == source.lastPathComponent, "Daily file keeps its filename and kind")
        try expect(fileCapture.sourceFilePath == source.standardizedFileURL.path, "Daily file retains explicit source path")
        let managed = try unwrap(store.managedURL(for: fileCapture), "Daily file has an archived original")
        try expect(managed != source && managed.path.hasPrefix(store.root.path + "/Unfiled/"), "Daily drop copies file into local project and date folders")
        try expect(try Data(contentsOf: managed) == original, "Daily archived file retains source bytes")
        try expect(try Data(contentsOf: source) == original, "Daily drop leaves original file intact")
        try expect(try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified,
                   "Daily copy leaves original modification time intact")

        let imageData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let imageItem = NSPasteboardItem(); imageItem.setData(imageData, forType: .png)
        let imageBoard = try board([imageItem]); defer { imageBoard.releaseGlobally() }
        let imageDrag = DailyDropFixture(imageBoard); imageDrag.draggingDestinationWindow = panel
        try expect(hosting.draggingEntered(imageDrag) == .copy && hosting.performDragOperation(imageDrag), "Daily accepts original image bytes")
        hosting.concludeDragOperation(imageDrag)
        try await wait("Daily image import completes") { batches.count == 3 && !input.isBusy }
        let imageCapture = try unwrap(batches[2].0.first, "Daily image capture exists")
        let archivedImage = try unwrap(store.managedURL(for: imageCapture), "Daily image original exists")
        try expect(imageCapture.kind == .image && (try Data(contentsOf: archivedImage)) == imageData, "Daily image preserves exact original bytes")

        let url = "https://example.invalid/fictional-daily-link"
        let linkBoard = try board([item(url, type: .URL)]); defer { linkBoard.releaseGlobally() }
        let linkDrag = DailyDropFixture(linkBoard); linkDrag.draggingDestinationWindow = panel
        try expect(hosting.draggingEntered(linkDrag) == .copy && hosting.performDragOperation(linkDrag), "Daily accepts a dragged browser link")
        hosting.concludeDragOperation(linkDrag)
        try await wait("Daily link import completes locally") { batches.count == 4 && !input.isBusy }
        let linkCapture = try unwrap(batches[3].0.first, "Daily link capture exists")
        try expect(linkCapture.kind == .link && linkCapture.originalText == url, "Daily link preserves its address")
        let reopened = try CaptureStore(root: store.root)
        try expect(Set(reopened.captures.map(\.id)) == Set(store.captures.map(\.id)) && reopened.captures.count == 4,
                   "All four Daily input kinds survive reopening storage")

        let unsupportedBoard = try board([item("unsupported", type: .init("org.dabin.fixture.unsupported"))])
        defer { unsupportedBoard.releaseGlobally() }
        let emptyBoard = try board([]); defer { emptyBoard.releaseGlobally() }
        for (label, pasteboard) in [("unsupported", unsupportedBoard), ("empty", emptyBoard)] {
            let drag = DailyDropFixture(pasteboard)
            try expect(hosting.draggingEntered(drag).isEmpty && hosting.draggingUpdated(drag).isEmpty, "Daily rejects \(label) data on hover")
            try expect(!hosting.prepareForDragOperation(drag) && !hosting.performDragOperation(drag), "Daily cannot dispatch \(label) data")
        }
        textDrag.draggingSourceOperationMask = .move
        try expect(hosting.draggingEntered(textDrag).isEmpty && !hosting.performDragOperation(textDrag), "Daily rejects move-only drops")
        textDrag.draggingSourceOperationMask = .copy
        _ = hosting.draggingEntered(textDrag)
        textDrag.draggingSourceOperationMask = .move
        try expect(hosting.draggingUpdated(textDrag).isEmpty && dragStates.last == false, "Source modifier change clears Daily acceptance")
        textDrag.draggingSourceOperationMask = .copy
        _ = hosting.draggingEntered(textDrag); hosting.draggingExited(textDrag)
        try expect(dragStates.last == false, "Daily drag exit clears feedback")
        _ = hosting.draggingEntered(textDrag); hosting.draggingEnded(textDrag)
        try expect(dragStates.last == false, "Cancelled Daily drag clears feedback")
        _ = hosting.draggingEntered(textDrag); hosting.concludeDragOperation(nil)
        try expect(dragStates.last == false, "Nil Daily drag conclusion clears feedback")
        _ = hosting.draggingEntered(textDrag); hosting.clearDropTarget()
        try expect(dragStates.last == false, "Hiding or rerouting Daily can clear feedback explicitly")
        let dropHandler = hosting.onDrop
        hosting.onDrop = nil
        try expect(hosting.draggingEntered(textDrag).isEmpty && !hosting.prepareForDragOperation(textDrag) && !hosting.performDragOperation(textDrag),
                   "Daily never claims a drop when no import handler exists")
        hosting.onDrop = dropHandler
        try expect(dropCount == 4 && store.captures.count == 4 && !input.isBusy, "Rejected/cancelled Daily drops leave storage untouched")

        // Shortcuts are dispatched to local callbacks, not to the general clipboard.
        var pasteCalls = 0
        hosting.onPaste = { pasteCalls += 1 }
        try expect(panel.makeFirstResponder(hosting), "Daily hosting accepts keyboard focus")
        let control = shortcut(.control, time: 1, window: panel)
        try expect(hosting.handlePasteShortcut(control) && pasteCalls == 1, "Daily Control V invokes capture")
        try expect(hosting.handlePasteShortcut(control) && pasteCalls == 1, "The same Daily event cannot capture twice")
        try expect(hosting.handlePasteShortcut(shortcut(.control, time: 1, window: panel)) && pasteCalls == 1,
                   "Duplicate AppKit event metadata cannot capture twice")
        try expect(hosting.handlePasteShortcut(shortcut(.command, time: 2, window: panel)) && pasteCalls == 2,
                   "Daily Command V invokes capture")
        try expect(hosting.handlePasteShortcut(shortcut(.control, time: 3, window: panel, repeatKey: true)) && pasteCalls == 2,
                   "Holding Daily paste consumes repeat without duplicate captures")
        try expect(hosting.handlePasteShortcut(shortcut([.control, .capsLock], time: 4, window: panel, characters: "V", ignoringModifiers: "V")) && pasteCalls == 3,
                   "Caps Lock preserves Daily Control V")
        try expect(hosting.handlePasteShortcut(shortcut(.control, time: 5, window: panel, characters: "\u{16}", ignoringModifiers: "\u{16}")) && pasteCalls == 4,
                   "Control-character representation pastes into Daily")
        for flags: NSEvent.ModifierFlags in [[], [.shift, .control], [.shift, .command], [.option, .command], [.command, .control]] {
            try expect(!hosting.handlePasteShortcut(shortcut(flags, time: 6, window: panel)), "Unrelated Daily modifiers do not capture")
        }
        try expect(!hosting.handlePasteShortcut(shortcut(.command, time: 7, window: panel, characters: "c", ignoringModifiers: "c")), "Command C remains available")
        try expect(!hosting.handlePasteShortcut(shortcut(.control, time: 8, window: panel, type: .keyUp)), "Key-up is not a new Daily capture")
        let robot = RobotView(frame: NSRect(x: 0, y: 0, width: 72, height: 88))
        var robotPastes = 0
        robot.onPaste = { robotPastes += 1 }
        try expect(robot.handlePasteShortcut(shortcut(.control, time: 9, window: panel)) && robotPastes == 1,
                   "Robot still handles its original paste shortcut")
        try expect(robot.handlePasteShortcut(shortcut(.control, time: 9, window: panel)) && robotPastes == 1,
                   "Robot duplicate event metadata is key-safe and does not duplicate capture")
        hosting.pasteCapture(nil)
        try expect(pasteCalls == 5, "Explicit Daily Paste action uses same capture handler")
        let panelControl = shortcut(.control, time: 10, window: panel)
        try expect(panel.performKeyEquivalent(with: panelControl) && pasteCalls == 6,
                   "Daily panel supplies paste fallback for focused board controls")
        panel.keyDown(with: panelControl)
        try expect(pasteCalls == 6, "Panel keyDown and key equivalent share event deduplication")
        panel.keyDown(with: shortcut(.control, time: 11, window: panel))
        try expect(pasteCalls == 7, "Daily panel keyDown captures Control V")
        let pasteMenu = NSMenuItem(title: "Paste", action: #selector(DailyCapturePanel.paste(_:)), keyEquivalent: "v")
        try expect(panel.validateUserInterfaceItem(pasteMenu), "Native Edit Paste is enabled on Daily")
        panel.makeKeyAndOrderFront(nil)
        try await wait("Daily panel becomes key for native Edit routing") { panel.isKeyWindow }
        try expect(application.target(forAction: pasteMenu.action!, to: nil, from: pasteMenu) as? DailyCapturePanel === panel,
                   "Native responder chain resolves the panel's Paste target")
        panel.paste(nil)
        try expect(pasteCalls == 8, "Daily panel explicit Paste reaches capture handler")

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        editor.isEditable = true; editor.string = "A draft stays a draft"
        hosting.addSubview(editor)
        try expect(panel.makeFirstResponder(editor), "Native text editor can become board responder")
        try expect(!hosting.handlePasteShortcut(shortcut(.command, time: 12, window: panel)), "Daily capture leaves Command V with a native editor")
        try expect(!hosting.handlePasteShortcut(shortcut(.control, time: 13, window: panel)), "Daily capture leaves Control V with a native editor")
        try expect(!panel.validateUserInterfaceItem(pasteMenu), "Panel Paste fallback defers while editing")
        try expect(hosting.draggingEntered(textDrag).isEmpty && !hosting.performDragOperation(textDrag), "Daily destination leaves native editor drops alone")
        try expect(pasteCalls == 8 && editor.string == "A draft stays a draft", "Editor protection adds no capture and preserves draft contents")
        _ = panel.makeFirstResponder(hosting); editor.removeFromSuperview()

        let probe = DailyEditorProbe(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        hosting.addSubview(probe)
        try expect(panel.makeFirstResponder(probe), "Editor fallback probe receives focus")
        _ = panel.performKeyEquivalent(with: shortcut(.command, time: 14, window: panel))
        try expect(pasteCalls == 8, "Panel Command V fallback does not create captures while editing")
        _ = panel.makeFirstResponder(hosting); probe.removeFromSuperview()

        state.showReminders()
        try expect(hosting.canPasteCapture && panel.validateUserInterfaceItem(pasteMenu),
                   "Today enables the native background Paste fallback")
        try expect(hosting.draggingEntered(textDrag) == .copy && hosting.prepareForDragOperation(textDrag),
                   "Today supports background drops through the same native destination")
        hosting.draggingExited(textDrag)
        for route: BoardRoute in [.weekly, .search, .newTask, .detail, .settings] {
            state.route = route
            try expect(!hosting.canPasteCapture, "\(route) cannot enable Daily capture intake")
            try expect(!hosting.handlePasteShortcut(shortcut(.control, time: 20, window: panel)), "\(route) never captures a Daily shortcut")
            try expect(hosting.draggingEntered(textDrag).isEmpty && !hosting.prepareForDragOperation(textDrag) && !hosting.performDragOperation(textDrag),
                       "\(route) never intercepts Daily drops")
            // Search may enable native text Paste into its query field while
            // capture intake remains disabled. Other excluded routes support
            // neither background Paste path.
            if route == .search {
                try expect(panel.validateUserInterfaceItem(pasteMenu) == hosting.canPasteSearch,
                           "Search native Paste availability matches only its query editor fallback")
            } else {
                try expect(!hosting.canPasteSearch && !panel.validateUserInterfaceItem(pasteMenu),
                           "\(route) cannot enable either background Paste fallback")
            }
            hosting.pasteCapture(nil)
            try expect(pasteCalls == 8, "\(route) explicit Paste cannot create a Daily capture")
        }
        state.openDaily()
        try expect(store.captures.count == 4 && dropCount == 4, "All shortcut routing tests leave the isolated archive unchanged")

        // Exercise production controller wiring; the board imports at capture
        // time even when the user was viewing an old day through a narrow filter.
        let controller = CornerController(state: state, input: input, placementDefaults: nil, animateRobotTransitions: false)
        controller.startWindowObservation()
        defer { controller.shutdown() }
        try expect(controller.board.responds(to: #selector(DailyCapturePanel.paste(_:))), "Controller installs a native Paste responder")
        let wired = try unwrap(controller.board.captureHostingView, "Controller installs Daily capture hosting")
        func prepareDailyBackgroundDrop() async throws {
            // Synthetic route changes omit the native control interaction
            // that ends text editing. Wait for a departing composer to unmount
            // before establishing the intended background-drop responder.
            try await wait("Daily content replaces the departing production editor") {
                wired.layoutSubtreeIfNeeded()
                return state.route == .daily && NavigationEditorRegionView.regions(in: wired).isEmpty
            }
            try expect(controller.board.makeFirstResponder(wired) && controller.board.firstResponder === wired,
                       "Synthetic Daily background drop starts with native background focus")
        }
        controller.openDaily()
        try await prepareDailyBackgroundDrop()
        state.selectedDay = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        state.filter = .files
        _ = wired.draggingEntered(textDrag)
        try expect(state.isDailyDropTargeted, "Real controller publishes Daily drag highlight")
        try expect(wired.performDragOperation(textDrag), "Real Daily controller accepts direct text drop")
        wired.concludeDragOperation(textDrag)
        try expect(!state.isDailyDropTargeted, "Real controller clears Daily drag highlight after drop")
        try await wait("Controller-wired Daily drop persists") { store.captures.count == 5 && !state.isImporting }
        try expect(state.route == .daily && Calendar.current.isDateInToday(state.selectedDay) && state.filter == .all,
                   "Daily capture returns to Today and All so the new item is visible")
        let latest = try unwrap(store.captures.filter { $0.originalText == text }.max(by: { $0.capturedAt < $1.capturedAt }), "Controller capture exists")
        try expect(latest.captureDay == CaptureCalendar.dayString(Date()), "Daily drop uses current capture date, not browsed date")
        try expect(state.dailyCaptures.contains { $0.id == latest.id }, "New capture is present in the visible Daily selection")
        try expect(controller.board.isVisible && !controller.bin.isVisible, "Direct Daily drop keeps one visible board without summoning robot")
        let oldDay = Calendar.current.date(byAdding: .day, value: -5, to: Date())!
        state.selectedDay = oldDay; state.filter = .media
        let missing = root.appendingPathComponent("missing-original.pdf")
        let missingBoard = try board([item(missing.absoluteString, type: .fileURL)])
        defer { missingBoard.releaseGlobally() }
        let missingDrag = DailyDropFixture(missingBoard)
        try expect(wired.performDragOperation(missingDrag), "A readable file representation starts explicit import")
        try await wait("Missing file import finishes with failure") { !state.isImporting }
        try expect(store.captures.count == 5 && state.selectedDay == oldDay && state.filter == .media,
                   "Failed Daily import preserves the browsed date and filter")
        try expect(state.status?.severity == .error, "Failed Daily import shows actionable status")
        try expect(wired.performDragOperation(textDrag), "A following valid Daily import starts")
        state.openNewTask()
        state.newTaskDraft.text = "Keep my fictional draft open"
        try await wait("Daily import finishes after navigation") { store.captures.count == 6 && !state.isImporting }
        try expect(state.route == .newTask && state.newTaskDraft.text == "Keep my fictional draft open",
                   "A finishing import does not pull the user out of a new task draft")
        state.newTaskDraft.text = ""
        state.openDaily()
        try await prepareDailyBackgroundDrop()
        state.selectedDay = oldDay; state.filter = .files
        try expect(wired.performDragOperation(textDrag), "Another Daily import starts before a date selection")
        let differentDay = Calendar.current.date(byAdding: .day, value: -2, to: oldDay)!
        state.selectedDay = differentDay
        try await wait("Daily import finishes after a date change") { store.captures.count == 7 && !state.isImporting }
        try expect(state.route == .daily && state.selectedDay == differentDay && state.filter == .files,
                   "A finishing import respects the user's later date choice")
        try expect(wired.performDragOperation(textDrag), "Another Daily import starts before a filter selection")
        state.filter = .tasks
        try await wait("Daily import finishes after a filter change") { store.captures.count == 8 && !state.isImporting }
        try expect(state.selectedDay == differentDay && state.filter == .tasks,
                   "A finishing import respects the user's later filter choice")
        try expect(wired.performDragOperation(textDrag), "Another Daily import starts before temporary navigation")
        state.showSettings()
        state.route = .daily
        try await wait("Daily import finishes after leaving and returning") { store.captures.count == 9 && !state.isImporting }
        try expect(state.selectedDay == differentDay && state.filter == .tasks,
                   "A finishing import preserves a view the user left and deliberately revisited")
        try await prepareDailyBackgroundDrop()
        _ = wired.draggingEntered(textDrag)
        try expect(state.isDailyDropTargeted, "Controller receives next hover feedback")
        state.showSettings()
        try expect(state.route == .daily && state.isDailyDropTargeted,
                   "Deliberate navigation is rejected during an active drop")
        state.route = .settings // An external route replacement still clears stale hover feedback.
        try expect(!state.isDailyDropTargeted, "Leaving Daily clears its drop highlight")
        state.route = .daily
        _ = wired.draggingUpdated(textDrag)
        try expect(state.isDailyDropTargeted, "Returning to Daily during a drag restores targeting feedback")
        wired.draggingExited(textDrag)
        try expect(!state.isDailyDropTargeted, "Ending a native drag releases navigation protection")

        // The same native host routes task workspace inputs into that task,
        // while ordinary capture details and active editors stay protected.
        let task = try store.createTask(text: "Fictional task with native inputs")
        state.openCapture(task.id, focus: "task")
        let taskDraft = try unwrap(state.selectedDraft, "Task has an editable draft")
        taskDraft.comment = "Keep this unfinished task comment"
        try expect(controller.board.makeFirstResponder(wired), "Task workspace accepts the native host responder")
        try expect(wired.canPasteCapture && controller.board.validateUserInterfaceItem(pasteMenu),
                   "Task detail enables native paste when no text editor owns focus")
        let attachmentBoard = try board([item("Private native task attachment")])
        defer { attachmentBoard.releaseGlobally() }
        let attachmentDrag = DailyDropFixture(attachmentBoard)
        attachmentDrag.draggingDestinationWindow = controller.board
        try expect(wired.draggingEntered(attachmentDrag) == .copy
                   && wired.prepareForDragOperation(attachmentDrag) && wired.performDragOperation(attachmentDrag),
                   "Native task-detail drop is accepted through production controller wiring")
        wired.concludeDragOperation(attachmentDrag)
        try await wait("Task-detail drop attaches to the existing task") {
            !state.isImporting && store.attachments(for: task).count == 1
        }
        try expect(store.attachments(for: task).first?.originalText == "Private native task attachment"
                   && state.route == .detail && state.selectedCapture === task && state.selectedDraft === taskDraft,
                   "Controller task drop creates an owned attachment without navigating away or replacing its draft")

        // Swap only the clipboard source; retain the real host shortcut gate and
        // AppState task import path without consulting NSPasteboard.general.
        let productionPaste = wired.onPaste
        wired.onPaste = { state.pasteAttachments(to: task, from: attachmentBoard) }
        let taskPasteEvent = shortcut(.command, time: 100, window: controller.board)
        try expect(wired.handlePasteShortcut(taskPasteEvent), "Task detail handles Command V as an attachment action")
        try expect(wired.handlePasteShortcut(taskPasteEvent), "Task detail consumes duplicate native event delivery")
        try await wait("Task-detail paste saves exactly one more attachment") {
            !state.isImporting && store.attachments(for: task).count == 2
        }
        try expect(taskDraft.comment == "Keep this unfinished task comment" && taskDraft.hasChanges,
                   "Native task paste leaves unfinished task comments intact")

        let taskEditor = DailyEditorProbe(frame: NSRect(x: 20, y: 20, width: 150, height: 50))
        taskEditor.isEditable = true
        taskEditor.string = "Only edit this task comment"
        wired.addSubview(taskEditor)
        try expect(controller.board.makeFirstResponder(taskEditor), "Task text editor becomes the first responder")
        try expect(!wired.handlePasteShortcut(shortcut(.command, time: 101, window: controller.board))
                   && !wired.handlePasteShortcut(shortcut(.control, time: 102, window: controller.board)),
                   "Task detail preserves normal Command V and Control V while editing text")
        attachmentDrag.draggingLocation = taskEditor.convert(NSPoint(x: 75, y: 25), to: nil)
        try expect(!controller.board.validateUserInterfaceItem(pasteMenu)
                   && wired.draggingEntered(attachmentDrag).isEmpty && !wired.performDragOperation(attachmentDrag),
                   "An editable task field retains its own paste and drop handling")
        try expect(store.attachments(for: task).count == 2 && taskEditor.string == "Only edit this task comment",
                   "Protecting the task editor neither imports an attachment nor changes its text")

        let savedCaption = try store.capture(text: "Existing fictional caption for native task drop")[0]
        let originalDate = savedCaption.capturedAt
        let originalCount = store.captures.count
        let internalBoard = NSPasteboard(name: .init("DaBin.NativeTaskDrop.\(UUID())"))
        defer { internalBoard.releaseGlobally() }
        try expect(internalBoard.writeObjects(try ExplorerTransfer.pasteboardWriters(for: [savedCaption], store: store)),
                   "The real native drag writer publishes its identity and public representation")
        let internalDrag = DailyDropFixture(internalBoard)
        internalDrag.draggingDestinationWindow = controller.board
        internalDrag.draggingLocation = wired.convert(NSPoint(x: wired.bounds.midX, y: wired.bounds.height - 8), to: nil)
        try expect(!TaskAttachmentDropPolicy.isOverEditableText(at: internalDrag.draggingLocation, in: wired)
                   && !wired.canPasteCapture && wired.draggingEntered(internalDrag) == .copy
                   && wired.performDragOperation(internalDrag),
                   "Focused task editor keeps keyboard paste while a drop elsewhere still attaches")
        wired.concludeDragOperation(internalDrag)
        try await wait("Native identity drop attaches the existing caption") {
            !state.isImporting && savedCaption.parentTaskID == task.id
        }
        try expect(store.captures.count == originalCount && savedCaption.capturedAt == originalDate
                   && store.attachments(for: task).count == 3 && state.selectedDraft === taskDraft
                   && taskDraft.comment == "Keep this unfinished task comment",
                   "Native task routing preserves receipt identity, date and the current draft without duplicating its fallback")
        _ = controller.board.makeFirstResponder(wired)
        taskEditor.removeFromSuperview()

        state.openCapture(textCapture.id)
        try expect(!wired.canPasteCapture && !controller.board.validateUserInterfaceItem(pasteMenu)
                   && !wired.handlePasteShortcut(shortcut(.command, time: 103, window: controller.board)),
                   "Ordinary capture details cannot turn a native paste into a task attachment")
        try expect(wired.draggingEntered(attachmentDrag).isEmpty
                   && !wired.prepareForDragOperation(attachmentDrag) && !wired.performDragOperation(attachmentDrag),
                   "Ordinary capture details remain protected from board-wide drops")
        try expect(store.attachments(for: task).count == 3, "Rejected detail inputs leave the task unchanged")
        wired.onPaste = productionPaste
        controller.dismiss()
        try expect(!state.isDailyDropTargeted, "Dismissing Daily clears stale drop feedback")
        try expect(notifications.permissionRequests == 0 && notifications.additions == 0,
                   "Daily capture never requests notification permission or schedules a reminder")
        print("PASS: \(checks) Daily capture checks (private pasteboards, local archive, native drop callbacks, shortcut/editor routing and controller integration)")
    }
}
