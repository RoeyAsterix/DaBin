import AppKit

/// Identifies DaBin's own copy actions without changing their readable content.
/// A private marker prevents Auto Capture from saving a second copy while
/// leaving other clipboard tools free to retain the user's explicit Copy.
/// Concealed/Transient markers would incorrectly hide it from those tools too.
@MainActor
enum AppClipboard {
    static let originType = NSPasteboard.PasteboardType("com.dabin.mac.clipboard-origin")

    @discardableResult
    static func writeString(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return false }
        return markOrigin(on: pasteboard)
    }

    @discardableResult
    static func writeObjects(_ objects: [NSPasteboardWriting], to pasteboard: NSPasteboard = .general) -> Bool {
        guard !objects.isEmpty else { return false }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(objects) else { return false }
        return markOrigin(on: pasteboard)
    }

    /// Inspect advertised metadata only. In particular, do not materialize
    /// promised files, URL grants or other lazy payloads merely to reject them.
    static func isFromDaBin(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.types?.contains(originType) == true { return true }
        return (pasteboard.pasteboardItems ?? []).contains { $0.types.contains(originType) }
    }

    private static func markOrigin(on pasteboard: NSPasteboard) -> Bool {
        // Append to the completed native write rather than rebuilding items;
        // that preserves item order, rich text and App Sandbox URL transfers.
        pasteboard.addTypes([originType], owner: nil)
        return pasteboard.setData(Data(), forType: originType)
    }
}
