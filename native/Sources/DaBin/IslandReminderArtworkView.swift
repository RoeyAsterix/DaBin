import AppKit

/// Native-size island reminder. The host controls entrance/return, scheduling
/// and acknowledgement. This view only paints the selected pose and sign.
@MainActor
final class IslandReminderArtworkView: NSView {
    override var isFlipped: Bool { true }

    private let rig: IslandReminderRig
    private var pose = IslandReminderPose(age: 0, reducedMotion: false)
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let projectLabel = NSTextField(labelWithString: "")
    private var preferredSignWidth: CGFloat = 0
    private let titleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let darkPlum = NSColor(srgbRed: 0.212, green: 0.176, blue: 0.243, alpha: 1)
    private static let edge = NSColor(srgbRed: 0.84, green: 0.74, blue: 0.55, alpha: 1)
    private static let brass = NSColor(srgbRed: 0.72, green: 0.60, blue: 0.43, alpha: 1)
    private static let enamel = NSGradient(starting: NSColor(srgbRed: 1, green: 0.98, blue: 0.92, alpha: 1),
                                          ending: NSColor(srgbRed: 0.94, green: 0.87, blue: 0.77, alpha: 1))

    var signOpacity: CGFloat = 1 {
        didSet {
            guard signOpacity != oldValue else { return }
            [titleLabel, detailLabel, projectLabel].forEach { $0.alphaValue = signOpacity }
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        rig = IslandReminderRig(atlas: .bundled)
        super.init(frame: frame)
        configureLabels()
    }

    init(frame: NSRect, atlasURL: URL) {
        rig = IslandReminderRig(atlas: IslandReminderAtlas(url: atlasURL))
        super.init(frame: frame)
        configureLabels()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private var rest: CGPoint { CGPoint(x: bounds.midX, y: bounds.minY + 33) }

    var robotBounds: CGRect {
        CGRect(x: rest.x + pose.body.x - 17, y: rest.y + pose.body.y - 12, width: 34, height: 37)
    }

    var clockBounds: CGRect {
        let rect = CGRect(x: -15, y: -22, width: 31, height: 39)
            .applying(CGAffineTransform(rotationAngle: pose.dialTilt * .pi / 180))
        return rect.offsetBy(dx: rest.x + pose.dial.x, dy: rest.y + pose.dial.y)
    }

    var signBounds: CGRect {
        let x = rest.x.rounded() + 22
        let width = max(0, min(bounds.maxX - x - 3, preferredSignWidth))
        let extra = (detailLabel.isHidden ? 0 : 15) + (projectLabel.isHidden ? 0 : 15)
        return CGRect(x: x, y: bounds.minY + 3, width: width, height: CGFloat(19 + extra))
    }

    func containsActor(at point: CGPoint) -> Bool {
        if signOpacity > 0.05 && signBounds.contains(point) {
            // Extra status rows step to the right, leaving room for the lifting clock.
            if point.y <= signBounds.minY + 19 || point.x >= signBounds.minX + 25 { return false }
        }
        if robotBounds.insetBy(dx: -2, dy: -1).contains(point) { return true }
        // Test the rotated clock outline in dial space so its empty bounding-box corners stay passive.
        let local = CGPoint(x: point.x - rest.x - pose.dial.x, y: point.y - rest.y - pose.dial.y)
            .applying(CGAffineTransform(rotationAngle: -pose.dialTilt * .pi / 180))
        return CGPath(ellipseIn: CGRect(x: -15, y: -15, width: 31, height: 32), transform: nil).contains(local)
            || CGRect(x: -15, y: -21, width: 31, height: 12).contains(local)
    }

    func display(age: TimeInterval, reducedMotion: Bool) {
        pose = IslandReminderPose(age: age, reducedMotion: reducedMotion)
        needsDisplay = true
    }

    func setSign(title: String, detail: String? = nil, recordingProject: String? = nil) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail ?? ""
        projectLabel.stringValue = recordingProject ?? ""
        detailLabel.isHidden = detailLabel.stringValue.isEmpty
        projectLabel.isHidden = projectLabel.stringValue.isEmpty
        let labels = [titleLabel, detailLabel, projectLabel].filter { !$0.isHidden }
        preferredSignWidth = labels.reduce(CGFloat(45)) { width, label in
            // A title longer than 120 characters will already reach the plate edge.
            let text = String(label.stringValue.prefix(120)) as NSString
            let padding: CGFloat = label === titleLabel ? 23 : 38
            return max(width, ceil(text.size(withAttributes: [.font: label.font ?? titleFont]).width) + padding)
        }
        needsLayout = true
        needsDisplay = true
    }

    private func configureLabels() {
        setAccessibilityElement(false)
        titleLabel.font = titleFont
        detailLabel.font = .systemFont(ofSize: 10, weight: .medium)
        projectLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        for label in [titleLabel, detailLabel, projectLabel] {
            label.textColor = Self.darkPlum
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        detailLabel.isHidden = true
        projectLabel.isHidden = true
    }

    override func layout() {
        super.layout()
        let rect = signBounds
        var y = rect.minY + 2
        for label in [titleLabel, detailLabel, projectLabel] where !label.isHidden {
            let inset: CGFloat = label === titleLabel ? 11 : 31
            label.frame = CGRect(x: rect.minX + inset, y: y, width: max(0, rect.width - inset - 4), height: 16)
            y += 15
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        if signOpacity > 0, signBounds.width > 12 { drawSign(in: c) }
        rig.draw(pose, at: rest, in: c)
    }

    private func drawSign(in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.setAlpha(signOpacity)
        let rect = signBounds
        let pin = CGPoint(x: rect.minX + 6.25, y: rect.minY + 9.5)
        let shoulder = CGPoint(x: rest.x + pose.body.x + 12, y: rest.y + pose.body.y + 4)
        let arm = NSBezierPath()
        arm.move(to: shoulder)
        arm.line(to: CGPoint(x: shoulder.x + 5, y: shoulder.y - 1))
        arm.line(to: pin)
        arm.lineCapStyle = .round
        arm.lineJoinStyle = .round
        Self.darkPlum.setStroke()
        arm.lineWidth = 4
        arm.stroke()
        Self.brass.setStroke()
        arm.lineWidth = 2
        arm.stroke()
        c.translateBy(x: rect.minX, y: rect.minY)
        let plate = NSBezierPath()
        let w = rect.width, h = rect.height
        plate.move(to: CGPoint(x: 8, y: 0))
        plate.line(to: CGPoint(x: w - 5, y: 0))
        plate.curve(to: CGPoint(x: w, y: 5), controlPoint1: CGPoint(x: w - 2, y: 0), controlPoint2: CGPoint(x: w, y: 2))
        plate.line(to: CGPoint(x: w, y: h - 5))
        plate.curve(to: CGPoint(x: w - 5, y: h), controlPoint1: CGPoint(x: w, y: h - 2), controlPoint2: CGPoint(x: w - 2, y: h))
        if h > 19 {
            plate.line(to: CGPoint(x: 30, y: h))
            plate.curve(to: CGPoint(x: 25, y: h - 5), controlPoint1: CGPoint(x: 27, y: h), controlPoint2: CGPoint(x: 25, y: h - 2))
            plate.line(to: CGPoint(x: 25, y: 19))
        }
        plate.line(to: CGPoint(x: 8, y: 19))
        plate.line(to: CGPoint(x: 0, y: 11))
        plate.line(to: CGPoint(x: 0, y: 7))
        plate.close()
        Self.enamel?.draw(in: plate, angle: 90)
        Self.edge.setStroke()
        plate.lineWidth = 0.8
        plate.stroke()
        Self.brass.setFill()
        NSBezierPath(ovalIn: CGRect(x: 4.25, y: 7.5, width: 4, height: 4)).fill()
        NSColor(srgbRed: 0.96, green: 0.84, blue: 0.62, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: 5.1, y: 8.3, width: 1.7, height: 1.7)).fill()
    }
}
