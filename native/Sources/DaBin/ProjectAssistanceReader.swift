import SwiftUI

struct LocalAssistanceSettings: View {
    @AppStorage(LocalAssistancePreference.enabledKey) private var enabled = false
    @State private var modelStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Use Apple Intelligence", isOn: Binding(get: { enabled }, set: { value in
                LocalAssistancePreference.updateConsent { enabled = value }
            }))
                .toggleStyle(.switch)
                .accessibilityIdentifier("local-assistance-enabled")
            Text("Optional and off by default. Use Apple’s on-device model for project and meeting recaps, task suggestions, handoffs and AI-tool identification. This does not enable recording or cloud processing. Existing transcripts and saved recaps remain available.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: modelStatus ?? "On-device model is ready on this Mac.")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .accessibilityIdentifier("apple-intelligence-availability")
            Button("Check availability") { modelStatus = LocalAssistanceService.modelUnavailableReason }
                .buttonStyle(.link).accessibilityIdentifier("apple-intelligence-check")
        }
        .onAppear { modelStatus = LocalAssistanceService.modelUnavailableReason }
    }
}

/// A reader session owns one immutable set of sources. Reopening the reader
/// refreshes the snapshot. SwiftUI cancels the generation when the reader leaves.
@MainActor
struct ProjectAssistanceReader: View {
    let state: AppState
    let project: String
    let sources: [LocalAssistanceSource]
    let close: () -> Void
    let reviewHandoff: ([Capture]) -> Void
    var generateRecap: ([LocalAssistanceSource]) async throws -> LocalAssistanceText = {
        try await LocalAssistanceService.recap(sources: $0)
    }
    @State private var summary: LocalAssistanceText?
    @State private var message: String?
    @State private var loading = true
    @State private var attempt = 0
    @State private var stale = false
    @FocusState private var closeFocused: Bool
    @AccessibilityFocusState private var closeAccessibilityFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Project recap", systemImage: "sparkles").daBinFont(17, weight: .semibold)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                    .accessibilityLabel("Close project recap").keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("project-recap-close")
                    .focusable(true, interactions: .edit)
                    .focused($closeFocused).accessibilityFocused($closeAccessibilityFocused)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: project).daBinFont(13, weight: .semibold)
                    if loading {
                        ProgressView("Reading saved work…").controlSize(.small)
                    } else if let summary {
                        Text(verbatim: summary.text).textSelection(.enabled)
                    } else if let message {
                        Text(verbatim: message).daBinFont(13).foregroundStyle(Palette.muted)
                        if !sources.isEmpty && !stale {
                            Button("Try again") { attempt += 1 }
                                .buttonStyle(DaBinActionButtonStyle(compact: true))
                        }
                    }
                    if !sources.isEmpty {
                        Divider()
                        Text(summary == nil ? "Recent sources" : "Sources for this recap")
                            .daBinFont(13, weight: .semibold)
                        ForEach(displayedSources, id: \.id) { source in
                            Button {
                                guard let item = current(source) else { changed(); return }
                                close()
                                state.openCapture(item.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(source.title, systemImage: "doc.text")
                                    if let item = state.resumeItem(source.id, project: project) {
                                        Text(verbatim: sourceDetail(item)).daBinFont(11).foregroundStyle(Palette.muted)
                                    }
                                }.multilineTextAlignment(.leading)
                            }.buttonStyle(DaBinActionButtonStyle(compact: true))
                        }
                        Button("Review handoff…") {
                            let items = displayedSources.compactMap(current)
                            guard items.count == displayedSources.count else { changed(); return }
                            reviewHandoff(items)
                        }
                        .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        if let feedback = displayedSources.lazy.compactMap({ state.resumeItem($0.id, project: project) })
                            .first(where: { LocalAssistanceTasks.text(of: $0) != nil }) {
                            LocalAssistanceTaskButton(state: state, capture: feedback)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.background).contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("local-assistance-project-reader")
        .onAppear {
            closeFocused = true
            closeAccessibilityFocused = true
        }
        .task(id: attempt) { await generate() }
    }

    private var displayedSources: [LocalAssistanceSource] {
        guard let summary else { return sources }
        return sources.filter { summary.sourceIDs.contains($0.id) }
    }

    private func sourceDetail(_ item: Capture) -> String {
        let date = item.capturedAt.formatted(date: .abbreviated, time: .omitted)
        guard item.aiWork != nil else { return date }
        return [item.aiApproval == nil ? nil : "Approved", AIWorkFileRetention(capture: item).label, date]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func current(_ source: LocalAssistanceSource) -> Capture? {
        guard state.libraryProject == project, let item = state.resumeItem(source.id, project: project) else { return nil }
        let fresh = ProjectAssistanceContext.source(for: item)
        return fresh == source ? item : nil
    }

    private func changed() {
        summary = nil
        stale = true
        message = "The project changed. Close this recap and reopen it to use the current sources."
    }

    private func generate() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        guard !sources.isEmpty else { message = "Add a capture or task to start a project recap."; return }
        do {
            let result = try await generateRecap(sources)
            try Task.checkCancellation()
            guard sources.allSatisfy({ current($0) != nil }) else { changed(); return }
            summary = result
            message = nil
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}
