import CoreGraphics
import Foundation

/// The Blender performance is sampled in points relative to the resting head.
struct IslandReminderPose {
    static let duration: TimeInterval = 7.32
    let body, dial, leftHand, rightHand, gaze: CGPoint
    let dialTilt, rattle, headTilt, blink, kick: CGFloat

    private struct Key {
        let time: Double
        let dial, body: CGPoint
        let angle: CGFloat

        init(_ time: Double, _ x: CGFloat, _ y: CGFloat, _ angle: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
            self.time = time
            dial = CGPoint(x: x, y: y)
            body = CGPoint(x: dx, y: dy)
            self.angle = angle
        }
    }

    private static let keys = [
        Key(0, 25, 28, 9, 0, 0),        Key(0.64, 25, 28, 9, 0, 0),
        Key(1.00, 19, 15, -12, 2, -2),  Key(1.26, 22, 9, 6, 4, -1),
        Key(1.62, 20, 11, 10, 3, -2),   Key(2.12, 19, 13, -12, 2, -3),
        Key(2.40, 22, 19, 13, 3, 2),    Key(2.72, 24, 28, 21, 2, 5),
        Key(2.92, 22, 15, -16, 0, -1),  Key(3.84, -31, 13, 58, -3, -1),
        Key(4.04, -25, 27, 20, -4, 6),  Key(4.26, -17, 23, -10, -3, 3),
        Key(4.62, -12, 24, -5, -2, 0),  Key(5.14, -12, 23, -4, -1, 0),
        Key(5.55, -20, 20, -13, -1, 0), Key(6.02, -21, 18, -9, -1, 0),
        Key(6.38, -18, 13, -14, 0, -2), Key(6.80, -12, 24, -4, 0, 0),
        Key(duration, -15, 24, -5, 0, 0)
    ]

    private static func ease(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    init(age: TimeInterval, reducedMotion: Bool) {
        let t = reducedMotion ? 6.8 : min(max(0, age), Self.duration)
        let keys = Self.keys
        let i = keys.firstIndex { $0.time >= t && $0.time > 0 } ?? keys.count - 1
        let from = keys[i - 1], to = keys[i]
        let phase = Self.ease((t - from.time) / (to.time - from.time))
        var clock = from.dial.mixed(with: to.dial, by: phase)
        var torso = from.body.mixed(with: to.body, by: phase)
        var angle = from.angle + (to.angle - from.angle) * phase

        let release = 2.92, catchTime = 3.84
        let flight = min(max((t - release) / (catchTime - release), 0), 1)
        let flying = t > release && t < catchTime
        if flying {
            clock.x = 22 - 53 * (1 - pow(1 - flight, 1.75))
            clock.y = 15 - 2 * flight - 108 * flight * (1 - flight)
            angle = -16 + 74 * flight
            // Preserve velocity at release and catch while dipping under the clock.
            torso = CGPoint(x: -3 * Self.ease(flight), y: -1 - 2 * sin(.pi * flight))
        }
        let initialRing = max(0, 1 - abs(t - 1.69) / 0.58) * sin(t * 48)
        let finalTap = max(0, 1 - abs(t - 5.86) / 0.28) * sin((t - 5.86) * 43)
        rattle = reducedMotion ? 0 : initialRing + finalTap
        angle += rattle * 7
        clock.x += rattle * 0.8
        body = torso
        dial = clock
        dialTilt = angle
        let look = CGPoint(x: min(1, max(-1, (clock.x - torso.x) / 23)),
                           y: min(1, max(-1, (clock.y - torso.y) / 22)))
        gaze = look
        headTilt = reducedMotion ? 0 : look.x * 6 + sin(.pi * flight) * 7
        blink = reducedMotion ? 1 : 1 - 0.82 * max(0, 1 - abs(t - 4.023) / 0.11)
        kick = reducedMotion ? 0 : sin(t * 11) * (flying ? 23 : abs(rattle) * 7)

        func grip(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let a = angle * .pi / 180
            return clock.offsetBy(x: x * cos(a) - y * sin(a), y: x * sin(a) + y * cos(a))
        }
        var left = grip(-12, 2), right = grip(12, 3)
        if !reducedMotion {
            switch t {
            case ..<release:
                left = torso.offsetBy(x: -19, y: 9).mixed(with: torso.offsetBy(x: -23, y: 1),
                                                          by: Self.ease((t - 2.22) / 0.7))
                right = grip(-8, 8)
            case release..<catchTime:
                left = torso.offsetBy(x: -23, y: 1).mixed(with: torso.offsetBy(x: -40, y: 12), by: Self.ease(flight))
                right = torso.offsetBy(x: 23, y: 0).mixed(with: torso.offsetBy(x: -17, y: 17), by: Self.ease((flight - 0.18) / 0.82))
            case catchTime..<4.25:
                let settle = Self.ease((t - catchTime) / 0.41)
                left = torso.offsetBy(x: -40, y: 12).mixed(with: left, by: settle)
                right = torso.offsetBy(x: -17, y: 17).mixed(with: right, by: settle)
            case 5.26..<6.72:
                let taps = [(5.26, 0.0), (5.52, 0.35), (5.79, 1.0), (5.90, 0.86), (6.03, 1.0), (6.18, 0.50), (6.72, 0.0)]
                let end = taps.firstIndex { $0.0 > t } ?? taps.count - 1
                let a = taps[end - 1], b = taps[end]
                let reach = a.1 + (b.1 - a.1) * Self.ease((t - a.0) / (b.0 - a.0))
                right = right.mixed(with: grip(8, -14), by: reach)
            default: break
            }
        }
        leftHand = left
        rightHand = right
    }
}

extension CGPoint {
    fileprivate func mixed(with other: CGPoint, by t: CGFloat) -> CGPoint {
        CGPoint(x: x + (other.x - x) * t, y: y + (other.y - y) * t)
    }
    fileprivate func offsetBy(x dx: CGFloat, y dy: CGFloat) -> CGPoint {
        CGPoint(x: x + dx, y: y + dy)
    }
}
