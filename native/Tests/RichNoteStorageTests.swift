import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import PDFKit

/// Generated documents, temporary local archives and a named pasteboard only.
@main @MainActor struct RichNoteStorageTests {
    private static var checks = 0
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw NSError(domain: "RichNoteStorageTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func rejects(_ body: () throws -> Void, _ message: String) throws {
        var rejected = false
        do { try body() } catch { rejected = true }
        try expect(rejected, message)
    }
    private static func imageData() throws -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        guard let pixels = bitmap.bitmapData else { throw CocoaError(.fileWriteUnknown) }
        for y in 0..<8 { for x in 0..<8 {
            let offset = y * bitmap.bytesPerRow + x * 4
            pixels[offset] = 46; pixels[offset + 1] = 111
            pixels[offset + 2] = 238; pixels[offset + 3] = 255
        } }
        return bitmap.representation(using: .png, properties: [:])!
    }
    private static func attachments(_ text: NSAttributedString) -> [Data] {
        var result: [Data] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let bytes = (value as? NSTextAttachment)?.fileWrapper?.regularFileContents { result.append(bytes) }
        }
        return result
    }
    private static func rejectsUnsafe(_ body: () throws -> Void, _ message: String) throws {
        do { try body() }
        catch RichNoteError.unsafeRichContent { try expect(true, message); return }
        catch { throw error }
        try expect(false, message)
    }
    private static func rejectsTooLarge(_ body: () throws -> Void, _ message: String) throws {
        do { try body() }
        catch RichNoteError.tooLarge { try expect(true, message); return }
        catch { throw error }
        try expect(false, message)
    }

    private static func checkEncodedAttachmentBudget(root: URL) throws {
        let bytes = Data(repeating: 81, count: 9 * 1024 * 1024)
        let file = FileWrapper(regularFileWithContents: bytes); file.preferredFilename = "Regular.bin"
        let attachment = NSAttributedString(attachment: NSTextAttachment(fileWrapper: file))
        let repeated = NSMutableAttributedString(attributedString: attachment)
        repeated.append(attachment)
        try rejectsTooLarge({ _ = try RichNoteDocument.validateAttachments(in: repeated) },
                            "Repeated regular attachments consume their bytes before native RTFD serialization")
        try rejectsTooLarge({ _ = try RichNoteDocument.encode(repeated) },
                            "Encoding refuses aggregate attachment bytes before materializing an oversized RTFD")
        let rtf = "{\\rtf1\\ansi " + String(repeating: "\\NeXTGraphic Regular.bin \\width8\\height8 ", count: 2) + "}"
        let package = FileWrapper(directoryWithFileWrappers: [
            "TXT.rtf": FileWrapper(regularFileWithContents: Data(rtf.utf8)), "Regular.bin": file])
        try rejectsTooLarge({ _ = try RichNoteDocument.read(package.serializedRepresentation!) },
                            "Repeated RTFD file references consume bytes before native attributed parsing")

        let unreadable = root.appendingPathComponent("Unreadable regular.bin")
        try Data("Complete regular file".utf8).write(to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        try rejectsTooLarge({ _ = try RichNoteDocument.attachment(url: unreadable, maximumRegularFileBytes: 1) },
                            "Remaining byte allowance rejects a regular file before trying to read denied contents")
    }
    /// A small PNG fixture whose metadata alone advertises larger dimensions.
    /// No large bitmap is created or decoded by the test.
    private static func pngHeader(width: UInt32, height: UInt32, depth: UInt8 = 8) throws -> Data {
        var bytes = [UInt8](try imageData())
        func write(_ value: UInt32, at index: Int) {
            for offset in 0..<4 { bytes[index + offset] = UInt8(truncatingIfNeeded: value >> UInt32((3 - offset) * 8)) }
        }
        write(width, at: 16); write(height, at: 20); bytes[24] = depth
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes[12..<29] {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb8_8320 : 0) }
        }
        write(crc ^ 0xffff_ffff, at: 29)
        return Data(bytes)
    }
    private static func package(images: [Data], rtf: String = "{\\rtf1\\ansi Safe text}") throws -> Data {
        var children = ["TXT.rtf": FileWrapper(regularFileWithContents: Data(rtf.utf8))]
        for (index, image) in images.enumerated() { children["image\(index).png"] = FileWrapper(regularFileWithContents: image) }
        guard let data = FileWrapper(directoryWithFileWrappers: children).serializedRepresentation else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
    private static func checkImportBudgets() throws {
        let largeHeader = try pngHeader(width: 2401, height: 8)
        let source = CGImageSourceCreateWithData(largeHeader as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
        try expect((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 2401,
                   "The tiny CRC-valid PNG fixture exposes oversized metadata without allocating a large bitmap")
        try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: [largeHeader])) },
                          "RTFD rejects oversized embedded-image metadata before native rich parsing")
        let squareHeader = try pngHeader(width: 2400, height: 2400)
        try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: Array(repeating: squareHeader, count: 3))) },
                          "RTFD rejects aggregate decoded image pixels even below its encoded-byte budget")
        let deepHeader = try pngHeader(width: 2400, height: 2400, depth: 16)
        try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: [deepHeader, deepHeader])) },
                          "Sixteen-bit image pixels consume twice the eight-bit decoded budget")
        let repeated = "{\\rtf1\\ansi " + String(repeating: "\\NeXTGraphic image0.png \\width8\\height8 ", count: 3) + "}"
        try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: [squareHeader], rtf: repeated)) },
                          "Repeated RTFD references are charged before native parsing, not only once per image file")
        try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: Array(repeating: imageData(), count: 33))) },
                          "RTFD rejects excessive image count before native rich parsing")
        let bitmap = NSBitmapImageRep(data: try imageData())!.cgImage!
        let animated = NSMutableData()
        let destination = CGImageDestinationCreateWithData(animated, UTType.gif.identifier as CFString, 2, nil)!
        CGImageDestinationAddImage(destination, bitmap, nil); CGImageDestinationAddImage(destination, bitmap, nil)
        try expect(CGImageDestinationFinalize(destination), "A two-frame eight-pixel GIF fixture is generated")
        try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: [animated as Data])) },
                          "Embedded animated images cannot hide extra decoded frames behind an encoded-byte bound")
        for rtf in ["{\\rtf1{\\pict\\pngblip 00}}", "{\\rtf1{\\object\\objdata 00}}", "{\\rtf1\\bin4 xxxx}"] {
            try rejectsUnsafe({ _ = try RichNoteDocument.readRTF(Data(rtf.utf8)) },
                              "Plain rich paste refuses picture/object/binary control words before AppKit parses them")
            try rejectsUnsafe({ _ = try RichNoteDocument.readTextRTF(Data(rtf.utf8), maximumEncodedBytes: 256) },
                              "Clipboard/index text extraction cannot bypass the rich-paste embedded-control admission")
            try rejectsUnsafe({ _ = try RichNoteDocument.read(package(images: [], rtf: rtf)) },
                              "RTFD cannot hide inline picture/object/binary controls in its main RTF file")
        }
        let mislabeled = FileWrapper(directoryWithFileWrappers: [
            "TXT.rtf": FileWrapper(regularFileWithContents: Data("{\\rtf1 Safe}".utf8)),
            "Broken.png": FileWrapper(regularFileWithContents: Data("Not image data".utf8))])
        try rejectsUnsafe({ _ = try RichNoteDocument.read(mislabeled.serializedRepresentation!) },
                          "Image type validation uses wrapper child keys even without preferredFilename")
        let formatted = NSAttributedString(string: "Safe bold words", attributes: [.font: NSFont.boldSystemFont(ofSize: 15)])
        let rtf = try formatted.data(from: NSRange(location: 0, length: formatted.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let read = try RichNoteDocument.readRTF(rtf)
        try expect(read.string == formatted.string && (read.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            .map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
            "Safe plain RTF retains its text and font formatting")
        try expect(try RichNoteDocument.readRTF(Data("{\\rtf1\\ansi literal \\\\pict}".utf8)).string.contains("\\pict"),
                   "A literal escaped picture-control spelling stays ordinary note text")
        let plainRTF = Data("{\\rtf1\\ansi Exact limit}".utf8)
        try expect(try RichNoteDocument.readTextRTF(plainRTF, maximumEncodedBytes: plainRTF.count) == "Exact limit",
                   "Text-only RTF admission accepts an ordinary document at its caller's exact encoded limit")
        try rejectsTooLarge({ _ = try RichNoteDocument.readTextRTF(plainRTF, maximumEncodedBytes: plainRTF.count - 1) },
                            "Text-only RTF admission rejects one encoded byte over the caller's limit")
        try expect(try RichNoteDocument.readTextRTF(Data("{\\rtf1\\ansi literal \\\\pict}".utf8), maximumEncodedBytes: 256)
            .contains("\\pict"), "Text extraction preserves literal escaped control-word spelling")
        let wrapper = FileWrapper(regularFileWithContents: largeHeader); wrapper.preferredFilename = "Oversized.png"
        let oversized = NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper))
        try rejectsUnsafe({ _ = try RichNoteDocument.encode(oversized) },
                          "Attributed insertions/encoding cannot bypass the image metadata limit")
        let session = RichNoteEditorSession(), editor = RichNoteTextView()
        session.load(WorkspaceScratchpad(text: "Kept words", projectName: "Bounded input", updatedAt: Date()), into: editor)
        editor.session = session; editor.delegate = session
        try expect(!session.insert(oversized) && editor.string == "Kept words",
                   "Rejected attributed input leaves existing words intact")
        let board = NSPasteboard(name: .init("DaBin.RichInputQA.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents(); board.setString("<b>Unsafe native fallback</b>", forType: .html)
        try expect(!editor.readablePasteboardTypes.contains(.html) && !editor.readSelection(from: board, type: .html)
                   && editor.string == "Kept words", "HTML/native rich fallback cannot bypass bounded attachment import")
        session.detach(from: editor)
    }
    private static func providerData(_ provider: NSItemProvider, type: UTType) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let error { continuation.resume(throwing: error) }
                else if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: CocoaError(.fileReadCorruptFile)) }
            }
        }
    }

    private static func checkNoteTransfer(_ note: WorkspaceScratchpad, on board: NSPasteboard) async throws {
        let writer = try ProjectWorkspaceExport.notePasteboardWriter(text: note.text, richTextRTFD: note.richTextRTFD)
        board.clearContents()
        try expect(board.writeObjects([writer]), "The shared note writer serializes onto a private native pasteboard")
        try expect(board.string(forType: .string) == note.text && board.data(forType: .rtfd) == note.richTextRTFD,
            "The drag writer keeps exact readable and rich representations, including embedded file bytes")
        let provider = try ProjectWorkspaceExport.noteItemProvider(note)
        let plain = try await providerData(provider, type: .utf8PlainText)
        try expect(String(data: plain, encoding: .utf8) == note.text,
            "The keyboard Copy provider retains its exact Unicode plain-text fallback")
        try expect(!provider.registeredTypeIdentifiers.contains(ExplorerTransfer.captureType),
            "A live note provider never fabricates a local capture/move identity")
        if let rich = note.richTextRTFD {
            let supplied = try await providerData(provider, type: .flatRTFD)
            try expect(supplied == rich, "The keyboard Copy provider retains the exact flat RTFD bytes")
            let decoded = try RichNoteDocument.read(supplied)
            try expect(decoded.string == note.text
                && attachments(decoded) == attachments(try RichNoteDocument.read(rich)),
                "A rich-copy receiver reopens every word and embedded image/file in the note")
        } else {
            try expect(!provider.registeredTypeIdentifiers.contains(UTType.flatRTFD.identifier),
                "A legacy plain note does not advertise nonexistent rich content")
        }
    }

    private static func checkExternalReplacementUndo() throws {
        let session = RichNoteEditorSession(), editor = RichNoteTextView()
        editor.isRichText = true; editor.allowsUndo = true
        editor.session = session; editor.delegate = session
        defer { editor.delegate = nil; editor.session = nil; session.detach(from: editor) }
        let project = "Same-project external replacement"
        let original = "Original note with an edit at its end"
        session.load(WorkspaceScratchpad(text: original, projectName: project, updatedAt: Date()), into: editor)
        var changes = 0, echoedData: Data?
        session.onChange = { _, data in changes += 1; echoedData = data }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        try expect(session.insert(NSAttributedString(string: " appended")) && editor.undoManager?.canUndo == true,
            "The real editor registers a native undo range for an appended note edit")
        guard let echoedData else { throw NSError(domain: "RichNoteEditorTests", code: -6,
            userInfo: [NSLocalizedDescriptionKey: "Native insertion must publish a complete autosave document"]) }
        let edited = editor.string
        session.load(WorkspaceScratchpad(text: edited, projectName: project, updatedAt: Date(),
                                        richTextRTFD: echoedData), into: editor)
        try expect(editor.undoManager?.canUndo == true && editor.string == edited,
            "An exact autosave echo preserves the editor's existing Undo history")
        session.undo()
        try expect(editor.string == original && editor.undoManager?.canRedo == true,
            "Undo after an autosave echo still reverses exactly the user's edit")
        session.redo()
        try expect(editor.string == edited, "Redo restores the same user edit before external replacement")
        let changesBeforeReplacement = changes
        session.load(WorkspaceScratchpad(text: "", projectName: project, updatedAt: Date()), into: editor)
        try expect(editor.string.isEmpty && editor.undoManager?.canUndo == false && editor.undoManager?.canRedo == false,
            "Deleting/replacing the same project's document clears stale native edit ranges")
        session.undo(); session.redo()
        try expect(editor.string.isEmpty && changes == changesBeforeReplacement,
            "Old Undo/Redo cannot restore deleted text, change autosave or address a range beyond the empty note")
        try expect(session.insert(NSAttributedString(string: "Fresh note")),
            "A same-project replacement remains editable with its own new Undo history")
        session.undo()
        try expect(editor.string.isEmpty && editor.undoManager?.canRedo == true,
            "A fresh edit undoes to the replacement document, never the previous note")
        session.redo()
        try expect(editor.string == "Fresh note", "The replacement document's own Redo remains functional")
    }

    private static func checkSeparateProjectAutosave(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(root: root)
        let automatic = WorkspaceSnapshot.projectKey("Studio A")
        let manual = WorkspaceSnapshot.projectKey("Studio B")
        workspace.stageScratchpad(text: "Pending edits in Studio A", richTextRTFD: nil, project: "Studio A")
        try workspace.setScratchpad(text: "Saved in Studio B", project: "Studio B")
        try expect(workspace.pendingScratchpads[automatic] == "Pending edits in Studio A"
                   && workspace.pendingScratchpadNotes[manual] == nil,
                   "A manual note save commits only its own project immediately")
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while workspace.hasUnsavedChanges, .now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let reopened = WorkspaceStore(root: root)
        try expect(!workspace.hasUnsavedChanges
                   && reopened.scratchpad(project: "Studio A") == "Pending edits in Studio A"
                   && reopened.scratchpad(project: "Studio B") == "Saved in Studio B",
                   "Saving another project leaves the queued autosave in place and both notes survive reopening")
    }

    static func main() async throws {
        try checkExternalReplacementUndo()
        try checkImportBudgets()
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinRichNotesQA-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try await checkSeparateProjectAutosave(root: root.appendingPathComponent("Separate projects"))
        try checkEncodedAttachmentBudget(root: root)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let workspace = WorkspaceStore(root: store.root)
        let project = "Rich note project"
        let key = WorkspaceSnapshot.projectKey(project)
        let image = try RichNoteDocument.imageAttachment(data: imageData())
        let rich = NSMutableAttributedString(string: "Bold fictional note\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 19), .foregroundColor: NSColor.systemRed])
        rich.append(image); rich.append(NSAttributedString(string: "\nSearchable tail"))
        let bytes = try RichNoteDocument.encode(rich)
        let decoded = RichNoteDocument.decode(bytes, fallback: "Wrong fallback")
        try expect(decoded.string == rich.string && attachments(decoded) == attachments(rich),
                   "Flat RTFD preserves every word and self-contained image byte")
        let font = decoded.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try expect(font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
                   "Native formatting survives the flat RTFD round trip")
        let fileBytes = Data("Exact embedded file bytes".utf8)
        let fileWrapper = FileWrapper(regularFileWithContents: fileBytes)
        fileWrapper.preferredFilename = "Fictional attachment.txt"
        let mixed = NSMutableAttributedString(attributedString: rich)
        mixed.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: fileWrapper)))
        let mixedRead = try RichNoteDocument.read(RichNoteDocument.encode(mixed))
        try expect(mixedRead.string == mixed.string && attachments(mixedRead) == attachments(rich) + [fileBytes],
                   "Native RTFD preserves an image and spaced-name ordinary file without mistaking ImageIO's untyped source for a raster")
        let legacyData = try JSONSerialization.data(withJSONObject: ["text": "Legacy exact words", "projectName": project,
            "updatedAt": Date().timeIntervalSinceReferenceDate])
        let legacy = try JSONDecoder().decode(WorkspaceScratchpad.self, from: legacyData)
        try expect(legacy.richTextRTFD == nil && legacy.text == "Legacy exact words",
                   "Pre-rich-text notes decode without migration or changed words")
        let legacyPDF = PDFDocument(data: try RichNoteDocument.pdf(legacy))
        try expect((legacyPDF?.pageCount ?? 0) > 0 && legacyPDF?.string?.contains(legacy.text) == true,
                   "Legacy text-only notes still export a readable PDF")
        let richPDFNote = WorkspaceScratchpad(text: rich.string, projectName: project, updatedAt: Date(), richTextRTFD: bytes)
        let richPDF = PDFDocument(data: try RichNoteDocument.pdf(richPDFNote))
        try expect((richPDF?.pageCount ?? 0) > 0 && richPDF?.string?.contains("Bold fictional note") == true
                   && richPDF?.string?.contains("Searchable tail") == true,
                   "An accepted note containing an embedded image still exports a readable PDF")
        let rejectedRoot = root.appendingPathComponent("Rejected PDF workspace", isDirectory: true)
        try files.createDirectory(at: rejectedRoot, withIntermediateDirectories: true)
        let rejectedWorkspace = WorkspaceStore(root: rejectedRoot)
        let rejectedBytes = try package(images: [pngHeader(width: 2401, height: 8)])
        let rejectedNote = WorkspaceScratchpad(text: "Preserve this plain projection", projectName: "Protected PDF",
            updatedAt: Date(), richTextRTFD: rejectedBytes)
        try rejectedWorkspace.setScratchpad(note: rejectedNote)
        let savedBeforePDF = try Data(contentsOf: rejectedRoot.appendingPathComponent(WorkspaceStore.filename))
        try rejectsUnsafe({ _ = try RichNoteDocument.pdf(rejectedWorkspace.scratchpadNote(project: rejectedNote.projectName)) },
                          "A saved rich note rejected by image bounds cannot silently export its incomplete plain fallback")
        let protected = WorkspaceStore(root: rejectedRoot).scratchpadNote(project: rejectedNote.projectName)
        let savedAfterPDF = try Data(contentsOf: rejectedRoot.appendingPathComponent(WorkspaceStore.filename))
        try expect(protected.richTextRTFD == rejectedBytes && protected.text == rejectedNote.text
                   && savedAfterPDF == savedBeforePDF,
                   "Rejected PDF export leaves the saved rich bytes, plain projection and workspace archive unchanged")
        try workspace.setScratchpad(text: "Baseline", project: project)
        let baseline = try Data(contentsOf: store.root.appendingPathComponent(WorkspaceStore.filename))
        workspace.stageScratchpad(text: rich.string, richTextRTFD: bytes, project: project)
        try expect(workspace.scratchpadNote(project: project).richTextRTFD == bytes
                   && workspace.pendingScratchpads[key] == rich.string && workspace.hasUnsavedChanges,
                   "Staging immediately owns the full rich document and compatibility text")
        try expect(try Data(contentsOf: store.root.appendingPathComponent(WorkspaceStore.filename)) == baseline,
                   "Staging a keystroke does not synchronously rewrite the workspace")
        try workspace.flushPendingScratchpads()
        try expect(!workspace.hasUnsavedChanges && workspace.pendingScratchpadNotes.isEmpty,
                   "A successful flush clears both full and compatibility draft values")
        let reopened = WorkspaceStore(root: store.root)
        try expect(reopened.scratchpadNote(project: project).richTextRTFD == bytes
                   && reopened.scratchpad(project: project) == rich.string,
                   "Restart restores complete formatting, image bytes and searchable text")
        var coalescedWrites = 0
        workspace.failureInjector = { coalescedWrites += 1 }
        let firstEdit = NSAttributedString(string: rich.string + "\nFirst edit")
        workspace.stageScratchpad(text: firstEdit.string, richTextRTFD: try RichNoteDocument.encode(firstEdit), project: project)
        workspace.stageScratchpad(text: rich.string, richTextRTFD: bytes, project: project)
        try expect(coalescedWrites == 0 && workspace.hasUnsavedChanges,
                   "Successive native edits buffer immediately without per-keystroke disk writes")
        let autosaveDeadline = Date().addingTimeInterval(3)
        while workspace.hasUnsavedChanges && Date() < autosaveDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try expect(coalescedWrites == 1 && !workspace.hasUnsavedChanges
                   && workspace.snapshot.scratchpads[key]?.richTextRTFD == bytes,
                   "The coalescing task automatically commits only the final complete document")
        workspace.failureInjector = nil

        // Formatting-only changes must be recoverable even when plain text is identical.
        let restyled = NSMutableAttributedString(attributedString: rich)
        restyled.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                             range: NSRange(location: 0, length: 4))
        let restyledBytes = try RichNoteDocument.encode(restyled)
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        try rejects({ try workspace.setScratchpad(text: rich.string, richTextRTFD: restyledBytes, project: project) },
                    "Injected rich-note save failure remains explicit")
        try expect(workspace.pendingScratchpadNotes[key]?.richTextRTFD == restyledBytes
                   && workspace.snapshot.scratchpads[key]?.richTextRTFD == bytes,
                   "Formatting-only failures retain full pending content over unchanged saved data")
        var drafts = DraftArchiveSnapshot()
        drafts.pendingScratchpads = workspace.pendingScratchpads
        drafts.pendingScratchpadNotes = workspace.pendingScratchpadNotes
        let archive = DraftArchive(root: store.root)
        try archive.save(drafts)
        var inconsistentDrafts = drafts
        inconsistentDrafts.pendingScratchpads?[key] = "Contradictory plain text"
        try rejects({ try archive.save(inconsistentDrafts) },
                    "Conflicting plain and rich recovery projections are rejected without replacing the valid draft")
        let recovered = WorkspaceStore(root: store.root)
        let loaded = archive.load()!
        recovered.restorePendingScratchpads(loaded.pendingScratchpads ?? [:])
        recovered.restorePendingScratchpadNotes(loaded.pendingScratchpadNotes ?? [:])
        try expect(recovered.scratchpadNote(project: project).richTextRTFD == restyledBytes && recovered.hasUnsavedChanges,
                   "Draft recovery restores rich formatting-only edits instead of dropping them as equal text")
        try recovered.flushPendingScratchpads()
        workspace.failureInjector = nil
        try workspace.flushPendingScratchpads()
        let receipt = try workspace.trashScratchpad(project: project)
        try expect(receipt.note.richTextRTFD == restyledBytes && workspace.scratchpad(project: project).isEmpty,
                   "Delete retains the complete recoverable document")
        try workspace.restoreDeletedScratchpad(id: receipt.id)
        try expect(workspace.scratchpadNote(project: project).richTextRTFD == restyledBytes,
                   "Restore retains exact formatting and attachments")

        let renamed = try workspace.snapshot.managingProject(name: project, action: .rename("Renamed rich project"),
            destination: "Renamed rich project", affectedCaptures: [], now: Date())
        try expect(renamed.scratchpads[WorkspaceSnapshot.projectKey("Renamed rich project")]?.richTextRTFD == restyledBytes,
                   "Renaming a project preserves full note bytes")
        var destination = workspace.snapshot
        destination.scratchpads[WorkspaceSnapshot.projectKey("Destination")] =
            WorkspaceScratchpad(text: "Destination prefix", projectName: "Destination", updatedAt: Date())
        let moved = try destination.managingProject(name: project, action: .moveAll(to: "Destination"),
            destination: "Destination", affectedCaptures: [], now: Date())
        let movedNote = moved.scratchpads[WorkspaceSnapshot.projectKey("Destination")]!
        let movedRich = RichNoteDocument.decode(movedNote.richTextRTFD, fallback: movedNote.text)
        try expect(movedNote.text.hasPrefix("Destination prefix") && movedNote.text.hasSuffix(rich.string)
                   && movedRich.string == movedNote.text && attachments(movedRich) == attachments(rich),
                   "Moving into existing notes combines text, styles and all embedded image bytes")
        let restored = try WorkspaceSnapshot.merging(workspace.snapshot, into: WorkspaceSnapshot())
        try expect(restored.scratchpads[key]?.richTextRTFD == restyledBytes,
                   "Additive backup restoration retains rich note data")
        var conflicting = workspace.snapshot
        conflicting.scratchpads[key]?.richTextRTFD = bytes
        try rejects({ _ = try WorkspaceSnapshot.merging(conflicting, into: workspace.snapshot) },
                    "Equal words with conflicting formatting do not silently overwrite authored rich content")
        var oversized = workspace.snapshot
        oversized.scratchpads[key]?.richTextRTFD = Data(count: WorkspaceScratchpad.maximumRichTextBytes + 1)
        try rejects({ _ = try oversized.validated() }, "Rich payloads retain their bounded commit size")

        let imageOnly = WorkspaceScratchpad(text: image.string, projectName: "Image only", updatedAt: Date(),
            richTextRTFD: try RichNoteDocument.encode(image))
        try workspace.setScratchpad(note: imageOnly)
        try expect(!imageOnly.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                   && workspace.scratchpads.contains(imageOnly),
                   "An image-only note remains a real saved note rather than an empty project marker")
        let privateBoard = NSPasteboard(name: .init("DaBin.RichNotesQA.\(UUID().uuidString)"))
        defer { privateBoard.releaseGlobally() }
        let fullNote = workspace.scratchpadNote(project: project)
        try ProjectWorkspaceExport.copyItems(captures: [], store: store, notes: fullNote.text,
            orderedItemIDs: ["note:" + key], pasteboard: privateBoard, richNotes: fullNote)
        try expect(privateBoard.string(forType: .string) == fullNote.text
                   && privateBoard.data(forType: .rtfd) == restyledBytes,
                   "Copy writes both readable text and complete native rich data to a private pasteboard")
        try CaptureClipboardService(pasteboard: privateBoard).copyNote(fullNote)
        try expect(privateBoard.string(forType: .string) == fullNote.text
                   && privateBoard.data(forType: .rtfd) == restyledBytes,
                   "The injectable Search-note clipboard service also retains rich content")
        let mixedTransfer = WorkspaceScratchpad(text: mixed.string, projectName: project, updatedAt: Date(),
                                               richTextRTFD: try RichNoteDocument.encode(mixed))
        try await checkNoteTransfer(mixedTransfer, on: privateBoard)
        try await checkNoteTransfer(imageOnly, on: privateBoard)
        try await checkNoteTransfer(legacy, on: privateBoard)
        let previousTypes = privateBoard.types
        let previousText = privateBoard.string(forType: .string)
        let oversizedTransfer = WorkspaceScratchpad(text: "Preserve the clipboard", projectName: project, updatedAt: Date(),
            richTextRTFD: Data(count: WorkspaceScratchpad.maximumRichTextBytes + 1))
        try rejects({ _ = try ProjectWorkspaceExport.notePasteboardWriter(text: oversizedTransfer.text,
            richTextRTFD: oversizedTransfer.richTextRTFD) }, "An oversized drag note is rejected before its writer is published")
        try rejects({ _ = try ProjectWorkspaceExport.noteItemProvider(oversizedTransfer) },
            "An oversized keyboard-copy note is rejected before its provider is published")
        try expect(privateBoard.types == previousTypes && privateBoard.string(forType: .string) == previousText,
            "Rejected rich transfer preparation leaves the previous clipboard contents intact")
        let export = try ProjectWorkspaceExport.document(project: project, captures: [], store: store,
            notes: fullNote.text, orderedItemIDs: ["note:" + key], richNotes: fullNote)
        let zip = root.appendingPathComponent("Rich project.zip")
        try await ProjectWorkspaceExport.export(export, to: zip)
        let unpacked = root.appendingPathComponent("Unpacked")
        let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, unpacked.path]
        try unzip.run(); unzip.waitUntilExit()
        try expect(unzip.terminationStatus == 0, "The rich project export opens with the system ZIP reader")
        let package = unpacked.appendingPathComponent("DaBin project/Notes.rtfd", isDirectory: true)
        let nativeExport = try NSAttributedString(url: package,
            options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
        try expect(nativeExport.string == rich.string && attachments(nativeExport) == attachments(rich),
                   "The exported Notes.rtfd package reopens natively with exact words and image bytes")
        try expect(try String(contentsOf: unpacked.appendingPathComponent("DaBin project/Notes.md"), encoding: .utf8) == rich.string,
                   "Portable Markdown retains the complete searchable text projection beside the rich original")
        print("PASS: \(checks) rich-note model, stage/flush, restart, formatting-only recovery, project management, backup, native copy and ZIP checks")
    }
}
