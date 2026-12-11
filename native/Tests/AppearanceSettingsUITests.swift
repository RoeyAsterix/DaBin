import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class AppearanceFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@MainActor private struct AppearanceFixtureContent: View {
    @ObservedObject var theme: ThemeSettings
    var body: some View {
        ScrollView {
            AppearanceSettingsView(theme: theme)
                .padding(theme.workspaceStyle.usesRoundedSurfaces ? 8 : 18)
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 18)
                .frame(maxWidth: 680).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.background)
        .environment(\.daBinAccent, theme.accent)
        .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
        .preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
        .daBinTextSize(theme.textSize)
    }
}

@main @MainActor private final class AppearanceSettingsUITests: NSObject, NSApplicationDelegate {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared, delegate = AppearanceSettingsUITests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try Self.checkMiniatures()
                for width in [CGFloat(320), 380, 760] { try await Self.checkView(width: width) }
                try await Self.checkView(width: 380, textSize: .extraLarge)
                result = 0
                print("PASS: Appearance native gallery, saved theme selection/save/cancel/validation, customization and responsive targets at 320/380/760pt, including 140% text.")
                print("COMPLETE: AppearanceSettingsUITests finished every fixture and cleanup")
            } catch { fputs("Appearance Settings QA: \(error.localizedDescription)\n", stderr) }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        guard value() else { throw Failure(message) }
    }

    private struct Node {
        let object: NSObject
        func value(_ key: String) -> Any? {
            let selector = NSSelectorFromString(key)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        var id: String? { value("accessibilityIdentifier") as? String }
        var label: String { (value("accessibilityLabel") as? String) ?? (value("accessibilityTitle") as? String) ?? "" }
        var text: String { (value("accessibilityValue") as? String) ?? "" }
        var role: String { (value("accessibilityRole") as? String) ?? "" }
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
    }

    private static func nodes(_ root: Any) -> [Node] {
        var seen = Set<ObjectIdentifier>(), result: [Node] = []
        func visit(_ any: Any) {
            guard let object = any as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = Node(object: object); result.append(node)
            for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
                if let children = node.value(key) as? [Any] { children.forEach(visit) }
            }
            if let view = object as? NSView { view.subviews.forEach(visit) }
        }
        visit(root)
        if let view = root as? NSView { NSAccessibility.unignoredChildren(from: [view]).forEach(visit) }
        return result
    }

    private static func settle(_ host: NSView) async throws {
        for _ in 0..<4 {
            await Task.yield(); host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func require(_ id: String, in host: NSView) async throws -> Node {
        for attempt in 0..<65 {
            host.layoutSubtreeIfNeeded(); host.window?.displayIfNeeded()
            if let node = nodes(host).first(where: { $0.id == id }) { return node }
            // Lazy theme cards leave the mounted AX tree when the user scrolls
            // to customization. Revisit the actual reading pane rather than
            // treating an unmounted, offscreen tile as a missing app control.
            if attempt >= 4, (attempt - 4) % 6 == 0,
               let scroll = scrollView(in: host), let document = scroll.documentView {
                let step = (attempt - 4) / 6
                let maximumY = max(0, document.bounds.height - scroll.contentSize.height)
                let y = min(maximumY, CGFloat(step) * max(100, scroll.contentSize.height * 0.65))
                if step == 0 { print("APPEARANCE: finding \(id) by bounded scroll from \(scroll.contentView.bounds.origin)") }
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure("Missing accessible appearance control: \(id)")
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private static func reveal(_ node: Node, in host: NSView) async throws {
        if let window = host.window, let scroll = scrollView(in: host), let document = scroll.documentView {
            let windowRect = window.convertFromScreen(node.frame)
            document.scrollToVisible(document.convert(windowRect, from: nil).insetBy(dx: 0, dy: -10))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await settle(host)
    }

    private static func press(_ id: String, in host: NSView) async throws {
        let node = try await require(id, in: host)
        try await reveal(node, in: host)
        let current = try await require(id, in: host)
        let dispatched = current.press()
        // AppKit's PlatformSwitch returns false after dispatching AXPress.
        // Its actual before/after preference is asserted at the call site.
        try expect(dispatched || (id == "settings-show-tooltips" && current.role == "AXCheckBox"),
                   "Native appearance action is not pressable: \(id)")
        try await settle(host)
    }

    private static func typeName(_ value: String, in host: NSView) async throws {
        let node = try await require("settings-theme-name", in: host)
        try await reveal(node, in: host)
        guard let field = (node.object as? NSTextField) ?? nodes(host).compactMap({ $0.object as? NSTextField })
            .first(where: { $0.placeholderString == "Theme name" }) else { throw Failure("Theme name must use a native text field") }
        field.window?.makeFirstResponder(field)
        field.selectText(nil)
        guard let editor = field.currentEditor() as? NSTextView else { throw Failure("Theme name has no field editor") }
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await settle(host)
    }

    private static func checkView(width: CGFloat, textSize: DaBinTextSize = .standard) async throws {
        let suite = "DaBin.AppearanceSettingsUITests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        let environment = ProcessInfo.processInfo.environment
        let controlStyle = environment["DABIN_QA_WORKSPACE_STYLE"].flatMap(WorkspaceStyle.init(rawValue:)) ?? .devin
        let initialDark = environment["DABIN_QA_COLOR_SCHEME"] == "dark"
        theme.setWorkspaceStyle(controlStyle); theme.setDarkMode(initialDark)
        print("THEME: \(controlStyle.rawValue) initial mode \(initialDark ? "dark" : "light"), appearance at \(Int(width))pt")
        theme.setTextSize(textSize)
        let window = AppearanceFixtureWindow(contentRect: NSRect(x: -9000, y: -9000, width: width, height: 760),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: initialDark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: AppearanceFixtureContent(theme: theme))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 760); host.sizingOptions = []
        host.autoresizingMask = [.width, .height]; window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        _ = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        }.value
        try await settle(host)
        for style in theme.availableWorkspaceStyles {
            let tile = try await require("settings-theme-" + style.rawValue, in: host)
            let rect = tile.frame, content = window.convertToScreen(host.bounds)
            try expect(rect.width >= 140 && rect.height >= 125 && rect.minX >= content.minX - 1 && rect.maxX <= content.maxX + 1,
                       "Theme card clips or loses a usable target at \(width)pt, \(textSize.rawValue)%: \(style), \(rect)")
        }
        try capture(host, name: "appearance-\(Int(width))-\(textSize.rawValue)-light")
        for style in theme.availableWorkspaceStyles {
            try await press("settings-theme-" + style.rawValue, in: host)
            try expect(theme.workspaceStyle == style && theme.activeSavedThemeID == nil,
                       "The actual built-in tile did not apply \(style)")
            let activeTile = try await require("settings-theme-" + style.rawValue, in: host)
            try expect(activeTile.text == "Active",
                       "The active built-in theme must be announced")
        }
        theme.setWorkspaceStyle(controlStyle)
        theme.setTextSize(textSize)
        for dark in [false, true] {
            theme.setDarkMode(dark)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            if let scroll = scrollView(in: host) {
                scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await settle(host)
            try capture(host, name: "appearance-\(Int(width))-\(textSize.rawValue)-devin-\(dark ? "dark" : "light")")
        }
        window.appearance = NSAppearance(named: .aqua)
        theme.setHex("A34D73")
        try await press("settings-reset-color", in: host)
        try expect(theme.workspaceStyle == controlStyle && theme.selectedHex == (controlStyle == .devin ? ThemeSettings.devInDefaultHex : ThemeSettings.defaultHex),
                   "Reset color must restore the selected style’s default")
        for preset in ThemePreset.allCases {
            try await press("settings-accent-" + preset.rawValue, in: host)
            try expect(theme.selectedHex == preset.hex, "Native accent button must apply " + preset.name)
        }
        theme.setSearchHighlightHex("44CCFF")
        try await press("settings-reset-search-highlight", in: host)
        try expect(theme.searchHighlightHex == ThemeSettings.defaultSearchHighlightHex, "Reset highlight must restore the stored preference")
        theme.setSearchHighlightHex("00CC88")
        theme.setHex("315F49"); theme.setDarkMode(false); theme.setBoardOpacity(0.7)
        let snapshot = theme.appearanceSnapshot(for: theme.workspaceStyle)
        let count = theme.savedThemes.count
        try await press("settings-theme-save-new", in: host)
        try await typeName("Canceled appearance", in: host)
        try await press("settings-theme-save-cancel", in: host)
        try expect(theme.savedThemes.count == count, "Cancel must not create or change a saved theme")
        try await press("settings-theme-save-new", in: host)
        try await typeName("Escape this draft", in: host)
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else {
            throw Failure("Could not construct an owned-window Escape event")
        }
        window.sendEvent(escape)
        try await settle(host)
        try expect(!nodes(host).contains(where: { $0.id == "settings-theme-name" }) && theme.savedThemes.count == count,
                   "Escape must cancel the name draft without saving it")
        _ = try await require("settings-appearance-editor", in: host)
        try await press("settings-theme-save-new", in: host)
        try await typeName("Harbor \(Int(width))", in: host)
        try await press("settings-theme-save-confirm", in: host)
        guard let saved = theme.savedThemes.last else { throw Failure("Native Save did not create a named theme") }
        try expect(theme.savedThemes.count == count + 1 && saved.appearance == snapshot && theme.activeSavedThemeID == saved.id,
                   "Native Save must preserve the exact current appearance and mark the new snapshot active")
        let savedID = "settings-saved-theme-" + saved.id.uuidString
        let activeSavedTile = try await require(savedID, in: host)
        try expect(activeSavedTile.text == "Active", "Saved theme must expose active state")
        try await press("settings-accent-blue", in: host)
        try expect(theme.activeSavedThemeID == nil && theme.savedThemes.last == saved,
                   "Customizing a saved theme must keep its named snapshot unchanged")
        try await press(savedID, in: host)
        try expect(theme.activeSavedThemeID == saved.id && theme.appearanceSnapshot(for: saved.style) == saved.appearance,
                   "Selecting the saved tile must restore its complete appearance")
        try await press("settings-theme-" + saved.style.rawValue, in: host)
        try expect(theme.activeSavedThemeID == nil, "Choosing the same built-in style must leave the named saved selection")
        try await press("settings-theme-save-new", in: host)
        try await typeName("  \(saved.name.uppercased())  ", in: host)
        try await press("settings-theme-save-confirm", in: host)
        let feedback = try await require("settings-theme-save-feedback", in: host)
        try expect(theme.savedThemes.count == count + 1 && !feedback.frame.isEmpty,
                   "Duplicate names must show feedback without replacing a saved theme")
        try await press("settings-theme-save-cancel", in: host)
        for id in ["settings-dark-mode", "settings-font-size", "settings-custom-color", "settings-board-opacity",
                   "settings-show-tooltips", "settings-saved-theme-manage-" + saved.id.uuidString] {
            let control = try await require(id, in: host)
            try await reveal(control, in: host)
            let rect = try await require(id, in: host).frame
            try expect(rect.width > 0 && rect.minX >= window.frame.minX - 1 && rect.maxX <= window.frame.maxX + 1,
                       "Appearance control clips at \(width)pt: \(id), \(rect)")
        }
        let beforeHelp = theme.showTooltips
        try await press("settings-show-tooltips", in: host)
        try expect(theme.showTooltips != beforeHelp, "The actual tooltip switch must retain its live global preference")
        try await press(savedID, in: host)
        try expect(theme.showTooltips != beforeHelp, "Selecting saved appearance must not reset the global tooltip preference")
        let applied = theme.appearanceSnapshot(for: theme.workspaceStyle)
        for confirmsRemoval in [false, true] {
            try await press("settings-saved-theme-manage-" + saved.id.uuidString, in: host)
            var confirmation: NSWindow?
            for _ in 0..<35 {
                if let sheet = window.attachedSheet { confirmation = sheet; break }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard let confirmation, let content = confirmation.contentView else {
                throw Failure("Removing a saved theme must open a native confirmation on its own window")
            }
            let sheetNodes = nodes(content)
            let messages = sheetNodes.map { ($0.object as? NSTextField)?.stringValue ?? ($0.label + " " + $0.text) }.joined(separator: " ")
            try expect(messages.contains(saved.name), "Theme removal confirmation must name the exact saved theme")
            let title = confirmsRemoval ? "Remove" : "Cancel"
            guard let button = sheetNodes.compactMap({ $0.object as? NSButton }).first(where: { $0.title == title }) else {
                throw Failure("Theme confirmation has no native \(title) button")
            }
            button.performClick(nil)
            try await settle(host)
            try expect(theme.appearanceSnapshot(for: theme.workspaceStyle) == applied,
                       "Canceling or confirming saved-theme removal must preserve the current appearance")
            try expect(theme.savedThemes.count == count + (confirmsRemoval ? 0 : 1),
                       "Only explicit confirmation may remove the named saved snapshot")
        }
        try expect(theme.activeSavedThemeID == nil, "Removing the active saved snapshot must leave the applied appearance without a stale selection")
    }

    private static func capture(_ host: NSView, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["DABIN_APPEARANCE_QA_OUTPUT"] else { return }
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("Could not allocate appearance bitmap") }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let bytes = rep.representation(using: .png, properties: [:]) else { throw Failure("Could not encode appearance bitmap") }
        try bytes.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private static func checkMiniatures() throws {
        var rendered = Set<Data>()
        for style in [WorkspaceStyle.classic, .orbit, .bubble, .devin] {
            var modes: [Data] = []
            for dark in [false, true] {
                let host = NSHostingView(rootView: AppearanceThemeMiniature(style: style, hex: "3FB950", dark: dark, opacity: 1, textSize: .standard))
                host.frame = NSRect(x: 0, y: 0, width: 200, height: 112); host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("Theme preview allocation failed") }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let bytes = rep.representation(using: .png, properties: [:]), bytes.count > 500 else {
                    throw Failure("Theme preview rendered no meaningful content")
                }
                if style == .devin {
                    try checkPixel(rep, x: 196, expected: dark ? 0x0D1117 : 0xFFFFFF, label: "DAVin canvas")
                    try checkPixel(rep, x: 185, expected: dark ? 0x151B23 : 0xFFFFFF, label: "DAVin file surface")
                }
                modes.append(bytes); rendered.insert(bytes)
            }
            try expect(modes[0] != modes[1], "\(style.title) must have distinct light/dark previews")
        }
        try expect(rendered.count == 8, "All four styles must show distinct actual preview geometry in both modes")
        // White stands in for the desktop behind the miniature's dark board.
        // The document and the rest of the controls must remain opaque.
        let minimum = ThemeSettings.minimumBoardOpacity
        let preview = NSHostingView(rootView: AppearanceThemeMiniature(style: .devin, hex: "3FB950", dark: true,
            opacity: minimum, textSize: .standard).background(Color.white))
        preview.frame = NSRect(x: 0, y: 0, width: 200, height: 112)
        preview.layoutSubtreeIfNeeded()
        guard let bitmap = preview.bitmapImageRepForCachingDisplay(in: preview.bounds) else {
            throw Failure("Could not render the customized preview")
        }
        preview.cacheDisplay(in: preview.bounds, to: bitmap)
        try checkPixel(bitmap, x: 185, expected: 0x151B23, label: "Opaque DAVin file on a translucent board")
        let system = NSWorkspace.shared
        if system.accessibilityDisplayShouldReduceTransparency || system.accessibilityDisplayShouldIncreaseContrast {
            try checkPixel(bitmap, x: 196, expected: 0x0D1117, label: "Solid accessibility preview")
        } else {
            let x = Int(0.98 * CGFloat(bitmap.pixelsWide))
            let red = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)?.redComponent ?? 0
            try expect(red > 0.12, "The selected board transparency must reveal the underlying desktop in the preview")
        }
    }

    private static func checkPixel(_ rep: NSBitmapImageRep, x: CGFloat, expected: UInt32, label: String) throws {
        let sampleX = Int(x / 200 * CGFloat(rep.pixelsWide))
        guard let sample = rep.colorAt(x: sampleX, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) else {
            throw Failure("Could not sample \(label)")
        }
        let actual = [sample.redComponent, sample.greenComponent, sample.blueComponent].map { Int(($0 * 255).rounded()) }
        let expectedChannels = [Int((expected >> 16) & 255), Int((expected >> 8) & 255), Int(expected & 255)]
        try expect(zip(actual, expectedChannels).allSatisfy { abs($0 - $1) <= 2 } && sample.alphaComponent > 0.99,
                   "\(label) must resolve its own style/mode tokens: got \(actual), alpha \(sample.alphaComponent), expected \(expectedChannels)")
    }
}
