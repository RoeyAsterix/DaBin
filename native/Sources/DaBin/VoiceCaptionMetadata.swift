import Foundation

/// Audio is an immutable archived original. Transcription is separately saved,
/// editable metadata; speaker numbers describe a recording, never an identity.
struct VoiceCaptionMetadata: Codable, Equatable, Sendable {
    enum Source: String, Codable, CaseIterable, Sendable {
        case macAudio, microphone
        var title: String { self == .macAudio ? "Mac audio" : "Microphone" }
    }
    enum TranscriptState: String, Codable, Sendable {
        case notTranscribed, transcribing, ready, failed
    }

    var version = 1
    var recordingID = UUID()
    var duration: Double
    var sources: [Source]
    var transcriptState: TranscriptState = .notTranscribed
    var transcript = ""
    var segments: [VoiceTranscriptSegment] = []
    var editedTranscript: String?
    var diarizationPerformed = false
    var interruptionReason: String?
    var transcriptionError: String?
    var warnings: [String] = []
    var meeting: MeetingNotes?
    /// Plain memos and task attachments can have comments without opting into a recap.
    var memoComments: [MeetingNote]?

    var searchableText: String { editedTranscript ?? transcript }
    var searchIndexText: String {
        let detail = meeting?.indexText ?? memoComments?.map(\.text).joined(separator: "\n")
        guard let detailText = detail, !detailText.isEmpty else { return searchableText }
        return String((detailText + "\n" + searchableText).prefix(ContentTextExtractor.maximumCharacters))
    }
    var speakers: [String] { Array(Set(segments.compactMap(\.speaker))).sorted() }
    var speakerSummary: String {
        guard diarizationPerformed else { return "Speakers not analysed" }
        switch speakers.count {
        case 0: return "No clear speech detected"
        case 1: return "1 speaker detected"
        default: return "\(speakers.count) speakers detected"
        }
    }
    var durationLabel: String { Self.clock(duration) }
    static func clock(_ seconds: Double) -> String {
        let value = Int(max(0, min(86_400, seconds.isFinite ? seconds : 0)))
        return value >= 3_600
            ? String(format: "%d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    var isValid: Bool {
        guard version == 1, meeting?.isValid ?? true, duration.isFinite, duration > 0, duration <= 86_400,
              memoComments.map(MeetingNote.validList) ?? true, meeting == nil || memoComments == nil,
              !sources.isEmpty, sources.count <= 2, Set(sources).count == sources.count,
              transcript.count <= ContentTextExtractor.maximumCharacters,
              (editedTranscript?.count ?? 0) <= ContentTextExtractor.maximumCharacters,
              segments.count <= 30_000, Set(segments.map(\.id)).count == segments.count,
              (interruptionReason?.count ?? 0) <= 4_000,
              (transcriptionError?.count ?? 0) <= 4_000,
              warnings.count <= 20, warnings.allSatisfy({ $0.count <= 4_000 }) else { return false }
        return segments.allSatisfy { segment in
            segment.startTime.isFinite && segment.endTime.isFinite && segment.startTime >= 0
                && segment.endTime >= segment.startTime && segment.endTime <= duration + 2
                && segment.text.count <= ContentTextExtractor.maximumCharacters
                && (segment.speaker?.count ?? 0) <= 100
                && segment.overlappingSpeakers.count <= 20
                && segment.overlappingSpeakers.allSatisfy { $0.count <= 100 }
                && (segment.confidence.map { $0.isFinite && (0...1).contains($0) } ?? true)
        } && segments.reduce(0, { $0 + $1.text.count }) <= ContentTextExtractor.maximumCharacters
    }
}
