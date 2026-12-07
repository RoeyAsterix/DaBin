import Foundation
import Combine

/// Synthetic records and disposable stores only. Counts prove query work is
/// reused; transaction checks compare against the original live-array contract.
@main @MainActor struct CaptureAttachmentIndexTests {
    private static var checks = 0

    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() {
            throw NSError(domain: "CaptureAttachmentIndexTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func rejected(_ operation: () throws -> Void) throws {
        var rejected = false
        do { try operation() } catch CaptureStoreError.injectedInterruption { rejected = true }
        try expect(rejected, "The injected transaction must fail")
    }

    private static func verify(_ store: CaptureStore, _ task: Capture) throws {
        for includingTrash in [false, true] {
            let records = includingTrash ? store.captures + store.trashedCaptures : store.captures
            let expected = records.filter { $0.parentTaskID == task.id }.sorted {
                $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt < $1.capturedAt
            }
            let actual = store.attachments(for: task, includingTrashed: includingTrash)
            try expect(actual.count == expected.count && zip(actual, expected).allSatisfy { pair in pair.0 === pair.1 },
                       "Cached children preserve exact current object identities, membership and date/UUID order")
        }
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinAttachmentIndexQA-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try boundedLookup()
        try parentTransactions(root.appendingPathComponent("parents"))
        try membershipTransactions(root.appendingPathComponent("membership"))
        print("PASS: \(checks) attachment-index checks; bounded repeated queries, ordering, synchronous observers, rollback, conversion, live/trash identities, management, reload and backup restore.")
    }

    private static func boundedLookup() throws {
        let parents = (0..<20).map { _ in UUID() }
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let records = (0..<10_000).map { offset in
            Capture(capturedAt: stamp.addingTimeInterval(Double(offset % 3)), kind: .text,
                    originalText: "Fictional record \(offset)", title: "Fixture",
                    parentTaskID: offset < 200 ? parents[offset % parents.count] : nil)
        }
        var index = CaptureAttachmentIndex(), builds = 0
        for _ in 0..<100 {
            for parent in parents {
                let actual = index.children(of: parent) { builds += 1; return records }
                try expect(actual.count == 10, "Every parent resolves its own children")
            }
            try expect(index.children(of: UUID()) { builds += 1; return records }.isEmpty,
                       "Missing-parent queries reuse the same empty result")
        }
        try expect(builds == 1, "2,100 queries over a 10,000-record archive build one index, including empty lookups")
        let live = index.children(of: parents[0]) { records }
        let reverse = Array(live.reversed())
        var ordered = CaptureAttachmentIndex()
        try expect(ordered.children(of: parents[0]) { reverse }.map(\.id) == live.map(\.id),
                   "Date ties use UUID order independently of the source array's order")
        let replacement = Capture(snapshot: CaptureSnapshot(live[0]))
        index.invalidate()
        let current = index.children(of: parents[0]) { builds += 1; return [replacement] }
        try expect(builds == 2 && current.count == 1 && current[0] === replacement && current[0] !== live[0],
                   "Membership invalidation drops removed objects and resolves a same-ID replacement")
        let odds = live.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
        let evens = live.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        try expect(CaptureAttachmentIndex.merge(odds, evens).map(\.id) == live.map(\.id),
                   "Trash-inclusive queries merge the already-sorted family without losing date ties")
    }

    private static func parentTransactions(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let task = try store.createTask(text: "A fictional task")
        let first = try store.capture(text: "First detached caption")[0]
        let second = try store.capture(text: "Second detached caption")[0]
        try verify(store, task)
        var observations: [[UUID]] = []
        let observer = first.$parentTaskID.dropFirst().sink { _ in
            observations.append(store.attachments(for: task).map(\.id))
        }
        defer { observer.cancel() }
        try store.attachCapture(first, to: task)
        try expect(observations.first == [], "A Published will-set observer sees the original relationship")
        try expect(store.attachments(for: task).first === first,
                   "A query rebuilt inside the synchronous observer does not survive the new relationship")
        try verify(store, task)

        store.failureInjector = { checkpoint in
            if checkpoint == .beforeMetadataSave {
                try verify(store, task)
                try expect(store.attachments(for: task).count == 2, "The transaction's new relationship is queryable")
                throw CaptureStoreError.injectedInterruption
            }
        }
        try rejected { try store.attachCapture(second, to: task) }
        store.failureInjector = nil
        try verify(store, task)
        try expect(second.parentTaskID == nil && store.attachments(for: task).count == 1,
                   "Failed attachment removes a cached transient relationship")
        try store.attachCapture(second, to: task)

        store.failureInjector = { checkpoint in
            if checkpoint == .beforeMetadataSave {
                try verify(store, task)
                throw CaptureStoreError.injectedInterruption
            }
        }
        try rejected { try store.convertToTask(first) }
        try verify(store, task)
        try rejected { _ = try store.convertProjectItemsToTasks([first, second]) }
        try verify(store, task)
        store.failureInjector = nil

        try store.convertToTask(first)
        try verify(store, task)
        try expect(!store.attachments(for: task).contains { $0.id == first.id }, "Promoting an attachment removes its parent link")
        store.failureInjector = { checkpoint in
            if checkpoint == .beforeMetadataSave {
                try verify(store, task)
                throw CaptureStoreError.injectedInterruption
            }
        }
        try rejected { try store.undoTaskConversion(first, previousParentID: task.id) }
        store.failureInjector = nil
        try verify(store, task)
        try expect(first.parentTaskID == nil, "Failed single-item undo discards its cached provisional parent")
        try store.undoTaskConversion(first, previousParentID: task.id)
        try verify(store, task)
        let receipt = try store.convertProjectItemsToTasks([first, second])
        try expect(store.attachments(for: task).isEmpty, "Batch promotion detaches every selected child")
        store.failureInjector = { checkpoint in
            if checkpoint == .beforeMetadataSave {
                try verify(store, task)
                try expect(store.attachments(for: task).count == 2, "Batch undo exposes its provisional parents")
                throw CaptureStoreError.injectedInterruption
            }
        }
        try rejected { try store.undoProjectTaskConversion(receipt) }
        store.failureInjector = nil
        try verify(store, task)
        try expect(store.attachments(for: task).isEmpty, "Failed batch undo discards both cached provisional parents")
        try store.undoProjectTaskConversion(receipt)
        try verify(store, task)
        try store.refresh()
        try verify(store, task)
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try verify(reopened, task)
        try expect(reopened.attachments(for: task).count == 2 && reopened.attachments(for: task).allSatisfy { $0 !== first && $0 !== second },
                   "A reopened archive indexes its own canonical objects")
    }

    private static func membershipTransactions(_ root: URL) throws {
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try store.workspace.createProject(name: "Fictional project", colorHex: "8866CC")
        let task = try store.createTask(text: "Review the fictional brief", projectName: "Fictional project")
        try verify(store, task)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let older = try store.capture(text: "Earlier attachment", at: stamp, parentTask: task)[0]
        let newer = try store.capture(text: "Later attachment", at: stamp.addingTimeInterval(10), parentTask: task)[0]
        try verify(store, task)
        try store.moveToTrash(older)
        try verify(store, task)
        let oldTrash = store.trashedCaptures.first { $0.id == older.id }!
        try expect(oldTrash !== older && store.attachments(for: task, includingTrashed: true).first === oldTrash,
                   "Trash-inclusive queries use the replacement trash object")
        try store.restoreFromTrash(oldTrash)
        try verify(store, task)
        let restoredOlder = store.currentCapture(id: older.id)!
        try expect(restoredOlder !== older && restoredOlder !== oldTrash && store.attachments(for: task).first === restoredOlder,
                   "Restoring a child replaces both earlier live and trash instances")
        try store.moveToTrash(restoredOlder)
        try verify(store, task)
        _ = try store.permanentlyRemove(store.trashedCaptures.first { $0.id == older.id }!)
        try verify(store, task)
        try expect(store.attachments(for: task, includingTrashed: true).map(\.id) == [newer.id],
                   "Permanent removal evicts the cached trash child")
        _ = try store.manageProject(name: "Fictional project", action: .archive, workspace: store.workspace)
        try verify(store, task)
        _ = try store.manageProject(name: "Fictional project", action: .restore, workspace: store.workspace)
        try verify(store, task)

        let currentTask = store.currentCapture(id: task.id)!
        let backup = root.deletingLastPathComponent().appendingPathComponent("Fictional.dabinbackup")
        try store.exportBackup(to: backup)
        try store.moveToTrash(currentTask)
        try verify(store, task)
        try expect(store.attachments(for: task).isEmpty && store.attachments(for: task, includingTrashed: true).count == 1,
                   "Trashing a task moves its complete family between indexes")
        try store.restoreFromTrash(store.trashedCaptures.first { $0.id == task.id }!)
        try verify(store, task)
        _ = try store.remove(store.currentCapture(id: task.id)!)
        try verify(store, task)
        try expect(store.attachments(for: task, includingTrashed: true).isEmpty, "Removing a task evicts its whole family")
        _ = try store.restoreBackup(from: backup)
        try verify(store, task)
        try expect(store.attachments(for: task).map(\.id) == [newer.id], "Backup restore repopulates previously empty cached membership")
    }
}
