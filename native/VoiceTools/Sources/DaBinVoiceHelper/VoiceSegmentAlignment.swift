import Foundation

struct VoiceWord: Sendable {
    let text: String
    let start: Double
    let end: Double
}
struct VoiceSpeakerTurn: Sendable {
    let rawID: String
    let start: Double
    let end: Double
}

/// Assigns already-recognized words to actual model-derived speaker turns.
/// Silence or pauses never create a speaker, and uncovered words remain unknown.
enum VoiceSegmentAlignment {
    static func align(words: [VoiceWord], turns: [VoiceSpeakerTurn], duration: Double) -> [VoiceTranscriptSegment] {
        let orderedTurns = turns.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { $0.start == $1.start ? $0.rawID < $1.rawID : $0.start < $1.start }
        var labels: [String: String] = [:]
        for turn in orderedTurns where labels[turn.rawID] == nil { labels[turn.rawID] = "Speaker \(labels.count + 1)" }
        var segments: [VoiceTranscriptSegment] = [], index = 0, active: [VoiceSpeakerTurn] = []
        for word in words.sorted(by: { $0.start < $1.start }) {
            guard word.start.isFinite, word.end.isFinite, word.end >= word.start,
                  !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let start = min(duration, max(0, word.start)), end = min(duration, max(start, word.end))
            while index < orderedTurns.count && orderedTurns[index].start < end {
                active.append(orderedTurns[index]); index += 1
            }
            active.removeAll { $0.end <= start }
            var overlaps: [String: Double] = [:]
            for turn in active {
                let overlap = max(0, min(end, turn.end) - max(start, turn.start))
                if overlap > 0 { overlaps[turn.rawID, default: 0] += overlap }
            }
            let ranked = overlaps.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            let primary = ranked.first.flatMap { labels[$0.key] }
            // Report only actual simultaneous model turns, not a speaker change
            // straddling one word. No claim that mixed speech was separated.
            var simultaneous = Set<String>()
            for first in active { for second in active where first.rawID != second.rawID {
                if min(end, first.end, second.end) > max(start, first.start, second.start) {
                    if let label = labels[first.rawID] { simultaneous.insert(label) }
                }
            } }
            let overlapLabels = simultaneous.sorted()
            if let previous = segments.last, previous.speaker == primary,
               previous.overlappingSpeakers == overlapLabels, start - previous.endTime <= 1.5,
               end - previous.startTime <= 20 {
                segments[segments.count - 1] = VoiceTranscriptSegment(id: previous.id, startTime: previous.startTime,
                    endTime: end, speaker: primary, text: previous.text + " " + word.text,
                    overlappingSpeakers: overlapLabels)
            } else {
                segments.append(VoiceTranscriptSegment(startTime: start, endTime: end,
                    speaker: primary, text: word.text, overlappingSpeakers: overlapLabels))
            }
        }
        return segments
    }
}
