import Foundation

@main
struct CodexRolloutReaderTests {
    typealias Object = [String: Any]
    static let day = "2025-09-01T12:00:00Z"
    static let epoch = 1_756_728_000

    struct Failure: Error, CustomStringConvertible { let description: String }
    static func expect(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: message) }
    }

    static func row(_ kind: String, _ payload: Object) -> Object {
        ["timestamp": day, "type": kind, "payload": payload]
    }

    static func metadata(_ workspace: URL, _ additions: Object = [:]) -> Object {
        let fields: Object = ["id": "thread", "timestamp": day, "cwd": workspace.path, "source": "cli"]
        return row("session_meta", fields.merging(additions) { _, new in new })
    }

    static func event(_ type: String, _ additions: Object = [:]) -> Object {
        row("event_msg", ["type": type].merging(additions) { _, new in new })
    }

    static func start(_ id: String, _ time: Int = epoch) -> Object {
        event("task_started", ["turn_id": id, "started_at": time])
    }

    static func end(_ id: String) -> Object { event("task_complete", ["turn_id": id]) }
    static func prompt(_ text: String) -> Object { event("user_message", ["message": text]) }

    static func patch(_ id: String, _ changes: Object, _ status: String = "completed") -> Object {
        event("patch_apply_end", ["turn_id": id, "status": status, "success": status == "completed", "changes": changes])
    }

    static func bytes(_ rows: [Object]) throws -> Data {
        var output = Data()
        for row in rows {
            output.append(try JSONSerialization.data(withJSONObject: row))
            output.append(10)
        }
        return output
    }

    static func read(_ input: Data, workspace: URL, since: Date? = nil) async throws -> [AIWorkReceipt] {
        let path = workspace.appendingPathComponent(UUID().uuidString + ".jsonl")
        try input.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        var result: [AIWorkReceipt] = []
        try await CodexRolloutReader.read(file: file, workspace: workspace.path, since: since) { result.append($0) }
        return result
    }

    static func classic(_ workspace: URL) async throws {
        let alias = workspace.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: workspace.deletingLastPathComponent())
        let proposal = workspace.appendingPathComponent("draft.md")
        try Data("current unrelated bytes".utf8).write(to: proposal)
        let rows = [metadata(workspace), start("one"), event("user_message", ["message": "Create the proposal.",
                        "local_images": ["/user/private/reference.png", "/user/private/reference.png"]]), prompt("Use Markdown."),
                    patch("one", ["draft.md": ["type": "add", "content": "original"],
                                  "报告 \"one\".md": ["type": "add", "content": "unicode"],
                                  "old": ["type": "update", "move_path": "new", "unified_diff": "patch"],
                                  "../out": ["type": "add", "content": "external"],
                                  "outside/secret": ["type": "add", "content": "linked outside"]]),
                    patch("one", ["draft.md": ["type": "update", "unified_diff": "..."]]),
                    patch("one", ["not-written": ["type": "add", "content": "fiction"]], "declined"),
                    patch("another", ["wrong-turn": ["type": "add", "content": "other"]]),
                    row("response_item", ["type": "message", "role": "user", "content": ["hidden system context"]]),
                    end("one"), start("two", epoch + 100), prompt("Continue tomorrow."), end("two")]
        let data = try bytes(rows)
        let turns = try await read(data, workspace: workspace)
        try expect(turns.count == 2 && turns[0].prompt == "Create the proposal.\n\nUse Markdown.", "Keep genuine user messages")
        try expect(turns[0].recordedInputNames == ["reference.png"] && turns[1].recordedInputNames == nil,
                   "Input labels come only from this turn and hide source directories")
        let outputs = Dictionary(uniqueKeysWithValues: turns[0].outputs.map { ($0.path, $0) })
        try expect(Set(outputs.keys) == ["draft.md", "报告 \"one\".md", "old", "new"], "Keep only successful workspace changes")
        try expect(outputs["draft.md"]?.operation == "created" && outputs["draft.md"]?.contentBase64 == nil,
                   "An edit clears exact creation bytes in that turn")
        try expect(outputs["draft.md"]?.id == "ba564c406f82992fdf8d18997914d0e6aa0057ffa6dd74b14a8802c857a9c795",
                   "File ID matches the previous Codex exporter")
        try expect(outputs["报告 \"one\".md"]?.id == "d8baee846ccb8e92e59d5df1ba10eff8dc212cb3776ebf75c6e39bffc7d5be59"
                    && outputs["报告 \"one\".md"]?.contentBase64 == Data("unicode".utf8), "Unicode and quoted path identity")
        try expect(outputs["old"]?.operation == "deleted" && outputs["new"]?.operation == "updated", "Track moves")
        let recent = try await read(data, workspace: workspace, since: Date(timeIntervalSince1970: Double(epoch + 1)))
        try expect(recent.map(\.turnID) == ["two"] && recent[0].outputs.isEmpty, "Honor capture cutoff and prompt-only tasks")
        try expect(try await read(Data(data.dropLast()), workspace: workspace).map(\.turnID) == ["one"],
                   "An append without its final newline cannot commit a turn")

        let legacy = try bytes([metadata(workspace, ["source": "mcp"]), event("turn_started", ["turn_id": "early"]),
                                prompt("Old version"), event("patch_apply_end", ["success": true, "changes":
                                    ["legacy": ["type": "add", "content": "reported"]]]),
                                event("turn_complete", ["turn_id": "early"])])
        let early = try await read(legacy, workspace: workspace)
        try expect(early.count == 1 && early[0].outputs.first?.path == "legacy"
                   && early[0].occurredAt == Date(timeIntervalSince1970: Double(epoch)), "Legacy source timestamps and successful patches")
    }

    static func privacy(_ workspace: URL) async throws {
        let other = workspace.deletingLastPathComponent()
        let normal = [start("one"), prompt("Do not cross scopes"), end("one")]
        for header in [metadata(other), metadata(workspace, ["source": ["subagent": "review"]]),
                       metadata(workspace, ["parent_thread_id": "agent-parent"]), metadata(workspace, ["history_mode": "future"])] {
            try expect(try await read(bytes([header] + normal), workspace: workspace).isEmpty, "Reject unsupported or foreign sessions")
        }
        let fork = metadata(workspace, ["forked_from_id": "private-parent"])
        let history = [fork, start("inherited", epoch - 1), prompt("Inherited prompt"), end("inherited"),
                       start("ambiguous"), prompt("Same second as fork"), end("ambiguous"),
                       event("task_started", ["turn_id": "unstamped"]), prompt("Rewritten timestamp"), end("unstamped"),
                       start("child", epoch + 10), prompt("Child-only prompt"), end("child")]
        let owned = try await read(bytes(history), workspace: workspace)
        try expect(owned.map(\.turnID) == ["child"] && owned[0].parentThreadID == "private-parent", "Exclude inherited fork inputs")

        let switched = [fork, metadata(other, ["id": "private-parent"]), start("elsewhere", epoch + 15),
                        prompt("Other project"), end("elsewhere"), row("turn_context", ["cwd": workspace.path]),
                        start("owned", epoch + 20), prompt("Local cover"),
                        row("turn_context", ["turn_id": "unrelated", "cwd": other.path]), end("owned"),
                        start("following", epoch + 25), prompt("Export it"), end("following")]
        let scoped = try await read(bytes(switched), workspace: workspace)
        try expect(scoped.map(\.turnID) == ["owned", "following"] && scoped.allSatisfy { $0.threadTitle == "Local cover" },
                   "Fork header workspace switches and unrelated turn contexts respect the chosen project's scope and title")
        let file = workspace.appendingPathComponent("scoped-fork.jsonl")
        try bytes(switched).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var replay = CodexVisibleHistory()
        _ = try CodexRolloutReader.readVisible(file: handle, workspace: workspace.path, threadID: "thread",
                                               since: nil, into: &replay)
        try expect(replay.messages.map(\.text) == ["Local cover", "Export it"],
                   "Opening the original uses the same project and turn ownership as saved cards")

        let changing = [metadata(workspace), start("mixed"), row("turn_context", ["turn_id": "mixed", "cwd": other.path]),
                        prompt("Foreign input"), row("turn_context", ["turn_id": "mixed", "cwd": workspace.path]), end("mixed"),
                        start("stopped"), prompt("Abort"), event("turn_aborted", ["turn_id": "stopped"]), end("stopped"),
                        start("error"), prompt("Failed"), event("turn_complete", ["turn_id": "error", "error": ["message": "failure"]]),
                        row("turn_context", ["cwd": other.path]), start("previous-scope"), prompt("Outside first"),
                        row("turn_context", ["turn_id": "previous-scope", "cwd": workspace.path]), end("previous-scope"),
                        start("kept"), prompt("Keep"), end("kept")]
        try expect(try await read(bytes(changing), workspace: workspace).map(\.turnID) == ["kept"],
                   "A foreign, aborted, or unsuccessful turn cannot create a record")
        var broken = try bytes([metadata(workspace), start("interrupted"), prompt("Before corrupt record")])
        broken.append(Data("invalid json\n".utf8))
        broken.append(try bytes([end("interrupted"), start("good"), prompt("After gap"), end("good")]))
        try expect(try await read(broken, workspace: workspace).map(\.turnID) == ["good"], "Discard ambiguous work, resume at the next turn")
    }

    static func paginated(_ workspace: URL) async throws {
        func item(_ owner: String, _ fields: Object) -> Object {
            event("item_completed", ["thread_id": owner, "turn_id": "one", "item": fields])
        }
        let rows = [metadata(workspace, ["source": ["custom": "chatgpt"], "history_mode": "paginated",
                                          "forked_from_id": "parent"]), start("one"),
                    item("parent", ["type": "UserMessage", "content": [["type": "text", "text": "parent"]]]),
                    item("thread", ["type": "UserMessage", "content": [["type": "text", "text": "Save me"]]]),
                    prompt("legacy duplicate"), item("thread", ["type": "FileChange", "status": "completed",
                          "changes": ["draft.md": ["type": "add", "content": "first"]]]),
                    item("thread", ["type": "FileChange", "status": "failed", "changes": ["wrong": ["type": "delete"]]]),
                    item("thread", ["type": "CommandExecution", "command": "touch guessed.pdf"]), end("one")]
        let result = try await read(bytes(rows), workspace: workspace)
        try expect(result.count == 1 && result[0].prompt == "Save me" && result[0].outputs.map(\.path) == ["draft.md"],
                   "Only the owning thread's completed user and file items count")
    }

    static func assistantReplies(_ workspace: URL) async throws {
        let text = "Here is the cover.\n\n**Atlas** — version 2."
        func complete(_ id: String, _ message: String) -> Object {
            event("task_complete", ["turn_id": id, "last_agent_message": message])
        }
        func agent(_ text: String, phase: String? = nil) -> Object {
            var message: Object = ["message": text]
            if let phase { message["phase"] = phase }
            return event("agent_message", message)
        }
        let legacy = [
            metadata(workspace), start("old"), prompt("Build"), complete("old", text),
            start("explicit"), prompt("Edit"), agent("Working", phase: "commentary"), agent(text, phase: "final_answer"),
            event("task_complete", ["thread_id": "elsewhere", "turn_id": "explicit", "last_agent_message": "foreign"]),
            event("agent_reasoning", ["text": "private reasoning"]), end("explicit"),
            start("confirmed"), prompt("Again"), agent(text), complete("confirmed", text),
            start("progress"), prompt("Plan"), agent("Working", phase: "commentary"), complete("progress", "Working"),
            start("ambiguous"), prompt("Plan"), agent("Maybe"), end("ambiguous"),
            start("missing"), prompt("Keep the prompt"), row("response_item", ["type": "message", "role": "assistant",
               "content": [["type": "output_text", "text": "unfiltered model data"]]]), end("missing"),
            start("cancelled"), prompt("Stop"), agent(text, phase: "final_answer"),
            event("turn_aborted", ["turn_id": "cancelled"]), complete("cancelled", text),
            start("failed"), prompt("Nope"), agent(text, phase: "final_answer"),
            event("task_complete", ["turn_id": "failed", "error": ["message": "failed"], "last_agent_message": text]),
            start("long"), prompt("Retain output"), complete("long", String(repeating: "😁", count: 32_769)),
            start("wrong"), prompt("Owner"), event("agent_message", ["turn_id": "different", "message": text,
                 "phase": "final_answer"]), end("wrong")
        ]
        let imported = try await read(bytes(legacy), workspace: workspace)
        try expect(imported.count == 8, "Only completed, successful turns are imported")
        try expect(imported.filter { $0.assistantReply != nil }.map(\.turnID) == ["old", "explicit", "confirmed"]
                   && imported.compactMap(\.assistantReply).allSatisfy { $0 == text },
                   "Keep exact seen answers, omitting commentary, raw model data, ambiguous and oversized replies")

        let trailing = [metadata(workspace), start("completed"), prompt("Design"),
                        agent(text, phase: "final_answer"), agent("Extra progress", phase: "commentary"),
                        event("agent_message", ["message": "Separate delivery", "delivery": "async"]), end("completed"),
                        start("hidden"), prompt("Another design"),
                        event("agent_message", ["message": "Hidden", "moderation": ["moderated": true]]),
                        agent("Looking", phase: "commentary"), complete("hidden", "Hidden")]
        let finals = try await read(bytes(trailing), workspace: workspace)
        try expect(finals.map(\.assistantReply) == [text, nil],
                   "Keep an explicit final through trailing progress and never recover suppressed content from completion")
        try expect(finals.map(\.recoveredCompletionAfterCommentary) == [true, false]
                   && imported.allSatisfy { !$0.recoveredCompletionAfterCommentary },
                   "Only newly recovered finals carry native evidence for existing-card repair")

        func item(_ id: String, thread: String = "thread", fields: Object) -> Object {
            event("item_completed", ["thread_id": thread, "turn_id": id, "item": fields])
        }
        func user(_ id: String) -> Object {
            item(id, fields: ["type": "UserMessage", "content": [["type": "text", "text": "Design"]]])
        }
        let answer: Object = ["type": "AgentMessage", "phase": "final_answer",
                              "content": [["type": "Text", "text": "Here is the cover.\n\n"], ["type": "Text", "text": "**Atlas** — version 2."]]]
        let rows = [
            metadata(workspace, ["history_mode": "paginated"]), start("ours"), user("ours"),
            item("ours", fields: answer), item("ours", thread: "another", fields: answer.merging(["content": [["type": "Text", "text": "foreign"]]]) { _, b in b }),
            item("ours", fields: ["type": "Reasoning", "raw_content": ["private"]]), end("ours"),
            start("foreign"), user("foreign"), item("foreign", thread: "another", fields: answer), complete("foreign", "foreign"),
            start("no-typed"), user("no-typed"), agent(text, phase: "final_answer"), complete("no-typed", text),
            start("async"), user("async"), item("async", fields: answer.merging(["delivery": "async"]) { _, b in b }), end("async"),
            start("moderated"), user("moderated"), item("moderated", fields: answer.merging(["moderation": ["moderated": true]]) { _, b in b }), end("moderated")
        ]
        let paginated = try await read(bytes(rows), workspace: workspace)
        try expect(paginated.count == 5 && paginated.compactMap(\.assistantReply) == [text],
                   "Read only the owning paginated final item; omit unowned, moderated and async item payloads")
    }

    static func mcpProvenance(_ workspace: URL) async throws {
        func call(_ server: String, _ identity: Object = [:]) -> Object {
            event("mcp_tool_call_end", ["call_id": "call", "invocation": ["server": server, "tool": "read",
                "arguments": ["mcp_server": "argument-only"]], "result": ["Ok": ["server": "result-only"]]]
                .merging(identity) { _, new in new })
        }
        let classic = [metadata(workspace), start("a"), prompt("Mention fake-server in a prompt."),
            call("figma", ["turn_id": "a"]), call("figma"), call("linear"), call("https://private.invalid/credential"),
            call("wrong-turn", ["turn_id": "b"]), call("foreign", ["thread_id": "child"]),
            event("mcp_tool_call_begin", ["invocation": ["server": "begin-only"]]),
            row("response_item", ["type": "function_call", "name": "mcp__unconfirmed__read"]), end("a"),
            call("between-turns"), start("b"), prompt("Another card"), end("b"),
            start("aborted"), prompt("Cancel"), call("discarded"), event("turn_aborted", ["turn_id": "aborted"])]
        let legacy = try await read(bytes(classic), workspace: workspace)
        try expect(legacy.count == 2 && legacy[0].mcpServers == ["figma", "linear"] && legacy[1].mcpServers == nil,
                   "Only actual legacy invocations from this completed turn contribute server names")
        func item(_ fields: Object, turn: String = "a", thread: String = "thread") -> Object {
            event("item_completed", ["thread_id": thread, "turn_id": turn, "item": fields])
        }
        let done: Object = ["type": "McpToolCall", "server": "design", "tool": "get_file", "status": "completed"]
        let paginated = [metadata(workspace, ["history_mode": "paginated"]), start("a"),
            item(["type": "UserMessage", "content": [["type": "text", "text": "Use tools"]]]),
            item(done), item(done), item(done.merging(["server": "calendar", "status": "failed"]) { _, new in new }),
            item(done.merging(["server": "still-running", "status": "inProgress"]) { _, new in new }),
            item(done.merging(["server": "foreign"]) { _, new in new }, thread: "other"),
            item(done.merging(["server": "other-turn"]) { _, new in new }, turn: "other"),
            call("legacy-duplicate-in-paginated"), end("a")]
        let result = try await read(bytes(paginated), workspace: workspace)
        try expect(result.count == 1 && result[0].mcpServers == ["calendar", "design"],
                   "Thread- and turn-owned paginated completions retain only the server fields")
    }

    static func projectSelectionAndCitations(_ workspace: URL) async throws {
        func citation(_ name: String, _ purpose: String = "output") -> String {
            let path = workspace.appendingPathComponent(name).path
            return ":codex-file-citation{path=\"\(path)\" purpose=\"\(purpose)\"}"
        }
        let response = [
            citation("deliverable.pdf"), citation("deliverable.pdf"), citation("reported.md"),
            citation("source.md", "input"), "[Other file](unconfirmed.pdf)",
            ":codex-file-citation{path=\"/outside/workspace.txt\" purpose=\"output\"}",
            "```text", citation("example.md"), "```", "    " + citation("indented.pdf")
        ].joined(separator: "\n")
        let path = workspace.appendingPathComponent("collection.jsonl")
        let rows = [metadata(workspace), start("a"), prompt("Plan the\n  guide"),
                    end("a"), start("b"), prompt("Finish the guide"),
                    patch("b", ["reported.md": ["type": "add", "content": "original"]]),
                    event("agent_message", ["phase": "commentary", "message": "Exporting the guide"]),
                    event("task_complete", ["turn_id": "b", "last_agent_message": response])]
        try bytes(rows).write(to: path)
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        var turns: [AIWorkReceipt] = []
        let rejected = try await CodexRolloutReader.read(file: file, workspace: workspace.path,
            since: nil, threadIDs: ["another"]) { turns.append($0) }
        try expect(rejected == nil && turns.isEmpty, "Unselected chats never emit receipts or reusable checkpoints")
        let cursor = try await CodexRolloutReader.read(file: file, workspace: workspace.path,
            since: nil, threadIDs: ["thread"]) { turns.append($0) }
        try expect(turns.count == 2 && turns.allSatisfy { $0.threadTitle == "Plan the guide" },
                   "Use the first local user prompt to name every turn")
        let outputs = Dictionary(uniqueKeysWithValues: turns[1].outputs.map { ($0.path, $0) })
        try expect(turns[1].prompt == "Finish the guide" && turns[1].assistantReply == response
                   && turns[1].recoveredCompletionAfterCommentary,
                   "A completion-only final following progress stays attached to the prompt that produced the file")
        try expect(Set(outputs.keys) == ["deliverable.pdf", "reported.md"] &&
                   outputs["deliverable.pdf"]?.operation == "referenced" && outputs["deliverable.pdf"]?.contentBase64 == nil &&
                   outputs["reported.md"]?.operation == "created" && outputs["reported.md"]?.contentBase64 == Data("original".utf8),
                   "Only marked local deliverables become references and actual snapshots take precedence")
        let append = try FileHandle(forWritingTo: path)
        try append.seekToEnd()
        try append.write(contentsOf: bytes([start("c"), prompt("Next prompt"), end("c")]))
        try append.close()
        turns.removeAll()
        try await CodexRolloutReader.read(file: file, workspace: workspace.path, since: nil,
                                          resumeAt: cursor, threadIDs: ["thread"]) { turns.append($0) }
        try expect(turns.map(\.threadTitle) == ["Plan the guide"], "Resuming preserves the original thread title")

        let report = workspace.appendingPathComponent("build/Brand study.pdf").path
        let slides = workspace.appendingPathComponent("handoff/Press kit.pptx").path
        let script = workspace.appendingPathComponent("scripts/publish.py").path
        let scene = workspace.appendingPathComponent("handoff/Hero scene.blend").path
        let delivery = ["[Download report](<\(report)>)", "Saved [Deck](\(slides.replacingOccurrences(of: " ", with: "\\ ")))",
                        "[Final 3D scene](<\(scene)>)",
                        "[Download script](<\(script)>)", "[Source](https://example.com/file.pdf)",
                        "[Source](</tmp/foreign.pdf>)", "[Changes](<\(script):23>)",
                        "```", "[Download](<\(workspace.path)/example.pdf>)", "```"].joined(separator: "\n")
        let matches = try await read(bytes([metadata(workspace), start("d"), prompt("Prepare the handoff"),
            patch("d", ["Sources/view.swift": ["type": "add", "content": "x"],
                        "scratch.md": ["type": "add", "content": "internal note"],
                        "build/Brand study.pdf": ["type": "add", "content": "fixture bytes"]]),
            event("task_complete", ["turn_id": "d", "last_agent_message": delivery])]), workspace: workspace)
        let files = matches[0].deliverableOutputs
        try expect(Set(files.map(\.path)) == ["build/Brand study.pdf", "handoff/Press kit.pptx", "scripts/publish.py", "handoff/Hero scene.blend"]
                   && files.first(where: { $0.path.hasSuffix(".pdf") })?.contentBase64 == Data("fixture bytes".utf8)
                   && files.first(where: { $0.path.hasSuffix(".pptx") })?.operation == "referenced",
                   "A real handoff accepts angle and escaped space links, scoped references and explicit code, without incidental edits")
        let incidental = try await read(bytes([metadata(workspace), start("s"), prompt("Refactor"),
            patch("s", ["Sources/a.swift": ["type":"add", "content":"x"], "build/trace.txt":["type":"add","content":"log"],
                        "old.pdf":["type":"delete"]]), end("s")]), workspace: workspace)
        try expect(incidental[0].deliverableOutputs.isEmpty, "Source edits, build churn and deletions do not create cards")

        let asset = workspace.appendingPathComponent("Existing deck.pdf")
        try Data("from before the turn".utf8).write(to: asset)
        defer { try? FileManager.default.removeItem(at: asset) }
        let references = ["See the [Deck](<\(asset.path)>).", "[Download reference](<\(asset.path)>)",
                          "[Final report.pdf](<\(workspace.path)/Final report.pdf>)",
                          "Generated it using [Guide](<\(workspace.path)/Guide.docx>)",
                          "[Download configuration](<\(workspace.path)/.secrets.json>)", citation(".working/private.pdf"),
                          "[Download old version](<\(workspace.path)/deleted.pdf>)"].joined(separator: "\n")
        let reviewed = try await read(bytes([metadata(workspace), start("references"), prompt("Review these files"),
            patch("references", ["deleted.pdf": ["type": "delete"], "Sources/parts.swift": ["type": "add", "content": "source"]]),
            event("task_complete", ["turn_id": "references", "last_agent_message": references])]), workspace: workspace)
        try expect(reviewed[0].deliverableOutputs.isEmpty && reviewed[0].outputs.count == 2,
                   "Ordinary links to real files, reference labels, hidden paths and deletions cannot create deliverable cards")

        let media = try await read(bytes([metadata(workspace), start("files"), prompt("Export the files"),
            patch("files", ["handoff/Brief.docx": ["type": "add", "content": "document"]]),
            event("task_complete", ["turn_id": "files", "last_agent_message": [citation("handoff/cover.png"),
                "[Brief](handoff/Brief.docx)", "Generated the video at [Movie](<\(workspace.path)/handoff/Launch.mp4>)"].joined(separator: "\n")])]),
            workspace: workspace)
        try expect(Set(media[0].deliverableOutputs.map(\.path)) == ["handoff/Brief.docx", "handoff/cover.png", "handoff/Launch.mp4"],
                   "Accept recorded document changes and explicit image/video handoffs without inventing historical bytes")
        try expect(AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: workspace.path, threadID: "thread",
                                threadTitle: "Codex", parentThreadID: nil, turnID: "unverified", occurredAt: Date(),
                                prompt: "Review", outputs: media[0].outputs).deliverableOutputs.map(\.path) == ["handoff/Brief.docx"],
                   "An exported receipt without native delivery evidence imports only the recorded file change")

        let named = try await read(bytes([metadata(workspace),
            event("session_configured", ["thread_id": "thread", "thread_name": "Named in Codex"]),
            start("1"), prompt("Opening prompt"), end("1")]), workspace: workspace)
        try expect(named.first?.threadTitle == "Named in Codex", "Prefer the owning recorded chat name")
        let late = try await read(bytes([metadata(workspace), start("bad"), prompt("Aborted text"), event("turn_aborted"),
            start("good"), prompt("The actual subject"), end("good")]), workspace: workspace)
        try expect(late.first?.threadTitle == "The actual subject", "Skip aborted previews when completed work follows")
    }

    static func visibleTranscripts(_ workspace: URL) async throws {
        let sessions = workspace.deletingLastPathComponent().appendingPathComponent("visible-sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        func write(_ name: String, _ rows: [Object]) throws -> URL {
            let url = sessions.appendingPathComponent("rollout-" + name + ".jsonl")
            try bytes(rows).write(to: url)
            return url
        }
        func load(_ id: String, _ since: Date? = nil) async throws -> [CodexVisibleMessage] {
            try await CodexSessionFolder.visibleMessages(in: sessions, workspace: workspace.path, threadID: id, since: since)
        }
        func agent(_ text: String, _ phase: String) -> Object {
            event("agent_message", ["message": text, "phase": phase])
        }
        let visible: [Object] = [metadata(workspace), start("before", epoch - 100), prompt("Earlier"), end("before"),
            start("live", epoch + 10), prompt("# Context from my IDE setup:\r\n## My request for Codex:\r\n Draw the cover"),
            prompt("Again"), prompt("Again"),
            event("user_message", ["client_id": "p", "message": "Then export"]),
            event("user_message", ["client_id": "p", "message": "Then export"]),
            agent("Checking the cover", "commentary"), row("response_item", ["role": "user", "content": "system prompt"]),
            event("agent_reasoning", ["text": "secret"]), event("tool_result", ["message": "tool bytes"]),
            event("agent_message", ["message": "notice", "delivery": "async"]),
            event("agent_message", ["message": "foreign", "thread_id": "other"]),
            agent("Here is the cover", "final_answer"),
            event("turn_complete", ["turn_id": "live", "last_agent_message": "Here is the cover"]),
            start("mixed", epoch + 20), prompt("Will leave"),
            row("turn_context", ["turn_id": "mixed", "cwd": workspace.deletingLastPathComponent().path]),
            prompt("Foreign scope"), end("mixed"), row("turn_context", ["cwd": workspace.path]),
            start("completed", epoch + 25), prompt("Finish"), agent("One moment", "commentary"),
            event("turn_complete", ["turn_id": "completed", "last_agent_message": "Final from completion"]),
            start("aborted", epoch + 30), prompt("Stop soon"), agent("Working", "commentary"),
            event("turn_aborted", ["turn_id": "aborted"]),
            start("open", epoch + 40), prompt("A live request"), agent("In progress", "commentary")]
        _ = try write("first", visible)
        _ = try write("resumed-copy", visible)
        _ = try write("child", [metadata(workspace, ["id": "child", "source": ["subagent": "review"]]),
                                start("a"), prompt("Child agent"), end("a")])
        let all = try await load("thread", Date(timeIntervalSince1970: Double(epoch)))
        try expect(all.map(\.text) == ["Draw the cover", "Again", "Again", "Then export", "Checking the cover",
                                       "Here is the cover", "Finish", "One moment", "Final from completion",
                                       "Stop soon", "Working", "A live request", "In progress"],
                   "Read the scoped original, including progress, aborted and open messages; merge duplicate rollouts and real client IDs")
        try expect(all.map(\.role) == [.user,.user,.user,.user,.assistant,.assistant,.user,.assistant,.assistant,.user,.assistant,.user,.assistant]
                    && Set(all.map(\.id)).count == all.count && all.allSatisfy { $0.date != nil },
                   "Message roles, dates and identities are stable, including two repeated human messages")
        let quoted = "Review this heading:\n## My request for Codex:\nShould we rename it?"
        _ = try write("literal", [metadata(workspace, ["id": "literal"]), start("docs"), prompt(quoted), end("docs")])
        try expect(try await load("literal").map(\.text) == [quoted],
                   "A heading quoted inside an ordinary prompt remains searchable in the original conversation")
        func owned(_ turn: String, _ thread: String = "paged", _ item: Object) -> Object {
            event("item_completed", ["turn_id": turn, "thread_id": thread, "item": item])
        }
        func human(_ id: String, _ text: String) -> Object {
            ["id": id, "type": "UserMessage", "content": [["type": "text", "text": text]]]
        }
        func output(_ id: String, _ text: String) -> Object {
            ["id": id, "type": "AgentMessage", "phase": "commentary", "content": [["type": "Text", "text": text]]]
        }
        let paged: [Object] = [metadata(workspace, ["id": "paged", "history_mode": "paginated", "forked_from_id": "parent"]),
            start("own"), owned("own","parent",human("p","Other branch")), owned("own","paged",human("u","Owned question")),
            prompt("Legacy duplicate"), owned("own","paged",output("answer","Owned progress")),
            owned("own","paged",output("answer","Owned progress")),
            owned("own","paged",output("hidden","Moderated").merging(["moderation": ["moderated": true]]) { _,new in new }),
            owned("own","paged",["type": "Reasoning", "content": "private"]), end("own")]
        _ = try write("paged", paged)
        try expect(try await load("paged").map(\.text) == ["Owned question", "Owned progress"],
                   "Paginated transcripts accept only the owning thread and omit duplicate, moderated and internal items")
        _ = try write("fork", [metadata(workspace, ["id":"fork", "forked_from_id":"parent"]),
            start("prior", epoch - 5), prompt("Ancestor"), end("prior"),
            start("forked", epoch + 5), prompt("Fork author"), event("turn_aborted", ["turn_id":"forked"])])
        try expect(try await load("fork").map(\.text) == ["Fork author"], "Legacy fork excludes original parent turns from the transcript")
        do { _ = try await load("missing"); throw Failure(description: "Absent source must report a missing original") }
        catch CaptureStoreError.invalidOriginal { }
        let huge = try write("large", [metadata(workspace, ["id":"large"])])
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 512 * 1024 * 1024 + 1)
        try handle.close()
        do { _ = try await load("large"); throw Failure(description: "An oversized incomplete record must explicitly fail") }
        catch CaptureStoreError.invalidOriginal(let reason) {
            try expect(reason.contains("record"), "Oversized records explain why the original is unavailable")
        }

        let verbose = try write("verbose", [metadata(workspace, ["id": "verbose"]), start("tool-heavy"), prompt("Build the guide")])
        let output = try FileHandle(forWritingTo: verbose)
        let tool = try bytes([row("response_item", ["type": "function_call_output", "output": String(repeating: "z", count: 256 * 1024)])])
        _ = try output.seekToEnd()
        for _ in 0..<68 { try output.write(contentsOf: tool) }
        try output.write(contentsOf: bytes([agent("The guide is ready", "final_answer"), end("tool-heavy")]))
        try output.close()
        try expect(try await load("verbose").map(\.text) == ["Build the guide", "The guide is ready"],
                   "Tool traffic larger than the entire visible-text budget does not prevent reading a short conversation")
        let bad = try write("broken-record", [metadata(workspace, ["id": "broken-record"])])
        let writer = try FileHandle(forWritingTo: bad)
        _ = try writer.seekToEnd()
        try writer.write(contentsOf: Data("not JSON\n".utf8))
        try writer.close()
        do { _ = try await load("broken-record"); throw Failure(description: "Malformed chat records must fail") }
        catch CaptureStoreError.invalidOriginal(let reason) {
            try expect(reason.contains("unreadable history record"), "Corrupt records produce an explicit explanation")
        }
    }

    static func relocatedTurns(_ workspace: URL) async throws {
        let origin = workspace.appendingPathComponent("origin", isDirectory: true)
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: false)
        let source = workspace.appendingPathComponent("moved-rollout.jsonl")
        let header = metadata(origin, ["thread_name": "Original workspace prompt"])
        func context(_ id: String, _ path: URL, thread: String = "thread") -> Object {
            row("turn_context", ["turn_id": id, "cwd": path.path, "thread_id": thread])
        }
        let turns = [start("foreign"), context("foreign", origin), prompt("Original material"), end("foreign"),
                     start("local"), context("local", workspace), prompt("Make the scene"),
                     patch("local", ["scene.blend": ["type": "add", "content": "scene"]]), end("local"),
                     start("local-2"), context("local-2", workspace), prompt("Approve the scene"), end("local-2"),
                     start("no-context"), prompt("Unscoped next turn"), end("no-context"),
                     start("forged"), context("forged", workspace, thread: "different"), prompt("Wrong chat"), end("forged"),
                     start("wrong-turn"), context("forged", workspace), prompt("Wrong turn"), end("wrong-turn"),
                     start("cross"), context("cross", workspace), prompt("Crossing turn"), context("cross", origin),
                     event("task_complete", ["turn_id":"cross", "last_agent_message":"Foreign answer"]),
                     start("back"), context("back", workspace), prompt("Local after the move"), end("back")]
        func load(_ ids: Set<String>?, _ allowed: Bool) async throws -> ([AIWorkReceipt], [String]) {
            let fh = try FileHandle(forReadingFrom: source)
            defer { try? fh.close() }
            var receipts: [AIWorkReceipt] = [], following: [String] = []
            _ = try await CodexRolloutReader.read(file: fh, workspace: workspace.path, since: nil, threadIDs: ids,
                threadTitles: ["thread": "Original workspace prompt"], allowRelocated: allowed,
                onFollowingPrompt: { _, prompt in following.append(prompt) }) { receipts.append($0) }
            return (receipts, following)
        }
        func original(_ allowed: Bool) throws -> (Bool, [String]) {
            let fh = try FileHandle(forReadingFrom: source)
            defer { try? fh.close() }
            var history = CodexVisibleHistory()
            let found = try CodexRolloutReader.readVisible(file: fh, workspace: workspace.path, threadID: "thread",
                since: nil, allowRelocated: allowed, into: &history)
            return (found, history.messages.map(\.text))
        }
        try bytes([header] + turns).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let (receipts, following) = try await load(["thread"], true)
        try expect(receipts.map(\.turnID) == ["local", "local-2", "back"]
                   && receipts[0].deliverableOutputs.map(\.path) == ["scene.blend"]
                   && receipts[1].precedingPrompts == ["Make the scene"] && receipts[2].precedingPrompts == []
                   && following == ["Approve the scene"] && receipts.allSatisfy { $0.workspace == workspace.path && $0.threadTitle != "Original workspace prompt" },
                   "Moved chats import only explicitly scoped turns, context and output, with a safe title")
        let allowed = try original(true)
        try expect(allowed.0 && allowed.1 == ["Make the scene", "Approve the scene", "Local after the move"],
                   "The moved original excludes foreign, unscoped and identity-mismatched turns")
        try expect(try !original(false).0, "Moved chat reading requires an explicit grant")
        for ids: Set<String>? in [nil, ["unknown"], ["thread", "other"]] {
            try expect(try await load(ids, true).0.isEmpty, "A foreign-origin session requires its exact authorized thread ID")
        }
        try expect(try await load(["thread"], false).0.isEmpty, "The default import requires an owning workspace header")
        try bytes([metadata(origin, ["forked_from_id":"parent"])] + turns).write(to: source)
        try expect(try await load(["thread"], true).0.isEmpty, "A fork cannot claim a relocated workspace")
        try expect(try !original(true).0, "Foreign-origin forks never expose their inherited conversation")
    }

    static func oversizedOpaqueRows(_ workspace: URL) async throws {
        let envelope = #"{"timestamp":"2026-01-01T12:00:00Z","ordinal":5,"type":"response_item","payload":{"type":"custom_tool_call_output","output":[{"text":"{\"type\":\"session_meta\"}"},{"image_url":"data:image/png;base64,"#
        let large = Data(repeating: 65, count: AIWorkReceipt.maximumBytes + 1)
        let before = try bytes([metadata(workspace), start("file"), prompt("Build the scene")])
        let after = try bytes([patch("file", ["deliverable.blend": ["type":"add","content":"fixture"]]),
            event("task_complete", ["turn_id":"file","last_agent_message":"The scene is ready"])])
        func transcript(_ prefix: String, _ suffix: String) -> Data {
            var result = before
            result.append(contentsOf: prefix.utf8)
            result.append(large)
            result.append(contentsOf: suffix.utf8)
            result.append(10)
            result.append(after)
            return result
        }
        let valid = transcript(envelope, #""}]}}"#)
        let imported = try await read(valid, workspace: workspace)
        try expect(imported.map(\.prompt) == ["Build the scene"] && imported.first?.deliverableOutputs.map(\.path) == ["deliverable.blend"],
                   "A large raw image response preserves the enclosing file handoff")

        let url = workspace.appendingPathComponent("large-image-history.jsonl")
        try valid.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var visible = CodexVisibleHistory()
        let found = try CodexRolloutReader.readVisible(file: handle, workspace: workspace.path, threadID: "thread",
                                                       since: nil, into: &visible)
        try expect(found && visible.messages.map(\.text) == ["Build the scene", "The scene is ready"],
                   "The original conversation shows human and assistant messages around a large tool response")

        let foreign = envelope.replacingOccurrences(of: #""type":"response_item""#, with: #""type":"turn_context""#)
        let reordered = envelope.replacingOccurrences(of: #""ordinal":5,"type":"response_item""#, with: #""type":"response_item","ordinal":5"#)
        let cases = [(foreign, #""}]}}"#), (reordered, #""}]}}"#),
                     (envelope, #""}]},"\u0074ype":"response_item"}"#), (envelope, #""}]}"#),
                     (envelope, #"\q"}]}}"#), (envelope, #""}]}} {}"#)]
        for (prefix, suffix) in cases {
            let invalid = try await read(transcript(prefix, suffix), workspace: workspace)
            try expect(invalid.isEmpty, "An ambiguous or malformed oversized record breaks turn ownership")
        }
    }

    static func checkpoints(_ workspace: URL) async throws {
        let path = workspace.appendingPathComponent("appending.jsonl")
        let base = [metadata(workspace), start("one"), prompt("Finished"), end("one"),
                    start("two"), prompt("Work in progress")]
        try bytes(base).write(to: path)
        let reader = try FileHandle(forReadingFrom: path)
        defer { try? reader.close() }
        var seen: [String] = []
        let cursor = try await CodexRolloutReader.read(file: reader, workspace: workspace.path, since: nil) {
            seen.append($0.turnID)
        }
        try expect(cursor != nil && seen == ["one"], "Checkpoint at latest safe turn boundary")
        let writer = try FileHandle(forWritingTo: path)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: bytes([end("two")]).dropLast())
        seen.removeAll()
        let pending = try await CodexRolloutReader.read(file: reader, workspace: workspace.path, since: nil, resumeAt: cursor) {
            seen.append($0.turnID)
        }
        try expect(seen.isEmpty, "Append scan skips completed work and waits for complete bytes")
        try writer.write(contentsOf: Data([10]))
        seen.removeAll()
        let second = try await CodexRolloutReader.read(file: reader, workspace: workspace.path, since: nil, resumeAt: pending) {
            seen.append($0.turnID)
        }
        try expect(seen == ["two"], "Resume exactly the previously incomplete turn")
        // Rewrite content under the same descriptor and keep file size unchanged to test tail validation.
        try writer.seek(toOffset: 0)
        try writer.write(contentsOf: bytes([metadata(workspace), start("one"), prompt("Modified"), end("one"),
                                             start("two"), prompt("Work in progress"), end("two")]))
        seen.removeAll()
        let changed = try await CodexRolloutReader.read(file: reader, workspace: workspace.path, since: nil, resumeAt: second) {
            seen.append($0.prompt)
        }
        try expect(seen == ["Modified", "Work in progress"], "Changed boundary data triggers complete replay")
        try writer.truncate(atOffset: 0)
        try writer.write(contentsOf: bytes([metadata(workspace), start("z"), prompt("Short"), end("z")]))
        seen.removeAll()
        let shorter = try await CodexRolloutReader.read(file: reader, workspace: workspace.path, since: nil, resumeAt: changed) {
            seen.append($0.turnID)
        }
        try expect(seen == ["z"], "Truncation resets a stale checkpoint")
        try writer.truncate(atOffset: 0)
        try writer.write(contentsOf: bytes([metadata(workspace.deletingLastPathComponent()), start("z"), prompt("Foreign"), end("z")]))
        seen.removeAll()
        let foreign = try await CodexRolloutReader.read(file: reader, workspace: workspace.path, since: nil, resumeAt: shorter) {
            seen.append($0.turnID)
        }
        try expect(foreign == nil && seen.isEmpty, "Re-read ownership even when the previous cursor would fit")
    }

    static func crossAdapter(_ directory: URL) async throws {
        let workspace = directory.appendingPathComponent("workspace")
        let history = directory.appendingPathComponent("isolated-codex/sessions")
        let fm = FileManager.default
        let paths = try fm.subpathsOfDirectory(atPath: history.path).filter { $0.hasSuffix(".jsonl") }
        try expect(paths.count == 1, "Expected one disposable Codex conversation")
        let session = try FileHandle(forReadingFrom: history.appendingPathComponent(paths[0]))
        defer { try? session.close() }
        var result: [String: AIWorkReceipt] = [:]
        try await CodexRolloutReader.read(file: session, workspace: try AIWorkExportFolder.workspacePath(workspace), since: nil) {
            result[$0.turnID] = $0
        }
        let exports = try fm.contentsOfDirectory(at: directory.appendingPathComponent("receipts"), includingPropertiesForKeys: nil)
        try expect(result.count == 2 && exports.count == 2, "Actual CLI and native parser both see the two fixture turns")
        for url in exports {
            let old = try AIWorkReceipt.decode(Data(contentsOf: url))
            guard let native = result[old.turnID] else { throw Failure(description: "Exporter turn absent") }
            try expect(native.assistantReply == "Done" && old.assistantReply == nil,
                       "Native final reply comes from the completed conversation in the installed CLI fixture")
            try expect(native.occurredAt == old.occurredAt && native.prompt == old.prompt && native.threadID == old.threadID,
                       "Source time, text and thread match the CLI")
            for output in old.outputs {
                let match = native.outputs.first { $0.id == output.id }
                try expect(match?.path == output.path && match?.operation == output.operation && match?.contentBase64 == output.contentBase64,
                           "File identity, historical bytes and operation match")
            }
        }
    }

    static func visibleCatalogTitles(_ workspace: URL) throws {
        func title(_ rows: [Object]) throws -> String? {
            let path = workspace.appendingPathComponent(UUID().uuidString + ".jsonl")
            try bytes(rows).write(to: path)
            defer { try? FileManager.default.removeItem(at: path) }
            let file = try FileHandle(forReadingFrom: path)
            defer { try? file.close() }
            return try CodexRolloutReader.chatInfo(file: file)?.title
        }
        let hidden: [Object] = [["delivery": "async"], ["moderation": ["moderated": true]]]
        for fields in hidden {
            let privatePrompt = event("user_message", ["message": "PRIVATE_TITLE"].merging(fields) { _, new in new })
            let legacy = [metadata(workspace), start("title"), privatePrompt, prompt("Visible chat title"), end("title")]
            try expect(try title(legacy) == "Visible chat title",
                       "Legacy catalog names exclude internal delivery and moderated prompts")
            let onlyHidden = [metadata(workspace), start("title"), privatePrompt, end("title")]
            try expect(try title(onlyHidden)?.contains("PRIVATE_TITLE") == false,
                       "A hidden-only conversation uses its neutral fallback title")

            func item(_ text: String, _ additions: Object = [:]) -> Object {
                let content: Object = ["type": "UserMessage", "content": [["type": "text", "text": text]]]
                return event("item_completed", ["thread_id": "thread", "turn_id": "title",
                    "item": content.merging(additions) { _, new in new }])
            }
            let paged = [metadata(workspace, ["history_mode": "paginated"]), start("title"),
                         item("PRIVATE_TITLE", fields), item("Visible paginated title"), end("title")]
            try expect(try title(paged) == "Visible paginated title",
                       "Paginated catalog names use the same public-delivery boundary as the chat reader")
        }
        let nullFlags = event("user_message", ["message": "Visible with empty flags", "delivery": NSNull(), "moderation": NSNull()])
        try expect(try title([metadata(workspace), start("title"), nullFlags, end("title")]) == "Visible with empty flags",
                   "Null delivery and moderation flags retain ordinary user-facing titles")
    }

    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-rollout-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = folder.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        try await classic(workspace)
        try await privacy(workspace)
        try visibleCatalogTitles(workspace)
        try await paginated(workspace)
        try await assistantReplies(workspace)
        try await mcpProvenance(workspace)
        try await visibleTranscripts(workspace)
        try await projectSelectionAndCitations(workspace)
        try await relocatedTurns(workspace)
        try await oversizedOpaqueRows(workspace)
        try await checkpoints(workspace)
        if let path = ProcessInfo.processInfo.environment["DABIN_AI_WORK_TEST_EXPORT"] {
            try await crossAdapter(URL(fileURLWithPath: path))
        }
        print("PASS: Codex prompts and final replies, scoped files, partial writes, legacy and paginated turns, fork privacy and stable output identities")
    }
}
