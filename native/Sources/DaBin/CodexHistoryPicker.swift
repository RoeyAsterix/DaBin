import AppKit

/// Discovery supplies a location hint. Only the directory returned by the macOS
/// panel may open a preview; the import pane persists access when the user saves.
@MainActor
struct CodexHistoryPicker {
    enum Purpose { case connect, reconnect, preview }

    var present: @MainActor (URL?, Purpose) async -> URL? = presentPanel
    var resolve: @MainActor (URL) async throws -> URL = resolveSelection

    func choose(suggested: URL?, purpose: Purpose) async throws -> URL? {
        let location: URL?
        if let suggested {
            location = suggested
        } else {
            location = await Task.detached(priority: .userInitiated) { CodexSessionFolder.defaultLocation() }.value
        }
        guard let selected = await present(location, purpose) else { return nil }
        return try await resolve(selected)
    }

    private static func resolveSelection(_ selected: URL) async throws -> URL {
        // Release the panel's temporary grant after deriving the narrow sessions URL.
        defer { selected.stopAccessingSecurityScopedResource() }
        return try await Task.detached(priority: .userInitiated) {
            try CodexSessionFolder.resolveSelection(selected)
        }.value
    }

    private static func presentPanel(suggested: URL?, purpose: Purpose) async -> URL? {
        let panel = NSOpenPanel()
        switch purpose {
        case .connect:
            panel.title = "Connect Codex history"
            panel.message = "Choose the Codex sessions folder to preview its projects and chats. Choose what to sync in the next step."
            panel.prompt = "Allow read access"
        case .reconnect:
            panel.title = "Reconnect Codex history"
            panel.message = "Choose the Codex sessions folder to use with your saved projects and chats."
            panel.prompt = "Use this folder"
        case .preview:
            panel.title = "Choose a Codex history folder"
            panel.message = "Choose the Codex home or sessions folder to preview its projects. Your connection changes when you save the import."
            panel.prompt = "Preview folder"
        }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = suggested
        return await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { result in
                continuation.resume(returning: result == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow?.attachedSheet ?? NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else { panel.begin(completionHandler: finish) }
        }
    }
}
