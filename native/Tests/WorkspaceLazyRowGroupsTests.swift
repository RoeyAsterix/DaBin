import Foundation

@main @MainActor struct WorkspaceLazyRowGroupsTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else { throw NSError(domain: "WorkspaceLazyRowGroupsTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func verify(_ groups: WorkspaceLazyRowGroups, rows: [String]) throws -> [WorkspaceLazyRowGroups.Batch] {
        let batches = groups.update(rows)
        var seen = Set<String>()
        let unique = rows.filter { seen.insert($0).inserted }
        try expect(batches.flatMap(\.rowIDs) == unique, "Groups preserve exact input order and unique row identities")
        try expect(Set(batches.map(\.id)).count == batches.count, "Every parent identity is unique")
        for batch in batches {
            try expect(!batch.rowIDs.isEmpty && batch.rowIDs.count <= WorkspaceLazyRowGroups.maximumBatchSize,
                "Every lazy parent is nonempty and bounded")
            try expect(groups.firstRowID(in: batch.id) == batch.rowIDs.first, "Direct parent lookup resolves the current first child")
            for row in batch.rowIDs {
                try expect(groups.batchID(for: row) == batch.id, "Direct child lookup resolves its actual parent")
            }
        }
        let revision = groups.revision
        try expect(groups.update(rows) == batches, "An unchanged viewport update preserves every parent and child")
        try expect(groups.revision == revision, "An unchanged viewport update does not rearm asynchronous navigation")
        return batches
    }
    private static func mapping(_ groups: WorkspaceLazyRowGroups, rows: [String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: rows.compactMap { row in groups.batchID(for: row).map { (row, $0) } })
    }
    private static func verifyConfigured(_ groups: WorkspaceLazyRowGroups, rows: [String]) throws -> [WorkspaceLazyRowGroups.Batch] {
        let batches = try verify(groups, rows: rows)
        try expect(batches.allSatisfy { $0.rowIDs.count <= groups.configuration.maximumBatchSize },
            "Configured columns retain their own stricter maximum through updates")
        return batches
    }

    private static func configuredPolicyChecks() throws {
        typealias Configuration = WorkspaceLazyRowGroups.Configuration
        try expect(Configuration.standard.targetBatchSize == 16 && Configuration.standard.maximumBatchSize == 32,
            "Existing callers retain the standard 16/32 configuration")
        try expect(Configuration.compact == Configuration(targetBatchSize: 4, maximumBatchSize: 8),
            "The explicit compact option is validated 4/8")
        for invalid in [(0, 8), (-1, 8), (4, 3), (4, 33), (Int.max, Int.max)] {
            try expect(Configuration(targetBatchSize: invalid.0, maximumBatchSize: invalid.1) == nil,
                "Invalid bounds cannot create empty, inverted or unbounded groups")
        }
        let rows = (0..<64).map { "configured-\($0)" }
        let compact = WorkspaceLazyRowGroups(configuration: .compact)
        let initial = try verifyConfigured(compact, rows: rows)
        try expect(initial.count == 16 && initial.allSatisfy { $0.rowIDs.count == 4 },
            "The configured target applies to this column's initial actual groups")
        let before = mapping(compact, rows: rows)
        _ = try verifyConfigured(compact, rows: ["head-a", "head-b", "head-c"] + rows + ["tail-a", "tail-b"])
        try expect(mapping(compact, rows: rows) == before,
            "Configured prepend and append preserve every surviving parent")
        let retained = rows.enumerated().filter { $0.offset % 5 != 0 }.map(\.element)
        _ = try verifyConfigured(compact, rows: retained)
        try expect(retained.allSatisfy { compact.batchID(for: $0) == before[$0] },
            "Configured deletion does not rechunk the surviving children")
        try expect(compact.batchID(for: "configured-0") == nil && compact.batchID(for: "head-a") == nil,
            "Configured deletion clears stale direct lookups")

        let inserted = WorkspaceLazyRowGroups(configuration: .compact)
        _ = try verifyConfigured(inserted, rows: rows)
        let beforeInsert = mapping(inserted, rows: rows)
        var changing = rows
        changing.insert(contentsOf: ["inside-a", "inside-b"], at: 10)
        _ = try verifyConfigured(inserted, rows: changing)
        try expect(mapping(inserted, rows: rows) == beforeInsert,
            "A configured in-group insertion below the maximum keeps its original parent")
        changing.insert(contentsOf: (0..<20).map { "overflow-\($0)" }, at: 10)
        _ = try verifyConfigured(inserted, rows: changing)
        try expect(rows.dropFirst(12).allSatisfy { inserted.batchID(for: $0) == beforeInsert[$0] },
            "A configured local split leaves distant surviving parents untouched")

        let reordered = WorkspaceLazyRowGroups(configuration: .compact)
        _ = try verifyConfigured(reordered, rows: rows)
        let beforeMove = mapping(reordered, rows: rows)
        var moved = Array(rows[4..<8]) + Array(rows[0..<4]) + Array(rows[8...])
        _ = try verifyConfigured(reordered, rows: moved)
        try expect(mapping(reordered, rows: rows) == beforeMove,
            "Whole configured groups can reorder without changing any parent identity")
        moved.removeAll { $0 == "configured-21" }; moved.insert("configured-21", at: 0)
        _ = try verifyConfigured(reordered, rows: moved)
        try expect(["configured-22", "configured-23"].allSatisfy { reordered.batchID(for: $0) == beforeMove[$0] },
            "The largest surviving configured run keeps its old parent after fragmentation")
        try expect(rows.dropFirst(24).allSatisfy { reordered.batchID(for: $0) == beforeMove[$0] },
            "Configured reordering does not move unrelated children between parents")

        let independentDefault = WorkspaceLazyRowGroups()
        let defaultBatches = try verify(independentDefault, rows: rows)
        try expect(defaultBatches.count == 4 && defaultBatches.allSatisfy { $0.rowIDs.count == 16 },
            "A compact column never changes a separate caller's default grouping")
    }
    static func main() throws {
        let rows = (0..<1_000).map { "row-\($0)" }
        let groups = WorkspaceLazyRowGroups()
        try expect(groups.revision == 0, "A fresh grouping has no logical revision")
        let initial = try verify(groups, rows: rows)
        try expect(groups.revision == 1, "Initial logical rows advance the navigation revision once")
        try expect(initial.allSatisfy { $0.rowIDs.count <= WorkspaceLazyRowGroups.targetBatchSize },
            "Initial groups use the smaller target size")
        let original = mapping(groups, rows: rows)
        let head = (0..<1_000).map { "new-head-\($0)" }
        let tail = (0..<1_000).map { "new-tail-\($0)" }
        _ = try verify(groups, rows: head + rows + tail)
        try expect(groups.revision == 2, "A live insertion advances the navigation revision once")
        try expect(mapping(groups, rows: rows) == original, "Bulk prepend and append retain all surviving row parents")
        let retained = rows.enumerated().filter { $0.offset % 3 != 0 }.map(\.element)
        _ = try verify(groups, rows: retained)
        try expect(retained.allSatisfy { groups.batchID(for: $0) == original[$0] },
            "Deletion does not rechunk surviving children")
        try expect(groups.batchID(for: "row-0") == nil && groups.batchID(for: head[0]) == nil,
            "Removed row lookups cannot leak a stale parent")

        let inserted = WorkspaceLazyRowGroups()
        _ = try verify(inserted, rows: rows)
        let beforeInsert = mapping(inserted, rows: rows)
        var middle = rows
        middle.insert("middle-new", at: 8)
        _ = try verify(inserted, rows: middle)
        try expect(mapping(inserted, rows: rows) == beforeInsert,
            "An insertion inside a group preserves every existing parent")
        let activeID = "row-700"
        let activeParent = inserted.batchID(for: activeID)
        middle.insert(contentsOf: (0..<100).map { "middle-overflow-\($0)" }, at: 8)
        _ = try verify(inserted, rows: middle)
        try expect(inserted.batchID(for: activeID) == activeParent,
            "Splitting an oversized neighboring group preserves a deep active row's parent")
        try expect(rows.dropFirst(16).allSatisfy { inserted.batchID(for: $0) == beforeInsert[$0] },
            "A large local insertion splits only the affected parent")

        let reordered = WorkspaceLazyRowGroups()
        _ = try verify(reordered, rows: rows)
        let beforeMove = mapping(reordered, rows: rows)
        let movedGroups = Array(rows[16..<32]) + Array(rows[0..<16]) + Array(rows[32...])
        _ = try verify(reordered, rows: movedGroups)
        try expect(mapping(reordered, rows: rows) == beforeMove,
            "Reordering whole contiguous groups keeps their original identities")
        var fragment = movedGroups
        fragment.removeAll { $0 == "row-500" }
        fragment.insert("row-500", at: 0)
        _ = try verify(reordered, rows: fragment)
        try expect(rows[496..<512].filter { $0 != "row-500" }.allSatisfy { reordered.batchID(for: $0) == beforeMove[$0] },
            "The largest retained run keeps its parent when a moved row splits a group")

        let scoped = WorkspaceLazyRowGroups()
        let many = (0..<5_000).map { "scope-\($0)" }
        _ = try verify(scoped, rows: many)
        let deep = "scope-4320"
        let deepParent = scoped.batchID(for: deep)
        try expect(deepParent != nil, "The selected deep row is present before filtering")
        let visible = Array(many[4_300..<4_500])
        _ = try verify(scoped, rows: visible)
        try expect(scoped.batchID(for: deep) == deepParent, "A narrowed query preserves a deep retained row's parent")
        _ = try verify(scoped, rows: many)
        try expect(scoped.batchID(for: deep) == deepParent, "Restoring the full query keeps its surviving deep parent")
        let removedParent = scoped.batchID(for: many[0])!
        _ = try verify(scoped, rows: [])
        try expect(scoped.firstRowID(in: removedParent) == nil && scoped.batchID(for: deep) == nil,
            "An empty scope retires both lookup tables")
        _ = try verify(scoped, rows: ["a", "b", "a", "b", "c"])
        let duplicateRevision = scoped.revision
        try expect(scoped.update(["a", "b", "c"]).flatMap(\.rowIDs) == ["a", "b", "c"],
            "Transient duplicate markers retain their first position without a crash")
        try expect(scoped.revision == duplicateRevision, "Equivalent duplicate cleanup does not rearm navigation")
        _ = scoped.update(["b", "a", "c"])
        try expect(scoped.revision == duplicateRevision + 1, "A real logical reorder advances the navigation revision")

        var changing = rows
        let churn = WorkspaceLazyRowGroups()
        _ = try verify(churn, rows: changing)
        var seed: UInt64 = 0xDA218
        for step in 0..<200 {
            seed = seed &* 6364136223846793005 &+ 1
            let position = Int(seed % UInt64(changing.count))
            switch step % 3 {
            case 0: changing.insert("arrival-\(step)", at: position)
            case 1: changing.remove(at: position)
            default:
                let moved = changing.remove(at: position)
                changing.insert(moved, at: min(changing.count, (position + 51) % changing.count))
            }
            _ = try verify(churn, rows: changing)
        }
        try configuredPolicyChecks()
        print("PASS: \(checks) bounded lazy group checks; stable prepend, append, deletion, local split, reorder, deep query return and seeded churn.")
    }
}
