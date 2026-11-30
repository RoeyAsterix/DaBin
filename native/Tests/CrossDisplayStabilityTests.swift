import AppKit
import ApplicationServices
import Combine
import Foundation
import QuartzCore

@MainActor private final class CrossDisplayNotifications: ReminderNotificationClient {
    private(set) var requests = 0
    private(set) var additions = 0
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { requests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { additions += 1 }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class CrossDisplayScreenshotMonitor: ScreenshotFolderMonitoring {
    var sourceApplicationAtDirectoryActivity: (() -> AutoCaptureSourceApplication?)?
    var projectAtDirectoryActivity: (() -> String?)?
    var onNewScreenshot: ((URL, AutoCaptureSourceApplication?, String?) -> Void)?
    var onFailure: ((Error) -> Void)?
    private(set) var starts = 0
    private(set) var isRunning = false
    func start() throws { starts += 1; isRunning = true }
    func stop() { isRunning = false }
}

@MainActor private final class CrossDisplayProbe {
    var pasteboardReads = 0
    var clipboardWrites = 0
    var externalOpens = 0
}

/// All accessibility calls inspect this process's own view objects. No AX trust,
/// system event injection, capture permission, or external screenshot is used.
@MainActor private struct CrossDisplayAXNode {
    let object: NSObject
    private func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }
    var identifier: String? { (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String) }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription"),
         value("accessibilityValue"), attribute("AXValue")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var children: [Any] {
        let direct = ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"]
            .flatMap { value($0) as? [Any] ?? [] }
        return direct + (attribute("AXChildren") as? [Any] ?? [])
    }
    var frame: CGRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> CGRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
}

/// Populated, owned-window regression for native header/chrome moves between
/// mixed-density displays. --preview [--active-sign] leaves this fictional QA
/// window available for physical dragging; closing it or Quit QA cleans it up.
/// In-process cacheDisplay checks remain usable with the product's capture
/// exclusion enabled. A protected external screenshot is not rendering proof.
@main @MainActor private final class CrossDisplayStabilityTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static var drags = 0
    private var result: Int32 = 1
    private var fixture: Fixture?
    private var previewTimer: Timer?

    @MainActor private final class Fixture {
        let root: URL
        let suite = "DaBinCrossDisplayQA.\(UUID().uuidString)"
        let defaults: UserDefaults
        let pasteboard: NSPasteboard
        let probe = CrossDisplayProbe()
        let screenshotMonitor = CrossDisplayScreenshotMonitor()
        let notifications = CrossDisplayNotifications()
        let store: CaptureStore
        let previews: PreviewService
        let settings: AutoCaptureSettings
        let service: AutoCaptureService
        let state: AppState
        let controller: CornerController
        var pauseRouting: AnyCancellable?
        var closed = false
        let project = "Fictional Cross Display QA"
        let draftTitle = "Unsaved fictional title — preserve across displays"
        let draftComment = "Unsaved fictional comment\nשלום 日本語"
        let draftStep = "Unsaved fictional next step"

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-CrossDisplay-QA-\(UUID().uuidString)")
            defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            // Exercise persisted Pause, not a pause issued only after startup.
            defaults.set(true, forKey: AutoCaptureSettings.clipboardEnabledKey)
            defaults.set(false, forKey: AutoCaptureSettings.screenshotsEnabledKey)
            defaults.set(true, forKey: AutoCaptureSettings.pausedKey)
            pasteboard = NSPasteboard(name: .init(suite))
            pasteboard.clearContents()
            store = try CaptureStore(root: root, repairArchiveOnOpen: false)
            previews = PreviewService(store: store, defaults: defaults)
            settings = AutoCaptureSettings(defaults: defaults)
            let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Promises"))
            let privateBoard = pasteboard, probe = probe, monitor = screenshotMonitor, fixtureRoot = root
            service = AutoCaptureService(settings: settings, input: input,
                pasteboardProvider: { probe.pasteboardReads += 1; return privateBoard },
                sourceApplicationProvider: { AutoCaptureSourceApplication(name: "Fictional QA Editor", bundleIdentifier: "example.dabin.cross-display") },
                screenshotMonitorFactory: { _ in monitor },
                bookmarkCreator: { _ in Data([0x42]) },
                bookmarkResolver: { _ in (fixtureRoot, false) }, pollInterval: 60)
            state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: notifications),
                robotPlacement: RobotPlacementSettings(defaults: defaults), autoCapture: service,
                captureClipboard: CaptureClipboardService(writer: { _ in probe.clipboardWrites += 1; return true }),
                quickAccessSettings: QuickAccessSettings(defaults: defaults),
                workspaceZoom: WorkspaceZoomSettings(defaults: defaults), manualInput: input,
                folderOpener: { _ in probe.externalOpens += 1; return true })
            controller = CornerController(state: state, input: input, placementDefaults: defaults,
                theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
                animateRobotTransitions: false, robotReduceMotion: { true })
            controller.startWindowObservation()
            let controller = controller
            pauseRouting = Publishers.CombineLatest(settings.$isPaused, service.$isRunning).sink { paused, _ in
                controller.setCapturePaused(paused)
            }
        }

        func populate(on screen: NSScreen) async throws -> Content {
            try state.workspace.createProject(name: project, colorHex: "318C9C")
            state.libraryProject = project
            let bytes = try CrossDisplayStabilityTests.imageData()
            let capture = try await store.importData(bytes, filename: "fictional-teal-orange.png", projectName: project)
            capture.title = "Fictional completed image task"
            let relative = "Previews/\(capture.id.uuidString)/thumbnail.png"
            let thumbnail = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: thumbnail, options: .atomic)
            capture.thumbnailRelativePath = relative
            capture.previewState = "ready"
            try store.save(captures: [capture])
            try store.convertToTask(capture)
            try store.setTaskCompleted(capture, completed: true)
            state.openCapture(capture.id)
            guard let draft = state.selectedDraft else { throw CrossDisplayStabilityTests.failure("Fixture detail draft was not created") }
            draft.title = draftTitle
            draft.commentComposer = draftComment
            draft.pendingChecklistText = draftStep
            state.showReminders()
            state.todayPlanningScope = "done"
            service.start()
            controller.reveal(on: screen, corner: .topRight)
            controller.showBoard(immediate: true)
            controller.board.title = "DaBin Cross Display QA — fictional data only"
            controller.resizeBoardFromUser(to: CrossDisplayStabilityTests.baseFrame(on: screen))
            controller.finishBoardResize()
            await CrossDisplayStabilityTests.settle(controller.appFrame)
            // SwiftUI materializes its accessibility tree lazily. Request only
            // this fixture process's windows, as the existing native suites do;
            // this neither requests AX trust nor inspects another application.
            let accessibilityStatus = await Task.detached {
                let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
                AXUIElementSetMessagingTimeout(process, 3)
                var windows: CFTypeRef?
                return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
            }.value
            try CrossDisplayStabilityTests.expect(accessibilityStatus == .success,
                "Only the fixture process exposes its accessibility hierarchy")
            await CrossDisplayStabilityTests.settle(controller.appFrame)
            let completed = TaskPageSections(captures: state.activeCaptures, project: state.libraryProject,
                                             todayKey: state.currentDayKey).sections(for: "done").flatMap(\.items)
            try CrossDisplayStabilityTests.expect(state.route == .reminders && state.todayPlanningScope == "done"
                && completed.map(\.id) == [capture.id],
                "The fixture reaches Tasks/Completed with exactly its seeded image task; route=\(state.route), scope=\(state.todayPlanningScope), completed=\(completed.map(\.id)), task=\(capture.isTask), done=\(capture.isCompleted), project=\(capture.projectName ?? "nil")")
            let host = controller.captureHostingView
            if let mode = CrossDisplayStabilityTests.nodes(host).first(where: { $0.identifier == "orbit-view-menu" }) {
                try CrossDisplayStabilityTests.expect(mode.press(), "The actual Orbit Tasks view menu opens")
                await CrossDisplayStabilityTests.settle(host)
                let completedOption = try await CrossDisplayStabilityTests.find(host, id: "today-scope-done")
                try CrossDisplayStabilityTests.expect(completedOption.press(), "The actual Orbit Tasks menu selects Completed")
                let deadline = Date().addingTimeInterval(3)
                while CrossDisplayStabilityTests.nodes(host).contains(where: { $0.identifier == "bubble-action-menu" }), Date() < deadline {
                    await CrossDisplayStabilityTests.settle(host)
                }
                try CrossDisplayStabilityTests.expect(!CrossDisplayStabilityTests.nodes(host).contains(where: { $0.identifier == "bubble-action-menu" }),
                    "The Tasks view menu finishes closing before the display movement")
            } else {
                _ = try await CrossDisplayStabilityTests.find(host, id: "task-view-done")
            }
            let selection = try await CrossDisplayStabilityTests.find(controller.captureHostingView, id: "caption-select-\(capture.id.uuidString)")
            try CrossDisplayStabilityTests.expect(selection.press(), "The actual task selection control accepts a press")
            await CrossDisplayStabilityTests.settle(controller.appFrame)
            // This fixture verifies in-memory preservation and committed archive
            // integrity. It deliberately makes no crash/debounce durability claim.
            return Content(capture: capture, draft: draft, original: bytes,
                metadata: try CrossDisplayStabilityTests.metadata(root),
                host: controller.captureHostingView, window: controller.board,
                selectedCapture: state.selectedCapture?.id, workspaceSelection: state.workspace.selectedCaptureID,
                selectedDraft: state.selectedDraft)
        }

        func close() throws {
            guard !closed else { return }
            closed = true
            pauseRouting?.cancel(); pauseRouting = nil
            controller.shutdown(); service.shutdown(); previews.shutdown()
            state.focusSessions.shutdown(); state.clipboardRetention.shutdown()
            state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try FileManager.default.removeItem(at: root)
            try CrossDisplayStabilityTests.expect(!FileManager.default.fileExists(atPath: root.path), "The fictional archive is removed at exit")
        }
    }

    private struct Content {
        let capture: Capture
        let draft: CaptureDraft
        let original: Data
        let metadata: Data
        let host: DailyCaptureHostingView
        let window: DailyCapturePanel
        let selectedCapture: UUID?
        let workspaceSelection: UUID?
        let selectedDraft: CaptureDraft?
    }

    static func main() {
        let application = NSApplication.shared
        let delegate = CrossDisplayStabilityTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await run() }
            catch {
                fputs("FAIL: CrossDisplayStabilityTests: \(error)\n", stderr)
                finish(code: 1)
            }
        }
    }

    private func run() async throws {
        let screens = NSScreen.screens
        for (index, screen) in screens.enumerated() {
            print("DISPLAY \(index): \(screen.localizedName), frame=\(screen.frame), visible=\(screen.visibleFrame), scale=\(screen.backingScaleFactor)")
        }
        let usable = screens.filter { $0.visibleFrame.width >= 640 && $0.visibleFrame.height >= 740 }
        guard let first = usable.first else { throw Self.failure("No display can hold the fictional QA board") }
        let fixture = try Fixture(); self.fixture = fixture
        let content = try await fixture.populate(on: first)
        try await Self.verify(fixture, content, active: false, context: "paused-initial")

        if CommandLine.arguments.contains("--preview") {
            if CommandLine.arguments.contains("--active-sign") {
                fixture.service.resume(); await Self.settle(fixture.controller.appFrame)
                try await Self.verify(fixture, content, active: true, context: "preview-active-sign")
            }
            installPreviewMenu()
            print("PREVIEW: fictional owned QA window; \(CommandLine.arguments.contains("--active-sign") ? "active private-pasteboard recording sign" : "persisted Pause"); archive=\(fixture.root.path)")
            print("PREVIEW: physically drag the blank header and top chrome between displays; close this QA window or choose Quit QA to clean up. No automated cross-display result is claimed by preview mode.")
            fflush(stdout)
            previewTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self, weak fixture] _ in
                MainActor.assumeIsolated {
                    guard let self, let fixture, !fixture.controller.board.isVisible else { return }
                    self.finish(code: 0, preview: true)
                }
            }
            return
        }

        let pair = usable.compactMap { source in
            usable.first { $0 !== source && abs($0.backingScaleFactor - source.backingScaleFactor) > 0.25 }
                .map { (source, $0) }
        }.first
        if let (source, destination) = pair {
            for active in [false, true] {
                if active { fixture.service.resume() }
                else { fixture.service.pause() }
                await Self.settle(fixture.controller.appFrame)
                let reads = fixture.probe.pasteboardReads
                for header in [true, false] {
                    // Exercise the compact toolbar people actually drag as well as the
                    // wider layout. A wide-only test misses a grip squeezed out by buttons.
                    for width: CGFloat in [600, 400, 600] {
                        fixture.controller.resizeBoardFromUser(to: Self.baseFrame(on: source, width: width))
                        fixture.controller.finishBoardResize()
                        await Self.settle(fixture.controller.appFrame)
                        for target in [destination, source] {
                            let label = "\(active ? "active-sign" : "paused")-\(header ? "header" : "chrome")-\(Int(width))pt-\(target.backingScaleFactor)x"
                            try Self.drag(fixture.controller, state: fixture.state, to: target, header: header)
                            await Self.settle(fixture.controller.appFrame)
                            try Self.expect(abs(fixture.controller.board.frame.width - width) < 0.5,
                                "\(label): crossing displays preserves the chosen workspace width")
                            try Self.expect(abs(fixture.controller.board.backingScaleFactor - target.backingScaleFactor) < 0.01,
                                "\(label): the actual window adopts the destination display's backing scale")
                            try Self.expect(target.visibleFrame.contains(fixture.controller.board.frame), "\(label): the released board remains on the destination display")
                            try await Self.verify(fixture, content, active: active, context: label)
                        }
                    }
                }
                if !active { try Self.expect(fixture.probe.pasteboardReads == reads, "Paused repeated drags never poll even the private pasteboard") }
            }
        } else {
            print("NOT VERIFIED: repeated mixed-scale cross-display dragging requires two attached usable displays with different backing scales; populated local rendering was checked.")
        }
        try fixture.close(); self.fixture = nil
        print("COMPLETE: CrossDisplayStabilityTests checks=\(Self.checks), nativeDrags=\(Self.drags), mixedScaleVerified=\(pair != nil); every selected fixture and cleanup finished")
        print("COMPLETE: CrossDisplayStabilityTests finished every fixture and cleanup")
        finish(code: 0)
    }

    private func installPreviewMenu() {
        let menu = NSMenu()
        let root = NSMenuItem()
        let application = NSMenu()
        let quit = NSMenuItem(title: "Quit Cross Display QA", action: #selector(quitQA), keyEquivalent: "q")
        quit.target = self; application.addItem(quit); root.submenu = application; menu.addItem(root)
        NSApp.mainMenu = menu
    }
    @objc private func quitQA() { finish(code: 0, preview: true) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        finish(code: 0, preview: true); return .terminateCancel
    }
    private func finish(code: Int32, preview: Bool = false) {
        previewTimer?.invalidate(); previewTimer = nil
        result = code
        do { try fixture?.close() }
        catch { result = 1; fputs("FAIL: CrossDisplayStabilityTests cleanup: \(error)\n", stderr) }
        fixture = nil
        if preview && result == 0 { print("COMPLETE: CrossDisplayStabilityTests preview closed and fictional data cleaned; automated mixed-scale suite was not run") }
        fflush(stdout)
        NSApp.stop(nil)
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: true) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "CrossDisplayStabilityTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw failure(message) }
    }
    private static func finite(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite)
    }
    private static func baseFrame(on screen: NSScreen, width: CGFloat = 600) -> CGRect {
        CGRect(x: floor(screen.visibleFrame.midX - width / 2), y: floor(screen.visibleFrame.midY - 350), width: width, height: 700)
    }
    private static func settle(_ view: NSView) async {
        for _ in 0..<4 { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(40)) }
    }
    private static func nodes(_ view: NSView) -> [CrossDisplayAXNode] {
        var seen = Set<ObjectIdentifier>(), result: [CrossDisplayAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 60, let object = value as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = CrossDisplayAXNode(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
            (object as? NSView)?.subviews.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func find(_ view: NSView, id: String) async throws -> CrossDisplayAXNode {
        for _ in 0..<8 {
            if let result = nodes(view).first(where: { $0.identifier == id }) { return result }
            await settle(view)
        }
        let all = nodes(view)
        let meaningful = all.filter { $0.identifier != nil || !$0.label.isEmpty }
        let summary = meaningful.prefix(100).map {
            "\($0.role) id=\($0.identifier ?? "nil") label=\(String($0.label.prefix(120)))"
        }.joined(separator: "\n")
        fputs("AX DEBUG: missing \(id); owned nodes=\(all.count), labeled=\(meaningful.count), host=\(view.frame), window=\(view.window.map { String(describing: $0.frame) } ?? "nil")\n\(summary)\n", stderr)
        throw failure("Missing owned accessible control \(id)")
    }
    private static func metadata(_ root: URL) throws -> Data {
        let snapshots = try CaptureRepository(root: root).load().sorted { $0.id.uuidString < $1.id.uuidString }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshots)
    }

    private static func drag(_ controller: CornerController, state: AppState, to screen: NSScreen, header: Bool) throws {
        let board = controller.board, frame = controller.appFrame
        frame.layoutSubtreeIfNeeded()
        let surface: NSView
        let local: CGPoint
        func frameHitPoint(from view: NSView, point: CGPoint) -> CGPoint {
            view.convert(point, to: frame.superview ?? frame)
        }
        if header {
            func handles(_ view: NSView) -> [WindowDragHandleView] {
                (view as? WindowDragHandleView).map { [$0] } ?? view.subviews.flatMap(handles)
            }
            let candidates = handles(controller.captureHostingView).filter { handle in
                !handle.isHiddenOrHasHiddenAncestor && handle.window === board
                    && handle.visibleRect.width >= 12 && handle.visibleRect.height >= 27
            }.sorted { $0.visibleRect.width > $1.visibleRect.width }
            var target: (WindowDragHandleView, CGPoint)?
            var samples: [String] = []
            // ViewThatFits may retain more than one measurable native branch.
            // Its widest handle's center is not proof of an interactive blank
            // region. Let the real frame hit test choose the mounted recipient.
            search: for handle in candidates {
                let rect = handle.visibleRect.intersection(handle.bounds)
                guard finite(rect), !rect.isEmpty else { continue }
                for x in [CGFloat(0.5), 0.25, 0.75, 0.1, 0.9] {
                    for y in [CGFloat(0.5), 0.25, 0.75] {
                        let point = CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
                        let hitPoint = frameHitPoint(from: handle, point: point)
                        let hit = frame.hitTest(hitPoint)
                        if samples.count < 12 { samples.append("handle=\(handle.frame), point=\(hitPoint), hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil")") }
                        if let recipient = hit as? WindowDragHandleView,
                           recipient.window === board, recipient.isDescendant(of: controller.captureHostingView) {
                            target = (recipient, recipient.convert(point, from: handle))
                            break search
                        }
                    }
                }
            }
            guard let (handle, point) = target else {
                throw failure("No real usable header drag point among \(candidates.count) native handles: \(samples.joined(separator: "; "))")
            }
            surface = handle; local = point
        } else {
            surface = frame
            if board.frame.width <= 400 {
                // The visible forehead overlaps the native top resize band.
                // Dragging this pixel must move the compact window on either scale.
                let head = frame.headInteractionBounds
                local = CGPoint(x: head.midX, y: head.maxY - 2)
            } else {
                let region = BoardResizeGeometry.dragRegion(in: frame.bounds)
                local = CGPoint(x: region.midX, y: region.midY)
            }
        }
        let start = board.convertPoint(toScreen: surface.convert(local, to: nil))
        let hitPoint = frameHitPoint(from: surface, point: local)
        try expect(frame.hitTest(hitPoint) === surface, "The chosen \(header ? "header" : "chrome") drag point hits the real native target")
        let target = baseFrame(on: screen, width: board.frame.width)
        let finish = CGPoint(x: start.x + target.minX - board.frame.minX, y: start.y + target.minY - board.frame.minY)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: board.convertPoint(fromScreen: point), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: board.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw failure("Native drag event creation failed") }
            return event
        }
        let waitsForMovement = (surface === frame && frame.headInteractionBounds.contains(local))
            || (surface as? WindowDragHandleView)?.onClick != nil
        let frameBeforePress = board.frame
        surface.mouseDown(with: try event(.leftMouseDown, start))
        if waitsForMovement {
            try expect(!state.navigationWindowInteractionBlocked && board.frame == frameBeforePress,
                       "Click-capable window chrome preserves geometry until the press becomes a drag")
        } else {
            try expect(state.navigationWindowInteractionBlocked, "A header drag start blocks navigation until release")
        }
        // No run-loop yield while synthetic down is held: the production
        // release watchdog correctly observes that no physical button is down.
        for step in 1...16 {
            let fraction = CGFloat(step) / 16
            let point = CGPoint(x: start.x + (finish.x - start.x) * fraction, y: start.y + (finish.y - start.y) * fraction)
            surface.mouseDragged(with: try event(.leftMouseDragged, point))
            if !waitsForMovement || WindowDragSession.hasMoved(from: start, to: point) {
                try expect(state.navigationWindowInteractionBlocked,
                           "An active cross-display drag blocks navigation after the movement threshold")
            }
            try expect(finite(board.frame), "Every intermediate native drag frame remains finite")
        }
        surface.mouseUp(with: try event(.leftMouseUp, finish))
        try expect(!state.navigationWindowInteractionBlocked, "Releasing the cross-display drag restores navigation")
        drags += 1
    }

    private static func verify(_ fixture: Fixture, _ content: Content, active: Bool, context: String) async throws {
        let controller = fixture.controller, host = controller.captureHostingView, frame = controller.appFrame
        try expect(host === content.host && controller.board === content.window && host.window === content.window,
                   "\(context): native host and window identities survive")
        try expect(controller.board.isVisible && !frame.isHiddenOrHasHiddenAncestor && !host.isHiddenOrHasHiddenAncestor,
                   "\(context): board, frame and hosted content stay visible")
        try expect(finite(controller.board.frame) && finite(host.frame) && host.bounds.width > 0 && host.bounds.height > 0,
                   "\(context): content retains finite nonempty geometry")
        try expect((frame.layer?.opacity ?? 0) > 0.99 && (host.layer?.opacity ?? 0) > 0.99,
                   "\(context): frame and host retain visible opacity")
        var seen = Set<ObjectIdentifier>(), maskCount = 0
        func inspect(_ layer: CALayer) throws {
            guard seen.insert(ObjectIdentifier(layer)).inserted else { return }
            try expect(finite(layer.bounds) && layer.position.x.isFinite && layer.position.y.isFinite && layer.opacity.isFinite,
                       "\(context): renderer layer geometry and opacity remain finite")
            if let mask = layer.mask {
                maskCount += 1
                if let path = (mask as? CAShapeLayer)?.path, !path.isEmpty {
                    try expect(finite(path.boundingBoxOfPath), "\(context): renderer mask path remains finite")
                }
                try inspect(mask)
            }
            for child in layer.sublayers ?? [] { try inspect(child) }
        }
        if let layer = frame.layer { try inspect(layer) }
        try expect(maskCount > 0, "\(context): actual frame content mask remains installed")
        try expect(fixture.state.route == .reminders && fixture.state.todayPlanningScope == "done" && fixture.state.libraryProject == fixture.project,
                   "\(context): Tasks/Completed and its project stay selected")
        try expect(fixture.state.selectedCapture?.id == content.selectedCapture && fixture.state.workspace.selectedCaptureID == content.workspaceSelection
                   && fixture.state.selectedDraft === content.selectedDraft,
                   "\(context): capture selection and selected draft identity remain unchanged")
        try expect(content.draft.title == fixture.draftTitle && content.draft.commentComposer == fixture.draftComment
                   && content.draft.pendingChecklistText == fixture.draftStep && content.draft.hasRecoverableEdits,
                   "\(context): exact unsaved title/comment/checklist text survives")
        let selection = try await find(host, id: "caption-selection-count")
        try expect(selection.label.contains("1 selected"), "\(context): the actual task card remains selected")
        let taskModeID: String
        if let mode = nodes(host).first(where: { $0.identifier == "orbit-view-menu" }) {
            try expect(mode.label.contains("Completed"), "\(context): the Tasks view control still names Completed")
            taskModeID = "orbit-view-menu"
        } else {
            taskModeID = "task-view-done"
        }
        for id in ["workspace-project-picker", "global-search", taskModeID, "caption-select-\(content.capture.id.uuidString)"] {
            let control = try await find(host, id: id), rect = control.frame
            try expect(finite(rect) && rect.width > 0 && rect.height > 0 && controller.board.frame.contains(CGPoint(x: rect.midX, y: rect.midY)),
                       "\(context): \(id) has a visible finite accessible target")
            let windowPoint = controller.board.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY))
            let point = frame.superview.map { $0.convert(windowPoint, from: nil) } ?? windowPoint
            let hit = frame.hitTest(point)
            try expect(hit != nil && (hit === host || hit?.isDescendant(of: host) == true),
                       "\(context): \(id) remains hittable inside hosted content")
        }
        try expect(!fixture.state.navigationWindowInteractionBlocked, "\(context): release clears the navigation drag blocker")
        try expect(controller.appFrame.recordingSignIsVisible == active, "\(context): recording sign truthfully follows actual runtime/pause")
        try expect(fixture.settings.isPaused == !active && fixture.service.isRunning == active && fixture.service.isClipboardRunning == active,
                   "\(context): window movement does not change capture service admission")
        try expect(!fixture.service.isScreenshotsRunning && fixture.screenshotMonitor.starts == 0
                   && fixture.notifications.requests == 0 && fixture.notifications.additions == 0
                   && fixture.probe.clipboardWrites == 0 && fixture.probe.externalOpens == 0 && !fixture.previews.enabled,
                   "\(context): no screenshot monitoring, permissions, notifications, clipboard writes, external opens or website previews")
        guard let original = fixture.store.managedURL(for: content.capture) else { throw failure("\(context): owned original disappeared") }
        let originalBytes = try Data(contentsOf: original)
        try expect(originalBytes == content.original, "\(context): archived original bytes are unchanged")
        let saved = try metadata(fixture.root)
        try expect(saved == content.metadata, "\(context): committed task metadata is unchanged")
        try await assertRenderedImage(host, context: context)
        print("CHECK: \(context), window=\(controller.board.windowNumber), frame=\(controller.board.frame), backingScale=\(controller.board.backingScaleFactor), sign=\(active)")
        fflush(stdout)
    }

    private static func assertRenderedImage(_ host: NSView, context: String) async throws {
        var teal = 0, orange = 0, ink = 0
        for _ in 0..<8 {
            await settle(host)
            let size = host.bounds.size
            guard finite(host.bounds), size.width > 0, size.height > 0,
                  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width)), pixelsHigh: Int(ceil(size.height)),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw failure("\(context): cannot allocate owned render bitmap") }
            bitmap.size = size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            teal = 0; orange = 0; ink = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.9 else { continue }
                    if min(color.redComponent, color.greenComponent, color.blueComponent) < 0.8 { ink += 1 }
                    if color.redComponent < 0.2 && color.greenComponent > 0.55 && color.blueComponent > 0.45 { teal += 1 }
                    if color.redComponent > 0.85 && color.greenComponent > 0.25 && color.greenComponent < 0.65 && color.blueComponent < 0.2 { orange += 1 }
                }
            }
            if teal > 50 && orange > 50 && ink > 200 { break }
        }
        try expect(teal > 50 && orange > 50 && ink > 200,
                   "\(context): real populated content renders both fixture colors and nonwhite detail (teal=\(teal), orange=\(orange), ink=\(ink))")
    }

    private static func imageData() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let bytes = bitmap.bitmapData else { throw failure("Cannot create fictional image") }
        for y in 0..<180 { for x in 0..<320 {
            let pixel = bytes.advanced(by: y * bitmap.bytesPerRow + x * 4)
            pixel[0] = x < 160 ? 20 : 249; pixel[1] = x < 160 ? 184 : 115
            pixel[2] = x < 160 ? 166 : 22; pixel[3] = 255
        } }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode fictional image") }
        return data
    }
}
