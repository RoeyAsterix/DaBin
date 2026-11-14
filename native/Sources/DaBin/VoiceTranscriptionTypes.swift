import Foundation

/// Shared, versioned wire format between DaBin and its short-lived local speech helper.
/// The helper build copies this file verbatim; no FluidAudio types enter the app.
public struct VoiceTranscriptSegment: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let startTime: Double
    public let endTime: Double
    public let speaker: String?
    public let text: String
    public let confidence: Double?
    public let overlappingSpeakers: [String]

    public init(id: UUID = UUID(), startTime: Double, endTime: Double, speaker: String? = nil,
                text: String, confidence: Double? = nil, overlappingSpeakers: [String] = []) {
        self.id = id; self.startTime = startTime; self.endTime = endTime
        self.speaker = speaker; self.text = text; self.confidence = confidence
        self.overlappingSpeakers = overlappingSpeakers
    }
}

public struct VoiceTranscriptionResult: Codable, Equatable, Sendable {
    public let text: String
    public let segments: [VoiceTranscriptSegment]
    public let duration: Double
    public let language: String
    public let speakerCount: Int
    public let diarizationPerformed: Bool
    public let warnings: [String]
    public let engine: String

    public init(text: String, segments: [VoiceTranscriptSegment], duration: Double, language: String = "en",
                speakerCount: Int, diarizationPerformed: Bool, warnings: [String] = [],
                engine: String = "FluidAudio 0.17.7 / Parakeet v2 / Community-1 VBx") {
        self.text = text; self.segments = segments; self.duration = duration; self.language = language
        self.speakerCount = speakerCount; self.diarizationPerformed = diarizationPerformed
        self.warnings = warnings; self.engine = engine
    }
}

public struct VoiceTranscriptionAvailability: Codable, Equatable, Sendable {
    public let helperAvailable: Bool
    public let speechModelsReady: Bool
    public let speakerModelsReady: Bool
    public let supportsSpeakers: Bool
    public let estimatedDownloadBytes: Int64
    public let installedBytes: Int64
    public let message: String?

    public init(helperAvailable: Bool, speechModelsReady: Bool, speakerModelsReady: Bool,
                supportsSpeakers: Bool, estimatedDownloadBytes: Int64 = 486_012_664,
                installedBytes: Int64 = 0, message: String? = nil) {
        self.helperAvailable = helperAvailable; self.speechModelsReady = speechModelsReady
        self.speakerModelsReady = speakerModelsReady; self.supportsSpeakers = supportsSpeakers
        self.estimatedDownloadBytes = estimatedDownloadBytes; self.installedBytes = installedBytes
        self.message = message
    }
}

public struct VoiceTranscriptionProgress: Codable, Equatable, Sendable {
    public let phase: String
    public let message: String
    /// nil means indeterminate, rather than a fabricated percentage.
    public let fraction: Double?
    public let completedBytes: Int64?
    public let totalBytes: Int64?

    public init(phase: String, message: String, fraction: Double? = nil,
                completedBytes: Int64? = nil, totalBytes: Int64? = nil) {
        self.phase = phase; self.message = message; self.fraction = fraction
        self.completedBytes = completedBytes; self.totalBytes = totalBytes
    }
}

public struct VoiceTranscriptionFailure: Error, LocalizedError, Codable, Equatable, Sendable {
    public let code: String
    public let message: String
    public var errorDescription: String? { message }
    public init(code: String, message: String) { self.code = code; self.message = message }
}

public struct VoiceHelperRequest: Codable, Sendable {
    public let version: Int
    public let command: String
    public let modelDirectory: String
    public let audioPath: String?
    public let detectSpeakers: Bool
    public init(command: String, modelDirectory: String, audioPath: String? = nil, detectSpeakers: Bool = true) {
        version = 1; self.command = command; self.modelDirectory = modelDirectory
        self.audioPath = audioPath; self.detectSpeakers = detectSpeakers
    }
}

public struct VoiceHelperEvent: Codable, Sendable {
    public let version: Int
    public let kind: String
    public let progress: VoiceTranscriptionProgress?
    public let availability: VoiceTranscriptionAvailability?
    public let result: VoiceTranscriptionResult?
    public let failure: VoiceTranscriptionFailure?
    public init(kind: String, progress: VoiceTranscriptionProgress? = nil,
                availability: VoiceTranscriptionAvailability? = nil, result: VoiceTranscriptionResult? = nil,
                failure: VoiceTranscriptionFailure? = nil) {
        version = 1; self.kind = kind; self.progress = progress; self.availability = availability
        self.result = result; self.failure = failure
    }
}
