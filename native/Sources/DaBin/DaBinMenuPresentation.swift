import SwiftUI

extension View {
    /// The popover retains its system anchoring, outside-click dismissal and key
    /// loop. The content shares the window palette and a short entrance motion.
    func daBinPopover<Panel: View>(
        isPresented: Binding<Bool>, arrowEdge: Edge = .top, floatingChoices: Bool = false,
        returnClosesForm: Bool = false, handlesMenuKeys: Bool = false, @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        modifier(DaBinPopoverAnchor(presented: isPresented, edge: arrowEdge, options: floatingChoices, returnClosesForm: returnClosesForm, handlesMenuKeys: handlesMenuKeys, panel: content))
    }
}

private struct KeyboardToolbarMenuKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var keyboardToolbarMenu: Bool {
        get { self[KeyboardToolbarMenuKey.self] }
        set { self[KeyboardToolbarMenuKey.self] = newValue }
    }
}
private extension View {
    @ViewBuilder func menuKeyboardTarget(_ active: Bool) -> some View {
        if active { self.focusable(true, interactions: .edit) } else { self }
    }
}

private struct BubbleMenuHostKey: EnvironmentKey { static let defaultValue = false }
private struct NativeDaBinPopoverKey: EnvironmentKey { static let defaultValue = false }
private struct BubbleMenuNavigation {
    let selected: Binding<UUID?>
    let dismiss: () -> Void
    let push: (String, AnyView) -> Void
}

private struct BubbleMenuNavigationKey: EnvironmentKey {
    static var defaultValue: BubbleMenuNavigation? { nil }
}
private extension EnvironmentValues {
    var insideNativeDaBinPopover: Bool {
        get { self[NativeDaBinPopoverKey.self] }
        set { self[NativeDaBinPopoverKey.self] = newValue }
    }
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
    private var plainTitle = false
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
        plainTitle = true
    }

    var body: some View {
        Button(role: role) {
            navigation?.dismiss()
            action()
        } label: {
            if plainTitle && navigation != nil {
                // Commands without artwork share the text column with icon commands.
                label().padding(.leading, BubbleMenuLabelStyle.textInset)
            } else {
                label()
            }
        }
    }
}

private struct BubbleMenuRequest {
    let id: UUID
    let anchor: Anchor<CGRect>
    let panel: AnyView
    let preferredEdge: Edge
    let dismiss: () -> Void
    let ownsInput: () -> Bool
    var formIsPresented: (() -> Bool)?
    var relinquish: (() -> Void)?
}

private struct BubbleMenuPreference: PreferenceKey {
    struct Value {
        var requests: [BubbleMenuRequest] = []
        var resizeButton: Anchor<CGRect>?
        var commandPageActive = false
    }

    static var defaultValue: Value { Value() }
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.requests.append(contentsOf: next.requests)
        if let button = next.resizeButton { value.resizeButton = button }
        value.commandPageActive = value.commandPageActive || next.commandPageActive
    }
}

private struct BubbleMenuViewportHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var bubbleMenuViewportHeight: CGFloat? {
        get { self[BubbleMenuViewportHeightKey.self] }
        set { self[BubbleMenuViewportHeightKey.self] = newValue }
    }
}

enum BubbleMenuSizing {
    static func panelWidth(available: CGFloat, compact: CGFloat, maximum: CGFloat) -> CGFloat {
        guard available.isFinite, available > 0 else { return compact }
        return min(available, max(compact, min(maximum, available / 2)))
    }

    /// GeometryReader returns physical bounds; a top-leading overlay takes a
    /// directional offset. Keep both so outside-click testing uses the same frame.
    static func horizontalPlacement(opener: CGRect, width: CGFloat, viewport: CGFloat, inset: CGFloat,
                                    direction: LayoutDirection) -> (origin: CGFloat, offset: CGFloat, pivot: CGFloat) {
        let leading = direction == .rightToLeft ? viewport - opener.maxX : opener.minX
        let offset = max(inset, min(leading, viewport - inset - width))
        let origin = direction == .rightToLeft ? viewport - width - offset : offset
        let pivot = min(1, max(0, (leading + opener.width / 2 - offset) / width))
        return (origin, offset, pivot)
    }
}

extension View {
    /// The board resolves an anchor in its own coordinate space so a row in
    /// a scrolling card can show options beyond that card's clipping region.
    func daBinBubbleMenuHost(formPresented: Binding<Bool>? = nil, returnClosesForm: Bool = false) -> some View {
        environment(\.hasBubbleMenuHost, true)
            .overlayPreferenceValue(BubbleMenuPreference.self) { anchors in
                BubbleMenuOverlay(request: anchors.requests.last, resizeButton: anchors.resizeButton)
                    .background {
                        if let formPresented, anchors.requests.isEmpty, !anchors.commandPageActive {
                            BubbleMenuKeyboard(targets: [], selected: nil, isPresented: { formPresented.wrappedValue },
                                dismiss: { formPresented.wrappedValue = false }, formOnly: true, returnClosesForm: returnClosesForm)
                                .frame(width: 0, height: 0).accessibilityHidden(true)
                        }
                    }
            }
    }

    /// A choice within a floating form reuses that form's outside-click
    /// owner. A second floating owner would dismiss the form beneath it.
    func daBinFormMenuHost() -> some View {
        modifier(BubbleFormChoiceHost())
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
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.bubbleMenuReveal, progress)
    }
}

/// Each board owns its header's open menu. Switching by keyboard or
/// accessibility must retire the previous binding just like a pointer click.
@MainActor final class BubbleHeaderMenuSession {
    private var active: (id: UUID, dismiss: () -> Void)?
    var hasOpenMenu: Bool { active != nil }

    func open(_ id: UUID, dismiss: @escaping () -> Void) {
        guard active?.id != id else { return }
        let previous = active
        active = (id, dismiss)
        previous?.dismiss()
    }

    func close(_ id: UUID) {
        if active?.id == id { active = nil }
    }
}

private struct BubbleHeaderSessionKey: EnvironmentKey {
    static let defaultValue: BubbleHeaderMenuSession? = nil
}

extension EnvironmentValues {
    var bubbleHeaderMenuSession: BubbleHeaderMenuSession? {
        get { self[BubbleHeaderSessionKey.self] }
        set { self[BubbleHeaderSessionKey.self] = newValue }
    }
}

enum BubbleMenuCoordinateSpace { case board }

extension View {
    func daBinHeaderMenuHost() -> some View { modifier(BubbleHeaderMenuHost()) }
}

/// Consume the toolbar's anchors here, before the board's general popover
/// host. The header keeps its position and the collection gives the rows room.
private struct BubbleHeaderMenuHost: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session = BubbleHeaderMenuSession()
    @State private var reservedHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.bubbleHeaderMenuSession, session)
            .environment(\.hasBubbleMenuHost, true)
            .padding(.bottom, reservedHeight)
            .overlayPreferenceValue(BubbleMenuPreference.self) { anchors in
                let requests = anchors.requests
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        if let request = requests.last {
                            BubbleHeaderMenu(request: request, anchor: geometry[request.anchor],
                                            headerSize: geometry.size, board: geometry.bounds(of: .named(BubbleMenuCoordinateSpace.board)),
                                            reservedHeight: $reservedHeight)
                                .id(request.id)
                                .transition(reduceMotion ? .identity : .modifier(
                                    active: BubbleMenuReveal(progress: 0), identity: BubbleMenuReveal(progress: 1)))
                        }
                    }
                    .environment(\.activeBubbleMenuID, requests.last?.id)
                    .animation(reduceMotion ? nil : DaBinBubbleMotion.release, value: requests.last?.id)
                }
                .onChange(of: requests.last?.id) { _, id in
                    if id == nil { reservedHeight = 0 }
                }
            }
            .transformPreference(BubbleMenuPreference.self) { $0.requests.removeAll() }
    }
}

/// A panel with pinned controls can request space for its smallest usable scroll viewport.
struct BubbleMenuMinimumViewportHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct BubbleHeaderMenu: View {
    let request: BubbleMenuRequest
    let anchor: CGRect
    let headerSize: CGSize
    let board: CGRect?
    @Binding var reservedHeight: CGFloat
    @State private var measured: CGSize = .zero
    @State private var minimumViewportHeight: CGFloat = 0
    @Environment(\.bubbleMenuReveal) private var reveal
    @Environment(\.activeBubbleMenuID) private var activeID
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let available = max(1, headerSize.width - 12)
        let width = min(available, max(1, measured.width))
        // Use half the board unless this panel needs more room for one complete row.
        // Keep the physical board limit even when a project name spans many lines.
        let headerBottom = headerSize.height - reservedHeight
        let maximumHeight = board.map {
            max(1, min(max($0.height / 2, minimumViewportHeight), $0.maxY - headerBottom - 24))
        } ?? 184
        let height = min(maximumHeight, max(1, measured.height))
        let placement = BubbleMenuSizing.horizontalPlacement(opener: anchor, width: width, viewport: headerSize.width,
                                                            inset: 6, direction: direction)
        let pivot = UnitPoint(x: placement.pivot, y: 0)
        let region = CGRect(x: placement.origin, y: headerBottom + 3, width: width, height: height)
        ZStack(alignment: .topLeading) {
            if activeID == request.id {
                BubbleMenuOutsideClick(regions: [anchor, region],
                    consumePrimaryClickIn: board.map { CGRect(x: $0.minX, y: headerBottom, width: $0.width,
                                                              height: max(0, $0.maxY - headerBottom)) },
                    ownsInput: request.ownsInput, dismiss: request.relinquish ?? request.dismiss)
                    .accessibilityHidden(true)
            }
            ScrollView(.vertical) {
                request.panel
                    .environment(\.bubbleMenuWidth, available)
                    .environment(\.bubbleMenuViewportHeight, maximumHeight)
                    .onPreferenceChange(BubbleMenuMinimumViewportHeight.self) { minimumViewportHeight = $0 }
                    .environment(\.opaqueBubbleMenuFaces, true)
                    .environment(\.activeBubbleMenuID, request.id)
                    .fixedSize(horizontal: true, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if size.height > 0, activeID == request.id { measured = size }
                    }
                    .backgroundPreferenceValue(BubbleMenuPreference.self) { children in
                        if let presented = request.formIsPresented, !children.commandPageActive {
                            BubbleMenuKeyboard(targets: [], selected: nil, isPresented: presented,
                                dismiss: request.dismiss, formOnly: true)
                                .frame(width: 0, height: 0).accessibilityHidden(true)
                        }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: width, height: height, alignment: .topLeading)
            .onChange(of: height) { _, newHeight in
                if measured.height > 0, activeID == request.id { reservedHeight = newHeight + 6 }
            }
            .opacity(measured.height > 0 ? reveal : 0)
            .scaleEffect(0.95 + 0.05 * reveal, anchor: pivot)
            .offset(x: placement.offset, y: region.minY - 4 * (1 - reveal))
            .onExitCommand(perform: request.dismiss)
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(100)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(activeID == request.id)
        .accessibilityHidden(activeID != request.id)
    }
}

private struct BubbleMenuOverlay: View {
    let request: BubbleMenuRequest?
    let resizeButton: Anchor<CGRect>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.daBinWorkspaceStyle) private var style

    var body: some View {
        ZStack {
            if let request {
                GeometryReader { bounds in
                    BubbleMenuLayer(request: request, anchor: bounds[request.anchor], board: bounds.size,
                                    resizeButton: resizeButton.map { bounds[$0] })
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
    static var defaultValue: BubblePopoverOwner? { nil }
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
    let handlesMenuKeys: Bool
    @ViewBuilder let panel: () -> Panel
    @State private var id = UUID()
    @State private var owner = BubblePopoverOwner()
    @Environment(\.bubbleHeaderMenuSession) private var headerSession
    @Environment(\.hasBubbleMenuHost) private var hasHost
    @Environment(\.insideNativeDaBinPopover) private var insideNativePopover
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // A nested calendar needs its own natural-size surface. Confining an
        // inline overlay to a small parent form clips its seven day columns or
        // leaves only a header visible. Native child popovers retain the form
        // and its draft while giving the calendar its own bounds and key loop.
        let inline = options && hasHost && style.usesRoundedSurfaces && !insideNativePopover
        // Always apply the same modifiers to the originating control. Its
        // keyboard focus and its enclosing native text editor survive a switch.
        content
            .background {
                if !inline && (style.usesRoundedSurfaces || returnClosesForm) {
                    BubblePopoverAnchorWindow(owner: owner).frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            .popover(isPresented: Binding(get: { presented && !inline }, set: { if !inline { presented = $0 } }),
                     arrowEdge: edge) {
                DaBinPopoverSurface(content: panel().daBinBubbleMenuHost(
                    formPresented: (style.usesRoundedSurfaces || returnClosesForm) && !handlesMenuKeys ? $presented : nil,
                    returnClosesForm: returnClosesForm))
                    .environment(\.bubblePopoverOwner, owner)
                    .environment(\.insideNativeDaBinPopover, true)
                    .environment(\.daBinWorkspaceStyle, style)
                    .environment(\.daBinAccent, accent)
                    .environment(\.colorScheme, scheme)
            }
            .transformAnchorPreference(key: BubbleMenuPreference.self, value: .bounds) { value, anchor in
                // A popover modifier can wrap a themed menu trigger. Preserve
                // that menu's request while this popup is closed or native.
                guard inline && presented else { return }
                let presentationID = id
                value.requests.append(BubbleMenuRequest(id: presentationID, anchor: anchor,
                    panel: AnyView(panel().environment(\.daBinWorkspaceStyle, style)
                        .environment(\.daBinAccent, accent).environment(\.colorScheme, scheme)),
                    preferredEdge: edge, dismiss: { if id == presentationID { presented = false } },
                    ownsInput: { presented && id == presentationID },
                    formIsPresented: handlesMenuKeys ? nil : { presented && id == presentationID }))
            }
            .onChange(of: presented) { _, open in
                if open && inline {
                    headerSession?.open(id) { presented = false }
                } else if !open {
                    headerSession?.close(id)
                    id = UUID()
                }
            }
            .onDisappear {
                headerSession?.close(id)
                if presented { presented = false }
            }
    }
}

/// Overlay geometry is determined by the actual rows and available space.
/// Long menus scroll within the board; a short menu leaves the card visible.
private struct BubbleMenuLayer: View {
    let request: BubbleMenuRequest
    let anchor: CGRect
    let board: CGSize
    let resizeButton: CGRect?
    @State private var panelSize: CGSize = .zero
    @Environment(\.bubbleMenuReveal) private var reveal
    @Environment(\.activeBubbleMenuID) private var activeID
    @Environment(\.layoutDirection) private var direction
    private var widthLimit: CGFloat { max(1, board.width - 16) }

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
        let placement = BubbleMenuSizing.horizontalPlacement(opener: anchor, width: w, viewport: board.width,
                                                            inset: 8, direction: direction)
        let preferredY = above ? anchor.minY - 4 - h : anchor.maxY + 4
        let y = max(4, min(preferredY, board.height - h - 4))
        let offscreen = !CGRect(origin: .zero, size: board).intersects(anchor)
        let pivot = UnitPoint(x: placement.pivot,
                              y: min(1, max(0, (anchor.midY - y) / h)))
        let remaining = 1 - reveal

        ZStack(alignment: .topLeading) {
            // Exclude the opener. A Create menu shown by hover can then accept
            // a deliberate click on + without treating it as an outside click.
            let outside = Path { path in
                path.addRect(CGRect(origin: .zero, size: board))
                path.addRect(anchor)
                if let resizeButton { path.addRect(resizeButton) }
            }
            Color.clear.contentShape(outside, eoFill: true)
                .onTapGesture(perform: request.dismiss).accessibilityHidden(true)
            ScrollView(.vertical) {
                request.panel
                    .backgroundPreferenceValue(BubbleMenuPreference.self) { children in
                        if let formIsPresented = request.formIsPresented, activeID == request.id,
                           !children.commandPageActive {
                            // SwiftUI keeps the outgoing form mounted during its close animation.
                            // It must release keyboard input as soon as the binding closes.
                            BubbleMenuKeyboard(targets: [], selected: nil, isPresented: formIsPresented,
                                dismiss: request.dismiss, formOnly: true)
                                .frame(width: 0, height: 0).accessibilityHidden(true)
                        }
                    }
                    .accessibilityHidden(activeID != request.id)
                    .environment(\.bubbleMenuWidth, widthLimit)
                    .environment(\.bubbleMenuViewportHeight,
                                 min(max(roomAbove, roomBelow), max(184, board.height * 0.4)))
                    .environment(\.opaqueBubbleMenuFaces, true)
                    .fixedSize(horizontal: true, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: w, height: h, alignment: .topLeading)
            .scaleEffect(1 - 0.045 * remaining, anchor: pivot)
            .opacity(min(1, max(0, reveal)))
            .offset(x: placement.offset, y: y + (above ? 5 : -5) * remaining)
            .onExitCommand(perform: request.dismiss)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilitySortPriority(100)
        }
        .background {
            if activeID == request.id {
                BubbleMenuOutsideClick(regions: [anchor, CGRect(x: placement.origin, y: y, width: w, height: h)],
                    consumePrimaryClickIn: CGRect(origin: .zero, size: board),
                    ownsInput: request.ownsInput, dismiss: request.relinquish ?? request.dismiss)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(activeID == request.id)
        .accessibilityHidden(activeID != request.id)
        .onChange(of: offscreen, initial: true) { _, removed in if removed { request.dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in request.dismiss() }
    }
}

/// The toolbar button can move as its project label or window changes size.
struct BubbleMenuResizeButton: View {
    var body: some View {
        BubbleResizeMarker()
            .anchorPreference(key: BubbleMenuPreference.self, value: .bounds) { .init(resizeButton: $0) }
    }

    static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        BubbleResizeMarker.Marker.contains(point, in: window)
    }
}

private struct BubbleResizeMarker: NSViewRepresentable {
    final class Marker: NSView {
        private static let markers = NSMapTable<NSWindow, Marker>.weakToWeakObjects()

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, Self.markers.object(forKey: window) === self {
                Self.markers.removeObject(forKey: window)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { Self.markers.setObject(self, forKey: window) }
        }

        static func contains(_ pointInWindow: NSPoint, in window: NSWindow) -> Bool {
            guard let marker = markers.object(forKey: window), !marker.isHiddenOrHasHiddenAncestor else { return false }
            // In a SwiftUI host visibleRect can extend to the entire board.
            // Only the visible portion of the actual Expand control is exempt.
            return marker.bounds.intersection(marker.visibleRect).contains(marker.convert(pointInWindow, from: nil))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}

private struct BubbleMenuFocusTarget {
    let id: UUID
    let focus: () -> Void
    let activate: () -> Void
    let submenu: String?
}
private struct BubbleMenuFocusOptions: PreferenceKey {
    static var defaultValue: [BubbleMenuFocusTarget] { [] }
    static func reduce(value: inout [BubbleMenuFocusTarget], nextValue: () -> [BubbleMenuFocusTarget]) {
        value.append(contentsOf: nextValue())
    }
}

/// A common symbol column keeps action names aligned, including when a name wraps.
private struct BubbleMenuLabelStyle: LabelStyle {
    static let symbolWidth: CGFloat = 18
    static let spacing: CGFloat = 8
    static var textInset: CGFloat { symbolWidth + spacing }

    let tint: Color
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            configuration.icon
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(contrast == .increased ? Palette.foreground : tint)
                .frame(width: Self.symbolWidth)
            configuration.title
        }
    }
}

private struct BubbleCommandViewportKey: EnvironmentKey {
    static let defaultValue: CGSize? = nil
}

private extension EnvironmentValues {
    var bubbleCommandViewport: CGSize? {
        get { self[BubbleCommandViewportKey.self] }
        set { self[BubbleCommandViewportKey.self] = newValue }
    }
}

/// Buttons originate inside arbitrary view builders. AppKit can reveal the
/// actual row even when a SwiftUI scroll reader cannot resolve its nested ID.
private struct BubbleSelectedRow: NSViewRepresentable {
    let viewport: CGSize

    final class Marker: NSView {
        var viewport: CGSize?
        private var pendingReveal = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            revealAfterLayout()
        }
        func revealAfterLayout() {
            guard window != nil, !pendingReveal else { return }
            pendingReveal = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingReveal = false
                guard self.window != nil, let document = self.enclosingScrollView?.documentView else { return }
                document.scrollToVisible(document.convert(self.bounds, from: self))
            }
        }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ marker: Marker, context: Context) {
        guard marker.viewport != viewport else { return }
        marker.viewport = viewport
        marker.revealAfterLayout()
    }
}

private struct BubbleMenuButtonStyle: PrimitiveButtonStyle {
    let dismiss: () -> Void
    @Binding var selected: UUID?
    var submenu: String? = nil

    func makeBody(configuration: Configuration) -> some View {
        Option(configuration: configuration, dismiss: dismiss, selected: $selected, submenu: submenu)
    }

    private struct Option: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let dismiss: () -> Void
        @Binding var selected: UUID?
        let submenu: String?
        @Environment(\.isEnabled) private var enabled
        @Environment(\.keyboardToolbarMenu) private var keyboardToolbarMenu
        @Environment(\.daBinAccent) private var accent
        @Environment(\.bubbleCommandViewport) private var viewport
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
                configuration.label
                    .labelStyle(BubbleMenuLabelStyle(tint: configuration.role == .destructive ? Palette.task : accent))
                    .daBinFont(13, weight: .medium)
                    .foregroundStyle(configuration.role == .destructive ? Palette.task : Palette.foreground)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .background {
                        BubbleMenuRowFill(tint: accent, highlighted: enabled && (selected == id || focused || hovered))
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuKeyboardTarget(keyboardToolbarMenu)
            .focused($focused)
            .background {
                if let viewport, selected == id { BubbleSelectedRow(viewport: viewport).accessibilityHidden(true) }
            }
            .id(id)
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.54)
            .onChange(of: focused) { _, hasFocus in if hasFocus { selected = id } }
            .preference(key: BubbleMenuFocusOptions.self, value: enabled ? [
                BubbleMenuFocusTarget(id: id, focus: { selected = id; focused = true }, activate: activate, submenu: submenu)
            ] : [])
        }
    }
}

/// Size short lists to their contents. Long project or action lists get their
/// own viewport, so opening one never pushes a whole screen of cards away.
private struct BubbleCommandList<Rows: View>: View {
    let availableWidth: CGFloat
    let maximumHeight: CGFloat
    @ViewBuilder let rows: () -> Rows
    @State private var contentSize: CGSize = .zero

    var body: some View {
        let overflows = contentSize.height > maximumHeight
        // AppKit can place a persistent scroller outside the content width.
        // Reserve its real width even when the attached mouse changes style.
        let scrollerWidth = overflows ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let widthLimit = max(1, availableWidth - scrollerWidth)
        let height = min(maximumHeight, max(1, contentSize.height))
        // Keep one set of rows mounted when resizing crosses the scrolling
        // threshold. Replacing this subtree also replaces the focused command.
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 1, content: rows)
                .frame(width: widthLimit, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
                .environment(\.bubbleCommandViewport, overflows ? CGSize(width: widthLimit, height: height) : nil)
                .environment(\.bubbleMenuWidth, widthLimit)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(trigger: overflows)
        .frame(width: availableWidth, height: height, alignment: .topLeading)
    }
}

private struct BubbleMenuPageEntrance: ViewModifier {
    var movingBack: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    func body(content: Content) -> some View {
        let atRest = reduceMotion || arrived
        content
            .offset(x: atRest ? 0 : movingBack ? -9 : 9)
            .opacity(atRest ? 1 : 0.6)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { arrived = true }
            }
    }
}

/// The active card can carry its submenu path into a new row when a responsive
/// list changes columns. Standalone and header menus create their own path.
@MainActor final class BubbleMenuPath: ObservableObject {
    fileprivate struct Page: Identifiable {
        let id = UUID()
        let title: String
        let content: AnyView
    }

    @Published fileprivate var pages: [Page] = []
}

private struct BubbleFormChoiceHost: ViewModifier {
    @StateObject private var path = BubbleMenuPath()
    @State private var selected: UUID?
    @State private var formWidth: CGFloat = 0
    @Environment(\.daBinWorkspaceStyle) private var style

    func body(content: Content) -> some View {
        if style.usesRoundedSurfaces {
            Group {
                if path.pages.isEmpty {
                    content
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { formWidth = $0 }
                        .environment(\.bubbleMenuNavigation, BubbleMenuNavigation(selected: $selected, dismiss: {}) { title, options in
                            selected = nil
                            path.pages = [BubbleMenuPath.Page(title: title, content: options)]
                        })
                } else {
                    BubbleMenuPanel(title: "Filters", fillsAttachment: true, path: path,
                        dismiss: { path.pages.removeAll() }, isPresented: { !path.pages.isEmpty }) { EmptyView() }
                        .environment(\.bubbleMenuWidth, max(1, formWidth))
                }
            }
            .environment(\.hasBubbleMenuHost, true)
            .environment(\.bubbleHeaderMenuSession, nil)
        } else {
            content
        }
    }
}

struct BubbleMenuPanel<Options: View>: View {
    let title: String
    let fillsAttachment: Bool
    let attachmentViewportHeight: CGFloat?
    let dismiss: () -> Void
    let isPresented: () -> Bool
    @ViewBuilder let options: () -> Options
    @StateObject private var path: BubbleMenuPath
    private var pages: [BubbleMenuPath.Page] { path.pages }
    @State private var selected: UUID?
    @Environment(\.daBinAccent) private var accent

    @Environment(\.bubbleMenuWidth) private var menuWidth
    @Environment(\.bubbleMenuViewportHeight) private var hostViewportHeight
    @State private var restoreSubmenu: String?
    @State private var movingBack = false
    @Environment(\.daBinTextSize) private var textSize

    init(title: String, fillsAttachment: Bool = false, viewportHeight: CGFloat? = nil, path: BubbleMenuPath? = nil,
         dismiss: @escaping () -> Void, isPresented: @escaping () -> Bool,
         @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.fillsAttachment = fillsAttachment
        self.attachmentViewportHeight = viewportHeight
        _path = StateObject(wrappedValue: path ?? BubbleMenuPath())
        self.dismiss = dismiss
        self.isPresented = isPresented
        self.options = options
    }

    private var maximumCommandHeight: CGFloat {
        // Attached menus share the viewport with the card. A floating menu's
        // host already allocated its own space below the trigger.
        let budget: CGFloat
        if let attachmentViewportHeight {
            budget = min(attachmentViewportHeight, max(188, attachmentViewportHeight * 0.6))
        } else {
            budget = hostViewportHeight ?? 188
        }
        // Leave room for the title or Back control, divider and padding.
        return min(300, max(1, budget - 56))
    }

    private func goBackOrDismiss() {
        if let previous = path.pages.popLast() {
            movingBack = true
            restoreSubmenu = previous.title
            selected = nil
        } else {
            dismiss()
        }
    }

    private func lane(_ depth: Int, active: Bool, availableWidth: CGFloat) -> some View {
        let page = depth > 0 && depth <= pages.count ? pages[depth - 1] : nil
        return VStack(alignment: .leading, spacing: 2) {
            if let page, active {
                Button(action: goBackOrDismiss) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 10, weight: .bold))
                        Text(page.title)
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to previous menu")
                .accessibilityIdentifier("bubble-menu-back")
                .padding(.horizontal, 9)
            } else {
                Text(page?.title ?? title)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 28, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
            Divider().padding(.horizontal, 9)
            BubbleCommandList(availableWidth: availableWidth, maximumHeight: maximumCommandHeight) {
                if let page { page.content }
                else { options() }
            }
            .buttonStyle(BubbleMenuButtonStyle(dismiss: dismiss, selected: $selected))
            .labelStyle(.titleAndIcon)
        }
        .daBinFont(12, weight: .semibold)
        .foregroundStyle(Palette.muted)
        .frame(width: availableWidth, alignment: .leading)
        .modifier(BubbleMenuPageEntrance(movingBack: movingBack))
        .id(page?.id)
        .environment(\.bubbleMenuWidth, availableWidth)
        .environment(\.bubbleMenuNavigation, BubbleMenuNavigation(selected: $selected, dismiss: dismiss) { name, content in
            selected = nil
            restoreSubmenu = nil
            movingBack = false
            path.pages = Array(pages.prefix(depth)) + [BubbleMenuPath.Page(title: name, content: content)]
        })
        // On a wide surface the parent stays clickable; arrow-key navigation
        // belongs only to the level the user just opened.
        .transformPreference(BubbleMenuFocusOptions.self) { if !active { $0 = [] } }
    }

    var body: some View {
        let minimumLane = max(208, textSize.points(208))
        let sideBySide = !pages.isEmpty && menuWidth >= minimumLane * 2
        let widthPerLane = BubbleMenuSizing.panelWidth(available: menuWidth, compact: minimumLane,
                                                     maximum: max(320, textSize.points(320)))
        let preferredWidth = sideBySide ? min(menuWidth, widthPerLane * 2) : widthPerLane
        let panelWidth = fillsAttachment && menuWidth > 0 ? menuWidth : preferredWidth
        let contentWidth = max(1, panelWidth - 14)
        let laneWidth = sideBySide ? (contentWidth - 9) / 2 : contentWidth
        HStack(alignment: .top, spacing: 4) {
            if sideBySide {
                lane(pages.count - 1, active: false, availableWidth: laneWidth)
                Rectangle().fill(Palette.line).frame(width: 1).accessibilityHidden(true)
            }
            lane(pages.count, active: true, availableWidth: laneWidth)
        }
        .padding(7)
        .background { DaBinBubbleSurface(tint: accent, role: .card) }
        .environment(\.opaqueBubbleMenuFaces, true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pages.last?.title ?? title)
        .accessibilityIdentifier("bubble-action-menu")
        // Same-host choices replace their form without making an anchor
        // request. Only this page should handle Escape and Return until Back
        // restores the form, regardless of AppKit monitor installation order.
        .transformPreference(BubbleMenuPreference.self) { $0.commandPageActive = isPresented() }
        .overlayPreferenceValue(BubbleMenuFocusOptions.self) { targets in
            BubbleMenuKeyboard(targets: targets, selected: selected, isPresented: isPresented,
                dismiss: goBackOrDismiss, canGoBack: !pages.isEmpty, restoreSubmenu: restoreSubmenu, leave: dismiss)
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
    var canGoBack = false
    var restoreSubmenu: String?
    var leave: (() -> Void)?

    func makeNSView(context: Context) -> KeyboardView { KeyboardView() }
    func updateNSView(_ view: KeyboardView, context: Context) {
        view.popoverOwner = owner
        view.formOnly = formOnly
        view.returnClosesForm = returnClosesForm
        view.canGoBack = canGoBack
        view.rightToLeft = context.environment.layoutDirection == .rightToLeft
        view.restoreSubmenu = restoreSubmenu
        view.leave = leave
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
        var canGoBack = false
        var rightToLeft = false
        var restoreSubmenu: String?
        var leave: (() -> Void)?
        var targets: [BubbleMenuFocusTarget] = []
        var selected: UUID?
        var dismiss: (() -> Void)?
        var isPresented: (() -> Bool)?
        private var monitor: Any?
        private var sentInitialFocus = false

        override var acceptsFirstResponder: Bool { !formOnly && !targets.isEmpty }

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
                case 48:
                    // Return Tab to AppKit for its normal keyboard focus loop.
                    self.leave?()
                    return event
                case 123, 124:
                    let backward = event.keyCode == (self.rightToLeft ? 124 : 123)
                    if backward {
                        guard self.canGoBack else { return event }
                        self.dismiss?()
                        return nil
                    }
                    guard let current, self.targets[current].submenu != nil else { return event }
                    self.targets[current].activate()
                    return nil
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
            // A child calendar in a native popover owns this level of Escape/Return.
            if panel.childWindows?.contains(where: { $0.isVisible && $0.canBecomeKey }) == true { return false }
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
            // Start at the first enabled row on entry or when the previously
            // selected command has been removed while the menu is open.
            guard !sentInitialFocus || selected == nil, window != nil,
                  isPresented?() == true, !targets.isEmpty else { return }
            let first = restoreSubmenu.flatMap { name in targets.first(where: { $0.submenu == name }) } ?? targets[0]
            sentInitialFocus = true
            selected = first.id
            Task { @MainActor [weak self] in
                guard let self, self.window != nil, self.isPresented?() == true,
                      self.selected == first.id else { return }
                // Native popovers can retain a field editor after replacing
                // a form with pure command rows. Establish command focus in
                // this window before SwiftUI focuses the first row. Never
                // alter another window's editor or interrupt marked text.
                if !self.formOnly, let window = self.window,
                   let editor = window.firstResponder as? NSTextView,
                   editor.window === window, !editor.hasMarkedText() {
                    window.makeFirstResponder(self)
                }
                first.focus()
            }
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
            .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface)
            .presentationBackground(workspaceStyle.usesRoundedSurfaces ? Palette.bubbleBackdrop : Palette.surface)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { revealed = true }
            }
    }
}

/// Each app-owned popup contains a visible section heading. Its prefix also
/// identifies our menus when SwiftUI materializes them in AppKit. This keeps
/// system editing, Services and menu-bar commands outside the styling boundary.
enum DaBinMenuHeading: String, CaseIterable {
    case capture = "Capture actions", task = "Task actions", project = "Project actions", moreActions = "More actions"
    case captureEditing = "Edit & plan", captureOrganizing = "Organize", captureFiles = "File & details"
    case projectChoice = "Choose a project", grouping = "Group captures", filters = "Filter captures"
    case attachments = "Attachments", files = "Saved files", taskChoice = "Attach to task"
    case views = "Workspace views"
    case export = "Handoff and manage", timelineExport = "Timeline export", date = "Saved date"
    case source = "Source application", origin = "Capture origin", formatting = "Text and font"
    case aiTool = "AI tool", mcpServer = "MCP server"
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
    let image: ((Value) -> Image?)?
    var symbol: String?
    var showsTitle = true
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.hasBubbleMenuHost) private var hasHost
    @Environment(\.bubbleMenuNavigation) private var navigation

    init(_ title: String, heading: DaBinMenuHeading, selection: Binding<Value>, values: [Value],
         symbol: String? = nil, showsTitle: Bool = true, image: ((Value) -> Image?)? = nil, name: @escaping (Value) -> String) {
        self.title = title
        self.heading = heading
        _selection = selection
        self.values = values
        self.symbol = symbol
        self.showsTitle = showsTitle
        self.image = image
        self.name = name
    }

    var body: some View {
        if style.usesRoundedSurfaces && hasHost {
            HStack(spacing: 5) {
                if showsTitle { Text(title).accessibilityHidden(true) }
                DaBinMenu(heading) {
                    ForEach(values, id: \.self) { value in
                        DaBinMenuAction { selection = value } label: {
                            HStack(spacing: 8) {
                                choiceLabel(value)
                                Spacer(minLength: 0)
                                Image(systemName: "checkmark")
                                    .daBinFont(12, weight: .semibold)
                                    .foregroundStyle(Palette.foreground)
                                    .opacity(value == selection ? 1 : 0)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityAddTraits(value == selection ? .isSelected : [])
                        .accessibilityIdentifier("\(heading.rawValue)-choice-\(value)")
                    }
                } label: {
                    HStack(spacing: 7) {
                        choiceLabel(selection).lineLimit(1)
                        if navigation == nil {
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Palette.muted)
                                .accessibilityHidden(true)
                        }
                    }
                    .daBinFont(13, weight: .medium)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .frame(minHeight: 28)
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
        if let artwork = image?(value) {
            Label { Text(name(value)) } icon: {
                artwork.renderingMode(.original).resizable().scaledToFit().frame(width: 15, height: 15)
            }
        } else if let symbol { Label(name(value), systemImage: symbol) } else { Text(name(value)) }
    }
}

/// The same control surface stays on the opener while its menu is visible.
private struct BubbleMenuTriggerStyle: ButtonStyle {
    let accent: Color
    let open: Bool
    let focused: Bool
    let hovered: Bool
    var actionControl: DaBinActionMenuControl? = nil

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if let actionControl {
            DaBinActionButtonStyle(selected: actionControl.selected || open, iconOnly: actionControl.iconOnly,
                                   compact: actionControl.compact, toolbar: actionControl.toolbar, focused: focused)
                .makeBody(configuration: configuration)
        } else {
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Palette.foreground)
                .background {
                    DaBinBubbleSurface(tint: accent, role: .control, highlighted: open || focused || hovered,
                                       pressed: configuration.isPressed)
                }
                .overlay {
                    if open || focused {
                        DaBinBubbleShape(role: .control).strokeBorder(accent, lineWidth: focused ? 1.5 : 1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
    }
}

private struct AttachedMenuTriggerStyle: ButtonStyle {
    let actionControl: DaBinActionMenuControl?
    let focused: Bool

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if let actionControl {
            DaBinActionButtonStyle(selected: actionControl.selected, iconOnly: actionControl.iconOnly,
                                   compact: actionControl.compact, toolbar: actionControl.toolbar, focused: focused)
                .makeBody(configuration: configuration)
        } else { configuration.label }
    }
}

struct DaBinMenu<Content: View, Trigger: View>: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinActionMenuControl) private var actionControl
    @Environment(\.hasBubbleMenuHost) private var hasHost
    @Environment(\.bubbleMenuNavigation) private var navigation
    @Environment(\.daBinAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.bubbleCardMenu) private var attachment
    @Environment(\.bubbleHeaderMenuSession) private var headerSession
    @State private var presented = false
    @Environment(\.bubbleMenuGrid) private var grid
    @Environment(\.bubbleFloatingMenuSource) private var floatingSource
    @State private var triggerHovered = false
    @State private var sourceID = UUID()
    @State private var floatingMenu: OpenBubbleFloatingMenu?
    @State private var menuID = UUID()
    @FocusState private var triggerFocused: Bool
    let heading: DaBinMenuHeading
    private let keyboardToolbarPresentation: Binding<Bool>?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Trigger

    init(_ heading: DaBinMenuHeading, keyboardToolbarPresentation: Binding<Bool>? = nil,
         @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder label: @escaping () -> Trigger) {
        self.heading = heading
        self.keyboardToolbarPresentation = keyboardToolbarPresentation
        self.content = content
        self.label = label
    }

    private func closeMenu() {
        grid?.floating.release(source: sourceID)
        floatingMenu = nil
        presented = false
        triggerFocused = true
    }

    private func toggleRootMenu() {
        if presented { closeMenu(); return }
        menuID = UUID()
        if let grid, let floatingSource {
            let menu = OpenBubbleFloatingMenu(id: menuID)
            grid.floating.remember(menu, cardID: floatingSource, source: sourceID)
            floatingMenu = menu
        }
        headerSession?.open(menuID) { presented = false }
        presented = true
    }

    var body: some View {
        if let navigation, workspaceStyle.usesRoundedSurfaces {
            Button {
                navigation.push(heading.rawValue, AnyView(content()))
            } label: {
                HStack(spacing: 6) {
                    label()
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                }
            }
            .buttonStyle(BubbleMenuButtonStyle(dismiss: {}, selected: navigation.selected, submenu: heading.rawValue))
            .accessibilityLabel(heading.rawValue)
        } else if workspaceStyle.usesRoundedSurfaces, let attachment, attachment.heading == heading {
            Button {
                if attachment.isOpen { attachment.dismiss() }
                else { attachment.present(AnyView(content()), accent) { triggerFocused = true } }
            } label: { label() }
            .buttonStyle(AttachedMenuTriggerStyle(actionControl: actionControl, focused: triggerFocused))
            .focused($triggerFocused)
            .onAppear { attachment.registerFocusReturn { triggerFocused = true } }
        } else if workspaceStyle.usesRoundedSurfaces && hasHost {
            let trigger = Button(action: toggleRootMenu) { label() }
            .buttonStyle(BubbleMenuTriggerStyle(accent: accent, open: presented, focused: triggerFocused, hovered: triggerHovered,
                                                    actionControl: actionControl))
            .onHover { triggerHovered = $0 }
            Group {
                if keyboardToolbarPresentation != nil {
                    trigger.focusable(true, interactions: .edit)
                        .onKeyPress(keys: [.return, .space]) { press in
                            guard triggerFocused, !presented, press.modifiers.isEmpty else { return .ignored }
                            toggleRootMenu()
                            return .handled
                        }
                } else { trigger }
            }
            .focused($triggerFocused)
            .anchorPreference(key: BubbleMenuPreference.self, value: .bounds) { anchor in
                guard presented else { return .init() }
                let presentationID = menuID
                // An outgoing menu can remain mounted while the same trigger
                // opens its replacement. Only the matching presentation owns it.
                let close: () -> Void = {
                    if presented && menuID == presentationID { closeMenu() }
                }
                let panel = BubbleMenuPanel(title: heading.rawValue, path: floatingMenu?.path, dismiss: close,
                    isPresented: { presented && menuID == presentationID }, options: content)
                    .environment(\.daBinAccent, accent)
                    .environment(\.colorScheme, scheme)
                    .environment(\.daBinWorkspaceStyle, workspaceStyle)
                    .environment(\.keyboardToolbarMenu, keyboardToolbarPresentation != nil)
                return .init(requests: [BubbleMenuRequest(id: menuID, anchor: anchor, panel: AnyView(panel),
                                          preferredEdge: .bottom, dismiss: close,
                                          ownsInput: { presented && menuID == presentationID },
                                          relinquish: {
                                              if presented && menuID == presentationID {
                                                  grid?.floating.release(source: sourceID)
                                                  floatingMenu = nil
                                                  presented = false
                                              }
                                          })])
            }
            .onAppear {
                guard let floatingSource, let menu = grid?.floating.take(cardID: floatingSource, source: sourceID) else { return }
                menuID = menu.id
                floatingMenu = menu
                presented = true
            }
            .onChange(of: presented) { _, open in
                keyboardToolbarPresentation?.wrappedValue = open
                if !open { headerSession?.close(menuID) }
            }
            .onDisappear {
                keyboardToolbarPresentation?.wrappedValue = false
                grid?.floating.unmount(source: sourceID)
                headerSession?.close(menuID)
                presented = false
            }
        } else {
            Menu {
                Text(heading.title)
                content()
            } label: {
                label().background {
                    if workspaceStyle.usesRoundedSurfaces && actionControl == nil { DaBinBubbleSurface(tint: accent, role: .control).opacity(0.65) }
                }
            }
        }
    }
}

extension View {
    func daBinContextMenu<Items: View>(_ heading: DaBinMenuHeading,
                                       @ViewBuilder items: @escaping () -> Items) -> some View {
        modifier(BubbleCardContextMenu(heading: heading, items: items))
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
                                   dark: theme.darkModeEnabled, reduceMotion: reduceMotion, bubble: theme.workspaceStyle.usesRoundedSurfaces)
        }
    }
}
