import AVFoundation
import Combine
import SwiftUI

/// A symbolic audio cover. Cards never decode audio or suggest that these bars
/// are measured amplitudes; the duration and excerpt come from saved metadata.
struct VoiceCaptionThumbnail: View {
    let metadata: VoiceCaptionMetadata
    @Environment(\.daBinAccent) private var accent
    private var excerpt: String {
        let summary = metadata.meeting?.recapNeedsRefresh == true ? nil : metadata.meeting?.recap?.summary
        let text = summary.flatMap { $0.isEmpty ? nil : $0 } ?? metadata.searchableText
        return String(text.prefix(220)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var durationAndActions: String {
        guard metadata.meeting?.recapNeedsRefresh != true, let count = metadata.meeting?.recap?.followUps.count, count > 0
            else { return metadata.durationLabel }
        return metadata.durationLabel + (count == 1 ? " · 1 action" : " · \(count) actions")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 28, weight: .medium))
                    .foregroundStyle(accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(metadata.meeting == nil ? "Voice recording" : "Meeting").font(.system(size: 13, weight: .semibold))
                    Text(durationAndActions).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if !excerpt.isEmpty {
                Text(excerpt).font(.system(size: 12)).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(metadata.transcriptState == .transcribing ? "Transcribing on this Mac…" : "Saved audio")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("voice-caption-thumbnail")
    }
}

/// Lifetime fallback for the AVFoundation observations. The main-actor
/// controller owns all access; deinit also clears them if SwiftUI is discarded.
private final class VoicePlaybackResources {
    var player: AVPlayer?
    var progressObserver: Any?
    var itemObservation: NSKeyValueObservation?
    var playbackObservation: NSKeyValueObservation?
    var endObserver: NSObjectProtocol?

    func stopProgress() {
        if let progressObserver, let player { player.removeTimeObserver(progressObserver) }
        progressObserver = nil
    }

    func dispose() {
        stopProgress()
        itemObservation?.invalidate(); itemObservation = nil
        playbackObservation?.invalidate(); playbackObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    deinit { dispose() }
}

/// One selected original, loaded only after Play. No player lives in a card or
/// SwiftUI body, and paused views have no periodic progress callback.
@MainActor
final class VoiceCaptionPlaybackController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var playbackRequested = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var errorMessage: String?
    private let resources = VoicePlaybackResources()
    private var generation: UInt64 = 0
    private var captureID: UUID?
    private var loadedURL: URL?
    private var isSeeking = false
    var hasPreparedPlayer: Bool { resources.player != nil }
    var hasProgressObserver: Bool { resources.progressObserver != nil }

    func prepare(captureID: UUID, duration: Double) {
        guard self.captureID != captureID else { return }
        dispose()
        self.captureID = captureID
        self.duration = Self.boundedDuration(duration)
        position = 0
        errorMessage = nil
    }

    func play(from seconds: Double, resolveURL: () -> URL?) {
        seek(to: seconds)
        if !playbackRequested { togglePlayback(resolveURL: resolveURL) }
    }

    func togglePlayback(resolveURL: () -> URL?) {
        if playbackRequested { pause(); return }
        guard let url = resolveURL(), url.isFileURL,
              (try? OriginalFileStorage.validateRegularFile(url)) != nil,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey]), (values.fileSize ?? 0) > 0 else {
            fail("This recording is no longer available. Restore the original file or choose another recording.")
            return
        }
        errorMessage = nil
        if resources.player == nil || loadedURL != url { load(url) }
        guard let player = resources.player else { return }
        playbackRequested = true
        isLoading = player.currentItem?.status != .readyToPlay
        if duration > 0 && position >= duration - 0.05 { seek(to: 0) }
        else if position > 0 { seek(to: position) }
        player.play()
    }

    func pause() {
        playbackRequested = false
        isPlaying = false
        isLoading = false
        resources.stopProgress()
        resources.player?.pause()
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        position = min(max(0, seconds), duration)
        guard let player = resources.player else { return }
        player.currentItem?.cancelPendingSeeks()
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setSeeking(_ editing: Bool) {
        isSeeking = editing
        if editing { resources.stopProgress() }
        else { updateProgressObservation() }
    }

    func dispose() {
        generation &+= 1
        resources.dispose()
        loadedURL = nil
        captureID = nil
        playbackRequested = false
        isPlaying = false
        isLoading = false
        isSeeking = false
    }

    private func load(_ url: URL) {
        generation &+= 1
        resources.dispose()
        loadedURL = url
        let request = generation
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = false
        resources.player = player
        resources.itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status.rawValue
            let measuredDuration = item.duration.seconds
            Task { @MainActor [weak self] in
                guard let self, self.generation == request else { return }
                switch AVPlayerItem.Status(rawValue: status) {
                case .failed:
                    self.fail("This recording could not be played. The saved original has not been changed.")
                case .readyToPlay:
                    if measuredDuration.isFinite && measuredDuration > 0 { self.duration = Self.boundedDuration(measuredDuration) }
                    self.isLoading = self.playbackRequested && self.resources.player?.timeControlStatus != .playing
                default: break
                }
            }
        }
        resources.playbackObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus.rawValue
            Task { @MainActor [weak self] in
                guard let self, self.generation == request,
                      self.resources.player?.timeControlStatus.rawValue == status else { return }
                self.isPlaying = self.playbackRequested && status == AVPlayer.TimeControlStatus.playing.rawValue
                self.isLoading = self.playbackRequested && status == AVPlayer.TimeControlStatus.waitingToPlayAtSpecifiedRate.rawValue
                self.updateProgressObservation()
            }
        }
        resources.endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == request else { return }
                    self.pause()
                    self.position = self.duration
                }
            }
    }

    private func updateProgressObservation() {
        guard isPlaying, !isSeeking, let player = resources.player else { resources.stopProgress(); return }
        guard resources.progressObserver == nil else { return }
        let request = generation
        resources.progressObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main) { [weak self] time in
                let seconds = time.seconds
                Task { @MainActor [weak self] in
                    guard let self, self.generation == request, self.isPlaying, !self.isSeeking, seconds.isFinite else { return }
                    self.position = min(max(0, seconds), self.duration)
                }
            }
    }

    private func fail(_ message: String) {
        dispose()
        errorMessage = message
    }

    private static func boundedDuration(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(0, seconds), 86_400) : 0
    }
}

/// Retain one player across transcript, recap and inspector navigation. Only
/// the transport and the visible speaking indicators observe its running clock.
@MainActor
final class VoicePlaybackSession: ObservableObject {
    lazy var player = VoiceCaptionPlaybackController()
}

@MainActor
struct VoiceCaptionPlaybackView: View {
    @ObservedObject var store: CaptureStore
    let capture: Capture
    @StateObject private var playback: VoiceCaptionPlaybackController
    @Environment(\.daBinAccent) private var accent

    private let compact: Bool

    init(store: CaptureStore, capture: Capture, playback: VoiceCaptionPlaybackController? = nil,
         compact: Bool = false) {
        self.compact = compact
        self.store = store
        self.capture = capture
        _playback = StateObject(wrappedValue: playback ?? VoiceCaptionPlaybackController())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 12) {
            if !compact {
                HStack(spacing: 10) {
                    Image(systemName: "waveform").foregroundStyle(accent).accessibilityHidden(true)
                    Text("Voice recording").font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 8)
                    Text(capture.voiceMetadata?.durationLabel ?? "0:00")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                Button {
                    playback.togglePlayback { store.managedURL(for: capture) }
                } label: {
                    Image(systemName: playback.playbackRequested ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .background(compact ? Palette.bubbleTab : accent.opacity(0.12), in: Circle())
                .foregroundStyle(compact ? Palette.bubbleTabLabel : accent)
                .accessibilityLabel(playback.playbackRequested ? "Pause recording playback" : "Play recording")
                .accessibilityIdentifier("voice-playback-toggle")
                VStack(spacing: compact ? 1 : 4) {
                    Slider(value: Binding(get: { playback.position }, set: { playback.seek(to: $0) }),
                           in: 0...max(0.001, playback.duration), onEditingChanged: playback.setSeeking)
                        .disabled(playback.duration <= 0)
                        .tint(accent)
                        .accessibilityLabel("Recording playback position")
                        .accessibilityValue(VoiceCaptionMetadata.clock(playback.position))
                        .accessibilityIdentifier("voice-playback-position")
                    HStack {
                        Text(VoiceCaptionMetadata.clock(playback.position)).fixedSize()
                        Spacer(minLength: 4)
                        if compact {
                            Text(captureReceiptText(capture, includeWeekday: false))
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                        }
                        Text(VoiceCaptionMetadata.clock(playback.duration)).fixedSize()
                    }
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            if playback.isLoading {
                Text("Opening recording…").font(.system(size: 11)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("voice-playback-loading")
            }
            if let error = playback.errorMessage {
                Text(error).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("voice-playback-error")
            }
        }
        .padding(.horizontal, compact ? 11 : 14).padding(.vertical, compact ? 8 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(compact ? 0.1 : 0.06), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            if compact { RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.18)).allowsHitTesting(false) }
        }
        .onAppear { prepare() }
        .onChange(of: capture.id) { _, _ in prepare() }
        .onDisappear { playback.dispose() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice-caption-playback")
    }

    private func prepare() { playback.prepare(captureID: capture.id, duration: capture.voiceMetadata?.duration ?? 0) }
}
