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
    enum Role {
        case card, task, control, command, orb

        var isCompact: Bool { self == .control || self == .command || self == .orb }
    }

    let tint: Color
    var role: Role = .card
    var highlighted = false
    var pressed = false
    @Environment(\.daBinWorkspaceStyle) private var style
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
            if style.usesOrbitBehavior {
                orbitSurface
            } else if zooming, let image = BubbleZoomFilm.image(for: film, scale: displayScale) {
                image
            } else {
                film.id(tint).transition(reduceMotion ? .identity : .opacity)
            }
        }
        // Pressure changes the shoulder and the reflected light within the
        // existing bounds. Even a long, wrapped row retains its text insets.
        .animation(reduceMotion ? nil : DaBinBubbleMotion.release, value: tint)
        .animation(reduceMotion ? nil : DaBinBubbleMotion.settle, value: highlighted)
        .animation(reduceMotion ? nil : pressed ? .easeOut(duration: 0.09) : DaBinBubbleMotion.settle, value: pressed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private var orbitSurface: some View {
        let dark = scheme == .dark
        let paper = style == .devin ? (role.isCompact ? Palette.soft : Palette.surface) : dark ? Color(red: 0.188, green: 0.157, blue: 0.239)
                         : Color(red: 1.0, green: 0.992, blue: 0.992)
        let rim = contrast == .increased ? Color.primary : (style == .devin && !highlighted ? Palette.line : tint)
        let radius: CGFloat
        switch role {
        case .orb: radius = 100
        case .card, .task: radius = style == .devin ? 8 : 16
        case .control, .command: radius = style == .devin ? 6 : 10
        }
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(paper)
            .overlay { shape.fill(tint.opacity(pressed ? 0.25 : highlighted ? 0.17 : (style == .devin ? 0 : 0.025))) }
            .overlay { shape.strokeBorder(rim.opacity(contrast == .increased ? 0.7 : highlighted ? 0.52 : (style == .devin ? 1 : 0.22)),
                                           lineWidth: highlighted ? 1.25 : 0.75) }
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
        let compact = film.role.isCompact
        let size = compact ? CGSize(width: 56, height: 36) : CGSize(width: 118, height: 78)
        let renderer = ImageRenderer(content: film.frame(width: size.width, height: size.height)
            .environment(\.colorScheme, film.dark ? .dark : .light))
        renderer.scale = key.scale
        guard let pixels = renderer.cgImage else { return nil }
        let horizontal: CGFloat = compact ? 19 : 36
        let vertical: CGFloat = compact ? 14 : 26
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
    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(pressure, travel) }
        set { pressure = newValue.first; travel = newValue.second }
    }

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            guard !rect.isEmpty else { return }
            let shape = DaBinBubbleShape(role: role, pressure: pressure)
            let path = shape.path(in: rect)
            let compact = role.isCompact
            // One continuous edge and a quiet middle keep both long captions and
            // small menu labels readable. Only the lower edge carries much color.
            let base = dark ? Color(red: 0.16, green: 0.15, blue: 0.19)
                            : Color(red: 0.995, green: 0.991, blue: 1.0)
            context.fill(path, with: .color(base.opacity(solid || menuFace ? 1 : 0.98)))
            let tintAmount = highlighted ? (dark ? 0.21 : 0.12) : (dark ? 0.10 : 0.055)
            context.fill(path, with: .color(tint.opacity(tintAmount)))

            if !solid {
                var reflection = context
                reflection.clip(to: path)
                reflection.scaleBy(x: size.width, y: size.height)
                let unit = Path(CGRect(x: 0, y: 0, width: 1, height: 1))
                let movement = min(1, max(0, travel))
                reflection.fill(unit, with: .radialGradient(Gradient(colors: [
                    .white.opacity(dark ? 0.105 : 0.85), .white.opacity(0)
                ]), center: CGPoint(x: 0.18 + movement * 0.17, y: -0.16),
                     startRadius: 0, endRadius: 0.52))
                reflection.fill(unit, with: .radialGradient(Gradient(colors: [
                    tint.opacity(dark ? 0.40 : 0.28), tint.opacity(0)
                ]), center: CGPoint(x: 0.82 - movement * 0.08, y: 1.26),
                     startRadius: 0, endRadius: compact ? 0.62 : 0.57))
            }

            let lineWidth: CGFloat = highContrast ? 1.75 : highlighted ? 1.5 : 1
            let rim = shape.inset(by: lineWidth / 2).path(in: rect)
            if highContrast {
                context.stroke(rim, with: .color(.primary.opacity(0.82)), lineWidth: lineWidth)
            } else {
                // The same stroke catches the light around the upper shoulder
                // and deepens to the project color along the lower curve.
                let rimColors = Gradient(stops: [
                    .init(color: tint.opacity(highlighted ? 0.87 : 0.50), location: 0),
                    .init(color: dark ? .white.opacity(0.65) : .white, location: 0.19),
                    .init(color: tint.opacity(highlighted ? 0.78 : dark ? 0.36 : 0.29), location: 0.46),
                    .init(color: tint.opacity(highlighted ? 0.96 : dark ? 0.69 : 0.55), location: 1)
                ])
                context.stroke(rim, with: .linearGradient(rimColors,
                    startPoint: CGPoint(x: size.width * 0.05, y: 0),
                    endPoint: CGPoint(x: size.width * 0.72, y: size.height)), lineWidth: lineWidth)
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
        if role == .command { return EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10) }
        let compact = role.isCompact
        return EdgeInsets(top: compact ? 4 : 9, leading: compact ? 7 : 10,
                          bottom: compact ? 4 : 9, trailing: compact ? 7 : 10)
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

        let compact = role.isCompact
        let rx = min(compact ? 19 : 36, r.width * 0.40, r.height * 0.62)
        let ry = min(compact ? 14 : 26, r.height * 0.48)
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
        // Keep the wave shallow even for a tall menu item or a zoomed note.
        // Its text can gain any number of lines without entering the rim.
        let wave = min(compact ? 0.6 : 1.4, h * 0.028) * (1 - 0.35 * p)
        path.move(to: point(tl.width, wave * 0.32))
        path.addCurve(to: point(w - tr.width, 0), control1: point(tl.width + (w - tl.width - tr.width) * 0.32, wave * 1.85),
                      control2: point(w - tr.width - (w - tl.width - tr.width) * 0.26, wave * 0.30))
        path.addCurve(to: point(w, tr.height), control1: point(w - tr.width * (1-k), 0),
                      control2: point(w, tr.height * (1-k)))
        path.addLine(to: point(w, h - br.height))
        path.addCurve(to: point(w - br.width, h), control1: point(w, h - br.height * (1-k)),
                      control2: point(w - br.width * (1-k), h))
        path.addCurve(to: point(bl.width, h), control1: point(w - br.width - (w - br.width - bl.width) * 0.32, h - wave * 1.9),
                      control2: point(bl.width + (w - br.width - bl.width) * 0.25, h - wave * 0.35))
        path.addCurve(to: point(0, h - bl.height), control1: point(bl.width * (1-k), h),
                      control2: point(0, h - bl.height * (1-k)))
        path.addLine(to: point(0, tl.height))
        path.addCurve(to: point(tl.width, wave * 0.32), control1: point(0, tl.height * (1-k)),
                      control2: point(tl.width * (1-k), 0))
        path.closeSubpath()
        return path
    }
}
