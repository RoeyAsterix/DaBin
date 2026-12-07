import SwiftUI

@MainActor struct ProjectResumeStrip: View {
    @ObservedObject var state: AppState
    @ObservedObject private var workspace: WorkspaceStore
    let project: String
    @Environment(\.daBinAccent) private var accent
    @Environment(\.openURL) private var openURL
    @State private var historyOpen = false
    @State private var prompt: ProjectResumeAction?
    @State private var failure: [UUID: String] = [:]
    @State private var opening: UUID?
    @State private var operation: Task<Void, Never>?
    @State private var stableEntry: ProjectResumeAction?

    init(state: AppState, project: String) {
        self.state = state
        _workspace = ObservedObject(wrappedValue: state.workspace)
        self.project = project
        // Keep the board under the pointer stable while a thread expands.
        // Project navigation remounts this view; history itself remains live.
        _stableEntry = State(initialValue: state.workspace.snapshot.projectResumeHistory?[project]?.first)
    }

    private var events: [ProjectResumeAction] { workspace.snapshot.projectResumeHistory?[project] ?? [] }

    // Derive visible activity from the observed store, including its first save.
    // Inline review must not shift the board under the pointer; returning to the
    // project remounts the strip and makes that reviewed exchange eligible.
    private var entry: ProjectResumeAction? {
        visibleEntry(among: events)
    }

    private func visibleEntry(among recent: [ProjectResumeAction]) -> ProjectResumeAction? {
        guard !recent.isEmpty else { return nil }
        // One small receipt keeps the mounted strip in place even when eight
        // newer reviews evict it from persistent history. Actions still check
        // current project ownership and bytes before opening anything.
        let candidates = recent.filter { $0.kind != .reviewed } + (stableEntry.map { [$0] } ?? [])
        return ProjectResumeAction.latest(candidates).first
    }

    var body: some View {
        // Keep observation mounted even before the first activity exists.
        VStack(spacing: 0) {
            if let first = entry {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        thumbnail(first)
                        context(first).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 3) { actions(first) }
                    }
                    HStack(alignment: .top, spacing: 9) {
                        thumbnail(first)
                        VStack(alignment: .leading, spacing: 4) {
                            context(first)
                            BuddyActionFlow(spacing: 6) { actions(first) }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.soft, in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(accent.opacity(0.22), lineWidth: 1) }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("project-resume")
                .sheet(item: $prompt) { event in referenceView(event) }
                .onDisappear { operation?.cancel(); opening = nil }
            }
        }
        .onChange(of: events) { _, latestEvents in
            stableEntry = visibleEntry(among: latestEvents)
            var retainedIDs = Set(latestEvents.map(\.id))
            if let stableID = stableEntry?.id { retainedIDs.insert(stableID) }
            failure = failure.filter { retainedIDs.contains($0.key) }
        }
    }

    @ViewBuilder private func thumbnail(_ event: ProjectResumeAction) -> some View {
        if let id = event.targetIDs.first, let item = state.resumeItem(id, project: project) {
            Group {
                if event.kind == .completed {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.completed)
                } else if event.kind == .files || event.savedDigest != nil {
                    CaptureThumbnail(store: state.store, capture: item, compact: true)
                } else { Image(systemName: "text.bubble").foregroundStyle(accent) }
            }.frame(width: 44, height: 40).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
        }
    }
    private func context(_ event: ProjectResumeAction) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Pick up where you left off").daBinFont(11, weight: .medium).foregroundStyle(Palette.muted)
            Text(verbatim: event.title).daBinFont(14, weight: .semibold).lineLimit(2)
            Text(event.actedAt.formatted(date: .abbreviated, time: .shortened) + detail(event))
                .daBinFont(11).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func detail(_ event: ProjectResumeAction) -> String {
        if let problem = failure[event.id] { return " · " + problem }
        let destination = state.resumeDestination(event, project: project)
        if case .unavailable(let reason) = destination { return " · " + reason }
        switch event.kind {
        case .approved: return event.savedDigest == nil ? " · Approved copy not saved" : " · Approved · Saved copy"
        case .reviewed, .imported:
            if let id = event.targetIDs.first, state.resumeItem(id, project: project)?.aiApproval != nil {
                return event.savedDigest == nil ? " · Approved copy not saved" : " · Approved · Saved copy"
            }
            return event.savedDigest == nil ? " · Recorded exchange" : " · Saved copy"
        case .completed:
            if case .task(_, false) = destination, let id = event.targetIDs.first,
               state.resumeItem(id, project: project)?.taskPlanning?.followUpTaskID != nil { return " · Linked follow-up unavailable" }
            return ""
        case .files: return ""
        }
    }
    private func primaryLabel(_ event: ProjectResumeAction) -> String? {
        let route = state.resumeDestination(event, project: project)
        if case .files = route { return event.targetIDs.count == 1 ? "Open file" : "Open \(event.targetIDs.count) files" }
        return route.button
    }
    @ViewBuilder private func actions(_ event: ProjectResumeAction) -> some View {
        if let label = primaryLabel(event) {
            Button(opening == event.id ? "Opening…" : failure[event.id] == nil ? label : "Try again") { open(event) }
                .buttonStyle(DaBinActionButtonStyle(compact: true)).controlSize(.small)
                .disabled(opening != nil || state.isNavigationBlocked).accessibilityIdentifier("project-resume-open")
        }
        if let source = state.resumeSource(event, project: project), failure[event.id] == nil {
            Button("Continue in \(source.name)") {
                open(event, sourceURL: source.url)
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
                .disabled(opening != nil || state.isNavigationBlocked)
                .accessibilityIdentifier("project-resume-source")
                .buddyHelp("Opens the conversation in \(source.name). Its latest work may differ from the saved copy in DaBin.")
        }
        Button("Recent activity") { historyOpen.toggle() }.buttonStyle(DaBinActionButtonStyle(compact: true)).controlSize(.small)
            .accessibilityIdentifier("project-resume-history")
            .daBinPopover(isPresented: $historyOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Recent activity").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(events) { entry in
                                Divider()
                                Button { historyOpen = false; open(entry) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: entry.title).fontWeight(.medium)
                                        Text(entry.actedAt.formatted(date: .abbreviated, time: .shortened) +
                                            (primaryLabel(entry).map { " · " + $0 } ?? detail(entry)))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(primaryLabel(entry) == nil || opening != nil)
                            }
                        }
                    }.frame(maxHeight: 260)
                }.daBinFont(12).padding(14).frame(width: 290)
            }
    }

    private func open(_ event: ProjectResumeAction, sourceURL: URL? = nil) {
        guard state.libraryProject == project, !state.isNavigationBlocked, let id = event.targetIDs.first else { return }
        switch state.resumeDestination(event, project: project) {
        case .unavailable: return
        case .prompt:
            if let sourceURL, state.resumeSource(event, project: project)?.url == sourceURL {
                openSource(sourceURL)
            } else { prompt = event }
        case .task(let target, _): state.openCapture(target)
        case .files, .revision:
            operation?.cancel()
            opening = event.id
            operation = Task { @MainActor in
                defer { if !Task.isCancelled { opening = nil } }
                let isFiles = event.kind == .files
                if isFiles {
                    let refs = event.targetIDs.compactMap { id in
                        state.resumeItem(id, project: project).flatMap { CapturePreviewFileReference.original(store: state.store, capture: $0) }
                    }
                    var accessible = refs.count == event.targetIDs.count
                    for ref in refs {
                        guard !Task.isCancelled else { return }
                        if await CapturePreviewImageCache.shared.resolvedURL(for: ref) == nil { accessible = false; break }
                    }
                    guard accessible else { failure[event.id] = "A saved file is inaccessible"; return }
                } else {
                    guard let item = state.resumeItem(id, project: project),
                          let file = AIWorkConversationFile(store: state.store, item: item),
                          await AIWorkConversationRenderer.shared.hasVerifiedContents(for: file) else {
                        failure[event.id] = "Exact saved revision unavailable"; return
                    }
                }
                guard !Task.isCancelled, state.libraryProject == project, !state.isNavigationBlocked else { return }
                failure.removeValue(forKey: event.id)
                if isFiles { _ = state.openResumeBatch(event, project: project) }
                else if case .revision = state.resumeDestination(event, project: project) {
                    if let sourceURL, state.resumeSource(event, project: project)?.url == sourceURL { openSource(sourceURL) }
                    else if sourceURL == nil { state.openAIWorkThread(id, recordReview: false) }
                }
            }
        }
    }

    private func openSource(_ url: URL) {
        openURL(url) { accepted in
            if !accepted { state.reportFailure("macOS couldn’t open the conversation. Check that its app is available on this Mac. Your saved copy is still available separately.") }
        }
    }

    @ViewBuilder private func referenceView(_ event: ProjectResumeAction) -> some View {
        if let id = event.targetIDs.first, let item = state.resumeItem(id, project: project), let work = item.aiWork {
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text(work.threadTitle).font(.headline); Spacer(); Button("Done") { prompt = nil }.keyboardShortcut(.cancelAction) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if item.aiApproval != nil { Label("Approved copy not saved", systemImage: "doc.badge.clock") }
                        if !work.prompt.isEmpty { Text("Your prompt").font(.headline); Text(verbatim: work.prompt).textSelection(.enabled) }
                        if let url = work.sourceDeliverableURL { Link("Open original source", destination: url) }
                        let history = state.store.aiWorkThreadHistory(for: work)
                        if let index = history.index(ofTurn: work.turnID) {
                            let paths = history.turns[index].members.compactMap { $0.aiWork?.path }
                            if !paths.isEmpty {
                                Text("Files in this exchange").font(.headline)
                                ForEach(Array(paths.enumerated()), id: \.offset) { file in Text(verbatim: file.element).textSelection(.enabled) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16).frame(minWidth: 300, idealWidth: 390, minHeight: 220, idealHeight: 310)
        } else {
            VStack(spacing: 12) {
                Text("This recorded exchange is no longer available.").daBinFont(14)
                Button("Done") { prompt = nil }.keyboardShortcut(.cancelAction)
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
            }.padding(20)
        }
    }
}

