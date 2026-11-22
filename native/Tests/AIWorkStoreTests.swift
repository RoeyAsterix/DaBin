import Foundation

@main
struct AIWorkStoreTests {
    private struct Failure: Error, CustomStringConvertible { let description: String }
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ passed: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !passed() { throw Failure(description: message) }
    }

    private static func row(_ id: String, _ path: String, _ operation: String, _ bytes: String? = nil) -> [String: Any] {
        var output = ["id": id, "path": path, "operation": operation]
        if let bytes { output["contentBase64"] = Data(bytes.utf8).base64EncodedString() }
        return output
    }

    private static func fields(_ turn: String, _ outputs: [[String: Any]], _ prompt: String) -> [String: Any] {
        ["schemaVersion": 1, "source": "Codex", "workspace": "/work/acme", "threadID": "thread-a",
         "threadTitle": "Acme planning", "turnID": turn, "occurredAt": "2026-11-17T10:00:00.123Z",
         "prompt": prompt, "outputs": outputs]
    }

    private static func decode(_ fields: [String: Any]) throws -> AIWorkReceipt {
        try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: fields))
    }

    @MainActor private static func rejected(_ fields: [String: Any], _ message: String) throws {
        try expect((try? decode(fields)) == nil, message)
    }

    @MainActor private static func validation() throws {
        let allTypes = AIWorkFileType.allCases
        let knownExtensions = allTypes.flatMap(\.extensions)
        try expect(Set(knownExtensions).count == knownExtensions.count, "Each file extension belongs to exactly one choice")
        for type in allTypes {
            for ext in type.extensions {
                try expect(AIWorkFileType.type(for: "Exports/Revision.02." + ext.uppercased()) == type,
                           "Every displayed extension matches the same type in a delivered path")
            }
        }
        try expect(AIWorkFileType.type(for: "images.jpg/proposal.PDF") == .pdf
            && AIWorkFileType.type(for: "photo.jpeg") == .jpeg && AIWorkFileType.type(for: "photo.jpeg.zip") == .zip,
                   "Classify the final filename and its real extension")
        try expect(AIWorkFileType.type(for: "Deliverables/README") == .other
            && AIWorkFileType.type(for: "Deliverables/sound.unknown") == .other,
                   "Unlisted and extensionless deliverables use the explicit Other choice")
        let prompt = "Use the shorter pricing section"
        let standard = fields("t1", [row("one", "reports/report.pdf", "created", "v1")], prompt)
        for invalid in ["/outside", "../private", "docs/../../private", "docs//a", "docs/.", "docs/\u{0000}"] {
            try rejected(fields("t1", [row("out", invalid, "updated")], prompt), "reject invalid relative path")
        }
        let duplicate = row("same", "report.pdf", "updated")
        try rejected(fields("t1", [duplicate, duplicate], prompt), "reject duplicate output IDs")
        try rejected(fields("t1", [row("a", "report.pdf", "deleted", "v1")], prompt), "reject deleted output with bytes")
        var changed = standard
        changed["workspace"] = "/work/../acme"
        try rejected(changed, "reject noncanonical workspace")
        changed = standard; changed["source"] = "unrecognized"
        try rejected(changed, "reject unsupported source")
        changed = standard; changed["prompt"] = String(repeating: "a", count: 128 * 1024 + 1)
        try rejected(changed, "limit prompt length")
        changed = standard; changed["assistantReply"] = String(repeating: "é", count: AIWorkMetadata.maximumReplyBytes / 2 + 1)
        try rejected(changed, "bound optional replies by UTF-8 byte length")
        changed["assistantReply"] = " \n "
        try rejected(changed, "empty replies must be represented by a missing field")
        try expect(try decode(standard).assistantReply == nil, "decode pre-conversation receipt")
        changed = standard; changed["schemaVersion"] = 9
        try rejected(changed, "reject newer schema")
        changed = standard; changed["occurredAt"] = "not-a-date"
        try rejected(changed, "reject invalid event date")
        var badData = row("one", "report.pdf", "created"); badData["contentBase64"] = "!"
        try rejected(fields("t1", [badData], prompt), "reject invalid base64")
        var fork = standard; fork["parentThreadID"] = "thread-a"
        try rejected(fork, "reject self-parent")
        fork["parentThreadID"] = "other"
        try expect(try decode(fork).parentThreadID == "other", "retain explicit parent thread")
    }

    @MainActor private static func storeChecks(_ root: URL) async throws {
        let sourceURL = root.appendingPathComponent("source")
        var store = try CaptureStore(root: sourceURL)
        let oldFields = fields("first", [row("draft", "docs/Proposal.pdf", "created", "draft bytes"),
                                         row("budget", "Budget.xls", "updated")], "Draft a proposal using quarterly rates")
        var withReply = oldFields
        withReply["assistantReply"] = "Revised the proposal.\nSee the attached draft."
        let first = try decode(withReply)
        let items = try await store.importAIWork(first, projectName: "Acme")
        try expect(items.count == 2 && store.captures.count == 2, "one capture per output; no duplicate prompt card")
        let draft = items[0], budget = items[1]
        try expect(try Data(contentsOf: store.managedURL(for: draft)!) == Data("draft bytes".utf8), "original is owned")
        try expect(budget.aiWork?.path == "Budget.xls" && budget.kind == .file && store.managedURL(for: budget) == nil, "metadata-only output has no saved bytes")
        let document = try ProjectWorkspaceExport.document(project: "Acme", captures: items, store: store)
        let exportedReference = document.items.first { $0.id == budget.id }
        try expect(exportedReference?.contentPath.hasSuffix(".txt") == true
            && exportedReference?.originalText?.contains(first.prompt) == true
            && exportedReference?.originalText?.contains("Historical file version unavailable") == true,
            "mixed project exports reference receipts alongside saved originals")
        let zip = root.appendingPathComponent("project.zip")
        try await ProjectWorkspaceExport.export(document, to: zip)
        try expect(FileManager.default.fileExists(atPath: zip.path), "mixed project ZIP is published")
        try expect(draft.originalText == nil && draft.aiWork?.prompt == first.prompt, "file keeps independent searchable prompt")
        try expect(draft.aiWork?.assistantReply == first.assistantReply && budget.aiWork?.assistantReply == first.assistantReply,
                   "each output retains the exact reply from its owning turn")
        try expect(draft.captureOrigin == .aiWork && !draft.captureOrigin.isAutomatic && !draft.permitsWebsitePreview,
                   "AI work stays outside automatic hour grouping and website preview")
        try expect(draft.capturedAt == first.occurredAt && draft.projectName == "Acme", "source event time and user project")
        try expect(CaptureSearch.groups(captures: items, query: "quarterly planning", filter: .all, includeContext: false)
            .flatMap(\.entries).count == 2, "prompt and thread title search returns both exact outputs")
        try store.convertToTask(draft)
        try store.setOrganization(draft, pinned: true, projectName: "Sales")
        let again = try await store.importAIWork(first, projectName: "Other")
        try expect(again.isEmpty && draft.projectName == "Sales" && draft.isTask && budget.projectName == "Acme", "replay preserves user edits and task scope")
        let oldReceipt = try decode(oldFields)
        let oldReplay = try await store.importAIWork(oldReceipt, projectName: nil)
        try expect(oldReplay.isEmpty && draft.aiWork?.assistantReply == first.assistantReply,
                   "legacy replay keeps the saved response and task conversion")
        try expect(oldReceipt.provenance(for: oldReceipt.outputs[0]).matchesReceipt(draft.aiWork!),
                   "new native receipts also recognize existing pre-response metadata")
        withReply["assistantReply"] = "A different purported answer."
        do {
            _ = try await store.importAIWork(decode(withReply), projectName: nil)
            throw Failure(description: "conflicting reply should fail")
        } catch CaptureStoreError.invalidOriginal {}

        let differentBytes = try decode(fields("first", [row("draft", "docs/Proposal.pdf", "created", "forged replacement")],
                                               first.prompt))
        do {
            _ = try await store.importAIWork(differentBytes, projectName: "Acme")
            throw Failure(description: "conflicting replay should fail")
        } catch CaptureStoreError.invalidOriginal {}
        try expect(try Data(contentsOf: store.managedURL(for: draft)!) == Data("draft bytes".utf8), "conflicting replay preserves saved bytes")
        let updated = try decode(fields("second", [row("draft", "docs/Proposal.pdf", "updated", "new version")], "Shorten pricing"))
        let newer = try await store.importAIWork(updated, projectName: "Acme")[0]
        try expect(newer.id != draft.id && newer.aiWork?.path == draft.aiWork?.path, "later turn with same path is a new version")
        try expect(try Data(contentsOf: store.managedURL(for: newer)!) == Data("new version".utf8)
            && Data(contentsOf: store.managedURL(for: draft)!) == Data("draft bytes".utf8), "both versions remain openable")
        var other = fields("first", [row("draft", "docs/Proposal.pdf", "updated")], "Independent work")
        other["threadID"] = "thread-b"
        let unrelated = try await store.importAIWork(decode(other), projectName: nil)[0]
        try expect(unrelated.id != draft.id && unrelated.aiWork?.threadID != draft.aiWork?.threadID, "scope turn and output IDs by thread")
        let promptOnly = try decode(fields("third", [], "https://example.com/one\nhttps://example.com/two"))
        let prompt = try await store.importAIWork(promptOnly, projectName: nil)
        try expect(prompt.count == 1 && prompt[0].kind == .text && prompt[0].originalText == promptOnly.prompt, "multiline links are one inert prompt")
        try store.moveToTrash(budget)
        store = try CaptureStore(root: sourceURL)
        let afterOpen = try await store.importAIWork(first, projectName: nil)
        try expect(afterOpen.isEmpty && store.trashedCaptures.map(\.id) == [budget.id], "reopening does not resurrect trashed output")

        let backup = root.appendingPathComponent("AI.dabinbackup")
        try store.exportBackup(to: backup)
        let restored = try CaptureStore(root: root.appendingPathComponent("restored"))
        _ = try restored.restoreBackup(from: backup)
        let restoredDraft = restored.currentCapture(id: draft.id)!
        try expect(restoredDraft.aiWork == draft.aiWork && restoredDraft.isTask && restoredDraft.projectName == "Sales"
            && restoredDraft.aiWork?.assistantReply == first.assistantReply && restoredDraft.aiWork?.occurredAt == draft.aiWork?.occurredAt,
                   "backup restores exact version, prompt, assistant reply, project and task")
        try expect(try Data(contentsOf: restored.managedURL(for: restoredDraft)!) == Data("draft bytes".utf8), "restored bytes agree with original")
        let replay = try await restored.importAIWork(updated, projectName: nil)
        try expect(replay.isEmpty && restored.captures.count == store.captures.count, "restored receipt replay is idempotent")
    }

    @MainActor private static func checkDeliverableContext(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        let legacy = try await store.importAIWork(decode(fields("discuss", [], "Have a discussion")), projectName: "Atlas")
        var receipt = try decode(fields("deliver", [row("cover", "cover.pdf", "updated")], "Export the cover"))
        receipt.precedingPrompts = ["An earlier discussion", "Use the alpine theme"]
        receipt.assistantReply = "The mountain cover is ready."
        let cards = try await store.importAIWork(receipt, projectName: "Atlas")
        guard let card = cards.first, let discussion = legacy.first else {
            throw Failure(description: "Missing deliverable fixture")
        }
        try expect(!discussion.showsWorkspaceCard && store.currentCapture(id: discussion.id) != nil,
                   "Older prompt-only imports remain stored without taking up a workspace card")
        try expect(card.bodyContains("alpine") && card.bodyContains("mountain") && !card.bodyContains("handout"),
                   "The file can be found through the preceding prompt and the actual reply")
        try store.addFollowingPrompt("Use this for the handout", to: [card.id])
        try expect(card.bodyContains("handout"), "A new follow-up invalidates the file's existing search index")
        let project = try ProjectWorkspaceExport.document(project: "Atlas", captures: [card], store: store, workspace: store.workspace)
        try expect(project.items.count == 1 && project.items[0].aiWork?.previousPrompt == "Use the alpine theme"
            && project.items[0].aiWork?.followingPrompt == "Use this for the handout"
            && project.summary.contains("Export the cover") && !project.summary.contains("An earlier discussion"),
                   "A project ZIP carries the file's bounded conversation without reviving old chat-only cards")
        try store.convertToTask(discussion)
        try expect(discussion.showsWorkspaceCard, "An older prompt deliberately turned into a task stays visible")
    }

    @MainActor private static func mcpBackfill(_ root: URL) async throws {
        let store = try CaptureStore(root: root)
        var fields = fields("one", [], "Make a schedule")
        fields["source"] = "Claude"
        fields["workspace"] = "/Claude"
        var imported = try await store.importAIWork(decode(fields), projectName: "Calendar")
        let original = imported[0]
        try store.convertToTask(original)
        var attachment = fields
        attachment["outputs"] = [row("doc", "schedule.txt", "saved", "Monday")]
        imported = try await store.importAIWork(decode(attachment), projectName: "Calendar")
        let document = imported[0]
        fields["mcpServers"] = ["linear", "figma", "linear"]
        let decoded = try decode(fields)
        try expect(decoded.mcpServers == ["figma", "linear"], "normalize genuine duplicated server names")
        imported = try await store.importAIWork(decoded, projectName: "Elsewhere")
        try expect(imported.isEmpty && original.isTask && original.projectName == "Calendar" &&
            document.aiWork?.mcpServers == decoded.mcpServers && original.aiWork?.mcpServers == decoded.mcpServers,
            "replaying the prompt enriches previous attachments without changing tasks or projects")
        attachment["outputs"] = [row("csv", "schedule.csv", "saved", "date")]
        imported = try await store.importAIWork(decode(attachment), projectName: nil)
        try expect(imported[0].aiWork?.mcpServers == decoded.mcpServers, "new attachments inherit established turn provenance")
        let reopened = try CaptureStore(root: root)
        try expect(reopened.currentCapture(id: original.id)?.aiWork?.mcpServers == decoded.mcpServers &&
            reopened.currentCapture(id: document.id)?.aiWork?.mcpServers == decoded.mcpServers,
            "server enrichment survives reopening with unchanged capture IDs")
        attachment["mcpServers"] = ["https://private.example/path"]
        try rejected(attachment, "paths and URLs are not server identifiers")
        attachment["mcpServers"] = Array(repeating: "server", count: 65)
        try rejected(attachment, "server lists are bounded")
    }

    @MainActor private static func recovery(_ root: URL) async throws {
        for point in ImportCheckpoint.allCases {
            let path = root.appendingPathComponent(point.rawValue)
            let receipt = try decode(fields("interrupted", [row("a", "one.txt", "created", "first"),
                                                            row("b", "two.txt", "created", "second")], "Write two files"))
            var store = try CaptureStore(root: path)
            var checkpoints = 0
            store.failureInjector = { checkpoint in
                if checkpoint == point {
                    checkpoints += 1
                    if checkpoints == 2 { throw CaptureStoreError.injectedInterruption }
                }
            }
            var received: [UUID] = []
            do {
                _ = try await store.importAIWork(receipt, projectName: "QA", didImport: { received.append($0.id) })
                throw Failure(description: "interruption did not fire")
            } catch CaptureStoreError.injectedInterruption {}
            try expect(received == [receipt.provenance(for: receipt.outputs[0]).captureID], "committed prefix was delivered for preview and indexing")
            store = try CaptureStore(root: path)
            _ = try await store.importAIWork(receipt, projectName: "QA")
            try expect(store.captures.count == 2 && Set(store.captures.map(\.id)).count == 2, "partial turn retries once at \(point)")
            for capture in store.captures {
                let bytes = try Data(contentsOf: store.managedURL(for: capture)!)
                try expect(bytes == Data((capture.aiWork?.outputID == "a" ? "first" : "second").utf8)
                    && capture.aiWork?.prompt == "Write two files", "recover original and provenance together")
            }
        }
        let renamedStore = try CaptureStore(root: root.appendingPathComponent("renamed"))
        let initial = fields("partial", [row("a", "one.txt", "created", "first"),
                                         row("b", "two.txt", "created", "second")], "Two outputs")
        var allowCommit = true
        do {
            _ = try await renamedStore.importAIWork(decode(initial), projectName: nil,
                didImport: { _ in allowCommit = false }, commitGuard: { allowCommit })
            throw Failure(description: "expected partial import")
        } catch CaptureStoreError.captureCancelled {}
        var renamed = initial
        renamed["threadTitle"] = "A better title"
        let resumed = try await renamedStore.importAIWork(decode(renamed), projectName: nil)
        try expect(resumed.count == 1 && resumed[0].aiWork?.threadTitle == "A better title"
            && renamedStore.captures.count == 2
            && renamedStore.captures.first(where: { $0.aiWork?.outputID == "a" })?.aiWork?.threadTitle == "Acme planning",
            "renaming a thread allows partial import to resume and preserves earlier receipt titles")

        let store = try CaptureStore(root: root.appendingPathComponent("cancelled"))
        let receipt = try decode(fields("cancelled", [row("a", "one.txt", "created", "one")], "Write"))
        var checks = 0
        do {
            _ = try await store.importAIWork(receipt, projectName: nil, commitGuard: { checks += 1; return checks == 1 })
            throw Failure(description: "expected cancelled import")
        } catch CaptureStoreError.captureCancelled {}
        try expect(store.captures.isEmpty, "pausing before commit cancels the staged file")
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinAIWorkStore-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try validation()
        try await storeChecks(root)
        try await checkDeliverableContext(root.appendingPathComponent("delivery-context"))
        try await mcpBackfill(root.appendingPathComponent("mcp"))
        try await recovery(root.appendingPathComponent("recovery"))
        print("PASS: \(checks) AI receipt validation, search, version, deduplication, backup and crash recovery checks.")
    }
}
