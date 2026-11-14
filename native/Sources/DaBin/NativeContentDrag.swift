import AppKit
import SwiftUI

extension View {
    /// Attach to a preview, title, or another content surface. Keep independent
    /// controls (selection, completion, menus and text editors) outside it, or
    /// reserve their rectangles using SwiftUI's top-left coordinate space.
    @MainActor
    func nativeContentDrag(identity: AnyHashable,
                           label: String,
                           excluding: [CGRect] = [],
                           items: @escaping @MainActor () throws -> [NSPasteboardWriting],
                           onError: @escaping @MainActor (Error) -> Void,
                           onEnd: @escaping @MainActor () -> Void = {}) -> some View {
        background(NativeContentDragSurface(identity: identity, label: label, excluding: excluding, items: items, onError: onError, onEnd: onEnd))
    }
}

@MainActor
private struct NativeContentDragSurface: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let identity: AnyHashable
    let label: String
    let excluding: [CGRect]
    let items: () throws -> [NSPasteboardWriting]
    let onError: (Error) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> NativeContentDragView {
        let view = NativeContentDragView()
        view.setAccessibilityElement(false)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NativeContentDragView, context: Context) {
        view.updateContentIdentity(identity)
        view.isDragEnabled = isEnabled
        view.dragLabel = label
        view.excludedRects = excluding
        view.items = items
        view.onError = onError
        view.onEnd = onEnd
    }

    static func dismantleNSView(_ view: NativeContentDragView, coordinator: ()) {
        view.detachInputTracking()
    }
}

/// SwiftUI's onDrag publishes one provider. AppKit's session instead preserves
/// every selected item as its own native pasteboard object, including mixtures
/// of files, links and text. The background never takes a mouse hit: a shared
/// process-local mouse router delays primary content presses until movement
/// distinguishes a drag from a click. Native dragging never hands tracking off
/// from a gesture recognizer, which AppKit does not support.
@MainActor
class NativeContentDragView: NSView, NSDraggingSource {
    var dragLabel = "Item"
    var isDragEnabled = true { didSet { if !isDragEnabled { cancelPendingContentPress() } } }
    var excludedRects: [CGRect] = []
    var items: () throws -> [NSPasteboardWriting] = { [] }
    var onError: (Error) -> Void = { _ in }
    var onEnd: () -> Void = { }
    private(set) var activeSession: NSDraggingSession?
    private(set) var isRegisteredForContentDrag = false
    fileprivate private(set) var inputGeneration: UInt64 = 0
    private weak var inputWindow: NSWindow?
    private var contentIdentity: AnyHashable?

    var isTrackingContentPress: Bool { NativeContentMouseRouter.shared.isTracking(self) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachInputTracking()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachInputTracking()
    }

    private func attachInputTracking() {
        guard let window, superview != nil else {
            detachInputTracking()
            return
        }
        guard !isRegisteredForContentDrag || inputWindow !== window else { return }
        detachInputTracking()
        inputWindow = window
        isRegisteredForContentDrag = true
        NativeContentMouseRouter.shared.register(self)
    }

    func detachInputTracking() {
        NativeContentMouseRouter.shared.unregister(self)
        isRegisteredForContentDrag = false
        inputWindow = nil
        inputGeneration &+= 1
    }

    func updateContentIdentity(_ identity: AnyHashable) {
        guard contentIdentity != identity else { return }
        cancelPendingContentPress()
        contentIdentity = identity
    }

    func cancelPendingContentPress() {
        inputGeneration &+= 1
        NativeContentMouseRouter.shared.cancel(self)
    }

    func acceptsContentDrag(_ event: NSEvent) -> Bool {
        guard isDragEnabled, event.type == .leftMouseDown, event.window === window,
              !event.modifierFlags.contains(.control), !isHiddenOrHasHiddenAncestor,
              window?.attachedSheet == nil else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let region = bounds.intersection(visibleRect)
        let topLeftPoint = CGPoint(x: point.x - bounds.minX,
                                   y: isFlipped ? point.y - bounds.minY : bounds.maxY - point.y)
        return !region.isEmpty && region.contains(point)
            && !excludedRects.contains { $0.contains(topLeftPoint) }
    }

    /// Payloads are resolved only after the user actually begins dragging.
    /// This method never changes the general clipboard or any source record.
    @discardableResult
    func beginContentDrag(with event: NSEvent) -> NSDraggingSession? {
        guard isDragEnabled, event.type == .leftMouseDown, window != nil, activeSession == nil else { return nil }
        do {
            let writers = try items()
            guard !writers.isEmpty else { onEnd(); return nil }
            let image = dragImage(count: writers.count)
            let point = convert(event.locationInWindow, from: nil)
            let draggingItems = writers.enumerated().map { index, writer in
                let item = NSDraggingItem(pasteboardWriter: writer)
                // A compact stack communicates a multi-item transfer without
                // allocating screenshots or loading full-size source images.
                let offset = CGFloat(min(index, 4)) * 3
                item.setDraggingFrame(NSRect(x: point.x + offset, y: point.y - image.size.height + offset,
                                             width: image.size.width, height: image.size.height), contents: image)
                return item
            }
            // AppKit owns movement and release from this point, including
            // events dispatched before its willBegin callback. Relinquish
            // the press only after materialization succeeds, so a failed
            // drag still cannot turn into an ordinary preview click.
            NativeContentMouseRouter.shared.handoff(self)
            let session = beginDraggingSession(with: draggingItems, event: event, source: self)
            session.draggingFormation = .pile
            session.animatesToStartingPositionsOnCancelOrFail = true
            return session
        } catch {
            onError(error)
            onEnd()
            return nil
        }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        activeSession = session
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        activeSession = nil
        NativeContentMouseRouter.shared.finish(self)
        onEnd()
    }

    private func dragImage(count: Int) -> NSImage {
        let title = count == 1 ? dragLabel : "\(count) items"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let text = NSAttributedString(string: String(title.prefix(64)), attributes: attributes)
        let size = NSSize(width: min(300, max(96, text.size().width + 30)), height: 36)
        return NSImage(size: size, flipped: false) { rect in
            NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
            path.fill()
            NSColor.separatorColor.setStroke()
            path.stroke()
            text.draw(in: NSRect(x: 14, y: 9, width: rect.width - 28, height: 18))
            return true
        }
    }
}

/// One local monitor serves all visible content surfaces. It does no work on
/// idle timers or pointer movement, and never observes another application's
/// input. Weak registrations cannot keep cards or windows alive.
@MainActor
final class NativeContentMouseRouter {
    static let shared = NativeContentMouseRouter()
    private let sources = NSHashTable<NativeContentDragView>.weakObjects()
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private weak var source: NativeContentDragView?
    private weak var nativeDragSource: NativeContentDragView?
    private var mouseDown: NSEvent?
    private var generation: UInt64 = 0
    private var didStartDrag = false
    private var replay: ClickReplay?
    private let dragThreshold: CGFloat = 6

    private final class ClickReplay {
        weak var source: NativeContentDragView?
        let generation: UInt64
        let down: NSEvent
        let up: NSEvent
        var deliveredDown = false
        init(source: NativeContentDragView, generation: UInt64, down: NSEvent, up: NSEvent) {
            self.source = source
            self.generation = generation
            self.down = down
            self.up = up
        }
    }

    func register(_ source: NativeContentDragView) {
        sources.add(source)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            guard let self else { return event }
            return self.route(event)
        }
        let center = NotificationCenter.default
        observers = [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let window = notification.object as? NSWindow else { return }
                    if self.source?.window === window { self.clearPress() }
                    if self.replay?.down.window === window { self.replay?.source = nil }
                }
            }
        }
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearPress()
                self?.replay?.source = nil
            }
        })
    }

    func unregister(_ source: NativeContentDragView) {
        cancel(source)
        sources.remove(source)
        // An invalidated click pair may already be queued. Keep the monitor
        // long enough to discard it after the last source detaches.
        if sources.allObjects.isEmpty && (replay == nil || replay?.deliveredDown == true) { stopMonitoring() }
    }

    func cancel(_ source: NativeContentDragView) {
        if self.source === source { clearPress() }
        if replay?.source === source && replay?.deliveredDown == false { replay?.source = nil }
    }

    func isTracking(_ source: NativeContentDragView) -> Bool { self.source === source && mouseDown != nil }

    func handoff(_ source: NativeContentDragView) {
        if self.source === source { clearPress() }
        nativeDragSource = source
    }

    func finish(_ source: NativeContentDragView) {
        if nativeDragSource === source { nativeDragSource = nil }
        cancel(source)
    }

    private func clearPress() {
        source = nil
        mouseDown = nil
        didStartDrag = false
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        clearPress()
        // A materialized session can outlive all visible surfaces. Keep its
        // weak owner until AppKit ends it, including a later registration.
        replay = nil
    }

    private func isSameEvent(_ event: NSEvent, as original: NSEvent) -> Bool {
        // NSApplication can copy an event when it is posted again. Identity is
        // the unchanged native event sequence, not the NSEvent object address.
        event.type == original.type && event.windowNumber == original.windowNumber
            && event.eventNumber == original.eventNumber && event.timestamp == original.timestamp
    }

    func route(_ event: NSEvent) -> NSEvent? {
        // Do not recapture a nested press or filter AppKit's movement/release
        // while its session is starting or tracking. willBegin is deferred
        // on some native event paths, so activeSession is not this boundary.
        if nativeDragSource != nil { return event }
        // Requeue the original pair, rather than sending down synchronously:
        // native controls may enter a tracking loop that needs the queued up.
        // Decide validity once before down; SwiftUI may refresh the pressed
        // button between down/up, which must not strand a delivered press.
        if let replay, isSameEvent(event, as: replay.down) {
            guard let source = replay.source, source.isRegisteredForContentDrag,
                  source.inputGeneration == replay.generation,
                  source.window?.isVisible == true, source.acceptsContentDrag(event) else { return nil }
            replay.deliveredDown = true
            return event
        }
        if let replay, isSameEvent(event, as: replay.up) {
            self.replay = nil
            if sources.allObjects.isEmpty { stopMonitoring() }
            return replay.deliveredDown ? event : nil
        }
        if event.type == .leftMouseDown {
            clearPress()
            replay = nil
            let candidates = sources.allObjects
            if candidates.isEmpty { stopMonitoring(); return event }
            // Prefer the smallest content surface if nested previews overlap.
            guard let source = candidates.filter({ $0.window?.isVisible == true && $0.acceptsContentDrag(event) })
                .min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return event }
            self.source = source
            mouseDown = event
            generation = source.inputGeneration
            return nil
        }
        guard let source, let down = mouseDown else { return event }
        guard source.isRegisteredForContentDrag, source.inputGeneration == generation,
              source.window?.isVisible == true, event.window === source.window,
              source.acceptsContentDrag(down) else {
            clearPress()
            return nil
        }
        if event.type == .leftMouseDragged {
            guard !didStartDrag else { return nil }
            let distance = hypot(event.locationInWindow.x - down.locationInWindow.x,
                                 event.locationInWindow.y - down.locationInWindow.y)
            guard distance >= dragThreshold else { return nil }
            didStartDrag = true
            // AppKit requires the original mouse-down event; the threshold
            // event only establishes that the user's press became a drag.
            _ = source.beginContentDrag(with: down)
            return nil
        }
        if event.type == .leftMouseUp {
            let wasDrag = didStartDrag
            let pressGeneration = generation
            clearPress()
            if !wasDrag {
                replay = ClickReplay(source: source, generation: pressGeneration, down: down, up: event)
                NSApp.postEvent(event, atStart: true)
                NSApp.postEvent(down, atStart: true)
            }
            return nil
        }
        return event
    }
}
