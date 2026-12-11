import SwiftUI

/// The Tasks project filter distinguishes All projects from an explicitly selected Unfiled.
struct TaskActionSourceScope: Equatable {
    let project: String?
    let unfiledOnly: Bool
    var title: String { project ?? (unfiledOnly ? "Unfiled" : "All projects") }

    @MainActor
    func includes(_ capture: Capture, store: CaptureStore) -> Bool {
        guard capture.parentTaskID == nil, capture.deletedAt == nil,
              project == nil && !unfiledOnly || project == capture.projectName,
              capture.showsWorkspaceCard, LocalAssistanceTasks.text(of: capture) != nil else { return false }
        return !store.workspace.isCaptureArchived(capture, in: store.captures)
    }

    /// The store already orders by capture date. Stop upon finding the first extra result.
    @MainActor
    func page(store: CaptureStore, limit: Int) -> (rows: [Capture], hasMore: Bool) {
        var rows: [Capture] = []
        for capture in store.captures where includes(capture, store: store) {
            if rows.count == limit { return (rows, true) }
            rows.append(capture)
        }
        return (rows, false)
    }
}

@MainActor
struct TaskActionSourcePicker: View {
    let state: AppState
    let scope: TaskActionSourceScope
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LocalAssistancePreference.enabledKey) private var enabled = false
    @State private var selection: Capture?
    @State private var rows: [Capture] = []
    @State private var hasMore = false
    @State private var limit = 30
    @State private var message: String?

    var body: some View {
        Group {
            if let selection {
                LocalAssistanceTaskReview(state: state, source: selection, project: selection.projectName)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Find actions", systemImage: "sparkles").font(.headline)
                        Spacer()
                        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                    Text("Choose a caption or voice transcript from " + scope.title + ".")
                        .foregroundStyle(Palette.muted)
                    if let message { Text(message).foregroundStyle(Palette.muted) }
                    if rows.isEmpty {
                        Text("Save a text caption or transcribe a voice recording to find actions here.")
                            .font(.callout).foregroundStyle(Palette.muted)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(rows) { item in
                                    Button { choose(item) } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: item.voiceMetadata == nil ? "text.quote" : "waveform")
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(verbatim: item.title).lineLimit(2)
                                                Text(verbatim: (item.projectName ?? "Unfiled") + " · " + item.capturedAt.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.caption).foregroundStyle(Palette.muted)
                                            }
                                            Spacer(minLength: 4)
                                            Image(systemName: "chevron.right").font(.caption)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .accessibilityIdentifier("task-actions-source-" + item.id.uuidString)
                                }
                                if hasMore {
                                    Button("Show more captions") { limit += 30; reload() }
                                }
                            }
                        }
                    }
                }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .padding(16)
                .frame(minWidth: 290, idealWidth: 408, maxWidth: 520,
                       minHeight: 156, idealHeight: rows.isEmpty ? 156 : 325, maxHeight: 500)
                .onAppear { reload() }
            }
        }
        .onChange(of: enabled) { _, active in if !active { dismiss() } }
    }

    private func reload() {
        (rows, hasMore) = scope.page(store: state.store, limit: limit)
    }

    private func choose(_ item: Capture) {
        guard enabled, scope.includes(item, store: state.store),
              state.store.currentCapture(id: item.id) === item else {
            message = "That caption moved or was removed. Choose another."
            reload()
            return
        }
        selection = item
    }
}

@MainActor
struct TaskActionEntryButton: View {
    let action: () -> Void
    var iconOnly = false

    var body: some View {
        Button(action: action) {
            if iconOnly { Image(systemName: "sparkles") }
            else { Label("Find actions", systemImage: "sparkles") }
        }
        .buttonStyle(DaBinActionButtonStyle(iconOnly: iconOnly, compact: true, toolbar: true))
        .accessibilityLabel("Find actions").buddyHelp("Find actions in a saved caption or transcript")
        .accessibilityIdentifier("task-find-actions")
    }
}
