import SwiftUI

@MainActor
struct TodayPlanningScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    private var scope: String {
        get { state.todayPlanningScope }
        nonmutating set { state.todayPlanningScope = newValue }
    }
    private var todayKey: String { state.currentDayKey }
    private var sections: TaskPageSections {
        TaskPageSections(captures: state.capturesInSelectedProject(state.activeCaptures),
                         project: state.libraryProject, todayKey: todayKey)
    }
    private var planned: [Capture] {
        (sections.today.first { $0.id == "planned" }?.items ?? []).filter { TaskPlanningPolicy.isPlanned($0, for: todayKey) }
    }
    var body: some View {
        let content = sections
        return VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: zoom.value(860)).frame(maxWidth: .infinity)
                .daBinTutorialAnchor(.todayControls)
            CaptionSelectionScope(state: state, captures: content.sections(for: scope).flatMap(\.items),
                                  contextID: "tasks-" + scope + "-" + (state.libraryProject ?? "all"),
                                  selectionToolbarMaxWidth: zoom.value(860), showsSelectionPrompt: false) {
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
            Spacer(minLength: 0)
        }.accessibilityElement(children: .contain).accessibilityLabel("Task controls")
            .accessibilityIdentifier("today-toolbar")
    }

    private func scopeButton(_ title: String, value: String) -> some View {
        Button { scope = value } label: {
            Text(title).font(.system(size: 12, weight: scope == value ? .semibold : .medium))
                .lineLimit(1).padding(.horizontal, 6).frame(maxWidth: workspaceStyle == .bubble ? nil : .infinity, minHeight: 32)
                .taskControlSurface(bubble: workspaceStyle == .bubble, tint: scope == value ? accent : Palette.muted,
                                    classic: scope == value ? Palette.surface : .clear, radius: 7)
                .overlay {
                    if workspaceStyle == .classic {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(scope == value ? accent.opacity(0.35) : .clear)
                    }
                }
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
            // Undated tasks share the Today list without acquiring a work date
            // or entering the persisted order of explicitly scheduled tasks.
            let ordered = reorderable ? items.filter { TaskPlanningPolicy.isPlanned($0, for: todayKey) } : []
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                .padding(.top, 8).accessibilityAddTraits(.isHeader)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, capture in
                TodayTaskCard(state: state, capture: capture,
                              reorderIndex: ordered.firstIndex(where: { $0.id == capture.id }),
                              reorderCount: ordered.count,
                              onMove: { index, delta in move(index, by: delta) })
                    .environment(\.bubbleStackIndex, index)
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
