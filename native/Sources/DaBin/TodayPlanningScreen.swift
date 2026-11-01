import SwiftUI

@MainActor
struct TodayPlanningScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    @State private var creatingProject = false
    private var scope: String {
        get { state.todayPlanningScope }
        nonmutating set { state.todayPlanningScope = newValue }
    }
    private var todayKey: String { state.currentDayKey }
    private var projects: [String] {
        Set(state.projectNames + state.workspace.projectNames).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var sections: TaskPageSections {
        TaskPageSections(captures: state.activeCaptures, project: state.libraryProject, todayKey: todayKey)
    }
    private var planned: [Capture] { sections.today.first { $0.id == "planned" }?.items ?? [] }
    var body: some View {
        let content = sections
        return VStack(spacing: 0) {
            toolbar(count: content.count(for: scope))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: zoom.value(860)).frame(maxWidth: .infinity)
                .daBinTutorialAnchor(.todayControls)
            CaptionSelectionScope(state: state, captures: content.sections(for: scope).flatMap(\.items),
                                  contextID: "tasks-" + scope + "-" + (state.libraryProject ?? "all"),
                                  selectionToolbarMaxWidth: zoom.value(860)) {
                taskList(content)
            }
        }
    }

    private func taskList(_ content: TaskPageSections) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: zoom.value(9)) {
                    if content.count(for: scope) == 0 {
                        emptyState
                    } else {
                        ForEach(content.sections(for: scope)) { group in
                            section(group.title, items: group.items, reorderable: group.reorderable)
                        }
                    }
                }.padding(.horizontal, 14).padding(.bottom, 14).frame(maxWidth: zoom.value(860)).frame(maxWidth: .infinity)
            }.background {
                WorkspaceScrollHistory(anchor: state.workspaceViewport, contextID: "today-" + todayKey + "-" + scope,
                    onAnchor: { state.workspaceViewport = $0 }).allowsHitTesting(false).accessibilityHidden(true)
            }
            .onAppear { if let anchor = state.workspaceViewport { proxy.scrollTo(anchor.itemID, anchor: .top) } }
            .onChange(of: state.navigationRestorationRevision) { _, _ in
                if let anchor = state.workspaceViewport { proxy.scrollTo(anchor.itemID, anchor: .top) }
            }
        }
    }
    private func toolbar(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Menu {
                    Button("All projects", systemImage: state.libraryProject == nil ? "checkmark" : "square.stack.3d.up") {
                        state.navigateProject(nil)
                    }
                    ForEach(projects, id: \.self) { project in
                        Button(project, systemImage: state.libraryProject == project ? "checkmark" : "folder") {
                            state.navigateProject(project)
                        }
                    }
                    Divider()
                    Button("New project…", systemImage: "folder.badge.plus") {
                        guard !state.isNavigationBlocked else { return }
                        creatingProject = true
                    }
                        .accessibilityIdentifier("today-project-new")
                    Button("Manage projects…", systemImage: "folder.badge.gearshape") {
                        state.presentProjectManagement(project: state.libraryProject)
                    }.accessibilityIdentifier("today-project-manage")
                    Button("Archived cards…", systemImage: "archivebox") { state.presentArchivedCards() }
                        .accessibilityIdentifier("today-project-archived")
                } label: {
                    HStack(spacing: 6) {
                        Text(state.libraryProject ?? "All projects").lineLimit(1).truncationMode(.middle)
                            .layoutPriority(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                    }.font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 6).frame(minWidth: 88, maxWidth: 240, minHeight: 32)
                        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .foregroundStyle(Palette.foreground)
                    .accessibilityLabel("Work plan project, \(state.libraryProject ?? "all projects")")
                    .accessibilityIdentifier("today-project-picker")
                    .buddyHelp(state.libraryProject ?? "Show tasks from all projects")
                    .popover(isPresented: $creatingProject, arrowEdge: .bottom) {
                        ProjectPickerPanel(state: state, selectedProject: state.libraryProject, startCreating: true,
                            validateSelection: {
                                guard !state.isNavigationBlocked else { throw WorkspaceError.invalidArchive }
                            },
                            onSelect: { project, _ in state.navigateProject(project) },
                            onDismiss: { creatingProject = false })
                    }
                HStack(spacing: 1) {
                    scopeButton("Today", value: "today")
                    scopeButton("Upcoming", value: "later")
                    scopeButton("Completed", value: "done")
                }.padding(2).background(Palette.soft, in: RoundedRectangle(cornerRadius: 10))
                    .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                    .accessibilityElement(children: .contain).accessibilityLabel("Task views")
                    .accessibilityIdentifier("task-view-scope")
                Spacer(minLength: 0)
            }
            // Populated views show their count once beside Select all. Empty
            // views have no selection bar, so keep their count with the tabs.
            if count == 0 {
                Text("0 items").font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("0 items in this task view")
                    .accessibilityIdentifier("today-plan-summary")
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Task controls")
            .accessibilityIdentifier("today-toolbar")
    }

    private func scopeButton(_ title: String, value: String) -> some View {
        Button { scope = value } label: {
            Text(title).font(.system(size: 12, weight: scope == value ? .semibold : .medium))
                .lineLimit(1).padding(.horizontal, 3).frame(minHeight: 32)
                .background(scope == value ? Palette.surface : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(scope == value ? accent.opacity(0.35) : Color.clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).foregroundStyle(scope == value ? accent : Palette.muted)
            .accessibilityLabel(title).accessibilityAddTraits(scope == value ? .isSelected : [])
            .accessibilityIdentifier("task-view-" + value)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(scope == "today" ? "A little room to focus" : scope == "later" ? "Nothing coming up" : "Your finished tasks go here")
                .font(.system(size: zoom.fontSize(15), weight: .semibold))
            Text(scope == "today" ? "Add a task with the + button above, then choose when to work on it."
                 : scope == "later" ? "Tasks with a future work date, deadline or reminder appear here."
                 : "Complete a task to see it in this view.")
                .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 20).accessibilityIdentifier("task-view-empty")
    }
    @ViewBuilder private func section(_ title: String, items: [Capture], reorderable: Bool = false) -> some View {
        if !items.isEmpty {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                .padding(.top, 8).accessibilityAddTraits(.isHeader)
            ForEach(items) { capture in
                TodayTaskCard(state: state, capture: capture,
                              reorderIndex: reorderable ? items.firstIndex(where: { $0.id == capture.id }) : nil,
                              reorderCount: items.count,
                              onMove: { index, delta in move(index, by: delta) })
                    .id("capture:" + capture.id.uuidString)
            }
        }
    }
    private func move(_ index: Int, by delta: Int) {
        var ordered = planned
        guard ordered.indices.contains(index), ordered.indices.contains(index + delta) else { return }
        ordered.swapAt(index, index + delta)
        do { try state.store.reorderTasks(ordered, on: todayKey) }
        catch { state.reportFailure(error.localizedDescription) }
    }
}
