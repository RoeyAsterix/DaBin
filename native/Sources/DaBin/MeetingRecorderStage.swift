import SwiftUI

/// The compact recorder uses the island's native character, arms and tape deck.
/// Its status reflects capture state, not a claim about input sound levels.
@MainActor
struct MeetingRecorderStage: View {
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var recording: VoiceRecordingCoordinator
    let summary: String

    var body: some View {
        HStack(spacing: 12) {
            RecorderCharacter(live: recording.isRecording).frame(width: 88, height: 86)
                .allowsHitTesting(false).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Circle().fill(recording.isRecording ? Palette.task : accent).frame(width: 5, height: 5)
                                .accessibilityHidden(true)
                            Text(recording.isPaused ? "Paused" : recording.isRecording ? "Recording" : "Ready")
                        }.font(.system(size: 12, weight: .semibold, design: .rounded))
                if recording.showsRecorder { RecordingTime(recorder: recording.recorder) }
                else {
                    Text("00:00").font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
                        .accessibilityLabel("Recording ready").accessibilityIdentifier("voice-recording-ready")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 86)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [accent.opacity(0.10), accent.opacity(0.03)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(accent.opacity(0.17)) }
        }
        .accessibilityElement(children: .contain)
        .help(summary)
        .accessibilityIdentifier("voice-recording-stage")
    }
}

/// Keep the ticking clock independent of the native artwork and note editor.
private struct RecordingTime: View {
    @ObservedObject var recorder: VoiceAudioRecorder

    var body: some View {
        Text(VoiceCaptionMetadata.clock(recorder.elapsedTime))
            .font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.75)
            .accessibilityLabel("Recording time").accessibilityIdentifier("voice-recording-duration")
    }
}

/// A passive illustration. Only the visible cassette animates during recording.
private struct RecorderCharacter: NSViewRepresentable {
    let live: Bool

    func makeNSView(context: Context) -> Artwork { Artwork() }
    func updateNSView(_ view: Artwork, context: Context) { view.setLive(live) }
    static func dismantleNSView(_ view: Artwork, coordinator: ()) {
        view.setLive(false)
        view.character.stopMotion()
    }

    final class Artwork: NSView {
        let character = RobotCharacterView(frame: CGRect(x: 12, y: 13, width: 64, height: 78), reduceMotion: { true })
        private let deck = RobotProjectSignView(frame: CGRect(x: 0, y: 0, width: 88, height: 86))
        private var live: Bool?

        init() {
            super.init(frame: CGRect(x: 0, y: 0, width: 88, height: 86))
            addSubview(character)
            addSubview(deck)
            character.configureQuietOrbit(true)
            character.send(.reveal(.top))
            character.setNativeArmsHidden(true)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func setLive(_ value: Bool) {
            guard live != value else { return }
            live = value
            deck.configure(projectName: "DaBin", color: nil, isPaused: !value, isVoiceRecording: true)
            // Shoulder positions in the character’s native 64 × 78 coordinate space.
            deck.updateAttachment(boardFrame: CGRect(x: 8, y: 5, width: 72, height: 24),
                                  leftShoulder: CGPoint(x: 24.26, y: 50.42),
                                  rightShoulder: CGPoint(x: 63.74, y: 50.42), armWidth: 4.62)
        }
    }
}
