import AppKit
import SwiftUI

@MainActor
struct AIToolExportFolderControls: View {
    let provider: AIToolProvider
    @ObservedObject var folders: AIToolExportFolders
    @ObservedObject var sync: AIWorkSyncController
    @ObservedObject var watch: AIExportWatchController
    let projects: [String]
    let preferredProject: String?
    let suggestions: [URL]
    var manualDestination: Binding<String?>? = nil
    @State private var busy = false
    @State private var status: String?
    @State private var problem: String?
    @State private var showingPreview = false
    @State private var preview = AIExportFileSelection(files: [])
    @State private var destination = ""
    @State private var suggestedFolder: URL?

    private var watchProject: String? { watch.project(for: provider) }
    private var importDestination: String? { destination.isEmpty ? nil : destination }
    private var validDestination: Bool { destination.isEmpty || projects.contains(destination) }
    private var manualProject: String? {
        if let manualDestination { return manualDestination.wrappedValue }
        return sync.selectedProject
    }
    private var suggestion: URL? {
        if let suggestedFolder, suggestions.contains(suggestedFolder) { return suggestedFolder }
        return suggestions.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let name = folders.name(for: provider) {
                Label(name, systemImage: "folder").daBinFont(12, weight: .medium)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityLabel("Linked folder: " + name)
                if let watchProject {
                    Label("Watching new and changed exports for " + watchProject, systemImage: "eye")
                        .daBinFont(12, weight: .medium).foregroundStyle(Palette.foreground)
                        .accessibilityIdentifier("ai-tool-watching-" + provider.rawValue)
                }
                if !showingPreview, !projects.isEmpty, let manualDestination {
                    DaBinChoiceMenu("Import to", heading: .fileProject, selection: manualDestination,
                                    values: [nil] + projects.map(Optional.some), symbol: "folder") { $0 ?? "Unfiled" }
                        .accessibilityIdentifier("ai-tool-import-destination-" + provider.rawValue)
                }
                BuddyActionFlow(spacing: 8) {
                    if !showingPreview {
                        Button("Preview exports") { loadPreview() }
                            .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                            .accessibilityIdentifier("ai-tool-preview-" + provider.rawValue)
                    }
                    Button("Choose files…") { chooseFiles() }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                        .disabled(showingPreview && !validDestination)
                        .accessibilityIdentifier("ai-tool-import-files-" + provider.rawValue)
                    if watchProject != nil {
                        Button("Stop watching") { perform { try watch.disable(provider) } }
                            .buttonStyle(DaBinActionButtonStyle(compact: true))
                            .accessibilityIdentifier("ai-tool-stop-watch-" + provider.rawValue)
                    }
                    Button(watchProject == nil ? "Change folder…" : "Replace watched folder…") { chooseFolder() }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                    Button("Disconnect") {
                        perform { try folders.disconnect(provider); clearPreview() }
                    }.buttonStyle(.link)
                        .accessibilityIdentifier("ai-tool-disconnect-" + provider.rawValue)
                }
                if showingPreview { review($preview) }
            } else {
                if let suggestion {
                    if suggestions.count > 1 {
                        DaBinChoiceMenu("Export folders found", heading: .fileProject,
                            selection: Binding(get: { self.suggestion ?? suggestion }, set: { suggestedFolder = $0 }),
                            values: suggestions, symbol: "folder") { ($0.path as NSString).abbreviatingWithTildeInPath }
                    } else {
                        Text("Export folder found").daBinFont(12, weight: .semibold)
                        Text(verbatim: (suggestion.path as NSString).abbreviatingWithTildeInPath)
                            .daBinFont(12).foregroundStyle(Palette.muted).lineLimit(2).truncationMode(.middle)
                    }
                }
                Button(suggestion == nil ? "Connect export folder…" : "Review export folder…") { chooseFolder() }
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .accessibilityIdentifier("ai-tool-connect-folder-" + provider.rawValue)
                if suggestion != nil {
                    Label("Approve folder access once, then choose what to import or watch.", systemImage: "lock.shield")
                        .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let status { Text(status).daBinFont(12).foregroundStyle(Palette.muted) }
            if let warning = problem ?? watch.issue(for: provider) {
                Label(warning, systemImage: "exclamationmark.circle")
                    .daBinFont(12).foregroundStyle(Palette.task).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(busy)
    }

    private func review(_ selection: Binding<AIExportFileSelection>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Folder preview").daBinFont(13, weight: .semibold)
                Spacer()
                Button { loadPreview() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .accessibilityLabel("Refresh export files").help("Refresh export files")
                    .accessibilityIdentifier("ai-tool-refresh-preview-" + provider.rawValue)
                Button("Close preview") { clearPreview() }.buttonStyle(.link)
                    .accessibilityIdentifier("ai-tool-close-preview-" + provider.rawValue)
            }
            if projects.isEmpty {
                Label("Import to Unfiled", systemImage: "tray").daBinFont(12)
            } else {
                DaBinChoiceMenu("Destination", heading: .fileProject, selection: $destination,
                                values: [""] + projects, symbol: "folder") { $0.isEmpty ? "Unfiled" : $0 }
                    .accessibilityIdentifier("ai-tool-watch-project-" + provider.rawValue)
            }
            AIExportFileSelectionView(selection: selection, providerID: provider.rawValue)
            let names = selection.wrappedValue.selectedMatches
            BuddyActionFlow(spacing: 8) {
                if !selection.wrappedValue.files.isEmpty {
                    Button(names.isEmpty ? "Import once" : "Import selected (\(names.count))") {
                        guard validDestination else { return }
                        let project = importDestination
                        perform { try await importPreview(names, into: project) }
                    }
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(names.isEmpty || !validDestination)
                    .accessibilityIdentifier("ai-tool-import-once-" + provider.rawValue)
                }
                if let project = importDestination, validDestination, project != watchProject {
                    Button(watchProject == nil ? "Watch new files" : "Switch watch to " + project) {
                        perform { try await watch.enable(provider, project: project) }
                    }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("ai-tool-watch-" + provider.rawValue)
                }
            }
            if !validDestination {
                Text("Choose a new destination to import these files.").daBinFont(12).foregroundStyle(Palette.muted)
            } else if watchProject == nil {
                let hint: String = if projects.isEmpty { "Create a project to watch future exports." }
                    else if destination.isEmpty { "Choose a project to watch future exports." }
                    else { "Watching saves all new and changed eligible exports in this folder, including files not selected above." }
                Text(hint).daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            } else if let watchProject, let project = importDestination, project != watchProject {
                Text("Switching sends future exports to " + project + " and stops the watch for " + watchProject + ".")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9).background(Palette.soft, in: RoundedRectangle(cornerRadius: 8))
    }

    private func importPreview(_ names: [String], into project: String?) async throws {
        var completed: [String] = []
        var saved = 0
        defer {
            preview.finishedImport(completed)
            let duplicates = completed.count - saved
            var summaries: [String] = []
            if saved > 0 { summaries.append("Saved \(saved) in " + (project ?? "Unfiled") + ".") }
            if duplicates > 0 { summaries.append("\(duplicates) already saved in " + (project ?? "Unfiled") + ".") }
            status = summaries.isEmpty ? nil : summaries.joined(separator: " ")
        }
        _ = try await watch.importOnce(names, from: provider, project: project) { name, imported in
            completed.append(name)
            if imported { saved += 1 }
        }
    }

    private func clearPreview() {
        showingPreview = false
        preview = AIExportFileSelection(files: [])
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        status = nil
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() } catch { problem = error.localizedDescription }
        }
    }

    private func loadPreview() { perform { try await refreshPreview() } }

    private func refreshPreview() async throws {
        let link = folders.id(for: provider)
        let files = try await watch.preview(provider)
        guard link != nil, link == folders.id(for: provider) else { return }
        if showingPreview {
            preview.refresh(files)
            return
        }
        let initialProject: String?
        if let watchProject { initialProject = watchProject }
        else if let manualDestination { initialProject = manualDestination.wrappedValue }
        else { initialProject = [preferredProject, sync.selectedProject].compactMap { $0 }.first(where: projects.contains) }
        destination = initialProject ?? ""
        preview = AIExportFileSelection(files: files)
        showingPreview = true
    }

    private func chooseFolder() {
        perform {
            let message = watchProject.map {
                "Choosing a folder replaces this tool’s current connection and stops watching for " + $0 +
                ". Review the new folder to start a watch."
            } ?? "Choose one dedicated export folder for " + provider.title + ". You decide what to import or watch."
            guard let selected = await AIExportFolderPanel.select(title: "Connect an export folder for " + provider.title,
                message: message,
                prompt: "Review folder", suggestion: suggestion) else { return }
            defer { selected.stopAccessingSecurityScopedResource() }
            try watch.validateFolder(selected)
            try folders.connect(selected, to: provider)
            clearPreview()
            try await refreshPreview()
        }
    }

    private func chooseFiles() {
        // Outside the preview, the visible manual-import dropdown owns this route,
        // including its explicit Unfiled choice.
        guard !showingPreview || validDestination else { return }
        let project = showingPreview ? importDestination : manualProject
        let link = folders.id(for: provider)
        perform {
            try await sync.withSelectedWorkImport {
                try await importSelection(link: link, destination: project)
            }
        }
    }

    private func importSelection(link: UUID?, destination: String?) async throws {
        let urls: [URL] = try await folders.withFolder(for: provider) { folder in
            let panel = NSOpenPanel()
            panel.title = "Import " + provider.title + " exports"
            panel.message = "Choose files inside the linked folder to copy into " + (destination ?? "Unfiled") + "."
            panel.prompt = "Import selected files"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.directoryURL = folder
            return await AIExportFolderPanel.present(panel) ? panel.urls : []
        }
        defer { urls.forEach { $0.stopAccessingSecurityScopedResource() } }
        guard !urls.isEmpty else { return }
        guard folders.id(for: provider) == link else {
            throw CaptureStoreError.invalidOriginal("The linked folder changed. Choose your files again.")
        }
        let result = try await sync.importExportFiles(urls, from: provider, project: destination)
        if result.saved > 0 {
            let count = result.saved == 1 ? "1 file" : "\(result.saved) files"
            status = "Saved " + count + " in " + (destination ?? "Unfiled") + "."
        }
        if result.alreadySaved > 0 {
            let existing = result.alreadySaved == 1 ? "1 file was already saved." : "\(result.alreadySaved) files were already saved."
            status = [status, existing].compactMap { $0 }.joined(separator: " ")
        }
        if let first = result.failures.first {
            problem = result.failures.count == 1 ? first : "\(result.failures.count) files could not be imported. " + first
        }
        if let interruption = result.interruption { problem = [problem, interruption].compactMap { $0 }.joined(separator: " ") }
    }
}
