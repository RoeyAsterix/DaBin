import AppKit
import QuartzCore

/// Runs the island performance once. Input and drawing use the same pose;
/// there is no frame timer while a reminder waits to be acknowledged.
@MainActor
final class IslandReminderScene: NSView {
    private let artwork = IslandReminderArtworkView(frame: .zero)
    private var timer: Timer?
    private var started: TimeInterval = 0
    private var returnStart: CGPoint = .zero
    private var startingSignOpacity: CGFloat = 0
    private var home = CGPoint(x: 264, y: 171)
    private enum Phase { case hidden, playing, holding, returning(reducedMotion: Bool) }
    private var phase: Phase = .hidden
    var onPoseChange: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        addSubview(artwork)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var robotFrame: CGRect { convert(artwork.robotBounds, from: artwork) }
    var clockFrame: CGRect { convert(artwork.clockBounds, from: artwork) }
    var signFrame: CGRect { convert(artwork.signBounds, from: artwork) }

    func isInteractive(at point: CGPoint) -> Bool {
        bounds.contains(point) && artwork.containsActor(at: artwork.convert(point, from: self))
    }

    var isEntering: Bool {
        if case .playing = phase { return elapsed < TaskTimerRobotView.entryDuration }
        return false
    }
    var isPlaying: Bool {
        if case .playing = phase { return timer != nil }
        return false
    }
    var isReturning: Bool {
        if case .returning(let reduced) = phase { return !reduced && timer != nil }
        return false
    }

    func setHome(_ point: CGPoint) { home = point }
    func setSign(title: String, detail: String?, recordingProject: String?) {
        artwork.setSign(title: title, detail: detail, recordingProject: recordingProject)
    }

    func show(reducedMotion: Bool, animateEntrance: Bool) {
        stop()
        isHidden = false
        alphaValue = 1
        artwork.frame = bounds
        guard !reducedMotion, animateEntrance else {
            phase = .holding
            artwork.display(age: IslandReminderPose.duration, reducedMotion: reducedMotion)
            artwork.signOpacity = 1
            return
        }
        phase = .playing
        started = CACurrentMediaTime()
        step()
        startFrames()
    }

    func beginReturn(reducedMotion: Bool) {
        stop()
        returnStart = artwork.frame.origin
        startingSignOpacity = artwork.signOpacity
        phase = .returning(reducedMotion: reducedMotion)
        started = CACurrentMediaTime()
        step()
        startFrames()
    }

    func freeze() {
        stop()
        phase = .holding
    }

    func reset() {
        stop()
        phase = .hidden
        isHidden = true
        alphaValue = 1
    }

    private var elapsed: TimeInterval { max(0, CACurrentMediaTime() - started) }

    // The sign is passive throughout. Only the physical bounds of the robot and clock move.
    private func step() {
        let age = elapsed
        let origin = CGPoint(x: home.x - bounds.midX, y: home.y - (bounds.maxY - 33))
        switch phase {
        case .playing:
            let entry = ease(age / TaskTimerRobotView.entryDuration)
            artwork.setFrameOrigin(CGPoint(x: origin.x * (1 - entry),
                                           y: origin.y * (1 - entry) + sin(.pi * entry) * 13))
            artwork.display(age: min(age, IslandReminderPose.duration), reducedMotion: false)
            artwork.signOpacity = ease((age - 0.70) / 0.21)
            if age >= IslandReminderPose.duration { freeze() }
        case .returning(let reducedMotion):
            let progress = ease(age / (reducedMotion ? 0.14 : TaskTimerRobotView.returnDuration))
            if !reducedMotion {
                artwork.setFrameOrigin(CGPoint(x: returnStart.x + (origin.x - returnStart.x) * progress,
                                               y: returnStart.y + (origin.y - returnStart.y) * progress))
                artwork.signOpacity = startingSignOpacity * (1 - progress)
            }
            alphaValue = reducedMotion ? 1 - progress : 1 - ease((progress - 0.82) / 0.18)
            if progress >= 1 { stop() }
        case .holding, .hidden:
            return
        }
        onPoseChange?()
    }

    private func ease(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private func startFrames() {
        let next = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.step()
            }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}
