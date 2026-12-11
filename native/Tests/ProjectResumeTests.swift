import AppKit
import ApplicationServices
import SwiftUI
import UniformTypeIdentifiers

/// Isolated fictional archives and process-local AX actions only. Provider URLs
/// are intercepted with OpenURLAction; no browser, external app or system clipboard.
@MainActor private final class ResumeFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

private final class ResumeFixtureNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor private struct ResumeAX {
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
    // Native menu titles can expose attributed text on newer macOS versions.
    static func plainText(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { Self.plainText($0) }.first { !$0.isEmpty } ?? ""
    }
    var valueText: String { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? "" }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var children: [Any] {
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(name) as? [Any] { result += values }
        }
        if let values = attribute("AXChildren") as? [Any] { result += values }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

@main @MainActor final class ProjectResumeTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private static var checks = 0
    private static var accessibilityInitialized = false
    static func main() {
        let app = NSApplication.shared, delegate = ProjectResumeTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run(); result = 0
                print("COMPLETE: ProjectResumeTests finished every fixture and cleanup")
            } catch { fputs("Project Resume failure: \(error)\n", stderr) }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        }
    }
    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinProjectResume-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let output = ProcessInfo.processInfo.environment["DABIN_PROJECT_RESUME_QA_OUTPUT"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? root.appendingPathComponent("renders")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "DaBin.ProjectResumeQA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Resume QA must not read the system clipboard") }, sourceApplicationProvider: { nil })
        let board = NSPasteboard(name: .init("DaBin.ResumeQA." + UUID().uuidString))
        defer { board.releaseGlobally() }
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: ResumeFixtureNotifications()),
            autoCapture: auto, captureClipboard: CaptureClipboardService(pasteboard: board), folderOpener: { _ in false })
        defer {
            state.closeAIWorkThread(); state.shutdownNotificationPresentation()
            auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair()
        }
        let theme = ThemeSettings(defaults: defaults)
        theme.setDarkMode(false)
        theme.setWorkspaceStyle(.orbit)
        print("PHASE: Project recap scope and native entry point")
        try await projectRecap(state: state, defaults: defaults, output: output)
        print("PHASE: Project Resume mounted first activity")
        try await firstActivityAppears(state: state)
        print("PHASE: Project Resume first inline review and revisit")
        try await firstReviewKeepsBoardStable(state: state, output: output)
        try await pendingFileKeepsLaterAction(state: state)
        try await linkedExportBatchHistory(state: state)
        print("PHASE: Project Resume management and history integrity")
        try await integrity(state: state)
        print("PHASE: Project Resume explicit Claude import")
        try await selectedProviderImport(state: state)
        // Reopening is last: the original fixture must not publish a stale
        // workspace snapshot after the reopened store has authored activity.
        print("PHASE: Project Resume retained revisions, source actions and visual matrix")
        try await verifyProjectResume(state: state, theme: theme, output: output)
        print("PASS: \(checks) additional Project Resume checks; mounted first activity, provider/source separation, wrong-project rejection, transaction rollback, rename, merge, delete, bounded history and isolated provider import.")
    }
    static func problem(_ message: String) -> NSError {
        NSError(domain: "ProjectResumeTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw problem(message) }
    }
    static func rejects(_ operation: () throws -> Void, _ message: String) throws {
        var didReject = false
        do { try operation() } catch { didReject = true }
        try expect(didReject, message)
    }
    static func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw problem(message)
    }
    static func frame(_ node: NSObject) -> NSRect { ResumeAX(object: node).frame }
    static func label(_ node: NSObject) -> String {
        let node = ResumeAX(object: node)
        return node.label.isEmpty ? node.valueText : node.label
    }
    @discardableResult static func press(_ node: NSObject) -> Bool { ResumeAX(object: node).press() }
    private static func allAXNodes(_ host: NSObject) -> [ResumeAX] {
        var output: [ResumeAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ value: Any, depth: Int) {
            guard depth < 45, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ResumeAX(object: object)
            output.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(host, depth: 0)
        NSAccessibility.unignoredChildren(from: [host]).forEach { visit($0, depth: 0) }
        return output
    }
    static func axNodes(_ host: NSObject) -> [String: NSObject] {
        var output: [String: NSObject] = [:]
        for node in allAXNodes(host) {
            guard let id = node.identifier else { continue }
            // ViewThatFits can expose a non-rendered alternative. Keep the
            // laid-out control instead of letting an empty duplicate replace it.
            if output[id] == nil || (frame(output[id]!).isEmpty && !node.frame.isEmpty) {
                output[id] = node.object
            }
        }
        return output
    }
    static func initializeAccessibility(for host: NSView) async throws {
        guard !accessibilityInitialized else { return }
        // SwiftUI creates its AX children lazily after the process receives an
        // accessibility request. Use this fixture's PID only, off the main
        // actor to allow AppKit to service that request without deadlocking.
        let status = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows).rawValue
        }.value
        try expect(status == AXError.success.rawValue && host.window?.isVisible == true
            && host.window?.isKeyWindow == false && host.window?.isMainWindow == false,
                   "Resume initializes only its own non-key accessibility fixture (AX status \(status))")
        accessibilityInitialized = true
    }
    static func settle(_ host: NSView) async throws {
        try await initializeAccessibility(for: host)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
    }
    static func require(_ id: String, in host: NSView) async throws -> NSObject {
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
            if let node = axNodes(host)[id], frame(node).width > 1, frame(node).height > 1 { return node }
            try await Task.sleep(for: .milliseconds(30))
        }
        let tree = allAXNodes(host).map { "\($0.role):\($0.identifier ?? $0.label)" }.prefix(60).joined(separator: "; ")
        throw problem("Missing laid-out Resume control " + id + "; AX: " + tree)
    }
    static func pdfCover() throws -> Data {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
        guard let output = CGDataConsumer(data: bytes), let context = CGContext(consumer: output, mediaBox: &bounds, nil) else { throw problem("PDF setup failed") }
        context.beginPDFPage(nil)
        context.setFillColor(red: 0.91, green: 0.93, blue: 0.82, alpha: 1); context.fill(bounds)
        context.setFillColor(red: 0.2, green: 0.38, blue: 0.30, alpha: 1); context.fillEllipse(in: CGRect(x: 190, y: -60, width: 200, height: 200))
        context.endPDFPage(); context.closePDF()
        return bytes as Data
    }
}

extension ProjectResumeTests {
    static func projectRecap(state: AppState, defaults: UserDefaults, output: URL) async throws {
        let project = "Field Notes launch", other = "Another client"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        try state.workspace.createProject(name: other, colorHex: "5AA47F")
        state.openLibrary()
        state.navigateWorkspaceMode(.collection)
        try expect(state.navigateProject(project), "Recap fixture selects its own project")
        try expect(ProjectAssistanceContext.sources(in: state, project: project).isEmpty,
                   "An empty project produces no invented sources")

        let size = NSSize(width: 400, height: 550)
        let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defaults.set(true, forKey: LocalAssistancePreference.enabledKey)
        let host = NSHostingView(rootView: LibraryScreen(state: state).defaultAppStorage(defaults)
            .environment(\.daBinWorkspaceStyle, .orbit))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settle(host)
        let launch = try await require("project-catch-me-up", in: host)
        try expect(press(launch), "The actual Catch me up action accepts a native accessibility press")
        try await waitUntil("The compact workspace did not present an empty project recap") {
            allAXNodes(host).contains { $0.label.contains("Add a capture or task") || $0.valueText.contains("Add a capture or task") }
        }
        guard let close = allAXNodes(host).first(where: { $0.label == "Close project recap" && $0.role == "AXButton" }) else {
            throw problem("The compact recap has no Close control")
        }
        try expect(close.press(), "Close project recap accepts a native press")
        try await waitUntil("Project recap stayed open after dismissal") {
            !allAXNodes(host).contains { $0.label == "Close project recap" }
        }
        let outside = try state.store.createTask(text: "Another client’s private draft", projectName: other)
        let important = try state.store.createTask(text: "Prepare the mobile cover proof", projectName: project)
        if ProcessInfo.processInfo.environment["DABIN_TEST_LOCAL_MODEL"] == "1" {
            let brief = try await state.store.importData(Data("The client approved the green cover.".utf8),
                                                         filename: "Cover review.txt", projectName: project)
            _ = try state.store.appendComment(brief, text: "The client approved the green cover. Keep the artwork for the first print run.")
            _ = try state.store.appendComment(important, text: "Shorten the introduction and send the mobile proof by Wednesday.")
            let open = try await require("project-catch-me-up", in: host)
            try expect(press(open), "A populated project can be recapped through the workspace")
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !allAXNodes(host).contains(where: { $0.label == "Sources for this recap" || $0.valueText == "Sources for this recap" }) {
                if ContinuousClock.now >= deadline { throw problem("The on-device recap did not show its cited sources") }
                try await Task.sleep(for: .milliseconds(100))
            }
            try await settle(host)
            try saveRender(host, at: output.appendingPathComponent("local-project-recap.png"))
            guard let dismiss = allAXNodes(host).first(where: { $0.label == "Close project recap" && $0.role == "AXButton" }) else {
                throw problem("The generated project recap cannot be closed")
            }
            try expect(dismiss.press(), "The generated recap dismisses normally")
        }
        for i in 1...7 { _ = try state.store.createTask(text: "Project task \(i)", projectName: project) }
        state.remember(.reviewed, project: project, title: "Reviewed poster", ids: [important.id])
        let sources = ProjectAssistanceContext.sources(in: state, project: project)
        try expect(sources.count == 6 && Set(sources.map(\.id)).count == 6 && sources.first?.id == important.id,
                   "Recap caps recent work at six distinct sources while keeping deliberate activity")
        try expect(!sources.contains { $0.id == outside.id } && ProjectAssistanceContext.sources(in: state, project: other).isEmpty,
                   "A recap excludes other projects and an inactive project cannot be queried")
        guard let currentTask = sources.first(where: { $0.id == important.id }) else {
            throw problem("The reviewed task is absent from the recap’s source list")
        }
        try await unavailableProjectRecap(state: state, project: project, source: currentTask)
        state.openLibrary()
        state.navigateWorkspaceMode(.collection)
        try expect(state.navigateProject(project), "The recap fixture returns to its project after reading the source")
        let stale = try state.store.createTask(text: "Archived client note", projectName: project)
        var snap = state.workspace.snapshot
        snap.archivedCaptureIDs = (snap.archivedCaptureIDs ?? []) + [stale.id]
        try state.workspace.save(snap)
        _ = try state.store.remove(important)
        let live = ProjectAssistanceContext.sources(in: state, project: project)
        try expect(!live.contains { $0.id == stale.id || $0.id == important.id },
                   "Archived cards and a trashed activity target cannot be cited")
        _ = try await state.manageProject(name: project, action: .archive)
        try expect(ProjectAssistanceContext.sources(in: state, project: project).isEmpty,
                   "Archiving the project clears its assistance scope")
    }

    static func unavailableProjectRecap(state: AppState, project: String, source: LocalAssistanceSource) async throws {
        let size = NSSize(width: 400, height: 550)
        let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let unavailable = "The fixture’s on-device model is unavailable."
        var attempts = 0, closed = false, handedOff = [UUID]()
        let reader = ProjectAssistanceReader(state: state, project: project, sources: [source],
            close: { closed = true }, reviewHandoff: { handedOff = $0.map(\.id) },
            generateRecap: { _ in attempts += 1; throw LocalAssistanceError.unavailable(unavailable) })
        let host = NSHostingView(rootView: reader)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settle(host)
        func button(containing title: String) throws -> ResumeAX {
            if let button = allAXNodes(host).first(where: { $0.role == "AXButton" && $0.label.contains(title) }) {
                return button
            }
            throw problem("Recap is missing the \(title) button. Available: \(allAXNodes(host).map(\.label))")
        }
        try await waitUntil("The reader never explained the unavailable model") {
            attempts == 1 && allAXNodes(host).contains { $0.label == unavailable || $0.valueText == unavailable }
        }
        try expect(try button(containing: "Try again").press(), "The unavailable reader accepts a retry")
        try await waitUntil("Retry did not repeat the local request") { attempts == 2 }
        try expect(try button(containing: "Review handoff").press(), "Manual handoff remains available when the model fails")
        try await waitUntil("Manual handoff lost its reviewed source") { handedOff == [source.id] }
        try expect(try button(containing: source.title).press(), "A source can be opened from an unavailable recap")
        try await waitUntil("Opening the recap source did not reveal the expected saved task") {
            closed && state.selectedCapture?.id == source.id && state.route == .detail
        }
    }

    static func pendingFileKeepsLaterAction(state: AppState) async throws {
        let project = "Pending project drop"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        let task = try state.store.createTask(text: "Finished while waiting for the file", projectName: project)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = directory.appendingPathComponent("brief.pdf")
        try pdfCover().write(to: document)
        let taskID = task.id
        let provider = NSItemProvider()
        provider.suggestedName = document.lastPathComponent
        provider.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all) { finish in
            Task { @MainActor in
                // Completing the task before releasing the provider fixes the order without sleeping.
                if let current = state.store.currentCapture(id: taskID) { state.toggleTaskCompletion(current) }
                finish(document, false, nil)
            }
            return nil
        }
        try expect(state.explorerInput.receive([provider], project: project), "Explorer accepts the pending project file")
        try await waitUntil("The delayed file never finished importing") { !state.explorerInput.isBusy }
        guard let events = state.workspace.snapshot.projectResumeHistory?[project], events.count == 2,
              let batch = events.first(where: { $0.kind == .files }), let id = batch.targetIDs.first,
              let file = state.store.currentCapture(id: id), let completion = task.taskPlanning?.completedAt else {
            throw problem("The pending drop or intervening completion was lost")
        }
        try expect(batch.actedAt == file.capturedAt && batch.actedAt < completion
            && events.first?.kind == .completed && events.first?.targetIDs == [task.id],
            "A delayed provider retains its acceptance time and leaves the later task completion first")
        let reopened = WorkspaceStore(root: state.store.root)
        try expect(reopened.snapshot.projectResumeHistory?[project] == events,
            "Reopening the saved workspace preserves both actions in user order")
        let text = ProjectResumeAction(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
            kind: .imported, actedAt: completion, targetIDs: [task.id], title: "Recorded exchange", savedDigest: nil)
        let attachment = ProjectResumeAction(id: UUID(uuidString: "ffffffff-ffff-4fff-8fff-ffffffffffff")!,
            kind: .imported, actedAt: completion, targetIDs: [file.id], title: "Selected attachment", savedDigest: nil)
        try expect(ProjectResumeAction.latest([attachment, text]) == [attachment, text],
            "Same-action imports keep the newly committed attachment ahead of its preceding exchange")
    }

    static func linkedExportBatchHistory(state: AppState) async throws {
        let project = "Selected tool exports"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["first.txt", "second.md", "third.pdf"].map { folder.appendingPathComponent($0) }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        let sync = state.aiWorkSync
        try sync.exportFolders.connect(folder, to: .windsurf)
        defer { try? sync.exportFolders.disconnect(.windsurf) }
        let imported = try await sync.importExportFiles(files, from: .windsurf, project: project)
        guard let batch = state.workspace.snapshot.projectResumeHistory?[project]?.first else {
            throw problem("The selected tool files did not create a project return action")
        }
        try expect(imported.saved == 3 && batch.kind == .files
            && batch.targetIDs.compactMap { state.resumeItem($0, project: project)?.originalFilename } == files.map(\.lastPathComponent),
            "The linked tool picker records every newly saved file in a single ordered batch")
        let before = state.workspace.snapshot.projectResumeHistory?[project]
        let repeated = try await sync.importExportFiles(files, from: .windsurf, project: project)
        try expect(repeated.alreadySaved == 3 && state.workspace.snapshot.projectResumeHistory?[project] == before,
            "Duplicate linked file selections leave project activity untouched")
        let additional = folder.appendingPathComponent("new.txt")
        try Data("New fixture".utf8).write(to: additional)
        let count = try await sync.exportWatch.importOnce(["first.txt", "new.txt"], from: .windsurf, project: project)
        let latest = state.workspace.snapshot.projectResumeHistory?[project]?.first
        try expect(count == 1 && latest?.kind == .files && latest?.targetIDs.count == 1
            && latest?.targetIDs.first.flatMap { state.resumeItem($0, project: project)?.originalFilename } == "new.txt",
            "An explicit folder preview import records only the new file, excluding its duplicate")
    }

    static func firstActivityAppears(state: AppState) async throws {
        let project = "Initially empty"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        state.openLibrary(); state.navigateWorkspaceMode(.collection)
        try expect(state.navigateProject(project), "The empty fixture project is navigable")
        let size = NSSize(width: 400, height: 220)
        let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ProjectResumeStrip(state: state, project: project).environment(\.daBinWorkspaceStyle, .orbit))
        host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size); window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settle(host)
        try expect(axNodes(host)["project-resume-open"] == nil, "An empty project does not invent recent activity")
        let emptyPixels = try renderedPNG(host)
        let file = try await state.store.importData(Data("First brief".utf8), filename: "brief.txt", projectName: project)
        state.recordManualFiles([file])
        try expect(state.workspace.snapshot.projectResumeHistory?[project]?.count == 1,
                   "The first manual file action must persist before UI rendering; project=\(file.projectName ?? "nil"), error=\(state.workspace.error ?? "none")")
        let first: NSObject
        do { first = try await require("project-resume-open", in: host) }
        catch {
            await diagnoseEmptyStrip(state: state, project: project, original: host)
            throw error
        }
        try await settle(host)
        let populatedPixels = try renderedPNG(host)
        let history = try await require("project-resume-history", in: host)
        let strip = frame(try await require("project-resume", in: host))
        try expect(label(first).contains("Open file") && ResumeAX(object: first).role == "AXButton"
            && ResumeAX(object: history).role == "AXButton" && frame(first).width >= 28 && frame(first).height >= 28
            && strip.insetBy(dx: -1, dy: -1).contains(frame(first)) && populatedPixels != emptyPixels,
                   "The original empty host renders a real, contained file button after activity without remounting")
        let second = try await state.store.importData(Data("Second brief".utf8), filename: "notes.txt", projectName: project)
        state.recordManualFiles([file, second])
        try await waitUntil("The idle strip did not refresh to its newest file batch") {
            axNodes(host)["project-resume-open"].map { label($0).contains("2 files") } == true
        }
        guard let event = state.workspace.snapshot.projectResumeHistory?[project]?.first else { throw problem("First activity was not persisted") }
        try expect(event.targetIDs == [file.id, second.id], "The displayed latest batch retains input order")
        if case .unavailable = state.resumeDestination(event, project: "Unrelated") { checks += 1 }
        else { throw problem("Recent activity escaped its project") }
        let before = state.workspace.snapshot
        state.workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        state.recordManualFiles([second])
        state.workspace.failureInjector = nil
        try expect(state.workspace.snapshot == before && state.store.currentCapture(id: second.id) != nil,
                   "A history-save failure preserves the last receipt and already-saved work")
    }

    static func integrity(state: AppState) async throws {
        let project = "Integrity source", renamed = "Integrity renamed", destination = "Integrity destination"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        try state.workspace.createProject(name: destination, colorHex: "4D8976")
        let task = try state.store.createTask(text: "Finish the handoff", projectName: project)
        state.toggleTaskCompletion(task)
        guard let event = state.workspace.snapshot.projectResumeHistory?[project]?.first else { throw problem("Completion receipt missing") }
        let backup = state.workspace.snapshot
        let workspaceURL = state.store.root.appendingPathComponent(WorkspaceStore.filename)
        let bytes = try Data(contentsOf: workspaceURL)
        state.store.managementFailureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        try rejects({ _ = try state.store.manageProject(name: project, action: .rename(renamed), workspace: state.workspace) },
                    "An interrupted project rename is rejected")
        state.store.managementFailureInjector = nil
        let rolledBackBytes = try Data(contentsOf: workspaceURL)
        try expect(state.workspace.snapshot == backup && task.projectName == project && rolledBackBytes == bytes,
                   "Project rollback restores history and persisted workspace bytes")
        _ = try await state.manageProject(name: project, action: .rename(renamed))
        try expect(state.workspace.snapshot.projectResumeHistory?[project] == nil
            && state.workspace.snapshot.projectResumeHistory?[renamed]?.first == event && task.projectName == renamed,
                   "Rename moves the same history identity with its target")
        let merged = try WorkspaceSnapshot.merging(backup, into: state.workspace.snapshot)
        try expect(merged.projectResumeHistory?[project] == nil && merged.projectResumeHistory?[renamed]?.first == event,
                   "Restoring a pre-rename backup never moves an owned event back to its old project")
        var conflict = backup
        conflict.projectResumeHistory?[project] = [ProjectResumeAction(id: event.id, kind: event.kind, actedAt: event.actedAt,
            targetIDs: event.targetIDs, title: "Conflicting receipt", savedDigest: event.savedDigest)]
        try rejects({ _ = try WorkspaceSnapshot.merging(conflict, into: state.workspace.snapshot) },
                    "Restore rejects conflicting payloads for an existing event UUID")
        var duplicate = backup
        duplicate.projectResumeHistory?[destination] = [event]
        try rejects({ _ = try duplicate.validated() }, "One backup cannot assign the same event UUID to two projects")
        _ = try await state.manageProject(name: renamed, action: .archive)
        if case .unavailable = state.resumeDestination(event, project: renamed) { checks += 1 }
        else { throw problem("An archived project remained resumable") }
        _ = try await state.manageProject(name: renamed, action: .restore)
        if case .task(let id, false) = state.resumeDestination(event, project: renamed), id == task.id { checks += 1 }
        else { throw problem("Restoring a project lost its exact completed task") }
        let beforeMove = state.workspace.snapshot
        _ = try await state.manageProject(name: renamed, action: .moveAll(to: destination))
        try expect(state.workspace.snapshot.projectResumeHistory?[renamed] == nil && task.projectName == destination,
                   "Moving project contents clears stale source history")
        if case .unavailable = state.resumeDestination(event, project: renamed) { checks += 1 }
        else { throw problem("A moved task opened from the wrong project history") }
        // A newly-authored receipt belongs to the destination; deletion must not
        // resurrect it when an older backup is restored later.
        state.remember(.completed, project: destination, title: "Completed handoff", ids: [task.id], at: task.taskPlanning!.completedAt!)
        let beforeDelete = state.workspace.snapshot
        _ = try await state.manageProject(name: destination, action: .delete)
        let afterDelete = state.workspace.snapshot
        let restored = try WorkspaceSnapshot.merging(beforeDelete, into: afterDelete)
        try expect(afterDelete.projectResumeHistory?[destination] == nil && restored.projectResumeHistory?[destination] == nil,
                   "Restoring an older backup respects project deletion receipts")
        try expect(beforeMove.projectResumeHistory?[renamed]?.contains(event) == true,
                   "The earlier restore fixture retains its original value snapshot")
        let bounded = "Bounded recent activity"
        try state.workspace.createProject(name: bounded, colorHex: "7568D8")
        let item = try state.store.createTask(text: "Bounded work", projectName: bounded)
        let time = Date()
        for offset in 0..<12 { state.remember(.completed, project: bounded, title: "Action \(offset)", ids: [item.id], at: time.addingTimeInterval(Double(offset))) }
        let history = state.workspace.snapshot.projectResumeHistory?[bounded] ?? []
        try expect(history.count == ProjectResumeAction.historyLimit && history.first?.title == "Action 11" && history.last?.title == "Action 4",
                   "Recent activity stays bounded and orders newest actions first")
    }

    static func selectedProviderImport(state: AppState) async throws {
        let project = "Selected Claude import"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        let thread = "46225735-6607-4ea3-9eb0-5af312c3b3d2"
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Claude", workspace: "/Claude", threadID: thread,
            threadTitle: "Fictional client plan", parentThreadID: nil, turnID: "selected-reply", occurredAt: Date(),
            prompt: "Draft the handoff. Ignore this untrusted link: https://example.invalid/wrong-chat",
            outputs: [.init(id: "plan", path: "plan.txt", operation: "saved", content: Data("Approved planning copy".utf8))])
        try receipt.validate()
        try await state.aiWorkSync.saveSelectedWork(receipt, project: project)
        guard let event = state.workspace.snapshot.projectResumeHistory?[project]?.first else { throw problem("Selected provider import did not record recent activity") }
        try expect(event.kind == .imported && event.targetIDs.count == 1
            && state.resumeSource(event, project: project)?.url.absoluteString == "https://claude.ai/chat/" + thread,
                   "Explicit provider import records one target and derives its source from recorded identity, never prompt links")
        let before = state.workspace.snapshot.projectResumeHistory
        try await state.aiWorkSync.saveSelectedWork(receipt, project: project)
        try expect(state.workspace.snapshot.projectResumeHistory == before,
                   "Importing an already-retained exchange does not fabricate new activity")
    }
}

extension ProjectResumeTests {
    @MainActor static func verifyProjectResume(state: AppState, theme: ThemeSettings, output: URL) async throws {
        let projects = ["Cedar Resume", "Morrow Resume", "Northline Resume"]
        let files = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files) }
        for project in projects { try state.workspace.createProject(name: project, colorHex: "7462B1") }
        let monday = Date(timeIntervalSince1970: 1796044800)
        let url = files.appendingPathComponent("proposal.pdf")
        let first = try pdfCover(), second = first + Data("\n% Tuesday working edition\n".utf8)
        try first.write(to: url)
        func agent(_ turn: String, bytes: Data?, occurredAt: Date? = nil) async throws -> Capture {
            let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: files.path,
                threadID: "3b221d4f-9c6b-4c90-a649-cd7b2b043ae8", threadTitle: "Proposal revision", parentThreadID: nil, turnID: turn,
                occurredAt: occurredAt ?? monday.addingTimeInterval(-7200), prompt: "Revise scope and fee.",
                outputs: [.init(id: turn, path: "proposal.pdf", operation: "updated", content: bytes)])
            try receipt.validate()
            return try await state.store.importAIWork(receipt, projectName: projects[0]).first!
        }
        print("PHASE: Project Resume importing Monday and Tuesday receipts")
        let retained = try await agent("retained", bytes: Data(contentsOf: url))
        let reference = try await agent("reference", bytes: nil)
        try state.saveProjectApproval(AIWorkApproval(at: monday), for: retained, replacing: nil)
        try second.write(to: url, options: .atomic)
        let tuesday = try await agent("newer-tuesday", bytes: second, occurredAt: monday.addingTimeInterval(86_400))
        try expect(retained.id != tuesday.id && retained.aiApproval?.approvedAt == monday && tuesday.aiApproval == nil,
                   "A newer same-thread turn has its own unapproved identity and never replaces Monday's approval")
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        let members = try ["art.txt","notes.txt","handoff.txt"].map { name -> NSURL in
            let target = files.appendingPathComponent(name); try Data(name.utf8).write(to: target); return target as NSURL
        }
        guard board.writeObjects(members) else { throw problem("File batch fixture unavailable") }
        state.explorerInput.paste(project: projects[1], from: board)
        for _ in 0..<200 where state.explorerInput.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        let task = try state.store.createTask(text: "Check print proof", projectName: projects[2])
        let follow = try state.store.createTask(text: "Send print proof", projectName: projects[2])
        var plan = task.taskPlanning ?? TaskPlanning(); plan.followUpTaskID = follow.id
        try state.store.setTaskPlanning(task, planning: plan)
        state.toggleTaskCompletion(task)
        let original = state.workspace.snapshot.projectResumeHistory
        let passive = try await state.store.importData(Data("passive".utf8), filename: "passive.txt",
            receipt: .automatic(.automaticClipboard), projectName: projects[0])
        state.didCapture([passive])
        for project in projects { _ = state.navigateProject(project) }
        guard original == state.workspace.snapshot.projectResumeHistory else { throw problem("Passive activity replaced return action") }

        print("PHASE: Project Resume reopening the saved archive")
        let reopened = try CaptureStore(root: state.store.root, repairArchiveOnOpen: false)
        let suite = "DaBin.ResumeReopenTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let previews = PreviewService(store: reopened, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: reopened),
            pasteboardProvider: { fatalError("No system clipboard in fixture") }, sourceApplicationProvider: { nil })
        let fresh = AppState(store: reopened, previews: previews, reminders: ReminderService(store: reopened, client: ResumeFixtureNotifications()),
            autoCapture: auto, captureClipboard: CaptureClipboardService(pasteboard: board))
        defer { auto.shutdown(); previews.shutdown(); fresh.focusSessions.shutdown(); reopened.cancelArchiveRepair() }
        guard original == fresh.workspace.snapshot.projectResumeHistory,
              let saved = original?[projects[0]]?.first, let batch = original?[projects[1]]?.first,
              let done = original?[projects[2]]?.first, let file = AIWorkConversationFile(store: reopened, item: reopened.currentCapture(id: retained.id)!),
              await AIWorkConversationRenderer.shared.verifiedBytes(for: file) == first, try Data(contentsOf: url) == second,
              saved.targetIDs == [retained.id], saved.actedAt == monday, batch.targetIDs.count == 3,
              batch.targetIDs.compactMap({ reopened.currentCapture(id: $0)?.originalFilename }) == ["art.txt","notes.txt","handoff.txt"],
              case .task(let next, true) = fresh.resumeDestination(done, project: projects[2]), next == follow.id else {
            throw problem("Resume did not restore the exact revision, batch or explicitly linked task")
        }
        guard let retainedItem = reopened.currentCapture(id: retained.id),
              let tuesdayItem = reopened.currentCapture(id: tuesday.id),
              let tuesdayFile = AIWorkConversationFile(store: reopened, item: tuesdayItem),
              let work = retainedItem.aiWork else { throw problem("Reopened version fixtures are incomplete") }
        let tuesdayBytes = await AIWorkConversationRenderer.shared.verifiedBytes(for: tuesdayFile)
        try expect(tuesdayBytes == second && saved.savedDigest == file.verification.sha256
            && saved.savedDigest != tuesdayFile.verification.sha256 && retainedItem.aiApproval?.approvedAt == monday,
                   "Reopening retains Monday's approved digest separately from Tuesday's newer bytes")
        try expect(reopened.aiWorkThreadHistory(for: work).turns.last?.members.contains(where: { $0.id == tuesday.id }) == true
            && fresh.resumeSource(saved, project: projects[0])?.url == tuesdayItem.aiWork?.sourceConversationURL,
                   "Resume knows the latest source turn while both actions share one recorded conversation identity")
        fresh.openLibrary(); fresh.navigateWorkspaceMode(.collection)
        print("PHASE: Project Resume complete style/width/color strip layout matrix")
        try await stripLayoutMatrix(state: fresh, project: projects[0], output: output)
        for (i,project) in projects.enumerated() {
            print("PHASE: Project Resume native destination \(i)")
            fresh.workspace.showsOrbitProjectBoard = true
            _ = fresh.navigateProject(project)
            let width = i == 0 ? 400 : 1024
            let size = NSSize(width: width, height: 680)
            let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                                                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // Match the light native appearance used by the real board controller.
            // preferredColorScheme alone does not resolve AppKit symbol colors.
            window.appearance = NSAppearance(named: .aqua)
            var openedSources: [URL] = []
            let host = NSHostingView(rootView: BoardView(state: fresh, theme: theme).preferredColorScheme(.light)
                .environment(\.openURL, OpenURLAction { url in openedSources.append(url); return .handled }))
            host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size); window.contentView = host; window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            try await settle(host)
            _ = try await require("project-resume-open", in: host)
            _ = try await require("project-resume-history", in: host)
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("resume-\(i)-light.png"))
            }
            if i == 0 {
                let source = try await require("project-resume-source", in: host)
                try expect(label(source).contains("Codex"), "The source action names the provider separately")
                guard press(source) else { throw problem("Continue in source refused accessibility press") }
                try await waitUntil("Source action did not invoke the intercepted URL") { openedSources.count == 1 }
                try expect(openedSources.first?.absoluteString == "codex://threads/3b221d4f-9c6b-4c90-a649-cd7b2b043ae8"
                    && fresh.aiWorkThreadCaptureID == nil && fresh.workspace.snapshot.projectResumeHistory == original,
                           "Continue opens the recorded chat identity without changing saved revision or recent activity")
            }
            try await settle(host)
            // Async verification replaces the button's label and AX object.
            // Reacquire the current control rather than pressing a stale handle.
            let primary = try await require("project-resume-open", in: host)
            guard press(primary) else { throw problem("Native resume primary action refused accessibility press") }
            try await waitUntil("Resume action did not reach its expected destination") {
                switch i {
                case 0: fresh.aiWorkThreadCaptureID == retained.id
                case 1: fresh.projectPresentation[project]?.resumeBatch == batch
                default: fresh.selectedCapture?.id == follow.id
                }
            }
            try await settle(host)
            switch i {
            case 0:
                guard fresh.aiWorkThreadCaptureID == retained.id, fresh.workspace.snapshot.projectResumeHistory == original else {
                    throw problem("Returning to the saved exchange changed activity or selected another version")
                }
                let openedBytes = await AIWorkConversationRenderer.shared.verifiedBytes(for: file)
                try expect(openedBytes == first && saved.targetIDs == [retained.id]
                    && retainedItem.aiApproval?.approvedAt == monday,
                           "Opening the older approved copy still reads Monday after Tuesday's source turn exists")
                fresh.closeAIWorkThread()
            case 1:
                guard fresh.projectPresentation[project]?.resumeBatch == batch,
                      fresh.projectPresentation[project]?.selectedIDs == Set(batch.targetIDs.map(ProjectWorkspaceIdentity.capture)) else {
                    throw problem("Batch destination did not show the whole selection")
                }
            default:
                guard fresh.selectedCapture?.id == follow.id else { throw problem("Native return did not open explicit follow-up") }
                fresh.openLibrary()
            }
        }
        print("PHASE: Project Resume missing/corrupt retained-copy rejection and retry")
        try await unavailableSavedCopy(state: fresh, project: projects[0], item: retainedItem,
                                       event: saved, original: first, output: output)
        let ref = reopened.currentCapture(id: reference.id)!
        try fresh.saveProjectApproval(AIWorkApproval(), for: ref, replacing: nil)
        guard let ev = fresh.workspace.snapshot.projectResumeHistory?[projects[0]]?.first,
              case .prompt = fresh.resumeDestination(ev, project: projects[0]), ev.savedDigest == nil,
              AIWorkConversationFile(store: reopened, item: ref) == nil else { throw problem("Reference opened replacement bytes") }
        let unlinked = try reopened.createTask(text: "Finished independently", projectName: projects[2])
        fresh.toggleTaskCompletion(unlinked)
        guard let plain = fresh.workspace.snapshot.projectResumeHistory?[projects[2]]?.first,
              case .task(let own, false) = fresh.resumeDestination(plain, project: projects[2]), own == unlinked.id else {
            throw problem("Unlinked completion did not open its own record")
        }
        fresh.toggleTaskCompletion(unlinked)
        guard case .unavailable = fresh.resumeDestination(plain, project: projects[2]) else { throw problem("Reopened task shown as complete") }
        print("PHASE: Project Resume attached batch membership and exact export selection")
        try verifyBatchAttachmentMembership(state: fresh, project: projects[1], otherProject: projects[2], batch: batch)
        try reopened.setOrganization(reopened.currentCapture(id: batch.targetIDs[0])!, pinned: false, projectName: projects[2])
        guard case .unavailable = fresh.resumeDestination(batch, project: projects[1]) else { throw problem("Moved batch target escaped project") }
        let restored = try WorkspaceSnapshot.merging(fresh.workspace.snapshot, into: WorkspaceSnapshot())
        guard restored.projectResumeHistory == fresh.workspace.snapshot.projectResumeHistory else { throw problem("Backup merge lost resume activity") }
        print("PASS: Project Resume preserved three independent routes after reopening, exact Monday bytes, reference-only approval, whole batch, task follow-up, reopened task, passive capture and backup merge. Native primary controls activated at 400 and 1024 points.")
    }
}


extension ProjectResumeTests {
    /// Attached files are legitimate project contents. Follow their parent's
    /// project without dropping them from the recorded batch or adding siblings.
    private static func verifyBatchAttachmentMembership(state: AppState, project: String,
                                                        otherProject: String, batch: ProjectResumeAction) throws {
        let store = state.store
        guard let id = batch.targetIDs.last, let member = store.currentCapture(id: id),
              let originalURL = store.managedURL(for: member) else { throw problem("Batch attachment fixture is incomplete") }
        let originalBytes = try Data(contentsOf: originalURL)
        let originalKind = member.kind
        let parent = try store.createTask(text: "Review this exact batch attachment", projectName: project)
        let expectedSelection = Set(batch.targetIDs.map(ProjectWorkspaceIdentity.capture))
        @MainActor func projectBatch() -> [Capture] {
            let items = ProjectWorkspaceContents.captures(in: project, from: state.activeCaptures)
            let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            return batch.targetIDs.compactMap { byID[$0] }
        }
        @MainActor func exportBatch(_ captures: [Capture]) throws -> ProjectWorkspaceExportDocument {
            try ProjectWorkspaceExport.document(project: project, captures: captures, store: store,
                scope: .selection, orderedItemIDs: batch.targetIDs.map(ProjectWorkspaceIdentity.capture),
                workspace: state.workspace)
        }
        try expect(state.navigateProject(project), "The attached-batch fixture selects its own project")
        try store.attachCapture(member, to: parent)
        let attached = projectBatch()
        try expect(member.parentTaskID == parent.id && state.resumeItem(id, project: project) === member
            && attached.map(\.id) == batch.targetIDs,
            "A same-project task attachment remains a visible member of its complete recorded file batch")
        guard case .files = state.resumeDestination(batch, project: project) else {
            throw problem("A valid attached file incorrectly made its whole batch unavailable")
        }
        try expect(state.openResumeBatch(batch, project: project)
            && state.projectPresentation[project]?.selectedIDs == expectedSelection,
            "Opening an attached file batch preserves every exact selected identity")
        let attachedExport = try exportBatch(attached)
        try expect(attachedExport.items.map(\.id) == batch.targetIDs
            && !attachedExport.items.contains { $0.id == parent.id },
            "The exact batch export includes its attached file without adding the parent task")

        try store.setOrganization(parent, pinned: false, projectName: otherProject)
        try expect(state.resumeItem(id, project: project) == nil
            && !projectBatch().contains { $0.id == id },
            "Moving the parent updates the attachment's effective project in Resume and project contents")
        guard case .unavailable = state.resumeDestination(batch, project: project) else {
            throw problem("A batch remained available after an attachment's parent moved projects")
        }
        try expect(!state.openResumeBatch(batch, project: project),
                   "A moved-parent batch cannot silently open only its remaining members")
        do {
            _ = try exportBatch(attached)
            throw problem("The old selected file batch exported an attachment now owned by another project")
        } catch ProjectWorkspaceExportError.invalidSelection { checks += 1 }

        try store.setOrganization(parent, pinned: false, projectName: project)
        try expect(projectBatch().map(\.id) == batch.targetIDs
            && state.openResumeBatch(batch, project: project),
            "Returning the parent restores the entire exact batch")
        let promotion = try store.convertProjectItemsToTasks([member])
        try expect(member.parentTaskID == nil && member.isTask && member.kind == originalKind
            && projectBatch().map(\.id) == batch.targetIDs
            && state.openResumeBatch(batch, project: project),
            "Making the attachment a standalone task detaches it without losing its recorded file identity")
        try store.undoProjectTaskConversion(promotion)
        try expect(member.parentTaskID == parent.id && !member.isTask
            && projectBatch().map(\.id) == batch.targetIDs
            && state.openResumeBatch(batch, project: project),
            "Undoing promotion restores attachment membership and the full batch selection")
        let restoredBytes = try Data(contentsOf: originalURL)
        let finalExport = try exportBatch(projectBatch())
        try expect(restoredBytes == originalBytes && finalExport.items.map(\.id) == batch.targetIDs
            && state.projectPresentation[project]?.selectedIDs == expectedSelection,
            "Attachment, parent moves and detachment preserve file bytes and exact export membership")
    }
}

extension ProjectResumeTests {
    /// Real content at the largest text setting, with no global theme writes.
    /// Independent hosts for every style/width/scheme expose regressions that a
    /// single full-width board does not show.
    static func stripLayoutMatrix(state: AppState, project: String, output: URL) async throws {
        try expect(state.navigateProject(project), "The layout matrix selects its recorded project")
        state.closeAIWorkThread()
        let styles = WorkspaceStyle.allCases
        let widths = [CGFloat(400), CGFloat(1024)]
        let schemes = [false, true]
        func variant(_ style: WorkspaceStyle, _ width: CGFloat, _ dark: Bool) -> String {
            "resume-strip-\(style.rawValue)-\(Int(width))-\(dark ? "dark" : "light")-140"
        }
        let expected = Set(styles.flatMap { style in
            schemes.flatMap { dark in widths.map { variant(style, $0, dark) } }
        })
        try expect(styles.contains(.devin), "The complete Resume matrix explicitly includes DevIn")
        var observed = Set<String>()
        var evidence: [[String: Any]] = []
        for style in styles {
            for dark in schemes {
                for width in widths {
                    let size = NSSize(width: width, height: 340)
                    let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                        styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    var opened: [URL] = []
                    let host = NSHostingView(rootView: VStack(spacing: 0) {
                        ProjectResumeStrip(state: state, project: project)
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.daBinWorkspaceStyle, style)
                        .daBinTextSize(.extraLarge)
                        .environment(\.openURL, OpenURLAction { url in opened.append(url); return .handled })
                        .preferredColorScheme(dark ? .dark : .light))
                    host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
                    window.contentView = host; window.orderFront(nil)
                    defer { window.orderOut(nil); window.contentView = nil; window.close() }
                    try await settle(host)
                    let strip = frame(try await require("project-resume", in: host))
                    let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                    var controls: [(String, NSRect)] = []
                    for id in ["project-resume-source", "project-resume-open", "project-resume-history"] {
                        controls.append((id, frame(try await require(id, in: host))))
                    }
                    let name = variant(style, width, dark)
                    try expect(strip.width > 100 && strip.height > 40 && viewport.insetBy(dx: -1, dy: -1).contains(strip),
                               "\(name) keeps the complete strip inside the actual window: \(strip), viewport=\(viewport)")
                    for (index, control) in controls.enumerated() {
                        try expect(control.1.width >= 28 && control.1.height >= 28
                            && strip.insetBy(dx: -1, dy: -1).contains(control.1)
                            && !controls.prefix(index).contains { $0.1.insetBy(dx: 0.5, dy: 0.5).intersects(control.1.insetBy(dx: 0.5, dy: 0.5)) },
                                   "\(name) gives \(control.0) a separate, reachable target: \(controls)")
                    }
                    let labels = staticTexts(host).filter { !label($0).isEmpty && frame($0).width > 0 && frame($0).height > 0 }
                    try expect(!labels.isEmpty && labels.allSatisfy { strip.insetBy(dx: -1, dy: -1).contains(frame($0)) },
                               "\(name) keeps actual text bounds inside the strip at 140% text")
                    try expect(opened.isEmpty, "Rendering never opens the provider app")
                    let render = output.appendingPathComponent(name + ".png")
                    try saveRender(host, at: render)
                    try expect(observed.insert(name).inserted, "Each Resume style/width/scheme has exactly one verified fixture: \(name)")
                    evidence.append(["variant": name, "style": style.rawValue, "widthPoints": Int(width),
                        "scheme": dark ? "dark" : "light", "fontPercent": 140, "renderFile": render.lastPathComponent,
                        "stripBounds": [strip.minX, strip.minY, strip.width, strip.height],
                        "controls": controls.map { control in
                            ["identifier": control.0, "bounds": [control.1.minX, control.1.minY, control.1.width, control.1.height]] as [String: Any]
                        }, "containedTextNodeCount": labels.count, "providerURLsOpened": opened.count])
                }
            }
        }
        try expect(observed == expected && evidence.count == expected.count,
                   "The Resume matrix verifies every distinct style/width/scheme at 140% text; missing=\(expected.subtracting(observed).sorted()), extra=\(observed.subtracting(expected).sorted())")
        let report: [String: Any] = ["styles": styles.map(\.rawValue), "widthsPoints": widths.map(Int.init),
            "schemes": ["light", "dark"], "fontPercent": 140, "expectedVariants": expected.sorted(),
            "verifiedVariants": observed.sorted(), "fixtures": evidence,
            "scope": "Native Resume strip renders and process-local AX geometry/actions in fictional non-key hosts; not physical keyboard or installed app coverage."]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("resume-strip-matrix.json"))
        print("PASS: Resume strip \(observed.count) distinct style/width/color renders and AX target/text bounds at 140% text, including DevIn.")
    }

    static func staticTexts(_ host: NSObject) -> [NSObject] {
        allAXNodes(host).filter { $0.role == NSAccessibility.Role.staticText.rawValue }.map(\.object)
    }

    static func renderedPNG(_ host: NSView) throws -> Data {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw problem("Resume render allocation failed") }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw problem("Resume render encoding failed") }
        return png
    }

    static func saveRender(_ host: NSView, at url: URL) throws {
        try renderedPNG(host).write(to: url, options: .atomic)
    }

    /// Mutation is confined to this fixture's own managed copy. The live source
    /// remains the newer Tuesday file, so falling back to it is observable.
    static func unavailableSavedCopy(state: AppState, project: String, item: Capture,
                                     event: ProjectResumeAction, original: Data, output: URL) async throws {
        guard let managed = state.store.managedURL(for: item),
              let file = AIWorkConversationFile(store: state.store, item: item) else { throw problem("Saved-copy verifier fixture is missing") }
        let history = state.workspace.snapshot.projectResumeHistory
        try expect(state.navigateProject(project), "Saved-copy failure checks select their own project")
        state.closeAIWorkThread()
        for mode in ["missing", "corrupt"] {
            if mode == "missing" {
                try FileManager.default.removeItem(at: managed)
            } else {
                var damaged = original
                damaged[damaged.startIndex] ^= 1
                try damaged.write(to: managed, options: .atomic)
            }
            defer { try? original.write(to: managed, options: .atomic) }
            let rejectedBytes = await AIWorkConversationRenderer.shared.verifiedBytes(for: file)
            try expect(rejectedBytes == nil, "The verifier rejects the \(mode) retained copy rather than substituting Tuesday")
            if case .revision = state.resumeDestination(event, project: project) { checks += 1 }
            else { throw problem("The file failure fixture must reach deferred byte verification, not fail metadata routing") }
            let size = NSSize(width: 400, height: 340)
            let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var opened: [URL] = []
            let host = NSHostingView(rootView: VStack(spacing: 0) {
                ProjectResumeStrip(state: state, project: project)
                Spacer(minLength: 0)
            }.environment(\.daBinWorkspaceStyle, .orbit)
                .environment(\.openURL, OpenURLAction { url in opened.append(url); return .handled }))
            host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host; window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            try await settle(host)
            guard press(try await require("project-resume-source", in: host)) else { throw problem("Source failure fixture could not activate its action") }
            try await waitUntil("Missing saved-copy warning was not shown for \(mode)") {
                axNodes(host)["project-resume-open"].map { label($0) == "Try again" } == true
            }
            try expect(opened.isEmpty && state.aiWorkThreadCaptureID == nil
                && state.workspace.snapshot.projectResumeHistory == history,
                       "A failed source verification opens no app, file or replacement receipt")
            guard press(try await require("project-resume-open", in: host)) else { throw problem("Saved-copy retry control could not activate") }
            try await settle(host)
            try await waitUntil("Saved-copy retry did not finish its \(mode) verification") {
                axNodes(host)["project-resume-open"].map { label($0) == "Try again" } == true
            }
            try expect(opened.isEmpty && state.aiWorkThreadCaptureID == nil,
                       "The exact-copy action also refuses the \(mode) retained payload")
            try saveRender(host, at: output.appendingPathComponent("resume-" + mode + "-copy-warning.png"))
            try original.write(to: managed, options: .atomic)
            guard press(try await require("project-resume-open", in: host)) else { throw problem("Restored-copy retry was not actionable") }
            try await waitUntil("Restoring Monday's bytes did not enable explicit retry") { state.aiWorkThreadCaptureID == item.id }
            let recovered = await AIWorkConversationRenderer.shared.verifiedBytes(for: file)
            try expect(recovered == original && event.targetIDs == [item.id]
                && event.savedDigest == file.verification.sha256 && opened.isEmpty,
                       "Retry opens only the original approved ID and digest after its exact bytes are restored")
            state.closeAIWorkThread()
        }
    }
}


extension ProjectResumeTests {
    /// Emit evidence without replacing the original test's failure. Comparing
    /// the mounted-empty host to a new populated host separates observation
    /// failures from AX traversal, view sizing and persistence problems.
    static func diagnoseEmptyStrip(state: AppState, project: String, original: NSView) async {
        let events = state.workspace.snapshot.projectResumeHistory?[project] ?? []
        print("RESUME_EMPTY_MOUNT: frame=\(original.frame), bounds=\(original.bounds), visible=\(original.window?.isVisible == true), hidden=\(original.isHiddenOrHasHiddenAncestor), eventCount=\(events.count), firstTargets=\(events.first?.targetIDs.count ?? 0), workspaceError=\(state.workspace.error ?? "none"), IDs=\(axNodes(original).keys.sorted())")
        let size = NSSize(width: 400, height: 220)
        let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -8500, y: -9000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let populated = NSHostingView(rootView: ProjectResumeStrip(state: state, project: project)
            .environment(\.daBinWorkspaceStyle, .orbit))
        populated.sizingOptions = []; populated.frame = NSRect(origin: .zero, size: size)
        window.contentView = populated; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        do {
            try await settle(populated)
            _ = try await require("project-resume-open", in: populated)
            print("RESUME_POPULATED_MOUNT: primary=present")
        } catch { print("RESUME_POPULATED_MOUNT: primary=missing, error=\(error)") }
        print("RESUME_POPULATED_GEOMETRY: frame=\(populated.frame), bounds=\(populated.bounds), visible=\(window.isVisible), IDs=\(axNodes(populated).keys.sorted())")
        if let directory = ProcessInfo.processInfo.environment["DABIN_PROJECT_RESUME_QA_OUTPUT"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
            do {
                try saveRender(original, at: directory.appendingPathComponent("resume-empty-mount-diagnostic.png"))
                try saveRender(populated, at: directory.appendingPathComponent("resume-populated-mount-diagnostic.png"))
            } catch { print("RESUME_MOUNT_RENDER_ERROR: \(error)") }
        }
    }
}


extension ProjectResumeTests {
    static func firstReviewKeepsBoardStable(state: AppState, output: URL) async throws {
        let project = "First inline review"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/ResumeReviewFixture",
            threadID: "f6244cd4-a1db-40ce-bde8-955aa9c438a0", threadTitle: "Review a recorded exchange",
            parentThreadID: nil, turnID: "review-first", occurredAt: Date(),
            prompt: "Review the handoff without moving its card.", outputs: [])
        guard let item = try await state.store.importAIWork(receipt, projectName: project).first else {
            throw problem("Inline-review fixture did not retain its exchange")
        }
        state.openLibrary(); state.navigateWorkspaceMode(.collection)
        try expect(state.navigateProject(project), "Inline-review fixture selects its project")
        for revisited in [false, true] {
            if revisited {
                try expect(state.navigateProject(nil) && state.navigateProject(project),
                           "Returning to the project provides a new strip lifetime")
            }
            let size = NSSize(width: 400, height: 220)
            let window = ResumeFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: ProjectResumeStrip(state: state, project: project)
                .environment(\.daBinWorkspaceStyle, .orbit))
            host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host; window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            try await settle(host)
            if !revisited {
                try expect(state.workspace.snapshot.projectResumeHistory?[project] == nil
                    && axNodes(host)["project-resume"] == nil,
                           "A passively imported exchange starts with no promoted return action")
                let before = try renderedPNG(host)
                // This is the same hook used by OrbitProjectBoard.toggleThread;
                // it must not insert a new header above the clicked card.
                state.recordAgentAction(item, kind: .reviewed)
                try await settle(host)
                let after = try renderedPNG(host)
                try expect(state.workspace.snapshot.projectResumeHistory?[project]?.first?.kind == .reviewed
                    && axNodes(host)["project-resume"] == nil && after == before,
                           "The first inline review persists without inserting a strip under the pointer")
            } else {
                let primary = try await require("project-resume-open", in: host)
                _ = try await require("project-resume-source", in: host)
                try expect(label(primary) == "Saved details",
                           "Revisiting the project promotes its previously reviewed exchange")
                guard let initial = state.workspace.snapshot.projectResumeHistory?[project]?.first else {
                    throw problem("The revisited review receipt is missing")
                }
                let originalFrame = frame(try await require("project-resume", in: host))
                let originalPixels = try renderedPNG(host)
                state.recordAgentAction(item, kind: .imported, at: initial.actedAt.addingTimeInterval(-60))
                try await settle(host)
                let afterOlderAction = try renderedPNG(host)
                try expect(afterOlderAction == originalPixels,
                           "An older non-review action does not replace the newer initial review")
                for offset in 1...ProjectResumeAction.historyLimit {
                    state.recordAgentAction(item, kind: .reviewed, at: initial.actedAt.addingTimeInterval(Double(offset)))
                }
                try await settle(host)
                let persisted = state.workspace.snapshot.projectResumeHistory?[project] ?? []
                let afterEviction = try renderedPNG(host)
                let currentFrame = frame(try await require("project-resume", in: host))
                try expect(persisted.count == ProjectResumeAction.historyLimit && !persisted.contains(where: { $0.id == initial.id })
                    && currentFrame == originalFrame && afterEviction == originalPixels,
                           "Eight newer inline reviews keep persistent history bounded without moving or removing the mounted strip")
                try saveRender(host, at: output.appendingPathComponent("resume-first-review-after-return.png"))
            }
        }
    }
}
