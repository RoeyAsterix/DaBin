import SwiftUI

/// Click and hover reveal the same menu. Hover only opens choices; it never
/// requests recording permissions or starts capturing anything.
@MainActor
struct NewCaptureMenuButton: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @Environment(\.daBinAccent) private var accent
    @State private var presented = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        Button { hoverTask?.cancel(); presented.toggle() } label: {
            Image(systemName: "plus").font(.system(size: 16, weight: .semibold)).frame(width: 28, height: 32)
                .background {
                    if workspaceStyle == .bubble { DaBinBubbleSurface(tint: accent, role: .orb).frame(width: 25, height: 25) }
                    else { RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.13)) }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize()
            .accessibilityLabel("New task or recording").accessibilityIdentifier("timeline-action-add")
            .accessibilityHint("Opens New task, Voice recording and Auto Capture")
            .disabled(state.isNavigationBlocked)
            .onHover { inside in
                hoverTask?.cancel()
                guard inside, !presented, !state.isNavigationBlocked else { return }
                hoverTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    guard !Task.isCancelled, !state.isNavigationBlocked else { return }
                    presented = true
                }
            }
            .daBinPopover(isPresented: $presented, arrowEdge: .bottom, floatingChoices: true) {
                VStack(alignment: .leading, spacing: 4) {
                    menuItem("New task", subtitle: "An idea, plan or next step", symbol: "checklist", id: "new-menu-task") {
                        state.openNewTask()
                    }
                    if workspaceStyle == .classic { Divider().padding(.vertical, 3) }
                    menuItem("Voice recording", subtitle: "Mac audio and microphone", symbol: "ear", id: "new-menu-voice") {
                        state.showVoiceRecording()
                    }
                    menuItem("Auto Capture", subtitle: "Clipboard and screenshot folder", symbol: "eye", id: "new-menu-auto-capture") {
                        state.toggleAutoCaptureFromHeader()
                    }
                }.padding(8).frame(width: 260, alignment: .leading)
                    .onExitCommand { presented = false }
                    // Give the popover its own accessibility group without
                    // merging or replacing the three independent actions.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("new-capture-menu")
            }
            .onDisappear { hoverTask?.cancel(); hoverTask = nil; presented = false }
    }

    private func menuItem(_ title: String, subtitle: String, symbol: String, id: String,
                          action: @escaping () -> Void) -> some View {
        Button {
            presented = false
            // Dismiss the popover before presenting a recording sheet.
            Task { @MainActor in await Task.yield(); action() }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .foregroundStyle(accent)
                    .background {
                        if workspaceStyle == .bubble { DaBinBubbleSurface(tint: accent, role: .orb).padding(2) }
                        else { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.10)) }
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
                if workspaceStyle == .classic { Spacer(minLength: 0) }
            }.padding(8).contentShape(Rectangle())
        }.buttonStyle(DaBinMenuRowButtonStyle()).accessibilityIdentifier(id)
    }
}

/// Only live session status crosses from the recorder into the toolbar.
@MainActor
protocol HeaderVoiceSession: ObservableObject {
    var hasActiveSession: Bool { get }
    var isRecording: Bool { get }
    var isPaused: Bool { get }
    var statusText: String { get }
}

extension VoiceRecordingCoordinator: HeaderVoiceSession {}

/// Audio takes the fixed header recording slot while it is active. The eye
/// returns afterward and retains the user's existing Auto Capture state.
@MainActor
struct RecordingHeaderButton<Voice: HeaderVoiceSession>: View {
    @ObservedObject var state: AppState
    @ObservedObject var voice: Voice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: AppState, voice: Voice) {
        self.state = state
        self.voice = voice
    }

    init(state: AppState) where Voice == VoiceRecordingCoordinator {
        self.init(state: state, voice: state.voiceRecording)
    }

    var body: some View {
        if voice.hasActiveSession {
            let presentation = AutoRecordPresentation(
                runtimeIsRunning: voice.isRecording, isEnabled: true, isPaused: voice.isPaused,
                isVisible: state.isBoardVisible, reduceMotion: reduceMotion)
            RecordControl(mode: .audio, presentation: presentation, label: "Audio recording controls",
                          status: voice.statusText, help: voice.statusText, id: "timeline-voice-recording") {
                state.showActiveVoiceRecording()
            }
        } else {
            AutoCaptureHeaderButton(service: state.autoCapture, isVisible: state.isBoardVisible) {
                state.toggleAutoCaptureFromHeader()
            }
        }
    }
}

@MainActor
private struct AutoCaptureHeaderButton: View {
    @ObservedObject private var service: AutoCaptureService
    @ObservedObject private var settings: AutoCaptureSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isVisible: Bool
    let action: () -> Void

    init(service: AutoCaptureService, isVisible: Bool, action: @escaping () -> Void) {
        self.service = service
        self.settings = service.settings
        self.isVisible = isVisible
        self.action = action
    }

    var body: some View {
        let presentation = AutoRecordPresentation(runtimeIsRunning: service.isRunning,
            isEnabled: settings.isEnabled, isPaused: settings.isPaused,
            isVisible: isVisible, reduceMotion: reduceMotion)
        let label = !settings.isEnabled ? "Set up Auto Capture" : settings.isPaused ? "Resume Auto Capture" : "Pause Auto Capture"
        let status = service.overallStatusText
        RecordControl(mode: .autoCapture, presentation: presentation, label: label,
                      status: presentation.isRecording ? "Recording · \(status)" : status,
                      help: status, id: "timeline-auto-capture", action: action)
    }
}

/// Both recording modes share a stationary symbol, hit target and keyboard focus treatment.
@MainActor
private struct RecordControl: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.timelineTooltipController) private var tooltipController
    @State private var hovered = false
    @FocusState private var focused: Bool
    let mode: RecordingIndicatorMode
    let presentation: AutoRecordPresentation
    let label: String
    let status: String
    let help: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button {
            tooltipController?.activate(id: id + "-tooltip")
            action()
        } label: {
            AutoRecordIndicator(mode: mode, presentation: presentation)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
                .frame(width: TimelineIconRowMetrics.controlWidth, height: TimelineIconRowMetrics.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(BuddyIconButtonStyle(accent: accent, isActive: false, hovered: hovered, focused: focused))
        .focused($focused)
        .onHover { hovered = $0 }
        .buddyHelp(help, id: id + "-tooltip", isFocused: focused)
        .accessibilityLabel(label)
        .accessibilityValue(status)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(presentation.isRecording ? .isSelected : [])
    }
}
