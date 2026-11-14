import AppKit
import QuartzCore

/// The recorder held by DaBin's existing robot, not a second character or window.
/// Reels use compositor animation only while the native view is actually visible.
@MainActor
final class VoiceRecordingRobotView: NSView {
    static let preferredSize = CGSize(width: 72, height: 24)
    private static let reelAnimationKey = "voiceRecording.reel"
    private let reduceMotion: RobotCharacterView.ReduceMotionProvider
    private let workspaceNotifications = NSWorkspace.shared.notificationCenter
    private let artwork = CALayer()
    private let leftReel = CAShapeLayer()
    private let rightReel = CAShapeLayer()
    private let recordLamp = CAShapeLayer()
    private var windowVisibilityObservation: NSKeyValueObservation?
    private var windowVisibilityRevision: UInt = 0
    private(set) var isRecording = false
    var reelsAreSpinning: Bool {
        [leftReel, rightReel].allSatisfy { $0.animation(forKey: Self.reelAnimationKey) != nil }
    }

    init(frame frameRect: NSRect = .zero,
         reduceMotion: @escaping RobotCharacterView.ReduceMotionProvider = {
             NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
         }) {
        self.reduceMotion = reduceMotion
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        artwork.name = "voiceRecording.recorder"
        layer?.addSublayer(artwork)
        makeArtwork()
        setAccessibilityElement(false)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowVisibilityChanged(_:)),
                           name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(animationEnvironmentChanged(_:)),
                           name: NSApplication.didHideNotification, object: nil)
        center.addObserver(self, selector: #selector(animationEnvironmentChanged(_:)),
                           name: NSApplication.didUnhideNotification, object: nil)
        workspaceNotifications.addObserver(self,
            selector: #selector(animationEnvironmentChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        windowVisibilityObservation?.invalidate()
        NotificationCenter.default.removeObserver(self)
        workspaceNotifications.removeObserver(self)
    }

    func configure(isRecording: Bool) {
        self.isRecording = isRecording
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        recordLamp.fillColor = color(isRecording ? 0xFF645D : 0xE7B55B)
        CATransaction.commit()
        refreshAnimationVisibility()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = min(bounds.width / Self.preferredSize.width, bounds.height / Self.preferredSize.height)
        artwork.bounds = CGRect(origin: .zero, size: Self.preferredSize)
        artwork.position = CGPoint(x: bounds.midX, y: bounds.midY)
        artwork.setAffineTransform(CGAffineTransform(scaleX: max(0, scale), y: max(0, scale)))
        applyContentsScale()
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowVisibility()
        applyContentsScale()
        refreshAnimationVisibility()
    }

    /// Occlusion notifications can lag orderOut's visible=false transition.
    /// Observe that transition without a timer, and never let an old window's
    /// queued callback change a recorder that has since moved or detached.
    private func observeWindowVisibility() {
        windowVisibilityRevision &+= 1
        let revision = windowVisibilityRevision
        windowVisibilityObservation?.invalidate()
        windowVisibilityObservation = nil
        guard let observedWindow = window else { return }
        let identity = ObjectIdentifier(observedWindow)
        windowVisibilityObservation = observedWindow.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            // Capture only the identity token, not the observed window. Neither
            // the observer nor this short task should keep a window/view alive.
            Task { @MainActor [weak self] in
                guard let self, self.windowVisibilityRevision == revision,
                      let currentWindow = self.window,
                      ObjectIdentifier(currentWindow) == identity else { return }
                self.refreshAnimationVisibility()
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyContentsScale()
    }

    override func viewDidHide() {
        super.viewDidHide()
        refreshAnimationVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshAnimationVisibility()
    }

    @objc private func windowVisibilityChanged(_ notification: Notification) {
        guard let changedWindow = notification.object as? NSWindow, changedWindow === window else { return }
        refreshAnimationVisibility()
    }

    @objc private func animationEnvironmentChanged(_ notification: Notification) {
        refreshAnimationVisibility()
    }

    /// Called by the held-prop host when it changes presentation or motion policy.
    func refreshAnimationVisibility() {
        let canAnimate = isRecording && !reduceMotion() && !isHiddenOrHasHiddenAncestor
            && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
            && !NSApplication.shared.isHidden
        for (index, reel) in [leftReel, rightReel].enumerated() {
            if canAnimate {
                guard reel.animation(forKey: Self.reelAnimationKey) == nil else { continue }
                let angle = atan2(reel.transform.m12, reel.transform.m11)
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = angle
                spin.toValue = angle - .pi * 2
                spin.duration = index == 0 ? 1.8 : 2.2
                spin.repeatCount = .infinity
                spin.timingFunction = CAMediaTimingFunction(name: .linear)
                reel.add(spin, forKey: Self.reelAnimationKey)
            } else {
                // Retain the last visible reel position, so Pause does not snap.
                let transform = reel.presentation()?.transform ?? reel.transform
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                reel.transform = transform
                reel.removeAnimation(forKey: Self.reelAnimationKey)
                CATransaction.commit()
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func makeArtwork() {
        let body = shape("body", path: CGPath(roundedRect: CGRect(x: 0.6, y: 0.6, width: 70.8, height: 22.8),
            cornerWidth: 5, cornerHeight: 5, transform: nil), fill: 0x403A50, stroke: 0xA997BA, width: 0.9)
        artwork.addSublayer(body)
        let topEdge = CGMutablePath()
        topEdge.move(to: CGPoint(x: 6, y: 21.6)); topEdge.addLine(to: CGPoint(x: 66, y: 21.6))
        artwork.addSublayer(shape("highlight", path: topEdge, fill: nil, stroke: 0xC5B7D5, width: 0.6))

        // A glass cassette window and a visible tape path make this a recorder,
        // rather than a clock or a second destination sign.
        artwork.addSublayer(shape("window", path: CGPath(roundedRect: CGRect(x: 13, y: 6.2, width: 46, height: 13.4),
            cornerWidth: 3.5, cornerHeight: 3.5, transform: nil), fill: 0x211E2A, stroke: 0x70627E, width: 0.7))
        let tape = CGMutablePath()
        tape.move(to: CGPoint(x: 24, y: 8.2)); tape.addLine(to: CGPoint(x: 48, y: 8.2))
        tape.move(to: CGPoint(x: 24, y: 17.6)); tape.addLine(to: CGPoint(x: 48, y: 17.6))
        artwork.addSublayer(shape("tape", path: tape, fill: nil, stroke: 0xA48E74, width: 0.7))
        for (index, reel) in [leftReel, rightReel].enumerated() {
            let center = CGPoint(x: index == 0 ? 24 : 48, y: 13)
            artwork.addSublayer(shape("reel-rim-\(index)", path: CGPath(ellipseIn:
                CGRect(x: center.x - 5.4, y: center.y - 5.4, width: 10.8, height: 10.8), transform: nil),
                fill: 0xDAD0E1, stroke: 0xF5EFF9, width: 0.5))
            reel.name = "voiceRecording.reel-\(index)"
            reel.bounds = CGRect(x: -5, y: -5, width: 10, height: 10)
            reel.position = center
            let cutouts = CGMutablePath()
            cutouts.addEllipse(in: CGRect(x: -1.1, y: -1.1, width: 2.2, height: 2.2))
            for spoke in 0..<3 {
                let angle = CGFloat(spoke) * .pi * 2 / 3 + (index == 0 ? 0 : .pi / 5)
                let point = CGPoint(x: cos(angle) * 3.1, y: sin(angle) * 3.1)
                cutouts.addEllipse(in: CGRect(x: point.x - 1.1, y: point.y - 1.1, width: 2.2, height: 2.2))
            }
            reel.path = cutouts
            reel.fillColor = color(0x493F58)
            artwork.addSublayer(reel)
        }
        // Speaker slots, transport keys and a red recording lamp stay static.
        let slots = CGMutablePath()
        for x in [CGFloat(5), 7.5, 10] {
            slots.move(to: CGPoint(x: x, y: 8)); slots.addLine(to: CGPoint(x: x, y: 16))
        }
        artwork.addSublayer(shape("speaker", path: slots, fill: nil, stroke: 0xA89BB9, width: 0.8))
        for (index, x) in [CGFloat(28), 34, 40].enumerated() {
            artwork.addSublayer(shape("key-\(index)", path: CGPath(roundedRect:
                CGRect(x: x, y: 2.5, width: 4, height: 2), cornerWidth: 0.6, cornerHeight: 0.6, transform: nil),
                fill: index == 0 ? 0xC5B5D2 : 0x867591, stroke: nil))
        }
        recordLamp.name = "voiceRecording.lamp"
        recordLamp.path = CGPath(ellipseIn: CGRect(x: 63, y: 11, width: 4, height: 4), transform: nil)
        recordLamp.fillColor = color(0xFF645D)
        artwork.addSublayer(recordLamp)
    }

    private func shape(_ name: String, path: CGPath, fill: UInt32?, stroke: UInt32?, width: CGFloat = 1) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.name = "voiceRecording.\(name)"
        shape.path = path
        shape.fillColor = fill.map(color)
        shape.strokeColor = stroke.map(color)
        shape.lineWidth = width
        shape.lineCap = .round
        return shape
    }

    private func color(_ hex: UInt32) -> CGColor { QuietOrbitVisualStyle.color(hex) }

    private func applyContentsScale() {
        let backing = window?.backingScaleFactor ?? 2
        let drawingScale = max(1, min(bounds.width / Self.preferredSize.width, bounds.height / Self.preferredSize.height))
        func apply(_ target: CALayer) {
            target.contentsScale = backing * drawingScale
            for child in target.sublayers ?? [] { apply(child) }
        }
        apply(artwork)
    }
}
