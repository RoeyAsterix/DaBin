import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// User-editable, local handoff for a particular saved revision. No tool is contacted.
struct AIWorkHandoffDraft {
    let deliverable: String
    let context: String
    let version: String?
    let source: URL?
    let inputs: [String]
    let approval: String?
    let followingPrompt: String?
    var brief: String
    var constraints = ""
    var nextQuestion = ""
    var includeInputs = false
    var includeApproval = true
    var includeSource = false

    init(title: String, context: String) {
        deliverable = title
        self.context = context
        version = nil
        source = nil
        inputs = []
        approval = nil
        followingPrompt = nil
        brief = ""
    }

    @MainActor init?(item: Capture, versionNumber: Int?, store: CaptureStore) {
        guard let work = item.aiWork else { return nil }
        deliverable = AIWorkInputs.title(item)
        context = [item.projectName, work.source, item.capturedAt.formatted(date: .abbreviated, time: .standard)]
            .compactMap { $0 }.joined(separator: " · ")
        if let path = work.path {
            let revision = versionNumber.map { "Version " + String($0) }
            version = [path, revision].compactMap { $0 }.joined(separator: " · ")
        } else { version = nil }
        brief = work.isFigmaLinkOnly ? "" : work.prompt
        followingPrompt = work.followingPrompt
        source = work.sourceDeliverableURL ?? work.sourceConversationURL
        let recorded = (work.recordedInputNames ?? []).map { "Attached to the prompt: " + $0 }
        let linked = (work.confirmedInputIDs ?? []).compactMap { id -> String? in
            guard let input = store.currentCapture(id: id) else { return "Linked input unavailable. File excluded." }
            return "Linked by you: " + AIWorkInputs.title(input) + " (" + AIWorkInputs.description(input) + ")"
        }
        let references = AIWorkInputs.figmaReferences(in: work).map { "Referenced in the prompt: " + $0.absoluteString }
        inputs = recorded + references + linked
        if let mark = item.aiApproval {
            approval = mark.reason.flatMap { $0.isEmpty ? nil : $0 } ?? "Approved"
        } else { approval = nil }
    }

    var text: String {
        var sections = [deliverable, context]
        if let version { sections.append(version) }
        func add(_ heading: String, _ content: String) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { sections.append(heading + "\n" + trimmed) }
        }
        add("Brief", brief)
        if includeApproval, let approval { add("Approval", approval) }
        add("Constraints to keep", constraints)
        if includeInputs { add("Inputs", inputs.joined(separator: "\n")) }
        add("Next action", nextQuestion)
        if includeSource, let source { add("Source", source.absoluteString) }
        return sections.joined(separator: "\n\n")
    }

    @MainActor static func fileCandidates(item: Capture, store: CaptureStore) -> [HandoffExportCandidate] {
        var candidates = [HandoffExportCandidate(capture: item, store: store)]
        var seen = Set([item.id])
        for id in item.aiWork?.confirmedInputIDs ?? [] where seen.insert(id).inserted {
            if let input = store.currentCapture(id: id) {
                candidates.append(HandoffExportCandidate(capture: input, store: store, selected: false))
            } else { candidates.append(HandoffExportCandidate(missingID: id)) }
        }
        return candidates
    }
}

@MainActor struct AIWorkHandoffButton: View {
    let state: AppState
    let item: Capture
    let version: Int?
    var showsShortTitle = false
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            Label(showsShortTitle ? "Handoff" : "Handoff & export…", systemImage: "square.and.arrow.up")
        }
            .accessibilityLabel("Handoff & export")
            .accessibilityIdentifier("ai-work-handoff-" + item.id.uuidString)
            .sheet(isPresented: $editing) {
                if let draft = AIWorkHandoffDraft(item: item, versionNumber: version, store: state.store) {
                    HandoffExportReview(state: state, title: "Handoff & export",
                        scope: "Chosen version and inputs you select",
                        candidates: AIWorkHandoffDraft.fileCandidates(item: item, store: state.store),
                        draft: draft, close: { editing = false })
                }
            }
    }
}

@MainActor struct AIWorkHandoffView: View {
    typealias SaveArchive = @MainActor ([ShelfExportEntry], Int) async throws -> URL?

    @State private var draft: AIWorkHandoffDraft
    @State private var preview: Bool
    @State private var error: String?
    @State private var plan: HandoffExportPlan?
    @State private var selected = Set<UUID>()
    @State private var assistedBriefs = HandoffScopedBriefs()
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = true
    @State private var exporting = false
    @State private var activePresentation: UUID?
    let candidates: [HandoffExportCandidate]
    let scope: String
    let exported: (URL) -> Void
    let copy: (String) throws -> Void
    let close: () -> Void
    private let saveArchive: SaveArchive

    init(draft: AIWorkHandoffDraft, copy: @escaping (String) throws -> Void, close: @escaping () -> Void,
         candidates: [HandoffExportCandidate] = [], scope: String = "Chosen version",
         exported: @escaping (URL) -> Void = { _ in },
         saveArchive: @escaping SaveArchive = AIWorkHandoffView.saveReviewedArchive) {
        _draft = State(initialValue: draft)
        _preview = State(initialValue: !candidates.isEmpty)
        self.copy = copy
        self.close = close
        self.candidates = candidates
        self.scope = scope
        self.exported = exported
        self.saveArchive = saveArchive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Handoff & export").font(.title2.bold())
            if draft.deliverable != "Handoff & export" {
                Text(verbatim: draft.deliverable).font(.headline).lineLimit(2)
            }
            if !candidates.isEmpty {
                Text("Copy the brief to continue the work, or save a ZIP with the files you select.")
                    .font(.subheadline).foregroundStyle(Palette.muted)
            }
            Picker("Handoff view", selection: $preview) {
                Text("Preview").tag(true)
                Text("Edit brief").tag(false)
            }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Handoff view")
            ScrollView {
              VStack(alignment: .leading, spacing: 14) {
                if !candidates.isEmpty { fileReview }
                if assistanceEnabled, let plan {
                    HandoffAssistance(plan: plan, context: .init(scope: briefScope, constraints: draft.constraints,
                        nextAction: draft.nextQuestion, existingBrief: briefField.wrappedValue)) { suggestion in
                        assistedBriefs[briefScope] = suggestion
                        preview = false
                    }.disabled(exporting)
                }
                if preview {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(candidates.isEmpty ? "Brief" : "Handoff.txt").font(.headline)
                        Text(verbatim: reviewedText).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("ai-handoff-preview")
                    }
                    .padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line).allowsHitTesting(false))
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Prompt excerpt / brief").font(.headline)
                        TextEditor(text: briefField).font(.body).frame(minHeight: 62)
                            .accessibilityLabel("Brief").accessibilityIdentifier("ai-handoff-brief")
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.25)))
                        Text("Constraints to keep").font(.headline)
                        TextField("Optional", text: $draft.constraints, axis: .vertical).textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Constraints to keep").accessibilityIdentifier("ai-handoff-constraints")
                        Text("Next action").font(.headline)
                        TextField("What needs to happen next?", text: $draft.nextQuestion, axis: .vertical)
                            .textFieldStyle(.roundedBorder).accessibilityIdentifier("ai-handoff-next")
                        if let prompt = draft.followingPrompt, draft.nextQuestion.isEmpty {
                            Button("Use the following prompt") { draft.nextQuestion = prompt }.buttonStyle(.link)
                                .accessibilityIdentifier("ai-handoff-use-following")
                        }
                        if !draft.inputs.isEmpty {
                            Toggle("Include input descriptions (\(draft.inputs.count))", isOn: $draft.includeInputs)
                            Text("Input descriptions go in the brief. Select any files you want to include above.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if draft.approval != nil { Toggle("Include approval", isOn: $draft.includeApproval) }
                        if draft.source != nil { Toggle("Include source link", isOn: $draft.includeSource) }
                    }
                }
              }.padding(1)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let error { Text(verbatim: error).font(.caption).foregroundStyle(Palette.task) }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction).disabled(exporting)
                    .accessibilityIdentifier("ai-handoff-cancel")
                Button("Copy brief") {
                    do { try copy(reviewedText); close() } catch { self.error = error.localizedDescription }
                }.disabled(exporting || (!candidates.isEmpty && plan == nil))
                    .accessibilityIdentifier("ai-handoff-copy")
                if !candidates.isEmpty {
                    Button(exporting ? "Saving…" : "Save ZIP…", action: exportFiles)
                        .disabled(exporting || plan == nil || selected.isEmpty)
                        .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                        .keyboardShortcut(.defaultAction).accessibilityIdentifier("ai-handoff-export")
                }
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        }.padding(18).frame(minWidth: 326, idealWidth: 490, minHeight: 340, idealHeight: 620)
            .background(Palette.surface)
            .daBinBubbleMenuHost()
            .onAppear {
                activePresentation = UUID()
                exporting = false
            }
            .onDisappear { activePresentation = nil }
            .task {
                guard !candidates.isEmpty else { return }
                let worker = Task.detached(priority: .utility) { try HandoffExportPlan.prepare(candidates) }
                do {
                    let prepared = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    plan = prepared
                    selected = prepared.defaultSelection
                } catch is CancellationError { }
                catch { self.error = error.localizedDescription }
            }
    }

    private var briefScope: HandoffBriefScope {
        HandoffBriefScope(selected: selected, includeApproval: draft.includeApproval)
    }

    private var briefField: Binding<String> {
        Binding(get: { assistedBriefs[briefScope] ?? draft.brief }, set: { value in
            if assistedBriefs[briefScope] != nil { assistedBriefs[briefScope] = value }
            else { draft.brief = value }
        })
    }

    private var effectiveDraft: AIWorkHandoffDraft {
        var result = draft
        result.brief = briefField.wrappedValue
        return result
    }

    private var reviewedText: String {
        guard let plan else { return effectiveDraft.text }
        return effectiveDraft.text + "\n\nFiles reviewed\n" + plan.summary(selected: selected, includeApproval: draft.includeApproval)
    }

    private var fileReview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let plan {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ZIP contents").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(scope).font(.caption).foregroundStyle(Palette.muted)
                    Text("Handoff.txt and \(selected.count) selected \(selected.count == 1 ? "file" : "files")")
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("handoff-export-contents")
                }
                let columns = plan.items.count == 1 ? [GridItem(.flexible(), alignment: .topLeading)]
                    : [GridItem(.adaptive(minimum: 136), spacing: 10, alignment: .topLeading)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(plan.items) { item in
                        HandoffFileTile(item: item, includeApproval: draft.includeApproval, exporting: exporting,
                            included: Binding(get: { selected.contains(item.id) }, set: { included in
                                if included { selected.insert(item.id) } else { selected.remove(item.id) }
                            }), openCopy: openReviewCopy)
                    }
                }
            } else { ProgressView("Checking and saving the review copies…").controlSize(.small) }
        }
    }

    private func openReviewCopy(_ snapshot: OutgoingFileSnapshot, expected: OriginalVerification) {
        guard let presentation = activePresentation else { return }
        Task { @MainActor in
            do {
                // The external editor receives its own verified copy, so edits cannot change the reviewed ZIP.
                let copy = try await Task.detached(priority: .userInitiated) {
                    try OutgoingFileSnapshot.prepare(source: snapshot.url, expected: expected)
                }.value
                guard activePresentation == presentation else { return }
                if case .revealAfterOpenFailed = await AIWorkFileOpenPolicy.present(copy.url),
                   activePresentation == presentation {
                    error = "The review copy could not be opened. Showing it in Finder."
                }
            } catch {
                if activePresentation == presentation { self.error = error.localizedDescription }
            }
        }
    }

    private func exportFiles() {
        guard let plan, let presentation = activePresentation, !selected.isEmpty, !exporting else { return }
        let entries = plan.entries(selected: selected, brief: effectiveDraft.text, includeApproval: draft.includeApproval)
        let count = selected.count
        exporting = true
        error = nil
        Task { @MainActor in
            guard activePresentation == presentation else { return }
            defer {
                if activePresentation == presentation { exporting = false }
                // The accepted export owns the review copies even if its sheet goes away.
                withExtendedLifetime(plan) { }
            }
            do {
                guard let destination = try await saveArchive(entries, count) else { return }
                exported(destination)
                if activePresentation == presentation { close() }
            } catch {
                if activePresentation == presentation { self.error = error.localizedDescription }
            }
        }
    }

    static func saveReviewedArchive(_ entries: [ShelfExportEntry], fileCount: Int) async throws -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "DaBin-Handoff.zip"
        panel.title = "Export reviewed files"
        panel.message = "Handoff.txt and \(fileCount) selected \(fileCount == 1 ? "file" : "files")."
        guard panel.runModal() == .OK, let destination = panel.url else { return nil }
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        try await Task.detached(priority: .utility) { try ShelfExport.write(entries, to: destination) }.value
        return destination
    }
}

@MainActor private struct HandoffFileTile: View {
    let item: HandoffExportPlan.Item
    let includeApproval: Bool
    let exporting: Bool
    @Binding var included: Bool
    let openCopy: (OutgoingFileSnapshot, OriginalVerification) -> Void
    @Environment(\.daBinAccent) private var accent
    @State private var rendered: AIWorkRenderedFile?

    private var filename: String { item.entry?.name ?? item.candidate.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            thumbnail
            Toggle(isOn: $included) {
                Text(verbatim: filename).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
            }
            .disabled(item.entry == nil || exporting)
            .accessibilityIdentifier("handoff-file-" + item.id.uuidString)
            if let problem = item.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(included ? "Included in ZIP" : "Excluded from ZIP").foregroundStyle(Palette.muted)
                if includeApproval && included, let approval = item.candidate.approval {
                    Label(approval, systemImage: "checkmark.seal.fill").foregroundStyle(Palette.completed)
                }
                if let snapshot = item.snapshot, let expected = item.entry?.expected {
                    let opensDocument = AIWorkFileOpenPolicy.canOpenAsDocument(snapshot.url)
                    Button(opensDocument ? "Open copy" : "Show copy in Finder") { openCopy(snapshot, expected) }
                        .buttonStyle(.link).accessibilityIdentifier("handoff-open-" + item.id.uuidString)
                }
            }
        }
        .font(.caption).padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(included ? accent.opacity(0.70) : Palette.line)
            .allowsHitTesting(false))
        .task(id: item.id) {
            guard let snapshot = item.snapshot, let expected = item.entry?.expected else { return }
            let result = await AIWorkConversationRenderer.shared.renderReviewedCopy(snapshot, expected: expected, name: filename)
            guard !Task.isCancelled else { return }
            rendered = result
        }
    }

    private var textExcerpt: String? {
        if case .text(let text, let truncated) = rendered, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text + (truncated ? "…" : "")
        }
        if let text = item.entry?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(text.prefix(360))
        }
        return nil
    }

    private var previewKind: String {
        if case .image = rendered { return "Thumbnail" }
        return textExcerpt == nil ? "File icon" : "Text excerpt"
    }

    private var thumbnail: some View {
        ZStack {
            Palette.soft
            if case .image(let frame, _) = rendered {
                Image(decorative: frame.image, scale: 1).resizable().interpolation(.high).scaledToFit()
            } else if let text = textExcerpt {
                Text(verbatim: text).font(.caption).lineLimit(4).padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Image(systemName: item.problem == nil ? kindSymbol(CaptureClassifier.fileKind(filename: filename)) : "doc.badge.ellipsis")
                    .font(.title).foregroundStyle(Palette.muted)
            }
        }
        .frame(height: 94).frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of \(filename)").accessibilityValue(previewKind)
        .accessibilityIdentifier("handoff-thumbnail-" + item.id.uuidString)
    }
}

@MainActor struct HandoffExportReview: View {
    let state: AppState
    let title: String
    let scope: String
    let candidates: [HandoffExportCandidate]
    var draft: AIWorkHandoffDraft? = nil
    let close: () -> Void

    var body: some View {
        AIWorkHandoffView(draft: draft ?? AIWorkHandoffDraft(title: title, context: scope), copy: { text in
            try WorkspaceClipboard.write(text)
            state.status = AppStatusMessage(text: "Handoff copied.", severity: .success)
        }, close: close, candidates: candidates, scope: scope, exported: { _ in
            state.status = AppStatusMessage(text: "Reviewed files exported.", severity: .success)
        })
    }
}
