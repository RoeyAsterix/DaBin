import XCTest
@testable import DaBinVoiceHelper

final class VoiceAlignmentTests: XCTestCase {
    func testRecurringVoiceKeepsIdentityAndPausesNeverInventSpeakers() {
        let turns = [VoiceSpeakerTurn(rawID: "B", start: 0, end: 2),
                     VoiceSpeakerTurn(rawID: "A", start: 3, end: 5),
                     VoiceSpeakerTurn(rawID: "B", start: 7, end: 9)]
        let words = [VoiceWord(text: "First voice", start: 0.5, end: 1),
                     VoiceWord(text: "Uncovered", start: 2.2, end: 2.8),
                     VoiceWord(text: "Second voice", start: 3.2, end: 4),
                     VoiceWord(text: "First returns", start: 7.2, end: 8)]
        let result = VoiceSegmentAlignment.align(words: words, turns: turns, duration: 9)
        XCTAssertEqual(result.map(\.speaker), ["Speaker 1", nil, "Speaker 2", "Speaker 1"])
        XCTAssertEqual(result.map(\.text), words.map(\.text))
    }

    func testActualOverlapIsMarkedButASequentialBoundaryIsNotOverlap() {
        let words = [VoiceWord(text: "Together", start: 1.5, end: 2), VoiceWord(text: "Boundary", start: 4.5, end: 5.5)]
        let turns = [VoiceSpeakerTurn(rawID: "a", start: 0, end: 2.2), VoiceSpeakerTurn(rawID: "b", start: 1, end: 3),
                     VoiceSpeakerTurn(rawID: "a", start: 4, end: 5), VoiceSpeakerTurn(rawID: "b", start: 5, end: 6)]
        let result = VoiceSegmentAlignment.align(words: words, turns: turns, duration: 6)
        XCTAssertEqual(result[0].overlappingSpeakers, ["Speaker 1", "Speaker 2"])
        XCTAssertEqual(result[1].overlappingSpeakers, [])
    }

    func testNoDiarizationProducesNoSpeakerClaimsAndTimingsAreBounded() {
        let words = [VoiceWord(text: "hello", start: -1, end: 1), VoiceWord(text: "world", start: 9, end: 12),
                     VoiceWord(text: "invalid", start: .nan, end: 13)]
        let result = VoiceSegmentAlignment.align(words: words, turns: [], duration: 10)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.first?.startTime, 0)
        XCTAssertEqual(result.last?.endTime, 10)
        XCTAssertTrue(result.allSatisfy { $0.speaker == nil && $0.overlappingSpeakers.isEmpty })
    }

    func testProtocolRoundTripPreservesUnicodeAndSpeakerMetadata() throws {
        let segment = VoiceTranscriptSegment(startTime: 1, endTime: 3, speaker: "Speaker 2",
            text: "Client’s project: café", overlappingSpeakers: ["Speaker 1", "Speaker 2"])
        let result = VoiceTranscriptionResult(text: segment.text, segments: [segment], duration: 4,
            speakerCount: 2, diarizationPerformed: true)
        let event = VoiceHelperEvent(kind: "result", result: result)
        XCTAssertEqual(try JSONDecoder().decode(VoiceHelperEvent.self, from: JSONEncoder().encode(event)).result, result)
    }

    func testMissingModelsRemainMissingOffline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceMissing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        VoiceModelStorage.configure(allowDownloads: false)
        let status = VoiceModelStorage.status(directory)
        XCTAssertFalse(status.speechModelsReady)
        XCTAssertFalse(status.speakerModelsReady)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
