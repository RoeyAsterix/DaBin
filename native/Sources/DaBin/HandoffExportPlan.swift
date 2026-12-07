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
    let expected: OriginalVerification?
    let unavailable: String?
    let selectedByDefault: Bool

    @MainActor init(capture: Capture, store: CaptureStore, selected: Bool = true) {
        id = capture.id
        promptExcerpt = capture.aiWork.flatMap { work in
            work.isFigmaLinkOnly ? nil : String(work.prompt.prefix(800))
        }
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

    static func prepare(_ candidates: [HandoffExportCandidate]) throws -> Self {
        var usedNames = Set(["handoff.txt"])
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
                    let snapshot = try OutgoingFileSnapshot.prepare(source: source, filename: name, expected: candidate.expected)
                    let verified = try OriginalFileStorage.verify(snapshot.url)
                    let entry = ShelfExportEntry(name: name, source: snapshot.url, text: nil, expected: verified)
                    return Item(candidate: candidate, entry: entry, snapshot: snapshot, problem: nil)
                }
                let entry = ShelfExportEntry(name: name, source: nil, text: candidate.text)
                return Item(candidate: candidate, entry: entry, snapshot: nil, problem: nil)
            } catch {
                return Item(candidate: candidate, entry: nil, snapshot: nil,
                            problem: "Saved copy unavailable. " + error.localizedDescription)
            }
        }
        return Self(items: items)
    }

    var defaultSelection: Set<UUID> {
        Set(items.filter { $0.entry != nil && $0.candidate.selectedByDefault }.map(\.id))
    }

    func summary(selected: Set<UUID>, includeApproval: Bool = true) -> String {
        items.filter { selected.contains($0.id) || ($0.entry == nil && $0.candidate.selectedByDefault) }.map { item in
            let included = selected.contains(item.id) && item.entry != nil
            var lines = [item.candidate.title]
            if let project = item.candidate.project { lines.append("Project: " + project) }
            if includeApproval, let approval = item.candidate.approval { lines.append(approval) }
            if included, let entry = item.entry {
                lines.append("Included: " + entry.name)
                if let verification = entry.expected { lines.append("Saved copy SHA-256: " + verification.sha256) }
            } else {
                lines.append("Not included: " + (item.problem ?? "Not selected"))
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    func entries(selected: Set<UUID>, brief: String, includeApproval: Bool = true) -> [ShelfExportEntry] {
        let chosen = items.filter { selected.contains($0.id) }.compactMap(\.entry)
        return [ShelfExportEntry(name: "Handoff.txt", source: nil,
            text: brief + "\n\nFiles reviewed\n" + summary(selected: selected, includeApproval: includeApproval))] + chosen
    }
}
