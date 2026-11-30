import AppKit
import AVFoundation
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class VoiceUIReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { fatalError("Voice UI QA must not request notification permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Changes only the four values the actual recording header observes.
@MainActor private final class HeaderVoiceFixture: HeaderVoiceSession {
    @Published var phase: AutoRecordPresentation.State = .idle
    var hasActiveSession: Bool { phase != .idle }
    var isRecording: Bool { phase == .recording }
    var isPaused: Bool { phase == .paused }
    var statusText: String { isPaused ? "Audio recording paused" : "Recording Mac audio" }
}

/// The selectors address only this fixture's own native/SwiftUI accessibility
/// tree. No system Accessibility client or external application is controlled.
@MainActor private struct VoiceUIAX {
    let object: NSObject
    func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
    }
    var identifier: String? { value("accessibilityIdentifier") as? String }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), value("accessibilityValue")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
    var textValue: String? { value("accessibilityValue") as? String }
    var frame: CGRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> CGRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var children: [Any] {
        var result = [Any]()
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(name) as? [Any] { result += values }
        }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

/// Forward the native tracking-area event to the view's real registered owner.
/// Synthetic mouseMoved events alone do not make AppKit enter a tracking area.
private final class VoiceUITrackingEvent: NSEvent {
    weak var targetWindow: NSWindow?
    let area: NSTrackingArea
    let point: NSPoint
    let eventType: NSEvent.EventType
    let stamp = ProcessInfo.processInfo.systemUptime
    init(window: NSWindow, area: NSTrackingArea, point: NSPoint, type: NSEvent.EventType) {
        targetWindow = window; self.area = area; self.point = point; eventType = type
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("Unused fixture decoder") }
    override var type: NSEvent.EventType { eventType }
    override var window: NSWindow? { targetWindow }
    override var windowNumber: Int { targetWindow?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var trackingArea: NSTrackingArea? { area }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var timestamp: TimeInterval { stamp }
}

/// Menu/setup/detail interactions at 400 points. Start recording, Download,
/// Transcribe, Copy, and Show original are never pressed. The audio is silent
/// synthetic AAC; all data/preferences/windows belong to this process.
@main @MainActor private final class VoiceUIInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 75)
        watchdog.setEventHandler { fputs("Voice UI QA exceeded 75 seconds\n", stderr); _exit(2) }
        watchdog.resume(); defer { watchdog.cancel() }
        let app = NSApplication.shared, delegate = VoiceUIInteractionTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await Self.run(); result = 0 }
            catch { fputs("Voice UI interaction QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: VoiceUIInteractionTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "VoiceUIInteractionTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func nodes() -> [VoiceUIAX] {
        var result = [VoiceUIAX](), seen = Set<ObjectIdentifier>()
        func visit(_ object: NSObject, depth: Int) {
            guard depth < 35, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = VoiceUIAX(object: object); result.append(node)
            for child in node.children { if let child = child as? NSObject { visit(child, depth: depth + 1) } }
        }
        for window in NSApp.windows where window.isVisible {
            if let content = window.contentView { visit(content, depth: 0) }
        }
        return result
    }

    private static func find(_ identifier: String) -> VoiceUIAX? { nodes().first { $0.identifier == identifier } }
    private static func settle(_ milliseconds: Int = 180) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
    private static func expectMenuTransition(_ condition: @autoclosure () -> Bool, _ message: String) async throws {
        // The outgoing menu stays in AppKit's accessibility tree for its closing animation.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !condition() && clock.now < deadline { await settle(20) }
        try expect(condition(), message)
    }
    private static func press(_ identifier: String) async throws {
        let deadline = Date().addingTimeInterval(2)
        while find(identifier) == nil && Date() < deadline { await settle(30) }
        guard let node = find(identifier) else {
            throw NSError(domain: "VoiceUIInteractionTests", code: 100,
                userInfo: [NSLocalizedDescriptionKey: "Missing native control \(identifier); present: \(nodes().compactMap(\.identifier))"])
        }
        try expect(node.press(), "\(identifier) accepts its actual native accessibility action")
        await settle()
    }

    /// Measure the mounted board in screen coordinates (AppKit's y-axis points up).
    /// A passing menu must move the collection, not simply paint over the first card.
    private static func checkBubbleCreateLayout(captureID: UUID, hosting: NSView, output: URL) async throws {
        let controls = ["timeline-action-add", "workspace-project-picker", "global-search",
                        "primary-workspace", "primary-today", "primary-inbox"]
        let card = "caption-select-" + captureID.uuidString
        func frame(_ id: String) throws -> CGRect {
            for node in nodes() where node.identifier == id {
                if let cell = node.object as? NSCell, let view = cell.controlView, let window = view.window {
                    return window.convertToScreen(view.convert(view.bounds, to: nil))
                }
                if !node.frame.isEmpty { return node.frame }
            }
            throw NSError(domain: "VoiceUIInteractionTests", code: 101,
                userInfo: [NSLocalizedDescriptionKey: "Missing visible geometry for " + id])
        }
        func matches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
            abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.maxX - rhs.maxX) <= 1 &&
            abs(lhs.minY - rhs.minY) <= 1 && abs(lhs.maxY - rhs.maxY) <= 1
        }
        let resting = try controls.map(frame)
        let restingCard = try frame(card)
        try await press("timeline-action-add")
        await settle(250)
        let opened = try controls.map(frame)
        try expect(zip(resting, opened).allSatisfy { matches($0.0, $0.1) },
                   "Create keeps the toolbar opener, project, search and all three tabs stationary")
        let commands = try ["new-menu-task", "new-menu-voice", "new-menu-auto-capture"].map(frame)
        let bounds = commands.reduce(CGRect.null) { $0.union($1) }
        let openCard = try frame(card)
        try expect(bounds.maxY <= (opened.map(\.minY).min() ?? 0) + 1 &&
                   openCard.maxY <= bounds.minY + 1 && restingCard.maxY - openCard.maxY >= bounds.height - 2,
                   "Create fits below the fixed tabs and displaces the collection by at least the command stack height")
        try save(hosting, name: "bubble-create-400", output: output)
        try await press("timeline-action-add")
        await settle(250)
        let closed = try controls.map(frame)
        let closedCard = try frame(card)
        try expect(find("new-menu-task") == nil && zip(resting, closed).allSatisfy { matches($0.0, $0.1) }
                   && matches(restingCard, closedCard), "Dismissing Create restores the collection and header geometry")
    }

    private static func save(_ view: NSView, name: String, output: URL) throws {
        view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: output.appendingPathComponent(name + "@2x.png"), options: .atomic)
    }

    private static func makeSilentAudio(_ url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].initialize(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000],
            commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    private static func primeAccessibility() async throws {
        let result = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(result == .success, "Own-process accessibility is available before inspecting controls")
        await settle(100)
    }

    private static func checkHeaderOwnership(root: URL) async throws {
        // Keep the recording states, route changes and AX tree in a separate host.
        // Replacing the live board's contentView would detach its popover anchor.
        let store = try CaptureStore(root: root.appendingPathComponent("HeaderArchive"))
        let suite = "DaBinHeaderVoiceUI.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AutoCaptureSettings(defaults: defaults)
        let auto = AutoCaptureService(settings: settings, input: InputService(store: store),
            pasteboardProvider: { fatalError("Header QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: VoiceUIReminderClient()), autoCapture: auto)
        defer { auto.shutdown(); previews.shutdown(); state.voiceTranscription.cancel() }
        state.openDaily()
        state.isBoardVisible = true
        settings.setClipboardEnabled(true)
        settings.setPaused(true)

        let voice = HeaderVoiceFixture()
        let host = NSHostingView(rootView: RecordingHeaderButton(state: state, voice: voice))
        let window = DaBinPanel(contentRect: CGRect(x: 90, y: 90, width: 400, height: 80),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        window.contentView = host
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        await settle()
        try await primeAccessibility()
        let autoID = "timeline-auto-capture"
        let audioID = "timeline-voice-recording"
        func indicator(in view: NSView) -> AutoRecordIndicatorView? {
            if let indicator = view as? AutoRecordIndicatorView { return indicator }
            for child in view.subviews { if let found = indicator(in: child) { return found } }
            return nil
        }

        await settle()
        try expect(find(autoID)?.label == "Resume Auto Capture" && find(audioID) == nil,
                   "The actual header initially exposes the paused Auto Capture action")
        let footprint = find(autoID)?.frame ?? .zero
        try expect(abs(footprint.width - 40) <= 1 && abs(footprint.height - 34) <= 1,
                   "The paused Auto Capture slot keeps its toolbar hit target")
        for phase: AutoRecordPresentation.State in [.recording, .paused, .recording] {
            state.showingVoiceRecording = false
            voice.phase = phase
            await settle()
            try expect(find(autoID) == nil && find(audioID)?.label == "Audio recording controls"
                && find(audioID)?.textValue == voice.statusText,
                "\(phase): only the audio action and its actual status are exposed")
            try expect(find(audioID)?.frame == footprint && indicator(in: host)?.mode == .audio
                && indicator(in: host)?.presentation.state == phase
                && indicator(in: host)?.visibleSymbol == (phase == .paused ? "pause.fill" : "ear"),
                "\(phase): the ear and pause mark update in the same toolbar slot")
            try await press(audioID)
            try expect(state.showingVoiceRecording && settings.isPaused && !state.autoCapture.isRunning,
                       "\(phase): pressing opens the voice controls and leaves Auto Capture paused")
        }
        voice.phase = .idle
        state.showingVoiceRecording = false
        await settle()
        try expect(find(audioID) == nil && find(autoID)?.label == "Resume Auto Capture" && find(autoID)?.frame == footprint
            && indicator(in: host)?.mode == .autoCapture && indicator(in: host)?.visibleSymbol == "pause.fill",
            "Ending voice restores the original paused control, action and footprint")
        settings.setEnabled(false)
        await settle()
        try await press(autoID)
        try expect(state.route == .settings && !state.showingVoiceRecording
            && state.voiceRecording.recorder.recoverableDirectoryURL == nil && !state.autoCapture.isRunning,
            "The restored inactive action opens Auto Capture setup without creating a voice session or starting monitoring")
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceUI-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try await checkHeaderOwnership(root: root)
        let suite = "DaBinVoiceUI.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let settings = AutoCaptureSettings(defaults: defaults)
        let auto = AutoCaptureService(settings: settings, input: InputService(store: store),
            pasteboardProvider: { fatalError("Voice UI QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: VoiceUIReminderClient()), autoCapture: auto)
        defer { auto.shutdown(); previews.shutdown(); state.voiceTranscription.cancel() }
        let audio = root.appendingPathComponent("Fictional.m4a")
        try makeSilentAudio(audio)
        let original = try Data(contentsOf: audio)
        var metadata = VoiceCaptionMetadata(duration: 2, sources: [.macAudio, .microphone])
        metadata.transcriptState = .ready
        metadata.transcript = "Fictional review: send the revised illustration on Thursday."
        metadata.segments = [VoiceTranscriptSegment(startTime: 0, endTime: 2, speaker: "Speaker 1", text: metadata.transcript)]
        metadata.diarizationPerformed = true
        let capture = try await store.importVoiceCaption(audio, metadata: metadata, title: "Client review · voice notes",
            at: Date(), timeZone: .current, projectName: nil)
        state.openDaily()
        state.isBoardVisible = true
        let theme = ThemeSettings(defaults: defaults)
        let hosting = DailyCaptureHostingView(state: state, theme: theme)
        hosting.frame = CGRect(x: 0, y: 0, width: 400, height: 640)
        let window = DaBinPanel(contentRect: CGRect(x: 90, y: 90, width: 400, height: 640),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.becomesKeyOnlyIfNeeded = false
        window.acceptsMouseMovedEvents = true; window.sharingType = .none
        window.contentView = hosting
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("voice_ui_qa_output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await settle(350)
        try expect(NSApp.isActive && window.isKeyWindow && hosting.bounds.width == 400,
                   "The actual workspace is active and key at 400 logical points")
        // SwiftUI materializes virtual controls when an accessibility client
        // requests this process's window hierarchy. Keep the main actor free
        // to answer that bounded request before inspecting its native nodes.
        try await primeAccessibility()
        if theme.workspaceStyle.usesRoundedSurfaces {
            try await checkBubbleCreateLayout(captureID: capture.id, hosting: hosting, output: output)
        }
        try expect(find("timeline-action-add") != nil, "The fixed header retains its plus control")
        try expect(find("timeline-auto-capture") != nil && find("timeline-voice-recording") == nil,
                   "An idle voice recorder leaves the existing Auto Capture eye in the fixed header")
        try expect(state.voiceRecording.phase == .idle && state.voiceRecording.recorder.recoverableDirectoryURL == nil,
                   "Opening the workspace does not initialize recording hardware or a pending audio session")
        try await press("timeline-action-add")
        try expect(find("new-menu-task") != nil && find("new-menu-voice") != nil && find("new-menu-auto-capture") != nil,
                   "Click opens New task, Voice recording and Auto Capture choices together")
        try await press("new-menu-task")
        try expect(state.route == .newTask && !state.showingVoiceRecording,
                   "The preserved New task menu action opens the existing task editor")
        state.openDaily(); await settle()
        try await press("timeline-action-add")
        try await press("new-menu-voice")
        try expect(state.showingVoiceRecording && find("voice-recording-panel") != nil,
                   "The voice choice opens its actual setup panel")
        try expect(state.voiceRecording.includeMicrophone && find("voice-include-microphone") != nil
            && nodes().contains { $0.label.contains("Sound played by your Mac") },
                   "Setup defaults to Mac audio plus microphone and states both sources")
        try expect(find("voice-start") != nil && state.voiceRecording.phase == .idle
            && !state.voiceRecording.hasActiveSession && state.voiceRecording.recorder.recoverableDirectoryURL == nil,
                   "Viewing setup leaves Start explicit and requests no recording session")
        guard let start = find("voice-start"),
              let optionalModels = find("voice-download-models") ?? find("voice-download-speaker-models") ?? find("voice-model-licenses"),
              let sheet = window.attachedSheet, let sheetContent = sheet.contentView else {
            throw NSError(domain: "VoiceUIInteractionTests", code: 102,
                userInfo: [NSLocalizedDescriptionKey: "Voice setup must expose its own Start and optional model controls in the presented sheet"])
        }
        var readingViewports: [CGRect] = []
        func collectViewports(_ view: NSView) {
            if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
               scroll.documentView != nil, scroll.contentView.bounds.height > 1 {
                readingViewports.append(sheet.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil)))
            }
            view.subviews.forEach(collectViewports)
        }
        collectViewports(sheetContent)
        try expect(!start.frame.isEmpty && !optionalModels.frame.isEmpty
            && readingViewports.contains { $0.insetBy(dx: -1, dy: -1).contains(start.frame) }
            && start.frame.minY >= optionalModels.frame.maxY,
            "Start is fully visible in setup's actual native reading viewport and comes before optional model setup; start=\(start.frame), optional=\(optionalModels.frame), viewports=\(readingViewports)")
        if let sheet = window.attachedSheet?.contentView { try save(sheet, name: "voice-setup-400", output: output) }
        try await press("voice-panel-close")
        try expect(!state.showingVoiceRecording && state.voiceRecording.phase == .idle && store.captures.count == 1,
                   "Closing setup creates no audio, caption or capture-state change")
        try expect(find("timeline-auto-capture") != nil && find("timeline-action-add") != nil,
                   "Closing setup restores the same header controls without removing the plus or Auto Capture")

        let selectID = "caption-select-" + capture.id.uuidString
        try expect(find("voice-caption-thumbnail") != nil, "The saved voice card renders its preview instead of a filename")
        try await press(selectID)
        try expect(find(selectID)?.textValue == "Selected", "Voice cards retain the ordinary selection action")
        try await press(selectID)
        try expect(find(selectID)?.textValue == "Not selected", "Selection can be cleared without opening the voice card")
        try save(hosting, name: "voice-caption-card-400", output: output)
        state.openCapture(capture.id); await settle(350)
        try expect(find("voice-caption-detail") != nil && find("voice-playback-toggle") != nil,
                   "The saved voice caption opens the actual transcript and playback detail")
        try expect(["preview", "reminder", "comments", "details"].allSatisfy {
            find("detail-section-" + $0) != nil
        } && find("detail-pane-comments") != nil,
                   "Voice captions expose the four caption tabs and inline comments under the recording")
        try expect(nodes().contains { $0.label.contains(metadata.transcript) }
            && nodes().contains { $0.label.contains("Speaker 1") },
                   "Saved text and anonymous speaker labels remain visible in the native detail")
        try expect(find("voice-copy-transcript") != nil && find("detail-action-show-original") != nil,
                   "Transcript copy and original access remain available without invoking the clipboard or an external app")
        try save(hosting, name: "voice-caption-detail-400", output: output)
        try await press("capture-convert-to-task-" + capture.id.uuidString)
        try expect(capture.isTask && capture.voiceMetadata == metadata, "Make task preserves the voice metadata and transcript")
        await settle(250)
        try expect(find("voice-caption-detail") != nil && find("voice-playback-toggle") != nil,
                   "Task conversion retains the same usable voice preview and playback controls")
        try save(hosting, name: "voice-task-detail-400", output: output)
        guard let managed = store.managedURL(for: capture) else { throw CocoaError(.fileReadNoSuchFile) }
        let savedBytes = try Data(contentsOf: managed)
        try expect(savedBytes == original && state.voiceRecording.phase == .idle,
                   "All menu, selection and task flows preserve original audio without starting recording")

        state.openDaily(); await settle(250)
        guard let plus = find("timeline-action-add") else { throw CocoaError(.fileReadNoSuchFile) }
        let center = window.convertPoint(fromScreen: NSPoint(x: plus.frame.midX, y: plus.frame.midY))
        struct TrackingTarget {
            let view: NSView
            let area: NSTrackingArea
            let owner: NSObject
        }
        func trackingTargets(_ root: NSView) -> [TrackingTarget] {
            root.updateTrackingAreas()
            let point = root.convert(center, from: nil)
            let matches = root.trackingAreas.compactMap { area -> TrackingTarget? in
                guard area.options.contains(.mouseEnteredAndExited),
                      !root.isHiddenOrHasHiddenAncestor, root.visibleRect.contains(point),
                      area.options.contains(.inVisibleRect) || area.rect.contains(point),
                      let owner = area.owner as? NSObject,
                      owner.responds(to: NSSelectorFromString("mouseEntered:")),
                      owner.responds(to: NSSelectorFromString("mouseExited:")) else { return nil }
                return TrackingTarget(view: root, area: area, owner: owner)
            }
            return matches + root.subviews.flatMap(trackingTargets)
        }
        let targets = trackingTargets(hosting)
        try expect(!targets.isEmpty, "Hover fixture finds actual entered/exited tracking areas over the visible plus")
        func deliverTracking(_ type: NSEvent.EventType) {
            let selector = NSSelectorFromString(type == .mouseEntered ? "mouseEntered:" : "mouseExited:")
            for target in targets {
                let event = VoiceUITrackingEvent(window: window, area: target.area, point: center, type: type)
                _ = target.owner.perform(selector, with: event)
            }
        }
        if theme.workspaceStyle.usesRoundedSurfaces {
            try await press("workspace-project-picker")
            try await press("project-picker-new")
            guard let field = nodes().compactMap({ $0.object as? NSTextField })
                    .first(where: { $0.placeholderString == "Client or project name" }) else {
                throw NSError(domain: "VoiceUIInteractionTests", code: 103,
                    userInfo: [NSLocalizedDescriptionKey: "Missing mounted project draft field"])
            }
            field.selectText(nil)
            guard let editor = field.currentEditor() as? NSTextView else { throw CocoaError(.coderValueNotFound) }
            let draft = "Fictional sleeve proofs"
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            deliverTracking(.mouseExited)
            deliverTracking(.mouseEntered)
            await settle(450)
            try expect(find("new-menu-task") == nil && field.window === window && editor.string == draft &&
                       window.firstResponder === editor,
                       "Hovering over + keeps the active project's unsubmitted name and text editor")
            // Accessibility switches menus without generating an outside mouseDown.
            try await press("timeline-action-add")
            try await expectMenuTransition(find("new-menu-task") != nil && find("project-picker-name") == nil,
                       "Explicit Create replaces the project picker")
            try await press("workspace-project-picker")
            try await expectMenuTransition(find("project-picker-search") != nil && find("new-menu-task") == nil,
                       "The earlier toolbar control can replace the later Create control")
            try await press("workspace-project-picker")
            try await expectMenuTransition(find("new-menu-task") == nil && find("project-picker-search") == nil &&
                       !state.workspace.projectNames.contains(draft),
                       "Dismissal never reopens the superseded menu or commits an abandoned draft")
        }
        deliverTracking(.mouseExited)
        deliverTracking(.mouseEntered)
        await settle(100)
        deliverTracking(.mouseExited)
        await settle(300)
        try expect(find("new-menu-voice") == nil && state.voiceRecording.phase == .idle,
                   "Leaving the real plus tracking area before the delay cancels hover without starting capture")
        deliverTracking(.mouseEntered)
        await settle(450)
        let hoverOpened = find("new-menu-voice") != nil && find("new-menu-task") != nil
        if theme.workspaceStyle.usesRoundedSurfaces {
            // Hit the actual opener through the board overlay rather than invoking
            // its accessibility action; an outside-dismiss layer could eat the click.
            let timestamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
                    timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: center, modifierFlags: [],
                    timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)
            else { throw CocoaError(.coderValueNotFound) }
            NSApp.postEvent(up, atStart: true)
            window.sendEvent(down)
            if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true),
               remaining.windowNumber == window.windowNumber { window.sendEvent(remaining) }
            await settle(180)
            try expect(find("new-menu-task") != nil && state.voiceRecording.phase == .idle,
                       "Clicking the plus after hover keeps the Bubble choices open without starting capture")
            var taskOpenCount = 0
            let routeObserver = state.$route.dropFirst().sink { route in
                if route == .newTask { taskOpenCount += 1 }
            }
            defer { routeObserver.cancel() }
            try await press("new-menu-task")
            try await expectMenuTransition(state.route == .newTask && find("new-menu-task") == nil,
                       "The confirmed hover menu opens the task editor and closes")
            try expect(taskOpenCount == 1, "Choosing New task dispatches the action exactly once")
        }
        let report: [String: Any] = ["checksBeforeHoverGate": checks, "widthPoints": 400,
            "hoverOpened": hoverOpened, "hoverMethod": "Real native tracking area owner receives its own entered/exited events; no global cursor manipulation",
            "trackingOwners": targets.map { String(describing: type(of: $0.owner)) },
            "hoverCancelledOnExit": true,
            "recordingRemainedIdle": state.voiceRecording.phase == .idle,
            "originalBytesPreserved": savedBytes == original,
            "scope": "Fictional saved voice card/detail/task, real menu/setup actions; no Start, Download, Transcribe, Copy or external opening"]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"), options: .atomic)
        try expect(hoverOpened, "Hovering plus opens the same choices without clicking or requesting input permissions")
        try expect(state.voiceRecording.phase == .idle && state.voiceRecording.recorder.recoverableDirectoryURL == nil,
                   "Hover only exposes choices; it never starts audio capture")
        print("PASS: \(checks) 400-point voice menu, setup, saved transcript, selection and task-preservation interactions; \(output.path)")
    }
}
