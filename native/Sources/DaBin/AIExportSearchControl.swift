import AppKit
import SwiftUI

@MainActor
enum AIExportFolderPanel {
    static func present(_ panel: NSOpenPanel) async -> Bool {
        panel.canCreateDirectories = false
        return await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { continuation.resume(returning: $0 == .OK) }
            if let window = NSApp.keyWindow?.attachedSheet ?? NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else { panel.begin(completionHandler: finish) }
        }
    }

    static func select(title: String, message: String, prompt: String, suggestion: URL? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let suggestion { panel.directoryURL = suggestion }
        return await present(panel) ? panel.url : nil
    }
}

@MainActor
struct AIExportSearchControl: View {
    let found: ([AIExportFolderSuggestion]) -> Void
    @State private var searching = false
    @State private var message: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                searchTask = Task { await find() }
            } label: { Label(searching ? "Finding folders…" : "Find export folders…", systemImage: "magnifyingglass") }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .disabled(searching)
            .accessibilityIdentifier("ai-tools-find-export-folders")
            if let message { Text(message).daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true) }
        }.onDisappear { searchTask?.cancel() }
    }

    private func find() async {
        guard !searching else { return }
        searching = true
        defer { searching = false }
        guard let root = await AIExportFolderPanel.select(title: "Find AI export folders",
            message: "Choose where you keep downloads or exports. DaBin checks file and folder names up to two levels inside. You’ll choose which folders to connect.",
            prompt: "Find folders") else { return }
        defer { root.stopAccessingSecurityScopedResource() }
        do {
            try Task.checkCancellation()
            let result = try await AIToolExportDiscovery.search(root)
            try Task.checkCancellation()
            let count = result.suggestions.count
            found(result.suggestions)
            let summary: String
            switch count {
            case 0: summary = "No recognizable exports found."
            case 1: summary = "One export folder found. Review it in the tool below."
            default: summary = "\(count) export folders found. Review the suggestions below."
            }
            message = result.truncated ? summary + " Choose a smaller folder to check more files." : summary
        } catch is CancellationError { return }
        catch { message = error.localizedDescription }
    }
}
