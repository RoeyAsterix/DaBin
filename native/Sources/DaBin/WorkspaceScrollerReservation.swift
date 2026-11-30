import AppKit
import Combine

/// Reserves only an opted-in column's native legacy gutter. A replacement
/// coordinator inherits the original policy instead of treating the old
/// coordinator's forced value as a new user preference.
@MainActor final class WorkspaceScrollerReservation {
    private final class Lease {
        weak var owner: WorkspaceScrollerReservation?
        var originalAutohidesScrollers: Bool?

        init(owner: WorkspaceScrollerReservation, originalAutohidesScrollers: Bool?) {
            self.owner = owner
            self.originalAutohidesScrollers = originalAutohidesScrollers
        }
    }

    // Neither the weak key nor its value retains the view or its coordinator.
    private static let leases = NSMapTable<NSScrollView, Lease>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    private weak var scrollView: NSScrollView?
    private var lease: Lease?
    private var styleObservation: AnyCancellable?

    func update(scrollView: NSScrollView?, reservesLegacyScroller: Bool) {
        guard reservesLegacyScroller, let scrollView else { restore(); return }
        if self.scrollView !== scrollView || !owns(scrollView, lease: lease) {
            restore()
            let previous = Self.leases.object(forKey: scrollView)
            let lease = Lease(owner: self,
                              originalAutohidesScrollers: previous?.originalAutohidesScrollers)
            self.scrollView = scrollView
            self.lease = lease
            // Retire the old lease before cancelling its observation, so even
            // an already-delivered KVO callback cannot change the new policy.
            Self.leases.setObject(lease, forKey: scrollView)
            previous?.owner?.retire(previous)
            styleObservation = scrollView.publisher(for: \.scrollerStyle, options: [.new])
                .sink { [weak self, weak scrollView, weak lease] _ in
                    guard let self, let scrollView, let lease else { return }
                    self.apply(scrollView, lease: lease)
                }
        }
        if let lease { apply(scrollView, lease: lease) }
    }

    func restore() {
        let previousScroll = scrollView
        let previousLease = lease
        styleObservation = nil
        scrollView = nil
        lease = nil
        guard let previousScroll, let previousLease,
              previousLease.owner === self,
              Self.leases.object(forKey: previousScroll) === previousLease else { return }
        releaseGutter(previousScroll, lease: previousLease)
        // Restoring a native property can synchronously reenter AppKit layout.
        // A replacement acquired during that layout keeps its own new lease.
        if previousLease.owner === self,
           Self.leases.object(forKey: previousScroll) === previousLease {
            Self.leases.removeObject(forKey: previousScroll)
            previousLease.owner = nil
        }
    }

    private func retire(_ previous: Lease?) {
        guard lease === previous else { return }
        styleObservation = nil
        scrollView = nil
        lease = nil
    }

    private func owns(_ scrollView: NSScrollView, lease: Lease?) -> Bool {
        guard let lease else { return false }
        return self.scrollView === scrollView && self.lease === lease
            && lease.owner === self && Self.leases.object(forKey: scrollView) === lease
    }

    private func apply(_ scrollView: NSScrollView, lease: Lease) {
        guard owns(scrollView, lease: lease) else { return }
        guard scrollView.scrollerStyle == .legacy else {
            // Keep the current owner's observation across overlay style so a
            // later native legacy transition immediately reserves its gutter.
            releaseGutter(scrollView, lease: lease)
            return
        }
        if lease.originalAutohidesScrollers == nil {
            lease.originalAutohidesScrollers = scrollView.autohidesScrollers
        }
        if scrollView.autohidesScrollers { scrollView.autohidesScrollers = false }
    }

    private func releaseGutter(_ scrollView: NSScrollView, lease: Lease) {
        guard let original = lease.originalAutohidesScrollers else { return }
        // Clear before the native write, which can synchronously mount a new
        // owner. That owner will capture the newly restored native baseline.
        lease.originalAutohidesScrollers = nil
        if scrollView.autohidesScrollers != original { scrollView.autohidesScrollers = original }
    }
}
