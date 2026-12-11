import Foundation

/// A narrow literal backstop for explicit commitments the note model can miss.
/// Unrecognized phrasing still goes through the evidence-checked model pass.
enum MeetingCommitments {
    // Speech recognition often joins unrelated sentences with commas. Keep
    // named requests ("Sam, can you…") intact, and separate promises from
    // adjacent decisions and speculation even without sentence punctuation.
    // Hebrew speech frequently arrives without punctuation. Match a name
    // only beside a future-tense work verb, never a name elsewhere in the line.
    private static let hebrewAssignment = #"([א-ת]{2,}(?:['׳][א-ת]+)?) [ית](?:שלח|בדוק|כין|עדכן|אשר|כתוב|סיים|ציג|תקן|פרסם|עלה|קבע|זמין|ארגן|טפל|פתח|סגור|עביר|וודא|תאם|שתף|בחן|חזיר|אסוף)\b"#
    private static let hebrewOwner = try! NSRegularExpression(pattern: #"^[\u200e\u200f]?"# + hebrewAssignment)
    private static let boundaries = try! NSRegularExpression(pattern:
        #"(?<=[.!?;])\s+|,\s+(?=(?:\p{Lu}[\p{L}'’-]+(?: \p{Lu}[\p{L}'’-]+)? will\b|(?i:I['’]ll|I will|we['’]ll|we will|we decided|we agreed|we approved|we could|we might|maybe|perhaps|actually|אני|אנחנו|החלטנו)\b))"#
        + #"|(?<![: ,])\s+(?=(?i:I['’]ll|I will|we['’]ll|we will|we could|we might|please|אני|אנחנו|החלטנו)\b)"#
        + #"|,?\s+(?=\#(hebrewAssignment))"#)
    private static let commitment = try! NSRegularExpression(pattern:
        #"(?i)\b(?:I['’]ll|I will|we['’]ll|we will|will|please|could you|would you|can you)\s+((?:send|review|confirm|check|share|update|prepare|draft|contact|book|schedule|follow up|deliver|fix|test|ship|email|call|publish|provide|submit|finish|create|approve|verify|patch|write|upload|investigate|organize|design|revise|compile|arrange|present|order|collect|research|finalize)\b[^.!?]*)"#)
    private static let completedDecision = try! NSRegularExpression(pattern:
        #"(?i)\b(?:(?:we|they|team|group|board|client|everyone|I) (?:have )?(?:decided|agreed|approved|selected|settled on|signed off on|finalized|chose|ruled out)|(?:is|was|been|were) (?:approved|chosen|selected|finalized)|decision is|let[’\x27]s go with)\b|(?:החלטנו|אושר)"#)
    private static let duePhrase = try! NSRegularExpression(pattern:
        #"(?i)\b(?:(?:by|on|before|due)\s+(?:the\s+)?(?:next\s+)?(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|noon|end of (?:the )?(?:day|week)|EOD|\d{4}-\d{2}-\d{2}|\d{1,2}(?::\d{2})?(?:\s?[ap]m)?|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d{1,2})|(?:by\s+)?(?:tomorrow|today|tonight|next week))(?:\s+(?:morning|afternoon|evening|at \d{1,2}(?::\d{2})?(?:\s?[ap]m)?))?\b|(?:עד (?:יום )?(?:ראשון|שני|שלישי|רביעי|חמישי|שישי|שבת|מחר)|מחר)"#)
    private static let speakerPrefix = try! NSRegularExpression(pattern:
        #"^([\p{L}][\p{L}\d '’.-]{0,39}):\s*"#)
    private static let namedAssignment = try! NSRegularExpression(pattern:
        #"^([\p{Lu}][\p{L}'’-]+(?: [\p{Lu}][\p{L}'’-]+)?)(?: will\b|,? (?:please|can you|could you|would you)\b)"#)
    private static let speculative = try! NSRegularExpression(pattern:
        #"(?i)^[\u200e\u200f]?(?:if|אם)\b|\b(?:maybe|unless|hypothetically|someday|perhaps|we could|we might|what if|if we|if I|already|no need to|no action|no decision|nothing needs|no agreement|not decided|not agreed|if you|if they|if possible|who will|who can|will not|no longer|never|not going to|don['’]t|do not|won['’]t|never mind|decided against|cancelled|canceled|אולי|האם|ייתכן|יתכן|לא החלטנו|לא נקבע|לא קיבלנו החלטה)\b"#)

    private static let qualifier = try! NSRegularExpression(pattern:
        #"(?i)(?:^[\u200e\u200f]?|\s)(?:maybe|perhaps|if|unless|not sure|אולי|אם|לא|האם|ייתכן|יתכן|במקרה|שאם)[, ]*$"#)

    private static let assignment = try! NSRegularExpression(pattern:
        #"(?i)\b\p{L}+(?:['’]ll| will| shall| (?:am|are|is) going to| (?:need|needs|have|has) to| (?:am|are|is) responsible for| can take| can handle| can own| to follow up)\s+(?!be\b|need\b|require\b|depend\b|happen\b|probably\b|likely\b)|\b(?:please|can you|could you|would you|will you|let['’]s|action item|assigned to|committed to|promised to|needs? you to)\b"#)

    static func isAssignment(_ text: String) -> Bool {
        !isSpeculative(text) && !isCompletedDecision(text)
            && assignment.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isSpeculative(_ text: String) -> Bool {
        speculative.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func deadline(in text: String) -> String? {
        guard let match = duePhrase.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    /// Use a named assignment, or the actual speaker of a first-person promise.
    /// A person mentioned as the recipient of an email is not the task owner.
    static func owner(in text: String, speaker: String?) -> String? {
        func match(_ pattern: NSRegularExpression, in value: String) -> String? {
            guard let match = pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let range = Range(match.range(at: 1), in: value) else { return nil }
            return String(value[range])
        }
        let label = match(speakerPrefix, in: text)
        let body = withoutSpeaker(text)
        if let name = match(namedAssignment, in: body), !["we", "they", "you", "he", "she", "it", "who", "that", "this"].contains(name.lowercased()) {
            return name
        }
        if let name = match(hebrewOwner, in: body),
           !["הוא", "היא", "הם", "הן", "אתה", "את", "מי", "מחר", "היום", "אולי", "הצוות"].contains(name) {
            return name
        }
        guard body.range(of: #"(?i)\bI(?:['’]ll| will| can take| am going to)\b|(?:^|\s)אני\s"#, options: .regularExpression) != nil else { return nil }
        return label ?? speaker
    }

    static func withoutSpeaker(_ text: String) -> String {
        speakerPrefix.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    static func clauses(_ text: String) -> [Substring] {
        var pieces: [Substring] = []
        var cursor = text.startIndex
        for match in boundaries.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let previous = text[cursor..<range.lowerBound]
            // Keep a conditional or negation attached to the promise it qualifies.
            if qualifier.firstMatch(in: text, range: NSRange(previous.startIndex..<previous.endIndex, in: text)) != nil {
                continue
            }
            if !previous.isEmpty { pieces.append(previous) }
            cursor = range.upperBound
        }
        if cursor < text.endIndex { pieces.append(text[cursor...]) }
        return pieces
    }

    static func literalTitle(in text: String) -> String? {
        guard !isSpeculative(text), !text.lowercased().hasPrefix("will "), let match = commitment.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        var action = String(text[range])
        if let date = duePhrase.firstMatch(in: action, range: NSRange(action.startIndex..., in: action)),
           let range = Range(date.range, in: action) { action = String(action[..<range.lowerBound]) }
        action = action.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard let first = action.first else { return nil }
        return first.uppercased() + action.dropFirst()
    }

    static func isCompletedDecision(_ text: String) -> Bool {
        completedDecision.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
