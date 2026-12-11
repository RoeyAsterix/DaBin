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
        if let toggle = object as? NSSwitch, toggle.isEnabled {
            toggle.performClick(nil)
            return true
        }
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

/// Menu/setup/detail interactions at 400 points and a separate live recording
/// fixture with injected inputs. No hardware or downloads. The audio is silent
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
        let pressed = nodes().filter { $0.identifier == identifier }.contains { $0.press() }
        try expect(pressed, "\(identifier) accepts its native action (\(type(of: node.object)))")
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
        let commandIDs = ["new-menu-task", "new-menu-voice", "new-menu-auto-capture"]
        try await expectMenuTransition(commandIDs.allSatisfy { (try? frame($0)) != nil },
                                       "All three Create commands acquire visible frames")
        await settle(250)
        let opened = try controls.map(frame)
        try expect(zip(resting, opened).allSatisfy { matches($0.0, $0.1) },
                   "Create keeps the toolbar opener, project, search and all three tabs stationary")
        let commands = try commandIDs.map(frame)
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


    /// The real recorder starts on a synthetic route. Reaching a physical
    /// microphone or a screen stream is a fixture failure.
    private actor SilentInput: VoiceSystemAudioInput {
        func start() {}
        func pause() {}
        func close() {}
    }

    private static func checkMiniRecorder(root: URL) async throws {
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("voice_ui_qa_output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("Compact")
        let store = try CaptureStore(root: archive)
        let suite = "DaBinCompactVoiceUI.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let previews = PreviewService(store: store, defaults: defaults)
        let theme = ThemeSettings(defaults: defaults)
        theme.setDarkMode(false)
        var writer: VoiceAudioFileWriter?
        let recorder = VoiceAudioRecorder(microphoneAccess: { fatalError("No hardware in this test") },
            systemRoute: { enabled in precondition(enabled); return .audioTap },
            makeSystemInput: { writer = $0; return SilentInput() })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: VoiceUIReminderClient()), voiceRecorder: recorder)
        let corners = CornerController(state: state, input: InputService(store: store),
            placementDefaults: defaults, theme: theme, animateRobotTransitions: true)
        defer { corners.shutdown(); state.autoCapture.shutdown(); previews.shutdown(); state.voiceTranscription.cancel() }
        let recording = state.voiceRecording
        let draft = recording.commentDraft
        let mini = corners.compactRecording
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        buffer.frameLength = 4_800
        buffer.floatChannelData![0].initialize(repeating: 0, count: 4_800)
        func sendBuffer() { writer?.append(buffer, source: .system, hostTime: VoiceAudioFileWriter.hostTime) }
        let external = CGRect(x: -1440, y: -350, width: 1440, height: 870)
        for point in [CGPoint(x: -1440, y: -348), CGPoint(x: 100, y: 610)] {
            try expect(external.contains(CompactRecordingWindow.frame(topLeft: point, visible: external, editing: true)),
                       "Opening comments keeps the whole panel in the usable display area")
        }
        state.openDaily()
        corners.startWindowObservation()
        corners.showBoard(immediate: true)
        await settle(300)
        state.showVoiceRecording()
        recording.selectSources(system: true, microphone: false)
        recording.transcribeAfterSaving = false
        await settle(300)
        if let content = corners.board.attachedSheet?.contentView {
            try save(content, name: "meeting-ready-light", output: output)
        }
        try await press("voice-start")
        try await expectMenuTransition(recording.isRecording && find("voice-minimize") != nil,
                                       "Minimize is available only on a live recorder")
        let sessionID = recording.currentSessionID
        sendBuffer()
        if let content = corners.board.attachedSheet?.contentView {
            try expect(find("voice-recording-duration") != nil, "Live elapsed time remains accessible")
            try checkTransportLayout()
            try expect(find("voice-comment-section") != nil && find("voice-options-content") == nil
                       && find("meeting-recording-context") == nil && find("voice-title") == nil,
                       "Recording keeps only the robot transport and comment area in the primary panel")
            if let sheet = corners.board.attachedSheet {
                try expect(sheet.frame.width <= 328 && sheet.frame.height < 330,
                           "The active robot recorder remains compact with the comment area visible")
            }
            try save(content, name: "recording-active", output: output)
        }
        try await press("voice-minimize")
        try await expectMenuTransition(!corners.board.isVisible && mini.panel?.isVisible == true,
                                       "Minimize finishes the sheet dismissal and tucks away the workspace")
        guard let panel = mini.panel, let host = panel.contentView else { throw CocoaError(.coderValueNotFound) }
        try expect(recording.currentSessionID == sessionID && recording.isRecording && corners.board.attachedSheet == nil,
                   "Changing windows keeps the recording session alive")
        let start = recorder.commentTime
        sendBuffer()
        await settle(620)
        sendBuffer()
        try expect(recorder.commentTime > start + 0.5 && recorder.elapsedTime > start,
                   "Audio clock continues with no workspace visible")
        try expect(panel.frame.height <= 55 && find("voice-meeting-note") == nil, "The initial bar has one row")
        let ids = ["voice-mini-comment", "voice-mini-pause", "voice-mini-stop", "voice-mini-restore", "voice-mini-hide"]
        for id in ids {
            guard let node = find(id) else { throw CocoaError(.coderValueNotFound) }
            try expect(!node.frame.isEmpty && panel.frame.insetBy(dx: -1, dy: -1).contains(node.frame),
                       "The \(id) button is inside the compact bar: \(node.frame) \(panel.frame)")
        }
        try save(host, name: "recording-mini", output: output)
        let top = panel.frame.maxY
        try await press("voice-mini-comment")
        try expect(panel.frame.maxY == top && panel.frame.height <= 130 && find("voice-meeting-note") != nil,
                   "Comments open under the controls without moving the buttons")
        guard let editor = panel.firstResponder as? NSTextView else {
            throw NSError(domain: "VoiceUI", code: 201, userInfo: [NSLocalizedDescriptionKey: "Comment click must focus the native field editor"])
        }
        editor.insertText("Send the ", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        let anchor = draft.seconds
        try expect(anchor != nil && draft.text == "Send the ", "First typed text captures the audio offset")
        editor.insertText("updated estimate", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        try expect(draft.seconds == anchor && draft.text == "Send the updated estimate", "Editing keeps the first timestamp")
        try save(host, name: "recording-mini-editing", output: output)
        try await press("voice-mini-restore")
        try await expectMenuTransition(corners.board.isVisible && find("voice-recording-panel") != nil && mini.panel == nil,
                                       "Restore shows one full recorder")
        try expect(draft.seconds == anchor && draft.text == "Send the updated estimate", "Restore preserves the unsent draft")
        try await press("voice-add-meeting-note")
        try expect(recording.meetingNotes.first?.seconds == anchor && draft.text.isEmpty, "Submit preserves the original timestamp")
        try await press("voice-pause-resume")
        try expect(recording.isPaused, "Pausing before minimizing freezes capture")
        let paused = recorder.commentTime
        guard let sheet = corners.board.attachedSheet else { throw CocoaError(.coderValueNotFound) }
        try checkTransportLayout()
        if let content = sheet.contentView {
            try save(content, name: "recording-paused", output: output)
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46) else {
                throw CocoaError(.coderValueNotFound)
            }
            NSApp.sendEvent(event)
        }
        try await expectMenuTransition(!corners.board.isVisible && find("voice-mini-comment") != nil, "Command-M minimizes while paused")
        try await press("voice-mini-comment")
        guard let second = mini.panel, let secondHost = second.contentView,
              let secondEditor = second.firstResponder as? NSTextView else { throw CocoaError(.coderValueNotFound) }
        secondEditor.insertText("לשלוח את ההצעה", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        try expect(draft.seconds == paused && recorder.commentTime == paused, "Paused comments exclude the paused interval")
        guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: second.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { throw CocoaError(.coderValueNotFound) }
        second.sendEvent(enter)
        await settle()
        try expect(recording.meetingNotes.count == 2 && recording.meetingNotes.last?.text == "לשלוח את ההצעה",
                   "Return saves the Hebrew comment exactly once")
        let receipts = try VoicePendingArchive(archiveRoot: archive).discover()
        try expect(receipts.first?.meeting?.notes == recording.meetingNotes, "Recovery already contains both accepted comments")
        theme.setDarkMode(true)
        await settle()
        try save(secondHost, name: "recording-mini-paused", output: output)
        try await press("voice-mini-pause")
        try expect(recording.isRecording && recording.currentSessionID == sessionID, "Resume on mini continues the same session")
        sendBuffer()
        draft.update(String(repeating: "x", count: 1_201), at: recorder.commentTime)
        await settle()
        try await press("voice-add-meeting-note")
        try expect(draft.error != nil && draft.text.count == 1_201 && recording.meetingNotes.count == 2, "Rejected comments stay editable")
        draft.update("", at: recorder.commentTime)
        draft.update("Follow up tomorrow", at: recorder.commentTime)
        try await press("voice-mini-comment")
        try expect(second.frame.height <= 55 && draft.text == "Follow up tomorrow", "Folding comments keeps a draft")
        try await press("voice-mini-hide")
        try expect(mini.panel == nil && recording.isRecording && !corners.board.isVisible, "Hide leaves recording running")
        sendBuffer()
        corners.showBoard(immediate: true)
        await settle()
        try await press("timeline-voice-recording")
        try await press("voice-minimize")
        try await expectMenuTransition(!corners.board.isVisible && find("voice-meeting-note") != nil,
                                       "The recording indicator reopens the same draft after hiding")
        try expect(recording.currentSessionID == sessionID && draft.text == "Follow up tomorrow", "No new recording on reopen")
        sendBuffer()
        try await press("voice-mini-stop")
        try await expectMenuTransition(recording.savedCaptureID != nil && !recording.isSaving, "Mini Stop & save archives the recording")
        try expect(!corners.board.isVisible && store.captures.count == 1, "Saving in compact mode leaves the user's workspace alone")
        let saved = try CaptureStore(root: archive)
        guard let metadata = saved.captures.first?.voiceMetadata, let notes = metadata.meeting?.notes else { throw CocoaError(.coderValueNotFound) }
        try expect(notes.count == 3 && notes == recording.meetingNotes && notes[2].text == "Follow up tomorrow"
                   && notes[0].seconds == anchor && notes[1].seconds == paused && notes[2].seconds <= metadata.duration,
                   "The finished recording retains each comment once with a playable offset")
        try await press("voice-mini-restore")
        try await press("voice-open-caption")
        try await expectMenuTransition(find("voice-comment-time-" + notes[1].id.uuidString) != nil,
                                       "Reopened comments have playback buttons")
        state.openDaily()
        state.showVoiceRecording()
        recording.makeMeeting = false
        recording.selectSources(system: true, microphone: false)
        recording.transcribeAfterSaving = false
        await settle(280)
        try await press("voice-start")
        try expect(recording.isRecording && draft.text.isEmpty && recording.meetingNotes.isEmpty, "A new memo starts clean")
        if let content = corners.board.attachedSheet?.contentView {
            try checkTransportLayout()
            try save(content, name: "recording-memo-dark", output: output)
        }
        sendBuffer()
        draft.update("Voice memo idea", at: recorder.commentTime)
        await settle()
        try await press("voice-add-meeting-note")
        sendBuffer()
        try await press("voice-stop-save")
        try await expectMenuTransition(recording.savedCaptureID != nil && !recording.isSaving, "A plain memo also saves comments")
        guard let memo = recording.savedCaptureID.flatMap({ store.currentCapture(id: $0) }),
              let memoMetadata = memo.voiceMetadata else { throw CocoaError(.coderValueNotFound) }
        try expect(memoMetadata.meeting == nil && memoMetadata.memoComments?.first?.text == "Voice memo idea"
                   && memoMetadata.searchIndexText.contains("Voice memo idea"), "Comments do not enable meetings for a memo")
        try state.voiceTranscription.meetingAssistant.promote(memo)
        try expect(memo.voiceMetadata?.meeting?.notes == memoMetadata.memoComments && memo.voiceMetadata?.memoComments == nil,
                   "Promoting the memo keeps all original timestamps exactly once")
        try await press("voice-panel-close")
        let task = try store.capture(text: "Update the budget")[0]
        try store.convertToTask(task)
        try store.setOrganization(task, pinned: false, projectName: "Example project")
        state.showVoiceRecording(parentTask: task)
        await settle(300)
        try await press("voice-start")
        sendBuffer()
        try await press("voice-minimize")
        try await expectMenuTransition(!corners.board.isVisible && mini.panel?.isVisible == true, "A task memo can also be minimized")
        try await press("voice-mini-comment")
        guard let taskEditor = mini.panel?.firstResponder as? NSTextView else { throw CocoaError(.coderValueNotFound) }
        taskEditor.insertText("Check the total", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        sendBuffer()
        try await press("voice-mini-stop")
        try await expectMenuTransition(recording.savedCaptureID != nil && !recording.isSaving, "A task recording saves while minimized")
        let attachments = store.attachments(for: task)
        try expect(attachments.count == 1 && attachments[0].projectName == task.projectName
                   && attachments[0].voiceMetadata?.memoComments?.first?.text == "Check the total"
                   && attachments[0].voiceMetadata?.meeting == nil, "Mini stop preserves the original parent task and comment")
        corners.shutdown()
        try expect(mini.panel == nil && state.onMinimizeRecording == nil, "Disposal removes the mini panel and callback")
    }

    private static func checkTransportLayout() throws {
        guard let pause = find("voice-pause-resume")?.frame, let stop = find("voice-stop-save")?.frame,
              let minimize = find("voice-minimize")?.frame, let close = find("voice-panel-close")?.frame else {
            throw CocoaError(.coderValueNotFound)
        }
        try expect(!pause.isEmpty && !stop.isEmpty && abs(pause.midY - stop.midY) < 2 &&
                   abs(pause.width - stop.width) < 2 && !pause.intersects(stop),
                   "Pause or Resume and Stop have balanced, separate targets")
        try expect(!minimize.isEmpty && !close.isEmpty && !minimize.intersects(close),
                   "Minimize and Hide remain separate accessible controls")
    }

    private static func checkTranscriptReader(_ capture: Capture, metadata: VoiceCaptionMetadata,
                                              state: AppState, hosting: NSView, output: URL) async throws {
        let store = state.store
        let segmentID = "voice-seek-" + metadata.segments[0].id.uuidString
        guard let player = find("voice-playback-toggle")?.frame,
              let seek = find(segmentID)?.frame, let window = hosting.window else {
            throw CocoaError(.coderValueNotFound)
        }
        try expect(!player.isEmpty && !seek.isEmpty && !player.intersects(seek) &&
                   window.frame.contains(player) && window.frame.contains(seek),
                   "Playback and the passage time are reachable without scrolling")
        try expect(find("detail-section-recap") == nil, "A plain memo has no empty recap tab")
        try await press("voice-edit-transcript")
        try expect(find("voice-transcript-editor") != nil && find("voice-save-transcript") != nil,
                   "Transcript edit mode has a single editor and a clear save action")
        try await press("voice-save-transcript")
        try expect(capture.voiceMetadata == metadata && find(segmentID) != nil,
                   "Saving unchanged text preserves the speaker timeline")

        var sample = metadata
        sample.meeting = MeetingNotes(automaticRecap: false)
        sample.segments = [
            VoiceTranscriptSegment(startTime: 0, endTime: 1, speaker: "Speaker 1", text: "Can you send the proof today?"),
            VoiceTranscriptSegment(startTime: 1, endTime: 2, speaker: "Speaker 2", text: "Yes, I’ll send the blue version.")
        ]
        sample.transcript = sample.segments.map(\.text).joined(separator: "\n")
        try store.updateVoiceMetadata(sample, for: capture)
        await settle(300)
        let ids = ["preview", "recap", "reminder", "comments", "details"]
        let tabs = ids.compactMap { find("detail-section-" + $0)?.frame }
        try expect(tabs.count == ids.count && tabs.allSatisfy { !$0.isEmpty && window.frame.contains($0) }
                   && zip(tabs, tabs.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 0.5 },
                   "All five tabs have non-overlapping targets at minimum width")
        let first = "voice-seek-" + sample.segments[0].id.uuidString
        try await press(first)
        try await expectMenuTransition(find("voice-playback-toggle")?.label.contains("Pause") == true,
                                       "Passage time starts the archived silent recording")
        try save(hosting, name: "transcript-playing-400", output: output)
        try await press("detail-section-recap")
        await settle(220)
        try save(hosting, name: "transcript-recap-400", output: output)
        try expect(find("meeting-recap-options") != nil
                   && (find("meeting-generate-recap") != nil) == LocalAssistancePreference.isEnabled()
                   && find(first) == nil &&
                   find("voice-playback-toggle")?.frame == player,
                   "Recap respects AI consent, replaces the transcript and keeps the player fixed. Recap \(find("meeting-recap-options") != nil), passage \(find(first) != nil), player \(player) → \(String(describing: find("voice-playback-toggle")?.frame)), focus \(state.detailFocus ?? "none")")
        if find("voice-playback-toggle")?.label.contains("Pause") == true { try await press("voice-playback-toggle") }
        try await press("detail-section-preview")
        try expect(find(first) != nil && find("meeting-recap-options") == nil, "Transcript restores the conversation")
        try await press("voice-edit-transcript")
        guard let editor = window.firstResponder as? NSTextView else { throw CocoaError(.coderValueNotFound) }
        let correction = "Send the revised proof today."
        try expect(editor.string == sample.transcript, "Keyboard focus enters the transcript editor: \(editor.string.prefix(120))")
        editor.insertText(correction, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        await settle(100)
        try save(hosting, name: "transcript-editor-400", output: output)
        try await press("voice-save-transcript")
        await settle(180)
        try save(hosting, name: "transcript-edited-400", output: output)
        try expect(capture.voiceMetadata?.editedTranscript == correction && find(first) == nil &&
                   capture.voiceMetadata?.segments == sample.segments, "Edited text is separate from original timing. Edit \(capture.voiceMetadata?.editedTranscript ?? "none"), seek \(find(first) != nil)")
        try await press("voice-show-original")
        try expect(find(first) != nil && find("voice-edit-transcript") == nil,
                   "Original speaker turns and play links remain available after editing")
        try await press("voice-show-edited")
        try expect(find("voice-transcript-text") != nil && find(first) == nil, "Returning to the edit hides unrelated timestamps")
        try await press("voice-edit-transcript")
        try await press("voice-cancel-edit")
        try expect(capture.voiceMetadata?.editedTranscript == correction, "Cancel leaves the saved edit intact")

        sample.meeting?.language = .hebrew
        sample.diarizationPerformed = false
        sample.segments = [VoiceTranscriptSegment(startTime: 0, endTime: 2,
            text: "החלטנו לבחור בכריכה הכחולה ולשלוח לצוות העיצוב את הגרסה הסופית עד יום חמישי.")]
        sample.transcript = sample.segments[0].text
        try store.updateVoiceMetadata(sample, for: capture)
        await settle(240)
        try expect(find("voice-seek-" + sample.segments[0].id.uuidString) != nil &&
                   nodes().contains { $0.label.contains("החלטנו") }, "Hebrew text is readable and keeps its playback time")
        try save(hosting, name: "transcript-hebrew-400", output: output)
        sample.segments = (0..<45).map { i in
            VoiceTranscriptSegment(startTime: Double(i) * 0.04, endTime: Double(i + 1) * 0.04,
                                   text: "משפט \(i + 1)")
        }
        sample.transcript = sample.segments.map(\.text).joined(separator: "\n")
        try store.updateVoiceMetadata(sample, for: capture)
        await settle(220)
        try await press("voice-more-segments")
        try expect(find("voice-more-segments") == nil && find("voice-playback-toggle")?.frame == player,
                   "Paging the conversation retains the pinned player")
        try store.updateVoiceMetadata(metadata, for: capture)
        await settle(200)
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceUI-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try await checkHeaderOwnership(root: root)
        try await checkMiniRecorder(root: root)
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
        try await expectMenuTransition(find("new-menu-task") != nil && find("new-menu-voice") != nil && find("new-menu-auto-capture") != nil,
                   "Click opens New task, Meeting assistant and Auto Capture choices together")
        try await press("new-menu-task")
        try expect(state.route == .newTask && !state.showingVoiceRecording,
                   "The preserved New task menu action opens the existing task editor")
        state.openDaily(); await settle()
        try await press("timeline-action-add")
        try await press("new-menu-voice")
        try expect(state.showingVoiceRecording && find("voice-recording-panel") != nil,
                   "The voice choice opens its actual setup panel")
        try expect(state.voiceRecording.makeMeeting && state.voiceRecording.includeMicrophone
                   && find("voice-recording-stage") != nil && find("voice-comment-section") != nil
                   && find("voice-meeting-note") != nil && find("voice-recording-ready") != nil,
                   "The assistant opens with the robot recorder and visible comment area")
        try expect(find("voice-title") == nil && find("voice-include-microphone") == nil
                   && find("voice-model-options") == nil && find("voice-meeting-language") == nil
                   && find("voice-input-summary") == nil && find("meeting-recording-context") == nil
                   && find("voice-meeting-project-context") == nil && find("voice-options-content") == nil,
                   "Sources, language, context and model options stay hidden from the primary recorder")
        guard let start = find("voice-start"), let sheet = window.attachedSheet, let sheetContent = sheet.contentView else {
            throw NSError(domain: "VoiceUIInteractionTests", code: 102,
                userInfo: [NSLocalizedDescriptionKey: "Meeting setup must expose Start recording in the presented sheet"])
        }
        try expect(!start.frame.isEmpty && sheet.frame.insetBy(dx: -1, dy: -1).contains(start.frame)
                   && sheet.frame.height < 300 && sheet.frame.width <= 328,
                   "Start is fully visible in the compact sheet without scrolling. Start: \(start.frame). Sheet: \(sheet.frame)")
        try expect(state.voiceRecording.phase == .idle && !state.voiceRecording.hasActiveSession
                   && state.voiceRecording.recorder.recoverableDirectoryURL == nil,
                   "Showing the recorder never starts an audio session")
        try save(sheetContent, name: "meeting-ready-400", output: output)
        let compactFrame = sheet.frame
        try await press("voice-recording-options")
        try expect(find("voice-title") != nil && find("voice-include-microphone") != nil
                   && find("voice-meeting-mode") != nil && find("voice-model-options") != nil,
                   "Recording options expose title, audio, voice memo mode and model setup on demand")
        try expect(find("voice-test-inputs") != nil && find("voice-include-mac") != nil,
                   "Check the selected sources before saving a meeting")
        try expect(find("voice-meeting-project-context") != nil && find("voice-meeting-context-brief") != nil,
                   "Recording options expose local context scope and the saved agenda/terminology brief")
        await settle(250)
        try save(sheetContent, name: "meeting-options-400", output: output)
        guard let optionsStart = find("voice-start"), let firstSource = find("voice-include-mac"),
              let secondSource = find("voice-include-microphone") else { throw CocoaError(.coderValueNotFound) }
        try expect(sheet.frame.insetBy(dx: -1, dy: -1).contains(optionsStart.frame)
                   && abs(sheet.frame.width - compactFrame.width) < 1 && abs(sheet.frame.height - compactFrame.height) < 1
                   && !firstSource.frame.isEmpty && !secondSource.frame.isEmpty
                   && !firstSource.frame.intersects(secondSource.frame),
                   "Options open separately while the compact robot recorder keeps its dimensions and Start control")
        if let popover = NSApp.windows.first(where: { $0 !== window && $0 !== sheet && $0.isVisible && $0.frame.contains(firstSource.frame) }),
           let content = popover.contentView {
            try save(content, name: "meeting-options-popover", output: output)
        }
        try await press("voice-include-mac")
        try expect(!state.voiceRecording.includeSystemAudio && state.voiceRecording.includeMicrophone && !state.voiceRecording.hasActiveSession,
                   "Microphone-only setup remains passive")
        try await press("voice-include-mac")
        try await press("voice-include-microphone")
        try expect(state.voiceRecording.includeSystemAudio && !state.voiceRecording.includeMicrophone,
                   "A Mac-only meeting does not require microphone access")
        try await press("voice-include-microphone")
        if #available(macOS 26, *) {
            try expect(find("voice-meeting-language") != nil && find("voice-meeting-auto-recap") != nil,
                       "The drawer keeps language and recap settings available")
            try await press("voice-language-hebrew")
            try expect(state.voiceRecording.meetingLanguage == .hebrew && find("voice-input-summary") == nil,
                       "Hebrew is selected without adding a settings summary to the recorder")
            try await press("voice-language-english")
            try expect(state.voiceRecording.meetingLanguage == .english && find("voice-input-summary") == nil,
                       "Switching back to English restores the language before recording")
        }
        try await press("voice-meeting-mode")
        try expect(!state.voiceRecording.makeMeeting && find("voice-meeting-language") == nil &&
                   find("voice-auto-transcribe") != nil, "Memo mode only exposes relevant choices")
        try await press("voice-meeting-mode")
        try expect(state.voiceRecording.makeMeeting && !state.voiceRecording.hasActiveSession,
                   "Restoring meeting mode keeps audio idle")
        try await press("voice-options-close")
        try await expectMenuTransition(find("voice-title") == nil && find("voice-start") != nil
                                       && find("voice-test-inputs") == nil,
                                       "Closing options restores the short recorder without hiding Start")
        try expect(find("voice-comment-section") != nil && find("voice-options-content") == nil
                   && abs(sheet.frame.height - compactFrame.height) < 1,
                   "Closing options leaves only the recorder and comments at the original compact size")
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
        let detailLabels = nodes().map(\.label).filter { !$0.isEmpty }
        if !detailLabels.contains(where: { $0.contains(metadata.transcript) })
            || !detailLabels.contains(where: { $0.contains("Speaker 1") }) {
            try save(hosting, name: "voice-transcript-diagnostic-400", output: output)
            print("Voice detail labels: \(detailLabels)")
        }
        try expect(detailLabels.contains { $0.contains(metadata.transcript) }
            && detailLabels.contains { $0.contains("Speaker 1") },
                   "Saved text and anonymous speaker labels remain visible in the native detail")
        try expect(find("voice-copy-transcript") != nil && find("detail-action-show-original") != nil,
                   "Transcript copy and original access remain available without invoking the clipboard or an external app")
        try save(hosting, name: "voice-caption-detail-400", output: output)
        try await checkTranscriptReader(capture, metadata: metadata, state: state, hosting: hosting, output: output)
        var meetingMetadata = metadata
        meetingMetadata.meeting = MeetingNotes(notes: [MeetingNote(text: "Draft https://example.com/blue", seconds: 1)],
            recap: MeetingRecap(summary: "Review the blue proof", decisions: ["Use the larger format"], followUps: [
                MeetingFollowUp(title: "Send revised illustration", evidence: metadata.transcript, seconds: 0,
                                owner: "Speaker 1", duePhrase: "on Thursday")
            ], headline: "Illustration proof and print format"))
        try store.updateVoiceMetadata(meetingMetadata, for: capture)
        await settle(350)
        try expect(find("detail-section-recap") != nil && find("voice-edit-transcript") != nil &&
                   find("meeting-recap-options") == nil, "A saved recap leaves the current transcript in place")
        try await press("detail-section-recap")
        await settle(200)
        try expect(find("meeting-recap-options") != nil && find("meeting-summary") != nil
            && find("meeting-mentioned-link") != nil, "Saved meeting shows its recap and an accessible web link")
        try expect(find("meeting-add-follow-up") != nil && find("meeting-review-follow-up") != nil
                   && find("meeting-edit-summary") == nil,
                   "The recap shows one-click task creation and keeps editing tools secondary")
        try expect(find("meeting-headline") != nil && find("meeting-action-items") != nil && find("meeting-action-context") != nil,
                   "The meeting has a topic header, an action list, and context for the task")
        try save(hosting, name: "meeting-action-items-400", output: output)
        guard let create = find("meeting-add-follow-up")?.frame, let plan = find("meeting-review-follow-up")?.frame,
              let play = find("meeting-action-time")?.frame, let player = find("voice-playback-toggle")?.frame else {
            throw CocoaError(.coderValueNotFound)
        }
        try expect(create.height >= 28 && create.minY > player.maxY && !create.intersects(plan)
                   && !plan.intersects(play) && abs(plan.midY - play.midY) < 2,
                   "At 400 points, task creation clears the pinned player and planning aligns with playback. \(create) \(plan) \(play) \(player)")
        try await press("meeting-review-follow-up")
        await settle(300)
        try expect(find("meeting-follow-up-title") != nil && find("meeting-create-follow-up") != nil,
                   "The planning option opens an editable task review")
        if let sheet = hosting.window?.attachedSheet, let content = sheet.contentView {
            try save(content, name: "meeting-plan-task", output: output)
        }
        guard nodes().first(where: { $0.label == "Cancel" && $0.press() }) != nil else {
            throw NSError(domain: "VoiceUIInteractionTests", code: 112, userInfo: [NSLocalizedDescriptionKey: "Missing task planning cancel button"])
        }
        await settle(350)
        try expect(!store.captures.contains { $0.taskPlanning?.assistanceOrigin?.sourceID == capture.id },
                   "Cancelling task planning makes no task")
        if let meeting = meetingMetadata.meeting {
            let section = MeetingCaptionSection(state: state, capture: capture, store: store,
                assistant: state.voiceTranscription.meetingAssistant, meeting: meeting, seek: { _ in })
                .padding(12).frame(width: 400).fixedSize(horizontal: false, vertical: true)
                .background(Palette.background)
            let sample = NSHostingView(rootView: section)
            let preview = NSWindow(contentRect: CGRect(origin: .zero, size: sample.fittingSize),
                styleMask: [.borderless], backing: .buffered, defer: false)
            preview.isReleasedWhenClosed = false
            preview.contentView = sample
            defer { preview.contentView = nil; preview.close() }
            await settle(120)
            try expect(sample.bounds.width == 400 && sample.bounds.height > 180,
                       "The native recap lays out vertically in the minimum workspace width")
            try save(sample, name: "meeting-section-400", output: output)
            let hebrew = MeetingNotes(language: .hebrew,
                notes: [MeetingNote(text: "לבדוק את פרטי ההדפסה", seconds: 1)],
                recap: MeetingRecap(summary: "בחרנו בכריכה הכחולה ובפורמט הגדול.",
                    decisions: ["להשתמש בפורמט הגדול"],
                    followUps: [MeetingFollowUp(title: "לשלוח את האיור המעודכן לאישור",
                        evidence: "נשלח את האיור המעודכן ביום חמישי.", seconds: 1)],
                    headline: "בחירת הכריכה והכנת האיור להדפסה"))
            let localized = MeetingCaptionSection(state: state, capture: capture, store: store,
                assistant: state.voiceTranscription.meetingAssistant, meeting: hebrew, seek: { _ in })
                .padding(12).frame(width: 328).fixedSize(horizontal: false, vertical: true)
                .background(Palette.background)
            let narrow = NSHostingView(rootView: localized)
            preview.appearance = NSAppearance(named: .aqua)
            preview.contentView = narrow
            preview.setContentSize(narrow.fittingSize)
            await settle(150)
            try expect(narrow.bounds.width == 328 && narrow.bounds.height > 180,
                       "A Hebrew recap and action fit in the inset detail column")
            try save(narrow, name: "meeting-section-hebrew-328", output: output)
        }
        try await press("meeting-add-follow-up")
        let quickTask = store.captures.first { $0.taskPlanning?.assistanceOrigin?.sourceID == capture.id }
        try expect(quickTask?.title == "Send revised illustration" && quickTask?.reminderAt == nil
                   && quickTask?.taskPlanning?.deadline == nil && find("meeting-open-follow-up") != nil,
                   "A single native action creates the task without guessing dates or reopening a form")
        try save(hosting, name: "meeting-task-created-400", output: output)
        try await press("meeting-open-follow-up")
        try expect(state.selectedCapture?.id == quickTask?.id && !capture.isTask, "Open task goes to the linked task and preserves the recording")
        state.openCapture(capture.id, focus: "meeting-recap")
        await settle(350)
        var summaryOnly = meetingMetadata
        summaryOnly.meeting?.recap?.followUps = []
        try store.updateVoiceMetadata(summaryOnly, for: capture)
        await settle(300)
        try await press("meeting-task-from-summary")
        await settle(350)
        guard let sheet = hosting.window?.attachedSheet, let editor = sheet.firstResponder as? NSTextView else {
            throw NSError(domain: "VoiceUIInteractionTests", code: 112, userInfo: [NSLocalizedDescriptionKey: "The new meeting task title should receive keyboard focus"])
        }
        editor.insertText("Arrange another proof", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        await settle(200)
        if let content = sheet.contentView { try save(content, name: "meeting-summary-task", output: output) }
        try await press("meeting-create-follow-up")
        await settle(350)
        try expect(state.selectedCapture?.title == "Arrange another proof"
            && state.selectedCapture?.taskPlanning?.assistanceOrigin?.sourceID == capture.id,
            "A user-entered task links to a summary even when there were no inferred actions")
        try store.updateVoiceMetadata(meetingMetadata, for: capture)
        state.openCapture(capture.id, focus: "meeting-recap")
        await settle(350)
        try expect(find("meeting-open-follow-up") != nil && find("meeting-add-follow-up") == nil,
                   "Reopening the same action offers its linked task instead of a duplicate")
        try await press("capture-convert-to-task-" + capture.id.uuidString)
        try expect(capture.isTask && capture.voiceMetadata == meetingMetadata, "Make task preserves the voice transcript, recap and personal notes")
        await settle(250)
        try expect(find("voice-caption-detail") != nil && find("voice-playback-toggle") != nil,
                   "Task conversion retains the same usable voice preview and playback controls")
        try save(hosting, name: "voice-task-detail-400", output: output)
        try await press("voice-inline-recap")
        try expect(find("meeting-summary") != nil && find("voice-playback-toggle") != nil,
                   "A converted task has the same recap and audio")
        try await press("voice-inline-transcript")
        try expect(find("voice-copy-transcript") != nil, "The inline reader can return to transcript mode")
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
            "scope": "Compact recording with synthetic Mac input, timestamped comments, real menu/setup, fictional saved voice card/detail/task"]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"), options: .atomic)
        try expect(hoverOpened, "Hovering plus opens the same choices without clicking or requesting input permissions")
        try expect(state.voiceRecording.phase == .idle && state.voiceRecording.recorder.recoverableDirectoryURL == nil,
                   "Hover only exposes choices; it never starts audio capture")
        try await checkContextPreview(root: root, output: output)
        print("PASS: \(checks) 400-point voice menu, setup, local context, saved transcript, selection and task-preservation interactions; \(output.path)")
    }

    private static func checkContextPreview(root: URL, output: URL) async throws {
        let store = try CaptureStore(root: root.appendingPathComponent("ContextArchive"))
        try store.workspace.setScratchpad(text: "Cedar journal uses a CMYK press proof. Maya handles printing.", project: "Cedar")
        try store.workspace.setScratchpad(text: "UNRELATED_CONTEXT_SENTINEL", project: "Other")
        let view = MeetingContextPreview(store: store, project: "Cedar", query: "Cedar CMYK proof")
            .padding(12).frame(width: 360).fixedSize(horizontal: false, vertical: true).background(Palette.background)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: host.fittingSize),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Fictional local meeting context"
        window.isReleasedWhenClosed = false; window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil; window.close() }
        await settle(250)
        try await primeAccessibility()
        try await press("meeting-preview-context")
        for _ in 0..<160 where find("meeting-context-sources") == nil { await settle(50) }
        try expect(find("meeting-context-sources") != nil, "Prepare context through the actual native button without recording")
        window.setContentSize(host.fittingSize)
        await settle(100)
        let labels = nodes().map(\.label).joined(separator: "\n")
        try expect(labels.contains("CMYK press proof") && !labels.contains("UNRELATED_CONTEXT_SENTINEL"),
                   "Native context preview shows source-backed same-project text")
        try save(host, name: "meeting-context-preview-360", output: output)
        try expect(store.captures.isEmpty, "Preparing context creates no recording, generated recap or task")
    }
}
