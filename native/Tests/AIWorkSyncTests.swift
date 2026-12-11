import Foundation
import Combine

@MainActor private final class AIWorkSyncReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main @MainActor
struct AIWorkSyncTests {
    private static func expect(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "AIWorkSyncTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func checkExportFolderLinks(in root: URL) async throws {
        let fm = FileManager.default
        let first = root.appendingPathComponent("Exports")
        let next = root.appendingPathComponent("Exports-other")
        for folder in [first, next] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let saved = first.appendingPathComponent("chosen.txt")
        let skipped = first.appendingPathComponent("private.txt")
        let outside = next.appendingPathComponent("other.txt")
        for url in [saved, skipped, outside] { try Data(url.lastPathComponent.utf8).write(to: url) }
        let alias = first.appendingPathComponent("other")
        try fm.createSymbolicLink(at: alias, withDestinationURL: next)
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"), repairArchiveOnOpen: false)
        let domain = "ai-export-links-fixture-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        let folders = sync.exportFolders
        try expect(!folders.isConnected(.chatgpt) && !folders.isConnected(.cursor), "Export folder links start empty")
        try folders.connect(first, to: .chatgpt)
        try folders.connect(next, to: .cursor)
        try expect(store.captures.isEmpty && sync.connection == nil,
                   "Linking folders does not import any files or connect Codex")
        let reopened = AIWorkSyncController(store: store, defaults: defaults)
        try expect(reopened.exportFolders.name(for: .chatgpt) == "Exports" && reopened.exportFolders.isConnected(.cursor),
                   "Each tool restores its own folder link after relaunch")
        let result = try await reopened.importExportFiles([saved, outside, alias.appendingPathComponent("other.txt")],
                                                         from: .chatgpt, project: "Client")
        try expect(result.saved == 1 && result.failures.count == 2 && store.captures.count == 1,
                   "Only the selected item in the linked folder imports, including with sibling names and aliases")
        guard let capture = store.captures.first, let retained = store.managedURL(for: capture) else {
            throw CocoaError(.fileReadUnknown)
        }
        let bytes = try Data(contentsOf: retained)
        try expect(bytes == Data("chosen.txt".utf8) && capture.projectName == "Client" && capture.aiWork == nil,
                   "Selected exports retain their exact bytes and destination as ordinary files")
        let again = try await reopened.importExportFiles([saved], from: .chatgpt, project: "Client")
        let previewDuplicate = try await reopened.exportWatch.importOnce(["chosen.txt"], from: .chatgpt, project: "Client")
        try expect(again.saved == 0 && again.alreadySaved == 1 && previewDuplicate == 0 && store.captures.count == 1,
                   "Native selection and folder preview share one durable receipt inside the same project")
        try reopened.exportFolders.connect(next, to: .chatgpt)
        let old = try await reopened.importExportFiles([saved], from: .chatgpt, project: nil)
        try expect(old.saved == 0 && old.failures.count == 1, "A changed folder no longer authorizes the former folder")
        try reopened.exportFolders.disconnect(.chatgpt)
        let restored = AIToolExportFolders(defaults: defaults)
        try expect(!restored.isConnected(.chatgpt) && restored.isConnected(.cursor), "Disconnect revokes only this tool")
        do {
            _ = try await reopened.importExportFiles([outside], from: .chatgpt, project: nil)
            throw CocoaError(.fileWriteUnknown)
        } catch CaptureStoreError.invalidOriginal { }
        try expect(store.captures.count == 1 && !reopened.isImportingSelectedWork,
                   "Disconnect preserves prior captures and a refused import releases the capture hold")

        try reopened.exportFolders.connect(first, to: .windsurf)
        var heldDuringSave = false
        reopened.onSelectedImport = { _ in
            heldDuringSave = reopened.isImportingSelectedWork
            try? reopened.exportFolders.disconnect(.windsurf)
        }
        let partial = try await reopened.importExportFiles([saved, skipped], from: .windsurf, project: "Client")
        try expect(heldDuringSave && partial.saved == 1 && partial.interruption != nil && store.captures.count == 2,
                   "Disconnect during a batch reports the completed copy and stops before the remaining selection")
        try expect(!reopened.isImportingSelectedWork, "Interrupted batches release the import hold")
        guard let extra = AIToolProvider.discoveredApp(bundleIdentifier: "org.fixture.writer", name: "Writer"),
              let other = AIToolProvider.discoveredApp(bundleIdentifier: "org.other.writer", name: "Writer"),
              let renamed = AIToolProvider.discoveredApp(bundleIdentifier: "org.fixture.writer", name: "Writer Studio") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try reopened.exportFolders.connect(first, to: extra)
        try reopened.exportFolders.connect(next, to: other)
        let remembered = AIToolExportFolders(defaults: defaults)
        try expect(Set(remembered.connectedProviders) == [.cursor, extra, other] &&
                   remembered.connectedProviders.filter { $0.title == "Writer" }.count == 2,
                   "Model-discovered folder links restore without rediscovery, including apps with identical names")
        try expect(remembered.isConnected(renamed) && remembered.name(for: renamed) == "Exports",
                   "An app rename preserves its existing user-selected folder by bundle ID")
        try remembered.disconnect(renamed)
        let remaining = AIToolExportFolders(defaults: defaults)
        try expect(!remaining.isConnected(extra) && remaining.name(for: other) == "Exports-other" &&
                   remaining.connectedProviders.contains(.cursor),
                   "A renamed app's disconnect preserves both the unrelated same-name app and known tools")
        let moved = root.appendingPathComponent("Previous folder")
        try fm.moveItem(at: next, to: moved)
        try fm.createDirectory(at: next, withIntermediateDirectories: false)
        try Data("replacement".utf8).write(to: outside)
        do {
            let chosen = try await reopened.exportFolders.withFolder(for: .cursor) {
                try Data(contentsOf: $0.appendingPathComponent("other.txt"))
            }
            try expect(chosen == Data("other.txt".utf8), "A restored link must never follow a replacement at the old path")
        } catch CaptureStoreError.invalidOriginal {
            // A stale bookmark may instead require the user to reconnect.
        }
    }

    private static func checkSetupDestination(in root: URL) throws {
        let suite = "DaBin.WorkflowRouting." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Design", forKey: "DaBin.aiWork.project.v1")
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        let projects = ["Design", "Editorial"]
        let setup = AIToolSetupSession()
        try expect(sync.manualImportProject == "Design", "Migrate the manual destination from an older installation")
        try expect(setup.destination(context: "Editorial", available: projects, global: sync.manualImportProject) == "Editorial", "Open in the active project")
        try expect(setup.destination(context: nil, unfiledOnly: true, available: projects, global: "Design") == nil, "Explicit Unfiled does not inherit a global destination")
        let hit = AIExportFolderSuggestion(provider: .chatgpt, folder: root.appendingPathComponent("ChatGPT Exports"))
        setup.selectedProvider = .codex
        setup.showFoundFolders([hit])
        try expect(setup.selectedProvider == .chatgpt && setup.foundFolders == [hit], "Find folders opens the matching tool for review")
        setup.showFoundFolders([])
        try expect(setup.selectedProvider == .chatgpt && setup.foundFolders.isEmpty, "Empty search clears old suggestions without moving the user")
        setup.choose(nil, in: "Editorial")
        try expect(setup.destination(context: "Editorial", available: projects, global: "Design") == nil, "Explicit Unfiled stays selected")
        try expect(setup.destination(context: "Design", available: projects, global: nil) == "Design", "An override never leaks into another active project")
        sync.manualImportProject = nil
        let reopened = AIWorkSyncController(store: store, defaults: defaults)
        try expect(reopened.manualImportProject == nil && reopened.selectedProject == "Design", "Manual Unfiled survives relaunch without redirecting automatic Codex")
        reopened.manualImportProject = "Editorial"
        reopened.remapDestination(from: "Editorial", to: "Brand")
        try expect(reopened.manualImportProject == "Brand" && reopened.selectedProject == "Design", "Renaming preserves independent destinations")
    }

    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("DaBin-AI-sync-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try checkSetupDestination(in: base.appendingPathComponent("Routing"))
        try await checkExportFolderLinks(in: base.appendingPathComponent("Export links"))
        let workspace = base.appendingPathComponent("Project O'Brien")
        let exports = base.appendingPathComponent("Activity")
        for folder in [workspace, exports] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        let suite = "DaBin.AIWorkSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: base.appendingPathComponent("Archive"))
        let sync = AIWorkSyncController(store: store, defaults: defaults)
        defer { sync.disconnect() }
        let since = ISO8601DateFormatter().date(from: "2026-11-10T00:00:00Z")!

        func write(_ id: String, _ workspace: String, _ timestamp: String, fileName: String? = nil,
                   reply: String? = nil) throws {
            var value: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": workspace,
                "threadID": "fixture", "threadTitle": "Proposal", "turnID": id, "prompt": "Prompt for " + id,
                "occurredAt": timestamp, "outputs": [["id": "file", "path": id + ".md", "operation": "created",
                    "contentBase64": Data(id.utf8).base64EncodedString()]]]
            if let reply { value["assistantReply"] = reply }
            try JSONSerialization.data(withJSONObject: value).write(
                to: exports.appendingPathComponent((fileName ?? id) + ".dabin-ai.json"), options: .atomic)
        }
        try write("old", path, "2026-11-09T23:00:00Z")
        let oldURL = exports.appendingPathComponent("old.dabin-ai.json")
        guard var exportedFields = try JSONSerialization.jsonObject(with: Data(contentsOf: oldURL)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        exportedFields["recoveredCompletionAfterCommentary"] = true
        let replayed = try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: exportedFields))
        try expect(!replayed.recoveredCompletionAfterCommentary,
                   "An export cannot mark a previously deleted file reference for recovery.")
        try write("other", base.path, "2026-11-11T00:00:00Z")
        try write("first", path, "2026-11-11T00:00:00Z")
        sync.start()
        try expect(sync.connection == nil && store.captures.isEmpty, "Capture must start disconnected.")
        sync.selectedProject = "Acme"
        try sync.connect(folder: exports, workspace: workspace, since: since)
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.map(\.aiWork?.turnID) == ["first"],
                   "Only the chosen workspace and selected period should import. \(sync.error ?? "")")
        try expect(store.captures.first?.projectName == "Acme", "Use the configured destination.")
        try expect(sync.providersPreviouslyUsed(in: "Acme") == [.codex] &&
                   sync.providersPreviouslyUsed(in: "Other project").isEmpty &&
                   sync.providersPreviouslyUsed(in: nil).isEmpty,
                   "Only verified AI work in the selected project can influence tool suggestions.")

        let firstID = store.captures.first?.id
        try write("first", path, "2026-11-11T00:00:00Z", reply: "The saved proposal is ready.")
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error == nil && store.captures.count == 1 && store.captures.first?.id == firstID
                   && store.captures.first?.aiWork?.assistantReply == "The saved proposal is ready.",
                   "Replacing the receipt in place should enrich the same card without reconnecting.")

        try write("watched", path, "2026-11-12T00:00:00Z")
        let deadline = Date().addingTimeInterval(8)
        while store.captures.count == 1 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try expect(store.captures.count == 2, "Atomic publication should import without a manual refresh.")
        await sync.waitForSync()
        sync.setPaused(true)
        try write("paused", path, "2026-11-13T00:00:00Z")
        sync.syncNow()
        await sync.waitForSync()
        try expect(store.captures.count == 2, "Pause prevents imports.")
        sync.stop()
        sync.start()
        await sync.waitForSync()
        try expect(sync.connection?.paused == true && store.captures.count == 2, "Pause survives relaunch.")
        sync.selectedProject = "Second project"
        sync.setPaused(false)
        await sync.waitForSync()
        let paused = store.captures.first { $0.aiWork?.turnID == "paused" }
        try expect(paused?.projectName == "Second project" && store.captures.count == 3, "Resume imports once.")
        try expect(store.captures.first { $0.aiWork?.turnID == "first" }?.projectName == "Acme", "Keep previous assignments.")
        guard let first = store.captures.first(where: { $0.aiWork?.turnID == "first" }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        _ = try store.remove(first)
        try write("first", path, "2026-11-11T00:00:00Z", fileName: "renamed")
        sync.stop()
        sync.start()
        await sync.waitForSync()
        try expect(store.captures.count == 2, "Replaying or renaming a receipt cannot resurrect deleted work.")

        let invalid = exports.appendingPathComponent("invalid.dabin-ai.json")
        try fm.createSymbolicLink(at: invalid, withDestinationURL: exports.appendingPathComponent("first.dabin-ai.json"))
        try write("valid", path, "2026-11-14T00:00:00Z")
        sync.syncNow()
        await sync.waitForSync()
        try expect(sync.error != nil && store.captures.count == 3, "Reject a linked input and import other valid turns.")
        try fm.removeItem(at: invalid)
        sync.disconnect()
        try write("after", path, "2026-11-15T00:00:00Z")
        sync.start()
        await sync.waitForSync()
        try expect(sync.connection == nil && store.captures.count == 3, "Disconnect revokes automatic import.")
        try await checkInterruptedImport(base: base, workspace: workspace, path: path)
        try await checkManualImportLifecycle(base: base)
        try await checkManualImportPreparation(base: base)
        if let fixture = ProcessInfo.processInfo.environment["DABIN_AI_WORK_TEST_EXPORT"] {
            try await checkCodexExport(URL(fileURLWithPath: fixture), archive: base.appendingPathComponent("CodexArchive"))
        }
        print("AI work sync checks passed.")
    }

    private static func checkInterruptedImport(base: URL, workspace: URL, path: String) async throws {
        for pause in [true, false] {
            let mode = pause ? "pause" : "project"
            let folder = base.appendingPathComponent("switch-" + mode)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let store = try CaptureStore(root: base.appendingPathComponent("store-" + mode))
            let sync = AIWorkSyncController(store: store)
            defer { sync.disconnect() }
            sync.selectedProject = "First"
            let contents: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": path,
                "threadID": "fixture", "threadTitle": "Switch", "turnID": "one", "prompt": "Draft it",
                "occurredAt": "2026-11-10T00:00:00Z", "outputs": [
                    ["id": "file", "operation": "created", "path": "draft.txt", "contentBase64": "dGVzdA=="]]]
            try JSONSerialization.data(withJSONObject: contents).write(to: folder.appendingPathComponent("one.dabin-ai.json"))
            var interrupted = false
            store.failureInjector = { point in
                guard point == .beforeCopy, !interrupted else { return }
                interrupted = true
                if pause { sync.setPaused(true); sync.setPaused(false) }
                else { sync.selectedProject = "Second" }
            }
            try sync.connect(folder: folder, workspace: workspace, since: nil)
            await sync.waitForSync()
            try expect(interrupted && store.captures.count == 1 && sync.error == nil,
                       "Recovery after a mid-import \(mode) change should finish automatically. \(sync.error ?? "")")
            try expect(store.captures.first?.projectName == (pause ? "First" : "Second"),
                       "A retried file must use the intended project.")
        }
    }

    /// Provider views call saveSelectedWork, not the folder watcher. Exercise
    /// the actual async original-copy path and the app-wide management/quit
    /// guard; a sheet-local spinner alone cannot protect a pending import.
    private static func checkManualImportLifecycle(base: URL) async throws {
        for provider in ["Figma Make", "Claude"] {
            for outcome in ["success", "failure", "cancel", "disconnect"] {
                let label = provider + "-" + outcome
                let archive = base.appendingPathComponent("manual-" + label)
                let suite = "DaBin.AIWorkManualLifecycle.\(UUID())"
                let defaults = UserDefaults(suiteName: suite)!
                defaults.set(false, forKey: PreviewService.linkPreviewPreference)
                defer { defaults.removePersistentDomain(forName: suite) }
                let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
                defer { store.cancelArchiveRepair() }
                let sync = AIWorkSyncController(store: store, defaults: defaults)
                defer { sync.stop() }
                sync.selectedProject = "Fictional Atlas"
                let previews = PreviewService(store: store, defaults: defaults)
                defer { previews.shutdown() }
                let state = AppState(store: store, previews: previews,
                    reminders: ReminderService(store: store, client: AIWorkSyncReminderClient()), aiWorkSync: sync)
                defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); state.autoCapture.shutdown() }
                let bytes = Data("Fictional \(label) exported original".utf8)
                let receipt = AIWorkReceipt(schemaVersion: 1, source: provider,
                    workspace: provider == "Claude" ? "/Claude" : "/Figma Make",
                    threadID: "ManualLifecycle", threadTitle: "Fictional imported work", parentThreadID: nil,
                    turnID: outcome, occurredAt: Date(timeIntervalSince1970: 1_790_000_000),
                    prompt: "Create the fictional delivered file",
                    outputs: [AIWorkReceipt.Output(id: "file", path: "deliverable.txt", operation: "saved", content: bytes)],
                    assistantReply: "The file is ready.")
                var busyAtCheckpoints: [Bool] = []
                var copied = false
                var importedIDs: [UUID] = []
                sync.onImport = { importedIDs.append(contentsOf: $0.map(\.id)) }
                var operation: Task<Void, Error>?
                store.failureInjector = { point in
                    if point == .beforeCopy || point == .beforeMetadataSave {
                        busyAtCheckpoints.append(state.isImporting)
                    }
                    if point == .afterCopy { copied = true }
                    guard point == .beforeCopy else { return }
                    switch outcome {
                    case "failure": throw NSError(domain: "AIWorkManualFixture", code: 7)
                    case "cancel": operation?.cancel()
                    // Codex folder ownership is separate from a file that the
                    // user has explicitly selected for Figma or Claude.
                    case "disconnect": sync.disconnect()
                    default: break
                    }
                }
                defer { store.failureInjector = nil }
                try expect(!state.isImporting, "\(label): idle provider does not block app termination")
                operation = Task { try await sync.saveSelectedWork(receipt, project: "Fictional Atlas") }
                var failure: Error?
                do { try await operation!.value } catch { failure = error }
                try expect(!busyAtCheckpoints.isEmpty && busyAtCheckpoints.allSatisfy { $0 },
                           "\(label): selected AI work must hold AppState's management and quit guard during file copying and commit")
                try expect(!state.isImporting, "\(label): provider success, failure or cancellation releases its busy hold")
                if outcome == "disconnect" {
                    try expect(sync.selectedProject == nil,
                               "Disconnect clears the legacy picker while the accepted manual destination remains frozen")
                }
                if outcome == "success" || outcome == "disconnect" {
                    guard let capture = store.captures.first, let original = store.managedURL(for: capture) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    let originalBytes = try Data(contentsOf: original)
                    try expect(failure == nil && copied && store.captures.count == 1 && importedIDs == [capture.id]
                        && capture.projectName == "Fictional Atlas" && originalBytes == bytes,
                        "\(label): the guarded provider saves one exact original and reports it once")
                    let reopened = try CaptureStore(root: archive, repairArchiveOnOpen: false)
                    defer { reopened.cancelArchiveRepair() }
                    try expect(reopened.captures.map(\.id) == [capture.id], "\(label): the provider save survives reopening")
                } else {
                    try expect(failure != nil && store.captures.isEmpty && importedIDs.isEmpty,
                               "\(label): failed or revoked provider work cannot publish a late capture")
                    let journals = try FileManager.default.contentsOfDirectory(atPath: archive.appendingPathComponent("Imports").path)
                    try expect(journals.isEmpty, "\(label): rollback retires the owned import journal")
                    let reopened = try CaptureStore(root: archive, repairArchiveOnOpen: false)
                    defer { reopened.cancelArchiveRepair() }
                    try expect(reopened.captures.isEmpty, "\(label): reopening cannot resurrect a cancelled provider import")
                }
            }
        }
    }

    /// The provider's whole Submit action owns a hold, including file preparation
    /// before its first receipt and the gaps between selected Claude exchanges.
    private static func checkManualImportPreparation(base: URL) async throws {
        for outcome in ["success", "preparation-failure", "cancel"] {
            let archive = base.appendingPathComponent("manual-preparation-" + outcome)
            let suite = "DaBin.AIWorkPreparation.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
            defer { store.cancelArchiveRepair() }
            let sync = AIWorkSyncController(store: store, defaults: defaults)
            defer { sync.stop() }
            let previews = PreviewService(store: store, defaults: defaults)
            defer { previews.shutdown() }
            let state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: AIWorkSyncReminderClient()), aiWorkSync: sync)
            defer { state.focusSessions.shutdown(); state.shutdownNotificationPresentation(); state.autoCapture.shutdown() }
            try state.workspace.createProject(name: "Fictional Atlas", colorHex: "665588")
            let file = base.appendingPathComponent("selected-" + outcome + ".txt")
            try Data("Fictional selected export".utf8).write(to: file)
            let draft = FigmaMakeImport(link: "https://www.figma.com/make/ManualLifecycle/Fixture",
                prompt: "Create the selected export", file: file)
            var stateNotifications = 0
            let observation = state.objectWillChange.sink { stateNotifications += 1 }
            defer { observation.cancel() }
            var operation: Task<Void, Error>?
            operation = Task {
                try await sync.withSelectedWorkImport {
                    try expect(state.isImporting && sync.isImportingSelectedWork,
                               "Provider preparation holds the app guard before any receipt exists")
                    var managementRejected = false
                    do { _ = try await state.manageProject(name: "Fictional Atlas", action: .rename("Too early")) }
                    catch { managementRejected = true }
                    try expect(managementRejected && !state.allProjectNames.contains("Too early"),
                               "Project management cannot move a provider destination during preparation")
                    await Task.yield()
                    if outcome == "preparation-failure" { throw NSError(domain: "AIWorkPreparationFixture", code: 1) }
                    if outcome == "cancel" { operation?.cancel() }
                    try Task.checkCancellation()
                    let receipt = try await Task.detached(priority: .utility) { try draft.receipt() }.value
                    try await sync.saveSelectedWork(receipt, project: "Fictional Atlas")
                    await Task.yield()
                    try expect(store.captures.count == 1 && state.isImporting && sync.isImportingSelectedWork,
                               "Completing a nested receipt cannot release the selected batch during its next-file gap")
                    sync.disconnect()
                    try expect(state.isImporting, "Disconnecting the Codex watcher cannot release the provider batch")
                    var next = receipt
                    next.turnID = "second-exchange"
                    try await sync.saveSelectedWork(next, project: "Fictional Atlas")
                }
            }
            var failure: Error?
            do { try await operation!.value } catch { failure = error }
            try expect(!state.isImporting && !sync.isImportingSelectedWork && stateNotifications >= 2,
                       "Provider completion, preparation failure and cancellation notify and release the app-wide guard")
            try expect(outcome == "success" ? failure == nil && store.captures.count == 2
                       : failure != nil && store.captures.isEmpty,
                       "Preparation failures and cancellation leave no phantom cards; a successful batch retains both receipts")
        }
    }

    // The companion Python fixture uses the installed Codex executable with an isolated
    // history. An explicitly supplied export lets QA exercise both sides in one run.
    private static func checkCodexExport(_ fixture: URL, archive: URL) async throws {
        let store = try CaptureStore(root: archive)
        let sync = AIWorkSyncController(store: store)
        defer { sync.disconnect() }
        let folder = fixture.appendingPathComponent("receipts")
        let workspace = fixture.appendingPathComponent("workspace")
        try sync.connect(folder: folder, workspace: workspace, since: nil)
        await sync.waitForSync()
        try expect(sync.error == nil && !store.captures.isEmpty, "Codex output must reach ordinary saved captures. \(sync.error ?? sync.status)")
        var versions = 0
        for name in try AIWorkExportFolder.entries(in: folder) {
            let receipt = try AIWorkExportFolder.receipt(named: name, in: folder)
            for output in receipt.outputs {
                let key = receipt.provenance(for: output).captureID
                guard let capture = store.currentCapture(id: key) else { throw CocoaError(.fileReadCorruptFile) }
                try expect(capture.aiWork?.prompt == receipt.prompt && capture.capturedAt == receipt.occurredAt,
                           "The source prompt and time must reach the matching saved version.")
                if let expected = output.contentBase64 {
                    guard let original = store.managedURL(for: capture) else { throw CocoaError(.fileNoSuchFile) }
                    let bytes = try Data(contentsOf: original)
                    try expect(bytes == expected, "The saved historical version must match the Codex file change.")
                    versions += 1
                } else {
                    try expect(store.managedURL(for: capture) == nil, "Unproven historical bytes stay unavailable.")
                }
            }
        }
        try expect(versions > 0, "The real exporter test must exercise a recoverable file version.")
        print("Passed Codex CLI export to native folder watcher, archive, timestamp, prompt and file contents.")
    }

}
