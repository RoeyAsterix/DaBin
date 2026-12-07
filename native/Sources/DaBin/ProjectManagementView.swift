import SwiftUI

/// Project-wide changes replace the board body while its originating editor
/// stays mounted underneath. Storage owns every mutation.
@MainActor
struct ProjectManagementView: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject private var workspace: WorkspaceStore
    @ObservedObject private var store: CaptureStore
    @Environment(\.daBinAccent) private var accent
    @State private var query = ""
    @State private var scope: Scope
    @State private var selectedProject: String?
    @State private var form: Form?
    @State private var proposedName = ""
    @State private var destination = ""
    @State private var isBusy = false
    @State private var error: String?
    @State private var message: String?
    @State private var messageIsWarning = false
    @StateObject private var reordering = ProjectReorderGesture()
    @FocusState private var nameFocused: Bool

    private enum Scope: String, CaseIterable, Identifiable {
        case active = "Active", archived = "Archived"
        var id: Self { self }
    }
    private enum ActionForm: Equatable { case rename, move, remove, delete }
    private enum Form: Equatable {
        case action(ActionForm)
        case color(project: String)
        case cards(project: String)
    }

    init(state: AppState) {
        self.state = state
        _workspace = ObservedObject(wrappedValue: state.workspace)
        _store = ObservedObject(wrappedValue: state.store)
        let project = state.managedProjectName
        _selectedProject = State(initialValue: project)
        _scope = State(initialValue: project.map { state.workspace.isProjectArchived($0) } == true ? .archived : .active)
    }

    private var projects: [String] {
        state.allProjectNames.filter {
            workspace.isProjectArchived($0) == (scope == .archived)
                && (query.isEmpty || $0.localizedStandardContains(query))
        }
    }
    private var destinations: [String] { state.projectNames.filter { $0 != selectedProject } }
    private var selection: String? {
        selectedProject.flatMap { state.allProjectNames.contains($0) ? $0 : nil }
    }

    private var managingCards: Bool {
        if case .cards = form { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(16).frame(maxWidth: 792)
            Divider().overlay(Palette.line)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !managingCards {
                            searchAndScope.disabled(isBusy || form != nil)
                            projectList.disabled(isBusy || form != nil)
                        }
                        if let project = selection {
                            projectDetails(project).id("project-management-details")
                        }
                        feedback
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(16).frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("project-management-content")
                .onChange(of: form) { _, form in
                    if form != nil { proxy.scrollTo("project-management-details", anchor: .top) }
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.background).foregroundStyle(Palette.foreground).tint(accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-management-screen")
        .onAppear { reconcileSelection() }
        .onDisappear { reordering.cancel() }
        .onChange(of: query) { _, _ in reordering.cancel(); reconcileSelection() }
        .onChange(of: scope) { _, _ in reordering.cancel(); reconcileSelection() }
        .onChange(of: state.allProjectNames) { _, names in
            if case let .color(project) = form, !names.contains(project) {
                cancelUnavailableColorEdit(project)
            } else if case let .cards(project) = form, !names.contains(project) {
                cancelForm()
                reconcileSelection()
            } else if !isBusy && form == nil { reconcileSelection() }
        }
        .onChange(of: state.projectManagementBackRequest) { _, _ in handleBack() }
        .onExitCommand(perform: handleBack)
    }

    @ViewBuilder private var feedback: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.system(size: 12)).foregroundStyle(Palette.task)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("project-management-error")
        }
        if let message {
            Label(message, systemImage: messageIsWarning ? "exclamationmark.circle" : "checkmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(messageIsWarning ? Palette.task : Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("project-management-message")
        }
        if isBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Updating project…").font(.system(size: 12)).foregroundStyle(Palette.muted)
            }.accessibilityElement(children: .combine)
                .accessibilityIdentifier("project-management-progress")
        }
    }

    private func handleBack() {
        guard !isBusy, !reordering.cancel() else { return }
        if form != nil { cancelForm() }
        else { state.showingProjectManagement = false }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(managingCards ? "Manage cards" : "Manage projects").font(.system(size: 21, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                if !managingCards {
                    Text("Drag projects to change their order.")
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
            }
            Spacer(minLength: 0)
            Button(managingCards ? "Done with cards" : "Done", action: handleBack)
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .disabled(isBusy || (form != nil && !managingCards))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(managingCards ? "project-management-cards-done" : "project-management-done")
        }
    }

    private var searchAndScope: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Palette.muted).frame(width: 16, height: 16)
                ProjectManagementSearchField(text: $query, wantsFocus: form == nil && !isBusy, onEscape: handleBack)
                    .frame(height: 18)
            }.padding(10).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line))
            Picker("Project status", selection: $scope) {
                ForEach(Scope.allCases) { value in Text(value.rawValue).tag(value) }
            }.pickerStyle(.segmented).labelsHidden()
                .accessibilityLabel("Project status")
                .accessibilityIdentifier("project-management-scope")
        }
    }

    private var projectList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    let visible = projects
                    ForEach(Array(visible.enumerated()), id: \.element) { index, project in
                        projectRow(project, previous: index > 0 ? visible[index - 1] : nil,
                                   next: index + 1 < visible.count ? visible[index + 1] : nil)
                            .id(project)
                    }
                    if projects.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: scope == .archived ? "archivebox" : "folder").font(.system(size: 24))
                                .foregroundStyle(Palette.muted)
                            Text(query.isEmpty ? (scope == .archived ? "No archived projects" : "No active projects") : "No matching projects")
                                .font(.system(size: 13, weight: .medium))
                            if query.isEmpty && scope == .active {
                                Text("Create a project from the project menu.")
                                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 28)
                            .accessibilityIdentifier("project-management-empty")
                    }
                }.padding(4)
            }
            .frame(height: 190)
            .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line))
            .accessibilityIdentifier("project-management-list")
            .onAppear {
                if let selectedProject { proxy.scrollTo(selectedProject) }
            }
            .onChange(of: selectedProject) { _, project in
                if let project { proxy.scrollTo(project) }
            }
        }
    }

    private func projectRow(_ project: String, previous: String?, next: String?) -> some View {
        let selected = project == selectedProject
        let color = ProjectColorChoice.color(for: workspace.projectColorHex(for: project) ?? WorkspaceStore.defaultProjectColorHex)
        return Button {
            selectedProject = project; error = nil; message = nil
        } label: {
            HStack(spacing: 10) {
                Image(systemName: scope == .archived ? "archivebox" : "folder").font(.system(size: 15))
                    .foregroundStyle(color).frame(width: 30, height: 30)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                Text(project).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if selected { Image(systemName: "checkmark").font(.system(size: 12)).foregroundStyle(accent) }
                if previous != nil || next != nil {
                    Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .medium))
                        .frame(width: 24)
                        .foregroundStyle(Palette.muted).accessibilityHidden(true)
                }
            }.padding(8).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                .background {
                    if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: color, role: .control).opacity(selected ? 1 : 0.74) }
                    else { RoundedRectangle(cornerRadius: 9).fill(selected ? accent.opacity(0.10) : Color.clear) }
                }
        }.buttonStyle(.plain)
            .accessibilityLabel("Manage project \(project)")
            .accessibilityValue(scope.rawValue)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("project-management-row-" + project)
            .help("Drag to reorder, or press Option–Up Arrow or Option–Down Arrow.")
            .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
                guard press.modifiers.contains(.option),
                      press.modifiers.intersection([.command, .control, .shift]).isEmpty else { return .ignored }
                let down = press.key == .downArrow
                guard let target = down ? next : previous else { return .ignored }
                moveProject(project, relativeTo: target, after: down)
                return .handled
            }
            .daBinContextMenu(.ordering) { reorderActions(project, previous: previous, next: next) }
            .accessibilityActions { reorderActions(project, previous: previous, next: next) }
            .overlay(alignment: .trailing) {
                if previous != nil || next != nil {
                    ProjectReorderGrip(project: project, gesture: reordering, commit: moveProject)
                        .frame(width: 38)
                }
            }
            .overlay(alignment: reordering.insertion?.after == true ? .bottom : .top) {
                if reordering.insertion?.project == project {
                    Capsule().fill(accent).frame(height: 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private func reorderActions(_ project: String, previous: String?, next: String?) -> some View {
        if let previous {
            Button("Move up") { moveProject(project, relativeTo: previous, after: false) }
        }
        if let next {
            Button("Move down") { moveProject(project, relativeTo: next, after: true) }
        }
    }

    private func moveProject(_ project: String, relativeTo target: String, after: Bool) {
        let visible = projects
        guard state.showingProjectManagement, form == nil, !isBusy,
              visible.contains(project), visible.contains(target), project != target else { return }
        do {
            try state.reorderProject(project, relativeTo: target, after: after, visibleProjects: visible)
            error = nil
            AccessibilityAnnouncement.post("\(project) moved \(after ? "below" : "above") \(target).")
        } catch { showError(error.localizedDescription) }
    }

    private func projectDetails(_ project: String) -> some View {
        let archived = workspace.isProjectArchived(project)
        let count = state.projectManagementItemCount(project)
        let colorHex = workspace.projectColorHex(for: project) ?? WorkspaceStore.defaultProjectColorHex
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(project).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    .accessibilityIdentifier("project-management-selected-name")
                Spacer(minLength: 8)
                Text("\(count.formatted()) \(count == 1 ? "item" : "items")")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize()
                    .accessibilityIdentifier("project-management-count")
                if form == nil {
                    Button {
                        error = nil; message = nil
                        form = .color(project: project)
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(ProjectColorChoice.color(for: colorHex))
                                .overlay(Circle().strokeBorder(Palette.muted.opacity(0.65), lineWidth: 1))
                                .frame(width: 12, height: 12)
                            Text("Color")
                        }
                    }.buttonStyle(DaBinActionButtonStyle(compact: true)).fixedSize()
                        .disabled(isBusy)
                        .accessibilityLabel("Choose project color")
                        .accessibilityValue("#" + colorHex)
                        .accessibilityIdentifier("project-management-color")
                }
            }
            switch form {
            case .cards:
                ProjectCardManagementList(state: state, project: project, archivedProject: archived,
                                          all: projectCardItems(project, archived: archived))
                    .id(project)
            case .color(let editingProject):
                ProjectColorEditor(initialHex: colorHex,
                                   onApply: { saveColor($0, for: editingProject) },
                                   onCancel: cancelForm)
            case .action(let action):
                editForm(action, project: project)
            case nil:
                actionButton("Manage cards…", symbol: "rectangle.on.rectangle", id: "cards") {
                    error = nil
                    message = nil
                    form = .cards(project: project)
                }
                if !archived { projectShortcut(for: project).id(project) }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        actionButton("Rename", symbol: "pencil", id: "rename") { begin(.rename, project: project) }
                        actionButton(archived ? "Restore" : "Archive", symbol: archived ? "arrow.uturn.backward" : "archivebox",
                                     id: archived ? "restore" : "archive") {
                            perform(archived ? .restore : .archive, project: project)
                        }
                    }
                    HStack(spacing: 8) {
                        actionButton("Move all content…", symbol: "folder.badge.plus", id: "move") { begin(.move, project: project) }
                            .disabled(destinations.isEmpty)
                        actionButton("Remove project…", symbol: "minus.circle", id: "remove") { begin(.remove, project: project) }
                    }
                    actionButton("Delete project and contents…", symbol: "trash", id: "delete", role: .destructive) { begin(.delete, project: project) }
                        .foregroundStyle(Palette.task)
                }.disabled(isBusy)
                Text(archived ? "Archived projects are hidden from project menus. Their content stays searchable."
                     : "Archive to hide this project from menus. Its content stays searchable.")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if destinations.isEmpty {
                    Text("Create another active project to move content into it.")
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 12))
    }

    private func projectCardItems(_ project: String, archived: Bool) -> [ProjectWorkspaceItem] {
        let source = archived ? store.captures.filter(\.showsWorkspaceCard) : state.activeCaptures
        var items = ProjectWorkspaceContents.captures(in: project, from: source).map(ProjectWorkspaceItem.capture)
        if (archived || !workspace.isNoteArchived(project: project)),
           !workspace.scratchpad(project: project).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(.note(workspace.scratchpadNote(project: project)))
        }
        return items.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    private func projectShortcut(for project: String) -> some View {
        let shortcut = workspace.snapshot.projectShortcuts?[project]
        let settings = state.quickAccessSettings
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("File to project", systemImage: "keyboard")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                ShortcutRecorderControl(shortcut: shortcut, actionTitle: "File to " + project,
                    identifier: "project-management-shortcut",
                    onCommit: { setShortcut($0, project: project) },
                    onEditingChanged: { editing in
                        settings.isEditingShortcut = editing
                        if editing { error = nil; message = nil }
                    },
                    onInvalidKey: { showError("Press a key with Command, Control or Option. Esc cancels.") })
                    .frame(width: 126, height: 32)
                if shortcut != nil {
                    Button {
                        _ = setShortcut(nil, project: project)
                    } label: {
                        Image(systemName: "xmark.circle").frame(width: 28, height: 32)
                    }.buttonStyle(.plain).foregroundStyle(Palette.muted)
                        .accessibilityLabel("Disable project shortcut")
                        .accessibilityIdentifier("project-management-disable-shortcut")
                }
            }
            Text("In DaBin, file selected cards or an open caption here. In another app, copy text, an image or a file first, then press the shortcut.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            if !settings.isEnabled {
                Text("Enable Global shortcuts in Settings → Access to use this shortcut.")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            } else if let conflict = settings.projectRegistrationErrors[project] ?? settings.registrationError {
                Text(conflict).font(.system(size: 12)).foregroundStyle(Palette.task)
                    .accessibilityIdentifier("project-management-shortcut-unavailable")
            }
        }
        .padding(10).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 9))
        .disabled(isBusy)
    }

    private func setShortcut(_ shortcut: GlobalShortcutBinding?, project: String) -> Bool {
        do {
            try state.setProjectShortcut(shortcut, for: project)
            error = nil
            messageIsWarning = false
            message = shortcut == nil ? "Project shortcut disabled." : nil
            return true
        } catch { showError(error.localizedDescription); return false }
    }

    private func actionButton(_ title: String, symbol: String, id: String, role: ButtonRole? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }.buttonStyle(DaBinActionButtonStyle(compact: true))
            .accessibilityIdentifier("project-management-" + id)
    }

    @ViewBuilder private func editForm(_ form: ActionForm, project: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch form {
            case .rename:
                TextField("Project name", text: $proposedName).textFieldStyle(.roundedBorder)
                    .focused($nameFocused).onSubmit { submitRename(project) }
                    .accessibilityLabel("Project name").accessibilityIdentifier("project-management-name")
                Text("Your project content and color stay together.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            case .move:
                DaBinChoiceMenu("Move to", heading: .projectChoice, selection: $destination,
                                values: destinations, name: { $0 }).accessibilityIdentifier("project-management-destination")
                Text("Move all captures, tasks, files and notes to \(destination). Existing destination notes are kept and combined. \(project) stays as an empty project.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-management-move-summary")
            case .remove:
                Text("Remove \(project) from your projects? All its captures, tasks, files and notes move to Unfiled. Existing Unfiled notes are kept. No content is deleted.")
                    .font(.system(size: 12)).foregroundStyle(Palette.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-management-remove-summary")
            case .delete:
                Text("Delete \(project)? Its saved captures, tasks, attachments, and project notes move to Recently Deleted. You can restore them there. Original files stay where they are.")
                    .font(.system(size: 12)).foregroundStyle(Palette.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-management-delete-summary")
                if state.projectDeletionDiscardsEdits(project) {
                    Label("Unsaved edits to existing cards and project notes will be discarded.", systemImage: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.task)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("project-management-delete-unsaved-edits")
                }
                if state.projectDeletionMovesComposer(project) {
                    Text("New task and note drafts for this project are kept with Unfiled as their destination.")
                        .font(.system(size: 12)).foregroundStyle(Palette.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("project-management-delete-unfiled-drafts")
                }
            }
            HStack {
                Button("Cancel", action: cancelForm)
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("project-management-cancel")
                Spacer()
                Button(form == .rename ? "Save name" : form == .move ? "Move all content" : form == .delete ? "Delete project" : "Remove project", role: form == .delete ? .destructive : nil) {
                    switch form {
                    case .rename: submitRename(project)
                    case .move:
                        guard destinations.contains(destination) else { showError("Choose an active destination project."); return }
                        perform(.moveAll(to: destination), project: project)
                    case .remove: perform(.remove, project: project)
                    case .delete: perform(.delete, project: project)
                    }
                }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(form == .move && !destinations.contains(destination))
                    .accessibilityIdentifier("project-management-confirm")
            }
        }.disabled(isBusy)
    }

    private func begin(_ form: ActionForm, project: String) {
        guard !isBusy else { return }
        self.form = .action(form); proposedName = project; destination = destinations.first ?? ""
        error = nil; message = nil
        nameFocused = form == .rename
    }
    private func saveColor(_ hex: String, for project: String) {
        guard !isBusy, form == .color(project: project) else { return }
        guard selection == project else { cancelUnavailableColorEdit(project); return }
        do {
            try workspace.setProjectColor(hex: hex, for: project)
            cancelForm()
            messageIsWarning = false
            message = "Project color updated."
            AccessibilityAnnouncement.post("Project color updated.")
        } catch { showError(error.localizedDescription) }
    }
    private func cancelUnavailableColorEdit(_ project: String) {
        cancelForm()
        reconcileSelection()
        showError(ProjectManagementError.missingProject(project).localizedDescription)
    }
    private func cancelForm() {
        guard !isBusy else { return }
        form = nil; error = nil; nameFocused = false
    }
    private func reconcileSelection() {
        guard form == nil, !isBusy else { return }
        if let selectedProject, projects.contains(selectedProject) { return }
        selectedProject = projects.first
    }
    private func submitRename(_ project: String) {
        guard !isBusy else { return }
        if let message = ProjectNamePolicy.validationMessage(proposedName, existing: state.allProjectNames.filter { $0 != project }) {
            showError(message); return
        }
        let name = ProjectNamePolicy.normalized(proposedName)
        guard name != project else { cancelForm(); return }
        perform(.rename(name), project: project)
    }
    private func showError(_ message: String) {
        error = message; AccessibilityAnnouncement.post(message)
    }
    private func perform(_ action: ProjectManagementAction, project: String) {
        guard !isBusy else { return }
        isBusy = true; error = nil; message = nil
        Task { @MainActor in
            do {
                let result = try await state.manageProject(name: project, action: action)
                form = nil; query = ""
                switch action {
                case .rename(let name): selectedProject = ProjectNamePolicy.normalized(name)
                case .archive: scope = .archived; selectedProject = project
                case .restore: scope = .active; selectedProject = project
                case .moveAll: selectedProject = project
                case .remove, .delete: selectedProject = nil
                }
                isBusy = false; reconcileSelection()
                messageIsWarning = result.warning != nil
                message = result.warning ?? successMessage(action, project: project)
                if let message { AccessibilityAnnouncement.post(message) }
            } catch {
                isBusy = false; showError(error.localizedDescription)
            }
        }
    }
    private func successMessage(_ action: ProjectManagementAction, project: String) -> String {
        switch action {
        case .rename(let name): return "Project renamed to \(ProjectNamePolicy.normalized(name))."
        case .archive: return "\(project) archived. Its content stays searchable."
        case .restore: return "\(project) restored to project menus."
        case .moveAll(let destination): return "All content moved to \(destination). \(project) is now empty."
        case .remove: return "Project removed. All its content is in Unfiled."
        case .delete: return "Project deleted. Its saved items are in Recently Deleted."
        }
    }
}

@MainActor private struct ProjectCardManagementList: View {
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    let archivedProject: Bool
    let items: [ProjectWorkspaceItem]
    let collapsed: [UUID: [Capture]]
    @FocusState private var searchFocused: Bool
    @State private var checked: Set<String>
    @State private var query = ""
    @State private var actionStatus: AppStatusMessage?

    init(state: AppState, project: String, archivedProject: Bool, all: [ProjectWorkspaceItem]) {
        self.state = state
        self.archivedProject = archivedProject
        items = ProjectWorkspaceItem.showingLatestDeliverables(all)
        collapsed = ProjectWorkspaceItem.collapsedRecords(in: all, showing: items)
        _checked = State(initialValue: state.projectPresentation[project]?.selectedIDs ?? [])
    }

    var body: some View {
        let selected = items.filter { checked.contains($0.id) }
        let filtered = query.isEmpty ? items : items.filter {
            $0.title.localizedStandardContains(query) || $0.capture?.aiWork?.path?.localizedStandardContains(query) == true
        }
        let hiddenSelection = selected.count - filtered.filter { checked.contains($0.id) }.count
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                Text("No cards to manage.").foregroundStyle(Palette.muted)
            } else {
                TextField("Find a card", text: $query).textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .accessibilityIdentifier("project-management-find-card")
                if filtered.isEmpty { Text("No matching cards.").font(.caption).foregroundStyle(Palette.muted) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filtered) { item in
                            Button {
                                if !checked.insert(item.id).inserted { checked.remove(item.id) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: checked.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(checked.contains(item.id) ? accent : Palette.muted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.capture?.aiWork?.path.map { ($0 as NSString).lastPathComponent } ?? item.title)
                                            .lineLimit(2)
                                        HStack(spacing: 4) {
                                            Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                            if let id = item.capture?.id, let records = collapsed[id] {
                                                Text("· \(records.count + 1) file records")
                                            }
                                        }.font(.caption).foregroundStyle(Palette.muted)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(.vertical, 4).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(checked.contains(item.id) ? .isSelected : [])
                                .accessibilityIdentifier("project-management-card-" + item.id)
                        }
                    }
                }.frame(height: min(225, CGFloat(filtered.count) * 48))
                Text(hiddenSelection == 0 ? "\(selected.count) selected" : "\(selected.count) selected (\(hiddenSelection) outside this search)")
                    .font(.caption).foregroundStyle(Palette.muted)
                HStack {
                    if !archivedProject {
                        Button("Archive selected…") { state.requestProjectCardManagement(selected, collapsed: collapsed, action: .archive) }
                            .accessibilityIdentifier("project-management-cards-archive")
                    }
                    Button("Delete selected…", role: .destructive) { state.requestProjectCardManagement(selected, collapsed: collapsed, action: .trash) }
                        .accessibilityIdentifier("project-management-cards-delete")
                }.buttonStyle(.bordered).disabled(selected.isEmpty || state.isArchiveOperationRunning)
            }
            if let actionStatus {
                Label(actionStatus.text, systemImage: actionStatus.symbol).font(.caption)
                    .foregroundStyle(actionStatus.severity == .error ? Palette.task : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.onChange(of: state.status) { _, value in actionStatus = value }
            .onChange(of: items.map(\.id)) { _, ids in checked.formIntersection(ids) }
    }

}

/// Project sorting stays inside the list. A mouse-up above or below a row is
/// the only pointer event that can persist a move.
@MainActor private final class ProjectReorderGesture: ObservableObject {
    struct Insertion: Equatable {
        let project: String
        let after: Bool
    }

    @Published private(set) var insertion: Insertion?
    private let grips = NSHashTable<ProjectGripView>.weakObjects()
    private weak var scroll: NSScrollView?
    private weak var window: NSWindow?
    private var monitor: Any?
    private var edgeTimer: Timer?
    private var start = NSPoint.zero
    private var pointer = NSPoint.zero
    private var source: String?
    private var commit: ((String, String, Bool) -> Void)?

    func register(_ grip: ProjectGripView) { grips.add(grip) }

    func begin(_ grip: ProjectGripView, event: NSEvent, commit: @escaping (String, String, Bool) -> Void) {
        cancel()
        guard let window = grip.window, let scroll = grip.enclosingScrollView else { return }
        self.window = window
        self.scroll = scroll
        self.commit = commit
        source = grip.project
        start = event.locationInWindow
        pointer = start
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handle(event) == true }
            return handled ? nil : event
        }
    }

    @discardableResult func cancel() -> Bool {
        let wasActive = source != nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        edgeTimer?.invalidate()
        edgeTimer = nil
        if insertion != nil { insertion = nil }
        source = nil
        commit = nil
        return wasActive
    }

    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyDown {
            if event.keyCode == 53 { cancel(); return true }
            return false
        }
        guard event.window === window, let source else { cancel(); return false }
        pointer = event.locationInWindow
        let moved = hypot(pointer.x - start.x, pointer.y - start.y) >= 4
        if event.type == .leftMouseUp {
            let target = moved ? insertionAtPointer() : nil
            let save = commit
            cancel()
            if let target { save?(source, target.project, target.after) }
        } else if moved {
            updateInsertion()
            if edgeTimer == nil, scrollStep != 0 {
                let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scrollAtEdge() }
                }
                RunLoop.main.add(timer, forMode: .common)
                edgeTimer = timer
            }
        }
        return true
    }

    private var scrollStep: CGFloat {
        guard let clip = scroll?.contentView else { return 0 }
        let point = clip.convert(pointer, from: nil), rect = clip.bounds
        guard rect.contains(point) else { return 0 }
        if point.y - rect.minY < 24 { return -8 }
        if rect.maxY - point.y < 24 { return 8 }
        return 0
    }

    private func scrollAtEdge() {
        guard let scroll, let document = scroll.documentView else { cancel(); return }
        let clip = scroll.contentView
        let bottom = max(document.frame.minY, document.frame.maxY - clip.bounds.height)
        let next = min(bottom, max(document.frame.minY, clip.bounds.minY + scrollStep))
        guard next != clip.bounds.minY else { edgeTimer?.invalidate(); edgeTimer = nil; return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: next))
        scroll.reflectScrolledClipView(clip)
        updateInsertion()
    }

    private func updateInsertion() {
        let next = insertionAtPointer()
        if insertion != next { insertion = next }
    }

    private func insertionAtPointer() -> Insertion? {
        guard let window, let scroll else { return nil }
        let clip = scroll.contentView
        guard clip.bounds.contains(clip.convert(pointer, from: nil)) else { return nil }
        for grip in grips.allObjects where grip.window === window && grip.enclosingScrollView === scroll {
            let y = grip.convert(pointer, from: nil).y
            if y >= grip.bounds.minY - 2 && y < grip.bounds.maxY + 2 {
                guard grip.project != source else { return nil }
                return Insertion(project: grip.project, after: y >= grip.bounds.midY)
            }
        }
        return nil
    }
}

@MainActor private final class ProjectGripView: NSView {
    override var isFlipped: Bool { true }
    var project = ""
    weak var gesture: ProjectReorderGesture?
    var commit: (String, String, Bool) -> Void = { _, _, _ in }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { gesture?.begin(self, event: event, commit: commit) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

@MainActor private struct ProjectReorderGrip: NSViewRepresentable {
    let project: String
    let gesture: ProjectReorderGesture
    let commit: (String, String, Bool) -> Void

    func makeNSView(context: Context) -> ProjectGripView {
        let view = ProjectGripView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.handle)
        return view
    }

    func updateNSView(_ view: ProjectGripView, context: Context) {
        view.project = project
        view.gesture = gesture
        view.commit = commit
        view.setAccessibilityLabel("Reorder " + project)
        view.setAccessibilityIdentifier("project-reorder-grip-" + project)
        gesture.register(view)
    }
}

/// An inline screen has no sheet window to take keyboard ownership. Request
/// focus once after native menu cleanup so the covered editor cannot keep it.
@MainActor private struct ProjectManagementSearchField: NSViewRepresentable {
    @Binding var text: String
    let wantsFocus: Bool
    let onEscape: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.placeholderString = "Find a project"
        field.setAccessibilityLabel("Find a project to manage")
        field.setAccessibilityIdentifier("project-management-search")
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: SearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.isEnabled = isEnabled
        field.wantsInitialFocus = wantsFocus && isEnabled
        field.requestInitialFocusIfNeeded()
    }
    final class SearchField: NSTextField {
        var wantsInitialFocus = false
        private var requestedFocus = false
        private var queuedFocus = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            requestInitialFocusIfNeeded()
        }
        func requestInitialFocusIfNeeded() {
            guard wantsInitialFocus else { requestedFocus = false; return }
            guard !requestedFocus, !queuedFocus, window != nil else { return }
            queuedFocus = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.queuedFocus = false
                guard self.wantsInitialFocus, !self.requestedFocus, self.isEnabled,
                      let window = self.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
                self.requestedFocus = window.makeFirstResponder(self)
            }
        }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ProjectManagementSearchField
        init(parent: ProjectManagementSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
                  !textView.hasMarkedText() else { return false }
            parent.onEscape()
            return true
        }
    }
}
