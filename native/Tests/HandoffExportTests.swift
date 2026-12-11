import Foundation

@main @MainActor
struct HandoffExportTests {
    private static var checks = 0
    private static func expect(_ result: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try result() else { throw NSError(domain: "HandoffExportTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func unpack(_ zip: URL) throws -> URL {
        let target = zip.deletingPathExtension()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, target.path]
        try process.run()
        process.waitUntilExit()
        try expect(process.terminationStatus == 0, "ZIP opens using the system reader")
        return target.appendingPathComponent("DaBin collection")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-HandoffTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("Archive"))
        let workspace = WorkspaceStore(root: store.root)
        let monday = Data("Approved Monday proposal, budget 1200".utf8)
        let tuesday = Data("Tuesday replacement, budget 1600".utf8)
        let thread = UUID().uuidString.lowercased()
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: root.path,
            threadID: thread, threadTitle: "Proposal", parentThreadID: nil, turnID: "monday",
            occurredAt: Date(), prompt: "Keep the budget at 1200 and use the short proposal.",
            outputs: [.init(id: "proposal", path: "proposal.txt", operation: "created", content: monday)])
        let approved = try await store.importAIWork(receipt, projectName: "Client A")[0]
        try store.setAIApproval(AIWorkApproval(reason: "Client signed off"), for: approved, replacing: nil)
        let source = root.appendingPathComponent("proposal.txt")
        try tuesday.write(to: source)
        let reviewed = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: approved, store: store)])
        try expect(reviewed.items.count == 1 && reviewed.defaultSelection == [approved.id], "Only the chosen version is selected")
        try expect(reviewed.items[0].candidate.approval != nil && reviewed.items[0].problem == nil,
                   "Approval and verified saved-copy availability are independent review facts")
        try expect(!reviewed.summary(selected: reviewed.defaultSelection, includeApproval: false).contains("Approved "),
                   "Turning off approval removes its date from the copied review summary")
        try expect(reviewed.entries(selected: reviewed.defaultSelection, brief: "Brief", includeApproval: false)
                   .first?.text?.contains("Approved ") == false, "Export honors the approval privacy toggle")
        let filesOnly = reviewed.entries(selected: reviewed.defaultSelection, brief: "Private brief", includeBrief: false)
        try expect(filesOnly.count == 1 && filesOnly[0].name == "proposal.txt",
                   "Excluding the brief removes Handoff.txt from the ZIP")
        let filesOnlyZIP = root.appendingPathComponent("Files only.zip")
        try ShelfExport.write(filesOnly, to: filesOnlyZIP)
        let filesOnlyFolder = try unpack(filesOnlyZIP)
        try expect(!FileManager.default.fileExists(atPath: filesOnlyFolder.appendingPathComponent("Handoff.txt").path) &&
                   (try Data(contentsOf: filesOnlyFolder.appendingPathComponent("proposal.txt"))) == monday,
                   "The actual ZIP includes the selected copy and no brief")
        let reviewedScope = HandoffBriefScope(selected: reviewed.defaultSelection, includeApproval: true)
        let revisionSources = reviewed.assistanceSources(scope: reviewedScope, constraints: "Budget cap", nextAction: "Send Monday proof")
        try expect(revisionSources.map(\.id) == [approved.id] && revisionSources.first?.title == "proposal.txt",
                   "A handoff model source identifies the chosen retained revision")
        try expect(revisionSources.first?.text.contains(receipt.prompt) == true &&
                   revisionSources.first?.text.contains("Budget cap") == true &&
                   revisionSources.first?.text.contains("Send Monday proof") == true,
                   "The selected producing prompt, user constraints and next action reach the local draft")
        try expect(revisionSources.first?.text.contains("Approved Monday proposal") == true &&
                   revisionSources.first?.text.contains("Tuesday replacement") == false,
                   "The local draft reads text only from the frozen reviewed copy")
        try expect(reviewed.summary(selected: reviewed.defaultSelection).contains(receipt.prompt),
                   "The reviewed handoff identifies the producing prompt for the selected file")
        let withUserBrief = reviewed.assistanceSources(scope: reviewedScope, constraints: "", nextAction: "",
                                                       existingBrief: "Use the existing design system")
        try expect(withUserBrief.first?.text.contains("Use the existing design system") == true,
                   "An existing user brief reaches the local draft")
        let outside = root.appendingPathComponent("proposal.txt")
        try monday.write(to: outside)
        let extra = try HandoffExportPlan.prepare([HandoffExportCandidate(fileURL: outside)], reserving: ["proposal.txt"])
        try expect(extra.items.first?.entry?.name == "proposal (2).txt" && extra.defaultSelection.count == 1,
                   "A file selected from the Mac receives a unique archive name")
        try tuesday.write(to: outside)
        guard let extraCopy = extra.items.first?.entry?.source else { throw NSError(domain: "HandoffExportTests", code: 2) }
        try expect(try Data(contentsOf: extraCopy) == monday,
                   "The added file keeps the bytes reviewed even if its source changes")
        let privateScope = HandoffBriefScope(selected: reviewed.defaultSelection, includeApproval: false)
        try expect(reviewed.assistanceSources(scope: privateScope, constraints: "", nextAction: "")
                    .first?.text.contains(reviewed.items[0].candidate.approval ?? "missing approval") == false,
                   "Approval toggle is honored in model input")
        let savedURL = try require(store.managedURL(for: approved))
        let expectedSaved = try OriginalFileStorage.verify(savedURL)
        let downloaded = root.appendingPathComponent("Downloaded proposal.txt")
        try AIWorkDownloadSource.saved(savedURL, expected: expectedSaved)
            .writeCopy(filename: "proposal.txt", to: downloaded)
        try expect(try Data(contentsOf: downloaded) == monday,
                   "Download publishes the verified saved version to a previously empty destination")
        do {
            try AIWorkDownloadSource.saved(savedURL, expected: expectedSaved)
                .writeCopy(filename: "proposal.txt", to: downloaded)
            try expect(false, "A second download cannot replace an existing user file")
        } catch AIWorkDownloadError.fileAlreadyExists { }
        try expect(try Data(contentsOf: downloaded) == monday,
                   "A download collision leaves the first file intact")
        try tuesday.write(to: savedURL)
        let changedDownload = root.appendingPathComponent("Changed download.txt")
        do {
            try AIWorkDownloadSource.saved(savedURL, expected: expectedSaved)
                .writeCopy(filename: "proposal.txt", to: changedDownload)
            try expect(false, "A changed saved original cannot be downloaded as the approved version")
        } catch AIWorkDownloadError.unavailableSavedFile { }
        try expect(!FileManager.default.fileExists(atPath: changedDownload.path),
                   "A failed verified download removes its empty destination placeholder")
        let zip = root.appendingPathComponent("Approved.zip")
        try ShelfExport.write(reviewed.entries(selected: reviewed.defaultSelection, brief: "Use the approved proposal."), to: zip)
        let out = try unpack(zip)
        try expect(try Data(contentsOf: out.appendingPathComponent("proposal.txt")) == monday,
                   "Review exports Monday's exact bytes even after workspace and archive paths change")
        try expect(try String(contentsOf: out.appendingPathComponent("Handoff.txt"), encoding: .utf8).contains("Saved copy SHA-256:"),
                   "The handoff identifies the saved bytes included with its approval")
        let corrupt = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: approved, store: store)])
        try expect(corrupt.items[0].problem != nil && corrupt.defaultSelection.isEmpty,
                   "A corrupt saved copy is shown as unavailable and never replaced with current source bytes")
        try FileManager.default.removeItem(at: savedURL)
        let missing = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: approved, store: store)])
        try expect(missing.items[0].problem != nil && missing.items[0].candidate.approval != nil,
                   "Missing original retains approval but cannot be selected for file export")

        let referenceReceipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: root.path,
            threadID: thread, threadTitle: "Proposal", parentThreadID: nil, turnID: "reference",
            occurredAt: Date(), prompt: "Use the old proposal.",
            outputs: [.init(id: "ref", path: "proposal.txt", operation: "referenced", content: nil)])
        let reference = try await store.importAIWork(referenceReceipt, projectName: "Client A")[0]
        try store.setAIApproval(AIWorkApproval(), for: reference, replacing: nil)
        let referencePlan = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: reference, store: store)])
        try expect(referencePlan.items[0].entry == nil && referencePlan.items[0].problem?.contains("not retained") == true,
                   "Approval of a reference cannot silently imply an exact retained copy")

        let visible = try store.capture(text: "Visible Client A", receipt: .automatic(.automaticClipboard,
            sourceApplicationName: "Mail", sourceApplicationBundleIdentifier: "com.apple.mail"))[0]
        let hidden = try store.capture(text: "Confidential Client B", receipt: .automatic(.automaticClipboard,
            sourceApplicationName: "Safari", sourceApplicationBundleIdentifier: "com.apple.Safari"))[0]
        try store.setOrganization(visible, pinned: false, projectName: "Client A")
        try store.setOrganization(hidden, pinned: false, projectName: "Client B")
        let visibleCandidate = HandoffExportCandidate(capture: visible, store: store)
        let mixedReview = HandoffExportPlan(items: try HandoffExportPlan.prepare([visibleCandidate]).items + missing.items)
        let mixedSelection: Set<UUID> = [visible.id, approved.id]
        let outgoing = mixedReview.entries(selected: mixedSelection, brief: "Share visible notes")
        let preview = mixedReview.reviewedBrief("Share visible notes", selected: mixedSelection, includeApproval: true)
        try expect(mixedReview.items.last?.problem != nil && outgoing.count == 2 && outgoing.first?.text == preview
                   && preview.contains("Visible Client A") && !preview.contains("proposal.txt") && !preview.contains("Approved "),
                   "An unavailable file stays visible in review and its title, approval and path are excluded from the outgoing brief")
        let cancelledReview = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await HandoffExportPlan.prepareForReview([visibleCandidate])
        }
        do {
            _ = try await cancelledReview.value
            try expect(false, "A cancelled review must not publish a file list")
        } catch is CancellationError { }
        try workspace.setOnShelf([visible.id, hidden.id], included: true)
        workspace.mode = .shelf
        workspace.sourceApplication = "Mail"
        let shown = WorkspaceQuery.items(store.captures, workspace: workspace, project: nil, filter: .all, query: "")
        try expect(shown.map(\.id) == [visible.id], "Source filter shows only Client A while both clients remain on the Shelf")
        let shelf = try HandoffExportPlan.prepare(shown.map { HandoffExportCandidate(capture: $0, store: store) })
        workspace.sourceApplication = nil
        let late = try store.capture(text: "Late arrival") [0]
        try workspace.setOnShelf([late.id], included: true)
        let filteredSources = shelf.assistanceSources(scope: .init(selected: [visible.id, hidden.id, late.id], includeApproval: true),
                                                     constraints: "", nextAction: "")
        try expect(filteredSources.map(\.id) == [visible.id] && filteredSources.first?.text.contains("Visible Client A") == true,
                   "A changed filter and extra IDs cannot leak hidden or later arrivals into the model request")
        let shelfZIP = root.appendingPathComponent("Filtered.zip")
        try ShelfExport.write(shelf.entries(selected: shelf.defaultSelection, brief: "Shown Shelf items"), to: shelfZIP)
        let shelfOut = try unpack(shelfZIP)
        let names = try FileManager.default.contentsOfDirectory(atPath: shelfOut.path)
        try expect(names.count == 2, "ZIP contains one shown item plus the reviewed handoff")
        let combined = try names.map { try String(contentsOf: shelfOut.appendingPathComponent($0), encoding: .utf8) }.joined()
        try expect(combined.contains("Visible Client A") && !combined.contains("Confidential Client B") && !combined.contains("Late arrival"),
                   "Hidden client material and arrivals after review never enter the ZIP or brief")
        workspace.sourceApplication = "No matches"
        let empty = WorkspaceQuery.items(store.captures, workspace: workspace, project: nil, filter: .all, query: "")
        try expect(empty.isEmpty, "Zero visible Shelf items cannot fall back to all shelf items")

        let input = HandoffExportCandidate(capture: hidden, store: store, selected: false)
        let selection = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: visible, store: store), input,
                                                       HandoffExportCandidate(missingID: UUID())])
        try expect(selection.defaultSelection == [visible.id], "Linked inputs require explicit file selection")
        try expect(selection.items.last?.entry == nil && selection.items.last?.problem != nil, "Missing linked input appears before export")
        try expect(selection.entries(selected: [visible.id], brief: "Brief").count == 2, "Unchecked inputs are absent from export payload")
        try expect(!selection.summary(selected: [visible.id]).contains("Confidential Client B"),
                   "Unchecked linked client names stay out of the exported brief and manifest")
        let checked = HandoffBriefScope(selected: [visible.id], includeApproval: true)
        try expect(selection.assistanceSources(scope: checked, constraints: "", nextAction: "").map(\.id) == [visible.id],
                   "An unchecked input is excluded from the handoff draft even when it belongs to the review")
        try expect(missing.assistanceSources(scope: .init(selected: [approved.id], includeApproval: true),
                                            constraints: "", nextAction: "").isEmpty &&
                   corrupt.assistanceSources(scope: reviewedScope, constraints: "", nextAction: "").isEmpty,
                   "Even invalid selections cannot supply unavailable or corrupted copies to the model")
        var scopedBriefs = HandoffScopedBriefs()
        scopedBriefs[checked] = "Approved client A"
        let otherScope = HandoffBriefScope(selected: [hidden.id], includeApproval: true)
        try expect(scopedBriefs[otherScope] == nil && scopedBriefs[.init(selected: [visible.id], includeApproval: false)] == nil,
                   "Changing membership or approval settings cannot reuse a stale generated brief")
        scopedBriefs[checked] = ""
        try expect(scopedBriefs[checked] == "", "An intentionally empty edited draft survives changing the selection")
        let duplicate = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: visible, store: store),
                                                       HandoffExportCandidate(capture: visible, store: store)])
        try expect(Set(duplicate.items.compactMap { $0.entry?.name }).count == 2, "Collision naming preserves both reviewed payloads")

        // A valid native filename may exceed the archive's conservative stem
        // limit. Export must retain its type so the reviewed copy still opens.
        let longName = String(repeating: "é", count: 110) + ".pdf"
        let longFirst = try await store.importData(Data("First PDF bytes".utf8), filename: longName)
        let longSecond = try await store.importData(Data("Second PDF bytes".utf8), filename: longName)
        let longText = try store.capture(text: String(repeating: "🧪", count: 70))[0]
        let longCaptures = [longFirst, longSecond, longText]
        let longReview = try HandoffExportPlan.prepare(longCaptures.map { HandoffExportCandidate(capture: $0, store: store) })
        let longEntries = longReview.items.compactMap(\.entry)
        try expect(longEntries.count == 3 && longEntries[0].name.hasSuffix(".pdf")
                   && longEntries[1].name.hasSuffix(" (2).pdf") && longEntries[2].name.hasSuffix(".txt"),
                   "Handoff review preserves file extensions for long Unicode filenames and text titles")
        let directEntries = try ShelfExport.entries(for: longCaptures, store: store)
        try expect(directEntries.map(\.name) == longEntries.map(\.name),
                   "Direct Shelf export uses the same safe names as reviewed export")
        try expect(ShelfExport.safeFilename("proposal.final.pdf") == "proposal.final.pdf"
                   && ShelfExport.safeFilename("archive.tar.gz") == "archive.tar.gz"
                   && ShelfExport.safeFilename(".draft.txt") == "draft.txt",
                   "Ordinary multi-dot names and the existing hidden-name sanitization remain stable")
        let unsafeNames = ["", ".", "..", "../../outside.pdf", "folder\\outside.pdf", "name:\u{0}.txt",
                           String(repeating: "🧪", count: 100) + "." + String(repeating: "é", count: 100)]
        try expect(unsafeNames.map(ShelfExport.safeFilename).allSatisfy { name in
            !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
                && !name.contains("/") && !name.contains("\\") && !name.contains(":")
                && name.rangeOfCharacter(from: .controlCharacters) == nil
        }, "Export naming bounds both long components and never restores paths or control characters")
        let longZIP = root.appendingPathComponent("Long-names.zip")
        try ShelfExport.write(longReview.entries(selected: longReview.defaultSelection, brief: "Long names"), to: longZIP)
        let longOut = try unpack(longZIP)
        try expect(try Data(contentsOf: longOut.appendingPathComponent(longEntries[0].name)) == Data("First PDF bytes".utf8)
                   && Data(contentsOf: longOut.appendingPathComponent(longEntries[1].name)) == Data("Second PDF bytes".utf8),
                   "Long filename collision handling retains both distinct file payloads in the ZIP")
        if let snapshot = reviewed.items[0].snapshot {
            try tuesday.write(to: snapshot.url)
            let destination = root.appendingPathComponent("Changed.zip")
            do {
                try ShelfExport.write(reviewed.entries(selected: reviewed.defaultSelection, brief: "Brief"), to: destination)
                try expect(false, "Tampered review snapshot must fail")
            } catch ShelfExportError.changedOriginal { }
            try expect(!FileManager.default.fileExists(atPath: destination.path), "Failed verification publishes no ZIP")
        }
        print("PASS HandoffExportTests \(checks) checks")
    }

    private static func require(_ url: URL?) throws -> URL {
        guard let url else { throw CaptureStoreError.invalidManagedPath }
        return url
    }
}
