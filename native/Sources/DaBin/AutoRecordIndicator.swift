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

/// A quiet record dot becomes a red disc with the active mode inside it.
/// The SwiftUI button owns all input and accessibility for this decorative view.
@MainActor
final class AutoRecordIndicatorView: NSView {
    private static let pulseKey = "recording-halo"
    private let face = CALayer()
    private let halo = CALayer()
    private let glyph = NSImageView()
    private var accent: NSColor = ThemeSettings.accentNSColor(for: ThemeSettings.defaultHex)
    private(set) var mode: RecordingIndicatorMode = .autoCapture
    private(set) var presentation = AutoRecordPresentation(
        runtimeIsRunning: false, isEnabled: false, isPaused: false, isVisible: false, reduceMotion: false)

    var hasActiveAnimations: Bool { halo.animation(forKey: Self.pulseKey) != nil }
    var haloPresentationOpacity: Float { halo.presentation()?.opacity ?? halo.opacity }
    private(set) var visibleSymbol: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        face.name = "record-face"
        halo.borderWidth = 1
        layer?.addSublayer(halo)
        layer?.addSublayer(face)

        glyph.wantsLayer = true
        glyph.imageScaling = .scaleProportionallyUpOrDown
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        updateGlyph()
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(mode: RecordingIndicatorMode, presentation: AutoRecordPresentation, accent: NSColor) {
        guard self.mode != mode || self.presentation != presentation || self.accent != accent else { return }
        let symbolChanged = self.mode != mode || self.presentation.state != presentation.state
        self.mode = mode
        self.presentation = presentation
        self.accent = accent
        if symbolChanged { updateGlyph() }
        updateAppearance()
        updateAnimation()
    }

    private func updateGlyph() {
        let symbol: String
        switch presentation.state {
        case .idle: symbol = "circle.fill"
        case .paused: symbol = "pause.fill"
        case .recording: symbol = mode.symbol
        }
        glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        visibleSymbol = glyph.image == nil ? nil : symbol
        glyph.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        face.frame = bounds.insetBy(dx: 3, dy: 3)
        face.cornerRadius = min(face.bounds.width, face.bounds.height) / 2
        halo.frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        halo.cornerRadius = min(halo.bounds.width, halo.bounds.height) / 2
        let glyphInset: CGFloat = presentation.isRecording ? 6.5 : 9
        glyph.frame = bounds.insetBy(dx: glyphInset, dy: glyphInset)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAppearance()
        updateAnimation()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let live = presentation.isRecording
            let red = NSColor.systemRed
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            face.backgroundColor = (live ? red : accent.withAlphaComponent(0.08)).cgColor
            face.borderColor = (live ? red : NSColor(Palette.muted)).cgColor
            face.borderWidth = live ? 0 : 1.5
            glyph.contentTintColor = live ? .white : NSColor(Palette.foreground)
            halo.borderColor = red.cgColor
            halo.opacity = live ? 0.35 : 0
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
