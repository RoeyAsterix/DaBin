import Foundation

/// Keep lazy containers small without moving unchanged rows between parents.
/// A prepend or deletion changes only nearby groups. Scroll restoration uses
/// row identities and resolves their current parent through a direct lookup.
@MainActor final class WorkspaceLazyRowGroups {
    struct Batch: Identifiable, Equatable {
        let id: String
        let rowIDs: [String]
    }

    nonisolated static let targetBatchSize = 16
    nonisolated static let maximumBatchSize = 32

    /// A column can lower the existing bound without changing other columns.
    /// Values cannot create empty groups or exceed the shipped maximum.
    struct Configuration: Equatable, Sendable {
        let targetBatchSize: Int
        let maximumBatchSize: Int

        static let standard = Configuration(validatedTargetBatchSize: WorkspaceLazyRowGroups.targetBatchSize,
                                             maximumBatchSize: WorkspaceLazyRowGroups.maximumBatchSize)
        static let compact = Configuration(validatedTargetBatchSize: 4, maximumBatchSize: 8)

        init?(targetBatchSize: Int, maximumBatchSize: Int) {
            guard targetBatchSize > 0, maximumBatchSize >= targetBatchSize,
                  maximumBatchSize <= WorkspaceLazyRowGroups.maximumBatchSize else { return nil }
            self.init(validatedTargetBatchSize: targetBatchSize, maximumBatchSize: maximumBatchSize)
        }

        private init(validatedTargetBatchSize: Int, maximumBatchSize: Int) {
            targetBatchSize = validatedTargetBatchSize
            self.maximumBatchSize = maximumBatchSize
        }
    }

    let configuration: Configuration

    init(configuration: Configuration = .standard) {
        self.configuration = configuration
    }

    private struct Run {
        let formerID: String?
        var rowIDs: [String]
    }

    private(set) var revision: UInt64 = 0
    private var previousInput: [String] = []
    private var previousOrdered: [String] = []
    private var batches: [Batch] = []
    private var batchByRow: [String: String] = [:]
    private var firstRowByBatch: [String: String] = [:]

    @discardableResult
    func update(_ rowIDs: [String]) -> [Batch] {
        guard rowIDs != previousInput else { return batches }
        previousInput = rowIDs
        // Layout identities are unique even if an upstream transition briefly
        // repeats a marker. Keep its first position instead of trapping.
        var seen = Set<String>()
        let ordered = rowIDs.filter { seen.insert($0).inserted }
        guard ordered != previousOrdered else { return batches }
        previousOrdered = ordered
        revision &+= 1
        let previousMembership = batchByRow
        var retainedCounts: [String: Int] = [:]
        for row in ordered {
            if let batch = previousMembership[row] { retainedCounts[batch, default: 0] += 1 }
        }
        var runs: [Run] = []
        func append(_ rows: ArraySlice<String>, to formerID: String?) {
            guard !rows.isEmpty else { return }
            if let last = runs.indices.last, runs[last].formerID == formerID {
                runs[last].rowIDs.append(contentsOf: rows)
            } else {
                runs.append(Run(formerID: formerID, rowIDs: Array(rows)))
            }
        }
        var position = 0
        var leftID: String?
        while position < ordered.count {
            if let formerID = previousMembership[ordered[position]] {
                append(ordered[position...position], to: formerID)
                leftID = formerID
                position += 1
                continue
            }
            let start = position
            while position < ordered.count && previousMembership[ordered[position]] == nil { position += 1 }
            let rightID = position < ordered.count ? previousMembership[ordered[position]] : nil
            if let leftID, leftID == rightID {
                // An insertion inside a group keeps its surviving children in
                // the same parent, up to the bounded expansion below.
                append(ordered[start..<position], to: leftID)
                continue
            }
            var lower = start
            if let leftID, let last = runs.last, last.formerID == leftID {
                let used = max(last.rowIDs.count, retainedCounts[leftID, default: 0])
                let count = min(position - lower, max(0, configuration.targetBatchSize - used))
                append(ordered[lower..<(lower + count)], to: leftID)
                lower += count
            }
            let rightCapacity = rightID.map { max(0, configuration.targetBatchSize - retainedCounts[$0, default: 0]) } ?? 0
            let rightCount = min(position - lower, rightCapacity)
            append(ordered[lower..<(position - rightCount)], to: nil)
            if rightCount > 0 { append(ordered[(position - rightCount)..<position], to: rightID) }
        }

        var candidates: [Run] = []
        for run in runs {
            if run.formerID != nil && run.rowIDs.count <= configuration.maximumBatchSize {
                candidates.append(run)
            } else {
                for lower in stride(from: 0, to: run.rowIDs.count, by: configuration.targetBatchSize) {
                    let upper = min(run.rowIDs.count, lower + configuration.targetBatchSize)
                    candidates.append(Run(formerID: run.formerID, rowIDs: Array(run.rowIDs[lower..<upper])))
                }
            }
        }
        // A reorder can split one old parent into several contiguous runs.
        // Its largest surviving run retains the identity, with earliest ties.
        var winnerByFormerID: [String: (index: Int, count: Int)] = [:]
        for (index, candidate) in candidates.enumerated() {
            guard let formerID = candidate.formerID else { continue }
            let retained = candidate.rowIDs.reduce(0) { count, row in
                count + (previousMembership[row] == formerID ? 1 : 0)
            }
            if retained > (winnerByFormerID[formerID]?.count ?? -1) {
                winnerByFormerID[formerID] = (index, retained)
            }
        }
        batches = candidates.enumerated().map { index, candidate in
            let id: String
            if let formerID = candidate.formerID, winnerByFormerID[formerID]?.index == index {
                id = formerID
            } else {
                id = "lazy-batch-" + UUID().uuidString
            }
            return Batch(id: id, rowIDs: candidate.rowIDs)
        }
        batchByRow.removeAll(keepingCapacity: true)
        firstRowByBatch.removeAll(keepingCapacity: true)
        for batch in batches {
            firstRowByBatch[batch.id] = batch.rowIDs.first
            for row in batch.rowIDs { batchByRow[row] = batch.id }
        }
        return batches
    }

    func batchID(for rowID: String) -> String? { batchByRow[rowID] }
    func firstRowID(in batchID: String) -> String? { firstRowByBatch[batchID] }
}
