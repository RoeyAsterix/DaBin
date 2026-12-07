import Foundation

/// A lazy parent lookup for one current membership (live or trash). It retains
/// only attached records, not another copy of the archive or any file contents.
/// The store invalidates it when membership or a parent relationship changes.
@MainActor struct CaptureAttachmentIndex {
    private var childrenByParent: [UUID: [Capture]]?

    mutating func invalidate() { childrenByParent = nil }

    mutating func children(of parentID: UUID, records: () -> [Capture]) -> [Capture] {
        if childrenByParent == nil {
            var grouped: [UUID: [Capture]] = [:]
            for record in records() {
                if let parent = record.parentTaskID { grouped[parent, default: []].append(record) }
            }
            for parent in Array(grouped.keys) { grouped[parent]?.sort(by: Self.precedes) }
            childrenByParent = grouped
        }
        return childrenByParent?[parentID] ?? []
    }

    /// Both inputs are already ordered. A trash-inclusive family touches only
    /// that task's children, without sorting or scanning unrelated captures.
    static func merge(_ live: [Capture], _ trash: [Capture]) -> [Capture] {
        guard !live.isEmpty else { return trash }
        guard !trash.isEmpty else { return live }
        var merged: [Capture] = []
        merged.reserveCapacity(live.count + trash.count)
        var left = 0, right = 0
        while left < live.count, right < trash.count {
            if precedes(live[left], trash[right]) {
                merged.append(live[left]); left += 1
            } else {
                merged.append(trash[right]); right += 1
            }
        }
        merged.append(contentsOf: live[left...])
        merged.append(contentsOf: trash[right...])
        return merged
    }

    private static func precedes(_ lhs: Capture, _ rhs: Capture) -> Bool {
        lhs.capturedAt == rhs.capturedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.capturedAt < rhs.capturedAt
    }
}
