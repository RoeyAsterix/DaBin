import SwiftUI

/// A bounded excerpt keeps large documents out of the card's rendered text.
struct SearchResultExcerpt {
    let text: String
    let label: String?

    @MainActor static func make(entry: SearchEntry, query: String) -> SearchResultExcerpt? {
        let capture = entry.capture
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if let reason = capture.aiApproval?.reason,
           let snippet = excerpt(reason, words: words, requiresMatch: true) {
            return .init(text: snippet, label: "Approval reason")
        }
        if let work = capture.aiWork, !words.isEmpty {
            let fields: [(label: String, text: String?)] = [
                (work.isFigmaLinkOnly ? "Source link" : "Prompt", work.prompt),
                ("Reply", work.assistantReply),
                ("Previous prompt", work.precedingPrompts?.last),
                ("Next prompt", work.followingPrompt),
                ("Chat title", work.path != nil && work.threadTitle != work.cardHeading ? work.threadTitle : nil)
            ]
            for field in fields {
                if let text = field.text, let snippet = excerpt(text, words: words, requiresMatch: true) {
                    return .init(text: snippet, label: field.label)
                }
            }
        }
        if let indexed = entry.indexedTextMatch,
           let snippet = excerpt(indexed, words: words, requiresMatch: false) {
            return .init(text: snippet, label: "Extracted text")
        }
        let candidates: [(String, String?)] = [
            (capture.comment, "Comment"),
            (capture.taskPlanning?.checklist.map(\.text).joined(separator: "\n") ?? "", "Checklist"),
            (capture.originalText ?? "", nil), (capture.previewDescription, nil)
        ]
        if !words.isEmpty {
            for (text, label) in candidates {
                if let snippet = excerpt(text, words: words, requiresMatch: true) {
                    return .init(text: snippet, label: label)
                }
            }
        }
        if capture.aiWork != nil { return nil }
        let fallback = capture.originalText ?? (capture.previewDescription.isEmpty ? capture.comment : capture.previewDescription)
        guard let snippet = excerpt(fallback, words: [], requiresMatch: false), snippet != capture.title else { return nil }
        return .init(text: snippet, label: nil)
    }

    static func excerpt(_ text: String, words: [String], requiresMatch: Bool) -> String? {
        guard !text.isEmpty else { return nil }
        let match = words.compactMap { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive],
                                                 locale: Locale(identifier: "en_US_POSIX")) }.min { $0.lowerBound < $1.lowerBound }
        if requiresMatch && match == nil { return nil }
        let start = match.map { text.index($0.lowerBound, offsetBy: -45, limitedBy: text.startIndex) ?? text.startIndex } ?? text.startIndex
        let budget = 180 - (start > text.startIndex ? 1 : 0) - 1
        let end = text.index(start, offsetBy: budget, limitedBy: text.endIndex) ?? text.endIndex
        let body = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return body.isEmpty ? nil : (start > text.startIndex ? "…" : "") + body + (end < text.endIndex ? "…" : "")
    }
}

@MainActor
struct SearchResultCard: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    let item: SearchDateItem
    let expanded: Bool
    var focus: FocusState<String?>.Binding
    @Environment(\.daBinAccent) private var accent
    @State private var nearbyPresented = false
    @State private var copiedNote = false

    var body: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle.usesRoundedSurfaces && item.captureEntry?.capture.aiWork == nil) { cardContent }
    }

    private var cardContent: some View {
        Group {
            switch item {
            case .capture(let entry): captureCard(entry)
            case .note(let note): noteCard(note)
            }
        }.accessibilityElement(children: .contain)
            .accessibilityIdentifier("search-result-\(item.id)")
    }

    private func captureCard(_ entry: SearchEntry) -> some View {
        let capture = entry.capture
        let project = ExplorerQuery.project(of: capture, in: state.store.captures)
        let excerpt = SearchResultExcerpt.make(entry: entry, query: state.searchHighlightTerms.joined(separator: " "))
        let selected = state.searchSelectedResultID == item.id
        let category = capture.isTask ? (capture.isCompleted ? "Completed task" : "Task") : captureTypeLabel(capture.kind)
        return VStack(alignment: .leading, spacing: 7) {
            if entry.isVisualMatch {
                Label("Visual match", systemImage: "photo.badge.magnifyingglass").daBinFont(10).foregroundStyle(Palette.muted)
            }
            CaptureCardHeader(state: state, capture: capture,
                              open: { openContent(capture) }, select: { selectContent(capture) }) {
                CaptionSelectionButton(state: state, captures: [capture])
            } actions: {
                DaBinMenu(.capture) { captureActions(capture) } label: { moreLabel }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(accent).accessibilityLabel("More actions for \(capture.title.isEmpty ? "Untitled capture" : capture.title)")
                    .accessibilityIdentifier("search-more-\(item.id)")
                    .disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
            }
            Group {
                if capture.aiWork != nil {
                    AIWorkCardButton(action: { openContent(capture) }) {
                        AIWorkCardTile(store: state.store, capture: capture, compact: !expanded || capture.isMinimized,
                                       matchedPrompt: excerpt?.label == "Prompt" ? excerpt?.text : nil,
                                       showsFallbackPrompt: excerpt == nil)
                            .contentShape(Rectangle())
                    }
                        .captureDragSource(state: state, capture: capture)
                        .accessibilityHint(capture.isTask ? "Open this task" : "Open the saved AI work in DaBin")
                        .accessibilityIdentifier("search-select-\(capture.id.uuidString)")
                } else {
                    CaptureCardContent(state: state, capture: capture, compact: capture.isMinimized || !expanded,
                        openIdentifier: "search-select-\(capture.id.uuidString)",
                        open: { openContent(capture) }, select: { selectContent(capture) })
                }
            }.focusable().focused(focus, equals: item.id)
                .accessibilityAddTraits(selected ? .isSelected : [])
            if capture.aiWork != nil {
                AIWorkCardActions(state: state, capture: capture)
            }
            if let excerpt, excerpt.label != "Prompt",
               capture.aiWork != nil || excerpt.text != CaptureCardPreviewPolicy.contentText(capture) {
                VStack(alignment: .leading, spacing: 3) {
                    if let label = excerpt.label {
                        Text(label).font(.system(size: zoom.fontSize(10), weight: .medium)).foregroundStyle(accent)
                    }
                    SearchHighlightText(excerpt.text).font(.system(size: zoom.fontSize(12))).lineSpacing(zoom.lineSpacing(2))
                        .lineLimit(capture.aiWork == nil ? 3 : 2).foregroundStyle(Palette.muted)
                }.allowsHitTesting(false)
            }
            if capture.aiWork != nil && capture.aiApproval != nil {
                AIWorkApprovalBadge(state: state, displayed: capture, approved: capture)
                    .font(.system(size: zoom.fontSize(12))).foregroundStyle(accent)
            }
            BuddyActionFlow(spacing: 6) {
                ProjectReceiptLayout {
                    ProjectChipLabel(name: project, colorHex: project.flatMap { state.workspace.projectColorHex(for: $0) }, inherited: capture.parentTaskID != nil)
                        .accessibilityIdentifier("capture-project-picker-\(capture.id.uuidString)")
                    CaptureReceiptView(capture: capture, category: category, fontSize: 10, showsCategory: false)
                        .allowsHitTesting(false)
                }
                if capture.aiWork == nil || capture.isTask {
                    CaptureReceiptCategory(capture: capture, category: category, fontSize: 10)
                }
                CaptureTaskPriorityTag(capture: capture)
                if capture.isTask { TaskStatusButton(state: state, capture: capture) }
                if state.workspace.isCaptureArchived(capture, in: state.store.captures) {
                    Label("Archived", systemImage: "archivebox").font(.system(size: zoom.fontSize(10))).foregroundStyle(Palette.muted)
                }
            }
        }.captureCardPadding(style: workspaceStyle, role: capture.isTask ? .task : .card, classic: 10)
            .captureCardOpenBackground(state: state, capture: capture,
                                      open: { openContent(capture) }, select: { selectContent(capture) })
            .projectCardBackground(workspace: state.workspace, projectName: project, cornerRadius: 12,
                                   baseColor: selected ? Palette.soft : Palette.surface, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : (selected ? accent.opacity(0.7) : Palette.line), lineWidth: selected ? 1.2 : 0.7))
            .overlay(alignment: .topTrailing) {
                if workspaceStyle.usesRoundedSurfaces, selected {
                    Circle().fill(accent).frame(width: 6, height: 6)
                        .padding(DaBinBubbleShape.contentInsets(for: .card))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .daBinContextMenu(.capture) { captureActions(capture) }
            .taskAttachmentDropTarget(state: state, task: capture)
            .daBinPopover(isPresented: $nearbyPresented, arrowEdge: .trailing) {
                SearchNearbyCaptures(state: state, capture: capture).hoverTooltips()
            }
    }

    private func selectContent(_ capture: Capture) {
        focus.wrappedValue = item.id
        state.searchSelectedResultID = item.id
    }

    private func openContent(_ capture: Capture) {
        selectContent(capture)
        state.openCapture(capture.id)
    }

    @ViewBuilder private func captureActions(_ capture: Capture, includesInspectorButtons: Bool = true) -> some View {
        if capture.aiWork?.snapshotSHA256 != nil {
            AIWorkVersionAction(state: state, capture: capture)
        }
        ExplorerCaptureActions(state: state, workspace: state.workspace, capture: capture,
                               includesInspectorButtons: includesInspectorButtons)

        Divider()
        DaBinMenuAction("Show nearby captures", systemImage: "rectangle.stack") { nearbyPresented = true }
    }

    private func noteCard(_ note: WorkspaceScratchpad) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { CaptureCardInteraction.perform(select: selectNote, open: { openNote(note) }) } label: {
                VStack(alignment: .leading, spacing: 7) {
                    if note.richTextRTFD != nil {
                        RichNotePreview(note: note).frame(height: expanded ? 168 : 104)
                            .clipped().allowsHitTesting(false)
                    } else {
                        SearchHighlightText(SearchResultExcerpt.excerpt(note.text, words: state.searchHighlightTerms, requiresMatch: false) ?? "")
                            .font(.system(size: zoom.fontSize(14))).foregroundStyle(Palette.foreground)
                            .lineSpacing(zoom.lineSpacing(2)).lineLimit(6)
                    }
                    if note.richTextRTFD != nil, !state.searchHighlightTerms.isEmpty,
                       let excerpt = SearchResultExcerpt.excerpt(note.text, words: state.searchHighlightTerms, requiresMatch: true) {
                        SearchHighlightText(excerpt).daBinFont(12).lineLimit(4)
                    }
                    BuddyActionFlow(spacing: 6) {
                        Text("Edited \(note.updatedAt.formatted(date: .omitted, time: .shortened))")
                        Text("Project note")
                        if state.workspace.isNoteArchived(project: note.projectName) { Label("Archived", systemImage: "archivebox") }
                    }.font(.system(size: zoom.fontSize(10))).foregroundStyle(Palette.muted)
                }.frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle()).multilineTextAlignment(.leading)
            }.buttonStyle(.plain).focusable().focused(focus, equals: item.id)
                .accessibilityIdentifier("search-select-\(item.id)")
                .accessibilityLabel("Open \(note.projectName ?? "Unfiled") notes, edited \(note.updatedAt.formatted(date: .complete, time: .shortened))")
                .accessibilityValue(SearchResultExcerpt.excerpt(note.text, words: state.query.split(whereSeparator: \.isWhitespace).map(String.init), requiresMatch: false) ?? "")
                .nativeContentDrag(identity: item.id, label: "Project notes", items: { [note.text as NSString] },
                                   onError: { state.reportFailure($0.localizedDescription) })
            BuddyActionFlow(spacing: 6) {
                ProjectChipLabel(name: note.projectName, colorHex: note.projectName.flatMap { state.workspace.projectColorHex(for: $0) })
                DaBinMenu(.note) { noteRemovalItem(note) } label: { moreLabel }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(accent).accessibilityLabel("More actions for \(note.projectName ?? "Unfiled") notes")
                    .accessibilityIdentifier("search-more-\(item.id)")
            }
        }.captureCardPadding(style: workspaceStyle, role: .card, classic: 10)
            .background {
                Button { CaptureCardInteraction.perform(select: selectNote, open: { openNote(note) }) } label: {
                    Color.clear.contentShape(workspaceStyle.usesRoundedSurfaces ? AnyShape(DaBinBubbleShape()) : AnyShape(Rectangle()))
                }.buttonStyle(.plain).focusable(false).accessibilityHidden(true)
            }
            .projectCardBackground(workspace: state.workspace, projectName: note.projectName, cornerRadius: 12)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line, lineWidth: 0.7))
            .daBinContextMenu(.note) { noteRemovalItem(note) }
            .task(id: copiedNote) {
                guard copiedNote else { return }
                try? await Task.sleep(for: .seconds(1.25))
                guard !Task.isCancelled else { return }
                copiedNote = false
            }
    }

    private func selectNote() {
        focus.wrappedValue = item.id
        state.searchSelectedResultID = item.id
    }

    private func openNote(_ note: WorkspaceScratchpad) {
        selectNote()
        state.openSearchNote(note)
    }

    private var moreLabel: some View {
        Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 6).frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
    }

    @ViewBuilder private func noteRemovalItem(_ note: WorkspaceScratchpad) -> some View {
        DaBinMenuAction("Edit notes", systemImage: "square.and.pencil") { state.openSearchNote(note) }
            .accessibilityIdentifier("search-edit-\(item.id)")
        DaBinMenuAction(copiedNote ? "Copied" : "Copy notes", systemImage: "doc.on.doc") {
            guard state.copySearchNote(note) else { return }
            copiedNote = true
        }.accessibilityIdentifier("search-copy-\(item.id)")
        Divider()
        if state.workspace.isNoteArchived(project: note.projectName) {
            DaBinMenuAction("Restore from archive…", systemImage: "archivebox") { state.presentArchivedCards() }
        } else {
            DaBinMenuAction("Archive note…", systemImage: "archivebox") {
                state.requestCardManagement(captures: [], notes: [note], action: .archive)
            }
        }
        DaBinMenuAction("Delete note…", systemImage: "trash", role: .destructive) {
            state.requestScratchpadRemoval(note)
        }.disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
            .accessibilityIdentifier("search-delete-\(item.id)")
    }
}

@MainActor
private struct SearchNearbyCaptures: View {
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    let capture: Capture

    private var neighbors: [Capture] {
        let items = CaptureSearch.ordered(state.store.captures.filter { item in
            let project = ExplorerQuery.project(of: item, in: state.store.captures)
            return item.deletedAt == nil && item.captureDay == capture.captureDay
                && (state.searchProject == nil || project == state.searchProject)
                && (!state.searchUnfiledOnly || project == nil)
                && (state.searchSource == nil || WorkspaceQuery.sourceName(item) == state.searchSource)
                && state.searchAIWorkFilter.matches(item)
        })
        guard let index = items.firstIndex(where: { $0.id == capture.id }) else { return [] }
        return [index - 1, index + 1].filter { items.indices.contains($0) }.map { items[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nearby captures").font(.system(size: zoom.fontSize(15), weight: .semibold, design: .rounded))
            Text("Context from \(prettyDay(capture.captureDay)). These items are not included in the match count.")
                .font(.system(size: zoom.fontSize(11))).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            CaptionSelectionScope(state: state, captures: neighbors, contextID: "nearby-" + capture.id.uuidString) {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if neighbors.isEmpty { Text("No nearby captures on this saved day.").font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted) }
                        ForEach(neighbors) { neighbor in CaptureRow(state: state, capture: neighbor, featured: false, isMatch: false) }
                    }
                }.frame(maxHeight: 380)
            }
        }.padding(14).frame(width: 312).background(Palette.surface)
            .accessibilityElement(children: .contain).accessibilityLabel("Nearby capture context")
    }
}
