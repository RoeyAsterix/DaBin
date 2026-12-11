import AppKit
import ApplicationServices
import Combine
import Darwin
import Foundation
import SwiftUI

@MainActor private final class ProjectWorkspaceFixtureWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Observe the actual published project state around native UI actions. This
/// catches transient mixed filter/selection snapshots, not just final values.
@MainActor private final class ProjectPresentationPublicationTrace {
    private(set) var snapshots: [ProjectNavigationPresentation]
    private var subscription: AnyCancellable?

    init(state: AppState, project: String) {
        snapshots = [state.projectPresentation[project] ?? ProjectNavigationPresentation()]
        subscription = state.$projectPresentation.dropFirst().sink { [weak self] values in
            self?.snapshots.append(values[project] ?? ProjectNavigationPresentation())
        }
    }

    func stop() { subscription?.cancel(); subscription = nil }
}

@MainActor private final class ProjectWorkspaceFixtureNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// One retained host follows the production zoom model. Descendants receive
/// BoardView's real content environment rather than a freshly replaced root
/// or a second independently rendered card for each measurement.
@MainActor private struct ProjectWorkspaceLiveZoomFixture: View {
    let state: AppState
    let project: String
    let pasteboard: NSPasteboard

    var body: some View {
        ProjectWorkspaceView(state: state, project: project, pasteboard: pasteboard,
            chooseExportDestination: { _ in nil }, reviewDocument: { $0 })
            .workspaceZoomEnvironment(state.workspaceZoom)
            .daBinBubbleMenuHost()
            .coordinateSpace(.named(BubbleMenuCoordinateSpace.board))
            .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2).preferredColorScheme(.light)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

@MainActor private struct ProjectWorkspaceAX {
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
    var label: String {
        // A static-text/input value is content, not a semantic control name.
        // Native Menu titles can be attributed strings; keep their decoding.
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
    var labelMetadata: [String: String] {
        func text(_ candidate: Any?) -> String {
            (candidate as? String) ?? (candidate as? NSAttributedString)?.string ?? ""
        }
        return ["class": String(describing: type(of: object)), "identifier": identifier ?? "", "role": role,
                "accessibilityLabel": text(value("accessibilityLabel")), "accessibilityTitle": text(value("accessibilityTitle")),
                "accessibilityValue": text(value("accessibilityValue")), "AXTitle": text(attribute("AXTitle")),
                "AXDescription": text(attribute("AXDescription")), "AXValue": text(attribute("AXValue")),
                "resolvedLabel": label, "frame": NSStringFromRect(frame), "actions": actions.joined(separator: ",")]
    }
    var valueText: String {
        [value("accessibilityValue"), attribute("AXValue")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    var interactionFrame: NSRect {
        if let cell = object as? NSCell, let view = cell.controlView, let window = view.window {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return frame
    }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    func showMenu() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformShowMenu")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var actions: [String] { (value("accessibilityActionNames") as? [String]) ?? [] }
    var supportsAccessiblePress: Bool {
        object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            || (actions.contains("AXPress") && object.responds(to: NSSelectorFromString("accessibilityPerformAction:")))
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

@MainActor private final class ProjectMenuTracking {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    weak var window: NSWindow?
    private(set) var menus: [NSMenu] = []
    private(set) var ended = Set<ObjectIdentifier>()
    private(set) var timedOut = false
    init(window: NSWindow?) { self.window = window }
    func began(_ menu: NSMenu) {
        if !menus.contains(where: { $0 === menu }) { menus.append(menu) }
        fputs("MENU tracking began: \(menu.items.map(\.title))\n", stderr)
    }
    func didEnd(_ menu: NSMenu) {
        ended.insert(ObjectIdentifier(menu)); fputs("MENU tracking ended\n", stderr)
    }
    func cancel() {
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        timedOut = true
        // A bounded fallback for a menu implementation that hasn't delivered
        // its notification yet. This event is queued only in the test process
        // and carries the fixture's own window number; no global input is sent.
        guard let window, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return }
        NSApp.postEvent(escape, atStart: true)
    }
}

@MainActor private final class BoundedColumnFixtureModel: ObservableObject {
    @Published var rows = (0..<5_000).map { "fixture-row-" + String($0) }
    @Published var target: String?
    @Published var context = "initial"
    @Published var shown = true
    var history: NavigationViewportAnchor?
    let store: CaptureStore
    init(store: CaptureStore) { self.store = store }
}

@MainActor private struct BoundedColumnFixture: View {
    @ObservedObject var model: BoundedColumnFixtureModel
    var body: some View {
        if model.shown {
            BoundedLazyColumn(rowIDs: model.rows, position: $model.target, contextID: model.context,
                historyAnchor: model.history, store: model.store, onAnchor: { model.history = $0 }) { id in
                    Text(id).frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: CGFloat(90 + (Int(id.split(separator: "-").last ?? "0") ?? 0) % 7 * 13))
                }
        } else { Color.clear }
    }
}

/// Production project UI on an offscreen non-key window. The archive, images,
/// preferences and notification client are fictional and isolated. Native drag
/// representations use a private pasteboard; the general clipboard, network
/// previews and external file opening are not exercised.
@main @MainActor private final class ProjectWorkspaceViewTests: NSObject, NSApplicationDelegate {
    private static let rounded = EnvironmentValues().daBinWorkspaceStyle.usesRoundedSurfaces
    private static var checks = 0
    private static var diagnosticStage = "fixture"
    private static var diagnosticMenuAction: Duration?
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = ProjectWorkspaceViewTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch { result = 1; fputs("Project workspace view QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: ProjectWorkspaceViewTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "ProjectWorkspaceViewTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }

    private static func settle(_ view: NSView, file: StaticString = #fileID, line: UInt = #line) async throws {
        let started = ContinuousClock.now
        var layouts: [Duration] = [], yields: [Duration] = []
        for _ in 0..<6 {
            let layoutStart = ContinuousClock.now
            view.layoutSubtreeIfNeeded()
            layouts.append(ContinuousClock.now - layoutStart)
            let yieldStart = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(35))
            yields.append(ContinuousClock.now - yieldStart)
        }
        do {
            try expect(ContinuousClock.now - started < .seconds(4), "Project workspace settles without starving the run loop")
        } catch {
            func milliseconds(_ value: Duration) -> Double {
                let parts = value.components
                return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
            }
            var diagnostic: [String: Any] = ["stage": diagnosticStage, "checks": checks,
                "file": String(describing: file), "line": line,
                "elapsedMilliseconds": milliseconds(ContinuousClock.now - started),
                "layoutMilliseconds": layouts.map(milliseconds), "yieldMilliseconds": yields.map(milliseconds)]
            if let diagnosticMenuAction { diagnostic["menuActionMilliseconds"] = milliseconds(diagnosticMenuAction) }
            if let data = try? JSONSerialization.data(withJSONObject: diagnostic, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) { fputs("SETTLE_DIAGNOSTIC \(text)\n", stderr) }
            throw error
        }
    }

    private static func column(in view: NSView) -> WorkspaceLazyViewportView? {
        if let column = view as? WorkspaceLazyViewportView { return column }
        return view.subviews.lazy.compactMap { column(in: $0) }.first
    }

    private static func realizedRowCount(_ column: WorkspaceLazyViewportView) -> Int {
        Set(column.materializedRows.values.map { Int(($0.minY * 2).rounded()) }).count
    }

    private static func reveal(_ index: Int, in column: WorkspaceLazyViewportView) {
        guard column.logicalRowIDs.indices.contains(index) else { return }
        column.reveal(rowID: column.logicalRowIDs[index])
    }

    /// A table's complete accessibility children can materialize offscreen rows.
    /// Enumerate only native views that AppKit has already made, never force one.
    private static func nodes(in view: NSView) -> [ProjectWorkspaceAX] {
        var result: [ProjectWorkspaceAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 45, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let table = object as? NSTableView {
                table.enumerateAvailableRowViews { row, _ in visit(row, depth: depth + 1) }
                return
            }
            let node = ProjectWorkspaceAX(object: object)
            // SwiftUI may expose an AX proxy instead of the native column.
            // Inspect its already-materialized row views separately below.
            if ["AXTable", "AXOutline", "AXList"].contains(node.role) { return }
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    private static func find(_ identifier: String, in view: NSView) async throws -> ProjectWorkspaceAX {
        for _ in 0..<6 {
            if let node = nodes(in: view).first(where: { $0.identifier == identifier }) { return node }
            try await settle(view)
        }
        let visible = nodes(in: view)
        let diagnostic = visible.prefix(15).map { "\(type(of: $0.object)) [\($0.role)] \($0.label)" }.joined(separator: "; ")
        throw failure("Missing project control \(identifier); visible: \(visible.compactMap(\.identifier).joined(separator: ", ")); tree: \(diagnostic)")
    }

    private static func checkExportAction(in view: NSView, selectedCount: Int = 0) async throws {
        let action = try await find("project-export", in: view)
        let label = action.label.replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "\u{202f}", with: "")
        try expect(label == "Export Selected", "Export keeps its clear selection-only label: \(label)")
        try expect(action.isEnabled == (selectedCount > 0),
            "Export is enabled exactly when visible items are selected (\(selectedCount))")
        try expect(action.role == "AXButton", "Export is one direct button rather than another menu")
        let available = nodes(in: view).filter { $0.frame.width > 0 && $0.frame.height > 0 }
        let exportFrames = Set(available.filter { $0.identifier == "project-export" }.map { NSStringFromRect($0.frame) })
        try expect(exportFrames.count == 1, "The project presents one export control, including while items are selected")
        try expect(!available.contains {
            ["project-export-all", "project-export-selection"].contains($0.identifier ?? "")
                || ["Copy project", "Copy", "Export ZIP"].contains($0.label)
        }, "Separate project/selection export buttons and standalone copy menus are absent")
        _ = try await find("project-actions", in: view)
    }

    /// Review preparation stages immutable originals off the main actor. Wait
    /// for the injected chooser boundary, not an arbitrary render-settle delay.
    private static func waitForPreparedExportCount(_ expected: Int, actual: @autoclosure () -> Int) async throws {
        for _ in 0..<250 where actual() < expected { try await Task.sleep(for: .milliseconds(20)) }
        try expect(actual() == expected,
            "Reviewed export reaches exactly \(expected) chooser calls; received \(actual())")
    }

    private static func checkWrittenSelection(_ destination: URL, in view: NSView,
                                              document: ProjectWorkspaceExportDocument,
                                              image: Capture, original: Data, text: Capture,
                                              notes: String, excluded: [Capture]) async throws {
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: destination.path) {
            try await Task.sleep(for: .milliseconds(35))
        }
        try expect(FileManager.default.fileExists(atPath: destination.path),
            "Pressing the native selected export button publishes the chosen ZIP destination")
        try await settle(view)
        try await checkExportAction(in: view, selectedCount: 3)
        let unpacked = destination.deletingLastPathComponent().appendingPathComponent("Selected-unpacked")
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        extract.arguments = ["-x", "-k", destination.path, unpacked.path]
        try extract.run(); extract.waitUntilExit()
        try expect(extract.terminationStatus == 0, "The button's ZIP opens with macOS's native ZIP reader")
        let bundle = unpacked.appendingPathComponent("DaBin project")
        let manifestData = try Data(contentsOf: bundle.appendingPathComponent("manifest.json"))
        guard let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let items = manifest["items"] as? [[String: Any]],
              let content = manifest["content"] as? [[String: Any]] else {
            throw failure("Native selection export must contain a readable manifest")
        }
        try expect(manifest["scope"] as? String == "selection"
            && items.compactMap { $0["id"] as? String } == [image.id.uuidString, text.id.uuidString]
            && manifest["orderedItemIDs"] as? [String] == document.orderedItemIDs,
            "The written manifest includes exactly checked captures and their selected live-note position")
        try expect(manifest["notesPath"] as? String == "Notes.md" && content.count == 2,
            "The selected live note is included once alongside exactly two capture payloads")
        let itemFiles = try FileManager.default.contentsOfDirectory(at: bundle.appendingPathComponent("Items"),
            includingPropertiesForKeys: nil).map(\.lastPathComponent)
        try expect(Set(itemFiles) == Set(document.items.map { URL(fileURLWithPath: $0.contentPath).lastPathComponent }),
            "The ZIP has no hidden or unchecked capture files")
        let exportedImage = document.items.first { $0.id == image.id }!
        let exportedText = document.items.first { $0.id == text.id }!
        try expect(try Data(contentsOf: bundle.appendingPathComponent(exportedImage.contentPath)) == original,
            "Native selected export preserves the original checked image bytes")
        try expect(try String(contentsOf: bundle.appendingPathComponent(exportedText.contentPath), encoding: .utf8) == text.originalText,
            "Native selected export preserves the exact checked capture text")
        try expect(try String(contentsOf: bundle.appendingPathComponent("Notes.md"), encoding: .utf8) == notes,
            "Native selected export preserves the exact checked live note")
        let summary = try String(contentsOf: bundle.appendingPathComponent("Project.md"), encoding: .utf8)
        let manifestText = String(decoding: manifestData, as: UTF8.self)
        try expect(summary == document.summary && summary.contains("Scope: Selected items")
            && excluded.allSatisfy { capture in
                !manifestText.contains(capture.id.uuidString)
                    && !summary.contains(capture.originalText ?? capture.title)
            }, "The ZIP summary and manifest exclude unchecked project content and unrelated projects")
    }

    private static func checkBubbleStackNavigation(_ view: NSView, window: NSWindow, state: AppState, project: String) async throws {
        let originalSize = view.bounds.size
        let previous = state.projectPresentation[project] ?? ProjectNavigationPresentation()
        // Enter Bubble with a Classic layout preference already saved.
        state.projectPresentation[project, default: previous].compact = true
        try await settle(view)
        guard let grid = column(in: view) else { throw failure("The Bubble project must keep its native row list") }
        let wideRows = grid.logicalRowIDs.count
        window.setContentSize(NSSize(width: 400, height: 480))
        try await settle(view)
        guard let list = column(in: view), let scroll = list.scrollView,
              let last = state.activeCaptures.filter({ $0.projectName == project }).min(by: { $0.capturedAt < $1.capturedAt }) else {
            throw failure("The Bubble stack must have a native scrolling surface and project captures")
        }
        let lastID = ProjectWorkspaceItem.capture(last).id
        try expect(list.logicalRowIDs.count > wideRows && wideRows > 1, "Bubble adapts to available width regardless of the stored Classic list preference")
        try await checkToolbar(in: view)
        try await scrollToStart(view)
        let viewport = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
        let selectID = "project-select-" + lastID
        try expect(!nodes(in: view).contains { $0.identifier == selectID && viewport.intersects($0.frame) },
                   "The oldest Bubble is initially below the visible compact stack")
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        reveal(list.logicalRowIDs.count - 1, in: list)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await settle(view)
        let choose = try await find(selectID, in: view)
        try expect(viewport.intersects(choose.interactionFrame) && choose.press(), "Scrolling reveals an actionable selector on the oldest card")
        try await settle(view)
        try expect(state.projectPresentation[project]?.selectedIDs.contains(lastID) == true,
                   "Selecting a previously hidden Bubble updates the project's actual selection")
        state.projectPresentation[project] = previous
        window.setContentSize(originalSize)
        try await settle(view)
        try await scrollToStart(view)
    }

    private static func checkToolbar(in view: NSView) async throws {
        guard let window = view.window else { throw failure("Project toolbar needs its fixture window") }
        let boundary = window.convertToScreen(view.bounds).insetBy(dx: -1, dy: -1)
        let menuIDs: Set<String> = ["project-filter-menu", "project-actions"]
        var controls: [ProjectWorkspaceAX] = []
        let identifiers = ["project-search", "project-filter-menu", "project-date-filter"]
            + (rounded ? [] : ["project-view-toggle"]) + ["project-open-folder", "project-export", "project-actions"]
        if rounded {
            try expect(!nodes(in: view).contains { $0.identifier == "project-view-toggle" || $0.label == "Show compact list" || $0.label == "Show preview grid" },
                       "Rounded workspaces offer the adaptive card stack without the Classic list/grid toggle")
        }
        for identifier in identifiers {
            _ = try await find(identifier, in: view)
            let matches = nodes(in: view).filter { $0.identifier == identifier }
            let diagnostic = matches.map {
                "\(type(of: $0.object)) [\($0.role)] AX=\(NSStringFromRect($0.frame)), hit=\(NSStringFromRect($0.interactionFrame)), actions=\($0.actions)"
            }.joined(separator: "; ")
            // An identifier may also reach an image descendant. Inspect the
            // actionable button rather than its decorative label.
            guard let control = matches.first(where: {
                ["AXButton", "AXMenuButton", "AXPopUpButton"].contains($0.role)
                    || $0.actions.contains("AXPress") || $0.actions.contains("AXShowMenu")
            }) else { throw failure("Toolbar \(identifier) has no actionable control: \(diagnostic)") }
            let frame = control.interactionFrame
            try expect(control.frame.width > 0 && control.frame.height > 0 && boundary.contains(control.frame)
                && frame.width > 0 && frame.height > 0 && boundary.contains(frame),
                "Toolbar control \(identifier) fits the \(Int(view.bounds.width))-point project: \(diagnostic)")
            if menuIDs.contains(identifier) {
                try expect(control.frame.width >= 32 && control.frame.height >= 32
                    && frame.width >= 32 && frame.height >= 32,
                    "Menu \(identifier) exposes its full 32-point pointer and accessibility targets: \(diagnostic)")
                try expect(control.actions.contains("AXPress") || control.actions.contains("AXShowMenu")
                    || control.object.responds(to: NSSelectorFromString("accessibilityPerformPress")),
                    "Native toolbar menu \(identifier) retains an accessible action: \(diagnostic)")
            } else {
                try expect(frame.width >= 24 && frame.height >= 24,
                    "Toolbar button \(identifier) retains a usable hit target: \(diagnostic)")
            }
            controls.append(control)
        }
        guard let export = controls.first(where: { $0.identifier == "project-export" }) else {
            throw failure("Toolbar has no export control")
        }
        // AX frames describe rendered controls. Native popup backing views
        // include an invisible left inset that is not a visible overlap.
        try expect(controls.allSatisfy { abs($0.frame.midY - export.frame.midY) <= 1 },
            "Search, filters, date, list/grid, export, and actions share one line at width \(Int(view.bounds.width))")
        guard let folder = controls.first(where: { $0.identifier == "project-open-folder" }),
              let precedingControl = controls.first(where: { $0.identifier == (rounded ? "project-date-filter" : "project-view-toggle") }) else {
            throw failure("The project toolbar needs its folder and adjacent view controls")
        }
        try expect(folder.label == "Open folder" && folder.frame.minX >= precedingControl.frame.maxX - 1
            && folder.frame.maxX <= export.frame.minX + 1,
            "Open folder is positioned between view controls and export")
        try expect(!nodes(in: view).contains {
            ["project-selection-count", "project-select-all"].contains($0.identifier ?? "")
        }, "The project has no persistent count or Select all row")
        let horizontal = controls.map(\.frame).sorted { $0.minX < $1.minX }
        try expect(zip(horizontal, horizontal.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
            "The single project toolbar has distinct, nonoverlapping controls")
        try expect(!nodes(in: view).contains {
            ["project-sort-order", "project-sort-custom", "project-sort-newest", "project-reorder-selection"].contains($0.identifier ?? "")
                || $0.label == "My order" || $0.label == "Reorder selected items"
        }, "Project sorting and selection expose no manual-order controls")
    }

    private static func nativeViews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { nativeViews(in: $0) }
    }

    private static func dragSource(label: String, in view: NSView) async throws -> NativeContentDragView {
        for _ in 0..<6 {
            if let source = nativeViews(in: view).compactMap({ $0 as? NativeContentDragView })
                .first(where: { $0.dragLabel == label && !$0.isHiddenOrHasHiddenAncestor
                    && $0.bounds.width > 0 && $0.bounds.height > 0 }) { return source }
            try await settle(view)
        }
        throw failure("No rendered native project drag surface for \(label)")
    }

    private static func checkNativeProjectDrag(in view: NSView, label: String, expected: [ProjectWorkspaceItem],
                                               store: CaptureStore) async throws {
        let source = try await dragSource(label: label, in: view)
        // This is the closure installed by the production project card and
        // workspace, rather than a second implementation of their selection.
        let writers = try source.items()
        defer { source.onEnd() }
        let pasteboard = NSPasteboard(name: .init("DaBin.ProjectCardDragQA.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        try expect(writers.count == expected.count, "Rendered project drag supplies one native writer per checked capture or live note")
        let marker = NSPasteboard.PasteboardType("com.dabin.project-item-order")
        let marked = writers.filter { $0.writableTypes(for: pasteboard).contains(marker) }
        try expect(marked.isEmpty,
            "Newest-first project drags contain public item payloads without a manual-reorder marker")
        for (writer, item) in zip(writers, expected) {
            switch item {
            case .capture(let capture):
                let identity = writer.pasteboardPropertyList(forType: ExplorerTransfer.pasteboardType) as? Data
                try expect(identity.flatMap { try? ExplorerTransfer.decodeIDs($0) } == [capture.id],
                    "A selected project capture keeps its identity in visible order")
            case .note:
                try expect(!writer.writableTypes(for: pasteboard).contains(ExplorerTransfer.pasteboardType),
                    "Live project notes remain their own text drag item rather than a fabricated capture")
            }
        }
        try expect(pasteboard.writeObjects(writers), "macOS accepts the actual project card's mixed drag payload")
        let transferred = pasteboard.pasteboardItems ?? []
        try expect(transferred.count == expected.count, "A project selection remains distinct native drag items after pasteboard serialization")
        for (output, item) in zip(transferred, expected) {
            switch item {
            case .capture(let capture):
                if let original = store.managedURL(for: capture) {
                    guard let raw = output.string(forType: .fileURL), let snapshot = URL(string: raw), snapshot.isFileURL else {
                        throw failure("Project file drag must expose a real native snapshot file URL")
                    }
                    let attributes = try FileManager.default.attributesOfItem(atPath: snapshot.path)
                    let values = try snapshot.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey])
                    try expect(snapshot.standardizedFileURL != original.standardizedFileURL
                        && snapshot.resolvingSymlinksInPath() != original.resolvingSymlinksInPath()
                        && attributes[.type] as? FileAttributeType == .typeRegular
                        && values.isRegularFile == true && values.isSymbolicLink != true && values.isAliasFile != true,
                        "Project file drags retain independent regular, nonalias snapshot URLs in visible selection order")
                    try expect(snapshot.lastPathComponent == (capture.originalFilename ?? original.lastPathComponent)
                        && snapshot.lastPathComponent.utf8.count <= 255,
                        "Project drag snapshot preserves its safe recognizable original fixture filename")
                    try expect(try Data(contentsOf: snapshot) == Data(contentsOf: original),
                        "Project file drag snapshot preserves the exact saved original bytes")
                    if capture.kind == .image {
                        try expect(output.data(forType: .png) == (try Data(contentsOf: original)),
                            "A project image drag exposes its exact saved PNG bytes to native image receivers")
                    }
                } else {
                    try expect(output.string(forType: .string) == (capture.originalText ?? capture.title),
                        "Project capture drag preserves exact original text")
                }
            case .note(let note):
                try expect(output.string(forType: .string) == note.text,
                    "Project live-note drag preserves exact full note text and its visible position")
                try expect(output.data(forType: .rtfd) == note.richTextRTFD,
                    "The rendered project drag preserves exact rich note bytes as well as its plain fallback")
            }
        }
        try expect(source.activeSession == nil, "Inspecting a production drag payload does not start a session or open another application")
    }


    private static func press(_ identifier: String, in view: NSView, message: String) async throws {
        let node = try await find(identifier, in: view)
        try expect(node.press(), message)
    }

    private static func calendarPopover() -> (window: NSWindow, content: NSView)? {
        for window in NSApp.windows where window.isVisible {
            guard let content = window.contentView,
                  nodes(in: content).contains(where: { $0.identifier == "project-date-picker" }) else { continue }
            return (window, content)
        }
        return nil
    }

    private static func openCalendar(_ host: NSView) async throws -> (window: NSWindow, content: NSView) {
        try await press("project-date-filter", in: host, message: "Project calendar opens through its native toolbar button")
        for _ in 0..<8 {
            if let popup = calendarPopover() {
                try expect(popup.window !== host.window,
                    "Project dates use a separate anchored calendar popover in every workspace style")
                try await settle(popup.content)
                return popup
            }
            try await settle(host)
        }
        throw failure("Project date button did not open its real calendar popover")
    }

    private static func chooseCalendarAction(_ identifier: String, in host: NSView) async throws {
        let popup = try await openCalendar(host)
        try await press(identifier, in: popup.content, message: "Calendar \(identifier) performs its real selection action")
        for _ in 0..<8 where calendarPopover() != nil { try await settle(host) }
        try expect(calendarPopover() == nil, "A project date selection dismisses its calendar immediately")
        try await settle(host)
    }

    private static func checkCalendarGeometry(_ popup: (window: NSWindow, content: NSView)) async throws {
        let picker = try await find("project-date-picker", in: popup.content)
        try expect(picker.frame.width > 0 && picker.frame.width <= 316 && picker.frame.height <= 440,
            "Project calendar stays compact: \(picker.frame)")
        let day = try await find("project-date-mode-day", in: popup.content)
        let week = try await find("project-date-mode-week", in: popup.content)
        try expect(abs(day.frame.midY - week.frame.midY) <= 1 && day.frame.maxX <= week.frame.minX + 1,
            "Day and Week share a distinct aligned mode row")
        for identifier in ["project-date-mode-day", "project-date-mode-week", "project-calendar-prev",
                           "project-calendar-next", "project-date-any", "project-date-today", "project-date-this-week"] {
            let control = try await find(identifier, in: popup.content)
            let frame = control.interactionFrame
            try expect(frame.width >= 24 && frame.height >= 24
                && popup.window.frame.insetBy(dx: -1, dy: -1).contains(frame),
                "Calendar control \(identifier) has a visible usable hit target: \(frame)")
        }
        let days = nodes(in: popup.content).filter {
            $0.identifier?.hasPrefix("project-calendar-day-") == true && $0.role == "AXButton"
        }
        try expect(days.count >= 28 && days.count <= 42, "The calendar exposes one bounded month of individual date buttons")
        try expect(days.allSatisfy { $0.interactionFrame.width >= 24 && $0.interactionFrame.height >= 24
            && popup.window.frame.insetBy(dx: -1, dy: -1).contains($0.interactionFrame) },
            "Every calendar date remains a reachable native button inside its compact popover")
    }

    private static func clearSelection(in view: NSView, state: AppState, project: String) async throws {
        guard let clear = nodes(in: view).first(where: { $0.label == "Clear selection" }) else {
            throw failure("Selection needs an accessible clear action")
        }
        try expect(clear.press(), "Clear selection performs its real accessibility action")
        try await settle(view)
        try expect(state.projectPresentation[project]?.selectedIDs.isEmpty == true,
                   "Clear selection removes all checked items")
        try await checkExportAction(in: view)
    }

    private static func checkNativeRows(_ view: NSView, itemCount: Int) throws -> Int {
        guard let column = column(in: view) else { throw failure("Project grid needs its native lazy viewport") }
        let materialized = realizedRowCount(column)
        try expect(column.logicalRowIDs.count >= (itemCount + 5) / 6,
                   "The grid retains every logical item in bounded card rows")
        try expect(materialized > 0 && materialized < 50 && materialized < column.logicalRowIDs.count / 2,
                   "Project grid materializes only bounded groups: \(materialized) of \(column.logicalRowIDs.count) rows")
        print("ROWS: project grid logical=\(column.logicalRowIDs.count), materialized=\(materialized)")
        return materialized
    }

    /// Verify the actual logical layout and both physical ends after a large
    /// filter/reset. Native markers report only views SwiftUI materialized.
    private static func checkRestoredRowEdges(_ view: NSView, orderedIDs: [String], columns: Int) async throws {
        guard let column = column(in: view), let scroll = column.scrollView else {
            throw failure("Restored project needs its native lazy scroll view")
        }
        let expectedRows = (orderedIDs.count + columns - 1) / columns
        try expect(column.logicalRowIDs.count == expectedRows,
                   "Restored project has exactly \(expectedRows) logical rows, got \(column.logicalRowIDs.count)")
        for index in [0, expectedRows - 1] {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            reveal(index, in: column)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await settle(view)
            let remainder = orderedIDs.count % columns
            let leadingCount = remainder == 0 ? columns : remainder
            let expected = index == 0 ? Set(orderedIDs.prefix(leadingCount)) : Set(orderedIDs.suffix(columns))
            let frames = column.materializedRows
            guard let target = frames[column.logicalRowIDs[index]] else {
                throw failure("Restored logical row \(index) did not materialize through the semantic scroll binding")
            }
            let actual = Set(frames.filter { abs($0.value.minY - target.minY) <= 0.5 }.map(\.key))
            try expect(actual == expected,
                       "Restored native row \(index) contains exactly its expected newest-first identities: \(actual)")
            try expect(target.intersects(scroll.contentView.bounds), "The requested edge is physically visible in the native clip")
        }
        try await scrollToStart(view)
    }

    /// Measure the actual native clip and accessibility hit regions. A leading
    /// partial row has one full-width column and mirrors its position in RTL.
    private static func checkColumnGeometry(_ view: NSView, orderedIDs: [String],
                                            columns: Int, direction: LayoutDirection) async throws {
        guard let column = column(in: view), let window = view.window, let scroll = column.scrollView else {
            throw failure("Column geometry needs the real native scroll view and window")
        }
        let leadingCount = orderedIDs.count % columns == 0 ? columns : orderedIDs.count % columns
        let groups = [Array(orderedIDs.prefix(leadingCount)), Array(orderedIDs.dropFirst(leadingCount).prefix(columns))]
        var measuredColumnWidth: CGFloat?
        for (index, ids) in groups.enumerated() {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            reveal(index, in: column)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await settle(view)
            let clipFrame = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
            let usable = clipFrame.insetBy(dx: 16, dy: 0)
            let columnWidth = (usable.width - CGFloat(columns - 1) * 12) / CGFloat(columns)
            let visibleNodes = nodes(in: view)
            for (itemColumn, id) in ids.enumerated() {
                guard column.materializedRows[id] != nil,
                      let card = visibleNodes.first(where: { $0.identifier == "project-card-" + id && $0.frame.width > 0 }),
                      let open = visibleNodes.first(where: { $0.identifier == "project-details-" + id }),
                      let selection = visibleNodes.first(where: { $0.identifier == "project-select-" + id }) else {
                    throw failure("Column geometry needs materialized card, Open and selection for \(id)")
                }
                let offset = CGFloat(itemColumn) * (columnWidth + 12)
                let expectedX = direction == .rightToLeft ? usable.maxX - columnWidth - offset : usable.minX + offset
                try expect(abs(card.frame.width - columnWidth) <= 1 && abs(card.frame.minX - expectedX) <= 1,
                    "\(direction) row \(index) card \(itemColumn) fills its equal column: card=\(card.frame), clip=\(clipFrame), expectedWidth=\(columnWidth), expectedX=\(expectedX)")
                try expect(card.frame.insetBy(dx: -1, dy: -1).contains(open.interactionFrame)
                    && card.frame.insetBy(dx: -1, dy: -1).contains(selection.interactionFrame)
                    && selection.interactionFrame.width >= 32 && selection.interactionFrame.height >= 32,
                    "\(direction) card Open and selection targets remain reachable inside their column")
                if let measuredColumnWidth {
                    try expect(abs(card.frame.width - measuredColumnWidth) <= 1,
                        "A partial row uses the same card width as the next full row in \(direction)")
                } else { measuredColumnWidth = card.frame.width }
            }
        }
        try await scrollToStart(view)
    }

    private static func fixturePNG() throws -> Data {
        guard let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 2_400,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Could not allocate synthetic preview")
        }
        context.setFillColor(CGColor(red: 0.16, green: 0.66, blue: 0.82, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        context.setFillColor(CGColor(red: 0.92, green: 0.66, blue: 0.18, alpha: 1))
        context.fill(CGRect(x: 35, y: 35, width: 200, height: 200))
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw failure("Could not encode synthetic preview")
        }
        return data
    }

    // The high-zoom card moves its text beneath the image. Measure the ink in
    // one rendered line; the total height of a wrapping button can shrink.
    private static func renderedLineHeight(_ frame: CGRect, in host: NSView) throws -> CGFloat {
        guard let window = host.window else { throw failure("The title must belong to its fixture window") }
        let rect = host.convert(window.convertFromScreen(frame), from: nil).intersection(host.bounds).integral
        guard !rect.isEmpty, let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else {
            throw failure("Cannot read the rendered fixture title")
        }
        host.cacheDisplay(in: rect, to: bitmap)
        var run = 0, longest = 0
        for y in 0..<bitmap.pixelsHigh {
            var ink = 0
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if max(color.redComponent, color.greenComponent, color.blueComponent) < 0.42 {
                    ink += 1
                    if ink >= 3 { break }
                }
            }
            run = ink >= 3 ? run + 1 : 0
            longest = max(longest, run)
        }
        guard longest > 0 else { throw failure("No readable ink inside the title's own frame") }
        return CGFloat(longest) * rect.height / CGFloat(bitmap.pixelsHigh)
    }

    private static func saveFixtureImage(_ view: NSView, filename: String, directory: URL) throws {
        let bounds = view.bounds.integral
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
            pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw failure("Could not allocate project fixture screenshot")
        }
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw failure("Could not encode project fixture screenshot")
        }
        let destination = directory.appendingPathComponent(filename)
        try png.write(to: destination, options: .atomic)
        print("FIXTURE: \(destination.path)")
    }

    private static func checkScrolledInsertions(_ view: NSView, state: AppState, project: String,
                                                imageID: UUID, existingCount: Int) async throws -> Int {
        // The old saved manual order stays on disk. Arriving captures still
        // prepend in newest-first order without rebuilding every full grid row.
        state.openLibrary()
        try await settle(view)
        guard let table = column(in: view), let scroll = table.scrollView else {
            throw failure("Default project order needs its native column viewport")
        }
        let maximumY = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
        try expect(maximumY > 500, "The synthetic archive provides a genuinely scrollable viewport")
        // A user scroll cancels pending semantic navigation. Editing clip
        // bounds alone does not deliver that native input signal.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: maximumY * 0.5))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await settle(view)
        // Direct programmatic clip changes remain supported when no gesture
        // or semantic navigation owns the viewport. Keep this separate from
        // the user-input cancellation above rather than relabeling every
        // native bounds change as a gesture.
        let directOffset = scroll.contentView.bounds.minY + 7
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: directOffset))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle(view)
        try expect(abs(scroll.contentView.bounds.minY - directOffset) <= 0.5,
                   "An idle direct programmatic clip adjustment retains its exact seven-point offset")
        let viewport = view.window!.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        let anchor = nodes(in: view).first(where: {
            ($0.identifier?.hasPrefix("project-preview-capture:") == true
                || $0.identifier?.hasPrefix("project-details-capture:") == true)
                && $0.isEnabled && $0.supportsAccessiblePress
                && $0.interactionFrame.width >= 32 && $0.interactionFrame.height >= 32
                && viewport.contains($0.interactionFrame)
        })
        guard let anchor, let identifier = anchor.identifier else { throw failure("No fully visible capture anchor in the scrolled project") }
        let initialFrame = anchor.frame
        var maximumRows = try checkNativeRows(view, itemCount: existingCount)
        for index in 0..<4 {
            let publications = ProjectPresentationPublicationTrace(state: state, project: project)
            _ = try state.store.createNote(text: "Fictional arriving automatic capture \(index)",
                at: Date().addingTimeInterval(Double(index)), projectName: project)
            try await settle(view)
            publications.stop()
            try expect(!zip(publications.snapshots, publications.snapshots.dropFirst()).contains { $0 == $1 },
                "An arrival with still-valid checked identities does not republish an identical project presentation")
            guard let currentTable = self.column(in: view), currentTable === table,
                  let current = nodes(in: view).first(where: { $0.identifier == identifier }) else {
                throw failure("Arrival \(index) replaced the native column or recycled the visible anchor")
            }
            let viewport = table.window!.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            try expect(viewport.intersects(current.frame), "Arriving capture \(index) keeps the same card visible")
            try expect(abs(current.frame.minY - initialFrame.minY) <= 2,
                       "Arriving capture \(index) preserves the scrolled card position: \(current.frame.minY) vs \(initialFrame.minY)")
            maximumRows = max(maximumRows, try checkNativeRows(view, itemCount: existingCount + index + 1))
        }
        try expect(state.store.captures.contains { $0.id == imageID }, "Automatic-style insertions retain the existing saved image")
        return maximumRows
    }

    private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }

    /// BoardView supplies this host in the app. Exercise the inline Bubble
    /// panel's own accessibility descendants, never an overlapping grid button
    /// or an artificial NSMenu assembled from production action names.
    private static func bubbleMenuButtons(_ panel: ProjectWorkspaceAX) -> [ProjectWorkspaceAX] {
        var visited = Set<ObjectIdentifier>()
        var buttons: [ProjectWorkspaceAX] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 40, let object = value as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ProjectWorkspaceAX(object: object)
            if node.role == "AXButton" { buttons.append(node) }
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(panel.object, depth: 0)
        return buttons
    }

    private static func openBubbleMenu(_ host: NSView, id: String, containing title: String) async throws
        -> (trigger: ProjectWorkspaceAX, panel: ProjectWorkspaceAX, buttons: [ProjectWorkspaceAX]) {
        try expect(!nodes(in: host).contains { $0.identifier == "bubble-action-menu" },
            "Opening \(id) starts with no lingering Bubble action menu")
        let trigger = try await find(id, in: host)
        try expect(trigger.isEnabled && trigger.press(), "Bubble \(id) opens through its real accessible trigger")
        let panel = try await find("bubble-action-menu", in: host)
        let buttons = bubbleMenuButtons(panel)
        try expect(buttons.contains { $0.label == title },
            "Bubble \(id) exposes the requested real action \(title); observed: \(buttons.map(\.label))")
        return (trigger, panel, buttons)
    }

    private static func menuTitles(_ host: NSView, id: String, containing title: String) async throws -> [String] {
        guard rounded else { return menuItems(try await nativeMenu(host, id: id, containing: title)).map(\.title) }
        let menu = try await openBubbleMenu(host, id: id, containing: title)
        let titles = menu.buttons.map(\.label)
        try expect(menu.trigger.press(), "The Bubble \(id) trigger dismisses its inspection-only menu")
        try await settle(host)
        try expect(!nodes(in: host).contains { $0.identifier == "bubble-action-menu" },
            "Inspecting \(id) leaves no menu open and dispatches no action")
        return titles
    }

    private static func nativeMenu(_ host: NSView, id: String, containing title: String) async throws -> NSMenu {
        let target = try await find(id, in: host), tracking = ProjectMenuTracking(window: host.window)
        let center = NotificationCenter.default
        let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.began(menu) }
        }
        let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { notification in
            guard let menu = notification.object as? NSMenu else { return }
            MainActor.assumeIsolated { tracking.didEnd(menu) }
        }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { tracking.cancel() } }
        RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); center.removeObserver(began); center.removeObserver(ended) }
        // Modern SwiftUI AXMenuButton actions remain available even when
        // the legacy AXActionNames array is empty on this macOS version.
        var accepted = target.showMenu()
        if !accepted && tracking.menus.isEmpty { accepted = target.press() }
        if !accepted && tracking.menus.isEmpty {
            guard let window = host.window else { throw NSError(domain: "ProjectWorkspaceViewTests", code: 8) }
            let frame = target.interactionFrame, point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            try expect(frame.width > 0 && frame.height > 0 && window.convertToScreen(host.bounds).insetBy(dx: -1, dy: -1).contains(frame), "Menu fits its fixture window: \(frame)")
            let timestamp = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
                throw NSError(domain: "ProjectWorkspaceViewTests", code: 9)
            }
            NSApp.postEvent(up, atStart: true); window.sendEvent(down)
            // Tracking may have consumed our posted release. Leave any unrelated
            // AppKit menu-window release in its own event queue.
            if let next = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: false),
               next.windowNumber == window.windowNumber, next.eventNumber == up.eventNumber, next.timestamp == up.timestamp,
               let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                window.sendEvent(remaining)
            }
        }
        try await settle(host)
        guard let menu = tracking.menus.first(where: { menuItems($0).contains { $0.title == title } }) else {
            throw NSError(domain: "ProjectWorkspaceViewTests", code: 10,
                userInfo: [NSLocalizedDescriptionKey: "\(id) must expose the real native menu containing \(title); "
                    + "actionAccepted=\(accepted), timedOut=\(tracking.timedOut), target=\(type(of: target.object)), "
                    + "legacyActions=\(target.actions), observedMenus="
                    + tracking.menus.map { menuItems($0).map(\.title).joined(separator: " | ") }.joined(separator: "; ")])
        }
        try expect(!tracking.timedOut && tracking.ended.contains(ObjectIdentifier(menu)), "Actual \(id) menu closes before item dispatch")
        return menu
    }
    private static func selectMenu(_ host: NSView, id: String, title: String) async throws {
        let previousStage = diagnosticStage, previousAction = diagnosticMenuAction
        defer { diagnosticStage = previousStage; diagnosticMenuAction = previousAction }
        diagnosticStage = "menu:\(id):\(title):open"
        diagnosticMenuAction = nil
        if rounded {
            let menu = try await openBubbleMenu(host, id: id, containing: title)
            guard let item = menu.buttons.first(where: { $0.label == title }), let window = host.window else {
                throw failure("Bubble \(id) needs its actual \(title) action in the fixture window")
            }
            try expect(item.isEnabled && item.supportsAccessiblePress && item.frame.width > 0 && item.frame.height > 0
                && menu.panel.frame.insetBy(dx: -1, dy: -1).contains(item.frame)
                && window.convertToScreen(host.bounds).insetBy(dx: -1, dy: -1).contains(item.interactionFrame),
                "Bubble menu destination \(title) remains visible, enabled and actionable inside its panel")
            diagnosticStage = "menu:\(id):\(title):dispatch"
            let actionStart = ContinuousClock.now
            try expect(item.press(), "Bubble menu destination \(title) performs its real accessibility action")
            diagnosticMenuAction = ContinuousClock.now - actionStart
            diagnosticStage = "menu:\(id):\(title):after-action"
            try await settle(host)
            try expect(!nodes(in: host).contains { $0.identifier == "bubble-action-menu" },
                "Selecting \(title) dismisses the Bubble action menu")
            return
        }
        let menu = try await nativeMenu(host, id: id, containing: title)
        guard let item = menuItems(menu).first(where: { $0.title == title }), let owner = item.menu else {
            throw NSError(domain: "ProjectWorkspaceViewTests", code: 11)
        }
        try expect(item.isEnabled && !item.isHidden && item.action != nil, "Native menu destination \(title) remains actionable")
        diagnosticStage = "menu:\(id):\(title):dispatch"
        let actionStart = ContinuousClock.now
        owner.performActionForItem(at: owner.index(of: item))
        diagnosticMenuAction = ContinuousClock.now - actionStart
        diagnosticStage = "menu:\(id):\(title):after-action"
        try await settle(host)
    }
    private static func scrollToStart(_ view: NSView) async throws {
        try await settle(view)
        guard let table = column(in: view), let scroll = table.scrollView else { throw failure("Missing native project table") }
        // A deliberate scroll must send the native live-scroll lifecycle;
        // otherwise the production arrival-protection coordinator correctly
        // restores its still-active insertion anchor over this programmatic move.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        reveal(0, in: table)
        scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await settle(view)
    }

    private static func checkResizeInvalidation() async throws {
        var browserModes: [Bool] = []
        var columnCounts: [Int] = []
        let split = ProjectBrowserSplit { expanded in
            let _ = browserModes.append(expanded)
            ProjectGridColumns(compact: false) { columns in
                let _ = columnCounts.append(columns)
                Color.clear
            }
        } inspector: { _ in Color.clear }
        let host = NSHostingView(rootView: split)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        let window = ProjectWorkspaceFixtureWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 540, height: 420),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await settle(host)
        try expect(browserModes.last == false && columnCounts.last == 2,
                   "The starting project width displays two columns without an inspector")
        let initialBrowserCount = browserModes.count, initialGridCount = columnCounts.count
        for delta in 1...24 {
            window.setContentSize(CGSize(width: 540 + delta, height: 420 + delta))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(4))
        }
        try await settle(host)
        try expect(browserModes.count == initialBrowserCount && columnCounts.count == initialGridCount,
                   "24 distinct sizes inside one column range perform no browser or project-grid rebuilds; " +
                   "observed \(browserModes.count - initialBrowserCount) and \(columnCounts.count - initialGridCount)")
        window.setContentSize(CGSize(width: 701, height: 444))
        try await settle(host)
        try expect(browserModes.last == true && columnCounts.last == 1,
                   "Opening the inspector regroups the retained grid using its actual pane width")
        window.setContentSize(CGSize(width: 700, height: 444))
        try await settle(host)
        try expect(browserModes.last == false && columnCounts.last == 2,
                   "Returning to the breakpoint restores the full two-column browser")
    }

    // SwiftUI can propagate a container identifier to its native descendants.
    // Match named actionable buttons only inside this isolated review host.
    private static func findExportReviewAction(_ title: String, in view: NSView) async throws -> ProjectWorkspaceAX {
        for _ in 0..<6 {
            if let node = nodes(in: view).first(where: {
                $0.role == "AXButton" && $0.supportsAccessiblePress
                    && ($0.label == title || $0.valueText == title)
                    && $0.frame.width > 0 && $0.frame.height > 0
            }) { return node }
            try await settle(view)
        }
        let buttons = nodes(in: view).filter { $0.role == "AXButton" }
        throw failure("Missing review action " + title + "; buttons: " + buttons.map {
            $0.label + " [" + $0.valueText + "] id=" + ($0.identifier ?? "nil")
        }.joined(separator: "; "))
    }

    /// Default fixtures use Orbit/Bubble. Keep an explicit Classic fixture:
    /// masking an icon's ink must not erase its native Menu label or identifier.
    private static func checkClassicProjectMenuAccessibility(state: AppState, project: String,
                                                             pasteboard: NSPasteboard, output: URL) async throws {
        let previousPresentation = state.projectPresentation[project]
        defer { state.projectPresentation[project] = previousPresentation }
        let host = NSHostingView(rootView: ProjectWorkspaceView(state: state, project: project, pasteboard: pasteboard,
            chooseExportDestination: { _ in nil }, reviewDocument: { $0 })
            .environment(\.daBinWorkspaceStyle, .classic).environment(\.daBinTooltipsEnabled, false)
            .preferredColorScheme(.light))
        host.sizingOptions = []
        let window = ProjectWorkspaceFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 380, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        for width: CGFloat in [380, 760] {
            window.setContentSize(NSSize(width: width, height: 600)); try await settle(host)
            for (id, expected, entry) in [("project-actions", "Project actions", "Project notes"),
                                          ("project-filter-menu", "Project item type: All", "Files")] {
                _ = try await find(id, in: host)
                let matches = nodes(in: host).filter { $0.identifier == id }
                let diagnostic = matches.map(\.labelMetadata)
                try JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys])
                    .write(to: output.appendingPathComponent("classic-" + id + "-" + String(Int(width)) + "-ax.json"))
                // SwiftUI propagates identifiers to decorative descendants. The
                // menu's real actionable object must own the spoken name.
                guard let action = matches.first(where: {
                    ["AXButton", "AXMenuButton", "AXPopUpButton"].contains($0.role)
                        || $0.actions.contains("AXPress") || $0.actions.contains("AXShowMenu")
                }) else { throw failure("Classic \(id) lacks an actionable menu: \(diagnostic)") }
                try expect(action.isEnabled && !action.label.isEmpty && action.label.hasPrefix(expected),
                    "Classic \(id) has an enabled action, spoken label and stable identifier at width \(Int(width)); AX=\(diagnostic)")
                let menu = try await nativeMenu(host, id: id, containing: entry)
                guard let item = menuItems(menu).first(where: { $0.title == entry }), let owner = item.menu else {
                    throw failure("Classic \(id) has no real \(entry) destination")
                }
                try expect(item.isEnabled && !item.isHidden && item.action != nil,
                    "Classic \(id) opens enabled real commands at width \(Int(width))")
                if id == "project-filter-menu" {
                    try expect(!menuItems(menu).contains { $0.title == "All" || $0.title == "Clear type filter" },
                        "Unfiltered Classic projects omit redundant All and Clear actions")
                    guard let unfilteredRows = column(in: host)?.logicalRowIDs, unfilteredRows.count > 1,
                          let image = state.activeCaptures.first(where: { $0.projectName == project && $0.kind == .image }) else {
                        throw failure("Classic filter QA needs its actual mixed project rows and image fixture")
                    }
                    owner.performActionForItem(at: owner.index(of: item))
                    try await settle(host)
                    _ = try await find("project-card-" + ProjectWorkspaceIdentity.capture(image.id), in: host)
                    try expect(state.projectPresentation[project]?.filterRawValue == "Files"
                        && column(in: host)?.logicalRowIDs.count == 1
                        && !nodes(in: host).contains { $0.identifier == "project-card-" + ProjectWorkspaceIdentity.note(project: project) },
                        "Classic Files applies to the real project rows, showing the image and excluding notes")
                    try expect(nodes(in: host).contains {
                        $0.identifier == id && ["AXButton", "AXMenuButton", "AXPopUpButton"].contains($0.role)
                            && $0.isEnabled && $0.label.hasPrefix("Project item type: Files")
                    }, "The Classic filter's spoken name follows the chosen type")
                    let filteredMenu = try await nativeMenu(host, id: id, containing: "Clear type filter")
                    guard let clear = menuItems(filteredMenu).first(where: { $0.title == "Clear type filter" }),
                          let clearOwner = clear.menu else {
                        throw failure("Filtered Classic projects must offer Clear type filter")
                    }
                    try expect(clear.isEnabled && !clear.isHidden && clear.action != nil,
                        "The conditional Classic clear action remains enabled and actionable")
                    clearOwner.performActionForItem(at: clearOwner.index(of: clear))
                    try await settle(host)
                    try expect(state.projectPresentation[project]?.filterRawValue == "All"
                        && column(in: host)?.logicalRowIDs == unfilteredRows,
                        "Clear type filter restores every original project row in the same order")
                    try expect(nodes(in: host).contains {
                        $0.identifier == id && ["AXButton", "AXMenuButton", "AXPopUpButton"].contains($0.role)
                            && $0.isEnabled && $0.label.hasPrefix("Project item type: All")
                    }, "Clearing restores the enabled Classic filter's All spoken name")
                }
            }
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: output.appendingPathComponent("project-classic-menu-\(Int(width)).png"))
            }
        }
    }

    private static func checkExportReview() async throws {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let window = ProjectWorkspaceFixtureWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 480, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // This fixture now precedes the main workspace fixture. Initialize the
        // process's virtual SwiftUI AX tree before looking up review controls.
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success, "Own-process accessibility activates for the isolated export review")
        var copied: String?, decisions: [Bool] = []
        let row = ExportReviewRow(id: "approved-reference", title: "Approved proposal", filename: "Proposal.txt",
            detail: "Reference details only · Historical file was not retained", approval: "Approved 19 November", problem: nil)
        let appearanceCases: [(String, ExportReviewAppearance)] = [
            ("orbit-light", ExportReviewAppearance(workspaceStyle: .orbit, accent: ThemeSettings.accentColor(for: "187F77"), colorScheme: .light)),
            ("bubble-dark", ExportReviewAppearance(workspaceStyle: .bubble, accent: ThemeSettings.accentColor(for: "DD6C90"), colorScheme: .dark)),
            ("classic-light", ExportReviewAppearance(workspaceStyle: .classic, accent: ThemeSettings.accentColor(for: "187F77"), colorScheme: .light))
        ]
        for (name, appearance) in appearanceCases {
          for width: CGFloat in [380, 760] {
            window.appearance = NSAppearance(named: appearance.colorScheme == .dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: 500))
            host.rootView = AnyView(ExportReviewContent(title: "Review export", scope: "Selected items · Fictional project",
                rows: [row], brief: "Exact reviewed brief", includedDetails: "Only Proposal.txt and the listed metadata.",
                copy: { copied = $0 }, finish: { decisions.append($0) }).modifier(appearance).id(name + String(Int(width))))
            try await settle(host)
            let confirm = try await findExportReviewAction("Export included items", in: host)
            let copy = try await findExportReviewAction("Copy brief", in: host)
            let cancel = try await findExportReviewAction("Cancel", in: host)
            try expect(confirm.isEnabled && confirm.frame.minX >= copy.frame.maxX - 1
                && confirm.frame.maxX <= window.frame.maxX + 1 && cancel.frame.maxX <= confirm.frame.minX + 1,
                "Export review keeps Copy, Cancel and Export separate within a \(Int(width))-point window")
            try expect(copy.press(), "Copy brief is available before export")
            try await settle(host)
            try expect(copied == "Exact reviewed brief" && decisions.isEmpty, "Copy uses the reviewed brief and does not export or close")
            if let output = ProcessInfo.processInfo.environment["DABIN_PROJECT_WORKSPACE_VIEW_QA_OUTPUT"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                let folder = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("export-review-" + name + "-" + String(Int(width)) + ".png"))
            }
          }
        }
        let blocked = ExportReviewRow(id: "missing-copy", title: "Missing proposal", filename: "Proposal.pdf",
            detail: "Saved copy", approval: "Approved 19 November", problem: "Saved copy unavailable.")
        host.rootView = AnyView(ExportReviewContent(title: "Review export", scope: "Selected items", rows: [blocked],
            brief: "Missing proposal", includedDetails: "The copy is unavailable.", copy: { copied = $0 }, finish: { decisions.append($0) }))
        try await settle(host)
        let confirm = try await findExportReviewAction("Export included items", in: host)
        try expect(!confirm.isEnabled, "A missing reviewed file disables incomplete ZIP export")
        let cancel = try await findExportReviewAction("Cancel", in: host)
        try expect(cancel.press(), "An unavailable-copy review remains cancellable")
        try expect(decisions == [false], "Cancelling an unavailable-copy review never accepts export")
        let liveReview = Task { @MainActor in
            try await ProjectExportReview.confirm(parent: window, title: "Cancellation fixture", scope: "Selected items",
                rows: [row], brief: "Fictional review", includedDetails: "Only the listed fictional item.",
                appearance: ExportReviewAppearance(workspaceStyle: .bubble, accent: ThemeSettings.accentColor(for: "DD6C90"), colorScheme: .dark))
        }
        for _ in 0..<40 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        try expect(window.attachedSheet != nil, "The real review sheet opens before its caller is cancelled")
        try expect(window.attachedSheet?.appearance?.name == .darkAqua,
                   "The actual AppKit export sheet receives the calling workspace's dark appearance")
        liveReview.cancel()
        var sheetCancelled = false
        do { _ = try await liveReview.value } catch is CancellationError { sheetCancelled = true }
        try expect(sheetCancelled && window.attachedSheet == nil,
            "Cancelling the caller closes only its review sheet and cannot return export acceptance")
    }

    private static func checkNonKeyExportReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinNonKeyExport-" + UUID().uuidString)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair(); try? FileManager.default.removeItem(at: root) }
        let capture = try store.createNote(text: "A fictional caption for an accessible export.", projectName: "Fictional export")
        let document = try ProjectWorkspaceExport.document(project: nil, captures: [capture], store: store, scope: .selection)
        let entries = [ShelfExportEntry(name: "Caption.txt", source: nil, text: capture.originalText)]
        let frame = NSRect(x: -20_000, y: -20_000, width: 480, height: 500)
        let workspace = DailyCapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        workspace.cameraStageDisplayFrame = frame
        workspace.isReleasedWhenClosed = false
        workspace.contentView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        workspace.orderBack(nil)
        defer { workspace.orderOut(nil); workspace.contentView = nil; workspace.close() }

        for fileOnly in [false, true] {
            workspace.resignKey()
            try expect(workspace.isVisible && !workspace.isKeyWindow && NSApp.keyWindow !== workspace
                       && NSApp.mainWindow !== workspace,
                       "The real nonactivating workspace is visible without key/main ownership")
            let review = Task { @MainActor in
                if fileOnly { return try await ProjectExportReview.files(entries, scope: "Fictional files") != nil }
                return try await ProjectExportReview.present(document) != nil
            }
            for _ in 0..<100 where workspace.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
            guard let sheet = workspace.attachedSheet else {
                review.cancel()
                _ = try? await review.value
                throw failure("Default export review did not find the visible non-key workspace")
            }
            try expect(sheet.sheetParent === workspace, "Default document and file review attach to the actual workspace")
            workspace.endSheet(sheet, returnCode: .cancel)
            let accepted = try await review.value
            try expect(!accepted && workspace.attachedSheet == nil,
                       "Cancelling the non-key workspace review releases its sheet without accepting an export")
        }

        let existing = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                               styleMask: [.titled], backing: .buffered, defer: false)
        existing.isReleasedWhenClosed = false
        workspace.beginSheet(existing, completionHandler: nil)
        defer { workspace.endSheet(existing); existing.close() }
        for fileOnly in [false, true] {
            var blocked = false
            do {
                if fileOnly { _ = try await ProjectExportReview.files(entries, scope: "Blocked fictional files") }
                else { _ = try await ProjectExportReview.present(document) }
            } catch ShelfExportError.failed { blocked = true }
            try expect(blocked && workspace.attachedSheet === existing,
                       "A real workspace sheet remains attached and blocks a second export review")
        }
    }

    private static func run() async throws {
        if CommandLine.arguments.contains("--final-reflow-only") {
            try await checkDeepFinalZoomReflow()
            return
        }
        try await checkExportReview()
        try await checkNonKeyExportReview()
        try await checkResizeInvalidation()
        try await checkBoundedColumnLifecycle()
        try await checkDeepFinalZoomReflow()
        let watchdog = DispatchWorkItem {
            FileHandle.standardError.write(Data("FAIL: Project workspace view QA exceeded 90 seconds\n".utf8))
            _exit(124)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 90, execute: watchdog)
        defer { watchdog.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinProjectWorkspaceViewQA-\(UUID().uuidString)")
        let suite = "DaBinProjectWorkspaceViewQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }

        let project = "Fictional launch kit"
        let at = Date(timeIntervalSince1970: 1_791_000_000), zone = TimeZone(secondsFromGMT: 0)!
        let seeded = (0..<1_000).map { index -> Capture in
            let capture = Capture(capturedAt: at.addingTimeInterval(-Double(index + 1)), timeZone: zone,
                kind: .text, originalText: "Fictional project note \(index). Retain this exact original.",
                title: "Fictional project note \(index)")
            capture.projectName = project
            return capture
        }
        let otherSeed = Capture(capturedAt: at, timeZone: zone, kind: .text,
            originalText: "Unrelated project must stay excluded", title: "Unrelated project")
        otherSeed.projectName = "Another fictional project"
        try CaptureRepository(root: root).save(seeded + [otherSeed])
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        guard let other = store.captures.first(where: { $0.id == otherSeed.id }) else { throw failure("Unrelated stored fixture missing") }
        let png = try fixturePNG()
        let image = try await store.importData(png, filename: "Fictional poster.png", at: at,
            timeZone: zone, projectName: project)
        guard let thumbnail = await PreviewService.writeThumbnail(png, root: root, id: image.id) else {
            throw failure("Could not write local synthetic thumbnail")
        }
        image.thumbnailRelativePath = thumbnail; image.previewState = "ready"
        try store.save(captures: [image])
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Project view QA must not read the clipboard") },
            sourceApplicationProvider: { nil })
        var openedFolders: [URL] = []
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectWorkspaceFixtureNotifications()),
            autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Project view QA must not write the clipboard") }),
            folderOpener: { openedFolders.append($0); return true })
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        state.libraryProject = project
        state.workspace.mode = .collection
        state.openLibrary()
        try state.workspace.setScratchpad(text: "Fictional editable project notes. No duplicate capture is needed.", project: project)
        guard let text = store.captures.first(where: { $0.id == seeded[0].id }) else { throw failure("Seeded note missing") }
        let imageID = ProjectWorkspaceIdentity.capture(image.id)
        let textID = ProjectWorkspaceIdentity.capture(text.id)
        let noteID = ProjectWorkspaceIdentity.note(project: project)
        // Pin the live note between the two newest captures, then restore a
        // conflicting legacy manual order. The UI must still
        // render, drag, copy, and export in newest-first order.
        var legacyWorkspace = state.workspace.snapshot
        legacyWorkspace.scratchpads[WorkspaceSnapshot.projectKey(project)]?.updatedAt = at.addingTimeInterval(-1.5)
        try state.workspace.save(legacyWorkspace)
        let initialOrder = Array(([imageID, textID, noteID]
            + seeded.dropFirst().map { ProjectWorkspaceIdentity.capture($0.id) }).reversed())
        try state.workspace.saveProjectItemOrder(initialOrder, project: project)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, try encoder.encode(CaptureSnapshot($0))) })
        let original = try originalBytes(store: store, capture: image)
        let fixtures = ProcessInfo.processInfo.environment["DABIN_PROJECT_WORKSPACE_VIEW_QA_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build/qa/project-workspace-view", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)

        let clipboard = NSPasteboard(name: .init("DaBin.ProjectActionsQA.\(UUID().uuidString)"))
        defer { clipboard.releaseGlobally() }
        try await checkClassicProjectMenuAccessibility(state: state, project: project,
                                                        pasteboard: clipboard, output: fixtures)
        var preparedExports: [ProjectWorkspaceExportDocument] = []
        var exportDestination: URL?
        let projectRoot = ProjectWorkspaceView(state: state, project: project, pasteboard: clipboard,
            chooseExportDestination: { document in preparedExports.append(document); return exportDestination },
            reviewDocument: { try await ProjectWorkspaceExport.prepareForReview($0).document })
            .daBinBubbleMenuHost()
            .coordinateSpace(.named(BubbleMenuCoordinateSpace.board))
            .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2).preferredColorScheme(.light)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
        let hosting = NSHostingView(rootView: projectRoot.environment(\.layoutDirection, .leftToRight))
        hosting.frame = CGRect(x: 0, y: 0, width: 1_080, height: 760)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        let window = ProjectWorkspaceFixtureWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 1_080, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil)
        try await settle(hosting)
        // SwiftUI constructs its virtual accessibility nodes lazily. This
        // own-process AX request enables the same tree used by the existing
        // Explorer card/keyboard regressions, without inspecting another app.
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success, "Own-process accessibility activates for the synthetic project window")
        try await settle(hosting)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow && !window.isMainWindow,
                   "Synthetic project window stays offscreen, non-key, and non-main")
        var maximumRows = try checkNativeRows(hosting, itemCount: 1_002)
        try expect(!nodes(in: hosting).contains {
            $0.frame.width > 0 && ($0.label == project || $0.label.contains("One place for your project"))
        }, "The project grid does not repeat the dropdown's project name or the removed tagline")
        try await checkToolbar(in: hosting)
        try saveFixtureImage(hosting, filename: "project-grid-wide@2x.png", directory: fixtures)

        try expect(state.projectPresentation[project]?.selectedIDs.isEmpty != false && initialOrder.count == 1_002,
                   "The project with 1,002 captures and notes opens without selecting any items")
        try await checkExportAction(in: hosting)
        _ = try await find("project-export", in: hosting).press()
        try await settle(hosting)
        try expect(preparedExports.isEmpty,
            "An empty selection cannot open the ZIP chooser or fall back to the whole project")
        try expect(!nodes(in: hosting).contains { $0.identifier == "project-make-tasks" && $0.frame.width > 0 },
                   "Bulk conversion controls remain hidden until selection")
        let filePreview = try await find("project-preview-" + imageID, in: hosting)
        let expectedPreviewHeight = rounded ? min(86, filePreview.frame.width / 1.5) : min(260, max(160, filePreview.frame.width * 0.67))
        try expect(filePreview.frame.width >= 32 && filePreview.frame.height >= (rounded ? 32 : 160)
            && abs(filePreview.frame.height - expectedPreviewHeight) < 1,
                   "Grid file preview leads with a bounded content area sized to two-thirds of its actual width: \(filePreview.frame)")
        let notePreview = try await find("project-details-" + noteID, in: hosting)
        try expect(notePreview.frame.width >= 32 && (32...80).contains(notePreview.frame.height),
                   "Live project notes use natural readable text height without an empty hero: \(notePreview.frame)")
        try expect(!nodes(in: hosting).contains { $0.identifier == "project-card-" + ProjectWorkspaceIdentity.capture(other.id) },
                   "Unrelated project is absent from the visible project board")
        try await press("project-select-" + imageID, in: hosting, message: "Image checkbox selects without opening its file")
        try await settle(hosting)
        try expect(state.projectPresentation[project]?.selectedIDs == [imageID], "First explicit checkbox selects exactly one item")
        try await checkExportAction(in: hosting, selectedCount: 1)
        try await press("project-select-" + textID, in: hosting, message: "Second checkbox adds a capture to selection")
        try await settle(hosting)
        try expect(state.projectPresentation[project]?.selectedIDs == [imageID, textID], "Project supports multi-selection without replacing the first item")
        for identifier in ["project-clear-selection", "project-copy-selected", "project-handoff-selected",
                           "project-make-tasks", "project-archive-selected", "project-delete-selected"] {
            let control = try await find(identifier, in: hosting)
            try expect(control.frame.width >= 32 && control.frame.height >= 32,
                       "The themed selection action has a 32-point target: \(identifier)")
        }
        try await press("project-handoff-selected", in: hosting, message: "Selected items open a handoff review")
        for _ in 0..<30 where window.attachedSheet?.contentView == nil { try await settle(hosting) }
        guard let handoff = window.attachedSheet?.contentView else { throw failure("Missing project handoff review") }
        for _ in 0..<30 where !nodes(in: handoff).contains(where: { $0.identifier == "handoff-file-" + image.id.uuidString }) {
            try await settle(handoff)
        }
        try expect(nodes(in: handoff).contains { $0.identifier == "handoff-file-" + image.id.uuidString }
            && nodes(in: handoff).contains { $0.identifier == "handoff-file-" + text.id.uuidString },
            "The handoff review contains the checked project items")
        try await press("ai-handoff-cancel", in: handoff, message: "Cancel returns to the selected project cards")
        for _ in 0..<20 where window.attachedSheet != nil { try await settle(hosting) }
        _ = try await find("project-make-tasks", in: hosting)
        try await checkExportAction(in: hosting, selectedCount: 2)
        try await press("project-export", in: hosting, message: "The same export action directly prepares the selected items")
        try await settle(hosting)
        try await waitForPreparedExportCount(1, actual: preparedExports.count)
        try expect(preparedExports.count == 1 && preparedExports.last?.scope == .selection
            && preparedExports.last?.itemCount == 2 && preparedExports.last?.notes == nil
            && Set(preparedExports.last?.items.map(\.id) ?? []) == Set([image.id, text.id]),
            "Selected export includes exactly the two checked captures, with no unselected live note")
        try expect(state.route == .library, "Selecting cards never opens capture details")
        try await press("project-select-" + noteID, in: hosting, message: "Live project notes can join a capture and image selection")
        try await settle(hosting)
        let liveNote = WorkspaceScratchpad(text: state.workspace.scratchpad(project: project),
            projectName: project, updatedAt: at.addingTimeInterval(-1.5))
        let selectedZIP = root.appendingPathComponent("Selected.zip")
        exportDestination = selectedZIP
        try await press("project-export", in: hosting,
            message: "Checked image, text and live notes export directly to one selected ZIP")
        try await waitForPreparedExportCount(2, actual: preparedExports.count)
        exportDestination = nil
        try expect(preparedExports.count == 2 && preparedExports.last?.scope == .selection
            && preparedExports.last?.itemCount == 3 && preparedExports.last?.notes == liveNote.text
            && Set(preparedExports.last?.items.map(\.id) ?? []) == Set([image.id, text.id]),
            "Native selected export prepares exactly the three checked items")
        guard let writtenSelection = preparedExports.last else { throw failure("Native selected ZIP document missing") }
        try await checkWrittenSelection(selectedZIP, in: hosting, document: writtenSelection,
            image: image, original: original, text: text, notes: liveNote.text, excluded: [seeded[1], other])
        try await checkNativeProjectDrag(in: hosting, label: image.title,
            expected: [.capture(image), .capture(text), .note(liveNote)], store: store)
        try await settle(hosting)
        try await clearSelection(in: hosting, state: state, project: project)
        try await checkExportAction(in: hosting)

        let actionTitles = try await menuTitles(hosting, id: "project-actions", containing: "Select all")
        try expect(!actionTitles.contains { ["Open folder", "Paste into project", "Add files…"].contains($0) },
                   "Project actions do not duplicate the folder or input controls")
        try await selectMenu(hosting, id: "project-actions", title: "Select all")
        try expect(state.projectPresentation[project]?.selectedIDs == Set(initialOrder), "Select all includes the complete project and live note, never other projects")
        try await checkExportAction(in: hosting, selectedCount: 1_002)
        try await press("project-export", in: hosting,
            message: "Explicitly selecting all exports all checked items through the selection-only button")
        try await settle(hosting)
        try await waitForPreparedExportCount(3, actual: preparedExports.count)
        try expect(preparedExports.count == 3 && preparedExports.last?.scope == .selection
            && preparedExports.last?.itemCount == 1_002 && preparedExports.last?.notes == liveNote.text
            && preparedExports.last?.items.prefix(2).map(\.id) == [image.id, text.id],
            "Select-all export retains newest-first order and live notes without changing its selection scope")
        try await checkToolbar(in: hosting)
        window.setContentSize(CGSize(width: 320, height: 760))
        try await settle(hosting)
        try await checkExportAction(in: hosting, selectedCount: 1_002)
        let narrowBoundary = window.convertToScreen(hosting.bounds)
        let narrowSelectedExport = try await find("project-export", in: hosting)
        try expect(narrowSelectedExport.frame.width > 0
            && narrowBoundary.insetBy(dx: -1, dy: -1).contains(narrowSelectedExport.frame),
            "Selected export stays visible in the 320-point project window: \(narrowSelectedExport.frame) in \(narrowBoundary)")
        try await checkToolbar(in: hosting)
        try saveFixtureImage(hosting, filename: "project-selected-narrow@2x.png", directory: fixtures)
        window.setContentSize(CGSize(width: 1_080, height: 760))
        try await settle(hosting)
        try await clearSelection(in: hosting, state: state, project: project)

        try await selectMenu(hosting, id: "project-filter-menu", title: "Files")
        _ = try await find("project-card-" + imageID, in: hosting)
        try expect(!nodes(in: hosting).contains { ["project-card-" + textID, "project-card-" + noteID].contains($0.identifier ?? "") },
                   "The Files filter shows the image and hides text and project notes")
        try await checkExportAction(in: hosting)
        _ = try await find("project-export", in: hosting).press()
        try await settle(hosting)
        try expect(preparedExports.count == 3,
            "Filtering without choosing any items cannot prepare an export")
        try await selectMenu(hosting, id: "project-actions", title: "Select all")
        try await settle(hosting)
        try expect(state.projectPresentation[project]?.selectedIDs == [imageID], "Filtered selection excludes hidden captures and notes")
        try await checkExportAction(in: hosting, selectedCount: 1)
        try await press("project-export", in: hosting, message: "Filtered selection uses the same clearly scoped export action")
        try await settle(hosting)
        try await waitForPreparedExportCount(4, actual: preparedExports.count)
        try expect(preparedExports.count == 4 && preparedExports.last?.scope == .selection
            && preparedExports.last?.itemCount == 1 && preparedExports.last?.items.first?.id == image.id
            && preparedExports.last?.notes == nil,
            "Filtered selected export contains the checked file and no hidden captures or notes")
        try await checkNativeProjectDrag(in: hosting, label: image.title,
            expected: [.capture(image)], store: store)
        try await selectMenu(hosting, id: "project-filter-menu", title: "Clear type filter")
        try expect(state.projectPresentation[project]?.selectedIDs.isEmpty == true, "Changing filters clears hidden selection")
        let unfilteredTitles = try await menuTitles(hosting, id: "project-filter-menu", containing: "Files")
        try expect(!unfilteredTitles.contains { $0 == "All" || $0 == "Clear type filter" },
            "The unfiltered project menu has no redundant All or permanent Clear choice")
        let retainedTypeDate = state.projectPresentation[project]?.selectedDateRange
        let retainedTypeProject = state.libraryProject, retainedTypeQuery = state.query
        let retainedTypeSource = state.workspace.sourceApplication
        try await selectMenu(hosting, id: "project-filter-menu", title: "Files")
        try await selectMenu(hosting, id: "project-filter-menu", title: "Files")
        try expect(state.projectPresentation[project]?.filterRawValue == "All"
            && state.projectPresentation[project]?.selectedDateRange == retainedTypeDate
            && state.libraryProject == retainedTypeProject && state.query == retainedTypeQuery
            && state.workspace.sourceApplication == retainedTypeSource,
            "Selecting the active project type again restores unfiltered items without changing date, project, words or source")
        try await checkExportAction(in: hosting)
        try await chooseCalendarAction("project-date-this-week", in: hosting)
        try expect(state.projectPresentation[project]?.selectedDateRange?.mode == .week
            && state.projectPresentation[project]?.dateFilter == .anytime,
            "The toolbar calendar applies the actual current calendar week without a hidden relative preset")
        try await checkToolbar(in: hosting)
        try await chooseCalendarAction("project-date-any", in: hosting)
        try expect(state.projectPresentation[project]?.dateFilter == .anytime
            && state.projectPresentation[project]?.selectedDateRange == nil,
            "The toolbar calendar restores the complete project date range")

        try await checkNativeProjectDrag(in: hosting, label: image.title, expected: [.capture(image)], store: store)
        // Filtering preserves the browsing viewport. Position this fixture at
        // its newest item before measuring every supported compact width.
        state.projectPresentation[project, default: ProjectNavigationPresentation()].viewport = nil
        try await scrollToStart(hosting)

        for width in [CGFloat(760), 400, 320, 1_080] {
            window.setContentSize(CGSize(width: width, height: 760))
            try await settle(hosting)
            let boundary = window.convertToScreen(hosting.bounds)
            for identifier in ["project-preview-" + imageID, "project-select-" + imageID,
                               "project-export", "project-actions", "project-search", "project-open-folder"] {
                let control = try await find(identifier, in: hosting)
                try expect(control.frame.width > 0 && control.frame.minX >= boundary.minX - 1
                    && control.frame.maxX <= boundary.maxX + 1,
                    "Project control \(identifier) fits width \(width): \(control.frame) in \(boundary)")
            }
            try await checkExportAction(in: hosting)
            try await checkToolbar(in: hosting)
            maximumRows = max(maximumRows, try checkNativeRows(hosting, itemCount: 1_002))
            if width == 320 { try saveFixtureImage(hosting, filename: "project-grid-narrow@2x.png", directory: fixtures) }
        }

        if rounded {
            try await checkBubbleStackNavigation(hosting, window: window, state: state, project: project)
        } else {
            let compactToggle = try await find("project-view-toggle", in: hosting)
            try expect(compactToggle.press(), "Compact view toggle is active")
            try await settle(hosting)
            let compactPreview = try await find("project-preview-" + imageID, in: hosting)
            let compactCard = try await find("project-card-" + imageID, in: hosting)
            let compactTitle = try await find("project-details-" + imageID, in: hosting)
            let compactReceipt = try await find("project-receipt-" + imageID, in: hosting)
            let compactSelection = try await find("project-select-" + imageID, in: hosting)
            let compactMore = try await find("project-more-" + imageID, in: hosting)
            let compactPreviewHeight = min(150, max(100, compactPreview.frame.width * 0.58))
            try expect(abs(compactPreview.frame.height - compactPreviewHeight) < 1 && compactPreview.frame.width >= 64
                && abs(compactPreview.frame.width - (compactCard.frame.width - 24)) < 2
                && compactCard.frame.insetBy(dx: -1, dy: -1).contains(compactPreview.frame),
                "Compact media fills its padded card width with a bounded content-first preview: \(compactPreview.frame) in \(compactCard.frame)")
            try expect(compactPreview.frame.minY >= compactTitle.frame.maxY - 1
                && compactTitle.frame.minY >= compactReceipt.frame.maxY - 1
                && !compactPreview.frame.intersects(compactSelection.frame)
                && !compactPreview.frame.intersects(compactMore.frame),
                "Compact media leads its title and receipt without covering selection or actions")
            try saveFixtureImage(hosting, filename: "project-compact-media@2x.png", directory: fixtures)
            maximumRows = max(maximumRows, try checkNativeRows(hosting, itemCount: 1_002))
            try await press("project-view-toggle", in: hosting, message: "Preview grid can be restored")
            try await settle(hosting)
        }

        // Empty card padding remains a mouse target without becoming a second
        // hidden keyboard button. Exercise the actual native event path.
        let priorSelection = state.projectPresentation[project]?.selectedIDs ?? []
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = []
        try await settle(hosting)
        let activations: [(NSEvent.ModifierFlags, Int)] = [(.command, 1), ([], 1), ([], 2)]
        var eventNumber = 1200
        for (modifiers, numberOfClicks) in activations {
            // The outer card is the stable AX container; SwiftUI can merge
            // its nested content container. Eight points lies inside the
            // rounded card's 12-point padding, below/left of its child controls.
            let card = try await find("project-card-" + textID, in: hosting)
            let screenPoint = NSPoint(x: card.frame.minX + 8, y: card.frame.minY + 8)
            var controls: [ProjectWorkspaceAX] = []
            for prefix in ["project-select-", "project-more-", "project-details-"] {
                controls.append(try await find(prefix + textID, in: hosting))
            }
            try expect(card.frame.width > 24 && card.frame.height > 24
                       && card.frame.contains(screenPoint)
                       && window.convertToScreen(hosting.bounds).contains(screenPoint)
                       && controls.allSatisfy { !$0.interactionFrame.contains(screenPoint) },
                       "The padding probe is visible inside the outer card and outside selection, menu and Open controls")
            let point = window.convertPoint(fromScreen: screenPoint)
            let dragSources = nodes(in: hosting).compactMap { $0.object as? NativeContentDragView }
            // Deliver the two clicks as one gesture. Looking up AX controls and
            // settling the inspector between its presses can exceed the user's
            // double-click interval. Each press and release has its own number.
            let timestamp = ProcessInfo.processInfo.systemUptime
            let interval = min(0.05, NSEvent.doubleClickInterval / 3)
            for clickCount in 1...numberOfClicks {
                let pressedAt = timestamp + Double(clickCount - 1) * interval
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: modifiers,
                    timestamp: pressedAt, windowNumber: window.windowNumber, context: nil,
                    eventNumber: eventNumber, clickCount: clickCount, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: modifiers,
                    timestamp: pressedAt + interval / 2, windowNumber: window.windowNumber, context: nil,
                    eventNumber: eventNumber + 1, clickCount: clickCount, pressure: 0)!
                eventNumber += 2
                try expect(!dragSources.contains { $0.acceptsContentDrag(down) },
                           "Empty card padding cannot accidentally exercise a content-drag surface")
                // Let the real application loop establish currentEvent. Direct
                // sendEvent calls from this async task can retain the previous
                // activation's modifiers/click count instead of this press.
                NSApp.postEvent(up, atStart: true)
                NSApp.postEvent(down, atStart: true)
                try await Task.sleep(for: .milliseconds(10))
            }
            try await settle(hosting)
            if modifiers.contains(.command) {
                try expect(state.route == .library && state.projectPresentation[project]?.selectedIDs == [textID],
                    "Command-clicking empty card padding selects exactly that item without opening it")
            } else if numberOfClicks == 1 {
                try expect(state.route == .library && state.projectPresentation[project]?.previewedItemID == textID
                    && state.projectPresentation[project]?.selectedIDs == [textID],
                    "A wide single click previews without navigating or changing the checked cards; route=\(state.route), preview=\(String(describing: state.projectPresentation[project]?.previewedItemID)), selected=\(String(describing: state.projectPresentation[project]?.selectedIDs)), expected=\(textID), modifiers=\(modifiers.rawValue), point=\(point), frame=\(card.frame)")
                _ = try await find("explorer-inspector-title", in: hosting)
            } else {
                try expect(state.route == .detail && state.selectedCapture?.id == text.id,
                    "Double-clicking the same project card opens its full detail")
                state.back(); try await settle(hosting)
            }
        }
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = priorSelection
        try await settle(hosting)
        // Text details are local navigation; never press a file/link opener in QA.
        let textPreview = try await find("project-details-" + textID, in: hosting)
        // An accessibility request is not a continuation of the prior mouse
        // gesture. Model its non-mouse event context before invoking AXPress.
        guard let accessibilityEvent = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0) else {
            throw failure("Could not create the accessibility activation context")
        }
        NSApp.postEvent(accessibilityEvent, atStart: true)
        try await settle(hosting)
        try expect(NSApp.currentEvent?.type != .leftMouseDown && NSApp.currentEvent?.type != .leftMouseUp,
            "AXPress uses a non-mouse activation context")
        try expect(textPreview.press(), "Text preview activates its real local navigation action")
        try await settle(hosting)
        try expect(state.route == .detail && state.selectedCapture?.id == text.id,
                   "Text preview opens the matching capture's details")

        maximumRows = max(maximumRows, try await checkScrolledInsertions(hosting, state: state,
            project: project, imageID: image.id, existingCount: 1_002))

        let after = try Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, try encoder.encode(CaptureSnapshot($0))) })
        try expect(before.allSatisfy { after[$0.key] == $0.value },
                   "Rendering, selecting and new arrivals preserve every preexisting original capture and receipt")
        try expect(after.count == before.count + 4, "Only the four explicitly inserted synthetic captures are added")
        try expect(try originalBytes(store: store, capture: image) == original,
                   "Project preview, resizing, and selection preserve original file bytes")
        maximumRows = max(maximumRows, try checkNativeRows(hosting, itemCount: 1_006))
        state.projectPresentation[project, default: ProjectNavigationPresentation()].viewport = nil
        try await scrollToStart(hosting)
        let actionsID = "project-more-" + imageID
        let itemTitles: [String]
        if rounded {
            let trigger = try await find(actionsID, in: hosting)
            try expect(trigger.press(), "Project card actions open with an accessible press")
            let menu = try await find("bubble-action-menu", in: hosting)
            var titles = bubbleMenuButtons(menu).map(\.label)
            for section in ["edit", "organize", "files"] {
                let branch = try await find("capture-menu-" + section + "-" + image.id.uuidString, in: hosting)
                try expect(branch.isEnabled && branch.press(), "The project menu opens its " + section + " actions")
                try await settle(hosting)
                let page = try await find("bubble-action-menu", in: hosting)
                let buttons = bubbleMenuButtons(page)
                if section == "files" {
                    let details = buttons.first { $0.label == "Open details" }
                    try expect(details?.isEnabled == true && details?.supportsAccessiblePress == true,
                        "File & details exposes the project detail action")
                }
                titles += buttons.map(\.label)
                guard let back = buttons.first(where: { $0.label == "Back to previous menu" }) else {
                    throw failure("The project menu section needs its Back action")
                }
                try expect(back.press(), "Return to the project item menu root")
                try await settle(hosting)
            }
            itemTitles = titles
            try expect(trigger.press(), "The same upper-right button dismisses the item menu")
            try await settle(hosting)
            try expect(!nodes(in: hosting).contains { $0.identifier == "bubble-action-menu" },
                "Dismissing item actions returns to the project grid")
        } else {
            let itemMenu = try await nativeMenu(hosting, id: actionsID, containing: "Open details")
            itemTitles = menuItems(itemMenu).map(\.title)
        }
        try expect(itemTitles.allSatisfy { !["Move earlier", "Move later", "My order"].contains($0) },
            "Item actions no longer offer manual reordering")
        try await checkExportAction(in: hosting)
        try await selectMenu(hosting, id: "project-actions", title: "Select all")
        try await settle(hosting)
        try await checkExportAction(in: hosting, selectedCount: 1_006)
        try await press("project-export", in: hosting, message: "Newest-first selected export includes checked arriving captures")
        try await settle(hosting)
        let arrivingIDs = store.captures.filter { $0.originalText?.hasPrefix("Fictional arriving automatic capture ") == true }
            .sorted { $0.capturedAt > $1.capturedAt }.map(\.id)
        try await waitForPreparedExportCount(5, actual: preparedExports.count)
        try expect(preparedExports.count == 5 && preparedExports.last?.scope == .selection
            && preparedExports.last?.itemCount == 1_006
            && preparedExports.last?.items.prefix(4).map(\.id) == arrivingIDs,
            "New arrivals precede older project captures despite the legacy saved manual order")
        try expect(state.workspace.snapshot.projectItemOrders?[WorkspaceSnapshot.projectKey(project)] == initialOrder,
            "Ignoring obsolete manual ordering preserves the legacy workspace data")

        // Every width exposes item types through one icon menu; an empty
        // combination offers one action to clear both type and date filtering.
        state.openLibrary()
        let restoredOrder = arrivingIDs.map { "capture:" + $0.uuidString }
            + [imageID, textID, noteID] + seeded.dropFirst().map { "capture:" + $0.id.uuidString }
        let restoredIDs = Set(restoredOrder)
        // Compact Bubble packs adjacent text captures in pairs. The four arrivals
        // precede one image, one isolated text capture, live notes, then the rest of the seed.
        let expectedNarrowRows = rounded ? (arrivingIDs.count + 1) / 2 + 3 + seeded.count / 2 : restoredIDs.count
        try expect(restoredOrder.count == 1_006 && restoredIDs.count == 1_006,
                   "The restoration oracle includes every original, arrival and live note exactly once")
        fputs("RANGE_RESTORE: narrowing 1006 selected items to 320 points\n", stderr)
        window.setContentSize(CGSize(width: 320, height: 760)); try await settle(hosting)
        try expect(column(in: hosting)?.logicalRowIDs.count == expectedNarrowRows
            && state.projectPresentation[project]?.selectedIDs == restoredIDs,
            "Before filtering, the narrow native column has the expected rows for all 1006 selected items")
        fputs("RANGE_RESTORE: selecting empty Tasks filter\n", stderr)
        let filterPublications = ProjectPresentationPublicationTrace(state: state, project: project)
        try await selectMenu(hosting, id: "project-filter-menu", title: "Tasks")
        filterPublications.stop()
        let filterChanges = zip(filterPublications.snapshots, filterPublications.snapshots.dropFirst())
            .filter { $0.filterRawValue != $1.filterRawValue }
        try expect(filterChanges.count == 1, "One native type selection publishes one complete filter transition")
        if let (previous, next) = filterChanges.first {
            var expected = previous
            expected.filterRawValue = "Tasks"; expected.selectedIDs.removeAll(); expected.selectionAnchor = nil
            try expect(next == expected,
                "The published Tasks snapshot already clears checked IDs and anchor while retaining viewport, focus and date state")
        }
        try expect(state.projectPresentation[project]?.filterRawValue == "Tasks", "Narrow native menu reaches the formerly hidden Tasks filter")
        try expect(column(in: hosting)?.logicalRowIDs.count == 1
            && state.projectPresentation[project]?.selectedIDs.isEmpty == true
            && state.projectPresentation[project]?.selectionAnchor == nil,
            "Empty Tasks has exactly its one empty-state row and removes every hidden selected identity and anchor")
        fputs("RANGE_RESTORE: resetting empty filter\n", stderr)
        let resetPublications = ProjectPresentationPublicationTrace(state: state, project: project)
        try await press("project-reset-filters", in: hosting, message: "Empty filtered project resets in one click")
        try await settle(hosting)
        resetPublications.stop()
        let resetChanges = zip(resetPublications.snapshots, resetPublications.snapshots.dropFirst())
            .filter { $0.filterRawValue != $1.filterRawValue }
        try expect(resetChanges.count == 1, "Reset publishes one complete type/date/selection transition")
        if let (previous, next) = resetChanges.first {
            var expected = previous
            expected.filterRawValue = "All"; expected.dateFilter = .anytime; expected.selectedDateRange = nil
            expected.selectedIDs.removeAll(); expected.selectionAnchor = nil
            try expect(next == expected, "The published reset snapshot preserves viewport and focused identity")
        }
        try expect(state.projectPresentation[project]?.filterRawValue == "All"
            && state.projectPresentation[project]?.dateFilter == .anytime
            && state.projectPresentation[project]?.selectedDateRange == nil, "Reset restores both All types and Any date")
        try expect(column(in: hosting)?.logicalRowIDs.count == expectedNarrowRows
            && state.projectPresentation[project]?.selectedIDs.isEmpty == true,
            "Reset restores every compact row without reviving hidden selection")
        try saveFixtureImage(hosting, filename: "project-filter-menu-narrow@2x.png", directory: fixtures)
        fputs("RANGE_RESTORE: restoring three columns beside the inspector\n", stderr)
        window.setContentSize(CGSize(width: 1_800, height: 760)); try await settle(hosting)
        try await checkRestoredRowEdges(hosting, orderedIDs: restoredOrder, columns: 3)
        try await checkColumnGeometry(hosting, orderedIDs: restoredOrder, columns: 3, direction: .leftToRight)
        hosting.rootView = projectRoot.environment(\.layoutDirection, .rightToLeft)
        try await settle(hosting)
        try await checkColumnGeometry(hosting, orderedIDs: restoredOrder, columns: 3, direction: .rightToLeft)
        hosting.rootView = projectRoot.environment(\.layoutDirection, .leftToRight)
        try await settle(hosting)
        try await selectMenu(hosting, id: "project-actions", title: "Select all")
        try await settle(hosting)
        try expect(state.projectPresentation[project]?.selectedIDs == restoredIDs
            && state.projectPresentation[project]?.selectionAnchor == restoredOrder.first,
            "Select all after empty/reset/resize includes the exact 1006 identities and newest anchor, excluding other projects")
        let exportsBeforeRestoration = preparedExports.count
        try await press("project-export", in: hosting, message: "Restored selection exports its full ordered membership")
        try await settle(hosting)
        try await waitForPreparedExportCount(exportsBeforeRestoration + 1, actual: preparedExports.count)
        try expect(preparedExports.count == exportsBeforeRestoration + 1
            && preparedExports.last?.scope == .selection
            && preparedExports.last?.orderedItemIDs == restoredOrder
            && preparedExports.last?.itemCount == 1_006
            && preparedExports.last?.notes == liveNote.text,
            "Restored export preserves exact newest-first order, every original and arrival, and the live project note")
        try await clearSelection(in: hosting, state: state, project: project)
        fputs("RANGE_RESTORE: exact rows, edge identities, selection and export verified\n", stderr)

        // Mixed copy actions execute the menu's real closures against a private
        // pasteboard. Their labels and output have the same selected scope.
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = [imageID, textID, noteID]
        try await settle(hosting)
        try await selectMenu(hosting, id: "project-actions", title: "Copy selected items")
        let copied = clipboard.pasteboardItems ?? []
        try expect(copied.count == 3 && copied[0].string(forType: .fileURL) == store.managedURL(for: image)?.absoluteString,
            "Mixed selected Copy retains its file, text and live note as three ordered items")
        try expect(copied[1].string(forType: .string) == text.originalText
            && copied[2].string(forType: .string) == state.workspace.scratchpad(project: project), "Copy retains exact text and live project notes")
        try expect(copied.allSatisfy { !$0.types.contains(ExplorerTransfer.pasteboardType) }, "Public Copy does not leak a local move identity")
        try await selectMenu(hosting, id: "project-actions", title: "Copy selection summary")
        let summary = clipboard.string(forType: .string) ?? ""
        try expect(summary.contains(project) && summary.contains(text.title) && summary.contains(image.title)
            && !summary.contains(other.originalText ?? "UNRELATED"), "Copy summary includes the selected project content and excludes unrelated captures")
        let checkedBeforeProjectExport = state.projectPresentation[project]?.selectedIDs
        let exportsBeforeProject = preparedExports.count
        try await selectMenu(hosting, id: "project-actions", title: "Export project as ZIP…")
        try await waitForPreparedExportCount(exportsBeforeProject + 1, actual: preparedExports.count)
        let complete = preparedExports.last
        let activeProjectIDs = Set(ProjectWorkspaceContents.captures(in: project, from: state.activeCaptures).map(\.id))
        try expect(complete?.scope == .project && Set(complete?.items.map(\.id) ?? []) == activeProjectIDs
            && complete?.notes == state.workspace.scratchpad(project: project)
            && state.projectPresentation[project]?.selectedIDs == checkedBeforeProjectExport,
            "The explicit project export includes the full active project without changing the checked cards")
        try await clearSelection(in: hosting, state: state, project: project)
        try await press("project-open-folder", in: hosting, message: "Open the folder directly from the project toolbar")
        try expect(openedFolders.count == 1 && openedFolders[0].path.hasPrefix(root.path), "Open folder resolves only the selected fictional project's local archive")

        // Both mode destinations retain project context and an actual history
        // return. The Board-level picker suite covers their rendered return UI.
        for (title, mode) in [("Clipboard view", WorkspaceMode.clipboard), ("Shelf view", WorkspaceMode.shelf)] {
            try await selectMenu(hosting, id: "project-actions", title: title)
            try expect(state.workspace.mode == mode && state.libraryProject == project, "Native \(title) keeps the selected project")
            state.back(); try await settle(hosting)
            try expect(state.route == .library && state.workspace.mode == .collection && state.libraryProject == project,
                "Back returns from \(title) to the same project collection")
        }
        try await selectMenu(hosting, id: "project-actions", title: "Project notes")
        guard let sheet = window.sheets.first, let noteHost = sheet.contentView else { throw failure("Project notes must open its own editable sheet") }
        try await settle(noteHost)
        try await press("project-notes-done", in: noteHost, message: "Project notes has a reachable Done return")
        try await settle(hosting)
        try expect(window.sheets.isEmpty && state.workspace.scratchpad(project: project) == liveNote.text,
            "Closing notes preserves the live project note without another capture")

        // Native conversion and immediate Undo preserve the same captures and
        // files. A later edit invalidates the receipt and hides a stale Undo.
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = [imageID, textID, noteID]
        try await settle(hosting)
        try await press("project-make-tasks", in: hosting, message: "Selected originals can become tasks in place")
        try await settle(hosting)
        try expect(image.isTask && text.isTask && state.workspace.scratchpad(project: project) == liveNote.text,
            "Conversion changes captures in place while live project notes remain notes")
        try await press("project-undo-tasks", in: hosting, message: "Native Undo restores task conversion")
        try await settle(hosting)
        let restoredOriginal = try originalBytes(store: store, capture: image)
        try expect(!image.isTask && !text.isTask && restoredOriginal == original,
            "Undo restores original capture types and exact file bytes")
        try await clearSelection(in: hosting, state: state, project: project)

        // Feed the production named-project drop receiver an explicit internal
        // drag identity, then invoke the newly reachable native Undo action.
        let provider = try ExplorerTransfer.itemProvider(for: other, store: store)
        try expect(state.explorerInput.receive([provider], project: project), "Named project accepts the internal drag payload")
        for _ in 0..<40 where state.explorerInput.isBusy { try await Task.sleep(for: .milliseconds(35)) }
        try await settle(hosting)
        try expect(other.projectName == project && state.explorerInput.canUndoMove, "Drop moves the same capture into the named project")
        try await press("project-undo-move", in: hosting, message: "Undo move is reachable in the destination named project")
        try await settle(hosting)
        try expect(other.projectName == "Another fictional project" && !state.explorerInput.canUndoMove,
            "Named-project Undo restores the source project without copying or deleting the capture")

        clipboard.clearContents(); try expect(clipboard.setString("Fictional native project paste", forType: .string), "Private paste fixture is prepared")
        let countBeforePaste = store.captures.count
        state.pasteClipboard(from: clipboard)
        for _ in 0..<40 where state.explorerInput.isBusy { try await Task.sleep(for: .milliseconds(35)) }
        try await settle(hosting)
        try expect(store.captures.count == countBeforePaste + 1
            && store.captures.contains { $0.originalText == "Fictional native project paste" && $0.projectName == project },
            "Native Paste imports exactly one new capture into the selected project")

        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = [textID]
        try await settle(hosting); try await press("project-make-tasks", in: hosting, message: "Single selected capture can become a task")
        try await settle(hosting)
        _ = try store.setTaskCompleted(text, completed: true)
        try await settle(hosting)
        try expect(!nodes(in: hosting).contains { $0.identifier == "project-undo-tasks" && $0.frame.width > 0 },
            "After later task edits the project hides an invalid conversion Undo instead of offering an action that must fail")
        try expect(!window.isKeyWindow && !window.isMainWindow, "Project menus and sheet returns stay inside the isolated fixture")
        let richDrag = NSMutableAttributedString(string: "Fictional formatted drag note", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 17)])
        richDrag.append(try RichNoteDocument.imageAttachment(data: original))
        let embeddedFile = FileWrapper(regularFileWithContents: Data("Exact fictional note attachment".utf8))
        embeddedFile.preferredFilename = "Drag attachment.txt"
        richDrag.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: embeddedFile)))
        let richDragNote = WorkspaceScratchpad(text: richDrag.string, projectName: project,
            updatedAt: image.capturedAt.addingTimeInterval(1), richTextRTFD: try RichNoteDocument.encode(richDrag))
        try state.workspace.setScratchpad(note: richDragNote)
        var richSelection = ProjectNavigationPresentation()
        richSelection.selectedIDs = [textID, noteID]
        state.projectPresentation[project] = richSelection
        try await settle(hosting)
        try await checkNativeProjectDrag(in: hosting, label: text.title,
            expected: [.note(richDragNote), .capture(text)], store: store)
        try await checkLiveZoomBrowser(fixtures: fixtures)
        try await checkCalendarFiltering(fixtures: fixtures)
        print("PASS: \(checks) project workspace UI checks; 1,000 synthetic text captures plus image and editable project note; retained-host live zoom, observable edits and replacement identities; native mixed-selection drag payloads on a private pasteboard; no personal archive, network, general clipboard or external opening. At most \(maximumRows) simultaneously materialized native rows.")
    }

    /// Exercise pending navigation and mutation ownership in the real grouped
    /// SwiftUI container, including cancellation before a deep row mounts.
    private static func checkBoundedColumnLifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinBoundedColumnQA-\(UUID())")
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { store.cancelArchiveRepair(); try? FileManager.default.removeItem(at: root) }
        let model = BoundedColumnFixtureModel(store: store)
        let host = NSHostingView(rootView: BoundedColumnFixture(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 480); host.sizingOptions = []
        let window = ProjectWorkspaceFixtureWindow(contentRect: host.frame.offsetBy(dx: -10_000, dy: -10_000),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil); try await settle(host)
        model.target = "fixture-row-2500"; try await settle(host)
        guard let viewport = column(in: host), let scroll = viewport.scrollView,
              let row = viewport.materializedRows["fixture-row-2500"] else {
            throw failure("The real bounded column must materialize a deep identity")
        }
        try expect(viewport.logicalRowIDs.count == 5_000 && viewport.materializedRows.count < 100,
            "A deep 5,000-row jump keeps every logical row and fewer than100 actual row markers")
        scroll.contentView.scroll(to: CGPoint(x: 0, y: row.minY + 37)); scroll.reflectScrolledClipView(scroll.contentView)
        try await settle(host)
        let original = WorkspaceZoomScrollAnchors.remember(near: viewport)
        try expect(original?.itemID == "fixture-row-2500" && abs((original?.offset ?? 0) - 37) <= 0.5,
            "The native clip records a real37point within-card position")
        store.objectWillChange.send()
        model.rows.insert(contentsOf: ["fixture-new-0", "fixture-new-1", "fixture-new-2"], at: 0)
        try await settle(host)
        let inserted = WorkspaceZoomScrollAnchors.remember(near: viewport)
        try expect(inserted?.itemID == original?.itemID && abs((inserted?.offset ?? 0) - 37) <= 0.5,
            "An incoming prepend preserves the same exact within-card position")
        WorkspaceZoomViewport.flushHistory()
        model.shown = false; try await settle(host)
        model.shown = true; try await settle(host)
        guard let restored = column(in: host), let restoredScroll = restored.scrollView else {
            throw failure("The column must remount its native scroll view")
        }
        let back = WorkspaceZoomScrollAnchors.remember(near: restored)
        try expect(back?.itemID == original?.itemID && abs((back?.offset ?? 0) - 37) <= 0.5,
            "Remount/Back restores the same deep row and37point offset")
        model.target = "fixture-row-4499"
        try await Task.sleep(for: .milliseconds(5))
        model.context = "empty"; model.rows = []; model.target = nil
        try await settle(host)
        model.rows = (0..<5_000).map { "fixture-row-" + String($0) }
        model.context = "returned"; model.history = nil; model.target = "fixture-row-3000"
        try await settle(host)
        guard let active = column(in: host), let activeScroll = active.scrollView,
              let activeRow = active.materializedRows["fixture-row-3000"] else {
            throw failure("A canceled deep target and empty scope must not disable later navigation")
        }
        activeScroll.contentView.scroll(to: CGPoint(x: 0, y: activeRow.minY + 19))
        activeScroll.reflectScrolledClipView(activeScroll.contentView); try await settle(host)
        try expect(model.target == "fixture-row-3000"
            && abs((WorkspaceZoomScrollAnchors.remember(near: active)?.offset ?? 0) - 19) <= 0.5,
            "Native position reporting resumes after cancel/empty/return without physical scrolling")
        model.target = "fixture-row-4499"
        try await Task.sleep(for: .milliseconds(5))
        guard let userRow = active.materializedRows.sorted(by: { $0.value.minY < $1.value.minY })
            .first(where: { $0.key != model.target }) else { throw failure("A pending reveal needs an actual native row to scroll") }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: activeScroll)
        activeScroll.contentView.scroll(to: CGPoint(x: 0, y: userRow.value.minY + 11))
        activeScroll.reflectScrolledClipView(activeScroll.contentView)
        let userAnchor = WorkspaceZoomScrollAnchors.remember(near: active)
        try await settle(host)
        let afterUserScroll = WorkspaceZoomScrollAnchors.remember(near: active)
        try expect(afterUserScroll?.itemID == userAnchor?.itemID
            && abs((afterUserScroll?.offset ?? 0) - (userAnchor?.offset ?? 0)) <= 0.5,
            "A real user scroll interrupts a pending deep reveal without snapping its within-card offset")
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: activeScroll)
        model.target = "fixture-row-4498"
        try await Task.sleep(for: .milliseconds(5))
        guard let legacyRow = active.materializedRows.sorted(by: { $0.value.minY < $1.value.minY })
            .first(where: { $0.key != model.target }) else { throw failure("A legacy-wheel check needs a native row") }
        activeScroll.contentView.scroll(to: CGPoint(x: 0, y: legacyRow.value.minY + 13))
        activeScroll.reflectScrolledClipView(activeScroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: activeScroll)
        let legacyAnchor = WorkspaceZoomScrollAnchors.remember(near: active)
        try await settle(host)
        let afterLegacyScroll = WorkspaceZoomScrollAnchors.remember(near: active)
        try expect(afterLegacyScroll?.itemID == legacyAnchor?.itemID
            && abs((afterLegacyScroll?.offset ?? 0) - (legacyAnchor?.offset ?? 0)) <= 0.5,
            "An unbracketed legacy mouse wheel interrupts pending navigation and retains its exact reading offset")
        store.objectWillChange.send()
        WorkspaceZoomViewport.begin(in: window)
        try await Task.sleep(for: .milliseconds(30))
        WorkspaceZoomViewport.end(in: window); try await settle(host)
        active.reveal(rowID: "fixture-row-3500"); try await settle(host)
        let afterReveal = WorkspaceZoomScrollAnchors.remember(near: active)
        try expect(afterReveal?.itemID == "fixture-row-3500",
            "Zoom interrupts insertion protection without leaving a stuck ownership latch; actual=\(String(describing: afterReveal)), target=\(model.target ?? "nil"), mounted=\(active.materializedRows.count)")
        try expect(restoredScroll !== scroll && !window.isKeyWindow && !window.isMainWindow,
            "The lifecycle proof uses a genuinely remounted, offscreen non-key native scroll view")
    }

    /// A real long project ends the gesture at a different column count. This
    /// catches races between lazy materialization, the focal anchor, and saved
    /// history that a round-trip gesture ending at100% cannot expose.
    private static func checkDeepFinalZoomReflow() async throws {
        for style in [WorkspaceStyle.classic, .orbit] {
            print("REFLOW: \(style), 1000 fictional captures")
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinFinalReflowQA-\(UUID())")
            let suite = "DaBinFinalReflowQA.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: PreviewService.linkPreviewPreference)
            defaults.set(1, forKey: WorkspaceZoomSettings.factorKey)
            defaults.set(true, forKey: WorkspaceZoomSettings.couplingKey)
            defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let project = "Fictional final reflow", at = Date(timeIntervalSince1970: 1_791_000_000)
            let captures = (0..<1_000).map { index -> Capture in
                let capture = Capture(capturedAt: at.addingTimeInterval(-Double(index)), kind: .text,
                    originalText: "Fictional reflow receipt \(index). " + String(repeating: "Preserve this exact reading position. ", count: index % 4 + 2),
                    title: "Fictional reflow \(index)")
                capture.projectName = project
                return capture
            }
            try CaptureRepository(root: root).save(captures)
            let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
            let previews = PreviewService(store: store, defaults: defaults)
            let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
                pasteboardProvider: { fatalError("Reflow QA must not read the clipboard") }, sourceApplicationProvider: { nil })
            let zoom = WorkspaceZoomSettings(defaults: defaults)
            let state = AppState(store: store, previews: previews,
                reminders: ReminderService(store: store, client: ProjectWorkspaceFixtureNotifications()), autoCapture: auto,
                captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Reflow QA must not write the clipboard") }),
                workspaceZoom: zoom, folderOpener: { _ in fatalError("Reflow QA must not open external folders") })
            defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
            state.libraryProject = project; state.workspace.mode = .collection; state.openLibrary()
            let pasteboard = NSPasteboard(name: .init("DaBin.FinalReflow.\(UUID())"))
            defer { pasteboard.releaseGlobally() }
            let host = NSHostingView(rootView: ProjectWorkspaceLiveZoomFixture(state: state, project: project, pasteboard: pasteboard)
                .environment(\.daBinWorkspaceStyle, style))
            host.frame = NSRect(x: 0, y: 0, width: 1_800, height: 820)
            host.sizingOptions = []; host.autoresizingMask = [.width, .height]
            let initialFrame = host.frame.offsetBy(dx: -10_000, dy: -10_000)
            let window = ProjectWorkspaceFixtureWindow(contentRect: initialFrame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            let reference = WorkspaceZoomGeometry(frame: initialFrame, factor: 1)!
            let available = NSRect(x: initialFrame.minX, y: initialFrame.maxY - 1_000, width: 1_800, height: 1_000)
            zoom.onInteractionBegan = { WorkspaceZoomViewport.begin(in: window, anchorInWindow: zoom.anchorInWindow); return true }
            zoom.onFactorChanged = { factor in
                if let frame = reference.frame(at: factor, visible: available) { WorkspaceZoomWindowRendering.apply(frame: frame, to: window) }
            }
            zoom.onInteractionEnded = { WorkspaceZoomViewport.end(in: window) }
            defer {
                zoom.finishInteraction(); zoom.onInteractionBegan = nil; zoom.onFactorChanged = nil; zoom.onInteractionEnded = nil
                window.orderOut(nil); window.contentView = nil; window.close()
            }
            window.orderFront(nil); try await settle(host)
            guard let viewport = column(in: host), let scroll = viewport.scrollView, let document = scroll.documentView else {
                throw failure("Final reflow needs the actual project native viewport")
            }
            try expect(viewport.logicalRowIDs.count == 334, "\(style) begins with three real project columns")
            let target = viewport.logicalRowIDs[100]
            viewport.reveal(rowID: target)
            for _ in 0..<5 {
                try await settle(host)
                if viewport.materializedRows[target] != nil { break }
            }
            guard let targetFrame = viewport.materializedRows[target] else { throw failure("Deep reflow target must materialize") }
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: targetFrame.minY + 37)); scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await settle(host)
            let before = WorkspaceZoomScrollAnchors.remember(near: viewport)
            try expect(before?.itemID == target && abs((before?.offset ?? 0) - 37) <= 1,
                "\(style) starts from a real deep row at37points inside its card")
            state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedIDs = [target]
            try await settle(host)
            let pointerOffset: CGFloat = 5
            let currentFrame = viewport.materializedRows[target]!
            let logicalOffset = scroll.contentView.bounds.minY + pointerOffset - currentFrame.minY
            zoom.anchorInWindow = document.convert(CGPoint(x: currentFrame.midX, y: scroll.contentView.bounds.minY + pointerOffset), to: nil)
            try expect(zoom.beginInteraction(), "\(style) starts its production focal zoom owner")
            zoom.update(to: 2); try await settle(host)
            zoom.finishInteraction(); try await settle(host); try await settle(host)
            let expectedRows = style.usesRoundedSurfaces ? 500 : 1_000
            print("REFLOW: \(style), rows=\(viewport.logicalRowIDs.count), materialized=\(viewport.materializedRows.count), target=\(target), current=\(String(describing: WorkspaceZoomScrollAnchors.remember(near: viewport)))")
            try expect(viewport.logicalRowIDs.count == expectedRows && zoom.factor == 2 && window.frame != initialFrame,
                "\(style) ends at200% in a new one-column layout while retaining native window coupling")
            guard let finalFrame = viewport.materializedRows[target] else {
                throw failure("\(style) final column reflow lost the focal capture")
            }
            let expectedY = min(max(0, document.bounds.height - scroll.contentView.bounds.height),
                max(0, finalFrame.minY + logicalOffset * 2 - pointerOffset))
            try expect(abs(scroll.contentView.bounds.minY - expectedY) <= 2,
                "\(style) final column reflow keeps the exact focal capture and scaled within-card point: actual=\(scroll.contentView.bounds.minY), expected=\(expectedY)")
            try expect(state.projectPresentation[project]?.selectedIDs == [target], "Final reflow preserves checked capture identity")
            let beforeFlush = WorkspaceZoomScrollAnchors.remember(near: viewport)
            WorkspaceZoomViewport.flushHistory(); try await settle(host)
            let afterFlush = WorkspaceZoomScrollAnchors.remember(near: viewport)
            try expect(beforeFlush?.itemID == afterFlush?.itemID
                && abs((beforeFlush?.offset ?? 0) - (afterFlush?.offset ?? 0)) <= 1,
                "\(style) recording current history does not become another restore command")
            zoom.anchorInWindow = nil
            try expect(zoom.beginInteraction(), "\(style) starts its return zoom")
            zoom.update(to: 1); zoom.finishInteraction(); try await settle(host); try await settle(host)
            try expect(viewport.logicalRowIDs.count == 334 && window.frame == initialFrame
                && state.projectPresentation[project]?.selectedIDs == [target],
                "\(style) returns to100%, original native dimensions and three columns without changing selection")
            try expect(!window.isKeyWindow && !window.isMainWindow && window.frame.maxX < 0,
                "Final reflow remains in its non-key fictional offscreen window")
        }
    }

    private static func checkLiveZoomBrowser(fixtures: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinProjectLiveZoomQA-\(UUID())")
        let suite = "DaBinProjectLiveZoomQA.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defaults.set(1, forKey: WorkspaceZoomSettings.factorKey)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = "Fictional live zoom project"
        let at = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3_600)
        let taskSeed = Capture(capturedAt: at.addingTimeInterval(2), kind: .task,
            originalText: "Fictional task original preserved across zoom and replacement", title: "Fictional original task")
        taskSeed.projectName = project
        let olderSeed = Capture(capturedAt: Calendar.current.date(byAdding: .day, value: -1, to: at)!,
            kind: .text, originalText: "Fictional previous-day capture excluded by today's selection", title: "Fictional previous-day capture")
        olderSeed.projectName = project
        try CaptureRepository(root: root).save([taskSeed, olderSeed])
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        guard let task = store.captures.first(where: { $0.id == taskSeed.id }),
              let older = store.captures.first(where: { $0.id == olderSeed.id }) else { throw failure("Live zoom seed is missing") }
        let png = try fixturePNG()
        let image = try await store.importData(png, filename: "Fictional zoom poster.png",
            at: at.addingTimeInterval(3), projectName: project)
        guard let thumbnail = await PreviewService.writeThumbnail(png, root: root, id: image.id) else {
            throw failure("Live zoom fixture needs its real local thumbnail")
        }
        image.thumbnailRelativePath = thumbnail; image.previewState = "ready"
        image.title = "Fictional retained project picture title spanning two readable lines across the saved poster"
        try store.save(captures: [image])
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Live zoom QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        let zoom = WorkspaceZoomSettings(defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectWorkspaceFixtureNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Live zoom QA must not write the clipboard") }),
            workspaceZoom: zoom, folderOpener: { _ in fatalError("Live zoom QA must not open external folders") })
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        state.libraryProject = project; state.workspace.mode = .collection; state.openLibrary()
        let initialNote = "Fictional initial live project note"
        try state.workspace.setScratchpad(text: initialNote, project: project)
        var workspace = state.workspace.snapshot
        workspace.scratchpads[WorkspaceSnapshot.projectKey(project)]?.updatedAt = at.addingTimeInterval(1)
        try state.workspace.save(workspace)
        let pasteboard = NSPasteboard(name: .init("DaBin.ProjectLiveZoomQA.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        let host = NSHostingView(rootView: ProjectWorkspaceLiveZoomFixture(state: state, project: project, pasteboard: pasteboard))
        // Leave the grid its original three columns while the adjacent inspector is visible.
        host.frame = CGRect(x: 0, y: 0, width: 1_800, height: 820)
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let window = ProjectWorkspaceFixtureWindow(contentRect: host.frame.offsetBy(dx: -10_000, dy: -10_000),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        zoom.onInteractionBegan = { WorkspaceZoomViewport.begin(in: window); return true }
        zoom.onInteractionEnded = { WorkspaceZoomViewport.end(in: window) }
        defer {
            zoom.finishInteraction(); zoom.onInteractionBegan = nil; zoom.onInteractionEnded = nil
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        window.orderFront(nil); try await settle(host)
        let imageID = ProjectWorkspaceIdentity.capture(image.id), taskID = ProjectWorkspaceIdentity.capture(task.id)
        let noteID = ProjectWorkspaceIdentity.note(project: project)
        let initialNotePreview = try await find("project-details-" + noteID, in: host)
        try expect(initialNotePreview.valueText == initialNote,
            "The initial non-media note preview exposes the same excerpt as its rendered text")
        try saveFixtureImage(host, filename: "project-live-note-initial@2x.png", directory: fixtures)
        guard let originalTable = column(in: host) else { throw failure("Live project zoom needs its native lazy column") }
        let originalRows = originalTable.logicalRowIDs.count
        try expect(zoom.beginInteraction(), "The retained project host begins its real zoom interaction")
        var titleLineHeights: [CGFloat: CGFloat] = [:], previewHeights: [CGFloat: CGFloat] = [:]
        var labeledCompletionWidth: CGFloat?
        for factor in [CGFloat(1), 0.75, 2, 1] {
            zoom.update(to: factor); try await settle(host)
            let title = try await find("project-details-" + imageID, in: host)
            let media = try await find("project-preview-" + imageID, in: host)
            // List exposes the outer card's containing AX group and its real
            // buttons. The redundant non-task inner group is merged away;
            // standalone card QA also uses this outer group for card bounds.
            let content = try await find("project-card-" + imageID, in: host)
            let expectedHeight = rounded ? min(86 * factor, media.frame.width / 1.5) : min(260, max(160, media.frame.width * 0.67)) * min(1.15, factor)
            let lineHeight = try renderedLineHeight(title.frame, in: host)
            if factor == 1, let initialLine = titleLineHeights[1], let initialPreview = previewHeights[1] {
                try expect(abs(lineHeight - initialLine) <= 1 && abs(media.frame.height - initialPreview) <= 1,
                    "Returning to 100% restores the title's drawn line height and original thumbnail height")
            }
            titleLineHeights[factor] = lineHeight
            previewHeights[factor] = media.frame.height
            try expect(zoom.isInteracting && column(in: host) === originalTable && originalTable.logicalRowIDs.count == originalRows,
                "\(Int(factor * 100))% zoom retains the same native column and gesture-locked row identities")
            try expect(title.frame.height >= 32 && abs(media.frame.height - expectedHeight) < 1
                && content.frame.width > 0 && content.frame.height > media.frame.height
                && content.frame.insetBy(dx: -1, dy: -1).contains(title.frame)
                && content.frame.insetBy(dx: -1, dy: -1).contains(media.frame),
                "Live \(Int(factor * 100))% zoom keeps the readable full-width title, scaled media and complete card content")
            for (identifier, width) in [("project-select-" + imageID, CGFloat(32)),
                                        ("project-select-" + taskID, 32),
                                        ("project-task-toggle-" + taskID, rounded ? 32 : 50)] {
                let control = try await find(identifier, in: host)
                let bounds = control.interactionFrame
                if rounded && identifier == "project-task-toggle-" + taskID {
                    let taskCard = try await find("project-card-" + taskID, in: host)
                    if labeledCompletionWidth == nil { labeledCompletionWidth = bounds.width }
                    try expect(control.label == "Complete task" && bounds.width >= 32 && abs(bounds.height - 32) <= 1
                        && abs(bounds.width - (labeledCompletionWidth ?? 0)) <= 1
                        && taskCard.frame.insetBy(dx: -1, dy: -1).contains(bounds),
                        "The completion action retains its accessible label, usable target and stable size through zoom: \(bounds)")
                } else {
                    try expect(abs(bounds.width - width) <= 1 && abs(bounds.height - 32) <= 1,
                        "At \(Int(factor * 100))% zoom, \(identifier) keeps its \(Int(width)) × 32 point hit target: \(bounds)")
                }
            }
            if factor != 1 { try saveFixtureImage(host, filename: "project-live-zoom-\(Int(factor * 100))@2x.png", directory: fixtures) }
        }
        zoom.finishInteraction(); try await settle(host)
        try expect(titleLineHeights[0.75]! < titleLineHeights[1]! && titleLineHeights[1]! + 2 < titleLineHeights[2]!
            && previewHeights[0.75]! < previewHeights[1]! && previewHeights[1]! < previewHeights[2]!
            && previewHeights[2]! > previewHeights[0.75]! + 20,
            "The visible title glyphs and thumbnail scale and return to their 100% sizes: " +
            "line heights=\(titleLineHeights), preview heights=\(previewHeights)")
        try expect(!zoom.isInteracting && !WorkspaceZoomViewport.isZooming(in: window), "Live project zoom releases its viewport interaction owner")

        // An observable edit must repaint even before a store-wide revision.
        task.title = "Fictional observable task edit after zoom"
        try await settle(host)
        let editedTitle = try await find("project-details-" + taskID, in: host)
        try expect(editedTitle.label.contains(task.title), "A live Capture observer updates its title through the stable browser boundary")
        try store.save(captures: [task])
        try store.moveToTrash(task); try await settle(host)
        try expect(!nodes(in: host).contains { $0.identifier == "project-card-" + taskID && $0.frame.width > 0 },
            "A removed capture leaves the same retained native browser")
        guard let trashed = store.trashedCaptures.first(where: { $0.id == task.id }) else { throw failure("Replacement fixture must enter local trash") }
        try store.restoreFromTrash(trashed)
        guard let replacement = store.captures.first(where: { $0.id == task.id }) else { throw failure("Replacement fixture must return to its project") }
        try expect(replacement !== task, "Restoring the fixture supplies a genuinely new Capture object with the same row identity")
        task.title = "Fictional obsolete capture instance"
        replacement.title = "Fictional current restored task after zoom"
        try store.save(captures: [replacement]); try await settle(host)
        let restoredTitle = try await find("project-details-" + taskID, in: host)
        try expect(restoredTitle.label.contains(replacement.title) && !restoredTitle.label.contains(task.title),
            "Content revision replaces an obsolete capture while preserving its logical card ID")
        try await press("project-task-toggle-" + taskID, in: host, message: "Restored card completion performs its current native action")
        try await settle(host)
        try expect(replacement.isCompleted && !task.isCompleted && state.store.error == nil,
            "The retained completion callback targets the current replacement, not its rejected obsolete instance")

        let revisedNote = "Fictional live note edited after the retained browser zoom"
        try state.workspace.setScratchpad(text: revisedNote, project: project)
        workspace = state.workspace.snapshot
        workspace.scratchpads[WorkspaceSnapshot.projectKey(project)]?.updatedAt = at.addingTimeInterval(1)
        try state.workspace.save(workspace); try await settle(host)
        try saveFixtureImage(host, filename: "project-live-note-edited@2x.png", directory: fixtures)
        let revisedNotePreview = try await find("project-details-" + noteID, in: host)
        try expect(nodes(in: host).contains { ($0.label + " " + $0.valueText).contains(revisedNote) && $0.frame.width > 0 },
            "Live scratchpad text changes in the existing project card after zoom")
        try expect(revisedNotePreview.valueText == revisedNote && revisedNotePreview.valueText != initialNote,
            "The same hosted note preview replaces its initial excerpt with the latest workspace edit")
        // Same native row/control identity and width, without a store revision:
        // a descendant-only observable title edit must invalidate natural height.
        try await selectMenu(host, id: "project-filter-menu", title: "Tasks")
        try await settle(host)
        let stableTaskTitle = replacement.title
        replacement.title = "Fictional short task"
        try await settle(host)
        let shortTaskCard = try await find("project-card-" + taskID, in: host)
        let shortTaskHeight = shortTaskCard.frame.height, taskWidth = shortTaskCard.frame.width
        guard let taskTable = column(in: host) else { throw failure("Natural-height edit needs its existing native column") }
        try expect(taskTable === originalTable && taskTable.logicalRowIDs.count == 1,
            "The actual Tasks filter keeps the retained column and one real natural-height row")
        // The authored title occupies at most two lines. Checklist rows exercise
        // real vertical growth while the title continues to update in its header.
        let previousPlanning = replacement.taskPlanning
        var expandedPlanning = previousPlanning ?? TaskPlanning()
        expandedPlanning.checklist = [TaskChecklistItem(text: "Approve the fictional project proof"),
                                      TaskChecklistItem(text: "Send the fictional project proof")]
        replacement.setTaskPlanning(expandedPlanning)
        replacement.title = (0..<6).map { "Fictional edited task line \($0)" }.joined(separator: "\n")
        try await settle(host)
        let tallTaskCard = try await find("project-card-" + taskID, in: host)
        let changedTitle = try await find("capture-open-title-" + replacement.id.uuidString, in: host)
        let changedText = changedTitle.role == "AXButton" && changedTitle.label == "Open " + replacement.title
        try expect(changedText && changedTitle.frame.height <= 42,
            "The authored title updates in its two-line header before a store revision; label=\(changedTitle.label.debugDescription), expected=\(replacement.title.debugDescription), value=\(changedTitle.valueText.debugDescription), frame=\(changedTitle.frame)")
        let tallTaskHeight = tallTaskCard.frame.height
        try expect(abs(tallTaskCard.frame.width - taskWidth) <= 1 && tallTaskCard.frame.height > shortTaskHeight + 30,
            "Observable task content grows the same-width card without saving or replacing its Capture")
        try expect((taskTable.materializedRows[taskID]?.height ?? 0) >= tallTaskCard.frame.height - 1,
            "The native row grows to contain changed descendant height instead of reusing an old cached measurement")
        replacement.setTaskPlanning(previousPlanning)
        replacement.title = "Fictional short task"
        try await settle(host)
        let shrunkTaskCard = try await find("project-card-" + taskID, in: host)
        try expect(abs(shrunkTaskCard.frame.width - taskWidth) <= 1 && abs(shrunkTaskCard.frame.height - shortTaskHeight) <= 1,
            "Restoring short observable text returns the original natural card height at the same width")
        try expect((taskTable.materializedRows[taskID]?.height ?? 0) < tallTaskHeight,
            "The native row releases the grown height after the live content shrinks")
        replacement.title = stableTaskTitle
        try await selectMenu(host, id: "project-filter-menu", title: "Clear type filter")
        try await settle(host)
        try expect(column(in: host) === originalTable && taskTable.logicalRowIDs.count == originalRows,
            "Clearing the actual filter restores the original retained row population")
        try await press("project-select-" + taskID, in: host, message: "Restored capture remains independently selectable")
        try await press("project-select-" + noteID, in: host, message: "Edited project notes join the current selection")
        try await settle(host)
        try expect(state.projectPresentation[project]?.selectedIDs == [taskID, noteID]
            && state.projectPresentation[project]?.focusedID == noteID,
            "Post-zoom native selection preserves the live focus binding and both checked items")
        let currentNote = WorkspaceScratchpad(text: revisedNote, projectName: project, updatedAt: at.addingTimeInterval(1))
        try await checkNativeProjectDrag(in: host, label: replacement.title,
            expected: [.capture(replacement), .note(currentNote)], store: store)
        try await selectMenu(host, id: "project-filter-menu", title: "Files")
        try await selectMenu(host, id: "project-actions", title: "Select all")
        try await settle(host)
        try expect(state.projectPresentation[project]?.selectedIDs == [imageID], "Filtering replaces the previously selected task and note with the visible image")
        try await checkNativeProjectDrag(in: host, label: image.title, expected: [.capture(image)], store: store)
        try await selectMenu(host, id: "project-filter-menu", title: "Clear type filter")
        try await chooseCalendarAction("project-date-today", in: host)
        try await selectMenu(host, id: "project-actions", title: "Select all")
        try await settle(host)
        try expect(state.projectPresentation[project]?.selectedIDs == [imageID, taskID, noteID], "Exact date filtering excludes the previous-day capture")
        try await checkNativeProjectDrag(in: host, label: image.title,
            expected: [.capture(image), .capture(replacement), .note(currentNote)], store: store)
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedDateRange =
            ProjectDateSelection(date: older.capturedAt, mode: .day)
        try await settle(host)
        try await selectMenu(host, id: "project-actions", title: "Select all")
        try await settle(host)
        try expect(state.projectPresentation[project]?.selectedIDs == [ProjectWorkspaceIdentity.capture(older.id)],
            "A changed date context prunes hidden selection and updates the stable action holder")
        guard let previousDayTable = column(in: host), let previousDayScroll = previousDayTable.scrollView else {
            throw failure("The previous-day date context retains its native column and scroll view")
        }
        let previousDayClip = previousDayScroll.contentView
        let maximumPreviousDayY = max(0, (previousDayScroll.documentView?.bounds.height ?? 0) - previousDayClip.bounds.height)
        try expect(previousDayClip.bounds.minY >= -0.5 && previousDayClip.bounds.minY <= maximumPreviousDayY + 0.5,
            "A changed date context clamps the real native viewport inside its current document extent")
        try expect(previousDayTable.logicalRowIDs.count == 1 && previousDayTable.materializedRows.values.contains {
            $0.intersects(previousDayClip.bounds)
        }, "The previous-day result materializes a real row in the retained visible viewport")
        try expect(nativeViews(in: host).compactMap { $0 as? NativeContentDragView }.contains {
            $0.dragLabel == older.title && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
        } && nodes(in: host).contains { $0.identifier == "project-card-" + ProjectWorkspaceIdentity.capture(older.id)
            && $0.frame.width > 0 && $0.frame.height > 0 },
            "The exact selected previous-day card exposes both its materialized AX identity and native drag surface")
        try await checkNativeProjectDrag(in: host, label: older.title, expected: [.capture(older)], store: store)
        try expect(!window.isKeyWindow && !window.isMainWindow && window.frame.maxX < 0,
            "Zoom, mutation, replacement, notes, dates and actual native drag payload checks stay in the fictional offscreen fixture")
    }

    private static func checkCalendarFiltering(fixtures: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinProjectCalendarQA-\(UUID().uuidString)")
        let suite = "DaBinProjectCalendarQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = "Fictional calendar project", calendar = Calendar.current
        func date(_ key: String, timeZone: TimeZone = .current, hour: Int = 12) -> Date {
            var civil = Calendar(identifier: .gregorian); civil.timeZone = timeZone
            let parts = key.split(separator: "-").compactMap { Int($0) }
            return civil.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour))!
        }
        let start = date("2025-12-25")
        var captures = (0..<15).map { offset -> Capture in
            let at = calendar.date(byAdding: .day, value: offset, to: start)!
            let capture = Capture(capturedAt: at, kind: .text, originalText: "Fictional receipt \(offset)", title: "Receipt \(offset)")
            capture.projectName = project
            return capture
        }
        // This timestamp displays on an adjacent day on the Mac. Project day
        // filtering must use its immutable Jan 1 capture-zone receipt instead.
        let eastward = calendar.timeZone.secondsFromGMT(for: date("2026-01-01")) < 14 * 3_600
        let receiptZone = TimeZone(secondsFromGMT: (eastward ? 14 : -12) * 3_600)!
        let shifted = Capture(capturedAt: date("2026-01-01", timeZone: receiptZone, hour: eastward ? 0 : 23), timeZone: receiptZone,
            kind: .text, originalText: "Fictional date-line receipt", title: "Date-line receipt")
        shifted.projectName = project; captures.append(shifted)
        try expect(shifted.captureDay == "2026-01-01" && CaptureCalendar.dayString(shifted.capturedAt) != shifted.captureDay,
            "The calendar fixture contains a real capture-zone date-line difference")
        try CaptureRepository(root: root).save(captures)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Project calendar QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectWorkspaceFixtureNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Project calendar QA must not write the clipboard") }))
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        state.libraryProject = project; state.workspace.mode = .collection; state.openLibrary()
        try state.workspace.setScratchpad(text: "Fictional project note dated Jan 2", project: project)
        var workspace = state.workspace.snapshot
        workspace.scratchpads[WorkspaceSnapshot.projectKey(project)]?.updatedAt = date("2026-01-02")
        try state.workspace.save(workspace)
        let initialWorkspace = state.workspace.snapshot
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, try encoder.encode(CaptureSnapshot($0))) })
        state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedDateRange =
            ProjectDateSelection(date: date("2025-12-31"), mode: .day)
        state.projectPresentation[project, default: ProjectNavigationPresentation()].dateFilter = .lastSevenDays
        let pasteboard = NSPasteboard(name: .init("DaBin.ProjectCalendarQA.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let host = NSHostingView(rootView: ProjectWorkspaceView(state: state, project: project, pasteboard: pasteboard,
            chooseExportDestination: { _ in nil }, reviewDocument: { $0 })
            .daBinBubbleMenuHost()
            .coordinateSpace(.named(BubbleMenuCoordinateSpace.board))
            .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2).preferredColorScheme(.light)
            .transaction { $0.animation = nil; $0.disablesAnimations = true })
        host.frame = CGRect(x: 0, y: 0, width: 760, height: 760)
        host.sizingOptions = []; host.autoresizingMask = [.width, .height]
        let window = ProjectWorkspaceFixtureWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 760, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil); try await settle(host)
        func checkVisible(_ captureIDs: [UUID], includesNote: Bool = false, _ reason: String) async throws {
            var expected = Set(captureIDs.map(ProjectWorkspaceIdentity.capture))
            if includesNote { expected.insert(ProjectWorkspaceIdentity.note(project: project)) }
            try await selectMenu(host, id: "project-actions", title: "Select all")
            try expect(state.projectPresentation[project]?.selectedIDs == expected, reason)
            try await clearSelection(in: host, state: state, project: project)
        }
        try await checkVisible(captures.filter { $0.captureDay == "2025-12-31" }.map(\.id),
                               "An exact civil day takes precedence over a stale relative preset")

        var popup = try await openCalendar(host)
        try await checkCalendarGeometry(popup)
        try await press("project-date-mode-week", in: popup.content, message: "Week mode can be selected inside the native calendar")
        try await settle(popup.content)
        try expect(calendarPopover() != nil, "Changing Day/Week mode keeps the calendar available until a date is chosen")
        try await press("project-calendar-day-2025-12-31", in: popup.content, message: "A December date selects its entire calendar week")
        try await settle(host)
        try expect(calendarPopover() == nil, "Choosing a week closes the native calendar immediately")
        let interval = calendar.dateInterval(of: .weekOfYear, for: date("2025-12-31"))!
        let weekStart = CaptureCalendar.dayString(interval.start, timeZone: calendar.timeZone)
        let weekEnd = CaptureCalendar.dayString(calendar.date(byAdding: .day, value: -1, to: interval.end)!, timeZone: calendar.timeZone)
        let selectedWeek = state.projectPresentation[project]?.selectedDateRange
        try expect(selectedWeek?.mode == .week && selectedWeek?.startDay == weekStart && selectedWeek?.endDay == weekEnd
            && weekStart.hasPrefix("2025-12-") && weekEnd.hasPrefix("2026-01-"),
            "Week selection honors the Mac's calendar boundaries across both month and year")
        try expect(state.projectPresentation[project]?.dateFilter == .anytime,
            "Selecting a week clears any hidden rolling-date preset")
        try await checkVisible(captures.filter { (weekStart...weekEnd).contains($0.captureDay) }.map(\.id),
                               includesNote: (weekStart...weekEnd).contains("2026-01-02"),
                               "The native week action includes the exact receipts and note updated in that week")

        popup = try await openCalendar(host)
        try expect(state.projectPresentation[project]?.selectedDateRange == selectedWeek,
            "Reopening the date picker preserves its committed calendar week")
        let reopenedWeekDay = try await find("project-calendar-day-2025-12-31", in: popup.content)
        try expect(reopenedWeekDay.valueText.contains("Selected"),
            "The reopened calendar visibly and accessibly marks the previously chosen week")
        try saveFixtureImage(popup.content, filename: "project-calendar-week-light@2x.png", directory: fixtures)
        try await press("project-date-mode-day", in: popup.content, message: "Day mode restores individual date selection")
        try await press("project-calendar-next", in: popup.content, message: "Month navigation moves December into January")
        try await settle(popup.content)
        _ = try await find("project-calendar-day-2026-01-01", in: popup.content)
        try saveFixtureImage(popup.content, filename: "project-calendar-january-light@2x.png", directory: fixtures)
        try await press("project-calendar-day-2026-01-01", in: popup.content, message: "Jan 1 is selected through its native date button")
        try await settle(host)
        try expect(calendarPopover() == nil && state.projectPresentation[project]?.selectedDateRange?.startDay == "2026-01-01"
            && state.projectPresentation[project]?.selectedDateRange?.endDay == "2026-01-01",
            "Day mode commits exactly one date and dismisses the picker")
        try await checkVisible(captures.filter { $0.captureDay == "2026-01-01" }.map(\.id), includesNote: false,
                               "Jan 1 includes both its normal capture and the date-line receipt")
        _ = try await find("project-card-" + ProjectWorkspaceIdentity.capture(shifted.id), in: host)
        try expect(!nodes(in: host).contains { $0.identifier == "project-card-" + ProjectWorkspaceIdentity.note(project: project) },
            "A live note is filtered by its updatedAt day rather than the capture receipt day")

        try await chooseCalendarAction("project-calendar-day-2026-01-02", in: host)
        try await checkVisible(captures.filter { $0.captureDay == "2026-01-02" }.map(\.id), includesNote: true,
                               "Jan 2 includes the dated receipt and its live project note")
        _ = try await find("project-card-" + ProjectWorkspaceIdentity.note(project: project), in: host)
        let selectedDay = state.projectPresentation[project]?.selectedDateRange
        try await selectMenu(host, id: "project-actions", title: "Clipboard view")
        state.back(); try await settle(host)
        try expect(state.route == .library && state.libraryProject == project
            && state.projectPresentation[project]?.selectedDateRange == selectedDay,
            "Returning to the project preserves its exact calendar day")

        popup = try await openCalendar(host)
        let reopenedDay = try await find("project-calendar-day-2026-01-02", in: popup.content)
        try expect(reopenedDay.valueText.contains("Selected"),
            "The reopened calendar retains the selected individual day")
        try saveFixtureImage(popup.content, filename: "project-calendar-day-light@2x.png", directory: fixtures)
        try await press("project-calendar-prev", in: popup.content, message: "Previous month navigates across January into December")
        try await settle(popup.content)
        _ = try await find("project-calendar-day-2025-12-31", in: popup.content)
        try await press("project-calendar-next", in: popup.content, message: "Forward month restores January without changing the committed date")
        try await settle(popup.content)
        try expect(state.projectPresentation[project]?.selectedDateRange == selectedDay,
            "Browsing months leaves the committed project date unchanged")
        try await press("project-date-any", in: popup.content, message: "Any date clears calendar refinement in one click")
        try await settle(host)
        try await checkVisible(captures.map(\.id), includesNote: true, "Any date restores every project capture and note")
        try expect(calendarPopover() == nil
            && state.projectPresentation[project]?.selectedDateRange == nil && state.projectPresentation[project]?.dateFilter == .anytime,
            "Any date closes the picker and restores all captures and live project notes")

        try await chooseCalendarAction("project-date-today", in: host)
        let today = CaptureCalendar.dayString(Date())
        try expect(state.projectPresentation[project]?.selectedDateRange?.mode == .day
            && state.projectPresentation[project]?.selectedDateRange?.startDay == today
            && state.projectPresentation[project]?.selectedDateRange?.endDay == today,
            "Today shortcut selects exactly the current civil day")
        try await selectMenu(host, id: "project-filter-menu", title: "Tasks")
        try await press("project-reset-filters", in: host, message: "Show all items clears both type and exact date filtering")
        try await settle(host)
        try expect(state.projectPresentation[project]?.filterRawValue == "All"
            && state.projectPresentation[project]?.selectedDateRange == nil && state.projectPresentation[project]?.dateFilter == .anytime,
            "The empty state resets the calendar range along with the item filter")

        for scheme in [ColorScheme.light, .dark] {
            state.projectPresentation[project, default: ProjectNavigationPresentation()].selectedDateRange = selectedDay
            host.rootView = ProjectWorkspaceView(state: state, project: project, pasteboard: pasteboard,
                chooseExportDestination: { _ in nil }, reviewDocument: { $0 })
                .daBinBubbleMenuHost()
                .coordinateSpace(.named(BubbleMenuCoordinateSpace.board))
                .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2).preferredColorScheme(scheme)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
            for width in [CGFloat(320), 400, 760] {
                window.setContentSize(CGSize(width: width, height: 760)); try await settle(host)
                try await checkToolbar(in: host)
                popup = try await openCalendar(host)
                try await checkCalendarGeometry(popup)
                if width == 320 {
                    try saveFixtureImage(popup.content,
                        filename: "project-calendar-320-\(scheme == .light ? "light" : "dark")@2x.png", directory: fixtures)
                }
                try await press("project-date-any", in: popup.content, message: "Calendar dismissal remains reachable at width \(Int(width))")
                try await settle(host)
                try expect(calendarPopover() == nil, "Compact \(scheme) calendar selection closes its popover")
            }
        }
        let after = try Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, try encoder.encode(CaptureSnapshot($0))) })
        try expect(before == after && state.workspace.snapshot.scratchpads == initialWorkspace.scratchpads,
            "Calendar opening, mode changes, month browsing, filtering, clear, reset, and history preserve all saved content")
        try expect(!window.isKeyWindow && !window.isMainWindow,
            "Calendar regression uses only its own offscreen project fixture")
    }

    private static func originalBytes(store: CaptureStore, capture: Capture) throws -> Data {
        guard let url = store.managedURL(for: capture) else { throw failure("Synthetic managed original missing") }
        return try Data(contentsOf: url)
    }
}
