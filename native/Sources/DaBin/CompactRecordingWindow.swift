import AppKit
import Combine
import SwiftUI

/// A separate panel can remain above another app or Space after the board
/// collapses. Dismissing it never changes the audio session or its draft.
@MainActor final class CompactRecordingWindow {
    private(set) var panel: DaBinPanel?
    private var presentation: AnyCancellable?
    private var position: CGPoint?
    private var sessionID: UUID?
    private static let width: CGFloat = 318
    private static let barHeight: CGFloat = 52
    private static let composerHeight: CGFloat = 74

    func show(state: AppState, theme: ThemeSettings, screen: NSScreen, restore: @escaping () -> Void) {
        let recording = state.voiceRecording
        guard recording.showsRecorder, let id = recording.currentSessionID else { return }
        hide()
        if sessionID != id { position = nil }
        sessionID = id
        let editing = recording.commentDraft.seconds != nil
        let visible = screen.visibleFrame
        let anchor = position.flatMap { visible.contains($0) ? $0 : nil }
            ?? CGPoint(x: visible.maxX - Self.width - 18, y: visible.maxY - 18)
        let frame = Self.frame(topLeft: anchor, visible: visible, editing: editing)
        let window = DaBinPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel = window
        window.title = "DaBin Recorder"
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.sharingType = .none
        let view = CompactRecordingBar(recording: recording, theme: theme, editing: editing,
            resize: { [weak self] in self?.resize(editing: $0) },
            restore: { [weak self] in self?.hide(); restore() },
            hide: { [weak self] in self?.hide() })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        // Attaching a sheet while this panel still owns a field editor would
        // leave two editors bound to the same session.
        presentation = state.$showingVoiceRecording.filter { $0 }.sink { [weak self] _ in self?.hide() }
        if editing { window.makeKeyAndOrderFront(nil) }
        else { window.orderFrontRegardless() }
    }

    func hide() {
        presentation = nil
        guard let window = panel else { return }
        panel = nil
        position = CGPoint(x: window.frame.minX, y: window.frame.maxY)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    static func frame(topLeft: CGPoint, visible: CGRect, editing: Bool) -> CGRect {
        let height = barHeight + (editing ? composerHeight : 0)
        return CGRect(x: max(visible.minX, min(topLeft.x, visible.maxX - width)),
                      y: max(visible.minY, min(topLeft.y, visible.maxY) - height),
                      width: width, height: height)
    }

    func fitToDisplay() {
        guard let panel else { return }
        resize(editing: panel.frame.height > Self.barHeight)
    }

    private func resize(editing: Bool) {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let anchor = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let frame = Self.frame(topLeft: anchor, visible: screen.visibleFrame, editing: editing)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if editing { panel.makeKey() }
    }
}

@MainActor private struct CompactRecordingBar: View {
    @ObservedObject var recording: VoiceRecordingCoordinator
    @ObservedObject var theme: ThemeSettings
    @State var editing: Bool
    let resize: (Bool) -> Void
    let restore: () -> Void
    let hide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if recording.showsRecorder {
                    CompactRecordingTime(recorder: recording.recorder, paused: recording.isPaused)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .overlay { WindowDragHandle() }
                    control(editing ? "Hide comments" : "Add a comment", "text.bubble", "comment", selected: editing) {
                        setEditing(!editing)
                    }
                    control(recording.isPaused ? "Resume" : "Pause", recording.isPaused ? "play.fill" : "pause.fill", "pause") {
                        Task { await recording.pauseOrResume() }
                    }
                    control("Stop & save", "stop.fill", "stop") {
                        Task { await recording.stopAndSave() }
                    }.environment(\.daBinAccent, Palette.task)
                } else {
                    status.frame(maxWidth: .infinity, alignment: .leading).overlay { WindowDragHandle() }
                }
                control("Open DaBin", "arrow.up.left.and.arrow.down.right", "restore", action: restore)
                control(recording.showsRecorder ? "Hide and keep recording" : "Hide recorder", "xmark", "hide", action: hide)
            }.frame(height: 32)
            if editing && recording.showsRecorder {
                RecordingCommentComposer(recording: recording, focusOnOpen: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Palette.foreground)
        .background(theme.workspaceStyle.usesRoundedSurfaces ? Palette.bubbleBackdrop : Palette.background,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line).allowsHitTesting(false) }
        .environment(\.daBinAccent, theme.accent).environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
        .tint(theme.accent).environment(\.colorScheme, theme.darkModeEnabled ? .dark : .light)
        .accessibilityElement(children: .contain).accessibilityIdentifier("voice-mini")
        .onExitCommand { if editing { setEditing(false) } else { hide() } }
        .onChange(of: recording.showsRecorder) { _, active in if !active { setEditing(false) } }
        .task(id: recording.savedCaptureID) {
            guard recording.savedCaptureID != nil, recording.commentDraft.seconds == nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if recording.errorMessage == nil { hide() }
        }
    }

    @ViewBuilder private var status: some View {
        if recording.savedCaptureID != nil && recording.commentDraft.seconds != nil {
            Label("Unsaved comment · Open", systemImage: "exclamationmark.circle").font(.caption)
        } else if recording.errorMessage != nil || recording.phase == .failed {
            Label("Open to review", systemImage: "exclamationmark.circle").font(.callout)
        } else if recording.savedCaptureID != nil {
            Label("Recording saved", systemImage: "checkmark.circle.fill").font(.callout)
                .accessibilityIdentifier("voice-mini-saved")
        } else {
            HStack { ProgressView().controlSize(.small); Text("Saving…").font(.callout) }
        }
    }

    private func setEditing(_ value: Bool) {
        editing = value
        resize(value)
    }

    private func control(_ label: String, _ symbol: String, _ id: String, selected: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).foregroundStyle(id == "stop" ? Palette.task : Palette.foreground)
        }
        .buttonStyle(DaBinActionButtonStyle(selected: selected, iconOnly: true, compact: true))
        .accessibilityLabel(label).accessibilityIdentifier("voice-mini-" + id).help(label)
    }
}

private struct CompactRecordingTime: View {
    @ObservedObject var recorder: VoiceAudioRecorder
    let paused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill")
                .foregroundStyle(paused ? .orange : Palette.task)
            Text(VoiceCaptionMetadata.clock(recorder.elapsedTime))
                .font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
        }.padding(.leading, 4).accessibilityElement(children: .combine)
            .accessibilityLabel(paused ? "Paused" : "Recording")
            .accessibilityValue(VoiceCaptionMetadata.clock(recorder.elapsedTime))
            .accessibilityIdentifier("voice-mini-time")
    }
}
