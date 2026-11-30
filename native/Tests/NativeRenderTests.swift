import AppKit
import Foundation
import ImageIO
import PDFKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// Native NSHostingView renders of production views and an isolated real persistent store.
/// These are view snapshots, not screen captures or end-to-end interaction tests.
@MainActor
private final class RenderNotificationClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { fatalError("Render QA must never request notification permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { fatalError("Render QA must never schedule a notification") }
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor
private final class BoredRobotMotionState: ObservableObject {
    @Published var isActive = true
}

@MainActor
private struct RobotMotionFixture: View {
    @ObservedObject var state: BoredRobotMotionState
    var body: some View {
        BoredRobotView(isActive: state.isActive)
            .frame(width: 128, height: 156)
    }
}

@main
@MainActor
private final class NativeRenderTests: NSObject, NSApplicationDelegate {
    private static let selectedProjectFixtureName = "Launch studio"
    private static let selectedProjectFixtureColorHex = "198F91"
    private var result = 0
    private var retainedWindows: [NSWindow] = []
    private var records: [[String: Any]] = []
    private var renderTheme: ThemeSettings!

    static func main() {
        let application = NSApplication.shared
        let delegate = NativeRenderTests()
        application.setActivationPolicy(.prohibited)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(Int32(delegate.result))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await run() }
            catch {
                result = 1
                fputs("Native render QA failed: \(error)\n", stderr)
            }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private func run() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let previewFitOnly = arguments.contains("--preview-fit")
        let themeOnly = arguments.contains("--theme")
        let robotPersonalityOnly = arguments.contains("--robot-personality")
        let output = URL(fileURLWithPath: arguments.first(where: { !$0.hasPrefix("--") }) ?? "DaBin/native/build/qa/screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinNativeRender-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let themeSuite = "DaBin.NativeRender.Theme.\(UUID().uuidString)"
        guard let themeDefaults = UserDefaults(suiteName: themeSuite) else {
            throw RenderError.message("Could not create isolated theme preferences")
        }
        renderTheme = ThemeSettings(defaults: themeDefaults)
        defer { themeDefaults.removePersistentDomain(forName: themeSuite) }
        if arguments.contains("--open-design") {
            try await renderBuddyRedesign(root: root, output: output, openDesignOnly: true)
            try JSONSerialization.data(withJSONObject: [
                "description": "Native Open Design implementation including Explorer, in-place task conversion, focus, projects and provenance.",
                "fixturePrivacy": "Fictional isolated archive with injected preferences; no user clipboard, network or notifications.",
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("open-design-renders.json"), options: .atomic)
            print("PASS: \(records.count) Open Design production renders")
            return
        }
        if arguments.contains("--explorer") {
            try await renderBuddyRedesign(root: root, output: output, explorerOnly: true)
            try JSONSerialization.data(withJSONObject: [
                "description": "Production Explorer at compact, expanded and wide short sizes in both appearances.",
                "fixturePrivacy": "Fictional isolated local archive; no user clipboard, network or notifications.",
                "activeProject": Self.selectedProjectFixtureName,
                "activeProjectColorHex": Self.selectedProjectFixtureColorHex,
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("explorer-renders.json"), options: .atomic)
            print("PASS: \(records.count) Explorer production renders")
            return
        }
        if arguments.contains("--robot-empty-state") {
            let motion = try await verifyRobotMotion(output: output)
            try JSONSerialization.data(withJSONObject: [
                "description": "Canonical native island artwork hosted by the empty state, with visible-only sleepy motion and inactive pixel stability.",
                "fixturePrivacy": "Offscreen own-window fixture; no user captures, clipboard, network, notification or preference changes.",
                "robotMotion": motion
            ], options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("robot-empty-state-renders.json"), options: .atomic)
            return
        }
        // This review route uses injected preferences throughout and never temporarily
        // writes even an unrelated user's standard preference.
        if arguments.contains("--responsive-detail") {
            try await renderBuddyRedesign(root: root, output: output, responsiveOnly: true)
            try JSONSerialization.data(withJSONObject: [
                "description": "Responsive capture detail at compact, medium, expanded and wide-short sizes, in both appearances.",
                "fixturePrivacy": "Fictional isolated archive and injected preferences; no user clipboard, network or notification access.",
                "limitations": "Native view layout renders; not a substitute for real PDF playback or native focus verification.",
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("responsive-detail-renders.json"), options: .atomic)
            print("PASS: \(records.count) responsive detail production renders")
            return
        }
        if arguments.contains("--buddy-redesign") {
            try await renderBuddyRedesign(root: root, output: output)
            try JSONSerialization.data(withJSONObject: [
                "description": "Production buddy cards, Library filters, source badges, task attachments, clock editors and robot frame at compact and wide sizes.",
                "fixturePrivacy": "Fictional isolated archive and injected preferences; no standard-default mutation, clipboard access, network, permissions or notifications.",
                "limitations": "Offscreen native-view snapshots, not end-to-end mouse tests. PDFKit tile capture is excluded from these image-based layout fixtures.",
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("buddy-redesign-renders.json"), options: .atomic)
            print("PASS: \(records.count) buddy redesign production renders in light and dark appearance")
            return
        }

        let preference = UserDefaults.standard.object(forKey: PreviewService.linkPreviewPreference)
        UserDefaults.standard.set(false, forKey: PreviewService.linkPreviewPreference)
        defer {
            if let preference { UserDefaults.standard.set(preference, forKey: PreviewService.linkPreviewPreference) }
            else { UserDefaults.standard.removeObject(forKey: PreviewService.linkPreviewPreference) }
        }

        if arguments.contains("--simpler-ui") {
            try await renderSimplerUI(root: root, output: output)
            try JSONSerialization.data(withJSONObject: [
                "description": "Production Today, Library, Follow-ups, global Search, note editor, project detail, Recently Deleted and channel settings at 380 and 720 points.",
                "fixturePrivacy": "Fictional isolated archive and preferences; no personal data, clipboard access, network, permission requests or notification delivery.",
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("simpler-ui-renders.json"), options: .atomic)
            print("PASS: \(records.count) simpler native UI renders in light and dark appearance")
            return
        }

        if arguments.contains("--task-conversion") {
            try await renderTaskConversion(root: root, output: output)
            try JSONSerialization.data(withJSONObject: [
                "description": "Capture conversion in Detail, removal from Day and Week in Captions, and appearance in Tasks.",
                "fixturePrivacy": "Fictional isolated archive and theme preferences; no user content, clipboard reads, network or notification delivery.",
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("task-conversion-renders.json"), options: .atomic)
            print("PASS: \(records.count) native capture-to-task renders in light and dark appearance")
            return
        }

        if arguments.contains("--content-search") {
            try await renderContentSearch(root: root, output: output)
            try JSONSerialization.data(withJSONObject: [
                "description": "Local recognized-text search, capture-detail states and text-index settings in production views.",
                "fixturePrivacy": "Fictional isolated files and archive; no personal captures, network, clipboard reads, permissions or notifications.",
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("content-search-renders.json"), options: .atomic)
            print("PASS: \(records.count) local content-search renders in light and dark appearance")
            return
        }

        if robotPersonalityOnly {
            let manifest = try await verifyRobotPersonality(output: output)
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("robot-personality-renders.json"), options: .atomic)
            let screenshotCount = (manifest["screenshots"] as? [[String: Any]])?.count ?? 0
            print("PASS: \(screenshotCount) native 2x robot personality renders with raster, motion, Reduce Motion and cleanup checks")
            return
        }

        if arguments.contains("--release-ui") {
            try await renderReleaseUI(root: root, output: output)
            let robotPersonality = try await verifyRobotPersonality(output: output)
            try JSONSerialization.data(withJSONObject: [
                "description": "Refactored production screens at compact application sizes, in light and dark appearance, with selected 2x bitmap renders and native robot personality states.",
                "fixturePrivacy": "Fictional isolated archive and theme preferences; no clipboard access, network requests, notification delivery, or personal captures.",
                "robotPersonality": robotPersonality,
                "screenshots": records
            ], options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("release-ui-renders.json"), options: .atomic)
            print("PASS: \(records.count) release UI renders, including compact and 2x samples")
            return
        }

        if themeOnly {
            try await renderThemes(root: root, output: output, theme: renderTheme)
            let manifest: [String: Any] = [
                "description": "Production Settings, Daily and capture detail views rendered with six theme presets and a custom colour, in both appearances.",
                "fixturePrivacy": "Fictional local-only Core Data records and isolated theme preferences; no user captures, clipboard reads, network or notification scheduling.",
                "defaultLogicalSize": ["width": 380, "height": 430],
                "systemAppearanceChanged": false,
                "screenshots": records
            ]
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("theme-renders.json"), options: .atomic)
            print("PASS: \(records.count) native theme renders from isolated production views and persistent fixtures. Output: \(output.path)")
            return
        }

        if previewFitOnly {
            try await renderPreviewFit(root: root, output: output)
            let manifest: [String: Any] = [
                "description": "Production preview views rendered with deliberately tall and wide local fixtures. Four coloured corner markers must remain visible in every raster image and document thumbnail preview.",
                "fixturePrivacy": "Fictional local-only fixtures; no network, clipboard reads, notification permission prompts or user captures.",
                "documentDetail": "The native Quick Look viewport must fit its container and open the saved RTF original.",
                "documentThumbnail": "The calendar must display all four corners of the document's cached page thumbnail.",
                "PDFRasterLimitation": "PDFKit page tiles are omitted by NSView.cacheDisplay, including when the isolated test window is on screen. PDF renders verify surrounding layout only; page fitting requires separate native PDFView geometry checks.",
                "screenshots": records
            ]
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("preview-fit-renders.json"), options: .atomic)
            print("PASS: \(records.count) preview-fit renders; 16 image and thumbnail corner checks, 4 live RTF Quick Look checks, and 8 PDF layout checks. Output: \(output.path)")
            return
        }

        if arguments.contains("--weekly-empty") {
            let store = try CaptureStore(root: root.appendingPathComponent("EmptyWeek"))
            let state = AppState(store: store, previews: PreviewService(store: store),
                                 reminders: ReminderService(store: store, client: RenderNotificationClient()))
            for mode in ["light", "dark"] {
                state.filter = .all
                state.openDaily()
                try await snapshot(state, name: "weekly-entry-empty-daily", mode: mode, output: output, height: 290)
                state.selectTimelineMode(.weekly)
                guard state.route == .weekly, state.weeklyDays.count == 7,
                      state.weeklyVisibleDays.isEmpty, state.weeklyActiveDays.isEmpty else {
                    throw RenderError.message("Empty Weekly must retain all seven selected dates without rendering empty columns")
                }
                try await snapshot(state, name: "weekly-entry-empty-week", mode: mode, output: output, height: 560, width: 1440)
                state.filter = .tasks
                guard state.captionFilter == .all,
                      state.weeklyVisibleDays.isEmpty, state.weeklyActiveDays.isEmpty else {
                    throw RenderError.message("A saved Tasks filter must leave the empty Captions week unfiltered")
                }
                try await snapshot(state, name: "weekly-entry-empty-legacy-task-filter", mode: mode, output: output, height: 560, width: 1440)
            }
            try JSONSerialization.data(withJSONObject: ["screenshots": records,
                "fixturePrivacy": "Empty isolated archive; no personal captures, clipboard, network or notifications."],
                options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("weekly-entry-renders.json"), options: .atomic)
            print("PASS: \(records.count) compact Daily and column-free empty Week renders across both appearances")
            return
        }

        if arguments.contains("--recovery-guidance") {
            let store = try CaptureStore(root: root.appendingPathComponent("RecoveryGuidance"))
            let failedLink = try store.capture(text: "https://example.invalid/offline-reference")[0]
            failedLink.previewState = "unavailable"
            failedLink.previewError = "Website preview unavailable. The saved link is available."
            let pastTask = try store.createTask(text: "Revisit the studio reference")
            try store.update(pastTask, comment: "", reminderAt: Date().addingTimeInterval(-3600),
                             reminderTimeZoneID: TimeZone.current.identifier)
            pastTask.notificationState = "past"
            let futureTask = try store.createTask(text: "Review the colour samples", reminderAt: Date().addingTimeInterval(3600))
            futureTask.notificationState = "failed"
            try store.save()
            let state = AppState(store: store, previews: PreviewService(store: store),
                                 reminders: ReminderService(store: store, client: RenderNotificationClient()))
            for mode in ["light", "dark"] {
                state.openCapture(failedLink.id)
                try await snapshot(state, name: "recovery-preview-error", mode: mode, output: output)
                state.openCapture(pastTask.id, focus: "reminder")
                try await snapshot(state, name: "recovery-reminder-past", mode: mode, output: output, scrollToBottom: true)
                state.openCapture(futureTask.id, focus: "reminder")
                try await snapshot(state, name: "recovery-reminder-retry", mode: mode, output: output, scrollToBottom: true)
            }
            try JSONSerialization.data(withJSONObject: ["screenshots": records,
                "fixturePrivacy": "Fictional isolated archive; no clipboard, website fetches or notification scheduling.",
                "review": "Check preview failure explanation; expired reminders offer future-time guidance and no retry; failed future reminders retain retry."],
                options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("recovery-guidance-renders.json"), options: .atomic)
            print("PASS: \(records.count) recovery guidance renders in light and dark appearances")
            return
        }

        if arguments.contains("--capture-actions") {
            let store = try CaptureStore(root: root.appendingPathComponent("CaptureActions"))
            let today = Calendar.current.startOfDay(for: Date())
            func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: today)! }
            let note = try store.capture(text: "Review the workshop notes and keep the quiet violet details consistent across every reference board.", at: day(-3).addingTimeInterval(8 * 3600))[0]
            try store.update(note, comment: "A longer note to test the compact capture controls.", reminderAt: nil, reminderTimeZoneID: nil)
            let picture = try await store.importData(Self.fixturePNG(), filename: "Workshop materials and purple colour references.png", at: day(-2).addingTimeInterval(8 * 3600))
            try store.update(picture, comment: "Keep every original corner visible in the preview.", reminderAt: nil, reminderTimeZoneID: nil)
            let task = try store.createTask(text: "Review the studio reference collection before the afternoon workshop", reminderAt: Date().addingTimeInterval(3600), at: day(0).addingTimeInterval(8 * 3600))
            let completed = try store.createTask(text: "Finish collecting the workshop materials and reference documents", at: day(-1).addingTimeInterval(8 * 3600))
            try store.setTaskCompleted(completed, completed: true)
            let link = try store.capture(text: "https://example.invalid/workshop-references", at: day(-4).addingTimeInterval(8 * 3600))[0]
            link.title = "Workshop reference ideas with a deliberately long descriptive title"
            link.previewState = "ready"
            _ = try store.capture(text: "Saved the first draft of the workshop plan", at: day(-5).addingTimeInterval(8 * 3600))
            _ = try store.capture(text: "Gathered the first set of materials", at: day(-6).addingTimeInterval(8 * 3600))
            try store.save()
            let previews = PreviewService(store: store)
            previews.process([picture])
            let deadline = Date().addingTimeInterval(8)
            while picture.previewState == "loading" && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard picture.previewState == "ready" else { throw RenderError.message("Capture actions image preview did not finish") }
            let state = AppState(store: store, previews: previews,
                                 reminders: ReminderService(store: store, client: RenderNotificationClient()))
            let subjects: [(String, Capture, Date)] = [("note", note, day(-3)), ("media", picture, day(-2)),
                                                       ("task", task, day(0)), ("completed", completed, day(-1))]
            for mode in ["light", "dark"] {
                for (name, capture, selectedDay) in subjects {
                    state.openDaily()
                    state.selectedDay = selectedDay
                    try store.setMinimized(capture, minimized: false)
                    try await snapshot(state, name: "capture-actions-\(name)-expanded", mode: mode, output: output,
                                       height: CornerGeometry.dailyPanelHeight(for: state))
                    state.toggleMinimized(capture)
                    try await snapshot(state, name: "capture-actions-\(name)-minimized", mode: mode, output: output,
                                       height: CornerGeometry.dailyPanelHeight(for: state))
                    guard capture.isMinimized else { throw RenderError.message("Minimize action did not update production state") }
                }
                for capture in store.captures { try store.setMinimized(capture, minimized: false) }
                state.selectTimelineMode(.weekly)
                try await snapshot(state, name: "capture-actions-week-expanded", mode: mode, output: output, height: 560, width: 1440)
                for capture in store.captures { state.toggleMinimized(capture) }
                try await snapshot(state, name: "capture-actions-week-minimized", mode: mode, output: output, height: 560, width: 1440)
                try await snapshot(state, name: "capture-actions-week-narrow", mode: mode, output: output, height: 560, width: 900)
            }
            try JSONSerialization.data(withJSONObject: ["screenshots": records,
                "fixturePrivacy": "Fictional isolated archive; no clipboard, network contact, permission requests or notification scheduling.",
                "review": "Inspect long note, media, open and completed task cards before/after minimizing; action buttons, titles and time/status must remain readable; inspect full and narrow Week columns."],
                options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("capture-actions-renders.json"), options: .atomic)
            print("PASS: \(records.count) capture action renders in light and dark appearances")
            return
        }

        let store = try CaptureStore(root: root)
        let today = Calendar.current.startOfDay(for: Date())
        func receipt(_ hour: Int, _ minute: Int, dayOffset: Int = 0) -> Date {
            Calendar.current.date(byAdding: .day, value: dayOffset, to: today)!
                .addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
        }
        let before = try store.capture(text: "Morning desk reset", at: receipt(9, 12))[0]
        let match = try store.capture(text: "https://example.invalid/quiet-forms", at: receipt(9, 24))[0]
        match.title = "Quiet forms, thoughtful spaces"
        match.previewDescription = "A small collection of ideas for the studio."
        match.previewState = "ready"
        let after = try store.capture(text: "Try the warm grey palette", at: receipt(9, 31))[0]
        let sourceNote = try store.capture(text: "A passage from the studio brief.", at: receipt(11, 0),
            source: CaptureSource(filePath: "/Users/demo/Projects/Quiet Studio/Research/Studio brief.docx"))[0]
        let sourceDocument = try await store.importData(Data("Fictional studio workshop notes".utf8), filename: "Workshop notes.txt", at: receipt(11, 10),
            source: CaptureSource(filePath: "/Users/demo/Projects/Quiet Studio/Research/Workshop notes.txt"))
        let image = try await store.importData(Self.fixturePNG(), filename: "studio-materials.png", at: receipt(10, 5))
        image.title = "Studio materials"
        let completedTask = try store.createTask(text: "Collect the workshop references", reminderAt: Date().addingTimeInterval(3600),
            reminderTimeZoneID: TimeZone.current.identifier, at: receipt(12, 10))
        try store.setTaskCompleted(completedTask, completed: true)
        let activeTask = try store.createTask(text: "Review the studio brief", reminderAt: Date().addingTimeInterval(7200),
            reminderTimeZoneID: TimeZone.current.identifier, at: receipt(12, 20))
        let earlierBefore = try store.capture(text: "Drafted three layout options", at: receipt(14, 2, dayOffset: -2))[0]
        let earlier = try store.capture(text: "Keep the corner quiet and the materials simple.", at: receipt(14, 20, dayOffset: -2))[0]
        let earlierAfter = try store.capture(text: "Saved the final reference sheet", at: receipt(14, 39, dayOffset: -2))[0]
        try store.update(image, comment: "Use the soft violet as a small accent.", reminderAt: Date().addingTimeInterval(7200), reminderTimeZoneID: TimeZone.current.identifier)
        image.notificationState = "pending"
        try store.update(earlier, comment: "A useful reminder from the sketch session.", reminderAt: Date().addingTimeInterval(-3600), reminderTimeZoneID: TimeZone.current.identifier)
        earlier.notificationState = "past"
        try store.save()

        let previews = PreviewService(store: store)
        previews.process([image])
        let deadline = Date().addingTimeInterval(8)
        while image.previewState == "loading" && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard image.previewState == "ready" else { throw RenderError.message("Synthetic fixture thumbnail failed") }

        // Reopen the on-disk store to prove renders are driven by actual persistence.
        let reopened = try CaptureStore(root: root)
        guard reopened.captures.count == 11,
              let persistedImage = reopened.captures.first(where: { $0.id == image.id }),
              persistedImage.comment == image.comment else { throw RenderError.message("Real store relaunch verification failed") }
        let service = ReminderService(store: reopened, client: RenderNotificationClient())
        let state = AppState(store: reopened, previews: PreviewService(store: reopened), reminders: service)

        // Keep carryover fixtures separate so the ordinary empty and search renders stay meaningful.
        let carryoverRoot = root.appendingPathComponent("Carryover", isDirectory: true)
        let carryoverStore = try CaptureStore(root: carryoverRoot)
        let carriedTask = try carryoverStore.createTask(text: "Finish the workshop outline", at: receipt(16, 45, dayOffset: -2))
        let oldCompletedTask = try carryoverStore.createTask(text: "Send the finished reference sheet", at: receipt(14, 10, dayOffset: -1))
        try carryoverStore.setTaskCompleted(oldCompletedTask, completed: true)
        let todayTask = try carryoverStore.createTask(text: "Review the new colour samples", at: receipt(12, 20))
        let todayNote = try carryoverStore.capture(text: "A softer violet for the studio wall.", at: receipt(13, 5))[0]
        let carryoverReopened = try CaptureStore(root: carryoverRoot)
        let carryoverState = AppState(store: carryoverReopened, previews: PreviewService(store: carryoverReopened),
            reminders: ReminderService(store: carryoverReopened, client: RenderNotificationClient()))
        carryoverState.openDaily()
        carryoverState.selectedDay = today
        guard carryoverState.dailyCaptures.map(\.id) == [carriedTask.id, todayNote.id, todayTask.id],
              carryoverState.isTaskAtTop(carryoverState.dailyCaptures[0]),
              !carryoverState.dailyCaptures.contains(where: { $0.id == oldCompletedTask.id }) else {
            throw RenderError.message("Carryover render fixture must show the old unfinished task first and exclude the old completed task")
        }
        guard carryoverState.dailyCaptureSnapshot.captures.map(\.id) == [todayNote.id] else {
            throw RenderError.message("Captions must omit carried and same-day tasks")
        }

        // A reminder replaces daily carryover. Keep these receipts on distinct
        // local dates so the before, due and after boards prove the selection rule.
        let reminderDaysRoot = root.appendingPathComponent("ReminderDays", isDirectory: true)
        let reminderDaysStore = try CaptureStore(root: reminderDaysRoot)
        let unscheduledTask = try reminderDaysStore.createTask(text: "Finish the workshop outline", at: receipt(9, 0, dayOffset: -3))
        let reminderTask = try reminderDaysStore.createTask(text: "Review the scheduled studio brief", at: receipt(10, 0, dayOffset: -3))
        try reminderDaysStore.update(reminderTask, comment: "", reminderAt: receipt(14, 0, dayOffset: -1),
            reminderTimeZoneID: TimeZone.current.identifier)
        let reminderBeforeNote = try reminderDaysStore.capture(text: "Collected a few colour references.", at: receipt(11, 0, dayOffset: -2))[0]
        let reminderDayNote = try reminderDaysStore.capture(text: "Saved the latest studio sketch.", at: receipt(11, 0, dayOffset: -1))[0]
        let reminderAfterNote = try reminderDaysStore.capture(text: "A softer violet for the studio wall.", at: receipt(11, 0))[0]
        let reminderDaysReopened = try CaptureStore(root: reminderDaysRoot)
        let reminderDaysState = AppState(store: reminderDaysReopened, previews: PreviewService(store: reminderDaysReopened),
            reminders: ReminderService(store: reminderDaysReopened, client: RenderNotificationClient()))
        reminderDaysState.openDaily()
        reminderDaysState.selectedDay = receipt(0, 0, dayOffset: -3)
        guard reminderDaysState.dailyCaptures.map(\.id) == [reminderTask.id, unscheduledTask.id],
              reminderDaysState.dailyCaptures.allSatisfy({ !reminderDaysState.isTaskAtTop($0) }) else {
            throw RenderError.message("A task with a later reminder must remain an ordinary creation-day record")
        }
        let reminderDayCases: [(name: String, offset: Int, expected: [UUID], promoted: Set<UUID>, captionID: UUID)] = [
            ("daily-reminder-before", -2, [unscheduledTask.id, reminderBeforeNote.id], [unscheduledTask.id], reminderBeforeNote.id),
            ("daily-reminder-day", -1, [reminderTask.id, unscheduledTask.id, reminderDayNote.id], [reminderTask.id, unscheduledTask.id], reminderDayNote.id),
            ("daily-reminder-after", 0, [unscheduledTask.id, reminderAfterNote.id], [unscheduledTask.id], reminderAfterNote.id)
        ]

        let weeklyRoot = root.appendingPathComponent("Weekly", isDirectory: true)
        let weeklyStore = try CaptureStore(root: weeklyRoot)
        let weeklyTitles = ["A quieter workspace", "Notes from the first sketch", "Simplify the morning routine",
                            "Material samples to revisit", "Keep the layout light", "A few finishing details", "Ready for the next workshop"]
        for (index, title) in weeklyTitles.enumerated() {
            let capture = try weeklyStore.capture(text: title, at: receipt(9 + index, 12, dayOffset: index - 6))[0]
            if index == 1 {
                try weeklyStore.update(capture, comment: "Leave more breathing room around the edges.", reminderAt: nil, reminderTimeZoneID: nil)
            }
        }
        let weeklyLink = try weeklyStore.capture(text: "https://example.invalid/studio-inspiration", at: receipt(16, 10, dayOffset: -6))[0]
        weeklyLink.title = "Studio inspiration"
        _ = try await weeklyStore.importData(Data("Fictional workshop plan".utf8), filename: "Workshop plan.txt", at: receipt(14, 30, dayOffset: -4))
        let weeklyImage = try await weeklyStore.importData(Self.fixturePNG(), filename: "Material palette.png", at: receipt(16, 20, dayOffset: -3))
        let weeklyCompleted = try weeklyStore.createTask(text: "Collect the references", at: receipt(12, 10, dayOffset: -5))
        try weeklyStore.setTaskCompleted(weeklyCompleted, completed: true)
        let weeklyScheduled = try weeklyStore.createTask(text: "Review the workshop plan", at: receipt(11, 40, dayOffset: -2))
        try weeklyStore.update(weeklyScheduled, comment: "Bring the colour samples.", reminderAt: receipt(16, 0), reminderTimeZoneID: TimeZone.current.identifier)
        _ = try weeklyStore.createTask(text: "Finish the final outline", at: receipt(17, 10, dayOffset: -1))
        try weeklyStore.save()
        let weeklyPreviews = PreviewService(store: weeklyStore)
        weeklyPreviews.process([weeklyImage])
        let weeklyDeadline = Date().addingTimeInterval(8)
        while weeklyImage.previewState == "loading" && Date() < weeklyDeadline { try await Task.sleep(for: .milliseconds(20)) }
        guard weeklyImage.previewState == "ready" else { throw RenderError.message("Weekly fixture thumbnail failed") }
        let weeklyReopened = try CaptureStore(root: weeklyRoot)
        let weeklyState = AppState(store: weeklyReopened, previews: PreviewService(store: weeklyReopened),
            reminders: ReminderService(store: weeklyReopened, client: RenderNotificationClient()))

        for mode in ["light", "dark"] {
            weeklyState.selectedDay = today
            weeklyState.openWeekly()
            weeklyState.filter = .all
            weeklyState.weeklyExpansionDirection = mode == "light" ? .right : .left
            let weeklyCaptions = weeklyState.weeklyCaptureSnapshot
            guard weeklyState.weeklyDays.count == 7,
                  weeklyCaptions.visibleDays.count == 7,
                  weeklyCaptions.visibleCaptures.allSatisfy({ !$0.isTask }) else {
                throw RenderError.message("Weekly overview must contain seven populated days without task cards")
            }
            try await snapshot(weeklyState, name: "weekly-populated", mode: mode, output: output, height: 560, width: 1440)
            try await snapshot(weeklyState, name: "weekly-narrow", mode: mode, output: output, height: 560, width: 800)
            weeklyState.filter = .tasks
            guard weeklyState.captionFilter == .all,
                  weeklyState.weeklyCaptureSnapshot.visibleCaptures.map(\.id) == weeklyCaptions.visibleCaptures.map(\.id) else {
                throw RenderError.message("A saved Tasks filter must leave weekly Captions unchanged")
            }
            try await snapshot(weeklyState, name: "weekly-legacy-task-filter", mode: mode, output: output, height: 560, width: 1440)
            weeklyState.filter = .all
            weeklyState.weekEndingDay = receipt(0, 0, dayOffset: -14)
            guard weeklyState.weeklyDays.count == 7, weeklyState.weeklyVisibleDays.isEmpty, weeklyState.weeklyActiveDays.isEmpty else {
                throw RenderError.message("Historical empty week must retain its selection without rendering empty columns")
            }
            try await snapshot(weeklyState, name: "weekly-empty", mode: mode, output: output, height: 560, width: 1440)
            try await snapshot(carryoverState, name: "daily-captions-omit-carried-tasks", mode: mode, output: output)
            for fixture in reminderDayCases {
                reminderDaysState.selectedDay = receipt(0, 0, dayOffset: fixture.offset)
                reminderDaysState.dailyScrollID = nil
                guard reminderDaysState.dailyCaptures.map(\.id) == fixture.expected,
                      Set(reminderDaysState.dailyCaptures.filter { reminderDaysState.isTaskAtTop($0) }.map(\.id)) == fixture.promoted else {
                    throw RenderError.message("Reminder-day membership or task promotion failed for \(fixture.name)")
                }
                guard reminderDaysState.dailyCaptureSnapshot.captures.map(\.id) == [fixture.captionID] else {
                    throw RenderError.message("Captions must show only the note for \(fixture.name)")
                }
                try await snapshot(reminderDaysState, name: fixture.name, mode: mode, output: output)
            }
            state.status = nil
            state.selectedDay = today
            state.filter = .all
            state.route = .daily
            state.dailyScrollID = nil
            let dailyCaptions = state.dailyCaptureSnapshot.captures
            guard !dailyCaptions.isEmpty, dailyCaptions.allSatisfy({ !$0.isTask }) else {
                throw RenderError.message("Daily Captions must render fixture captions without task cards")
            }
            try await snapshot(state, name: "daily-populated", mode: mode, output: output)

            state.reportCaptureResult([], errors: ["This item did not provide readable content."])
            try await snapshot(state, name: "daily-capture-error", mode: mode, output: output)
            state.status = AppStatusMessage(text: "Reminder saved. Enable DaBin notifications in System Settings to receive alerts.", severity: .warning)
            try await snapshot(state, name: "daily-reminder-warning", mode: mode, output: output)
            state.status = nil

            state.filter = .text
            state.dailyScrollID = nil
            let textCaptions = state.dailyCaptureSnapshot.captures
            guard !textCaptions.isEmpty, textCaptions.allSatisfy({ $0.kind == .text }) else {
                throw RenderError.message("Text filter must show only copied or pasted plain-text captures")
            }
            try await snapshot(state, name: "daily-text", mode: mode, output: output)

            state.filter = .media
            state.dailyScrollID = nil
            try await snapshot(state, name: "daily-media", mode: mode, output: output)

            state.filter = .files
            state.dailyScrollID = nil
            try await snapshot(state, name: "daily-files", mode: mode, output: output)

            state.filter = .tasks
            state.dailyScrollID = nil
            guard state.captionFilter == .all,
                  state.dailyCaptureSnapshot.captures.map(\.id) == dailyCaptions.map(\.id) else {
                throw RenderError.message("A saved Tasks filter must leave Daily Captions unchanged")
            }
            try await snapshot(state, name: "daily-legacy-task-filter", mode: mode, output: output)
            state.route = .search
            state.query = "studio brief"
            state.searchScrollID = nil
            guard state.searchGroups.flatMap(\.entries).filter(\.isMatch).map(\.id) == [activeTask.id] else {
                throw RenderError.message("Task search must exclude ordinary text matches while retaining context")
            }
            try await snapshot(state, name: "search-tasks", mode: mode, output: output)
            state.route = .daily

            state.filter = .all
            state.selectedDay = Calendar.current.date(byAdding: .day, value: -1, to: today)!
            state.dailyScrollID = nil
            try await snapshot(state, name: "daily-empty", mode: mode, output: output)
            try await snapshot(state, name: "daily-empty-compact", mode: mode, output: output, height: 290)

            state.route = .search
            state.query = "quiet"
            state.filter = .all
            state.showSearchContext = true
            state.searchScrollID = nil
            let groups = state.searchGroups
            guard groups.count == 2,
                  groups.contains(where: { Set($0.entries.map(\.id)) == Set([before.id, match.id, after.id]) }),
                  groups.contains(where: { Set($0.entries.map(\.id)) == Set([earlierBefore.id, earlier.id, earlierAfter.id]) }) else {
                throw RenderError.message("Contextual search did not return the two expected matching days and neighbors")
            }
            try await snapshot(state, name: "search-context-top", mode: mode, output: output)
            state.searchScrollID = after.id
            try await snapshot(state, name: "search-context-after", mode: mode, output: output, scrollToBottom: true)
            state.showSearchContext = false

            state.openCapture(image.id)
            try await snapshot(state, name: "detail-top", mode: mode, output: output)
            state.detailFocus = "comment"
            try await snapshot(state, name: "detail-comment-reminder", mode: mode, output: output)

            state.openCapture(sourceNote.id)
            try await snapshot(state, name: "detail-text-source", mode: mode, output: output)
            state.openCapture(sourceDocument.id)
            try await snapshot(state, name: "detail-document-source", mode: mode, output: output, scrollToBottom: true)
            state.openCapture(before.id)
            try await snapshot(state, name: "detail-source-unavailable", mode: mode, output: output)

            state.openCapture(activeTask.id)
            try await snapshot(state, name: "detail-task-active", mode: mode, output: output)
            state.openCapture(completedTask.id)
            try await snapshot(state, name: "detail-task-completed", mode: mode, output: output)

            state.openNewTask()
            state.newTaskDraft.text = "Prepare the next workshop"
            try await snapshot(state, name: "new-task", mode: mode, output: output, height: 310)
            state.newTaskDraft.reminderEnabled = true
            try await snapshot(state, name: "new-task-reminder", mode: mode, output: output, height: 370)
            state.cancelNewTask()

            state.route = .reminders
            try await snapshot(state, name: "reminders", mode: mode, output: output)
            state.route = .settings
            try await snapshot(state, name: "settings", mode: mode, output: output)
        }
        let robotMotion = try await verifyRobotMotion(output: output)
        let robotPersonality = try await verifyRobotPersonality(output: output)
        let manifest: [String: Any] = [
            "description": "Native NSHostingView renders of production BoardView, AppState and services backed by a real isolated Core Data store. These are native-view renders, not screen captures.",
            "fixturePrivacy": "Fictional local-only fixtures; no network, clipboard reads, permission prompts or notification scheduling.",
            "defaultLogicalSize": ["width": 380, "height": 500],
            "systemAppearanceChanged": false,
            "robotMotion": robotMotion,
            "robotPersonality": robotPersonality,
            "screenshots": records
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("native-view-renders.json"), options: .atomic)
        print("PASS: \(records.count) native-view renders from real persistent fixtures, including compact 380 × 290 points. Output: \(output.path)")
    }

    /// Compare actual rasterized production-view frames rather than animation constants.
    /// The inactive check keeps the hosting view mounted to exercise a hidden panel's lifecycle.
    private func verifyRobotMotion(output: URL) async throws -> [String: Any] {
        let state = BoredRobotMotionState()
        let hosting = NSHostingView(rootView: RobotMotionFixture(state: state))
        hosting.frame = NSRect(x: 0, y: 0, width: 128, height: 156)
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 128, height: 156),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        retainedWindows.append(window)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            retainedWindows.removeAll { $0 === window }
        }
        window.orderFront(nil)

        func frame(_ name: String) throws -> Data {
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 156,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let bytes = bitmap.bitmapData else {
                throw RenderError.message("Could not allocate robot motion frame")
            }
            let byteCount = bitmap.bytesPerRow * bitmap.pixelsHigh
            bytes.initialize(repeating: 0, count: byteCount)
            bitmap.size = NSSize(width: 128, height: 156)
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw RenderError.message("Could not encode robot motion frame")
            }
            try png.write(to: output.appendingPathComponent("native-robot-\(name).png"), options: .atomic)
            return Data(bytes: bytes, count: byteCount)
        }
        func changedBytes(_ first: Data, _ second: Data) -> Int {
            zip(first, second).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        }

        try await Task.sleep(for: .milliseconds(250))
        let activeBefore = try frame("active-before")
        try await Task.sleep(for: .milliseconds(1500))
        let activeAfter = try frame("active-after")
        let activeChange = changedBytes(activeBefore, activeAfter)
        let systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard activeBefore.filter({ $0 != 0 }).count > 1000 else {
            throw RenderError.message("The canonical native empty-state robot did not render")
        }
        if systemReduceMotion {
            guard activeChange == 0 else {
                throw RenderError.message("The active bored robot moved while macOS Reduce Motion was enabled")
            }
        } else if activeChange <= 20 {
            throw RenderError.message("The active bored robot did not visibly animate across 1.5 seconds (\(activeChange) changed raster bytes)")
        }

        state.isActive = false
        try await Task.sleep(for: .milliseconds(200))
        let inactiveBefore = try frame("inactive-before")
        try await Task.sleep(for: .milliseconds(700))
        let inactiveAfter = try frame("inactive-after")
        let inactiveChange = changedBytes(inactiveBefore, inactiveAfter)
        guard inactiveChange == 0 else {
            throw RenderError.message("The hidden/inactive bored robot kept changing (\(inactiveChange) raster bytes)")
        }

        print("PASS: Canonical native robot rendered; active motion changed \(activeChange) raster bytes; inactive changed 0 bytes.")
        return ["canonicalNativeArtwork": true, "activeChangedBytes": activeChange,
            "activeIntervalSeconds": 1.5, "inactiveChangedBytes": inactiveChange,
            "staticIntervalSeconds": 0.7,
            "systemReduceMotionEnabled": systemReduceMotion,
            "reduceMotionVerification": systemReduceMotion ? "Verified static with current system setting." : "Code review only: macOS accessibilityReduceMotion is a read-only environment value; system preferences are not changed by QA.",
            "description": "Raster comparison of the production BoredRobotView; mounted inactive state remains static."]
    }

    /// Render the transient native robot itself. Each semantic state is allowed to
    /// settle onto its model-layer pose before capture, so these 2x artifacts are
    /// deterministic and do not depend on sampling an animation at a lucky frame.
    /// A separate digest pair proves that the live keyframes visibly move.
    private func verifyRobotPersonality(output: URL) async throws -> [String: Any] {
        let logicalSize = NSSize(width: 72, height: 88)
        let pixelScale = 2
        var reduceMotionEnabled = false
        let character = RobotCharacterView(frame: NSRect(origin: .zero, size: logicalSize),
                                           reduceMotion: { reduceMotionEnabled })
        character.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000,
                                                   width: logicalSize.width, height: logicalSize.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = character
        retainedWindows.append(window)
        defer {
            character.stopMotion()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            retainedWindows.removeAll { $0 === window }
        }
        window.orderFront(nil)

        func changedBytes(_ first: Data, _ second: Data) -> Int {
            zip(first, second).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        }

        @discardableResult
        func frame(_ name: String? = nil, presentation: Bool = false,
                   background: NSColor? = nil) throws -> Data {
            character.layoutSubtreeIfNeeded()
            character.displayIfNeeded()
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: Int(logicalSize.width) * pixelScale,
                    pixelsHigh: Int(logicalSize.height) * pixelScale,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0),
                  let bytes = bitmap.bitmapData else {
                throw RenderError.message("Could not allocate a 2x robot personality frame")
            }
            let byteCount = bitmap.bytesPerRow * bitmap.pixelsHigh
            bytes.initialize(repeating: 0, count: byteCount)
            bitmap.size = logicalSize
            if presentation {
                guard let context = NSGraphicsContext(bitmapImageRep: bitmap),
                      let renderedLayer = character.layer?.presentation() ?? character.layer else {
                    throw RenderError.message("Could not create a native presentation-layer robot frame")
                }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                // bitmap.size is set before context creation, so AppKit already
                // supplies the logical-to-pixel transform. Scaling again crops it.
                if let background {
                    context.cgContext.setFillColor(background.cgColor)
                    context.cgContext.fill(CGRect(origin: .zero, size: logicalSize))
                }
                renderedLayer.render(in: context.cgContext)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                character.cacheDisplay(in: character.bounds, to: bitmap)
            }
            let raster = Data(bytes: bytes, count: byteCount)
            if let name {
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw RenderError.message("Could not encode the 2x \(name) robot frame")
                }
                try png.write(to: output.appendingPathComponent("native-robot-personality-\(name)@2x.png"),
                              options: .atomic)
            }
            return raster
        }

        func resetVisibleRobot() async throws {
            character.send(.hide)
            character.send(.reveal(.top))
            try await Task.sleep(for: .milliseconds(360))
            guard character.mood == .idle else {
                throw RenderError.message("Robot did not settle into idle after its top entrance")
            }
        }

        let curiousPoint = CGPoint(x: 0.82, y: -0.64)
        let states: [(name: String, event: RobotMotionEvent?, expected: RobotMood, settleMS: Int)] = [
            ("idle", nil, .idle, 30),
            ("curious", .hover(true, pointer: curiousPoint), .curious(pointer: curiousPoint), 230),
            ("hungry", .acceptedDrag(true), .hungry, 280),
            ("digesting", .saving(true), .digesting, 760),
            ("delighted", .result(.success), .delighted, 740),
            ("partial", .result(.partialSuccess), .partialSuccess, 580),
            ("puzzled", .result(.failure), .puzzled, 520)
        ]
        var stateRasters: [String: Data] = [:]
        for state in states {
            try await resetVisibleRobot()
            if let event = state.event { character.send(event) }
            try await Task.sleep(for: .milliseconds(state.settleMS))
            guard character.mood == state.expected else {
                throw RenderError.message("Robot personality state \(state.name) did not reach its expected mood")
            }
            let raster = try frame(state.name)
            guard raster.filter({ $0 != 0 }).count > 3_000 else {
                throw RenderError.message("The 2x \(state.name) robot render is blank or nearly blank")
            }
            stateRasters[state.name] = raster
        }

        guard let idleRaster = stateRasters["idle"] else {
            throw RenderError.message("Idle robot personality render is missing")
        }
        var changedFromIdle: [String: Int] = [:]
        for state in states where state.name != "idle" {
            guard let raster = stateRasters[state.name] else {
                throw RenderError.message("Robot personality render is missing for \(state.name)")
            }
            let changed = changedBytes(idleRaster, raster)
            guard changed > 20 else {
                throw RenderError.message("The \(state.name) robot is not visibly distinct from idle (\(changed) changed bytes)")
            }
            changedFromIdle[state.name] = changed
        }
        guard Set(stateRasters.values).count == states.count else {
            throw RenderError.message("Two semantic robot moods produced identical 2x raster output")
        }

        // Sample the real digest animation twice. This supplements the settled,
        // deterministic state renders without making them timing dependent.
        try await resetVisibleRobot()
        character.send(.saving(true))
        try await Task.sleep(for: .milliseconds(90))
        let digestMotionA = try frame("digest-motion-a", presentation: true)
        try await Task.sleep(for: .milliseconds(260))
        let digestMotionB = try frame("digest-motion-b", presentation: true)
        let digestMotionChange = changedBytes(digestMotionA, digestMotionB)
        guard digestMotionChange > 40 else {
            throw RenderError.message("Digest keyframes did not visibly move across two 2x frames (\(digestMotionChange) changed bytes)")
        }

        // The accessibility path keeps expressions but removes repeated and
        // positional motion. It must neither schedule ambient work nor drift.
        character.send(.hide)
        reduceMotionEnabled = true
        character.send(.reveal(.top))
        character.send(.result(.success))
        try await Task.sleep(for: .milliseconds(40))
        guard character.mood == .delighted, !character.hasActiveAmbientMotion else {
            throw RenderError.message("Reduce Motion did not retain the delighted expression without ambient work")
        }
        let reducedBefore = try frame("reduced-motion-delighted")
        try await Task.sleep(for: .milliseconds(500))
        let reducedAfter = try frame()
        let reducedMotionChange = changedBytes(reducedBefore, reducedAfter)
        guard reducedMotionChange == 0 else {
            throw RenderError.message("Reduce Motion robot drifted by \(reducedMotionChange) raster bytes")
        }

        // Cleanup is verified while the view remains mounted, matching a hidden
        // transient panel whose AppKit view has not yet been released.
        character.stopMotion()
        try await Task.sleep(for: .milliseconds(40))
        guard character.mood == .hidden, !character.hasActiveAmbientMotion else {
            throw RenderError.message("Robot cleanup retained visible state or ambient work")
        }
        let cleanupBefore = try frame()
        try await Task.sleep(for: .milliseconds(400))
        let cleanupAfter = try frame()
        let cleanupChange = changedBytes(cleanupBefore, cleanupAfter)
        guard cleanupChange == 0 else {
            throw RenderError.message("Stopped robot kept changing by \(cleanupChange) raster bytes")
        }

        // Every automatic-capture reaction is sampled from its real presentation
        // timeline against representative light and dark desktop colors. The
        // same transparent native view is used in production; the backing colors
        // exist only to verify that the outlined robot and cues remain readable.
        reduceMotionEnabled = false
        let lightBackground = NSColor(calibratedWhite: 0.94, alpha: 1)
        let darkBackground = NSColor(calibratedWhite: 0.075, alpha: 1)
        var celebrationRasters: [AutoCaptureRobotReaction: Data] = [:]
        var celebrationScreenshots: [[String: Any]] = []
        for reaction in AutoCaptureRobotReaction.eatingReactions {
            character.stopMotion()
            let performance = AutoCaptureRobotPerformance.make(reaction: reaction,
                                                                variation: .standard,
                                                                entrance: .top,
                                                                reduceMotion: false)
            guard let reactionPhase = performance.phases.first(where: {
                if case .eating = $0.kind { return true }
                return false
            }) else {
                throw RenderError.message("Missing reaction phase for \(reaction.rawValue)")
            }
            character.playAutoCaptureCelebration(performance)
            try await Task.sleep(for: .seconds(reactionPhase.startTime + reactionPhase.duration * 0.58))
            guard character.currentAutoCaptureReaction == reaction,
                  !character.hasActiveAmbientMotion else {
                throw RenderError.message("\(reaction.rawValue) did not retain its automatic reaction state")
            }
            let lightName = "auto-\(reaction.rawValue)-light"
            let darkName = "auto-\(reaction.rawValue)-dark"
            let light = try frame(lightName, presentation: true, background: lightBackground)
            let dark = try frame(darkName, presentation: true, background: darkBackground)
            guard changedBytes(light, dark) > 1_000 else {
                throw RenderError.message("\(reaction.rawValue) did not render distinctly on light and dark backgrounds")
            }
            celebrationRasters[reaction] = light
            for (name, appearance) in [(lightName, "light"), (darkName, "dark")] {
                celebrationScreenshots.append([
                    "file": "native-robot-personality-\(name)@2x.png",
                    "semanticState": reaction.rawValue,
                    "appearance": appearance,
                    "logicalWidth": Int(logicalSize.width), "logicalHeight": Int(logicalSize.height),
                    "pixelWidth": Int(logicalSize.width) * pixelScale,
                    "pixelHeight": Int(logicalSize.height) * pixelScale, "pixelScale": pixelScale,
                    "renderMethod": "Timed native Core Animation presentation frame rendered directly at 2x over a QA-only backing color"
                ])
            }
        }
        guard celebrationRasters.count == AutoCaptureRobotReaction.eatingReactions.count,
              Set(celebrationRasters.values).count == AutoCaptureRobotReaction.eatingReactions.count else {
            throw RenderError.message("Automatic capture reactions did not produce ten distinct eating rasters")
        }

        // A phase strip makes the island relationship reviewable: eye-first
        // anticipation, spring entrance, success reaction and upward retreat.
        character.stopMotion()
        let phasePerformance = AutoCaptureRobotPerformance.make(reaction: .peekAndWink,
                                                                variation: .standard,
                                                                entrance: .top,
                                                                reduceMotion: false)
        character.playAutoCaptureCelebration(phasePerformance)
        let phaseStartTime = CACurrentMediaTime()
        var phaseRasters: [Data] = []
        var phaseScreenshots: [[String: Any]] = []
        for phase in phasePerformance.phases {
            let sampleTime = phase.startTime + phase.duration * 0.58
            try await Task.sleep(for: .seconds(max(0, sampleTime - (CACurrentMediaTime() - phaseStartTime))))
            let name = "auto-phase-\(phase.kind.id)"
            phaseRasters.append(try frame(name, presentation: true, background: darkBackground))
            phaseScreenshots.append([
                "file": "native-robot-personality-\(name)@2x.png",
                "semanticState": phase.kind.id,
                "appearance": "dark",
                "logicalWidth": Int(logicalSize.width), "logicalHeight": Int(logicalSize.height),
                "pixelWidth": Int(logicalSize.width) * pixelScale,
                "pixelHeight": Int(logicalSize.height) * pixelScale, "pixelScale": pixelScale,
                "renderMethod": "Timed native phase presentation frame rendered directly at 2x"
            ])
        }
        guard Set(phaseRasters).count == phaseRasters.count else {
            throw RenderError.message("Anticipation, entrance, eating, reaction and exit phase renders are not distinct")
        }

        // The accessibility sequence keeps one static cropped peek while its
        // check is visible. Two samples during the hold must have identical
        // pixels, proving that no travel, bounce, spin or particles continue.
        character.stopMotion()
        reduceMotionEnabled = true
        let reducedPerformance = AutoCaptureRobotPerformance.make(reaction: .confettiSneeze,
                                                                  variation: .standard,
                                                                  entrance: .top,
                                                                  reduceMotion: true)
        character.playAutoCaptureCelebration(reducedPerformance)
        // Sample well inside the static success-check hold (0.15...0.47s).
        // Rendering two named fixtures can be slower on a loaded machine, so
        // comparing after those writes risks crossing the intentional fade.
        try await Task.sleep(for: .milliseconds(230))
        let reducedAutoBefore = try frame("auto-reduced-check-light", presentation: true,
                                          background: lightBackground)
        try await Task.sleep(for: .milliseconds(20))
        let reducedAutoAfter = try frame(presentation: true, background: lightBackground)
        let reducedAutoChange = changedBytes(reducedAutoBefore, reducedAutoAfter)
        guard reducedAutoChange == 0, !character.hasActiveAmbientMotion else {
            throw RenderError.message("Reduced automatic confirmation moved by \(reducedAutoChange) bytes or started ambient work")
        }
        let reducedAutoDark = try frame("auto-reduced-check-dark", presentation: true,
                                        background: darkBackground)
        guard changedBytes(reducedAutoBefore, reducedAutoDark) > 1_000 else {
            throw RenderError.message("Reduced automatic success check is not readable across backing colors")
        }

        character.stopMotion()
        try await Task.sleep(for: .milliseconds(40))
        let automaticCleanupBefore = try frame()
        try await Task.sleep(for: .milliseconds(320))
        let automaticCleanupAfter = try frame()
        let automaticCleanupChange = changedBytes(automaticCleanupBefore, automaticCleanupAfter)
        guard automaticCleanupChange == 0, character.currentAutoCaptureReaction == nil,
              !character.hasActiveAmbientMotion else {
            throw RenderError.message("Automatic celebration cleanup retained movement or state")
        }

        // Render the complete production popup as a final composition check:
        // transparent panel, physical island lip, robot, success cue and ×3 burst.
        let syntheticIsland = CGRect(x: 690, y: 950, width: 132, height: 32)
        let islandScreen = AutoCaptureRobotScreen(
            displayID: 7,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
            safeAreaTop: 32,
            isBuiltIn: true,
            cameraIslandRect: syntheticIsland
        )
        let presenter = AutoCaptureRobotPresenter(dismissDelay: 5,
                                                   primaryScreen: { islandScreen },
                                                   reduceMotion: { false },
                                                   reactionDeck: AutoCaptureRobotReactionDeck(seed: 0xDA_B1_11))
        defer { presenter.shutdown() }
        guard presenter.present(additionalCaptureCount: 1),
              presenter.present(additionalCaptureCount: 2),
              presenter.badgeText == "×3",
              presenter.performanceStartCount == 1,
              let popupPerformance = presenter.currentPerformance,
              let popupReaction = popupPerformance.phases.first(where: {
                  if case .eating = $0.kind { return true }
                  return false
              }), let popupContent = presenter.panel.contentView else {
            throw RenderError.message("Could not compose the production camera-island burst popup")
        }
        try await Task.sleep(for: .seconds(popupReaction.startTime + popupReaction.duration * 0.58))
        popupContent.layoutSubtreeIfNeeded()

        let popupLogicalSize = AutoCaptureRobotGeometry.panelSize
        func popupRaster(content: NSView, logicalSize: CGSize,
                         name: String, background: NSColor) throws -> Data {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: Int(logicalSize.width) * pixelScale,
                    pixelsHigh: Int(logicalSize.height) * pixelScale,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0),
                  let bytes = bitmap.bitmapData else {
                throw RenderError.message("Could not allocate the 2x camera-island popup render")
            }
            let byteCount = bitmap.bytesPerRow * bitmap.pixelsHigh
            bytes.initialize(repeating: 0, count: byteCount)
            bitmap.size = logicalSize
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap),
                  let renderedLayer = content.layer?.presentation() ?? content.layer else {
                throw RenderError.message("Could not create the 2x camera-island popup context")
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            // AppKit derives the 2x transform from bitmap.size above.
            context.cgContext.setFillColor(background.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: logicalSize))
            renderedLayer.render(in: context.cgContext)
            NSGraphicsContext.restoreGraphicsState()
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw RenderError.message("Could not encode the 2x camera-island popup render")
            }
            try png.write(to: output.appendingPathComponent("native-auto-capture-island-\(name)@2x.png"),
                          options: .atomic)
            return Data(bytes: bytes, count: byteCount)
        }
        let islandLight = try popupRaster(content: popupContent, logicalSize: popupLogicalSize,
                                          name: "burst-light", background: lightBackground)
        let islandDark = try popupRaster(content: popupContent, logicalSize: popupLogicalSize,
                                         name: "burst-dark", background: darkBackground)
        guard changedBytes(islandLight, islandDark) > 2_000,
              presenter.panel.ignoresMouseEvents,
              presenter.panel.sharingType == .none,
              !presenter.panel.isKeyWindow,
              !presenter.panel.isMainWindow else {
            throw RenderError.message("Camera-island burst popup lost contrast, focus safety or capture exclusion")
        }

        // A separate Reduce Motion presentation gives the named/color placard a
        // deterministic model-layer pose. The full production content tree is
        // captured at its actual Quiet Orbit size so the sign cannot be cropped
        // out by the older compact burst samples above.
        let projectSignColor = ProjectColorChoice.nsColor(for: Self.selectedProjectFixtureColorHex)
        let projectPresenter = AutoCaptureRobotPresenter(
            dismissDelay: 5,
            primaryScreen: { islandScreen },
            reduceMotion: { true },
            reactionDeck: AutoCaptureRobotReactionDeck(seed: 0xDA_B1_12)
        )
        defer { projectPresenter.shutdown() }
        guard projectPresenter.present(
                additionalCaptureCount: 1,
                projectName: Self.selectedProjectFixtureName,
                projectColor: projectSignColor
              ),
              projectPresenter.currentProjectName == Self.selectedProjectFixtureName,
              projectPresenter.projectSignIsVisible,
              projectPresenter.projectSignWaveCount == 1,
              projectPresenter.projectSignLastUpdateReducedMotion,
              !projectPresenter.projectSignHasActiveWave,
              let projectContent = projectPresenter.panel.contentView else {
            throw RenderError.message("Could not compose the deterministic named project-sign popup")
        }
        try await Task.sleep(for: .milliseconds(360))
        projectContent.layoutSubtreeIfNeeded()
        let projectPopupLogicalSize = projectContent.bounds.size
        guard projectPopupLogicalSize.width > 0, projectPopupLogicalSize.height > 0,
              let projectSignView = projectContent.subviews.first(where: { view in
                  !view.isHidden && view.subviews.contains(where: {
                      ($0 as? NSTextField)?.stringValue == Self.selectedProjectFixtureName
                  })
              }),
              projectContent.bounds.contains(projectSignView.frame),
              let borderColor = projectSignView.layer?.borderColor,
              let renderedProjectColor = NSColor(cgColor: borderColor)?.usingColorSpace(.sRGB),
              let expectedProjectColor = projectSignColor.usingColorSpace(.sRGB) else {
            throw RenderError.message("Named project sign is missing, clipped or has no readable color")
        }
        let projectColorDelta = abs(renderedProjectColor.redComponent - expectedProjectColor.redComponent)
            + abs(renderedProjectColor.greenComponent - expectedProjectColor.greenComponent)
            + abs(renderedProjectColor.blueComponent - expectedProjectColor.blueComponent)
        guard projectColorDelta < 0.01 else {
            throw RenderError.message("Named project sign did not use its requested project color")
        }
        let projectSignRaster = try popupRaster(
            content: projectContent,
            logicalSize: projectPopupLogicalSize,
            name: "project-sign-teal-light",
            background: lightBackground
        )
        guard Set(projectSignRaster).count > 16 else {
            throw RenderError.message("Named project-sign popup rendered as a flat image")
        }

        let stateScreenshots: [[String: Any]] = states.map { state in
            var record: [String: Any] = [
                "file": "native-robot-personality-\(state.name)@2x.png",
                "semanticState": state.name,
                "logicalWidth": Int(logicalSize.width),
                "logicalHeight": Int(logicalSize.height),
                "pixelWidth": Int(logicalSize.width) * pixelScale,
                "pixelHeight": Int(logicalSize.height) * pixelScale,
                "pixelScale": pixelScale,
                "renderMethod": "RobotCharacterView cacheDisplay directly into a 2x bitmap after the semantic pose settles; no image scaling"
            ]
            if let changed = changedFromIdle[state.name] { record["changedBytesFromIdle"] = changed }
            return record
        }
        let motionScreenshots: [[String: Any]] = ["digest-motion-a", "digest-motion-b"].map {
            ["file": "native-robot-personality-\($0)@2x.png", "semanticState": "digesting-live",
             "logicalWidth": Int(logicalSize.width), "logicalHeight": Int(logicalSize.height),
             "pixelWidth": Int(logicalSize.width) * pixelScale,
             "pixelHeight": Int(logicalSize.height) * pixelScale, "pixelScale": pixelScale,
             "renderMethod": "Timed native presentation frame at 2x; used only to prove live digest movement"]
        }
        let reducedScreenshot: [String: Any] = [
            "file": "native-robot-personality-reduced-motion-delighted@2x.png",
            "semanticState": "delighted-reduced-motion",
            "logicalWidth": Int(logicalSize.width), "logicalHeight": Int(logicalSize.height),
            "pixelWidth": Int(logicalSize.width) * pixelScale,
            "pixelHeight": Int(logicalSize.height) * pixelScale, "pixelScale": pixelScale,
            "renderMethod": "RobotCharacterView cacheDisplay directly into a 2x bitmap with injected Reduce Motion"
        ]
        let reducedAutoScreenshots: [[String: Any]] = [
            ("auto-reduced-check-light", "light"), ("auto-reduced-check-dark", "dark")
        ].map { item in
            ["file": "native-robot-personality-\(item.0)@2x.png",
             "semanticState": "automatic-success-reduced-motion", "appearance": item.1,
             "logicalWidth": Int(logicalSize.width), "logicalHeight": Int(logicalSize.height),
             "pixelWidth": Int(logicalSize.width) * pixelScale,
             "pixelHeight": Int(logicalSize.height) * pixelScale, "pixelScale": pixelScale,
             "renderMethod": "Static reduced automatic-confirmation check rendered directly at 2x"]
        }
        let islandScreenshots: [[String: Any]] = [
            ("burst-light", "light"), ("burst-dark", "dark")
        ].map { item in
            ["file": "native-auto-capture-island-\(item.0)@2x.png",
             "semanticState": "camera-island-burst-×3", "appearance": item.1,
             "logicalWidth": Int(popupLogicalSize.width),
             "logicalHeight": Int(popupLogicalSize.height),
             "pixelWidth": Int(popupLogicalSize.width) * pixelScale,
             "pixelHeight": Int(popupLogicalSize.height) * pixelScale, "pixelScale": pixelScale,
             "renderMethod": "Complete production popup presentation tree rendered directly at 2x"]
        }
        let projectSignScreenshot: [String: Any] = [
            "file": "native-auto-capture-island-project-sign-teal-light@2x.png",
            "semanticState": "camera-island-project-sign-reduced-motion",
            "appearance": "light",
            "projectName": Self.selectedProjectFixtureName,
            "projectColorHex": Self.selectedProjectFixtureColorHex,
            "signWaveEventCount": projectPresenter.projectSignWaveCount,
            "logicalWidth": Int(projectPopupLogicalSize.width),
            "logicalHeight": Int(projectPopupLogicalSize.height),
            "pixelWidth": Int(projectPopupLogicalSize.width) * pixelScale,
            "pixelHeight": Int(projectPopupLogicalSize.height) * pixelScale,
            "pixelScale": pixelScale,
            "renderMethod": "Complete production popup rendered directly at 2x in its deterministic Reduce Motion pose; named sign uses the selected project's persisted teal color"
        ]
        print("PASS: Native robot personality and ten automatic eating reactions are distinct; full and reduced timelines clean up without drift.")
        var screenshots = stateScreenshots
        screenshots.append(contentsOf: motionScreenshots)
        screenshots.append(reducedScreenshot)
        screenshots.append(contentsOf: celebrationScreenshots)
        screenshots.append(contentsOf: phaseScreenshots)
        screenshots.append(contentsOf: reducedAutoScreenshots)
        screenshots.append(contentsOf: islandScreenshots)
        screenshots.append(projectSignScreenshot)
        let manifest: [String: Any] = [
            "description": "Native transient RobotCharacterView personality states and ten automatic eating reactions rendered at 2x, plus live motion and lifecycle checks.",
            "fixturePrivacy": "Code-drawn local character only; no clipboard, files, network, notifications or personal content.",
            "deterministicStateCount": states.count,
            "distinctStateRasterCount": Set(stateRasters.values).count,
            "changedBytesFromIdle": changedFromIdle,
            "digestAnimation": ["sampleIntervalSeconds": 0.26, "changedBytes": digestMotionChange],
            "automaticCelebrations": ["reactionCount": celebrationRasters.count,
                                       "distinctPeakRasterCount": Set(celebrationRasters.values).count,
                                       "selectionPolicy": "Shuffled bag; previous three excluded"],
            "reduceMotion": ["ambientWorkActive": false,
                             "genericChangedBytesOverHalfSecond": reducedMotionChange,
                             "automaticChangedBytesDuringCheck": reducedAutoChange],
            "cleanup": ["mood": "hidden", "ambientWorkActive": false,
                         "genericChangedBytesOverPointFourSeconds": cleanupChange,
                         "automaticChangedBytesOverPointThreeSeconds": automaticCleanupChange],
            "screenshots": screenshots
        ]
        return manifest
    }

    private func snapshot(_ state: AppState, name: String, mode: String, output: URL, scrollToBottom: Bool = false, height: CGFloat = 500, width: CGFloat = 380, requireCornerMarkers: Bool = false, theme: ThemeSettings? = nil, pixelScale: Int = 1, tooltip: TimelineTooltipDescriptor? = nil, requireMoodboardImage: Bool = false) async throws {
        let size = NSSize(width: width, height: height)
        let selectedTheme = theme ?? renderTheme!
        selectedTheme.setDarkMode(mode == "dark")
        let tooltipController = TimelineTooltipController()
        if let tooltip { tooltipController.presentImmediately(tooltip) }
        // Appearance is driven only by the production Dark mode preference.
        // The fixture does not set the window or SwiftUI environment appearance.
        let hosting = NSHostingView(rootView: BoardView(state: state, theme: selectedTheme,
                                                        tooltipController: tooltipController)
            .environment(\.displayScale, CGFloat(pixelScale))
            .frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        retainedWindows.append(window)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            retainedWindows.removeAll { $0 === window }
        }
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(state.route == .weekly ? 650 : (requireCornerMarkers ? 450 : 220)))
        hosting.layoutSubtreeIfNeeded()
        if scrollToBottom, let scroll = Self.firstView(NSScrollView.self, in: hosting), let document = scroll.documentView {
            // Lazy stacks measure more rows as scrolling exposes them; settle their final extent.
            for _ in 0..<3 {
                let y = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(120))
                hosting.layoutSubtreeIfNeeded()
            }
        }
        let moodboardViewport = requireMoodboardImage
            ? try await Self.waitForMoodboardImage(in: hosting) : nil
        hosting.displayIfNeeded()
        let backingScale = window.backingScaleFactor
        let backingSize = hosting.convertToBacking(hosting.bounds).size
        if pixelScale == 2 && (backingScale < 2 || backingSize.width < width * 2) {
            throw RenderError.message("A native Retina backing surface is required for the 2x release render; this window reports \(backingScale)x")
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * pixelScale, pixelsHigh: Int(height) * pixelScale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw RenderError.message("Could not allocate native render bitmap")
        }
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw RenderError.message("PNG encoding failed") }
        let suffix = pixelScale == 1 ? "" : "@\(pixelScale)x"
        let filename = "native-view-\(name)-\(mode)-\(Int(width))x\(Int(height))\(suffix).png"
        try png.write(to: output.appendingPathComponent(filename), options: .atomic)
        var record: [String: Any] = ["file": filename, "route": String(describing: state.route), "appearance": mode,
                                   "pixelWidth": bitmap.pixelsWide, "pixelHeight": bitmap.pixelsHigh,
                                   "logicalWidth": Int(width), "logicalHeight": Int(height), "pixelScale": pixelScale,
                                   "nativeWindowBackingScale": backingScale,
                                   "nativeViewBackingWidth": backingSize.width, "nativeViewBackingHeight": backingSize.height,
                                   "renderMethod": "NSView.cacheDisplay directly into a bitmap with logical point size and requested pixel density; no pixel resampling",
                                   "themeHex": selectedTheme.selectedHex,
                                   "darkModeEnabled": selectedTheme.darkModeEnabled,
                                   "boardOpacity": selectedTheme.boardOpacity]
        if let tooltip { record["timelineTooltip"] = tooltip.text }
        if let moodboardViewport {
            let counts = Self.moodboardPixelCounts(in: bitmap, viewport: moodboardViewport, host: hosting)
            record["moodboardPixelCounts"] = counts
            record["validation"] = "The loaded native image viewport contains all three known moodboard colours in the captured parent view."
            guard counts.values.allSatisfy({ $0 >= 12 }) else {
                throw RenderError.message("\(filename) omits the loaded moodboard image: \(counts)")
            }
        } else if name == "redesign-image" {
            // The 380×430 layout intentionally places media below the visible
            // header. Do not describe that snapshot as image-preview evidence.
            record["validation"] = "Layout only: the compact viewport does not expose the image; taller open-design fixtures verify its pixels."
        }
        if requireCornerMarkers {
            let counts = Self.cornerMarkerCounts(in: bitmap)
            record["cornerMarkerPixelCounts"] = counts
            guard counts.values.allSatisfy({ $0 >= 6 }) else {
                throw RenderError.message("\(filename) clips or hides fixture corner markers: \(counts)")
            }
        } else if name == "preview-fit-document", let capture = state.selectedCapture {
            guard let savedURL = state.store.managedURL(for: capture),
                  let preview = Self.firstView(QLPreviewView.self, in: hosting),
                  (preview.previewItem?.previewItemURL ?? nil) == savedURL,
                  let viewport = preview.enclosingScrollView?.contentView.bounds,
                  viewport.width > 0, viewport.height > 0,
                  abs(preview.frame.width - viewport.width) < 1,
                  abs(preview.frame.height - viewport.height) < 1 else {
                throw RenderError.message("\(filename) did not present the saved RTF in a fitted Quick Look viewport")
            }
            record["validation"] = "Quick Look presented the original RTF and matched the viewport dimensions."
        } else if name.hasPrefix("preview-fit-") && state.selectedCapture?.kind == .pdf {
            record["validation"] = "Layout only: NSView.cacheDisplay omits PDFKit page tiles. Separate native PDFView geometry checks are required for page fitting."
        }
        records.append(record)
    }

    /// A Fit percentage proves metadata has arrived, not that asynchronous pixels
    /// have loaded. Observe the actual native image rather than extending sleeps.
    private static func waitForMoodboardImage(in host: NSView) async throws -> CaptureImageViewportView {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            try Task.checkCancellation()
            host.layoutSubtreeIfNeeded()
            if let image = firstView(CaptureImageViewportView.self, in: host),
               !image.isHiddenOrHasHiddenAncestor, image.window === host.window,
               image.bounds.width > 0, image.bounds.height > 0,
               !image.convert(image.visibleRect, to: host).intersection(host.bounds).isEmpty {
                return image
            }
            try await Task.sleep(for: .milliseconds(20))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw RenderError.message("The open-design image did not mount a loaded, visible native viewport within two seconds")
    }

    /// Inspect the parent screenshot only inside the native image's visible
    /// rectangle. This catches a blank viewport even if another card elsewhere
    /// renders the same fixture successfully. AppKit colour conversion permits
    /// a small tolerance; all three authored patches must actually be present.
    private static func moodboardPixelCounts(in bitmap: NSBitmapImageRep,
                                              viewport: CaptureImageViewportView, host: NSView) -> [String: Int] {
        let visible = viewport.convert(viewport.visibleRect, to: host).intersection(host.bounds)
        var counts = ["violet": 0, "olive": 0, "paper": 0]
        guard !visible.isEmpty, host.bounds.width > 0, host.bounds.height > 0 else { return counts }
        let scaleX = CGFloat(bitmap.pixelsWide) / host.bounds.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / host.bounds.height
        let top = host.isFlipped ? visible.minY - host.bounds.minY : host.bounds.maxY - visible.maxY
        let left = max(0, Int(floor((visible.minX - host.bounds.minX) * scaleX)))
        let right = min(bitmap.pixelsWide, Int(ceil((visible.maxX - host.bounds.minX) * scaleX)))
        let startY = max(0, Int(floor(top * scaleY)))
        let endY = min(bitmap.pixelsHigh, Int(ceil((top + visible.height) * scaleY)))
        guard left < right, startY < endY else { return counts }
        let colours: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("violet", 0.66, 0.62, 0.72), ("olive", 0.38, 0.39, 0.38), ("paper", 0.78, 0.75, 0.70)
        ]
        for y in startY..<endY {
            for x in left..<right {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      pixel.alphaComponent > 0.9 else { continue }
                var closest: String?
                var distance = CGFloat.infinity
                for (name, r, g, b) in colours {
                    let dr = pixel.redComponent - r, dg = pixel.greenComponent - g, db = pixel.blueComponent - b
                    let candidate = dr * dr + dg * dg + db * db
                    if candidate < distance { closest = name; distance = candidate }
                }
                if let closest, distance <= 0.03 { counts[closest, default: 0] += 1 }
            }
        }
        return counts
    }

    /// Renders the production contents of an anchored action popover. AppKit's
    /// private popover window is not part of a BoardView cacheDisplay snapshot,
    /// so render the same view tree inside representative system-like chrome.
    private func snapshotPopover<Content: View>(_ content: Content, name: String, mode: String,
                                                output: URL, width: CGFloat, height: CGFloat) async throws {
        let size = NSSize(width: width, height: height)
        renderTheme.setDarkMode(mode == "dark")
        let rendered = content
            .environment(\.daBinAccent, renderTheme.accent)
            .preferredColorScheme(renderTheme.darkModeEnabled ? .dark : .light)
            .frame(width: size.width, height: size.height)
            .background(Palette.background)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Palette.line, lineWidth: 1))
        let hosting = NSHostingView(rootView: rendered)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        retainedWindows.append(window)
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(220))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        let backingScale = window.backingScaleFactor
        let pixelScale = 2
        guard backingScale >= 2 else {
            throw RenderError.message("A native Retina backing surface is required for the 2x popover render; this window reports \(backingScale)x")
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(width) * pixelScale, pixelsHigh: Int(height) * pixelScale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw RenderError.message("Could not allocate popover render bitmap")
        }
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw RenderError.message("Popover PNG encoding failed")
        }
        let filename = "native-view-\(name)-\(mode)-\(Int(width))x\(Int(height))@2x.png"
        try png.write(to: output.appendingPathComponent(filename), options: .atomic)
        records.append([
            "file": filename, "route": "weekly-action-popover", "appearance": mode,
            "pixelWidth": bitmap.pixelsWide, "pixelHeight": bitmap.pixelsHigh,
            "logicalWidth": Int(width), "logicalHeight": Int(height), "pixelScale": pixelScale,
            "nativeWindowBackingScale": backingScale,
            "renderMethod": "Production popover content rendered directly at 2x inside representative local chrome",
            "themeHex": renderTheme.selectedHex, "darkModeEnabled": renderTheme.darkModeEnabled
        ])
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        retainedWindows.removeAll { $0 === window }
    }

    private func renderTaskConversion(root: URL, output: URL) async throws {
        let store = try CaptureStore(root: root.appendingPathComponent("TaskConversion"))
        let today = Calendar.current.startOfDay(for: Date())
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let note = try store.capture(text: "Review the workshop reference notes", at: today.addingTimeInterval(8 * 3600))[0]
        let image = try await store.importData(Self.fixturePNG(), filename: "Workshop reference.png",
                                              at: yesterday.addingTimeInterval(9 * 3600))
        try store.update(image, comment: "Keep this reference for the next sketch.", reminderAt: nil, reminderTimeZoneID: nil)
        let previews = PreviewService(store: store)
        defer { previews.shutdown() }
        previews.process([image])
        let deadline = Date().addingTimeInterval(8)
        while image.previewState == "loading" && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard image.previewState == "ready" else { throw RenderError.message("Conversion image preview failed") }
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: RenderNotificationClient()))
        for mode in ["light", "dark"] {
            state.openCapture(note.id)
            try await snapshot(state, name: "conversion-note-before", mode: mode, output: output, height: 430, width: 360, pixelScale: 2)
            state.openCapture(image.id)
            try await snapshot(state, name: "conversion-image-before", mode: mode, output: output, height: 500, width: 360, pixelScale: 2)
        }
        state.convertToTask(note)
        state.convertToTask(image)
        guard note.isTask && image.isTask && image.kind == .image else {
            throw RenderError.message("Conversion did not retain original image content")
        }
        let convertedIDs = Set([note.id, image.id])
        state.status = nil
        for mode in ["light", "dark"] {
            state.openCapture(image.id)
            try await snapshot(state, name: "conversion-image-task", mode: mode, output: output, height: 500, width: 360, pixelScale: 2)
            state.openDaily()
            state.selectedDay = today
            guard state.dailyCaptureSnapshot.captures.isEmpty else {
                throw RenderError.message("Converted task must leave Daily Captions")
            }
            try await snapshot(state, name: "conversion-daily-captions", mode: mode, output: output, height: 430, width: 360, pixelScale: 2)
            state.openWeekly()
            guard state.weeklyCaptureSnapshot.visibleDays.isEmpty else {
                throw RenderError.message("Converted tasks must leave Weekly Captions")
            }
            try await snapshot(state, name: "conversion-weekly-captions", mode: mode, output: output, height: 430, width: 710, pixelScale: 2)
            state.showReminders()
            guard state.route == .reminders,
                  Set(state.taskPageSections.today.flatMap(\.items).map(\.id)) == convertedIDs else {
                throw RenderError.message("Both converted captures must be visible in Tasks")
            }
            try await snapshot(state, name: "conversion-tasks", mode: mode, output: output, height: 500, width: 360, pixelScale: 2)
        }
    }

    private func renderContentSearch(root: URL, output: URL) async throws {
        let store = try CaptureStore(root: root.appendingPathComponent("ContentSearch", isDirectory: true))
        let today = Calendar.current.startOfDay(for: Date())
        let searchable = try await store.importData(
            Data(#"{"project":"Violet Orbit","note":"Review the quiet purple board before launch."}"#.utf8),
            filename: "project-notes.json", at: today.addingTimeInterval(9 * 3_600))
        searchable.title = "Project notes"
        searchable.indexedText = "Violet Orbit launch checklist\n" + String(repeating: "A detailed local archive line. ", count: 95)
        searchable.contentIndexState = "ready"
        searchable.contentIndexVersion = ContentIndexService.currentVersion

        let unsupported = try await store.importData(Data("Fictional Office fixture".utf8),
            filename: "planning.docx", at: today.addingTimeInterval(8 * 3_600))
        unsupported.contentIndexState = "unavailable"
        unsupported.contentIndexError = "Text search is not available yet for this document format."
        unsupported.contentIndexVersion = ContentIndexService.currentVersion
        unsupported.contentIndexCanRetry = false

        let empty = try await store.importData(Self.fixturePNG(), filename: "empty-board.png",
                                               at: today.addingTimeInterval(7 * 3_600))
        empty.contentIndexState = "ready"
        empty.contentIndexVersion = ContentIndexService.currentVersion

        let queued = try await store.importData(Self.fixturePNG(), filename: "queued-board.png",
                                                at: today.addingTimeInterval(6 * 3_600))
        try store.save(captures: [searchable, unsupported, empty, queued])

        let contentIndex = ContentIndexService(store: store) { _, _, _ in
            try? await Task.sleep(for: .seconds(30))
            return .ready("Queued fixture")
        }
        contentIndex.process([queued])
        let state = AppState(store: store, previews: PreviewService(store: store), contentIndex: contentIndex,
                             reminders: ReminderService(store: store, client: RenderNotificationClient()))
        defer { contentIndex.shutdown() }

        for mode in ["light", "dark"] {
            state.openSearch()
            state.query = "violet orbit"
            try await snapshot(state, name: "content-search-match", mode: mode, output: output,
                               height: 500, width: 380)
            state.openCapture(searchable.id)
            try await snapshot(state, name: "content-search-detail-long", mode: mode, output: output,
                               height: 700, width: 380)
            state.openCapture(unsupported.id)
            try await snapshot(state, name: "content-search-detail-unsupported", mode: mode, output: output,
                               height: 620, width: 380)
            state.openCapture(empty.id)
            try await snapshot(state, name: "content-search-detail-empty", mode: mode, output: output,
                               height: 620, width: 380)
            state.showSettings()
            try await snapshot(state, name: "content-search-settings-indexing", mode: mode, output: output,
                               height: 920, width: 380)
        }
    }

    private func renderReleaseUI(root: URL, output: URL) async throws {
        let store = try CaptureStore(root: root.appendingPathComponent("ReleaseUI"))
        let today = Calendar.current.startOfDay(for: Date())
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let note = try store.capture(text: "Workshop notes: keep the soft violet details consistent across the collection.",
                                     at: today.addingTimeInterval(8 * 3600))[0]
        try store.update(note, comment: "Keep a little room for the next idea.", reminderAt: nil, reminderTimeZoneID: nil)
        let image = try await store.importData(Self.fixturePNG(), filename: "Workshop materials and colour references.png",
                                              at: today.addingTimeInterval(7 * 3600))
        try store.update(image, comment: "Use the soft violet from the first sample.", reminderAt: Date().addingTimeInterval(7200),
                         reminderTimeZoneID: TimeZone.current.identifier)
        let batchStamp = today.addingTimeInterval(9 * 3600)
        let batchImage = try await store.importData(Self.fixturePNG(), filename: "Purple robot sketch.png", at: batchStamp)
        _ = try await store.importData(Data("Fictional grouped document".utf8), filename: "Robot interaction notes.txt", at: batchStamp)
        let task = try store.createTask(text: "Review the studio reference collection before the next workshop", at: yesterday.addingTimeInterval(8 * 3600))
        let previous = try store.capture(text: "Saved the first workshop sketch", at: yesterday.addingTimeInterval(7 * 3600))[0]
        try store.update(previous, comment: "A quiet starting point.", reminderAt: nil, reminderTimeZoneID: nil)
        let previews = PreviewService(store: store)
        previews.process([image, batchImage])
        let deadline = Date().addingTimeInterval(8)
        while [image, batchImage].contains(where: { $0.previewState == "loading" }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard [image, batchImage].allSatisfy({ $0.previewState == "ready" }) else {
            throw RenderError.message("Release UI image fixture failed")
        }
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: RenderNotificationClient()))
        let emptyStore = try CaptureStore(root: root.appendingPathComponent("ReleaseEmpty"))
        let emptyState = AppState(store: emptyStore, previews: PreviewService(store: emptyStore),
                                  reminders: ReminderService(store: emptyStore, client: RenderNotificationClient()))

        // Keep a focused visual fixture for the fourth-action threshold and the
        // expanded in-place state. Its separate archive prevents the release
        // Daily, Weekly, search and detail fixtures from changing shape.
        let hourlyStore = try CaptureStore(root: root.appendingPathComponent("ReleaseHourly"))
        let hourlyStart = today.addingTimeInterval(14 * 3600)
        let automaticReceipts: [(CaptureOrigin, String)] = [
            (.automaticClipboard, "Notes"),
            (.automaticClipboard, "Safari"),
            (.automaticScreenshot, "Preview"),
            (.automaticClipboard, "Mail")
        ]
        for (index, fixture) in automaticReceipts.enumerated() {
            let receipt = CaptureReceiptContext.automatic(
                fixture.0,
                actionID: UUID(),
                sourceApplicationName: fixture.1,
                sourceApplicationBundleIdentifier: "com.dabin.render.\(fixture.1.lowercased())"
            )
            let stamp = hourlyStart.addingTimeInterval(TimeInterval(index * 9 * 60))
            if fixture.0 == .automaticScreenshot {
                _ = try await hourlyStore.importData(Self.fixturePNG(), filename: "Captured screen.png",
                                                     at: stamp, receipt: receipt)
            } else {
                _ = try hourlyStore.capture(text: "Automatic capture \(index + 1) from \(fixture.1)",
                                            at: stamp, receipt: receipt)
            }
        }
        let hourlyState = AppState(store: hourlyStore, previews: PreviewService(store: hourlyStore),
                                   reminders: ReminderService(store: hourlyStore, client: RenderNotificationClient()))
        hourlyState.selectedDay = today
        guard let hourlyKey = hourlyStore.captures.first.map(AutomaticHourKey.init) else {
            throw RenderError.message("Hourly release fixture did not create captures")
        }
        let captionTypes = CaptureFilter.selectableTypes.filter { $0 != .tasks }
        guard let filesFilterIndex = captionTypes.firstIndex(of: .files) else {
            throw RenderError.message("The release fixture needs the Captions Files filter")
        }
        for mode in ["light", "dark"] {
            try await snapshot(emptyState, name: "release-empty", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: emptyState))
            emptyState.autoCapture.settings.setEnabled(true)
            emptyState.autoCapture.settings.setPaused(false)
            emptyState.autoCapture.settings.setStatus(.monitoring)
            try await snapshot(emptyState, name: "release-auto-capture-on", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: emptyState))
            emptyState.autoCapture.settings.setEnabled(false)
            emptyState.autoCapture.settings.setStatus(.disabled)
            try await snapshot(emptyState, name: "release-tooltip-add", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: emptyState),
                               tooltip: TimelineTooltipDescriptor(
                                id: "primary-tooltip-add", text: "Add task", index: 0,
                                itemCount: TimelinePrimaryAction.allCases.count
                               ))
            try await snapshot(emptyState, name: "release-tooltip-files", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: emptyState),
                               tooltip: TimelineTooltipDescriptor(
                                id: "filter-tooltip-files", text: CaptureFilter.files.title, index: filesFilterIndex,
                                itemCount: captionTypes.count, row: .filters
                               ))
            try await snapshot(emptyState, name: "release-tooltip-mode-weekly", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: emptyState),
                               tooltip: TimelineTooltipDescriptor(
                                id: "timeline-mode-tooltip-weekly", text: "Weekly", index: 1,
                                itemCount: 2, row: .navigation,
                                fixedAnchorX: TimelineNavigationMetrics.modeAnchorX(weekly: false, index: 1)
                               ))
            state.openDaily()
            guard !state.dailyCaptureSnapshot.captures.contains(where: { $0.id == task.id }) else {
                throw RenderError.message("The release Daily fixture must omit carried tasks")
            }
            try await snapshot(state, name: "release-daily", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: state))
            try await snapshot(state, name: "release-daily", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: state), pixelScale: 2)
            try await snapshot(state, name: "release-grouped-batch", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: state))
            state.filter = .text
            state.toggleMinimized(note)
            guard note.isMinimized, state.dailyCaptureSnapshot.captures.map(\.id) == [note.id] else {
                throw RenderError.message("The release Daily fixture must show the minimized text caption")
            }
            try await snapshot(state, name: "release-minimized-caption", mode: mode, output: output,
                               height: CornerGeometry.dailyPanelHeight(for: state))
            state.toggleMinimized(note)
            state.filter = .all
            state.selectTimelineMode(.weekly)
            guard state.weeklyDays.count == 7, state.weeklyVisibleDays.count == 2, state.weeklyActiveDays.count == 2 else {
                throw RenderError.message("Sparse release week must render only yesterday and today while preserving seven selected dates")
            }
            try await snapshot(state, name: "release-week", mode: mode, output: output, height: 560, width: 1440)
            try await snapshot(state, name: "release-week-narrow", mode: mode, output: output, height: 560, width: 380)
            try await snapshot(state, name: "release-tooltip-mode-daily", mode: mode, output: output,
                               height: 560, width: 380,
                               tooltip: TimelineTooltipDescriptor(
                                id: "timeline-mode-tooltip-daily", text: "Daily", index: 0,
                                itemCount: 2, row: .navigation,
                                fixedAnchorX: TimelineNavigationMetrics.modeAnchorX(weekly: true, index: 0)
                               ))
            try await snapshotPopover(
                WeeklySearchPopover(state: state, isPresented: .constant(true)),
                name: "release-week-search-actions", mode: mode, output: output,
                width: 258, height: 174
            )
            let exportController = DayExportActionController(
                pasteboardWriter: { _ in true },
                destinationChooser: { _, _ in .cancelled },
                fileWriter: { _, _ in }
            )
            try await snapshotPopover(
                WeeklyExportPopover(
                    state: state,
                    controller: exportController,
                    reportFailure: { _ in }
                ),
                name: "release-week-download-actions", mode: mode, output: output,
                width: 262, height: 286
            )
            state.openSearch(day: state.weeklyActionDay)
            state.query = "workshop"
            try await snapshot(state, name: "release-search-day", mode: mode, output: output)
            state.back()
            state.openSearch(week: state.weeklyDays)
            state.query = "workshop"
            try await snapshot(state, name: "release-search-week", mode: mode, output: output)
            state.back()
            state.openSearch()
            state.query = "workshop"
            try await snapshot(state, name: "release-search", mode: mode, output: output)
            try await snapshot(state, name: "release-search", mode: mode, output: output, pixelScale: 2)
            state.openCapture(image.id)
            try await snapshot(state, name: "release-detail-preview", mode: mode, output: output)
            state.detailFocus = "comment"
            try await snapshot(state, name: "release-detail-edit", mode: mode, output: output, scrollToBottom: true)
            state.showSettings()
            try await snapshot(state, name: "release-settings", mode: mode, output: output, height: 430)
            try await snapshot(state, name: "release-settings", mode: mode, output: output, height: 430, pixelScale: 2)
            try await snapshot(state, name: "release-settings-bottom", mode: mode, output: output, scrollToBottom: true, height: 430)
            hourlyState.openDaily()
            try await snapshot(hourlyState, name: "release-hourly-collapsed", mode: mode,
                               output: output, height: 430)
            hourlyState.toggleHourlyGroup(hourlyKey)
            try await snapshot(hourlyState, name: "release-hourly-expanded", mode: mode,
                               output: output, height: 560)
            hourlyState.toggleHourlyGroup(hourlyKey)
            state.openNewTask()
            state.newTaskDraft.text = "Prepare the next workshop reference board"
            state.newTaskDraft.reminderEnabled = true
            try await snapshot(state, name: "release-new-task", mode: mode, output: output, height: 370)
            state.cancelNewTask()
        }
    }

    private func renderBuddyRedesign(root: URL, output: URL, responsiveOnly: Bool = false, explorerOnly: Bool = false, openDesignOnly: Bool = false) async throws {
        let suite = "DaBin.BuddyReview.Render.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root.appendingPathComponent("BuddyReview"))
        let stamp = Date().addingTimeInterval(-3600)
        let receipt = CaptureReceiptContext.automatic(.automaticClipboard,
            sourceApplicationName: "Safari", sourceApplicationBundleIdentifier: "com.apple.Safari")
        let note = try store.capture(text: "A calm space for good ideas\nOne place for references, plans and the next little step.",
            at: stamp.addingTimeInterval(-180), source: CaptureSource(url: "https://example.invalid/launch-notes"), receipt: receipt)[0]
        try store.setOrganization(note, pinned: true, projectName: "Launch studio")
        let image = try await store.importData(Self.fixturePNG(), filename: "Launch moodboard.png", at: stamp,
            source: CaptureSource(filePath: "/Users/demo/Launch studio/Launch moodboard.png"),
            receipt: .automatic(.automaticClipboard, sourceApplicationName: "Preview", sourceApplicationBundleIdentifier: "com.apple.Preview"))
        image.title = "Launch moodboard"
        image.previewDescription = "Soft violet, warm paper and a little personality."
        let imagePreview = "Previews/\(image.id.uuidString)/thumbnail.png"
        image.thumbnailRelativePath = imagePreview
        let imageURL = store.root.appendingPathComponent(imagePreview)
        try FileManager.default.createDirectory(at: imageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.fixturePNG().write(to: imageURL)
        image.previewState = "ready"
        let link = try store.capture(text: "https://example.invalid/launch-inspiration", at: stamp.addingTimeInterval(-240),
            source: CaptureSource(url: "https://example.invalid/launch-inspiration"), receipt: receipt)[0]
        link.title = "A fresh start for the studio"
        link.previewDescription = "A useful launch reference saved for later."
        link.previewState = "ready"
        let task = try store.createTask(text: "Make the launch feel welcoming", at: stamp.addingTimeInterval(-60))
        try store.update(task, comment: "Use the violet sketch and keep the first step simple.", reminderAt: nil, reminderTimeZoneID: nil)
        let attached = try await store.importData(Self.fixturePNG(), filename: "Welcome sketch.png", at: stamp.addingTimeInterval(30), parentTask: task)
        attached.thumbnailRelativePath = "Previews/\(attached.id.uuidString)/thumbnail.png"
        let attachmentURL = store.root.appendingPathComponent(attached.thumbnailRelativePath!)
        try FileManager.default.createDirectory(at: attachmentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.fixturePNG().write(to: attachmentURL)
        attached.previewState = "ready"
        _ = try store.capture(text: "Launch checklist: welcome, capture, find it again.", at: stamp.addingTimeInterval(45), parentTask: task)
        let completed = try store.createTask(text: "Gather the first three references", at: stamp.addingTimeInterval(-120))
        try store.setTaskCompleted(completed, completed: true)
        try store.save()
        guard store.attachments(for: task).count == 2 else { throw RenderError.message("Expected two explicitly related task attachments") }
        let settings = AutoCaptureSettings(defaults: defaults)
        let automatic = AutoCaptureService(settings: settings, input: InputService(store: store),
            pasteboardProvider: { fatalError("Buddy render must not read the clipboard") }, sourceApplicationProvider: { nil })
        defer { automatic.shutdown() }
        let state = AppState(store: store, previews: PreviewService(store: store, defaults: defaults),
            reminders: ReminderService(store: store, client: RenderNotificationClient()), autoCapture: automatic)
        renderTheme.setBoardOpacity(1)
        if openDesignOnly {
            state.isBoardVisible = true
            try store.recordPasteDestination(for: image, applicationName: "Notes", applicationBundleIdentifier: "com.apple.Notes", at: stamp.addingTimeInterval(60))
            try store.recordPasteDestination(for: image, applicationName: "Mail", applicationBundleIdentifier: "com.apple.mail", at: stamp.addingTimeInterval(120))
            try store.recordPasteDestination(for: image, applicationName: "Client portal", at: stamp.addingTimeInterval(180))
            try store.recordPasteDestination(for: image, applicationName: "Design review", at: stamp.addingTimeInterval(240))
            _ = state.configureTaskFocus(task, hours: 0, minutes: 25)
            _ = state.scheduleTask(task, day: CaptureCalendar.dayString(Date()), time: "14:30")
            for mode in ["light", "dark"] {
                for size in [CGSize(width: 380, height: 430), CGSize(width: 380, height: 680), CGSize(width: 1000, height: 760)] {
                    state.openInbox(); state.status = nil
                    try await snapshot(state, name: "redesign-inbox", mode: mode, output: output, height: size.height, width: size.width)
                    state.showReminders(); state.status = nil
                    try await snapshot(state, name: "redesign-today", mode: mode, output: output, height: size.height, width: size.width)
                    state.openLibrary(); state.filter = .all; state.libraryProject = nil
                    state.workspace.selectedCaptureID = image.id
                    try await snapshot(state, name: "redesign-explorer", mode: mode, output: output, height: size.height, width: size.width)
                    state.openCapture(task.id); state.detailFocus = nil
                    try await snapshot(state, name: "redesign-task", mode: mode, output: output, height: size.height, width: size.width)
                    state.openCapture(image.id); state.detailFocus = nil
                    try await snapshot(state, name: "redesign-image", mode: mode, output: output,
                                       height: size.height, width: size.width, requireMoodboardImage: size.height >= 680)
                }
                state.openInbox(); state.convertToTask(image); state.status = nil
                try await snapshotBuddyComponent(CaptureRow(state: state, capture: image, featured: false), name: "redesign-converted-card", mode: mode, output: output, width: 348, height: 480)
                if state.canUndoTaskConversion { state.undoTaskConversion() }
                try await snapshotBuddyComponent(ProjectPickerPanel(state: state, selectedProject: nil, allowsAll: true,
                    allSelected: true, onSelect: { _, _ in }, onDismiss: {}), name: "redesign-project-picker", mode: mode, output: output, width: 320, height: 376)
                try await snapshotBuddyComponent(ProjectPickerPanel(state: state, selectedProject: nil, startCreating: true,
                    onSelect: { _, _ in }, onDismiss: {}), name: "redesign-project-create", mode: mode, output: output, width: 320, height: 180)
                state.showSettings(); state.status = nil
                try await snapshot(state, name: "redesign-settings", mode: mode, output: output, height: 680, width: 380)
                state.openWeekly(); state.status = nil
                try await snapshot(state, name: "redesign-weekly", mode: mode, output: output, height: 680, width: 760)
            }
            return
        }
        if explorerOnly {
            state.openLibrary(); state.filter = .all
            for capture in [image, link, task, completed] {
                try store.setOrganization(capture, pinned: capture.isPinned,
                                          projectName: Self.selectedProjectFixtureName)
            }
            guard Self.selectedProjectFixtureColorHex != WorkspaceStore.defaultProjectColorHex else {
                throw RenderError.message("Explorer fixture must use a non-default project color")
            }
            try state.workspace.setProjectColor(hex: Self.selectedProjectFixtureColorHex,
                                                for: Self.selectedProjectFixtureName)
            guard state.workspace.projectColorHex(for: Self.selectedProjectFixtureName)
                    == Self.selectedProjectFixtureColorHex else {
                throw RenderError.message("Explorer fixture did not persist its selected-project color")
            }
            state.libraryProject = Self.selectedProjectFixtureName
            state.workspace.selectedCaptureID = image.id
            for mode in ["light", "dark"] {
                for size in [CGSize(width: 380, height: 430), CGSize(width: 380, height: 680),
                             CGSize(width: 800, height: 680), CGSize(width: 1200, height: 900), CGSize(width: 1200, height: 430)] {
                    state.status = nil
                    state.workspace.explorerShowsDailyFiles = false
                    try await snapshot(state, name: "explorer-files", mode: mode, output: output, height: size.height, width: size.width)
                    state.workspace.explorerShowsDailyFiles = true
                    try await snapshot(state, name: "explorer-daily-files", mode: mode, output: output, height: size.height, width: size.width)
                }
            }
            return
        }
        if responsiveOnly {
            for mode in ["light", "dark"] {
                for size in [CGSize(width: 380, height: 430), CGSize(width: 760, height: 680),
                             CGSize(width: 1200, height: 900), CGSize(width: 1200, height: 430)] {
                    state.openCapture(image.id)
                    state.detailFocus = nil
                    state.status = nil
                    try await snapshot(state, name: "responsive-image", mode: mode, output: output,
                                       height: size.height, width: size.width)
                    state.openCapture(task.id)
                    state.detailFocus = nil
                    try await snapshot(state, name: "responsive-task", mode: mode, output: output,
                                       height: size.height, width: size.width)
                    state.detailFocus = "comment"
                    try await snapshot(state, name: "responsive-comment", mode: mode, output: output,
                                       scrollToBottom: true, height: size.height, width: size.width)
                }
            }
            return
        }
        for mode in ["light", "dark"] {
            for width: CGFloat in [380, 720] {
                state.openDaily()
                state.filter = .all
                state.status = nil
                try await snapshot(state, name: "buddy-daily", mode: mode, output: output, height: 680, width: width)
                state.openLibrary()
                state.filter = .media
                try await snapshot(state, name: "buddy-library-media", mode: mode, output: output, height: 620, width: width)
                state.filter = .tasks
                try await snapshot(state, name: "buddy-library-tasks", mode: mode, output: output, height: 680, width: width)
                state.openCapture(image.id)
                try await snapshot(state, name: "buddy-image-detail", mode: mode, output: output, height: 740, width: width)
                state.openCapture(task.id)
                try await snapshot(state, name: "buddy-task-attachments", mode: mode, output: output, height: 740, width: width)
                state.selectedDraft?.reminderEnabled = true
                state.selectedDraft?.reminderMode = .countdown
                state.selectedDraft?.countdownHours = 1
                state.selectedDraft?.countdownMinutes = 25
                state.detailFocus = "reminder"
                try await snapshot(state, name: "buddy-task-countdown", mode: mode, output: output, scrollToBottom: true, height: 680, width: width)
                state.selectedDraft?.reminderMode = .date
                state.selectedDraft?.reminderDate = Date().addingTimeInterval(86_400)
                try await snapshot(state, name: "buddy-task-date", mode: mode, output: output, scrollToBottom: true, height: 680, width: width)
                state.openCapture(completed.id)
                try await snapshot(state, name: "buddy-task-completed", mode: mode, output: output, height: 640, width: width)
                state.openDaily()
                state.filter = .all
                state.status = nil
                try await snapshotBuddyComponent(BoardView(state: state, theme: renderTheme), name: "buddy-robot-frame", mode: mode,
                    output: output, width: width, height: 620, robotFrame: true)
            }
            try await snapshotBuddyComponent(CaptureSourceView(capture: note).padding(16), name: "buddy-source-safari", mode: mode,
                output: output, width: 348, height: 156)
            try await snapshotBuddyComponent(CaptureSourceView(capture: image).padding(16), name: "buddy-source-preview", mode: mode,
                output: output, width: 348, height: 156)
        }
    }

    private func snapshotBuddyComponent<Content: View>(_ content: Content, name: String, mode: String,
        output: URL, width: CGFloat, height: CGFloat, robotFrame: Bool = false) async throws {
        renderTheme.setDarkMode(mode == "dark")
        let contentSize = CGSize(width: width, height: height)
        let hosting = NSHostingView(rootView: content.environment(\.daBinAccent, renderTheme.accent)
            .environment(\.daBinTooltipsEnabled, renderTheme.showTooltips)
            .preferredColorScheme(mode == "dark" ? .dark : .light)
            .frame(width: width, height: height))
        hosting.frame = CGRect(origin: .zero, size: contentSize)
        hosting.wantsLayer = true
        let view: NSView
        let size: CGSize
        if robotFrame {
            let frame = RobotAppFrameView(contentView: hosting)
            size = RobotAppFrameView.outerSize(forContentSize: contentSize)
            frame.frame = CGRect(origin: .zero, size: size)
            frame.setVisible(true)
            view = frame
        } else {
            size = contentSize
            view = hosting
        }
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = view
        if let frame = view as? RobotAppFrameView {
            // Exercise the production AppKit bridge. A SwiftUI-only preferred
            // color scheme does not reach an NSHostingView inside the robot.
            CornerController.applyBoardAppearance(darkMode: mode == "dark", to: window,
                                                   frame: frame, hosting: hosting)
        }
        retainedWindows.append(window)
        defer {
            (view as? RobotAppFrameView)?.setVisible(false)
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            retainedWindows.removeAll { $0 === window }
        }
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        if robotFrame {
            let expected: NSAppearance.Name = mode == "dark" ? .darkAqua : .aqua
            guard hosting.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected,
                  window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected else {
                throw RenderError.message("Robot frame does not honor the \(mode) theme")
            }
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { throw RenderError.message("Could not allocate buddy component bitmap") }
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw RenderError.message("Could not encode buddy component") }
        let filename = "native-view-\(name)-\(mode)-\(Int(size.width))x\(Int(size.height)).png"
        try png.write(to: output.appendingPathComponent(filename), options: .atomic)
        records.append(["file": filename, "appearance": mode, "pixelWidth": Int(size.width), "pixelHeight": Int(size.height),
            "renderMethod": "Offscreen production NSView.cacheDisplay at native one pixel per point; no resampling", "robotFrame": robotFrame,
            "themeDarkPreference": renderTheme.darkModeEnabled,
            "hostingAppearance": hosting.effectiveAppearance.name.rawValue,
            "frameAppearance": view.effectiveAppearance.name.rawValue,
            "windowAppearance": window.effectiveAppearance.name.rawValue])
    }

    private func renderSimplerUI(root: URL, output: URL) async throws {
        let suite = "DaBin.SimplerUI.Render.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try CaptureStore(root: root.appendingPathComponent("SimplerUI"))
        let today = Calendar.current.startOfDay(for: Date())
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let note = try store.capture(text: "A quieter first screen\nShow what I saved before showing every action.", at: today.addingTimeInterval(11 * 3600))[0]
        let reference = try store.capture(text: "https://example.invalid/website-launch-reference", at: today.addingTimeInterval(10 * 3600))[0]
        reference.title = "Launch page reference"
        reference.previewDescription = "One clear promise and a useful product example."
        reference.previewState = "ready"
        try store.setOrganization(note, pinned: true, projectName: "Website launch")
        try store.setOrganization(reference, pinned: false, projectName: "Website launch")
        try store.update(note, comment: "Keep the first experience calm.", reminderAt: nil, reminderTimeZoneID: nil)
        let task = try store.createTask(text: "Ask Maya for the final illustration", at: yesterday.addingTimeInterval(14 * 3600))
        try store.setOrganization(task, pinned: false, projectName: "Website launch")
        try store.update(task, comment: "Use the simpler background.", reminderAt: Date().addingTimeInterval(-600), reminderTimeZoneID: TimeZone.current.identifier)
        try store.update(reference, comment: "", reminderAt: Date().addingTimeInterval(86400), reminderTimeZoneID: TimeZone.current.identifier)
        let discarded = try store.capture(text: "An earlier homepage idea", at: yesterday)[0]
        try store.moveToTrash(discarded)
        for index in 0..<4 {
            _ = try store.capture(text: "Copied research note \(index + 1)", at: today.addingTimeInterval(Double(9 * 3600 + index * 300)),
                                  receipt: .automatic(.automaticClipboard, sourceApplicationName: "Notes", sourceApplicationBundleIdentifier: "com.dabin.fixture.notes"))
        }
        let settings = AutoCaptureSettings(defaults: defaults)
        let autoCapture = AutoCaptureService(settings: settings, input: InputService(store: store),
                                             pasteboardProvider: { fatalError("Render fixture must not access the clipboard") },
                                             sourceApplicationProvider: { nil })
        defer { autoCapture.shutdown() }
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: RenderNotificationClient()),
                             autoCapture: autoCapture)
        guard state.todayTimelineCaptures.allSatisfy({ $0.captureDay == CaptureCalendar.dayString(today) }),
              state.followUpCaptures.contains(where: { $0.id == task.id }) else {
            throw RenderError.message("Today must contain receipt-day captures while the older task remains in Follow-ups")
        }
        for mode in ["light", "dark"] {
            state.openDaily()
            try await snapshot(state, name: "simpler-today", mode: mode, output: output, height: 560)
            try await snapshot(state, name: "simpler-today-wide", mode: mode, output: output, height: 560, width: 720)
            state.selectedDay = Calendar.current.date(byAdding: .day, value: -3, to: today)!
            try await snapshot(state, name: "simpler-today-empty", mode: mode, output: output, height: 380)
            state.openLibrary()
            try await snapshot(state, name: "simpler-library", mode: mode, output: output, height: 560)
            state.libraryProject = "Website launch"
            try await snapshot(state, name: "simpler-project-resume", mode: mode, output: output, height: 560)
            state.libraryProject = nil
            state.showReminders()
            try await snapshot(state, name: "simpler-follow-ups", mode: mode, output: output, height: 450)
            state.updateGlobalSearch("quieter")
            state.showSearchContext = false
            try await snapshot(state, name: "simpler-search-matches", mode: mode, output: output, height: 480)
            state.showSearchContext = true
            try await snapshot(state, name: "simpler-search-context", mode: mode, output: output, height: 560)
            state.showSearchContext = false
            state.openNewNote()
            state.newNoteText = "Remember the first successful outcome.\n\nShow a capture being found and used again."
            try await snapshot(state, name: "simpler-new-note", mode: mode, output: output, height: 420)
            state.cancelNewNote()
            state.openCapture(note.id)
            try await snapshot(state, name: "simpler-project-detail", mode: mode, output: output, height: 500)
            state.showTrash()
            try await snapshot(state, name: "simpler-recently-deleted", mode: mode, output: output, height: 500)
            state.showSettings()
            try await snapshot(state, name: "simpler-settings", mode: mode, output: output, height: 500)
            settings.setClipboardEnabled(true)
            settings.setScreenshotsEnabled(false)
            try await snapshot(state, name: "simpler-settings-clipboard", mode: mode, output: output, height: 500)
            settings.setClipboardEnabled(false)
        }
    }

    private func renderThemes(root: URL, output: URL, theme: ThemeSettings) async throws {
        let store = try CaptureStore(root: root)
        let today = Calendar.current.startOfDay(for: Date())
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        _ = try store.createTask(text: "Finish the workshop outline", at: yesterday.addingTimeInterval(16 * 3600))
        let completed = try store.createTask(text: "Collect the material samples", at: today.addingTimeInterval(9 * 3600))
        try store.setTaskCompleted(completed, completed: true)
        let link = try store.capture(text: "https://example.invalid/studio-references", at: today.addingTimeInterval(10 * 3600))[0]
        link.title = "Studio references"
        link.previewDescription = "A few ideas to revisit in the next workshop."
        link.previewState = "ready"
        let sourceNote = try store.capture(text: "Leave room for ideas to take shape.", at: yesterday.addingTimeInterval(11 * 3600),
            source: CaptureSource(filePath: "/Users/demo/Projects/Quiet Studio/Studio brief.docx"))[0]
        try store.update(sourceNote, comment: "Use the new accent sparingly.", reminderAt: nil, reminderTimeZoneID: nil)
        try store.save()

        let reopened = try CaptureStore(root: root)
        let state = AppState(store: reopened, previews: PreviewService(store: reopened),
            reminders: ReminderService(store: reopened, client: RenderNotificationClient()))
        for mode in ["light", "dark"] {
            state.route = .settings
            for preset in ThemePreset.allCases {
                theme.select(preset)
                try await snapshot(state, name: "theme-settings-\(preset.rawValue)", mode: mode,
                    output: output, height: 430, theme: theme)
            }
            theme.setColor(Color(red: 0.72, green: 0.23, blue: 0.42))
            try await snapshot(state, name: "theme-settings-custom", mode: mode, output: output, height: 430, theme: theme)
            if mode == "light" {
                try await snapshot(state, name: "theme-settings-narrow-custom", mode: mode, output: output,
                    height: 430, width: 260, theme: theme)
            }
            state.selectedDay = today
            state.route = .daily
            state.filter = .all
            state.dailyScrollID = nil
            try await snapshot(state, name: "theme-daily-custom", mode: mode, output: output, theme: theme)
            state.openCapture(sourceNote.id)
            try await snapshot(state, name: "theme-detail-custom", mode: mode, output: output, theme: theme)
        }
    }

    private func renderPreviewFit(root: URL, output: URL) async throws {
        // Keep the compact host at the minimum width supported by the production board.
        let compactWidth = BoardResizeGeometry.minimumContentSize.width
        let regularWidth: CGFloat = 520
        let store = try CaptureStore(root: root.appendingPathComponent("PreviewFit", isDirectory: true))
        let today = Calendar.current.startOfDay(for: Date())
        let fixtures: [(name: String, file: String, data: Data)] = [
            ("tall-image", "Tall colour study.png", try Self.previewFixturePNG(width: 700, height: 1800)),
            ("wide-image", "Wide colour study.png", try Self.previewFixturePNG(width: 1800, height: 650)),
            ("portrait-pdf", "Portrait page study.pdf", try Self.previewFixturePDF(landscapeFirst: false)),
            ("landscape-pdf", "Landscape page study.pdf", try Self.previewFixturePDF(landscapeFirst: true)),
            ("document", "Workshop page.rtf", Data("{\\rtf1\\ansi Fictional workshop page. Local render fixture.}".utf8))
        ]
        var captures: [(name: String, capture: Capture, day: Date)] = []
        for (index, fixture) in fixtures.enumerated() {
            let day = Calendar.current.date(byAdding: .day, value: -index, to: today)!
            let capture = try await store.importData(fixture.data, filename: fixture.file, at: day.addingTimeInterval(12 * 3600))
            capture.title = fixture.file
            captures.append((fixture.name, capture, day))
        }
        let document = captures.last!.capture
        document.thumbnailRelativePath = "Previews/\(document.id.uuidString)/thumbnail.png"
        guard let thumbnailURL = store.previewURL(for: document) else {
            throw RenderError.message("Document fixture thumbnail path was rejected")
        }
        try FileManager.default.createDirectory(at: thumbnailURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.previewFixturePNG(width: 700, height: 1000, page: true).write(to: thumbnailURL)
        document.previewState = "ready"
        let previews = PreviewService(store: store)
        previews.process(captures.dropLast().map(\.capture))
        let deadline = Date().addingTimeInterval(8)
        while captures.dropLast().contains(where: { $0.capture.previewState == "loading" }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard captures.allSatisfy({ $0.capture.previewState == "ready" }) else {
            throw RenderError.message("Preview fit fixture thumbnails did not become ready")
        }
        try store.save()
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: RenderNotificationClient()))
        for mode in ["light", "dark"] {
            for fixture in captures {
                state.openCapture(fixture.capture.id)
                for width in [compactWidth, regularWidth] {
                    // Projects, title and provenance now precede the media.
                    // Expose its full rectangle; compact-window scrolling is
                    // covered separately by the responsive interaction suites.
                    try await snapshot(state, name: "preview-fit-\(fixture.name)", mode: mode, output: output,
                                       height: 680, width: width, requireCornerMarkers: fixture.capture.kind == .image)
                }
                if fixture.capture.kind == .image || fixture.capture.kind == .document {
                    state.route = .daily
                    state.selectedDay = fixture.day
                    state.dailyScrollID = nil
                    let widths: [CGFloat] = fixture.capture.kind == .document ? [compactWidth, regularWidth] : [compactWidth]
                    for width in widths {
                        try await snapshot(state, name: "preview-fit-thumbnail-\(fixture.name)", mode: mode,
                                           output: output, height: 680, width: width, requireCornerMarkers: true)
                    }
                }
            }
        }
    }

    /// Each marker has a colour absent from the monochrome fictional page and normal DaBin chrome.
    /// Finding all four is a raster check that catches a centred fill/crop of either aspect ratio.
    private static func cornerMarkerCounts(in bitmap: NSBitmapImageRep) -> [String: Int] {
        var counts = ["red": 0, "green": 0, "blue": 0, "orange": 0]
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.9 else { continue }
                let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
                if r > 0.75 && g < 0.3 && b < 0.3 { counts["red", default: 0] += 1 }
                if r < 0.3 && g > 0.6 && b < 0.4 { counts["green", default: 0] += 1 }
                if r < 0.3 && g < 0.5 && b > 0.75 { counts["blue", default: 0] += 1 }
                if r > 0.85 && g > 0.45 && g < 0.8 && b < 0.2 { counts["orange", default: 0] += 1 }
            }
        }
        return counts
    }

    private static func drawPreviewFixture(in context: CGContext, size: CGSize, page: Bool) {
        let width = size.width, height = size.height
        context.setFillColor(CGColor(gray: page ? 0.99 : 0.94, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let marker = min(width, height) * 0.14
        let inset = min(width, height) * 0.025
        for (rect, color) in [
            (CGRect(x: inset, y: inset, width: marker, height: marker), CGColor(red: 1, green: 0, blue: 0, alpha: 1)),
            (CGRect(x: width - marker - inset, y: inset, width: marker, height: marker), CGColor(red: 0, green: 0.85, blue: 0.2, alpha: 1)),
            (CGRect(x: inset, y: height - marker - inset, width: marker, height: marker), CGColor(red: 0, green: 0.25, blue: 1, alpha: 1)),
            (CGRect(x: width - marker - inset, y: height - marker - inset, width: marker, height: marker), CGColor(red: 1, green: 0.65, blue: 0, alpha: 1))
        ] {
            context.setFillColor(color)
            context.fill(rect)
        }
        context.setFillColor(CGColor(gray: 0.3, alpha: 1))
        let centerWidth = width * 0.52
        context.fill(CGRect(x: width * 0.24, y: height * 0.65, width: centerWidth, height: height * 0.018))
        context.setFillColor(CGColor(gray: 0.65, alpha: 1))
        for line in 0..<8 {
            context.fill(CGRect(x: width * 0.24, y: height * (0.59 - CGFloat(line) * 0.045),
                                width: centerWidth * (line.isMultiple(of: 3) ? 0.73 : 1), height: height * 0.008))
        }
    }

    private static func previewFixturePNG(width: Int, height: Int, page: Bool = false) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        drawPreviewFixture(in: context, size: CGSize(width: width, height: height), page: page)
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.message("Preview image encoding failed") }
        return data as Data
    }

    private static func previewFixturePDF(landscapeFirst: Bool) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw RenderError.message("PDF fixture context creation failed")
        }
        for landscape in [landscapeFirst, !landscapeFirst] {
            var page = CGRect(x: 0, y: 0, width: landscape ? 792 : 612, height: landscape ? 612 : 792)
            let box = NSData(bytes: &page, length: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
            drawPreviewFixture(in: context, size: page.size, page: true)
            context.endPDFPage()
        }
        context.closePDF()
        guard PDFDocument(data: data as Data)?.pageCount == 2 else {
            throw RenderError.message("Mixed orientation PDF fixture must contain two readable pages")
        }
        return data as Data
    }

    private static func firstView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews { if let match = firstView(type, in: child) { return match } }
        return nil
    }

    private static func fixturePNG() throws -> Data {
        let context = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.90, green: 0.88, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        for (rect, color) in [(CGRect(x: 50, y: 55, width: 470, height: 490), CGColor(red: 0.66, green: 0.62, blue: 0.72, alpha: 1)),
                              (CGRect(x: 550, y: 55, width: 300, height: 230), CGColor(red: 0.38, green: 0.39, blue: 0.38, alpha: 1)),
                              (CGRect(x: 550, y: 315, width: 300, height: 230), CGColor(red: 0.78, green: 0.75, blue: 0.70, alpha: 1))] {
            context.setFillColor(color)
            context.fill(rect)
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.message("Fixture image encoding failed") }
        return data as Data
    }
}

private enum RenderError: Error { case message(String) }
