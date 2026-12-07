import Foundation

@main
struct ClaudeChatImportTests {
    struct Failure: Error { let message: String }

    static func require(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try condition() else { throw Failure(message: label) }
    }

    private static func message(_ id: String, _ sender: String, _ text: String, at timestamp: String = "2026-03-12T10:09:08.123456+00:00", parent: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["uuid": id, "sender": sender, "text": text, "created_at": timestamp]
        if let parent { row["parent_message_uuid"] = parent }
        return row
    }

    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dabin-claude-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var first = message("answerA", "assistant", "Legacy raw text must not leak", parent: "askA")
        first["content"] = [["type": "thinking", "text": "private block"],
                            ["type": "text", "text": "Here is the cover."],
                            ["type": "tool_result", "text": "Internal tool data"],
                            ["type": "mcp_tool_use", "name": "get_file", "server_name": "figma"],
                            ["type": "tool_use", "name": "mcp__calendar__add_event"],
                            ["type": "tool_use", "name": "mcp__calendar__add_event"],
                            ["type": "tool_use", "name": "draw", "server_name": "unverified"],
                            ["type": "mcp_tool_listing", "server_name": "unused"]]
        var hidden = message("hidden", "assistant", "Private raw fallback", parent: "askA")
        hidden["content"] = [["type": "thinking", "text": "private block"]]
        let messages: [[String: Any]] = [
            message("askA", "human", "Paint the cover."), message("askB", "human", "Change the color."),
            first, message("answerB", "assistant", "Blue version.", at: "2026-03-12T10:10:00Z", parent: "askB"),
            message("branch", "assistant", "Another cover.", parent: "askA"),
            message("askC", "human", "Legacy prompt."), message("answerC", "assistant", "Legacy reply."),
            message("unfinished", "human", "Still working."), message("orphan", "assistant", "Unrelated.", parent: "absent"),
            hidden, message("future", "human", "Unanswered prompt")
        ]
        let fixture: [[String: Any]] = [
            ["uuid": "thread", "name": "Cover\nproject", "chat_messages": messages],
            ["uuid": "empty", "name": "Empty", "chat_messages": []],
            ["uuid": "other", "name": "Second", "chat_messages": [
                message("ask", "human", "Independent."), message("answerA", "assistant", "Independent reply.")]]
        ]
        let data = try JSONSerialization.data(withJSONObject: fixture)
        let file = folder.appendingPathComponent("conversations.json")
        try data.write(to: file)
        let parsed = try await ClaudeChatImport.open(file)
        try require(parsed.conversations.count == 2 && parsed.skippedReplies == 2, "only completed visible exchanges are eligible")
        let chat = try unwrap(parsed.conversations.first(where: { $0.id == "thread" }))
        try require(chat.title == "Cover project" && chat.exchanges.count == 4, "stable thread title; branch and legacy turns")
        let a = try unwrap(chat.exchanges.first(where: { $0.turnID == "answerA" }))
        let b = try unwrap(chat.exchanges.first(where: { $0.turnID == "answerB" }))
        try require(Set(a.mcpServers ?? []) == ["calendar", "figma"] && b.mcpServers == nil,
                    "only explicit server calls from the owning reply are filterable")
        try require(a.prompt == "Paint the cover." && a.assistantReply == "Here is the cover." && a.outputs.isEmpty, "explicit parent; public text only; no invented artifact")
        try require(b.prompt == "Change the color." && a.occurredAt < b.occurredAt, "dates and alternate branches")
        try require(chat.exchanges.first(where: { $0.turnID == "branch" })?.prompt == a.prompt, "regenerated answers map to the same actual parent")
        try require(chat.exchanges.first(where: { $0.turnID == "answerC" })?.prompt == "Legacy prompt.", "linear older export")
        let another = try unwrap(parsed.conversations.first(where: { $0.id == "other" })?.exchanges.first)
        let duplicateTitle = ClaudeChatImport.Conversation(id: "same-title-other", title: chat.title, exchanges: [another])
        let conversations = parsed.conversations + [duplicateTitle]
        let visibleScope = ClaudeImportChatSelection(conversations: conversations, query: " COVER ", selected: ["other"])
        try require(Set(visibleScope.visible.map(\.id)) == ["thread", "same-title-other"],
                    "chat title search ignores case and padding while preserving separate conversation identities")
        try require(visibleScope.hiddenSelectionCount == 1,
                    "selected chats hidden by a title search remain explicitly countable")
        let selectingShown = visibleScope.selectingVisible(true)
        try require(selectingShown == ["thread", "same-title-other", "other"],
                    "Select shown adds only matching IDs and preserves the previous selection")
        let clearingShown = ClaudeImportChatSelection(conversations: conversations, query: "cover", selected: selectingShown)
        try require(clearingShown.selectingVisible(false) == ["other"],
                    "Clear shown never clears a different hidden chat")
        let emptySearch = ClaudeImportChatSelection(conversations: conversations, query: "does not match", selected: selectingShown)
        try require(emptySearch.visible.isEmpty && emptySearch.selectingVisible(true) == selectingShown
                    && emptySearch.selectingVisible(false) == selectingShown && emptySearch.hiddenSelectionCount == 3,
                    "empty results do not silently select or clear anything")
        let allChats = ClaudeImportChatSelection(conversations: conversations, query: " \n ", selected: ["other", "old-export-id"])
        try require(allChats.visible.count == 3 && allChats.selectedIDs == ["other"],
                    "blank search shows all chats and stale IDs from another export are excluded")
        try require(allChats.selectingVisible(false).isEmpty,
                    "clearing all shown chats empties the current export selection")
        try await testDateScopedSelection(in: folder)
        try require(a.provenance(for: nil).captureID != another.provenance(for: nil).captureID, "same message IDs in distinct chats have separate capture identities")
        try require(a.workspace == "/Claude" && a.source == "Claude", "Claude source identity")
        let zip = folder.appendingPathComponent("export.zip")
        try Data("unrelated account metadata".utf8).write(to: folder.appendingPathComponent("users.json"))
        let zipper = Process()
        zipper.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipper.currentDirectoryURL = folder
        zipper.arguments = ["-q", zip.path, "users.json", "conversations.json"]
        try zipper.run()
        zipper.waitUntilExit()
        try require(zipper.terminationStatus == 0, "create test export ZIP")
        let zipped = try await ClaudeChatImport.open(zip)
        try require(zipped.conversations.map(\.id) == parsed.conversations.map(\.id), "direct official-style ZIP")
        let store = try CaptureStore(root: folder.appendingPathComponent("archive"))
        let inserted = try await store.importAIWork(a, projectName: "Atlas")
        let firstID = try unwrap(inserted.first?.id)
        let replay = try await store.importAIWork(a, projectName: nil)
        try require(replay.isEmpty && store.currentCapture(id: firstID)?.projectName == "Atlas", "repeat export preserves organization")
        let pdf = folder.appendingPathComponent("Cover.pdf")
        let original = Data("%PDF-test first version".utf8)
        try original.write(to: pdf)
        let attachment = try await ClaudeChatImport.attachmentReceipt(for: a.provenance(for: nil), file: pdf)
        try require(attachment.mcpServers == a.mcpServers, "attached files inherit their actual exchange's MCP names")
        try require(attachment.outputs.first?.contentBase64 == original && attachment.outputs.first?.operation == "saved", "exact user-supplied attachment bytes")
        let stored = try await store.importAIWork(attachment, projectName: "Atlas")
        let attachmentReplay = try await store.importAIWork(attachment, projectName: nil)
        try require(stored.count == 1 && attachmentReplay.isEmpty, "attachment reimport deduplicates")
        let changed = Data("%PDF-new".utf8)
        try changed.write(to: pdf)
        let next = try await ClaudeChatImport.attachmentReceipt(for: b.provenance(for: nil), file: pdf)
        let nextItems = try await store.importAIWork(next, projectName: "Atlas")
        try require(nextItems.first?.id != stored.first?.id, "same filename in a later exchange keeps a distinct version")
        let old = try unwrap(stored.first)
        let managed = try unwrap(store.managedURL(for: old))
        try require(try Data(contentsOf: managed) == original, "saved bytes survive newer attachment")
        try require(AIWorkDownloadAvailability(capture: old) == .saved, "Claude retained attachments expose the saved-file download action")
        let downloaded = folder.appendingPathComponent("Downloaded-Cover.pdf")
        let expected = try unwrap(AIWorkFileRetention(capture: old).expectedVerification)
        try AIWorkDownloadSource.saved(managed, expected: expected).writeCopy(filename: "Cover.pdf", to: downloaded)
        try require(try Data(contentsOf: downloaded) == original, "Claude download exports retained bytes after the source file changes")
        let duplicate = try await ClaudeChatImport.attachmentReceipt(for: a.provenance(for: nil), file: pdf)
        do {
            _ = try await store.importAIWork(duplicate, projectName: "Atlas")
            throw Failure(message: "conflicting attachment replaced prior revision")
        } catch CaptureStoreError.invalidOriginal {}
        let corrupt = folder.appendingPathComponent("corrupt.zip")
        try Data("bad zip".utf8).write(to: corrupt)
        do {
            _ = try await ClaudeChatImport.open(corrupt)
            throw Failure(message: "invalid ZIP accepted")
        } catch CaptureStoreError.invalidOriginal {}
        let badDate = [["uuid": "thread", "chat_messages": [
            message("ask", "human", "Hello"), message("reply", "assistant", "Hi", at: "invalid")
        ]]]
        let invalid = try ClaudeChatImport.parse(JSONSerialization.data(withJSONObject: badDate))
        try require(invalid.conversations.isEmpty && invalid.skippedReplies == 1, "never mint a date for a malformed reply")
        print("PASS: Claude chat ZIP and JSON parsing, date-scoped chat/exchange selection and persistence, explicit filtered chat selection, source scoping, reply attribution, version attachment and replay")
    }

    /// Exercise real parsed replies and a retained attachment through the same
    /// selectedChats snapshot used by the import action, including both day edges.
    @MainActor private static func testDateScopedSelection(in folder: URL) async throws {
        let calendar = Calendar.current
        func day(_ value: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) throws -> Date {
            try unwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: value,
                                                          hour: hour, minute: minute, second: second)))
        }
        let formatter = ISO8601DateFormatter()
        func exchange(_ id: String, replyAt: Date, promptAt: Date? = nil) -> [[String: Any]] {
            [message(id + "-ask", "human", "Prompt for " + id,
                     at: formatter.string(from: promptAt ?? replyAt)),
             message(id + "-reply", "assistant", "Reply for " + id,
                     at: formatter.string(from: replyAt), parent: id + "-ask")]
        }
        let start = try day(2)
        let end = try day(4)
        let fixture: [[String: Any]] = [
            ["uuid": "mixed", "name": "Mixed dates", "chat_messages":
                exchange("before", replyAt: start.addingTimeInterval(-1))
                + exchange("first", replyAt: start, promptAt: start.addingTimeInterval(-3600))
                + exchange("last", replyAt: end.addingTimeInterval(-1))
                + exchange("after", replyAt: end)],
            ["uuid": "hidden-title", "name": "Different title", "chat_messages":
                exchange("hidden", replyAt: try day(3, hour: 12))],
            ["uuid": "outside-dates", "name": "Mixed old conversation", "chat_messages":
                exchange("old", replyAt: try day(1, hour: 12))]
        ]
        let preview = try ClaudeChatImport.parse(JSONSerialization.data(withJSONObject: fixture))
        let dates = AIImportDates(since: start, until: end)
        let scope = ClaudeImportChatSelection(conversations: preview.conversations, query: "Mixed",
            selected: ["mixed", "hidden-title", "outside-dates", "stale-id"], dates: dates)
        try require(scope.visible.map(\.id) == ["mixed"],
                    "date scope excludes a title-matching chat with no eligible replies")
        try require(scope.visible.first?.exchanges.map(\.turnID) == ["first-reply", "last-reply"],
                    "date scope includes both local calendar days but excludes replies before and after the range")
        try require(scope.selectedIDs == ["mixed", "hidden-title"] && scope.selectedExchangeCount == 3,
                    "import counts include only selected in-range chats and exchanges")
        try require(scope.hiddenSelectionCount == 1 && scope.dateExcludedSelectionCount == 1,
                    "text-hidden importable selection and date-excluded selection are separate signals")
        try require(scope.selectingVisible(false) == ["hidden-title", "outside-dates"],
                    "Clear shown preserves distinct date-excluded and title-hidden choices without importing them together")
        let selected = scope.selectedChats
        try require(Set(selected.flatMap { $0.exchanges.map(\.turnID) }) == ["first-reply", "last-reply", "hidden-reply"],
                    "the import snapshot never includes hidden exchanges outside the chosen dates")
        let none = ClaudeImportChatSelection(conversations: preview.conversations, query: "", selected: ["outside-dates"], dates: dates)
        try require(none.selectedChats.isEmpty && none.selectedExchangeCount == 0 && none.hiddenSelectionCount == 0,
                    "a wholly date-excluded selection cannot enable an import or masquerade as a hidden search selection")
        let narrowed = ClaudeImportChatSelection(conversations: preview.conversations, query: "", selected: scope.selected,
                                                dates: AIImportDates(since: end, until: try day(5)))
        try require(narrowed.selectedChats.flatMap { $0.exchanges }.map(\.turnID) == ["after-reply"],
                    "changing the range recomputes the eligible reply subset of an already-selected chat")
        try require(Set(selected.flatMap { $0.exchanges.map(\.turnID) }) == ["first-reply", "last-reply", "hidden-reply"],
                    "the confirmed import snapshot remains fixed if a later date selection is created")

        let archive = try CaptureStore(root: folder.appendingPathComponent("date-scope-archive"))
        for chat in selected {
            for receipt in chat.exchanges { _ = try await archive.importAIWork(receipt, projectName: "Date range") }
        }
        let retainedReceipt = try unwrap(selected.first(where: { $0.id == "mixed" })?.exchanges.last)
        let file = folder.appendingPathComponent("Date-scoped.txt")
        let bytes = Data("File from the final included reply.".utf8)
        try bytes.write(to: file)
        let attachment = try await ClaudeChatImport.attachmentReceipt(for: retainedReceipt.provenance(for: nil), file: file)
        _ = try await archive.importAIWork(attachment, projectName: "Date range")
        let reloaded = try CaptureStore(root: archive.root)
        try require(reloaded.captures.count == 4
                    && Set(reloaded.captures.compactMap { $0.aiWork?.turnID }) == ["first-reply", "last-reply", "hidden-reply"],
                    "only the filtered replies and their explicitly attached file persist after reload")
        let savedFile = try unwrap(reloaded.captures.first { $0.aiWork?.turnID == "last-reply" && AIWorkFileTransfer.representsFile($0) })
        let savedURL = try unwrap(reloaded.managedURL(for: savedFile))
        try require(try Data(contentsOf: savedURL) == bytes,
                    "a date-filtered attachment keeps its exact retained bytes and producing reply")
    }

    static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(message: "unexpected missing value") }
        return value
    }
}
