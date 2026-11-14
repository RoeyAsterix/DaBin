import SwiftUI

extension View {
    /// The popover retains its system anchoring, outside-click dismissal and key
    /// loop. The content shares the window palette and a short entrance motion.
    func daBinPopover<Panel: View>(
        isPresented: Binding<Bool>, arrowEdge: Edge = .top, floatingChoices: Bool = false,
        returnClosesForm: Bool = false, @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        modifier(DaBinPopoverAnchor(presented: isPresented, edge: arrowEdge, options: floatingChoices, returnClosesForm: returnClosesForm, panel: content))
    }
}

private struct BubbleMenuHostKey: EnvironmentKey { static let defaultValue = false }
private struct BubbleMenuNavigation {
    let selected: Binding<UUID?>
    let dismiss: () -> Void
    let push: (String, AnyView) -> Void
}

private struct BubbleMenuNavigationKey: EnvironmentKey {
    static let defaultValue: BubbleMenuNavigation? = nil
}
private extension EnvironmentValues {
    var hasBubbleMenuHost: Bool {
        get { self[BubbleMenuHostKey.self] }
        set { self[BubbleMenuHostKey.self] = newValue }
    }
    var bubbleMenuNavigation: BubbleMenuNavigation? {
        get { self[BubbleMenuNavigationKey.self] }
        set { self[BubbleMenuNavigationKey.self] = newValue }
    }
}

/// SwiftUI exposes the original Button action directly to VoiceOver even
/// when a primitive style renders a custom control. Route dismissal through
/// the action itself so pointer, keyboard and accessibility agree.
struct DaBinMenuAction<LabelView: View>: View {
    @Environment(\.bubbleMenuNavigation) private var navigation
    var role: ButtonRole?
    let action: () -> Void
    @ViewBuilder let label: () -> LabelView

    init(role: ButtonRole? = nil, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> LabelView) {
        self.role = role
        self.action = action
        self.label = label
    }

    init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void)
        where LabelView == Label<Text, Image> {
        self.init(role: role, action: action) { Label(title, systemImage: systemImage) }
    }

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) where LabelView == Text {
        self.init(role: role, action: action) { Text(title) }
    }

    var body: some View {
        Button(role: role) {
            navigation?.dismiss()
            action()
        } label: { label() }
    }
}

private struct BubbleMenuRequest {
    let id: UUID
    let anchor: Anchor<CGRect>
    let panel: AnyView
    let preferredEdge: Edge
    let dismiss: () -> Void
    var formIsPresented: (() -> Bool)?
}

private struct BubbleMenuPreference: PreferenceKey {
    static let defaultValue: [BubbleMenuRequest] = []
    static func reduce(value: inout [BubbleMenuRequest], nextValue: () -> [BubbleMenuRequest]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// The board resolves an anchor in its own coordinate space so a row in
    /// a scrolling card can show options beyond that card's clipping region.
    func daBinBubbleMenuHost(formPresented: Binding<Bool>? = nil, returnClosesForm: Bool = false) -> some View {
        environment(\.hasBubbleMenuHost, true)
            .overlayPreferenceValue(BubbleMenuPreference.self) { requests in
                BubbleMenuOverlay(request: requests.last)
                    .background {
                        if let formPresented, requests.isEmpty {
                            BubbleMenuKeyboard(targets: [], selected: nil, isPresented: { formPresented.wrappedValue },
                                dismiss: { formPresented.wrappedValue = false }, formOnly: true, returnClosesForm: returnClosesForm)
                                .frame(width: 0, height: 0).accessibilityHidden(true)
                        }
                    }
            }
    }
}

private struct BubbleMenuCurrentIDKey: EnvironmentKey { static let defaultValue: UUID? = nil }

private struct BubbleMenuRevealKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
private extension EnvironmentValues {
    var activeBubbleMenuID: UUID? {
        get { self[BubbleMenuCurrentIDKey.self] }
        set { self[BubbleMenuCurrentIDKey.self] = newValue }
    }

    var bubbleMenuReveal: CGFloat {
        get { self[BubbleMenuRevealKey.self] }
        set { self[BubbleMenuRevealKey.self] = newValue }
    }
}

private struct BubbleMenuReveal: AnimatableModifier {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.bubbleMenuReveal, progress)
    }
}

private struct BubbleMenuOverlay: View {
    let request: BubbleMenuRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.daBinWorkspaceStyle) private var style

    var body: some View {
        ZStack {
            if let request {
                GeometryReader { bounds in
                    BubbleMenuLayer(request: request, anchor: bounds[request.anchor], board: bounds.size)
                }
                .id(request.id)
                .transition(reduceMotion ? .identity : .modifier(
                    active: BubbleMenuReveal(progress: 0), identity: BubbleMenuReveal(progress: 1)))
            }
        }
        .animation(reduceMotion || style != .bubble ? nil :
            (request == nil ? DaBinBubbleMotion.release : DaBinBubbleMotion.settle), value: request?.id)
        // Leave the board interactive immediately, including while SwiftUI
        // renders the outgoing transition and returns the originating focus.
        .environment(\.activeBubbleMenuID, request?.id)
        .allowsHitTesting(request != nil)
        .accessibilityHidden(request == nil)
    }
}

// SwiftUI popovers can stay visible while their presenting board owns key
// events. Keep their precise opener instead of using the application's main window.
private final class BubblePopoverOwner {
    weak var window: NSWindow?
}
private struct BubblePopoverOwnerKey: EnvironmentKey {
    static let defaultValue: BubblePopoverOwner? = nil
}
private extension EnvironmentValues {
    var bubblePopoverOwner: BubblePopoverOwner? {
        get { self[BubblePopoverOwnerKey.self] }
        set { self[BubblePopoverOwnerKey.self] = newValue }
    }
}
private struct BubblePopoverAnchorWindow: NSViewRepresentable {
    let owner: BubblePopoverOwner

    final class Anchor: NSView {
        weak var owner: BubblePopoverOwner?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            owner?.window = window
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.owner = owner
        return anchor
    }
    func updateNSView(_ anchor: Anchor, context: Context) { owner.window = anchor.window }
}

private struct DaBinPopoverAnchor<Panel: View>: ViewModifier {
    @Binding var presented: Bool
    let edge: Edge
    let options: Bool
    let returnClosesForm: Bool
    @ViewBuilder let panel: () -> Panel
    @State private var id = UUID()
    @State private var owner = BubblePopoverOwner()
    @Environment(\.hasBubbleMenuHost) private var hasHost
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let inline = options && hasHost && style == .bubble
        // Always apply the same modifiers to the originating control. Its
        // keyboard focus and its enclosing native text editor survive a switch.
        content
            .background {
                if style == .bubble && !inline {
                    BubblePopoverAnchorWindow(owner: owner).frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            .popover(isPresented: Binding(get: { presented && !inline }, set: { if !inline { presented = $0 } }),
                     arrowEdge: edge) {
                DaBinPopoverSurface(content: panel().daBinBubbleMenuHost(
                    formPresented: style == .bubble ? $presented : nil,
                    returnClosesForm: returnClosesForm))
                    .environment(\.bubblePopoverOwner, owner)
                    .environment(\.daBinWorkspaceStyle, style)
                    .environment(\.daBinAccent, accent)
                    .environment(\.colorScheme, scheme)
            }
            .anchorPreference(key: BubbleMenuPreference.self, value: .bounds) { anchor in
                guard inline && presented else { return [] }
                let presentationID = id
                return [BubbleMenuRequest(id: presentationID, anchor: anchor,
                    panel: AnyView(panel().environment(\.daBinWorkspaceStyle, style)
                        .environment(\.daBinAccent, accent).environment(\.colorScheme, scheme)),
                    preferredEdge: edge, dismiss: { presented = false },
                    formIsPresented: { presented && id == presentationID })]
            }
            .onChange(of: presented) { _, open in if !open { id = UUID() } }
            .onDisappear { if presented { presented = false } }
    }
}

/// Overlay geometry is determined by the actual rows and available space.
/// Long menus scroll within the board; a short menu leaves the card visible.
private struct BubbleMenuLayer: View {
    let request: BubbleMenuRequest
    let anchor: CGRect
    let board: CGSize
    @State private var panelSize: CGSize = .zero
    @Environment(\.bubbleMenuReveal) private var reveal
    @Environment(\.activeBubbleMenuID) private var activeID
    private var widthLimit: CGFloat { max(1, min(320, board.width - 16)) }

    var body: some View {
        let roomBelow = max(1, board.height - anchor.maxY - 8)
        let roomAbove = max(1, anchor.minY - 8)
        let preferredAbove = request.preferredEdge == .top
        let above = preferredAbove ? (panelSize.height <= roomAbove || roomAbove > roomBelow)
                                   : (panelSize.height > roomBelow && roomAbove > roomBelow)
        let w = min(widthLimit, max(1, panelSize.width))
        // A calendar may fit the board but not either side of its trigger.
        // Slide it inside the viewport so its last row and actions stay visible.
        // Larger menus use this same bounded viewport and can scroll.
        let h = min(max(1, board.height - 8), max(1, panelSize.height))
        let x = max(5, min(anchor.midX > board.width / 2 ? anchor.maxX - w : anchor.minX, board.width - w - 5))
        let preferredY = above ? anchor.minY - 4 - h : anchor.maxY + 4
        let y = max(4, min(preferredY, board.height - h - 4))
        let offscreen = !CGRect(origin: .zero, size: board).intersects(anchor)
        let pivot = UnitPoint(x: min(1, max(0, (anchor.midX - x) / w)),
                              y: min(1, max(0, (anchor.midY - y) / h)))
        let remaining = 1 - reveal

        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.46 * min(1, max(0, reveal))).contentShape(Rectangle())
                .onTapGesture(perform: request.dismiss).accessibilityHidden(true)
            ScrollView(.vertical) {
                request.panel
                    .background {
                        if let formIsPresented = request.formIsPresented, activeID == request.id {
                            // SwiftUI keeps the outgoing form mounted during its close animation.
                            // It must release keyboard input as soon as the binding closes.
                            BubbleMenuKeyboard(targets: [], selected: nil, isPresented: formIsPresented,
                                dismiss: request.dismiss, formOnly: true)
                                .frame(width: 0, height: 0).accessibilityHidden(true)
                        }
                    }
                    .accessibilityHidden(activeID != request.id)
                    .environment(\.opaqueBubbleMenuFaces, true)
                    .fixedSize(horizontal: true, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: w, height: h, alignment: .topLeading)
            .scaleEffect(x: 1 - 0.11 * remaining, y: 1 - 0.21 * remaining, anchor: pivot)
            .opacity(min(1, max(0, reveal)))
            .offset(x: x, y: y + (above ? 5 : -5) * remaining)
            .onExitCommand(perform: request.dismiss)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilitySortPriority(100)
        }
        .allowsHitTesting(activeID == request.id)
        .accessibilityHidden(activeID != request.id)
        .onChange(of: offscreen, initial: true) { _, removed in if removed { request.dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in request.dismiss() }
    }
}

private struct BubbleMenuFocusTarget {
    let id: UUID
    let focus: () -> Void
    let activate: () -> Void
}
private struct BubbleMenuFocusOptions: PreferenceKey {
    static let defaultValue: [BubbleMenuFocusTarget] = []
    static func reduce(value: inout [BubbleMenuFocusTarget], nextValue: () -> [BubbleMenuFocusTarget]) {
        value.append(contentsOf: nextValue())
    }
}

private struct BubbleMenuLabelLayout: Layout {
    private func proposal(for subview: LayoutSubview, width: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: min(subview.sizeThatFits(.unspecified).width, width ?? 248, 248), height: nil)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let label = subviews.first else { return .zero }
        return label.sizeThatFits(self.proposal(for: label, width: proposal.width))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

private struct BubbleMenuButtonStyle: PrimitiveButtonStyle {
    let dismiss: () -> Void
    @Binding var selected: UUID?

    func makeBody(configuration: Configuration) -> some View {
        Option(configuration: configuration, dismiss: dismiss, selected: $selected)
    }

    private struct Option: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let dismiss: () -> Void
        @Binding var selected: UUID?
        @Environment(\.isEnabled) private var enabled
        @Environment(\.daBinAccent) private var accent
        @State private var id = UUID()
        @FocusState private var focused: Bool
        @State private var hovered = false

        private func activate() {
            guard enabled else { return }
            dismiss()
            configuration.trigger()
        }

        var body: some View {
            Button(role: configuration.role, action: activate) {
                BubbleMenuLabelLayout { configuration.label }
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(configuration.role == .destructive ? Palette.task : Palette.foreground)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background {
                        DaBinBubbleShape(role: .control).fill(Palette.bubbleBackdrop.opacity(0.92))
                        DaBinBubbleSurface(tint: accent, role: .control)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .id(id)
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.54)
            .brightness(enabled && (selected == id || focused || hovered) ? 0.085 : 0)
            .onChange(of: focused) { _, hasFocus in if hasFocus { selected = id } }
            .preference(key: BubbleMenuFocusOptions.self, value: enabled ? [
                BubbleMenuFocusTarget(id: id, focus: { selected = id; focused = true }, activate: activate)
            ] : [])
        }
    }
}

private struct BubbleMenuPanel<Options: View>: View {
    let title: String
    let dismiss: () -> Void
    let isPresented: () -> Bool
    @ViewBuilder let options: () -> Options
    private struct Page: Identifiable {
        let id = UUID()
        let title: String
        let content: AnyView
    }

    @State private var pages: [Page] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: UUID?
    @Environment(\.daBinAccent) private var accent

    private func goBackOrDismiss() {
        if pages.isEmpty { dismiss() } else {
            selected = nil
            pages.removeLast()
        }
    }

    var body: some View {
        let motionEnabled = !reduceMotion
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if !pages.isEmpty {
                    Button(action: goBackOrDismiss) { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain).accessibilityLabel("Back to previous menu")
                }
                Text(pages.last?.title ?? title).font(.system(size: 11, weight: .semibold))
                Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                    .buttonStyle(.plain).accessibilityLabel("Close menu")
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background { DaBinBubbleSurface(tint: accent, role: .control) }
            VStack(alignment: .leading, spacing: 3) {
                if let page = pages.last { page.content.id(page.id) } else { options() }
            }
                .buttonStyle(BubbleMenuButtonStyle(dismiss: dismiss, selected: $selected))
                .labelStyle(.titleAndIcon)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: reduceMotion ? nil : pages.last?.id) { rows, scale in
                    rows.scaleEffect(motionEnabled ? scale : 1, anchor: .topLeading)
                } keyframes: { _ in
                    LinearKeyframe(0.97, duration: 0.045)
                    SpringKeyframe(1, duration: 0.24, spring: .snappy)
                }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(3)
        .environment(\.bubbleMenuNavigation, BubbleMenuNavigation(selected: $selected, dismiss: dismiss) { title, content in
            selected = nil
            pages.append(Page(title: title, content: content))
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pages.last?.title ?? title)
        .accessibilityIdentifier("bubble-action-menu")
        .overlayPreferenceValue(BubbleMenuFocusOptions.self) { targets in
            BubbleMenuKeyboard(targets: targets, selected: selected, isPresented: isPresented, dismiss: goBackOrDismiss)
                .id(pages.last?.id)
                .frame(width: 0, height: 0)
        }
    }
}

/// A menu handles only its window's keys or its own popover opener's keys.
/// Child text editors retain their native input and marked-text behavior.
private struct BubbleMenuKeyboard: NSViewRepresentable {
    @Environment(\.bubblePopoverOwner) private var owner
    let targets: [BubbleMenuFocusTarget]
    let selected: UUID?
    let isPresented: () -> Bool
    let dismiss: () -> Void
    var formOnly = false
    var returnClosesForm = false

    func makeNSView(context: Context) -> KeyboardView { KeyboardView() }
    func updateNSView(_ view: KeyboardView, context: Context) {
        view.popoverOwner = owner
        view.formOnly = formOnly
        view.returnClosesForm = returnClosesForm
        view.targets = targets
        if let selected, targets.contains(where: { $0.id == selected }) { view.selected = selected }
        else if !targets.contains(where: { $0.id == view.selected }) { view.selected = nil }
        view.isPresented = isPresented
        view.dismiss = dismiss
        view.focusFirstOptionIfNeeded()
    }

    @MainActor final class KeyboardView: NSView {
        weak var popoverOwner: BubblePopoverOwner?
        var formOnly = false
        var returnClosesForm = false
        var targets: [BubbleMenuFocusTarget] = []
        var selected: UUID?
        var dismiss: (() -> Void)?
        var isPresented: (() -> Bool)?
        private var monitor: Any?
        private var sentInitialFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            focusFirstOptionIfNeeded()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isPresented?() == true, self.owns(event),
                      event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
                let defaultReturn = self.returnClosesForm && [36, 76].contains(event.keyCode)
                if event.keyCode == 53 || defaultReturn {
                    self.dismiss?()
                    return nil
                }
                guard !self.formOnly, !self.targets.isEmpty else { return event }
                let current = self.targets.firstIndex(where: { $0.id == self.selected })
                let last = self.targets.count - 1
                let next: Int
                switch event.keyCode {
                case 36, 76, 49:
                    guard let current else { return event }
                    self.targets[current].activate()
                    return nil
                case 125: next = current.map { ($0 + 1) % self.targets.count } ?? 0
                case 126: next = current.map { ($0 + last) % self.targets.count } ?? last
                case 115: next = 0
                case 119: next = last
                default: return event
                }
                self.selected = self.targets[next].id
                self.targets[next].focus()
                return nil
            }
        }

        private func owns(_ event: NSEvent) -> Bool {
            guard let panel = window, panel.isVisible, let key = NSApp.keyWindow,
                  event.window === key else { return false }
            if let editor = key.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
            if panel === key {
                // The enclosing form can handle Escape from an ordinary field.
                // Text entry and its default submission still stay with the editor.
                return !(key.firstResponder is NSTextView) || (formOnly && event.keyCode == 53)
            }
            guard popoverOwner?.window === key, key.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
            // A non-key popover can report the board's active field editor as
            // its own responder. Preserve editors actually mounted in the form.
            if let editor = panel.firstResponder as? NSTextView, editor.window === panel {
                return formOnly && event.keyCode == 53 && !editor.hasMarkedText()
            }
            return true
        }

        func focusFirstOptionIfNeeded() {
            guard !sentInitialFocus, window != nil, let first = targets.first else { return }
            sentInitialFocus = true
            selected = first.id
            Task { @MainActor [weak self] in if self?.window != nil, self?.isPresented?() == true { first.focus() } }
        }
    }
}

private struct DaBinPopoverSurface<Content: View>: View {
    let content: Content
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        content
            .offset(y: revealed || reduceMotion ? 0 : -3)
            .opacity(revealed || reduceMotion ? 1 : 0.8)
            .background(workspaceStyle == .bubble ? Color.clear : Palette.surface)
            .presentationBackground(workspaceStyle == .bubble ? Palette.bubbleBackdrop : Palette.surface)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { revealed = true }
            }
    }
}

/// Each app-owned popup contains a visible section heading. Its prefix also
/// identifies our menus when SwiftUI materializes them in AppKit. This keeps
/// system editing, Services and menu-bar commands outside the styling boundary.
enum DaBinMenuHeading: String, CaseIterable {
    case capture = "Capture actions", task = "Task actions", project = "Project actions"
    case projectChoice = "Choose a project", grouping = "Group captures", filters = "Filter captures"
    case attachments = "Attachments", files = "Saved files", taskChoice = "Attach to task"
    case export = "Export and manage", timelineExport = "Timeline export", date = "Saved date"
    case source = "Source application", origin = "Capture origin", formatting = "Text and font"
    case paragraph = "Paragraphs and lists", color = "Text color", note = "Note actions"
    case reminder = "Snooze reminder", recurrence = "Repeat task", zoom = "Preview size"
    case day = "Choose a day", robot = "Robot home", corner = "Display corner"
    case shortcut = "Shortcut keys", retention = "Automatic cleanup", fileProject = "New notes go to"
    case robotActions = "Robot actions", selection = "Selection actions", ordering = "Project order"

    // A disabled heading carries no command and never becomes a selection.
    private static let prefix = "DaBin  ·  "
    var title: String { Self.prefix + rawValue }
    static func matches(_ title: String) -> Bool {
        title.hasPrefix(prefix) && Self(rawValue: String(title.dropFirst(prefix.count))) != nil
    }
}

struct DaBinChoiceMenu<Value: Hashable>: View {
    let title: String
    let heading: DaBinMenuHeading
    @Binding var selection: Value
    let values: [Value]
    let name: (Value) -> String
    var symbol: String?
    var showsTitle = true
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.hasBubbleMenuHost) private var hasHost

    init(_ title: String, heading: DaBinMenuHeading, selection: Binding<Value>, values: [Value],
         symbol: String? = nil, showsTitle: Bool = true, name: @escaping (Value) -> String) {
        self.title = title
        self.heading = heading
        _selection = selection
        self.values = values
        self.symbol = symbol
        self.showsTitle = showsTitle
        self.name = name
    }

    var body: some View {
        if style == .bubble && hasHost {
            HStack(spacing: 5) {
                if showsTitle { Text(title).accessibilityHidden(true) }
                DaBinMenu(heading) {
                    ForEach(values, id: \.self) { value in
                        DaBinMenuAction { selection = value } label: {
                            if value == selection { Label(name(value), systemImage: "checkmark") }
                            else { choiceLabel(value) }
                        }
                        .accessibilityAddTraits(value == selection ? .isSelected : [])
                        .accessibilityIdentifier("\(heading.rawValue)-choice-\(value)")
                    }
                } label: {
                    HStack(spacing: 5) {
                        choiceLabel(selection).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .padding(DaBinBubbleShape.contentInsets(for: .control))
                }
                .accessibilityLabel(title).accessibilityValue(name(selection))
            }
        } else {
            Picker(title, selection: $selection) {
                Section(heading.title) {
                    ForEach(values, id: \.self) { value in choiceLabel(value).tag(value) }
                }
            }.pickerStyle(.menu)
        }
    }

    @ViewBuilder private func choiceLabel(_ value: Value) -> some View {
        if let symbol { Label(name(value), systemImage: symbol) } else { Text(name(value)) }
    }
}

struct DaBinMenu<Content: View, Trigger: View>: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.hasBubbleMenuHost) private var hasHost
    @Environment(\.bubbleMenuNavigation) private var navigation
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @State private var presented = false
    @State private var menuID = UUID()
    @FocusState private var triggerFocused: Bool
    let heading: DaBinMenuHeading
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Trigger

    init(_ heading: DaBinMenuHeading, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder label: @escaping () -> Trigger) {
        self.heading = heading
        self.content = content
        self.label = label
    }

    private func closeMenu() {
        presented = false
        triggerFocused = true
    }

    var body: some View {
        if let navigation, workspaceStyle == .bubble {
            Button {
                navigation.push(heading.rawValue, AnyView(content()))
            } label: {
                HStack(spacing: 6) {
                    label()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                }
            }
            .buttonStyle(BubbleMenuButtonStyle(dismiss: {}, selected: navigation.selected))
            .accessibilityLabel(heading.rawValue)
        } else if workspaceStyle == .bubble && hasHost {
            Button {
                if presented { closeMenu() }
                else {
                    menuID = UUID()
                    presented = true
                }
            } label: {
                label()
                    .background { DaBinBubbleSurface(tint: accent, role: .control).opacity(0.74) }
            }
            .buttonStyle(.plain)
            .focused($triggerFocused)
            .anchorPreference(key: BubbleMenuPreference.self, value: .bounds) { anchor in
                guard presented else { return [] }
                let presentationID = menuID
                let panel = BubbleMenuPanel(title: heading.rawValue, dismiss: closeMenu,
                    isPresented: { presented && menuID == presentationID }, options: content)
                    .environment(\.daBinAccent, accent)
                    .environment(\.colorScheme, scheme)
                    .environment(\.daBinWorkspaceStyle, workspaceStyle)
                return [BubbleMenuRequest(id: menuID, anchor: anchor, panel: AnyView(panel),
                                          preferredEdge: .bottom, dismiss: closeMenu)]
            }
            .onDisappear { presented = false }
        } else {
            Menu {
                Text(heading.title)
                content()
            } label: {
                label().background {
                    if workspaceStyle == .bubble { DaBinBubbleSurface(tint: accent, role: .control).opacity(0.65) }
                }
            }
        }
    }
}

extension View {
    func daBinContextMenu<Items: View>(_ heading: DaBinMenuHeading,
                                       @ViewBuilder items: () -> Items) -> some View {
        contextMenu {
            Text(heading.title)
            items()
        }
    }

    /// Registers the observer only while an owned surface is mounted, once per
    /// presentation root regardless of the number of virtualized cards.
    func daBinMenuAppearance(_ theme: ThemeSettings) -> some View {
        modifier(DaBinMenuAppearance(theme: theme))
    }
}

private struct DaBinMenuAppearance: ViewModifier {
    @ObservedObject var theme: ThemeSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
            guard let menu = note.object as? NSMenu, DaBinMenuArtwork.owns(menu) else { return }
            DaBinMenuArtwork.apply(to: menu, accent: ThemeSettings.accentNSColor(for: theme.selectedHex),
                                   dark: theme.darkModeEnabled, reduceMotion: reduceMotion, bubble: theme.workspaceStyle == .bubble)
        }
    }
}
