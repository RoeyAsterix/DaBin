import AppKit

@MainActor private final class ReMarkableMappingReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Tests the actual AppState project-management boundary and the import commit
/// guard with fictional data. No real companion, clipboard or notification is used.
@main @MainActor
struct ReMarkableProjectMappingTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "ReMarkableProjectMappingTests", code: checks,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-ReMarkable-Mapping-" + UUID().uuidString)
        let suite = "DaBin.ReMarkable.Mapping." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let sync = ReMarkableSyncController(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Mapping QA never reads the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ReMarkableMappingReminderClient()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Mapping QA never writes the clipboard") }),
            reMarkableSync: sync,
            folderOpener: { _ in fatalError("Mapping QA never opens Finder") })
        defer {
            sync.stop(); state.shutdownNotificationPresentation(); state.focusSessions.shutdown()
            state.clipboardRetention.shutdown(); auto.shutdown(); previews.shutdown(); store.cancelArchiveRepair()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        for name in ["Source", "Destination", "Unrelated"] {
            try state.workspace.createProject(name: name, colorHex: "7568D8")
        }
        sync.selectedProject = "Source"
        _ = try await state.manageProject(name: "Source", action: .rename("Renamed"))
        try expect(sync.selectedProject == "Renamed", "New notebook destination follows an AppState project rename")
        try expect(ReMarkableSyncController(store: store, defaults: defaults).selectedProject == "Renamed",
                   "The remapped destination survives controller reconstruction")
        _ = try await state.manageProject(name: "Unrelated", action: .archive)
        try expect(sync.selectedProject == "Renamed", "Unrelated project actions preserve the selected destination")
        _ = try await state.manageProject(name: "Renamed", action: .moveAll(to: "Destination"))
        try expect(sync.selectedProject == "Destination", "Moving a project's contents remaps new notebook imports")
        _ = try await state.manageProject(name: "Destination", action: .archive)
        try expect(sync.selectedProject == nil, "Archiving the selected destination sends future imports to Unfiled")
        _ = try await state.manageProject(name: "Destination", action: .restore)
        try expect(sync.selectedProject == nil, "Restoring a project leaves the user's current destination intact")
        sync.selectedProject = "Destination"
        _ = try await state.manageProject(name: "Destination", action: .remove)
        try expect(sync.selectedProject == nil, "Removing the selected project clears its import destination")
        try state.workspace.createProject(name: "To delete", colorHex: "7568D8")
        sync.selectedProject = "To delete"
        _ = try await state.manageProject(name: "To delete", action: .delete)
        try expect(sync.selectedProject == nil, "Deleting the selected project clears its import destination")

        try state.workspace.createProject(name: "Preserved", colorHex: "7568D8")
        _ = try store.createNote(text: "Fictional retained note", projectName: "Preserved")
        sync.selectedProject = "Preserved"
        store.managementFailureInjector = { point in
            if point == .beforeMetadataSave { throw NSError(domain: "MappingFixture", code: 1) }
        }
        do {
            _ = try await state.manageProject(name: "Preserved", action: .rename("Must not remain"))
            try expect(false, "The injected project transaction must fail")
        } catch let error as NSError where error.domain == "MappingFixture" { checks += 1 }
        store.managementFailureInjector = nil
        try expect(sync.selectedProject == "Preserved" && state.workspace.projectNames.contains("Preserved"),
                   "A rolled-back project transaction leaves the notebook destination unchanged")
        try await changedDestinationDuringImport(root: root)
        print("PASS: \(checks) reMarkable project-remapping, persistence, rollback and import-admission checks")
    }

    private static func changedDestinationDuringImport(root: URL) async throws {
        let source = root.appendingPathComponent("PDF exports", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let pdf = source.appendingPathComponent("Fictional notebook.pdf")
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        guard let context = CGContext(pdf as CFURL, mediaBox: &box, nil) else {
            throw CaptureStoreError.invalidManagedPath
        }
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        let store = try CaptureStore(root: root.appendingPathComponent("Commit-guard-store"))
        let sync = ReMarkableSyncController(store: store)
        defer { sync.stop(); store.cancelArchiveRepair() }
        sync.selectedProject = "Old destination"
        var committedProjects: [String?] = []
        var completedCopies = 0
        sync.onDidUpdate = { values in committedProjects += values.map(\.projectName) }
        store.failureInjector = { point in
            if point == .afterMove {
                completedCopies += 1
                if completedCopies == 1 { sync.selectedProject = "Renamed destination" }
            }
        }
        try sync.connect(folder: source)
        await sync.waitForSync()
        try expect(!store.captures.contains { $0.projectName == "Old destination" }
            && !committedProjects.contains { $0 == "Old destination" },
            "A destination changed during file copy never commits into its obsolete project")
        store.failureInjector = nil
        sync.syncNow()
        // A destination change automatically schedules another generation.
        // waitForSync may have awaited the canceled first generation, so wait
        // for the current worker to settle instead of requiring an empty gap.
        let deadline = Date().addingTimeInterval(5)
        while sync.isSyncing && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(!sync.isSyncing, "The tiny destination-change fixture settles within five seconds")
        try expect(store.captures.count == 1 && store.captures[0].projectName == "Renamed destination",
                   "Retry imports once into the current destination")
        try expect(committedProjects == ["Renamed destination"],
                   "Only the current destination is ever published to preview/index consumers")
    }
}
