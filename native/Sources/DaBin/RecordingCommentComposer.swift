import SwiftUI

/// One editor for the sheet and the floating recorder, backed by the same draft.
@MainActor struct RecordingCommentComposer: View {
    @ObservedObject private var recording: VoiceRecordingCoordinator
    @ObservedObject private var draft: RecordingCommentDraft
    @FocusState private var focused: Bool
    @Environment(\.daBinAccent) private var accent
    let focusOnOpen: Bool
    let compact: Bool

    init(recording: VoiceRecordingCoordinator, focusOnOpen: Bool, compact: Bool = false) {
        self.recording = recording
        draft = recording.commentDraft
        self.focusOnOpen = focusOnOpen
        self.compact = compact
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 7) {
                    if let seconds = draft.seconds {
                        Text(VoiceCaptionMetadata.clock(seconds))
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(accent).fixedSize()
                            .accessibilityIdentifier("voice-comment-anchor")
                    }
                    TextField("Add a comment or link", text: Binding(
                        get: { draft.text },
                        set: { draft.update($0, at: recording.recorder.commentTime) }
                    ), axis: compact ? .vertical : .horizontal)
                    .lineLimit(compact ? 2...3 : 1...1)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit(save)
                    .accessibilityLabel("Timestamped comment")
                    .accessibilityIdentifier("voice-meeting-note")
                }
                .padding(.horizontal, 9).padding(.vertical, compact ? 6 : 0)
                .frame(minHeight: compact ? 44 : 32)
                .background(Palette.soft, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? accent : Palette.line) }
                Button(action: save) { Image(systemName: "arrow.up") }
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, iconOnly: true, compact: true))
                    .disabled(draft.seconds == nil)
                    .accessibilityLabel("Save timestamped comment")
                    .accessibilityIdentifier("voice-add-meeting-note")
                    .help("Save comment (Return)")
            }
            if let error = draft.error {
                Text(error).foregroundStyle(Palette.task).lineLimit(2).help(error)
                    .accessibilityIdentifier("voice-comment-error")
            } else if let latest = recording.meetingNotes.last {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
                    Text(VoiceCaptionMetadata.clock(latest.seconds)).monospacedDigit().fixedSize()
                    ClickableWebText(text: latest.text).lineLimit(1)
                }.foregroundStyle(Palette.muted).accessibilityElement(children: .combine)
                    .accessibilityLabel("Saved at \(VoiceCaptionMetadata.clock(latest.seconds)): \(latest.text)")
                    .accessibilityIdentifier("voice-comment-saved")
            } else if !compact {
                Text("The timestamp starts when you type.").foregroundStyle(Palette.muted)
            }
        }.font(.caption)
            .onAppear { if focusOnOpen { focused = true } }
    }

    private func save() {
        recording.saveComment()
        focused = true
    }
}
