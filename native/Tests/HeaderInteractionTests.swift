import AppKit
import Carbon
import ApplicationServices
import Foundation
import SwiftUI

@MainActor
private final class HeaderReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

/// SwiftUI's virtual accessibility nodes implement AppKit selectors without
/// always declaring conformance to the complete NSAccessibility protocol.
/// Invoke the documented own-process methods after checking each selector;
/// requiring protocol conformance here silently discards those real controls.
@MainActor
private struct HeaderAccessibilityNode {
    let object: NSObject

    private func value(_ selectorName: String) -> Any? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }

    func accessibilityIdentifier() -> String? {
        (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String)
    }
    func accessibilityRole() -> String? {
        (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String)
    }
    private static func plainText(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }
    func accessibilityLabel() -> String? {
        // Native menu titles may be attributed strings on newer macOS.
        // Read both modern selectors and legacy AX attributes without losing
        // the exact accessible text that a real client receives.
        [value("accessibilityLabel"), value("accessibilityTitle"),
         attribute("AXTitle"), attribute("AXDescription")]
            .compactMap(Self.plainText).first { !$0.isEmpty }
    }
    var labelDiagnostic: String {
        func describe(_ name: String, _ candidate: Any?) -> String {
            guard let candidate else { return name + "=nil" }
            return "\(name)={type=\(type(of: candidate)), value=\(String(reflecting: candidate))}"
        }
        return "object=\(type(of: object)), " + [
            describe("accessibilityLabel", value("accessibilityLabel")),
            describe("accessibilityTitle", value("accessibilityTitle")),
            describe("AXTitle", attribute("AXTitle")),
            describe("AXDescription", attribute("AXDescription"))
        ].joined(separator: ", ")
    }
    func accessibilityValue() -> String? {
        (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String)
    }
    func accessibilityEnabled() -> Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return attribute("AXEnabled") as? Bool ?? false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func accessibilityFocused() -> Bool {
        let selector = NSSelectorFromString("isAccessibilityFocused")
        guard object.responds(to: selector) else { return attribute("AXFocused") as? Bool ?? false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func accessibilityFrame() -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        if object.responds(to: selector) {
            typealias FrameGetter = @convention(c) (AnyObject, Selector) -> NSRect
            let getter = unsafeBitCast(object.method(for: selector), to: FrameGetter.self)
            return getter(object, selector)
        }
        if let position = attribute("AXPosition") as? NSValue,
           let size = attribute("AXSize") as? NSValue {
            return NSRect(origin: position.pointValue, size: size.sizeValue)
        }
        return .zero
    }
    /// Native popup cells expose their rendered symbol through AXFrame. Their
    /// actual clickable region belongs to the backing NSPopUpButton view.
    func interactionFrame() -> NSRect {
        if let cell = object as? NSCell, let view = cell.controlView, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return accessibilityFrame()
    }
    func supportsAccessiblePress() -> Bool {
        object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            || ((value("accessibilityActionNames") as? [String])?.contains("AXPress") == true
                && object.responds(to: NSSelectorFromString("accessibilityPerformAction:")))
    }
    func accessibilityPerformPress() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        if object.responds(to: selector) {
            typealias PressAction = @convention(c) (AnyObject, Selector) -> Bool
            let action = unsafeBitCast(object.method(for: selector), to: PressAction.self)
            return action(object, selector)
        }
        let legacySelector = NSSelectorFromString("accessibilityPerformAction:")
        guard (value("accessibilityActionNames") as? [String])?.contains("AXPress") == true,
              object.responds(to: legacySelector) else { return false }
        _ = object.perform(legacySelector, with: "AXPress" as NSString)
        return true
    }
    var children: [Any] {
        var results: [Any] = []
        for selector in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(selector) as? [Any] { results.append(contentsOf: values) }
        }
        if let values = attribute("AXChildren") as? [Any] { results.append(contentsOf: values) }
        // Some AppKit bridge views are ignored accessibility containers and
        // reveal their SwiftUI virtual tree only below a physical subview.
        if let view = object as? NSView { results.append(contentsOf: view.subviews) }
        return results
    }
}

/// A SwiftUI menu picker may expose a virtual AXPopUpButton rather than an
/// NSPopUpButton. Observe the real native menu created by its press action and
/// end tracking before dispatching that menu's own selection binding.
@MainActor
private final class HeaderPickerMenuTracking {
    weak var window: NSWindow?
    private let deadline = ProcessInfo.processInfo.systemUptime + 2
    private(set) var menus: [NSMenu] = []
    private(set) var ended = Set<ObjectIdentifier>()
    private(set) var timedOut = false

    init(window: NSWindow) { self.window = window }
    func began(_ menu: NSMenu) {
        if !menus.contains(where: { $0 === menu }) { menus.append(menu) }
    }
    func didEnd(_ menu: NSMenu) { ended.insert(ObjectIdentifier(menu)) }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        guard let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return }
        NSApp.postEvent(escape, atStart: true)
    }
}

/// Interacts only with an isolated production window, through its accessibility
/// elements and application menu. No global pointer, clipboard or user archive.
@main
private enum HeaderInteractionTests {
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "HeaderInteractionTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
    @MainActor private static func settle(_ seconds: TimeInterval = 0.18) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
    @MainActor private static func waitForSearchEditor(in hosting: NSView, window: NSWindow) async -> Bool {
        func hasSearchEditor(_ view: NSView) -> Bool {
            if let field = view as? NSTextField, field.placeholderString == BoardView.searchPlaceholder,
               let editor = field.currentEditor() as? NSTextView {
                return editor.isFieldEditor && window.firstResponder === editor
            }
            return view.subviews.contains(where: hasSearchEditor)
        }
        // The production host completes pending native focus after mounting.
        // Yield this fixture's main-actor job so that queued handshake can run.
        let deadline = Date().addingTimeInterval(1)
        repeat {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
            settle(0.01)
            if hasSearchEditor(hosting) { return true }
        } while Date() < deadline
        return false
    }
    @MainActor private static func verifyPersistentTimelineSearch(in hosting: NSView, window: NSWindow,
                                                                 state: AppState, context: String) throws {
        try expect([BoardRoute.inbox, .daily, .weekly].contains(state.route),
                   "\(context) checks the actual Captions/Inbox, Day or Week route")
        func queryFields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable,
               field.placeholderString == BoardView.searchPlaceholder, !field.isHiddenOrHasHiddenAncestor {
                return [field]
            }
            return view.subviews.flatMap { queryFields(in: $0) }
        }
        let fields = queryFields(in: hosting)
        try expect(fields.count == 1, "\(context) mounts exactly one visible native global query field")
        guard let field = fields.first else { return }
        let nativeFrame = window.convertToScreen(field.convert(field.bounds, to: nil))
        let accessible = try element(hosting, identifier: "global-search")
        let accessibleFrame = accessible.accessibilityFrame()
        try expect(field.window === window && field.isDescendant(of: hosting),
                   "\(context) keeps its permanent query field in the production host")
        try expect(nativeFrame.width > 0 && nativeFrame.height >= 14,
                   "\(context) retains a usable native search hit target: \(NSStringFromRect(nativeFrame))")
        try expect(accessibleFrame.width > 0 && accessibleFrame.height > 0
                   && window.frame.insetBy(dx: -1, dy: -1).contains(accessibleFrame)
                   && window.frame.insetBy(dx: -1, dy: -1).contains(nativeFrame),
                   "\(context) keeps the visible and native search field fully inside its window")
        let placeholderWidth = ("Search DaBin" as NSString).size(withAttributes: [.font: field.font ?? NSFont.systemFont(ofSize: 13)]).width
        try expect(field.placeholderString == "Search DaBin" && placeholderWidth <= field.bounds.width,
                   "\(context) shows the complete search prompt within the native field")
        try expect(accessible.accessibilityLabel()?.contains("Search everything saved in DaBin") == true,
                   "\(context) identifies the permanent field as global search")
        if let root = window.contentView {
            let center = NSPoint(x: field.bounds.midX, y: field.bounds.midY)
            let windowPoint = field.convert(center, to: nil)
            let hitPoint = root.superview.map { $0.convert(windowPoint, from: nil) } ?? windowPoint
            let recipient = root.hitTest(hitPoint)
            try expect(recipient === field || recipient?.isDescendant(of: field) == true
                       || (recipient != nil && recipient === field.currentEditor()),
                       "\(context) routes the visible field center to its native query control/editor")
        } else {
            try expect(false, "\(context) retains the production window content view")
        }
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "board-search" },
                   "\(context) avoids a duplicate launch-search icon beside the permanent field")

        let toolbarIDs = ["board-logo", "timeline-auto-capture", "workspace-project-picker", "timeline-action-add",
                          "board-more", "window-expand", "window-close"]
        let toolbar = try toolbarIDs.map { try element(hosting, identifier: $0) }
        // Native popup cells retain an invisible backing-view inset; match the
        // existing toolbar checks by comparing their rendered AX frames.
        let toolbarFrames = toolbar.map { $0.accessibilityFrame() }.sorted { $0.minX < $1.minX }
        try expect(toolbarFrames.allSatisfy {
            $0.width > 0 && $0.height > 0 && window.frame.insetBy(dx: -1, dy: -1).contains($0)
        }, "\(context) keeps remaining compact toolbar controls visible inside the window")
        try expect(toolbarFrames.allSatisfy { abs($0.midY - toolbarFrames[0].midY) < 2 }
                   && zip(toolbarFrames, toolbarFrames.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
                   "\(context) retains one aligned toolbar row without overlapping controls")
        let settingsFrame = try element(hosting, identifier: "board-settings").accessibilityFrame()
        try expect(abs(settingsFrame.midY - accessibleFrame.midY) <= 2 && settingsFrame.minX >= accessibleFrame.maxX,
                   "\(context) places Settings immediately after the permanent search field")
        // Date paging belongs only to actual Day/Week; Captions uses the shared Plus.
        // The actual state route above is required, not optional-control discovery.
        let navigationIDs = ["primary-inbox", "primary-today", "primary-workspace", "board-back", "board-forward",
                             "timeline-mode-daily", "timeline-mode-weekly"]
            + (state.route == .inbox ? []
               : ["timeline-previous-date", "timeline-date", "timeline-next-date"])
        let navigationFrames = try navigationIDs.map { try element(hosting, identifier: $0).accessibilityFrame() }
        try expect(navigationFrames.allSatisfy {
            $0.width > 0 && $0.height > 0 && window.frame.insetBy(dx: -1, dy: -1).contains($0)
        }, "\(context) preserves visible primary, history and date navigation beside the permanent search")
    }
    @MainActor private static func presentation(_ identifier: String, in application: NSApplication) -> NSWindow? {
        application.windows.first { candidate in
            guard candidate.isVisible, let content = candidate.contentView else { return false }
            return elements(in: content).contains { $0.accessibilityIdentifier() == identifier }
        }
    }

    @MainActor private static func chooseHeaderProject(_ choice: String, in hosting: NSView,
                                                       window: NSWindow, application: NSApplication) async throws {
        try press(hosting, identifier: "workspace-project-picker")
        var pickerWindow: NSWindow?
        for _ in 0..<30 {
            pickerWindow = presentation("project-picker-search", in: application)
            if pickerWindow != nil { break }
            await Task.yield(); try? await Task.sleep(for: .milliseconds(10)); settle(0.01)
        }
        guard let pickerWindow, let content = pickerWindow.contentView else {
            throw NSError(domain: "HeaderInteractionTests", code: 25,
                userInfo: [NSLocalizedDescriptionKey: "The shared Search project picker did not open"])
        }
        for id in ["project-picker-new", "project-picker-manage", "project-picker-archived"] {
            let action = try element(content, identifier: id)
            try expect(action.supportsAccessiblePress(), "The shared project menu preserves \(id)")
        }
        // Reopening scrolls the lazy list to the current project. Filter system
        // choices too so every action is rendered before an AX client presses it.
        let search = try element(content, identifier: "project-picker-search")
        guard let field = search.object as? NSTextField else {
            throw NSError(domain: "HeaderInteractionTests", code: 27,
                userInfo: [NSLocalizedDescriptionKey: "Project filtering requires its native text field"])
        }
        field.selectText(nil)
        guard let editor = field.currentEditor() as? NSTextView else {
            throw NSError(domain: "HeaderInteractionTests", code: 28,
                userInfo: [NSLocalizedDescriptionKey: "Project filtering did not receive native editing focus"])
        }
        editor.insertText(choice, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try expect(editor.string == choice, "The native project picker receives the entire query")
        let deadline = ContinuousClock.now + .seconds(2)
        var option: HeaderAccessibilityNode?
        repeat {
            try await Task.sleep(for: .milliseconds(20))
            content.layoutSubtreeIfNeeded()
            option = elements(in: content).first {
                $0.accessibilityLabel() == "Project " + choice && $0.accessibilityEnabled() && $0.supportsAccessiblePress()
            }
        } while option == nil && ContinuousClock.now < deadline
        guard let option else {
            throw NSError(domain: "HeaderInteractionTests", code: 26,
                userInfo: [NSLocalizedDescriptionKey: "Missing shared project choice: " + choice])
        }
        try expect(option.accessibilityPerformPress(), "The real shared picker selects \(choice)")
        for _ in 0..<30 where presentation("project-picker-search", in: application) != nil {
            await Task.yield(); try? await Task.sleep(for: .milliseconds(10)); settle(0.01)
        }
        try expect(presentation("project-picker-search", in: application) == nil, "Selecting \(choice) dismisses the project picker")
    }

    @MainActor private static func verifySearchContextHeader(in hosting: NSView, window: NSWindow,
                                                             state: AppState, application: NSApplication, theme: ThemeSettings,
                                                             capture: Capture) async throws {
        let source = "Fictional working project"
        let first = "Fictional search A", second = "Fictional search B"
        for project in [source, first, second] {
            try state.workspace.createProject(name: project, colorHex: WorkspaceStore.defaultProjectColorHex)
        }
        let originalProject = state.libraryProject
        let originalUnfiled = state.workspace.explorerUnfiledOnly
        let capturedIDs = Set(state.store.captures.map(\.id))
        state.newTaskDraft.reset(); state.clearNewNoteDraft()
        state.openLibrary()
        try expect(state.navigateProject(source), "Context fixture selects its independent working project")
        state.performSearchCommand(); state.selectSearchProject(first)
        state.query = "Header context fixture"
        state.openNewTask(); state.newTaskDraft.text = "Keep this authored task"
        state.performSearchCommand(); state.openNewNote(); state.newNoteText = "Keep this authored note"
        state.performSearchCommand(); settle()
        try expect(state.newTaskProject == first && state.newNoteProject == first,
                   "Both authored drafts start in the visible Search project")
        let fixedIDs = ["board-logo", "timeline-auto-capture", "workspace-project-picker", "timeline-action-add",
                        "board-settings", "board-more", "window-expand", "window-close", "global-search",
                        "primary-workspace", "primary-today", "primary-inbox"]
        let baseline = try Dictionary(uniqueKeysWithValues: fixedIDs.map {
            ($0, try element(hosting, identifier: $0).accessibilityFrame())
        })
        for route in [BoardRoute.settings, .newTask, .newNote, .detail] {
            state.performSearchCommand(); state.selectSearchProject(first)
            switch route {
            case .settings: state.showSettings()
            case .newTask: state.openNewTask()
            case .newNote: state.openNewNote()
            default: state.openCapture(capture.id)
            }
            settle()
            try expect(state.route == route && state.usesSearchProjectContext && state.primaryBoardRoute == .library,
                       "\(route) retains its originating Search and Projects context")
            let picker = try element(hosting, identifier: "workspace-project-picker")
            try expect(picker.accessibilityLabel() == "Project, " + first,
                       "\(route) displays the active Search project rather than the hidden working project")
            let detailDraft = state.selectedDraft
            try await chooseHeaderProject(second, in: hosting, window: window, application: application)
            try expect(state.route == route && state.searchProject == second && state.libraryProject == source,
                       "The shared chooser refines Search from \(route) without changing the page or working project")
            let changed = try element(hosting, identifier: "workspace-project-picker")
            try expect(changed.accessibilityLabel() == "Project, " + second,
                       "\(route) immediately announces its changed Search scope")
            try expect(state.newTaskDraft.text == "Keep this authored task" && state.newTaskProject == first
                && state.newNoteText == "Keep this authored note" && state.newNoteProject == first
                && state.query == "Header context fixture" && Set(state.store.captures.map(\.id)) == capturedIDs,
                       "Project refinement from \(route) preserves authored drafts, their destinations, words and saved captures")
            if route == .detail {
                try expect(state.selectedCapture?.id == capture.id && state.selectedDraft === detailDraft,
                           "A detail-page Search refinement retains the open capture and exact draft instance")
            }
            if route == .newTask || route == .newNote {
                let destination = route == .newTask ? "Save task to " : "Save note to "
                let nodes = elements(in: hosting)
                let destinationNodes = route == .newNote
                    ? nodes.filter { $0.accessibilityIdentifier() == "new-note-destination" } : nodes
                let disclosed = destinationNodes.contains { $0.accessibilityLabel() == destination + first }
                var evidence = "not needed"
                if !disclosed {
                    let directory = ProcessInfo.processInfo.environment["DABIN_HEADER_QA_DIR"].map {
                        URL(fileURLWithPath: $0, isDirectory: true)
                    } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                        .appendingPathComponent("build/qa/header-failures", isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let image = directory.appendingPathComponent("preserved-destination-\(route).png")
                    try snapshot(hosting, at: image); evidence = image.path
                }
                let diagnostic = nodes.filter {
                    $0.accessibilityIdentifier() == "new-note-destination"
                        || $0.accessibilityLabel()?.contains(first) == true || $0.accessibilityValue()?.contains(first) == true
                }.map { "id=\($0.accessibilityIdentifier() ?? "nil"), role=\($0.accessibilityRole() ?? "nil"), value=\(String(reflecting: $0.accessibilityValue())), \($0.labelDiagnostic)" }
                try expect(disclosed,
                           "\(route) continues to disclose its preserved draft destination; expected=\(destination + first), nodes=\(diagnostic), image=\(evidence)")
            }
            for id in fixedIDs {
                let frame = try element(hosting, identifier: id).accessibilityFrame()
                guard let reference = baseline[id] else { continue }
                try expect(abs(frame.minX - reference.minX) <= 1 && abs(frame.minY - reference.minY) <= 1
                    && (abs(frame.width - reference.width) <= 1 || (theme.workspaceStyle == .bubble && id == "workspace-project-picker"))
                    && abs(frame.height - reference.height) <= 1,
                           "\(id) stays fixed through Search, \(route) and project refinement")
            }
        }
        state.performSearchCommand(); state.showSettings(); settle()
        try await chooseHeaderProject("Unfiled", in: hosting, window: window, application: application)
        try expect(state.searchUnfiledOnly && state.searchProject == nil && state.libraryProject == source
            && state.newTaskProject == first && state.newNoteProject == first,
                   "Unfiled refinement from Search Settings preserves both authored draft destinations")
        state.newTaskDraft.reset(); state.openNewTask(); settle()
        let unfiled = try element(hosting, identifier: "workspace-project-picker")
        try expect(state.newTaskDraft.destination != nil && state.newTaskProject == nil
            && unfiled.accessibilityLabel() == "Project, Unfiled",
                   "A fresh task from Search Settings matches the displayed Unfiled context")
        state.newTaskDraft.reset(); state.clearNewNoteDraft()
        state.openLibrary()
        try expect(state.navigateProject(originalProject, unfiledOnly: originalUnfiled),
                   "The isolated context fixture restores its original working project")
        state.openInbox(); settle()
        try verifyManagerFooterWalkthrough(in: hosting, state: state, initial: source, selected: second)
    }

    @MainActor private static func verifyManagerFooterWalkthrough(in hosting: NSView, state: AppState,
                                                                   initial: String, selected: String) throws {
        let origin = state.route
        state.presentProjectManagement(project: initial)
        settle()
        try press(hosting, identifier: "project-management-row-" + selected)
        let selectionID = "project-management-selected-name"
        func selectedProjectHeading() throws -> String? {
            let heading = try element(hosting, identifier: selectionID)
            // AppKit exposes the text of an AXStaticText element through AXValue.
            return heading.accessibilityValue() ?? heading.accessibilityLabel()
        }
        let selectionBefore = try selectedProjectHeading()
        try expect(selectionBefore == selected,
                   "The manager selects \(selected) from \(initial); heading=\(String(describing: selectionBefore))")
        try press(hosting, identifier: "footer-start-walkthrough")
        _ = try element(hosting, identifier: "dabin-tutorial-overlay")
        let nodes = elements(in: hosting)
        try expect(state.showingProjectManagement && state.isTutorialPresented && state.route == .search
                   && nodes.contains { $0.accessibilityLabel() == DaBinTutorialStep.findApproved.title
                                      || $0.accessibilityValue() == DaBinTutorialStep.findApproved.title }
                   && !nodes.contains { $0.accessibilityIdentifier() == "project-management-screen" },
                   "Opening the footer tour from Manage Projects shows its first chapter and hides the manager")
        try press(hosting, identifier: "tutorial-exit")
        try expect(state.showingProjectManagement && state.route == origin && !state.isTutorialPresented,
                   "Exiting the tour returns to the same inline manager")
        let selectionAfter = try selectedProjectHeading()
        try expect(selectionAfter == selected,
                   "The manager restores the selected row after the tour; heading=\(String(describing: selectionAfter))")
        try press(hosting, identifier: "project-management-done")
    }

    @MainActor private static func verifyWalkthroughExamples() throws {
        try expect(DaBinTutorialStep.appearance.message(for: .bubble).contains("side by side")
                   && !DaBinTutorialStep.appearance.message(for: .classic).contains("Bubble")
                   && DaBinTutorialStep.appearance.targetCandidates.contains(.settingsButton)
                   && DaBinTutorialStep.appearance.targetCandidates.contains(.expandWindow),
                   "The Appearance guide follows the header gear and expand button, with Bubble-specific instructions only in Bubble")
        let unsaved = WalkthroughExample(step: .capture, beat: .before)
        let saved = WalkthroughExample(step: .capture, beat: .result)
        let task = WalkthroughExample(step: .captureActions, beat: .result).proof
        let planned = WalkthroughExample(step: .today, beat: .before)
        let reminder = WalkthroughExample(step: .today, beat: .result)
        let search = WalkthroughExample(step: .search, beat: .result)
        let auto = WalkthroughExample(step: .automation, beat: .result)
        let imported = WalkthroughExample(step: .remarkable, beat: .result)
        try expect(!WalkthroughExample(step: .remarkable, beat: .action).captures.contains { $0.id == imported.notebook.id }
                   && imported.captures.filter { $0.id == imported.notebook.id }.count == 1
                   && imported.notebook.kind == .pdf && imported.notebook.sourceApplicationName == "reMarkable"
                   && imported.notebook.projectName == WalkthroughExample.projectName,
                   "The demonstration imports a single, project-filed notebook copy at the result beat")
        let shared = WalkthroughExample(step: .dragOut, beat: .result)
        try expect(!WalkthroughExample(step: .createProject, beat: .before).projectCreated
                   && WalkthroughExample(step: .createProject, beat: .result).projectOrder.first == WalkthroughExample.projectName,
                   "The sample project is created only when the Create project action finishes")
        try expect(!unsaved.captures.contains { $0.id == saved.proof.id }
                   && saved.captures.filter { $0.id == saved.proof.id }.count == 1,
                   "Dropping the file creates one receipt")
        try expect(auto.captures.contains { $0.id == auto.copiedFile.id && $0.kind == .pdf }
                   && auto.captures.contains { $0.id == auto.screenshot.id && $0.kind == .image }
                   && Set(shared.captures.map(\.id)) == Set(auto.captures.map(\.id)),
                   "Auto Capture adds a copied file and a screenshot; dragging out keeps the originals")
        try expect(task.isTask && task.id == saved.proof.id && task.kind == .image
                   && task.originalFilename == saved.proof.originalFilename && task.indexedText == saved.proof.indexedText
                   && task.title == saved.proof.title && task.projectName == saved.proof.projectName,
                   "Turning the caption into a task preserves the original image, title, text and project")
        try expect(planned.proof.reminderAt == nil && reminder.proof.reminderAt != nil
                   && reminder.todayTasks.contains { $0.id == task.id } && !reminder.proof.isCompleted,
                   "Setting a reminder keeps the approval task open")
        let filed = WalkthroughExample(step: .projects, beat: .result)
        try expect(WalkthroughExample(step: .projects, beat: .action).selectedIDs == [filed.paper.id]
                   && WalkthroughExample(step: .projects, beat: .before).paper.projectName == nil
                   && filed.paper.projectName == WalkthroughExample.projectName,
                   "The selected reference moves out of Unfiled into its project")
        let weekWithMedia = WalkthroughExample(step: .week, beat: .result)
        try expect(WalkthroughExample(step: .filter, beat: .result).searchResults.map(\.id) == [task.id]
                   && weekWithMedia.week.visibleCaptures.map(\.id) == [weekWithMedia.screenshot.id],
                   "The walkthrough finds the task in Search and the screenshot in the caption calendar")
        let proofDays = saved.week.days.filter { day in day.captures.contains { $0.id == saved.proof.id } }
        try expect(proofDays.map(\.id) == [saved.proof.captureDay], "The week shows the proof only on its capture date")
        try expect(search.voice.voiceMetadata?.transcript == WalkthroughExample.voiceQuote && search.query == "blue ink"
                   && Set(search.searchResults.map(\.id)) == [task.id, search.voice.id],
                   "The sample query finds both the original task and English transcript and excludes unrelated receipts")
    }

    @MainActor private static func waitForWalkthroughBeat(_ beat: WalkthroughBeat, step: DaBinTutorialStep,
                                                           in hosting: NSView) async throws {
        let expected = WalkthroughScene(step: step, beat: beat).accessibilityDescription
        let deadline = ContinuousClock.now + .seconds(5)
        var observed: String?
        repeat {
            let example = elements(in: hosting).first { $0.accessibilityIdentifier() == "tutorial-demo" }
            if example?.accessibilityRole() == "AXStaticText" { observed = example?.accessibilityValue() }
            if observed == expected { return }
            try await Task.sleep(for: .milliseconds(35))
        } while ContinuousClock.now < deadline
        try expect(false, "\(step) failed to demonstrate \(beat): expected \(expected), saw \(observed ?? "no example")")
    }

    @MainActor private static func verifyWalkthroughSettings(_ category: String, in hosting: NSView) throws {
        _ = try element(hosting, identifier: "settings-content-" + category)
        // Scrolling a chapter's action into view can unmount the offscreen category tabs.
        if let tab = elements(in: hosting).first(where: { $0.accessibilityIdentifier() == "settings-tab-" + category }) {
            try expect(tab.accessibilityValue() == "Selected", "The visible Settings tab selects \(category)")
        }
    }

    @MainActor private static func verifyWalkthroughWorkspace(_ step: DaBinTutorialStep, in hosting: NSView) throws {
        let example = WalkthroughExample(step: step, beat: .result)
        switch step {
        case .createProject:
            _ = try element(hosting, identifier: "walkthrough-project-row-" + WalkthroughExample.projectName)
        case .capture, .dragOut:
            _ = try element(hosting, identifier: "walkthrough-inbox-" + example.proof.id.uuidString)
            if step == .dragOut { _ = try element(hosting, identifier: "walkthrough-mail-draft") }
        case .captureActions:
            let proofID = "walkthrough-inbox-" + example.proof.id.uuidString
            try expect(example.proof.isTask && !elements(in: hosting).contains { $0.accessibilityIdentifier() == proofID },
                       "The walkthrough removes the proof from Captions after converting it")
        case .day, .week:
            _ = try element(hosting, identifier: "walkthrough-receipt-" + example.screenshot.id.uuidString)
        case .today:
            _ = try element(hosting, identifier: "walkthrough-receipt-" + example.proof.id.uuidString)
            _ = try element(hosting, identifier: "walkthrough-reminder")
        case .voice:
            _ = try element(hosting, identifier: "walkthrough-receipt-" + example.voice.id.uuidString)
        case .projects:
            _ = try element(hosting, identifier: "walkthrough-receipt-" + example.paper.id.uuidString)
            _ = try element(hosting, identifier: "walkthrough-project-note")
        case .search, .filter:
            let field = try element(hosting, identifier: "global-search")
            try expect(field.accessibilityValue() == "blue ink", "The shared search field shows the demonstrated query")
            let matches = elements(in: hosting).compactMap { $0.accessibilityIdentifier() }
                .filter { $0.hasPrefix("search-result-capture:") }
            let expected = example.searchResults.map { "search-result-capture:" + $0.id.uuidString }
            try expect(Set(matches) == Set(expected), "The workspace search lists the matching print and transcript")
        default: break
        }
    }

    @MainActor private static func verifyWalkthroughRecording(_ step: DaBinTutorialStep, beat: WalkthroughBeat,
                                                             in hosting: NSView) throws {
        let mode: RecordingIndicatorMode = step == .voice ? .audio : .autoCapture
        let symbol = beat == .action ? mode.symbol : "pause.fill"
        func hasIndicator(_ view: NSView) -> Bool {
            if let indicator = view as? AutoRecordIndicatorView, indicator.mode == mode,
               indicator.visibleSymbol == symbol, !indicator.isHiddenOrHasHiddenAncestor { return true }
            return view.subviews.contains(where: hasIndicator)
        }
        try expect(hasIndicator(hosting), "The compact walkthrough renders the native \(symbol) recording example")
    }

    @MainActor private static func verifyReducedMotionWalkthrough(in state: AppState, below window: NSWindow) async throws {
        let tutorial = DaBinTutorialController()
        tutorial.start(in: state)
        defer { tutorial.finish(in: state) }
        tutorial.exploreFeatures(in: state)
        tutorial.advance(in: state)
        let overlay = DaBinTutorialOverlay(tutorial: tutorial, state: state, anchors: [:], reduceMotion: true)
        let host = NSHostingView(rootView: overlay.frame(width: 400, height: 450))
        let fixture = NSPanel(contentRect: NSRect(origin: window.frame.origin, size: NSSize(width: 400, height: 450)),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        fixture.isReleasedWhenClosed = false
        fixture.contentView = host
        fixture.order(.below, relativeTo: window.windowNumber)
        defer { fixture.orderOut(nil); fixture.close() }
        try await waitForWalkthroughBeat(.result, step: .capture, in: host)
        for beat in [WalkthroughBeat.before, .action, .result] {
            try press(host, identifier: "tutorial-replay")
            try await waitForWalkthroughBeat(beat, step: .capture, in: host)
            if beat == .before {
                // Wait longer than the full normal animation to prove the user controls this example.
                try await Task.sleep(for: .milliseconds(2400))
                try await waitForWalkthroughBeat(.before, step: .capture, in: host)
            }
        }
        try expect(tutorial.step == .capture, "Manually stepping through the example preserves the current chapter")
    }

    @MainActor private static func elements(in view: NSView) -> [HeaderAccessibilityNode] {
        view.layoutSubtreeIfNeeded()
        var result: [HeaderAccessibilityNode] = []
        var visited = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 40, let object = candidate as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return }
            let node = HeaderAccessibilityNode(object: object)
            result.append(node)
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(view, depth: 0)
        for child in NSAccessibility.unignoredChildren(from: [view]) { visit(child, depth: 0) }
        return result
    }
    @MainActor private static func element(_ hosting: NSView, identifier: String) throws -> HeaderAccessibilityNode {
        var nodes = elements(in: hosting)
        for _ in 0..<5 {
            if let result = nodes.first(where: { $0.accessibilityIdentifier() == identifier }) { return result }
            settle(0.1)
            nodes = elements(in: hosting)
        }
        let inventory = nodes.map {
            "\(String(describing: type(of: $0.object))): \($0.accessibilityIdentifier() ?? "no identifier") / \($0.accessibilityLabel() ?? "no label")"
        }.joined(separator: "; ")
        throw NSError(domain: "HeaderInteractionTests", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Missing accessible control: \(identifier). Own-window accessibility inventory: \(inventory)"])
    }
    @MainActor private static func press(_ hosting: NSView, identifier: String) throws {
        let control = try element(hosting, identifier: identifier)
        try expect(control.accessibilityPerformPress(), "\(identifier) exposes a native press action")
        settle()
    }
    @MainActor private static func pressNewTask(_ hosting: NSView, state: AppState) async throws {
        try press(hosting, identifier: "timeline-action-add")
        var task: HeaderAccessibilityNode?
        let menuDeadline = Date().addingTimeInterval(2)
        repeat {
            // Native popover mounting and its real action use main-actor jobs.
            // Running a nested RunLoop alone does not yield this actor task.
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
            hosting.layoutSubtreeIfNeeded()
            task = NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
                .flatMap { elements(in: $0) }
                .first(where: { $0.accessibilityIdentifier() == "new-menu-task" })
        } while task == nil && Date() < menuDeadline
        guard let task else {
            throw NSError(domain: "HeaderInteractionTests", code: 41,
                userInfo: [NSLocalizedDescriptionKey: "Plus did not expose its New task menu entry"])
        }
        try expect(task.accessibilityPerformPress(), "New task in the Plus menu exposes native activation")
        let actionDeadline = Date().addingTimeInterval(2)
        repeat {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
            hosting.layoutSubtreeIfNeeded()
        } while state.route != .newTask && Date() < actionDeadline
        // Each original call site still asserts the real route, draft and
        // project behavior. No direct state mutation or substitute action.
    }
    /// Measure the physical switch itself, rather than SwiftUI's broad Toggle
    /// accessibility row, so a full-width label cannot hide a misplaced glyph.
    @MainActor private static func settingsSwitchFrame(in hosting: NSView, window: NSWindow,
                                                      identifier: String, context: String) throws -> NSRect {
        let identified = try element(hosting, identifier: identifier)
        var controls: [NSView] = []
        var visited = Set<ObjectIdentifier>()
        func visit(_ node: HeaderAccessibilityNode, depth: Int) {
            guard depth < 20, visited.insert(ObjectIdentifier(node.object)).inserted else { return }
            if let view = node.object as? NSView,
               view is NSSwitch || ["AXSwitch", "AXCheckBox"].contains(node.accessibilityRole() ?? "") {
                controls.append(view)
            }
            for child in node.children {
                if let object = child as? NSObject {
                    visit(HeaderAccessibilityNode(object: object), depth: depth + 1)
                }
            }
        }
        visit(identified, depth: 0)
        guard controls.count == 1, let control = controls.first else {
            throw NSError(domain: "HeaderInteractionTests", code: 24,
                userInfo: [NSLocalizedDescriptionKey: "\(identifier) must resolve exactly one real native switch for \(context); found \(controls.map { String(describing: type(of: $0)) })"])
        }
        try expect(control.window === window && control.isDescendant(of: hosting) && !control.isHiddenOrHasHiddenAncestor,
                   "\(identifier) remains mounted in the isolated fixture for \(context)")
        let frame = window.convertToScreen(control.convert(control.bounds, to: nil))
        try expect(frame.width >= 20 && frame.width <= 80 && frame.height >= 12 && frame.height <= 40,
                   "\(identifier) measures the compact native switch rather than its label row for \(context): \(NSStringFromRect(frame))")
        return frame
    }
    @MainActor private static func checkFontSizePicker(in hosting: NSView, theme: ThemeSettings,
                                                       zoom: WorkspaceZoomSettings, window: NSWindow) throws {
        let originalFrame = window.frame
        let originalZoom = zoom.factor
        let originalTitle = try element(hosting, identifier: "settings-title").accessibilityFrame()
        for size in [DaBinTextSize.extraLarge, .standard] {
            let title = "\(size.rawValue)%"
            guard let segment = elements(in: hosting).first(where: {
                $0.accessibilityLabel() == title && $0.accessibilityRole() == NSAccessibility.Role.radioButton.rawValue
            }) else {
                throw NSError(domain: "HeaderInteractionTests", code: 24,
                              userInfo: [NSLocalizedDescriptionKey: "Missing font size segment " + title])
            }
            // Some AppKit segmented cells return false after dispatching AXPress.
            // The updated preference and mounted title confirm the action.
            _ = segment.accessibilityPerformPress()
            settle()
            let heading = try element(hosting, identifier: "settings-title").accessibilityFrame()
            try expect(theme.textSize == size && (size == .extraLarge ? heading.height > originalTitle.height :
                                                      abs(heading.height - originalTitle.height) < 1),
                       "Changing the setting resizes the actual Settings title and can restore its original height")
            try expect(window.frame == originalFrame && zoom.factor == originalZoom,
                       "Changing font size leaves the window and workspace magnification alone")
        }
    }

    @MainActor private static func choose(_ title: String, in hosting: NSView, identifier: String) async throws {
        let target = try element(hosting, identifier: identifier)
        let control = target.object
        let popups = elements(in: hosting).compactMap { node in
            (node.object as? NSPopUpButton) ?? ((node.object as? NSCell)?.controlView as? NSPopUpButton)
        }
        let popup = (control as? NSPopUpButton) ?? ((control as? NSCell)?.controlView as? NSPopUpButton)
            ?? popups.first { $0.item(withTitle: title) != nil }
        if let popup, let item = popup.item(withTitle: title) {
            if let action = popup.action {
                popup.select(item)
                try expect(NSApplication.shared.sendAction(action, to: popup.target, from: popup),
                           "Date mode dispatches its real native selection action")
            } else {
                // Older SwiftUI native popups own their binding action on the
                // NSMenuItem instead of the NSPopUpButton.
                try expect(item.action != nil && popup.menu != nil, "Date mode exposes a native menu-item binding action")
                popup.menu?.performActionForItem(at: popup.index(of: item))
            }
        } else if target.accessibilityRole() == "AXButton" {
            try expect(target.accessibilityPerformPress(), "The Bubble choice opens from its named trigger")
            await Task.yield()
            try await Task.sleep(for: .milliseconds(160))
            guard let menu = elements(in: hosting).first(where: { $0.accessibilityIdentifier() == "bubble-action-menu" }),
                  let option = elements(in: hosting).first(where: { $0.accessibilityLabel() == title && $0.supportsAccessiblePress()
                    && menu.accessibilityFrame().contains(NSPoint(x: $0.accessibilityFrame().midX, y: $0.accessibilityFrame().midY)) }) else {
                throw NSError(domain: "HeaderInteractionTests", code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "Missing selectable Bubble row: " + title])
            }
            try expect(option.accessibilityPerformPress(), "The Bubble picker dispatches its real selection")
            await Task.yield()
            try await Task.sleep(for: .milliseconds(180))
        } else if target.accessibilityRole() == "AXPopUpButton", let window = hosting.window {
            let frame = target.accessibilityFrame()
            try expect(target.accessibilityEnabled() && target.supportsAccessiblePress()
                && frame.width > 0 && frame.height > 0 && window.frame.insetBy(dx: -1, dy: -1).contains(frame),
                "The virtual date picker exposes an enabled, visible native press target in its own popover")
            let tracking = HeaderPickerMenuTracking(window: window)
            let center = NotificationCenter.default
            let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated { tracking.began(menu) }
            }
            let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated { tracking.didEnd(menu) }
            }
            let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
                MainActor.assumeIsolated { tracking.cancel() }
            }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
            defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
            try expect(target.accessibilityPerformPress(), "The virtual date picker accepts its native accessibility press")
            for _ in 0..<60 where !tracking.menus.contains(where: {
                $0.item(withTitle: title) != nil && tracking.ended.contains(ObjectIdentifier($0))
            }) {
                await Task.yield()
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let menu = tracking.menus.first(where: { $0.item(withTitle: title) != nil }),
                  let item = menu.item(withTitle: title) else {
                throw NSError(domain: "HeaderInteractionTests", code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "The virtual date picker must materialize a real native menu containing \(title); observed menus=\(tracking.menus.map { $0.items.map(\.title) })"])
            }
            try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu))
                && item.isEnabled && !item.isHidden && item.action != nil,
                "The date picker finishes native menu tracking and exposes an enabled selection binding")
            menu.performActionForItem(at: menu.index(of: item))
            await Task.yield()
            try await Task.sleep(for: .milliseconds(50))
        } else {
            let inventory = elements(in: hosting).map {
                "\(type(of: $0.object)): identifier=\($0.accessibilityIdentifier() ?? ""), role=\($0.accessibilityRole() ?? ""), label=\($0.accessibilityLabel() ?? ""), value=\($0.accessibilityValue() ?? ""), enabled=\($0.accessibilityEnabled()), focused=\($0.accessibilityFocused()), press=\($0.supportsAccessiblePress()), frame=\(NSStringFromRect($0.accessibilityFrame()))"
            }
            throw NSError(domain: "HeaderInteractionTests", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Date mode must expose its real native popup and \(title) action. Node: \(type(of: control)); popups: \(popups.map { $0.itemTitles }); nodes: \(inventory)"])
        }
        settle()
    }
    @MainActor private static func key(_ application: NSApplication, window: NSWindow,
                                      code: UInt16, text: String, modifiers: NSEvent.ModifierFlags = []) {
        window.makeKey()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: text,
                                        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            application.sendEvent(event)
        }
        settle()
    }

    @MainActor private static func click(_ screenPoint: NSPoint, in window: NSWindow) throws {
        let point = window.convertPoint(fromScreen: screenPoint)
        try expect(window.contentView?.bounds.contains(point) == true,
                   "The synthetic record-button click stays inside its own fixture window")
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "HeaderInteractionTests", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "Could not create the own-window record-button click"])
        }
        // A native button may consume mouse-up while tracking mouse-down.
        // Keep both events in this process and target only this retained window.
        NSApplication.shared.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let remaining = NSApplication.shared.nextEvent(matching: .leftMouseUp, until: Date(),
                                                          inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber,
                       "The remaining record-button mouse-up belongs to this fixture")
            window.sendEvent(remaining)
        }
        settle()
    }

    @MainActor private static func verifyBubbleTitleDrag(_ hosting: NSView, in window: NSWindow,
                                                         state: AppState) throws {
        let initialRoute = state.route, frame = window.frame
        let startHandler = state.onBoardDragStarted, endHandler = state.onBoardDragEnded
        var starts = 0, ends = 0
        state.onBoardDragStarted = { _ in starts += 1 }
        state.onBoardDragEnded = { _ in ends += 1 }
        defer {
            state.onBoardDragStarted = startHandler; state.onBoardDragEnded = endHandler
            state.route = initialRoute; state.navigationWindowInteractionBlocked = false
            window.setFrame(frame, display: false)
        }
        state.showReminders()
        settle()
        let logo = try element(hosting, identifier: "board-logo")
        let logoFrame = logo.accessibilityFrame()
        let pressPoint = CGPoint(x: logoFrame.midX, y: logoFrame.midY)
        let start = window.convertPoint(fromScreen: pressPoint)
        guard let handle = hosting.hitTest(start) as? WindowDragHandleView, handle.onClick != nil else {
            throw NSError(domain: "HeaderInteractionTests", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "The visible Bubble logo must own its title drag target"])
        }
        func send(_ type: NSEvent.EventType, at screenPoint: CGPoint) {
            let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screenPoint),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            window.sendEvent(event)
        }
        send(.leftMouseDown, at: pressPoint)
        let slight = CGPoint(x: pressPoint.x + 1, y: pressPoint.y)
        send(.leftMouseDragged, at: slight)
        try expect(state.route == .reminders && starts == 0, "Holding the title neither opens Captions nor moves the window")
        send(.leftMouseUp, at: slight)
        try expect(state.route == .inbox && starts == 0 && ends == 0, "Releasing a title click opens Captions")
        state.showReminders(); settle()
        send(.leftMouseDown, at: pressPoint)
        let moved = CGPoint(x: pressPoint.x + 17, y: pressPoint.y - 11)
        send(.leftMouseDragged, at: moved)
        send(.leftMouseUp, at: moved)
        try expect(window.frame == frame.offsetBy(dx: 17, dy: -11) && starts == 1 && ends == 1
                   && state.route == .reminders, "Dragging the title moves the window and preserves its route")
        window.setFrame(frame, display: false)
        state.navigationWindowInteractionBlocked = true; settle()
        send(.leftMouseDown, at: pressPoint); send(.leftMouseUp, at: pressPoint)
        try expect(state.route == .reminders, "A blocked title click preserves its route")
        state.navigationWindowInteractionBlocked = false; settle()
        try press(hosting, identifier: "board-logo")
        try expect(state.route == .inbox && starts == 1 && ends == 1, "VoiceOver retains the logo's Captions action")
    }

    @MainActor private static func recordButtonInteractions(_ hosting: NSView, window: NSWindow,
                                                             state: AppState) throws {
        let settings = state.autoCapture.settings
        let captureIDs = Set(state.store.captures.map(\.id))
        try expect(!settings.isEnabled && !state.autoCapture.isRunning,
                   "Record-button interaction starts with capture disabled and its runtime stopped")
        state.openDaily(); settle()

        func indicators(in view: NSView) -> [AutoRecordIndicatorView] {
            if let indicator = view as? AutoRecordIndicatorView { return [indicator] }
            return view.subviews.flatMap { indicators(in: $0) }
        }
        for interaction in ["dot center", "target edge", "accessibility press"] {
            let buttons = elements(in: hosting).filter {
                $0.accessibilityIdentifier() == "timeline-auto-capture"
                    && $0.accessibilityRole() == NSAccessibility.Role.button.rawValue
            }
            try expect(buttons.count == 1,
                       "\(interaction): the record control exposes exactly one header accessibility button")
            let button = buttons[0]
            let frame = button.interactionFrame()
            try expect(abs(frame.width - 40) <= 1 && abs(frame.height - 34) <= 1,
                       "\(interaction): the record button retains its 40×34-point target")
            try expect(button.accessibilityLabel() == "Set up Auto Capture" && button.supportsAccessiblePress(),
                       "\(interaction): the record button retains its setup label and accessibility action")
            if interaction == "accessibility press" {
                try press(hosting, identifier: "timeline-auto-capture")
            } else {
                let nativeIndicators = indicators(in: hosting)
                try expect(nativeIndicators.count == 1 && nativeIndicators[0].window === window,
                           "\(interaction): the production native dot belongs to this fixture window")
                let indicator = nativeIndicators[0]
                let drawing = window.convertToScreen(indicator.convert(indicator.bounds, to: nil))
                let point = interaction == "dot center"
                    ? NSPoint(x: drawing.midX, y: drawing.midY)
                    : NSPoint(x: frame.minX + 2, y: frame.midY)
                try expect(frame.contains(point) && (interaction != "target edge" || !drawing.contains(point)),
                           "\(interaction): the click probes the intended dot or padded button region")
                try click(point, in: window)
            }
            try expect(state.route == .settings,
                       "\(interaction): activating the disabled record control opens Auto Capture setup")
            _ = try element(hosting, identifier: "settings-capture-clipboard")
            _ = try element(hosting, identifier: "settings-capture-screenshots")
            try expect(!settings.isEnabled && !settings.isClipboardEnabled && !settings.isScreenshotsEnabled
                        && !state.autoCapture.isRunning && Set(state.store.captures.map(\.id)) == captureIDs,
                       "\(interaction): opening setup starts no capture channel and preserves saved data")
            try press(hosting, identifier: "settings-back")
            try expect(state.route == .daily, "\(interaction): Settings Back restores the daily board")
        }
        // SwiftUI button keyboard focus follows macOS Keyboard navigation.
        // Do not change that user preference or substitute AXPress for Space.
        print("NOT TESTED: Record-button Space activation depends on macOS Keyboard navigation; this fixture leaves that preference unchanged.")
    }

    @MainActor private static func verifyFooterWalkthrough(_ hosting: NSView, state: AppState) throws {
        let service = state.autoCapture
        let settings = service.settings
        let project = state.libraryProject
        let captureIDs = state.store.captures.map(\.id)
        let linkID = "footer-start-walkthrough"

        func openAndExitWhileInactive() throws {
            let origin = state.route
            let weeklySearchWasPresented = state.weeklySearchActionsPresented
            let paused = settings.isPaused
            let enabled = settings.isEnabled
            let link = try element(hosting, identifier: linkID)
            try expect(link.accessibilityLabel()?.localizedCaseInsensitiveContains("walkthrough") == true
                       && link.supportsAccessiblePress(),
                       "The footer exposes a labeled, actionable walkthrough link")
            try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "auto-capture-status" },
                       "The inactive footer replaces the capture status text")
            try press(hosting, identifier: linkID)
            _ = try element(hosting, identifier: "dabin-tutorial-overlay")
            try expect(state.isTutorialPresented && state.route == DaBinTutorialStep.ordered[0].destination,
                       "The footer opens the existing walkthrough at its first chapter")
            try press(hosting, identifier: "tutorial-next")
            try press(hosting, identifier: "tutorial-exit")
            try expect(!state.isTutorialPresented && state.route == origin && state.libraryProject == project
                       && state.weeklySearchActionsPresented == weeklySearchWasPresented,
                       "Exiting the footer walkthrough restores its route, project and weekly search state")
            try expect(settings.isEnabled == enabled && settings.isPaused == paused && !service.isRunning
                       && state.store.captures.map(\.id) == captureIDs,
                       "The walkthrough preserves recording preferences and saved captures")
        }

        try expect(!settings.isEnabled, "The first footer check starts with Auto Capture off")
        try openAndExitWhileInactive()
        service.setClipboardEnabled(true)
        defer { service.setEnabled(false) }
        settle()
        let status = try element(hosting, identifier: "auto-capture-status")
        try expect(service.isClipboardRunning && status.accessibilityLabel() == "Auto Capture: Clipboard active",
                   "The active footer reports the running private clipboard monitor")
        service.pause()
        state.openWeekly()
        state.weeklySearchActionsPresented = true
        settle()
        try expect(settings.isEnabled && settings.isPaused, "The second footer check starts with Auto Capture paused")
        try openAndExitWhileInactive()
    }

    /// Preserve the actual user's Keyboard Navigation preference. When enabled,
    /// native Space must keep focus on the same logical button as selection and
    /// its conditional accessibility action change; AXPress alone misses this.
    @MainActor private static func checkTypeFilterKeyboardFocus(_ hosting: NSView, window: NSWindow,
                                                                state: AppState) async throws {
        let application = NSApplication.shared
        guard application.isFullKeyboardAccessEnabled else {
            print("NOT VERIFIED: Type-filter Space/focus retention requires the user's existing macOS Keyboard Navigation setting; this fixture leaves that preference unchanged.")
            return
        }
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await Task.yield(); try? await Task.sleep(for: .milliseconds(50)); settle(0.02)
        guard window.isKeyWindow else {
            print("NOT VERIFIED: macOS did not make the isolated header window key for the type-filter Space/focus check.")
            return
        }
        state.filter = .all; settle()
        let day = state.selectedDay, project = state.libraryProject, query = state.query
        let source = state.workspace.sourceApplication
        _ = window.makeFirstResponder(nil)
        for _ in 0..<48 {
            if try element(hosting, identifier: "capture-filter-text").accessibilityFocused() { break }
            key(application, window: window, code: UInt16(kVK_Tab), text: "\t")
            await Task.yield(); try? await Task.sleep(for: .milliseconds(10)); settle(0.01)
        }
        let initial = try element(hosting, identifier: "capture-filter-text")
        try expect(initial.accessibilityFocused(),
            "Native Tab reaches the Text type button when Keyboard Navigation is enabled; responder=\(String(describing: window.firstResponder))")
        for expected in [CaptureFilter.text, .all] {
            let timestamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: UInt16(kVK_Space)),
                  let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [],
                timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: UInt16(kVK_Space)) else {
                throw NSError(domain: "HeaderInteractionTests", code: 27)
            }
            // AppKit may track Space until key-up just as it tracks a click.
            // Queue that release before entering the real own-window handler.
            application.postEvent(up, atStart: true); window.sendEvent(down)
            if let remaining = application.nextEvent(matching: .keyUp, until: Date(), inMode: .default, dequeue: true) {
                try expect(remaining.windowNumber == window.windowNumber && remaining.keyCode == UInt16(kVK_Space),
                    "Type-filter key release stays in the isolated fixture")
                window.sendEvent(remaining)
            }
            await Task.yield(); try? await Task.sleep(for: .milliseconds(50)); settle(0.02)
            let current = try element(hosting, identifier: "capture-filter-text")
            try expect(state.filter == expected && current.accessibilityFocused(),
                "Native Space \(expected == .text ? "selects" : "clears") Text while keeping keyboard focus on its retained button")
        }
        try expect(state.selectedDay == day && state.libraryProject == project && state.query == query
            && state.workspace.sourceApplication == source && application.isFullKeyboardAccessEnabled,
            "Keyboard type clearing preserves the scope and user's Keyboard Navigation preference")
        _ = window.makeFirstResponder(nil)
    }

    @MainActor private static func snapshot(_ view: NSView, at url: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "HeaderInteractionTests", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot render the isolated Inbox fixture"])
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "HeaderInteractionTests", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot encode the isolated Inbox fixture"])
        }
        try data.write(to: url, options: .atomic)
    }

    @MainActor private static func verifyShortcutRecorder(_ application: NSApplication) async throws {
        let settings = QuickAccessSettings(defaults: nil, systemShortcuts: { [] })
        let window = DaBinPanel(contentRect: NSRect(x: 90, y: 90, width: 300, height: 100),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        // This fixture supplies its native key-view order explicitly; do not
        // let window activation recalculate it from the deliberately tiny layout.
        window.autorecalculatesKeyViewLoop = false
        let button = ShortcutRecorderButton(frame: NSRect(x: 15, y: 25, width: 180, height: 28))
        button.displayTitle = settings.binding(for: .fullScreen)!.label
        button.actionTitle = "Full screen"
        button.onCommit = { settings.setShortcut($0, for: .fullScreen) }
        button.onEditingChanged = { settings.isEditingShortcut = $0 }
        var invalidKeys = 0
        button.onInvalidKey = { invalidKeys += 1 }
        window.contentView!.addSubview(button)
        let previousField = NSTextField(frame: NSRect(x: 5, y: 65, width: 100, height: 20))
        let nextField = NSTextField(frame: NSRect(x: 160, y: 5, width: 100, height: 20))
        window.contentView!.addSubview(previousField)
        window.contentView!.addSubview(nextField)
        previousField.nextKeyView = button
        button.nextKeyView = nextField
        nextField.nextKeyView = previousField
        defer { button.cancelRecording(); window.orderOut(nil); window.close() }
        func activationDiagnostic() -> String {
            "active=\(application.isActive), key=\(window.isKeyWindow), main=\(window.isMainWindow), appKeyWindow=\(application.keyWindow?.windowNumber ?? -1), fixtureWindow=\(window.windowNumber), responder=\(String(describing: window.firstResponder)), buttonWindow=\(button.window?.windowNumber ?? -1), windowFrame=\(window.frame), buttonFrame=\(window.convertToScreen(button.convert(button.bounds, to: nil)))"
        }
        func keyLoopDiagnostic() -> String {
            "\(activationDiagnostic()), recording=\(button.isRecording), editingShortcut=\(settings.isEditingShortcut), previousEligible=\(button.previousValidKeyView === previousField), nextEligible=\(button.nextValidKeyView === nextField), actualPrevious=\(String(describing: button.previousValidKeyView)), actualNext=\(String(describing: button.nextValidKeyView)), previousCanBecomeKey=\(previousField.canBecomeKeyView), nextCanBecomeKey=\(nextField.canBecomeKeyView), previousEditor=\(String(describing: previousField.currentEditor())), nextEditor=\(String(describing: nextField.currentEditor()))"
        }
        func requireActivation(_ context: String) async throws {
            // Activation is asynchronous. Require the real native state before
            // sending one click; retries or direct beginRecording would hide a
            // locked-session or first-click activation failure.
            for _ in 0..<100 where !application.isActive || !window.isKeyWindow {
                await Task.yield()
                try await Task.sleep(for: .milliseconds(10))
                settle(0.01)
            }
            try expect(application.isActive && window.isKeyWindow,
                "\(context) requires an active application and real own-process key window; \(activationDiagnostic())")
        }
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await requireActivation("Shortcut recorder fixture")
        // AppKit builds its initial key loop when the window first becomes
        // key. Supply the fixture order after that initialization has finished.
        previousField.nextKeyView = button
        button.nextKeyView = nextField
        nextField.nextKeyView = previousField
        try expect(button.nextValidKeyView === nextField && button.previousValidKeyView === previousField,
                   "The native recorder fixture has the intended eligible next and previous input fields")
        func send(_ type: NSEvent.EventType, _ code: UInt16, _ text: String,
                  _ modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) async throws {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: repeatKey, keyCode: code)!
            // The native event queue runs NSEvent local monitors. Calling
            // sendEvent directly skips that stage and tests a different path.
            application.postEvent(event, atStart: false)
            await Task.yield()
            try await Task.sleep(for: .milliseconds(30))
            settle(0.01)
        }
        var recorderClicks = 0
        func clickRecorder() async throws {
            recorderClicks += 1
            window.makeKey()
            try await requireActivation("Recorder click \(recorderClicks)")
            let before = activationDiagnostic()
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            try click(NSPoint(x: rect.midX, y: rect.midY), in: window)
            try expect(button.isRecording && settings.isEditingShortcut && window.firstResponder === button,
                "Recorder click \(recorderClicks) starts focused capture; before={\(before)}; after={\(activationDiagnostic())}; recording=\(button.isRecording), editingShortcut=\(settings.isEditingShortcut)")
        }
        try await clickRecorder()
        try expect(button.isRecording && settings.isEditingShortcut,
                   "Clicking a shortcut focuses its recorder and suspends hotkeys")
        try await send(.keyDown, UInt16(kVK_ANSI_G), "g", [.control, .option])
        let saved = settings.binding(for: .fullScreen)
        try expect(saved?.keyCode == UInt32(kVK_ANSI_G) && settings.isEditingShortcut,
                   "Recording commits new keys while keeping hotkeys suspended until release")
        try await send(.keyDown, UInt16(kVK_ANSI_G), "g", [.control, .option], repeatKey: true)
        try await send(.keyUp, UInt16(kVK_ANSI_H), "h", [.control, .option])
        try expect(button.isRecording && settings.binding(for: .fullScreen) == saved,
                   "A repeated press and unrelated key release cannot finish the recorder")
        try await send(.keyUp, UInt16(kVK_ANSI_G), "g", [.control, .option])
        try expect(!button.isRecording && !settings.isEditingShortcut && button.title == saved?.label,
                   "Releasing the assigned key restores the shortcut and its displayed label")
        try await clickRecorder()
        try await send(.keyDown, UInt16(kVK_Escape), "\u{1b}")
        try expect(!button.isRecording && !settings.isEditingShortcut && settings.binding(for: .fullScreen) == saved,
                   "Escape cancels without changing the saved shortcut")
        try await clickRecorder()
        try await send(.keyDown, UInt16(kVK_ANSI_A), "a")
        try expect(settings.shortcutEditError != nil && button.isRecording && settings.binding(for: .fullScreen) == saved,
                   "A bare letter reports validation without capturing normal typing")
        window.makeFirstResponder(previousField)
        try expect(!button.isRecording && !settings.isEditingShortcut,
                   "Leaving keyboard focus always restores hotkey registration")
        try await clickRecorder()
        try await send(.keyDown, UInt16(kVK_Delete), "\u{7f}")
        try await send(.keyUp, UInt16(kVK_Delete), "\u{7f}")
        try expect(settings.binding(for: .fullScreen) == nil && !button.isRecording
                   && settings.binding(for: .recording) == .recordingDefault,
                   "Delete disables only the selected action and restores other hotkeys")
        try await clickRecorder()
        let forwardBefore = keyLoopDiagnostic()
        try await send(.keyDown, UInt16(kVK_Tab), "\u{09}")
        try expect(!settings.isEditingShortcut && nextField.currentEditor() != nil
                   && nextField.currentEditor() === window.firstResponder,
                   "Tab exits shortcut capture and moves forward to the next field; before={\(forwardBefore)}; after={\(keyLoopDiagnostic())}")
        try await clickRecorder()
        let backwardBefore = keyLoopDiagnostic()
        try await send(.keyDown, UInt16(kVK_Tab), "\u{09}", .shift)
        try expect(!settings.isEditingShortcut && previousField.currentEditor() != nil
                   && previousField.currentEditor() === window.firstResponder,
                   "Shift-Tab exits shortcut capture and moves backward to the previous field; before={\(backwardBefore)}; after={\(keyLoopDiagnostic())}")
        try await clickRecorder()
        // Transfer actual AppKit key ownership. Calling resignKey directly is
        // a lifecycle notification, and can leave NSApp.keyWindow pointing at a
        // window whose own isKeyWindow flag is already false.
        let helperSize = CGSize(width: 120, height: 60)
        let visible = window.screen?.visibleFrame ?? window.frame
        let helperRect = CGRect(x: min(max(visible.minX, window.frame.maxX + 12), visible.maxX - helperSize.width),
                                y: min(max(visible.minY, window.frame.minY), visible.maxY - helperSize.height),
                                width: helperSize.width, height: helperSize.height)
        let keyHelper = DaBinPanel(contentRect: helperRect,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        keyHelper.becomesKeyOnlyIfNeeded = false
        keyHelper.isReleasedWhenClosed = false
        keyHelper.sharingType = .none
        defer { keyHelper.orderOut(nil); keyHelper.close() }
        keyHelper.makeKeyAndOrderFront(nil)
        for _ in 0..<100 where !application.isActive || !keyHelper.isKeyWindow || window.isKeyWindow {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
            settle(0.01)
        }
        try expect(application.isActive && keyHelper.isKeyWindow && application.keyWindow === keyHelper && !window.isKeyWindow,
                   "The isolated helper takes real key ownership before recorder loss-of-key verification; helperKey=\(keyHelper.isKeyWindow), appKeyWindow=\(application.keyWindow?.windowNumber ?? -1), helperWindow=\(keyHelper.windowNumber), recorder={\(activationDiagnostic())}")
        try expect(!button.isRecording && !settings.isEditingShortcut,
                   "Losing the key window always ends capture and restores hotkeys")
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await requireActivation("Recorder return after real key transfer")
        try expect(application.keyWindow === window && !keyHelper.isKeyWindow,
                   "The recorder fixture regains actual key ownership before its next single click")
        try await clickRecorder()
        button.removeFromSuperview()
        try expect(!button.isRecording && !settings.isEditingShortcut,
                   "Dismantling the recorder cannot leave global shortcuts suspended")
    }

    @MainActor private static func runTests(application: NSApplication) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinHeaderInteractions-\(UUID().uuidString)")
        let suite = "DaBinHeaderInteractions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        #if !DABIN_BUBBLE_QA
        // This fixture exercises the Classic header contract. Orbit's compact
        // header has its own native control and alignment interaction suite.
        defaults.set(WorkspaceStyle.classic.rawValue, forKey: ThemeSettings.workspaceStyleKey)
        #endif
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let now = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let current = try store.capture(text: "Today header fixture", at: now)[0]
        let older = try store.capture(text: "Earlier global search fixture", at: yesterday)[0]
        let settings = AutoCaptureSettings(defaults: defaults)
        let capturePasteboard = NSPasteboard(name: .init(suite + ".AutoCapture"))
        defer { capturePasteboard.releaseGlobally() }
        let autoCapture = AutoCaptureService(settings: settings, input: InputService(store: store),
                                             pasteboardProvider: { capturePasteboard },
                                             sourceApplicationProvider: { nil })
        defer { autoCapture.shutdown() }
        let previews = PreviewService(store: store, defaults: defaults)
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: HeaderReminderClient()),
                             autoCapture: autoCapture)
        var expansions = 0
        state.onToggleExpandedWindow = { expansions += 1 }
        var dismissals = 0
        state.onDismiss = { dismissals += 1 }
        let exportPasteboard = NSPasteboard(name: .init(suite + ".SettingsExports"))
        exportPasteboard.clearContents()
        defer { exportPasteboard.releaseGlobally() }
        var copiedExports: [String] = []
        var savedExports: [(Data, URL)] = []
        var selectedExportPeriods: [TimelineExportPeriod] = []
        let exportController = DayExportActionController(pasteboardWriter: { text in
            copiedExports.append(text)
            exportPasteboard.clearContents()
            return exportPasteboard.setString(text, forType: .string)
        }, destinationChooser: { period, filename in
            selectedExportPeriods.append(period)
            return .selected(root.appendingPathComponent(filename))
        }, fileWriter: { data, destination in
            // Capture the write request without touching any archive record or
            // starting a native file chooser in this interaction fixture.
            savedExports.append((data, destination))
        })
        defer { exportController.dismiss() }
        let size = NSSize(width: 380, height: 560)
        let theme = ThemeSettings(defaults: defaults)
        let hosting = DailyCaptureHostingView(state: state, theme: theme, dayExportController: exportController)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = DaBinPanel(contentRect: NSRect(x: 80, y: 80, width: size.width, height: size.height),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        // Match CornerController's explicit native appearance propagation.
        let appearance = NSAppearance(named: theme.darkModeEnabled ? .darkAqua : .aqua)
        window.appearance = appearance
        hosting.appearance = appearance
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let previousMenu = application.mainMenu
        let commandMenu = ApplicationMenu(openDaily: { state.openDaily() }, openSearch: { state.performSearchCommand() },
                                           focusRobot: {}, showSettings: { state.showSettings() })
        commandMenu.install()
        defer {
            commandMenu.uninstall(); application.mainMenu = previousMenu
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        settle(0.3)

        // SwiftUI creates its virtual accessibility nodes lazily when an
        // accessibility client first requests this process's window hierarchy.
        // Keep the main actor available to service that request, then inspect
        // only our retained hosting view. This uses the public AX API and does
        // not request access to other applications or change system settings.
        let accessibilityActivation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibilityActivation == .success,
                   "Own-process accessibility activation succeeds (AX error \(accessibilityActivation.rawValue))")
        settle()

        if theme.workspaceStyle == .bubble { try verifyBubbleTitleDrag(hosting, in: window, state: state) }
        try await verifyShortcutRecorder(application)
        window.makeKeyAndOrderFront(nil)
        settle()

        for id in ["board-logo", "primary-inbox", "primary-today", "primary-workspace", "timeline-mode-daily", "timeline-mode-weekly", "global-search", "timeline-action-add", "board-more", "board-settings", "timeline-auto-capture", "window-expand", "window-close", "footer-start-walkthrough"] {
            let control = try element(hosting, identifier: id)
            let frame = control.accessibilityFrame()
            try expect(frame.width > 0 && frame.height > 0, "\(id) has an accessible visible target")
            try expect(frame.minX >= window.frame.minX - 1 && frame.maxX <= window.frame.maxX + 1,
                       "\(id) fits the compact 380-point window")
        }
        _ = try element(hosting, identifier: "caption-select-" + current.id.uuidString)
        let inboxElements = elements(in: hosting)
        try expect(!inboxElements.contains { $0.accessibilityIdentifier() == "inbox-organize" },
                   "The Inbox header omits the organize action")
        try expect(!inboxElements.contains { node in
            [node.accessibilityLabel(), node.accessibilityValue()].contains("2 to organize")
        }, "The populated Captions feed omits the organize count")
        // Measure the actual visible control envelope at three window sizes. A
        // flexible drag handle previously absorbed hundreds of vertical points
        // before the feed; checking only intrinsic view sizes missed that bug.
        // The shared toolbar, Search and main tabs remain mounted and in the
        // same positions. Only the options beneath those three rows change.
        let toolbarIDs = ["board-logo", "timeline-auto-capture", "workspace-project-picker", "timeline-action-add",
                          "board-more", "window-expand", "window-close"]
        let menuIDs: Set<String> = ["board-more"]
        let primaryIDs = ["primary-workspace", "primary-today", "primary-inbox"]
        let fixedIDs = toolbarIDs + ["board-back", "board-forward", "global-search", "board-settings"] + primaryIDs
        let originalProject = state.libraryProject
        let longHeaderProject = "Fictional International Creative Studio — Brand campaign, production and approvals"
        for layoutSize in [NSSize(width: 380, height: 430), NSSize(width: 400, height: 600), size,
                           NSSize(width: 760, height: 760)] {
            hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
            window.setContentSize(layoutSize)
            hosting.frame = NSRect(origin: .zero, size: layoutSize)
            settle()
            var referenceFrames: [String: NSRect] = [:]
            for project in [nil, "Fictional Studio", longHeaderProject] as [String?] {
                state.libraryProject = project
                for route in [BoardRoute.inbox, .daily, .weekly, .reminders, .library, .search, .settings, .newTask] {
                    state.route = route
                    settle()
                    let toolbarFrames = try toolbarIDs.map { try element(hosting, identifier: $0).accessibilityFrame() }
                    let navigationFrames = try primaryIDs.map { try element(hosting, identifier: $0).accessibilityFrame() }
                    let search = try element(hosting, identifier: "global-search")
                    let settingsFrame = try element(hosting, identifier: "board-settings").accessibilityFrame()
                    let headerFrames = toolbarFrames + navigationFrames + [search.accessibilityFrame(), settingsFrame]
                    let envelope = headerFrames.reduce(NSRect.null) { $0.union($1) }
                    let context = "\(route), \(project ?? "All projects") at \(Int(layoutSize.width))×\(Int(layoutSize.height))"
                    let searchRowHeight = search.accessibilityFrame().height + 14 + 4
                    try expect(envelope.height - searchRowHeight <= 74,
                               "The three shared header rows retain their compact height for \(context)")
                    try expect(headerFrames.allSatisfy { window.frame.insetBy(dx: -1, dy: -1).contains($0) },
                               "All header controls fit the real viewport for \(context)")
                    let iconFrames = zip(toolbarIDs, toolbarFrames).filter { !menuIDs.contains($0.0) }.map(\.1) + [settingsFrame]
                    try expect(iconFrames.allSatisfy { $0.width >= 28 && $0.height >= 28 },
                               "Compaction preserves visible button targets for \(context)")
                    for id in menuIDs {
                        let menu = try element(hosting, identifier: id)
                        let frame = menu.interactionFrame()
                        try expect(frame.width > 0 && frame.height > 0 && menu.supportsAccessiblePress(),
                                   "\(id) retains its native accessible menu action for \(context)")
                    }
                    try expect(toolbarFrames.allSatisfy { abs($0.midY - toolbarFrames[0].midY) < 2 },
                               "The toolbar remains one aligned row for \(context)")
                    try expect(abs(settingsFrame.midY - search.accessibilityFrame().midY) <= 2
                               && settingsFrame.minX >= search.accessibilityFrame().maxX,
                               "Settings follows Search on the second row for \(context)")
                    try expect(navigationFrames.allSatisfy { abs($0.midY - navigationFrames[0].midY) < 1 },
                               "The main tabs remain one aligned row for \(context)")
                    try expect(zip(toolbarFrames, toolbarFrames.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
                               "The requested toolbar order remains visible without overlap for \(context)")
                    try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "board-search"
                        || $0.accessibilityIdentifier() == "today-project-picker" },
                               "Global Search and project choice have no duplicate tab-specific entry for \(context)")
                    let logo = try element(hosting, identifier: "board-logo")
                    try expect(logo.accessibilityLabel() == "Go to Captions" && logo.supportsAccessiblePress(),
                               "The logo keeps its existing navigation action for \(context)")
                    let picker = try element(hosting, identifier: "workspace-project-picker")
                    let expectedProject = state.usesSearchProjectContext
                        ? state.searchProject ?? (state.searchUnfiledOnly ? "Unfiled" : "All projects")
                        : project ?? "All projects"
                    try expect(picker.accessibilityLabel()?.contains(expectedProject) == true,
                               "Truncation retains the full active project name for assistive technology for \(context)")
                    let exportMenu = try element(hosting, identifier: "board-more")
                    try expect(exportMenu.accessibilityLabel() == "Handoff and manage",
                               "The download-tray menu has its exact descriptive accessible name; actual=\(String(reflecting: exportMenu.accessibilityLabel())), \(exportMenu.labelDiagnostic)")
                    for id in fixedIDs {
                        let frame = try element(hosting, identifier: id).accessibilityFrame()
                        if let baseline = referenceFrames[id] {
                            try expect(abs(frame.minX - baseline.minX) <= 1 && abs(frame.minY - baseline.minY) <= 1
                                && abs(frame.width - baseline.width) <= 1
                                && abs(frame.height - baseline.height) <= 1,
                                       "\(id) does not jump when tab or project changes: \(context); baseline=\(baseline), actual=\(frame), window=\(window.frame), hostFrame=\(hosting.frame), hostBounds=\(hosting.bounds)")
                        } else { referenceFrames[id] = frame }
                    }
                }
            }
            if layoutSize == BoardResizeGeometry.minimumContentSize {
                state.route = .inbox; state.libraryProject = longHeaderProject
                state.newTaskDraft.reset(); settle()
                let emptyFrames = try Dictionary(uniqueKeysWithValues: fixedIDs.map {
                    ($0, try element(hosting, identifier: $0).accessibilityFrame())
                })
                let removedComposerIDs: Set<String> = ["inbox-quick-text", "inbox-quick-save", "inbox-quick-destination"]
                try expect(!elements(in: hosting).contains { removedComposerIDs.contains($0.accessibilityIdentifier() ?? "") },
                    "Captions has no removed idea/task input or destination row at the supported minimum")
                try await pressNewTask(hosting, state: state)
                settle()
                try expect(state.route == .newTask, "The permanent Plus opens the retained task editor at 380×430")
                guard let editor = elements(in: hosting).compactMap({ $0.object as? NSTextView })
                    .first(where: { $0.isEditable && !$0.isFieldEditor && $0.window === window }) else {
                    throw NSError(domain: "HeaderInteractionTests", code: 29,
                        userInfo: [NSLocalizedDescriptionKey: "The retained task screen needs its native text editor"])
                }
                try expect(window.makeFirstResponder(editor), "The compact task editor accepts native text input")
                let authored = "Fictional first line\nFictional second line\nFictional third line"
                editor.insertText(authored, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                settle()
                try expect(state.newTaskDraft.text == authored && state.newTaskProject == longHeaderProject,
                    "Three native authored lines retain their selected project in the task draft")
                try press(hosting, identifier: "board-logo")
                settle()
                try expect(state.route == .inbox && state.newTaskDraft.text == authored,
                    "Returning to Captions preserves the unfinished task without reinstating its removed inline input")
                for id in fixedIDs {
                    let frame = try element(hosting, identifier: id).accessibilityFrame()
                    guard let baseline = emptyFrames[id] else {
                        throw NSError(domain: "HeaderInteractionTests", code: 30,
                                      userInfo: [NSLocalizedDescriptionKey: "Missing minimum-size header baseline for \(id)"])
                    }
                    try expect(abs(frame.minX - baseline.minX) <= 1 && abs(frame.minY - baseline.minY) <= 1
                        && abs(frame.width - baseline.width) <= 1 && abs(frame.height - baseline.height) <= 1,
                        "A retained task draft keeps \(id) fixed at the supported minimum; baseline=\(baseline), actual=\(frame), host=\(hosting.bounds)")
                }
                let footer = try element(hosting, identifier: "footer-start-walkthrough").accessibilityFrame()
                let tabs = try primaryIDs.map { try element(hosting, identifier: $0).accessibilityFrame() }
                try expect(window.frame.contains(footer) && footer.maxY <= (tabs.map(\.minY).min() ?? 0) + 1,
                    "The Captions walkthrough link remains below the fixed header and wholly visible without the removed input")
                try expect(!elements(in: hosting).contains { removedComposerIDs.contains($0.accessibilityIdentifier() ?? "") },
                    "An unfinished task never restores the removed Captions composer")
                try await pressNewTask(hosting, state: state)
                settle()
                try expect(state.route == .newTask && state.newTaskDraft.text == authored
                    && state.newTaskProject == longHeaderProject,
                    "Plus reopens the complete authored task and its original destination")
                let reopened = elements(in: hosting).compactMap { $0.object as? NSTextView }
                    .first { $0.isEditable && !$0.isFieldEditor && $0.window === window }
                try expect(reopened?.string == authored, "The reopened native editor displays every authored line")
                state.newTaskDraft.reset(); state.openInbox(); settle()
            }
        }
        state.libraryProject = originalProject
        // Full Board fixtures use BoardResizeGeometry's real 380-point
        // content minimum (400 points including the robot frame).
        for layoutSize in [BoardResizeGeometry.minimumContentSize, NSSize(width: 400, height: 430), size,
                           NSSize(width: 760, height: 760)] {
            window.setContentSize(layoutSize)
            hosting.frame = NSRect(origin: .zero, size: layoutSize)
            for route in [BoardRoute.inbox, .daily, .weekly] {
                if route == .inbox { state.openInbox() }
                else if route == .daily { state.openDaily() }
                else { state.openWeekly() }
                settle()
                try verifyPersistentTimelineSearch(in: hosting, window: window, state: state,
                    context: "\(route) at \(Int(layoutSize.width))×\(Int(layoutSize.height))")
                try expect(state.route == route,
                           "Measuring the permanent field leaves the \(route) timeline open without initiating a search")
            }
        }
        state.openInbox()
        hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
        window.setContentSize(size); hosting.frame = NSRect(origin: .zero, size: size); settle()
        try expect(state.route == .inbox, "Initial route is the capture Inbox")
        let evidence = ProcessInfo.processInfo.environment["DABIN_HEADER_QA_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/qa/inbox-calendar", isDirectory: true)
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        // Every navigation logo uses the exact Captions route without resetting
        // the selected date, query, project, type or recoverable note draft.
        state.selectedDay = yesterday
        state.filter = .text
        state.query = "Fictional preserved query"
        state.newNoteText = "Fictional preserved logo draft"
        let retainedProject = state.libraryProject
        for route in [BoardRoute.inbox, .daily, .weekly, .library, .reminders, .search, .settings, .trash, .newNote, .newTask, .detail] {
            state.route = route; settle()
            try press(hosting, identifier: "board-logo")
            try expect(state.route == .inbox && state.selectedDay == yesterday && state.filter == .text
                && state.query == "Fictional preserved query" && state.libraryProject == retainedProject
                && state.newNoteText == "Fictional preserved logo draft",
                "Logo from \(route) returns to Captions and preserves the saved scope and draft")
        }
        state.route = .daily
        state.navigationWindowInteractionBlocked = true; settle()
        let blockedLogo = try element(hosting, identifier: "board-logo")
        try expect(!blockedLogo.accessibilityEnabled(), "The logo obeys the existing navigation guard")
        _ = blockedLogo.accessibilityPerformPress(); settle()
        try expect(state.route == .daily, "A blocked logo cannot force navigation or discard edits")
        state.navigationWindowInteractionBlocked = false
        state.query = ""; state.clearNewNoteDraft(); state.openInbox(); settle()
        let inboxNavigationIDs = ["timeline-mode-daily", "timeline-mode-weekly"]
        state.selectedDay = yesterday
        state.filter = .text
        state.newNoteText = "Unfinished Inbox calendar fixture"
        for target in [BoardRoute.inbox, .weekly, .daily] {
            if target == .weekly { try press(hosting, identifier: "timeline-mode-weekly") }
            if target == .daily { try press(hosting, identifier: "timeline-mode-daily") }
            try expect(state.route == target && state.selectedDay == yesterday && state.filter == .text
                       && state.newNoteText == "Unfinished Inbox calendar fixture",
                       "Inbox \(target) navigation preserves the selected date, filter and retained note draft")
            try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "inbox-organize" },
                       "Removed To organize label and action are absent on \(target)")
            try snapshot(hosting, at: evidence.appendingPathComponent("inbox-\(target)-380.png"))
            let controls = try inboxNavigationIDs.map { try element(hosting, identifier: $0) }
            let controlFrames = controls.map { $0.accessibilityFrame() }
            let frames = controlFrames.sorted { $0.minX < $1.minX }
            let frameDiagnostic = zip(inboxNavigationIDs, controls).map {
                "\($0.0): AX=\(NSStringFromRect($0.1.accessibilityFrame())), interaction=\(NSStringFromRect($0.1.interactionFrame()))"
            }.joined(separator: "; ") + "; window=\(NSStringFromRect(window.frame)); screens=\(NSScreen.screens.map { NSStringFromRect($0.frame) })"
            try expect(controls.allSatisfy { $0.supportsAccessiblePress() },
                       "Day and Week remain directly actionable on \(target)")
            try expect(controlFrames.allSatisfy { $0.width >= 28 && $0.height >= 28 }
                && frames.allSatisfy { $0.minX >= window.frame.minX - 1 && $0.maxX <= window.frame.maxX + 1
                && $0.minY >= window.frame.minY - 1 && $0.maxY <= window.frame.maxY + 1 },
                       "Inbox subnavigation fits the compact 380-point \(target) view. \(frameDiagnostic)")
            try expect(frames.allSatisfy { abs($0.midY - frames[0].midY) < 1 }
                && zip(frames, frames.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
                       "Inbox subnavigation shares one row without overlapping on \(target)")
            try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "primary-activity" },
                       "Day and Week belong to Inbox without a separate Activity tab")
            let dayLabel = try element(hosting, identifier: "timeline-mode-daily").accessibilityLabel()
            let weekLabel = try element(hosting, identifier: "timeline-mode-weekly").accessibilityLabel()
            try expect(dayLabel == "Daily view" && weekLabel == "Weekly view",
                       "The labeled Day and Week controls retain their accessible names")
            if target == .weekly {
                let expected = (-6...0).map {
                    CaptureCalendar.dayString(Calendar.current.date(byAdding: .day, value: $0, to: yesterday)!)
                }
                try expect(state.weeklyDays.map { CaptureCalendar.dayString($0) } == expected,
                           "Week opened directly from Inbox covers the seven dates ending on the selected day")
            }
        }
        try press(hosting, identifier: "primary-inbox")
        try expect(state.route == .inbox && state.selectedDay == yesterday && state.filter == .text
                   && state.newNoteText == "Unfinished Inbox calendar fixture",
                   "The existing Captions tab returns to Inbox without discarding calendar context, filter or the draft")
        state.clearNewNoteDraft()
        try press(hosting, identifier: "timeline-mode-daily")
        try expect(state.route == .daily, "Inbox Day opens the daily calendar directly")
        var filterFrames: [NSRect] = []
        for filter in CaptureFilter.selectableTypes where filter != .tasks {
            let icon = try element(hosting, identifier: "capture-filter-\(filter.rawValue)")
            let frame = icon.accessibilityFrame()
            filterFrames.append(frame)
            try expect(frame.width >= 30 && frame.height >= 30, "Icon filter has a usable hit target")
            try expect(!(icon.accessibilityLabel() ?? "").isEmpty, "Icon filter retains an accessible label")
        }
        try expect(filterFrames.allSatisfy { abs($0.midY - filterFrames[0].midY) < 1 }, "All filter icons align on one row")
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "capture-filter-tasks" },
                   "The caption type controls exclude the Tasks filter")
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "capture-filter-all" },
                   "Unfiltered captions have no redundant All type chip")
        state.filter = .all; settle()
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "capture-filter-clear" },
                   "The clear type control is absent without an active type")
        try press(hosting, identifier: "capture-filter-text")
        try expect(state.filter == .text, "Text icon filters copied text")
        let selectedTextFilter = try element(hosting, identifier: "capture-filter-text")
        try expect(selectedTextFilter.accessibilityValue() == "Selected",
                   "The selected type exposes its state to assistive technology")
        try press(hosting, identifier: "capture-filter-text")
        try expect(state.filter == .all, "Activating the selected type again clears only its type filter")
        try press(hosting, identifier: "capture-filter-text")
        try press(hosting, identifier: "capture-filter-clear")
        try expect(state.filter == .all && state.selectedDay == yesterday,
                   "The explicit native Clear type filter action retains the calendar date")
        try await checkTypeFilterKeyboardFocus(hosting, window: window, state: state)
        try verifyFooterWalkthrough(hosting, state: state)
        try recordButtonInteractions(hosting, window: window, state: state)
        try press(hosting, identifier: "window-expand")
        try expect(expansions == 1 && dismissals == 0, "Expand remains independent of Close")
        try press(hosting, identifier: "board-settings")
        try expect(state.route == .settings && state.settingsCategory == .aiTools,
                   "Gear opens AI Tools even after a previous visit to Record setup")
        _ = try element(hosting, identifier: "settings-content-aiTools")
        try press(hosting, identifier: "settings-tab-privacy")
        _ = try element(hosting, identifier: "settings-content-privacy")
        try press(hosting, identifier: "board-settings")
        _ = try element(hosting, identifier: "settings-content-aiTools")
        let settingsToolbarFrames = try toolbarIDs.map { try element(hosting, identifier: $0).accessibilityFrame() }
        try expect(settingsToolbarFrames.reduce(NSRect.null) { $0.union($1) }.height <= 40,
                   "Settings retains the compact existing global toolbar as one aligned row")
        let settingsBack = try element(hosting, identifier: "settings-back")
        try expect(settingsBack.accessibilityFrame().width >= 28 && settingsBack.accessibilityFrame().height >= 28,
                   "The dedicated Settings Back button retains a usable native target")
        for id in ["board-back", "board-more", "global-search"] + primaryIDs {
            let shared = try element(hosting, identifier: id)
            try expect(shared.accessibilityFrame().width > 0,
                       "Settings retains the shared \(id) control above its own options")
        }

        let settingsCategories = SettingsCategory.allCases.map(\.rawValue)
        let settingsEncoder = JSONEncoder(); settingsEncoder.outputFormatting = [.sortedKeys]
        let settingsSnapshotsBefore = try Dictionary(uniqueKeysWithValues: store.captures.map {
            ($0.id, try settingsEncoder.encode(CaptureSnapshot($0)))
        })
        let originalDarkMode = theme.darkModeEnabled
        for dark in [false, true] {
            theme.setDarkMode(dark)
            let mode = dark ? "dark" : "light"
            let nativeAppearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.appearance = nativeAppearance; hosting.appearance = nativeAppearance
            // Settings is mounted inside the full Board, whose minimum
            // content width is defined by BoardResizeGeometry (380 points).
            for settingsSize in [NSSize(width: BoardResizeGeometry.minimumContentSize.width, height: 560),
                                 NSSize(width: 400, height: 560), NSSize(width: 600, height: 650), NSSize(width: 760, height: 760)] {
                hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
                window.setContentSize(settingsSize); hosting.frame = NSRect(origin: .zero, size: settingsSize)
                settle()
                for category in settingsCategories {
                    try press(hosting, identifier: "settings-tab-" + category)
                    let nodes = elements(in: hosting)
                    let identifiers = Set(nodes.compactMap { $0.accessibilityIdentifier() })
                    let context = "\(category), \(mode), \(Int(settingsSize.width))pt"
                    try snapshot(hosting, at: evidence.appendingPathComponent("settings-\(category)-\(mode)-\(Int(settingsSize.width)).png"))
                    for candidate in settingsCategories {
                        let tab = try element(hosting, identifier: "settings-tab-" + candidate)
                        try expect(tab.accessibilityRole() == "AXButton" && tab.supportsAccessiblePress()
                            && tab.accessibilityLabel() == SettingsCategory(rawValue: candidate)?.title
                            && tab.accessibilityValue() == (candidate == category ? "Selected" : "Not selected"),
                                   "Each native Settings category exposes its real selected state for \(context)")
                        try expect(identifiers.contains("settings-content-" + candidate) == (candidate == category),
                                   "Only the chosen Settings category body is mounted for \(context)")
                        let frame = tab.interactionFrame()
                        try expect(frame.width >= 32 && frame.height >= 32
                            && window.frame.insetBy(dx: -1, dy: -1).contains(frame),
                                   "Each Settings category button remains visible and usable for \(context)")
                    }
                    let tabs = try settingsCategories.map { try element(hosting, identifier: "settings-tab-" + $0).interactionFrame() }
                    for left in tabs.indices {
                        for right in tabs.indices where right > left {
                            try expect(!tabs[left].insetBy(dx: 0.5, dy: 0.5).intersects(tabs[right].insetBy(dx: 0.5, dy: 0.5)),
                                       "Settings category targets never overlap for \(context)")
                        }
                    }
                    let title = try element(hosting, identifier: "settings-title")
                    let back = try element(hosting, identifier: "settings-back")
                    try expect(title.accessibilityLabel() == "Settings" && title.accessibilityFrame().width > 0
                        && abs(title.accessibilityFrame().midY - back.interactionFrame().midY) <= 3
                        && title.accessibilityFrame().maxX <= back.interactionFrame().minX + 1,
                               "Settings title and its own Back control align without overlap for \(context)")
                    // Measure against the actual hosting viewport, not the category's
                    // proposed width: an oversized native picker can enlarge the whole
                    // scroll document and push its header outside a narrow window.
                    let viewport = window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
                    for (label, frame) in [("title", title.accessibilityFrame()), ("Back", back.interactionFrame())] {
                        try expect(frame.width > 0 && frame.height > 0
                            && viewport.insetBy(dx: -1, dy: -1).contains(frame)
                            && frame.minX - viewport.minX >= 8 && viewport.maxX - frame.maxX >= 8,
                                   "Settings \(label) remains visible with horizontal breathing room for \(context): frame=\(NSStringFromRect(frame)), viewport=\(NSStringFromRect(viewport))")
                    }
                    let contentFrame = try element(hosting, identifier: "settings-content-" + category).accessibilityFrame()
                    try expect(contentFrame.width > 0 && contentFrame.height > 0
                        && contentFrame.minX - viewport.minX >= 8 && viewport.maxX - contentFrame.maxX >= 8,
                               "The mounted \(category) category fits the horizontal viewport with padding for \(context): content=\(NSStringFromRect(contentFrame)), viewport=\(NSStringFromRect(viewport))")
                    try expect(["board-more", "board-back", "global-search", "primary-inbox"].allSatisfy { identifiers.contains($0) },
                               "Changing Settings categories retains the shared toolbar, search and navigation")
                    try expect(identifiers.contains("settings-capture-clipboard") == (category == "capture")
                        && identifiers.contains("settings-capture-screenshots") == (category == "capture")
                        && identifiers.contains("settings-show-tooltips") == (category == "appearance")
                        && identifiers.contains("settings-reminder-feedback") == (category == "access")
                        && identifiers.contains("settings-open-local-archive") == (category == "storage")
                        && identifiers.contains("settings-manage-projects") == (category == "storage")
                        && identifiers.contains("settings-archived-cards") == (category == "storage"),
                               "Original capture, theme, notification and archive controls stay in their chosen categories")
                    if category == "capture" {
                        let clipboardFrame = try settingsSwitchFrame(in: hosting, window: window,
                            identifier: "settings-capture-clipboard", context: context)
                        let screenshotsFrame = try settingsSwitchFrame(in: hosting, window: window,
                            identifier: "settings-capture-screenshots", context: context)
                        let contentFrame = try element(hosting, identifier: "settings-content-capture").accessibilityFrame()
                        try expect(abs(clipboardFrame.maxX - screenshotsFrame.maxX) <= 2,
                                   "The two actual Capture switches align at their trailing edge for \(context): \(NSStringFromRect(clipboardFrame)), \(NSStringFromRect(screenshotsFrame))")
                        for frame in [clipboardFrame, screenshotsFrame] {
                            let trailingInset = contentFrame.maxX - frame.maxX
                            // Classic's painted card is included in the AX group's bounds.
                            // The frameless Bubble group bounds its children and its trailing
                            // switch can define the edge itself. Both retain a viewport gutter.
                            let innerInset: ClosedRange<CGFloat> = theme.workspaceStyle == .bubble ? -1...12 : 12...24
                            try expect(contentFrame.width > 200 && frame.minX >= contentFrame.minX
                                && innerInset.contains(trailingInset) && viewport.maxX - frame.maxX >= 8,
                                       "Each actual Capture switch aligns inside its settings content for \(context): switch=\(NSStringFromRect(frame)), content=\(NSStringFromRect(contentFrame))")
                        }
                    }
                    if category == "storage" {
                        let archiveFrame = try element(hosting, identifier: "settings-open-local-archive").accessibilityFrame()
                        let notebookFrame = try element(hosting, identifier: "remarkable-settings").accessibilityFrame()
                        try expect(archiveFrame.height > 0 && notebookFrame.height > 0 && notebookFrame.maxY <= archiveFrame.minY,
                                   "The reMarkable integration follows the archive controls at each window width and appearance")
                        for action in ["settings-copy-day", "settings-export-day", "settings-copy-week", "settings-export-week",
                                       "settings-manage-projects", "settings-archived-cards", "settings-recently-deleted",
                                       "settings-backup-archive", "settings-restore-archive"] {
                            let control = try element(hosting, identifier: action)
                            try expect(control.supportsAccessiblePress() && !(control.accessibilityLabel() ?? "").isEmpty,
                                       "Moved Storage action \(action) retains its native control and accessible name")
                        }
                    }
                    if category == "access" {
                        let zoom = try settingsSwitchFrame(in: hosting, window: window,
                            identifier: "settings-enable-zoom", context: context)
                        try expect(viewport.insetBy(dx: -1, dy: -1).contains(zoom),
                                   "App-wide zoom switch is visible without scrolling for \(context)")
                        try expect(identifiers.contains("settings-workspace-zoom")
                            && identifiers.contains("settings-trackpad-navigation")
                            && identifiers.contains("settings-workspace-resize"),
                                   "Master zoom retains separate workspace, window sizing and navigation preferences")
                    }
                    if category == "buddy" {
                        for id in ["settings-robot-home", "settings-external-robot-corner"] {
                            let picker = try element(hosting, identifier: id)
                            let frame = picker.accessibilityFrame()
                            try expect(frame.width > 0 && frame.minX >= contentFrame.minX
                                && frame.maxX <= contentFrame.maxX,
                                       "Robot placement picker \(id) fits its card for \(context)")
                        }
                    }
                }
            }
        }
        try press(hosting, identifier: "settings-tab-access")
        let zoomWasEnabled = state.workspaceZoom.isZoomEnabled
        let previousWorkspaceChoice = state.workspaceZoom.isEnabled
        // SwiftUI's labeled Toggle row is not the native switch's press target.
        // Exercise the actual switch hit area and its binding through this window.
        let disableZoomSwitch = try settingsSwitchFrame(in: hosting, window: window,
            identifier: "settings-enable-zoom", context: "master zoom off")
        try click(NSPoint(x: disableZoomSwitch.midX, y: disableZoomSwitch.midY), in: window)
        try expect(state.workspaceZoom.isZoomEnabled != zoomWasEnabled
            && state.workspaceZoom.isEnabled == previousWorkspaceChoice,
                   "The native master switch updates the shared setting without overwriting the workspace choice")
        let enableZoomSwitch = try settingsSwitchFrame(in: hosting, window: window,
            identifier: "settings-enable-zoom", context: "master zoom on")
        try click(NSPoint(x: enableZoomSwitch.midX, y: enableZoomSwitch.midY), in: window)
        try expect(state.workspaceZoom.isZoomEnabled == zoomWasEnabled,
                   "The native master switch can re-enable zoom")
        theme.setDarkMode(originalDarkMode)
        window.appearance = NSAppearance(named: originalDarkMode ? .darkAqua : .aqua)
        hosting.appearance = window.appearance
        hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
        window.setContentSize(size); hosting.frame = NSRect(origin: .zero, size: size)
        settle()
        let settingsSnapshotsAfter = try Dictionary(uniqueKeysWithValues: store.captures.map {
            ($0.id, try settingsEncoder.encode(CaptureSnapshot($0)))
        })
        try expect(settingsSnapshotsBefore == settingsSnapshotsAfter && copiedExports.isEmpty && savedExports.isEmpty
            && !settings.isEnabled && !autoCapture.isRunning,
                   "Category navigation and rendered light/dark fixtures never edit captures, copy/export content or start recording")

        let originalSettingsDay = state.selectedDay, originalSettingsWeekEnd = state.weekEndingDay
        try press(hosting, identifier: "settings-back")
        try expect(state.route == .daily, "The new Settings Back restores its exact daily origin before moved-action checks")
        state.selectedDay = now
        try press(hosting, identifier: "timeline-mode-weekly")
        state.selectWeeklyActionDay(yesterday)
        let selectedWeek = state.weeklyDays
        let selectedDayKey = CaptureCalendar.dayString(state.weeklyActionDay)
        let expectedDay = DayExportDocument.make(captures: store.captures, selectedDate: state.weeklyActionDay)
        let expectedWeek = WeekExportDocument.make(captures: store.captures, selectedDays: selectedWeek)
        try press(hosting, identifier: "board-settings")
        try expect(state.route == .settings && state.settingsReturnRoute == .weekly,
                   "Settings retains the actual Week origin for selected-date Search and Export actions")
        try press(hosting, identifier: "settings-tab-storage")
        try press(hosting, identifier: "settings-copy-day")
        try expect(copiedExports == [expectedDay.text] && exportPasteboard.string(forType: .string) == expectedDay.text,
                   "Native Storage Copy day writes the selected Week receipt day exactly once to a private pasteboard")
        try press(hosting, identifier: "settings-export-day")
        try expect(savedExports.count == 1 && savedExports[0].0 == expectedDay.utf8Data
            && savedExports[0].1.lastPathComponent == expectedDay.filename && selectedExportPeriods == [.day],
                   "Native Storage Export day preserves the existing selected-day filename, bytes and destination action")
        try press(hosting, identifier: "settings-copy-week")
        try expect(copiedExports == [expectedDay.text, expectedWeek.text]
            && exportPasteboard.string(forType: .string) == expectedWeek.text,
                   "Native Storage Copy week uses the original complete selected Week scope rather than the active day")
        try press(hosting, identifier: "settings-export-week")
        try expect(savedExports.count == 2 && savedExports[1].0 == expectedWeek.utf8Data
            && savedExports[1].1.lastPathComponent == expectedWeek.filename && selectedExportPeriods == [.day, .week],
                   "Native Storage Export week preserves exact week bytes and passes the Week period to its injected destination chooser")
        try press(hosting, identifier: "settings-search-day")
        try expect(state.route == .search && state.searchScope == .day(selectedDayKey),
                   "The moved native Search selected day action retains Week's selected receipt date")
        try press(hosting, identifier: "board-back")
        try expect(state.route == .settings && state.settingsReturnRoute == .weekly && state.weeklyDays == selectedWeek,
                   "Search Back restores Settings and its unchanged Week export context")
        try press(hosting, identifier: "settings-tab-storage")
        try press(hosting, identifier: "settings-search-week")
        try expect(state.route == .search && state.searchScope == .week(Set(selectedWeek.map { CaptureCalendar.dayString($0) })),
                   "The moved native Search selected week action retains all exact selected receipt dates")
        try press(hosting, identifier: "board-back")
        try press(hosting, identifier: "settings-back")
        try expect(state.route == .weekly && state.weeklyDays == selectedWeek,
                   "Settings Back preserves the Week route and selected date range after moved searches")
        try press(hosting, identifier: "primary-today")
        state.selectedDay = yesterday
        try press(hosting, identifier: "board-settings")
        try expect(state.settingsReturnRoute == .reminders,
                   "Settings records the Tasks/Today origin even with an unrelated saved calendar selection")
        try press(hosting, identifier: "settings-tab-storage")
        let currentDay = DayExportDocument.make(captures: store.captures, selectedDate: now)
        try press(hosting, identifier: "settings-copy-day")
        try expect(copiedExports.last == currentDay.text && exportPasteboard.string(forType: .string) == currentDay.text
            && !currentDay.text.contains(older.originalText!),
                   "Settings Copy day opened from Tasks/Today uses current-day receipts instead of the stale selected calendar date")
        try press(hosting, identifier: "settings-export-day")
        try expect(savedExports.last?.0 == currentDay.utf8Data && selectedExportPeriods.last == .day,
                   "Tasks/Today Settings Export day uses the same current-day bytes as Copy day")
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "settings-search-day"
            || $0.accessibilityIdentifier() == "settings-search-week" },
                   "Week-specific Search actions appear only for the retained Week origin")
        try press(hosting, identifier: "settings-back")
        // Narrow Projects exposes Settings in More (covered by the workspace
        // menu fixture); use the wide direct action for the Storage checks.
        let storageSize = NSSize(width: 760, height: size.height)
        hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
        window.setContentSize(storageSize); hosting.frame = NSRect(origin: .zero, size: storageSize)
        state.openLibrary(); settle()
        try press(hosting, identifier: "board-settings")
        try press(hosting, identifier: "settings-tab-storage")
        try expect(state.settingsReturnRoute == .library
            && !elements(in: hosting).contains { ["settings-copy-day", "settings-export-day", "settings-copy-week", "settings-export-week"].contains($0.accessibilityIdentifier() ?? "") },
                   "Project-origin Settings retains its archive management actions without adding unrelated timeline export controls")
        state.navigationWindowInteractionBlocked = true; settle()
        for identifier in ["settings-backup-archive", "settings-restore-archive", "settings-recently-deleted", "settings-tab-capture", "settings-back"] {
            let control = try element(hosting, identifier: identifier)
            try expect(!control.accessibilityEnabled(),
                       "Moved Settings control \(identifier) obeys the original window/navigation blocker")
        }
        state.navigationWindowInteractionBlocked = false; settle()
        try press(hosting, identifier: "settings-recently-deleted")
        try expect(state.route == .trash && store.trashedCaptures.isEmpty,
                   "Native Storage Recently Deleted opens the existing recoverable archive view without deleting any fixture")
        try press(hosting, identifier: "board-back")
        try expect(state.route == .settings, "Recently Deleted Back restores Settings")
        try press(hosting, identifier: "settings-back")
        state.openDaily()
        hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
        window.setContentSize(size); hosting.frame = NSRect(origin: .zero, size: size); settle()
        let emptyDate = Date(timeIntervalSince1970: 86_400)
        let emptyDayKey = CaptureCalendar.dayString(emptyDate)
        state.setWeekEndingDay(emptyDate)
        state.selectedDay = emptyDate
        state.selectTimelineMode(.weekly); settle()
        let emptyExportDay = BoardView.exportDay(for: state)
        try expect(state.route == .weekly && state.weeklyDays.count == 7
            && state.weeklyDays.last.map { CaptureCalendar.dayString($0) } == emptyDayKey
            && CaptureCalendar.dayString(state.selectedDay) == emptyDayKey
            && CaptureCalendar.dayString(emptyExportDay) == emptyDayKey,
                   "The empty-export fixture resolves the intended historical Week and selected export day before checking availability")
        try expect(DayExportDocument.make(captures: store.captures, selectedDate: emptyExportDay).actionCount == 0
            && WeekExportDocument.make(captures: store.captures, selectedDays: state.weeklyDays).actionCount == 0,
                   "Both resolved historical export scopes contain zero actions before testing disabled native controls")
        try press(hosting, identifier: "board-settings")
        try press(hosting, identifier: "settings-tab-storage")
        let copiesBeforeEmpty = copiedExports.count, savesBeforeEmpty = savedExports.count
        for identifier in ["settings-copy-day", "settings-export-day", "settings-copy-week", "settings-export-week"] {
            let action = try element(hosting, identifier: identifier)
            try expect(!action.accessibilityEnabled(), "Empty selected dates disable the moved \(identifier) action")
            _ = action.accessibilityPerformPress()
        }
        settle()
        try expect(copiedExports.count == copiesBeforeEmpty && savedExports.count == savesBeforeEmpty,
                   "Attempting disabled empty exports cannot write a pasteboard or request a destination")
        try press(hosting, identifier: "settings-back")
        state.weekEndingDay = originalSettingsWeekEnd; state.selectedDay = originalSettingsDay
        state.openDaily(); settle()
        try press(hosting, identifier: "board-settings")
        let movedActionSnapshots = try Dictionary(uniqueKeysWithValues: store.captures.map {
            ($0.id, try settingsEncoder.encode(CaptureSnapshot($0)))
        })
        try expect(movedActionSnapshots == settingsSnapshotsBefore && store.trashedCaptures.isEmpty,
                   "Moved Settings searches, exact copy/export requests, empty-state guards and archive navigation preserve every original capture snapshot")

        try press(hosting, identifier: "settings-tab-access")
        let liveRecorderNode = try element(hosting, identifier: "settings-shortcut-full-screen")
        guard let liveRecorder = (liveRecorderNode.object as? ShortcutRecorderButton)
                ?? ((liveRecorderNode.object as? NSCell)?.controlView as? ShortcutRecorderButton) else {
            throw NSError(domain: "HeaderInteractionTests", code: 23,
                userInfo: [NSLocalizedDescriptionKey: "The Access category must retain its real native shortcut recorder"])
        }
        _ = liveRecorder.scrollToVisible(liveRecorder.bounds.insetBy(dx: -4, dy: -8))
        settle()
        application.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        for _ in 0..<30 where !window.isKeyWindow {
            await Task.yield(); try await Task.sleep(for: .milliseconds(10)); settle(0.01)
        }
        window.recalculateKeyViewLoop()
        let liveRecorderFrame = window.convertToScreen(liveRecorder.convert(liveRecorder.bounds, to: nil))
        let recorderInWindow = liveRecorder.window === window && liveRecorder.isDescendant(of: hosting)
        let recorderVisible = !liveRecorder.isHiddenOrHasHiddenAncestor && !liveRecorder.visibleRect.isEmpty
        let frameInsideWindow = window.frame.insetBy(dx: -1, dy: -1).contains(liveRecorderFrame)
        let activationEvidence = [
            "appActive=\(application.isActive)", "windowKey=\(window.isKeyWindow)",
            "fixtureWindow=\(window.windowNumber)", "keyWindow=\(application.keyWindow?.windowNumber ?? -1)",
            "frontmostPID=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)",
            "fixturePID=\(ProcessInfo.processInfo.processIdentifier)", "mounted=\(recorderInWindow)",
            "enabled=\(liveRecorder.isEnabled)", "hidden=\(liveRecorder.isHiddenOrHasHiddenAncestor)",
            "visibleRect=\(NSStringFromRect(liveRecorder.visibleRect))", "frameInsideWindow=\(frameInsideWindow)",
            "recorderFrame=\(NSStringFromRect(liveRecorderFrame))", "windowFrame=\(NSStringFromRect(window.frame))"
        ].joined(separator: ", ")
        print("Access recorder activation: AX=\(type(of: liveRecorderNode.object)), role=\(liveRecorderNode.accessibilityRole() ?? "missing"), button=\(type(of: liveRecorder)), \(activationEvidence)")
        try expect(window.isKeyWindow && recorderInWindow && liveRecorder.isEnabled && recorderVisible && frameInsideWindow,
                   "The enabled real Access recorder is visible in the key fixture window before native activation (\(activationEvidence))")
        try expect(liveRecorder.target === liveRecorder && liveRecorder.action != nil,
                   "The Access recorder retains its actual native button target/action")
        // AppKit may expose the NSButtonCell as the identified AX object. Send
        // the owning NSButton's normal action, rather than a cell AXPress that
        // can return false or a direct recording/state setter.
        liveRecorder.performClick(nil)
        settle()
        try expect(liveRecorder.isRecording && state.quickAccessSettings.isEditingShortcut
            && window.firstResponder === liveRecorder,
                   "Recording from the real Access category owns keyboard focus and suspends global shortcuts")
        // Quick Access follows the zoom card now. Return to the category bar
        // before asking its lazy native control to switch away from recording.
        if let scroll = liveRecorder.enclosingScrollView {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            settle()
        }
        try expect(liveRecorder.isRecording && state.quickAccessSettings.isEditingShortcut,
                   "Scrolling to Settings navigation preserves the active shortcut recording")
        let appearanceTab = try element(hosting, identifier: "settings-tab-appearance")
        try expect(window.frame.insetBy(dx: -1, dy: -1).contains(appearanceTab.interactionFrame()),
                   "The category switch is visibly reachable before leaving the active recorder")
        try press(hosting, identifier: "settings-tab-appearance")
        try expect(!liveRecorder.isRecording && !state.quickAccessSettings.isEditingShortcut,
                   "Switching away from Access dismantles its recorder and always restores global shortcuts")
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "settings-shortcut-full-screen" },
                   "Inactive Access recorders do not remain mounted or intercept keyboard input")
        try checkFontSizePicker(in: hosting, theme: theme, zoom: state.workspaceZoom, window: window)
        try press(hosting, identifier: "settings-tab-access")
        func shortcutButtons(in view: NSView) -> [ShortcutRecorderButton] {
            ((view as? ShortcutRecorderButton).map { [$0] } ?? []) + view.subviews.flatMap { shortcutButtons(in: $0) }
        }
        let recorderButtons = shortcutButtons(in: hosting)
        try expect(recorderButtons.count == 2, "Settings presents both configurable action shortcuts")
        for recorder in recorderButtons {
            try expect(recorder.frame.width >= 126 && recorder.frame.height >= 32
                       && !(recorder.accessibilityLabel() ?? "").isEmpty,
                       "Each shortcut has a usable labeled native control at 380pt width: \(recorder.frame), \(recorder.accessibilityLabel() ?? "missing")")
        }
        if let document = recorderButtons.first?.enclosingScrollView?.documentView {
            let rows = recorderButtons.reduce(NSRect.null) { $0.union($1.convert($1.bounds, to: document)) }
            document.scrollToVisible(rows.insetBy(dx: 0, dy: -140))
        }
        settle()
        try snapshot(hosting, at: evidence.appendingPathComponent("settings-shortcuts-380.png"))

        let previousQuery = state.query
        let userQuery = "Freelance proposal draft"
        state.query = userQuery
        let tutorialProject = state.libraryProject
        let tutorialClipboardEnabled = settings.isClipboardEnabled
        let tutorialScreenshotsEnabled = settings.isScreenshotsEnabled
        let tutorialSearchAnchor = state.searchDateAnchor
        if let scroll = recorderButtons.first?.enclosingScrollView {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            settle()
        }
        let originTab = try element(hosting, identifier: "settings-tab-access")
        try expect(state.route == .settings && originTab.accessibilityValue() == "Selected",
                   "The tour starts from Settings with the Access category selected")
        try press(hosting, identifier: "settings-run-tutorial")
        _ = try element(hosting, identifier: "dabin-tutorial-overlay")
        try expect(state.route == .search && state.isTutorialPresented,
                   "Run tutorial begins by finding an approved proposal through its prompt")
        try await waitForWalkthroughBeat(.result, step: .findApproved, in: hosting)
        _ = try element(hosting, identifier: "walkthrough-approved-search-result")
        let promptField = try element(hosting, identifier: "global-search")
        try expect(promptField.accessibilityValue() == WalkthroughApprovedJob.prompt,
                   "The first job shows its remembered prompt in the permanent search field")
        try press(hosting, identifier: "tutorial-next")
        try await waitForWalkthroughBeat(.result, step: .openApproved, in: hosting)
        _ = try element(hosting, identifier: "walkthrough-approved-pdf")
        try press(hosting, identifier: "tutorial-next")
        try await waitForWalkthroughBeat(.result, step: .followUp, in: hosting)
        _ = try element(hosting, identifier: "walkthrough-approved-task")
        let finishJob = try element(hosting, identifier: "tutorial-next")
        try expect(finishJob.accessibilityLabel() == "Finish",
                   "The first job can finish after three steps")
        try press(hosting, identifier: "tutorial-explore-features")
        try expect(state.route == .library && state.isTutorialPresented,
                   "Explore all features keeps the complete tour available after the first job")
        try verifyWalkthroughExamples()
        try expect(DaBinTutorialStep.firstJob.count == 3 && DaBinTutorialStep.features.count == 15, "The first job has three steps and the full feature tour keeps fifteen chapters")
        let narration = try element(hosting, identifier: "tutorial-narration")
        try expect(narration.accessibilityValue() == "Off", "Spoken narration starts muted until the user opts in")
        try await waitForWalkthroughBeat(.result, step: .createProject, in: hosting)
        try verifyWalkthroughWorkspace(.createProject, in: hosting)
        try press(hosting, identifier: "tutorial-next")
        try expect(state.route == .inbox && state.isDailyDropTargeted,
                   "Capture chapter opens Inbox and visibly stages the real drop target")
        try press(hosting, identifier: "tutorial-back")
        try expect(state.route == .library,
                   "Tutorial Back restores the preceding real screen")

        let tutorialRouteChecks: [BoardRoute] = [
            .inbox, .settings, .inbox, .inbox, .reminders, .reminders, .library,
            .settings, .search, .search, .daily, .weekly, .settings, .settings
        ]
        for (index, route) in tutorialRouteChecks.enumerated() {
            try press(hosting, identifier: "tutorial-next")
            try expect(state.route == route, "Tutorial presents its \(route) chapter on the real route")
            _ = try element(hosting, identifier: "dabin-tutorial-overlay")
            let step = DaBinTutorialStep.features[index + 1]
            if (step == .automation || step == .voice) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try await waitForWalkthroughBeat(.action, step: step, in: hosting)
                try verifyWalkthroughRecording(step, beat: .action, in: hosting)
            }
            try await waitForWalkthroughBeat(.result, step: step, in: hosting)
            if step == .automation { try verifyWalkthroughRecording(step, beat: .result, in: hosting) }
            try verifyWalkthroughWorkspace(step, in: hosting)
            try expect(state.query == userQuery, "The demonstration leaves the user’s original search query in place")
            if step == .capture && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try press(hosting, identifier: "tutorial-replay")
                for beat in [WalkthroughBeat.before, .action, .result] {
                    try await waitForWalkthroughBeat(beat, step: step, in: hosting)
                    if beat == .before {
                        let id = "walkthrough-inbox-" + WalkthroughExample(step: step, beat: beat).proof.id.uuidString
                        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == id },
                                   "Replay removes the sample receipt until the new drop lands")
                    }
                }
                try verifyWalkthroughWorkspace(step, in: hosting)
                try expect(state.route == .inbox, "Replaying the example keeps the current chapter open")
            }
            let settingsTarget: (category: String, action: String)?
            switch step {
            case .automation:
                _ = try element(hosting, identifier: "tutorial-automatic-receipts")
                settingsTarget = ("capture", "settings-capture-clipboard")
            case .remarkable: settingsTarget = ("storage", "tutorial-notebook-receipt")
            case .appearance: settingsTarget = ("appearance", "settings-show-tooltips")
            case .finish: settingsTarget = ("buddy", "settings-robot-home")
            default: settingsTarget = nil
            }
            if let settingsTarget {
                try verifyWalkthroughSettings(settingsTarget.category, in: hosting)
                _ = try element(hosting, identifier: settingsTarget.action)
            }
        }
        try press(hosting, identifier: "tutorial-next")
        try expect(state.route == .settings
                   && !state.isTutorialPresented
                   && !elements(in: hosting).contains { $0.accessibilityIdentifier() == "dabin-tutorial-overlay" },
                   "Finish closes the walkthrough and returns to its Settings origin")
        try verifyWalkthroughSettings("access", in: hosting)
        try await verifyReducedMotionWalkthrough(in: state, below: window)
        let snapshotsAfterTutorial = try Dictionary(uniqueKeysWithValues: store.captures.map {
            ($0.id, try settingsEncoder.encode(CaptureSnapshot($0)))
        })
        try expect(snapshotsAfterTutorial == movedActionSnapshots && store.trashedCaptures.isEmpty
                   && state.libraryProject == tutorialProject
                   && settings.isClipboardEnabled == tutorialClipboardEnabled
                   && settings.isScreenshotsEnabled == tutorialScreenshotsEnabled
                   && state.query == userQuery && state.searchDateAnchor == tutorialSearchAnchor
                   && !state.isDailyDropTargeted,
                   "Walking every tutorial chapter leaves captures, project selection, capture settings and search state untouched")
        state.query = previousQuery
        try press(hosting, identifier: "settings-back")
        try expect(state.route == .daily, "Settings Back preserves the Activity route")
        state.openDaily(); settle()
        let add = try element(hosting, identifier: "timeline-action-add")
        try expect(add.accessibilityLabel() == "New task or recording", "Plus describes the retained task and new recording choices")
        try await pressNewTask(hosting, state: state)
        try expect(state.route == .newTask, "Plus > New task opens the task screen")
        try press(hosting, identifier: "board-back")
        try expect(state.route == .daily, "New task Back returns to the previous Activity route")
        try verifyPersistentTimelineSearch(in: hosting, window: window, state: state, context: "Day before Search entry")
        state.filter = .text
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        settle()
        key(application, window: window, code: 40, text: "k", modifiers: .command)
        try expect(state.route == .search && state.searchScope == .all && state.filter == .all
                   && state.searchProject == nil && state.searchSource == nil && !state.showSearchContext,
                   "Command K from the permanent Day field starts global instead of inheriting the selected day and type")
        let searchField = try element(hosting, identifier: "global-search")
        try expect(searchField.accessibilityLabel()?.contains("Search") == true
                   && searchField.accessibilityLabel()?.contains(state.searchScopeTitle) == true,
                   "Active search field states its actual global date scope")
        try expect(window.canBecomeKey, "Search is tested in a key-eligible production panel")
        if window.isKeyWindow {
            let searchHasFocus = await waitForSearchEditor(in: hosting, window: window)
            let responderType = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            try expect(searchHasFocus,
                       "Command K focuses its mounted native text editor immediately; firstResponder=\(responderType), keyWindow=\(window.isKeyWindow)")
        } else {
            print("NOT VERIFIED: macOS did not activate the standalone test process; immediate search typing requires live installed-app verification.")
        }
        let searchToolbarIDs = toolbarIDs
        try expect(!elements(in: hosting).contains { $0.accessibilityIdentifier() == "board-search" },
                   "Active search does not repeat a launch-search button beside its search field")
        let searchHeaderFrames = try (searchToolbarIDs + ["board-back", "global-search"] + primaryIDs).map { try element(hosting, identifier: $0).accessibilityFrame() }
        let searchRowHeight = searchField.accessibilityFrame().height + 14 + 4
        try expect(searchHeaderFrames.reduce(NSRect.null) { $0.union($1) }.height - searchRowHeight <= 74,
                   "Active Search retains the same three compact header rows")
        let filtersFrame = try element(hosting, identifier: "search-filters").accessibilityFrame()
        let tabsFrame = try element(hosting, identifier: "primary-inbox").accessibilityFrame()
        try expect(filtersFrame.maxY <= tabsFrame.minY + 1,
                   "Search-specific options open below the permanent main tabs")
        for id in ["search-filters", "search-scope-summary"] {
            let frame = try element(hosting, identifier: id).accessibilityFrame()
            try expect(frame.width > 0 && frame.height > 0 && (id != "search-filters" || frame.height >= 24)
                       && frame.minX >= window.frame.minX - 1 && frame.maxX <= window.frame.maxX + 1,
                       "\(id) remains visible inside compact Search")
        }
        state.query = "Today"; settle()
        try snapshot(hosting, at: evidence.appendingPathComponent("search-global-380.png"))
        hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
        window.setContentSize(NSSize(width: 380, height: 430))
        hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 430); settle()
        for id in ["search-filters", "search-scope-summary"] {
            let frame = try element(hosting, identifier: id).accessibilityFrame()
            try expect(frame.width > 0 && frame.height > 0 && (id != "search-filters" || frame.height >= 24)
                       && window.frame.insetBy(dx: -1, dy: -1).contains(frame),
                       "\(id) fits the minimum-height 380×430 Search window")
        }
        try snapshot(hosting, at: evidence.appendingPathComponent("search-global-380-430.png"))
        hosting.rootView = BoardView(state: state, theme: theme, dayExportController: exportController)
        window.setContentSize(size); hosting.frame = NSRect(origin: .zero, size: size); settle()
        // The shared project menu refines Search without changing the working
        // project, saved content or a pending capture/task destination.
        let searchProjectFixture = "Fictional Search scope"
        try state.workspace.createProject(name: searchProjectFixture, colorHex: WorkspaceStore.defaultProjectColorHex)
        let preservedProject = state.libraryProject
        let preservedDraft = state.newNoteText
        let preservedTaskDestination = state.newTaskProject
        let preservedCaptureIDs = Set(state.store.captures.map(\.id))
        let preservedWords = state.query
        for choice in [searchProjectFixture, "Unfiled", "All projects"] {
            try await chooseHeaderProject(choice, in: hosting, window: window, application: application)
            try expect(state.route == .search && state.searchProject == (choice == searchProjectFixture ? choice : nil)
                && state.searchUnfiledOnly == (choice == "Unfiled"),
                       "The shared project picker sets only the intended Search refinement")
            let title = try element(hosting, identifier: "workspace-project-picker")
            try expect(title.accessibilityLabel()?.contains(choice) == true,
                       "The Search toolbar shows the active \(choice) refinement")
            try expect(state.libraryProject == preservedProject && state.newNoteText == preservedDraft
                && state.newTaskProject == preservedTaskDestination && state.query == preservedWords
                && Set(state.store.captures.map(\.id)) == preservedCaptureIDs,
                       "Search project selection preserves the working project, drafts, words and saved captures")
        }
        try press(hosting, identifier: "search-filters")
        let datesWindow = application.windows.first { candidate in
            guard candidate !== window, candidate.isVisible, let content = candidate.contentView else { return false }
            return elements(in: content).contains { $0.accessibilityIdentifier() == "search-date-mode" }
        }
        try expect(datesWindow != nil, "Filters opens one reachable popover containing the native date controls")
        if let datesWindow, let content = datesWindow.contentView {
            for id in ["search-filters-popover", "search-project-picker", "search-type-picker", "search-source-picker", "search-date-mode"] {
                let frame = try element(content, identifier: id).accessibilityFrame()
                try expect(frame.width > 0 && frame.minX >= datesWindow.frame.minX - 1 && frame.maxX <= datesWindow.frame.maxX + 1,
                           "\(id) is accessible inside the consolidated Filters popover")
            }
            try await choose("Between dates", in: content, identifier: "search-date-mode")
            try expect(state.searchScope != .all, "Choosing Between dates updates the live search scope")
            for id in ["search-range-start", "search-range-end"] {
                let frame = try element(content, identifier: id).accessibilityFrame()
                try expect(frame.width > 0 && frame.minX >= datesWindow.frame.minX - 1 && frame.maxX <= datesWindow.frame.maxX + 1,
                           "\(id) is accessible inside the date popover")
            }
            for id in ["search-range-start", "search-range-end"] {
                let initial = id == "search-range-start" ? state.searchRangeStartDay : state.searchRangeEndDay
                try press(content, identifier: id)
                var calendar: NSView?
                for _ in 0..<25 {
                    let roots = [content] + application.windows.filter { $0 !== datesWindow && $0.isVisible }.compactMap(\.contentView)
                    calendar = roots.first { root in elements(in: root).contains { $0.accessibilityIdentifier() == "field-date-picker" } }
                    if calendar != nil { break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                guard let calendar else { throw NSError(domain: "HeaderInteractionTests", code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "The themed calendar must open from the search range control \(id)"]) }
                let months = Calendar.current.dateComponents([.month], from: TimelineCalendarLayout.monthStart(initial),
                                                             to: TimelineCalendarLayout.monthStart(yesterday)).month ?? 0
                for _ in 0..<abs(months) {
                    try press(calendar, identifier: months < 0 ? "project-calendar-prev" : "project-calendar-next")
                }
                try press(calendar, identifier: "project-calendar-day-" + CaptureCalendar.dayString(yesterday))
                try await Task.sleep(for: .milliseconds(150))
            }
            let enteredKey = CaptureCalendar.dayString(yesterday)
            try expect(state.searchScope == .range(startDay: enteredKey, endDay: enteredKey),
                       "Themed calendar selection changes both bounds to a different inclusive same-day range")
            try expect(state.query == "Today" && state.filter == .all,
                       "Changing dates preserves query and type refinements")
            state.searchUnfiledProject()
            state.searchSource = "Fictional Editor"
            let retainedSearchScope = state.searchScope
            try press(content, identifier: "capture-filter-media")
            try expect(state.filter == .media && state.searchUnfiledOnly && state.searchProject == nil
                && state.searchSource == "Fictional Editor" && state.searchScope == retainedSearchScope && state.query == "Today",
                "Search type selection retains Unfiled, source, words and the inclusive date range")
            try press(content, identifier: "capture-filter-media")
            try expect(state.filter == .all && state.searchUnfiledOnly && state.searchScope == retainedSearchScope
                && state.searchSource == "Fictional Editor" && state.query == "Today",
                "Selecting an active Search type again clears only that type")
            try press(content, identifier: "capture-filter-text")
            try press(content, identifier: "capture-filter-clear")
            try expect(state.filter == .all && state.searchUnfiledOnly && state.searchScope == retainedSearchScope
                && state.searchSource == "Fictional Editor" && state.query == "Today"
                && !elements(in: content).contains { $0.accessibilityIdentifier() == "capture-filter-all"
                    || $0.accessibilityIdentifier() == "capture-filter-clear" },
                "Search exposes conditional Clear type filter without an All type choice or unrelated scope reset")
            state.selectSearchProject(nil); state.searchSource = nil; settle()
            try snapshot(content, at: evidence.appendingPathComponent("search-date-range-popover.png"))
            try expect(datesWindow.isVisible, "Choosing the range end leaves the Filters popover open for Escape")
            // A nested picker can return key status to the board. Route Escape
            // through the actual key window and AppKit's normal event monitors.
            guard let keyWindow = application.keyWindow, keyWindow === window || keyWindow === datesWindow else {
                throw NSError(domain: "HeaderInteractionTests", code: 6,
                              userInfo: [NSLocalizedDescriptionKey: "No owning Filters window has keyboard focus"])
            }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let escape = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: keyWindow.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53)!
                application.postEvent(escape, atStart: false)
            }
            // SwiftUI closes the native popover after its main-actor dismissal
            // job can run; a nested synchronous RunLoop alone cannot release it.
            for _ in 0..<20 where datesWindow.isVisible {
                await Task.yield()
                try await Task.sleep(for: .milliseconds(10))
                settle(0.01)
            }
            let stillPresented = application.windows.contains { candidate in
                candidate !== window && candidate.isVisible && candidate.contentView.map { content in
                    elements(in: content).contains { $0.accessibilityIdentifier() == "search-filters-popover" }
                } == true
            }
            try expect(!stillPresented && state.route == .search,
                       "Escape dismisses the Filters popover without closing Search (selected \(type(of: datesWindow)), key \(String(describing: application.keyWindow)), responder \(String(describing: datesWindow.firstResponder)))")
        }
        state.query = ""; settle()
        try press(hosting, identifier: "board-back")
        try expect(state.route == .daily && state.filter == .text, "Search Back restores Activity and its selected filter")
        state.filter = .all
        try press(hosting, identifier: "primary-workspace")
        try expect(state.route == .library, "Projects tab opens the organized collection")
        let projectsTab = try element(hosting, identifier: "primary-workspace")
        try expect(projectsTab.accessibilityLabel() == "Projects",
                   "The primary organized collection is labeled Projects while retaining its stable identifier")
        try press(hosting, identifier: "primary-today")
        try expect(state.route == .reminders, "Today tab opens task planning")
        try press(hosting, identifier: "primary-inbox")
        try expect(state.route == .inbox, "Inbox tab returns to capture and triage")
        try press(hosting, identifier: "timeline-mode-daily")
        try expect(state.route == .daily && Calendar.current.isDateInToday(state.selectedDay), "Inbox Day retains the current receipt day")

        try press(hosting, identifier: "timeline-date")
        let calendar = presentation("timeline-calendar", in: application)
        try expect(calendar != nil && state.route == .daily, "Day date opens a calendar without switching to Week")
        if let calendar {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (application.keyWindow ?? calendar).windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            application.postEvent(event, atStart: false)
            for _ in 0..<20 where presentation("timeline-calendar", in: application) != nil {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        try expect(presentation("timeline-calendar", in: application) == nil && dismissals == 0, "Closing the calendar leaves the board available")
        state.openWeekly(); settle()
        let weeklyLabel = try element(hosting, identifier: "timeline-date").accessibilityLabel() ?? ""
        try expect(weeklyLabel.hasPrefix("Choose date"), "Week uses the same date-picker control as Day")
        try press(hosting, identifier: "timeline-date")
        guard let weekPicker = presentation("timeline-calendar", in: application),
              let pickerContent = weekPicker.contentView else {
            throw NSError(domain: "HeaderInteractionTests", code: 20,
                          userInfo: [NSLocalizedDescriptionKey: "Weekly date control must open its native selection popover"])
        }
        try press(pickerContent, identifier: "calendar-clear")
        try press(pickerContent, identifier: "calendar-day-\(CaptureCalendar.dayString(Date()))")
        try expect(state.weeklyDays.count == 7, "Changing picker draft leaves the live calendar unchanged")
        try snapshot(pickerContent, at: evidence.appendingPathComponent("weekly-date-picker.png"))
        try press(pickerContent, identifier: "calendar-apply")
        try expect(state.route == .weekly && state.weeklyDays.count == 1
                   && Calendar.current.isDateInToday(state.weeklyDays[0]) && presentation("timeline-calendar", in: application) == nil,
                   "Applying the native popover selects exactly one day and closes only the popover")
        try expect(dismissals == 0, "Applying weekly dates leaves DaBin available")
        state.showCurrentWeek(); settle()
        try verifyPersistentTimelineSearch(in: hosting, window: window, state: state, context: "Week before Search entry")
        key(application, window: window, code: 40, text: "k", modifiers: .command)
        try expect(state.route == .search && state.searchScope == .all && state.filter == .all,
                   "Command K from the permanent Week field immediately opens global Search")
        state.setSearchWeek(ending: state.weekEndingDay); settle()
        let scopedLabel = try element(hosting, identifier: "global-search").accessibilityLabel() ?? ""
        try expect(scopedLabel.contains(state.searchScopeTitle), "Scoped search announces its selected date range")
        state.query = "no-match-\(UUID())"; state.filter = .files; state.searchProject = "Missing project"; settle()
        try press(hosting, identifier: "search-chip-date")
        try expect(state.searchScope == .all && state.filter == .files && state.searchProject == "Missing project",
                   "Removing the date chip broadens dates without dropping other deliberate refinements")
        state.setSearchWeek(ending: state.weekEndingDay); settle()
        try press(hosting, identifier: "search-clear-filters")
        try expect(state.filter == .all && state.searchProject == nil && state.searchScope == .all
                   && !state.query.isEmpty,
                   "Clear search filters removes every chip, including dates, while retaining query words")
        state.query = ""; state.back(); settle()
        try expect(state.route == .weekly, "Search returns to the originating week")
        state.filter = .files
        key(application, window: window, code: 40, text: "k", modifiers: .command)
        try expect(state.route == .search && state.searchScope == .all && state.filter == .all,
                   "Command K clears the displayed week and type filter for a fresh global search")
        state.updateGlobalSearch("Earlier")
        state.setSearchDay(yesterday); state.filter = .text
        state.searchDateAnchor = older.captureDay
        let firstFocusRequest = state.globalSearchFocusRequest
        key(application, window: window, code: 40, text: "k", modifiers: .command)
        try expect(state.globalSearchFocusRequest > firstFocusRequest && state.filter == .text
                   && state.searchScope == .day(older.captureDay) && state.searchDateAnchor == older.captureDay,
                   "Command K refocuses an existing session without resetting deliberate refinements or its date page")
        try press(hosting, identifier: "search-clear-filters")
        try expect(state.searchScope == .all && state.filter == .all && state.searchProject == nil,
                   "Clear filters is an explicit way to return to the whole saved archive")
        try expect(state.searchGroups.flatMap(\.entries).contains(where: { $0.capture.id == older.id && $0.isMatch }),
                   "Global search finds captures outside today")
        state.back(); settle()
        try expect(state.route == .weekly && state.filter == .files, "Back restores the Week view and its previous filter")
        state.openDaily(); settle()
        _ = try element(hosting, identifier: "footer-start-walkthrough")
        let destination = try element(hosting, identifier: "auto-capture-destination")
        try expect(destination.accessibilityLabel() == "Auto Capture destination: Unfiled",
                   "The footer reports its destination through visible, accessible text")
        try expect(!elements(in: hosting).contains { $0.accessibilityLabel() == "Set up" },
                   "The footer walkthrough link is distinct from Auto Capture setup")
        try await verifySearchContextHeader(in: hosting, window: window, state: state,
                                            application: application, theme: theme, capture: current)
        try press(hosting, identifier: "window-close")
        try expect(dismissals == 1, "Hide remains independently accessible")
        try expect(Set(store.captures.map(\.id)) == Set([current.id, older.id]), "Header checks do not mutate captured data")
        print("PASS: \(checks) native labeled-header accessibility and interaction checks")
        print("Inbox calendar fixture renders: \(evidence.path)")
    }

    @MainActor private static func writeResult(passed: Bool, error: String? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"] else { return }
        var result: [String: Any] = ["passed": passed, "checks": checks,
                                    "keyboardVerification": passed ? "strict native focus and recorder checks passed" : "failed or incomplete"]
        if let error { result["error"] = error }
        try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            .write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// A sustained native event loop is required for actual key-window ownership.
    /// The QA runner launches an isolated temporary bundle and checks its receipt.
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                try writeResult(passed: false, error: "Native Header QA did not finish")
                try await runTests(application: application)
                try writeResult(passed: true)
                application.terminate(nil)
            } catch {
                try? writeResult(passed: false, error: String(describing: error))
                fputs("HeaderInteractionTests failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }
}
