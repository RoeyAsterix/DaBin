import AppKit
import ApplicationServices
import SwiftUI

private actor DiscoveryFixture {
    private(set) var scans = 0
    private(set) var recommendations = 0
    private(set) var classifications = 0

    func scan() -> [AIToolDiscoveryResult] {
        scans += 1
        guard scans == 1 else { return [] }
        let fixture = URL(fileURLWithPath: "/Demo Studio", isDirectory: true)
        return [
            .init(id: .codex, applicationURL: nil, folderURL: fixture.appendingPathComponent("sessions")),
            .init(id: .claude, applicationURL: fixture.appendingPathComponent("Claude.app"), folderURL: nil),
            .init(id: .cursor, applicationURL: fixture.appendingPathComponent("Cursor.app"), folderURL: nil)
        ]
    }
    func identifyAdditional() -> [AIToolDiscoveryResult] {
        classifications += 1
        guard let tool = AIToolProvider.discoveredApp(bundleIdentifier: "com.example.aurorastudio", name: "Aurora Studio") else { return [] }
        return [.init(id: tool, applicationURL: URL(fileURLWithPath: "/Demo Studio/Aurora Studio.app"), folderURL: nil)]
    }
    func recommend(_ results: [AIToolDiscoveryResult]) -> AIToolProvider? {
        recommendations += 1
        return results.first { $0.folderURL != nil }?.id
    }
}

@MainActor private final class SettingsFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private struct SettingsFixtureReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor private final class SettingsFixtureActions: WorkspaceWindowSizing {
    var quit = 0
    var tutorial = 0
    var currentWorkspaceSize = CGSize(width: 940, height: 750)
    var defaultWorkspaceSize: CGSize?
    func setDefaultWorkspaceSize(_ size: CGSize) -> CGSize? {
        defaultWorkspaceSize = size
        return size
    }
    func clearDefaultWorkspaceSize() { defaultWorkspaceSize = nil }
}

@MainActor private final class SettingsFixtureMenuTracking {
    weak var window: NSWindow?
    private let deadline = ProcessInfo.processInfo.systemUptime + 2
    var menus: [NSMenu] = []
    var ended = Set<ObjectIdentifier>()
    var timedOut = false
    init(window: NSWindow) { self.window = window }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        if let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            NSApp.postEvent(escape, atStart: true)
        }
    }
}

@main @MainActor private final class AIToolsSettingsUITests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared, delegate = AIToolsSettingsUITests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                if ProcessInfo.processInfo.environment["DABIN_SETTINGS_SHORT_QA_ONLY"] == "1" {
                    try await Self.run(width: 960, textSize: .extraLarge, height: 430, navigationOnly: true)
                } else {
                    for width in [380, 400, 580, 740, 960] { try await Self.run(width: width) }
                    try await Self.run(width: 380, textSize: .extraLarge)
                    try await Self.run(width: 960, textSize: .extraLarge)
                    try await Self.run(width: 960, height: 430, navigationOnly: true)
                    for width in [380, 960] {
                        try await Self.run(width: width, textSize: .extraLarge, height: 430, navigationOnly: true)
                    }
                }
                result = 0
                print("PASS: default AI Tools, accessible section navigation and AI connection controls at 380–960pt, including 140% text")
                print("COMPLETE: AIToolsSettingsUITests finished every fixture and cleanup")
            } catch { fputs("AI Tools Settings QA: \(error.localizedDescription)\n", stderr) }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// SwiftUI can return Objective-C accessibility proxies instead of NSViews.
    private static func screenFrame(of element: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard element.responds(to: selector) else { return .zero }
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(element.method(for: selector), to: Frame.self)(element, selector)
    }

    private static func text(_ selectorName: String, of element: NSObject) -> String? {
        let selector = NSSelectorFromString(selectorName)
        guard element.responds(to: selector),
              let value = element.perform(selector)?.takeUnretainedValue() else { return nil }
        return (value as? String) ?? (value as? NSAttributedString)?.string
    }

    private static func tabFrames(selected: SettingsCategory, viewport: NSRect,
                                  textSize: DaBinTextSize, nodes: (String) -> [NSObject]) throws -> [SettingsCategory: NSRect] {
        func label(_ node: NSObject) -> String? { text("accessibilityLabel", of: node) ?? text("accessibilityTitle", of: node) }
        guard nodes("settings-categories").contains(where: { label($0) == "Settings sections" }) else {
            throw Failure("Missing accessible Settings sections navigation group")
        }
        var frames: [SettingsCategory: NSRect] = [:]
        for category in SettingsCategory.allCases {
            let desiredValue = category == selected ? "Selected" : "Not selected"
            guard let tab = nodes("settings-tab-" + category.rawValue).first(where: {
                label($0) == category.title && text("accessibilityValue", of: $0) == desiredValue &&
                    $0.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            }) else { throw Failure("Missing labeled, pressable \(category.title) tab reporting \(desiredValue)") }
            let frame = screenFrame(of: tab)
            guard frame.width >= 32, frame.height >= 32, viewport.insetBy(dx: -1, dy: -1).contains(frame) else {
                throw Failure("\(category.title) is clipped or too small: \(frame), viewport \(viewport)")
            }
            guard !frames.values.contains(where: { $0.insetBy(dx: 0.5, dy: 0.5).intersects(frame) }) else {
                throw Failure("The \(category.title) target overlaps another Settings section")
            }
            frames[category] = frame
        }
        let sidebar = Set(frames.values.map { Int($0.midY.rounded()) }).count == SettingsCategory.allCases.count
        if sidebar {
            for category in SettingsCategory.allCases {
                guard let frame = frames[category] else { throw Failure("Missing section frame") }
                let titleWidth = (category.title as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: textSize.points(12), weight: .semibold)
                ]).width
                // Full names must fit beside the icon, insets and selected
                // indicator, plus a16pt legibility allowance. The first72pt
                // probe was insufficient despite the captured truncation.
                guard frame.width >= titleWidth + 88 else {
                    throw Failure("Sidebar truncates \(category.title) at\(textSize.rawValue)%: target=\(frame.width), full native title=\(titleWidth)")
                }
            }
        }
        return frames
    }

    private static func run(width: Int, textSize: DaBinTextSize = .standard,
                            height: Int = 730, navigationOnly: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-AITools-" + UUID().uuidString)
        let suite = "DaBin.AITools.QA." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("Could not open isolated settings") }
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: LocalAssistancePreference.enabledKey)
        let environment = ProcessInfo.processInfo.environment
        let style = environment["DABIN_QA_WORKSPACE_STYLE"].flatMap(WorkspaceStyle.init(rawValue:)) ?? .orbit
        let dark = environment["DABIN_QA_COLOR_SCHEME"].map { $0 == "dark" } ?? (width > 400)
        defaults.set(style.rawValue, forKey: ThemeSettings.workspaceStyleKey)
        defaults.set(textSize.rawValue, forKey: ThemeSettings.textSizeKey)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Discovery accessed the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: SettingsFixtureReminders()),
            autoCapture: auto, captureClipboard: CaptureClipboardService { _ in false },
            workspaceZoom: WorkspaceZoomSettings(defaults: defaults), aiWorkSync: sync, folderOpener: { _ in false })
        let actions = SettingsFixtureActions()
        state.workspaceWindowSizing = actions
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        let fixture = DiscoveryFixture()
        let source = AIToolSettingsDiscovery(scan: { await fixture.scan() }, recommend: { await fixture.recommend($0) },
            identifyAdditional: { _ in await fixture.identifyAdditional() })
        let theme = ThemeSettings(defaults: defaults, offersBubbleStyle: true)
        theme.setDarkMode(dark)
        theme.setTextSize(textSize)
        guard theme.textSize == textSize else { throw Failure("Fixture did not apply the requested text size") }
        guard theme.workspaceStyle == style else { throw Failure("Fixture did not apply the requested style") }
        let view = SettingsScreen(state: state, theme: theme, quitApplication: { actions.quit += 1 },
            runTutorial: { actions.tutorial += 1 }, aiToolDiscovery: source, mcpConfigurationDefaults: defaults)
            .background(Palette.background)
            .environment(\.daBinWorkspaceStyle, style).environment(\.daBinAccent, theme.accent)
            .daBinBubbleMenuHost().defaultAppStorage(defaults)
            .preferredColorScheme(dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let size = NSSize(width: width, height: height)
        var rect = NSRect(origin: NSPoint(x: -20000, y: -20000), size: size)
        let builtinOnly = ProcessInfo.processInfo.environment["DABIN_QA_DISPLAY"] == "builtin"
        if builtinOnly {
            guard let screen = NSScreen.screens.first(where: {
                guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayIsBuiltin(id.uint32Value) != 0
            }) else { throw Failure("Built-in display unavailable") }
            guard size.width < screen.visibleFrame.width, size.height < screen.visibleFrame.height else { throw Failure("Fixture exceeds screen") }
            rect.origin = .init(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2)
        }
        let window = SettingsFixtureWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        print("THEME: \(style.rawValue) \(dark ? "dark" : "light") at \(width)pt, \(textSize.rawValue)%")
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.contentView = host
        window.setFrame(rect, display: true)
        window.orderFront(nil)
        if builtinOnly {
            guard let screen = window.screen, screen.visibleFrame.contains(window.frame),
                  let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(id.uint32Value) != 0 else { throw Failure("Fixture escaped the built-in display") }
            print("BUILT-IN: \(width)pt · \(screen.localizedName)")
        }
        _ = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows).rawValue
        }.value

        func verticalScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.bounds.height > scroll.contentView.bounds.height + 1 { return scroll }
            return view.subviews.lazy.compactMap { verticalScroll(in: $0) }.first
        }
        func nodes(_ id: String) -> [NSObject] {
            var found: [NSObject] = [], seen = Set<ObjectIdentifier>()
            func visit(_ object: NSObject) {
                guard seen.insert(ObjectIdentifier(object)).inserted else { return }
                func get(_ key: String) -> Any? {
                    let selector = NSSelectorFromString(key)
                    return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
                }
                if get("accessibilityIdentifier") as? String == id { found.append(object) }
                for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                    (get(key) as? [NSObject])?.forEach(visit)
                }
                if let view = object as? NSView { view.subviews.forEach(visit) }
            }
            visit(host)
            for case let child as NSObject in NSAccessibility.unignoredChildren(from: [host]) { visit(child) }
            return found
        }
        func wait(_ message: String, _ predicate: () -> Bool) async throws {
            for _ in 0..<70 {
                host.layoutSubtreeIfNeeded()
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            if let output = ProcessInfo.processInfo.environment["DABIN_AI_TOOLS_QA_OUTPUT"] {
                let folder = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: image)
                    try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("failure-\(width).png"))
                }
            }
            let diagnostic = ["ai-tool-choose-cursor", "ai-tool-import-once-cursor", "ai-tool-preview-file-cursor-outline.md"]
                .map { id in id + ": " + nodes(id).map { "\(text("accessibilityLabel", of: $0) ?? text("accessibilityTitle", of: $0) ?? "") \(screenFrame(of: $0))" }.joined(separator: " | ") }
                .joined(separator: "; ")
            throw Failure("\(width)pt: \(message); host=\(host.bounds); \(diagnostic)")
        }
        func press(_ id: String) async throws {
            // Lazy source/theme tiles outside the clip are not AX elements.
            // Search the finite reading pane with real scroll positions before
            // requiring the control, just as the Appearance fixture does.
            if nodes(id).isEmpty, !id.hasPrefix("settings-tab-"), !id.contains("-choice-"),
               let scroll = verticalScroll(in: host), let document = scroll.documentView {
                let maximum = max(0, document.bounds.height - scroll.contentSize.height)
                let stride = max(100, scroll.contentSize.height * 0.55)
                for step in 0..<16 {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: min(maximum, CGFloat(step) * stride)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(40))
                    if !nodes(id).isEmpty { break }
                }
            }
            try await wait("Missing action " + id) { !nodes(id).isEmpty }
            // Anchored menus need an actual visible button. Reposition the
            // reading pane before pressing; never AX-click an offscreen anchor.
            if !id.hasPrefix("settings-tab-"), !id.contains("-choice-"),
               let element = nodes(id).first(where: { !screenFrame(of: $0).isEmpty }),
               let scroll = verticalScroll(in: host), let document = scroll.documentView {
                let target = document.convert(window.convertFromScreen(screenFrame(of: element)), from: nil)
                document.scrollToVisible(target.insetBy(dx: 0, dy: -18))
                scroll.reflectScrolledClipView(scroll.contentView)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(40))
            }
            try await wait("Missing action " + id) {
                for item in nodes(id) {
                    if let toggle = item as? NSSwitch { toggle.performClick(nil); return true }
                    let selector = NSSelectorFromString("accessibilityPerformPress")
                    if item.responds(to: selector) {
                        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
                        if unsafeBitCast(item.method(for: selector), to: Press.self)(item, selector) { return true }
                    }
                }
                return false
            }
        }
        func chooseMenu(_ trigger: String, choice: String, nativeTitle: String) async throws {
            if style.usesRoundedSurfaces {
                try await press(trigger)
                try await press(choice)
                return
            }
            // Use the same bounded real-NSMenu strategy as HeaderInteractionTests.
            // Cancel tracking, then invoke that menu item's own binding action.
            let tracking = SettingsFixtureMenuTracking(window: window)
            let center = NotificationCenter.default
            let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated {
                    if !tracking.menus.contains(where: { $0 === menu }) { tracking.menus.append(menu) }
                }
            }
            let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated { _ = tracking.ended.insert(ObjectIdentifier(menu)) }
            }
            let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { tracking.cancel() } }
            RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .eventTracking)
            defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
            try await press(trigger)
            for _ in 0..<60 where !tracking.menus.contains(where: {
                $0.item(withTitle: nativeTitle) != nil && tracking.ended.contains(ObjectIdentifier($0))
            }) { try await Task.sleep(for: .milliseconds(20)) }
            guard let menu = tracking.menus.first(where: { $0.item(withTitle: nativeTitle) != nil }),
                  let item = menu.item(withTitle: nativeTitle), !tracking.timedOut,
                  tracking.ended.contains(ObjectIdentifier(menu)), item.isEnabled, !item.isHidden, item.action != nil else {
                throw Failure("Missing enabled native picker binding for " + nativeTitle + "; menus=" + tracking.menus.map { $0.items.map(\.title).joined(separator: ",") }.joined(separator: " | "))
            }
            menu.performActionForItem(at: menu.index(of: item))
            try await Task.sleep(for: .milliseconds(50))
        }
        func snapshot(_ name: String) async throws {
            guard let output = ProcessInfo.processInfo.environment["DABIN_AI_TOOLS_QA_OUTPUT"] else { return }
            // Capture the final selected state, after the existing140ms
            // navigation animation has actually had a run-loop turn.
            try await Task.sleep(for: .milliseconds(180))
            host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("Cannot render AI Tools") }
            host.cacheDisplay(in: host.bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:]) else { throw Failure("Cannot encode AI Tools") }
            try png.write(to: folder.appendingPathComponent(name + ".png"))
        }
        try await wait("Settings did not open directly to AI Tools") { !nodes("settings-content-aiTools").isEmpty }
        let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
        if navigationOnly { try await snapshot("short-settings-initial-\(width)x\(height)-\(textSize.rawValue)pct") }
        for id in ["settings-title", "settings-back"] {
            guard let element = nodes(id).first else { throw Failure("Missing persistent Settings header control: " + id) }
            let frame = screenFrame(of: element)
            guard frame.width >= 20, frame.height >= 20, viewport.insetBy(dx: -1, dy: -1).contains(frame) else {
                throw Failure("Persistent Settings header control is clipped: " + id + " " + String(describing: frame))
            }
        }
        let initialTabs = try tabFrames(selected: .aiTools, viewport: viewport, textSize: textSize, nodes: nodes)
        let rowBands = initialTabs.values.reduce(into: [CGFloat]()) { bands, frame in
            if !bands.contains(where: { abs($0 - frame.midY) < 2 }) { bands.append(frame.midY) }
        }
        guard let first = initialTabs[.aiTools], let top = rowBands.max(),
              abs(first.midY - top) < 2,
              initialTabs.values.filter({ abs($0.midY - top) < 2 }).allSatisfy({ $0.minX >= first.minX - 1 }) else {
            throw Failure("AI Tools must be the leading item on the first row")
        }
        if textSize == .standard, height == 730, (width <= 400 && rowBands.count != 2) || (width >= 860 && rowBands.count != 7) {
            throw Failure("Unexpected Settings navigation height at \(width)pt: \(rowBands.count) rows")
        }
        print("Settings navigation: \(width)pt at \(textSize.rawValue)% text, \(rowBands.count) rows, seven distinct visible targets")
        if navigationOnly {
            guard rowBands.count <= 3 else { throw Failure("Short window must keep every Settings section reachable in compact rows") }
            for category in SettingsCategory.allCases {
                try await press("settings-tab-" + category.rawValue)
                try await wait("Short window did not open " + category.title) { !nodes("settings-content-" + category.rawValue).isEmpty }
                _ = try tabFrames(selected: category, viewport: viewport, textSize: textSize, nodes: nodes)
                try await snapshot("short-settings-\(category.rawValue)-\(width)x\(height)-\(textSize.rawValue)pct")
            }
            print("PASS short window \(width)x\(height) at\(textSize.rawValue)%: all7 sections visible, pressable and retain selected content")
            return
        }
        func choose(_ providerID: String) async throws {
            let button = "ai-tool-choose-" + providerID
            if nodes(button).isEmpty { try await press("ai-tools-toggle-catalog") }
            try await press(button)
        }
        for id in ["ai-work-connect-codex", "ai-tool-status-codex", "ai-tool-folder-codex",
                   "local-assistance-enabled", "ai-tools-voice-models", "settings-nitty-gritty-mode"] {
            try await wait("Missing " + id) { !nodes(id).isEmpty }
        }
        if width >= 740 {
            try await wait("Wide Settings did not place setup beside the tool directory") {
                guard let tool = nodes("ai-tool-choose-codex").first,
                      let connect = nodes("ai-work-connect-codex").first else { return false }
                return screenFrame(of: connect).minX > screenFrame(of: tool).maxX + 6
            }
        }
        guard await fixture.scans == 1, await fixture.recommendations == 0, await fixture.classifications == 0,
              nodes("ai-tool-suggestion-codex").isEmpty, nodes("ai-work-import-claude").isEmpty,
              sync.connection == nil, store.captures.isEmpty, window.attachedSheet == nil else {
            throw Failure("Discovery changed consent or expanded a second setup")
        }
        try await choose("claude")
        try await wait("Claude did not show its import control") { !nodes("ai-work-import-claude").isEmpty && nodes("ai-work-connect-codex").isEmpty }
        try await press("settings-tab-privacy")
        try await press("settings-tab-aiTools")
        try await wait("Returning reset the selected tool") { !nodes("ai-work-import-claude").isEmpty }
        guard await fixture.scans == 1 else { throw Failure("Returning immediately rescanned the file system") }
        try await choose("chatgpt")
        try await wait("Web-only ChatGPT missing its manual connection") { !nodes("ai-tool-connect-folder-chatgpt").isEmpty }
        try await choose("codex")
        try await press("local-assistance-enabled")
        try await wait("Opt-in did not enable the recommendation") { !nodes("ai-tool-suggestion-codex").isEmpty }
        let scaleSuffix = textSize == .standard ? "" : "-\(textSize.rawValue)pct"
        try await snapshot("ai-tools-\(width)" + scaleSuffix)
        try await choose("app:com.example.aurorastudio")
        try await wait("Model-discovered app could not be connected") {
            !nodes("ai-tool-connect-folder-app:com.example.aurorastudio").isEmpty
        }
        if width == 400 { try await snapshot("additional-tool-400") }
        try await press("local-assistance-enabled")
        try await wait("Opt-out left a recommendation visible") { nodes("ai-tool-suggestion-codex").isEmpty && nodes("ai-tool-connect-folder-app:com.example.aurorastudio").isEmpty }
        try await choose("cursor")
        var expectedImports = 0
        // Simulate the bookmark returned for an explicitly chosen, fictional export directory.
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("Mock-exports-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: exports) }
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try sync.exportFolders.connect(exports, to: .cursor)
        try await wait("Connected tool did not offer imports") { !nodes("ai-tool-import-files-cursor").isEmpty }
        if width == 400 {
            try state.workspace.createProject(name: "Editorial", colorHex: "112233")
            try state.workspace.createProject(name: "Research", colorHex: "445566")
            state.libraryProject = "Editorial"
            try Data("first export".utf8).write(to: exports.appendingPathComponent("outline.md"))
            try Data("private fixture".utf8).write(to: exports.appendingPathComponent("auth.json"))
            for number in 1...6 {
                try Data("Fictional report \(number)".utf8).write(to: exports.appendingPathComponent("report-\(number).txt"))
            }
            try await press("ai-tool-preview-cursor")
            try await wait("Preview did not show eligible export") { !nodes("ai-tool-preview-file-cursor-outline.md").isEmpty }
            guard nodes("ai-tool-preview-file-cursor-auth.json").isEmpty, store.captures.isEmpty else {
                throw Failure("Preview included protected metadata or imported without confirmation")
            }
            try await press("ai-tool-files-next-cursor")
            try await wait("Preview appended rows instead of showing the next bounded page") {
                nodes("ai-tool-preview-file-cursor-outline.md").isEmpty && !nodes("ai-tool-preview-file-cursor-report-6.txt").isEmpty
            }
            try await press("ai-tool-select-page-cursor")
            try FileManager.default.removeItem(at: exports.appendingPathComponent("report-6.txt"))
            try await press("ai-tool-refresh-preview-cursor")
            try await wait("Refresh did not remove the missing file or lost the active page") {
                nodes("ai-tool-preview-file-cursor-report-6.txt").isEmpty && !nodes("ai-tool-preview-file-cursor-report-5.txt").isEmpty
            }
            try await press("ai-tool-close-preview-cursor")
            try await wait("Closing preview changed the archive or started watching") {
                nodes("ai-tool-preview-file-cursor-outline.md").isEmpty && store.captures.isEmpty && sync.exportWatch.project(for: .cursor) == nil
            }
            try await press("ai-tool-preview-cursor")
            try await press("ai-tool-preview-file-cursor-outline.md")
            // Crossing the responsive breakpoint must preserve the live preview
            // and selected files, rather than recreating an importer with defaults.
            for resizedWidth in [960, 400] {
                window.setContentSize(NSSize(width: resizedWidth, height: Int(size.height)))
                try await wait("Resizing lost the export preview selection") {
                    // The source tile is lazy and can be unmounted after the
                    // selected file is revealed. The directory's permanent
                    // search field gives the same actual column geometry.
                    guard let tool = nodes("ai-tools-find-provider").first,
                          let button = nodes("ai-tool-import-once-cursor").first,
                          (text("accessibilityLabel", of: button) ?? text("accessibilityTitle", of: button) ?? "").contains("(1)")
                    else { return false }
                    let actionX = screenFrame(of: button).minX, toolEnd = screenFrame(of: tool).maxX
                    return resizedWidth >= 740 ? actionX > toolEnd + 6 : actionX < toolEnd
                }
            }
            try await chooseMenu("ai-tool-watch-project-cursor", choice: DaBinMenuHeading.fileProject.rawValue + "-choice-Research", nativeTitle: "Research")
            try await press("ai-tool-import-once-cursor")
            try await wait("Import did not respect the chosen project") {
                store.captures.count == 1 && store.captures.first?.projectName == "Research"
            }
            try await press("ai-tool-watch-cursor")
            try await wait("Watch control did not persist the destination") {
                sync.exportWatch.project(for: .cursor) == "Research" && !nodes("ai-tool-stop-watch-cursor").isEmpty
            }
            try await press("ai-tool-stop-watch-cursor")
            try await wait("Stop watching retained a watch") { sync.exportWatch.project(for: .cursor) == nil }
            expectedImports = 1
            // These two hosts deliberately declare the same local alias. The saved Codex
            // receipt is evidence only for its original project and source.
            let config = exports.appendingPathComponent("mcp.json")
            var servers: [String: [String: Any]] = ["fixtureDocs": ["url": "https://learn.microsoft.com/api/mcp"],
                                                     "fixtureOff": ["enabled": false]]
            for number in 0..<12 { servers["other-" + String(number)] = [:] }
            try JSONSerialization.data(withJSONObject: ["mcpServers": servers]).write(to: config)
            let cursorConfig = try MCPConfigurationAccess.makeLink(host: .cursor, selected: config, id: UUID())
            let codexConfigURL = exports.appendingPathComponent("config.toml")
            try Data("[mcp_servers.fixtureDocs]\ncommand = 'fictional'\n".utf8).write(to: codexConfigURL)
            let codexConfig = try MCPConfigurationAccess.makeLink(host: .codex, selected: codexConfigURL, id: UUID())
            try MCPConfigurationAccess.save([cursorConfig, codexConfig], to: defaults)
            let fields: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": "/fixture/editorial",
                "threadID": "editorial-proof", "threadTitle": "Proof delivery", "turnID": "print-proof",
                "occurredAt": "2026-11-17T10:00:00.123Z", "prompt": "Check the print proof",
                "mcpServers": ["fixtureDocs"], "outputs": []]
            let receipt = try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: fields))
            let imported = try await store.importAIWork(receipt, projectName: "Editorial")
            guard let exchange = imported.first else { throw Failure("Missing fictional MCP receipt") }
            var later = fields
            later["turnID"] = "release-proof"
            later["prompt"] = "Export the final proof"
            later["occurredAt"] = "2026-11-18T10:00:00Z"
            let second = try await store.importAIWork(AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: later)), projectName: "Editorial")
            guard let latest = second.first else { throw Failure("Missing second exchange") }
            expectedImports += imported.count + second.count
            try await press("ai-tools-mcp-connections")
            try await wait("Server directory rendered the entire configuration or lost search") {
                !nodes("mcp-find-server").isEmpty && nodes("mcp-review-cursor-other-9").isEmpty &&
                    !nodes("mcp-more-" + cursorConfig.id.uuidString).isEmpty
            }
            try await press("mcp-more-" + cursorConfig.id.uuidString)
            try await wait("More servers failed to expose the remaining declarations") { !nodes("mcp-review-cursor-other-9").isEmpty }
            try await press("mcp-review-cursor-fixtureOff")
            try await wait("Disabled configuration offered an active connection") {
                !nodes("mcp-disabled").isEmpty && nodes("mcp-list-tools").isEmpty
            }
            try await press("mcp-close-review")
            try await press("mcp-review-cursor-fixtureDocs")
            try await wait("Matching names were attributed to the wrong host") {
                !nodes("mcp-matching-name").isEmpty && nodes("mcp-recorded-use").isEmpty && !nodes("mcp-list-tools").isEmpty
            }
            try await press("mcp-close-review")
            try await press("mcp-review-codex-fixtureDocs")
            try await wait("Missing the Codex project's recorded use") { !nodes("mcp-recorded-use").isEmpty }
            // The production menu is anchored to the button's visible frame.
            guard let element = nodes("mcp-review-project").first(where: { !screenFrame(of: $0).isEmpty }),
                  let scroll = verticalScroll(in: host),
                  let document = scroll.documentView else { throw Failure("Missing MCP review viewport") }
            let target = document.convert(window.convertFromScreen(screenFrame(of: element)), from: nil)
            document.scrollToVisible(target.insetBy(dx: 0, dy: -85))
            try await Task.sleep(for: .milliseconds(120))
            try await chooseMenu("mcp-review-project", choice: DaBinMenuHeading.projectChoice.rawValue + "-choice-" + String(describing: Optional("Research")), nativeTitle: "Research")
            try await wait("MCP review leaked an exchange from another project") {
                !nodes("mcp-no-recorded-use").isEmpty && nodes("mcp-open-exchange").isEmpty
            }
            try await chooseMenu("mcp-review-project", choice: DaBinMenuHeading.projectChoice.rawValue + "-choice-" + String(describing: Optional("Editorial")), nativeTitle: "Editorial")
            try await press("mcp-open-exchange-" + exchange.id.uuidString)
            try await wait("MCP link opened a different earlier exchange") { state.aiWorkThreadCaptureID == exchange.id }
            state.closeAIWorkThread()
            try await press("mcp-review-codex-fixtureDocs")
            try await press("mcp-open-exchange")
            try await wait("MCP primary link opened a different latest exchange") { state.aiWorkThreadCaptureID == latest.id }
            state.closeAIWorkThread()
            try await press("mcp-forget-" + cursorConfig.id.uuidString)
            try await wait("Forget retained the folder authority or removed the other host") {
                nodes("mcp-review-cursor-fixtureDocs").isEmpty && !nodes("mcp-review-codex-fixtureDocs").isEmpty &&
                    MCPConfigurationAccess.load(from: defaults).map(\.id) == [codexConfig.id]
            }
            print("PASS native MCP server pagination, disabled configuration, cross-host alias, project scope, exact earlier and latest exchanges and Forget")
        }
        // The MCP fixtures finish further down the scroll view. Return to the
        // picker as a user would so its lazy grid can materialize the buttons.
        if let header = nodes("ai-tools-refresh").first(where: { !screenFrame(of: $0).isEmpty }),
           let scroll = verticalScroll(in: host), let document = scroll.documentView {
            let target = document.convert(window.convertFromScreen(screenFrame(of: header)), from: nil)
            document.scrollToVisible(target.insetBy(dx: 0, dy: -120))
            try await Task.sleep(for: .milliseconds(120))
        }
        try await press("ai-tools-refresh")
        try await choose("codex")
        try await wait("Refresh left a stale Codex suggestion") { nodes("ai-tool-folder-codex").isEmpty }
        try await choose("cursor")
        try await wait("Refresh hid a still-connected tool") { !nodes("ai-tool-disconnect-cursor").isEmpty }
        try await press("ai-tool-disconnect-cursor")
        try await wait("Disconnected manual source still reported a link") { nodes("ai-tool-status-cursor").isEmpty && !nodes("ai-tool-connect-folder-cursor").isEmpty }
        guard !sync.exportFolders.isConnected(.cursor) else { throw Failure("Disconnect did not revoke the bookmark") }
        try await press("settings-tab-privacy")
        try await wait("AI controls still mounted in Privacy") { nodes("ai-work-settings").isEmpty && nodes("local-assistance-enabled").isEmpty }
        guard await fixture.scans == 2, await fixture.recommendations == 0, await fixture.classifications == 1, sync.connection == nil, store.captures.count == expectedImports else {
            throw Failure("Refreshing or switching tabs changed the archive, model opt-out, or connections")
        }
        for category in SettingsCategory.allCases where category != .aiTools {
            try await press("settings-tab-" + category.rawValue)
            try await wait("Did not show \(category.title)") { !nodes("settings-content-" + category.rawValue).isEmpty }
            _ = try tabFrames(selected: category, viewport: viewport, textSize: textSize, nodes: nodes)
            try await wait("Missing section heading") { !nodes("settings-page-title").isEmpty }
            if width == 380 || width == 960 { try await snapshot("settings-" + category.rawValue + "-\(width)" + scaleSuffix) }
            guard nodes("settings-content-aiTools").isEmpty else { throw Failure("AI Tools remained mounted in \(category.title)") }
            if category == .appearance {
                try await press("settings-workspace-size-use-current")
                guard actions.defaultWorkspaceSize == actions.currentWorkspaceSize else { throw Failure("Workspace size action lost its setting") }
                try await press("settings-workspace-size-reset")
                guard actions.defaultWorkspaceSize == nil else { throw Failure("Reset did not clear the default workspace size") }
            }
            if category == .access {
                for (id, read) in [
                    ("settings-enable-zoom", { state.workspaceZoom.isZoomEnabled }),
                    ("settings-workspace-zoom", { state.workspaceZoom.isEnabled }),
                    ("settings-workspace-resize", { state.workspaceZoom.resizeWindowWithZoom }),
                    ("settings-trackpad-navigation", { state.workspaceZoom.trackpadNavigationEnabled })
                ] {
                    let before = read()
                    try await press(id)
                    guard read() != before else { throw Failure("Native setting did not change: " + id) }
                    try await press(id)
                    guard read() == before else { throw Failure("Native setting did not restore: " + id) }
                }
                try await press("settings-run-tutorial")
                try await press("settings-quit-dabin")
                guard actions.tutorial == 1, actions.quit == 1 else { throw Failure("Tutorial or Quit lost its native action") }
            }
        }
        if width == 740 {
            try await press("settings-tab-appearance")
            for newWidth in [960, 380, width] {
                window.setContentSize(NSSize(width: CGFloat(newWidth), height: size.height))
                try await wait("Resize lost the active Appearance section") {
                    abs(host.bounds.width - CGFloat(newWidth)) < 1 && !nodes("settings-content-appearance").isEmpty
                }
                let resizedViewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                _ = try tabFrames(selected: .appearance, viewport: resizedViewport, textSize: textSize, nodes: nodes)
                if builtinOnly, window.screen?.visibleFrame.contains(window.frame) != true {
                    throw Failure("Resized fixture escaped the built-in display")
                }
            }
        }
    }
}
