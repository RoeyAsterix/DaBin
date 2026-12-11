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
    private static func nodes(_ host: NSObject) -> [SelectionAX] {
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
        if let view = host as? NSView {
            NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        }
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
    private static func click(_ node: SelectionAX, in host: NSView, topPadding: Bool = false) async throws {
        guard let window = host.window else { throw NSError(domain: "CaptionSelectionInteractionTests", code: -2) }
        let frame = node.interactionFrame
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: topPadding ? frame.maxY - 2 : frame.midY))
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: timestamp + 0.02,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "CaptionSelectionInteractionTests", code: -3)
        }
        // Send events only to this process and its offscreen window.
        // The optional padding point exercises the target above its text glyph.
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

    private static func checkBubbleCardActions(state: AppState, host: NSHostingView<AnyView>,
                                               defaults: UserDefaults, board: NSPasteboard) async throws {
        guard let window = host.window else { throw NSError(domain: "CaptionSelectionInteractionTests", code: 23) }
        let originalSize = window.frame.size
        defer { window.setContentSize(originalSize) }
        window.setContentSize(NSSize(width: 400, height: 480))
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        let caption = try state.store.createNote(text: "A fictional drawing to approve")
        try state.workspace.createProject(name: "Project Apricot", colorHex: "B56330")
        state.openDaily()
        try await mount(BoardView(state: state, theme: theme), in: host)

        func clickControl(_ id: String) async throws {
            try await click(find(id, in: host), in: host)
        }
        func clickChoice(_ title: String) async throws {
            guard let node = nodes(host).first(where: { $0.role == "AXButton" && $0.label == title && $0.enabled }) else {
                throw NSError(domain: "CaptionSelectionInteractionTests", code: 24,
                    userInfo: [NSLocalizedDescriptionKey: "Missing enabled menu choice " + title])
            }
            try await click(node, in: host)
        }

        func scrollCommandsToEnd() async throws {
            func scrollViews(_ view: NSView) -> [NSScrollView] {
                ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
            }
            guard let list = scrollViews(host).first(where: {
                !$0.isHiddenOrHasHiddenAncestor && $0.enclosingScrollView != nil &&
                    ($0.documentView?.bounds.height ?? 0) > $0.bounds.height + 1
            }), let document = list.documentView, let outer = list.enclosingScrollView else {
                // The grouped root can fit without a scrolling command list.
                return
            }
            let visible = outer.contentView.bounds
            let commands = outer.contentView.convert(list.bounds, from: list)
            try expect(commands.minY >= visible.minY - 1 && commands.maxY <= visible.maxY + 1,
                       "The entire command viewport stays in reach above the footer")
            list.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? document.bounds.height - list.bounds.height : 0))
            list.reflectScrolledClipView(list.contentView)
            try await settle(host)
        }

        let id = caption.id.uuidString
        try await clickControl("shelf-pin-" + id)
        try expect(state.workspace.shelfCaptureIDs.contains(caption.id), "The mouse pins the active card")
        try await clickControl("shelf-pin-" + id)
        try expect(!state.workspace.shelfCaptureIDs.contains(caption.id), "The same pin removes the card from the shelf")

        try await clickControl("caption-select-" + id)
        try await clickControl("caption-copy-selected")
        try expect(board.string(forType: .string) == caption.originalText,
                   "The production board sends the selected caption to the same clipboard as other app copies")
        try await clickControl("caption-clear-selection")

        try await clickControl("capture-more-" + id)
        try await clickControl("capture-menu-organize-" + id)
        try await clickChoice("Choose a project")
        // A live resize delivers several intermediate sizes before SwiftUI
        // settles. Keep the same submenu throughout repeated breakpoint crossings.
        for width in [870, 400, 680, 590, 870, 400] {
            window.setContentSize(NSSize(width: width, height: width > 600 ? 670 : 480))
            try await settle(host)
            let controls = nodes(host)
            try expect(controls.contains { $0.identifier == "bubble-action-menu" },
                       "The open Daily card menu survives a change in grid column count")
            try expect(controls.contains { $0.role == "AXButton" && $0.enabled && $0.label == "Project Apricot" },
                       "The same project submenu stays open as the card moves into a different row")
        }
        try await clickChoice("Project Apricot")
        try expect(caption.projectName == "Project Apricot", "A nested card action files the original capture")
        try await clickControl("capture-more-" + id)
        try await clickControl("capture-menu-organize-" + id)
        try await clickChoice("Back to previous menu")
        try await scrollCommandsToEnd()
        let removalMenu = try await find("bubble-action-menu", in: host)
        guard let deletion = nodes(removalMenu.object).first(where: { $0.role == "AXButton" && $0.label == "Move to Recently Deleted" }) else {
            throw NSError(domain: "CaptionSelectionInteractionTests", code: 25,
                          userInfo: [NSLocalizedDescriptionKey: "Missing the direct deletion command"])
        }
        try expect(window.frame.insetBy(dx: -1, dy: -1).contains(deletion.frame),
                   "The direct deletion command stays inside the compact window")
        try await clickChoice("Move to Recently Deleted")
        try expect(state.pendingRemoval?.id == caption.id && window.attachedSheet != nil,
                   "The last command opens confirmation for the same card using a normal mouse click")
        state.pendingRemoval = nil
        try await settle(host)

        let neighbor = try state.store.createNote(text: "A second proof", projectName: "Project Apricot")
        let previousProject = state.libraryProject
        state.openLibrary()
        state.navigateProject("Project Apricot")
        try await settle(host)
        func expectProjectFilesMenu(_ stage: String) throws {
            let controls = nodes(host)
            let menus = controls.filter { $0.identifier == "bubble-action-menu" }
            let retainedPage = menus.contains { menu in
                menu.label == "File & details" && nodes(menu.object).contains {
                    $0.role == "AXButton" && $0.enabled && $0.label == "Open details"
                }
            }
            let observed = menus.map { menu in
                menu.label + ": " + nodes(menu.object).filter { $0.role == "AXButton" }
                    .map { $0.label + " enabled=" + String($0.enabled) + " frame=" + NSStringFromRect($0.frame) }
                    .joined(separator: "; ")
            }.joined(separator: " | ")
            try expect(retainedPage,
                       "The original project's File & details menu keeps its enabled Open details action "
                       + stage + "; observed menus: " + observed)
        }
        try await clickControl("project-more-capture:" + id)
        try await scrollCommandsToEnd()
        let projectRoot = try await find("bubble-action-menu", in: host)
        let filesChoice = try await find("capture-menu-files-" + id, in: host)
        try expect(filesChoice.enabled && projectRoot.frame.intersection(window.frame).contains(filesChoice.interactionFrame),
                   "File & details is visible inside the compact project menu before its mouse click")
        try await click(filesChoice, in: host)
        try expectProjectFilesMenu("before resizing")
        for size in [NSSize(width: 1500, height: 670), NSSize(width: 400, height: 480)] {
            window.setContentSize(size)
            try await settle(host)
            try expectProjectFilesMenu("after regrouping and inspector resize to " + NSStringFromSize(size))
        }
        try await clickChoice("Open details")
        try expect(state.selectedCapture?.id == caption.id && state.route == .detail,
                   "The resized project's menu opens the same card, even with a second card in the row")
        _ = try state.store.remove(neighbor)
        state.navigateProject(previousProject)
        state.openDaily()
        try await settle(host)

        try await clickControl("capture-more-" + id)
        try await clickControl("capture-convert-to-task-menu-" + id)
        try expect(caption.isTask && caption.originalText == "A fictional drawing to approve",
                   "Make task preserves the selected capture and its contents")
        _ = try state.store.remove(caption)
    }

    /// Batch and hourly menus own deletion alerts on their SwiftUI card.
    /// After regrouping, the menu must still present the live card's alert.
    private static func checkCollectionMenuResize(state: AppState, host: NSHostingView<AnyView>, defaults: UserDefaults) async throws {
        guard let window = host.window else { throw NSError(domain: "CollectionMenuResize", code: 1) }
        let originalSize = window.frame.size, originalDay = state.selectedDay
        defer { window.setContentSize(originalSize); state.selectedDay = originalDay }
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_747_267_200)).addingTimeInterval(43_200)
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        state.openDaily()
        state.selectedDay = day
        for hour in [false, true] {
            var captures: [Capture] = []
            for i in 0..<(hour ? 4 : 2) {
                let bytes = Data("Fictional proof \(i)".utf8)
                let stamp = hour ? day.addingTimeInterval(Double(i * 10)) : day
                captures.append(try await state.store.importData(bytes, filename: "Sample \(i).txt", at: stamp,
                                                                 receipt: hour ? .automatic(.automaticClipboard) : .manual))
            }
            if !hour {
                // Keep the fixture's input deliberately opposite Daily's equal-time UUID tie order.
                captures.sort { $0.id.uuidString > $1.id.uuidString }
            }
            let receipts = state.projectReceiptCaptures(for: day)
            let cards = HourlyCaptureFeed.cards(from: receipts, filter: state.filter)
            guard cards.count == 1, let card = cards.first else {
                throw NSError(domain: "CollectionMenuResize", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Expected one collection for the seeded day"])
            }
            try expect(Set(card.captures.map(\.id)) == Set(captures.map(\.id)),
                       "The displayed collection contains exactly the imported fixtures")
            let more: String, delete: String
            switch card {
            case .capture(let batch):
                try expect(!hour && batch.isImportedBatch, "Simultaneous imports form one batch")
                guard let firstID = captures.map({ $0.id.uuidString }).min() else {
                    throw NSError(domain: "CollectionMenuResize", code: 6)
                }
                try expect(batch.primary.id.uuidString == firstID && captures.first?.id != batch.primary.id,
                           "Daily anchors equal-time imports to the lowest UUID regardless of fixture input order")
                more = "capture-more-batch-" + firstID
                delete = "capture-trash-batch-" + firstID
            case .automaticHour(let group):
                try expect(hour && group.captures.count == captures.count, "Four separate automatic actions form one hour")
                let key = "\(group.id.captureDay)-\(group.id.hour)-\(group.id.utcOffsetSeconds)"
                more = "capture-more-hour-" + key
                delete = "capture-delete-hour-" + key
            }
            window.setContentSize(NSSize(width: 400, height: 560))
            try await mount(BoardView(state: state, theme: theme), in: host)
            try await click(find(more, in: host), in: host)
            try await press("collection-original-folders", in: host)
            for size in [NSSize(width: 870, height: 670), NSSize(width: 400, height: 560)] {
                window.setContentSize(size)
                try await settle(host)
                let titles = Set(nodes(host).filter { $0.role == "AXButton" && $0.enabled }.map(\.label))
                try expect(titles.contains("Back to previous menu") && titles.contains("Sample 0.txt"),
                           "The nested file list remains attached to the same collection after reflow")
            }
            guard let back = nodes(host).first(where: { $0.role == "AXButton" && $0.label == "Back to previous menu" }) else {
                throw NSError(domain: "CollectionMenuResize", code: 3)
            }
            try expect(back.press(), "Return to collection actions")
            try await settle(host)
            try await press(delete, in: host)
            guard let sheet = window.attachedSheet, let dialog = sheet.contentView else {
                throw NSError(domain: "CollectionMenuResize", code: 4)
            }
            func buttons(_ view: NSView) -> [NSButton] {
                ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
            }
            let actions = buttons(dialog)
            try expect(actions.contains { $0.title == "Delete \(captures.count) visible captures" },
                       "The remounted card shows confirmation for its original membership")
            guard let cancel = actions.first(where: { $0.title == "Cancel" }) else { throw NSError(domain: "CollectionMenuResize", code: 5) }
            cancel.performClick(nil)
            try await settle(host)
            let saved = Set(state.store.captures.map(\.id))
            try expect(window.attachedSheet == nil && captures.allSatisfy { saved.contains($0.id) },
                       "Cancel dismisses the sheet and retains all originals")
            for capture in captures { _ = try state.store.remove(capture) }
        }
    }

    /// A recovery/composer cohort owns its own archive and preferences. Reusing
    /// the suite's offscreen host does not share any records with later tests.
    @MainActor private final class IsolatedUIFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinRecoveryUI-" + UUID().uuidString)
        let suite = "DaBinRecoveryUI." + UUID().uuidString
        let defaults: UserDefaults
        let store: CaptureStore
        let previews: PreviewService
        let auto: AutoCaptureService
        let state: AppState
        init() throws {
            defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            store = try CaptureStore(root: root.appendingPathComponent("Archive"), repairArchiveOnOpen: false)
            previews = PreviewService(store: store, defaults: defaults)
            auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
                pasteboardProvider: { fatalError("Recovery/composer QA never reads the personal clipboard") }, sourceApplicationProvider: { nil })
            state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: SelectionFixtureNotifications()), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Recovery/composer QA never copies private content") }))
        }
        func close() {
            auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); previews.shutdown()
            store.cancelArchiveRepair(); defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Recovery commands are exercised on their real screens, including the
    /// native irreversible-action confirmation. Only fictional local content
    /// and the suite's existing offscreen window are involved.
    private static func checkRecoveryScreens(host: NSHostingView<AnyView>) async throws {
        guard let window = host.window else { throw NSError(domain: "RecoveryUI", code: 1) }
        let fixture = try IsolatedUIFixture(), state = fixture.state
        let originalSize = window.frame.size, originalAppearance = window.appearance
        defer {
            host.rootView = AnyView(EmptyView()); window.setContentSize(originalSize); window.appearance = originalAppearance
            state.showingArchivedCards = false; fixture.close()
        }
        let artifactPath = ProcessInfo.processInfo.environment["DABIN_RECOVERY_QA_OUTPUT"]
        if let artifactPath { try FileManager.default.createDirectory(atPath: artifactPath, withIntermediateDirectories: true) }
        func snapshot(_ name: String) throws {
            guard let artifactPath, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: artifactPath).appendingPathComponent(name + ".png"))
            }
        }
        func checkCommands(_ ids: [String], context: String) async throws {
            let boundary = window.convertToScreen(host.convert(host.bounds, to: nil)).insetBy(dx: -1, dy: -1)
            var frames: [NSRect] = []
            for id in ids {
                let action = try await find(id, in: host), frame = action.interactionFrame
                try expect(action.enabled && frame.width >= 31 && frame.height >= 31
                           && boundary.contains(frame), "\(context): \(id) is a visible enabled action with a 32-point target")
                for other in frames {
                    let overlap = frame.intersection(other)
                    try expect(overlap.isNull || overlap.width <= 1 || overlap.height <= 1,
                               "\(context): recovery actions keep distinct hit regions")
                }
                frames.append(frame)
            }
        }
        func cancelPermanentDelete(_ id: String, context: String) async throws {
            try await press(id, in: host)
            guard let sheet = window.attachedSheet, let dialog = sheet.contentView else {
                throw NSError(domain: "RecoveryUI", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "\(context): permanent deletion did not request confirmation"])
            }
            func buttons(_ view: NSView) -> [NSButton] {
                ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
            }
            let actions = buttons(dialog)
            try expect(actions.contains { $0.title == "Delete permanently" },
                       "\(context): the destructive command remains explicitly named in confirmation")
            guard let cancel = actions.first(where: { $0.title == "Cancel" }) else {
                throw NSError(domain: "RecoveryUI", code: 3)
            }
            cancel.performClick(nil)
            try await settle(host)
            try expect(window.attachedSheet == nil, "\(context): Cancel dismisses permanent-deletion confirmation")
        }
        for style in [WorkspaceStyle.classic, .bubble, .orbit] {
            for width: CGFloat in [380, 760] {
                let context = "\(style.rawValue)-\(Int(width))-\(width == 760 ? "dark" : "light")"
                let archiveProject = "Recovery project \(context)"
                let noteProject = "Recovery notes \(context)"
                let bytes = Data("Retained original for \(context)".utf8)
                let file = try await state.store.importData(bytes, filename: "Recovery \(context).bin")
                let fileID = file.id
                guard let savedURL = state.store.managedURL(for: file) else { throw NSError(domain: "RecoveryUI", code: 4) }
                let importedBytes = try Data(contentsOf: savedURL)
                try expect(importedBytes == bytes, "\(context): the imported fixture starts with exact managed original bytes")
                try state.workspace.createProject(name: archiveProject, colorHex: WorkspaceStore.defaultProjectColorHex)
                try state.workspace.setScratchpad(text: "Exact recovery note for \(context)", project: noteProject)
                let note = state.workspace.scratchpadNote(project: noteProject)
                _ = try state.store.manageCards(captureIDs: [fileID], notes: [note], action: .archive, workspace: state.workspace)
                _ = try state.store.manageProject(name: archiveProject, action: .archive, workspace: state.workspace)
                state.showingArchivedCards = true
                window.setContentSize(NSSize(width: width, height: 900))
                window.appearance = NSAppearance(named: width == 760 ? .darkAqua : .aqua)
                try await mount(ArchivedCardsView(state: state).environment(\.daBinWorkspaceStyle, style)
                    .preferredColorScheme(width == 760 ? .dark : .light), in: host)
                let restoreCard = "archived-card-restore-" + fileID.uuidString
                let restoreNote = "archived-note-restore-" + WorkspaceSnapshot.projectKey(noteProject)
                let restoreProject = "archived-project-restore-" + archiveProject
                try await checkCommands(["archived-cards-done", restoreCard, restoreNote, restoreProject,
                                         "archived-cards-restore-visible"], context: context + " archive")
                try snapshot("archive-" + context)
                try await press(restoreCard, in: host)
                try expect(!state.workspace.isCaptureArchived(file, in: state.store.captures)
                           && state.workspace.isNoteArchived(project: noteProject),
                           "\(context): a single-card Restore does not restore the note")
                try await press(restoreNote, in: host)
                try expect(!state.workspace.isNoteArchived(project: noteProject)
                           && state.workspace.isProjectArchived(archiveProject),
                           "\(context): note Restore remains separate from project Restore")
                _ = try state.store.manageCards(captureIDs: [fileID], notes: [note], action: .archive, workspace: state.workspace)
                try await settle(host)
                try await press("archived-cards-restore-visible", in: host)
                try expect(!state.workspace.isCaptureArchived(file, in: state.store.captures)
                           && !state.workspace.isNoteArchived(project: noteProject)
                           && state.workspace.isProjectArchived(archiveProject),
                           "\(context): Restore displayed restores cards/notes and leaves the project separate")
                try await press(restoreProject, in: host)
                try expect(!state.workspace.isProjectArchived(archiveProject), "\(context): project Restore remains functional")
                try await press("archived-cards-done", in: host)
                try expect(!state.showingArchivedCards, "\(context): Done closes archive recovery")

                guard let active = state.store.currentCapture(id: fileID),
                      let activeURL = state.store.managedURL(for: active) else { throw NSError(domain: "RecoveryUI", code: 5) }
                let beforeTrash = try Data(contentsOf: activeURL)
                try expect(beforeTrash == bytes, "\(context): archive restoration retained the exact active original")
                try state.store.moveToTrash(active)
                // The archive intentionally relocates owned files when a
                // receipt enters Recently Deleted. Follow this exact UUID's
                // committed path, not its now-retired Unfiled URL.
                guard let trashed = state.store.trashedCaptures.first(where: { $0.id == fileID }),
                      let trashURL = state.store.managedURL(for: trashed) else { throw NSError(domain: "RecoveryUI", code: 6) }
                let beforeCancel = try Data(contentsOf: trashURL)
                try expect(trashed.attachmentRelativePath?.hasPrefix(".Recently Deleted/" + fileID.uuidString + "/") == true
                           && beforeCancel == bytes,
                           "\(context): Recently Deleted owns the same receipt and exact original before confirmation")
                let deletedNote = try state.workspace.trashScratchpad(project: noteProject)
                try await mount(TrashScreen(state: state).environment(\.daBinWorkspaceStyle, style)
                    .preferredColorScheme(width == 760 ? .dark : .light), in: host)
                let restoreDeleted = "trash-restore-" + fileID.uuidString
                let deleteFile = "trash-delete-" + fileID.uuidString
                let restoreDeletedNote = "trash-note-restore-" + deletedNote.id.uuidString
                let deleteNote = "trash-note-delete-" + deletedNote.id.uuidString
                try await checkCommands([restoreDeleted, deleteFile, restoreDeletedNote, deleteNote], context: context + " trash")
                try snapshot("recently-deleted-" + context)
                try await cancelPermanentDelete(deleteFile, context: context + " capture")
                try await cancelPermanentDelete(deleteNote, context: context + " note")
                guard let cancelledReceipt = state.store.trashedCaptures.first(where: { $0.id == fileID }),
                      let cancelledURL = state.store.managedURL(for: cancelledReceipt) else { throw NSError(domain: "RecoveryUI", code: 7) }
                let retainedAfterCancel = try Data(contentsOf: cancelledURL)
                try expect(cancelledURL == trashURL
                           && state.workspace.deletedScratchpads.first(where: { $0.id == deletedNote.id })?.note == deletedNote.note
                           && retainedAfterCancel == bytes,
                           "\(context): cancelling both destructive actions keeps the same trash path, note and exact original bytes")
                try await press(restoreDeleted, in: host)
                try await press(restoreDeletedNote, in: host)
                guard let restoredReceipt = state.store.currentCapture(id: fileID),
                      let restoredURL = state.store.managedURL(for: restoredReceipt) else { throw NSError(domain: "RecoveryUI", code: 8) }
                let retainedAfterRestore = try Data(contentsOf: restoredURL)
                try expect(restoredURL == savedURL
                           && !state.store.trashedCaptures.contains { $0.id == fileID }
                           && !state.workspace.deletedScratchpads.contains { $0.id == deletedNote.id }
                           && state.workspace.scratchpad(project: noteProject) == note.text
                           && retainedAfterRestore == bytes,
                           "\(context): native Restore recovers the file and note without changing their content")
            }
        }
    }

    private static func checkDailyNoteCreation(host: NSHostingView<AnyView>) async throws {
        guard let window = host.window else { throw NSError(domain: "NewNoteUI", code: 1) }
        let fixture = try IsolatedUIFixture(), state = fixture.state
        let originalSize = window.frame.size, originalAppearance = window.appearance
        defer {
            host.rootView = AnyView(EmptyView()); window.setContentSize(originalSize); window.appearance = originalAppearance
            fixture.close()
        }
        let artifactPath = ProcessInfo.processInfo.environment["DABIN_RECOVERY_QA_OUTPUT"]
        if let artifactPath { try FileManager.default.createDirectory(atPath: artifactPath, withIntermediateDirectories: true) }
        func editor() throws -> NSTextView {
            func findEditor(_ view: NSView) -> NSTextView? {
                if let text = view as? NSTextView, text.isEditable && !text.isFieldEditor { return text }
                return view.subviews.lazy.compactMap { findEditor($0) }.first
            }
            guard let editor = findEditor(host) else { throw NSError(domain: "NewNoteUI", code: 2) }
            return editor
        }
        func type(_ text: String) async throws -> NSTextView {
            let native = try editor()
            native.insertText(text, replacementRange: NSRange(location: 0, length: native.string.utf16.count))
            try await settle(host)
            try expect(native.string == text && state.newNoteText == text, "The native composer updates the actual draft verbatim")
            return native
        }
        let project = "Fictional freelance identity and packaging project — final approved client collection"
        try state.workspace.createProject(name: project, colorHex: WorkspaceStore.defaultProjectColorHex)
        let theme = ThemeSettings(defaults: fixture.defaults, systemDarkMode: false, offersBubbleStyle: true)
        for style in [WorkspaceStyle.classic, .bubble, .orbit] {
            theme.setWorkspaceStyle(style)
            state.openDaily()
            try expect(state.navigateProject(project), "The empty Day fixture chooses its authored-note destination")
            state.selectedDay = Date(timeIntervalSince1970: 1_000_000_000)
            window.setContentSize(NSSize(width: 380, height: 760))
            try await mount(BoardView(state: state, theme: theme), in: host)
            let count = state.store.captures.count
            try await press("daily-new-note", in: host)
            try expect(state.route == .newNote && state.newNoteProject == project,
                       "Empty Day opens the real note composer with the current project")
            let emptySave = try await find("new-note-save", in: host)
            try expect(!emptySave.enabled, "An empty note cannot be saved")
            let text = "Fictional \(style.rawValue) follow-up\nApprove the final proof and confirm delivery. ✅"
            let originalEditor = try await type(text)
            for width: CGFloat in [380, 760, 380] {
                window.setContentSize(NSSize(width: width, height: 760))
                try await settle(host)
                let native = try editor()
                try expect(native === originalEditor && native.string == text && state.newNoteText == text
                           && state.newNoteProject == project && state.route == .newNote,
                           "\(style.rawValue) at \(Int(width)): resizing preserves the mounted editor, draft and destination")
                let destination = try await find("new-note-destination", in: host)
                let cancel = try await find("new-note-cancel", in: host)
                let save = try await find("new-note-save", in: host)
                let boundary = window.convertToScreen(host.convert(host.bounds, to: nil)).insetBy(dx: -1, dy: -1)
                try expect(destination.label == "Save note to " + project && destination.frame.width > 0
                           && destination.frame.height > 0 && boundary.contains(destination.frame),
                           "The responsive footer retains its full destination announcement inside the viewport")
                var frames = [destination.frame]
                for (control, title, weight) in [(cancel, "Cancel", NSFont.Weight.medium), (save, "Save note", NSFont.Weight.semibold)] {
                    let frame = control.interactionFrame
                    let readableWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight)]).width + 18
                    try expect(control.enabled && frame.height >= 31 && frame.width >= readableWidth && boundary.contains(frame),
                               "\(style.rawValue) at \(Int(width)): \(title) remains readable and reachable beside a long project")
                    for other in frames {
                        let overlap = frame.intersection(other)
                        try expect(overlap.isNull || overlap.width <= 1 || overlap.height <= 1,
                                   "The destination and command targets never overlap")
                    }
                    frames.append(frame)
                }
                if width == 380 {
                    try expect(destination.frame.minY >= max(cancel.interactionFrame.maxY, save.interactionFrame.maxY) - 1,
                               "At 380 points, the long destination receives its own row above the commands")
                }
                if let artifactPath, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(fileURLWithPath: artifactPath).appendingPathComponent("new-note-\(style.rawValue)-\(Int(width)).png"))
                    }
                }
            }
            try await press("new-note-save", in: host)
            try expect(state.store.captures.count == count + 1
                       && state.store.captures.contains { $0.originalText == text && $0.projectName == project && !$0.isTask }
                       && state.newNoteText.isEmpty && state.route == .daily,
                       "Saving through the native command creates exactly one caption in its disclosed project")
            let savedIDs = Set(state.store.captures.map(\.id))
            try await press("daily-new-note", in: host)
            _ = try await type("Fictional draft to cancel without saving")
            try await press("new-note-cancel", in: host)
            try expect(state.route == .daily && state.newNoteText.isEmpty && state.newNoteProject == nil
                       && Set(state.store.captures.map(\.id)) == savedIDs,
                       "Cancel clears only the new draft, returns to Day and preserves every saved caption")
        }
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
        try await checkRecoveryScreens(host: host)
        try await checkDailyNoteCreation(host: host)
        #if DABIN_BUBBLE_QA
        try await checkBubbleCreation(state: state, host: host, defaults: defaults)
        for created in Array(store.captures) {
            _ = try store.remove(created)
        }
        #endif
        try await checkBubbleCardActions(state: state, host: host, defaults: defaults, board: board)
        try await checkCollectionMenuResize(state: state, host: host, defaults: defaults)
        let text = try store.capture(text: "Selected exact caption\nSecond line")[0]
        let link = try store.capture(text: "https://example.invalid/selection")[0]
        let bytes = Data("Selected original bytes".utf8)
        let file = try await store.importData(bytes, filename: "Original.bin")
        let task = try store.createTask(text: "Selected task")
        let hidden = try store.createNote(text: "Not selected and never exported")
        let captures = [text, file, task, link]
        try store.setOrganization(file, pinned: false, projectName: "Fictional Alpha")
        try store.setOrganization(task, pinned: false, projectName: "Fictional Beta")
        let cancelled = CaptionSelectionTransfer(clipboard: state.captureClipboard, chooseDestination: { _ in nil }, reviewDocument: { $0 })
        let cancelledCount = try await cancelled.export([text], store: store)
        try expect(cancelledCount == nil && !cancelled.isExporting, "Cancel leaves no export busy state")
        var reviewCancelledBeforeSave = true
        let reviewCancelled = CaptionSelectionTransfer(clipboard: state.captureClipboard,
            chooseDestination: { _ in reviewCancelledBeforeSave = false; return nil }, reviewDocument: { _ in nil })
        let reviewCancelledCount = try await reviewCancelled.export([text], store: store)
        try expect(reviewCancelledCount == nil && reviewCancelledBeforeSave && !reviewCancelled.isExporting,
            "Cancelling the explicit review never opens Save or leaves export busy")
        var pendingReviewStarted = false, cancelledSaveOpened = false
        let pendingTransfer = CaptionSelectionTransfer(clipboard: state.captureClipboard,
            chooseDestination: { _ in cancelledSaveOpened = true; return nil }, reviewDocument: { document in
                pendingReviewStarted = true
                try await Task.sleep(for: .seconds(30))
                return document
            })
        let pendingExport = Task { @MainActor in try await pendingTransfer.export([text], store: store) }
        for _ in 0..<40 where !pendingReviewStarted { try await Task.sleep(for: .milliseconds(10)) }
        try expect(pendingReviewStarted, "The fixture reaches an in-progress export review")
        pendingExport.cancel()
        var pendingCancelled = false
        do { _ = try await pendingExport.value } catch is CancellationError { pendingCancelled = true }
        try expect(pendingCancelled && !cancelledSaveOpened && !pendingTransfer.isExporting,
            "Cancelling an in-progress review cannot open Save and releases the export busy state")
        let sentinel = "Private clipboard sentinel"
        try expect(board.setString(sentinel, forType: .string), "Private clipboard accepts sentinel")
        var duplicateRejected = false
        do { try cancelled.copy([text, text], store: store) } catch { duplicateRejected = true }
        try expect(duplicateRejected && board.string(forType: .string) == sentinel,
            "Invalid copy fails before replacing previous clipboard contents")
        let failed = CaptionSelectionTransfer(clipboard: state.captureClipboard, chooseDestination: { _ in root.appendingPathComponent("never.zip") },
            exportDocument: { _, _ in throw NSError(domain: "Synthetic export failure", code: 1) }, reviewDocument: { $0 })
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
            let transfer = CaptionSelectionTransfer(clipboard: state.captureClipboard, chooseDestination: {
                requestedIDs = $0.items.map(\.id); return destination
            }, reviewDocument: { try await ProjectWorkspaceExport.prepareForReview($0).document })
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
            try await click(find("caption-select-all", in: host), in: host, topPadding: true)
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
