import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class DetailNavigationReminderClient: ReminderNotificationClient {
    private(set) var requests = 0
    private(set) var additions = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { requests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { additions += 1 }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Reads native objects belonging to this test process. Raw NSView traversal is
/// used only to verify that inactive editors remain mounted; reachability uses
/// the accessibility tree, so hidden panes cannot masquerade as visible ones.
@MainActor private struct DetailNavigationAXNode {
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
    var rawAccessibilityLabel: String? { value("accessibilityLabel") as? String }
    var supportsAccessibilityLabel: Bool { object.responds(to: NSSelectorFromString("accessibilityLabel")) }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription"),
         value("accessibilityValue"), attribute("AXValue")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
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
        return result
    }
}

@MainActor private struct DetailNavigationDraftSnapshot: Equatable {
    let title: String
    let comment: String
    let composer: String
    let editingID: UUID?
    let planning: TaskPlanning
    let reminderEnabled: Bool
    let reminderMode: String
    let countdownHours: Int
    let countdownMinutes: Int
    let reminderDate: Date
    init(_ draft: CaptureDraft) {
        title = draft.title; comment = draft.comment; composer = draft.commentComposer
        editingID = draft.editingCommentID; planning = draft.planning
        reminderEnabled = draft.reminderEnabled; reminderMode = draft.reminderMode.rawValue
        countdownHours = draft.countdownHours; countdownMinutes = draft.countdownMinutes
        reminderDate = draft.reminderDate
    }
}

/// Bounded diagnostics for native selection/scroll changes. Observes only the
/// disposable reader; it never changes focus or repairs the state under test.
@MainActor private final class DetailNavigationReaderTrace {
    weak var reader: NSTextView?
    weak var window: NSWindow?
    var phase = "initial"
    private var count = 0
    private var tokens: [NSObjectProtocol] = []
    private let previousPostsBoundsChanges: Bool

    init(reader: NSTextView, window: NSWindow) {
        self.reader = reader; self.window = window
        previousPostsBoundsChanges = reader.enclosingScrollView?.contentView.postsBoundsChangedNotifications ?? false
        if let clip = reader.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            tokens.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: clip, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.record("bounds-change") }
                })
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,
            object: reader, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.record("selection-change") }
            })
    }

    func record(_ event: String) {
        guard count < 48, let reader else { return }
        count += 1
        let clip = reader.enclosingScrollView?.contentView
        let details: [String: Any] = ["event": event, "phase": phase,
            "selection": NSStringFromRange(reader.selectedRange()),
            "clipOrigin": clip.map { NSStringFromPoint($0.bounds.origin) } ?? "nil",
            "clipBounds": clip.map { NSStringFromRect($0.bounds) } ?? "nil",
            "readerFrame": NSStringFromRect(reader.frame), "visibleRect": NSStringFromRect(reader.visibleRect),
            "readerIdentity": String(describing: ObjectIdentifier(reader)),
            "responderIdentity": window?.firstResponder.map { String(describing: ObjectIdentifier($0)) } ?? "nil",
            "readerIsFirstResponder": window?.firstResponder === reader,
            "windowKey": window?.isKeyWindow ?? false, "applicationActive": NSApp.isActive,
            "editable": reader.isEditable, "selectable": reader.isSelectable,
            "textLength": reader.string.utf16.count]
        if let data = try? JSONSerialization.data(withJSONObject: details, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { fputs("OCR-TRACE \(line)\n", stderr) }
    }

    func stop() {
        tokens.forEach(NotificationCenter.default.removeObserver); tokens.removeAll()
        reader?.enclosingScrollView?.contentView.postsBoundsChangedNotifications = previousPostsBoundsChanges
    }
}

@MainActor private final class DetailNavigationMenuTracking {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    weak var window: NSWindow?
    private(set) var menus: [NSMenu] = []
    private(set) var ended = Set<ObjectIdentifier>()
    private(set) var timedOut = false
    init(window: NSWindow?) { self.window = window }
    func began(_ menu: NSMenu) {
        if !menus.contains(where: { $0 === menu }) { menus.append(menu) }
        fputs("MENU tracking began: \(menu.items.map(\.title))\n", stderr)
    }
    func didEnd(_ menu: NSMenu) {
        ended.insert(ObjectIdentifier(menu)); fputs("MENU tracking ended\n", stderr)
    }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        // A bounded fallback for a menu implementation that hasn't delivered
        // its notification yet. This event is queued only in the test process
        // and carries the fixture's own window number; no global input is sent.
        guard let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return }
        NSApp.postEvent(escape, atStart: true)
    }
}

/// Disposable fictional records, private preferences, own-window events and
/// injected action spies. Never activates an app, accesses the real clipboard,
/// reads the user's archive, opens Finder, or invokes the notification system.
@main @MainActor private final class CaptureDetailNavigationTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static var evidence: [[String: Any]] = []
    private var result = 1
    private static let sections = ["preview", "task", "comments", "reminder", "text", "details"]

    @MainActor private final class Services {
        let root: URL
        let preferencesName = "DaBinDetailNavigationQA.\(UUID().uuidString)"
        let defaults: UserDefaults
        let store: CaptureStore
        let previews: PreviewService
        let auto: AutoCaptureService
        let notifications = DetailNavigationReminderClient()
        var state: AppState!
        var copies: [CaptureClipboardPayload] = []
        var openedFolders: [URL] = []

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinDetailNavigationQA-\(UUID().uuidString)")
            defaults = UserDefaults(suiteName: preferencesName)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            store = try CaptureStore(root: root, repairArchiveOnOpen: false)
            previews = PreviewService(store: store, defaults: defaults)
            auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
                pasteboardProvider: { fatalError("Detail navigation QA must not read the clipboard") },
                sourceApplicationProvider: { nil })
            state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: notifications), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { [weak self] payload in
                    self?.copies.append(payload); return true
                }), folderOpener: { [weak self] url in self?.openedFolders.append(url); return true })
        }
        func close() {
            previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown()
            state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
            defaults.removePersistentDomain(forName: preferencesName)
            try? FileManager.default.removeItem(at: root)
        }
        static func imageData() throws -> Data {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 20)
            }
            // Named system colors cannot be written directly into a device-RGB
            // bitmap. Use explicit opaque RGBA pixels so the fixture itself is
            // valid independently of appearance and color-space conversion.
            guard let bytes = bitmap.bitmapData else { throw NSError(domain: "CaptureDetailNavigationTests", code: 25) }
            for y in 0..<180 { for x in 0..<320 {
                let pixel = bytes.advanced(by: y * bitmap.bytesPerRow + x * 4)
                pixel[0] = x < 160 ? 20 : 249
                pixel[1] = x < 160 ? 184 : 115
                pixel[2] = x < 160 ? 166 : 22
                pixel[3] = 255
            } }
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 21)
            }
            guard let decoded = NSBitmapImageRep(data: data),
                  let left = decoded.colorAt(x: 80, y: 90)?.usingColorSpace(.deviceRGB),
                  let right = decoded.colorAt(x: 240, y: 90)?.usingColorSpace(.deviceRGB),
                  left.alphaComponent > 0.99, right.alphaComponent > 0.99,
                  left.greenComponent > 0.6, left.redComponent < 0.2,
                  right.redComponent > 0.9, right.blueComponent < 0.2 else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 26,
                    userInfo: [NSLocalizedDescriptionKey: "Synthetic PNG must retain opaque teal and orange content"])
            }
            return data
        }
        func image(task: Bool) throws -> Capture {
            let id = UUID()
            let capture = Capture(id: id, capturedAt: Date(timeIntervalSince1970: 1_791_108_660),
                timeZone: TimeZone(secondsFromGMT: 0)!, kind: .image,
                originalText: "Fictional immutable source text", attachmentRelativePath: "Originals/\(id.uuidString)/fixture.png",
                originalFilename: "fixture.png", title: "Fictional compact capture")
            capture.indexedText = String(repeating: "Fictional OCR · שלום · 日本語 · Résumé · مرحبا.\n", count: 110)
            capture.contentIndexState = "ready"
            capture.contentIndexVersion = ContentIndexService.currentVersion
            capture.previewState = "ready"
            // Use a disposable owned file so converting the synthetic image does
            // not produce an unrelated archive-error banner in visual fixtures.
            let original = root.appendingPathComponent(capture.attachmentRelativePath!)
            try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.imageData().write(to: original)
            try CaptureRepository(root: root).save([capture]); try store.refresh()
            let current = store.captures.first { $0.id == id }!
            if task { try store.convertToTask(current) }
            return current
        }
    }

    static func main() {
        let application = NSApplication.shared
        let delegate = CaptureDetailNavigationTests()
        application.setActivationPolicy(.accessory); application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(Int32(delegate.result))
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("Capture detail navigation QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: CaptureDetailNavigationTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "CaptureDetailNavigationTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func nodes(_ root: NSObject, includeSubviews: Bool = false) -> [DetailNavigationAXNode] {
        (root as? NSView)?.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>(), result: [DetailNavigationAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 60, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = DetailNavigationAXNode(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
            if includeSubviews, let nativeView = object as? NSView {
                nativeView.subviews.forEach { visit($0, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
        if let view = root as? NSView {
            NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        }
        return result
    }
    private static func settle(_ view: NSView) async {
        for _ in 0..<3 { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(40)) }
    }
    private static func find(_ view: NSView, id: String) async throws -> DetailNavigationAXNode {
        for _ in 0..<8 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            await settle(view)
        }
        throw NSError(domain: "CaptureDetailNavigationTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Missing accessible control \(id): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))"])
    }
    private static func findLabel(_ view: NSView, label: String) async throws -> DetailNavigationAXNode {
        for _ in 0..<8 {
            if let node = nodes(view).first(where: { $0.label == label && $0.object.responds(to: NSSelectorFromString("accessibilityPerformPress")) }) { return node }
            await settle(view)
        }
        throw NSError(domain: "CaptureDetailNavigationTests", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "Missing accessible action \(label)"])
    }
    private static func withFixture(_ services: Services, capture: Capture, size: CGSize, factor: CGFloat, board: Bool = false,
                                    entryFocus: String? = nil,
                                    body: (NSHostingView<AnyView>, NSWindow, CaptureDraft) async throws -> Void) async throws {
        services.state.openCapture(capture.id, focus: entryFocus)
        let draft = services.state.selectedDraft!
        let content: AnyView
        if board {
            services.state.workspaceZoom.setFactor(factor)
            let theme = checkingBubble
                ? ThemeSettings(defaults: services.defaults, systemDarkMode: false, offersBubbleStyle: true)
                : ThemeSettings(defaults: services.defaults)
            if checkingBubble { theme.setWorkspaceStyle(.bubble) }
            theme.setShowTooltips(false); theme.setDarkMode(factor == 2)
            content = AnyView(BoardView(state: services.state, theme: theme).environment(\.displayScale, 2))
        } else {
            content = AnyView(DetailScreen(state: services.state, capture: capture, draft: draft)
                .daBinBubbleMenuHost()
                .environment(\.daBinWorkspaceStyle, checkingBubble ? .bubble : EnvironmentValues().daBinWorkspaceStyle)
                .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
                .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2)
                .preferredColorScheme(factor == 2 ? .dark : .light).background(Palette.background))
        }
        let host = NSHostingView(rootView: content)
        // The app's window controls the viewport. Intrinsic NSHostingView sizing
        // must not silently grow a nominal 680-point fixture to its scroll size.
        host.sizingOptions = []; host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil); await settle(host)
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "Fixture exposes its own process accessibility hierarchy")
        await settle(host)
        try expect(abs(host.bounds.width - size.width) < 1 && abs(host.bounds.height - size.height) < 1
            && abs(window.contentLayoutRect.width - size.width) < 1 && abs(window.contentLayoutRect.height - size.height) < 1,
                   "Native fixture's actual host and window match its requested \(Int(size.width))×\(Int(size.height)) viewport")
        try expect(window.frame.maxX < 0 && !window.isKeyWindow && !NSApp.isActive,
                   "Navigation fixture stays offscreen, non-key and inactive")
        try await body(host, window, draft)
        try expect(!window.isKeyWindow && !NSApp.isActive, "Native navigation does not activate another application")
    }
    private static func nativeMenu(_ host: NSView, id: String) async throws -> NSMenu {
        let target = try await find(host, id: id)
        let tracking = DetailNavigationMenuTracking(window: host.window)
        let center = NotificationCenter.default
        let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.began(menu) }
        }
        let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.didEnd(menu) }
        }
        // SwiftUI's .menuStyle(.button) has a virtual accessibility button and
        // builds its NSMenu only when pressed. A timer in both relevant run-loop
        // modes closes its own menu if immediate cancellation precedes tracking.
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated { tracking.cancel() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
        fputs("MENU activating \(id), role=\(target.role), actions=\(target.actions), frame=\(NSStringFromRect(target.frame))\n", stderr)
        var accepted = target.actions.contains("AXShowMenu") ? target.showMenu() : false
        if !accepted && tracking.menus.isEmpty && target.actions.contains("AXPress") { accepted = target.press() }
        if !accepted && tracking.menus.isEmpty {
            fputs("MENU using own-window visible-label click\n", stderr)
            guard let window = host.window else { throw NSError(domain: "CaptureDetailNavigationTests", code: 12) }
            try clickLabel(target, in: window)
        }
        await settle(host)
        let menu = tracking.menus.first { menu in
            let items = menuItems(menu)
            if id == "detail-attachments-menu" {
                return items.contains { (DetailNavigationAXNode(object: $0).identifier ?? $0.identifier?.rawValue ?? "").hasPrefix("detail-attachment-") }
            }
            if id.hasPrefix("capture-more-") { return items.contains { $0.title == "Edit caption title…" } }
            return items.contains { $0.title == "Saved folder" || $0.title == "Show saved folder" }
                && items.contains { $0.title == "Trash" || $0.title.contains("Recently Deleted") }
        }
        guard let menu else { throw NSError(domain: "CaptureDetailNavigationTests", code: 4,
            userInfo: [NSLocalizedDescriptionKey: "\(id) must materialize its real native menu from AX or its visible label; role: \(target.role), actions: \(target.actions), menus: \(tracking.menus.map { $0.items.map(\.title) })"] ) }
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)),
                   "\(id) native menu tracking ends before dispatching a menu-item action")
        try expect(host.window?.isKeyWindow == false && !NSApp.isActive,
                   "Own-process menu activation preserves the fixture's inactive, non-key state")
        return menu
    }
    private static func clickLabel(_ node: DetailNavigationAXNode, in window: NSWindow) throws {
        let screenPoint = NSPoint(x: node.frame.midX, y: node.frame.midY)
        try expect(node.frame.width > 0 && node.frame.height > 0 && window.frame.contains(screenPoint),
                   "Menu label click targets only the fixture's visible native label")
        let point = window.convertPoint(fromScreen: screenPoint)
        if let content = window.contentView {
            let hitPoint = content.convert(point, from: nil)
            var hit = content.hitTest(hitPoint)
            var ancestry: [String] = []
            while let view = hit { ancestry.append(String(describing: type(of: view))); hit = view.superview }
            fputs("MENU own-window hit ancestry: \(ancestry.joined(separator: " -> "))\n", stderr)
        }
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else { throw NSError(domain: "CaptureDetailNavigationTests", code: 13) }
        NSApp.postEvent(up, atStart: true); window.sendEvent(down)
        if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber, "Menu click mouse-up belongs only to the fixture window")
            window.sendEvent(remaining)
        }
    }
    private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(menuItems) ?? []) }
    }
    private static func perform(_ item: NSMenuItem) throws {
        guard let menu = item.menu else {
            throw NSError(domain: "CaptureDetailNavigationTests", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "The native menu was dismissed before dispatching " + item.title])
        }
        try expect(item.isEnabled && item.action != nil, "Native menu item \(item.title) exposes an enabled action")
        menu.performActionForItem(at: menu.index(of: item))
    }
    private static var bubbleMenus: Bool {
        checkingBubble || EnvironmentValues().daBinWorkspaceStyle.usesRoundedSurfaces
    }

    private static func openBubbleMenu(_ host: NSView, id: String) async throws {
        let trigger = try await find(host, id: id)
        try expect(trigger.press(), "The Bubble menu trigger responds to accessibility")
        _ = try await find(host, id: "bubble-action-menu")
    }

    private static func menuAction(_ host: NSView, trigger: String, title: String, alternateTitle: String? = nil,
                                   bubbleID: String, ready: Bool = false) async throws {
        if bubbleMenus {
            if !ready {
                try await openBubbleMenu(host, id: trigger)
                let section: String?
                if bubbleID.hasPrefix("capture-edit-title-") { section = "edit" }
                else if ["detail-action-open-original", "detail-action-folder", "detail-action-reload-preview"].contains(bubbleID) {
                    section = "files"
                } else { section = nil }
                if let section {
                    let panel = try await find(host, id: "bubble-action-menu")
                    guard let submenu = nodes(panel.object).first(where: { $0.identifier?.hasPrefix("capture-menu-" + section + "-") == true }) else {
                        throw NSError(domain: "CaptureDetailNavigationTests", code: 27,
                                      userInfo: [NSLocalizedDescriptionKey: "Missing capture submenu: " + section])
                    }
                    try expect(submenu.press(), "The grouped menu exposes " + title)
                    await settle(host)
                }
            }
            let item = try await find(host, id: bubbleID)
            try expect(item.role == "AXButton" && !item.label.isEmpty && item.press(),
                       "The Bubble option \(title) has an accessible name and performs its action")
        } else {
            let menu = try await nativeMenu(host, id: trigger)
            guard let item = menuItems(menu).first(where: { $0.title == title || $0.title == alternateTitle }) else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 27,
                              userInfo: [NSLocalizedDescriptionKey: "Missing native menu option: " + title])
            }
            try withExtendedLifetime(menu) { try perform(item) }
        }
        await settle(host)
    }

    private static func select(_ section: String, in host: NSView) async throws {
        if nodes(host).contains(where: { $0.identifier == "task-detail-scroll" }) {
            if section == "preview" {
                let scroll = try taskPageScroll(host)
                scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
                await settle(host)
            } else if section == "comments" {
                if nodes(host).contains(where: { $0.identifier == "detail-task-heading" }) {
                    try expect(nodes(host).contains { $0.identifier == "capture-comment-composer" }
                        && !nodes(host).contains { $0.identifier == "detail-section-comments" },
                        "Task Comments exposes its persistent input without an Add disclosure")
                } else if !nodes(host).contains(where: { $0.identifier == "capture-comment-composer" }) {
                    let button = try await find(host, id: "detail-section-comments")
                    try expect(button.press(), "Add or Continue comment opens the follow-up composer through native activation")
                    await settle(host)
                }
                _ = try await find(host, id: "capture-comment-composer")
            } else if !nodes(host).contains(where: { $0.identifier == "detail-pane-" + section }) {
                let button = try await find(host, id: "detail-section-" + section)
                try expect(button.press(), "The visible \(section) disclosure supports native activation")
                await settle(host)
            }
            if section != "preview" { _ = try await find(host, id: "detail-pane-" + section) }
            try expect(!nodes(host).contains { $0.identifier == "detail-section-picker" },
                       "Task options stay directly available without a tabs menu")
            return
        }
        if section == "text" {
            let details = try await find(host, id: "detail-section-details")
            try expect(details.press(), "Details exposes recognized text on supported content")
            await settle(host)
        }
        let button = try await find(host, id: "detail-section-" + section)
        try expect(button.press(), "\(section) supports direct native accessibility activation")
        await settle(host)
        _ = try await find(host, id: "detail-pane-" + section)
        let exposed = Set(nodes(host).compactMap(\.identifier).filter { $0.hasPrefix("detail-pane-") })
        var expected = Set(["detail-pane-preview", "detail-pane-comments"])
        if !["preview", "comments"].contains(section) { expected.insert("detail-pane-" + section) }
        try expect(exposed == expected,
                   "Preview and comments remain available; inspector controls appear only for the selected inspector tab")
    }
    private static func contained(_ node: DetailNavigationAXNode, in viewport: NSRect, context: String) throws {
        try expect(node.frame.width > 0 && node.frame.height > 0
            && viewport.insetBy(dx: -1, dy: -1).contains(node.frame),
                   "\(context): \(node.identifier ?? node.label) fits inside the visible window; target=\(NSStringFromRect(node.frame)), viewport=\(NSStringFromRect(viewport))")
    }
    private static func fixedControls(_ host: NSView, window: NSWindow, context: String) async throws -> [String: NSRect] {
        let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
        var frames: [String: NSRect] = [:]
        let task = nodes(host).contains { $0.identifier == "task-detail-scroll" }
        let identifiers = ["detail-context-bar", "detail-actions-more", "detail-save"]
            + (task ? [] : ["detail-section-navigation"])
        for id in identifiers {
            let node = try await find(host, id: id)
            try contained(node, in: viewport, context: context); frames[id] = node.frame
        }
        let copy = try await findLabel(host, label: "Copy capture")
        try contained(copy, in: viewport, context: context)
        try expect(copy.frame.width > 32 && copy.frame.height >= 32,
                   "\(context): primary Copy keeps a readable label and pointer target")
        frames["copy"] = copy.frame
        return frames
    }
    private static func taskPageScroll(_ host: NSView) throws -> NSScrollView {
        guard let field = nodes(host, includeSubviews: true).compactMap({ $0.object as? NSTextField })
            .first(where: { $0.accessibilityIdentifier() == "detail-title" }) else {
            throw NSError(domain: "CaptureDetailNavigationTests", code: 32,
                userInfo: [NSLocalizedDescriptionKey: "Task must retain its native title editor"])
        }
        var scrolls: [NSScrollView] = [], ancestor = field.superview
        while let current = ancestor {
            if let scroll = current as? NSScrollView { scrolls.append(scroll) }
            ancestor = current.superview
        }
        try expect(scrolls.count == 1, "Task title belongs to exactly one page scroll; no nested inspector viewport")
        return scrolls[0]
    }
    @discardableResult
    private static func revealTaskControl(_ host: NSView, id: String, window: NSWindow) async throws -> DetailNavigationAXNode {
        let scroll = try taskPageScroll(host)
        guard let document = scroll.documentView else { throw NSError(domain: "CaptureDetailNavigationTests", code: 33) }
        // Lazy attachment cards are materialized by ordinary page scrolling.
        // Search the owned document from its top, never bypassing UI ownership.
        if !nodes(host).contains(where: { $0.identifier == id }) {
            scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
            await settle(host)
            for _ in 0..<40 where !nodes(host).contains(where: { $0.identifier == id }) {
                let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
                let next = min(maximum, scroll.contentView.bounds.minY + scroll.contentView.bounds.height * 0.75)
                if next <= scroll.contentView.bounds.minY + 0.5 { break }
                scroll.contentView.scroll(to: NSPoint(x: 0, y: next)); scroll.reflectScrolledClipView(scroll.contentView)
                await settle(host)
            }
        }
        // Disclosure animation and lazy card layout may still be changing the
        // target after the first accessibility appearance. Wait for its actual
        // geometry, then reveal it using the same native page a person scrolls.
        var previous: NSRect?, stable = 0
        for _ in 0..<10 {
            let frame = try await find(host, id: id).frame
            if let previous, frame.minX.isFinite && frame.minY.isFinite,
               abs(frame.minX - previous.minX) < 0.25 && abs(frame.minY - previous.minY) < 0.25
                && abs(frame.width - previous.width) < 0.25 && abs(frame.height - previous.height) < 0.25 {
                stable += 1
            } else { stable = 0 }
            previous = frame
            if stable >= 2 { break }
            try await Task.sleep(for: .milliseconds(40)); host.layoutSubtreeIfNeeded()
        }
        for _ in 0..<3 {
            let target = try await find(host, id: id)
            let rect = document.convert(window.convertFromScreen(target.frame), from: nil)
            _ = document.scrollToVisible(rect.insetBy(dx: 0, dy: -4))
            scroll.reflectScrolledClipView(scroll.contentView)
            await settle(host)
            let current = try await find(host, id: id)
            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            if current.frame.width > 0 && current.frame.height > 0
                && viewport.insetBy(dx: -1, dy: -1).contains(current.frame) { return current }
        }
        let revealed = try await find(host, id: id)
        let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
        fputs("TASK_SCROLL_FAILURE id=\(id) target=\(NSStringFromRect(revealed.frame)) viewport=\(NSStringFromRect(viewport)) clip=\(NSStringFromRect(scroll.contentView.bounds)) document=\(NSStringFromRect(document.frame)) flipped=\(document.isFlipped)\n", stderr)
        try contained(revealed, in: viewport, context: "task-page-scroll")
        return revealed
    }
    private static func taskReadingOrder(_ host: NSView, window: NSWindow, context: String, output: URL) async throws -> [String: NSRect] {
        var frames: [String: NSRect] = [:]
        for id in ["detail-task-heading", "detail-pane-preview", "detail-pane-comments", "detail-section-reminder", "detail-section-task"] {
            let node = try await find(host, id: id)
            try expect(node.frame.width > 0 && node.frame.height > 0,
                       "\(context): \(id) has real page geometry")
            frames[id] = node.frame
        }
        // The persistent input and its Post action end the Comments section.
        // Use the actual final control for the reading-order boundary.
        let commentEndID = "capture-post-comment"
        let commentEnd = try await find(host, id: commentEndID)
        try expect(commentEnd.frame.width > 0 && commentEnd.frame.height > 0,
                   "\(context): the last visible comment action has real page geometry")
        frames[commentEndID] = commentEnd.frame
        let heading = frames["detail-task-heading"]!, reader = frames["detail-pane-preview"]!
        let hasReadingOrder = heading.minY >= reader.maxY - 1
            && reader.minY >= frames["detail-pane-comments"]!.maxY - 1
            && commentEnd.frame.minY >= frames["detail-section-reminder"]!.maxY - 1
        if !hasReadingOrder {
            let scroll = try taskPageScroll(host)
            let diagnosticNodes = nodes(host, includeSubviews: true).filter { node in
                guard let id = node.identifier else { return false }
                return id.contains("comment") || frames[id] != nil
            }.map { node in
                ["id": node.identifier ?? "", "class": String(describing: type(of: node.object)),
                 "frame": NSStringFromRect(node.frame)]
            }
            let diagnostic: [String: Any] = ["context": context,
                "frames": frames.mapValues(NSStringFromRect), "nodes": diagnosticNodes,
                "windowClass": String(describing: type(of: window)), "windowFrame": NSStringFromRect(window.frame),
                "hostBounds": NSStringFromRect(host.bounds), "clipBounds": NSStringFromRect(scroll.contentView.bounds),
                "documentFrame": NSStringFromRect(scroll.documentView?.frame ?? .zero)]
            let data = try JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output.appendingPathComponent(context + "-reading-order-failure.json"))
            fputs("TASK_READING_ORDER_FAILURE \(String(decoding: data, as: UTF8.self))\n", stderr)
            try render(host, name: context + "-reading-order-failure", output: output)
        }
        try expect(hasReadingOrder,
                   "\(context): task title, fitted media, inline Comments and Reminder follow one reading order")
        let scroll = try taskPageScroll(host)
        try expect(!scroll.hasHorizontalScroller && !nodes(host).contains { $0.identifier == "detail-section-navigation" },
                   "\(context): task uses one vertical page without a tabs strip or horizontal scrollbar")
        return frames
    }
    private static func captureData(_ capture: Capture) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(CaptureSnapshot(capture))
    }
    @discardableResult
    private static func render(_ view: NSView, name: String, output: URL) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw NSError(domain: "CaptureDetailNavigationTests", code: 7)
        }
        bitmap.size = size; view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CaptureDetailNavigationTests", code: 8)
        }
        try data.write(to: output.appendingPathComponent(name + "@2x.png"))
        return bitmap
    }
    private static func assertRenderedCreative(_ host: NSView, name: String, output: URL) async throws {
        _ = try await find(host, id: "detail-pane-preview")
        var teal = 0, orange = 0
        for _ in 0..<8 {
            await settle(host)
            let bitmap = try render(host, name: name, output: output)
            teal = 0; orange = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          color.alphaComponent > 0.9 else { continue }
                    if color.redComponent < 0.2 && color.greenComponent > 0.55 && color.blueComponent > 0.45 { teal += 1 }
                    if color.redComponent > 0.85 && color.greenComponent > 0.25
                        && color.greenComponent < 0.65 && color.blueComponent < 0.2 { orange += 1 }
                }
            }
            if teal > 100 && orange > 100 { break }
        }
        try expect(teal > 100 && orange > 100,
                   "\(name): the visible native preview renders both fixture colors, not a blank area or dimensions-only placeholder (teal \(teal), orange \(orange))")
        evidence.append(["context": name, "renderedTealSamples": teal, "renderedOrangeSamples": orange,
                         "sampleStride": 4, "file": name + "@2x.png"])
    }
    private static func layoutMatrix(output: URL) async throws {
        for width in [CGFloat(400), 600, 1_200] {
            for factor in [CGFloat(0.75), 1, 2] {
                let services = try Services(); defer { services.close() }
                let capture = try services.image(task: true), before = try captureData(capture)
                let context = "task-page-\(Int(width))-zoom\(Int(factor * 100))"
                try await withFixture(services, capture: capture, size: CGSize(width: width, height: 820), factor: factor) { host, window, draft in
                    let initial = try await fixedControls(host, window: window, context: context)
                    let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                    let canvas = try await find(host, id: "detail-pane-preview")
                    try contained(canvas, in: viewport, context: context + "-first-fold")
                    let readingOrder = try await taskReadingOrder(host, window: window, context: context, output: output)
                    try expect(!nodes(host).contains { $0.identifier == "capture-extended-canvas"
                        || $0.identifier == "detail-section-picker" || $0.identifier == "detail-content-label" },
                        "Fresh task has a fitted media preview without embedded zoom, filename caption or tabs dropdown")
                    try expect(nodes(host).contains { $0.identifier == "detail-pane-comments" }
                        && nodes(host).contains { $0.identifier == "capture-comment-composer" }
                        && !nodes(host).contains { ["detail-pane-task", "detail-section-comments", "detail-pane-reminder"].contains($0.identifier ?? "") },
                        "Fresh tasks show Comments with its input ready while Plan and Reminder start closed")
                    let pending = DetailNavigationDraftSnapshot(draft)
                    try await assertRenderedCreative(host, name: context + "-initial", output: output)
                    if width == 400 {
                        let loadedPreview = try await find(host, id: "detail-pane-preview")
                        try expect(loadedPreview.frame.width >= width * 0.85,
                                   "Compact tasks devote most of their width to the loaded landscape preview")
                    }
                    for section in ["reminder", "task", "text", "details"] {
                        let row = try await find(host, id: "detail-section-" + section)
                        try expect(row.frame.height >= 32 && row.frame.minX >= viewport.minX - 1
                            && row.frame.maxX <= viewport.maxX + 1,
                                   "The quiet \(section) disclosure keeps its full-width pointer target inside the task")
                    }
                    for section in ["comments", "reminder", "task", "text", "details"] {
                        let controlID = section == "comments" ? "capture-comment-composer" : "detail-section-" + section
                        _ = try await revealTaskControl(host, id: controlID, window: window)
                        try await select(section, in: host)
                        let current = try await fixedControls(host, window: window, context: context + "-" + section)
                        try expect(current == initial, "\(context): visiting \(section) leaves header, actions and Save fixed")
                        try expect(DetailNavigationDraftSnapshot(draft) == pending,
                            "Opening \(section) cannot commit or mutate the current task draft")
                        if section == "comments" {
                            try expect(nodes(host).contains { $0.identifier == "capture-comment-composer" }
                                && !nodes(host).contains { $0.identifier == "capture-close-comment-composer" },
                                "Task Comments keeps one persistent input while other details remain independently collapsible")
                            continue
                        }
                        let button = try await revealTaskControl(host, id: "detail-section-" + section, window: window)
                        try expect(button.press(), "\(section) editor can be closed using its visible control")
                        await settle(host)
                        try expect(!nodes(host).contains { $0.identifier == "detail-pane-" + section }
                            && nodes(host).contains { $0.identifier == "capture-comment-composer" },
                            "Collapsed \(section) hides its controls while the comment input stays available")
                    }
                    try await select("preview", in: host)
                    try await assertRenderedCreative(host, name: context + "-restored", output: output)
                    evidence.append(["context": context, "width": width, "height": 820, "zoom": factor,
                        "fixedControlFrames": initial.mapValues(NSStringFromRect),
                        "readingOrderFrames": readingOrder.mapValues(NSStringFromRect), "singleTaskScroll": true])
                }
                let after = try captureData(capture)
                try expect(after == before && services.copies.isEmpty && services.openedFolders.isEmpty
                    && services.notifications.requests == 0 && services.notifications.additions == 0,
                    "\(context): page navigation has no archive, clipboard, Finder or notification side effects")
            }
        }
    }
    private static func nonTaskLayoutRemainsResponsive(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.image(task: false), before = try captureData(capture)
        for factor: CGFloat in [1, 2] {
            try await withFixture(services, capture: capture, size: CGSize(width: 380, height: 430),
                                  factor: factor, board: true) { host, window, _ in
                let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                let controls = ["detail-action-copy", "detail-action-show-original",
                                "capture-convert-to-task-" + capture.id.uuidString, "detail-actions-more"]
                var frames: [CGRect] = []
                for id in controls {
                    let item = try await find(host, id: id)
                    try contained(item, in: viewport, context: "minimum capture width \(id)")
                    try expect(item.frame.width >= 32 && item.frame.height >= 32 && !item.label.isEmpty,
                               "Compact commands retain a full hit target and accessibility name")
                    if let previous = frames.last {
                        try expect(abs(previous.midY - item.frame.midY) < 2 && item.frame.minX >= previous.maxX - 1,
                                   "Compact capture actions must share one row without overlap. \(previous) \(item.frame)")
                    }
                    frames.append(item.frame)
                }
                let reader = try await find(host, id: "detail-pane-preview")
                try expect(reader.frame.height >= 235, "The image and its toolbar retain a usable reading area in a short window")
                try render(host, name: "capture-minimum-zoom-\(Int(factor * 100))", output: output)
            }
        }
        for width in [CGFloat(380), 400, 1_060, 1_200] {
            try await withFixture(services, capture: capture, size: CGSize(width: width, height: 680), factor: 1) { host, window, _ in
                _ = try await fixedControls(host, window: window, context: "non-task-\(Int(width))")
                let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                let copy = try await find(host, id: "detail-action-copy")
                let original = try await find(host, id: "detail-action-show-original")
                try contained(original, in: viewport, context: "non-task-original-\(Int(width))")
                try expect(original.label == "Show original" && original.frame.minX >= copy.frame.maxX - 1
                    && abs(original.frame.midY - copy.frame.midY) < 1,
                    "An attachment capture keeps its original action labeled and next to Copy through compact and wide layouts")
                let reader = try await find(host, id: "detail-pane-preview")
                let defaultReaderWidth = reader.frame.width
                let navigation = try await find(host, id: "detail-section-navigation")
                let thread = try await find(host, id: "detail-pane-comments")
                let fullReadingWidth = DetailLayout(viewport: host.bounds.size, factor: 1).contentWidth
                try expect(reader.frame.width >= fullReadingWidth - 18,
                           "Default Preview uses the full reading width, allowing only the native vertical scrollbar gutter")
                try expect(!nodes(host).contains { ["detail-inspector", "detail-pane-details", "detail-pane-reminder", "detail-pane-text"].contains($0.identifier ?? "") },
                           "Default Preview exposes no hidden inspector or interactive inspector controls")
                try expect(thread.frame.maxY <= reader.frame.minY + 1 && abs(thread.frame.minX - reader.frame.minX) < 2,
                           "Comments always follow the preview in the same column")
                for tab in ["preview", "comments", "reminder", "details"] {
                    let control = try await find(host, id: "detail-section-" + tab)
                    try contained(control, in: viewport, context: "Direct tab at width \(width)")
                }
                try expect(navigation.frame.minY >= reader.frame.maxY - 1,
                           "Non-task captures keep section choices above the preview")
                let pageScroll = nodes(host, includeSubviews: true).compactMap { $0.object as? NSScrollView }
                    .filter { scroll in
                        var ancestor = scroll.superview
                        while let current = ancestor {
                            if current is NSScrollView { return false }
                            ancestor = current.superview
                        }
                        return true
                    }
                    .max { $0.contentView.bounds.width * $0.contentView.bounds.height < $1.contentView.bounds.width * $1.contentView.bounds.height }
                guard let pageScroll, let document = pageScroll.documentView else {
                    throw NSError(domain: "CaptureDetailNavigationTests", code: 34,
                        userInfo: [NSLocalizedDescriptionKey: "The capture must retain its native reading-page scroll view"])
                }
                // The visible trail, spacing and padding may use one short
                // footer row; an unopened inspector must not reserve a pane.
                let visibleReadingHeight = reader.frame.height + thread.frame.height + 96
                try expect(document.bounds.height <= max(pageScroll.contentView.bounds.height, visibleReadingHeight) + 2,
                           "Default Preview reserves height only for content, comments and its compact trail")
                try render(host, name: "capture-preview-\(Int(width))", output: output)
                try await select("details", in: host)
                let inspector = try await find(host, id: "detail-inspector")
                let inspectedReader = try await find(host, id: "detail-pane-preview")
                if DetailLayout(viewport: host.bounds.size, factor: 1).usesInspectorColumn {
                    try expect(inspector.frame.minX >= inspectedReader.frame.maxX - 1,
                               "Wide non-task captures retain the inspector beside their preview")
                } else {
                    try expect(inspector.frame.maxY <= inspectedReader.frame.minY + 1,
                               "Compact non-task captures retain the inspector below their preview")
                }
                try render(host, name: "capture-details-\(Int(width))", output: output)
                try await select("preview", in: host)
                let restoredReader = try await find(host, id: "detail-pane-preview")
                try expect(abs(restoredReader.frame.width - defaultReaderWidth) < 1
                    && document.bounds.height <= max(pageScroll.contentView.bounds.height, visibleReadingHeight) + 2,
                           "Returning to Preview reclaims the inspector's width and height")
            }
        }
        let after = try captureData(capture)
        try expect(after == before && services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
                   "Non-task responsive layout does not change saved data or invoke external actions")
    }
    private static func metadataWithoutComments(_ snapshot: CaptureSnapshot) throws -> Data {
        let encoded = try JSONEncoder().encode(snapshot)
        var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        // Posting is allowed to change only the thread, its legacy aggregate,
        // and the metadata modification time; every other persisted field stays exact.
        for key in ["comment", "commentEntries", "updatedAt"] { object.removeValue(forKey: key) }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    private static func shortTaskCommentPosting(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let task = try services.store.createTask(text: "Fictional short-window source remains unchanged.")
        let before = try metadataWithoutComments(CaptureSnapshot(task))
        let originalThread = task.commentThread
        try await withFixture(services, capture: task, size: CGSize(width: 400, height: 460), factor: 1) { host, window, draft in
            do {
                let composerNode = try await revealTaskControl(host, id: "capture-comment-composer", window: window)
                let editor = (composerNode.object as? NSTextView) ?? nodes(host, includeSubviews: true)
                    .compactMap { $0.object as? NSTextView }.first { candidate in
                        let frame = window.convertToScreen(candidate.convert(candidate.bounds, to: nil))
                        return candidate.isEditable && !candidate.isHiddenOrHasHiddenAncestor
                            && frame.intersects(composerNode.frame)
                    }
                guard let editor else { throw NSError(domain: "CaptureDetailNavigationTests", code: 36) }
                // This geometry/persistence fixture deliberately remains
                // inactive. Active pointer entry is covered by the real panel
                // fixture in TaskCommentsPresentationTests.
                try expect(window.makeFirstResponder(editor),
                    "The reachable short-task composer accepts native editing focus")
                let reply = "A reachable short-window reply · שלום · 日本語"
                editor.insertText(reply, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                await settle(host)
                try expect(draft.commentComposer == reply, "Short task native input binds the exact reply")
                _ = window.makeFirstResponder(nil)
                let post = try await revealTaskControl(host, id: "capture-post-comment", window: window)
                let hostViewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                try contained(post, in: hostViewport, context: "short-task-post")
                try render(host, name: "short-task-400x460-post-visible", output: output)
                try clickLabel(post, in: window); await settle(host)
                try expect(task.commentThread.count == originalThread.count + 1
                    && Array(task.commentThread.dropLast()) == originalThread
                    && task.commentThread.last?.text == reply && draft.commentComposer.isEmpty,
                    "A visible Post click appends exactly one short-task reply and clears its draft")
                let saved = try CaptureRepository(root: services.root).load().first { $0.id == task.id }
                try expect(saved?.commentEntries == task.commentThread && saved?.comment == task.comment,
                    "The pointer-posted short-task reply is committed to the metadata repository")
                let after = try metadataWithoutComments(CaptureSnapshot(task))
                try expect(before == after, "Short-task comment posting leaves every non-comment field unchanged")
                try render(host, name: "short-task-400x460-posted", output: output)
            } catch {
                _ = try? render(host, name: "short-task-400x460-post-failure", output: output)
                throw error
            }
        }
        try expect(services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
            "Short-task pointer posting has no clipboard, external opener or notification side effects")
    }
    private static func shortTaskDeepLinks(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.store.createTask(text: "Fictional short-window task\nKeep every original word.")
        let before = try captureData(capture)
        for (focus, section, control) in [("comment", "comments", "capture-comment-composer"),
                                          ("reminder", "reminder", "reminder-enabled")] {
            let context = "short-task-400x460-" + section
            try await withFixture(services, capture: capture, size: CGSize(width: 400, height: 460), factor: 1,
                                  entryFocus: focus) { host, window, draft in
                let pending = DetailNavigationDraftSnapshot(draft)
                let scroll = try taskPageScroll(host)
                _ = try await find(host, id: "detail-pane-" + section)
                _ = try await fixedControls(host, window: window, context: context)
                let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
                let focusedSectionID = section == "comments" ? "capture-comment-composer" : "detail-section-" + section
                try contained(try await find(host, id: focusedSectionID), in: viewport, context: context + "-deep-link")
                _ = try await revealTaskControl(host, id: control, window: window)
                let title = try await find(host, id: "detail-title")
                let titleIdentity = ObjectIdentifier(title.object)
                try await select(section == "comments" ? "reminder" : "comments", in: host)
                let retainedTitle = try await find(host, id: "detail-title")
                try expect(ObjectIdentifier(retainedTitle.object) == titleIdentity
                    && services.state.selectedDraft === draft && DetailNavigationDraftSnapshot(draft) == pending,
                    "Opening a second independent task option preserves native title and every draft value")
                try expect(nodes(host).contains { $0.identifier == "detail-pane-comments" }
                    && nodes(host).contains { $0.identifier == "detail-pane-reminder" },
                    "Inline Comments stays visible alongside the expanded Reminder without a tabs mode")
                // select() settles for 120 ms; this disclosure animates for 160 ms.
                // Let the second disclosure finish before recording its visual state.
                await settle(host)
                try render(host, name: context, output: output)
            }
        }
        let after = try captureData(capture)
        try expect(after == before && services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
            "Short task deep links preserve committed data without external side effects")
    }
    private static func persistenceAndRoutes(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.image(task: false), before = try captureData(capture)
        try await withFixture(services, capture: capture, size: CGSize(width: 600, height: 680), factor: 1) { host, window, draft in
            draft.title = "Pending fictional title"; draft.planning.priority = .high
            draft.reminderEnabled = true; draft.reminderMode = .countdown
            draft.countdownHours = 1; draft.countdownMinutes = 17
            services.state.detailFocus = "comment"; await settle(host)
            _ = try await find(host, id: "detail-pane-comments")
            let composerNode = try await find(host, id: "capture-comment-composer")
            let composer = (composerNode.object as? NSTextView)
                ?? nodes(host, includeSubviews: true).compactMap { $0.object as? NSTextView }.first { $0.isEditable }
            guard let composer else { throw NSError(domain: "CaptureDetailNavigationTests", code: 9,
                userInfo: [NSLocalizedDescriptionKey: "Comments must retain a real native editable text view"] ) }
            let pendingComment = "Unposted fictional reply · שלום"
            composer.insertText(pendingComment, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            await settle(host)
            try expect(draft.commentComposer == pendingComment, "Native comment editing updates the recoverable composer draft")
            let composerID = ObjectIdentifier(composer), commentSelection = NSRange(location: 3, length: 8)
            composer.setSelectedRange(commentSelection)
            let pending = DetailNavigationDraftSnapshot(draft)

            try await select("text", in: host)
            let readerNode = try await find(host, id: "recognized-text-body")
            guard let reader = readerNode.object as? NSTextView else { throw NSError(domain: "CaptureDetailNavigationTests", code: 10) }
            let readerTrace = DetailNavigationReaderTrace(reader: reader, window: window)
            defer { readerTrace.stop() }
            let readerID = ObjectIdentifier(reader), readerSelection = NSRange(location: 40, length: 20)
            reader.setSelectedRange(readerSelection)
            let toggle = try await find(host, id: "recognized-text-toggle")
            try expect(toggle.press(), "Text pane supports native expansion of complete recognized text")
            await settle(host)
            try expect(reader.string == capture.indexedText, "Text expansion displays the complete synthetic index")
            reader.enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: 60))
            reader.enclosingScrollView?.reflectScrolledClipView(reader.enclosingScrollView!.contentView)
            let readerScroll = reader.enclosingScrollView?.contentView.bounds.origin
            readerTrace.record("baseline-after-scroll")

            for destination in ["reminder", "comments"] {
                readerTrace.phase = "\(destination)-select-text"
                try await select("text", in: host)
                readerTrace.record("before-focus")
                readerTrace.phase = "\(destination)-make-first-responder"
                try expect(window.makeFirstResponder(reader) && window.firstResponder === reader,
                           "Visible native OCR reader can receive the fixture's own first responder")
                readerTrace.record("immediately-after-focus")
                let action = try await find(host, id: "detail-section-" + destination)
                readerTrace.record("before-section-action")
                readerTrace.phase = "\(destination)-section-action"
                try expect(action.press(), "\(destination) shortcut supports actual AX navigation away from focused OCR")
                readerTrace.record("immediately-after-section-action")
                readerTrace.phase = "\(destination)-settling-hidden-pane"
                await settle(host)
                _ = try await find(host, id: "detail-pane-" + destination)
                readerTrace.record("after-hidden-pane-settled")
                try expect(window.firstResponder !== reader,
                           "Navigating to \(destination) releases the hidden OCR reader as first responder")
                try expect(reader.selectedRange() == readerSelection
                    && reader.enclosingScrollView?.contentView.bounds.origin == readerScroll,
                           "Releasing hidden OCR focus preserves its selected text and reading position; expected selection \(NSStringFromRange(readerSelection)), origin \(String(describing: readerScroll)); actual selection \(NSStringFromRange(reader.selectedRange())), origin \(String(describing: reader.enclosingScrollView?.contentView.bounds.origin))")
            }

            for (focus, section) in [("reminder", "reminder"), ("comment", "comments")] {
                services.state.detailFocus = focus; await settle(host)
                _ = try await find(host, id: "detail-pane-" + section)
                let exposed = Set(nodes(host).compactMap(\.identifier).filter { $0.hasPrefix("detail-pane-") })
                var expected = Set(["detail-pane-preview", "detail-pane-comments"])
                if !["preview", "comments"].contains(section) { expected.insert("detail-pane-" + section) }
                try expect(exposed == expected,
                           "Existing detail route \(focus) reveals only the requested controls while keeping content available")
            }
            for section in ["details", "preview", "reminder", "comments"] { try await select(section, in: host) }
            try expect(ObjectIdentifier(composer) == composerID && composer.string == pendingComment
                && composer.selectedRange() == commentSelection,
                       "Comment editor identity, unposted reply and selection survive section navigation")
            try expect(DetailNavigationDraftSnapshot(draft) == pending,
                       "Section changes preserve unsaved title, comment, reminder and task planning fields")
            try await select("text", in: host)
            let returnedReader = try await find(host, id: "recognized-text-body")
            try expect((returnedReader.object as? NSTextView).map(ObjectIdentifier.init) == readerID
                && reader.string == capture.indexedText && reader.selectedRange() == readerSelection
                && reader.enclosingScrollView?.contentView.bounds.origin == readerScroll,
                       "Returning to Text preserves native reader identity, expansion, selection and scroll position")
            for width in [CGFloat(380), 1_200, 600] {
                window.setContentSize(CGSize(width: width, height: 680)); host.frame.size = CGSize(width: width, height: 680)
                await settle(host)
                _ = try await fixedControls(host, window: window, context: "resize-\(Int(width))")
                try await select("comments", in: host)
                if width == 1_200 {
                    try expect(window.makeFirstResponder(composer) && window.firstResponder === composer,
                               "Visible native comment editor can receive the fixture's own first responder")
                    let detailsAction = try await find(host, id: "detail-section-details")
                    try expect(detailsAction.press(), "Details reveals the recognized-text action from Comments")
                    await settle(host)
                    let textAction = try await find(host, id: "detail-section-text")
                    try expect(textAction.press(), "Wide Text button supports actual AX navigation away from focused Comments")
                    await settle(host)
                    _ = try await find(host, id: "detail-pane-text")
                    try expect(window.firstResponder !== composer && composer.string == pendingComment
                        && composer.selectedRange() == commentSelection,
                               "Navigating to Text releases the Comments editor while retaining its unfinished reply and selection")
                }
                try await select("text", in: host)
                let resizedReader = try await find(host, id: "recognized-text-body")
                try expect((resizedReader.object as? NSTextView).map(ObjectIdentifier.init) == readerID
                    && reader.selectedRange() == readerSelection && DetailNavigationDraftSnapshot(draft) == pending,
                           "Resizing through compact and wide navigation preserves reader and unfinished work")
            }
            try render(host, name: "navigation-drafts-and-ocr-resume", output: output)
        }
        let after = try captureData(capture)
        try expect(after == before && services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
                   "Editing and revisiting panes never commits capture changes or triggers external services")
    }
    private static func taskDisclosureDrafts() async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.image(task: true), before = try captureData(capture)
        try await withFixture(services, capture: capture, size: CGSize(width: 400, height: 820), factor: 1) { host, window, draft in
            draft.title = "Pending fictional task title"; draft.planning.priority = .high
            draft.reminderEnabled = true; draft.reminderMode = .countdown
            draft.countdownHours = 1; draft.countdownMinutes = 17
            try await select("comments", in: host)
            _ = try await revealTaskControl(host, id: "capture-comment-composer", window: window)
            let composerNode = try await find(host, id: "capture-comment-composer")
            let composer = (composerNode.object as? NSTextView)
                ?? nodes(host, includeSubviews: true).compactMap { $0.object as? NSTextView }.first { $0.isEditable }
            guard let composer else { throw NSError(domain: "CaptureDetailNavigationTests", code: 34) }
            try expect(window.makeFirstResponder(composer) && window.firstResponder === composer,
                "Inline Comments accepts native first responder before text entry and section navigation")
            let pendingComment = "Unposted fictional reply · שלום · 日本語"
            composer.insertText(pendingComment, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            await settle(host)
            try expect(draft.commentComposer == pendingComment, "Inline native Comments binds the full unposted multilingual reply")
            let composerID = ObjectIdentifier(composer), selection = NSRange(location: 3, length: 8)
            composer.setSelectedRange(selection)
            let pending = DetailNavigationDraftSnapshot(draft)
            try await select("task", in: host)
            try expect(nodes(host).contains { $0.identifier == "capture-comment-composer" }
                && nodes(host).contains { $0.identifier == "detail-pane-comments" }
                && window.firstResponder !== composer,
                "Opening Plan releases comment editing focus while keeping the input and its unfinished reply available")
            for section in ["reminder", "comments"] { try await select(section, in: host) }
            _ = try await revealTaskControl(host, id: "capture-comment-composer", window: window)
            let restoredNode = try await find(host, id: "capture-comment-composer")
            let restored = (restoredNode.object as? NSTextView)
                ?? nodes(host, includeSubviews: true).compactMap { $0.object as? NSTextView }.first { $0.isEditable && $0.string == pendingComment }
            try expect(restored.map { ObjectIdentifier($0) } == composerID && restored?.selectedRange() == selection
                && restored?.string == pendingComment && DetailNavigationDraftSnapshot(draft) == pending,
                "Revisiting Comments retains the native editor, selection and all uncommitted values alongside Plan and Reminder")
            for width in [CGFloat(1_200), 400] {
                window.setContentSize(CGSize(width: width, height: 820)); host.frame.size = CGSize(width: width, height: 820)
                await settle(host)
                _ = try taskPageScroll(host)
                try expect(DetailNavigationDraftSnapshot(draft) == pending && services.state.selectedDraft === draft,
                    "Continuous task resize retains the recoverable draft and one document scroll")
            }
        }
        let after = try captureData(capture)
        try expect(before == after && services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
            "Inline editing and optional-detail navigation cannot commit data or call external services")
    }
    private static func actionsAndConditionalSections() async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.image(task: false)
        try await withFixture(services, capture: capture, size: CGSize(width: 380, height: 680), factor: 1) { host, window, _ in
            let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
            let makeTask = try await findLabel(host, label: "Turn \(capture.title) into a task")
            try contained(makeTask, in: viewport, context: "compact-nontask")
            try expect(!nodes(host).contains { $0.identifier == "detail-section-picker" || $0.identifier == "detail-section-task" },
                       "A compact caption shows direct tabs for the destinations it supports")
            let copy = try await findLabel(host, label: "Copy capture")
            try expect(copy.press(), "Fixed primary Copy is a real accessible action")
            await settle(host)
            try expect(services.copies.count == 1 && services.copies[0].items.count == 1,
                       "One Copy activation writes exactly one synthetic payload through the injected spy")
            if bubbleMenus {
                try await openBubbleMenu(host, id: "detail-actions-more")
                _ = try await find(host, id: "capture-trash-" + capture.id.uuidString)
                let files = try await find(host, id: "capture-menu-files-" + capture.id.uuidString)
                try expect(files.press(), "File & details exposes the original and saved-folder actions")
                await settle(host)
                for id in ["detail-action-open-original", "detail-action-folder"] {
                    _ = try await find(host, id: id)
                }
                try await menuAction(host, trigger: "detail-actions-more", title: "Saved folder", bubbleID: "detail-action-folder", ready: true)
            } else {
                let more = try await nativeMenu(host, id: "detail-actions-more")
                evidence.append(["context": "native-more-menu-metadata", "items": menuItems(more).map { item in
                    let node = DetailNavigationAXNode(object: item)
                    return ["title": item.title, "identifier": item.identifier?.rawValue ?? "",
                        "accessibilityIdentifier": node.identifier ?? "", "accessibilityLabel": node.rawAccessibilityLabel ?? "",
                        "supportsAccessibilityLabel": node.supportsAccessibilityLabel,
                        "resolvedAccessibilityLabel": node.label, "role": node.role, "enabled": item.isEnabled,
                        "hidden": item.isHidden, "hasAction": item.action != nil] as [String: Any]
                }])
                let original = menuItems(more).first { $0.title == "Open original" }
                let folder = menuItems(more).first { $0.title == "Show saved folder" || $0.title == "Saved folder" }
                let trash = menuItems(more).first { $0.title == "Trash" || $0.title.contains("Recently Deleted") }
                try expect(original != nil && folder != nil && trash != nil,
                           "More preserves original, saved folder and reversible trash destinations")
                try withExtendedLifetime(more) { try perform(folder!) }
                await settle(host)
            }
            try expect(services.openedFolders.count == 1 && services.openedFolders[0].path.hasPrefix(services.root.path),
                       "Saved folder menu action uses only the disposable archive and injected opener once")
            let originalURL = services.store.managedURL(for: capture)!
            try FileManager.default.removeItem(at: originalURL)
            let originalMetadata = try captureData(capture)
            let showOriginal = try await find(host, id: "detail-action-show-original")
            try expect(showOriginal.press(), "The visible Show original shortcut is a real accessible action")
            await settle(host)
            let metadataAfterOriginal = try captureData(capture)
            try expect(services.state.status?.severity == .error,
                "Show original reports an error for a missing original; actual status: \(String(describing: services.state.status))")
            try expect(services.state.status?.text == "No original file or link is available for this capture.",
                "Show original explains the missing saved file; actual status text: \(services.state.status?.text ?? "nil")")
            try expect(metadataAfterOriginal == originalMetadata,
                "Show original's missing-file error preserves exact capture metadata")
            try expect(services.copies.count == 1,
                "Show original cannot copy another payload; actual copy count: \(services.copies.count)")
            try expect(services.openedFolders.count == 1,
                "Show original cannot open an unrelated folder; actual folder count: \(services.openedFolders.count)")
            try await menuAction(host, trigger: "detail-actions-more", title: "Open original", bubbleID: "detail-action-open-original")
            try expect(services.state.status?.severity == .error && capture.attachmentRelativePath != nil,
                       "Open original's safe missing-file error preserves the capture's original metadata")
            try Services.imageData().write(to: originalURL)
            try await menuAction(host, trigger: "detail-actions-more", title: "Trash", bubbleID: "capture-trash-" + capture.id.uuidString)
            try expect(services.state.pendingRemoval?.id == capture.id && services.store.trashedCaptures.isEmpty,
                       "Trash menu action requests confirmation without deleting the fixture")
            services.state.pendingRemoval = nil
            try expect(makeTask.press(), "Fixed Make task activates the real conversion action")
            await settle(host)
            try expect(capture.isTask, "Make task converts the selected synthetic capture")
            try await select("task", in: host)
            try expect(services.store.captures.count == 1 && capture.originalText == "Fictional immutable source text",
                       "Task conversion keeps the original capture and adds a reachable Task workspace")
        }
        let note = try services.store.createNote(text: "Fictional plain note")
        try await withFixture(services, capture: note, size: CGSize(width: 380, height: 680), factor: 1) { host, _, _ in
            try expect(!nodes(host).contains { $0.identifier == "detail-action-show-original" },
                       "A plain note without an original file or link does not offer a dead Show original shortcut")
            try expect(!nodes(host).contains { ["detail-section-text", "detail-section-task", "detail-section-picker"].contains($0.identifier ?? "") },
                       "Plain notes omit unavailable OCR and task destinations rather than dead panes")
            for section in ["preview", "comments", "reminder", "details"] { try await select(section, in: host) }
        }
        try expect(services.notifications.requests == 0 && services.notifications.additions == 0,
                   "Capture actions and navigation never request notification permissions")
    }
    private static func completeReadingAndTaskContent() async throws {
        let services = try Services(); defer { services.close() }
        let fullText = "Fictional opening line\n\n" + String(repeating: "Selectable source line · שלום · 日本語\n", count: 180)
            + "EXACT FINAL CAPTURE LINE"
        let capture = try services.store.createNote(text: fullText)
        let before = try captureData(capture)
        try await withFixture(services, capture: capture, size: CGSize(width: 600, height: 680), factor: 1) { host, window, draft in
            let node = try await find(host, id: "capture-preview-text-body")
            guard let reader = node.object as? NSTextView, let scroll = reader.enclosingScrollView else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 22,
                    userInfo: [NSLocalizedDescriptionKey: "Detail must expose a complete native selectable capture reader"])
            }
            let identity = ObjectIdentifier(reader)
            try expect(reader.string == fullText && reader.isSelectable && !reader.isEditable,
                       "Fresh Detail contains every original character, including the final line, without an expansion click")
            let canvas = try await find(host, id: "capture-extended-canvas")
            try contained(canvas, in: window.convertToScreen(host.convert(host.bounds, to: nil)), context: "complete-note-first-fold")
            let selected = NSRange(location: 48, length: 23)
            reader.setSelectedRange(selected)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 110)); scroll.reflectScrolledClipView(scroll.contentView)
            await settle(host)
            let origin = scroll.contentView.bounds.origin
            let owner = services.state.captureZoomState(for: capture)
            owner.zoomIn(); await settle(host)
            try expect(!owner.isEnabled && owner.mode == .fit && services.state.captureZoomState(for: capture) === owner,
                       "Detail keeps the text reader at its original scale")
            for section in ["comments", "reminder", "details", "preview"] {
                try await select(section, in: host)
                let current = try await find(host, id: "capture-preview-text-body")
                try expect((current.object as? NSTextView).map(ObjectIdentifier.init) == identity
                    && reader.string == fullText && reader.selectedRange() == selected && owner.mode == .fit,
                           "Switching to \(section) keeps the original native reader, selection and reading scale")
            }
            try expect(origin.y > 0 && scroll.contentView.bounds.origin.y > 0,
                       "Inspector navigation retains a nonzero reading position in the long capture")
            for width in [CGFloat(1_200), 380, 600] {
                window.setContentSize(CGSize(width: width, height: 680)); host.frame.size = CGSize(width: width, height: 680)
                await settle(host)
                let current = try await find(host, id: "capture-preview-text-body")
                try expect((current.object as? NSTextView).map(ObjectIdentifier.init) == identity
                    && reader.selectedRange() == selected && reader.string == fullText,
                           "Moving the same inspector beside/below content preserves native text identity and selection")
            }
            let savedSelection = reader.selectedRange(), savedReadingOrigin = owner.textReadingOrigin
            try await menuAction(host, trigger: "detail-actions-more", title: "Reload preview", bubbleID: "detail-action-reload-preview")
            let reloadedNode = try await find(host, id: "capture-preview-text-body")
            guard let reloaded = reloadedNode.object as? NSTextView else { throw NSError(domain: "CaptureDetailNavigationTests", code: 28) }
            try expect(ObjectIdentifier(reloaded) != identity && reloaded.string == fullText
                && reloaded.selectedRange() == savedSelection && owner.mode == .fit
                && services.state.captureZoomState(for: capture) === owner
                && abs(owner.textReadingOrigin.y - savedReadingOrigin.y) < 1,
                       "Explicit native Reload recreates the reader while preserving the reading scale, selection and reading position")
            draft.commentComposer = "Unposted fictional reply retained on fresh open"
            try await select("comments", in: host)
            services.state.openCapture(capture.id); await settle(host)
            try expect(services.state.detailFocus == nil && services.state.selectedDraft === draft
                && draft.commentComposer == "Unposted fictional reply retained on fresh open" && owner.mode == .fit,
                       "A fresh same-item card open returns to Preview/Fit without losing its draft")
            let freshCanvas = try await find(host, id: "capture-extended-canvas")
            try contained(freshCanvas, in: window.convertToScreen(host.convert(host.bounds, to: nil)), context: "fresh-note-after-comments")
        }
        let after = try captureData(capture)
        try expect(before == after, "Reading, selecting and preview zoom never mutate the captured text or receipt")

        let task = try services.store.createTask(text: "Fictional task title", planning: TaskPlanning(checklist: [
            TaskChecklistItem(text: "Original visible next step"), TaskChecklistItem(text: "Finished step", isCompleted: true)]))
        try await withFixture(services, capture: task, size: CGSize(width: 600, height: 680), factor: 1) { host, _, draft in
            draft.title = "Live unsaved task title"; draft.comment = "Live task description"
            draft.pendingChecklistText = "Uncommitted next step"
            await settle(host)
            let title = try await find(host, id: "detail-title")
            try expect((title.object as? NSTextField)?.stringValue == draft.title
                || nodes(host, includeSubviews: true).compactMap({ $0.object as? NSTextField }).contains { $0.stringValue == draft.title },
                "A text task exposes its current draft through the native title editor")
            try expect(!nodes(host).contains { $0.identifier == "capture-preview-text-body" || $0.identifier == "capture-extended-canvas" },
                "Text-only tasks never duplicate their title and checklist in a nested zoom reader")
            try await select("task", in: host)
            _ = try await find(host, id: "task-checklist-new")
            try expect(draft.planning.checklist.map(\.text) == ["Original visible next step", "Finished step"]
                && draft.pendingChecklistText == "Uncommitted next step" && draft.comment == "Live task description",
                "Inline planning retains every saved and pending step plus the task description")
            try expect(task.title == "Fictional task title" && task.comment.isEmpty && task.taskPlanning?.checklist.count == 2,
                "Task presentation does not prematurely commit recoverable edits")
        }
        try expect(services.notifications.requests == 0 && services.notifications.additions == 0
            && services.copies.isEmpty && services.openedFolders.isEmpty,
                   "Immediate reading and inspector focus have no clipboard, external-file or notification side effects")
    }

    private static func readableTaskAttachments(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        for kind in [CaptureKind.text, .link] {
            let task = try services.store.createTask(text: "Fictional parent task for \(kind.rawValue)",
                planning: TaskPlanning(checklist: [TaskChecklistItem(text: "Parent-only next step")]))
            let fullText = kind == .text ? "Fictional attached opening paragraph\n\n"
                + String(repeating: "Complete attached source · שלום · 日本語\n", count: 180) + "EXACT FINAL ATTACHED LINE"
                : "https://example.invalid/fictional-attached-reference"
            guard let child = try services.store.capture(text: fullText, parentTask: task).first else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 29)
            }
            let parentBefore = try captureData(task), childBefore = try captureData(child)
            for width in [CGFloat(400), 1_060] {
                try await withFixture(services, capture: task, size: CGSize(width: width, height: 680), factor: 1) { host, window, draft in
                    let source = try await find(host, id: "task-source-text")
                    if kind == .text {
                        let expand = try await revealTaskControl(host, id: "task-source-expand", window: window)
                        try expect(expand.press(), "Long source text provides an explicit complete-reading action")
                        await settle(host)
                    }
                    let strings = nodes(host).map(\.label).joined(separator: "\n")
                    try expect(source.frame.width > 0 && strings.contains(kind == .text ? "EXACT FINAL ATTACHED LINE" : fullText),
                        "Task retains the complete attached \(kind.rawValue) as intrinsic readable content")
                    if kind == .text {
                        let collapse = try await revealTaskControl(host, id: "task-source-expand", window: window)
                        try expect(collapse.press(), "Show less returns a long source to its bounded preview after complete reading")
                        await settle(host)
                    } else {
                        _ = try await find(host, id: "task-source-open-link")
                    }
                    _ = try taskPageScroll(host)
                    try expect(!nodes(host).contains { $0.identifier == "capture-extended-canvas" },
                        "Attached text does not create a nested reader or zoom toolbar")
                    draft.title = "Uncommitted parent title for \(kind.rawValue)"
                    draft.commentComposer = "Unposted parent reply remains owned by its task"
                    try await select("task", in: host)
                    _ = try await find(host, id: "task-checklist-new")
                    try expect(services.state.selectedCapture === task && services.state.selectedDraft === draft
                        && draft.planning.checklist.first?.text == "Parent-only next step",
                        "Inline Plan edits the parent while source attachment content stays intact")
                    _ = try await revealTaskControl(host, id: "task-attachment-card-" + child.id.uuidString, window: window)
                    let open = try await revealTaskControl(host, id: "task-open-attachment-" + child.id.uuidString, window: window)
                    try expect(open.press(), "Readable child remains directly reachable from its attachment card")
                    await settle(host)
                    try expect(services.state.selectedCapture === child && draft.commentComposer == "Unposted parent reply remains owned by its task",
                        "Opening a readable attachment retains its parent's unsaved draft")
                    try render(host, name: "task-attached-\(kind.rawValue)-\(Int(width))", output: output)
                }
            }
            let parentAfter = try captureData(task), childAfter = try captureData(child)
            try expect(parentBefore == parentAfter && childBefore == childAfter,
                "Reading and navigating attachments leaves both committed records untouched")
        }
        try expect(!services.previews.enabled && services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
            "Task attachment reading uses no network, clipboard, external opening or notifications")
    }
    private static func multipleTaskAttachments(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let task = try services.store.createTask(text: "Fictional task with two creatives")
        let first = try await services.store.importData(Services.imageData(), filename: "fictional-first.png", parentTask: task)
        let second = try await services.store.importData(Services.imageData(), filename: "fictional-second.png", parentTask: task)
        let primary = CaptureCardPreviewPolicy.primaryCapture(store: services.store, capture: task)!
        try await withFixture(services, capture: task, size: CGSize(width: 600, height: 820), factor: 1) { host, window, draft in
            let canvas = try await find(host, id: "detail-pane-preview")
            try contained(canvas, in: window.convertToScreen(host.convert(host.bounds, to: nil)), context: "task-media-first-fold")
            try await assertRenderedCreative(host, name: "task-two-attachments", output: output)
            for child in [first, second] {
                _ = try await revealTaskControl(host, id: "task-attachment-card-" + child.id.uuidString, window: window)
                _ = try await find(host, id: "task-open-attachment-" + child.id.uuidString)
            }
            draft.commentComposer = "Parent draft retained while opening a child"
            let child = primary.id == first.id ? second : first
            _ = try await revealTaskControl(host, id: "task-attachment-card-" + child.id.uuidString, window: window)
            let open = try await revealTaskControl(host, id: "task-open-attachment-" + child.id.uuidString, window: window)
            try expect(open.press(), "A secondary image opens directly from its visible attachment card")
            await settle(host)
            try expect(services.state.selectedCapture?.id == child.id
                && draft.commentComposer == "Parent draft retained while opening a child",
                "Opening another attachment keeps the parent draft")
        }
    }
    private static func taskNativeScrollHistory() async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.image(task: true), before = try captureData(capture)
        try await withFixture(services, capture: capture, size: CGSize(width: 400, height: 680), factor: 1,
                              board: true) { host, window, draft in
            draft.commentComposer = "Unposted task history reply"
            for section in ["comments", "reminder", "task"] { try await select(section, in: host) }
            _ = try await revealTaskControl(host, id: "task-checklist-new", window: window)
            let page = try taskPageScroll(host)
            try expect(page.contentView.bounds.minY > 0, "Task history fixture establishes a real nonzero native page position")
            let pending = DetailNavigationDraftSnapshot(draft)
            let originalFrame = try await find(host, id: "task-checklist-new").frame
            try expect(draft.taskPreviewAspect?.aspect == 16.0 / 9.0,
                "Task history retains the decoded image ratio so a placeholder cannot move the returning viewport")
            // Finishing a background thumbnail job must not invalidate layout
            // already resolved from the original. Keep the saved fixture intact.
            let originalPreviewState = capture.previewState
            defer { capture.previewState = originalPreviewState }
            capture.previewState = originalPreviewState == "ready" ? "loading" : "ready"
            await settle(host)
            let expanded = draft.taskDetailExpandedSections
            try expect(Set(["reminder", "task"]).isSubset(of: expanded)
                && !expanded.contains("comments")
                && nodes(host).contains { $0.identifier == "detail-pane-comments" }
                && nodes(host).contains { $0.identifier == "capture-comment-composer" },
                "Task history starts with persistent Comments, its pending composer and independently expanded Reminder and Plan")
            var firstAnchor: NavigationViewportAnchor?
            for pass in 0..<2 {
                if pass == 0 { services.state.showSettings() } else { services.state.forward() }
                await settle(host)
                try expect(services.state.route == .settings, "History leaves the task for Settings through its actual route")
                // History deliberately records on navigation, avoiding a write
                // for every scroll event. Inspect the departing real snapshot.
                guard let anchor = services.state.navigationHistory.entries.last(where: {
                    $0.route == .detail && $0.selectedCaptureID == capture.id
                })?.workspaceViewport else {
                    throw NSError(domain: "CaptureDetailNavigationTests", code: 35,
                        userInfo: [NSLocalizedDescriptionKey: "Leaving a scrolled task must record its real native history anchor"])
                }
                if let firstAnchor {
                    try expect(anchor.itemID == firstAnchor.itemID,
                        "Repeated task navigation retains its original stable section marker")
                } else { firstAnchor = anchor }
                services.state.back(); await settle(host); await settle(host)
                try expect(services.state.selectedCapture === capture && services.state.selectedDraft === draft
                    && draft.taskDetailExpandedSections == expanded && DetailNavigationDraftSnapshot(draft) == pending,
                    "Back restores every expanded task option and the same unfinished draft")
                try expect(nodes(host).contains { $0.identifier == "detail-pane-comments" }
                    && nodes(host).contains { $0.identifier == "capture-comment-composer" },
                    "Back restores the persistent thread and its unfinished comment editor")
                for section in ["reminder", "task"] {
                    let row = try await find(host, id: "detail-section-" + section)
                    let selector = NSSelectorFromString("accessibilityValue")
                    let value = row.object.responds(to: selector) ? row.object.perform(selector)?.takeUnretainedValue() as? String : nil
                    try expect(value?.hasPrefix("Expanded.") == true,
                        "Restored \(section) exposes its actual expanded disclosure state")
                }
                let current = try await find(host, id: "task-checklist-new").frame
                let actualAnchor = WorkspaceZoomScrollAnchors.remember(near: try taskPageScroll(host))
                try expect(actualAnchor?.itemID == anchor.itemID
                    && abs((actualAnchor?.offset ?? .infinity) - anchor.offset) < 2,
                    "Task history restores the actual native anchor offset after asynchronous preview decoding; saved=\(anchor), actual=\(String(describing: actualAnchor))")
                try expect(services.state.workspaceViewport?.itemID == anchor.itemID
                    && abs(current.minY - originalFrame.minY) < 2,
                    "Back/Forward restores the real task scroll anchor and visible checklist position; original=\(originalFrame), current=\(current), anchor=\(anchor), restored=\(String(describing: services.state.workspaceViewport))")
            }
        }
        let after = try captureData(capture)
        try expect(before == after && services.copies.isEmpty && services.openedFolders.isEmpty,
            "Native task navigation history leaves committed content and external actions untouched")
    }
    private static func explicitSectionHistory() throws {
        let services = try Services(); defer { services.close() }
        let first = try services.image(task: true)
        let second = try services.store.createNote(text: "Fictional second capture for section history")
        let firstBefore = try captureData(first), secondBefore = try captureData(second)
        let state = services.state!
        state.openCapture(first.id, focus: "comment")
        let firstDraft = state.selectedDraft!
        firstDraft.commentComposer = "Unposted fictional history reply"
        let commentAnchor = NavigationViewportAnchor(itemID: "capture:" + first.id.uuidString, offset: -57)
        state.workspaceViewport = commentAnchor
        state.openCapture(first.id, focus: "reminder")
        try expect(state.selectedCapture?.id == first.id && state.detailFocus == "reminder"
            && state.workspaceViewport == nil && state.selectedDraft === firstDraft,
                   "Explicit different section focus on the same capture clears its outgoing pane anchor and retains the live draft")
        let reminderAnchor = NavigationViewportAnchor(itemID: "capture:" + first.id.uuidString, offset: -23)
        state.workspaceViewport = reminderAnchor
        state.openCapture(first.id, focus: "reminder")
        try expect(state.workspaceViewport == reminderAnchor,
                   "Repeated explicit focus on the same section retains its current reading position")
        state.openCapture(second.id, focus: "comment")
        try expect(state.workspaceViewport == nil, "Opening a different capture starts with its own destination viewport")
        let secondDraft = state.selectedDraft!
        secondDraft.commentComposer = "Second unposted fictional reply"
        let secondAnchor = NavigationViewportAnchor(itemID: "capture:" + second.id.uuidString, offset: -41)
        state.workspaceViewport = secondAnchor
        state.back()
        try expect(state.route == .detail && state.selectedCapture?.id == first.id && state.detailFocus == "reminder"
            && state.workspaceViewport == reminderAnchor && state.selectedDraft === firstDraft,
                   "Back restores the destination capture's saved section and viewport instead of applying explicit-focus clearing")
        state.forward()
        try expect(state.route == .detail && state.selectedCapture?.id == second.id && state.detailFocus == "comment"
            && state.workspaceViewport == secondAnchor && state.selectedDraft === secondDraft,
                   "Forward restores the other destination's saved section and viewport")
        try expect(firstDraft.commentComposer == "Unposted fictional history reply"
            && secondDraft.commentComposer == "Second unposted fictional reply",
                   "Section deep links and history retain each capture's independent unfinished reply")
        let firstAfter = try captureData(first), secondAfter = try captureData(second)
        try expect(firstAfter == firstBefore && secondAfter == secondBefore && services.copies.isEmpty
            && services.openedFolders.isEmpty && services.notifications.requests == 0 && services.notifications.additions == 0,
                   "Explicit section history changes presentation only, with no committed metadata or external effects")
    }
    private static func boardBudgetAndValidation(output: URL) async throws {
        let services = try Services(); defer { services.close() }
        let capture = try services.image(task: true)
        capture.title = String(repeating: "Fictional capture with a long descriptive task title ", count: 5)
        capture.projectName = String(repeating: "Fictional Northstar Studio ", count: 5)
        services.state.openCapture(capture.id)
        let draft = services.state.selectedDraft!
        draft.planning.priority = .high
        let before = try captureData(capture)
        try await withFixture(services, capture: capture, size: CGSize(width: 380, height: 680), factor: 2, board: true,
                              entryFocus: "capture-preview") { host, window, draft in
            try expect(services.state.workspaceZoom.factor == 2, "Full BoardView fixture uses the real 200% workspace zoom")
            _ = try await find(host, id: "detail-pane-preview")
            _ = try await fixedControls(host, window: window, context: "full-board-380-zoom200-long-title")
            let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
            let pane = try await find(host, id: "detail-pane-preview")
            let title = try await find(host, id: "detail-title")
            let page = try taskPageScroll(host)
            guard let document = page.documentView,
                  let field = nodes(host, includeSubviews: true).compactMap({ $0.object as? NSTextField })
                    .first(where: { $0.accessibilityIdentifier() == "detail-title" }) else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 34)
            }
            try expect(field.stringValue == capture.title,
                "The long task retains its complete title in the native field")
            // The title can exceed this page's height at 200%. Its two ends
            // must be readable through the existing outer scroll, not all at once.
            let titleRect = document.convert(window.convertFromScreen(title.frame), from: nil)
            let edgeHeight = min(32, titleRect.height)
            for y in [titleRect.minY, titleRect.maxY - edgeHeight] {
                let edge = NSRect(x: titleRect.minX, y: y, width: titleRect.width, height: edgeHeight)
                _ = document.scrollToVisible(edge)
                page.reflectScrolledClipView(page.contentView)
                await settle(host)
                let pageViewport = window.convertToScreen(page.contentView.convert(page.contentView.bounds, to: nil))
                let visibleEdge = window.convertToScreen(document.convert(edge, to: nil))
                try expect(pageViewport.insetBy(dx: -1, dy: -1).contains(visibleEdge),
                    "Both ends of the full task title are readable using its single page scroll")
            }
            try expect(field.stringValue == capture.title,
                "Reading the long title preserves its text")
            try expect(pane.frame.height >= 100 && pane.frame.width <= viewport.width,
                "Long task titles keep a useful fitted preview within the narrow page width")
            try await select("details", in: host)
            _ = try await revealTaskControl(host, id: "detail-captured-at", window: window)
            let closeDetails = try await find(host, id: "detail-section-details")
            try expect(closeDetails.press(), "Capture metadata can be collapsed after checking its reachable receipt")
            await settle(host)
            try await select("preview", in: host)
            try render(host, name: "full-board-380-zoom200-long-title", output: output)
            evidence.append(["context": "full-board-380-zoom200-long-title", "width": 380, "height": 680,
                "zoom": 2, "readingPaneHeight": pane.frame.height, "readingPaneFrame": NSStringFromRect(pane.frame)])

            draft.commentComposer = "Unposted reply survives a failed save"
            draft.title = ""
            let invalidTitle = DetailNavigationDraftSnapshot(draft)
            try await select("details", in: host)
            let saveTitle = try await find(host, id: "detail-save")
            try expect(saveTitle.press(), "Save from Details accepts a native activation")
            await settle(host)
            _ = try await find(host, id: "detail-title")
            try expect(draft.hasError && draft.validationIssue == .title && DetailNavigationDraftSnapshot(draft) == invalidTitle,
                       "Invalid title saved from another pane reveals Task and preserves every unfinished field")

            draft.title = "Pending fictional task title"
            draft.planning.plannedDay = "invalid-local-date"
            let invalidPlanning = DetailNavigationDraftSnapshot(draft)
            try await select("comments", in: host)
            let savePlanning = try await find(host, id: "detail-save")
            try expect(savePlanning.press(), "Save invalid task planning from Comments accepts a native activation")
            await settle(host)
            _ = try await find(host, id: "detail-pane-task")
            try expect(draft.hasError && draft.validationIssue == .planning && DetailNavigationDraftSnapshot(draft) == invalidPlanning,
                       "Invalid planning saved from another pane reveals Task and retains the failed draft")

            draft.planning.plannedDay = nil
            draft.reminderEnabled = true; draft.reminderMode = .date
            draft.reminderDate = Date(timeIntervalSince1970: 1_000)
            let invalidReminder = DetailNavigationDraftSnapshot(draft)
            try await select("preview", in: host)
            let saveReminder = try await find(host, id: "detail-save")
            try expect(saveReminder.press(), "Save invalid reminder from Preview accepts a native activation")
            await settle(host)
            _ = try await find(host, id: "detail-pane-reminder")
            try expect(draft.hasError && draft.validationIssue == .reminder && DetailNavigationDraftSnapshot(draft) == invalidReminder,
                       "Invalid reminder saved from another pane reveals Reminder and retains the failed draft")
            _ = try await find(host, id: "detail-save-feedback")
            _ = try await fixedControls(host, window: window, context: "full-board-invalid-reminder-feedback")
        }
        let after = try captureData(capture)
        try expect(after == before && services.copies.isEmpty && services.openedFolders.isEmpty
            && services.notifications.requests == 0 && services.notifications.additions == 0,
                   "Global BoardView rendering and rejected saves preserve committed capture metadata and have no external effects")
    }
    private static func captionTitleEditing() async throws {
        let services = try Services()
        defer { services.close() }
        let capture = try services.image(task: false)
        let originalTitle = capture.title
        let cardMenuID = "capture-more-" + capture.id.uuidString
        let firstTitle = "Client feedback · résumé"
        let finalTitle = "Approved artwork 🎨"
        try await withFixture(services, capture: capture, size: CGSize(width: 750, height: 700),
                              factor: 1, board: true) { host, window, draft in
            @MainActor func openTitleFromCard() async throws {
                try await menuAction(host, trigger: cardMenuID, title: "Edit caption title…", bubbleID: "capture-edit-title-" + capture.id.uuidString)
                try expect(services.state.route == .detail && services.state.selectedCapture?.id == capture.id,
                           "The card's rename action opens its own caption")
            }
            @MainActor func typeTitle(_ text: String) async throws {
                let title = try await find(host, id: "caption-title-input")
                try expect(title.role == "AXTextField" && title.label == "Caption title",
                           "Caption title exposes an accessible editable field")
                let field = nodes(host, includeSubviews: true).compactMap { $0.object as? NSTextField }
                    .first { $0.identifier?.rawValue == "caption-title-input" }
                guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                      editor === field?.currentEditor() else {
                    throw NSError(domain: "CaptureDetailNavigationTests", code: 41,
                                  userInfo: [NSLocalizedDescriptionKey: "The rename action must focus the caption's native field editor"])
                }
                editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                await settle(host)
                try expect(draft.title == text, "Typing updates the caption title draft")
            }
            @MainActor func sendTitleKey(_ characters: String, keyCode: UInt16) async throws {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else {
                        throw NSError(domain: "CaptureDetailNavigationTests", code: 42)
                    }
                    window.sendEvent(event)
                }
                await settle(host)
            }

            services.state.selectWeeklyDay(capture.capturedAt)
            try await openTitleFromCard()
            draft.commentComposer = "An unposted reply"
            try await typeTitle(firstTitle)
            try expect(capture.title == originalTitle, "Typing leaves the committed title intact")
            try await sendTitleKey("\r", keyCode: 36)
            try expect(capture.title == firstTitle && draft.commentComposer == "An unposted reply" && capture.comment.isEmpty,
                       "Return commits only the title and preserves the unposted comment")

            services.state.openWeekly()
            try expect(services.state.setWeeklyDays([capture.capturedAt]), "Week includes the fixture's capture date")
            let weeklyMenu = try await find(host, id: cardMenuID)
            try expect(weeklyMenu.label.contains(firstTitle), "Week uses the new name for the same capture")
            try await openTitleFromCard()
            try await typeTitle("Discard this draft")
            try await sendTitleKey("\u{1b}", keyCode: 53)
            try expect(draft.title == firstTitle && capture.title == firstTitle,
                       "Escape restores the saved title")

            let pencil = try await find(host, id: "caption-title-edit")
            try expect(pencil.press(), "The caption detail pencil accepts activation")
            await settle(host)
            try await typeTitle(finalTitle)
            try expect(window.makeFirstResponder(nil), "The title editor releases focus")
            await settle(host)
            try expect(draft.title == finalTitle && capture.title == firstTitle, "Leaving the field retains the draft")
            let save = try await find(host, id: "detail-save")
            try expect(save.press(), "Save changes accepts the new title after leaving the field")
            await settle(host)
        }
        let reloaded = try CaptureRepository(root: services.root).load()
        try expect(reloaded.count == 1 && reloaded[0].id == capture.id && reloaded[0].title == finalTitle
                   && reloaded[0].originalText == "Fictional immutable source text"
                   && reloaded[0].originalFilename == "fixture.png" && reloaded[0].captureDay == capture.captureDay,
                   "Reopening the archive restores the renamed image caption and its original source")
        print("PASS: Day and Week caption title editing, Return, Escape, Save changes and archive reload")
    }

    /// Presents the same reader content as the secondary windows, inside the
    /// existing non-key fixture, so extended-view navigation never activates Finder.
    private static func bubbleFocusAndReaders(output: URL) async throws {
        let services = try Services()
        defer { services.close() }
        let task = try services.image(task: true)
        let theme = ThemeSettings(defaults: services.defaults, systemDarkMode: false, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        try await withFixture(services, capture: task, size: CGSize(width: 400, height: 600),
                              factor: 1, board: true) { host, window, draft in
            let focusID = "task-focus-duration-" + task.id.uuidString
            let focus = try await find(host, id: focusID)
            try expect(focus.press(), "The Bubble task's focus form opens")
            let preset = try await findLabel(host, label: "45m")
            try expect(preset.press(), "Focus presets are usable in the compact task window")
            await settle(host)
            let start = try await findLabel(host, label: "Start")
            try expect(start.press(), "Starting the chosen focus interval activates the task timer")
            await settle(host)
            try expect(task.taskPlanning?.effortMinutes == 45 && task.taskPlanning?.focusSession?.isRunning == true,
                       "The active task has its chosen 45-minute focus session")
            let pause = try await find(host, id: "task-focus-play-" + task.id.uuidString)
            try expect(pause.press(), "The running focus timer can be paused")
            await settle(host)
            try expect(task.taskPlanning?.focusSession?.isRunning == false, "Pausing reaches the saved focus session")

            try await select("reminder", in: host)
            let remind = try await revealTaskControl(host, id: "reminder-preset-15", window: window)
            try expect(remind.press(), "The 15-minute reminder preset has a reachable target")
            await settle(host)
            try expect(draft.reminderEnabled && draft.reminderMode == .countdown && draft.countdownMinutes == 15,
                       "Reminder presets update the task's editable countdown")
            let save = try await find(host, id: "detail-save")
            try expect(save.press(), "Saving commits the chosen reminder")
            await settle(host)
            try expect(task.reminderAt.map { (850...910).contains($0.timeIntervalSinceNow) } == true,
                       "Saving resolves the exact local countdown for the selected task")

            var extendedCapture: Capture?, extendedDraft: CaptureDraft?
            services.state.onOpenExtendedCapture = { extendedCapture = $0; extendedDraft = $1 }
            try await openBubbleMenu(host, id: "detail-actions-more")
            let extend = try await findLabel(host, label: "Open Extended View")
            try expect(extend.press(), "More opens the extended capture reader")
            await settle(host)
            try expect(extendedCapture === task && extendedDraft === draft,
                       "Extended view opens the same capture and preserves the current draft")
            var closeCount = 0
            window.setContentSize(NSSize(width: 620, height: 520))
            host.rootView = AnyView(CaptureExtendedScreen(state: services.state, capture: task, draft: draft, theme: theme,
                zoomForPrimary: { _ in services.state.captureZoomState(for: task) }, onClose: { closeCount += 1 }))
            await settle(host)
            _ = try await find(host, id: "extended-capture-canvas")
            _ = try await find(host, id: "extended-capture-side-panel")
            let close = try await find(host, id: "extended-close")
            try expect(close.press() && closeCount == 1, "Extended Back delivers exactly one dismissal")
            guard let file = CapturePreviewFileReference.original(store: services.store, capture: task) else {
                throw NSError(domain: "CaptureDetailNavigationTests", code: 83)
            }
            host.rootView = AnyView(TaskMediaFullScreenContent(file: file, kind: .image, onClose: { closeCount += 1 })
                .environment(\.daBinWorkspaceStyle, .bubble))
            await settle(host)
            _ = try await find(host, id: "task-full-screen-reader")
            let fullClose = try await find(host, id: "task-full-screen-close")
            try expect(fullClose.press() && closeCount == 2, "The full-screen attachment reader exposes an accessible Close")
            _ = try render(host, name: "bubble-full-screen-image", output: output)
        }
    }

    private static var checkingBubble: Bool {
        ProcessInfo.processInfo.environment["DABIN_BUBBLE_DETAIL_FLOWS"] == "1"
    }
    private static func run() async throws {
        let repository = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent()
        let output = ProcessInfo.processInfo.environment["DABIN_CAPTURE_DETAIL_NAVIGATION_QA_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? repository.appendingPathComponent("docs/qa/preview-first-2026-10-16/navigation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if checkingBubble {
            try await bubbleFocusAndReaders(output: output)
            try await captionTitleEditing()
            try await actionsAndConditionalSections()
            try await completeReadingAndTaskContent()
            try await boardBudgetAndValidation(output: output)
            try await shortTaskDeepLinks(output: output)
            try await shortTaskCommentPosting(output: output)
            try await persistenceAndRoutes(output: output)
            try await taskDisclosureDrafts()
            try await readableTaskAttachments(output: output)
            try await multipleTaskAttachments(output: output)
            try await taskNativeScrollHistory()
            print("PASS: \(checks) Bubble detail editing, attachments, draft and navigation assertions.")
            return
        }
        try await captionTitleEditing()
        try await boardBudgetAndValidation(output: output)
        try await layoutMatrix(output: output)
        try await nonTaskLayoutRemainsResponsive(output: output)
        try await shortTaskDeepLinks(output: output)
        try await shortTaskCommentPosting(output: output)
        try await persistenceAndRoutes(output: output)
        try await taskDisclosureDrafts()
        try await actionsAndConditionalSections()
        try await completeReadingAndTaskContent()
        try await readableTaskAttachments(output: output)
        try await multipleTaskAttachments(output: output)
        try explicitSectionHistory()
        try await taskNativeScrollHistory()
        let report: [String: Any] = ["suite": "CaptureDetailNavigationTests", "checks": checks, "fixtures": evidence,
            "privacy": "Synthetic metadata, private preferences, own-process accessibility and native menu-item actions; no personal archive, general clipboard, Finder, external app or notification permission access."]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("native-navigation-report.json"))
        print("PASS: \(checks) capture-detail navigation, fixed-control, draft-resumption and action checks; renders: \(output.path)")
    }
}
