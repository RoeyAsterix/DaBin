import Foundation
import CoreGraphics
import CryptoKit

/// Synthetic local notebooks exercise the real scanner, v5/v6 decoder and PDF
/// writer. Nothing reads or changes the user's reMarkable or DaBin archive.
@main struct ReMarkableLibraryTests {
    static var checks = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "ReMarkableLibraryTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func u32(_ value: UInt32) -> Data { var v = value.littleEndian; return Data(bytes: &v, count: 4) }
    static func u16(_ value: UInt16) -> Data { var v = value.littleEndian; return Data(bytes: &v, count: 2) }
    static func f32(_ value: Float) -> Data { u32(value.bitPattern) }
    static func f64(_ value: Double) -> Data { var v = value.bitPattern.littleEndian; return Data(bytes: &v, count: 8) }
    static func varint(_ value: UInt64) -> Data {
        var v = value, result = Data()
        repeat { let byte = UInt8(v & 127); v >>= 7; result.append(v == 0 ? byte : byte | 128) } while v > 0
        return result
    }
    static func id(_ index: Int, _ author: UInt8, _ sequence: UInt64) -> Data {
        varint(UInt64(index) << 4 | 15) + Data([author]) + varint(sequence)
    }
    static func int(_ index: Int, _ value: UInt32) -> Data { varint(UInt64(index) << 4 | 4) + u32(value) }
    static func sub(_ index: Int, _ bytes: Data) -> Data { varint(UInt64(index) << 4 | 12) + u32(UInt32(bytes.count)) + bytes }
    static func block(_ type: UInt8, _ bytes: Data, version: UInt8 = 2) -> Data { u32(UInt32(bytes.count)) + Data([0, 1, version, type]) + bytes }
    static func header(_ version: Int) -> Data { Data("reMarkable .lines file, version=\(version)          ".utf8) }
    static func line(_ sequence: UInt64, x: Float, color: UInt32 = 0, left: UInt64 = 0, right: UInt64 = 0, parent: UInt64 = 1) -> Data {
        var points = Data()
        for i in 0..<3 { points += f32(x + Float(i * 40)) + f32(80 + Float(i * 20)) + u16(4) + u16(12) + Data([0, 255]) }
        let value = Data([3]) + int(1, 17) + int(2, color) + Data([0x38]) + f64(1) + Data([0x44]) + f32(0) + sub(5, points) + id(6, 1, sequence)
        let prefix = id(1, parent == 1 ? 0 : 1, parent) + id(2, 1, sequence) + id(3, left == 0 ? 0 : 1, left) + id(4, right == 0 ? 0 : 1, right) + int(5, 0)
        return block(5, prefix + sub(6, value))
    }
    static func tombstone(_ sequence: UInt64) -> Data {
        block(8, id(1, 0, 1) + id(2, 1, sequence) + id(3, 0, 0) + id(4, 0, 0) + int(5, 1))
    }
    static func json(_ object: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
    }
    static func hash(_ url: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: url)).description }
    static func makePDF(_ url: URL, pages: Int) throws {
        var rect = CGRect(x: 0, y: 0, width: 400, height: 600)
        guard let consumer = CGDataConsumer(url: url as CFURL), let context = CGContext(consumer: consumer, mediaBox: &rect, nil) else { throw ReMarkableLibraryError.unavailable }
        for index in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: index == 0 ? 0.2 : 0.8, alpha: 1)); context.fill(rect)
            context.endPDFPage()
        }
        context.closePDF()
    }
    static func pdf(_ url: URL) throws -> CGPDFDocument {
        guard let result = CGPDFDocument(url as CFURL) else { throw ReMarkableLibraryError.malformed }; return result
    }
    static func darkPixels(_ page: CGPDFPage) throws -> Int {
        let width = 702, height = 936
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        return try bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ReMarkableLibraryError.unavailable }
            context.drawPDFPage(page)
            let pixels = buffer.bindMemory(to: UInt8.self)
            var count = 0
            // Stroke x=[201,241] after conversion from center-origin tablet
            // coordinates. A blank PDF or missing/misplaced ink fails this.
            for y in 0..<height {
                for x in 180..<265 { if pixels[(y * width + x) * 4] < 80 { count += 1 } }
            }
            return count
        }
    }
    static func main() throws {
        let fixtures = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/ReMarkable")
        let publicPages: [(String, Int, Int)] = [("Lines_v2.rm", 10, 469), ("Lines_v2_updated.rm", 10, 469), ("More_color_highlight_shader_v3.15.4.2.rm", 23, 753)]
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent("manifest.json"))) as! [String: Any]
        let hashes = manifest["files"] as! [String: String]
        for (name, strokes, points) in publicPages {
            let url = fixtures.appendingPathComponent(name), bytes = try Data(contentsOf: url)
            try expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == hashes[name], "\(name) remains the pinned upstream binary")
            let actual = try ReMarkableInk.parse(bytes)
            try expect(actual.strokes.count == strokes && actual.strokes.reduce(0, { $0 + $1.points.count }) == points, "\(name) renders the independently verified visible strokes and points")
        }
        for name in ["Normal_A_stroke_2_layers_v3.3.2.rm", "Color_and_tool_v3.14.4.rm"] {
            do {
                _ = try ReMarkableInk.parse(Data(contentsOf: fixtures.appendingPathComponent(name)))
                throw NSError(domain: "ReMarkableLibraryTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "An unsupported visual feature became a partial success"])
            } catch ReMarkableLibraryError.unsupported { checks += 1 }
        }
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-ReMarkable-Library-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let root = workspace.appendingPathComponent("Library"), output = workspace.appendingPathComponent("Rendered")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let v6 = header(6) + line(12, x: -300)
        let page = try ReMarkableInk.parse(v6)
        try expect(page.strokes.count == 1 && page.strokes[0].points.count == 3, "v6 handwriting decodes into actual vector points")
        try expect(page.originX == 702 && page.strokes[0].points[0].x == -300, "v6 center-origin coordinates are retained")
        try expect(page.strokes[0].points[0].width == 3, "v6 compact width is decoded in quarter-pixel units")
        try expect(try ReMarkableInk.parse(v6 + tombstone(12)).strokes.isEmpty, "deleted strokes do not return in previews")
        let reordered = try ReMarkableInk.parse(header(6) + line(22, x: 100, color: 7, left: 21) + line(21, x: -100, color: 6, right: 22))
        try expect(reordered.strokes[0].points[0].x == -100 && reordered.strokes[1].points[0].x == 100, "CRDT links order strokes independently of physical block order")
        let sliced = Data([0, 0, 0]) + v6
        try expect(try ReMarkableInk.parse(sliced.dropFirst(3)).strokes.count == 1, "Data slices with nonzero indices are safe")
        var legacy = header(5) + u32(1) + u32(1)
        legacy += u32(17) + u32(0) + u32(0) + f32(2) + f32(0) + u32(2)
        for x: Float in [10, 40] { legacy += f32(x) + f32(30) + f32(0) + f32(0) + f32(2) + f32(1) }
        try expect(try ReMarkableInk.parse(legacy).strokes.first?.points.count == 2, "legacy v5 points stay readable")

        let book = "11111111-1111-1111-1111-111111111111", folder = "22222222-2222-2222-2222-222222222222"
        let first = "33333333-3333-3333-3333-333333333333", second = "44444444-4444-4444-4444-444444444444"
        try json(["type": "CollectionType", "visibleName": "Client work"], to: root.appendingPathComponent(folder + ".metadata"))
        let metadata = root.appendingPathComponent(book + ".metadata"), content = root.appendingPathComponent(book + ".content")
        try json(["type": "DocumentType", "visibleName": "Meeting notes", "parent": folder, "lastModified": "1794495600000"], to: metadata)
        try json(["fileType": "notebook", "cPages": ["pages": [["id": second, "idx": ["value": "bb"]], ["id": first, "idx": ["value": "ba"]]]]], to: content)
        let inkFolder = root.appendingPathComponent(book)
        try FileManager.default.createDirectory(at: inkFolder, withIntermediateDirectories: true)
        let firstURL = inkFolder.appendingPathComponent(first + ".rm"), secondURL = inkFolder.appendingPathComponent(second + ".rm")
        try v6.write(to: firstURL); try (header(6) + line(15, x: 100)).write(to: secondURL)
        let originals = try [metadata, content, firstURL, secondURL].map(hash)
        let scan = try ReMarkableLibrary.scan(root: root)
        try expect(scan.notebooks.count == 1 && scan.warnings.isEmpty, "only document notebooks appear in the mirror")
        let notebook = scan.notebooks[0]
        try expect(notebook.id == book && notebook.title == "Meeting notes", "source identity and editable display title are distinct")
        try expect(notebook.folderPath == "Client work", "source collection names remain visible")
        try expect(notebook.pages.map(\.id) == [first, second], "cPages fractional idx values define page order")
        try expect(notebook.modifiedAt.timeIntervalSince1970 == 1794495600, "source millisecond dates are preserved")
        let rendered = try ReMarkableLibrary.render(notebook: notebook, to: output.appendingPathComponent("Meeting.pdf"))
        try expect(try pdf(rendered.url).numberOfPages == 2, "native ink notebook becomes a real two-page PDF")
        try expect(try pdf(rendered.url).page(at: 1)?.getBoxRect(.mediaBox).width == 702, "preview has stable native notebook geometry")
        try expect(try darkPixels(pdf(rendered.url).page(at: 1)!) > 30, "rendered PDF visibly contains the real handwriting in the correct horizontal position")
        try expect(try [metadata, content, firstURL, secondURL].map(hash) == originals, "scan and render never change the companion originals")
        try expect(try ReMarkableLibrary.scan(root: root).notebooks[0].fingerprint == notebook.fingerprint, "an unchanged library keeps the same update fingerprint")
        try json(["type": "DocumentType", "visibleName": "Meeting notes", "parent": folder, "lastModified": "1794495600000", "lastOpenedPage": 1], to: metadata)
        try expect(try ReMarkableLibrary.scan(root: root).notebooks[0].fingerprint == notebook.fingerprint, "opening another page does not trigger an expensive notebook re-render")
        try json(["type": "DocumentType", "visibleName": String(repeating: "A", count: 20_000), "parent": folder, "lastModified": "1e300"], to: metadata)
        let bounded = try ReMarkableLibrary.scan(root: root).notebooks[0]
        try expect(bounded.title.unicodeScalars.count == 2000, "untrusted notebook titles cannot expand the UI or status indefinitely")
        try expect(bounded.modifiedAt.timeIntervalSince1970 < 4_102_444_800, "implausible source dates fall back to bounded filesystem dates")
        try json(["type": "DocumentType", "visibleName": "Meeting notes", "parent": folder, "lastModified": "1794495600000"], to: metadata)

        // A PDF notebook may include a newly inserted blank page. Explicit
        // redir -1 must never accidentally show an unrelated original page.
        try makePDF(root.appendingPathComponent(book + ".pdf"), pages: 2)
        try json(["fileType": "pdf", "cPages": ["pages": [["id": second, "idx": ["value": "bb"], "redir": ["value": -1]], ["id": first, "idx": ["value": "ba"], "redir": ["value": 1]]]]], to: content)
        let annotated = try ReMarkableLibrary.scan(root: root).notebooks[0]
        try expect(annotated.pages[0].originalPDFPage == 1 && annotated.pages[1].originalPDFPage == nil, "PDF redirection preserves reordered originals and inserted blank pages")
        let annotatedPDF = try ReMarkableLibrary.render(notebook: annotated, to: output.appendingPathComponent("Annotated.pdf"))
        try expect(try pdf(annotatedPDF.url).numberOfPages == 2, "PDF-backed handwriting remains a complete notebook")

        let exports = workspace.appendingPathComponent("Exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let exportPDF = exports.appendingPathComponent("Handwritten notes.pdf")
        try makePDF(exportPDF, pages: 3)
        let imported = try ReMarkableLibrary.scan(root: exports)
        try expect(imported.notebooks.count == 1 && imported.notebooks[0].title == "Handwritten notes", "documented PDF exports work without companion internals")
        let exportRender = try ReMarkableLibrary.render(notebook: imported.notebooks[0], to: output.appendingPathComponent("Export.pdf"))
        try expect(try hash(exportPDF) == hash(exportRender.url), "PDF export bytes are preserved exactly")
        try expect(try pdf(exportRender.url).numberOfPages == 3, "all pages of an exported notebook are retained")

        try json(["type": "DocumentType", "visibleName": "Meeting notes", "parent": "trash"], to: metadata)
        let trashed = try ReMarkableLibrary.scan(root: root)
        try expect(trashed.notebooks.isEmpty, "source trash does not become new DaBin captions")
        print("PASS ReMarkableLibraryTests \(checks) checks")
    }
}
