import Foundation

@MainActor private final class WorkflowNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

/// Exercise the same archive, task action, checked calendar cards and ZIP writer
/// as the application. Read back the delivered packages using macOS's ZIP reader.
@main @MainActor
struct AIWorkWorkflowTests {
    private static let project = "Alpine club"
    private static let workspacePath = "/private/fixture-only/SecretWorkspace"
    nonisolated private static let codexThread = "9b91b052-c37e-41bd-a4ef-e057b165566e"
    private static var checks = 0

    private struct Failure: Error, CustomStringConvertible { let description: String }

    private static func expect(_ value: @autoclosure () throws -> Bool, _ why: String) throws {
        checks += 1
        if try !value() { throw Failure(description: why) }
    }

    private static func receipt(_ turn: String, minute: Int, prompt: String, reply: String?,
                                path: String? = nil, operation: String = "created", bytes: Data? = nil,
                                thread: String = codexThread, day: Int = 19) throws -> AIWorkReceipt {
        var outputs: [[String: String]] = []
        if let path {
            var file = ["id": "cover", "path": path, "operation": operation]
            file["contentBase64"] = bytes?.base64EncodedString()
            outputs.append(file)
        }
        var row: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": workspacePath,
            "threadID": thread, "threadTitle": "Alpine guide", "turnID": turn,
            "occurredAt": String(format: "2026-11-%02dT10:%02d:00Z", day, minute), "prompt": prompt, "outputs": outputs]
        if let reply { row["assistantReply"] = reply }
        return try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: row))
    }

    private static func capture(_ receipt: AIWorkReceipt, in store: CaptureStore, project: String?) async throws -> Capture {
        let saved = try await store.importAIWork(receipt, projectName: project)
        guard saved.count == 1, let first = saved.first else { throw Failure(description: "Expected one new capture") }
        return first
    }

    @MainActor private struct Package {
        let scope: String
        let items: [ProjectWorkspaceExportItem]
        let summary: String
        let root: URL

        init(_ zip: URL) throws {
            let output = zip.deletingPathExtension()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zip.path, output.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure(description: "Invalid ZIP") }
            root = output.appendingPathComponent("DaBin project")
            struct Manifest: Decodable { let scope: String; let items: [ProjectWorkspaceExportItem] }
            let data = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(Manifest.self, from: data)
            scope = manifest.scope
            items = manifest.items
            summary = try String(contentsOf: root.appendingPathComponent("Project.md"), encoding: .utf8)
            try expect(!String(decoding: data, as: UTF8.self).contains(workspacePath) && !summary.contains(workspacePath),
                       "Portable export omitted the local workspace path")
            let members = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Items").path)
            try expect(Set(members) == Set(items.map { URL(fileURLWithPath: $0.contentPath).lastPathComponent }),
                       "Only the files listed in the manifest are included")
        }

        func item(_ id: UUID) throws -> ProjectWorkspaceExportItem {
            guard let item = items.first(where: { $0.id == id }) else { throw Failure(description: "Missing exported capture") }
            return item
        }
        func contents(_ item: ProjectWorkspaceExportItem) throws -> Data {
            try Data(contentsOf: root.appendingPathComponent(item.contentPath))
        }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-AI-Workflow-" + UUID().uuidString)
        let storeURL = root.appendingPathComponent("Archive")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: storeURL)
        let state = AppState(store: store, previews: PreviewService(store: store),
            reminders: ReminderService(store: store, client: WorkflowNotifications()),
            captureClipboard: CaptureClipboardService { _ in true })
        try state.workspace.createProject(name: project, colorHex: "557F75")
        let path = "deliverables/Guide.txt"
        let firstBytes = Data("Alpine guide: the charcoal cover.\n".utf8)
        let finalBytes = Data("Alpine guide: the full-colour cover.\n".utf8)
        let brief = try await capture(receipt("brief", minute: 1, prompt: "Plan the guide.", reply: nil), in: store, project: project)
        let first = try await capture(receipt("first", minute: 2, prompt: "Make the charcoal cover.", reply: "First cover saved.",
            path: path, bytes: firstBytes), in: store, project: nil)
        let approval = AIWorkApproval(at: Date(timeIntervalSince1970: 1_800_000_000), reason: "Client chose charcoal")
        try store.setAIApproval(approval, for: first, replacing: nil)
        let final = try await capture(receipt("final", minute: 3, prompt: "Use the colour cover.", reply: "Colour cover saved.",
            path: path, operation: "updated", bytes: finalBytes), in: store, project: project)
        let missing = try await capture(receipt("reference", minute: 4, prompt: "Update the checklist.", reply: nil,
            path: "checklist.csv", operation: "updated"), in: store, project: project)
        let outside = try await capture(receipt("off-scope", minute: 5, prompt: "Unrelated item sentinel.", reply: nil,
            path: "unrelated.pdf", operation: "referenced", thread: "other-thread", day: 18), in: store, project: "Other")
        let archived = try store.createNote(text: "Archived item sentinel", projectName: project)
        _ = try store.manageCards(captureIDs: [archived.id], notes: [], action: .archive, workspace: state.workspace)
        state.assignProject(first, name: project)
        try expect(first.projectName == project && final.projectName == project && outside.projectName == "Other",
                   "Filing a version keeps each capture's project independent")
        let approvalsOnly = AIWorkFilter(approvedOnly: true)
        try expect(approvalsOnly.matches(first) && !approvalsOnly.matches(final) &&
                   first.bodyContains("charcoal") && first.bodyContains("client chose") && first.bodyContains("approved"),
                   "Approval stays on the chosen revision and is searchable by status and reason")
        try expect(ProjectWorkspaceFilter.approved.includes(.capture(first)) && !ProjectWorkspaceFilter.approved.includes(.capture(final)),
                   "The project approval filter selects the specific older revision")
        let rejected = AIWorkApproval(reason: "Changed")
        store.failureInjector = { if $0 == .beforeMetadataSave { throw Failure(description: "Injected approval write failure") } }
        do { try store.setAIApproval(rejected, for: first, replacing: approval); throw Failure(description: "Approval write unexpectedly succeeded") }
        catch let error as Failure where error.description == "Injected approval write failure" { }
        store.failureInjector = nil
        try expect(first.aiApproval == approval && !first.bodyContains("changed"), "A failed approval edit restores the original decision and search state")
        let cards = CaptureCardGroup.cards(from: state.activeCaptures, groupAIThreads: true)
        guard let threadCard = cards.first(where: { $0.captures.contains(where: { $0.id == final.id }) }) else {
            throw Failure(description: "No calendar thread")
        }
        try expect(AIWorkDaySummary(group: threadCard).approved?.id == first.id,
                   "A grouped card can open its earlier approved revision")
        let selected = CaptionSelection()
        selected.toggle(threadCard.captures)
        let groupMembers = selected.selectedCaptures(in: state.activeCaptures)
        let initialIDs = Set([brief.id, first.id, final.id, missing.id])
        let versionIDs = Set([first.id, final.id])
        try expect(Set(groupMembers.map(\.id)) == versionIDs,
                   "One deliverable card selects both saved versions and excludes neighboring conversation and files")
        var destination = root.appendingPathComponent("CheckedConversation.zip")
        let transfer = CaptionSelectionTransfer(clipboard: state.captureClipboard, chooseDestination: { _ in destination },
            reviewDocument: { try await ProjectWorkspaceExport.prepareForReview($0).document })
        let count = try await transfer.export(groupMembers, store: store)
        let group = try Package(destination)
        try expect(group.scope == "selection" && count == 2 && Set(group.items.map(\.id)) == versionIDs,
                   "The checked calendar card ZIP matches its membership")
        let old = try group.item(first.id), update = try group.item(final.id)
        try expect(old.aiWork?.approval == approval && update.aiWork?.approval == nil && group.summary.contains("Approval reason: Client chose charcoal"),
                   "A selected ZIP preserves the approval only on the chosen version")
        let conversation = "codex://threads/" + codexThread
        let chatLink = "[Open conversation in Codex](<" + conversation + ">)"
        try expect(group.items.allSatisfy { $0.aiWork?.sourceConversationURL?.absoluteString == conversation
                       && $0.aiWork?.sourceDeliverableURL == nil } && group.summary.contains(chatLink),
                   "Selected revisions link to their actual Codex conversation in both export formats")
        try expect(old.contentPath != update.contentPath && old.originalFilename == update.originalFilename,
                   "Same-named revisions have independent ZIP entries")
        try expect(try group.contents(old) == firstBytes && group.contents(update) == finalBytes, "Both historical versions retain exact bytes")
        try expect(old.aiWork?.source == "Codex" && old.aiWork?.threadID == update.aiWork?.threadID
                   && old.aiWork?.turnID == "first" && update.aiWork?.turnID == "final"
                   && update.aiWork?.path == path && update.aiWork?.operation == "updated",
                   "Manifest binds each file to its own agent, conversation, turn and operation")
        try expect(update.aiWork?.assistantReply == "Colour cover saved." && group.summary.contains("Colour cover saved.")
                   && group.summary.contains("Use the colour cover.") && group.summary.contains("First cover saved.")
                   && !group.summary.contains("Unrelated item sentinel"), "Readable summary contains the selected exchanges")
        state.convertToTask(final)
        try expect(final.isTask && final.id == update.id && !first.isTask && !brief.isTask && !missing.isTask,
                   "Task conversion affects only the chosen version")
        try store.attachCapture(brief, to: final)
        try expect(brief.parentTaskID == final.id, "An AI prompt can be attached to the converted task")
        selected.clear()
        selected.toggle([outside, final])
        let week = WeeklyCaptureSnapshot(captures: state.activeCaptures, days: [outside.capturedAt, final.capturedAt], filter: .all)
        guard let day = week.days.first(where: { $0.id == final.captureDay }), week.days.count == 2 else {
            throw Failure(description: "Missing two-day calendar fixture")
        }
        selected.reconcile(with: day.captures, retainingWithin: week.visibleCaptures)
        try expect(selected.selectedIDs == [final.id], "Compact week exposes only visible checks to project keyboard shortcuts")
        destination = root.appendingPathComponent("CheckedVersion.zip")
        _ = try await transfer.export(selected.selectedCaptures(in: day.captures), store: store)
        let single = try Package(destination)
        try expect(single.items.count == 1 && single.items[0].isTask && single.items[0].id == final.id
                   && !single.summary.contains("First cover saved.") && !single.summary.contains("Plan the guide.")
                   && !single.summary.contains("Update the checklist."), "One checked version excludes its task attachment and sibling turns")

        selected.reconcile(with: week.visibleCaptures)
        try expect(selected.selectedIDs == [outside.id, final.id], "Widening the reader restores both previously checked dates")
        selected.reconcile(with: day.captures, retainingWithin: week.visibleCaptures)
        selected.selectAll(in: day.captures)
        try expect(selected.selectedIDs == Set(day.captures.map(\.id)) && !selected.selectedIDs.contains(outside.id),
                   "Select all in the sidebar selects just that day's visible items")
        selected.clear()
        selected.reconcile(with: week.visibleCaptures)
        try expect(selected.selectedIDs.isEmpty, "Clearing checks also clears offscreen selections before returning to the week")
        selected.toggle([outside, first])
        selected.reconcile(with: day.captures, retainingWithin: week.visibleCaptures)
        selected.reconcile(with: day.captures, retainingWithin: day.captures)
        selected.reconcile(with: week.visibleCaptures)
        try expect(selected.selectedIDs == [first.id], "Filtering out a checked offscreen item drops its old selection")

        let restored = try CaptureStore(root: storeURL)
        let visibility = CardArchiveVisibility(workspace: restored.workspace, records: restored.captures)
        let live = restored.captures.filter { !visibility.isArchived($0) }
        let projectCaptures = ProjectWorkspaceContents.captures(in: project, from: live)
        let document = try ProjectWorkspaceExport.document(project: project, captures: projectCaptures, store: restored,
            notes: "Only this project scratchpad.", scope: .project, workspace: restored.workspace)
        let zip = root.appendingPathComponent("WholeProject.zip")
        try await ProjectWorkspaceExport.export(document, to: zip)
        let complete = try Package(zip)
        try expect(complete.scope == "project" && Set(complete.items.map(\.id)) == initialIDs
                   && complete.summary.contains("Only this project scratchpad.")
                   && !complete.summary.contains("Unrelated item sentinel") && !complete.summary.contains("Archived item sentinel"),
                   "Project ZIP after restart includes all active project content")
        try expect(try complete.item(first.id).aiWork?.approval == approval && restored.currentCapture(id: first.id)?.aiApproval == approval,
                   "Reopen and full project export retain the exact approval and date")
        if let approved = restored.currentCapture(id: first.id) {
            try restored.setAIApproval(nil, for: approved, replacing: approval)
            try expect(!AIWorkFilter(approvedOnly: true).matches(approved) && !approved.bodyContains("client chose"),
                       "Removing approval clears the filter and reason search")
        }
        let ref = try complete.item(missing.id)
        try expect(ref.aiWork?.sourceConversationURL?.absoluteString == conversation && complete.summary.contains(chatLink),
                   "The whole project keeps the conversation link even for a file without historical bytes")
        let referenceText = try String(decoding: complete.contents(ref), as: UTF8.self)
        try expect(referenceText.contains("Historical file version unavailable") && referenceText.contains(conversation)
                   && ref.contentPath.hasSuffix(".txt"), "A missing historical file includes the original conversation in its reference")
        let plain = try complete.item(brief.id)
        try expect(try String(decoding: complete.contents(plain), as: UTF8.self) == "Plan the guide." && plain.aiWork?.assistantReply == nil,
                   "Prompt-only records remain exact and older records gain no invented response")

        let task = try complete.item(final.id), attachment = try complete.item(brief.id)
        try expect(try complete.contents(task) == finalBytes && task.isTask && task.projectName == project
                   && attachment.parentTaskID == task.id && attachment.projectName == project,
                   "Project filing, source, exact file and task attachment survive restart and export")

        guard let current = restored.currentCapture(id: final.id), let original = restored.managedURL(for: current) else {
            throw Failure(description: "Saved revision disappeared")
        }
        try firstBytes.write(to: original)
        let invalid = root.appendingPathComponent("ChangedVersion.zip")
        do {
            try await ProjectWorkspaceExport.export(document, to: invalid)
            throw Failure(description: "A different revision was incorrectly published")
        } catch CaptureStoreError.importVerificationFailed {
            try expect(!FileManager.default.fileExists(atPath: invalid.path), "A stable but incorrect file hash cannot produce a mislabeled ZIP")
        }
        try await verifySelectedProviders(in: root, state: state)
        try await verifyInputsAndHandoff(in: root)
        print("PASS: \(checks) AI work checks across calendar selection, task conversion, project assignment, reopen and extracted ZIP files.")
    }

    private static func verifyInputsAndHandoff(in root: URL) async throws {
        let archive = root.appendingPathComponent("input-library")
        let store = try CaptureStore(root: archive, repairArchiveOnOpen: false)
        let chat: [[String: Any]] = [["uuid": "thread-brief", "name": "Design brief",
            "chat_messages": [
                ["uuid": "ask", "sender": "human", "text": "Keep the gold wordmark.",
                 "attachments": [["file_name": "/private/fixtures/moodboard.png"]]],
                ["uuid": "answer", "parent_message_uuid": "ask", "sender": "assistant", "text": "Here is the brief.",
                 "created_at": "2026-11-19T10:00:00Z", "files": [["file_name": "not-an-input.png"]]]
            ]]]
        let preview = try ClaudeChatImport.parse(JSONSerialization.data(withJSONObject: chat))
        guard let imported = preview.conversations.first?.exchanges.first else { throw Failure(description: "Missing brief exchange") }
        let brief = try await capture(imported, in: store, project: "Brand")
        try expect(brief.aiWork?.recordedInputNames == ["moodboard.png"], "Keep only public human attachment labels, without directories")
        let figmaInput = "https://www.figma.com/make/ExampleKey/Map"
        var output = try receipt("deck", minute: 10, prompt: "Revise the deck using " + figmaInput, reply: "The deck is ready.",
                                 path: "pitch.md", bytes: Data("v1".utf8))
        output.recordedInputNames = ["notes.md"]
        let deck = try await capture(output, in: store, project: project)
        try store.linkAIInput(brief, to: deck)
        try store.linkAIInput(brief, to: deck)
        try expect(deck.aiWork?.confirmedInputIDs == [brief.id], "Independent tools link to a single exact capture")
        do { try store.linkAIInput(deck, to: brief); throw Failure(description: "Accepted a circular input chain") }
        catch CaptureStoreError.invalidOriginal {}
        do { try store.linkAIInput(deck, to: deck); throw Failure(description: "Accepted self input") }
        catch CaptureStoreError.invalidOriginal {}
        _ = try await store.importAIWork(output, projectName: project)
        try store.addFollowingPrompt("Try a square cover.", to: [deck.id])
        let later = try await capture(receipt("next", minute: 12, prompt: "Make a second revision.", reply: nil,
                                      path: "pitch.md", bytes: Data("v2".utf8)), in: store, project: project)
        try expect(later.aiWork?.confirmedInputIDs == nil && deck.aiWork?.confirmedInputIDs == [brief.id],
                   "A reimport retains the exact revision's manual inputs; a later revision has its own inputs")
        let reloaded = try CaptureStore(root: archive, repairArchiveOnOpen: false)
        try expect(reloaded.currentCapture(id: deck.id)?.aiWork?.confirmedInputIDs == [brief.id], "Exact input link survives reopen")
        let onlyDeck = try ProjectWorkspaceExport.document(project: nil, captures: [deck], store: store, scope: .selection)
        try expect(onlyDeck.items.first?.aiWork?.confirmedInputIDs == nil, "Exporting a card excludes linked cards outside the selection")
        let pair = try ProjectWorkspaceExport.document(project: nil, captures: [deck, brief], store: store, scope: .selection)
        try expect(pair.items.first(where: { $0.id == deck.id })?.aiWork?.confirmedInputIDs == [brief.id],
                   "Selecting both cards keeps the exact relationship in the ZIP manifest")
        try store.setAIApproval(AIWorkApproval(reason: "Chosen by the client"), for: deck, replacing: nil)
        guard var draft = AIWorkHandoffDraft(item: deck, versionNumber: 1, store: store) else { throw Failure(description: "Missing handoff") }
        try expect(!draft.text.contains("Linked by you:"), "Linked input descriptions require an explicit choice before sharing")
        draft.includeInputs = true
        try expect(draft.text.contains("Version 1") && draft.text.contains("notes.md") && draft.text.contains("Linked by you:")
                   && draft.text.contains("Chosen by the client") && !draft.text.contains("Try a square cover.")
                   && !draft.text.contains("codex://") && !draft.text.contains(workspacePath), "Handoff starts with selected version and explicit evidence")
        draft.brief = "Edited brief"
        try expect(draft.text.contains("Referenced in the prompt:") && draft.text.contains("/make/ExampleKey"),
                   "Editing the brief retains the recorded Figma reference as an independently selectable input")
        draft.constraints = "Keep the wordmark"; draft.nextQuestion = draft.followingPrompt ?? ""; draft.includeInputs = false
        draft.includeApproval = false; draft.includeSource = true
        try expect(draft.text.contains("Edited brief") && draft.text.contains("Keep the wordmark") && draft.text.contains("Try a square cover.")
                   && draft.text.contains("codex://threads/") && !draft.text.contains("Chosen by the client") && !draft.text.contains("notes.md") && !draft.text.contains("/make/ExampleKey"),
                   "The prepared handoff includes only selected sections and edited instructions")
        try store.moveToTrash(brief)
        try expect(store.currentCapture(id: brief.id) == nil && deck.aiWork?.confirmedInputIDs == [brief.id],
                   "Removing the source keeps the relationship restorable")
        guard let trashed = store.trashedCaptures.first(where: { $0.id == brief.id }) else {
            throw Failure(description: "Missing recoverable input")
        }
        try store.restoreFromTrash(trashed)
        try store.unlinkAIInput(brief.id, from: deck)
        try expect(deck.aiWork?.confirmedInputIDs == nil && store.currentCapture(id: brief.id) != nil, "Unlinking preserves the source card")
    }

    private static func verifySelectedProviders(in root: URL, state: AppState) async throws {
        let localProject = "Design handoff"
        try state.workspace.createProject(name: localProject, colorHex: "557F75")
        let file = root.appendingPathComponent("brief.txt")
        let makeBytes = Data("Make design handoff".utf8)
        try makeBytes.write(to: file)
        let draft = FigmaMakeImport(link: "https://www.figma.com/make/ExampleKey/Map",
            prompt: "Lay out the trail map.", file: file, mcpServerNames: "maps")
        let figma = try draft.receipt()
        let json = #"[{"uuid":"chat-a","name":"Trail guide","chat_messages":[{"uuid":"u","sender":"human","text":"Summarize the trail.","created_at":"2026-11-19T10:00:00Z"},{"uuid":"a","sender":"assistant","text":"Here is the route.","created_at":"2026-11-19T10:01:00Z","parent_message_uuid":"u"}]}]"#
        guard let claude = try ClaudeChatImport.parse(Data(json.utf8)).conversations.first?.exchanges.first else {
            throw Failure(description: "Missing Claude exchange")
        }
        let claudeBytes = Data("Claude route notes".utf8)
        try claudeBytes.write(to: file)
        let attachment = try await ClaudeChatImport.attachmentReceipt(for: claude.provenance(for: nil), file: file)
        for receipt in [figma, claude, attachment, figma, claude, attachment] {
            try await state.aiWorkSync.saveSelectedWork(receipt, project: localProject)
        }
        let items = state.store.captures.filter { $0.projectName == localProject }
        let groups = CaptureCardGroup.cards(from: items, groupAIThreads: true)
        try expect(items.count == 3 && groups.count == 2, "Selected providers group under separate threads after a replay")
        state.selectedDay = figma.occurredAt
        state.weekEndingDay = figma.occurredAt
        state.timelineAIWorkFilter = AIWorkFilter(mcpServer: "maps")
        let makeID = figma.provenance(for: figma.outputs[0]).captureID
        try expect(state.dailyCaptureSnapshot.captures.map(\.id) == [makeID]
            && state.weeklyCaptureSnapshot.visibleCaptures.map(\.id) == [makeID],
                   "Both calendars restrict cards and their selectable members to the matching MCP server")
        state.timelineAIWorkFilter.tool = "Claude"
        try expect(state.dailyCaptureSnapshot.captures.isEmpty, "Changing one refinement invalidates the calendar cache")
        state.timelineAIWorkFilter = AIWorkFilter()
        try expect(state.dailyCaptureSnapshot.captures.contains { $0.id == makeID }, "Clearing both refinements restores the card")
        guard let fileItem = items.first(where: { $0.aiWork?.source == "Claude" && $0.aiWork?.path != nil }) else {
            throw Failure(description: "Missing attached Claude file")
        }
        state.convertToTask(fileItem)
        try expect(fileItem.isTask && items.filter(\.isTask).count == 1, "Converting the attached Claude file keeps the other captures independent")
        let selectedURL = root.appendingPathComponent("Claude-selected.zip")
        let transfer = CaptionSelectionTransfer(clipboard: state.captureClipboard, chooseDestination: { _ in selectedURL },
            reviewDocument: { try await ProjectWorkspaceExport.prepareForReview($0).document })
        _ = try await transfer.export([fileItem], store: state.store)
        let selection = try Package(selectedURL)
        try expect(selection.items.count == 1 && selection.summary.contains("Summarize the trail.") &&
            !selection.summary.contains("Lay out the trail map.") && (try selection.contents(selection.items[0])) == claudeBytes,
            "A checked Claude attachment exports only its selected exchange and bytes")
        let doc = try ProjectWorkspaceExport.document(project: localProject, captures: items, store: state.store)
        let url = root.appendingPathComponent("Design-project.zip")
        try await ProjectWorkspaceExport.export(doc, to: url)
        let handoff = try Package(url)
        let makeFile = try handoff.item(figma.provenance(for: figma.outputs[0]).captureID)
        guard let makeLink = makeFile.aiWork?.sourceDeliverableURL,
              FigmaMakeImport.editorFile(makeLink.absoluteString)?.key == figma.threadID else {
            throw Failure(description: "The manifest lost the original Make file")
        }
        try expect(handoff.summary.contains("[Open file in Figma Make](<" + makeLink.absoluteString + ">)")
            && !selection.summary.contains(makeLink.absoluteString) && selection.items[0].aiWork?.sourceDeliverableURL == nil,
                   "The readable Make link matches the manifest and stays out of unrelated selections")
        try expect(makeFile.aiWork?.mcpServers == ["maps"] && handoff.summary.contains("MCP servers: maps")
            && !selection.summary.contains("MCP servers: maps"), "ZIP manifests and summaries retain only selected MCP provenance")
        try expect(try handoff.contents(makeFile) == makeBytes && handoff.items.count == 3 &&
            handoff.summary.contains("https://www.figma.com/make/ExampleKey") && handoff.summary.contains("Here is the route."),
            "Mixed project ZIP preserves the Make editor link, historical file bytes and Claude reply")
        try expect(Set(items.compactMap { WorkspaceQuery.sourceName($0) }) == ["Claude", "Figma Make"],
                   "Both imported sources are available to the source-app filter")

        var save = FigmaMakeImport(link: "https://www.figma.com/make/TiedRevisions/Route",
            prompt: "Draw the route.", occurredAt: Date(timeIntervalSince1970: 1_800_000_004),
            usesExplicitTime: true, file: file)
        try makeBytes.write(to: file)
        let first = try save.receipt()
        save.prompt = "Label the trailheads."
        save.occurredAt.addTimeInterval(20)
        let labeledBytes = Data("Route with trailhead labels".utf8)
        try labeledBytes.write(to: file)
        let second = try save.receipt()
        for receipt in [second, first, second, first] {
            try await state.aiWorkSync.saveSelectedWork(receipt, project: localProject)
        }
        let saves = state.store.captures.filter { $0.aiWork?.threadID == "TiedRevisions" }
        try expect(first.occurredAt == second.occurredAt && saves.count == 2,
                   "Two distinct exports from the same Make minute survive reverse import and replay")
        let tiedURL = root.appendingPathComponent("Make-revisions.zip")
        let tiedTransfer = CaptionSelectionTransfer(clipboard: state.captureClipboard, chooseDestination: { _ in tiedURL },
            reviewDocument: { try await ProjectWorkspaceExport.prepareForReview($0).document })
        _ = try await tiedTransfer.export(saves, store: state.store)
        let tied = try Package(tiedURL)
        let firstItem = try tied.item(first.provenance(for: first.outputs[0]).captureID)
        let secondItem = try tied.item(second.provenance(for: second.outputs[0]).captureID)
        try expect(try tied.contents(firstItem) == makeBytes && tied.contents(secondItem) == labeledBytes
            && firstItem.aiWork?.prompt == first.prompt && secondItem.aiWork?.prompt == second.prompt,
                   "Each same-minute revision exports its own exact bytes and prompt after its on-disk file was replaced")
    }
}
