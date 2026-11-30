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

        var resizedCopyCount = 0
        var backgroundClicks = 0
        let bubble = NSHostingView(rootView: DaBinMenu(.capture) {
            DaBinMenuAction("First") { self.selections += 1 }
            DaBinMenuAction("Unavailable") { self.selections += 100 }.disabled(true)
            DaBinMenu(.projectChoice) {
                DaBinMenuAction("File in Studio") { self.selections += 10 }
                ForEach(1...40, id: \.self) { project in
                    DaBinMenuAction("Project \(project)") { self.selections += project }
                        .accessibilityIdentifier("qa-project-\(project)")
                }
            } label: { Label("Projects", systemImage: "folder") }
            DaBinMenuAction("Show original") {}
            DaBinMenuAction("Pin to shelf") {}
            DaBinMenuAction("Copy title") { resizedCopyCount += 1 }
                .accessibilityIdentifier("qa-resized-copy")
        } label: { Text("More").padding(6) }
            .accessibilityIdentifier("qa-more")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) {
                HStack {
                    Button("Underlying action") { backgroundClicks += 1 }
                        .accessibilityIdentifier("qa-underlying-action")
                    Button("Expand workspace") { window.setContentSize(CGSize(width: 780, height: 760)) }
                        .accessibilityIdentifier("qa-expand-workspace")
                        .background { BubbleMenuResizeButton().accessibilityHidden(true) }
                }
                .padding(8)
            }
            .daBinBubbleMenuHost()
            .environment(\.daBinWorkspaceStyle, .bubble))
        window.setContentSize(CGSize(width: 400, height: 480))
        if let screen = window.screen ?? NSScreen.main {
            // setContentSize preserves the top edge. Leave room below it for
            // the expanded fixture and its real bottom-row pointer targets.
            window.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.maxY - 20))
        }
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
        var testHost: NSView = bubble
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
            if let found = walk(testHost) { return found }
            for child in NSAccessibility.unignoredChildren(from: [testHost]) {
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

        func frame(of identifier: String) -> CGRect {
            let selector = NSSelectorFromString("accessibilityFrame")
            guard let node = find(identifier), node.responds(to: selector) else { return .zero }
            typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
            return unsafeBitCast(node.method(for: selector), to: Getter.self)(node, selector)
        }
        // AppKit reports the animated presentation frame, including fractional
        // transforms. Compare settled geometry when asserting physical hit sizes.
        func settledFrame(of identifier: String) async throws -> CGRect {
            var prior = frame(of: identifier)
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(40))
                let current = frame(of: identifier)
                if !current.isEmpty && current == prior { return current }
                prior = current
            }
            return prior
        }
        func click(_ screenRect: CGRect) async throws {
            try expect(!screenRect.isEmpty, "The pointer target has a screen frame")
            let point = window.convertPoint(fromScreen: NSPoint(x: screenRect.midX, y: screenRect.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        let background = frame(of: "qa-underlying-action")
        try await openMore()
        try await click(background)
        try expect(backgroundClicks == 0 && find("bubble-action-menu") == nil,
                   "An ordinary outside click dismisses a floating menu and consumes the click")
        try await click(background)
        try expect(backgroundClicks == 1, "The same underlying control is clickable after dismissal")
        try await openMore()
        try await keyAndSettle(125, "\u{f701}")
        try await keyAndSettle(124, "\u{f703}")
        try await keyAndSettle(119, "\u{f72b}")
        try await Task.sleep(for: .milliseconds(200))
        let viewport = frame(of: "bubble-action-menu")
        let lastProject = frame(of: "qa-project-40")
        // Floating lists receive up to two fifths of this 480-point fixture.
        // The header and row metrics can vary with the system font.
        try expect(viewport.height >= 2 * lastProject.height && viewport.height <= testHost.bounds.height * 0.4,
                   "Forty-one project choices stay inside the compact scrolling budget (\(viewport))")
        try expect(!lastProject.isEmpty && viewport.insetBy(dx: -1, dy: -1).contains(lastProject),
                   "End scrolls the last project fully into view (\(lastProject) in \(viewport))")
        func resizeMenu(_ width: CGFloat, _ height: CGFloat) async throws {
            window.setContentSize(CGSize(width: width, height: height))
            testHost.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(240))
        }
        try await resizeMenu(780, 760)
        let expanded = frame(of: "bubble-action-menu")
        try expect(expanded.height > viewport.height + 40 && expanded.width > viewport.width * 1.5,
                   "The open project list displays additional options and its parent when expanded (\(viewport) to \(expanded))")
        try await resizeMenu(400, 360)
        let contracted = frame(of: "bubble-action-menu")
        let retained = frame(of: "qa-project-40")
        try expect(contracted.height < expanded.height && !retained.isEmpty
                   && contracted.insetBy(dx: -1, dy: -1).contains(retained),
                   "The selected final project stays reachable after narrowing and shortening (\(retained) in \(contracted))")
        try await keyAndSettle(36, "\r")
        try expect(find("bubble-action-menu") == nil && selections == beforeBubble + 50,
                   "The last project fires once and closes the whole menu")

        let expand = frame(of: "qa-expand-workspace")
        try await openMore()
        try await keyAndSettle(119, "\u{f72b}")
        try await click(expand)
        try expect(window.contentView?.bounds.width == 780 && find("bubble-action-menu") != nil,
                   "A pointer click on Expand reaches the real button and keeps the floating menu open")
        try await resizeMenu(400, 360)
        let copy = try await settledFrame(of: "qa-resized-copy")
        let root = frame(of: "bubble-action-menu")
        try expect(!copy.isEmpty && root.insetBy(dx: -1, dy: -1).contains(copy),
                   "A selected command remains visible when its list goes from scrolling to fitting and back")
        try await keyAndSettle(36, "\r")
        try expect(resizedCopyCount == 1 && find("bubble-action-menu") == nil && selections == beforeBubble + 50,
                   "Return invokes the same highlighted command once after both resize thresholds")
        try await resizeMenu(400, 480)

        let card = NSHostingView(rootView: VStack(alignment: .leading, spacing: 4) {
            Button("Caption card") { self.selections += 100 }
                .buttonStyle(.plain)
                .frame(width: 110, height: 42)
                .contentShape(Rectangle())
                .daBinContextMenu(.capture) {
                    DaBinMenuAction("Copy", systemImage: "doc.on.doc") { self.selections += 1 }
                        .accessibilityIdentifier("qa-first-card-copy")
                    DaBinMenu(.projectChoice) {
                        DaBinMenuAction("Studio", systemImage: "folder") { self.selections += 10 }
                    } label: { Label("File to project", systemImage: "folder") }
                }
            DaBinMenu(.capture) {
                DaBinMenuAction("Copy second", systemImage: "doc.on.doc") { self.selections += 1_000 }
                    .accessibilityIdentifier("qa-second-card-copy")
            } label: { Text("Second caption actions").padding(5) }
                .accessibilityIdentifier("qa-second-card-more")
                .daBinContextMenu(.capture) { DaBinMenuAction("Context actions") { } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .daBinBubbleMenuHost()
        .environment(\.daBinWorkspaceStyle, .bubble))
        testHost = card
        window.contentView = card
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(120))
        func clickCard(_ down: NSEvent.EventType, _ up: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) async throws {
            let point = NSPoint(x: 45, y: card.bounds.height - 20)
            for type in [down, up] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(160))
        }
        let beforeContext = selections
        try await clickCard(.rightMouseDown, .rightMouseUp)
        try expect(find("bubble-action-menu") != nil && selections == beforeContext,
                   "A secondary click opens the same in-flow Bubble commands without activating the card")
        try await clickCard(.leftMouseDown, .leftMouseUp)
        try expect(find("bubble-action-menu") == nil && selections == beforeContext,
                   "Clicking the originating card outside its commands closes the menu without opening the card")
        try await clickCard(.rightMouseDown, .rightMouseUp)
        try await keyAndSettle(125, "\u{f701}")
        try await keyAndSettle(124, "\u{f703}")
        try await keyAndSettle(123, "\u{f702}")
        try await keyAndSettle(124, "\u{f703}")
        try await keyAndSettle(36, "\r")
        try expect(find("bubble-action-menu") == nil && selections == beforeContext + 10,
                   "Right enters the project choices and Left restores their parent before filing once")
        try await clickCard(.leftMouseDown, .leftMouseUp, modifiers: .control)
        try expect(find("bubble-action-menu") != nil, "Control-click opens the Bubble context menu")
        try await keyAndSettle(53, "\u{1b}")
        try expect(find("bubble-action-menu") == nil && selections == beforeContext + 10,
                   "Escape cancels the secondary-click menu")
        try await clickCard(.leftMouseDown, .leftMouseUp)
        try expect(selections == beforeContext + 110 && find("bubble-action-menu") == nil,
                   "Ordinary clicks still reach the original card")

        try await clickCard(.rightMouseDown, .rightMouseUp)
        try await keyAndSettle(125, "\u{f701}")
        try await keyAndSettle(124, "\u{f703}")
        try await keyAndSettle(48, "\t")
        try expect(find("bubble-action-menu") == nil && selections == beforeContext + 110,
                   "Tab leaves the entire nested menu and releases the window's key loop")
        try await clickCard(.rightMouseDown, .rightMouseUp)
        guard let second = find("qa-second-card-more") else {
            throw NSError(domain: "DaBinMenuInteractionTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Second card has no accessible trigger"])
        }
        let perform = NSSelectorFromString("accessibilityPerformPress")
        typealias PressAction = @convention(c) (AnyObject, Selector) -> Bool
        try expect(second.responds(to: perform) && unsafeBitCast(second.method(for: perform), to: PressAction.self)(second, perform),
                   "A second card's menu opens through accessibility without an outside mouse click")
        try await Task.sleep(for: .milliseconds(140))
        try expect(find("qa-first-card-copy") == nil && find("qa-second-card-copy") != nil,
                   "The new menu has sole ownership of the window's actions")
        try await keyAndSettle(36, "\r")
        try expect(find("bubble-action-menu") == nil && selections == beforeContext + 1_110,
                   "Return activates only the new card's action")
        // Keep the card mounted while moving its whole menu beyond its clip.
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        window.contentView = scroll
        scroll.documentView = card
        card.frame.size = CGSize(width: 400, height: 1_200)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(100))
        guard let scrollTrigger = find("qa-second-card-more") else {
            throw NSError(domain: "DaBinMenuInteractionTests", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Scrolled fixture lost its card"])
        }
        try expect(unsafeBitCast(scrollTrigger.method(for: perform), to: PressAction.self)(scrollTrigger, perform),
                   "Open a card menu in a scrolling document")
        try await Task.sleep(for: .milliseconds(120))
        try expect(find("qa-second-card-copy") != nil, "The scrolling fixture opened its commands")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 700))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(120))
        try expect(find("bubble-action-menu") == nil, "Moving the source and menu offscreen releases the mounted card")

        // Use a value-only picker: selecting a value must keep the popup attached
        // to the reading edge even at the largest user-selected text size.
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            var choice = "Codex"
            let picker = DaBinChoiceMenu("AI tool", heading: .aiTool,
                selection: Binding(get: { choice }, set: { choice = $0 }), values: ["Codex", "Claude", "Figma Make"],
                showsTitle: false, name: { $0 })
                .accessibilityIdentifier("qa-tool-picker")
                .padding(.leading, 64).padding(.top, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .daBinBubbleMenuHost()
                .daBinTextSize(.extraLarge)
                .environment(\.daBinWorkspaceStyle, .bubble)
                .environment(\.layoutDirection, direction)
            let choiceHost = NSHostingView(rootView: picker)
            testHost = choiceHost
            window.contentView = choiceHost
            window.setContentSize(CGSize(width: 540, height: 400))
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(150))
            let opener = frame(of: "qa-tool-picker")
            try await click(opener)
            let figma = try await settledFrame(of: "AI tool-choice-Figma Make")
            let panel = frame(of: "bubble-action-menu")
            let previous = frame(of: "AI tool-choice-Codex")
            let aligned = direction == .leftToRight ? abs(panel.minX - opener.minX) : abs(panel.maxX - opener.maxX)
            try expect(!panel.isEmpty && aligned < 2 && panel.contains(figma) && panel.contains(previous),
                       "The extra-large picker aligns to its opener and contains its rows in \(direction): \(panel) / \(opener)")
            try expect(figma.height >= 32, "A large-text choice retains a full-height pointer target (\(figma))")
            try await click(figma)
            try expect(choice == "Figma Make" && find("bubble-action-menu") == nil,
                       "A single click selects the large-text choice and closes its menu")
        }
    }
}
