import AppKit
import ImageIO

/// All rectangles use oriented source pixels with a top-left origin. Tiles have
/// integral source extents and never lower native pixel density to meet a limit.
struct CaptureImageRegionTile: Hashable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct CaptureImageRegionPlan: Hashable, Sendable {
    static let maximumTileSide = 4_096
    static let maximumTileBytes = maximumTileSide * maximumTileSide * 4
    let tiles: [CaptureImageRegionTile]
    var outputBytes: Int { tiles.reduce(0) { $0 + $1.pixelWidth * $1.pixelHeight * 4 } }

    static func make(content: CGSize, viewport: CGSize, scale: CGFloat, pan: CGSize,
                     displayScale: CGFloat, basePixelSize: Int) -> Self? {
        let values = [content.width, content.height, viewport.width, viewport.height, scale, displayScale]
        guard values.allSatisfy({ $0.isFinite && $0 > 0 }),
              pan.width.isFinite, pan.height.isFinite,
              max(content.width, content.height) <= CGFloat(Int32.max) else { return nil }
        let density = min(1, scale * displayScale)
        guard density > CGFloat(basePixelSize) / max(content.width, content.height) else { return nil }
        // Stable density buckets avoid restarting decoding on every pinch tick.
        let pixelScale: CGFloat = density <= 0.25 ? 0.25 : (density <= 0.5 ? 0.5 : 1)
        let visible = CGRect(x: (content.width - viewport.width / scale) / 2 - pan.width / scale,
                             y: (content.height - viewport.height / scale) / 2 - pan.height / scale,
                             width: viewport.width / scale, height: viewport.height / scale)
            .intersection(CGRect(origin: .zero, size: content))
        guard !visible.isNull, !visible.isEmpty else { return nil }
        // A small source-aligned margin lets short pans reuse an existing tile.
        let quantum: CGFloat = 128
        let left = max(0, floor(visible.minX / quantum) * quantum - quantum)
        let top = max(0, floor(visible.minY / quantum) * quantum - quantum)
        let right = min(content.width, ceil(visible.maxX / quantum) * quantum + quantum)
        let bottom = min(content.height, ceil(visible.maxY / quantum) * quantum + quantum)
        let span = Int(CGFloat(maximumTileSide) / pixelScale)
        var tiles: [CaptureImageRegionTile] = []
        for y in stride(from: Int(top), to: Int(ceil(bottom)), by: span) {
            for x in stride(from: Int(left), to: Int(ceil(right)), by: span) {
                let width = min(span, Int(ceil(right)) - x)
                let height = min(span, Int(ceil(bottom)) - y)
                tiles.append(CaptureImageRegionTile(x: x, y: y, width: width, height: height,
                    pixelWidth: Int(ceil(CGFloat(width) * pixelScale)),
                    pixelHeight: Int(ceil(CGFloat(height) * pixelScale))))
            }
        }
        return tiles.isEmpty ? nil : Self(tiles: tiles)
    }
}

struct CaptureImageRegionRequest: Hashable, Sendable {
    let file: CapturePreviewFileReference
    let expectedFileStamp: String
    let plan: CaptureImageRegionPlan
}

final class DecodedCaptureImageRegion: @unchecked Sendable {
    struct Tile {
        let image: CGImage
        let sourceRect: CGRect
    }
    let request: CaptureImageRegionRequest
    let tiles: [Tile]
    init(request: CaptureImageRegionRequest, tiles: [Tile]) { self.request = request; self.tiles = tiles }
    /// Visible ownership is separate from the thumbnail cache budget. A viewport
    /// larger than one tile can own multiple tiles at full source fidelity.
    var cost: Int { tiles.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height } }

    /// Zooming further into an existing sharp tile needs no new original decode.
    /// Reuse only complete source coverage at sufficient density, and do not keep
    /// a large old viewport alive merely to show a very small part of it.
    func satisfies(_ next: CaptureImageRegionRequest) -> Bool {
        guard request.file == next.file, request.expectedFileStamp == next.expectedFileStamp,
              !next.plan.tiles.isEmpty, !tiles.isEmpty else { return false }
        let usefulBytes = next.plan.outputBytes
        let reuseLimit = usefulBytes > Int.max / 4 ? Int.max : max(8 * 1_024 * 1_024, usefulBytes * 4)
        guard cost <= reuseLimit else { return false }
        return next.plan.tiles.allSatisfy { needed in
            guard needed.width > 0, needed.height > 0,
                  needed.pixelWidth > 0, needed.pixelHeight > 0 else { return false }
            return tiles.contains { current in
                current.sourceRect.contains(needed.rect)
                    && CGFloat(current.image.width) / current.sourceRect.width
                        >= CGFloat(needed.pixelWidth) / CGFloat(needed.width)
                    && CGFloat(current.image.height) / current.sourceRect.height
                        >= CGFloat(needed.pixelHeight) / CGFloat(needed.height)
            }
        }
    }
}

enum CaptureImageRegionDecoder {
    /// EXIF's eight transforms in top-left source coordinates. Applying this
    /// transform in the small output context avoids a full-size rotated bitmap.
    static func orientationTransform(_ orientation: Int, raw: CGSize) -> CGAffineTransform {
        switch orientation {
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: raw.width, ty: 0)
        case 3: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: raw.width, ty: raw.height)
        case 4: return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: raw.height)
        case 5: return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 6: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: raw.height, ty: 0)
        case 7: return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: raw.height, ty: raw.width)
        case 8: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: raw.width)
        default: return .identity
        }
    }

    static func decode(_ url: URL, request: CaptureImageRegionRequest) -> DecodedCaptureImageRegion? {
        guard !Task.isCancelled else { return nil }
        let options = [kCGImageSourceShouldCache: false, kCGImageSourceShouldCacheImmediately: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            return vectorRegion(url, request: request)
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let raw = CGSize(width: image.width, height: image.height)
        let transform = orientationTransform(orientation, raw: raw)
        var result: [DecodedCaptureImageRegion.Tile] = []
        for tile in request.plan.tiles {
            guard !Task.isCancelled else { return nil }
            let decoded: CGImage? = autoreleasepool {
                let cropRect = tile.rect.applying(transform.inverted()).integral
                    .intersection(CGRect(origin: .zero, size: raw))
                // Crop BEFORE drawing. Drawing the lazy full image into a clipped
                // context can allocate another full-image decode in ImageIO.
                guard !cropRect.isEmpty, let crop = image.cropping(to: cropRect),
                      let context = context(for: tile) else { return nil }
                context.translateBy(x: 0, y: CGFloat(tile.pixelHeight))
                context.scaleBy(x: CGFloat(tile.pixelWidth) / tile.rect.width,
                                y: -CGFloat(tile.pixelHeight) / tile.rect.height)
                context.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
                context.concatenate(transform)
                context.translateBy(x: cropRect.minX, y: cropRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(crop, in: CGRect(origin: .zero, size: cropRect.size))
                return context.makeImage()
            }
            guard !Task.isCancelled, let decoded else { return nil }
            result.append(.init(image: decoded, sourceRect: tile.rect))
        }
        return DecodedCaptureImageRegion(request: request, tiles: result)
    }

    private static func context(for tile: CaptureImageRegionTile) -> CGContext? {
        guard tile.pixelWidth > 0, tile.pixelHeight > 0,
              tile.pixelWidth <= CaptureImageRegionPlan.maximumTileSide,
              tile.pixelHeight <= CaptureImageRegionPlan.maximumTileSide else { return nil }
        let context = CGContext(data: nil, width: tile.pixelWidth, height: tile.pixelHeight,
            bitsPerComponent: 8, bytesPerRow: tile.pixelWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        return context
    }

    private static func vectorRegion(_ url: URL, request: CaptureImageRegionRequest) -> DecodedCaptureImageRegion? {
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
        var result: [DecodedCaptureImageRegion.Tile] = []
        for tile in request.plan.tiles {
            guard !Task.isCancelled, let context = context(for: tile) else { return nil }
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: CGRect(x: 0, y: 0, width: tile.pixelWidth, height: tile.pixelHeight),
                       from: CGRect(x: tile.rect.minX, y: image.size.height - tile.rect.maxY,
                                    width: tile.rect.width, height: tile.rect.height),
                       operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.current = previous
            guard let pixels = context.makeImage() else { return nil }
            result.append(.init(image: pixels, sourceRect: tile.rect))
        }
        return Task.isCancelled ? nil : DecodedCaptureImageRegion(request: request, tiles: result)
    }
}
