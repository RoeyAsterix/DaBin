import CryptoKit
import Foundation

/// A bounded copy of background actually supplied to the on-device model.
/// It is historical context, never evidence of a new meeting commitment.
struct MeetingContextReference: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case projectNotes, meeting, task, savedItem }
    let sourceKey: String
    let captureID: UUID?
    let project: String
    let kind: Kind
    let title: String
    let excerpt: String
    let savedAt: Date
    let seconds: Double?
    let revision: String

    var id: String { sourceKey + ":" + MeetingContextDocument.digest(excerpt + String(describing: seconds)) }
    var isValid: Bool {
        !project.isEmpty && project.count <= 180 && !title.isEmpty && title.utf8.count <= 200
            && !excerpt.isEmpty && excerpt.utf8.count <= 600 && revision.count == 64
            && revision.allSatisfy(\.isHexDigit) && sourceKey.utf8.count <= 256
            && sourceKey == (captureID?.uuidString ?? "project-notes")
            && (kind == .projectNotes ? captureID == nil : captureID != nil)
            && savedAt.timeIntervalSince1970.isFinite
            && (seconds.map { $0.isFinite && (0...86_400).contains($0) } ?? true)
    }

    static func validList(_ sources: [Self]) -> Bool {
        sources.count <= 12 && sources.allSatisfy(\.isValid)
            && Set(sources.map(\.id)).count == sources.count
            && sources.reduce(0) { $0 + $1.excerpt.utf8.count } <= 7_200
    }
}

struct MeetingContextDocument: Equatable, Sendable {
    struct Fragment: Equatable, Sendable { let text: String; let seconds: Double? }
    let captureID: UUID?
    let project: String
    let kind: MeetingContextReference.Kind
    let title: String
    let savedAt: Date
    let updatedAt: Date
    let fragments: [Fragment]

    var sourceKey: String { captureID?.uuidString ?? "project-notes" }
    var revision: String {
        // Length-prefix fields to avoid ambiguous concatenations. No path enters a prompt.
        let fields = [sourceKey, project, kind.rawValue, title, String(savedAt.timeIntervalSince1970),
                      String(updatedAt.timeIntervalSince1970)] + fragments.flatMap { [$0.text, String(describing: $0.seconds)] }
        return Self.digest(fields.map { "\($0.utf8.count):\($0)" }.joined())
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func prefix(_ text: String, bytes: Int) -> String {
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: min(bytes, text.utf8.count))
        while end != text.utf8.startIndex, String.Index(end, within: text) == nil { end = text.utf8.index(before: end) }
        return String(text[..<(String.Index(end, within: text) ?? text.startIndex)])
    }
}

/// Reads only records already saved in the chosen DaBin project. No filesystem
/// crawling, URL resolution, external-file reads or generated recap feedback.
@MainActor enum MeetingContextSnapshot {
    static func documents(store: CaptureStore, project: String?, excluding: UUID? = nil,
                          before date: Date = Date()) -> [MeetingContextDocument] {
        guard let project, !project.isEmpty, !store.workspace.isProjectArchived(project) else { return [] }
        var result: [MeetingContextDocument] = []
        if let note = documentForNotes(store: store, project: project) { result.append(note) }
        let captures = store.captures.filter {
            $0.id != excluding && $0.projectName == project && $0.deletedAt == nil && $0.parentTaskID == nil
                && $0.capturedAt <= date && !store.workspace.isCaptureArchived($0, in: store.captures)
        }.sorted { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
        for capture in captures.prefix(96) {
            if let document = document(for: capture) { result.append(document) }
        }
        return result
    }

    static func documentForNotes(store: CaptureStore, project: String) -> MeetingContextDocument? {
        guard !store.workspace.isNoteArchived(project: project) else { return nil }
        let note = store.workspace.scratchpadNote(project: project)
        guard !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .init(captureID: nil, project: project, kind: .projectNotes, title: "Project notes",
                     savedAt: note.updatedAt, updatedAt: note.updatedAt,
                     fragments: [.init(text: MeetingContextDocument.prefix(note.text, bytes: 65_536), seconds: nil)])
    }

    static func document(for capture: Capture) -> MeetingContextDocument? {
        guard let project = capture.projectName else { return nil }
        let fragments: [MeetingContextDocument.Fragment]
        let kind: MeetingContextReference.Kind
        if let voice = capture.voiceMetadata {
            kind = .meeting
            if voice.editedTranscript == nil, !voice.segments.isEmpty {
                var remaining = 65_536
                fragments = voice.segments.prefix(512).compactMap { segment in
                    guard remaining > 0 else { return nil }
                    let text = MeetingContextDocument.prefix(segment.text, bytes: remaining)
                    remaining -= text.utf8.count
                    return text.isEmpty ? nil : .init(text: text, seconds: segment.startTime)
                }
            } else {
                fragments = [.init(text: MeetingContextDocument.prefix(voice.searchableText, bytes: 65_536), seconds: nil)]
            }
        } else {
            kind = capture.isTask ? .task : .savedItem
            let state = capture.isTask ? (capture.isCompleted ? "Completed task: " : "Open task: ") + capture.title + "\n" : ""
            let text = state + (capture.originalText ?? (capture.indexedText.isEmpty ? capture.previewDescription : capture.indexedText))
            fragments = [.init(text: MeetingContextDocument.prefix(text, bytes: 65_536), seconds: nil)]
        }
        guard fragments.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        let title = MeetingContextDocument.prefix(capture.title, bytes: 200)
        return .init(captureID: capture.id, project: project, kind: kind,
                     title: title.isEmpty ? "Saved item" : title, savedAt: capture.capturedAt,
                     updatedAt: capture.updatedAt, fragments: fragments)
    }

    static func isCurrent(_ reference: MeetingContextReference, store: CaptureStore) -> Bool {
        guard reference.isValid, !store.workspace.isProjectArchived(reference.project) else { return false }
        let document: MeetingContextDocument?
        if let id = reference.captureID {
            guard let capture = store.currentCapture(id: id), capture.deletedAt == nil,
                  capture.projectName == reference.project, !store.workspace.isCaptureArchived(capture, in: store.captures) else { return false }
            document = self.document(for: capture)
        } else { document = documentForNotes(store: store, project: reference.project) }
        return document?.revision == reference.revision
    }
}
