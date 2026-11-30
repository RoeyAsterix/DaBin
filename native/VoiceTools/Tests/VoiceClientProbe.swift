import Foundation

@main struct VoiceClientProbe {
    static func temporaryJobs() throws -> Set<String> {
        let temporary = FileManager.default.temporaryDirectory
        let names = try FileManager.default.contentsOfDirectory(atPath: temporary.path)
        return Set(names.filter { $0.hasPrefix("DaBinVoiceJob-") })
    }

    static func main() async throws {
        let helper = URL(fileURLWithPath: CommandLine.arguments[1])
        let models = URL(fileURLWithPath: CommandLine.arguments[2])
        let audio = URL(fileURLWithPath: CommandLine.arguments[3])
        let output = URL(fileURLWithPath: CommandLine.arguments[4])
        let service = VoiceTranscriptionService(helperURL: helper)
        let existingJobs = try temporaryJobs()
        let missing = output.appendingPathComponent("missing-models")
        let ready = await service.availability(modelsAt: models)
        precondition(ready.speechModelsReady && ready.speakerModelsReady)
        let absent = await service.availability(modelsAt: missing)
        precondition(!absent.speechModelsReady && !FileManager.default.fileExists(atPath: missing.path))
        var missingRejected = false
        do { _ = try await service.transcribe(audioURL: audio, modelsAt: missing, detectSpeakers: true) }
        catch let error as VoiceTranscriptionFailure { missingRejected = error.code == "speech_models_missing" }
        precondition(missingRejected)
        let original = try Data(contentsOf: audio)
        let operation = Task { try await service.transcribe(audioURL: audio, modelsAt: models, detectSpeakers: true) }
        try await Task.sleep(for: .milliseconds(200))
        let started = Date(); await service.cancel()
        var cancelled = false
        do { _ = try await operation.value } catch is CancellationError { cancelled = true }
        let elapsed = Date().timeIntervalSince(started)
        precondition(cancelled && elapsed < 8)
        let preserved = try Data(contentsOf: audio)
        precondition(preserved == original)
        let leftovers = try temporaryJobs().subtracting(existingJobs)
        precondition(leftovers.isEmpty)
        let after = await service.availability(modelsAt: models)
        precondition(after.speechModelsReady && after.speakerModelsReady)
        let receipt: [String: Any] = ["passed": true, "missingModelsRejectedWithoutDownload": missingRejected,
            "cancelled": cancelled, "cancellationSeconds": elapsed, "temporaryJobDirectories": leftovers.sorted(),
            "recordingPreserved": true, "serviceUsableAfterCancellation": true]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("client-probe-report.json"))
        print("PASS: local client status, missing models, cancellation, source preservation and temporary cleanup")
    }
}
