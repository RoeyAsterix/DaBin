import AppKit
import ImageIO
import UniformTypeIdentifiers

enum RichNoteError: LocalizedError {
    case tooLarge, unreadable, unsafeRichContent
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "This note is too large. Keep text under 1 MB and embedded content under 16 MB, or add files as separate project cards."
        case .unreadable: return "The formatted note couldn’t be read. Its original data is kept, and editing is paused to protect it."
        case .unsafeRichContent: return "This rich content exceeds the note’s image limits or contains unsupported embedded objects. Add images with the attachment button, or paste text without formatting."
        }
    }
}
/// A self-contained native document, with plain text retained for indexing and
/// older archives. Embedded file wrappers never depend on an external path.
enum RichNoteDocument {
    static let maximumBytes = 16 * 1024 * 1024
    static let maximumImageDimension = 2400
    static let maximumAttachments = 32
    // About 61 MiB of decoded RGBA: 16-bit sources consume twice the budget.
    static let maximumDocumentImagePixels = 16_000_000

    static func encode(_ text: NSAttributedString) throws -> Data {
        try validateAttachments(in: text)
        let data = try text.data(from: NSRange(location: 0, length: text.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        guard data.count <= maximumBytes, text.string.utf8.count <= 1_000_000 else {
            throw RichNoteError.tooLarge
        }
        _ = try preflight(data)
        return data
    }

    static func decode(_ data: Data?, fallback: String) -> NSAttributedString {
        if let data, let document = try? read(data) {
            return document
        }
        return NSAttributedString(string: fallback, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.textColor])
    }

    static func read(_ data: Data) throws -> NSAttributedString {
        _ = try preflight(data)
        let document = try NSAttributedString(data: data,
            options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
        try validateAttachments(in: document)
        return document
    }

    /// Resolve each native file reference against the validated wrapper tree,
    /// charging repeated references repeatedly before AppKit creates cells.
    private static func preflight(_ data: Data) throws -> FileWrapper {
        guard data.count <= maximumBytes, let wrapper = FileWrapper(serializedRepresentation: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var count = 0, bytes = 0, budget = ImageBudget()
        var filePixels: [String: Int] = [:], fileBytes: [String: Int] = [:], references: [[String]] = []
        func safe(_ name: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
                && !name.contains("/") && !name.contains("\\")
                && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        func visit(_ value: FileWrapper, name: String?, path: String, depth: Int) throws {
            count += 1
            guard count <= 2048, depth <= 16, !value.isSymbolicLink else { throw CocoaError(.fileReadCorruptFile) }
            if value.isRegularFile, let data = value.regularFileContents {
                bytes += data.count
                guard bytes <= maximumBytes else { throw RichNoteError.tooLarge }
                fileBytes[path] = data.count
                if name?.lowercased().hasSuffix(".rtf") == true
                    || data.starts(with: Data("{\\rtf".utf8)) {
                    references += try validateRTF(data, allowingFileAttachments: true)
                    filePixels[path] = 0
                } else {
                    let before = budget.pixels
                    try budget.include(data, filename: name)
                    filePixels[path] = budget.pixels - before
                }
            }
            else if value.isDirectory, let children = value.fileWrappers {
                for (name, child) in children {
                    guard safe(name), child.preferredFilename.map(safe) != false else { throw CocoaError(.fileReadCorruptFile) }
                    try visit(child, name: name, path: path.isEmpty ? name : path + "/" + name, depth: depth + 1)
                }
            } else { throw CocoaError(.fileReadCorruptFile) }
            guard bytes <= maximumBytes else { throw RichNoteError.tooLarge }
        }
        try visit(wrapper, name: wrapper.preferredFilename, path: "", depth: 0)
        guard references.count <= maximumAttachments else { throw RichNoteError.unsafeRichContent }
        var referencedPixels = 0, referencedBytes = 0
        for names in references {
            guard let pixels = names.compactMap({ filePixels[$0] }).first,
                  let bytes = names.compactMap({ fileBytes[$0] }).first else { throw RichNoteError.unsafeRichContent }
            referencedBytes += bytes
            guard referencedBytes <= maximumBytes else { throw RichNoteError.tooLarge }
            referencedPixels += pixels
            guard referencedPixels <= maximumDocumentImagePixels else { throw RichNoteError.unsafeRichContent }
        }
        return wrapper
    }

    /// RTF can carry inline pictures/objects which AppKit would parse before
    /// the editor can inspect their decoded size. Accept text formatting only;
    /// RTFD has a separate, preflighted file-wrapper path for attachments.
    static func readRTF(_ data: Data) throws -> NSAttributedString {
        let document = try readFormattingRTF(data, maximumEncodedBytes: maximumBytes)
        try validateAttachments(in: document)
        return document
    }

    /// Clipboard capture and document indexing need readable text, not note
    /// editing admission. Keep their existing text limits while sharing the
    /// same pre-decode rejection of embedded pictures, objects and file links.
    static func readTextRTF(_ data: Data, maximumEncodedBytes: Int) throws -> String {
        try readFormattingRTF(data, maximumEncodedBytes: maximumEncodedBytes).string
    }

    private static func readFormattingRTF(_ data: Data, maximumEncodedBytes: Int) throws -> NSAttributedString {
        guard maximumEncodedBytes > 0, data.count <= maximumEncodedBytes else { throw RichNoteError.tooLarge }
        _ = try validateRTF(data, allowingFileAttachments: false)
        let document = try NSAttributedString(data: data,
            options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        var containsAttachment = false
        document.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.length)) { value, _, _ in
            if value != nil { containsAttachment = true }
        }
        guard !containsAttachment else { throw RichNoteError.unsafeRichContent }
        return document
    }

    private static func validateRTF(_ data: Data, allowingFileAttachments: Bool) throws -> [[String]] {
        guard data.count <= maximumBytes else { throw RichNoteError.tooLarge }
        let bytes = Array(data)
        var index = 0, references: [[String]] = []
        let blocked: Set<String> = ["pict", "object", "objdata", "bin", "shppict", "nonshppict"]
        while index < bytes.count {
            guard bytes[index] == 92 else { index += 1; continue }
            index += 1
            guard index < bytes.count else { break }
            // Escaped slash/braces and hex characters are literal text, not
            // new control words. Do not mistake a typed "\\pict" for an image.
            if bytes[index] == 92 || bytes[index] == 123 || bytes[index] == 125 { index += 1; continue }
            if bytes[index] == 39 { index = min(bytes.count, index + 3); continue }
            let start = index
            while index < bytes.count, (65...90).contains(bytes[index]) || (97...122).contains(bytes[index]) { index += 1 }
            guard index > start else { index += 1; continue }
            let word = String(decoding: bytes[start..<index], as: UTF8.self).lowercased()
            guard !blocked.contains(word) else { throw RichNoteError.unsafeRichContent }
            if word == "nextgraphic" || word == "nextattachment" {
                references.append(referenceNames(bytes, from: index))
                guard allowingFileAttachments, references.count <= maximumAttachments else { throw RichNoteError.unsafeRichContent }
            }
        }
        return references
    }

    private static func referenceNames(_ bytes: [UInt8], from start: Int) -> [String] {
        var index = start, name: [UInt8] = []
        if index < bytes.count, bytes[index] == 32 { index += 1 }
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte { case 48...57: return byte - 48; case 65...70: return byte - 55; case 97...102: return byte - 87; default: return nil }
        }
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 123 || byte == 125 || byte == 10 || byte == 13 { break }
            if byte == 92 {
                guard index + 1 < bytes.count else { break }
                if [UInt8(92), 123, 125].contains(bytes[index + 1]) { name.append(bytes[index + 1]); index += 2; continue }
                if bytes[index + 1] == 39, index + 3 < bytes.count,
                   let high = hex(bytes[index + 2]), let low = hex(bytes[index + 3]) {
                    name.append(high * 16 + low); index += 4; continue
                }
                break // Following native size/control metadata, not a filename.
            }
            name.append(byte); index += 1
        }
        return [String.Encoding.utf8, .windowsCP1252, .macOSRoman].compactMap {
            String(data: Data(name), encoding: $0)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct ImageBudget {
        var pixels = 0
        var images = 0
        mutating func include(_ data: Data, filename: String?) throws {
            let expectsImage = filename.flatMap { UTType(filenameExtension: ($0 as NSString).pathExtension) }?.conforms(to: .image) == true
            guard let source = CGImageSourceCreateWithData(data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(source) != nil else {
                if expectsImage { throw RichNoteError.unsafeRichContent }
                // ImageIO can return an untyped, zero-frame source even for
                // ordinary text. It is a file attachment, not a bad bitmap.
                return
            }
            guard CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0,
                    [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
                  let depth = (properties[kCGImagePropertyDepth] as? NSNumber)?.int64Value,
                  width > 0, height > 0,
                  width <= Int64(maximumImageDimension), height <= Int64(maximumImageDimension),
                  (1...16).contains(depth) else {
                throw RichNoteError.unsafeRichContent
            }
            // Dimensions were bounded before multiplication or native decoding.
            pixels += Int(width * height * ((depth + 7) / 8)); images += 1
            guard pixels <= maximumDocumentImagePixels, images <= maximumAttachments else {
                throw RichNoteError.unsafeRichContent
            }
        }
    }

    /// Also protects attributed insertions, saved-document reopening and
    /// formatting/autosave paths which do not originate at the pasteboard.
    struct AttachmentUsage {
        var count = 0
        var encodedBytes = 0
    }

    @discardableResult static func validateAttachments(in document: NSAttributedString) throws -> AttachmentUsage {
        guard document.string.utf8.count <= 1_000_000 else { throw RichNoteError.tooLarge }
        var budget = ImageBudget(), usage = AttachmentUsage(), failure: Error?
        document.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.length)) { value, range, stop in
            guard let value else { return }
            do {
                guard let attachment = value as? NSTextAttachment,
                      let wrapper = attachment.fileWrapper, wrapper.isRegularFile,
                      let data = wrapper.regularFileContents, data.count <= maximumBytes else {
                    throw RichNoteError.unsafeRichContent
                }
                for _ in 0..<range.length {
                    usage.count += 1
                    guard usage.count <= maximumAttachments else { throw RichNoteError.unsafeRichContent }
                    usage.encodedBytes += data.count
                    guard usage.encodedBytes <= maximumBytes else { throw RichNoteError.tooLarge }
                    try budget.include(data, filename: wrapper.preferredFilename)
                }
            } catch { failure = error; stop.pointee = true }
        }
        if let failure { throw failure }
        return usage
    }

    static func merging(_ first: WorkspaceScratchpad, _ second: WorkspaceScratchpad,
                        separator: String) -> Data? {
        guard first.richTextRTFD != nil || second.richTextRTFD != nil else { return nil }
        for data in [first.richTextRTFD, second.richTextRTFD].compactMap({ $0 }) {
            guard (try? read(data)) != nil else { return nil }
        }
        if first.text.isEmpty { return second.richTextRTFD }
        if second.text.isEmpty { return first.richTextRTFD }
        let text = NSMutableAttributedString(attributedString: decode(first.richTextRTFD, fallback: first.text))
        text.append(NSAttributedString(string: separator))
        text.append(decode(second.richTextRTFD, fallback: second.text))
        return try? encode(text)
    }

    @MainActor static func pdf(_ note: WorkspaceScratchpad) throws -> Data {
        // Display may show a readable fallback for protected rich data. A
        // saved/exported copy must never report that incomplete fallback as
        // the full note or silently discard its embedded content.
        let document = try note.richTextRTFD.map(read) ?? decode(nil, fallback: note.text)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 720))
        view.appearance = NSAppearance(named: .aqua)
        view.drawsBackground = true; view.backgroundColor = .white
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.textStorage?.setAttributedString(fittingAttachments(document))
        view.textContainer?.containerSize = NSSize(width: 516, height: CGFloat.greatestFiniteMagnitude)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        let height = (view.layoutManager?.usedRect(for: view.textContainer!).height ?? 720) + 24
        guard height.isFinite, height <= 144_000 else { throw RichNoteError.tooLarge }
        view.setFrameSize(NSSize(width: 540, height: max(120, height)))
        let printInfo = NSPrintInfo()
        printInfo.paperSize = NSSize(width: 612, height: 792)
        printInfo.topMargin = 36; printInfo.bottomMargin = 36
        printInfo.leftMargin = 36; printInfo.rightMargin = 36
        printInfo.horizontalPagination = .fit; printInfo.verticalPagination = .automatic
        let data = NSMutableData()
        let operation = NSPrintOperation.pdfOperation(with: view, inside: view.bounds, to: data, printInfo: printInfo)
        operation.showsPrintPanel = false; operation.showsProgressPanel = false
        guard operation.run(), data.length > 0 else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    @MainActor static func attachment(url: URL, maximumRegularFileBytes: Int = maximumBytes) throws -> NSAttributedString {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentTypeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let isImage = values.contentType?.conforms(to: .image) == true
        // Images keep their bounded downsampling route. Ordinary files retain
        // their exact bytes, so reject them before reading past the note budget.
        let readLimit = isImage ? maximumBytes : min(maximumBytes, max(0, maximumRegularFileBytes))
        guard size <= readLimit else { throw RichNoteError.tooLarge }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= readLimit else { throw RichNoteError.tooLarge }
        if isImage {
            return try imageAttachment(data: data)
        }
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = url.lastPathComponent
        let attachment = NSTextAttachment(fileWrapper: wrapper)
        return NSAttributedString(attachment: attachment)
    }

    @MainActor static func imageAttachment(data: Data) throws -> NSAttributedString {
        guard data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumImageDimension,
                kCGImageSourceShouldCacheImmediately: false] as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target), bytes.length <= maximumBytes else { throw RichNoteError.tooLarge }
        let wrapper = FileWrapper(regularFileWithContents: bytes as Data)
        wrapper.preferredFilename = "Image.png"
        let attachment = NSTextAttachment(fileWrapper: wrapper)
        let factor = min(1, min(480 / CGFloat(image.width), 480 / CGFloat(image.height)))
        let size = NSSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
        attachment.bounds = NSRect(origin: .zero, size: size)
        let nativeImage = NSImage(cgImage: image, size: size)
        attachment.attachmentCell = NSTextAttachmentCell(imageCell: nativeImage)
        return NSAttributedString(attachment: attachment)
    }

    /// AppKit's RTFD reader restores original image cells rather than the
    /// transient attachment.bounds. Fit the actual display cell on reopening.
    @MainActor static func fittingAttachments(_ document: NSAttributedString, maximumDimension: CGFloat = 480) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: document)
        result.enumerateAttribute(.attachment, in: NSRange(location: 0, length: result.length)) { value, _, _ in
            guard let attachment = value as? NSTextAttachment,
                  let cell = attachment.attachmentCell as? NSTextAttachmentCell,
                  let image = cell.image, image.size.width > 0, image.size.height > 0 else { return }
            let factor = min(1, min(maximumDimension / image.size.width, maximumDimension / image.size.height))
            guard factor < 1, let fitted = image.copy() as? NSImage else { return }
            fitted.size = NSSize(width: image.size.width * factor, height: image.size.height * factor)
            attachment.attachmentCell = NSTextAttachmentCell(imageCell: fitted)
            attachment.bounds = NSRect(origin: .zero, size: fitted.size)
        }
        return result
    }
}
