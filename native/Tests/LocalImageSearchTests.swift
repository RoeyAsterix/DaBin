import Foundation

@main struct LocalImageSearchTests {
    static func main() async throws {
        let root = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/TinyCLIP")
        struct Fixture: Decodable { let text: String; let tokens: [Int] }
        var tokenizer = try LocalImageTokenizer(data: Data(contentsOf: root.appendingPathComponent("tokenizer.json")))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: root.appendingPathComponent("tokens.json")))
        for fixture in fixtures { precondition(tokenizer.encode(fixture.text) == fixture.tokens, "Tokenizer mismatch for \(fixture.text.prefix(80))") }
        for _ in 0..<600 { precondition(tokenizer.encode("a new \(UUID().uuidString)").count == 77) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-ImageSearchTests-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let index = LocalImageIndex(url: temp.appendingPathComponent("vectors.sqlite"))
        let first = UUID(), second = UUID(), deleted = UUID()
        var x = [Float](repeating: 0,count: 512); x[0] = 1
        var y = [Float](repeating: 0,count: 512); y[1] = 1
        try await index.insert(first, stamp: "one", vector: x)
        try await index.insert(second, stamp: "two", vector: y)
        try await index.insert(deleted, stamp: "old", vector: x)
        let same = try await index.contains(first, stamp: "one"), changed = try await index.contains(first, stamp: "new")
        precondition(same && !changed)
        let hits = try await index.matches(x, eligible: [first,second])
        precondition(hits.count == 1 && hits[first] == 1, "Unrelated and deleted vectors must not appear")
        try await index.insert(first, stamp: "new", vector: y)
        let replaced = try await index.matches(x, eligible: [first,second])
        precondition(replaced.isEmpty, "Replacing an image invalidates the old vector")
        let cancelledPrune = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await index.prune(keeping: [])
        }
        do { try await cancelledPrune.value; preconditionFailure("A cancelled prune must not delete vectors") }
        catch is CancellationError { }
        let preserved = try await index.contains(second, stamp: "two")
        precondition(preserved)
        try await index.prune(keeping: [second])
        let pruned = try await index.contains(first, stamp: "new")
        precondition(!pruned)
        try await index.remove()
        precondition(!FileManager.default.fileExists(atPath: temp.appendingPathComponent("vectors.sqlite").path))
        let damagedURL = temp.appendingPathComponent("damaged.sqlite")
        try Data("not a SQLite database".utf8).write(to: damagedURL)
        let damaged = LocalImageIndex(url: damagedURL)
        do { _ = try await damaged.matches(x, eligible: [first]); preconditionFailure("A damaged index must report an error rather than false empty results") }
        catch is LocalImageIndex.IndexError { }
        try await damaged.remove()
        try await damaged.insert(first, stamp: "rebuilt", vector: x)
        let recovered = try await damaged.contains(first, stamp: "rebuilt")
        precondition(recovered)
        try await damaged.remove()
        precondition(LocalImageModel.downloadBytes == 168_693_548 && LocalImageModel.assets.count == 7)
        print("PASS: LocalImageSearchTests pinned tokenizer parity including Unicode, bounded context/cache, incremental vector replacement, deletion eligibility, pruning and removal")
    }
}
