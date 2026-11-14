import AppKit
import Combine

/// The original extent belongs to the canvas. The decoded bitmap is only a
/// replaceable rendering of that extent, so sharper pixels never change zoom.
enum CaptureImageResolution {
    static let maximumDecodePixels = 3_200
    private static let buckets = [600, 1_200, 1_600, 2_400, 3_200]

    static func maximumPixelSize(content: CGSize, scale: CGFloat, displayScale: CGFloat) -> Int? {
        guard content.width.isFinite, content.height.isFinite,
              content.width > 0, content.height > 0,
              scale.isFinite, scale > 0, displayScale.isFinite, displayScale > 0 else { return nil }
        let longestSide = max(content.width, content.height)
        let ceiling = Int(min(CGFloat(maximumDecodePixels), ceil(longestSide)))
        let required = min(CGFloat(ceiling), longestSide * scale * displayScale)
        return min(ceiling, buckets.first { CGFloat($0) >= required } ?? maximumDecodePixels)
    }
}

/// Cancels obsolete requests without blanking an already visible image. ImageIO
/// itself is synchronous; cancellation rejects its result after it returns.
@MainActor
final class CaptureProgressiveImageLoader: ObservableObject {
    typealias MetadataLoader = @Sendable (CapturePreviewFileReference) async -> CapturePreviewImageMetadata?
    typealias ImageLoader = @Sendable (CapturePreviewImageRequest) async -> DecodedCapturePreview?
    typealias RegionLoader = @Sendable (CaptureImageRegionRequest) async -> DecodedCaptureImageRegion?

    @Published private(set) var file: CapturePreviewFileReference?
    @Published private(set) var contentSize = CGSize.zero
    @Published private(set) var image: NSImage?
    @Published private(set) var region: DecodedCaptureImageRegion?
    @Published private(set) var loadError: String?
    private(set) var decodedPixelSize = CGSize.zero
    private(set) var fileStamp: String?

    private let metadataLoader: MetadataLoader
    private let imageLoader: ImageLoader
    private let regionLoader: RegionLoader
    private var activeRegionRequest: CaptureImageRegionRequest?
    private var generation = 0
    private var activeRequest: CapturePreviewImageRequest?

    init(metadataLoader: @escaping MetadataLoader = { await CapturePreviewImageCache.shared.metadata(for: $0) },
         imageLoader: @escaping ImageLoader = { await CapturePreviewImageCache.shared.image(for: $0) },
         regionLoader: @escaping RegionLoader = { await CapturePreviewImageCache.shared.region(for: $0) }) {
        self.metadataLoader = metadataLoader
        self.imageLoader = imageLoader
        self.regionLoader = regionLoader
    }

    func prepare(_ file: CapturePreviewFileReference, zoom: CaptureZoomState) async {
        generation &+= 1
        let expectedGeneration = generation
        self.file = file
        loadError = nil
        fileStamp = nil
        activeRequest = nil
        activeRegionRequest = nil
        region = nil
        image = nil
        decodedPixelSize = .zero
        contentSize = .zero
        let metadata = await metadataLoader(file)
        guard !Task.isCancelled, generation == expectedGeneration, self.file == file else { return }
        guard let metadata else {
            loadError = "The saved image could not be read."
            return
        }
        install(metadata, zoom: zoom)
    }

    func load(_ request: CapturePreviewImageRequest, zoom: CaptureZoomState) async {
        guard request.file == file, request.expectedFileStamp == fileStamp,
              contentSize.width > 0 else { return }
        let expectedGeneration = generation
        activeRequest = request
        if image != nil {
            // A gesture can cross several buckets. Keep its existing pixels
            // while waiting for the latest request to settle.
            do { try await Task.sleep(for: .milliseconds(120)) }
            catch { return }
        }
        guard !Task.isCancelled, generation == expectedGeneration,
              activeRequest == request, request.file == file else { return }
        let decoded = await imageLoader(request)
        guard !Task.isCancelled, generation == expectedGeneration,
              activeRequest == request, request.file == file else { return }
        guard let decoded else {
            if image == nil { loadError = "The image preview could not be loaded." }
            // An atomic replacement must not put new pixels into old geometry.
            // Refresh only after a failed request; never add an idle file scan.
            guard let metadata = await metadataLoader(request.file), !Task.isCancelled,
                  generation == expectedGeneration, activeRequest == request,
                  metadata.fileStamp != fileStamp else { return }
            generation &+= 1
            activeRequest = nil
            activeRegionRequest = nil
            region = nil
            image = nil
            decodedPixelSize = .zero
            install(metadata, zoom: zoom)
            return
        }
        loadError = nil
        decodedPixelSize = CGSize(width: decoded.image.width, height: decoded.image.height)
        image = NSImage(cgImage: decoded.image, size: decodedPixelSize)
    }

    func loadRegion(_ request: CaptureImageRegionRequest?, zoom: CaptureZoomState) async {
        activeRegionRequest = request
        guard let request else { region = nil; return }
        guard request.file == file, request.expectedFileStamp == fileStamp else { return }
        // PNG cropping can still decode the whole compressed source. A tighter
        // viewport already covered by sharp pixels must not repeat that work.
        if let region, region.satisfies(request) { return }
        let expectedGeneration = generation
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard !Task.isCancelled, generation == expectedGeneration, activeRegionRequest == request else { return }
        let decoded = await regionLoader(request)
        guard !Task.isCancelled, generation == expectedGeneration, activeRegionRequest == request else { return }
        guard let decoded else {
            guard let metadata = await metadataLoader(request.file), !Task.isCancelled,
                  generation == expectedGeneration, activeRegionRequest == request,
                  metadata.fileStamp != fileStamp else { return }
            generation &+= 1
            activeRequest = nil
            activeRegionRequest = nil
            image = nil
            region = nil
            decodedPixelSize = .zero
            install(metadata, zoom: zoom)
            return
        }
        guard decoded.request == request else { return }
        region = decoded
    }

    private func install(_ metadata: CapturePreviewImageMetadata, zoom: CaptureZoomState) {
        let size = metadata.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            loadError = "The saved image has no readable dimensions."
            return
        }
        loadError = nil
        // Publish geometry only after Fit is correct, avoiding a speculative
        // maximum-resolution first request at the old scale.
        zoom.updateGeometry(viewport: zoom.viewportSize, content: size)
        fileStamp = metadata.fileStamp
        contentSize = size
    }
}
