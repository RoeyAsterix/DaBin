import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class OrbitHeaderFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private final class OrbitHeaderNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main @MainActor
final class OrbitHeaderInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0

    private static func expect(_ condition: Bool, _ message: String) throws {
        checks += 1
        guard condition else { throw NSError(domain: "Orbit header QA", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func property(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private static func attribute(_ node: NSObject, _ key: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard node.responds(to: selector),
              (property(node, "accessibilityAttributeNames") as? [String])?.contains(key) == true else { return nil }
        return node.perform(selector, with: key as NSString)?.takeUnretainedValue()
    }

    private static func controls(in host: NSView) -> [String: NSObject] {
        var visited = Set<ObjectIdentifier>(), result = [String: NSObject]()
        func visit(_ element: Any) {
            guard let node = element as? NSObject, visited.insert(ObjectIdentifier(node)).inserted else { return }
            let id = (property(node, "accessibilityIdentifier") as? String) ?? (attribute(node, "AXIdentifier") as? String)
            if let id, result[id] == nil { result[id] = node }
            for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                for next in property(node, name) as? [Any] ?? [] { visit(next) }
            }
            for child in attribute(node, "AXChildren") as? [Any] ?? [] { visit(child) }
            if let view = node as? NSView { for child in view.subviews { visit(child) } }
        }
        visit(host)
        NSAccessibility.unignoredChildren(from: [host]).forEach(visit)
        return result
    }

    private static func frame(_ id: String, in elements: [String: NSObject]) throws -> CGRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard let node = elements[id], node.responds(to: selector) else {
            throw NSError(domain: "Orbit header QA", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing control \(id), available: \(elements.keys.sorted())"])
        }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(node.method(for: selector), to: Getter.self)(node, selector)
    }

    private static func press(_ id: String, in host: NSView) throws {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        let node = controls(in: host)[id]
        try expect(node?.responds(to: selector) == true, "A native action is available on \(id)")
        guard let node else { return }
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        let handled = unsafeBitCast(node.method(for: selector), to: Press.self)(node, selector)
        try expect(handled, "AppKit handled the action on \(id)")
    }

    private static func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
    }

    private static func writeSnapshot(of host: NSView, to url: URL) throws {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url, options: .atomic)
    }

    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = OrbitHeaderInteractionTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await Self.run()
                result = 0
                print("COMPLETE: OrbitHeaderInteractionTests finished every fixture and cleanup")
            }
            catch { fputs("Orbit header QA failed: \(error)\n", stderr) }
            NSApp.stop(nil)
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: false)
            }
        }
    }

    private static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DaBinOrbitHeader-\(UUID().uuidString)", isDirectory: true)
        let output = ProcessInfo.processInfo.environment["DABIN_ORBIT_HEADER_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/qa/orbit-header")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let name = "DaBinOrbitHeader.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name); try? fm.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Orbit header fixture must not read a clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: OrbitHeaderNotifications()), autoCapture: auto)
        defer { auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown() }
        let theme = ThemeSettings(defaults: defaults)
        theme.setWorkspaceStyle(.orbit)
        try expect(theme.workspaceStyle == .orbit, "Orbit is available in this native distribution")
        try state.workspace.createProject(name: "Brand identity", colorHex: "9566BF")
        let task = try store.createTask(text: "Review the mobile layout", reminderAt: nil)
        let text = try store.capture(text: "Check the spacing on the identity proof before handoff.")[0]
        let fileView = NSTextField(labelWithString: "Brand identity · Approved proof")
        fileView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        let pdf = try await store.importData(fileView.dataWithPDF(inside: fileView.bounds), filename: "Identity proof.pdf")
        state.openDaily()
        let window = OrbitHeaderFixtureWindow(contentRect: NSRect(x: -9000, y: -9000, width: 400, height: 650),
                                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(.light))
        host.frame = NSRect(origin: .zero, size: window.frame.size)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // SwiftUI enables its accessibility bridge on a query from an AX client.
        // Calling off the main actor lets this test's own application answer.
        _ = await Task.detached {
            let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows)
        }.value
        let wordmarkWidth = NSHostingView(rootView: DaBinLogo(variant: .compact)).fittingSize.width
        for width: CGFloat in [320, 400, 1024] {
            let size = CGSize(width: width, height: 640)
            window.setContentSize(size)
            host.frame = CGRect(origin: .zero, size: size)
            try await settle(host)
            var elements = controls(in: host)
            for _ in 0..<40 where elements["workspace-project-picker"] == nil {
                try await settle(host)
                elements = controls(in: host)
            }
            let logo = try frame("board-logo", in: elements), back = try frame("board-back", in: elements)
            try expect(wordmarkWidth > 0 && logo.width + 1 >= wordmarkWidth && logo.minX + wordmarkWidth <= back.minX + 1,
                       "Wordmark width \(wordmarkWidth) must fit the logo control \(logo) before Back \(back) at \(width)")
            let picker = try frame("workspace-project-picker", in: elements), field = try frame("global-search", in: elements)
            try expect(!picker.isEmpty && !field.isEmpty && field.minX >= picker.maxX - 1 &&
                       abs(field.midY - picker.midY) <= 5, "Search and picker must share one line at \(width)")
            let projects = try frame("primary-workspace", in: elements), tasks = try frame("primary-today", in: elements)
            let captions = try frame("primary-inbox", in: elements), mode = try frame("orbit-view-menu", in: elements)
            try expect(projects.minX < tasks.minX && tasks.minX < captions.minX && captions.maxX <= mode.minX + 2 &&
                       abs(projects.midY - captions.midY) < 2, "Three tabs and the current mode fit at \(width)")
            try expect(projects.maxY <= picker.minY + 2, "Primary tabs appear below the picker at \(width)")
            let chips = try CaptureFilter.orbitTypes.map { try frame("capture-filter-\($0.rawValue)", in: elements) }
            try expect(chips.allSatisfy { !$0.isEmpty && $0.maxY <= captions.minY + 2 }, "Caption type filters appear below tabs at \(width)")
            try expect(chips.last!.maxX <= window.frame.maxX + 2, "Visible filters fit the window at \(width)")
            try await writeAfterLayout(host, url: output.appendingPathComponent("captions-day-\(Int(width)).png"))
        }
        try await checkAllFilterTargets(in: host, window: window, theme: theme, output: output)
        try await checkMenuClicks(in: host, window: window, state: state)
        try await checkCaptionSelection(in: host, first: pdf, second: text)
        try press("capture-filter-pdfs", in: host)
        try await settle(host)
        try expect(state.captionFilter == .pdfs && state.dailyCaptureSnapshot.captures.map(\.id) == [pdf.id],
                   "PDF filters the real Day receipt list")
        state.openWeekly()
        try await settle(host)
        try expect(state.weeklyCaptureSnapshot.days.count == 7 && state.weeklyCaptureSnapshot.visibleCaptures.map(\.id) == [pdf.id], "The same PDF appears only once across seven weekly dates")
        try await writeAfterLayout(host, url: output.appendingPathComponent("captions-week-1024.png"))
        state.updateOrbitSearch("proof")
        try expect(state.route == .search && state.filter == .all, "A new global query can find items of every type")
        try await settle(host)
        try press("capture-filter-pdfs", in: host)
        try await settle(host)
        try expect(state.filter == .pdfs, "The visible file-type chip refines an active global query")
        try press("primary-today", in: host)
        try await settle(host)
        try expect(state.route == .search && state.query == "proof" && state.orbitSearchDestination == .reminders, "Switching to Tasks preserves typed search and selects its return destination")
        try press("global-search-clear", in: host)
        try await settle(host)
        try expect(state.route == .reminders && state.query.isEmpty && controls(in: host)["global-search-clear"] == nil,
                   "Clearing search reveals the selected Tasks tab and hides the empty-field action")
        try pressAfterRoutingToCaptions(state, task: task, text: text, pdf: pdf)
        try await checkProjectNotesExit(in: host, window: window, state: state,
                                        pdfBytes: fileView.dataWithPDF(inside: fileView.bounds))
        try await checkCompactContextToolbars(state: state, theme: theme, output: output)
        print("PASS: \(checks) native Orbit header, real control activation, filter, search return and responsive layout checks. \(output.path)")
    }

    private static func checkProjectNotesExit(in host: NSView, window: NSWindow, state: AppState, pdfBytes: Data) async throws {
        let project = "Brand identity"
        let note = "The signed identity proof is ready for review."
        let key = WorkspaceSnapshot.projectKey(project)
        let notesButton = "orbit-project-notes-" + key
        let exitButton = "project-notes-back-to-projects"
        let savedStatus = "workspace-scratchpad-save-status"
        let file = try await state.store.importData(pdfBytes, filename: "Final identity proof.pdf", projectName: project)
        let preview = "project-preview-capture:" + file.id.uuidString
        try expect(state.navigateProject(project), "Select the project with the fixture file and notes")
        try state.workspace.setScratchpad(text: note, project: project)
        state.navigateWorkspaceMode(.scratchpad)
        try expect(WorkspaceStore(root: state.store.root).mode == .scratchpad,
                   "The previous Notes visit is persisted and can be restored after launch")

        func expectBoard(_ reason: String) throws {
            let elements = controls(in: host)
            try expect(state.route == .library && state.libraryProject == project && state.workspace.mode == .collection
                       && state.workspace.showsOrbitProjectBoard && elements["orbit-project-board"] != nil
                       && elements[preview] != nil && elements[savedStatus] == nil, reason)
        }

        try await settle(host)
        try press("primary-workspace", in: host)
        try await settle(host)
        try expectBoard("The Projects tab opens the files board even when the workspace last saved Notes mode")
        for width: CGFloat in [320, 400] {
            let size = CGSize(width: width, height: 640)
            window.setContentSize(size)
            host.frame = CGRect(origin: .zero, size: size)
            try await settle(host)

            try press(notesButton, in: host)
            try await settle(host)
            let elements = controls(in: host)
            try expect(state.workspace.mode == .scratchpad && elements[savedStatus] != nil
                       && elements["orbit-project-board"] == nil, "The project Notes button opens the real editor")
            let exitFrame = try frame(exitButton, in: elements)
            try expect(!exitFrame.isEmpty && window.frame.insetBy(dx: -1, dy: -1).contains(exitFrame),
                       "Back to Projects is visible in the Notes editor at \(width) points")
            try press(exitButton, in: host)
            try await settle(host)
            try expectBoard("Back to Projects restores the same project's visible files at \(width) points")

            try press(notesButton, in: host)
            try await settle(host)
            try press("primary-workspace", in: host)
            try await settle(host)
            try expectBoard("Pressing the selected Projects tab exits Notes at \(width) points")
            try press("board-back", in: host)
            try await settle(host)
            try expect(state.libraryProject == project && state.workspace.mode == .scratchpad && controls(in: host)[savedStatus] != nil,
                       "History Back retraces the intentional Notes visit")
            try press("board-forward", in: host)
            try await settle(host)
            try expectBoard("History Forward returns to the Board")
        }

        try press(notesButton, in: host)
        try await settle(host)
        state.updateOrbitSearch("identity proof")
        try await settle(host)
        try press("primary-workspace", in: host)
        try await settle(host)
        try expect(state.route == .search && state.query == "identity proof" && state.orbitSearchDestination == .library,
                   "Choosing Projects during a global search keeps the current results")
        try press("global-search-clear", in: host)
        try await settle(host)
        try expectBoard("Clearing search after choosing Projects returns to Board even when the search started in Notes")

        try press(preview, in: host)
        try await settle(host)
        try expect(state.route == .detail && state.selectedCapture?.id == file.id,
                   "A file preview on the recovered Board opens the exact saved capture")
        try press("board-back", in: host)
        try await settle(host)
        try expectBoard("Backing out of the file retains access to the Board")
        try expect(WorkspaceStore(root: state.store.root).scratchpad(project: project) == note,
                   "Returning to project files preserves the saved note across reopen")

        var archived = state.workspace.snapshot
        archived.archivedNoteProjectKeys = [key]
        try state.workspace.save(archived)
        state.navigateWorkspaceMode(.scratchpad)
        try await settle(host)
        try expect(state.workspace.isNoteArchived(project: project) && controls(in: host)[savedStatus] == nil,
                   "The archived Notes screen has no active editor")
        try press(exitButton, in: host)
        try await settle(host)
        try expectBoard("The archived Notes screen also offers a direct return to project files")
    }

    private static func checkAllFilterTargets(in host: NSView, window: NSWindow, theme: ThemeSettings, output: URL) async throws {
        let previousSize = theme.textSize
        defer { theme.setTextSize(previousSize) }
        theme.setTextSize(.extraLarge)
        for width: CGFloat in [320, 400, 1024] {
            let size = CGSize(width: width, height: 640)
            window.setContentSize(size)
            host.frame = CGRect(origin: .zero, size: size)
            try await settle(host)
            let elements = controls(in: host)
            try writeSnapshot(of: host, to: output.appendingPathComponent("captions-day-\(Int(width))-text140.png"))
            if width == 320 {
                func findQueryField(in view: NSView) -> NSTextField? {
                    if let field = view as? NSTextField, field.placeholderString == BoardView.searchPlaceholder { return field }
                    return view.subviews.lazy.compactMap { findQueryField(in: $0) }.first
                }
                guard let field = findQueryField(in: host), let cell = field.cell, let font = field.font else {
                    throw NSError(domain: "Orbit header QA", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing native search editor or font"])
                }
                let required = (BoardView.searchPlaceholder as NSString).size(withAttributes: [.font: font]).width
                let usable = cell.drawingRect(forBounds: field.bounds).width
                try expect(elements["global-search-clear"] == nil && usable >= ceil(required),
                           "Empty search placeholder needs \(required)pt, native text rect has \(usable)pt at \(width)pt and 140% text")
            }
            let bounds = window.frame.insetBy(dx: -1, dy: -1)
            for id in ["board-header", "board-logo", "window-close", "orbit-view-menu"] {
                let target = try frame(id, in: elements)
                try expect(!target.isEmpty && bounds.contains(target), "\(id) \(target) must fit inside \(window.frame) at \(width)pt")
            }
            let ids = CaptureFilter.orbitTypes.map { "capture-filter-" + $0.rawValue } + ["capture-filter-ai", "timeline-ai-filters"]
            let targets = try ids.map { try frame($0, in: elements) }
            for (index, target) in targets.enumerated() {
                try expect(target.height >= 28, "\(ids[index]) must expose its full 28pt hit area, found \(target)")
                try expect(bounds.contains(target),
                           "\(ids[index]) \(target) must fit inside \(window.frame) at 140% text and \(width)pt")
                for next in targets.indices.dropFirst(index + 1) {
                    try expect(!target.insetBy(dx: 1, dy: 1).intersects(targets[next]),
                               "\(ids[index]) \(target) overlaps \(ids[next]) \(targets[next]) at \(width)pt")
                }
            }
            if let first = targets.first {
                let singleRow = targets.allSatisfy { abs($0.midY - first.midY) < 2 }
                try expect(singleRow, "All type filters and AI options stay together in one row at \(width)pt and 140% text")
            }
        }
    }

    /// Measure the real board rather than duplicating toolbar layout arithmetic.
    /// All data and pointer targets belong to this offscreen native fixture.
    private static func checkCompactContextToolbars(state: AppState, theme: ThemeSettings, output: URL) async throws {
        let previousDarkMode = theme.darkModeEnabled
        defer { theme.setDarkMode(previousDarkMode) }
        let globalIDs = ["board-header", "board-logo", "timeline-auto-capture", "workspace-project-picker",
                         "global-search", "board-settings", "window-expand", "window-close"]
        let typeIDs = CaptureFilter.orbitTypes.map { "capture-filter-" + $0.rawValue } + ["capture-filter-ai"]
        let dateIDs = ["timeline-previous-date", "timeline-date", "timeline-next-date"]
        let pendingTabs: [(String, BoardRoute)] = [("primary-workspace", .library),
                                                   ("primary-today", .reminders), ("primary-inbox", .weekly)]
        for dark in [false, true] {
            theme.setDarkMode(dark)
            let window = OrbitHeaderFixtureWindow(contentRect: CGRect(x: -9000, y: -9000, width: 400, height: 640),
                                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(dark ? .dark : .light))
            host.frame = CGRect(origin: .zero, size: window.frame.size)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            for width: CGFloat in [320, 400, 600, 780, 1024] {
                state.openDaily()
                state.filter = .all
                let size = CGSize(width: width, height: 640)
                window.setContentSize(size)
                host.frame = CGRect(origin: .zero, size: size)
                try await settle(host)
                let baseline = controls(in: host)
                let globalFrames = try Dictionary(uniqueKeysWithValues: globalIDs.map { ($0, try frame($0, in: baseline)) })
                let bounds = window.frame.insetBy(dx: -1, dy: -1)

                func expectStableHeader(_ reason: String) throws {
                    let current = controls(in: host)
                    for id in globalIDs {
                        let actual = try frame(id, in: current), original = globalFrames[id]!
                        try expect(abs(actual.minX - original.minX) <= 1 && abs(actual.minY - original.minY) <= 1
                            && abs(actual.width - original.width) <= 1 && abs(actual.height - original.height) <= 1,
                                   "\(reason) keeps \(id) fixed at \(width)pt: \(original) → \(actual)")
                    }
                    let viewMenu = try frame("orbit-view-menu", in: current)
                    try expect(bounds.contains(viewMenu) && abs(viewMenu.height - 28) <= 1,
                               "\(reason) gives the view selector one 28pt target across tabs and Search: \(viewMenu)")
                }

                func expectCompactControls(_ ids: [String], reason: String) throws {
                    let current = controls(in: host)
                    let targets = try ids.map { try frame($0, in: current) }
                    for (index, target) in targets.enumerated() {
                        try expect(bounds.contains(target) && target.width >= 27.5 && abs(target.height - 28) <= 1,
                                   "\(reason) gives \(ids[index]) one visible 28pt target at \(width)pt: \(target)")
                        for next in targets.indices.dropFirst(index + 1) {
                            try expect(!target.insetBy(dx: 1, dy: 1).intersects(targets[next]),
                                       "\(reason) keeps \(ids[index]) separate from \(ids[next]) at \(width)pt")
                        }
                    }
                    let typeFrames = Array(targets.prefix(typeIDs.count))
                    if let first = typeFrames.first {
                        try expect(typeFrames.allSatisfy { abs($0.midY - first.midY) <= 1 },
                                   "All eight labelled type targets share a row at \(width)pt")
                    }
                }

                for weekly in [false, true] {
                    if weekly { state.openWeekly() } else { state.openDaily() }
                    try await settle(host)
                    let context = weekly ? "Week" : "Day"
                    try expectStableHeader(context)
                    try expectCompactControls(typeIDs + ["timeline-ai-filters"] + dateIDs, reason: context)
                    let elements = controls(in: host)
                    let toolbar = try frame("captions-toolbar", in: elements)
                    let filterFrames = try (typeIDs + ["timeline-ai-filters"]).map { try frame($0, in: elements) }
                    try expect(filterFrames.allSatisfy { abs($0.midY - filterFrames[0].midY) <= 1 },
                               "\(context) keeps every type and the AI menu on the same line at \(width)pt")
                    try expect(toolbar.height <= (width >= 600 ? 33 : 65),
                               "\(context) dates and filters share one row from 600pt and never orphan the AI menu: \(toolbar)")
                    try await writeAfterLayout(host, url: output.appendingPathComponent("compact-toolbar-\(context.lowercased())-\(Int(width))-\(dark ? "dark" : "light").png"))
                }
                let dates = state.weeklyDays
                for origin in [BoardRoute.library, .reminders, .weekly] {
                    if origin == .library { state.openProjects() }
                    else if origin == .reminders { state.showReminders() }
                    else { state.openWeekly() }
                    try await settle(host)
                    try expectStableHeader("Changing the primary tab")
                    state.updateOrbitSearch("proof")
                    try await settle(host)
                    try expect(state.route == .search && state.query == "proof", "Every primary tab opens the same live global query")
                    try expectStableHeader("Entering Search")
                    try expect(controls(in: host)["caption-selection-count"] == nil
                               && controls(in: host)["caption-select-all"] == nil,
                               "Search keeps its idle selection row hidden until a result is selected")
                    for (tab, destination) in pendingTabs {
                        try press(tab, in: host)
                        try await settle(host)
                        try expect(state.route == .search && state.query == "proof" && state.orbitSearchDestination == destination,
                                   "Choosing \(tab) preserves Search and queues its chosen destination")
                        try expectStableHeader("Choosing a tab during Search")
                        let filters = try frame("search-filters", in: controls(in: host))
                        try expect(bounds.contains(filters) && abs(filters.height - 28) <= 1,
                                   "Search refinements use the same compact visible control in every tab")
                        try expect(controls(in: host)["caption-selection-count"] == nil
                                   && controls(in: host)["caption-select-all"] == nil,
                                   "Choosing \(tab) keeps idle result count and Select all controls out of Search")
                    }
                    try press("search-order-best", in: host)
                    try await settle(host)
                    try expect(state.searchBestMatches && controls(in: host)["search-order-best"] != nil,
                               "The visible Best matches action selects relevance without changing the query")
                    try press("search-order-date", in: host)
                    try await settle(host)
                    try expect(!state.searchBestMatches && state.route == .search && state.query == "proof",
                               "The visible By date action retains the query and Search destination")
                    let searchElements = controls(in: host)
                    let summary = try frame("search-scope-summary", in: searchElements)
                    let pager = try frame("search-newer-dates", in: searchElements)
                    try expect(bounds.contains(summary) && bounds.contains(pager) && !summary.intersects(pager),
                               "Search count and date pagination remain visible and separate at \(width)pt")
                    if width >= 780 {
                        try expect(abs(summary.midY - pager.midY) <= 2,
                                   "Wide Search keeps its count, order choice and date pager in one compact row")
                    } else {
                        try expect(abs(summary.midY - pager.midY) <= max(summary.height, pager.height) + 8,
                                   "Narrow Search uses at most two compact rows to retain order choices and date navigation")
                    }
                    try await writeAfterLayout(host, url: output.appendingPathComponent("compact-toolbar-search-\(String(describing: origin))-\(Int(width))-\(dark ? "dark" : "light").png"))
                    try press("global-search-clear", in: host)
                    try await settle(host)
                    try expect(state.route == .weekly && state.query.isEmpty && state.weeklyDays == dates,
                               "Clearing the query returns to the chosen Week without changing its dates")
                    try expectStableHeader("Clearing Search")
                }
                // Restored legacy filters add another type button. Keep that
                // button and AI options together even with larger text and
                // the historical date range's extra Return to Today action.
                let originalTextSize = theme.textSize
                theme.setTextSize(.extraLarge)
                state.openWeekly()
                state.moveWeek(-3)
                for extraType in [CaptureFilter.media, .tasks] {
                    state.filter = extraType
                    try await settle(host)
                    let current = controls(in: host)
                    let ids = typeIDs + (extraType == .media ? ["capture-filter-media"] : []) + ["timeline-ai-filters"]
                    let targets = try ids.map { try frame($0, in: current) }
                    try expect(targets.allSatisfy { bounds.contains($0) && abs($0.midY - targets[0].midY) <= 1 },
                               "Historical Week keeps \(extraType) and every AI/type filter in one visible row at \(width)pt and large text")
                    try expect(current["timeline-today"] != nil, "Historical Week retains Return to Today")
                    if extraType == .tasks {
                        try expect(current["capture-filter-tasks"] == nil && state.captionFilter == .all,
                                   "A restored task filter remains normalized to All in Captions")
                    }
                    for (index, target) in targets.enumerated() {
                        for next in targets.indices.dropFirst(index + 1) {
                            try expect(!target.insetBy(dx: 1, dy: 1).intersects(targets[next]),
                                       "Legacy type \(extraType) leaves separate filter targets at \(width)pt")
                        }
                    }
                }
                theme.setTextSize(originalTextSize)
                state.filter = .all
                state.showCurrentWeek()
            }
        }
        state.openDaily()
        state.filter = .all
    }

    /// Exercise the production header and full board through AppKit's event
    /// queue. Coordinates stay inside this fixture's offscreen window.
    private static func checkMenuClicks(in host: NSView, window: NSWindow, state: AppState) async throws {
        func click(_ point: CGPoint) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { throw CocoaError(.coderValueNotFound) }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(320))
            host.layoutSubtreeIfNeeded()
        }
        func clickControl(_ id: String) async throws {
            let rect = try frame(id, in: controls(in: host))
            try expect(!rect.isEmpty, "Menu control has a pointer target: " + id)
            try await click(window.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY)))
        }
        for width: CGFloat in [400, 1024] {
            window.setContentSize(CGSize(width: width, height: 640))
            try await settle(host)
            for (opener, marker) in [("orbit-view-menu", "timeline-mode-weekly"),
                                      ("board-more", "bubble-action-menu"),
                                      ("timeline-action-add", "new-menu-task"),
                                      ("workspace-project-picker", "project-picker-search")] {
                try await clickControl(opener)
                try expect(controls(in: host)[marker] != nil, "Pointer opens " + opener)
                try await click(CGPoint(x: width - 50, y: 18))
                try expect(controls(in: host)[marker] == nil && state.route == .daily,
                           "An outside click closes \(opener) at \(width) points and preserves the current screen")
            }
            try await clickControl("timeline-action-add")
            try await clickControl("orbit-view-menu")
            let swapped = controls(in: host)
            try expect(swapped["new-menu-task"] == nil && swapped["timeline-mode-weekly"] != nil,
                       "Clicking a second toolbar menu replaces the first in one click")
            try await clickControl("orbit-view-menu")
            try expect(controls(in: host)["timeline-mode-weekly"] == nil, "A second click on the trigger closes its menu")
        }
        try press("primary-workspace", in: host)
        try await settle(host)
        try expect(controls(in: host)["orbit-project-board"] != nil, "Projects opens in Board")
        for (choice, showsBoard) in [("workspace-mode-collection", false), ("orbit-mode-board", true)] {
            try await clickControl("orbit-view-menu")
            try press(choice, in: host)
            try await settle(host)
            try expect(state.workspace.showsOrbitProjectBoard == showsBoard
                       && (controls(in: host)["orbit-project-board"] != nil) == showsBoard,
                       "The View menu switches to the selected Projects presentation")
        }
        try press("board-back", in: host)
        try await settle(host)
        try expect(state.route == .library && !state.workspace.showsOrbitProjectBoard,
                   "Back retraces a View-menu change to Contents")
        try press("board-forward", in: host)
        try await settle(host)
        try expect(state.route == .library && controls(in: host)["orbit-project-board"] != nil,
                   "Forward retraces a View-menu change to Board")
        state.openDaily()
        try await settle(host)
    }

    private static func checkCaptionSelection(in host: NSView, first: Capture, second: Capture) async throws {
        let firstID = "caption-select-" + first.id.uuidString, secondID = "caption-select-" + second.id.uuidString
        var elements = controls(in: host)
        try expect(elements["caption-selection-count"] == nil && elements["caption-select-all"] == nil
                   && elements[firstID] != nil && elements[secondID] != nil, "Idle cards keep their selection dots without a count row")
        try press(firstID, in: host)
        try await settle(host)
        elements = controls(in: host)
        let actions = ["caption-selection-count", "caption-select-all", "caption-copy-selected",
                       "caption-export-selected", "caption-delete-selected", "caption-archive-selected"]
        try expect(actions.allSatisfy { elements[$0] != nil }, "Selecting a card reveals all native bulk actions")
        try press("caption-select-all", in: host)
        try await settle(host)
        elements = controls(in: host)
        try expect([firstID, secondID].allSatisfy { id in
            guard let node = elements[id] else { return false }
            return (property(node, "accessibilityValue") as? String ?? attribute(node, "AXValue") as? String) == "Selected"
        }, "Select all checks each card shown")
        try press("caption-clear-selection", in: host)
        try await settle(host)
        try expect(controls(in: host)["caption-selection-actions"] == nil, "Clearing the last selection removes the bulk toolbar")
    }

    private static func writeAfterLayout(_ host: NSView, url: URL) async throws {
        try await settle(host)
        try writeSnapshot(of: host, to: url)
    }

    private static func pressAfterRoutingToCaptions(_ state: AppState, task: Capture, text: Capture, pdf: Capture) throws {
        state.selectOrbitDestination(.inbox)
        state.filter = .text
        try expect(state.inboxCaptions.map(\.id) == [text.id], "All captures uses the same exact type predicate")
        state.filter = .all
        let ids = Set(state.inboxCaptions.map(\.id))
        try expect(ids.contains(text.id) && ids.contains(pdf.id) && !ids.contains(task.id), "All captures excludes tasks")
    }
}
