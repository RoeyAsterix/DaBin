import SwiftUI
import AppKit

@MainActor struct AIWorkConversationView: View {
    @ObservedObject private var state: AppState
    @ObservedObject private var store: CaptureStore
    @ObservedObject private var sync: AIWorkSyncController
    let anchor: Capture
    let onClose: () -> Void
    @State private var trail: [UUID] = []
    @State private var previewID: UUID?
    @State private var showsFiles = false
    @State private var showEarlier = false
    @State private var showLater = false
    @State private var showOtherFiles = false
    @State private var compactReader = false
    @State private var fileOptionsExpanded = false
    private enum ChatMode { case read, find }
    @State private var fullChat: ChatMode?
    @State private var savedChatFindRequest: UInt = 0
    @State private var originalChat: AIWorkMetadata?
    @State private var attachingFile = false
    @State private var attachmentFeedback: (turn: String, message: String)?
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: AppState, anchor: Capture, onClose: @escaping () -> Void) {
        self.state = state
        store = state.store
        sync = state.aiWorkSync
        self.anchor = anchor
        self.onClose = onClose
    }

    var body: some View {
        let selected = store.currentCapture(id: trail.last ?? anchor.id)
        VStack(alignment: .leading, spacing: 0) {
            header(selected)
            if let selected, let work = selected.aiWork {
                let history = store.aiWorkThreadHistory(for: work)
                if let index = history.index(ofTurn: work.turnID) {
                    Divider()
                    reader(selected, work: work, history: history, index: index)
                }
            } else {
                Divider()
                Text("This capture is no longer available.").foregroundStyle(Palette.muted).padding()
                Spacer()
            }
        }
        .daBinFont(13)
        .background(Palette.background).foregroundStyle(Palette.foreground)
        .onGeometryChange(for: Bool.self, of: { $0.size.height < 520 && $0.size.width < 500 }) {
            compactReader = $0
        }
        .onChange(of: previewID) { _, _ in fileOptionsExpanded = false }
        .onChange(of: state.aiWorkThreadBackRequest) { _, _ in back() }
        .onChange(of: originalChat.map { sync.canReadOriginalChat($0) }) { _, allowed in
            if allowed == false { originalChat = nil }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("ai-chat-conversation")
    }

    private func codexDeliverable(_ item: Capture, work: AIWorkMetadata, history: AIWorkThreadHistory,
                                  index: Int, connectionGroup: String? = nil) -> some View {
        OrbitConnectedThread(id: connectionGroup ?? "deliverable-" + item.id.uuidString,
                             tint: accent, enabled: connectionGroup != nil) {
        VStack(alignment: .leading, spacing: 12) {
            if work.path != nil {
                AIWorkFilePreview(state: state, item: item, version: history.version(for: item),
                    expanded: false, openPreview: { previewID = item.id }, inCodexConversation: true,
                    showsVisualMetadata: false, maximumMediaHeight: compactReader ? 112 : 250)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Deliverable preview")
                    .accessibilityIdentifier("ai-chat-deliverable-preview")
                    .orbitThreadEndpoint(group: connectionGroup, id: item.id.uuidString, role: .output)
            }
            codexActions(item, work: work, history: history)
            exchangeDisclosures(work, history: history, index: index)
            if let connectionGroup {
                exchangeContent(history.turns[index], work: history.turns[index].first.aiWork ?? work, history: history, selected: item.id,
                                query: nil, showsSelectedFile: false, group: connectionGroup)
            }
        }
        }
    }

    private func codexActions(_ item: Capture, work: AIWorkMetadata, history: AIWorkThreadHistory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AIWorkCodexFileActions(state: state, item: item, history: history,
                openDetails: { openDetails(item) }, visit: visit, openInput: openInput,
                showsOptions: $fileOptionsExpanded)
                .accessibilityElement(children: .contain).accessibilityIdentifier("ai-chat-file-actions")
            Divider().accessibilityHidden(true)
            chatActions(work)
                .accessibilityElement(children: .contain).accessibilityIdentifier("ai-chat-chat-actions")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line).allowsHitTesting(false))
        .controlSize(.small).buttonStyle(DaBinActionButtonStyle(compact: true)).daBinFont(12, weight: .medium)
        .environment(\.unifiedTaskActionControls, true)
        .accessibilityElement(children: .contain).accessibilityIdentifier("ai-chat-toolbar")
    }

    @ViewBuilder private func exchangeDisclosures(_ work: AIWorkMetadata, history: AIWorkThreadHistory,
                                                  index: Int) -> some View {
        let earlierCount = max(index, work.precedingPrompts?.count ?? 0)
        let laterCount = history.turns.count - index - 1
        let hasEarlier = index > 0 || earlierCount > 1 || (compactReader && earlierCount > 0)
        if hasEarlier || laterCount > 0 {
            BuddyActionFlow(spacing: 12) {
                if hasEarlier {
                    disclosure(count: earlierCount, direction: "earlier", open: $showEarlier, compact: true)
                }
                if laterCount > 0 {
                    disclosure(count: laterCount, direction: "later", open: $showLater, compact: true)
                }
            }
        }
    }

    private func chatActions(_ work: AIWorkMetadata) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chat").daBinFont(13, weight: .semibold).accessibilityAddTraits(.isHeader)
            BuddyActionFlow(spacing: 6) {
                if sync.canReadOriginalChat(work) {
                    Button { originalChat = work } label: {
                        Label("Full Codex chat", systemImage: "bubble.left.and.bubble.right")
                    }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        .accessibilityIdentifier("ai-chat-original")
                        .buddyHelp("Read the complete thread here in DaBin")
                }
                Button { showSavedChat(.read) } label: { Label("Saved chat", systemImage: "text.bubble") }
                    .accessibilityIdentifier("ai-chat-full")
                    .buddyHelp("Read the prompts, replies, and files saved in DaBin")
                Button { showSavedChat(.find) } label: { Label("Find in chat", systemImage: "magnifyingglass") }
                    .accessibilityLabel("Find in saved chat").accessibilityIdentifier("ai-chat-find")
                    .buddyHelp("Search the prompts and replies saved in DaBin")
            }
        }
    }

    private func showSavedChat(_ mode: ChatMode) {
        previewID = nil
        if mode == .find { savedChatFindRequest &+= 1 }
        fullChat = mode
    }

    private func reader(_ selected: Capture, work: AIWorkMetadata, history: AIWorkThreadHistory, index: Int) -> some View {
        transcript(selected, history: history, index: index)
        .disabled(fullChat != nil || showsFiles)
        .allowsHitTesting(fullChat == nil && !showsFiles)
        .accessibilityHidden(fullChat != nil || showsFiles)
        .overlay {
            AIWorkReaderLayer(isPresented: fullChat != nil) {
                if let fullChat {
                    VStack(alignment: .leading, spacing: 0) {
                        if work.source == "Codex" {
                            codexActions(selected, work: work, history: history).padding(12)
                            Divider()
                        }
                        CodexSavedChat(history: history, revision: store.captureListRevision, anchorIndex: index,
                            findRequest: fullChat == .find ? savedChatFindRequest : nil,
                            close: { self.fullChat = nil }) { turn, context, query in
                            ForEach(context.preceding.indices, id: \.self) { index in
                                userMessage(context.preceding[index], source: work.source, timestamp: nil, query: query)
                            }
                            exchange(turn, history: history, selected: selected.id, query: query)
                            if let prompt = context.following {
                                userMessage(prompt, source: work.source, timestamp: nil, query: query)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Palette.background)
                }
            }
        }
        .disabled(showsFiles)
        .allowsHitTesting(!showsFiles)
        .accessibilityHidden(showsFiles)
        .overlay {
            AIWorkReaderLayer(isPresented: showsFiles) {
                if showsFiles {
                    AIWorkChatFiles(state: state, history: history) { previewID = $0 }
                }
            }
        }
        .disabled(previewID != nil)
        .allowsHitTesting(previewID == nil)
        .accessibilityHidden(previewID != nil)
        .overlay {
            AIWorkReaderLayer(isPresented: previewID != nil) {
                if let previewID {
                    filePreview(previewID, history: history)
                }
            }
        }
        .disabled(originalChat != nil)
        .allowsHitTesting(originalChat == nil)
        .accessibilityHidden(originalChat != nil)
        .overlay {
            AIWorkReaderLayer(isPresented: originalChat != nil) {
                if let originalChat {
                    CodexVisibleChatView(load: { try await sync.readOriginalChat(originalChat) },
                                         close: { self.originalChat = nil })
                        .id(originalChat.threadID)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Palette.background)
                }
            }
        }
    }

    private func filePreview(_ id: UUID, history: AIWorkThreadHistory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { previewID = nil } label: {
                Label(showsFiles ? "Back to files" : "Back to conversation", systemImage: "chevron.backward")
            }
                .buttonStyle(.link).accessibilityIdentifier("ai-chat-preview-back")
            if let item = store.currentCapture(id: id) {
                if item.aiWork?.source != "Codex" {
                    Text(item.originalFilename ?? item.title).daBinFont(15, weight: .semibold).lineLimit(2)
                        .frame(minHeight: 28, alignment: .leading)
                        .captureDragSource(state: state, capture: item)
                        .buddyHelp("Drag the file or its original link to another app")
                    // Keep file actions above the reader so they remain reachable
                    // while scrolling a Claude or Figma deliverable.
                    AIWorkCardDownload(state: state, capture: item)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        AIWorkFilePreview(state: state, item: item, version: history.version(for: item),
                            expanded: true, openPreview: {}, inCodexConversation: item.aiWork?.source == "Codex")
                            .id(item.id)
                        if let work = item.aiWork, work.source == "Codex" {
                            codexActions(item, work: work, history: history)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Text("This capture is no longer available.") }
        }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.background)
    }

    private func header(_ selected: Capture?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                if let item = selected, let work = item.aiWork {
                    Text(verbatim: work.threadTitle)
                        .daBinFont(20, weight: .semibold, design: .rounded)
                        .lineLimit(2).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if !trail.isEmpty && previewID == nil && !showsFiles {
                    Button { back() } label: { Label("Back", systemImage: "chevron.backward") }.buttonStyle(.link)
                }
                if selected?.aiWork != nil && previewID == nil && originalChat == nil {
                    Button {
                        showsFiles.toggle()
                    } label: {
                        Label(showsFiles ? "Chat" : "Files",
                              systemImage: showsFiles ? "bubble.left" : "doc.on.doc")
                    }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("ai-chat-files-toggle")
                    .buddyHelp(showsFiles ? "Return to the conversation" : "Browse files from all saved exchanges in this chat")
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28).background(Palette.soft, in: Circle()).contentShape(Circle())
                }
                    .buttonStyle(.plain).accessibilityLabel("Close conversation").accessibilityIdentifier("ai-chat-close")
            }
            if let item = selected, let work = item.aiWork {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        context(item, work)
                        Spacer(minLength: 6)
                        Text(prettyDay(item.captureDay)).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) { context(item, work); Text(prettyDay(item.captureDay)) }
                }.daBinFont(12).foregroundStyle(Palette.muted)
                // Keep the source conversation accessible while reading the thread.
                if (work.source != "Codex" || work.sourceConversationURL != nil) && previewID == nil && !showsFiles {
                    AIWorkSourceAction(state: state, work: work, codexTitle: "Open conversation in Codex")
                        .buttonStyle(.link).daBinFont(12, weight: .medium)
                }
            }
        }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
    }

    private func context(_ item: Capture, _ work: AIWorkMetadata) -> some View {
        HStack(spacing: 5) {
            Label(item.projectName ?? (work.source == "Codex" ? (work.workspace as NSString).lastPathComponent : "Unfiled"),
                  systemImage: "folder")
                .lineLimit(1).truncationMode(.middle)
            Text("·")
            AIWorkSourceIcon(source: work.source, size: 15).accessibilityHidden(true)
            Text(work.source + " thread").fixedSize()
        }
    }

    private func transcript(_ current: Capture, history: AIWorkThreadHistory, index: Int) -> some View {
        let work = current.aiWork
        let isDelivery = work?.isCodexDeliverable == true
        let retainedBefore = isDelivery ? work?.precedingPrompts : nil
        let previous = isDelivery && index > 0 && history.nextPrompt(after: index - 1)?.id == history.turns[index].id
            ? history.turns[index - 1].prompt : nil
        let preceding = retainedBefore ?? previous.map { [$0] } ?? []
        let earlier = history.turns[..<index]
        let later = history.turns.dropFirst(index + 1)
        let following = work?.followingPrompt ?? (isDelivery && retainedBefore == nil ? history.nextPrompt(after: index)?.prompt : nil)
        let group = "conversation-selected-" + current.id.uuidString
        let connectsSelected = workspaceStyle.usesRoundedSurfaces && work?.source == "Codex" && work?.path != nil
        return ScrollView {
            // The selected turn measures its file and producing prompt together;
            // surrounding saved history remains lazy and independently scoped.
            LazyVStack(alignment: .leading, spacing: 12) {
                if let work, work.source == "Codex" {
                    codexDeliverable(current, work: work, history: history, index: index, connectionGroup: connectsSelected ? group : nil)
                }
                if work?.source != "Codex", !earlier.isEmpty || preceding.count > 1 {
                    disclosure(count: max(earlier.count, preceding.count), direction: "earlier", open: $showEarlier)
                }
                if showEarlier {
                    ForEach(earlier) { turn in exchange(turn, history: history) }
                    // Stored prompt context can include turns which never generated a card.
                    let tail = preceding.count == 0 ? [] : Array(earlier.suffix(preceding.count).map(\.prompt))
                    let overlap = (0...min(tail.count, preceding.count)).last {
                        tail.suffix($0).elementsEqual(preceding.prefix($0))
                    } ?? 0
                    ForEach(Array(preceding.indices.dropFirst(overlap)), id: \.self) { position in
                        userMessage(preceding[position], source: work?.source ?? "Codex", timestamp: nil,
                                    contextLabel: "Earlier prompt")
                    }
                } else if !compactReader || work?.source != "Codex", let prompt = preceding.last {
                    userMessage(prompt, source: work?.source ?? "Codex", timestamp: nil, contextLabel: "Previous prompt")
                        .accessibilityIdentifier("ai-chat-previous-prompt")
                }
                if !connectsSelected {
                    exchange(history.turns[index], history: history, selected: current.id,
                             showsSelectedFile: work?.source != "Codex")
                }
                if let following, !showLater || later.first?.prompt != following {
                    userMessage(following, source: work?.source ?? "Codex", timestamp: nil, contextLabel: "Next prompt")
                        .accessibilityIdentifier("ai-chat-next-prompt")
                }
                if !later.isEmpty {
                    if work?.source != "Codex" {
                        disclosure(count: later.count, direction: "later", open: $showLater)
                    }
                    if showLater {
                        ForEach(later) { turn in exchange(turn, history: history) }
                    }
                }
                if !history.related.isEmpty {
                    Divider()
                    Text("Related threads").daBinFont(15, weight: .semibold)
                    ForEach(history.related) { relation in
                        Button { visit(relation.anchor.id) } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(relation.anchor.aiWork?.threadTitle ?? relation.anchor.title)
                                    Text(relation.reason).foregroundStyle(Palette.muted).daBinFont(12)
                                }
                            } icon: { Image(systemName: "arrow.triangle.branch") }
                        }.buttonStyle(.link)
                    }
                }
            }.padding(14)
        }.accessibilityIdentifier("ai-chat-exchange-scroll").id(current.id)
    }

    private func disclosure(count: Int, direction: String, open: Binding<Bool>, compact: Bool = false) -> some View {
        let action = open.wrappedValue ? "Hide" : "Show"
        let description = "\(action) \(count) \(direction) \(count == 1 ? "exchange" : "exchanges")"
        let shortTitle = open.wrappedValue ? "Hide \(direction)" : "\(direction.capitalized) (\(count))"
        return HStack(spacing: 8) {
            if !compact { Rectangle().fill(Palette.line).frame(height: 1) }
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { open.wrappedValue.toggle() }
            } label: {
                Label(compact ? shortTitle : description, systemImage: open.wrappedValue ? "chevron.up" : "chevron.down")
                    .daBinFont(12, weight: .medium)
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityLabel(description)
                .accessibilityValue(open.wrappedValue ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("ai-chat-" + direction)
            if !compact { Rectangle().fill(Palette.line).frame(height: 1) }
        }
    }

    @ViewBuilder private func userMessage(_ prompt: String, source: String, timestamp: String?, query: String? = nil,
                                          isFilePrompt: Bool = false, contextLabel: String? = nil,
                                          connectionGroup: String? = nil) -> some View {
        if workspaceStyle.usesRoundedSurfaces {
            VStack(alignment: .leading, spacing: 6) {
                AIWorkSpeaker(user: true, source: source, timestamp: timestamp, isFilePrompt: isFilePrompt,
                              contextLabel: contextLabel)
                AIWorkMessageText(text: prompt, query: query,
                    style: contextLabel != nil ? .context : isFilePrompt ? .producingPrompt : .transcript)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(contextLabel == nil ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(accent.opacity(0.25)).allowsHitTesting(false))
            .orbitThreadEndpoint(group: prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : connectionGroup,
                                 id: "prompt", role: .prompt)
        } else {
            VStack(alignment: .trailing, spacing: 4) {
                AIWorkSpeaker(user: true, source: source, timestamp: timestamp, isFilePrompt: isFilePrompt,
                              contextLabel: contextLabel)
                AIWorkMessageText(text: prompt, query: query,
                    style: contextLabel != nil ? .context : isFilePrompt ? .producingPrompt : .transcript)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(accent.opacity(contextLabel == nil ? 0.13 : 0.07), in: UnevenRoundedRectangle(topLeadingRadius: 13,
                        bottomLeadingRadius: 13, bottomTrailingRadius: 4, topTrailingRadius: 13))
            }.frame(maxWidth: 640, alignment: .trailing)
                .padding(.leading, 20).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private func exchange(_ turn: AIWorkThreadHistory.Turn, history: AIWorkThreadHistory,
                                       selected: UUID? = nil, query: String? = nil, showsSelectedFile: Bool = true) -> some View {
        if let work = turn.first.aiWork {
            let group = "conversation-turn-" + turn.first.id.uuidString
            OrbitConnectedThread(id: group, tint: accent, enabled: workspaceStyle.usesRoundedSurfaces) {
                VStack(alignment: .leading, spacing: 12) {
                    exchangeContent(turn, work: work, history: history, selected: selected, query: query,
                                    showsSelectedFile: showsSelectedFile, group: group)
                }
            }
        }
    }

    @ViewBuilder private func exchangeContent(_ turn: AIWorkThreadHistory.Turn, work: AIWorkMetadata,
                                              history: AIWorkThreadHistory, selected: UUID?, query: String?,
                                              showsSelectedFile: Bool, group: String) -> some View {
            let reply = turn.reply
            let selectedFile = turn.members.first { $0.id == selected && $0.aiWork?.path != nil }
            let members = selectedFile.map { [$0] } ?? turn.members
            let otherFiles = selectedFile.map { file in
                turn.members.filter { $0.id != file.id && $0.aiWork?.path != nil }
            } ?? []
            if work.isFigmaLinkOnly {
                Label("Saved editor link · " + captureReceiptText(turn.first), systemImage: "link")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            } else {
                userMessage(work.prompt, source: work.source, timestamp: captureReceiptText(turn.first), query: query,
                            isFilePrompt: selectedFile != nil, connectionGroup: group)
            }
            let hasInlineFile = selectedFile == nil ? turn.members.contains { $0.aiWork?.path != nil }
                : showsSelectedFile || !otherFiles.isEmpty
            if reply != nil || hasInlineFile {
                VStack(alignment: .leading, spacing: 7) {
                    AIWorkSpeaker(user: false, source: work.source, timestamp: nil)
                    if let selectedFile, showsSelectedFile { member(selectedFile, history: history, isSelected: true, connectionGroup: group) }
                    if let reply {
                        AIWorkMessageText(text: reply, query: query, style: .reply,
                                          hidesFileCitations: work.source == "Codex" && turn.members.contains { $0.aiWork?.path != nil })
                            .frame(maxWidth: 660, alignment: .leading)
                            .padding(.leading, 24)
                    }
                    if selectedFile == nil {
                        ForEach(members) { item in member(item, history: history, isSelected: item.id == selected, connectionGroup: group) }
                    }
                    if !otherFiles.isEmpty {
                        DisclosureGroup("Other files in this exchange (\(otherFiles.count))", isExpanded: $showOtherFiles) {
                            ForEach(otherFiles) { item in member(item, history: history, connectionGroup: group) }
                        }.daBinFont(12).padding(.leading, 24)
                    }
                }
            } else if selectedFile == nil {
                member(turn.first, history: history, isSelected: turn.first.id == selected)
            }
            let servers = AIWorkMetadata.normalizedMCPServers(turn.members.flatMap { $0.aiWork?.mcpServers ?? [] })
            if !servers.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(work.source == "Figma Make" ? "MCP servers you added" : "Recorded MCP servers")
                        .fontWeight(.medium)
                    Text(verbatim: servers.joined(separator: ", ")).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }.daBinFont(12).foregroundStyle(Palette.muted)
                    .padding(.leading, 24).accessibilityElement(children: .combine)
            }
            if work.source == "Claude" {
                let target = members.first ?? turn.first
                VStack(alignment: .leading, spacing: 4) {
                    Button("Attach downloaded file…") { attachFile(to: target, work: work) }
                        .disabled(attachingFile)
                        .accessibilityIdentifier("ai-chat-attach-" + work.turnID)
                    if let feedback = attachmentFeedback, feedback.turn == work.turnID {
                        Text(feedback.message).foregroundStyle(Palette.muted).textSelection(.enabled)
                    }
                }.daBinFont(12).buttonStyle(.link).padding(.leading, 24)
            }
    }

    private func attachFile(to target: Capture, work: AIWorkMetadata) {
        guard !attachingFile else { return }
        attachingFile = true
        attachmentFeedback = nil
        Task { @MainActor in
            defer { attachingFile = false }
            guard let file = await ClaudeChatImportView.chooseAttachment() else { return }
            do {
                let receipt = try await ClaudeChatImport.attachmentReceipt(for: work, file: file)
                let project = target.projectName
                try await state.aiWorkSync.saveSelectedWork(receipt, project: project, commitGuard: {
                    store.currentCapture(id: target.id)?.aiWork != nil && target.projectName == project
                })
                attachmentFeedback = (work.turnID, "Saved " + file.lastPathComponent)
            } catch { attachmentFeedback = (work.turnID, error.localizedDescription) }
        }
    }

    private func member(_ item: Capture, history: AIWorkThreadHistory, isSelected: Bool = false,
                        connectionGroup: String? = nil) -> some View {
        AIWorkConversationItem(state: state, item: item, history: history,
            isSelected: isSelected, openPreview: { previewID = item.id }, openDetails: { openDetails(item) },
            latest: history.laterUpdate(for: item), visit: visit, openInput: openInput)
            .orbitThreadEndpoint(group: item.aiWork?.path == nil ? nil : connectionGroup,
                                 id: item.id.uuidString, role: .output)
    }

    private func openDetails(_ item: Capture) {
        onClose()
        state.openCaptureDetails(item.id)
    }

    private func openInput(_ input: Capture) {
        if input.aiWork != nil { visit(input.id) }
        else { openDetails(input) }
    }

    private func visit(_ id: UUID) {
        if id == (trail.last ?? anchor.id) { return }
        if let previous = trail.firstIndex(of: id) { trail = Array(trail.prefix(through: previous)) }
        else if anchor.id == id { trail.removeAll() }
        else { trail.append(id) }
        if let item = store.currentCapture(id: id) { state.recordAgentAction(item, kind: .reviewed) }
        showEarlier = false; showLater = false; showOtherFiles = false; previewID = nil; fullChat = nil
        fileOptionsExpanded = false
        showsFiles = false
    }

    private func back() {
        if originalChat != nil { originalChat = nil }
        else if previewID != nil { previewID = nil }
        else if showsFiles { showsFiles = false }
        else if fullChat != nil { fullChat = nil }
        else if !trail.isEmpty {
            trail.removeLast()
            showEarlier = false; showLater = false; showOtherFiles = false
            fileOptionsExpanded = false
        } else { onClose() }
    }
}

/// Animate the incoming surface only. The calendar, transcript and window geometry
/// retain their own layout transactions when navigating or resizing.
struct AIWorkReaderLayer<Content: View>: View {
    let isPresented: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isPresented { content().transition(.opacity) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isPresented)
        .allowsHitTesting(isPresented)
        .accessibilityHidden(!isPresented)
    }
}

/// Search within the selected chat, including its saved text-only exchanges.
@MainActor private struct CodexSavedChat<Exchange: View>: View {
    let history: AIWorkThreadHistory
    let revision: UInt
    let anchorIndex: Int
    let findRequest: UInt?
    let close: () -> Void
    @ViewBuilder let exchange: (AIWorkThreadHistory.Turn, AIWorkThreadHistory.SavedChatContext, String?) -> Exchange

    @State private var query = ""
    @State private var matches: [Int] = []
    @State private var cursor = 0
    @State private var selectedContext: String?
    @State private var completed: SearchKey?
    @FocusState private var searchFocused: Bool

    private struct SearchKey: Equatable {
        let phrase: String
        let revision: UInt
    }

    var body: some View {
        let key = SearchKey(phrase: query.trimmingCharacters(in: .whitespacesAndNewlines), revision: revision)
        let context = history.savedChatContext
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(action: close) { Label("Back to exchange", systemImage: "chevron.backward") }
                        .buttonStyle(.link).accessibilityIdentifier("ai-chat-full-back")
                    Spacer()
                    Text("\(history.turns.count) saved " + (history.turns.count == 1 ? "exchange" : "exchanges"))
                        .foregroundStyle(Palette.muted)
                }.daBinFont(12)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
                    TextField("Find in this chat", text: $query)
                        .focused($searchFocused).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("ai-chat-search-field")
                        .onSubmit {
                            if completed == key, !matches.isEmpty { cursor = (cursor + 1) % matches.count }
                        }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear chat search")
                    }
                }
            }.padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            if key.phrase.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 17) {
                            ForEach(history.turns.indices, id: \.self) { index in
                                let turn = history.turns[index]
                                VStack(alignment: .leading, spacing: 8) { exchange(turn, context[index], nil) }
                                    .id(turn.id)
                            }
                        }.padding(14)
                    }
                    .onAppear { proxy.scrollTo(selectedContext ?? history.turns[anchorIndex].id, anchor: .top) }
                }
            } else if completed != key {
                ProgressView().controlSize(.small).padding(14)
                Spacer()
            } else if matches.indices.contains(cursor), history.turns.indices.contains(matches[cursor]) {
                let turn = history.turns[matches[cursor]]
                HStack(spacing: 8) {
                    Text("Exchange \(cursor + 1) of \(matches.count)").daBinFont(12).foregroundStyle(Palette.muted)
                    Button { cursor = (cursor + matches.count - 1) % matches.count } label: { Image(systemName: "chevron.up") }
                        .accessibilityLabel("Previous matching exchange").accessibilityIdentifier("ai-chat-search-previous")
                        .disabled(matches.count == 1)
                    Button { cursor = (cursor + 1) % matches.count } label: { Image(systemName: "chevron.down") }
                        .accessibilityLabel("Next matching exchange").accessibilityIdentifier("ai-chat-search-next")
                        .disabled(matches.count == 1)
                    Spacer()
                    Button("Show in chat") {
                        selectedContext = turn.id
                        query = ""
                    }.buttonStyle(.link).accessibilityIdentifier("ai-chat-search-context")
                }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 6)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) { exchange(turn, context[matches[cursor]], key.phrase) }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }.id(turn.id)
            } else {
                Text("No matching prompts or replies").foregroundStyle(Palette.muted).padding(14)
                Spacer()
            }
        }
        .task(id: findRequest) {
            guard findRequest != nil else { return }
            searchFocused = false
            await Task.yield()
            if !Task.isCancelled { searchFocused = true }
        }
        .task(id: key) {
            guard !key.phrase.isEmpty else { completed = nil; return }
            // The archive can contain long messages. Copy value references on the
            // main actor and match only these strings off the interaction path.
            do {
                try await Task.sleep(for: .milliseconds(100))
                let documents = zip(history.turns, context).map { turn, context in
                    context.searchDocument(for: turn)
                }
                let phrase = key.phrase
                let scan = Task.detached(priority: .userInitiated) {
                    try AIWorkThreadHistory.MessagePair.matches(in: documents, query: phrase)
                }
                let result = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                try Task.checkCancellation()
                matches = result
                cursor = 0
                completed = key
            } catch is CancellationError {
                // A newer query or archive revision owns the result.
            } catch {
                matches = []; cursor = 0; completed = key
            }
        }
    }
}

struct AIWorkMessageText: View {
    enum Style {
        case transcript, context, producingPrompt, reply

        var characterLimit: Int {
            switch self {
            case .transcript: 700
            case .context: 240
            case .producingPrompt: 460
            case .reply: 380
            }
        }

        var lineLimit: Int? {
            switch self {
            case .transcript: nil
            case .context: 3
            case .producingPrompt: 6
            case .reply: 5
            }
        }
    }

    let text: String
    var query: String? = nil
    var style: Style = .transcript
    var hidesFileCitations = false
    @State private var expanded = false
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        let source = hidesFileCitations && query == nil ? Self.withoutOutputCitations(text) : text
        if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let prefix = source.prefix(style.characterLimit)
            let hasMore = prefix.endIndex != source.endIndex
            let range = query.flatMap { AIWorkThreadHistory.MessagePair.range(of: $0, in: source) }
            let display = expanded || !hasMore ? source : excerpt(in: source, prefix: prefix, match: range)
            let visibleLines = expanded || query != nil ? nil : style.lineLimit
            let measure = visibleLines != nil && !hasMore
            let clipsLines = measure && visibleHeight > 0 && fullHeight > visibleHeight + 0.5
            let message = highlighted(display).daBinFont(style == .context ? 13 : 15).lineSpacing(3)
                .multilineTextAlignment(.leading)
            VStack(alignment: .leading, spacing: 4) {
                message.lineLimit(visibleLines).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { visibleHeight = $0 }
                    .background(alignment: .topLeading) {
                        if measure {
                            message.fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullHeight = $0 }
                                .hidden().accessibilityHidden(true)
                        }
                    }
                if source.localizedCaseInsensitiveContains("google.com") {
                    GoogleWorkspaceChatLinks(text: source)
                }
                if hasMore || clipsLines || expanded {
                    Button(expanded ? "Show less" : "Read more") { expanded.toggle() }
                        .buttonStyle(.link).daBinFont(12)
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        .accessibilityIdentifier("ai-chat-message-expand")
                }
            }
            .contextMenu {
                if style == .reply {
                    Button("Copy original reply") { AppClipboard.writeString(text) }
                }
            }
        }
    }

    private func excerpt(in source: String, prefix: Substring, match: Range<String.Index>?) -> String {
        guard let match, match.upperBound > prefix.endIndex else { return String(prefix) + "…" }
        let start = source.index(match.lowerBound, offsetBy: -80, limitedBy: source.startIndex) ?? source.startIndex
        let limit = max(style.characterLimit, source.distance(from: start, to: match.upperBound))
        let end = source.index(start, offsetBy: limit, limitedBy: source.endIndex) ?? source.endIndex
        return (start > source.startIndex ? "…" : "") + String(source[start..<end]) + (end < source.endIndex ? "…" : "")
    }

    private func highlighted(_ display: String) -> Text {
        var value = style == .reply ? Self.inertReply(display) : AttributedString(display)
        guard let query else { return Text(value) }
        // A result may match markup or a URL hidden by the reading view. Show the
        // recorded text for that result so its match is still visible.
        var shown = String(value.characters)
        if AIWorkThreadHistory.MessagePair.range(of: query, in: shown) == nil {
            value = AttributedString(display)
            shown = display
        }
        if let range = AIWorkThreadHistory.MessagePair.range(of: query, in: shown),
           let attributed = Range(range, in: value) {
            var emphasis = AttributeContainer()
            emphasis[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Color.yellow.opacity(0.35)
            emphasis[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] = .stronglyEmphasized
            value[attributed].mergeAttributes(emphasis)
        }
        return Text(value)
    }

    static func inertReply(_ text: String) -> AttributedString {
        guard var formatted = try? AttributedString(markdown: text, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(text)
        }
        // Typed keys avoid Foundation's dynamic-member key-path capture while
        // preserving every other Markdown attribute in the affected runs.
        let links = formatted.runs.filter { $0[AttributeScopes.FoundationAttributes.LinkAttribute.self] != nil }.map(\.range)
        for range in links { formatted[range][AttributeScopes.FoundationAttributes.LinkAttribute.self] = nil }
        return formatted
    }

    static func withoutOutputCitations(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            return !(value.hasPrefix(":codex-file-citation{") && value.hasSuffix("}")
                && value.range(of: #"purpose\s*=\s*"output""#, options: .regularExpression) != nil)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor private struct AIWorkCodexFileActions: View {
    let state: AppState
    @ObservedObject var item: Capture
    let history: AIWorkThreadHistory
    let openDetails: () -> Void
    let visit: (UUID) -> Void
    let openInput: (Capture) -> Void
    @Binding var showsOptions: Bool

    private var version: Int? { history.version(for: item) }
    private var hasFile: Bool { item.aiWork?.path != nil }

    var body: some View {
        let retention = AIWorkFileRetention(capture: item)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(hasFile ? (item.aiWork?.cardHeading ?? "File") : "Prompt")
                    .daBinFont(14, weight: .semibold).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .frame(minHeight: 28, alignment: .leading)
                    .captureDragSource(state: state, capture: item)
                    .accessibilityIdentifier("ai-chat-file-title-" + item.id.uuidString)
                    .buddyHelp(hasFile ? "Drag the file or its original link to another app" : "Drag the complete prompt to another app")
                Spacer(minLength: 4)
                if let version {
                    Text("Version \(version)").foregroundStyle(Palette.muted).fixedSize()
                }
            }
            if hasFile && !retention.hasSavedCopy {
                Text("No saved copy in DaBin")
                    .daBinFont(12).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("ai-chat-file-availability")
            }
            BuddyActionFlow(spacing: 6) {
                if hasFile {
                    if retention.hasSavedCopy {
                        AIWorkDownloadButton(state: state, capture: item, showsShortTitle: true)
                            .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        AIWorkFileDragHandle(state: state, capture: item)
                        AIWorkOriginalAction(state: state, capture: item)
                    } else {
                        if AIWorkDownloadAvailability(capture: item).currentFile != nil {
                            AIWorkDownloadButton(state: state, capture: item, showsShortTitle: true)
                        }
                        AIWorkOriginalAction(state: state, capture: item)
                            .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    }
                    AIWorkApprovalControl(state: state, capture: item, showsButtonBorder: true)
                }
                AIWorkHandoffButton(state: state, item: item, version: version, showsShortTitle: true)
                AIWorkConversationTaskAction(state: state, item: item, openDetails: openDetails)
                optionsButton
            }
            if showsOptions {
                AIWorkRetentionLabel(capture: item, showsExplanation: true)
                BuddyActionFlow(spacing: 6) {
                    CaptureProjectPickerButton(state: state, capture: item, inlineReceipt: true)
                    AIWorkCompareButton(state: state, capture: item, history: history)
                    CodexCurrentFileAction(state: state, capture: item)
                    if !item.isTask {
                        Button(hasFile ? "Details" : "Open prompt", action: openDetails)
                    }
                    if let latest = history.laterUpdate(for: item) {
                        Button("View later update") { visit(latest.id) }
                    }
                }
            }
        }
    }

    private var optionsButton: some View {
        Button {
            showsOptions.toggle()
        } label: {
            Label(hasFile ? "File options" : "Options", systemImage: showsOptions ? "chevron.up" : "chevron.down")
        }
        .accessibilityLabel(hasFile ? "File options" : "Options")
        .accessibilityValue(showsOptions ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("ai-chat-file-options")
        .buddyHelp(showsOptions ? "Close options" : hasFile ? "File options" : "Options")
    }
}

@MainActor private struct AIWorkConversationTaskAction: View {
    let state: AppState
    @ObservedObject var item: Capture
    let openDetails: () -> Void

    var body: some View {
        if item.isTask {
            Button(action: openDetails) { Label("Open task", systemImage: "checklist") }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
        } else {
            Button { state.convertToTask(item) } label: { Label("Turn into task", systemImage: "checklist") }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("ai-chat-task-" + item.id.uuidString)
        }
    }
}

@MainActor private struct AIWorkConversationItem: View {
    let state: AppState
    @ObservedObject var item: Capture
    let history: AIWorkThreadHistory
    private var version: Int? { history.version(for: item) }
    let isSelected: Bool
    let openPreview: () -> Void
    let openDetails: () -> Void
    let latest: Capture?
    let visit: (UUID) -> Void
    let openInput: (Capture) -> Void
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // A provider link can coexist with a retained attachment. Its file
            // preview owns verification; the link must not mark that copy missing.
            if item.aiWork?.path == nil && item.aiWork?.sourceDeliverableURL != nil {
                AIWorkRetentionLabel(capture: item, verified: false, showsExplanation: true)
            }
            if let path = item.aiWork?.path {
                AIWorkFilePreview(state: state, item: item, version: version, expanded: false,
                                  openPreview: openPreview, inCodexConversation: item.aiWork?.source == "Codex")
                if path.contains("/") { Text(path).daBinFont(12).foregroundStyle(Palette.muted).lineLimit(2).truncationMode(.middle) }
            }
            if item.aiWork?.source == "Codex" {
                if item.aiWork?.path != nil && !isSelected {
                    AIWorkCardDownload(state: state, capture: item)
                        .daBinFont(12)
                }
            } else {
                otherProviderActions
            }
        }.padding(.leading, workspaceStyle.usesRoundedSurfaces ? 0 : 24)
    }

    private var otherProviderActions: some View {
        VStack(alignment: .leading, spacing: 7) {
            AIWorkCardDownload(state: state, capture: item)
            BuddyActionFlow(spacing: 6) {
                AIWorkConversationTaskAction(state: state, item: item, openDetails: openDetails)
                CaptureProjectPickerButton(state: state, capture: item, inlineReceipt: true)
                if !item.isTask {
                    Button(item.aiWork?.path == nil && item.aiWork?.isFigmaLinkOnly != true ? "Open prompt" : "Details",
                           action: openDetails)
                }
                if let latest { Button("View later update") { visit(latest.id) } }
            }.daBinFont(13, weight: .medium)
            Divider().accessibilityHidden(true)
            BuddyActionFlow(spacing: 12) {
                AIWorkApprovalControl(state: state, capture: item)
                AIWorkCompareButton(state: state, capture: item, history: history)
                AIWorkHandoffButton(state: state, item: item, version: version)
            }.daBinFont(12)
        }.buttonStyle(.link)
    }
}

@MainActor struct AIWorkSpeaker: View {
    let user: Bool
    let source: String
    let timestamp: String?
    var isFilePrompt = false
    var contextLabel: String? = nil
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 5) {
            if !user {
                AIWorkSourceIcon(source: source, size: 20).accessibilityHidden(true)
            } else if let image = AIWorkSpeakerIcons.image(user: true, source: source, scheme: scheme) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "person.crop.circle")
                    .foregroundStyle(Palette.muted)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            Text(contextLabel ?? (user ? (isFilePrompt ? "Your prompt for this file" : "You") : source))
                .daBinFont(12, weight: .semibold)
                .accessibilityIdentifier(isFilePrompt ? "ai-chat-file-prompt-speaker" : "ai-chat-speaker")
            if let timestamp { Text(timestamp).daBinFont(12).foregroundStyle(Palette.muted).lineLimit(2) }
        }
    }
}

/// The same mark identifies an imported tool in the calendar, filters, results and transcript.
@MainActor struct AIWorkSourceIcon: View {
    let source: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let image = AIWorkSpeakerIcons.image(user: false, source: source, scheme: scheme) {
                Image(nsImage: image).renderingMode(.original).resizable().interpolation(.high).scaledToFit()
                    .padding(source == "Figma Make" ? size * 0.08 : 0)
            } else {
                Image(systemName: AIWorkSpeakerIcons.symbol(for: source))
                    .resizable().scaledToFit().foregroundStyle(Palette.muted)
            }
        }
        .frame(width: size, height: size)
        .background {
            if source == "Figma Make" {
                RoundedRectangle(cornerRadius: size * 0.19).fill(scheme == .dark ? Color.black : .white)
            }
        }
        .accessibilityLabel(source)
    }
}

@MainActor enum AIWorkSpeakerIcons {
    private static let dabin: NSImage? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) } ?? CaptureApplicationIconCache.shared.icon(bundleIdentifier: "com.dabin.mac")
    private static let codexBundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex").flatMap(Bundle.init(url:))
    private static let codexLight = codexIcon("icon-codex-light")
    private static let codexDark = codexIcon("icon-codex-dark-color")
    private static let claude = sourceMark("AIWorkClaude")
    private static let figma = sourceMark("AIWorkFigma")
    private static func sourceMark(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "svg").flatMap { NSImage(contentsOf: $0) }
    }
    private static func codexIcon(_ name: String) -> NSImage? {
        codexBundle?.url(forResource: name, withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    }
    static func image(user: Bool, source: String, scheme: ColorScheme) -> NSImage? {
        if user { return dabin }
        switch source {
        case "Codex":
            return (scheme == .dark ? codexDark ?? codexLight : codexLight)
                ?? CaptureApplicationIconCache.shared.icon(bundleIdentifier: "com.openai.codex")
        case "Claude": return claude
        case "Figma Make": return figma
        default: return nil
        }
    }

    static func symbol(for source: String) -> String {
        switch source {
        case "Claude": return "asterisk"
        case "Figma Make": return "paintpalette.fill"
        default: return "terminal.fill"
        }
    }
}
