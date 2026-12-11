import AppKit
import Combine
import AVKit
import ImageIO
import SwiftUI

/// Well-known cover entries stored inside a saved document. No embedded links
/// are resolved, and no member of the package is extracted onto disk.
enum SavedDocumentCover {
    static func members(forExtension ext: String) -> [String] {
        switch ext.lowercased() {
        case "docx", "pptx", "xlsx": ["docProps/thumbnail.jpeg", "docProps/thumbnail.jpg", "docProps/thumbnail.png"]
        case "key", "pages", "numbers": ["preview.jpg", "preview.png", "preview-web.jpg", "QuickLook/Thumbnail.jpg"]
        case "odt", "odp", "ods": ["Thumbnails/thumbnail.png"]
        case "sketch": ["previews/preview.png"]
        default: []
        }
    }

    static func image(in data: Data, members: [String], maximumPixelSize: Int) -> DecodedCapturePreview? {
        guard let cover = LocalDOCXTextExtractor.readCover(from: data, memberNames: members),
              let source = CGImageSourceCreateWithData(cover as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, ["public.jpeg", "public.png"].contains(type)
        else { return nil }
        return CapturePreviewImageCache.thumbnail(source, maximumPixelSize: maximumPixelSize)
    }
}

/// Immutable inputs keep archive validation and image decoding out of view bodies.
struct CapturePreviewFileReference: Hashable, Sendable {
    let root: URL
    let relativePath: String

    @MainActor static func thumbnail(store: CaptureStore, capture: Capture) -> Self? {
        guard let path = capture.thumbnailRelativePath,
              path == "Previews/\(capture.id.uuidString)/thumbnail.png" else { return nil }
        return Self(root: store.root, relativePath: path)
    }

    @MainActor static func original(store: CaptureStore, capture: Capture) -> Self? {
        guard let path = capture.attachmentRelativePath else { return nil }
        let filename = capture.originalFilename ?? ""
        let legacy = "Originals/\(capture.id.uuidString)/\(CaptureClassifier.storageFilename(filename))"
        let current = try? DailyArchive.originalRelativePath(id: capture.id, capturedAt: capture.capturedAt,
            captureDay: capture.captureDay, utcOffset: capture.captureUTCOffsetSeconds, filename: filename)
        guard path == legacy || path == current || ProjectFileArchive.ownsOriginal(path, id: capture.id,
            day: capture.captureDay, kind: capture.kind, filename: filename) else { return nil }
        return Self(root: store.root, relativePath: path)
    }
}

struct CapturePreviewImageRequest: Hashable, Sendable {
    let file: CapturePreviewFileReference
    let maximumPixelSize: Int
    /// A regenerated thumbnail keeps its path, but changes preview state.
    let revision: String
    /// Progressive pixels must belong to the same file version as their geometry.
    let expectedFileStamp: String?

    init(file: CapturePreviewFileReference, maximumPixelSize: Int, revision: String,
         expectedFileStamp: String? = nil) {
        self.file = file
        self.maximumPixelSize = maximumPixelSize
        self.revision = revision
        self.expectedFileStamp = expectedFileStamp
    }
}

struct CapturePreviewImageMetadata: Sendable, Equatable {
    let size: CGSize
    let fileStamp: String
}

/// CGImage is immutable after decoding, and can cross back to the view safely.
final class DecodedCapturePreview: @unchecked Sendable {
    let image: CGImage
    init(image: CGImage) { self.image = image }
    var cost: Int { image.bytesPerRow * image.height }
}

/// Each renderer owns a small working set. Visible images can outlive eviction.
struct CapturePreviewFrameCache<Value> {
    private let byteLimit: Int
    private let countLimit: Int
    private var entries: [String: (value: Value, cost: Int)] = [:]
    private var recency: [String] = []
    private(set) var retainedBytes = 0

    init(byteLimit: Int, countLimit: Int) {
        self.byteLimit = max(0, byteLimit)
        self.countLimit = max(0, countLimit)
    }

    mutating func value(for key: String) -> Value? {
        guard let entry = entries[key] else { return nil }
        recency.removeAll { $0 == key }
        recency.append(key)
        return entry.value
    }

    mutating func insert(_ value: Value, cost: Int, for key: String) {
        if let previous = entries.removeValue(forKey: key) {
            retainedBytes -= previous.cost
            recency.removeAll { $0 == key }
        }
        guard cost >= 0, cost <= byteLimit, countLimit > 0 else { return }
        while entries.count >= countLimit || retainedBytes > byteLimit - cost {
            let oldest = recency.removeFirst()
            if let removed = entries.removeValue(forKey: oldest) { retainedBytes -= removed.cost }
        }
        entries[key] = (value, cost)
        retainedBytes += cost
        recency.append(key)
    }
}

/// Serial background decoding avoids both repeated main-thread reads during
/// scrolling and a burst of full-size image allocations when a grid appears.
actor CapturePreviewImageCache {
    typealias Decoder = @Sendable (URL, Int) -> DecodedCapturePreview?
    static let shared = CapturePreviewImageCache()
    private var images: CapturePreviewFrameCache<DecodedCapturePreview>
    var retainedBytes: Int { images.retainedBytes }
    private let decoder: Decoder
    static let maximumArchiveRoots = 16
    var retainedArchiveRootCount: Int { archives.count }
    private var archives: [URL: DailyArchive] = [:]
    private var archiveRecency: [URL] = []

    init(byteLimit: Int = 32 * 1_024 * 1_024, countLimit: Int = 128, decoder: Decoder? = nil) {
        images = CapturePreviewFrameCache(byteLimit: byteLimit, countLimit: countLimit)
        self.decoder = decoder ?? { url, size in Self.decode(url, maximumPixelSize: size) }
    }

    func resolvedURL(for file: CapturePreviewFileReference) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let archive: DailyArchive
        if let existing = archives[file.root] { archive = existing }
        else {
            let created = await DailyArchive(root: file.root)
            // Initialization crosses actors; another request may have filled this root.
            archive = archives[file.root] ?? created
            archives[file.root] = archive
        }
        archiveRecency.removeAll { $0 == file.root }
        archiveRecency.append(file.root)
        while archiveRecency.count > Self.maximumArchiveRoots {
            archives.removeValue(forKey: archiveRecency.removeFirst())
        }
        // Eviction releases only the cache reference. This request still owns its
        // archive, and every access rechecks root/components and regular-file type.
        guard !Task.isCancelled, let url = try? archive.safeURL(file.relativePath),
              (try? OriginalFileStorage.validateRegularFile(url)) != nil else { return nil }
        return url
    }

    /// Read oriented geometry without allocating a full raster. The same safe
    /// archive resolution and replacement checks used for pixels apply here.
    func metadata(for file: CapturePreviewFileReference) async -> CapturePreviewImageMetadata? {
        guard let url = await resolvedURL(for: file), !Task.isCancelled,
              let stamp = Self.fileStamp(url) else { return nil }
        let size: CGSize? = autoreleasepool {
            if let source = CGImageSourceCreateWithURL(url as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let size = CGSize(width: width.doubleValue, height: height.doubleValue)
                return (5...8).contains(orientation)
                    ? CGSize(width: size.height, height: size.width) : size
            }
            // Preserve AppKit-supported vector formats such as SVG. Their
            // authored extent is available before bounded rasterization.
            return NSImage(contentsOf: url)?.size
        }
        guard !Task.isCancelled, Self.fileStamp(url) == stamp, let size,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return CapturePreviewImageMetadata(size: size, fileStamp: stamp)
    }

    func image(for request: CapturePreviewImageRequest) async -> DecodedCapturePreview? {
        guard let url = await resolvedURL(for: request.file), !Task.isCancelled,
              let stamp = Self.fileStamp(url),
              request.expectedFileStamp == nil || request.expectedFileStamp == stamp else { return nil }
        let key = "\(url.path)|\(request.maximumPixelSize)|\(stamp)"
        if let cached = images.value(for: key) { return cached }
        let decoded = autoreleasepool { decoder(url, request.maximumPixelSize) }
        guard !Task.isCancelled, let decoded, Self.fileStamp(url) == stamp else { return nil }
        images.insert(decoded, cost: decoded.cost, for: key)
        return decoded
    }

    /// Uses the same serial worker as base previews, so scrolling and zooming
    /// cannot launch simultaneous large ImageIO decodes. Region tiles are owned
    /// only by the visible loader; they never enter the thumbnail cache.
    func region(for request: CaptureImageRegionRequest) async -> DecodedCaptureImageRegion? {
        guard let url = await resolvedURL(for: request.file), !Task.isCancelled,
              Self.fileStamp(url) == request.expectedFileStamp else { return nil }
        let decoded = autoreleasepool { CaptureImageRegionDecoder.decode(url, request: request) }
        guard !Task.isCancelled, Self.fileStamp(url) == request.expectedFileStamp else { return nil }
        return decoded
    }

    private nonisolated static func fileStamp(_ url: URL) -> String? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = values[.modificationDate] as? Date,
              let size = values[.size] as? NSNumber else { return nil }
        // Atomic replacements can share a path and size. Include the inode and
        // creation date as well as modification time before reusing a decode.
        return "\(modified.timeIntervalSince1970):\(size):\(values[.systemFileNumber] ?? ""):\(values[.creationDate] ?? "")"
    }

    nonisolated static func decode(_ url: URL, maximumPixelSize: Int) -> DecodedCapturePreview? {
        guard maximumPixelSize > 0 else { return nil }
        let maximumPixelSize = min(maximumPixelSize, CaptureImageResolution.maximumDecodePixels)
        let members = SavedDocumentCover.members(forExtension: url.pathExtension)
        if !members.isEmpty {
            guard let data = try? LocalMetadataReader.read(url, maximumBytes: LocalDOCXTextExtractor.maximumBytes) else { return nil }
            return SavedDocumentCover.image(in: data, members: members, maximumPixelSize: maximumPixelSize)
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let image = thumbnail(source, maximumPixelSize: maximumPixelSize) { return image }
        return rasterizeAppKitImage(NSImage(contentsOf: url), maximumPixelSize: maximumPixelSize)
    }

    nonisolated static func thumbnail(_ source: CGImageSource, maximumPixelSize: Int) -> DecodedCapturePreview? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(DecodedCapturePreview.init)
    }

    nonisolated static func rasterizeAppKitImage(_ source: NSImage?, maximumPixelSize: Int) -> DecodedCapturePreview? {
        // AppKit also understands vector formats such as SVG that ImageIO cannot
        // thumbnail. Rasterize the local image here, while still on the worker;
        // the main actor receives only the finished, bounded CGImage.
        guard let image = source, maximumPixelSize > 0, image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maximumPixelSize) / max(image.size.width, image.size.height))
        let width = max(1, Int((image.size.width * scale).rounded(.down)))
        let height = max(1, Int((image.size.height * scale).rounded(.down)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let previousContext = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previousContext }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)),
                   from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
        guard let rendered = context.makeImage() else { return nil }
        return DecodedCapturePreview(image: rendered)
    }
}

@MainActor
struct CachedCapturePreviewImage<Placeholder: View>: View {
    let request: CapturePreviewImageRequest?
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                FittedPreviewImage(image: image)
                    .preference(key: CaptureDetailMediaAspect.self, value: image.size.height > 0
                        ? image.size.width / image.size.height : nil)
            }
            else { placeholder() }
        }
        .task(id: request) {
            image = nil
            guard let request, let decoded = await CapturePreviewImageCache.shared.image(for: request),
                  !Task.isCancelled else { return }
            image = NSImage(cgImage: decoded.image,
                size: NSSize(width: CGFloat(decoded.image.width), height: CGFloat(decoded.image.height)))
        }
    }
}

@MainActor
struct CaptureThumbnail: View {
    @Environment(\.workspaceZoom) private var zoom
    let store: CaptureStore
    @ObservedObject var capture: Capture
    var compact = false
    var body: some View {
        ZStack {
            Palette.soft
            if let voice = capture.voiceMetadata {
                VoiceCaptionThumbnail(metadata: voice)
            } else if let file = GoogleWorkspaceFile(capture: capture) {
                GoogleWorkspacePreviewLabel(store: store, capture: capture, file: file, compact: compact)
            } else if SavedFilePreviewPolicy.isHTML(filename: capture.originalFilename ?? capture.aiWork?.path) {
                if compact {
                    compactPlaceholder
                } else {
                    Label(capture.originalFilename ?? capture.title, systemImage: "doc.text")
                        .font(.system(size: zoom.fontSize(12), weight: .medium))
                        .lineLimit(2).truncationMode(.middle).padding(10)
                }
            } else {
                CachedCapturePreviewImage(request: CapturePreviewFileReference.thumbnail(store: store, capture: capture).map {
                    CapturePreviewImageRequest(file: $0, maximumPixelSize: 600, revision: capture.previewState)
                }, placeholder: { placeholder })
            }
            if capture.kind == .video {
                Image(systemName: "play.circle.fill").font(.system(size: zoom.fontSize(25))).foregroundStyle(.white).shadow(radius: 3)
            }
        }.accessibilityHidden(true)
    }

    // A toolbar-sized thumbnail cannot fit a document icon plus a type label.
    // The adjacent receipt already names the file; keep only its visual marker.
    private var compactPlaceholder: some View {
        Image(systemName: kindSymbol(capture.kind))
            .renderingMode(.template).symbolRenderingMode(.monochrome)
            .font(.system(size: 22, weight: .regular)).foregroundStyle(Palette.muted)
    }

    @ViewBuilder private var placeholder: some View {
        if compact {
            compactPlaceholder
        } else if [.text, .task].contains(capture.kind), let text = capture.originalText, !text.isEmpty {
            Text(String(text.prefix(2_000))).font(.system(size: zoom.fontSize(12), weight: .medium)).lineSpacing(zoom.lineSpacing(3)).lineLimit(12)
                .foregroundStyle(Palette.foreground).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(zoom.value(12)).clipped()
        } else {
            VStack(spacing: 5) {
                Image(systemName: kindSymbol(capture.kind)).font(.system(size: zoom.fontSize(22), weight: .light))
                Text(kindLabel(capture.kind)).font(.system(size: zoom.fontSize(9), weight: .medium)).lineLimit(1)
            }.foregroundStyle(Palette.muted)
        }
    }
}

@MainActor
private struct FittedPreviewImage: View {
    let image: NSImage

    var body: some View {
        GeometryReader { geometry in
            Image(nsImage: image).resizable().scaledToFit()
                .frame(width: max(0, geometry.size.width - 8), height: max(0, geometry.size.height - 8))
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

struct CaptureDetailMediaAspect: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue(), next.isFinite, next > 0 { value = next }
    }
}

/// Height is a ceiling in Bubble. Use the decoded image or current page ratio
/// to fit the preview to the column without taking empty space beside it.
private struct DetailMediaLayout: Layout {
    let maxHeight: CGFloat
    let aspect: CGFloat
    let bubble: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let media = subviews.first else { return .zero }
        if !bubble { return media.sizeThatFits(.init(width: proposal.width, height: maxHeight)) }
        let idealWidth = maxHeight * aspect
        let width = min(idealWidth, proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? idealWidth)
        return CGSize(width: width, height: width / aspect)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

@MainActor
struct DetailPreview: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    let store: CaptureStore
    @ObservedObject var capture: Capture
    var height: CGFloat? = nil
    var onOpenOriginal: (() -> Void)? = nil
    var openLabel: String? = nil
    var showsPDFPageControls = true
    /// A task can preserve decoded geometry across navigation without keeping
    /// the native reader or decoded image alive outside its visible page.
    var retainedMediaAspect: Binding<CGFloat?>? = nil
    @State private var mediaAspect: CGFloat?

    var body: some View {
        Group {
            if capture.voiceMetadata != nil {
                VoiceCaptionPlaybackView(store: store, capture: capture)
            } else if let file = GoogleWorkspaceFile(capture: capture) {
                GoogleWorkspacePreview(store: store, capture: capture, file: file)
                    .frame(height: capture.thumbnailRelativePath == nil ? 78 : (height ?? 250))
            } else if SavedFilePreviewPolicy.isHTML(filename: capture.originalFilename ?? capture.aiWork?.path) {
                HTMLFileDetails(capture: capture, originalAvailable: store.managedURL(for: capture) != nil,
                                onOpenOriginal: onOpenOriginal)
                    .padding(12)
                    .background(Palette.soft, in: RoundedRectangle(cornerRadius: 11))
            } else if let file = CapturePreviewFileReference.original(store: store, capture: capture),
               [.image, .video, .pdf, .document, .ai, .file].contains(capture.kind) {
                if let onOpenOriginal {
                    Button(action: onOpenOriginal) {
                        preview(file: file).contentShape(workspaceStyle.usesRoundedSurfaces
                            ? AnyShape(DaBinBubbleShape(role: .card)) : AnyShape(Rectangle()))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(openLabel ?? "Open original file: \(capture.title)")
                    .accessibilityIdentifier(openLabel == nil ? "detail-preview-open-original" : "detail-preview-open-extended")
                    .buddyHelp(openLabel ?? "Open original file")
                } else {
                    preview(file: file)
                }
            } else if capture.thumbnailRelativePath != nil {
                mediaSurface(height: height ?? 250, classic: .clear) {
                    CaptureThumbnail(store: store, capture: capture)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture preview")
        .accessibilityIdentifier("detail-preview")
    }

    @ViewBuilder private func preview(file: CapturePreviewFileReference) -> some View {
        switch capture.kind {
        case .image:
            mediaSurface(height: height ?? 310) {
                CachedCapturePreviewImage(request: CapturePreviewImageRequest(file: file,
                    maximumPixelSize: 1_600, revision: "original"),
                    placeholder: { CaptureThumbnail(store: store, capture: capture) })
            }.accessibilityLabel(capture.title)
        case .video, .pdf:
            mediaSurface(height: height ?? (capture.kind == .video ? 280 : 310)) {
                if capture.kind == .video, onOpenOriginal != nil {
                    CaptureThumbnail(store: store, capture: capture)
                } else {
                    ResolvedCaptureMediaPreview(file: file, kind: capture.kind,
                        showsPDFPageControls: showsPDFPageControls && onOpenOriginal == nil,
                        placeholder: { CaptureThumbnail(store: store, capture: capture) })
                }
            }
        case .document, .ai, .file:
            mediaSurface(height: height ?? 280, classic: .clear) {
                CaptureThumbnail(store: store, capture: capture)
            }
        default: EmptyView()
        }
    }
    private func mediaSurface<Media: View>(height: CGFloat, classic: Color = Palette.soft,
                                            @ViewBuilder content: () -> Media) -> some View {
        let bubble = workspaceStyle.usesRoundedSurfaces
        let insets = bubble ? DaBinBubbleShape.contentInsets(for: .card) : EdgeInsets()
        let suggestedAspect: CGFloat = capture.kind == .pdf ? 0.75 : capture.kind == .video ? 16.0 / 9 : 1.33
        return DetailMediaLayout(maxHeight: max(1, height - insets.top - insets.bottom),
                                aspect: mediaAspect ?? retainedMediaAspect?.wrappedValue ?? suggestedAspect, bubble: bubble) {
            content()
        }
        .background(bubble ? .clear : classic)
        .clipShape(RoundedRectangle(cornerRadius: bubble ? 0 : 11))
        .padding(insets)
        .background { if bubble { DaBinBubbleSurface(tint: accent, role: .card) } }
        .onPreferenceChange(CaptureDetailMediaAspect.self) { aspect in
            // A loading placeholder emits nil. It must not erase the ratio
            // already established by this saved image or document page.
            guard let aspect, aspect.isFinite, aspect > 0 else {
                if retainedMediaAspect == nil { mediaAspect = nil }
                return
            }
            mediaAspect = aspect
            retainedMediaAspect?.wrappedValue = aspect
        }
    }

}

/// HTML needs its surrounding website or scripts to render reliably. Present
/// the saved file as a file, rather than claiming an empty Quick Look page is
/// a preview. This view neither loads HTML nor starts its associated app.
@MainActor
struct HTMLFileDetails: View {
    @ObservedObject var capture: Capture
    let originalAvailable: Bool
    var onOpenOriginal: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "doc.text").daBinSymbolInk(Palette.muted).daBinFont(19)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    SearchHighlightText(capture.originalFilename ?? capture.title)
                        .daBinFont(14, weight: .semibold).lineLimit(3).truncationMode(.middle)
                    Text(originalAvailable
                         ? "HTML file · Preview isn’t available in DaBin."
                         : "The saved file is unavailable. Its capture details are still kept.")
                        .daBinFont(12).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if originalAvailable, let onOpenOriginal {
                Button(action: onOpenOriginal) {
                    Label { Text("Show original") } icon: {
                        Image(systemName: "arrow.up.forward.app").daBinSymbolInk(Palette.foreground)
                    }
                }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("html-file-show-original")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("html-file-details")
    }
}

@MainActor
private struct ResolvedCaptureMediaPreview<Placeholder: View>: View {
    let file: CapturePreviewFileReference
    let kind: CaptureKind
    var showsPDFPageControls = true
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var url: URL?

    var body: some View {
        Group {
            if let url {
                if kind == .video { NativeVideo(url: url) }
                else { FittedPDFPreview(url: url, showsPageControls: showsPDFPageControls) }
            } else { placeholder() }
        }
        .task(id: file) {
            url = nil
            let resolved = await CapturePreviewImageCache.shared.resolvedURL(for: file)
            guard !Task.isCancelled else { return }
            url = resolved
        }
    }
}

@MainActor
private struct NativeVideo: View {
    let url: URL
    @State private var player: AVPlayer?
    @State private var aspect: CGFloat?
    var body: some View {
        VideoPlayer(player: player)
            .onReceive(player?.currentItem?.publisher(for: \.presentationSize)
                .eraseToAnyPublisher() ?? Empty<CGSize, Never>().eraseToAnyPublisher()) { size in
                aspect = size.height > 0 ? size.width / size.height : nil
            }
            .preference(key: CaptureDetailMediaAspect.self, value: aspect)
            .onAppear { player = AVPlayer(url: url) }
            .onDisappear { player?.pause(); player = nil; aspect = nil }
    }
}
