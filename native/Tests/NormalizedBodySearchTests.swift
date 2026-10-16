import Foundation

@main @MainActor struct NormalizedBodySearchTests {
    private static var checks = 0
    private static func expect(_ value: Bool, _ message: String) throws {
        checks += 1
        guard value else { throw NSError(domain: "NormalizedBodySearchTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func equivalent(_ text: String, _ word: String) throws {
        try expect(CaptureSearch.containsNormalizedBodyText(text, word: word) == text.contains(word),
                   "Body matching differs for bounded synthetic input")
    }
    static func main() throws {
        let printable = (0x20...0x7e).map { String(UnicodeScalar($0)!) }
        for first in printable {
            for second in printable {
                let text = first + second
                for word in ["", first, second, text, text + first, "not-present"] { try equivalent(text, word) }
            }
        }
        var seed: UInt64 = 0xdab1_2026
        func next() -> UInt64 { seed = seed &* 6_364_136_223_846_793_005 &+ 1; return seed }
        for index in 0..<4096 {
            let length = Int(next() % 128)
            let text = (0..<length).map { _ in printable[Int(next() % 95)] }.joined()
            let offset = length == 0 ? 0 : Int(next() % UInt64(length))
            let hit = String(text.dropFirst(offset).prefix(Int(next() % 12)))
            for word in [hit, "fixed-absent-token-\(index)", String(text.prefix(1)), String(text.suffix(8))] {
                try equivalent(text, word)
            }
        }
        // Check normalization independently against the original Foundation
        // transform, including ASCII controls and Unicode folding expansions.
        let ascii = (0...0x7f).map { String(UnicodeScalar($0)!) }
        for first in ascii {
            for second in ascii {
                let text = first + second
                let expected = text.folding(options: [.diacriticInsensitive, .caseInsensitive],
                    locale: Locale(identifier: "en_US_POSIX"))
                try expect(Array(CaptureSearch.normalized(text).utf8) == Array(expected.utf8),
                           "ASCII normalization preserves exact Foundation bytes")
            }
        }
        // Every control/non-ASCII input delegates to the old String.contains.
        let difficult = ["", "\0", "\r", "\n", "\r\n", "\t", "x\0y", "x\ry", "x\ny", "\u{7f}",
            "Café", "Cafe\u{301}", "Straße", "STRASSE", "ﬃ", "ffi", "İ", "I", "ı", "Σσς", "שלום", "שָׁלוֹם",
            "가", "가", "👩🏽‍💻", "👩", "🏽", "🇮🇱", "🇮", "♥️", "♥", "\u{200d}", "\u{fe0f}",
            "नमस्ते", "a\u{200b}b", "long-ascii-prefix-then-é", "[*].?", "\\"]
        for text in difficult {
            for word in difficult {
                try equivalent(text, word)
                try equivalent(CaptureSearch.normalized(text), CaptureSearch.normalized(word))
            }
        }
        for count in [0, 1, 330, 4096, 65_536] {
            let text = String(repeating: "a", count: count) + " late-needle end"
            for word in ["a", "aaaaab", "late-needle", "end", "absent", text + "x"] { try equivalent(text, word) }
            try equivalent(text + "é", "late-needle")
            try equivalent(text + "\r\n", "needle")
        }
        let original = Capture(kind: .text, originalText: "Original body Zephyr", title: "Synthetic original")
        let indexed = Capture(kind: .document, originalFilename: "synthetic.txt", title: "Synthetic indexed")
        indexed.indexedText = "Indexed body Café שלום"
        let captures = [original, indexed]
        func matches(_ query: String) -> Set<UUID> {
            Set(CaptureSearch.groups(captures: captures, query: query, filter: .all,
                includeContext: false).flatMap(\.entries).filter(\.isMatch).map(\.id))
        }
        try expect(matches("zephyr") == [original.id], "Original text remains searchable")
        try expect(matches("cafe שלום") == [indexed.id], "Unicode normalized index remains searchable")
        indexed.indexedText = "A changed ASCII index Borealis"
        try expect(matches("cafe").isEmpty && matches("borealis") == [indexed.id],
                   "Existing normalized-index invalidation remains live")
        original.comment = "Metadata-only Vega"
        try expect(matches("vega") == [original.id], "Metadata matching remains unchanged")
        print("PASS: \(checks) bounded body-search equivalence and integration checks")
    }
}
