import AppKit
import ImageIO
import QuartzCore
import SwiftUI

/// Each row in the Blender render is a complete gesture, with the same camera and foot position.
enum WalkthroughGesture: Int, CaseIterable {
    case greet, point, carry, remind, listen, celebrate, notebook
}

struct WalkthroughRobotCue: Equatable {
    let step: DaBinTutorialStep
    let beat: WalkthroughBeat
    let replay: Int

    /// The action reaches its subject; the final eight poses acknowledge the result.
    static let actionFrames = 0..<16
    static let reactionFrames = 16..<24

    var gesture: WalkthroughGesture {
        switch step {
        case .createProject: return beat == .before ? .greet : .point
        case .capture, .dragOut, .projects: return .carry
        case .captureActions, .today: return .remind
        case .followUp: return beat == .result ? .celebrate : .remind
        case .voice: return .listen
        case .remarkable: return .notebook
        case .finish: return .celebrate
        default: return .point
        }
    }

    var playback: (range: Range<Int>, duration: TimeInterval)? {
        switch beat {
        case .before where step == .createProject: return (Self.actionFrames, 0.62)
        case .before: return nil
        case .action: return (Self.actionFrames, 1.04)
        case .result: return (Self.reactionFrames, 0.56)
        }
    }

    var stillFrame: Int {
        switch beat {
        case .before: return step == .createProject ? Self.actionFrames.upperBound - 1 : 0
        case .action: return Self.actionFrames.upperBound - 1
        case .result: return Self.reactionFrames.upperBound - 1
        }
    }
}

@MainActor
private final class WalkthroughRobotAtlas {
    static let shared = WalkthroughRobotAtlas()
    static let frameCount = WalkthroughRobotCue.reactionFrames.upperBound
    private let image: CGImage?
    private var rows: [WalkthroughGesture: [CGImage]] = [:]

    private init() {
        guard let url = Bundle.main.url(forResource: "DaBinWalkthroughRobot", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              sheet.width % Self.frameCount == 0,
              sheet.height == sheet.width / Self.frameCount * WalkthroughGesture.allCases.count else {
            image = nil
            return
        }
        image = sheet
    }

    func frames(for gesture: WalkthroughGesture) -> [CGImage] {
        if let frames = rows[gesture] { return frames }
        guard let image else { return [] }
        let tile = image.width / Self.frameCount
        let frames = (0..<Self.frameCount).compactMap { index in
            image.cropping(to: CGRect(x: index * tile, y: gesture.rawValue * tile, width: tile, height: tile))
        }
        rows[gesture] = frames
        return frames
    }
}

/// Core Animation steps through a roughly one-second performance and then goes idle.
/// The overlay itself only updates at the three explanatory beats.
@MainActor
final class WalkthroughRobotCanvas: NSView {
    private let sprite = CALayer()
    private static let animationKey = "walkthrough.gesture"
    private var lastCue: WalkthroughRobotCue?
    private var wasReduced = false
    private var fallback: RobotCharacterView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        sprite.contentsGravity = .resizeAspect
        sprite.magnificationFilter = .linear
        sprite.minificationFilter = .trilinear
        layer?.addSublayer(sprite)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { return nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.bounds = CGRect(origin: .zero, size: bounds.size)
        sprite.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        fallback?.frame = bounds
    }

    func display(_ cue: WalkthroughRobotCue, reducedMotion: Bool, facingLeft: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        sprite.setAffineTransform(CGAffineTransform(scaleX: facingLeft ? -1 : 1, y: 1))
        guard lastCue != cue || wasReduced != reducedMotion else { return }
        lastCue = cue
        wasReduced = reducedMotion
        let frames = WalkthroughRobotAtlas.shared.frames(for: cue.gesture)
        guard frames.count == WalkthroughRobotAtlas.frameCount else {
            if fallback == nil {
                let character = RobotCharacterView(frame: bounds, reduceMotion: { true })
                character.configureQuietOrbit(true)
                character.send(.reveal(.top))
                character.setAccessibilityElement(false)
                addSubview(character)
                fallback = character
            }
            return
        }
        sprite.removeAnimation(forKey: Self.animationKey)
        let playback = reducedMotion ? nil : cue.playback
        let heldFrame = playback.map { $0.range.upperBound - 1 } ?? cue.stillFrame
        sprite.contents = frames[heldFrame]
        guard let playback else { return }
        let poses = Array(frames[playback.range])
        let sequence = CAKeyframeAnimation(keyPath: "contents")
        sequence.values = poses + [frames[heldFrame]]
        sequence.keyTimes = (0...poses.count).map { NSNumber(value: Double($0) / Double(poses.count)) }
        sequence.calculationMode = .discrete
        sequence.duration = playback.duration
        sprite.add(sequence, forKey: Self.animationKey)
    }

    func stop() {
        sprite.removeAnimation(forKey: Self.animationKey)
        fallback?.stopMotion()
    }
}

@MainActor
struct WalkthroughRobotView: NSViewRepresentable {
    let cue: WalkthroughRobotCue
    let reducedMotion: Bool
    let facingLeft: Bool

    func makeNSView(context: Context) -> WalkthroughRobotCanvas { WalkthroughRobotCanvas(frame: .zero) }

    func updateNSView(_ view: WalkthroughRobotCanvas, context: Context) {
        view.display(cue, reducedMotion: reducedMotion, facingLeft: facingLeft)
    }

    static func dismantleNSView(_ view: WalkthroughRobotCanvas, coordinator: ()) { view.stop() }
}
