import SwiftUI

@MainActor
struct MeetingCaptionSection: View {
    let state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var store: CaptureStore
    @ObservedObject var assistant: MeetingAssistant
    let meeting: MeetingNotes
    let seek: (Double) -> Void
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = false
    @Environment(\.daBinAccent) private var accent
    @State private var editSummary = false
    @State private var summary = ""
    @State private var writingTask = false
    @State private var reviewing: MeetingFollowUp?
    @State private var localError: String?
    @State private var copied = false
    @State private var showingRecapActions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            recapHeader
            if meeting.recapNeedsRefresh == true {
                Text("The transcript or context has changed. Refresh this draft before reviewing follow-ups.")
                    .font(.caption).foregroundStyle(Palette.muted)
            }
            if let recap = meeting.recap { recapContent(recap) }
            recapControls
            if let recap = meeting.recap { recapDetails(recap) }
            MeetingSavedContextControls(state: state, capture: capture, store: store, assistant: assistant, meeting: meeting)
            if let message = localError ?? (assistant.errorID == capture.id ? assistant.error : nil) {
                Text(message).font(.caption).foregroundStyle(Palette.muted).textSelection(.enabled)
                    .accessibilityIdentifier("meeting-assistant-message")
            }
            if !meeting.notes.isEmpty { RecordingComments(notes: meeting.notes, seek: seek) }
            MeetingLinkList(metadata: capture.voiceMetadata, notes: meeting.notes)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [accent.opacity(0.12), .clear],
                                             startPoint: .top, endPoint: .init(x: 0.5, y: 0.5)))
                }
                .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(accent.opacity(0.22)) }
        }
        .tint(accent)
        .accessibilityElement(children: .contain).accessibilityIdentifier("meeting-caption-section")
        .sheet(isPresented: $writingTask) {
            MeetingFollowUpReview(state: state, capture: capture, suggestion: nil).id(capture.id)
        }
        .sheet(item: $reviewing) { suggestion in
            MeetingFollowUpReview(state: state, capture: capture, suggestion: suggestion)
        }
        .onChange(of: capture.id) { _, _ in
            writingTask = false; reviewing = nil; editSummary = false; localError = nil; copied = false; showingRecapActions = false
        }
        .onChange(of: assistanceEnabled) { _, enabled in
            if !enabled { assistant.cancel(clearQueue: true) }
        }
    }

    @ViewBuilder private func recapContent(_ recap: MeetingRecap) -> some View {
        if !recap.summary.isEmpty && !editSummary {
            Text(recap.summary).font(.callout).textSelection(.enabled).lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: meeting.language == .hebrew ? .trailing : .leading)
                .accessibilityIdentifier("meeting-summary")
        }
    }

    @ViewBuilder private func recapDetails(_ recap: MeetingRecap) -> some View {
        if !recap.followUps.isEmpty {
            let links = MeetingTaskCreation.linkedTasks(source: capture, store: store)
            MeetingSectionTitle("Action items", symbol: "checklist").accessibilityIdentifier("meeting-action-items")
            ForEach(recap.followUps) { suggestion in
                followUp(suggestion, task: links[suggestion.id])
            }
        } else if meeting.recapNeedsRefresh != true, !editSummary,
                  !recap.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button("Create task from recap", systemImage: "plus.circle") { writingTask = true }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .accessibilityIdentifier("meeting-task-from-summary")
        }
        if !recap.decisions.isEmpty {
            MeetingSectionTitle("Decisions", symbol: "checkmark.seal")
            ForEach(Array(recap.decisions.enumerated()), id: \.offset) { _, decision in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.completed).accessibilityHidden(true)
                    Text(decision).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func followUp(_ suggestion: MeetingFollowUp, task: Capture?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(suggestion.title).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                    if !suggestion.context.isEmpty {
                        Text(suggestion.context).font(.caption.weight(.semibold)).foregroundStyle(accent)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("meeting-action-context")
                    }
                }
                .frame(maxWidth: .infinity, alignment: meeting.language == .hebrew ? .trailing : .leading)
                if let task {
                    Button("Open task", systemImage: "checkmark.circle.fill") { state.openCapture(task.id) }
                        .buttonStyle(DaBinActionButtonStyle(selected: true, compact: true))
                        .environment(\.daBinAccent, Palette.completed)
                        .fixedSize().accessibilityIdentifier("meeting-open-follow-up")
                        .accessibilityHint(task.title)
                } else if meeting.recapNeedsRefresh != true && suggestion.needsClarification != true {
                    Button("Create task", systemImage: "plus") { addTask(suggestion) }
                        .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        .fixedSize().accessibilityIdentifier("meeting-add-follow-up")
                        .accessibilityHint(suggestion.title)
                }
            }
            ClickableWebText(text: suggestion.evidence).font(.caption).foregroundStyle(Palette.muted)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: meeting.language == .hebrew ? .trailing : .leading)
            if suggestion.needsClarification == true {
                Label("Reference needs clarification", systemImage: "questionmark.bubble")
                    .font(.caption).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("meeting-action-needs-clarification")
            }
            if suggestion.seconds != nil || (task == nil && meeting.recapNeedsRefresh != true) {
                HStack(spacing: 6) {
                    if let seconds = suggestion.seconds {
                        Button(VoiceCaptionMetadata.clock(seconds), systemImage: "play.circle") { seek(seconds) }
                            .accessibilityLabel("Go to evidence at \(VoiceCaptionMetadata.clock(seconds))")
                            .accessibilityIdentifier("meeting-action-time")
                    }
                    Spacer(minLength: 0)
                    if task == nil && meeting.recapNeedsRefresh != true {
                        Button(suggestion.needsClarification == true ? "Clarify task" : "Plan task", systemImage: "calendar.badge.clock") { reviewing = suggestion }
                            .accessibilityIdentifier("meeting-review-follow-up")
                            .help("Edit the task or add a deadline and reminder")
                    }
                }.buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(accent.opacity(0.16)).allowsHitTesting(false) }
    }

    private func addTask(_ suggestion: MeetingFollowUp) {
        do {
            _ = try MeetingTaskCreation.create(suggestion, title: String(suggestion.title.prefix(100)),
                                               deadline: nil, reminder: nil, source: capture, store: store)
            localError = nil
        } catch { localError = error.localizedDescription }
    }

    private var canDraft: Bool {
        assistanceEnabled && !(capture.voiceMetadata?.searchableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var recapHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
                    .frame(width: 32, height: 32).background(accent.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text("Meeting recap").font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(meeting.language.title).font(.caption.weight(.medium))
                    .foregroundStyle(accent).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(accent.opacity(0.1), in: Capsule())
                Spacer(minLength: 0)
                Button { showingRecapActions.toggle() } label: { Image(systemName: "ellipsis") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .accessibilityLabel("Recap options").accessibilityIdentifier("meeting-recap-options")
                    .daBinPopover(isPresented: $showingRecapActions, arrowEdge: .bottom) { recapActions }
            }
            if let headline = meeting.recap?.headline {
                Text(headline).font(.system(size: 17, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: meeting.language == .hebrew ? .trailing : .leading)
                    .textSelection(.enabled).accessibilityIdentifier("meeting-headline")
            }
        }
    }

    private var recapActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(meeting.recap?.summary.isEmpty == false ? "Edit summary" : "Write summary", systemImage: "square.and.pencil") {
                summary = meeting.recap?.summary ?? ""
                editSummary = true
                showingRecapActions = false
            }.accessibilityIdentifier("meeting-edit-summary")
            if let recap = meeting.recap, !recap.copyText.isEmpty, meeting.recapNeedsRefresh != true {
                Button(copied ? "Copied" : "Copy recap", systemImage: "doc.on.doc") {
                    copied = AppClipboard.writeString(recap.copyText)
                    showingRecapActions = false
                }
            }
            if canDraft, meeting.recap != nil {
                Button("Refresh draft", systemImage: "arrow.clockwise") {
                    showingRecapActions = false
                    draftRecap()
                }.disabled(assistant.activeID != nil)
            }
        }.buttonStyle(DaBinActionButtonStyle(compact: true)).padding(10)
    }

    private func draftRecap() {
        localError = nil
        assistant.generate(for: capture)
    }

    @ViewBuilder private var recapControls: some View {
        if editSummary {
            TextEditor(text: $summary).font(.callout).frame(minHeight: 90)
                .accessibilityLabel("Meeting summary").accessibilityIdentifier("meeting-edit-summary-field")
            BuddyActionFlow(spacing: 7) {
                Button("Save summary") {
                    do { try assistant.saveSummary(summary, for: capture); editSummary = false; localError = nil }
                    catch { localError = error.localizedDescription }
                }.disabled(summary.utf8.count > 16_000)
                Button("Cancel") { editSummary = false }
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        } else if assistant.activeID == capture.id {
            HStack {
                ProgressView().controlSize(.small)
                Text("Drafting on this Mac…").font(.caption)
                Spacer(minLength: 4)
                Button("Cancel") { assistant.cancel() }.buttonStyle(DaBinActionButtonStyle(compact: true))
            }
        } else if canDraft && (meeting.recap == nil || meeting.recapNeedsRefresh == true) {
            Button(meeting.recap == nil ? "Draft recap" : "Refresh draft", systemImage: "sparkles", action: draftRecap)
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .disabled(assistant.activeID != nil).accessibilityIdentifier("meeting-generate-recap")
        } else if meeting.recap == nil {
            Text(assistanceEnabled ? "A transcript is needed for a draft." : "Enable local assistance to draft meeting notes.").font(.caption).foregroundStyle(Palette.muted)
        }
    }

}

private struct MeetingSectionTitle: View {
    @Environment(\.daBinAccent) private var accent
    let title: String
    let symbol: String

    init(_ title: String, symbol: String) { self.title = title; self.symbol = symbol }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(accent)
            Text(title).fixedSize()
            Rectangle().fill(accent.opacity(0.2)).frame(height: 1).padding(.leading, 4)
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
    }
}

struct RecordingComments: View {
    let notes: [MeetingNote]
    let seek: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MeetingSectionTitle("Your comments", symbol: "text.bubble")
            ForEach(notes) { note in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Button(VoiceCaptionMetadata.clock(note.seconds)) { seek(note.seconds) }
                        .buttonStyle(.link).font(.caption.monospacedDigit())
                        .accessibilityLabel("Play from \(VoiceCaptionMetadata.clock(note.seconds))")
                        .accessibilityIdentifier("voice-comment-time-" + note.id.uuidString)
                    ClickableWebText(text: note.text).font(.callout).textSelection(.enabled)
                }
            }
        }
    }
}

private struct MeetingLinkList: View {
    let metadata: VoiceCaptionMetadata?
    let notes: [MeetingNote]
    @State private var urls: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !urls.isEmpty {
                MeetingSectionTitle("Links mentioned", symbol: "link")
                ForEach(urls, id: \.self) { url in
                    Link(destination: url) {
                        Label(url.absoluteString, systemImage: "arrow.up.right.square")
                            .font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                    }.accessibilityIdentifier("meeting-mentioned-link")
                }
            }
        }
        .task(id: inputs) {
            let snapshot = inputs
            let found = await Task.detached(priority: .utility) { DetectedWebLinks.urls(in: snapshot) }.value
            if !Task.isCancelled { urls = found }
        }
    }

    private var inputs: [String] { notes.map(\.text) + [metadata?.searchableText ?? ""] }
}
