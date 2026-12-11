import Combine
import SwiftUI

/// Display one source at a time. User edits have no reliable alignment with
/// the audio, so timestamps are available only in the original transcript.
struct VoiceTranscriptSource {
    let metadata: VoiceCaptionMetadata
    let showOriginal: Bool

    var hasOriginal: Bool { metadata.editedTranscript != nil && (!metadata.transcript.isEmpty || !metadata.segments.isEmpty) }
    var original: Bool { hasOriginal && showOriginal }
    var timed: Bool { (metadata.editedTranscript == nil || original) && !metadata.segments.isEmpty }
    var text: String { original ? metadata.transcript : metadata.searchableText }
    var hasText: Bool { timed || !text.isEmpty }
    var summary: String {
        if timed && metadata.diarizationPerformed { return metadata.speakerSummary }
        if timed, let language = metadata.meeting?.language { return "Transcript · " + language.title }
        if metadata.editedTranscript != nil && !original { return "Edited transcript" }
        return "Transcript"
    }
}

@MainActor
struct VoiceTranscriptReader: View {
    let source: VoiceTranscriptSource
    let player: VoiceCaptionPlaybackController
    let seek: (Double) -> Void
    @State private var visibleSegments = 40
    @State private var showAllText = false
    @Environment(\.workspaceZoom) private var zoom

    var body: some View {
        if source.timed {
            let segments = source.metadata.segments
            // Materialize the opening lines for AppKit's accessibility tree.
            // Long conversations share the enclosing page's vertical scroll.
            VStack(spacing: 8) {
                ForEach(segments.prefix(6)) { row($0) }
                if segments.count > 6 {
                    LazyVStack(spacing: 8) {
                        ForEach(segments.dropFirst(6).prefix(visibleSegments - 6)) { row($0) }
                    }
                }
            }
            if segments.count > visibleSegments {
                Button("Show more transcript", systemImage: "chevron.down") { visibleSegments += 40 }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("voice-more-segments")
            }
        } else {
            let text = source.text
            ClickableWebText(text: showAllText ? text : String(text.prefix(6_000)))
                .font(.system(size: zoom.fontSize(14, maximum: 19))).lineSpacing(4)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(usesHebrew ? .trailing : .leading)
                .frame(maxWidth: .infinity, alignment: usesHebrew ? .trailing : .leading)
                .padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("voice-transcript-text")
            if text.count > 6_000 {
                Button(showAllText ? "Show less" : "Show full transcript") { showAllText.toggle() }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("voice-expand-text")
            }
        }
    }

    private var usesHebrew: Bool { source.metadata.meeting?.language == .hebrew }

    private func row(_ segment: VoiceTranscriptSegment) -> some View {
        TranscriptPassage(segment: segment, hebrew: usesHebrew, player: player, seek: seek)
    }
}

@MainActor
private struct TranscriptPassage: View {
    let segment: VoiceTranscriptSegment
    let hebrew: Bool
    let player: VoiceCaptionPlaybackController
    let seek: (Double) -> Void
    @Environment(\.daBinAccent) private var accent
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var speaking = false

    private var color: Color {
        // Speaker labels are anonymous. Matching labels keep their marker
        // color even when a passage is off screen or a new page loads.
        guard let speaker = segment.speaker, let number = Int(speaker.split(separator: " ").last ?? "") else { return accent }
        switch number % 4 {
        case 2: return Palette.completed
        case 3: return Palette.devLink
        case 0: return Palette.task
        default: return accent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let speaker = segment.speaker {
                HStack(spacing: 7) {
                    Image(systemName: speaking ? "waveform" : "person.fill")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(color)
                        .frame(width: 23, height: 23).background(color.opacity(0.13), in: Circle())
                        .accessibilityHidden(true)
                    Text(speaker)
                        .font(.system(size: zoom.fontSize(12, maximum: 15), weight: .semibold, design: .rounded))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 2)
                    timestamp
                }
                passageText
            } else {
                HStack(alignment: .top, spacing: 10) {
                    if hebrew { timestamp }
                    passageText.padding(.vertical, 3)
                    if !hebrew { timestamp }
                }
            }
            if !segment.overlappingSpeakers.isEmpty {
                Label("Voices overlap. Speaker labels may be uncertain.", systemImage: "person.2.wave.2")
                    .font(.caption).foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Palette.surface)
                .overlay { RoundedRectangle(cornerRadius: 15).fill(color.opacity(speaking ? 0.12 : 0.035)) }
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(color.opacity(speaking ? 0.75 : 0.18), lineWidth: speaking ? 1.5 : 1) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: speaking)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice-passage-" + segment.id.uuidString)
        .onReceive(player.$position.combineLatest(player.$isPlaying)
            .map { [start = segment.startTime, end = segment.endTime] seconds, playing in
                playing && seconds >= start && seconds < end
            }.removeDuplicates()) { active in
                if speaking != active { speaking = active }
            }
    }

    private var passageText: some View {
        ClickableWebText(text: segment.text)
            .font(.system(size: zoom.fontSize(14, maximum: 19))).lineSpacing(3)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(hebrew ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: hebrew ? .trailing : .leading)
    }

    private var timestamp: some View {
        let time = VoiceCaptionMetadata.clock(segment.startTime)
        return Button { seek(segment.startTime) } label: {
            HStack(spacing: 5) {
                Image(systemName: speaking ? "waveform" : "play.fill").font(.system(size: 9, weight: .semibold))
                Text(time).monospacedDigit()
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(speaking ? Palette.bubbleTabLabel : Palette.foreground)
            .padding(.horizontal, 9).frame(minHeight: 26)
            .background(speaking ? Palette.bubbleTab : color.opacity(0.11), in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain).fixedSize()
            .accessibilityLabel("Play from \(time)").help("Play from \(time)")
            .accessibilityIdentifier("voice-seek-" + segment.id.uuidString)
    }
}
