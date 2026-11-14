import Foundation
import CryptoKit
import CoreGraphics
import ImageIO
import Darwin

/// A snapshot of a user-authorized local library. No operation in this adapter
/// writes to the companion's files or connects to a reMarkable account.
struct ReMarkableLibrarySnapshot: Sendable {
    let root: URL
    let notebooks: [ReMarkableNotebook]
    let warnings: [String]
}

struct ReMarkableNotebook: Sendable {
    let id: String
    let title: String
    let modifiedAt: Date
    let createdAt: Date?
    let fingerprint: String
    let sourceURL: URL
    let folderPath: String
    let pages: [Page]
    fileprivate let root: URL
    fileprivate let inputs: [URL]
    fileprivate let originalPDF: URL?
    fileprivate let exportedFile: URL?
    struct Page: Sendable {
        let id: String
        let inkURL: URL?
        let originalPDFPage: Int?
        let template: String?
    }
}

struct ReMarkableRenderResult: Sendable {
    let url: URL
    let warnings: [String]
}

enum ReMarkableLibraryError: LocalizedError {
    case unsafePath, limit, malformed, changed, unavailable, unsupported(String), noLibrary
    var errorDescription: String? {
        switch self {
        case .unsafePath: return "Choose the local reMarkable library or an export folder. Linked files outside that folder cannot be imported."
        case .limit: return "This notebook exceeds DaBin's local import limits. Export a smaller PDF from reMarkable."
        case .malformed: return "The notebook is incomplete or has an unreadable format. Let reMarkable finish syncing and try again."
        case .changed: return "The notebook changed during import. DaBin will retry after reMarkable finishes syncing."
        case .unavailable: return "Some notebook pages have not downloaded. Open the notebook in reMarkable and sync again."
        case .unsupported(let feature): return "\(feature) needs a PDF export from reMarkable for an accurate preview."
        case .noLibrary: return "No local notebooks or PDF/image exports were found in this folder."
        }
    }
}

enum ReMarkableLibrary {
    static let maximumPages = 500
    static let maximumFileBytes = 128 * 1024 * 1024
    static let maximumMetadataBytes = 1024 * 1024
    static let maximumDiscoveryEntries = 50_000
    static let maximumLibraryMetadataBytes = 16 * 1024 * 1024

    static func scan(root selectedRoot: URL) throws -> ReMarkableLibrarySnapshot {
        let root = selectedRoot.standardizedFileURL.resolvingSymlinksInPath()
        try requireSafe(root, inside: root, directory: true)
        let files = try discover(root)
        let metadataFiles = files.filter { $0.pathExtension == "metadata" }
        var notebooks: [ReMarkableNotebook] = [], warnings: [String] = [], totalPages = 0
        func warn(_ value: String) { if warnings.count < 100 { warnings.append(boundedText(value, limit: 4000)) } }
        if !metadataFiles.isEmpty {
            // Read metadata only. Account configuration, credentials and logs
            // are deliberately outside the recognized filename extensions.
            var records: [URL: [String: Any]] = [:]
            guard metadataFiles.count <= 20_000 else { throw ReMarkableLibraryError.limit }
            var metadataBytes = 0
            for url in metadataFiles {
                do {
                    let bytes = try read(url, root: root, maximumBytes: maximumMetadataBytes)
                    metadataBytes += bytes.count
                    guard metadataBytes <= maximumLibraryMetadataBytes else { throw ReMarkableLibraryError.limit }
                    if let record = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] { records[url] = record }
                    else { warn("One notebook's metadata is still syncing or cannot be read.") }
                } catch {
                    if metadataBytes > maximumLibraryMetadataBytes { throw ReMarkableLibraryError.limit }
                    warn("One notebook's metadata is still syncing or cannot be read.")
                }
            }
            let identities = records.keys.map { $0.deletingPathExtension().lastPathComponent }
            guard Set(identities).count == identities.count else {
                throw ReMarkableLibraryError.unsupported("Multiple copies of the same library; choose one library folder")
            }
            let byID = Dictionary(records.map { ($0.key.deletingPathExtension().lastPathComponent, $0.value) },
                                  uniquingKeysWith: { first, _ in first })
            for url in metadataFiles {
                guard let metadata = records[url], metadata["type"] as? String == "DocumentType",
                      !isRemoved(metadata, all: byID) else { continue }
                do {
                    let item = try notebook(metadata: metadata, url: url, root: root, records: byID)
                    totalPages += item.pages.count
                    guard totalPages <= 20_000 else { throw ReMarkableLibraryError.limit }
                    notebooks.append(item)
                } catch {
                    if totalPages > 20_000 { throw ReMarkableLibraryError.limit }
                    warn(boundedText(metadata["visibleName"] as? String ?? "A notebook") + ": " + error.localizedDescription)
                }
            }
        } else {
            let exports = files.filter { ["pdf", "png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            guard exports.count <= 20_000 else { throw ReMarkableLibraryError.limit }
            for url in exports {
                do { notebooks.append(try exported(url, root: root)) }
                catch { warn(url.lastPathComponent + ": " + error.localizedDescription) }
            }
        }
        guard !notebooks.isEmpty || !warnings.isEmpty || !metadataFiles.isEmpty else { throw ReMarkableLibraryError.noLibrary }
        return .init(root: root, notebooks: notebooks.sorted {
            $0.modifiedAt == $1.modifiedAt ? $0.id < $1.id : $0.modifiedAt > $1.modifiedAt
        }, warnings: Array(warnings.prefix(100)))
    }

    /// Render only into DaBin-owned staging. The caller retains the source
    /// security scope until this returns, then imports the immutable PDF.
    static func render(notebook: ReMarkableNotebook, to destination: URL) throws -> ReMarkableRenderResult {
        guard destination.isFileURL, !isInside(destination, root: notebook.root),
              !FileManager.default.fileExists(atPath: destination.path) else { throw ReMarkableLibraryError.unsafePath }
        guard try fingerprint(notebook.inputs, root: notebook.root) == notebook.fingerprint else {
            throw ReMarkableLibraryError.changed
        }
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: destination) } }
        if let export = notebook.exportedFile, export.pathExtension.lowercased() == "pdf" {
            let bytes = try read(export, root: notebook.root, maximumBytes: maximumFileBytes)
            guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
                  pdf.numberOfPages > 0, pdf.numberOfPages <= maximumPages, !pdf.isEncrypted else {
                throw ReMarkableLibraryError.malformed
            }
            try bytes.write(to: destination, options: [.withoutOverwriting])
        } else {
            try draw(notebook, to: destination)
        }
        guard try fingerprint(notebook.inputs, root: notebook.root) == notebook.fingerprint else {
            throw ReMarkableLibraryError.changed
        }
        committed = true
        let hasTemplate = notebook.pages.contains { ![nil, "", "Blank"].contains($0.template) }
        return .init(url: destination, warnings: hasTemplate ? ["Notebook paper templates are shown on plain paper; the handwriting and page order are preserved."] : [])
    }

    private static func notebook(metadata: [String: Any], url: URL, root: URL,
                                 records: [String: [String: Any]]) throws -> ReMarkableNotebook {
        let id = url.deletingPathExtension().lastPathComponent
        guard safeComponent(id) else { throw ReMarkableLibraryError.unsafePath }
        let base = url.deletingPathExtension()
        let contentURL = base.appendingPathExtension("content")
        let content = try dictionary(contentURL, root: root)
        let kind = content["fileType"] as? String ?? "notebook"
        guard ["notebook", "pdf"].contains(kind) else { throw ReMarkableLibraryError.unsupported("This document format") }
        if let orientation = content["orientation"] as? String, orientation != "portrait" {
            throw ReMarkableLibraryError.unsupported("Landscape notebooks")
        }
        if let transform = content["transform"] {
            guard let matrix = transform as? [String: Any] else { throw ReMarkableLibraryError.unsupported("Transformed notebook pages") }
            let identity: [String: Double] = ["m11": 1, "m12": 0, "m13": 0, "m21": 0, "m22": 1, "m23": 0, "m31": 0, "m32": 0, "m33": 1]
            for (key, value) in matrix {
                guard let expected = identity[key], let number = value as? NSNumber,
                      number.doubleValue.isFinite, abs(number.doubleValue - expected) < 1e-9 else {
                    throw ReMarkableLibraryError.unsupported("Transformed notebook pages")
                }
            }
        }
        var pageRecords: [(String, Int?, String?)] = []
        if let cPages = content["cPages"] as? [String: Any], let records = cPages["pages"] as? [[String: Any]] {
            var pages = records.filter { !boolValue($0["deleted"]) }
            let indices = pages.compactMap { ($0["idx"] as? [String: Any])?["value"] as? String }
            if !indices.isEmpty {
                guard indices.count == pages.count, Set(indices).count == indices.count else { throw ReMarkableLibraryError.malformed }
                pages.sort { (($0["idx"] as? [String: Any])?["value"] as? String ?? "") < (($1["idx"] as? [String: Any])?["value"] as? String ?? "") }
            }
            for page in pages {
                guard let pageID = page["id"] as? String else { throw ReMarkableLibraryError.malformed }
                let redir = (page["redir"] as? [String: Any])?["value"] as? Int
                let template = (page["template"] as? [String: Any])?["value"] as? String
                pageRecords.append((pageID, redir, template))
            }
        } else if let pages = content["pages"] as? [String] {
            let mapping = content["redirectionPageMap"] as? [Int]
            pageRecords = pages.enumerated().map { index, id in
                (id, mapping.flatMap { $0.indices.contains(index) ? $0[index] : nil }, nil)
            }
        }
        guard !pageRecords.isEmpty else { throw ReMarkableLibraryError.unavailable }
        guard pageRecords.count <= maximumPages, Set(pageRecords.map(\.0)).count == pageRecords.count else {
            throw ReMarkableLibraryError.limit
        }
        let originalPDF = kind == "pdf" ? base.appendingPathExtension("pdf") : nil
        var inputs = [url, contentURL]
        if let originalPDF { try requireSafe(originalPDF, inside: root); inputs.append(originalPDF) }
        let pages = try pageRecords.enumerated().map { index, page -> ReMarkableNotebook.Page in
            guard safeComponent(page.0) else { throw ReMarkableLibraryError.unsafePath }
            let ink = base.appendingPathComponent(page.0).appendingPathExtension("rm")
            let present = FileManager.default.fileExists(atPath: ink.path)
            if present { try requireSafe(ink, inside: root); inputs.append(ink) }
            else if originalPDF == nil { throw ReMarkableLibraryError.unavailable }
            let pdfIndex = page.1 ?? index
            return .init(id: page.0, inkURL: present ? ink : nil,
                         originalPDFPage: originalPDF == nil || pdfIndex < 0 ? nil : pdfIndex, template: page.2)
        }
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        let modified = date(metadata["lastModified"]) ?? fileDate(values.contentModificationDate)
        return .init(id: id, title: boundedText((metadata["visibleName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "reMarkable notebook"),
                     modifiedAt: modified, createdAt: date(metadata["createdTime"]), fingerprint: try fingerprint(inputs, root: root),
                     sourceURL: url, folderPath: folder(metadata, records: records), pages: pages, root: root,
                     inputs: inputs, originalPDF: originalPDF, exportedFile: nil)
    }

    private static func exported(_ url: URL, root: URL) throws -> ReMarkableNotebook {
        try requireSafe(url, inside: root)
        let relative = String(url.path.dropFirst(root.path.count + 1))
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return .init(id: "export-" + digest(Data(relative.utf8)), title: boundedText(url.deletingPathExtension().lastPathComponent),
                     modifiedAt: fileDate(values.contentModificationDate), createdAt: values.creationDate.map(fileDate),
                     fingerprint: try fingerprint([url], root: root), sourceURL: url,
                     folderPath: url.deletingLastPathComponent() == root ? "" : url.deletingLastPathComponent().lastPathComponent,
                     pages: [], root: root, inputs: [url], originalPDF: nil, exportedFile: url)
    }

    private static func discover(_ root: URL) throws -> [URL] {
        let fm = FileManager.default
        var entries = 0, files: [URL] = [], traversalError: Error?
        guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles], errorHandler: { _, error in
            traversalError = error; return false
        }) else { throw ReMarkableLibraryError.unavailable }
        while let url = iterator.nextObject() as? URL {
            try Task.checkCancellation()
            entries += 1; guard entries <= maximumDiscoveryEntries else { throw ReMarkableLibraryError.limit }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { iterator.skipDescendants(); continue }
            if values.isDirectory == true {
                if iterator.level > 6 || ["logs", "templates", ".thumbnails", "cache", "caches"].contains(url.lastPathComponent.lowercased()) { iterator.skipDescendants() }
            } else if values.isRegularFile == true, ["metadata", "pdf", "png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
                files.append(url)
            }
        }
        if let traversalError { throw traversalError }
        return files.sorted { $0.path < $1.path }
    }

    static func requireSafe(_ url: URL, inside root: URL, directory: Bool = false) throws {
        guard url.isFileURL, isInside(url, root: root), url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else { throw ReMarkableLibraryError.unsafePath }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true, directory ? values.isDirectory == true : values.isRegularFile == true else { throw ReMarkableLibraryError.unsafePath }
        if !directory, (values.fileSize ?? 0) > maximumFileBytes { throw ReMarkableLibraryError.limit }
    }
    private static func isInside(_ url: URL, root: URL) -> Bool {
        let normalized = url.standardizedFileURL
        // Foundation may retain an ancestor symlink when the final file does
        // not exist yet. Resolve the existing output parent explicitly.
        let path = normalized.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(normalized.lastPathComponent).resolvingSymlinksInPath().path
        let parent = root.standardizedFileURL.resolvingSymlinksInPath().path
        return path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/")
    }
    private static func safeComponent(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 128 && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }
    static func read(_ url: URL, root: URL, maximumBytes: Int) throws -> Data {
        try requireSafe(url, inside: root)
        return try LocalMetadataReader.read(url, maximumBytes: maximumBytes)
    }
    private static func dictionary(_ url: URL, root: URL) throws -> [String: Any] {
        let bytes = try read(url, root: root, maximumBytes: maximumMetadataBytes)
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw ReMarkableLibraryError.malformed }
        return object
    }
    static func fingerprint(_ inputs: [URL], root: URL) throws -> String {
        var hasher = SHA256()
        for url in inputs {
            try requireSafe(url, inside: root)
            hasher.update(data: Data(url.path.utf8))
            if ["metadata", "content"].contains(url.pathExtension) {
                let object = try dictionary(url, root: root)
                var semantic: [String: Any] = [:]
                if url.pathExtension == "metadata" {
                    for key in ["visibleName", "parent", "type", "deleted"] { semantic[key] = object[key] }
                } else {
                    for key in ["fileType", "pages", "redirectionPageMap", "transform", "orientation"] { semantic[key] = object[key] }
                    if let cPages = object["cPages"] as? [String: Any], let pages = cPages["pages"] as? [[String: Any]] {
                        semantic["cPages"] = pages.map { page -> [String: Any] in
                            var value: [String: Any] = [:]
                            value["id"] = page["id"]
                            for key in ["idx", "redir", "template", "deleted"] {
                                if let wrapped = page[key] as? [String: Any] { value[key] = wrapped["value"] }
                                else { value[key] = page[key] }
                            }
                            return value
                        }
                    }
                }
                hasher.update(data: try JSONSerialization.data(withJSONObject: semantic, options: [.sortedKeys]))
                continue
            }
            var value = stat()
            guard url.path.withCString({ Darwin.lstat($0, &value) }) == 0,
                  value.st_mode & S_IFMT == S_IFREG else { throw ReMarkableLibraryError.changed }
            let key = "\(url.path)|\(value.st_dev)|\(value.st_ino)|\(value.st_size)|\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec)|\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec)"
            hasher.update(data: Data(key.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func date(_ value: Any?) -> Date? {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return number.flatMap {
            let seconds = $0 > 100_000_000_000 ? $0 / 1000 : $0
            return seconds.isFinite && (-2_208_988_800...4_102_444_800).contains(seconds) ? Date(timeIntervalSince1970: seconds) : nil
        }
    }
    private static func fileDate(_ value: Date?) -> Date {
        guard let value, value.timeIntervalSince1970.isFinite,
              (-2_208_988_800...4_102_444_800).contains(value.timeIntervalSince1970) else { return Date(timeIntervalSince1970: 0) }
        return value
    }
    private static func boundedText(_ value: String, limit: Int = 2000) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.prefix(limit)))
    }
    private static func boolValue(_ value: Any?) -> Bool {
        if let object = value as? [String: Any] { return object["value"] as? Bool ?? false }
        return value as? Bool ?? false
    }
    private static func isRemoved(_ record: [String: Any], all: [String: [String: Any]]) -> Bool {
        var item = record, seen = Set<String>()
        for _ in 0..<100 {
            if boolValue(item["deleted"]) { return true }
            guard let parent = item["parent"] as? String, !parent.isEmpty else { return false }
            if parent == "trash" { return true }
            guard seen.insert(parent).inserted, let next = all[parent] else { return false }
            item = next
        }
        return true
    }
    private static func folder(_ metadata: [String: Any], records: [String: [String: Any]]) -> String {
        var parent = metadata["parent"] as? String ?? "", names: [String] = [], seen = Set<String>()
        while !parent.isEmpty, names.count < 30, seen.insert(parent).inserted, let record = records[parent] {
            if let name = record["visibleName"] as? String { names.append(boundedText(name, limit: 512)) }
            parent = record["parent"] as? String ?? ""
        }
        return boundedText(names.reversed().joined(separator: " / "), limit: 4000)
    }

    private static func draw(_ notebook: ReMarkableNotebook, to destination: URL) throws {
        let sink = try PDFSink(destination)
        var callbacks = CGDataConsumerCallbacks(putBytes: { info, buffer, count in
            guard let info else { return 0 }
            return Unmanaged<PDFSink>.fromOpaque(info).takeUnretainedValue().put(buffer, count: count)
        }, releaseConsumer: { info in
            if let info { Unmanaged<PDFSink>.fromOpaque(info).release() }
        })
        let opaque = Unmanaged.passRetained(sink).toOpaque()
        guard let consumer = CGDataConsumer(info: opaque, cbks: &callbacks) else {
            Unmanaged<PDFSink>.fromOpaque(opaque).release()
            throw ReMarkableLibraryError.unavailable
        }
        guard
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw ReMarkableLibraryError.unavailable }
        var closed = false
        defer { if !closed { context.closePDF() } }
        try drawPages(notebook, context: context, sink: sink)
        context.closePDF(); closed = true
        try sink.check()
    }

    private static func drawPages(_ notebook: ReMarkableNotebook, context: CGContext, sink: PDFSink) throws {
        if let imageURL = notebook.exportedFile {
            let bytes = try read(imageURL, root: notebook.root, maximumBytes: maximumFileBytes)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 16_384, height <= 16_384,
                  width <= 24_000_000 / height,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                throw ReMarkableLibraryError.limit
            }
            let size = CGSize(width: width, height: height)
            beginPage(context, size: size)
            context.draw(image, in: CGRect(origin: .zero, size: size))
            context.endPDFPage()
            return
        }
        var original: CGPDFDocument?
        if let pdfURL = notebook.originalPDF {
            let bytes = try read(pdfURL, root: notebook.root, maximumBytes: maximumFileBytes)
            guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
                  !pdf.isEncrypted, pdf.numberOfPages > 0, pdf.numberOfPages <= maximumPages else {
                throw ReMarkableLibraryError.malformed
            }
            original = pdf
        }
        var totalPoints = 0
        for page in notebook.pages {
            try Task.checkCancellation()
            let ink = try page.inkURL.map { try ReMarkableInk.parse(read($0, root: notebook.root, maximumBytes: 16 * 1024 * 1024)) }
            totalPoints += ink?.strokes.reduce(0, { $0 + $1.points.count }) ?? 0
            guard totalPoints <= 1_000_000 else { throw ReMarkableLibraryError.limit }
            let sourcePage: CGPDFPage?
            if let index = page.originalPDFPage {
                guard let pdf = original, index >= 0, index < pdf.numberOfPages else { throw ReMarkableLibraryError.unavailable }
                sourcePage = pdf.page(at: index + 1)
            } else { sourcePage = nil }
            let size = CGSize(width: (ink?.width ?? 1404) / 2, height: max(1, (ink?.height ?? 1872) / 2))
            beginPage(context, size: size)
            if let sourcePage, ink?.showsOriginalPDF != false {
                context.saveGState()
                context.concatenate(sourcePage.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
                context.drawPDFPage(sourcePage)
                context.restoreGState()
            }
            if let ink {
                context.saveGState()
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 0.5, y: -0.5)
                for stroke in ink.strokes {
                    try Task.checkCancellation()
                    try sink.check()
                    let color = stroke.color
                    context.setStrokeColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: color.3))
                    context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: color.3))
                    context.setLineCap(.round); context.setLineJoin(.round)
                    let points = stroke.points
                    guard let first = points.first else { continue }
                    if points.count == 1 {
                        let width = max(0.2, first.width)
                        context.fillEllipse(in: CGRect(x: first.x + ink.originX - width / 2, y: first.y - width / 2, width: width, height: width))
                    } else {
                        for index in 1..<points.count {
                            if index % 256 == 0 { try Task.checkCancellation(); try sink.check() }
                            let previous = points[index - 1], point = points[index]
                            context.setLineWidth(max(0.2, (previous.width + point.width) / 2))
                            context.move(to: CGPoint(x: previous.x + ink.originX, y: previous.y))
                            context.addLine(to: CGPoint(x: point.x + ink.originX, y: point.y))
                            context.strokePath()
                        }
                    }
                }
                context.restoreGState()
            }
            context.endPDFPage()
            try sink.check()
        }
    }

    private static func beginPage(_ context: CGContext, size: CGSize) {
        var box = CGRect(origin: .zero, size: size)
        let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox: data] as CFDictionary)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
    }

    /// The PDF consumer stops accepting bytes at the output budget, rather
    /// than discovering an oversized result after allocating/writing it all.
    private final class PDFSink {
        private let descriptor: Int32
        private var count = 0
        private var failure: Error?
        init(_ url: URL) throws {
            descriptor = url.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600) }
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        deinit { Darwin.close(descriptor) }
        func put(_ buffer: UnsafeRawPointer, count requested: Int) -> Int {
            guard failure == nil else { return 0 }
            guard requested <= maximumFileBytes - count else { failure = ReMarkableLibraryError.limit; return 0 }
            var written = 0
            while written < requested {
                let value = Darwin.write(descriptor, buffer.advanced(by: written), requested - written)
                if value < 0 {
                    if errno == EINTR { continue }
                    failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO); return written
                }
                if value == 0 { failure = ReMarkableLibraryError.unavailable; return written }
                written += value
            }
            count += written; return written
        }
        func check() throws { if let failure { throw failure } }
    }
}
