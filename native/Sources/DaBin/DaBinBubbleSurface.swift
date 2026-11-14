import SwiftUI

enum DaBinBubbleMotion {
    static let settle = Animation.spring(response: 0.34, dampingFraction: 0.79)
    static let release = Animation.easeOut(duration: 0.16)
}

private struct BubbleRippleKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    var bubbleRipple: CGFloat {
        get { self[BubbleRippleKey.self] }
        set { self[BubbleRippleKey.self] = newValue }
    }
}

private struct BubbleMenuFaceKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var opaqueBubbleMenuFaces: Bool {
        get { self[BubbleMenuFaceKey.self] }
        set { self[BubbleMenuFaceKey.self] = newValue }
    }
}

/// Decorative only. The same path is also available for the card hit region.
struct DaBinBubbleSurface: View {
    enum Role { case card, task, control, orb }

    let tint: Color
    var role: Role = .card
    var highlighted = false
    var pressed = false
    @Environment(\.opaqueBubbleMenuFaces) private var menuFace
    @Environment(\.bubbleRipple) private var ripple
    @Environment(\.workspaceGestureActive) private var zooming
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let pressure = reduceMotion ? 0 : max(ripple, pressed ? 1 : highlighted ? 0.34 : 0)
        let film = BubbleFilm(tint: tint, role: role, dark: scheme == .dark,
                              solid: reduceTransparency || contrast == .increased,
                              menuFace: menuFace, highlighted: highlighted, highContrast: contrast == .increased,
                              pressure: pressure, travel: reduceMotion ? 0 : pressed ? 1 : highlighted ? 0.65 : 0)
        ZStack {
            if zooming, let image = BubbleZoomFilm.image(for: film, scale: displayScale) {
                image
            } else {
                film.id(tint).transition(reduceMotion ? .identity : .opacity)
            }
        }
        // Only the film compresses. Its owner's text, hit region and focus stay in place.
        .scaleEffect(x: pressed && !reduceMotion ? 0.975 : 1, y: pressed && !reduceMotion ? 0.92 : 1)
        .animation(reduceMotion ? nil : DaBinBubbleMotion.release, value: tint)
        .animation(reduceMotion ? nil : DaBinBubbleMotion.settle, value: highlighted)
        .animation(reduceMotion ? nil : pressed ? .easeOut(duration: 0.09) : DaBinBubbleMotion.settle, value: pressed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Magnification changes many backing-store sizes simultaneously. Reuse the
/// real film's pixels, preserving corner radii and stroke thickness while the
/// center stretches. The live film resumes at the final size on gesture end.
@MainActor private enum BubbleZoomFilm {
    private struct Key: Hashable {
        let tint: Color
        let role: DaBinBubbleSurface.Role
        let dark: Bool
        let solid: Bool
        let opaqueMenu: Bool
        let highlighted: Bool
        let contrast: Bool
        let pressed: Bool
        let scale: CGFloat
    }
    private static var images: [Key: Image] = [:]

    static func image(for film: BubbleFilm, scale: CGFloat) -> Image? {
        let key = Key(tint: film.tint, role: film.role, dark: film.dark, solid: film.solid,
                      opaqueMenu: film.menuFace, highlighted: film.highlighted, contrast: film.highContrast,
                      pressed: film.travel == 1, scale: max(1, scale))
        if let image = images[key] { return image }
        let compact = film.role == .control || film.role == .orb
        let size = compact ? CGSize(width: 56, height: 36) : CGSize(width: 112, height: 72)
        let renderer = ImageRenderer(content: film.frame(width: size.width, height: size.height)
            .environment(\.colorScheme, film.dark ? .dark : .light))
        renderer.scale = key.scale
        guard let pixels = renderer.cgImage else { return nil }
        let horizontal: CGFloat = compact ? 19 : 32
        let vertical: CGFloat = compact ? 14 : 23
        let insets = film.role == .orb ? EdgeInsets()
            : EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
        let image = Image(decorative: pixels, scale: key.scale).resizable(capInsets: insets)
        if images.count >= 96 { images.removeAll(keepingCapacity: true) }
        images[key] = image
        return image
    }
}

/// Draw the decorative film in one display list. The controls and text above
/// it remain independent native views during card resizing and animation.
private struct BubbleFilm: View, Animatable {
    let tint: Color
    let role: DaBinBubbleSurface.Role
    let dark: Bool
    let solid: Bool
    let menuFace: Bool
    let highlighted: Bool
    let highContrast: Bool
    var pressure: CGFloat
    var travel: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(pressure, travel) }
        set { pressure = newValue.first; travel = newValue.second }
    }

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            guard !rect.isEmpty else { return }
            let shape = DaBinBubbleShape(role: role, pressure: pressure)
            let path = shape.path(in: rect)
            let end = CGPoint(x: size.width, y: size.height)
            let face = dark ? Color(red: 0.068, green: 0.15, blue: 0.18)
                            : Color(red: 0.95, green: 0.98, blue: 0.98)
            context.fill(path, with: .color(face.opacity(solid || menuFace ? 1 : 0.89)))
            context.fill(path, with: .linearGradient(Gradient(colors: [
                tint.opacity(dark ? 0.30 : 0.24), tint.opacity(dark ? 0.14 : 0.08),
                tint.opacity(dark ? 0.32 : 0.23)
            ]), startPoint: .zero, endPoint: end))
            if !solid {
                var sheen = context
                sheen.clip(to: path)
                sheen.scaleBy(x: size.width, y: size.height)
                let unit = Path(CGRect(x: 0, y: 0, width: 1, height: 1))
                sheen.fill(unit, with: .radialGradient(Gradient(colors: [.white.opacity(dark ? 0.22 : 0.56), .clear]),
                    center: CGPoint(x: 0.20, y: -0.04), startRadius: 0, endRadius: 0.43))
                sheen.fill(unit, with: .radialGradient(Gradient(colors: [tint.opacity(dark ? 0.62 : 0.52), .clear]),
                    center: CGPoint(x: 0.78, y: 1.11), startRadius: 0, endRadius: 0.54))
            }
            let rim = shape.inset(by: 0.5).path(in: rect)
            context.stroke(rim, with: .conicGradient(Gradient(stops: [
                .init(color: tint.opacity(0.38), location: 0),
                .init(color: Color(red: 0.76, green: 0.84, blue: 1).opacity(0.68), location: 0.10),
                .init(color: tint.opacity(0.92), location: 0.21),
                .init(color: Color(red: 0.78, green: 0.66, blue: 0.85).opacity(0.48), location: 0.36),
                .init(color: tint.opacity(0.31), location: 0.49), .init(color: .white.opacity(0.90), location: 0.64),
                .init(color: tint.opacity(0.65), location: 0.72), .init(color: .white.opacity(0.25), location: 0.86),
                .init(color: tint.opacity(0.38), location: 1)
            ]), center: CGPoint(x: rect.midX, y: rect.midY)), lineWidth: 1)
            if !solid {
                let offset = min(1, max(0, travel)) * 0.32
                context.stroke(shape.inset(by: 1.6).path(in: rect), with: .linearGradient(Gradient(stops: [
                    .init(color: .clear, location: offset), .init(color: .white.opacity(dark ? 0.78 : 0.94), location: 0.14 + offset),
                    .init(color: .clear, location: 0.37 + offset)
                ]), startPoint: .zero, endPoint: end), lineWidth: role == .control || role == .orb ? 1 : 1.45)
                if role == .task {
                    let band = tint.opacity(dark ? 0.60 : 0.54)
                    context.stroke(shape.inset(by: 3.225).path(in: rect), with: .linearGradient(Gradient(stops: [
                        .init(color: .clear, location: 0), .init(color: band, location: 0.20),
                        .init(color: .clear, location: 0.37), .init(color: .clear, location: 0.57),
                        .init(color: band, location: 0.86), .init(color: .clear, location: 1)
                    ]), startPoint: .zero, endPoint: end), lineWidth: 0.85)
                }
            }
            if highlighted {
                context.stroke(shape.inset(by: 1.1).path(in: rect), with: .color(tint.opacity(dark ? 0.74 : 0.62)), lineWidth: 1)
            }
            if highContrast {
                context.stroke(shape.inset(by: 0.75).path(in: rect), with: .color(.primary.opacity(0.74)), lineWidth: 1.5)
            }
        }
    }
}

/// Bound the curvature at the corners. A multi-line caption grows through the
/// middle of the shape instead of turning the entire card into an ellipse.
struct DaBinBubbleShape: InsettableShape {
    var role: DaBinBubbleSurface.Role
    private var inset: CGFloat = 0
    private var pressure: CGFloat
    init(role: DaBinBubbleSurface.Role = .card, pressure: CGFloat = 0) {
        self.role = role
        self.pressure = pressure
    }

    var animatableData: CGFloat {
        get { pressure }
        set { pressure = newValue }
    }

    static func contentInsets(for role: DaBinBubbleSurface.Role) -> EdgeInsets {
        let compact = role == .control || role == .orb
        return EdgeInsets(top: compact ? 4 : 7, leading: compact ? 7 : 9,
                          bottom: compact ? 4 : 7, trailing: compact ? 7 : 9)
    }

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.inset += amount
        return copy
    }

    func path(in bounds: CGRect) -> Path {
        let r = bounds.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        if role == .orb { return Path(ellipseIn: r) }

        let compact = role == .control
        let rx = min(compact ? 19 : 32, r.width * 0.40, r.height * 0.62)
        let ry = min(compact ? 14 : 23, r.height * 0.48)
        // An eased corner enters the straight edge tangentially. Each shoulder
        // has its own radius; the content-safe rectangle stays inside the rim.
        let k: CGFloat = 0.66
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x, y: r.minY + y) }
        let w = r.width, h = r.height
        // Under pressure the upper shoulder swells toward its bounding box.
        // The curve always encloses the resting path, including its safe text inset.
        let p = max(0, min(1, pressure))
        let tl = CGSize(width: rx * 0.83, height: ry * (0.87 - 0.18 * p))
        let tr = CGSize(width: rx * (1 - 0.40 * p), height: ry)
        let br = CGSize(width: rx * 0.89, height: ry * (0.91 - 0.22 * p))
        let bl = CGSize(width: rx * (0.74 - 0.22 * p), height: ry)
        path.move(to: point(tl.width, 0))
        path.addLine(to: point(w - tr.width, 0))
        path.addCurve(to: point(w, tr.height), control1: point(w - tr.width * (1-k), 0),
                      control2: point(w, tr.height * (1-k)))
        path.addLine(to: point(w, h - br.height))
        path.addCurve(to: point(w - br.width, h), control1: point(w, h - br.height * (1-k)),
                      control2: point(w - br.width * (1-k), h))
        path.addLine(to: point(bl.width, h))
        path.addCurve(to: point(0, h - bl.height), control1: point(bl.width * (1-k), h),
                      control2: point(0, h - bl.height * (1-k)))
        path.addLine(to: point(0, tl.height))
        path.addCurve(to: point(tl.width, 0), control1: point(0, tl.height * (1-k)),
                      control2: point(tl.width * (1-k), 0))
        path.closeSubpath()
        return path
    }
}
