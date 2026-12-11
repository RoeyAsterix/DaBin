import AppKit
import AVFoundation
import Foundation
import ScreenCaptureKit

/// Synthetic PCM and injected device responses only. Never requests TCC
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

    private final class FailureEvents: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [String] = []
        private var reentered = false
        func record(_ message: String, reentered: Bool) {
            lock.lock(); defer { lock.unlock() }
            messages.append(message)
            self.reentered = self.reentered || reentered
        }
        var result: (messages: [String], reentered: Bool) {
            lock.lock(); defer { lock.unlock() }
            return (messages, reentered)
        }
    }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--abrupt-synthetic-writer" {
            try await abruptWriter(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceAudioTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        print("VOICE_FIXTURE \(root.path)")
        defer { if ProcessInfo.processInfo.environment["DABIN_VOICE_QA_KEEP"] != "1" { try? FileManager.default.removeItem(at: root) } }
        try await passiveLifecycle(root)
        try await recordingRoutesAndAccess(root)
        if #available(macOS 14.2, *) { try await callbackAndSignal(root) }
        try await deviceClockDrift(root)
        try await alignedPauseAndMix(root)
        try await producerBufferReuse(root)
        try await concurrentSchedulingTarget(root)
        try await drainAndRecovery(root)
        try await boundsAndDamage(root)
        try await abruptExitRecovery(root)
        print("PASS: \(checks) voice audio lifecycle, PCM alignment, mix, bounded-storage and recovery assertions (synthetic input only)")
    }

    private actor FakeInput: VoiceSystemAudioInput {
        private(set) var events = [String]()
        var deny = true
        func start() throws {
            events.append("start")
            if deny { deny = false; throw VoiceAudioRecorderError.systemPermission }
        }
        func pause() { events.append("pause") }
        func close() { events.append("close") }
    }

    @MainActor private static func recordingRoutesAndAccess(_ root: URL) async throws {
        let skip: () -> Bool = { fatalError("Unexpected screen preflight") }
        try expect(VoiceSystemAudioRoute.resolve(enabled: false, supportsTap: true, screenGranted: skip) == .disabled,
                   "Microphone alone never requests Mac audio or screen access")
        try expect(VoiceSystemAudioRoute.resolve(enabled: true, supportsTap: false, screenGranted: skip) == .screenKit,
                   "macOS 14.0 and 14.1 ask ScreenCaptureKit directly")
        try expect(VoiceSystemAudioRoute.resolve(enabled: true, supportsTap: true, screenGranted: { false }) == .audioTap,
                   "Negative screen preflight must not deny Mac audio")
        try expect(VoiceSystemAudioRoute.resolve(enabled: true, supportsTap: true, screenGranted: { true }) == .screenKit,
                   "Reuse existing screen recording access")
        let denied = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        try expect(VoiceSystemAudioRoute.recordingError(denied).localizedDescription == VoiceAudioRecorderError.systemPermission.localizedDescription,
                   "An explicit macOS denial has actionable instructions")
        let other = NSError(domain: "storage", code: denied.code)
        try expect((VoiceSystemAudioRoute.recordingError(other) as NSError).domain == "storage",
                   "Unrelated failures never ask for screen permission")
        let input = FakeInput()
        var writer: VoiceAudioFileWriter?
        let recorder = VoiceAudioRecorder(microphoneAccess: { false }, systemRoute: { enabled in
            precondition(enabled); return .audioTap
        }, makeSystemInput: { sink in writer = sink; return input })
        do { try await recorder.start(in: root); throw CocoaError(.fileReadUnknown) }
        catch VoiceAudioRecorderError.microphonePermission { }
        try expect(recorder.state == .failed && writer == nil, "Denied mic must not open Mac audio")
        do { try await recorder.start(in: root, includeMicrophone: false); throw CocoaError(.fileReadUnknown) }
        catch VoiceAudioRecorderError.systemPermission { }
        try expect(recorder.state == .failed && recorder.recoverableDirectoryURL == nil
                   && (try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty,
                   "Rejected tap leaves no bogus recording for Retry saving")
        try await recorder.start(in: root, includeMicrophone: false)
        try expect(recorder.isRecording, "A new Start retries device access without restarting DaBin")
        writer?.append(tone(frames: 4800, channels: 2), source: .system, hostTime: VoiceAudioFileWriter.hostTime)
        try await Task.sleep(for: .milliseconds(140))
        try await recorder.pause()
        try await recorder.resume()
        writer?.append(tone(frames: 4800, channels: 2), source: .system, hostTime: VoiceAudioFileWriter.hostTime)
        guard let result = try await recorder.stop() else { throw VoiceAudioRecorderError.noAudio }
        let events = await input.events
        try expect(events == ["start", "close", "start", "pause", "start", "close"], "Release every tap once, including failed preparation")
        try expect(result.microphoneAudioURL == nil && (try VoiceAudioCheck.signal(at: result.url)) == .audible,
                   "Stop produces an audible mix without a microphone")
        await recorder.cancel()
        try expect(!FileManager.default.fileExists(atPath: result.directoryURL.path), "Discard removes the test clip")
    }

    @available(macOS 14.2, *)
    private static func callbackAndSignal(_ root: URL) async throws {
        let writer = try VoiceAudioFileWriter(parent: root)
        let buffer = tone(frames: 12000, channels: 2)
        let input = VoiceSystemAudioTap.receive(buffer.format, writer)
        var time = AudioTimeStamp()
        time.mFlags = .hostTimeValid
        time.mHostTime = mach_absolute_time()
        let host = AVAudioTime.seconds(forHostTime: time.mHostTime)
        writer.begin(at: host)
        let output = tone(frames: 16)
        withUnsafePointer(to: &time) { stamp in
            input(stamp, buffer.audioBufferList, stamp, output.mutableAudioBufferList, stamp)
        }
        let silence = tone(frames: 12000, frequency: 0)
        writer.append(silence, source: .microphone, hostTime: host)
        writer.pause(at: host + 0.25)
        let tracks = try await writer.finish(interruption: nil)
        let recording = try await VoiceAudioFileWriter.mix(tracks)
        let report = try await VoiceAudioCheck.report(for: recording, configuration: .init())
        try expect(report == "Mac audio: sound detected\nMicrophone: silent", "Real HAL block distinguishes silence from audible PCM")
        try expect(try VoiceAudioCheck.signal(at: nil) == .missing, "Missing callbacks never produce a false positive")
        try expect(!writer.discardEmptySetup() && FileManager.default.fileExists(atPath: recording.url.path),
                   "Never remove retained samples during setup cleanup")
    }

    private static func deviceClockDrift(_ root: URL) async throws {
        for ppm in [-25, 25] {
            let writer = try VoiceAudioFileWriter(parent: root)
            let buffer = tone(frames: 480, channels: 2)
            let clock = VoiceAudioFileWriter.hostTime
            let period = 0.01 / (1 + Double(ppm) / 1_000_000)
            writer.begin(at: clock)
            for i in 0..<9_000 {
                writer.append(buffer, source: .system, hostTime: clock + Double(i) * period)
                if i % 6 == 5 { await writer.waitForPendingWrites() }
            }
            let duration = 9_000 * period
            writer.pause(at: clock + duration)
            let tracks = try await writer.finish(interruption: nil)
            try expect(tracks.interruption == nil && abs(tracks.duration - duration) < 0.0011,
                       "A 90-second stream with a \(ppm) ppm clock offset stays aligned without interrupting speech")
            try expect(buffer.frameLength == 480, "Drift correction leaves producer memory intact")
        }
    }

    private static func abruptWriter(_ root: URL) async throws {
        let queue = DispatchQueue(label: "com.dabin.qa.voice.crash-writer")
        let writer = try VoiceAudioFileWriter(parent: root, fileQueue: queue)
        let clock = VoiceAudioFileWriter.hostTime
        writer.begin(at: clock)
        writer.append(tone(frames: 48_000, channels: 2), source: .system, hostTime: clock)
        writer.append(tone(frames: 48_000, frequency: 880), source: .microphone, hostTime: clock)
        await writer.waitForPendingWrites() // Data reached the writer; CAF handles remain open.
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

    private static func producerBufferReuse(_ root: URL) async throws {
        for interleaved in [false, true] {
            let queue = DispatchQueue(label: "com.dabin.qa.voice.owned-buffer-\(interleaved)")
            let writer = try VoiceAudioFileWriter(parent: root, fileQueue: queue)
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                channels: 2, interleaved: interleaved)!
            var producer: AVAudioPCMBuffer? = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
            producer!.frameLength = 4_800
            var first: [[Float]] = [[], []]
            for channel in 0..<2 {
                for frame in 0..<4_800 {
                    let value = Float(0.2 * sin(2 * Double.pi * Double(channel + 1) * 440 * Double(frame) / 48_000))
                    first[channel].append(value)
                    if interleaved { producer!.floatChannelData![0][frame * 2 + channel] = value }
                    else { producer!.floatChannelData![channel][frame] = value }
                }
            }
            queue.suspend()
            var resumed = false
            defer { if !resumed { queue.resume() } }
            let clock = VoiceAudioFileWriter.hostTime
            writer.begin(at: clock)
            writer.append(producer!, source: .system, hostTime: clock)
            // The producer reuses both sample storage and frame-length metadata
            // before the serial writer gets any opportunity to consume them.
            producer!.frameLength = 2_400
            for channel in 0..<2 {
                let value: Float = channel == 0 ? -0.125 : 0.25
                for frame in 0..<2_400 {
                    if interleaved { producer!.floatChannelData![0][frame * 2 + channel] = value }
                    else { producer!.floatChannelData![channel][frame] = value }
                }
            }
            writer.append(producer!, source: .system, hostTime: clock + 0.1)
            for part in UnsafeMutableAudioBufferListPointer(producer!.mutableAudioBufferList) {
                if let data = part.mData { memset(data, 0, Int(part.mDataByteSize)) }
            }
            producer!.frameLength = 0
            producer = nil
            writer.pause(at: clock + 0.15)
            resumed = true
            queue.resume()
            let tracks = try await writer.finish(interruption: nil)
            let saved = try read(tracks.urls[.system]!)
            try expect(tracks.interruption == nil && saved.frameLength == 7_200 && saved.format.channelCount == 2,
                "Producer reuse preserves admitted stereo frame counts and timing for planar and interleaved PCM")
            for channel in 0..<2 {
                let samples = saved.floatChannelData![saved.format.isInterleaved ? 0 : channel]
                let stride = saved.format.isInterleaved ? 2 : 1
                let offset = saved.format.isInterleaved ? channel : 0
                try expect((0..<4_800).allSatisfy { abs(samples[$0 * stride + offset] - first[channel][$0]) < 0.00004 },
                    "A queued chunk keeps every original channel sample after producer mutation and release")
                let expected: Float = channel == 0 ? -0.125 : 0.25
                try expect((4_800..<7_200).allSatisfy { abs(samples[$0 * stride + offset] - expected) < 0.00004 },
                    "A second chunk retains its own shorter samples instead of observing reused producer storage")
            }
        }
    }

    private static func concurrentSchedulingTarget(_ root: URL) async throws {
        let target = DispatchQueue(label: "com.dabin.qa.voice.concurrent-target", attributes: .concurrent)
        let writer = try VoiceAudioFileWriter(parent: root, fileQueue: target)
        target.suspend()
        var resumed = false
        defer { if !resumed { target.resume() } }
        let clock = VoiceAudioFileWriter.hostTime
        writer.begin(at: clock)
        for block in 0..<7 {
            let buffer = tone(frames: 480)
            let marker = Float(block + 1) / 32
            for frame in 0..<480 { buffer.floatChannelData![0][frame] = marker }
            writer.append(buffer, source: .system, hostTime: clock + Double(block) * 0.01)
        }
        resumed = true
        target.resume()
        await writer.waitForPendingWrites()
        writer.pause(at: clock + 0.07)
        let tracks = try await writer.finish(interruption: nil)
        let saved = try read(tracks.urls[.system]!)
        try expect(tracks.interruption == nil && saved.frameLength == 3_360,
            "A concurrent scheduling target cannot reorder or race the writer's admitted serial I/O")
        for block in 0..<7 {
            let marker = Float(block + 1) / 32
            try expect((0..<480).allSatisfy { abs(saved.floatChannelData![0][block * 480 + $0] - marker) < 0.00004 },
                "Every admitted block survives in order when the injected scheduling target is concurrent")
        }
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
        let failures = FailureEvents()
        queued.onFailure = { [weak queued] error in
            // Both getters re-enter the writer's lock. Failure delivery must
            // snapshot the callback and unlock before invoking it.
            let reentered = queued?.onFailure != nil && (queued?.duration ?? -1) >= 0
            failures.record(error.localizedDescription, reentered: reentered)
        }
        queued.begin(at: clock)
        for index in 0..<9 { queued.append(tone(frames: 480), source: .system, hostTime: clock + Double(index) * 0.01) }
        queue.resume()
        let drained = try await queued.finish(interruption: nil)
        try expect(drained.interruption == VoiceAudioRecorderError.bufferLimit.localizedDescription,
                   "A stalled disk queue admits at most eight PCM blocks")
        try expect(try read(drained.urls[.system]!).frameLength == 3_840,
                   "All eight admitted blocks are kept when the ninth triggers a recoverable overload")
        queued.fail(VoiceAudioRecorderError.invalidAudio)
        try expect(failures.result.messages == [VoiceAudioRecorderError.bufferLimit.localizedDescription]
                   && failures.result.reentered,
                   "Only the first error is delivered and its callback can safely re-enter the writer")
        queued.onFailure = nil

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
