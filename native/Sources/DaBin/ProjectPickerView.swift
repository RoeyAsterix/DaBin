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
            if workspaceStyle == .bubble { DaBinBubbleSurface(tint: color, role: .control) }
            else { Capsule().fill(color.opacity(name == nil ? 0.06 : 0.12)) }
        }
        .overlay(Capsule().strokeBorder(workspaceStyle == .bubble ? .clear : color.opacity(name == nil ? 0.3 : 0.62), lineWidth: 1))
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
                if workspaceStyle == .bubble {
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
            if workspaceStyle == .bubble && enabled { pointerInside = inside }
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
        let visibleChoices = creating || editingColor != nil ? [] : choices
        let bubble = workspaceStyle == .bubble
        return VStack(alignment: .leading, spacing: bubble ? 4 : 8) {
            if bubble && !creating && editingColor == nil {
                HStack(spacing: 8) {
                    Text(allowsAll ? "Choose project" : "Move to project").font(.system(size: 11, weight: .semibold))
                    Button(action: onDismiss) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain).accessibilityLabel("Close project menu")
                }.padding(.horizontal, 10).padding(.vertical, 5)
                    .background { DaBinBubbleSurface(tint: accent, role: .control) }
            }
            if let editingColor { colorEditor(for: editingColor) }
            else if creating { creation }
            else {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                    ProjectSearchField(text: $query, wantsFocus: true,
                        move: moveHighlight, submit: selectHighlighted, cancel: onDismiss)
                        .frame(height: 22)
                }.padding(.horizontal, 9).padding(.vertical, 6)
                .background {
                    if workspaceStyle == .bubble { DaBinBubbleSurface(tint: accent, role: .control) }
                    else { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.soft) }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: workspaceStyle == .bubble ? .leading : .center, spacing: 3) {
                            ForEach(visibleChoices) { choice in
                                ProjectPickerChoice(name: choice.name,
                                    selected: choice.all ? allSelected : !allSelected && choice.project == selectedProject,
                                    highlighted: highlighted == choice.id,
                                    symbol: choice.all ? "square.stack.3d.up" : choice.project == nil ? "tray" : "folder",
                                    colorHex: choice.project.flatMap { workspace.projectColorHex(for: $0) }
                                        ?? choice.project.map { _ in WorkspaceStore.defaultProjectColorHex },
                                    select: { select(choice) },
                                    editColor: choice.project.map { project in
                                        { beginEditingColor(.existing(project)) }
                                    },
                                    receive: allowsDrop && !choice.all ? { state.explorerInput.receive($0, project: choice.project) } : nil)
                                    .id(choice.id)
                            }
                            if visibleChoices.isEmpty {
                                Text("No matching projects").foregroundStyle(Palette.muted)
                                    .frame(maxWidth: .infinity).padding(.vertical, 18)
                            }
                        }
                    }
                    // A popover asks its replacement content for an ideal height.
                    // Give the lazy list room to show its rows when returning from color editing.
                    .frame(height: min(bubble ? 173 : 238, CGFloat(max(1, visibleChoices.count)) * (bubble ? 34 : 51) - 3))
                        .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
                }
                if !bubble { Divider() }
                Button { name = query; creating = true; error = nil; field = .name } label: {
                    Label("New project", systemImage: "folder.badge.plus")
                        .padding(.horizontal, bubble ? 10 : 0)
                        .frame(maxWidth: bubble ? nil : .infinity, minHeight: bubble ? 27 : 36, alignment: .leading)
                }.buttonStyle(DaBinMenuRowButtonStyle()).accessibilityIdentifier("project-picker-new")
                Button {
                    onDismiss()
                    state.presentProjectManagement(project: selectedProject)
                } label: {
                    Label("Manage projects…", systemImage: "folder.badge.gearshape")
                        .padding(.horizontal, bubble ? 10 : 0)
                        .frame(maxWidth: bubble ? nil : .infinity, minHeight: bubble ? 27 : 36, alignment: .leading)
                }.buttonStyle(DaBinMenuRowButtonStyle()).accessibilityIdentifier("project-picker-manage")
                Button {
                    onDismiss(); state.presentArchivedCards()
                } label: {
                    Label("Archived cards…", systemImage: "archivebox")
                        .padding(.horizontal, bubble ? 10 : 0)
                        .frame(maxWidth: bubble ? nil : .infinity, minHeight: bubble ? 27 : 36, alignment: .leading)
                }.buttonStyle(DaBinMenuRowButtonStyle()).accessibilityIdentifier("project-picker-archived")
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("project-picker-error")
            }
        }.font(.system(size: 13)).foregroundStyle(Palette.foreground)
            .padding(bubble ? 4 : 12).frame(width: bubble ? 216 : 288, alignment: .leading).background(workspaceStyle == .bubble ? Color.clear : Palette.surface)
            .onAppear { field = creating ? .name : .search; highlighted = choices.first(where: { $0.all ? allSelected : !allSelected && $0.project == selectedProject })?.id ?? choices.first?.id }
            .onChange(of: query) { _, _ in highlighted = choices.first?.id }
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
            Text("New project").font(.system(size: 18, weight: .semibold, design: .rounded))
            TextField("Client or project name", text: $name).textFieldStyle(.roundedBorder)
                .focused($field, equals: .name).onSubmit(create)
                .accessibilityLabel("New project name").accessibilityIdentifier("project-picker-name")
            VStack(alignment: .leading, spacing: 7) {
                Text("Project color").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                ProjectColorPresets(selectedHex: colorHex) { colorHex = $0 }
                Button { beginEditingColor(.newProject) } label: {
                    HStack(spacing: 7) {
                        Circle().fill(ProjectColorChoice.color(for: colorHex))
                            .overlay(Circle().strokeBorder(.secondary.opacity(0.65)))
                            .frame(width: 14, height: 14)
                        Text("Custom color…")
                        Spacer()
                        Text("#\(colorHex)").font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.muted)
                    }.frame(minHeight: 28).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("Custom project color")
                    .accessibilityValue("#\(colorHex)")
                    .accessibilityIdentifier("project-color-custom")
            }
            HStack {
                Button("Cancel") { creating = false; error = nil; field = .search }
                Spacer()
                Button("Create project", action: create).buttonStyle(.borderedProminent).tint(accent)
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
        guard !creating, !choices.isEmpty else { return }
        let index = choices.firstIndex(where: { $0.id == highlighted }) ?? 0
        highlighted = choices[min(choices.count - 1, max(0, index + step))].id
    }
    private func selectHighlighted() {
        if let choice = choices.first(where: { $0.id == highlighted }) ?? choices.first { select(choice) }
    }
    private func select(_ choice: Choice) {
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
@MainActor private struct ProjectSearchField: NSViewRepresentable {
    @Binding var text: String
    let wantsFocus: Bool
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.placeholderString = "Find a project"
        field.setAccessibilityLabel("Search projects")
        field.setAccessibilityIdentifier("project-picker-search")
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
        HStack(spacing: 4) {
            Button(action: select) {
                HStack(spacing: workspaceStyle == .bubble ? 5 : 10) {
                Image(systemName: symbol).frame(width: workspaceStyle == .bubble ? 16 : 28, height: workspaceStyle == .bubble ? 16 : 28)
                        .foregroundStyle(colorHex.map(ProjectColorChoice.color(for:)) ?? Palette.muted)
                        .background(workspaceStyle == .bubble ? .clear : (colorHex.map(ProjectColorChoice.color(for:)) ?? Palette.background).opacity(colorHex == nil ? 1 : 0.13),
                                    in: RoundedRectangle(cornerRadius: 7))
                Text(name).lineLimit(2).frame(maxWidth: workspaceStyle == .bubble ? nil : .infinity, alignment: .leading)
                if selected { Image(systemName: "checkmark").foregroundStyle(accent) }
                }.frame(maxWidth: workspaceStyle == .bubble ? nil : .infinity, minHeight: workspaceStyle == .bubble ? 26 : 36).padding(.horizontal, workspaceStyle == .bubble ? 10 : 6).padding(.vertical, workspaceStyle == .bubble ? 2 : 6).contentShape(Rectangle())
            }.buttonStyle(DaBinMenuRowButtonStyle())
                .environment(\.daBinAccent, colorHex.map(ProjectColorChoice.color(for:)) ?? accent)
                .accessibilityLabel("Project \(name)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            if let editColor, let colorHex {
                Button(action: editColor) {
                    Image(systemName: "paintpalette").font(.system(size: 13, weight: .medium))
                        .frame(width: workspaceStyle == .bubble ? 26 : 32, height: workspaceStyle == .bubble ? 26 : 32)
                        .background {
                            if workspaceStyle == .bubble { DaBinBubbleSurface(tint: ProjectColorChoice.color(for: colorHex), role: .orb) }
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
                if workspaceStyle == .bubble {
                    if targeted || highlighted {
                        DaBinBubbleShape(role: .control).strokeBorder(accent.opacity(0.66), lineWidth: 1)
                    }
                } else {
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
                    CaptureProjectPickerButton(state: state, capture: capture)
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
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("capture-archived-" + capture.id.uuidString)
            }
            status()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-project-priority-\(capture.id.uuidString)")
    }
    @ViewBuilder private var receipt: some View {
        if workspaceStyle == .bubble {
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
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject private var workspace: WorkspaceStore
    @State private var presented = false
    @FocusState private var focused: Bool

    init(state: AppState, capture: Capture) {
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
                    ProjectChipLabel(name: projectName, colorHex: colorHex, showsDisclosure: workspaceStyle == .bubble)
                    if workspaceStyle == .classic {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.muted)
                    }
                }.frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).focused($focused)
                .accessibilityLabel("Project").accessibilityValue(projectName ?? "Unfiled")
                .buddyHelp("File this capture to a project")
                .daBinPopover(isPresented: $presented, arrowEdge: .bottom, floatingChoices: true) {
                    ProjectPickerPanel(state: state, selectedProject: capture.projectName, onSelect: { name, _ in
                        try state.store.setOrganization(capture, pinned: capture.isPinned, projectName: name)
                    }, onDismiss: { presented = false; focused = true })
                        .hoverTooltips()
                }
        }
    }
}
