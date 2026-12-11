import Foundation

/// Kept with the voice caption so recovery, backups and project moves retain the meeting.
enum MeetingLanguage: String, Codable, CaseIterable, Sendable {
    case english, hebrew

    var title: String { self == .english ? "English" : "Hebrew" }
}

struct MeetingNote: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let text: String
    let seconds: Double

    var isValid: Bool {
        !text.isEmpty && text.utf8.count <= 1_200 && seconds.isFinite && (0...86_400).contains(seconds)
    }

    static func validList(_ notes: [MeetingNote]) -> Bool {
        notes.count <= 32 && notes.allSatisfy(\.isValid) && Set(notes.map(\.id)).count == notes.count
            && notes.reduce(0) { $0 + $1.text.utf8.count } <= 12_000
    }
}

struct MeetingFollowUp: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var title: String
    let evidence: String
    let seconds: Double?
    var owner: String?
    var duePhrase: String?
    var needsClarification: Bool?

    var context: String {
        [owner, duePhrase].compactMap { $0 }.joined(separator: " · ")
    }

    var isValid: Bool {
        !title.isEmpty && title.utf8.count <= 240 && !evidence.isEmpty && evidence.utf8.count <= 1_200
            && [owner, duePhrase].compactMap { $0 }.allSatisfy { !$0.isEmpty && $0.utf8.count <= 160 }
            && (seconds.map { $0.isFinite && (0...86_400).contains($0) } ?? true)
    }
}

struct MeetingRecap: Codable, Equatable, Sendable {
    var summary: String
    var decisions: [String]
    var followUps: [MeetingFollowUp]
    var headline: String?
    /// Historical background supplied during generation, kept separate from current evidence.
    var contextSources: [MeetingContextReference]?

    var copyText: String {
        var parts = [headline, summary].compactMap { $0 }.filter { !$0.isEmpty }
        if !decisions.isEmpty {
            parts.append("Decisions\n" + decisions.map { "• " + $0 }.joined(separator: "\n"))
        }
        if !followUps.isEmpty {
            let tasks = followUps.map { item in
                "• " + item.title + (item.context.isEmpty ? "" : " — " + item.context)
                    + (item.needsClarification == true ? " · Reference needs clarification" : "")
            }
            parts.append("Action items\n" + tasks.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    var isValid: Bool {
        (headline.map { !$0.isEmpty && $0.utf8.count <= 400 } ?? true)
            && summary.utf8.count <= 16_000 && decisions.count <= 16 && decisions.allSatisfy { $0.utf8.count <= 800 }
            && followUps.count <= 24 && followUps.allSatisfy(\.isValid)
            && Set(followUps.map(\.id)).count == followUps.count
            && MeetingContextReference.validList(contextSources ?? [])
    }
}

struct MeetingNotes: Codable, Equatable, Sendable {
    var language: MeetingLanguage = .english
    var automaticRecap = true
    var notes: [MeetingNote] = []
    var recap: MeetingRecap?
    var recapNeedsRefresh: Bool?
    /// Set only when the recorder supplied the original date-based caption title.
    var allowsAutomaticTitle: Bool?
    /// Missing in older recordings means transcript-only, preserving their original scope.
    var useProjectContext: Bool?
    var contextBrief: String?

    var isValid: Bool {
        MeetingNote.validList(notes) && (recap?.isValid ?? true)
            && (contextBrief?.utf8.count ?? 0) <= 2_000
    }

    var indexText: String {
        let noteText = notes.map(\.text) + [contextBrief ?? ""]
        guard let recap else { return noteText.joined(separator: "\n") }
        let actionText = recap.followUps.flatMap { [$0.title, $0.context] }
        return (noteText + [recap.headline ?? "", recap.summary] + recap.decisions + actionText)
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
