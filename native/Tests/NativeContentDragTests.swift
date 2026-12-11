import AppKit
import Foundation
import SwiftUI

@MainActor private final class NativeDragFixtureState: ObservableObject {
    @Published var revision = 0
    @Published var contentID = "fixture-original"
    var opened = 0
    var secondaryClicks = 0
    var payloadRequests = 0
    var ended = 0
    var errors: [Error] = []
    var writers: [NSPasteboardWriting] = ["Fixture note" as NSString]
}

@MainActor private struct NativeDragFixture: View {
    @ObservedObject var state: NativeDragFixtureState
    var body: some View {
        VStack(spacing: 20) {
            Button { state.opened += 1 } label: {
                Text("Fictional draggable note \(state.revision)").frame(width: 240, height: 100).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .nativeContentDrag(identity: state.contentID, label: "Fictional note", excluding: [CGRect(x: 4, y: 4, width: 44, height: 44)], items: {
                    state.payloadRequests += 1
                    return state.writers
                }, onError: { state.errors.append($0) }, onEnd: { state.ended += 1 })
            Button("Independent selection") { state.secondaryClicks += 1 }.frame(width: 240, height: 40)
        }.padding(20)
    }
}

@MainActor private struct NativeDragButtonFixture: NSViewRepresentable {
    let state: NativeDragFixtureState

    @MainActor final class Coordinator: NSObject {
        let state: NativeDragFixtureState
        init(state: NativeDragFixtureState) { self.state = state }
        @objc func clicked() { state.opened += 1 }
    }

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }
    func makeNSView(context: Context) -> NSButton {
        NSButton(title: "Native button preview", target: context.coordinator,
                 action: #selector(Coordinator.clicked))
    }
    func updateNSView(_ view: NSButton, context: Context) { }
}

@MainActor private final class NativeDragFixtureWindow: NSWindow {
    var deliveredMouseEvents: [NSEvent] = []
    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) { deliveredMouseEvents.append(event) }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class NativeDragFlippedSource: NativeContentDragView {
    override var isFlipped: Bool { true }
}

/// Delay the source's lifecycle callbacks while AppKit creates a real native
/// session. Mouse routing must already belong to AppKit in this interval.
@MainActor private final class NativeDragDelayedCallbacksSource: NativeContentDragView {
    var nativeBeginEvent: NSEvent?
    var trackedAtNativeBegin = true
    var returnedSession: NSDraggingSession?
    var willBeginCount = 0
    var endedCount = 0
    var advertisedItems: [[NSPasteboard.PasteboardType: String]] = []

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent,
                                       source: NSDraggingSource) -> NSDraggingSession {
        nativeBeginEvent = event
        trackedAtNativeBegin = isTrackingContentPress
        let session = super.beginDraggingSession(with: items, event: event, source: source)
        returnedSession = session
        return session
    }

    override func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        willBeginCount += 1
        advertisedItems = (session.draggingPasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: [NSPasteboard.PasteboardType.string, .URL, .fileURL].compactMap { type in
                item.string(forType: type).map { (type, $0) }
            })
        }
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                  operation: NSDragOperation) {
        endedCount += 1
    }

    func deliverDelayedCallbacks(for session: NSDraggingSession) {
        super.draggingSession(session, willBeginAt: .zero)
        super.draggingSession(session, endedAt: .zero, operation: [])
    }
}

@MainActor private final class NativeDragManualState: ObservableObject {
    @Published var status = "Ready. Drag any sample into the receiver or another application."
    @Published var opens = 0
    var ended = 0
}

@MainActor private struct NativeDragManualReceiver: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 140))
        text.string = "Drop fictional text or a link here.\n"
        text.isEditable = true
        text.isRichText = true
        text.font = .systemFont(ofSize: 15)
        text.autoresizingMask = [.width]
        text.setAccessibilityIdentifier("native-drag-receiver")
        text.setAccessibilityLabel("Native drag receiver")
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) { }
}

@MainActor private struct NativeDragManualFixture: View {
    @ObservedObject var state: NativeDragManualState
    let file: URL

    private func source(_ title: String, identifier: String, writers: [NSPasteboardWriting]) -> some View {
        Button { state.opens += 1 } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(.bordered)
            .accessibilityIdentifier(identifier)
            .nativeContentDrag(identity: identifier, label: title, items: {
                state.status = "Dragging \(writers.count) item(s)"
                return writers
            }, onError: { state.status = $0.localizedDescription }, onEnd: {
                state.ended += 1
                state.status = "Drag ended \(state.ended) time(s). Preview clicks: \(state.opens)."
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("DaBin native drag QA").font(.title2.bold())
            Text("All samples are fictional and local. A drag must not open its preview.")
            source("Drag text: Fictional DaBin note", identifier: "native-drag-text", writers: ["Fictional DaBin note" as NSString])
            source("Drag link: example.invalid", identifier: "native-drag-link", writers: [URL(string: "https://example.invalid/fixture")! as NSURL])
            source("Drag file: Fixture.txt", identifier: "native-drag-file", writers: [file as NSURL])
            source("Drag all three items", identifier: "native-drag-mixed", writers: ["Fictional DaBin note" as NSString,
                URL(string: "https://example.invalid/fixture")! as NSURL, file as NSURL])
            Text(state.status).accessibilityIdentifier("native-drag-status")
            Text("Preview clicks: \(state.opens)").accessibilityIdentifier("native-drag-opens")
            NativeDragManualReceiver().frame(height: 150)
        }.padding(24).frame(width: 560)
    }
}

/// All events are delivered to this process's fictional offscreen window. No
/// global pointer events, user archive, network, or general clipboard writes.
@main @MainActor private final class NativeContentDragTests: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static var checks = 0
    private var result: Int32 = 1
    private var manualWindow: NSWindow?
    private var manualRoot: URL?

    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        let delegate = NativeContentDragTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["DABIN_NATIVE_DRAG_MANUAL"] == "1"
            || CommandLine.arguments.contains("--manual") {
            do { try showManualFixture() }
            catch { fputs("Native drag fixture failed: \(error)\n", stderr); exit(1) }
            return
        }
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("Native content drag QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: NativeContentDragTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private func showManualFixture() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinNativeDragManual-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        manualRoot = root
        let file = root.appendingPathComponent("Fixture.txt")
        try Data("Fictional DaBin attachment for native drag QA.\n".utf8).write(to: file)
        let host = NSHostingView(rootView: NativeDragManualFixture(state: NativeDragManualState(), file: file))
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 608, height: 610),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "DaBin Native Drag QA — fictional samples"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        manualWindow = window
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit native drag QA", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = appMenu
        menu.addItem(item)
        NSApp.mainMenu = menu
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        if let manualRoot { try? FileManager.default.removeItem(at: manualRoot) }
    }

    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try value() else {
            throw NSError(domain: "NativeContentDragTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func settle(_ view: NSView) async throws {
        for _ in 0..<5 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(35)) }
    }

    private static func source(in view: NSView) -> NativeContentDragView? {
        if let source = view as? NativeContentDragView { return source }
        return view.subviews.lazy.compactMap { source(in: $0) }.first
    }

    private static var eventSequence = 0

    private static func event(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow,
                              flags: NSEvent.ModifierFlags = [], clickCount: Int = 1) -> NSEvent {
        // Match AppKit's increasing mouse-event counter. Reusing one identifier
        // for every press/release is not a faithful native input stream.
        eventSequence += 1
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                          context: nil, eventNumber: eventSequence, clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    private static var postedMousePoints: [Int: NSPoint] = [:]

    private static func post(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow,
                             flags: NSEvent.ModifierFlags = [], clickCount: Int = 1) async throws {
        var delivered = event(type, at: point, in: window, flags: flags, clickCount: clickCount)
        if type == .leftMouseDragged, let previous = postedMousePoints[window.windowNumber] {
            // NSEvent.mouseEvent sets a location but leaves its drag deltas at
            // zero. macOS 27 does not deliver those zero-motion events to the
            // pan recognizer. Match the movement already described by our
            // locations; Core Graphics' vertical delta points down, unlike
            // these AppKit window coordinates. Keep every assertion below.
            guard let copied = delivered.cgEvent?.copy() else {
                throw NSError(domain: "NativeContentDragTests", code: 0,
                              userInfo: [NSLocalizedDescriptionKey: "Cannot create a consistent native drag event"])
            }
            copied.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - previous.x).rounded()))
            copied.setIntegerValueField(.mouseEventDeltaY, value: Int64((previous.y - point.y).rounded()))
            guard let moved = NSEvent(cgEvent: copied), moved.type == type,
                  moved.windowNumber == window.windowNumber,
                  moved.eventNumber == delivered.eventNumber,
                  abs(moved.locationInWindow.x - point.x) < 0.01,
                  abs(moved.locationInWindow.y - point.y) < 0.01 else {
                throw NSError(domain: "NativeContentDragTests", code: 0,
                              userInfo: [NSLocalizedDescriptionKey: "Adding drag deltas changed the fixture event identity or location"])
            }
            delivered = moved
        }
        if type == .leftMouseUp {
            postedMousePoints.removeValue(forKey: window.windowNumber)
        } else {
            postedMousePoints[window.windowNumber] = point
        }
        NSApp.postEvent(delivered, atStart: false)
        try await Task.sleep(for: .milliseconds(70))
    }

    private static func run() async throws {
        let clipboardRevision = NSPasteboard.general.changeCount
        let state = NativeDragFixtureState()
        let host = NSHostingView(rootView: NativeDragFixture(state: state))
        let window = NativeDragFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 240),
                                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        try await settle(host)
        guard let source = source(in: host) else {
            throw NSError(domain: "NativeContentDragTests", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "The production SwiftUI modifier did not install its native source"])
        }
        let center = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: nil)
        try expect(source.bounds.width == 240 && source.bounds.height == 100, "The source follows only its content surface")
        try expect(source.hitTest(source.bounds.origin) == nil, "The background never intercepts ordinary control hit testing")
        try expect(source.isRegisteredForContentDrag, "The visible source registers for native mouse tracking")
        // SwiftUI installs its own focus recognizer on a hosting view. The
        // production drag surface must route presses without its own recognizer.
        try expect(source.gestureRecognizers.isEmpty, "The native drag surface uses the mouse router directly")
        try expect(source.acceptsContentDrag(event(.leftMouseDown, at: center, in: window)),
                   "The source accepts a primary press on its visible preview")
        try expect(!source.acceptsContentDrag(event(.leftMouseDown, at: center, in: window, flags: .control)),
                   "Control-click remains a context menu gesture")
        try expect(!source.acceptsContentDrag(event(.leftMouseDown, at: .zero, in: window)),
                   "Controls outside the content surface cannot start its drag")
        try expect(!source.acceptsContentDrag(event(.rightMouseDown, at: center, in: window)),
                   "Secondary presses do not start content drags")
        try expect(source.excludedRects == [CGRect(x: 4, y: 4, width: 44, height: 44)],
                   "The SwiftUI modifier passes overlay control exclusions to its native surface")
        let excludedPoint = source.convert(NSPoint(x: 20, y: source.isFlipped ? 20 : source.bounds.height - 20), to: nil)
        let adjacentPoint = source.convert(NSPoint(x: 52, y: source.isFlipped ? 20 : source.bounds.height - 20), to: nil)
        let belowPoint = source.convert(NSPoint(x: 20, y: source.isFlipped ? 80 : source.bounds.height - 80), to: nil)
        try expect(!source.acceptsContentDrag(event(.leftMouseDown, at: excludedPoint, in: window)),
                   "The top-left checkbox overlay remains outside native drag recognition")
        try expect(source.acceptsContentDrag(event(.leftMouseDown, at: adjacentPoint, in: window)),
                   "The preview next to the checkbox remains draggable")
        try expect(source.acceptsContentDrag(event(.leftMouseDown, at: belowPoint, in: window)),
                   "Top-left exclusions do not accidentally exclude the mirrored bottom-left area")
        let flippedWindow = NativeDragFixtureWindow(contentRect: NSRect(x: -21_000, y: -21_000, width: 160, height: 120),
                                                     styleMask: [.borderless], backing: .buffered, defer: false)
        flippedWindow.isReleasedWhenClosed = false
        let flippedHost = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 120))
        flippedWindow.contentView = flippedHost
        let flipped = NativeDragFlippedSource(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        flipped.excludedRects = source.excludedRects
        flippedHost.addSubview(flipped)
        let flippedExcluded = flipped.convert(NSPoint(x: 20, y: 20), to: nil)
        let flippedAdjacent = flipped.convert(NSPoint(x: 52, y: 20), to: nil)
        try expect(!flipped.acceptsContentDrag(event(.leftMouseDown, at: flippedExcluded, in: flippedWindow)),
                   "Flipped AppKit surfaces honor the same top-left exclusion coordinates")
        try expect(flipped.acceptsContentDrag(event(.leftMouseDown, at: flippedAdjacent, in: flippedWindow)),
                   "Flipped surfaces still accept the neighboring preview")
        flipped.detachInputTracking()
        flippedWindow.close()
        try expect(state.payloadRequests == 0, "Layout and hit testing do not resolve content or copy files")

        window.makeFirstResponder(host)
        try await post(.leftMouseDown, at: center, in: window)
        try await post(.leftMouseUp, at: center, in: window)
        try await settle(host)
        try expect(state.opened == 1, "A normal click still opens the SwiftUI preview exactly once (got \(state.opened))")
        try expect(state.payloadRequests == 0, "A click does not request a drag payload")

        let secondary = NSPoint(x: center.x, y: center.y - 90)
        try await post(.leftMouseDown, at: secondary, in: window)
        try await post(.leftMouseUp, at: secondary, in: window)
        try await settle(host)
        try expect(state.secondaryClicks == 1, "A neighboring control keeps its ordinary click action")
        try expect(state.payloadRequests == 0, "Clicking an independent control does not resolve drag content")
        source.isHidden = true
        try expect(!source.acceptsContentDrag(event(.leftMouseDown, at: center, in: window)),
                   "Hidden content cannot register a drag")
        source.isHidden = false
        let originalItems = source.items
        source.items = { throw NSError(domain: "FixtureMissingFile", code: 1) }
        try expect(source.beginContentDrag(with: event(.leftMouseDown, at: center, in: window)) == nil,
                   "An unavailable payload does not start an empty misleading drag")
        try expect(state.errors.count == 1 && state.ended == 1, "Payload failure reports the error and clears caller drag state")
        source.items = { [] }
        try expect(source.beginContentDrag(with: event(.leftMouseDown, at: center, in: window)) == nil && state.ended == 2,
                   "Empty payloads clear caller state without a native drag")
        let opensBeforeFailure = state.opened
        source.items = { throw NSError(domain: "FixtureMissingFile", code: 2) }
        try await post(.leftMouseDown, at: center, in: window)
        try await post(.leftMouseDragged, at: NSPoint(x: center.x + 35, y: center.y + 20), in: window)
        try await post(.leftMouseUp, at: NSPoint(x: center.x + 35, y: center.y + 20), in: window)
        try await settle(host)
        try expect(state.errors.count == 2 && state.ended == 3 && state.opened == opensBeforeFailure,
                   "Failed materialization reports once and never replays the recognized drag as a preview click")
        try expect(!source.isTrackingContentPress, "A failed drag releases pending input on mouse-up")
        source.items = originalItems
        state.errors.removeAll()

        // Small pointer movement must still be an ordinary click, without
        // resolving a payload. A later complete gesture must start cleanly.
        let opensBeforeJitter = state.opened
        try await post(.leftMouseDown, at: center, in: window)
        try await post(.leftMouseDragged, at: NSPoint(x: center.x + 2, y: center.y + 1), in: window)
        try await post(.leftMouseUp, at: NSPoint(x: center.x + 2, y: center.y + 1), in: window)
        try await settle(host)
        try expect(state.opened == opensBeforeJitter + 1 && state.payloadRequests == 0,
                   "Sub-threshold movement remains one ordinary click without a drag payload")
        try expect(!source.isTrackingContentPress, "A small-movement click releases pending input")

        let opensBeforeDoubleClick = state.opened
        let deliveredBeforeDoubleClick = window.deliveredMouseEvents.count
        for clickCount in 1...2 {
            try await post(.leftMouseDown, at: center, in: window, flags: .shift, clickCount: clickCount)
            try await post(.leftMouseUp, at: center, in: window, flags: .shift, clickCount: clickCount)
        }
        try await settle(host)
        try expect(state.opened == opensBeforeDoubleClick + 2 && state.payloadRequests == 0,
                   "Two clicks retain their native counts and modifiers without becoming a drag")
        let doubleClickEvents = Array(window.deliveredMouseEvents.dropFirst(deliveredBeforeDoubleClick))
        try expect(doubleClickEvents.map(\.clickCount) == [1, 1, 2, 2]
                   && doubleClickEvents.allSatisfy { $0.modifierFlags.contains(.shift) && $0.windowNumber == window.windowNumber },
                   "Replay preserves both original click counts, modifiers and target window")
        try expect(zip(doubleClickEvents, doubleClickEvents.dropFirst()).allSatisfy { pair in
            pair.0.eventNumber < pair.1.eventNumber && pair.0.timestamp < pair.1.timestamp
        }, "Replayed events keep their original increasing identifiers and timestamps")
        try expect(!source.isTrackingContentPress, "The second click cannot match stale replay state")

        let opensBeforeRefresh = state.opened
        try await post(.leftMouseDown, at: center, in: window)
        state.contentID = "fixture-replacement"
        try await settle(host)
        try await post(.leftMouseUp, at: center, in: window)
        try await settle(host)
        try expect(state.opened == opensBeforeRefresh && state.payloadRequests == 0 && !source.isTrackingContentPress,
                   "Replacing a card identity never replays an old press against new content")

        // Exercise repeatable native tracking through posted input before starting the
        // mixed AppKit session. Empty payloads let each sequence end normally
        // without needing a WindowServer-generated physical mouse release.
        try expect(!source.isTrackingContentPress, "An idle source retains no pending mouse press")
        state.writers = []
        let opensBeforeRedraw = state.opened
        let endsBeforeRedraw = state.ended
        try await post(.leftMouseDown, at: center, in: window)
        state.revision += 1
        try await settle(host)
        try expect(source.isTrackingContentPress, "An unrelated SwiftUI refresh preserves a press on the same content identity")
        try await post(.leftMouseDragged, at: NSPoint(x: center.x + 35, y: center.y + 20), in: window)
        try await post(.leftMouseUp, at: NSPoint(x: center.x + 35, y: center.y + 20), in: window)
        try await settle(host)
        try expect(state.payloadRequests == 1 && state.ended == endsBeforeRedraw + 1 && state.opened == opensBeforeRedraw,
                   "A drag still resolves exactly once after same-content UI refresh")

        for sequence in 1...2 {
            let requestsBefore = state.payloadRequests
            let endsBefore = state.ended
            let opensBefore = state.opened
            try await post(.leftMouseDown, at: center, in: window)
            try expect(source.isTrackingContentPress,
                       "An admitted primary press waits for click or drag (sequence \(sequence))")
            try await post(.leftMouseDragged, at: NSPoint(x: center.x + 35, y: center.y + 20), in: window)
            try await post(.leftMouseDragged, at: NSPoint(x: center.x + 65, y: center.y + 35), in: window)
            try await post(.leftMouseUp, at: NSPoint(x: center.x + 65, y: center.y + 35), in: window)
            try await settle(host)
            try expect(state.payloadRequests == requestsBefore + 1 && state.ended == endsBefore + 1,
                       "Each admitted threshold sequence resolves and cleans up exactly one empty payload")
            try expect(state.opened == opensBefore && state.errors.isEmpty,
                       "A recognized drag never turns into a preview click")
            try expect(!source.isTrackingContentPress,
                       "Mouse-up clears pending input before the next sequence")

            try await post(.leftMouseDown, at: center, in: window)
            try await post(.leftMouseUp, at: center, in: window)
            try await settle(host)
            try expect(state.opened == opensBefore + 1 && state.payloadRequests == requestsBefore + 1,
                       "A normal click after dragging opens once without resolving another payload")
            try expect(!source.isTrackingContentPress,
                       "A completed ordinary click also clears pending input")
        }
        let requestsBeforeExclusion = state.payloadRequests
        try await post(.leftMouseDown, at: excludedPoint, in: window)
        try expect(!source.isTrackingContentPress,
                   "A press in the reserved checkbox rectangle never acquires drag priority")
        try await post(.leftMouseUp, at: excludedPoint, in: window)
        try await settle(host)
        try expect(state.payloadRequests == requestsBeforeExclusion,
                   "Excluded content does not request a drag payload after repeated gestures")
        let secondaryClicksBefore = state.secondaryClicks
        try await post(.leftMouseDown, at: secondary, in: window)
        try expect(!source.isTrackingContentPress,
                   "An independent control stays outside content tracking after reset")
        try await post(.leftMouseUp, at: secondary, in: window)
        try await settle(host)
        try expect(state.secondaryClicks == secondaryClicksBefore + 1 && state.payloadRequests == requestsBeforeExclusion,
                   "Independent selection still clicks exactly once without resolving content")

        // NSButton may consume mouse-up in its own nested tracking loop.
        // Both original events must already be queued before replaying down.
        let buttonState = NativeDragFixtureState()
        let buttonHost = NSHostingView(rootView: NativeDragButtonFixture(state: buttonState)
            .frame(width: 240, height: 100)
            .nativeContentDrag(identity: "native-button", label: "Native button fixture", items: {
                buttonState.payloadRequests += 1
                return []
            }, onError: { buttonState.errors.append($0) }))
        let buttonWindow = NativeDragFixtureWindow(contentRect: NSRect(x: -22_000, y: -22_000, width: 240, height: 100),
                                                   styleMask: [.borderless], backing: .buffered, defer: false)
        buttonWindow.isReleasedWhenClosed = false
        buttonWindow.contentView = buttonHost
        buttonWindow.orderBack(nil)
        defer { buttonWindow.orderOut(nil); buttonWindow.close() }
        try await settle(buttonHost)
        guard let buttonSource = Self.source(in: buttonHost) else {
            throw NSError(domain: "NativeContentDragTests", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "Native button content tracking is missing"])
        }
        let buttonCenter = buttonSource.convert(NSPoint(x: buttonSource.bounds.midX, y: buttonSource.bounds.midY), to: nil)
        try await post(.leftMouseDown, at: buttonCenter, in: buttonWindow)
        try await post(.leftMouseUp, at: buttonCenter, in: buttonWindow)
        try await settle(buttonHost)
        try expect(buttonState.opened == 1 && buttonState.payloadRequests == 0,
                   "An AppKit button receives the replayed click exactly once without blocking in its tracking loop")
        try await post(.leftMouseDown, at: buttonCenter, in: buttonWindow)
        try await post(.leftMouseDragged, at: NSPoint(x: buttonCenter.x + 35, y: buttonCenter.y + 20), in: buttonWindow)
        try await post(.leftMouseUp, at: NSPoint(x: buttonCenter.x + 35, y: buttonCenter.y + 20), in: buttonWindow)
        try await settle(buttonHost)
        try expect(buttonState.opened == 1 && buttonState.payloadRequests == 1 && buttonState.errors.isEmpty,
                   "Dragging native button content resolves once without also clicking the button")
        let opensBeforeDetach = buttonState.opened
        let requestsBeforeDetach = buttonState.payloadRequests
        try await post(.leftMouseDown, at: buttonCenter, in: buttonWindow)
        try expect(buttonSource.isTrackingContentPress, "A fresh press is tracked before the source detaches")
        buttonSource.detachInputTracking()
        try await post(.leftMouseUp, at: buttonCenter, in: buttonWindow)
        try await settle(buttonHost)
        try expect(buttonState.opened == opensBeforeDetach && buttonState.payloadRequests == requestsBeforeDetach,
                   "Detaching during a press never replays a click or resolves content")
        try expect(!buttonSource.isRegisteredForContentDrag && !buttonSource.isTrackingContentPress,
                   "Detaching native button content removes its tracking registration")
        buttonWindow.orderOut(nil)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinNativeDragQA-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Fixture.txt")
        let bytes = Data("Fictional local attachment".utf8)
        try bytes.write(to: file)
        // Retain the actual session independently of willBegin/ended. Real
        // mouse-up can finish it before the asynchronous assertion resumes.
        let mixedWindow = NativeDragFixtureWindow(contentRect: NSRect(x: -23_000, y: -23_000, width: 240, height: 120),
                                                   styleMask: [.borderless], backing: .buffered, defer: false)
        mixedWindow.isReleasedWhenClosed = false
        let mixedHost = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        mixedWindow.contentView = mixedHost
        let mixedSource = NativeDragDelayedCallbacksSource(frame: mixedHost.bounds)
        mixedHost.addSubview(mixedSource)
        mixedWindow.orderBack(nil)
        defer { mixedSource.detachInputTracking(); mixedWindow.orderOut(nil); mixedWindow.close() }
        mixedSource.updateContentIdentity("delayed-native-session")
        mixedSource.items = {
            state.payloadRequests += 1
            return ["Fictional note" as NSString, URL(string: "https://example.invalid/fixture")! as NSURL, file as NSURL]
        }
        mixedSource.onError = { state.errors.append($0) }
        mixedSource.onEnd = { state.ended += 1 }
        let mixedCenter = NSPoint(x: 100, y: 60)
        let requestsBeforeMixedDrag = state.payloadRequests
        let opensBeforeMixedDrag = state.opened
        try expect(mixedSource.beginContentDrag(with: event(.leftMouseDragged, at: mixedCenter, in: mixedWindow)) == nil
                   && state.payloadRequests == requestsBeforeMixedDrag,
                   "A direct start requires AppKit's original mouse-down and never materializes a dragged event")

        try await post(.leftMouseDown, at: mixedCenter, in: mixedWindow)
        try await post(.leftMouseDragged, at: NSPoint(x: mixedCenter.x + 35, y: mixedCenter.y + 20), in: mixedWindow)
        try await post(.leftMouseDragged, at: NSPoint(x: mixedCenter.x + 65, y: mixedCenter.y + 35), in: mixedWindow)
        try await post(.leftMouseUp, at: NSPoint(x: mixedCenter.x + 65, y: mixedCenter.y + 35), in: mixedWindow)
        try await settle(mixedHost)
        try expect(state.payloadRequests == requestsBeforeMixedDrag + 1,
                   "A threshold drag requests its outgoing content once (got \(state.payloadRequests - requestsBeforeMixedDrag))")
        try expect(state.opened == opensBeforeMixedDrag, "Finishing a drag does not also open the preview")
        try expect(state.errors.isEmpty, "A valid drag has no materialization error")
        try expect(mixedSource.nativeBeginEvent?.type == .leftMouseDown
                   && mixedSource.nativeBeginEvent?.locationInWindow == mixedCenter,
                   "AppKit receives the original press and coordinates, not the later threshold event")
        try expect(!mixedSource.trackedAtNativeBegin && !mixedSource.isTrackingContentPress,
                   "The router relinquishes its press before invoking AppKit, covering nested native dispatch")
        try expect(mixedSource.willBeginCount == 1 && mixedSource.activeSession == nil,
                   "A real session starts while its source's willBegin state update is deliberately delayed")
        // AppKit can consume tracking events before local monitors/window
        // dispatch. Check the real monitor's routing boundary directly while
        // the actual native session exists but its callbacks remain held.
        let routedEvents = [NSEvent.EventType.leftMouseDragged, .leftMouseUp, .leftMouseDown, .leftMouseUp]
            .map { event($0, at: mixedCenter, in: mixedWindow) }
        try expect(routedEvents.allSatisfy { NativeContentMouseRouter.shared.route($0) === $0 },
                   "The monitor returns every original move, release and nested press unchanged before deferred willBegin")
        try expect(state.payloadRequests == requestsBeforeMixedDrag + 1 && !mixedSource.isTrackingContentPress,
                   "A nested press cannot reacquire content while AppKit owns the pending session callbacks")
        window.contentView = nil
        mixedWindow.contentView = nil
        try expect(!source.isRegisteredForContentDrag && !mixedSource.isRegisteredForContentDrag,
                   "Removing both native hosts unregisters every remaining source during the held session")
        mixedWindow.contentView = mixedHost
        let reappearedDown = event(.leftMouseDown, at: mixedCenter, in: mixedWindow)
        try expect(mixedSource.isRegisteredForContentDrag
                   && NativeContentMouseRouter.shared.route(reappearedDown) === reappearedDown
                   && !mixedSource.isTrackingContentPress,
                   "Reappearing content still yields to AppKit after the last surface temporarily unregisters")
        window.contentView = host
        try expect(source.isRegisteredForContentDrag,
                   "The original SwiftUI source restores its registration after the host returns")

        guard let session = mixedSource.returnedSession else {
            throw NSError(domain: "NativeContentDragTests", code: 0, userInfo: [NSLocalizedDescriptionKey: "AppKit did not create the mixed native session"])
        }
        let values = mixedSource.advertisedItems
        try expect(values.count == 3, "A native session advertises three distinct mixed items (got \(values.count))")
        try expect(values[0][.string] == "Fictional note", "The text item preserves its full value")
        try expect(values[1][.URL] == "https://example.invalid/fixture", "The link item advertises its native URL")
        try expect(values[2][.fileURL] == file.absoluteString, "The file item points to the existing saved original")
        try expect(mixedSource.draggingSession(session, sourceOperationMaskFor: .outsideApplication) == .copy,
                   "External applications can only copy the source content")
        try expect(mixedSource.draggingSession(session, sourceOperationMaskFor: .withinApplication).contains(.move),
                   "The application's explicit internal reorder/drop handlers retain move support")
        try expect(mixedSource.ignoreModifierKeys(for: session), "Modifier keys cannot turn an external copy into a move")
        try expect(try Data(contentsOf: file) == bytes, "Native dragging preserves the saved file bytes")
        try expect(NSPasteboard.general.changeCount == clipboardRevision, "Dragging never replaces the general clipboard")
        // This checks routing and actual AppKit payloads, not a successful
        // WindowServer drop. Deliver the deferred source callbacks explicitly.
        let endedBeforeCancellation = state.ended
        mixedSource.deliverDelayedCallbacks(for: session)
        try expect(mixedSource.activeSession == nil && state.ended == endedBeforeCancellation + 1,
                   "Delayed cancellation clears the native session and informs its owning card once")
        let nextDown = event(.leftMouseDown, at: center, in: window)
        let nextUp = event(.leftMouseUp, at: center, in: window)
        try expect(NativeContentMouseRouter.shared.route(nextDown) == nil && source.isTrackingContentPress,
                   "Ending native ownership restores ordinary content press admission")
        try expect(NativeContentMouseRouter.shared.route(nextUp) == nil && !source.isTrackingContentPress
                   && state.payloadRequests == requestsBeforeMixedDrag + 1,
                   "The next ordinary release resumes click replay without materializing another drag payload")
        source.detachInputTracking()
        try expect(!source.isRegisteredForContentDrag && !source.isTrackingContentPress, "Dismantling the source removes its tracking registration")
        print("PASS: \(checks) native content drag checks; clicks, mixed native items, copy-only external transfers and source preservation.")
    }
}
