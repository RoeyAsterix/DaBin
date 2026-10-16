import Foundation

@MainActor private final class OriginalFolderReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { fatalError("No permission prompts in folder tests") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Exercises the card action with a Finder spy and a disposable real archive.
@main struct CaptureOriginalFolderTests {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCardFolder-\(UUID())")
        let suite = "DaBinCardFolder.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store, defaults: defaults)
        var opened: [URL] = []
        var canOpen = true
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: OriginalFolderReminderClient()),
            folderOpener: { opened.append($0); return canOpen })
        defer {
            previews.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        var checks = 0
        func expect(_ condition: Bool, _ message: String) throws {
            checks += 1
            if !condition { throw NSError(domain: "CaptureOriginalFolderTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]) }
        }

        let payload = Data("A fictional original kept by DaBin.".utf8)
        let capture = try await store.importData(payload, filename: "Original.txt")
        let original = try store.localArchiveFolderURL(for: capture)
        state.openOriginalFolder(capture)
        try expect(opened == [original], "Card action opens the folder of the saved original")
        try expect(try Data(contentsOf: store.managedURL(for: capture)!) == payload,
                   "Opening the folder preserves original bytes")

        state.convertToTask(capture)
        state.openOriginalFolder(capture)
        try expect(capture.isTask && opened.last == original, "Conversion keeps original folder access")
        try store.setOrganization(capture, pinned: false, projectName: "Fictional project")
        state.openOriginalFolder(capture)
        try expect(opened.last == store.managedURL(for: capture)?.deletingLastPathComponent(),
                   "The action follows the current project location after a move")

        let count = opened.count
        let text = try store.createTask(text: "A task without a file")
        state.openOriginalFolder(text)
        try expect(opened.count == count && state.status?.severity == .error,
                   "Text-only tasks cannot open an unrelated folder")
        state.openOriginalFolder(Capture(snapshot: CaptureSnapshot(capture)))
        try expect(opened.count == count, "Stale copies cannot open a live record's folder")

        canOpen = false
        state.openOriginalFolder(capture)
        try expect(opened.count == count + 1 && state.status?.severity == .error,
                   "Finder failures are surfaced without modifying the capture")
        canOpen = true
        let file = store.managedURL(for: capture)!
        try FileManager.default.removeItem(at: file)
        let beforeMissing = opened.count
        state.openOriginalFolder(capture)
        try expect(opened.count == beforeMissing && state.status?.severity == .error,
                   "Missing originals never open an empty or misleading folder")

        let second = try await store.importData(payload, filename: "Another.txt")
        try store.moveToTrash(second)
        state.openOriginalFolder(second)
        try expect(opened.count == beforeMissing, "A removed capture cannot reveal files through an old card")
        print("PASS: \(checks) original-folder action checks")
    }
}
