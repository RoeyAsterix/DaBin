import SwiftUI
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

/// All saved capture cards share this control, including cards on the shelf.
@MainActor
struct ShelfPinButton: View {
    let state: AppState
    @ObservedObject var workspace: WorkspaceStore
    let captures: [Capture]
    var groupID: String? = nil
    @Environment(\.daBinAccent) private var accent

    var body: some View {
        let pinned = !captures.isEmpty && captures.allSatisfy { workspace.shelfCaptureIDs.contains($0.id) }
        let action = pinned ? "Remove from shelf" : "Pin to shelf"
        let identifier = groupID ?? captures.first?.id.uuidString ?? "empty"
        Button {
            do {
                try workspace.setOnShelf(captures.map(\.id), included: !pinned)
            } catch {
                state.reportFailure(error.localizedDescription)
            }
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 32)
                .background(pinned ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(pinned ? accent : Palette.muted)
        .disabled(captures.isEmpty || state.isArchiveOperationRunning || state.removingCaptureID != nil)
        .accessibilityLabel(captures.count == 1 ? action : "\(action), \(captures.count) items")
        .accessibilityValue(pinned ? "On shelf" : "Off shelf")
        .accessibilityIdentifier("shelf-pin-" + identifier)
        .buddyHelp(action)
    }
}
