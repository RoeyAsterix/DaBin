import Foundation

/// Byte-level BPE matching the pinned TinyCLIP tokenizer. Fixed context and a
/// bounded word cache keep unusually long queries from growing memory.
struct LocalImageTokenizer {
    private let vocabulary: [String: Int]
    private let ranks: [String: Int]
    private let bytes: [UInt8: String]
    private var cache: [String: [Int]] = [:]
    private static let pattern = try! NSRegularExpression(pattern: #"<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+"#)
    init(data: Data) throws {
        struct Configuration: Decodable {
            struct Model: Decodable { let vocab: [String: Int]; let merges: [String] }
            let model: Model
        }
        let model = try JSONDecoder().decode(Configuration.self, from: data).model
        vocabulary = model.vocab
        ranks = Dictionary(model.merges.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var allowed = Array(33...126) + Array(161...172) + Array(174...255)
        var scalars = allowed; var extra = 0
        for byte in 0...255 where !allowed.contains(byte) {
            allowed.append(byte); scalars.append(256+extra); extra += 1
        }
        bytes = Dictionary(uniqueKeysWithValues: zip(allowed, scalars).map { (UInt8($0), String(UnicodeScalar($1)!)) })
    }
    mutating func encode(_ raw: String) -> [Int] {
        let text = raw.prefix(4_096).precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        let source = text as NSString
        var tokens = [49406]
        for match in Self.pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let word = source.substring(with: match.range)
            if word == "<|startoftext|>" { tokens.append(49406) }
            else if word == "<|endoftext|>" { tokens.append(49407) }
            else { tokens += pieces(word) }
            if tokens.count >= 76 { break }
        }
        tokens = Array(tokens.prefix(76)); tokens.append(49407)
        tokens += Array(repeating: 49407, count: 77-tokens.count)
        return tokens
    }
    private mutating func pieces(_ word: String) -> [Int] {
        if let cached = cache[word] { return cached }
        var parts = word.utf8.map { bytes[$0]! }
        guard !parts.isEmpty else { return [] }
        parts[parts.count-1] += "</w>"
        // A heap and linked neighbours avoid quadratic rescanning for a long
        // unbroken word or emoji sequence. Rank ties retain left-to-right order.
        struct Pair {
            let rank: Int; let left: Int; let right: Int; let a: Int; let b: Int
        }
        var next = parts.indices.map { $0+1 < parts.count ? $0+1 : -1 }
        var previous = parts.indices.map { $0-1 }
        var version = [Int](repeating: 0,count: parts.count)
        var alive = [Bool](repeating: true,count: parts.count)
        var heap: [Pair] = []
        func earlier(_ a: Pair, _ b: Pair) -> Bool { a.rank == b.rank ? a.left < b.left : a.rank < b.rank }
        func push(_ index: Int) {
            guard index >= 0, alive[index], next[index] >= 0 else { return }
            let right = next[index]
            guard let rank = ranks[parts[index]+" "+parts[right]] else { return }
            heap.append(Pair(rank: rank,left: index,right: right,a: version[index],b: version[right]))
            var child = heap.count-1
            while child > 0 {
                let parent = (child-1)/2
                guard earlier(heap[child],heap[parent]) else { break }
                heap.swapAt(child,parent);child = parent
            }
        }
        func pop() -> Pair? {
            guard !heap.isEmpty else { return nil }
            heap.swapAt(0,heap.count-1);let result = heap.removeLast()
            var parent = 0
            while parent*2+1 < heap.count {
                var child = parent*2+1
                if child+1 < heap.count, earlier(heap[child+1],heap[child]) { child += 1 }
                guard earlier(heap[child],heap[parent]) else { break }
                heap.swapAt(child,parent);parent = child
            }
            return result
        }
        for i in parts.indices { push(i) }
        while let pair = pop() {
            let left = pair.left, right = pair.right
            guard alive[left], alive[right], next[left] == right, version[left] == pair.a, version[right] == pair.b else { continue }
            parts[left] += parts[right]; next[left] = next[right]; version[left] += 1; alive[right] = false
            if next[left] >= 0 { previous[next[left]] = left }
            push(previous[left]);push(left)
        }
        var result: [Int] = [], index = 0
        while index >= 0 {
            if let token = vocabulary[parts[index]] { result.append(token) }
            index = next[index]
        }
        if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
        cache[word] = result
        return result
    }
}
