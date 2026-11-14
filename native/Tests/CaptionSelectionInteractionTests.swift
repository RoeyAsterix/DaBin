import AppKit
import ApplicationServices
import Darwin
import Foundation
import SwiftUI

@MainActor private final class SelectionFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
@MainActor private final class SelectionFixtureNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}
@MainActor private struct SelectionAX {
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
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var valueText: String { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? "" }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var enabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        if object.responds(to: selector) {
            typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
        }
        return attribute("AXEnabled") as? Bool ?? false
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var interactionFrame: NSRect {
        if let cell = object as? NSCell, let view = cell.controlView as? NSControl, view.cell === cell, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return frame
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    func showMenu() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformShowMenu")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var actions: [String] { (value("accessibilityActionNames") as? [String]) ?? [] }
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


/// Fictional archives, own-process controls, private pasteboards and temporary
/// ZIPs. No capture is copied from the personal archive or global clipboard.
@main @MainActor private final class CaptionSelectionInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1
    static func main() {
        let app = NSApplication.shared, delegate = CaptionSelectionInteractionTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                print("COMPLETE: CaptionSelectionInteractionTests finished every fixture and cleanup")
                result = 0
            } catch { fputs("FAIL: Caption selection QA: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw NSError(domain: "CaptionSelectionInteractionTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func settle(_ view: NSView) async throws {
        for _ in 0..<5 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(30)) }
    }
    private static func nodes(_ host: NSView) -> [SelectionAX] {
        var result: [SelectionAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let table = object as? NSTableView {
                table.enumerateAvailableRowViews { row, _ in visit(row, depth: depth + 1) }; return
            }
            let node = SelectionAX(object: object)
            result.append(node); node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(host, depth: 0)
        NSAccessibility.unignoredChildren(from: [host]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func find(_ id: String, in host: NSView) async throws -> SelectionAX {
        for _ in 0..<10 {
            if let node = nodes(host).first(where: { $0.identifier == id }) { return node }
            try await settle(host)
        }
        throw NSError(domain: "CaptionSelectionInteractionTests", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Missing \(id); found \(nodes(host).compactMap(\.identifier))"])
    }
    private static func press(_ id: String, in host: NSView) async throws {
        var node = try await find(id, in: host)
        // Fixture state changes are synchronous; SwiftUI applies the disabled
        // environment on its next render. Wait for native admission, then send
        // one action, just as a user can after a confirmation closes.
        for _ in 0..<6 where !node.enabled {
            try await settle(host)
            node = try await find(id, in: host)
        }
        try expect(node.enabled, "Native \(id) becomes enabled before interaction")
        try expect(node.press(), "Native \(id) dispatches its action")
        try await settle(host)
    }
    private static func clickTopPadding(_ id: String, in host: NSView) async throws {
        let node = try await find(id, in: host)
        guard let window = host.window else { throw NSError(domain: "CaptionSelectionInteractionTests", code: -2) }
        let frame = node.interactionFrame
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.maxY - 2))
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: timestamp + 0.02,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "CaptionSelectionInteractionTests", code: -3)
        }
        // This point lies in the padded 32-point label, above its 16-point text glyph.
        // Sending only to our offscreen window proves the actual hit region.
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let pending = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(pending.windowNumber == window.windowNumber, "Selection release belongs only to its fixture window")
            window.sendEvent(pending)
        }
        try await settle(host)
    }
    private static func mount<V: View>(_ view: V, in host: NSHostingView<AnyView>) async throws {
        host.rootView = AnyView(view.environment(\.daBinTooltipsEnabled, false)
            .transaction { $0.animation = nil; $0.disablesAnimations = true })
        try await settle(host)
    }
    private static func checkSelectionLayout(in host: NSView, selected: Bool) async throws {
        guard let window = host.window else { throw NSError(domain: "CaptionSelectionInteractionTests", code: -4) }
        let boundary = window.convertToScreen(host.bounds).insetBy(dx: -1, dy: -1)
        let count = try await find("caption-selection-count", in: host)
        let selectAll = try await find("caption-select-all", in: host)
        try expect(abs(count.frame.midY - selectAll.interactionFrame.midY) <= 1,
            "The selection count is vertically centered beside Select all at \(Int(host.bounds.width)) points")
        let ids = ["caption-selection-count", "caption-select-all"] + (selected
            ? ["caption-copy-selected", "caption-export-selected", "caption-archive-selected", "caption-delete-selected", "caption-clear-selection"] : [])
        var frames: [NSRect] = []
        for id in ids {
            let action = try await find(id, in: host)
            let frame = action.interactionFrame
            try expect(frame.width > 0 && frame.height > 0 && boundary.contains(frame),
                "Selection control \(id) remains visible at \(Int(host.bounds.width)) points")
            for other in frames {
                let overlap = frame.intersection(other)
                try expect(overlap.isNull || overlap.width <= 1 || overlap.height <= 1,
                    "Wrapping selection actions retain distinct hit targets")
            }
            frames.append(frame)
        }
    }
    private static func readZip(_ url: URL, under root: URL) throws -> URL {
        let unpacked = root.appendingPathComponent("Unpacked-" + UUID().uuidString)
        let reader = Process(); reader.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        reader.arguments = ["-x", "-k", url.path, unpacked.path]
        try reader.run(); reader.waitUntilExit()
        try expect(reader.terminationStatus == 0, "Selected ZIP opens with the native archive reader")
        return unpacked.appendingPathComponent("DaBin project")
    }
    /// Mount the complete compact board so these controls exercise its actual
    /// Bubble menu host, native text editors, and routing under a single window.
    private static func checkBubbleCreation(state: AppState, host: NSHostingView<AnyView>, defaults: UserDefaults) async throws {
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        state.route = .daily
        guard let window = host.window else { throw NSError(domain: "CaptionSelectionInteractionTests", code: 20) }
        let originalSize = window.frame.size
        defer { window.setContentSize(originalSize) }
        window.setContentSize(NSSize(width: 400, height: 480))
        try await mount(BoardView(state: state, theme: theme), in: host)

        func type(_ text: String) throws {
            func editor(in view: NSView) -> NSTextView? {
                if let view = view as? NSTextView, view.isEditable && !view.isFieldEditor { return view }
                return view.subviews.lazy.compactMap { editor(in: $0) }.first
            }
            guard let native = editor(in: host) else {
                throw NSError(domain: "CaptionSelectionInteractionTests", code: 21,
                    userInfo: [NSLocalizedDescriptionKey: "The composer has no editable native text surface"])
            }
            native.insertText(text, replacementRange: NSRange(location: 0, length: (native.string as NSString).length))
        }

        func pressLabel(_ label: String) async throws {
            for _ in 0..<6 {
                if let node = nodes(host).first(where: { $0.role == "AXButton" && $0.label == label && $0.enabled }) {
                    try expect(node.press(), "Native Bubble button performs " + label)
                    try await settle(host)
                    return
                }
                try await settle(host)
            }
            throw NSError(domain: "CaptionSelectionInteractionTests", code: 22,
                userInfo: [NSLocalizedDescriptionKey: "Missing enabled Bubble button " + label])
        }

        try await pressLabel("New note")
        try expect(state.route == .newNote, "The empty caption feed opens the native note composer")
        try type("First Bubble receipt")
        try await press("new-note-save", in: host)
        try expect(state.store.captures.contains { $0.originalText == "First Bubble receipt" && !$0.isTask },
                   "Native Bubble save keeps the entered caption")

        try await press("timeline-action-add", in: host)
        try await press("new-menu-task", in: host)
        try expect(state.route == .newTask, "The Bubble create menu opens the task composer")
        try type("Confirm the Bubble proof")
        try await pressLabel("Add task")
        try expect(state.store.captures.contains { $0.title == "Confirm the Bubble proof" && $0.isTask },
                   "The Bubble task composer saves the entered task")
        try await press("primary-workspace", in: host)
        try expect(state.route == .library, "Projects opens from a created task")
        try await press("primary-today", in: host)
        try expect(state.route == .reminders, "Tasks opens through the same compact toolbar")
        try await press("primary-inbox", in: host)
        try await press("timeline-mode-weekly", in: host)
        try expect(state.route == .weekly, "The Bubble toolbar switches the caption feed to Week")
        try await press("timeline-mode-daily", in: host)
        try expect(state.route == .daily, "The Bubble toolbar returns to Day")
    }

    private static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinSelectionQA-" + UUID().uuidString)
        let suite = "DaBinSelectionQA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let board = NSPasteboard(name: .init(suite))
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"), repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Selection QA never reads user clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: SelectionFixtureNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(pasteboard: board))
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        let window = SelectionFixtureWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 760, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer {
            window.orderOut(nil); window.contentView = nil; window.close()
            auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown()
            store.cancelArchiveRepair(); board.releaseGlobally(); defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let initialized = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &value)
        }.value
        try expect(initialized == .success, "Own-process accessibility initializes")
        try expect(!window.isMainWindow && window.frame.maxX < 0, "Synthetic content stays offscreen")
        #if DABIN_BUBBLE_QA
        try await checkBubbleCreation(state: state, host: host, defaults: defaults)
        for created in Array(store.captures) {
            _ = try store.remove(created)
        }
        #endif
        let text = try store.capture(text: "Selected exact caption\nSecond line")[0]
        let link = try store.capture(text: "https://example.invalid/selection")[0]
        let bytes = Data("Selected original bytes".utf8)
        let file = try await store.importData(bytes, filename: "Original.bin")
        let task = try store.createTask(text: "Selected task")
        let hidden = try store.createNote(text: "Not selected and never exported")
        let captures = [text, file, task, link]
        try store.setOrganization(file, pinned: false, projectName: "Fictional Alpha")
        try store.setOrganization(task, pinned: false, projectName: "Fictional Beta")
        let cancelled = CaptionSelectionTransfer(pasteboard: board, chooseDestination: { _ in nil })
        let cancelledCount = try await cancelled.export([text], store: store)
        try expect(cancelledCount == nil && !cancelled.isExporting, "Cancel leaves no export busy state")
        let sentinel = "Private clipboard sentinel"
        try expect(board.setString(sentinel, forType: .string), "Private clipboard accepts sentinel")
        var duplicateRejected = false
        do { try cancelled.copy([text, text], store: store) } catch { duplicateRejected = true }
        try expect(duplicateRejected && board.string(forType: .string) == sentinel,
            "Invalid copy fails before replacing previous clipboard contents")
        let failed = CaptionSelectionTransfer(pasteboard: board, chooseDestination: { _ in root.appendingPathComponent("never.zip") },
            exportDocument: { _, _ in throw NSError(domain: "Synthetic export failure", code: 1) })
        var exportRejected = false
        do { _ = try await failed.export([text], store: store) } catch { exportRejected = true }
        try expect(exportRejected && !failed.isExporting, "Failed ZIP export reports its error and releases its busy state")
        var emptyRejected = false
        do { _ = try await cancelled.export([], store: store) } catch { emptyRejected = true }
        try expect(emptyRejected && !cancelled.isExporting, "Empty selection fails rather than exporting all archive records")
        let selector = CaptionSelection()
        selector.toggle([text, file]); selector.reconcile(with: [file, task])
        try expect(selector.selectedIDs == [file.id], "Filtering removes hidden selections")
        selector.selectAll(in: captures + [text])
        try expect(selector.selectedCaptures(in: captures + [text]).map(\.id) == captures.map(\.id),
            "Select all deduplicates identities and preserves visible order")
        selector.toggle([text, file]); try expect(selector.selectedIDs == [task.id, link.id], "Group toggle deselects exact records")
        selector.clear()
        for width: CGFloat in [320, 380, 760] {
            window.setContentSize(NSSize(width: width, height: 900))
            let destination = root.appendingPathComponent("Selected-\(Int(width)).zip")
            var requestedIDs: [UUID] = []
            let transfer = CaptionSelectionTransfer(pasteboard: board, chooseDestination: {
                requestedIDs = $0.items.map(\.id); return destination
            })
            try await mount(CaptionSelectionScope(state: state, captures: captures, contextID: "fixture-\(width)", transfer: transfer) {
                VStack(alignment: .leading) {
                    ForEach(captures) { capture in
                        HStack { CaptionSelectionButton(state: state, captures: [capture]); Text(capture.title); Spacer() }
                    }
                    Spacer()
                }.padding(12)
            }.id(width), in: host)
            _ = try await find("caption-select-all", in: host)
            try await checkSelectionLayout(in: host, selected: false)
            try expect(!nodes(host).contains { $0.identifier == "caption-copy-selected" }, "No hidden selected operation can run before selection")
            try await press("caption-select-" + text.id.uuidString, in: host)
            try await checkSelectionLayout(in: host, selected: true)
            for id in ["caption-select-all", "caption-copy-selected", "caption-export-selected", "caption-archive-selected", "caption-delete-selected"] {
                let action = try await find(id, in: host)
                print("GEOMETRY \(id) type=\(type(of: action.object)) role=\(action.role) frame=\(action.frame) hit=\(action.interactionFrame) duplicates=\(nodes(host).filter { $0.identifier == id }.map { String(describing: type(of: $0.object)) + ":" + String(describing: $0.interactionFrame) })")
                try expect(action.interactionFrame.width >= 25 && action.interactionFrame.height >= 25,
                    "\(id) remains a usable action at \(Int(width)) points")
            }
            try await clickTopPadding("caption-select-all", in: host)
            let selectedCount = try await find("caption-selection-count", in: host)
            try expect(selectedCount.label == "4 selected" || selectedCount.valueText == "4 selected",
                "Select all responds in its padded 32-point hit region above the text glyph")
            try await press("caption-copy-selected", in: host)
            let copied = board.pasteboardItems ?? []
            try expect(copied.count == 4 && copied[0].string(forType: .string) == text.originalText,
                "Native bulk Copy writes all chosen original representations in visible order")
            try expect(copied[1].string(forType: .fileURL) != nil && copied[3].string(forType: .URL) == link.originalURL,
                "Bulk Copy preserves native file and URL representations")
            try await press("caption-export-selected", in: host)
            for _ in 0..<40 where !files.fileExists(atPath: destination.path) { try await Task.sleep(for: .milliseconds(30)) }
            try expect(requestedIDs == captures.map(\.id) && files.fileExists(atPath: destination.path),
                "Native bulk Export freezes exactly the visible selection")
            let bundle = try readZip(destination, under: root)
            let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: bundle.appendingPathComponent("manifest.json"))) as! [String: Any]
            let items = manifest["items"] as! [[String: Any]]
            try expect(Set(items.compactMap { $0["id"] as? String }) == Set(captures.map { $0.id.uuidString }),
                "Selected ZIP excludes unrelated records")
            let exportedFile = items.first { ($0["id"] as? String) == file.id.uuidString }!["contentPath"] as! String
            try expect(try Data(contentsOf: bundle.appendingPathComponent(exportedFile)) == bytes, "Selected original remains byte-identical")
            try await press("caption-archive-selected", in: host)
            try expect(state.pendingCardManagement?.captureIDs == Set(captures.map(\.id)) && state.pendingCardManagement?.action == .archive,
                "Archive requests exactly the selected cards")
            state.pendingCardManagement = nil
            try expect(!state.isNavigationBlocked, "Cancelling a management request releases the input blocker")
            try await press("caption-delete-selected", in: host)
            try expect(state.pendingCardManagement?.captureIDs == Set(captures.map(\.id)) && state.pendingCardManagement?.action == .trash,
                "Delete requests exactly the selected cards for recoverable removal")
            state.pendingCardManagement = nil
            try await press("caption-clear-selection", in: host)
            _ = try await find("caption-select-all", in: host)
            try expect(store.captures.contains { $0 === hidden }, "Selection requests preserve unselected records")
        }
        // Real screens must provide the selection environment for their cards;
        // a selector embedded in a card silently disappears without this scope.
        window.setContentSize(NSSize(width: 980, height: 950))
        state.filter = .all; state.selectedDay = Date()
        state.route = .daily
        try await mount(DailyScreen(state: state), in: host)
        try await press("caption-select-" + text.id.uuidString, in: host)
        _ = try await find("caption-copy-selected", in: host)
        let shelfPin = "shelf-pin-" + text.id.uuidString
        let currentRoute = state.route
        try await press(shelfPin, in: host)
        try expect(state.workspace.shelfCaptureIDs.contains(text.id) && state.route == currentRoute,
            "A caption's pin adds it to the shelf without opening the card")
        try expect(WorkspaceStore(root: state.store.root).shelfCaptureIDs.contains(text.id),
            "A pinned card remains on the shelf after reopening its workspace")
        state.route = .library
        state.workspace.mode = .shelf
        try await mount(LibraryScreen(state: state), in: host)
        try await press(shelfPin, in: host)
        try expect(!state.workspace.shelfCaptureIDs.contains(text.id)
            && !nodes(host).contains { $0.identifier == shelfPin }
            && store.captures.contains { $0 === text },
            "Pressing the shelf pin on the shelf removes its card and keeps the original capture")
        state.route = .search; state.searchAllDates(); state.query = "Selected exact caption"
        try await mount(SearchScreen(state: state), in: host)
        try await press("caption-select-" + text.id.uuidString, in: host)
        _ = try await find("caption-export-selected", in: host)
        state.route = .library; state.libraryProject = nil; state.workspace.mode = .clipboard
        try await mount(LibraryScreen(state: state), in: host)
        try await press("caption-select-" + text.id.uuidString, in: host)
        _ = try await find("caption-delete-selected", in: host)
        state.workspace.mode = .collection
        try await mount(ExplorerScreen(state: state), in: host)
        try await press("caption-select-" + text.id.uuidString, in: host)
        _ = try await find("caption-archive-selected", in: host)
        _ = try store.manageCards(captureIDs: [text.id, file.id], notes: [], action: .archive, workspace: state.workspace)
        state.showingArchivedCards = true
        try expect(state.isNavigationBlocked && !state.cardSelectionIsBlocked(insideArchivedCards: true),
            "Archive sheet blocks background navigation while admitting its own card selectors")
        state.navigationValidationBlocked = true
        try expect(state.cardSelectionIsBlocked(insideArchivedCards: true), "Archived selection still respects other input blockers")
        state.navigationValidationBlocked = false
        try await mount(ArchivedCardsView(state: state), in: host)
        try await press("caption-select-" + file.id.uuidString, in: host)
        _ = try await find("caption-copy-selected", in: host)
        _ = try await find("caption-export-selected", in: host)
        try await press("caption-delete-selected", in: host)
        try expect(state.pendingCardManagement?.captureIDs == [file.id] && state.pendingCardManagement?.action == .trash
            && !state.showingArchivedCards, "Archive Delete freezes its chosen card and releases the sheet for confirmation")
        state.pendingCardManagement = nil; state.showingArchivedCards = true
        try await press("caption-clear-selection", in: host)
        try await press("caption-select-" + text.id.uuidString, in: host)
        try await press("caption-restore-selected", in: host)
        for _ in 0..<30 where state.workspace.isCaptureArchived(text, in: store.captures) {
            try await Task.sleep(for: .milliseconds(30))
        }
        try expect(!state.workspace.isCaptureArchived(text, in: store.captures)
            && state.workspace.isCaptureArchived(file, in: store.captures), "Native archived selection Restore affects only chosen records")
        try expect(try Data(contentsOf: store.managedURL(for: file)!) == bytes, "Archived card operations preserve original bytes")
        state.showingArchivedCards = false
        print("PASS: \(checks) permanent caption selection checks; actual Day, Search, Clipboard and Explorer selectors; original-preserving bulk Copy/ZIP plus scoped archive/delete at narrow and wide sizes; synthetic archive and private pasteboard only")
    }
}
