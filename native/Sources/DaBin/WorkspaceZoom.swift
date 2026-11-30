import AppKit
import Combine

/// Keep a burst of magnification events to one window resize on the next main
/// turn. Content metrics can settle before AppKit traverses the resized view
/// tree, and the final frame is flushed before a gesture relinquishes ownership.
@MainActor enum WorkspaceZoomWindowRendering {
    private final class WeakLayoutView {
        weak var value: NSView?
        init(_ value: NSView) { self.value = value }
    }
    @MainActor private final class PendingFrame {
        weak var window: NSWindow?
        var frame: NSRect
        var willApply: () -> Void
        var didApply: () -> Void
        var previewIsCurrent: (() -> Bool)?
        var deferredLayouts: [ObjectIdentifier: WeakLayoutView] = [:]
        func invalidateDeferredLayouts() {
            for view in deferredLayouts.values { view.value?.needsLayout = true }
            deferredLayouts.removeAll()
        }
        init(window: NSWindow, frame: NSRect, willApply: @escaping () -> Void, didApply: @escaping () -> Void,
             previewIsCurrent: (() -> Bool)?) {
            self.window = window; self.frame = frame
            self.willApply = willApply; self.didApply = didApply
            self.previewIsCurrent = previewIsCurrent
        }
    }
    private static var pending: [ObjectIdentifier: PendingFrame] = [:]
    private static var applying: [ObjectIdentifier: PendingFrame] = [:]

    static func apply(frame: NSRect, to window: NSWindow, coalescing: Bool = false,
                      willApply: @escaping () -> Void = {}, didApply: @escaping () -> Void = {}) {
        guard coalescing || WorkspaceZoomViewport.isZooming(in: window) else {
            cancel(for: window)
            guard window.frame != frame else { return }
            willApply(); window.setFrame(frame, display: false); didApply()
            return
        }
        enqueue(frame: frame, to: window, willApply: willApply, didApply: didApply, previewIsCurrent: nil)
    }

    /// A document gesture owns its own scale, independently of workspace zoom.
    /// Its controller must still own the same preview when this frame commits.
    static func applyPreview(frame: NSRect, to window: NSWindow, isCurrent: @escaping () -> Bool,
                             willApply: @escaping () -> Void, didApply: @escaping () -> Void) {
        enqueue(frame: frame, to: window, willApply: willApply, didApply: didApply, previewIsCurrent: isCurrent)
    }

    static func cancelPreview(for window: NSWindow) {
        guard pending[ObjectIdentifier(window)]?.previewIsCurrent != nil else { return }
        cancel(for: window)
    }

    static func flushPreview(for window: NSWindow) {
        guard pending[ObjectIdentifier(window)]?.previewIsCurrent != nil else { return }
        flush(for: window)
    }

    private static func enqueue(frame: NSRect, to window: NSWindow,
                                willApply: @escaping () -> Void, didApply: @escaping () -> Void,
                                previewIsCurrent: (() -> Bool)?) {
        let id = ObjectIdentifier(window)
        guard frame != window.frame else { cancel(for: window); return }
        if let request = pending[id], request.window === window {
            request.frame = frame; request.willApply = willApply; request.didApply = didApply
            request.previewIsCurrent = previewIsCurrent
            return
        }
        pending[id]?.invalidateDeferredLayouts()
        let request = PendingFrame(window: window, frame: frame, willApply: willApply, didApply: didApply,
                                   previewIsCurrent: previewIsCurrent)
        pending[id] = request
        DispatchQueue.main.async { [weak request] in
            guard let request, pending[id] === request else { return }
            pending[id] = nil
            commit(request)
        }
    }

    static func flush(for window: NSWindow) {
        guard let request = pending.removeValue(forKey: ObjectIdentifier(window)) else { return }
        commit(request)
    }

    static func cancel(for window: NSWindow) {
        pending.removeValue(forKey: ObjectIdentifier(window))?.invalidateDeferredLayouts()
    }

    /// A queued resize will lay out the hosting view at its final size on the
    /// next main turn. Avoid rendering an intermediate old-size tree first.
    /// Every commit or cancellation invalidates that view again, so no pending
    /// content update can be lost when a gesture ends or its frame is replaced.
    static func deferLayoutIfResizing(_ view: NSView) -> Bool {
        guard let window = view.window,
              let request = pending[ObjectIdentifier(window)] ?? applying[ObjectIdentifier(window)],
              request.window === window else { return false }
        request.deferredLayouts[ObjectIdentifier(view)] = WeakLayoutView(view)
        return true
    }
    static func hasPendingFrame(for window: NSWindow) -> Bool { pending[ObjectIdentifier(window)] != nil }

    private static func commit(_ request: PendingFrame) {
        guard let window = request.window, window.frame != request.frame,
              request.previewIsCurrent?() != false else {
            request.invalidateDeferredLayouts()
            return
        }
        let id = ObjectIdentifier(window)
        let previous = applying[id]
        applying[id] = request
        defer {
            applying[id] = previous
            request.invalidateDeferredLayouts()
        }
        // NSWindow can synchronously lay out its content while changing frame.
        // Keep the same ownership through that traversal, then invalidate the
        // host once at its final size. A newly queued resize keeps its own entry.
        request.willApply()
        window.setFrame(request.frame, display: false)
        request.didApply()
    }
}

/// Local zoom preferences. The master switch covers workspace and preview
/// input; their scales stay independent. The workspace-only choice is retained
/// when the master switch is turned off and on.
@MainActor final class WorkspaceZoomSettings: ObservableObject {
    static let zoomEnabledKey = "DaBin.zoom.enabled.v1"
    static let factorKey = "DaBin.workspaceZoom.factor.v1"
    static let enabledKey = "DaBin.workspaceZoom.enabled.v1"
    static let trackpadKey = "DaBin.workspaceZoom.trackpadNavigation.v1"
    static let couplingKey = "DaBin.workspaceZoom.resizeWindow.v1"
    static let range: ClosedRange<CGFloat> = 0.75...2
    static let steps: [CGFloat] = [0.75, 0.90, 1, 1.10, 1.25, 1.50, 1.75, 2]

    @Published private(set) var factor: CGFloat
    @Published private(set) var isInteracting = false
    @Published var isZoomEnabled: Bool {
        didSet {
            guard oldValue != isZoomEnabled else { return }
            if !isZoomEnabled { finishInteraction() }
            defaults?.set(isZoomEnabled, forKey: Self.zoomEnabledKey)
        }
    }
    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            if !isEnabled { finishInteraction() }
            defaults?.set(isEnabled, forKey: Self.enabledKey)
        }
    }
    @Published var trackpadNavigationEnabled: Bool {
        didSet {
            guard oldValue != trackpadNavigationEnabled else { return }
            defaults?.set(trackpadNavigationEnabled, forKey: Self.trackpadKey)
        }
    }
    @Published var resizeWindowWithZoom: Bool {
        didSet {
            guard oldValue != resizeWindowWithZoom else { return }
            finishInteraction()
            defaults?.set(resizeWindowWithZoom, forKey: Self.couplingKey)
            onCouplingChanged?()
        }
    }

    // The content host owns anchoring; the native window controller owns
    // geometry. Keeping distinct hooks guarantees their ordering.
    var onInteractionBegan: (() -> Bool)?
    var onWillChangeFactor: ((CGFloat) -> Void)?
    var onFactorChanged: ((CGFloat) -> Void)?
    var onFactorApplied: ((CGFloat) -> Void)?
    var onInteractionEnded: (() -> Void)?
    var onCouplingChanged: (() -> Void)?
    /// Native input sets this at gesture start; keyboard/menu commands use nil.
    var anchorInWindow: CGPoint?
    private let defaults: UserDefaults?
    private var changedDuringInteraction = false
    private(set) var persistenceCount = 0

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        let saved = defaults?.object(forKey: Self.factorKey) as? NSNumber
        factor = saved.map { CGFloat($0.doubleValue) }.flatMap(Self.validated) ?? 1
        isZoomEnabled = (defaults?.object(forKey: Self.zoomEnabledKey) as? Bool) ?? true
        isEnabled = (defaults?.object(forKey: Self.enabledKey) as? Bool) ?? true
        trackpadNavigationEnabled = (defaults?.object(forKey: Self.trackpadKey) as? Bool) ?? true
        resizeWindowWithZoom = (defaults?.object(forKey: Self.couplingKey) as? Bool) ?? true
    }

    var percentage: Int { Int((factor * 100).rounded()) }
    var isWorkspaceZoomEnabled: Bool { isZoomEnabled && isEnabled }
    var canZoomIn: Bool { isWorkspaceZoomEnabled && factor < Self.range.upperBound }
    var canZoomOut: Bool { isWorkspaceZoomEnabled && factor > Self.range.lowerBound }

    static func validated(_ value: CGFloat) -> CGFloat? {
        guard value.isFinite, value > 0 else { return nil }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    @discardableResult func beginInteraction() -> Bool {
        guard isWorkspaceZoomEnabled else { return false }
        if isInteracting { return true }
        guard onInteractionBegan?() != false else { return false }
        changedDuringInteraction = false
        isInteracting = true
        return true
    }

    /// Ignore nonfinite input rather than allowing a malformed event to reset
    /// the user's scale. Preferences are written only once on completion.
    func update(to proposed: CGFloat) {
        guard isWorkspaceZoomEnabled, isInteracting, let next = Self.validated(proposed), next != factor else { return }
        onWillChangeFactor?(next)
        factor = next
        changedDuringInteraction = true
        onFactorChanged?(next)
        onFactorApplied?(next)
    }

    func finishInteraction() {
        guard isInteracting else { return }
        isInteracting = false
        if changedDuringInteraction {
            defaults?.set(Double(factor), forKey: Self.factorKey)
            persistenceCount += 1
        }
        changedDuringInteraction = false
        onInteractionEnded?()
    }

    func stepIn() { setFactor(Self.steps.first { $0 > factor + 0.000_001 } ?? Self.range.upperBound) }
    func stepOut() { setFactor(Self.steps.last { $0 < factor - 0.000_001 } ?? Self.range.lowerBound) }
    func reset() { setFactor(1) }

    func setFactor(_ proposed: CGFloat) {
        guard isWorkspaceZoomEnabled, let next = Self.validated(proposed), next != factor else { return }
        finishInteraction()
        anchorInWindow = nil
        guard beginInteraction() else { return }
        update(to: next)
        finishInteraction()
    }
}

/// A stable content-size reference prevents cumulative drift when either end
/// of a zoom encounters a display edge or minimum size. Robot chrome is added
/// after scaling, so its controls and artwork never magnify with the content.
@MainActor struct WorkspaceZoomGeometry {
    private(set) var referenceContentSize: CGSize
    private(set) var referenceFactor: CGFloat
    private(set) var referenceTopLeft: CGPoint
    private let minimumSize: CGSize

    init?(frame: CGRect, factor: CGFloat) {
        guard Self.valid(frame), let factor = WorkspaceZoomSettings.validated(factor) else { return nil }
        referenceContentSize = RobotAppFrameView.contentRect(in: frame).size
        referenceFactor = factor
        referenceTopLeft = CGPoint(x: frame.minX, y: frame.maxY)
        // Automatically fitted boards may be smaller than a manually resized
        // board. A tiny pinch must grow from that valid starting size, without
        // snapping immediately to the manual resize minimum.
        minimumSize = CGSize(width: min(frame.width, BoardResizeGeometry.minimumSize.width),
                             height: min(frame.height, BoardResizeGeometry.minimumSize.height))
    }

    mutating func rebase(frame: CGRect, factor: CGFloat) {
        if let replacement = Self(frame: frame, factor: factor) { self = replacement }
    }

    mutating func move(to topLeft: CGPoint) {
        guard topLeft.x.isFinite, topLeft.y.isFinite else { return }
        referenceTopLeft = topLeft
    }

    func frame(at factor: CGFloat, visible: CGRect) -> CGRect? {
        guard let factor = WorkspaceZoomSettings.validated(factor) else { return nil }
        return frame(relativeScale: factor / referenceFactor, visible: visible)
    }

    /// Preview owners reuse the same chrome, screen and minimum-size fitting
    /// without changing or clamping the independent workspace preference.
    func frame(relativeScale ratio: CGFloat, visible: CGRect) -> CGRect? {
        guard ratio.isFinite, ratio > 0, Self.valid(visible) else { return nil }
        let size = RobotAppFrameView.outerSize(forContentSize: CGSize(
            width: referenceContentSize.width * ratio, height: referenceContentSize.height * ratio))
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let desired = CGRect(x: referenceTopLeft.x, y: referenceTopLeft.y - size.height,
                             width: size.width, height: size.height)
        guard Self.valid(desired) else { return nil }
        return BoardResizeGeometry.fitted(desired, visible: visible, minimum: minimumSize)
    }

    static func valid(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.width.isFinite && frame.height.isFinite && frame.width > 0 && frame.height > 0
            && frame.maxX.isFinite && frame.maxY.isFinite
    }
}
