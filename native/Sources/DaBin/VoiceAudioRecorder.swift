import AppKit
import AVFoundation
import Combine
import CoreMedia
import ScreenCaptureKit

struct VoiceAudioRecordingConfiguration: Sendable {
    var captureSystemAudio = true
    var captureMicrophone = true
    var maximumDuration: TimeInterval = 3_600
    var maximumBytes: Int64 = 1_073_741_824
}

struct VoiceAudioRecording: Sendable {
    let url: URL
    let directoryURL: URL
    let systemAudioURL: URL?
    let microphoneAudioURL: URL?
    let manifestURL: URL
    let duration: TimeInterval
    let startDate: Date
    let timeZoneIdentifier: String
    let interruption: String?

    static func isSessionDirectoryName(_ name: String) -> Bool {
        name.hasPrefix("Voice-") && UUID(uuidString: String(name.dropFirst(6))) != nil
    }
}

enum VoiceAudioRecorderError: LocalizedError {
    case busy, noSource, microphonePermission, systemPermission, noDisplay, noMicrophone, systemDevice
    case invalidAudio, bufferLimit, durationLimit, storageLimit, noAudio, cancelled
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .busy: return "Another recording operation is still in progress."
        case .noSource: return "Choose at least one audio source."
        case .microphonePermission: return "Allow DaBin in Privacy & Security → Microphone, or choose Mac audio only."
        case .systemPermission: return "Allow DaBin in Privacy & Security → Screen & System Audio Recording. If already enabled, quit and reopen DaBin, then try again."
        case .systemDevice: return "Mac audio couldn’t start. Check your sound output and DaBin’s system audio access, then try again."
        case .noDisplay: return "No display is available for Mac audio capture."
        case .noMicrophone: return "No microphone input is available."
        case .invalidAudio: return "The audio device changed or supplied an unsupported audio format."
        case .bufferLimit: return "Audio could not be saved fast enough. The recorded portion has been kept."
        case .durationLimit: return "The recording reached its duration limit."
        case .storageLimit: return "The recording reached its storage limit."
        case .noAudio: return "No audio samples were received."
        case .cancelled: return "Recording was cancelled."
        case .exportFailed(let reason): return "The recording could not be prepared for playback: \(reason)"
        }
    }
}

/// Starts hardware capture only in response to start(). Construction, observation,
/// file recovery, and tests never request permission or open an input device.
///
/// Each session owns a private UUID directory. CAF tracks retain their original
/// samples on one active-time timeline; pause intervals are removed. stop() closes
/// and synchronizes those tracks, then streams an M4A mix through AVFoundation.
/// Only a verified nonempty mix produces .finished. Export failures leave the
/// source tracks and recovery manifest in place. The caller owns retention after
/// importing result.url into its durable archive. cancel() removes only this
/// recorder's UUID directory, never the supplied parent directory.
@MainActor final class VoiceAudioRecorder: ObservableObject {
    enum State: Equatable { case idle, preparing, recording, paused, stopping, finished, failed }
    @Published private(set) var state: State = .idle
    @Published private(set) var result: VoiceAudioRecording?
    @Published private(set) var errorMessage: String?
    @Published private(set) var elapsedTime: TimeInterval = 0
    /// Timestamp input against the pause-aware audio clock, between UI ticks.
    var commentTime: TimeInterval { writer?.duration ?? elapsedTime }
    var isRecording: Bool { state == .recording }
    var startDate: Date? { writer?.startDate ?? result?.startDate }
    var recoverableDirectoryURL: URL? { ownedDirectory }

    @discardableResult func recover(in sessionDirectory: URL) async throws -> VoiceAudioRecording {
        guard [.idle, .finished, .failed].contains(state), !transitionInProgress, cancelTask == nil else { throw VoiceAudioRecorderError.busy }
        generation = UUID()
        let session = generation
        state = .stopping
        result = nil
        writer = nil
        ownedDirectory = nil
        errorMessage = nil
        let task = Task { @MainActor [weak self] () throws -> VoiceAudioRecording? in
            let recovered = try await VoiceAudioFileWriter.recover(in: sessionDirectory)
            guard let self else { return nil }
            try self.checkSession(session)
            self.ownedDirectory = recovered.directoryURL
            self.elapsedTime = recovered.duration
            self.result = recovered
            self.state = .finished
            return recovered
        }
        stopTask = task
        do {
            guard let recovered = try await task.value else { throw VoiceAudioRecorderError.cancelled }
            return recovered
        } catch {
            if generation == session { errorMessage = error.localizedDescription; state = .failed }
            throw error
        }
    }

    private let microphoneAccess: @MainActor () async -> Bool
    private let systemRoute: @MainActor (Bool) -> VoiceSystemAudioRoute
    private let makeSystemInput: @MainActor (VoiceAudioFileWriter) throws -> any VoiceSystemAudioInput

    init(microphoneAccess: @escaping @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
         systemRoute: @escaping @MainActor (Bool) -> VoiceSystemAudioRoute = VoiceSystemAudioRoute.current(enabled:),
         makeSystemInput: @escaping @MainActor (VoiceAudioFileWriter) throws -> any VoiceSystemAudioInput = { sink in
             if #available(macOS 14.2, *) { return VoiceSystemAudioTap(writer: sink) }
             throw VoiceAudioRecorderError.systemDevice
         }) {
        self.microphoneAccess = microphoneAccess
        self.systemRoute = systemRoute
        self.makeSystemInput = makeSystemInput
    }

    private var writer: VoiceAudioFileWriter?
    private var systemInput: (any VoiceSystemAudioInput)?
    private var stream: SCStream?
    private var streamOutput: VoiceAudioStreamOutput?
    private var microphone: AVAudioEngine?
    private var hasMicrophoneTap = false
    private var observers: [NSObjectProtocol] = []
    private var elapsedTimer: Timer?
    private var generation = UUID()
    private var transitionInProgress = false
    private var stopTask: Task<VoiceAudioRecording?, Error>?
    private var cancelTask: Task<Void, Never>?
    private var hardwareTransition: Task<Void, Error>?
    private var ownedDirectory: URL?

    func start(in directory: URL, includeMicrophone: Bool = true) async throws {
        var configuration = VoiceAudioRecordingConfiguration()
        configuration.captureMicrophone = includeMicrophone
        try await start(in: directory, configuration: configuration)
    }

    func start(in directory: URL, configuration: VoiceAudioRecordingConfiguration) async throws {
        guard [.idle, .finished, .failed].contains(state), !transitionInProgress, cancelTask == nil else {
            throw VoiceAudioRecorderError.busy
        }
        guard configuration.captureSystemAudio || configuration.captureMicrophone else {
            throw VoiceAudioRecorderError.noSource
        }
        guard configuration.maximumDuration.isFinite, configuration.maximumDuration > 0,
              configuration.maximumDuration <= 7_200, configuration.maximumBytes > 0,
              configuration.maximumBytes <= 2_147_483_648 else {
            throw VoiceAudioRecorderError.invalidAudio
        }
        generation = UUID()
        let session = generation
        state = .preparing
        errorMessage = nil
        result = nil
        elapsedTime = 0
        stopTask = nil
        writer = nil
        ownedDirectory = nil
        do {
            if configuration.captureMicrophone {
                let allowed = await microphoneAccess()
                try checkSession(session)
                guard allowed else { throw VoiceAudioRecorderError.microphonePermission }
            }
            var display: SCDisplay?
            let route = systemRoute(configuration.captureSystemAudio)
            if route == .screenKit {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try checkSession(session)
                guard let first = content.displays.first else { throw VoiceAudioRecorderError.noDisplay }
                display = first
            }
            let sink = try VoiceAudioFileWriter(parent: directory, configuration: configuration)
            ownedDirectory = sink.directory
            writer = sink
            sink.onFailure = { [weak self] error in
                Task { @MainActor [weak self] in await self?.interrupt(error.localizedDescription, session: session) }
            }
            if route == .audioTap {
                systemInput = try makeSystemInput(sink)
            }
            if let display {
                let output = VoiceAudioStreamOutput(writer: sink) { [weak self] error in
                    Task { @MainActor [weak self] in await self?.interrupt(error.localizedDescription, session: session) }
                }
                let configuration = SCStreamConfiguration()
                configuration.capturesAudio = true
                configuration.excludesCurrentProcessAudio = true
                configuration.sampleRate = 48_000
                configuration.channelCount = 2
                // No screen output is registered or persisted. Minimize the
                // framework's unused video surface while capturing audio.
                configuration.width = 2
                configuration.height = 2
                configuration.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
                configuration.queueDepth = 3
                configuration.showsCursor = false
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let capture = SCStream(filter: filter, configuration: configuration, delegate: output)
                try capture.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
                streamOutput = output
                stream = capture
            }
            if configuration.captureMicrophone {
                let engine = AVAudioEngine()
                let format = engine.inputNode.outputFormat(forBus: 0)
                guard format.channelCount > 0, format.channelCount <= 2, format.sampleRate > 0 else {
                    throw VoiceAudioRecorderError.noMicrophone
                }
                engine.inputNode.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, time in
                    let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : VoiceAudioFileWriter.hostTime
                    sink.append(buffer, source: .microphone, hostTime: host)
                }
                microphone = engine
                hasMicrophoneTap = true
                engine.prepare()
            }
            // Waiting in an OS consent dialog must not count as recorded time.
            if let systemInput { try await transition { try await systemInput.start() } }
            if let stream { try await transition { try await stream.startCapture() } }
            try checkSession(session)
            guard state == .preparing else { throw VoiceAudioRecorderError.cancelled }
            try microphone?.start()
            sink.begin()
            state = .recording
            observeInterruptions(session: session)
            startElapsedTimer(session: session, maximumDuration: configuration.maximumDuration)
        } catch {
            guard generation == session else { throw VoiceAudioRecorderError.cancelled }
            guard stopTask == nil else { throw VoiceAudioRecorderError.cancelled }
            await stopHardware()
            guard generation == session else { throw VoiceAudioRecorderError.cancelled }
            let error = VoiceSystemAudioRoute.recordingError(error)
            if let writer {
                _ = try? await writer.finish(interruption: error.localizedDescription)
                guard generation == session else { throw VoiceAudioRecorderError.cancelled }
                if writer.discardEmptySetup() { ownedDirectory = nil; self.writer = nil }
            }
            errorMessage = error.localizedDescription
            state = .failed
            throw error
        }
    }

    func pause() async throws {
        guard state == .recording, !transitionInProgress else { throw VoiceAudioRecorderError.busy }
        transitionInProgress = true
        defer { transitionInProgress = false }
        writer?.pause()
        microphone?.pause()
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        state = .paused
        do {
            if let systemInput { try await transition { try await systemInput.pause() } }
            if let stream { try await transition { try await stream.stopCapture() } }
        }
        catch {
            await interrupt(error.localizedDescription, session: generation)
            throw error
        }
        elapsedTime = writer?.duration ?? elapsedTime
    }

    func resume() async throws {
        guard state == .paused, !transitionInProgress else { throw VoiceAudioRecorderError.busy }
        transitionInProgress = true
        defer { transitionInProgress = false }
        let session = generation
        writer?.resume()
        do {
            if let systemInput { try await transition { try await systemInput.start() } }
            if let stream { try await transition { try await stream.startCapture() } }
            try checkSession(session)
            guard state == .paused else { throw VoiceAudioRecorderError.cancelled }
            try microphone?.start()
            state = .recording
            startElapsedTimer(session: session, maximumDuration: writer?.maximumDuration ?? 3_600)
        } catch {
            await interrupt(error.localizedDescription, session: session)
            throw error
        }
    }

    @discardableResult func stop() async throws -> VoiceAudioRecording? {
        try await finalize(interruption: nil)
    }

    func cancel() async {
        if let cancelTask { await cancelTask.value; return }
        state = .stopping
        generation = UUID()
        let previousWriter = writer, previousDirectory = ownedDirectory, previousStop = stopTask
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            previousStop?.cancel()
            await self.stopHardware()
            if let previousWriter { _ = try? await previousWriter.finish(interruption: "Cancelled") }
            if let previousStop { _ = try? await previousStop.value }
            if let previousDirectory { try? FileManager.default.removeItem(at: previousDirectory) }
            self.writer = nil
            self.ownedDirectory = nil
            self.stopTask = nil
            self.result = nil
            self.elapsedTime = 0
            self.errorMessage = nil
            self.state = .idle
        }
        cancelTask = task
        await task.value
        cancelTask = nil
    }

    private func checkSession(_ session: UUID) throws {
        guard generation == session, !Task.isCancelled else { throw VoiceAudioRecorderError.cancelled }
    }

    private func transition(_ action: @escaping @MainActor () async throws -> Void) async throws {
        let task = Task { @MainActor in try await action() }
        hardwareTransition = task
        defer { hardwareTransition = nil }
        try await task.value
    }

    private func interrupt(_ reason: String, session: UUID) async {
        guard generation == session, [.recording, .paused, .preparing].contains(state), writer != nil else { return }
        errorMessage = reason
        _ = try? await finalize(interruption: reason)
    }

    private func finalize(interruption: String?) async throws -> VoiceAudioRecording? {
        if let stopTask { return try await stopTask.value }
        guard let writer else {
            if state == .preparing { generation = UUID(); state = .idle }
            return result
        }
        let session = generation
        state = .stopping
        writer.pause()
        let task = Task { @MainActor [weak self] () throws -> VoiceAudioRecording? in
            guard let self else { return nil }
            await self.stopHardware()
            let tracks = try await writer.finish(interruption: interruption)
            try self.checkSession(session)
            let value = try await VoiceAudioFileWriter.mix(tracks)
            try self.checkSession(session)
            self.result = value
            self.elapsedTime = value.duration
            self.state = .finished
            return value
        }
        stopTask = task
        do { return try await task.value }
        catch {
            if generation == session {
                errorMessage = error.localizedDescription
                state = .failed
                try? writer.markFailure(error.localizedDescription)
            }
            throw error
        }
    }

    private func startElapsedTimer(session: UUID, maximumDuration: TimeInterval) {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == session, self.state == .recording else { return }
                self.elapsedTime = self.writer?.duration ?? 0
                if self.elapsedTime >= maximumDuration {
                    await self.interrupt(VoiceAudioRecorderError.durationLimit.localizedDescription, session: session)
                }
            }
        }
    }

    private func observeInterruptions(session: UUID) {
        let sleep = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.interrupt("Recording stopped because the Mac went to sleep.", session: session) }
            }
        observers.append(sleep)
        if let microphone {
            observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                object: microphone, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in await self?.interrupt("Recording stopped because the audio input changed.", session: session) }
                })
        }
    }

    private func stopHardware() async {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        if let hardwareTransition { _ = try? await hardwareTransition.value }
        microphone?.stop()
        if hasMicrophoneTap { microphone?.inputNode.removeTap(onBus: 0) }
        hasMicrophoneTap = false
        microphone = nil
        let input = systemInput
        systemInput = nil
        await input?.close()
        let capture = stream
        stream = nil
        try? await capture?.stopCapture()
        streamOutput = nil
    }
}

private final class VoiceAudioStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "com.dabin.voice.capture", qos: .userInitiated)
    let writer: VoiceAudioFileWriter
    let failure: (Error) -> Void
    init(writer: VoiceAudioFileWriter, failure: @escaping (Error) -> Void) {
        self.writer = writer
        self.failure = failure
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { failure(error) }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: basic) else {
            writer.fail(VoiceAudioRecorderError.invalidAudio)
            return
        }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        let bytesPerFrame = Int(basic.pointee.mBytesPerFrame) * (format.isInterleaved ? 1 : Int(format.channelCount))
        guard frames > 0, bytesPerFrame > 0, frames <= 1_048_576 / bytesPerFrame,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            writer.fail(VoiceAudioRecorderError.bufferLimit)
            return
        }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(buffer.frameLength), into: buffer.mutableAudioBufferList) == noErr else {
            writer.fail(VoiceAudioRecorderError.invalidAudio)
            return
        }
        writer.append(buffer, source: .system, hostTime: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
}

/// This non-UI writer also provides the synthetic-input seam used by engine QA.
/// The lock covers admission, the active-time clock and failure callbacks. All file I/O is on
/// one serial queue; at most eight <=1 MiB copied PCM blocks can be pending.
/// An injected queue is only a scheduling target, never the I/O owner itself.
final class VoiceAudioFileWriter: @unchecked Sendable {
    enum Source: String, Codable, Sendable { case system, microphone }
    struct Tracks: Sendable {
        let directory: URL
        let urls: [Source: URL]
        let duration: TimeInterval
        let startDate: Date
        let timeZone: String
        let interruption: String?
    }
    private struct Track {
        let url: URL
        let format: AVAudioFormat
        var file: AVAudioFile?
        var frames: AVAudioFramePosition = 0
        var lastStart: AVAudioFramePosition?
    }
    /// One producer-owned deep copy transfers to the serial file queue. The
    /// private buffer is never returned or shared with the producer; its only
    /// consumer is a synchronous, nonescaping write on that queue. AVFAudio's
    /// mutable buffer type itself is deliberately not declared Sendable.
    private final class OwnedPCMChunk: @unchecked Sendable {
        private let buffer: AVAudioPCMBuffer

        init?(copying source: AVAudioPCMBuffer) {
            guard source.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return nil }
            copy.frameLength = source.frameLength
            let from = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
            let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            guard from.count == to.count else { return nil }
            for index in from.indices {
                guard let input = from[index].mData, let output = to[index].mData,
                      from[index].mDataByteSize <= to[index].mDataByteSize else { return nil }
                memcpy(output, input, Int(from[index].mDataByteSize))
            }
            buffer = copy
        }

        func withBuffer(_ operation: (AVAudioPCMBuffer) throws -> Void) rethrows {
            try operation(buffer)
        }
    }
    let directory: URL
    let startDate = Date()
    let timeZone = TimeZone.current.identifier
    var onFailure: (@Sendable (Error) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return failureHandler }
        set { lock.lock(); failureHandler = newValue; lock.unlock() }
    }
    private let configuration: VoiceAudioRecordingConfiguration
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var failureHandler: (@Sendable (Error) -> Void)?
    private var started: TimeInterval?
    private var pausedAt: TimeInterval?
    private var pausedDuration: TimeInterval = 0
    private var segmentStarted: TimeInterval = 0
    private var accepting = false
    private var pending = 0
    private var firstFailure: Error?
    private var tracks: [Source: Track] = [:] // file queue only
    private var bytes: Int64 = 0 // file queue only
    private var finished: Tracks? // file queue only
    static var hostTime: TimeInterval { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
    var maximumDuration: TimeInterval { configuration.maximumDuration }
    var duration: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let started else { return 0 }
        return min(configuration.maximumDuration, max(0, (pausedAt ?? Self.hostTime) - started - pausedDuration))
    }

    init(parent: URL, configuration: VoiceAudioRecordingConfiguration = .init(),
         fileQueue: DispatchQueue? = nil) throws {
        guard configuration.maximumDuration.isFinite, configuration.maximumDuration > 0,
              configuration.maximumDuration <= 7_200, configuration.maximumBytes > 0,
              configuration.maximumBytes <= 2_147_483_648 else { throw VoiceAudioRecorderError.invalidAudio }
        self.configuration = configuration
        queue = DispatchQueue(label: "com.dabin.voice.files", qos: .utility, target: fileQueue)
        directory = parent.appendingPathComponent("Voice-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try manifest(status: "prepared", duration: 0, interruption: nil)
    }
    func begin(at time: TimeInterval = VoiceAudioFileWriter.hostTime) {
        lock.lock(); defer { lock.unlock() }
        guard started == nil else { return }
        started = time
        segmentStarted = time
        accepting = true
    }
    func pause(at time: TimeInterval = VoiceAudioFileWriter.hostTime) {
        lock.lock(); defer { lock.unlock() }
        guard started != nil, pausedAt == nil else { return }
        pausedAt = time
        accepting = false
    }
    func resume(at time: TimeInterval = VoiceAudioFileWriter.hostTime) {
        lock.lock(); defer { lock.unlock() }
        guard let pausedAt, firstFailure == nil else { return }
        pausedDuration += max(0, time - pausedAt)
        self.pausedAt = nil
        segmentStarted = time
        accepting = true
    }
    func fail(_ error: Error) {
        lock.lock()
        let first = firstFailure == nil
        if first { firstFailure = error; accepting = false; pausedAt = pausedAt ?? Self.hostTime }
        let callback = first ? failureHandler : nil
        lock.unlock()
        callback?(error)
    }
    func append(_ buffer: AVAudioPCMBuffer, source: Source, hostTime: TimeInterval) {
        lock.lock()
        guard accepting, let started, hostTime >= segmentStarted else { lock.unlock(); return }
        let offset = hostTime - started - pausedDuration
        guard offset >= 0, offset.isFinite else { lock.unlock(); return }
        let count = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList).reduce(0) { $0 + Int($1.mDataByteSize) }
        guard pending < 8, count <= 1_048_576 else { lock.unlock(); fail(VoiceAudioRecorderError.bufferLimit); return }
        guard offset + Double(buffer.frameLength) / buffer.format.sampleRate <= configuration.maximumDuration else {
            lock.unlock(); fail(VoiceAudioRecorderError.durationLimit); return
        }
        pending += 1
        guard let chunk = OwnedPCMChunk(copying: buffer) else {
            pending -= 1; lock.unlock()
            fail(VoiceAudioRecorderError.invalidAudio)
            return
        }
        queue.async { [self] in
            defer { lock.lock(); pending -= 1; lock.unlock() }
            do { try chunk.withBuffer { try write($0, source: source, offset: offset) } }
            catch { fail(error) }
        }
        lock.unlock()
    }
    /// Wait for the prefix admitted at this lock-linearization point without
    /// stopping capture, closing CAF handles or starting an export. A target
    /// queue's own fence cannot establish order on this private serial owner.
    func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            queue.async { continuation.resume() }
            lock.unlock()
        }
    }
    private func write(_ buffer: AVAudioPCMBuffer, source: Source, offset: TimeInterval) throws {
        guard finished == nil, buffer.format.channelCount > 0, buffer.format.channelCount <= 2,
              buffer.format.sampleRate > 0, buffer.format.sampleRate <= 192_000 else { throw VoiceAudioRecorderError.invalidAudio }
        if tracks[source] == nil {
            let url = directory.appendingPathComponent(source.rawValue + ".caf")
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: buffer.format.sampleRate,
                AVNumberOfChannelsKey: buffer.format.channelCount, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            let file = try AVAudioFile(forWriting: url, settings: settings,
                                      commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            tracks[source] = Track(url: url, format: buffer.format, file: file)
        }
        guard var track = tracks[source], track.format == buffer.format else { throw VoiceAudioRecorderError.invalidAudio }
        let target = AVAudioFramePosition((offset * track.format.sampleRate).rounded())
        // A device clock can run a few parts per million faster than host
        // time. Nudge a private copy by one frame as needed instead of treating
        // accumulated drift as a format change. Never replay out-of-order data.
        let tolerance = max(1, AVAudioFramePosition(track.format.sampleRate / 1_000))
        if let previous = track.lastStart {
            guard target > previous, track.frames - target <= 20 * tolerance else {
                throw VoiceAudioRecorderError.invalidAudio
            }
            if track.frames - target > tolerance, buffer.frameLength > 1 {
                buffer.frameLength -= 1
            }
        }
        track.lastStart = target
        try silence(until: max(track.frames, target), track: &track)
        try reserve(Int64(buffer.frameLength) * 2 * Int64(track.format.channelCount))
        try track.file?.write(from: buffer)
        track.frames += AVAudioFramePosition(buffer.frameLength)
        tracks[source] = track
    }
    private func reserve(_ amount: Int64) throws {
        guard amount >= 0, bytes <= configuration.maximumBytes - amount else { throw VoiceAudioRecorderError.storageLimit }
        bytes += amount
    }
    private func silence(until target: AVAudioFramePosition, track: inout Track) throws {
        guard target > track.frames else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: track.format, frameCapacity: 8_192) else { throw VoiceAudioRecorderError.invalidAudio }
        buffer.frameLength = buffer.frameCapacity
        for part in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            if let data = part.mData { memset(data, 0, Int(part.mDataByteSize)) }
        }
        while track.frames < target {
            buffer.frameLength = AVAudioFrameCount(min(8_192, target - track.frames))
            try reserve(Int64(buffer.frameLength) * 2 * Int64(track.format.channelCount))
            try track.file?.write(from: buffer)
            track.frames += AVAudioFramePosition(buffer.frameLength)
        }
    }
    func finish(interruption: String?) async throws -> Tracks {
        pause()
        let elapsed = duration
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    if let finished { continuation.resume(returning: finished); return }
                    var urls: [Source: URL] = [:]
                    var actualDuration: TimeInterval = 0
                    for source in Array(tracks.keys) {
                        guard var track = tracks[source] else { continue }
                        // Avoid filling a long trailing gap after an I/O failure.
                        lock.lock(); let failed = firstFailure != nil; lock.unlock()
                        if !failed {
                            do { try silence(until: AVAudioFramePosition((elapsed * track.format.sampleRate).rounded()), track: &track) }
                            catch { fail(error) }
                        }
                        track.file = nil
                        tracks[source] = track
                        // AVAudioFile's PCM converter can retain a final block.
                        // Reopen only after releasing the writer, so the length
                        // includes that flushed tail rather than its old header.
                        track.frames = try AVAudioFile(forReading: track.url).length
                        tracks[source] = track
                        let file = try FileHandle(forWritingTo: track.url)
                        try file.synchronize()
                        try file.close()
                        if track.frames > 0 { urls[source] = track.url }
                        actualDuration = max(actualDuration, Double(track.frames) / track.format.sampleRate)
                    }
                    lock.lock(); let reason = interruption ?? firstFailure?.localizedDescription; lock.unlock()
                    let value = Tracks(directory: directory, urls: urls, duration: actualDuration,
                                       startDate: startDate, timeZone: timeZone, interruption: reason)
                    try manifest(status: "tracks-finalized", duration: actualDuration, interruption: reason)
                    finished = value
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    /// Only after finish has drained writes. Never remove CAFs, partial samples
    /// or unknown files just because device setup failed.
    func discardEmptySetup() -> Bool {
        let manifest = directory.appendingPathComponent("recording.json")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              names == [manifest.lastPathComponent],
              let contents = try? Data(contentsOf: manifest) else { return false }
        do { try FileManager.default.removeItem(at: manifest) } catch { return false }
        if rmdir(directory.path) == 0 { return true }
        try? contents.write(to: manifest, options: .withoutOverwriting)
        return false
    }
    func markFailure(_ message: String) throws {
        try manifest(status: "recoverable-error", duration: duration, interruption: message)
    }
    private func manifest(status: String, duration: TimeInterval, interruption: String?) throws {
        let payload: [String: Any] = ["version": 1, "session": directory.lastPathComponent, "status": status, "startDate": ISO8601DateFormatter().string(from: startDate),
            "startTimeIntervalSinceReferenceDate": startDate.timeIntervalSinceReferenceDate,
            "timeZoneIdentifier": timeZone, "duration": duration, "systemAudioRequested": configuration.captureSystemAudio,
            "microphoneRequested": configuration.captureMicrophone, "excludedCurrentProcessAudio": true,
            "timeline": "Common active-time origin; paused intervals removed", "interruption": interruption ?? "",
            "sourceTrackEncoding": "16-bit signed PCM CAF at each source's native sample rate and channel count",
            "maximumDuration": configuration.maximumDuration, "maximumPCMBytes": configuration.maximumBytes]
        let url = directory.appendingPathComponent("recording.json")
        try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    /// Reads only this engine's fixed filenames. It neither records nor removes
    /// anything. A completed mix is reused; a damaged mix is preserved beside a
    /// newly named recovery export. Corrupt CAF input is reported, never skipped.
    static func recover(in directory: URL) async throws -> VoiceAudioRecording {
        let name = directory.lastPathComponent
        guard VoiceAudioRecording.isSessionDirectoryName(name),
              try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
              try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw VoiceAudioRecorderError.invalidAudio
        }
        let manifestURL = directory.appendingPathComponent("recording.json")
        try validateOwnedFile(manifestURL, maximumBytes: 65_536)
        guard let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any],
              manifest["version"] as? Int == 1, manifest["session"] as? String == name,
              let timeZone = manifest["timeZoneIdentifier"] as? String, TimeZone(identifier: timeZone) != nil else {
            throw VoiceAudioRecorderError.invalidAudio
        }
        // Date equality participates in import deduplication. An ISO8601 string
        // without fractional seconds cannot round-trip the original Date.
        let start: Date
        if let raw = manifest["startTimeIntervalSinceReferenceDate"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite else { throw VoiceAudioRecorderError.invalidAudio }
            start = Date(timeIntervalSinceReferenceDate: number.doubleValue)
        } else if let text = manifest["startDate"] as? String, let legacy = ISO8601DateFormatter().date(from: text) {
            start = legacy
        } else { throw VoiceAudioRecorderError.invalidAudio }
        let interruption = (manifest["interruption"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Recovered a recording that was not saved before the app stopped."
        if let fileName = manifest["playbackFile"] as? String,
           fileName == URL(fileURLWithPath: fileName).lastPathComponent, fileName.hasSuffix(".m4a") {
            let output = directory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: output.path) {
                try validateOwnedFile(output, maximumBytes: 2_147_483_648)
                if let seconds = try? await verifiedDuration(output) {
                    var originals: [Source: URL] = [:]
                    for source in [Source.system, .microphone] {
                        let url = directory.appendingPathComponent(source.rawValue + ".caf")
                        if (try? validateOwnedFile(url, maximumBytes: 2_147_483_648)) != nil { originals[source] = url }
                    }
                    return recording(Tracks(directory: directory, urls: originals, duration: seconds, startDate: start,
                                            timeZone: timeZone, interruption: interruption), output: output, duration: seconds)
                }
            }
        }
        var urls: [Source: URL] = [:]
        var duration: TimeInterval = 0
        var totalBytes: Int64 = 0
        for source in [Source.system, .microphone] {
            let url = directory.appendingPathComponent(source.rawValue + ".caf")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            try validateOwnedFile(url, maximumBytes: 2_147_483_648)
            totalBytes += Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard totalBytes <= 2_147_483_648 else { throw VoiceAudioRecorderError.storageLimit }
            let file = try AVAudioFile(forReading: url)
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            guard seconds.isFinite, seconds > 0, seconds <= 7_200,
                  file.processingFormat.channelCount > 0, file.processingFormat.channelCount <= 2 else {
                throw VoiceAudioRecorderError.invalidAudio
            }
            urls[source] = url
            duration = max(duration, seconds)
        }
        let tracks = Tracks(directory: directory, urls: urls, duration: duration, startDate: start,
                            timeZone: timeZone, interruption: interruption)
        return try await mix(tracks)
    }
    private static func validateOwnedFile(_ url: URL, maximumBytes: Int) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= maximumBytes else { throw VoiceAudioRecorderError.invalidAudio }
    }
    private static func verifiedDuration(_ url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard duration.isFinite, duration > 0, duration <= 7_200, size > 0,
              !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else {
            throw VoiceAudioRecorderError.exportFailed("The exported audio could not be verified.")
        }
        return duration
    }
    private static func recording(_ tracks: Tracks, output: URL, duration: TimeInterval) -> VoiceAudioRecording {
        VoiceAudioRecording(url: output, directoryURL: tracks.directory, systemAudioURL: tracks.urls[.system],
            microphoneAudioURL: tracks.urls[.microphone], manifestURL: tracks.directory.appendingPathComponent("recording.json"),
            duration: duration, startDate: tracks.startDate, timeZoneIdentifier: tracks.timeZone, interruption: tracks.interruption)
    }
    static func mix(_ tracks: Tracks) async throws -> VoiceAudioRecording {
        guard !tracks.urls.isEmpty, tracks.duration > 0 else { throw VoiceAudioRecorderError.noAudio }
        let composition = AVMutableComposition()
        var parameters: [AVAudioMixInputParameters] = []
        for source in [Source.system, .microphone] {
            guard let url = tracks.urls[source] else { continue }
            let asset = AVURLAsset(url: url)
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw VoiceAudioRecorderError.invalidAudio
            }
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audio, at: .zero)
            let volume = AVMutableAudioMixInputParameters(track: track)
            volume.setVolume(tracks.urls.count > 1 ? 0.5 : 1, at: .zero)
            parameters.append(volume)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw VoiceAudioRecorderError.exportFailed("Audio export is unavailable.")
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        exporter.audioMix = mix
        var output = tracks.directory.appendingPathComponent("Recording.m4a")
        if FileManager.default.fileExists(atPath: output.path) {
            output = tracks.directory.appendingPathComponent("Recording-recovered-\(UUID().uuidString).m4a")
        }
        try await withTaskCancellationHandler {
            if #available(macOS 15, *) {
                try await exporter.export(to: output, as: .m4a)
            } else {
                exporter.outputURL = output
                exporter.outputFileType = .m4a
                await withCheckedContinuation { continuation in exporter.exportAsynchronously { continuation.resume() } }
                guard exporter.status == .completed else { throw VoiceAudioRecorderError.exportFailed(exporter.error?.localizedDescription ?? "Export was interrupted.") }
            }
        } onCancel: { exporter.cancelExport() }
        try Task.checkCancellation()
        let duration = try await verifiedDuration(output)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        let handle = try FileHandle(forWritingTo: output)
        try handle.synchronize()
        try handle.close()
        let manifestURL = tracks.directory.appendingPathComponent("recording.json")
        var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] ?? [:]
        manifest["status"] = "finished"
        manifest["playbackFile"] = output.lastPathComponent
        manifest["duration"] = duration
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: manifestURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestURL.path)
        return recording(tracks, output: output, duration: duration)
    }
}
