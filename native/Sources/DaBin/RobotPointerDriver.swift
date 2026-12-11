import CoreGraphics
import Foundation

/// Delivers native pointer motion at most once per display frame. A burst keeps
/// only its newest point; a still pointer schedules no recurring work.
@MainActor
final class RobotPointerDriver {
    static let frameInterval: Duration = .nanoseconds(16_666_667)

    private let clock = ContinuousClock()
    private let deliver: (CGPoint) -> Void
    private var nextDelivery: ContinuousClock.Instant?
    private var latestPoint: CGPoint?
    private var pendingTask: Task<Void, Never>?
    var hasPendingUpdate: Bool { pendingTask != nil }

    init(deliver: @escaping (CGPoint) -> Void) {
        self.deliver = deliver
    }

    func submit(_ point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        latestPoint = point
        guard pendingTask == nil else { return }
        let now = clock.now
        guard let deadline = nextDelivery, now < deadline else {
            deliverLatest()
            return
        }
        let clock = clock
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: deadline, clock: clock)
            guard !Task.isCancelled, let self else { return }
            self.pendingTask = nil
            self.deliverLatest()
        }
    }

    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        latestPoint = nil
        nextDelivery = nil
    }

    private func deliverLatest() {
        guard let point = latestPoint else { return }
        latestPoint = nil
        nextDelivery = clock.now.advanced(by: Self.frameInterval)
        deliver(point)
    }

    deinit { pendingTask?.cancel() }
}

