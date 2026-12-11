import Foundation

/// The model supplies prose and passage numbers. All evidence, attribution
/// and playback positions come from immutable transcript passages.
enum MeetingDraft {
    static func needsClarification(_ title: String) -> Bool {
        title.range(of: #"(?i)\b(?:it|them)\b|\b(?:this|that|those|these|one)\s*(?:$|(?:to|for|by|with|before|after|tomorrow|today|again)\b)|\b(?:אותו|אותה|אותם|אותן|זה|זאת)\b"#,
                    options: .regularExpression) != nil
    }

    static func oneLine(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        let prefix = line.prefix(limit)
        return String(prefix[..<(prefix.lastIndex(of: " ") ?? prefix.endIndex)])
    }

    /// If a draft upgrades an intention to a completed outcome, fall back
    /// to the source statement instead of claiming the work is done.
    private static let outcomes: Set<String> = [
        "confirmed", "completed", "finished", "booked", "resolved", "finalized", "paid", "shipped",
        "signed", "delivered", "approved", "cancelled", "canceled"
    ]

    static func outcomeTerms(in text: String) -> Set<String> {
        outcomes.intersection(normalized(text))
    }

    static func heading(_ text: String) -> String? {
        let line = oneLine(text, limit: 90).trimmingCharacters(in: CharacterSet(charactersIn: "\"#*. "))
        guard !line.isEmpty, line.utf8.count <= 400,
              !["meeting", "meeting notes", "meeting recap", "meeting summary", "untitled", "n/a", "none", "summary"].contains(line.lowercased())
            else { return nil }
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    static func actions(in passages: [MeetingRecapInput.Passage], english: [String],
                        suggestions: [(String, String)]) -> [MeetingFollowUp] {
        guard passages.count == english.count else { return [] }
        var titles: [Int: String] = [:]
        for (label, text) in suggestions {
            guard let number = Int(label), (1...passages.count).contains(number) else { continue }
            let title = oneLine(text, limit: 100)
            guard !title.isEmpty, title.utf8.count <= 240 else { continue }
            titles[number - 1] = title
        }
        return passages.indices.compactMap { index in
            let passage = passages[index]
            let line = english[index]
            guard !MeetingCommitments.isSpeculative(passage.text), MeetingCommitments.isAssignment(line) else { return nil }
            let literal = MeetingCommitments.literalTitle(in: line)
            let proposed = titles[index].flatMap { text -> String? in
                // A valid passage number alone cannot justify an unrelated task.
                let terms = Set(normalized(line).filter { $0.count >= 3 })
                guard !terms.isDisjoint(with: normalized(text)) else { return nil }
                guard let deadline = MeetingCommitments.deadline(in: text) else { return text }
                return text.replacingOccurrences(of: deadline, with: "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            }
            // Keep the literal object when it's already specific. Let the model
            // supply the noun when the speaker said "it", "those" or "this".
            let ambiguous = literal.map(needsClarification) ?? false
            let preferred = ambiguous ? proposed ?? literal : literal ?? proposed
            guard let title = preferred, !MeetingCommitments.isSpeculative(title) else { return nil }
            let owner = MeetingCommitments.owner(in: passage.text, speaker: passage.speaker)
            let action = MeetingFollowUp(title: oneLine(title, limit: 100), evidence: passage.text, seconds: passage.seconds,
                owner: owner.flatMap { $0.utf8.count <= 160 ? $0 : nil }, duePhrase: MeetingCommitments.deadline(in: passage.text),
                needsClarification: needsClarification(title) ? true : nil)
            return action.isValid ? action : nil
        }
    }

    /// Do not carry an earlier promise into the task list after a direct
    /// cancellation. Only retract when the action and object match.
    static func retract(_ text: String, from items: inout [MeetingFollowUp]) {
        guard !items.isEmpty, let range = text.range(of: #"(?i)\b(?:do not|don['’]t|no need to|won['’]t|will not|no longer need to)\s+"#, options: .regularExpression) else { return }
        let phrase = normalized(String(text[range.upperBound...]))
        guard phrase.count >= 2 else { return }
        items.removeAll { item in
            let action = normalized(item.title)
            return action.count >= 2 && phrase.starts(with: action)
        }
    }

    static func insert(_ action: MeetingFollowUp, into items: inout [MeetingFollowUp]) {
        let key = normalized(action.title)
        if let index = items.firstIndex(where: { prior in
            prior.owner == action.owner && (prior.evidence == action.evidence || normalized(prior.title) == key)
        }) {
            if action.duePhrase != nil { items[index] = action }
        } else if items.count < 24 {
            items.append(action)
        }
    }

    private static func normalized(_ title: String) -> [String] {
        title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !["the", "a", "an"].contains($0) }
    }
}
