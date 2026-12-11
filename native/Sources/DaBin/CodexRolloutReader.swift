import CryptoKit
import Foundation

/// Codex stores turn times as instants. A picker day ends at the following local midnight.
struct CodexImportWindow: Sendable {
    let since: Date?
    let until: Date?

    var isValid: Bool {
        guard since?.timeIntervalSinceReferenceDate.isFinite != false,
              until?.timeIntervalSinceReferenceDate.isFinite != false else { return false }
        if let since, let until { return since < until }
        return true
    }

    func contains(_ date: Date?) -> Bool {
        guard let date else { return since == nil && until == nil }
        return (since.map { date >= $0 } ?? true) && (until.map { date < $0 } ?? true)
    }
}

/// Reads completed turns from Codex's structured local history. Prompts, visible final replies,
/// and file changes have dedicated records. Reasoning, tool output, and raw model input stay opaque.
enum CodexRolloutReader {
    private typealias Object = [String: Any]
    private static let maximumPromptBytes = 128 * 1024
    private static let maximumSnapshotBytes = 10 * 1024 * 1024

    /// A checkpoint can be reused only for an append to the same regular file. Retain a
    /// digest of its header and the bytes preceding a complete boundary, plus its short display title.
    struct Checkpoint: Sendable {
        fileprivate let offset: UInt64
        fileprivate let headerDigest: SHA256.Digest
        fileprivate let trailingDigest: SHA256.Digest
        fileprivate let workspace: String
        fileprivate let since: Date?
        fileprivate let until: Date?
        fileprivate let withinWorkspace: Bool
        fileprivate let title: String
        fileprivate let recentPrompts: [String]
        fileprivate let lastDelivery: [UUID]
    }

    /// The router reads only the header. Catalog discovery additionally looks at a bounded
    /// prefix for an explicitly named chat or its first user-authored message.
    static func workspace(file: CodexHistoryInput) throws -> String? {
        try owner(file: file)?.workspace
    }

    static func owner(file: CodexHistoryInput) throws -> (workspace: String, thread: String)? {
        var lines = Lines(file: file)
        guard let session = try header(in: &lines).session else { return nil }
        return (session.workspace, session.id)
    }

    static func additionalWorkspaces(file: CodexHistoryInput) throws -> Set<String> {
        var lines = Lines(file: file)
        guard let owner = try header(in: &lines).session, owner.parent == nil else { return [] }
        try file.seek(toOffset: lines.consumed)
        var activeTurn: String?
        var matches = Set<String>()
        let authenticated = try CodexMembershipRows.scan(file) { row in
            guard let row, let payload = row["payload"] as? Object else { activeTurn = nil; return true }
            switch row["type"] as? String {
            case "session_meta":
                activeTurn = nil
                guard let repeated = Session(payload) else { return false }
                return repeated.id == owner.id && repeated.parent == nil && repeated.workspace == owner.workspace
            case "event_msg":
                guard payload["thread_id"] == nil || payload["thread_id"] as? String == owner.id else { return true }
                switch payload["type"] as? String {
                case "task_started", "turn_started": activeTurn = identifier(payload["turn_id"])
                case "task_complete", "turn_complete", "task_aborted", "turn_aborted":
                    if payload["turn_id"] as? String == activeTurn { activeTurn = nil }
                default: break
                }
            case "turn_context":
                guard let activeTurn, payload["turn_id"] as? String == activeTurn,
                      payload["thread_id"] == nil || payload["thread_id"] as? String == owner.id,
                      let raw = payload["cwd"] as? String, let path = normalizedWorkspace(raw),
                      path != owner.workspace else { return true }
                guard matches.count < 1024 || matches.contains(path) else {
                    throw CaptureStoreError.invalidOriginal("This Codex session contains too many workspace changes to index.")
                }
                matches.insert(path)
            default: break
            }
            return true
        }
        return authenticated ? matches : []
    }

    static func chatInfo(file: CodexHistoryInput) throws -> (workspace: String, id: String, title: String)? {
        var lines = Lines(file: file)
        guard let session = try header(in: &lines).session else { return nil }
        return (session.workspace, session.id, try displayTitle(for: session, lines: lines))
    }

    private static func header(in lines: inout Lines) throws -> (data: Data, session: Session?) {
        guard case let .line(data)? = try lines.next(before: UInt64(AIWorkReceipt.maximumBytes + 1)),
              let row = object(data), row["type"] as? String == "session_meta",
              let meta = row["payload"] as? Object else {
            throw CaptureStoreError.invalidOriginal("The Codex session header is incomplete or unreadable.")
        }
        return (data, Session(meta))
    }

    @discardableResult
    static func read(file: CodexHistoryInput, workspace: String, since: Date?, until: Date? = nil, resumeAt: Checkpoint? = nil,
                     threadIDs: Set<String>? = nil, threadTitles: [String: String] = [:], allowRelocated: Bool = false,
                     onFollowingPrompt: ([UUID], String) async throws -> Void = { _, _ in },
                     onReceipt: (AIWorkReceipt) async throws -> Void) async throws -> Checkpoint? {
        try file.seek(toOffset: 0)
        var lines = Lines(file: file)
        let head: (data: Data, session: Session?)
        do { head = try header(in: &lines) }
        catch CaptureStoreError.invalidOriginal { return nil } // An in-progress header can be completed by an append.
        guard var session = head.session, threadIDs?.contains(session.id) != false else { return nil }
        let relocated = !sameWorkspace(session.workspace, workspace)
        guard !relocated || (allowRelocated && threadIDs == [session.id] && session.parent == nil) else { return nil }
        // The destination connection's canonical path is part of existing capture IDs.
        session.workspace = workspace
        let headerDigest = SHA256.hash(data: head.data)
        var boundary = lines.consumed
        var boundaryWorkspace = !relocated
        var active: Turn?
        var withinWorkspace = !relocated
        var recentPrompts: [String] = []
        var lastDelivery: [UUID] = []
        func resetContext() {
            recentPrompts.removeAll()
            lastDelivery.removeAll()
        }
        if let saved = resumeAt, saved.headerDigest == headerDigest,
           saved.workspace == workspace, saved.since == since, saved.until == until, saved.offset >= boundary,
           try anchorDigest(file, at: saved.offset) == saved.trailingDigest {
            session.title = relocated ? session.fallbackTitle : (saved.title == session.fallbackTitle ? try displayTitle(for: session, lines: lines) : saved.title)
            try file.seek(toOffset: saved.offset)
            lines = Lines(file: file, offset: saved.offset)
            boundary = saved.offset
            withinWorkspace = saved.withinWorkspace
            recentPrompts = saved.recentPrompts
            lastDelivery = saved.lastDelivery
            boundaryWorkspace = withinWorkspace
        } else if relocated {
            session.title = session.fallbackTitle
        } else {
            let bodyOffset = try file.offset()
            session.title = try displayTitle(for: session, lines: lines)
            try file.seek(toOffset: bodyOffset)
        }
        if !relocated, let chosen = threadTitles[session.id].flatMap(shortTitle) { session.title = chosen }
        var delivery: AIWorkReceipt?
        var previousDelivery: [UUID] = []
        func consume(_ record: Record) throws -> Bool {
            guard case let .line(data) = record, let row = object(data),
                  let payload = row["payload"] as? Object else {
                // A missing event could have changed ownership or ended this turn.
                resetContext()
                active = nil
                if relocated { withinWorkspace = false }
                return true
            }
            switch row["type"] as? String {
            case "session_meta":
                active = nil
                guard let included = session.workspaceAfterHeader(payload, relocated: relocated) else { return false }
                if included != withinWorkspace { resetContext() }
                withinWorkspace = included
            case "turn_context":
                if let cwd = contextWorkspace(payload, activeTurn: active?.id, relocatedThread: relocated ? session.id : nil) {
                    let included = sameWorkspace(cwd, workspace)
                    if included != withinWorkspace { resetContext() }
                    withinWorkspace = included
                    if let active {
                        if !withinWorkspace { active.valid = false }
                        active.withinWorkspace = withinWorkspace
                    }
                } else if relocated {
                    withinWorkspace = false
                    active?.valid = false
                    resetContext()
                }
            case "event_msg":
                guard payload["thread_id"] == nil || payload["thread_id"] as? String == session.id else { return true }
                switch payload["type"] as? String {
                case "task_started", "turn_started":
                    if relocated, active != nil { resetContext() }
                    active = nil
                    if let id = identifier(payload["turn_id"]) {
                        active = Turn(id: id, started: epoch(payload["started_at"]),
                                      recordedStart: (row["timestamp"] as? String).flatMap(instant),
                                      withinWorkspace: !relocated && withinWorkspace)
                    }
                case "task_complete", "turn_complete":
                    guard let turn = active, payload["turn_id"] as? String == turn.id else { return true }
                    active = nil
                    guard payload["error"] == nil || payload["error"] is NSNull,
                          var receipt = turn.receipt(for: session, completion: payload,
                              recordedEnd: row["timestamp"] as? String, since: since, until: until) else {
                        resetContext()
                        return true
                    }
                    try Task.checkCancellation()
                    receipt.precedingPrompts = recentPrompts
                    receipt.precedingContextIsDateLimited = (since != nil || until != nil) && recentPrompts.count < 2
                    delivery = receipt
                    previousDelivery = lastDelivery
                    lastDelivery = receipt.deliverableOutputs.map { receipt.provenance(for: $0).captureID }
                    recentPrompts = Array((recentPrompts + [receipt.prompt]).suffix(2))
                case "turn_aborted", "task_aborted":
                    if payload["turn_id"] == nil || payload["turn_id"] as? String == active?.id {
                        active = nil
                        resetContext()
                    }
                case "user_message":
                    guard !session.paginated, let turn = active, publicDelivery(payload),
                          payload["turn_id"] == nil || payload["turn_id"] as? String == turn.id else { return true }
                    turn.appendPrompt(payload["message"] as? String)
                    turn.recordInputs(payload["local_images"] as? [String] ?? [])
                case "agent_message":
                    guard !session.paginated, let turn = active,
                          payload["turn_id"] == nil || payload["turn_id"] as? String == turn.id else { return true }
                    turn.readAssistantMessage(payload, text: { payload["message"] as? String })
                case "mcp_tool_call_end":
                    // Older legacy rollouts associate untagged events with the current turn.
                    guard !session.paginated, let turn = active,
                          payload["turn_id"] == nil || payload["turn_id"] as? String == "" || payload["turn_id"] as? String == turn.id,
                          let invocation = payload["invocation"] as? Object else { return true }
                    turn.recordServer(invocation["server"])
                case "patch_apply_end":
                    guard !session.paginated, let turn = active,
                          payload["turn_id"] == nil || payload["turn_id"] as? String == turn.id,
                          let success = payload["success"] as? NSNumber,
                          CFGetTypeID(success) == CFBooleanGetTypeID(), success.boolValue,
                          payload["status"] == nil || payload["status"] as? String == "completed" else { return true }
                    turn.applyChanges(payload["changes"], workspace: workspace)
                case "item_completed":
                    guard session.paginated, let turn = active,
                          payload["thread_id"] as? String == session.id, payload["turn_id"] as? String == turn.id,
                          let item = payload["item"] as? Object else { return true }
                    switch item["type"] as? String {
                    case "UserMessage" where publicDelivery(item):
                        turn.appendPrompt(userText(item))
                        let attachments = (item["content"] as? [Object])?.compactMap { block -> String? in
                            guard ["local_image", "localImage"].contains(block["type"] as? String ?? "") else { return nil }
                            return block["path"] as? String
                        }
                        turn.recordInputs(attachments ?? [])
                    case "AgentMessage":
                        turn.readAssistantMessage(item) {
                            // The on-disk protocol uses AgentMessageContent::Text, not the app-server's flattened text field.
                            guard let content = item["content"] as? [Object] else { return nil }
                            var result = ""
                            for part in content {
                                guard part["type"] as? String == "Text", let text = part["text"] as? String,
                                      result.utf8.count + text.utf8.count <= AIWorkMetadata.maximumReplyBytes else { return nil }
                                result += text
                            }
                            return result
                        }
                    case "McpToolCall" where ["completed", "failed"].contains(item["status"] as? String ?? ""):
                        turn.recordServer(item["server"])
                    case "FileChange" where item["status"] as? String == "completed":
                        turn.applyChanges(item["changes"], workspace: workspace)
                    default: break
                    }
                default: break
                }
            default: break
            }
            if active == nil {
                boundary = lines.consumed
                boundaryWorkspace = withinWorkspace
            }
            return true
        }
        while true {
            // JSON objects and Swift/Objective-C bridging values must be released for
            // every record, including the tools between successive completed turns.
            let next: Bool? = try autoreleasepool {
                guard let record = try lines.next() else { return nil }
                return try consume(record)
            }
            guard let next else { break }
            guard next else { return nil }
            if let receipt = delivery {
                delivery = nil
                if !previousDelivery.isEmpty { try await onFollowingPrompt(previousDelivery, receipt.prompt) }
                try await onReceipt(receipt)
            }
        }
        guard let digest = try anchorDigest(file, at: boundary) else { return nil }
        return Checkpoint(offset: boundary, headerDigest: headerDigest, trailingDigest: digest,
                          workspace: workspace, since: since, until: until, withinWorkspace: boundaryWorkspace, title: session.title,
                          recentPrompts: recentPrompts, lastDelivery: lastDelivery)
    }

    private static func anchorDigest(_ file: CodexHistoryInput, at end: UInt64) throws -> SHA256.Digest? {
        guard let descriptor = file.checkpointDescriptor else { return nil }
        let size = Int(min(4096, end))
        // pread leaves any read-ahead in Lines valid when the fingerprint does not match.
        var tail = Data(count: size)
        let count = try tail.withUnsafeMutableBytes { buffer in
            var read: Int
            repeat {
                read = pread(descriptor, buffer.baseAddress, size, off_t(end - UInt64(size)))
            } while read < 0 && errno == EINTR
            if read < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return read
        }
        return count == size ? SHA256.hash(data: tail) : nil
    }

    private struct Session {
        let id: String
        var workspace: String
        var title: String
        let parent: String?
        let forkDate: Date?
        let paginated: Bool
        var fallbackTitle: String { "Codex chat · " + String(id.suffix(8)) }

        // Forks can contain a replay of an ancestor's header. Its workspace still
        // applies until another header or the owning turn context changes it.
        func workspaceAfterHeader(_ payload: Object, relocated: Bool = false) -> Bool? {
            if relocated {
                guard let owner = Session(payload), owner.id == id, owner.parent == nil else { return nil }
                return false // Every relocated turn must re-establish its own workspace.
            }
            guard let cwd = payload["cwd"] as? String else { return nil }
            let included = sameWorkspace(cwd, workspace)
            guard parent != nil || (payload["id"] as? String == id && included) else { return nil }
            return included
        }

        init?(_ meta: Object) {
            guard supportedSource(meta["source"]),
                  meta["parent_thread_id"] == nil || meta["parent_thread_id"] is NSNull,
                  meta["subagent_history_start_ordinal"] == nil || meta["subagent_history_start_ordinal"] is NSNull,
                  meta["thread_source"] == nil || meta["thread_source"] is NSNull || meta["thread_source"] as? String == "user",
                  let id = identifier(meta["id"]), let cwd = meta["cwd"] as? String,
                  let workspace = normalizedWorkspace(cwd) else { return nil }
            let mode = meta["history_mode"] as? String ?? "legacy"
            guard ["legacy", "paginated"].contains(mode) else { return nil }
            self.paginated = mode == "paginated"
            self.id = id
            self.workspace = workspace
            self.title = (meta["thread_name"] as? String).flatMap(shortTitle) ?? ""
            if let value = meta["forked_from_id"], !(value is NSNull) {
                guard let parent = identifier(value), parent != id, let timestamp = meta["timestamp"] as? String,
                      let start = instant(timestamp) else { return nil }
                self.parent = parent
                self.forkDate = start
            } else {
                self.parent = nil
                self.forkDate = nil
            }
        }
    }

    private static func shortTitle(_ text: String) -> String? {
        var title = ""
        var space = false
        var count = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                space = !title.isEmpty
                continue
            }
            if count >= 96 { title += "…"; break }
            if space { title += " "; space = false }
            title.unicodeScalars.append(scalar)
            count += 1
        }
        return title.isEmpty ? nil : title
    }

    private static func displayTitle(for session: Session, lines source: Lines) throws -> String {
        if !session.title.isEmpty { return session.title }
        let fallback = session.fallbackTitle
        var lines = source
        let limit = lines.consumed + 1_048_576
        var turnID: String?
        var within = true
        var firstPrompt: String?
        for _ in 0..<256 {
            guard let record = try lines.next(before: limit) else { break }
            guard case let .line(data) = record, let row = object(data), let payload = row["payload"] as? Object else {
                turnID = nil
                firstPrompt = nil
                continue
            }
            switch row["type"] as? String {
            case "session_meta":
                // An inherited/replayed header cannot supply the current chat's name.
                turnID = nil
                firstPrompt = nil
                guard let included = session.workspaceAfterHeader(payload) else { return fallback }
                within = included
            case "turn_context":
                if let cwd = contextWorkspace(payload, activeTurn: turnID) {
                    within = sameWorkspace(cwd, session.workspace)
                    if !within { turnID = nil; firstPrompt = nil }
                }
            case "event_msg":
                guard payload["thread_id"] == nil || payload["thread_id"] as? String == session.id else { continue }
                switch payload["type"] as? String {
                case "session_configured":
                    let owner = payload["thread_id"] as? String ?? payload["session_id"] as? String
                    if owner == session.id, let title = (payload["thread_name"] as? String).flatMap(shortTitle) {
                        return title
                    }
                case "turn_started", "task_started":
                    firstPrompt = nil
                    turnID = within ? identifier(payload["turn_id"]) : nil
                    if !session.paginated, let fork = session.forkDate,
                       epoch(payload["started_at"]).map({ $0 > fork }) != true { turnID = nil }
                case "turn_complete", "task_complete":
                    guard let current = turnID, payload["turn_id"] as? String == current else { continue }
                    if payload["error"] == nil || payload["error"] is NSNull, let firstPrompt { return firstPrompt }
                    turnID = nil
                    firstPrompt = nil
                case "turn_aborted", "task_aborted":
                    if payload["turn_id"] == nil || payload["turn_id"] as? String == turnID {
                        turnID = nil
                        firstPrompt = nil
                    }
                case "user_message" where !session.paginated:
                    if publicDelivery(payload), firstPrompt == nil, let current = turnID,
                       payload["turn_id"] == nil || payload["turn_id"] as? String == current {
                        firstPrompt = visibleUserText(payload["message"] as? String).flatMap(shortTitle)
                    }
                case "item_completed" where session.paginated:
                    if firstPrompt == nil, let current = turnID, payload["thread_id"] as? String == session.id,
                       payload["turn_id"] as? String == current, let item = payload["item"] as? Object,
                       item["type"] as? String == "UserMessage", publicDelivery(item) {
                        firstPrompt = visibleUserText(userText(item)).flatMap(shortTitle)
                    }
                default: break
                }
            default: break
            }
        }
        // A busy first turn may extend beyond the bounded preview. Its explicit,
        // thread-owned user message is still appropriate as a display label.
        return firstPrompt ?? fallback
    }

    private static func visibleUserText(_ value: String?) -> String? {
        guard let value else { return nil }
        // Only unwrap an IDE context block. The same heading can be part of a real prompt.
        if value.hasPrefix("# Context from my IDE setup:"),
           let marker = value.range(of: #"(?m)^## My request for Codex:[ \t]*\r?$"#, options: .regularExpression) {
            return String(value[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private static func contextWorkspace(_ payload: Object, activeTurn: String?, relocatedThread: String? = nil) -> String? {
        if let relocatedThread {
            guard let activeTurn, payload["turn_id"] as? String == activeTurn,
                  payload["thread_id"] == nil || payload["thread_id"] as? String == relocatedThread else { return nil }
        }
        if let activeTurn, let owner = payload["turn_id"] as? String, owner != activeTurn { return nil }
        return payload["cwd"] as? String
    }

    private static func userText(_ item: Object) -> String? {
        guard let input = item["content"] as? [Object] else { return nil }
        let texts = input.filter { $0["type"] as? String == "text" }
        let parts = texts.compactMap { $0["text"] as? String }
        return parts.count == texts.count ? parts.joined() : nil
    }

    private final class Turn {
        private enum Reply {
            case unseen, unavailable, unphased(String), final(String)
        }

        let id: String
        let started: Date?
        let recordedStart: Date?
        var withinWorkspace: Bool
        var valid = true
        private var prompts: [String] = []
        private var inputNames: [String]?

        func recordInputs(_ paths: [String]) {
            guard valid, withinWorkspace, !paths.isEmpty else { return }
            inputNames = AIWorkMetadata.inputNames((inputNames ?? []) + paths)
        }
        private var reply: Reply = .unseen
        private var lastCommentary: String?
        private var trailingNonFinalDelivery = false
        private var mcpServers = Set<String>()
        private var promptBytes = 0
        private var changes: [String: Change] = [:]
        private var snapshotBytes = 0

        init(id: String, started: Date?, recordedStart: Date?, withinWorkspace: Bool) {
            self.id = id
            self.started = started
            self.recordedStart = recordedStart
            self.withinWorkspace = withinWorkspace
        }

        func appendPrompt(_ value: String?) {
            guard valid else { return }
            guard withinWorkspace else { valid = false; return }
            guard let value else { valid = false; return }
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            promptBytes += value.utf8.count + (prompts.isEmpty ? 0 : 2)
            guard promptBytes <= maximumPromptBytes else { valid = false; return }
            prompts.append(value)
            reply = .unseen
            lastCommentary = nil
            trailingNonFinalDelivery = false
        }

        func recordServer(_ raw: Any?) {
            guard valid, withinWorkspace, let name = raw as? String, AIWorkMetadata.validMCPServer(name),
                  mcpServers.count < AIWorkMetadata.maximumMCPServers else { return }
            mcpServers.insert(name)
        }

        func readAssistantMessage(_ item: Object, text: () -> String?) {
            guard valid, withinWorkspace else { valid = false; return }
            let phase = item["phase"] as? String
            trailingNonFinalDelivery = phase == "commentary" || !publicDelivery(item)
            // A later progress update or async delivery does not replace an explicit final.
            if case .final = reply, phase != "final_answer" || !publicDelivery(item) { return }
            guard publicAssistantMessage(item), let message = text(), AIWorkMetadata.validReply(message) else {
                reply = .unavailable
                return
            }
            if phase == "commentary" {
                lastCommentary = message
                return
            }
            reply = phase == "final_answer" ? .final(message) : .unphased(message)
        }

        private func finalReply(for session: Session, completion: Object) -> String? {
            let completed = completion["last_agent_message"] as? String
            switch reply {
            case .final(let message): return message
            case .unphased(let message): return message == completed ? message : nil
            case .unavailable: return nil
            case .unseen:
                // Legacy sessions can omit the agent event entirely. Paginated forks require an
                // explicitly thread-owned item before any assistant text is attributed to this turn.
                guard !session.paginated, let completed, completed != lastCommentary,
                      AIWorkMetadata.validReply(completed) else { return nil }
                return completed
            }
        }

        func applyChanges(_ value: Any?, workspace: String) {
            guard valid else { return }
            guard withinWorkspace else { valid = false; return }
            guard let raw = value as? Object else { valid = false; return }
            for key in raw.keys.sorted() {
                guard let change = raw[key] as? Object, let kind = change["type"] as? String else { valid = false; return }
                let path = relativePath(key, workspace: workspace)
                switch kind {
                case "add":
                    guard let path else { continue }
                    guard let contents = change["content"] as? String else { valid = false; return }
                    assign(path, operation: "created", contents: contents)
                case "delete":
                    if let path { assign(path, operation: "deleted") }
                case "update":
                    if let moved = change["move_path"] as? String {
                        if let path { assign(path, operation: "deleted") }
                        if let target = relativePath(moved, workspace: workspace) { assign(target, operation: "updated") }
                    } else if let path {
                        assign(path, operation: changes[path]?.operation == "created" ? "created" : "updated")
                    }
                default: continue
                }
                if !valid { return }
            }
        }

        private func assign(_ path: String, operation: String, contents: String? = nil) {
            guard changes[path] != nil || changes.count < 128 else { valid = false; return }
            snapshotBytes -= changes[path]?.bytes?.count ?? 0
            var bytes: Data?
            if let contents, contents.utf8.count <= maximumSnapshotBytes - snapshotBytes {
                bytes = Data(contents.utf8)
                snapshotBytes += bytes?.count ?? 0
            }
            changes[path] = Change(operation: operation, bytes: bytes)
        }

        func receipt(for session: Session, completion: Object, recordedEnd: String?, since: Date?, until: Date?) -> AIWorkReceipt? {
            let start = started ?? epoch(completion["started_at"])
            let sourceDate = start ?? epoch(completion["completed_at"]) ?? recordedStart ?? recordedEnd.flatMap(instant)
            guard valid, withinWorkspace, !prompts.isEmpty, let date = sourceDate,
                  CodexImportWindow(since: since, until: until).contains(date) else { return nil }
            // Legacy forks may physically contain turns copied from a private parent. Their outer
            // JSONL timestamps can be rewritten during the copy; use the original turn start.
            if !session.paginated, let fork = session.forkDate, start.map({ $0 > fork }) != true { return nil }
            let answer = finalReply(for: session, completion: completion)
            var reported = changes
            let (citations, linkedFiles) = answer.map {
                presentedOutputs(in: $0, workspace: session.workspace, changes: changes)
            } ?? ([], [])
            let explicit = Set(citations + linkedFiles)
            if reported.count < 128 {
                for path in (citations + linkedFiles) where reported[path] == nil {
                    reported[path] = Change(operation: "referenced", bytes: nil)
                    if reported.count == 128 { break }
                }
            }
            let outputs = reported.sorted { $0.key < $1.key }.map { path, change in
                AIWorkReceipt.Output(rolloutID: outputID(thread: session.id, turn: id, path: path),
                                     path: path, operation: change.operation, bytes: change.bytes)
            }
            let prompt = prompts.joined(separator: "\n\n")
            var receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: session.workspace,
                threadID: session.id, threadTitle: session.title, parentThreadID: session.parent,
                turnID: id, occurredAt: date, prompt: prompt, outputs: outputs,
                assistantReply: answer,
                mcpServers: mcpServers.isEmpty ? nil : mcpServers.sorted())
            receipt.recordedInputNames = inputNames
            receipt.deliveredOutputIDs = Set(outputs.filter {
                $0.operation != "deleted" && (explicit.isEmpty ? AIWorkMetadata.isDeliverablePath($0.path) : explicit.contains($0.path))
            }.map(\.id))
            let newReferences = Set(linkedFiles).subtracting(citations)
            receipt.newlyLinkedOutputIDs = Set(outputs.filter {
                $0.operation == "referenced" && newReferences.contains($0.path)
            }.map(\.id))
            receipt.recoveredCompletionAfterCommentary = answer != nil && trailingNonFinalDelivery
            guard (try? receipt.validate()) != nil else { return nil }
            return receipt
        }
    }

    private struct Change {
        let operation: String
        let bytes: Data?
    }

    private static func supportedSource(_ value: Any?) -> Bool {
        if let name = value as? String { return ["cli", "vscode", "exec", "mcp", "appserver"].contains(name.lowercased()) }
        guard let custom = (value as? Object)?["custom"] as? String else { return false }
        return ["appserver", "codex", "chatgpt"].contains(custom.lowercased())
    }

    private static func identifier(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 512,
              text.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil else { return nil }
        return text
    }

    private static func epoch(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let seconds = Int64(number.stringValue), (0...253_402_300_799).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func instant(_ text: String) -> Date? {
        guard text.utf8.count <= 40 else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
    }

    private static func normalizedWorkspace(_ raw: String) -> String? {
        guard raw.first == "/", raw.utf8.count <= 4096, !raw.contains("\\"),
              raw.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let components = raw.split(separator: "/")
        guard components.allSatisfy({ $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else { return nil }
        let path = "/" + components.joined(separator: "/")
        // Realpath, when possible, joins aliases used by older workspace bookmarks.
        // Missing or moved workspaces still have a usable identity in the history.
        return (try? AIWorkExportFolder.workspacePath(URL(fileURLWithPath: path))) ?? CodexSessionFolder.expandingSystemAlias(path)
    }

    private static func sameWorkspace(_ cwd: String, _ selected: String) -> Bool {
        guard cwd.hasPrefix("/") else { return false }
        if cwd == selected { return true }
        guard let lhs = normalizedWorkspace(cwd), let rhs = normalizedWorkspace(selected) else { return false }
        return lhs == rhs
    }

    private static func relativePath(_ raw: String, workspace: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= 4096, !raw.contains("://"), !raw.contains("\\"),
              !raw.split(separator: "/").contains(".."), raw.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let root = URL(fileURLWithPath: workspace, isDirectory: true)
        let realRoot = (try? AIWorkExportFolder.workspacePath(root)) ?? workspace
        let realPrefix = realRoot == "/" ? "/" : realRoot + "/"
        var parts = raw.split(separator: "/").filter { $0 != "." }
        if raw.hasPrefix("/") {
            let absolute = "/" + parts.joined(separator: "/")
            let alternate = ["/tmp/", "/var/", "/etc/"].contains(where: absolute.hasPrefix) ? "/private" + absolute : absolute
            guard let matched = [absolute, alternate].first(where: { $0.hasPrefix(realPrefix) }) else { return nil }
            parts = matched.dropFirst(realPrefix.count).split(separator: "/")
        }
        guard !parts.isEmpty, parts.allSatisfy({ $0.utf8.count <= 255 }) else { return nil }
        let relative = parts.joined(separator: "/")
        // Use POSIX realpath for any existing ancestor. Foundation's standardizedFileURL
        // rewrites /private prefixes differently for a missing leaf and its existing parent.
        while !parts.isEmpty {
            let probe = URL(fileURLWithPath: realPrefix + parts.joined(separator: "/"))
            if let target = try? AIWorkExportFolder.workspacePath(probe) {
                guard target.hasPrefix(realPrefix) || target == realRoot else { return nil }
                break
            }
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: probe.path)) != nil { return nil }
            parts.removeLast()
        }
        return relative
    }

    // DaBin stores an explicit output citation as a reference, never as proof of historical bytes.
    private static let citation = try! NSRegularExpression(
        pattern: #"^:codex-file-citation\{\s*(path|purpose)\s*=\s*("(?:[^"\\]|\\.)*")\s+(path|purpose)\s*=\s*("(?:[^"\\]|\\.)*")\s*\}$"#)

    private static let fileLink = try! NSRegularExpression(
        pattern: #"\[([^\[\]\n]{1,300})\]\(\s*(?:<([^<>\n]{1,4096})>|((?:\\[ ()]|[^\\\s()])+))\s*\)"#)

    private static let handoffLabels: Set<Substring> = [
        "download", "deliverable", "exported", "generated", "finished", "final"
    ]
    private static let handoffVerbs: Set<Substring> = [
        "created", "generated", "exported", "saved", "wrote", "produced", "finished", "download", "attached"
    ]
    private static let referenceWords: Set<Substring> = [
        "reference", "references", "source", "input", "existing", "original", "previous", "documentation"
    ]

    private static func words(in label: String) -> [Substring] {
        label.lowercased().split { !$0.isLetter }
    }

    private static func isHandoffLabel(_ label: String, words labelWords: [Substring], path: String,
                                       after leadIn: String) -> Bool {
        let filename = (path as NSString).lastPathComponent
        if label.caseInsensitiveCompare(filename) != .orderedSame,
           labelWords.first.map(handoffLabels.contains) == true || labelWords.last == "download" { return true }
        let leadWords = words(in: leadIn)
        guard leadWords.count <= 12, referenceWords.isDisjoint(with: leadWords),
              !leadWords.contains("from"), !leadWords.contains("using"),
              let firstVerb = leadWords.drop(while: { $0 == "i" || $0 == "have" }).first else { return false }
        return handoffVerbs.contains(firstVerb)
    }

    private static func presentedOutputs(in reply: String, workspace: String, changes: [String: Change]) -> ([String], [String]) {
        var citations: [String] = []
        var links: [String] = []
        var linked = Set<String>()
        var fence: (Character, Int)?
        for raw in reply.split(whereSeparator: \.isNewline) {
            let indent = raw.prefix { $0 == " " }.count
            guard indent < 4 else { continue }
            let line = raw.dropFirst(indent)
            guard let first = line.first, first != "\t" else { continue }
            if first == "`" || first == "~" {
                let count = line.prefix { $0 == first }.count
                if let open = fence {
                    if first == open.0, count >= open.1,
                       line.dropFirst(count).allSatisfy(\.isWhitespace) { fence = nil }
                } else if count >= 3 { fence = (first, count) }
                if count >= 3 { continue }
            }
            guard fence == nil, line.utf8.count <= 16_384 else { continue }
            let value = String(line).trimmingCharacters(in: .whitespaces)
            let text = value as NSString
            let range = NSRange(location: 0, length: text.length)
            if value.hasPrefix(":codex-file-citation{") {
                guard let match = citation.firstMatch(in: value, range: range) else { continue }
                let key = text.substring(with: match.range(at: 1))
                guard key != text.substring(with: match.range(at: 3)) else { continue }
                let purpose = text.substring(with: match.range(at: key == "purpose" ? 2 : 4))
                let literal = text.substring(with: match.range(at: key == "path" ? 2 : 4))
                if purpose == #""output""#,
                   let rawPath = try? JSONDecoder().decode(String.self, from: Data(literal.utf8)),
                   rawPath.hasPrefix("/"), let path = relativePath(rawPath, workspace: workspace),
                   changes[path]?.operation != "deleted", AIWorkMetadata.canPresentCodexFile(path),
                   !citations.contains(path) { citations.append(path) }
            } else if value.contains("](") {
                var linkBoundary = 0
                for match in fileLink.matches(in: value, range: range) {
                    let leadIn = text.substring(with: NSRange(location: linkBoundary, length: match.range.location - linkBoundary))
                    defer { linkBoundary = NSMaxRange(match.range) }
                    // Do not interpret markdown examples inside a code span as a handoff.
                    if text.substring(to: match.range.location).filter({ $0 == "`" }).count % 2 != 0 { continue }
                    let label = text.substring(with: match.range(at: 1))
                    let labelWords = words(in: label)
                    let target = text.substring(with: match.range(at: match.range(at: 2).location == NSNotFound ? 3 : 2))
                    let unescaped = target.replacingOccurrences(of: #"\\([ ()])"#, with: "$1", options: .regularExpression)
                    guard let rawPath = unescaped.removingPercentEncoding, !rawPath.contains("#"), !rawPath.contains("?"),
                          !rawPath.contains(":"), let path = relativePath(rawPath, workspace: workspace),
                          changes[path]?.operation != "deleted", AIWorkMetadata.canPresentCodexFile(path),
                          rawPath.hasPrefix("/") || changes[path] != nil,
                          referenceWords.isDisjoint(with: labelWords) else { continue }
                    // A file link in an answer can point at a preexisting asset. Require a
                    // clear handoff or a matching recorded change to an end-user file.
                    guard isHandoffLabel(label, words: labelWords, path: path, after: leadIn)
                        || (changes[path] != nil && AIWorkMetadata.isDeliverablePath(path)) else { continue }
                    if linked.insert(path).inserted { links.append(path) }
                    if citations.count + links.count == 128 { break }
                }
            }
            if citations.count + links.count >= 128 { break }
        }
        return (citations, links)
    }

    private static func outputID(thread: String, turn: String, path: String) -> String {
        // The earlier exporter hashes Python's json.dumps(..., ensure_ascii=False), including
        // the space between fields. Validated IDs/paths contain no control characters.
        let fields = [thread, turn, path].map {
            "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let key = "[" + fields.joined(separator: ", ") + "]"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func object(_ line: Data) -> Object? {
        (try? JSONSerialization.jsonObject(with: line)) as? Object
    }

    private enum Record { case line(Data), oversized }

    /// Large image tool results can dwarf the visible conversation. Shorten only runs of
    /// printable ASCII inside JSON strings; keep every quote, escape and structural byte.
    /// The reduced JSON is examined only to identify an ignorable outer record. Its text
    /// never becomes a prompt, reply or file, and never enters a checkpoint.
    private struct OpaqueRow {
        private static let prefix = try! NSRegularExpression(
            pattern: #"^\{"timestamp":"[0-9T:.Z+\-]{1,48}",(?:"ordinal":[0-9]{1,20},)?"type":"(?:response_item|compacted)","payload":\{"#)
        private static let maximumBytes = 512 * 1024
        private var reduced = Data()
        private var quoted = false
        private var escaped = false
        private var runLength = 0

        init?(prefix bytes: Data) {
            let start = String(decoding: bytes.prefix(192), as: UTF8.self) as NSString
            guard Self.prefix.firstMatch(in: start as String, range: NSRange(location: 0, length: start.length)) != nil else { return nil }
        }

        mutating func append(_ bytes: Data) -> Bool {
            bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                for byte in buffer {
                    if quoted && !escaped && byte >= 32 && byte < 127 && byte != 34 && byte != 92 {
                        // Longer than every accepted envelope key and discriminator.
                        guard runLength < 96 else { continue }
                        runLength += 1
                    } else {
                        runLength = 0
                        if escaped { escaped = false }
                        else if quoted && byte == 92 { escaped = true }
                        else if byte == 34 { quoted.toggle() }
                    }
                    guard reduced.count < Self.maximumBytes else { return false }
                    reduced.append(byte)
                }
                return true
            }
        }

        var isUnambiguous: Bool {
            guard !quoted, !escaped, let row = object(reduced),
                  let kind = row["type"] as? String, kind == "response_item" || kind == "compacted",
                  row["payload"] is Object else { return false }
            let allowed: Set<String> = ["timestamp", "ordinal", "type", "payload"]
            guard Set(row.keys).isSubset(of: allowed) else { return false }
            // A dictionary decoder coalesces duplicate (including escaped) keys. Count
            // the actual outer members and reject trailing material after the object.
            var depth = 0, commas = 0
            var inString = false, escape = false, closed = false
            for byte in reduced {
                if closed {
                    if byte != 32 && byte != 9 && byte != 13 { return false }
                } else if escape { escape = false }
                else if inString && byte == 92 { escape = true }
                else if byte == 34 { inString.toggle() }
                else if !inString {
                    switch byte {
                    case 123, 91: depth += 1
                    case 125, 93:
                        depth -= 1
                        if depth == 0 { closed = true }
                    case 44 where depth == 1: commas += 1
                    default: break
                    }
                }
            }
            return closed && commas + 1 == row.count
        }
    }

    private struct Lines {
        let file: CodexHistoryInput
        private var chunk = Data()
        private var offset = 0
        private(set) var consumed: UInt64

        init(file: CodexHistoryInput, offset: UInt64 = 0) {
            self.file = file
            self.consumed = offset
        }

        mutating func next(before limit: UInt64 = .max, rejectOversized: Bool = false) throws -> Record? {
            var line = Data()
            var oversized = false
            var opaque: OpaqueRow?
            let sizeError = CaptureStoreError.invalidOriginal("A record in this Codex chat exceeds the 16 MiB reading limit. You can still search its saved exchanges.")
            while true {
                try Task.checkCancellation()
                guard consumed < limit else {
                    if rejectOversized && oversized { throw sizeError }
                    return nil
                }
                if offset == chunk.endIndex {
                    chunk = try file.read(upToCount: Int(min(64 * 1024, limit - consumed))) ?? Data()
                    offset = chunk.startIndex
                    guard !chunk.isEmpty else {
                        if rejectOversized && oversized { throw sizeError }
                        return nil // The tail can be an in-progress append.
                    }
                }
                let available = offset + Int(min(UInt64(chunk.endIndex - offset), limit - consumed))
                let terminator = chunk[offset..<available].firstIndex(of: 10)
                let end = terminator ?? available
                if !oversized && line.count + end - offset <= AIWorkReceipt.maximumBytes {
                    line.append(chunk[offset..<end])
                } else {
                    if !oversized {
                        oversized = true
                        opaque = OpaqueRow(prefix: line)
                        if opaque?.append(line) == false { opaque = nil }
                        line.removeAll(keepingCapacity: false)
                    }
                    if opaque?.append(chunk[offset..<end]) == false { opaque = nil }
                    if rejectOversized && opaque == nil { throw sizeError }
                }
                consumed += UInt64(end - offset)
                offset = end
                if terminator != nil {
                    consumed += 1
                    offset += 1
                    if opaque?.isUnambiguous == true {
                        opaque = nil
                        oversized = false
                        continue
                    }
                    if rejectOversized && oversized { throw sizeError }
                    return oversized ? .oversized : .line(line)
                }
            }
        }
    }
}

private extension AIWorkReceipt.Output {
    init(rolloutID: String, path: String, operation: String, bytes: Data?) {
        self.id = rolloutID
        self.path = path
        self.operation = operation
        self.contentBase64 = bytes
        self.verification = bytes.map(OriginalVerification.forBytes)
    }
}

extension CodexRolloutReader {
    private struct VisibleTurn {
        let id: String
        let recorded: Date?
        let started: Date?
        var valid: Bool
        var allowCompletionReply = true
        var lastAssistant: String?
        var history = CodexVisibleHistory()
        private var occurrences: [String: Int] = [:]

        init(id: String, recorded: Date?, started: Date?, valid: Bool) {
            self.id = id
            self.recorded = recorded
            self.started = started
            self.valid = valid
        }

        mutating func append(_ role: CodexVisibleMessage.Role, text: String?, sourceID: Any?, date: Date?) throws {
            guard valid, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let key: String
            if let source = identifier(sourceID) { key = "item:" + source }
            else {
                // Legacy messages have no item ID. The occurrence counter keeps two
                // identical user messages separate and is stable when a rollout is copied.
                let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
                let basis = role.rawValue + ":" + digest
                let index = occurrences[basis, default: 0]
                occurrences[basis] = index + 1
                key = "text:\(index):" + digest
            }
            let eventID = "\(id.utf8.count):" + id + ":" + role.rawValue + ":" + key
            try history.append(CodexVisibleMessage(id: eventID, role: role, text: text, date: date ?? started ?? recorded))
        }

        func commit(to result: inout CodexVisibleHistory, session: Session, window: CodexImportWindow,
                    completionStart: Date? = nil, completionEnd: Date? = nil, recordedEnd: Date? = nil) throws {
            guard valid else { return }
            let originalStart = started ?? completionStart
            if !session.paginated, let fork = session.forkDate, originalStart.map({ $0 > fork }) != true { return }
            guard window.contains(originalStart ?? completionEnd ?? recorded ?? recordedEnd) else { return }
            for message in history.messages { try result.append(message) }
        }
    }

    static func readVisible(file: CodexHistoryInput, workspace: String, threadID: String, since: Date?, until: Date? = nil,
                            allowRelocated: Bool = false, into result: inout CodexVisibleHistory) throws -> Bool {
        var lines = Lines(file: file)
        let session: Session
        do {
            guard let owner = try header(in: &lines).session, owner.id == threadID else { return false }
            session = owner
        } catch CaptureStoreError.invalidOriginal { return false }
        let relocated = !sameWorkspace(session.workspace, workspace)
        guard !relocated || (allowRelocated && session.parent == nil) else { return false }
        let size = try file.snapshotLimit()

        var withinWorkspace = !relocated
        var foundWorkspace = !relocated
        var active: VisibleTurn?
        let window = CodexImportWindow(since: since, until: until)
        func consume(_ data: Data) throws {
            guard let row = object(data), let payload = row["payload"] as? Object else {
                throw CaptureStoreError.invalidOriginal("This chat contains an unreadable history record.")
            }
            guard payload["thread_id"] == nil || payload["thread_id"] as? String == session.id else { return }
            switch row["type"] as? String {
            case "session_meta":
                active = nil
                guard let included = session.workspaceAfterHeader(payload, relocated: relocated) else {
                    throw CaptureStoreError.invalidOriginal("The conversation identity changed inside this history file.")
                }
                withinWorkspace = included
            case "turn_context":
                if let cwd = contextWorkspace(payload, activeTurn: active?.id, relocatedThread: relocated ? session.id : nil) {
                    withinWorkspace = sameWorkspace(cwd, workspace)
                    if withinWorkspace { foundWorkspace = true } else { active?.valid = false }
                } else if relocated {
                    withinWorkspace = false
                    active?.valid = false
                }
            case "event_msg":
                let event = payload["type"] as? String
                let date = (row["timestamp"] as? String).flatMap(instant)
                if event == "task_started" || event == "turn_started" {
                    try active?.commit(to: &result, session: session, window: window)
                    let start = epoch(payload["started_at"])
                    let outsideWindow = start.map { !window.contains($0) } ?? false
                    let inherited = !session.paginated && session.forkDate.flatMap { fork in start.map { $0 <= fork } } == true
                    if relocated { withinWorkspace = false }
                    active = identifier(payload["turn_id"]).map {
                        VisibleTurn(id: $0, recorded: date, started: start, valid: (relocated || withinWorkspace) && !outsideWindow && !inherited)
                    }
                    return
                }
                guard let owner = active?.id, payload["turn_id"] == nil || payload["turn_id"] as? String == owner else { return }
                if relocated && !withinWorkspace {
                    let item = payload["item"] as? Object
                    if event == "user_message" || event == "agent_message" ||
                        (event == "item_completed" && ["UserMessage", "AgentMessage"].contains(item?["type"] as? String ?? "")) {
                        active?.valid = false
                    }
                    if ["task_complete", "turn_complete", "task_aborted", "turn_aborted"].contains(event) { active = nil }
                    return
                }
                switch event {
                case "user_message" where !session.paginated:
                    guard publicDelivery(payload) else { return }
                    try active?.append(.user, text: visibleUserText(payload["message"] as? String),
                                       sourceID: payload["client_id"] ?? payload["item_id"], date: date)
                case "agent_message" where !session.paginated:
                    guard publicAssistantMessage(payload) else { active?.allowCompletionReply = false; return }
                    if payload["phase"] as? String == "final_answer" { active?.allowCompletionReply = false }
                    active?.lastAssistant = payload["message"] as? String
                    try active?.append(.assistant, text: payload["message"] as? String,
                                       sourceID: payload["item_id"], date: date)
                case "item_completed" where session.paginated:
                    guard payload["thread_id"] as? String == session.id, payload["turn_id"] as? String == owner,
                          let item = payload["item"] as? Object, publicDelivery(item) else { return }
                    if item["type"] as? String == "UserMessage" {
                        try active?.append(.user, text: visibleUserText(userText(item)), sourceID: item["id"] ?? item["client_id"], date: date)
                    } else if item["type"] as? String == "AgentMessage", publicAssistantMessage(item),
                              let parts = item["content"] as? [Object] {
                        let text = parts.compactMap { $0["type"] as? String == "Text" ? $0["text"] as? String : nil }.joined()
                        try active?.append(.assistant, text: text, sourceID: item["id"], date: date)
                    }
                case "turn_complete", "task_complete":
                    guard payload["turn_id"] as? String == owner else { return }
                    if !session.paginated, active?.allowCompletionReply == true,
                       payload["error"] == nil || payload["error"] is NSNull,
                       let final = payload["last_agent_message"] as? String, final != active?.lastAssistant {
                        try active?.append(.assistant, text: final,
                                           sourceID: nil, date: date)
                    }
                    try active?.commit(to: &result, session: session, window: window,
                                       completionStart: epoch(payload["started_at"]), completionEnd: epoch(payload["completed_at"]),
                                       recordedEnd: date)
                    active = nil
                case "turn_aborted", "task_aborted":
                    try active?.commit(to: &result, session: session, window: window)
                    active = nil
                default: break
                }
            default: break // Raw model inputs, tool payloads and reasoning are never conversation messages.
            }
        }
        // A local rollout can contain gigabytes of tool traffic and only a few visible messages.
        // Release temporary Foundation JSON objects and chunk buffers after each record.
        while true {
            let consumed = try autoreleasepool {
                guard let record = try lines.next(before: size, rejectOversized: true) else { return false }
                guard case let .line(data) = record else { throw CodexVisibleHistory.tooLarge }
                try consume(data)
                return true
            }
            if !consumed { break }
        }
        try active?.commit(to: &result, session: session, window: window)
        return foundWorkspace
    }

    private static func publicDelivery(_ fields: Object) -> Bool {
        (fields["delivery"] == nil || fields["delivery"] is NSNull) &&
            (fields["moderation"] == nil || fields["moderation"] is NSNull)
    }

    private static func publicAssistantMessage(_ fields: Object) -> Bool {
        let phase = fields["phase"]
        return publicDelivery(fields) && (phase == nil || phase is NSNull ||
            phase as? String == "commentary" || phase as? String == "final_answer")
    }
}
