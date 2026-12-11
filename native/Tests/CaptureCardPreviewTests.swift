import AppKit
import Foundation
import ImageIO
import PDFKit
import SwiftUI

private struct CardPreviewMeasuredSize: PreferenceKey {
    static let defaultValue: CGSize? = nil
    static func reduce(value: inout CGSize?, nextValue: () -> CGSize?) { value = nextValue() ?? value }
}

@MainActor private final class CardPreviewSizeProbe {
    var size: CGSize?
}

/// Synthetic originals only. Exercise the actual card request/loader/cache
/// path, including fallback, conversion, attachment selection and deletion.
@main @MainActor struct CaptureCardPreviewTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "CaptureCardPreviewTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async throws {
        try await lobbyMediaSizing()
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinCardPreview-\(UUID())")
        defer { try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try await googleWorkspaceFiles()
        let sourceBytes = try png()
        let capture = try await store.importData(sourceBytes, filename: "Synthetic screenshot.png")
        let cache = CapturePreviewImageCache()
        let originalRequest = CaptureCardPreviewPolicy.requests(store: store, capture: capture)
        try expect(originalRequest.count == 1 && originalRequest[0].maximumPixelSize == 600,
            "An image without a generated thumbnail immediately requests a bounded original")
        let original = await CaptureCardPreviewLoader.image(for: originalRequest, cache: cache)
        try expect(original?.image.width == 600 && original?.image.height == 400,
            "The actual card loader downsamples a 2400×1600 screenshot")
        try expect((original?.cost ?? Int.max) <= 600 * 400 * 8,
            "The card retains bounded decoded pixels rather than the original bitmap")
        try expect(CaptureCardPreviewPolicy.title(capture) == captureTypeLabel(.image),
            "A previewable image heading does not repeat its filename")
        let originalPath = capture.attachmentRelativePath
        try store.convertToTask(capture)
        try expect(capture.kind == .image && capture.isTask && capture.attachmentRelativePath == originalPath,
            "Real conversion preserves the image's original content type and reference")
        try expect(CaptureCardPreviewPolicy.title(capture) == captureTypeLabel(.image) + " task",
            "An imported filename becomes a concise image-task heading")
        try expect(CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: []) === capture,
            "A converted media task keeps its own preview")
        capture.isMinimized = true
        try expect(CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: []) === capture,
            "Minimization never removes the media selection")
        capture.title = "Review the onboarding layout"
        try expect(CaptureCardPreviewPolicy.title(capture) == "Review the onboarding layout",
            "A meaningful renamed task title remains visible")
        capture.title = "Synthetic screenshot"
        try expect(CaptureCardPreviewPolicy.isFilenameTitle(capture),
            "Extensionless import names are recognized without changing saved metadata")
        try expect(CaptureCardPreviewPolicy.editableTitle(capture).isEmpty
            && capture.title == "Synthetic screenshot" && capture.originalFilename == "Synthetic screenshot.png",
            "Imported task headings offer a naming prompt without rewriting the saved title or original filename")
        let pasted = Capture(kind: .image, originalFilename: "Pasted image.png", title: "  pasted IMAGE  ")
        pasted.setConvertedToTask(true)
        try expect(CaptureCardPreviewPolicy.title(pasted) == "Image task"
            && CaptureCardPreviewPolicy.editableTitle(pasted).isEmpty,
            "Clipboard-generated names do not become task titles after harmless case or whitespace changes")
        let legacyPasted = Capture(kind: .image, title: "Pasted image")
        legacyPasted.setConvertedToTask(true)
        try expect(CaptureCardPreviewPolicy.isFilenameTitle(legacyPasted)
            && CaptureCardPreviewPolicy.editableTitle(legacyPasted).isEmpty,
            "Legacy clipboard images without filename metadata retain the same useful naming prompt")
        pasted.title = "Pasted image approval"
        try expect(CaptureCardPreviewPolicy.title(pasted) == pasted.title
            && CaptureCardPreviewPolicy.editableTitle(pasted) == pasted.title,
            "A meaningful authored title containing clipboard words remains intact")
        let authoredText = Capture(kind: .task, originalText: "Pasted image", title: "Pasted image")
        try expect(CaptureCardPreviewPolicy.editableTitle(authoredText) == "Pasted image",
            "Text tasks are never mistaken for imported image metadata")

        capture.thumbnailRelativePath = "Previews/\(capture.id.uuidString)/thumbnail.png"
        let thumbnailURL = root.appendingPathComponent(capture.thumbnailRelativePath!)
        try files.createDirectory(at: thumbnailURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pendingRequests = CaptureCardPreviewPolicy.requests(store: store, capture: capture)
        try expect(pendingRequests.count == 2 && pendingRequests[0].file.relativePath.hasPrefix("Previews/"),
            "The generated thumbnail is preferred while the safe original remains a fallback")
        let missingThumbnail = await CaptureCardPreviewLoader.image(for: pendingRequests, cache: cache)
        try expect(missingThumbnail != nil, "A pending/missing generated thumbnail still shows the original")
        try Data("not an image".utf8).write(to: thumbnailURL)
        let corruptThumbnail = await CaptureCardPreviewLoader.image(for: pendingRequests, cache: cache)
        try expect(corruptThumbnail != nil, "A failed generated thumbnail falls back to the original")
        try sourceBytes.write(to: thumbnailURL)
        let readyThumbnail = await CaptureCardPreviewLoader.image(for: pendingRequests, cache: cache)
        try expect(readyThumbnail?.image.width == 600, "A regenerated thumbnail becomes usable through the same request")

        let document = try await store.importData(pdf(), filename: "Synthetic pages.pdf")
        let pdfRequests = CaptureCardPreviewPolicy.requests(store: store, capture: document)
        let page = await CaptureCardPreviewLoader.image(for: pdfRequests, cache: cache)
        try expect(page != nil && max(page!.image.width, page!.image.height) <= 600,
            "A PDF without a generated thumbnail has an actual bounded page preview")
        try expect(hasPaintedPixels(page?.image), "The PDF preview contains rendered page pixels, not an empty allocation")
        try expect(CaptureCardPreviewPolicy.title(document) == captureTypeLabel(.pdf),
            "A PDF's filename is not repeated above its page preview")

        let art = try await store.importData(pdf(), filename: "Brand proof.ai")
        let illustrator = await CaptureCardPreviewLoader.image(for: CaptureCardPreviewPolicy.requests(store: store, capture: art), cache: cache)
        try expect(hasPaintedPixels(illustrator?.image), "PDF-compatible Illustrator artwork appears before a generated thumbnail exists")
        try await documentCoverCards(store: store, root: root, png: sourceBytes)

        let legacyID = UUID()
        let legacyPath = "Originals/" + legacyID.uuidString + "/Proof.png"
        let legacy = Capture(id: legacyID, kind: .file, attachmentRelativePath: legacyPath, originalFilename: "Proof.png", title: "Proof")
        let legacyURL = root.appendingPathComponent(legacyPath)
        try files.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sourceBytes.write(to: legacyURL)
        let legacyFrame = await CaptureCardPreviewLoader.image(for: CaptureCardPreviewPolicy.requests(store: store, capture: legacy))
        try expect(hasPaintedPixels(legacyFrame?.image) && legacy.kind == .file,
                   "An older generic file card can preview its preserved image without reclassification")
        try await htmlFileCards(store: store, root: root, thumbnail: sourceBytes, image: original, pdf: document)


        let task = Capture(kind: .task, originalText: "Send a concise update", title: "Send a concise update")
        let unsupported = try await store.importData(Data([0, 1, 2, 3]), filename: "Synthetic archive.bin")
        let selected = CaptureCardPreviewPolicy.primaryCapture(capture: task, attachments: [unsupported, document, capture])
        try expect(selected === document, "A text task chooses its first supported page/image attachment over a generic file")
        try expect(CaptureCardPreviewPolicy.title(task) == task.title,
            "The parent task keeps its meaningful title while showing an attachment")
        try expect(CaptureCardPreviewPolicy.primaryCapture(capture: capture, attachments: [document]) === capture,
            "An original on the parent takes priority over a child attachment")
        try expect(CaptureCardPreviewPolicy.primaryCapture(capture: task, attachments: [unsupported]) === unsupported,
            "A task with only unsupported attachments exposes a filename fallback")
        try expect(CaptureCardPreviewPolicy.requests(store: store, capture: unsupported).isEmpty,
            "Generic binary originals are not decoded as scrolling images")
        try expect(CaptureCardPreviewPolicy.fallbackFilename(unsupported) == "Synthetic archive.bin",
            "Unsupported-file fallback retains the exact saved filename")
        let note = Capture(kind: .text, originalText: "A useful pasted paragraph", title: "A useful pasted paragraph")
        let link = Capture(kind: .link, originalURL: "https://example.invalid/fixture", title: "Example reference")
        for text in [note, link, task] {
            try expect(CaptureCardPreviewPolicy.primaryCapture(capture: text, attachments: []) == nil,
                "Text, link and unattached task content does not gain an empty media tile")
            try expect(CaptureCardPreviewPolicy.title(text) == text.title, "Text and link headings remain intact")
        }

        let lines = "First readable line\nSecond readable line\n" + String(repeating: "long body ", count: 500)
        let longNote = Capture(kind: .text, originalText: lines, title: "First readable line")
        try expect(CaptureCardPreviewPolicy.contentText(longNote) == String(lines.prefix(900)),
                   "Card excerpts preserve actual line breaks while bounding long-document work")
        let docText = Capture(kind: .document, originalFilename: "Filename is metadata.docx", title: "Filename is metadata.docx")
        docText.indexedText = "Readable local document opening\nA second line"
        try expect(CaptureCardPreviewPolicy.contentText(docText) == docText.indexedText,
                   "A document without a page thumbnail presents real locally extracted content")
        let metadataOnly = Capture(kind: .file, originalFilename: "Metadata.bin", title: "Metadata.bin")
        metadataOnly.previewDescription = "Fictional binary file type"
        let unavailablePDF = Capture(kind: .pdf, originalFilename: "Unreadable.pdf", title: "Unreadable.pdf")
        unavailablePDF.previewDescription = "PDF document"
        try expect(CaptureCardPreviewPolicy.readablePreviewText(metadataOnly).isEmpty
            && CaptureCardPreviewPolicy.readablePreviewText(unavailablePDF).isEmpty,
            "Generated file-type and unavailable-PDF descriptions are metadata, not readable file previews")
        try expect(CaptureCardPreviewPolicy.contentText(metadataOnly) == metadataOnly.previewDescription
            && CaptureCardPreviewPolicy.contentText(unavailablePDF) == unavailablePDF.previewDescription,
            "Classifying thumbnail text preserves existing descriptions and other content consumers")
        let authoredLikeMetadata = Capture(kind: .document, originalText: "PDF document",
            originalFilename: "Authored.txt", title: "Authored.txt")
        let indexedLikeMetadata = Capture(kind: .image, originalFilename: "Indexed.png", title: "Indexed.png")
        indexedLikeMetadata.indexedText = "Image"
        try expect(CaptureCardPreviewPolicy.readablePreviewText(authoredLikeMetadata) == "PDF document"
            && CaptureCardPreviewPolicy.readablePreviewText(indexedLikeMetadata) == "Image",
            "Actual authored/indexed content remains readable even when its words resemble generated type labels")
        let linkDescription = Capture(kind: .link, originalURL: "https://example.invalid/readable-link", title: "Saved link")
        linkDescription.previewDescription = "A real saved website description"
        try expect(CaptureCardPreviewPolicy.readablePreviewText(linkDescription) == linkDescription.previewDescription,
            "Link description previews keep their existing meaningful text")
        linkDescription.previewDescription = ""
        try expect(CaptureCardPreviewPolicy.readablePreviewText(linkDescription) == linkDescription.originalURL,
            "A link without description retains its saved URL preview")
        try expect(CaptureCardPreviewPolicy.readablePreviewText(longNote) == String(lines.prefix(600)),
            "File preview text work remains bounded before trimming the complete captured source")
        try expect(CaptureCardPreviewPolicy.contentText(task, attachments: [note]) == note.originalText,
                   "A text attachment supplies source content without replacing the authored task title")
        let emptyNote = Capture(kind: .text, originalText: " \n\t", title: "Empty source")
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: task,
            attachments: [emptyNote, longNote, link]) === longNote,
            "Detail skips an empty source and reads the first full text attachment advertised by the task card")
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: task,
            attachments: [longNote]).originalText == lines && lines.count > 900,
            "Detail receives the complete source model rather than the bounded card excerpt")
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: task,
            attachments: [link, longNote]) === link,
            "A link without a generated thumbnail is readable source content")
        try expect(CaptureCardPreviewPolicy.primaryCapture(capture: task, attachments: [longNote, link]) == nil,
            "Reading source selection does not create media tiles for text and link cards")
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: task,
            attachments: [longNote, document, capture]) === document,
            "Existing page/image preference wins over an earlier text source")
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: task,
            attachments: [emptyNote]) === task,
            "A task without readable source content keeps its authored task content")
        note.setConvertedToTask(true)
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: note,
            attachments: [longNote]) === note,
            "A converted text capture retains its own original reading content")
        try expect(CaptureCardPreviewPolicy.primaryReadingCapture(capture: capture,
            attachments: [longNote, document]) === capture,
            "A converted image task retains its own original before its attachments")
        var opens = 0, selections = 0
        for modifiers in [NSEvent.ModifierFlags.command, .shift, [.command, .shift]] {
            CaptureCardInteraction.perform(modifiers: modifiers, select: { selections += 1 }, open: { opens += 1 })
        }
        try expect(opens == 0 && selections == 3, "Command/Shift card activation performs selection only")
        CaptureCardInteraction.perform(modifiers: .control, select: { selections += 1 }, open: { opens += 1 })
        try expect(opens == 0 && selections == 3, "Contextual Control-click performs no ordinary open action")
        CaptureCardInteraction.perform(modifiers: [], select: { selections += 1 }, open: { opens += 1 })
        try expect(opens == 1 && selections == 3, "An unmodified content activation opens exactly once")
        let commandClick = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero,
            modifierFlags: .command, timestamp: 1, windowNumber: 0, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 0)
        let assistiveKey = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.control, .option], timestamp: 2, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
        try expect(commandClick != nil && CaptureCardInteraction.activationModifiers(for: commandClick).contains(.command),
                   "Mouse selection uses the dispatched click's own modifiers")
        try expect(assistiveKey != nil && CaptureCardInteraction.activationModifiers(for: assistiveKey).isEmpty,
                   "Keyboard and assistive activation are not suppressed by a held navigation chord")
        try expect(CaptureCardInteraction.activationModifiers(for: nil).isEmpty,
                   "Programmatic accessibility activation has no invented mouse-selection modifiers")

        try await captionHeadings(store: store)
        try await storeSelectionChanges()

        let invalid = Capture(kind: .image, attachmentRelativePath: "../outside.png",
            originalFilename: "outside.png", title: "outside.png")
        invalid.thumbnailRelativePath = "Previews/other/thumbnail.png"
        try expect(CaptureCardPreviewPolicy.requests(store: store, capture: invalid).isEmpty,
            "Card fallback cannot bypass canonical reference validation")
        let cancelled = Task { await CaptureCardPreviewLoader.image(for: pdfRequests, cache: cache) }
        cancelled.cancel()
        let cancelledImage = await cancelled.value
        try expect(cancelledImage == nil, "Cancelled card work does not publish a cached or fallback image")
        let originalURL = store.root.appendingPathComponent(capture.attachmentRelativePath!)
        let preservedBytes = try Data(contentsOf: originalURL)
        try expect(preservedBytes == sourceBytes, "Previewing and task conversion preserve original file bytes")
        try files.removeItem(at: thumbnailURL)
        try files.removeItem(at: originalURL)
        let removed = await CaptureCardPreviewLoader.image(for: pendingRequests, cache: cache)
        try expect(removed == nil, "Deleted originals and thumbnails cannot display a stale cached image on reload")
        try expect(CaptureCardPreviewPolicy.fallbackFilename(capture) == "Synthetic screenshot.png",
            "A missing original has an explicit filename fallback despite a concise heading")
        print("PASS: \(checks) preview-first card policy and real bounded loader checks")
    }

    /// Measure the real layout's inner bounds, not the fixed-width fixture
    /// wrapper. No window, activation, source file or image decoder is needed.
    private static func measured(_ layout: CaptureCardMediaLayout, width: CGFloat) async throws -> CGSize {
        try await measuredContent(layout { Color.clear }, width: width)
    }

    private static func measuredContent<Content: View>(_ view: Content, width: CGFloat) async throws -> CGSize {
        let probe = CardPreviewSizeProbe()
        let content = view
            .background(GeometryReader { geometry in
                Color.clear.preference(key: CardPreviewMeasuredSize.self, value: geometry.size)
            })
            .onPreferenceChange(CardPreviewMeasuredSize.self) { probe.size = $0 }
            .frame(width: width, alignment: .leading)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            _ = host.fittingSize
            await Task.yield()
        }
        guard let size = probe.size else {
            throw NSError(domain: "CaptureCardPreviewTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The actual media layout did not publish its measured bounds"])
        }
        try expect(size.width.isFinite && size.height.isFinite && size.width >= 0 && size.height > 0,
                   "The native media layout produces finite, positive geometry")
        return size
    }

    private static func htmlFileCards(store: CaptureStore, root: URL, thumbnail: Data,
                                      image: DecodedCapturePreview?, pdf: Capture) async throws {
        let source = Data("<!doctype html><html><body><h1>Saved client page</h1><script>/* local fixture */</script></body></html>".utf8)
        let capture = try await store.importData(source, filename: "Client page.HTML")
        capture.thumbnailRelativePath = "Previews/\(capture.id.uuidString)/thumbnail.png"
        let thumbnailURL = root.appendingPathComponent(capture.thumbnailRelativePath!)
        try FileManager.default.createDirectory(at: thumbnailURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try thumbnail.write(to: thumbnailURL)
        capture.indexedText = String(decoding: source, as: UTF8.self)
        try expect(CaptureCardPreviewPolicy.usesCompactFileFallback(capture)
            && !CaptureCardPreviewPolicy.canPreviewOriginal(capture)
            && CaptureCardPreviewPolicy.requests(store: store, capture: capture).isEmpty,
            "HTML ignores even a valid legacy thumbnail and never requests a blank Quick Look card")
        try expect(CaptureCardPreviewPolicy.fallbackFilename(capture) == "Client page.HTML",
            "The webpage fallback retains its exact saved filename")
        for width: CGFloat in [170, 320, 600] {
            let size = try await measuredContent(CaptureCardThumbnail(store: store, capture: capture), width: width)
            try expect(abs(size.width - width) < 0.5 && size.height < 115,
                "An actual HTML card lays out as compact file details at narrow, standard and expanded widths")
        }
        for slot in [CGSize(width: 34, height: 36), CGSize(width: 88, height: 72)] {
            let size = try await measuredContent(CaptureCardThumbnail(store: store, capture: capture,
                compactFallback: true).frame(height: slot.height), width: slot.width)
            try expect(abs(size.width - slot.width) < 0.5 && abs(size.height - slot.height) < 0.5,
                "Condensed task/archive rows keep the HTML symbol inside their tiny thumbnail slot")
        }
        let task = Capture(kind: .task, originalText: "Review saved work", title: "Review saved work")
        try expect(CaptureCardPreviewPolicy.primaryCapture(capture: task, attachments: [capture, pdf]) === pdf,
            "A stale HTML thumbnail cannot displace a task's real PDF attachment preview")
        try expect(!AIWorkCardPreviewContent(rendered: nil, loading: true, allowsMediaPreview: false).usesMediaHeight,
            "HTML verification begins with compact file details instead of a tall loading canvas")
        if let image {
            let content = AIWorkCardPreviewContent(rendered: .image(image, pages: 1), loading: false,
                                                  allowsMediaPreview: false)
            if case .fallback = content {
                try expect(!content.usesMediaHeight, "An old HTML image result cannot restore a blank AI-file preview")
            } else {
                try expect(false, "HTML must reject a previously rendered bitmap")
            }
        }
        let hasThumbnail = !CaptureCardPreviewPolicy.requests(store: store, capture: capture).isEmpty
        try expect(CollectionPreviewLayout.previewHeight(compact: false, zoom: WorkspaceZoomLayout(factor: 1), count: 1,
                                                          hasThumbnail: hasThumbnail) <= 96,
            "An HTML-only collection reserves compact filename space instead of a media hero")
        let storedURL = root.appendingPathComponent(capture.attachmentRelativePath!)
        let storedBytes = try Data(contentsOf: storedURL)
        try expect(storedBytes == source,
            "Compact HTML presentation never changes the retained webpage bytes")
    }

    private static func googleWorkspaceFiles() async throws {
        let google = "https://docs.google.com/"
        let doc = google + "document/d/Brand_file_"
        let sheet = google + "spreadsheets/d/Q2/edit?range=*FY_26*#range=Q*2_R1_"
        let slides = google + "presentation/d/Pitch/edit?resourcekey=0-B_#slide=id.p8_"
        let ordinary = "https://example.org/guide"
        let chatCases: [(text: String, expected: [String])] = [
            (doc, [doc]),
            ("[Budget](https://docs.google.com/spreadsheets/d/Book/edit?a=1&amp;range=A(B))",
             ["https://docs.google.com/spreadsheets/d/Book/edit?a=1&range=A(B)"]),
            (#"[Budget](https://docs.google.com/spreadsheets/d/Book/edit?range=Q\_2)"#,
             ["https://docs.google.com/spreadsheets/d/Book/edit?range=Q_2"]),
            ("<https://docs.google.com/document/d/Brief/edit?k=A&amp;n=B>",
             ["https://docs.google.com/document/d/Brief/edit?k=A&n=B"]),
            (sheet + ", then " + slides, [sheet, slides]),
            ("[Guide](" + ordinary + ") and “" + sheet + "”.", [sheet]),
            ("**" + sheet + "** and `" + doc + "`", [sheet]),
            ("[" + sheet + "](" + ordinary + ") and [" + doc + "](" + slides + ")", [slides]),
            ("[" + sheet + "](" + sheet + ")_ and " + sheet, [sheet]),
            ("[not a file](https://docs.google.com/document/d/invalid.1)", []),
            ("https://docs.google.com.example.org/document/d/decoy/edit", []),
        ]
        for (text, expected) in chatCases {
            try expect(GoogleWorkspaceChatFile.files(in: text).map(\.url.absoluteString) == expected,
                       "Chat retains the exact file destination from the source Markdown: " + text)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinGoogleFileQA-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let examples: [(path: String, name: String, ext: String)] = [
            ("document/d/brand-brief/edit?tab=t.7#heading=h.demo", "Google Docs", "gdoc"),
            ("spreadsheets/d/estimate/edit?resourcekey=0-a%2Bb#gid=741", "Google Sheets", "gsheet"),
            ("presentation/d/pitch/edit?slide=id.p8#slide=id.p8", "Google Slides", "gslides")
        ]
        for example in examples {
            let literal = "https://docs.google.com/" + example.path
            let url = URL(string: literal)!
            let savedLink = try store.capture(text: literal)[0]
            guard let direct = GoogleWorkspaceFile(url: url), let link = GoogleWorkspaceFile(capture: savedLink) else {
                throw NSError(domain: "CaptureCardPreviewTests", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Unrecognized \(example.name) capture"])
            }
            let linkTarget = await link.destination(store: store, capture: savedLink)
            try expect(direct.product.displayName == example.name && link.product.displayName == example.name,
                       "A real captured link and its URL identify \(example.name)")
            try expect(linkTarget?.absoluteString == literal && direct.url?.absoluteString == literal,
                       "Opening preserves the exact query, percent escapes and fragment")
            let bytes = try JSONSerialization.data(withJSONObject: ["url": literal, "doc_id": "unrelated-id"])
            let shortcut = try await store.importData(bytes, filename: "Client work." + example.ext)
            guard let file = GoogleWorkspaceFile(capture: shortcut) else {
                throw NSError(domain: "CaptureCardPreviewTests", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Unrecognized .\(example.ext) copy"])
            }
            let shortcutTarget = await file.destination(store: store, capture: shortcut)
            try expect(file.product.displayName == example.name && shortcutTarget?.absoluteString == literal,
                       "The owned .\(example.ext) reads its explicit destination")
            let preservedBytes = try store.managedURL(for: shortcut).map { try Data(contentsOf: $0) }
            try expect(preservedBytes == bytes && savedLink.originalURL == literal,
                       "Presentation and resolution preserve the source capture and shortcut bytes")
        }
        for value in [
            "http://docs.google.com/document/d/plain-http/edit",
            "https://docs.google.com.example.org/document/d/decoy/edit",
            "https://docs.google.com@example.org/spreadsheets/d/decoy/edit",
            "https://user@docs.google.com/document/d/private/edit",
            "https://example.org/presentation/d/foreign/edit",
            "https://docs.google.com/forms/d/nope/edit",
            "https://docs.google.com/document/d/",
            "https://drive.google.com/open?id=untyped",
            "file:///document/d/thirdparty/edit"
        ] {
            try expect(GoogleWorkspaceFile(url: URL(string: value)!) == nil,
                       "An unrelated or ambiguous destination stays an ordinary link: \(value)")
        }
        let tenantURL = URL(string: "https://docs.google.com/a/studio.example/spreadsheets/u/0/d/test-sheet/edit#gid=14")!
        let publishedURL = URL(string: "https://docs.google.com/presentation/d/e/published-deck/pub?start=false")!
        try expect(GoogleWorkspaceFile(url: tenantURL)?.product == .sheets
                   && GoogleWorkspaceFile(url: publishedURL)?.product == .slides,
                   "Account-scoped and published files retain their Google product")
        let driveURL = "https://drive.google.com/open?id=typed-shortcut&resourcekey=0-key"
        let driveBytes = try JSONSerialization.data(withJSONObject: ["url": driveURL])
        let driveShortcut = try await store.importData(driveBytes, filename: "Budget.gsheet")
        let driveFile = GoogleWorkspaceFile(capture: driveShortcut)
        let driveTarget = await driveFile?.destination(store: store, capture: driveShortcut)
        try expect(driveFile?.product == .sheets && driveTarget?.absoluteString == driveURL,
                   "Only the typed shortcut supplies a product for a Drive file link")
        let invalidCopies = [
            Data(#"{"doc_id":"unverified"}"#.utf8),
            Data(#"{"url":"https://example.org/document/d/decoy/edit"}"#.utf8),
            Data(#"{"url":"https://docs.google.com/presentation/d/wrong-product/edit"}"#.utf8),
            Data("broken JSON".utf8)
        ]
        for bytes in invalidCopies {
            let shortcut = try await store.importData(bytes, filename: "Unresolved.gdoc")
            guard let file = GoogleWorkspaceFile(capture: shortcut) else {
                throw NSError(domain: "CaptureCardPreviewTests", code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "Missing offline product identity"])
            }
            let destination = await file.destination(store: store, capture: shortcut)
            try expect(file.product.displayName == "Google Docs" && destination == nil,
                       "An unresolved known shortcut keeps its offline type and has no external action")
        }
    }

    private static func lobbyMediaSizing() async throws {
        for width: CGFloat in [320, 400, 1_024] {
            for aspect: CGFloat in [0.5, 0.75, 1.5, 2.5, 4] {
                let size = try await measured(CaptureCardMediaLayout(compact: true,
                    bubbleAspect: aspect, previewFocused: true), width: width)
                try expect(size.width <= width + 0.5 && size.height <= 230.5
                    && abs(size.width / size.height - aspect) < 0.01,
                    "Lobby previews hug the full portrait/page/landscape/panoramic image inside the available column")
            }
            for factor: CGFloat in [0.75, 1.5, 2, 100, .infinity, .nan] {
                let size = try await measured(CaptureCardMediaLayout(compact: true, factor: factor,
                    bubbleAspect: 0.75, previewFocused: true), width: width)
                try expect(size.width <= width + 0.5 && size.height <= 265
                    && abs(size.width / size.height - 0.75) < 0.01,
                    "Zoom keeps complete media bounded and proportional, including invalid scale input")
            }
        }
        let fallback = try await measuredContent(CaptureCardMediaLayout(previewFocused: true, intrinsicContent: true) {
            Text("Preview unavailable").font(.system(size: 12)).padding(6)
        }, width: 320)
        let excerpt = try await measuredContent(CaptureCardMediaLayout(previewFocused: true, intrinsicContent: true) {
            Text("A short document excerpt.").font(.system(size: 12)).padding(6)
        }, width: 320)
        try expect(fallback.height < 60 && excerpt.height < 60 && fallback.width < 220,
                   "Unavailable previews and short text reserve only their readable content and usable click target")
        let legacy = try await measured(CaptureCardMediaLayout(compact: true, bubbleAspect: 1.5), width: 320)
        let explicitLegacy = try await measured(CaptureCardMediaLayout(compact: true,
            bubbleAspect: 1.5, previewFocused: false), width: 400)
        try expect(abs(legacy.width - 96) < 0.5 && abs(legacy.height - 64) < 0.5 && legacy == explicitLegacy,
                   "Task/project thumbnail behavior stays96×64; dense lobby sizing is explicit")
    }

    private static func captionHeadings(store: CaptureStore) async throws {
        let note = try store.capture(text: "Feedback from the project meeting")[0]
        let link = try store.capture(text: "https://example.invalid/project-review")[0]
        for capture in [note, link] {
            let excerpt = CaptureCardPreviewPolicy.contentText(capture)
            try expect(!excerpt.isEmpty &&
                CaptureCardPreviewPolicy.heading(for: capture, hasPreview: false, excerpt: excerpt) == nil,
                "An unnamed text or link card leads with its original content")
            try expect(CaptureCardPreviewPolicy.heading(for: capture, hasPreview: false, excerpt: excerpt, snippetName: "Review shortcut") == "Review shortcut",
                "A named snippet supplies the usual heading on a caption without an explicit title")
            try store.renameCaption(capture, to: "Project review")
            try expect(CaptureCardPreviewPolicy.heading(for: capture, hasPreview: false, excerpt: excerpt) == "Project review"
                && CaptureCardPreviewPolicy.contentText(capture) == excerpt,
                "A renamed card displays its heading and preserves its original text or link")
            try expect(CaptureCardPreviewPolicy.heading(for: capture, hasPreview: false, excerpt: excerpt, snippetName: "Review shortcut") == "Project review",
                "A separate snippet name leaves the caption's chosen title visible")
        }
        let document = try await store.importData(pdf(), filename: "Client brief.pdf")
        try store.renameCaption(document, to: "Client brief")
        try expect(CaptureCardPreviewPolicy.heading(for: document, hasPreview: true, excerpt: "") == "Client brief",
            "An authored heading matching the source filename stem stays visible above the PDF")
        try store.renameCaption(document, to: "Client brief.pdf")
        try store.convertToTask(document)
        try expect(CaptureCardPreviewPolicy.title(document) == "Client brief.pdf" &&
            CaptureCardPreviewPolicy.editableTitle(document) == "Client brief.pdf",
            "A typed filename remains a visible and editable title after conversion to a task")
    }

    /// Real store operations replace trashed/restored objects and change child
    /// membership. Each new rendering pass must resolve the current selection.
    private static func storeSelectionChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCardSelection-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair() }
        let task = try store.createTask(text: "Review synthetic references")
        func selected() -> Capture? { CaptureCardPreviewPolicy.primaryCapture(store: store, capture: task) }
        func reading() -> Capture { CaptureCardPreviewPolicy.primaryReadingCapture(store: store, capture: task) }
        try expect(selected() == nil, "An unattached text task starts without a media selection")
        try expect(reading() === task, "The live store reader starts with the unattached task itself")
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let link = try store.capture(text: "https://example.invalid/selection-fixture", at: base,
            parentTask: task)[0]
        try expect(reading() === link && selected() == nil,
            "Attaching a link changes the live detail source without changing the card media policy")
        try store.moveToTrash(link)
        try expect(reading() === task, "Trashing the only source immediately restores parent task reading")
        let trashedLink = store.trashedCaptures.first { $0.id == link.id }!
        try store.restoreFromTrash(trashedLink)
        let restoredLink = store.captures.first { $0.id == link.id }!
        try expect(restoredLink !== link && reading() === restoredLink,
            "Source recovery resolves the current restored object rather than a stale attachment")
        let generic = try await store.importData(Data([0, 1, 2, 3]), filename: "selection.bin",
            at: base.addingTimeInterval(1), parentTask: task)
        try expect(selected() === generic, "An unsupported attached original remains an actionable fallback")
        let page = try await store.importData(pdf(), filename: "selection.pdf",
            at: base.addingTimeInterval(2), parentTask: task)
        try expect(selected() === page, "A newly attached PDF replaces the generic fallback without changing its parent")
        let image = try await store.importData(png(), filename: "selection.png",
            at: base.addingTimeInterval(3), parentTask: task)
        try expect(selected() === page, "The earliest supported media wins over a later image")
        restoredLink.thumbnailRelativePath = "Previews/\(restoredLink.id.uuidString)/thumbnail.png"
        try store.save(captures: [restoredLink])
        try expect(selected() === restoredLink, "A generated thumbnail makes an older link the live primary preview")
        restoredLink.thumbnailRelativePath = nil
        try store.save(captures: [restoredLink])
        try expect(selected() === page, "Removing thumbnail availability selects the next supported attachment")
        let previousID = page.id
        try store.moveToTrash(page)
        try expect(selected() === image, "Trashed children immediately leave primary selection")
        let trashed = store.trashedCaptures.first { $0.id == previousID }!
        try store.restoreFromTrash(trashed)
        let restored = store.captures.first { $0.id == previousID }!
        try expect(restored !== page && selected() === restored,
            "Restoring a child selects its current model, never the retained pre-trash instance")
        try store.convertToTask(restored)
        try expect(restored.parentTaskID == nil && selected() === image,
            "Promoting a child to an independent task removes it from its former parent's preview")
        try expect(CaptureCardPreviewPolicy.primaryCapture(store: store, capture: restored) === restored,
            "A converted PDF task keeps its own original as its primary preview")
        let child = try await store.importData(png(), filename: "child-of-pdf-task.png", parentTask: restored)
        try expect(child.parentTaskID == restored.id
            && CaptureCardPreviewPolicy.primaryCapture(store: store, capture: restored) === restored,
            "An original-bearing parent stays primary even after an image child arrives")
        let tiedA = try await store.importData(png(), filename: "tie-a.png", at: base, parentTask: task)
        let tiedB = try await store.importData(png(), filename: "tie-b.png", at: base, parentTask: task)
        let expectedTie = tiedA.id.uuidString < tiedB.id.uuidString ? tiedA : tiedB
        try expect(selected() === expectedTie, "Equal capture dates retain deterministic UUID ordering")
        try store.moveToTrash(expectedTie)
        let remainingTie = expectedTie === tiedA ? tiedB : tiedA
        try expect(selected() === remainingTie, "Removing a tied winner selects the remaining current child")
    }

    private static func documentCoverCards(store: CaptureStore, root: URL, png: Data) async throws {
        let files = FileManager.default
        let staging = root.appendingPathComponent("cover-fixtures")
        for (ext, member) in [("pptx", "docProps/thumbnail.png"), ("pages", "preview.png"),
                              ("sketch", "previews/preview.png"), ("odt", "Thumbnails/thumbnail.png"),
                              ("docx", "word/media/image1.png")] {
            let path = staging.appendingPathComponent(member)
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: path)
            let bundle = root.appendingPathComponent("With images." + ext)
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = staging
            zip.arguments = ["-q", "-0", bundle.path, member]
            try zip.run()
            zip.waitUntilExit()
            try expect(zip.terminationStatus == 0, "Built document cover fixture")
            let capture = try await store.importFile(bundle)
            capture.indexedText = "With images"
            let frame = await CaptureCardPreviewLoader.image(for: CaptureCardPreviewPolicy.requests(store: store, capture: capture))
            if ext == "docx" {
                try expect(frame == nil, "An arbitrary inline image is never presented as the document cover")
                continue
            }
            try expect(frame?.image.width == 600 && frame?.image.height == 400 && hasPaintedPixels(frame?.image),
                       "The " + ext + " card uses the saved cover pixels before its text excerpt")
            if ext == "pptx" {
                let reopened = try CaptureStore(root: store.root, repairArchiveOnOpen: false)
                guard let previous = reopened.currentCapture(id: capture.id) else { throw NSError(domain: "Missing fixture after reopen", code: 1) }
                let recovered = await CaptureCardPreviewLoader.image(for: CaptureCardPreviewPolicy.requests(store: reopened, capture: previous))
                try expect(hasPaintedPixels(recovered?.image) && previous.thumbnailRelativePath == nil, "Reopening a saved deck recovers its cover without a thumbnail or reimport")
                let data = try Data(contentsOf: bundle)
                let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Fixture",
                    threadID: "cover", threadTitle: "Deck", parentThreadID: nil, turnID: "one",
                    occurredAt: Date(), prompt: "Create a deck with images",
                    outputs: [.init(id: "deck", path: "With images.pptx", operation: "created", content: data)])
                guard let item = try await store.importAIWork(receipt, projectName: nil).first,
                      let output = AIWorkConversationFile(store: store, item: item),
                      case .image(let bitmap, _) = await AIWorkConversationRenderer.shared.render(output),
                      hasPaintedPixels(bitmap.image) else { throw NSError(domain: "Verified AI deck must show its saved cover", code: 1) }
                try Data(repeating: 0, count: data.count).write(to: store.managedURL(for: item)!)
                guard case .unavailable = await AIWorkConversationRenderer.shared.render(output) else {
                    throw NSError(domain: "A changed AI deck must not reuse cached artwork", code: 1)
                }
            }
        }
    }

    private static func png() throws -> Data {
        guard let context = CGContext(data: nil, width: 2400, height: 1600, bitsPerComponent: 8,
            bytesPerRow: 9600, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw NSError(domain: "Fixture", code: 1) }
        context.setFillColor(CGColor(red: 0.12, green: 0.5, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1600))
        let data = NSMutableData()
        guard let image = context.makeImage(), let target = CGImageDestinationCreateWithData(data,
            "public.png" as CFString, 1, nil) else { throw NSError(domain: "Fixture", code: 2) }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw NSError(domain: "Fixture", code: 3) }
        return data as Data
    }

    private static func pdf() throws -> Data {
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 300, height: 420), flipped: false) { bounds in
            NSColor.white.setFill(); bounds.fill()
            NSColor.systemPurple.setFill(); bounds.insetBy(dx: 20, dy: 20).fill()
            return true
        }
        guard let page = PDFPage(image: image) else { throw NSError(domain: "Fixture", code: 4) }
        document.insert(page, at: 0)
        guard let data = document.dataRepresentation() else { throw NSError(domain: "Fixture", code: 5) }
        return data
    }

    private static func hasPaintedPixels(_ image: CGImage?) -> Bool {
        guard let image else { return false }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.deviceRGB) else { return false }
        let channels = [color.redComponent, color.greenComponent, color.blueComponent]
        return color.alphaComponent > 0.9 && (channels.max()! - channels.min()!) > 0.08
    }
}
