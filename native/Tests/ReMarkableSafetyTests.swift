import Foundation
import CoreGraphics

/// Independent hostile-input checks. Every source is fictional and belongs to
/// this temporary fixture; no companion library or user notebook is opened.
@main
struct ReMarkableSafetyTests {
    private static var checks = 0

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() {
            throw NSError(domain: "ReMarkableSafetyTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func rejected(_ operation: () throws -> Void, _ message: String) throws {
        do { try operation() }
        catch { checks += 1; return }
        try expect(false, message)
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DaBin-ReMarkable-Safety-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try pathContainment(root)
        try notebookAdmission(root)
        try immutableRendering(root)
        print("PASS: \(checks) reMarkable path, bounds, mutable-source and read-only checks")
    }

    private static func folder(_ name: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private static func json(_ value: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: url)
    }

    private static func notebook(in source: URL, pages: [String], ink: Data = Data([1, 2, 3])) throws {
        try json(["type": "DocumentType", "visibleName": "Fictional research", "lastModified": "1794470400000"],
                 to: source.appendingPathComponent("book.metadata"))
        try json(["fileType": "notebook", "pages": pages], to: source.appendingPathComponent("book.content"))
        let pageFolder = try folder("book", in: source)
        for page in pages where !page.contains("/") {
            try ink.write(to: pageFolder.appendingPathComponent(page).appendingPathExtension("rm"))
        }
    }

    private static func pathContainment(_ root: URL) throws {
        let source = try folder("SafeLibrary", in: root)
        let outside = try folder("SafeLibrary-sibling", in: root)
        let external = outside.appendingPathComponent("external.pdf")
        try Data("Never read through a library link".utf8).write(to: external)
        let linked = source.appendingPathComponent("linked.pdf")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: external)
        try rejected({ try ReMarkableLibrary.requireSafe(external, inside: source) },
                     "Sibling path with matching prefix must stay outside the selected library")
        try rejected({ _ = try ReMarkableLibrary.read(linked, root: source, maximumBytes: 4096) },
                     "A source leaf symlink must never expose an outside file")
        let linkedFolder = source.appendingPathComponent("linked-folder", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: outside)
        try rejected({ _ = try ReMarkableLibrary.read(linkedFolder.appendingPathComponent("external.pdf"),
                                                     root: source, maximumBytes: 4096) },
                     "An ancestor symlink must never expose an outside file")
        try rejected({ _ = try ReMarkableLibrary.scan(root: source) },
                     "Discovery must ignore symlink exports and linked subfolders")
        try expect(try Data(contentsOf: external) == Data("Never read through a library link".utf8),
                   "Rejected link inputs remain unchanged")
    }

    private static func notebookAdmission(_ root: URL) throws {
        let traversal = try folder("Traversal", in: root)
        try notebook(in: traversal, pages: ["../outside"])
        let traversalScan = try ReMarkableLibrary.scan(root: traversal)
        try expect(traversalScan.notebooks.isEmpty && !traversalScan.warnings.isEmpty,
                   "Page IDs containing traversal are skipped with a visible diagnostic")

        let excessive = try folder("ExcessivePages", in: root)
        try notebook(in: excessive, pages: [])
        try json(["fileType": "notebook", "pages": (0...ReMarkableLibrary.maximumPages).map { "page-\($0)" }],
                 to: excessive.appendingPathComponent("book.content"))
        let excessiveScan = try ReMarkableLibrary.scan(root: excessive)
        try expect(excessiveScan.notebooks.isEmpty && !excessiveScan.warnings.isEmpty,
                   "Oversized page lists are rejected before reading/rendering pages")

        let oversized = try folder("OversizedMetadata", in: root)
        try Data(repeating: 32, count: ReMarkableLibrary.maximumMetadataBytes + 1)
            .write(to: oversized.appendingPathComponent("book.metadata"))
        let oversizedScan = try ReMarkableLibrary.scan(root: oversized)
        try expect(oversizedScan.notebooks.isEmpty && !oversizedScan.warnings.isEmpty,
                   "Metadata limits are applied before JSON decoding")

        let duplicate = try folder("DuplicatePages", in: root)
        try notebook(in: duplicate, pages: ["same", "same"])
        let duplicateScan = try ReMarkableLibrary.scan(root: duplicate)
        try expect(duplicateScan.notebooks.isEmpty && !duplicateScan.warnings.isEmpty,
                   "Duplicate page identities cannot create repeated pages")

        let deleted = try folder("DeletedNotebook", in: root)
        try notebook(in: deleted, pages: ["page-1"])
        try json(["type": "DocumentType", "visibleName": "Removed", "parent": "trash"],
                 to: deleted.appendingPathComponent("book.metadata"))
        try expect(try ReMarkableLibrary.scan(root: deleted).notebooks.isEmpty,
                   "A notebook under reMarkable trash is excluded")
    }

    private static func immutableRendering(_ root: URL) throws {
        let exports = try folder("Exports", in: root)
        let input = exports.appendingPathComponent("Fictional-review.pdf")
        try makePDF(to: input)
        let original = try Data(contentsOf: input)
        let scan = try ReMarkableLibrary.scan(root: exports)
        try expect(scan.notebooks.count == 1, "A supported PDF export is admitted")
        let note = scan.notebooks[0]
        let output = root.appendingPathComponent("Rendered.pdf")
        _ = try ReMarkableLibrary.render(notebook: note, to: output)
        try expect(try Data(contentsOf: output) == original && Data(contentsOf: input) == original,
                   "Export rendering preserves every PDF byte and leaves the source unchanged")
        try rejected({ _ = try ReMarkableLibrary.render(notebook: note,
                                                        to: exports.appendingPathComponent("Forbidden.pdf")) },
                     "Rendering never creates output in the companion/export source")
        let alias = root.appendingPathComponent("Export-source-alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: exports)
        try rejected({ _ = try ReMarkableLibrary.render(notebook: note,
                                                        to: alias.appendingPathComponent("Forbidden-via-alias.pdf")) },
                     "An output-directory alias cannot bypass the read-only source boundary")
        try expect(!FileManager.default.fileExists(atPath: exports.appendingPathComponent("Forbidden-via-alias.pdf").path),
                   "Rejected aliased output creates no file in the source")
        try rejected({ _ = try ReMarkableLibrary.render(notebook: note, to: output) },
                     "Rendering never overwrites an existing destination")
        try expect(try Data(contentsOf: output) == original, "Rejected destination overwrite preserves its bytes")

        try Data("Source changed after the snapshot".utf8).write(to: input, options: .atomic)
        let changedOutput = root.appendingPathComponent("Changed.pdf")
        try rejected({ _ = try ReMarkableLibrary.render(notebook: note, to: changedOutput) },
                     "A source changed after discovery cannot commit a stale snapshot")
        try expect(!FileManager.default.fileExists(atPath: changedOutput.path),
                   "A changed source leaves no partial rendered output")

        let malformed = try folder("MalformedInk", in: root)
        try notebook(in: malformed, pages: ["page-1"])
        let badNote = try ReMarkableLibrary.scan(root: malformed).notebooks[0]
        let badOutput = root.appendingPathComponent("BadInk.pdf")
        try rejected({ _ = try ReMarkableLibrary.render(notebook: badNote, to: badOutput) },
                     "Truncated or unknown ink does not become a misleading empty notebook")
        try expect(!FileManager.default.fileExists(atPath: badOutput.path),
                   "A failed ink decode removes the partial PDF")
        try expect(try Data(contentsOf: malformed.appendingPathComponent("book/page-1.rm")) == Data([1, 2, 3]),
                   "Malformed notebook inputs remain byte-for-byte unchanged")
    }

    private static func makePDF(to url: URL) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw ReMarkableLibraryError.unavailable
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.4, green: 0.2, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 60, height: 40))
        context.endPDFPage()
        context.closePDF()
    }
}
