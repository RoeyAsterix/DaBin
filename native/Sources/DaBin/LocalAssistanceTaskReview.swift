import SwiftUI

@MainActor
struct LocalAssistanceTaskButton: View {
    let state: AppState
    @ObservedObject var capture: Capture
    var iconOnly = false
    @AppStorage(LocalAssistancePreference.enabledKey) private var enabled = false
    @State private var reviewing = false

    var body: some View {
        if enabled, LocalAssistanceTasks.text(of: capture) != nil {
            Button {
                reviewing = true
            } label: {
                if iconOnly { Image(systemName: "sparkles").daBinSymbolInk(Palette.foreground) }
                else { Label { Text("Find actions") } icon: { Image(systemName: "sparkles").daBinSymbolInk(Palette.foreground) } }
            }
            .buttonStyle(DaBinActionButtonStyle(iconOnly: iconOnly, compact: true))
            .accessibilityLabel("Find actions")
            .accessibilityIdentifier("find-caption-actions-" + capture.id.uuidString)
            .buddyHelp("Find actions")
            .sheet(isPresented: $reviewing) {
                LocalAssistanceTaskReview(state: state, source: capture,
                    project: LocalAssistanceTasks.project(of: capture, store: state.store))
            }
        }
    }
}

@MainActor
struct LocalAssistanceTaskReview: View {
    let state: AppState
    let source: Capture
    let project: String?
    var suggest: ([LocalAssistanceSource]) async throws -> [LocalAssistanceTaskSuggestion] = {
        try await LocalAssistanceService.suggestTasks(sources: $0)
    }
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LocalAssistancePreference.enabledKey) private var enabled = false
    @State private var suggestions: [LocalAssistanceTaskSuggestion] = []
    @State private var selected: Set<String> = []
    @State private var dates: [String: Date] = [:]
    @State private var existing: Set<String> = []
    @State private var approvedFiles: [AssistanceTaskRevision] = []
    @State private var fileIDs: [String: UUID] = [:]
    @State private var offeredDates: [String: Date] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var attempt = 0
    @State private var added: [Capture] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Find actions", systemImage: "sparkles").font(.headline)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            Text(verbatim: [project ?? "Unfiled", source.title].joined(separator: " · "))
                .font(.caption).foregroundStyle(Palette.muted).lineLimit(2)
            if loading {
                ProgressView("Finding actions on this Mac…").controlSize(.small)
            } else if !added.isEmpty {
                Text(added.count == 1 ? "Added 1 task" : "Added \(added.count) tasks").font(.headline)
                ForEach(added) { task in
                    Button(task.title, systemImage: "checkmark.circle") {
                        dismiss()
                        state.openCapture(task.id)
                    }.buttonStyle(DaBinActionButtonStyle(compact: true))
                }
            } else {
                if let error {
                    Text(error).foregroundStyle(Palette.muted).textSelection(.enabled)
                    Button("Try again") { attempt += 1 }.buttonStyle(DaBinActionButtonStyle(compact: true))
                }
                if !suggestions.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(suggestions, id: \.title) { suggestion in row(suggestion) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("Add selected tasks") { addTasks() }
                        .buttonStyle(DaBinActionButtonStyle(emphasis: .primary))
                        .disabled(selected.isEmpty || !enabled)
                        .accessibilityIdentifier("add-reviewed-caption-tasks")
                } else if error == nil {
                    Text("No suggested actions in this caption.").foregroundStyle(Palette.muted)
                }
            }
        }
        .padding(16).frame(minWidth: 290, idealWidth: 420, maxWidth: 520,
                           minHeight: 155, idealHeight: suggestions.isEmpty ? 175 : 390, maxHeight: 520)
        .task(id: attempt) { await load() }
        .onChange(of: enabled) { _, active in if !active { dismiss() } }
    }

    private func revisionLabel(_ file: AssistanceTaskRevision) -> String {
        guard let revision = state.store.currentCapture(id: file.captureID) else { return file.name }
        let date = (revision.aiWork?.occurredAt ?? revision.capturedAt).formatted(date: .abbreviated, time: .shortened)
        return "\(file.name) · \(date) · \(file.digest.prefix(8))"
    }

    private func row(_ suggestion: LocalAssistanceTaskSuggestion) -> some View {
        let key = LocalAssistanceTasks.titleKey(suggestion.title)
        let alreadyAdded = existing.contains(key)
        return VStack(alignment: .leading, spacing: 5) {
            Toggle(suggestion.title, isOn: Binding(get: { selected.contains(key) }, set: { chosen in
                if chosen { selected.insert(key) } else { selected.remove(key) }
            })).toggleStyle(.checkbox).disabled(alreadyAdded)
            Text(suggestion.evidence).font(.callout).foregroundStyle(Palette.muted).textSelection(.enabled)
            if alreadyAdded {
                Label("Already added", systemImage: "checkmark").font(.caption)
            } else if selected.contains(key) {
                if let date = dates[key] {
                    HStack {
                        DaBinDateField(title: "Deadline", selection: Binding(get: { dates[key] ?? date },
                            set: { dates[key] = $0 }), id: "suggested-action-date-" + key, floatsInBoard: false)
                        Button("Remove deadline") { dates[key] = nil }.font(.caption)
                    }
                } else if let stated = offeredDates[key] {
                    Button("Use stated deadline · " + stated.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar") {
                        dates[key] = stated
                    }.buttonStyle(DaBinActionButtonStyle(compact: true))
                } else {
                    Button("Set deadline", systemImage: "calendar.badge.plus") { dates[key] = Date() }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                }
                if !approvedFiles.isEmpty {
                    Picker("Attach approved copy", selection: Binding(get: { fileIDs[key] }, set: { fileIDs[key] = $0 })) {
                        Text("None").tag(UUID?.none)
                        ForEach(approvedFiles, id: \.captureID) { file in
                            Text(revisionLabel(file)).tag(Optional(file.captureID))
                        }
                    }.help("Link this exact retained revision to this task")
                }
            }
            Divider()
        }
    }

    private func load() async {
        loading = true
        error = nil
        suggestions = []
        selected = []
        dates = [:]
        fileIDs = [:]
        offeredDates = [:]
        guard enabled, let text = LocalAssistanceTasks.text(of: source) else {
            error = "This caption has no saved text available for suggestions."
            loading = false
            return
        }
        do {
            guard LocalAssistanceTasks.isAvailable(source, store: state.store, in: project) else {
                throw CaptureStoreError.invalidOriginal("This caption moved or was removed. Open it again to review its actions.")
            }
            let input = LocalAssistanceSource(id: source.id, title: source.title, text: text)
            let result = try await suggest([input])
            try Task.checkCancellation()
            guard LocalAssistanceTasks.isAvailable(source, store: state.store, in: project) else {
                throw CaptureStoreError.invalidOriginal("This caption moved or was removed. Open it again to review its actions.")
            }
            var seen = Set<String>()
            suggestions = result.filter { seen.insert(LocalAssistanceTasks.titleKey($0.title)).inserted }
            existing = LocalAssistanceTasks.existingTitles(for: source, project: project, store: state.store)
            approvedFiles = state.store.captures.compactMap { item in
                guard item.aiApproval != nil, LocalAssistanceTasks.isAvailable(item, store: state.store, in: project)
                else { return nil }
                return AssistanceTaskRevision(item)
            }
            let linked = source.aiWork?.confirmedInputIDs ?? []
            let matches = approvedFiles.filter { linked.contains($0.captureID) }
            for suggestion in suggestions {
                let key = LocalAssistanceTasks.titleKey(suggestion.title)
                if matches.count == 1 { fileIDs[key] = matches[0].captureID }
                offeredDates[key] = AssistanceTaskDeadline.stated(in: suggestion.evidence)
            }
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        loading = false
    }

    private func addTasks() {
        guard enabled else { return }
        let choices = suggestions.compactMap { suggestion -> ReviewedAssistanceTask? in
            let key = LocalAssistanceTasks.titleKey(suggestion.title)
            guard selected.contains(key) else { return nil }
            return ReviewedAssistanceTask(suggestion: suggestion, deadline: dates[key],
                revision: approvedFiles.first { $0.captureID == fileIDs[key] })
        }
        do {
            added = try LocalAssistanceTasks.add(choices, source: source, project: project, store: state.store)
            existing = LocalAssistanceTasks.existingTitles(for: source, project: project, store: state.store)
            selected = []
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
struct AssistanceTaskSourceView: View {
    let state: AppState
    let task: Capture
    let origin: AssistanceTaskOrigin

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(origin.evidence).font(.callout).textSelection(.enabled)
            if let revision = origin.revision,
               let item = LocalAssistanceTasks.savedRevision(revision, project: task.projectName, store: state.store) {
                AIWorkFilePreview(state: state, item: item, version: nil, expanded: false,
                                  openPreview: { state.openCapture(item.id) }, maximumMediaHeight: 180)
            }
            BuddyActionFlow(spacing: 6) {
                if let source = state.store.currentCapture(id: origin.sourceID),
                   LocalAssistanceTasks.isAvailable(source, store: state.store, in: task.projectName) {
                    Button("Source caption", systemImage: "text.quote") { state.openCapture(source.id) }
                        .buttonStyle(DaBinActionButtonStyle(compact: true))
                }
                if let revision = origin.revision {
                    if let item = LocalAssistanceTasks.savedRevision(revision, project: task.projectName, store: state.store) {
                        Button("Open saved copy", systemImage: "doc.badge.checkmark") {
                            state.openOriginal(item)
                        }.buttonStyle(DaBinActionButtonStyle(compact: true)).help(revision.name)
                            .accessibilityIdentifier("suggested-task-exact-copy")
                    } else {
                        Text("Saved copy unavailable · " + revision.name).font(.caption).foregroundStyle(Palette.muted)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
