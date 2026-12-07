import AppKit
import SwiftUI

/// A folder grant is the only connection credential. The companion remains
/// responsible for bringing tablet changes to this Mac.
@MainActor
struct ReMarkableSettingsSection: View {
    @ObservedObject var sync: ReMarkableSyncController
    @ObservedObject var workspace: WorkspaceStore
    var projectNames: [String] = []
    var showNotes: (() -> Void)? = nil
    @State private var choosingFolder = false
    @State private var pickerError: String?
    @State private var showingSyncDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("reMarkable notebooks", systemImage: "book.closed")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text("Bring your notebooks into DaBin. View pages, keep them with a project, or turn a note into a task.")
                .font(.system(size: 13)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)

            projectPicker

            if sync.isConnected {
                connectionDetails
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { connectedActions }
                    VStack(alignment: .leading, spacing: 10) { connectedActions }
                }
            } else {
                Button { chooseFolder() } label: {
                    Label("Connect local folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .disabled(choosingFolder || sync.isSyncing)
                .accessibilityIdentifier("remarkable-connect")
                Text("Choose the companion’s local data folder, or a folder of exported PDFs. Open the reMarkable companion first and let your notebooks finish syncing.")
                    .font(.caption).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let message = pickerError ?? sync.error {
                VStack(alignment: .leading, spacing: 8) {
                    Label(String(message.split(separator: "\n", maxSplits: 1).first ?? Substring(message)),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Palette.task)
                        .lineLimit(3).truncationMode(.tail)
                    DisclosureGroup("Sync details", isExpanded: $showingSyncDetails) {
                        ScrollView {
                            Text(message).font(.caption).foregroundStyle(Palette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .frame(height: 160)
                        .accessibilityIdentifier("remarkable-error-scroll")
                    }
                    .font(.caption)
                    .accessibilityIdentifier("remarkable-error-details")
                }
                .accessibilityIdentifier("remarkable-error")
            }
            Divider()
            Text("One-way, on this Mac. DaBin reads the folder you choose and keeps its own copies. Disconnecting keeps saved notes. The companion’s normal tablet sync uses reMarkable’s cloud.")
                .font(.caption).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remarkable-settings")
    }

    private var connectionDetails: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if sync.isSyncing {
                    ProgressView().controlSize(.small).accessibilityLabel("Syncing reMarkable notes")
                } else {
                    Image(systemName: sync.error == nil ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(sync.error == nil ? Palette.muted : Palette.task)
                        .accessibilityHidden(true)
                }
                Text(sync.status).font(.system(size: 13, weight: .medium))
                    .lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("remarkable-status")
            }
            if let url = sync.folderURL {
                Text(url.lastPathComponent).font(.caption).foregroundStyle(Palette.muted)
                    .lineLimit(1).truncationMode(.middle)
                    .buddyHelp(url.path)
            }
            if let date = sync.lastSyncedAt {
                Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("remarkable-last-sync")
            }
            if let showNotes {
                Button("View notes", action: showNotes)
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .disabled(sync.importedCount == 0)
                    .accessibilityIdentifier("remarkable-view-notes")
            }
        }
    }

    private var projectPicker: some View {
        VStack(alignment: .leading, spacing: 5) {
            DaBinChoiceMenu("New notes go to", heading: .fileProject, selection: $sync.selectedProject,
                            values: projectChoices) { $0 ?? "Unfiled" }
            .accessibilityIdentifier("remarkable-project")
            Text("Existing notes keep the project you choose in DaBin.")
                .font(.caption).foregroundStyle(Palette.muted)
        }
    }

    private var projectChoices: [String?] {
        var choices: [String?] = [nil] + availableProjects.map(Optional.some)
        if let selected = sync.selectedProject, !choices.contains(selected) { choices.append(selected) }
        return choices
    }

    private var availableProjects: [String] { projectNames.isEmpty ? workspace.projectNames : projectNames }

    @ViewBuilder private var connectedActions: some View {
        Button { sync.syncNow() } label: {
            Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
        }
        .buttonStyle(DaBinActionButtonStyle(compact: true))
        .disabled(sync.isSyncing || choosingFolder)
        .accessibilityIdentifier("remarkable-sync-now")
        Button("Change folder…") { chooseFolder() }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .disabled(sync.isSyncing || choosingFolder)
            .accessibilityIdentifier("remarkable-change-folder")
        Button("Disconnect") { sync.disconnect(); pickerError = nil }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .disabled(choosingFolder)
            .accessibilityIdentifier("remarkable-disconnect")
    }

    private func chooseFolder() {
        guard !choosingFolder else { return }
        pickerError = nil
        choosingFolder = true
        let panel = NSOpenPanel()
        panel.title = "Connect reMarkable notebooks"
        panel.message = "Choose reMarkable’s local notebook data folder, or a folder containing PDF exports. DaBin will read these files and save separate local copies."
        panel.prompt = "Connect"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        let userHome = FileManager.default.homeDirectory(forUser: NSUserName())
            ?? FileManager.default.homeDirectoryForCurrentUser
        panel.directoryURL = sync.folderURL ?? userHome.appendingPathComponent(
            "Library/Containers/com.remarkable.desktop/Data", isDirectory: true)
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            choosingFolder = false
            guard response == .OK, let folder = panel.url else { return }
            do { try sync.connect(folder: folder) }
            catch { pickerError = error.localizedDescription }
        }
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}
