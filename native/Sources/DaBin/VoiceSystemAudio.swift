import AVFoundation
import CoreAudio
import ScreenCaptureKit

/// A negative screen preflight says nothing about audio-only consent. Reuse an
/// existing screen grant, otherwise ask macOS for the narrower audio permission.
enum VoiceSystemAudioRoute: Equatable {
    case disabled, audioTap, screenKit

    static func resolve(enabled: Bool, supportsTap: Bool, screenGranted: () -> Bool) -> Self {
        guard enabled else { return .disabled }
        return supportsTap && !screenGranted() ? .audioTap : .screenKit
    }

    static func current(enabled: Bool) -> Self {
        if #available(macOS 14.2, *) {
            return resolve(enabled: enabled, supportsTap: true, screenGranted: CGPreflightScreenCaptureAccess)
        }
        return enabled ? .screenKit : .disabled
    }

    static func recordingError(_ error: Error) -> Error {
        let failure = error as NSError
        guard failure.domain == SCStreamErrorDomain else { return error }
        switch failure.code {
        case SCStreamError.Code.userDeclined.rawValue: return VoiceAudioRecorderError.systemPermission
        case SCStreamError.Code.noDisplayList.rawValue, SCStreamError.Code.noCaptureSource.rawValue:
            return VoiceAudioRecorderError.noDisplay
        default: return error
        }
    }
}

/// Each recording owns one private, non-muting tap. Control calls are serialized
/// off the UI thread since the first device start can wait for macOS consent.
protocol VoiceSystemAudioInput: Sendable {
    func start() async throws
    func pause() async throws
    func close() async
}

@available(macOS 14.2, *)
actor VoiceSystemAudioTap: VoiceSystemAudioInput {
    private let writer: VoiceAudioFileWriter
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var running = false
    private let queue = DispatchQueue(label: "com.dabin.voice.mac-audio", qos: .userInitiated)

    init(writer: VoiceAudioFileWriter) { self.writer = writer }

    func start() throws {
        guard !running else { return }
        do {
            if callback == nil { try prepare() }
            guard let callback else { throw VoiceAudioRecorderError.invalidAudio }
            try Self.check(AudioDeviceStart(device, callback))
            running = true
        } catch {
            close()
            throw error
        }
    }

    func pause() throws {
        guard running, let callback else { return }
        try Self.check(AudioDeviceStop(device, callback))
        running = false
    }

    func close() {
        if let callback {
            if running { AudioDeviceStop(device, callback) }
            AudioDeviceDestroyIOProcID(device, callback)
        }
        callback = nil
        running = false
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = kAudioObjectUnknown
        tap = kAudioObjectUnknown
    }

    private func prepare() throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = getpid()
        var source = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try Self.check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &source))
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: source == kAudioObjectUnknown ? [] : [source])
        if #available(macOS 26, *), let identifier = Bundle.main.bundleIdentifier {
            description.bundleIDs = [identifier]
        } else if source == kAudioObjectUnknown {
            throw VoiceAudioRecorderError.systemDevice
        }
        description.name = "DaBin Mac audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(description, &tap))
        var stream = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        address.mSelector = kAudioTapPropertyFormat
        try Self.check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &stream))
        guard let format = AVAudioFormat(streamDescription: &stream), format.sampleRate > 0,
              format.channelCount == 2 else { throw VoiceAudioRecorderError.invalidAudio }

        let properties: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DaBin Mac audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                kAudioSubTapDriftCompensationKey: true]]
        ]
        try Self.check(AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device))
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, queue, Self.receive(format, writer)))
    }

    // The HAL owns this memory only for the duration of the callback. The
    // existing bounded writer copies it synchronously before returning.
    static func receive(_ format: AVAudioFormat, _ writer: VoiceAudioFileWriter) -> AudioDeviceIOBlock {
        { _, input, time, _, _ in
            guard input.pointee.mNumberBuffers > 0, input.pointee.mBuffers.mDataByteSize > 0 else { return }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else {
                writer.fail(VoiceAudioRecorderError.invalidAudio)
                return
            }
            buffer.frameLength = buffer.frameCapacity
            let stamp = time.pointee
            let host = stamp.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: stamp.mHostTime)
                : VoiceAudioFileWriter.hostTime
            writer.append(buffer, source: .system, hostTime: host)
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status != noErr else { return }
        if status == kAudioDevicePermissionsError || status == -54 { throw VoiceAudioRecorderError.systemPermission }
        throw VoiceAudioRecorderError.systemDevice
    }
}
