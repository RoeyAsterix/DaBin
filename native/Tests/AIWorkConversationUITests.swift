import AppKit
import ApplicationServices
import Foundation
import PDFKit
import SwiftUI

@MainActor private final class ConversationFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var backingScaleFactor: CGFloat { 2 }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class ConversationReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class HandoffReviewFixture: ObservableObject {
    @Published var review: Int? = 1
    var started: [Int] = []
    var closed: [Int] = []
    var exported: [URL] = []
}

@MainActor private struct HandoffReviewFixtureView: View {
    @ObservedObject var fixture: HandoffReviewFixture
    let candidate: HandoffExportCandidate
    let directory: URL
    let firstWrite: AsyncStream<Void>

    var body: some View {
        if let review = fixture.review {
            AIWorkHandoffView(draft: AIWorkHandoffDraft(title: "Review \(review)", context: "Selected version"),
                copy: { _ in }, close: {
                    fixture.closed.append(review)
                    fixture.review = nil
                }, candidates: [candidate], exported: { fixture.exported.append($0) },
                saveArchive: { entries, _ in
                    fixture.started.append(review)
                    if review == 1 {
                        for await _ in firstWrite { break }
                    }
                    let zip = directory.appendingPathComponent("Review-\(review).zip")
                    try await Task.detached { try ShelfExport.write(entries, to: zip) }.value
                    return zip
                })
                .id(review)
        } else {
            Text("No review")
        }
    }
}

/// Keep the menu host on the presenting surface, as in Projects → AI chats.
/// A sheet is a separate preference tree: only the production import view may
/// establish its local host. Adding one here would conceal the live regression.
@MainActor private struct ClaudeDateSheetFixture: View {
    let width: CGFloat
    let save: (AIWorkReceipt) async throws -> Void
    @State private var presented = false

    var body: some View {
        Button("Import Claude chats") { presented = true }
            .accessibilityIdentifier("qa-open-claude-import")
            .sheet(isPresented: $presented) {
                ClaudeChatImportView(project: "Calendar client", save: save)
                    .frame(width: width, height: 720, alignment: .topLeading)
            }
    }
}

/// Reads public accessibility selectors only inside this process's fixture.
@MainActor private struct ConversationAX {
    let object: NSObject
    private func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }
    var identifier: String? { (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String) }
    var accessibleValue: String? { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) }
    var switchIsOn: Bool? {
        if let toggle = object as? NSSwitch { return toggle.state == .on }
        if let number = (value("accessibilityValue") as? NSNumber) ?? (attribute("AXValue") as? NSNumber) {
            return number.boolValue
        }
        switch accessibleValue?.lowercased() {
        case "on", "1": return true
        case "off", "0": return false
        default: return nil
        }
    }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), value("accessibilityValue"),
         attribute("AXTitle"), attribute("AXDescription"), attribute("AXValue")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    func press() -> Bool {
        if let toggle = object as? NSSwitch, toggle.isEnabled {
            toggle.performClick(nil)
            return true
        }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var enabled: Bool? {
        if let control = object as? NSControl { return control.isEnabled }
        if let number = attribute("AXEnabled") as? NSNumber { return number.boolValue }
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var children: [Any] {
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(name) as? [Any] { result += values }
        }
        if let values = attribute("AXChildren") as? [Any] { result += values }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

/// Exercises the production conversation pane using an isolated archive and in-process controls.
@main @MainActor private final class AIWorkConversationUITests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = AIWorkConversationUITests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("AI work UI verification failed: \(error)\n", stderr) }
            if result == 0 {
                print("PASS: AIWorkConversationUITests verified native interactions, verified originals, compact layout and exact task conversion.")
                print("COMPLETE: AIWorkConversationUITests finished every fixture and cleanup")
            }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "AIWorkConversationUITests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }
    private static func settle(_ view: NSView) async {
        for _ in 0..<6 { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(35)) }
    }
    private static func nodes(_ view: NSObject) -> [ConversationAX] {
        var result: [ConversationAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 60, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ConversationAX(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    private static func withSurface<Content: View>(_ view: Content, width: CGFloat, zoom: CGFloat, dark: Bool,
                                 style: WorkspaceStyle = .classic, animationsEnabled: Bool = false,
                                 height: CGFloat = 640, textSize: DaBinTextSize = .standard,
                                 body: (NSView, NSWindow) async throws -> Void) async throws {
        let size = CGSize(width: width, height: height)
        let host = NSHostingView(rootView: view
            .daBinBubbleMenuHost()
            .environment(\.daBinWorkspaceStyle, style)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: zoom))
            .daBinTextSize(textSize)
            .environment(\.displayScale, 2)
            .environment(\.daBinTooltipsEnabled, false)
            .transaction {
                if !animationsEnabled { $0.animation = nil; $0.disablesAnimations = true }
            }
            .preferredColorScheme(dark ? .dark : .light)
            .background(Palette.background))
        host.frame = NSRect(origin: .zero, size: size)
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.appearance = appearance
        let window = ConversationFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = appearance; window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderBack(nil)
        window.setFrame(NSRect(x: -20_000, y: -20_000, width: width, height: size.height), display: true)
        await settle(host)
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        print("Own fixture AX status", activation.rawValue)
        await settle(host)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow && !window.isMainWindow,
                   "Conversation fixture remains offscreen without taking focus")
        try expect(abs(host.bounds.width - width) < 1, "Native fixture keeps its requested width")
        try await body(host, window)
    }

    private static func press(_ id: String, in host: NSView) async throws {
        for _ in 0..<20 {
            if nodes(host).contains(where: { $0.identifier == id && $0.press() }) {
                await settle(host)
                return
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        throw failure("Could not activate " + id)
    }

    private static func verifyAIFileTypeSettings(state: AppState, theme: ThemeSettings, root: URL) async throws {
        let history = root.appendingPathComponent("settings-test-history")
        let workspace = root.appendingPathComponent("settings-test-workspace")
        for folder in [history, workspace] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let path = try AIWorkExportFolder.workspacePath(workspace)
        try state.aiWorkSync.connectProjectHistory(folder: history, workspace: path, threadIDs: ["selected"],
                                                   destination: "Storage example", since: nil)
        await state.aiWorkSync.waitForSync()
        defer { state.aiWorkSync.disconnect() }
        let sync = state.aiWorkSync
        let suite = "DaBin.HistoryRecoveryUI." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite), let connection = sync.connection else {
            throw failure("Missing isolated recovery fixture")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let inaccessible = AIWorkSyncController.Connection(bookmark: Data([0]), workspace: path, since: nil,
            paused: true, source: .codexSessions, projects: connection.projects)
        defaults.set(try JSONEncoder().encode(inaccessible), forKey: "DaBin.aiWork.connection.v1")
        let recovering = AIWorkSyncController(store: state.store, defaults: defaults)
        recovering.start()
        try await withSurface(AIWorkSettingsSection(sync: recovering, projects: []) { _ in }, width: 380,
                              zoom: 1, dark: false) { host, _ in
            let controls = nodes(host)
            try expect(recovering.needsHistoryAccess && controls.contains { $0.label == "Reconnect Codex history…" }
                       && controls.contains { $0.label.contains("1 saved project") },
                       "A failed saved grant keeps the project choices and offers direct folder recovery")
        }
        try await withSurface(AIWorkSettingsSection(sync: sync, projects: []) { _ in }, width: 380,
                              zoom: 1, dark: false) { host, _ in
            try expect(nodes(host).contains { $0.identifier == "ai-work-change-history-folder" }
                       && nodes(host).contains { $0.label.contains(history.lastPathComponent) },
                       "A working connection shows its source and can change it without disconnecting")
            try await press("ai-work-automatic-imports", in: host)
            try expect(sync.connection?.paused == true, "Switching off pauses the connected project")
        }
        try await withSurface(AIWorkSettingsSection(sync: sync, projects: []) { _ in }, width: 380,
                              zoom: 1, dark: false) { host, _ in
            let toggle = nodes(host).compactMap { $0.object as? NSSwitch }.first {
                $0.accessibilityIdentifier() == "ai-work-automatic-imports"
            }
            try expect(toggle?.state == .off, "Reopening Settings reflects the saved paused state")
            try await press("ai-work-automatic-imports", in: host)
            try expect(sync.connection?.paused == false && toggle?.state == .on,
                       "The same switch resumes automatic imports")
            await sync.waitForSync()
        }
        try await withSurface(SettingsScreen(state: state, theme: theme), width: 455,
                              zoom: 1, dark: false, style: .bubble) { host, window in
            try await press("settings-tab-aiTools", in: host)
            try expect(!state.aiWorkSync.nittyGrittyEnabled && !nodes(host).contains { $0.identifier == "settings-codex-file-types" },
                       "AI Tools starts with the simple deliverable import")
            try await press("settings-nitty-gritty-mode", in: host)
            try expect(state.aiWorkSync.nittyGrittyEnabled, "The AI Tools switch enables per-project file controls")
            try await press("settings-nitty-gritty-mode", in: host)
            try expect(!state.aiWorkSync.nittyGrittyEnabled && !nodes(host).contains { $0.identifier == "settings-codex-file-types" },
                       "Turning the mode off restores the simple AI Tools controls")
            try await press("settings-nitty-gritty-mode", in: host)
            try await press("settings-codex-file-types", in: host)
            for _ in 0..<18 where !nodes(host).contains(where: { $0.identifier == "codex-project-import" }) {
                await settle(host)
            }
            try expect(window.attachedSheet == nil && nodes(host).contains { $0.identifier == "codex-project-import" },
                       "AI Tools opens the native Codex project chooser in the same window")
            try await press("codex-project-cancel", in: host)
            try expect(!nodes(host).contains { $0.identifier == "codex-project-import" }
                && nodes(host).contains { $0.identifier == "settings-title" }
                && nodes(host).contains { $0.identifier == "ai-work-settings" },
                       "Cancelling Codex import restores the AI Tools controls inside Settings")
            try await press("settings-tab-aiTools", in: host)
            try expect(sync.nittyGrittyEnabled && nodes(host).contains { $0.identifier == "settings-codex-file-types" },
                       "The AI Tools file-type preference remains enabled after closing Codex import")
        }
    }

    private static func approvalAppearance(_ identifier: String, in host: NSView) throws
        -> (label: String, width: CGFloat, greenFraction: Double) {
        guard let node = nodes(host).first(where: { $0.identifier == identifier && !$0.frame.isEmpty }),
              let window = host.window else { throw failure("Missing approval button frame") }
        let bounds = host.convert(window.convertFromScreen(node.frame), from: nil).intersection(host.bounds).integral
        guard !bounds.isEmpty, let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw failure("Cannot render approval button")
        }
        host.cacheDisplay(in: bounds, to: bitmap)
        var greenPixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.alphaComponent > 0.8,
                   color.greenComponent - color.redComponent > 0.12,
                   color.greenComponent - color.blueComponent > 0.08 { greenPixels += 1 }
            }
        }
        return (node.label, node.frame.width, Double(greenPixels) / Double(bitmap.pixelsWide * bitmap.pixelsHigh))
    }

    private static func verifyApproval(state: AppState) async throws {
        let output = AIWorkReceipt.Output(id: "draft", path: "brief.txt", operation: "created", content: Data("Chosen".utf8))
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Review",
            threadID: "review", threadTitle: "Brief", parentThreadID: nil, turnID: "draft", occurredAt: Date(),
            prompt: "Write the brief.", outputs: [output])
        guard let capture = try await state.store.importAIWork(receipt, projectName: "Approval fixture").first else {
            throw failure("Missing approval fixture")
        }
        let control = "ai-version-approval-" + capture.id.uuidString
        for (style, width, dark) in [(WorkspaceStyle.classic, CGFloat(380), false),
                                     (.orbit, CGFloat(400), true), (.bubble, CGFloat(380), false)] {
          try await withSurface(AIWorkConversationView(state: state, anchor: capture, onClose: {}),
                                width: width, zoom: 1, dark: dark, style: style) { host, _ in
            @MainActor func pressPresented(_ id: String) async throws {
                for _ in 0..<24 {
                    for surface in [host] + NSApp.windows.filter(\.isVisible).compactMap(\.contentView) {
                        if nodes(surface).contains(where: { $0.identifier == id && $0.press() }) {
                            await settle(host)
                            return
                        }
                    }
                    try await Task.sleep(for: .milliseconds(60))
                }
                throw failure("Missing approval action " + id)
            }
            let initial = try approvalAppearance(control, in: host)
            try expect(initial.label == "Approve" && initial.greenFraction < 0.01,
                       "An unapproved version has a neutral action")
            try await press(control, in: host)
            try await pressPresented("ai-approval-save")
            try expect(capture.aiApproval != nil && capture.aiApproval?.reason == nil, "A native approval marks only this file without requiring a reason")
            let approved = try approvalAppearance(control, in: host)
            try expect(approved.label == "Approved" && approved.greenFraction > initial.greenFraction + 0.025,
                       "Saving approval renders the green Approved control (green area \(approved.greenFraction))")
            try expect(abs(approved.width - initial.width) < 2, "Approving a file keeps adjacent controls in place")
            try snapshotReader(host, name: "reader-approved-" + style.rawValue + "-" + String(Int(width)) + "-" + (dark ? "dark" : "light"))
            try await press(control, in: host)
            try await pressPresented("ai-approval-remove")
            try expect(capture.aiApproval == nil, "The approval popover can remove the user’s mark")
            let removed = try approvalAppearance(control, in: host)
            try expect(removed.label == initial.label && removed.greenFraction < 0.01,
                       "Removing approval restores the neutral action")
          }
        }
    }

    private static func verifyManagedCards(state: AppState, theme: ThemeSettings, export: DayExportActionController) async throws {
        let project = "Atlas delivery review"
        let other = try state.store.createNote(text: "Keep the trail map", projectName: project)
        func deliver(_ turn: Int) async throws -> Capture {
            let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Atlas",
                threadID: "management", threadTitle: "Field guide", parentThreadID: nil, turnID: "v\(turn)",
                occurredAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(turn)),
                prompt: "Save the field guide.", outputs: [.init(id: "guide", path: "exports/Field guide.md",
                    operation: turn == 1 ? "created" : "updated", content: Data("Guide version \(turn)".utf8))])
            let rows = try await state.store.importAIWork(receipt, projectName: project)
            guard let result = rows.first else { throw failure("Missing management fixture deliverable") }
            return result
        }
        let first = try await deliver(1), latest = try await deliver(2)
        let ids = Set([first.id, latest.id])
        _ = state.navigateProject(project)
        state.route = .library
        state.navigateWorkspaceMode(.collection)
        let board = BoardView(state: state, theme: theme, dayExportController: export)
        defer { state.showingProjectManagement = false }
        try await withSurface(board, width: 400, zoom: 1, dark: false, style: .bubble) { host, window in
            @MainActor func answer(_ title: String) async throws {
                for _ in 0..<40 {
                    if let sheet = window.attachedSheet, let content = sheet.contentView {
                        let buttons = nodes(content).compactMap { node in
                            node.object as? NSButton ?? (node.object as? NSButtonCell)?.controlView as? NSButton
                        }
                        if let button = buttons.first(where: { $0.title == title && $0.isEnabled && $0.action != nil }) {
                            button.performClick(nil)
                            for _ in 0..<20 {
                                await settle(host)
                                if window.attachedSheet !== sheet && !state.isArchiveOperationRunning { return }
                            }
                            throw failure("The native card confirmation did not dismiss.")
                        }
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                throw failure("Missing native card confirmation button: " + title)
            }
            try await press("project-select-capture:" + latest.id.uuidString, in: host)
            state.presentProjectManagement(project: project)
            await settle(host)
            guard let projectSearch = nodes(host).compactMap({ $0.object as? NSTextField })
                .first(where: { $0.accessibilityIdentifier() == "project-management-search" }) else {
                throw failure("Missing project browser search")
            }
            projectSearch.stringValue = project
            projectSearch.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: projectSearch))
            await settle(host)
            try await press("project-management-cards", in: host)
            let currentRow = "project-management-card-capture:" + latest.id.uuidString
            let manager = nodes(host)
            guard let viewport = manager.first(where: { $0.identifier == "project-management-content" }),
                  let title = manager.first(where: { $0.identifier == "project-management-selected-name" }) else {
                throw failure("Missing card manager or selected project")
            }
            let titleInset = viewport.frame.maxY - title.frame.maxY
            try expect(title.label == project && (0...32).contains(titleInset),
                       "The selected project immediately follows the card manager header at 400pt (measured \(titleInset)pt)")
            try expect(!manager.contains { $0.identifier == "project-management-list" },
                       "Inactive project rows reserve no space while managing cards")
            for id in [currentRow, "project-management-find-card", "project-management-cards-archive", "project-management-cards-delete"] {
                try expect(manager.contains { $0.identifier == id && $0.enabled != false && !$0.frame.isEmpty && viewport.frame.contains($0.frame) },
                           "Card control is enabled and visible in the compact viewport: " + id)
            }
            try expect(manager.contains { $0.identifier == "project-management-cards-done" && $0.enabled != false && window.frame.contains($0.frame) },
                       "The compact card manager has an accessible exit")
            try expect(nodes(host).contains { $0.identifier == currentRow }
                       && !nodes(host).contains { $0.identifier == "project-management-card-capture:" + first.id.uuidString },
                       "Manage cards shows the same latest file as the project board")
            try expect(nodes(host).contains { $0.label == "1 selected" },
                       "Manage cards preserves the board's checked deliverable")
            if let field = nodes(host).compactMap({ $0.object as? NSTextField }).first(where: { $0.placeholderString == "Find a card" }) {
                field.stringValue = "trail map"
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                await settle(host)
                try expect(nodes(host).contains { $0.label.contains("1 outside this search") } &&
                           !nodes(host).contains { $0.identifier == currentRow },
                           "Finding another card keeps a checked deliverable and reports the hidden selection")
            } else { throw failure("Missing the manager’s Find a card field") }
            try await press("project-management-cards-archive", in: host)
            try expect(state.pendingCardManagement?.captureIDs == ids && state.pendingCardManagement?.itemCount == 1 &&
                       state.pendingCardManagement?.message.contains("1 earlier version") == true,
                       "Confirmation explains the exact extra revision covered by one checked file")
            try await answer("Cancel")
            try expect(ids.isSubset(of: Set(state.activeCaptures.map(\.id))), "Cancel keeps both versions and the selection")
            try await press("project-management-cards-archive", in: host)
            try await answer("Archive")
            try expect(ids.isDisjoint(with: state.activeCaptures.map(\.id)) && state.activeCaptures.contains { $0.id == other.id },
                       "Archiving the selected deliverable removes both versions and leaves the other card active")
            let restored = await state.restoreArchivedCards(captures: [first, latest])
            try expect(restored, "Archived file versions are restorable")
            try await press("project-management-cards-done", in: host)
            let browser = nodes(host)
            try expect(browser.contains { $0.identifier == "project-management-row-" + project && $0.enabled != false }
                       && browser.contains { $0.identifier == "project-management-selected-name" && $0.label == project },
                       "Done with cards returns to the selected project in the browser")
            try expect(browser.compactMap { $0.object as? NSTextField }.contains {
                $0.accessibilityIdentifier() == "project-management-search" && $0.stringValue == project && $0.isEnabled
            }, "Closing cards restores the project search and its filter")
            try await press("project-management-cards", in: host)
            if !nodes(host).contains(where: { $0.label == "1 selected" }) {
                try await press(currentRow, in: host)
            }
            try await press("project-management-cards-delete", in: host)
            try await answer("Delete")
            let deleted = state.store.trashedCaptures.filter { ids.contains($0.id) }
            try expect(Set(deleted.map(\.id)) == ids && state.store.captures.contains { $0.id == other.id } &&
                       !state.workspace.isProjectArchived(project),
                       "Delete moves only the confirmed file records to Recently Deleted and keeps the project")
            for capture in deleted { await state.restoreCapture(capture) }
            try expect(ids.isSubset(of: Set(state.store.captures.map(\.id))), "Each deleted version remains recoverable")
        }
    }

    private static func verifyCardReadingSizes(store: CaptureStore, reference: Capture) async throws {
        try expect(AIWorkConversationFile.textDesign(filename: "Notes.MD", kind: .document) == .default
            && AIWorkConversationFile.textDesign(filename: "plan.txt", kind: .text) == .default
            && AIWorkConversationFile.textDesign(filename: "layout.swift", kind: .text) == .monospaced,
            "Prose previews use the reading face while code keeps its alignment")

        var heights: [CGFloat] = []
        for size in [DaBinTextSize.standard, .extraLarge] {
            let card = AIWorkCardTile(store: store, capture: reference, compact: true, narrow: true)
                .fixedSize(horizontal: false, vertical: true).padding(8).daBinTextSize(size)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            try await withSurface(card, width: 210, zoom: 1, dark: false) { host, window in
                let elements = nodes(host)
                guard let filename = elements.first(where: { $0.identifier == "ai-card-name-" + reference.id.uuidString }),
                      let prompt = elements.first(where: { $0.identifier == "ai-card-prompt-" + reference.id.uuidString })
                else { throw failure("Missing fallback prompt or filename at text size \(size.rawValue)") }
                try expect(prompt.frame.minY >= filename.frame.maxY - 1 && window.frame.contains(prompt.frame)
                    && prompt.label.contains(reference.aiWork!.prompt),
                    "Compact cards lead with the complete accessible fallback prompt at each text size")
                try expect(!elements.contains { $0.identifier == "ai-card-source-" + reference.id.uuidString },
                    "The preview tile leaves source navigation to the interactive card footer")
                try expect(elements.contains { $0.identifier == "ai-card-name-" + reference.id.uuidString
                    && $0.label == reference.aiWork?.cardHeading },
                    "A prompt fallback identifies the file the user is looking for")
                try expect(elements.contains { $0.identifier == "ai-card-availability-" + reference.id.uuidString
                    && $0.label == "Reference only" },
                    "A missing saved copy is clearly distinguished from an available file")
                let lineHeight = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size.points(15)))
                try expect(prompt.frame.height <= ceil(lineHeight) * 2 + 6,
                           "A long prompt stays within two reading lines at \(size.rawValue)% instead of expanding the card")
                heights.append(prompt.frame.height)
            }
        }
        try expect(heights[1] > heights[0], "Larger text gives the fallback prompt more reading space")
    }

    /// Exercise actual footer widths independently from the window/inspector
    /// split. Readable unified controls should wrap, never shrink or overlap.
    private static func verifyCompactFileActionWidths(state: AppState, capture: Capture) async throws {
        let definitions = [
            ("ai-download-file-" + capture.id.uuidString, "Download"),
            ("ai-drag-file-" + capture.id.uuidString, "Drag saved file"),
            ("ai-card-chat-" + capture.id.uuidString, "View chat"),
            ("ai-original-file-" + capture.id.uuidString, "Open in Codex")
        ]
        for width: CGFloat in [224, 360] {
            let surface = VStack(alignment: .leading, spacing: 0) {
                AIWorkCardActions(state: state, capture: capture)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.unifiedTaskActionControls, true)
            try await withSurface(surface, width: width, zoom: 1, dark: false, style: .bubble,
                                  height: 140, textSize: .standard) { host, window in
                let elements = nodes(host)
                guard let footer = elements.first(where: {
                    $0.identifier == "ai-card-actions-" + capture.id.uuidString && !$0.frame.isEmpty
                }) else { throw failure("The isolated compact file footer is missing") }
                let actions = try definitions.map { identifier, label in
                    let matches = elements.filter { $0.identifier == identifier && !$0.frame.isEmpty }
                    guard let action = matches.first else { throw failure("The isolated footer is missing " + identifier) }
                    try expect(matches.allSatisfy { $0.label == label }
                        && Set(matches.map { NSStringFromRect($0.frame) }).count == 1,
                        "Each isolated footer command has one readable label and visible position")
                    return action
                }
                let detail = "width=\(width), footer=\(NSStringFromRect(footer.frame)), actions=\(actions.map { NSStringFromRect($0.frame) })"
                // SwiftUI reports this AX container as the tight union of its
                // controls. The native host supplies the actual layout proposal.
                try expect(abs(host.bounds.width - width) <= 1
                    && abs(window.contentLayoutRect.width - width) <= 1,
                    "The isolated test keeps its actual requested layout width: " + detail)
                try expect(actions.allSatisfy {
                    $0.enabled != false && $0.frame.width >= 28 && $0.frame.height >= 28
                        && footer.frame.insetBy(dx: -1, dy: -1).contains($0.frame)
                        && window.frame.insetBy(dx: -1, dy: -1).contains($0.frame)
                }, "Every compact command remains reachable and contained: " + detail)
                for (index, action) in actions.enumerated() {
                    try expect(!actions.dropFirst(index + 1).contains { action.frame.intersects($0.frame) },
                               "The isolated footer has no overlapping action targets: " + detail)
                }
                let sameRow = actions.allSatisfy { abs($0.frame.midY - actions[0].frame.midY) <= 2 }
                if width == 360 {
                    try expect(sameRow, "A wide file footer keeps all four commands on one row: " + detail)
                }
                try expect(abs(actions[0].frame.midY - actions[1].frame.midY) <= 2
                    && actions[0].frame.maxX <= actions[1].frame.minX
                    && actions.dropFirst(2).allSatisfy { $0.frame.midY <= actions[1].frame.midY + 2 },
                    "Download and Drag stay together ahead of secondary actions: " + detail)
                print("AI isolated file footer: " + detail)
                try snapshotReader(host, name: "compact-file-footer-bubble-\(Int(width))-light")
            }
        }
    }

    private static func verifyDeliverableCards(state: AppState, theme: ThemeSettings,
                                               export: DayExportActionController, pdf: Capture) async throws {
        let project = "Preview proof"
        let work = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Preview",
            threadID: "reference", threadTitle: "Slide deck", parentThreadID: nil, turnID: "one",
            occurredAt: pdf.capturedAt, prompt: "Make a slide deck showing the revised trail route. Include the meeting point at Birch Gate, the shared packing list, and the new directions for walkers joining the group after lunch.",
            outputs: [.init(id: "slides", path: "trail.pptx", operation: "referenced", content: nil)])
        let saved = try await state.store.importAIWork(work, projectName: project)
        guard let reference = saved.first else { throw failure("Missing reference-only deliverable") }
        try expect(reference.aiWork?.originalSourceURL == nil
            && reference.aiWork.flatMap({ CodexCurrentFile.recordedURL($0) }) != nil,
            "The path-only reference fixture has no external conversation link and retains its recorded project file")
        try await verifyCardReadingSizes(store: state.store, reference: reference)
        try await verifyCardTextFallback(store: state.store)
        let previousIndexedText = pdf.indexedText
        let indexedPDFText = "Readability fixture extracted from the saved PDF"
        pdf.indexedText = indexedPDFText
        state.assignProject(pdf, name: project)
        let originalStyle = theme.workspaceStyle
        let originalTextSize = theme.textSize
        let originalZoom = state.workspaceZoom.factor
        defer {
            theme.setWorkspaceStyle(originalStyle)
            theme.setTextSize(originalTextSize)
            state.workspaceZoom.setFactor(originalZoom)
            pdf.indexedText = previousIndexedText
            state.assignProject(pdf, name: nil)
            state.navigateProject(nil)
            state.route = .weekly
        }
        state.navigateProject(project)
        state.navigateWorkspaceMode(.collection)
        state.route = .library
        try await verifyCompactFileActionWidths(state: state, capture: pdf)
        let layouts: [(width: CGFloat, style: WorkspaceStyle, textSize: DaBinTextSize, zoom: CGFloat, dark: Bool, height: CGFloat)] = [
            (380, .classic, .standard, 1, false, 640),
            (1060, .bubble, .standard, 1, false, 640),
            (340, .bubble, .standard, 1, true, 900),
            (380, .bubble, .extraLarge, 1.5, false, 900)
        ]
        for layout in layouts {
            let width = layout.width, style = layout.style
            theme.setWorkspaceStyle(style)
            // BoardView owns these environments, so set the real settings rather
            // than only changing the outer fixture's otherwise overridden values.
            theme.setTextSize(layout.textSize)
            state.workspaceZoom.setFactor(layout.zoom)
            var opened: [URL] = []
            let board = BoardView(state: state, theme: theme, dayExportController: export)
                .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
            try await withSurface(board, width: width, zoom: layout.zoom, dark: layout.dark, style: style,
                                  height: layout.height, textSize: layout.textSize) { host, window in
                let previewID = "project-preview-" + ProjectWorkspaceItem.capture(reference).id
                let fallbackID = "ai-card-prompt-" + reference.id.uuidString
                let pdfID = "ai-card-file-" + pdf.id.uuidString
                let pdfPreviewID = "project-preview-" + ProjectWorkspaceItem.capture(pdf).id
                let pdfDownloadID = "ai-download-file-" + pdf.id.uuidString
                let referenceOriginalID = "ai-original-file-" + reference.id.uuidString
                let pdfChatID = "ai-card-chat-" + pdf.id.uuidString
                let referenceChatID = "ai-card-chat-" + reference.id.uuidString
                var cardNodes = nodes(host)
                for _ in 0..<15 where !cardNodes.contains(where: { $0.identifier == pdfID }) {
                    await settle(host)
                    cardNodes = nodes(host)
                }
                try snapshotReader(host, name: "project-ai-cards-\(style.rawValue)-\(Int(width))-text\(layout.textSize.rawValue)-zoom\(Int(layout.zoom * 100))-\(layout.dark ? "dark" : "light")")
                @MainActor func ownedProjectScroll() throws -> NSScrollView {
                    guard let viewport = nodes(host).first(where: { $0.identifier == "project-items" && !$0.frame.isEmpty }) else {
                        throw failure("The project must expose its current semantic reading viewport")
                    }
                    var scrolls: [NSScrollView] = []
                    func visit(_ view: NSView) {
                        if let scroll = view as? NSScrollView, scroll.window === window,
                           !scroll.isHiddenOrHasHiddenAncestor { scrolls.append(scroll) }
                        view.subviews.forEach(visit)
                    }
                    visit(host)
                    guard let scroll = scrolls.first(where: {
                        let actual = window.convertToScreen($0.convert($0.bounds, to: nil))
                        return abs(actual.minX - viewport.frame.minX) < 1 && abs(actual.minY - viewport.frame.minY) < 1
                            && abs(actual.width - viewport.frame.width) < 1 && abs(actual.height - viewport.frame.height) < 1
                    }) else { throw failure("No owned native scroll view matches the current project viewport: " + NSStringFromRect(viewport.frame)) }
                    return scroll
                }
                @MainActor func revealProjectControl(_ identifier: String) async throws {
                    let scroll = try ownedProjectScroll()
                    guard let document = scroll.documentView else { throw failure("The project reading document is missing") }
                    for _ in 0..<8 {
                        cardNodes = nodes(host)
                        if let control = cardNodes.first(where: { $0.identifier == identifier && !$0.frame.isEmpty }) {
                            let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
                            if viewport.insetBy(dx: -1, dy: -1).contains(control.frame)
                                && window.frame.insetBy(dx: -2, dy: -2).contains(control.frame) { return }
                            let target = document.convert(window.convertFromScreen(control.frame), from: nil)
                            let clip = scroll.contentView.bounds
                            let requested = NSRect(x: clip.minX, y: target.midY - clip.height / 2, width: clip.width, height: clip.height)
                            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(requested).origin)
                            scroll.reflectScrolledClipView(scroll.contentView)
                            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
                            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
                        }
                        await settle(host)
                    }
                    throw failure("The actual project viewport could not reveal " + identifier)
                }
                @MainActor func pressProjectControl(_ identifier: String) async throws {
                    try await revealProjectControl(identifier)
                    // Re-resolve after scrolling; do not activate a stale AX row.
                    try await press(identifier, in: host)
                }
                @MainActor func footerControl(_ identifier: String, label: String) throws -> ConversationAX {
                    let matches = cardNodes.filter { $0.identifier == identifier && !$0.frame.isEmpty }
                    guard let control = matches.first else { throw failure("Missing compact card action " + identifier) }
                    let observed = matches.map {
                        "label=\(String(reflecting: $0.label)), frame=\(NSStringFromRect($0.frame)), enabled=\(String(describing: $0.enabled))"
                    }.joined(separator: "; ")
                    // SwiftUI may expose one control through more than one AX
                    // representation. Distinct visible frames would be duplicate actions.
                    try expect(Set(matches.map { NSStringFromRect($0.frame) }).count == 1
                        && matches.allSatisfy { $0.label == label },
                        "The card exposes one clearly named action for \(identifier), expected \(String(reflecting: label)); observed: \(observed)")
                    try expect(control.enabled != false && control.frame.width >= 28 && control.frame.height >= 28
                        && window.frame.insetBy(dx: -2, dy: -2).contains(control.frame),
                        "Compact \(label) retains a visible 28-point target at \(Int(width)) points and \(layout.textSize.rawValue)% text; window=\(NSStringFromRect(window.frame)); observed: \(observed)")
                    return control
                }
                let sourceID = "ai-original-file-" + pdf.id.uuidString
                let footerDefinitions: [(Capture, [(String, String)])] = [
                    (pdf, [(pdfDownloadID, "Download"), ("ai-drag-file-" + pdf.id.uuidString, "Drag saved file"),
                           (pdfChatID, "View chat"), (sourceID, "Open in Codex")]),
                    (reference, [(referenceOriginalID, "Find current file"), (referenceChatID, "View chat")])
                ]
                for (capture, definitions) in footerDefinitions {
                    try await revealProjectControl("ai-card-actions-" + capture.id.uuidString)
                    cardNodes = nodes(host)
                    let actions = try definitions.map { try footerControl($0.0, label: $0.1) }
                    guard let footer = cardNodes.first(where: {
                        $0.identifier == "ai-card-actions-" + capture.id.uuidString && !$0.frame.isEmpty
                    }) else { throw failure("The compact file card must expose its own action footer") }
                    try expect(actions.allSatisfy { footer.frame.insetBy(dx: -2, dy: -2).contains($0.frame) },
                        "Every file command stays inside its own footer")
                    for (index, action) in actions.enumerated() {
                        for other in actions.dropFirst(index + 1) {
                            try expect(!action.frame.intersects(other.frame),
                                "File commands have independent compact hit targets")
                        }
                    }
                    // AX containers are a tight union of their children, so a
                    // wrapped footer cannot tell us how much width was allocated.
                    // Use the real native card marker and its existing insets.
                    let scroll = try ownedProjectScroll()
                    let identity = ProjectWorkspaceIdentity.capture(capture.id)
                    let cardFrames = WorkspaceZoomScrollAnchors.materializedFrames(near: scroll.contentView)
                    guard let cardFrame = cardFrames[identity], cardFrame.width > 0,
                          let document = scroll.documentView else {
                        throw failure("Missing allocated native card frame for " + identity
                            + "; materialized=" + cardFrames.keys.sorted().joined(separator: ","))
                    }
                    let insets = style.usesRoundedSurfaces
                        ? DaBinBubbleShape.contentInsets(for: capture.isTask ? .task : .card)
                        : EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
                    let allocatedContentWidth = cardFrame.width - insets.leading - insets.trailing
                    let cardOnScreen = window.convertToScreen(document.convert(cardFrame, to: nil))
                    let contentLeft = cardOnScreen.minX + insets.leading
                    try expect(allocatedContentWidth > 0 && actions.allSatisfy {
                        $0.frame.minX >= contentLeft - 1
                            && $0.frame.maxX <= contentLeft + allocatedContentWidth + 1
                    }, "AI actions remain inside their independently measured card content width")
                    let requiredRowWidth = actions.reduce(CGFloat(0)) { $0 + $1.frame.width }
                        + 5 * CGFloat(max(0, actions.count - 1))
                    let sameRow = actions.allSatisfy { abs($0.frame.midY - actions[0].frame.midY) <= 2 }
                    let rowFits = requiredRowWidth <= allocatedContentWidth + 1
                    let geometry = "allocatedWidth=\(allocatedContentWidth), card=\(NSStringFromRect(cardOnScreen)), footerAX=\(NSStringFromRect(footer.frame)), requiredRowWidth=\(requiredRowWidth), controls=\(actions.map { NSStringFromRect($0.frame) })"
                    print("AI file footer \(style.rawValue) window=\(Int(width)) text=\(layout.textSize.rawValue): \(geometry)")
                    try expect(rowFits ? sameRow : !sameRow,
                        "AI file actions stay on one row when they fit and wrap whole controls otherwise: " + geometry)
                    let footerKind = capture.id == pdf.id ? "saved" : "reference"
                    try snapshotReader(host, name: "project-ai-footer-\(footerKind)-\(style.rawValue)-\(Int(width))-text\(layout.textSize.rawValue)-zoom\(Int(layout.zoom * 100))-\(layout.dark ? "dark" : "light")")
                }
                try await revealProjectControl("ai-card-actions-" + pdf.id.uuidString)
                cardNodes = nodes(host)
                guard let source = cardNodes.first(where: { $0.identifier == sourceID }),
                      let pdfChat = cardNodes.first(where: { $0.identifier == pdfChatID }),
                      let pdfDownload = cardNodes.first(where: { $0.identifier == pdfDownloadID }),
                      let referenceSource = cardNodes.first(where: { $0.identifier == referenceOriginalID }),
                      let referenceChat = cardNodes.first(where: { $0.identifier == referenceChatID }) else {
                    throw failure("Both actual project footers must remain available after native scrolling")
                }
                try await pressProjectControl(sourceID)
                try expect(opened.count == 1 && opened.first == pdf.aiWork?.sourceConversationURL && state.route == .library
                    && state.aiWorkThreadCaptureID == nil,
                           "The card source shortcut opens its exact thread and keeps the project board in place")
                guard let fallback = cardNodes.first(where: { $0.identifier == fallbackID }),
                      let tile = cardNodes.first(where: { $0.identifier == previewID }) else {
                    throw failure("Project must render a referenced file's prompt inside its preview button")
                }
                try expect(fallback.label.contains(work.prompt) && tile.frame.insetBy(dx: -2, dy: -2).contains(fallback.frame),
                           "The exact producing prompt is contained within the reference card")
                let referencePromptFrames = cardNodes.filter { $0.identifier == fallbackID && !$0.frame.isEmpty }.map(\.frame)
                try expect(referencePromptFrames.allSatisfy { $0.equalTo(fallback.frame) }
                    && !cardNodes.contains { $0.identifier == "project-codex-chat-" + reference.id.uuidString
                        || $0.identifier == "ai-drag-file-" + reference.id.uuidString
                        || $0.identifier == "ai-card-source-" + reference.id.uuidString },
                    "The reference has one prompt and one real Chat action without a decorative source row or a misleading saved-file drag")
                try expect(cardNodes.contains { $0.identifier == pdfID && $0.frame.height > 30 },
                           "Project displays the saved PDF itself in the card")
                if let artwork = cardNodes.first(where: { $0.identifier == pdfID }) {
                    try expect(artwork.frame.minY >= source.frame.maxY - 1
                        && !artwork.label.contains(indexedPDFText),
                        "Project cards show the verified PDF before their compact actions, even when extracted text is available")
                } else { throw failure("The saved file card is missing its source or artwork") }
                try expect(!cardNodes.contains { $0.identifier == "ai-card-prompt-" + pdf.id.uuidString
                    || $0.identifier == "ai-file-retention-" + pdf.id.uuidString
                    || $0.identifier == "ai-card-source-" + pdf.id.uuidString },
                    "Verified artwork leads without a duplicate prompt, decorative source or saved-copy status row")
                try expect(cardNodes.contains { $0.identifier == "ai-card-name-" + pdf.id.uuidString
                    && $0.label == pdf.aiWork?.cardHeading },
                    "The file preview has a recognisable filename")
                guard let pdfPreview = cardNodes.first(where: { $0.identifier == pdfPreviewID && !$0.frame.isEmpty }) else {
                    throw failure("A Codex project card needs a visible, independent download control")
                }
                try expect([source, pdfChat, pdfDownload].allSatisfy { !pdfPreview.frame.intersects($0.frame) }
                    && [referenceSource, referenceChat].allSatisfy { !tile.frame.intersects($0.frame) },
                    "Compact file actions remain outside the file and prompt preview surfaces")
                try await pressProjectControl(referenceChatID)
                try expect(state.aiWorkThreadCaptureID == reference.id && state.route == .library
                    && nodes(host).contains { $0.label.contains(work.prompt) },
                    "The real Chat button opens the reference's complete producing exchange in the same project window")
                state.closeAIWorkThread()
                await settle(host)
                try await pressProjectControl(pdfChatID)
                try expect(state.aiWorkThreadCaptureID == pdf.id && state.route == .library && opened.count == 1,
                    "The saved PDF's Chat button opens its own exchange without opening its external source")
                state.closeAIWorkThread()
                await settle(host)
                try await pressProjectControl(previewID)
                try expect(state.aiWorkThreadCaptureID == reference.id && state.route == .library,
                           "An ordinary click on the prompt tile opens the designed chat from Projects")
                try expect(nodes(host).contains { $0.label.contains(work.prompt) },
                           "Opening the card reveals the entire producing prompt, including its last sentence")
                state.closeAIWorkThread()
                await settle(host)
                try await pressProjectControl(pdfPreviewID)
                try expect(state.aiWorkThreadCaptureID == pdf.id, "An ordinary click on the PDF opens its producing exchange")
                state.closeAIWorkThread()
                await settle(host)
                try await pressProjectControl("project-ai-make-task-" + reference.id.uuidString)
                try expect(reference.isTask && !pdf.isTask && state.route == .library
                    && state.aiWorkThreadCaptureID == nil && reference.aiWork?.prompt == work.prompt,
                    "One card action turns only that deliverable into a task and keeps its prompt and project board")
                try expect(nodes(host).contains { $0.identifier == "project-ai-open-task-" + reference.id.uuidString },
                           "The converted file offers its task directly")
                try await pressProjectControl(previewID)
                try expect(state.aiWorkThreadCaptureID == reference.id && reference.isTask,
                           "A converted file's preview still opens its original conversation")
                state.closeAIWorkThread()
                await settle(host)
                try await press("project-undo-tasks", in: host)
                try expect(!reference.isTask && reference.projectName == project, "Undo restores the project file card")
            }
        }
    }

    private static func verifyCardTextFallback(store: CaptureStore) async throws {
        let contents = "Meet at Birch Gate at noon."
        let work = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Preview", threadID: "notes",
            threadTitle: "Trail notes", parentThreadID: nil, turnID: "one", occurredAt: Date(timeIntervalSince1970: 900),
            prompt: "Write the meeting note", outputs: [
                .init(id: "note", path: "meeting.txt", operation: "created", content: Data(contents.utf8))
            ])
        guard let capture = try await store.importAIWork(work, projectName: nil).first else {
            throw failure("Missing saved-text deliverable")
        }
        let preview = "ai-card-file-" + capture.id.uuidString
        let card = AIWorkCardTile(store: store, capture: capture, compact: true, narrow: true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        try await withSurface(card, width: 210, zoom: 1, dark: false) { host, _ in
            var elements = nodes(host)
            for _ in 0..<8 where !elements.contains(where: { $0.identifier == preview }) {
                await settle(host)
                elements = nodes(host)
            }
            try expect(elements.contains { $0.identifier == preview && $0.label.contains(contents) },
                       "Without a visual file preview, the card displays readable saved text")
            try expect(!elements.contains { $0.identifier == "ai-card-prompt-" + capture.id.uuidString }
                && elements.contains { $0.identifier == "ai-card-name-" + capture.id.uuidString },
                       "Readable file text takes priority over the prompt while the filename stays identifiable")
        }
    }

    /// AX can activate an offscreen SwiftUI button. Real reader navigation must
    /// first expose that control and then bring lazy history into the viewport.
    @discardableResult private static func revealReaderElement(in host: NSView, identifier: String? = nil,
                                                               label: String? = nil,
                                                               viewportID: String = "ai-chat-exchange-scroll") async throws -> ConversationAX {
        guard let window = host.window,
              let viewportNode = nodes(host).first(where: { $0.identifier == viewportID && !$0.frame.isEmpty }) else {
            throw failure("The reader needs its owned native exchange viewport")
        }
        var scrolls: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.window === window,
               !scroll.isHiddenOrHasHiddenAncestor { scrolls.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(host)
        guard let scroll = scrolls.first(where: {
            let actual = window.convertToScreen($0.convert($0.bounds, to: nil))
            return abs(actual.minX - viewportNode.frame.minX) < 1 && abs(actual.minY - viewportNode.frame.minY) < 1
                && abs(actual.width - viewportNode.frame.width) < 1 && abs(actual.height - viewportNode.frame.height) < 1
        }), let document = scroll.documentView else {
            throw failure("No owned NSScrollView matches the exchange viewport")
        }
        for _ in 0..<20 {
            let current = nodes(host).first { node in
                (identifier.map { node.identifier == $0 } ?? true)
                    && (label.map { node.label == $0 } ?? true) && !node.frame.isEmpty
            }
            let clip = scroll.contentView.bounds
            let viewport = window.convertToScreen(scroll.contentView.convert(clip, to: nil))
            var requested = clip
            if let current {
                if viewport.insetBy(dx: -1, dy: -1).contains(current.frame) { return current }
                let target = document.convert(window.convertFromScreen(current.frame), from: nil)
                requested.origin.y = target.midY - clip.height / 2
            } else {
                // The preceding exchange lives in a LazyVStack. Scroll through
                // real rows until it mounts instead of assuming AX loads it.
                requested.origin.y += (document.isFlipped ? 1 : -1) * clip.height * 0.65
            }
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(requested).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            await settle(host)
        }
        throw failure("Native reader scrolling could not reveal \(identifier ?? label ?? "element"); clip=\(scroll.contentView.bounds), document=\(document.bounds)")
    }

    private static func verifyReaderUsability(state: AppState, capture: Capture) async throws {
        let citation = #":codex-file-citation{path="/private/tmp/cover.pdf" purpose="output"}"#
        let reply = "**Ready**\n[Cover PDF](https://example.invalid/cover)\n" + citation
        let cleaned = AIWorkMessageText.withoutOutputCitations(reply)
        let styled = AIWorkMessageText.inertReply(cleaned)
        try expect(String(styled.characters) == "Ready\nCover PDF" && styled.runs.allSatisfy { $0.link == nil },
                   "Replies format common Markdown and keep imported links inert")
        try expect(!cleaned.contains(citation) && reply.contains(citation),
                   "Output citations are tucked away in reading view while original reply text is preserved")

        let body = (1...9).map { "Line \($0)" }.joined(separator: "\n")
        try await withSurface(AIWorkMessageText(text: body, style: .producingPrompt),
                              width: 340, zoom: 1, dark: false, textSize: .extraLarge) { host, _ in
            try await press("ai-chat-message-expand", in: host)
            try expect(nodes(host).contains { $0.label == "Show less" && $0.accessibleValue == "Expanded" },
                       "A prompt clipped by line wrapping can be expanded even below its character limit")
        }

        for style in [WorkspaceStyle.classic, .bubble, .orbit] {
            let pane = AIWorkConversationView(state: state, anchor: capture, onClose: {})
            try await withSurface(pane, width: 340, zoom: 1, dark: style == .bubble, style: style,
                                  height: 420, textSize: .extraLarge) { host, window in
                @MainActor func assertReadable(minimumHeight: CGFloat) throws {
                    let visible = nodes(host)
                    let scrollHeight = visible.filter { $0.identifier == "ai-chat-exchange-scroll" }.map { $0.frame.height }.max() ?? 0
                    print("Compact \(style.title) exchange viewport: \(scrollHeight) pt")
                    try expect(scrollHeight >= minimumHeight,
                               "A 340×420 \(style.title) reader with extra-large text has room to scroll its exchange (\(scrollHeight) pt)")
                }
                try verifyDeliverableActionLayout(in: host, window: window, capture: capture)
                try snapshotReader(host, name: "compact-\(style.rawValue)-extra-large")
                try assertReadable(minimumHeight: 160)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-file-prompt-speaker" }
                    && !nodes(host).contains { $0.identifier == "ai-chat-previous-prompt" },
                    "A short reader starts with the producing prompt")
                try await revealReaderElement(in: host, identifier: "ai-chat-earlier")
                try await press("ai-chat-earlier", in: host)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-earlier" && $0.accessibleValue == "Expanded" },
                           "Earlier expands through its real visible control on a short screen")
                let preceding = try await revealReaderElement(in: host, label: "Use a blue cover.")
                try snapshotReader(host, name: "compact-\(style.rawValue)-earlier")
                try expect(preceding.label == "Use a blue cover.",
                           "Earlier's preceding exchange is readable in the actual short-screen viewport")
                try await revealReaderElement(in: host, identifier: "ai-chat-earlier")
                try await press("ai-chat-earlier", in: host)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-earlier" && $0.accessibleValue == "Collapsed" },
                           "The visible Earlier control closes the prior exchange again")
                try await revealReaderElement(in: host, identifier: "ai-chat-file-options")
                try await press("ai-chat-file-options", in: host)
                try expect(!nodes(host).contains { $0.identifier == "ai-work-inputs-" + capture.id.uuidString },
                           "Expanded file options do not show the Inputs action")
                try snapshotReader(host, name: "compact-\(style.rawValue)-file-options")
                try assertReadable(minimumHeight: 105)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-file-options" && $0.accessibleValue == "Expanded" },
                           "Extra file options have an accessible expanded state")
                try await revealReaderElement(in: host, identifier: "ai-chat-file-options")
                try await press("ai-chat-file-options", in: host)
                try await revealReaderElement(in: host, identifier: "ai-chat-find")
                try expect(nodes(host).contains { $0.identifier == "ai-chat-find" },
                           "The conversation controls remain easy to reach after closing extra file options")
            }
        }
        try await withSurface(AIWorkConversationView(state: state, anchor: capture, onClose: {}),
                              width: 620, zoom: 1, dark: false, style: .bubble) { host, window in
            try verifyDeliverableActionLayout(in: host, window: window, capture: capture)
            try snapshotReader(host, name: "wide-bubble")
        }
        for width: CGFloat in [380, 400, 1024] {
            for dark in [false, true] {
                try await withSurface(AIWorkConversationView(state: state, anchor: capture, onClose: {}),
                                      width: width, zoom: 1, dark: dark, style: .orbit, height: 900) { host, window in
                    try verifyDeliverableActionLayout(in: host, window: window, capture: capture)
                    try expect(nodes(host).contains { $0.identifier == "ai-chat-file-prompt-speaker" },
                               "Orbit retains the producing prompt beside its connected exact file")
                    try snapshotReader(host, name: "orbit-reader-\(Int(width))-\(dark ? "dark" : "light")")
                }
            }
        }
    }

    private static func verifyDeliverableActionLayout(in host: NSView, window: NSWindow, capture: Capture) throws {
        let elements = nodes(host)
        func positioned(_ id: String) throws -> ConversationAX {
            guard let node = elements.first(where: { $0.identifier == id && !$0.frame.isEmpty }) else {
                throw failure("No accessible frame for " + id)
            }
            return node
        }
        let preview = try positioned("ai-chat-deliverable-preview")
        let file = try positioned("ai-chat-file-actions")
        let chat = try positioned("ai-chat-chat-actions")
        try expect(preview.frame.height > 30 && preview.frame.minY >= file.frame.maxY - 2
            && file.frame.minY >= chat.frame.maxY - 2,
            "The reader lays out the actual file preview above the File and Chat groups")
        try expect(abs(file.frame.minX - chat.frame.minX) <= 2,
            "File and Chat actions share a leading edge at narrow and wide widths")
        let suffix = capture.id.uuidString
        var commands: [ConversationAX] = []
        var expected = [("ai-download-file-" + suffix, "Download", file),
            ("ai-drag-file-" + suffix, "Drag saved file", file),
            ("ai-original-file-" + suffix, "Open original", file),
            ("ai-version-approval-" + suffix, "Approv", file), ("ai-work-handoff-" + suffix, "Handoff", file),
            ("ai-chat-file-options", "File options", file),
            ("ai-chat-full", "Chat", chat), ("ai-chat-find", "Find", chat)]
        if !capture.isTask { expected.append(("ai-chat-task-" + suffix, "Turn into task", file)) }
        for (id, label, group) in expected {
            let control = try positioned(id)
            try expect(control.label.localizedCaseInsensitiveContains(label) && control.frame.height >= 31
                && group.frame.insetBy(dx: -2, dy: -2).contains(control.frame)
                && control.frame.minX >= window.frame.minX - 2 && control.frame.maxX <= window.frame.maxX + 2,
                "The button \(id) retains its full label and compact 32-point action target in the correct group")
            commands.append(control)
        }
        for (index, command) in commands.enumerated() {
            for other in commands.dropFirst(index + 1) {
                let overlap = command.frame.intersection(other.frame)
                try expect(overlap.isEmpty || overlap.width < 1 || overlap.height < 1,
                           "Reader commands wrap into distinct targets instead of overlapping")
            }
        }
    }

    private static func verifyChatFiles(state: AppState, current: Capture, previous: Capture,
                                        reference: Capture) async throws {
        for width: CGFloat in [380, 760] {
            let reader = AIWorkConversationView(state: state, anchor: current, onClose: {})
            try await withSurface(reader, width: width, zoom: 1, dark: width == 380, style: .bubble) { host, window in
                try await press("ai-chat-files-toggle", in: host)
                let elements = nodes(host)
                try expect(elements.contains { $0.identifier == "ai-chat-files" }
                    && elements.contains { $0.label == "Reference only" },
                    "Every saved chat exposes its file list and distinguishes references")
                for item in [previous, current] {
                    let suffix = item.id.uuidString
                    let actions = elements.filter {
                        ($0.identifier == "ai-download-file-" + suffix || $0.identifier == "ai-drag-file-" + suffix)
                        && !$0.frame.isEmpty
                    }
                    try expect(Set(actions.map(\.identifier)).count == 2 && actions.allSatisfy {
                        window.frame.insetBy(dx: -2, dy: -2).contains($0.frame)
                    }, "The Files list gives each retained revision separate, visible Download and Drag at \(width) points")
                }
                try expect(!elements.contains { $0.identifier == "ai-drag-file-" + reference.id.uuidString },
                           "A reference never exposes a drag for unretained bytes")
                try snapshotReader(host, name: "chat-files-\(Int(width))")
                try await press("ai-chat-file-open-" + previous.id.uuidString, in: host)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-preview-back" && $0.label == "Back to files" },
                           "Previewing an earlier revision offers Back to files")
                try await press("ai-chat-preview-back", in: host)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-files" },
                           "Back from a file restores the file list")
                try await press("ai-chat-files-toggle", in: host)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-deliverable-preview" },
                           "Switching back restores the selected conversation")
            }
        }
    }

    private static func snapshotReader(_ view: NSView, name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["DABIN_AI_WORK_UX_QA_OUTPUT"] else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw failure("Missing reader render") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Missing reader PNG") }
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }

    private static func renderedColor(in view: NSView, at screenPoint: NSPoint) -> NSColor? {
        guard let window = view.window,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        let point = view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        let bounds = view.bounds
        guard bounds.contains(point) else { return nil }
        let horizontal = (point.x - bounds.minX) / bounds.width
        let vertical = (view.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y) / bounds.height
        let x = min(bitmap.pixelsWide - 1, Int(horizontal * CGFloat(bitmap.pixelsWide)))
        let y = min(bitmap.pixelsHigh - 1, Int(vertical * CGFloat(bitmap.pixelsHigh)))
        view.cacheDisplay(in: bounds, to: bitmap)
        return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
    }

    private static func document(color: CGColor) throws -> Data {
        let output = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 180, height: 90)
        guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
            throw failure("Could not create fixture PDF")
        }
        for ink in [color, CGColor(gray: 0, alpha: 1)] {
            context.beginPDFPage(nil)
            context.setFillColor(ink); context.fill(bounds)
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    private static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-Conversation-" + UUID().uuidString)
        let suite = "DaBin.Conversation.QA." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defaults.set("bubble", forKey: ThemeSettings.workspaceStyleKey)
        defer { defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("archive", isDirectory: true))
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Unexpected clipboard read") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: ConversationReminders()),
            autoCapture: auto, captureClipboard: CaptureClipboardService(writer: { _ in false }),
            aiWorkSync: AIWorkSyncController(store: store, defaults: defaults), folderOpener: { _ in false })
        defer {
            previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown()
            state.shutdownNotificationPresentation(); store.cancelArchiveRepair()
        }
        let sourceThread = UUID().uuidString.lowercased()
        func insert(_ turn: Int, _ prompt: String, _ reply: String?, _ bytes: Data?, promptOnly: Bool = false,
                    childThread: Bool = false) async throws -> Capture {
            var row: [String: Any] = ["schemaVersion": 1, "source": "Codex", "workspace": "/Projects/Atlas",
                "threadID": sourceThread, "threadTitle": "Atlas field guide", "turnID": "t\(turn)",
                "occurredAt": "2026-11-19T10:0\(turn):00Z", "prompt": prompt]
            var output: [String: Any] = ["id": "cover", "path": "cover.pdf", "operation": turn == 1 ? "created" : "updated"]
            if let bytes { output["contentBase64"] = bytes.base64EncodedString() }
            row["outputs"] = promptOnly ? [] : [output]
            row["assistantReply"] = reply
            if childThread {
                row["threadID"] = "child"
                row["parentThreadID"] = sourceThread
                row["threadTitle"] = "Atlas appendix"
            }
            let receipt = try AIWorkReceipt.decode(JSONSerialization.data(withJSONObject: row))
            guard let capture = try await store.importAIWork(receipt, projectName: nil).first else {
                throw failure("Missing synthetic turn")
            }
            return capture
        }
        let old = try await insert(1, "Use a blue cover.", nil, document(color: CGColor(red: 0, green: 0, blue: 1, alpha: 1)))
        let current = try await insert(2, "Use a red cover.", "The red cover is ready.", document(color: CGColor(red: 1, green: 0, blue: 0, alpha: 1)))
        let note = try await insert(3, "Keep this style for later.", nil, nil, promptOnly: true)
        let related = try await insert(4, "Write the appendix.", nil, nil, promptOnly: true, childThread: true)
        guard let oldFile = AIWorkConversationFile(store: store, item: old),
              let newFile = AIWorkConversationFile(store: store, item: current) else { throw failure("No archive reference") }
        let colors = try await [pdfColor(oldFile), pdfColor(newFile)]
        try expect(colors[0].blueComponent > 0.9 && colors[0].redComponent < 0.1, "Previous PDF must render its blue pixels")
        try expect(colors[1].redComponent > 0.9 && colors[1].blueComponent < 0.1, "Selected revision must render its red pixels")

        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        let export = DayExportActionController(pasteboardWriter: { _ in false }, destinationChooser: { _, _ in .cancelled }, fileWriter: { _, _ in })
        state.selectedDay = Calendar.current.startOfDay(for: current.capturedAt)
        state.weekEndingDay = state.selectedDay
        state.route = .weekly
        state.isBoardVisible = true
        for width: CGFloat in [380, 1060] {
            let board = BoardView(state: state, theme: theme, dayExportController: export)
            try await withSurface(board, width: width, zoom: 1, dark: false, style: .bubble) { host, window in
                let originalDay = state.selectedDay
                let selection = "caption-select-group-ai-day-" + current.id.uuidString
                try await press(selection, in: host)
                try expect(nodes(host).contains { $0.identifier == "caption-clear-selection" }, "Group selected before opening")
                try await press("ai-day-open-" + current.id.uuidString, in: host)
                try expect(state.aiWorkThreadCaptureID == current.id, "Prompt-only follow-up preserves the selected deliverable")
                try await press("ai-chat-preview-" + current.id.uuidString, in: host)
                let otherWidth: CGFloat = width < AIWorkBoardLayout.splitWidth ? 1060 : 380
                window.setContentSize(NSSize(width: otherWidth, height: host.bounds.height))
                await settle(host)
                try expect(abs(host.bounds.width - otherWidth) < 1 && state.aiWorkThreadCaptureID == current.id
                    && nodes(host).contains { $0.identifier == "ai-chat-preview-back" },
                    "An open file stays in place when the window crosses the split-view threshold")
                state.back()
                await settle(host)
                try expect(state.aiWorkThreadCaptureID == current.id && !nodes(host).contains { $0.identifier == "ai-chat-preview-back" },
                           "Board Back returns from file to conversation")
                state.back()
                await settle(host)
                try expect(state.aiWorkThreadCaptureID == nil && state.route == .weekly && state.selectedDay == originalDay,
                           "Closing returns to the original calendar day")
                try expect(nodes(host).contains { $0.identifier == "caption-clear-selection" }, "Selected cards survive conversation navigation")
            }
        }

        try await verifyCoveredBoardWidth(state: state, capture: current)
        let board = BoardView(state: state, theme: theme, dayExportController: export)
        try await withSurface(board, width: 680, zoom: 1, dark: false, style: .bubble, animationsEnabled: true) { host, _ in
            state.openCaptureDetails(note.id)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
            state.back()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
            state.openCaptureDetails(current.id)
            await settle(host)
            try expect(state.route == .detail && state.selectedCapture?.id == current.id
                && nodes(host).contains { $0.identifier == "detail-content" },
                "A rapid open, Back and second open presents the final card's detail pane")
            state.back()
            await settle(host)
            try expect(state.route == .weekly && !nodes(host).contains { $0.identifier == "detail-content" },
                       "Back returns to the calendar after interrupting a detail transition")
        }

        try await verifyDeliverableCards(state: state, theme: theme, export: export, pdf: current)
        try await verifyReaderUsability(state: state, capture: current)

        for width: CGFloat in [340, 560] {
            var opened: [URL] = []
            let pane = AIWorkConversationView(state: state, anchor: current, onClose: {})
                .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
            try await withSurface(pane, width: width, zoom: 1, dark: width < 400, style: .bubble) { host, window in
                let controls = nodes(host)
                let toolbarIDs = ["ai-chat-toolbar", "ai-download-file-" + current.id.uuidString,
                                  "ai-version-approval-" + current.id.uuidString,
                                  "ai-work-handoff-" + current.id.uuidString]
                try expect(toolbarIDs.allSatisfy { id in controls.contains { $0.identifier == id } },
                           "Download, Approve and Handoff are available at the top at width \(width)")
                if let prompt = controls.first(where: { $0.identifier == "ai-chat-file-prompt-speaker" }),
                   !prompt.frame.isEmpty {
                    for id in toolbarIDs.dropFirst() {
                        try expect(controls.contains { $0.identifier == id && !$0.frame.isEmpty && $0.frame.midY > prompt.frame.midY },
                                   "\(id) sits above the producing prompt")
                    }
                }
                try expect(nodes(host).contains { $0.identifier == "ai-chat-open-codex" },
                           "The conversation header offers a direct link to Codex")
                try await press("ai-chat-open-codex", in: host)
                try expect(opened.map(\.absoluteString) == ["codex://threads/" + sourceThread],
                           "The chat button opens the matching Codex conversation")
                opened.removeAll()
                try await press("ai-original-file-" + current.id.uuidString, in: host)
                try expect(opened.map(\.absoluteString) == ["codex://threads/" + sourceThread],
                           "The source button opens the owning Codex conversation while disconnected")
                try expect(nodes(host).contains { $0.identifier == "ai-chat-file-prompt-speaker" && $0.label == "Your prompt for this file" },
                           "The reader distinguishes the selected file's prompt from its neighboring messages")
                let texts = nodes(host).map(\.label).joined(separator: "\n")
                try expect(texts.contains(current.aiWork!.prompt) && texts.contains("The red cover is ready."), "Selected prompt and authentic reply")
                try expect(texts.contains("Use a blue cover.") && texts.contains(note.aiWork!.prompt)
                    && nodes(host).contains { $0.identifier == "ai-chat-next-prompt" },
                           "The file opens with its preceding and producing prompts, its reply and the following prompt")
                try await press("ai-chat-full", in: host)
                try await press("ai-chat-find", in: host)
                try expect(nodes(host).contains { $0.identifier == "ai-chat-search-field" }, "Find opens within this chat")
                try expect(nodes(host).contains { $0.identifier == "ai-download-file-" + current.id.uuidString },
                           "Search keeps the selected deliverable download visible")
                let field = nodes(host).compactMap { $0.object as? NSTextField }.first { $0.isEditable }
                guard let field else { throw failure("Chat search has no editable field") }
                field.stringValue = "cover"
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                await settle(host)
                try expect(nodes(host).contains { $0.label.contains("Exchange 1 of 2") },
                           "Two distinct exchanges match across file versions")
                try await press("ai-chat-find", in: host)
                try expect(nodes(host).contains { $0.label.contains("Exchange 1 of 2") },
                           "Refocusing Find preserves the query and the current result")
                try await press("ai-chat-search-next", in: host)
                try expect(nodes(host).contains { $0.label.contains("Exchange 2 of 2") }, "Next moves to the second match")
                try await press("ai-chat-search-previous", in: host)
                try await press("ai-chat-search-context", in: host)
                try expect(nodes(host).contains { $0.label.contains("Use a blue cover.") }, "Open the matching turn in full context")
                try await press("ai-chat-full-back", in: host)
                try await press("ai-chat-full", in: host)
                try expect(nodes(host).contains { $0.label.contains("3 saved exchanges") }, "Full chat includes prompt-only turns")
                try await press("ai-chat-full-back", in: host)
                try expect(!nodes(host).contains { $0.identifier == "ai-chat-original" },
                           "An offline chat offers the saved conversation")
                if width == 560 {
                    let folder = files.temporaryDirectory.appendingPathComponent("DaBin-OriginalChat-" + UUID().uuidString,
                                                                               isDirectory: true)
                    defer { try? files.removeItem(at: folder) }
                    let day = folder.appendingPathComponent("2026/11/19", isDirectory: true)
                    try files.createDirectory(at: day, withIntermediateDirectories: true)
                    let stamp = "2026-11-19T10:10:00Z"
                    let rows: [[String: Any]] = [
                        ["type": "session_meta", "timestamp": stamp, "payload": ["id": sourceThread, "cwd": "/Projects/Atlas", "source": "cli", "timestamp": stamp]],
                        ["type": "event_msg", "timestamp": stamp, "payload": ["type": "task_started", "turn_id": "in-progress"]],
                        ["type": "event_msg", "timestamp": stamp, "payload": ["type": "user_message", "turn_id": "in-progress", "message": "Revise the index."]],
                        ["type": "event_msg", "timestamp": stamp, "payload": ["type": "agent_message", "turn_id": "in-progress", "phase": "commentary", "message": "Reviewing the index now."]]
                    ]
                    var bytes = Data()
                    for row in rows { bytes.append(try JSONSerialization.data(withJSONObject: row)); bytes.append(10) }
                    try bytes.write(to: day.appendingPathComponent("rollout-visible-chat.jsonl"))
                    try state.aiWorkSync.connectProjectHistory(folder: folder, workspace: "/Projects/Atlas",
                        threadIDs: [sourceThread], destination: "Atlas", since: nil)
                    defer { state.aiWorkSync.disconnect() }
                    try await press("ai-chat-original", in: host)
                    var originalText = ""
                    for _ in 0..<12 {
                        await settle(host)
                        originalText = nodes(host).map(\.label).joined(separator: "\n")
                        if originalText.contains("Reviewing the index now.") { break }
                    }
                    try expect(host.window?.attachedSheet == nil
                        && nodes(host).contains { $0.identifier == "codex-original-chat" }
                        && originalText.contains("Revise the index.") && originalText.contains("Reviewing the index now."),
                               "The original chat shows the unfinished prompt and commentary in the same window")
                    try await press("codex-original-close", in: host)
                    try expect(!nodes(host).contains { $0.identifier == "codex-original-chat" }
                        && nodes(host).contains { $0.identifier == "ai-chat-preview-" + current.id.uuidString },
                               "Back from the full Codex thread restores the exact selected deliverable")
                    try await press("ai-chat-original", in: host)
                    state.aiWorkSync.disconnect()
                    for _ in 0..<8 where nodes(host).contains(where: { $0.identifier == "codex-original-chat" }) {
                        await settle(host)
                    }
                    try expect(!nodes(host).contains { $0.identifier == "codex-original-chat" || $0.identifier == "ai-chat-original" }
                        && nodes(host).contains { $0.identifier == "ai-chat-full" },
                               "Disconnect closes the inline original transcript and keeps saved chat available")
                }
                let preview = "ai-chat-preview-" + current.id.uuidString
                try await press(preview, in: host)
                try expect(nodes(host).contains { $0.label.contains("Page 1 of 2") }, "Native PDF paging")
                try expect(nodes(host).contains { $0.label == "Next" && $0.press() }, "Open the second PDF page")
                await settle(host)
                try expect(nodes(host).contains { $0.label.contains("Page 2 of 2") }, "PDF shows the second page")
                try await press("ai-chat-preview-back", in: host)
                try await press("ai-chat-earlier", in: host)
                try expect(nodes(host).map(\.label).contains(where: { $0.contains("Use a blue cover.") }), "Earlier exchange expands")
                try await press("ai-chat-preview-" + old.id.uuidString, in: host)
                try snapshotReader(host, name: "expanded-earlier-" + String(Int(width)))
                // The backing transcript stays mounted for Back, but only the
                // expanded file's controls can be used while it covers the chat.
                let activeControls = nodes(host).filter {
                    $0.enabled == true && !$0.frame.isEmpty && window.frame.contains($0.frame)
                }
                try expect(activeControls.contains { $0.identifier == "ai-version-approval-" + old.id.uuidString }
                    && activeControls.contains { $0.identifier == "ai-download-file-" + old.id.uuidString }
                    && !activeControls.contains { $0.identifier == "ai-download-file-" + current.id.uuidString },
                    "The file reader switches the visible controls to the exact earlier revision")
                try await press("ai-chat-preview-back", in: host)
                try await press("ai-chat-earlier", in: host)
                try await press("ai-chat-later", in: host)
                try expect(nodes(host).map(\.label).contains(where: { $0.contains(note.aiWork!.prompt) }), "Prompt-only later turn available")
                try await press("ai-chat-later", in: host)
                try expect(nodes(host).contains { $0.label.contains("Atlas appendix") && $0.press() }, "Open the related thread")
                await settle(host)
                try expect(nodes(host).contains { $0.label == related.aiWork!.prompt }, "Related thread shows its own prompt")
                try expect(nodes(host).contains { $0.label == "Back" && $0.press() }, "Return from the related thread")
                await settle(host)
                try expect(nodes(host).contains { $0.label == current.aiWork!.prompt }, "Back returns to the original turn")
                if width == 560 {
                    try await press("ai-chat-task-" + current.id.uuidString, in: host)
                    try expect(current.isTask && !old.isTask && !note.isTask, "Task action targets just the selected capture")
                }
            }
        }
        let reference = try await insert(0, "Create a cover sketch.", nil, nil)
        try await verifyComparisonControls(state: state, current: current)
        try await verifyChatFiles(state: state, current: current, previous: old, reference: reference)
        guard let saved = store.managedURL(for: current),
              let expected = AIWorkFileRetention(capture: current).expectedVerification,
              let filename = current.originalFilename else { throw failure("Missing original") }
        let destination = root.appendingPathComponent("Downloaded " + filename)
        try AIWorkDownloadSource.saved(saved, expected: expected).writeCopy(filename: filename, to: destination)
        try expect(Data(contentsOf: destination) == Data(contentsOf: saved),
                   "Download writes the exact retained bytes to the chosen destination")
        let staging = root.appendingPathComponent("private-drag", isDirectory: true)
        let writers = try ExplorerTransfer.savedAIFileDrag(for: current, store: store, stagingRoot: staging)
        guard let writer = writers.first,
              let rawURL = writer.pasteboardPropertyList(forType: .fileURL) as? String,
              let fileURL = URL(string: rawURL) else { throw failure("Missing native file drag payload") }
        try expect(writers.count == 1 && fileURL.isFileURL && fileURL != saved
            && fileURL.lastPathComponent == current.originalFilename
            && Data(contentsOf: fileURL) == Data(contentsOf: saved),
            "The explicit drag publishes a byte-exact staged file with its original filename")
        try Data("Corrupted version".utf8).write(to: saved)
        for item in [current, reference] {
            do {
                _ = try ExplorerTransfer.savedAIFileDrag(for: item, store: store, stagingRoot: staging)
                throw failure("The explicit drag offered a file without retained matching bytes")
            } catch is CaptureClipboardError {
            } catch is CaptureStoreError {
            }
        }
        let invalid = await AIWorkConversationRenderer.shared.render(newFile)
        try expect(!invalid.available, "Recheck the archived version digest before previewing")
        let unsupportedAgent = AIWorkSpeakerIcons.image(user: false, source: "Unknown", scheme: .light)
        try expect(unsupportedAgent == nil, "Unknown sources use their labeled fallback")
        for source in ["Claude", "Figma Make"] {
            for scheme in [ColorScheme.light, .dark] {
                guard let mark = AIWorkSpeakerIcons.image(user: false, source: source, scheme: scheme),
                      let pixels = mark.tiffRepresentation, !pixels.isEmpty else {
                    throw failure("Missing bundled " + source + " mark")
                }
                try expect(!mark.isTemplate && mark.size.width > 0 && mark.size.height > 0,
                           source + " keeps its full-color artwork in both appearances")
            }
        }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") != nil {
            try expect(AIWorkSpeakerIcons.image(user: false, source: "Codex", scheme: .light) != nil
                && AIWorkSpeakerIcons.image(user: false, source: "Codex", scheme: .dark) != nil, "Resolve the installed Codex icons")
        }
        if Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil
            || NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.dabin.mac") != nil {
            try expect(AIWorkSpeakerIcons.image(user: true, source: "Codex", scheme: .light) != nil, "Resolve DaBin for the user's avatar")
        }
        try await verifyManagedCards(state: state, theme: theme, export: export)
        try await verifyApproval(state: state)
        try await verifyAIFileTypeSettings(state: state, theme: theme, root: root)
        try await verifyInputsAndHandoff(state: state)
        try await verifyFilteredShelfHandoff(state: state, root: root)
        try await verifyHandoffCompletionAfterNavigation(state: state, root: root)
        try await verifyRetainedTaskReader(state: state, root: root)
        try await verifyExtendedSavedVersions(state: state, theme: theme, root: root)
        try await verifyExpandedProviderFileActions(state: state)
        try await verifyManualImports(state: state)
        try await verifyOriginalChat()
        try await verifySavedChatContext(store: store)
        try await verifyCodexDiscoveryStates(history: root)
        try await verifyCodexProjectPicker(history: root, state: state, theme: theme, export: export)
        print("Checked \(checks) native conversation assertions.")
    }

    private static func verifyCoveredBoardWidth(state: AppState, capture: Capture) async throws {
        var widths: [CGFloat] = []
        let board = Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.append($0) }
            .modifier(AIWorkConversationPresentation(state: state))
        let initial: CGFloat = 676
        try await withSurface(board, width: initial, zoom: 1, dark: false) { host, window in
            try expect(widths.last == initial, "The calendar uses the full compact window")
            widths.removeAll()
            state.openAIWorkThread(capture.id)
            await settle(host)
            state.closeAIWorkThread()
            await settle(host)
            try expect(widths.isEmpty, "Opening and closing at the same compact width never resizes the calendar")
            state.openAIWorkThread(capture.id)
            await settle(host)
            try await press("ai-chat-preview-" + capture.id.uuidString, in: host)
            for width: CGFloat in [650, 730] {
                window.setContentSize(NSSize(width: width, height: host.bounds.height))
                await settle(host)
            }
            try expect(widths.isEmpty, "Resizing a compact file preview holds the covered calendar's measured width")
            window.setContentSize(NSSize(width: 920, height: host.bounds.height))
            await settle(host)
            window.setContentSize(NSSize(width: 700, height: host.bounds.height))
            await settle(host)
            try expect(widths == [AIWorkBoardLayout.sidebarWidth]
                && nodes(host).contains { $0.identifier == "ai-chat-preview-back" },
                "The calendar reflows once as a visible sidebar and the open file survives both breakpoint crossings")
            state.closeAIWorkThread()
            await settle(host)
            try expect(widths == [AIWorkBoardLayout.sidebarWidth, 700],
                       "Closing after a resize lays out the calendar at its new visible width")
        }
    }

    private static func verifyComparisonControls(state: AppState, current: Capture) async throws {
        func comparisonSheet(for capture: Capture, in host: NSView) async throws -> NSView {
            try await press("ai-chat-file-options", in: host)
            try await press("ai-work-compare-" + capture.id.uuidString, in: host)
            for _ in 0..<20 {
                if let sheet = host.window?.attachedSheet?.contentView {
                    await settle(sheet)
                    if nodes(sheet).contains(where: { $0.identifier == "ai-work-compare-picker" }) { return sheet }
                }
                await settle(host)
            }
            throw failure("Missing the comparison sheet for a file with earlier versions")
        }
        let pane = AIWorkConversationView(state: state, anchor: current, onClose: {})
        try await withSurface(pane, width: 560, zoom: 1, dark: true) { host, _ in
            let sheet = try await comparisonSheet(for: current, in: host)
            for _ in 0..<10 where !nodes(sheet).contains(where: { $0.label == "The saved files differ." }) { await settle(sheet) }
            let labels = nodes(sheet).map(\.label)
            try expect(labels.contains("Page 1 of 2") && labels.contains("Earlier") && labels.contains("Selected")
                       && labels.contains(current.aiWork!.prompt),
                       "Opening What changed shows both verified PDF revisions and the recorded request")
            try await chooseMenuItem("Version 1", in: sheet, pickerID: "ai-work-compare-picker")
            for _ in 0..<10 where !nodes(sheet).contains(where: { $0.label.contains("No historical file") }) { await settle(sheet) }
            try expect(nodes(sheet).contains { $0.label.contains("No historical file") }
                       && nodes(sheet).contains { $0.label == current.aiWork!.prompt },
                       "Selecting an earlier record without bytes keeps the prompt and identifies the missing file")
            try await press("ai-work-compare-done", in: sheet)
            await settle(host)
            try expect(host.window?.attachedSheet == nil, "Done returns to the original conversation")
        }
        let shared = String(repeating: "A retained line\n", count: 3_000)
        var newest: Capture?
        for (index, tail) in ["Earlier ending", "Revised ending"].enumerated() {
            let file = AIWorkReceipt.Output(id: "text", path: "Guide.md", operation: index == 0 ? "created" : "updated",
                                            content: Data((shared + tail).utf8))
            let record = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Comparison", threadID: "text",
                                       threadTitle: "Guide", parentThreadID: nil, turnID: "turn-\(index)",
                                       occurredAt: current.capturedAt.addingTimeInterval(Double(index)),
                                       prompt: "Update the closing paragraph.", outputs: [file])
            newest = try await state.store.importAIWork(record, projectName: nil).first
        }
        guard let newest else { throw failure("Missing text comparison fixture") }
        let textPane = AIWorkConversationView(state: state, anchor: newest, onClose: {})
        try await withSurface(textPane, width: 380, zoom: 1, dark: false) { host, _ in
            let sheet = try await comparisonSheet(for: newest, in: host)
            for _ in 0..<10 where !nodes(sheet).contains(where: { $0.label.contains("1 added · 1 removed") }) { await settle(sheet) }
            let labels = nodes(sheet).map(\.label).joined(separator: "\n")
            try expect(labels.contains("1 added · 1 removed") && labels.contains("Earlier ending") && labels.contains("Revised ending"),
                       "A real text diff finds a changed line past the conversation preview limit")
            try await press("ai-work-compare-done", in: sheet)
        }
    }

    private static func chooseMenuItem(_ titlePrefix: String, in sheet: NSView, pickerID: String,
                                       excluding forbidden: [String] = [],
                                       confinedToSheet: Bool = false) async throws {
        guard let picker = nodes(sheet).first(where: { $0.identifier == pickerID }) else {
            throw failure("Missing picker " + pickerID)
        }
        let popups = nodes(sheet).compactMap { ($0.object as? NSPopUpButton) ?? (($0.object as? NSCell)?.controlView as? NSPopUpButton) }
        if let popup = popups.first(where: { $0.itemArray.contains { $0.title.hasPrefix(titlePrefix) } }),
           let item = popup.itemArray.first(where: { $0.title.hasPrefix(titlePrefix) }) {
            try expect(!popup.itemArray.contains { item in forbidden.contains { item.title.hasPrefix($0) } },
                       "The picker does not offer excluded import modes")
            if let action = popup.action {
                popup.select(item)
                try expect(NSApp.sendAction(action, to: popup.target, from: popup), "Choose " + titlePrefix)
            } else if let menu = popup.menu, item.action != nil {
                menu.performActionForItem(at: menu.index(of: item))
            } else { throw failure("No native action for " + pickerID) }
            await settle(sheet)
            return
        }
        // SwiftUI can expose a virtual popup. Exercise its real selection action
        // after dismissing menu tracking, as the native date-picker fixture does.
        @MainActor final class TrackedMenu { var menu: NSMenu? }
        let tracking = TrackedMenu()
        let center = NotificationCenter.default
        let token = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.menu = menu }
        }
        let timer = Timer(timeInterval: 0.025, repeats: true) { _ in
            MainActor.assumeIsolated { tracking.menu?.cancelTrackingWithoutAnimation() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { center.removeObserver(token); timer.invalidate() }
        if let button = (picker.object as? NSButton) ?? ((picker.object as? NSCell)?.controlView as? NSButton) {
            button.performClick(nil)
        } else {
            let opened = picker.press() || nodes(picker.object).contains { $0.identifier != pickerID && $0.press() }
            try expect(opened, "Open " + pickerID)
        }
        for _ in 0..<20 {
            if tracking.menu != nil { break }
            // Rounded themes render real DaBin action rows in the owned menu
            // host. Exercise those commands rather than requiring an NSMenu.
            let surfaces = confinedToSheet ? [sheet]
                : [sheet] + NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
            let choices = surfaces.flatMap { nodes($0) }.filter {
                $0.identifier?.hasPrefix(DaBinMenuHeading.date.rawValue + "-choice-") == true
            }
            if let choice = choices.first(where: { $0.label.hasPrefix(titlePrefix) }) {
                if confinedToSheet {
                    try expect(sheet.window?.sheetParent != nil && !choice.frame.isEmpty
                        && sheet.window!.frame.insetBy(dx: -1, dy: -1).contains(choice.frame),
                        "The themed date choice appears inside the actual import sheet")
                    if titlePrefix == "Last 7 days" {
                        try snapshotReader(sheet, name: "claude-import-sheet-menu-\(Int(sheet.bounds.width))")
                    }
                }
                try expect(!choices.contains { item in forbidden.contains { item.label.hasPrefix($0) } },
                           "The themed picker does not offer excluded import modes")
                try expect(choice.enabled == true && choice.press(), "Choose the real themed action " + titlePrefix)
                await settle(sheet)
                return
            }
            await settle(sheet)
        }
        guard let menu = tracking.menu, let item = menu.items.first(where: { $0.title.hasPrefix(titlePrefix) }),
              item.action != nil else { throw failure("Missing menu item " + titlePrefix) }
        try expect(!menu.items.contains { item in forbidden.contains { item.title.hasPrefix($0) } },
                   "The native picker does not offer excluded import modes")
        menu.performActionForItem(at: menu.index(of: item))
        await settle(sheet)
    }

    private static func verifySavedChatContext(store: CaptureStore) async throws {
        let thread = UUID().uuidString.lowercased()
        let opening = "Start the route guide."
        let gap = "Use the longer route."
        let repeatPrompt = "Use the yellow cover."
        let oldest = "Meet by the blue bridge."
        let next = "What should volunteers bring?"
        func save(_ index: Int, prompt: String, preceding: [String]) async throws -> Capture {
            var receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Route",
                threadID: thread, threadTitle: "Route guide", parentThreadID: nil, turnID: "turn-\(index)",
                occurredAt: Date(timeIntervalSince1970: 1_600_000_000 + Double(index)), prompt: prompt,
                outputs: [.init(id: "route", path: "route.txt", operation: "created", content: Data(prompt.utf8))])
            receipt.precedingPrompts = preceding
            guard let item = try await store.importAIWork(receipt, projectName: nil).first else {
                throw failure("Missing saved-chat context fixture")
            }
            return item
        }
        let first = try await save(1, prompt: opening, preceding: [oldest, "Avoid the creek."])
        let second = try await save(2, prompt: repeatPrompt, preceding: [opening, gap])
        let third = try await save(3, prompt: repeatPrompt, preceding: [gap, repeatPrompt])
        try store.addFollowingPrompt(gap, to: [first.id])
        try store.addFollowingPrompt(repeatPrompt, to: [second.id])
        try store.addFollowingPrompt(next, to: [third.id])
        let history = store.aiWorkThreadHistory(for: first.aiWork!)
        let context = history.savedChatContext
        let documents = zip(history.turns, context).map { turn, context in context.searchDocument(for: turn) }
        try expect(context.map(\.preceding) == [[oldest, "Avoid the creek."], [gap], []]
            && context.map(\.following) == [nil, nil, next],
                   "Saved chat reuses overlapping receipt context once and retains both earlier prompts and the last follow-up")
        try expect(try AIWorkThreadHistory.MessagePair.matches(in: documents, query: oldest) == [0]
            && AIWorkThreadHistory.MessagePair.matches(in: documents, query: gap) == [1]
            && AIWorkThreadHistory.MessagePair.matches(in: documents, query: next) == [2],
                   "Find searches each retained context prompt once")
        try expect(try AIWorkThreadHistory.MessagePair.matches(in: documents, query: repeatPrompt) == [1, 2],
                   "Identical prompts in distinct saved turns remain searchable as separate exchanges")
    }

    private static func verifyOriginalChat() async throws {
        let messages = (0..<54).map { index in
            CodexVisibleMessage(id: String(index), role: index.isMultiple(of: 2) ? .user : .assistant,
                text: index == 51 ? "Progress on the ridge route" : index == 53 ? "The ridge route is incomplete" : "Message \(index)",
                date: nil)
        }
        try await withSurface(CodexVisibleChatView(load: { messages }, close: {}),
                              width: 380, zoom: 1, dark: false) { host, _ in
            try expect(nodes(host).contains { $0.label.contains("Messages 1–50 of 54") },
                       "Long original chats page messages without building the entire conversation")
            try await press("codex-original-page-next", in: host)
            try expect(nodes(host).contains { $0.label.contains("Progress on the ridge route") },
                       "An original progress message is readable outside the saved exchanges")
            try await press("codex-original-page-previous", in: host)
            guard let field = nodes(host).compactMap({ $0.object as? NSTextField }).first(where: { $0.isEditable }) else {
                throw failure("Original chat search is unavailable")
            }
            field.stringValue = "RIDGE"
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            await settle(host)
            try expect(nodes(host).contains { $0.label.contains("Match 1 of 2") }, "Search includes original messages on other pages")
            try await press("codex-original-match-next", in: host)
            try expect(nodes(host).contains { $0.label.contains("The ridge route is incomplete") }, "Search reaches work in progress")
            try await press("codex-original-context", in: host)
            try expect(nodes(host).contains { $0.label.contains("Messages 51–54 of 54") },
                       "Show in chat restores the result's page and its surrounding messages")
        }
    }

    private static func verifyCodexDiscoveryStates(history: URL) async throws {
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let issue = "The selected fictional history is temporarily unavailable."
        var attempts = 0
        var saves = 0
        let view = CodexProjectImportView(history: history, projects: [], connection: nil, legacyDestination: nil,
            preferredWorkspace: nil, discover: { _ in
                attempts += 1
                if attempts == 1 {
                    for await _ in gate.stream { break }
                    throw NSError(domain: "DaBin.FictionalHistory", code: 1, userInfo: [NSLocalizedDescriptionKey: issue])
                }
                return CodexProjectCatalog(projects: [], unreadableFiles: 2)
            }, save: { _, _, _, _, _, _, _ in saves += 1 }, remove: { _ in })
        try await withSurface(view, width: 380, zoom: 1, dark: false) { host, _ in
            let loading = nodes(host)
            try expect(attempts == 1 && loading.contains { $0.label.contains("Finding Codex projects and chats") } &&
                       !loading.contains { $0.identifier == "codex-project-picker" },
                       "Discovery shows progress before its first result and keeps the project list unavailable")
            _ = loading.first { $0.identifier == "codex-project-confirm" }?.press()
            gate.continuation.yield(())
            for _ in 0..<16 where !nodes(host).contains(where: { $0.label.contains(issue) }) { await settle(host) }
            let failed = nodes(host)
            try expect(saves == 0 && failed.contains { $0.label.contains(issue) },
                       "A discovery failure explains what happened without importing")
            try await press("codex-project-retry", in: host)
            for _ in 0..<16 where !nodes(host).contains(where: { $0.identifier == "codex-project-workspace-folder" }) { await settle(host) }
            let empty = nodes(host)
            try expect(attempts == 2 && empty.contains { $0.label.contains("No projects found") } &&
                       empty.contains { $0.label.contains("2 history files") } &&
                       empty.contains { $0.identifier == "codex-project-workspace-folder" } &&
                       !empty.contains { $0.label.contains(issue) },
                       "Retry clears the error, reports unreadable files, and offers a workspace in an otherwise empty history")
            _ = empty.first { $0.identifier == "codex-project-confirm" }?.press()
            try expect(saves == 0, "An empty history cannot subscribe to an unspecified project")
        }
    }

    private static func verifyCodexProjectPicker(history: URL, state: AppState, theme: ThemeSettings,
                                                 export: DayExportActionController) async throws {
        let path = "/Example/Atlas"
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let fixtures = CodexProjectCatalog(projects: [
            .init(workspace: path, chats: [
                .init(id: "cover", title: "Illustrate the cover", updatedAt: date),
                .init(id: "map", title: "Prepare the hiking map", updatedAt: date)
            ]),
            .init(workspace: "/Other/Atlas", chats: []),
            .init(workspace: "/Example/Studio", chats: [.init(id: "studio", title: "Studio concept", updatedAt: date)])
        ], unreadableFiles: 0)
        var calls = 0
        var chosen: Set<String>?
        var destination = ""
        var cutoff: Date?
        var exclusiveEnd: Date?
        var savedTypes: Set<AIWorkFileType>?
        let save: (URL, String, Set<String>?, String, Date?, Date?, Set<AIWorkFileType>?) throws -> Void = { _, workspace, ids, name, since, until, types in
            try expect(workspace == path, "The chosen Codex project retains its full path despite duplicate display names")
            calls += 1
            chosen = ids
            destination = name
            cutoff = since
            exclusiveEnd = until
            savedTypes = types
        }
        let remove: (String) throws -> Void = { _ in throw failure("Unexpected removal from project picker") }
        let pdf = AIWorkFileType.type(for: "cover.pdf")
        func displayedHistoryPath(in host: NSView) -> String? {
            nodes(host).first { $0.identifier == "codex-project-history-path" }?.accessibleValue.map {
                URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path
            }
        }
        func openChats(in host: NSView) async throws {
            let fieldID = "codex-project-find-chat"
            if !nodes(host).contains(where: { $0.identifier == fieldID }) {
                try await press("codex-project-choose-chats", in: host)
            }
            try expect(nodes(host).contains { $0.identifier == fieldID },
                       "Chat rows and their search field expand inside the import view")
        }
        func openProjects(in host: NSView) async throws -> NSView {
            try await press("codex-project-picker", in: host)
            for _ in 0..<16 {
                let surfaces = [host] + NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
                if let view = surfaces.first(where: { nodes($0).contains { $0.identifier == "codex-project-project-search" } }) {
                    return view
                }
                await settle(host)
            }
            throw failure("The project chooser did not present its search field")
        }
        func searchField(_ id: String, in host: NSView) throws -> NSTextField {
            let field = nodes(host).filter { $0.identifier == id }.compactMap {
                ($0.object as? NSTextField) ?? (($0.object as? NSCell)?.controlView as? NSTextField)
            }.first
            guard let field else { throw failure("Missing text field " + id) }
            return field
        }
        func projectCommand(_ selector: Selector, in chooser: NSView) async throws {
            let field = try searchField("codex-project-project-search", in: chooser)
            guard let window = field.window, window.makeFirstResponder(field),
                  let editor = field.currentEditor() as? NSTextView else {
                throw failure("The project search field cannot receive keyboard input")
            }
            editor.doCommand(by: selector)
            await settle(chooser)
        }
        func enterSearch(_ query: String, fieldID: String, in host: NSView) async throws {
            let field = try searchField(fieldID, in: host)
            field.stringValue = query
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            await settle(host)
        }
        var sourceChanges: [URL] = []
        var discoveries = 0
        let rejected = "Choose the sessions folder or its Codex home folder."
        let fresh = CodexProjectImportView(history: history, projects: [], connection: nil, legacyDestination: nil,
            preferredWorkspace: path, discover: { _ in discoveries += 1; return fixtures }, chooseHistoryFolder: { current in
                sourceChanges.append(current)
                if sourceChanges.count == 2 {
                    throw NSError(domain: "DaBin.FictionalGrant", code: 1, userInfo: [NSLocalizedDescriptionKey: rejected])
                }
                return nil
            },
            save: save, remove: remove)
        try await withSurface(fresh, width: 380, zoom: 1, dark: false) { host, _ in
            let ids = Set(nodes(host).compactMap(\.identifier))
            try expect(ids.contains("codex-project-picker") &&
                       ids.contains("codex-project-new-name") && ids.contains("codex-project-choose-chats") &&
                       ids.contains("codex-project-all-chats") && ids.contains("codex-project-find-chat") &&
                       !ids.contains("codex-project-file-types") && calls == 0,
                       "A new project displays its individual chats and All chats control immediately")
            try expect(displayedHistoryPath(in: host) == history.standardizedFileURL.path,
                       "The source control exposes the full history path even when its visual label is abbreviated")
            _ = nodes(host).first(where: { $0.identifier == "codex-project-confirm" })?.press()
            try expect(calls == 0, "An empty selection cannot silently subscribe to every chat")
            try await openChats(in: host)
            try expect(nodes(host).contains { $0.identifier == "codex-project-chat-map" } &&
                       nodes(host).contains { $0.identifier == "codex-project-chat-cover" },
                       "All project chats are available even when only one chat has files")
            try await press("codex-project-chat-map", in: host)
            try await enterSearch("Hiking drafts", fieldID: "codex-project-new-name", in: host)
            try await press("codex-project-history-folder", in: host)
            try expect(sourceChanges == [history] && discoveries == 1 && calls == 0 &&
                       !nodes(host).contains { $0.identifier == "codex-project-history-staged" || $0.identifier == "codex-project-history-error" },
                       "Cancelling the folder chooser keeps the active source and does no work")
            try await press("codex-project-history-folder", in: host)
            try expect(sourceChanges == [history, history] && discoveries == 1 && calls == 0 &&
                       nodes(host).contains { $0.identifier == "codex-project-history-error" && $0.label.contains(rejected) } &&
                       displayedHistoryPath(in: host) == history.standardizedFileURL.path,
                       "A rejected replacement explains the error and leaves the original history selected")
            try await press("codex-project-refresh", in: host)
            try await press("codex-project-confirm", in: host)
            try expect(discoveries == 2 && calls == 1 && chosen == ["map"] && destination == "Hiking drafts" && cutoff == nil && exclusiveEnd == nil,
                       "Refresh retains the typed destination and selection of a chat with no previous deliverables")
        }
        // Project-initiated imports retain their destination explicitly. The source
        // workspace's basename must not silently replace the current client project.
        var contextualSaves: [(Set<String>?, String)] = []
        let contextual = CodexProjectImportView(history: history, projects: ["Atlas", "Client board"],
            connection: nil, legacyDestination: nil, preferredWorkspace: path,
            preferredDestination: "Client board", discover: { _ in fixtures },
            save: { _, _, ids, name, _, _, _ in contextualSaves.append((ids, name)) }, remove: remove)
        try await withSurface(contextual, width: 400, zoom: 1, dark: false, style: .classic) { host, window in
            try expect(nodes(host).contains { $0.identifier == "codex-project-chat-map" && $0.switchIsOn == false }
                && nodes(host).contains { $0.identifier == "codex-project-chat-cover" && $0.switchIsOn == false }
                && contextualSaves.isEmpty,
                "Entering import from a project exposes all chats without selecting or importing any")
            try expect(nodes(host).contains { $0.identifier == "codex-project-destination" && $0.accessibleValue == "Client board" },
                "The current DaBin project takes priority over the source workspace's matching basename")
            for id in ["codex-project-chat-access-help", "codex-project-new-chat-policy", "codex-project-chat-map"] {
                let item = try await revealReaderElement(in: host, identifier: id, viewportID: "codex-project-form-scroll")
                try expect(item.frame.width > 0 && item.frame.minX >= window.frame.minX && item.frame.maxX <= window.frame.maxX,
                           "Compact chat access, new-chat policy and selection stay within the 400-point window: \(id)")
            }
            try snapshotReader(host, name: "codex-project-chat-choice-400-light")
            try await press("codex-project-chat-map", in: host)
            let mapping = try await revealReaderElement(in: host, identifier: "codex-project-mapping-review",
                                                         viewportID: "codex-project-form-scroll")
            try expect(mapping.label.contains("Atlas") && mapping.label.contains("Client board"),
                       "The review shows the source project and chosen DaBin destination together")
            let scope = try await revealReaderElement(in: host, identifier: "codex-project-file-scope-help",
                                                       viewportID: "codex-project-form-scroll")
            try expect(scope.label.contains("only exchanges in these dates") && scope.label.contains("file cards")
                       && scope.label.contains("chats without files"),
                       "Date scope explicitly includes completed conversations without treating them as file cards")
            for id in ["codex-project-cancel", "codex-project-confirm"] {
                guard let control = nodes(host).first(where: { $0.identifier == id && !$0.frame.isEmpty }) else {
                    throw failure("Missing compact import footer action " + id)
                }
                try expect(control.frame.height >= 32 && window.frame.insetBy(dx: -1, dy: -1).contains(control.frame),
                           "Compact import footer actions remain visible with a 32-point target")
            }
            try await press("codex-project-confirm", in: host)
            try expect(contextualSaves.count == 1 && contextualSaves[0].0 == ["map"] && contextualSaves[0].1 == "Client board",
                       "Explicit save connects only the selected chat to the initiating project")
        }
        let saved = AIWorkSyncController.Connection(bookmark: nil, workspace: path, since: date, paused: false,
            source: .codexSessions, projects: [.init(workspace: path, threadIDs: ["map"], destination: "Design", since: date)])
        guard let uncovered = fixtures.projects.first?.chats.first(where: { $0.id == "cover" }) else {
            throw failure("Missing recent chat fixture")
        }
        let recent = CodexChatReview(workspace: path, workspaceName: "Atlas", chat: uncovered, destination: "Design")
        var reviewedSaves: [(Set<String>?, String)] = []
        let review = CodexProjectImportView(history: history, projects: ["Design"], connection: saved,
            legacyDestination: nil, preferredWorkspace: path, initialReview: recent, discover: { _ in fixtures },
            save: { _, _, ids, name, _, _, _ in reviewedSaves.append((ids, name)) }, remove: remove)
        try await withSurface(review, width: 400, zoom: 1, dark: false, style: .orbit) { host, _ in
            try expect(nodes(host).contains { $0.identifier == "codex-project-chat-map" && $0.switchIsOn == true }
                && nodes(host).contains { $0.identifier == "codex-project-chat-cover" && $0.switchIsOn == true }
                && reviewedSaves.isEmpty, "A recent chat is prepared alongside existing selections without importing it")
            try await press("codex-project-confirm", in: host)
            try expect(reviewedSaves.count == 1 && reviewedSaves[0].0 == ["map", "cover"] && reviewedSaves[0].1 == "Design",
                       "Confirming the prepended chat preserves the saved project mapping")
        }
        var conflictingSaves: [(Set<String>?, String)] = []
        let conflicting = CodexProjectImportView(history: history, projects: ["Design", "Other client"],
            connection: saved, legacyDestination: nil, preferredWorkspace: path,
            preferredDestination: "Other client", discover: { _ in fixtures },
            save: { _, _, ids, name, _, _, _ in conflictingSaves.append((ids, name)) }, remove: remove)
        try await withSurface(conflicting, width: 400, zoom: 1, dark: true, style: .orbit) { host, _ in
            try expect(nodes(host).contains { $0.identifier == "codex-project-chat-map" && $0.switchIsOn == true }
                && nodes(host).contains { $0.identifier == "codex-project-chat-cover" && $0.switchIsOn == false },
                "Reopening a connected project exposes the exact saved chat selection by default")
            try expect(nodes(host).contains { $0.identifier == "codex-project-destination" && $0.accessibleValue == "Design" },
                       "A different entry-project context cannot silently overwrite an existing destination mapping")
            let warning = try await revealReaderElement(in: host, identifier: "codex-project-destination-conflict",
                                                        viewportID: "codex-project-form-scroll")
            try expect(warning.label.contains("Design") && warning.label.contains("Other client") && warning.label.contains("unless you change"),
                       "A destination conflict explains both projects and preserves the user's saved mapping")
            try snapshotReader(host, name: "codex-project-mapping-conflict-400-dark")
            try await press("codex-project-confirm", in: host)
            try expect(conflictingSaves.count == 1 && conflictingSaves[0].0 == ["map"] && conflictingSaves[0].1 == "Design",
                       "Saving without changing the destination keeps the original chat mapping")
            try await chooseMenuItem("Other client", in: host, pickerID: "codex-project-destination")
            let changed = try await revealReaderElement(in: host, identifier: "codex-project-destination-change",
                                                        viewportID: "codex-project-form-scroll")
            try expect(changed.label.contains("Existing captures keep their projects") && changed.label.contains("Other client"),
                       "Explicit destination changes explain that existing captured files stay in their projects")
            try await press("codex-project-confirm", in: host)
            try expect(conflictingSaves.count == 2 && conflictingSaves[1].0 == ["map"] && conflictingSaves[1].1 == "Other client",
                       "Only an explicit destination choice changes where subsequent imports go")
        }
        let some = CodexProjectImportView(history: history, projects: ["Design"], connection: saved, legacyDestination: nil,
            preferredWorkspace: path, showChatsOnOpen: true, discover: { _ in fixtures }, save: save, remove: remove)
        try await withSurface(some, width: 380, zoom: 1, dark: true) { host, _ in
            let ids = Set(nodes(host).compactMap(\.identifier))
            try expect(!ids.contains("codex-project-new-name") && ids.contains("codex-project-find-chat") &&
                       ids.contains("codex-project-all-chats") && ids.contains("codex-project-chat-sync-help"),
                       "Opening a saved connection from Settings exposes its chat switches and save guidance immediately")
            let switches = nodes(host).filter {
                $0.identifier == "codex-project-chat-map" || $0.identifier == "codex-project-chat-cover"
            }
            let observed = switches.map { "\($0.identifier ?? "") \($0.label) \(String(describing: $0.switchIsOn))" }
            try expect(switches.contains { $0.identifier == "codex-project-chat-map" && $0.label.contains("Prepare the hiking map") && $0.switchIsOn == true }
                && switches.contains { $0.identifier == "codex-project-chat-cover" && $0.label.contains("Illustrate the cover") && $0.switchIsOn == false },
                "Each switch names its chat and exposes the staged On or Off state. Observed \(observed)")
            try await enterSearch("cover", fieldID: "codex-project-find-chat", in: host)
            try expect(!nodes(host).contains { $0.identifier == "codex-project-chat-map" },
                       "The inline search filters only this project's chats")
            try await press("codex-project-chat-cover", in: host)
            try await press("codex-project-chat-cover", in: host)
            try expect(nodes(host).contains { $0.identifier == "codex-project-chat-cover" && $0.switchIsOn == false },
                       "A chat switch can be turned back off without changing the chat outside the search")
            try await press("codex-project-chat-cover", in: host)
            try await press("codex-project-confirm", in: host)
            try expect(calls == 2 && chosen == ["map", "cover"] && destination == "Design" && cutoff == date && exclusiveEnd == nil,
                       "Choosing a second chat preserves the checked chat outside the search and original history boundary")
        }
        var disabledChatIDs: Set<String>?
        let savedForOff = CodexProjectImportView(history: history, projects: ["Design"], connection: saved, legacyDestination: nil,
            preferredWorkspace: path, showChatsOnOpen: true, discover: { _ in fixtures },
            save: { _, _, ids, _, _, _, _ in disabledChatIDs = ids }, remove: remove)
        try await withSurface(savedForOff, width: 380, zoom: 1, dark: false) { host, _ in
            try await press("codex-project-chat-map", in: host)
            try expect(nodes(host).contains { $0.identifier == "codex-project-import-summary" && $0.label.contains("Sync off for all chats") },
                       "Turning off the final chat on an ongoing project explains that all its chats are off")
            try await press("codex-project-confirm", in: host)
            try expect(disabledChatIDs == Set<String>(), "Save passes an explicit empty scope for a connected project")
        }
        let watchAll = AIWorkSyncController.Connection(bookmark: nil, workspace: path, since: nil, paused: false,
            source: .codexSessions, projects: [.init(workspace: path, threadIDs: nil, destination: "Design", since: nil)])
        let all = CodexProjectImportView(history: history, projects: ["Design"], connection: watchAll, legacyDestination: nil,
            preferredWorkspace: path, discover: { _ in fixtures }, save: save, remove: remove)
        try await withSurface(all, width: 380, zoom: 1, dark: false) { host, _ in
            try await press("codex-project-confirm", in: host)
            try expect(calls == 3 && chosen == nil && destination == "Design", "Keep an explicit all-chats subscription")
        }
        try await withSurface(all, width: 380, zoom: 1, dark: false) { host, _ in
            try await openChats(in: host)
            try expect(nodes(host).contains { $0.identifier == "codex-project-all-chats" }
                       && nodes(host).contains { $0.identifier == "codex-project-chat-map" }
                       && nodes(host).contains { $0.identifier == "codex-project-chat-scope-hint" },
                       "Expanding All chats exposes the rows and explains changing to a fixed selection")
            try await press("codex-project-chat-cover", in: host)
            try expect(!nodes(host).contains { $0.identifier == "codex-project-chat-scope-hint" },
                       "The scope hint clears after switching to selected chats")
            try await press("codex-project-confirm", in: host)
            try expect(calls == 4 && chosen == ["map"], "Unchecking one chat changes the all-chats watch into an explicit subset")
        }
        let advanced = CodexProjectImportView(history: history, projects: ["Design"], connection: nil, legacyDestination: nil,
            preferredWorkspace: path, nittyGrittyEnabled: true, discover: { _ in fixtures },
            save: save, remove: remove)
        try await withSurface(advanced, width: 350, zoom: 1, dark: false) { host, _ in
            _ = nodes(host).first(where: { $0.identifier == "codex-project-confirm" })?.press()
            try expect(calls == 4 && nodes(host).contains { $0.label.contains("Choose at least one file type") },
                       "Nitty Gritty starts new projects with no file types selected")
            try await press("codex-project-chat-cover", in: host)
            try expect(nodes(host).contains {
                $0.identifier == "codex-project-import-summary" && $0.label.contains("Choose at least one file type")
            }, "The import footer explains the missing file types after a chat has been selected")
            try await enterSearch(".pdf", fieldID: "codex-project-type-search", in: host)
            try await press("codex-project-filetype-" + pdf.title, in: host)
            try await press("codex-project-types-done", in: host)
            try await openChats(in: host)
            let ids = Set(nodes(host).compactMap(\.identifier))
            try expect(ids.contains("codex-project-chat-cover") && ids.contains("codex-project-chat-map"),
                       "The file filter keeps every chat available to select")
            try await press("codex-project-confirm", in: host)
            try expect(calls == 5 && savedTypes == [pdf] && chosen == ["cover"], "Save the checked file types with the selected project and chat")
        }
        let scoped = AIWorkSyncController.Connection(bookmark: nil, workspace: path, since: nil, paused: false,
            source: .codexSessions, projects: [.init(workspace: path, threadIDs: nil, destination: "Design", since: nil, fileTypes: [pdf])])
        let editTypes = CodexProjectImportView(history: history, projects: ["Design"], connection: scoped, legacyDestination: nil,
            preferredWorkspace: path, nittyGrittyEnabled: true, discover: { _ in fixtures },
            save: save, remove: remove)
        try await withSurface(editTypes, width: 380, zoom: 1, dark: true) { host, _ in
            try expect(nodes(host).contains { $0.label.contains(pdf.title) }, "The picker restores the saved file-type summary")
            try await press("codex-project-file-types", in: host)
            try await press("codex-project-types-all", in: host)
            try await press("codex-project-confirm", in: host)
            try expect(calls == 6 && chosen == nil && savedTypes == nil, "All restores the unrestricted watch for current and future file types")
        }

        var projectSelections: [String] = []
        var selectedAll = false
        var projectName = ""
        let chooseProject = CodexProjectImportView(history: history, projects: [], connection: nil, legacyDestination: nil,
            preferredWorkspace: nil, discover: { _ in fixtures }, save: { _, workspace, ids, name, _, _, _ in
                projectSelections.append(workspace)
                selectedAll = ids == nil
                projectName = name
            }, remove: remove)
        try await withSurface(chooseProject, width: 380, zoom: 1, dark: false) { host, _ in
            let studio = "/Example/Studio"
            let prefix = "codex-project-workspace-"
            let projectSearch = "codex-project-project-search"
            let initialChooser = try await openProjects(in: host)
            try await enterSearch("No such workspace", fieldID: projectSearch, in: initialChooser)
            try expect(nodes(initialChooser).contains { $0.label == "No matching projects" } &&
                       !nodes(initialChooser).contains { $0.identifier?.hasPrefix(prefix) == true },
                       "A search with no matches exposes no stale project rows")
            try await projectCommand(#selector(NSResponder.insertNewline(_:)), in: initialChooser)
            try await enterSearch("/Example/Studio", fieldID: projectSearch, in: initialChooser)
            try await press(prefix + studio, in: initialChooser)
            try await press("codex-project-chat-studio", in: host)
            try await enterSearch("Studio draft", fieldID: "codex-project-new-name", in: host)
            let dismissed = try await openProjects(in: host)
            try await enterSearch("Atlas", fieldID: projectSearch, in: dismissed)
            try await projectCommand(#selector(NSResponder.cancelOperation(_:)), in: dismissed)
            try expect(nodes(host).contains { $0.identifier == "codex-project-chat-studio" } && projectSelections.isEmpty,
                       "Escape dismisses project search and retains the current workspace without importing")
            let chooser = try await openProjects(in: host)
            try await enterSearch("atlas", fieldID: projectSearch, in: chooser)
            let results = Set(nodes(chooser).compactMap(\.identifier))
            try expect(results.contains(prefix + path) && results.contains(prefix + "/Other/Atlas") &&
                       !results.contains(prefix + studio),
                       "Project search preserves both matching workspace paths and filters the other project")
            let choices = nodes(chooser)
            try expect(choices.contains { $0.identifier == prefix + path && $0.accessibleValue?.contains("2 chats") == true } &&
                       choices.contains { $0.identifier == prefix + "/Other/Atlas" && $0.accessibleValue?.contains("0 chats") == true },
                       "The two same-named workspace paths report their own chat counts")
            try await projectCommand(#selector(NSResponder.moveDown(_:)), in: chooser)
            try await projectCommand(#selector(NSResponder.insertNewline(_:)), in: chooser)
            let chosenWorkspace = nodes(host).first { $0.identifier == "codex-project-picker" }
            try expect(chosenWorkspace?.accessibleValue == "Atlas" &&
                       !nodes(host).contains { $0.identifier == "codex-project-chat-map" },
                       "Down and Return choose the second same-named workspace")
            let byPath = try await openProjects(in: host)
            try await enterSearch("/Example/Atlas", fieldID: projectSearch, in: byPath)
            try expect(!nodes(byPath).contains { $0.identifier == prefix + "/Other/Atlas" },
                       "A full workspace path disambiguates projects with the same name")
            try await projectCommand(#selector(NSResponder.insertNewline(_:)), in: byPath)
            let visible = Set(nodes(host).compactMap(\.identifier))
            try expect(visible.contains("codex-project-chat-map") && !visible.contains("codex-project-chat-studio"),
                       "Switching projects replaces the expanded chat list")
            _ = nodes(host).first { $0.identifier == "codex-project-confirm" }?.press()
            try expect(projectSelections.isEmpty, "A second project does not inherit the first project's selected chats")
            let backToStudio = try await openProjects(in: host)
            try await press(prefix + studio, in: backToStudio)
            let studioName = try searchField("codex-project-new-name", in: host)
            try expect(studioName.stringValue == "Studio draft" &&
                       nodes(host).contains { $0.identifier == "codex-project-choose-chats" && $0.accessibleValue?.contains("1 selected") == true },
                       "Returning to a project restores its unsaved destination and individual chat choice")
            let backToAtlas = try await openProjects(in: host)
            try await press(prefix + path, in: backToAtlas)
            if nodes(host).contains(where: { $0.identifier == "codex-project-find-chat" }) {
                try await press("codex-project-choose-chats", in: host)
            }
            try expect(!nodes(host).contains { $0.identifier == "codex-project-find-chat" },
                       "Collapsing the chat list leaves selection controls in the import view")
            try await press("codex-project-all-chats", in: host)
            try expect(nodes(host).contains { $0.identifier == "codex-project-find-chat" },
                       "Choosing All chats reveals the included conversations rather than hiding the changed scope")
            try await press("codex-project-confirm", in: host)
            try expect(projectSelections == [path] && selectedAll && projectName == "Atlas",
                       "The chosen workspace is imported once to its suggested destination with all current and future chats")
        }

        let replacement = history.appendingPathComponent("Fictional alternative history", isDirectory: true)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        let newProject = "/Replacement/Art"
        let newCatalog = CodexProjectCatalog(projects: [.init(workspace: newProject, chats: [
            .init(id: "poster", title: "Prepare the poster", updatedAt: date)
        ])], unreadableFiles: 0)
        var sourcesRead: [URL] = []
        var committed: [(URL, String, Set<String>?, String)] = []
        let replacing = CodexProjectImportView(history: history, projects: [], connection: nil, legacyDestination: nil,
            preferredWorkspace: path, discover: { source in
                sourcesRead.append(source)
                return source == replacement ? newCatalog : fixtures
            }, chooseHistoryFolder: { _ in replacement }, save: { source, project, ids, name, _, _, _ in
                committed.append((source, project, ids, name))
            }, remove: remove)
        try await withSurface(replacing, width: 380, zoom: 1, dark: true) { host, _ in
            try await press("codex-project-chat-map", in: host)
            try await press("codex-project-history-folder", in: host)
            let ready: Set<String> = ["codex-project-history-staged", "codex-project-refresh", "codex-project-choose-chats"]
            var controls = Set(nodes(host).compactMap(\.identifier))
            for _ in 0..<16 where !ready.isSubset(of: controls) {
                await settle(host)
                controls = Set(nodes(host).compactMap(\.identifier))
            }
            try expect(ready.isSubset(of: controls), "The replacement catalog is ready; missing controls: " +
                       ready.subtracting(controls).sorted().joined(separator: ", "))
            try expect(sourcesRead == [history, replacement], "Discovery reads the original and replacement once: " +
                       sourcesRead.map(\.lastPathComponent).joined(separator: ", "))
            try expect(committed.isEmpty, "Staging a replacement does not commit its folder or chats")
            let shownPath = displayedHistoryPath(in: host)
            try expect(shownPath == replacement.standardizedFileURL.path,
                       "The accessible source path identifies the staged directory; received " + (shownPath ?? "no path"))
            if !nodes(host).contains(where: { $0.identifier == "codex-project-chat-poster" }) {
                let projectList = try await openProjects(in: host)
                try await press("codex-project-workspace-" + newProject, in: projectList)
                try await openChats(in: host)
            }
            try expect(!nodes(host).contains { $0.identifier == "codex-project-chat-map" }, "The new folder has its own chat list")
            try await press("codex-project-chat-poster", in: host)
            try await press("codex-project-confirm", in: host)
            try expect(committed.count == 1 && committed.first?.0 == replacement && committed.first?.1 == newProject &&
                       committed.first?.2 == ["poster"] && committed.first?.3 == "Art",
                       "Save commits the selected replacement folder and only its chosen project and chat")
        }

        var spring = Calendar(identifier: .gregorian)
        spring.timeZone = TimeZone(identifier: "America/New_York")!
        let springDate = spring.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let firstSpringDay = spring.startOfDay(for: springDate)
        let afterSpringDay = spring.date(byAdding: .day, value: 1, to: firstSpringDay)!
        var daylight = AIImportDates()
        daylight.select(.custom, now: springDate, calendar: spring)
        try expect(daylight.since == firstSpringDay && daylight.until == afterSpringDay
                   && afterSpringDay.timeIntervalSince(firstSpringDay) == 23 * 3600,
                   "Both ends of a custom local day include its files across the spring clock change")
        daylight.select(.month, now: springDate, calendar: spring)
        try expect(daylight.since == spring.date(byAdding: .day, value: -29, to: firstSpringDay)
                   && daylight.until == afterSpringDay, "The 30-day preset counts calendar days including today")

        try await withSurface(all, width: 380, zoom: 1, dark: true) { host, _ in
            try await revealReaderElement(in: host, identifier: "codex-project-date-mode",
                                          viewportID: "codex-project-form-scroll")
            try await chooseMenuItem("Last 7 days", in: host, pickerID: "codex-project-date-mode")
            await settle(host)
            try expect(nodes(host).contains { $0.identifier == "codex-project-date-detail" && $0.label.contains("Fixed dates") },
                       "A quick time frame explains its fixed end")
            try await press("codex-project-confirm", in: host)
            let today = Calendar.current.startOfDay(for: Date())
            try expect(cutoff == Calendar.current.date(byAdding: .day, value: -6, to: today)
                       && exclusiveEnd == Calendar.current.dateInterval(of: .day, for: today)?.end,
                       "The 7-day preset saves the local first day and the midnight after today")
        }

        let movedHistory = history.appendingPathComponent("chooser-mixed-history", isDirectory: true)
        try FileManager.default.createDirectory(at: movedHistory, withIntermediateDirectories: true)
        func record(_ rows: [[String: Any]], as name: String) throws {
            var data = Data()
            for row in rows {
                data.append(try JSONSerialization.data(withJSONObject: row))
                data.append(10)
            }
            try data.write(to: movedHistory.appendingPathComponent("rollout-" + name + ".jsonl"))
        }
        func header(_ thread: String, at workspace: String, named name: String) -> [String: Any] {
            ["type": "session_meta", "payload": ["id": thread, "source": "vscode", "cwd": workspace, "thread_name": name]]
        }
        let movedID = "relocated-881122"
        let otherProject = "/Fictional/Elsewhere"
        try record([header("cover", at: path, named: "Cover")], as: "home")
        let moved: [[String: Any]] = [
            header(movedID, at: otherProject, named: "PRIVATE origin-only title"),
            ["type": "event_msg", "payload": ["type": "task_started", "turn_id": "local", "started_at": 1_750_100_000]],
            ["type": "turn_context", "payload": ["turn_id": "local", "cwd": path]],
            ["type": "event_msg", "payload": ["type": "user_message", "message": "Use the selected project"]],
            ["type": "event_msg", "payload": ["type": "patch_apply_end", "turn_id": "local", "success": true,
                "status": "completed", "changes": ["delivery.svg": ["type": "add", "content": "<svg/>"]]]],
            ["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "local"]]
        ]
        try record(moved, as: "reopened")
        try record(moved, as: "resumed")
        try record([header("separate", at: otherProject, named: "PRIVATE separate chat")], as: "separate")
        let imported = try await CodexProjectCatalog.discover(in: movedHistory)
        let mixed = CodexProjectImportView(history: movedHistory, projects: ["Design"], connection: watchAll, legacyDestination: nil,
            preferredWorkspace: path, discover: { _ in imported }, save: save, remove: remove)
        try await withSurface(mixed, width: 380, zoom: 1, dark: false) { host, _ in
            try await openChats(in: host)
            let movedRow = "codex-project-chat-" + movedID
            for _ in 0..<25 where !nodes(host).contains(where: { $0.identifier == movedRow }) { await settle(host) }
            let rows = nodes(host)
            try expect(rows.contains { $0.identifier == movedRow } && !rows.contains { $0.label.contains("PRIVATE") }
                       && !rows.contains { $0.identifier == "codex-project-chat-separate" },
                       "The chat list discovers moved chats and keeps foreign titles and unrelated chats out")
            for _ in 0..<25 where !nodes(host).contains(where: { $0.label.contains("No deliverables found") }) {
                await settle(host)
            }
            let labels = nodes(host).map(\.label).joined(separator: " ")
            try expect(labels.contains("No deliverables found") && labels.contains("1 file"),
                       "The chat list distinguishes a fileless chat from one file delivered across duplicate rollouts")
            let summary = nodes(host).filter { $0.identifier == "codex-project-import-summary" }.map(\.label).joined(separator: " ")
            try expect(summary.contains("2 of 2 chats checked") && summary.contains("1 with deliverables")
                       && summary.contains("1 matching file card"),
                       "The checked-project preview counts moved chats and deduplicates their deliverables")
            try await press("codex-project-chat-cover", in: host)
            try await press("codex-project-confirm", in: host)
            try expect(chosen == [movedID], "Unchecking the other chat preserves the moved chat when saving directly from the list")
        }

        let delivered = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_750_100_000))
        let followingDay = Calendar.current.date(byAdding: .day, value: 1, to: delivered)!
        let afterFollowingDay = Calendar.current.date(byAdding: .day, value: 1, to: followingDay)!
        // Mount the real Projects entry so the import route and its calendar
        // are tested through the board's presentation hierarchy.
        let dateProject = "Calendar scope fixture"
        let sync = state.aiWorkSync
        try sync.connectProjectHistory(folder: movedHistory, workspace: path, threadIDs: nil, destination: dateProject,
                                       since: followingDay, until: afterFollowingDay)
        defer { sync.disconnect() }
        await sync.waitForSync()
        try expect(!state.store.captures.contains { $0.projectName == dateProject }, "The original dates exclude the fixture file")
        _ = state.navigateProject(dateProject)
        state.route = .library
        state.navigateWorkspaceMode(.collection)
        let board = BoardView(state: state, theme: theme, dayExportController: export)
        try await withSurface(board, width: 600, zoom: 1, dark: false, style: .bubble) { host, window in
            @MainActor func openImport() async throws {
                try await press("workspace-project-picker", in: host)
                try await press("project-picker-import-codex", in: host)
                for _ in 0..<30 where !nodes(host).contains(where: { $0.identifier == "codex-project-picker" }) {
                    await settle(host)
                }
                try expect(nodes(host).contains { $0.identifier == "codex-project-picker" } && window.attachedSheet == nil,
                           "Projects opens the Codex import in the existing board window")
            }
            try await openImport()
            try await press("codex-project-cancel", in: host)
            try expect(state.route == .library && state.libraryProject == dateProject && window.attachedSheet == nil,
                       "Cancel returns to the same project without opening a sheet")
            // At compact widths the form scrolls. Give the real date opener
            // room to show its calendar before exercising the dated save.
            window.setContentSize(NSSize(width: 760, height: 820))
            await settle(host)
            try await openImport()
            let projectChooser = try await openProjects(in: host)
            try await press("codex-project-workspace-" + path, in: projectChooser)
            await settle(host)
            @MainActor func summary() -> String {
                nodes(host).filter { $0.identifier == "codex-project-import-summary" }.map(\.label).joined(separator: " ")
            }
            for _ in 0..<25 where !summary().contains("2 of 2 chats checked") { await settle(host) }
            try expect(nodes(host).contains { $0.identifier == "codex-project-date-from" }
                       && nodes(host).contains { $0.identifier == "codex-project-date-through" }
                       && summary().contains("0 matching file cards") && summary().contains("0 completed exchanges")
                       && summary().contains("Extend the date range"),
                       "A bounded saved project explains that neither exchanges nor files match its dates and how to recover")
            try await openChats(in: host)
            try expect(nodes(host).contains { $0.label.contains("Outside the import date range") },
                       "An out-of-range chat stays selectable and explains its empty result")
            try await press("codex-project-choose-chats", in: host)
            let dateOpener = try await revealReaderElement(in: host, identifier: "codex-project-date-from",
                                                          viewportID: "codex-project-form-scroll")
            guard dateOpener.enabled == true, !dateOpener.frame.isEmpty, window.frame.contains(dateOpener.frame) else {
                try snapshotReader(host, name: "failure-import-date-visibility")
                throw failure("The embedded date control is not visible after scrolling: control=\(dateOpener.frame), window=\(window.frame), enabled=\(String(describing: dateOpener.enabled))")
            }
            try expect(dateOpener.press(), "The visible date control accepts its native accessibility action")
            await settle(host)
            let dayID = "project-calendar-day-" + CaptureCalendar.dayString(delivered)
            var calendar: NSView?
            for _ in 0..<16 {
                calendar = ([host] + NSApp.windows.filter(\.isVisible).compactMap(\.contentView)).first {
                    nodes($0).contains { $0.identifier == dayID }
                }
                if calendar != nil { break }
                await settle(host)
            }
            guard let calendar else { throw failure("The import calendar did not show the previous day") }
            try snapshotReader(calendar, name: "codex-import-calendar")
            try await press(dayID, in: calendar)
            await settle(host)
            try expect(summary().contains("1 matching file card") && summary().contains("1 completed exchange"),
                       "Picking the completed exchange's day refreshes both the chat-exchange and matching file counts")
            try await press("codex-project-confirm", in: host)
            await sync.waitForSync()
            for _ in 0..<20 where state.route != .library { await settle(host) }
            let saved = sync.connection?.projects?.first { $0.workspace == path }
            try expect(saved?.since == delivered && saved?.until == afterFollowingDay && saved?.threadIDs == nil,
                       "Editing one end preserves the inclusive through day and all-chats choice")
            let files = state.store.captures.filter { $0.projectName == dateProject }.compactMap { $0.aiWork?.path }
            try expect(window.attachedSheet == nil && state.route == .library && state.libraryProject == dateProject
                       && files == ["delivery.svg"], "Save closes the import pane and opens exactly the matching project file")
        }
    }

    private static func verifyInputsAndHandoff(state: AppState) async throws {
        let project = "Handoff fixture"
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Trail",
            threadID: UUID().uuidString.lowercased(), threadTitle: "Trail launch", parentThreadID: nil,
            turnID: "make-guide", occurredAt: Date(), prompt: "Draft the trail guide.",
            outputs: [.init(id: "guide", path: "guide.pdf", operation: "created",
                            content: try document(color: CGColor(red: 0.18, green: 0.62, blue: 0.39, alpha: 1)))])
        guard let file = try await state.store.importAIWork(receipt, projectName: project).first else {
            throw failure("Missing handoff fixture file")
        }
        let following = "Which trail signs still need artwork?"
        try state.store.addFollowingPrompt(following, to: [file.id])
        let latest = state.activeCaptures.map(\.capturedAt).max() ?? Date()
        let brief = try state.store.createNote(text: "Trail signage brief", at: latest.addingTimeInterval(1), projectName: project)
        try state.store.linkAIInput(brief, to: file)
        let pane = AIWorkConversationView(state: state, anchor: file, onClose: {})
        try await withSurface(pane, width: 380, zoom: 1, dark: false) { host, window in
            @MainActor func openSheet(_ button: String, containing control: String) async throws -> NSView {
                try await press(button, in: host)
                for _ in 0..<20 {
                    if let sheet = window.attachedSheet?.contentView, nodes(sheet).contains(where: { $0.identifier == control }) {
                        return sheet
                    }
                    await settle(host)
                }
                throw failure("Missing sheet control " + control)
            }
            try await press("ai-chat-file-options", in: host)
            try expect(!nodes(host).contains { $0.identifier == "ai-work-inputs-" + file.id.uuidString },
                       "File options do not show an Inputs action")
            let handoff = try await openSheet("ai-work-handoff-" + file.id.uuidString, containing: "handoff-export-contents")
            let thumbnailID = "handoff-thumbnail-" + file.id.uuidString
            @MainActor func hasThumbnail() -> Bool {
                guard let preview = nodes(handoff).first(where: {
                    $0.identifier == thumbnailID && $0.label.contains("guide.pdf") && $0.frame.height > 28
                }), let color = renderedColor(in: handoff, at: NSPoint(x: preview.frame.midX, y: preview.frame.midY)) else {
                    return false
                }
                return color.greenComponent - color.redComponent > 0.25 && color.greenComponent - color.blueComponent > 0.15
            }
            for _ in 0..<12 where !hasThumbnail() { await settle(handoff) }
            try snapshotReader(handoff, name: "handoff-file-review")
            try expect(hasThumbnail(), "Handoff starts with the actual saved PDF thumbnail")
            try expect(nodes(handoff).contains { $0.identifier == "ai-handoff-preview" && $0.label.contains(receipt.prompt) },
                       "The reviewed brief is readable when Handoff first opens")
            @MainActor func zipSummary() -> String {
                nodes(handoff).first { $0.identifier == "handoff-export-contents" }?.label ?? ""
            }
            try expect(zipSummary().contains("Handoff.txt") && zipSummary().contains("1"),
                       "Only the deliverable is selected initially")
            try await press("handoff-file-" + brief.id.uuidString, in: handoff)
            try expect(zipSummary().contains("2"), "Selecting a linked input immediately updates the ZIP summary")
            try await press("handoff-file-" + file.id.uuidString, in: handoff)
            try expect(zipSummary().contains("1"), "Deselecting the deliverable immediately updates the ZIP summary")
            try await press("handoff-file-" + file.id.uuidString, in: handoff)
            try expect(zipSummary().contains("2"), "Reselecting the deliverable restores it to the ZIP summary")
            try await press("ai-handoff-cancel", in: handoff)
            for _ in 0..<10 where window.attachedSheet != nil { await settle(host) }
            try expect(window.attachedSheet == nil, "Cancel closes the handoff editor on the original deliverable")
        }
        guard var draft = AIWorkHandoffDraft(item: file, versionNumber: 1, store: state.store) else {
            throw failure("Missing handoff draft")
        }
        draft.includeInputs = true
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        var closed = false
        let editor = AIWorkHandoffView(draft: draft, copy: { try WorkspaceClipboard.write($0, to: clipboard) },
                                       close: { closed = true })
        try await withSurface(editor, width: 380, zoom: 1, dark: false) { host, _ in
            try await press("ai-handoff-use-following", in: host)
            try await press("ai-handoff-copy", in: host)
            let copied = clipboard.string(forType: .string) ?? ""
            try expect(closed && copied.contains("guide.pdf") && copied.contains("Brief\n" + receipt.prompt)
                       && copied.contains("Inputs\nLinked by you: " + brief.title)
                       && copied.contains("Next action\n" + following),
                       "The private clipboard receives the file, producing prompt, linked note and chosen next question")
        }
    }

    private static func verifyHandoffCompletionAfterNavigation(state: AppState, root: URL) async throws {
        let sample = try state.store.createNote(text: "A saved fixture brief", projectName: "Handoff fixture")
        let candidate = HandoffExportCandidate(capture: sample, store: state.store)
        let directory = root.appendingPathComponent("Reviewed exports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let fixture = HandoffReviewFixture()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let view = HandoffReviewFixtureView(fixture: fixture, candidate: candidate, directory: directory, firstWrite: gate.stream)
        try await withSurface(view, width: 420, zoom: 1, dark: false) { host, _ in
            try await press("ai-handoff-export", in: host)
            try expect(fixture.started == [1], "The first review accepted its export with the writer pending")
            fixture.review = nil
            await settle(host)
            fixture.review = 2
            await settle(host)
            try expect(nodes(host).contains { $0.label == "Review 2" }, "A different review is visible in the same presenter")

            gate.continuation.yield(())
            let firstZIP = directory.appendingPathComponent("Review-1.zip")
            for _ in 0..<20 where fixture.exported.isEmpty { await settle(host) }
            try expect(fixture.exported == [firstZIP] && FileManager.default.fileExists(atPath: firstZIP.path),
                       "An accepted export still saves its ZIP after navigation")
            try expect(fixture.closed.isEmpty && fixture.review == 2,
                       "The background completion cannot close another review")

            try await press("ai-handoff-export", in: host)
            let secondZIP = directory.appendingPathComponent("Review-2.zip")
            for _ in 0..<20 where fixture.closed.isEmpty { await settle(host) }
            try expect(fixture.closed == [2] && fixture.exported == [firstZIP, secondZIP]
                       && FileManager.default.fileExists(atPath: secondZIP.path),
                       "The active review closes itself when its own ZIP finishes")
        }
    }

    private static func verifyFilteredShelfHandoff(state: AppState, root: URL) async throws {
        let workspace = state.workspace
        let previous = (workspace.mode, workspace.sourceApplication, workspace.dateFilter, workspace.originFilter,
                        workspace.explorerUnfiledOnly, state.libraryProject, state.filter)
        defer {
            workspace.mode = previous.0; workspace.sourceApplication = previous.1
            workspace.dateFilter = previous.2; workspace.originFilter = previous.3
            workspace.explorerUnfiledOnly = previous.4; state.libraryProject = previous.5; state.filter = previous.6
        }
        func file(_ name: String, client: String, app: String) async throws -> Capture {
            let url = root.appendingPathComponent(name)
            try Data((client + " private deliverable").utf8).write(to: url)
            return try await state.store.importFile(url, receipt: .automatic(.automaticClipboard,
                sourceApplicationName: app, sourceApplicationBundleIdentifier: "example." + app), projectName: client)
        }
        let shown = try await file("client-a-proposal.txt", client: "Shelf Client A", app: "Mail")
        let hidden = try await file("client-b-confidential.txt", client: "Shelf Client B", app: "Safari")
        try workspace.setOnShelf([shown.id, hidden.id], included: true)
        workspace.mode = .shelf; workspace.sourceApplication = "Mail"
        workspace.dateFilter = .anytime; workspace.originFilter = .all
        workspace.explorerUnfiledOnly = false; state.libraryProject = nil; state.filter = .all
        let visible = WorkspaceQuery.items(state.store.captures, workspace: workspace, project: nil, filter: .all, query: "")
        try expect(visible.map(\.id) == [shown.id], "The Shelf fixture initially hides the other client's file")
        let candidates = visible.map { HandoffExportCandidate(capture: $0, store: state.store) }
        try await withSurface(LibraryScreen(state: state), width: 380, zoom: 1, dark: false, style: .bubble) { host, window in
            try await press("workspace-export-shelf", in: host)
            var review: NSView?
            for _ in 0..<30 {
                if let content = window.attachedSheet?.contentView,
                   nodes(content).contains(where: { $0.identifier == "handoff-file-" + shown.id.uuidString }) {
                    review = content; break
                }
                await settle(host)
            }
            guard let review else { throw failure("Filtered Shelf did not open the checked file review") }
            try expect(!nodes(review).contains { $0.identifier == "handoff-file-" + hidden.id.uuidString },
                       "The actual Shelf export sheet receives only the shown client's file")
            workspace.sourceApplication = nil
            let late = try await file("later-arrival.txt", client: "Shelf Client A", app: "Mail")
            try workspace.setOnShelf([late.id], included: true)
            await settle(review)
            try expect(!nodes(review).contains { $0.identifier == "handoff-file-" + hidden.id.uuidString
                || $0.identifier == "handoff-file-" + late.id.uuidString },
                "Clearing a filter or adding to Shelf cannot silently expand an open review")
            let preview = nodes(review).filter { $0.identifier == "ai-handoff-preview" }.map(\.label).joined(separator: "\n")
            try expect(preview.contains("client-a-proposal.txt") && !preview.contains("client-b-confidential")
                && !preview.contains("later-arrival"), "The initial brief preview excludes hidden and newly arrived files")
            try await press("ai-handoff-cancel", in: review)
            for _ in 0..<10 where window.attachedSheet != nil { await settle(host) }
            try expect(window.attachedSheet == nil, "Cancelling review returns to Shelf without exporting")
        }
        // The production wrapper writes to the system pasteboard. Exercise the
        // same editor's copy action with its existing private-pasteboard seam.
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        var copied = false
        let reviewEditor = AIWorkHandoffView(draft: AIWorkHandoffDraft(title: "Shelf handoff", context: "Shown Shelf items"),
            copy: { _ in }, close: {}, candidates: candidates,
            loadAvailableCandidates: { [HandoffExportCandidate(capture: hidden, store: state.store)] })
        try await withSurface(reviewEditor, width: 500, zoom: 1, dark: false, style: .bubble) { host, window in
            for _ in 0..<20 where !nodes(host).contains(where: { $0.identifier == "handoff-remove-file-" + shown.id.uuidString }) {
                await settle(host)
            }
            try await press("handoff-remove-file-" + shown.id.uuidString, in: host)
            try expect(nodes(host).contains { $0.label == "Excluded from ZIP" }, "Removing a file excludes it from the handoff")
            try await press("handoff-file-" + shown.id.uuidString, in: host)
            try await press("handoff-include-brief", in: host)
            try expect(nodes(host).contains { $0.label.contains("Brief · not included in ZIP") },
                       "The brief remains readable when excluded from the ZIP")
            try await press("handoff-add-saved", in: host)
            for _ in 0..<20 where window.attachedSheet?.contentView == nil { await settle(host) }
            guard let picker = window.attachedSheet?.contentView else { throw failure("Missing saved-file picker") }
            await settle(picker)
            try expect(nodes(picker).contains { $0.identifier == "handoff-saved-file-" + hidden.id.uuidString && $0.enabled != false },
                       "The saved-file picker exposes the available file: \(nodes(picker).map { $0.identifier ?? $0.label })")
            try await press("handoff-saved-file-" + hidden.id.uuidString, in: picker)
            try await press("handoff-saved-add", in: picker)
            for _ in 0..<30 where !nodes(host).contains(where: { $0.identifier == "handoff-file-" + hidden.id.uuidString }) {
                await settle(host)
            }
            try expect(nodes(host).contains { $0.identifier == "handoff-file-" + hidden.id.uuidString },
                       "An explicitly chosen saved file joins the handoff review")
        }
        let editor = AIWorkHandoffView(draft: AIWorkHandoffDraft(title: "Shelf handoff", context: "Shown Shelf items"),
            copy: { try WorkspaceClipboard.write($0, to: clipboard) }, close: { copied = true },
            candidates: candidates, scope: "Shown Shelf items · current filters applied")
        try await withSurface(editor, width: 380, zoom: 1, dark: false, style: .bubble) { host, _ in
            for _ in 0..<20 where !nodes(host).contains(where: { $0.identifier == "handoff-file-" + shown.id.uuidString }) {
                await settle(host)
            }
            try await press("ai-handoff-copy", in: host)
            let text = clipboard.string(forType: .string) ?? ""
            try expect(copied && text.contains("client-a-proposal.txt") && !text.contains("client-b-confidential")
                && !text.contains("later-arrival"), "Copy brief keeps the same reviewed scope on a private clipboard")
        }
    }

    private static func verifyRetainedTaskReader(state: AppState, root: URL) async throws {
        let original = try document(color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let replacement = try document(color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let currentURL = root.appendingPathComponent("approved-task.pdf")
        try original.write(to: currentURL)
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: root.path,
            threadID: "retained-task", threadTitle: "Approved proposal", parentThreadID: nil, turnID: "monday",
            occurredAt: Date(), prompt: "Keep the proposal to two pages.",
            outputs: [.init(id: "proposal", path: currentURL.lastPathComponent, operation: "created", content: original)])
        guard let capture = try await state.store.importAIWork(receipt, projectName: "Retained task").first,
              let file = AIWorkConversationFile(store: state.store, item: capture),
              let managed = state.store.managedURL(for: capture) else { throw failure("Missing retained task fixture") }
        try state.store.setAIApproval(AIWorkApproval(reason: "Client approved the blue proposal"), for: capture, replacing: nil)
        try state.store.convertToTask(capture)
        try replacement.write(to: currentURL)
        state.openCapture(capture.id)
        guard let ownedDraft = state.selectedDraft else { throw failure("No selected task draft") }
        let task = TaskDetailContent(state: state, capture: capture, draft: ownedDraft)
        func taskNodes(in host: NSView) -> [ConversationAX] {
            guard let source = nodes(host).first(where: { $0.identifier == "task-ai-saved-version" }) else { return [] }
            // The source is an explicit accessibility group. Its descendants
            // retain their own approval, retention and verified-reader identities.
            return nodes(source.object)
        }
        func taskControl(_ label: String, in host: NSView) -> Bool {
            let identifier: String
            switch label {
            case "Approved": identifier = "ai-version-approval-" + capture.id.uuidString
            case "Open saved copy": identifier = "ai-open-saved-copy-" + capture.id.uuidString
            case "View full screen": identifier = "task-preview-full-screen"
            default: return false
            }
            return taskNodes(in: host).contains { $0.identifier == identifier && $0.label == label
                && $0.enabled != false && $0.object.responds(to: NSSelectorFromString("accessibilityPerformPress")) }
        }
        try await withSurface(task, width: 560, zoom: 1, dark: false) { host, _ in
            for _ in 0..<20 where !taskControl("View full screen", in: host) { await settle(host) }
            let labels = taskNodes(in: host).map(\.label)
            try expect(taskControl("Approved", in: host), "The actual task independently shows its approval")
            let appearance = try approvalAppearance("ai-version-approval-" + capture.id.uuidString, in: host)
            try expect(appearance.greenFraction > 0.025, "The themed task renders the saved approval in green")
            try expect(labels.contains("Saved copy"), "The actual task independently confirms its retained copy")
            try expect(taskControl("Open saved copy", in: host), "The task exposes the exact saved-copy open action")
            try expect(taskControl("View full screen", in: host), "The task exposes the full-screen reading action")
        }
        // Render the production full-screen content in our nonactivating fixture
        // to verify its PDF without taking over the user's display.
        let reader = TaskMediaFullScreenContent(file: file.reference, kind: .pdf, aiFile: file,
            requiresSavedVerification: true, onClose: {})
        try await withSurface(reader, width: 560, zoom: 1, dark: false) { host, _ in
            var displayedURL: URL?
            for _ in 0..<20 {
                displayedURL = nodes(host).compactMap { ($0.object as? PDFView)?.document?.documentURL }.first
                if displayedURL != nil { break }
                await settle(host)
            }
            guard let displayedURL else { throw failure("Verified task full-screen reader did not render a PDF") }
            try expect(displayedURL != currentURL && displayedURL != managed
                && (try Data(contentsOf: displayedURL)) == original,
                "The task full-screen reader uses a verified private copy of the approved bytes")
            try replacement.write(to: managed)
            try expect((try Data(contentsOf: displayedURL)) == original,
                       "An archive change cannot replace the PDF already being read")
        }
        for deleted in [false, true] {
            if deleted { try FileManager.default.removeItem(at: managed) }
            try await withSurface(reader, width: 560, zoom: 1, dark: false) { host, _ in
                for _ in 0..<20 where !nodes(host).contains(where: { $0.identifier == "task-full-screen-unavailable" }) {
                    await settle(host)
                }
                try expect(nodes(host).contains { $0.identifier == "task-full-screen-unavailable" }
                    && !nodes(host).contains { $0.object is PDFView },
                    "A new full-screen reader refuses a corrupt or missing saved copy even when the current source exists")
            }
        }
        try await withSurface(task, width: 560, zoom: 1, dark: false) { host, _ in
            for _ in 0..<20 where !nodes(host).contains(where: { $0.label.contains("Saved copy unavailable") }) {
                await settle(host)
            }
            let labels = taskNodes(in: host).map(\.label)
            try expect(taskControl("Approved", in: host), "The task retains its approval after the saved copy disappears")
            try expect(labels.contains("Saved copy unavailable"), "The task explains that its exact saved copy is unavailable")
            try expect(!taskControl("Open saved copy", in: host), "An unavailable saved copy has no misleading open action")
        }
        try expect(capture.aiApproval != nil && (try Data(contentsOf: currentURL)) == replacement,
                   "Failed historical readers leave the decision and the current workspace file untouched")
    }


    private static func verifyExtendedSavedVersions(state: AppState, theme: ThemeSettings, root: URL) async throws {
        @MainActor func png(_ color: CGColor) throws -> Data {
            guard let context = CGContext(data: nil, width: 180, height: 90, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failure("No image context") }
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 180, height: 90))
            guard let image = context.makeImage(),
                  let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw failure("No saved-version image fixture")
            }
            return bytes
        }
        @MainActor func metadata(_ capture: Capture) throws -> Data {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(CaptureSnapshot(capture))
        }
        @MainActor func blueImage(in host: NSView) -> Bool {
            guard let node = nodes(host).first(where: { $0.object is CaptureImageViewportView }),
                  let view = node.object as? CaptureImageViewportView, !node.frame.isEmpty,
                  let pixel = renderedColor(in: view, at: NSPoint(x: node.frame.midX, y: node.frame.midY)) else { return false }
            return pixel.blueComponent > 0.8 && pixel.redComponent < 0.2
        }
        let blue = CGColor(red: 0, green: 0, blue: 1, alpha: 1)
        let red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        for (name, kind, attached) in [("standalone-pdf", CaptureKind.pdf, false),
                                      ("attached-pdf", .pdf, true), ("converted-image", .image, false)] {
            let original = try (kind == .pdf ? document(color: blue) : png(blue))
            let replacement = try (kind == .pdf ? document(color: red) : png(red))
            let filename = name + (kind == .pdf ? ".pdf" : ".png")
            let source = root.appendingPathComponent(filename)
            try replacement.write(to: source)
            let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: root.path,
                threadID: "extended-versions", threadTitle: "Retained extended versions", parentThreadID: nil,
                turnID: name, occurredAt: Date(), prompt: "Keep the approved blue version.",
                outputs: [.init(id: name, path: filename, operation: "created", content: original)])
            guard let capture = try await state.store.importAIWork(receipt, projectName: "Extended copies").first,
                  let managed = state.store.managedURL(for: capture) else { throw failure("No extended saved file") }
            try state.store.setAIApproval(AIWorkApproval(reason: "Approved blue version"), for: capture, replacing: nil)
            let owner: Capture
            if attached {
                owner = try state.store.createTask(text: "Read the retained source attachment", projectName: "Extended copies")
                try state.store.attachCapture(capture, to: owner)
            } else {
                if kind == .image { try state.store.convertToTask(capture) }
                owner = capture
            }
            let draft = state.detailDraft(for: owner)
            draft.commentComposer = "Keep this unsent comment"
            let beforeOwner = try metadata(owner), beforeCapture = try metadata(capture)
            let zoom = CaptureZoomState()
            let screen = CaptureExtendedScreen(state: state, capture: owner, draft: draft, theme: theme,
                zoomForPrimary: { _ in zoom }, onClose: {})
            try await withSurface(screen, width: 980, zoom: 1, dark: false) { host, _ in
                var displayedURL: URL?
                for _ in 0..<20 {
                    displayedURL = nodes(host).compactMap { ($0.object as? PDFView)?.document?.documentURL }.first
                    if (kind == .pdf ? displayedURL != nil : blueImage(in: host)) { break }
                    await settle(host)
                }
                if kind == .pdf {
                    guard let displayedURL else { throw failure("Extended saved PDF did not mount") }
                    try expect(displayedURL != managed && displayedURL != source
                        && (try Data(contentsOf: displayedURL)) == original,
                        name + " Extended View reads a verified private copy of the selected historical version")
                } else {
                    try expect(blueImage(in: host), "Extended View renders the converted AI task's approved blue pixels")
                }
                let previousScale = zoom.scale
                zoom.zoomIn()
                await settle(host)
                try expect(zoom.scale > previousScale, "Verified Extended View retains native preview zoom")
                try replacement.write(to: managed)
                await settle(host)
                if let displayedURL {
                    try expect((try Data(contentsOf: displayedURL)) == original,
                        "An archive edit cannot replace the PDF already open in Extended View")
                } else {
                    try expect(blueImage(in: host), "An archive edit cannot replace the image already open in Extended View")
                }
            }
            for missing in [false, true] {
                if missing { try FileManager.default.removeItem(at: managed) }
                try await withSurface(screen, width: 980, zoom: 1, dark: false) { host, _ in
                    for _ in 0..<20 where !nodes(host).contains(where: { $0.identifier == "capture-extended-unavailable" }) {
                        await settle(host)
                    }
                    try expect(nodes(host).contains { $0.identifier == "capture-extended-unavailable" }
                        && !nodes(host).contains { $0.object is PDFView || $0.object is CaptureImageViewportView },
                        name + " Extended View rejects a " + (missing ? "missing" : "changed") + " saved copy without live-source substitution")
                }
            }
            try original.write(to: managed)
            try await withSurface(screen, width: 980, zoom: 1, dark: false) { host, _ in
                for _ in 0..<20 {
                    let ready = kind == .pdf
                        ? nodes(host).contains { ($0.object as? PDFView)?.document != nil }
                        : blueImage(in: host)
                    if ready { break }
                    await settle(host)
                }
                try expect(!nodes(host).contains { $0.identifier == "capture-extended-unavailable" }
                    && (kind == .pdf ? nodes(host).contains { ($0.object as? PDFView)?.document != nil } : blueImage(in: host)),
                    "Restoring exact bytes lets a new Extended View recover")
            }
            try expect((try metadata(owner)) == beforeOwner && (try metadata(capture)) == beforeCapture
                && draft.commentComposer == "Keep this unsent comment"
                && (try Data(contentsOf: source)) == replacement,
                "Extended readers preserve capture/task metadata, approval, draft and live source bytes")
        }
    }

    private static func verifyExpandedProviderFileActions(state: AppState) async throws {
        let bytes = try document(color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        for source in ["Claude", "Figma Make"] {
            let receipt = AIWorkReceipt(schemaVersion: 1, source: source, workspace: "/" + source,
                threadID: source == "Claude" ? "019abcd1-1c2d-73ef-8c1e-123456789abc" : "ReaderFixture",
                threadTitle: source + " file controls", parentThreadID: nil, turnID: "saved-reader",
                occurredAt: Date(), prompt: "Create the two-page client guide.",
                outputs: [.init(id: "guide", path: "client-guide.pdf", operation: "saved", content: bytes)])
            guard let capture = try await state.store.importAIWork(receipt, projectName: nil).first,
                  let original = capture.aiWork?.originalSourceURL else { throw failure("Missing provider reader fixture") }
            let headerSourceID = source == "Claude" ? "ai-chat-open-claude" : "ai-chat-open-figma"
            var promptReceipt = receipt
            promptReceipt.turnID = "prompt-reader"; promptReceipt.outputs = []
            guard let prompt = try await state.store.importAIWork(promptReceipt, projectName: nil).first else {
                throw failure("Missing prompt-only provider fixture")
            }
            for style: WorkspaceStyle in [.classic, .bubble] {
                var opened: [URL] = []
                let reader = AIWorkConversationView(state: state, anchor: capture, onClose: {})
                    .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
                try await withSurface(reader, width: 380, zoom: 1, dark: false, style: style,
                                      textSize: .large) { host, window in
                    try expect(nodes(host).contains { $0.identifier == headerSourceID },
                               "Conversation mode retains its provider source link")
                    for _ in 0..<20 where !nodes(host).contains(where: { $0.label == "Saved copy" }) {
                        await settle(host)
                    }
                    let labels = nodes(host).map(\.label)
                    try expect(labels.contains("Saved copy")
                        && !labels.contains(where: { $0.contains("Saved copy unavailable") || $0.contains("The saved file is missing") }),
                        source + " " + style.rawValue + " conversation reports verified retention once without a contradictory missing-file warning")
                    try await press("ai-chat-preview-" + capture.id.uuidString, in: host)
                    let active = nodes(host).filter { $0.enabled == true && !$0.frame.isEmpty && window.frame.contains($0.frame) }
                    let downloadID = "ai-download-file-" + capture.id.uuidString
                    let originalID = "ai-original-file-" + capture.id.uuidString
                    try expect(active.contains { $0.identifier == downloadID && $0.label == "Download"
                            && $0.frame.width >= 22 && $0.frame.height >= 22 }
                        && active.contains { $0.identifier == originalID && $0.label == "Open original" }
                        && nodes(host).contains { $0.identifier == "ai-drag-file-" + capture.id.uuidString
                            && $0.label == "Drag saved file" && !$0.frame.isEmpty },
                        source + " expanded " + style.rawValue + " reader has visible download, drag and source controls")
                    try expect(!nodes(host).contains { $0.identifier == headerSourceID },
                               "The expanded file avoids a second header action for the same original source")
                    try expect(active.contains { $0.identifier == "ai-chat-preview-back" }
                        && nodes(host).contains { $0.label == "client-guide.pdf" },
                        "The expanded provider reader retains Back and its draggable filename")
                    try await press(originalID, in: host)
                    try expect(opened == [original], "Open original resolves the exact provider file or conversation")
                    try expect(nodes(host).contains { $0.label.contains("Page 1 of 2") },
                               "Provider file controls preserve the loaded two-page PDF preview")
                    let providerName = source == "Claude" ? "claude" : "figma-make"
                    try snapshotReader(host, name: "expanded-" + providerName + "-" + style.rawValue + "-large")
                    try expect(nodes(host).contains { $0.label == "Next" && $0.press() },
                               "The expanded provider preview keeps its page controls")
                    await settle(host)
                    try expect(nodes(host).contains { $0.label.contains("Page 2 of 2") }
                        && nodes(host).contains { $0.identifier == downloadID && $0.enabled == true },
                        "The provider's file actions stay available after PDF paging")
                    try await press("ai-chat-preview-back", in: host)
                    try expect(nodes(host).contains { $0.identifier == "ai-chat-preview-" + capture.id.uuidString }
                        && !nodes(host).contains { $0.identifier == "ai-chat-preview-back" }
                        && nodes(host).contains { $0.identifier == headerSourceID },
                        "Back restores the selected provider exchange and its header source link in the same window")
                }
                let promptReader = AIWorkConversationView(state: state, anchor: prompt, onClose: {})
                try await withSurface(promptReader, width: 380, zoom: 1, dark: false, style: style) { host, _ in
                    try expect(nodes(host).contains { $0.identifier == headerSourceID && $0.enabled == true },
                               "Prompt-only " + source + " conversations retain the provider source action")
                }
            }
            if source == "Figma Make" {
                guard let saved = state.store.managedURL(for: capture) else { throw failure("Missing provider saved file") }
                try Data("A corrupted saved provider file".utf8).write(to: saved)
                for style: WorkspaceStyle in [.classic, .bubble] {
                    let reader = AIWorkConversationView(state: state, anchor: capture, onClose: {})
                    try await withSurface(reader, width: 380, zoom: 1, dark: false, style: style) { host, _ in
                        for _ in 0..<20 where !nodes(host).contains(where: { $0.label == "Saved copy unavailable" }) {
                            await settle(host)
                        }
                        let labels = nodes(host).map(\.label)
                        try expect(labels.contains("Saved copy unavailable") && !labels.contains("Saved copy"),
                                   style.rawValue + " file preview still reports a real retained-file verification failure")
                    }
                }
            }
        }
    }

    private static func verifyManualImports(state: AppState) async throws {
        var searchSource: String?
        let section = AIWorkSettingsSection(sync: state.aiWorkSync, projects: []) { searchSource = $0 }
        try await withSurface(section.daBinTextSize(.large), width: 380, zoom: 1, dark: false) { host, _ in
            for (tool, source, action) in [("codex", "Codex", "ai-work-connect-codex"),
                                            ("claude", "Claude", "ai-work-import-claude"),
                                            ("figma", "Figma Make", "ai-work-save-figma")] {
                if !nodes(host).contains(where: { $0.identifier == "ai-tool-choose-" + tool }) {
                    try await press("ai-tools-toggle-catalog", in: host)
                }
                try await press("ai-tool-choose-" + tool, in: host)
                try expect(nodes(host).contains { $0.identifier == action }, "Selected tool exposes its setup action")
                try await press("ai-work-browse-" + source, in: host)
                try expect(searchSource == source, "The displayed source opens its own saved work")
            }
        }
        let failSave: (AIWorkReceipt) async throws -> Void = { _ in throw failure("Unexpected write before confirmation") }
        var savedFigma: AIWorkReceipt?
        let form = FigmaMakeImportView(project: "Atlas") { receipt in
            try await state.aiWorkSync.saveSelectedWork(receipt, project: "Atlas")
            savedFigma = receipt
        }
        try await withSurface(form, width: 380, zoom: 1, dark: false) { host, _ in
            let ids = Set(nodes(host).compactMap(\.identifier))
            try expect(ids.contains("figma-make-link") && ids.contains("figma-make-choose-export") && ids.contains("figma-make-save"),
                       "Figma Make form exposes the editor link, attachment and commit controls")
            try expect(nodes(host).contains { $0.identifier == "figma-make-destination" && $0.label.contains("Atlas") }
                && nodes(host).contains { $0.label.contains("No automatic sync") },
                "The Figma import shows its fixed destination and manual-only capability before saving")
            try expect(nodes(host).contains { $0.identifier == "figma-make-save" && $0.frame.height >= 32 },
                       "The Figma import uses the shared accessible commit target")
            @MainActor func enter(_ value: String, in id: String) async throws {
                let control = nodes(host).first { $0.identifier == id }?.object
                guard let field = (control as? NSTextField) ?? ((control as? NSCell)?.controlView as? NSTextField) else {
                    throw failure("Missing editable field " + id)
                }
                field.stringValue = value
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                await settle(host)
            }
            try await enter("https://figma.site/published-design", in: "figma-make-link")
            try await press("figma-make-save", in: host)
            try expect(nodes(host).contains { $0.identifier == "figma-make-error" } && savedFigma == nil,
                       "A published-site link stays on the sheet for correction")
            try await enter("https://www.figma.com/make/FormFixture/Atlas?node-id=1-3&t=discard", in: "figma-make-link")
            try await enter("figma, maps, figma", in: "figma-make-mcp-servers")
            let tap = Date()
            try await press("figma-make-save", in: host)
            guard let savedFigma else { throw failure("Missing saved Figma exchange") }
            try expect(savedFigma.occurredAt >= tap && savedFigma.occurredAt <= Date(),
                       "An untouched event date uses the Save action time")
            try expect(savedFigma.prompt == "https://www.figma.com/make/FormFixture" && savedFigma.mcpServers == ["figma", "maps"],
                       "The corrected form saves the canonical editor link and entered server names")
        }
        guard let savedFigma, let figmaCard = state.store.currentCapture(id: savedFigma.provenance(for: nil).captureID) else {
            throw failure("Missing imported Figma Make card")
        }
        var opened: [URL] = []
        let figmaConversation = AIWorkConversationView(state: state, anchor: figmaCard, onClose: {})
            .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
        try await withSurface(figmaConversation, width: 380, zoom: 1, dark: false) { host, _ in
            try await press("ai-chat-open-figma", in: host)
            try expect(opened.map(\.absoluteString) == ["https://www.figma.com/make/FormFixture?node-id=1-3"],
                       "Open the recorded Make file location without forwarding sharing tokens")
        }
        try await withSurface(ClaudeChatImportView(project: "Atlas", save: failSave), width: 380, zoom: 1, dark: true) { host, _ in
            let ids = Set(nodes(host).compactMap(\.identifier))
            try expect(ids.contains("claude-choose-export") && ids.contains("claude-import-selected"),
                       "Claude sheet exposes the export picker and explicit import action")
            try expect(nodes(host).contains { $0.identifier == "claude-import-destination" && $0.label.contains("Atlas") }
                && nodes(host).contains { $0.label.contains("No automatic sync") },
                "Claude identifies its destination and manual-only import before choosing an export")
            try expect(nodes(host).contains { $0.identifier == "claude-import-selected" && $0.frame.height >= 32 },
                       "The Claude import keeps its shared commit target while disabled before selection")
        }
        try await verifyClaudeImportDates()
    }
    
    private static func verifyClaudeImportDates() async throws {
        for (width, style, dark) in [(CGFloat(400), WorkspaceStyle.orbit, true), (CGFloat(760), .classic, false)] {
            var saves = 0
            let form = ClaudeDateSheetFixture(width: width, save: { _ in saves += 1 })
            try await withSurface(form, width: width, zoom: 1, dark: dark, style: style, height: 720) { parent, presentingWindow in
                try await press("qa-open-claude-import", in: parent)
                var importSheet: NSWindow?
                for _ in 0..<15 {
                    if let sheet = presentingWindow.attachedSheet, let content = sheet.contentView,
                       nodes(content).contains(where: { $0.identifier == "claude-import-dates-mode" }) {
                        importSheet = sheet
                        break
                    }
                    await settle(parent)
                }
                guard let window = importSheet, let host = window.contentView else {
                    throw failure("Claude import must open as an actual SwiftUI sheet")
                }
                defer {
                    if presentingWindow.attachedSheet === window { presentingWindow.endSheet(window) }
                }
                try expect(window.sheetParent === presentingWindow && abs(host.bounds.width - width) < 1,
                           "The \(Int(width))-point date fixture uses the app’s actual sheet boundary")
                // Native calendars can use a popover window. Admit only this
                // sheet or a newly opened in-process window, never its presenter.
                let existingWindows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
                @MainActor func calendarSurfaces() -> [NSView] {
                    [host] + NSApp.windows.filter {
                        $0.isVisible && !existingWindows.contains($0.windowNumber)
                    }.compactMap(\.contentView)
                }
                let mode = "claude-import-dates-mode"
                let forbidden = ["From now on", "Since connection"]
                @MainActor func detail() -> String {
                    nodes(host).first { $0.identifier == "claude-import-dates-detail" }?.label ?? ""
                }
                try expect(nodes(host).contains { $0.identifier == mode } && detail().contains("any date"),
                           "Claude starts with visible All dates and no hidden future cutoff")
                try await chooseMenuItem("Last 7 days", in: host, pickerID: mode, excluding: forbidden, confinedToSheet: true)
                let week = detail()
                try expect(week.contains("Fixed dates") && !nodes(host).contains { $0.identifier == "claude-import-dates-from" },
                           "The seven-day preset is accessible and remains a compact fixed range")
                try await chooseMenuItem("Last 30 days", in: host, pickerID: mode, excluding: forbidden, confinedToSheet: true)
                try expect(detail().contains("Fixed dates") && detail() != week,
                           "The thirty-day preset visibly changes the included date range")
                try await chooseMenuItem("Custom range", in: host, pickerID: mode, excluding: forbidden, confinedToSheet: true)
                let fromID = "claude-import-dates-from", throughID = "claude-import-dates-through"
                for id in [mode, fromID, throughID] {
                    guard let item = nodes(host).first(where: { $0.identifier == id && !$0.frame.isEmpty }) else {
                        throw failure("Missing shared date control " + id)
                    }
                    try expect(window.frame.insetBy(dx: -1, dy: -1).contains(item.frame),
                               "All import-date controls remain inside the \(Int(width))-point view")
                    if id != mode { try expect(item.frame.height >= 32, "Custom date controls retain a 32-point calendar target") }
                }
                let oldFrom = nodes(host).first { $0.identifier == fromID }?.accessibleValue
                let calendar = Calendar.current
                let first = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: Date()))!
                let step = calendar.component(.day, from: first) == 1 ? 1 : -1
                let chosen = calendar.date(byAdding: .day, value: step, to: first)!
                let dayID = "project-calendar-day-" + CaptureCalendar.dayString(chosen)
                try await press(fromID, in: host)
                var calendarHost: NSView?
                for _ in 0..<20 {
                    calendarHost = calendarSurfaces().first {
                        nodes($0).contains { $0.identifier == dayID }
                    }
                    if calendarHost != nil { break }
                    await settle(host)
                }
                guard let calendarHost else { throw failure("Claude's custom From control did not open its themed calendar") }
                try expect(presentingWindow.attachedSheet === window
                    && nodes(calendarHost).contains { $0.identifier == dayID && !$0.frame.isEmpty
                        && calendarHost.window?.frame.insetBy(dx: -1, dy: -1).contains($0.frame) == true },
                    "The custom calendar exposes visible days while its import sheet stays open")
                try snapshotReader(calendarHost, name: "claude-import-calendar-\(Int(width))")
                try await press(dayID, in: calendarHost)
                await settle(host)
                let updatedFrom = nodes(host).first { $0.identifier == fromID }?.accessibleValue
                try expect(updatedFrom != nil && updatedFrom != oldFrom,
                           "Selecting a real calendar day updates the shared From date")
                // A return to the picker must retain the chosen dates; it must not
                // recalculate the month preset or reset to today's date.
                try await press(fromID, in: host)
                var reopened: NSView?
                for _ in 0..<20 {
                    reopened = calendarSurfaces().first {
                        nodes($0).contains { $0.identifier == dayID }
                    }
                    if reopened != nil { break }
                    await settle(host)
                }
                guard let reopened else { throw failure("The shared From calendar could not be reopened") }
                try await press(dayID, in: reopened)
                await settle(host)
                try expect(nodes(host).first { $0.identifier == fromID }?.accessibleValue == updatedFrom,
                           "Reopening and confirming the calendar retains the chosen day")
                try snapshotReader(host, name: "claude-import-dates-\(Int(width))-" + style.rawValue)
                try await chooseMenuItem("All dates", in: host, pickerID: mode, excluding: forbidden, confinedToSheet: true)
                try expect(!nodes(host).contains { $0.identifier == fromID || $0.identifier == throughID }
                           && detail().contains("any date") && saves == 0,
                           "Clearing date filters removes both bounds without importing anything")
                guard let close = nodes(host).first(where: { $0.label == "Close" && $0.enabled == true
                    && !$0.frame.isEmpty && window.frame.insetBy(dx: -1, dy: -1).contains($0.frame) }) else {
                    throw failure("The import sheet needs a visible enabled Close action")
                }
                try expect(close.press(), "Close the import sheet with its real command")
                for _ in 0..<10 where presentingWindow.attachedSheet != nil { await settle(parent) }
                try expect(presentingWindow.attachedSheet == nil && saves == 0,
                           "Closing date setup returns to its presenter without saving or importing")
            }
        }
    }

    private static func pdfColor(_ input: AIWorkConversationFile) async throws -> NSColor {
        let preview = await AIWorkConversationRenderer.shared.render(input)
        guard case .image(let frame, let pages) = preview, pages == 2,
              let pixel = NSBitmapImageRep(cgImage: frame.image).colorAt(x: frame.image.width / 2, y: frame.image.height / 2)?.usingColorSpace(.deviceRGB) else {
            throw failure("Unreadable PDF preview")
        }
        return pixel
    }
}
