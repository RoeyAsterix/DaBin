import AppKit
import Combine
import SwiftUI
import os

/// One immutable snapshot is both the task identity and its payload. Binding
/// reads inside a delayed ScrollViewReader task can belong to an older render.
private struct WorkspaceLazyColumnRequest: Equatable {
    let context: String
    let position: String?
    let history: NavigationViewportAnchor?
    let layoutRevision: UInt64
    let revealID: String?
}

/// A deep lazy stack may ask for the size of many unplaced groups while a
/// window is resized. Only the live zoom estimate is approximate. The actual
/// group and every keyboard, drag and accessibility target stay mounted.
private struct WorkspaceZoomGroupLayout: Layout {
    let estimating: Bool
    let count: Int
    // SwiftUI can measure a layout off the main actor. Copies of the allocated
    // lock retain the same per-group height hint until SwiftUI retires the group.
    let measuredHeight: OSAllocatedUnfairLock<CGFloat?>

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if estimating, let width = proposal.width, width.isFinite {
            let height = measuredHeight.withLock { $0 } ?? CGFloat(count) * 144
            return CGSize(width: width, height: height)
        }
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if !estimating, bounds.height.isFinite, bounds.height > 0 {
            measuredHeight.withLock { $0 = bounds.height }
        }
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct WorkspaceZoomGroup<Content: View>: View {
    let rowCount: Int
    @ViewBuilder let content: () -> Content
    @Environment(\.workspaceGestureActive) private var zooming
    @State private var appeared = false
    @State private var measuredHeight = OSAllocatedUnfairLock(initialState: CGFloat?.none)

    var body: some View {
        WorkspaceZoomGroupLayout(estimating: zooming && !appeared, count: rowCount, measuredHeight: measuredHeight) {
            content()
        }
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
    }
}

/// A rich-card column has a bounded number of lazy *groups*, rather than a
/// height estimate for every item in the archive. Stable small groups keep
/// SwiftUI's layout metadata bounded during deep navigation, while the rows
/// retain their own identity, focus, menus, and native drag surfaces.
@MainActor struct BoundedLazyColumn<RowContent: View>: View {
    let rowIDs: [String]
    @Binding var position: String?
    let contextID: String
    let historyAnchor: NavigationViewportAnchor?
    let store: CaptureStore
    let onAnchor: (NavigationViewportAnchor) -> Void
    var marksRows = true
    var rowIDForAnchor: (String) -> String? = { $0 }
    var revealID: String? = nil
    var reservesLegacyScroller = false
    var estimatesUnplacedGroupsDuringZoom = false
    @ViewBuilder let row: (String) -> RowContent

    @State private var grouping: WorkspaceLazyRowGroups
    @State private var movement = WorkspaceLazyColumnMovement()

    /// The grouping configuration belongs to this column's SwiftUI identity.
    /// Existing callers retain the standard 16/32 policy and stable parents.
    init(rowIDs: [String], position: Binding<String?>, contextID: String,
         historyAnchor: NavigationViewportAnchor?, store: CaptureStore,
         onAnchor: @escaping (NavigationViewportAnchor) -> Void,
         marksRows: Bool = true, rowIDForAnchor: @escaping (String) -> String? = { $0 },
         revealID: String? = nil, reservesLegacyScroller: Bool = false,
         estimatesUnplacedGroupsDuringZoom: Bool = false,
         batchConfiguration: WorkspaceLazyRowGroups.Configuration = .standard,
         @ViewBuilder row: @escaping (String) -> RowContent) {
        self.rowIDs = rowIDs
        _position = position
        self.contextID = contextID
        self.historyAnchor = historyAnchor
        self.store = store
        self.onAnchor = onAnchor
        self.marksRows = marksRows
        self.rowIDForAnchor = rowIDForAnchor
        self.revealID = revealID
        self.reservesLegacyScroller = reservesLegacyScroller
        self.estimatesUnplacedGroupsDuringZoom = estimatesUnplacedGroupsDuringZoom
        self.row = row
        _grouping = State(initialValue: WorkspaceLazyRowGroups(configuration: batchConfiguration))
    }

    private func groupRows(_ batch: WorkspaceLazyRowGroups.Batch) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(batch.rowIDs, id: \.self) { id in
                row(id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(id)
                    .modifier(WorkspaceLazyRowAnchor(id: id, enabled: marksRows))
            }
        }
    }

    var body: some View {
        let batches = grouping.update(rowIDs)
        let request = WorkspaceLazyColumnRequest(context: contextID, position: position,
            history: historyAnchor, layoutRevision: grouping.revision, revealID: revealID)
        let interactionRevision = movement.capture(request)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(batches) { batch in
                        Group {
                            if estimatesUnplacedGroupsDuringZoom {
                                WorkspaceZoomGroup(rowCount: batch.rowIDs.count) { groupRows(batch) }
                            } else {
                                groupRows(batch)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(batch.id)
                    }
                }
                .scrollTargetLayout()
            }
            .background {
                WorkspaceLazyViewport(store: store, movement: movement, contextID: contextID, rowIDs: rowIDs,
                    reservesLegacyScroller: reservesLegacyScroller,
                    onPosition: { id in position = id })
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .background {
                // Register navigation-history recording only. This column owns
                // materialization and exact restoration, so a second history
                // restorer must not race the current keyboard or Back request.
                WorkspaceScrollHistory(anchor: nil, contextID: contextID, onAnchor: onAnchor)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .task(id: request) {
                // A SwiftUI task may start after the native gesture that
                // superseded the body/Binding transaction which created it.
                guard !Task.isCancelled, movement.owns(request, interactionRevision: interactionRevision) else { return }
                let contextID = request.context
                let position = request.position
                let historyAnchor = request.history
                let revealID = request.revealID
                let contextChanged = movement.contextID != contextID
                let historyChanged = movement.historyAnchor != historyAnchor
                let explicitReveal = !contextChanged && revealID != nil && movement.revealID != revealID
                movement.revealID = revealID
                movement.contextID = contextID
                movement.historyAnchor = historyAnchor
                // An intake snapshot owns the exact reading offset. A passive
                // layout/history echo must not cancel that owner or become a
                // fresh offset-zero reveal. Explicit navigation still wins.
                if !contextChanged, !explicitReveal, movement.insertionOwner != nil,
                   position == movement.visibleItemID {
                    return
                }
                // Updates from the native clip observer report user movement. They
                // must never turn into a programmatic scroll back to a row's top.
                if !contextChanged, !historyChanged, !explicitReveal, position == movement.visibleItemID,
                   let position, let marker = movement.marker, let frame = marker.materializedRows[position],
                   frame.width > 1, frame.height > 1,
                   WorkspaceZoomScrollAnchors.remember(near: marker)?.itemID == position {
                    // A native observation remains an observation while an
                    // older asynchronous reveal is being retired.
                    movement.cancelTarget()
                    return
                }
                let requested = contextChanged ? historyAnchor?.itemID ?? position ?? revealID
                    : explicitReveal ? revealID : position ?? historyAnchor?.itemID
                guard let requested else { movement.cancelTarget(); return }
                let candidates = [requested] + (historyAnchor?.neighbors ?? [])
                guard let target = candidates.first(where: { id in
                    rowIDForAnchor(id).flatMap { grouping.batchID(for: $0) } != nil
                }), let rowID = rowIDForAnchor(target), let batch = grouping.batchID(for: rowID) else {
                    movement.cancelTarget(); return
                }
                if !contextChanged, !historyChanged, let marker = movement.marker,
                   let frame = marker.materializedRows[target], let scroll = marker.scrollView,
                   frame.minY >= scroll.contentView.bounds.minY - 0.5,
                   frame.minY + min(frame.height, scroll.contentView.bounds.height) <= scroll.contentView.bounds.maxY + 0.5 {
                    movement.visibleItemID = target
                    movement.cancelTarget()
                    return
                }
                let anchor = !explicitReveal && historyAnchor?.itemID == target ? historyAnchor!
                    : NavigationViewportAnchor(itemID: target, offset: 0, neighbors: [])
                let generation = movement.beginTarget()
                // First materialize just the target's bounded group. Then use its
                // actual native frame to restore the within-card offset. A proxy's
                // estimated position alone is insufficient for variable-height PDFs.
                var positionedTarget = false
                var lastFrame: NSRect?
                var lastDocumentSize: NSSize?
                var lastClipSize: NSSize?
                var stableSamples = 0
                for _ in 0..<30 {
                    do { try await Task.sleep(for: .milliseconds(20)) }
                    catch {
                        if generation == movement.generation { movement.cancelTarget() }
                        return
                    }
                    guard generation == movement.generation, !Task.isCancelled,
                          movement.owns(request, interactionRevision: interactionRevision) else {
                        if generation == movement.generation { movement.cancelTarget() }
                        return
                    }
                    guard let marker = movement.marker else { continue }
                    if WorkspaceZoomViewport.isZooming(in: marker.window) {
                        // A live focal gesture takes ownership ahead of an
                        // unfinished navigation/history restoration.
                        movement.cancelTarget()
                        return
                    }
                    guard let frame = marker.materializedRows[target], frame.width > 1, frame.height > 1,
                          let scroll = marker.scrollView, let document = scroll.documentView else {
                        proxy.scrollTo(batch, anchor: .top)
                        positionedTarget = false
                        stableSamples = 0
                        continue
                    }
                    if !positionedTarget {
                        guard WorkspaceZoomScrollAnchors.restore(anchor, near: marker) else { continue }
                        // The first exact native placement may change lazy
                        // estimates. Sample its actual settled geometry next.
                        positionedTarget = true
                        continue
                    }
                    guard WorkspaceZoomScrollAnchors.restore(anchor, near: marker) else { continue }
                    let documentSize = document.bounds.size
                    let clipSize = scroll.contentView.bounds.size
                    if frame == lastFrame && documentSize == lastDocumentSize && clipSize == lastClipSize {
                        stableSamples += 1
                    } else { stableSamples = 0 }
                    lastFrame = frame
                    lastDocumentSize = documentSize
                    lastClipSize = clipSize
                    if stableSamples >= 3 {
                        movement.visibleItemID = target
                        movement.ready = true
                        movement.targeting = false
                        return
                    }
                }
                guard generation == movement.generation else { return }
                movement.ready = true
                movement.targeting = false
            }
        }
    }
}

private struct WorkspaceLazyRowAnchor: ViewModifier {
    let id: String
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.workspaceZoomItem(id) }
        else { content }
    }
}

@MainActor private final class WorkspaceLazyColumnMovement {
    weak var marker: WorkspaceLazyViewportView?
    var contextID: String?
    var visibleItemID: String?
    var historyAnchor: NavigationViewportAnchor?
    var revealID: String?
    var ready = false
    var targeting = false
    var insertionOwner: ObjectIdentifier?
    var generation: UInt64 = 0
    var userInteractionRevision: UInt64 = 0
    private var latestRequest: WorkspaceLazyColumnRequest?
    private var requestInteractionRevision: UInt64 = 0
    func capture(_ request: WorkspaceLazyColumnRequest) -> UInt64 {
        if latestRequest != request {
            latestRequest = request
            requestInteractionRevision = userInteractionRevision
        }
        return requestInteractionRevision
    }
    func owns(_ request: WorkspaceLazyColumnRequest, interactionRevision: UInt64) -> Bool {
        latestRequest == request && requestInteractionRevision == interactionRevision
            && userInteractionRevision == interactionRevision
    }
    func beginTarget() -> UInt64 {
        generation &+= 1
        ready = false
        targeting = true
        return generation
    }
    func cancelTarget() {
        generation &+= 1
        targeting = false
        ready = true
    }
}

/// One native bridge per column. Its materializedRows are also useful when
/// diagnosing real viewport bounds; inspecting them never loads hidden files.
@MainActor final class WorkspaceLazyViewportView: NSView {
    var connect: (() -> Void)?
    private(set) var logicalRowIDs: [String] = []
    fileprivate var onPosition: ((String) -> Void)?
    /// Use the same semantic-position binding as keyboard navigation. The row
    /// remains lazy until its bounded group is requested by this column.
    func reveal(rowID: String) {
        guard logicalRowIDs.contains(rowID) else { return }
        onPosition?(rowID)
    }
    fileprivate func update(rowIDs: [String], onPosition: @escaping (String) -> Void) {
        logicalRowIDs = rowIDs
        self.onPosition = onPosition
    }
    var materializedRows: [String: NSRect] { WorkspaceZoomScrollAnchors.materializedFrames(near: self) }
    var scrollView: NSScrollView? {
        var ancestor = superview
        let frame = convert(bounds, to: nil)
        while let view = ancestor {
            let candidates = Self.scrolls(in: view).filter {
                guard $0.window === window, !$0.isHiddenOrHasHiddenAncestor else { return false }
                return $0.convert($0.bounds, to: nil).intersects(frame)
            }
            if let closest = candidates.min(by: {
                let lhs = $0.convert($0.bounds, to: nil), rhs = $1.convert($1.bounds, to: nil)
                return abs(lhs.midX - frame.midX) + abs(lhs.midY - frame.midY)
                    < abs(rhs.midX - frame.midX) + abs(rhs.midY - frame.midY)
            }) { return closest }
            ancestor = view.superview
        }
        return nil
    }
    private static func scrolls(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap(scrolls)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); connect?() }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); connect?() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); connect?() }
}

@MainActor private struct WorkspaceLazyViewport: NSViewRepresentable {
    let store: CaptureStore
    let movement: WorkspaceLazyColumnMovement
    let contextID: String
    let rowIDs: [String]
    let reservesLegacyScroller: Bool
    let onPosition: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(store: store, movement: movement) }
    func makeNSView(context: Context) -> WorkspaceLazyViewportView {
        let view = WorkspaceLazyViewportView()
        // A replacement native viewport retires the old intake owner before
        // its coordinator's possibly later dismantle callback.
        movement.insertionOwner = nil
        movement.marker = view
        view.connect = { [weak coordinator = context.coordinator, weak view] in
            if let view { coordinator?.connect(view) }
        }
        return view
    }
    func updateNSView(_ view: WorkspaceLazyViewportView, context: Context) {
        view.update(rowIDs: rowIDs, onPosition: onPosition)
        context.coordinator.update(contextID: contextID, reservesLegacyScroller: reservesLegacyScroller)
        context.coordinator.connect(view)
    }
    static func dismantleNSView(_ view: WorkspaceLazyViewportView, coordinator: Coordinator) {
        view.connect = nil
        view.onPosition = nil
        coordinator.stop()
    }

    @MainActor final class Coordinator {
        private let movement: WorkspaceLazyColumnMovement
        private let scrollerReservation = WorkspaceScrollerReservation()
        private var reservesLegacyScroller = false
        private var storeChanges: AnyCancellable?
        private var observers: [NSObjectProtocol] = []
        private weak var marker: WorkspaceLazyViewportView?
        private weak var scroll: NSScrollView?
        private var contextID: String?
        private var lastReportedPosition: String?
        private struct InsertionViewport: Equatable {
            let scrollID: ObjectIdentifier
            let windowID: ObjectIdentifier
            let scrollSize: NSSize
            let windowSize: NSSize
            let clipHeight: CGFloat

            @MainActor
            init?(scroll: NSScrollView?, window: NSWindow?) {
                guard let scroll, let window else { return nil }
                scrollID = ObjectIdentifier(scroll)
                windowID = ObjectIdentifier(window)
                scrollSize = scroll.bounds.size
                windowSize = window.frame.size
                clipHeight = scroll.contentView.bounds.height
            }
        }
        private var insertionViewport: InsertionViewport?
        private var insertionAnchor: NavigationViewportAnchor? {
            didSet {
                let owner = ObjectIdentifier(self)
                if insertionAnchor != nil { movement.insertionOwner = owner }
                else {
                    insertionViewport = nil
                    if movement.insertionOwner == owner { movement.insertionOwner = nil }
                }
            }
        }
        private var restoreGeneration: UInt64 = 0
        private var queued = false
        private var forcePositionReport = false
        private var restoring = false
        private var stopped = false

        init(store: CaptureStore, movement: WorkspaceLazyColumnMovement) {
            self.movement = movement
            storeChanges = store.objectWillChange.sink { [weak self] _ in self?.willChange() }
        }
        func update(contextID: String, reservesLegacyScroller: Bool) {
            self.reservesLegacyScroller = reservesLegacyScroller
            scrollerReservation.update(scrollView: scroll, reservesLegacyScroller: reservesLegacyScroller)
            if self.contextID != contextID {
                self.contextID = contextID
                insertionAnchor = nil
                restoreGeneration &+= 1
            }
            if insertionAnchor != nil { restoreInsertion() }
        }
        func connect(_ marker: WorkspaceLazyViewportView) {
            guard !stopped, movement.marker === marker else { return }
            self.marker = marker
            guard marker.window != nil, let scroll = marker.scrollView else { return }
            scrollerReservation.update(scrollView: scroll, reservesLegacyScroller: reservesLegacyScroller)
            if self.scroll === scroll {
                cancelInsertionForChangedViewport()
                return
            }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            self.scroll = scroll
            cancelInsertionForChangedViewport()
            scroll.contentView.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated {
                self?.cancelInsertionForChangedViewport()
                self?.reportPosition()
            } })
            for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: scroll, queue: .main) {
                    [weak self] _ in MainActor.assumeIsolated { self?.userDidScroll() }
                })
            }
        }
        private func userDidScroll() {
            guard !stopped, let marker, movement.marker === marker else { return }
            movement.userInteractionRevision &+= 1
            insertionAnchor = nil
            restoreGeneration &+= 1
            // didLiveScroll also covers legacy mouse wheels, whose user scrolls
            // need not be bracketed by willStart/didEnd notifications.
            movement.cancelTarget()
            if let anchor = WorkspaceZoomScrollAnchors.remember(near: marker) {
                // User observation supersedes even a queued semantic target
                // which has not started its asynchronous task yet.
                movement.visibleItemID = anchor.itemID
            }
            // Publish one final native observation after this event/layout turn.
            // The synchronous generation change already cancels the old target.
            reportPosition(force: true)
        }
        private func reportPosition(force: Bool = false) {
            if force { forcePositionReport = true }
            guard !stopped, !queued, !restoring, insertionAnchor == nil,
                  movement.ready, !movement.targeting,
                  !WorkspaceZoomViewport.isZooming(in: marker?.window) else { return }
            queued = true
            let context = contextID
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; self.queued = false
                guard !self.stopped, self.contextID == context, self.movement.ready, !self.movement.targeting,
                      self.insertionAnchor == nil, let marker = self.marker, self.movement.marker === marker,
                      let anchor = WorkspaceZoomScrollAnchors.remember(near: marker) else { return }
                self.movement.visibleItemID = anchor.itemID
                let force = self.forcePositionReport
                self.forcePositionReport = false
                if force || self.lastReportedPosition != anchor.itemID {
                    self.lastReportedPosition = anchor.itemID
                    marker.onPosition?(anchor.itemID)
                }
            }
        }
        private func willChange() {
            guard !stopped, insertionAnchor == nil, movement.ready, !movement.targeting,
                  let marker, movement.marker === marker, let scroll, scroll.contentView.bounds.minY > 1,
                  !WorkspaceZoomViewport.isZooming(in: marker.window) else { return }
            guard let viewport = InsertionViewport(scroll: scroll, window: marker.window),
                  let anchor = WorkspaceZoomScrollAnchors.remember(near: marker) else { return }
            insertionViewport = viewport
            insertionAnchor = anchor
            // Some store notifications affect status rather than row membership;
            // never depend on a later SwiftUI update to release this protection.
            restoreInsertion()
        }
        private func cancelInsertionForChangedViewport() {
            guard insertionAnchor != nil,
                  insertionViewport != InsertionViewport(scroll: scroll, window: marker?.window) else { return }
            // A gutter-only width change leaves scroll bounds/window/clip height
            // unchanged. An actual resize or viewport replacement gives up this
            // intake anchor, including its already-queued restore callbacks.
            insertionAnchor = nil
            restoreGeneration &+= 1
        }
        private func restoreInsertion() {
            restoreGeneration &+= 1
            let generation = restoreGeneration
            restoreInsertion(generation: generation, movementGeneration: movement.generation, remaining: 8)
        }
        private func restoreInsertion(generation: UInt64, movementGeneration: UInt64, remaining: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
                guard let self, !self.stopped, self.restoreGeneration == generation,
                      self.movement.insertionOwner == ObjectIdentifier(self),
                      let marker = self.marker, self.movement.marker === marker else { return }
                self.cancelInsertionForChangedViewport()
                guard let anchor = self.insertionAnchor else { return }
                if self.movement.generation != movementGeneration || WorkspaceZoomViewport.isZooming(in: marker.window) {
                    // Deliberate keyboard/navigation movement or a gesture's
                    // focal anchor now owns the viewport, ahead of arrivals.
                    self.insertionAnchor = nil
                    return
                }
                self.restoring = true
                _ = WorkspaceZoomScrollAnchors.restore(anchor, near: marker)
                self.restoring = false
                if remaining > 1 { self.restoreInsertion(generation: generation, movementGeneration: movementGeneration, remaining: remaining - 1) }
                else { self.insertionAnchor = nil }
            }
        }
        func stop() {
            stopped = true
            scrollerReservation.restore()
            restoreGeneration &+= 1
            storeChanges = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            insertionAnchor = nil
            if movement.marker === marker { movement.marker = nil }
            marker = nil
            scroll = nil
        }
    }
}
