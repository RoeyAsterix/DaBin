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

    /// Detail can read a source attachment even when it has no media tile.
    /// Return the model, not the bounded card excerpt, so the reader keeps its
    /// full text while editing and task controls remain owned by the parent.
    static func primaryReadingCapture(store: CaptureStore, capture: Capture) -> Capture {
        if hasMedia(capture) || !capture.isTask { return capture }
        return primaryReadingCapture(capture: capture, attachments: store.attachments(for: capture))
    }

    static func primaryReadingCapture(capture: Capture, attachments: [Capture]) -> Capture {
        if let media = primaryCapture(capture: capture, attachments: attachments) { return media }
        guard capture.kind == .task else { return capture }
        return attachments.first {
            [.text, .link].contains($0.kind) && !hasMedia($0) && !contentText($0).isEmpty
        } ?? capture
    }

    static func isFilenameTitle(_ capture: Capture) -> Bool {
        guard !capture.hasCustomTitle, hasMedia(capture) else { return false }
        let title = normalizedFilename(capture.title)
        guard let filename = capture.originalFilename, !filename.isEmpty else {
            // Older clipboard captures can lack the originalFilename field.
            // Match only the exact generated labels, never an authored phrase
            // such as "Pasted image approval" or a task's ordinary text.
            return capture.kind == .image && ["pasted image", "pasted image.png", "pasted image.tiff"].contains(title)
        }
        let name = (filename as NSString).lastPathComponent
        return title == normalizedFilename(name) || title == normalizedFilename((name as NSString).deletingPathExtension)
    }

    private static func normalizedFilename(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// An imported name is file metadata, not an authored task title. Editors
    /// may offer an empty naming prompt while preserving the saved name until
    /// the user supplies a replacement; this is deliberately presentation only.
    static func editableTitle(_ capture: Capture) -> String {
        capture.isTask && isFilenameTitle(capture) ? "" : capture.title
    }

    static func title(_ capture: Capture) -> String {
        if isFilenameTitle(capture) || capture.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if hasMedia(capture) { return captureTypeLabel(capture.kind) + (capture.isTask ? " task" : "") }
            return capture.isTask ? "Untitled task" : "Untitled capture"
        }
        return capture.title
    }

    /// A newly authored task stores its entered text as its title. Other captures
    /// acquire an authored title only when the user names them in the editor.
    static func cardTitle(_ capture: Capture) -> String? {
        guard capture.hasCustomTitle || capture.kind == .task else { return nil }
        let title = capture.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    /// A text capture normally leads with the saved passage. Giving it a name
    /// adds a heading while leaving that passage available as its preview.
    static func heading(for capture: Capture, hasPreview: Bool, excerpt: String, snippetName: String? = nil) -> String? {
        if let title = cardTitle(capture) { return title }
        if let snippetName { return snippetName }
        guard capture.isTask || hasPreview || excerpt.isEmpty else { return nil }
        return title(capture)
    }

    static func fallbackFilename(_ capture: Capture) -> String {
        if let filename = capture.originalFilename, !filename.isEmpty { return filename }
        return capture.title.isEmpty ? "Saved file unavailable" : capture.title
    }

    /// Bound work before trimming; even very long extracted documents only
    /// contribute a small opening excerpt to a materialized card.
    static func contentText(_ capture: Capture, limit: Int = 900) -> String {
        for value in [capture.originalText ?? "", capture.indexedText, capture.previewDescription] {
            let excerpt = String(value.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !excerpt.isEmpty { return excerpt }
        }
        return capture.originalURL ?? ""
    }

    /// Original or locally indexed text is real file content. Generated file
    /// descriptions (dimensions, page count or type) remain fallback metadata.
    /// A link can still preview its website description or saved URL.
    static func readablePreviewText(_ capture: Capture, limit: Int = 600) -> String {
        let values = capture.kind == .link
            ? [capture.originalText ?? "", capture.indexedText, capture.previewDescription, capture.originalURL ?? ""]
            : [capture.originalText ?? "", capture.indexedText]
        for value in values {
            let excerpt = String(value.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !excerpt.isEmpty { return excerpt }
        }
        return ""
    }

    static func contentText(_ capture: Capture, attachments: [Capture]) -> String {
        if capture.kind == .task, let source = attachments.first(where: {
            !contentText($0).isEmpty && !hasMedia($0)
        }) { return contentText(source) }
        return contentText(capture)
    }

    static func requests(store: CaptureStore, capture: Capture) -> [CapturePreviewImageRequest] {
        guard capture.voiceMetadata == nil else { return [] }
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

struct CaptureThumbnailAspect: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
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
        let excerpt = CaptureCardPreviewPolicy.readablePreviewText(capture)
        let metadata = String(capture.previewDescription.prefix(600)).trimmingCharacters(in: .whitespacesAndNewlines)
        // The filename is an accessible child only in the unavailable state.
        // Keep an identity in the group label when no saved filename exists.
        let unavailableLabel = capture.originalFilename?.isEmpty == false
            ? "\(captureTypeLabel(capture.kind)) preview unavailable"
            : "\(CaptureCardPreviewPolicy.fallbackFilename(capture)). Preview unavailable"
        ZStack {
            Palette.soft
            if let voice = capture.voiceMetadata {
                VoiceCaptionThumbnail(metadata: voice)
            } else if ready, let image {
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
            } else if !excerpt.isEmpty {
                Text(excerpt)
                    .modifier(CapturePreviewZoomFont(size: 12, maximum: 16))
                    .lineLimit(compactFallback ? 4 : 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(10)
            } else if compactFallback {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: kindSymbol(capture.kind)).font(.system(size: 11))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Preview unavailable")
                            .modifier(CapturePreviewZoomFont(size: 10, maximum: 12, weight: .medium))
                            .lineLimit(2).truncationMode(.middle)
                        if !metadata.isEmpty {
                            Text(metadata).modifier(CapturePreviewZoomFont(size: 10, maximum: 12)).lineLimit(2)
                        }
                        CaptureCardFilename(capture: capture)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.foregroundStyle(Palette.muted).padding(4)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: kindSymbol(capture.kind)).font(.system(size: 14))
                    Text("Preview unavailable").modifier(CapturePreviewZoomFont(size: 10, maximum: 11)).lineLimit(1)
                    if !metadata.isEmpty {
                        Text(metadata).modifier(CapturePreviewZoomFont(size: 10, maximum: 11)).lineLimit(2)
                    }
                    CaptureCardFilename(capture: capture)
                }.foregroundStyle(Palette.muted).multilineTextAlignment(.center).padding(8)
            }
        }
        .accessibilityElement(children: capture.voiceMetadata != nil ? .contain : ready || loading || !excerpt.isEmpty ? .ignore : .contain)
        .accessibilityLabel(capture.voiceMetadata.map { "Voice caption, " + $0.durationLabel + ". " + String($0.searchableText.prefix(220)) } ?? (ready ? "\(captureTypeLabel(capture.kind)) preview" : loading ? "Loading preview" : !excerpt.isEmpty ? "Content excerpt: \(excerpt)" : unavailableLabel))
        .accessibilityIdentifier("card-media-\(capture.voiceMetadata != nil ? "voice" : ready ? "ready" : loading ? "loading" : "unavailable")-\(capture.id.uuidString)")
        .preference(key: CaptureThumbnailAspect.self, value: ready ? image.flatMap {
            $0.size.height > 0 ? max(0.5, min(2.5, $0.size.width / $0.size.height)) : nil
        } : nil)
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

/// Every ordinary content click uses the same modifier policy. Controls are
/// siblings of these buttons. Native content tracking consumes completed drags
/// before a content button can receive its click.
@MainActor enum CaptureCardInteraction {
    /// AppKit supplies the original click count even when native drag tracking
    /// replays a stationary press. Keyboard/assistive Open actions stay explicit.
    static func previewsInInspector(_ available: Bool) -> Bool {
        guard available, let event = NSApp?.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp else { return false }
        return event.clickCount == 1
    }

    static func activationModifiers(for event: NSEvent?) -> NSEvent.ModifierFlags {
        guard let event, event.type == .leftMouseDown || event.type == .leftMouseUp else { return [] }
        return event.modifierFlags
    }

    static func perform(modifiers: NSEvent.ModifierFlags? = nil,
                        select: () -> Void, open: () -> Void) {
        let modifiers = modifiers ?? activationModifiers(for: NSApp?.currentEvent)
        if modifiers.contains(.command) || modifiers.contains(.shift) { select() }
        else if modifiers.intersection([.control, .option]).isEmpty { open() }
    }
}

/// Exposing fallback contents creates an accessibility container. Give that
/// container the same default action as its native button, and preserve the
/// actual SwiftUI disabled environment for assistive-technology activation.
@MainActor struct CaptureCardPreviewAccessibility: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    let activate: () -> Void

    func body(content: Content) -> some View {
        content.accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) {
                guard isEnabled else { return }
                activate()
            }
    }
}

@MainActor struct CaptureCardOpenButton<Label: View>: View {
    @Environment(\.captionSelection) private var selection
    let state: AppState
    let capture: Capture
    var open: (() -> Void)? = nil
    var select: (() -> Void)? = nil
    var exposesPreviewContents = false
    @ViewBuilder let label: () -> Label

    private func activate() {
        CaptureCardInteraction.perform(select: {
            if let select { select() } else { selection?.toggle([capture]) }
        }, open: { if let open { open() } else { state.openCapture(capture.id) } })
    }

    var body: some View {
        let button = Button(action: activate) { label() }.buttonStyle(.plain)
        if exposesPreviewContents {
            button.modifier(CaptureCardPreviewAccessibility(activate: activate))
        } else {
            button
        }
    }
}

private struct CaptureCardOpenBackground: ViewModifier {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let state: AppState
    let capture: Capture
    let open: (() -> Void)?
    let select: (() -> Void)?

    func body(content: Content) -> some View {
        content.background {
            CaptureCardOpenButton(state: state, capture: capture, open: open, select: select) {
                Color.clear.contentShape(workspaceStyle == .bubble
                    ? AnyShape(DaBinBubbleShape(role: capture.isTask ? .task : .card)) : AnyShape(Rectangle()))
            }
            .focusable(false).accessibilityHidden(true)
        }
    }
}

extension View {
    @MainActor func captureCardOpenBackground(state: AppState, capture: Capture,
                                              open: (() -> Void)? = nil,
                                              select: (() -> Void)? = nil) -> some View {
        modifier(CaptureCardOpenBackground(state: state, capture: capture, open: open, select: select))
    }
}

/// Width-driven preview proposals avoid GeometryReader state and never load
/// originals synchronously. A compact media card still displays real content.
struct CaptureCardMediaLayout: Layout {
    var compact = false
    var factor: CGFloat = 1
    var bubbleAspect: CGFloat?
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 320
        let scale = factor.isFinite ? min(2, max(0.75, factor)) : 1
        if let ratio = bubbleAspect {
            let heightLimit = (compact ? 64.0 : 86.0) * scale
            let imageWidth = min(width, heightLimit * ratio, 164 * scale)
            return CGSize(width: imageWidth, height: min(heightLimit, imageWidth / ratio))
        }
        return CGSize(width: width, height: compact ? min(150, max(100, width * 0.58))
            : min(260, max(160, width * 0.67)) * min(1.15, scale))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// A task's large preview opens the task's content page. Individual attachment
/// destinations remain explicit and accessible in the count menu below it.
@MainActor struct CaptureCardMedia: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var loadedAspect: CGFloat?
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var compact = false
    var previewIdentifier: String? = nil
    var open: ((Capture) -> Void)? = nil
    var select: (() -> Void)? = nil
    var attachments: [Capture]? = nil

    var body: some View {
        let children = attachments ?? (capture.isTask ? state.store.attachments(for: capture) : [])
        if let media = CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: children) {
            CaptureCardOpenButton(state: state, capture: capture,
                                  open: open.map { callback in { callback(capture) } }, select: select,
                                  exposesPreviewContents: true) {
                CaptureCardMediaLayout(compact: compact, factor: zoom.factor,
                    bubbleAspect: workspaceStyle == .bubble ? loadedAspect ?? (media.kind == .pdf ? 0.75 : 1.32) : nil) {
                    CaptureCardThumbnail(store: state.store, capture: media, compactFallback: compact)
                }
                .onPreferenceChange(CaptureThumbnailAspect.self) { loadedAspect = $0 }
                .clipShape(RoundedRectangle(cornerRadius: workspaceStyle == .bubble ? 16 : 9))
                .contentShape(Rectangle())
            }.accessibilityLabel("Open \(CaptureCardPreviewPolicy.title(capture))")
                .accessibilityIdentifier(previewIdentifier ?? "card-media-open-\(capture.id.uuidString)")
                .captureDragSource(state: state, capture: media)
        }
    }
}

@MainActor struct CaptureCardAttachmentMenu: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var resolvedAttachments: [Capture]? = nil

    var body: some View {
        let attachments = resolvedAttachments ?? (capture.isTask ? state.store.attachments(for: capture) : [])
        if !attachments.isEmpty {
            DaBinMenu(.attachments) {
                ForEach(attachments) { attachment in
                    DaBinMenuAction(attachment.originalFilename ?? CaptureCardPreviewPolicy.title(attachment),
                           systemImage: kindSymbol(attachment.kind)) { state.openCapture(attachment.id) }
                        .accessibilityIdentifier("card-attachment-open-\(attachment.id.uuidString)")
                }
            } label: {
                Label("\(attachments.count) \(attachments.count == 1 ? "attachment" : "attachments")", systemImage: "paperclip")
                    .font(.system(size: 11, weight: .medium)).frame(minHeight: 32)
            }.menuStyle(.button).buttonStyle(.plain).foregroundStyle(Palette.muted)
                .accessibilityLabel("Open task attachments, \(attachments.count) files")
                .accessibilityIdentifier("card-attachments-\(capture.id.uuidString)")
        }
    }
}

/// A completed unavailable preview exposes its saved filename as fallback
/// content. Ready previews and readable excerpts never add a metadata filename;
/// the separate authored title and task text keep their existing presentation.
@MainActor struct CaptureCardFilename: View {
    @ObservedObject var capture: Capture
    var body: some View {
        if let name = capture.originalFilename, !name.isEmpty {
            Text(name).font(.system(size: 10)).foregroundStyle(Palette.muted)
                .lineLimit(1).truncationMode(.middle)
                .accessibilityLabel("Filename: \(name)").buddyHelp(name)
                .accessibilityIdentifier("card-filename-\(capture.id.uuidString)")
                .allowsHitTesting(false)
        }
    }
}

@MainActor struct CaptureCardContent: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    var compact = false
    var showsMedia = true
    var showsAttachments = true
    var snippetName: String? = nil
    var openIdentifier: String? = nil
    var previewIdentifier: String? = nil
    var open: (() -> Void)? = nil
    var select: (() -> Void)? = nil

    var body: some View {
        let attachments = capture.isTask ? state.store.attachments(for: capture) : []
        let media = CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: attachments)
        let text = CaptureCardPreviewPolicy.contentText(capture, attachments: attachments)
        let heading = CaptureCardPreviewPolicy.heading(for: capture, hasPreview: media != nil, excerpt: text, snippetName: snippetName)
        let hasText = (heading != nil && CaptureCardPreviewPolicy.cardTitle(capture) == nil)
            || (snippetName != nil && snippetName != heading)
            || (media == nil && !text.isEmpty && text != heading)
            || (media == nil && capture.isTask && !(capture.taskPlanning?.checklist.isEmpty ?? true))
        VStack(alignment: .leading, spacing: 6) {
            let layout = workspaceStyle == .bubble && showsMedia && media != nil
                ? AnyLayout(BuddyActionFlow(spacing: 7))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            layout {
                if showsMedia {
                    CaptureCardMedia(state: state, capture: capture, compact: compact,
                                     previewIdentifier: previewIdentifier,
                                     open: open.map { callback in { _ in callback() } }, select: select,
                                     attachments: attachments)
                }
                if workspaceStyle == .classic || hasText {
                    CaptureCardOpenButton(state: state, capture: capture, open: open, select: select) {
                        VStack(alignment: .leading, spacing: 5) {
                            if let heading, CaptureCardPreviewPolicy.cardTitle(capture) == nil {
                                Text(heading).modifier(CapturePreviewZoomFont(size: media == nil ? 15 : 13, maximum: 22, weight: .semibold))
                                    .strikethrough(capture.isTask && capture.isCompleted)
                                    .foregroundStyle(capture.isCompleted ? Palette.muted : Palette.foreground)
                                    .lineLimit(compact ? 2 : 3)
                            }
                            if let snippetName, snippetName != heading {
                                Text("Snippet · \(snippetName)").modifier(CapturePreviewZoomFont(size: 12, maximum: 18))
                                    .foregroundStyle(Palette.muted).lineLimit(1)
                            }
                            if media == nil, !text.isEmpty, text != heading {
                                Text(text).modifier(CapturePreviewZoomFont(size: 14, maximum: 22))
                                    .foregroundStyle(Palette.foreground).lineSpacing(2)
                                    .lineLimit(compact ? 4 : 6)
                            }
                            if media == nil, capture.isTask {
                                ForEach(Array((capture.taskPlanning?.checklist ?? []).prefix(compact ? 2 : 3))) { entry in
                                    Label(entry.text, systemImage: entry.isCompleted ? "checkmark.square" : "square")
                                        .modifier(CapturePreviewZoomFont(size: 12, maximum: 18)).foregroundStyle(Palette.muted).lineLimit(2)
                                }
                            }
                        }.frame(minWidth: workspaceStyle == .bubble ? 32 : nil, maxWidth: workspaceStyle == .bubble ? nil : .infinity,
                                minHeight: 32,
                                alignment: .leading)
                            .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.accessibilityLabel("Open \(heading ?? CaptureCardPreviewPolicy.title(capture))")
                        .accessibilityValue([snippetName.flatMap { $0 == heading ? nil : "Snippet \($0)" } ?? "",
                            String(text.prefix(900)), captureReceiptText(capture),
                            capture.isTask ? "Task" : captureTypeLabel(capture.kind)]
                            .filter { !$0.isEmpty }.joined(separator: ", "))
                        .accessibilityIdentifier(openIdentifier ?? "capture-open-\(capture.id.uuidString)")
                        .captureDragSource(state: state, capture: capture)
                }
            }
            CaptureCardCommentPreview(state: state, capture: capture)
            if showsAttachments {
                CaptureCardAttachmentMenu(state: state, capture: capture, resolvedAttachments: attachments)
            }
        }
    }
}

/// Keep a saved conversation discoverable even on the narrowest Week card.
@MainActor struct CaptureCardCommentPreview: View {
    let state: AppState
    @ObservedObject var capture: Capture
    @Environment(\.daBinAccent) private var accent

    var body: some View {
        if !capture.isTask, !capture.comment.isEmpty {
            Button { state.openCapture(capture.id, focus: "comment") } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "text.bubble").foregroundStyle(accent)
                    Text(String(capture.comment.prefix(240))).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .font(.system(size: 11))
                .foregroundStyle(Palette.muted)
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Read comments")
            .accessibilityValue(String(capture.comment.prefix(240)))
            .accessibilityIdentifier("card-comment-preview-" + capture.id.uuidString)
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
            DaBinMenu(.files) {
                ForEach(files) { capture in
                    DaBinMenuAction(capture.originalFilename ?? capture.title) { state.openOriginalFolder(capture) }
                }
            } label: { Label("Original folders", systemImage: "folder").frame(minHeight: 32) }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Open original folders for this collection")
            .accessibilityIdentifier("collection-original-folders")
        }
    }
}
