import AppKit
import ImageIO

/// Cropped Blender renders, packed at more than 3× the island’s on-screen resolution.
enum IslandReminderSprite: CaseIterable, Sendable {
    case clockBody
    case headBare
    case torso
    case clockLeft
    case clockRight
    case leftForearm
    case leftUpper
    case striker
    case rightForearm
    case leftShoulder
    case rightShoulder
    case leftHand
    case rightHand
    case leftEye
    case rightEye
    case leftElbow
    case rightElbow
    case leftFoot
    case rightFoot
    case leftWrist
    case rightWrist
    case rightUpper

    var registration: (crop: CGRect, placement: CGRect) {
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: width, height: height)
        }
        switch self {
        case .clockBody: return (rect(0, 0, 111, 139), rect(97.2, 60.75, 345.6, 433.35))
        case .headBare: return (rect(113, 0, 116, 83), rect(138, 55, 362, 260.751))
        case .torso: return (rect(0, 141, 78, 52), rect(197, 267, 245, 161.477))
        case .clockLeft: return (rect(80, 141, 39, 44), rect(87.75, 47.25, 122.85, 136.35))
        case .clockRight: return (rect(121, 141, 39, 43), rect(329.4, 51.3, 121.5, 135))
        case .leftForearm: return (rect(162, 141, 10, 34), rect(120, 78, 30, 106))
        case .leftUpper: return (rect(174, 141, 21, 27), rect(124, 180, 66, 85))
        case .striker: return (rect(197, 141, 20, 25), rect(236.25, 68.85, 63.45, 78.3))
        case .rightForearm: return (rect(219, 141, 10, 24), rect(517, 277, 31, 74))
        case .leftShoulder: return (rect(231, 141, 20, 20), rect(149, 230, 63, 63))
        case .rightShoulder: return (rect(0, 195, 20, 20), rect(433, 242, 62, 63))
        case .leftHand: return (rect(22, 195, 25, 19), rect(95, 59, 79, 58))
        case .rightHand: return (rect(49, 195, 25, 19), rect(489, 332, 77, 58))
        case .leftEye: return (rect(76, 195, 15, 18), rect(217, 182, 47, 55.2941))
        case .rightEye: return (rect(93, 195, 15, 18), rect(350, 187, 47, 55.2941))
        case .leftElbow: return (rect(110, 195, 16, 16), rect(107, 159, 51, 51))
        case .rightElbow: return (rect(128, 195, 16, 16), rect(510, 252, 51, 51))
        case .leftFoot: return (rect(146, 195, 25, 14), rect(211, 394, 78, 44.5714))
        case .rightFoot: return (rect(173, 195, 25, 14), rect(350, 399, 78, 44.5714))
        case .leftWrist: return (rect(200, 195, 13, 13), rect(117, 56, 42, 41))
        case .rightWrist: return (rect(215, 195, 13, 13), rect(509, 330, 41, 41))
        case .rightUpper: return (rect(230, 195, 23, 10), rect(464, 259, 73, 32))
        }
    }
}

/// The atlas is decoded once and shared across reminder windows.
final class IslandReminderAtlas: Sendable {
    static let bundled = IslandReminderAtlas(url: Bundle.main.url(forResource: "DaBinIslandReminder", withExtension: "png"))
    private let parts: [IslandReminderSprite: CGImage]

    init(url: URL?) {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let atlas = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            parts = [:]
            return
        }
        parts = Dictionary(uniqueKeysWithValues: IslandReminderSprite.allCases.compactMap { sprite in
            atlas.cropping(to: sprite.registration.crop).map { (sprite, $0) }
        })
    }

    func draw(_ sprite: IslandReminderSprite, in context: CGContext) {
        guard let image = parts[sprite] else { return }
        let rect = sprite.registration.placement
        context.saveGState()
        // CGImage rows are top-to-bottom; the surrounding NSView context is flipped.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }
}
