import AppKit
import Foundation

/// An explicit promised-file callback; never reads a device or a real clipboard.
private final class TaskDropPromise: InputFilePromise {
    private(set) var fileNames: [String] = []
    let filename: String
    let bytes: Data
    private var destination: URL?
    private var queue: OperationQueue?
    private var reader: ((URL, Error?) -> Void)?

    init(_ filename: String, bytes: Data) { self.filename = filename; self.bytes = bytes }
    func receive(at destination: URL, operationQueue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        self.destination = destination; queue = operationQueue; self.reader = reader
        fileNames = [filename]
    }
    func deliver() {
        guard let destination, let queue, let reader else { fatalError("Promise was not requested") }
        let filename = filename, bytes = bytes
        queue.addOperation {
            let url = destination.appendingPathComponent(filename)
            do { try bytes.write(to: url); reader(url, nil) }
            catch { reader(url, error) }
        }
    }
}

@MainActor private final class TaskDropReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { true }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class TaskDropFixture {
    let store: CaptureStore
    let input: InputService
    let previews: PreviewService
    let state: AppState
    private let defaultsName = "DaBin.TaskAttachmentDrop.\(UUID())"
    private let defaults: UserDefaults
    private var boards: [NSPasteboard] = []

    init(root: URL, promiseTimeout: TimeInterval = 5,
         promiseReader: ((NSPasteboard) -> [InputFilePromise])? = nil) throws {
        store = try CaptureStore(root: root)
        defaults = UserDefaults(suiteName: defaultsName)!
        input = InputService(store: store, promiseTimeout: promiseTimeout, stagingRoot: root, promiseReader: promiseReader)
        previews = PreviewService(store: store, defaults: defaults)
        let clipboard = NSPasteboard(name: .init("DaBin.TaskDrop.Copy.\(UUID())"))
        boards.append(clipboard)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
                                      pasteboardProvider: { fatalError("Auto Capture must stay off in task-drop QA") },
                                      sourceApplicationProvider: { nil })
        state = AppState(store: store, previews: previews,
                         reminders: ReminderService(store: store, client: TaskDropReminderClient()),
                         autoCapture: auto, captureClipboard: CaptureClipboardService(pasteboard: clipboard), manualInput: input)
    }

    func board(_ items: [NSPasteboardWriting]) throws -> NSPasteboard {
        let board = NSPasteboard(name: .init("DaBin.TaskDrop.\(UUID())"))
        boards.append(board)
        board.clearContents()
        guard board.writeObjects(items) else {
            throw NSError(domain: "TaskAttachmentDropTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Could not populate private native pasteboard"])
        }
        return board
    }
    func close() {
        state.autoCapture.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
        previews.shutdown()
        boards.forEach { $0.releaseGlobally() }
        defaults.removePersistentDomain(forName: defaultsName)
    }
}

@main struct TaskAttachmentDropTests {
    @MainActor private static var checks = 0
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j8ocAAAAASUVORK5CYII=")!
    @MainActor private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw NSError(domain: "TaskAttachmentDropTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func wait(_ message: String, until predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(predicate(), message)
    }
    @MainActor private static func idle(_ fixture: TaskDropFixture) async throws {
        try await wait("Task intake releases both native import and AppState busy ownership") { !fixture.state.isImporting }
    }
    private static func text(_ value: String) -> NSPasteboardItem {
        let item = NSPasteboardItem(); item.setString(value, forType: .string); return item
    }
    private static func reference(_ data: Data, fallback: String = "Never import this identity fallback") -> NSPasteboardItem {
        let item = text(fallback); item.setData(data, forType: ExplorerTransfer.pasteboardType); return item
    }
    private static func promiseItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString("Synthetic promised original", forType: .init(NSFilePromiseReceiver.readableDraggedTypes[0]))
        return item
    }

    @MainActor private static func mixedNativeAndPaste(_ root: URL) async throws {
        let fixture = try TaskDropFixture(root: root); defer { fixture.close() }
        let store = fixture.store, state = fixture.state
        let task = try store.createTask(text: "Prepare client delivery", projectName: "Delivery")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        let zone = TimeZone(secondsFromGMT: 7_200)!
        let savedText = try store.capture(text: "Original research receipt", at: stamp, timeZone: zone, projectName: "Research")[0]
        let savedImage = try await store.importData(png, filename: "Original research.png", at: stamp, timeZone: zone)
        let sourceImagePath = savedImage.attachmentRelativePath!
        let original = root.appendingPathComponent("External original.bin")
        let bytes = Data([0, 1, 2, 255, 127, 31])
        try bytes.write(to: original)
        let image = NSPasteboardItem(); image.setData(png, forType: .png)
        let link = NSPasteboardItem(); link.setString("https://example.invalid/task-reference", forType: .URL)
        let writers = try ExplorerTransfer.pasteboardWriters(for: [savedText, savedImage], store: store,
                                                             stagingRoot: root.appendingPathComponent("Outgoing"))
        let board = try fixture.board(writers + [original as NSURL, image, text("External task instructions"), link])
        let admittedAt = Date()
        try expect(state.canReceiveTaskAttachments(to: task), "A current independent task admits native attachments")
        try expect(state.receiveTaskAttachments(board, to: task), "A native mixed drop is accepted through AppState")
        try await idle(fixture)
        let attachments = store.attachments(for: task)
        try expect(attachments.count == 6 && store.captures.count == 7,
                   "Two internal and four external items produce six attachments without duplicating internal fallbacks")
        try expect(savedText.parentTaskID == task.id && savedImage.parentTaskID == task.id,
                   "Internal text and image keep their existing capture objects and attach to the explicit task")
        try expect(savedText.capturedAt == stamp && savedImage.capturedAt == stamp
                   && savedText.captureTimeZoneID == zone.identifier && savedImage.captureTimeZoneID == zone.identifier,
                   "Internal drag preserves exact receipt date and time zone")
        try expect(savedText.originalText == "Original research receipt" && savedText.projectName == "Research"
                   && savedImage.projectName == "Delivery",
                   "Attachment keeps its original text/project/history; an unfiled receipt inherits the task project")
        // ProjectFileArchive deliberately relocates originals when their scope
        // changes. The stable contract is the receipt identity and bytes, not
        // the old Unfiled filesystem path.
        let expectedImagePath = try ProjectFileArchive.originalRelativePath(id: savedImage.id, project: task.projectName,
            day: savedImage.captureDay, kind: savedImage.kind, filename: savedImage.originalFilename!)
        try expect(savedImage.attachmentRelativePath == expectedImagePath && expectedImagePath != sourceImagePath
                   && !FileManager.default.fileExists(atPath: root.appendingPathComponent(sourceImagePath).path),
                   "The unfiled original moves to its exact task-project path without leaving a duplicate former file")
        try expect(try Data(contentsOf: store.managedURL(for: savedImage)!) == png, "Internal image bytes remain exact")
        let external = attachments.filter { $0.id != savedText.id && $0.id != savedImage.id }
        try expect(external.allSatisfy { $0.parentTaskID == task.id && $0.projectName == "Delivery" && $0.capturedAt >= admittedAt },
                   "Each external item is saved under the chosen task and its project")
        try expect(Set(external.map(\.capturedAt)).count == 1, "One native drop gives all external items one receipt timestamp")
        try expect(external.contains { $0.kind == .link && $0.originalURL == "https://example.invalid/task-reference" }
                   && external.contains { $0.originalText == "External task instructions" }, "External link and text representations remain usable")
        let externalFile = external.first { $0.originalFilename == original.lastPathComponent }!
        let externalImage = external.first { $0.kind == .image }!
        try expect(try Data(contentsOf: store.managedURL(for: externalFile)!) == bytes
                   && Data(contentsOf: store.managedURL(for: externalImage)!) == png, "File and native PNG drops preserve exact original bytes")
        try expect(try Data(contentsOf: original) == bytes, "Import leaves the external source file unchanged")

        let references = try fixture.board(writers)
        let revisions = [savedText.updatedAt, savedImage.updatedAt]
        try expect(state.receiveTaskAttachments(references, to: task), "Dropping the same internal receipts again is accepted safely")
        try await idle(fixture)
        try expect(store.captures.count == 7 && store.attachments(for: task).count == 6
                   && [savedText.updatedAt, savedImage.updatedAt] == revisions,
                   "Redrop is an exact no-op, including metadata revision")

        state.pasteAttachments(to: task, from: references)
        try await idle(fixture)
        let copies = store.attachments(for: task).filter { !attachments.map(\.id).contains($0.id) }
        try expect(copies.count == 2 && copies.allSatisfy { $0.id != savedText.id && $0.id != savedImage.id },
                   "Ordinary Paste independently copies the public representations instead of moving internal identities")
        try expect(copies.contains { $0.originalText == savedText.originalText }
                   && copies.contains { $0.kind == .image }, "Independent copies retain text and image content")
        try expect(try savedText.capturedAt == stamp && savedImage.capturedAt == stamp && Data(contentsOf: original) == bytes,
                   "Paste does not alter the dragged receipts or external original")

        fixture.previews.shutdown()
        let reopened = try CaptureStore(root: root)
        let restoredTask = reopened.captures.first { $0.id == task.id }!
        try expect(Set(reopened.attachments(for: restoredTask).map(\.id)) == Set(store.attachments(for: task).map(\.id)),
                   "Restart preserves exactly the attached identities, including independent Paste copies")
        let restoredImage = reopened.captures.first { $0.id == savedImage.id }!
        try expect(try restoredImage.capturedAt == stamp && restoredImage.parentTaskID == task.id
                   && Data(contentsOf: reopened.managedURL(for: restoredImage)!) == png,
                   "Restart keeps original image identity, receipt and bytes")
    }

    @MainActor private static func invalidReferencesAndTargets(_ root: URL) async throws {
        let f = try TaskDropFixture(root: root); defer { f.close() }
        let store = f.store, state = f.state
        let task = try store.createTask(text: "Valid destination")
        let other = try store.createTask(text: "Another independent task")
        let nested = try store.capture(text: "Already attached elsewhere", parentTask: other)[0]
        let removed = try store.capture(text: "Deleted source")[0]
        try store.moveToTrash(removed)
        let rejected: [(String, Data)] = [
            ("malformed identity", Data("not UUID JSON".utf8)),
            ("unknown capture", try JSONEncoder().encode([UUID()])),
            ("deleted capture", try JSONEncoder().encode([removed.id])),
            ("task onto itself", try JSONEncoder().encode([task.id])),
            ("another task", try JSONEncoder().encode([other.id])),
            ("nested attachment", try JSONEncoder().encode([nested.id]))
        ]
        for (label, data) in rejected {
            let before = Set(store.captures.map(\.id))
            let marked = reference(data)
            marked.setData(png, forType: .png)
            marked.setString("https://example.invalid/identity-fallback", forType: .URL)
            let board = try f.board([marked])
            try expect(state.receiveTaskAttachments(board, to: task), "Native \(label) is consumed and reports a clear failure")
            try await idle(f)
            try expect(Set(store.captures.map(\.id)) == before && store.attachments(for: task).isEmpty
                       && nested.parentTaskID == other.id && state.status?.severity == .error,
                       "Rejected \(label) neither reparents an item nor imports its public fallback")
        }
        let board = try f.board([text("Must not attach to an invalid target")])
        let archived = try store.createTask(text: "Archived target")
        try store.manageCards(captureIDs: [archived.id], notes: [], action: .archive, workspace: state.workspace)
        let stale = Capture(snapshot: CaptureSnapshot(task))
        let deletedTarget = try store.createTask(text: "Deleted destination")
        try store.moveToTrash(deletedTarget)
        for (label, target) in [("stale object", stale), ("ordinary attachment", nested), ("deleted task", deletedTarget), ("archived task", archived)] {
            try expect(!state.canReceiveTaskAttachments(to: target) && !state.receiveTaskAttachments(board, to: target),
                       "Hover and actual drop both reject a \(label) destination")
        }
        // A corrupt in-memory relationship is rejected even if the item is still a task.
        task.setParentTaskID(other.id)
        try expect(!state.canReceiveTaskAttachments(to: task) && !state.receiveTaskAttachments(board, to: task),
                   "Nested task destinations cannot create another relationship level")
        task.setParentTaskID(nil)
        state.setTutorialPresented(true)
        try expect(!state.canReceiveTaskAttachments(to: task) && !state.receiveTaskAttachments(board, to: task),
                   "Tutorial presentation cannot receive a hidden task drop")
        state.setTutorialPresented(false)

        let candidate = try store.capture(text: "Retryable original")[0]
        let identity = try f.board([reference(try JSONEncoder().encode([candidate.id]))])
        let revision = candidate.updatedAt
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.injectedInterruption } }
        try expect(state.receiveTaskAttachments(identity, to: task), "An interrupted metadata write is handled by native intake")
        try await idle(f)
        store.failureInjector = nil
        try expect(candidate.parentTaskID == nil && candidate.updatedAt == revision && state.status?.severity == .error,
                   "Failed attachment metadata rolls back the original relationship and revision")
        try expect(state.receiveTaskAttachments(identity, to: task), "The same intact original can be retried")
        try await idle(f)
        try expect(candidate.parentTaskID == task.id && store.captures.filter { $0.id == candidate.id }.count == 1,
                   "Retry attaches exactly one original record")

        let mixed = try f.board([reference(Data("invalid".utf8)), text("Valid external sibling")])
        try expect(state.receiveTaskAttachments(mixed, to: task), "Mixed malformed identity and external text is accepted for partial reporting")
        try await idle(f)
        try expect(store.attachments(for: task).count == 2 && state.status?.severity == .warning
                   && store.attachments(for: task).contains { $0.originalText == "Valid external sibling" },
                   "Valid external siblings save once while malformed internal fallback stays rejected")
    }

    @MainActor private static func promisedNativeMixtures(_ root: URL) async throws {
        let first = TaskDropPromise("Promised original.txt", bytes: Data("Delivered fictional reference".utf8))
        let late = TaskDropPromise("Late original.txt", bytes: Data("Do not orphan this reference".utf8))
        var promisedBoards: [NSPasteboard.Name: TaskDropPromise] = [:]
        var observedBoards: [NSPasteboard.Name] = []
        let f = try TaskDropFixture(root: root, promiseTimeout: 1, promiseReader: { board in
            observedBoards.append(board.name)
            return promisedBoards[board.name].map { [$0] } ?? []
        })
        defer { f.close() }
        let store = f.store, state = f.state
        let task = try store.createTask(text: "Promised destination", projectName: "Promise project")
        let original = try store.capture(text: "Existing internal reference")[0]
        let internalItem = reference(try JSONEncoder().encode([original.id]))
        let mixed = try f.board([internalItem, text("Immediate sibling"), promiseItem()])
        promisedBoards[mixed.name] = first
        try expect(state.receiveTaskAttachments(mixed, to: task), "Internal reference, ordinary text and native promised file share one task drop")
        try expect(observedBoards == [mixed.name] && first.fileNames == [first.filename] && state.isImporting,
                   "The original private pasteboard reaches promise intake without cloning away its receiver or busy ownership")
        first.deliver()
        try await idle(f)
        let attached = store.attachments(for: task)
        try expect(attached.count == 3 && original.parentTaskID == task.id && state.status?.severity == .success,
                   "Mixed promise completion retains the internal identity and saves both external siblings")
        let promised = attached.first { $0.originalFilename == first.filename }!
        let sibling = attached.first { $0.originalText == "Immediate sibling" }!
        try expect(try promised.capturedAt == sibling.capturedAt && promised.projectName == "Promise project"
                   && promised.sourceFilePath == nil && Data(contentsOf: store.managedURL(for: promised)!) == first.bytes,
                   "The delayed promised file shares its drop timestamp/project and preserves bytes without staging provenance")

        let removedTask = try store.createTask(text: "Removed before promise delivery")
        let board = try f.board([promiseItem()]); promisedBoards[board.name] = late
        var completions = 0
        let previous = f.input.onResult
        f.input.onResult = { captures, failures in previous?(captures, failures); completions += 1 }
        try expect(state.receiveTaskAttachments(board, to: removedTask), "A delayed task promise starts through the same native AppState path")
        try await wait("Timeout finishes the first promise report") { completions == 1 && !state.isImporting }
        try store.moveToTrash(removedTask)
        let before = Set(store.captures.map(\.id))
        late.deliver()
        try await wait("Late promise is revalidated and its busy ownership ends") { completions == 2 && !state.isImporting }
        try expect(Set(store.captures.map(\.id)) == before && !store.captures.contains { $0.parentTaskID == removedTask.id }
                   && state.status?.severity == .error,
                   "Deleting the destination before late delivery cannot create an orphan or silently retarget another task")
    }

    @MainActor private static func editablePointerRouting() throws {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 160, height: 30))
        field.isEditable = true; root.addSubview(field)
        let editor = NSTextView(frame: NSRect(x: 20, y: 100, width: 200, height: 100))
        editor.isEditable = true; root.addSubview(editor)
        try expect(TaskAttachmentDropPolicy.isOverEditableText(at: NSPoint(x: 40, y: 35), in: root),
                   "A pointer over an editable task field retains native editor drop behavior")
        try expect(TaskAttachmentDropPolicy.isOverEditableText(at: NSPoint(x: 40, y: 130), in: root),
                   "A pointer over the note/comment text editor retains its own drop behavior")
        try expect(!TaskAttachmentDropPolicy.isOverEditableText(at: NSPoint(x: 350, y: 350), in: root),
                   "An editor elsewhere in the task does not block dropping onto the attachment surface")
        field.isEnabled = false; editor.isEditable = false
        try expect(!TaskAttachmentDropPolicy.isOverEditableText(at: NSPoint(x: 40, y: 35), in: root)
                   && !TaskAttachmentDropPolicy.isOverEditableText(at: NSPoint(x: 40, y: 130), in: root),
                   "Disabled and read-only text do not steal attachment drops")
        field.isEnabled = true; field.isHidden = true
        try expect(!TaskAttachmentDropPolicy.isOverEditableText(at: NSPoint(x: 40, y: 35), in: root),
                   "A hidden editor does not block the visible attachment destination")
    }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-TaskAttachmentDropTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await mixedNativeAndPaste(root.appendingPathComponent("mixed"))
        try await invalidReferencesAndTargets(root.appendingPathComponent("rejections"))
        try await promisedNativeMixtures(root.appendingPathComponent("promises"))
        try editablePointerRouting()
        print("PASS: \(checks) task attachment native-drop checks (private pasteboards and synthetic promised files; no general clipboard, devices or physical drag qualification)")
    }
}
