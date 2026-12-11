import Foundation

/// A small, deterministic local grammar. Inferred refinements are always shown
/// as removable chips; quoted words are always literal. No query is sent out.
struct SmartSearchQuery {
    struct Facet: Identifiable {
        let id: String
        let label: String
        let range: NSRange
    }
    let raw: String
    let terms: [String]
    let facets: [Facet]
    let type: CaptureFilter?
    let project: String?
    let date: CaptureSearchScope
    let queryWasLimited: Bool
    var text: String { terms.joined(separator: " ") }

    init(_ raw: String, projects: [String] = [], now: Date = Date(), calendar: Calendar = .current) {
        self.raw = raw
        let bounded = String(raw.prefix(4_096))
        let source = bounded as NSString
        // Bounds limit parser work without changing the text in the search field.
        let count = source.length
        let quotePattern = #""[^"]*"|\S+"#
        let regex = try! NSRegularExpression(pattern: quotePattern)
        let tokens = regex.matches(in: bounded, range: NSRange(location: 0, length: count))
        let masked = NSMutableString(string: bounded)
        for token in tokens.reversed() where source.substring(with: token.range).hasPrefix("\"") {
            masked.replaceCharacters(in: token.range, with: String(repeating: " ", count: token.range.length))
        }
        var mask = masked as String
        var found: [Facet] = []
        var kind: CaptureFilter?, namedProject: String?, dateScope = CaptureSearchScope.all
        func find(_ pattern: String) -> NSRange? {
            let expression = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            return expression.firstMatch(in: mask, range: NSRange(location: 0, length: min((mask as NSString).length, count)))?.range
        }
        func consume(_ range: NSRange, id: String, label: String) {
            found.append(Facet(id: id, label: label, range: range))
            // UTF-16 length stays fixed, so chips can remove exactly their source.
            let start = mask.utf16.index(mask.utf16.startIndex, offsetBy: range.location)
            let end = mask.utf16.index(start, offsetBy: range.length)
            mask.replaceSubrange(start..<end, with: String(repeating: " ", count: range.length))
        }
        let types: [(String, CaptureFilter, String)] = [
            (#"\b(?:type:pdf|pdfs?)\b"#, .pdfs, "PDFs"),
            (#"\b(?:type:image|images|photos|pictures)\b"#, .images, "Images"),
            (#"\b(?:type:task|tasks)\b"#, .tasks, "Tasks"),
            (#"\b(?:type:link|links)\b"#, .links, "Links"),
            (#"\btype:text\b"#, .text, "Text"),
            (#"\btype:file\b"#, .files, "Files")]
        for (pattern, filter, label) in types {
            if let range = find(pattern) { kind = filter; consume(range, id: "inferred-type", label: label); break }
        }
        let day = calendar.startOfDay(for: now)
        let dates: [(String, String, Date, Date)] = [
            (#"\btoday\b"#, "Today", day, day),
            (#"\byesterday\b"#, "Yesterday", calendar.date(byAdding: .day, value: -1, to: day)!, calendar.date(byAdding: .day, value: -1, to: day)!),
            (#"\bthis week\b"#, "This week", calendar.dateInterval(of: .weekOfYear, for: day)!.start, calendar.date(byAdding: .day, value: -1, to: calendar.dateInterval(of: .weekOfYear, for: day)!.end)!),
            (#"\blast week\b"#, "Last week", calendar.date(byAdding: .weekOfYear, value: -1, to: calendar.dateInterval(of: .weekOfYear, for: day)!.start)!, calendar.date(byAdding: .day, value: -1, to: calendar.dateInterval(of: .weekOfYear, for: day)!.start)!),
            (#"\bthis month\b"#, "This month", calendar.dateInterval(of: .month, for: day)!.start, calendar.date(byAdding: .day, value: -1, to: calendar.dateInterval(of: .month, for: day)!.end)!)]
        func key(_ date: Date) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        }
        for (pattern, label, start, end) in dates {
            if let range = find(pattern) { dateScope = .range(startDay: key(start), endDay: key(end)); consume(range, id: "inferred-date", label: label); break }
        }
        for project in projects.sorted(by: { $0.count > $1.count }) where !project.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: project)
            if let range = find(#"(?<!\S)(?:project:|in:)"# + escaped + #"(?=\s|$)"#) {
                namedProject = project; consume(range, id: "inferred-project", label: project); break
            }
        }
        let remainder = mask as NSString
        let literal = regex.matches(in: mask, range: NSRange(location: 0, length: remainder.length)).compactMap { match -> (Int,String)? in
            let value = remainder.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return value.isEmpty ? nil : (match.range.location,CaptureSearch.normalized(value))
        }
        let quoted = tokens.compactMap { token -> (Int,String)? in
            let value = source.substring(with: token.range)
            guard value.hasPrefix("\"") else { return nil }
            let text = CaptureSearch.normalized(value.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
            return text.isEmpty ? nil : (token.range.location,text)
        }
        let ordered = (literal+quoted).sorted { $0.0 < $1.0 }
        terms = ordered.prefix(32).map(\.1)
        queryWasLimited = raw.count > 4_096 || ordered.count > 32
        self.facets = found; self.type = kind; self.project = namedProject; self.date = dateScope
    }
    var matchingTerms: [String] { terms }
    var withoutFacets: String {
        let value = NSMutableString(string: raw)
        for facet in facets.sorted(by: { $0.range.location > $1.range.location }) { value.replaceCharacters(in: facet.range, with: "") }
        return (value as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func removing(_ facet: Facet) -> String {
        (raw as NSString).replacingCharacters(in: facet.range, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SmartSearchRanking {
    /// Literal evidence precedes approximate image evidence. Within visual
    /// results, retain the actual cosine order rather than sorting by recency.
    static func relevanceScore(metadataScore: Int, visualSimilarity: Float? = nil) -> Double {
        guard let visualSimilarity else { return 1_000 + Double(metadataScore) }
        return visualSimilarity.isFinite ? Double(max(-1, min(1, visualSimilarity))) : -1
    }

    static func score(title: String, filename: String, terms: [String]) -> Int {
        guard !terms.isEmpty else { return 0 }
        let title = CaptureSearch.normalized(title), filename = CaptureSearch.normalized(filename)
        let phrase = terms.joined(separator: " ")
        let titleWords = Set(title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }))
        var score = title == phrase ? 100 : title.hasPrefix(phrase) ? 65 : title.contains(phrase) ? 45 : 0
        for term in terms {
            if titleWords.contains(Substring(term)) { score += 16 }
            else if title.contains(term) { score += 8 }
            if filename.contains(term) { score += 6 }
        }
        return score
    }

    /// An explicit suggestion, never a silent replacement or an extra fuzzy hit.
    static func suggestion(terms: [String], vocabulary: [String]) -> String? {
        guard !terms.isEmpty, terms.count <= 8 else { return nil }
        let words = Set(vocabulary.prefix(4_000).flatMap { CaptureSearch.normalized($0).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
            .filter { (4...32).contains($0.count) }.prefix(20_000))
        var changed = false
        let corrected = terms.map { term -> String in
            guard (4...32).contains(term.count), !words.contains(term) else { return term }
            let candidates = words.filter { abs($0.count - term.count) <= 1 && oneEditApart(term, $0) }.sorted()
            guard candidates.count == 1, let candidate = candidates.first else { return term }
            changed = true; return candidate
        }
        return changed ? corrected.joined(separator: " ") : nil
    }
    static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard abs(a.count-b.count) <= 1 else { return false }
        if a.count == b.count {
            let differences = a.indices.filter { a[$0] != b[$0] }
            return differences.count == 1 || (differences.count == 2 && differences[1] == differences[0]+1
                && a[differences[0]] == b[differences[1]] && a[differences[1]] == b[differences[0]])
        }
        let short = a.count < b.count ? a : b, long = a.count < b.count ? b : a
        var i = 0, j = 0
        while i < short.count, j < long.count {
            if short[i] == long[j] { i += 1; j += 1 }
            else { j += 1; if j-i > 1 { return false } }
        }
        return true
    }
}
