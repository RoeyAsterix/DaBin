import SwiftUI

/// The coordinator owns the recording. This panel can be hidden at any time.
@MainActor
struct VoiceRecordingPanel: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var state: AppState
    @ObservedObject private var recording: VoiceRecordingCoordinator
    @ObservedObject private var transcription: VoiceTranscriptionController
    let minimize: () -> Void
    @State private var optionsOpen = false
    @State private var openAfterSaving = false

    init(state: AppState, minimize: @escaping () -> Void) {
        self.minimize = minimize
        self.state = state
        recording = state.voiceRecording
        transcription = state.voiceTranscription
    }

    private var savedCapture: Capture? {
        recording.savedCaptureID.flatMap { state.store.currentCapture(id: $0) }
    }

    private var showsSetup: Bool { !recording.hasActiveSession && savedCapture == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let capture = savedCapture {
                saved(capture)
            } else if recording.checkingAudio {
                ProgressView("Checking audio…").frame(maxWidth: .infinity)
                Button("Cancel test") { Task { await recording.cancelAudioCheck() } }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
            } else if recording.hasActiveSession {
                active
            } else {
                MeetingRecorderStage(recording: recording, summary: inputSummary)
                ready
                comments
            }
            if let error = recording.errorMessage {
                Text(error).font(.caption).foregroundStyle(Palette.task).textSelection(.enabled)
                    .accessibilityIdentifier("voice-recording-error")
                if let issue = recording.accessIssue {
                    HStack {
                        Button("Open Settings") {
                            let pane = issue == .microphone ? "Privacy_Microphone" : "Privacy_ScreenCapture"
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                                NSWorkspace.shared.open(url)
                            }
                        }.accessibilityIdentifier("voice-open-permissions")
                        Button(issue == .microphone ? "Use Mac audio only" : "Use microphone only") {
                            recording.selectSources(system: issue == .microphone, microphone: issue == .system)
                        }.accessibilityIdentifier("voice-choose-other-source")
                    }.buttonStyle(DaBinActionButtonStyle(compact: true))
                } else if (recording.recorder.result != nil || recording.recorder.recoverableDirectoryURL != nil)
                    && recording.savedCaptureID == nil {
                    Button("Retry saving") { Task { await recording.retrySaving() } }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                        .accessibilityIdentifier("voice-retry-saving")
                }
            }
        }
        .padding(12).frame(width: 320)
        .foregroundStyle(Palette.foreground)
        .tint(accent)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(workspaceStyle.usesRoundedSurfaces ? Palette.bubbleBackdrop : Palette.background)
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(accent.opacity(0.25))
                }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("voice-recording-panel")
        .task {
            if transcription.availability == nil { await transcription.refreshAvailability() }
        }
        .onChange(of: recording.savedCaptureID) { _, id in
            optionsOpen = false
            guard openAfterSaving, recording.commentDraft.seconds == nil, let id, state.showingVoiceRecording else { return }
            openAfterSaving = false
            openSavedCaption(id)
        }
        .onDisappear {
            optionsOpen = false
            if recording.checkingAudio { Task { await recording.cancelAudioCheck() } }
        }
        .onChange(of: recording.hasActiveSession) { _, active in if active { optionsOpen = false } }
        .onExitCommand {
            if optionsOpen { toggleOptions() }
            else { state.showingVoiceRecording = false }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(recording.makeMeeting ? "Meeting assistant" : "Voice memo")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Label(recording.projectName ?? "Unfiled", systemImage: "folder")
                    .font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            if showsSetup || recording.showsRecorder {
                Button(action: toggleOptions) {
                    Image(systemName: "gearshape")
                }.buttonStyle(DaBinActionButtonStyle(selected: optionsOpen, iconOnly: true, compact: true))
                    .accessibilityLabel("Recording options")
                    .accessibilityValue(optionsOpen ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("voice-recording-options").help(optionsOpen ? "Done" : "Recording options")
                    .daBinPopover(isPresented: $optionsOpen, arrowEdge: .bottom) { hiddenOptions }
            }
            if recording.showsRecorder {
                Button(action: minimize) { Image(systemName: "minus") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .keyboardShortcut("m", modifiers: .command)
                    .accessibilityLabel("Minimize DaBin and keep recording")
                    .accessibilityIdentifier("voice-minimize")
                    .help("Minimize DaBin to the floating recorder (⌘M)")
            }
            Button { state.showingVoiceRecording = false } label: { Image(systemName: "xmark") }
                .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                .accessibilityLabel("Hide recording controls").accessibilityIdentifier("voice-panel-close")
                .help(recording.showsRecorder ? "Hide controls and keep recording" : "Close")
        }
    }

    private var ready: some View {
        VStack(spacing: 0) {
            Button {
                optionsOpen = false
                openAfterSaving = false
                Task { await recording.start() }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(Color(red: 0.95, green: 0.27, blue: 0.35))
                        .frame(width: 11, height: 11)
                        .overlay { Circle().strokeBorder(.white.opacity(0.65)) }
                    Text("Start recording")
                }.frame(maxWidth: .infinity, minHeight: 32)
            }.buttonStyle(StartRecordingStyle())
                .accessibilityIdentifier("voice-start")
                .help("Let everyone know before recording")
                .disabled(transcription.activity == .installing)
        }.frame(maxWidth: .infinity)
    }

    private var inputSummary: String {
        let sources = recording.inputSummary
        return recording.makeMeeting ? sources + " · " + recording.meetingLanguage.title : sources
    }

    @ViewBuilder private var active: some View {
        if recording.showsRecorder {
            MeetingRecorderStage(recording: recording, summary: inputSummary)
            HStack(spacing: 8) {
                Button {
                    Task { await recording.pauseOrResume() }
                } label: {
                    Label(recording.isPaused ? "Resume" : "Pause", systemImage: recording.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity, minHeight: 24)
                }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("voice-pause-resume")
                Button {
                    openAfterSaving = recording.makeMeeting
                    Task { await recording.stopAndSave() }
                } label: {
                    Label("Stop & save", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity, minHeight: 24)
                }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .environment(\.daBinAccent, Palette.task)
                    .accessibilityIdentifier("voice-stop-save")
            }
            comments
        } else {
            ProgressView(recording.statusText).controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 106)
        }
    }

    private var comments: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "text.bubble").foregroundStyle(accent)
                Text("Comments")
                if !recording.meetingNotes.isEmpty {
                    Text(String(recording.meetingNotes.count)).foregroundStyle(Palette.muted).monospacedDigit()
                }
            }.font(.system(size: 11, weight: .medium, design: .rounded))
            RecordingCommentComposer(recording: recording, focusOnOpen: false, compact: true)
                .disabled(!recording.showsRecorder)
                .accessibilityElement(children: .contain)
                .accessibilityHint(recording.showsRecorder ? "Comments are saved with their recording time" : "Start recording to add a comment")
        }.accessibilityElement(children: .contain).accessibilityIdentifier("voice-comment-section")
    }

    private var hiddenOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(recording.showsRecorder ? "Project context" : "Recording options")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Spacer(minLength: 8)
                Button { optionsOpen = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .accessibilityLabel("Close recording options").accessibilityIdentifier("voice-options-close")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if recording.showsRecorder {
                        MeetingRecordingContext(store: state.store, recording: recording, draft: recording.commentDraft)
                    } else {
                        VoiceRecordingOptions(recording: recording, transcription: transcription, store: state.store)
                        if !recording.recoverableSessions.isEmpty { recovery }
                    }
                }.padding(.horizontal, 2).padding(.vertical, 2)
            }.frame(height: recording.showsRecorder ? 230 : 350).scrollBounceBehavior(.basedOnSize)
        }.padding(12).frame(width: 312)
            .foregroundStyle(Palette.foreground)
            .background(Palette.surface)
            .accessibilityElement(children: .contain).accessibilityIdentifier("voice-options-content")
    }

    private func saved(_ capture: Capture) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(capture.title, systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(accent)
            if recording.commentDraft.seconds != nil {
                let note = recording.commentDraft.text
                Text("This note wasn’t saved. Copy it before closing.").font(.caption).foregroundStyle(Palette.muted)
                Text(note).font(.caption).lineLimit(3).textSelection(.enabled)
                Button("Copy note") { _ = AppClipboard.writeString(note) }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
            }
            if capture.voiceMetadata?.meeting == nil { VoiceCaptionPlaybackView(store: state.store, capture: capture) }
            if transcription.isTranscribing(capture) { VoiceModelProgress(controller: transcription) }
            BuddyActionFlow(spacing: 7) {
                Button(capture.voiceMetadata?.meeting == nil ? "Open caption" : "Open meeting") { openSavedCaption(capture.id) }
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .accessibilityIdentifier("voice-open-caption")
                if capture.voiceMetadata?.meeting == nil && !capture.isTask && capture.parentTaskID == nil {
                    Button("Make a task", systemImage: "checklist") {
                        state.showingVoiceRecording = false
                        state.convertToTask(capture, openDetails: true)
                    }.accessibilityIdentifier("voice-make-task")
                }
                Button("New recording", systemImage: "plus") {
                    recording.prepare(project: state.usesSearchProjectContext ? state.searchProject : state.libraryProject)
                }.accessibilityIdentifier("voice-new-recording")
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        }
    }

    private func openSavedCaption(_ id: UUID) {
        state.showingVoiceRecording = false
        state.openCapture(id)
    }

    private func toggleOptions() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { optionsOpen.toggle() }
    }

    private var recovery: some View {
        DisclosureGroup("Recover a recording") {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recording.recoverableSessions) { item in
                        Button {
                            openAfterSaving = false
                            Task { await recording.recover(item) }
                        } label: {
                            Label(item.title.isEmpty ? item.createdAt.formatted(date: .abbreviated, time: .shortened) : item.title,
                                  systemImage: "arrow.counterclockwise")
                        }.buttonStyle(DaBinActionButtonStyle(compact: true))
                            .accessibilityIdentifier("voice-recover-" + item.id.uuidString)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 100)
        }.font(.caption)
    }
}

private struct StartRecordingStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(Palette.bubbleTabLabel)
            .background(Palette.bubbleTab, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

@MainActor
struct VoiceModelSetup: View {
    @ObservedObject var controller: VoiceTranscriptionController

    private var supportsSpeakers: Bool {
        if let supported = controller.availability?.supportsSpeakers { return supported }
        if #available(macOS 15, *) { return true }
        return false
    }

    private var initialDownloadSummary: String {
        if supportsSpeakers && controller.availability?.speakerModelsReady != true {
            return "Optional download: about 486 MB for English transcription and speaker labels."
        }
        return "Optional download: about 464 MB for English transcription."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("English transcription · on this Mac", systemImage: "text.bubble")
                .font(.system(size: 13, weight: .medium))
            if controller.isBusy {
                VoiceModelProgress(controller: controller)
            } else if controller.availability?.speechModelsReady == true {
                Text(controller.availability?.supportsSpeakers == true && controller.availability?.speakerModelsReady == true
                     ? "Ready offline, with anonymous speaker labels. Labels can be inaccurate when voices overlap."
                     : supportsSpeakers
                         ? "English transcription is ready offline. Speaker labels are optional."
                         : "English transcription is ready offline. Speaker separation requires macOS 15 or later.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                if controller.availability?.supportsSpeakers == true && controller.availability?.speakerModelsReady == false {
                    downloadDisclosure("Optional download: about 22 MB for speaker labels. Your English model is kept.")
                    Button("Download speaker models", systemImage: "arrow.down.circle") { controller.installModels() }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                        .accessibilityIdentifier("voice-download-speaker-models")
                }
            } else {
                downloadDisclosure(initialDownloadSummary)
                Button("Download English speech models", systemImage: "arrow.down.circle") { controller.installModels() }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .disabled(controller.availability?.helperAvailable != true)
                    .accessibilityIdentifier("voice-download-models")
                if controller.availability?.helperAvailable == false {
                    Text(controller.availability?.message ?? "The speech helper is unavailable in this build.")
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }
            if let error = controller.errorMessage {
                Text(error).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
            }
            Button("Speech models & licenses") {
                let notices = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/VoiceLicenses/THIRD_PARTY_NOTICES.md")
                NSWorkspace.shared.activateFileViewerSelecting([notices])
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("voice-model-licenses")
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func downloadDisclosure(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary)
            Text("Your audio stays on this Mac. You can record without this download. After setup, DaBin transcribes offline and never uses a cloud transcription service.")
            Text("Hugging Face hosts the model files. If you download them, it sees your IP address and which model files you request. It does not receive your recordings, transcripts or speaker labels.")
        }
        .font(.system(size: 12)).foregroundStyle(Palette.muted)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("voice-model-download-disclosure")
    }
}

@MainActor
struct VoiceModelProgress: View {
    @ObservedObject var controller: VoiceTranscriptionController
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction = controller.progress?.fraction {
                ProgressView(value: min(1, max(0, fraction)))
            } else { ProgressView().controlSize(.small) }
            HStack(alignment: .top) {
                Text(controller.progress?.message ?? "Working locally…").font(.system(size: 12)).foregroundStyle(Palette.muted)
                Spacer(minLength: 6)
                Button("Cancel") { controller.cancel() }.buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("voice-cancel-transcription")
            }
        }
    }
}
