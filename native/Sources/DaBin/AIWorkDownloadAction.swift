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
        do {
            try ExportPublication.publish(to: destination) { publication in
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
                    // Keep the selected URL's sandbox access attached to the read.
                    snapshot = try OutgoingFileSnapshot.prepare(source: selection, filename: filename,
                                                                stagingRoot: publication)
                }
                return snapshot.url
            }
        } catch ShelfExportError.existingDestination {
            throw AIWorkDownloadError.fileAlreadyExists
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw AIWorkDownloadError.fileAlreadyExists
        }
    }
}

/// The source link remains useful when the export contains no historical file bytes.
/// A local path is a fallback only: selecting it never upgrades a reference to a saved version.
@MainActor
struct AIWorkOriginalAction: View {
    enum Presentation { case full, card }

    let state: AppState
    @ObservedObject var capture: Capture
    var presentation: Presentation = .full
    @Environment(\.openURL) private var openURL

    /// Mark explicit source-link copies so Auto Capture cannot create a duplicate
    /// card after the user switches to another app. Tests use a private board.
    @discardableResult
    static func copyOriginalLink(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        AppClipboard.writeObjects([url as NSURL], to: pasteboard)
    }

    var body: some View {
        if let work = capture.aiWork {
            if let url = work.originalSourceURL {
                Button {
                    openURL(url) { accepted in
                        if !accepted {
                            state.reportFailure("The original link could not be opened. Use Copy original link to open it in " + work.source + ".")
                        }
                    }
                } label: {
                    if presentation == .card {
                        Label {
                            Text(Self.shortSource(work.source))
                        } icon: {
                            Image(systemName: "arrow.up.forward.square")
                        }
                    } else {
                        Label("Open original", systemImage: "arrow.up.forward.square")
                    }
                }
                .accessibilityLabel(presentation == .card ? "Open in " + work.source : "Open original")
                .accessibilityIdentifier("ai-original-file-" + capture.id.uuidString)
                .accessibilityHint(work.source == "Figma Make" ? "Open the original file in Figma Make." : "Open the original conversation in " + work.source + ".")
                .buddyHelp(work.source == "Figma Make" ? "Open the original Figma Make file." : "Open the conversation that produced this file in " + work.source + ".")
                .contextMenu {
                    Button("Copy original link") {
                        if !Self.copyOriginalLink(url) {
                            state.reportFailure("The original link could not be copied. Please try again.")
                        }
                    }
                    CodexCurrentFileAction(state: state, capture: capture)
                }
            } else if CodexCurrentFile.recordedURL(work) != nil {
                CodexCurrentFileAction(state: state, capture: capture, title: presentation == .card ? "Find file" : "Open original",
                    identifier: "ai-original-file-" + capture.id.uuidString)
                .accessibilityLabel(presentation == .card ? "Find current file" : "Open original")
                .buddyHelp("Open or locate the current file in its original project folder. It may have changed since this exchange.")
            }
        }
    }

    static func shortSource(_ source: String) -> String {
        switch source {
        case "Figma Make": return "Figma"
        case "Claude Chat": return "Claude"
        default: return source
        }
    }
}

enum AIWorkDownloadAvailability: Equatable {
    case saved, current(URL), unavailable

    @MainActor init(capture: Capture) {
        let retention = AIWorkFileRetention(capture: capture)
        if retention.hasSavedCopy {
            self = .saved
        } else if let work = capture.aiWork, work.isCodexDeliverable,
                  let recorded = CodexCurrentFile.recordedURL(work) {
            self = .current(recorded)
        } else {
            self = .unavailable
        }
    }

    var currentFile: URL? {
        if case .current(let url) = self { return url }
        return nil
    }
}

@MainActor
struct AIWorkDownloadButton: View {
    let state: AppState
    @ObservedObject var capture: Capture
    var showsShortTitle = false
    @State private var downloading = false

    var body: some View {
        if let work = capture.aiWork, work.path != nil {
            let retention = AIWorkFileRetention(capture: capture)
            let availability = AIWorkDownloadAvailability(capture: capture)
            let currentFile = availability.currentFile
            let title = currentFile == nil ? (showsShortTitle ? "Download" : "Download file")
                : (showsShortTitle ? "Current file…" : "Download current file…")
            let detail = currentFile != nil ? "Save a copy of the current file in the Codex project."
                : retention.hasSavedCopy ? "Save a verified copy of the file from this exchange." : retention.detail
            Button {
                download(work, retention: retention, currentFile: currentFile)
            } label: {
                Label(title, systemImage: "arrow.down.to.line")
            }
            .disabled(downloading || availability == .unavailable)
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

/// A visible drag handle uses the same verified archive revision as Download.
@MainActor
struct AIWorkFileDragHandle: View {
    @Environment(\.workspaceZoom) private var zoom
    let state: AppState
    @ObservedObject var capture: Capture
    var compact = false
    @Environment(\.daBinAccent) private var accent

    var body: some View {
        if AIWorkFileRetention(capture: capture).hasSavedCopy {
            Label("Drag", systemImage: "line.3.horizontal")
                .labelStyle(CardActionLabelStyle(iconOnly: compact))
                .font(.system(size: zoom.fontSize(12, maximum: 15), weight: .medium))
                .padding(.horizontal, compact ? 0 : 10)
                .padding(.vertical, compact ? 0 : 6)
                .frame(minWidth: 32, minHeight: 32)
                .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line, lineWidth: 0.6).allowsHitTesting(false) }
                .contentShape(Rectangle()).fixedSize()
                .nativeContentDrag(identity: capture.id, label: capture.originalFilename ?? capture.title, items: {
                    try ExplorerTransfer.savedAIFileDrag(for: capture, store: state.store)
                }, onError: { state.reportFailure($0.localizedDescription) })
                .accessibilityLabel("Drag saved file")
                .accessibilityIdentifier("ai-drag-file-" + capture.id.uuidString)
                .buddyHelp("Drag this saved file into another app")
        }
    }
}
