import SwiftUI

/// Full captions use the page tabs and a pinned player. Task attachments and
/// the project inspector present the same reader with their own inline controls.
@MainActor
struct VoiceCaptionDetailView: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject private var controller: VoiceTranscriptionController
    @Environment(\.daBinAccent) private var accent
    @StateObject private var inlineSession = VoicePlaybackSession()
    private let pinnedPlayer: VoiceCaptionPlaybackController?
    private let showRecap: Bool
    @State private var inlineRecap = false
    @State private var showOriginal = false
    @State private var copied = false
    @State private var editingTranscript = false
    @State private var transcriptDraft = ""
    @State private var editError: String?
    @State private var optionsOpen = false
    @FocusState private var editingText: Bool

    init(state: AppState, capture: Capture, pinnedPlayer: VoiceCaptionPlaybackController? = nil, showRecap: Bool = false) {
        self.state = state
        self.capture = capture
        self.pinnedPlayer = pinnedPlayer
        self.showRecap = showRecap
        controller = state.voiceTranscription
    }

    private var playback: VoiceCaptionPlaybackController { pinnedPlayer ?? inlineSession.player }

    var body: some View {
        if let metadata = capture.voiceMetadata {
            VStack(alignment: .leading, spacing: 10) {
                if pinnedPlayer == nil {
                    VoiceCaptionPlaybackView(store: state.store, capture: capture, playback: playback, compact: true)
                    if metadata.meeting != nil { inlineNavigation }
                }
                if let reason = metadata.interruptionReason {
                    Label(reason, systemImage: "info.circle").font(.callout).foregroundStyle(Palette.muted)
                }
                if let meeting = metadata.meeting, pinnedPlayer == nil ? inlineRecap : showRecap {
                    MeetingCaptionSection(state: state, capture: capture, store: state.store,
                        assistant: controller.meetingAssistant, meeting: meeting, seek: playEvidence)
                } else {
                    transcript(metadata)
                    if pinnedPlayer == nil, let notes = metadata.meeting?.notes ?? metadata.memoComments, !notes.isEmpty {
                        RecordingComments(notes: notes, seek: playEvidence)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain).accessibilityIdentifier("voice-caption-detail")
            .task { await controller.refreshAvailability() }
            .onChange(of: capture.id) { _, _ in
                inlineRecap = false
                showOriginal = false
                optionsOpen = false
                endEditing()
            }
            .onChange(of: metadata.searchableText) { _, _ in copied = false }
        }
    }

    private var inlineNavigation: some View {
        HStack(spacing: 6) {
            ForEach([false, true], id: \.self) { recap in
                Button { inlineRecap = recap } label: {
                    Text(recap ? "Recap" : "Transcript").frame(maxWidth: .infinity)
                }.buttonStyle(DaBinActionButtonStyle(selected: recap == inlineRecap, compact: true))
                    .accessibilityAddTraits(recap == inlineRecap ? .isSelected : [])
                    .accessibilityIdentifier(recap ? "voice-inline-recap" : "voice-inline-transcript")
            }
        }
    }

    @ViewBuilder private func transcript(_ metadata: VoiceCaptionMetadata) -> some View {
        let source = VoiceTranscriptSource(metadata: metadata, showOriginal: showOriginal)
        let needsAttention = controller.isBusy || metadata.transcriptionError != nil || actionError != nil
        if editingTranscript {
            editor(metadata)
        } else {
            toolbar(source)
            if source.hasOriginal {
                HStack(spacing: 6) {
                    versionButton(original: false)
                    versionButton(original: true)
                }
            }
            if source.hasText {
                VoiceTranscriptReader(source: source, player: playback, seek: playEvidence)
                    .id(capture.id)
            } else if !controller.isTranscribing(capture) {
                Text(source.hasOriginal ? "The edited text is empty. Switch to Original to read the recording."
                     : metadata.transcriptState == .ready ? "No clear speech was detected. You can still play the recording or paste a transcript."
                     : "Transcribe on this Mac or paste an existing transcript.")
                    .font(.callout).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if source.hasText && !needsAttention {
                DisclosureGroup("Transcription options", isExpanded: $optionsOpen) {
                    VStack(alignment: .leading, spacing: 8) { transcriptionTools(metadata) }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }.font(.callout).accessibilityIdentifier("voice-transcription-options")
            } else {
                transcriptionTools(metadata)
            }
            ForEach(Array(metadata.warnings.enumerated()), id: \.offset) { _, warning in
                Text(warning).font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }

    private func toolbar(_ source: VoiceTranscriptSource) -> some View {
        HStack(spacing: 6) {
            Image(systemName: source.timed && source.metadata.diarizationPerformed ? "person.2" : "text.alignleft").foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(source.summary).font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Palette.muted).lineLimit(2)
            Spacer(minLength: 2)
            if !source.original && !controller.isTranscribing(capture) {
                let empty = source.text.isEmpty
                Button {
                    transcriptDraft = source.text
                    editingTranscript = true
                    editError = nil
                } label: {
                    if empty { Label("Paste text", systemImage: "doc.on.clipboard") }
                    else { Image(systemName: "pencil") }
                }.buttonStyle(DaBinActionButtonStyle(iconOnly: !empty, compact: true)).fixedSize()
                    .accessibilityLabel(empty ? "Paste transcript" : "Edit transcript")
                    .help(empty ? "Paste transcript" : "Edit transcript")
                    .accessibilityIdentifier("voice-edit-transcript")
            }
            if !source.text.isEmpty {
                Button {
                    copied = AppClipboard.writeString(source.text)
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }.buttonStyle(DaBinActionButtonStyle(compact: true)).fixedSize()
                    .accessibilityLabel(copied ? "Copied transcript" : "Copy transcript")
                    .help("Copy the displayed transcript").accessibilityIdentifier("voice-copy-transcript")
            }
        }
    }

    private func versionButton(original: Bool) -> some View {
        Button(original ? "Original" : "Edited") {
            showOriginal = original
            copied = false
        }.buttonStyle(DaBinActionButtonStyle(selected: original == showOriginal, toolbar: true))
            .accessibilityAddTraits(original == showOriginal ? .isSelected : [])
            .accessibilityIdentifier(original ? "voice-show-original" : "voice-show-edited")
    }

    private func editor(_ metadata: VoiceCaptionMetadata) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Edit transcript", systemImage: "square.and.pencil")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            TextEditor(text: $transcriptDraft).font(.system(size: 14)).lineSpacing(3)
                .scrollContentBackground(.hidden).padding(8).frame(height: 160)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.55)).allowsHitTesting(false) }
                .focused($editingText)
                .task {
                    // Wait for AppKit to mount the editor before moving focus
                    // away from the caption title. A dismissed editor must not
                    // steal keyboard input when the user switches tabs.
                    await Task.yield()
                    if !Task.isCancelled { editingText = true }
                }
                .accessibilityLabel("Meeting transcript").accessibilityIdentifier("voice-transcript-editor")
            if !metadata.segments.isEmpty {
                Text("Speaker labels and timestamps stay with the original.")
                    .font(.caption).foregroundStyle(Palette.muted)
            }
            if transcriptDraft.count > ContentTextExtractor.maximumCharacters {
                Text("Shorten the transcript to save it.").font(.caption).foregroundStyle(Palette.task)
            }
            if let editError { Text(editError).font(.caption).foregroundStyle(Palette.task) }
            HStack {
                Button("Cancel", action: endEditing).accessibilityIdentifier("voice-cancel-edit")
                Spacer()
                Button("Save transcript") {
                    do {
                        if transcriptDraft != metadata.searchableText {
                            try controller.saveEditedTranscript(transcriptDraft, for: capture)
                        }
                        endEditing()
                    } catch { editError = error.localizedDescription }
                }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(transcriptDraft.count > ContentTextExtractor.maximumCharacters)
                    .accessibilityIdentifier("voice-save-transcript")
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        }
    }

    private func endEditing() {
        editingText = false
        editingTranscript = false
        transcriptDraft = ""
        editError = nil
        copied = false
    }

    @ViewBuilder private func transcriptionTools(_ metadata: VoiceCaptionMetadata) -> some View {
        if metadata.meeting == nil && !capture.isTask {
            Button("Use as meeting", systemImage: "person.2") {
                do { try controller.meetingAssistant.promote(capture) }
                catch { editError = error.localizedDescription }
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        }
        if controller.isTranscribing(capture) || controller.activity == .installing {
            VoiceModelProgress(controller: controller)
        } else if !controller.isBusy {
            if metadata.meeting?.language == .hebrew {
                Button("Transcribe in Hebrew", systemImage: "text.bubble") {
                    controller.transcribe(capture, installHebrewModel: true)
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("voice-transcribe-hebrew")
            } else if controller.availability?.speechModelsReady == true {
                Button(metadata.transcript.isEmpty ? "Transcribe in English" : "Transcribe again", systemImage: "text.bubble") {
                    controller.transcribe(capture)
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("voice-transcribe")
            } else {
                VoiceModelSetup(controller: controller)
            }
        } else {
            Text("Another local speech job is running. This recording is safely saved.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted)
        }
        if let editError {
            Text(editError).font(.caption).foregroundStyle(Palette.muted)
        }
        if let message = metadata.transcriptionError {
            Text(message).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
        }
        if let message = actionError, message != metadata.transcriptionError {
            Text(message).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
                .accessibilityIdentifier("voice-transcription-action-error")
        }
    }

    private func playEvidence(_ seconds: Double) {
        playback.play(from: seconds) { state.store.managedURL(for: capture) }
    }

    private var actionError: String? {
        if controller.hasUnavailableOriginal(for: capture) {
            return "This recording is no longer available. Restore the original audio file to transcribe it."
        }
        return controller.availability?.speechModelsReady == true ? controller.errorMessage : nil
    }

}
