import AppKit
import QuartzCore
import SwiftUI

enum RecordingIndicatorMode: CaseIterable {
    case autoCapture
    case audio

    var symbol: String {
        switch self {
        case .autoCapture: return "eye"
        case .audio: return "ear"
        }
    }
}

/// Waiting for permission and preparing a voice session both stay idle until capture starts.
struct AutoRecordPresentation: Equatable {
    enum State { case idle, recording, paused }
    let state: State
    let animates: Bool
    var isRecording: Bool { state == .recording }

    init(runtimeIsRunning: Bool, isEnabled: Bool, isPaused: Bool,
         isVisible: Bool, reduceMotion: Bool) {
        if isEnabled && isPaused { state = .paused }
        else if isEnabled && runtimeIsRunning { state = .recording }
        else { state = .idle }
        animates = state == .recording && isVisible && !reduceMotion
    }
}

@MainActor
struct AutoRecordIndicator: NSViewRepresentable {
    @Environment(\.daBinAccent) private var accent
    let mode: RecordingIndicatorMode
    let presentation: AutoRecordPresentation

    func makeNSView(context: Context) -> AutoRecordIndicatorView {
        AutoRecordIndicatorView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    }

    func updateNSView(_ view: AutoRecordIndicatorView, context: Context) {
        view.configure(mode: mode, presentation: presentation, accent: NSColor(accent))
    }

    static func dismantleNSView(_ view: AutoRecordIndicatorView, coordinator: ()) { view.stopAnimation() }
}

/// The outer stroke breathes while recording. The mode symbol stays still and legible.
/// The SwiftUI button owns all input and accessibility for this decorative view.
@MainActor
final class AutoRecordIndicatorView: NSView {
    private static let pulseKey = "recording-halo"
    private let tile = CALayer()
    private let halo = CALayer()
    private let glyph = NSImageView()
    private let pauseBadge = CAShapeLayer()
    private let pauseBars = CAShapeLayer()
    private var accent: NSColor = ThemeSettings.accentNSColor(for: ThemeSettings.defaultHex)
    private(set) var mode: RecordingIndicatorMode = .autoCapture
    private(set) var presentation = AutoRecordPresentation(
        runtimeIsRunning: false, isEnabled: false, isPaused: false, isVisible: false, reduceMotion: false)

    var hasActiveAnimations: Bool { halo.animation(forKey: Self.pulseKey) != nil }
    var haloPresentationOpacity: Float { halo.presentation()?.opacity ?? halo.opacity }
    var hasPauseBadge: Bool { !pauseBadge.isHidden }
    var hasModeGlyph: Bool { glyph.image != nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        tile.cornerRadius = 7
        tile.cornerCurve = .continuous
        tile.borderWidth = 1
        halo.cornerRadius = 9
        halo.cornerCurve = .continuous
        halo.borderWidth = 1
        layer?.addSublayer(halo)
        layer?.addSublayer(tile)

        glyph.wantsLayer = true
        glyph.imageScaling = .scaleProportionallyUpOrDown
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        pauseBadge.addSublayer(pauseBars)
        pauseBadge.zPosition = 1
        layer?.addSublayer(pauseBadge)
        updateGlyph()
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(mode: RecordingIndicatorMode, presentation: AutoRecordPresentation, accent: NSColor) {
        guard self.mode != mode || self.presentation != presentation || self.accent != accent else { return }
        let modeChanged = self.mode != mode
        self.mode = mode
        self.presentation = presentation
        self.accent = accent
        if modeChanged { updateGlyph() }
        updateAppearance()
        updateAnimation()
    }

    private func updateGlyph() {
        glyph.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.frame = bounds.insetBy(dx: 2.5, dy: 2.5)
        halo.frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        glyph.frame = bounds.insetBy(dx: 5.5, dy: 5.5)
        let badgeSize: CGFloat = 10
        pauseBadge.frame = CGRect(x: bounds.maxX - badgeSize, y: bounds.minY, width: badgeSize, height: badgeSize)
        pauseBadge.path = CGPath(ellipseIn: pauseBadge.bounds.insetBy(dx: 0.5, dy: 0.5), transform: nil)
        pauseBars.frame = pauseBadge.bounds
        let bars = CGMutablePath()
        for x in [CGFloat(3), CGFloat(6)] {
            bars.addRoundedRect(in: CGRect(x: x, y: 3, width: 1.4, height: 4), cornerWidth: 0.5, cornerHeight: 0.5)
        }
        pauseBars.path = bars
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAppearance()
        updateAnimation()
        updateScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        let scale = window?.backingScaleFactor ?? 2
        pauseBadge.contentsScale = scale
        pauseBars.contentsScale = scale
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = presentation.isRecording ? NSColor(Palette.task) : accent
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tile.backgroundColor = (presentation.isRecording ? ink : ink.withAlphaComponent(0.09)).cgColor
            tile.borderColor = ink.withAlphaComponent(presentation.isRecording ? 1 : 0.29).cgColor
            glyph.contentTintColor = presentation.isRecording ? NSColor(Palette.surface) : ink
            halo.borderColor = ink.cgColor
            halo.opacity = presentation.isRecording ? 0.35 : 0
            pauseBadge.fillColor = NSColor(Palette.surface).cgColor
            pauseBadge.strokeColor = ink.withAlphaComponent(0.55).cgColor
            pauseBars.fillColor = ink.cgColor
            pauseBadge.isHidden = presentation.state != .paused
            CATransaction.commit()
        }
    }

    func stopAnimation() { halo.removeAnimation(forKey: Self.pulseKey) }

    private func updateAnimation() {
        guard presentation.animates, window != nil else { stopAnimation(); return }
        guard !hasActiveAnimations else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.15
        pulse.toValue = 0.75
        pulse.duration = 0.95
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        halo.add(pulse, forKey: Self.pulseKey)
    }
}
