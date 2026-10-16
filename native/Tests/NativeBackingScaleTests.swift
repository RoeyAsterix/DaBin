import AppKit
import Foundation
import QuartzCore

@MainActor private final class BackingScaleFixtureWindow: NSWindow {
    var fixtureScale: CGFloat = 1
    override var backingScaleFactor: CGFloat { fixtureScale }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class BackingScaleMutationCounter {
    var writes = 0
}

/// Only private, offscreen artwork fixtures are mounted. This does not activate
/// the app, inspect the desktop, use capture services, or open any user data.
@main @MainActor private final class NativeBackingScaleTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared, delegate = NativeBackingScaleTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            } catch {
                fputs("Native backing scale QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: NativeBackingScaleTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "NativeBackingScaleTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func layers(_ root: CALayer?) -> [CALayer] {
        guard let root else { return [] }
        return [root] + (root.sublayers ?? []).flatMap { layers($0) } + layers(root.mask)
    }

    private static func named(_ name: String, in view: NSView) throws -> CALayer {
        guard let target = layers(view.layer).first(where: { $0.name == name }) else {
            throw NSError(domain: "NativeBackingScaleTests", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Missing actual artwork layer: \(name)"])
        }
        return target
    }

    private static func settle(_ view: NSView) async {
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        try? await Task.sleep(for: .milliseconds(25))
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    private static func fixture(_ view: NSView, name: String,
                                prepare: () -> Void, cleanup: () -> Void,
                                roots: () throws -> [CALayer]) async throws {
        let window = BackingScaleFixtureWindow(contentRect:
            CGRect(x: -10_000, y: -10_000, width: view.frame.width, height: view.frame.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = view
        window.orderFront(nil)
        defer {
            cleanup()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        prepare()
        await settle(view)
        guard let originalRoot = view.layer else {
            throw NSError(domain: "NativeBackingScaleTests", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "\(name): no native backing layer"])
        }

        // These layers deliberately live outside every production-owned art
        // root. The old recursive walk through self.layer overwrites them.
        let foreign = CALayer(), foreignChild = CALayer(), foreignMask = CALayer()
        foreign.name = "fixture.foreign.root"
        foreignChild.name = "fixture.foreign.child"
        foreignMask.name = "fixture.foreign.mask"
        foreign.addSublayer(foreignChild)
        foreign.mask = foreignMask
        originalRoot.addSublayer(foreign)
        let nativeChild = NSView(frame: CGRect(x: 0, y: 0, width: 8, height: 8))
        nativeChild.wantsLayer = true
        nativeChild.setAccessibilityElement(false)
        view.addSubview(nativeChild)
        let foreignNativeChild = CALayer()
        foreignNativeChild.name = "fixture.native-subview.foreign"
        nativeChild.layer?.addSublayer(foreignNativeChild)
        let sentinels = [foreign, foreignChild, foreignMask, foreignNativeChild]
        for (index, sentinel) in sentinels.enumerated() {
            sentinel.contentsScale = 3.25 + CGFloat(index) / 8
        }
        let expectedSentinels = sentinels.map(\.contentsScale)
        let ownedRoots = try roots()
        try expect(!ownedRoots.isEmpty, "\(name): fixture inspects actual production artwork")
        let owned = ownedRoots.flatMap { layers($0) }
        try expect(!owned.contains(where: { layer in sentinels.contains { $0 === layer } }),
                   "\(name): foreign sentinels are outside the production artwork hierarchy")

        let counter = BackingScaleMutationCounter()
        let observation = ownedRoots[0].observe(\.contentsScale, options: [.new]) { _, _ in
            MainActor.assumeIsolated { counter.writes += 1 }
        }
        defer { observation.invalidate() }
        for cycle in 0..<12 {
            let scale: CGFloat = cycle.isMultiple(of: 2) ? 2 : 1
            window.fixtureScale = scale
            view.viewDidChangeBackingProperties()
            await settle(view)
            try expect(view.layer === originalRoot && view.window === window && !window.isKeyWindow,
                       "\(name) cycle\(cycle): density changes preserve the mounted, passive native view")
            try expect(sentinels.map(\.contentsScale) == expectedSentinels,
                       "\(name) cycle\(cycle): root, mask and native-subview foreign layers remain untouched")
            try expect(owned.allSatisfy { $0.contentsScale == scale && $0.contentsScale.isFinite && $0.contentsScale > 0 },
                       "\(name) cycle\(cycle): all owned artwork and masks adopt the current1×/2× density")
            let beforeRepeatedNotification = counter.writes
            for _ in 0..<4 { view.viewDidChangeBackingProperties() }
            try expect(counter.writes == beforeRepeatedNotification,
                       "\(name) cycle\(cycle): unchanged density notifications do not rewrite owned contentsScale")
        }
        try expect(counter.writes >= 12,
                   "\(name): mutation observer sees real density changes rather than an inert fixture")
        nativeChild.removeFromSuperview()
        foreign.removeFromSuperlayer()
    }

    private static func run() async throws {
        let character = RobotCharacterView(frame: CGRect(x: 0, y: 0, width: 64, height: 78), reduceMotion: { true })
        try await fixture(character, name: "Character", prepare: {
            character.configureQuietOrbit(true)
            character.send(.reveal(.top))
        }, cleanup: { character.stopMotion() }, roots: {
            // The fallback permits the same regression fixture to run against
            // the pre-fix module, whose sole direct artwork root is unnamed.
            if let art = layers(character.layer).first(where: { $0.name == "robot.artwork" }) { return [art] }
            return Array((character.layer?.sublayers ?? []).filter { $0.name != "fixture.foreign.root" }.prefix(1))
        })

        let sign = AutoCaptureSignView(frame: CGRect(x: 0, y: 0, width: 224, height: 166))
        try await fixture(sign, name: "Capture sign", prepare: {
            let performance = AutoCaptureSignPerformance.make(reaction: .happyNod,
                variation: .standard, entrance: .top, reduceMotion: true)
            sign.begin(performance: performance, receipt: AutoCaptureSignReceipt(kind: .clipboard, count: 3),
                       islandRect: nil, accent: .systemPurple)
        }, cleanup: { sign.stop() }, roots: {
            let names = ["autoCaptureSign.arms", "autoCaptureSign.armHighlights", "autoCaptureSign.hands",
                         "autoCaptureSign.handDetails", "autoCaptureSign.peekEyes", "autoCaptureSign.robotContainer",
                         "autoCaptureSign.plaque"]
            return try names.map { try named($0, in: sign) } + [sign.layer?.mask].compactMap { $0 }
        })

        let timer = TaskTimerRobotView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), reduceMotion: { true })
        try await fixture(timer, name: "Reminder", prepare: {
            timer.show(taskTitle: "Fictional reminder", reduceMotion: true, island: false, animateEntrance: false)
        }, cleanup: { timer.reset() }, roots: {
            try ["taskTimer.heldProps.arms", "taskTimer.clock", "taskTimer.recordingStatus", "taskTimer.heldProps.hand"]
                .map { try named($0, in: timer) }
        })
        print("PASS: \(checks) native backing-scale ownership checks across three isolated renderers")
    }
}
