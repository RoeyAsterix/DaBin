import AppKit
import SwiftUI

/// Source extent is logical geometry, never the size of the AppKit drawing
/// surface. Keep bottom-left AppKit coordinates consistent with top-left pan.
enum CaptureImageViewportGeometry {
    static func regionRect(_ source: CGRect, destination: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: destination.minX + source.minX * scale,
               y: destination.maxY - source.maxY * scale,
               width: source.width * scale, height: source.height * scale)
    }

    static func rect(viewport: CGSize, content: CGSize, scale: CGFloat, pan: CGSize) -> CGRect {
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: (viewport.width - size.width) / 2 + pan.width,
                      y: (viewport.height - size.height) / 2 - pan.height,
                      width: size.width, height: size.height)
    }
}

/// A sharp tile replaces the base over its source extent. Drawing translucent
/// pixels over both images would apply their alpha twice, darkening that area.
/// Clip holes in the base instead, preserving the view's existing background.
enum CaptureImageViewportDrawing {
    static func draw(base: CGImage, region: DecodedCaptureImageRegion?, destination: CGRect,
                     scale: CGFloat, bounds: CGRect, context: CGContext) {
        let tiles = (region?.tiles ?? []).compactMap { tile -> (CGImage, CGRect)? in
            let rect = CaptureImageViewportGeometry.regionRect(tile.sourceRect, destination: destination, scale: scale)
            return rect.intersects(bounds) ? (tile.image, rect) : nil
        }
        context.saveGState()
        context.clip(to: bounds)
        context.interpolationQuality = .high
        context.saveGState()
        if !tiles.isEmpty {
            let uncovered = CGMutablePath()
            uncovered.addRect(bounds)
            // A region plan partitions the source into non-overlapping tiles.
            // Even-odd clipping subtracts their covered rectangles from bounds.
            for (_, rect) in tiles { uncovered.addRect(rect.intersection(bounds)) }
            context.addPath(uncovered)
            context.clip(using: .evenOdd)
        }
        context.draw(base, in: destination)
        context.restoreGState()
        for (image, rect) in tiles { context.draw(image, in: rect) }
        context.restoreGState()
    }
}

@MainActor
struct CaptureImageViewport: NSViewRepresentable {
    let image: NSImage
    let contentSize: CGSize
    let scale: CGFloat
    let pan: CGSize
    let title: String
    var region: DecodedCaptureImageRegion? = nil

    func makeNSView(context: Context) -> CaptureImageViewportView {
        let view = CaptureImageViewportView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: CaptureImageViewportView, context: Context) {
        view.configure(image: image, content: contentSize, scale: scale, pan: pan, title: title, region: region)
    }

    static func dismantleNSView(_ view: CaptureImageViewportView, coordinator: ()) { view.clear() }
}

/// Draw into the viewport's CGContext. No source-sized NSView, scaleEffect, or
/// source-sized destination bitmap is constructed. A fitted base stays visible
/// while finished viewport-region tiles provide native detail over its extent.
@MainActor
final class CaptureImageViewportView: NSView {
    private var representedImage: NSImage?
    private var pixels: CGImage?
    private var region: DecodedCaptureImageRegion?
    private var contentSize = CGSize.zero
    private var scale: CGFloat = 1
    private var pan = CGSize.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("capture-extended-image")
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(image: NSImage, content: CGSize, scale: CGFloat, pan: CGSize, title: String,
                   region: DecodedCaptureImageRegion? = nil) {
        if representedImage !== image {
            representedImage = image
            // The loader constructs this NSImage directly from its finished
            // CGImage. Extract that representation without resizing or decoding.
            pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        self.region = region
        contentSize = content
        self.scale = scale
        self.pan = pan
        setAccessibilityLabel(title)
        needsDisplay = true
    }

    func clear() { pixels = nil; representedImage = nil; region = nil; needsDisplay = true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pixels, let context = NSGraphicsContext.current?.cgContext else { return }
        let destination = CaptureImageViewportGeometry.rect(viewport: bounds.size,
            content: contentSize, scale: scale, pan: pan).offsetBy(dx: bounds.minX, dy: bounds.minY)
        CaptureImageViewportDrawing.draw(base: pixels, region: region, destination: destination,
                                         scale: scale, bounds: bounds, context: context)
    }
}
