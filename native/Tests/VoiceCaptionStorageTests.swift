import Foundation

/// Exercises archived voice metadata through real store transactions. Fixture
/// bytes are intentionally opaque: codec/mixing and playback have their own
/// AVFoundation suites; this suite never opens audio devices or user data.
@main @MainActor
struct VoiceCaptionStorageTests {
    private static var checks = 0
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw NSError(domain: "VoiceCaptionStorageTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func rejected(_ body: () throws -> Void, _ message: String) throws {
        do { try body() } catch { checks += 1; return }
        try expect(false, message)
    }
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinVoiceStorage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Fictional-audio.m4a")
        let audio = Data("Synthetic immutable audio payload for metadata transactions".utf8)
        try audio.write(to: source)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let stamp = ISO8601DateFormatter().date(from: "2026-11-08T23:59:55Z")!
        let zone = TimeZone(secondsFromGMT: 0)!
        var metadata = VoiceCaptionMetadata(duration: 20, sources: [.macAudio, .microphone])
        var capture = try await store.importVoiceCaption(source, metadata: metadata, title: "Fictional design review",
            at: stamp, timeZone: zone, projectName: "Sample client")
        try expect(capture.voiceMetadata == metadata && capture.kind == .file, "Voice metadata attaches to a retained file original")
        try expect(capture.capturedAt == stamp && capture.captureDay == "2026-11-08", "Meeting remains on its start date across midnight")
        try expect(CaptureSnapshot(capture).schemaVersion == 12, "Voice payload uses schema 12")
        let legacy = try store.capture(text: "Existing ordinary caption")[0]
        try expect(CaptureSnapshot(legacy).schemaVersion == 11 && legacy.voiceMetadata == nil, "Ordinary captions keep schema 11 and need no migration")
        let legacyJSON = try JSONEncoder().encode(CaptureSnapshot(legacy))
        let legacySnapshot = try JSONDecoder().decode(CaptureSnapshot.self, from: legacyJSON)
        try expect(Capture(snapshot: legacySnapshot).voiceMetadata == nil, "Payload without voice metadata remains readable")
        let importedURL = store.managedURL(for: capture)!
        try expect(try Data(contentsOf: importedURL) == audio, "Import preserves original bytes")
        let previews = PreviewService(store: store)
        let savedPreviewState = capture.previewState
        let savedPreviewError = capture.previewError
        let savedPreviewDate = capture.updatedAt
        try expect(!previews.needsPreview(for: capture), "Voice cards do not request disposable Quick Look thumbnails")
        previews.process([capture])
        try await Task.sleep(for: .milliseconds(150))
        try expect(capture.previewState == savedPreviewState && capture.previewError == savedPreviewError
            && capture.updatedAt == savedPreviewDate && capture.thumbnailRelativePath == nil,
            "Startup preview processing leaves the authored voice preview and archive metadata unchanged")
        previews.shutdown()
        let duplicate = try await store.importVoiceCaption(source, metadata: metadata, title: "Duplicate recovery",
            at: stamp, timeZone: zone, projectName: "Sample client")
        try expect(duplicate === capture && store.captures.count == 2, "Recovery of one receipt is idempotent")
        metadata.transcript = "The launch budget is ready. Please review the blue design."
        metadata.transcriptState = .ready
        metadata.diarizationPerformed = true
        metadata.segments = [VoiceTranscriptSegment(startTime: 0, endTime: 8, speaker: "Speaker 1", text: "The launch budget is ready."),
            VoiceTranscriptSegment(startTime: 9, endTime: 16, speaker: "Speaker 2", text: "Please review the blue design.")]
        try store.updateVoiceMetadata(metadata, for: capture)
        try expect(capture.indexedText.contains("launch budget") && capture.voiceMetadata?.speakers.count == 2, "Transcript populates the normal search index with anonymous speakers")
        try expect(metadata.speakerSummary == "2 speakers detected", "Speaker summary uses actual distinct labels")
        let workspace = WorkspaceStore(root: store.root)
        try expect(ExplorerQuery.items(store.captures, workspace: workspace, project: nil,
            filter: .all, pinnedOnly: false, query: "launch budget").map(\.id) == [capture.id],
            "Normal project/global query finds the transcript without a separate voice index")
        let saved = capture.voiceMetadata
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        var changed = metadata; changed.transcript = "Failed update must not leak"
        try rejected({ try store.updateVoiceMetadata(changed, for: capture) }, "Failed metadata write must throw")
        try expect(capture.voiceMetadata == saved && capture.indexedText == metadata.transcript, "Failed transcript update rolls back metadata and search text")
        store.failureInjector = nil
        try store.convertToTask(capture)
        try expect(capture.isTask && capture.voiceMetadata == metadata, "Task conversion keeps recording, timestamp and transcript")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == audio, "Task conversion does not rewrite audio")
        try store.moveToTrash(capture)
        try expect(store.trashedCaptures.first(where: { $0.id == capture.id })?.voiceMetadata == metadata, "Recently Deleted retains voice metadata")
        capture = store.trashedCaptures.first { $0.id == capture.id }!
        try store.restoreFromTrash(capture)
        capture = store.captures.first { $0.id == capture.id }!
        try expect(capture.voiceMetadata == metadata && capture.isTask, "Restore retains voice task")
        _ = try store.manageProject(name: "Sample client", action: .rename("Renamed client"), workspace: workspace)
        try expect(capture.projectName == "Renamed client" && capture.voiceMetadata == metadata,
            "Project rename preserves the transcript and meeting identity")
        _ = try store.manageCards(captureIDs: [capture.id], notes: [], action: .archive, workspace: workspace)
        try expect(ExplorerQuery.items(store.captures, workspace: workspace, project: nil,
            filter: .all, pinnedOnly: false, query: "launch budget").isEmpty,
            "Archiving a voice task removes it from active transcript search")
        _ = try store.manageCards(captureIDs: [capture.id], notes: [], action: .restore, workspace: workspace)
        try expect(capture.voiceMetadata == metadata, "Unarchiving voice retains exact saved metadata")
        let reloaded = try CaptureStore(root: store.root)
        let reopened = reloaded.captures.first { $0.id == capture.id }!
        try expect(reopened.voiceMetadata == metadata && reopened.indexedText == metadata.transcript, "Transcript and speakers survive app restart")
        let backup = root.appendingPathComponent("Voice.dabinbackup")
        try store.exportBackup(to: backup)
        let restored = try CaptureStore(root: root.appendingPathComponent("Restored"))
        _ = try restored.restoreBackup(from: backup)
        let restoredVoice = restored.captures.first { $0.id == capture.id }!
        try expect(restoredVoice.voiceMetadata == metadata, "Backup/restore retains voice schema and speaker segments")
        try expect(try Data(contentsOf: restored.managedURL(for: restoredVoice)!) == audio, "Backup/restore retains exact audio bytes")
        var invalid = metadata; invalid.duration = .nan
        try expect(!invalid.isValid, "Nonfinite duration is rejected")
        invalid = metadata; invalid.sources = [.macAudio, .macAudio]
        try expect(!invalid.isValid, "Duplicate input sources are rejected")
        invalid = metadata; invalid.segments += invalid.segments
        try expect(!invalid.isValid, "Duplicate segment identity cannot destabilize the transcript list")
        invalid = metadata; invalid.segments = [VoiceTranscriptSegment(startTime: 2, endTime: 30, text: "Outside audio")]
        try expect(!invalid.isValid, "Out-of-range timestamps are rejected")
        try expect(VoiceCaptionMetadata.clock(.nan) == "0:00" && VoiceCaptionMetadata.clock(3661) == "1:01:01", "Duration formatting stays bounded")
        try pendingReceipts(root: root)
        try boundedPendingReceipts(root: root)
        try boundedPendingReceiptWrite(root: root)
        print("PASS: \(checks) voice storage, task, backup, rollback, schema and recovery checks")
    }

    private static func boundedPendingReceiptWrite(root: URL) throws {
        let pending = VoicePendingArchive(archiveRoot: root.appendingPathComponent("Pending-write-boundary"))
        var receipt = try pending.create(title: "Retain this recovery receipt", project: nil, parentTaskID: nil, includeMicrophone: false)
        let destination = pending.directory(for: receipt.id).appendingPathComponent("Destination.json")
        let before = try Data(contentsOf: destination)
        receipt.title = "a" + String(repeating: "\u{0301}", count: VoicePendingArchive.maximumReceiptBytes)
        try expect(receipt.title.count <= 500, "The oversized voice fixture stays within the existing title-character limit")
        var refused = false
        do { try pending.save(receipt) }
        catch { refused = error.localizedDescription.contains("32 KiB") }
        try expect(refused && (try Data(contentsOf: destination)) == before,
            "An oversized encoded recording receipt preserves the previously readable recovery details")
    }

    private static func boundedPendingReceipts(root: URL) throws {
        for hasAudio in [false, true] {
            for mode in ["exact", "over", "sparse"] {
                let pending = VoicePendingArchive(archiveRoot: root.appendingPathComponent("Pending-boundary-\(hasAudio)-" + mode))
                let receipt = try pending.create(title: "Bounded recovery", project: nil, parentTaskID: nil, includeMicrophone: false)
                let folder = pending.directory(for: receipt.id)
                if hasAudio {
                    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Voice-" + UUID().uuidString), withIntermediateDirectories: false)
                }
                let url = folder.appendingPathComponent("Destination.json")
                let encoded = try Data(contentsOf: url)
                if mode == "sparse" {
                    let handle = try FileHandle(forWritingTo: url)
                    try handle.truncate(atOffset: UInt64(VoicePendingArchive.maximumReceiptBytes * 16 + 1))
                    try handle.close()
                } else {
                    var padded = encoded
                    padded.append(Data(repeating: 0x20, count: VoicePendingArchive.maximumReceiptBytes + (mode == "over" ? 1 : 0) - encoded.count))
                    try padded.write(to: url)
                }
                let before = try FileManager.default.attributesOfItem(atPath: url.path)
                if hasAudio {
                    try expect(try pending.discover().map(\.id) == (mode == "exact" ? [receipt.id] : []),
                        "\(mode) pending metadata preserves the existing recovery admission boundary")
                } else {
                    var removed = false
                    do { removed = try pending.removeEmptySetup(receipt) }
                    catch LocalMetadataReader.ReadError.tooLarge {}
                    try expect(removed == (mode == "exact"),
                        "Only admitted exact-limit metadata authorizes removing an empty recording setup")
                }
                if mode != "exact" || hasAudio {
                    let after = try FileManager.default.attributesOfItem(atPath: url.path)
                    let handle = try FileHandle(forReadingFrom: url)
                    let prefix = try handle.read(upToCount: encoded.count)
                    try handle.close()
                    try expect(before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber
                        && before[.size] as? NSNumber == after[.size] as? NSNumber && prefix == encoded,
                        "\(mode) pending metadata and recoverable audio remain unchanged after inspection")
                }
            }
        }
    }

    private static func pendingReceipts(root: URL) throws {
        let pending = VoicePendingArchive(archiveRoot: root.appendingPathComponent("PendingArchive"))
        let receipt = try pending.create(title: "Fictional meeting", project: "Sample", parentTaskID: nil, includeMicrophone: true)
        try expect(try pending.discover().isEmpty, "A setup with no audio is not falsely offered as recoverable")
        let folder = pending.directory(for: receipt.id).appendingPathComponent("Voice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try expect(try pending.discover().map(\.id) == [receipt.id], "One owned child can be recovered after a receipt update was interrupted")
        try pending.removeCommitted(receipt)
        try expect(FileManager.default.fileExists(atPath: folder.path), "Uncommitted recording cannot be removed")
        var saved = receipt; saved.savedCaptureID = UUID()
        try pending.save(saved)
        try pending.removeCommitted(saved)
        try expect(!FileManager.default.fileExists(atPath: folder.path), "Only a committed recording's temporary files are removed")
        try expect(try pending.audioDirectory(for: saved) == nil, "Read-only recovery lookup does not recreate deleted folders")
        try expect(!FileManager.default.fileExists(atPath: pending.directory(for: receipt.id).path), "Recovery lookup stays read-only")
    }
}
