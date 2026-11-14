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

    private func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { action() } }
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
            let watchdog = schedule(after: 1.5) { menu.cancelTrackingWithoutAnimation() }
            defer { keys.invalidate(); watchdog.invalidate() }
            return menu.popUp(positioning: nil, at: NSPoint(x: 15, y: 100), in: host)
        }
        let byKey = track {
            keyEvent(125, "\u{f701}")
            _ = self.schedule(after: 0.08) { keyEvent(36, "\r") }
        }
        try expect(byKey && selections == 2, "Down and Return reach a themed command and dispatch it once")
        let nestedByKey = track {
            keyEvent(125, "\u{f701}")
            _ = self.schedule(after: 0.06) { keyEvent(125, "\u{f701}") }
            _ = self.schedule(after: 0.12) { keyEvent(125, "\u{f701}") }
            _ = self.schedule(after: 0.18) { keyEvent(124, "\u{f703}") }
            _ = self.schedule(after: 0.31) { keyEvent(36, "\r") }
        }
        try expect(nestedByKey && selections == 3, "Right and Return enter the nested menu and activate its first enabled item")
        let escaped = track { keyEvent(53, "\u{1b}") }
        try expect(!escaped && selections == 3, "Escape cancels a real menu without dispatch")
        DaBinMenuArtwork.apply(to: menu, accent: .systemTeal, dark: true, reduceMotion: true)
        try expect(menu.appearance?.name == .darkAqua && sub.appearance?.name == .darkAqua,
                   "Nested and parent menus adopt the window's dark appearance")
    }
}
