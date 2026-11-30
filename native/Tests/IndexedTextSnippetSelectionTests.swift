import Foundation

/// Runs the actual groups -> indexed snippet path against the frozen baseline
/// selector. The only difference under test is how the best line is retained.
@main @MainActor struct IndexedTextSnippetSelectionTests {
    private static var checks = 0
    private struct Fixture {
        let text: String
        let query: String
        let label: String
    }
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "IndexedTextSnippetSelectionTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func verify(_ fixture: Fixture, capture: Capture) throws -> String? {
        // Matching the query in metadata admits every fixture independently of
        // whether indexed text has a hit. That also exercises nil snippets.
        capture.title = fixture.query
        capture.indexedText = fixture.text
        let words = LegacySnippetOracle.normalized(fixture.query)
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let expected = LegacySnippetOracle.indexedTextSnippet(fixture.text, words: words)
        let entries = CaptureSearch.groups(captures: [capture], query: fixture.query, filter: .all,
            includeContext: false, includeEmptyQuery: true).flatMap(\.entries)
        try expect(entries.count == 1 && entries.first?.id == capture.id && entries.first?.isMatch == true,
                   "Exact current capture admission: \(fixture.label)")
        let actual = entries.first?.indexedTextMatch
        // String equality alone treats canonically equivalent bytes as equal.
        // The displayed source spelling and truncation bytes must also match.
        try expect(actual.map { Array($0.utf8) } == expected.map { Array($0.utf8) },
                   "Exact legacy snippet bytes: \(fixture.label)")
        return actual
    }

    private static func deferredExcerptRegressions() throws {
        let capture = Capture(kind: .document, title: "fieldwork")
        capture.indexedText = "fieldwork on the original page"
        let baselineBytes = SearchTextCache.shared.retainedBytes
        let results = CaptureSearch.groups(captures: [capture], query: "fieldwork", filter: .all)
        guard let original = results.first?.entries.first else {
            throw NSError(domain: "IndexedTextSnippetSelectionTests", code: 2)
        }
        try expect(SearchTextCache.shared.retainedBytes == baselineBytes,
                   "Returning a title match does not build an OCR excerpt index for an offscreen card")
        capture.indexedText = "new fieldwork after recognition"
        let updated = CaptureSearch.groups(captures: [capture], query: "fieldwork", filter: .all).first?.entries.first
        try expect(original.indexedTextMatch == "fieldwork on the original page",
                   "A result read after re-indexing still displays the OCR revision that matched")
        let originalCopy = original
        try expect(originalCopy.indexedTextMatch == original.indexedTextMatch,
                   "Revisiting a result preserves the excerpt")
        try expect(updated?.indexedTextMatch == "new fieldwork after recognition",
                   "New results use the updated OCR revision")
    }

    static func main() throws {
        try deferredExcerptRegressions()
        for delta in [-1, 0, 1] {
            let tail = "\r\n  CAFÉ alpha  \nalpha"
            let text = String(repeating: "x", count: SearchTextIndex.directExcerptByteLimit + delta - tail.utf8.count) + tail
            let expected = LegacySnippetOracle.indexedTextSnippet(text, words: ["cafe", "alpha"])
            let selected = SearchTextIndex(text).bestLine(matching: ["cafe", "alpha"])
            try expect(expected == "CAFÉ alpha" && selected.map { Array($0.utf8) } == expected.map { Array($0.utf8) },
                       "Both sides of the bounded scan use identical Unicode scoring and original spelling")
        }
        let capture = Capture(id: UUID(uuidString: "12301012-0000-4000-8000-000000000001")!,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000), timeZone: TimeZone(secondsFromGMT: 0)!,
            kind: .document, originalFilename: "synthetic-snippet.txt", title: "Synthetic snippet")
        let cases: [Fixture] = [
            .init(text: "", query: "alpha", label: "empty content"),
            .init(text: " \n\t \r\n ", query: "alpha", label: "blank lines"),
            .init(text: "alpha", query: "", label: "empty query"),
            .init(text: "alpha", query: " \n\t ", label: "whitespace query"),
            .init(text: "unrelated line", query: "alpha", label: "metadata-only match"),
            .init(text: "alpha z\nalpha a", query: "alpha", label: "equal-score equal-length first winner"),
            .init(text: "alpha a\nalpha z", query: "alpha", label: "reversed equal tie"),
            .init(text: "alpha long supporting line\nalpha short", query: "alpha", label: "shorter equal-score winner"),
            .init(text: "alpha\nalpha beta considerably longer", query: "alpha beta", label: "more terms outrank length"),
            .init(text: "alpha\nbeta\nalpha beta", query: "alpha alpha beta", label: "duplicate query terms"),
            .init(text: "alpha beta\nalpha beta\nalpha beta", query: "alpha beta", label: "duplicate lines"),
            .init(text: " Café \n Cafe\u{301} ", query: "CAFE", label: "composed winner spelling"),
            .init(text: " Cafe\u{301} \n Café ", query: "CAFÉ", label: "decomposed winner spelling"),
            .init(text: "שלום מפתדרכים\nمرحبا خطة\n東京 設計資料", query: "מפתדרכים", label: "Hebrew"),
            .init(text: "שלום مَرْحَبًا\nمرحبا خطة", query: "مرحبا", label: "Arabic marks"),
            .init(text: "東京の設計資料\n한글 계획", query: "東京", label: "CJK"),
            .init(text: "👩🏽‍💻 alpha 🧑‍🚀\n👩🏽‍💻 beta", query: "👩🏽‍💻", label: "ZWJ emoji modifiers"),
            .init(text: "Résumé Café\nRESUME cafe", query: "résumé cafe", label: "accent and case folding"),
            .init(text: "alpha\r\nbeta\ralpha beta\u{0085}alpha\u{2028}beta\u{2029}alpha beta gamma",
                  query: "alpha beta", label: "Foundation newline set"),
            .init(text: "\talpha   beta\t\n alpha beta ", query: "alpha beta", label: "trim before length ranking"),
            .init(text: "alpha\nbeta", query: "alpha beta", label: "single-line evidence for multi-line match"),
            .init(text: "ffi alpha\nz alpha\nﬃ alpha", query: "alpha", label: "folded duplicate later shorter line keeps true source order"),
            .init(text: "ffi alpha\nxx alpha\nﬃ alpha", query: "alpha", label: "shortest folded representative outranks earlier duplicate"),
            .init(text: " \u{fe0f}\n\u{200b}alpha\u{feff}\n alpha ", query: "alpha", label: "format controls and exact whitespace trimming"),
            .init(text: "👩🏽‍💻\n👩", query: "👩", label: "partial grapheme before complete match"),
            .init(text: "   alpha z   \n\talpha a\t", query: "alpha", label: "padded equal-score first source tie"),
            .init(text: " \tffi alpha \n xx alpha\t\n ﬃ alpha ", query: "alpha", label: "padded folded duplicate shortest winner"),
            .init(text: "\u{00a0}Café\u{2003}\n\tCafe\u{301} ", query: "CAFÉ", label: "Unicode padding preserves composed spelling"),
            .init(text: "\u{202f}Cafe\u{301}\u{3000}\n Café ", query: "cafe", label: "Unicode padding preserves decomposed spelling"),
            .init(text: " \u{034f}alpha \nalpha", query: "\u{034f}alpha", label: "trimmed combining prefix keeps independent folding"),
            .init(text: " \u{fe0f}alpha \nalpha", query: "\u{fe0f}alpha", label: "trimmed variation selector keeps grapheme context"),
            .init(text: " \u{feff}alpha \nalpha ", query: "\u{feff}alpha", label: "BOM remains snippet source content"),
            .init(text: "\u{3000}👩🏽‍💻\u{00a0}\n 👩 ", query: "👩", label: "padded partial emoji does not outrank complete hit"),
            .init(text: " \u{0301} \r\n\u{2003}alpha\u{2003}", query: "alpha", label: "orphan mark and CRLF keep whole-body normalization")
        ]
        for fixture in cases { _ = try verify(fixture, capture: capture) }
        let tied = try verify(.init(text: "alpha z\nalpha a", query: "alpha", label: "known stable tie"), capture: capture)
        try expect(tied == "alpha z", "The baseline max selector keeps the first equal-score equal-length line")
        let scored = try verify(.init(text: "alpha\nalpha beta considerably longer", query: "alpha beta",
                                     label: "known priority"), capture: capture)
        try expect(scored == "alpha beta considerably longer", "Matching more terms wins before line length")

        for length in [178, 179, 180, 181, 182, 360, 10_000] {
            for offset in [0, min(44, length - 5), min(46, length - 5), length - 5] {
                let text = String(repeating: "x", count: offset) + "alpha"
                    + String(repeating: "x", count: length - offset - 5)
                _ = try verify(.init(text: text, query: "alpha", label: "length \(length), offset \(offset)"), capture: capture)
            }
        }
        let unicodeLine = String(repeating: "👩🏽‍💻 שלום 東京 ", count: 120) + "Cafe\u{301} rendezvous"
            + String(repeating: " 🧑‍🚀 مرحبا ", count: 120)
        _ = try verify(.init(text: unicodeLine, query: "CAFÉ", label: "distant Unicode grapheme bounds"), capture: capture)
        let atoms = ["alpha beta", " Café ", "Cafe\u{301}", "שלום מפתדרכים", "東京 設計", "👩🏽‍💻 alpha", "", "\t", "unrelated"]
        let separators = ["\n", "\r", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"]
        let queries = ["alpha", "alpha beta", "cafe", "שלום", "東京", "👩🏽‍💻", "missing", "alpha alpha"]
        for index in 0..<48 {
            let text = (0..<12).map { atoms[(index * 5 + $0 * 3) % atoms.count] }
                .joined(separator: separators[index % separators.count])
            _ = try verify(.init(text: text, query: queries[index % queries.count], label: "deterministic mixed case \(index)"), capture: capture)
        }
        // Reuse a warmed model through changes, not just freshly constructed
        // values: no old snippet may survive extraction replacement/removal.
        for text in ["old alpha evidence", "replacement alpha beta", "", "alpha newest evidence"] {
            _ = try verify(.init(text: text, query: "alpha beta", label: "live indexed-text replacement"), capture: capture)
        }
        print("PASS: \(checks) exact legacy snippet selection, Unicode, ties, bounds and live replacement checks")
    }
}

/// Frozen from current123 Domain.swift before the one-pass candidate. Keep this
/// algorithm unchanged so tests compare the production path to its old output.
private enum LegacySnippetOracle {
    static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func indexedTextSnippet(_ text: String, words: [String]) -> String? {
        guard !text.isEmpty else { return nil }
        let candidates = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let scored = candidates.compactMap { candidate -> (String, Int)? in
            let folded = normalized(candidate)
            let score = words.reduce(0) { $0 + (folded.contains($1) ? 1 : 0) }
            return score > 0 ? (candidate, score) : nil
        }
        guard let best = scored.max(by: { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.count > rhs.0.count : lhs.1 < rhs.1
        })?.0 else { return nil }
        let compact = best.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard compact.count > 180 else { return compact }
        // A long PDF paragraph or TXT line can match far beyond its opening.
        // Keep the actual hit visible instead of always showing the first words.
        let match = words.compactMap {
            compact.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive],
                          locale: Locale(identifier: "en_US_POSIX"))
        }.min { $0.lowerBound < $1.lowerBound }
        let offset = match.map { compact.distance(from: compact.startIndex, to: $0.lowerBound) } ?? 0
        let startOffset = max(0, min(offset - 45, compact.count - 178))
        let start = compact.index(compact.startIndex, offsetBy: startOffset)
        let end = compact.index(start, offsetBy: 178)
        return (start > compact.startIndex ? "…" : "") + String(compact[start..<end])
            + (end < compact.endIndex ? "…" : "")
    }
}
