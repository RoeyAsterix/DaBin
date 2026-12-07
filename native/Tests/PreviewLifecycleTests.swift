import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private final class RequestProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var stops = 0
    private var callback: (@Sendable (String) -> Void)?
    let gate: DispatchSemaphore?
    let callbackDuringStop: Bool
    init(blockStart: Bool = false, callbackDuringStop: Bool = false) {
        gate = blockStart ? DispatchSemaphore(value: 0) : nil
        self.callbackDuringStop = callbackDuringStop
    }
    var counts: (started: Int, stopped: Int) {
        lock.lock(); defer { lock.unlock() }; return (starts, stops)
    }
    func start(_ callback: @escaping @Sendable (String) -> Void) -> @Sendable () -> Void {
        lock.lock(); starts += 1; self.callback = callback; lock.unlock()
        gate?.wait()
        return { [self] in
            lock.lock(); stops += 1; let callback = self.callback; lock.unlock()
            if callbackDuringStop { callback?("provider cancellation callback") }
        }
    }
    func finish(_ value: String) {
        lock.lock(); let callback = self.callback; lock.unlock(); callback?(value)
    }
}

@MainActor private final class ShutdownWriter {
    private var holds: [CheckedContinuation<Void, Never>] = []
    var started: [UUID] = []
    var completed: [UUID] = []
    func write(_ data: Data, root: URL, id: UUID) async -> String? {
        started.append(id)
        await withCheckedContinuation { holds.append($0) }
        let result = await PreviewService.writeThumbnail(data, root: root, id: id)
        completed.append(id)
        return result
    }
    func release() { let pending = holds; holds.removeAll(); pending.forEach { $0.resume() } }
}

@main @MainActor struct PreviewLifecycleTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "PreviewLifecycleTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try expect(condition(), "Asynchronous fixture completed without timing out")
    }
    private static func request(_ probe: RequestProbe, timeout: TimeInterval = 2) async -> String {
        await PreviewRequest.perform(timeout: timeout, timeoutValue: "timeout", cancelledValue: "cancelled") { probe.start($0) }
    }

    static func main() async throws {
        try await bridgeChecks()
        try await directoryChecks()
        try await shutdownChecks()
        try await failedPreviewSaveChecks()
        try await convertedTaskTitleChecks()
        try receiptConsentChecks()
        try currentMembershipChecks()
        try await unavailableOriginalChecks()
        try await htmlPreviewChecks()
        print("PASS: \(checks) preview cancellation/shutdown checks; isolated callbacks, preferences and archive only")
    }

    private static func htmlPreviewChecks() async throws {
        for name in ["page.html", "PAGE.HTML", "page.HtM", "page.xhtml", "nested/page.XHTML"] {
            try expect(SavedFilePreviewPolicy.isHTML(filename: name), "Every HTML extension uses file details: \(name)")
        }
        let nonHTMLNames: [String?] = [nil, "", "page.html.txt", "photo.png", "report.pdf"]
        for name in nonHTMLNames {
            try expect(!SavedFilePreviewPolicy.isHTML(filename: name), "Supported non-HTML previews remain eligible")
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinHTMLPreview-" + UUID().uuidString)
        let suite = "DaBinHTMLPreview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? files.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let service = PreviewService(store: store, defaults: defaults)
        defer { service.shutdown() }
        let bytes = Data("<!doctype html><html><body><h1>Saved client page</h1></body></html>".utf8)
        let capture = try await store.importData(bytes, filename: "Client page.HTML")
        guard let original = store.managedURL(for: capture),
              let stale = await PreviewService.writeThumbnail(png(), root: root, id: capture.id) else {
            throw CocoaError(.fileNoSuchFile)
        }
        capture.thumbnailRelativePath = stale
        capture.previewState = "ready"
        capture.previewError = nil
        try store.save(captures: [capture])
        try expect(service.needsPreview(for: capture), "A stale HTML system thumbnail is retired once")
        service.process([capture])
        try expect(capture.thumbnailRelativePath == nil && capture.previewState == "unavailable"
            && capture.previewError == SavedFilePreviewPolicy.htmlPreviewExplanation,
            "An HTML thumbnail is cleared synchronously without scheduling another system preview")
        try expect((try Data(contentsOf: original)) == bytes, "HTML preview cleanup preserves the saved original")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let snapshot = try encoder.encode(CaptureSnapshot(capture))
        var changes = 0
        let observation = capture.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        service.process([capture])
        service.process([capture])
        try await Task.sleep(for: .milliseconds(50))
        try expect(!service.needsPreview(for: capture) && changes == 0
            && (try encoder.encode(CaptureSnapshot(capture))) == snapshot,
            "Repeated HTML preview requests are terminal and never rewrite or queue work")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let fresh = PreviewService(store: reopened, defaults: defaults)
        defer { fresh.shutdown() }
        guard let restored = reopened.currentCapture(id: capture.id) else { throw CocoaError(.fileNoSuchFile) }
        try expect(!fresh.needsPreview(for: restored)
            && (try encoder.encode(CaptureSnapshot(restored))) == snapshot,
            "Reopening the archive keeps the HTML fallback and does not restore its obsolete thumbnail")
        let newHTML = try await store.importData(bytes, filename: "New page.xhtml")
        service.process([newHTML])
        try expect(newHTML.previewState == "unavailable" && newHTML.thumbnailRelativePath == nil
            && !service.needsPreview(for: newHTML), "New HTML captures skip Quick Look entirely")
    }

    private static func unavailableOriginalChecks() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewMissingOriginal-" + UUID().uuidString)
        let suite = "DaBinPreviewMissingOriginal." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let records = (0..<1_219).map { index in
            let work = AIWorkMetadata(source: "Codex", workspace: "/fictional/project", threadID: "thread-\(index % 3)",
                threadTitle: "Fictional handoff", parentThreadID: nil, turnID: "turn-\(index)", occurredAt: Date(),
                prompt: "Prepare the field journal cover.", outputID: "output-\(index)",
                path: "Deliverables/file-\(index).swift", operation: "referenced")
            let record = Capture(id: work.captureID, capturedAt: work.occurredAt, kind: .file,
                originalFilename: "file-\(index).swift", title: "file-\(index).swift",
                receipt: .init(origin: .aiWork, automaticActionID: nil, sourceApplicationName: nil,
                               sourceApplicationBundleIdentifier: nil), aiWork: work)
            record.previewState = "unavailable"
            record.previewError = "The exact original was not retained."
            return record
        }
        try CaptureRepository(root: root).save(records)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let service = PreviewService(store: store, defaults: defaults)
        defer { service.shutdown() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let snapshots = try encoder.encode(store.captures.map(CaptureSnapshot.init))
        var changes = 0
        let observations = store.captures.map { $0.objectWillChange.sink { changes += 1 } }
        defer { observations.forEach { $0.cancel() } }
        try expect(store.captures.allSatisfy { !service.needsPreview(for: $0) },
            "Missing AI originals are terminal preview results, without scheduling an impossible render")
        service.process(store.captures)
        try await Task.sleep(for: .milliseconds(50))
        let after = try encoder.encode(store.captures.map(CaptureSnapshot.init))
        try expect(changes == 0 && after == snapshots,
            "Processing1219 unavailable references causes zero model changes and preserves all exact metadata")
        let export = store.archiveURL(for: store.captures[0])
        try expect(export != nil && !files.fileExists(atPath: export!.path),
            "Skipped previews do not create derived archive exports")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let fresh = PreviewService(store: reopened, defaults: defaults)
        defer { fresh.shutdown() }
        let afterReopen = try encoder.encode(reopened.captures.map(CaptureSnapshot.init))
        try expect(afterReopen == snapshots &&
            reopened.captures.allSatisfy { !fresh.needsPreview(for: $0) },
            "A new archive owner keeps the same terminal preview results without rewriting them")

        let image = try await store.importData(png(), filename: "Restorable image.png")
        guard let original = store.managedURL(for: image) else { throw CocoaError(.fileNoSuchFile) }
        let bytes = try Data(contentsOf: original)
        image.previewState = "unavailable"
        image.previewError = "The saved original is unavailable."
        try store.save(captures: [image])
        try files.removeItem(at: original)
        try expect(!service.needsPreview(for: image), "A temporarily missing managed original also stays terminal")
        try bytes.write(to: original, options: .atomic)
        try expect(service.needsPreview(for: image), "Restoring the same managed original makes preview retry available immediately")
        service.process([image])
        try await waitUntil { image.previewState == "ready" }
        try expect(image.previewState == "ready" && (try Data(contentsOf: original)) == bytes,
            "The ordinary preview entry point renders a restored image and preserves its exact bytes")
    }

    private static func currentMembershipChecks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewMembership-" + UUID().uuidString)
        let suite = "DaBinPreviewMembership." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? files.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let original = try store.capture(text: "Fictional ready textual preview")[0]
        let service = PreviewService(store: store, defaults: defaults)
        defer { service.shutdown() }
        try expect(store.currentCapture(id: original.id) === original, "Prime current lookup for preview admission")
        let stale = Capture(snapshot: CaptureSnapshot(original))
        stale.previewState = "idle"
        service.process([stale])
        try expect(stale.previewState == "idle" && original.previewState == "ready",
            "Preview admission rejects a same-UUID object that is not the current model")
        original.previewError = "Fictional prior preview error"
        service.process([original])
        try expect(original.previewState == "ready" && original.previewError == nil,
            "Ready textual fast path still repairs a prior preview error")
        try store.moveToTrash(original)
        original.previewState = "idle"
        service.process([original])
        try expect(original.previewState == "idle" && store.currentCapture(id: original.id) == nil,
            "Preview admission cannot mutate a removed model through a previously warm lookup")
        let trash = store.trashedCaptures.first { $0.id == original.id }!
        try store.restoreFromTrash(trash)
        let restored = store.captures.first { $0.id == original.id }!
        restored.previewState = "idle"
        try expect(store.currentCapture(id: original.id) === restored, "Rebuilt preview lookup owns the restored model")
        service.process([original, stale, restored])
        try expect(restored.previewState == "ready" && original.previewState == "idle" && stale.previewState == "idle",
            "Only the restored current object receives preview state; retired references stay unchanged")
    }

    private static func receiptConsentChecks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewConsent-\(UUID())")
        let suite = "DaBin.PreviewConsent.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? files.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = try CaptureRepository(root: root)
        for origin in ["futureAutomaticSource", "", "MANUAL"] {
            // No URL is supplied, so even a broken eligibility check cannot
            // send this regression fixture to a website.
            let capture = Capture(kind: .link, title: "Fictional unknown-source link")
            var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CaptureSnapshot(capture))) as! [String: Any]
            payload["captureOriginRaw"] = origin
            let snapshot = try JSONDecoder().decode(CaptureSnapshot.self, from: JSONSerialization.data(withJSONObject: payload))
            var rejected = false
            do { try repository.saveSnapshots([snapshot]) } catch { rejected = true }
            try expect(rejected && (try repository.load()).isEmpty,
                       "Unknown explicit origins are rejected by persistence before website work")
        }
        let automatic = Capture(kind: .link, title: "Fictional automatic link",
                                receipt: .automatic(.automaticClipboard))
        try repository.save([automatic])
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        try expect(!previews.enabled, "Fresh preferences keep website access off")
        previews.enabled = true
        previews.process(store.captures)
        try expect(store.captures.allSatisfy { $0.previewState == "unavailable" },
                   "Automatic receipts stay unavailable without starting a preview worker, even after opt-in")
        try expect(store.captures.allSatisfy { !$0.permitsWebsitePreview },
                   "Restored automatic receipts cannot gain manual website permission")
        previews.shutdown()
    }

    private static func failedPreviewSaveChecks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinFailedPreview-" + UUID().uuidString)
        let suite = "DaBin.FailedPreview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let capture = try store.capture(text: "https://example.invalid/fictional-site")[0]
        let previews = PreviewService(store: store, defaults: defaults, linkPreviewLoader: { _ in
            PreviewResult(title: "Fetched title", description: "Fetched description", png: png(), state: "ready", error: nil)
        })
        defer { previews.shutdown() }
        let validDate = capture.updatedAt
        let originalTitle = capture.title
        // Reject the next metadata transaction at the same repository validation
        // used for corrupt input, without changing the actual saved capture.
        capture.updatedAt = Date(timeIntervalSinceReferenceDate: .infinity)
        previews.process([capture])
        try expect(capture.previewState == "idle" && store.error?.contains("preview") == true,
            "An admission write failure restores the live preview state and reports the error")
        capture.updatedAt = validDate
        let probe = RequestProbe()
        let held = PreviewService(store: store, defaults: defaults, linkPreviewLoader: { _ in
            let title = await request(probe)
            return PreviewResult(title: title, description: "Fetched description", png: png(), state: "ready", error: nil)
        })
        defer { held.shutdown() }
        held.process([capture])
        try await waitUntil { probe.counts.started == 1 }
        let persisted = try CaptureRepository(root: root).load().first { $0.id == capture.id }!
        capture.updatedAt = Date(timeIntervalSinceReferenceDate: .infinity)
        store.error = nil
        probe.finish("Fetched title")
        try await waitUntil { store.error?.contains("preview") == true }
        try expect(capture.title == originalTitle && capture.previewState == persisted.previewState
            && capture.previewError == persisted.previewError && capture.previewDescription == persisted.previewDescription
            && capture.thumbnailRelativePath == persisted.thumbnailRelativePath,
            "Failed preview completion restores the title, thumbnail and all displayed metadata")
        capture.updatedAt = validDate
        previews.process([capture])
        try await waitUntil { capture.previewState == "ready" }
        let saved = try CaptureRepository(root: root).load().first { $0.id == capture.id }!
        try expect(saved.title == "Fetched title" && saved.previewDescription == "Fetched description"
            && saved.thumbnailRelativePath == capture.thumbnailRelativePath && saved.previewState == "ready",
            "A later retry saves the complete preview and retains the original link")
    }

    private static func convertedTaskTitleChecks() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewTaskTitles-\(UUID())")
        let suite = "DaBin.PreviewTaskTitles.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? files.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PreviewService.linkPreviewPreference)
        for scenario in ["converted-default", "converted-edited", "ordinary-link", "renamed-caption"] {
            let store = try CaptureStore(root: root.appendingPathComponent(scenario), repairArchiveOnOpen: false)
            defer { store.cancelArchiveRepair() }
            let capture = try store.capture(text: "https://example.invalid/" + scenario)[0]
            let originalTitle = capture.title
            let probe = RequestProbe()
            let previews = PreviewService(store: store, defaults: defaults, linkPreviewLoader: { _ in
                let title = await request(probe)
                return PreviewResult(title: title, description: "Fictional website metadata",
                                     png: nil, state: "ready", error: nil)
            })
            defer { previews.shutdown() }
            previews.process([capture])
            try await waitUntil { probe.counts.started == 1 }
            let websiteTitle = "Late website title"
            var expectedTitle = websiteTitle
            if scenario == "renamed-caption" {
                expectedTitle = "Client research notes"
                try store.renameCaption(capture, to: expectedTitle)
            } else if scenario.hasPrefix("converted-") {
                try store.convertToTask(capture)
                expectedTitle = originalTitle
                if scenario == "converted-edited" {
                    expectedTitle = "Authored follow-up — עברית 日本語 📝"
                    try store.update(capture, comment: capture.comment, reminderAt: nil,
                                     reminderTimeZoneID: nil, title: expectedTitle)
                }
                try expect(capture.kind == .link && capture.isTask && capture.permitsWebsitePreview,
                           "Converted tasks retain the exact origin/type conditions of the in-flight link preview")
            }
            probe.finish(websiteTitle)
            try await waitUntil { capture.previewState == "ready" }
            try expect(probe.counts.stopped == 0 && capture.title == expectedTitle
                && capture.previewDescription == "Fictional website metadata",
                "\(scenario): Late preview metadata completes and respects authored titles")
            let reopened = try CaptureStore(root: store.root, repairArchiveOnOpen: false)
            defer { reopened.cancelArchiveRepair() }
            let saved = reopened.captures.first(where: { $0.id == capture.id })
            try expect(saved?.title == expectedTitle && saved?.hasCustomTitle == capture.hasCustomTitle,
                       "\(scenario): Both the title and its ownership survive reopening")
            let native = try store.createTask(text: "Authored native task title")
            previews.process([native])
            try expect(native.title == "Authored native task title" && native.previewState == "ready"
                && probe.counts.started == 1,
                "Native task titles remain authored content without launching website work")
        }
    }

    private static func directoryChecks() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewDirectories-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let archive = DailyArchive(root: root)
        for round in 0..<8 {
            let created = try await withThrowingTaskGroup(of: URL.self) { group in
                for worker in 0..<24 {
                    group.addTask { try archive.ensureDirectory("Parent\(round)/Shared/Preview\(worker)") }
                }
                var result: [URL] = []
                for try await url in group { result.append(url) }
                return result
            }
            try expect(created.count == 24 && created.allSatisfy { files.fileExists(atPath: $0.path) },
                       "Concurrent preview writers safely share newly-created parents in round \(round)")
        }
        let outside = root.appendingPathComponent("outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: root.appendingPathComponent("UnsafeLink"), withDestinationURL: outside)
        var rejectedLink = false
        do { try archive.ensureDirectory("UnsafeLink/Preview") } catch { rejectedLink = true }
        try expect(rejectedLink && !files.fileExists(atPath: outside.appendingPathComponent("Preview").path),
                   "Concurrent-directory tolerance never follows a symlink parent")
        try Data("Keep me".utf8).write(to: root.appendingPathComponent("BlockingFile"))
        var rejectedFile = false
        do { try archive.ensureDirectory("BlockingFile/Preview") } catch { rejectedFile = true }
        try expect(rejectedFile && (try Data(contentsOf: root.appendingPathComponent("BlockingFile"))) == Data("Keep me".utf8),
                   "Concurrent-directory tolerance preserves a conflicting regular file")
    }

    private static func bridgeChecks() async throws {
        let normal = RequestProbe()
        let work = Task { await request(normal, timeout: 0.03) }
        try await waitUntil { normal.counts.started == 1 }
        normal.finish("ready")
        let normalResult = await work.value
        try expect(normalResult == "ready", "Successful provider result is returned")
        normal.finish("duplicate")
        try await Task.sleep(for: .milliseconds(60))
        try expect(normal.counts.stopped == 0, "Normal completion cancels the timeout without canceling the successful provider")

        let preCancelled = RequestProbe()
        let beforeStart = Task { await request(preCancelled) }
        beforeStart.cancel()
        let beforeStartResult = await beforeStart.value
        try expect(beforeStartResult == "cancelled", "Cancellation before provider startup returns promptly")
        try expect(preCancelled.counts.started == 0 && preCancelled.counts.stopped == 0,
                   "An already-canceled request never starts provider work")

        let inflight = RequestProbe(callbackDuringStop: true)
        let cancelling = Task { await request(inflight) }
        try await waitUntil { inflight.counts.started == 1 }
        let startedCancel = Date()
        cancelling.cancel()
        let inflightResult = await cancelling.value
        try expect(inflightResult == "cancelled", "In-flight cancellation wins over its synchronous provider callback")
        try expect(Date().timeIntervalSince(startedCancel) < 0.5 && inflight.counts.stopped == 1,
                   "Cancellation stops native provider promptly instead of waiting for its timeout")
        inflight.finish("late ready")
        cancelling.cancel()
        try expect(inflight.counts.stopped == 1, "Late completion and repeated task cancellation do not stop/resume twice")

        let timed = RequestProbe()
        let timedResult = await request(timed, timeout: 0.02)
        try expect(timedResult == "timeout", "Unresponsive provider gets a bounded timeout result")
        try expect(timed.counts.stopped == 1, "Timeout cancels provider work exactly once")
        timed.finish("too late")

        let duringStart = RequestProbe(blockStart: true)
        let blocked = Task.detached {
            await PreviewRequest.perform(timeout: 2, timeoutValue: "timeout", cancelledValue: "cancelled") { duringStart.start($0) }
        }
        try await waitUntil { duringStart.counts.started == 1 }
        blocked.cancel()
        duringStart.gate?.signal()
        let blockedResult = await blocked.value
        try expect(blockedResult == "cancelled", "Cancellation during provider registration returns the cancellation result")
        try expect(duringStart.counts.stopped == 1, "A stop handler registered after cancellation is invoked once")

        for index in 0..<30 {
            let probe = RequestProbe()
            let task = Task { await request(probe) }
            try await waitUntil { probe.counts.started == 1 }
            DispatchQueue.global(qos: .utility).async { probe.finish("ready") }
            task.cancel()
            let value = await task.value
            try expect(["ready", "cancelled"].contains(value), "Completion/cancellation race \(index) returns one valid result")
            try expect(probe.counts.stopped <= 1, "Completion/cancellation race \(index) never cancels twice")
        }
    }

    private static func shutdownChecks() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBinPreviewShutdown-\(UUID())")
        let suite = "DaBin.PreviewShutdown.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? files.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root)
        let data = png()
        var captures: [Capture] = []
        for index in 0..<3 { captures.append(try await store.importData(data, filename: "Fixture \(index).png")) }
        let writer = ShutdownWriter()
        let previews = PreviewService(store: store, defaults: defaults, thumbnailWriter: { data, root, id in
            await writer.write(data, root: root, id: id)
        })
        previews.process(captures)
        try await waitUntil { writer.started.count == 2 }
        let sidecars = try captures.map { try Data(contentsOf: store.archiveURL(for: $0)!.appendingPathComponent("Capture.json")) }
        previews.shutdown()
        previews.shutdown()
        previews.enabled = true
        previews.cancelNetwork()
        previews.process(captures)
        try expect(defaults.object(forKey: PreviewService.linkPreviewPreference) == nil, "Shutdown never changes preview consent preferences")
        writer.release()
        try await waitUntil { writer.completed.count == 2 }
        try await Task.sleep(for: .milliseconds(40))
        try expect(writer.started.count == 2, "Shutdown drops queued preview work and refuses restart")
        try expect(captures.allSatisfy { $0.previewState == "loading" && $0.thumbnailRelativePath == nil },
                   "Late thumbnail IO cannot publish metadata after shutdown")
        for (index, capture) in captures.enumerated() {
            try expect(try Data(contentsOf: store.archiveURL(for: capture)!.appendingPathComponent("Capture.json")) == sidecars[index],
                       "Shutdown leaves capture \(index) metadata unchanged")
            try expect(try Data(contentsOf: store.managedURL(for: capture)!) == data, "Shutdown preserves original \(index)")
        }
        for id in writer.completed {
            try expect(files.fileExists(atPath: root.appendingPathComponent("Previews/\(id)/thumbnail.png").path),
                       "Shutdown preserves already-written cache bytes")
        }
        let newer = try await store.importData(data, filename: "After stop.png")
        previews.process([newer])
        try expect(newer.previewState == "idle" && writer.started.count == 2, "Stopped service does not accept newly supplied captures")
        let fresh = PreviewService(store: store, defaults: defaults)
        fresh.process(captures)
        try await waitUntil { captures.allSatisfy { $0.previewState == "ready" } }
        try expect(captures.allSatisfy { store.previewURL(for: $0) != nil }, "Fresh service resumes unfinished previews after a later launch")
        fresh.shutdown()
    }

    private static func png() -> Data {
        let context = CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.4, green: 0.2, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
