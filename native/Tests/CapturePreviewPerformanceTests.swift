import AppKit
import Foundation
import ImageIO

private final class DecodeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var mainThreadCalls = 0
    let release: DispatchSemaphore?
    init(block: Bool = false) { release = block ? DispatchSemaphore(value: 0) : nil }
    var counts: (calls: Int, mainThreadCalls: Int) {
        lock.lock(); defer { lock.unlock() }; return (calls, mainThreadCalls)
    }
    func decode(_ url: URL, size: Int) -> DecodedCapturePreview? {
        lock.lock(); calls += 1; if Thread.isMainThread { mainThreadCalls += 1 }; lock.unlock()
        release?.wait()
        return CapturePreviewImageCache.decode(url, maximumPixelSize: size)
    }
}

/// A deterministic suspended async result, resumed explicitly by each test.
private actor SuspendedPreviewResult<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    var started: Bool { continuation != nil }
    func wait() async -> Value {
        await withCheckedContinuation { continuation = $0 }
    }
    func resume(_ value: Value) { continuation?.resume(returning: value); continuation = nil }
}

private actor RegionDecodeProbe {
    private(set) var calls = 0
    let result: DecodedCaptureImageRegion
    init(result: DecodedCaptureImageRegion) { self.result = result }
    func decode(_ request: CaptureImageRegionRequest) -> DecodedCaptureImageRegion {
        calls += 1
        return result
    }
}

@main @MainActor struct CapturePreviewPerformanceTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !value() { throw NSError(domain: "CapturePreviewPerformanceTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewPerformance-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let url = root.appendingPathComponent("fixture.png")
        try png(width: 2_400, height: 1_600).write(to: url)
        let file = CapturePreviewFileReference(root: root, relativePath: "fixture.png")
        let request = CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "ready")
        let probe = DecodeProbe()
        let cache = CapturePreviewImageCache(decoder: { url, size in probe.decode(url, size: size) })

        let first = await cache.image(for: request)
        try expect(first?.image.width == 600 && first?.image.height == 400,
                   "Large originals are downsampled to the card's bounded pixel size")
        let repeated = await cache.image(for: request)
        try expect(first === repeated && probe.counts.calls == 1,
                   "Repeated card render requests reuse the same decoded image")
        let concurrent = await withTaskGroup(of: DecodedCapturePreview?.self) { group in
            for _ in 0..<24 { group.addTask { await cache.image(for: request) } }
            var count = 0
            for await image in group { if image === first { count += 1 } }
            return count
        }
        try expect(concurrent == 24 && probe.counts.calls == 1,
                   "Many visible cards share one decode for the same file version")
        try expect(probe.counts.mainThreadCalls == 0, "Image decoding never executes on the UI thread")

        let detail = await cache.image(for: CapturePreviewImageRequest(file: file,
            maximumPixelSize: 1_600, revision: "original"))
        try expect(detail?.image.width == 1_600 && [1_066, 1_067].contains(detail?.image.height ?? 0),
                   "Detail images retain a larger bounded decode without allocating the full original")

        // Preserve mtime to prove an atomic replacement still invalidates by inode.
        let modification = try files.attributesOfItem(atPath: url.path)[.modificationDate]!
        try png(width: 1_600, height: 2_400).write(to: url, options: .atomic)
        try files.setAttributes([.modificationDate: modification], ofItemAtPath: url.path)
        let replaced = await cache.image(for: request)
        try expect(replaced?.image.width == 400 && replaced?.image.height == 600 && replaced !== first,
                   "An atomically regenerated thumbnail reloads even when its path and mtime are unchanged")

        let orientedURL = root.appendingPathComponent("orientation.jpg")
        try png(width: 300, height: 100, orientation: 6).write(to: orientedURL)
        let oriented = await cache.image(for: CapturePreviewImageRequest(
            file: CapturePreviewFileReference(root: root, relativePath: "orientation.jpg"),
            maximumPixelSize: 150, revision: "ready"))
        try expect(oriented?.image.width == 50 && oriented?.image.height == 150,
                   "Downsampling honors the image's recorded orientation")

        let svgURL = root.appendingPathComponent("robot.svg")
        guard let svgResource = Bundle.main.url(forResource: "robot", withExtension: "svg") else {
            throw NSError(domain: "Fixture", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The bundled robot.svg regression fixture is missing"])
        }
        try files.copyItem(at: svgResource, to: svgURL)
        let svg = await cache.image(for: CapturePreviewImageRequest(
            file: CapturePreviewFileReference(root: root, relativePath: "robot.svg"),
            maximumPixelSize: 32, revision: "original"))
        try expect(svg?.image.width == 26 && svg?.image.height == 32,
                   "AppKit-supported SVG originals retain a bounded detail preview when ImageIO cannot thumbnail them")
        let hasPaintedPixels: Bool
        if let data = svg?.image.dataProvider?.data, let pixels = CFDataGetBytePtr(data) {
            hasPaintedPixels = stride(from: 3, to: CFDataGetLength(data), by: 4).contains { pixels[$0] > 0 }
        } else { hasPaintedPixels = false }
        try expect(hasPaintedPixels && probe.counts.mainThreadCalls == 0,
                   "The SVG fallback rasterizes visible pixels off the UI thread")

        try files.createSymbolicLink(at: root.appendingPathComponent("link.png"), withDestinationURL: url)
        let unsafe = await cache.image(for: CapturePreviewImageRequest(
            file: CapturePreviewFileReference(root: root, relativePath: "link.png"),
            maximumPixelSize: 600, revision: "ready"))
        try expect(unsafe == nil, "Moving preview reads to a worker preserves archive symlink rejection")
        let traversal = await cache.resolvedURL(for: CapturePreviewFileReference(root: root, relativePath: "../fixture.png"))
        try expect(traversal == nil, "Background resolution preserves archive traversal rejection")
        let missing = await cache.image(for: CapturePreviewImageRequest(
            file: CapturePreviewFileReference(root: root, relativePath: "missing.png"),
            maximumPixelSize: 600, revision: "ready"))
        try expect(missing == nil, "Unavailable images return a stable placeholder result")

        let heldProbe = DecodeProbe(block: true)
        let heldCache = CapturePreviewImageCache(decoder: { url, size in heldProbe.decode(url, size: size) })
        let worker = Task { await heldCache.image(for: request) }
        let deadline = Date().addingTimeInterval(3)
        while heldProbe.counts.calls == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let started = heldProbe.counts.calls == 1
        heldProbe.release?.signal()
        let completed = await worker.value
        try expect(started && heldProbe.counts.mainThreadCalls == 0 && completed != nil,
                   "The main actor remains free to respond while a decoder is deliberately suspended")

        let cancelled = Task { await cache.image(for: request) }
        cancelled.cancel()
        let cancelledImage = await cancelled.value
        try expect(cancelledImage == nil, "An offscreen canceled request cannot publish an image")
        let callsBeforeGeometry = probe.counts.calls
        let originalSize = await cache.metadata(for: file)
        let rotatedSize = await cache.metadata(for: CapturePreviewFileReference(
            root: root, relativePath: "orientation.jpg"))
        try expect(originalSize?.size == CGSize(width: 1_600, height: 2_400) &&
                   rotatedSize?.size == CGSize(width: 100, height: 300),
                   "Geometry reads retain full original dimensions and recorded orientation")
        try expect(probe.counts.calls == callsBeforeGeometry,
                   "Reading geometry does not invoke the raster decoder")
        let svgSize = await cache.metadata(for: CapturePreviewFileReference(root: root, relativePath: "robot.svg"))
        try expect((svgSize?.size.width ?? 0) > 0 && (svgSize?.size.height ?? 0) > 0,
                   "Vector originals retain an authored extent for progressive rasterization")
        let unsafeSize = await cache.metadata(for: CapturePreviewFileReference(root: root, relativePath: "link.png"))
        try expect(unsafeSize == nil, "Geometry reads retain the same symlink protection as pixel reads")
        guard let first, let replaced, let detail else { throw NSError(domain: "Fixture", code: 5) }
        try await checkProgressiveLoading(file: file, first: first, sharp: detail, replacement: replaced)
        try await checkRegionLoading(file: file, first: first)
        try await checkRegionReuse(file: file, first: first)
        try await checkRegionPixels(root: root, cache: cache)
        try await checkCacheBudgets(file: file, sample: first)
        try await checkArchiveRootBound(root: root)
        try checkRegionGeometry()
        try checkTransparentRegionDrawing(file: file)
        try await checkAtomicReplacement(file: file, url: url, cache: cache)
        try files.removeItem(at: url)
        let removedImage = await cache.image(for: request)
        try expect(removedImage == nil, "A missing original cannot return its stale decoded cache entry")
        print("PASS: \(checks) bounded background preview/cache checks; no main-thread decode")
    }

    private static func checkArchiveRootBound(root: URL) async throws {
        let files = FileManager.default
        let cache = CapturePreviewImageCache()
        let limit = CapturePreviewImageCache.maximumArchiveRoots
        let bytes = try png(width: 32, height: 24)
        var references: [CapturePreviewFileReference] = []
        for index in 0..<(limit * 3) {
            let folder = root.appendingPathComponent("private-reader-\(index)", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            try bytes.write(to: folder.appendingPathComponent("fixture.png"))
            references.append(CapturePreviewFileReference(root: folder, relativePath: "fixture.png"))
        }
        for file in references {
            let image = await cache.image(for: CapturePreviewImageRequest(file: file,
                maximumPixelSize: 32, revision: "private-reader"))
            let roots = await cache.retainedArchiveRootCount
            try expect(image?.image.width == 32 && image?.image.height == 24 && roots <= limit,
                       "Distinct private readers decode correctly while archive-root bookkeeping stays bounded")
        }
        let retained = await cache.retainedArchiveRootCount
        try expect(retained == limit, "Archive-root retention stops at its fixed small capacity")

        let outside = root.appendingPathComponent("root-cache-outside", isDirectory: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: false)
        let outsideFile = outside.appendingPathComponent("fixture.png")
        try bytes.write(to: outsideFile)
        // The first root has been evicted; the last is still warm. Both must
        // revalidate paths, rather than trusting a cached object or decoded pixels.
        for file in [references[0], references[references.count - 1]] {
            let leaf = file.root.appendingPathComponent(file.relativePath)
            let reopened = await cache.resolvedURL(for: file)
            try expect(reopened == leaf, "Evicted and warm roots can resolve their original regular file")
            try files.removeItem(at: leaf)
            try files.createSymbolicLink(at: leaf, withDestinationURL: outsideFile)
            let linkedLeaf = await cache.image(for: CapturePreviewImageRequest(file: file,
                maximumPixelSize: 32, revision: "private-reader"))
            try expect(linkedLeaf == nil, "A cached root rejects a replaced leaf symlink before pixel-cache reuse")
            try files.removeItem(at: leaf)
            try files.createDirectory(at: leaf, withIntermediateDirectories: false)
            let directoryLeaf = await cache.resolvedURL(for: file)
            try expect(directoryLeaf == nil, "A cached root repeats the regular-file check on every resolution")
            try files.removeItem(at: leaf)
            try bytes.write(to: leaf)

            let parked = file.root.appendingPathExtension("parked")
            try files.moveItem(at: file.root, to: parked)
            try files.createSymbolicLink(at: file.root, withDestinationURL: outside)
            let linkedRoot = await cache.resolvedURL(for: file)
            try expect(linkedRoot == nil, "A cached archive never trusts a root replaced by a symlink")
            try files.removeItem(at: file.root)
            try files.moveItem(at: parked, to: file.root)
            let restored = await cache.resolvedURL(for: file)
            try expect(restored == leaf, "Restoring the real directory permits fresh safe resolution")
        }
        let successes = await withTaskGroup(of: Bool.self) { group in
            for file in references {
                group.addTask {
                    await cache.resolvedURL(for: file) == file.root.appendingPathComponent(file.relativePath)
                }
            }
            var count = 0
            for await result in group { if result { count += 1 } }
            return count
        }
        let afterConcurrent = await cache.retainedArchiveRootCount
        try expect(successes == references.count && afterConcurrent <= limit,
                   "Concurrent root creation and eviction preserve every in-flight resolution and the capacity bound")
        try expect((try? Data(contentsOf: outsideFile)) == bytes,
                   "Validation and eviction never mutate the outside sentinel")
    }

    private static func waitForStart<Value: Sendable>(_ gate: SuspendedPreviewResult<Value>) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !(await gate.started) && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let started = await gate.started
        try expect(started, "The deliberately suspended progressive request starts")
    }

    private static func checkProgressiveLoading(file: CapturePreviewFileReference,
        first: DecodedCapturePreview, sharp: DecodedCapturePreview, replacement: DecodedCapturePreview) async throws {
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 380, height: 430), content: .zero)
        let pending = SuspendedPreviewResult<DecodedCapturePreview?>()
        let loader = CaptureProgressiveImageLoader(metadataLoader: { _ in CapturePreviewImageMetadata(size: CGSize(width: 10_000, height: 7_500), fileStamp: "fixture") },
            imageLoader: { request in
                if request.maximumPixelSize == 1_600 { return await pending.wait() }
                return request.file == file ? first : replacement
            })
        await loader.prepare(file, zoom: zoom)
        let low = CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "progressive-test", expectedFileStamp: "fixture")
        await loader.load(low, zoom: zoom)
        let firstImage = loader.image
        try expect(firstImage != nil && zoom.contentSize == CGSize(width: 10_000, height: 7_500),
                   "A low-resolution first image keeps the full original canvas geometry")
        zoom.showNative100()
        zoom.setPan(CGSize(width: 140, height: -90))
        let originalPan = zoom.pan
        let high = CapturePreviewImageRequest(file: file, maximumPixelSize: 1_600, revision: "progressive-test", expectedFileStamp: "fixture")
        let growing = Task { await loader.load(high, zoom: zoom) }
        try await waitForStart(pending)
        try expect(loader.image === firstImage && zoom.pan == originalPan && zoom.scale == 1,
                   "An in-flight sharper decode preserves displayed pixels, pan and native scale")
        await pending.resume(sharp)
        await growing.value
        try expect(loader.decodedPixelSize.width == CGFloat(sharp.image.width) && zoom.pan == originalPan &&
                   zoom.scale == 1 && loader.contentSize == CGSize(width: 10_000, height: 7_500),
                   "Sharper pixels replace the image without changing original extent, pan or scale")
        let obsolete = Task { await loader.load(high, zoom: zoom) }
        try await waitForStart(pending)
        let otherFile = CapturePreviewFileReference(root: file.root, relativePath: "orientation.jpg")
        await loader.prepare(otherFile, zoom: zoom)
        try expect(loader.image == nil, "Changing originals clears the prior file's image immediately")
        await loader.load(CapturePreviewImageRequest(file: otherFile, maximumPixelSize: 600, revision: "other", expectedFileStamp: "fixture"), zoom: zoom)
        let replacementImage = loader.image
        await pending.resume(first)
        await obsolete.value
        try expect(replacementImage != nil && loader.image === replacementImage && loader.file == otherFile &&
                   loader.decodedPixelSize.width == CGFloat(replacement.image.width),
                   "A late decode from the previous original cannot overwrite the new image")

        let cancellation = SuspendedPreviewResult<DecodedCapturePreview?>()
        let canceledLoader = CaptureProgressiveImageLoader(metadataLoader: { _ in CapturePreviewImageMetadata(size: CGSize(width: 10_000, height: 7_500), fileStamp: "fixture") },
            imageLoader: { _ in await cancellation.wait() })
        await canceledLoader.prepare(file, zoom: zoom)
        let canceledRequest = Task { await canceledLoader.load(low, zoom: zoom) }
        try await waitForStart(cancellation)
        canceledRequest.cancel()
        await cancellation.resume(first)
        await canceledRequest.value
        try expect(canceledLoader.image == nil, "A canceled progressive decode cannot publish returned pixels")

        let dimensions = SuspendedPreviewResult<CapturePreviewImageMetadata?>()
        let switchedLoader = CaptureProgressiveImageLoader(metadataLoader: { reference in
            reference == file ? await dimensions.wait() : CapturePreviewImageMetadata(size: CGSize(width: 100, height: 300), fileStamp: "other")
        }, imageLoader: { _ in replacement })
        let oldMetadata = Task { await switchedLoader.prepare(file, zoom: zoom) }
        try await waitForStart(dimensions)
        await switchedLoader.prepare(otherFile, zoom: zoom)
        await dimensions.resume(CapturePreviewImageMetadata(size: CGSize(width: 10_000, height: 7_500), fileStamp: "old"))
        await oldMetadata.value
        try expect(switchedLoader.file == otherFile && switchedLoader.contentSize == CGSize(width: 100, height: 300) &&
                   zoom.contentSize == CGSize(width: 100, height: 300),
                   "Late metadata from the previous file cannot replace current geometry")
    }

    private static func checkAtomicReplacement(file: CapturePreviewFileReference, url: URL,
                                               cache: CapturePreviewImageCache) async throws {
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 380, height: 430), content: .zero)
        let loader = CaptureProgressiveImageLoader(metadataLoader: { await cache.metadata(for: $0) },
                                                  imageLoader: { await cache.image(for: $0) })
        await loader.prepare(file, zoom: zoom)
        let oldStamp = loader.fileStamp
        let stale = CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "atomic",
                                               expectedFileStamp: oldStamp)
        try png(width: 900, height: 300).write(to: url, options: .atomic)
        await loader.load(stale, zoom: zoom)
        try expect(loader.image == nil && loader.fileStamp != oldStamp &&
                   loader.contentSize == CGSize(width: 900, height: 300),
                   "Same-path atomic replacement rejects pixels from a different version and refreshes geometry")
        let fresh = CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "atomic",
                                               expectedFileStamp: loader.fileStamp)
        await loader.load(fresh, zoom: zoom)
        try expect(loader.image != nil && loader.decodedPixelSize == CGSize(width: 600, height: 200) &&
                   zoom.contentSize == CGSize(width: 900, height: 300),
                   "The refreshed request renders the replacement in its matching original geometry")
    }

    private static func checkCacheBudgets(file: CapturePreviewFileReference, sample: DecodedCapturePreview) async throws {
        let request = CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "budget")
        let probe = DecodeProbe()
        let cache = CapturePreviewImageCache(byteLimit: sample.cost - 1,
            decoder: { url, size in probe.decode(url, size: size) })
        let first = await cache.image(for: request)
        let second = await cache.image(for: request)
        let retained = await cache.retainedBytes
        try expect(first != nil && second != nil && first !== second && probe.counts.calls == 2 && retained == 0,
                   "A visible preview above the byte budget is returned but never retained by the cache")
        let exact = CapturePreviewImageCache(byteLimit: sample.cost, countLimit: 1)
        let small = await exact.image(for: request)
        let repeated = await exact.image(for: request)
        let exactBytes = await exact.retainedBytes
        try expect(small === repeated && exactBytes <= sample.cost,
                   "The explicit cache budget retains a fitting preview without advisory overrun")
        let large = await exact.image(for: CapturePreviewImageRequest(file: file, maximumPixelSize: 1600, revision: "budget"))
        let afterLarge = await exact.retainedBytes
        try expect(large != nil && afterLarge == exactBytes,
                   "A larger visible image cannot displace the fitting cache with an oversized retained object")
    }

    private static func checkRegionGeometry() throws {
        let content = CGSize(width: 10_000, height: 7_500)
        let viewport = CGSize(width: 1_200, height: 900)
        let center = CaptureImageRegionPlan.make(content: content, viewport: viewport, scale: 1,
            pan: .zero, displayScale: 2, basePixelSize: 1200)!
        try expect(center.tiles.count == 1 && center.tiles[0].pixelWidth == center.tiles[0].width
            && center.tiles[0].pixelHeight == center.tiles[0].height && center.outputBytes < 10 * 1024 * 1024,
                   "Native100 resolves source pixels only for the viewport and a small bounded margin")
        for pan in [CGSize(width: 4_400, height: 3_300), CGSize(width: -4_400, height: -3_300)] {
            let plan = CaptureImageRegionPlan.make(content: content, viewport: viewport, scale: 1,
                pan: pan, displayScale: 2, basePixelSize: 1200)!
            let expected = CGRect(x: pan.width > 0 ? 0 : 8800, y: pan.height > 0 ? 0 : 6600, width: 1200, height: 900)
            let covered = plan.tiles.reduce(CGRect.null) { $0.union($1.rect) }
            try expect(covered.contains(expected) && CGRect(origin: .zero, size: content).contains(covered),
                       "Edge pans cover the visible original exactly without reading outside its extent")
        }
        let split = CaptureImageRegionPlan.make(content: CGSize(width: 9_000, height: 7_000),
            viewport: CGSize(width: 9_000, height: 7_000), scale: 1, pan: .zero,
            displayScale: 2, basePixelSize: 3200)!
        try expect(split.tiles.count > 1 && split.tiles.allSatisfy {
            $0.pixelWidth == $0.width && $0.pixelHeight == $0.height
                && $0.pixelWidth * $0.pixelHeight * 4 <= CaptureImageRegionPlan.maximumTileBytes
        } && split.outputBytes == 9_000 * 7_000 * 4,
                   "Very large viewports split into bounded tiles without reducing native fidelity; aggregate ownership stays explicit")
        try expect(CaptureImageRegionPlan.make(content: content, viewport: viewport, scale: 0.12,
            pan: .zero, displayScale: 1, basePixelSize: 1200) == nil,
                   "Fit uses the complete base preview when it already supplies every display pixel")
        let destination = CaptureImageViewportGeometry.rect(viewport: viewport, content: content, scale: 1, pan: .zero)
        let visible = CaptureImageViewportGeometry.regionRect(CGRect(x: 4400, y: 3300, width: 1200, height: 900),
                                                             destination: destination, scale: 1)
        try expect(visible == CGRect(origin: .zero, size: viewport),
                   "The top-left source crop maps exactly onto the bottom-left AppKit viewport")
        try expect(CaptureImageRegionPlan.make(content: content, viewport: viewport, scale: .nan,
            pan: .zero, displayScale: 2, basePixelSize: 1200) == nil,
                   "Nonfinite geometry cannot request a source-region decode")
    }

    private static func checkRegionLoading(file: CapturePreviewFileReference, first: DecodedCapturePreview) async throws {
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 380, height: 430), content: .zero)
        let gate = SuspendedPreviewResult<DecodedCaptureImageRegion?>()
        let loader = CaptureProgressiveImageLoader(metadataLoader: { _ in
            CapturePreviewImageMetadata(size: CGSize(width: 10_000, height: 7_500), fileStamp: "region")
        }, imageLoader: { _ in first }, regionLoader: { _ in await gate.wait() })
        await loader.prepare(file, zoom: zoom)
        await loader.load(CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "region",
                                                    expectedFileStamp: "region"), zoom: zoom)
        let base = loader.image
        zoom.showNative100()
        zoom.setPan(CGSize(width: 800, height: -100))
        let plan = CaptureImageRegionPlan.make(content: zoom.contentSize, viewport: zoom.viewportSize, scale: 1,
            pan: zoom.pan, displayScale: 2, basePixelSize: 600)!
        let request = CaptureImageRegionRequest(file: file, expectedFileStamp: "region", plan: plan)
        let result = DecodedCaptureImageRegion(request: request, tiles: [.init(image: first.image, sourceRect: plan.tiles[0].rect)])
        let operation = Task { await loader.loadRegion(request, zoom: zoom) }
        try await waitForStart(gate)
        try expect(loader.image === base && loader.region == nil && zoom.scale == 1 && zoom.pan.width == 800,
                   "Region decoding retains the base image, native geometry and pan while suspended")
        await gate.resume(result); await operation.value
        try expect(loader.region === result && loader.image === base && zoom.pan.width == 800,
                   "Finished region pixels overlay the original extent without changing base or zoom")
        let cancelled = Task { await loader.loadRegion(request, zoom: zoom) }
        try await waitForStart(gate)
        cancelled.cancel(); await gate.resume(DecodedCaptureImageRegion(request: request, tiles: [])); await cancelled.value
        try expect(loader.region === result, "Cancellation cannot replace current region tiles with stale output")
        let obsolete = Task { await loader.loadRegion(request, zoom: zoom) }
        try await waitForStart(gate)
        let other = CapturePreviewFileReference(root: file.root, relativePath: "other-region.png")
        await loader.prepare(other, zoom: zoom)
        await gate.resume(result); await obsolete.value
        try expect(loader.region == nil && loader.file == other, "An old file's delayed tile cannot appear over new geometry")
    }

    private static func checkRegionReuse(file: CapturePreviewFileReference, first: DecodedCapturePreview) async throws {
        let source = CGRect(x: 4_000, y: 3_000, width: 128, height: 128)
        let pixels = first.image.cropping(to: CGRect(x: 0, y: 0, width: 128, height: 128))!
        func request(x: Int = 4_040, stamp: String = "reuse", pixelSide: Int = 64,
                     file target: CapturePreviewFileReference? = nil) -> CaptureImageRegionRequest {
            CaptureImageRegionRequest(file: target ?? file, expectedFileStamp: stamp,
                plan: CaptureImageRegionPlan(tiles: [.init(x: x, y: 3_030, width: 64, height: 64,
                                                           pixelWidth: pixelSide, pixelHeight: pixelSide)]))
        }
        let original = CaptureImageRegionRequest(file: file, expectedFileStamp: "reuse",
            plan: CaptureImageRegionPlan(tiles: [.init(x: 4_000, y: 3_000, width: 128, height: 128,
                                                       pixelWidth: 128, pixelHeight: 128)]))
        let region = DecodedCaptureImageRegion(request: original, tiles: [.init(image: pixels, sourceRect: source)])
        let probe = RegionDecodeProbe(result: region)
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 380, height: 430), content: .zero)
        let loader = CaptureProgressiveImageLoader(metadataLoader: { _ in
            CapturePreviewImageMetadata(size: CGSize(width: 10_000, height: 7_500), fileStamp: "reuse")
        }, imageLoader: { _ in first }, regionLoader: { await probe.decode($0) })
        await loader.prepare(file, zoom: zoom)
        await loader.load(CapturePreviewImageRequest(file: file, maximumPixelSize: 600, revision: "reuse",
                                                    expectedFileStamp: "reuse"), zoom: zoom)
        await loader.loadRegion(original, zoom: zoom)
        zoom.showNative100(); zoom.setPan(CGSize(width: 300, height: -100))
        let image = loader.image, pan = zoom.pan
        await loader.loadRegion(request(), zoom: zoom)
        let calls = await probe.calls
        try expect(calls == 1 && loader.region === region && loader.image === image
            && zoom.scale == 1 && zoom.pan == pan,
            "A tighter native-resolution viewport reuses the same pixels without another decode or geometry change")
        try expect(!region.satisfies(request(x: 4_100)) && !region.satisfies(request(pixelSide: 128)),
            "Uncovered source pixels and insufficient native pixel density require a new region")
        let other = CapturePreviewFileReference(root: file.root, relativePath: "different-original.png")
        try expect(!region.satisfies(request(stamp: "replacement")) && !region.satisfies(request(file: other)),
            "A different original or atomic replacement cannot reuse prior pixels")
        await loader.loadRegion(nil, zoom: zoom)
        try expect(loader.region == nil && loader.image === image,
            "Returning to a base-only Fit releases sharp tiles while keeping its visible image")
        let context = CGContext(data: nil, width: 1_536, height: 1_536, bitsPerComponent: 8,
            bytesPerRow: 1_536 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let large = DecodedCaptureImageRegion(request: original, tiles: [.init(image: context.makeImage()!,
            sourceRect: CGRect(x: 4_000, y: 3_000, width: 1_536, height: 1_536))])
        try expect(!large.satisfies(request()),
            "A tiny viewport does not retain more than the bounded reuse allowance of old sharp pixels")
    }

    private static func checkTransparentRegionDrawing(file: CapturePreviewFileReference) throws {
        func context(_ width: Int, _ height: Int) -> CGContext {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        let source = context(32, 32)
        for y in stride(from: 0, to: 32, by: 4) {
            for x in stride(from: 0, to: 32, by: 4) where (x + y) % 8 == 0 {
                source.setFillColor(CGColor(red: 0.9, green: 0.15, blue: 0.25, alpha: 0.4))
                source.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        let image = source.makeImage()!
        let tile = CaptureImageRegionTile(x: 8, y: 8, width: 16, height: 16, pixelWidth: 16, pixelHeight: 16)
        let request = CaptureImageRegionRequest(file: file, expectedFileStamp: "transparent-fixture",
                                               plan: CaptureImageRegionPlan(tiles: [tile]))
        let region = DecodedCaptureImageRegion(request: request,
            tiles: [.init(image: image.cropping(to: tile.rect)!, sourceRect: tile.rect)])
        for offset in [CGPoint.zero, CGPoint(x: -13, y: -15)] {
            let expected = context(32, 32)
            let actual = context(32, 32)
            let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
            for target in [expected, actual] {
                target.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.75, alpha: 1))
                target.fill(bounds)
                target.interpolationQuality = .high
            }
            let destination = CGRect(origin: offset, size: bounds.size)
            // The independent reference composites the source exactly once.
            expected.draw(image, in: destination)
            CaptureImageViewportDrawing.draw(base: image, region: region, destination: destination,
                                             scale: 1, bounds: bounds, context: actual)
            let expectedBytes = Data(bytes: expected.data!, count: 32 * 32 * 4)
            let actualBytes = Data(bytes: actual.data!, count: 32 * 32 * 4)
            try expect(actualBytes == expectedBytes,
                       "Transparent and translucent tiles match a single source composite, including partial edge pans")
        }
    }

    private static func rasterBytes(_ image: CGImage) -> Data {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }

    private static func checkRegionPixels(root: URL, cache: CapturePreviewImageCache) async throws {
        let width = 96, height = 64
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                let index = (y * width + x) * 4
                pixels[index] = UInt8(x * 2); pixels[index + 1] = UInt8(y * 3)
                pixels[index + 2] = 91; pixels[index + 3] = 255
            } }
        }
        let original = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        for orientation in 1...8 {
            let url = root.appendingPathComponent("region-\(orientation).tiff")
            let encoded = NSMutableData()
            let destination = CGImageDestinationCreateWithData(encoded, "public.tiff" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, original, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            try expect(CGImageDestinationFinalize(destination), "Write the isolated lossless orientation fixture")
            try (encoded as Data).write(to: url)
            let file = CapturePreviewFileReference(root: root, relativePath: url.lastPathComponent)
            let metadata = await cache.metadata(for: file)!
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let reference = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 96
            ] as CFDictionary)!
            let tile = CaptureImageRegionTile(x: 12, y: 17, width: 24, height: 16, pixelWidth: 24, pixelHeight: 16)
            let request = CaptureImageRegionRequest(file: file, expectedFileStamp: metadata.fileStamp,
                                                   plan: CaptureImageRegionPlan(tiles: [tile]))
            let actual = await cache.region(for: request)
            let expected = rasterBytes(reference.cropping(to: tile.rect)!)
            let actualBytes = actual.map { rasterBytes($0.tiles[0].image) }
            try expect(actualBytes == expected && actual?.tiles[0].sourceRect == tile.rect,
                       "Orientation \(orientation): source-region pixels exactly match ImageIO's independently transformed reference crop")
            try expect(actual?.cost == 24 * 16 * 4,
                       "The decoder returns only the requested cropped raster, without retaining the original image")
            try (encoded as Data).write(to: url, options: .atomic)
            let stale = await cache.region(for: request)
            try expect(stale == nil, "An atomically replaced original cannot return tiles for an old geometry stamp")
        }
    }

    private static func png(width: Int, height: Int, orientation: Int? = nil) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithData(
            data, (orientation == nil ? "public.png" : "public.jpeg") as CFString, 1, nil) else {
            throw NSError(domain: "Fixture", code: 2)
        }
        let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "Fixture", code: 3) }
        return data as Data
    }
}
