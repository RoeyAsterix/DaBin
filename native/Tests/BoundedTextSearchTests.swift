import Foundation
import Dispatch
import Darwin

@main @MainActor struct BoundedTextSearchTests {
    private static var checks = 0
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "BoundedTextSearchTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale)
    }

    /// Worker closures never call the MainActor assertion counter. The only
    /// shared test result state is protected by this lock.
    private final class ConcurrentResults: @unchecked Sendable {
        private let lock = NSLock()
        private var failures: [String] = []
        private var successes = 0
        func fail(_ message: String) { lock.lock(); failures.append(message); lock.unlock() }
        func succeeded() { lock.lock(); successes += 1; lock.unlock() }
        var result: (failures: [String], successes: Int) {
            lock.lock(); defer { lock.unlock() }
            return (failures, successes)
        }
    }

    private static func concurrentCacheAndBacking() throws {
        let value = PreparedSearchText(source: "Exact Café shared immutable content")
        let cache = SearchTextCache(maximumCost: value.cost * 4)
        let keys = (0..<16).map { _ in UUID() }
        let cacheResults = ConcurrentResults()
        DispatchQueue.concurrentPerform(iterations: 256) { iteration in
            let key = keys[iteration % keys.count]
            cache.insert(value, for: key) { _ in
                // Re-entry proves eviction invokes callbacks outside its lock.
                if cache.retainedBytes > value.cost * 4 { cacheResults.fail("Expanded quota exceeded") }
            }
            if let found = cache.value(for: key), found.text != value.text { cacheResults.fail("Wrong cached text") }
            if iteration.isMultiple(of: 3) { cache.remove(key) }
            if cache.retainedBytes > value.cost * 4 { cacheResults.fail("Expanded quota exceeded") }
        }
        for key in keys { cache.remove(key) }
        try expect(cacheResults.result.failures.isEmpty && cache.retainedBytes == 0,
            "Concurrent insert/read/remove and reentrant eviction preserve exact values and expanded quota")

        let payload = Data(String(repeating: "Private encrypted test payload. ", count: 20).utf8)
        let budget = SearchTextBackingBudget(limit: 128, diskLimit: 16_384, fileLimit: 8)
        let results = ConcurrentResults()
        DispatchQueue.concurrentPerform(iterations: 128) { iteration in
            if budget.reserve(64) {
                if budget.retainedBytes > 128 { results.fail("Compressed memory quota exceeded") }
                budget.release(64, file: nil)
            }
            if let stored = budget.write(payload) {
                if let decoded = budget.read(stored.url, expectedBytes: stored.bytes), decoded != payload {
                    results.fail("Authenticated spill returned different bytes")
                }
                if budget.retainedDiskBytes > 16_384 || budget.retainedFileCount > 8 { results.fail("Spill quota exceeded") }
                budget.release(0, file: stored.url)
                results.succeeded()
            }
            if iteration.isMultiple(of: 16) { budget.removeOwnedFiles() }
        }
        budget.removeOwnedFiles()
        try expect(results.result.failures.isEmpty && results.result.successes > 0
            && budget.retainedBytes == 0 && budget.retainedDiskBytes == 0 && budget.retainedFileCount == 0,
            "Concurrent reserve/write/read/release and owned cleanup retain exact bytes without double charging")
    }

    private static func concurrentIndexEviction() throws {
        let tail = "Needle Alpha Café"
        let source = String(repeating: "Repeated fictional content held locally.\n", count: 16_000) + tail
        try expect(source.utf8.count > SearchTextIndex.directExcerptByteLimit,
            "Concurrent excerpt fixture exercises the cached snippet path")
        let fullCost = PreparedSearchText(source: source).cost
        let cache = SearchTextCache(maximumCost: fullCost * 2)
        let budget = SearchTextBackingBudget(limit: 4_096, diskLimit: 65_536, fileLimit: 32)
        let indices = (0..<12).map { _ in SearchTextIndex(source, cache: cache, backingBudget: budget) }
        let results = ConcurrentResults()
        DispatchQueue.concurrentPerform(iterations: 96) { iteration in
            let index = indices[iteration % indices.count]
            if !index.contains("alpha") || index.contains("not-present") { results.fail("Body membership changed") }
            if index.bestLine(matching: ["cafe"]) != tail { results.fail("Original snippet spelling changed") }
            if cache.retainedBytes > fullCost * 2 { results.fail("Expanded quota exceeded") }
            results.succeeded()
        }
        try expect(results.result.failures.isEmpty && results.result.successes == 96,
            "Concurrent body/snippet preparation and cross-index eviction finish without deadlock or content loss")
        try expect(budget.retainedBytes <= 4_096 && budget.retainedDiskBytes <= 65_536
            && budget.retainedFileCount <= 32,
            "Concurrent index backing obeys existing memory, disk and file-count quotas")
    }

    private static func delayedBodyEvictionCannotReplaceSnippets() throws {
        let tail = "Needle Alpha Café"
        let source = String(repeating: "Repeated fictional content held locally.\n", count: 16_000) + tail
        let body = PreparedSearchText(source: source, includeSnippetRows: false)
        let full = PreparedSearchText(source: source)
        let barrier = PreparedSearchText(source: "barrier", includeSnippetRows: false)
        let capacity = max(body.cost + barrier.cost, full.cost)
        let cache = SearchTextCache(maximumCost: capacity)
        let index = SearchTextIndex(source, cache: cache, backingBudget: SearchTextBackingBudget(limit: 4_096))
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        cache.insert(barrier, for: UUID()) { _ in
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
        }
        try expect(index.contains("alpha") && index.preparationCount == 1, "Warm the body-only cache entry")
        let filler = PreparedSearchText(source: String(repeating: "x", count: capacity - 256), includeSnippetRows: false)
        try expect(filler.cost == capacity, "The owned eviction fixture exactly fills its private cache")
        finished.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            cache.insert(filler, for: UUID())
            finished.leave()
        }
        guard entered.wait(timeout: .now() + 10) == .success else {
            release.signal()
            _ = finished.wait(timeout: .now() + 10)
            try expect(false, "Eviction reaches its explicit callback barrier")
            return
        }
        // Both old entries are removed and the cache lock is free, but the
        // old body's callback cannot run until after this complete upgrade.
        let upgradedLine = index.bestLine(matching: ["cafe"])
        let upgradedCount = index.preparationCount
        release.signal()
        let completed = finished.wait(timeout: .now() + 10) == .success
        try expect(completed && upgradedLine == tail && upgradedCount == 2,
            "A full snippet upgrade completes while an older body's eviction callback is delayed")
        cache.insert(filler, for: UUID())
        try expect(index.bestLine(matching: ["cafe"]) == tail && index.preparationCount == 2,
            "A late body-only eviction cannot replace full snippet backing or force a third preparation")
    }
    private static func compare(_ text: String, words: [String]) throws {
        let index = SearchTextIndex(text)
        let expected = normalized(text)
        let restored = PreparedSearchText.decode(PreparedSearchText(source: text).serialized())
        let bodyOnly = PreparedSearchText(source: text, includeSnippetRows: false)
        let restoredBody = PreparedSearchText.decode(bodyOnly.serialized())
        try expect(!bodyOnly.includesSnippetRows && restoredBody?.includesSnippetRows == false,
            "Body-only preparation survives eviction without masquerading as a snippet index")
        let upgraded = PreparedSearchText(source: text, reusingBody: restoredBody)
        try expect(upgraded.serialized() == PreparedSearchText(source: text).serialized(),
            "Lazy upgrade reuses the normalized body and preserves exact full-index bytes, including invisible empty lines")
        try expect(restored != nil, "Prepared index roundtrip accepts Unicode and control fixtures")
        for word in words {
            let folded = normalized(word)
            try expect(index.contains(folded) == expected.contains(folded),
                "Exact body match for \(text.debugDescription), \(word.debugDescription)")
            if !folded.isEmpty && !folded.contains(where: \.isWhitespace) {
                try expect(restoredBody?.contains(CanonicalSearchNeedle(folded)) == expected.contains(folded),
                    "Body-only packed search retains exact complete Unicode matching")
                try expect(restored?.contains(CanonicalSearchNeedle(folded)) == expected.contains(folded),
                    "Decoded body match for \(text.debugDescription), \(word.debugDescription)")
            }
        }
    }
    /// Reference for equivalent non-padded lines: the original canonical Set
    /// admits only their first raw spelling. Build DSX2 independently from that
    /// fact, including whole-body versus standalone orphan-mark normalization.
    /// This deliberately has no previous-line cache and does not call the
    /// production serializer to derive expected bytes.
    private static func equivalentLineReference(_ lines: [String], separator: String) throws -> (source: String, bytes: Data) {
        guard let first = lines.first, !first.isEmpty, lines.allSatisfy({ $0 == first }),
              lines.allSatisfy({ $0.utf8.elementsEqual($0.trimmingCharacters(in: .whitespacesAndNewlines).utf8) }) else {
            throw NSError(domain: "BoundedTextSearchTests", code: 20,
                userInfo: [NSLocalizedDescriptionKey: "Reference requires nonempty equivalent lines with no edge padding"])
        }
        let source = lines.joined(separator: separator)
        func canonical(_ value: String) -> String { value.precomposedStringWithCanonicalMapping }
        var packed = "", locations: [String: (Int, Int)] = [:]
        func intern(_ line: String) -> (Int, Int) {
            if let found = locations[line] { return found }
            if !packed.isEmpty { packed += "\n" }
            let range = (packed.utf8.count, line.utf8.count)
            packed += line; locations[line] = range
            return range
        }
        for line in canonical(normalized(source)).components(separatedBy: .newlines) { _ = intern(line) }
        let bodyEnd = packed.utf8.count
        let search = intern(canonical(normalized(first)))
        // The canonical Set skips all later equivalent lines, including raw-
        // distinct NFC/NFD/orphan text; its source range/count is always first.
        var result = Data([0x44, 0x53, 0x58, 0x32])
        func integer(_ value: Int) {
            for shift in stride(from: 0, to: 64, by: 8) {
                result.append(UInt8(truncatingIfNeeded: UInt64(value) >> shift))
            }
        }
        for number in [packed.utf8.count, bodyEnd, 40] { integer(number) }
        result.append(contentsOf: packed.utf8)
        for number in [0, first.utf16.count, search.0, search.1, first.count] { integer(number) }
        return (source, result)
    }

    private static func boundedRawDataRegressions() throws {
        try expect(PreviousRawDataLineCache.maximumBytes == 4_096,
            "Raw-line acceleration has a fixed4KiB retained-byte policy, not a source-text limit")
        func line(bytes: Int, unicode: Bool) -> String {
            let tail = " tailzephyr", prefix = bytes - tail.utf8.count
            return (unicode ? String(repeating: "é", count: prefix / 2) + String(repeating: "x", count: prefix % 2)
                : String(repeating: "x", count: prefix)) + tail
        }
        for unicode in [false, true] {
            for size in [4_095, 4_096, 4_097, 131_072] {
                let value = line(bytes: size, unicode: unicode), admitted = size <= 4_096
                try expect(value.utf8.count == size, "Boundary uses exact UTF8 bytes, not grapheme or UTF16 count")
                var cache = PreviousRawDataLineCache()
                try expect(!cache.matchesAndRemember(value), "First raw line cannot skip its canonical lookup")
                try expect(cache.retainedBytes == (admitted ? size : 0), "Exact4096byte cache admission and4097byte fallback")
                try expect(cache.matchesAndRemember(value) == admitted, "Only admitted identical raw bytes skip the repeated canonical lookup")
                try expect(cache.retainedBytes <= 4_096, "Repeated input cannot increase retained raw payload past4KiB")
                _ = cache.matchesAndRemember("seed")
                try expect(!cache.matchesAndRemember(line(bytes: 4_097, unicode: unicode)) && cache.retainedBytes == 0,
                    "Oversized input clears the earlier seed rather than preserving stale duplicate evidence")
                try expect(!cache.matchesAndRemember("seed") && cache.retainedBytes == 4,
                    "First small line after oversize must perform canonical lookup again")
                try expect(cache.matchesAndRemember("seed"), "Fresh exact-byte duplicate can accelerate after reset")
                let reference = try equivalentLineReference([value, value], separator: "\n")
                let prepared = PreparedSearchText(source: reference.source)
                try expect(prepared.serialized() == reference.bytes, "Admission/fallback retains full canonical-only DSX2 bytes at every boundary")
                try expect(prepared.bestLine(in: reference.source, matching: [CanonicalSearchNeedle("tailzephyr")])?
                    .utf8.elementsEqual(value.utf8) == true, "A131072byte original line and its distant tail remain complete, never truncated to cache budget")
                let single = PreparedSearchText(source: value)
                try expect(single.bestLine(in: value, matching: [CanonicalSearchNeedle("tailzephyr")])?
                    .utf8.elementsEqual(value.utf8) == true, "Single oversized source line remains searchable through its complete original tail")
                try compare(reference.source, words: ["tailzephyr", "not-present", "é", "x"])
            }
        }
        // Case324 from the rejected raw-Set experiment: these raw strings are
        // canonically equal but Foundation independently folds their leading
        // orphan marks differently. Original canonical Set behavior is required.
        let pairs = [("Café", "Cafe\u{301}"), ("\u{0323}\u{0301}", "\u{0301}\u{0323}")]
        for pair in pairs {
            try expect(pair.0 == pair.1 && !pair.0.utf8.elementsEqual(pair.1.utf8),
                "Canonical regression pair must have distinct raw bytes")
            var cache = PreviousRawDataLineCache()
            try expect(!cache.matchesAndRemember(pair.0) && !cache.matchesAndRemember(pair.1),
                "Raw-distinct canonical forms always reach the authoritative canonical Set")
            try expect(cache.matchesAndRemember(pair.1), "Only the exact previous raw spelling may skip lookup")
            for reversed in [false, true] {
                let first = reversed ? pair.1 : pair.0, second = reversed ? pair.0 : pair.1
                for separator in ["\n", "\r", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"] {
                    for framed in [false, true] {
                        let a = framed ? "alpha " + first + " token" : first
                        let b = framed ? "alpha " + second + " token" : second
                        let reference = try equivalentLineReference([a, b], separator: separator)
                        let prepared = PreparedSearchText(source: reference.source)
                        let decoded = PreparedSearchText.decode(prepared.serialized())
                        let index = SearchTextIndex(reference.source)
                        try expect(prepared.serialized() == reference.bytes,
                            "Both canonical raw orders preserve original first-row serialization, including orphan324")
                        try expect(decoded != nil, "Canonical boundary reference remains decodable")
                        for word in ["alpha", "cafe", "\u{0323}", "\u{0301}", "absent"] {
                            let query = normalized(word).precomposedStringWithCanonicalMapping
                            let expected = normalized(a).precomposedStringWithCanonicalMapping.contains(query) ? Array(a.utf8) : nil
                            let needles = [CanonicalSearchNeedle(query)]
                            try expect(prepared.bestLine(in: reference.source, matching: needles).map { Array($0.utf8) } == expected,
                                "Canonical first-row snippet uses exact original bytes, not String canonical equality")
                            try expect(decoded?.bestLine(in: reference.source, matching: needles).map { Array($0.utf8) } == expected,
                                "Decoded canonical first-row snippet retains raw spelling")
                            try expect(index.bestLine(matching: [query]).map { Array($0.utf8) } == expected,
                                "Actual SearchTextIndex keeps canonical first-row behavior after warm preparation")
                        }
                        try compare(reference.source, words: ["alpha", "cafe", "\u{0323}", "\u{0301}", "absent"])
                    }
                }
            }
        }
    }

    private static func oversizedSnippetBacking() throws {
        // Exercise the real8MiB production boundary: the complete body fits,
        // while200000 exact line ranges make its snippet index exceed that cap.
        // The index remains below the existing16MiB serialized-backing limit.
        let source = (0..<200_000).map { "unique\($0)" }.joined(separator: "\n")
        try autoreleasepool {
            let body = PreparedSearchText(source: source, includeSnippetRows: false)
            let full = PreparedSearchText(source: source, reusingBody: body)
            try expect(body.cost < SearchTextCache.expandedLimit && full.cost > SearchTextCache.expandedLimit,
                "The fixture crosses the real expanded-cache boundary only after snippet upgrade")
            try expect(full.serializedByteCount < 16 * 1_024 * 1_024 && SearchTextBacking(full) != nil,
                "The complete oversized index is eligible for existing bounded backing storage")
        }
        let index = SearchTextIndex(source)
        try expect(index.contains("unique199999") && index.preparationCount == 1,
            "The entire far-away tail is searchable from one fitting body preparation")
        try expect(index.bestLine(matching: ["unique199999"]) == "unique199999" && index.preparationCount == 2,
            "The first excerpt builds the oversized complete snippet index exactly once")
        for word in ["unique150000", "unique199999", "missing-token"] {
            let expected: String? = word == "missing-token" ? nil : word
            try expect(index.bestLine(matching: [word]) == expected && index.preparationCount == 2,
                "A retained body-only entry cannot hide complete backing or force repeated full preparation")
        }
        try expect(index.contains("unique0") && !index.contains("missing-token") && index.preparationCount == 2,
            "Body queries still use the fitting entry after repeated oversized excerpt reads")
        try expect(SearchTextCache.shared.retainedBytes <= SearchTextCache.expandedLimit,
            "Oversized excerpt reuse never expands the production memory budget")
    }

    private static func lazySnippets() throws {
        let source = String(repeating: "  Long repeated Café planning line  \n", count: 4_096)
            + "A shorter Café line\nShortest Café\nLate Zephyr"
        let body = PreparedSearchText(source: source, includeSnippetRows: false)
        let full = PreparedSearchText(source: source)
        try expect(!body.includesSnippetRows && full.includesSnippetRows && body.cost < full.cost,
            "Initial search retains body data without eagerly allocating snippet rows")
        let index = SearchTextIndex(source)
        try expect(!index.contains("absent") && index.contains("cafe"), "Cold negative and positive queries retain exact body matching")
        let expected = full.bestLine(in: source, matching: [CanonicalSearchNeedle("cafe")])
        try expect(index.bestLine(matching: ["cafe"]) == expected && expected == "Shortest Café",
            "The first excerpt lazily upgrades to the unchanged ranking and original spelling")
        try expect(index.contains("zephyr") && index.bestLine(matching: ["zephyr"]) == "Late Zephyr",
            "Body queries and other excerpts remain complete after the upgrade")
        let budget = SearchTextBackingBudget(limit: 0)
        let bodyBacking = SearchTextBacking(body, budget: budget)
        try expect(bodyBacking?.read()?.includesSnippetRows == false && bodyBacking?.read()?.contains(CanonicalSearchNeedle("zephyr")) == true,
            "Encrypted body-only spill preserves its preparation state and the far-away tail")
        let upgraded = PreparedSearchText(source: source, reusingBody: bodyBacking?.read())
        try expect(upgraded.serialized() == full.serialized(),
            "A restored body upgrades without re-folding the document or changing snippet rows")
        var invalidEmptyOffset = body.serialized()
        invalidEmptyOffset.replaceSubrange(28..<36, with: repeatElement(UInt8(255), count: 8))
        try expect(PreparedSearchText.decode(invalidEmptyOffset) == nil,
            "Body-only backing rejects an out-of-range empty-line offset")
        var malformed = full.serialized()
        malformed[3] = 0x42
        try expect(PreparedSearchText.decode(malformed) == nil,
            "Body-only format rejects hidden snippet rows instead of treating incomplete data as fully prepared")
    }

    static func main() throws {
        try concurrentCacheAndBacking()
        try concurrentIndexEviction()
        try delayedBodyEvictionCannotReplaceSnippets()
        try lazySnippets()
        try oversizedSnippetBacking()
        try boundedRawDataRegressions()
        let atoms = ["", "\0", "\r", "\n", "\r\n", "\t", " ", "\u{0085}", "\u{2028}", "\u{2029}",
            "\u{200b}", "\u{feff}", "\u{0301}", "\u{0345}", "\u{fe0f}", "\u{200d}", "\u{7f}",
            "Café", "Cafe\u{301}", "Straße", "STRASSE", "ﬃ", "ffi", "İ", "I", "ı", "Σσς", "שלום", "שָׁלוֹם",
            "가", "가", "ᄀ", "ᅡ", "👩🏽‍💻", "👩", "🏽", "💻", "🇮🇱", "🇮", "♥️", "♥", "नमस्ते", "مرحبا"]
        for first in atoms {
            try compare(first, words: atoms)
            for second in atoms {
                try compare(first + second, words: [first, second, first + second, "absent", "a", "e"])
            }
        }
        for separator in ["\r", "\n", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"] {
            try compare("needle" + separator + "late", words: ["needle", "late", "needlelate", separator,
                "needle" + separator + "late"])
        }
        let controls = (0...0x7f).map { String(UnicodeScalar($0)!) }
        for first in controls {
            for second in controls {
                let body = ("ab" + first + second + "cd").precomposedStringWithCanonicalMapping
                for word in ["ab", "bc", "cd", "abcd", "b" + first + second + "c", first, second] {
                    let needle = CanonicalSearchNeedle(word)
                    let actual = word.isEmpty ? body.contains(word) : needle.isContained(in: body, printableASCII: false)
                    try expect(actual == body.contains(word), "Canonical matcher preserves ASCII control semantics")
                }
            }
        }
        // Literal candidates inside clusters must not hide a later valid hit.
        for body in ["👩🏽‍💻 then 👩", "♥️ ♥", "a\u{301} a", String(repeating: "👩🏽‍💻", count: 100) + "👩"] {
            try compare(body, words: atoms)
        }
        // Default-ignorable scalars and controls must not accidentally join
        // separated letters or create substring matches across a boundary.
        for separator in ["\u{200b}", "\u{200d}", "\u{00ad}", "\u{feff}", "\0", "\u{2060}",
                          "\u{061c}", "\u{034f}", "\u{180e}", "\u{fe0f}", "\u{0301}"] {
            try compare("a" + separator + "b", words: ["ab", "a", "b", separator, "a" + separator + "b"])
            try compare("Cafe" + separator + "x", words: ["cafex", "cafe", "é", "ex", separator])
        }
        for text in ["ß", "ss", "ﬃ", "ffi", "a\u{0323}\u{0301}", "a\u{0301}\u{0323}"] {
            try compare(text, words: ["ß", "ss", "ﬃ", "ffi", "a", "á", "ạ", "a\u{0323}\u{0301}"])
        }
        let repeated = String(repeating: "Fictional Café שלום 👩🏽‍💻 preserved.\n", count: 2_048) + "late Zephyr"
        try compare(repeated, words: ["cafe", "שלום", "👩", "👩🏽‍💻", "zephyr", "not-present"])
        let unique = (0..<1_024).map { "Line \($0) Cafe\u{301} שלום \(String($0, radix: 16))" }.joined(separator: "\n")
        try compare(unique, words: ["line", "café", "שלום", "3ff", "1023", "not-present"])

        let padding = [" ", "\t", "\u{00a0}", "\u{2003}", "\u{202f}", "\u{3000}"]
        let paddedWords = ["alpha", "cafe", "שלום", "👩", "👩🏽‍💻", "\u{feff}", "\u{034f}", "\u{fe0f}", "absent"]
        for pad in padding {
            for middle in ["Alpha", "Cafe\u{301}", "שָׁלוֹם", "👩🏽‍💻", "\u{feff}alpha", "\u{034f}alpha", "\u{fe0f}", "\u{0301}"] {
                let source = pad + middle + pad + "\n" + pad + middle + "\n alpha z \n\talpha a\t"
                try compare(source, words: paddedWords + [pad, source])
                let prepared = PreparedSearchText(source: source)
                let restored = PreparedSearchText.decode(prepared.serialized())
                for word in paddedWords {
                    let needles = [CanonicalSearchNeedle(normalized(word))]
                    try expect(restored?.bestLine(in: source, matching: needles).map { Array($0.utf8) }
                        == prepared.bestLine(in: source, matching: needles).map { Array($0.utf8) },
                        "Trimmed subranges retain decoded snippet spelling and tie order")
                }
            }
        }
        let paddedSingle = "  Alpha Café שלום 👩🏽‍💻\t "
        let paddedPrepared = PreparedSearchText(source: paddedSingle)
        try expect(paddedPrepared.text.utf8.elementsEqual(normalized(paddedSingle)
            .precomposedStringWithCanonicalMapping.utf8),
            "A padded single line retains the full body without duplicating its trimmed snippet")
        try expect(paddedPrepared.bestLine(in: paddedSingle, matching: [CanonicalSearchNeedle("alpha")])?
            .utf8.elementsEqual("Alpha Café שלום 👩🏽‍💻".utf8) == true,
            "Reused subrange still displays the trimmed original spelling")
        // The unchanged release fixture has a trailing space in every body.
        // Its complete 10k working set must fit the existing expanded limit.
        var paddedFixtureCost = 0
        for index in 0..<10_000 {
            paddedFixtureCost += autoreleasepool {
                let cohort = String(format: "cohort%03d", index % 97)
                let source = "Synthetic performance \(cohort) record \(index). "
                    + String(repeating: "Fictional content only. ", count: 12)
                return PreparedSearchText(source: source).cost
            }
        }
        try expect(paddedFixtureCost <= SearchTextCache.expandedLimit,
            "Unchanged 10k padded-body working set fits the existing 8MiB cache budget")

        let fixtureSource = "Private Café שלום"
        let value = PreparedSearchText(source: fixtureSource)
        let serialized = value.serialized()
        try expect(PreparedSearchText.decode(serialized)?.text == value.text, "Packed index roundtrip")
        try expect(PreparedSearchText.decode(serialized)?.bestLine(in: fixtureSource,
            matching: [CanonicalSearchNeedle("cafe")])?.utf8.elementsEqual(fixtureSource.utf8) == true,
            "Decoded snippet keeps original source spelling")
        for source in ["\r\u{0301}", "ffi alpha\nxx alpha\nﬃ alpha", "👩🏽‍💻\n👩", " Cafe\u{301} \n Café "] {
            let prepared = PreparedSearchText(source: source)
            let restored = PreparedSearchText.decode(prepared.serialized())
            for word in ["alpha", "cafe", "👩", "\u{0301}"] {
                let words = [CanonicalSearchNeedle(word)]
                try expect(restored?.bestLine(in: source, matching: words).map { Array($0.utf8) }
                    == prepared.bestLine(in: source, matching: words).map { Array($0.utf8) },
                    "Decoded snippet preserves normalization exceptions and ties")
            }
        }
        for source in ["\u{feff}", "\u{feff}alpha", "\u{feff}👩🏽‍💻", "alpha\n\u{feff}late"] {
            let prepared = PreparedSearchText(source: source)
            let restored = PreparedSearchText.decode(prepared.serialized())
            try expect(restored?.text.utf8.elementsEqual(prepared.text.utf8) == true,
                "Packed UTF8 retains a leading BOM as searchable source content")
            for word in ["\u{feff}", "alpha", "👩🏽‍💻", "late", "absent"] {
                try expect(restored?.contains(CanonicalSearchNeedle(word)) == normalized(source).contains(word),
                    "Decoded BOM content retains exact body offsets and matches")
            }
        }
        var wrongMagic = serialized
        wrongMagic[0] = 0
        try expect(PreparedSearchText.decode(wrongMagic) == nil, "Unknown packed format is rejected")
        var trailingByte = serialized
        trailingByte.append(0)
        try expect(PreparedSearchText.decode(trailingByte) == nil, "Trailing packed data is rejected")
        for cut in [0, 1, 4, 12, 27, serialized.count - 1] {
            try expect(PreparedSearchText.decode(Data(serialized.prefix(cut))) == nil,
                "Truncated packed index is rejected")
        }
        for offset in [4, 12, 20] {
            var oversized = serialized
            oversized.replaceSubrange(offset..<(offset + 8), with: repeatElement(UInt8(255), count: 8))
            try expect(PreparedSearchText.decode(oversized) == nil, "Oversized packed field is rejected")
        }
        var malformedRow = serialized
        malformedRow.replaceSubrange((malformedRow.count - 24)..<(malformedRow.count - 16),
            with: repeatElement(UInt8(255), count: 8))
        try expect(PreparedSearchText.decode(malformedRow) == nil, "Out-of-range packed search row is rejected")
        let cluster = PreparedSearchText(source: "👩🏽‍💻").serialized()
        for field in [12, cluster.count - 24] {
            var interior = cluster
            // Four UTF8 bytes end the first emoji scalar inside its ZWJ cluster.
            interior.replaceSubrange(field..<(field + 8), with: [4, 0, 0, 0, 0, 0, 0, 0])
            if field != 12 {
                interior.replaceSubrange((cluster.count - 16)..<(cluster.count - 8),
                    with: repeatElement(UInt8(0), count: 8))
            }
            try expect(PreparedSearchText.decode(interior) == nil, "Packed ranges cannot split a grapheme cluster")
        }
        var invalidUTF8 = cluster
        invalidUTF8[28] = 0xff
        try expect(PreparedSearchText.decode(invalidUTF8) == nil, "Invalid packed UTF8 is rejected")
        let budget = SearchTextBackingBudget(limit: 0)
        var backing: SearchTextBacking? = SearchTextBacking(value, budget: budget)
        guard let file = backing?.file else { throw NSError(domain: "BoundedTextSearchTests", code: 2) }
        let directory = file.deletingLastPathComponent()
        try expect(backing?.read()?.text == value.text, "Encrypted spill restores exact content")
        try expect(budget.retainedBytes == 0, "Spill does not consume compressed-memory budget")
        let bytes = try Data(contentsOf: file)
        try expect(bytes.range(of: Data(fixtureSource.utf8)) == nil, "Spill contains no plaintext source")
        let filePermissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        let directoryPermissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        try expect(filePermissions?.intValue == 0o600 && directoryPermissions?.intValue == 0o700,
            "Spill and directory are private")
        var damaged = bytes
        damaged[damaged.startIndex] ^= 1
        try damaged.write(to: file)
        try expect(backing?.read() == nil, "Corrupt spill fails authenticated decoding")
        backing = nil
        try expect(!FileManager.default.fileExists(atPath: file.path)
            && !FileManager.default.fileExists(atPath: directory.path), "Only owned spill files and empty directory are removed")

        let noDiskBudget = SearchTextBackingBudget(limit: 0, diskLimit: 0)
        try expect(SearchTextBacking(value, budget: noDiskBudget) == nil,
            "Unavailable cache budget falls back without retaining derived data")
        let payload = Data("bounded cache payload".utf8)
        let ciphertextSize = payload.count + 28
        let exactBudget = SearchTextBackingBudget(limit: 0, diskLimit: ciphertextSize, fileLimit: 1)
        guard let exact = exactBudget.write(payload) else { throw NSError(domain: "BoundedTextSearchTests", code: 4) }
        try expect(exactBudget.retainedDiskBytes == ciphertextSize && exactBudget.retainedFileCount == 1,
            "Exact disk budget accepts one encrypted value")
        try expect(exactBudget.write(payload) == nil,
            "Disk/file quota cannot be exceeded by a second value")
        exactBudget.release(0, file: exact.url)
        try expect(exactBudget.retainedDiskBytes == 0 && exactBudget.retainedFileCount == 0,
            "Backing release clears both disk charges")
        let underBudget = SearchTextBackingBudget(limit: 0, diskLimit: ciphertextSize - 1)
        try expect(underBudget.write(payload) == nil,
            "One byte below ciphertext size rejects the spill")
        let oversizedText = String(repeating: "q", count: 16 * 1_024 * 1_024)
        let oversized = PreparedSearchText(source: oversizedText)
        try expect(SearchTextBacking(oversized, budget: noDiskBudget) == nil,
            "Oversized serialized input is rejected before serialized allocation")

        let symlinkBudget = SearchTextBackingBudget(limit: 0)
        var symlinkBacking: SearchTextBacking? = SearchTextBacking(value, budget: symlinkBudget)
        guard let symlinkFile = symlinkBacking?.file else { throw NSError(domain: "BoundedTextSearchTests", code: 3) }
        let renamed = symlinkFile.appendingPathExtension("owned-test-original")
        try FileManager.default.moveItem(at: symlinkFile, to: renamed)
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: renamed)
        try expect(symlinkBacking?.read() == nil, "Spill reads refuse a substituted symlink")
        try FileManager.default.removeItem(at: symlinkFile)
        try expect(Darwin.mkfifo(symlinkFile.path, mode_t(0o600)) == 0, "Create owned FIFO fixture")
        try expect(symlinkBacking?.read() == nil, "Spill reads reject a FIFO without blocking")
        try FileManager.default.removeItem(at: renamed)
        symlinkBacking = nil

        let cleanupBudget = SearchTextBackingBudget(limit: 0)
        guard let cleanupFile = cleanupBudget.write(payload) else { throw NSError(domain: "BoundedTextSearchTests", code: 5) }
        let cleanupDirectory = cleanupFile.url.deletingLastPathComponent()
        let unrelated = cleanupDirectory.appendingPathComponent("unrelated-fixture")
        try payload.write(to: unrelated)
        cleanupBudget.removeOwnedFiles()
        try expect(!FileManager.default.fileExists(atPath: cleanupFile.url.path)
            && FileManager.default.fileExists(atPath: unrelated.path), "Termination cleanup removes only registered files")
        try expect(cleanupBudget.retainedDiskBytes == 0 && cleanupBudget.retainedFileCount == 0,
            "Termination cleanup clears owned file charges")
        try FileManager.default.removeItem(at: unrelated)
        cleanupBudget.removeOwnedFiles()
        try expect(!FileManager.default.fileExists(atPath: cleanupDirectory.path), "Empty owned directory is removed")

        let cache = SearchTextCache(maximumCost: value.cost * 2)
        let first = UUID(), second = UUID(), third = UUID()
        cache.insert(value, for: first); cache.insert(value, for: second)
        _ = cache.value(for: first)
        cache.insert(value, for: third)
        try expect(cache.value(for: second) == nil && cache.value(for: first) != nil
            && cache.value(for: third) != nil, "Expanded cache evicts the least recently used index")
        try expect(cache.retainedBytes <= value.cost * 2, "Expanded cache enforces its byte charge")
        cache.remove(first); cache.remove(third)
        try expect(cache.retainedBytes == 0, "Explicit invalidation releases all cache charges")

        // A combined predicate may skip the second body only when it is the
        // same immutable index. Different bodies and replacement spellings
        // must remain independently searchable through every query surface.
        let originals: [String?] = [nil, "", "Original Zephyr", "Cafe\u{301} שלום", "👩🏽‍💻", "\r\u{0301}"]
        let bodyWords = ["", "zephyr", "borealis", "cafe", "שלום", "👩", "👩🏽‍💻", "\u{0301}", "\r", "\0", "not-present"]
        for original in originals {
            let capture = Capture(kind: .document, originalText: original, title: "Unrelated")
            let states = [original ?? "", "Second Borealis", "", original ?? "", "Café שלום", "Café שלום", "👩", "\r\u{0301}"]
            for indexed in states {
                capture.indexedText = indexed
                for word in bodyWords {
                    let expected = normalized(original ?? "").contains(word) || normalized(indexed).contains(word)
                    try expect(capture.bodyContains(word) == expected,
                        "Combined body matching preserves distinct, nil, identical and replaced sources")
                }
            }
        }
        let spelling = Capture(kind: .document, originalText: "Cafe\u{301}", title: "Unrelated")
        spelling.indexedText = "Cafe\u{301}"
        _ = spelling.bodyContains("absent")
        spelling.indexedText = "Café"
        try expect(spelling.indexedTextBestLine(matching: ["cafe"])?.utf8.elementsEqual("Café".utf8) == true,
            "Canonical equality cannot reuse a different original snippet spelling")
        let unchanged = Capture(kind: .document, title: "Unrelated")
        unchanged.indexedText = "Stable Café Borealis"
        try expect(unchanged.bodyContains("borealis"), "Warm a separate indexed body")
        let unchangedCharge = SearchTextCache.shared.retainedBytes
        unchanged.indexedText = String(decoding: Array(unchanged.indexedText.utf8), as: UTF8.self)
        try expect(SearchTextCache.shared.retainedBytes == unchangedCharge && unchanged.bodyContains("borealis"),
            "Assigning identical bytes retains the prepared index")
        unchanged.indexedText = "Removed value"
        try expect(!unchanged.bodyContains("borealis") && unchanged.bodyContains("removed"),
            "Changing indexed bytes invalidates only the old indexed body")

        let queryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-SharedBody-\(UUID())")
        try FileManager.default.createDirectory(at: queryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: queryRoot) }
        let workspace = WorkspaceStore(root: queryRoot)
        workspace.mode = .collection
        let shared = Capture(kind: .document, originalText: "Zephyr Café", title: "Unrelated")
        shared.indexedText = "Zephyr Café"
        let distinct = Capture(kind: .document, originalText: "Zephyr", title: "Unrelated")
        distinct.indexedText = "Borealis"
        let bodies = [shared, distinct]
        let queryCases: [(String, Set<UUID>)] = [
            ("zephyr", [shared.id, distinct.id]), ("cafe", [shared.id]),
            ("borealis", [distinct.id]), ("zephyr borealis", [distinct.id]), ("absent", [])
        ]
        for (query, expected) in queryCases {
            try expect(Set(CaptureSearch.groups(captures: bodies, query: query, filter: .all,
                includeContext: false).flatMap(\.entries).filter(\.isMatch).map(\.id)) == expected,
                "Global search retains exact IDs for shared and separate bodies")
            try expect(Set(WorkspaceQuery.items(bodies, workspace: workspace, project: nil,
                filter: .all, query: query).map(\.id)) == expected,
                "Workspace search retains exact IDs for shared and separate bodies")
            try expect(Set(ExplorerQuery.items(bodies, workspace: workspace, project: nil,
                filter: .all, pinnedOnly: false, query: query).map(\.id)) == expected,
                "Explorer search retains exact IDs for shared and separate bodies")
        }

        let capture = Capture(kind: .document, originalText: "Original Zephyr", title: "Unrelated")
        capture.indexedText = "First Café שלום"
        try expect(capture.originalTextContains("zephyr") && capture.indexedTextContains("cafe"), "Both bodies searchable")
        capture.indexedText = "Second Borealis"
        try expect(!capture.indexedTextContains("cafe") && capture.indexedTextContains("borealis"), "Replacement invalidates index")
        capture.indexedText = ""
        try expect(!capture.indexedTextContains("borealis"), "Removal invalidates index")
        print("PASS: \(checks) bounded search, canonical matching, eviction, private spill and invalidation checks")
    }
}
