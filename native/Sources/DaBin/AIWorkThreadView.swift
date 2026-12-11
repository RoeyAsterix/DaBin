import SwiftUI

struct CodexDeliverableKey: Hashable {
    let workspace: String
    let thread: String
    let path: String

    init?(_ capture: Capture) {
        guard let work = capture.aiWork, work.isCodexDeliverable, let path = work.path else { return nil }
        workspace = work.workspace
        thread = work.threadID
        self.path = path
    }
}

struct AIWorkDayKey: Hashable {
    let source: String
    let workspace: String
    let thread: String
    let day: String
    let deliverablePath: String?

    init?(_ capture: Capture) {
        guard let work = capture.aiWork else { return nil }
        source = work.source
        workspace = work.workspace
        thread = work.threadID
        day = capture.captureDay
        // Imported Codex files are individual deliverables. Keep same-day revisions
        // of that path together, independently of other outputs in the same chat.
        deliverablePath = work.source == "Codex" ? work.path : nil
    }
}

private func aiWorkFileName(_ path: String) -> String {
    (path as NSString).lastPathComponent
}

struct AIWorkDaySummary {
    let lead: Capture
    let fileCount: Int
    let turnCount: Int
    let approved: Capture?

    /// The feed supplies newest-first receipts. Prefer the most recent output
    /// for the day's label, even when a prompt-only follow-up came afterwards.
    init(group: CaptureCardGroup) {
        let files = group.captures.filter { $0.aiWork?.path != nil }
        lead = files.first ?? group.primary
        approved = group.captures.filter { $0.aiApproval != nil }.max {
            ($0.aiApproval?.approvedAt ?? .distantPast) < ($1.aiApproval?.approvedAt ?? .distantPast)
        }
        fileCount = Set(files.compactMap { $0.aiWork?.path }).count
        turnCount = Set(group.captures.compactMap { $0.aiWork?.turnID }).count
    }

    var countLabel: String {
        let isMake = lead.aiWork?.source == "Figma Make"
        let unit = isMake ? (turnCount == 1 ? "save" : "saves") : (turnCount == 1 ? "prompt" : "prompts")
        let prompts = "\(turnCount) " + unit
        guard fileCount > 0 else { return prompts }
        return prompts + " · \(fileCount) " + (fileCount == 1 ? "file" : "files")
    }

    var title: String {
        guard let work = lead.aiWork else { return lead.title }
        return work.path.map(aiWorkFileName) ?? (work.isFigmaLinkOnly ? work.threadTitle : String(work.prompt.prefix(180)))
    }
}

final class AIWorkThreadHistory {
    struct Turn: Identifiable {
        let id: String
        let first: Capture
        let members: [Capture]
        let prompt: String
        let reply: String?
    }

    struct MessagePair: Sendable {
        let prompt: String
        let reply: String?
        var context: [String] = []

        /// Keep one search result per exchange, including exchanges with several files.
        static func matches(in messages: [Self], query: String) throws -> [Int] {
            let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { return [] }
            var result: [Int] = []
            for (index, message) in messages.enumerated() {
                try Task.checkCancellation()
                if range(of: phrase, in: message.prompt) != nil
                    || message.reply.flatMap({ range(of: phrase, in: $0) }) != nil
                    || message.context.contains(where: { range(of: phrase, in: $0) != nil }) {
                    result.append(index)
                }
            }
            return result
        }

        static func range(of query: String, in text: String) -> Range<String.Index>? {
            text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                       locale: Locale(identifier: "en_US_POSIX"))
        }
    }
    struct SavedChatContext {
        var preceding: [String]
        var following: String?

        func searchDocument(for turn: Turn) -> MessagePair {
            MessagePair(prompt: turn.prompt, reply: turn.reply,
                        context: preceding + (following.map { [$0] } ?? []))
        }
    }

    struct RelatedThread: Identifiable {
        let anchor: Capture
        let reason: String
        var id: UUID { anchor.id }
    }
    let turns: [Turn]
    let related: [RelatedThread]
    private(set) lazy var files = turns.flatMap(\.members).filter { $0.aiWork?.path != nil }
    private let turnIndices: [String: Int]
    private(set) lazy var savedChatContext = projectSavedChatContext()

    func index(ofTurn id: String) -> Int? { turnIndices[id] }

    func nextPrompt(after index: Int) -> Turn? {
        guard turns.indices.contains(index), index + 1 < turns.count else { return nil }
        let next = turns[index + 1]
        // Legacy receipts may share a completion timestamp. A filename tie-break
        // orders them for display, but cannot establish which prompt followed.
        let currentTime = turns[index].first.capturedAt
        guard index == 0 || turns[index - 1].first.capturedAt < currentTime,
              currentTime < next.first.capturedAt,
              index + 2 == turns.count || next.first.capturedAt < turns[index + 2].first.capturedAt else { return nil }
        return next
    }

    /// A receipt stores nearby prompts independently. Keep each saved exchange
    /// authoritative and use its context to fill gaps in the chat.
    private func projectSavedChatContext() -> [SavedChatContext] {
        var result: [SavedChatContext] = []
        result.reserveCapacity(turns.count)
        var recentPrompts: [String] = []
        for (index, turn) in turns.enumerated() {
            var preceding = turn.first.aiWork?.precedingPrompts ?? []
            if index > 0, nextPrompt(after: index - 1)?.id == turn.id {
                // Match a sequence at a boundary, not every mention of a phrase.
                // Two separately saved turns can deliberately have identical prompts.
                let overlap = (0...min(recentPrompts.count, preceding.count)).last {
                    recentPrompts.suffix($0).elementsEqual(preceding.prefix($0))
                } ?? 0
                preceding.removeFirst(overlap)
                if let previousFollowing = result[index - 1].following {
                    if previousFollowing == preceding.first
                        || (preceding.isEmpty && previousFollowing == turn.prompt) {
                        result[index - 1].following = nil
                    } else {
                        recentPrompts.append(previousFollowing)
                    }
                }
            } else {
                // The order of receipts with tied dates cannot establish overlap.
                recentPrompts.removeAll()
            }
            result.append(SavedChatContext(preceding: preceding, following: turn.first.aiWork?.followingPrompt))
            recentPrompts = Array((recentPrompts + preceding + [turn.prompt]).suffix(2))
        }
        return result
    }

    private let latestByPath: [String: Capture]
    private let versionByID: [UUID: Int]
    private let comparisonRecords: [String: [Capture]]

    func version(for item: Capture) -> Int? { versionByID[item.id] }

    private func comparisonSeries(for item: Capture) -> [Capture] {
        guard let work = item.aiWork, work.operation != "deleted", let path = work.path,
              let records = comparisonRecords[path], let origin = records.first?.aiWork,
              origin.source == work.source, origin.workspace == work.workspace, origin.threadID == work.threadID else { return [] }
        return records
    }

    func hasEarlierComparison(for item: Capture) -> Bool {
        comparisonSeries(for: item).first.map { $0.capturedAt < item.capturedAt } ?? false
    }

    /// A mention can establish an earlier request even when no file bytes were saved.
    func earlierRecords(for item: Capture) -> [Capture] {
        Array(comparisonSeries(for: item).prefix { $0.capturedAt < item.capturedAt }.reversed())
    }

    func laterUpdate(for item: Capture) -> Capture? {
        guard let path = item.aiWork?.path, let latest = latestByPath[path],
              latest.capturedAt > item.capturedAt else { return nil }
        return latest
    }

    init(anchor: AIWorkMetadata, captures: [Capture]) {
        var threads: [String: [Capture]] = [:]
        var byTurn: [String: [Capture]] = [:]
        for item in captures {
            guard let work = item.aiWork, work.source == anchor.source,
                  work.workspace == anchor.workspace else { continue }
            threads[work.threadID, default: []].append(item)
            if work.threadID == anchor.threadID { byTurn[work.turnID, default: []].append(item) }
        }
        let current = threads[anchor.threadID] ?? []
        turns = byTurn.map { id, members in
            let sorted = members.sorted(by: Self.earlier)
            return Turn(id: id, first: sorted[0], members: sorted, prompt: sorted[0].aiWork!.prompt,
                        reply: sorted.lazy.compactMap { $0.aiWork?.assistantReply }.first)
        }.sorted { Self.earlier($0.first, $1.first) }
        turnIndices = Dictionary(uniqueKeysWithValues: turns.enumerated().map { ($0.element.id, $0.offset) })

        var filesByPath: [String: [Capture]] = [:]
        for item in current {
            if let path = item.aiWork?.path { filesByPath[path, default: []].append(item) }
        }
        var latest: [String: Capture] = [:]
        var numbers: [UUID: Int] = [:]
        var comparable: [String: [Capture]] = [:]
        for (path, files) in filesByPath {
            let sorted = files.sorted(by: Self.earlier)
            comparable[path] = sorted.filter { $0.aiWork?.operation != "deleted" }
            let ordered = sorted.filter { $0.aiWork?.operation != "referenced" }
            for (index, item) in ordered.enumerated() {
                // Two saves can have the same recorded time, particularly in Figma
                // Make. Their archive IDs establish identity, not revision order.
                let time = item.capturedAt
                guard index == 0 || ordered[index - 1].capturedAt < time,
                      index + 1 == ordered.count || time < ordered[index + 1].capturedAt else { continue }
                numbers[item.id] = index + 1
                if index + 1 == ordered.count { latest[path] = item }
            }
        }
        versionByID = numbers
        comparisonRecords = comparable
        latestByPath = latest
        let paths = Set(current.compactMap { $0.aiWork?.path })
        let parents = Set(current.compactMap { $0.aiWork?.parentThreadID })
        related = threads.compactMap { threadID, members in
            guard threadID != anchor.threadID, let latest = members.max(by: Self.earlier) else { return nil }
            if parents.contains(threadID) { return RelatedThread(anchor: latest, reason: "Parent thread") }
            if members.contains(where: { $0.aiWork?.parentThreadID == anchor.threadID }) {
                return RelatedThread(anchor: latest, reason: "Continued from this thread")
            }
            // Exported filenames from separate cloud documents do not share a workspace filesystem.
            if anchor.source == "Codex",
               let match = members.filter({ $0.aiWork?.path.map(paths.contains) == true }).max(by: Self.earlier),
               let path = match.aiWork?.path {
                return RelatedThread(anchor: match, reason: "Also worked on " + path)
            }
            return nil
        }.sorted { Self.earlier($1.anchor, $0.anchor) }
    }

    private static func earlier(_ lhs: Capture, _ rhs: Capture) -> Bool {
        if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
        let lp = lhs.aiWork?.path ?? "", rp = rhs.aiWork?.path ?? ""
        return lp == rp ? lhs.id.uuidString < rhs.id.uuidString : lp < rp
    }
}

@MainActor
struct AIWorkDayCard: View {
    @ObservedObject var state: AppState
    let group: CaptureCardGroup
    @Environment(\.workspaceZoom) private var zoom

    var compact = false
    var narrowColumn = false

    var body: some View {
        let summary = AIWorkDaySummary(group: group)
        let item = summary.lead
        let projects = Set(group.captures.map(\.projectName))
        let project = projects.count == 1 ? projects.first ?? nil : nil
        let selection = CaptionSelectionButton(state: state, captures: group.captures, isGroup: group.captures.count > 1,
                                              groupID: "ai-day-" + group.primary.id.uuidString)
        let content = AIWorkCardButton(action: { state.openAIWorkThread(item.id) }) {
            VStack(alignment: .leading, spacing: 6) {
                AIWorkCardTile(store: state.store, capture: item, compact: compact, narrow: narrowColumn)
                if !narrowColumn {
                    HStack(spacing: 5) {
                        Text(captureClock(item))
                        if group.captures.count > 1 {
                            Text("·").accessibilityHidden(true)
                            Text(summary.countLabel)
                        }
                    }.font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted)
                } else if group.captures.count > 1 {
                    Text(summary.countLabel).font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
        }
        .captureDragSource(state: state, capture: item)
        .contextMenu {
            if let work = item.aiWork {
                AIWorkSourceAction(state: state, work: work)
                CodexCurrentFileAction(state: state, capture: item)
            }
        }
        .accessibilityHint("Open the conversation that produced this item")
        .accessibilityIdentifier("ai-day-open-" + item.id.uuidString)
        let preview = VStack(alignment: .leading, spacing: 4) {
            content
            AIWorkCardActions(state: state, capture: item)
        }
        return VStack(alignment: .leading, spacing: 3) {
            if narrowColumn {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        selection
                        Spacer(minLength: 0)
                        Text(captureClock(item)).font(.system(size: zoom.fontSize(10))).foregroundStyle(Palette.muted)
                    }
                    preview
                }
            } else {
                HStack(alignment: .top, spacing: 5) { selection; preview }
            }
            if let approved = summary.approved {
                AIWorkApprovalBadge(state: state, displayed: item, approved: approved)
            }
        }
        .padding(narrowColumn ? 6 : 10).frame(maxWidth: .infinity, alignment: .leading)
        .projectCardBackground(workspace: state.workspace, projectName: project)
        .accessibilityElement(children: .contain)
    }
}

@MainActor
struct AIWorkThreadLink<Content: View>: View {
    let state: AppState
    let capture: Capture
    @ViewBuilder var label: () -> Content

    var body: some View {
        Button { state.openAIWorkThread(capture.id) } label: { label() }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .contextMenu {
                if let work = capture.aiWork {
                    AIWorkSourceAction(state: state, work: work)
                    CodexCurrentFileAction(state: state, capture: capture)
                }
            }
    }
}

/// The thread button stays inside DaBin. This action opens the original in its owning app.
@MainActor struct AIWorkSourceAction: View {
    let state: AppState
    let work: AIWorkMetadata
    var codexTitle = "Open conversation in Codex"
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = work.sourceConversationURL {
            action(work.source == "Claude" ? "Open conversation in Claude" : codexTitle,
                   url: url, identifier: work.source == "Claude" ? "ai-chat-open-claude" : "ai-chat-open-codex")
        } else if let url = work.sourceDeliverableURL {
            action("Open file in Figma Make", url: url, identifier: "ai-chat-open-figma")
        }
    }

    private func action(_ title: String, url: URL, identifier: String) -> some View {
        DaBinMenuAction(title, systemImage: "arrow.up.forward.square") {
            openURL(url) { accepted in
                if !accepted {
                    state.reportFailure("macOS couldn’t open the source link. Check that its app is available on this Mac.")
                }
            }
        }.accessibilityLabel(title).accessibilityIdentifier(identifier).buddyHelp(title)
    }
}

@MainActor
struct AIWorkVersionAction: View {
    let state: AppState
    @ObservedObject var capture: Capture

    var body: some View {
        if capture.aiWork?.path != nil {
            let retention = AIWorkFileRetention(capture: capture)
            if retention.hasSavedCopy {
                    Button("Open saved copy") { state.openOriginal(capture) }
                        .accessibilityLabel("Open this saved version of \(capture.title)")
                        .buddyHelp("Open a verified copy. Use Save As in the other app to keep edits.")
            } else {
                Text(retention.label).font(.caption).foregroundStyle(Palette.muted).help(retention.detail)
            }
        }
    }
}
