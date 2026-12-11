import SwiftUI

/// Project archives and individually archived cards remain separate so that
/// restoring a project does not undo a card's earlier archive choice.
@MainActor struct ArchivedCardsView: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject private var workspace: WorkspaceStore
    @ObservedObject private var store: CaptureStore
    @State private var query = ""
    @State private var error: String?
    @Environment(\.daBinAccent) private var accent

    init(state: AppState) {
        self.state = state
        workspace = state.workspace
        store = state.store
    }

    @ViewBuilder private func archiveSurface(project: String?) -> some View {
        if workspaceStyle.usesRoundedSurfaces {
            let tint = project.flatMap { workspace.projectColorHex(for: $0) }.map(ProjectColorChoice.color(for:)) ?? accent
            DaBinBubbleSurface(tint: tint, role: .card)
        } else { RoundedRectangle(cornerRadius: 11).fill(Palette.surface) }
    }

    private var projects: [String] {
        state.allProjectNames.filter { workspace.isProjectArchived($0) && matches($0) }
    }
    private var captures: [Capture] {
        let explicit = Set(workspace.snapshot.archivedCaptureIDs ?? [])
        return store.captures.filter { capture in
            let archivedProject = ExplorerQuery.project(of: capture, in: store.captures).map { workspace.isProjectArchived($0) } ?? false
            guard explicit.contains(capture.id), !archivedProject else { return false }
            // Restore the parent first. Explicitly archived children then remain
            // in this list for their own independent restore action.
            if let parent = capture.parentTaskID, explicit.contains(parent) { return false }
            return matches(capture.title) || matches(capture.projectName ?? "Unfiled")
        }
    }
    private var notes: [WorkspaceScratchpad] {
        let keys = Set(workspace.snapshot.archivedNoteProjectKeys ?? [])
        return workspace.snapshot.scratchpads.values.filter {
            keys.contains(WorkspaceSnapshot.projectKey($0.projectName)) && !($0.projectName.map { workspace.isProjectArchived($0) } ?? false)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (matches($0.projectName ?? "Unfiled") || matches($0.text))
        }.sorted { ($0.projectName ?? "") < ($1.projectName ?? "") }
    }
    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedStandardContains(query) }

    private func restore(captures: [Capture], notes: [WorkspaceScratchpad] = []) async {
        let succeeded = await state.restoreArchivedCards(captures: captures, notes: notes)
        error = succeeded ? nil : (state.status?.text ?? "These items could not be restored. Try again.")
    }

    var body: some View {
        let captures = captures, notes = notes, projects = projects
        CaptionSelectionScope(state: state, captures: captures, contextID: "archived-cards", archivedItems: true) {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Archived cards").font(.system(size: 21, weight: .semibold, design: .rounded))
                Spacer()
                Button("Done") { state.showingArchivedCards = false }
                    .buttonStyle(DaBinActionButtonStyle(compact: true)).keyboardShortcut(.cancelAction).disabled(state.isArchiveOperationRunning)
                    .accessibilityIdentifier("archived-cards-done")
            }
            Text("Restore items to your workspace. Their files, notes and task dates are kept.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            TextField("Find archived items", text: $query).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("archived-cards-search")
            if captures.isEmpty && notes.isEmpty && projects.isEmpty {
                EmptyMessage(symbol: "archivebox", title: query.isEmpty ? "No archived items" : "No matching items",
                             message: "Cards and projects you archive appear here.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(projects, id: \.self) { project in
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill").foregroundStyle(accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(project).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                                    Text("\(state.projectManagementItemCount(project)) \(state.projectManagementItemCount(project) == 1 ? "item" : "items") · Archived project")
                                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                                }
                                Spacer(minLength: 0)
                                Button("Restore project") {
                                    Task {
                                        do { _ = try await state.manageProject(name: project, action: .restore); error = nil }
                                        catch { self.error = error.localizedDescription }
                                    }
                                }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("archived-project-restore-" + project)
                            }.padding(workspaceStyle.usesRoundedSurfaces ? 8 : 12).background { archiveSurface(project: project) }
                        }
                        ForEach(captures) { capture in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    CaptionSelectionButton(state: state, captures: [capture])
                                    Spacer(minLength: 0)
                                    Button("Restore") { Task { await restore(captures: [capture]) } }
                                        .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("archived-card-restore-" + capture.id.uuidString)
                                }
                                HStack(alignment: .center, spacing: 12) {
                                    let media = CaptureCardPreviewPolicy.primaryCapture(store: store, capture: capture)
                                    if let media {
                                        CaptureCardThumbnail(store: store, capture: media, compactFallback: true)
                                            .frame(width: 88, height: 72).clipShape(RoundedRectangle(cornerRadius: 7))
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(CaptureCardPreviewPolicy.title(capture)).font(.system(size: 14, weight: .medium)).lineLimit(2)
                                        Text(ExplorerQuery.project(of: capture, in: store.captures) ?? "Unfiled")
                                            .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
                                        if let media { AIWorkCardDownload(state: state, capture: media) }
                                    }
                                    Spacer(minLength: 0)
                                }
                            }.padding(workspaceStyle.usesRoundedSurfaces ? 8 : 12).background { archiveSurface(project: ExplorerQuery.project(of: capture, in: store.captures)) }
                        }
                        ForEach(notes, id: \.projectName) { note in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text((note.projectName ?? "Unfiled") + " notes").font(.system(size: 14, weight: .medium))
                                    Text(note.text).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                Button("Restore") { Task { await restore(captures: [], notes: [note]) } }
                                    .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("archived-note-restore-" + WorkspaceSnapshot.projectKey(note.projectName))
                            }.padding(workspaceStyle.usesRoundedSurfaces ? 8 : 12).background { archiveSurface(project: note.projectName) }
                        }
                    }
                }
                if !captures.isEmpty || !notes.isEmpty {
                    Button("Restore displayed cards and notes") {
                        Task { await restore(captures: captures, notes: notes) }
                    }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("archived-cards-restore-visible")
                }
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Palette.task) }
        }.padding(18).frame(minWidth: 360, idealWidth: 440, maxWidth: 520, minHeight: 400, idealHeight: 550, maxHeight: 700)
            .foregroundStyle(Palette.foreground).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.background).tint(accent)
            .disabled(state.isArchiveOperationRunning).interactiveDismissDisabled(state.isArchiveOperationRunning)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("archived-cards-sheet")
        }
    }
}
