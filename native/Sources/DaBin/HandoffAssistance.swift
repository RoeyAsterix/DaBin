import SwiftUI

/// Keep a generated brief and its subsequent edits attached to the files and
/// approval setting it describes. Returning to that selection restores it,
/// including an intentionally empty brief.
struct HandoffBriefScope: Hashable {
    var selected: Set<UUID>
    var includeApproval: Bool
}

struct HandoffScopedBriefs {
    private var values: [HandoffBriefScope: String] = [:]

    subscript(scope: HandoffBriefScope) -> String? {
        get { values[scope] }
        set { values[scope] = newValue }
    }
}

extension HandoffExportPlan {
    /// Only the frozen review owns membership, filenames and availability.
    /// No archive search, live source file or linked-but-unselected input is read.
    func assistanceSources(scope: HandoffBriefScope, constraints: String, nextAction: String,
                           existingBrief: String = "") -> [LocalAssistanceSource] {
        var sources: [LocalAssistanceSource] = []
        for item in items where scope.selected.contains(item.id) {
            guard let entry = item.entry else { continue }
            var lines = ["Included as " + entry.name]
            if scope.includeApproval, let approval = item.candidate.approval { lines.append(approval) }
            if sources.isEmpty {
                if !existingBrief.isEmpty { lines.append("User's brief: " + existingBrief.prefix(350)) }
                if !constraints.isEmpty { lines.append("Constraints to keep: " + constraints.prefix(350)) }
                if !nextAction.isEmpty { lines.append("Next action from the user: " + nextAction.prefix(350)) }
            }
            if let prompt = item.candidate.promptExcerpt { lines.append("Recorded prompt: " + prompt) }
            if let reply = item.candidate.replyExcerpt { lines.append("Recorded AI response: " + reply) }
            if let text = entry.text { lines.append("Saved text excerpt: " + text.prefix(900)) }
            else if let url = entry.source, let excerpt = Self.reviewedTextExcerpt(from: url) {
                lines.append("Reviewed file text excerpt: " + excerpt)
            }
            sources.append(LocalAssistanceSource(id: item.id, title: entry.name, text: lines.joined(separator: "\n")))
        }
        return sources
    }

    private static func reviewedTextExcerpt(from url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 1200),
              !data.contains(where: { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 }) else { return nil }
        var bytes = data
        for _ in 0..<4 {
            if let text = String(data: bytes, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if !bytes.isEmpty { bytes.removeLast() }
        }
        return nil
    }
}

/// Generation produces a separate suggestion. Only Use draft changes the
/// editor, and only for the selection that was used to generate it.
@MainActor struct HandoffAssistance: View {
    struct Context: Equatable {
        let scope: HandoffBriefScope
        let constraints: String
        let nextAction: String
        let existingBrief: String
    }

    let plan: HandoffExportPlan
    let context: Context
    let apply: (String) -> Void
    @State private var request: UUID?
    @State private var suggestion: LocalAssistanceText?
    @State private var generatedFor: Context?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let suggestion, generatedFor == context {
                Text("Suggested brief").font(.headline)
                Text(verbatim: suggestion.text).textSelection(.enabled)
                let cited = Set(suggestion.sourceIDs)
                ForEach(plan.items.filter { cited.contains($0.id) }) { item in
                    if let name = item.entry?.name {
                        Label(name, systemImage: "doc").font(.caption).foregroundStyle(Palette.muted)
                    }
                }
                HStack {
                    Button("Use draft") {
                        apply(suggestion.text)
                        reset()
                    }.accessibilityIdentifier("handoff-assistance-apply")
                    Button("Discard", action: reset)
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
            } else if request != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Drafting on this Mac…").font(.caption)
                    Button("Cancel", action: reset).buttonStyle(.link)
                }
            } else {
                Button {
                    start()
                } label: {
                    Label("Draft with Apple Intelligence", systemImage: "sparkles")
                }
                .buttonStyle(DaBinActionButtonStyle(compact: true))
                .disabled(context.scope.selected.isEmpty)
                .accessibilityIdentifier("handoff-assistance-generate")
                if let message { Text(verbatim: message).font(.caption).foregroundStyle(Palette.muted) }
            }
        }
        .task(id: request) {
            guard let request, let generatedFor else { return }
            let sources = plan.assistanceSources(scope: generatedFor.scope, constraints: generatedFor.constraints,
                                                nextAction: generatedFor.nextAction, existingBrief: generatedFor.existingBrief)
            do {
                let result = try await LocalAssistanceService.draftHandoff(sources: sources)
                try Task.checkCancellation()
                guard self.request == request else { return }
                suggestion = result
                self.request = nil
            } catch {
                guard self.request == request, !Task.isCancelled else { return }
                message = error.localizedDescription
                self.request = nil
            }
        }
        .onChange(of: context) { _, _ in reset() }
    }

    private func start() {
        guard context.scope.selected.count <= LocalAssistanceService.maximumSources else {
            message = "Choose up to \(LocalAssistanceService.maximumSources) items for a local draft."
            return
        }
        if let reason = LocalAssistanceService.unavailableReason {
            message = reason
            return
        }
        message = nil
        generatedFor = context
        request = UUID()
    }

    private func reset() {
        request = nil
        generatedFor = nil
        suggestion = nil
        message = nil
    }
}
