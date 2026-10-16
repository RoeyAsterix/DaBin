import SwiftUI

/// Project-wide changes live in one board-owned sheet, independent of the
/// browsing or filing picker that opened it. Storage owns every mutation.
@MainActor
struct ProjectManagementView: View {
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
    @FocusState private var focusedField: Field?

    private enum Scope: String, CaseIterable, Identifiable {
        case active = "Active", archived = "Archived"
        var id: Self { self }
    }
    private enum Form: Equatable { case rename, move, remove, delete }
    private enum Field: Hashable { case search, name }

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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            searchAndScope.disabled(isBusy || form != nil)
            projectList.disabled(isBusy || form != nil)
            if let project = selection {
                projectDetails(project)
            }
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
        .padding(18)
        .frame(minWidth: 340, idealWidth: 400, maxWidth: 480,
               minHeight: 440, idealHeight: 560, maxHeight: 680)
        .background(Palette.background).foregroundStyle(Palette.foreground).tint(accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-management-sheet")
        .interactiveDismissDisabled(isBusy || form != nil)
        .onAppear { reconcileSelection(); focusedField = .search }
        .onChange(of: query) { _, _ in reconcileSelection() }
        .onChange(of: scope) { _, _ in reconcileSelection() }
        .onChange(of: state.allProjectNames) { _, _ in
            if !isBusy && form == nil { reconcileSelection() }
        }
        .onExitCommand {
            guard !isBusy else { return }
            if form != nil { cancelForm() }
            else { state.showingProjectManagement = false }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Manage projects").font(.system(size: 21, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text("Keep your workspace organized.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            Button("Done") { state.showingProjectManagement = false }
                .disabled(isBusy || form != nil)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("project-management-done")
        }
    }

    private var searchAndScope: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Palette.muted).frame(width: 16, height: 16)
                TextField("Find a project", text: $query).textFieldStyle(.plain)
                    .focused($focusedField, equals: .search)
                    .accessibilityLabel("Find a project to manage")
                    .accessibilityIdentifier("project-management-search")
            }.padding(10).background(Palette.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line))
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
                    ForEach(projects, id: \.self) { project in
                        projectRow(project).id(project)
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
            .frame(minHeight: 120, idealHeight: 190, maxHeight: 240)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
            .accessibilityIdentifier("project-management-list")
            .onChange(of: selectedProject) { _, project in
                if let project { proxy.scrollTo(project) }
            }
        }
    }

    private func projectRow(_ project: String) -> some View {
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
            }.padding(8).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                .background(selected ? accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
            .accessibilityLabel("Manage project \(project)")
            .accessibilityValue(scope.rawValue)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("project-management-row-" + project)
    }

    private func projectDetails(_ project: String) -> some View {
        let archived = workspace.isProjectArchived(project)
        let count = state.projectManagementItemCount(project)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(project).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    .accessibilityIdentifier("project-management-selected-name")
                Spacer(minLength: 8)
                Text("\(count.formatted()) \(count == 1 ? "item" : "items")")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize()
                    .accessibilityIdentifier("project-management-count")
            }
            if let form {
                editForm(form, project: project)
            } else {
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
                    actionButton("Delete project and contents…", symbol: "trash", id: "delete") { begin(.delete, project: project) }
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
            .background(Palette.soft, in: RoundedRectangle(cornerRadius: 12))
    }

    private func actionButton(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 32)
        }.buttonStyle(.bordered).controlSize(.small)
            .accessibilityIdentifier("project-management-" + id)
    }

    @ViewBuilder private func editForm(_ form: Form, project: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch form {
            case .rename:
                TextField("Project name", text: $proposedName).textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .name).onSubmit { submitRename(project) }
                    .accessibilityLabel("Project name").accessibilityIdentifier("project-management-name")
                Text("Your project content and color stay together.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            case .move:
                Picker("Move to", selection: $destination) {
                    ForEach(destinations, id: \.self) { Text($0).tag($0) }
                }.accessibilityIdentifier("project-management-destination")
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
                Text("Delete \(project) and move its captures, tasks, attachments and notes to Recently Deleted? You can restore the saved items there. Files at their original locations are kept.")
                    .font(.system(size: 12)).foregroundStyle(Palette.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-management-delete-summary")
            }
            HStack {
                Button("Cancel", action: cancelForm)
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
                }.buttonStyle(.borderedProminent)
                    .disabled(form == .move && !destinations.contains(destination))
                    .accessibilityIdentifier("project-management-confirm")
            }
        }.disabled(isBusy)
    }

    private func begin(_ form: Form, project: String) {
        guard !isBusy else { return }
        self.form = form; proposedName = project; destination = destinations.first ?? ""
        error = nil; message = nil
        if form == .rename { focusedField = .name }
    }
    private func cancelForm() {
        guard !isBusy else { return }
        form = nil; error = nil; focusedField = .search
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
