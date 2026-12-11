import Foundation

/// Labels only have meaning inside one request. A reply cannot introduce another capture or a filesystem path.
struct LocalAssistanceContext: Sendable {
    struct Excerpt: Encodable, Sendable {
        let id: UUID
        let label: String
        let title: String
        let text: String

        enum CodingKeys: String, CodingKey { case label, title, text }
    }

    let excerpts: [Excerpt]

    init(_ sources: [LocalAssistanceSource]) throws {
        guard !sources.isEmpty else { throw LocalAssistanceError.noSources }
        guard sources.count <= LocalAssistanceService.maximumSources else { throw LocalAssistanceError.tooManySources }
        guard Set(sources.map(\.id)).count == sources.count else { throw LocalAssistanceError.invalidSources }
        let perRecord = min(2_400, 6_000 / sources.count)
        excerpts = try sources.enumerated().map { offset, source in
            let text = Self.prefix(source.text, bytes: perRecord)
            let title = Self.prefix(source.title, bytes: 160)
            guard !(text.isEmpty && title.isEmpty) else { throw LocalAssistanceError.noSources }
            return Excerpt(id: source.id, label: "S\(offset + 1)", title: title, text: text)
        }
    }

    private static func prefix(_ text: String, bytes: Int) -> String {
        var prefix = text.utf8.prefix(bytes)
        while !prefix.isEmpty {
            if let valid = String(bytes: prefix, encoding: .utf8) {
                return valid.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            prefix = prefix.dropLast()
        }
        return ""
    }

    func prompt() throws -> String {
        let data = try JSONEncoder().encode(excerpts)
        return String(decoding: data, as: UTF8.self)
    }

    func text(from data: Data) throws -> LocalAssistanceText {
        struct Draft: Decodable { let text: String; let sources: [String] }
        guard let reply = try? JSONDecoder().decode(Draft.self, from: data) else { throw LocalAssistanceError.unverifiable }
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = Set(reply.sources)
        guard !text.isEmpty, text.utf8.count <= 8_000, !labels.isEmpty,
              labels.isSubset(of: excerpts.map(\.label)) else { throw LocalAssistanceError.unverifiable }
        return LocalAssistanceText(text: text, sourceIDs: excerpts.filter { labels.contains($0.label) }.map(\.id))
    }

    func tasks(from data: Data) throws -> [LocalAssistanceTaskSuggestion] {
        struct Candidate: Decodable { let title: String; let source: String; let evidence: String }
        struct Reply: Decodable { let tasks: [Candidate] }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.tasks.count <= 4 else {
            throw LocalAssistanceError.unverifiable
        }
        var suggestions: [LocalAssistanceTaskSuggestion] = []
        for task in reply.tasks {
            let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let quote = task.evidence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let source = excerpts.first(where: { $0.label == task.source }),
                  !title.isEmpty, title.utf8.count <= 240, !quote.isEmpty, quote.utf8.count <= 1_200,
                  source.text.range(of: quote, options: .literal) != nil else { throw LocalAssistanceError.unverifiable }
            if !suggestions.contains(where: { $0.sourceID == source.id && $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
                suggestions.append(.init(title: title, sourceID: source.id, evidence: quote))
            }
        }
        return suggestions
    }
}
