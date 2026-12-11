import AppKit
import SwiftUI
import PDFKit

@MainActor private final class NoteEditorQAApplication: NSApplication {
    static var exceptions = 0
    override func reportException(_ exception: NSException) {
        Self.exceptions += 1
        fputs("NATIVE EXCEPTION: \(exception.name.rawValue): \(exception.reason ?? "")\n\(exception.callStackSymbols.joined(separator: "\n"))\n", stderr)
        stop(nil)
        postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
    }
}

@MainActor private final class NoteEditorNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { fatalError("Note QA must not ask for notification access") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private struct NoteEditorAX {
    let object: NSObject
    func value(_ key: String) -> Any? {
        let selector = NSSelectorFromString(key)
        return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
    }
    var id: String? { value("accessibilityIdentifier") as? String }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var children: [Any] {
        ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"]
            .flatMap { value($0) as? [Any] ?? [] } + ((object as? NSView)?.subviews ?? [])
    }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
}

/// All input is delivered to this process's native window. Fictional stores,
/// private pasteboards and disabled background capture isolate personal data.
@main @MainActor private final class RichNoteEditorTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private static var checks = 0
    static func main() {
        let app = NoteEditorQAApplication.shared
        let delegate = RichNoteEditorTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await Self.run(); try Self.expect(NoteEditorQAApplication.exceptions == 0, "Every native action completes without an AppKit exception"); result = 0
                print("COMPLETE: RichNoteEditorTests finished every fixture and cleanup")
            } catch { fputs("FAIL: Rich note input: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "RichNoteEditorTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func settle(_ root: NSView, milliseconds: Int = 180) async throws {
        root.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(milliseconds)); root.layoutSubtreeIfNeeded()
    }
    /// Activation is asynchronous. Wait for native ownership before the one
    /// real test click; never force its first responder or retry its input.
    private static func waitForKeyWindow(_ window: NSWindow) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            if NSApp.isActive, !NSApp.isHidden, NSApp.keyWindow === window,
               window.isKeyWindow, window.isVisible { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        let responder = window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "nil"
        throw NSError(domain: "RichNoteEditorTests", code: -7, userInfo: [NSLocalizedDescriptionKey:
            "Native note window not ready: active=\(NSApp.isActive), hidden=\(NSApp.isHidden), key=\(window.isKeyWindow), visible=\(window.isVisible), responder=\(responder)"])
    }
    private static func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
    private static func nodes(_ root: NSView) -> [NoteEditorAX] {
        var result: [NoteEditorAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ object: Any, depth: Int) {
            guard depth < 40, let object = object as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = NoteEditorAX(object: object); result.append(node)
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0); return result
    }
    private static func press(_ id: String, root: NSView) async throws {
        guard let node = nodes(root).first(where: { $0.id == id }) else {
            let available = nodes(root).compactMap { node -> String? in
                guard let identifier = node.id else { return nil }
                return "\(identifier) (\(node.value("accessibilityLabel") as? String ?? ""))"
            }.joined(separator: ", ")
            throw NSError(domain: "RichNoteEditorTests", code: -1, userInfo: [NSLocalizedDescriptionKey:
                "Missing \(id); available identifiers: \(available)"])
        }
        try expect(node.press(), "\(id) is a real reachable action")
        try await settle(root)
    }
    private static func checkRecoveryActions(root: NSView, window: NSWindow) throws {
        let allNodes = nodes(root)
        let available = allNodes.compactMap { node -> String? in
            guard let identifier = node.id else { return nil }
            return "\(identifier) (\(node.value("accessibilityLabel") as? String ?? ""))"
        }.joined(separator: ", ")
        try expect(allNodes.contains { $0.id == "note-formatting-toolbar" },
                   "The formatting toolbar remains a separately identifiable accessibility container; available: \(available)")
        let visibleContent = window.convertToScreen(root.convert(root.bounds, to: nil)).insetBy(dx: -1, dy: -1)
        var actionFrames: [NSRect] = []
        for id in ["note-undo", "note-redo"] {
            guard let action = allNodes.first(where: { $0.id == id }) else {
                throw NSError(domain: "RichNoteEditorTests", code: -8, userInfo: [NSLocalizedDescriptionKey:
                    "Missing separately identified \(id) at width \(Int(root.bounds.width)); available: \(available)"])
            }
            try expect(action.value("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
                       "\(id) is exposed as an individual button, not the toolbar container")
            // Plain SwiftUI image buttons expose their visible glyph bounds,
            // not the larger label layout, as the native accessibility frame.
            try expect(!action.frame.isEmpty && visibleContent.contains(action.frame),
                       "\(id) stays fully visible without horizontal scrolling at width \(Int(root.bounds.width)); action=\(action.frame), visible=\(visibleContent)")
            actionFrames.append(action.frame)
        }
        try expect(!actionFrames[0].intersects(actionFrames[1]), "Undo and Redo have distinct, non-overlapping accessibility frames")
    }
    private static func type(_ value: String, window: NSWindow, command: Bool = false) {
        let codes: [Character: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
            "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "o": 31, "u": 32, "i": 34, "p": 35, "\r": 36, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49]
        for character in value {
            let text = String(character)
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: command ? .command : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false,
                    keyCode: codes[Character(text.lowercased())] ?? 0)!
                if kind == .keyDown, command, window.performKeyEquivalent(with: event) { continue }
                NSApp.sendEvent(event)
            }
        }
    }
    private static func clickEditor(_ editor: NSTextView) throws {
        let window = editor.window!
        let local = NSPoint(x: min(35, editor.bounds.width / 2), y: 24)
        let point = editor.convert(local, to: nil)
        let recipient = window.contentView!.hitTest(window.contentView!.convert(point, from: nil))
        try expect(recipient === editor || recipient?.isDescendant(of: editor) == true, "Typing begins with a real editor hit target")
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 2,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
        NSApp.postEvent(up, atStart: true)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        window.sendEvent(down)
        while let event = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) { window.sendEvent(event) }
        try expect(window.firstResponder === editor, "A click focuses the actual native note editor")
    }
    private static func draw(in window: NSWindow, canvas: NSRect) throws {
        let start = window.convertPoint(fromScreen: NSPoint(x: canvas.minX + 35, y: canvas.midY))
        let end = window.convertPoint(fromScreen: NSPoint(x: canvas.minX + 190, y: canvas.midY + 40))
        func event(_ type: NSEvent.EventType, _ point: NSPoint, number: Int) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + Double(number) / 100,
                windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(event(.leftMouseUp, end, number: 8), atStart: true)
        for step in (1...6).reversed() {
            let fraction = CGFloat(step) / 6
            NSApp.postEvent(event(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * fraction,
                y: start.y + (end.y - start.y) * fraction), number: step + 1), atStart: true)
        }
        window.sendEvent(event(.leftMouseDown, start, number: 1))
        for _ in 0..<10 {
            guard let remaining = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(), inMode: .default, dequeue: true) else { break }
            try expect(remaining.windowNumber == window.windowNumber, "Drawing events stay in the fixture sheet")
            window.sendEvent(remaining)
        }
    }
    private static func checkLinkDestinations() throws {
        for invalid in ["", "https://", "http:", "https:///notes", "https://bad host.example", "mailto:",
                        "mailto:missing-at", "mailto:@example.com", "mailto:name@", "file:///tmp/private", "javascript:alert(1)"] {
            try expect(ScratchpadLinkDestination.url(for: invalid) == nil,
                       "Incomplete or unsupported link \(invalid.debugDescription) cannot enter the note")
        }
        for valid in ["https://example.invalid/notes?meeting=one#next", "http://localhost:8080/notes",
                      "mailto:notes@example.invalid?subject=Meeting", "  https://example.invalid/notes  "] {
            try expect(ScratchpadLinkDestination.url(for: valid) != nil,
                       "Complete website and mail links remain supported, including outer whitespace")
        }
    }

    private static func checkLinkComposer(host: NSView, window: NSWindow, editor: RichNoteTextView,
                                          state: AppState, project: String) async throws {
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        try await press("note-link", root: host)
        guard let panel = NSApp.windows.first(where: { candidate in
            candidate.isVisible && candidate.contentView.map { nodes($0).contains { $0.id == "note-link-add" } } == true
        }), let root = panel.contentView else {
            throw NSError(domain: "RichNoteEditorTests", code: -9,
                          userInfo: [NSLocalizedDescriptionKey: "The actual notes link editor is reachable"])
        }
        try await settle(root)
        guard let add = nodes(root).first(where: { $0.id == "note-link-add" }) else {
            throw NSError(domain: "RichNoteEditorTests", code: -10)
        }
        try expect(!add.isEnabled, "An empty link cannot be added")
        type("https://", window: panel); try await settle(root)
        try expect(nodes(root).first(where: { $0.id == "note-link-add" })?.isEnabled == false,
                   "Typing only a scheme keeps Add link disabled")
        try expect(editor.string == "Hello notes" && editor.attributedString().attribute(.link, at: 0, effectiveRange: nil) == nil,
                   "An invalid link leaves the saved note and selected text unchanged")
        try expect(nodes(root).contains { $0.id == "note-link-guidance" }, "Invalid input has visible guidance")
        try expect(!nodes(root).contains { $0.value("accessibilityRole") as? String == NSAccessibility.Role.link.rawValue },
                   "Invalid-address guidance is plain text; its example cannot open an email app or website")
        type("\r", window: panel); try await settle(root)
        try expect(panel.isVisible && nodes(root).contains { $0.id == "note-link-add" },
                   "Return on an incomplete address leaves the editor open for correction")
        if let output = ProcessInfo.processInfo.environment["DABIN_NOTE_QA_OUTPUT"],
           let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            root.cacheDisplay(in: root.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("notes-invalid-link.png"))
        }
        type("a", window: panel, command: true); type("https://example.invalid/meeting", window: panel)
        try await settle(root)
        try expect(nodes(root).first(where: { $0.id == "note-link-add" })?.isEnabled == true,
                   "A complete address enables the same action")
        try await press("note-link-add", root: root); try await settle(host, milliseconds: 650)
        try expect(editor.string == "Hello notes"
            && (editor.attributedString().attribute(.link, at: 0, effectiveRange: nil) as? URL)?.absoluteString == "https://example.invalid/meeting",
                   "The real Add link action formats the retained selection without replacing its words")
        let note = state.workspace.scratchpadNote(project: project)
        let saved = RichNoteDocument.decode(note.richTextRTFD, fallback: note.text)
        try expect((saved.attribute(.link, at: 0, effectiveRange: nil) as? URL)?.absoluteString == "https://example.invalid/meeting",
                   "The valid destination is retained in autosaved rich text")
        try await press("note-undo", root: host)
        try expect(editor.string == "Hello notes" && editor.attributedString().attribute(.link, at: 0, effectiveRange: nil) == nil,
                   "Native Undo removes the link without losing selected text")
    }

    private static func checkBatchAdmission(root: URL) throws {
        let session = RichNoteEditorSession(), editor = RichNoteTextView()
        editor.isRichText = true; editor.session = session; editor.delegate = session
        let original = NSMutableAttributedString(string: "Preserved linked words", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 15), .link: URL(string: "https://example.invalid/kept")!])
        let tinyFile = FileWrapper(regularFileWithContents: Data([81])); tinyFile.preferredFilename = "Kept.bin"
        original.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: tinyFile)))
        let bytes = try RichNoteDocument.encode(original)
        session.load(WorkspaceScratchpad(text: original.string, projectName: "Batch bounds", updatedAt: Date(),
                                        richTextRTFD: bytes), into: editor)
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        let before = NSAttributedString(attributedString: editor.attributedString())
        let selection = editor.selectedRange()
        var changes = 0, reads = 0
        var failures: [Error] = []
        session.onChange = { _, _ in changes += 1 }; session.onError = { failures.append($0) }
        defer { session.detach(from: editor) }
        let urls = (0..<33).map { root.appendingPathComponent("Must not read \($0).bin") }
        try expect(!session.insertFiles(urls, attachmentLoader: { _, _ in reads += 1; return NSAttributedString(string: "Unexpected") })
            && reads == 0, "An excess file batch is rejected before any attachment loader reads it")
        try expect(!session.insertFiles(Array(urls.prefix(32)), attachmentLoader: { _, _ in reads += 1; return NSAttributedString(string: "Unexpected") })
            && reads == 0, "Existing unselected attachments reduce the file-count allowance before reads")
        try expect(changes == 0 && editor.attributedString().isEqual(to: before) && editor.selectedRange() == selection,
                   "Count rejection preserves all words, links, formatting, files, selection and autosave state")

        let largeBytes = Data(repeating: 81, count: 9 * 1024 * 1024)
        let largeFile = FileWrapper(regularFileWithContents: largeBytes); largeFile.preferredFilename = "Large.bin"
        let large = NSAttributedString(attachment: NSTextAttachment(fileWrapper: largeFile))
        var allowances: [Int] = []
        try expect(!session.insertFiles(Array(urls.prefix(3)), attachmentLoader: { _, remaining in
            allowances.append(remaining); return large
        }), "An incrementally oversized file batch is rejected as one atomic edit")
        try expect(allowances == [RichNoteDocument.maximumBytes - 1, RichNoteDocument.maximumBytes - 1 - largeBytes.count],
                   "The second file receives only remaining bytes; rejection stops before reading the third")
        try expect(failures.contains { ($0 as? RichNoteError).map { if case .tooLarge = $0 { return true }; return false } == true }
            && changes == 0 && editor.attributedString().isEqual(to: before) && editor.selectedRange() == selection,
                   "Byte rejection reports its limit and preserves the complete existing document and autosave state")
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-RichNoteEditorQA-\(UUID())")
        let suite = "DaBin.RichNoteEditorQA.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try checkBatchAdmission(root: root)
        try checkLinkDestinations()
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Note QA must not read the general clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: NoteEditorNotifications()),
            autoCapture: auto, captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Note QA uses private pasteboards only") }))
        defer { state.shutdownNotificationPresentation(); state.focusSessions.shutdown(); previews.shutdown(); auto.shutdown(); store.cancelArchiveRepair() }
        let project = "Fictional note input"
        try state.workspace.setScratchpad(text: "", project: project)
        state.libraryProject = project
        let host = NSHostingView(rootView: ScratchpadView(state: state, workspace: state.workspace,
            noteContext: state.workspace.scratchpadNote(project: project)))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 160, y: 140, width: 680, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        try await settle(host)
        guard let editor = descendants(host).compactMap({ $0 as? RichNoteTextView }).first else {
            throw NSError(domain: "RichNoteEditorTests", code: -2, userInfo: [NSLocalizedDescriptionKey: "No actual editable NSTextView"])
        }
        try await waitForKeyWindow(window)
        try clickEditor(editor)
        try expect(window.isKeyWindow, "The fixture's note window owns native keyboard input")
        try expect(editor.readablePasteboardTypes.contains(.fileURL), "Native paste and drag advertise file attachments")
        type("Hello notes", window: window)
        try await settle(host, milliseconds: 650)
        try expect(editor.string == "Hello notes" && state.workspace.scratchpad(project: project) == "Hello notes",
                   "Immediate rapid typing retains every character; editor=\(editor.string.debugDescription), model=\(state.workspace.scratchpad(project: project).debugDescription)")
        try expect(descendants(host).contains(where: { $0 === editor }), "Autosave does not replace the focused editor")
        try expect(WorkspaceStore(root: root).scratchpad(project: project) == "Hello notes", "Coalesced autosave survives reopening")
        fputs("CHECKPOINT: initial typing saved\n", stderr)
        try await checkLinkComposer(host: host, window: window, editor: editor, state: state, project: project)
        try checkRecoveryActions(root: host, window: window)
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        try await press("note-bold", root: host)
        let boldFont = editor.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try expect(boldFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
                   "The real Bold toolbar formats selected text")
        fputs("CHECKPOINT: bold applied\n", stderr)
        try await press("note-undo", root: host)
        try expect(editor.string == "Hello notes", "Undo formatting preserves all prior typed text")
        let undone = editor.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try expect(undone.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } != true,
                   "Native Undo reverses text formatting")
        try await press("note-redo", root: host)
        let redone = editor.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try expect(editor.string == "Hello notes"
            && redone.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
                   "Native Redo restores formatting without changing any typed words")
        try await press("note-undo", root: host)
        editor.setSelectedRange(NSRange(location: 0, length: 5)); window.makeFirstResponder(editor)
        type("b", window: window, command: true)
        let shortcutFont = editor.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try expect(shortcutFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
                   "Command B reaches the native document rather than workspace navigation")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        fputs("CHECKPOINT: keyboard formatting complete\n", stderr)
        let png = NoteDrawingView.png(strokes: [NoteDrawingStroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 1100, y: 520)], color: .systemBlue, width: 15)], size: CGSize(width: 1200, height: 640))!
        let imageURL = root.appendingPathComponent("Fictional drawing.png"); try png.write(to: imageURL)
        let board = NSPasteboard(name: .init("DaBin.NoteEditorQA.\(UUID())"))
        defer { board.releaseGlobally() }
        board.writeObjects([imageURL as NSURL])
        try expect(editor.readSelection(from: board, type: .fileURL), "Dropped image files use the native selection reader")
        let fileURL = root.appendingPathComponent("Fictional attachment.txt"); try Data("Exact embedded file bytes".utf8).write(to: fileURL)
        board.clearContents(); board.writeObjects([fileURL as NSURL])
        try expect(editor.readSelection(from: board, type: .fileURL), "Arbitrary regular files can be embedded in notes")
        try await settle(host, milliseconds: 650)
        let fullNote = state.workspace.scratchpadNote(project: project)
        let decoded = RichNoteDocument.decode(fullNote.richTextRTFD, fallback: fullNote.text)
        var attachments = 0
        decoded.enumerateAttribute(.attachment, in: NSRange(location: 0, length: decoded.length)) { value, _, _ in if value != nil { attachments += 1 } }
        try expect(attachments == 2, "Images and file attachments remain embedded after autosave")
        try FileManager.default.removeItem(at: imageURL); try FileManager.default.removeItem(at: fileURL)
        try expect(RichNoteDocument.decode(WorkspaceStore(root: root).scratchpadNote(project: project).richTextRTFD,
                                         fallback: "").string == editor.string, "Deleting external sources does not remove embedded note content")
        fputs("CHECKPOINT: attachments saved; generating PDF\n", stderr)
        let pdf = try RichNoteDocument.pdf(fullNote)
        try expect((PDFDocument(data: pdf)?.pageCount ?? 0) > 0 && PDFDocument(data: pdf)?.string?.contains("Hello notes") == true,
                   "The visual Save note PDF is readable and includes its searchable text")
        try await press("scratchpad-save-copy", root: host)
        for _ in 0..<100 where store.captures.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
        try expect(store.captures.count == 1 && store.captures[0].kind == .pdf
            && store.managedURL(for: store.captures[0]) != nil,
                   "The real Save note action creates a managed visual PDF copy")
        try await press("scratchpad-make-task", root: host)
        try expect(store.captures.count == 1 && store.captures[0].isTask,
                   "Make task reuses an unchanged saved note copy and retains its PDF preview")
        editor.session?.find()
        try expect(editor.enclosingScrollView?.isFindBarVisible == true, "Find opens the editor's native find bar")
        editor.enclosingScrollView?.isFindBarVisible = false
        fputs("CHECKPOINT: PDF generated\n", stderr)
        let nativeSession = editor.session!
        let fresh = RichNoteTextView(); nativeSession.load(fullNote, into: fresh)
        try expect(fresh.string == fullNote.text, "Recreated native views reload even when the session's document value is unchanged")
        nativeSession.load(fullNote, into: editor)
        let emptySession = RichNoteEditorSession(), emptyEditor = RichNoteTextView()
        emptySession.load(WorkspaceScratchpad(text: "", projectName: "Blank list", updatedAt: Date()), into: emptyEditor)
        emptySession.list("• ")
        try expect(emptyEditor.string == "• ", "A bullet list can start in an empty note")
        emptySession.load(WorkspaceScratchpad(text: "", projectName: "Blank numbered list", updatedAt: Date()), into: emptyEditor)
        emptySession.numberedList()
        try expect(emptyEditor.string == "1. ", "A numbered list can start in an empty note")
        var rejected = 0; let originalError = nativeSession.onError
        nativeSession.onError = { _ in rejected += 1 }
        let before = editor.attributedString()
        try expect(!nativeSession.insert(NSAttributedString(string: String(repeating: "x", count: 1_000_001))),
                   "An oversized rich insertion is rejected before editing")
        try expect(rejected > 0 && editor.attributedString().isEqual(to: before), "Rejected content changes neither editor nor saved document")
        nativeSession.onError = originalError
        let unreadable = WorkspaceScratchpad(text: "Recoverable readable words", projectName: "Corrupt fixture", updatedAt: Date(), richTextRTFD: Data([1, 2, 3]))
        let protectedEditor = RichNoteTextView()
        nativeSession.load(unreadable, into: protectedEditor)
        try expect(!protectedEditor.isEditable && !nativeSession.insert(NSAttributedString(string: "replacement")),
                   "Unreadable formatted originals are preserved instead of overwritten by edits to a fallback")
        nativeSession.load(fullNote, into: editor)
        fputs("CHECKPOINT: protected document checks complete\n", stderr)
        for size in [NSSize(width: 380, height: 430), NSSize(width: 760, height: 600)] {
            window.setContentSize(size); try await settle(host)
            try checkRecoveryActions(root: host, window: window)
            try expect(editor.visibleRect.height >= 100 && editor.visibleRect.width >= 250,
                       "Notes remain writable at \(Int(size.width)) by \(Int(size.height))")
            for id in ["note-bold", "note-add-attachment", "note-draw", "workspace-scratchpad-save-status"] {
                try expect(nodes(host).contains { $0.id == id }, "\(id) remains available at both window sizes")
            }
        }
        fputs("CHECKPOINT: compact layouts checked\n", stderr)
        try await press("note-draw", root: host)
        try expect(!window.sheets.isEmpty, "Draw opens a native sheet without disabling the note editor permanently")
        guard let drawingSheet = window.sheets.first, let drawingRoot = drawingSheet.contentView,
              let canvas = nodes(drawingRoot).first(where: { $0.id == "note-drawing-canvas" }) else {
            throw NSError(domain: "RichNoteEditorTests", code: -3, userInfo: [NSLocalizedDescriptionKey: "The drawing sheet needs a visible drawing canvas"])
        }
        try draw(in: drawingSheet, canvas: canvas.frame)
        try await settle(drawingRoot)
        try await press("note-drawing-insert", root: drawingRoot)
        try await settle(host)
        try expect(window.sheets.isEmpty, "Drawing inserts into the note and returns to the editor")
        fputs("CHECKPOINT: drawing sheet checked\n", stderr)
        let projectHost = NSHostingView(rootView: ProjectWorkspaceView(state: state, project: project, pasteboard: board,
            chooseExportDestination: { _ in fatalError("Note QA must not open an export picker") }))
        projectHost.sizingOptions = []
        window.contentView = projectHost; window.setContentSize(NSSize(width: 680, height: 620))
        try await settle(projectHost, milliseconds: 350)
        let noteCardID = "project-details-note:" + WorkspaceSnapshot.projectKey(project)
        fputs("CHECKPOINT: opening production sheet\n", stderr)
        try await press(noteCardID, root: projectHost)
        guard let sheet = window.sheets.first, let sheetRoot = sheet.contentView,
              let sheetEditor = descendants(sheetRoot).compactMap({ $0 as? RichNoteTextView }).first else {
            throw NSError(domain: "RichNoteEditorTests", code: -4, userInfo: [NSLocalizedDescriptionKey: "The production project note card must open a writable native sheet"])
        }
        try await settle(sheetRoot)
        try expect(sheet.isKeyWindow && sheet.firstResponder === sheetEditor,
                   "Opening a project note focuses its actual sheet editor without a second click")
        sheetEditor.setSelectedRange(NSRange(location: sheetEditor.string.utf16.count, length: 0))
        type(" Saved in sheet", window: sheet)
        try await settle(sheetRoot, milliseconds: 650)
        try expect(sheetEditor.string.hasSuffix(" Saved in sheet") && state.workspace.scratchpad(project: project).hasSuffix(" Saved in sheet"),
                   "Immediate typing in the actual Project notes sheet autosaves with attachments intact")
        if let output = ProcessInfo.processInfo.environment["DABIN_NOTE_QA_OUTPUT"] {
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let bitmap = sheetRoot.bitmapImageRepForCachingDisplay(in: sheetRoot.bounds) {
                sheetRoot.cacheDisplay(in: sheetRoot.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("project-notes-editor.png"))
            }
        }
        try await press("project-notes-done", root: sheetRoot)
        try await settle(projectHost)
        try await press(noteCardID, root: projectHost)
        guard let reopened = window.sheets.first, let reopenedRoot = reopened.contentView,
              let reopenedEditor = descendants(reopenedRoot).compactMap({ $0 as? RichNoteTextView }).first else {
            throw NSError(domain: "RichNoteEditorTests", code: -5, userInfo: [NSLocalizedDescriptionKey: "Project notes must reopen after Done"])
        }
        try expect(reopenedEditor.string.hasSuffix(" Saved in sheet"), "Done and reopening retain the actual edited note")
        try await press("project-notes-done", root: reopenedRoot)
        try await settle(projectHost)
        try state.workspace.flushPendingScratchpads(); state.persistDrafts()
        try expect(!state.workspace.hasUnsavedChanges, "Closing the editor flushes complete notes before quit checks")
        print("PASS: \(checks) native rich-note typing, formatting, undo, image/file input, drawing, persistence, PDF and compact-layout checks")
    }
}
