import SwiftUI
import UniformTypeIdentifiers

struct AIWorkLineDiff: Sendable {
    struct Edit: Equatable, Identifiable, Sendable {
        let inserted: Bool
        let number: Int
        let text: String
        var id: String { (inserted ? "+" : "−") + String(number) }
    }

    let edits: [Edit]
    let added: Int
    let removed: Int
    let finalNewlineChange: String?

    /// Trim common ends before asking Swift for the edit script. A large wholesale
    /// rewrite can otherwise require quadratic work. Counts cover every change,
    /// while the sheet renders a bounded number of rows.
    static func compare(_ earlier: String, _ selected: String) -> Self? {
        func lines(_ text: String) -> ([Substring], Bool) {
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            guard !normalized.isEmpty else { return ([], false) }
            var result = normalized.split(separator: "\n", omittingEmptySubsequences: false)
            let terminated = normalized.last == "\n"
            if terminated { result.removeLast() }
            return (result, terminated)
        }
        let (old, oldNewline) = lines(earlier), (new, newNewline) = lines(selected)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var oldEnd = old.count, newEnd = new.count
        while oldEnd > prefix, newEnd > prefix, old[oldEnd - 1] == new[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        let oldMiddle = old[prefix..<oldEnd], newMiddle = new[prefix..<newEnd]
        var removals = IndexSet(), insertions = IndexSet()
        if oldMiddle.isEmpty {
            insertions.insert(integersIn: prefix..<newEnd)
        } else if newMiddle.isEmpty {
            removals.insert(integersIn: prefix..<oldEnd)
        } else {
            guard max(oldMiddle.count, newMiddle.count) <= 10_000,
                  oldMiddle.count <= 1_000_000 / newMiddle.count, !Task.isCancelled else { return nil }
            for change in newMiddle.difference(from: oldMiddle) {
                switch change {
                case .remove(let offset, _, _): removals.insert(prefix + offset)
                case .insert(let offset, _, _): insertions.insert(prefix + offset)
                }
            }
        }
        var edits: [Edit] = []
        var i = prefix, j = prefix
        while (i < oldEnd || j < newEnd) && edits.count < 300 {
            if removals.contains(i) {
                edits.append(Edit(inserted: false, number: i + 1, text: String(old[i])))
                i += 1
            } else if insertions.contains(j) {
                edits.append(Edit(inserted: true, number: j + 1, text: String(new[j])))
                j += 1
            } else {
                i += 1
                j += 1
            }
        }
        let newline = oldNewline == newNewline ? nil : (newNewline ? "Added final line break." : "Removed final line break.")
        return Self(edits: edits, added: insertions.count, removed: removals.count, finalNewlineChange: newline)
    }
}

struct AIWorkFileComparison: Sendable {
    let earlier: AIWorkRenderedFile?
    let selected: AIWorkRenderedFile?
    let identical: Bool
    let diff: AIWorkLineDiff?

    static func load(earlier oldFile: AIWorkConversationFile?, selected newFile: AIWorkConversationFile?) async -> Self {
        let old = await snapshot(oldFile), new = await snapshot(newFile)
        let identical = old?.available == true && new?.available == true && oldFile?.verification == newFile?.verification
        var diff: AIWorkLineDiff?
        if !identical, case .text(let a, false) = old, case .text(let b, false) = new {
            diff = AIWorkLineDiff.compare(a, b)
        }
        return Self(earlier: old, selected: new, identical: identical, diff: diff)
    }

    private static func snapshot(_ file: AIWorkConversationFile?) async -> AIWorkRenderedFile? {
        guard let file, !Task.isCancelled else { return nil }
        let renderer = AIWorkConversationRenderer.shared
        let ext = (file.name as NSString).pathExtension.lowercased()
        guard file.kind == .text || ext == "md" || ext == "markdown"
                || UTType(filenameExtension: ext)?.conforms(to: .text) == true else {
            return await renderer.render(file, expanded: true)
        }
        guard let data = await renderer.verifiedBytes(for: file) else { return .unavailable }
        guard data.count <= 512 * 1024 else { return .text("", truncated: true) }
        let text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else {
            text = String(data: data, encoding: .utf8)
        }
        guard let text, !text.contains("\0") else { return .file }
        return .text(text, truncated: false)
    }
}

@MainActor struct AIWorkCompareButton: View {
    let state: AppState
    let capture: Capture
    let history: AIWorkThreadHistory
    @State private var showing = false

    var body: some View {
        if history.hasEarlierComparison(for: capture) {
            Button("What changed?") { showing = true }
                .accessibilityIdentifier("ai-work-compare-" + capture.id.uuidString)
                .sheet(isPresented: $showing) {
                    AIWorkVersionComparisonView(state: state, store: state.store, capture: capture, history: history,
                                                records: history.earlierRecords(for: capture))
                }
        }
    }
}

@MainActor struct AIWorkVersionComparisonView: View {
    let state: AppState
    @ObservedObject var store: CaptureStore
    let capture: Capture
    let history: AIWorkThreadHistory
    let records: [Capture]
    @Environment(\.dismiss) private var dismiss
    @State private var choice: UUID?

    private struct Pair: Equatable {
        let earlierID: UUID
        let selectedID: UUID
        let earlier: AIWorkConversationFile?
        let selected: AIWorkConversationFile?
    }
    @State private var loaded: (Pair, AIWorkFileComparison)?

    var body: some View {
        let available = records.compactMap { store.currentCapture(id: $0.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What changed?").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("ai-work-compare-done")
            }
            if let selected = store.currentCapture(id: capture.id),
               let old = available.first(where: { $0.id == choice }) ?? available.first {
                Text(verbatim: selected.aiWork?.path ?? selected.title).font(.headline).lineLimit(2).truncationMode(.middle)
                Picker("Compare with", selection: Binding(get: { old.id }, set: { choice = $0 })) {
                    ForEach(available, id: \.id) { item in Text(verbatim: label(item)).tag(item.id) }
                }.pickerStyle(.menu).accessibilityIdentifier("ai-work-compare-picker")
                Divider()
                let pair = Pair(earlierID: old.id, selectedID: selected.id,
                                earlier: AIWorkConversationFile(store: store, item: old),
                                selected: AIWorkConversationFile(store: store, item: selected))
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let work = selected.aiWork, !work.isFigmaLinkOnly {
                            Text("Prompt for the selected exchange").font(.headline)
                            Text(verbatim: work.prompt).textSelection(.enabled)
                        }
                        if let (key, result) = loaded, key == pair {
                            Divider()
                            HStack(alignment: .top, spacing: 12) {
                                revision("Earlier", item: old, snapshot: result.earlier)
                                Divider()
                                revision("Selected", item: selected, snapshot: result.selected)
                            }
                            difference(result)
                        } else { ProgressView("Reading saved versions…").controlSize(.small) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.task(id: pair) {
                    let result = await AIWorkFileComparison.load(earlier: pair.earlier, selected: pair.selected)
                    if !Task.isCancelled { loaded = (pair, result) }
                }
            } else {
                Text("These records are no longer available in the archive.")
                Spacer()
            }
        }
        .padding(16)
        .frame(minWidth: 340, idealWidth: 650, minHeight: 300, idealHeight: 500)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-work-comparison")
    }

    private func label(_ item: Capture) -> String {
        let name = history.version(for: item).map { "Version \($0)" }
            ?? (item.aiWork?.operation == "referenced" ? "File reference" : "Recorded save")
        return name + " · " + item.capturedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private func revision(_ heading: String, item: Capture, snapshot: AIWorkRenderedFile?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading).font(.headline)
            Text(verbatim: label(item)).font(.caption).foregroundStyle(Palette.muted)
            switch snapshot {
            case .image(let preview, let pages):
                Image(decorative: preview.image, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 240)
                    .accessibilityLabel(heading + " preview")
                if pages > 1 { Text("Page 1 of \(pages)").font(.caption) }
            case nil:
                Text("No historical file was saved for this exchange.").font(.callout)
            case .unavailable:
                Text("The saved file is missing or could not be verified.").font(.callout)
            default: EmptyView()
            }
            if snapshot?.available == true {
                Button("Open saved version") { state.openOriginal(item) }.buttonStyle(.link)
                    .accessibilityLabel("Open " + heading.lowercased() + " saved version")
            }
        }.frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func difference(_ comparison: AIWorkFileComparison) -> some View {
        if comparison.identical {
            Label("The saved files are identical.", systemImage: "equal.circle")
        } else if let diff = comparison.diff {
            if diff.added == 0 && diff.removed == 0 && diff.finalNewlineChange == nil {
                Text("The text lines match. The saved files have different bytes.")
            } else {
                Text("\(diff.added) added · \(diff.removed) removed").font(.headline)
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(diff.edits) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.id).fontWeight(.semibold)
                            let preview = line.text.prefix(1_024)
                            Text(verbatim: line.text.isEmpty ? " " : String(preview) + (preview.endIndex < line.text.endIndex ? "… [line shortened]" : ""))
                                .textSelection(.enabled)
                        }
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                        .background((line.inserted ? Color.green : Color.red).opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                        .accessibilityElement(children: .combine)
                    }
                }.accessibilityIdentifier("ai-work-comparison-diff")
                if let newline = diff.finalNewlineChange { Text(newline).font(.caption) }
                if diff.edits.count < diff.added + diff.removed {
                    Text("Showing the first \(diff.edits.count) changed lines.").font(.caption)
                }
            }
        } else if comparison.earlier?.available == true && comparison.selected?.available == true {
            if case .text = comparison.earlier, case .text = comparison.selected {
                Text("The saved files differ. This edit exceeds the inline text comparison limit.")
            } else {
                Text("The saved files differ.").font(.callout)
            }
        }
    }
}
