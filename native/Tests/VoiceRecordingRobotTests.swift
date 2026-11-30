import AppKit
import Foundation
import QuartzCore

/// Uses only this process's native artwork and fictional state. No audio input,
/// screen capture permission, system clipboard or installed app is accessed.
@main @MainActor private final class VoiceRecordingRobotTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = VoiceRecordingRobotTests()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await Self.run(); result = 0 }
            catch { fputs("Voice recording robot QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: VoiceRecordingRobotTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "VoiceRecordingRobotTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func descendants(_ layer: CALayer?) -> [CALayer] {
        guard let layer else { return [] }
        return [layer] + (layer.sublayers ?? []).flatMap { descendants($0) }
    }

    private static func save(_ view: NSView, scale: CGFloat, name: String, output: URL) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var visible = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { visible += 1 }
        }
        try expect(visible > 200, "The actual native \(name) render contains visible artwork")
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    private final class WeakWindowReference {
        weak var window: NSWindow?
        init(_ window: NSWindow?) { self.window = window }
    }

    private static func verifyRecorderWindowOwnership(on screen: NSScreen) async throws {
        func fixtureWindow(x: CGFloat) -> NSWindow {
            let result = NSWindow(contentRect: CGRect(x: x, y: screen.visibleFrame.minY + 160,
                width: 100, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
            result.isReleasedWhenClosed = false
            // This separate fixture measures observer ownership, not AppKit's
            // transient animation retention. The original100ms gate above
            // continues to exercise default window animation behavior.
            result.animationBehavior = .none
            result.ignoresMouseEvents = true
            result.isOpaque = false
            result.backgroundColor = .clear
            result.sharingType = .none
            return result
        }
        var oldWindow: NSWindow? = fixtureWindow(x: screen.visibleFrame.minX + 190)
        let oldWindowLifetime = WeakWindowReference(oldWindow)
        let newWindow = fixtureWindow(x: screen.visibleFrame.minX + 310)
        let recorder = VoiceRecordingRobotView(frame: CGRect(x: 0, y: 0, width: 100, height: 50),
                                               reduceMotion: { false })
        defer {
            recorder.configure(isRecording: false)
            oldWindow?.contentView = nil; oldWindow?.orderOut(nil); oldWindow?.close()
            newWindow.contentView = nil; newWindow.orderOut(nil); newWindow.close()
        }
        oldWindow?.contentView = recorder
        recorder.configure(isRecording: true)
        oldWindow?.orderFrontRegardless()
        await settle()
        try expect(recorder.reelsAreSpinning, "The reparenting fixture starts real reels in its original visible window")
        newWindow.orderFrontRegardless()
        await settle()
        // Queue the old visibility callback, then move before the main actor
        // drains it. The currently attached visible window owns the decision.
        oldWindow?.orderOut(nil)
        oldWindow?.contentView = nil
        newWindow.contentView = recorder
        await settle()
        try expect(recorder.window === newWindow && newWindow.isVisible && recorder.reelsAreSpinning,
                   "An old window's queued hide callback cannot stop a recorder in its new visible window")
        oldWindow?.close(); oldWindow = nil
        await settle()
        try expect(oldWindowLifetime.window == nil, "Rebinding visibility does not retain the detached old window")
        newWindow.contentView = nil
        await settle()
        try expect(recorder.window == nil && !recorder.reelsAreSpinning,
                   "Detaching the recorder stops animations and retires its window observation")
        newWindow.contentView = recorder
        await settle()
        try expect(recorder.reelsAreSpinning, "Reattaching to the visible new window restores recording motion")
        newWindow.close()
        await settle()
        try expect(!newWindow.isVisible && !recorder.reelsAreSpinning,
                   "Closing an attached recorder window stops both reels within the existing100ms lifecycle gate")
    }

    private static func run() async throws {
        let output = ProcessInfo.processInfo.environment["DABIN_VOICE_ROBOT_RENDER_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("voice_recording_robot_qa_output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard let screen = NSScreen.screens.first else { throw CocoaError(.featureUnsupported) }
        var reduced = false
        let robot = RobotView(frame: CGRect(x: 0, y: 0, width: 144, height: 112), reduceMotion: { reduced })
        robot.cornerCharacterFrame = CGRect(x: 36, y: 20, width: 72, height: 88)
        let window = NSWindow(contentRect: CGRect(x: screen.visibleFrame.minX + 30,
            y: screen.visibleFrame.minY + 30, width: 144, height: 112),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.sharingType = .none
        window.contentView = robot
        window.orderFrontRegardless()
        defer {
            robot.stopFeedback()
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple, isEnabled: true)
        robot.present(from: .right)
        robot.layoutSubtreeIfNeeded()
        await settle()
        try expect(robot.recordingSignIsVisible && !robot.recordingShowsVoiceRecorder,
                   "Ordinary clipboard/folder monitoring retains the destination sign")
        try expect(!robot.recordingReelsAreSpinning && robot.recordingProjectName == "Fictional Atlas",
                   "The normal project sign starts no recorder animation")
        try save(robot, scale: 2, name: "normal-project-sign@2x", output: output)

        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple,
                                  isEnabled: true, isVoiceRecording: true)
        robot.layoutSubtreeIfNeeded()
        await settle()
        try expect(robot.recordingShowsVoiceRecorder && robot.recordingSignIsVisible,
                   "Voice recording replaces the plate with a held recorder on the same robot")
        robot.digest(success: true, content: .file)
        try expect(robot.recordingShowsVoiceRecorder && robot.recordingReelsAreSpinning
                   && robot.recordingSignIsVisible && robot.currentReceiptReaction == nil,
                   "A successful manual file drop leaves the visible voice recorder spinning in both hands")
        try expect(robot.recordingSignFrame.size == VoiceRecordingRobotView.preferredSize,
                   "The recorder fits the existing 24-point held-prop reservation")
        try expect(robot.recordingProjectName == "Fictional Atlas"
            && robot.accessibilityLabel()?.contains("recording audio for Fictional Atlas") == true,
                   "The destination and explicit audio status remain accessible")
        try expect(!robot.hasActiveAmbientMotion, "Holding the recorder suppresses competing idle character motion")
        try expect(robot.recordingReelsAreSpinning, "Both reels animate only after the native window is visible")
        // Static reel-rim layers share the broader prefix. Inspect only the
        // two rotating hubs, then keep the real compositor-motion assertions.
        let expectedReelNames: Set<String> = ["voiceRecording.reel-0", "voiceRecording.reel-1"]
        let reels = descendants(robot.layer).filter { layer in
            layer.name.map { expectedReelNames.contains($0) } == true
        }
        try expect(reels.count == 2 && Set(reels.compactMap(\.name)) == expectedReelNames,
                   "The actual recorder contains exactly one independent layer for each rotating reel")
        for reel in reels {
            let spin = reel.animation(forKey: "voiceRecording.reel") as? CABasicAnimation
            try expect(spin?.keyPath == "transform.rotation.z" && spin?.repeatCount == .infinity
                && (spin?.duration ?? 0) >= 1.8, "Reels use slow compositor rotation without a polling timer")
        }
        // Freeze the actual animation at a known time and inspect the compositor,
        // rather than treating the presence of an animation key as visible motion.
        for reel in reels {
            guard let spin = reel.animation(forKey: "voiceRecording.reel")?.copy() as? CABasicAnimation else {
                throw CocoaError(.coderInvalidValue)
            }
            spin.speed = 0; spin.timeOffset = spin.duration / 4
            reel.add(spin, forKey: "voiceRecording.reel")
        }
        CATransaction.flush()
        await settle()
        for reel in reels {
            guard let rendered = reel.presentation() else { throw CocoaError(.coderInvalidValue) }
            try expect(abs(rendered.transform.m12) > 0.9,
                       "A frozen quarter turn differs from the stationary model on the actual presentation layer")
        }
        let center = CGPoint(x: robot.recordingSignFrame.midX, y: robot.recordingSignFrame.midY)
        try expect(robot.containsInteraction(center) && robot.hoverBounds.contains(center),
                   "The recorder preserves existing click, hover and drop geometry")
        var opens = 0
        robot.onDaily = { opens += 1 }
        try expect(robot.accessibilityPerformPress() && opens == 1, "The same robot remains an Open DaBin control")
        try save(robot, scale: 2, name: "voice-corner@2x", output: output)
        try save(robot, scale: 6, name: "voice-robot-native-illustration@6x", output: output)

        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple,
                                  isEnabled: true, isPaused: true, isVoiceRecording: true)
        try expect(robot.recordingSignIsVisible && robot.recordingShowsVoiceRecorder && !robot.recordingReelsAreSpinning,
                   "Pausing audio keeps the recorder visible and stops both reels")
        try expect(robot.accessibilityLabel()?.contains("paused") == true, "Paused audio has explicit accessible status")
        try save(robot, scale: 2, name: "voice-paused@2x", output: output)
        reduced = true
        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple,
                                  isEnabled: true, isVoiceRecording: true)
        try expect(robot.recordingSignIsVisible && !robot.recordingReelsAreSpinning,
                   "Reduce Motion keeps recording status legible without reel rotation")
        reduced = false
        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple,
                                  isEnabled: true, isVoiceRecording: true)
        try expect(robot.recordingReelsAreSpinning, "Recording resumes compositor motion when Reduce Motion is off")
        robot.hideCharacter()
        try expect(!robot.recordingSignIsVisible && !robot.recordingReelsAreSpinning,
                   "Hiding the companion removes all recorder animation")
        robot.present(from: .right)
        await settle()
        try expect(robot.recordingReelsAreSpinning, "Presenting the active recorder resumes its reels")
        window.orderOut(nil)
        await settle()
        try expect(!robot.recordingReelsAreSpinning, "An ordered-out native window consumes no reel animation work")
        window.orderFrontRegardless()
        await settle()
        try expect(robot.recordingReelsAreSpinning, "Returning the window restores active recording motion")
        try await verifyRecorderWindowOwnership(on: screen)

        // The exact same held recorder uses the existing camera-hole mask and
        // stage placement, including the mirrored side perch.
        reduced = true
        guard let layout = QuietOrbitLayout(cameraIsland: CGRect(x: 400, y: 666, width: 144, height: 34),
                                            displayFrame: CGRect(x: 0, y: 0, width: 944, height: 700)) else {
            throw CocoaError(.coderInvalidValue)
        }
        robot.cornerCharacterFrame = nil
        robot.orbitContentOffset = CGPoint(x: 0, y: 24)
        robot.frame = CGRect(origin: .zero, size: CGSize(width: layout.panelFrame.width, height: layout.panelFrame.height + 24))
        window.setContentSize(robot.frame.size)
        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple,
                                  isEnabled: true, isVoiceRecording: true)
        robot.revealOrbit(in: layout, at: .bottom)
        await settle()
        robot.layoutSubtreeIfNeeded()
        let camera = layout.cameraFrameInPanel.offsetBy(dx: 0, dy: 24)
        try expect(!robot.recordingSignFrame.intersects(camera), "The recorder never covers the physical camera housing")
        try expect(!robot.containsInteraction(CGPoint(x: camera.midX, y: camera.midY)),
                   "The camera housing remains mouse-pass-through")
        try expect(robot.recordingSignIsVisible && !robot.recordingReelsAreSpinning,
                   "Island presentation keeps the same recorder and honors Reduce Motion")
        try save(robot, scale: 2, name: "voice-island@2x", output: output)
        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple, isEnabled: true)
        try expect(!robot.recordingShowsVoiceRecorder && !robot.recordingReelsAreSpinning && robot.recordingSignIsVisible,
                   "Leaving audio mode restores the ordinary project sign")
        robot.setProjectRecording(projectName: "Fictional Atlas", color: .systemPurple,
                                  isEnabled: true, isPaused: true)
        try expect(!robot.recordingSignIsVisible && !robot.recordingReelsAreSpinning,
                   "Pausing ordinary Auto Capture retains its existing remove-sign behavior")
        let report: [String: Any] = ["checks": checks, "passed": true,
            "scope": "Actual native robot and recorder, fictional state, own-process window; no audio/clipboard/user archive",
            "renders": ["normal-project-sign@2x.png", "voice-corner@2x.png", "voice-paused@2x.png",
                        "voice-island@2x.png", "voice-robot-native-illustration@6x.png"],
            "limitations": "Synthetic placement and deterministic compositor sampling, not a real microphone/system-audio test"]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"), options: .atomic)
        print("PASS: \(checks) voice recorder artwork, compositor motion, visibility, pause, Reduce Motion, input and camera geometry checks; \(output.path)")
    }
}
