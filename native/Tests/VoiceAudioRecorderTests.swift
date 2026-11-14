import AppKit
import AVFoundation
import Foundation

/// Synthetic PCM only. Never calls start() with an enabled input, requests TCC
/// access, opens a microphone/SCStream, plays sound, or touches the user archive.
@main struct VoiceAudioRecorderTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "VoiceAudioRecorderTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func tone(frames: AVAudioFrameCount, channels: AVAudioChannelCount = 1,
                             frequency: Double = 440) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: channels)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            for frame in 0..<Int(frames) { buffer.floatChannelData![channel][frame] = Float(0.2 * sin(2 * .pi * frequency * Double(frame) / 48_000)) }
        }
        return buffer
    }
    private static func read(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, file.length < 240_000 else { throw VoiceAudioRecorderError.invalidAudio }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return buffer
    }
    private static func amplitude(_ buffer: AVAudioPCMBuffer, frequency: Double) -> Double {
        let count = Int(buffer.frameLength)
        var sine = 0.0, cosine = 0.0
        for index in 0..<count {
            let angle = 2 * Double.pi * frequency * Double(index) / buffer.format.sampleRate
            sine += Double(buffer.floatChannelData![0][index]) * sin(angle)
            cosine += Double(buffer.floatChannelData![0][index]) * cos(angle)
        }
        return 2 * hypot(sine, cosine) / Double(count)
    }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--abrupt-synthetic-writer" {
            try abruptWriter(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceAudioTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        print("VOICE_FIXTURE \(root.path)")
        defer { if ProcessInfo.processInfo.environment["DABIN_VOICE_QA_KEEP"] != "1" { try? FileManager.default.removeItem(at: root) } }
        try await passiveLifecycle(root)
        try await alignedPauseAndMix(root)
        try await drainAndRecovery(root)
        try await boundsAndDamage(root)
        try await abruptExitRecovery(root)
        print("PASS: \(checks) voice audio lifecycle, PCM alignment, mix, bounded-storage and recovery assertions (synthetic input only)")
    }

    private static func abruptWriter(_ root: URL) throws {
        let queue = DispatchQueue(label: "com.dabin.qa.voice.crash-writer")
        let writer = try VoiceAudioFileWriter(parent: root, fileQueue: queue)
        let clock = VoiceAudioFileWriter.hostTime
        writer.begin(at: clock)
        writer.append(tone(frames: 48_000, channels: 2), source: .system, hostTime: clock)
        writer.append(tone(frames: 48_000, frequency: 880), source: .microphone, hostTime: clock)
        queue.sync { } // Data reached the writer; CAF handles remain open.
        try writer.directory.path.write(to: root.appendingPathComponent("crashed-session.txt"), atomically: true, encoding: .utf8)
        withExtendedLifetime(writer) { _exit(86) } // No finish(), deinit, export, or input device.
    }

    private static func abruptExitRecovery(_ root: URL) async throws {
        let childRoot = root.appendingPathComponent("abrupt-exit", isDirectory: true)
        try FileManager.default.createDirectory(at: childRoot, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--abrupt-synthetic-writer", childRoot.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        if process.isRunning { process.terminate(); throw VoiceAudioRecorderError.exportFailed("Synthetic crash fixture timed out") }
        try expect(process.terminationStatus == 86, "Synthetic child exits abruptly without finalizing audio")
        let session = URL(fileURLWithPath: try String(contentsOf: childRoot.appendingPathComponent("crashed-session.txt"), encoding: .utf8))
        let originalSystem = try Data(contentsOf: session.appendingPathComponent("system.caf"))
        let originalMic = try Data(contentsOf: session.appendingPathComponent("microphone.caf"))
        let recovered = try await VoiceAudioFileWriter.recover(in: session)
        try expect(recovered.duration > 0.9 && recovered.duration <= 1.1,
                   "Abrupt exit recovers the written meeting audio with at most the bounded codec tail lost")
        let mixed = try read(recovered.url)
        try expect(amplitude(mixed, frequency: 440) > 0.02 && amplitude(mixed, frequency: 880) > 0.02,
                   "Crash recovery retains both source signals")
        try expect((try Data(contentsOf: session.appendingPathComponent("system.caf"))) == originalSystem &&
                   (try Data(contentsOf: session.appendingPathComponent("microphone.caf"))) == originalMic,
                   "Crash recovery does not modify either unclosed source track")
    }

    @MainActor private static func passiveLifecycle(_ root: URL) async throws {
        let recorder = VoiceAudioRecorder()
        try expect(recorder.state == .idle && !recorder.isRecording && recorder.result == nil, "Construction is passive")
        let idleResult = try await recorder.stop()
        try expect(idleResult == nil, "Stopping an idle engine is a no-op")
        var configuration = VoiceAudioRecordingConfiguration()
        configuration.captureSystemAudio = false
        configuration.captureMicrophone = false
        var rejected = false
        do { try await recorder.start(in: root, configuration: configuration) }
        catch VoiceAudioRecorderError.noSource { rejected = true }
        try expect(rejected && recorder.state == .idle, "No-source request is rejected before permission or filesystem access")
        configuration.captureSystemAudio = true
        configuration.maximumDuration = .infinity
        rejected = false
        do { try await recorder.start(in: root, configuration: configuration) }
        catch VoiceAudioRecorderError.invalidAudio { rejected = true }
        try expect(rejected, "Unbounded recording duration is rejected before permission")
        await recorder.cancel()
        try expect(recorder.state == .idle && recorder.recoverableDirectoryURL == nil, "Cancel on an idle engine does not create or delete caller data")
        try expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty, "Passive lifecycle never creates a session")
    }
    @MainActor private static func alignedPauseAndMix(_ root: URL) async throws {
        let writer = try VoiceAudioFileWriter(parent: root)
        let clock = VoiceAudioFileWriter.hostTime
        writer.begin(at: clock)
        writer.append(tone(frames: 4_800, channels: 2), source: .system, hostTime: clock)
        writer.append(tone(frames: 2_400, frequency: 880), source: .microphone, hostTime: clock + 0.05)
        writer.pause(at: clock + 0.1)
        writer.append(tone(frames: 4_800, frequency: 1_760), source: .microphone, hostTime: clock + 5)
        try expect(abs(writer.duration - 0.1) < 0.00001, "Paused time is frozen")
        writer.resume(at: clock + 10.1)
        writer.append(tone(frames: 100, frequency: 1_760), source: .microphone, hostTime: clock + 5)
        writer.append(tone(frames: 4_800, channels: 2), source: .system, hostTime: clock + 10.1)
        writer.append(tone(frames: 4_800, frequency: 880), source: .microphone, hostTime: clock + 10.1)
        writer.pause(at: clock + 10.2)
        let tracks = try await writer.finish(interruption: nil)
        print("VOICE_TIMELINE duration=\(tracks.duration) sources=\(tracks.urls.keys.map(\.rawValue).sorted()) interruption=\(tracks.interruption ?? "none")")
        try expect(tracks.urls.count == 2 && abs(tracks.duration - 0.2) < 0.0001, "Both tracks share a 200ms timeline with ten-second pause removed")
        let system = try read(tracks.urls[.system]!)
        let microphone = try read(tracks.urls[.microphone]!)
        try expect(system.frameLength == 9_600 && microphone.frameLength == 9_600, "Initial and final offsets are aligned to exact PCM frames")
        try expect((0..<2_400).allSatisfy { microphone.floatChannelData![0][$0] == 0 }, "Microphone's delayed start contains genuine zero-filled silence")
        let expectedSample = Float(0.2 * sin(2 * Double.pi * 880 / 48_000))
        try expect(abs(microphone.floatChannelData![0][2_401] - expectedSample) < 0.00004,
                   "Microphone samples start at the correct shared-time offset")
        try expect(amplitude(system, frequency: 440) > 0.19, "Original system tone is preserved")
        try expect(amplitude(microphone, frequency: 1_760) < 0.001, "Paused and stale pre-resume samples are excluded")
        for (source, url) in tracks.urls {
            let asset = AVURLAsset(url: url)
            let count = try await asset.loadTracks(withMediaType: .audio).count
            print("VOICE_ASSET source=\(source.rawValue) tracks=\(count) duration=\(try await asset.load(.duration).seconds)")
        }
        let result = try await VoiceAudioFileWriter.mix(tracks)
        let mixed = try read(result.url)
        try expect(amplitude(mixed, frequency: 440) > 0.02 && amplitude(mixed, frequency: 880) > 0.02,
                   "Playable M4A actually contains both source frequencies")
        try expect(result.duration >= 0.19 && result.duration < 0.3, "M4A playback duration excludes pause")
        try expect(result.systemAudioURL == tracks.urls[.system] && result.microphoneAudioURL == tracks.urls[.microphone], "Both original tracks remain recoverable")
        let permissions = try FileManager.default.attributesOfItem(atPath: result.url.path)[.posixPermissions] as? NSNumber
        try expect(permissions?.intValue == 0o600, "Playback file is private to the current user")
        let saved = try Data(contentsOf: result.url)
        let recoverer = VoiceAudioRecorder()
        let recovered = try await recoverer.recover(in: writer.directory)
        try expect(recovered.url == result.url && (try Data(contentsOf: recovered.url)) == saved, "Recovery reuses a verified completed mix byte-for-byte")
        try expect(recovered.startDate == result.startDate, "Recovery preserves the exact fractional recording start used for import deduplication")
        try expect(recoverer.state == .finished && recoverer.result?.url == recovered.url,
                   "Explicit recovery publishes the same finished result consumed by the coordinator")
        let stopped = try await recoverer.stop()
        try expect(stopped?.url == recovered.url, "Stop after recovery returns the existing result without exporting twice")
    }

    private static func drainAndRecovery(_ root: URL) async throws {
        let writer = try VoiceAudioFileWriter(parent: root)
        let clock = VoiceAudioFileWriter.hostTime
        writer.begin(at: clock)
        for index in 0..<4 {
            writer.append(tone(frames: 1_200), source: .system, hostTime: clock + Double(index) * 0.025)
        }
        writer.pause(at: clock + 0.1)
        let tracks = try await writer.finish(interruption: "Synthetic device interruption")
        try expect(try read(tracks.urls[.system]!).frameLength == 4_800, "Immediate finalization drains every admitted queued block")
        let repeated = try await writer.finish(interruption: nil)
        try expect(repeated.urls == tracks.urls && repeated.duration == tracks.duration, "Finalization is idempotent")
        let original = try Data(contentsOf: tracks.urls[.system]!)
        let recovered = try await VoiceAudioFileWriter.recover(in: writer.directory)
        try expect(recovered.interruption == "Synthetic device interruption", "Recovery retains the interruption reason")
        try expect((try Data(contentsOf: tracks.urls[.system]!)) == original, "Recovery leaves original CAF bytes intact")
        try expect(amplitude(try read(recovered.url), frequency: 440) > 0.1, "Interrupted-session recovery produces real decodable audio")
        let brokenMix = Data("Interrupted export, preserve this evidence".utf8)
        try brokenMix.write(to: recovered.url)
        let repaired = try await VoiceAudioFileWriter.recover(in: writer.directory)
        try expect(repaired.url != recovered.url, "A damaged old mix gets a new recovery filename")
        try expect((try Data(contentsOf: recovered.url)) == brokenMix, "Recovery never overwrites a damaged original export")
        try expect(amplitude(try read(repaired.url), frequency: 440) > 0.1, "Recovered replacement is playable")
    }

    private static func boundsAndDamage(_ root: URL) async throws {
        var configuration = VoiceAudioRecordingConfiguration()
        configuration.maximumBytes = 1_024
        let limited = try VoiceAudioFileWriter(parent: root, configuration: configuration)
        let clock = VoiceAudioFileWriter.hostTime
        limited.begin(at: clock)
        limited.append(tone(frames: 4_800), source: .system, hostTime: clock)
        limited.pause(at: clock + 0.1)
        let tracks = try await limited.finish(interruption: nil)
        try expect(tracks.interruption == VoiceAudioRecorderError.storageLimit.localizedDescription && tracks.urls.isEmpty,
                   "Storage exhaustion is explicit and never presents an empty recording as finished")
        var rejected = false
        do { _ = try await VoiceAudioFileWriter.mix(tracks) } catch VoiceAudioRecorderError.noAudio { rejected = true }
        try expect(rejected, "Empty audio cannot produce a successful playback result")

        let queue = DispatchQueue(label: "com.dabin.qa.voice.blocked-writer")
        queue.suspend()
        let queued = try VoiceAudioFileWriter(parent: root, fileQueue: queue)
        queued.begin(at: clock)
        for index in 0..<9 { queued.append(tone(frames: 480), source: .system, hostTime: clock + Double(index) * 0.01) }
        queue.resume()
        let drained = try await queued.finish(interruption: nil)
        try expect(drained.interruption == VoiceAudioRecorderError.bufferLimit.localizedDescription,
                   "A stalled disk queue admits at most eight PCM blocks")
        try expect(try read(drained.urls[.system]!).frameLength == 3_840,
                   "All eight admitted blocks are kept when the ninth triggers a recoverable overload")

        configuration.maximumBytes = 2_048
        let partial = try VoiceAudioFileWriter(parent: root, configuration: configuration)
        partial.begin(at: clock)
        for index in 0..<3 { partial.append(tone(frames: 480), source: .system, hostTime: clock + Double(index) * 0.01) }
        partial.pause(at: clock + 0.03)
        let kept = try await partial.finish(interruption: nil)
        try expect(kept.interruption == VoiceAudioRecorderError.storageLimit.localizedDescription,
                   "Storage exhaustion explains why a partial recording stopped")
        try expect(try read(kept.urls[.system]!).frameLength == 960, "Disk limit preserves every successfully written sample")

        configuration.maximumDuration = 0.01
        let short = try VoiceAudioFileWriter(parent: root, configuration: configuration)
        short.begin(at: clock)
        short.append(tone(frames: 960), source: .system, hostTime: clock)
        let stoppedAtLimit = try await short.finish(interruption: nil)
        try expect(stoppedAtLimit.interruption == VoiceAudioRecorderError.durationLimit.localizedDescription,
                   "Duration is bounded even without the UI timer")

        let oversized = try VoiceAudioFileWriter(parent: root)
        oversized.begin(at: clock)
        oversized.append(tone(frames: 300_000), source: .system, hostTime: clock)
        let bounded = try await oversized.finish(interruption: nil)
        try expect(bounded.interruption == VoiceAudioRecorderError.bufferLimit.localizedDescription,
                   "A block over 1MiB is rejected before it enters the file queue")

        let damaged = try VoiceAudioFileWriter(parent: root)
        damaged.begin(at: clock)
        damaged.append(tone(frames: 480), source: .system, hostTime: clock)
        damaged.pause(at: clock + 0.01)
        let original = try await damaged.finish(interruption: "Interrupted")
        let url = original.urls[.system]!
        let prefix = Data(try Data(contentsOf: url).prefix(16))
        try prefix.write(to: url)
        rejected = false
        do { _ = try await VoiceAudioFileWriter.recover(in: damaged.directory) } catch { rejected = true }
        try expect(rejected && (try Data(contentsOf: url)) == prefix, "Truncated CAF is rejected and preserved for recovery, not silently skipped")
        try FileManager.default.removeItem(at: url)
        let target = root.appendingPathComponent("unrelated.caf")
        try Data("Unrelated local fixture".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        rejected = false
        do { _ = try await VoiceAudioFileWriter.recover(in: damaged.directory) } catch { rejected = true }
        try expect(rejected && (try Data(contentsOf: target)) == Data("Unrelated local fixture".utf8),
                   "Recovery refuses symlinked audio and does not modify its destination")
    }
}
