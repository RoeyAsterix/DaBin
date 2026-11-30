import AppKit
import Combine
import SwiftUI

/// Document surfaces opt out before the window's workspace dispatcher chooses
/// an owner. This also covers passive overlays whose hitTest intentionally is nil.
@MainActor protocol DaBinDocumentGestureOwner: AnyObject {}

/// Preview interceptors ask the window's existing input owner before consuming
/// an event. Ordinary native scrolling and system accessibility keep their
/// normal AppKit path; a competing owner or blocker consumes only zoom input.
@MainActor enum CapturePreviewGestureAdmission: Equatable {
    case preview, consumed, native

    static func resolve(_ event: NSEvent, in view: NSView) -> Self {
        guard let window = view.window, event.window === window,
              window.isVisible, !view.isHiddenOrHasHiddenAncestor else { return .native }
        if let panel = window as? DailyCapturePanel, let admission = panel.admitPreviewGesture(event, in: view) { return admission }
        // Standalone extended canvases have no workspace dispatcher to consult.
        // Keep their native behavior without bypassing system zoom or a modal.
        if event.modifierFlags.contains(.control) { return .native }
        if window.attachedSheet != nil || NSApp.modalWindow != nil { return .consumed }
        if event.phase.contains(.mayBegin) || event.phase.contains(.cancelled) { return .consumed }
        return .preview
    }

    /// Only the exact preview that accepted the gesture may continue outside
    /// its bounds. Another preview under the pointer must leave that event for
    /// its original owner, including the final event after ownership clears.
    static func ownsGesture(_ event: NSEvent, in view: NSView) -> Bool {
        guard let panel = view.window as? DailyCapturePanel else { return false }
        return panel.ownsPreviewGesture(event, in: view)
    }
}

@MainActor struct WorkspaceInputRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> WorkspaceInputRegionView { WorkspaceInputRegionView() }
    func updateNSView(_ nsView: WorkspaceInputRegionView, context: Context) {}
}
@MainActor final class WorkspaceInputRegionView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum WorkspaceCommand: Equatable {
    case back, forward, zoomIn, zoomOut, resetZoom

    var isZoom: Bool { self == .zoomIn || self == .zoomOut || self == .resetZoom }
}
enum WorkspaceCommandTarget: Equatable { case automatic, workspace }

/// Pure input classification keeps driver-specific button mapping small and
/// leaves every unrecognized input to AppKit. Never infer navigation from
/// ordinary wheel deltas: only AppKit's completed native swipe amount commits.
enum WorkspaceInputPolicy {
    static func command(characters: String, modifiers: NSEvent.ModifierFlags) -> WorkspaceCommand? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard flags == .command || flags == [.command, .shift] else { return nil }
        switch characters {
        case "[" where flags == .command: return .back
        case "]" where flags == .command: return .forward
        case "=", "+": return .zoomIn
        case "-" where flags == .command: return .zoomOut
        case "0" where flags == .command: return .resetZoom
        default: return nil
        }
    }
    static func auxiliaryButton(_ number: Int) -> WorkspaceCommand? {
        switch number { case 3: return .back; case 4: return .forward; default: return nil }
    }
    static func completedSwipe(amount: CGFloat, cancelled: Bool) -> WorkspaceCommand? {
        guard !cancelled, amount.isFinite, abs(amount) >= 0.99 else { return nil }
        return amount > 0 ? .back : .forward
    }
    static func qualifiesForWheelZoom(modifiers: NSEvent.ModifierFlags, momentum: NSEvent.Phase) -> Bool {
        modifiers.contains(.command) && !modifiers.contains(.control) && momentum.isEmpty
    }
}

/// Window-local gesture ownership. No monitors, permission prompts, background
/// hooks or blocking event loops. Child ownership is latched for a whole gesture.
@MainActor final class WorkspaceInputController {
    enum Owner: Equatable { case undecided, child, scrolling, zoom, swipe }
    private weak var state: AppState?
    private weak var host: NSView?
    private(set) var owner: Owner?
    private var pendingFactor: CGFloat?
    private var pinchStartFactor: CGFloat?
    private var pinchStartPoint: CGPoint?
    private var displayTimer: Timer?
    private var wheelTimer: Timer?
    private var gestureGeneration = 0
    private var receivedBegan = false
    private var beganOverHorizontalScroller = false
    private var consumesZoomMomentum = false
    private weak var routedGestureEvent: NSEvent?
    private var routedGestureConsumed = false
    private var routedGestureBelongsToDocument = false
    private weak var admittedPreviewEvent: NSEvent?
    private weak var previewGestureView: NSView?
    private weak var routedPreviewGestureView: NSView?
    private var checkingFirstResponder = false
    private var lastCommandEvent: EventIdentity?
    private var handledAuxiliaryButtons = Set<Int>()
    private var cancelledAuxiliaryButtons = Set<Int>()
    private var observers: [NSObjectProtocol] = []
    private var zoomAvailabilitySubscription: AnyCancellable?
    private var previewAvailabilitySubscription: AnyCancellable?
    var swipePreference: () -> Bool = { NSEvent.isSwipeTrackingFromScrollEventsEnabled }
    /// The real recognizer owns completion/cancellation and semantic direction.
    /// Injection lets native fixtures verify callbacks without global gestures.
    var trackSwipe: (NSEvent, CGFloat, CGFloat, @escaping (CGFloat, NSEvent.Phase, Bool, UnsafeMutablePointer<ObjCBool>) -> Void) -> Void = { event, minimum, maximum, handler in
        event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
            dampenAmountThresholdMin: minimum, max: maximum, usingHandler: handler)
    }
    private struct EventIdentity: Equatable {
        var timestamp: TimeInterval; var window: Int; var type: UInt; var key: UInt16
        var modifiers: UInt; var characters: String?
        init(_ event: NSEvent) {
            timestamp = event.timestamp; window = event.windowNumber; type = event.type.rawValue
            switch event.type {
            case .keyDown: key = event.keyCode
            case .otherMouseUp, .otherMouseDown: key = UInt16(clamping: event.buttonNumber)
            default: key = 0
            }
            modifiers = event.modifierFlags.rawValue
            characters = event.type == .keyDown ? event.charactersIgnoringModifiers : nil
        }
    }
    private weak var theme: ThemeSettings?

    init(state: AppState, host: NSView, theme: ThemeSettings? = nil) {
        self.state = state; self.host = host; self.theme = theme
        zoomAvailabilitySubscription = state.workspaceZoom.$isEnabled
            .combineLatest(state.workspaceZoom.$isZoomEnabled)
            .map { $0 && $1 }.removeDuplicates().dropFirst().sink { [weak self] enabled in
            guard !enabled, let self else { return }
            // @Published emits before the new value is stored. Discard the
            // queued frame before ending its owner so disabling cannot apply
            // one last zoom tick or leave a gesture blocking navigation.
            self.pendingFactor = nil
            self.displayTimer?.invalidate(); self.displayTimer = nil
            self.wheelTimer?.invalidate(); self.wheelTimer = nil
            self.consumesZoomMomentum = false
            if self.owner == .zoom || self.pinchStartFactor != nil { self.cancel() }
            self.state?.workspaceZoom.anchorInWindow = nil
        }
        previewAvailabilitySubscription = state.workspaceZoom.$isZoomEnabled.dropFirst().sink { [weak self] enabled in
            guard !enabled, let self, self.owner == .child else { return }
            self.cancel()
        }
    }
    func attach(to window: NSWindow?) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        handledAuxiliaryButtons.removeAll()
        cancelledAuxiliaryButtons.removeAll()
        guard let window else { cancel(); return }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.willBeginSheetNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { self.cancelledAuxiliaryButtons.formUnion(self.handledAuxiliaryButtons) }
                    self?.handledAuxiliaryButtons.removeAll()
                    self?.cancel()
                }
            })
        }
    }
    deinit {
        displayTimer?.invalidate(); wheelTimer?.invalidate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
    private var window: NSWindow? { host?.window }
    private var nativeInputBlocked: Bool {
        guard let window, window.isVisible else { return true }
        return window.attachedSheet != nil || NSApp.modalWindow != nil
            || (window.firstResponder as? NSTextView)?.hasMarkedText() == true
            || NSEvent.pressedMouseButtons & 1 != 0
    }
    var blocked: Bool { state?.isWorkspaceInputBlocked != false || nativeInputBlocked }
    private func isManagementBack(_ command: WorkspaceCommand) -> Bool {
        command == .back && state?.showingProjectManagement == true
    }
    private var managementBackInputBlocked: Bool {
        nativeInputBlocked || state?.navigationWindowInteractionBlocked != false
    }
    func enabled(_ command: WorkspaceCommand, target: WorkspaceCommandTarget = .automatic) -> Bool {
        guard let state else { return false }
        if isManagementBack(command) {
            return !managementBackInputBlocked && state.canReturnFromProjectManagement
        }
        guard !blocked else { return false }
        if target == .automatic, let preview = state.activeCapturePreviewZoom {
            switch command {
            case .zoomIn: return preview.canZoomIn
            case .zoomOut: return preview.canZoomOut
            case .resetZoom: return preview.allowsMagnification && (preview.mode != .fit || preview.pdfPage != 0)
            default: break
            }
        }
        switch command {
        case .back: return !state.workspaceZoom.isInteracting && state.canGoBack
        case .forward: return !state.workspaceZoom.isInteracting && state.canGoForward
        case .zoomIn: return state.route != .settings && state.workspaceZoom.canZoomIn
        case .zoomOut: return state.route != .settings && state.workspaceZoom.canZoomOut
        case .resetZoom: return state.route != .settings && state.workspaceZoom.isWorkspaceZoomEnabled && state.workspaceZoom.factor != 1
        }
    }
    @discardableResult func perform(_ command: WorkspaceCommand, event: NSEvent? = nil,
                                   target: WorkspaceCommandTarget = .automatic) -> Bool {
        if let event, lastCommandEvent == EventIdentity(event) { return true }
        // The embedded manager retains its originating route and may cover an
        // invalid draft. Only Back may dismiss/cancel it through that draft's
        // navigation block; native modal, composition and mouse guards remain.
        if isManagementBack(command) {
            guard !managementBackInputBlocked, let state else { return false }
            if let event { lastCommandEvent = EventIdentity(event) }
            return state.handleProjectManagementBack()
        }
        guard enabled(command, target: target), let state else { return false }
        if let event { lastCommandEvent = EventIdentity(event) }
        switch command {
        case .back: state.back()
        case .forward: state.forward()
        case .zoomIn, .zoomOut, .resetZoom:
            cancel()
            if target == .automatic, let preview = state.activeCapturePreviewZoom {
                switch command {
                case .zoomIn: preview.zoomIn()
                case .zoomOut: preview.zoomOut()
                default: preview.reset()
                }
                return true
            }
            state.workspaceZoom.anchorInWindow = nil
            switch command {
            case .zoomIn: state.workspaceZoom.stepIn()
            case .zoomOut: state.workspaceZoom.stepOut()
            default: state.workspaceZoom.reset()
            }
        }
        return true
    }
    func key(_ event: NSEvent) -> Bool {
        guard !checkingFirstResponder, event.type == .keyDown, window?.isKeyWindow == true,
              event.windowNumber == window?.windowNumber,
              let command = WorkspaceInputPolicy.command(characters: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags) else { return false }
        if lastCommandEvent == EventIdentity(event) { return true }
        if isManagementBack(command) {
            guard !managementBackInputBlocked else { return false }
            guard !event.isARepeat else { return true }
            return perform(command, event: event)
        }
        guard !blocked else { return false }
        // A native text or Quick Look responder can also claim these keys.
        // Fixed-size previews consume zoom shortcuts before that responder.
        if command.isZoom, state?.activeCapturePreviewZoom?.allowsMagnification == false { return true }
        // Child responders get first refusal without recursing back through the
        // hosting view. Document commands keep their native responder chain.
        if let responder = window?.firstResponder as? NSView {
            if isDocument(responder) {
                if command.isZoom, state?.activeCapturePreviewZoom != nil {
                    if state?.workspaceZoom.isZoomEnabled == false, command != .resetZoom { return true }
                    return perform(command, event: event)
                }
                return false
            }
            if responder !== host, responder !== window?.contentView {
                checkingFirstResponder = true
                let handled = responder.performKeyEquivalent(with: event)
                checkingFirstResponder = false
                if handled { lastCommandEvent = EventIdentity(event); return true }
            }
        }
        guard !event.isARepeat else { return true }
        return perform(command, event: event)
    }
    /// A local document monitor runs before NSWindow.sendEvent. Both stages
    /// share this exact-event result so began/end cannot reset or apply twice.
    func handle(_ event: NSEvent) -> Bool {
        guard [.scrollWheel, .magnify, .swipe].contains(event.type) else { return handleUncached(event) }
        if routedGestureEvent === event { return routedGestureConsumed }
        let wasDocument = owner == .child
        let previousPreview = previewGestureView
        let consumed = handleUncached(event)
        routedGestureEvent = event
        routedGestureConsumed = consumed
        routedGestureBelongsToDocument = owner == .child
            || (wasDocument && (event.phase.contains(.ended) || event.phase.contains(.cancelled)))
        routedPreviewGestureView = owner == .child ? previewGestureView
            : routedGestureBelongsToDocument ? previousPreview : nil
        // A wheel/pinch without a phase is one discrete pulse, not an owner
        // that may reserve every future event until a nonexistent end arrives.
        if owner == .child && event.phase.isEmpty && event.momentumPhase.isEmpty { clearOwner() }
        return consumed
    }
    func ownsPreviewGesture(_ event: NSEvent, in view: NSView) -> Bool {
        guard event.window === window, view.window === window else { return false }
        if routedGestureEvent === event {
            return routedGestureBelongsToDocument && routedPreviewGestureView === view
        }
        return owner == .child && previewGestureView === view
    }

    func admitPreviewGesture(_ event: NSEvent, in view: NSView? = nil) -> CapturePreviewGestureAdmission {
        if let view {
            let existing = routedGestureEvent === event ? routedPreviewGestureView : previewGestureView
            // A fresh began can replace an unfinished old gesture. A moved
            // pointer between mayBegin and began still belongs to its original
            // surface, and replaying the same event never resets ownership.
            let beginsReplacement = routedGestureEvent !== event && event.phase.contains(.began) && receivedBegan
            if let existing, existing !== view, !beginsReplacement { return .native }
        }
        let consumed = handle(event)
        if event.modifierFlags.contains(.control) { return .native }
        // Turning off all zoom also covers native document responders. Keep
        // plain wheel scrolling available instead of swallowing it as zoom.
        if state?.workspaceZoom.isZoomEnabled == false {
            if event.type == .magnify { return .consumed }
            if event.type == .scrollWheel,
               !event.modifierFlags.intersection([.command, .option]).isEmpty { return .consumed }
        }
        guard let window, event.window === window, window.isVisible, !blocked,
              window.isKeyWindow || (theme?.workspaceStyle.usesRoundedSurfaces == true) else { return .consumed }
        guard !consumed, routedGestureEvent === event, routedGestureBelongsToDocument else { return .consumed }
        if let view {
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return .native }
            if let existing = routedPreviewGestureView, existing !== view { return .native }
            if routedPreviewGestureView == nil {
                guard view.visibleRect.intersection(view.bounds).contains(view.convert(event.locationInWindow, from: nil)) else {
                    return .native
                }
                routedPreviewGestureView = view
                if owner == .child { previewGestureView = view }
            }
        }
        // The preface reserves ownership but is not a zoom action; cancelled
        // terminal deltas must not alter the last visible preview either.
        if event.phase.contains(.mayBegin) || event.phase.contains(.cancelled) { return .consumed }
        guard admittedPreviewEvent !== event else { return .consumed }
        admittedPreviewEvent = event
        return .preview
    }
    private func handleUncached(_ event: NSEvent) -> Bool {
        guard let window, let state, event.windowNumber == window.windowNumber, window.isVisible else { return false }
        // AppKit can target a visible nonactivating panel under the pointer
        // while the application underneath retains keyboard focus.
        let pointerGesture = event.type == .magnify || event.type == .scrollWheel
        guard window.isKeyWindow || (pointerGesture && (theme?.workspaceStyle.usesRoundedSurfaces == true)) else { return false }
        if (event.type == .otherMouseDown || event.type == .otherMouseUp),
           let command = WorkspaceInputPolicy.auxiliaryButton(event.buttonNumber) {
            if lastCommandEvent == EventIdentity(event) { return true }
            // Act on the press, consuming its release even if navigation opens
            // a blocker. Some drivers deliver only a release, so keep that path.
            if event.type == .otherMouseUp,
               handledAuxiliaryButtons.remove(event.buttonNumber) != nil
                || cancelledAuxiliaryButtons.remove(event.buttonNumber) != nil {
                lastCommandEvent = EventIdentity(event)
                return true
            }
            if event.type == .otherMouseDown,
               handledAuxiliaryButtons.contains(event.buttonNumber) { return true }
            if event.type == .otherMouseDown { cancelledAuxiliaryButtons.remove(event.buttonNumber) }
            let commandBlocked = isManagementBack(command) ? managementBackInputBlocked : blocked
            guard !commandBlocked else { cancel(); return false }
            guard perform(command, event: event) else { return false }
            if event.type == .otherMouseDown { handledAuxiliaryButtons.insert(event.buttonNumber) }
            return true
        }
        if state.showingProjectManagement, event.type == .swipe {
            defer { clearOwner() }
            guard !managementBackInputBlocked, insideWorkspace(event.locationInWindow),
                  state.workspaceZoom.trackpadNavigationEnabled, !event.modifierFlags.contains(.control),
                  !event.phase.contains(.cancelled), event.deltaY == 0, event.deltaX == -1 else { return false }
            return perform(.back, event: event)
        }
        if blocked { cancel(); return false }
        guard [.scrollWheel, .magnify, .swipe].contains(event.type) else { return false }
        if event.modifierFlags.contains(.control) { cancel(); return false }
        // A second recognizer cannot reset ownership before the native fluid
        // swipe completes, or turn one physical gesture into two history steps.
        if owner == .swipe && (event.type == .swipe || event.type == .magnify) { return true }
        if (owner == .zoom || pinchStartFactor != nil) && event.type == .swipe { return true }
        if owner == .child && event.type == .swipe { return false }
        if event.type == .scrollWheel, !event.momentumPhase.isEmpty, consumesZoomMomentum {
            if event.momentumPhase.contains(.ended) { consumesZoomMomentum = false }
            return true
        }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.type == .scrollWheel && event.phase.isEmpty && event.momentumPhase.isEmpty) {
            consumesZoomMomentum = false
        }
        let began = event.phase.contains(.began)
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        // mayBegin chooses the surface once. The later began must not re-hit
        // test under a moved pointer and steal a child's existing gesture.
        if began, receivedBegan { cancel() }
        if began { receivedBegan = true }
        if owner == nil {
            guard (!ended || (event.type == .swipe && !event.phase.contains(.cancelled))),
                  event.momentumPhase.isEmpty else { return false }
            guard insideWorkspace(event.locationInWindow) else { return false }
            beganOverHorizontalScroller = horizontalScrollerOwns(event.locationInWindow)
            owner = documentOwns(event.locationInWindow) ? .child : .undecided
        }
        // Keep the entire detail fixed for a nonmedia preview. The same
        // gesture can start in its padding, outside the native reader.
        let isZoomGesture = event.type == .magnify || (event.type == .scrollWheel &&
            !event.modifierFlags.intersection([.command, .option]).isEmpty)
        if isZoomGesture, state.activeCapturePreviewZoom?.allowsMagnification == false {
            if owner == .zoom { cancel() }
            else if ended || event.phase.isEmpty { clearOwner() }
            return true
        }
        // A horizontal scroller reserves scrolling, not magnification. Keep
        // the initial surface through mayBegin without stealing a later pinch.
        if owner == .undecided, beganOverHorizontalScroller {
            let wheelZoom = WorkspaceInputPolicy.qualifiesForWheelZoom(modifiers: event.modifierFlags, momentum: event.momentumPhase)
            if event.type == .swipe || (event.type == .scrollWheel && !wheelZoom
                && (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 || began)) { owner = .child }
        }
        if owner == .child {
            if ended || event.type == .swipe { clearOwner() }
            return false
        }
        // Capture previews retain their independent zoom owner above. Only
        // workspace magnification is locked; scrolling, history and Control's
        // system accessibility path keep their existing behavior.
        if !state.workspaceZoom.isWorkspaceZoomEnabled,
           event.type == .magnify || (event.type == .scrollWheel && WorkspaceInputPolicy.qualifiesForWheelZoom(
               modifiers: event.modifierFlags, momentum: event.momentumPhase)) {
            if owner == .zoom { cancel() }
            else if owner == .undecided { clearOwner() }
            return true
        }
        if event.type == .magnify {
            guard owner == .undecided || owner == .zoom, state.route != .settings else { return false }
            if event.phase.contains(.mayBegin) { return true }
            if event.phase.contains(.cancelled) {
                let consumed = owner == .zoom || pinchStartFactor != nil
                if owner == .zoom { finish() } else { clearOwner() }
                return consumed
            }
            // A zero began reserves its surface without resizing the window,
            // freezing the grid, or persisting a preference. The first real
            // movement still uses the point where the pinch began.
            if pinchStartFactor == nil {
                guard !ended else { clearOwner(); return false }
                pinchStartFactor = pendingFactor ?? state.workspaceZoom.factor
                pinchStartPoint = event.locationInWindow
            }
            let delta = event.magnification
            if delta.isFinite, delta != 0, let startFactor = pinchStartFactor {
                let current = pendingFactor ?? state.workspaceZoom.factor
                // AppKit supplies incremental gesture deltas. Apply them
                // against one starting scale rather than compounding every
                // event, so reversing the same movement returns to its start.
                // Clamp each visible step; never retain invisible overshoot.
                let proposed = current + startFactor * delta
                let next = proposed.isFinite ? min(WorkspaceZoomSettings.range.upperBound,
                    max(WorkspaceZoomSettings.range.lowerBound, proposed)) : current
                if next != current {
                    if owner == .undecided,
                       !beginZoom(at: pinchStartPoint ?? event.locationInWindow) { cancel(); return false }
                    queueFactor(next)
                }
            }
            if ended || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
                if owner == .zoom { finish() } else { clearOwner() }
            }
            return true
        }
        // A terminal wheel event finishes its existing owner. Its momentum
        // remains consumed without becoming native scrolling.
        if ended && owner != .swipe && event.type != .swipe {
            let consumed = owner == .zoom
            if consumed, event.type == .scrollWheel, !event.phase.contains(.cancelled) {
                scheduleWheelFinish()
            } else if consumed { finish() } else { clearOwner() }
            return consumed
        }
        if event.type == .swipe {
            defer { clearOwner() }
            guard owner == .undecided, state.workspaceZoom.trackpadNavigationEnabled,
                  !event.phase.contains(.cancelled), event.deltaY == 0,
                  abs(event.deltaX) == 1 else { return false }
            // AppKit reports a recognized right swipe as -1 (Back), and a
            // left swipe as +1 (Forward), independently of raw scroll tracking.
            return perform(event.deltaX < 0 ? .back : .forward, event: event)
        }
        if WorkspaceInputPolicy.qualifiesForWheelZoom(modifiers: event.modifierFlags, momentum: event.momentumPhase),
           owner == .undecided || owner == .zoom {
            if owner == .undecided, !beginZoom(at: event.locationInWindow) { cancel(); return false }
            let delta = event.scrollingDeltaY
            if delta.isFinite { queueFactor((pendingFactor ?? state.workspaceZoom.factor) * exp(delta * 0.006)) }
            consumesZoomMomentum = true
            scheduleWheelFinish()
            return true
        }
        if owner == .zoom { if ended { finish() }; return true }
        if owner == .swipe { return true }
        if owner == .scrolling { if ended { owner = nil }; return false }
        guard window.isKeyWindow, event.momentumPhase.isEmpty, event.hasPreciseScrollingDeltas,
              !event.phase.isEmpty, state.workspaceZoom.trackpadNavigationEnabled, swipePreference() else {
            owner = ended || event.phase.isEmpty ? nil : .scrolling
            return false
        }
        let x = abs(event.scrollingDeltaX), y = abs(event.scrollingDeltaY)
        if y > x { owner = ended ? nil : .scrolling; return false }
        guard x > y, x > 0, !ended else { if ended { clearOwner() }; return false }
        guard event.phase.contains(.began) || event.phase.contains(.changed) else { return false }
        guard !state.workspaceZoom.isInteracting, state.canGoBack || state.canGoForward else { clearOwner(); return false }
        owner = .swipe
        let generation = gestureGeneration
        var cancelled = false
        var completed = false
        trackSwipe(event, state.canGoForward ? -1 : 0, state.canGoBack ? 1 : 0) { [weak self] amount, phase, complete, stop in
            guard let self, !completed, generation == self.gestureGeneration else {
                stop.pointee = true
                return
            }
            guard !self.blocked, self.window?.isKeyWindow == true else {
                stop.pointee = true
                // AppKit stops delivering this recognizer after stop becomes
                // true. Release its owner now rather than waiting for an end
                // callback that will never arrive. Stale generations above
                // cannot cancel a newer gesture.
                self.cancel()
                return
            }
            if phase.contains(.cancelled) { cancelled = true }
            guard complete else { return }
            completed = true
            self.clearOwner()
            if let command = WorkspaceInputPolicy.completedSwipe(amount: amount, cancelled: cancelled) {
                _ = self.perform(command)
            }
        }
        return true
    }
    private func scheduleWheelFinish() {
        wheelTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        wheelTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    private func beginZoom(at point: CGPoint) -> Bool {
        guard let state, state.route != .settings else { return false }
        state.workspaceZoom.anchorInWindow = point
        guard state.workspaceZoom.beginInteraction() else { return false }
        owner = .zoom
        return true
    }
    private func queueFactor(_ proposed: CGFloat) {
        guard let next = WorkspaceZoomSettings.validated(proposed) else { return }
        pendingFactor = next
        guard displayTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        displayTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    func flush() {
        displayTimer?.invalidate(); displayTimer = nil
        if let pendingFactor { state?.workspaceZoom.update(to: pendingFactor) }
        pendingFactor = nil
    }
    func finish() {
        flush(); wheelTimer?.invalidate(); wheelTimer = nil
        state?.workspaceZoom.finishInteraction(); clearOwner()
    }
    private func clearOwner() {
        owner = nil; receivedBegan = false; beganOverHorizontalScroller = false
        pinchStartFactor = nil; pinchStartPoint = nil
        previewGestureView = nil
    }
    func cancel() {
        gestureGeneration &+= 1
        routedGestureEvent = nil; routedGestureBelongsToDocument = false
        routedPreviewGestureView = nil
        admittedPreviewEvent = nil
        finish()
    }
    private func isDocument(_ view: NSView) -> Bool {
        var candidate: NSView? = view
        while let value = candidate {
            if value is DaBinDocumentGestureOwner { return true }; candidate = value.superview
        }
        return false
    }
    private func matchingSurface(in view: NSView, at point: CGPoint, matches: (NSView) -> Bool) -> Bool {
        let localPoint = view.convert(point, from: nil)
        guard !view.isHiddenOrHasHiddenAncestor, view.visibleRect.contains(localPoint) else { return false }
        // A non-clipping NSView can report a visibleRect larger than its own
        // bounds. Bound the matching surface, while still visiting genuinely
        // visible children that extend beyond a non-clipping ancestor.
        if matches(view), view.visibleRect.intersection(view.bounds).contains(localPoint) { return true }
        return view.subviews.contains { matchingSurface(in: $0, at: point, matches: matches) }
    }
    private func insideWorkspace(_ point: CGPoint) -> Bool {
        guard let host else { return false }
        return matchingSurface(in: host, at: point) { $0 is WorkspaceInputRegionView }
    }
    private func documentOwns(_ point: CGPoint) -> Bool {
        guard let host else { return true }
        return matchingSurface(in: host, at: point) { $0 is DaBinDocumentGestureOwner }
    }
    private func horizontalScrollerOwns(_ point: CGPoint) -> Bool {
        guard let host else { return false }
        var view = host.hitTest(host.convert(point, from: nil))
        while let current = view {
            if let scroll = current as? NSScrollView,
               scroll.hasHorizontalScroller || (scroll.documentView?.frame.width ?? 0) > scroll.contentSize.width + 2 { return true }
            view = current.superview
        }
        return false
    }
}
