import AppKit
import QuartzCore

/// Manual receipts use a decorative silhouette. Nothing from the dropped
/// item's name, text or thumbnail enters the character layer tree.
enum RobotReceiptContent: Hashable {
    case caption, file
}

enum RobotReceiptReaction: CaseIterable {
    case captionToss, captionShuffle, fileHug, fileBalance

    static func next(for content: RobotReceiptContent, previous: Self?) -> Self {
        switch content {
        case .caption: return previous == .captionToss ? .captionShuffle : .captionToss
        case .file: return previous == .fileHug ? .fileBalance : .fileHug
        }
    }

    var content: RobotReceiptContent {
        switch self {
        case .captionToss, .captionShuffle: return .caption
        case .fileHug, .fileBalance: return .file
        }
    }

    var duration: TimeInterval {
        switch self {
        case .captionToss: return 1.03
        case .captionShuffle: return 1.12
        case .fileHug: return 1.08
        case .fileBalance: return 1.18
        }
    }

    /// Positions are in the existing 64 × 78 character canvas. The token's
    /// home is the chest. The figure and its clickable stage never resize.
    var beats: [RobotReceiptBeat] {
        switch self {
        case .captionToss:
            // Gather the bubble, flick it up past the visor, catch and grin.
            return [.start,
                .init(0.15, lift: 1, stretch: 0.95, head: 5, arms: (12, 30), token: (15, -3), turn: -12),
                .init(0.34, lift: -3, head: -8, arms: (22, 75), toe: -9, token: (12, -15), turn: 16),
                .init(0.48, lift: -2, head: -7, arms: (12, 49), eyes: 1.08, token: (13, -39), turn: -16),
                .init(0.65, lift: 1.5, stretch: 0.94, head: 4, arms: (94, 57), token: (10, -3), turn: 7),
                .init(0.81, lift: -1, head: -5, arms: (123, 66), eyes: 0.3, token: (2, -2)), .finish]
        case .captionShuffle:
            // Tap the note from palm to palm, with the feet marking each beat.
            return [.start,
                .init(0.16, lean: -4, head: -5, arms: (11, 12), toe: 9, token: (-17, -36), turn: -13),
                .init(0.31, lift: -2, head: 2, arms: (30, 25), token: (-1, -40), turn: 6),
                .init(0.48, lean: 5, head: 6, arms: (16, 30), toe: -10, token: (17, -5), turn: 16),
                .init(0.63, lift: -2, head: -2, arms: (21, 69), token: (2, -37), turn: -4),
                .init(0.77, lean: -3, head: -5, arms: (12, 21), toe: 7, token: (-17, -35), turn: -12),
                .init(0.88, head: 3, arms: (95, 51), eyes: 0.32, token: (-4, -9)), .finish]
        case .fileHug:
            // Take the page with both hands, squeeze it, then rock once.
            return [.start,
                .init(0.15, lean: 4, head: 8, arms: (26, 22), token: (17, -6), turn: 18),
                .init(0.32, lift: 1.5, stretch: 0.96, head: 4, arms: (102, 57), token: (2, -3), turn: 3),
                .init(0.47, lift: -1, stretch: 0.97, head: -7, arms: (126, 72), eyes: 0.26, token: (-1, -3), turn: -7),
                .init(0.69, lean: 4, head: 8, arms: (130, 69), toe: -6, eyes: 0.28, token: (1, -2), turn: 7),
                .init(0.84, lean: -2, head: -4, arms: (110, 56), eyes: 0.38, token: (0, 0)), .finish]
        case .fileBalance:
            // Balance a tilted file on one palm, steady it and take a bow.
            return [.start,
                .init(0.14, lift: 1, head: -4, arms: (45, 17), token: (-11, -26), turn: -15),
                .init(0.31, lift: -1, lean: -5, head: -7, arms: (10, 14), toe: 8, token: (-17, -39), turn: -22),
                .init(0.47, lean: 4, head: 8, arms: (25, 28), toe: -7, token: (-12, -37), turn: 23),
                .init(0.60, head: -5, arms: (12, 19), token: (-16, -38), turn: -8),
                .init(0.75, lift: 2, stretch: 0.94, head: 9, arms: (91, 45), eyes: 0.32, token: (-6, -13), turn: -2),
                .init(0.88, lift: -1, head: -4, arms: (121, 63), eyes: 0.36, token: (0, -2)), .finish]
        }
    }
}

struct RobotReceiptBeat {
    let time: Double
    let body: RobotPartTransform
    let head: CGFloat
    let arms: (left: CGFloat, right: CGFloat)
    let toe: CGFloat
    let eyes: CGFloat
    let token: RobotPartTransform

    static let start = Self(0, eyes: 0.78)
    static let finish = Self(1, eyes: 0.30)

    init(_ time: Double, lift: CGFloat = 0, lean: CGFloat = 0, stretch: CGFloat = 1,
         head: CGFloat = 0, arms: (CGFloat, CGFloat) = (0, 0), toe: CGFloat = 0,
         eyes: CGFloat = 0.85, token: (CGFloat, CGFloat) = (0, 0), turn: CGFloat = 0) {
        self.time = time
        body = RobotPartTransform(translation: CGPoint(x: 0, y: lift), scaleX: 2 - stretch,
                                  scaleY: stretch, rotationDegrees: lean)
        self.head = head
        self.arms = arms
        self.toe = toe
        self.eyes = eyes
        self.token = RobotPartTransform(translation: CGPoint(x: token.0, y: token.1), rotationDegrees: turn)
    }
}

/// A single decorative prop is reused between saves. Stage and accessibility
/// targets belong to RobotView, never to the animated token.
final class RobotReceiptTokenLayer: CAShapeLayer {
    private let ink = CAShapeLayer()

    override init() {
        super.init()
        name = "receipt.token"
        bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
        position = CGPoint(x: 32, y: 55)
        zPosition = 1
        fillColor = QuietOrbitVisualStyle.color(0xFAF2E7)
        strokeColor = QuietOrbitVisualStyle.color(0x624D77)
        lineWidth = 1
        lineJoin = .round
        ink.frame = bounds
        ink.fillColor = nil
        ink.strokeColor = strokeColor
        ink.lineWidth = 1
        ink.lineCap = .round
        ink.lineJoin = .round
        addSublayer(ink)
        opacity = 0
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(for content: RobotReceiptContent) {
        let outline = CGMutablePath()
        let marks = CGMutablePath()
        switch content {
        case .caption:
            outline.move(to: CGPoint(x: 3, y: 1))
            outline.addLine(to: CGPoint(x: 11, y: 1))
            outline.addQuadCurve(to: CGPoint(x: 13.5, y: 3.5), control: CGPoint(x: 13.5, y: 1))
            outline.addLine(to: CGPoint(x: 13.5, y: 8))
            outline.addQuadCurve(to: CGPoint(x: 11, y: 10.5), control: CGPoint(x: 13.5, y: 10.5))
            outline.addLine(to: CGPoint(x: 6, y: 10.5))
            outline.addLine(to: CGPoint(x: 3, y: 13))
            outline.addLine(to: CGPoint(x: 3, y: 10.5))
            outline.addQuadCurve(to: CGPoint(x: 0.5, y: 8), control: CGPoint(x: 0.5, y: 10.5))
            outline.addLine(to: CGPoint(x: 0.5, y: 3.5))
            outline.addQuadCurve(to: CGPoint(x: 3, y: 1), control: CGPoint(x: 0.5, y: 1))
            outline.closeSubpath()
            marks.move(to: CGPoint(x: 3, y: 4.3)); marks.addLine(to: CGPoint(x: 10.5, y: 4.3))
            marks.move(to: CGPoint(x: 3, y: 7.2)); marks.addLine(to: CGPoint(x: 7.8, y: 7.2))
        case .file:
            outline.move(to: CGPoint(x: 2, y: 0.5)); outline.addLine(to: CGPoint(x: 8.5, y: 0.5))
            outline.addLine(to: CGPoint(x: 12, y: 4)); outline.addLine(to: CGPoint(x: 12, y: 13))
            outline.addLine(to: CGPoint(x: 2, y: 13)); outline.closeSubpath()
            marks.move(to: CGPoint(x: 8, y: 1)); marks.addLine(to: CGPoint(x: 8, y: 4.5))
            marks.addLine(to: CGPoint(x: 11.5, y: 4.5))
            marks.move(to: CGPoint(x: 4.5, y: 8)); marks.addLine(to: CGPoint(x: 9, y: 8))
        }
        path = outline
        ink.path = marks
    }
}
