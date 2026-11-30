import Foundation
import Darwin

/// An immutable revision first prepares searchable body text. Snippet rows are
/// added only when requested. Packed strings and fixed-width ranges restore
/// exact matching and original spelling within the shared cache budgets.
// Source/key/cache are immutable. preparationLock serializes this index's
// preparation and counter; eviction callbacks use only BackingSlot's separate
// lock, never another index's preparationLock while a cache insert is running.
final class SearchTextIndex: @unchecked Sendable {
    private let source: String
    private let key = UUID()
    private let cache: SearchTextCache
    private let backing: BackingSlot
    private let preparationLock = NSLock()
    private var preparations = 0
    /// Diagnostic count of expensive preparation, excluding cache/backing reads.
    var preparationCount: Int {
        preparationLock.lock(); defer { preparationLock.unlock() }
        return preparations
    }

    init(_ source: String, cache: SearchTextCache = .shared, backingBudget: SearchTextBackingBudget = .shared) {
        self.source = source
        self.cache = cache
        self.backing = BackingSlot(budget: backingBudget)
    }
    deinit { cache.remove(key) }

    /// Independent callback state avoids lock cycles across two indices being
    /// evicted by concurrent inserts. A revision rejects delayed body-only
    /// eviction results after the index has prepared its full snippet rows.
    private final class BackingSlot: @unchecked Sendable {
        private let lock = NSLock()
        private let budget: SearchTextBackingBudget
        private var generation = UUID()
        private var value: SearchTextBacking?

        init(budget: SearchTextBackingBudget) { self.budget = budget }

        func restored() -> (generation: UUID, value: PreparedSearchText?) {
            lock.lock()
            let saved = (generation, value)
            lock.unlock()
            return (saved.0, saved.1?.read())
        }

        func beginPreparation() -> UUID {
            lock.lock(); defer { lock.unlock() }
            generation = UUID()
            value = nil
            return generation
        }

        func preserve(_ prepared: PreparedSearchText, generation expected: UUID) {
            lock.lock()
            let admitted = generation == expected && value == nil
            lock.unlock()
            guard admitted, let result = SearchTextBacking(prepared, budget: budget) else { return }
            // Compression/file I/O above must not hold this slot or the global
            // cache lock. A newer preparation may have won while it ran.
            lock.lock(); defer { lock.unlock() }
            guard generation == expected, value == nil else { return }
            value = result
        }
    }

    func contains(_ word: String) -> Bool {
        guard !word.isEmpty, !word.contains(where: \.isWhitespace) else {
            return CaptureSearch.normalized(source).contains(word)
        }
        return prepared().contains(CanonicalSearchNeedle(word))
    }

    // A one-pass excerpt on a typical OCR document is cheaper than building
    // offsets for every line. Bound the transient line strings and keep large
    // legacy documents on the shared, budgeted index.
    static let directExcerptByteLimit = 512 * 1_024

    func bestLine(matching words: [String]) -> String? {
        if source.utf8.count <= Self.directExcerptByteLimit {
            return bestLineByScanning(matching: words)
        }
        return prepared(needsSnippets: true).bestLine(in: source, matching: words.map(CanonicalSearchNeedle.init))
    }

    private func bestLineByScanning(matching words: [String]) -> String? {
        let whitespace = CharacterSet.whitespacesAndNewlines
        var seen = Set<String>()
        var best: String?
        var bestScore = 0
        var shortest = Int.max
        for line in source.components(separatedBy: .newlines) {
            guard let first = line.unicodeScalars.first, let last = line.unicodeScalars.last else { continue }
            let candidate = whitespace.contains(first) || whitespace.contains(last)
                ? line.trimmingCharacters(in: whitespace) : line
            guard !candidate.isEmpty, seen.insert(candidate).inserted else { continue }
            let folded = CaptureSearch.normalized(candidate)
            let score = words.reduce(0) { $0 + (folded.contains($1) ? 1 : 0) }
            guard score > 0, score >= bestScore else { continue }
            let length = candidate.count
            if score > bestScore || length < shortest {
                best = candidate
                bestScore = score
                shortest = length
            }
        }
        return best
    }

    private func prepared(needsSnippets: Bool = false) -> PreparedSearchText {
        preparationLock.lock(); defer { preparationLock.unlock() }
        let cached = cache.value(for: key)
        if let cached, !needsSnippets || cached.includesSnippetRows { return cached }
        // A small body can remain cached when its upgraded snippet index is
        // too large for the expanded budget. Prefer a compatible backing over
        // that incomplete cache entry before considering another preparation.
        let saved = backing.restored()
        let restored = saved.value
        if let restored, !needsSnippets || restored.includesSnippetRows {
            return retain(restored, generation: saved.generation)
        }
        let available = cached ?? restored
        // Search visits every body, while excerpts are needed only for matches.
        // Defer original-line scanning and ranking until an excerpt is requested.
        // A body-only backing cannot stand in for the upgraded snippet index.
        let generation = backing.beginPreparation()
        preparations += 1
        return retain(PreparedSearchText(source: source, includeSnippetRows: needsSnippets, reusingBody: available),
            generation: generation)
    }

    private func retain(_ value: PreparedSearchText, generation: UUID) -> PreparedSearchText {
        let retained = cache.insert(value, for: key) { [weak backing = self.backing] evicted in
            backing?.preserve(evicted, generation: generation)
        }
        if !retained { backing.preserve(value, generation: generation) }
        return value
    }
}

/// One bounded previous raw candidate; canonical Set<String> remains authoritative.
struct PreviousRawDataLineCache {
    static let maximumBytes = 4_096
    private var lastRawData: Data?
    var retainedBytes: Int { lastRawData?.count ?? 0 }

    mutating func matchesAndRemember(_ candidate: String) -> Bool {
        // Count, encoding allocation/copy, comparison and replacement all occur
        // inside the caller's constructor timer. Never encode an oversized line.
        guard candidate.utf8.count <= Self.maximumBytes,
              let bytes = candidate.data(using: .utf8), bytes.count <= Self.maximumBytes else {
            lastRawData = nil
            return false
        }
        let repeated = lastRawData.map { $0 == bytes } ?? false
        lastRawData = bytes
        return repeated
    }
}

struct PreparedSearchText: Sendable {
    private static let rowBytes = 5 * MemoryLayout<UInt64>.size
    private static let headerBytes = 4 + 3 * MemoryLayout<UInt64>.size
    let text: String
    private let bodyEnd: Int
    // A leading empty folded line can be interned without appearing in the
    // packed body. Preserve its exact position for byte-identical snippet upgrades.
    private let emptyBodyLineOffset: Int?
    private let rows: Data
    private let ascii: Bool
    let includesSnippetRows: Bool

    private struct Row {
        let sourceLocation: Int
        let sourceLength: Int
        let searchLocation: Int
        let searchLength: Int
        let count: Int
    }

    init(source: String, includeSnippetRows: Bool = true, reusingBody preparedBody: PreparedSearchText? = nil) {
        includesSnippetRows = includeSnippetRows
        var packed = ""
        var ranges: [String: (Int, Int)] = [:]
        func append(_ value: String) -> (Int, Int) {
            if let range = ranges[value] { return range }
            if !packed.isEmpty { packed.append("\n") }
            let range = (packed.utf8.count, value.utf8.count)
            packed.append(value)
            ranges[value] = range
            return range
        }
        func canonical(_ value: String) -> String {
            value.utf8.allSatisfy { $0 < 0x80 } ? value : value.precomposedStringWithCanonicalMapping
        }
        // Whole-body folding preserves newline/orphan-mark normalization. A
        // query word has no whitespace, so it cannot span the separating LF.
        let reusable = preparedBody.flatMap { $0.includesSnippetRows ? nil : $0 }
        let foldedBody = reusable?.text ?? canonical(CaptureSearch.normalized(source))
        for line in foldedBody.components(separatedBy: .newlines) { _ = append(line) }
        if let reusable {
            // Re-intern the already normalized unique body lines, not the full
            // original document. Restore the possibly invisible empty-line entry.
            ranges.removeValue(forKey: "")
            if let offset = reusable.emptyBodyLineOffset { ranges[""] = (offset, 0) }
        }
        bodyEnd = packed.utf8.count
        emptyBodyLineOffset = ranges[""]?.0
        packed.makeContiguousUTF8()
        guard includeSnippetRows else {
            text = packed
            rows = Data()
            ascii = packed.utf8.allSatisfy { $0 < 0x80 }
            return
        }
        // Reuse padded body lines for snippet matching when trimming leaves an
        // exact, complete-grapheme slice. Keep the full body prefix unchanged;
        // independently folded snippet exceptions still append below.
        for (line, range) in Array(ranges) {
            if let trimmed = Self.trimmedRange(of: line, at: range.0, in: packed),
               ranges[trimmed.text] == nil {
                ranges[trimmed.text] = (trimmed.location, trimmed.length)
            }
        }

        var selected: [Row] = []
        var foldedLines: [String: Int] = [:]
        var originals = Set<String>()
        var previousRawData = PreviousRawDataLineCache()
        // Repeated NSRange reads on a UTF8-backed Swift NSString repeatedly
        // bridge its character storage. One Foundation UTF16 copy keeps line
        // scanning linear while preserving exact source offsets and spelling.
        let original = Array(source.utf16).withUnsafeBufferPointer { units in
            guard let base = units.baseAddress else { return NSString() }
            return NSString(characters: base, length: units.count)
        }
        let trimSet = CharacterSet.whitespacesAndNewlines.inverted
        var start = 0
        while start < original.length {
            let newline = original.rangeOfCharacter(from: .newlines,
                range: NSRange(location: start, length: original.length - start))
            let end = newline.location == NSNotFound ? original.length : newline.location
            let lineRange = NSRange(location: start, length: end - start)
            let first = original.rangeOfCharacter(from: trimSet, range: lineRange)
            if first.location != NSNotFound {
                let last = original.rangeOfCharacter(from: trimSet, options: .backwards, range: lineRange)
                let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
                let candidate = original.substring(with: range)
                let repeatedRawLine = previousRawData.matchesAndRemember(candidate)
                if !repeatedRawLine && originals.insert(candidate).inserted {
                    let folded = canonical(CaptureSearch.normalized(candidate))
                    let search = append(folded)
                    let row = Row(sourceLocation: range.location, sourceLength: range.length,
                        searchLocation: search.0, searchLength: search.1, count: candidate.count)
                    if let index = foldedLines[folded] {
                        if row.count < selected[index].count { selected[index] = row }
                    } else {
                        foldedLines[folded] = selected.count
                        selected.append(row)
                    }
                }
            }
            if newline.location == NSNotFound { break }
            start = NSMaxRange(newline)
        }
        var metadata = Data(capacity: selected.count * Self.rowBytes)
        for row in selected {
            for value in [row.sourceLocation, row.sourceLength, row.searchLocation, row.searchLength, row.count] {
                Self.append(value, to: &metadata)
            }
        }
        packed.makeContiguousUTF8()
        text = packed
        rows = metadata
        ascii = packed.utf8.allSatisfy { $0 < 0x80 }
    }

    private static func trimmedRange(of line: String, at offset: Int, in packed: String)
        -> (text: String, location: Int, length: Int)? {
        let whitespace = CharacterSet.whitespacesAndNewlines
        guard let first = line.unicodeScalars.first, let last = line.unicodeScalars.last,
              whitespace.contains(first) || whitespace.contains(last) else { return nil }
        let trimmed = line.trimmingCharacters(in: whitespace)
        guard !trimmed.isEmpty, let match = line.range(of: trimmed, options: .literal) else { return nil }
        let relative = line.utf8.distance(from: line.utf8.startIndex, to: match.lowerBound)
        let length = trimmed.utf8.count
        guard relative <= packed.utf8.count, offset <= packed.utf8.count - relative else { return nil }
        let location = offset + relative
        guard let lower = packed.utf8.index(packed.utf8.startIndex, offsetBy: location,
                                          limitedBy: packed.utf8.endIndex),
              let upper = packed.utf8.index(lower, offsetBy: length, limitedBy: packed.utf8.endIndex),
              String.Index(lower, within: packed) != nil, String.Index(upper, within: packed) != nil,
              packed[lower..<upper].utf8.elementsEqual(trimmed.utf8) else { return nil }
        return (trimmed, location, length)
    }

    private init(text: String, bodyEnd: Int, rows: Data, includesSnippetRows: Bool, emptyBodyLineOffset: Int?) {
        self.text = text; self.bodyEnd = bodyEnd; self.rows = rows
        self.includesSnippetRows = includesSnippetRows
        self.emptyBodyLineOffset = emptyBodyLineOffset
        ascii = text.utf8.allSatisfy { $0 < 0x80 }
    }

    var cost: Int { 256 + rows.count + text.utf8.count * (ascii ? 1 : 2) }
    var serializedByteCount: Int { Self.headerBytes + (includesSnippetRows ? 0 : 8) + rows.count + text.utf8.count }

    private func range(_ location: Int, _ length: Int) -> Range<String.Index> {
        let start = text.utf8.index(text.utf8.startIndex, offsetBy: location)
        let end = text.utf8.index(start, offsetBy: length)
        return start..<end
    }

    func contains(_ needle: CanonicalSearchNeedle) -> Bool {
        needle.isContained(in: text, printableASCII: ascii, range: range(0, bodyEnd))
    }

    func bestLine(in source: String, matching words: [CanonicalSearchNeedle]) -> String? {
        var best: Row?
        var bestScore = 0
        rows.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: rows.count, by: Self.rowBytes) {
                let row = Self.row(bytes, at: offset)
                let bounds = range(row.searchLocation, row.searchLength)
                let score = words.reduce(0) {
                    $0 + ($1.isContained(in: text, printableASCII: ascii, range: bounds) ? 1 : 0)
                }
                guard score > 0 else { continue }
                if best == nil || score > bestScore || (score == bestScore &&
                    (row.count < best!.count || (row.count == best!.count && row.sourceLocation < best!.sourceLocation))) {
                    best = row; bestScore = score
                }
            }
        }
        guard let best else { return nil }
        let original = source as NSString
        guard best.sourceLocation <= original.length,
              best.sourceLength <= original.length - best.sourceLocation else { return nil }
        return original.substring(with: NSRange(location: best.sourceLocation, length: best.sourceLength))
    }

    func serialized() -> Data {
        var data = Data(capacity: serializedByteCount)
        // Preserve the complete DSX2 representation; DSXB carries only its body.
        data.append(contentsOf: [0x44, 0x53, 0x58, includesSnippetRows ? 0x32 : 0x42])
        Self.append(text.utf8.count, to: &data)
        Self.append(bodyEnd, to: &data)
        Self.append(rows.count, to: &data)
        if !includesSnippetRows { Self.append(emptyBodyLineOffset.map { $0 + 1 } ?? 0, to: &data) }
        data.append(contentsOf: text.utf8)
        data.append(rows)
        return data
    }

    static func decode(_ data: Data) -> PreparedSearchText? {
        guard data.count >= Self.headerBytes, data.prefix(3).elementsEqual([0x44, 0x53, 0x58]),
              data[3] == 0x32 || data[3] == 0x42 else { return nil }
        let includesSnippetRows = data[3] == 0x32
        let headerBytes = Self.headerBytes + (includesSnippetRows ? 0 : 8)
        guard data.count >= headerBytes else { return nil }
        let fields = data.withUnsafeBytes { bytes in
            (integer(bytes, at: 4), integer(bytes, at: 12), integer(bytes, at: 20))
        }
        guard let textLength = fields.0, let bodyEnd = fields.1, let rowLength = fields.2,
              textLength <= data.count - headerBytes, bodyEnd <= textLength,
              rowLength == data.count - headerBytes - textLength, rowLength % rowBytes == 0,
              includesSnippetRows || (rowLength == 0 && bodyEnd == textLength) else { return nil }
        let emptyBodyLineOffset: Int?
        if includesSnippetRows { emptyBodyLineOffset = nil }
        else {
            guard let encoded = data.withUnsafeBytes({ integer($0, at: Self.headerBytes) }),
                  encoded == 0 || encoded - 1 <= bodyEnd else { return nil }
            emptyBodyLineOffset = encoded == 0 ? nil : encoded - 1
        }
        let encodedText = data[headerBytes..<(headerBytes + textLength)]
        // Foundation's data decoder consumes a leading BOM. The BOM is source
        // content here, and every stored range is relative to its exact bytes.
        let text = String(decoding: encodedText, as: UTF8.self)
        guard text.utf8.count == textLength, text.utf8.elementsEqual(encodedText) else { return nil }
        let rows = Data(data[(headerBytes + textLength)...])
        func isBoundary(_ position: Int) -> Bool {
            if position == 0 || position == textLength { return true }
            // ASCII neighbors are separate graphemes except CRLF. Checking
            // them directly avoids rescanning Unicode boundaries for every row.
            let before = data[headerBytes + position - 1]
            let after = data[headerBytes + position]
            if before < 0x80 && after < 0x80 { return before != 13 || after != 10 }
            let index = text.utf8.index(text.utf8.startIndex, offsetBy: position)
            return String.Index(index, within: text) != nil
        }
        let valid = rows.withUnsafeBytes { bytes -> Bool in
            for offset in stride(from: 0, to: rows.count, by: rowBytes) {
                for field in 0..<5 where integer(bytes, at: offset + field * 8) == nil { return false }
                let row = Self.row(bytes, at: offset)
                guard row.searchLocation <= textLength, row.searchLength <= textLength - row.searchLocation,
                      row.sourceLength <= Int.max - row.sourceLocation else { return false }
                guard isBoundary(row.searchLocation),
                      isBoundary(row.searchLocation + row.searchLength) else { return false }
            }
            return true
        }
        guard valid, isBoundary(bodyEnd), emptyBodyLineOffset.map(isBoundary) ?? true else { return nil }
        return PreparedSearchText(text: text, bodyEnd: bodyEnd, rows: rows, includesSnippetRows: includesSnippetRows,
                                  emptyBodyLineOffset: emptyBodyLineOffset)
    }

    private static func append(_ value: Int, to data: inout Data) {
        var number = UInt64(value).littleEndian
        withUnsafeBytes(of: &number) { data.append(contentsOf: $0) }
    }
    private static func integer(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Int? {
        let value = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        return value <= UInt64(Int.max) ? Int(value) : nil
    }
    private static func row(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Row {
        Row(sourceLocation: integer(bytes, at: offset)!, sourceLength: integer(bytes, at: offset + 8)!,
            searchLocation: integer(bytes, at: offset + 16)!, searchLength: integer(bytes, at: offset + 24)!,
            count: integer(bytes, at: offset + 32)!)
    }
}

/// Native String containment compares canonically equivalent grapheme clusters.
/// NFC plus literal search finds the same byte sequences; accepting only whole
/// grapheme boundaries excludes partial emoji, CRLF and combining clusters.
struct CanonicalSearchNeedle {
    let text: String
    let isEmpty: Bool
    private let printableASCII: Bool

    init(_ word: String) {
        printableASCII = word.utf8.allSatisfy { $0 >= 0x20 && $0 <= 0x7e }
        var canonical = printableASCII ? word : word.precomposedStringWithCanonicalMapping
        canonical.makeContiguousUTF8()
        text = canonical
        isEmpty = word.isEmpty
    }

    func isContained(in text: String, printableASCII bodyIsASCII: Bool,
                     range requestedRange: Range<String.Index>? = nil) -> Bool {
        let bounds = requestedRange ?? (text.startIndex..<text.endIndex)
        if isEmpty { return String(text[bounds]).contains(self.text) }
        return text.utf8.withContiguousStorageIfAvailable { source in
            self.text.utf8.withContiguousStorageIfAvailable { needle in
                byteContains(in: text, source: source, needle: needle, bounds: bounds,
                    ascii: bodyIsASCII && printableASCII)
            } ?? foundationContains(in: text, bounds: bounds, ascii: bodyIsASCII && printableASCII)
        } ?? foundationContains(in: text, bounds: bounds, ascii: bodyIsASCII && printableASCII)
    }

    private func byteContains(in text: String, source: UnsafeBufferPointer<UInt8>,
                              needle: UnsafeBufferPointer<UInt8>, bounds: Range<String.Index>,
                              ascii: Bool) -> Bool {
        guard let base = source.baseAddress, let term = needle.baseAddress else { return false }
        var start = text.utf8.distance(from: text.utf8.startIndex, to: bounds.lowerBound)
        let end = text.utf8.distance(from: text.utf8.startIndex, to: bounds.upperBound)
        var partials = 0
        while needle.count <= end - start,
              let found = Darwin.memmem(base.advanced(by: start), end - start, term, needle.count) {
            if ascii { return true }
            let position = base.distance(to: UnsafePointer(found.assumingMemoryBound(to: UInt8.self)))
            let lower = text.utf8.index(text.utf8.startIndex, offsetBy: position)
            let upper = text.utf8.index(lower, offsetBy: needle.count)
            if String.Index(lower, within: text) != nil,
               String.Index(upper, within: text) != nil { return true }
            partials += 1
            if partials == 32 { return String(text[bounds]).contains(self.text) }
            // A valid UTF8 needle cannot begin with a continuation byte, so
            // advancing one byte admits exactly the later scalar starts.
            start = position + 1
        }
        return false
    }

    private func foundationContains(in text: String, bounds: Range<String.Index>, ascii: Bool) -> Bool {
        if ascii { return text.range(of: self.text, options: .literal, range: bounds) != nil }
        var start = bounds.lowerBound
        var partials = 0
        while start < bounds.upperBound,
              let range = text.range(of: self.text, options: .literal, range: start..<bounds.upperBound) {
            if String.Index(range.lowerBound, within: text) != nil,
               String.Index(range.upperBound, within: text) != nil { return true }
            // Bound repeated work for pathological strings consisting of very
            // large combining clusters. The original predicate is exact here.
            partials += 1
            if partials == 32 { return String(text[bounds]).contains(self.text) }
            start = text.unicodeScalars.index(after: range.lowerBound)
        }
        return false
    }
}
