import SwiftUI

@MainActor
struct TodayPlanningScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var state: AppState
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = false
    @State private var showsTaskActionPicker = false
    private var scope: String {
        get { state.todayPlanningScope }
        nonmutating set { state.todayPlanningScope = newValue }
    }
    private var todayKey: String { state.currentDayKey }
    private var planned: [Capture] {
        (state.taskPageSections.today.first { $0.id == "planned" }?.items ?? []).filter { TaskPlanningPolicy.isPlanned($0, for: todayKey) }
    }
    var body: some View {
        let groups = state.taskPageSections.sections(for: scope)
        let orbit = workspaceStyle.usesOrbitBehavior
        let projects = orbit ? TaskPageSections.projects(in: groups, workspace: state.workspace.snapshot) : []
        let items = orbit ? projects.filter { !state.collapsedTaskProjectKeys.contains($0.id) }.flatMap(\.items)
                          : groups.flatMap(\.items)
        let selected = items.first { $0.id == state.taskPaneSelectionID } ?? (orbit ? nil : items.first)
        return VStack(spacing: 0) {
            if !orbit {
                toolbar
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? .infinity : zoom.value(860)).frame(maxWidth: .infinity)
                    .daBinTutorialAnchor(.todayControls)
            }
            CaptionSelectionScope(state: state, captures: items,
                                  contextID: "tasks-" + scope + "-" + (state.libraryProject ?? "all"),
                                  selectionToolbarMaxWidth: zoom.value(860), showsSelectionPrompt: false) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let showsPane = width >= max(700, zoom.value(620)) && (orbit ? !groups.isEmpty : selected != nil)
                    HStack(spacing: 0) {
                        taskList(groups, projects: projects, showsPane: showsPane, previewID: showsPane ? selected?.id : nil)
                            .frame(width: showsPane ? min(zoom.value(515), width * 0.44) : width)
                        if showsPane {
                            Divider()
                            if let selected {
                                TasksDetailPane(state: state, capture: selected)
                                    .id(selected.id)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                Label("Choose a task", systemImage: "checklist").daBinFont(13)
                                    .foregroundStyle(Palette.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                }
            }
        }
    }

    private func taskList(_ groups: [TaskPageSections.Section], projects: [TaskPageSections.ProjectSection],
                          showsPane: Bool, previewID: UUID?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: zoom.value(9)) {
                    if groups.isEmpty {
                        emptyState
                    } else if workspaceStyle.usesOrbitBehavior {
                        ForEach(projects) { project in
                            projectSection(project, showsPane: showsPane)
                        }
                    } else {
                        ForEach(groups) { group in
                            section(group.title, items: group.items, reorderable: group.reorderable, previewID: previewID)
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
    private func projectSection(_ project: TaskPageSections.ProjectSection, showsPane: Bool) -> some View {
        let expanded = !state.collapsedTaskProjectKeys.contains(project.id)
        let tint = state.workspace.projectColorHex(for: project.project).map(ProjectColorChoice.color(for:)) ?? accent
        let name = project.project ?? "Unfiled"
        return Section {
            if expanded {
                let ordered = scope == "today" ? project.items.filter { TaskPlanningPolicy.isPlanned($0, for: todayKey) } : []
                let positions = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.id, $0) })
                ForEach(project.items) { capture in
                    let selected = capture.id == state.taskPaneSelectionID
                    TodayTaskCard(state: state, capture: capture, reorderIndex: positions[capture.id],
                                  reorderCount: ordered.count,
                                  onMove: { _, delta in move(capture.id, by: delta, in: project) },
                                  onOpen: {
                                      guard !state.isNavigationBlocked else { return }
                                      state.taskPaneSelectionID = selected && !showsPane ? nil : capture.id
                                  }, isPreviewed: selected, showsInlineOrbitDetail: selected && !showsPane)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Capsule().fill(tint.opacity(0.35)).frame(width: 2)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                        .id("capture:" + capture.id.uuidString)
                }
            }
        } header: {
            Button {
                guard !state.isNavigationBlocked else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    if expanded { state.collapsedTaskProjectKeys.insert(project.id) }
                    else { state.collapsedTaskProjectKeys.remove(project.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: project.project == nil ? "tray" : "folder")
                        .foregroundStyle(tint).frame(width: 25, height: 25)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: name).daBinFont(13, weight: .semibold).lineLimit(1).truncationMode(.middle)
                        if !expanded {
                            let tasks = project.items.filter(\.isTask).count
                            let followUps = project.items.count - tasks
                            Text("\(tasks) \(tasks == 1 ? "task" : "tasks") · \(followUps) \(followUps == 1 ? "follow-up" : "follow-ups")")
                                .daBinFont(11).foregroundStyle(Palette.muted)
                                .accessibilityIdentifier("orbit-task-group-count-" + project.id)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 0 : -90)).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DaBinActionButtonStyle(selected: expanded, compact: true)).accessibilityLabel(Text(name))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("orbit-task-group-" + project.id)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 1) {
                scopeButton("Today", value: "today")
                scopeButton("Upcoming", value: "later")
                scopeButton("Completed", value: "done")
            }.padding(2).background {
                if workspaceStyle == .classic { RoundedRectangle(cornerRadius: 10).fill(Palette.soft) }
            }
                .frame(maxWidth: .infinity).layoutPriority(1)
                .accessibilityElement(children: .contain).accessibilityLabel("Task views")
                .accessibilityIdentifier("task-view-scope")
            if assistanceEnabled {
                TaskActionEntryButton(action: { showsTaskActionPicker = true }, iconOnly: true)
                    .sheet(isPresented: $showsTaskActionPicker) {
                        TaskActionSourcePicker(state: state, scope: .init(project: state.libraryProject,
                                                                           unfiledOnly: state.workspace.explorerUnfiledOnly))
                    }
            }
            if workspaceStyle == .classic { Spacer(minLength: 0) }
        }.accessibilityElement(children: .contain).accessibilityLabel("Task controls")
            .accessibilityIdentifier("today-toolbar")
    }

    private func scopeButton(_ title: String, value: String) -> some View {
        Button { scope = value } label: {
            Text(title).lineLimit(1).frame(maxWidth: .infinity)
        }.buttonStyle(DaBinActionButtonStyle(selected: scope == value, compact: true))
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
    @ViewBuilder private func section(_ title: String, items: [Capture], reorderable: Bool, previewID: UUID?) -> some View {
        if !items.isEmpty {
            // Undated tasks share the Today list without acquiring a work date
            // or entering the persisted order of explicitly scheduled tasks.
            let ordered = reorderable ? items.filter { TaskPlanningPolicy.isPlanned($0, for: todayKey) } : []
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                .padding(.top, 8).accessibilityAddTraits(.isHeader)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, capture in
                TodayTaskCard(state: state, capture: capture,
                              reorderIndex: ordered.firstIndex(where: { $0.id == capture.id }),
                              reorderCount: ordered.count,
                              onMove: { _, delta in move(capture.id, by: delta) },
                              onOpen: {
                                  guard !state.isNavigationBlocked else { return }
                                  state.taskPaneSelectionID = capture.id
                                  if previewID == nil { state.openCapture(capture.id) }
                              },
                              isPreviewed: previewID == capture.id)
                    .environment(\.bubbleStackIndex, index)
                    .id("capture:" + capture.id.uuidString)
            }
        }
    }
    private func move(_ id: UUID, by delta: Int, in project: TaskPageSections.ProjectSection? = nil) {
        var ordered = project.map { group in planned.filter { $0.projectName == group.project } } ?? planned
        guard let index = ordered.firstIndex(where: { $0.id == id }), ordered.indices.contains(index + delta) else { return }
        ordered.swapAt(index, index + delta)
        do { try state.store.reorderTasks(ordered, on: todayKey) }
        catch { state.reportFailure(error.localizedDescription) }
    }
}

/// The full editor shares its capture draft with the single-page task route.
/// Its scroll position and disclosure focus are independent of the task list.
@MainActor
private struct TasksDetailPane: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var draft: CaptureDraft?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(capture.isTask ? "Task details" : "Follow-up details", systemImage: "sidebar.right")
                    .daBinFont(12, weight: .semibold).foregroundStyle(Palette.muted)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { state.openCapture(capture.id) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true)).accessibilityLabel("Open task page")
                    .buddyHelp("Open task page")
                    .accessibilityIdentifier("tasks-detail-open-page")
            }
            .padding(.horizontal, 13)
            Divider()
            if let draft {
                DetailScreen(state: state, capture: capture, draft: draft, inTaskPane: true)
            } else {
                Spacer(minLength: 0)
            }
        }
        .background(workspaceStyle.usesRoundedSurfaces ? Palette.bubbleBackdropHighlight : Palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tasks-detail-pane")
        .task { draft = state.detailDraft(for: capture) }
    }
}
