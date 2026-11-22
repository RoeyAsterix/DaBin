import SwiftUI

/// References typed into the producing prompt are distinct from attachments and from
/// the user's assertion that another saved revision was used to make this item.
enum AIWorkInputs {
    private static let makeLink = try! NSRegularExpression(
        pattern: #"https://(?:www\.)?figma\.com/make/[^\s<>()\[\]"']+"#,
        options: [.caseInsensitive])

    static func figmaReferences(in work: AIWorkMetadata) -> [URL] {
        guard !work.isFigmaLinkOnly, work.prompt.localizedCaseInsensitiveContains("figma.com/make/") else { return [] }
        let text = work.prompt as NSString
        var seen = Set<URL>()
        var results: [URL] = []
        makeLink.enumerateMatches(in: work.prompt, range: NSRange(location: 0, length: text.length)) { match, _, _ in
            guard let match else { return }
            let candidate = text.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!"))
            if let file = FigmaMakeImport.editorFile(candidate), seen.insert(file.locationURL).inserted {
                results.append(file.locationURL)
            }
        }
        return results
    }

    static func title(_ item: Capture) -> String {
        if let path = item.aiWork?.path { return (path as NSString).lastPathComponent }
        return item.originalFilename ?? item.title
    }

    static func description(_ item: Capture) -> String {
        [item.aiWork?.source, item.projectName, item.capturedAt.formatted(date: .abbreviated, time: .standard)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

@MainActor struct AIWorkInputsButton: View {
    let state: AppState
    @ObservedObject var item: Capture
    let openInput: (Capture) -> Void
    @State private var presented = false
    @State private var destination: UUID?

    var body: some View {
        Button {
            presented = true
        } label: {
            let count = item.aiWork.map { work in
                (work.confirmedInputIDs?.count ?? 0) + (work.recordedInputNames?.count ?? 0)
                    + AIWorkInputs.figmaReferences(in: work).count
            } ?? 0
            Label(count == 0 ? "Inputs…" : "Inputs (\(count))", systemImage: "link")
        }
        .accessibilityIdentifier("ai-work-inputs-" + item.id.uuidString)
        .sheet(isPresented: $presented, onDismiss: {
            if let destination, let input = state.store.currentCapture(id: destination) { openInput(input) }
            destination = nil
        }) {
            AIWorkInputsView(state: state, item: item) { input in
                destination = input?.id
                presented = false
            }
        }
    }
}

@MainActor private struct AIWorkInputsView: View {
    let state: AppState
    @ObservedObject var item: Capture
    @ObservedObject private var store: CaptureStore
    let close: (Capture?) -> Void
    @State private var picking = false
    @State private var query = ""
    @State private var problem: String?

    init(state: AppState, item: Capture, close: @escaping (Capture?) -> Void) {
        self.state = state
        self.item = item
        store = state.store
        self.close = close
    }

    private var candidates: [Capture] {
        let confirmed = Set(item.aiWork?.confirmedInputIDs ?? [])
        return state.activeCaptures.filter { other in
            guard other.id != item.id, !confirmed.contains(other.id) else { return false }
            return query.isEmpty || [AIWorkInputs.title(other), other.title, other.projectName, other.aiWork?.source,
                                     other.aiWork?.path, other.aiWork?.threadTitle, other.aiWork?.prompt]
                .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(picking ? "Link an input card" : "Inputs").font(.title2.bold())
                Spacer()
                Button("Done") { close(nil) }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("ai-input-done")
            }
            Text(verbatim: AIWorkInputs.title(item)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            if picking {
                TextField("Find a file, prompt, or project", text: $query).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("ai-input-search")
                let matches = candidates
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if matches.isEmpty { Text("No matching cards.").foregroundStyle(.secondary) }
                        ForEach(matches) { other in
                            Button {
                                do {
                                    try store.linkAIInput(other, to: item)
                                    problem = nil
                                    picking = false
                                } catch { problem = error.localizedDescription }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: AIWorkInputs.title(other)).fontWeight(.medium).lineLimit(2)
                                    Text(verbatim: AIWorkInputs.description(other)).font(.caption).foregroundStyle(.secondary)
                                    if let prompt = other.aiWork?.prompt {
                                        Text(verbatim: prompt).font(.caption).lineLimit(1)
                                    }
                                }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("ai-input-candidate-" + other.id.uuidString)
                            Divider()
                        }
                    }
                }
                Button("Back to inputs") { picking = false; problem = nil }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let work = item.aiWork {
                            let ids = work.confirmedInputIDs ?? []
                            let names = work.recordedInputNames ?? []
                            let references = AIWorkInputs.figmaReferences(in: work)
                            if ids.isEmpty && names.isEmpty && references.isEmpty {
                                Text("Link the brief, reference, or earlier file version used to make this item.")
                                    .foregroundStyle(.secondary)
                            }
                            if !names.isEmpty {
                                Text("Attached to the prompt").font(.headline)
                                ForEach(names, id: \.self) { Text(verbatim: $0).textSelection(.enabled) }
                            }
                            if !references.isEmpty {
                                Text("Referenced in the prompt").font(.headline)
                                ForEach(references, id: \.self) { url in
                                    Link(url.absoluteString, destination: url).lineLimit(2)
                                }
                            }
                            if !ids.isEmpty {
                                Text("Linked by you").font(.headline)
                                ForEach(ids, id: \.self) { id in
                                    HStack {
                                        if let input = store.currentCapture(id: id) {
                                            Button { close(input) } label: {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(verbatim: AIWorkInputs.title(input)).lineLimit(2)
                                                    Text(verbatim: AIWorkInputs.description(input)).font(.caption)
                                                }
                                            }.buttonStyle(.link)
                                        } else {
                                            Text("Input card unavailable").foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button {
                                            do { try store.unlinkAIInput(id, from: item); problem = nil }
                                            catch { problem = error.localizedDescription }
                                        } label: { Image(systemName: "minus.circle") }
                                        .accessibilityLabel("Remove input link").help("Remove input link")
                                    }
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Link an input card…") { query = ""; picking = true }
                    .accessibilityIdentifier("ai-input-add")
            }
            if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(Palette.task) }
        }.padding(18).frame(minWidth: 326, idealWidth: 455, minHeight: 260, idealHeight: 370)
    }
}
