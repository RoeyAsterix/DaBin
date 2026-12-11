import Foundation
import NaturalLanguage

/// A request-scoped index over existing local archive text. Vectors are never
/// uploaded or persisted; releasing the request releases this derived memory.
struct MeetingContextIndex: Sendable {
    private struct Row: Sendable {
        let reference: MeetingContextReference
        let terms: Set<String>
    }
    private let rows: [Row]
    private struct Candidate {
        let index: Int
        var score: Double
        static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.score == rhs.score { return lhs.index < rhs.index }
            return lhs.score > rhs.score
        }
    }

    init(documents: [MeetingContextDocument]) throws {
        var rows: [Row] = []
        for document in documents.prefix(97) {
            try Task.checkCancellation()
            let revision = document.revision
            for fragment in document.fragments {
                for line in fragment.text.split(whereSeparator: \.isNewline) {
                    var rest = line[...]
                    while !rest.isEmpty, rows.count < 4_096 {
                        try Task.checkCancellation()
                        let prefix = MeetingContextDocument.prefix(String(rest.prefix(600)), bytes: 480)
                        guard !prefix.isEmpty else { break }
                        let end = rest.index(rest.startIndex, offsetBy: prefix.count)
                        let excerpt = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !excerpt.isEmpty {
                            let reference = MeetingContextReference(sourceKey: document.sourceKey, captureID: document.captureID,
                                project: document.project, kind: document.kind, title: document.title, excerpt: excerpt,
                                savedAt: document.savedAt, seconds: fragment.seconds, revision: revision)
                            if reference.isValid { rows.append(.init(reference: reference, terms: Self.terms(document.title + " " + excerpt))) }
                        }
                        rest = rest[end...]
                    }
                }
            }
            if rows.count >= 4_096 { break }
        }
        self.rows = rows
    }

    func retrieve(query: String, semantic: Bool = true) throws -> [MeetingContextReference] {
        try Task.checkCancellation()
        let query = MeetingContextDocument.prefix(query, bytes: 4_000)
        let terms = Self.terms(query)
        var candidates: [Candidate] = rows.enumerated().map { index, row in
            Candidate(index: index, score: Double(terms.intersection(row.terms).count) * 2)
        }
        candidates.sort(by: Candidate.ordered)
        // Only installed Apple embeddings are used. There is no model download
        // request or hosted fallback when a language/model is unavailable.
        if semantic, !terms.isEmpty, let language = NLLanguageRecognizer.dominantLanguage(for: query),
           let embedding = NLEmbedding.sentenceEmbedding(for: language), let vector = embedding.vector(for: query) {
            for offset in candidates.indices.prefix(48) {
                try Task.checkCancellation()
                let row = rows[candidates[offset].index]
                if let other = embedding.vector(for: row.reference.excerpt), let similarity = Self.cosine(vector, other), similarity >= 0.65 {
                    candidates[offset].score += similarity
                }
            }
            candidates.sort(by: Candidate.ordered)
        }
        var references: [MeetingContextReference] = [], seen = Set<String>(), perSource: [String: Int] = [:]
        var bytes = 0
        for candidate in candidates {
            try Task.checkCancellation()
            guard terms.isEmpty || candidate.score > 0 else { continue }
            let reference = rows[candidate.index].reference
            guard seen.insert(reference.id).inserted, perSource[reference.sourceKey, default: 0] < 2 else { continue }
            let added = reference.excerpt.utf8.count + reference.title.utf8.count + 110
            guard bytes + added <= 1_600 else { continue }
            references.append(reference); bytes += added
            perSource[reference.sourceKey, default: 0] += 1
            if references.count == 4 { break }
        }
        return references
    }

    private static let stopwords: Set<String> = [
        "the", "and", "that", "this", "with", "from", "have", "will", "would", "could", "should", "about",
        "into", "our", "your", "you", "they", "them", "their", "was", "were", "are", "for", "not", "but",
        "meeting", "today", "tomorrow", "please", "let", "can", "all", "then", "said", "project", "notes",
        "של", "את", "על", "עם", "זה", "אני", "אנחנו", "הוא", "היא", "הם", "היום", "מחר"
    ]

    static func terms(_ text: String) -> Set<String> {
        Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 2 && !stopwords.contains($0) })
    }

    private static func cosine(_ a: [Double], _ b: [Double]) -> Double? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        var dot = 0.0, left = 0.0, right = 0.0
        for (x, y) in zip(a, b) { dot += x * y; left += x * x; right += y * y }
        let denominator = (left * right).squareRoot()
        guard denominator.isFinite, denominator > 0 else { return nil }
        let result = dot / denominator
        return result.isFinite ? result : nil
    }
}

/// Structured input escapes delimiters in saved text. Background is segregated
/// from numbered transcript passages, which alone can justify new actions.
enum MeetingContextPrompt {
    static func request(passages: [String], previous: String, notes: [String], brief: String,
                        context: [MeetingContextReference]) throws -> String {
        struct Passage: Encodable { let label: String; let text: String }
        struct Background: Encodable { let title: String; let savedAt: Date; let excerpt: String }
        struct Request: Encodable {
            let earlierDigest: String
            let historicalBackground: [Background]
            let transcript: [Passage]
            let personalNotes: String
            let userBrief: String
        }
        let request = Request(earlierDigest: MeetingContextDocument.prefix(previous, bytes: 700),
            historicalBackground: context.map { .init(title: $0.title, savedAt: $0.savedAt, excerpt: $0.excerpt) },
            transcript: passages.enumerated().map { .init(label: String($0.offset + 1), text: $0.element) },
            personalNotes: MeetingContextDocument.prefix(notes.joined(separator: "\n"), bytes: 400),
            userBrief: MeetingContextDocument.prefix(brief, bytes: 600))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(request), as: UTF8.self)
    }
}
