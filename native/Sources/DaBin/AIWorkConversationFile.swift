import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A preview is made from the same bytes that pass the receipt's checksum.
/// Never use the current workspace file or a thumbnail generated for a different revision.
struct AIWorkConversationFile: Equatable, Sendable {
    let reference: CapturePreviewFileReference
    let verification: OriginalVerification
    let kind: CaptureKind
    let name: String

    static func textDesign(filename: String?, kind: CaptureKind) -> Font.Design {
        let ext = ((filename ?? "") as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdown", "mkd", "txt", "text": return .default
        case "" where kind == .text: return .default
        default: return .monospaced
        }
    }

    @MainActor init?(store: CaptureStore, item: Capture) {
        guard let reference = CapturePreviewFileReference.original(store: store, capture: item),
              let expected = AIWorkFileRetention(capture: item).expectedVerification,
              let name = item.originalFilename else { return nil }
        self.reference = reference
        verification = expected
        kind = item.kind
        self.name = name
    }
}

enum AIWorkRenderedFile: Sendable {
    case unavailable
    case file
    case image(DecodedCapturePreview, pages: Int)
    case text(String, truncated: Bool)

    var available: Bool {
        if case .unavailable = self { return false }
        return true
    }
}

/// Resolve the live workspace file only for a user-initiated open or reveal.
enum CodexCurrentFile {
    static func recordedURL(_ work: AIWorkMetadata) -> URL? {
        guard work.source == "Codex", work.operation != "deleted", work.isValid, let path = work.path else { return nil }
        return URL(fileURLWithPath: work.workspace, isDirectory: true).appendingPathComponent(path)
    }

    static func resolve(_ work: AIWorkMetadata, in workspace: String) -> URL? {
        guard let recorded = recordedURL(work), work.workspace == workspace else { return nil }
        let root = URL(fileURLWithPath: workspace, isDirectory: true)
        guard (try? AIWorkExportFolder.workspacePath(root)) == workspace,
              let resolved = try? AIWorkExportFolder.workspacePath(recorded),
              resolved.hasPrefix(workspace == "/" ? "/" : workspace + "/") else { return nil }
        let target = URL(fileURLWithPath: resolved)
        guard let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .isAliasFileKey]),
              values.isRegularFile == true, values.isAliasFile != true else { return nil }
        return target
    }

    static func acceptsSelection(_ chosen: URL, for target: URL) -> Bool {
        guard chosen.isFileURL, let path = try? AIWorkExportFolder.workspacePath(chosen) else { return false }
        return path == (try? AIWorkExportFolder.workspacePath(target))
    }
}

/// Open AI output with a known document handler. Finder can reveal any saved file
/// without asking Launch Services to run an imported script or other active content.
enum AIWorkFileOpenPolicy {
    enum Presentation {
        case opened, revealed, revealAfterOpenFailed
    }

    private static let documentExtensions: Set<String> = [
        "pdf", "txt", "md", "rtf", "doc", "docx", "odt", "pages", "epub", "xls", "xlsx", "ods", "numbers",
        "csv", "tsv", "ppt", "pptx", "odp", "key", "png", "jpg", "jpeg", "gif", "webp", "heic", "heif",
        "avif", "tif", "tiff", "bmp", "psd", "mp3", "m4a", "wav", "flac", "aif", "aiff", "aac",
        "mp4", "mov", "m4v", "webm", "mkv"
    ]

    static func canOpenAsDocument(_ recorded: URL) -> Bool {
        documentExtensions.contains(recorded.pathExtension.lowercased())
    }

    static func documentType(_ target: URL, recorded: URL? = nil) -> UTType? {
        let expected = recorded ?? target
        let ext = expected.pathExtension.lowercased()
        guard canOpenAsDocument(expected), target.pathExtension.lowercased() == ext,
              let type = UTType(filenameExtension: ext),
              let resource = try? target.resourceValues(forKeys: [.contentTypeKey]).contentType,
              resource.conforms(to: type),
              let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o111 == 0 else { return nil }
        return type
    }

    @MainActor static func present(_ target: URL, recorded: URL? = nil, reveal: Bool = false) async -> Presentation {
        let workspace = NSWorkspace.shared
        if !reveal, let type = documentType(target, recorded: recorded),
           let application = workspace.urlForApplication(toOpen: type) {
            do {
                _ = try await workspace.open([target], withApplicationAt: application, configuration: .init())
                return .opened
            } catch {
                workspace.activateFileViewerSelecting([target])
                return .revealAfterOpenFailed
            }
        }
        workspace.activateFileViewerSelecting([target])
        return .revealed
    }
}

@MainActor struct CodexCurrentFileAction: View {
    let state: AppState
    let capture: Capture

    @ViewBuilder var body: some View {
        if let work = capture.aiWork, let recorded = CodexCurrentFile.recordedURL(work) {
            if AIWorkFileOpenPolicy.canOpenAsDocument(recorded) {
                DaBinMenuAction("Open current file", systemImage: "arrow.up.forward.app") {
                    Task { await visit(work, recorded: recorded, reveal: false) }
                }
                .accessibilityIdentifier("ai-chat-open-current-" + capture.id.uuidString)
                .contextMenu { finderAction(work, recorded: recorded) }
            } else {
                finderAction(work, recorded: recorded)
            }
        }
    }

    private func finderAction(_ work: AIWorkMetadata, recorded: URL) -> some View {
        DaBinMenuAction("Show current file in Finder", systemImage: "folder") {
            Task { await visit(work, recorded: recorded, reveal: true) }
        }.accessibilityIdentifier("ai-chat-current-file-" + capture.id.uuidString)
    }

    private func visit(_ work: AIWorkMetadata, recorded: URL, reveal: Bool) async {
        guard isCurrent(work) else { return }
        if state.aiWorkSync.canReadOriginalChat(work),
           let target = await Task.detached(priority: .userInitiated, operation: {
               CodexCurrentFile.resolve(work, in: work.workspace)
           }).value, FileManager.default.isReadableFile(atPath: target.path),
           state.aiWorkSync.canReadOriginalChat(work), isCurrent(work) {
            await present(target, recorded: recorded, reveal: reveal)
            return
        }
        guard isCurrent(work), let selected = await chooseFile(recorded), isCurrent(work) else { return }
        let scoped = selected.startAccessingSecurityScopedResource()
        defer { if scoped { selected.stopAccessingSecurityScopedResource() } }
        guard let target = CodexCurrentFile.resolve(work, in: work.workspace),
              CodexCurrentFile.acceptsSelection(selected, for: target),
              FileManager.default.isReadableFile(atPath: target.path) else {
            state.reportFailure("Choose the file at " + recorded.path + ". It may have moved or become unavailable.")
            return
        }
        await present(target, recorded: recorded, reveal: reveal)
    }

    private func isCurrent(_ work: AIWorkMetadata) -> Bool {
        state.store.currentCapture(id: capture.id)?.aiWork?.matchesReceipt(work) == true
    }

    private func chooseFile(_ recorded: URL) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Locate current Codex file"
        panel.message = "Choose the original project file at " + recorded.path
        panel.prompt = "Choose file"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = recorded.deletingLastPathComponent()
        return await withCheckedContinuation { continuation in
            panel.begin { result in continuation.resume(returning: result == .OK ? panel.url : nil) }
        }
    }

    private func present(_ target: URL, recorded: URL, reveal: Bool) async {
        if case .revealAfterOpenFailed = await AIWorkFileOpenPolicy.present(target, recorded: recorded, reveal: reveal) {
            state.reportFailure("The current file could not be opened. Showing it in Finder.")
        }
    }
}

actor AIWorkConversationRenderer {
    static let shared = AIWorkConversationRenderer()

    private struct Frame {
        let bitmap: DecodedCapturePreview
        let pages: Int

        init(_ image: CGImage, pages: Int) {
            bitmap = DecodedCapturePreview(image: image)
            self.pages = pages
        }
    }

    private var frames = CapturePreviewFrameCache<Frame>(byteLimit: 32 * 1024 * 1024, countLimit: 32)

    func verifiedBytes(for file: AIWorkConversationFile) async -> Data? {
        guard let url = await CapturePreviewImageCache.shared.resolvedURL(for: file.reference) else { return nil }
        return verifiedContents(at: url, expected: file.verification)
    }

    func render(_ file: AIWorkConversationFile, page: Int = 0, expanded: Bool = false) async -> AIWorkRenderedFile {
        guard let url = await CapturePreviewImageCache.shared.resolvedURL(for: file.reference) else { return .unavailable }
        let pixels = expanded ? 1600 : 800
        let raster = file.kind == .image || file.kind == .pdf
        let index = file.kind == .pdf ? page : 0
        let key = "\(file.verification.sha256)/\(file.kind.rawValue)/\(index)/\(pixels)"
        if raster, let frame = frames.value(for: key) {
            // Cache hits still hash the entire saved revision. They can stream
            // the bytes without holding the payload alongside the raster.
            guard verifiedContents(at: url, expected: file.verification, retaining: 0) != nil else { return .unavailable }
            return .image(frame.bitmap, pages: frame.pages)
        }
        let ext = (file.name as NSString).pathExtension.lowercased()
        let isText = file.kind == .text || ext == "md" || UTType(filenameExtension: ext)?.conforms(to: .text) == true
        let textLimit = expanded ? 32 * 1024 : 512
        // A ready-made thumbnail or a text excerpt needs only enough bytes to
        // verify its owning original, plus the excerpt when there is one.
        let retained: Int? = raster ? nil : (isText ? textLimit : 0)
        guard let bytes = verifiedContents(at: url, expected: file.verification, retaining: retained) else { return .unavailable }
        if raster {
            let frame = file.kind == .pdf ? pdf(bytes, page: index, pixels: pixels) : thumbnail(bytes, pixels: pixels)
            if let frame {
                frames.insert(frame, cost: frame.bitmap.cost, for: key)
                return .image(frame.bitmap, pages: frame.pages)
            }
        }
        if isText {
            let prefix = bytes.prefix(textLimit)
            if !prefix.contains(0) {
                return .text(String(decoding: prefix, as: UTF8.self), truncated: file.verification.byteCount > Int64(textLimit))
            }
        }
        return .file
    }

    private func verifiedContents(at url: URL, expected: OriginalVerification, retaining limit: Int? = nil) -> Data? {
        guard !Task.isCancelled else { return nil }
        var retained = Data()
        var hash = SHA256()
        let size = try? LocalMetadataReader.scan(url, maximumBytes: max(1, Int(expected.byteCount)), prepare: { size in
            retained.reserveCapacity(min(size, limit ?? size))
        }) { chunk in
            try Task.checkCancellation()
            hash.update(bufferPointer: chunk)
            let count = min((limit ?? Int.max) - retained.count, chunk.count)
            if count > 0 { retained.append(UnsafeRawBufferPointer(rebasing: chunk[..<count]).bindMemory(to: UInt8.self)) }
        }
        guard let size, Int64(size) == expected.byteCount,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected.sha256,
              !Task.isCancelled else { return nil }
        return retained
    }

    private func thumbnail(_ bytes: Data, pixels: Int) -> Frame? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Frame(image, pages: 1)
    }

    private func pdf(_ data: Data, page index: Int, pixels: Int) -> Frame? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), !document.isEncrypted || document.isUnlocked,
              index >= 0, index < document.numberOfPages, let page = document.page(at: index + 1) else { return nil }
        let bounds = page.getBoxRect(.cropBox)
        let rotated = !page.rotationAngle.isMultiple(of: 180)
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let longest = max(width, height)
        let w = max(1, Int(width / longest * CGFloat(pixels)))
        let h = max(1, Int(height / longest * CGFloat(pixels)))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(area)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: area, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        return Frame(image, pages: document.numberOfPages)
    }
}

@MainActor struct AIWorkFilePreview: View {
    let state: AppState
    @ObservedObject var item: Capture
    let version: Int?
    let expanded: Bool
    let openPreview: () -> Void
    var inCodexConversation = false
    @State private var page = 0
    @State private var displayed: DisplayedPreview?
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @StateObject private var fullScreen = TaskMediaFullScreenPresenter()

    private struct Request: Equatable {
        let file: AIWorkConversationFile?
        let page: Int
        let expanded: Bool
    }

    private struct DisplayedPreview {
        let request: Request
        let result: AIWorkRenderedFile
    }

    var body: some View {
        let request = Request(file: AIWorkConversationFile(store: state.store, item: item), page: page, expanded: expanded)
        let current = displayed.flatMap { $0.request.file == request.file && $0.request.expanded == expanded ? $0 : nil }
        let result = current?.result
        let summary = self.summary(unavailable: result?.available == false)
        VStack(alignment: .leading, spacing: expanded ? 8 : 0) {
            AIWorkRetentionLabel(capture: item, verified: result?.available ?? (request.file == nil ? false : nil),
                                 showsExplanation: expanded || result?.available == false || request.file == nil)
            if expanded {
                if inCodexConversation { previewControls(result, visiblePage: current?.request.page) }
                representation(result)
                if !inCodexConversation { previewControls(result, visiblePage: current?.request.page) }
            } else {
                Button(action: openPreview) {
                    VStack(alignment: .leading, spacing: 0) {
                        representation(result)
                        HStack(spacing: 7) {
                            Image(systemName: kindSymbol(item.kind)).foregroundStyle(accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.originalFilename ?? item.aiWork?.path.map { ($0 as NSString).lastPathComponent } ?? item.title)
                                    .daBinFont(14, weight: .semibold).lineLimit(2).truncationMode(.middle)
                                Text(summary).daBinFont(12).foregroundStyle(Palette.muted)
                            }
                            Spacer(minLength: 2)
                            if result?.available == true || inCodexConversation {
                                ViewThatFits(in: .horizontal) {
                                    Label(result?.available == true ? "Open preview" : "File details",
                                          systemImage: "arrow.up.left.and.arrow.down.right")
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                }.daBinFont(12, weight: .medium).foregroundStyle(accent)
                            }
                        }.padding(8)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(result?.available != true && !inCodexConversation)
                    .accessibilityLabel("\(result?.available == true ? "Preview" : "File details for") \(item.title). \(summary)")
                    .accessibilityIdentifier("ai-chat-preview-" + item.id.uuidString)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 9))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line))
            }
        }.daBinFont(13)
        .background(TaskPreviewWindowAnchor(presenter: fullScreen).frame(width: 0, height: 0).accessibilityHidden(true))
        .onDisappear { fullScreen.close(restoreFocus: false) }
        .task(id: request) {
            let rendered: AIWorkRenderedFile
            if let file = request.file {
                rendered = await AIWorkConversationRenderer.shared.render(file, page: request.page, expanded: request.expanded)
            } else {
                rendered = .unavailable
            }
            guard !Task.isCancelled else { return }
            displayed = DisplayedPreview(request: request, result: rendered)
        }
    }

    @ViewBuilder private func previewControls(_ result: AIWorkRenderedFile?, visiblePage: Int?) -> some View {
        if case .image(_, let pages) = result, pages > 1, let visiblePage {
            HStack {
                Button("Previous") { page -= 1 }.disabled(page == 0)
                Text("Page \(visiblePage + 1) of \(pages)").monospacedDigit()
                Button("Next") { page += 1 }.disabled(page + 1 >= pages)
                if visiblePage != page {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading page \(page + 1)")
                }
            }.daBinFont(12)
        }
        if result?.available == true {
            BuddyActionFlow(spacing: 8) {
                Button("Open saved copy") { state.openOriginal(item) }
                    .accessibilityIdentifier("ai-open-saved-copy-" + item.id.uuidString)
                if TaskMediaFullScreenPresenter.supports(item) {
                    Button {
                        fullScreen.show(store: state.store, capture: item, from: fullScreen.previewWindow,
                            colorScheme: colorScheme, accent: accent, workspaceStyle: workspaceStyle,
                            onOpenOriginal: { state.openOriginal(item) })
                    } label: { Label("View full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityIdentifier("task-preview-full-screen")
                }
            }
        }
    }

    private func summary(unavailable: Bool) -> String {
        if inCodexConversation {
            if item.aiWork?.operation == "referenced" { return "File reference" }
            return version.map { "Version " + String($0) } ?? captureTypeLabel(item.kind)
        }
        if item.aiWork?.operation == "referenced" { return "File mentioned in the reply" }
        let revision = version.map { "Version " + String($0) } ?? "Revision order unknown"
        var pieces = [item.aiWork?.operation?.capitalized, revision].compactMap { $0 }
        if unavailable { pieces.append(AIWorkFileRetention(capture: item).afterVerification(false).label) }
        return pieces.joined(separator: " · ")
    }

    @ViewBuilder private func representation(_ result: AIWorkRenderedFile?) -> some View {
        switch result {
        case .image(let frame, _):
            Image(decorative: frame.image, scale: 1)
                .resizable().interpolation(.high).scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: expanded ? 690 : inCodexConversation ? 200 : 245)
                .accessibilityHidden(true)
        case .text(let text, let truncated):
            Text(verbatim: text + (truncated ? "…" : ""))
                .lineLimit(expanded ? nil : 4)
                .daBinFont(expanded ? 15 : 13, design: AIWorkConversationFile.textDesign(filename: item.originalFilename, kind: item.kind))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        case .file where expanded:
            Label("Open the saved file in a compatible app.", systemImage: "doc")
        case .unavailable where expanded: EmptyView()
        case nil where expanded: ProgressView().controlSize(.small)
        default: EmptyView()
        }
    }
}
