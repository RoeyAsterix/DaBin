import AppKit
import Combine
import SwiftUI

/// Stable identities belong to the production editor, independently of its
/// text, accessibility label or SwiftUI's private native view identifiers.
enum NavigationEditorTarget: String {
    case newTask = "navigation-editor:new-task"
    case newNote = "navigation-editor:new-note"
    case detailTitle = "navigation-editor:detail-title"
    case recoveredComment = "navigation-editor:recovered-comment"
    case commentComposer = "navigation-editor:comment-composer"
}

@MainActor struct NavigationEditorRegion: NSViewRepresentable {
    let target: NavigationEditorTarget
    var isActive = true
    func makeNSView(context: Context) -> NavigationEditorRegionView {
        let view = NavigationEditorRegionView(target: target)
        view.isActive = isActive
        return view
    }
    func updateNSView(_ view: NavigationEditorRegionView, context: Context) {
        view.target = target; view.isActive = isActive
        view.rememberMountedEditor()
    }
}

/// The region is attached directly to one editor. SwiftUI does not copy its
/// virtual accessibility identifiers to NSTextView/NSTextField, so match that
/// region's native control by its actual layout. Never identify an editor from
/// user text, a translated label, or its position in a list of controls.
@MainActor final class NavigationEditorRegionView: NSView {
    var target: NavigationEditorTarget
    var isActive = true {
        didSet {
            guard oldValue, !isActive, let window, let responder = window.firstResponder,
                  let editor = mountedEditor, editor.window === window else { return }
            if responder === editor || (editor as? NSTextField)?.currentEditor() === responder {
                window.makeFirstResponder(nil)
            }
        }
    }
    private weak var mountedEditor: NSView?
    init(target: NavigationEditorTarget) { self.target = target; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        rememberMountedEditor()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.rememberMountedEditor() }
    }

    func rememberMountedEditor() {
        guard isActive, let root = window?.contentView, let editor = editor(in: root) else { return }
        mountedEditor = editor
    }

    static func regions(in view: NSView) -> [NavigationEditorRegionView] {
        (view as? NavigationEditorRegionView).map { [$0] } ?? view.subviews.flatMap { regions(in: $0) }
    }

    func editor(in root: NSView) -> NSView? {
        let region = convert(bounds, to: root)
        guard isActive, region.width > 0, region.height > 0, !isHiddenOrHasHiddenAncestor else { return nil }
        func controls(in view: NSView) -> [NSView] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return [text] }
            return view.subviews.flatMap { controls(in: $0) }
        }
        let matches = controls(in: root).compactMap { view -> (NSView, CGFloat)? in
            guard !view.isHiddenOrHasHiddenAncestor else { return nil }
            let surface = view is NSTextView ? (view.enclosingScrollView ?? view) : view
            let frame = surface.convert(surface.bounds, to: root)
            let intersection = region.intersection(frame)
            let area = min(region.width * region.height, frame.width * frame.height)
            guard area > 0, !intersection.isNull,
                  intersection.width * intersection.height / area > 0.75 else { return nil }
            return (view, abs(region.midX - frame.midX) + abs(region.midY - frame.midY))
        }
        return matches.min { $0.1 < $1.1 }?.0
    }
}

/// A native destination around the existing board. Normal child hit testing
/// stays intact, so captures, filters and the movable header remain interactive.
@MainActor
final class DailyCaptureHostingView: NSHostingView<BoardView> {
    private weak var state: AppState?
    private(set) var workspaceInput: WorkspaceInputController!
    var onPaste: (() -> Void)?
    var onDrop: ((NSPasteboard) -> Void)?
    var onDragState: ((Bool) -> Void)?
    var searchPasteboardProvider: () -> NSPasteboard = { .general }
    private var lastPasteEvent: NSEvent?
    private var lastSearchPasteEvent: NSEvent?
    private var navigationFocusRequestRevision: UInt = 0
    private var searchFocusSubscription: AnyCancellable?
    private var searchKeyWindowSubscription: AnyCancellable?
    private var pendingSearchFocus = false
    private var searchFocusQueued = false
    private var searchPointerOwnership: SearchPointerOwnership?

    private final class SearchPointerOwnership {
        weak var field: NSTextField?
        var route: BoardRoute
        var navigationRevision: UInt
        let windowNumber: Int
        init(field: NSTextField, route: BoardRoute, navigationRevision: UInt, windowNumber: Int) {
            self.field = field
            self.route = route
            self.navigationRevision = navigationRevision
            self.windowNumber = windowNumber
        }
    }

    init(state: AppState, theme: ThemeSettings? = nil, dayExportController: DayExportActionController? = nil) {
        self.state = state
        let boardTheme = theme ?? ThemeSettings()
        super.init(rootView: BoardView(state: state, theme: boardTheme, dayExportController: dayExportController))
        workspaceInput = WorkspaceInputController(state: state, host: self, theme: boardTheme)
        sizingOptions = []
        registerForDraggedTypes(InputService.dragTypes + [ExplorerTransfer.pasteboardType])
        // AppState emits on the main actor. A mounted Search field must own
        // the next key in this same explicit command, before a queued layout.
        searchFocusSubscription = state.$globalSearchFocusRequest.dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.requestSearchEditorFocus() }
            }
    }

    @MainActor required init(rootView: BoardView) { fatalError("Use init(state:)") }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var acceptsCapture: Bool {
        guard let state, !state.isTutorialPresented, !state.isArchiveOperationRunning,
              !state.showingProjectManagement, !threadCoversBoard else { return false }
        // Day and Tasks accept independent batches while earlier files arrive.
        // Other destinations use consumers that reject a second active import;
        // do not acknowledge a native drop or shortcut they cannot save.
        switch state.route {
        case .daily, .reminders: return true
        case .inbox: return !state.isImporting
        case .library: return state.workspace.mode == .collection && !state.isImporting
        case .detail: return state.selectedCapture.map { state.canReceiveTaskAttachments(to: $0) } ?? false
        default: return false
        }
    }
    private var threadCoversBoard: Bool {
        state?.aiWorkThreadCaptureID != nil && bounds.width < AIWorkBoardLayout.splitWidth
    }
    private var isEditingText: Bool {
        if let text = window?.firstResponder as? NSTextView { return text.isEditable }
        if let field = window?.firstResponder as? NSTextField { return field.isEditable }
        return false
    }
    var canPasteCapture: Bool { acceptsCapture && !isEditingText && onPaste != nil }
    var canPasteSearch: Bool {
        state?.route == .search && state?.showingProjectManagement == false && !threadCoversBoard
            && !isEditingText && window?.attachedSheet == nil
            && searchTextField != nil
    }

    private var searchTextField: NSTextField? {
        func find(in view: NSView) -> NSTextField? {
            // SwiftUI keeps the accessibility identifier on its virtual
            // element, while the native text field retains its placeholder.
            if let field = view as? NSTextField, field.isEditable,
               BoardView.isWorkspaceSearchPrompt(field.placeholderString) { return field }
            for child in view.subviews {
                if let field = find(in: child) { return field }
            }
            return nil
        }
        return find(in: self)
    }

    /// Pointer intent is claimed before AppKit dispatches the exact Search click.
    /// A late declarative row-focus commit must not replace its native editor.
    func prepareSearchPointerIntent(_ event: NSEvent) {
        if event.type == .keyDown, (event.keyCode == 48 || event.keyCode == 53) {
            clearSearchPointerOwnership()
            return
        }
        guard [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) else { return }
        clearSearchPointerOwnership()
        guard event.type == .leftMouseDown, let state, let window,
              event.windowNumber == window.windowNumber, window.isVisible,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              !state.isTutorialPresented, !state.showingProjectManagement,
              !state.isNavigationBlocked, !state.isArchiveOperationRunning, !threadCoversBoard,
              let field = searchTextField, field.isEnabled, !field.isHiddenOrHasHiddenAncestor,
              field.bounds.contains(field.convert(event.locationInWindow, from: nil)),
              let root = window.contentView else { return }
        let point = root.superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
        guard let hit = root.hitTest(point),
              hit === field || hit.isDescendant(of: field) || hit === field.currentEditor() else { return }
        navigationFocusRequestRevision &+= 1
        searchPointerOwnership = SearchPointerOwnership(field: field, route: state.route,
            navigationRevision: state.navigationTransitionRevision, windowNumber: window.windowNumber)
    }

    func clearSearchPointerOwnership() { searchPointerOwnership = nil }

    func searchEditorAlreadyOwnsFocus(for responder: NSResponder?) -> Bool {
        guard let field = searchTextField, responder === field,
              let editor = field.currentEditor() as? NSTextView, editor.isFieldEditor,
              window?.firstResponder === editor else { return false }
        return true
    }

    func allowsSearchPointerFocusTransfer(to responder: NSResponder?) -> Bool {
        guard let ownership = searchPointerOwnership else { return true }
        guard let state, let window, let field = ownership.field,
              field.window === window, ownership.windowNumber == window.windowNumber,
              window.isVisible, !field.isHiddenOrHasHiddenAncestor, field.isEnabled, field.isEditable,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              !state.isTutorialPresented, !state.showingProjectManagement,
              !state.isNavigationBlocked, !state.isArchiveOperationRunning, !threadCoversBoard else {
            clearSearchPointerOwnership()
            return true
        }
        if ownership.route != state.route || ownership.navigationRevision != state.navigationTransitionRevision {
            // The first native character opens Search without replacing its
            // permanent editor. That same edit keeps pointer ownership; real
            // navigation, including leaving Search, expires it.
            guard ownership.route != .search, state.route == .search,
                  state.navigationTransitionRevision == ownership.navigationRevision &+ 1,
                  let editor = field.currentEditor() as? NSTextView,
                  window.firstResponder === editor, !editor.string.isEmpty else {
                clearSearchPointerOwnership()
                return true
            }
            ownership.route = state.route
            ownership.navigationRevision = state.navigationTransitionRevision
        }
        if responder === field { return true }
        if let editor = responder as? NSTextView,
           field.currentEditor() === editor || (editor.isFieldEditor && (editor.delegate as? NSTextField) === field) {
            return true
        }
        // Explicit public responder targets remain valid programmatic handoffs.
        // Stale declarative row proxies are not native controls or the owned host.
        if responder === self || responder === window || responder is NSControl {
            clearSearchPointerOwnership()
            return true
        }
        // Actual editor-to-editor navigation is legitimate even without a click.
        // Search's field editor is allowed above during its reentrant setup.
        if let view = responder as? NSView, view.window === window,
           ((view as? NSTextField)?.isEditable == true || (view as? NSTextView)?.isEditable == true) {
            clearSearchPointerOwnership()
            return true
        }
        return false
    }

    /// A search command can arrive before SwiftUI mounts its field or while
    /// this nonactivating panel is waiting for keyboard ownership. Retain the
    /// request until both are ready; do not refocus on ordinary redraws.
    private func requestSearchEditorFocus() {
        guard state?.route == .search, state?.isTutorialPresented == false,
              state?.showingProjectManagement == false, NSApp.modalWindow == nil else { return }
        pendingSearchFocus = true
        if let window, window.isVisible, window.attachedSheet == nil {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        }
        focusSearchEditorIfReady()
        queueSearchEditorFocus()
    }

    /// Use the permanent native field immediately when it is ready. Hidden,
    /// non-key or still-mounting windows retain the same guarded pending request.
    private func focusSearchEditorIfReady() {
        guard pendingSearchFocus else { return }
        guard state?.route == .search, state?.isTutorialPresented == false,
              state?.showingProjectManagement == false else {
            pendingSearchFocus = false
            return
        }
        guard let window, window.isVisible, window.isKeyWindow else { return }
        guard window.attachedSheet == nil, NSApp.modalWindow == nil else {
            pendingSearchFocus = false
            return
        }
        guard state?.isNavigationBlocked == false,
              let field = searchTextField, !field.isHiddenOrHasHiddenAncestor else { return }
        if let editor = field.currentEditor(), window.firstResponder === editor {
            pendingSearchFocus = false
        } else {
            pendingSearchFocus = !window.makeFirstResponder(field)
        }
    }

    private func queueSearchEditorFocus() {
        guard pendingSearchFocus, !searchFocusQueued else { return }
        searchFocusQueued = true
        // A field that is not ready yet may still need one layout/key-window turn.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.searchFocusQueued = false
            self.focusSearchEditorIfReady()
        }
    }

    override func layout() {
        guard !WorkspaceZoomWindowRendering.deferLayoutIfResizing(self) else { return }
        super.layout()
        queueSearchEditorFocus()
    }

    /// Recover the query editor when a result or header control owns focus.
    /// Native editors keep their normal selection-aware responder-chain paste.
    @discardableResult
    func pasteSearch(_ sender: Any?) -> Bool {
        guard canPasteSearch, let field = searchTextField, let window else { return false }
        let pasteboard = searchPasteboardProvider()
        guard pasteboard.string(forType: .string) != nil,
              window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else { return true }
        _ = editor.readSelection(from: pasteboard, type: .string)
        return true
    }

    @discardableResult
    func handleSearchPasteShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard state?.route == .search, let window, event.windowNumber == window.windowNumber,
              event.type == .keyDown, modifiers == .command,
              event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
        if let previous = lastSearchPasteEvent,
           previous === event || (previous.timestamp == event.timestamp && previous.windowNumber == event.windowNumber
                && previous.keyCode == event.keyCode && previous.modifierFlags == event.modifierFlags) { return true }
        guard canPasteSearch else { return false }
        guard !event.isARepeat else { return true }
        lastSearchPasteEvent = event
        return pasteSearch(nil)
    }

    override func viewDidMoveToWindow() {
        clearSearchPointerOwnership()
        super.viewDidMoveToWindow()
        searchKeyWindowSubscription = window.map { target in
            NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
                .sink { [weak self, weak target] notification in
                    guard let target, notification.object as? NSWindow === target else { return }
                    self?.queueSearchEditorFocus()
                }
        }
        queueSearchEditorFocus()
        navigationFocusRequestRevision &+= 1
        workspaceInput?.attach(to: window)
        state?.onCaptureNavigationFocus = { [weak self] in
            guard let self, let view = self.window?.firstResponder as? NSView else { return nil }
            let editor = view as? NSTextView
            let field = editor?.delegate as? NSTextField
            let control = field ?? view
            let boundTarget = NavigationEditorRegionView.regions(in: self).first { $0.editor(in: self) === control }?.target
            let identifier = boundTarget?.rawValue ?? control.identifier?.rawValue
                ?? (BoardView.isWorkspaceSearchPrompt(field?.placeholderString) ? "global-search" : nil)
            guard let identifier else { return nil }
            let focus = NativeNavigationFocus(identifier: identifier, location: editor?.selectedRange().location,
                                              length: editor?.selectedRange().length)
            return focus.encoded
        }
        state?.onRestoreNavigationFocus = { [weak self] encoded in
            guard let self else { return }
            self.navigationFocusRequestRevision &+= 1
            guard let encoded, let state = self.state, let targetWindow = self.window else { return }
            let requestRevision = self.navigationFocusRequestRevision
            let transitionRevision = state.navigationTransitionRevision
            let focus = NativeNavigationFocus.decode(encoded)
            DispatchQueue.main.async { [weak self, weak targetWindow] in
                guard let self, let window = self.window, window === targetWindow, window.isKeyWindow,
                      self.state?.showingProjectManagement == false,
                      self.navigationFocusRequestRevision == requestRevision,
                      self.state?.navigationTransitionRevision == transitionRevision else { return }
                self.layoutSubtreeIfNeeded()
                @MainActor func find(_ view: NSView) -> NSView? {
                    if view.identifier?.rawValue == focus.identifier { return view }
                    for child in view.subviews { if let found = find(child) { return found } }
                    return nil
                }
                let boundTarget = NavigationEditorTarget(rawValue: focus.identifier).flatMap { target in
                    NavigationEditorRegionView.regions(in: self).first { $0.target == target }?.editor(in: self)
                }
                let target = boundTarget ?? (focus.identifier == "global-search" ? self.searchTextField : find(self))
                if let target, window.makeFirstResponder(target),
                   self.state?.navigationTransitionRevision == transitionRevision,
                   let editor = window.firstResponder as? NSTextView,
                   editor === target || (target as? NSTextField)?.currentEditor() === editor {
                    editor.setSelectedRange(focus.selection(clampedTo: (editor.string as NSString).length))
                }
            }
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @discardableResult
    func handlePasteShortcut(_ event: NSEvent) -> Bool {
        guard RobotView.isPasteShortcut(event) else { return false }
        // AppKit may dispatch the same gesture via the panel, hosting view and
        // Edit menu. A consumed event stays consumed even when its first
        // dispatch starts an import and temporarily disables new intake.
        if let lastPasteEvent,
           lastPasteEvent === event ||
           (lastPasteEvent.timestamp == event.timestamp &&
            lastPasteEvent.windowNumber == event.windowNumber &&
            lastPasteEvent.keyCode == event.keyCode &&
            lastPasteEvent.modifierFlags == event.modifierFlags) { return true }
        guard canPasteCapture else { return false }
        guard !event.isARepeat else { return true }
        lastPasteEvent = event
        onPaste?()
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleSearchPasteShortcut(event) || handlePasteShortcut(event) || workspaceInput.key(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleSearchPasteShortcut(event), !handlePasteShortcut(event), !workspaceInput.key(event) { super.keyDown(with: event) }
    }

    func pasteCapture(_ sender: Any?) {
        guard canPasteCapture else { return }
        if let event = NSApp.currentEvent, handlePasteShortcut(event) { return }
        onPaste?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { clearDropTarget() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { updateDrop(sender) == .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearDropTarget() }
        guard acceptsDrop(sender), let onDrop else { return false }
        // Keep native file URL transfer grants alive by consuming the
        // pasteboard synchronously inside AppKit's accepted drop callback.
        onDrop(sender.draggingPasteboard)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { clearDropTarget() }
    override func draggingEnded(_ sender: NSDraggingInfo) { clearDropTarget() }

    func clearDropTarget() { setDropActive(false) }

    private func acceptsDrop(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsCapture, onDrop != nil, window?.attachedSheet == nil,
              sender.draggingSourceOperationMask.contains(.copy) else { return false }
        if state?.aiWorkThreadCaptureID != nil,
           convert(sender.draggingLocation, from: nil).x >= AIWorkBoardLayout.sidebarWidth { return false }
        if state?.route == .detail {
            // A focused title/comment must not disable the entire task. Only
            // the editor under this drop keeps normal text-editing ownership.
            guard !TaskAttachmentDropPolicy.isOverEditableText(at: sender.draggingLocation, in: self) else { return false }
            return sender.draggingPasteboard.types?.contains(ExplorerTransfer.pasteboardType) == true
                || InputService.canReceive(sender.draggingPasteboard)
        }
        return !isEditingText && InputService.canReceive(sender.draggingPasteboard)
    }

    private func updateDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = acceptsDrop(sender)
        setDropActive(accepted)
        return accepted ? .copy : []
    }

    private func setDropActive(_ active: Bool) {
        // The route can clear the visible highlight between drag callbacks.
        // Reconcile it on every update; the state owner suppresses duplicates.
        if active { workspaceInput.cancel() }
        onDragState?(active)
    }
}

/// Panel fallback handles paste with a button or the window itself focused.
/// Native text editors continue to receive their own normal paste actions.
@MainActor
final class DailyCapturePanel: DaBinPanel {
    var onRequestClose: (() -> Void)?
    weak var captureHostingView: DailyCaptureHostingView?
    private var captureView: DailyCaptureHostingView? {
        captureHostingView ?? contentView as? DailyCaptureHostingView
    }

    override func sendEvent(_ event: NSEvent) {
        // Local menu monitors already had first choice (including submenu Back).
        // A hover-opened menu has no keyboard selection but still owns Escape.
        if event.type == .keyDown, event.keyCode == 53, event.window === self,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           attachedSheet == nil, NSApp.modalWindow == nil,
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           let dismiss = BubbleMenuOutsideClick.Bounds.current(in: self)?.dismiss {
            dismiss()
            return
        }
        captureView?.prepareSearchPointerIntent(event)
        if captureView?.workspaceInput.handle(event) == true { return }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        // A native field and its active field editor are the same logical owner.
        // Re-entering that field would select already-typed text on a redraw.
        if captureView?.searchEditorAlreadyOwnsFocus(for: responder) == true { return true }
        guard captureView?.allowsSearchPointerFocusTransfer(to: responder) != false else { return false }
        return super.makeFirstResponder(responder)
    }

    override func resignKey() {
        captureView?.clearSearchPointerOwnership()
        super.resignKey()
    }

    override func orderOut(_ sender: Any?) {
        captureView?.clearSearchPointerOwnership()
        super.orderOut(sender)
    }

    func admitPreviewGesture(_ event: NSEvent, in view: NSView? = nil) -> CapturePreviewGestureAdmission? {
        captureView?.workspaceInput.admitPreviewGesture(event, in: view)
    }

    func ownsPreviewGesture(_ event: NSEvent, in view: NSView) -> Bool {
        captureView?.workspaceInput.ownsPreviewGesture(event, in: view) ?? false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if event.type == .keyDown, modifiers == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w", let onRequestClose {
            onRequestClose()
            return true
        }
        return captureView?.handleSearchPasteShortcut(event) == true
            || captureView?.handlePasteShortcut(event) == true
            || captureView?.workspaceInput.key(event) == true || super.performKeyEquivalent(with: event)
    }

    override func performClose(_ sender: Any?) {
        if let onRequestClose { onRequestClose() }
        else { super.performClose(sender) }
    }

    override func keyDown(with event: NSEvent) {
        if captureView?.handleSearchPasteShortcut(event) != true,
           captureView?.handlePasteShortcut(event) != true,
           captureView?.workspaceInput.key(event) != true { super.keyDown(with: event) }
    }

    @objc func navigateBack(_ sender: Any?) { dispatch(.back) }
    @objc func navigateForward(_ sender: Any?) { dispatch(.forward) }
    @objc func zoomWorkspaceIn(_ sender: Any?) { dispatch(.zoomIn) }
    @objc func zoomWorkspaceOut(_ sender: Any?) { dispatch(.zoomOut) }
    @objc func resetWorkspaceZoom(_ sender: Any?) { dispatch(.resetZoom) }
    func dispatch(_ command: WorkspaceCommand) {
        let event = NSApp.currentEvent
        let commandEvent = event?.type == .keyDown && WorkspaceInputPolicy.command(
            characters: event?.charactersIgnoringModifiers ?? "", modifiers: event?.modifierFlags ?? []) == command ? event : nil
        // These explicit View-menu commands always name the workspace. Generic
        // keyboard zoom is dispatched separately and can target the preview.
        _ = captureView?.workspaceInput.perform(command, event: commandEvent, target: .workspace)
    }
    func canPerformWorkspaceCommand(_ command: WorkspaceCommand) -> Bool {
        captureView?.workspaceInput.enabled(command, target: .workspace) == true
    }
    private func command(for action: Selector?) -> WorkspaceCommand? {
        switch action {
        case #selector(navigateBack(_:)): return .back
        case #selector(navigateForward(_:)): return .forward
        case #selector(zoomWorkspaceIn(_:)): return .zoomIn
        case #selector(zoomWorkspaceOut(_:)): return .zoomOut
        case #selector(resetWorkspaceZoom(_:)): return .resetZoom
        default: return nil
        }
    }

    @objc func paste(_ sender: Any?) {
        if captureView?.pasteSearch(sender) != true { captureView?.pasteCapture(sender) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let command = command(for: item.action) { return canPerformWorkspaceCommand(command) }
        if item.action == #selector(paste(_:)) {
            return captureView?.canPasteSearch == true || captureView?.canPasteCapture == true
        }
        return super.validateUserInterfaceItem(item)
    }
}

/// Stores only a control identity and UTF-16 selection offsets, never editor
/// text. Returning to a field must not select or overwrite its contents.
struct NativeNavigationFocus: Codable {
    var identifier: String
    var location: Int?
    var length: Int?
    var encoded: String? { try? String(data: JSONEncoder().encode(self), encoding: .utf8) }
    static func decode(_ value: String) -> Self {
        guard let data = value.data(using: .utf8), let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self(identifier: value)
        }
        return decoded
    }
    func selection(clampedTo count: Int) -> NSRange {
        let location = min(max(0, location ?? count), count)
        return NSRange(location: location, length: min(max(0, length ?? 0), count - location))
    }
}
