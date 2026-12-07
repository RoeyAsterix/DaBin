import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ProjectNamePolicy {
    static let maximumLength = 180
    static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
    static func validationMessage(_ value: String, existing: [String]) -> String? {
        let name = normalized(value)
        guard !name.isEmpty else { return "Give this project a name." }
        guard name.count <= maximumLength else { return "Use 180 characters or fewer." }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return "Use a name without line breaks or control characters."
        }
        let key = name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        if ["all projects", "unfiled"].contains(key) { return "That name is used for a browsing scope. Choose another." }
        if existing.contains(where: {
            normalized($0).folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) == key
        }) { return "A project with that name already exists." }
        return nil
    }
}

/// The suggested colors and custom picks share the same six-digit sRGB storage.
struct ProjectColorChoice: Identifiable, Hashable {
    let name: String
    let hex: String
    var id: String { hex }

    static let palette: [ProjectColorChoice] = [
        .init(name: "Violet", hex: "7568D8"),
        .init(name: "Blue", hex: "3478D4"),
        .init(name: "Teal", hex: "198F91"),
        .init(name: "Green", hex: "3C8B5F"),
        .init(name: "Amber", hex: "C47A16"),
        .init(name: "Coral", hex: "C65F4B"),
        .init(name: "Rose", hex: "B9537A"),
        .init(name: "Slate", hex: "657083")
    ]

    static func nsColor(for hex: String) -> NSColor {
        let canonical = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).uppercased()
        let fallback = UInt32(WorkspaceStore.defaultProjectColorHex, radix: 16) ?? 0x7568D8
        let value = canonical.count == 6 ? (UInt32(canonical, radix: 16) ?? fallback) : fallback
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255,
                       alpha: 1)
    }

    static func color(for hex: String) -> Color { Color(nsColor: nsColor(for: hex)) }

    static func hex(for color: NSColor) -> String? { color.opaqueSRGBHex }
}

@MainActor
struct HeaderProjectChipLabel: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let title: String
    let colorHex: String?
    let unfiled: Bool
    let highlighted: Bool

    var body: some View {
        let foreground = colorHex.map { Color(nsColor: ProjectColorChoice.textColor(for: $0)) } ?? Palette.foreground
        let background = colorHex.map(ProjectColorChoice.color(for:)) ?? Palette.soft
        let shape = RoundedRectangle(cornerRadius: workspaceStyle.usesRoundedSurfaces ? 16 : 8, style: .continuous)
        HStack(spacing: 5) {
            if colorHex != nil || unfiled {
                Image(systemName: unfiled ? "tray" : "folder.fill")
                    .font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
            }
            Text(title).daBinFont(12, weight: .semibold, design: .rounded)
                .lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .background(shape.fill(background))
        .overlay(shape.strokeBorder(highlighted ? foreground : Palette.line, lineWidth: highlighted ? 1.5 : 0.5))
        .contentShape(Rectangle())
    }
}

@MainActor
struct ProjectChipLabel: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    let name: String?
    let colorHex: String?
    var inherited = false
    var showsDisclosure = false

    private var title: String { name ?? "Unfiled" }
    private var color: Color { colorHex.map(ProjectColorChoice.color(for:)) ?? Palette.muted }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: name == nil ? "tray" : "folder.fill")
                .font(.system(size: zoom.fontSize(11), weight: .semibold)).foregroundStyle(color)
            Text(title).font(.system(size: zoom.fontSize(12), weight: .semibold)).lineLimit(1)
            if inherited {
                Image(systemName: "link").font(.system(size: zoom.fontSize(8), weight: .semibold)).foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
            }
            if showsDisclosure {
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Palette.muted).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Palette.foreground)
        .padding(.horizontal, 9).frame(minHeight: 28)
        .background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: color, role: .control) }
            else { Capsule().fill(color.opacity(name == nil ? 0.06 : 0.12)) }
        }
        .overlay(Capsule().strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : color.opacity(name == nil ? 0.3 : 0.62), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(inherited ? "Parent task project" : "Project")
        .accessibilityValue(title)
    }
}

@MainActor
private struct ProjectCardBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var workspace: WorkspaceStore
    let projectName: String?
    let cornerRadius: CGFloat
    let baseColor: Color
    let enabled: Bool
    let bubbleRole: DaBinBubbleSurface.Role
    let completed: Bool

    @State private var pointerInside = false

    func body(content: Content) -> some View {
        content.background {
            if enabled {
                if workspaceStyle.usesRoundedSurfaces {
                    let tint = projectName.map {
                        ProjectColorChoice.color(for: workspace.projectColorHex(for: $0) ?? WorkspaceStore.defaultProjectColorHex)
                    } ?? accent
                    DaBinBubbleSurface(tint: tint, role: bubbleRole, highlighted: pointerInside)
                        .modifier(BubbleCardMotionModifier(completed: completed, task: bubbleRole == .task, tint: tint))
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(baseColor)
                        .overlay {
                            if let projectName {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(ProjectColorChoice.color(for: workspace.projectColorHex(for: projectName)
                                        ?? WorkspaceStore.defaultProjectColorHex)
                                        .opacity(colorScheme == .dark ? 0.10 : 0.08))
                            }
                        }
                        .allowsHitTesting(false)
                }
            }
        }
        .onHover { inside in
            if workspaceStyle.usesRoundedSurfaces && enabled { pointerInside = inside }
        }
    }
}

@MainActor
private struct ProjectCardFrameModifier: ViewModifier {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var workspace: WorkspaceStore
    let projectName: String?
    let activeProject: String?
    let cornerRadius: CGFloat
    let fallbackColor: Color
    let fallbackWidth: CGFloat

    func body(content: Content) -> some View {
        let projectIsActive = projectName != nil && projectName == activeProject
        let frameColor = projectIsActive
            ? ProjectColorChoice.color(for: workspace.projectColorHex(for: projectName!)
                ?? WorkspaceStore.defaultProjectColorHex)
            : fallbackColor
        content.overlay {
            if workspaceStyle == .classic {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(frameColor, lineWidth: projectIsActive ? 1.8 : fallbackWidth)
            } else if projectIsActive {
                Capsule().fill(frameColor).frame(width: 14, height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 2)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// Color belongs to the capture's project, including inherited task filing,
    /// independently of the browsing scope. Keep the tint behind all content.
    @MainActor
    func projectCardBackground(workspace: WorkspaceStore, projectName: String?,
                               cornerRadius: CGFloat = 14, baseColor: Color = Palette.surface,
                               enabled: Bool = true, bubbleRole: DaBinBubbleSurface.Role = .card,
                               completed: Bool = false) -> some View {
        modifier(ProjectCardBackgroundModifier(workspace: workspace, projectName: projectName,
                                               cornerRadius: cornerRadius, baseColor: baseColor,
                                               enabled: enabled, bubbleRole: bubbleRole, completed: completed))
    }

    @MainActor
    func projectCardFrame(workspace: WorkspaceStore, projectName: String?, activeProject: String?,
                          cornerRadius: CGFloat = 14, fallbackColor: Color = Palette.line,
                          fallbackWidth: CGFloat = 0.7) -> some View {
        modifier(ProjectCardFrameModifier(workspace: workspace, projectName: projectName,
                                          activeProject: activeProject, cornerRadius: cornerRadius,
                                          fallbackColor: fallbackColor, fallbackWidth: fallbackWidth))
    }
}

private struct ProjectChoiceHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ProjectKeyboardRowBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

private struct ProjectKeyboardViewport: Equatable {
    let id: String?
    let size: CGSize
    let row: CGRect?

    var containsRow: Bool {
        guard let row, !row.isEmpty else { return false }
        return CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(row)
    }
}

/// One searchable project panel for browsing and filing. Creating a project
/// never rewrites existing project names or their managed folder identities.
@MainActor
struct ProjectPickerPanel: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject private var workspace: WorkspaceStore
    let selectedProject: String?
    var allowsAll = false
    var allSelected = false
    var allowsDrop = false
    let validateSelection: () throws -> Void
    let onSelect: (String?, Bool) throws -> Void
    let onDismiss: () -> Void
    @State private var query = ""
    @State private var creating: Bool
    @State private var name = ""
    @State private var colorHex = WorkspaceStore.defaultProjectColorHex
    @State private var editingColor: ColorTarget?
    @State private var error: String?
    @State private var highlighted: String?
    @State private var keyboardHighlight: String?
    @State private var measuredChoiceHeight: CGFloat = 0
    @State private var rowHeight: CGFloat = 0
    @State private var controlsHeightWithoutSpacing: CGFloat = 0
    @Environment(\.bubbleMenuViewportHeight) private var viewportHeight
    @Environment(\.bubbleMenuWidth) private var menuWidth
    @FocusState private var field: Field?
    @Environment(\.daBinAccent) private var accent
    private enum Field: Hashable { case search, name }
    private enum ColorTarget: Hashable { case newProject, existing(String) }
    private struct Choice: Identifiable {
        let id: String
        let name: String
        let project: String?
        let all: Bool
    }

    init(state: AppState, selectedProject: String?, allowsAll: Bool = false,
         allSelected: Bool = false, allowsDrop: Bool = false, startCreating: Bool = false,
         validateSelection: @escaping () throws -> Void = {},
         onSelect: @escaping (String?, Bool) throws -> Void, onDismiss: @escaping () -> Void) {
        self.state = state; _workspace = ObservedObject(wrappedValue: state.workspace)
        self.selectedProject = selectedProject; self.allowsAll = allowsAll
        self.allSelected = allSelected; self.allowsDrop = allowsDrop
        self.validateSelection = validateSelection
        self.onSelect = onSelect; self.onDismiss = onDismiss
        _creating = State(initialValue: startCreating)
    }

    private var projects: [String] {
        state.projectNames
    }
    private var choices: [Choice] {
        var values = allowsAll ? [Choice(id: "all", name: "All projects", project: nil, all: true)] : []
        values.append(Choice(id: "unfiled", name: "Unfiled", project: nil, all: false))
        values += projects.map { Choice(id: "project:" + $0, name: $0, project: $0, all: false) }
        return values.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        let choosing = !creating && editingColor == nil
        let visibleChoices = choosing ? choices : []
        let bubble = workspaceStyle.usesRoundedSurfaces
        let viewport = viewportHeight
        let showsImport = allowsAll && state.route != .settings
        // Search, choices, divider, and three commands make five gaps. Share any space
        // left after one project row among the gaps before growing the scrollable list.
        let gapCount = CGFloat(5 + (showsImport ? 1 : 0) + (error == nil ? 0 : 1))
        let available = viewport.map { $0 - controlsHeightWithoutSpacing }
        let gap = choosing ? min(4, max(0, ((available ?? 180) - rowHeight) / gapCount)) : 4
        let choicesBudget = available.map { max(1, $0 - gap * gapCount) } ?? 180
        let bubbleChoicesHeight = min(choicesBudget, measuredChoiceHeight > 0 ? measuredChoiceHeight : choicesBudget)
        return VStack(alignment: .leading, spacing: bubble ? gap : 8) {
            if let editingColor { colorEditor(for: editingColor) }
            else if creating { creation }
            else {
                HStack(spacing: bubble ? 3 : 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                        ProjectSearchField(text: $query, wantsFocus: true,
                            move: moveHighlight, submit: selectHighlighted, cancel: onDismiss)
                            .frame(height: 22)
                    }.padding(.horizontal, bubble ? 12 : 9).padding(.vertical, 6)
                        .background {
                            if bubble { DaBinBubbleSurface(tint: accent, role: .command) }
                            else { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.soft) }
                        }
                    if bubble {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }.buttonStyle(DaBinMenuRowButtonStyle(grouped: true)).accessibilityLabel("Close project menu")
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: bubble ? .leading : .center, spacing: bubble ? 1 : 3) {
                            ForEach(visibleChoices) { choice in
                                ProjectPickerChoice(name: choice.name,
                                    selected: choice.all ? allSelected : !allSelected && choice.project == selectedProject,
                                    highlighted: highlighted == choice.id,
                                    symbol: choice.all ? "square.stack.3d.up" : choice.project == nil ? "tray" : "folder",
                                    colorHex: choice.project.flatMap { workspace.projectColorHex(for: $0) }
                                        ?? choice.project.map { _ in WorkspaceStore.defaultProjectColorHex },
                                    select: { select(id: choice.id) },
                                    editColor: choice.project.map { project in
                                        { beginEditingColor(.existing(project)) }
                                    },
                                    receive: allowsDrop && !choice.all ? { state.explorerInput.receive($0, project: choice.project) } : nil)
                                    .background {
                                        if bubble {
                                            GeometryReader { geometry in
                                                Color.clear.preference(key: ProjectChoiceHeight.self, value: ceil(geometry.size.height))
                                            }
                                        }
                                    }
                                    .id(choice.id)
                                    .anchorPreference(key: ProjectKeyboardRowBounds.self, value: .bounds) { anchor in
                                        choice.id == keyboardHighlight ? anchor : nil
                                    }
                            }
                            if visibleChoices.isEmpty {
                                Text("No matching projects").foregroundStyle(Palette.muted)
                                    .padding(.horizontal, bubble ? 12 : 0)
                                    .padding(.vertical, bubble ? 8 : 18)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            // One long search match may be several lines tall. Scroll only
                            // when the complete list exceeds the menu's available height.
                            bubble ? min(viewport ?? 180, proxy.size.height) : 0
                        } action: { measuredChoiceHeight = $0 }
                    }
                    .onPreferenceChange(ProjectChoiceHeight.self) { rowHeight = $0 }
                    .frame(height: bubble ? bubbleChoicesHeight : min(238, CGFloat(max(1, visibleChoices.count)) * 51 - 3))
                    .overlayPreferenceValue(ProjectKeyboardRowBounds.self) { anchor in
                        GeometryReader { geometry in
                            let viewport = ProjectKeyboardViewport(id: keyboardHighlight, size: geometry.size,
                                row: anchor.map { geometry[$0] })
                            Color.clear.onChange(of: viewport) { previous, current in
                                // Reveal only a previously visible keyboard choice. A resize
                                // must preserve the user's manually scrolled position.
                                let previousRowWasClipped = previous.row.map {
                                    $0.height > previous.size.height && $0.maxY > 0 && $0.minY < previous.size.height
                                } ?? false
                                if let id = current.id, previous.id == id, previous.size != current.size,
                                   previous.containsRow || previousRowWasClipped, !current.containsRow {
                                    Task { @MainActor in
                                        // Lazy rows may gain a text line at the new width.
                                        // Scroll after their new heights have been laid out.
                                        await Task.yield()
                                        guard keyboardHighlight == id else { return }
                                        proxy.scrollTo(id, anchor: .center)
                                    }
                                }
                            }
                        }.allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .accessibilityIdentifier("project-picker-choices")
                    .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
                }
                Divider().padding(.horizontal, bubble ? 5 : 0)
                Button { name = query; creating = true; error = nil; field = .name } label: {
                    Label("New project", systemImage: "folder.badge.plus")
                        .padding(.horizontal, bubble ? 10 : 0)
                        .frame(maxWidth: .infinity, minHeight: bubble ? 29 : 36, alignment: .leading)
                }.buttonStyle(DaBinMenuRowButtonStyle(grouped: bubble)).accessibilityIdentifier("project-picker-new")
                if showsImport {
                    Button {
                        let request: AIWorkSyncController.ProjectPickerRequest = selectedProject.map { .project($0) }
                            ?? (state.route == .settings ? .settings : .projects)
                        onDismiss()
                        state.showSettings()
                        if state.route == .settings { state.aiWorkSync.projectPickerRequest = request }
                    } label: {
                        Label("Choose Codex chats…", systemImage: "bubble.left.and.bubble.right")
                            .padding(.horizontal, bubble ? 10 : 0)
                            .frame(maxWidth: .infinity, minHeight: bubble ? 29 : 36, alignment: .leading)
                    }.buttonStyle(DaBinMenuRowButtonStyle(grouped: bubble))
                        .accessibilityIdentifier("project-picker-import-codex")
                }
                Button {
                    onDismiss()
                    state.presentProjectManagement(project: selectedProject)
                } label: {
                    Label("Manage projects…", systemImage: "folder.badge.gearshape")
                        .padding(.horizontal, bubble ? 10 : 0)
                        .frame(maxWidth: .infinity, minHeight: bubble ? 29 : 36, alignment: .leading)
                }.buttonStyle(DaBinMenuRowButtonStyle(grouped: bubble)).accessibilityIdentifier("project-picker-manage")
                Button {
                    onDismiss(); state.presentArchivedCards()
                } label: {
                    Label("Archived cards…", systemImage: "archivebox")
                        .padding(.horizontal, bubble ? 10 : 0)
                        .frame(maxWidth: .infinity, minHeight: bubble ? 29 : 36, alignment: .leading)
                }.buttonStyle(DaBinMenuRowButtonStyle(grouped: bubble)).accessibilityIdentifier("project-picker-archived")
            }
            if let error {
                Text(error).daBinFont(12).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("project-picker-error")
            }
        }.daBinFont(13).foregroundStyle(Palette.foreground)
            .padding(bubble && (creating || editingColor != nil) ? 16 : bubble ? 8 : 12)
            .frame(width: bubble ? BubbleMenuSizing.panelWidth(available: menuWidth,
                compact: creating || editingColor != nil ? 282 : 244, maximum: 360) : 288, alignment: .leading)
            .preference(key: BubbleMenuMinimumViewportHeight.self,
                        value: bubble && choosing ? ceil(controlsHeightWithoutSpacing + rowHeight) : 0)
            .onGeometryChange(for: CGFloat.self) { proxy in
                bubble && choosing ? max(0, proxy.size.height - bubbleChoicesHeight - gap * gapCount) : 0
            } action: { height in
                if height > 0 { controlsHeightWithoutSpacing = height }
            }
            .background {
                if !bubble { Palette.surface }
                else { DaBinBubbleSurface(tint: accent, role: .card) }
            }
            .onAppear { field = creating ? .name : .search; highlighted = choices.first(where: { $0.all ? allSelected : !allSelected && $0.project == selectedProject })?.id ?? choices.first?.id }
            .onDisappear { keyboardHighlight = nil }
            .onChange(of: query) { _, _ in error = nil; keyboardHighlight = nil; highlighted = choices.first?.id }
            .onMoveCommand { direction in
                guard editingColor == nil, !creating, direction == .up || direction == .down, !choices.isEmpty else { return }
                moveHighlight(direction == .down ? 1 : -1)
            }
            .onExitCommand {
                if editingColor != nil { finishEditingColor() }
                else if creating { creating = false; error = nil; field = .search }
                else { onDismiss() }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("Choose project")
    }

    private var creation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New project").daBinFont(18, weight: .semibold, design: .rounded)
            TextField("Client or project name", text: $name).modifier(ProjectEditorFieldStyle())
                .focused($field, equals: .name).onSubmit(create)
                .accessibilityLabel("New project name").accessibilityIdentifier("project-picker-name")
            VStack(alignment: .leading, spacing: 7) {
                Text("Project color").daBinFont(11, weight: .medium).foregroundStyle(Palette.muted)
                ProjectColorPresets(selectedHex: colorHex) { colorHex = $0 }
                Button { beginEditingColor(.newProject) } label: {
                    HStack(spacing: 7) {
                        Circle().fill(ProjectColorChoice.color(for: colorHex))
                            .overlay(Circle().strokeBorder(.secondary.opacity(0.65)))
                            .frame(width: 14, height: 14)
                        Text("Custom color…")
                        Spacer()
                        Text("#\(colorHex)").daBinFont(11, design: .monospaced)
                            .foregroundStyle(Palette.muted)
                    }.padding(.horizontal, workspaceStyle.usesRoundedSurfaces ? 10 : 0)
                        .frame(minHeight: 28).contentShape(Rectangle())
                }.buttonStyle(DaBinMenuRowButtonStyle())
                    .accessibilityLabel("Custom project color")
                    .accessibilityValue("#\(colorHex)")
                    .accessibilityIdentifier("project-color-custom")
            }
            HStack {
                ProjectEditorButton("Cancel") { creating = false; error = nil; field = .search }
                Spacer()
                ProjectEditorButton("Create project", primary: true, action: create)
                    .accessibilityIdentifier("project-picker-create")
            }
        }.padding(4)
    }
    private func beginEditingColor(_ target: ColorTarget) {
        error = nil
        field = nil
        editingColor = target
    }

    private func finishEditingColor() {
        error = nil
        editingColor = nil
        field = creating ? .name : .search
    }

    private func colorEditor(for target: ColorTarget) -> some View {
        let initialHex: String
        switch target {
        case .newProject: initialHex = colorHex
        case let .existing(project):
            initialHex = workspace.projectColorHex(for: project) ?? WorkspaceStore.defaultProjectColorHex
        }
        return ProjectColorEditor(initialHex: initialHex, onApply: { hex in
            switch target {
            case .newProject:
                colorHex = hex
            case let .existing(project):
                do {
                    try validateSelection()
                    guard state.projectNames.contains(project) else {
                        throw WorkspaceError.unavailable("This project is no longer available in the picker.")
                    }
                    try workspace.setProjectColor(hex: hex, for: project)
                } catch {
                    self.error = error.localizedDescription
                    return
                }
            }
            finishEditingColor()
        }, onCancel: finishEditingColor)
        .id(target)
    }

    private func moveHighlight(_ step: Int) {
        let visible = choices
        guard !creating, !visible.isEmpty else { return }
        let index = visible.firstIndex(where: { $0.id == highlighted }) ?? (step > 0 ? -1 : visible.count)
        let id = visible[min(visible.count - 1, max(0, index + step))].id
        error = nil
        highlighted = id
        keyboardHighlight = id
    }
    private func selectHighlighted() {
        guard let highlighted else { return }
        select(id: highlighted)
    }
    private func select(id: String) {
        // The list can change while it is open. File only to the exact row the user chose.
        guard let choice = choices.first(where: { $0.id == id }) else {
            error = "That project is no longer available. Choose another project."
            return
        }
        do { try validateSelection(); try onSelect(choice.project, choice.all); onDismiss() }
        catch { self.error = error.localizedDescription }
    }
    private func create() {
        if let message = ProjectNamePolicy.validationMessage(name, existing: state.allProjectNames) { error = message; return }
        let value = ProjectNamePolicy.normalized(name)
        do {
            // Browsing can become blocked while this panel is already open.
            // Refuse before creating a marker; filing panels keep their own policy.
            try validateSelection()
            try workspace.createProject(name: value, colorHex: colorHex)
            do { try validateSelection(); try onSelect(value, false); onDismiss() }
            catch {
                creating = false; query = value; highlighted = "project:" + value; field = .search
                self.error = "Project created. Filing needs another try: " + error.localizedDescription
            }
        } catch { self.error = error.localizedDescription }
    }
}

/// AppKit's field editor consumes arrow keys before SwiftUI's onMoveCommand.
/// Handle only picker navigation commands here; ordinary editing and Tab retain
/// the native responder chain and never require global keyboard monitoring.
@MainActor struct ProjectSearchField: NSViewRepresentable {
    @Binding var text: String
    let wantsFocus: Bool
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void
    var placeholder = "Find a project"
    var accessibilityID = "project-picker-search"

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.setAccessibilityLabel("Search projects")
        field.setAccessibilityIdentifier(accessibilityID)
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.wantsSearchFocus = wantsFocus
        field.requestInitialFocusIfNeeded()
    }

    final class SearchField: NSTextField {
        var wantsSearchFocus = false
        private var requestedFocus = false
        private var queuedFocus = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            requestInitialFocusIfNeeded()
        }
        func requestInitialFocusIfNeeded() {
            guard wantsSearchFocus else { requestedFocus = false; return }
            guard !requestedFocus, !queuedFocus, window != nil else { return }
            queuedFocus = true
            // SwiftUI ends the removed creation field's editing after mounting
            // this view. Request once after that cleanup, never on each update.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.queuedFocus = false
                guard self.wantsSearchFocus, !self.requestedFocus, let window = self.window,
                      window.isVisible else { return }
                self.requestedFocus = window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ProjectSearchField
        init(parent: ProjectSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch NSStringFromSelector(commandSelector) {
            case "moveDown:": parent.move(1); return true
            case "moveUp:": parent.move(-1); return true
            case "insertNewline:": parent.submit(); return true
            case "cancelOperation:": parent.cancel(); return true
            default: return false
            }
        }
    }
}

@MainActor private struct ProjectPickerChoice: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let name: String
    let selected: Bool
    let highlighted: Bool
    let symbol: String
    let colorHex: String?
    let select: () -> Void
    let editColor: (() -> Void)?
    let receive: (([NSItemProvider]) -> Bool)?
    @State private var targeted = false
    @Environment(\.daBinAccent) private var accent
    var body: some View {
        let bubble = workspaceStyle.usesRoundedSurfaces
        let projectColor = colorHex.map(ProjectColorChoice.color(for:))
        HStack(spacing: bubble ? 2 : 4) {
            Button(action: select) {
                HStack(spacing: bubble ? 6 : 10) {
                    Image(systemName: symbol)
                        .frame(width: bubble ? 16 : 28, height: bubble ? 16 : 28)
                        .foregroundStyle(projectColor ?? Palette.muted)
                        .background {
                            if !bubble {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill((projectColor ?? Palette.background).opacity(projectColor == nil ? 1 : 0.13))
                            }
                        }
                    Text(name)
                        .lineLimit(bubble ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if selected {
                        Image(systemName: "checkmark").fontWeight(.semibold)
                            .foregroundStyle(accent).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: bubble ? 20 : 36, alignment: .leading)
                .padding(.horizontal, bubble ? 12 : 6)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(DaBinMenuRowButtonStyle(highlighted: selected || highlighted || targeted, grouped: bubble))
            .environment(\.daBinAccent, projectColor ?? accent)
            .accessibilityLabel("Project \(name)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let editColor, let colorHex {
                Button(action: editColor) {
                    Image(systemName: "paintpalette").font(.system(size: 13, weight: .medium))
                        .frame(width: bubble ? 26 : 32, height: bubble ? 26 : 32)
                        .background {
                            if bubble { DaBinBubbleSurface(tint: ProjectColorChoice.color(for: colorHex), role: .orb) }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .foregroundStyle(Palette.muted)
                    .accessibilityLabel("Change color for project \(name)")
                    .accessibilityValue("#\(colorHex)")
                    .accessibilityIdentifier("project-color-edit-\(name)")
                    .buddyHelp("Change project color")
            }
        }
        .background {
            if !bubble {
                RoundedRectangle(cornerRadius: 9).fill(targeted ? accent.opacity(0.12) : selected || highlighted ? Palette.soft : Color.clear)
            }
        }
        .onDrop(of: receive == nil ? [] : ExplorerTransfer.acceptedTypeIdentifiers, isTargeted: $targeted) { receive?($0) ?? false }
    }
}

/// The capture type, priority and actions wrap after the project and timestamp.
@MainActor struct CaptureProjectPriorityHeader<Status: View>: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    let category: String
    var showsProject = true
    @ViewBuilder let status: () -> Status

    var body: some View {
        BuddyActionFlow(spacing: 6) {
            if showsProject {
                ProjectReceiptLayout {
                    CaptureProjectPickerButton(state: state, capture: capture, inlineReceipt: true)
                        .accessibilityIdentifier("capture-project-picker-\(capture.id.uuidString)")
                    receipt
                }
            } else {
                receipt
            }
            CaptureReceiptCategory(capture: capture, category: category)
            CaptureTaskPriorityTag(capture: capture)
            if showsProject && state.workspace.isCaptureArchived(capture, in: state.store.captures) {
                Label("Archived", systemImage: "archivebox")
                    .daBinFont(10, weight: .medium).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("capture-archived-" + capture.id.uuidString)
            }
            status()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-project-priority-\(capture.id.uuidString)")
    }
    @ViewBuilder private var receipt: some View {
        if workspaceStyle.usesRoundedSurfaces {
            // Capture boards already group receipts by day. Keep the precise
            // civil date available to VoiceOver and hover without widening a card.
            Text(captureClock(capture))
                .font(.system(size: zoom.fontSize(11))).monospacedDigit().foregroundStyle(Palette.muted)
                .accessibilityLabel(captureReceiptText(capture, includeWeekday: true))
                .accessibilityIdentifier("capture-receipt-time-" + capture.id.uuidString)
                .buddyHelp(captureReceiptText(capture, includeWeekday: true))
        } else {
            CaptureReceiptView(capture: capture, category: category, showsCategory: false).allowsHitTesting(false)
        }
    }

}

@MainActor struct CaptureProjectPickerButton: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    private let inlineReceipt: Bool
    @ObservedObject private var workspace: WorkspaceStore
    @State private var presented = false
    @FocusState private var focused: Bool

    init(state: AppState, capture: Capture, inlineReceipt: Bool = false) {
        self.inlineReceipt = inlineReceipt
        self.state = state
        self.capture = capture
        _workspace = ObservedObject(wrappedValue: state.workspace)
    }

    private var projectName: String? { ExplorerQuery.project(of: capture, in: state.store.captures) }
    private var colorHex: String? {
        projectName.map { workspace.projectColorHex(for: $0) ?? WorkspaceStore.defaultProjectColorHex }
    }

    @ViewBuilder
    var body: some View {
        if capture.parentTaskID != nil {
            ProjectChipLabel(name: projectName, colorHex: colorHex, inherited: true)
                .buddyHelp("Inherited from the parent task")
        } else {
            Button { presented.toggle() } label: {
                HStack(spacing: 5) {
                    if inlineReceipt && workspaceStyle.usesRoundedSurfaces {
                        Text(projectName ?? "Unfiled")
                            .font(.system(size: zoom.fontSize(11), weight: .semibold))
                            .foregroundStyle(colorHex.map { ThemeSettings.accentColor(for: $0) } ?? Palette.foreground)
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(Palette.muted).accessibilityHidden(true)
                    } else {
                        ProjectChipLabel(name: projectName, colorHex: colorHex, showsDisclosure: workspaceStyle.usesRoundedSurfaces)
                        if workspaceStyle == .classic {
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.muted)
                        }
                    }
                }.frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).focused($focused)
                .accessibilityLabel("Project").accessibilityValue(projectName ?? "Unfiled")
                .buddyHelp("File this capture to a project")
                .daBinPopover(isPresented: $presented, arrowEdge: .bottom, floatingChoices: true, handlesMenuKeys: true) {
                    ProjectPickerPanel(state: state, selectedProject: capture.projectName, onSelect: { name, _ in
                        try state.store.setOrganization(capture, pinned: capture.isPinned, projectName: name)
                    }, onDismiss: { presented = false; focused = true })
                        .hoverTooltips()
                }
        }
    }
}
