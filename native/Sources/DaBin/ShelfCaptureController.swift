import AppKit
import Combine

@MainActor
final class ShelfCaptureController: ObservableObject {
    @Published private(set) var isBusy = false
    private let state: AppState
    private let input: InputService

    init(state: AppState) {
        self.state = state
        input = state.shelfInput
        input.onBusy = { [weak self, weak state] in
            self?.isBusy = $0
            state?.objectWillChange.send()
        }
    }

    func paste(from pasteboard: NSPasteboard = .general) {
        guard !isBusy, !state.isArchiveOperationRunning else { return }
        let project = state.libraryProject
        input.receive(pasteboard, projectName: project, completion: { [self] captures, failures in finish(captures, failures: failures) })
    }

    func receive(_ providers: [NSItemProvider]) -> Bool {
        guard !isBusy, !state.isArchiveOperationRunning, !providers.isEmpty else { return false }
        let project = state.libraryProject
        input.receiveProviders(providers, projectName: project, completion: { [self] captures, failures in finish(captures, failures: failures) })
        return true
    }

    func chooseFiles() {
        guard !isBusy, !state.isArchiveOperationRunning else { return }
        let picker = NSOpenPanel()
        picker.title = "Add files to the shelf"
        picker.message = "DaBin keeps a local copy. Your original files stay where they are."
        picker.prompt = "Add to shelf"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        let urls = picker.urls
        let project = state.libraryProject
        let timestamp = Date()
        isBusy = true
        state.isShelfFileImporting = true
        Task { @MainActor in
            defer { isBusy = false; state.isShelfFileImporting = false }
            var captured: [Capture] = []
            var failures: [String] = []
            for url in urls {
                do { captured.append(try await state.store.importFile(url, at: timestamp, projectName: project)) }
                catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            finish(captured, failures: failures)
        }
    }

    private func finish(_ captures: [Capture], failures: [String]) {
        var errors = failures
        do {
            try state.workspace.setOnShelf(captures.map(\.id), included: true)
        } catch { errors.append("Items were captured, but couldn’t be added to this shelf: " + error.localizedDescription) }
        state.reportCaptureResult(captures, errors: errors)
        if errors.isEmpty, !captures.isEmpty {
            state.status = AppStatusMessage(text: "\(captures.count) \(captures.count == 1 ? "item" : "items") saved to your shelf.", severity: .success)
        }
    }
}
