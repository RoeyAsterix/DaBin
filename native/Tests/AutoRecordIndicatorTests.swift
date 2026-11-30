import AppKit
import Foundation
import QuartzCore
import SwiftUI

@MainActor private final class AutoRecordFixtureWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The real indicator and compositor, in this process's non-key offscreen
/// windows. No application activation, user preferences, clipboard or input.
@main @MainActor private final class AutoRecordIndicatorTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static let accent = ThemeSettings.accentNSColor(for: ThemeSettings.defaultHex)
    private var result: Int32 = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = AutoRecordIndicatorTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch {
                result = 1
                fputs("Auto Record indicator QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: AutoRecordIndicatorTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "AutoRecordIndicatorTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw failure(message) }
    }

    private static func presentation(running: Bool = true, enabled: Bool = true,
                                     paused: Bool = false, visible: Bool = true,
                                     reduceMotion: Bool = false) -> AutoRecordPresentation {
        AutoRecordPresentation(runtimeIsRunning: running, isEnabled: enabled,
                               isPaused: paused, isVisible: visible, reduceMotion: reduceMotion)
    }

    private static func stateChecks() throws {
        for running in [false, true] {
            for enabled in [false, true] {
                for paused in [false, true] {
                    for visible in [false, true] {
                        for reduced in [false, true] {
                            let value = presentation(running: running, enabled: enabled, paused: paused,
                                                     visible: visible, reduceMotion: reduced)
                            let context = "runtime=\(running), enabled=\(enabled), paused=\(paused), visible=\(visible), reduced=\(reduced)"
                            try expect(value.isRecording == (running && enabled && !paused),
                                       "Recording represents a running, enabled, unpaused channel: \(context)")
                            let expected: AutoRecordPresentation.State = enabled && paused ? .paused : value.isRecording ? .recording : .idle
                            try expect(value.state == expected, "Paused requires an enabled channel: \(context)")
                            try expect(value.animates == (value.isRecording && visible && !reduced),
                                       "Motion requires recording, visibility and unrestricted motion: \(context)")
                        }
                    }
                }
            }
        }
        try expect(!presentation(running: false).isRecording,
                   "Enabled ready or permission-blocked screenshot capture cannot claim to be recording")
        try expect(presentation().isRecording,
                   "A running clipboard channel still records while screenshot access is unavailable")
        try expect(presentation() == presentation(), "Equivalent presentations compare equal")
        try expect(RecordingIndicatorMode.autoCapture.symbol == "eye" && RecordingIndicatorMode.audio.symbol == "ear",
                   "Auto Capture and audio have distinct visual symbols")
    }

    private static func window(containing view: NSView) -> AutoRecordFixtureWindow {
        let window = AutoRecordFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000,
            width: view.bounds.width, height: view.bounds.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = view
        window.orderFront(nil)
        return window
    }

    private static func settle(_ view: NSView, milliseconds: Int = 50) async throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(milliseconds))
        CATransaction.flush()
    }

    private static func expectStopped(_ indicator: AutoRecordIndicatorView, label: String) async throws {
        try await settle(indicator)
        let baseline = indicator.haloPresentationOpacity
        try expect(!indicator.hasActiveAnimations, "\(label) removes the recording pulse")
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(55))
            try expect(abs(indicator.haloPresentationOpacity - baseline) < 0.01,
                       "\(label) keeps the recording halo stationary")
        }
    }

    private static func nativeChecks() async throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        let indicator = AutoRecordIndicatorView(frame: NSRect(x: 26, y: 26, width: 28, height: 28))
        indicator.configure(mode: .autoCapture, presentation: presentation(), accent: accent)
        try expect(!indicator.hasActiveAnimations && indicator.window == nil,
                   "An unattached recording indicator does not start compositor work")
        host.addSubview(indicator)
        let fixtureWindow = window(containing: host)
        defer {
            indicator.stopAnimation()
            fixtureWindow.orderOut(nil)
            fixtureWindow.contentView = nil
            fixtureWindow.close()
        }
        try await settle(host)
        try expect(fixtureWindow.isVisible && !fixtureWindow.isKeyWindow && !fixtureWindow.canBecomeKey,
                   "The private offscreen fixture is visible without taking keyboard focus")
        try expect(indicator.bounds.size == NSSize(width: 28, height: 28)
                   && indicator.intrinsicContentSize == indicator.bounds.size,
                   "Every presentation uses the same fixed indicator canvas")
        try expect(indicator.hitTest(CGPoint(x: 14, y: 14)) == nil
                   && indicator.hitTest(CGPoint(x: 1, y: 1)) == nil && !indicator.isAccessibilityElement(),
                   "The SwiftUI button remains the only input target and accessibility element")
        for mode in RecordingIndicatorMode.allCases {
            indicator.configure(mode: mode, presentation: presentation(), accent: accent)
            try await settle(host)
            try expect(indicator.visibleSymbol == mode.symbol && indicator.mode == mode,
                       "The red record disc shows the actual \(mode.symbol) symbol")
            try expect(indicator.hasActiveAnimations, "Visible recording starts the compositor pulse")
            var samples: [Float] = []
            for _ in 0..<14 {
                try await Task.sleep(for: .milliseconds(90))
                CATransaction.flush()
                samples.append(indicator.haloPresentationOpacity)
            }
            let range = (samples.max() ?? 0) - (samples.min() ?? 0)
            try expect(range > 0.2, "Recording halo opacity changes over time: \(samples)")
            for (label, value, symbol) in [
                ("Disabled", presentation(enabled: false), "circle.fill"),
                ("Paused", presentation(paused: true), "pause.fill"),
                ("Ready or permission blocked", presentation(running: false), "circle.fill"),
                ("Reduced motion", presentation(reduceMotion: true), mode.symbol),
                ("Hidden board", presentation(visible: false), mode.symbol)
            ] {
                indicator.configure(mode: mode, presentation: presentation(), accent: accent)
                indicator.configure(mode: mode, presentation: value, accent: accent)
                try expect(indicator.visibleSymbol == symbol && indicator.presentation == value,
                           "\(mode.symbol), \(label): the control shows \(symbol)")
                try await expectStopped(indicator, label: label)
                guard let face = indicator.layer?.sublayers?.first(where: { $0.name == "record-face" }),
                      let fill = face.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB) else {
                    throw failure("The actual record control has no visible face")
                }
                try expect(face.bounds.size == CGSize(width: 22, height: 22)
                    && face.cornerRadius == face.bounds.width / 2,
                    "\(label): the face is circular in every state")
                if value.isRecording {
                    try expect(fill.alphaComponent == 1 && fill.redComponent - max(fill.greenComponent, fill.blueComponent) > 0.3,
                               "\(label): an actual recording has a solid red face")
                } else {
                    try expect(fill.alphaComponent < 0.15 && face.borderWidth >= 1,
                               "\(label): the idle and paused controls have an outline and a quiet interior")
                }
            }
        }
        indicator.configure(mode: .audio, presentation: presentation(), accent: accent)
        indicator.removeFromSuperview()
        try expect(indicator.window == nil && indicator.visibleSymbol == "ear", "Detachment retains the audio symbol")
        try await expectStopped(indicator, label: "Detached indicator")
        host.addSubview(indicator)
        try await settle(host)
        try expect(indicator.window === fixtureWindow && indicator.hasActiveAnimations,
                   "Reattachment restarts a visible recording presentation")
        indicator.stopAnimation()
        try await expectStopped(indicator, label: "Explicit representable teardown")
    }

    private static func renderStrips() async throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_AUTO_RECORD_RENDER_DIR"], !path.isEmpty else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let states = [("Idle", presentation(running: false)), ("Paused", presentation(paused: true)),
                      ("Recording", presentation(reduceMotion: true))]
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            let canvas = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 184))
            canvas.appearance = appearance
            canvas.wantsLayer = true
            appearance.performAsCurrentDrawingAppearance {
                canvas.layer?.backgroundColor = NSColor(Palette.surface).cgColor
            }
            func addLabel(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment) {
                let label = NSTextField(labelWithString: text)
                label.frame = NSRect(x: x, y: y, width: width, height: 18)
                label.font = .systemFont(ofSize: 12, weight: .medium)
                label.textColor = .labelColor
                label.alignment = alignment
                canvas.addSubview(label)
            }
            for (column, state) in states.enumerated() {
                let centerX = CGFloat(130 + 72 * column)
                addLabel(state.0, x: centerX - 36, y: 148, width: 72, alignment: .center)
                for (row, mode) in RecordingIndicatorMode.allCases.enumerated() {
                    let centerY = CGFloat(106 - row * 58)
                    if column == 0 {
                        addLabel(mode == .audio ? "Voice" : "Auto Capture", x: 12, y: centerY - 9, width: 85, alignment: .left)
                    }
                    let indicator = AutoRecordIndicatorView(frame: NSRect(x: centerX - 14, y: centerY - 14, width: 28, height: 28))
                    indicator.configure(mode: mode, presentation: state.1, accent: accent)
                    canvas.addSubview(indicator)
                }
            }
            let fixtureWindow = window(containing: canvas)
            defer {
                fixtureWindow.orderOut(nil)
                fixtureWindow.contentView = nil
                fixtureWindow.close()
            }
            fixtureWindow.appearance = appearance
            try await settle(canvas)
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 368,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw failure("Could not allocate the record control render")
            }
            bitmap.size = canvas.bounds.size
            appearance.performAsCurrentDrawingAppearance { canvas.cacheDisplay(in: canvas.bounds, to: bitmap) }
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw failure("Could not encode the record control render")
            }
            let name = "record-controls-\(dark ? "dark" : "light")@2x.png"
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
        }
        print("Record control renders: \(output.path)")
    }

    private static func run() async throws {
        try stateChecks()
        try await nativeChecks()
        try await renderStrips()
        print("PASS: \(checks) Auto Record state, native geometry, compositor motion, reduced-motion and lifecycle checks")
    }
}
