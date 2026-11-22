import AppKit
import SwiftUI

/// The editor keeps a single native text storage and undo stack while the
/// surrounding project publishes autosave and selection changes.
@MainActor final class RichNoteEditorSession: NSObject, ObservableObject, NSTextViewDelegate {
    weak var textView: RichNoteTextView?
    var onChange: ((String, Data) -> Void)?
    var onError: ((Error) -> Void)?
    var onEndEditing: (() -> Void)?
    private var loadedProject: String?
    private var lastData: Data?
    private var lastText = ""
    private var loading = false
    private var acceptedDocument = NSAttributedString(string: "")
    private let documentUndoManager: UndoManager = {
        let manager = UndoManager(); manager.levelsOfUndo = 100
        manager.groupsByEvent = false
        return manager
    }()
    private var nativeUndoGroup = false
    private var documentActionDepth = 0
    @Published var hasSelection = false

    func load(_ note: WorkspaceScratchpad, into editor: RichNoteTextView) {
        let changedEditor = textView !== editor
        textView = editor
        let key = WorkspaceSnapshot.projectKey(note.projectName)
        guard changedEditor || loadedProject != key || lastData != note.richTextRTFD || lastText != note.text else { return }
        loadedProject = key; lastData = note.richTextRTFD; lastText = note.text
        loading = true
        // An autosave echo exits above and keeps Undo. Any accepted replacement
        // is a different document, including deleting/restoring this project's
        // notes; its old native edit ranges must never replay into the new text.
        finishNativeUndoGroup(); documentUndoManager.removeAllActions()
        let selection = editor.selectedRange()
        let document: NSAttributedString
        if let data = note.richTextRTFD {
            if let rich = try? RichNoteDocument.read(data) {
                document = rich; editor.isEditable = true
            } else {
                document = RichNoteDocument.decode(nil, fallback: note.text); editor.isEditable = false
                DispatchQueue.main.async { [weak self, weak editor] in
                    guard let self, self.loadedProject == key, self.lastData == note.richTextRTFD,
                          self.textView === editor else { return }
                    self.onError?(RichNoteError.unreadable)
                }
            }
        } else { document = RichNoteDocument.decode(nil, fallback: note.text); editor.isEditable = true }
        editor.textStorage?.setAttributedString(RichNoteDocument.fittingAttachments(document))
        acceptedDocument = NSAttributedString(attributedString: editor.attributedString())
        editor.setSelectedRange(NSRange(location: min(selection.location, editor.string.utf16.count), length: 0))
        loading = false
    }

    func textDidChange(_ notification: Notification) {
        guard !loading, let editor = notification.object as? RichNoteTextView,
              editor === textView, editor.isEditable else { return }
        defer { finishNativeUndoGroup() }
        do {
            let data = try RichNoteDocument.encode(editor.attributedString())
            lastText = editor.string; lastData = data
            acceptedDocument = NSAttributedString(attributedString: editor.attributedString())
            onChange?(editor.string, data)
        } catch {
            // Native paste and font-panel operations may mutate text storage
            // directly. An unencodable change never looks successfully saved.
            loading = true
            editor.textStorage?.setAttributedString(acceptedDocument)
            editor.setSelectedRange(NSRange(location: min(editor.selectedRange().location, acceptedDocument.length), length: 0))
            editor.undoManager?.removeAllActions()
            loading = false
            onError?(error)
        }
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        hasSelection = (textView?.selectedRange().length ?? 0) > 0
    }
    func textDidEndEditing(_ notification: Notification) {
        guard let editor = notification.object as? NSTextView, editor === textView else { return }
        finishNativeUndoGroup(); onEndEditing?()
    }
    func undoManager(for view: NSTextView) -> UndoManager? { documentUndoManager }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard textView === self.textView, textView.isEditable else { return false }
        if documentActionDepth == 0, documentUndoManager.groupingLevel == 0,
           !documentUndoManager.isUndoing, !documentUndoManager.isRedoing {
            documentUndoManager.beginUndoGrouping(); nativeUndoGroup = true
        }
        return true
    }
    private func finishNativeUndoGroup() {
        if nativeUndoGroup {
            nativeUndoGroup = false
            if documentUndoManager.groupingLevel > 0 { documentUndoManager.endUndoGrouping() }
        }
    }

    /// Format/attachment actions are their own undo step even when invoked
    /// through Accessibility in the middle of an AppKit typing event group.
    private func beginDocumentAction(_ editor: RichNoteTextView) {
        editor.breakUndoCoalescing()
        finishNativeUndoGroup()
        documentUndoManager.beginUndoGrouping()
        documentActionDepth += 1
    }
    private func endDocumentAction(_ editor: RichNoteTextView) {
        documentUndoManager.endUndoGrouping(); documentActionDepth -= 1
        editor.breakUndoCoalescing()
    }

    func focus() { if let textView { textView.window?.makeFirstResponder(textView) } }
    func perform(_ selector: Selector) {
        guard let textView else { return }
        if selector == NSSelectorFromString("toggleBoldface:") { toggleTrait(.boldFontMask); return }
        if selector == NSSelectorFromString("toggleItalics:") { toggleTrait(.italicFontMask); return }
        focus(); beginDocumentAction(textView)
        _ = textView.tryToPerform(selector, with: nil)
        endDocumentAction(textView)
    }
    func toggleTrait(_ trait: NSFontTraitMask) {
        guard let editor = textView else { return }; focus()
        let range = editor.selectedRange()
        let font = range.length > 0
            ? (editor.attributedString().attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 15))
            : (editor.typingAttributes[.font] as? NSFont ?? .systemFont(ofSize: 15))
        let manager = NSFontManager.shared
        let remove = manager.traits(of: font).contains(trait)
        if range.length == 0 {
            editor.typingAttributes[.font] = remove ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait)
            return
        }
        let replacement = NSMutableAttributedString(attributedString: editor.attributedString().attributedSubstring(from: range))
        replacement.enumerateAttribute(.font, in: NSRange(location: 0, length: replacement.length)) { value, subrange, _ in
            let current = value as? NSFont ?? .systemFont(ofSize: 15)
            replacement.addAttribute(.font, value: remove ? manager.convert(current, toNotHaveTrait: trait)
                : manager.convert(current, toHaveTrait: trait), range: subrange)
        }
        beginDocumentAction(editor)
        editor.insertText(replacement, replacementRange: range); editor.setSelectedRange(range)
        endDocumentAction(editor)
    }
    func font(size: CGFloat? = nil, style: NSFont.TextStyle? = nil) {
        guard let editor = textView else { return }; focus()
        let range = editor.selectedRange()
        let current = (editor.typingAttributes[.font] as? NSFont) ?? .systemFont(ofSize: 15)
        let font = style.map { NSFont.preferredFont(forTextStyle: $0) }
            ?? NSFontManager.shared.convert(current, toSize: size ?? current.pointSize)
        apply([.font: font], range: range)
    }
    func apply(_ attributes: [NSAttributedString.Key: Any], range: NSRange? = nil) {
        guard let editor = textView else { return }; focus()
        let range = range ?? editor.selectedRange()
        if range.length == 0 { editor.typingAttributes.merge(attributes) { _, new in new }; return }
        // Replacing an attributed range uses AppKit's normal undo registration.
        let replacement = NSMutableAttributedString(attributedString: editor.attributedString().attributedSubstring(from: range))
        replacement.addAttributes(attributes, range: NSRange(location: 0, length: replacement.length))
        beginDocumentAction(editor)
        editor.insertText(replacement, replacementRange: range)
        editor.setSelectedRange(range)
        endDocumentAction(editor)
    }
    @discardableResult func insert(_ content: NSAttributedString) -> Bool {
        guard let editor = textView else { return false }; focus()
        guard validate(content, replacing: editor.selectedRange()) else { return false }
        beginDocumentAction(editor)
        editor.insertText(content, replacementRange: editor.selectedRange())
        endDocumentAction(editor)
        return true
    }
    func validate(_ content: NSAttributedString, replacing range: NSRange) -> Bool {
        guard let editor = textView, editor.isEditable, range.location != NSNotFound,
              NSMaxRange(range) <= editor.attributedString().length else { return false }
        do {
            let candidate = NSMutableAttributedString(attributedString: editor.attributedString())
            candidate.replaceCharacters(in: range, with: content)
            _ = try RichNoteDocument.encode(candidate)
            return true
        } catch { onError?(error); return false }
    }
    func list(_ prefix: String) {
        guard let editor = textView else { return }; focus()
        let range = (editor.string as NSString).paragraphRange(for: editor.selectedRange())
        let original = editor.attributedString().attributedSubstring(from: range)
        if original.length == 0 { insert(NSAttributedString(string: prefix, attributes: editor.typingAttributes)); return }
        let result = NSMutableAttributedString(string: "")
        var offset = 0
        for line in original.string.components(separatedBy: "\n") {
            if offset == original.length && line.isEmpty { break }
            result.append(NSAttributedString(string: prefix, attributes: editor.typingAttributes))
            let count = (line as NSString).length
            result.append(original.attributedSubstring(from: NSRange(location: offset, length: count)))
            offset += count
            if offset < original.length { result.append(NSAttributedString(string: "\n")); offset += 1 }
        }
        beginDocumentAction(editor); editor.insertText(result, replacementRange: range); endDocumentAction(editor)
    }
    func numberedList() {
        guard let editor = textView else { return }; focus()
        let range = (editor.string as NSString).paragraphRange(for: editor.selectedRange())
        let original = editor.attributedString().attributedSubstring(from: range)
        if original.length == 0 { insert(NSAttributedString(string: "1. ", attributes: editor.typingAttributes)); return }
        let result = NSMutableAttributedString(string: "")
        var offset = 0
        for (index, line) in original.string.components(separatedBy: "\n").enumerated() {
            if offset == original.length && line.isEmpty { break }
            result.append(NSAttributedString(string: "\(index + 1). ", attributes: editor.typingAttributes))
            let count = (line as NSString).length
            result.append(original.attributedSubstring(from: NSRange(location: offset, length: count)))
            offset += count
            if offset < original.length { result.append(NSAttributedString(string: "\n")); offset += 1 }
        }
        beginDocumentAction(editor); editor.insertText(result, replacementRange: range); endDocumentAction(editor)
    }
    func indent(by amount: CGFloat) {
        guard let editor = textView else { return }; focus()
        let range = (editor.string as NSString).paragraphRange(for: editor.selectedRange())
        let style = ((editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle)
            ?? NSMutableParagraphStyle()
        style.headIndent = max(0, style.headIndent + amount)
        style.firstLineHeadIndent = max(0, style.firstLineHeadIndent + amount)
        apply([.paragraphStyle: style], range: range)
    }
    func find() {
        focus()
        let sender = NSMenuItem(); sender.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView?.performTextFinderAction(sender)
    }
    func undo() {
        guard let editor = textView, editor.isEditable else { return }; focus(); editor.breakUndoCoalescing(); finishNativeUndoGroup()
        if editor.undoManager?.canUndo == true { editor.undoManager?.undo() }
    }
    func redo() {
        guard let editor = textView, editor.isEditable else { return }; focus(); editor.breakUndoCoalescing(); finishNativeUndoGroup()
        if editor.undoManager?.canRedo == true { editor.undoManager?.redo() }
    }
    func attachFiles() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.message = "Add images or files to these notes."
        guard let window = textView?.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            _ = MainActor.assumeIsolated { self?.insertFiles(panel.urls) }
        }
    }
    @discardableResult func insertFiles(_ urls: [URL],
        attachmentLoader: @MainActor (URL, Int) throws -> NSAttributedString = { @MainActor in
            try RichNoteDocument.attachment(url: $0, maximumRegularFileBytes: $1)
        }) -> Bool {
        guard let editor = textView, editor.isEditable else { return false }
        do {
            guard urls.count <= RichNoteDocument.maximumAttachments else { throw RichNoteError.unsafeRichContent }
            let selection = editor.selectedRange()
            let candidate = NSMutableAttributedString(attributedString: editor.attributedString())
            candidate.replaceCharacters(in: selection, with: "")
            var usage = try RichNoteDocument.validateAttachments(in: candidate)
            guard urls.count <= RichNoteDocument.maximumAttachments - usage.count else {
                throw RichNoteError.unsafeRichContent
            }
            let combined = NSMutableAttributedString(string: "")
            for url in urls {
                let fragment = NSMutableAttributedString(attributedString: try attachmentLoader(url,
                    RichNoteDocument.maximumBytes - usage.encodedBytes))
                fragment.append(NSAttributedString(string: "\n"))
                candidate.insert(fragment, at: selection.location + combined.length)
                // Stop at the first rejected file, before reading later URLs.
                // The real editor and its undo/autosave state are still intact.
                usage = try RichNoteDocument.validateAttachments(in: candidate)
                combined.append(fragment)
            }
            // insert validates the complete serialized document, then performs
            // one native edit only after the entire batch has been admitted.
            return insert(combined)
        } catch { onError?(error); return false }
    }
    func detach(from editor: RichNoteTextView) {
        guard textView === editor else { return }
        finishNativeUndoGroup(); documentUndoManager.removeAllActions()
        onChange = nil; onError = nil; onEndEditing = nil; textView = nil
        lastData = nil; lastText = ""; acceptedDocument = NSAttributedString(string: "")
    }
}

@MainActor final class RichNoteTextView: NSTextView, DaBinDocumentGestureOwner {
    weak var session: RichNoteEditorSession?
    private var keyObserver: NSObjectProtocol?
    private var needsInitialFocus = true
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.focusInitially() }
        }
        DispatchQueue.main.async { [weak self] in self?.focusInitially() }
    }
    private func focusInitially() {
        guard needsInitialFocus, let window, window.isKeyWindow, window.isVisible, isEditable else { return }
        if window.makeFirstResponder(self) { needsInitialFocus = false }
    }
    deinit { if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) } }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        // Do not let AppKit's HTML/other rich fallbacks decode attachments
        // outside the bounded import paths below. Plain Unicode text remains.
        [.fileURL, .rtfd, .rtf, .png, .tiff, .string]
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            session?.redo(); return true
        }
        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b": session?.toggleTrait(.boldFontMask); return true
            case "i": session?.toggleTrait(.italicFontMask); return true
            case "u": underline(nil); return true
            case "z": session?.undo(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .fileURL,
           let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return session?.insertFiles(urls) == true
        }
        if type == .png || type == .tiff, let data = pboard.data(forType: type) {
            do { return session?.insert(try RichNoteDocument.imageAttachment(data: data)) == true }
            catch { session?.onError?(error); return false }
        }
        if type == .rtfd || type == .rtf, let data = pboard.data(forType: type) {
            guard data.count <= RichNoteDocument.maximumBytes else { session?.onError?(RichNoteError.tooLarge); return false }
            do {
                let document = type == .rtfd ? try RichNoteDocument.read(data) : try RichNoteDocument.readRTF(data)
                return session?.insert(document) == true
            } catch { session?.onError?(error); return false }
        }
        if type == .string, let text = pboard.string(forType: .string) {
            guard text.utf8.count <= 1_000_000 else { session?.onError?(RichNoteError.tooLarge); return false }
            return session?.insert(NSAttributedString(string: text, attributes: typingAttributes)) == true
        }
        session?.onError?(RichNoteError.unsafeRichContent)
        return false
    }
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard isEditable else { return }
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        if let attributed = insertString as? NSAttributedString,
           session?.validate(attributed, replacing: range) == false { return }
        super.insertText(insertString, replacementRange: replacementRange)
    }
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if let replacementString {
            let projected = (string as NSString).replacingCharacters(in: affectedCharRange, with: replacementString)
            guard projected.utf8.count <= 1_000_000 else {
                session?.onError?(RichNoteError.tooLarge); return false
            }
        }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }
}

@MainActor struct RichNoteEditor: NSViewRepresentable {
    let note: WorkspaceScratchpad
    let session: RichNoteEditorSession
    let onChange: (String, Data) -> Void
    let onError: (Error) -> Void
    let onEndEditing: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let editor = RichNoteTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        editor.isRichText = true; editor.importsGraphics = true; editor.allowsImageEditing = true
        editor.isEditable = true; editor.isSelectable = true; editor.allowsUndo = true
        editor.usesFindBar = true; editor.isIncrementalSearchingEnabled = true
        editor.usesFontPanel = true; editor.usesRuler = true
        editor.isAutomaticLinkDetectionEnabled = true; editor.isContinuousSpellCheckingEnabled = true
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.minSize = NSSize(width: 0, height: 0)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 16, height: 16)
        editor.font = .systemFont(ofSize: 15); editor.textColor = .textColor; editor.drawsBackground = false
        editor.setAccessibilityLabel("Project note editor")
        editor.setAccessibilityIdentifier("workspace-scratchpad")
        editor.delegate = session; editor.session = session
        scroll.documentView = editor
        updateNSView(scroll, context: context)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        session.onChange = onChange; session.onError = onError; session.onEndEditing = onEndEditing
        if let editor = scroll.documentView as? RichNoteTextView { session.load(note, into: editor) }
    }
    static func dismantleNSView(_ nsView: NSScrollView, coordinator: ()) {
        // Dismantling occurs while SwiftUI invalidates its graph. Publishing
        // autosave state synchronously here causes an exclusivity crash.
        guard let editor = nsView.documentView as? RichNoteTextView, let session = editor.session else { return }
        let finish = session.textView === editor ? session.onEndEditing : nil
        editor.delegate = nil; editor.session = nil
        session.detach(from: editor)
        DispatchQueue.main.async { finish?() }
    }
}

@MainActor private final class RichNotePreviewTextView: NSTextView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A text view's intrinsic document height can exceed the card's proposal.
/// Keep that document in a fixed viewport, always showing its first line.
@MainActor private final class RichNotePreviewScrollView: NSScrollView {
    var loadedText: String?
    var loadedData: Data?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        if contentView.bounds.origin != .zero {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }
    }
}

@MainActor struct RichNotePreview: NSViewRepresentable {
    let note: WorkspaceScratchpad
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = RichNotePreviewScrollView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = false; scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        let view = RichNotePreviewTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 104))
        view.isEditable = false; view.isSelectable = false; view.drawsBackground = false
        view.textContainerInset = .zero; view.isHorizontallyResizable = false; view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        view.setAccessibilityElement(false)
        scroll.setAccessibilityElement(false)
        scroll.documentView = view
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let viewport = scroll as? RichNotePreviewScrollView,
              let view = scroll.documentView as? NSTextView else { return }
        guard viewport.loadedText != note.text || viewport.loadedData != note.richTextRTFD else { return }
        viewport.loadedText = note.text; viewport.loadedData = note.richTextRTFD
        let document = NSMutableAttributedString(attributedString: RichNoteDocument.decode(note.richTextRTFD, fallback: note.text))
        let range = NSRange(location: 0, length: document.length)
        document.enumerateAttribute(.attachment, in: range) { value, _, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            // RTFD reloads native attachment cells with zero bounds. AppKit then
            // lays out the cell's image size, so resize the decoded image only;
            // the embedded file wrapper and saved document stay untouched.
            if let cell = attachment.attachmentCell as? NSTextAttachmentCell,
               let image = cell.image, image.size.width > 220,
               let resized = image.copy() as? NSImage {
                resized.size = NSSize(width: 220, height: image.size.height * 220 / image.size.width)
                cell.image = resized
                attachment.bounds = NSRect(origin: .zero, size: resized.size)
            } else if attachment.bounds.width > 220 {
                attachment.bounds.size = NSSize(width: 220, height: attachment.bounds.height * 220 / attachment.bounds.width)
            }
        }
        view.textStorage?.setAttributedString(document)
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
