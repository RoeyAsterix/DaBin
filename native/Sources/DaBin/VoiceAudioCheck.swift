import AVFoundation

/// Validate that a real signal reached each requested track. A running clock or
/// silent PCM from a muted device is not evidence that a meeting will be audible.
enum VoiceAudioCheck {
    enum Signal: String, Equatable {
        case audible = "sound detected"
        case silent = "silent"
        case missing = "no samples"
    }

    static func report(for recording: VoiceAudioRecording, configuration: VoiceAudioRecordingConfiguration) async throws -> String {
        var lines: [String] = []
        if configuration.captureSystemAudio {
            lines.append("Mac audio: " + (try signal(at: recording.systemAudioURL)).rawValue)
        }
        if configuration.captureMicrophone {
            lines.append("Microphone: " + (try signal(at: recording.microphoneAudioURL)).rawValue)
        }
        let mix = try signal(at: recording.url)
        if mix != .audible { lines.append("Play sound or speak, then test again.") }
        if let interruption = recording.interruption { lines.append(interruption) }
        return lines.joined(separator: "\n")
    }

    static func signal(at url: URL?) throws -> Signal {
        guard let url else { return .missing }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)
            else { return .missing }
        var remaining = min(file.length, Int64(file.processingFormat.sampleRate * 6))
        while remaining > 0 {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 4096)))
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength))
                if samples.contains(where: { abs($0) > 0.0001 }) { return .audible }
            }
            remaining -= Int64(buffer.frameLength)
        }
        return .silent
    }
}
