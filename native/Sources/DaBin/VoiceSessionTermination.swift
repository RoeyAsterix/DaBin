import Foundation

/// The session owns voice quiescence for both an AppKit quit attempt and direct
/// disposal. It never requests application termination or changes user drafts.
/// A timed-out waiter leaves the single save/cleanup producer intact for retry.
@MainActor
final class VoiceSessionTermination {
    struct Operations {
        let recordingIsActive: @MainActor () -> Bool
        let recordingSessionID: @MainActor () -> UUID?
        let transcriptionIsBusy: @MainActor () -> Bool
        let transcriptionWork: @MainActor () -> Set<VoiceTranscriptionController.WorkIdentity>
        let stopAndSave: @MainActor () async -> Void
        let waitForSave: @MainActor () async -> Void
        let stoppedRecordingIsRetained: @MainActor () -> Bool
        let savedRecordingCaptureID: @MainActor () -> UUID?
        let automaticTranscriptionReceipt: @MainActor () -> VoiceAutomaticTranscriptionReceipt?
        let shutdownTranscription: @MainActor (Set<VoiceTranscriptionController.WorkIdentity>) async -> Bool
    }

    private let operations: Operations
    private let quit = VoiceQuitCoordinator()

    init(recording: VoiceRecordingCoordinator, transcription: VoiceTranscriptionController) {
        operations = Operations(
            recordingIsActive: { recording.hasActiveSession },
            recordingSessionID: { recording.currentSessionID },
            transcriptionIsBusy: { transcription.isBusy },
            transcriptionWork: { transcription.activeWork },
            stopAndSave: { await recording.stopAndSave() },
            waitForSave: { await VoiceQuitCoordinator.waitUntilSaved(recording.$isSaving) },
            stoppedRecordingIsRetained: { recording.savedCaptureID != nil || recording.phase == .idle },
            savedRecordingCaptureID: { recording.savedCaptureID },
            automaticTranscriptionReceipt: { recording.automaticTranscriptionReceipt },
            shutdownTranscription: { await transcription.shutdown(allowing: $0) })
    }

    /// Tests replace hardware and helper operations, not the sequencing policy.
    init(operations: Operations) {
        self.operations = operations
    }

    var needsQuiescence: Bool {
        operations.recordingIsActive() || operations.transcriptionIsBusy()
            || !operations.transcriptionWork().isEmpty || quit.isRunning
    }

    var isQuiescent: Bool { !needsQuiescence }

    func prepare(timeout: Duration = .seconds(60)) async -> VoiceQuitCoordinator.Outcome {
        guard !Task.isCancelled else { return .cancelled }
        guard needsQuiescence else { return .completed(true) }
        let admittedSessionID = operations.recordingSessionID()
        let recordingWasActive = operations.recordingIsActive()
        let admittedWork = operations.transcriptionWork()
        let outcome = await quit.wait(timeout: timeout) { [operations] in
            guard !Self.hasReplacementRecording(operations, admitted: admittedSessionID) else { return false }
            if recordingWasActive { await operations.stopAndSave() }
            guard !Self.hasReplacementRecording(operations, admitted: admittedSessionID) else { return false }
            // An interruption callback may already own the save. It must finish
            // before shutdown cancels a transcript started by that save.
            await operations.waitForSave()
            guard !Self.hasReplacementRecording(operations, admitted: admittedSessionID) else { return false }
            var allowedWork = admittedWork
            if recordingWasActive, let receipt = operations.automaticTranscriptionReceipt(),
               receipt.recordingSessionID == admittedSessionID,
               receipt.captureID == operations.savedRecordingCaptureID(),
               receipt.work.kind == .transcribing(receipt.captureID) {
                allowedWork.insert(receipt.work)
            }
            // The save can suspend long enough for another user action to
            // start a model, status or transcription helper. Matching capture
            // IDs alone cannot authorize cancelling a later helper generation.
            guard operations.transcriptionWork().isSubset(of: allowedWork),
                  await operations.shutdownTranscription(allowedWork) else { return false }
            return !Self.hasReplacementRecording(operations, admitted: admittedSessionID)
                && !operations.recordingIsActive() && !operations.transcriptionIsBusy()
                && operations.transcriptionWork().isEmpty
                && (!recordingWasActive || operations.stoppedRecordingIsRetained())
        }
        // A user can start fresh work while this actor is suspended. The old
        // attempt cannot authorize teardown of that newer recording/helper.
        if outcome == .completed(true), !isQuiescent || Self.hasReplacementRecording(operations, admitted: admittedSessionID) {
            return .completed(false)
        }
        return outcome
    }

    private static func hasReplacementRecording(_ operations: Operations, admitted id: UUID?) -> Bool {
        // A completed recording may release its identity. Only a different live
        // identity proves new work that this earlier attempt does not own.
        guard let current = operations.recordingSessionID() else { return false }
        return current != id
    }
}
