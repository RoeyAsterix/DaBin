import AVFoundation
import Foundation
import Speech

/// Apple's file-based, on-device dictation engine. Model installation is user initiated.
enum MeetingHebrewTranscription {
    nonisolated static func transcribe(_ url: URL, duration: Double, installModel: Bool) async throws -> VoiceTranscriptionResult {
        guard #available(macOS 26, *) else {
            throw VoiceTranscriptionFailure(code: "hebrew_system_version", message: "Local Hebrew transcription requires macOS 26 or later.")
        }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "he_IL")) else {
            throw VoiceTranscriptionFailure(code: "hebrew_unavailable", message: "Local Hebrew dictation is unavailable on this Mac.")
        }
        let transcriber = DictationTranscriber(locale: locale, preset: .timeIndexedLongDictation)
        if !(await DictationTranscriber.installedLocales).contains(locale) {
            guard installModel else {
                throw VoiceTranscriptionFailure(code: "hebrew_model_missing", message: "Choose Transcribe in Hebrew to install the system speech model and process this recording.")
            }
            if let installer = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await installer.downloadAndInstall()
            }
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .utility, modelRetention: .whileInUse))
        return try await withTaskCancellationHandler {
            try await collectSegments(transcriber, analyzer: analyzer, url: url, duration: duration)
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    @available(macOS 26, *)
    nonisolated private static func collectSegments(_ transcriber: DictationTranscriber, analyzer: SpeechAnalyzer,
                                                     url: URL, duration: Double) async throws -> VoiceTranscriptionResult {
        return try await withThrowingTaskGroup(of: [VoiceTranscriptSegment]?.self) { group in
            group.addTask {
                var segments: [VoiceTranscriptSegment] = []
                var characters = 0
                for try await result in transcriber.results where result.isFinal {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let start = result.range.start.seconds
                    let end = result.range.end.seconds
                    guard !text.isEmpty, start.isFinite, end.isFinite, start >= 0, start <= duration, end >= start else { continue }
                    characters += text.count + 1
                    guard characters <= ContentTextExtractor.maximumCharacters, segments.count < 30_000 else {
                        throw VoiceTranscriptionFailure(code: "hebrew_transcript_limit", message: "This transcript exceeds the saved text limit. The recording is still available.")
                    }
                    segments.append(.init(startTime: start, endTime: min(end, duration), text: text))
                }
                return segments.sorted { $0.startTime < $1.startTime }
            }
            group.addTask {
                let audio = try AVAudioFile(forReading: url)
                try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
                return nil
            }
            do {
                var segments: [VoiceTranscriptSegment] = []
                for try await value in group { if let value { segments = value } }
                return VoiceTranscriptionResult(text: segments.map(\.text).joined(separator: "\n"), segments: segments,
                    duration: duration, language: "he", speakerCount: 0, diarizationPerformed: false,
                    engine: "Apple DictationTranscriber (he-IL)")
            } catch {
                group.cancelAll()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
    }
}
