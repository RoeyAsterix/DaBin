import SwiftUI

/// A secondary drawer for the choices that rarely change between recordings.
@MainActor
struct VoiceRecordingOptions: View {
    @ObservedObject var recording: VoiceRecordingCoordinator
    @ObservedObject var transcription: VoiceTranscriptionController
    @ObservedObject var store: CaptureStore
    @Environment(\.daBinAccent) private var accent
    @FocusState private var editingTitle: Bool
    @State private var showModelSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "pencil").foregroundStyle(accent)
                TextField("Title (optional)", text: $recording.title)
                    .textFieldStyle(.plain).focused($editingTitle).accessibilityIdentifier("voice-title")
                    .onChange(of: recording.title) { _, value in
                        if value.count > 500 { recording.title = String(value.prefix(500)) }
                    }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(Palette.bubbleField, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(editingTitle ? accent : Palette.bubbleEdge) }
            audioSources
            VStack(spacing: 8) {
                setting("Meeting notes", value: $recording.makeMeeting)
                    .accessibilityIdentifier("voice-meeting-mode")
                if recording.makeMeeting, #available(macOS 26, *) {
                    HStack {
                        Text("Spoken language")
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(MeetingLanguage.allCases, id: \.self) { language in
                                let selected = recording.meetingLanguage == language
                                Button { recording.meetingLanguage = language } label: {
                                    HStack(spacing: 3) {
                                        if selected { Image(systemName: "checkmark").font(.caption2) }
                                        Text(language.title)
                                    }
                                }
                                    .buttonStyle(DaBinActionButtonStyle(selected: selected, toolbar: true))
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                    .accessibilityIdentifier("voice-language-" + language.rawValue)
                            }
                        }.accessibilityElement(children: .contain)
                            .accessibilityLabel("Spoken language")
                            .accessibilityIdentifier("voice-meeting-language")
                    }
                    setting("Draft title, recap and action items", value: $recording.automaticallyRecap)
                        .accessibilityIdentifier("voice-meeting-auto-recap")
                    setting("Use project context on this Mac", value: $recording.useProjectContext)
                        .accessibilityIdentifier("voice-meeting-project-context")
                    TextField("Agenda, names and terminology (optional)", text: $recording.contextBrief, axis: .vertical)
                        .lineLimit(2...4).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("voice-meeting-context-brief")
                        .onChange(of: recording.contextBrief) { _, value in
                            recording.contextBrief = MeetingContextDocument.prefix(value, bytes: 2_000)
                        }
                    if recording.useProjectContext {
                        MeetingContextPreview(store: store, project: recording.projectName,
                                              query: recording.contextBrief + " " + recording.title)
                    }
                    Text("Context comes only from this project’s saved notes and items. Transcription and AI run on this Mac.")
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                setting("Transcribe after saving", value: $recording.transcribeAfterSaving)
                    .accessibilityIdentifier("voice-auto-transcribe")
            }
            .padding(10).background(accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
            DisclosureGroup("Transcription setup", isExpanded: $showModelSetup) {
                if recording.makeMeeting && recording.meetingLanguage == .hebrew {
                    Text("For the first Hebrew recording, choose Transcribe in Hebrew in the saved meeting to install the macOS speech model.")
                        .font(.caption).foregroundStyle(Palette.muted).padding(.top, 6)
                } else {
                    VoiceModelSetup(controller: transcription).padding(.top, 6)
                }
            }.accessibilityIdentifier("voice-model-options")
            Text("Saved on this Mac. Up to 1 hour or 1 GB per recording. Protected audio may be unavailable.")
                .font(.caption2).foregroundStyle(Palette.muted)
        }.font(.system(size: 12, weight: .medium, design: .rounded)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setting(_ label: String, value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).controlSize(.small).tint(accent)
    }

    private var audioSources: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                source("Mac audio", symbol: "speaker.wave.2", selected: recording.includeSystemAudio) {
                    recording.selectSources(system: !recording.includeSystemAudio, microphone: recording.includeMicrophone)
                }.disabled(!recording.includeMicrophone).accessibilityIdentifier("voice-include-mac")
                source("Microphone", symbol: "mic", selected: recording.includeMicrophone) {
                    recording.selectSources(system: recording.includeSystemAudio, microphone: !recording.includeMicrophone)
                }.disabled(!recording.includeSystemAudio).accessibilityIdentifier("voice-include-microphone")
            }
            HStack(spacing: 10) {
                Button("Test · 3 sec", systemImage: "waveform") { Task { await recording.checkAudio() } }
                    .buttonStyle(DaBinActionButtonStyle(toolbar: true))
                    .fixedSize().accessibilityLabel("Test audio for three seconds")
                    .accessibilityIdentifier("voice-test-inputs")
                Text("Speak or play audio. The test clip is discarded.")
                    .font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let result = recording.audioCheckResult {
                Text(result).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("voice-test-result")
            }
        }
    }

    private func source(_ name: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(name)
                Spacer(minLength: 1)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? accent : Palette.muted)
            }
        }.buttonStyle(DaBinActionButtonStyle(selected: selected, compact: true))
            .accessibilityLabel(name).accessibilityValue(selected ? "On" : "Off")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
