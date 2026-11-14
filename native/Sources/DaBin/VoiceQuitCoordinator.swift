import Combine
import Foundation

/// A quit attempt may stop waiting without abandoning the recording's save.
/// The single producer survives timeout/cancellation; later attempts join it.
@MainActor
final class VoiceQuitCoordinator {
    enum Outcome: Equatable, Sendable {
        case completed(Bool)
        case timedOut
        case cancelled
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Outcome, Never>
        let deadline: ContinuousClock.Instant
        var deadlineTask: Task<Void, Never>?
    }

    private let clock = ContinuousClock()
    private var operationTask: Task<Void, Never>?
    private var waiters: [UUID: Waiter] = [:]

    var isRunning: Bool { operationTask != nil }

    /// The monotonic deadline includes stop, save and transcription shutdown.
    /// Completion only answers current waiters: it never requests termination.
    func wait(timeout: Duration = .seconds(60),
              operation: @escaping @MainActor () async -> Bool) async -> Outcome {
        let deadline = clock.now.advanced(by: timeout)
        let id = UUID()
        let outcome: Outcome = await withTaskCancellationHandler {
            guard !Task.isCancelled else { return .cancelled }
            return await withCheckedContinuation { continuation in
                waiters[id] = Waiter(continuation: continuation, deadline: deadline)
                if operationTask == nil {
                    operationTask = Task { @MainActor in
                        let safeToQuit = await operation()
                        self.operationTask = nil
                        for waiterID in Array(self.waiters.keys) {
                            self.resolve(waiterID, with: .completed(safeToQuit))
                        }
                    }
                }
                waiters[id]?.deadlineTask = Task { @MainActor [weak self, clock] in
                    do { try await clock.sleep(until: deadline) }
                    catch { return }
                    self?.resolve(id, with: .timedOut)
                }
            }
        } onCancel: {
            // Cancel this waiter only. SCStream and the archive writer may still
            // own live work and must not be cancelled by a quit timeout.
            Task { @MainActor [weak self] in self?.resolve(id, with: .cancelled) }
        }
        return Task.isCancelled ? .cancelled : outcome
    }

    /// Subscribe to the current value and its first completed-save transition.
    /// Filtering before the async bridge avoids polling or losing a fast false
    /// transition between requests for values.
    static func waitUntilSaved(_ saving: Published<Bool>.Publisher) async {
        for await _ in saving.first(where: { !$0 }).values { break }
    }

    private func resolve(_ id: UUID, with outcome: Outcome) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.deadlineTask?.cancel()
        // The deadline still wins if producer completion reaches this actor
        // before the sleeping timeout task gets its next turn.
        let result: Outcome
        if case .completed = outcome, clock.now >= waiter.deadline { result = .timedOut }
        else { result = outcome }
        waiter.continuation.resume(returning: result)
    }
}
