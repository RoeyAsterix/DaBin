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

    /// The same session boundary used by AppDelegate and direct disposal. Each
    /// suspended stage stands for an owned hardware/save/helper operation.
    @MainActor private final class SessionFixture {
        let stop = SuspendedOperation()
        let save = SuspendedOperation()
        let speech = SuspendedOperation()
        var recordingIsActive = true
        var recordingID: UUID? = UUID()
        var isSaving = false
        var transcriptionIsBusy = true
        var transcriptionWork: Set<VoiceTranscriptionController.WorkIdentity> = [
            .init(id: UUID(), kind: .transcribing(UUID()))
        ]
        let producedCaptureID = UUID()
        var savedCaptureID: UUID?
        var automaticTranscriptionReceipt: VoiceAutomaticTranscriptionReceipt?
        private(set) var shutdownAdmissions: [Set<VoiceTranscriptionController.WorkIdentity>] = []
        var recordingIsRetained = false
        var stages: [String] = []

        func termination() -> VoiceSessionTermination {
            VoiceSessionTermination(operations: .init(
                recordingIsActive: { self.recordingIsActive || self.isSaving },
                recordingSessionID: { self.recordingID },
                transcriptionIsBusy: { self.transcriptionIsBusy },
                transcriptionWork: { self.transcriptionIsBusy ? self.transcriptionWork : [] },
                stopAndSave: {
                    self.stages.append("stop")
                    _ = await self.stop.run()
                    self.recordingIsActive = false
                    self.isSaving = true
                },
                waitForSave: {
                    self.stages.append("save")
                    self.recordingIsRetained = await self.save.run()
                    self.isSaving = false
                    self.savedCaptureID = self.recordingIsRetained ? self.producedCaptureID : nil
                },
                stoppedRecordingIsRetained: { self.recordingIsRetained },
                savedRecordingCaptureID: { self.savedCaptureID },
                automaticTranscriptionReceipt: { self.automaticTranscriptionReceipt },
                shutdownTranscription: { admitted in
                    let current = self.transcriptionIsBusy ? self.transcriptionWork : []
                    guard current.isSubset(of: admitted) else { return false }
                    self.shutdownAdmissions.append(admitted)
                    self.stages.append("speech")
                    _ = await self.speech.run()
                    // Model the real controller: await only snapshotted tasks,
                    // never cancel a later helper that starts during cleanup.
                    self.transcriptionWork = current.isEmpty ? [] : self.transcriptionWork.subtracting(current)
                    self.transcriptionIsBusy = !self.transcriptionWork.isEmpty
                    return !self.transcriptionIsBusy
                }))
        }

        func finishStages(retainingRecording: Bool = true) async {
            stop.finish()
            await save.waitUntilStarted()
            save.finish(retainingRecording)
            await speech.waitUntilStarted()
            speech.finish()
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
        try await sessionOwnsOrderedQuiescence()
        try await sessionTimeoutAndRetryJoinProducer()
        try await sessionCancellationAndSaveFailure()
        try await newRecordingDuringDrainPreventsDisposal()
        try await replacementBeforeStopOrSaveIsNotTouched()
        try await releasedRecordingIdentityIsNotReplacement()
        try await idleOrCancelledSessionStartsNoOperations()
        try await newHelperDuringSaveIsNotCancelled()
        try await recordingOwnsOnlyItsExactAutomaticTranscription()
        try await invalidAutomaticReceiptsCannotAdmitNewWork()
        try await freshAttemptAdmitsItsCurrentHelper()
        try await newHelperDuringCleanupSurvives()
        print("PASS: \(checks) voice quit and session disposal ordering, deadline, shared operation, retry, late completion, fresh-work refusal and waiter cancellation checks; simulated suspended operations only")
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

    private static func sessionOwnsOrderedQuiescence() async throws {
        let fixture = SessionFixture()
        let session = fixture.termination()
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.stop.waitUntilStarted()
        try expect(session.needsQuiescence && !session.isQuiescent
                   && fixture.save.starts == 0 && fixture.speech.starts == 0,
                   "Active-session disposal owns stop before permitting any save or helper-cleanup stage")
        fixture.stop.finish()
        await fixture.save.waitUntilStarted()
        try expect(session.needsQuiescence && fixture.speech.starts == 0,
                   "A recording's pending save remains ahead of speech shutdown")
        fixture.save.finish()
        await fixture.speech.waitUntilStarted()
        try expect(fixture.stages == ["stop", "save", "speech"] && !session.isQuiescent,
                   "The exact helper must finish cleanup after the retained recording is saved")
        fixture.speech.finish()
        let outcome = await attempt.value
        try expect(outcome == .completed(true) && session.isQuiescent,
                   "Only completed save and helper cleanup authorize final session disposal")
        fixture.recordingIsActive = true
        fixture.recordingID = UUID()
        fixture.recordingIsRetained = false
        try expect(session.needsQuiescence,
                   "Preparing a quit does not permanently disable recording if later draft checks keep DaBin open")
    }

    private static func sessionTimeoutAndRetryJoinProducer() async throws {
        let fixture = SessionFixture()
        let session = fixture.termination()
        let firstAttempt = Task { @MainActor in await session.prepare(timeout: .milliseconds(20)) }
        await fixture.stop.waitUntilStarted()
        let first = await firstAttempt.value
        try expect(first == .timedOut && session.needsQuiescence && fixture.stop.starts == 1,
                   "A session timeout preserves its single recording producer")
        let second = await session.prepare(timeout: .milliseconds(20))
        try expect(second == .timedOut && fixture.stop.starts == 1 && fixture.save.starts == 0,
                   "Repeated session disposal joins the original stop without creating another save")
        let liveRetry = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.finishStages()
        let retried = await liveRetry.value
        try expect(retried == .completed(true) && session.isQuiescent
                   && fixture.stop.starts == 1 && fixture.save.starts == 1 && fixture.speech.starts == 1,
                   "A live retry receives one completed stop/save/helper sequence")
        try expect(first == .timedOut && second == .timedOut,
                   "Producer completion cannot revise answered quit attempts or trigger a late automatic quit")
    }

    private static func sessionCancellationAndSaveFailure() async throws {
        let fixture = SessionFixture()
        let session = fixture.termination()
        let firstAttempt = Task { @MainActor in await session.prepare(timeout: .seconds(30)) }
        await fixture.stop.waitUntilStarted()
        firstAttempt.cancel()
        let cancelled = await firstAttempt.value
        try expect(cancelled == .cancelled && session.needsQuiescence && fixture.stop.finishes == 0,
                   "Cancelling a session waiter does not abandon its recording producer")
        let retry = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.finishStages(retainingRecording: false)
        let refused = await retry.value
        try expect(refused == .completed(false) && !fixture.recordingIsRetained,
                   "A failed recording save is never reported as safe session disposal")
        try expect(fixture.stop.starts == 1 && !fixture.stop.observedCancellation
                   && !fixture.save.observedCancellation && !fixture.speech.observedCancellation,
                   "The cancelled attempt leaves the one save/cleanup operation intact for its retry")
    }

    private static func newRecordingDuringDrainPreventsDisposal() async throws {
        let fixture = SessionFixture()
        let session = fixture.termination()
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.stop.waitUntilStarted()
        fixture.stop.finish()
        await fixture.save.waitUntilStarted()
        fixture.save.finish()
        await fixture.speech.waitUntilStarted()
        fixture.recordingIsActive = true
        fixture.recordingID = UUID()
        fixture.recordingIsRetained = false
        fixture.speech.finish()
        let outcome = await attempt.value
        try expect(outcome == .completed(false) && session.needsQuiescence,
                   "An older drain cannot authorize tearing down a newer active recording")
        try expect(fixture.recordingIsActive && fixture.stop.starts == 1,
                   "Refusing disposal does not implicitly stop the newly started recording")
    }

    private static func idleOrCancelledSessionStartsNoOperations() async throws {
        let fixture = SessionFixture()
        fixture.recordingIsActive = false
        fixture.transcriptionIsBusy = false
        let session = fixture.termination()
        let idle = await session.prepare(timeout: .zero)
        try expect(idle == .completed(true) && session.isQuiescent && fixture.stages.isEmpty,
                   "An idle session requires no recording or helper operation")
        fixture.recordingIsActive = true
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        attempt.cancel()
        let cancelled = await attempt.value
        try expect(cancelled == .cancelled && fixture.stages.isEmpty && fixture.stop.starts == 0,
                   "An already-cancelled session-disposal request does not start hardware work")
    }

    private static func replacementBeforeStopOrSaveIsNotTouched() async throws {
        let originalID = UUID(), replacementID = UUID()
        var firstIdentityRead = true
        var calls: [String] = []
        let session = VoiceSessionTermination(operations: .init(
            recordingIsActive: { true },
            recordingSessionID: {
                // Model a handoff after admission but before its producer can
                // touch hardware. The policy must check identity again.
                if firstIdentityRead { firstIdentityRead = false; return originalID }
                return replacementID
            },
            transcriptionIsBusy: { false },
            transcriptionWork: { [] },
            stopAndSave: { calls.append("stop") },
            waitForSave: { calls.append("save") },
            stoppedRecordingIsRetained: { false },
            savedRecordingCaptureID: { nil },
            automaticTranscriptionReceipt: { nil },
            shutdownTranscription: { _ in calls.append("speech"); return true }))
        let replacedBeforeStop = await session.prepare(timeout: .seconds(5))
        try expect(replacedBeforeStop == .completed(false) && calls.isEmpty,
                   "A producer cannot stop a recording that replaced its admitted owner before its first turn")

        let fixture = SessionFixture()
        let duringStop = fixture.termination()
        let attempt = Task { @MainActor in await duringStop.prepare(timeout: .seconds(5)) }
        await fixture.stop.waitUntilStarted()
        fixture.recordingID = UUID()
        fixture.stop.finish()
        let replacedAfterStop = await attempt.value
        try expect(replacedAfterStop == .completed(false) && fixture.save.starts == 0 && fixture.speech.starts == 0,
                   "Replacing an owner during stop cannot make the old attempt wait for or cancel the new owner's work")

        let saving = SessionFixture()
        let duringSave = saving.termination()
        let saveAttempt = Task { @MainActor in await duringSave.prepare(timeout: .seconds(5)) }
        await saving.stop.waitUntilStarted()
        saving.stop.finish()
        await saving.save.waitUntilStarted()
        saving.recordingID = UUID()
        saving.save.finish()
        let replacedAfterSave = await saveAttempt.value
        try expect(replacedAfterSave == .completed(false) && saving.speech.starts == 0,
                   "Replacing an owner during save prevents the earlier attempt from shutting down its speech work")
    }

    private static func releasedRecordingIdentityIsNotReplacement() async throws {
        let fixture = SessionFixture()
        let session = fixture.termination()
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.stop.waitUntilStarted()
        fixture.stop.finish()
        await fixture.save.waitUntilStarted()
        fixture.recordingID = nil
        fixture.save.finish()
        await fixture.speech.waitUntilStarted()
        fixture.speech.finish()
        let outcome = await attempt.value
        try expect(outcome == .completed(true) && session.isQuiescent,
                   "A completed save can release its owner identity without inventing a replacement recording")
    }

    private static func newHelperDuringSaveIsNotCancelled() async throws {
        let kinds: [VoiceTranscriptionController.WorkIdentity.Kind] = [.installing, .transcribing(UUID()), .availability]
        for kind in kinds {
            let fixture = SessionFixture()
            let admitted = fixture.transcriptionWork
            let session = fixture.termination()
            let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
            await fixture.stop.waitUntilStarted()
            fixture.stop.finish()
            await fixture.save.waitUntilStarted()
            let fresh = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: kind)
            // A new status refresh can coexist with the originally admitted
            // job. Refusal must not partially cancel even that original job.
            fixture.transcriptionWork = kind == .availability ? admitted.union([fresh]) : [fresh]
            let live = fixture.transcriptionWork
            fixture.save.finish()
            let outcome = await attempt.value
            try expect(outcome == .completed(false) && fixture.speech.starts == 0
                       && fixture.shutdownAdmissions.isEmpty && fixture.transcriptionWork == live,
                       "An unadmitted install, transcription or status helper survives an older recording save")
        }
    }

    private static func recordingOwnsOnlyItsExactAutomaticTranscription() async throws {
        let fixture = SessionFixture()
        let recordingID = UUID()
        fixture.recordingID = recordingID
        let admittedStatus = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .availability)
        fixture.transcriptionWork.insert(admittedStatus)
        let admitted = fixture.transcriptionWork
        let session = fixture.termination()
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.stop.waitUntilStarted()
        fixture.stop.finish()
        await fixture.save.waitUntilStarted()
        let automatic = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .transcribing(fixture.producedCaptureID))
        fixture.automaticTranscriptionReceipt = VoiceAutomaticTranscriptionReceipt(recordingSessionID: recordingID,
            captureID: fixture.producedCaptureID, work: automatic)
        // The old job has already finished. Its admitted status helper remains
        // while this recording transaction starts its exact automatic job.
        fixture.transcriptionWork = [admittedStatus, automatic]
        fixture.save.finish()
        await fixture.speech.waitUntilStarted()
        try expect(fixture.shutdownAdmissions == [admitted.union([automatic])],
                   "Disposal admits original status/job identities plus only this recording's exact automatic work")
        fixture.speech.finish()
        let outcome = await attempt.value
        try expect(outcome == .completed(true) && fixture.transcriptionWork.isEmpty && session.isQuiescent,
                   "Completed admitted work is harmless and the owned automatic job can finish cleanup")

        let replacement = SessionFixture()
        let owner = UUID()
        replacement.recordingID = owner
        let secondSession = replacement.termination()
        let second = Task { @MainActor in await secondSession.prepare(timeout: .seconds(5)) }
        await replacement.stop.waitUntilStarted()
        replacement.stop.finish()
        await replacement.save.waitUntilStarted()
        let firstGeneration = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .transcribing(replacement.producedCaptureID))
        let laterGeneration = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .transcribing(replacement.producedCaptureID))
        replacement.automaticTranscriptionReceipt = VoiceAutomaticTranscriptionReceipt(recordingSessionID: owner,
            captureID: replacement.producedCaptureID, work: firstGeneration)
        replacement.transcriptionWork = [laterGeneration]
        replacement.save.finish()
        let replaced = await second.value
        try expect(replaced == .completed(false) && replacement.speech.starts == 0
                   && replacement.transcriptionWork == [laterGeneration],
                   "A manual retry of the same capture has a new generation and cannot borrow the recording's receipt")
    }

    private static func invalidAutomaticReceiptsCannotAdmitNewWork() async throws {
        for scenario in ["another session", "another capture", "status helper"] {
            let fixture = SessionFixture()
            let owner = UUID()
            fixture.recordingID = owner
            let session = fixture.termination()
            let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
            await fixture.stop.waitUntilStarted()
            fixture.stop.finish()
            await fixture.save.waitUntilStarted()
            let captureID = scenario == "another capture" ? UUID() : fixture.producedCaptureID
            let kind: VoiceTranscriptionController.WorkIdentity.Kind = scenario == "status helper" ? .availability : .transcribing(captureID)
            let work = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: kind)
            fixture.automaticTranscriptionReceipt = VoiceAutomaticTranscriptionReceipt(
                recordingSessionID: scenario == "another session" ? UUID() : owner, captureID: captureID, work: work)
            fixture.transcriptionWork = [work]
            fixture.save.finish()
            let outcome = await attempt.value
            try expect(outcome == .completed(false) && fixture.speech.starts == 0
                       && fixture.transcriptionWork == [work],
                       "A receipt for \(scenario) cannot authorize cancellation of unrelated helper work")
        }
    }

    private static func freshAttemptAdmitsItsCurrentHelper() async throws {
        let fixture = SessionFixture()
        fixture.recordingIsActive = false
        fixture.recordingID = nil
        let current = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .installing)
        fixture.transcriptionWork = [current]
        let session = fixture.termination()
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.save.waitUntilStarted()
        fixture.save.finish()
        await fixture.speech.waitUntilStarted()
        try expect(fixture.stop.starts == 0 && fixture.shutdownAdmissions == [[current]],
                   "A fresh quit attempt may admit its current helper without stopping an idle recorder")
        fixture.speech.finish()
        let outcome = await attempt.value
        try expect(outcome == .completed(true) && session.isQuiescent,
                   "Fresh helper admission remains usable after an earlier attempt would have refused it")
    }

    private static func newHelperDuringCleanupSurvives() async throws {
        let fixture = SessionFixture()
        let session = fixture.termination()
        let attempt = Task { @MainActor in await session.prepare(timeout: .seconds(5)) }
        await fixture.stop.waitUntilStarted()
        fixture.stop.finish()
        await fixture.save.waitUntilStarted()
        fixture.save.finish()
        await fixture.speech.waitUntilStarted()
        let fresh = VoiceTranscriptionController.WorkIdentity(id: UUID(), kind: .availability)
        fixture.transcriptionWork.insert(fresh)
        fixture.speech.finish()
        let outcome = await attempt.value
        try expect(outcome == .completed(false) && fixture.transcriptionWork == [fresh] && session.needsQuiescence,
                   "Cleanup awaits only its snapshotted tasks and preserves a helper that starts during the await")
    }
}
