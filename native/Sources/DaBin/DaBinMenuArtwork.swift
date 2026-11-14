import AppKit
import SwiftUI

/// AppKit tracks its own action items. Installing a custom view on an action
/// interferes with Return and accessibility activation on some macOS releases.
/// Only the inactive section headings need views; the other rows use
/// attributed titles and the app's icon artwork inside the native item.
@MainActor
enum DaBinMenuArtwork {
    private static let artworkSources = NSMapTable<NSImage, NSImage>.weakToStrongObjects()
    static let pickerID = NSUserInterfaceItemIdentifier("dabin-choice-menu")

    static func owns(_ menu: NSMenu) -> Bool {
        menu.identifier == pickerID || (menu.items.first(where: { !$0.title.isEmpty })
            .map { DaBinMenuHeading.matches($0.title) } ?? false)
    }

    static func apply(to menu: NSMenu, accent: NSColor, dark: Bool, reduceMotion: Bool, bubble: Bool = false) {
        menu.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let type = font(size: 12, weight: .medium)
        menu.font = type
        for item in menu.items {
            if let child = item.submenu { apply(to: child, accent: accent, dark: dark, reduceMotion: reduceMotion, bubble: bubble) }
            guard !item.title.isEmpty, !item.isSeparatorItem, !item.isHidden else { continue }
            if DaBinMenuHeading.matches(item.title) || item.isSectionHeader {
                let row = (item.view as? DaBinMenuHeadingView) ?? DaBinMenuHeadingView(title: item.title)
                row.configure(accent: accent, reduceMotion: reduceMotion, appearance: menu.appearance, bubble: bubble)
                if item.view !== row { item.view = row }
            } else if item.view == nil {
                let existing = item.attributedTitle.flatMap { $0.string == item.title ? $0 : nil }
                let title = NSMutableAttributedString(attributedString: existing ?? NSAttributedString(string: item.title))
                title.addAttribute(.font, value: type, range: NSRange(location: 0, length: title.length))
                item.attributedTitle = title
                if let image = item.image {
                    let original = artworkSources.object(forKey: image) ?? image
                    let styled = icon(for: original, tint: accent, bubble: bubble)
                    artworkSources.setObject(original, forKey: styled)
                    item.image = styled
                }
            }
        }
    }

    static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        guard let rounded = font.fontDescriptor.withDesign(.rounded) else { return font }
        return NSFont(descriptor: rounded, size: size) ?? font
    }
    /// Keep system action rows keyboard-operable and draw the film only around
    /// their symbol. AppKit continues to own selection and highlight colors.
    nonisolated static func paintFilm(in shape: NSBezierPath, tint: NSColor) {
        let stops = [tint.withAlphaComponent(0.43), tint.withAlphaComponent(0.11), tint.withAlphaComponent(0.27)]
        NSGradient(colors: stops)?.draw(in: shape, angle: 68)
        tint.withAlphaComponent(0.62).setStroke()
        shape.lineWidth = 0.65
        shape.stroke()
        let rect = shape.bounds
        let gleam = NSBezierPath()
        gleam.move(to: NSPoint(x: rect.minX + rect.width * 0.18, y: rect.midY + rect.height * 0.31))
        gleam.curve(to: NSPoint(x: rect.minX + rect.width * 0.46, y: rect.midY + rect.height * 0.42),
                    controlPoint1: NSPoint(x: rect.minX + rect.width * 0.24, y: rect.midY + rect.height * 0.43),
                    controlPoint2: NSPoint(x: rect.minX + rect.width * 0.38, y: rect.midY + rect.height * 0.43))
        NSColor.white.withAlphaComponent(0.65).setStroke()
        gleam.lineCapStyle = .round
        gleam.lineWidth = 0.9
        gleam.stroke()
    }

    private static func icon(for original: NSImage, tint: NSColor, bubble: Bool) -> NSImage {
        let size = NSSize(width: 21, height: 21)
        let image = NSImage(size: size, flipped: false) { rect in
            let badge = rect.insetBy(dx: 0.5, dy: 0.5)
            if bubble {
                paintFilm(in: NSBezierPath(ovalIn: badge), tint: tint)
            } else {
                tint.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
            }
            let symbol = original.withSymbolConfiguration(.init(hierarchicalColor: tint)) ?? original
            let intrinsic = symbol.size
            guard intrinsic.width > 0, intrinsic.height > 0 else { return true }
            let scale = min(13 / intrinsic.width, 13 / intrinsic.height)
            let glyph = NSSize(width: intrinsic.width * scale, height: intrinsic.height * scale)
            symbol.draw(in: NSRect(x: rect.midX - glyph.width / 2, y: rect.midY - glyph.height / 2,
                                   width: glyph.width, height: glyph.height))
            return true
        }
        image.accessibilityDescription = original.accessibilityDescription
        return image
    }
}

@MainActor
final class DaBinMenuHeadingView: NSView {
    let title: String
    private var accent = ThemeSettings.accentNSColor(for: ThemeSettings.defaultHex)
    private var reduceMotion = false
    private var bubble = false

    init(title: String) {
        self.title = title
        let width = (title as NSString).size(withAttributes: [.font: DaBinMenuArtwork.font(size: 11, weight: .bold)]).width + 32
        super.init(frame: NSRect(x: 0, y: 0, width: min(350, max(176, width)), height: 28))
        autoresizingMask = [.width]
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(accent: NSColor, reduceMotion: Bool, appearance: NSAppearance?, bubble: Bool = false) {
        self.bubble = bubble
        self.accent = accent
        self.reduceMotion = reduceMotion
        self.appearance = appearance
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.removeAnimation(forKey: "menuEntrance")
        guard window != nil, !reduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.45
        fade.toValue = 1
        fade.duration = 0.14
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "menuEntrance")
    }

    override func draw(_ dirtyRect: NSRect) {
        let tile = bounds.insetBy(dx: 3, dy: 2)
        let type = DaBinMenuArtwork.font(size: 11, weight: .bold)
        if bubble {
            var chip = tile
            chip.size.width = min(tile.width, ceil((title as NSString).size(withAttributes: [.font: type]).width) + 24)
            DaBinMenuArtwork.paintFilm(in: NSBezierPath(roundedRect: chip, xRadius: 14, yRadius: 12), tint: accent)
        } else {
            accent.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 7, yRadius: 7).fill()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(in: NSRect(x: 13, y: 6, width: bounds.width - 24, height: 20),
            withAttributes: [.font: type, .foregroundColor: accent, .paragraphStyle: paragraph])
    }
}
