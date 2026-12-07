import SwiftUI

/// The panel is only a control surface. The coordinator owns audio and saving,
/// so closing it never throws away a meeting or silently stops its recording.
@MainActor
struct VoiceRecordingPanel: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject private var recording: VoiceRecordingCoordinator
    @ObservedObject private var transcription: VoiceTranscriptionController
    @Environment(\.daBinAccent) private var accent

    init(state: AppState) {
        self.state = state
        recording = state.voiceRecording
        transcription = state.voiceTranscription
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 22)).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Voice caption").font(.system(size: 19, weight: .semibold))
                    Text(recording.projectName ?? "Unfiled").font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { state.showingVoiceRecording = false } label: {
                    Image(systemName: "xmark").frame(width: 28, height: 28)
                }.buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true)).accessibilityLabel("Hide recording controls")
                    .accessibilityIdentifier("voice-panel-close")
            }.padding(workspaceStyle.usesRoundedSurfaces ? 14 : 20)
            if workspaceStyle == .classic { Divider() }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let id = recording.savedCaptureID, let capture = state.store.captures.first(where: { $0.id == id }) {
                        saved(capture)
                    } else if recording.hasActiveSession {
                        active
                    } else {
                        setup
                    }
                    if let error = recording.errorMessage {
                        Text(error).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
                            .accessibilityIdentifier("voice-recording-error")
                        if (recording.recorder.result != nil || recording.recorder.recoverableDirectoryURL != nil)
                            && recording.savedCaptureID == nil {
                            Button("Retry saving") { Task { await recording.retrySaving() } }
                                .buttonStyle(DaBinActionButtonStyle(compact: true))
                                .accessibilityIdentifier("voice-retry-saving")
                        }
                    }
                    if !recording.hasActiveSession && !recording.recoverableSessions.isEmpty {
                        recovery
                    }
                }.padding(workspaceStyle.usesRoundedSurfaces ? 14 : 20)
            }
        }.frame(width: 380).frame(maxHeight: 620)
            .foregroundStyle(Palette.foreground).background(workspaceStyle.usesRoundedSurfaces ? Palette.bubbleBackdrop : Palette.background)
            .accessibilityElement(children: .contain).accessibilityIdentifier("voice-recording-panel")
            .task { await transcription.refreshAvailability() }
            .onExitCommand { state.showingVoiceRecording = false }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Meeting or recording name (optional)", text: $recording.title)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("voice-title")
                .onChange(of: recording.title) { _, value in
                    if value.count > 500 { recording.title = String(value.prefix(500)) }
                }
            Label("Sound played by your Mac", systemImage: "speaker.wave.2")
                .font(.system(size: 13, weight: .medium))
            Toggle("Include my microphone", isOn: $recording.includeMicrophone)
                .accessibilityIdentifier("voice-include-microphone")
            Text("Use headphones for meetings to reduce echo. Let everyone know before recording.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Text("Saved on this Mac. Up to 1 hour or 1 GB of recorded audio per session. Protected audio may be unavailable. macOS asks for audio and microphone access when you start.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            if transcription.availability?.speechModelsReady == true {
                Toggle("Transcribe after saving", isOn: $recording.transcribeAfterSaving)
                    .font(.system(size: 12)).accessibilityIdentifier("voice-auto-transcribe")
            }
            Button { Task { await recording.start() } } label: {
                Label("Start recording", systemImage: "record.circle")
                    .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity)
            }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                .environment(\.daBinAccent, Color.red)
                .accessibilityIdentifier("voice-start")
                .disabled(transcription.activity == .installing)
            Divider()
            VoiceModelSetup(controller: transcription)
        }
    }

    private var active: some View {
        VStack(spacing: 16) {
            VoiceRecordingClock(recorder: recording.recorder, paused: recording.isPaused)
            Text(recording.statusText).font(.system(size: 13)).multilineTextAlignment(.center)
            if !recording.title.isEmpty {
                Text(recording.title).font(.system(size: 14, weight: .medium)).lineLimit(3)
            }
            if recording.phase == .recording || recording.phase == .paused {
                HStack(spacing: 10) {
                    Button(recording.isPaused ? "Resume" : "Pause", systemImage: recording.isPaused ? "play.fill" : "pause.fill") {
                        Task { await recording.pauseOrResume() }
                    }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("voice-pause-resume")
                    Button("Stop & save", systemImage: "stop.fill") {
                        Task { await recording.stopAndSave() }
                    }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        .environment(\.daBinAccent, Color.red)
                        .accessibilityIdentifier("voice-stop-save")
                }
                Text("You can hide these controls and keep working. The red ear and the robot’s recorder show that audio is recording.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
            } else {
                ProgressView().controlSize(.small)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 12)
    }

    private func saved(_ capture: Capture) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Saved to DaBin", systemImage: "checkmark.circle.fill").foregroundStyle(accent)
            Text(capture.title).font(.system(size: 16, weight: .semibold))
            VoiceCaptionPlaybackView(store: state.store, capture: capture)
            if transcription.isTranscribing(capture) {
                VoiceModelProgress(controller: transcription)
            }
            HStack {
                Button("Open caption") {
                    state.showingVoiceRecording = false
                    state.openCapture(capture.id)
                }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("voice-open-caption")
                if !capture.isTask && capture.parentTaskID == nil {
                    Button("Make a task", systemImage: "checklist") {
                        state.showingVoiceRecording = false
                        state.convertToTask(capture, openDetails: true)
                    }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("voice-make-task")
                }
            }
            Button("New recording", systemImage: "plus") {
                recording.prepare(project: state.libraryProject)
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("voice-new-recording")
        }
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Recover a recording").font(.system(size: 13, weight: .semibold))
            Text("Audio kept after an interruption. Recovery does not turn on recording.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted)
            ForEach(recording.recoverableSessions) { item in
                Button {
                    Task { await recording.recover(item) }
                } label: {
                    Label(item.title.isEmpty ? item.createdAt.formatted(date: .abbreviated, time: .shortened) : item.title,
                          systemImage: "arrow.counterclockwise")
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("voice-recover-" + item.id.uuidString)
            }
        }
    }
}

/// Only this small readout observes the one-second elapsed clock.
@MainActor
private struct VoiceRecordingClock: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var recorder: VoiceAudioRecorder
    let paused: Bool
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: paused ? "pause.circle" : "ear.fill")
                .font(.system(size: 30)).foregroundStyle(paused ? Color.orange : .red)
            Text(VoiceCaptionMetadata.clock(recorder.elapsedTime))
                .font(.system(size: 32, weight: .medium, design: .monospaced)).monospacedDigit()
                .accessibilityLabel("Recording time").accessibilityIdentifier("voice-recording-duration")
        }
        .padding(workspaceStyle.usesRoundedSurfaces ? DaBinBubbleShape.contentInsets(for: .card) : EdgeInsets())
        .background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: paused ? .orange : .red, role: .card) }
        }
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
