import AppKit
import Foundation
import Darwin
import CryptoKit
import UniformTypeIdentifiers

/// Inspect the ZIP container independently of Apple's permissive filename
/// decoder. These small fixtures use ordinary (non-ZIP64) central directories.
private enum ZIPPortabilityFixture {
    static let metadataNames = ["com.dabin.zip-fixture", "com.apple.ResourceFork"]

    static func seedPrivateMetadata(_ url: URL) throws {
        let payload = Data("Private fixture metadata must stay out of exports".utf8)
        for name in metadataNames {
            let result = payload.withUnsafeBytes {
                setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0)
            }
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    static func hasNoPrivateMetadata(_ url: URL) -> Bool {
        metadataNames.allSatisfy {
            getxattr(url.path, $0, nil, 0, 0, 0) == -1 && errno == ENOATTR
        }
    }


    /// Retain only explicitly requested fictional evidence. Expected hashes come
    /// from fixture inputs, never from decoding the ZIP under test.
    static func retain(_ archive: URL, label: String, names: Set<String>, payloads: [String: Data]) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_ZIP_PORTABILITY_OUTPUT"] else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let bytes = try Data(contentsOf: archive)
        let filename = label + "-unicode.zip"
        try bytes.write(to: output.appendingPathComponent(filename), options: .atomic)
        let report: [String: Any] = [
            "archive": filename, "archiveSHA256": hash(bytes),
            "expectedUTF8Members": names.sorted(),
            "expectedPayloadSHA256": payloads.mapValues(hash),
            "payloadHashScope": "Independent fictional input bytes and authored summary/notes; manifest.json semantics are checked by the native suite."
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(label + "-unicode-manifest.json"), options: .atomic)
    }

    static func verify(_ url: URL, expectedNames: Set<String>) throws -> Int {
        let bytes = [UInt8](try Data(contentsOf: url))
        var checks = 0
        func require(_ condition: Bool, _ message: String) throws {
            checks += 1
            guard condition else { throw NSError(domain: "ZIPPortabilityFixture", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func integer(_ offset: Int, _ width: Int) throws -> Int {
            try require(offset >= 0 && offset <= bytes.count - width, "ZIP integer stays within the fixture")
            return (0..<width).reduce(0) { $0 | Int(bytes[offset + $1]) << ($1 * 8) }
        }
        try require(bytes.count >= 22, "ZIP contains its end directory record")
        let end = try stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1).first {
            try integer($0, 4) == 0x06054b50 && $0 + 22 + integer($0 + 20, 2) == bytes.count
        }
        try require(end != nil, "ZIP ends with a complete central directory")
        let endOffset = end!
        let count = try integer(endOffset + 10, 2)
        let directorySize = try integer(endOffset + 12, 4)
        var cursor = try integer(endOffset + 16, 4)
        try require(count < 65_535 && cursor + directorySize == endOffset,
                    "Small ZIP fixture has a bounded ordinary central directory")
        var names = Set<String>()
        for _ in 0..<count {
            try require(try integer(cursor, 4) == 0x02014b50, "Each central header has its ZIP signature")
            let flags = try integer(cursor + 8, 2)
            let nameLength = try integer(cursor + 28, 2)
            let extraLength = try integer(cursor + 30, 2)
            let commentLength = try integer(cursor + 32, 2)
            let local = try integer(cursor + 42, 4)
            let nameStart = cursor + 46, nameEnd = nameStart + nameLength
            try require(nameEnd <= endOffset, "Central filename remains inside its directory")
            let nameBytes = Array(bytes[nameStart..<nameEnd])
            let decoded = String(bytes: nameBytes, encoding: .utf8)
            try require(decoded != nil, "Every generated ZIP name is valid UTF-8")
            let name = decoded!
            try require(names.insert(name).inserted, "ZIP does not duplicate member paths")
            try require(!name.split(separator: "/").contains { $0 == "__MACOSX" || $0.hasPrefix("._") },
                        "Export ZIP omits AppleDouble and resource metadata entries")
            try require(try integer(local, 4) == 0x04034b50, "Central entry points to its local header")
            let localFlags = try integer(local + 6, 2)
            let localNameLength = try integer(local + 26, 2)
            try require(localFlags == flags && localNameLength == nameLength
                        && local + 30 + localNameLength <= cursor, "Local and central metadata agree")
            try require(Array(bytes[(local + 30)..<(local + 30 + localNameLength)]) == nameBytes,
                        "Local and central filenames are identical")
            if nameBytes.contains(where: { $0 >= 0x80 }) {
                try require(flags & 0x0800 != 0 && localFlags & 0x0800 != 0,
                            "Unicode ZIP names declare UTF-8 in both central and local headers")
            }
            cursor = nameEnd + extraLength + commentLength
        }
        try require(cursor == endOffset && names == expectedNames,
                    "ZIP contains exactly the expected portable paths")
        return checks
    }
}

@main struct WorkspaceTests {
    @MainActor private static func exactDateFiltering(_ root: URL) throws -> Int {
        var checks = 0
        func expect(_ condition: Bool, _ message: String) throws {
            checks += 1
            if !condition { throw NSError(domain: "WorkspaceTests", code: 4,
                userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(root: root)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func date(_ day: String) -> Date { ProjectDateSelection.date(for: day, calendar: calendar)! }
        let days = ["2026-10-30", "2026-10-31", "2026-11-01", "2026-11-02", "2026-11-03"]
        let captures = days.map { day -> Capture in
            let capture = Capture(capturedAt: date(day), timeZone: calendar.timeZone, kind: .text,
                                  originalText: "Client fixture " + day, title: day)
            capture.projectName = "Client calendar"
            return capture
        }
        // Both end days survive a reversed selection, a month boundary and DST.
        let range = ProjectDateSelection(start: date(days[3]), end: date(days[1]), calendar: calendar)
        workspace.selectDates(range)
        let expected = Set(captures[1...3].map(\.id))
        try expect(workspace.hasDateFilter && workspace.selectedDateRange == range
            && workspace.dateFilter == .anytime, "An exact range replaces the relative date preset")
        try expect(Set(WorkspaceQuery.items(captures, workspace: workspace, project: "Client calendar",
            filter: .all, query: "").map(\.id)) == expected,
            "Workspace results include both range endpoints and exclude neighboring civil days across DST")
        try expect(Set(ExplorerQuery.items(captures, workspace: workspace, project: "Client calendar",
            filter: .all, pinnedOnly: false).map(\.id)) == expected,
            "Explorer and workspace apply the same exact range")
        workspace.mode = .shelf
        try workspace.setOnShelf(captures.map(\.id), included: true)
        try expect(Set(WorkspaceQuery.items(captures, workspace: workspace, project: "Client calendar",
            filter: .all, query: "").map(\.id)) == expected,
            "Filtered Shelf contents supplied to export contain only the shown range")
        try expect(!workspace.dateFilterTitle.isEmpty && workspace.dateFilterKey == range.cacheKey,
                   "Filter labels and viewport identity represent the exact dates")
        let before = workspace.snapshot
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        workspace.dateFilter = .today
        try expect(workspace.snapshot == before && workspace.selectedDateRange == range && workspace.error != nil,
                   "A failed preset write does not discard the active exact range")
        workspace.failureInjector = nil
        workspace.dateFilter = .today
        try expect(workspace.selectedDateRange == nil && workspace.dateFilter == .today
            && workspace.includesDate(days[2], now: date(days[2]), calendar: calendar)
            && !workspace.includesDate(days[1], now: date(days[2]), calendar: calendar),
            "A preset clears the prior exact range and applies its own civil-day scope")
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        workspace.selectDates(range)
        try expect(workspace.selectedDateRange == nil && workspace.dateFilter == .today,
                   "An exact-range save failure keeps the existing relative preset")
        workspace.failureInjector = nil
        workspace.selectDates(range)
        let reopened = WorkspaceStore(root: root)
        try expect(reopened.selectedDateRange == nil && reopened.dateFilter == .anytime,
                   "Session-only dates do not require a workspace migration or restore a stale relative preset")
        var destination = NavigationWorkspacePresentation()
        destination.mode = .collection
        destination.selectedDateRange = ProjectDateSelection(date: date(days[4]), mode: .day, calendar: calendar)
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        do {
            try workspace.restoreNavigationScope(project: nil, presentation: destination)
            try expect(false, "Injected date history restoration must fail")
        } catch CaptureStoreError.injectedInterruption { }
        try expect(workspace.selectedDateRange == range && workspace.mode == .shelf,
                   "Failed history restoration publishes neither the new mode nor its exact date")
        workspace.failureInjector = nil
        try workspace.restoreNavigationScope(project: nil, presentation: destination)
        try expect(workspace.selectedDateRange == destination.selectedDateRange && workspace.mode == .collection,
                   "Successful history restoration restores the exact date with its destination")
        workspace.dateFilter = .anytime
        try expect(!workspace.hasDateFilter && workspace.selectedDateRange == nil
            && WorkspaceQuery.items(captures, workspace: workspace, project: nil, filter: .all, query: "").count == 5,
            "Any date clears the range even when the saved preset already is Any date")
        return checks
    }

    @MainActor private static func projectScopePersistence(_ root: URL) throws -> Int {
        var checks = 0
        func expect(_ condition: Bool, _ message: String) throws {
            checks += 1
            if !condition { throw NSError(domain: "WorkspaceTests", code: 2,
                userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(root: root)
        let first = UUID(), second = UUID()
        var legacy = WorkspaceSnapshot()
        legacy.selectedProject = "First"; legacy.selectedCaptureID = first
        try workspace.save(legacy)
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        do {
            try workspace.selectProject(nil, unfiledOnly: true)
            try expect(false, "An injected project scope write must fail")
        } catch CaptureStoreError.injectedInterruption { }
        try expect(workspace.snapshot == legacy && workspace.error != nil,
                   "Failed scope save publishes neither a new project nor half an Unfiled destination")
        try expect(try WorkspaceStore.readSnapshot(at: root) == legacy,
                   "Failed scope save keeps the legacy persisted selection unchanged")
        workspace.failureInjector = nil
        var writes = 0
        workspace.failureInjector = { writes += 1 }
        try workspace.selectProject(nil, unfiledOnly: true)
        try expect(writes == 1 && workspace.selectedProject == nil && workspace.explorerUnfiledOnly
            && workspace.selectedCaptureID == nil
            && workspace.snapshot.projectSelections?[WorkspaceSnapshot.projectKey("First")] == first,
                   "One transaction switches to Unfiled and migrates the legacy selection under its original project")
        try workspace.selectProject("Second", unfiledOnly: false)
        workspace.selectedCaptureID = second
        try workspace.selectProject("First", unfiledOnly: false)
        try expect(workspace.selectedCaptureID == first, "Switching back retrieves only the first project's selection")
        let before = workspace.snapshot
        var presentation = NavigationWorkspacePresentation()
        presentation.mode = .shelf; presentation.selectedID = second; presentation.source = "Fixture Editor"
        presentation.dateFilter = .lastSevenDays; presentation.originFilter = .clipboard
        presentation.snippetsOnly = true; presentation.unfiledOnly = false
        presentation.grouping = .date; presentation.query = "Exact fixture query"; presentation.dailyFiles = true
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        do {
            try workspace.restoreNavigationScope(project: "Second", presentation: presentation)
            try expect(false, "Injected history scope restoration must fail")
        } catch CaptureStoreError.injectedInterruption { }
        try expect(workspace.snapshot == before && (try WorkspaceStore.readSnapshot(at: root)) == before,
                   "Failed history restore keeps all project, selection and presentation fields together")
        writes = 0
        workspace.failureInjector = { writes += 1 }
        try workspace.restoreNavigationScope(project: "Second", presentation: presentation)
        try expect(writes == 1 && workspace.selectedProject == "Second" && workspace.selectedCaptureID == second
            && workspace.mode == .shelf && workspace.sourceApplication == presentation.source
            && workspace.dateFilter == .lastSevenDays && workspace.originFilter == .clipboard
            && workspace.snippetsOnly && workspace.explorerGrouping == .date
            && workspace.explorerQuery == presentation.query && workspace.explorerShowsDailyFiles,
                   "One successful history transaction restores the exact destination and its preferences")
        let reopened = WorkspaceStore(root: root)
        try expect(reopened.snapshot == workspace.snapshot && reopened.selectedCaptureID == second,
                   "Restart observes the complete scope and its selected identity")
        reopened.selectedProject = "First"
        try expect(reopened.selectedCaptureID == first, "The previous project's selection survives scope restoration and restart")
        return checks
    }
    @MainActor private static func scratchpadRemovalPersistence(_ root: URL) throws -> Int {
        var checks = 0
        func expect(_ value: Bool, _ message: String) throws {
            checks += 1
            if !value { throw NSError(domain: "WorkspaceTests", code: 3, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func rejected(_ operation: () throws -> Void, _ message: String) throws {
            var failed = false
            do { try operation() } catch { failed = true }
            try expect(failed, message)
        }
        let store = try CaptureStore(root: root)
        let workspace = WorkspaceStore(root: root)
        let project = "Recovery fixture"
        let key = WorkspaceSnapshot.projectKey(project)
        let original = "Original note\nעברית 日本語 📝\n  exact spacing  "
        let pending = original + "\nUncommitted edit survives failed deletion"
        try workspace.setScratchpad(text: original, project: project)
        try workspace.setProjectColor(hex: "336699", for: project)
        let copy = try store.capture(text: original, projectName: project)[0]
        let saved = workspace.snapshot
        let savedBytes = try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        try rejected({ try workspace.setScratchpad(text: pending, project: project) }, "The pending-note fixture actually encounters a save failure")
        try rejected({ _ = try workspace.trashScratchpad(project: project) }, "Failed deletion reports the original storage failure")
        try expect(workspace.snapshot == saved && workspace.scratchpad(project: project) == pending && workspace.hasUnsavedChanges,
                   "Failed deletion retains both saved note and exact pending edit without substituting an empty draft")
        try expect(workspace.deletedScratchpads.isEmpty && (try Data(contentsOf: root.appendingPathComponent(WorkspaceStore.filename))) == savedBytes,
                   "Failed deletion publishes no receipt and changes no durable workspace bytes")
        workspace.failureInjector = nil
        let receipt = try workspace.trashScratchpad(project: project)
        try expect(receipt.note.text == pending && receipt.note.projectName == project && receipt.note.updatedAt == saved.scratchpads[key]?.updatedAt,
                   "Deletion recovers the actual pending text and original saved edit date under its exact project")
        try expect(workspace.scratchpad(project: project).isEmpty && !workspace.hasUnsavedChanges && workspace.deletedScratchpads == [receipt],
                   "One successful transaction empties the live note and records one recovery receipt")
        try expect(workspace.snapshot.scratchpads[key]?.projectName == project && workspace.snapshot.projectColors == saved.projectColors
            && copy.originalText == original && store.captures.contains { $0 === copy },
                   "Note deletion retains project identity, color and independently saved capture copies")
        let reopened = WorkspaceStore(root: root)
        try expect(reopened.deletedScratchpads == [receipt] && reopened.scratchpad(project: project).isEmpty,
                   "Deleted note identity, content and dates survive restart")
        try workspace.setScratchpad(text: "Newer saved note", project: project)
        try rejected({ try workspace.restoreDeletedScratchpad(id: receipt.id) }, "Restoration refuses to replace a newer saved note")
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        try rejected({ try workspace.setScratchpad(text: "", project: project) }, "A failed clear leaves an empty pending draft over saved text")
        try expect(workspace.scratchpad(project: project).isEmpty && !workspace.canRestoreDeletedScratchpad(id: receipt.id),
                   "An empty pending clear cannot conceal the nonempty durable note from restore eligibility")
        try rejected({ try workspace.restoreDeletedScratchpad(id: receipt.id) }, "Restore checks saved and pending text independently")
        workspace.failureInjector = nil
        try workspace.setScratchpad(text: "", project: project)
        let beforeRestore = workspace.snapshot
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        try rejected({ try workspace.restoreDeletedScratchpad(id: receipt.id) }, "A failed restore remains explicit and retryable")
        try expect(workspace.snapshot == beforeRestore && workspace.canRestoreDeletedScratchpad(id: receipt.id),
                   "Failed restoration consumes neither the receipt nor the empty live marker")
        workspace.failureInjector = nil
        try workspace.restoreDeletedScratchpad(id: receipt.id)
        try expect(workspace.snapshot.scratchpads[key] == receipt.note && workspace.deletedScratchpads.isEmpty,
                   "Successful restoration recovers exact text and original date once")
        try rejected({ try workspace.restoreDeletedScratchpad(id: receipt.id) }, "A consumed recovery identity cannot be restored twice")
        let second = try workspace.trashScratchpad(project: project)
        try expect(second.id != receipt.id, "A later independent deletion receives a distinct identity")
        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        try rejected({ try workspace.setScratchpad(text: "Pending newer note", project: project) }, "The newer pending note is actually unsaved")
        try expect(!workspace.canRestoreDeletedScratchpad(id: second.id), "Restore refuses a newer pending note even while the saved marker is empty")
        try rejected({ try workspace.permanentDeleteScratchpad(id: second.id) }, "Permanent deletion reports storage failure without consuming recovery")
        try expect(workspace.deletedScratchpads == [second] && workspace.scratchpad(project: project) == "Pending newer note",
                   "Failed permanent deletion retains recovery and pending live text")
        workspace.failureInjector = nil
        try workspace.permanentDeleteScratchpad(id: second.id)
        try expect(workspace.deletedScratchpads.isEmpty && workspace.scratchpad(project: project) == "Pending newer note"
            && workspace.snapshot.projectColors == saved.projectColors && copy.originalText == original,
                   "Permanent deletion removes only its receipt, preserving current pending note, project and saved copy")
        try workspace.setScratchpad(text: "Unfiled exact\ntext", project: nil)
        let unfiled = try workspace.trashScratchpad(project: nil)
        try workspace.restoreDeletedScratchpad(id: unfiled.id)
        try expect(workspace.scratchpad(project: nil) == "Unfiled exact\ntext" && workspace.scratchpad(project: project) == "Pending newer note",
                   "Unfiled recovery remains separate from named project notes")
        var legacy = WorkspaceSnapshot()
        let decoded = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(legacy))
        try expect(decoded.deletedScratchpads == nil && (try decoded.validated()) == legacy,
                   "Legacy schema-one workspaces need no deleted-note field or migration")
        legacy.deletedScratchpads = [receipt, receipt]
        try rejected({ _ = try legacy.validated() }, "Duplicate recovery identities are rejected before persistence")
        legacy.deletedScratchpads = [WorkspaceDeletedScratchpad(note: receipt.note, deletedAt: Date(timeIntervalSinceReferenceDate: .infinity))]
        try rejected({ _ = try legacy.validated() }, "Nonfinite deletion dates cannot enter durable recovery")
        legacy.deletedScratchpads = [WorkspaceDeletedScratchpad(note: WorkspaceScratchpad(text: "  \n", projectName: nil, updatedAt: Date()))]
        try rejected({ _ = try legacy.validated() }, "Blank recovered notes are rejected rather than creating empty trash cards")
        return checks
    }

    @MainActor static func main() async throws {
        var checks = 0
        func expect(_ value: Bool, _ message: String) throws {
            checks += 1
            if !value { throw NSError(domain: "WorkspaceTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let files = FileManager.default
        for symbol in ["square.stack", "doc.on.clipboard", "tray.full", "note.text", "text.badge.star", "tray.and.arrow.down", "rectangle.and.text.magnifyingglass"] {
            try expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                "Workspace symbol \(symbol) is available in macOS")
        }
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-WorkspaceTests-\(UUID())")
        defer { try? files.removeItem(at: root) }
        checks += try projectScopePersistence(root.appendingPathComponent("scope-transactions"))
        checks += try exactDateFiltering(root.appendingPathComponent("exact-date-filters"))
        checks += try scratchpadRemovalPersistence(root.appendingPathComponent("note-recovery"))
        let store = try CaptureStore(root: root.appendingPathComponent("archive"))
        let workspace = WorkspaceStore(root: store.root)
        try expect(workspace.error == nil && workspace.mode == .collection && workspace.shelfCaptureIDs.isEmpty,
            "An old capture archive opens with a clean optional workspace")
        try workspace.setScratchpad(text: "A client commitment", project: "Client A")
        try workspace.setScratchpad(text: "A separate brief", project: "Client B")
        try workspace.setScratchpad(text: "Unfiled thought", project: nil)
        try expect(workspace.scratchpad(project: "Client A") == "A client commitment"
            && workspace.scratchpad(project: "Client B") == "A separate brief" && workspace.scratchpad(project: nil) == "Unfiled thought",
            "Project scratchpads stay independent")

        workspace.failureInjector = { throw CaptureStoreError.injectedInterruption }
        do { try workspace.setScratchpad(text: "Unsaved commitment", project: "Client A"); try expect(false, "Injected save must fail") }
        catch CaptureStoreError.injectedInterruption { }
        try expect(workspace.hasUnsavedChanges && workspace.scratchpad(project: "Client A") == "Unsaved commitment",
            "Failed autosave keeps the actual edit available across navigation")
        try expect(try WorkspaceStore.readSnapshot(at: store.root)?.scratchpads[WorkspaceSnapshot.projectKey("Client A")]?.text == "A client commitment",
            "Failed autosave does not overwrite prior persisted text")
        workspace.failureInjector = nil
        try workspace.setScratchpad(text: workspace.scratchpad(project: "Client A"), project: "Client A")
        try expect(!workspace.hasUnsavedChanges && workspace.error == nil, "Retry commits the pending scratchpad")

        let now = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let old = try store.capture(text: "A reusable reply", at: yesterday,
            receipt: .automatic(.automaticClipboard, sourceApplicationName: "Mail", sourceApplicationBundleIdentifier: "com.apple.mail"))[0]
        let recent = try store.capture(text: "Feedback from Client A", at: now,
            receipt: .automatic(.automaticClipboard, sourceApplicationName: "Safari", sourceApplicationBundleIdentifier: "com.apple.Safari"))[0]
        let other = try store.capture(text: "Feedback from Client B", at: now.addingTimeInterval(-10))[0]
        let task = try store.createTask(text: "Call client", at: now)
        try store.setOrganization(old, pinned: true, projectName: "Client A")
        try store.setOrganization(recent, pinned: false, projectName: "Client A")
        try store.setOrganization(other, pinned: false, projectName: "Client B")
        try workspace.setOnShelf([recent.id, old.id, recent.id], included: true)
        try workspace.setSnippetName("Standard response", for: old.id)
        try workspace.markInboxProcessed([old.id])
        workspace.mode = .clipboard
        workspace.selectedProject = "Client A"
        workspace.selectedCaptureID = old.id
        try expect(WorkspaceQuery.items(store.captures, workspace: workspace, project: nil, filter: .all, query: "").first?.id == recent.id,
            "Recent clipboard content stays above old pinned snippets")
        try expect(!WorkspaceQuery.items(store.captures, workspace: workspace, project: nil, filter: .all, query: "").contains { $0.id == task.id },
            "Standalone tasks do not clutter clipboard history")
        try expect(WorkspaceQuery.items(store.captures, workspace: workspace, project: "Client A", filter: .all, query: "standard").map(\.id) == [old.id],
            "Snippet aliases are searchable without replacing original text")
        workspace.sourceApplication = "Safari"
        try expect(WorkspaceQuery.items(store.captures, workspace: workspace, project: "Client A", filter: .text, query: "").map(\.id) == [recent.id],
            "Clipboard source, content-type and project filters intersect")
        workspace.sourceApplication = nil
        workspace.dateFilter = .today
        try expect(WorkspaceQuery.items(store.captures, workspace: workspace, project: "Client A", filter: .all, query: "", now: now).map(\.id) == [recent.id],
            "Today excludes earlier clipboard receipts")
        workspace.dateFilter = .anytime
        workspace.originFilter = .clipboard
        try expect(WorkspaceQuery.items(store.captures, workspace: workspace, project: nil, filter: .all, query: "").count == 2,
            "Origin filtering does not mislabel manual notes as automatic copies")
        workspace.originFilter = .all
        workspace.snippetsOnly = true
        try expect(WorkspaceQuery.items(store.captures, workspace: workspace, project: nil, filter: .all, query: "").map(\.id) == [old.id],
            "Named snippets use their own quick-access filter")
        try expect(workspace.selectedCaptureID == old.id, "Arrival and filtering preserve the selected item")

        let reopened = WorkspaceStore(root: store.root)
        try expect(reopened.mode == .clipboard && reopened.selectedProject == "Client A" && reopened.selectedCaptureID == old.id
            && reopened.snippetsOnly && reopened.snippetName(for: old.id) == "Standard response"
            && reopened.shelfCaptureIDs == [old.id, recent.id] && reopened.processedInboxIDs == [old.id]
            && reopened.scratchpad(project: "Client A") == "Unsaved commitment", "Restart restores all workspace context and saved material")
        reopened.selectedProject = "Client B"; reopened.selectedCaptureID = other.id
        reopened.selectedProject = "Client A"
        try expect(reopened.selectedCaptureID == old.id, "Switching clients restores that project's own selection")
        let projectReload = WorkspaceStore(root: store.root)
        projectReload.selectedProject = "Client B"
        try expect(projectReload.selectedCaptureID == other.id, "Every project's selection survives restart")
        try reopened.setOnShelf([old.id], included: false)
        try expect(store.captures.contains { $0.id == old.id } && old.originalText == "A reusable reply",
            "Removing a shelf reference keeps its source capture intact")
        reopened.mode = .shelf
        try store.moveToTrash(recent)
        try expect(WorkspaceQuery.items(store.captures, workspace: reopened, project: nil, filter: .all, query: "").isEmpty,
            "Trashed captures cannot reappear through stale shelf IDs")
        let multilingual = String(repeating: "שלום — client notes / 日本語\n", count: 2000)
        try reopened.setScratchpad(text: multilingual, project: "Long notes")
        try expect(WorkspaceStore(root: store.root).scratchpad(project: "Long notes") == multilingual,
            "Long mixed-language scratchpads survive byte-exactly")

        let pasteboard = NSPasteboard(name: .init("DaBinWorkspaceTests.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        try WorkspaceClipboard.copyPlainText(old, to: pasteboard)
        let writtenTypes = pasteboard.types ?? []
        // AppKit publishes the legacy NSStringPboardType alias alongside the
        // modern plain-text UTI. DaBin also marks its own Copy actions so
        // Auto Capture cannot record them again; that marker carries no text.
        try expect(writtenTypes.contains(.string) && writtenTypes.contains(AppClipboard.originType)
            && writtenTypes.allSatisfy {
            $0 == AppClipboard.originType || $0.rawValue == "NSStringPboardType"
                || UTType($0.rawValue)?.conforms(to: .plainText) == true
        } && !writtenTypes.contains(.html) && !writtenTypes.contains(.rtf) && !writtenTypes.contains(.rtfd)
            && pasteboard.string(forType: .string) == old.originalText,
            "Copy as plain text preserves exact text with only plain-text representations and DaBin-origin metadata")
        let source = root.appendingPathComponent("Client brief cafe\u{301} שלום العربية 日本語 🧪.txt")
        try Data("Client file bytes".utf8).write(to: source)
        let file = try await store.importFile(source)
        let managedFile = store.managedURL(for: file)!
        try ZIPPortabilityFixture.seedPrivateMetadata(managedFile)
        try expect(!ZIPPortabilityFixture.hasNoPrivateMetadata(managedFile),
                   "The export fixture contains private extended attributes and resource-fork data")
        try files.removeItem(at: source)
        try WorkspaceClipboard.copyManagedPath(file, store: store, to: pasteboard)
        try expect(pasteboard.string(forType: .string) == store.managedURL(for: file)?.path
            && pasteboard.string(forType: .string) != source.path, "Copy path uses the readable managed copy after external source disappears")
        let duplicate = try store.capture(text: "A reusable reply")[0]
        let entries = try ShelfExport.entries(for: [old, duplicate, file], store: store)
        try expect(Set(entries.map { $0.name.lowercased() }).count == entries.count,
            "Collection export disambiguates equal filenames")
        let destination = root.appendingPathComponent("Collection.zip")
        let interrupted = root.appendingPathComponent("Interrupted.zip")
        let siblingsBeforeExport = Set(try files.contentsOfDirectory(atPath: root.path))
        do {
            try ShelfExport.write(entries, to: interrupted, checkpoint: { _ in
                let added = Set(try files.contentsOfDirectory(atPath: root.path))
                    .subtracting(siblingsBeforeExport)
                try expect(added.isEmpty || added == Set([interrupted.lastPathComponent]),
                    "ZIP staging creates at most Foundation's empty selected-file placeholder")
                throw CaptureStoreError.injectedInterruption
            })
            try expect(false, "Interrupted ZIP publication must fail")
        } catch CaptureStoreError.injectedInterruption { }
        try expect(!files.fileExists(atPath: interrupted.path)
            && !(try files.contentsOfDirectory(atPath: root.path)).contains { $0.hasPrefix(".DaBin-Collection-") },
            "Interrupted ZIP publication leaves no partial destination or staging directory")
        try await Task.detached { try ShelfExport.write(entries, to: destination) }.value
        let expectedZIPNames = Set(["DaBin collection/"] + entries.map { "DaBin collection/" + $0.name })
        checks += try ZIPPortabilityFixture.verify(destination, expectedNames: expectedZIPNames)
        let expectedZIPPayloads = try Dictionary(uniqueKeysWithValues: entries.map { entry in
            ("DaBin collection/" + entry.name,
             try entry.source.map { try Data(contentsOf: $0) } ?? Data((entry.text ?? "").utf8))
        })
        try ZIPPortabilityFixture.retain(destination, label: "shelf", names: expectedZIPNames, payloads: expectedZIPPayloads)
        let output = root.appendingPathComponent("unpacked")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", destination.path, output.path]
        try unzip.run(); unzip.waitUntilExit()
        try expect(unzip.terminationStatus == 0, "Export produces a standard macOS-readable ZIP")
        let unpacked = output.appendingPathComponent("DaBin collection")
        for entry in entries {
            let expected = try entry.source.map { try Data(contentsOf: $0) } ?? Data((entry.text ?? "").utf8)
            try expect(try Data(contentsOf: unpacked.appendingPathComponent(entry.name)) == expected,
                "ZIP entry retains exact original or UTF-8 text bytes")
            try expect(ZIPPortabilityFixture.hasNoPrivateMetadata(unpacked.appendingPathComponent(entry.name)),
                       "Extracted Shelf files contain no private xattrs or resource forks")
        }
        let before = try Data(contentsOf: destination)
        do { try ShelfExport.write(entries, to: destination); try expect(false, "Existing ZIP must not be silently replaced") }
        catch ShelfExportError.existingDestination { }
        try expect(try Data(contentsOf: destination) == before, "A refused replacement keeps the prior ZIP unchanged")
        let racingDestination = root.appendingPathComponent("Created by another app.zip")
        let racingContent = Data("Preserve the file created while export was running".utf8)
        do {
            try ShelfExport.write(entries, to: racingDestination, checkpoint: { _ in
                // Foundation may hold a zero-byte placeholder at the selected
                // URL. A separate atomic writer can still replace that identity.
                try racingContent.write(to: racingDestination, options: .atomic)
            })
            try expect(false, "ZIP publication must refuse a concurrently created destination")
        } catch ShelfExportError.existingDestination { }
        try expect(try Data(contentsOf: racingDestination) == racingContent,
            "ZIP publication leaves a concurrently created destination unchanged")

        let shelfParent = try store.createTask(text: "Shelf attachment parent", projectName: "Attachment project")
        let shelfChild = try store.capture(text: "Explicit shelf attachment")[0]
        try store.setOrganization(shelfChild, pinned: false, projectName: "Former attachment project")
        try store.attachCapture(shelfChild, to: shelfParent)
        let unselectedChild = try store.capture(text: "Attachment outside the shelf")[0]
        try store.attachCapture(unselectedChild, to: shelfParent)
        try reopened.setOnShelf([shelfChild.id], included: true)
        reopened.mode = .shelf
        func visibleShelf(_ project: String? = nil, query: String = "") -> [Capture] {
            WorkspaceQuery.items(store.captures, workspace: reopened, project: project, filter: .all, query: query)
        }
        let selectedShelf = WorkspaceQuery.shelfItems(store.captures, workspace: reopened, project: "Attachment project")
        try expect(visibleShelf("Attachment project").map(\.id) == [shelfChild.id]
            && selectedShelf.map(\.id) == [shelfChild.id],
            "Shelf and ZIP selection include explicitly shelved attachments under the parent project")
        try expect(!visibleShelf().contains { $0.id == unselectedChild.id },
            "Shelving one attachment does not include its parent or other attachments")
        try expect(visibleShelf("Former attachment project").isEmpty
            && visibleShelf(query: "Attachment project").map(\.id) == [shelfChild.id]
            && visibleShelf(query: "Former").isEmpty,
            "Shelf filters and search use the parent project instead of the child's former project")
        let childEntries = try ShelfExport.entries(for: selectedShelf, store: store)
        try expect(childEntries.count == 1 && childEntries[0].text == shelfChild.originalText,
            "Shelf ZIP entries include the same attachment and preserve its original content")
        try store.setOrganization(shelfParent, pinned: false, projectName: nil)
        reopened.explorerUnfiledOnly = true
        try expect(visibleShelf().contains { $0.id == shelfChild.id }
            && WorkspaceQuery.shelfItems(store.captures, workspace: reopened, project: nil).contains { $0.id == shelfChild.id },
            "An unfiled parent's shelved attachment remains visible and exportable as unfiled")
        try store.setOrganization(shelfParent, pinned: false, projectName: "Another attachment project")
        try expect(!visibleShelf().contains { $0.id == shelfChild.id }
            && visibleShelf("Another attachment project").map(\.id) == [shelfChild.id],
            "Changing the parent project moves shelf scope without copying or detaching the attachment")
        reopened.explorerUnfiledOnly = false
        reopened.mode = .clipboard
        try expect(!WorkspaceQuery.items(store.captures, workspace: reopened, project: nil, filter: .all, query: "").contains { $0.id == shelfChild.id },
            "Explicit attachment shelf membership does not change clipboard filtering")
        reopened.mode = .shelf
        try reopened.setOnShelf([shelfChild.id], included: false)
        try expect(!visibleShelf().contains { $0.id == shelfChild.id }
            && shelfChild.parentTaskID == shelfParent.id && store.captures.contains { $0.id == shelfChild.id },
            "Removing a shelved attachment keeps its parent relationship and original capture")
        try reopened.setOnShelf([shelfChild.id], included: true)
        try store.moveToTrash(shelfChild)
        try expect(!visibleShelf().contains { $0.id == shelfChild.id }
            && !WorkspaceQuery.shelfItems(store.captures + store.trashedCaptures, workspace: reopened, project: nil).contains { $0.id == shelfChild.id },
            "Stale shelf membership never displays or exports a trashed attachment")

        let badRoot = root.appendingPathComponent("bad")
        try files.createDirectory(at: badRoot, withIntermediateDirectories: true)
        let badURL = badRoot.appendingPathComponent(WorkspaceStore.filename)
        let bad = Data("not json".utf8)
        try bad.write(to: badURL)
        let broken = WorkspaceStore(root: badRoot)
        do { try broken.setSnippetName("Do not overwrite", for: old.id); try expect(false, "Unreadable workspace must be protected") }
        catch WorkspaceError.invalidArchive { }
        try expect(broken.error != nil && (try Data(contentsOf: badURL)) == bad, "Corrupted workspace remains preserved for recovery")
        try files.removeItem(at: badURL)
        let external = root.appendingPathComponent("untouched.json")
        try files.createSymbolicLink(at: badURL, withDestinationURL: external)
        do { try WorkspaceStore.writeSnapshot(WorkspaceSnapshot(), at: badRoot); try expect(false, "Dangling link must be rejected") }
        catch WorkspaceError.invalidArchive { }
        try expect(!files.fileExists(atPath: external.path), "A workspace symlink cannot create an external file")
        print("PASS: \(checks) workspace, clipboard, scratchpad, collection and ZIP checks")
    }
}
