import AppKit
import ApplicationServices
import Darwin
import SwiftUI

@MainActor private final class WorkspaceWindowReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct WorkspaceAXNode {
    let object: NSObject
    func value(_ name: String) -> Any? {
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
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    // Native menu titles can expose attributed text on newer macOS versions.
    static func plainText(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }
    var label: String? {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription"),
         value("accessibilityValue"), attribute("AXValue")].compactMap { Self.plainText($0) }.first { !$0.isEmpty }
    }
    var textDiagnostic: String {
        let modern = ["accessibilityLabel", "accessibilityTitle", "accessibilityDescription", "accessibilityValue"]
            .map { "\($0)=\(String(describing: value($0)))" }
        let legacy = ["AXTitle", "AXDescription", "AXValue"]
            .map { "\($0)=\(String(describing: attribute($0)))" }
        return "type=\(type(of: object)), role=\(role), resolvedLabel=\(String(describing: label)), "
            + "frame=\(frame), interactionFrame=\(interactionFrame), " + (modern + legacy).joined(separator: ", ")
    }
    var valueText: String { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? "" }
    var help: String? { (value("accessibilityHelp") as? String) ?? (attribute("AXHelp") as? String) }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var interactionFrame: NSRect {
        if let cell = object as? NSCell, let view = cell.controlView, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return frame
    }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func setText(_ text: String) -> Bool {
        if let field = object as? NSTextField {
            // Editing through AppKit's field editor sends the same change
            // notifications as typing. A bare AX value setter may only change
            // the backing value without notifying SwiftUI's text binding.
            field.selectText(nil)
            guard let editor = field.currentEditor() as? NSTextView else { return false }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return true
        }
        let selector = NSSelectorFromString("setAccessibilityValue:")
        guard object.responds(to: selector) else { return false }
        _ = object.perform(selector, with: text as NSString)
        return true
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        if object.responds(to: selector) {
            typealias Action = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
        }
        let legacy = NSSelectorFromString("accessibilityPerformAction:")
        guard actions.contains("AXPress"), object.responds(to: legacy) else { return false }
        _ = object.perform(legacy, with: "AXPress" as NSString)
        return true
    }
    var actions: [String] { (value("accessibilityActionNames") as? [String]) ?? [] }
    var supportsAccessiblePress: Bool {
        object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            || (actions.contains("AXPress") && object.responds(to: NSSelectorFromString("accessibilityPerformAction:")))
    }
    func showMenu() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformShowMenu")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var children: [Any] {
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let children = value(name) as? [Any] { result += children }
        }
        if let children = attribute("AXChildren") as? [Any] { result += children }
        return result
    }
}

/// Capture and close only native menus opened by this fixture. Cancellation
/// occurs on the tracking run loop, never reentrantly in the begin observer.
@MainActor private final class WorkspaceWindowMenuTracking {
    private let deadline = ProcessInfo.processInfo.systemUptime + 2
    private weak var window: NSWindow?
    private(set) var menus: [NSMenu] = []
    private(set) var ended = Set<ObjectIdentifier>()
    private(set) var timedOut = false
    init(window: NSWindow?) { self.window = window }
    func began(_ menu: NSMenu) {
        if !menus.contains(where: { $0 === menu }) { menus.append(menu) }
    }
    func didEnd(_ menu: NSMenu) { ended.insert(ObjectIdentifier(menu)) }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        guard let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return }
        NSApp.postEvent(escape, atStart: true)
    }
}

@MainActor private struct WorkspacePlanningHarness: View {
    @ObservedObject var draft: NewTaskDraft
    var body: some View { TaskPlanningEditor(planning: $draft.planning).padding(16) }
}

/// Exercises the production workspace using native accessible actions in an
/// isolated window. Fixtures never use the user's archive or system clipboard.
@main @MainActor private final class WorkspaceWindowTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    @MainActor private static var checks = 0

    static func main() {
        let application = NSApplication.shared
        let delegate = WorkspaceWindowTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                print("COMPLETE: WorkspaceWindowTests finished every fixture and cleanup")
                result = 0
            } catch {
                result = 1
                fputs("Workspace window QA failed: \(error)\n", stderr)
            }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    @MainActor private static func expect(_ condition: Bool, _ message: String) throws {
        checks += 1
        if !condition { throw NSError(domain: "WorkspaceWindowTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    @MainActor private static func settleNavigation() async {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(120))
        settle()
    }
    @MainActor private static func listScrollView(in view: NSView) throws -> NSScrollView {
        if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor, scroll.bounds.height > 80 { return scroll }
        for child in view.subviews {
            if let scroll = try? listScrollView(in: child) { return scroll }
        }
        throw NSError(domain: "WorkspaceWindowTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Workspace list has no native scroll view"])
    }
    @MainActor private static func lazyViewport(in view: NSView) -> WorkspaceLazyViewportView? {
        if let viewport = view as? WorkspaceLazyViewportView { return viewport }
        return view.subviews.lazy.compactMap { lazyViewport(in: $0) }.first
    }
    @MainActor private static func userScroll(_ scroll: NSScrollView, to y: CGFloat) {
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }
    @MainActor private static func selectedCardIsVisible(_ id: UUID, in view: NSView, window: NSWindow) throws -> Bool {
        let scroll = try listScrollView(in: view)
        let visible = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
        let card = try find(view, id: "workspace-item-\(id.uuidString)")
        return card.frame.width > 0 && card.frame.height > 0 && visible.contains(NSPoint(x: card.frame.midX, y: card.frame.midY))
    }
    @MainActor private static func nativeListDescription(_ scroll: NSScrollView) -> String {
        let geometry = "offset=\(scroll.contentView.bounds.origin), viewport=\(scroll.contentView.bounds.size), document=\(String(describing: scroll.documentView?.frame))"
        guard let table = scroll.documentView as? NSTableView else { return geometry }
        var rows: [String] = []
        // Diagnostics must not instantiate offscreen rows or request their AX trees.
        table.enumerateAvailableRowViews { row, index in
            rows.append("\(index):\(row.frame)")
        }
        return geometry + ", logicalRows=\(table.numberOfRows), visibleRange=\(table.rows(in: table.visibleRect)), availableRows=[\(rows.joined(separator: "; "))]"
    }
    @MainActor private static func nodes(_ view: NSView, includeSubviews: Bool = true, flushLayout: Bool = true) -> [WorkspaceAXNode] {
        if flushLayout { view.layoutSubtreeIfNeeded() }
        var seen = Set<ObjectIdentifier>()
        var result: [WorkspaceAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 50, let object = value as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = WorkspaceAXNode(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
            if includeSubviews, let native = object as? NSView {
                native.subviews.forEach { visit($0, depth: depth + 1) }
            }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    @MainActor private static func scrollControlIntoView(_ view: NSView, id: String, window: NSWindow) async throws -> WorkspaceAXNode {
        let scroll = try listScrollView(in: view)
        guard let document = scroll.documentView else {
            throw NSError(domain: "WorkspaceWindowTests", code: 10,
                userInfo: [NSLocalizedDescriptionKey: "Today scroll view has no native document"])
        }
        // Lazy receipt rows precede the plan. Materialize the real plan by
        // scrolling its native viewport; an AX lookup alone cannot reveal it.
        for _ in 0..<48 {
            view.layoutSubtreeIfNeeded()
            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            if let target = nodes(view, includeSubviews: false).first(where: { $0.identifier == id }),
               target.frame.width > 0 && target.frame.height > 0 {
                if viewport.insetBy(dx: -1, dy: -1).contains(target.frame) { return target }
                let targetRect = document.convert(window.convertFromScreen(target.frame), from: nil)
                _ = document.scrollToVisible(targetRect.insetBy(dx: -2, dy: -6))
            } else {
                let maximum = max(0, document.bounds.maxY - scroll.contentView.bounds.height)
                let direction: CGFloat = document.isFlipped ? 1 : -1
                let next = min(maximum, max(0, scroll.contentView.bounds.minY + direction * scroll.contentView.bounds.height * 0.7))
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: next))
            }
            scroll.reflectScrolledClipView(scroll.contentView)
            await settleNavigation()
        }
        throw NSError(domain: "WorkspaceWindowTests", code: 11,
            userInfo: [NSLocalizedDescriptionKey: "Could not reveal native Today control \(id); \(nativeListDescription(scroll))"])
    }
    @MainActor private static func find(_ view: NSView, id: String) throws -> WorkspaceAXNode {
        for _ in 0..<6 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            settle()
        }
        fputs("Workspace controls at failure: \(nodes(view).compactMap { $0.identifier ?? $0.label }.joined(separator: "; "))\n", stderr)
        throw NSError(domain: "WorkspaceWindowTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing workspace control \(id)"])
    }
    @MainActor private static func chooseNewTaskFromPlus() async throws {
        await settleNavigation()
        let options = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { nodes($0) }
        guard let task = options.first(where: { $0.identifier == "new-menu-task" }) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 41,
                userInfo: [NSLocalizedDescriptionKey: "Plus did not expose New task"])
        }
        try expect(task.press(), "The real Plus menu retains an accessible New task action")
        await settleNavigation()
    }
    @MainActor private static func checkProjectOpenTarget(in view: NSView, viewport: NSRect, message: String) throws {
        let candidates = nodes(view).filter {
            $0.identifier?.hasPrefix("project-preview-") == true || $0.identifier?.hasPrefix("project-details-") == true
                || $0.identifier?.hasPrefix("capture-open-title-") == true
        }
        let reachable = candidates.contains {
            $0.isEnabled && $0.supportsAccessiblePress && $0.interactionFrame.width >= 32
                && $0.interactionFrame.height >= 32
                && viewport.insetBy(dx: -1, dy: -1).contains($0.interactionFrame)
        }
        let diagnostic = reachable ? "" : "; viewport=\(viewport); candidates=" + candidates.map {
            "\($0.identifier ?? "nil")[\($0.role)] enabled=\($0.isEnabled), frame=\($0.frame), hit=\($0.interactionFrame), legacyActions=\($0.actions), modernPress=\($0.object.responds(to: NSSelectorFromString("accessibilityPerformPress")))"
        }.joined(separator: "; ")
        try expect(reachable, message + diagnostic)
    }
    @MainActor private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }
    @MainActor private static func nativeWorkspaceMenu(_ host: NSView, id: String = "project-filter-menu", containing title: String) async throws -> NSMenu {
        let target = try find(host, id: id)
        guard let window = host.window else {
            throw NSError(domain: "WorkspaceWindowTests", code: 14,
                userInfo: [NSLocalizedDescriptionKey: "Project filter menu needs its owned fixture window"])
        }
        let visible = window.convertToScreen(host.convert(host.bounds, to: nil))
        // An AX cell can outlive/recycle its former control view. Only use a
        // native control's hit rectangle when it still owns this exact cell
        // and belongs to the current fixture; otherwise retain the AX frame.
        let nativeControl: NSControl? = {
            let control: NSControl?
            if let cell = target.object as? NSCell, let candidate = cell.controlView as? NSControl,
               candidate.cell === cell { control = candidate }
            else { control = target.object as? NSControl }
            guard let control, control.window === window, control.isDescendant(of: host),
                  !control.isHiddenOrHasHiddenAncestor else { return nil }
            return control
        }()
        let frame = nativeControl.map { window.convertToScreen($0.convert($0.bounds, to: nil)) } ?? target.frame
        let advertisedAXEnabled: Bool? = target.object.responds(to: NSSelectorFromString("isAccessibilityEnabled"))
            ? target.isEnabled : nil
        let enabled = nativeControl?.isEnabled ?? (target.object as? NSCell)?.isEnabled ?? advertisedAXEnabled
        let cell = target.object as? NSCell
        let formerControl = cell?.controlView
        let detail = "type=\(String(describing: type(of: target.object))) role=\(target.role) "
            + "AX=\(NSStringFromRect(target.frame)) interaction=\(NSStringFromRect(frame)) visible=\(NSStringFromRect(visible)) "
            + "AXEnabled=\(String(describing: advertisedAXEnabled)) nativeEnabled=\(String(describing: nativeControl?.isEnabled)) cellEnabled=\(String(describing: cell?.isEnabled)) "
            + "cellControl=\(String(describing: formerControl.map { String(describing: type(of: $0)) })) "
            + "sameCell=\(cell != nil && (formerControl as? NSControl)?.cell === cell) ownWindow=\(formerControl?.window === window) "
            + "actions=\(target.actions)"
        fputs("Project filter native target: \(detail)\n", stderr)
        // Native borderless menus retain intrinsic hosts inside SwiftUI's
        // 32-point layout frame. Test the real native bounds and action, as the
        // existing header fixture does, without inventing larger AX geometry.
        try expect(enabled != false && frame.width > 0 && frame.height > 0
            && visible.insetBy(dx: -1, dy: -1).contains(frame),
            "Narrow project filter menu has a visible owned native target without a disabled state: " + detail)
        let tracking = WorkspaceWindowMenuTracking(window: window)
        let center = NotificationCenter.default
        let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.began(menu) }
        }
        let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.didEnd(menu) }
        }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { tracking.cancel() } }
        RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
        // SwiftUI's virtual AXMenuButton can expose modern actions while its
        // legacy AXActionNames array is empty. Exercise the owned control's
        // actual modern action before falling back to synthetic mouse input.
        var accepted = target.showMenu()
        if !accepted && tracking.menus.isEmpty { accepted = target.press() }
        if !accepted && tracking.menus.isEmpty {
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let timestamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
                throw NSError(domain: "WorkspaceWindowTests", code: 15)
            }
            NSApp.postEvent(up, atStart: true); window.sendEvent(down)
            if let release = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                try expect(release.windowNumber == window.windowNumber, "Native filter-menu release belongs only to the fixture")
                window.sendEvent(release)
            }
        }
        await settleNavigation()
        guard let menu = tracking.menus.first(where: { menuItems($0).contains { $0.title == title } }) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 16,
                userInfo: [NSLocalizedDescriptionKey: "Project filter exposes a real native menu containing \(title); "
                    + "actionAccepted=\(accepted), timedOut=\(tracking.timedOut), observedMenus="
                    + tracking.menus.map { menuItems($0).map(\.title).joined(separator: " | ") }.joined(separator: "; ")])
        }
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)),
            "Actual project filter menu closes before item dispatch")
        return menu
    }
    @MainActor private static func selectProjectFilter(_ title: String, in host: NSView, style: WorkspaceStyle, message: String) async throws {
        if nodes(host).contains(where: { $0.identifier == "project-filter-menu" && $0.frame.width > 0 && $0.frame.height > 0 }) {
            let identifier = title == "Clear type filter" ? "project-filter-clear" : "project-filter-" + title
            if style == .bubble {
                try expect(try find(host, id: "project-filter-menu").press(), "Open the in-board project type menu")
                await settleNavigation()
                let item = try find(host, id: identifier)
                try expect(item.isEnabled && item.press(), message)
                await settleNavigation()
                return
            }
            let menu = try await nativeWorkspaceMenu(host, containing: title)
            guard let item = menuItems(menu).first(where: {
                $0.identifier?.rawValue == identifier || WorkspaceAXNode(object: $0).identifier == identifier
            }), let owner = item.menu else {
                throw NSError(domain: "WorkspaceWindowTests", code: 17,
                    userInfo: [NSLocalizedDescriptionKey: "Native project filter keeps exact menu item identity \(identifier)"])
            }
            try expect(item.title == title && item.isEnabled && !item.isHidden && item.action != nil, message)
            owner.performActionForItem(at: owner.index(of: item))
            await settleNavigation()
        } else {
            try expect(try find(host, id: "project-filter-" + title).press(), message)
            settle()
        }
    }
    @MainActor private static func findLabeled(_ view: NSView, label: String) throws -> WorkspaceAXNode {
        for _ in 0..<6 {
            let available = nodes(view)
            if let field = available.first(where: { ($0.object as? NSTextField)?.placeholderString == label }) { return field }
            if let node = available.first(where: {
                $0.label == label || ($0.object as? NSTextField)?.placeholderString == label
            }) { return node }
            settle()
        }
        fputs("Editor controls at failure: \(nodes(view).compactMap { $0.label }.joined(separator: "; "))\n", stderr)
        throw NSError(domain: "WorkspaceWindowTests", code: 7, userInfo: [NSLocalizedDescriptionKey: "Missing labeled control \(label)"])
    }
    @MainActor private static func saveImage(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 3)
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 4)
        }
        try data.write(to: url, options: .atomic)
    }

    @MainActor private static func checkCaptions(state: AppState, theme: ThemeSettings, hosting: NSView,
                                               window: NSWindow, evidence: URL) async throws {
        state.workspaceZoom.reset()
        state.filter = .all
        state.clearNewNoteDraft()
        state.libraryProject = "Fictional captions project A"
        state.openInbox()
        window.setContentSize(NSSize(width: 380, height: 680))
        theme.setDarkMode(false)
        await settleNavigation()

        let projectA = "Fictional captions project A", projectB = "Fictional captions project B"
        for project in [projectA, projectB] {
            try state.workspace.createProject(name: project, colorHex: WorkspaceStore.defaultProjectColorHex)
        }
        state.newTaskDraft.reset()
        func checkRemovedComposer() throws {
            let removed: Set<String> = ["inbox-quick-text", "inbox-quick-save", "inbox-quick-destination"]
            try expect(!nodes(hosting).contains { removed.contains($0.identifier ?? "") },
                "Captions omits the removed idea/task input, save menu and destination row")
            try expect(try find(hosting, id: "timeline-action-add").isEnabled,
                "The shared New task button remains available from Captions")
        }
        func chooseProject(_ title: String, controlID: String = "workspace-project-picker") async throws {
            try expect(try find(hosting, id: controlID).press(),
                "The shared project chooser opens through its real control")
            await settleNavigation()
            guard let popup = NSApp.windows.first(where: { candidate in
                candidate.isVisible && candidate.contentView.map {
                    nodes($0).contains { $0.identifier == "project-picker-search" }
                } == true
            }), let content = popup.contentView else {
                throw NSError(domain: "WorkspaceWindowTests", code: 18,
                    userInfo: [NSLocalizedDescriptionKey: "The project chooser must expose its search field"])
            }
            if controlID == "new-task-project-menu" {
                try saveImage(content, to: evidence.appendingPathComponent("new-task-project-picker.png"))
            }
            if title != "Unfiled" && title != "All projects" {
                try expect(try find(content, id: "project-picker-search").setText(title),
                    "The project chooser accepts native filtering text")
                await settleNavigation()
            }
            try expect(try findLabeled(content, label: "Project " + title).press(),
                "The native project choice selects \(title)")
            await settleNavigation()
            try expect(!popup.isVisible || !nodes(content).contains { $0.identifier == "project-picker-search" },
                "Selecting a project dismisses the chooser")
        }
        try checkRemovedComposer()
        let taskDestinations: [(String, String, String?, String)] = [
            (projectA, projectB, nil, "Fictional task retains its original project through Settings"),
            ("Unfiled", projectA, nil, "Fictional unfiled task remains unfiled"),
            (projectB, projectB, nil, "Fictional task follows the latest selected project"),
            (projectA, projectA, projectB, "Fictional task chooses another project before typing"),
            (projectB, projectA, "Unfiled", "Fictional task explicitly chooses Unfiled before typing")
        ]
        for (project, nextProject, override, taskText) in taskDestinations {
            try await chooseProject(project)
            try expect(try find(hosting, id: "timeline-action-add").press(),
                "Captions Plus opens its creation menu")
            try await chooseNewTaskFromPlus()
            try expect(state.route == .newTask, "The native Plus action opens New task")
            try expect(state.newTaskProject == (project == "Unfiled" ? nil : project),
                "A fresh task defaults to the project currently being viewed")
            if let override {
                try await chooseProject(override, controlID: "new-task-project-menu")
                try expect(state.libraryProject == (project == "Unfiled" ? nil : project)
                    && state.newTaskDraft.projectWasChosen,
                    "The task dropdown changes its own destination without navigating the workspace")
                try saveImage(hosting, to: evidence.appendingPathComponent(
                    override == "Unfiled" ? "new-task-unfiled.png" : "new-task-chosen-project.png"))
            }
            let input = try findLabeled(hosting, label: "Task text")
            guard let editor = input.object as? NSTextView, editor.isEditable, editor.window === window else {
                throw NSError(domain: "WorkspaceWindowTests", code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "Task input must expose its native editable text view"])
            }
            try expect(window.makeFirstResponder(editor), "The task editor accepts native keyboard focus")
            editor.insertText(taskText, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            await settleNavigation()
            let chosenProject = override ?? project
            let destination = chosenProject == "Unfiled" ? nil : chosenProject
            try expect(state.newTaskDraft.text == taskText && state.newTaskProject == destination,
                "Native task typing retains the project selected when the draft was opened")
            try expect(try find(hosting, id: "board-settings").press(), "Settings opens without discarding the task draft")
            await settleNavigation()
            try await chooseProject(nextProject)
            try expect(try find(hosting, id: "board-back").press(), "Back returns to the retained task editor")
            await settleNavigation()
            try expect(state.route == .newTask && state.newTaskDraft.text == taskText
                && state.newTaskProject == destination,
                "Settings and project browsing preserve authored task text and its explicit destination")
            _ = try findLabeled(hosting, label: "Save task to " + (destination ?? "Unfiled"))
            try expect(try findLabeled(hosting, label: "Add task").press(), "The task editor saves through its native Add task action")
            await settleNavigation()
            try expect(state.store.captures.contains {
                $0.originalText == taskText && $0.projectName == destination && $0.isTask
            }, "The native Add task action saves the complete text in the disclosed project")
            try expect(state.route == .inbox && state.newTaskDraft.text.isEmpty,
                "Saving returns to Captions and clears the saved task draft")
            try checkRemovedComposer()
        }

        _ = try state.store.capture(text: "Fictional unfiled caption text")
        _ = try state.store.capture(text: "https://example.invalid/fictional-caption-reference")
        _ = try state.store.createTask(text: "Fictional unfiled caption task")
        _ = try await state.store.importData(Data("Fictional caption attachment".utf8), filename: "Fictional-caption.dat")
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { bounds in
            NSColor.systemPurple.setFill(); bounds.fill(); return true
        }
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 19)
        }
        _ = try await state.store.importData(png, filename: "Fictional-caption.png")
        state.libraryProject = nil
        state.clearNewNoteDraft()
        state.selectedDay = Date()
        state.setWeekEndingDay(Date())
        let modeIDs = ["timeline-mode-daily", "timeline-mode-weekly"]
        let captionFilters = CaptureFilter.selectableTypes.filter { $0 != .tasks }
        let rowIDs = modeIDs + captionFilters.map { "capture-filter-" + $0.rawValue }
        for dark in [false, true] {
            theme.setDarkMode(dark)
            // This is a full BoardView, so use its real minimum content
            // width from BoardResizeGeometry (380; 400 with the robot frame).
            for width in [BoardResizeGeometry.minimumContentSize.width, 400, 760] {
                window.setContentSize(NSSize(width: width, height: 680))
                for route in [BoardRoute.inbox, .daily, .weekly] {
                    state.route = route
                    state.filter = .all
                    await settleNavigation()
                    let viewport = window.convertToScreen(hosting.convert(hosting.bounds, to: nil)).insetBy(dx: -1, dy: -1)
                    let row = try find(hosting, id: "captions-toolbar")
                    let controls = try rowIDs.map { try find(hosting, id: $0) }
                    try expect(!nodes(hosting).contains { $0.identifier == "capture-filter-tasks" },
                        "The Captions toolbar offers no Tasks filter on \(route)")
                    try expect(row.frame.width > 0 && row.frame.height > 0 && viewport.contains(row.frame),
                        "Captions has a wholly visible toolbar on \(route) at \(Int(width)) points in \(dark ? "dark" : "light") mode")
                    let stackedBubbleFilters = theme.workspaceStyle == .bubble && route != .inbox && width < 760
                    for (index, control) in controls.enumerated() {
                        try expect(control.isEnabled && control.frame.width >= 28 && control.frame.height >= 28
                            && viewport.contains(control.frame),
                            "\(control.identifier ?? "Captions control") has a visible usable target on \(route) at \(Int(width)) points")
                        let rowStart = stackedBubbleFilters && index >= modeIDs.count ? modeIDs.count : 0
                        try expect(abs(control.frame.midY - controls[rowStart].frame.midY) <= 2,
                            "Caption controls assigned to the same row align on \(route) at \(Int(width)) points")
                        if index > rowStart {
                            try expect(controls[index - 1].frame.maxX <= control.frame.minX + 0.5,
                                "Adjacent caption controls do not overlap on \(route) at \(Int(width)) points")
                        }
                    }
                    if route != .inbox {
                        let date = try find(hosting, id: "timeline-date")
                        try expect(viewport.contains(date.frame), "Date navigation remains wholly visible")
                        if width == 760 {
                            try expect(abs(date.frame.midY - controls[0].frame.midY) <= 2 && row.frame.height <= 38,
                                "Normal-width date, Day/Week and type controls share one compact timeline row")
                        } else if stackedBubbleFilters {
                            let firstFilter = controls[modeIDs.count]
                            try expect(abs(date.frame.midY - controls[0].frame.midY) <= 2
                                && date.frame.maxX <= controls[0].frame.minX + 0.5
                                && controls[0].frame.minY >= firstFilter.frame.maxY - 1 && row.frame.height <= 74,
                                "Narrow Bubble timelines place date and Day/Week above the type filters without overlap")
                        } else {
                            try expect(date.frame.minY >= controls[0].frame.maxY - 1 && row.frame.height <= 74,
                                "Narrow timelines use a compact second row without shrinking controls")
                        }
                    } else {
                        let available = nodes(hosting)
                        try expect(!available.contains { $0.frame.width > 0 && $0.frame.height > 0
                            && (["Paste", "Add files", "Add items"].contains($0.label ?? "")
                                || $0.label?.contains("Drop items here.") == true) },
                            "Captions no longer renders the removed Paste, add-items controls or drop-items hint")
                        try checkRemovedComposer()
                    }
                    try saveImage(hosting, to: evidence.appendingPathComponent("captions-\(route)-\(Int(width))x680-\(dark ? "dark" : "light").png"))
                    if !dark && width == 760 {
                        for filter in captionFilters {
                            try expect(try find(hosting, id: "capture-filter-" + filter.rawValue).press(),
                                "The real \(filter.title) caption filter activates on \(route)")
                            await settleNavigation()
                            let filtered = state.store.captures.filter { !$0.isTask && filter.includes($0) }
                            try expect(state.filter == filter && !filtered.isEmpty,
                                "Native \(filter.title) filtering has matching archived fixture content on \(route)")
                            if route == .daily {
                                let captions = state.dailyCaptureSnapshot.captures
                                try expect(!captions.isEmpty && captions.allSatisfy { !$0.isTask && filter.includes($0) },
                                    "Daily content obeys its selected native caption filter")
                            } else if route == .weekly {
                                let weekly = state.weeklyCaptureSnapshot.visibleCaptures
                                try expect(!weekly.isEmpty && weekly.allSatisfy { !$0.isTask && filter.includes($0) },
                                    "Weekly content obeys its selected native caption filter")
                            }
                        }
                        let dayBeforeClear = state.selectedDay, weekBeforeClear = state.weeklyDays
                        let queryBeforeClear = state.query, projectBeforeClear = state.libraryProject
                        let sourceBeforeClear = state.workspace.sourceApplication
                        try expect(try find(hosting, id: "capture-filter-clear").press(),
                            "Clear type filter remains an explicit native button only while filtered")
                        await settleNavigation()
                        try expect(state.filter == .all && state.selectedDay == dayBeforeClear && state.weeklyDays == weekBeforeClear
                            && state.query == queryBeforeClear && state.libraryProject == projectBeforeClear
                            && state.workspace.sourceApplication == sourceBeforeClear,
                            "Clearing a type preserves project, words, day/week and source scope")
                    }
                }
            }
        }
        theme.setDarkMode(false)
        state.route = .inbox
        state.filter = .all
        window.setContentSize(NSSize(width: 380, height: 680))
        await settleNavigation()
        try expect(try find(hosting, id: "timeline-mode-daily").press(), "Day activates from the unified Captions row")
        await settleNavigation()
        try expect(state.route == .daily, "The real Day control opens the daily caption view")
        try expect(try find(hosting, id: "timeline-mode-weekly").press(), "Week activates from the same caption row")
        await settleNavigation()
        try expect(state.route == .weekly, "The real Week control opens the weekly caption view")
        try await checkTaskSeparation(state: state, hosting: hosting, window: window)
        state.openInbox()
        await settleNavigation()
    }

    @MainActor private static func checkTaskSeparation(state: AppState, hosting: NSView, window: NSWindow) async throws {
        let previousProject = state.libraryProject
        let previousTaskScope = state.todayPlanningScope
        let project = "Fictional separate captions and tasks"
        try state.workspace.createProject(name: project, colorHex: WorkspaceStore.defaultProjectColorHex)
        state.libraryProject = project
        defer {
            state.libraryProject = previousProject
            state.todayPlanningScope = previousTaskScope
        }
        let now = Date()
        state.selectedDay = now
        state.setWeekEndingDay(now)
        state.filter = .all
        window.setContentSize(NSSize(width: 760, height: 680))
        let caption = try state.store.capture(text: "Fictional reference that stays a caption", at: now, projectName: project)[0]
        let convertible = try state.store.capture(text: "Fictional reference to turn into a task", at: now, projectName: project)[0]
        let task = try state.store.createTask(text: "Fictional task created directly", at: now, projectName: project)
        let captionID = "caption-select-" + caption.id.uuidString
        let convertibleID = "caption-select-" + convertible.id.uuidString
        let taskID = "caption-select-" + task.id.uuidString

        func checkCaptions(converted: Bool) async throws {
            for route in [BoardRoute.inbox, .daily, .weekly] {
                state.route = route
                await settleNavigation()
                let identifiers = Set(nodes(hosting).compactMap(\.identifier))
                try expect(identifiers.contains(captionID) && !identifiers.contains(taskID),
                    "\(route) displays the caption and excludes the existing task")
                try expect(identifiers.contains(convertibleID) == !converted,
                    "\(route) follows the converted record's current task membership")
            }
        }

        try await checkCaptions(converted: false)
        state.convertToTask(convertible)
        try expect(convertible.isTask, "Turning the caption into a task changes the same saved record")
        await settleNavigation()
        try expect(state.route == .weekly && !nodes(hosting).contains { $0.identifier == convertibleID },
            "The converted card leaves the mounted Week without opening another screen")
        try expect(try find(hosting, id: "caption-conversion-undo").press(),
            "The native Captions banner offers Undo after the converted card leaves the list")
        await settleNavigation()
        try expect(!convertible.isTask, "Undo returns the same record to caption membership")
        try await checkCaptions(converted: false)
        state.convertToTask(convertible)
        try await checkCaptions(converted: true)
        try expect(try find(hosting, id: "primary-today").press(), "Open the dedicated Tasks tab")
        await settleNavigation()
        state.todayPlanningScope = "today"
        await settleNavigation()
        let identifiers = Set(nodes(hosting).compactMap(\.identifier))
        try expect(state.route == .reminders && identifiers.contains(taskID) && identifiers.contains(convertibleID)
                   && !identifiers.contains(captionID),
            "Tasks shows the newly converted and existing tasks without the ordinary caption")

    }

    /// Project List restoration is asynchronous and uses estimated row heights.
    /// Wait for the actual selected control, bounded independently of navigation latency.
    @MainActor private static func waitForVisibleExplorerItem(_ id: UUID, in hosting: NSView, window: NSWindow) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(30))
            hosting.layoutSubtreeIfNeeded()
            let scroll = try listScrollView(in: hosting)
            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            if let target = nodes(hosting).first(where: { $0.identifier == "workspace-item-" + id.uuidString }),
               viewport.contains(NSPoint(x: target.frame.midX, y: target.frame.midY)) { return }
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw NSError(domain: "WorkspaceWindowTests", code: 21,
                      userInfo: [NSLocalizedDescriptionKey: "The selected Explorer item never became visible after project restoration"])
    }

    @MainActor private static func checkExplorer(state: AppState, hosting boardHosting: NSView, window: NSWindow, evidence: URL) async throws {
        // The global Explorer remains a supported production view. Mount it
        // directly here so its inspector/viewport regressions stay covered
        // independently of the new named-project workspace presentation.
        let hosting = NSHostingView(rootView: ExplorerScreen(state: state))
        window.contentView = hosting
        defer { window.contentView = boardHosting }
        state.libraryProject = "Explorer review"
        let first = try state.store.createNote(text: "A client follow-up with a clear next step", projectName: "Explorer review")
        _ = try state.store.createNote(text: "A second reference", projectName: "Explorer review")
        state.workspace.mode = .collection; state.workspace.explorerShowsDailyFiles = false
        state.filter = .all; state.libraryPinnedOnly = false
        state.workspace.explorerQuery = ""; state.workspace.dateFilter = .anytime
        state.workspace.sourceApplication = nil; state.workspace.originFilter = .all
        state.openLibrary(); window.setContentSize(NSSize(width: 1000, height: 720)); await settleNavigation()
        try expect(try find(hosting, id: "explorer-search").frame.width > 100, "Explorer search is available in its project")
        try expect(try find(hosting, id: "workspace-item-\(first.id.uuidString)").press(), "Explorer row accessible action activates")
        await settleNavigation()
        try expect(state.route == .detail && state.selectedCapture?.id == first.id && state.workspace.selectedCaptureID == first.id,
            "An ordinary Explorer card action opens its content inside DaBin")
        state.back(); await settleNavigation()
        try expect(state.route == .library && state.workspace.selectedCaptureID == first.id,
            "Back restores the Explorer selection and its retained inspector")
        try expect(try find(hosting, id: "explorer-open-details").isEnabled, "Inspector exposes full details")
        try expect(try find(hosting, id: "explorer-inspector").frame.width > 400, "Expanded preview uses available width")
        try expect(try find(hosting, id: "explorer-search").press(), "Explorer search opens through its accessible button")
        await settleNavigation()
        try expect(state.route == .search && state.searchProject == nil && state.libraryProject == "Explorer review",
            "Explorer's Search everything button starts global Search without changing its project")
        state.query = "follow-up"
        state.back(); await settleNavigation()
        try expect(state.route == .library && state.workspace.explorerQuery.isEmpty
            && state.workspace.selectedCaptureID == first.id,
            "Back from global Search retains the Explorer selection without adding a hidden project query")
        try expect(try find(hosting, id: "explorer-daily-files").press(), "Daily files action is keyboard accessible")
        await settleNavigation()
        let days = try state.store.explorerDocuments(project: "Explorer review")
        try expect(days.count == 1, "One daily document groups a project's day")
        try expect(try find(hosting, id: "explorer-day-\(days[0].id)").press(), "Daily document selects in place")
        await settleNavigation()
        try expect(state.route == .library, "Wide daily file preview remains in Explorer")
        try saveImage(hosting, to: evidence.appendingPathComponent("explorer-expanded-daily.png"))
        state.workspace.explorerShowsDailyFiles = false
        window.setContentSize(NSSize(width: 380, height: 430)); await settleNavigation()
        try expect(state.workspace.selectedCaptureID == first.id && state.workspace.explorerQuery.isEmpty,
            "Compact resize preserves selection without introducing a hidden search filter")
        try expect(try find(hosting, id: "project-open-folder").isEnabled
            && !nodes(hosting).contains { ["explorer-paste", "explorer-add-files", "caption-select-all", "caption-selection-count"].contains($0.identifier ?? "") },
            "Compact Explorer shows its direct folder action and leaves space for cards")
        try saveImage(hosting, to: evidence.appendingPathComponent("explorer-compact.png"))
        try expect(try find(hosting, id: "workspace-item-\(first.id.uuidString)").press(), "Compact row opens details")
        await settleNavigation()
        try expect(state.route == .detail && state.selectedCapture?.id == first.id, "Compact selection opens the complete capture")
        state.back(); await settleNavigation()
        try expect(state.route == .library && state.libraryProject == "Explorer review" && state.workspace.explorerQuery.isEmpty,
            "Back restores Explorer project and selection without stale search refinements")
        state.workspace.explorerQuery = ""

        // Keep this in collection mode: the similar Clipboard checks below use
        // a different browser and cannot validate Explorer's semantic viewport.
        window.setContentSize(NSSize(width: 1000, height: 720))
        var projectA: [Capture] = [], projectB: [Capture] = []
        for index in 0..<24 {
            let at = Date(timeIntervalSince1970: 1_790_000_000 + Double(index))
            for project in ["Explorer scroll A", "Explorer scroll B"] {
                let capture = try state.store.capture(text: "Fictional Explorer scrolling \(project) \(index)", at: at)[0]
                try state.store.setOrganization(capture, pinned: false, projectName: project)
                if project == "Explorer scroll A" { projectA.append(capture) }
                else { projectB.append(capture) }
            }
        }
        state.libraryProject = "Explorer scroll A"; state.workspace.selectedCaptureID = projectA[2].id
        state.libraryProject = "Explorer scroll B"; state.workspace.selectedCaptureID = projectB[4].id
        await settleNavigation()
        state.libraryProject = "Explorer scroll A"
        try await waitForVisibleExplorerItem(projectA[2].id, in: hosting, window: window)
        fputs("Explorer project return A: selected=\(String(describing: state.workspace.selectedCaptureID)), expected=\(projectA[2].id), savedViewport=\(String(describing: state.workspaceViewport)); \(nativeListDescription(try listScrollView(in: hosting)))\n", stderr)
        try expect(state.workspace.mode == .collection && state.workspace.selectedCaptureID == projectA[2].id
            && (try selectedCardIsVisible(projectA[2].id, in: hosting, window: window)),
            "Explorer restores its remembered deep capture into the native viewport after switching project")
        state.libraryProject = "Explorer scroll B"
        try await waitForVisibleExplorerItem(projectB[4].id, in: hosting, window: window)
        fputs("Explorer project return B: selected=\(String(describing: state.workspace.selectedCaptureID)), expected=\(projectB[4].id), savedViewport=\(String(describing: state.workspaceViewport)); \(nativeListDescription(try listScrollView(in: hosting)))\n", stderr)
        try expect(state.workspace.selectedCaptureID == projectB[4].id
            && (try selectedCardIsVisible(projectB[4].id, in: hosting, window: window)),
            "Explorer restores another project's distinct deep selection without opening details")
        guard let nativeViewport = lazyViewport(in: hosting), let list = nativeViewport.scrollView,
              let document = list.documentView else {
            throw NSError(domain: "WorkspaceWindowTests", code: 8,
                userInfo: [NSLocalizedDescriptionKey: "Explorer has no semantic native viewport/document"])
        }
        // Wait for the project's automatic centering to finish. Then place a
        // real card partly above the viewport near the end of the project,
        // where AppKit's temporary insertion estimates have very little room.
        try await Task.sleep(for: .milliseconds(700))
        let expectedIDs = Set(projectB.map { "capture:" + $0.id.uuidString })
        let logicalCaptures = nativeViewport.logicalRowIDs.filter { $0.hasPrefix("capture:") }
        try expect(nativeViewport.logicalRowIDs.count == 25 && Set(logicalCaptures) == expectedIDs,
            "Explorer reading fixture retains its section and all 24 logical captures")
        let withinRow: CGFloat = 34
        let clip = list.contentView
        let preferredID = logicalCaptures[logicalCaptures.count - 7]
        nativeViewport.reveal(rowID: preferredID)
        await settleNavigation()
        guard let preferredFrame = nativeViewport.materializedRows[preferredID] else {
            throw NSError(domain: "WorkspaceWindowTests", code: 22,
                userInfo: [NSLocalizedDescriptionKey: "The near-end reading capture did not materialize"])
        }
        var proposed = clip.bounds
        proposed.origin.y = preferredFrame.minY + withinRow
        // A direct NSClipView scroll can overshoot the document. Pick a real
        // reading row at the same crop inside the native resting scroll range.
        let reachableY = clip.constrainBoundsRect(proposed).minY
        let readingCandidates = nativeViewport.materializedRows.filter { id, frame in
            guard expectedIDs.contains(id), frame.minY > 0, frame.height > withinRow else { return false }
            var bounds = clip.bounds; bounds.origin.y = frame.minY + withinRow
            return abs(clip.constrainBoundsRect(bounds).minY - bounds.minY) <= 1
        }
        guard let reading = readingCandidates.min(by: {
            abs($0.value.minY + withinRow - reachableY) < abs($1.value.minY + withinRow - reachableY)
        }) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 22,
                userInfo: [NSLocalizedDescriptionKey: "Explorer has no reachable materialized 34-point reading crop"])
        }
        userScroll(list, to: reading.value.minY + withinRow)
        await settleNavigation()
        try expect(nativeViewport.materializedRows[reading.key].map { abs(clip.bounds.minY - $0.minY - withinRow) <= 1 } == true
            && abs(clip.bounds.minY - clip.constrainBoundsRect(clip.bounds).minY) <= 1,
            "Explorer admits the actual user reading position near the end before the incoming capture")
        let viewport = window.convertToScreen(list.contentView.convert(list.contentView.bounds, to: nil))
        // Read only existing semantic marker frames. This neither asks AX for
        // hidden cards nor assumes the SwiftUI document is an NSTableView.
        func visibleCardFrames() -> [String: CGRect] {
            var frames: [String: CGRect] = [:]
            for (id, frame) in nativeViewport.materializedRows where id.hasPrefix("capture:") && frame.width > 0 && frame.height > 0 {
                frames[id] = window.convertToScreen(document.convert(frame, to: nil))
            }
            return frames
        }
        let before = visibleCardFrames().filter { _, frame in
            viewport.contains(NSPoint(x: frame.midX, y: frame.midY))
        }
        try expect(!before.isEmpty, "Explorer insertion check starts with visible cards away from the top")
        let geometryBefore = nativeListDescription(list)
        let selectionBefore = state.workspace.selectedCaptureID
        let incoming = try state.store.capture(text: "Incoming fictional automatic Explorer capture",
            receipt: .automatic(.automaticClipboard))[0]
        try state.store.setOrganization(incoming, pinned: false, projectName: "Explorer scroll B")
        await settleNavigation()
        try expect(Set(nativeViewport.logicalRowIDs.filter { $0.hasPrefix("capture:") }) == expectedIDs.union(["capture:" + incoming.id.uuidString]),
            "The native viewport retains every former capture and the incoming logical identity")
        let after = visibleCardFrames()
        let geometryAfter = nativeListDescription(list)
        let stationary = before.allSatisfy { identifier, frame in
            guard let current = after[identifier] else { return false }
            return abs(current.minY - frame.minY) <= 1 && abs(current.minX - frame.minX) <= 1
                && abs(current.height - frame.height) <= 1 && abs(current.width - frame.width) <= 1
        }
        fputs("Explorer native List insertion: \(before.count) visible card positions preserved=\(stationary)\n", stderr)
        fputs("Explorer List before: \(geometryBefore)\nExplorer List after: \(geometryAfter)\n", stderr)
        fputs("Explorer List selection: \(String(describing: selectionBefore)) → \(String(describing: state.workspace.selectedCaptureID)); grouping=\(state.workspace.explorerGrouping.rawValue), route=\(state.route)\n", stderr)
        for (identifier, previous) in before {
            guard let current = after[identifier] else {
                fputs("Explorer card \(identifier): old=\(previous), new=MISSING\n", stderr)
                continue
            }
            fputs("Explorer card \(identifier): old=\(previous), new=\(current), delta=(x:\(current.minX - previous.minX), y:\(current.minY - previous.minY), w:\(current.width - previous.width), h:\(current.height - previous.height))\n", stderr)
        }
        if !stationary {
            try saveImage(hosting, to: evidence.appendingPathComponent("explorer-insertion-failure.png"))
            // Diagnose a delayed native height correction without making the
            // original strict settled-position assertion weaker or retrying it.
            await settleNavigation()
            let later = visibleCardFrames()
            fputs("Explorer List diagnostic later: \(nativeListDescription(list))\n", stderr)
            for (identifier, previous) in before {
                let current = later[identifier]
                fputs("Explorer card later \(identifier): old=\(previous), new=\(String(describing: current))\n", stderr)
            }
        }
        try expect(stationary && state.workspace.selectedCaptureID == projectB[4].id && state.route == .library,
            "An incoming Explorer capture preserves the cards being read and the remembered selection")
        // Sample again after the viewport guard's 600ms lifetime, not only
        // while it is correcting native estimated-height insertion frames.
        try await Task.sleep(for: .milliseconds(500))
        let settled = visibleCardFrames()
        let stationaryAfterExpiry = before.allSatisfy { identifier, frame in
            guard let current = settled[identifier] else { return false }
            return abs(current.minY - frame.minY) <= 1 && abs(current.minX - frame.minX) <= 1
                && abs(current.height - frame.height) <= 1 && abs(current.width - frame.width) <= 1
        }
        fputs("Explorer List after anchor expiry: positions preserved=\(stationaryAfterExpiry); \(nativeListDescription(list))\n", stderr)
        for (identifier, previous) in before {
            let current = settled[identifier]
            fputs("Explorer card after anchor expiry \(identifier): old=\(previous), new=\(String(describing: current))\n", stderr)
        }
        try expect(stationaryAfterExpiry && state.workspace.selectedCaptureID == projectB[4].id && state.route == .library,
            "Explorer visible cards remain within one point after the bounded viewport guard has expired")
        try await checkExplorerScrollerTransition(state: state, hosting: hosting, window: window, evidence: evidence)
    }

    /// A local legacy/overlay switch reproduces the observed gutter transition
    /// without changing system preferences. Identity plus within-viewport offset
    /// is the oracle; raw scroll offsets alone cannot prove reading continuity.
    @MainActor private static func checkExplorerScrollerTransition(state: AppState, hosting: NSView,
                                                                    window: NSWindow, evidence: URL) async throws {
        guard let nativeViewport = lazyViewport(in: hosting), let list = nativeViewport.scrollView else {
            throw NSError(domain: "WorkspaceWindowTests", code: 20,
                userInfo: [NSLocalizedDescriptionKey: "Scroller fixture needs its actual Explorer viewport"])
        }
        let savedFrame = window.frame, savedStyle = list.scrollerStyle
        let savedAutoHide = list.autohidesScrollers, savedVertical = list.hasVerticalScroller
        let project = state.libraryProject, selection = state.workspace.selectedCaptureID
        defer {
            list.scrollerStyle = savedStyle; list.autohidesScrollers = savedAutoHide
            list.hasVerticalScroller = savedVertical; window.setFrame(savedFrame, display: true)
        }
        func visibleAnchor() throws -> (id: String, offset: CGFloat) {
            let clip = list.contentView.bounds
            guard let first = nativeViewport.materializedRows.filter({ id, frame in
                id.hasPrefix("capture:") && frame.height > 0 && clip.contains(NSPoint(x: frame.midX, y: frame.midY))
            }).min(by: { $0.value.minY < $1.value.minY }) else {
                throw NSError(domain: "WorkspaceWindowTests", code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "Scroller fixture needs an actually visible capture identity"])
            }
            return (first.key, clip.minY - first.value.minY)
        }
        func sameAnchor(_ lhs: (id: String, offset: CGFloat), _ rhs: (id: String, offset: CGFloat)) -> Bool {
            lhs.id == rhs.id && abs(lhs.offset - rhs.offset) <= 1
        }
        var receipts: [[String: Any]] = []
        var failures: [String] = []
        // Exercise release controls first, so a red gutter regression does not
        // prevent evidence that intentional resize/scroll still wins.
        for mode in ["outer-window-resize", "user-scroll", "gutter-only"] {
            window.setContentSize(NSSize(width: 1000, height: 720))
            list.hasVerticalScroller = true; list.autohidesScrollers = false; list.scrollerStyle = .overlay
            list.tile(); await settleNavigation()
            let overlayClip = list.contentView.bounds.size, scrollBounds = list.bounds.size
            let gutterWidth = NSScroller.scrollerWidth(for: list.verticalScroller?.controlSize ?? .regular,
                                                       scrollerStyle: .legacy)
            list.scrollerStyle = .legacy; list.tile(); await settleNavigation()
            try expect(lazyViewport(in: hosting) === nativeViewport && nativeViewport.scrollView === list
                       && list.documentView != nil,
                "Scroller regression uses the same attached production Explorer viewport")
            try expect(gutterWidth > 0 && list.bounds.size == scrollBounds
                && abs(overlayClip.height - list.contentView.bounds.height) <= 0.5
                && abs(overlayClip.width - list.contentView.bounds.width - gutterWidth) <= 0.5,
                "UNVERIFIED scroller fixture admission: legacy style must reserve the actual native gutter inside unchanged scroll bounds")
            userScroll(list, to: 500)
            await settleNavigation()
            let before = try visibleAnchor(), outer = window.frame, clip = list.contentView.bounds.size
            let rowsBeforeInsertion = nativeViewport.logicalRowIDs.count
            var requestedScrollY: CGFloat?
            var appliedScrollY: CGFloat?
            let mutationStarted = ProcessInfo.processInfo.systemUptime
            _ = try state.store.capture(text: "Fictional Explorer \(mode) arrival",
                receipt: .automatic(.automaticClipboard), projectName: project)
            var desired = before
            var observedGutterClip: NSSize?
            var roundTripGutterClip: NSSize?
            var roundTripElapsed: Double?
            if mode == "gutter-only" {
                // Let the incoming SwiftUI update mount before changing only
                // this scroll view's style; it may otherwise reset the style
                // during the same pending native layout transaction.
                await Task.yield(); try await Task.sleep(for: .milliseconds(20))
                func geometry(_ stage: String) -> [String: Any] {
                    ["stage": stage, "outer": NSStringFromRect(window.frame),
                     "scrollBounds": NSStringFromSize(list.bounds.size),
                     "clip": NSStringFromSize(list.contentView.bounds.size),
                     "style": list.scrollerStyle.rawValue, "autohides": list.autohidesScrollers,
                     "vertical": list.hasVerticalScroller, "horizontal": list.hasHorizontalScroller,
                     "secondsAfterMutation": ProcessInfo.processInfo.systemUptime - mutationStarted]
                }
                var admission = [geometry("before-style-change")]
                list.scrollerStyle = .overlay; list.tile()
                admission.append(geometry("after-native-tile"))
                hosting.layoutSubtreeIfNeeded()
                admission.append(geometry("after-hosting-layout"))
                observedGutterClip = list.contentView.bounds.size
                let diagnostic: [String: Any] = ["geometry": admission,
                    "expectedOuter": NSStringFromRect(outer), "expectedScrollBounds": NSStringFromSize(scrollBounds),
                    "expectedOverlayClip": NSStringFromSize(overlayClip), "legacyClip": NSStringFromSize(clip)]
                fputs("EXPLORER_GUTTER_ADMISSION \(diagnostic)\n", stderr)
                try JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys])
                    .write(to: evidence.appendingPathComponent("explorer-gutter-admission.json"))
                try expect(window.frame == outer && list.bounds.size == scrollBounds
                    && abs(list.contentView.bounds.width - overlayClip.width) <= 0.5
                    && list.contentView.bounds.width > clip.width
                    && abs(list.contentView.bounds.height - clip.height) <= 0.5,
                    "UNVERIFIED scroller fixture admission: only the real native gutter disappears with unchanged outer geometry")
            } else {
                if mode == "outer-window-resize" {
                    window.setContentSize(NSSize(width: 1000, height: 800))
                }
                // Wait only for the inserted native row and real resize, leaving
                // the original protection lifetime available for deliberate input.
                repeat {
                    await Task.yield()
                    try await Task.sleep(for: .milliseconds(10))
                    hosting.layoutSubtreeIfNeeded()
                    if nativeViewport.logicalRowIDs.count == rowsBeforeInsertion + 1,
                       mode != "outer-window-resize" || list.contentView.bounds.height > clip.height { break }
                } while ProcessInfo.processInfo.systemUptime - mutationStarted < 0.4
                try expect(nativeViewport.logicalRowIDs.count == rowsBeforeInsertion + 1,
                    "UNVERIFIED release fixture admission: the native viewport publishes its inserted logical row before deliberate input")
                if mode == "outer-window-resize" {
                    try expect(window.frame.height > outer.height && list.contentView.bounds.height > clip.height,
                        "The resize control changes actual outer and clip geometry rather than only scroller style")
                } else {
                    try expect(window.frame == outer && list.contentView.bounds.size == clip,
                        "The user-scroll control has no accompanying viewport resize")
                    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
                }
                // This local native clip action is an observer/cancellation
                // regression, not a physical trackpad latency claim. Resize
                // deliberately gets no scroll-start signal, isolating its release.
                let requestedY = list.contentView.bounds.minY + 260
                list.contentView.scroll(to: NSPoint(x: 0, y: requestedY))
                list.reflectScrolledClipView(list.contentView)
                if mode == "user-scroll" {
                    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: list)
                }
                requestedScrollY = requestedY
                appliedScrollY = list.contentView.bounds.minY
                try expect(abs(list.contentView.bounds.minY - requestedY) <= 1,
                    "The native clip applies the deliberate 260-point movement before insertion protection expires")
                desired = try visibleAnchor()
            }
            let actionElapsed = ProcessInfo.processInfo.systemUptime - mutationStarted
            try expect(actionElapsed < 0.6,
                "UNVERIFIED scroller fixture admission: the geometry/user action must occur before insertion protection expires")
            if mode == "gutter-only" {
                // Let queued native insertion/width restoration run, then
                // flush its current layout before inspecting the first sample.
                // The generic navigation wait also pumps 200ms synchronously;
                // keep enough of the original 600ms ownership for the return.
                await Task.yield(); try await Task.sleep(for: .milliseconds(80))
                hosting.layoutSubtreeIfNeeded()
            } else { await settleNavigation() }
            let first = try visibleAnchor()
            if mode == "gutter-only" {
                let expandedClip = list.contentView.bounds.size
                let beforeReturnElapsed = ProcessInfo.processInfo.systemUptime - mutationStarted
                try expect(window.frame == outer && list.bounds.size == scrollBounds
                    && abs(expandedClip.width - overlayClip.width) <= 0.5
                    && abs(expandedClip.height - clip.height) <= 0.5,
                    "UNVERIFIED round-trip fixture admission: first settled sample still has the real expanded gutter width")
                list.scrollerStyle = .legacy; list.tile(); hosting.layoutSubtreeIfNeeded()
                roundTripGutterClip = list.contentView.bounds.size
                let afterReturnElapsed = ProcessInfo.processInfo.systemUptime - mutationStarted
                roundTripElapsed = afterReturnElapsed
                let roundTrip: [String: Any] = ["outerBefore": NSStringFromRect(outer),
                    "outerAfter": NSStringFromRect(window.frame), "scrollBounds": NSStringFromSize(list.bounds.size),
                    "legacyClip": NSStringFromSize(clip), "expandedClip": NSStringFromSize(expandedClip),
                    "returnedClip": NSStringFromSize(list.contentView.bounds.size),
                    "beforeReturnSeconds": beforeReturnElapsed, "afterReturnSeconds": afterReturnElapsed,
                    "firstID": first.id, "firstOffset": first.offset, "style": list.scrollerStyle.rawValue]
                fputs("EXPLORER_GUTTER_ROUNDTRIP \(roundTrip)\n", stderr)
                try JSONSerialization.data(withJSONObject: roundTrip, options: [.prettyPrinted, .sortedKeys])
                    .write(to: evidence.appendingPathComponent("explorer-gutter-roundtrip.json"))
                try expect(afterReturnElapsed < 0.6 && window.frame == outer && list.bounds.size == scrollBounds
                    && abs(list.contentView.bounds.width - clip.width) <= 0.5
                    && abs(expandedClip.width - list.contentView.bounds.width - gutterWidth) <= 0.5
                    && abs(list.contentView.bounds.height - clip.height) <= 0.5,
                    "UNVERIFIED round-trip fixture admission: the actual native gutter returns before 600ms with unchanged outer geometry")
            }
            if mode == "user-scroll" {
                NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
            }
            // Cross the original and rearmed 600ms protection lifetimes. A
            // matching first sample alone could hide a later native reflow.
            try await Task.sleep(for: .milliseconds(700)); await settleNavigation()
            let final = try visibleAnchor()
            // Native insertion changes estimated row heights after the explicit
            // scroll. The immediate virtual AX identity can still be recycled.
            // Verify delivered input above, then require the new settled reading
            // item to survive expiry without replaying the old anchor.
            let keepsReadingPosition = mode == "gutter-only"
                ? sameAnchor(before, first) && sameAnchor(before, final)
                : first.id != before.id && sameAnchor(first, final)
            let keepsContext = state.libraryProject == project && state.workspace.selectedCaptureID == selection
                && state.route == .library
            // Both directions were explicitly admitted on the same attached
            // native viewport. Require the restored legacy width after expiry,
            // not merely either of the two widths seen during the transition.
            let returnedGutterWidth = abs(list.contentView.bounds.width - clip.width) <= 0.5
            let geometryValid = mode == "outer-window-resize"
                ? window.frame.height > outer.height && list.contentView.bounds.height > clip.height
                : window.frame == outer && list.bounds.size == scrollBounds
                    && abs(list.contentView.bounds.height - clip.height) <= 0.5
                    && (mode == "gutter-only" ? observedGutterClip != nil && roundTripGutterClip != nil && returnedGutterWidth
                        : abs(list.contentView.bounds.width - clip.width) <= 0.5)
            let outcome = keepsReadingPosition && keepsContext && geometryValid
            let receipt: [String: Any] = ["case": mode, "passed": outcome,
                "beforeID": before.id, "beforeOffset": before.offset,
                "expectedID": mode == "gutter-only" ? before.id : first.id,
                "expectedOffset": mode == "gutter-only" ? before.offset : first.offset,
                "immediateAXID": desired.id, "immediateAXOffset": desired.offset,
                "requestedScrollY": requestedScrollY ?? -1, "appliedScrollY": appliedScrollY ?? -1,
                "firstID": first.id, "firstOffset": first.offset,
                "finalID": final.id, "finalOffset": final.offset,
                "outerBefore": NSStringFromRect(outer), "outerAfter": NSStringFromRect(window.frame),
                "clipBefore": NSStringFromSize(clip), "clipAfter": NSStringFromSize(list.contentView.bounds.size),
                "admittedGutterClip": observedGutterClip.map(NSStringFromSize) ?? "not applicable",
                "roundTripGutterClip": roundTripGutterClip.map(NSStringFromSize) ?? "not applicable",
                "roundTripBeforeExpirySeconds": roundTripElapsed ?? -1,
                "finalScrollerStyle": list.scrollerStyle.rawValue,
                "scrollBounds": NSStringFromSize(scrollBounds), "nativeLegacyGutterWidth": gutterWidth,
                "contextPreserved": keepsContext, "geometryValid": geometryValid,
                "actionBeforeExpirySeconds": actionElapsed]
            receipts.append(receipt)
            fputs("EXPLORER_SCROLLER_REGRESSION \(receipt)\n", stderr)
            try JSONSerialization.data(withJSONObject: ["cases": receipts,
                "scope": "Real Explorer with fictional data; only local scroller style, native resize and own-scroll notifications. No global preferences or physical-input claim."],
                options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("explorer-scroller-regression.json"))
            if !outcome {
                failures.append(mode)
                try saveImage(hosting, to: evidence.appendingPathComponent("explorer-scroller-\(mode)-failure.png"))
            }
        }
        try expect(failures.isEmpty,
            "Explorer preserves capture identity/offset across a gutter-only change and releases stale insertion anchoring for resize/user scroll; failed: \(failures.joined(separator: ", "))")
    }

    @MainActor private static func checkDetailResizing(state: AppState, hosting: NSView,
                                                       window: NSWindow, evidence: URL) async throws {
        let compactSize = NSSize(width: 380, height: 680)
        let expandedSize = NSSize(width: 1200, height: 900)
        let shortSize = NSSize(width: 1200, height: 430)
        let compact = DetailLayout(viewport: compactSize)
        let expanded = DetailLayout(viewport: expandedSize)
        let short = DetailLayout(viewport: shortSize)
        try expect(expanded.contentWidth > 860 && expanded.contentWidth > compact.contentWidth * 2,
            "Expanded capture detail uses the available width beyond the former 860-point ceiling")
        try expect(expanded.previewHeight > compact.previewHeight + 100 && short.previewHeight < expanded.previewHeight,
            "Preview sizing grows for a larger viewport and adapts to a short window")
        try expect(expanded.commentHeight > compact.commentHeight && expanded.titleSize > compact.titleSize,
            "The note editor and title grow with expanded detail")
        try expect(!compact.usesTaskColumns && expanded.usesTaskColumns && short.usesTaskColumns,
            "Task regions share wide layouts while compact details retain one column")
        try expect(expanded.attachmentMinimumWidth > compact.attachmentMinimumWidth
            && expanded.attachmentHeight > compact.attachmentHeight,
            "Expanded task attachments receive larger tiles and previews")

        // Use the production image preview in the same hosting tree throughout
        // the resize. Recreating BoardView here would conceal lost view state.
        let image = NSImage(size: NSSize(width: 1000, height: 640), flipped: false) { bounds in
            NSColor.systemPurple.setFill(); bounds.fill()
            NSColor.white.setFill(); bounds.insetBy(dx: 90, dy: 90).fill()
            NSColor.systemBlue.setFill()
            NSRect(x: 170, y: 240, width: 660, height: 160).fill()
            return true
        }
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 8,
                userInfo: [NSLocalizedDescriptionKey: "Could not create the isolated detail image fixture"])
        }
        let capture = try await state.store.importData(png, filename: "Fictional resize reference.png")
        window.setContentSize(compactSize)
        state.openCapture(capture.id)
        await settleNavigation()
        var compactPreview = NSRect.zero
        var expandedPreview = NSRect.zero
        let retainedZoom = state.captureZoomState(for: capture)
        var retainedImage: NSObject?
        for size in [compactSize, expandedSize, shortSize, compactSize] {
            window.setContentSize(size)
            await settleNavigation()
            // Detail mounts the shared native canvas directly. The former
            // detail-preview identifier belongs to the separate legacy tile.
            let imageNode = try find(hosting, id: "capture-extended-image")
            let preview = imageNode.frame
            let canvas = try find(hosting, id: "capture-extended-canvas").frame
            if let retainedImage {
                try expect(imageNode.object === retainedImage,
                    "Resizing retains the same native image reader across inspector column changes")
            } else { retainedImage = imageNode.object }
            try expect(imageNode.object is CaptureImageViewportView
                && state.captureZoomState(for: capture) === retainedZoom && retainedZoom.mode == .fit,
                "The real image surface retains its reading-state owner and Fit mode")
            let visible = window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
            let save = try find(hosting, id: "detail-save").frame
            try expect(preview.width > 0 && preview.height > 0
                && canvas.insetBy(dx: -1, dy: -1).contains(preview),
                "Image preview has real native geometry inside its canvas at \(Int(size.width))×\(Int(size.height))")
            try expect(save.width > 0 && save.height > 0 && visible.insetBy(dx: -1, dy: -1).contains(save),
                "Save remains in the viewport at \(Int(size.width))×\(Int(size.height))")
            if size == compactSize {
                if compactPreview == .zero { compactPreview = preview }
                else {
                    try expect(abs(preview.width - compactPreview.width) < 2 && abs(preview.height - compactPreview.height) < 2,
                        "Returning from an expanded window restores compact preview geometry")
                }
            } else if size == expandedSize {
                expandedPreview = preview
                try expect(preview.width > compactPreview.width + 300 && preview.height > compactPreview.height + 80,
                    "The rendered image preview actually enlarges with its window")
                let content = try find(hosting, id: "detail-content").frame
                try expect(content.width > 860 && content.width <= hosting.bounds.width + 2,
                    "Rendered detail content grows beyond its old width cap without overflowing")
            } else {
                try expect(preview.height < expandedPreview.height,
                    "The rendered preview gives vertical space back in a wide, short window")
            }
            try saveImage(hosting, to: evidence.appendingPathComponent("detail-image-\(Int(size.width))x\(Int(size.height))-light.png"))
        }

        var planning = TaskPlanning()
        planning.checklist = [TaskChecklistItem(text: "A saved next step")]
        let savedReminder = Date().addingTimeInterval(7200)
        let task = try state.store.createTask(text: "Fictional responsive task", reminderAt: savedReminder, planning: planning)
        try state.store.update(task, comment: "Saved task context", reminderAt: savedReminder,
                               reminderTimeZoneID: TimeZone.current.identifier)
        let savedCommentID = task.commentThread[0].id
        _ = try state.store.capture(text: "A related fictional reference", parentTask: task)
        state.openCapture(task.id, focus: "task")
        await settleNavigation()
        guard let draft = state.selectedDraft else { throw NSError(domain: "WorkspaceWindowTests", code: 9) }
        try expect(try find(hosting, id: "capture-comment-composer").frame.height > 0,
            "Task Comments provides its input before the user begins an unfinished reply")
        draft.comment = "Unsaved note survives every resize"
        draft.commentComposer = "An unposted reply survives every resize"
        draft.reminderDate = savedReminder.addingTimeInterval(3600)
        let pendingStep = "A next step that has not been added yet"
        let input = try findLabeled(hosting, label: "Add a next step")
        if let field = input.object as? NSTextField { _ = field.scrollToVisible(field.bounds); await settleNavigation() }
        try expect(input.setText(pendingStep), "Task detail accepts an unfinished checklist entry before resizing")
        await settleNavigation()
        let focusedEditor = window.firstResponder as? NSTextView
        for size in [expandedSize, shortSize, compactSize] {
            window.setContentSize(size)
            await settleNavigation()
            let currentInput = try findLabeled(hosting, label: "Add a next step")
            if let field = currentInput.object as? NSTextField { _ = field.scrollToVisible(field.bounds); await settleNavigation() }
            let currentText = (currentInput.object as? NSTextField)?.stringValue
                ?? (currentInput.value("accessibilityValue") as? String)
            try expect(currentText == pendingStep,
                "An unfinished checklist entry survives the layout change to \(Int(size.width))×\(Int(size.height))")
            try expect(state.selectedDraft === draft && draft.comment == "Unsaved note survives every resize"
                && draft.commentComposer == "An unposted reply survives every resize"
                && draft.reminderDate == savedReminder.addingTimeInterval(3600) && draft.hasChanges,
                "Resizing preserves the same unsaved comment, composer and reminder draft")
            let detailNodes = nodes(hosting, includeSubviews: false)
            try expect(state.detailFocus == "task" && detailNodes.contains { $0.identifier == "detail-pane-task" }
                && detailNodes.contains { $0.identifier == "task-checklist-new" }
                && detailNodes.contains { $0.identifier == "detail-section-reminder" }
                && detailNodes.contains { $0.identifier == "detail-pane-comments" }
                && detailNodes.contains { $0.identifier == "capture-comment-composer" }
                && !detailNodes.contains { $0.identifier == "reminder-editor" },
                "Resizing retains open Plan, the pending comment composer and inline Comments while Reminder remains collapsed")
            let visible = window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
            let save = try find(hosting, id: "detail-save")
            try expect(save.isEnabled && visible.insetBy(dx: -1, dy: -1).contains(save.frame),
                "Unsaved task changes retain a visible enabled Save action in every window shape")
            if let focusedEditor, focusedEditor.isFieldEditor, window.isKeyWindow {
                try expect(window.firstResponder === focusedEditor,
                    "Task layout changes preserve the active checklist field editor")
            }
            try saveImage(hosting, to: evidence.appendingPathComponent("detail-task-editing-\(Int(size.width))x\(Int(size.height))-light.png"))
        }
        // The comment composer and independent disclosures retain their drafts.
        // Exercise actual actions after native resize/focus checks; navigating
        // between editors must never implicitly save or hide saved comments.
        try expect(try find(hosting, id: "detail-section-reminder").press(),
            "The retained Reminder section opens its actual scheduling panel")
        await settleNavigation()
        for size in [expandedSize, compactSize] {
            window.setContentSize(size)
            await settleNavigation()
            let detailNodes = nodes(hosting, includeSubviews: false)
            let reminderRow = try find(hosting, id: "detail-section-reminder")
            let planRow = try find(hosting, id: "detail-section-task")
            try expect(reminderRow.valueText.hasPrefix("Expanded.") && planRow.valueText.hasPrefix("Expanded.")
                && detailNodes.contains { $0.identifier == "detail-pane-comments" }
                && detailNodes.contains { $0.identifier == "capture-comment-composer" },
                "Reminder and Plan remain independently expanded alongside the pending comment after resize")
            _ = try await scrollControlIntoView(hosting, id: "reminder-mode-date", window: window)
            _ = try await scrollControlIntoView(hosting, id: "task-checklist-new", window: window)
            try expect(state.selectedDraft === draft && draft.comment == "Unsaved note survives every resize"
                && draft.commentComposer == "An unposted reply survives every resize"
                && draft.reminderDate == savedReminder.addingTimeInterval(3600) && draft.hasChanges,
                "Opening sections and resizing retain all unpublished changes in the original draft")
        }
        _ = try await scrollControlIntoView(hosting, id: "capture-comment-composer", window: window)
        guard let commentEditor = nodes(hosting, includeSubviews: true).compactMap({ $0.object as? NSTextView })
            .first(where: { $0.isEditable && $0.string == "An unposted reply survives every resize" }) else {
            throw NSError(domain: "WorkspaceWindowTests", code: 10,
                userInfo: [NSLocalizedDescriptionKey: "The persistent comment input must retain its native editor"])
        }
        try expect(window.makeFirstResponder(commentEditor),
            "The pending comment stays directly editable after every resize")
        let commentSelection = NSRange(location: 3, length: 8)
        commentEditor.setSelectedRange(commentSelection)
        _ = window.makeFirstResponder(nil)
        await settleNavigation()
        let commentsWithComposer = nodes(hosting, includeSubviews: false)
        try expect(commentsWithComposer.contains { $0.identifier == "detail-pane-comments" }
            && commentsWithComposer.contains { $0.identifier == "capture-comment-card-" + savedCommentID.uuidString }
            && commentsWithComposer.contains { $0.identifier == "capture-comment-composer" }
            && !commentsWithComposer.contains { ["detail-section-comments", "capture-close-comment-composer"].contains($0.identifier ?? "") }
            && window.firstResponder !== commentEditor,
            "Leaving the persistent input keeps the saved legacy comment and unfinished reply available without a duplicate disclosure")
        for section in ["reminder", "task"] {
            try expect(try find(hosting, id: "detail-section-" + section).valueText.hasPrefix("Expanded."),
                "Leaving the comment input keeps the independent \(section) disclosure expanded")
        }
        for control in ["capture-comment-composer", "reminder-mode-date", "task-checklist-new"] {
            _ = try await scrollControlIntoView(hosting, id: control, window: window)
        }
        try expect(draft.commentComposer == "An unposted reply survives every resize"
            && commentEditor.string == draft.commentComposer && commentEditor.selectedRange() == commentSelection,
            "Comments retains its native input, unposted reply and selection while all three editors remain reachable by ordinary scrolling")
        window.setContentSize(expandedSize); await settleNavigation()
        try expect(try find(hosting, id: "detail-section-task").press(),
            "The real Plan disclosure collapses its checklist")
        await settleNavigation()
        try expect(!nodes(hosting, includeSubviews: false).contains { $0.identifier == "task-checklist-new" },
            "Collapsed Plan does not expose a hidden checklist editor")
        try expect(try find(hosting, id: "detail-section-task").press(),
            "The Plan disclosure reopens its retained checklist")
        await settleNavigation()
        window.setContentSize(compactSize); await settleNavigation()
        let retainedInput = try findLabeled(hosting, label: "Add a next step")
        if let field = retainedInput.object as? NSTextField { _ = field.scrollToVisible(field.bounds); await settleNavigation() }
        let retainedInputText = (retainedInput.object as? NSTextField)?.stringValue
            ?? (retainedInput.value("accessibilityValue") as? String)
        try expect(retainedInputText == pendingStep,
            "Collapsing and reopening Plan preserves the unfinished task checklist input")
        try expect(task.comment == "Saved task context" && task.reminderAt == savedReminder
            && task.taskPlanning?.checklist.count == 1 && draft.planning.checklist.count == 1,
            "Window resizing and independent disclosures neither commit draft edits nor add unfinished checklist input")
    }

    @MainActor private static func checkOrbitProjectNavigation(state: AppState, hosting: NSView,
                                                              visibleCaptureID: UUID) async throws {
        try expect(try find(hosting, id: "orbit-project-board").frame.width > 0,
            "Orbit opens a named project on its grouped project board")
        let cardID = "project-card-capture:" + visibleCaptureID.uuidString
        try expect(try find(hosting, id: cardID).frame.width > 0,
            "The Orbit board contains the project's real saved task card")
        let toggleID = "orbit-project-toggle-project:Client A"
        try expect(try find(hosting, id: toggleID).press(), "The real Orbit project disclosure collapses its group")
        await settleNavigation()
        try expect(try find(hosting, id: toggleID).valueText == "Collapsed"
                   && !nodes(hosting).contains { $0.identifier == cardID },
            "Collapsing the Orbit group hides its cards without changing the project")
        try expect(state.libraryProject == "Client A" && state.route == .library,
            "Orbit disclosure preserves the active project and workspace route")
        try expect(try find(hosting, id: toggleID).press(), "The real Orbit disclosure expands the group again")
        await settleNavigation()
        try expect(try find(hosting, id: toggleID).valueText == "Expanded"
                   && find(hosting, id: cardID).frame.width > 0,
            "Expanding the Orbit group restores the same saved card")
        let contents = try findLabeled(hosting, label: "Show contents of Client A")
        try expect(contents.isEnabled && contents.supportsAccessiblePress
                   && contents.interactionFrame.width >= 32 && contents.interactionFrame.height >= 32,
            "Orbit exposes a reachable native project-contents action")
        try expect(contents.press(), "The actual Orbit folder action opens the named project's full contents")
        await settleNavigation()
        try expect(state.route == .library && state.libraryProject == "Client A"
                   && state.workspace.mode == .collection && !state.workspace.showsOrbitProjectBoard,
            "Orbit contents navigation retains the chosen project and enters its collection")
        try expect(try find(hosting, id: "project-workspace").frame.width > 0,
            "Orbit's real contents action reaches the unified project workspace")
        try checkProjectOpenTarget(in: hosting, viewport: try find(hosting, id: "project-items").frame,
            message: "Orbit project contents retains a reachable 32-point native card-opening target")
    }

    @MainActor private static func run() async throws {
        let fullAXTitle = "Fictional project — שלום / 日本語"
        try expect(WorkspaceAXNode.plainText(fullAXTitle) == fullAXTitle
            && WorkspaceAXNode.plainText(NSAttributedString(string: fullAXTitle)) == fullAXTitle
            && WorkspaceAXNode.plainText(NSNull()) == nil,
            "AX label extraction preserves complete plain and attributed titles without inventing non-text labels")
        let application = NSApplication.shared
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-WorkspaceWindow-\(UUID())")
        let suite = "DaBinWorkspaceWindow.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let capture = try store.capture(text: "Client A: please send the revised proposal with the updated timeline.\nשלום / 日本語 — keep the original feedback.")[0]
        try store.setOrganization(capture, pinned: false, projectName: "Client A")
        let old = try store.capture(text: "Thanks for your feedback. I will send the next revision tomorrow.", at: Date().addingTimeInterval(-3600))[0]
        try store.setOrganization(old, pinned: true, projectName: "Client A")
        let second = try store.capture(text: "Client B brief: keep this project separate.")[0]
        try store.setOrganization(second, pinned: false, projectName: "Client B")
        let task = try store.createTask(text: "Review the client proposal")
        try store.setOrganization(task, pinned: false, projectName: "Client A")
        let previews = PreviewService(store: store, defaults: defaults)
        defer { previews.shutdown() }
        var copiedPayloads: [CaptureClipboardPayload] = []
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: WorkspaceWindowReminderClient()),
            captureClipboard: CaptureClipboardService(writer: { copiedPayloads.append($0); return true }))
        state.libraryProject = "Client A"; state.openLibrary()
        try state.workspace.setSnippetName("Friendly follow-up", for: old.id)
        try state.workspace.setOnShelf([capture.id, old.id], included: true)
        try state.workspace.setScratchpad(text: "Client A resume note\nNext: revise the proposal and confirm the deadline.", project: "Client A")
        try state.workspace.setScratchpad(text: "Client B resume note", project: "Client B")
        let theme = ThemeSettings(defaults: defaults)
        // The broad mode-tab/native-menu matrix below is Classic unless the
        // runner explicitly requests its existing Bubble persona. Orbit has a
        // grouped landing board, so exercise its real contents transition first.
        let matrixStyle: WorkspaceStyle = theme.workspaceStyle == .bubble ? .bubble : .classic
        theme.setWorkspaceStyle(.orbit)
        theme.setDarkMode(false)
        let hosting = NSHostingView(rootView: BoardView(state: state, theme: theme))
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 380, height: 650),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // Only observe this fixture's own window. A physical key arriving while
        // the permanent Search field owns focus can legitimately leave Projects;
        // distinguish that from a menu or resize unexpectedly changing routes.
        // Record key codes and lengths, never the text a person may have typed.
        let inputMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.windowNumber == window.windowNumber {
                    let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
                    fputs("Workspace owned-window key: code=\(event.keyCode) characterCount=\(event.characters?.count ?? 0) modifiers=\(event.modifierFlags.rawValue) route=\(state.route) mode=\(state.workspace.mode) queryLength=\(state.query.count) firstResponder=\(responder)\n", stderr)
                }
            }
            return event
        }
        defer { if let inputMonitor { NSEvent.removeMonitor(inputMonitor) } }
        settle()
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "Native own-window accessibility tree is available")
        settle()
        try await checkOrbitProjectNavigation(state: state, hosting: hosting, visibleCaptureID: task.id)
        state.workspace.showsOrbitProjectBoard = true
        theme.setWorkspaceStyle(matrixStyle)
        await settleNavigation()
        try expect(theme.workspaceStyle == matrixStyle, "The legacy workspace matrix uses its explicit supported style")
        try expect(try find(hosting, id: "project-workspace").frame.width > 0,
            "A named project opens the new unified workspace")
        let initialProjectViewport = try find(hosting, id: "project-items").frame
        try checkProjectOpenTarget(in: hosting, viewport: initialProjectViewport,
            message: "The named-project workspace exposes a reachable 32-point native content-opening target")
        // Project view intentionally removes redundant mode tabs. Enter an
        // auxiliary view, then retain real accessible tab coverage there.
        state.workspace.mode = .clipboard; settle()
        for mode in [WorkspaceMode.clipboard, .shelf, .scratchpad, .collection] {
            let previousMode = state.workspace.mode
            let historyIndex = state.navigationHistory.index
            let button = try find(hosting, id: "workspace-mode-\(mode.rawValue)")
            try expect(button.frame.width >= 28 && button.frame.height >= 28, "Workspace mode \(mode.title) has a usable hit target")
            try expect(button.press(), "Workspace mode \(mode.title) supports accessible activation")
            settle()
            try expect(state.workspace.mode == mode && state.libraryProject == "Client A", "Mode change keeps the selected project")
            try expect(state.navigationHistory.index == historyIndex + (previousMode == mode ? 0 : 1),
                "The real \(mode.title) tab records exactly one deliberate destination, while reselecting the current tab records none")
        }
        let collectionHistoryIndex = state.navigationHistory.index
        try expect(try find(hosting, id: "board-back").press(), "Back activates after the real workspace mode tabs")
        await settleNavigation()
        try expect(state.route == .library && state.workspace.mode == .scratchpad && state.libraryProject == "Client A"
            && state.navigationHistory.index == collectionHistoryIndex - 1
            && state.workspace.scratchpad(project: "Client A").contains("Client A resume note"),
            "Real tab Back restores the preceding Scratchpad, project and existing note without skipping to Inbox")
        try expect(try find(hosting, id: "board-forward").press(), "Forward activates after restoring the preceding workspace mode")
        await settleNavigation()
        try expect(state.route == .library && state.workspace.mode == .collection && state.libraryProject == "Client A"
            && state.navigationHistory.index == collectionHistoryIndex,
            "Real tab Forward restores the visited project collection without making another history entry")
        try expect(try find(hosting, id: "project-workspace").frame.width > 0,
            "Explorer mode returns a named project to the unified preview workspace")
        state.workspace.mode = .scratchpad; settle()
        try expect(try find(hosting, id: "workspace-scratchpad").frame.height >= 100, "Scratchpad remains writable in the compact window")
        let clipboard = try find(hosting, id: "workspace-mode-clipboard")
        try expect(clipboard.press(), "Clipboard mode opens")
        settle()
        let snippets = try find(hosting, id: "workspace-snippets-toggle")
        try expect(snippets.press(), "Snippets filter is an accessible action")
        settle()
        try expect(state.workspace.snippetsOnly, "Snippets filter displays named content")
        let open = try find(hosting, id: "workspace-item-\(old.id.uuidString)")
        try expect(open.press(), "A clipboard item opens using the native accessible action")
        settle()
        try expect(state.route == .detail && state.selectedCapture?.id == old.id && state.workspace.selectedCaptureID == old.id,
            "Opening retains the selected clipboard identity")
        state.back(); settle()
        _ = try store.capture(text: "New automatic copy during lookup", receipt: .automatic(.automaticClipboard))
        settle()
        try expect(state.route == .library && state.libraryProject == "Client A" && state.workspace.mode == .clipboard
            && state.workspace.selectedCaptureID == old.id && state.workspace.snippetsOnly,
            "Returning after a new capture restores the exact project, mode, filter and selection")
        try expect(state.copyCapturesToClipboard([old]) && copiedPayloads.last?.items == [.text(old.originalText!)],
            "Reusable content copies its original text without changing the current task context")
        window.selectNextKeyView(nil); settle()
        try expect(window.firstResponder != nil, "Workspace controls participate in the native keyboard focus chain")
        state.workspace.snippetsOnly = false
        let evidence = ProcessInfo.processInfo.environment["DABIN_WORKSPACE_WINDOW_QA_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("build/qa/workspace-window-evidence")
        try files.createDirectory(at: evidence, withIntermediateDirectories: true)
        for size in [NSSize(width: 380, height: 430), NSSize(width: 620, height: 680), NSSize(width: 1280, height: 850)] {
            window.setContentSize(size); settle()
            for mode in WorkspaceMode.allCases {
                state.workspace.mode = mode; settle()
                try expect(state.route == .library && state.query.isEmpty,
                    "Resizing and changing workspace mode retain Projects without entering Search: size=\(size), mode=\(mode), route=\(state.route), queryLength=\(state.query.count), firstResponder=\(String(describing: window.firstResponder.map { String(describing: type(of: $0)) }))")
                let visibleContent = window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
                if mode == .collection {
                    let picker = try find(hosting, id: "workspace-project-picker")
                    try expect(picker.valueText == "4 items", "Project dropdown includes captures and live notes in its total")
                    try expect(visibleContent.insetBy(dx: -1, dy: -1).contains(picker.interactionFrame),
                        "Project name and count remain inside the \(Int(size.width))-point header")
                    // Card identity belongs to the item viewport. Scope this
                    // compact-header regression above that viewport rather than
                    // rejecting the project names intentionally shown on cards.
                    let projectItems = try find(hosting, id: "project-items")
                    let headerBottom = projectItems.frame.maxY
                    try expect(projectItems.frame.width > 0 && projectItems.frame.height > 0
                        && picker.interactionFrame.minY >= headerBottom - 1,
                        "Project header is above the populated item viewport")
                    let visibleHeader = nodes(hosting).filter {
                        $0.frame.width > 0 && $0.frame.height > 0
                            && $0.frame.minY >= headerBottom - 1
                            && visibleContent.intersects($0.frame)
                    }
                    try expect(!visibleHeader.contains { $0.label == "Client A" || $0.label?.contains("One place for your project") == true },
                        "Project header has no duplicate name or tagline; cards may show their project")
                    try expect(try find(hosting, id: "project-workspace").frame.width > 0,
                        "Named-project workspace is available at \(Int(size.width))-point width")
                    try checkProjectOpenTarget(in: hosting, viewport: projectItems.frame,
                        message: "Project content retains a fully visible 32-point open target at \(Int(size.width))-point width")
                    for id in ["global-search", "project-export", "project-actions"] {
                        let action = try find(hosting, id: id)
                        try expect(action.frame.width > 0 && visibleContent.insetBy(dx: -1, dy: -1).contains(action.frame),
                            "\(id) remains inside the \(Int(size.width))×\(Int(size.height)) project workspace")
                    }
                    try expect(!nodes(hosting).contains { ["project-search", "explorer-search"].contains($0.identifier ?? "") },
                        "Projects retains header Search without a duplicate inner entry at \(Int(size.width))-point width")
                    try expect(try find(hosting, id: "project-export").label == "Export Selected",
                        "Selection export keeps its explicit text at \(Int(size.width))-point width")
                    try expect(!nodes(hosting).contains {
                        $0.frame.width > 0 && (["project-export-all", "project-export-selection"].contains($0.identifier ?? "")
                            || ["Capture history", "Export", "Copy project", "Copy", "Export ZIP"].contains($0.label ?? ""))
                    }, "Projects avoids duplicate day/week export and standalone copy menus at \(Int(size.width))-point width")
                    try await selectProjectFilter("Files", in: hosting, style: theme.workspaceStyle, message: "Project Files filter is usable below the compact header")
                    try expect(state.route == .library && state.query.isEmpty,
                        "Opening and applying the native Files menu retains Projects: route=\(state.route), queryLength=\(state.query.count)")
                    try expect(state.projectPresentation["Client A"]?.filterRawValue == "Files",
                        "The real Files filter action updates the current project's visible type scope")
                    try expect(try find(hosting, id: "workspace-project-picker").valueText == "4 items",
                        "Filtering the grid never changes the dropdown's whole-project total")
                    if size.width == 380 {
                        let titles = ["Manage projects…", "Archived cards…", "Recently Deleted", "Back up archive…", "Restore archive backup…"]
                        if theme.workspaceStyle == .bubble {
                            try expect(try find(hosting, id: "board-more").press(), "Open the compact Export and manage menu")
                            await settleNavigation()
                            for title in titles {
                                let item = try findLabeled(hosting, label: title)
                                try expect(item.isEnabled && item.supportsAccessiblePress, "Compact Projects exposes " + title)
                            }
                            try expect(try find(hosting, id: "bubble-action-menu").label == "Handoff and manage",
                                "The compact toolbar opened its Export and manage panel")
                            try expect(try find(hosting, id: "board-more").press(), "The Export and manage trigger dismisses its open panel")
                            await settleNavigation()
                            try expect(!nodes(hosting).contains { $0.identifier == "bubble-action-menu" }
                                && state.libraryProject == "Client A" && state.projectPresentation["Client A"]?.filterRawValue == "Files",
                                "Dismissing the panel preserves the selected project and its Files filter")
                        } else {
                            let more = try await nativeWorkspaceMenu(hosting, id: "board-more", containing: "Manage projects…")
                            let actions = menuItems(more)
                            try expect(titles.allSatisfy { title in
                                actions.contains { $0.title == title && $0.isEnabled && $0.action != nil }
                            }, "Compact Projects keeps organization and backup actions in its accessible Export and manage menu")
                        }
                        try expect(state.route == .library && state.query.isEmpty,
                            "Opening and dismissing Export and manage retains Projects: route=\(state.route), queryLength=\(state.query.count)")
                        for id in ["timeline-action-add", "timeline-auto-capture", "board-settings", "window-expand"] {
                            let action = try find(hosting, id: id)
                            try expect(action.isEnabled && visibleContent.insetBy(dx: -1, dy: -1).contains(action.frame),
                                "Compact Projects keeps \(id) directly available in the shared toolbar")
                        }
                    }
                    try await selectProjectFilter("Clear type filter", in: hosting, style: theme.workspaceStyle, message: "Restore all project items")
                    try expect(state.route == .library && state.query.isEmpty,
                        "Clearing the native project type filter retains Projects: route=\(state.route), queryLength=\(state.query.count)")
                    try expect(state.projectPresentation["Client A"]?.filterRawValue == "All",
                        "Clear type filter restores the complete project's visible type scope")
                } else {
                    for modeButton in WorkspaceMode.allCases {
                        let frame = try find(hosting, id: "workspace-mode-\(modeButton.rawValue)").frame
                        try expect(frame.minX >= window.frame.minX - 1 && frame.maxX <= window.frame.maxX + 1,
                            "Workspace mode fits \(Int(size.width))-point width")
                    }
                }
                if mode == .clipboard || mode == .shelf {
                    for filter in CaptureFilter.selectableTypes {
                        let frame = try find(hosting, id: "capture-filter-\(filter.rawValue)").frame
                        try expect(frame.width >= 28 && frame.height >= 28 && visibleContent.contains(frame),
                            "\(filter.title) filter remains visible and usable at \(Int(size.width))×\(Int(size.height))")
                    }
                    if mode == .shelf {
                        let export = try find(hosting, id: "workspace-export-shelf")
                        try expect(export.label == "Review and export shown Shelf items" && export.role == "AXButton"
                            && export.supportsAccessiblePress,
                            "The shared Shelf handoff/export button describes its shown-item review scope at \(Int(size.width))-point width")
                        try expect(export.frame.width > 0 && export.frame.height > 0
                            && visibleContent.insetBy(dx: -1, dy: -1).contains(export.frame),
                            "The labeled Shelf export stays wholly within the \(Int(size.width))×\(Int(size.height)) workspace: \(export.frame) in \(visibleContent)")
                    }
                } else if mode == .scratchpad {
                    for title in ["Save note", "Make task"] {
                        let action = nodes(hosting).first { $0.label == title && $0.frame.width > 0 }
                        try expect(action.map { visibleContent.contains($0.frame) } == true,
                            "\(title) is visible above the scratchpad editor at \(Int(size.width))×\(Int(size.height))")
                    }
                }
                try saveImage(hosting, to: evidence.appendingPathComponent("workspace-\(mode.rawValue)-\(Int(size.width))x\(Int(size.height))-light.png"))
            }
        }
        window.setContentSize(NSSize(width: 380, height: 650)); theme.setDarkMode(true); settle()
        for mode in WorkspaceMode.allCases {
            state.workspace.mode = mode; settle()
            try saveImage(hosting, to: evidence.appendingPathComponent("workspace-\(mode.rawValue)-380x650-dark.png"))
        }

        // A long client name must never push the task tabs or actions out of
        // the minimum window. Notes-only projects remain first-class choices.
        let longProject = "Fictional International Creative Studio — Quarterly launch materials, client approvals and follow-up work"
        try state.workspace.setScratchpad(text: "A project can begin with a note before its first task.", project: longProject)
        state.libraryProject = longProject
        theme.setDarkMode(false)
        for size in [NSSize(width: 380, height: 430), NSSize(width: 400, height: 600), NSSize(width: 760, height: 680)] {
            window.setContentSize(size); state.openLibrary(); settle()
            state.workspace.mode = .collection; settle()
            let projectContent = window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
            let collectionPicker = try find(hosting, id: "workspace-project-picker")
            try expect(collectionPicker.valueText == "1 item", "A notes-only project has the singular item count")
            try expect(collectionPicker.label?.contains(longProject) == true
                && projectContent.insetBy(dx: -1, dy: -1).contains(collectionPicker.interactionFrame),
                "Long project name and count fit together at \(Int(size.width))-point width")
            try saveImage(hosting, to: evidence.appendingPathComponent("workspace-long-project-collection-\(Int(size.width))x\(Int(size.height))-light.png"))
            let incoming = try store.capture(text: "Fictional incoming project capture", projectName: longProject)[0]
            settle()
            try expect(try find(hosting, id: "workspace-project-picker").valueText == "2 items", "Incoming captures refresh the dropdown count immediately")
            try store.setOrganization(incoming, pinned: false, projectName: "Other count fixture")
            settle()
            try expect(try find(hosting, id: "workspace-project-picker").valueText == "1 item", "Moving a capture refreshes the project count")
            state.workspace.mode = .scratchpad; settle()
            let visible = window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
            let projectPicker = try find(hosting, id: "workspace-project-picker")
            try expect(visible.insetBy(dx: -1, dy: -1).contains(projectPicker.interactionFrame), "Long Workspace project remains inside the \(Int(size.width))-point window")
            try expect(projectPicker.label?.contains(longProject) == true, "Truncated project keeps its full accessible name")
            try expect(visible.contains(try find(hosting, id: "workspace-scratchpad-save-status").frame),
                "Scratchpad save status stays visible beside a long project name")
            try saveImage(hosting, to: evidence.appendingPathComponent("workspace-long-project-notes-\(Int(size.width))x\(Int(size.height))-light.png"))
            state.showReminders(); await settleNavigation()
            for scope in ["today", "later", "done"] {
                state.todayPlanningScope = scope; settle()
                try expect(!nodes(hosting).contains { $0.identifier == "today-receipts-heading"
                    || $0.identifier?.hasPrefix("today-receipt-card-") == true },
                    "Tasks does not repeat the Captions list in the \(scope) view")
                try expect(!nodes(hosting).contains { $0.identifier == "today-plan-summary"
                    || $0.identifier == "caption-selection-count" || $0.identifier == "caption-select-all"
                    || $0.identifier == "caption-selection-actions" },
                    "An empty \(scope) task view has no item-count or Select all section")
                let empty = try find(hosting, id: "task-view-empty")
                try expect(empty.frame.width > 0 && empty.frame.height > 0 && visible.contains(empty.frame),
                    "An empty \(scope) task view retains its explanatory empty state")
                for (id, label) in [("today", "Today"), ("later", "Upcoming"), ("done", "Completed")] {
                    let tab = try find(hosting, id: "task-view-" + id)
                    try expect(tab.label == label && tab.interactionFrame.height >= 32
                        && visible.insetBy(dx: -1, dy: -1).contains(tab.interactionFrame),
                        "The labeled \(label) tab stays reachable at \(Int(size.width))-point width")
                }
            }
            state.todayPlanningScope = "today"; settle()
            let todayProject = try find(hosting, id: "workspace-project-picker")
            try expect(visible.insetBy(dx: -1, dy: -1).contains(todayProject.interactionFrame),
                "Long Tasks project remains inside the \(Int(size.width))-point window")
            try saveImage(hosting, to: evidence.appendingPathComponent("today-long-project-\(Int(size.width))x\(Int(size.height))-light.png"))
            let projectNameDiagnostic = todayProject.label?.contains(longProject) == true ? "" :
                "; project=\(String(describing: state.libraryProject)), size=\(size), selected={\(todayProject.textDiagnostic)}, same-ID nodes=["
                + nodes(hosting).filter { $0.identifier == "workspace-project-picker" }
                    .map(\.textDiagnostic).joined(separator: "; ") + "]"
            try expect(todayProject.label?.contains(longProject) == true,
                "The visible project picker retains the full project name in accessibility" + projectNameDiagnostic)
            try expect(!nodes(hosting).contains { $0.identifier == "today-project-picker" },
                "Tasks uses the shared project picker without a second project menu below the tabs")
            let add = try find(hosting, id: "timeline-action-add")
            try expect(add.frame.width >= 28 && add.frame.height >= 28 && visible.contains(add.frame)
                && !nodes(hosting).contains { $0.identifier == "today-add-task" },
                "Tasks has one reachable New task entry in the Board header")
            try expect(store.captures.contains { $0.id == incoming.id && $0.originalText == "Fictional incoming project capture" },
                "Removing duplicate receipt presentation does not remove or alter the captured item")
        }
        // Use a real task in the fixed compact Board. Its original receipt is
        // also from today, but Tasks must render one work card, not two cards.
        let zoomTask = try store.createTask(text: "Fictional focused next step",
            planning: TaskPlanning(plannedDay: state.currentDayKey), projectName: longProject)
        window.setContentSize(NSSize(width: 380, height: 680)); state.showReminders(); await settleNavigation()
        for factor in [CGFloat(1), 1.5, 2] {
            state.workspaceZoom.setFactor(factor); await settleNavigation()
            let card = try await scrollControlIntoView(hosting, id: "today-task-card-\(zoomTask.id.uuidString)", window: window)
            let scroll = try listScrollView(in: hosting)
            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            try expect(state.workspaceZoom.factor == factor && abs(hosting.bounds.width - 380) <= 1,
                "Tasks renders \(Int(factor * 100)) percent in the actual 380-point Board")
            try expect(card.frame.width > 0 && card.frame.height > 0
                && card.frame.minX >= viewport.minX - 1 && card.frame.maxX <= viewport.maxX + 1,
                "The task card fits the compact content width at \(Int(factor * 100)) percent")
            try expect(!nodes(hosting).contains { $0.identifier?.hasPrefix("today-receipt-card-") == true },
                "A task captured today has no duplicate receipt card at \(Int(factor * 100)) percent")
            try expect(!nodes(hosting).contains { $0.identifier == "today-plan-summary"
                || $0.identifier == "caption-selection-count" || $0.identifier == "caption-select-all"
                || $0.identifier == "caption-selection-actions" },
                "The populated task view omits its idle item-count and Select all section at \(Int(factor * 100)) percent")
            let openID = (theme.workspaceStyle == .bubble ? "capture-open-title-" : "today-plan-task-") + zoomTask.id.uuidString
            let openTask = try await scrollControlIntoView(hosting, id: openID, window: window)
            let more = try find(hosting, id: "capture-more-\(zoomTask.id.uuidString)")
            for action in [openTask, more] {
                try expect(action.isEnabled && action.interactionFrame.width >= 28 && action.interactionFrame.height >= 28
                    && viewport.insetBy(dx: -1, dy: -1).contains(action.interactionFrame),
                    "Task title and More remain reachable at \(Int(factor * 100)) percent")
            }
            try saveImage(hosting, to: evidence.appendingPathComponent("today-task-380x680-zoom-\(Int(factor * 100))-light.png"))
            try expect(openTask.press(), "The actual task title opens its existing detail editor")
            await settleNavigation()
            try expect(state.route == .detail && state.selectedCapture?.id == zoomTask.id,
                "Task opening preserves exact capture identity")
            state.back(); await settleNavigation()
            try expect(state.route == .reminders && state.todayPlanningScope == "today" && state.libraryProject == longProject,
                "Back restores the task scope and selected project")
        }
        state.workspaceZoom.reset(); await settleNavigation()
        let addTask = try find(hosting, id: "timeline-action-add")
        try expect(addTask.press(), "The single Board Plus supports native activation")
        try await chooseNewTaskFromPlus()
        try expect(state.route == .newTask && state.newTaskProject == longProject
            && state.newTaskDraft.planning == TaskPlanning(),
            "New task preserves its project and starts without an implicit schedule")
        let planningDisclosure = try find(hosting, id: "task-planning-disclosure")
        _ = try find(hosting, id: "new-task-reminder-disclosure")
        try expect(!nodes(hosting).contains { $0.identifier == "task-checklist-new" || $0.identifier == "reminder-enabled" },
            "A fresh task composer begins with its title and optional detail summaries")
        try expect(planningDisclosure.press(), "Work plan details support native disclosure")
        await settleNavigation()
        _ = try await scrollControlIntoView(hosting, id: "task-checklist-new", window: window)
        try expect(state.newTaskDraft.planning == TaskPlanning(), "Opening planning details does not modify the draft")
        let reminderToggle = try await scrollControlIntoView(hosting, id: "new-task-reminder-disclosure", window: window)
        try expect(reminderToggle.press(), "Reminder details support native disclosure")
        await settleNavigation()
        _ = try await scrollControlIntoView(hosting, id: "reminder-enabled", window: window)
        try expect(!state.newTaskDraft.reminderEnabled, "Opening reminder details does not schedule a notification")
        state.cancelNewTask(); await settleNavigation()
        state.libraryProject = "Client A"
        try store.planTask(task, on: CaptureCalendar.dayString(Date()))
        let nextTask = try store.createTask(text: "Confirm the project delivery date")
        try store.setOrganization(nextTask, pinned: false, projectName: "Client A")
        try store.planTask(nextTask, on: CaptureCalendar.dayString(Date()))
        try store.reorderTasks([task, nextTask], on: CaptureCalendar.dayString(Date()))
        window.setContentSize(NSSize(width: 380, height: 680)); state.showReminders(); settle()
        let planCard = try await scrollControlIntoView(hosting, id: "today-task-card-\(task.id.uuidString)", window: window)
        guard let taskMore = nodes(hosting).first(where: {
            $0.identifier == "capture-more-\(task.id.uuidString)" && planCard.frame.contains($0.frame)
        }) else { throw NSError(domain: "WorkspaceWindowTests", code: 12,
                                 userInfo: [NSLocalizedDescriptionKey: "The planned task card needs its own More control"]) }
        let moreTarget: NSRect
        if let cell = taskMore.object as? NSCell, let view = cell.controlView {
            moreTarget = window.convertToScreen(view.convert(view.bounds, to: nil))
        } else { moreTarget = taskMore.frame }
        try expect(moreTarget.width >= 32 && moreTarget.height >= 32,
                   "Task actions remain reachable through one aligned More target")
        // Real native menu reordering and restart persistence are exercised by
        // TodayTaskCardTests. This full-board fixture verifies the action stays
        // reachable without restoring separate always-visible reorder arrows.
        try expect(TaskPlanningPolicy.today(store.captures).filter { $0.projectName == "Client A" }.map(\.id) == [task.id, nextTask.id],
                   "Rendering the simplified card leaves planned task order unchanged")

        // Navigation restores the remembered card. Incoming copies are not
        // navigation and must not force the viewport back to it or to the top.
        var scrollA: [Capture] = []
        var scrollB: [Capture] = []
        for index in 0..<16 {
            let capturedAt = Date().addingTimeInterval(Double(index - 100))
            let first = try store.capture(text: "Scroll client A: fictional material \(index)", at: capturedAt)[0]
            try store.setOrganization(first, pinned: false, projectName: "Scroll client A")
            scrollA.append(first)
            let second = try store.capture(text: "Scroll client B: fictional material \(index)", at: capturedAt)[0]
            try store.setOrganization(second, pinned: false, projectName: "Scroll client B")
            scrollB.append(second)
        }
        state.libraryProject = "Scroll client A"; state.workspace.selectedCaptureID = scrollA[1].id
        state.libraryProject = "Scroll client B"; state.workspace.selectedCaptureID = scrollB[14].id
        state.workspace.mode = .clipboard; state.openLibrary(); await settleNavigation()
        state.libraryProject = "Scroll client A"; await settleNavigation()
        try expect(try selectedCardIsVisible(scrollA[1].id, in: hosting, window: window),
            "Changing project in place brings its remembered deep card into view")
        state.libraryProject = "Scroll client B"; await settleNavigation()
        try expect(try selectedCardIsVisible(scrollB[14].id, in: hosting, window: window),
            "Returning to another project restores its own selected card")
        let scrollTask = try store.createTask(text: "A task excluded from Clipboard")
        try store.setOrganization(scrollTask, pinned: false, projectName: "Scroll client B")
        state.workspace.selectedCaptureID = scrollTask.id
        state.workspace.mode = .collection; await settleNavigation()
        state.workspace.mode = .clipboard; await settleNavigation()
        let list = try listScrollView(in: hosting)
        guard let document = list.documentView else { throw NSError(domain: "WorkspaceWindowTests", code: 6) }
        let topOffset = document.isFlipped ? list.contentView.bounds.minY : document.bounds.maxY - list.contentView.bounds.maxY
        try expect(abs(topOffset) <= 1, "Changing mode with an excluded selection returns to the top")
        let browsingY: CGFloat = document.isFlipped ? 500 : max(0, document.bounds.height - list.contentView.bounds.height - 500)
        list.contentView.scroll(to: NSPoint(x: 0, y: browsingY)); list.reflectScrolledClipView(list.contentView)
        await settleNavigation()
        let browsingOrigin = list.contentView.bounds.origin
        let browsingViewport = window.convertToScreen(list.contentView.convert(list.contentView.bounds, to: nil))
        let browsingCards = nodes(hosting).filter {
            $0.identifier?.hasPrefix("workspace-item-") == true && $0.frame.height > 0 && browsingViewport.contains(NSPoint(x: $0.frame.midX, y: $0.frame.midY))
        }.map { ($0.identifier!, $0.frame) }
        try expect(!browsingCards.isEmpty, "The clipboard stability check starts with visible content away from the top")
        let incoming = try store.capture(text: "An incoming clipboard item while browsing", receipt: .automatic(.automaticClipboard))[0]
        try store.setOrganization(incoming, pinned: false, projectName: "Scroll client B")
        await settleNavigation()
        let currentCards = nodes(hosting)
        let positionsPreserved = browsingCards.allSatisfy { identifier, before in
            guard let after = currentCards.first(where: { $0.identifier == identifier })?.frame else { return false }
            return abs(after.minY - before.minY) <= 1 && abs(after.minX - before.minX) <= 1
                && abs(after.height - before.height) <= 1 && abs(after.width - before.width) <= 1
        }
        // AppKit changes the raw offset by the inserted row's height to keep
        // the content visually stationary. Test what the user is reading.
        fputs("Clipboard raw offset \(browsingOrigin.y) → \(list.contentView.bounds.origin.y); \(browsingCards.count) visible card positions preserved=\(positionsPreserved)\n", stderr)
        try expect(positionsPreserved && state.workspace.selectedCaptureID == scrollTask.id,
            "A new clipboard capture preserves visible card positions and the current selection")

        try await checkDetailResizing(state: state, hosting: hosting, window: window, evidence: evidence)

        // Exercise the shared editor's actual field and button, not a second
        // copy of its validation policy. All text is fictional and local.
        let editorDraft = NewTaskDraft()
        editorDraft.planning.checklist = [TaskChecklistItem(text: "An existing next step")]
        let editor = NSHostingView(rootView: WorkspacePlanningHarness(draft: editorDraft))
        window.contentView = editor; window.setContentSize(NSSize(width: 380, height: 800)); await settleNavigation()
        try saveImage(editor, to: evidence.appendingPathComponent("checklist-editor-before-validation.png"))
        let checklistInput = try findLabeled(editor, label: "Add a next step")
        try expect(checklistInput.setText(String(repeating: "x", count: 501)), "Checklist input supports accessible editing")
        settle()
        try expect(!(try find(editor, id: "task-checklist-add").isEnabled), "A 501-character step cannot activate Add")
        try expect(nodes(editor).contains { $0.label?.contains("500 characters") == true },
            "An oversized step explains the 500-character limit")
        try expect(editorDraft.planning.checklist.count == 1, "Invalid input preserves the existing checklist")
        try expect(checklistInput.setText("  " + String(repeating: "x", count: 500) + "  "), "Checklist text can be corrected without losing it")
        settle()
        let addStep = try find(editor, id: "task-checklist-add")
        try expect(addStep.isEnabled && addStep.press(), "A corrected 500-character step can be added")
        settle()
        try expect(editorDraft.planning.checklist.count == 2 && editorDraft.planning.checklist.last?.text.count == 500,
            "A maximum-length valid step is stored exactly after trimming outer spaces")
        try await checkExplorer(state: state, hosting: hosting, window: window, evidence: evidence)
        try await checkCaptions(state: state, theme: theme, hosting: hosting, window: window, evidence: evidence)
        print("PASS: \(checks) native workspace interaction and responsive layout checks")
        print("Workspace screenshots: \(evidence.path)")
    }
}
