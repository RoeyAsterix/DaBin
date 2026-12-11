import AppKit
import Combine
import SwiftUI

@MainActor private final class MenuFixtureReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class AIWorkFilterMenuFixtureState: ObservableObject {
    @Published var filter = AIWorkFilter()
    @Published var presented = false
    @Published var backdrop = Color.red
}

@MainActor private struct AIWorkFilterMenuFixture: View {
    @ObservedObject var state: AIWorkFilterMenuFixtureState
    let headerHosted: Bool

    private var trigger: some View {
        Button("AI filters") { state.presented.toggle() }
            .buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
            .accessibilityIdentifier("qa-ai-filter-trigger")
            .daBinPopover(isPresented: $state.presented, arrowEdge: .bottom, floatingChoices: true) {
                AIWorkFilterPanel(filter: $state.filter, servers: ["Files", "Notes"], idPrefix: "qa") {
                    state.presented = false
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(spacing: 0) {
            if headerHosted { trigger.daBinHeaderMenuHost() }
            else { trigger }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(state.backdrop)
        .coordinateSpace(.named(BubbleMenuCoordinateSpace.board))
        .daBinBubbleMenuHost()
    }
}

@MainActor private final class WrappedMenuPopoverFixtureState: ObservableObject {
    @Published var presented = false
    @Published var date: Date
    init(date: Date) { self.date = date }
}

/// Mirrors a menu that closes before opening a calendar anchored to the same
/// control. An inactive outer popover must not erase the menu's anchor.
@MainActor private struct WrappedMenuPopoverFixture: View {
    @ObservedObject var state: WrappedMenuPopoverFixtureState
    let floating: Bool

    var body: some View {
        DaBinMenu(.filters) {
            DaBinMenuAction("Choose date", systemImage: "calendar") { state.presented = true }
                .accessibilityIdentifier("qa-wrapped-menu-date")
        } label: { Label("Date and source", systemImage: "line.3.horizontal.decrease.circle") }
        .accessibilityIdentifier("qa-wrapped-menu")
        .daBinPopover(isPresented: $state.presented, arrowEdge: .bottom, floatingChoices: floating) {
            WorkspaceCalendarPicker(date: state.date, fieldTitle: "Saved date", isPresented: { state.presented }) {
                state.date = $0
            } dismiss: { state.presented = false }
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .daBinBubbleMenuHost()
    }
}

private enum CaptureMenuFixtureSurface: String, CaseIterable {
    case captions, projects, workspace

    func trigger(for capture: Capture) -> String {
        switch self {
        case .captions: return "capture-more-" + capture.id.uuidString
        case .projects: return "qa-project-capture-more"
        case .workspace: return "workspace-more-" + capture.id.uuidString
        }
    }
}

/// Mount the shipping action views, including the real Clipboard/Shelf card's
/// attached-menu owner. A hand-written list would miss hierarchy regressions.
@MainActor private struct CaptureMenuRegressionFixture: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    let surface: CaptureMenuFixtureSurface

    var body: some View {
        Group {
            switch surface {
            case .captions:
                CaptureControls(state: state, capture: capture, includesRemoval: true)
            case .projects:
                DaBinMenu(.capture) {
                    ExplorerCaptureActions(state: state, workspace: state.workspace, capture: capture)
                } label: { Label("Fictional capture actions", systemImage: "ellipsis").padding(6) }
                    .accessibilityIdentifier(surface.trigger(for: capture))
            case .workspace:
                // Production cards live in a scrolling workspace. The attached
                // menu uses that viewport to budget its command-list height.
                ScrollView {
                    WorkspaceItemCard(state: state, workspace: state.workspace, capture: capture)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .daBinBubbleMenuHost()
    }
}

/// Own-window menu tracking and keyboard input. No global input is posted.
@main @MainActor private final class DaBinMenuInteractionTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private var selections = 0
    private var checks = 0

    static func main() {
        // Preserve the last reached fixture if a native tracking loop stalls.
        setbuf(stdout, nil)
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
        print("PHASE: native popup artwork")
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
            print("PHASE: native keyboard popup; dispatches=\(selections)")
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

        print("PHASE: themed SwiftUI menu controls")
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
        func find(_ identifier: String, in scopedRoot: NSView? = nil) -> NSObject? {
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
            let roots = scopedRoot.map { [$0] } ?? [testHost] + NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
            for root in roots {
                if let found = walk(root) { return found }
                for child in NSAccessibility.unignoredChildren(from: [root]) {
                    if let node = child as? NSObject, let found = walk(node) { return found }
                }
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

        // Exercise the real AI form in both overlay hosts. A bare VStack used
        // to let the board show through and allowed nested choices to replace
        // their owning form, so unit checks of the filter alone missed this.
        let artifactPath = ProcessInfo.processInfo.environment["DABIN_AI_FILTER_QA_OUTPUT"]
        print("PHASE: style matrix near source line 615")
        for style in [WorkspaceStyle.orbit, .bubble] {
            for dark in [false, true] {
                for headerHosted in [false, true] {
                    let fixture = AIWorkFilterMenuFixtureState()
                    let formHost = NSHostingView(rootView: AIWorkFilterMenuFixture(state: fixture, headerHosted: headerHosted)
                        .environment(\.daBinWorkspaceStyle, style)
                        .environment(\.colorScheme, dark ? .dark : .light))
                    testHost = formHost
                    window.contentView = formHost
                    window.setContentSize(CGSize(width: 400, height: 640))
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(150))
                    try await click(frame(of: "qa-ai-filter-trigger"))
                    let panelFrame = try await settledFrame(of: "qa-ai-filter-panel")
                    let context = "\(style)-\(dark ? "dark" : "light")-\(headerHosted ? "header" : "board")"
                    try expect(fixture.presented && !panelFrame.isEmpty,
                               "The AI form opens in \(context)")

                    func snapshot() throws -> NSBitmapImageRep {
                        formHost.layoutSubtreeIfNeeded()
                        guard let bitmap = formHost.bitmapImageRepForCachingDisplay(in: formHost.bounds) else {
                            throw CocoaError(.fileReadUnknown)
                        }
                        formHost.cacheDisplay(in: formHost.bounds, to: bitmap)
                        return bitmap
                    }
                    let red = try snapshot()
                    fixture.backdrop = .blue
                    try await Task.sleep(for: .milliseconds(100))
                    let blue = try snapshot()
                    let local = formHost.convert(window.convertFromScreen(panelFrame), from: nil)
                    let scale = CGFloat(red.pixelsWide) / formHost.bounds.width
                    var largestDifference: CGFloat = 0
                    // Compare a grid across the whole readable interior, including
                    // the gaps between controls, against strongly different boards.
                    for x in stride(from: local.minX + 24, through: local.maxX - 24, by: 9) {
                        for y in stride(from: local.minY + 24, through: local.maxY - 24, by: 9) {
                            let px = Int(x * scale), py = Int(y * scale)
                            guard let a = red.colorAt(x: px, y: py)?.usingColorSpace(.sRGB),
                                  let b = blue.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else {
                                throw CocoaError(.fileReadUnknown)
                            }
                            let redDifference = abs(a.redComponent - b.redComponent)
                            let greenDifference = abs(a.greenComponent - b.greenComponent)
                            let blueDifference = abs(a.blueComponent - b.blueComponent)
                            largestDifference = max(largestDifference, max(redDifference, max(greenDifference, blueDifference)))
                        }
                    }
                    try expect(largestDifference <= 2.0 / 255,
                               "The AI form interior is opaque over red/blue boards in \(context), difference \(largestDifference)")
                    if let artifactPath {
                        let directory = URL(fileURLWithPath: artifactPath)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        guard let png = blue.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                        try png.write(to: directory.appendingPathComponent("ai-filter-\(context).png"))
                    }

                    func tap(_ identifier: String) async throws {
                        let target = try await settledFrame(of: identifier)
                        try expect(!target.isEmpty, "\(context) has pointer target \(identifier), form presented: \(fixture.presented)")
                        try await click(target)
                    }
                    try await tap("qa-ai-work-only")
                    try expect(fixture.filter.onlyAIWork && fixture.presented, "AI-only toggles inside the open form in \(context)")
                    try await tap("qa-approved-only")
                    try expect(fixture.filter.approvedOnly && fixture.presented, "Approved-only toggles inside the open form in \(context)")
                    func openChoice(_ picker: String) async throws {
                        let target = frame(of: picker)
                        try expect(!target.isEmpty, "\(context) has picker \(picker)")
                        try await click(CGRect(x: target.maxX - 20, y: target.minY, width: 16, height: target.height))
                        if let artifactPath, let png = try snapshot().representation(using: .png, properties: [:]) {
                            try png.write(to: URL(fileURLWithPath: artifactPath).appendingPathComponent("ai-choice-\(context)-\(picker).png"))
                        }
                        try expect(fixture.presented && find("bubble-action-menu") != nil,
                                   "The choice page opens inside its retained AI form in \(context), presented \(fixture.presented), form \(find("qa-ai-filter-panel") != nil), menu \(find("bubble-action-menu") != nil), picker \(target)")
                    }
                    func choose(_ picker: String, _ option: String) async throws {
                        try await openChoice(picker)
                        try await tap(option)
                        try expect(fixture.presented && find("qa-ai-filter-panel") != nil,
                                   "A nested choice keeps its AI form mounted in \(context)")
                    }
                    try await openChoice("qa-ai-tool-picker")
                    try await keyAndSettle(123, "\u{f702}")
                    try expect(fixture.presented && find("qa-ai-filter-panel") != nil && fixture.filter.tool == nil,
                               "Back returns from the choice page without changing its filter in \(context)")
                    try await choose("qa-ai-tool-picker", "AI tool-choice-Optional(\"Codex\")")
                    try expect(fixture.filter.tool == "Codex", "The tool choice changes the bound filter in \(context)")
                    try await choose("qa-mcp-server-picker", "MCP server-choice-Optional(\"Files\")")
                    try expect(fixture.filter.mcpServer == "Files", "The server choice changes the bound filter in \(context)")
                    window.setContentSize(CGSize(width: 780, height: 640))
                    try await Task.sleep(for: .milliseconds(120))
                    try expect(fixture.presented && !frame(of: "qa-ai-filter-clear").isEmpty,
                               "The open AI form retains its controls after resize in \(context)")
                    try await tap("qa-ai-filter-clear")
                    try expect(!fixture.filter.isActive && fixture.presented, "Clear removes every AI refinement in \(context)")
                    try await tap("qa-ai-filter-close")
                    try expect(!fixture.presented && find("qa-ai-filter-panel") == nil, "Close dismisses the AI form in \(context)")
                    try await click(frame(of: "qa-ai-filter-trigger"))
                    let outside = window.convertToScreen(CGRect(x: 730, y: 30, width: 20, height: 20))
                    try await click(outside)
                    try expect(!fixture.presented, "An outside click dismisses the AI form after submenu use in \(context)")
                    try await click(frame(of: "qa-ai-filter-trigger"))
                    try await keyAndSettle(53, "\u{1b}")
                    try expect(!fixture.presented && find("qa-ai-filter-panel") == nil, "Escape dismisses the AI form in \(context)")
                }
            }
        }

        // Exercise actual production forms, not only a standalone calendar.
        // Their smaller native popover used to clip a calendar's inline overlay.
        let fixtureRoot = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinNestedFormQA-\(UUID())")
        let suiteName = "DaBinNestedFormQA.\(UUID())"
        let nestedDefaults = UserDefaults(suiteName: suiteName)!
        let store = try CaptureStore(root: fixtureRoot, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: nestedDefaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: nestedDefaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Nested form QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        let menuPasteboard = NSPasteboard.withUniqueName()
        var menuCopyWrites = 0
        let menuClipboard = CaptureClipboardService(writer: { payload in
            menuCopyWrites += 1
            guard payload.items.count == 1, case .text(let text) = payload.items[0] else { return false }
            menuPasteboard.clearContents()
            return menuPasteboard.setString(text, forType: .string)
        })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: MenuFixtureReminderClient()), autoCapture: auto,
            captureClipboard: menuClipboard, aiWorkSync: AIWorkSyncController(store: store, defaults: nestedDefaults))
        defer {
            auto.shutdown(); previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            store.cancelArchiveRepair(); nestedDefaults.removePersistentDomain(forName: suiteName)
            menuPasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: fixtureRoot)
        }
        let task = try store.createTask(text: "Review the fictional client proposal")
        _ = try await store.importData(Data("Fictional menu fixture".utf8), filename: "Fictional source.txt",
            receipt: .automatic(.automaticClipboard, sourceApplicationName: "Fictional Editor"))
        let calendar = Calendar.current
        func date(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2025, month: month, day: day, hour: 12))!
        }
        func pressControl(_ identifier: String) async throws {
            let target = try await settledFrame(of: identifier)
            guard !target.isEmpty, let destination = owner(of: identifier) else {
                throw NSError(domain: "DaBinMenuInteractionTests", code: 400,
                    userInfo: [NSLocalizedDescriptionKey: "Missing nested form action \(identifier)"])
            }
            // Choice labels can expose their containing HStack. Its trailing
            // portion belongs to the actual trigger, never its static title.
            let screenPoint = NSPoint(x: target.maxX - min(18, target.width / 2), y: target.midY)
            let point = destination.convertPoint(fromScreen: screenPoint)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: destination.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { throw CocoaError(.coderInvalidValue) }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        func owner(of identifier: String) -> NSWindow? {
            NSApp.windows.first { candidate in
                candidate.isVisible && candidate.contentView.map { find(identifier, in: $0) != nil } == true
            }
        }
        func keyInActiveWindow(_ code: UInt16, _ characters: String) async throws {
            let active = NSApp.keyWindow ?? window
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: active.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
                throw CocoaError(.coderInvalidValue)
            }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(150))
        }
        func checkFilterFooter(parent: NSWindow, context: String) async throws {
            guard let content = parent.contentView else { throw CocoaError(.coderValueNotFound) }
            let visible = parent.convertToScreen(content.convert(content.bounds, to: nil)).insetBy(dx: -1, dy: -1)
            var frames: [CGRect] = []
            for id in ["search-clear-filters", "search-filters-done"] {
                let frame = try await settledFrame(of: id)
                try expect(frame.width >= 31 && frame.height >= 31 && visible.contains(frame),
                           "\(context): \(id) is a reachable 32-point command inside its real filter form")
                for other in frames {
                    let overlap = frame.intersection(other)
                    try expect(overlap.isNull || overlap.width <= 1 || overlap.height <= 1,
                               "\(context): filter footer actions have separate hit regions")
                }
                frames.append(frame)
            }
            if let artifactPath, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: artifactPath).appendingPathComponent("search-footer-\(context).png"))
                }
            }
        }
        func checkCalendar(parent: NSWindow, context: String) async throws {
            _ = try await settledFrame(of: "field-date-picker")
            guard let calendarWindow = owner(of: "field-date-picker"), let content = calendarWindow.contentView else {
                throw NSError(domain: "DaBinMenuInteractionTests", code: 401,
                    userInfo: [NSLocalizedDescriptionKey: "Nested calendar did not open in \(context)"])
            }
            try expect(calendarWindow !== parent && calendarWindow !== window && parent.isVisible,
                       "\(context) retains its parent and gives the child calendar a separate natural-size surface")
            let visible = calendarWindow.convertToScreen(content.convert(content.bounds, to: nil)).insetBy(dx: -2, dy: -2)
            for id in ["project-calendar-day-2025-03-01", "project-calendar-day-2025-03-31", "project-calendar-prev", "project-calendar-next"] {
                let target = try await settledFrame(of: id)
                try expect(!target.isEmpty && visible.contains(target),
                           "\(context) displays the full first/last calendar rows and month navigation: \(id), \(target), \(visible)")
            }
            if let artifactPath, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: artifactPath).appendingPathComponent("nested-calendar-\(context).png"))
                }
            }
        }

        print("PHASE: style matrix near source line 835")
        for style in [WorkspaceStyle.orbit, .bubble] {
            for width: CGFloat in [320, 380, 400, 1024] {
                let dark = width == 1024
                let context = "\(style)-\(Int(width))-\(dark ? "dark" : "light")"
                state.clearSearchFilters()
                state.setSearchRange(start: date(3, 15), end: date(3, 20))
                state.searchAllDates()
                let content = SearchFiltersControl(state: state)
                    .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .daBinBubbleMenuHost().environment(\.daBinWorkspaceStyle, style)
                    .preferredColorScheme(dark ? .dark : .light)
                let formHost = NSHostingView(rootView: content)
                testHost = formHost
                window.contentView = formHost
                window.setContentSize(CGSize(width: width, height: 580))
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                formHost.appearance = window.appearance
                window.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(100))
                try await pressControl("search-filters")
                guard let parent = owner(of: "search-filters-popover") else { throw CocoaError(.coderValueNotFound) }
                try await checkFilterFooter(parent: parent, context: context + "-all-dates")
                try await pressControl("search-date-mode")
                try await pressControl("Saved date-choice-range")
                try expect(find("search-range-start") != nil && find("search-range-end") != nil && parent.isVisible,
                           "Between dates exposes both date fields without closing the \(context) filter form")
                try await checkFilterFooter(parent: parent, context: context + "-between-dates")
                try await pressControl("search-range-start")
                try await checkCalendar(parent: parent, context: context)
                try await pressControl("project-calendar-next")
                try expect(find("project-calendar-day-2025-04-30") != nil, "The nested calendar changes months in \(context)")
                try await pressControl("project-calendar-prev")
                try await pressControl("project-calendar-day-2025-03-10")
                try expect(find("field-date-picker") == nil && parent.isVisible
                    && calendar.isDate(state.searchRangeStartDay, inSameDayAs: date(3, 10)),
                    "Choosing From updates the range and returns to the retained form in \(context)")
                try await pressControl("search-range-end")
                try await pressControl("project-calendar-day-2025-03-25")
                try expect(find("field-date-picker") == nil && parent.isVisible
                    && calendar.isDate(state.searchRangeEndDay, inSameDayAs: date(3, 25)),
                    "Choosing Through includes the final day and returns to the retained form in \(context)")
                let start = state.searchRangeStartDay, end = state.searchRangeEndDay
                try await pressControl("search-range-start")
                try await keyInActiveWindow(53, "\u{1b}")
                let calendarDismissed = find("field-date-picker") == nil && parent.isVisible
                let datesRetained = state.searchRangeStartDay == start && state.searchRangeEndDay == end
                try expect(calendarDismissed && datesRetained,
                    "Escape closes only the nested calendar and preserves both range dates in \(context)")
                try await pressControl("search-source-picker")
                try await pressControl("Source application-choice-Fictional Editor")
                try expect(parent.isVisible && state.searchSource == "Fictional Editor" && find("search-range-start") != nil,
                           "A source choice retains the complete \(context) search form")
                try await pressControl("search-ai-tool-picker")
                try await pressControl("AI tool-choice-Optional(\"Codex\")")
                try expect(parent.isVisible && state.searchAIWorkFilter.tool == "Codex" && find("search-range-end") != nil,
                           "An AI tool choice retains the complete \(context) search form")
                // The opener is outside the native filter popover. A first
                // outside click dismisses without changing its selected dates.
                try await click(window.convertToScreen(CGRect(x: width - 35, y: 20, width: 15, height: 15)))
                let filterDismissed = find("search-filters-popover") == nil
                let outsideDatesRetained = state.searchRangeStartDay == start && state.searchRangeEndDay == end
                try expect(filterDismissed && outsideDatesRetained,
                           "Outside dismissal preserves the date filter in \(context)")
            }

            task.setTaskPlanning(TaskPlanning(plannedDay: "2025-03-15", plannedTime: "09:30"))
            try store.save(captures: [task])
            let taskHost = NSHostingView(rootView: TaskFocusControls(state: state, capture: task)
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .daBinBubbleMenuHost().environment(\.daBinWorkspaceStyle, style))
            testHost = taskHost; window.contentView = taskHost
            window.setContentSize(CGSize(width: 400, height: 580)); window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(100))
            try await pressControl("task-focus-schedule-" + task.id.uuidString)
            guard let schedule = owner(of: "task-focus-schedule-form") else { throw CocoaError(.coderValueNotFound) }
            try await pressControl("task-focus-schedule-date")
            try await checkCalendar(parent: schedule, context: "schedule-\(style)")
            try await pressControl("project-calendar-day-2025-03-19")
            try expect(schedule.isVisible && task.taskPlanning?.plannedDay == "2025-03-15",
                       "The \(style) schedule date remains a draft until Save")
            try await pressControl("task-focus-schedule-save")
            try expect(find("task-focus-schedule-form") == nil && task.taskPlanning?.plannedDay == "2025-03-19"
                && task.taskPlanning?.plannedTime == "09:30", "Save preserves the local time and stores the chosen \(style) workday")
        }

        print("PHASE: style matrix near source line 920")
        for style in [WorkspaceStyle.orbit, .bubble] {
            for floating in [false, true] {
                let wrapped = WrappedMenuPopoverFixtureState(date: date(3, 15))
                let wrappedHost = NSHostingView(rootView: WrappedMenuPopoverFixture(state: wrapped, floating: floating)
                    .environment(\.daBinWorkspaceStyle, style))
                testHost = wrappedHost; window.contentView = wrappedHost
                window.setContentSize(CGSize(width: 400, height: 580)); window.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(100))
                let context = "\(style) wrapped \(floating ? "inline" : "native") calendar"
                try await pressControl("qa-wrapped-menu")
                try expect(find("qa-wrapped-menu-date") != nil && !wrapped.presented,
                           "An inactive \(context) preserves its wrapped menu's anchor request")
                try await pressControl("qa-wrapped-menu-date")
                try expect(wrapped.presented && find("bubble-action-menu") == nil && find("field-date-picker") != nil,
                           "The menu closes and opens its \(context) on the same trigger")
                try expect((owner(of: "field-date-picker") === window) == floating,
                           "The \(context) uses the requested native or inline presentation")
                try await pressControl("project-calendar-day-2025-03-21")
                try expect(!wrapped.presented && calendar.isDate(wrapped.date, inSameDayAs: date(3, 21)),
                           "Choosing a day in the \(context) applies once and closes the calendar")
                try await pressControl("qa-wrapped-menu")
                try expect(find("qa-wrapped-menu-date") != nil, "The wrapped menu reopens after the \(context) closes")
                try await keyInActiveWindow(53, "\u{1b}")
                try expect(find("bubble-action-menu") == nil && !wrapped.presented,
                           "Escape closes the reopened menu without opening its \(context)")
            }
        }

        // Exercise the real root chat menu beside a live field editor. The
        // empty all-projects scope has Import immediately after the search.
        var chatBackCount = 0
        let chats = NSHostingView(rootView: AIProjectChatsView(state: state, project: nil, close: { chatBackCount += 1 })
            .daBinBubbleMenuHost().environment(\.daBinWorkspaceStyle, .devin).defaultAppStorage(nestedDefaults))
        testHost = chats; window.contentView = chats
        window.setContentSize(CGSize(width: 400, height: 520)); window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(180))
        let search = find("project-ai-chats-search", in: chats)
        guard let field = (search as? NSTextField) ?? (search as? NSCell)?.controlView as? NSTextField,
              window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
            throw CocoaError(.coderValueNotFound)
        }
        editor.insertText("Keep my filter", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await keyInActiveWindow(48, "\t")
        try await keyInActiveWindow(49, " ")
        try expect(find("project-ai-chats-connect-codex", in: chats) != nil,
                   "Tab from search and Space open the actual project chat import choices")
        try await keyInActiveWindow(53, "\u{1b}")
        try expect(chatBackCount == 0 && field.stringValue == "Keep my filter" && find("bubble-action-menu", in: chats) == nil,
                   "Escape dismisses only the chat import choices and preserves the search")
        try await keyInActiveWindow(36, "\r")
        try expect(find("project-ai-chats-import-claude", in: chats) != nil,
                   "Return reopens the import menu from the restored toolbar focus")
        try await keyInActiveWindow(53, "\u{1b}")
        try await keyInActiveWindow(53, "\u{1b}")
        try expect(chatBackCount == 1, "Escape from the unobstructed chat list goes Back once")

        // Inspect only this process's mounted menu. Deduplicating a physical
        // frame avoids counting SwiftUI's wrapper and button accessibility
        // objects twice, while still detecting extra visible action rows.
        func menuAttribute(_ node: NSObject, _ selectorName: String, fallback: String) -> Any? {
            let selector = NSSelectorFromString(selectorName)
            if node.responds(to: selector), let value = node.perform(selector)?.takeUnretainedValue() { return value }
            let read = NSSelectorFromString("accessibilityAttributeValue:")
            let names = NSSelectorFromString("accessibilityAttributeNames")
            guard node.responds(to: read), node.responds(to: names),
                  (node.perform(names)?.takeUnretainedValue() as? [String])?.contains(fallback) == true else { return nil }
            return node.perform(read, with: fallback as NSString)?.takeUnretainedValue()
        }
        func menuLabel() -> String? {
            guard let node = find("bubble-action-menu") else { return nil }
            return menuAttribute(node, "accessibilityLabel", fallback: "AXDescription") as? String
        }
        func menuNodes(includeRawViews: Bool = false) -> [(node: NSObject, ancestors: [String])] {
            guard let root = find("bubble-action-menu") else { return [] }
            var visited = Set<ObjectIdentifier>()
            var result: [(node: NSObject, ancestors: [String])] = []
            func walk(_ node: NSObject, ancestors: [String]) {
                guard visited.insert(ObjectIdentifier(node)).inserted else { return }
                result.append((node, ancestors))
                let role = menuAttribute(node, "accessibilityRole", fallback: "AXRole") as? String ?? ""
                var children = ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"]
                    .flatMap { name -> [NSObject] in
                        let selector = NSSelectorFromString(name)
                        return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? [] : []
                    }
                children.append(contentsOf: menuAttribute(node, "accessibilityChildren", fallback: "AXChildren") as? [NSObject] ?? [])
                // Raw subviews also contain implementation-only scroll controls
                // and hidden event monitors. They belong in diagnostics, not in
                // the user-facing accessibility action list.
                if includeRawViews { children.append(contentsOf: (node as? NSView)?.subviews ?? []) }
                else { children = NSAccessibility.unignoredChildren(from: children).compactMap { $0 as? NSObject } }
                children.forEach { walk($0, ancestors: ancestors + [role]) }
            }
            walk(root, ancestors: [])
            return result
        }
        func menuNodeFrame(_ node: NSObject) -> CGRect {
            let selector = NSSelectorFromString("accessibilityFrame")
            guard node.responds(to: selector) else { return .zero }
            typealias FrameGetter = @convention(c) (AnyObject, Selector) -> NSRect
            return unsafeBitCast(node.method(for: selector), to: FrameGetter.self)(node, selector)
        }
        func menuNodeTitle(_ node: NSObject) -> String {
            [menuAttribute(node, "accessibilityLabel", fallback: "AXDescription"),
             menuAttribute(node, "accessibilityTitle", fallback: "AXTitle")]
                .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
        }
        func menuRows() -> [(title: String, frame: CGRect)] {
            var frames = Set<String>()
            var rows: [(title: String, frame: CGRect)] = []
            for entry in menuNodes() where !entry.ancestors.contains("AXScrollBar") {
                guard menuAttribute(entry.node, "accessibilityRole", fallback: "AXRole") as? String == "AXButton" else { continue }
                let rect = menuNodeFrame(entry.node)
                // An exposed unnamed button remains an action and fails the
                // row-count/name checks; never discard it merely for no label.
                if !rect.isEmpty, frames.insert(NSStringFromRect(rect)).inserted {
                    rows.append((menuNodeTitle(entry.node), rect))
                }
            }
            return rows
        }
        func menuDiagnostic() -> String {
            [false, true].map { raw in
                let nodes = menuNodes(includeRawViews: raw).map { entry in
                    let node = entry.node
                    func boolean(_ name: String) -> String {
                        let selector = NSSelectorFromString(name)
                        guard node.responds(to: selector) else { return "unavailable" }
                        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
                        return String(unsafeBitCast(node.method(for: selector), to: Getter.self)(node, selector))
                    }
                    let role = menuAttribute(node, "accessibilityRole", fallback: "AXRole") as? String ?? ""
                    let subrole = menuAttribute(node, "accessibilitySubrole", fallback: "AXSubrole") as? String ?? ""
                    let id = menuAttribute(node, "accessibilityIdentifier", fallback: "AXIdentifier") as? String ?? ""
                    let hidden = (node as? NSView).map { String($0.isHiddenOrHasHiddenAncestor) } ?? "not a view"
                    return "class=\(type(of: node)) role=\(role) subrole=\(subrole) id=\(id) label=\(menuNodeTitle(node).debugDescription) frame=\(menuNodeFrame(node)) element=\(boolean("isAccessibilityElement")) axHidden=\(boolean("isAccessibilityHidden")) viewHidden=\(hidden) ancestors=\(entry.ancestors)"
                }
                return (raw ? "RAW IMPLEMENTATION TREE" : "EXPOSED ACCESSIBILITY TREE") + "\n" + nodes.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }
        func clickMenuRow(_ titles: [String], context: String) async throws {
            guard let row = menuRows().first(where: { titles.contains($0.title) }) else {
                throw NSError(domain: "DaBinMenuInteractionTests", code: 402, userInfo: [NSLocalizedDescriptionKey:
                    "Missing \(titles) in \(context): \(menuRows().map(\.title))"])
            }
            try await click(row.frame)
        }

        let fictionalProject = "Fictional Menu Studio"
        try state.workspace.createProject(name: fictionalProject, colorHex: "336699")
        var focusRequests: [String?] = []
        let focusSubscription = state.$detailFocus.dropFirst().sink { focusRequests.append($0) }
        defer { focusSubscription.cancel() }
        let captureArtifactPath = ProcessInfo.processInfo.environment["DABIN_CAPTURE_MENU_QA_OUTPUT"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCaptureMenuQA-\(UUID())").path
        print("Capture menu diagnostics: \(captureArtifactPath)")
        print("PHASE: style matrix near source line 1076")
        for style in [WorkspaceStyle.orbit, .bubble] {
            for dark in [false, true] {
                for width: CGFloat in [400, 1060] {
                    for surface in CaptureMenuFixtureSurface.allCases {
                        let capture = try store.capture(text: "Fictional menu content for \(surface.rawValue)")[0]
                        let source = capture.originalText
                        let context = "\(surface.rawValue)-\(style)-\(Int(width))-\(dark ? "dark" : "light")"
                        print("PHASE: capture menu \(context)")
                        state.workspace.mode = dark ? .shelf : .clipboard
                        if surface == .workspace, dark { try state.workspace.setOnShelf([capture.id], included: true) }
                        let captureHost = NSHostingView(rootView: CaptureMenuRegressionFixture(state: state, capture: capture, surface: surface)
                            .environment(\.daBinWorkspaceStyle, style)
                            .preferredColorScheme(dark ? .dark : .light))
                        testHost = captureHost; window.contentView = captureHost
                        window.setContentSize(CGSize(width: width, height: 760))
                        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        captureHost.appearance = window.appearance
                        window.makeKeyAndOrderFront(nil)
                        try await Task.sleep(for: .milliseconds(120))

                        func openCaptureMenu() async throws {
                            try await pressControl(surface.trigger(for: capture))
                            _ = try await settledFrame(of: "bubble-action-menu")
                            try expect(menuLabel() == DaBinMenuHeading.capture.rawValue, "\(context) opens its production capture menu")
                        }
                        func openGroup(_ name: String, _ id: String) async throws {
                            try await openCaptureMenu()
                            try await pressControl("capture-menu-\(id)-" + capture.id.uuidString)
                            try expect(menuLabel() == name, "\(context) opens the named \(name) group")
                        }
                        try await openCaptureMenu()
                        let rootFrame = try await settledFrame(of: "bubble-action-menu")
                        let rows = menuRows()
                        // Save the failing state before any assertion can leave
                        // the fixture, including hidden/raw AX nodes for diagnosis.
                        let directory = URL(fileURLWithPath: captureArtifactPath)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try menuDiagnostic().write(to: directory.appendingPathComponent("capture-menu-\(context).txt"), atomically: true, encoding: .utf8)
                        if let bitmap = captureHost.bitmapImageRepForCachingDisplay(in: captureHost.bounds) {
                            captureHost.cacheDisplay(in: captureHost.bounds, to: bitmap)
                            if let png = bitmap.representation(using: .png, properties: [:]) {
                                try png.write(to: directory.appendingPathComponent("capture-menu-\(context).png"))
                            }
                        }
                        try expect(rows.count == 6 && rows.allSatisfy { !$0.title.isEmpty && rootFrame.insetBy(dx: -1, dy: -1).contains($0.frame) },
                                   "\(context) shows all six primary choices without scrolling: \(rows.map(\.title))")
                        for (id, name) in [("edit", "Edit & plan"), ("organize", "Organize"), ("files", "File & details")] {
                            let target = frame(of: "capture-menu-\(id)-" + capture.id.uuidString)
                            try expect(!target.isEmpty && rootFrame.insetBy(dx: -1, dy: -1).contains(target)
                                && rows.contains { $0.title == name }, "\(context) names its visible \(name) destination")
                        }
                        try expect(!rows.contains { ["Rename", "Comment", "Reminder", "Source and file details", "More actions"].contains($0.title) },
                                   "\(context) keeps editing and file commands inside their named groups")
                        let copiesBefore = menuCopyWrites
                        try await keyInActiveWindow(115, "\u{f729}") // Home selects Copy.
                        try await keyInActiveWindow(36, "\r")
                        try expect(find("bubble-action-menu") == nil && menuCopyWrites == copiesBefore + 1
                            && menuPasteboard.string(forType: .string) == source,
                            "\(context) invokes Copy exactly once into its private pasteboard and closes")

                        try await openCaptureMenu()
                        try await keyInActiveWindow(115, "\u{f729}")
                        try await keyInActiveWindow(125, "\u{f701}")
                        try await keyInActiveWindow(125, "\u{f701}")
                        try await keyInActiveWindow(124, "\u{f703}")
                        try expect(menuLabel() == "Edit & plan", "\(context) reaches editing with Down and Right")
                        try await keyInActiveWindow(123, "\u{f702}")
                        try expect(menuLabel() == DaBinMenuHeading.capture.rawValue, "\(context) uses Left to return to primary choices")
                        try await pressControl("capture-menu-organize-" + capture.id.uuidString)
                        try expect(menuLabel() == "Organize", "\(context) reaches organization with a physical click")
                        try await keyInActiveWindow(53, "\u{1b}")
                        try expect(menuLabel() == DaBinMenuHeading.capture.rawValue, "\(context) uses Escape to leave one group")
                        try await pressControl("capture-menu-files-" + capture.id.uuidString)
                        if width == 400 {
                            try menuDiagnostic().write(to: directory.appendingPathComponent("capture-menu-files-\(context).txt"), atomically: true, encoding: .utf8)
                            if let bitmap = captureHost.bitmapImageRepForCachingDisplay(in: captureHost.bounds) {
                                captureHost.cacheDisplay(in: captureHost.bounds, to: bitmap)
                                if let png = bitmap.representation(using: .png, properties: [:]) {
                                    try png.write(to: directory.appendingPathComponent("capture-menu-files-\(context).png"))
                                }
                            }
                        }
                        try expect(menuLabel() == "File & details" && menuRows().contains { $0.title == "Source and file details" },
                                   "\(context) keeps source details reachable in the file group")
                        try await keyInActiveWindow(53, "\u{1b}")
                        try await keyInActiveWindow(53, "\u{1b}")
                        try expect(find("bubble-action-menu") == nil && menuCopyWrites == copiesBefore + 1 && !capture.isTask,
                                   "\(context) leaves the complete stack without dispatching another action")

                        // The larger variants above cover placement and navigation;
                        // exercise each production command at the compact width.
                        guard width == 400 else { continue }
                        let focusActions: [(titles: [String], focus: String)] =
                            (surface == .workspace ? [] : [(["Rename", "Edit caption title…"], "caption-title")])
                            + [(["Comment", "Comments…"], "comment"), (["Reminder", "Add reminder", "Edit reminder"], "reminder")]
                        for action in focusActions {
                            try await openGroup("Edit & plan", "edit")
                            focusRequests.removeAll()
                            try await clickMenuRow(action.titles, context: context)
                            try expect(find("bubble-action-menu") == nil && state.selectedCapture?.id == capture.id
                                && state.detailFocus == action.focus && focusRequests == [action.focus],
                                "\(context) opens \(action.focus) exactly once for the same capture")
                        }
                        try await openGroup("File & details", "files")
                        focusRequests.removeAll()
                        try await clickMenuRow(["Source and file details"], context: context)
                        try expect(state.detailFocus == "details" && focusRequests == ["details"] && find("bubble-action-menu") == nil,
                                   "\(context) opens source details exactly once")

                        if surface != .workspace {
                            try await openGroup("Organize", "organize")
                            try await clickMenuRow([DaBinMenuHeading.projectChoice.rawValue, "File to project"], context: context)
                            try expect(menuLabel() == DaBinMenuHeading.projectChoice.rawValue, "\(context) opens the nested project choices")
                            try await keyInActiveWindow(123, "\u{f702}")
                            try expect(menuLabel() == "Organize" && capture.projectName == nil,
                                       "\(context) returns from project choices without filing")
                            try await clickMenuRow([DaBinMenuHeading.projectChoice.rawValue, "File to project"], context: context)
                            var projectWrites = 0
                            store.failureInjector = { if $0 == .beforeMetadataSave { projectWrites += 1 } }
                            try await clickMenuRow([fictionalProject], context: context)
                            store.failureInjector = nil
                            try expect(capture.projectName == fictionalProject && projectWrites == 1 && find("bubble-action-menu") == nil,
                                       "\(context) files the capture exactly once from the nested group")
                            try await openGroup("Organize", "organize")
                            try await clickMenuRow(["Archive…"], context: context)
                            try expect(state.pendingCardManagement?.captureIDs == [capture.id]
                                && state.pendingCardManagement?.action == .archive && store.captures.contains { $0.id == capture.id },
                                "\(context) retains the archive confirmation and the original capture")
                            state.pendingCardManagement = nil
                        }
                        if surface != .captions {
                            let wasOnShelf = state.workspace.shelfCaptureIDs.contains(capture.id)
                            try await openGroup("Organize", "organize")
                            var shelfWrites = 0
                            state.workspace.failureInjector = { shelfWrites += 1 }
                            try await clickMenuRow(["Add to shelf", "Remove from shelf; keep capture"], context: context)
                            state.workspace.failureInjector = nil
                            try expect(state.workspace.shelfCaptureIDs.contains(capture.id) != wasOnShelf && shelfWrites == 1
                                && find("bubble-action-menu") == nil, "\(context) toggles shelf membership exactly once")
                        }
                        if surface == .workspace {
                            try await openGroup("Organize", "organize")
                            try await clickMenuRow(["Save as snippet…"], context: context)
                            try expect(find("workspace-snippet-editor-" + capture.id.uuidString) != nil && find("bubble-action-menu") == nil,
                                       "\(context) preserves the snippet editor behind Organize")
                            try await pressControl("workspace-snippet-cancel-" + capture.id.uuidString)
                            try expect(state.workspace.snippetName(for: capture.id) == nil,
                                       "\(context) cancels snippet naming without changing the capture")
                        }
                        try await openCaptureMenu()
                        try await clickMenuRow(["Move to Recently Deleted", "Move to Recently Deleted…"], context: context)
                        try expect(state.pendingRemoval?.id == capture.id && store.captures.contains { $0.id == capture.id }
                            && find("bubble-action-menu") == nil, "\(context) leaves deletion as a separate confirmation")
                        state.pendingRemoval = nil
                        try await openCaptureMenu()
                        var taskWrites = 0
                        store.failureInjector = { if $0 == .beforeMetadataSave { taskWrites += 1 } }
                        try await keyInActiveWindow(115, "\u{f729}")
                        try await keyInActiveWindow(125, "\u{f701}")
                        try await keyInActiveWindow(36, "\r")
                        store.failureInjector = nil
                        try expect(capture.isTask && capture.originalText == source && taskWrites == 1 && find("bubble-action-menu") == nil,
                                   "\(context) turns the original capture into a task with one saved mutation")
                        // Conversion inserts the task status and Undo controls
                        // into the real Workspace card. Wait for that card's
                        // geometry and closed menu state before opening again.
                        let conversionDeadline = Date().addingTimeInterval(2)
                        var priorConvertedFrame = CGRect.zero
                        var stableConvertedFrames = 0
                        while Date() < conversionDeadline, stableConvertedFrames < 3 {
                            captureHost.layoutSubtreeIfNeeded()
                            var convertedFrame = frame(of: surface.trigger(for: capture))
                            if surface == .workspace {
                                convertedFrame = convertedFrame.union(frame(of: "capture-task-status-" + capture.id.uuidString))
                                    .union(frame(of: "capture-conversion-undo-" + capture.id.uuidString))
                            }
                            if !convertedFrame.isEmpty, convertedFrame == priorConvertedFrame, find("bubble-action-menu") == nil {
                                stableConvertedFrames += 1
                            } else { stableConvertedFrames = 0 }
                            priorConvertedFrame = convertedFrame
                            if stableConvertedFrames < 3 { try await Task.sleep(for: .milliseconds(40)) }
                        }
                        try expect(stableConvertedFrames == 3, "\(context) settles its converted card before reopening task actions")
                        try await openCaptureMenu()
                        let completionRows = menuRows()
                        try expect(completionRows.count == 6 && Array(completionRows.prefix(2).map(\.title)) == ["Copy", "Complete task"],
                                   "\(context) replaces conversion with completion in the second primary position: \(completionRows.map(\.title))")
                        taskWrites = 0
                        var completionDispatches = 0
                        let previousCompletion = state.onTaskCompleted
                        state.onTaskCompleted = { completionDispatches += 1 }
                        func completionState() -> String {
                            "completed=\(capture.isCompleted), taskWrites=\(taskWrites), completionCallbacks=\(completionDispatches), menuPresent=\(find("bubble-action-menu") != nil), menuLabel=\(menuLabel() ?? "none"), navigationBlocked=\(state.isNavigationBlocked), keyWindowMatches=\(NSApp.keyWindow === window), status=\(state.status?.text ?? "none"), rows=\(menuRows())"
                        }
                        func saveCompletionState(_ stage: String) throws {
                            let stem = "capture-menu-completion-\(stage)-\(context)"
                            try (completionState() + "\n\n" + menuDiagnostic()).write(
                                to: directory.appendingPathComponent(stem + ".txt"), atomically: true, encoding: .utf8)
                            if let bitmap = captureHost.bitmapImageRepForCachingDisplay(in: captureHost.bounds) {
                                captureHost.cacheDisplay(in: captureHost.bounds, to: bitmap)
                                if let png = bitmap.representation(using: .png, properties: [:]) {
                                    try png.write(to: directory.appendingPathComponent(stem + ".png"))
                                }
                            }
                        }
                        // Keyboard navigation addresses the command itself while
                        // the attached card finishes its visual entrance. Physical
                        // pointer coverage remains above for every named group and
                        // its editing, organization, file and removal actions.
                        try await keyInActiveWindow(115, "\u{f729}")
                        try await keyInActiveWindow(125, "\u{f701}")
                        let focusedMenuTitles = menuNodes().compactMap { entry -> String? in
                            let selector = NSSelectorFromString("isAccessibilityFocused")
                            guard entry.node.responds(to: selector) else { return nil }
                            typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
                            guard unsafeBitCast(entry.node.method(for: selector), to: Getter.self)(entry.node, selector) else { return nil }
                            let title = menuNodeTitle(entry.node)
                            return title.isEmpty ? nil : title
                        }
                        try expect(NSApp.keyWindow === window && !(window.firstResponder is NSTextView)
                            && menuLabel() == DaBinMenuHeading.capture.rawValue
                            && (focusedMenuTitles.isEmpty || focusedMenuTitles.contains("Complete task")),
                            "\(context) retains keyboard ownership for the second primary action; focused menu elements: \(focusedMenuTitles)")
                        try saveCompletionState("before")
                        store.failureInjector = { if $0 == .beforeMetadataSave { taskWrites += 1 } }
                        let completionStarted = Date()
                        try await keyInActiveWindow(36, "\r")
                        let initialCompletionState = completionState()
                        try saveCompletionState("after-return")
                        // An attached card releases its command ownership before
                        // its retracting view finishes layout/animation. Observe
                        // the actual dismissal, never resend the action or relax
                        // its one-write/one-callback requirement.
                        let completionDeadline = completionStarted.addingTimeInterval(2)
                        while Date() < completionDeadline,
                              !(capture.isCompleted && find("bubble-action-menu") == nil), taskWrites <= 1 {
                            try await Task.sleep(for: .milliseconds(40))
                        }
                        let completionElapsed = Date().timeIntervalSince(completionStarted)
                        try saveCompletionState("settled")
                        store.failureInjector = nil
                        state.onTaskCompleted = previousCompletion
                        try expect(capture.isCompleted && taskWrites == 1 && completionDispatches == 1 && find("bubble-action-menu") == nil,
                                   "\(context) completes its task exactly once after \(completionElapsed)s; initial: \(initialCompletionState); final: \(completionState())")
                    }
                }
            }
        }

        // Repeated client task names need a visible project distinction. Use
        // the shipping card/menu, not a replacement list or direct store call.
        let firstDestination = try store.createTask(text: "Review delivery", projectName: "Fictional Amber")
        let secondDestination = try store.createTask(text: "Review delivery", projectName: "Fictional Cobalt")
        print("PHASE: style matrix near source line 1329")
        for style in [WorkspaceStyle.orbit, .bubble] {
            for width: CGFloat in [380, 760] {
                let context = "attachment-\(style.rawValue)-\(Int(width))"
                let bytes = Data("Exact client file for \(context)".utf8)
                let source = try await store.importData(bytes, filename: context + ".bin")
                let originalDate = source.capturedAt
                let originalIDs = Set(store.captures.map(\.id))
                let intended = width == 380 ? secondDestination : firstDestination
                let other = width == 380 ? firstDestination : secondDestination
                let intendedBefore = Set(store.attachments(for: intended).map(\.id))
                let otherBefore = Set(store.attachments(for: other).map(\.id))
                let routeBefore = state.route
                let host = NSHostingView(rootView: CaptureMenuRegressionFixture(state: state, capture: source, surface: .workspace)
                    .environment(\.daBinWorkspaceStyle, style).preferredColorScheme(.light))
                testHost = host; window.contentView = host
                window.setContentSize(CGSize(width: width, height: 760))
                window.appearance = NSAppearance(named: .aqua); host.appearance = window.appearance
                window.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(120))
                let trigger = CaptureMenuFixtureSurface.workspace.trigger(for: source)
                func openAttachmentChoices() async throws {
                    try await pressControl(trigger)
                    try await pressControl("capture-menu-edit-" + source.id.uuidString)
                    try await clickMenuRow([DaBinMenuHeading.taskChoice.rawValue], context: context)
                    _ = try await settledFrame(of: "bubble-action-menu")
                    try expect(menuLabel() == DaBinMenuHeading.taskChoice.rawValue,
                               "\(context) opens the actual Attach to task submenu")
                }
                func backAtPaddedEdge(upper: Bool, expectedTitle: String) async throws {
                    _ = try await settledFrame(of: "bubble-menu-back")
                    guard let backNode = menuNodes().first(where: {
                        menuAttribute($0.node, "accessibilityRole", fallback: "AXRole") as? String == "AXButton"
                            && menuNodeTitle($0.node) == "Back to previous menu"
                    })?.node else {
                        throw NSError(domain: "DaBinMenuInteractionTests", code: 405,
                            userInfo: [NSLocalizedDescriptionKey: "Missing actual submenu Back button"])
                    }
                    let back = menuNodeFrame(backNode), menu = frame(of: "bubble-action-menu")
                    try expect(back.height >= 28 && back.width >= 28 && menu.insetBy(dx: -1, dy: -1).contains(back),
                        "\(context) Back exposes its full 28-point named target: \(back), menu=\(menu)")
                    // Two points inside the full label lies outside the old
                    // text-only hit area, exercising real pointer behavior.
                    let y = upper ? back.maxY - 2 : back.minY + 2
                    try await click(CGRect(x: back.midX - 1, y: y - 0.5, width: 2, height: 1))
                    try expect(menuLabel() == expectedTitle && source.parentTaskID == nil,
                               "\(context) the padded Back edge returns one level without attaching")
                }
                try await openAttachmentChoices()
                try await backAtPaddedEdge(upper: true, expectedTitle: "Edit & plan")
                try await clickMenuRow([DaBinMenuHeading.taskChoice.rawValue], context: context)
                _ = try await settledFrame(of: "bubble-action-menu")
                try await backAtPaddedEdge(upper: false, expectedTitle: "Edit & plan")
                try await keyInActiveWindow(123, "\u{f702}")
                try expect(menuLabel() == DaBinMenuHeading.capture.rawValue && source.parentTaskID == nil,
                           "\(context) Left still returns to the original card menu after pointer Back")
                try await keyInActiveWindow(53, "\u{1b}")
                try expect(find("bubble-action-menu") == nil, "\(context) Escape closes only the same card menu")
                try await openAttachmentChoices()
                for target in [firstDestination, secondDestination] {
                    let identifier = "task-attachment-destination-" + source.id.uuidString + "-" + target.id.uuidString
                    guard let node = find(identifier, in: host) else {
                        throw NSError(domain: "DaBinMenuInteractionTests", code: 403,
                            userInfo: [NSLocalizedDescriptionKey: "Missing exact attachment destination " + identifier])
                    }
                    let name = menuNodeTitle(node)
                    try expect(name.contains(target.title) && name.contains(target.projectName!)
                        && menuRows().contains { $0.title == name && !$0.frame.isEmpty },
                        "\(context) equal task titles visibly and accessibly identify their projects: \(name)")
                }
                try await pressControl("task-attachment-destination-" + source.id.uuidString + "-" + intended.id.uuidString)
                guard let current = store.currentCapture(id: source.id), let currentURL = store.managedURL(for: current) else {
                    throw NSError(domain: "DaBinMenuInteractionTests", code: 404,
                        userInfo: [NSLocalizedDescriptionKey: "The selected attachment lost its managed original"])
                }
                let currentBytes = try Data(contentsOf: currentURL)
                try expect(current === source && source.parentTaskID == intended.id && source.projectName == intended.projectName
                    && source.capturedAt == originalDate && currentBytes == bytes && Set(store.captures.map(\.id)) == originalIDs,
                    "\(context) attaches the exact original to the chosen task UUID/project without copying or changing receipt bytes/date")
                try expect(Set(store.attachments(for: intended).map(\.id)) == intendedBefore.union([source.id])
                    && Set(store.attachments(for: other).map(\.id)) == otherBefore
                    && state.route == routeBefore && find("bubble-action-menu") == nil,
                    "\(context) leaves the other client's same-title task untouched and closes without navigation")
            }
        }

        let savedFile = try await store.importData(Data("Fictional saved file fixture".utf8), filename: "Fictional source.fixture")
        print("PHASE: style matrix near source line 1415")
        for style in [WorkspaceStyle.orbit, .bubble] {
            for surface in CaptureMenuFixtureSurface.allCases {
                let fileHost = NSHostingView(rootView: CaptureMenuRegressionFixture(state: state, capture: savedFile, surface: surface)
                    .environment(\.daBinWorkspaceStyle, style))
                testHost = fileHost; window.contentView = fileHost
                window.setContentSize(CGSize(width: 400, height: 760)); window.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(100))
                try await pressControl(surface.trigger(for: savedFile))
                try await pressControl("capture-menu-files-" + savedFile.id.uuidString)
                let labels = menuRows().map(\.title)
                try expect(labels.contains("Open in default app")
                    && labels.contains(surface == .captions ? "Show original folder" : "Reveal saved file")
                    && labels.contains("Source and file details"),
                    "\(surface.rawValue)-\(style) retains saved-file commands in File & details: \(labels)")
                if surface != .captions {
                    try expect(labels.contains(surface == .projects ? "Copy saved path" : "Copy saved file path"),
                               "\(surface.rawValue)-\(style) preserves the saved-path command")
                }
                try await keyInActiveWindow(53, "\u{1b}")
                try await keyInActiveWindow(53, "\u{1b}")
                try expect(find("bubble-action-menu") == nil && FileManager.default.fileExists(atPath: store.managedURL(for: savedFile)!.path),
                           "\(surface.rawValue)-\(style) leaves the fictional saved original untouched")
            }
            let withoutRemoval = NSHostingView(rootView: CaptureControls(state: state, capture: savedFile, includesRemoval: false)
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .daBinBubbleMenuHost().environment(\.daBinWorkspaceStyle, style))
            testHost = withoutRemoval; window.contentView = withoutRemoval; window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(100))
            try await pressControl("capture-more-" + savedFile.id.uuidString)
            _ = try await settledFrame(of: "bubble-action-menu")
            try expect(menuRows().count == 5 && !menuRows().contains { $0.title.hasPrefix("Move to Recently Deleted") },
                       "\(style) preserves the optional-removal policy without adding another primary command")
            try await keyInActiveWindow(53, "\u{1b}")
        }
    }
}
