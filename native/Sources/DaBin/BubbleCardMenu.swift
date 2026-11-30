import SwiftUI

/// The ellipsis and a secondary click share one attachment point. The attachment
/// participates in the card list's layout, so a menu cannot mask another card.
struct BubbleCardMenuRequest {
    let heading: DaBinMenuHeading
    let isOpen: Bool
    let registerFocusReturn: (@escaping () -> Void) -> Void
    let present: (AnyView, Color, @escaping () -> Void) -> Void
    let dismiss: () -> Void
}

private struct BubbleMenuGridKey: EnvironmentKey { static let defaultValue: BubbleCardMenuContinuity? = nil }
private struct BubbleFloatingMenuSourceKey: EnvironmentKey { static let defaultValue: String? = nil }
private struct BubbleMenuCardIDKey: EnvironmentKey { static let defaultValue: String? = nil }

private struct OpenBubbleCardMenu: Identifiable {
    let id = UUID()
    let items: AnyView
    let tint: Color
    let path: BubbleMenuPath
    let restoreFocus: () -> Void
    let openedFromButton: Bool
}

@MainActor struct OpenBubbleFloatingMenu {
    let id: UUID
    let path = BubbleMenuPath()
}

/// The root options of a floating collection menu come from the current cell.
/// Only its navigation path and presentation identity need to cross a reflow.
@MainActor final class BubbleCardMenuContinuity {
    fileprivate let attached = BubbleMenuHandoff<OpenBubbleCardMenu>()
    let floating = BubbleMenuHandoff<OpenBubbleFloatingMenu>()
}

/// An open menu can move between cells within a single responsive layout
/// update. Scrolling away releases the presentation and its action closures.
@MainActor final class BubbleMenuHandoff<Menu> {
    private struct Entry {
        let cardID: String
        let menu: Menu
        let source: UUID
    }
    private var entry: Entry?

    func remember(_ menu: Menu, cardID: String, source: UUID) {
        entry = Entry(cardID: cardID, menu: menu, source: source)
    }

    func take(cardID: String, source: UUID) -> Menu? {
        // SwiftUI may deliver the new width to the outgoing row before mounting
        // its replacement. Match the card itself rather than a reported width.
        guard let entry, entry.cardID == cardID, entry.source != source else { return nil }
        remember(entry.menu, cardID: cardID, source: source)
        return entry.menu
    }

    func release(source: UUID) {
        if entry?.source == source { entry = nil }
    }

    func unmount(source: UUID) {
        guard entry?.source == source else { return }
        // A new cell claims ownership during the same layout update.
        DispatchQueue.main.async { [weak self] in self?.release(source: source) }
    }
}

extension View {
    func bubbleMenuGrid(_ owner: BubbleCardMenuContinuity) -> some View {
        environment(\.bubbleMenuGrid, owner)
    }

    func bubbleFloatingMenuSource(_ id: String) -> some View {
        environment(\.bubbleFloatingMenuSource, id)
    }

    func bubbleMenuCard(_ id: String) -> some View {
        environment(\.bubbleMenuCardID, id)
    }
}

extension EnvironmentValues {
    var bubbleFloatingMenuSource: String? {
        get { self[BubbleFloatingMenuSourceKey.self] }
        set { self[BubbleFloatingMenuSourceKey.self] = newValue }
    }
    var bubbleMenuGrid: BubbleCardMenuContinuity? {
        get { self[BubbleMenuGridKey.self] }
        set { self[BubbleMenuGridKey.self] = newValue }
    }
    var bubbleMenuCardID: String? {
        get { self[BubbleMenuCardIDKey.self] }
        set { self[BubbleMenuCardIDKey.self] = newValue }
    }
}

private struct BubbleCardMenuKey: EnvironmentKey {
    static var defaultValue: BubbleCardMenuRequest? { nil }
}

private struct BubbleMenuWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var bubbleCardMenu: BubbleCardMenuRequest? {
        get { self[BubbleCardMenuKey.self] }
        set { self[BubbleCardMenuKey.self] = newValue }
    }

    var bubbleMenuWidth: CGFloat {
        get { self[BubbleMenuWidthKey.self] }
        set { self[BubbleMenuWidthKey.self] = newValue }
    }
}

struct BubbleCardContextMenu<Items: View>: ViewModifier {
    let heading: DaBinMenuHeading
    @ViewBuilder let items: () -> Items
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.bubbleMenuGrid) private var grid
    @Environment(\.bubbleMenuCardID) private var cardID
    @State private var openMenu: OpenBubbleCardMenu?
    @State private var activeMenuID: UUID?
    @State private var settledMenuID: UUID?
    @State private var reveal: CGFloat = 0
    @State private var menuWidth: CGFloat = 0
    @State private var viewportHeight: CGFloat?
    @State private var source = BubbleMenuFocusOrigin()
    @AccessibilityFocusState private var sourceAccessibilityFocused: Bool

    private struct HitAreas: PreferenceKey {
        static var defaultValue: [Anchor<CGRect>] { [] }
        static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
            value.append(contentsOf: nextValue())
        }
    }

    func body(content: Content) -> some View {
        if style.usesRoundedSurfaces {
            BubbleCardMenuLayout(reveal: reveal) {
                content
                    .environment(\.bubbleCardMenu, BubbleCardMenuRequest(heading: heading,
                        isOpen: activeMenuID != nil, registerFocusReturn: { source.focusButton = $0 },
                        present: { present($0, tint: $1, openedFromButton: true, restore: $2) }, dismiss: dismiss))
                    .anchorPreference(key: HitAreas.self, value: .bounds) { openMenu == nil ? [] : [$0] }
                    .overlay {
                        SecondaryClickTarget(source: source) { openContextMenu(accessibility: false) }
                            .accessibilityHidden(true)
                    }
                    .accessibilityFocused($sourceAccessibilityFocused)
                    .accessibilityAction(named: "Show actions") { openContextMenu(accessibility: true) }
                if let menu = openMenu {
                    BubbleMenuPanel(title: heading.rawValue, fillsAttachment: true, viewportHeight: viewportHeight, path: menu.path,
                        dismiss: { if openMenu?.id == menu.id { dismiss() } },
                        isPresented: { activeMenuID == menu.id }) { menu.items }
                        .id(menu.id)
                        .environment(\.bubbleMenuWidth, menuWidth)
                        .environment(\.daBinAccent, menu.tint)
                        .environment(\.opaqueBubbleMenuFaces, true)
                        .anchorPreference(key: HitAreas.self, value: .bounds) { [$0] }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { menuWidth = $0 }
                        .scaleEffect(0.965 + 0.035 * reveal, anchor: .topLeading)
                        .offset(y: -3 * (1 - reveal))
                        .opacity(reveal)
                        .allowsHitTesting(activeMenuID == menu.id)
                        .accessibilityHidden(activeMenuID != menu.id)
                        .onAppear { show(menu.id) }
                    BubbleMenuNeck(tint: menu.tint)
                        .opacity(reveal)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // During release the list gives space back gradually. Clip only
            // the retracting attachment so it cannot draw on the next card.
            .clipped()
            .backgroundPreferenceValue(HitAreas.self) { areas in
                if let menu = openMenu, activeMenuID == menu.id {
                    GeometryReader { bounds in
                        let frames = areas.map { bounds[$0] }
                        // The card hosts the ellipsis, but only the command panel
                        // is inside the menu. A first click on the card just closes it.
                        BubbleMenuOutsideClick(regions: Array(frames.suffix(1)), consumePrimaryClickIn: frames.first,
                            dismissWhenOffscreen: true,
                            revealAttachedMenu: settledMenuID == menu.id,
                            viewportHeightChanged: { viewportHeight = $0 },
                            ownsInput: { activeMenuID == menu.id }) {
                            if activeMenuID == menu.id { release(restoreFocus: false) }
                        }.accessibilityHidden(true)
                    }
                }
            }
            .onAppear {
                guard let cardID, let grid, let menu = grid.attached.take(cardID: cardID, source: source.id) else { return }
                openMenu = menu
                activeMenuID = menu.id
                settledMenuID = menu.id
                reveal = 1
            }
            .onDisappear {
                grid?.attached.unmount(source: source.id)
                source.focusButton = nil
                activeMenuID = nil
                openMenu = nil
                reveal = 0
            }
        } else {
            content.contextMenu { Text(heading.title); items() }
        }
    }

    private func present(_ items: AnyView, tint: Color, openedFromButton: Bool, restore: @escaping () -> Void) {
        let menu = OpenBubbleCardMenu(items: items, tint: tint, path: BubbleMenuPath(),
                                      restoreFocus: restore, openedFromButton: openedFromButton)
        if let grid, let cardID { grid.attached.remember(menu, cardID: cardID, source: source.id) }
        openMenu = menu
        activeMenuID = menu.id
        reveal = reduceMotion ? 1 : 0
    }

    private func show(_ id: UUID) {
        guard activeMenuID == id else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16), completionCriteria: .removed) {
            reveal = 1
        } completion: {
            if activeMenuID == id { settledMenuID = id }
        }
    }

    private func openContextMenu(accessibility: Bool) {
        let restore = source.restorePreviousResponder()
        present(AnyView(items()), tint: accent, openedFromButton: false) {
            restore()
            if accessibility { sourceAccessibilityFocused = true }
        }
    }

    private func dismiss() {
        release(restoreFocus: true)
    }

    private func release(restoreFocus: Bool) {
        guard let id = activeMenuID, openMenu?.id == id else { return }
        // Input belongs to the opener immediately. Only the inert pixels and
        // their list space live until the short release finishes.
        activeMenuID = nil
        grid?.attached.release(source: source.id)
        if restoreFocus, let menu = openMenu {
            if menu.openedFromButton, let focus = source.focusButton { focus() }
            else { menu.restoreFocus() }
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16), completionCriteria: .removed) {
            reveal = 0
        } completion: {
            if activeMenuID == nil && openMenu?.id == id { openMenu = nil }
        }
    }
}

/// An open attachment takes the available row. Short cards leave a lane
/// for commands. A full-width card or a narrow column puts them beneath it.
struct BubbleCardMenuLayout: Layout {
    var reveal: CGFloat
    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }
    struct Cache { var closedSize: CGSize? }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private let gap: CGFloat = 7
    private func arrangement(_ proposal: ProposedViewSize, _ subviews: Subviews)
        -> (size: CGSize, card: CGSize, panel: CGRect)? {
        guard let card = subviews.first else { return nil }
        guard subviews.count == 3 else {
            let size = card.sizeThatFits(proposal)
            return (size, size, .zero)
        }
        let idealCard = card.sizeThatFits(.unspecified)
        let naturalWidth = min(600, max(400, idealCard.width + gap + 208))
        let width = max(1, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? naturalWidth)
        let cardSize = card.sizeThatFits(.init(width: min(width, idealCard.width), height: nil))
        let beside = width >= 344 && width - cardSize.width - gap >= 164
        let room = beside ? width - cardSize.width - gap : min(width, max(208, cardSize.width))
        let menuWidth = min(560, room)
        // The ellipsis is on the trailing edge of the card. Put the panel
        // alongside that edge when possible and directly beneath it otherwise.
        let left = beside ? cardSize.width + gap : max(0, cardSize.width - menuWidth)
        let top = beside ? min(13, cardSize.height * 0.18) : cardSize.height + gap
        let height = subviews[1].sizeThatFits(.init(width: menuWidth, height: nil)).height
        let panel = CGRect(x: left, y: top, width: menuWidth, height: height)
        let reservedHeight = max(0, panel.maxY - cardSize.height) * min(1, max(0, reveal))
        return (CGSize(width: width, height: cardSize.height + reservedHeight), cardSize, panel)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let size = arrangement(proposal, subviews)?.size ?? .zero
        cache.closedSize = subviews.count == 1 ? size : nil
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if subviews.count == 1, cache.closedSize == bounds.size {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            return
        }
        guard let sizes = arrangement(ProposedViewSize(bounds.size), subviews) else { return }
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(sizes.card))
        if subviews.count == 3 {
            subviews[1].place(at: CGPoint(x: bounds.minX + sizes.panel.minX, y: bounds.minY + sizes.panel.minY),
                              anchor: .topLeading, proposal: ProposedViewSize(sizes.panel.size))
            let beside = sizes.panel.minX >= sizes.card.width
            let point = beside
                ? CGPoint(x: bounds.minX + sizes.card.width - 1, y: bounds.minY + sizes.panel.minY + 13)
                : CGPoint(x: bounds.minX + max(sizes.panel.minX, min(sizes.panel.maxX, sizes.card.width) - 24),
                          y: bounds.minY + sizes.card.height - 1)
            subviews[2].place(at: point, anchor: .topLeading,
                              proposal: ProposedViewSize(width: beside ? gap + 4 : 7, height: beside ? 7 : gap + 4))
        }
    }
}

private struct BubbleMenuNeck: View {
    let tint: Color
    var body: some View {
        Canvas { context, size in
            let horizontal = size.width > size.height
            func pt(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
                horizontal ? CGPoint(x: a * size.width, y: b * size.height)
                           : CGPoint(x: b * size.width, y: a * size.height)
            }
            var path = Path()
            path.move(to: pt(0, 0))
            path.addQuadCurve(to: pt(1, 0.08), control: pt(0.5, 0.73))
            path.addLine(to: pt(1, 1))
            path.addQuadCurve(to: pt(0, 0.96), control: pt(0.5, 0.32))
            path.closeSubpath()
            context.fill(path, with: .linearGradient(Gradient(colors: [tint, tint.opacity(0.55), tint]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
        }
    }
}

@MainActor private final class BubbleMenuFocusOrigin {
    let id = UUID()
    weak var window: NSWindow?
    var focusButton: (() -> Void)?

    func restorePreviousResponder() -> () -> Void {
        { [weak window, weak responder = window?.firstResponder] in
            guard let window, window.isKeyWindow, let responder else { return }
            if let view = responder as? NSView, view.window !== window { return }
            window.makeFirstResponder(responder)
        }
    }
}

/// Participate in secondary-click hit testing only. A normal click or drag
/// passes to the real text, file, button or drag surface underneath.
private struct SecondaryClickTarget: NSViewRepresentable {
    let source: BubbleMenuFocusOrigin
    let open: () -> Void
    final class Target: NSView {
        var openMenu: (() -> Void)?
        weak var source: BubbleMenuFocusOrigin?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            source?.window = window
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.window === window,
                  event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { openMenu?() }
        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { openMenu?() } else { super.mouseDown(with: event) }
        }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) {
        view.openMenu = open
        view.source = source
        source.window = view.window
    }
}

/// Observes pointer presses only while a custom menu is mounted.
struct BubbleMenuOutsideClick: NSViewRepresentable {
    var regions: [CGRect]? = nil
    var consumePrimaryClickIn: CGRect?
    var dismissWhenOffscreen = false
    var revealAttachedMenu = false
    var viewportHeightChanged: ((CGFloat) -> Void)? = nil
    var ownsInput: () -> Bool = { true }
    let dismiss: () -> Void
    final class Bounds: NSView {
        override var isFlipped: Bool { true }
        var regions: [CGRect]?
        var consumePrimaryClickIn: CGRect?
        var dismiss: (() -> Void)?
        var dismissWhenOffscreen = false
        var revealAttachedMenu = false
        var viewportHeightChanged: ((CGFloat) -> Void)?
        var ownsInput: () -> Bool = { true }
        private var revealedPanelSize: CGSize?
        private var revealedViewportSize: CGSize?
        private var revealedDocumentSize: CGSize?
        private weak var document: NSView?
        private weak var mountedWindow: NSWindow?
        private weak var clip: NSClipView?
        private var monitor: Any?
        private var externalClickMonitor: Any?
        // SwiftUI keeps outgoing views mounted for their close transition.
        // Only the matching, logically open presentation owns native input.
        private static let active = NSMapTable<NSWindow, Bounds>.weakToWeakObjects()
        static func current(in window: NSWindow) -> Bounds? {
            guard let owner = active.object(forKey: window), owner.ownsInput() else { return nil }
            return owner
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            mountedWindow = window
            let previous = Self.active.object(forKey: window)
            Self.active.setObject(self, forKey: window)
            // Changing SwiftUI presentation state during AppKit view insertion
            // would reenter layout. Dismiss only the superseded owner.
            if let previous, previous !== self {
                DispatchQueue.main.async { [weak previous, weak window] in
                    guard let previous, let window, previous.mountedWindow === window,
                          Self.active.object(forKey: window) !== previous, previous.ownsInput() else { return }
                    previous.dismiss?()
                }
            }
            configureClipObserver()
            revealPanelIfNeeded()
            NotificationCenter.default.addObserver(self, selector: #selector(closeMenu),
                name: NSApplication.didResignActiveNotification, object: nil)
            let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if window.styleMask.contains(.nonactivatingPanel) {
                // The board can already be inactive when another app is clicked.
                // Only observe button-downs; no coordinates or content are needed.
                externalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] _ in
                    self?.closeMenu()
                }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
                guard let self, let owner = self.window,
                      Self.current(in: owner) === self else { return event }
                if let frame = owner.contentView as? RobotAppFrameView, frame.handlesResizeMouseDown(event) {
                    return event
                }
                if event.type == .leftMouseDown, owner === event.window,
                   BubbleMenuResizeButton.contains(event.locationInWindow, in: owner) { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                let inside = self.bounds.intersection(self.visibleRect).contains(point) && (self.regions?.contains(where: { $0.contains(point) }) ?? true)
                if owner !== event.window || !inside {
                    let consume = owner === event.window && event.type == .leftMouseDown
                        && !event.modifierFlags.contains(.control) && self.consumePrimaryClickIn?.contains(point) == true
                    self.dismiss?()
                    if consume { return nil }
                }
                return event
            }
        }
        func configureClipObserver() {
            let next = dismissWhenOffscreen ? enclosingScrollView?.contentView : nil
            let nextDocument = next?.documentView
            guard next !== clip || nextDocument !== document else { return }
            if let document {
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: document)
            }
            if let clip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: clip)
            }
            clip = next
            document = nextDocument
            if let nextDocument {
                nextDocument.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrollGeometryChanged),
                    name: NSView.frameDidChangeNotification, object: nextDocument)
            }
            if let next {
                next.postsBoundsChangedNotifications = true
                next.postsFrameChangedNotifications = true
                // A status strip can resize the clip without moving its scroll origin.
                NotificationCenter.default.addObserver(self, selector: #selector(scrollGeometryChanged),
                    name: NSView.frameDidChangeNotification, object: next)
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                    name: NSView.boundsDidChangeNotification, object: next)
            }
        }

        /// A tall card can put its inline menu behind the workspace footer.
        /// Scroll the outer document just enough to expose the menu after layout.
        /// Changes to the scroll origin alone must never pull the user back.
        func revealPanelIfNeeded() {
            guard let window, Self.current(in: window) === self,
                  revealAttachedMenu, let clip, let document, let panel = regions?.last,
                  panel.height > 0, clip.bounds.height > 0,
                  panel.size != revealedPanelSize || clip.bounds.size != revealedViewportSize ||
                  document.bounds.size != revealedDocumentSize else { return }
            revealedPanelSize = panel.size
            revealedViewportSize = clip.bounds.size
            revealedDocumentSize = document.bounds.size
            DispatchQueue.main.async { [weak self, weak clip] in
                guard let self, let clip, let window = self.window, Self.current(in: window) === self,
                      self.revealAttachedMenu,
                      let document = clip.documentView, let region = self.regions?.last else { return }
                self.viewportHeightChanged?(clip.bounds.height)
                let rect = document.convert(region, from: self)
                let visible = clip.documentVisibleRect
                if rect.minY < visible.minY || rect.maxY > visible.maxY {
                    document.scrollToVisible(NSRect(x: visible.midX, y: rect.minY, width: 1, height: rect.height))
                }
            }
        }

        // SwiftUI can grow its document a layout pass after the viewport changes.
        // Retry the reveal once the previous, smaller scroll limit is gone.
        @objc private func scrollGeometryChanged() { revealPanelIfNeeded() }

        @objc private func scrolled() {
            guard let clip, let window, Self.current(in: window) === self else { return }
            revealPanelIfNeeded()
            let viewport = convert(clip.bounds, from: clip)
            // Keep the attachment mounted while either its source or its panel
            // is visible, including while the reveal scroll is settling.
            if let source = consumePrimaryClickIn, viewport.intersects(source) { return }
            if let regions, !regions.contains(where: viewport.intersects) { dismiss?() }
        }

        func stopMonitoring() {
            if let externalClickMonitor {
                NSEvent.removeMonitor(externalClickMonitor)
                self.externalClickMonitor = nil
            }
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            NotificationCenter.default.removeObserver(self)
            if let mountedWindow, Self.active.object(forKey: mountedWindow) === self {
                Self.active.removeObject(forKey: mountedWindow)
            }
            mountedWindow = nil
            clip = nil
            document = nil
            revealedDocumentSize = nil
            revealedPanelSize = nil
            revealedViewportSize = nil
        }

        @objc private func closeMenu() {
            guard let window, Self.current(in: window) === self else { return }
            dismiss?()
        }
    }
    func makeNSView(context: Context) -> Bounds {
        let view = Bounds()
        view.ownsInput = ownsInput
        return view
    }
    func updateNSView(_ view: Bounds, context: Context) {
        view.regions = regions
        view.consumePrimaryClickIn = consumePrimaryClickIn
        view.dismiss = dismiss
        view.dismissWhenOffscreen = dismissWhenOffscreen
        view.revealAttachedMenu = revealAttachedMenu
        view.viewportHeightChanged = viewportHeightChanged
        view.ownsInput = ownsInput
        view.configureClipObserver()
        view.revealPanelIfNeeded()
    }
    static func dismantleNSView(_ view: Bounds, coordinator: ()) { view.stopMonitoring() }
}
