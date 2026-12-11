import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// User-editable, local handoff for a particular saved revision. No tool is contacted.
struct AIWorkHandoffDraft {
    var deliverable: String
    var context: String
    var version: String?
    var source: URL?
    var inputs: [String]
    var approval: String?
    var followingPrompt: String?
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
            Label(showsShortTitle ? "Handoff" : "Handoff…", systemImage: "square.and.arrow.up")
        }
            .accessibilityLabel("Handoff")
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
    @AppStorage(LocalAssistancePreference.enabledKey) private var assistanceEnabled = false
    @State private var exporting = false
    @State private var includeBrief = true
    @State private var addingFiles = false
    @State private var additionTask: Task<Void, Never>?
    @State private var savedPicker: HandoffSavedPickerRequest?
    @State private var activePresentation: UUID?
    let candidates: [HandoffExportCandidate]
    let loadAvailableCandidates: @MainActor () -> [HandoffExportCandidate]
    let scope: String
    let exported: (URL) -> Void
    let copy: (String) throws -> Void
    let close: () -> Void
    private let saveArchive: SaveArchive

    init(draft: AIWorkHandoffDraft, copy: @escaping (String) throws -> Void, close: @escaping () -> Void,
         candidates: [HandoffExportCandidate] = [], loadAvailableCandidates: @escaping @MainActor () -> [HandoffExportCandidate] = { [] },
         scope: String = "Chosen version",
         exported: @escaping (URL) -> Void = { _ in },
         saveArchive: @escaping SaveArchive = AIWorkHandoffView.saveReviewedArchive) {
        _draft = State(initialValue: draft)
        _preview = State(initialValue: !candidates.isEmpty)
        self.copy = copy
        self.close = close
        self.candidates = candidates
        self.loadAvailableCandidates = loadAvailableCandidates
        self.scope = scope
        self.exported = exported
        self.saveArchive = saveArchive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Handoff").font(.title2.bold())
            if draft.deliverable != "Handoff & export" && draft.deliverable != "Handoff" {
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
                fileReview
                if assistanceEnabled, let plan {
                    HandoffAssistance(plan: plan, context: .init(scope: briefScope, constraints: draft.constraints,
                        nextAction: draft.nextQuestion, existingBrief: briefField.wrappedValue)) { suggestion in
                        assistedBriefs[briefScope] = suggestion
                        preview = false
                    }.disabled(exporting)
                }
                Toggle("Include brief in handoff ZIP", isOn: $includeBrief)
                    .disabled(exporting)
                    .accessibilityIdentifier("handoff-include-brief")
                if preview {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(includeBrief ? "Brief" : "Brief · not included in ZIP").font(.headline)
                        Text(verbatim: reviewedText).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("ai-handoff-preview")
                    }
                    .padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line).allowsHitTesting(false))
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Purpose and context").font(.headline)
                        TextEditor(text: briefField).font(.body).frame(minHeight: 62)
                            .accessibilityLabel("Brief").accessibilityIdentifier("ai-handoff-brief")
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.25)))
                        Text("Constraints to keep").font(.headline)
                        TextField("Optional", text: $draft.constraints, axis: .vertical).textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Constraints to keep").accessibilityIdentifier("ai-handoff-constraints")
                        Text("Next action").font(.headline)
                        TextField("What needs to happen next?", text: $draft.nextQuestion, axis: .vertical)
                            .textFieldStyle(.roundedBorder).accessibilityIdentifier("ai-handoff-next")
                        if showsAnchorContext, let prompt = draft.followingPrompt, draft.nextQuestion.isEmpty {
                            Button("Use the following prompt") { draft.nextQuestion = prompt }.buttonStyle(.link)
                                .accessibilityIdentifier("ai-handoff-use-following")
                        }
                        if showsAnchorContext && !draft.inputs.isEmpty {
                            Toggle("Include input descriptions (\(draft.inputs.count))", isOn: $draft.includeInputs)
                            Text("Input descriptions go in the brief. Select any files you want to include above.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if (showsAnchorContext && draft.approval != nil) ||
                            (plan?.items.contains { selected.contains($0.id) && $0.candidate.approval != nil } ?? false) {
                            Toggle("Include approval", isOn: $draft.includeApproval)
                        }
                        if showsAnchorContext && draft.source != nil { Toggle("Include source link", isOn: $draft.includeSource) }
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
                }.disabled(exporting || addingFiles || plan == nil)
                    .accessibilityIdentifier("ai-handoff-copy")
                if plan?.items.isEmpty == false {
                    Button(exporting ? "Saving…" : "Save ZIP…", action: exportFiles)
                        .disabled(exporting || addingFiles || plan == nil || selected.isEmpty)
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
                addingFiles = false
            }
            .onDisappear {
                activePresentation = nil
                additionTask?.cancel()
                additionTask = nil
            }
            .sheet(item: $savedPicker) { request in
                HandoffSavedFilePicker(candidates: request.candidates) { chosen in
                    savedPicker = nil
                    appendCandidates(chosen)
                } close: { savedPicker = nil }
            }
            .task {
                do {
                    let prepared = try await HandoffExportPlan.prepareForReview(candidates)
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
        Binding(get: { assistedBriefs[briefScope] ?? (showsAnchorContext ? draft.brief : "") }, set: { value in
            assistedBriefs[briefScope] = value
        })
    }

    private var showsAnchorContext: Bool {
        candidates.first.map { selected.contains($0.id) } ?? true
    }

    private var effectiveDraft: AIWorkHandoffDraft {
        var result = draft
        result.brief = briefField.wrappedValue
        if !showsAnchorContext {
            result.deliverable = "Handoff"
            result.context = ""
            result.version = nil
            result.source = nil
            result.inputs = []
            result.approval = nil
            result.followingPrompt = nil
        }
        return result
    }

    private var reviewedText: String {
        guard let plan else { return effectiveDraft.text }
        return plan.reviewedBrief(effectiveDraft.text, selected: selected, includeApproval: draft.includeApproval)
    }

    private var fileReview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let plan {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Files in this handoff").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(scope).font(.caption).foregroundStyle(Palette.muted)
                    Text((includeBrief ? "Handoff.txt and " : "") + "\(selected.count) selected \(selected.count == 1 ? "file" : "files")")
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("handoff-export-contents")
                }
                HStack {
                    Button("Add from DaBin…") {
                        let existing = Set(plan.items.map(\.id))
                        let available = loadAvailableCandidates().filter { !existing.contains($0.id) }
                        savedPicker = HandoffSavedPickerRequest(candidates: available)
                    }
                        .disabled(addingFiles || exporting)
                        .accessibilityIdentifier("handoff-add-saved")
                    Button("Add files…", action: chooseFiles)
                        .disabled(addingFiles || exporting)
                        .accessibilityIdentifier("handoff-add-files")
                    if addingFiles { ProgressView().controlSize(.small) }
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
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

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "Add files to the handoff"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        appendCandidates(panel.urls.map { HandoffExportCandidate(fileURL: $0) })
    }

    private func appendCandidates(_ additions: [HandoffExportCandidate]) {
        guard let current = plan, let presentation = activePresentation, !additions.isEmpty, !addingFiles, !exporting else { return }
        addingFiles = true
        error = nil
        let names = Set(current.items.compactMap { $0.entry?.name })
        additionTask = Task { @MainActor in
            defer {
                if activePresentation == presentation {
                    addingFiles = false
                    additionTask = nil
                }
            }
            do {
                let added = try await HandoffExportPlan.prepareForReview(additions, reserving: names)
                guard activePresentation == presentation else { return }
                plan = HandoffExportPlan(items: current.items + added.items)
                selected.formUnion(added.defaultSelection)
            } catch is CancellationError { }
            catch {
                if activePresentation == presentation { self.error = error.localizedDescription }
            }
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
        let entries = plan.entries(selected: selected, brief: effectiveDraft.text,
                                   includeApproval: draft.includeApproval, includeBrief: includeBrief)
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
        panel.title = "Save handoff"
        let includesBrief = entries.contains { $0.name == "Handoff.txt" }
        panel.message = (includesBrief ? "Handoff.txt and " : "") + "\(fileCount) selected \(fileCount == 1 ? "file" : "files")."
        guard panel.runModal() == .OK, let destination = panel.url else { return nil }
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        try await Task.detached(priority: .utility) { try ShelfExport.write(entries, to: destination) }.value
        return destination
    }
}

private struct HandoffSavedPickerRequest: Identifiable {
    let id = UUID()
    let candidates: [HandoffExportCandidate]
}

@MainActor private struct HandoffSavedFilePicker: View {
    let candidates: [HandoffExportCandidate]
    let add: ([HandoffExportCandidate]) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var selected = Set<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add files from DaBin").font(.title2.bold())
            TextField("Search files or projects", text: $query).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("handoff-saved-search")
            let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = candidates.filter { candidate in
                phrase.isEmpty || candidate.title.localizedStandardContains(phrase)
                    || (candidate.project?.localizedStandardContains(phrase) ?? false)
            }
            if matches.isEmpty {
                Text("No matching files.").foregroundStyle(Palette.muted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(matches) { candidate in
                            Button {
                                if selected.contains(candidate.id) { selected.remove(candidate.id) }
                                else { selected.insert(candidate.id) }
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: selected.contains(candidate.id) ? "checkmark.circle.fill" : "circle")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: candidate.title).lineLimit(2)
                                        if let project = candidate.project { Text(verbatim: project).font(.caption).foregroundStyle(Palette.muted) }
                                        if let problem = candidate.unavailable { Text(verbatim: problem).font(.caption).foregroundStyle(Palette.muted) }
                                    }
                                    Spacer(minLength: 0)
                                }.frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .disabled(candidate.unavailable != nil)
                            .accessibilityLabel(candidate.title)
                            .accessibilityValue(selected.contains(candidate.id) ? "Selected" : "Not selected")
                            .accessibilityIdentifier("handoff-saved-file-" + candidate.id.uuidString)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Add files") { add(candidates.filter { selected.contains($0.id) }) }
                    .disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("handoff-saved-add")
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        }.padding(18).frame(minWidth: 326, idealWidth: 480, minHeight: 280, idealHeight: 450)
            .background(Palette.surface).daBinBubbleMenuHost()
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
                if included {
                    Button("Remove from handoff") { included = false }
                        .buttonStyle(.link).disabled(exporting)
                        .accessibilityLabel("Remove \(filename) from handoff")
                        .accessibilityIdentifier("handoff-remove-file-" + item.id.uuidString)
                }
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
        }, close: close, candidates: candidates, loadAvailableCandidates: {
            state.activeCaptures.filter { $0.attachmentRelativePath != nil || AIWorkFileRetention(capture: $0).isFileOutput }
                .map { HandoffExportCandidate(capture: $0, store: state.store) }
        }, scope: scope, exported: { _ in
            state.status = AppStatusMessage(text: "Reviewed files exported.", severity: .success)
        })
    }
}
