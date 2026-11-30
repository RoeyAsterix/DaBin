import AppKit
import Foundation

enum CaptureClipboardItem: Equatable {
    case text(String)
    case richText(text: String, rtfd: Data)
    case webURL(String)
    case file(URL)
}

struct CaptureClipboardPayload: Equatable {
    let items: [CaptureClipboardItem]
}

enum CaptureClipboardError: LocalizedError, Equatable {
    case noContent
    case missingSavedOriginal(String)
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .noContent:
            return "This action has no content to copy."
        case .missingSavedOriginal(let name):
            return "The saved original for \(name) is unavailable."
        case .writeFailed:
            return "macOS could not write this action to the clipboard."
        }
    }
}

/// Reconstructs an action's captured content without reading its source app or
/// original external location. AI deliverables use a verified outgoing snapshot
/// or their original tool link; ordinary files retain their managed-copy behavior.
@MainActor
final class CaptureClipboardService {
    typealias ManagedURLResolver = (Capture) -> URL?
    typealias PayloadWriter = (CaptureClipboardPayload) -> Bool

    private let writer: PayloadWriter

    init(writer: @escaping PayloadWriter) {
        self.writer = writer
    }

    convenience init() {
        self.init(writer: Self.systemWriter())
    }

    convenience init(pasteboard: NSPasteboard) {
        self.init(writer: Self.writer(for: pasteboard))
    }

    func payload(for captures: [Capture], managedURL: ManagedURLResolver,
                 stagingRoot: URL? = nil) throws -> CaptureClipboardPayload {
        var usedNames = Set<String>()
        // Ordinary file URLs retain their existing names. Reserve those first so
        // an AI snapshot cannot collide with them, regardless of selection order.
        for capture in captures where !AIWorkFileTransfer.representsFile(capture) {
            switch capture.kind {
            case .image, .video, .pdf, .document, .ai, .file:
                if let source = managedURL(capture) {
                    _ = AIWorkFileTransfer.uniqueFilename(source.lastPathComponent, used: &usedNames)
                }
            case .link, .text, .task: break
            }
        }
        let items = try captures.map { capture -> CaptureClipboardItem in
            if let transfer = try AIWorkFileTransfer.prepare(capture, source: managedURL(capture),
                                                            stagingRoot: stagingRoot, usedNames: &usedNames) {
                switch transfer {
                case .saved(let snapshot):
                    // The snapshot stays on disk after this scope for delayed
                    // pasteboard consumers, independently of archive changes.
                    return .file(snapshot.url)
                case .original(let url): return .webURL(url.absoluteString)
                }
            }
            switch capture.kind {
            case .link:
                guard let value = firstNonempty(capture.originalURL, capture.originalText, capture.title) else {
                    throw CaptureClipboardError.noContent
                }
                return .webURL(value)
            case .text, .task:
                guard let value = firstNonempty(capture.originalText, capture.title) else {
                    throw CaptureClipboardError.noContent
                }
                return .text(value)
            case .image, .video, .pdf, .document, .ai, .file:
                guard let url = managedURL(capture) else {
                    throw CaptureClipboardError.missingSavedOriginal(capture.originalFilename ?? capture.title)
                }
                return .file(url)
            }
        }
        guard !items.isEmpty else { throw CaptureClipboardError.noContent }
        return CaptureClipboardPayload(items: items)
    }

    @discardableResult
    func copy(_ captures: [Capture], managedURL: ManagedURLResolver,
              stagingRoot: URL? = nil) throws -> CaptureClipboardPayload {
        let payload = try payload(for: captures, managedURL: managedURL, stagingRoot: stagingRoot)
        guard writer(payload) else { throw CaptureClipboardError.writeFailed }
        return payload
    }

    /// Notes use the same injectable, local-only writer as saved captures.
    func copyText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CaptureClipboardError.noContent }
        guard writer(CaptureClipboardPayload(items: [.text(text)])) else { throw CaptureClipboardError.writeFailed }
    }

    func copyNote(_ note: WorkspaceScratchpad) throws {
        guard let rich = note.richTextRTFD else { try copyText(note.text); return }
        guard !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              rich.count <= WorkspaceScratchpad.maximumRichTextBytes else { throw CaptureClipboardError.noContent }
        guard writer(CaptureClipboardPayload(items: [.richText(text: note.text, rtfd: rich)])) else {
            throw CaptureClipboardError.writeFailed
        }
    }

    private func firstNonempty(_ values: String?...) -> String? {
        values.first { value in
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? nil
    }

    private static func systemWriter() -> PayloadWriter {
        writer(for: .general)
    }

    private static func writer(for pasteboard: NSPasteboard) -> PayloadWriter {
        { payload in
            let objects: [NSPasteboardWriting] = payload.items.map { item in
                switch item {
                case .text(let value):
                    return value as NSString
                case .richText(let text, let data):
                    let item = NSPasteboardItem()
                    item.setString(text, forType: .string)
                    item.setData(data, forType: .rtfd)
                    return item
                case .webURL(let value):
                    let item = NSPasteboardItem()
                    item.setString(value, forType: .URL)
                    item.setString(value, forType: .string)
                    return item
                case .file(let url):
                    return url as NSURL
                }
            }
            return AppClipboard.writeObjects(objects, to: pasteboard)
        }
    }
}
