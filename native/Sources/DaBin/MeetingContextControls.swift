import SwiftUI

@MainActor struct MeetingContextSources: View {
    let sources: [MeetingContextReference]
    let store: CaptureStore
    var open: ((MeetingContextReference) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sources) { source in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        if let open {
                            Button { open(source) } label: { Text(verbatim: source.title) }
                                .buttonStyle(.plain).foregroundStyle(Palette.foreground)
                                .accessibilityIdentifier("meeting-open-context-source")
                        } else { Text(verbatim: source.title) }
                        Spacer(minLength: 4)
                        Text(source.savedAt, style: .date).foregroundStyle(Palette.muted)
                    }.font(.caption.weight(.semibold))
                    Text(verbatim: source.excerpt).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let seconds = source.seconds {
                        Text("Transcript at " + VoiceCaptionMetadata.clock(seconds)).font(.caption2).foregroundStyle(Palette.muted)
                    }
                    if !MeetingContextSnapshot.isCurrent(source, store: store) {
                        Text("This source has changed or is unavailable. The excerpt above is the saved version.")
                            .font(.caption2).foregroundStyle(Palette.muted)
                            .accessibilityIdentifier("meeting-context-source-changed")
                    }
                }.padding(9).background(Palette.bubbleField, in: RoundedRectangle(cornerRadius: 10))
            }
        }.accessibilityIdentifier("meeting-context-sources")
    }
}

/// A source-backed preparation brief needs no generative model or recording.
@MainActor struct MeetingContextPreview: View {
    @ObservedObject var store: CaptureStore
    let project: String?
    let query: String
    var excluding: UUID? = nil
    var before: Date = Date()
    @State private var sources: [MeetingContextReference]?
    @State private var working = false
    @State private var job: Task<Void, Never>?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if project == nil {
                Text("Choose a named project to use its saved context. Unfiled meetings stay separate.")
                    .font(.caption).foregroundStyle(Palette.muted)
            } else {
                Button(working ? "Preparing on this Mac…" : "Review project context", systemImage: "doc.text.magnifyingglass") {
                    prepare()
                }.buttonStyle(DaBinActionButtonStyle(compact: true)).disabled(working)
                    .accessibilityIdentifier("meeting-preview-context")
                if let sources {
                    if sources.isEmpty {
                        Text("No matching saved context. Add project notes or a more specific agenda.")
                            .font(.caption).foregroundStyle(Palette.muted)
                    } else { MeetingContextSources(sources: sources, store: store) }
                }
                if let message { Text(message).font(.caption).foregroundStyle(Palette.muted) }
            }
        }
        .onChange(of: project) { _, _ in reset() }
        .onChange(of: query) { _, _ in reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        job?.cancel(); job = nil; working = false; sources = nil; message = nil
    }

    private func prepare() {
        let documents = MeetingContextSnapshot.documents(store: store, project: project, excluding: excluding, before: before)
        let query = query
        working = true; message = nil
        job = Task {
            do {
                let retrieval = Task.detached(priority: .utility) {
                    try MeetingContextIndex(documents: documents).retrieve(query: query)
                }
                let result = try await withTaskCancellationHandler { try await retrieval.value } onCancel: { retrieval.cancel() }
                try Task.checkCancellation()
                sources = result
            } catch {
                if !Task.isCancelled { message = "Couldn’t prepare local context. Your saved sources are unchanged." }
            }
            if !Task.isCancelled { working = false; job = nil }
        }
    }
}

/// Recording keeps priority over generative inference. Topic notes can still
/// retrieve local background while audio capture continues uninterrupted.
@MainActor struct MeetingRecordingContext: View {
    @ObservedObject var store: CaptureStore
    @ObservedObject var recording: VoiceRecordingCoordinator
    @ObservedObject var draft: RecordingCommentDraft

    var body: some View {
        DisclosureGroup("Project context · On this Mac") {
            ScrollView {
                MeetingContextPreview(store: store, project: recording.projectName,
                    query: ([recording.contextBrief, draft.text] + recording.meetingNotes.suffix(2).map(\.text)).joined(separator: "\n"))
                    .padding(.vertical, 6)
            }.frame(maxHeight: 200).scrollBounceBehavior(.basedOnSize)
        }.font(.caption).accessibilityIdentifier("meeting-recording-context")
    }
}

@MainActor struct MeetingSavedContextControls: View {
    let state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var store: CaptureStore
    @ObservedObject var assistant: MeetingAssistant
    let meeting: MeetingNotes
    @State private var brief = ""
    @State private var error: String?

    var body: some View {
        DisclosureGroup("Context · On this Mac") {
            VStack(alignment: .leading, spacing: 9) {
                Toggle("Use this project’s saved context", isOn: Binding(
                    get: { meeting.useProjectContext == true },
                    set: { save(enabled: $0) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("meeting-use-project-context")
                Text("Reads only this project’s saved notes, earlier transcripts and items. Older records are background, not new decisions.")
                    .font(.caption).foregroundStyle(Palette.muted)
                TextField("Agenda, names and terminology (optional)", text: $brief, axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("meeting-context-brief")
                    .onChange(of: brief) { _, value in brief = MeetingContextDocument.prefix(value, bytes: 2_000) }
                if brief != (meeting.contextBrief ?? "") {
                    Button("Save context") { save(enabled: meeting.useProjectContext == true) }
                        .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("meeting-save-context")
                }
                if meeting.useProjectContext == true {
                    MeetingContextPreview(store: store, project: capture.projectName, query: brief,
                                          excluding: capture.id, before: capture.capturedAt)
                }
                if let sources = meeting.recap?.contextSources, !sources.isEmpty {
                    Text("Background supplied to this draft").font(.caption.weight(.semibold))
                    MeetingContextSources(sources: sources, store: store) { source in
                        if let id = source.captureID, let item = store.currentCapture(id: id), item.deletedAt == nil {
                            state.openCapture(id)
                        } else if source.captureID == nil, !store.workspace.isNoteArchived(project: source.project) {
                            state.openSearchNote(store.workspace.scratchpadNote(project: source.project))
                        }
                    }
                }
                if let error { Text(error).font(.caption).foregroundStyle(Palette.muted) }
            }.padding(.top, 8).disabled(assistant.activeID != nil)
        }
        .font(.callout).accessibilityIdentifier("meeting-local-context")
        .onAppear { brief = meeting.contextBrief ?? "" }
        .onChange(of: capture.id) { _, _ in brief = meeting.contextBrief ?? ""; error = nil }
        .onChange(of: meeting.contextBrief) { _, value in brief = value ?? "" }
    }

    private func save(enabled: Bool) {
        do { try assistant.setContext(enabled: enabled, brief: brief, for: capture); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
