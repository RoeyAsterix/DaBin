import Foundation

/// A review takes its membership from the visible selection, then holds private
/// copies so an edit or sync cannot change the files the user just reviewed.
struct HandoffExportCandidate: Sendable, Identifiable {
    let id: UUID
    let title: String
    let project: String?
    let approval: String?
    let source: URL?
    let text: String?
    let filename: String
    let promptExcerpt: String?
    let replyExcerpt: String?
    let expected: OriginalVerification?
    let unavailable: String?
    let selectedByDefault: Bool

    @MainActor init(capture: Capture, store: CaptureStore, selected: Bool = true) {
        id = capture.id
        promptExcerpt = capture.aiWork.flatMap { work in
            work.isFigmaLinkOnly ? nil : String(work.prompt.prefix(1600))
        }
        replyExcerpt = capture.aiWork?.assistantReply.map { String($0.prefix(700)) }
        title = AIWorkInputs.title(capture)
        project = capture.projectName
        approval = capture.aiApproval.map { "Approved " + $0.approvedAt.formatted(date: .abbreviated, time: .shortened) }
        let retained = AIWorkFileRetention(capture: capture)
        expected = retained.expectedVerification
        source = store.managedURL(for: capture)
        let isFile = capture.attachmentRelativePath != nil || retained.isFileOutput
        filename = ShelfExport.safeFilename(isFile
            ? capture.originalFilename ?? title : String(title.prefix(70)) + ".txt")
        text = isFile ? nil : WorkspaceQuery.plainText(capture) ?? capture.title
        if capture.deletedAt != nil {
            unavailable = "This card was removed. Restore it before exporting."
        } else if retained.isFileOutput && !retained.hasSavedCopy {
            unavailable = retained.detail
        } else if isFile && source == nil {
            unavailable = "The saved copy is missing from DaBin."
        } else { unavailable = nil }
        selectedByDefault = selected
    }

    init(missingID: UUID) {
        id = missingID
        promptExcerpt = nil
        replyExcerpt = nil
        title = "Linked input unavailable"
        project = nil
        approval = nil
        source = nil
        text = nil
        filename = "Unavailable.txt"
        expected = nil
        unavailable = "This linked input is no longer in DaBin. It will be excluded."
        selectedByDefault = false
    }

    init(fileURL: URL) {
        id = UUID()
        title = fileURL.lastPathComponent
        project = nil
        approval = nil
        source = fileURL
        text = nil
        filename = ShelfExport.safeFilename(fileURL.lastPathComponent)
        promptExcerpt = nil
        replyExcerpt = nil
        expected = nil
        unavailable = nil
        selectedByDefault = true
    }
}

struct HandoffExportPlan: Sendable {
    struct Item: Identifiable, Sendable {
        let candidate: HandoffExportCandidate
        let entry: ShelfExportEntry?
        let snapshot: OutgoingFileSnapshot?
        let problem: String?
        var id: UUID { candidate.id }
    }
    let items: [Item]

    static func prepare(_ candidates: [HandoffExportCandidate], reserving names: Set<String> = []) throws -> Self {
        var usedNames = Set(names.map { $0.lowercased() })
        usedNames.insert("handoff.txt")
        let items = try candidates.map { candidate -> Item in
            try Task.checkCancellation()
            if let problem = candidate.unavailable {
                return Item(candidate: candidate, entry: nil, snapshot: nil, problem: problem)
            }
            let base = OutgoingFileSnapshot.boundedFilename(candidate.filename)
            var name = base
            var suffix = 2
            while !usedNames.insert(name.lowercased()).inserted {
                name = OutgoingFileSnapshot.boundedFilename(base, suffix: " (\(suffix))")
                suffix += 1
            }
            do {
                if let source = candidate.source {
                    let access = source.startAccessingSecurityScopedResource()
                    defer { if access { source.stopAccessingSecurityScopedResource() } }
                    let snapshot = try OutgoingFileSnapshot.prepare(source: source, filename: name, expected: candidate.expected)
                    let verified = try OriginalFileStorage.verify(snapshot.url, checkingCancellation: true)
                    let entry = ShelfExportEntry(name: name, source: snapshot.url, text: nil, expected: verified)
                    return Item(candidate: candidate, entry: entry, snapshot: snapshot, problem: nil)
                }
                let entry = ShelfExportEntry(name: name, source: nil, text: candidate.text)
                return Item(candidate: candidate, entry: entry, snapshot: nil, problem: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return Item(candidate: candidate, entry: nil, snapshot: nil,
                            problem: "Saved copy unavailable. " + error.localizedDescription)
            }
        }
        try Task.checkCancellation()
        return Self(items: items)
    }

    static func prepareForReview(_ candidates: [HandoffExportCandidate], reserving names: Set<String> = []) async throws -> Self {
        let worker = Task.detached(priority: .utility) { try prepare(candidates, reserving: names) }
        return try await withTaskCancellationHandler {
            let plan = try await worker.value
            try Task.checkCancellation()
            return plan
        } onCancel: {
            worker.cancel()
        }
    }

    var defaultSelection: Set<UUID> {
        Set(items.filter { $0.entry != nil && $0.candidate.selectedByDefault }.map(\.id))
    }

    func summary(selected: Set<UUID>, includeApproval: Bool = true) -> String {
        items.compactMap { item -> String? in
            guard selected.contains(item.id), let entry = item.entry else { return nil }
            var lines = [item.candidate.title]
            if let project = item.candidate.project { lines.append("Project: " + project) }
            if includeApproval, let approval = item.candidate.approval { lines.append(approval) }
            lines.append("Included: " + entry.name)
            if let verification = entry.expected { lines.append("Saved copy SHA-256: " + verification.sha256) }
            if let prompt = item.candidate.promptExcerpt, !prompt.isEmpty {
                lines.append("Recorded prompt (excerpt): " + prompt)
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Preview, copying and the ZIP share the same outgoing brief. Unavailable
    /// items still carry their explanations on the local review tiles.
    func reviewedBrief(_ brief: String, selected: Set<UUID>, includeApproval: Bool) -> String {
        let files = summary(selected: selected, includeApproval: includeApproval)
        return files.isEmpty ? brief : brief + "\n\nFiles reviewed\n" + files
    }

    func entries(selected: Set<UUID>, brief: String, includeApproval: Bool = true, includeBrief: Bool = true) -> [ShelfExportEntry] {
        let chosen = items.filter { selected.contains($0.id) }.compactMap(\.entry)
        guard includeBrief else { return chosen }
        return [ShelfExportEntry(name: "Handoff.txt", source: nil,
            text: reviewedBrief(brief, selected: selected, includeApproval: includeApproval))] + chosen
    }
}
