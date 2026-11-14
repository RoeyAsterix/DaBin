import AVFoundation
import CoreML
import FluidAudio
import Foundation

enum VoiceInference {
    static let maximumDuration: Double = 2 * 60 * 60

    static func transcribe(_ request: VoiceHelperRequest,
                           emit: @escaping @Sendable (VoiceHelperEvent) -> Void) async throws -> VoiceTranscriptionResult {
        guard let path = request.audioPath, path.hasPrefix("/") else {
            throw VoiceTranscriptionFailure(code: "invalid_audio", message: "A saved local recording is required.")
        }
        let audioURL = URL(fileURLWithPath: path), modelRoot = URL(fileURLWithPath: request.modelDirectory)
        let attributes = try audioURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true else {
            throw VoiceTranscriptionFailure(code: "invalid_audio", message: "The recording is not a readable audio file.")
        }
        let audio = try AVAudioFile(forReading: audioURL)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        guard duration.isFinite, duration >= 0.25, duration <= maximumDuration else {
            throw VoiceTranscriptionFailure(code: "duration_limit", message: "Transcription supports recordings from 0.25 seconds to 2 hours. Your recording is still saved.")
        }
        guard VoiceModelStorage.ready(modelRoot, speakers: false) else {
            throw VoiceTranscriptionFailure(code: "speech_models_missing", message: "Download the English speech models before transcribing. Audio stays on this Mac.")
        }
        let wantsSpeakers = request.detectSpeakers && VoiceModelStorage.supportsSpeakers
        guard !wantsSpeakers || VoiceModelStorage.ready(modelRoot, speakers: true) else {
            throw VoiceTranscriptionFailure(code: "speaker_models_missing", message: "Download the speaker detection models, or transcribe without speaker labels.")
        }
        emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "loading", message: "Loading local English speech model")))
        // Deliberately scoped: free the ASR model before loading the diarizer.
        let recognized = try await recognize(audioURL, modelRoot: modelRoot, emit: emit)
        try Task.checkCancellation()
        var turns: [VoiceSpeakerTurn] = [], warnings: [String] = []
        if request.detectSpeakers && !VoiceModelStorage.supportsSpeakers {
            warnings.append("Speaker detection requires macOS 15 or later. This transcript has no speaker labels.")
        }
        if wantsSpeakers {
            emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "speakers", message: "Detecting voices locally")))
            let models = try await OfflineDiarizerModels.load(from: modelRoot)
            var config = OfflineDiarizerConfig()
            config.embedding.batchSize = 8
            let manager = OfflineDiarizerManager(config: config)
            manager.initialize(models: models)
            do {
                // File API uses disk-backed chunk conversion, retaining only
                // features/embeddings for global clustering, never a meeting-sized PCM array.
                let diarized = try await manager.process(audioURL) { completed, total in
                    emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "speakers",
                        message: "Detecting voices locally", fraction: total > 0 ? Double(completed) / Double(total) : nil)))
                }
                turns = diarized.segments.map { VoiceSpeakerTurn(rawID: $0.speakerId,
                    start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
            } catch OfflineDiarizationError.noSpeechDetected {
                warnings.append("No reliable speaker segments were detected. Words without a detected voice remain unlabeled.")
            }
        }
        try Task.checkCancellation()
        let words = buildWordTimings(from: recognized.tokenTimings ?? []).map {
            VoiceWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        let segments: [VoiceTranscriptSegment]
        if words.isEmpty && !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            segments = [VoiceTranscriptSegment(startTime: 0, endTime: duration, text: recognized.text)]
            warnings.append("Word timings were unavailable; speaker labels were not guessed.")
        } else { segments = VoiceSegmentAlignment.align(words: words, turns: turns, duration: duration) }
        if segments.contains(where: { !$0.overlappingSpeakers.isEmpty }) {
            warnings.append("Some voices overlap. Speaker detection does not separate simultaneous words; review those passages.")
        }
        return VoiceTranscriptionResult(text: recognized.text, segments: segments, duration: duration,
            speakerCount: Set(turns.map(\.rawID)).count, diarizationPerformed: wantsSpeakers, warnings: warnings)
    }

    private static func recognize(_ audio: URL, modelRoot: URL,
                                  emit: @escaping @Sendable (VoiceHelperEvent) -> Void) async throws -> ASRResult {
        let models = try await AsrModels.load(from: modelRoot.appendingPathComponent(VoiceModelStorage.asrFolder), version: .v2)
        let manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: 1), models: models)
        let stream = await manager.transcriptionProgressStream
        let progressTask = Task {
            for try await fraction in stream {
                emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "transcribing",
                    message: "Transcribing English on this Mac", fraction: fraction)))
            }
        }
        defer { progressTask.cancel() }
        do {
            var state = try TdtDecoderState()
            let result = try await manager.transcribeDiskBacked(audio, decoderState: &state)
            await manager.cleanup()
            return result
        } catch { await manager.cleanup(); throw error }
    }
}
