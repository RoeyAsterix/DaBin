import Combine
import Foundation

/// Suspended synthetic operations model a hardware call that never answers.
/// No microphone, SCStream, file writer, GUI or actual device hang is involved.
@main @MainActor struct VoiceQuitCoordinatorTests {
    private static var checks = 0

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !value() { throw NSError(domain: "VoiceQuitCoordinatorTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    /// Explicit continuations make producer ordering independent of timing.
    /// Only the coordinator's actual deadline sleeps; no test polls state.
    @MainActor private final class SuspendedOperation {
        private var continuation: CheckedContinuation<Bool, Never>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var finishWaiters: [CheckedContinuation<Void, Never>] = []
        private(set) var starts = 0
        private(set) var finishes = 0
        private(set) var observedCancellation = false

        func run() async -> Bool {
            starts += 1
            let result = await withCheckedContinuation { continuation in
                self.continuation = continuation
                let ready = startWaiters; startWaiters.removeAll()
                ready.forEach { $0.resume() }
            }
            observedCancellation = Task.isCancelled
            finishes += 1
            let finished = finishWaiters; finishWaiters.removeAll()
            finished.forEach { $0.resume() }
            return result
        }

        func waitUntilStarted() async {
            if starts > 0 { return }
            await withCheckedContinuation { startWaiters.append($0) }
        }

        func waitUntilFinished() async {
            if finishes > 0 { return }
            await withCheckedContinuation { finishWaiters.append($0) }
        }

        func finish(_ result: Bool = true) {
            let pending = continuation
            continuation = nil
            pending?.resume(returning: result)
        }
    }

    @MainActor private final class SaveState: ObservableObject {
        @Published var isSaving = false
    }

    @MainActor private final class Signal {
        private var wasSent = false
        private var continuation: CheckedContinuation<Void, Never>?
        func send() { wasSent = true; continuation?.resume(); continuation = nil }
        func wait() async {
            if wasSent { return }
            await withCheckedContinuation { continuation = $0 }
        }
    }

    static func main() async throws {
        setbuf(stdout, nil)
        try await completesBeforeDeadline()
        try await expiredDeadlineCannotAcceptCompletion()
        try await timeoutRetryAndLateCompletion()
        try await publishedSaveWaitContinuesAfterTimeout()
        try await cancellationPreservesProducer()
        try await cancelledBeforeEntryDoesNotStartWork()
        print("PASS: \(checks) voice quit deadline, shared operation, retry, late completion and waiter cancellation checks; simulated suspended operations only")
    }

    private static func completesBeforeDeadline() async throws {
        let quit = VoiceQuitCoordinator()
        var calls = 0
        let completed = await quit.wait(timeout: .seconds(5)) { calls += 1; return true }
        try expect(completed == .completed(true), "Successful work completes the current quit attempt")
        try expect(calls == 1 && !quit.isRunning, "Successful work clears its single owned operation")
        let refused = await quit.wait(timeout: .seconds(5)) { calls += 1; return false }
        try expect(refused == .completed(false), "A failed save cannot be reported as safe to quit")
        try expect(calls == 2 && !quit.isRunning, "A later independent attempt can start after completion")
    }

    private static func expiredDeadlineCannotAcceptCompletion() async throws {
        let quit = VoiceQuitCoordinator()
        let result = await quit.wait(timeout: .zero) { true }
        try expect(result == .timedOut,
                   "An expired deadline wins even when immediate completion races the timeout task")
    }

    private static func timeoutRetryAndLateCompletion() async throws {
        let quit = VoiceQuitCoordinator()
        let stop = SuspendedOperation()
        let save = SuspendedOperation()
        let shutdown = SuspendedOperation()
        var operationCalls = 0
        var duplicateCalls = 0
        var outcomes: [VoiceQuitCoordinator.Outcome] = []
        var stages: [String] = []
        let firstAttempt = Task { @MainActor in
            await quit.wait(timeout: .milliseconds(20)) {
                operationCalls += 1
                stages.append("stop")
                _ = await stop.run()
                stages.append("save")
                _ = await save.run()
                stages.append("shutdown")
                return await shutdown.run()
            }
        }
        await stop.waitUntilStarted()
        let first = await firstAttempt.value
        outcomes.append(first)
        try expect(first == .timedOut, "The deadline covers a suspended stop, before any save wait starts")
        try expect(quit.isRunning && operationCalls == 1 && stop.starts == 1,
                   "Timeout preserves exactly one producer")
        try expect(stages == ["stop"] && save.starts == 0 && shutdown.starts == 0,
                   "Timeout never advances past the suspended producer or claims it stopped")
        stop.finish()
        await save.waitUntilStarted()
        let second = await quit.wait(timeout: .milliseconds(20)) { duplicateCalls += 1; return true }
        outcomes.append(second)
        try expect(second == .timedOut && operationCalls == 1 && duplicateCalls == 0,
                   "A retry joins the original save without invoking another stop or import")
        try expect(quit.isRunning && stages == ["stop", "save"],
                   "Retry timeout leaves the in-flight save intact")
        save.finish()
        await shutdown.waitUntilStarted()
        let third = await quit.wait(timeout: .milliseconds(20)) { duplicateCalls += 1; return true }
        outcomes.append(third)
        try expect(third == .timedOut && duplicateCalls == 0,
                   "The same bounded wait includes transcription shutdown")
        try expect(stages == ["stop", "save", "shutdown"], "The producer preserves the required stage order")
        shutdown.finish()
        await shutdown.waitUntilFinished()
        try expect(outcomes == [.timedOut, .timedOut, .timedOut],
                   "Late completion cannot change an answered attempt into an automatic quit")
        try expect(stop.finishes == 1 && save.finishes == 1 && shutdown.finishes == 1,
                   "Each stage finishes once despite repeated quit attempts")
        try expect(!stop.observedCancellation && !save.observedCancellation && !shutdown.observedCancellation,
                   "No timeout cancels the recording/save/shutdown producer")
    }

    private static func publishedSaveWaitContinuesAfterTimeout() async throws {
        let state = SaveState()
        await VoiceQuitCoordinator.waitUntilSaved(state.$isSaving)
        try expect(!state.isSaving, "An already-completed save is observed without waiting for another publication")

        state.isSaving = true
        let quit = VoiceQuitCoordinator()
        let enteredSave = Signal()
        let shutdown = SuspendedOperation()
        var shutdownCalls = 0
        let attempt = Task { @MainActor in
            await quit.wait(timeout: .milliseconds(20)) {
                enteredSave.send()
                await VoiceQuitCoordinator.waitUntilSaved(state.$isSaving)
                shutdownCalls += 1
                return await shutdown.run()
            }
        }
        await enteredSave.wait()
        let result = await attempt.value
        try expect(result == .timedOut && quit.isRunning && shutdownCalls == 0,
                   "A pending published save leaves the actor responsive to its deadline without advancing shutdown")
        state.isSaving = false
        await shutdown.waitUntilStarted()
        try expect(shutdownCalls == 1 && shutdown.starts == 1,
                   "The first false publication continues the original producer after timeout")
        state.isSaving = false
        try expect(shutdownCalls == 1, "Repeated completion publications cannot repeat shutdown")
        shutdown.finish()
        await shutdown.waitUntilFinished()
        try expect(result == .timedOut && !shutdown.observedCancellation,
                   "Late save completion preserves the answered quit and never cancels its producer")
    }

    private static func cancellationPreservesProducer() async throws {
        let quit = VoiceQuitCoordinator()
        let producer = SuspendedOperation()
        var duplicateCalls = 0
        let attempt = Task { @MainActor in
            await quit.wait(timeout: .seconds(30)) { await producer.run() }
        }
        await producer.waitUntilStarted()
        attempt.cancel()
        let cancelled = await attempt.value
        try expect(cancelled == .cancelled, "Cancelling a waiting attempt answers it promptly")
        try expect(quit.isRunning && producer.starts == 1 && producer.finishes == 0,
                   "Waiter cancellation leaves the producer suspended and owned")
        let retried = await quit.wait(timeout: .milliseconds(20)) { duplicateCalls += 1; return true }
        try expect(retried == .timedOut && duplicateCalls == 0,
                   "A retry after waiter cancellation still joins the original producer")
        producer.finish()
        await producer.waitUntilFinished()
        try expect(producer.finishes == 1 && !producer.observedCancellation,
                   "The producer completes normally after its waiter was cancelled")
    }

    private static func cancelledBeforeEntryDoesNotStartWork() async throws {
        let quit = VoiceQuitCoordinator()
        var calls = 0
        let attempt = Task { @MainActor in
            await quit.wait(timeout: .seconds(5)) { calls += 1; return true }
        }
        // This task is also MainActor-isolated: cancellation happens before the
        // new attempt can run, so this ordering needs no scheduler delay.
        attempt.cancel()
        let result = await attempt.value
        try expect(result == .cancelled && calls == 0 && !quit.isRunning,
                   "An already-cancelled attempt never starts a recording operation")
    }
}
