import Foundation

@main
struct DeferredArchiveRepairTests {
    @MainActor private static var checks = 0
    private static let files = FileManager.default
    @MainActor private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "DeferredArchiveRepairTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func seed(_ root: URL, count: Int) throws -> [Capture] {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let captures = (0..<count).map { index in
            Capture(capturedAt: Date().addingTimeInterval(-Double(index)), kind: .text,
                    originalText: "Synthetic startup item \(index)", title: "Startup item \(index)")
        }
        try CaptureRepository(root: root).save(captures)
        return captures
    }
    private static func inventory(_ root: URL) -> Set<String> {
        Set((files.enumerator(atPath: root.path)?.allObjects as? [String]) ?? [])
    }


    @MainActor private static func receiptIDs(_ store: CaptureStore) -> Set<UUID> {
        Set((store.captures + store.trashedCaptures).filter { capture in
            guard let folder = store.archiveURL(for: capture) else { return false }
            return files.fileExists(atPath: folder.appendingPathComponent("Capture.json").path)
        }.map(\.id))
    }

    @MainActor private static func boundedSlices(_ root: URL) throws {
        _ = try seed(root, count: 12)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let queued = store.captures
        try expect(store.repairNextArchiveBatch(), "A synchronous slice repairs queued live records")
        try expect(receiptIDs(store) == Set(queued.prefix(4).map(\.id)) && store.pendingArchiveRepairCount == 8,
                   "The first slice creates exactly four receipts and leaves the remaining eight pending")
        let changed = queued[4], trashed = queued[5], removed = queued[6]
        let removedFolder = store.archiveURL(for: removed)!
        try store.update(changed, comment: "Latest between-slice edit", reminderAt: nil, reminderTimeZoneID: nil)
        try expect(store.pendingArchiveRepairCount == 7, "Ordinary scoped save removes its queued maintenance immediately")
        try store.moveToTrash(trashed)
        let trash = store.trashedCaptures.first { $0.id == trashed.id }!
        try expect(trash !== trashed, "Trash replaces the live object before the next startup slice")
        _ = try store.remove(removed)
        var iterations = 0
        while store.repairNextArchiveBatch() {
            iterations += 1
            try expect(iterations <= 3, "Skipped edited, trashed, and removed IDs cannot keep a repair loop alive")
        }
        let latest = try String(contentsOf: store.archiveURL(for: changed)!.appendingPathComponent("Capture.md"), encoding: .utf8)
        try expect(latest.contains("Latest between-slice edit"), "Later batches preserve the immediate user edit")
        try expect(!files.fileExists(atPath: removedFolder.path) && !store.captures.contains { $0.id == removed.id },
                   "Later batches cannot recreate removed metadata or receipts")
        try expect(store.trashedCaptures.contains { $0 === trash } && !store.captures.contains { $0.id == trashed.id },
                   "Later batches retain the replacement trash object, not the launch-time live object")
        try expect(store.pendingArchiveRepairCount == 0 && store.error == nil, "All surviving repair work completes without warning")
        try expect(receiptIDs(store) == Set((store.captures + store.trashedCaptures).map(\.id)),
                   "Every surviving live or trash record has its own receipt after the final batch")

        let singleRoot = root.appendingPathComponent("Single")
        _ = try seed(singleRoot, count: 6)
        let single = try CaptureStore(root: singleRoot, repairArchiveOnOpen: false)
        try expect(single.repairNextArchiveBatch(maximumRecords: 1) && receiptIDs(single).count == 1,
                   "The same repair path supports a one-record diagnostic slice")
        try expect(single.repairNextArchiveBatch(maximumRecords: 100) && receiptIDs(single).count == 5,
                   "The internal diagnostic argument cannot exceed the four-record production bound")
    }

    @MainActor private static func repeatedDayContents(_ root: URL) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let parent = Capture(capturedAt: date, kind: .task, title: "Parent Café")
        let child = Capture(capturedAt: date, kind: .text, originalText: "Attached original", title: "Child", parentTaskID: parent.id)
        var records = [parent, child]
        let archive = ProjectFileArchive(root: root)
        func refresh(_ changed: [Capture]) throws {
            try archive.synchronize(changed, records: records, commit: { _ in })
        }
        func document() throws -> String {
            try String(contentsOf: archive.dayURL(project: nil, day: parent.captureDay), encoding: .utf8)
        }
        try refresh([parent])
        let first = try document()
        try refresh([child])
        try expect(archive.markdownFragmentGenerationCount == 2 && (try document()) == first,
                   "Unchanged consecutive slices reuse both fragments while refreshing each receipt independently")
        try expect(archive.cachedDayContentBytes > 0 && archive.cachedDayContentBytes <= 1_024 * 1_024,
                   "The content-only cache retains at most one MiB")

        // Canonically equivalent strings are not byte-identical export content.
        parent.title = "Parent Cafe\u{301}"
        try refresh([child])
        try expect(archive.markdownFragmentGenerationCount == 4 && (try document()).contains("Attached to task: Parent Cafe\u{301}"),
                   "Parent notification invalidates exact spelling even when Swift String equality treats it as equivalent")
        try expect(!(try Data(contentsOf: archive.dayURL(project: nil, day: parent.captureDay))).elementsEqual(Data(first.utf8)),
                   "Export retains the new raw canonical spelling")

        let replacement = Capture(snapshot: CaptureSnapshot(child))
        replacement.comment = "Replacement object with the same UUID"
        records = [parent, replacement]
        try refresh([replacement])
        try expect(archive.markdownFragmentGenerationCount == 5 && (try document()).contains(replacement.comment),
                   "A fresh object with the same UUID cannot reuse a retired model's content")
        replacement.indexedText = "New locally extracted text"
        try refresh([replacement])
        try expect(archive.markdownFragmentGenerationCount == 6 && (try document()).contains(replacement.indexedText),
                   "Local index results invalidate generated contents")

        let output = try archive.dayURL(project: nil, day: parent.captureDay)
        let authored = Data("Outside edit between slices".utf8)
        try authored.write(to: output)
        try refresh([replacement])
        let edits = try files.contentsOfDirectory(at: output.deletingLastPathComponent().appendingPathComponent("Local edits"), includingPropertiesForKeys: nil)
        try expect(archive.markdownFragmentGenerationCount == 6 && edits.contains { (try? Data(contentsOf: $0)) == authored },
                   "A cache hit still freshly detects and preserves outside edits before coordinated replacement")
        try expect((try document()).contains(replacement.indexedText), "Verified generated content replaces only the preserved outside edit")

        records = [parent]
        try archive.synchronize([replacement], records: records, removingIDs: [replacement.id], commit: { _ in })
        try expect(archive.markdownFragmentGenerationCount == 6 && !(try document()).contains(replacement.id.uuidString),
                   "Membership changes omit removed records without rebuilding unchanged surviving fragments")

        parent.comment = String(repeating: "Long local text ", count: 75_000)
        try refresh([parent])
        try expect(archive.cachedDayContentBytes == 0 && (try document()).contains(parent.comment),
                   "An oversized day remains complete but is not retained in the content cache")
        let before = archive.markdownFragmentGenerationCount
        try refresh([parent])
        try expect(archive.markdownFragmentGenerationCount == before + 1 && archive.cachedDayContentBytes == 0,
                   "Oversized repeated days fall back without expanding the one-MiB budget")
    }

    @MainActor private static func fragmentCacheParentAndBounds(_ root: URL) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let parent = Capture(capturedAt: date.addingTimeInterval(-86_400), kind: .task, title: "Earlier parent")
        let child = Capture(capturedAt: date, kind: .text, originalText: "Later attachment", title: "Child", parentTaskID: parent.id)
        let archive = ProjectFileArchive(root: root)
        try archive.synchronize([child], records: [child, parent], commit: { _ in })
        parent.title = "Renamed earlier parent"
        try archive.synchronize([child], records: [child, parent], commit: { _ in })
        let output = try archive.dayURL(project: nil, day: child.captureDay)
        try expect(archive.markdownFragmentGenerationCount == 2 && (try String(contentsOf: output, encoding: .utf8)).contains(parent.title),
                   "A parent outside this day invalidates its attachment's cached title")
        let replacement = Capture(snapshot: CaptureSnapshot(parent))
        replacement.title = "Replacement earlier parent"
        try archive.synchronize([child], records: [child, replacement], commit: { _ in })
        try expect(archive.markdownFragmentGenerationCount == 3 && (try String(contentsOf: output, encoding: .utf8)).contains(replacement.title),
                   "Parent replacement with the same UUID cannot leave a stale attachment title")
        try archive.synchronize([child], records: [child], commit: { _ in })
        try expect(archive.markdownFragmentGenerationCount == 4 && !(try String(contentsOf: output, encoding: .utf8)).contains(replacement.title),
                   "A missing parent falls back to its UUID instead of reusing the old title")

        let bounded = ProjectFileArchive(root: root.appendingPathComponent("Bounded"))
        try files.createDirectory(at: bounded.root, withIntermediateDirectories: true)
        let many = (0..<1_025).map { index in
            Capture(capturedAt: date.addingTimeInterval(Double(index)), kind: .text,
                    originalText: "Small complete record \(index)", title: "Record \(index)")
        }
        try bounded.synchronize([many[0]], records: many, commit: { _ in })
        let before = bounded.markdownFragmentGenerationCount
        try bounded.synchronize([many[0]], records: many, commit: { _ in })
        try expect(before == many.count && bounded.markdownFragmentGenerationCount == before + 1,
                   "At most1024 fragments are observed; a larger day regenerates only its uncached record")
        try expect(bounded.cachedDayContentBytes <= 1_024 * 1_024,
                   "A large record count never expands the one-MiB text budget")
        let complete = try String(contentsOf: bounded.dayURL(project: nil, day: many[0].captureDay), encoding: .utf8)
        try expect(many.allSatisfy { complete.contains($0.id.uuidString) },
                   "Cache bounds never truncate or omit the exported day")
    }

    @MainActor private static func refreshedMembershipSlices(_ root: URL) throws {
        _ = try seed(root, count: 12)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let queued = store.captures
        let retired = queued[4], removed = queued[5], absent = queued[6]
        let removedFolder = store.archiveURL(for: removed)!
        let absentFolder = store.archiveURL(for: absent)!
        try expect(store.currentCapture(id: retired.id) === retired,
                   "Warm the live lookup before the first archive slice")
        try expect(store.repairNextArchiveBatch() && store.pendingArchiveRepairCount == 8,
                   "The first maintenance slice still repairs four records with a warm lookup")

        // Model explicit metadata refresh between slices. A removed/reintroduced
        // ID must resolve its current object, never a cached launch-time model.
        let repository = try CaptureRepository(root: root)
        let replacement = Capture(snapshot: CaptureSnapshot(retired))
        replacement.comment = "Replacement comment after metadata refresh"
        try repository.remove(ids: [retired.id, absent.id])
        try store.refresh()
        try expect(store.currentCapture(id: retired.id) == nil && store.currentCapture(id: absent.id) == nil,
                   "Refresh removes both absent queued IDs from a previously built live lookup")
        let arrival = Capture(kind: .text, originalText: "Post-launch metadata arrival", title: "New arrival")
        try repository.save([replacement, arrival])
        try store.refresh()
        let current = store.currentCapture(id: retired.id)
        try expect(current != nil && current !== retired && current?.comment == replacement.comment,
                   "A reintroduced queued ID resolves the replacement loaded by the latest refresh")
        _ = try store.remove(removed)
        try expect(store.currentCapture(id: removed.id) == nil && store.pendingArchiveRepairCount == 8,
                   "Ordinary deletion invalidates the lookup while its queue entry waits to be safely skipped")

        try expect(store.repairNextArchiveBatch(maximumRecords: 100),
                   "Maintenance skips absent queue entries and repairs the next surviving records")
        let secondSliceIDs = Set([queued[4].id, queued[7].id, queued[8].id, queued[9].id])
        try expect(receiptIDs(store) == Set(queued.prefix(4).map(\.id)).union(secondSliceIDs)
                   && store.pendingArchiveRepairCount == 2,
                   "Refresh, removal and skipped IDs never expand the four-record slice bound")
        let currentMarkdown = try String(contentsOf: store.archiveURL(for: current!)!.appendingPathComponent("Capture.md"), encoding: .utf8)
        try expect(currentMarkdown.contains(replacement.comment) && retired.comment != replacement.comment,
                   "The queued receipt contains replacement metadata instead of stale launch-time content")
        try expect(store.repairNextArchiveBatch() && !store.repairNextArchiveBatch()
                   && store.pendingArchiveRepairCount == 0 && store.error == nil,
                   "The remaining two queued records drain without extra work or warnings")
        let survivorIDs = Set(queued.map(\.id)).subtracting([removed.id, absent.id])
        try expect(receiptIDs(store) == survivorIDs && store.currentCapture(id: arrival.id) != nil,
                   "Every surviving launch ID is repaired while the post-launch arrival remains outside this queue")
        try expect(!files.fileExists(atPath: removedFolder.path) && !files.fileExists(atPath: absentFolder.path),
                   "Neither ordinary deletion nor metadata refresh removal can recreate a retired receipt")
    }

    @MainActor private static func pendingAdmission(_ root: URL) throws {
        _ = try seed(root, count: 6)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let pending = root.appendingPathComponent(ManagementTransaction.directoryName, isDirectory: true)
        try files.createDirectory(at: pending, withIntermediateDirectories: true)
        let unknown = pending.appendingPathComponent("Unknown-pending-intent")
        try Data("Synthetic unresolved intent".utf8).write(to: unknown)
        let before = inventory(root)
        try expect(!store.repairNextArchiveBatch() && store.pendingArchiveRepairCount == 6,
                   "Pending transaction admission prevents dequeueing any batch IDs")
        try expect(inventory(root) == before && receiptIDs(store).isEmpty && store.hasPendingManagementRecovery,
                   "Pending transaction admission writes no archive receipt or generated document")
        try files.removeItem(at: unknown)
        try expect(store.repairNextArchiveBatch() && store.pendingArchiveRepairCount == 2,
                   "Fresh admission after the synthetic obstruction clears repairs the original first four IDs")
    }

    @MainActor private static func scopeFailureAndReopen(_ root: URL) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let records = (0..<4).map { index in
            Capture(capturedAt: Date(timeIntervalSince1970: 1_700_000_000 - Double(index)),
                    timeZone: TimeZone(secondsFromGMT: 0)!, kind: .text,
                    originalText: "Synthetic scope record \(index)", title: "Scope record \(index)")
        }
        for record in records { record.projectName = "Former" }
        try CaptureRepository(root: root).save(records)
        do { _ = try CaptureStore(root: root) }
        let day = records[0].captureDay
        let originalDay = root.appendingPathComponent(try ProjectFileArchive.dayRelativePath(project: "Former", day: day))
            .appendingPathComponent("\(day) - Captures and Links.md")
        let authored = Data("Synthetic author-edited former project document".utf8)
        try authored.write(to: originalDay)
        // Model a committed organization update awaiting its ordinary mirror repair.
        // The last verified sidecars still identify the former scope.
        for record in records { record.projectName = "Current" }
        try CaptureRepository(root: root).save(records)
        let obstruction = root.appendingPathComponent(ProjectFileArchive.projectRelativePath("Current"))
        try Data("Synthetic destination obstruction".utf8).write(to: obstruction)
        let blocked = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try expect(blocked.repairNextArchiveBatch() && blocked.error != nil,
                   "A failed shared scope keeps metadata and reports the batch failure")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        for record in blocked.captures {
            let url = blocked.archiveURL(for: record)!.appendingPathComponent("Capture.json")
            let old = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: url))
            try expect(old.projectName == "Former", "A failed aggregate export must not advance any affected former-scope receipt")
        }
        try files.removeItem(at: obstruction)
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        while reopened.repairNextArchiveBatch() {}
        let currentURL = try reopened.explorerDayURL(project: "Current", day: day)
        let current = try String(contentsOf: currentURL, encoding: .utf8)
        try expect(reopened.error == nil && records.allSatisfy { current.contains($0.id.uuidString) },
                   "Reopening retries every record and materializes the complete current-scope document")
        try expect(!files.fileExists(atPath: originalDay.path), "The former empty project document stays removed after retry")
        let preservedFolder = originalDay.deletingLastPathComponent().appendingPathComponent("Local edits")
        let saved = try files.contentsOfDirectory(at: preservedFolder, includingPropertiesForKeys: nil)
        try expect(saved.contains { (try? Data(contentsOf: $0)) == authored },
                   "Coalesced repair preserves authored former-scope bytes before removing its empty generated document")
        for record in reopened.captures {
            let url = reopened.archiveURL(for: record)!.appendingPathComponent("Capture.json")
            let latest = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: url))
            try expect(latest.projectName == "Current", "Successful coalesced repair advances each private receipt only after exports succeed")
        }
    }

    @MainActor private static func exactScopeOrder() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let parent = Capture(capturedAt: base, timeZone: utc, kind: .task, title: "Unfiled parent")
        let other = Capture(capturedAt: base.addingTimeInterval(-1), timeZone: utc, kind: .task, title: "Named parent")
        other.projectName = "Named"
        let first = Capture(capturedAt: base.addingTimeInterval(86_400), timeZone: utc, kind: .text,
            originalText: "First attached text", title: "First child", parentTaskID: parent.id)
        first.projectName = "Stale raw project"
        let different = Capture(capturedAt: first.capturedAt, timeZone: utc, kind: .text,
            originalText: "Other attached text", title: "Named child", parentTaskID: other.id)
        different.projectName = nil
        let second = Capture(capturedAt: first.capturedAt, timeZone: utc, kind: .text,
            originalText: "Second attached text", title: "Second child", parentTaskID: parent.id)
        second.projectName = "Another stale project"
        let tomorrow = Capture(capturedAt: first.capturedAt.addingTimeInterval(86_400), timeZone: utc, kind: .text,
            originalText: "Next day attached text", title: "Different day child", parentTaskID: parent.id)
        let input = [first, different, tomorrow, second, parent, other]
        let snapshots = input.map(CaptureSnapshot.init)
        let order = CaptureStore.groupedStartupArchiveRepairIDs(input)
        try expect(order == [parent.id, other.id, first.id, second.id, different.id, tomorrow.id],
                   "Parents precede attachments; exact inherited project and day determine groups while within-scope order stays stable")
        try expect(order.count == input.count && Set(order) == Set(input.map(\.id)),
                   "Scope grouping retains every current identity exactly once")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        for (record, snapshot) in zip(input, snapshots) {
            let before = try encoder.encode(snapshot)
            let after = try encoder.encode(CaptureSnapshot(record))
            try expect(before == after, "Scheduling does not mutate project, date, parent or any capture metadata")
        }
    }

    @MainActor private static func groupedScopeSlices(_ root: URL) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let utc = TimeZone(secondsFromGMT: 0)!
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let records = (0..<16).map { index -> Capture in
            let day = index / 8
            let record = Capture(capturedAt: base.addingTimeInterval(-Double(day * 86_400 + index % 8)),
                timeZone: utc, kind: .text, originalText: "Grouped synthetic record \(index)", title: "Grouped \(index)")
            record.projectName = index.isMultiple(of: 2) ? "Alpha" : "Beta"
            return record
        }
        try CaptureRepository(root: root).save(records)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let first = store.captures[0]
        let expected = Set(store.captures.filter {
            $0.projectName == first.projectName && $0.captureDay == first.captureDay
        }.map(\.id))
        try expect(expected.count == 4 && store.repairNextArchiveBatch(),
                   "The interleaved fixture contains four captures in its first exact export scope")
        try expect(receiptIDs(store) == expected && store.pendingArchiveRepairCount == 12,
                   "A four-ID slice repairs one complete scope instead of four chronological neighboring scopes")
        let moved = store.captures.first { !expected.contains($0.id) }!
        try store.setOrganization(moved, pinned: false, projectName: "Moved after queue creation")
        try expect(store.pendingArchiveRepairCount == 11,
                   "A live organization edit removes its old grouped ID from pending work immediately")
        while store.repairNextArchiveBatch() {}
        try expect(store.error == nil && store.pendingArchiveRepairCount == 0,
                   "Grouped maintenance drains without warning after a live project edit")
        try expect(receiptIDs(store) == Set(store.captures.map(\.id)),
                   "Every survivor has a receipt after grouping and a between-slice move")
        let movedDocument = try String(contentsOf: store.explorerDayURL(project: moved.projectName, day: moved.captureDay), encoding: .utf8)
        try expect(movedDocument.contains(moved.id.uuidString), "Moved content is exported at its current project")
        for project in ["Alpha", "Beta"] {
            let document = try String(contentsOf: store.explorerDayURL(project: project, day: moved.captureDay), encoding: .utf8)
            try expect(!document.contains(moved.id.uuidString), "The old grouping hint cannot put edited content back into a former project")
        }
    }

    @MainActor private static func groupedFamilyFailureAndReopen(_ root: URL) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let utc = TimeZone(secondsFromGMT: 0)!
        let parent = Capture(capturedAt: Date(timeIntervalSince1970: 1_700_000_000), timeZone: utc,
            kind: .task, title: "Synthetic parent task")
        parent.projectName = "Former family"
        let child = Capture(capturedAt: parent.capturedAt.addingTimeInterval(86_400), timeZone: utc,
            kind: .text, originalText: "Synthetic child text", title: "Synthetic child", parentTaskID: parent.id)
        child.projectName = "Former family"
        try CaptureRepository(root: root).save([parent, child])
        do { _ = try CaptureStore(root: root) }
        let former = root.appendingPathComponent(try ProjectFileArchive.dayRelativePath(project: "Former family", day: child.captureDay))
            .appendingPathComponent("\(child.captureDay) - Captures and Links.md")
        let authored = Data("Synthetic authored child-day content".utf8)
        try authored.write(to: former)
        // A committed parent move leaves the child's raw field unchanged. The
        // last good parent receipt still owns both former-scope obligations.
        parent.projectName = "Current family"
        try CaptureRepository(root: root).save([parent, child])
        let obstruction = root.appendingPathComponent(ProjectFileArchive.projectRelativePath("Current family"))
        try Data("Synthetic shared destination obstruction".utf8).write(to: obstruction)
        let blocked = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try expect(blocked.captures.first?.id == child.id,
                   "The newer child precedes its parent in ordinary capture order")
        try expect(blocked.repairNextArchiveBatch(maximumRecords: 1) && blocked.error != nil,
                   "The grouped first parent slice expands its different-day child and retains failure feedback")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        for record in blocked.captures {
            let url = blocked.archiveURL(for: record)!.appendingPathComponent("Capture.json")
            let snapshot = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: url))
            try expect(snapshot.projectName == "Former family",
                       "Failed grouped family export does not advance either old receipt")
        }
        try files.removeItem(at: obstruction)
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try expect(reopened.repairNextArchiveBatch(maximumRecords: 1) && reopened.pendingArchiveRepairCount == 0,
                   "One queued parent repair completes both family members before the child queue entry")
        try expect(!reopened.repairNextArchiveBatch() && reopened.error == nil,
                   "Already repaired child IDs do not cause duplicate startup writes")
        for record in reopened.captures {
            let current = try String(contentsOf: reopened.explorerDayURL(project: "Current family", day: record.captureDay), encoding: .utf8)
            try expect(current.contains(record.id.uuidString), "Parent and different-day child export under the current effective project")
        }
        try expect(receiptIDs(reopened) == [parent.id, child.id], "Every family member retains its own verified receipt")
        let localEdits = former.deletingLastPathComponent().appendingPathComponent("Local edits")
        let preserved = try files.contentsOfDirectory(at: localEdits, includingPropertiesForKeys: nil)
        try expect(preserved.contains { (try? Data(contentsOf: $0)) == authored },
                   "Parent-first coalescing still preserves authored former child-day bytes")
        try expect(!files.fileExists(atPath: former.path), "The empty former child scope is retired only after successful repair")
    }

    @MainActor private static func selectiveFormerChildScopeFailure(_ root: URL) throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let utc = TimeZone(secondsFromGMT: 0)!
        let parent = Capture(capturedAt: Date(timeIntervalSince1970: 1_700_000_000), timeZone: utc,
            kind: .task, title: "Selective parent")
        parent.projectName = "Former selective"
        let child = Capture(capturedAt: parent.capturedAt.addingTimeInterval(86_400), timeZone: utc,
            kind: .text, originalText: "Selective attached text", title: "Selective child", parentTaskID: parent.id)
        child.projectName = "Former selective"
        try CaptureRepository(root: root).save([parent, child])
        do { _ = try CaptureStore(root: root) }
        let former = root.appendingPathComponent(try ProjectFileArchive.dayRelativePath(project: "Former selective", day: child.captureDay))
            .appendingPathComponent("\(child.captureDay) - Captures and Links.md")
        let authored = Data("Synthetic external edit in former child-day document".utf8)
        try authored.write(to: former)
        let savedOutsideDocumentPath = root.appendingPathComponent("Synthetic held former document.txt")
        try files.moveItem(at: former, to: savedOutsideDocumentPath)
        // Only the child's former-day document fails regular-file validation.
        // Both current documents and the parent's former day remain writable.
        try files.createDirectory(at: former, withIntermediateDirectories: false)
        parent.projectName = "Current selective"
        try CaptureRepository(root: root).save([parent, child])
        let blocked = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try expect(blocked.repairNextArchiveBatch(maximumRecords: 1) && blocked.error != nil,
                   "Selective child former-scope failure is visible during a parent-first family slice")
        for record in blocked.captures {
            let current = try String(contentsOf: blocked.explorerDayURL(project: "Current selective", day: record.captureDay), encoding: .utf8)
            try expect(current.contains(record.id.uuidString), "Current parent/child exports succeed independently of the single former-child obstruction")
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let savedParent = blocked.captures.first { $0.id == parent.id }!
        let parentReceipt = blocked.archiveURL(for: savedParent)!.appendingPathComponent("Capture.json")
        let parentSnapshot = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: parentReceipt))
        try expect(parentSnapshot.projectName == "Former selective",
                   "A successful parent-day export must not erase the old parent project while an expanded child's former-day export failed")
        let savedChild = blocked.captures.first { $0.id == child.id }!
        let childReceipt = blocked.archiveURL(for: savedChild)!.appendingPathComponent("Capture.json")
        let childSnapshot = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: childReceipt))
        try expect(childSnapshot.projectName == "Former selective", "The failed child retains its old receipt too")
        try expect(try Data(contentsOf: savedOutsideDocumentPath) == authored,
                   "The fixture's authored document stays exact while its filename is obstructed")
        let obstructionContents = try files.contentsOfDirectory(at: former, includingPropertiesForKeys: nil)
        try expect(obstructionContents.isEmpty, "The owned directory obstruction was not modified")
        try files.removeItem(at: former)
        try files.moveItem(at: savedOutsideDocumentPath, to: former)
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        while reopened.repairNextArchiveBatch() {}
        try expect(reopened.error == nil && reopened.pendingArchiveRepairCount == 0,
                   "A fresh session retries the retained parent and child scope obligations")
        try expect(!files.fileExists(atPath: former.path), "Retry retires the actual former child-day document instead of forgetting its project")
        let localEdits = former.deletingLastPathComponent().appendingPathComponent("Local edits")
        let preserved = try files.contentsOfDirectory(at: localEdits, includingPropertiesForKeys: nil)
        try expect(preserved.contains { (try? Data(contentsOf: $0)) == authored },
                   "Retry preserves the exact former child-day outside edit before retirement")
        let currentParent = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: parentReceipt))
        try expect(currentParent.projectName == "Current selective", "The parent receipt advances after every family export succeeds")
        try expect(receiptIDs(reopened) == [parent.id, child.id], "Selective failure and reopen retain all family receipts")
    }

    @MainActor static func main() async throws {
        let root = files.temporaryDirectory.appendingPathComponent("DaBinDeferredArchive-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let coldRoot = root.appendingPathComponent("Cold")
        let seeded = try seed(coldRoot, count: 8)
        let store = try CaptureStore(root: coldRoot, repairArchiveOnOpen: false)
        try expect(store.captures.count == seeded.count && store.pendingArchiveRepairCount == seeded.count,
                   "Metadata is fully available before readable-folder maintenance starts")
        try expect(!files.fileExists(atPath: store.archiveRoot.path), "Deferred initialization writes no readable mirrors")
        try expect(CaptureSearch.groups(captures: store.captures, query: "startup", filter: .all).flatMap(\.entries).count == seeded.count,
                   "Search works immediately before mirror creation")
        store.startArchiveRepair()
        await store.waitForArchiveRepair()
        try expect(store.pendingArchiveRepairCount == 0 && store.captures.allSatisfy {
            files.fileExists(atPath: store.archiveURL(for: $0)!.appendingPathComponent("Capture.json").path)
        }, "Background maintenance eventually creates every readable folder")

        let synchronousRoot = root.appendingPathComponent("Synchronous")
        _ = try seed(synchronousRoot, count: 1)
        let synchronous = try CaptureStore(root: synchronousRoot)
        try expect(files.fileExists(atPath: synchronous.archiveURL(for: synchronous.captures[0])!.appendingPathComponent("Capture.json").path),
                   "The existing synchronous initializer contract remains available to explicit callers")

        let cancelRoot = root.appendingPathComponent("Cancel")
        _ = try seed(cancelRoot, count: 12)
        let cancellable = try CaptureStore(root: cancelRoot, repairArchiveOnOpen: false)
        cancellable.startArchiveRepair()
        cancellable.cancelArchiveRepair()
        try await Task.sleep(for: .milliseconds(60))
        try expect(!files.fileExists(atPath: cancellable.archiveRoot.path) && cancellable.pendingArchiveRepairCount == 12,
                   "Cancellation before first slice prevents all post-shutdown mirror writes")
        cancellable.startArchiveRepair()
        let limit = Date().addingTimeInterval(3)
        while cancellable.pendingArchiveRepairCount == 12 && Date() < limit { try await Task.sleep(for: .milliseconds(5)) }
        try expect(cancellable.pendingArchiveRepairCount < 12, "A cancelled sweep can resume")
        cancellable.cancelArchiveRepair()
        let afterCancel = inventory(cancelRoot)
        try await Task.sleep(for: .milliseconds(80))
        try expect(inventory(cancelRoot) == afterCancel, "No queued repair writes after cancellation completes")
        let resumed = try CaptureStore(root: cancelRoot, repairArchiveOnOpen: false)
        resumed.startArchiveRepair()
        await resumed.waitForArchiveRepair()
        try expect(resumed.pendingArchiveRepairCount == 0, "A new session repairs work left by interrupted shutdown")

        let editRoot = root.appendingPathComponent("Edits")
        _ = try seed(editRoot, count: 3)
        let editable = try CaptureStore(root: editRoot, repairArchiveOnOpen: false)
        let changed = editable.captures[0]
        let deleted = editable.captures[1]
        let deletedFolder = editable.archiveURL(for: deleted)!
        try editable.update(changed, comment: "Latest user edit", reminderAt: nil, reminderTimeZoneID: nil)
        try expect(editable.pendingArchiveRepairCount == 2, "An immediate scoped save removes redundant queued maintenance")
        _ = try editable.remove(deleted)
        editable.startArchiveRepair()
        await editable.waitForArchiveRepair()
        let markdown = try String(contentsOf: editable.archiveURL(for: changed)!.appendingPathComponent("Capture.md"), encoding: .utf8)
        try expect(markdown.contains("Latest user edit"), "Deferred repair never restores a stale launch snapshot over an edit")
        try expect(!files.fileExists(atPath: deletedFolder.path) && !editable.captures.contains { $0.id == deleted.id },
                   "A queued deleted capture cannot recreate its folder or metadata")

        let preserveRoot = root.appendingPathComponent("Preserve")
        let originalStore = try CaptureStore(root: preserveRoot)
        let original = try originalStore.createNote(text: "Original note")
        let folder = originalStore.archiveURL(for: original)!
        let externalEdit = "A synthetic external edit to preserve"
        try Data(externalEdit.utf8).write(to: folder.appendingPathComponent("Capture.md"))
        let preserving = try CaptureStore(root: preserveRoot, repairArchiveOnOpen: false)
        try expect(try String(contentsOf: folder.appendingPathComponent("Capture.md"), encoding: .utf8) == externalEdit,
                   "Metadata-ready startup leaves existing readable files untouched")
        preserving.startArchiveRepair()
        await preserving.waitForArchiveRepair()
        let editURLs = try files.contentsOfDirectory(at: folder.appendingPathComponent("Local edits"), includingPropertiesForKeys: nil)
        try expect(editURLs.contains { (try? String(contentsOf: $0, encoding: .utf8)) == externalEdit },
                   "Deferred mirror repair retains edited sidecars using the original safety-copy policy")

        let failureRoot = root.appendingPathComponent("Failure")
        _ = try seed(failureRoot, count: 1)
        try Data("A synthetic obstruction".utf8).write(to: failureRoot.appendingPathComponent("Archive"))
        let obstructed = try CaptureStore(root: failureRoot, repairArchiveOnOpen: false)
        obstructed.startArchiveRepair()
        await obstructed.waitForArchiveRepair()
        try expect(obstructed.captures.count == 1 && obstructed.error != nil, "A mirror failure keeps authoritative metadata and surfaces retryable feedback")
        try files.removeItem(at: failureRoot.appendingPathComponent("Archive"))
        let repaired = try CaptureStore(root: failureRoot, repairArchiveOnOpen: false)
        repaired.startArchiveRepair()
        await repaired.waitForArchiveRepair()
        try expect(repaired.error == nil && files.fileExists(atPath: repaired.archiveURL(for: repaired.captures[0])!.path),
                   "The next launch retries an interrupted or obstructed readable-folder repair")
        try repeatedDayContents(root.appendingPathComponent("Repeated day contents"))
        try fragmentCacheParentAndBounds(root.appendingPathComponent("Fragment parent and bounds"))
        try exactScopeOrder()
        try groupedScopeSlices(root.appendingPathComponent("Grouped scopes"))
        try groupedFamilyFailureAndReopen(root.appendingPathComponent("Grouped families"))
        try selectiveFormerChildScopeFailure(root.appendingPathComponent("Selective child scope"))
        try boundedSlices(root.appendingPathComponent("Bounded slices"))
        try refreshedMembershipSlices(root.appendingPathComponent("Refreshed membership slices"))
        try pendingAdmission(root.appendingPathComponent("Pending admission"))
        try scopeFailureAndReopen(root.appendingPathComponent("Shared scopes"))
        print("PASS: \(checks) deferred archive readiness, cancellation, recovery, edit, and deletion checks.")
    }
}
