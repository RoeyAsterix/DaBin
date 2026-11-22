import AppKit
import SwiftUI

enum AIWorkDownloadError: LocalizedError {
    case unavailableSavedFile, unavailableCurrentFile, fileAlreadyExists

    var errorDescription: String? {
        switch self {
        case .unavailableSavedFile:
            return AIWorkFileRetention.unavailable.detail
        case .unavailableCurrentFile:
            return "The file recorded for this exchange is unavailable. Check its location in the Codex project."
        case .fileAlreadyExists:
            return "A file already has this name. Choose a new name for the downloaded copy."
        }
    }
}

enum AIWorkDownloadSource: Sendable {
    case saved(URL, expected: OriginalVerification)
    case current(AIWorkMetadata, selection: URL)

    var isCurrentFile: Bool {
        if case .current = self { return true }
        return false
    }

    func checkCurrentSelection() throws {
        guard case .current(let work, let selection) = self else { return }
        guard let source = CodexCurrentFile.resolve(work, in: work.workspace),
              CodexCurrentFile.acceptsSelection(selection, for: source),
              (try? OriginalFileStorage.validateRegularFile(selection)) != nil else {
            throw AIWorkDownloadError.unavailableCurrentFile
        }
    }

    func writeCopy(filename: String, to destination: URL) throws {
        try Task.checkCancellation()
        try checkCurrentSelection()
        let files = FileManager.default
        // The Save panel grants the selected file. Use its volume's replacement
        // directory to verify a private copy before publishing it atomically.
        let publication = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: publication) }
        let snapshot: OutgoingFileSnapshot
        switch self {
        case .saved(let source, let expected):
            do {
                snapshot = try OutgoingFileSnapshot.prepare(source: source, filename: filename,
                                                            stagingRoot: publication, expected: expected)
            } catch {
                throw AIWorkDownloadError.unavailableSavedFile
            }
        case .current(_, let selection):
            // Read via the selected URL so the user-granted sandbox access
            // stays attached to the file throughout the copy.
            snapshot = try OutgoingFileSnapshot.prepare(source: selection, filename: filename, stagingRoot: publication)
        }
        try Task.checkCancellation()
        do {
            try files.moveItem(at: snapshot.url, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw AIWorkDownloadError.fileAlreadyExists
        }
    }
}

@MainActor
struct AIWorkDownloadButton: View {
    let state: AppState
    @ObservedObject var capture: Capture
    @State private var downloading = false

    var body: some View {
        if let work = capture.aiWork, work.source == "Codex", work.path != nil {
            let retention = AIWorkFileRetention(capture: capture)
            let currentFile = retention == .referenceOnly && work.isCodexDeliverable
                ? CodexCurrentFile.recordedURL(work) : nil
            let title = currentFile == nil ? "Download file" : "Download current file…"
            let detail = currentFile != nil ? "Save a copy of the current file in the Codex project."
                : retention.hasSavedCopy ? "Save a verified copy of the file from this exchange." : retention.detail
            Button {
                download(work, retention: retention, currentFile: currentFile)
            } label: {
                Label(title, systemImage: "arrow.down.to.line")
            }
            .disabled(downloading || (!retention.hasSavedCopy && currentFile == nil))
            .accessibilityLabel(title)
            .accessibilityHint(detail)
            .accessibilityIdentifier("ai-download-file-" + capture.id.uuidString)
            .buddyHelp(downloading ? "Preparing download…" : detail)
        }
    }

    private func download(_ work: AIWorkMetadata, retention: AIWorkFileRetention, currentFile: URL?) {
        guard !downloading, isCurrent(work) else { return }
        downloading = true
        Task { @MainActor in
            defer { downloading = false }
            do {
                if let expected = retention.expectedVerification {
                    guard let source = state.store.managedURL(for: capture), let filename = capture.originalFilename else {
                        throw AIWorkDownloadError.unavailableSavedFile
                    }
                    try await save(.saved(source, expected: expected), filename: filename, work: work)
                } else if let currentFile {
                    guard let selected = await selectCurrentFile(work, recorded: currentFile) else { return }
                    let access = selected.startAccessingSecurityScopedResource()
                    defer { if access { selected.stopAccessingSecurityScopedResource() } }
                    let source = AIWorkDownloadSource.current(work, selection: selected)
                    try await Task.detached(priority: .userInitiated) { try source.checkCurrentSelection() }.value
                    try await save(source, filename: currentFile.lastPathComponent, work: work)
                }
            } catch is CancellationError { }
            catch { state.reportFailure(error.localizedDescription) }
        }
    }

    private func selectCurrentFile(_ work: AIWorkMetadata, recorded: URL) async -> URL? {
        if state.aiWorkSync.canReadOriginalChat(work),
           let accessible = await Task.detached(priority: .userInitiated, operation: {
               guard let source = CodexCurrentFile.resolve(work, in: work.workspace),
                     FileManager.default.isReadableFile(atPath: source.path) else { return nil as URL? }
               return source
           }).value, state.aiWorkSync.canReadOriginalChat(work) {
            return accessible
        }
        guard isCurrent(work) else { return nil }
        let panel = NSOpenPanel()
        panel.title = "Choose the current Codex file"
        panel.prompt = "Choose file"
        panel.message = "Choose the recorded project file at " + recorded.path
        panel.directoryURL = recorded.deletingLastPathComponent()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return await selection(from: panel)
    }

    private func save(_ source: AIWorkDownloadSource, filename: String, work: AIWorkMetadata) async throws {
        guard isCurrent(work) else { return }
        let name = try OutgoingFileSnapshot.exportFilename(filename)
        let panel = NSSavePanel()
        panel.title = source.isCurrentFile ? "Download current Codex file" : "Download saved file"
        panel.prompt = "Save copy"
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if source.isCurrentFile { panel.message = "The current project file may have changed since this exchange." }
        guard let destination = await selection(from: panel), isCurrent(work) else { return }
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let writer = Task.detached(priority: .userInitiated) {
            try source.writeCopy(filename: name, to: destination)
        }
        try await withTaskCancellationHandler(operation: { try await writer.value }, onCancel: { writer.cancel() })
        state.status = AppStatusMessage(text: "File saved to \(destination.lastPathComponent).", severity: .success)
    }

    private func selection(from panel: NSSavePanel) async -> URL? {
        await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { result in
                continuation.resume(returning: result == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow, window.attachedSheet == nil {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else {
                panel.begin(completionHandler: finish)
            }
        }
    }

    private func isCurrent(_ work: AIWorkMetadata) -> Bool {
        state.store.currentCapture(id: capture.id)?.aiWork?.matchesReceipt(work) == true
    }
}
