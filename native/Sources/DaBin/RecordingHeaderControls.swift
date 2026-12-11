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
    @State private var openedByHover = false
    @Environment(\.bubbleHeaderMenuSession) private var headerSession
    @FocusState private var triggerFocused: Bool

    var body: some View {
        Button(action: toggleMenu) {
            Image(systemName: "plus").font(.system(size: 16, weight: .semibold)).frame(width: 28, height: 32)
                .background {
                    if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .orb).frame(width: 25, height: 25) }
                    else { RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.13)) }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().focused($triggerFocused)
            .accessibilityLabel("New task or recording").accessibilityIdentifier("timeline-action-add")
            .accessibilityHint("Opens New task, Meeting assistant and Auto Capture")
            .disabled(state.isNavigationBlocked)
            .onHover { inside in
                hoverTask?.cancel()
                guard inside, !presented, !state.isNavigationBlocked else { return }
                hoverTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    // Passing over + must never replace another menu's text editor.
                    guard !Task.isCancelled, !state.isNavigationBlocked, !presented,
                          headerSession?.hasOpenMenu != true else { return }
                    openedByHover = true
                    presented = true
                }
            }
            .daBinPopover(isPresented: $presented, arrowEdge: .bottom, floatingChoices: true, handlesMenuKeys: true) {
                if workspaceStyle.usesRoundedSurfaces {
                    // A hover preview leaves the current keyboard editor alone.
                    // Clicking the opener gives the command list keyboard focus.
                    let keyboardActive = !openedByHover
                    BubbleMenuPanel(title: "Create", dismiss: closeMenu, isPresented: { presented && keyboardActive }) {
                        actions
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("new-capture-menu")
                } else {
                    VStack(alignment: .leading, spacing: 4) { actions }
                        .padding(8).frame(width: 260, alignment: .leading)
                        .onExitCommand(perform: closeMenu)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("new-capture-menu")
                }
            }
            .onDisappear { hoverTask?.cancel(); hoverTask = nil; presented = false }
    }

    private func toggleMenu() {
        hoverTask?.cancel()
        if presented && openedByHover {
            // A deliberate click after the dwell confirms the open menu.
            openedByHover = false
        } else if presented {
            closeMenu()
        } else {
            openedByHover = false
            presented = true
        }
    }

    private func closeMenu() {
        presented = false
        openedByHover = false
        triggerFocused = true
    }

    @ViewBuilder private var actions: some View {
        menuItem("New task", subtitle: "An idea, plan or next step", symbol: "checklist", id: "new-menu-task") {
            state.openNewTask()
        }
        if workspaceStyle == .classic { Divider().padding(.vertical, 3) }
        menuItem("Meeting assistant", subtitle: "Record a meeting or voice memo", symbol: "ear", id: "new-menu-voice") {
            state.showVoiceRecording()
        }
        menuItem("Auto Capture", subtitle: "Clipboard and screenshot folder", symbol: "eye", id: "new-menu-auto-capture") {
            state.toggleAutoCaptureFromHeader()
        }
    }

    @ViewBuilder private func menuItem(_ title: String, subtitle: String, symbol: String, id: String,
                                       action: @escaping () -> Void) -> some View {
        let activate: () -> Void = {
            closeMenu()
            // Dismiss the current menu before presenting a recording sheet.
            Task { @MainActor in await Task.yield(); action() }
        }
        if workspaceStyle.usesRoundedSurfaces {
            DaBinMenuAction(title, systemImage: symbol, action: activate)
                .accessibilityHint(subtitle)
                .accessibilityIdentifier(id)
        } else {
            Button(action: activate) {
                HStack(spacing: 11) {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .foregroundStyle(accent)
                        .background { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.10)) }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 13, weight: .medium))
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 0)
                }.padding(8).contentShape(Rectangle())
            }.buttonStyle(DaBinMenuRowButtonStyle()).accessibilityIdentifier(id)
        }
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

/// Audio takes the fixed recording slot while its session is open. Closing
/// the session restores the current clipboard and screenshot capture controls.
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
                          status: voice.statusText, help: "Audio recording controls · \(voice.statusText)", id: "timeline-voice-recording") {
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
                      help: "\(label) · \(status)", id: "timeline-auto-capture", action: action)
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
