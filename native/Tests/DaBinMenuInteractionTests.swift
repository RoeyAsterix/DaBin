import AppKit
import SwiftUI

/// Own-window menu tracking and keyboard input. No global input is posted.
@main @MainActor private final class DaBinMenuInteractionTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private var selections = 0
    private var checks = 0

    static func main() {
        let app = NSApplication.shared
        let delegate = DaBinMenuInteractionTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await run()
                print("PASS: \(checks) native themed menu checks, real tracking, keys, nested commands and artwork")
                print("COMPLETE: DaBinMenuInteractionTests finished every fixture and cleanup")
                result = 0
            } catch { fputs("Menu validation failed: \(error.localizedDescription)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private func schedule(after delay: TimeInterval, repeats: Bool = false, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: repeats) { _ in MainActor.assumeIsolated { action() } }
        RunLoop.main.add(timer, forMode: .eventTracking)
        return timer
    }

    private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw NSError(domain: "DaBinMenuInteractionTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @objc private func choose() { selections += 1 }

    private func run() async throws {
        let key = "com.dabin.qa.menu." + UUID().uuidString
        let defaults = UserDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let heading = NSMenuItem.sectionHeader(title: DaBinMenuHeading.capture.title)
        menu.addItem(heading)
        let one = menu.addItem(withTitle: "Save first", action: #selector(choose), keyEquivalent: "")
        one.target = self
        let two = menu.addItem(withTitle: "Save second", action: #selector(choose), keyEquivalent: "")
        two.target = self
        two.image = NSImage(systemSymbolName: "tray", accessibilityDescription: nil)
        let sub = NSMenu()
        sub.autoenablesItems = false
        let child = sub.addItem(withTitle: "Assign project", action: #selector(choose), keyEquivalent: "")
        child.target = self
        let parent = menu.addItem(withTitle: "Projects", action: nil, keyEquivalent: "")
        parent.submenu = sub
        let disabled = menu.addItem(withTitle: "Unavailable", action: nil, keyEquivalent: "")
        disabled.isEnabled = false
        try expect(!DaBinMenuArtwork.owns(NSMenu(title: "Edit")), "System edit menus stay outside the application menu skin")
        try expect(DaBinMenuArtwork.owns(menu), "A typed picker opts into DaBin's artwork")
        let host = NSHostingView(rootView: Text("Menu fixture").daBinMenuAppearance(theme))
        let window = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 320, height: 180),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))

        var mounted = false
        let check = schedule(after: 0.14) {
            mounted = heading.view?.window != nil
            menu.cancelTrackingWithoutAnimation()
        }
        let selected = menu.popUp(positioning: nil, at: NSPoint(x: 15, y: 100), in: host)
        check.invalidate()
        try expect(mounted && !selected && selections == 0, "The real popup mounted custom views and closed without selecting")
        try expect(heading.view is DaBinMenuHeadingView && two.image?.size == NSSize(width: 21, height: 21),
                   "The visible heading and the action icon carry DaBin artwork")
        try expect(child.attributedTitle?.string == "Assign project" && child.menu === sub && child.target === self,
                   "The styled nested item retains its native action, owning menu and target")
        try expect(!disabled.isEnabled && two.title == "Save second", "Disabled state and type-select title survive styling")
        sub.performActionForItem(at: sub.index(of: child))
        try expect(selections == 1, "A nested command dispatches once")

        // The keyboard controls the actual AppKit tracking loop. Return selects
        // the first enabled item after Down. Escape must dismiss without dispatch.
        func keyEvent(_ code: UInt16, _ characters: String) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        func track(_ action: @escaping @MainActor () -> Void) -> Bool {
            let keys = schedule(after: 0.14, action)
            let watchdog = schedule(after: 3) { menu.cancelTrackingWithoutAnimation() }
            defer { keys.invalidate(); watchdog.invalidate() }
            return menu.popUp(positioning: nil, at: NSPoint(x: 15, y: 100), in: host)
        }
        let byKey = track {
            keyEvent(125, "\u{f701}")
            _ = self.schedule(after: 0.08) { keyEvent(36, "\r") }
        }
        try expect(byKey && selections == 2, "Down and Return reach a themed command and dispatch it once")
        var steps: [String] = []
        var nestedTimer: Timer?
        let nestedByKey = track {
            // AppKit highlights the actual menu item when each key is
            // processed. Sequence further keys from that state so tracking
            // remains deterministic during a slower repaint or submenu reveal.
            var stage = 0
            nestedTimer = self.schedule(after: 0.025, repeats: true) {
                switch stage {
                case 0:
                    keyEvent(125, "\u{f701}")
                case 1 where menu.highlightedItem === one:
                    keyEvent(125, "\u{f701}")
                case 2 where menu.highlightedItem === two:
                    keyEvent(125, "\u{f701}")
                case 3 where menu.highlightedItem === parent:
                    keyEvent(124, "\u{f703}")
                case 4 where sub.highlightedItem === child:
                    keyEvent(36, "\r")
                    nestedTimer?.invalidate()
                default: return
                }
                steps.append(menu.highlightedItem?.title ?? sub.highlightedItem?.title ?? "initial")
                stage += 1
            }
        }
        nestedTimer?.invalidate()
        try expect(nestedByKey && selections == 3,
                   "Right and Return enter the nested menu and activate its first enabled item (\(steps))")
        let escaped = track { keyEvent(53, "\u{1b}") }
        try expect(!escaped && selections == 3, "Escape cancels a real menu without dispatch")
        DaBinMenuArtwork.apply(to: menu, accent: .systemTeal, dark: true, reduceMotion: true)
        try expect(menu.appearance?.name == .darkAqua && sub.appearance?.name == .darkAqua,
                   "Nested and parent menus adopt the window's dark appearance")

        let bubble = NSHostingView(rootView: DaBinMenu(.capture) {
            DaBinMenuAction("First") { self.selections += 1 }
            DaBinMenuAction("Unavailable") { self.selections += 100 }.disabled(true)
            DaBinMenu(.projectChoice) {
                DaBinMenuAction("File in Studio") { self.selections += 10 }
            } label: { Label("Projects", systemImage: "folder") }
        } label: { Text("More").padding(6) }
            .accessibilityIdentifier("qa-more")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .daBinBubbleMenuHost()
            .environment(\.daBinWorkspaceStyle, .bubble))
        window.setContentSize(CGSize(width: 400, height: 480))
        window.contentView = bubble
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<5 {
            bubble.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
        }
        let activated = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activated == .success, "Enable this process’s accessibility bridge")
        func find(_ identifier: String) -> NSObject? {
            var visited = Set<ObjectIdentifier>()
            func walk(_ item: NSObject) -> NSObject? {
                guard visited.insert(ObjectIdentifier(item)).inserted else { return nil }
                func read(_ key: String) -> Any? {
                    let selector = NSSelectorFromString(key)
                    return item.responds(to: selector) ? item.perform(selector)?.takeUnretainedValue() : nil
                }
                let attributeSelector = NSSelectorFromString("accessibilityAttributeValue:")
                func attribute(_ name: String) -> Any? {
                    guard item.responds(to: attributeSelector),
                          (read("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
                    return item.perform(attributeSelector, with: name as NSString)?.takeUnretainedValue()
                }
                if ((read("accessibilityIdentifier") ?? attribute("AXIdentifier")) as? String) == identifier { return item }
                var children = ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"]
                    .flatMap { read($0) as? [NSObject] ?? [] }
                children.append(contentsOf: attribute("AXChildren") as? [NSObject] ?? [])
                children.append(contentsOf: (item as? NSView)?.subviews ?? [])
                for child in children {
                    if let match = walk(child) { return match }
                }
                return nil
            }
            if let found = walk(bubble) { return found }
            for child in NSAccessibility.unignoredChildren(from: [bubble]) {
                if let node = child as? NSObject, let found = walk(node) { return found }
            }
            return nil
        }
        func openMore() async throws {
            guard let control = find("qa-more") else {
                throw NSError(domain: "DaBinMenuInteractionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The hosted menu has no accessible trigger"])
            }
            let selector = NSSelectorFromString("accessibilityPerformPress")
            let accepts = control.responds(to: selector)
            typealias Press = @convention(c) (AnyObject, Selector) -> Bool
            try expect(accepts && unsafeBitCast(control.method(for: selector), to: Press.self)(control, selector),
                       "Open the accessible Bubble menu trigger")
            try await Task.sleep(for: .milliseconds(150))
            try expect(find("bubble-action-menu") != nil, "More opens an in-board menu")
        }
        func keyAndSettle(_ code: UInt16, _ chars: String) async throws {
            keyEvent(code, chars)
            try await Task.sleep(for: .milliseconds(100))
        }
        let beforeBubble = selections
        try await openMore()
        try await keyAndSettle(125, "\u{f701}")
        try await keyAndSettle(36, "\r")
        try expect(find("bubble-action-menu") != nil && selections == beforeBubble,
                   "Down skips the disabled option and Return opens the Projects submenu")
        try await keyAndSettle(36, "\r")
        try expect(find("bubble-action-menu") == nil && selections == beforeBubble + 10,
                   "Return dispatches the nested project exactly once and closes the stack")
        try await openMore()
        try await keyAndSettle(53, "\u{1b}")
        try expect(find("bubble-action-menu") == nil && selections == beforeBubble + 10,
                   "Escape dismisses the floating menu without activating a row")
    }
}
