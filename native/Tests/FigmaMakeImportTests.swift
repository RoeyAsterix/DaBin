import Foundation

@main @MainActor
struct FigmaMakeImportTests {
    struct Failure: Error, CustomStringConvertible { let description: String }
    private static var checks = 0
    private static func expect(_ passed: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !passed() { throw Failure(description: message) }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-FigmaMake-Test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = "https://www.figma.com/make/A1b2C3/Atlas-Flight-Planner?node-id=4-7&t=secret"
        let editor = FigmaMakeImport.editorFile(url)
        try expect(editor?.key == "A1b2C3" && editor?.title == "Atlas Flight Planner", "file key and human-readable title")
        try expect(editor?.url.absoluteString == "https://www.figma.com/make/A1b2C3", "canonical link discards query and slug")
        try expect(editor?.locationURL.absoluteString == "https://www.figma.com/make/A1b2C3?node-id=4-7",
                   "retain the selected location without a sharing token")
        let pinned = FigmaMakeImport.editorFile(url + "&version-id=457829315#discard")
        try expect(pinned?.locationURL.absoluteString == "https://www.figma.com/make/A1b2C3?node-id=4-7&version-id=457829315",
                   "retain a supplied version and node together")
        let ambiguous = FigmaMakeImport.editorFile(url + "&node-id=8-1&version-id=private&redirect=https%3A%2F%2Fexample.com")
        try expect(ambiguous?.locationURL == editor?.url, "ignore conflicting coordinates and unrelated query parameters")
        try expect(FigmaMakeImport.editorFile("https://figma.com/make/A1b2C3/")?.key == editor?.key, "accept editor links without a title")
        for other in ["http://www.figma.com/make/Abc", "https://www.figma.com/design/Abc",
                      "https://www.figma.com.example.org/make/Abc", "https://www.figma.com@private.example/make/abc",
                      "https://me@www.figma.com/make/abc", "https://www.figma.com:123/make/abc",
                      "https://figma.site/make/abc", "file:///make/abc", "https://figma.com/make/",
                      "https://www.figma.com/make/ab%2Fcd", "https://www.figma.com/make/abc/title/deeper"] {
            try expect(FigmaMakeImport.editorFile(other) == nil, "reject non-editor URLs and noncanonical keys")
        }

        let firstTime = Date(timeIntervalSince1970: 1_796_000_000)
        var draft = FigmaMakeImport(link: url, occurredAt: firstTime)
        let sourceOnly = try draft.receipt()
        try expect(sourceOnly.outputs.isEmpty && sourceOnly.assistantReply == nil && sourceOnly.prompt == editor?.url.absoluteString,
                   "file-only link preserves the source URL without a synthetic chat")
        try expect(sourceOnly.threadID == editor?.key && sourceOnly.threadTitle == editor?.title && sourceOnly.occurredAt == firstTime,
                   "source identity, imported time and default title")
        var oldReceipt = sourceOnly
        oldReceipt.figmaEditorLocation = nil
        try expect(oldReceipt.provenance(for: nil).figmaDeliverableURL == editor?.url, "existing receipts reopen the original Make file by key")
        for forged in ["https://www.figma.com/make/AnotherFile?node-id=7-1","https://other.example/make/A1b2C3",
                       "https://www.figma.com/make/A1b2C3?t=secret"] {
            var invalid = sourceOnly
            invalid.figmaEditorLocation = forged
            try expect((try? invalid.validate()) == nil && invalid.provenance(for: nil).figmaDeliverableURL != URL(string: forged),
                       "reject untrusted or mismatched destinations")
        }
        var multiline = draft
        multiline.prompt = "  Keep this code indented.\n    let count = 2\n"
        multiline.reply = "  Use the revised snippet.\n"
        let formatted = try multiline.receipt()
        try expect(formatted.prompt == multiline.prompt && formatted.assistantReply == multiline.reply, "preserve pasted formatting")
        let export = root.appendingPathComponent("Atlas.svg")
        let v1 = Data("<svg><title>Atlas day</title></svg>".utf8)
        let v2 = Data("<svg><title>Atlas night</title></svg>".utf8)
        try v1.write(to: export)
        draft.title = "Atlas planner"
        draft.prompt = "Build the travel card in daylight."
        draft.reply = "Here is the first card."
        draft.mcpServerNames = "maps, calendar, maps"
        draft.file = export
        let receipt = try draft.receipt()
        try expect(Set(receipt.mcpServers ?? []) == ["maps", "calendar"], "explicit server names are trimmed and deduplicated")
        var invalidServers = draft
        invalidServers.mcpServerNames = "https://example.org/token"
        try expect((try? invalidServers.receipt()) == nil, "reject a pasted URL in the server names field")
        let store = try CaptureStore(root: root.appendingPathComponent("DaBin"))
        defer { store.cancelArchiveRepair() }
        let links = try await store.importAIWork(sourceOnly, projectName: "References")
        guard let link = links.first, let canonical = editor?.locationURL.absoluteString else {
            throw Failure(description: "missing Figma editor link")
        }
        try expect(CaptureFilter.links.includes(link) && ProjectWorkspaceFilter.links.includes(.capture(link))
                   && link.originalURL == canonical && link.sourceURL == canonical && !link.permitsWebsitePreview,
                   "a saved Figma link appears in both Links filters with its canonical offline receipt")
        let snapshot = try JSONEncoder().encode(CaptureSnapshot(link))
        guard var legacy = try JSONSerialization.jsonObject(with: snapshot) as? [String: Any] else {
            throw Failure(description: "could not represent legacy Figma link")
        }
        legacy["kindRaw"] = CaptureKind.text.rawValue
        legacy.removeValue(forKey: "originalURL")
        legacy.removeValue(forKey: "sourceURL")
        let oldLink = Capture(snapshot: try JSONDecoder().decode(CaptureSnapshot.self, from: JSONSerialization.data(withJSONObject: legacy)))
        try expect(oldLink.kind == .link && oldLink.originalURL == canonical && oldLink.id == link.id
                   && oldLink.capturedAt == firstTime, "existing link-only cards restore as links with their original identity and date")
        let first = try await store.importAIWork(receipt, projectName: "Atlas")
        try expect(first.count == 1 && first[0].projectName == "Atlas", "one item for an exchange with a file")
        guard let item = first.first, let path = store.managedURL(for: item) else { throw Failure(description: "missing saved export") }
        try expect(try Data(contentsOf: path) == v1 && item.aiWork?.assistantReply == draft.reply, "exact user-selected export and reply")
        try expect(AIWorkDownloadAvailability(capture: item) == .saved, "Figma retained exports expose the saved-file download action")
        guard let expected = AIWorkFileRetention(capture: item).expectedVerification else { throw Failure(description: "missing download verification") }
        let downloaded = root.appendingPathComponent("Downloaded-Atlas.svg")
        try AIWorkDownloadSource.saved(path, expected: expected).writeCopy(filename: "Atlas.svg", to: downloaded)
        try expect(try Data(contentsOf: downloaded) == v1, "Figma download exports the exact retained bytes")
        try expect(item.aiWork?.threadTitle == "Atlas planner" && item.aiWork?.operation == "saved", "manual export provenance")
        try expect(item.aiWork?.figmaDeliverableURL == editor?.locationURL && item.aiWork?.prompt == draft.prompt,
                   "prompt-and-file captures also retain the actual Make location")
        let legacyStore = try CaptureStore(root: root.appendingPathComponent("Legacy"))
        defer { legacyStore.cancelArchiveRepair() }
        let legacyLink = try await legacyStore.importAIWork(oldReceipt, projectName: "First")
        try expect(legacyLink.first?.originalTextContains("node-id") == false, "the original base link has no node")
        let enriched = try await legacyStore.importAIWork(sourceOnly, projectName: "Second")
        let legacyID = oldReceipt.provenance(for: nil).captureID
        try expect(enriched.isEmpty && legacyLink.first?.id == legacyID && legacyLink.first?.projectName == "First"
                   && legacyLink.first?.aiWork?.figmaDeliverableURL == editor?.locationURL
                   && legacyLink.first?.originalTextContains("node-id") == true
                   && legacyLink.first?.sourceURL == canonical && legacyLink.first?.originalText == canonical,
                   "reimport enriches the original card without duplicating or refiling")
        let persisted = try CaptureRepository(root: legacyStore.root).load(ids: [legacyID])[legacyID]
        try expect(persisted?.originalURL == canonical && persisted?.sourceURL == canonical && persisted?.originalText == canonical,
                   "generic URL and text representations are committed with the source metadata")
        let reopened = try CaptureStore(root: legacyStore.root, repairArchiveOnOpen: false)
        defer { reopened.cancelArchiveRepair() }
        try expect(reopened.captures.first?.id == legacyID && reopened.captures.first?.aiWork?.figmaDeliverableURL == editor?.locationURL,
                   "source location survives an archive reopen")
        let secondLocation = try FigmaMakeImport(link: "https://figma.com/make/A1b2C3?node-id=8-2",
                                                  occurredAt: firstTime).receipt()
        let sameNodePinned = try FigmaMakeImport(link: url + "&version-id=52", occurredAt: firstTime).receipt()
        let otherNode = try await reopened.importAIWork(secondLocation, projectName: "Second node")
        let otherVersion = try await reopened.importAIWork(sameNodePinned, projectName: "Pinned version")
        guard let secondCard = otherNode.first, let pinnedCard = otherVersion.first,
              let baseCard = reopened.currentCapture(id: legacyID) else { throw Failure(description: "missing distinct targets") }
        let clipboard = CaptureClipboardService(writer: { _ in true })
        try expect(try clipboard.payload(for: [baseCard], managedURL: { _ in nil }).items == [.webURL(canonical)],
                   "Copy Original uses the confirmed target after reopen")
        let linkDoc = try ProjectWorkspaceExport.document(project: "First", captures: [baseCard], store: reopened)
        try expect(AIWorkFileRetention(capture: baseCard) == .notAFile,
                   "A saved Figma editor link is not a missing historical file")
        let linkReview = try await ProjectWorkspaceExport.prepareForReview(linkDoc)
        try expect(linkReview.isReady && linkReview.rows[0].detail == "Saved text"
                   && !linkDoc.summary.contains("historical file is not included"),
                   "Project export reviews the exact saved link without inventing a missing file")
        let linkCandidate = HandoffExportCandidate(capture: baseCard, store: reopened)
        let linkPlan = try HandoffExportPlan.prepare([linkCandidate])
        try expect(linkPlan.defaultSelection == [baseCard.id] && linkPlan.items[0].entry?.text == canonical
                   && linkPlan.items[0].entry?.source == nil && linkPlan.items[0].problem == nil,
                   "Handoff exports the saved Figma target as text, without fetching or substituting its live document")
        let linkShelf = try ShelfExport.entries(for: [baseCard], store: reopened)
        try expect(linkShelf.count == 1 && linkShelf[0].text == canonical && linkShelf[0].source == nil,
                   "Shelf export preserves the same canonical saved Figma target")
        let savedFilePlan = try HandoffExportPlan.prepare([HandoffExportCandidate(capture: item, store: store)])
        try expect(savedFilePlan.items[0].entry?.source != nil && savedFilePlan.items[0].entry?.expected != nil
                   && AIWorkFileRetention(capture: item).hasSavedCopy,
                   "An actual path-based Figma output still requires its verified historical file")
        let linkZip = root.appendingPathComponent("Figma-link.zip")
        try await ProjectWorkspaceExport.export(linkDoc, to: linkZip)
        let readZip = Process(), output = Pipe()
        readZip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        readZip.arguments = ["-p", linkZip.path, "DaBin project/" + linkDoc.items[0].contentPath]
        readZip.standardOutput = output
        try readZip.run()
        let archivedLink = output.fileHandleForReading.readDataToEndOfFile()
        readZip.waitUntilExit()
        try expect(readZip.terminationStatus == 0 && archivedLink == Data(canonical.utf8),
                   "the original item inside the exported ZIP holds the exact selected target")
        try expect(Set([baseCard.id, secondCard.id, pinnedCard.id]).count == 3 && reopened.captures.count == 3
                   && baseCard.aiWork?.figmaEditorLocation == canonical
                   && secondCard.aiWork?.figmaEditorLocation == secondLocation.figmaEditorLocation
                   && pinnedCard.aiWork?.figmaEditorLocation == sameNodePinned.figmaEditorLocation,
                   "distinct nodes and versions keep their actual links within the same file")
        let renamedNode = try FigmaMakeImport(link: "https://www.figma.com/make/A1b2C3/New-Title?t=ignore&node-id=8%3A2",
                                              occurredAt: firstTime.addingTimeInterval(7200)).receipt()
        for entry in [sameNodePinned, renamedNode, sourceOnly, oldReceipt] {
            let repeated = try await reopened.importAIWork(entry, projectName: "Unrelated")
            try expect(repeated.isEmpty && reopened.captures.count == 3 && secondCard.projectName == "Second node",
                       "replaying a base, renamed, or pinned target preserves existing cards and projects")
        }
        try reopened.moveToTrash(baseCard)
        guard let trashed = reopened.trashedCaptures.first(where: { $0.id == legacyID }) else {
            throw Failure(description: "missing original from Recently Deleted")
        }
        _ = try reopened.permanentlyRemove(trashed)
        let afterRemoval = try await reopened.importAIWork(renamedNode, projectName: "Other")
        try expect(afterRemoval.isEmpty && reopened.captures.count == 2 && reopened.currentCapture(id: secondCard.id) != nil,
                   "the same node remains idempotent after removing the original base target")
        try store.convertToTask(item)
        draft.occurredAt.addTimeInterval(3600)
        draft.title = "Atlas redesigned"
        let replay = try await store.importAIWork(draft.receipt(), projectName: "Other project")
        try expect(replay.isEmpty && item.isTask && item.projectName == "Atlas" && item.capturedAt == firstTime,
                   "default-time replay keeps first event, task and project")
        try v2.write(to: export)
        let next = try await store.importAIWork(draft.receipt(), projectName: "Atlas")
        let history = AIWorkThreadHistory(anchor: item.aiWork!, captures: store.captures)
        try expect(next.count == 1 && history.version(for: item) == 1 && history.version(for: next[0]) == 2,
                   "changed bytes create a second version of the same file")
        try expect(try Data(contentsOf: path) == v1 && Data(contentsOf: store.managedURL(for: next[0])!) == v2,
                   "separate immutable snapshots")
        draft.usesExplicitTime = true
        let dated = try draft.receipt()
        try expect(dated.occurredAt.timeIntervalSince1970 == floor(draft.occurredAt.timeIntervalSince1970 / 60) * 60,
                   "an explicitly chosen event time is kept at the picker's minute precision")
        draft.occurredAt.addTimeInterval(60)
        let later = try draft.receipt()
        try expect(dated.turnID != later.turnID && dated.turnID != next[0].aiWork?.turnID, "deliberately dated exchanges can repeat")
        let doc = try ProjectWorkspaceExport.document(project: "Atlas", captures: first + next, store: store)
        try expect(doc.items.count == 2 && doc.summary.contains("Build the travel card") && doc.summary.contains("Here is the first"),
                   "portable project includes both versions and the supplied exchange")

        let archive = root.appendingPathComponent("Atlas.zip")
        try await ProjectWorkspaceExport.export(doc, to: archive)
        let extracted = root.appendingPathComponent("Extracted")
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", archive.path, extracted.path]
        try unpack.run()
        unpack.waitUntilExit()
        try expect(unpack.terminationStatus == 0, "extract the exported project ZIP")
        let contents = extracted.appendingPathComponent("DaBin project")
        for (capture, bytes) in [(item, v1), (next[0], v2)] {
            guard let member = doc.items.first(where: { $0.id == capture.id }) else { throw Failure(description: "missing exported version") }
            try expect(try Data(contentsOf: contents.appendingPathComponent(member.contentPath)) == bytes,
                       "each exported version contains the bytes of its own snapshot")
        }
        let missing = root.appendingPathComponent("gone.svg")
        draft.file = missing
        do {
            _ = try draft.receipt()
            throw Failure(description: "missing export unexpectedly succeeded")
        } catch CaptureStoreError.invalidOriginal(let message) {
            try expect(message.contains("Choose a local file"), "a vanished selection gives an actionable message")
        }
        let tooLarge = root.appendingPathComponent("large.zip")
        try Data(count: 10 * 1024 * 1024 + 1).write(to: tooLarge)
        draft.file = tooLarge
        do {
            _ = try draft.receipt()
            throw Failure(description: "oversized export unexpectedly succeeded")
        } catch CaptureStoreError.invalidOriginal(let message) {
            try expect(message.contains("10 MiB"), "oversized export explains how to recover")
        }
        draft.file = root
        try expect((try? draft.receipt()) == nil, "a folder cannot become a file snapshot")
        draft.file = nil
        draft.title = "Line\ntwo"
        try expect((try? draft.receipt()) == nil, "reject invalid multiline title before saving")
        try await verifyRetainedPNG(root: root)
        print("PASS: \(checks) Figma Make checks for link, prompt, dates, snapshots, deduplication, versions, project, task, export and errors")
    }

    private static func verifyRetainedPNG(root: URL) async throws {
        // Use the real manual importer and move the result as in the installed
        // app flow. The Figma editor link is independent of retained PNG bytes.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNgYPiPhIjiAACOsw/xs6MvMwAAAABJRU5ErkJggg==")!
        let source = root.appendingPathComponent("Retained-Figma-preview.png")
        try png.write(to: source)
        var draft = FigmaMakeImport(link: "https://www.figma.com/make/RetainedPreview/Client-image")
        draft.prompt = "Create the client image."
        draft.reply = "Here is the exported image."
        draft.file = source
        let store = try CaptureStore(root: root.appendingPathComponent("PNG-preview-archive"))
        defer { store.cancelArchiveRepair() }
        guard let capture = try await store.importAIWork(draft.receipt(), projectName: nil).first else {
            throw Failure(description: "missing imported PNG")
        }
        try store.setOrganization(capture, pinned: false, projectName: "Client images")
        guard let file = AIWorkConversationFile(store: store, item: capture) else {
            throw Failure(description: "missing retained PNG preview reference after filing")
        }
        let retained = await AIWorkConversationRenderer.shared.verifiedBytes(for: file)
        try expect(capture.aiWork?.sourceDeliverableURL != nil && retained == png,
                   "a provider link and project move preserve the exact verified saved PNG")
        guard case .image(let image, 1) = await AIWorkConversationRenderer.shared.render(file) else {
            throw Failure(description: "the retained Figma PNG did not render an image")
        }
        try expect(image.image.width == 4 && image.image.height == 4,
                   "a Figma file preview decodes retained image pixels rather than a filename fallback")
        guard let managed = store.managedURL(for: capture) else { throw Failure(description: "missing saved PNG") }
        try Data("changed saved image".utf8).write(to: managed)
        let changed = await AIWorkConversationRenderer.shared.render(file)
        try expect(!changed.available && AIWorkFileRetention(capture: capture).afterVerification(changed.available) == .unavailable,
                   "an actual checksum failure remains unavailable even after the image was cached")
        try expect(try Data(contentsOf: source) == png, "preview verification leaves the selected source unchanged")
    }
}
