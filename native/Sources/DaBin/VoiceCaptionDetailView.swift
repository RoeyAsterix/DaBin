import SwiftUI

/// A voice caption participates in the same reading flow as its comments and
/// task planning. Long transcripts page into the outer scroll, not a nested one.
@MainActor
struct VoiceCaptionDetailView: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject private var controller: VoiceTranscriptionController
    @Environment(\.daBinAccent) private var accent
    @State private var visibleSegments = 40
    @State private var showAllText = false
    @State private var copied = false

    init(state: AppState, capture: Capture) {
        self.state = state; self.capture = capture
        controller = state.voiceTranscription
    }

    var body: some View {
        if let metadata = capture.voiceMetadata {
            VStack(alignment: .leading, spacing: 14) {
                VoiceCaptionPlaybackView(store: state.store, capture: capture)
                Text(captureReceiptText(capture, includeWeekday: true))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                if let reason = metadata.interruptionReason {
                    Label(reason, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                HStack {
                    Text("Transcript").font(.system(size: 15, weight: .semibold))
                    Spacer(minLength: 4)
                    if !metadata.searchableText.isEmpty {
                        Button(copied ? "Copied" : "Copy text", systemImage: "doc.on.doc") {
                            copied = AppClipboard.writeString(metadata.searchableText)
                        }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("voice-copy-transcript")
                    }
                }
                if !metadata.searchableText.isEmpty {
                    transcript(metadata)
                } else if metadata.transcriptState == .ready {
                    Text("No clear English speech was detected. The original recording is still available above.")
                        .font(.system(size: 13)).foregroundStyle(Palette.muted)
                }
                if controller.isTranscribing(capture) || controller.activity == .installing {
                    VoiceModelProgress(controller: controller)
                } else if !controller.isBusy {
                    if controller.availability?.speechModelsReady == true {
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
                if let message = metadata.transcriptionError {
                    Text(message).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
                }
                if let message = actionError, message != metadata.transcriptionError {
                    Text(message).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
                        .accessibilityIdentifier("voice-transcription-action-error")
                }
                ForEach(Array(metadata.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning).font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain).accessibilityIdentifier("voice-caption-detail")
                .task { await controller.refreshAvailability() }
                .onChange(of: capture.id) { _, _ in visibleSegments = 40; showAllText = false; copied = false }
        }
    }

    private var actionError: String? {
        if controller.hasUnavailableOriginal(for: capture) {
            return "This recording is no longer available. Restore the original audio file to transcribe it."
        }
        return controller.availability?.speechModelsReady == true ? controller.errorMessage : nil
    }

    @ViewBuilder private func transcript(_ metadata: VoiceCaptionMetadata) -> some View {
        if metadata.editedTranscript == nil && !metadata.segments.isEmpty {
            Text(metadata.speakerSummary).font(.system(size: 11)).foregroundStyle(Palette.muted)
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(metadata.segments.prefix(visibleSegments)) { segment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            if let speaker = segment.speaker {
                                Text(speaker).fontWeight(.semibold)
                            }
                            Text(VoiceCaptionMetadata.clock(segment.startTime)).monospacedDigit()
                        }.font(.system(size: 11)).foregroundStyle(accent)
                        Text(segment.text).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                            .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, alignment: .leading)
                        if !segment.overlappingSpeakers.isEmpty {
                            Text("Overlapping voices · labels may be uncertain").font(.system(size: 11)).foregroundStyle(Palette.muted)
                        }
                    }
                    .padding(workspaceStyle.usesRoundedSurfaces ? 7 : 0)
                    .background {
                        if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
                    }
                }
            }
            if metadata.segments.count > visibleSegments {
                Button("Show more transcript") { visibleSegments += 40 }.buttonStyle(DaBinActionButtonStyle(compact: true))
            }
        } else {
            Text(showAllText ? metadata.searchableText : String(metadata.searchableText.prefix(6_000)))
                .font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if metadata.searchableText.count > 6_000 {
                Button(showAllText ? "Show less" : "Show full transcript") { showAllText.toggle() }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
            }
        }
    }
}
