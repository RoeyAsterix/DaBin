import AppKit
import ApplicationServices
import PDFKit
import SwiftUI

@MainActor private final class OrbitBoardFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

private final class OrbitFixtureNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main @MainActor final class OrbitProjectBoardTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    static func main() {
        let app = NSApplication.shared, delegate = OrbitProjectBoardTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
                print("COMPLETE: OrbitProjectBoardTests finished every fixture and cleanup")
            }
            catch { fputs("Orbit project board failure: \(error)\n", stderr) }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        }
    }
    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinOrbitBoard-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = ProcessInfo.processInfo.environment["DABIN_ORBIT_PROJECT_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? root.appendingPathComponent("renders")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        let suite = "DaBin.OrbitBoardQA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Orbit board QA must not read the system clipboard") }, sourceApplicationProvider: { nil })
        let pasteboard = NSPasteboard(name: .init("DaBin.CardControlQA." + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        var openedFolder: URL?
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: OrbitFixtureNotifications()),
            autoCapture: auto, captureClipboard: CaptureClipboardService(pasteboard: pasteboard),
            folderOpener: { openedFolder = $0; return true })
        defer { auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        let theme = ThemeSettings(defaults: defaults)
        theme.setWorkspaceStyle(.orbit)
        let project = "Cedar Field Journal", second = "Trail maps"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        try state.workspace.createProject(name: second, colorHex: "4D8976")
        let base = Date()
        func receipt(_ project: String, _ folder: String, turn: String, at offset: Double, bytes: Data?) async throws -> Capture {
            var exchange = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: folder,
                threadID: "field-design", threadTitle: "Autumn field guide", parentThreadID: nil, turnID: turn,
                occurredAt: base.addingTimeInterval(offset),
                prompt: project == second ? "Prepare a trail map with a contour key." : "Lay out the field journal cover with deep forest ink, moss green and generous margins.",
                outputs: [.init(id: turn, path: "Deliverables/Field journal.pdf", operation: "updated", content: bytes)])
            exchange.assistantReply = turn == "chosen" ? "The cover proof is ready for print review." : nil
            guard let file = try await store.importAIWork(exchange, projectName: project).first else { throw problem("Fictional receipt was not imported") }
            return file
        }
        let cover = try pdfCover()
        let old = try await receipt(project, "/Cedar", turn: "old", at: -100, bytes: nil)
        let saved = try await receipt(project, "/Cedar", turn: "chosen", at: 15, bytes: cover)
        try store.setAIApproval(AIWorkApproval(reason: "Cover approved"), for: saved, replacing: nil)
        let other = try await receipt(second, "/Maps", turn: "other", at: 14, bytes: nil)
        let task = try store.createTask(text: "Send the approved cover proof", projectName: project)
        try store.attachCapture(saved, to: task)
        let image = try await store.importData(imageFixture(), filename: "Pasted image.png",
            at: base.addingTimeInterval(-2), projectName: project)
        let unsupported = try await store.importData(Data([0x44, 0x41, 0x42, 0x49, 0x4e, 0, 1, 2]),
            filename: "Printer cutting path.dabinfixture", at: base.addingTimeInterval(-3), projectName: project)
        _ = try store.createNote(text: "Ask the printer for a recycled uncoated stock sample.",
            at: base.addingTimeInterval(-4), projectName: project)
        try state.workspace.setScratchpad(text: "Cover, typography and field notes.", project: project)
        state.openLibrary()
        state.navigateWorkspaceMode(.collection)
        let groups = OrbitProjectGroup.groups(state: state)
        guard let first = groups.first(where: { $0.project == project }), let independent = groups.first(where: { $0.project == second }),
              first.notebook != nil, first.captures.contains(where: { $0.id == saved.id }),
              independent.captures.contains(where: { $0.id == other.id }),
              !first.captures.contains(where: { $0.id == other.id }), !first.captures.contains(where: { $0.id == old.id }),
              saved.parentTaskID == task.id, AIWorkFileRetention(capture: saved).hasSavedCopy,
              AIWorkFileRetention(capture: other) == .referenceOnly else { throw problem("Project, task or file-version identity leaked") }
        state.filter = .links
        guard OrbitProjectGroup.groups(state: state).isEmpty else { throw problem("Hidden receipts or project notes escaped the link filter") }
        state.filter = .all
        let earlier = Calendar.current.date(byAdding: .day, value: -20, to: base)!
        let later = Calendar.current.date(byAdding: .day, value: -10, to: base)!
        state.workspace.selectDates(ProjectDateSelection(start: earlier, end: later))
        let excludedDates = OrbitProjectGroup.contents(state: state)
        guard excludedDates.groups.isEmpty && excludedDates.eligibleByProject.isEmpty else {
            throw problem("Exact dates must filter project notes, delivered files and prompt-only context together")
        }
        state.workspace.dateFilter = .anytime
        guard OrbitProjectGroup.groups(state: state).contains(where: { $0.project == project && $0.notebook != nil }) else {
            throw problem("Clearing exact dates must restore project cards and their notes")
        }
        _ = state.navigateProject(project)
        for width in [CGFloat(400), CGFloat(1024)] {
            try await render(state: state, theme: theme, saved: saved, other: other, task: task,
                size: NSSize(width: width, height: width == 400 ? 680 : 720), out: fixture)
            try await checkMediaLobby(state: state, theme: theme, image: image, unsupported: unsupported,
                size: NSSize(width: width, height: width == 400 ? 680 : 720), out: fixture)
        }
        try await checkOrdinaryProjectLines(state: state, theme: theme, base: base, out: fixture)
        try await checkInlineFileThreads(state: state, theme: theme, base: base, out: fixture)
        guard let savedURL = store.managedURL(for: saved), try Data(contentsOf: savedURL) == cover else {
            throw problem("Preview and lobby actions changed the approved saved file")
        }
        try await verifyLobbyRefinements(state: state, image: image, document: saved, task: task, out: fixture, pasteboard: pasteboard, openedFolder: { openedFolder })
        try await checkInboxClicks(state: state, out: fixture, pasteboard: pasteboard)
        print("PASS: Native Orbit projects verified compact card headers, bottom project/date rows, image/PDF and unsupported-file previews, independent selection/Shelf/actions, real compact and wide click navigation, exact prompt/output, retained versus referenced bytes, linked task identity, project/filter scope, and compact/expanded renders.")
    }

    static func checkProjectContentsHistory(state: AppState, project: String, in host: NSView) async throws {
        let contents = "orbit-project-contents-" + WorkspaceSnapshot.projectKey(project)
        let start = state.navigationHistory.index
        guard press(try await require(contents, in: host)) else { throw problem("Project Contents was not actionable") }
        _ = try await require("project-workspace", in: host)
        guard state.navigationHistory.index == start + 1, state.libraryProject == project else {
            throw problem("Opening an already scoped project's Contents must add one history visit")
        }
        guard press(try await require("board-back", in: host)) else { throw problem("Project Back was not actionable") }
        _ = try await require("orbit-project-board", in: host)
        guard state.libraryProject == project else { throw problem("Back changed the selected project") }
        guard press(try await require("board-forward", in: host)) else { throw problem("Project Forward was not actionable") }
        _ = try await require("project-workspace", in: host)
        guard state.libraryProject == project else { throw problem("Forward changed the selected project") }
        guard press(try await require("board-back", in: host)) else { throw problem("Project Back was not actionable after Forward") }
        _ = try await require("orbit-project-board", in: host)
    }

    static func verifyLobbyRefinements(state: AppState, image: Capture, document: Capture, task: Capture, out: URL,
                                       pasteboard: NSPasteboard, openedFolder: () -> URL?) async throws {
        let imported = try await state.store.importData(pdfCover(), filename: "Cedar field journal.ai", projectName: image.projectName)
        let illustrator = Capture(snapshot: CaptureSnapshot(imported))
        illustrator.indexedText = "With images"
        illustrator.thumbnailRelativePath = nil
        for width: CGFloat in [400, 1024] {
            for capture in [image, document, illustrator] {
                let size = NSSize(width: width, height: 800)
                let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let view = NSHostingView(rootView: VStack {
                    CaptionSelectionScope(state: state, captures: [capture], contextID: "inbox", showsSelectionPrompt: false) {
                        CaptureRow(state: state, capture: capture, featured: false, compactCaptionLayout: true)
                    }
                    Spacer(minLength: 0)
                }.padding(14).environment(\.daBinWorkspaceStyle, .orbit).preferredColorScheme(.light))
                view.frame = NSRect(origin: .zero, size: size); view.sizingOptions = []
                window.contentView = view; window.orderFront(nil)
                try await settleInline(view)
                let media = try await require("card-media-open-" + capture.id.uuidString, in: view)
                if capture === document {
                    try await checkSavedCaptionPreview(capture: capture, media: media, in: view)
                } else {
                    _ = try await require("card-media-ready-" + capture.id.uuidString, in: view)
                }
                let name = try await require("caption-file-identity-" + capture.id.uuidString, in: view)
                let select = try await require("caption-select-" + capture.id.uuidString, in: view)
                let card = try await require("capture-card-" + capture.id.uuidString, in: view)
                let receipt = try await require("capture-project-priority-" + capture.id.uuidString, in: view)
                // AppKit frames use bottom-left screen coordinates. The caption
                // and receipt follow the artwork, side by side if both fit.
                let filename = frame(name), metadata = frame(receipt)
                let metadataFollowsName = metadata.maxX > filename.maxX && metadata.minX >= filename.maxX - 1
                    || metadata.maxY <= filename.minY - 1
                // The PNG fixture is 800 × 460. The PDF and Illustrator fixtures
                // use the same 320 × 180 page. Each keeps its aspect at either window width.
                let aspect: CGFloat = capture === image ? 800.0 / 460 : 320.0 / 180
                let padding = DaBinBubbleShape.contentInsets(for: .card)
                let availableWidth = frame(card).width - padding.leading - padding.trailing
                let expectedWidth = min(availableWidth, 230 * aspect)
                guard expectedWidth > 0, abs(frame(media).width - expectedWidth) <= 2,
                      abs(frame(media).height - expectedWidth / aspect) <= 2,
                      abs(frame(media).midX - frame(card).midX) <= 2,
                      frame(select).width >= 31.5, frame(select).height >= 31.5,
                      frame(card).insetBy(dx: -1, dy: -1).contains(frame(select)),
                      frame(select).minX - frame(card).minX <= 24,
                      frame(card).maxY - frame(select).maxY <= 24,
                      frame(select).minY >= frame(media).maxY + 2,
                      filename.maxY <= frame(media).minY - 2,
                      metadata.maxY <= frame(media).minY - 2,
                      metadataFollowsName, !metadata.intersects(filename) else {
                    throw problem("Caption order must be controls, centered aspect-fitted preview, filename and receipt: expected width=\(expectedWidth), card=\(frame(card)), select=\(frame(select)), media=\(frame(media)), name=\(filename), receipt=\(metadata)")
                }
                if capture.aiWork?.path != nil {
                    let actions = try await require("ai-card-actions-" + capture.id.uuidString, in: view)
                    _ = try await require("ai-card-chat-" + capture.id.uuidString, in: view)
                    _ = try await require("ai-download-file-" + capture.id.uuidString, in: view)
                    guard frame(actions).maxY <= min(filename.minY, metadata.minY) - 2 else {
                        throw problem("AI file actions must follow the preview, filename and receipt")
                    }
                }
                let id = capture.id.uuidString
                let pin = frame(try await require("shelf-pin-" + id, in: view))
                let more = frame(try await require("capture-more-" + id, in: view))
                let contentActions = frame(try await require("caption-content-actions-" + id, in: view))
                guard pin.minY >= frame(media).maxY + 2, more.minY >= frame(media).maxY + 2,
                      more.minX >= pin.maxX, frame(card).maxX - more.maxX <= 24,
                      contentActions.maxY <= min(filename.minY, metadata.minY) - 2 else {
                    throw problem("Shelf and More must stay above the preview, and card actions below its details: pin=\(pin), more=\(more), actions=\(contentActions), receipt=\(metadata)")
                }
                let controls = ["caption-select-", "shelf-pin-", "capture-copy-", "capture-convert-to-task-", "capture-original-folder-", "capture-trash-", "capture-more-"]
                var targets: [CGRect] = []
                for prefix in controls {
                    let button = try await require(prefix + id, in: view)
                    let box = frame(button)
                    guard box.width >= 30, box.height >= 30, !box.intersects(frame(media)),
                          targets.allSatisfy({ !$0.intersects(box) }) else {
                        throw problem("Card control overlaps the preview or another action: " + prefix)
                    }
                    targets.append(box)
                }
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("caption-lobby-\(capture.kind.rawValue)-\(Int(width)).png"))
                }
                guard (label(name) + " " + value(name)).contains(capture.originalFilename ?? "") else {
                    throw problem("Caption filename: expected=\(capture.originalFilename ?? "nil"), label=\(label(name)), value=\(value(name)); IDs=\(axNodes(name).keys.sorted())")
                }
                if capture === image {
                    let route = state.route
                    guard press(try await require("caption-select-" + id, in: view)) else { throw problem("Select failed") }
                    try await settleInline(view)
                    _ = try await require("caption-clear-selection", in: view)
                    guard press(try await require("caption-clear-selection", in: view)) else { throw problem("Clear selection failed") }
                    try await settleInline(view)
                    guard press(try await require("capture-copy-" + id, in: view)),
                          let url = pasteboard.string(forType: .fileURL).flatMap(URL.init(string:)),
                          try Data(contentsOf: url) == imageFixture() else { throw problem("Copy must publish the saved image") }
                    guard press(try await require("capture-original-folder-" + id, in: view)),
                          openedFolder() == (try state.store.localArchiveFolderURL(for: capture)) else { throw problem("Wrong original folder") }
                    guard press(try await require("capture-trash-" + id, in: view)),
                          state.pendingRemoval === capture, capture.deletedAt == nil else { throw problem("Trash must first request confirmation") }
                    state.pendingRemoval = nil
                    guard press(try await require("capture-convert-to-task-" + id, in: view)), capture.isTask,
                          state.route == route, state.lastConvertedCaptureID == capture.id else { throw problem("Make task must preserve the capture identity") }
                    state.undoTaskConversion()
                    guard !capture.isTask else { throw problem("Cannot undo card conversion") }
                } else if capture === document {
                    guard press(try await require("caption-parent-task-" + id, in: view)),
                          state.route == .detail, state.selectedCapture?.id == task.id,
                          state.detailFocus == "task" else { throw problem("Parent task shortcut opened the wrong card") }
                    state.back()
                }
                window.orderOut(nil); window.contentView = nil; window.close()
            }
            let size = NSSize(width: width, height: 1200)
            let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: VStack {
                TodayTaskCard(state: state, capture: task, showsInlineOrbitDetail: true)
                Spacer(minLength: 0)
            }.padding(14).environment(\.daBinWorkspaceStyle, .orbit).preferredColorScheme(.light))
            view.frame = NSRect(origin: .zero, size: size); view.sizingOptions = []; window.contentView = view; window.orderFront(nil)
            try await settleInline(view)
            // Resize a single expanded card so a stale layout or duplicated command
            // cannot be hidden by creating a fresh view for every measurement.
            for cardWidth in [CGFloat(320), 400, 600, 1024, width] {
                window.setContentSize(CGSize(width: cardWidth, height: size.height))
                try await settleInline(view)
                var targets: [CGRect] = []
                for action in ["open", "plan", "reminder"] {
                    let button = try await require("orbit-task-action-" + action + "-" + task.id.uuidString, in: view)
                    let bounds = frame(button)
                    guard bounds.height >= 37 else { throw problem("Task action target too small: " + action) }
                    targets.append(bounds)
                }
                let focus = try await require("task-focus-duration-" + task.id.uuidString, in: view)
                targets.append(frame(focus))
                let comments = frame(try await require("capture-comment-thread", in: view))
                for (index, target) in targets.enumerated() {
                    guard target.height >= 31, window.frame.insetBy(dx: -1, dy: -1).contains(target),
                          target.minY >= comments.maxY - 1,
                          targets.prefix(index).allSatisfy({ !$0.intersects(target) }) else {
                        throw problem("Task action outside the window or overlapping at \(cardWidth): \(targets)")
                    }
                    if index > 0 {
                        let previous = targets[index - 1]
                        let sameRow = abs(previous.midY - target.midY) <= 1
                        guard sameRow ? previous.maxX <= target.minX + 1 : previous.minY >= target.maxY - 1 else {
                            throw problem("Task footer reading order at \(cardWidth): \(targets)")
                        }
                    }
                }
                if cardWidth >= 600 {
                    guard targets.allSatisfy({ abs($0.midY - targets[0].midY) <= 1 }) else {
                        throw problem("Task commands leave an unnecessary row at \(cardWidth): \(targets)")
                    }
                }
            }
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("task-actions-\(Int(width)).png"))
            }
            for (action, focus) in [("open", Optional<String>.none), ("plan", "task"), ("reminder", "reminder")] {
                guard press(try await require("orbit-task-action-" + action + "-" + task.id.uuidString, in: view)),
                      state.detailFocus == focus, state.selectedCapture?.id == task.id else { throw problem("Task action must retain its exact destination: " + action) }
                state.back(); try await settleInline(view)
            }
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        let groups = OrbitProjectGroup.groups(state: state)
        for group in groups {
            guard group.countLabel.contains(String(group.captures.count)), group.taskCount == group.captures.filter(\.isTask).count else { throw problem("Project counts disagree with scoped cards") }
        }
        if let group = groups.first {
            let size = NSSize(width: 400, height: 720)
            let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: OrbitProjectBoard(state: state).environment(\.daBinWorkspaceStyle, .orbit).preferredColorScheme(.light))
            view.frame = NSRect(origin: .zero, size: size); view.sizingOptions = []; window.contentView = view; window.orderFront(nil)
            try await settleInline(view)
            let toggle = try await require("orbit-project-toggle-" + group.id, in: view)
            if value(toggle) == "Expanded" { guard press(toggle) else { throw problem("Project collapse failed") } }
            try await settleInline(view)
            let collapsed = try await require("orbit-project-toggle-" + group.id, in: view)
            // SwiftUI exposes a plain button as one AX element, merging its
            // child count Text. Check its spoken count and collapsed state.
            let spoken = ["accessibilityHelp", "accessibilityHint"].compactMap { key -> String? in
                let selector = NSSelectorFromString(key)
                return collapsed.responds(to: selector) ? collapsed.perform(selector)?.takeUnretainedValue() as? String : nil
            }.joined(separator: " ")
            guard value(collapsed) == "Collapsed", spoken.contains(group.countLabel) else {
                throw problem("Collapsed project must expose its complete scoped card/task count: " + spoken)
            }
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("collapsed-project-400.png"))
            }
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        print("PASS: Caption preview/name geometry and larger native task actions at 400/1024; exact Reminder navigation and scoped project counts.")
    }

    static func problem(_ message: String) -> NSError {
        NSError(domain: "OrbitProjectBoardTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func checkInboxClicks(state: AppState, out: URL, pasteboard: NSPasteboard) async throws {
        let project = "Print review"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        let bytes = try pdfCover()
        let capture = try await state.store.importData(bytes, filename: "Cedar field journal.ai", projectName: project)
        let id = capture.id.uuidString
        _ = state.navigateProject(project)
        state.openInbox()
        guard state.inboxCaptions.first?.id == capture.id else { throw problem("Fixture must be first in the Captions inbox") }
        let second = try await state.store.importData(imageFixture(), filename: "Cover palette.png",
            at: capture.capturedAt.addingTimeInterval(-60), projectName: project)
        state.workspaceViewport = nil
        let size = NSSize(width: 400, height: 680)
        let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                                             styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let view = NSHostingView(rootView: InboxScreen(state: state).environment(\.daBinWorkspaceStyle, .orbit)
            .preferredColorScheme(.light).background(Palette.surface))
        view.sizingOptions = []; view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settleInline(view)
        _ = try await require("card-media-ready-" + id, in: view)
        let card = try await require("capture-card-" + id, in: view)
        let rect = view.convert(window.convertFromScreen(frame(card)), from: nil)
            .insetBy(dx: -8, dy: -8).intersection(view.bounds).integral
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { throw problem("Cannot render inbox") }
        view.cacheDisplay(in: rect, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw problem("Cannot encode inbox") }
        try png.write(to: out.appendingPathComponent("captions-inbox-controls-400.png"))

        func clickControl(_ prefix: String) async throws {
            try await revealInlineControl(prefix + id, in: view, within: "capture-card-" + id)
            try await click(require(prefix + id, in: view), window: window, queued: true)
            try await settleInline(view)
        }
        try await clickControl("shelf-pin-")
        guard state.workspace.shelfCaptureIDs.contains(capture.id) else { throw problem("Pin click missed the card") }
        try await clickControl("shelf-pin-")
        guard !state.workspace.shelfCaptureIDs.contains(capture.id) else {
            let target = try await require("shelf-pin-" + id, in: view)
            throw problem("Unpin click missed the card: button=\(label(target)), value=\(value(target)), status=\(String(describing: state.status))")
        }
        pasteboard.clearContents()
        try await clickControl("capture-copy-")
        guard let file = pasteboard.string(forType: .fileURL).flatMap(URL.init(string:)),
              try Data(contentsOf: file) == bytes, state.route == .inbox else {
            throw problem("Inbox Copy: route=\(state.route), named pasteboard=\(pasteboard.types ?? []), status=\(String(describing: state.status))")
        }
        try await clickControl("capture-trash-")
        guard state.pendingRemoval?.id == capture.id, capture.deletedAt == nil else {
            throw problem("Trash click: pending=\(String(describing: state.pendingRemoval?.id)), blocked=\(state.isNavigationBlocked), deleted=\(capture.deletedAt != nil), route=\(state.route)")
        }
        state.pendingRemoval = nil
        try await clickControl("capture-convert-to-task-")
        guard capture.isTask, !state.inboxCaptions.contains(where: { $0.id == capture.id }), state.route == .inbox else {
            throw problem("Inbox Make task did not move the chosen card to Tasks")
        }
        state.undoTaskConversion()
        guard state.inboxCaptions.contains(where: { $0.id == capture.id }) else { throw problem("Undo did not return the card to Captions") }
        try await clickControl("card-media-open-")
        guard state.selectedCapture?.id == capture.id, state.route == .detail else { throw problem("Preview click missed the original file") }
        state.back()
        let reminder = Date().addingTimeInterval(7200)
        try state.store.update(capture, comment: "", reminderAt: reminder, reminderTimeZoneID: TimeZone.current.identifier)
        try await clickControl("caption-edit-reminder-")
        guard state.selectedCapture?.id == capture.id, state.detailFocus == "reminder", capture.reminderAt == reminder else {
            throw problem("Reminder shortcut must open the scheduled reminder on its own card")
        }
        state.back()
        let receipt = try FigmaMakeImport(link: "https://www.figma.com/make/PrintQA/Print-Proof", occurredAt: Date()).receipt()
        guard let link = try await state.store.importAIWork(receipt, projectName: project).first,
              link.aiWork?.isFigmaLinkOnly == true else { throw problem("Expected a local link-only Figma receipt") }
        try await settleInline(view)
        try await revealInlineControl("ai-card-chat-" + link.id.uuidString, in: view, within: "capture-card-" + link.id.uuidString)
        let details = try await require("ai-card-chat-" + link.id.uuidString, in: view)
        try await click(details, window: window, queued: true)
        try await settleInline(view)
        guard state.aiWorkThreadCaptureID == link.id else {
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("inbox-figma-hit-test.png"))
            }
            let box = frame(details)
            let local = view.convert(window.convertPoint(fromScreen: CGPoint(x: box.midX, y: box.midY)), from: nil)
            throw problem("Details must open the local Figma receipt: route=\(state.route), blocked=\(state.isNavigationBlocked), button=\(label(details)), point=\(local), hit=\(String(describing: view.hitTest(local)))")
        }
        state.closeAIWorkThread()
        window.orderOut(nil)
        window.contentView = nil
        try state.workspace.markInboxProcessed([link.id], processed: true)
        try state.store.update(capture, comment: "", reminderAt: nil, reminderTimeZoneID: nil)
        state.workspaceViewport = nil
        try await measureInbox(state: state, first: capture, second: second, out: out)
        print("PASS: Native 400pt Captions inbox mouse clicks pin/unpin, copy the exact Illustrator file, confirm Trash, make and undo a task, open the preview and reminder, and open local Figma link details.")
    }

    static func measureInbox(state: AppState, first: Capture, second: Capture, out: URL) async throws {
        struct Measurement: Encodable {
            let width, zoom, cardWidth, cardHeight, previewWidth, previewHeight, nextX, nextY: CGFloat
        }
        var metrics: [Measurement] = []
        for (width, factor): (CGFloat, CGFloat) in [(400, 1), (1024, 1), (1024, 2)] {
            let size = NSSize(width: width, height: 660)
            let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            let host = NSHostingView(rootView: InboxScreen(state: state).environment(\.daBinWorkspaceStyle, .orbit)
                .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
                .preferredColorScheme(.light).background(Palette.surface))
            host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host; window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            try await settleInline(host)
            _ = try await require("card-media-ready-" + first.id.uuidString, in: host)
            _ = try await require("card-media-ready-" + second.id.uuidString, in: host)
            try await settleInline(host)
            let a = frame(try await require("capture-card-" + first.id.uuidString, in: host))
            let b = frame(try await require("capture-card-" + second.id.uuidString, in: host))
            let preview = frame(try await require("card-media-open-" + first.id.uuidString, in: host))
            metrics.append(Measurement(width: width, zoom: factor, cardWidth: a.width, cardHeight: a.height,
                previewWidth: preview.width, previewHeight: preview.height, nextX: b.minX - a.minX, nextY: a.maxY - b.maxY))
            let rect = host.convert(window.convertFromScreen(a.union(b)), from: nil)
                .insetBy(dx: -8, dy: -8).intersection(host.bounds).integral
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) {
                host.cacheDisplay(in: rect, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("inbox-\(Int(width))-\(Int(factor * 100)).png"))
            }
            if width == 1024 && factor == 1 {
                let selector = "caption-select-" + second.id.uuidString
                guard press(try await require(selector, in: host)) else { throw problem("Cannot select the right-hand card") }
                window.setContentSize(CGSize(width: 400, height: size.height))
                try await settleInline(host)
                let narrowFirst = frame(try await require("capture-card-" + first.id.uuidString, in: host))
                let narrowSecond = frame(try await require("capture-card-" + second.id.uuidString, in: host))
                guard abs(narrowFirst.minX - narrowSecond.minX) <= 1, narrowFirst.maxY > narrowSecond.maxY,
                      value(try await require(selector, in: host)) == "Selected",
                      press(try await require("caption-clear-selection", in: host)) else {
                    throw problem("Live resize must preserve reading order and selection")
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metrics).write(to: out.appendingPathComponent("inbox-layout.json"))
        let narrow = metrics[0], wide = metrics[1], magnified = metrics[2]
        guard narrow.nextX == 0, narrow.nextY >= narrow.cardHeight + 4, narrow.cardHeight - narrow.previewHeight <= 142,
              wide.nextX >= wide.cardWidth, wide.nextY == 0,
              magnified.nextX == 0, magnified.nextY > 0 else {
            throw problem("Captions must preserve a compact footer and reflow in reading order at the current zoom: \(metrics)")
        }
    }

    static func pdfCover() throws -> Data {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
        guard let output = CGDataConsumer(data: bytes), let context = CGContext(consumer: output, mediaBox: &bounds, nil) else { throw problem("PDF setup failed") }
        context.beginPDFPage(nil)
        context.setFillColor(red: 0.91, green: 0.93, blue: 0.82, alpha: 1); context.fill(bounds)
        context.setFillColor(red: 0.2, green: 0.38, blue: 0.30, alpha: 1); context.fillEllipse(in: CGRect(x: 190, y: -60, width: 200, height: 200))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSString(string: "Cedar").draw(at: CGPoint(x: 19, y: 90), withAttributes: [.font: NSFont.systemFont(ofSize: 40, weight: .semibold), .foregroundColor: NSColor(calibratedRed: 0.13, green: 0.25, blue: 0.19, alpha: 1)])
        NSString(string: "FIELD JOURNAL  /  VOL. 1").draw(at: CGPoint(x: 23, y: 65), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage(); context.closePDF()
        return bytes as Data
    }

    static func imageFixture() throws -> Data {
        guard let context = CGContext(data: nil, width: 800, height: 460, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw problem("Image fixture setup failed")
        }
        context.setFillColor(red: 0.87, green: 0.93, blue: 0.83, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 460))
        context.setFillColor(red: 0.18, green: 0.40, blue: 0.32, alpha: 1)
        context.fillEllipse(in: CGRect(x: 380, y: -80, width: 490, height: 490))
        context.setFillColor(red: 0.76, green: 0.56, blue: 0.34, alpha: 1)
        context.fill(CGRect(x: 60, y: 110, width: 240, height: 190))
        guard let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw problem("Image fixture encoding failed")
        }
        return png
    }

    static func frame(_ node: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard node.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(node.method(for: selector), to: Getter.self)(node, selector)
    }

    static func value(_ node: NSObject) -> String {
        let selector = NSSelectorFromString("accessibilityValue")
        return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() as? String ?? "" : ""
    }

    static func label(_ node: NSObject) -> String {
        for key in ["accessibilityLabel", "accessibilityTitle"] {
            let selector = NSSelectorFromString(key)
            if node.responds(to: selector), let text = node.perform(selector)?.takeUnretainedValue() as? String,
               !text.isEmpty { return text }
        }
        return ""
    }

    @discardableResult static func press(_ node: NSObject) -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard node.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(node.method(for: selector), to: Action.self)(node, selector)
    }

    static func settle(_ host: NSView) async throws {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    static func require(_ id: String, in host: NSObject) async throws -> NSObject {
        for _ in 0..<45 {
            if let view = host as? NSView { view.layoutSubtreeIfNeeded(); view.window?.displayIfNeeded() }
            if let node = axNodes(host)[id], frame(node).width > 1, frame(node).height > 1 { return node }
            try await Task.sleep(for: .milliseconds(30))
        }
        if id == "task-preview-full-screen", let view = host as? NSView {
            let folder = ProcessInfo.processInfo.environment["DABIN_ORBIT_PROJECT_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            if let folder, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("task-reader-missing-\(Int(view.bounds.width)).png"))
            }
            func describe(_ current: NSView) {
                if let scroll = current as? NSScrollView {
                    print("READER_SCROLL: clip=\(scroll.contentView.bounds), document=\(String(describing: scroll.documentView?.bounds)), flipped=\(String(describing: scroll.documentView?.isFlipped))")
                }
                current.subviews.forEach(describe)
            }
            describe(view)
            for key in ["task-ai-saved-version", "task-detail-scroll", "task-detail-sections"] {
                if let node = axNodes(host)[key] { print("READER_AX: \(key) \(frame(node)) children=\(axNodes(node).keys.sorted())") }
            }
        }
        throw problem("Missing laid-out lobby control " + id + "; mounted IDs: " + axNodes(host).keys.sorted().prefix(80).joined(separator: ", "))
    }

    static var mouseEventNumber = 2400
    static func click(_ node: NSObject, window: NSWindow, count: Int = 1,
                      modifiers: NSEvent.ModifierFlags = [], queued: Bool = false) async throws {
        let rect = frame(node)
        let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
        guard rect.width > 1, rect.height > 1, window.contentView?.bounds.contains(point) == true else {
            throw problem("Mouse fixture target must be visible in its own window: \(rect)")
        }
        let started = ProcessInfo.processInfo.systemUptime
        let interval = min(0.05, NSEvent.doubleClickInterval / 3)
        for clickCount in 1...count {
            let stamp = started + Double(clickCount - 1) * interval
            mouseEventNumber += 2
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: modifiers,
                timestamp: stamp, windowNumber: window.windowNumber, context: nil,
                eventNumber: mouseEventNumber, clickCount: clickCount, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: modifiers,
                timestamp: stamp + interval / 2, windowNumber: window.windowNumber, context: nil,
                eventNumber: mouseEventNumber + 1, clickCount: clickCount, pressure: 0)!
            if queued {
                // Deliver the whole gesture through this fixture's AppKit run
                // loop, including tracking while the inbox relays out.
                NSApp.postEvent(down, atStart: false)
                NSApp.postEvent(up, atStart: false)
                continue
            }
            NSApp.postEvent(up, atStart: true); NSApp.sendEvent(down)
            if let next = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: false),
               next.windowNumber == up.windowNumber, next.eventNumber == up.eventNumber, next.timestamp == up.timestamp,
               let release = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                NSApp.sendEvent(release)
            }
            if clickCount < count { try await Task.sleep(for: .milliseconds(10)) }
        }
    }

    static func axNodes(_ host: NSObject, inspect: ((NSObject) -> Void)? = nil) -> [String: NSObject] {
        var output: [String: NSObject] = [:], seen = Set<ObjectIdentifier>()
        func visit(_ value: Any) {
            guard let node = value as? NSObject, seen.insert(ObjectIdentifier(node)).inserted else { return }
            inspect?(node)
            let id = NSSelectorFromString("accessibilityIdentifier")
            if node.responds(to: id), let key = node.perform(id)?.takeUnretainedValue() as? String { output[key] = node }
            let names = NSSelectorFromString("accessibilityAttributeNames"), attr = NSSelectorFromString("accessibilityAttributeValue:")
            let values = node.responds(to: names) ? node.perform(names)?.takeUnretainedValue() as? [String] : nil
            if values?.contains("AXIdentifier") == true, node.responds(to: attr),
               let key = node.perform(attr, with: "AXIdentifier" as NSString)?.takeUnretainedValue() as? String { output[key] = node }
            for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                let children = NSSelectorFromString(key)
                if node.responds(to: children), let list = node.perform(children)?.takeUnretainedValue() as? [Any] { list.forEach(visit) }
            }
            if values?.contains("AXChildren") == true, node.responds(to: attr),
               let list = node.perform(attr, with: "AXChildren" as NSString)?.takeUnretainedValue() as? [Any] { list.forEach(visit) }
            if let view = node as? NSView { view.subviews.forEach(visit) }
        }
        visit(host)
        if host is NSView { NSAccessibility.unignoredChildren(from: [host]).forEach(visit) }
        return output
    }

    static func checkSavedCaptionPreview(capture: Capture, media: NSObject, in host: NSView) async throws {
        let id = capture.id.uuidString
        let fileID = "ai-card-file-" + id
        let retentionID = "ai-file-retention-" + id
        guard let filename = capture.originalFilename else { throw problem("Missing saved PDF fixture filename") }
        let previewLabel = "File preview: " + filename
        var observed = Set<String>()
        for _ in 0..<45 {
            host.layoutSubtreeIfNeeded()
            let nodes = axNodes(host)
            // The enclosing button can combine its visible file and status labels
            // into one native element, or expose them as separate children.
            if nodes[fileID + "-" + retentionID] != nil || (nodes[fileID] != nil && nodes[retentionID] != nil) {
                observed = titleText(in: host, matching: media)
                if observed.contains(where: { $0.contains(previewLabel) })
                    && observed.contains(where: { $0.contains("Saved copy") }) { return }
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw problem("Saved PDF preview must expose its filename and retained-copy status: expected \(previewLabel); observed \(observed.sorted()); capture identifiers \(axNodes(host).keys.filter { $0.contains(id) }.sorted())")
    }

    static func titleText(in host: NSView, matching title: NSObject) -> Set<String> {
        // The id can belong to the title's drag wrapper while the button or its
        // static text exposes the filename. Restrict the search to that heading.
        let heading = frame(title).insetBy(dx: -1, dy: -1)
        var result = Set<String>()
        func record(_ value: Any?) {
            if let text = (value as? String) ?? (value as? NSAttributedString)?.string, !text.isEmpty {
                result.insert(text)
            }
        }
        _ = axNodes(host) { node in
            let bounds = frame(node)
            guard !bounds.isEmpty, heading.contains(CGPoint(x: bounds.midX, y: bounds.midY)),
                  heading.intersects(bounds) else { return }
            for name in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
                let selector = NSSelectorFromString(name)
                if node.responds(to: selector) { record(node.perform(selector)?.takeUnretainedValue()) }
            }
            let names = NSSelectorFromString("accessibilityAttributeNames")
            let attribute = NSSelectorFromString("accessibilityAttributeValue:")
            guard node.responds(to: attribute), node.responds(to: names),
                  let supported = node.perform(names)?.takeUnretainedValue() as? [String] else { return }
            for name in ["AXTitle", "AXDescription", "AXValue"] where supported.contains(name) {
                record(node.perform(attribute, with: name as NSString)?.takeUnretainedValue())
            }
        }
        return result
    }

    static func render(state: AppState, theme: ThemeSettings, saved: Capture, other: Capture, task: Capture, size: NSSize, out: URL) async throws {
        let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
                                            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(.light))
        host.frame = NSRect(origin: .zero, size: size)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.setContentSize(size)
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        state.workspace.selectedCaptureID = size.width > 700 ? saved.id : nil
        let toggleID = "orbit-file-thread-toggle-" + saved.id.uuidString
        _ = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        if size.width == 400, let project = state.libraryProject {
            try await checkProjectContentsHistory(state: state, project: project, in: host)
        }
        var nodes: [String: NSObject] = [:]
        for _ in 0..<45 {
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
            nodes = axNodes(host)
            if nodes[toggleID] != nil, nodes["orbit-receipt-task-" + task.id.uuidString] != nil { break }
        }
        try await Task.sleep(for: .milliseconds(200))
        let bounds = host.bounds.integral
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else { throw problem("Bitmap allocation failed") }
        host.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]), png.count > 8_000 else { throw problem("Rendered Orbit board is empty") }
        let renderedFile = out.appendingPathComponent("orbit-project-board-\(Int(size.width)).png")
        try png.write(to: renderedFile, options: .atomic)
        print("FIXTURE: \(renderedFile.path)")
        guard nodes[toggleID] != nil, nodes["orbit-receipt-task-" + task.id.uuidString] != nil else {
            throw problem("Native file-thread action or exact task connection is missing at \(size.width); mounted IDs: \(nodes.keys.sorted().prefix(24))")
        }
        let savedID = saved.id.uuidString
        let cardID = "capture:" + savedID
        let card = try await require("project-card-" + cardID, in: host)
        let preview = try await require("project-preview-" + cardID, in: host)
        // The same retained PDF also appears on its parent task. Scope this
        // oracle to this receipt's preview rather than the last duplicate
        // file identity encountered in the whole accessibility tree.
        let file = try await require("ai-card-file-" + savedID, in: preview)
        let select = try await require("project-select-" + cardID, in: host)
        let pin = try await require("shelf-pin-" + savedID, in: host)
        let more = try await require("project-more-" + cardID, in: host)
        try checkHeaderGeometry(card: card, select: select, pin: pin, more: more, preview: preview)
        try await checkBoardCardGeometry(capture: saved, card: card,
            contentID: "project-preview-" + cardID, titleID: "orbit-file-name-" + savedID,
            actionIDs: ["ai-card-chat-" + savedID, "ai-original-file-" + savedID,
                        "ai-download-file-" + savedID, "project-ai-make-task-" + savedID,
                        toggleID,
                        "orbit-receipt-task-" + task.id.uuidString])
        guard frame(file).height >= 90, frame(preview).height >= 90,
              frame(preview).insetBy(dx: -2, dy: -2).contains(frame(file)),
              axNodes(host)["project-preview-full-screen-" + cardID] == nil else {
            throw problem("The actual PDF must remain readable below the compact controls with its explicit thread action and verified AI reader route preserved: preview=\(frame(preview)), file=\(frame(file))")
        }
        for id in ["ai-approved-version-", "ai-file-retention-", "ai-card-chat-", "ai-original-file-",
                   "ai-download-file-"] {
            _ = try await require(id + savedID, in: host)
        }
        guard axNodes(card)["ai-work-inputs-" + savedID] == nil else {
            throw problem("Project cards must not show an Inputs action")
        }
        let taskID = "capture:" + task.id.uuidString
        let taskCard = try await require("project-card-" + taskID, in: host)
        let taskPreview = try await require("project-preview-" + taskID, in: taskCard)
        _ = try await require("ai-card-file-" + savedID, in: taskPreview)
        _ = try await require("project-task-toggle-" + taskID, in: taskCard)
        try await checkBoardCardGeometry(capture: task, card: taskCard,
            contentID: "project-preview-" + taskID, titleID: "capture-open-title-" + task.id.uuidString,
            actionIDs: ["project-task-toggle-" + taskID, "card-attachments-" + task.id.uuidString])
        guard saved.parentTaskID == task.id, frame(taskPreview).height >= 90,
              axNodes(taskCard)["project-preview-full-screen-" + taskID] == nil else {
            throw problem("A parent task's lobby card must keep its exact saved-PDF attachment preview and completion control")
        }
        let chat = try await require("ai-card-chat-" + savedID, in: host)
        guard press(chat), state.aiWorkThreadCaptureID == saved.id, state.route == .library else {
            throw problem("The lobby Chat action must open this exact file's thread without navigating the project")
        }
        state.closeAIWorkThread()
        try await settle(host)
        let threadID = "orbit-file-thread-" + savedID
        guard value(try await require(toggleID, in: host)) == "Collapsed",
              press(try await require(toggleID, in: host)) else {
            throw problem("The saved file's thread must be explicitly expandable from its anchor card")
        }
        try await settleInline(host)
        let inline = try await require(threadID, in: host)
        let producingPromptID = "orbit-file-thread-turn-" + savedID + "-chosen"
        _ = try await require(producingPromptID, in: host)
        guard value(try await require(toggleID, in: host)) == "Expanded", state.route == .library,
              state.aiWorkThreadCaptureID == nil, axNodes(inline)["project-card-" + cardID] == nil,
              axNodes(inline)[producingPromptID] == nil,
              press(try await require(toggleID, in: host)) else {
            throw problem("Inline thread disclosure must preserve the route without duplicating the selected file or opening its full conversation")
        }
        try await settleInline(host)
        guard press(try await require("orbit-receipt-task-" + task.id.uuidString, in: host)),
              state.route == .detail, state.selectedCapture?.id == task.id else {
            throw problem("The lobby's linked-task action must open the exact parent task")
        }
        try await settle(host)
        // The linked-task shortcut intentionally reveals Plan & steps. Read
        // its saved attachment by scrolling back to the top, as a user does.
        try await scrollToTop(host)
        let taskWindowFrame = window.frame, taskZoom = state.workspaceZoom.factor
        try await revealByScrolling("task-preview-full-screen", in: host)
        guard press(try await require("task-preview-full-screen", in: host)) else {
            throw problem("The linked task must retain its verified saved-PDF full-screen reader")
        }
        let pdfReader = try await requireReader()
        guard let pdfHost = pdfReader.contentView else { throw problem("The verified PDF reader has no content") }
        _ = try await require("task-full-screen-reader", in: pdfHost)
        func pdf(in view: NSView) -> PDFView? {
            (view as? PDFView) ?? view.subviews.lazy.compactMap { pdf(in: $0) }.first
        }
        for _ in 0..<35 {
            if pdf(in: pdfHost)?.document?.documentURL != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard let readerURL = pdf(in: pdfHost)?.document?.documentURL,
              let savedURL = state.store.managedURL(for: saved),
              try Data(contentsOf: readerURL) == Data(contentsOf: savedURL),
              state.selectedCapture?.id == task.id, saved.parentTaskID == task.id,
              press(try await require("task-full-screen-close", in: pdfHost)) else {
            throw problem("The parent task's full-screen PDF must read this exact approved retained copy")
        }
        try await settle(host)
        guard !pdfReader.isVisible, window.frame == taskWindowFrame, state.workspaceZoom.factor == taskZoom,
              state.route == .detail, state.selectedCapture?.id == task.id else {
            throw problem("Closing the verified task reader must preserve the parent task and workspace geometry")
        }
        state.back()
        state.workspace.selectedCaptureID = size.width > 700 ? saved.id : nil
        try await settle(host)
        guard (nodes["explorer-inspector-title"] != nil) == (size.width > 700) else { throw problem("Incorrect inspector at \(size.width)") }
        guard size.width > 700 else { return }
        func mounted(_ inspect: ([String: NSObject]) -> Bool) async throws -> Bool {
            for _ in 0..<55 {
                host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
                if inspect(axNodes(host)) { return true }
                try await Task.sleep(for: .milliseconds(35))
            }
            return false
        }
        let otherID = other.id.uuidString
        guard try await mounted({ tree in
            guard let inspector = tree["orbit-inspector-receipt-" + savedID] else { return false }
            let details = axNodes(inspector)
            return details["orbit-inspector-prompt-" + savedID] != nil
                && details["orbit-inspector-reply-" + savedID] != nil
                && details["orbit-inspector-approval-reason-" + savedID] != nil
                && details["ai-open-saved-copy-" + savedID] != nil
                && details["task-preview-full-screen"] != nil
        }) else { throw problem("Selected revision's prompt, reply, approval, verified open or full-screen action missing from the inspector") }
        state.workspace.selectedCaptureID = other.id
        guard try await mounted({ $0["explorer-inspector-title"] == nil }) else {
            throw problem("Selection outside the chosen project revealed an inspector")
        }
        _ = state.navigateProject(other.projectName)
        state.workspace.selectedCaptureID = other.id
        guard try await mounted({ tree in
            guard let inspector = tree["orbit-inspector-receipt-" + otherID] else { return false }
            let details = axNodes(inspector)
            return details["orbit-inspector-prompt-" + otherID] != nil
                && details["ai-file-retention-" + otherID] != nil
                && details["ai-open-saved-copy-" + otherID] == nil
                && details["orbit-inspector-reply-" + otherID] == nil
                && details["orbit-inspector-approval-reason-" + otherID] == nil
                && details["orbit-inspector-prompt-" + savedID] == nil
                && details["task-preview-full-screen"] == nil
        }) else { throw problem("Same-named reference inherited a saved file, reply, or approval from another project") }
    }

    struct OrdinaryProjectLineProof: Encodable {
        let width: CGFloat
        let dark: Bool
        let cardCount: Int
        let sampledRows: Int
        let connectedRows: Int
        let reachesProject: Bool
        let cardEdgeJoins: [Bool]
        let gapStrokeWidths: [CGFloat]
    }

    /// Ordinary captures have project membership but no AI turn. Exercise the
    /// real board so a decorative line cannot be mistaken for a new file link.
    static func checkOrdinaryProjectLines(state: AppState, theme: ThemeSettings, base: Date, out: URL) async throws {
        let project = "Ordinary project lines"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        let image = try await state.store.importData(imageFixture(), filename: "Cedar reference.png",
            at: base.addingTimeInterval(-20), projectName: project)
        let text = try state.store.capture(text: "Compare the paper samples with the cover proof before Friday.",
            at: base.addingTimeInterval(-40))[0]
        try state.store.setOrganization(text, pinned: false, projectName: project)
        let task = try state.store.createTask(text: "Request a print estimate", at: base.addingTimeInterval(-60), projectName: project)
        let items = [image, text, task]
        guard items.allSatisfy({ $0.aiWork == nil && $0.projectName == project }) else {
            throw problem("The ordinary project fixture must contain no producing turn or AI relationship")
        }
        let originalDarkMode = theme.darkModeEnabled
        defer { theme.setDarkMode(originalDarkMode) }
        let groupID = WorkspaceSnapshot.projectKey(project)
        var proofs: [OrdinaryProjectLineProof] = []
        for (width, dark) in [(CGFloat(400), false), (CGFloat(1024), false),
                              (CGFloat(400), true), (CGFloat(1024), true)] {
            theme.setDarkMode(dark)
            state.openLibrary(); state.navigateWorkspaceMode(.collection); state.filter = .all
            state.workspace.showsOrbitProjectBoard = true
            _ = state.navigateProject(project)
            state.workspace.selectedCaptureID = nil
            // The taller offscreen fixture exposes all three actual card edges
            // together. It qualifies responsive width, not a default Mac height.
            let size = NSSize(width: width, height: 1400)
            let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -12000, y: -12000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(dark ? .dark : .light))
            host.frame = NSRect(origin: .zero, size: size); host.sizingOptions = []
            host.autoresizingMask = [.width, .height]; window.contentView = host
            window.setContentSize(size); window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            _ = try await require("card-media-ready-" + image.id.uuidString, in: host)
            try await settleInline(host)
            let group = try await require("orbit-project-group-" + groupID, in: host)
            let header = try await require("orbit-project-toggle-" + groupID, in: host)
            var cards: [NSObject] = []
            for item in items { cards.append(try await require("project-card-capture:" + item.id.uuidString, in: group)) }
            for (item, card) in zip(items, cards) {
                let itemID = ProjectWorkspaceItem.capture(item).id
                let titleID = item === task ? "capture-open-title-" + item.id.uuidString : nil
                let contentID = item === image ? "project-preview-" + itemID
                    : item === text ? "project-details-" + itemID : "capture-open-title-" + item.id.uuidString
                try await checkBoardCardGeometry(capture: item, card: card, contentID: contentID,
                    titleID: titleID,
                    actionIDs: item === task ? ["project-task-toggle-" + itemID] : [],
                    contentBelowControls: item !== task)
            }
            let initial = frame(cards[0])
            guard !axNodes(group).keys.contains(where: { $0.hasPrefix("orbit-file-thread-toggle-") }),
                  cards.allSatisfy({ frame($0).width >= 240 }) else {
                throw problem("Ordinary cards must keep readable widths without invented AI thread actions")
            }
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds.integral) else {
                throw problem("Ordinary project screenshot allocation failed")
            }
            host.cacheDisplay(in: host.bounds.integral, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]), png.count > 8_000 else {
                throw problem("Ordinary project screenshot is empty")
            }
            try png.write(to: out.appendingPathComponent("orbit-project-lines-\(Int(width))-\(dark ? "dark" : "light").png"), options: .atomic)
            proofs.append(try checkOrdinaryProjectLinePixels(bitmap: bitmap, host: host, group: group,
                header: header, cards: cards, width: width, dark: dark))

            let selectID = "project-select-capture:" + image.id.uuidString
            try await click(require(selectID, in: host), window: window, queued: true)
            try await settleInline(host)
            guard value(try await require(selectID, in: host)) == "Selected", state.route == .library else {
                throw problem("A project line intercepted the ordinary card's native selection target")
            }
            try await click(require("orbit-project-toggle-" + groupID, in: host), window: window, queued: true)
            try await settleInline(host)
            guard value(try await require("orbit-project-toggle-" + groupID, in: host)) == "Collapsed",
                  items.allSatisfy({ axNodes(host)["project-card-capture:" + $0.id.uuidString] == nil }),
                  axNodes(host)["caption-delete-selected"] == nil else {
                throw problem("Folding a lined project must remove its cards and hidden destructive selection")
            }
            try await click(require("orbit-project-toggle-" + groupID, in: host), window: window, queued: true)
            try await settleInline(host)
            let restored = frame(try await require("project-card-capture:" + image.id.uuidString, in: host))
            guard abs(restored.minX - initial.minX) < 1, abs(restored.maxY - initial.maxY) < 1,
                  abs(restored.width - initial.width) < 1, abs(restored.height - initial.height) < 1 else {
                throw problem("Project disclosure must not shift or resize its first ordinary card")
            }
            if value(try await require(selectID, in: host)) == "Selected" {
                guard press(try await require(selectID, in: host)) else { throw problem("Cannot clear the fixture selection") }
                try await settleInline(host)
            }
            let preview = try await require("project-preview-capture:" + image.id.uuidString, in: host)
            let source = try checkInlineDragPayload(preview: preview, in: host, expected: [image], state: state)
            let box = frame(preview)
            guard let dragDown = NSEvent.mouseEvent(with: .leftMouseDown,
                location: window.convertPoint(fromScreen: CGPoint(x: box.midX, y: box.midY)), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), source.acceptsContentDrag(dragDown) else {
                throw problem("An ordinary lined image must retain its eligible native drag surface")
            }
            try await click(preview, window: window, queued: true)
            try await settleInline(host)
            if width > 700 {
                guard state.route == .library, state.workspace.selectedCaptureID == image.id else {
                    throw problem("A wide lined image must still preview that exact capture in the inspector")
                }
            } else {
                guard state.route == .detail, state.selectedCapture?.id == image.id else {
                    throw problem("A compact lined image must still open that exact capture")
                }
                state.back(); try await settleInline(host)
                _ = try await require("project-card-capture:" + image.id.uuidString, in: host)
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(proofs).write(to: out.appendingPathComponent("ordinary-project-line-pixels.json"), options: .atomic)
        print("PASS: Ordinary Orbit project rails visibly join the project and three non-AI cards at 400/1024 light/dark; native selection, project disclosure, stable geometry, exact image drag writers and compact/wide preview remain usable.")
    }

    /// A single actual-pixel component must reach the real project header and
    /// every ordinary card. Isolated short ribbons cannot satisfy this proof.
    static func checkOrdinaryProjectLinePixels(bitmap: NSBitmapImageRep, host: NSView, group: NSObject,
                                               header: NSObject, cards: [NSObject], width: CGFloat,
                                               dark: Bool) throws -> OrdinaryProjectLineProof {
        guard let window = host.window else { throw problem("Project-line render has no native window") }
        let project = frame(header), frames = cards.map(frame).sorted { $0.maxY > $1.maxY }
        guard let last = frames.last, frames.count == 3 else { throw problem("Project-line fixture lost an ordinary card") }
        let visible = window.convertToScreen(host.convert(host.bounds, to: nil))
        let left = max(frame(group).minX + 2, visible.minX + 2)
        let right = frames.map(\.minX).min()! - 0.25
        let bottom = last.midY, top = project.midY
        guard right - left >= 8, bottom >= visible.minY, top <= visible.maxY,
              frames.allSatisfy({ abs($0.minX - project.minX) <= 2 }) else {
            throw problem("Ordinary cards need their own visible project-line gutter: project=\(project), cards=\(frames)")
        }
        let pixels = try largestGutterComponent(bitmap: bitmap, host: host,
            left: left, right: right, bottom: bottom, top: top)
        let points = pixels.cells.map(pixels.point)
        let reachesProject = points.contains { abs($0.y - project.midY) <= 2 && abs($0.x - project.minX) <= 2 }
        let joins = frames.map { card in
            points.contains { abs($0.x - card.minX) <= 2 && $0.y >= card.midY && $0.y <= card.maxY - 1 }
        }
        let rows = pixels.occupiedRows
        let span = rows.min().flatMap { low in rows.max().map { $0 - low + 1 } } ?? 0
        let connected = rows.count
        var widths: [CGFloat] = []
        var upper = project
        for card in frames {
            let gapY = (upper.minY + card.maxY) / 2
            let row = Int((gapY - bottom).rounded())
            let xs = pixels.cells.filter { $0 / pixels.columns == row }.map { $0 % pixels.columns }
            guard let lo = xs.min(), let hi = xs.max() else {
                throw problem("The project rail disappears in a real gap between its header/cards")
            }
            widths.append(CGFloat(hi - lo + 1) / 2)
            upper = card
        }
        let proof = OrdinaryProjectLineProof(width: width, dark: dark, cardCount: frames.count,
            sampledRows: span, connectedRows: connected, reachesProject: reachesProject,
            cardEdgeJoins: joins, gapStrokeWidths: widths)
        guard reachesProject, joins.allSatisfy({ $0 }), span > 50,
              connected >= Int(ceil(Double(span) * 0.97)), widths.allSatisfy({ $0 > 0 && $0 <= 4 }) else {
            throw problem("A thin continuous project line must visibly reach the header and every ordinary card: \(proof)")
        }
        return proof
    }

    /// Real production board, synthetic local receipts, offscreen non-key windows.
    /// AXPress verifies accessible actions; physical Tab/Space and Finder drops
    /// remain separate UI qualification rather than being inferred from it.
    static func checkInlineFileThreads(state: AppState, theme: ThemeSettings, base: Date, out: URL) async throws {
        let project = "Inline thread proof", foreignProject = "Other thread proof"
        try state.workspace.createProject(name: project, colorHex: "7568D8")
        try state.workspace.createProject(name: foreignProject, colorHex: "4D8976")
        let coverBytes = try pdfCover()
        let socialBytes = try imageFixture()
        let captionBytes = Data("Pocket-sized notes for a slower world.".utf8)
        let currentPrompt = """
        Make Cedar larger and create a social tile. Keep the forest-green circle and generous margins from the approved cover, with a readable title and quiet supporting text.

        Prepare the editable cover PDF and a separate social image. The client needs both files for different destinations, so preserve their names and keep each output linked to this exact request. Do not replace the earlier saved proof or its short caption.

        Use warm paper tones, a restrained green palette and consistent spacing. Check the smallest text on the social image, keep the cover artwork centered, and leave room around the title at narrow sizes. The review should make it clear which prompt produced each file and allow the saved original to be opened without changing the project selection.

        Final acceptance note: retain the Cedar leaf mark beside the closing line.
        """
        func exchange(_ turn: String, at offset: Double, project destination: String,
                      outputs: [AIWorkReceipt.Output]) async throws -> [Capture] {
            try await state.store.importAIWork(AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Fictional/InlineThread",
                threadID: "inline-thread-fixture", threadTitle: "Cedar cover exploration", parentThreadID: nil,
                turnID: turn, occurredAt: base.addingTimeInterval(offset),
                prompt: turn == "current" ? currentPrompt : turn == "earlier"
                    ? "Create the first Cedar cover and a short caption." : "Make Cedar larger and create a social tile.",
                outputs: outputs), projectName: destination)
        }
        let earlier = try await exchange("earlier", at: -180, project: project, outputs: [
            .init(id: "early-cover", path: "Deliverables/Cedar cover.pdf", operation: "created", content: coverBytes),
            .init(id: "caption", path: "Deliverables/Cedar caption.txt", operation: "created", content: captionBytes)])
        let current = try await exchange("current", at: -120, project: project, outputs: [
            .init(id: "cover", path: "Deliverables/Cedar cover.pdf", operation: "updated", content: coverBytes),
            .init(id: "social", path: "Deliverables/Cedar social.png", operation: "created", content: socialBytes)])
        let missing = try await exchange("missing", at: -150, project: project, outputs: [
            .init(id: "reference", path: "Deliverables/Missing proof.pdf", operation: "updated", content: nil)])
        let foreign = try await exchange("foreign", at: -90, project: foreignProject, outputs: [
            .init(id: "foreign", path: "Deliverables/Foreign proof.pdf", operation: "created", content: coverBytes)])
        let deleted = try await exchange("deleted", at: -160, project: project, outputs: [
            .init(id: "deleted", path: "Deliverables/Removed proof.pdf", operation: "created", content: coverBytes)])
        guard let anchor = current.first(where: { $0.aiWork?.outputID == "cover" }),
              let sibling = current.first(where: { $0.aiWork?.outputID == "social" }),
              let old = earlier.first(where: { $0.aiWork?.outputID == "early-cover" }),
              let caption = earlier.first(where: { $0.aiWork?.outputID == "caption" }),
              let missingFile = missing.first, let foreignFile = foreign.first, let deletedFile = deleted.first else {
            throw problem("Inline-thread synthetic receipts are incomplete")
        }
        try state.store.moveToTrash(deletedFile)
        let originalStyle = theme.workspaceStyle
        let originalDarkMode = theme.darkModeEnabled
        defer { theme.setWorkspaceStyle(originalStyle); theme.setDarkMode(originalDarkMode) }
        var connectionProofs: [InlineThreadPixelProof] = []
        let variants: [(WorkspaceStyle, CGFloat, Bool)] = [
            (.orbit, 400, false), (.orbit, 1024, false), (.orbit, 400, true), (.orbit, 1024, true),
            (.devin, 400, true), (.devin, 1024, true)
        ]
        for (style, width, dark) in variants {
            theme.setWorkspaceStyle(style)
            if style == .devin {
                guard theme.darkModeEnabled else { throw problem("DAVin should open its real project board in dark mode") }
            }
            theme.setDarkMode(dark)
            state.openLibrary(); state.navigateWorkspaceMode(.collection); state.filter = .all
            state.workspace.showsOrbitProjectBoard = true
            _ = state.navigateProject(project)
            state.workspace.selectedCaptureID = nil
            let size = NSSize(width: width, height: 820)
            let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -12000, y: -12000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(dark ? .dark : .light))
            host.frame = NSRect(origin: .zero, size: size); host.sizingOptions = []
            host.autoresizingMask = [.width, .height]; window.contentView = host
            window.setContentSize(size); window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }
            let anchorID = "project-card-capture:" + anchor.id.uuidString
            let toggleID = "orbit-file-thread-toggle-" + anchor.id.uuidString
            let threadID = "orbit-file-thread-" + anchor.id.uuidString
            let producingPromptID = "orbit-file-thread-turn-" + anchor.id.uuidString + "-current"
            let anchorCard = try await require(anchorID, in: host)
            let anchorPreview = try await require("project-preview-capture:" + anchor.id.uuidString, in: anchorCard)
            // This identifier exists only after verified image/text decoding;
            // require's bounded wait cannot mistake the loading spinner for art.
            _ = try await require("ai-card-file-" + anchor.id.uuidString, in: anchorPreview)
            try await settle(host)
            let closedPrompt = try await require(producingPromptID, in: host)
            let closedPromptText = try await require(producingPromptID + "-text", in: closedPrompt)
            guard frame(closedPrompt).minY >= frame(anchorCard).maxY + 2,
                  abs(frame(closedPrompt).minX - frame(anchorCard).minX) <= 2,
                  abs(frame(closedPrompt).width - frame(anchorCard).width) <= 2,
                  frame(closedPrompt).insetBy(dx: -1, dy: -1).contains(frame(closedPromptText)),
                  window.frame.insetBy(dx: -1, dy: -1).contains(frame(closedPrompt)),
                  (label(closedPromptText) + " " + value(closedPromptText)).contains("Make Cedar larger and create a social tile.") else {
                throw problem("The exact producing prompt must be readable above its full-width file card before opening history")
            }
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds.integral) {
                host.cacheDisplay(in: host.bounds.integral, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    out.appendingPathComponent("\(style.rawValue)-prompt-first-\(Int(width))\(dark ? "-dark" : "").png"))
            } else { throw problem("The closed prompt-first board must produce a native screenshot") }
            let toggle = try await require(toggleID, in: anchorCard)
            guard axNodes(host)[threadID] == nil, label(toggle).contains("Open thread"),
                  state.aiWorkThreadCaptureID == nil else {
                throw problem("A closed thread must be an explicit accessible action inside its actual anchor card")
            }
            let initialAnchor = frame(anchorCard)
            let initialPrompt = frame(closedPrompt)
            guard press(toggle) else { throw problem("The inline thread toggle must support native accessible activation") }
            try await settleInline(host)
            var thread = try await require(threadID, in: host)
            let expanded = axNodes(thread)
            guard expanded[anchorID] == nil, expanded[producingPromptID] == nil,
                  expanded["project-card-capture:" + sibling.id.uuidString] != nil,
                  expanded["project-card-capture:" + old.id.uuidString] != nil,
                  expanded["project-card-capture:" + caption.id.uuidString] != nil,
                  expanded["project-card-capture:" + missingFile.id.uuidString] != nil,
                  expanded["project-card-capture:" + foreignFile.id.uuidString] == nil,
                  expanded["project-card-capture:" + deletedFile.id.uuidString] == nil,
                  !expanded.keys.contains(where: { $0.hasPrefix("orbit-file-thread-toggle-") }),
                  state.route == .library, state.aiWorkThreadCaptureID == nil,
                  label(try await require(toggleID, in: host)).contains("Close thread") else {
                throw problem("Inline history must show siblings and earlier records once, excluding its anchor, other projects and removed files")
            }
            let expandedAnchor = frame(try await require(anchorID, in: host))
            let expandedPrompt = frame(try await require(producingPromptID, in: host))
            guard abs(expandedAnchor.minX - initialAnchor.minX) < 1,
                  abs(expandedAnchor.maxY - initialAnchor.maxY) < 1,
                  abs(expandedAnchor.width - initialAnchor.width) < 1,
                  abs(expandedAnchor.height - initialAnchor.height) < 1,
                  abs(expandedPrompt.minX - initialPrompt.minX) < 1,
                  abs(expandedPrompt.minY - initialPrompt.minY) < 1,
                  abs(expandedPrompt.width - initialPrompt.width) < 1,
                  abs(expandedPrompt.height - initialPrompt.height) < 1,
                  expandedPrompt.minY >= expandedAnchor.maxY + 2 else {
                throw problem("Expanding a file's history must preserve its one producing prompt above the stable anchor card")
            }
            // Capture the actual settled board before selection, scrolling
            // or navigation changes its initial open-thread presentation.
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds.integral) else {
                throw problem("Open-thread screenshot allocation failed")
            }
            host.cacheDisplay(in: host.bounds.integral, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]), png.count > 8_000 else {
                throw problem("The open-thread screenshot is empty")
            }
            let screenshot = out.appendingPathComponent("\(style.rawValue)-file-thread-\(Int(width))\(dark ? "-dark" : "").png")
            try png.write(to: screenshot, options: .atomic)
            print("FIXTURE: \(screenshot.path)")
            let producingPrompt = try await require(producingPromptID, in: host)
            connectionProofs.append(try checkInlineConnectionPixels(bitmap: bitmap, host: host,
                board: try await require("orbit-project-board", in: host), anchor: try await require(anchorID, in: host),
                prompt: producingPrompt,
                projectHeader: try await require("orbit-project-toggle-" + WorkspaceSnapshot.projectKey(project), in: host),
                dark: dark, width: width))
            // Real AppKit mouse delivery must still reach a card's independent
            // selection target while the measured connection is mounted.
            let anchorSelectID = "project-select-capture:" + anchor.id.uuidString
            try await click(require(anchorSelectID, in: host), window: window, queued: true)
            try await settleInline(host)
            guard value(try await require(anchorSelectID, in: host)) == "Selected",
                  state.workspace.selectedCaptureID == anchor.id, state.route == .library else {
                throw problem("The connection intercepted the anchor selection control")
            }
            if width == 400 && !dark {
                try await checkProducingPromptDisclosure(host: host, window: window, anchor: anchor,
                    promptID: producingPromptID, threadID: threadID, toggleID: toggleID,
                    selectedID: anchorSelectID, expectedPrompt: currentPrompt, expectedBytes: coverBytes, state: state, out: out)
                thread = try await require(threadID, in: host)
                try await revealInlineControl(anchorSelectID, in: host, within: "orbit-project-board")
            }
            try await click(require(anchorSelectID, in: host), window: window, queued: true)
            try await settleInline(host)
            guard value(try await require(anchorSelectID, in: host)) != "Selected" else {
                throw problem("The connection intercepted deselecting the anchor")
            }
            // No invented retained original or full-screen action for the reference.
            let missingCard = try await require("project-card-capture:" + missingFile.id.uuidString, in: thread)
            guard state.store.managedURL(for: missingFile) == nil,
                  axNodes(missingCard)["ai-open-saved-copy-" + missingFile.id.uuidString] == nil,
                  axNodes(missingCard)["project-preview-full-screen-capture:" + missingFile.id.uuidString] == nil else {
                throw problem("A missing historical copy must remain an honest file reference")
            }
            guard state.workspace.selectedCaptureID == anchor.id else {
                throw problem("Opening a thread must preview its deliverable without navigating")
            }
            let siblingCard = try await require("project-card-capture:" + sibling.id.uuidString, in: thread)
            let siblingSelect = try await require("project-select-capture:" + sibling.id.uuidString, in: siblingCard)
            guard press(siblingSelect) else { throw problem("Inline file selection is not accessible") }
            try await settleInline(host)
            guard value(try await require("project-select-capture:" + sibling.id.uuidString, in: thread)) == "Selected",
                  state.route == .library, state.workspace.selectedCaptureID == anchor.id else {
                throw problem("Inline file selection must remain independent from preview and navigation")
            }
            let siblingPreview = try await require("project-preview-capture:" + sibling.id.uuidString, in: thread)
            try checkInlineDragPayload(preview: siblingPreview, in: host, expected: [sibling], state: state)
            guard press(try await require("project-select-capture:" + sibling.id.uuidString, in: thread)) else {
                throw problem("Inline file selection could not be cleared")
            }
            if dark {
                // Dark mode exercises the same real decoration and independent
                // controls; the longer navigation/filter matrix follows below
                // in each light-width case rather than repeating it needlessly.
                try await click(require(toggleID, in: host), window: window, queued: true)
                try await settleInline(host)
                guard axNodes(host)[threadID] == nil,
                      axNodes(host)[producingPromptID] != nil,
                      label(try await require(toggleID, in: host)).contains("Open thread") else {
                    throw problem("The visible connection intercepted the native close-thread click")
                }
                continue
            }
            // Exercise the same native mouse click contract as the lobby: wide
            // inspect, compact open. Scroll only this fixture's reading pane.
            try await revealInlineControl("project-preview-capture:" + sibling.id.uuidString, in: host, within: threadID)
            let visiblePreview = try await require("project-preview-capture:" + sibling.id.uuidString, in: host)
            let dragSource = try checkInlineDragPayload(preview: visiblePreview, in: host, expected: [sibling], state: state)
            let visiblePreviewFrame = frame(visiblePreview)
            let dragPoint = window.convertPoint(fromScreen: CGPoint(x: visiblePreviewFrame.midX, y: visiblePreviewFrame.midY))
            guard let dragPress = NSEvent.mouseEvent(with: .leftMouseDown, location: dragPoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), dragSource.acceptsContentDrag(dragPress) else {
                throw problem("The connected file preview must retain an eligible visible native drag region")
            }
            let beforeClick = state.route
            try await click(try await require("project-preview-capture:" + sibling.id.uuidString, in: try await require(threadID, in: host)), window: window)
            try await settleInline(host)
            if width > 700 {
                guard beforeClick == .library, state.route == .library,
                      state.workspace.selectedCaptureID == sibling.id,
                      axNodes(host)["orbit-inspector-receipt-" + sibling.id.uuidString] != nil else {
                    throw problem("A wide inline sibling click must inspect that exact saved file")
                }
                // Earlier revisions must also be eligible for the inspector,
                // even though they are intentionally absent from the lobby.
                try await revealInlineControl("project-preview-capture:" + old.id.uuidString, in: host, within: threadID)
                try await click(try await require("project-preview-capture:" + old.id.uuidString, in: try await require(threadID, in: host)), window: window)
                try await settleInline(host)
                guard state.route == .library, state.workspace.selectedCaptureID == old.id,
                      axNodes(host)["orbit-inspector-receipt-" + old.id.uuidString] != nil else {
                    throw problem("A historical inline revision must inspect its original capture identity")
                }
            } else {
                guard state.route == .detail, state.selectedCapture?.id == sibling.id else {
                    throw problem("A compact inline sibling click must open that exact saved file")
                }
                state.back(); try await settleInline(host)
                guard state.route == .library, axNodes(host)[threadID] != nil,
                      value(try await require(toggleID, in: host)) == "Expanded" else {
                    throw problem("Back from an inline file must return to the same open thread")
                }
            }
            guard press(try await require(toggleID, in: host)) else { throw problem("The open thread could not be closed") }
            try await settleInline(host)
            guard axNodes(host)[threadID] == nil,
                  axNodes(host)[producingPromptID] != nil,
                  label(try await require(toggleID, in: host)).contains("Open thread") else {
                throw problem("Closing inline history must remove its controls and restore the anchor action")
            }
            // Rapid reversal exercises the actual observable disclosure state.
            guard press(try await require(toggleID, in: host)), press(try await require(toggleID, in: host)) else {
                throw problem("The thread toggle must remain actionable during rapid reversal")
            }
            try await settleInline(host)
            guard axNodes(host)[threadID] == nil, axNodes(host)[producingPromptID] != nil else {
                throw problem("Rapid reversal must remove inline history while retaining its producing prompt")
            }
            state.workspace.selectedCaptureID = nil
            state.filter = .files
            try await settleInline(host)
            guard press(try await require(toggleID, in: host)) else { throw problem("A filtered file's thread must remain actionable") }
            try await settleInline(host)
            let filtered = axNodes(try await require(threadID, in: host))
            guard filtered["project-card-capture:" + sibling.id.uuidString] == nil,
                  filtered["project-card-capture:" + caption.id.uuidString] != nil,
                  filtered["project-card-capture:" + old.id.uuidString] != nil,
                  press(try await require(toggleID, in: host)) else {
                throw problem("Inline history must obey the board's Files filter: exclude image captures while keeping saved text documents")
            }
            try await settleInline(host)
            state.filter = .all
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(connectionProofs).write(to: out.appendingPathComponent("inline-thread-connection-pixels.json"), options: .atomic)
        print("PASS: Inline Orbit and DAVin file threads verified visible continuous prompt/file joins in light/dark at 400/1024, native selection/disclosure clicks, scoped siblings/history, missing/deleted exclusions, independent selection, native drag writers, wide inspector and compact Back.")
    }

    /// The prompt is an independent reading control. Expanding it must expose
    /// the saved words without selecting a different file or opening a reader.
    static func checkProducingPromptDisclosure(host: NSView, window: NSWindow, anchor: Capture,
                                              promptID: String, threadID: String, toggleID: String,
                                              selectedID: String, expectedPrompt: String, expectedBytes: Data,
                                              state: AppState, out: URL) async throws {
        guard expectedPrompt.count > 650, let originalURL = state.store.managedURL(for: anchor) else {
            throw problem("Prompt disclosure QA needs a long exact prompt and a retained original file")
        }
        let bodyID = promptID + "-text", expandID = promptID + "-expand"
        let collapsedHeight = frame(try await require(bodyID, in: host)).height
        @MainActor func pressVisible(_ id: String) async throws {
            try await revealInlineControl(id, in: host, within: "orbit-project-board")
            let control = try await require(id, in: host)
            guard frame(control).width >= 31.5, frame(control).height >= 31.5,
                  window.frame.insetBy(dx: -1, dy: -1).contains(frame(control)), press(control) else {
                throw problem("The visible prompt/history action must retain its real 32-point native target: " + id)
            }
            try await settleInline(host)
        }
        guard label(try await require(expandID, in: host)) == "Read more" else {
            throw problem("A long producing prompt must offer a clearly named disclosure")
        }
        try await pressVisible(expandID)
        let expandedText = try await require(bodyID, in: host)
        let expandedHeight = frame(expandedText).height
        let expandedControl = try await require(expandID, in: host)
        @MainActor func rawMetadata(_ object: NSObject, _ name: String) -> [String: Any] {
            let selector = NSSelectorFromString(name)
            let raw = object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
            let text = (raw as? String) ?? (raw as? NSAttributedString)?.string ?? ""
            return ["type": raw.map { String(reflecting: type(of: $0)) } ?? "nil",
                    "text": text, "length": text.count,
                    "equalsExpected": text == expectedPrompt, "containsExpected": text.contains(expectedPrompt)]
        }
        let combinedText = label(expandedText) + " " + value(expandedText)
        let evidence: [String: Any] = [
            "bodyClass": String(reflecting: type(of: expandedText)),
            "bodyFrame": NSStringFromRect(frame(expandedText)),
            "collapsedHeight": collapsedHeight, "expandedHeight": expandedHeight,
            "heightGrew": expandedHeight > collapsedHeight + 20,
            "bodyLabel": label(expandedText), "bodyValue": value(expandedText),
            "bodyLabelRaw": rawMetadata(expandedText, "accessibilityLabel"),
            "bodyTitleRaw": rawMetadata(expandedText, "accessibilityTitle"),
            "bodyValueRaw": rawMetadata(expandedText, "accessibilityValue"),
            "bodyRoleRaw": rawMetadata(expandedText, "accessibilityRole"),
            "combinedText": combinedText, "combinedEqualsExpected": combinedText == expectedPrompt,
            "combinedContainsExpected": combinedText.contains(expectedPrompt),
            "expectedPromptLength": expectedPrompt.count, "expectedPrompt": expectedPrompt,
            "buttonClass": String(reflecting: type(of: expandedControl)),
            "buttonFrame": NSStringFromRect(frame(expandedControl)),
            "buttonLabel": label(expandedControl), "buttonState": value(expandedControl),
            "buttonLabelRaw": rawMetadata(expandedControl, "accessibilityLabel"),
            "buttonTitleRaw": rawMetadata(expandedControl, "accessibilityTitle"),
            "buttonValueRaw": rawMetadata(expandedControl, "accessibilityValue")
        ]
        try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
            .write(to: out.appendingPathComponent("orbit-prompt-disclosure-400.json"), options: .atomic)
        print("PROMPT DISCLOSURE: height=\(collapsedHeight)->\(expandedHeight), fullText=\(combinedText.contains(expectedPrompt)), button=\(label(expandedControl)), state=\(value(expandedControl))")
        guard expandedHeight > collapsedHeight + 20,
              (label(expandedText) + " " + value(expandedText)).contains(expectedPrompt),
              label(try await require(expandID, in: host)) == "Show less" else {
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds.integral) {
                host.cacheDisplay(in: host.bounds.integral, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    out.appendingPathComponent("orbit-prompt-disclosure-failure-400.png"))
            }
            throw problem("Read more must expose the complete saved prompt, including its final acceptance note")
        }
        // The expanded card (including its controls) can be taller than the
        // board viewport. Reveal the complete reading text; independent
        // disclosure and file actions below are scrolled to and clicked.
        try await revealInlineControl(bodyID, in: host, within: "orbit-project-board")
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds.integral) else {
            throw problem("The expanded producing prompt needs its native render evidence")
        }
        host.cacheDisplay(in: host.bounds.integral, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to:
            out.appendingPathComponent("orbit-prompt-expanded-400.png"))
        try await pressVisible(toggleID)
        guard axNodes(host)[threadID] == nil,
              label(try await require(expandID, in: host)) == "Show less",
              abs(frame(try await require(bodyID, in: host)).height - expandedHeight) < 1 else {
            throw problem("Closing file history must retain the expanded producing prompt and its reading height")
        }
        try await pressVisible(toggleID)
        let reopenedThread = try await require(threadID, in: host)
        guard axNodes(reopenedThread)[promptID] == nil,
              label(try await require(expandID, in: host)) == "Show less",
              abs(frame(try await require(bodyID, in: host)).height - expandedHeight) < 1 else {
            throw problem("Reopening history must retain one expanded prompt instead of duplicating or collapsing it")
        }
        try await pressVisible(expandID)
        guard label(try await require(expandID, in: host)) == "Read more",
              abs(frame(try await require(bodyID, in: host)).height - collapsedHeight) < 1,
              value(try await require(selectedID, in: host)) == "Selected",
              state.route == .library, state.aiWorkThreadCaptureID == nil,
              state.workspace.selectedCaptureID == anchor.id,
              state.store.currentCapture(id: anchor.id) === anchor,
              anchor.aiWork?.prompt == expectedPrompt,
              AIWorkFileRetention(capture: anchor).hasSavedCopy,
              state.store.managedURL(for: anchor) == originalURL,
              try Data(contentsOf: originalURL) == expectedBytes else {
            throw problem("Prompt disclosure must preserve selected capture identity, exact saved PDF bytes, prompt and project route")
        }
    }

    struct InlineThreadPixelProof: Encodable {
        let width: CGFloat
        let dark: Bool
        let gutterWidth: CGFloat
        let sampledRows: Int
        let connectedRows: Int
        let reachesAnchor: Bool
        let reachesPrompt: Bool
    }

    /// Inspect pixels from the production board, not a re-rendered Shape or a
    /// copy of its coordinates. One foreground component must join the actual
    /// anchor and producing-prompt edges through the otherwise empty gutter.
    static func checkInlineConnectionPixels(bitmap: NSBitmapImageRep, host: NSView, board: NSObject,
                                             anchor: NSObject, prompt: NSObject, projectHeader: NSObject, dark: Bool,
                                             width: CGFloat) throws -> InlineThreadPixelProof {
        guard let window = host.window else { throw problem("Connection render has no native window") }
        let card = frame(anchor), producing = frame(prompt), boardFrame = frame(board)
        let visible = window.convertToScreen(host.convert(host.bounds, to: nil))
        let leftEdge = min(card.minX, producing.minX)
        // The project-membership rail has its own outer lane. Inspect the
        // nested AI lane independently so that a project line cannot stand in
        // for a missing producing-prompt connection.
        let left = max(boardFrame.minX + 2, visible.minX + 2, frame(projectHeader).minX + 2)
        let right = leftEdge - 0.5
        let bottom = min(card.midY, producing.midY)
        let top = max(card.midY, producing.midY)
        guard abs(card.minX - producing.minX) <= 2, right - left >= 8,
              bottom >= visible.minY, top <= visible.maxY, top - bottom > 25 else {
            throw problem("The actual file and prompt need a visible, reserved connection gutter: card=\(card), prompt=\(producing), board=\(boardFrame)")
        }
        let pixels = try largestGutterComponent(bitmap: bitmap, host: host,
            left: left, right: right, bottom: bottom, top: top)
        let columns = pixels.columns, rows = pixels.rows, best = pixels.cells
        let connectedRows = Set(best.map { $0 / columns }).count
        func reaches(_ node: CGRect) -> Bool {
            let expectedRow = (node.midY - bottom).rounded()
            return best.contains { cell in
                abs(CGFloat(cell / columns) - expectedRow) <= 1
                    && abs(left + CGFloat(cell % columns) / 2 - node.minX) <= 2
            }
        }
        let reachesAnchor = reaches(card), reachesPrompt = reaches(producing)
        let proof = InlineThreadPixelProof(width: width, dark: dark, gutterWidth: right - left,
            sampledRows: rows, connectedRows: connectedRows, reachesAnchor: reachesAnchor, reachesPrompt: reachesPrompt)
        guard connectedRows >= Int(ceil(Double(rows) * 0.97)), reachesAnchor, reachesPrompt else {
            throw problem("A continuous visible gutter connection must reach both the actual file and producing prompt: \(proof)")
        }
        return proof
    }

    struct GutterPixelComponent {
        let left: CGFloat
        let bottom: CGFloat
        let columns: Int
        let rows: Int
        let cells: Set<Int>
        var occupiedRows: Set<Int> { Set(cells.map { $0 / columns }) }
        func point(for cell: Int) -> CGPoint {
            CGPoint(x: left + CGFloat(cell % columns) / 2, y: bottom + CGFloat(cell / columns))
        }
    }

    /// One sampling implementation serves both semantic lanes. It reads actual
    /// native pixels and never imports a production line/path coordinate.
    static func largestGutterComponent(bitmap: NSBitmapImageRep, host: NSView,
                                       left: CGFloat, right: CGFloat, bottom: CGFloat,
                                       top: CGFloat) throws -> GutterPixelComponent {
        guard let window = host.window else { throw problem("A pixel gutter needs its own native window") }
        guard left < right, bottom < top else { throw problem("A pixel gutter needs a nonempty native region") }
        func color(_ screen: CGPoint) -> NSColor? {
            let point = host.convert(window.convertPoint(fromScreen: screen), from: nil)
            guard host.bounds.contains(point) else { return nil }
            let horizontal = (point.x - host.bounds.minX) / host.bounds.width
            let vertical = (host.isFlipped ? point.y - host.bounds.minY : host.bounds.maxY - point.y) / host.bounds.height
            return bitmap.colorAt(x: min(bitmap.pixelsWide - 1, max(0, Int(horizontal * CGFloat(bitmap.pixelsWide)))),
                                  y: min(bitmap.pixelsHigh - 1, max(0, Int(vertical * CGFloat(bitmap.pixelsHigh)))))?
                .usingColorSpace(.deviceRGB)
        }
        let columns = Int(ceil((right - left) * 2)) + 1
        let rows = Int(ceil(top - bottom)) + 1
        var foreground = Set<Int>()
        for row in 0..<rows {
            let y = min(top, bottom + CGFloat(row))
            guard let background = color(CGPoint(x: left, y: y)) else {
                throw problem("Cannot inspect the board's own gutter background")
            }
            for column in 0..<columns {
                let x = min(right, left + CGFloat(column) / 2)
                guard let pixel = color(CGPoint(x: x, y: y)) else { continue }
                let contrast = max(abs(pixel.redComponent - background.redComponent),
                    abs(pixel.greenComponent - background.greenComponent), abs(pixel.blueComponent - background.blueComponent))
                // A visible mark needs materially more contrast than the faint
                // project-group wash. This is a visual acceptance threshold,
                // independent of the connector's fill, width and path formula.
                if contrast >= 0.09 { foreground.insert(row * columns + column) }
            }
        }
        var best = Set<Int>()
        while let seed = foreground.first {
            var component: Set<Int> = [seed], queue = [seed], cursor = 0
            foreground.remove(seed)
            while cursor < queue.count {
                let cell = queue[cursor]; cursor += 1
                let row = cell / columns, column = cell % columns
                for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                    let nextRow = row + dy, nextColumn = column + dx
                    guard nextRow >= 0, nextRow < rows, nextColumn >= 0, nextColumn < columns else { continue }
                    let next = nextRow * columns + nextColumn
                    if foreground.remove(next) != nil { component.insert(next); queue.append(next) }
                }}
            }
            if Set(component.map { $0 / columns }).count > Set(best.map { $0 / columns }).count { best = component }
        }
        return GutterPixelComponent(left: left, bottom: bottom, columns: columns, rows: rows, cells: best)
    }

    static func settleInline(_ host: NSView) async throws {
        try await settle(host)
        // The production disclosure lasts 260ms; inspect its settled hierarchy.
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
    }

    @discardableResult
    static func checkInlineDragPayload(preview: NSObject, in host: NSView, expected: [Capture], state: AppState) throws -> NativeContentDragView {
        let target = frame(preview)
        var surfaces: [NativeContentDragView] = []
        func visit(_ view: NSView) {
            if let source = view as? NativeContentDragView, let window = source.window,
               !source.isHiddenOrHasHiddenAncestor {
                let box = window.convertToScreen(source.convert(source.bounds, to: nil))
                if box.contains(NSPoint(x: target.midX, y: target.midY)) { surfaces.append(source) }
            }
            view.subviews.forEach(visit)
        }
        visit(host)
        guard let source = surfaces.min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else {
            throw problem("An inline preview must retain its actual native drag source")
        }
        let writers = try source.items()
        guard writers.count == expected.count else { throw problem("Inline drag lost selected original capture identities") }
        for (writer, capture) in zip(writers, expected) {
            guard let reference = writer.pasteboardPropertyList(forType: ExplorerTransfer.pasteboardType) as? Data,
                  try ExplorerTransfer.decodeIDs(reference) == [capture.id],
                  let raw = writer.pasteboardPropertyList(forType: .fileURL) as? String, let copy = URL(string: raw),
                  let original = state.store.managedURL(for: capture), copy != original,
                  copy.lastPathComponent == capture.originalFilename,
                  try Data(contentsOf: copy) == Data(contentsOf: original) else {
                throw problem("Inline drag must use the existing exact-name, verified, independent saved-file writer")
            }
        }
        return source
    }

    static func revealInlineControl(_ id: String, in host: NSView, within containerID: String) async throws {
        for _ in 0..<24 {
            let container = try await require(containerID, in: host)
            let target = try await require(id, in: container)
            let box = frame(target)
            var scrolls: [NSScrollView] = []
            func visit(_ view: NSView) {
                if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor { scrolls.append(scroll) }
                view.subviews.forEach(visit)
            }
            visit(host)
            guard let window = host.window, let scroll = scrolls.first(where: { value in
                let viewport = window.convertToScreen(value.convert(value.bounds, to: nil))
                return viewport.width > box.width * 0.75 && viewport.minX <= box.midX && viewport.maxX >= box.midX
                    && value.documentView.map { $0.bounds.height > value.contentView.bounds.height + 1 } == true
            }), let document = scroll.documentView else { return }
            let viewport = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            if viewport.insetBy(dx: -1, dy: -1).contains(box) { return }
            let point = document.convert(window.convertPoint(fromScreen: NSPoint(x: box.midX, y: box.midY)), from: nil)
            let clip = scroll.contentView.bounds
            let y = min(max(0, point.y - clip.height / 2), max(0, document.bounds.height - clip.height))
            scroll.contentView.scroll(to: NSPoint(x: clip.minX, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
            try await settle(host)
        }
        throw problem("Inline file preview was not reachable in its own board scroll view: " + id)
    }

    static func checkHeaderGeometry(card: NSObject, select: NSObject, pin: NSObject, more: NSObject,
                                    preview: NSObject) throws {
        let body = frame(card), selection = frame(select), shelf = frame(pin), actions = frame(more), media = frame(preview)
        guard body.width > 150, selection.width >= 30, selection.height >= 30,
              body.insetBy(dx: -1, dy: -1).contains(selection),
              selection.minX - body.minX <= 24, body.maxY - selection.maxY <= 24,
              selection.maxY > media.maxY, shelf.minY >= media.maxY - 1, actions.minY >= media.maxY - 1,
              !selection.intersects(shelf), !selection.intersects(actions), !shelf.intersects(actions),
              !selection.intersects(media), !shelf.intersects(media), !actions.intersects(media) else {
            throw problem("Lobby selection must stay upper-left with independent Shelf/More targets above the real preview: card=\(body), select=\(selection), shelf=\(shelf), more=\(actions), preview=\(media)")
        }
    }

    /// Measure the real board's reading order and independent native targets.
    /// No production spacing constants are used: a compact top area must leave
    /// the saved content readable and one project/date row at the card's bottom.
    static func checkBoardCardGeometry(capture: Capture, card: NSObject, contentID: String,
                                       titleID: String?, actionIDs: [String], contentBelowControls: Bool = true) async throws {
        let itemID = ProjectWorkspaceItem.capture(capture).id
        let controls = try await require("project-card-controls-" + itemID, in: card)
        let footer = try await require("project-card-footer-" + itemID, in: card)
        let project = try await require("project-task-project-" + itemID, in: card)
        let receipt = try await require("project-receipt-" + itemID, in: card)
        let content = try await require(contentID, in: card)
        let select = try await require("project-select-" + itemID, in: card)
        let pin = try await require("shelf-pin-" + capture.id.uuidString, in: card)
        let more = try await require("project-more-" + itemID, in: card)
        let body = frame(card), upper = frame(controls), bottom = frame(footer), reading = frame(content)
        let name = frame(project), date = frame(receipt), selection = frame(select)
        let readableProject = label(project) + " " + value(project)
        guard capture.projectName.map({ readableProject.contains($0) }) == true,
              !label(receipt).isEmpty || !value(receipt).isEmpty,
              [upper, bottom, reading, name, date].allSatisfy({ body.insetBy(dx: -1, dy: -1).contains($0) }),
              bottom.insetBy(dx: -1, dy: -1).contains(name), bottom.insetBy(dx: -1, dy: -1).contains(date),
              min(name.maxY, date.maxY) - max(name.minY, date.minY) > 0,
              name.maxX <= date.minX + 1, !name.intersects(date),
              bottom.maxY <= reading.minY + 1, bottom.minY - body.minY <= 24,
              !bottom.intersects(upper), !bottom.intersects(reading),
              selection.minX - body.minX <= 24, body.maxY - selection.maxY <= 24 else {
            throw problem("A project card needs a readable project/date pair on one bottom row, with selection at its upper-left: card=\(body), controls=\(upper), content=\(reading), footer=\(bottom), project=\(name), date=\(date), select=\(selection)")
        }
        var targets: [(String, CGRect)] = [("Select", selection), ("Shelf", frame(pin)), ("More", frame(more))]
        for id in actionIDs {
            let target = frame(try await require(id, in: card))
            guard target.width >= 24, target.height >= 24 else {
                throw problem("A compact top action must retain an operable target: \(id), \(target)")
            }
            targets.append((id, target))
        }
        if let titleID {
            let title = frame(try await require(titleID, in: card))
            guard title.width >= 60, title.height >= 24 else {
                throw problem("A card's top title must retain readable space: \(titleID), \(title)")
            }
            targets.append((titleID, title))
        }
        for (index, target) in targets.enumerated() {
            guard body.insetBy(dx: -1, dy: -1).contains(target.1), !target.1.intersects(bottom),
                  !targets.prefix(index).contains(where: { $0.1.intersects(target.1) }) else {
                throw problem("Card controls and title must occupy separate rectangles inside the card, above its metadata: \(targets)")
            }
            if contentBelowControls {
                guard target.1.minY >= reading.maxY - 1, !target.1.intersects(reading) else {
                    throw problem("Card title and actions must be above the saved content: \(target), preview=\(reading)")
                }
            }
        }
        if contentBelowControls {
            guard upper.minY >= reading.maxY - 1, !upper.intersects(reading),
                  upper.minY - reading.maxY <= 20 else {
                throw problem("The top controls must lead directly into the saved content without an empty intermediate row: controls=\(upper), preview=\(reading)")
            }
        }
    }

    static func requireReader() async throws -> NSWindow {
        for _ in 0..<40 {
            if let window = NSApp.windows.first(where: {
                $0.identifier?.rawValue == "dabin-task-media-full-screen" && $0.isVisible
            }) { return window }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw problem("The saved-media reader did not open")
    }

    static func scrollToTop(_ host: NSView) async throws {
        let scroll = try taskReadingScroll(in: host)
        guard let document = scroll.documentView else { throw problem("The task reading document is missing") }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? 0 : max(0, document.bounds.height - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await settle(host)
    }

    static func taskReadingScroll(in host: NSView) throws -> NSScrollView {
        guard let semantic = axNodes(host)["task-detail-scroll"], let window = host.window else {
            throw problem("The task needs its actual semantic reading viewport")
        }
        let expected = frame(semantic)
        var scrolls: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView { scrolls.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(host)
        // SwiftUI can retain the two project-browser panes during navigation.
        // Pick the actual task viewport by native geometry, not view-tree order.
        guard let scroll = scrolls.first(where: { scroll in
            guard !scroll.isHiddenOrHasHiddenAncestor else { return false }
            let actual = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            return abs(actual.minX - expected.minX) < 1 && abs(actual.minY - expected.minY) < 1
                && abs(actual.width - expected.width) < 1 && abs(actual.height - expected.height) < 1
        }) else { throw problem("No native scroll view matches the actual task viewport \(expected)") }
        return scroll
    }

    static func revealByScrolling(_ id: String, in host: NSView) async throws {
        let scroll = try taskReadingScroll(in: host)
        guard let document = scroll.documentView, let window = host.window else {
            throw problem("The task reader action needs its actual scrolling document")
        }
        for _ in 0..<8 {
            let viewport = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            if let node = axNodes(host)[id], frame(node).width > 1, frame(node).height > 1,
               viewport.insetBy(dx: -1, dy: -1).contains(frame(node)) { return }
            let clip = scroll.contentView.bounds
            let step = max(60, clip.height * 0.55)
            let maximum = max(0, document.bounds.height - clip.height)
            let y = document.isFlipped ? min(maximum, clip.minY + step) : max(0, clip.minY - step)
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: clip.minX, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await settle(host)
        }
        let target = try await require(id, in: host)
        let viewport = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        print("READER_REVEAL: target=\(frame(target)), viewport=\(viewport), clip=\(scroll.contentView.bounds), document=\(document.bounds), targetType=\(type(of: target))")
        if let folder = ProcessInfo.processInfo.environment["DABIN_ORBIT_PROJECT_QA_OUTPUT"].map({ URL(fileURLWithPath: $0) }),
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("task-reader-visibility-\(Int(host.bounds.width)).png"))
        }
        throw problem("The task reader action must be visible after scrolling through the saved preview: target=\(frame(target)), viewport=\(viewport)")
    }

    /// Exercise the process-local drag router's real eligibility predicate at
    /// the actual rendered controls. AXPress alone cannot reveal a reader
    /// button accidentally left inside an overlapping media drag source.
    static func checkReaderDragExclusion(reader: NSObject, preview: NSObject, in host: NSView) throws {
        guard let window = host.window else { throw problem("Reader drag geometry needs its own fixture window") }
        var sources: [NativeContentDragView] = []
        func visit(_ view: NSView) {
            if let source = view as? NativeContentDragView, source.window === window,
               source.isRegisteredForContentDrag, !source.isHiddenOrHasHiddenAncestor {
                sources.append(source)
            }
            view.subviews.forEach(visit)
        }
        visit(host)
        func down(at screenPoint: CGPoint) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: .leftMouseDown,
                location: window.convertPoint(fromScreen: screenPoint), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                throw problem("Cannot create an own-window press for reader drag verification")
            }
            return event
        }
        let media = frame(preview)
        let mediaPress = try down(at: CGPoint(x: media.midX, y: media.midY))
        guard sources.contains(where: { $0.acceptsContentDrag(mediaPress) }) else {
            throw problem("The saved media must retain a registered native drag target outside its reader button")
        }
        let control = frame(reader).insetBy(dx: 2, dy: 2)
        let samples = [CGPoint(x: control.midX, y: control.midY),
                       CGPoint(x: control.minX, y: control.minY), CGPoint(x: control.maxX, y: control.minY),
                       CGPoint(x: control.minX, y: control.maxY), CGPoint(x: control.maxX, y: control.maxY)]
        for point in samples {
            let readerPress = try down(at: point)
            guard !sources.contains(where: { $0.acceptsContentDrag(readerPress) }) else {
                throw problem("The full-screen reader's own target must be excluded from every mounted native drag surface: reader=\(frame(reader)), media=\(media), point=\(point)")
            }
        }
    }

    static func checkMediaLobby(state: AppState, theme: ThemeSettings, image: Capture, unsupported: Capture,
                                size: NSSize, out: URL) async throws {
        state.openLibrary(); state.navigateWorkspaceMode(.collection)
        _ = state.navigateProject(image.projectName)
        state.filter = .images
        state.workspace.selectedCaptureID = nil
        let window = OrbitBoardFixtureWindow(contentRect: NSRect(origin: CGPoint(x: -9000, y: -9000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: BoardView(state: state, theme: theme).preferredColorScheme(.light))
        host.frame = NSRect(origin: .zero, size: size); host.sizingOptions = []
        host.autoresizingMask = [.width, .height]; window.contentView = host
        window.setContentSize(size); window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close(); state.filter = .all }
        let id = "capture:" + image.id.uuidString
        let card = try await require("project-card-" + id, in: host)
        let preview = try await require("project-preview-" + id, in: host)
        let ready = try await require("card-media-ready-" + image.id.uuidString, in: host)
        let select = try await require("project-select-" + id, in: host)
        let pin = try await require("shelf-pin-" + image.id.uuidString, in: host)
        let more = try await require("project-more-" + id, in: host)
        let fullScreen = try await require("project-preview-full-screen-" + id, in: host)
        try checkHeaderGeometry(card: card, select: select, pin: pin, more: more, preview: preview)
        guard frame(preview).width >= frame(card).width * 0.75, frame(ready).height >= 100,
              frame(preview).insetBy(dx: -2, dy: -2).contains(frame(ready)),
              frame(fullScreen).width >= 30, frame(fullScreen).height >= 30,
              frame(preview).insetBy(dx: -1, dy: -1).contains(frame(fullScreen)),
              frame(fullScreen).minX >= frame(preview).midX,
              frame(fullScreen).maxY <= frame(preview).midY,
              !frame(fullScreen).intersects(frame(select)), !frame(fullScreen).intersects(frame(pin)),
              !frame(fullScreen).intersects(frame(more)),
              axNodes(host)["project-details-" + id] == nil else {
            throw problem("An image lobby card must retain its saved image and separate lower-right reader target, without an extra filename/body block or empty reader row: preview=\(frame(preview)), reader=\(frame(fullScreen))")
        }
        if !image.hasCustomTitle {
            guard axNodes(host)["capture-card-title-" + image.id.uuidString] == nil,
                  axNodes(host)["capture-open-title-" + image.id.uuidString] == nil else {
                throw problem("A generated Pasted image filename must not become the lobby caption title")
            }
            try state.store.renameCaption(image, to: "Cover color study")
        }
        let authoredTitle = try await require("capture-open-title-" + image.id.uuidString, in: host)
        guard label(authoredTitle) == "Open Cover color study" else {
            throw problem("The actual title control must preserve the authored caption title")
        }
        try await checkBoardCardGeometry(capture: image,
            card: try await require("project-card-" + id, in: host), contentID: "project-preview-" + id,
            titleID: "capture-open-title-" + image.id.uuidString,
            actionIDs: ["capture-original-folder-" + image.id.uuidString])
        guard press(try await require("project-select-" + id, in: host)) else { throw problem("Lobby selection was not actionable") }
        try await settle(host)
        guard value(try await require("project-select-" + id, in: host)) == "Selected", state.route == .library,
              state.workspace.selectedCaptureID == nil,
              axNodes(host)["caption-copy-selected"] != nil, axNodes(host)["caption-export-selected"] != nil,
              axNodes(host)["caption-archive-selected"] != nil, axNodes(host)["caption-delete-selected"] != nil else {
            throw problem("Selecting a lobby card must expose every bulk action without opening its inspector")
        }
        guard press(try await require("project-select-" + id, in: host)), press(try await require("shelf-pin-" + image.id.uuidString, in: host)) else {
            throw problem("Lobby selection and Shelf buttons must remain independently actionable")
        }
        try await settle(host)
        guard state.workspace.shelfCaptureIDs.contains(image.id),
              WorkspaceStore(root: state.store.root).shelfCaptureIDs.contains(image.id),
              state.route == .library, state.workspace.selectedCaptureID == nil else {
            throw problem("Lobby Shelf pin must persist without opening the card")
        }
        guard press(try await require("shelf-pin-" + image.id.uuidString, in: host)) else { throw problem("Lobby unpin failed") }
        try await settle(host)
        guard !state.workspace.shelfCaptureIDs.contains(image.id), state.store.currentCapture(id: image.id) != nil else {
            throw problem("Removing a lobby card from Shelf must keep its original capture")
        }
        let bounds = host.bounds.integral
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else { throw problem("Image lobby bitmap allocation failed") }
        host.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]), png.count > 8_000 else { throw problem("Image lobby render is empty") }
        try png.write(to: out.appendingPathComponent("orbit-project-image-\(Int(size.width)).png"), options: .atomic)

        let workspaceFrame = window.frame, zoom = state.workspaceZoom.factor
        let readerControl = try await require("project-preview-full-screen-" + id, in: host)
        try checkReaderDragExclusion(reader: readerControl,
            preview: try await require("project-preview-" + id, in: host), in: host)
        if size.width == 400 {
            // Dispatch only to this fixture's window; cover the physical mouse
            // route as well as the wide fixture's existing accessibility action.
            try await click(readerControl, window: window, queued: true)
        } else if !press(readerControl) {
            throw problem("The image lobby's independent full-screen control was not actionable")
        }
        let reader = try await requireReader()
        guard let readerHost = reader.contentView, reader !== window,
              reader.screen.map({ $0.frame == reader.frame }) == true,
              state.route == .library, state.workspace.selectedCaptureID == nil else {
            throw problem("A lobby full-screen action must open the saved image reader without opening the card or inspector")
        }
        _ = try await require("task-full-screen-reader", in: readerHost)
        guard press(try await require("task-full-screen-close", in: readerHost)) else { throw problem("The lobby's media reader must close") }
        try await settle(host)
        guard !reader.isVisible, window.frame == workspaceFrame, state.workspaceZoom.factor == zoom,
              state.route == .library, state.workspace.selectedCaptureID == nil else {
            throw problem("Closing the lobby reader must preserve workspace size, scale, selection and route")
        }

        // Real mouse input supplies clickCount/currentEvent. AXPress is an
        // explicit Open action and must not be mistaken for the inspector click.
        let origin = frame(try await require("project-card-" + id, in: host))
        try await click(try await require("project-preview-" + id, in: host), window: window, modifiers: .command)
        try await settle(host)
        guard state.route == .library, state.workspace.selectedCaptureID == nil,
              value(try await require("project-select-" + id, in: host)) == "Selected" else {
            throw problem("Command-clicking a lobby preview must select without opening")
        }
        guard press(try await require("project-select-" + id, in: host)) else { throw problem("Clearing the lobby selection failed") }
        try await click(try await require("project-preview-" + id, in: host), window: window)
        try await settle(host)
        if size.width > 700 {
            guard state.route == .library, state.workspace.selectedCaptureID == image.id,
                  axNodes(host)["explorer-inspector-title"] != nil,
                  frame(try await require("project-card-" + id, in: host)) == origin else {
                throw problem("A wide single click must show this image's inspector without moving its card")
            }
            try await click(try await require("project-preview-" + id, in: host), window: window, count: 2)
            try await settle(host)
        }
        guard state.route == .detail, state.selectedCapture?.id == image.id else {
            throw problem("Compact single-click and wide double-click must open the exact image capture")
        }
        state.back(); try await settle(host)
        guard press(try await require("project-preview-" + id, in: host)) else { throw problem("Lobby AX Open was not actionable") }
        try await settle(host)
        guard state.route == .detail, state.selectedCapture?.id == image.id else {
            throw problem("Accessibility Open must open the full capture even when an inspector is available")
        }
        state.back(); try await settle(host)

        state.filter = .files
        let fileID = "capture:" + unsupported.id.uuidString
        let fallback = try await require("project-preview-" + fileID, in: host)
        let titleID = "project-lobby-title-" + unsupported.id.uuidString
        let title = try await require(titleID, in: host)
        let names = titleText(in: host, matching: title)
        guard names.contains("Printer cutting path.dabinfixture") else {
            throw problem("Unsupported file's lobby heading must expose its saved filename; title frame=\(frame(title)), text=\(names.sorted())")
        }
        _ = try await require("card-media-unavailable-" + unsupported.id.uuidString, in: fallback)
        try await checkBoardCardGeometry(capture: unsupported,
            card: try await require("project-card-" + fileID, in: host), contentID: "project-preview-" + fileID,
            titleID: titleID, actionIDs: ["capture-original-folder-" + unsupported.id.uuidString])
        guard unsupported.kind == .file, unsupported.originalFilename == "Printer cutting path.dabinfixture",
              frame(fallback).height >= 32,
              axNodes(host)["project-preview-full-screen-" + fileID] == nil,
              axNodes(host)["card-media-ready-" + unsupported.id.uuidString] == nil else {
            throw problem("An unsupported original must retain an honest file fallback without a fabricated preview or full-screen action")
        }
    }
}
