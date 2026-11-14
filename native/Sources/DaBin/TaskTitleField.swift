import AppKit
import SwiftUI

/// AppKit owns both wrapping and the field editor. A finite preferred width and
/// intrinsic height keep the complete task text readable without an inner scroller;
/// editing still uses the native field editor with its undo/IME/selection state.
@MainActor
struct CaptureTitleField: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    let fontSize: CGFloat
    @Binding var isFocused: Bool
    var placeholder = "Task title"
    var mode: Mode = .task

    enum Mode {
        case task
        case caption(submit: () -> Bool, cancel: () -> Void)

        var isCaption: Bool {
            if case .caption = self { return true }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> CaptureTaskTitleTextField {
        let field = CaptureTaskTitleTextField()
        field.isEditable = true; field.isSelectable = true
        field.isBordered = false; field.isBezeled = false; field.drawsBackground = false
        field.focusRingType = .none; field.usesSingleLineMode = mode.isCaption
        field.maximumNumberOfLines = mode.isCaption ? 1 : 0
        field.cell?.wraps = !mode.isCaption; field.cell?.isScrollable = mode.isCaption
        field.cell?.lineBreakMode = mode.isCaption ? .byTruncatingTail : .byWordWrapping
        field.cell?.truncatesLastVisibleLine = false
        field.placeholderString = placeholder
        let identifier = mode.isCaption ? "caption-title-input" : "detail-title"
        field.identifier = NSUserInterfaceItemIdentifier(identifier)
        field.setAccessibilityElement(true); field.setAccessibilityRole(.textField)
        field.setAccessibilityIdentifier(identifier)
        field.setAccessibilityLabel(mode.isCaption ? "Caption title" : "Task title")
        field.delegate = context.coordinator
        field.onWindowChanged = { [weak field, weak coordinator = context.coordinator] in
            guard let field else { return }; coordinator?.applyFocus(to: field)
        }
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        updateNSView(field, context: context)
        return field
    }

    func updateNSView(_ field: CaptureTaskTitleTextField, context: Context) {
        context.coordinator.parent = self
        let editor = field.currentEditor() as? NSTextView
        if editor?.hasMarkedText() != true, field.stringValue != text, editor?.string != text {
            let selection = editor?.selectedRange()
            field.stringValue = text
            if let editor, let selection {
                let count = (text as NSString).length, start = min(selection.location, count)
                editor.setSelectedRange(NSRange(location: start, length: min(selection.length, count - start)))
            }
        }
        let system = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let font = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? system
        if field.font != font {
            if let editor, field.window?.firstResponder === editor {
                // Updating NSControl.font may end field editing. Update the
                // public cell while the native editor owns input instead, and
                // keep its selection when typography changes during resize.
                if !editor.hasMarkedText() {
                    let selections = editor.selectedRanges
                    field.cell?.font = font; editor.font = font
                    let count = (editor.string as NSString).length
                    editor.selectedRanges = selections.map { value in
                        let range = value.rangeValue, start = min(count, range.location)
                        return NSValue(range: NSRange(location: start, length: min(range.length, count - start)))
                    }
                    field.invalidateIntrinsicContentSize()
                }
            } else { field.font = font }
        }
        field.textColor = NSColor(Palette.foreground)
        field.placeholderString = placeholder
        if field.isEnabled != isEnabled { field.isEnabled = isEnabled }
        field.setAccessibilityHelp(text)
        context.coordinator.applyFocus(to: field)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: CaptureTaskTitleTextField,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        if abs(field.preferredMaxLayoutWidth - width) > 0.25 { field.preferredMaxLayoutWidth = width }
        let font = field.font ?? .systemFont(ofSize: fontSize, weight: .semibold)
        let line = ceil(NSLayoutManager().defaultLineHeight(for: font))
        if mode.isCaption { return CGSize(width: width, height: line + 4) }
        let measured = field.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
        // The page, rather than the editor, owns scrolling for long task text.
        return CGSize(width: width, height: max(line + 4, ceil(measured.height)))
    }

    static func dismantleNSView(_ field: CaptureTaskTitleTextField, coordinator: Coordinator) {
        field.onWindowChanged = nil; field.delegate = nil
        if let window = field.window, let editor = field.currentEditor(), window.firstResponder === editor {
            window.makeFirstResponder(nil)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CaptureTitleField
        private var focusRevision = 0
        private var previousFocusIntent: Bool?
        private var pendingFocusClear = false
        init(parent: CaptureTitleField) { self.parent = parent }

        func applyFocus(to field: NSTextField) {
            // A false binding records no programmatic focus request. Native
            // click/Tab focus can precede the delegate's first text edit, so
            // replaying an unchanged false value would cancel user input.
            if previousFocusIntent == true && !parent.isFocused { pendingFocusClear = true }
            if parent.isFocused { pendingFocusClear = false }
            previousFocusIntent = parent.isFocused
            focusRevision += 1; let revision = focusRevision
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.focusRevision == revision, let window = field.window else { return }
                let owned = field.currentEditor().map { window.firstResponder === $0 } ?? (window.firstResponder === field)
                if self.parent.isEnabled && self.parent.isFocused {
                    self.pendingFocusClear = false
                    if !owned { window.makeFirstResponder(field) }
                } else if owned && (!self.parent.isEnabled || self.pendingFocusClear) {
                    self.pendingFocusClear = false; window.makeFirstResponder(nil)
                } else if !owned { self.pendingFocusClear = false }
            }
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.isFocused = true
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let value = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            if parent.text != value { parent.text = value }
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTextField, parent.text != field.stringValue { parent.text = field.stringValue }
            parent.isFocused = false
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if case let .caption(submit, cancel) = parent.mode {
                guard !textView.hasMarkedText() else { return false }
                switch commandSelector {
                case #selector(NSResponder.insertNewline(_:)):
                    if parent.text != textView.string { parent.text = textView.string }
                    guard submit() else { return true }
                case #selector(NSResponder.cancelOperation(_:)):
                    cancel()
                default:
                    return false
                }
                // End editing with the saved value, including any trimming or
                // cancellation, so AppKit cannot write the old buffer back.
                let savedValue = parent.text
                textView.string = savedValue
                control.stringValue = savedValue
                parent.isFocused = false
                control.window?.makeFirstResponder(nil)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return false
        }
    }
}

@MainActor
final class CaptureTaskTitleTextField: NSTextField {
    // This borderless representable measures its whole view. Standard field
    // alignment adds two points on each side, making SwiftUI's proposed width
    // disagree with the native frame and repeatedly changing wrapping width.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    var onWindowChanged: (() -> Void)?
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); onWindowChanged?() }
    override func layout() {
        super.layout()
        if bounds.width > 0, abs(preferredMaxLayoutWidth - bounds.width) > 0.25 {
            preferredMaxLayoutWidth = bounds.width
        }
    }
}

