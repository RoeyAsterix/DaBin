import SwiftUI

/// The hosted board and its AppKit reveal must describe the same silhouette.
enum BoardWindowChrome {
    static let cornerRadius: CGFloat = 21
    static let rimWidth: CGFloat = 2.25

    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    static func path(in rect: CGRect, outset: CGFloat = 0) -> CGPath {
        RoundedRectangle(cornerRadius: max(0, cornerRadius + outset), style: .continuous)
            .path(in: rect.insetBy(dx: -outset, dy: -outset)).cgPath
    }

    static func rimPath(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addPath(Self.path(in: rect, outset: rimWidth))
        path.addPath(Self.path(in: rect))
        return path
    }

    static func revealPath(in rect: CGRect, bubble: Bool) -> CGPath {
        guard bubble else { return path(in: rect) }
        // SwiftUI draws the high shoulder at the top. The native robot layer
        // uses a bottom-left origin, including during the island transition.
        let flip = CGAffineTransform(translationX: 0, y: rect.minY + rect.maxY).scaledBy(x: 1, y: -1)
        return DaBinBubbleShape().path(in: rect).applying(flip).cgPath
    }
}

struct BoardWindowContour: InsettableShape {
    let bubble: Bool
    private var insetAmount: CGFloat = 0

    init(bubble: Bool) { self.bubble = bubble }

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        if bubble { return DaBinBubbleShape().inset(by: insetAmount).path(in: rect) }
        return BoardWindowChrome.shape.inset(by: insetAmount).path(in: rect)
    }
}

/// A single edge follows the same shoulder as the cards and the native reveal.
struct BubbleWindowRim: View {
    let accent: Color
    let solid: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = DaBinBubbleShape()
        ZStack {
            if solid {
                shape.strokeBorder(contrast == .increased ? Palette.foreground : accent, lineWidth: 2)
            } else {
                LinearGradient(
                    stops: [.init(color: .white.opacity(0.82), location: 0),
                            .init(color: Palette.bubbleEdge, location: 0.36),
                            .init(color: accent.opacity(0.56), location: 1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                    .mask(shape.strokeBorder(.white, lineWidth: 1.4))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
