import AppKit
import SwiftUI

/// A native window drag surface restricted to the heading and its adjacent space.
/// Keeping it separate from the header buttons preserves their normal mouse events.
@MainActor
struct WindowDragHandle: NSViewRepresentable {
    @Environment(\.daBinTooltipsEnabled) private var tooltipsEnabled
    var showsGrip = false
    var onClick: (() -> Void)? = nil
    var onDragStarted: ((CGPoint) -> Void)? = nil
    var onDragEnded: ((CGPoint) -> Void)? = nil

    func makeNSView(context: Context) -> WindowDragHandleView {
        let view = WindowDragHandleView()
        view.setAccessibilityElement(false)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: WindowDragHandleView, context: Context) {
        nsView.showsGrip = showsGrip
        nsView.onClick = onClick
        nsView.toolTip = tooltipsEnabled && onClick == nil ? "Drag to move DaBin between screens" : nil
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
    }
}

@MainActor
final class WindowDragHandleView: NSView {
    var onDragStarted: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    var onClick: (() -> Void)?
    private var pendingClick: CGPoint?
    private var dragSession: WindowDragSession?
    var showsGrip = false {
        didSet { if showsGrip != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsGrip else { return }
        NSColor.secondaryLabelColor.setFill()
        for column in [-2.5, 2.5] as [CGFloat] {
            for row in [-5, 0, 5] as [CGFloat] {
                let dot = CGRect(x: bounds.midX + column - 1.25, y: bounds.midY + row - 1.25,
                                 width: 2.5, height: 2.5)
                NSBezierPath(ovalIn: dot).fill()
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown, let window else { return }
        let pointer = WindowDragSession.screenPoint(for: event, in: window)
        if onClick != nil { pendingClick = pointer }
        else { beginDrag(at: pointer, in: window) }
    }

    private func beginDrag(at pointer: CGPoint, in window: NSWindow) {
        onDragStarted?(pointer)
        dragSession = WindowDragSession(pointer: pointer, origin: window.frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let pointer = WindowDragSession.screenPoint(for: event, in: window)
        if let start = pendingClick {
            guard WindowDragSession.hasMoved(from: start, to: pointer) else { return }
            pendingClick = nil
            beginDrag(at: start, in: window)
        }
        if let dragSession { window.setFrameOrigin(dragSession.origin(at: pointer)) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let window else { return }
        if let start = pendingClick {
            pendingClick = nil
            let point = WindowDragSession.screenPoint(for: event, in: window)
            if !WindowDragSession.hasMoved(from: start, to: point),
               bounds.contains(convert(window.convertPoint(fromScreen: point), from: nil)) { onClick?() }
        } else if dragSession != nil {
            dragSession = nil
            onDragEnded?(WindowDragSession.screenPoint(for: event, in: window))
        }
    }

    func cancelWindowInteraction() {
        pendingClick = nil
        dragSession = nil
    }
}

/// Global display coordinates allow one uninterrupted drag across monitors.
struct WindowDragSession {
    let pointer: CGPoint
    let origin: CGPoint

    /// Quartz mouse events carry their own global pointer location. A queued
    /// drag may have been recorded before the previous event moved the window.
    @MainActor static func screenPoint(for event: NSEvent, in window: NSWindow) -> CGPoint {
        event.cgEvent?.unflippedLocation ?? window.convertPoint(toScreen: event.locationInWindow)
    }

    static func hasMoved(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= 3
    }

    func origin(at current: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + current.x - pointer.x, y: origin.y + current.y - pointer.y)
    }
}
