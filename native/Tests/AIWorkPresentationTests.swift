import AppKit
@preconcurrency import AVFoundation
import CoreVideo

@MainActor private final class AIWorkPresentationReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@main
struct AIWorkPresentationTests {
    @MainActor static func main() async throws {
        // The calendar keys imported receipts in the local time zone. Use local noon
        // so the fixture is stable in both UTC−12 and UTC+14.
        let noon = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_779_105_600)).addingTimeInterval(43_200)
        let yesterday = noon.addingTimeInterval(-86_400)
        let earlier = noon.addingTimeInterval(-3_600)
        let zone = TimeZone.current
        func receipt(_ thread: String, _ turn: String, _ date: Date, _ file: String? = nil,
                     folder: String = "/Acme", parent: String? = nil, prompt: String = "Draft the agreement",
                     reply: String? = nil, operation: String = "updated", source: String = "Codex") -> Capture {
            let work = AIWorkMetadata(source: source, workspace: folder, threadID: thread,
                threadTitle: "Session " + thread, parentThreadID: parent, turnID: turn,
                occurredAt: date, prompt: prompt, outputID: file.map { _ in UUID().uuidString },
                path: file, operation: file == nil ? nil : operation, assistantReply: reply)
            return Capture(capturedAt: date, timeZone: zone, kind: file == nil ? .text : .pdf,
                           title: file ?? prompt, aiWork: work)
        }
        func expect(_ value: Bool, _ message: String) throws {
            guard value else { throw NSError(domain: "AIWorkPresentationTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let threadID = "019abcd1-1c2d-73ef-8c1e-123456789abc"
        let linked = receipt(threadID.uppercased(), "turn", noon, "drafts/quote.pdf", parent: UUID().uuidString)
        try expect(linked.aiWork?.codexConversationURL?.absoluteString == "codex://threads/" + threadID,
                   "A file links to its own local Codex conversation using the canonical thread ID")
        for invalidID in ["legacy-thread", "new", threadID + "?prompt=new", threadID + "/other", " " + threadID] {
            try expect(receipt(invalidID, "turn", noon).aiWork?.codexConversationURL == nil,
                       "Only a local conversation UUID can become a Codex link")
        }
        try expect(receipt(threadID, "turn", noon, source: "Claude").aiWork?.codexConversationURL == nil,
                   "A matching ID from another tool cannot open a Codex conversation")
        let claude = receipt(threadID.uppercased(), "turn", noon, "quote.pdf", folder: "/Claude", operation: "saved", source: "Claude")
        try expect(claude.aiWork?.sourceConversationURL?.absoluteString == "https://claude.ai/chat/" + threadID
                   && claude.aiWork?.originalSourceURL == claude.aiWork?.sourceConversationURL,
                   "A Claude file without retained bytes still links to its exact original conversation")
        for invalidID in ["legacy-thread", threadID + "?prompt=new", threadID + "/other", " " + threadID] {
            try expect(receipt(invalidID, "turn", noon, folder: "/Claude", source: "Claude").aiWork?.sourceConversationURL == nil,
                       "Untrusted Claude thread values never become an original link")
        }
        try expect(receipt(threadID, "turn", noon, source: "Claude").aiWork?.sourceConversationURL == nil,
                   "Claude conversation links require the provider's workspace identity")
        let restoredClaude = try JSONDecoder().decode(AIWorkMetadata.self, from: JSONEncoder().encode(claude.aiWork!))
        try expect(restoredClaude.originalSourceURL == claude.aiWork?.originalSourceURL,
                   "Original conversation access survives archive reload without a retained attachment")
        let old = receipt("A", "turn-1", yesterday, "drafts/quote.pdf")
        let current = receipt("A", "turn-2", earlier, "drafts/quote.pdf", prompt: "Shorten the pricing section")
        let attachment = receipt("A", "turn-2", earlier, "terms.pdf", prompt: "Shorten the pricing section",
                                 reply: String(repeating: "Notes ", count: 300) + "Café estimate complete.")
        let comment = receipt("A", "turn-3", noon, prompt: "Reuse this tone later")
        let other = receipt("B", "turn-2", earlier, "drafts/quote.pdf")
        let separate = receipt("B", "turn-2", earlier, "drafts/quote.pdf", folder: "/Other")
        let fork = receipt("C", "turn-4", noon, parent: "A")
        let unrelated = receipt("D", "turn-5", noon, "elsewhere/quote.pdf")
        let all = [comment, old, attachment, other, separate, current, fork, unrelated]
        let library = WeeklyCaptureSnapshot(captures: all, days: [yesterday, noon], filter: .all)
        guard let firstDay = library.days.first, let lastDay = library.days.last else {
            throw NSError(domain: "AIWorkPresentationTests", code: 2)
        }
        try expect(firstDay.cards.count == 1 && lastDay.cards.count == 5,
                   "Each distinct Codex deliverable gets its own daily card, scoped by workspace and chat")
        guard let card = lastDay.cards.first(where: { $0.captures.contains(where: { $0.id == current.id }) }),
              case .capture(let group) = card else { throw NSError(domain: "AIWorkPresentationTests", code: 3) }
        try expect(group.isAIThreadDay && !group.isImportedBatch, "AI and generic collections have distinct identities")
        let summary = AIWorkDaySummary(group: group)
        try expect(summary.fileCount == 1 && summary.lead.id == current.id && group.captures.count == 1,
                   "A sibling file from the same exchange does not enter the selected deliverable's card")
        try expect(CaptureCardGroup.cards(from: [comment], groupAIThreads: true).isEmpty
            && !lastDay.captures.contains(where: { $0.id == comment.id || $0.id == fork.id }),
                   "Follow-ups and planning-only chats stay available as context without standalone cards")
        let aiHistory = AIWorkThreadHistory(anchor: current.aiWork!, captures: all)
        try expect(aiHistory.earlierRecords(for: current).map(\.id) == [old.id]
                   && aiHistory.earlierRecords(for: old).isEmpty,
                   "Comparison includes only earlier receipts for this exact source, workspace, thread and path")
        try expect(aiHistory.turns.map(\.id) == ["turn-1", "turn-2", "turn-3"], "Versions retain chronological turn order")
        try expect(Set(aiHistory.turns[1].members.map(\.id)) == Set([current.id, attachment.id]), "The matching turn has exact outputs")
        try expect(Set(aiHistory.related.map { $0.anchor.id }) == Set([fork.id, other.id]),
                   "Shared same-workspace paths and explicit forks relate threads; filename collisions elsewhere stay independent")
        try expect(aiHistory.related.first(where: { $0.anchor.id == other.id })?.reason == "Also worked on drafts/quote.pdf",
                   "A shared path is attributed as related work")
        try expect(AIWorkThreadHistory(anchor: fork.aiWork!, captures: all).related.contains { $0.reason == "Parent thread" },
                   "The parent thread can be followed from its fork")

        try expect(aiHistory.nextPrompt(after: 1)?.id == "turn-3" && aiHistory.nextPrompt(after: 2) == nil,
                   "The next saved prompt comes from the same thread, including text-only turns")
        let duplicateTime = receipt("A", "parallel", noon, prompt: "Another request")
        let tied = AIWorkThreadHistory(anchor: current.aiWork!, captures: all + [duplicateTime])
        try expect(tied.nextPrompt(after: 1) == nil, "Equal timestamps cannot identify which request followed")
        let finalPrompt = receipt("A", "final", noon.addingTimeInterval(60), prompt: "Export the final draft")
        let withFinal = AIWorkThreadHistory(anchor: current.aiWork!, captures: all + [duplicateTime, finalPrompt])
        try expect(withFinal.nextPrompt(after: 2) == nil && withFinal.nextPrompt(after: 3) == nil,
                   "Neither of two simultaneous prompts claims the following exchange")
        let docs = aiHistory.turns.map { AIWorkThreadHistory.MessagePair(prompt: $0.prompt, reply: $0.reply) }
        try expect(try AIWorkThreadHistory.MessagePair.matches(in: docs, query: " CAFE ESTIMATE ") == [1],
                   "Case and accent-insensitive search finds a recorded reply beyond the initial excerpt")
        try expect(try AIWorkThreadHistory.MessagePair.matches(in: docs, query: "shorten") == [1],
                   "Two files produced from one prompt yield one matching exchange")
        try expect(try AIWorkThreadHistory.MessagePair.matches(in: docs, query: "reuse") == [2],
                   "Search includes prompt-only exchanges")
        try expect(try AIWorkThreadHistory.MessagePair.matches(in: docs, query: " ") == [],
                   "Clearing the query returns to the full chat")
        let reference = receipt("A", "ref", noon.addingTimeInterval(3), "drafts/quote.pdf", operation: "referenced")
        let referenceCard = Capture(kind: .text, title: "Quote", aiWork: reference.aiWork)
        try expect(ProjectWorkspaceFilter.files.includes(.capture(referenceCard))
            && !ProjectWorkspaceFilter.captures.includes(.capture(referenceCard))
            && !ProjectWorkspaceFilter.files.includes(.capture(comment)),
                   "Projects distinguishes a file reference from a prompt-only capture")
        let references = AIWorkThreadHistory(anchor: current.aiWork!, captures: all + [reference])
        try expect(references.version(for: reference) == nil && references.laterUpdate(for: current) == nil,
                   "Mentioning a file does not create a new file version")
        let sameTime = receipt("A", "also-saved", earlier, "drafts/quote.pdf")
        let otherFolder = receipt("A", "other-folder", noon, "elsewhere/quote.pdf")
        let changed = all + [reference, sameTime, otherFolder]
        let tiedHistory = AIWorkThreadHistory(anchor: current.aiWork!, captures: changed)
        try expect(tiedHistory.earlierRecords(for: current).map(\.id) == [old.id],
                   "A timestamp tie is never advertised as an earlier revision")
        let lineDiff = AIWorkLineDiff.compare("title\r\nold\nold\nend", "title\nnew\nold\nend\n")
        try expect(lineDiff?.added == 1 && lineDiff?.removed == 1 && lineDiff?.finalNewlineChange != nil
                   && lineDiff?.edits.first(where: { $0.inserted })?.number == 2,
                   "The line diff handles common ends, repeated lines, CRLF and a changed final newline")
        let appended = AIWorkLineDiff.compare("", (0..<450).map(String.init).joined(separator: "\n"))
        try expect(appended?.added == 450 && appended?.removed == 0 && appended?.edits.count == 300,
                   "Large insertions report their full size while keeping rendered rows bounded")
        let projectItems = [old, current, sameTime, otherFolder, other, separate, reference].map(ProjectWorkspaceItem.capture)
        let expectedProject = Set([current, sameTime, otherFolder, other, separate].map(\.id))
        for ordered in [projectItems, Array(projectItems.reversed())] {
            try expect(Set(ProjectWorkspaceItem.showingLatestDeliverables(ordered).compactMap { $0.capture?.id }) == expectedProject,
                       "Project cards group revisions by source identity, retain latest ties and never promote a later citation over an edit")
            try expect(ProjectWorkspaceItem.collapsedRecords(in: ordered, showing: ProjectWorkspaceItem.showingLatestDeliverables(ordered)).isEmpty,
                       "A latest tie gives neither checked card implicit ownership of another version for deletion")
        }
        let unique = projectItems.filter { $0.capture?.id != sameTime.id }
        let related = ProjectWorkspaceItem.collapsedRecords(in: unique, showing: ProjectWorkspaceItem.showingLatestDeliverables(unique))
        try expect(Set(related[current.id, default: []].map(\.id)) == Set([old.id, reference.id]) && related.count == 1,
                   "Only the same thread, workspace and path’s collapsed file records join the checked card")
        let earlierRange = ProjectWorkspaceItem.showingLatestDeliverables([.capture(old)])
        try expect(earlierRange.first?.capture?.id == old.id, "An older filtered day still exposes the deliverable for that date")
        old.isPinned = true
        let protected = ProjectWorkspaceItem.collapsedRecords(in: unique, showing: ProjectWorkspaceItem.showingLatestDeliverables(unique))
        try expect(protected[current.id, default: []].map(\.id) == [reference.id], "An independently pinned card remains outside the selected file batch")
        try expect(ProjectWorkspaceItem.showingLatestDeliverables(projectItems).contains { $0.capture?.id == old.id },
                   "Pinned historical revisions keep independent cards")
        old.isPinned = false
        for input in [changed, Array(changed.reversed())] {
            let sameMinute = AIWorkThreadHistory(anchor: current.aiWork!, captures: input)
            try expect(sameMinute.version(for: old) == 1 && sameMinute.version(for: current) == nil
                && sameMinute.version(for: sameTime) == nil && sameMinute.laterUpdate(for: old) == nil,
                       "A tied pair has no revision order or unique latest, independent of import order")
            try expect(sameMinute.version(for: otherFolder) == 1 && sameMinute.version(for: other) == nil,
                       "A matching basename in another folder or a matching path in a different thread is independent")
        }
        let deletion = receipt("A", "deleted", noon.addingTimeInterval(4), "drafts/quote.pdf", operation: "deleted")
        let recreated = receipt("A", "recreated", noon.addingTimeInterval(5), "drafts/quote.pdf", operation: "created")
        let restored = AIWorkThreadHistory(anchor: current.aiWork!, captures: changed + [recreated, deletion])
        try expect(restored.version(for: deletion) == 4 && restored.version(for: recreated) == 5
            && restored.laterUpdate(for: sameTime)?.id == recreated.id,
                   "Deletion and recreation retain the path history, including earlier tied saves and excluding mentions")
        try verifyReveal(receipt: { folder, name in
            receipt("A", "ref", noon, name, folder: folder, operation: "referenced").aiWork!
        })

        try expect(aiHistory.laterUpdate(for: old)?.id == current.id && aiHistory.laterUpdate(for: current) == nil,
                   "Opening the older output offers its later update separately without replacing the matched revision")
        let excerpt = SearchResultExcerpt.make(entry: SearchEntry(capture: current, isMatch: true, indexedTextMatch: nil),
                                               query: "pricing")
        try expect(excerpt?.label == "Prompt" && excerpt?.text == "Shorten the pricing section",
                   "Search can show the wording that produced this file version")
        current.setConvertedToTask(true)
        let taskView = HourlyCaptureFeed.cards(from: [comment, current, attachment], filter: .tasks)
        try expect(taskView.count == 1 && taskView[0].captures.map(\.id) == [current.id], "Promoting one output keeps its own task card")
        let filtered = HourlyCaptureFeed.cards(from: [comment, current, attachment], filter: .files)
        try expect(filtered.count == 2 && Set(filtered.flatMap(\.captures).map(\.id)) == Set([current.id, attachment.id]),
                   "File filters preserve independent tasks and group only qualifying thread members")
        try await verifyExternalVersion()
        print("PASS: AI work calendar grouping, filtered tasks, thread links, verified image/video previews, prompt excerpts and file downloads")
    }
    @MainActor private static func verifyReveal(receipt: (String, String) -> AIWorkMetadata) throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("DaBin-Current-File-" + UUID().uuidString)
        let folder = temp.appendingPathComponent("Project", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        let root = try AIWorkExportFolder.workspacePath(folder)
        let file = folder.appendingPathComponent("report.txt")
        try Data("Current".utf8).write(to: file)
        let expected = try AIWorkExportFolder.workspacePath(file)
        try files.createSymbolicLink(at: folder.appendingPathComponent("outside"), withDestinationURL: temp)
        let sibling = temp.appendingPathComponent("sibling.txt")
        try Data("Sibling".utf8).write(to: sibling)
        let work = receipt(root, "report.txt")
        guard let target = CodexCurrentFile.resolve(work, in: root), target.path == URL(fileURLWithPath: expected).path,
              CodexCurrentFile.acceptsSelection(file, for: target), !CodexCurrentFile.acceptsSelection(sibling, for: target),
              AIWorkFileOpenPolicy.documentType(target, recorded: file) != nil,
              CodexCurrentFile.resolve(receipt(root, "report.txt"), in: root + "-other") == nil,
              CodexCurrentFile.resolve(receipt(root, "missing.txt"), in: root) == nil,
              CodexCurrentFile.resolve(receipt(root, "../sibling.txt"), in: root) == nil,
              CodexCurrentFile.resolve(receipt(root, "outside/sibling.txt"), in: root) == nil else {
            throw NSError(domain: "AIWorkCurrentFileLocation", code: 1)
        }
        let archived = AIWorkReceipt.Output(id: "saved", path: "report.txt", operation: "created", content: Data("Earlier".utf8))
        let snapshot = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: root, threadID: work.threadID,
            threadTitle: "Report", parentThreadID: nil, turnID: "saved", occurredAt: work.occurredAt,
            prompt: "Revise the report", outputs: [archived]).provenance(for: archived)
        guard CodexCurrentFile.resolve(snapshot, in: root) == target else {
            throw NSError(domain: "AIWorkCurrentFileSnapshot", code: 1)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        guard AIWorkFileOpenPolicy.documentType(target, recorded: file) == nil else {
            throw NSError(domain: "AIWorkCurrentFileExecutable", code: 1)
        }
        let script = folder.appendingPathComponent("sample.command")
        try Data("Example".utf8).write(to: script)
        let link = folder.appendingPathComponent("replaced.pdf")
        try files.createSymbolicLink(at: link, withDestinationURL: script)
        guard let replacement = CodexCurrentFile.resolve(receipt(root, "replaced.pdf"), in: root),
              !AIWorkFileOpenPolicy.canOpenAsDocument(script),
              AIWorkFileOpenPolicy.documentType(replacement, recorded: link) == nil else {
            throw NSError(domain: "AIWorkCurrentFileTypeChange", code: 1)
        }
        guard AIWorkFileOpenPolicy.documentType(script) == nil, AIWorkFileOpenPolicy.documentType(target) == nil else {
            throw NSError(domain: "AIWorkSavedCopyMustNotLaunchActiveContent", code: 1)
        }
        for (name, type) in [("saved.pdf", "com.adobe.pdf"), ("saved.png", "public.png")] {
            let document = folder.appendingPathComponent(name)
            try Data("Fixture".utf8).write(to: document)
            guard AIWorkFileOpenPolicy.documentType(document)?.identifier == type else {
                throw NSError(domain: "AIWorkSavedCopyMustOpenKnownDocumentType", code: 1)
            }
        }
    }

    @MainActor private static func verifyExternalVersion() async throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("DaBin-AI-Open-" + UUID().uuidString)
        let suite = "DaBinAIWorkPresentation-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { try? files.removeItem(at: temp); defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: temp.appendingPathComponent("Archive"))
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: AIWorkPresentationReminders()))
        defer {
            previews.shutdown()
            state.autoCapture.shutdown()
            state.focusSessions.shutdown()
            state.shutdownNotificationPresentation()
            store.cancelArchiveRepair()
        }
        let bytes = Data("Draft A".utf8)
        let workspace = temp.appendingPathComponent("Freelance")
        try files.createDirectory(at: workspace, withIntermediateDirectories: true)
        let liveFile = workspace.appendingPathComponent("quote.txt")
        try bytes.write(to: liveFile)
        let canonicalWorkspace = try AIWorkExportFolder.workspacePath(workspace)
        let data: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": canonicalWorkspace,
            "threadID": "thread", "threadTitle": "Quote", "turnID": "turn", "occurredAt": "2026-11-17T11:00:00Z",
            "prompt": "Draft a quote", "outputs": [["id": "quote", "path": "quote.txt", "operation": "created",
                                                       "contentBase64": bytes.base64EncodedString()]]]
        let receipt = try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: data))
        let captures = try await store.importAIWork(receipt, projectName: nil)
        guard let capture = captures.first, let archived = store.managedURL(for: capture) else {
            throw NSError(domain: "AIWorkVersionFixture", code: 1)
        }
        try await verifyReaderHistory(store: store, anchor: capture, receipt: receipt)
        let approval = AIWorkApproval(at: receipt.occurredAt, reason: "Client approved Monday's quote")
        try store.setAIApproval(approval, for: capture, replacing: nil)
        try store.convertToTask(capture)
        let tuesday = Data("Draft B: a different scope and price".utf8)
        try tuesday.write(to: liveFile)
        var laterData = data
        laterData["turnID"] = "tuesday"
        laterData["occurredAt"] = "2026-11-18T11:00:00Z"
        laterData["outputs"] = [["id": "quote", "path": "quote.txt", "operation": "updated",
                                 "contentBase64": tuesday.base64EncodedString()]]
        let next = try await store.importAIWork(AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: laterData)), projectName: nil)
        let reopened = try CaptureStore(root: store.root, repairArchiveOnOpen: false)
        guard capture.isTask, capture.aiApproval == approval, next.first?.aiApproval == nil,
              reopened.currentCapture(id: capture.id)?.aiApproval == approval,
              AIWorkFileRetention(capture: capture).expectedVerification == OriginalVerification.forBytes(bytes),
              AIWorkFileRetention(capture: capture).label == "Saved copy" else {
            throw NSError(domain: "ApprovalAndRetainedVersionPersistIndependently", code: 1)
        }
        var referenceData = data
        referenceData["turnID"] = "reference-only"
        referenceData["outputs"] = [["id": "quote", "path": "quote.txt", "operation": "referenced"]]
        let references = try await store.importAIWork(AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: referenceData)), projectName: nil)
        guard let reference = references.first else { throw NSError(domain: "ReferenceFixture", code: 1) }
        try store.setAIApproval(approval, for: reference, replacing: nil)
        try store.convertToTask(reference)
        guard AIWorkFileRetention(capture: reference) == .referenceOnly, reference.aiApproval == approval,
              AIWorkFileRetention(capture: reference).detail.contains("was not retained"),
              AIWorkConversationFile(store: store, item: reference) == nil, let currentWork = reference.aiWork else {
            throw NSError(domain: "ApprovedReferenceMustNotClaimSavedCopy", code: 1)
        }
        let savedDownload = AIWorkDownloadSource.saved(archived, expected: OriginalVerification.forBytes(bytes))
        let savedDestination = temp.appendingPathComponent("saved-download.txt")
        try savedDownload.writeCopy(filename: "quote.txt", to: savedDestination)
        let currentDestination = temp.appendingPathComponent("current-download.txt")
        let currentDownload = AIWorkDownloadSource.current(currentWork, selection: liveFile)
        try currentDownload.writeCopy(filename: "quote.txt", to: currentDestination)
        guard try Data(contentsOf: savedDestination) == bytes, try Data(contentsOf: currentDestination) == tuesday else {
            throw NSError(domain: "FileDownloadExactVersion", code: 1)
        }
        do {
            try currentDownload.writeCopy(filename: "quote.txt", to: savedDestination)
            throw NSError(domain: "FileDownloadMustPreserveDestination", code: 1)
        } catch AIWorkDownloadError.fileAlreadyExists {
            guard try Data(contentsOf: savedDestination) == bytes else {
                throw NSError(domain: "FileDownloadChangedExistingDestination", code: 1)
            }
        }
        do {
            let wrongSource = AIWorkDownloadSource.current(currentWork, selection: currentDestination)
            try wrongSource.checkCurrentSelection()
            throw NSError(domain: "FileDownloadAcceptedAnUnrelatedPath", code: 1)
        } catch AIWorkDownloadError.unavailableCurrentFile { }
        let staging = temp.appendingPathComponent("Staging")
        guard let version = AIWorkConversationFile(store: store, item: capture) else {
            throw NSError(domain: "AIWorkVersionComparisonFixture", code: 1)
        }
        let unchanged = await AIWorkFileComparison.load(earlier: version, selected: version)
        let referenceOnly = await AIWorkFileComparison.load(earlier: nil, selected: version)
        guard unchanged.identical, referenceOnly.earlier == nil, referenceOnly.selected?.available == true,
              !referenceOnly.identical else { throw NSError(domain: "AIWorkUnavailableComparison", code: 1) }
        try await verifyImageComparison(store: store)
        try await verifyVideoPreview(store: store, in: temp)
        try await verifyTextExcerpt(store: store)
        try await verifyHTMLFileFallback(store: store)
        var opened: [URL] = []
        await state.openAIWorkVersion(reference, stagingRoot: staging) { opened.append($0); return true }
        guard opened.isEmpty else { throw NSError(domain: "ReferenceOpenedCurrentFile", code: 1) }
        await state.openAIWorkVersion(capture, stagingRoot: staging) { opened.append($0); return true }
        guard let copy = opened.first, copy != archived, copy != liveFile,
              try Data(contentsOf: copy) == bytes, try Data(contentsOf: liveFile) == tuesday else {
            throw NSError(domain: "AIWorkVersionCopy", code: 2)
        }
        try Data("External edits".utf8).write(to: copy)
        guard try Data(contentsOf: archived) == bytes else { throw NSError(domain: "ArchiveChanged", code: 3) }
        let before = try files.contentsOfDirectory(atPath: staging.path)
        try Data("Draft X".utf8).write(to: archived)
        let damagedDestination = temp.appendingPathComponent("corrupt-download.txt")
        do {
            try savedDownload.writeCopy(filename: "quote.txt", to: damagedDestination)
            throw NSError(domain: "FileDownloadPublishedCorruptSnapshot", code: 1)
        } catch AIWorkDownloadError.unavailableSavedFile {
            guard !files.fileExists(atPath: damagedDestination.path), try Data(contentsOf: liveFile) == tuesday else {
                throw NSError(domain: "FileDownloadMustNeverSubstituteLiveBytes", code: 1)
            }
        }
        let corrupt = await AIWorkFileComparison.load(earlier: version, selected: version)
        guard !corrupt.identical, corrupt.earlier?.available == false, corrupt.diff == nil else {
            throw NSError(domain: "AIWorkUnverifiedComparison", code: 1)
        }
        guard AIWorkFileRetention(capture: capture).afterVerification(corrupt.selected?.available) == .unavailable,
              capture.aiApproval == approval else { throw NSError(domain: "DamagedCopyKeepsIndependentApproval", code: 1) }
        await state.openAIWorkVersion(capture, stagingRoot: staging) { opened.append($0); return true }
        guard opened.count == 1, try files.contentsOfDirectory(atPath: staging.path) == before else {
            throw NSError(domain: "CorruptCopyPublished", code: 4)
        }
        try files.removeItem(at: archived)
        await state.openAIWorkVersion(capture, stagingRoot: staging) { opened.append($0); return true }
        guard opened.count == 1, try Data(contentsOf: liveFile) == tuesday,
              capture.aiApproval == approval else { throw NSError(domain: "MissingCopyOpened", code: 5) }
        let legacy = Capture(kind: .file, title: "Older record", aiWork: receipt.provenance(for: receipt.outputs.first))
        guard AIWorkFileRetention(capture: legacy) == .unavailable else {
            throw NSError(domain: "LegacyMissingBytesMustNotClaimSavedCopy", code: 1)
        }
        guard AIWorkDownloadAvailability(capture: reference).currentFile?.lastPathComponent == "quote.txt",
              AIWorkDownloadAvailability(capture: legacy).currentFile?.lastPathComponent == "quote.txt",
              AIWorkFileRetention(capture: legacy) == .unavailable else {
            throw NSError(domain: "MissingSavedCopyKeepsExplicitCurrentFileAccess", code: 1)
        }
    }

    @MainActor private static func verifyReaderHistory(store: CaptureStore, anchor: Capture, receipt: AIWorkReceipt) async throws {
        let work = anchor.aiWork!
        let initial = store.aiWorkThreadHistory(for: work)
        guard initial.index(ofTurn: work.turnID) == 0, initial === store.aiWorkThreadHistory(for: work) else {
            throw NSError(domain: "Reopening an exchange should reuse its indexed history", code: 1)
        }
        var next = receipt
        next.turnID = "follow-up"
        next.outputs = []
        guard let sibling = try await store.importAIWork(next, projectName: nil).first, let siblingWork = sibling.aiWork else {
            throw NSError(domain: "Missing follow-up exchange", code: 1)
        }
        let updated = store.aiWorkThreadHistory(for: siblingWork)
        guard updated !== initial, updated === store.aiWorkThreadHistory(for: work),
              let index = updated.index(ofTurn: next.turnID), updated.turns[index].first.id == sibling.id else {
            throw NSError(domain: "New exchanges must appear immediately in both cards", code: 1)
        }
        _ = try store.remove(sibling)
        let remaining = store.aiWorkThreadHistory(for: work)
        guard remaining !== updated, remaining.index(ofTurn: next.turnID) == nil,
              remaining.turns.map(\.id) == [work.turnID] else {
            throw NSError(domain: "Removing an exchange must release the previous reader snapshot", code: 1)
        }
    }

    @MainActor private static func verifyVideoPreview(store: CaptureStore, in directory: URL) async throws {
        let inputURL = directory.appendingPathComponent("synthetic-preview.mov")
        let bytes = try await makeMovie(at: inputURL)
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Acme",
            threadID: "preview-film", threadTitle: "Film", parentThreadID: nil, turnID: "first",
            occurredAt: Date(timeIntervalSince1970: 4), prompt: "Create a red title frame",
            outputs: [.init(id: "film", path: "film.mov", operation: "created", content: bytes)])
        guard let capture = try await store.importAIWork(receipt, projectName: nil).first,
              capture.thumbnailRelativePath == nil,
              let video = AIWorkConversationFile(store: store, item: capture),
              let saved = await CapturePreviewImageCache.shared.resolvedURL(for: video.reference) else {
            throw NSError(domain: "AIWorkVideoPreviewFixture", code: 1)
        }
        let renderer = AIWorkConversationRenderer.shared
        guard case .image(let frame, 1) = await renderer.render(video) else {
            throw NSError(domain: "AIWorkVideoRequiresOriginalPoster", code: 1)
        }
        let bitmap = NSBitmapImageRep(cgImage: frame.image)
        guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB),
              color.redComponent > 0.75, color.blueComponent < 0.25 else {
            throw NSError(domain: "AIWorkVideoPosterMustShowTheSavedFrame", code: 1)
        }
        // A cached poster must disappear if the original changes without changing its size.
        try Data(repeating: 0, count: bytes.count).write(to: saved)
        guard case .unavailable = await renderer.render(video) else {
            throw NSError(domain: "AIWorkVideoCachedPosterMustStillVerifyOriginal", code: 1)
        }
    }

    private static func makeMovie(at url: URL) async throws -> Data {
        let width = 96, height = 64
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: width,
                                         kCVPixelBufferHeightKey as String: height])
        let failure = NSError(domain: "AIWorkSyntheticMovieCouldNotBeWritten", code: 1)
        guard writer.canAdd(track) else { throw failure }
        writer.add(track)
        guard writer.startWriting() else { throw writer.error ?? failure }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw failure }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess,
              let buffer else { throw failure }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let address = CVPixelBufferGetBaseAddress(buffer) {
            let pixels = address.assumingMemoryBound(to: UInt32.self)
            pixels.initialize(repeating: 0xFFFF0000, count: CVPixelBufferGetDataSize(buffer) / MemoryLayout<UInt32>.stride)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        for frame in 0..<4 {
            while !track.isReadyForMoreMediaData && writer.status == .writing && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard track.isReadyForMoreMediaData,
                  adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 10)) else {
                throw writer.error ?? failure
            }
        }
        track.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failure }
        return try Data(contentsOf: url)
    }

    @MainActor private static func verifyTextExcerpt(store: CaptureStore) async throws {
        let original = Data(repeating: 65, count: 70 * 1024)
        let output = AIWorkReceipt.Output(id: "excerpt", path: "excerpt.txt", operation: "created", content: original)
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Acme", threadID: "excerpt",
            threadTitle: "Long excerpt", parentThreadID: nil, turnID: "first", occurredAt: Date(timeIntervalSince1970: 3),
            prompt: "Write the long excerpt", outputs: [output])
        guard let item = try await store.importAIWork(receipt, projectName: nil).first,
              let version = AIWorkConversationFile(store: store, item: item),
              let archive = await CapturePreviewImageCache.shared.resolvedURL(for: version.reference) else {
            throw NSError(domain: "AIWorkTextExcerptFixture", code: 1)
        }
        let renderer = AIWorkConversationRenderer.shared
        guard await renderer.hasVerifiedContents(for: version) else {
            throw NSError(domain: "AIWorkBooleanVerificationValidMultichunkFile", code: 1)
        }
        guard case .text(let compact, true) = await renderer.render(version),
              compact == String(repeating: "A", count: 512),
              case .text(let expanded, true) = await renderer.render(version, expanded: true),
              expanded == String(repeating: "A", count: 32 * 1024) else {
            throw NSError(domain: "AIWorkTextExcerptLength", code: 1)
        }
        var damaged = original
        damaged[damaged.count - 1] = 66
        try damaged.write(to: archive)
        defer {
            // Always remove our fixture leaf first, even if a symlink assertion
            // below fails, so cleanup cannot write through the substitute link.
            try? FileManager.default.removeItem(at: archive)
            try? original.write(to: archive)
        }
        guard case .unavailable = await renderer.render(version),
              await renderer.hasVerifiedContents(for: version) == false else {
            throw NSError(domain: "AIWorkTextExcerptTailCorruption", code: 1)
        }
        for invalid in [Data(original.dropLast()), original + Data([0])] {
            try invalid.write(to: archive)
            guard await renderer.hasVerifiedContents(for: version) == false else {
                throw NSError(domain: "AIWorkBooleanVerificationRejectsChangedSize", code: 1)
            }
        }
        try FileManager.default.removeItem(at: archive)
        guard await renderer.hasVerifiedContents(for: version) == false else {
            throw NSError(domain: "AIWorkBooleanVerificationRejectsMissingFile", code: 1)
        }
        let outside = store.root.deletingLastPathComponent()
            .appendingPathComponent("VerificationFixture-\(UUID()).txt")
        try original.write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: outside)
        guard await renderer.hasVerifiedContents(for: version) == false,
              try Data(contentsOf: outside) == original else {
            throw NSError(domain: "AIWorkBooleanVerificationRejectsSymlink", code: 1)
        }
        try FileManager.default.removeItem(at: archive)
        try original.write(to: archive)
        let cancelled = Task { @MainActor in await renderer.hasVerifiedContents(for: version) }
        cancelled.cancel()
        guard await cancelled.value == false,
              await renderer.hasVerifiedContents(for: version) else {
            throw NSError(domain: "AIWorkBooleanVerificationCancellationAndRetry", code: 1)
        }
        let emptyReceipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Acme",
            threadID: "empty-verification", threadTitle: "Empty saved file", parentThreadID: nil,
            turnID: "first", occurredAt: Date(timeIntervalSince1970: 3), prompt: "Create the empty file",
            outputs: [.init(id: "empty", path: "empty.txt", operation: "created", content: Data())])
        guard let emptyItem = try await store.importAIWork(emptyReceipt, projectName: nil).first,
              let emptyFile = AIWorkConversationFile(store: store, item: emptyItem),
              await renderer.verifiedBytes(for: emptyFile) == Data(),
              await renderer.hasVerifiedContents(for: emptyFile) else {
            throw NSError(domain: "AIWorkBooleanVerificationPreservesValidEmptyFile", code: 1)
        }
    }

    @MainActor private static func verifyHTMLFileFallback(store: CaptureStore) async throws {
        // Include more than one checksum chunk and an external dependency. The
        // preview must verify every byte without parsing HTML or fetching it.
        let original = Data(("<!doctype html><html><head><script src='https://example.invalid/client.js'></script>"
            + "</head><body><h1>Approved client page</h1><!--" + String(repeating: "x", count: 70 * 1024)
            + "--></body></html>").utf8)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<4 { for y in 0..<4 { bitmap.setColor(.white, atX: x, y: y) } }
        guard let blankPNG = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "AIWorkHTMLBlankThumbnailFixture", code: 1)
        }
        let renderer = AIWorkConversationRenderer.shared
        for ext in ["HTML", "HtM", "XHTML"] {
            let output = AIWorkReceipt.Output(id: "page", path: "client." + ext, operation: "created", content: original)
            var receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Acme",
                threadID: "html-" + ext, threadTitle: "Client webpage", parentThreadID: nil, turnID: "approved",
                occurredAt: Date(timeIntervalSince1970: 3), prompt: "Create the client page", outputs: [output])
            // XHTML is not inferred as an uncited deliverable. Model an explicit
            // source handoff so this fixture can test its independent approval.
            receipt.deliveredOutputIDs = [output.id]
            guard let item = try await store.importAIWork(receipt, projectName: nil).first,
                  let thumbnail = await PreviewService.writeThumbnail(blankPNG, root: store.root, id: item.id) else {
                throw NSError(domain: "AIWorkHTMLFixture", code: 1)
            }
            item.thumbnailRelativePath = thumbnail
            item.previewState = "ready"
            let approval = AIWorkApproval(at: receipt.occurredAt, reason: "Approved webpage")
            try store.setAIApproval(approval, for: item, replacing: nil)
            try store.convertToTask(item)
            guard let version = AIWorkConversationFile(store: store, item: item), version.thumbnail != nil,
                  let archive = await CapturePreviewImageCache.shared.resolvedURL(for: version.reference),
                  !AIWorkFileOpenPolicy.canOpenAsDocument(archive) else {
                throw NSError(domain: "AIWorkHTMLMustRemainAnExplicitFile", code: 1)
            }
            for expanded in [false, true] {
                let result = await renderer.render(version, expanded: expanded)
                guard case .file = result, result.available,
                      !AIWorkCardPreviewContent(rendered: result, loading: false).usesMediaHeight else {
                    throw NSError(domain: "AIWorkHTMLMustIgnoreBlankThumbnail", code: 1)
                }
            }
            guard try Data(contentsOf: archive) == original else {
                throw NSError(domain: "AIWorkHTMLPreviewMustPreserveBytes", code: 1)
            }
            let reopened = try CaptureStore(root: store.root, repairArchiveOnOpen: false)
            guard let restored = reopened.currentCapture(id: item.id), restored.isTask, restored.aiApproval == approval,
                  let reloaded = AIWorkConversationFile(store: reopened, item: restored),
                  case .file = await renderer.render(reloaded, expanded: true) else {
                throw NSError(domain: "AIWorkHTMLReloadMustKeepApprovedVersion", code: 1)
            }
            var damaged = original
            damaged[damaged.count - 1] ^= 1
            try damaged.write(to: archive)
            for expanded in [false, true] {
                guard case .unavailable = await renderer.render(version, expanded: expanded) else {
                    throw NSError(domain: "AIWorkHTMLTailChecksumMustNotBeBypassed", code: 1)
                }
            }
            try original.write(to: archive)
            guard case .file = await renderer.render(version) else {
                throw NSError(domain: "AIWorkHTMLRestoredExactCopy", code: 1)
            }
        }
    }

    @MainActor private static func verifyImageComparison(store: CaptureStore) async throws {
        func save(_ png: String, turn: Int) async throws -> AIWorkConversationFile {
            let output = AIWorkReceipt.Output(id: "cover", path: "cover.png", operation: turn == 1 ? "created" : "updated",
                                             content: Data(base64Encoded: png)!)
            let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Acme", threadID: "cover",
                threadTitle: "Cover", parentThreadID: nil, turnID: String(turn), occurredAt: Date(timeIntervalSince1970: Double(turn)),
                prompt: "Update the cover color", outputs: [output])
            guard let item = try await store.importAIWork(receipt, projectName: nil).first,
                  let version = AIWorkConversationFile(store: store, item: item) else { throw NSError(domain: "AIWorkPNGFixture", code: 1) }
            return version
        }
        // Four-by-four RGB PNGs containing a uniform blue and red square, respectively.
        let earlier = try await save("iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNgYPiPhIjiAACOsw/xs6MvMwAAAABJRU5ErkJggg==", turn: 1)
        let selected = try await save("iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP4z8AARwzEcQCukw/x0F8jngAAAABJRU5ErkJggg==", turn: 2)
        let result = await AIWorkFileComparison.load(earlier: earlier, selected: selected)
        guard !result.identical, case .image(let first, 1) = result.earlier, case .image(let second, 1) = result.selected,
              let blue = NSBitmapImageRep(cgImage: first.image).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB),
              let red = NSBitmapImageRep(cgImage: second.image).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB),
              blue.blueComponent > 0.9, blue.redComponent < 0.1, red.redComponent > 0.9, red.blueComponent < 0.1 else {
            throw NSError(domain: "AIWorkPNGComparison", code: 1)
        }
        let renderer = AIWorkConversationRenderer.shared
        guard case .image(let repeated, 1) = await renderer.render(selected, expanded: true),
              repeated === second,
              case .image(let compact, 1) = await renderer.render(selected),
              compact !== repeated, compact !== first,
              let archive = await CapturePreviewImageCache.shared.resolvedURL(for: selected.reference) else {
            throw NSError(domain: "AIWorkPreviewCacheResolution", code: 1)
        }
        let original = try Data(contentsOf: archive)
        try Data(repeating: 0, count: original.count).write(to: archive)
        guard case .unavailable = await renderer.render(selected, expanded: true) else {
            throw NSError(domain: "AIWorkCachedCorruptPreview", code: 1)
        }
        try FileManager.default.removeItem(at: archive)
        guard case .unavailable = await renderer.render(selected) else {
            throw NSError(domain: "AIWorkCachedMissingPreview", code: 1)
        }
        try original.write(to: archive)
        guard case .image(_, 1) = await renderer.render(selected) else {
            throw NSError(domain: "AIWorkRestoredPreview", code: 1)
        }
    }
}
