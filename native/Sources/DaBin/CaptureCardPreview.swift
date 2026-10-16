import AppKit
import SwiftUI

/// Presentation is based on the retained content kind, not the task flag.
/// These decisions inspect metadata only; file validation/decoding stays in
/// the existing bounded background cache.
@MainActor enum CaptureCardPreviewPolicy {
    static func hasMedia(_ capture: Capture) -> Bool {
        [.image, .video, .pdf, .document, .ai, .file].contains(capture.kind)
            || capture.thumbnailRelativePath != nil
    }

    static func primaryCapture(store: CaptureStore, capture: Capture) -> Capture? {
        if hasMedia(capture) { return capture }
        guard capture.isTask else { return nil }
        return primaryCapture(capture: capture, attachments: store.attachments(for: capture))
    }

    static func primaryCapture(capture: Capture, attachments: [Capture]) -> Capture? {
        if hasMedia(capture) { return capture }
        guard capture.isTask else { return nil }
        // Prefer an image/page over an unsupported attachment's filename.
        return attachments.first { [.image, .pdf].contains($0.kind) || $0.thumbnailRelativePath != nil }
            ?? attachments.first(where: hasMedia)
    }

    static func isFilenameTitle(_ capture: Capture) -> Bool {
        guard hasMedia(capture), let filename = capture.originalFilename, !filename.isEmpty else { return false }
        let title = capture.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (filename as NSString).lastPathComponent
        return title == name || title == (name as NSString).deletingPathExtension
    }

    static func title(_ capture: Capture) -> String {
        if isFilenameTitle(capture) || capture.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if hasMedia(capture) { return captureTypeLabel(capture.kind) + (capture.isTask ? " task" : "") }
            return capture.isTask ? "Untitled task" : "Untitled capture"
        }
        return capture.title
    }

    static func fallbackFilename(_ capture: Capture) -> String {
        if let filename = capture.originalFilename, !filename.isEmpty { return filename }
        return capture.title.isEmpty ? "Saved file unavailable" : capture.title
    }

    static func requests(store: CaptureStore, capture: Capture) -> [CapturePreviewImageRequest] {
        var files: [CapturePreviewFileReference] = []
        if let thumbnail = CapturePreviewFileReference.thumbnail(store: store, capture: capture) { files.append(thumbnail) }
        if [.image, .pdf].contains(capture.kind),
           let original = CapturePreviewFileReference.original(store: store, capture: capture) { files.append(original) }
        return files.map { CapturePreviewImageRequest(file: $0, maximumPixelSize: 600, revision: capture.previewState) }
    }
}

/// Try a generated thumbnail first, then a bounded original image or PDF page.
/// Cancellation and changed-file checks remain enforced by the shared cache.
enum CaptureCardPreviewLoader {
    static func image(for requests: [CapturePreviewImageRequest],
                      cache: CapturePreviewImageCache = .shared) async -> DecodedCapturePreview? {
        for request in requests {
            guard !Task.isCancelled else { return nil }
            if let image = await cache.image(for: request), !Task.isCancelled { return image }
        }
        return nil
    }
}

/// Preview loading and metadata are independent of workspace typography.
/// Observe zoom only at the fallback text that actually uses it.
private struct CapturePreviewZoomFont: ViewModifier {
    @Environment(\.workspaceZoom) private var zoom
    let size: CGFloat
    let maximum: CGFloat
    var weight: Font.Weight? = nil

    func body(content: Content) -> some View {
        content.font(.system(size: min(maximum, zoom.fontSize(size)), weight: weight))
    }
}

@MainActor struct CaptureCardThumbnail: View {
    let store: CaptureStore
    @ObservedObject var capture: Capture
    var compactFallback = false
    @State private var image: NSImage?
    @State private var completedRequests: [CapturePreviewImageRequest]?

    private var requests: [CapturePreviewImageRequest] { CaptureCardPreviewPolicy.requests(store: store, capture: capture) }

    var body: some View {
        let requests = requests
        let finished = completedRequests == requests
        let ready = finished && image != nil
        let loading = !requests.isEmpty && !finished
        ZStack {
            Palette.soft
            if ready, let image {
                GeometryReader { geometry in
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: max(0, geometry.size.width - 8), height: max(0, geometry.size.height - 8))
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if capture.kind == .video {
                    Image(systemName: "play.circle.fill").font(.system(size: 25)).foregroundStyle(.white).shadow(radius: 3)
                }
            } else if loading {
                ProgressView().controlSize(.small).accessibilityLabel("Loading preview")
            } else if compactFallback {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: kindSymbol(capture.kind)).font(.system(size: 11))
                    Text(CaptureCardPreviewPolicy.fallbackFilename(capture))
                        .modifier(CapturePreviewZoomFont(size: 10, maximum: 12, weight: .medium))
                        .lineLimit(2).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.foregroundStyle(Palette.muted).padding(4)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: kindSymbol(capture.kind)).font(.system(size: 18))
                    Text(CaptureCardPreviewPolicy.fallbackFilename(capture))
                        .modifier(CapturePreviewZoomFont(size: 11, maximum: 14, weight: .medium)).lineLimit(2).truncationMode(.middle)
                    Text("Preview unavailable").modifier(CapturePreviewZoomFont(size: 10, maximum: 11)).lineLimit(1)
                }.foregroundStyle(Palette.muted).multilineTextAlignment(.center).padding(8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ready ? "\(captureTypeLabel(capture.kind)) preview" : loading ? "Loading preview" : "\(CaptureCardPreviewPolicy.fallbackFilename(capture)). Preview unavailable")
        .accessibilityIdentifier("card-media-\(ready ? "ready" : loading ? "loading" : "unavailable")-\(capture.id.uuidString)")
        .task(id: requests) {
            image = nil
            completedRequests = nil
            let decoded = await CaptureCardPreviewLoader.image(for: requests)
            guard !Task.isCancelled else { return }
            image = decoded.map { NSImage(cgImage: $0.image, size: NSSize(width: CGFloat($0.image.width), height: CGFloat($0.image.height))) }
            completedRequests = requests
        }
    }
}

/// The media action and folder action always target the same original. A task
/// with attachments retains its own title/completion while opening its child.
@MainActor struct CaptureCardMedia: View {
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var compact = false
    var previewIdentifier: String? = nil
    var open: ((Capture) -> Void)? = nil

    var body: some View {
        if let media = CaptureCardPreviewPolicy.primaryCapture(store: state.store, capture: capture) {
            VStack(alignment: .leading, spacing: 2) {
                Button { if let open { open(media) } else { state.openCapture(media.id) } } label: {
                    CaptureCardThumbnail(store: state.store, capture: media)
                        .frame(height: compact || CaptureCardPreviewPolicy.requests(store: state.store, capture: media).isEmpty
                               ? 80 : min(200, zoom.value(156)))
                        .clipShape(RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Preview \(CaptureCardPreviewPolicy.title(media))")
                    .accessibilityIdentifier(previewIdentifier ?? "card-media-open-\(media.id.uuidString)")
                    .captureDragSource(state: state, capture: media)
                CaptureOriginalFolderButton(state: state, capture: media)
            }
        } else {
            CaptureOriginalFolderButton(state: state, capture: capture)
        }
    }
}

/// Collapsed collections contain several originals, so expose the destinations
/// explicitly instead of sending every item to the first capture's folder.
@MainActor struct CaptureCollectionOriginalFolders: View {
    @ObservedObject var state: AppState
    let captures: [Capture]

    var body: some View {
        let files = captures.filter { $0.attachmentRelativePath != nil }
        if !files.isEmpty {
            Menu {
                ForEach(files) { capture in
                    Button(capture.originalFilename ?? capture.title) { state.openOriginalFolder(capture) }
                }
            } label: { Label("Original folders", systemImage: "folder").frame(minHeight: 32) }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Open original folders for this collection")
            .accessibilityIdentifier("collection-original-folders")
        }
    }
}
