import AppKit
import ApplicationServices
import Darwin
import Foundation
import SwiftUI

@MainActor
private final class SearchWindowReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

/// SwiftUI's own-process accessibility objects expose AppKit selectors without
/// necessarily conforming to NSAccessibility. Keep this adapter scoped to the
/// isolated fixture window; the suite never inspects another application.
@MainActor
private struct SearchWindowAXNode {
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

    var identifier: String? {
        (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String)
    }

    var label: String? {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"),
         attribute("AXDescription"), value("accessibilityValue"), attribute("AXValue")]
            .compactMap { $0 as? String }.first { !$0.isEmpty }
    }

    var role: String {
        (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? ""
    }

    var focused: Bool {
        let selector = NSSelectorFromString("isAccessibilityFocused")
        guard object.responds(to: selector) else { return attribute("AXFocused") as? Bool ?? false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    /// Requests the actual control's native keyboard focus through AppKit's
    /// documented accessibility setter. A request alone is never a pass.
    func requestFocus() -> Bool {
        let selector = NSSelectorFromString("setAccessibilityFocused:")
        guard object.responds(to: selector) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(object.method(for: selector), to: Setter.self)(object, selector, true)
        return true
    }

    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        if object.responds(to: selector) {
            typealias FrameGetter = @convention(c) (AnyObject, Selector) -> NSRect
            return unsafeBitCast(object.method(for: selector), to: FrameGetter.self)(object, selector)
        }
        if let position = attribute("AXPosition") as? NSValue,
           let size = attribute("AXSize") as? NSValue {
            return NSRect(origin: position.pointValue, size: size.sizeValue)
        }
        return .zero
    }

    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        if object.responds(to: selector) {
            typealias PressAction = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(object.method(for: selector), to: PressAction.self)(object, selector)
        }
        let legacy = NSSelectorFromString("accessibilityPerformAction:")
        guard (value("accessibilityActionNames") as? [String])?.contains("AXPress") == true,
              object.responds(to: legacy) else { return false }
        _ = object.perform(legacy, with: "AXPress" as NSString)
        return true
    }

    var parent: NSObject? { (value("accessibilityParent") ?? attribute("AXParent")) as? NSObject }

    var children: [Any] {
        var result: [Any] = []
        for selector in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(selector) as? [Any] { result.append(contentsOf: values) }
        }
        if let values = attribute("AXChildren") as? [Any] { result.append(contentsOf: values) }
        if let view = object as? NSView { result.append(contentsOf: view.subviews) }
        return result
    }

    /// Single-ID lookups use one canonical AX child collection and stop as
    /// soon as the target is found. The exhaustive `children` list remains for
    /// intentionally bounded inventories and visual column collection.
    var lookupChildGroups: [[Any]] {
        var groups: [[Any]] = []
        for selector in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(selector) as? [Any], !values.isEmpty {
                groups.append(values)
                break
            }
        }
        if groups.isEmpty, let values = attribute("AXChildren") as? [Any], !values.isEmpty {
            groups.append(values)
        }
        if let view = object as? NSView, !view.subviews.isEmpty { groups.append(view.subviews) }
        return groups
    }
}

@MainActor
private struct SearchWindowFixture {
    let root: URL
    let defaults: UserDefaults
    let store: CaptureStore
    let previews: PreviewService
    let autoCapture: AutoCaptureService
    let state: AppState
    let theme: ThemeSettings
    let datedCaptures: [Capture]
    let task: Capture
    let photo: Capture
    let note: WorkspaceScratchpad
    let stressDay: Date
}

/// Native Search acceptance coverage uses only generated fixture records, a
/// code-drawn 10x10 PNG, private temporary archives and private defaults.
@main
private enum SearchWindowTests {
    @MainActor private static var checks = 0
    @MainActor private static var projectPickerScreenshots: [[String: Any]] = []
    @MainActor private static var keyboardNavigationVerification = "incomplete"
    private static let boardHeight: CGFloat = 720
    private static let commonQuery = "saffron atlas"
    private static let viewportQuery = "viewport load token"
    private static let columnViewportQuery = "independent column viewport"
    private static var skipsKeyboardVerification: Bool {
        ProcessInfo.processInfo.environment["DABIN_SEARCH_QA_SKIP_KEYBOARD"] == "1"
    }

    @MainActor private static var keyboardVerificationReceipt: String {
        skipsKeyboardVerification
            ? "not run: desktop focus unavailable"
            : "passed: native focus, \(keyboardNavigationVerification), Escape dismissal and Return activates Done"
    }

    @MainActor private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else {
            throw NSError(domain: "SearchWindowTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    @MainActor private static func settle(_ seconds: TimeInterval = 0.22) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Suspend the current MainActor job so queued SwiftUI/AppKit mounting and
    /// DispatchQueue.main viewport work can run before native assertions.
    @MainActor private static func waitForNativeUI(_ milliseconds: Int = 50) async throws {
        await Task.yield()
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    @MainActor private static func nodes(in view: NSView, maximumDepth: Int = 45) -> [SearchWindowAXNode] {
        var result: [SearchWindowAXNode] = []
        var visited = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < maximumDepth, let object = candidate as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let table = object as? NSTableView {
                table.enumerateAvailableRowViews { row, _ in visit(row, depth: depth + 1) }
                return
            }
            let node = SearchWindowAXNode(object: object)
            // Asking an AX table proxy for all children can instantiate every
            // logical SwiftUI List row. Realized native rows are visited below.
            if ["AXTable", "AXOutline", "AXList"].contains(node.role) { return }
            result.append(node)
            for child in node.children { visit(child, depth: depth + 1) }
        }
        visit(view, depth: 0)
        for child in NSAccessibility.unignoredChildren(from: [view]) { visit(child, depth: 0) }
        func visitAvailableRows(in current: NSView) {
            if let table = current as? NSTableView {
                table.enumerateAvailableRowViews { row, _ in visit(row, depth: 0) }
            }
            for child in current.subviews { visitAvailableRows(in: child) }
        }
        visitAvailableRows(in: view)
        return result
    }

    @MainActor private static func phase(_ message: String) {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = .current
        clock.dateFormat = "HH:mm:ss.SSS"
        let timestamp = clock.string(from: Date())
        let uptime = ProcessInfo.processInfo.systemUptime
        FileHandle.standardError.write(Data("[SearchWindowTests \(timestamp) +\(String(format: "%.3f", uptime))] \(message)\n".utf8))
    }

    private struct NodeLookupMetrics {
        var visited = 0
        var maximumChildCount = 0
        var sample: [String] = []
    }

    /// Hit-test only an already materialized card, then walk upward to its
    /// semantic AX container. Enumerating the entire lazy scroll area's AX
    /// children would itself instantiate the archive and invalidate the test.
    @MainActor private static func materializedAXCard(in view: NSView, rowID: String) -> SearchWindowAXNode? {
        for viewport in nativeViewports(in: view) {
            guard let scroll = viewport.scrollView, let document = scroll.documentView,
                  let rowFrame = viewport.materializedRows[rowID], let window = scroll.window else { continue }
            let visible = rowFrame.intersection(scroll.contentView.bounds)
            guard !visible.isEmpty else { continue }
            for vertical in [0.5, 0.3, 0.7] {
                for horizontal in [0.15, 0.5, 0.85] {
                    let point = NSPoint(x: visible.minX + visible.width * horizontal,
                                        y: visible.minY + visible.height * vertical)
                    let screen = window.convertPoint(toScreen: document.convert(point, to: nil))
                    guard var object = view.accessibilityHitTest(screen) as? NSObject else { continue }
                    var visited = Set<ObjectIdentifier>()
                    for _ in 0..<25 {
                        guard visited.insert(ObjectIdentifier(object)).inserted else { break }
                        let node = SearchWindowAXNode(object: object)
                        if node.identifier == "search-result-" + rowID { return node }
                        guard let parent = node.parent else { break }
                        object = parent
                    }
                }
            }
        }
        return nil
    }

    @MainActor private static func lookupNode(in view: NSView, id: String,
                                               maximumDepth: Int = 45) -> (SearchWindowAXNode?, NodeLookupMetrics) {
        var metrics = NodeLookupMetrics()
        var visited = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) -> SearchWindowAXNode? {
            guard depth < maximumDepth, let object = candidate as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return nil }
            metrics.visited += 1
            if let table = object as? NSTableView {
                guard id.hasPrefix("search-select-") else { return nil }
                var match: SearchWindowAXNode?
                table.enumerateAvailableRowViews { row, _ in
                    if match == nil { match = visit(row, depth: depth + 1) }
                }
                return match
            }
            let node = SearchWindowAXNode(object: object)
            if metrics.sample.count < 60, node.identifier != nil || node.label != nil {
                metrics.sample.append("\(node.identifier ?? "-")/\(node.label ?? "-")")
            }
            if node.identifier == id { return node }
            if ["AXTable", "AXOutline", "AXList"].contains(node.role) { return nil }
            for children in node.lookupChildGroups {
                metrics.maximumChildCount = max(metrics.maximumChildCount, children.count)
                for child in children {
                    if let match = visit(child, depth: depth + 1) { return match }
                }
            }
            return nil
        }

        if id.hasPrefix("search-select-") {
            let contentID = String(id.dropFirst("search-select-".count))
            let rowID = UUID(uuidString: contentID) == nil ? contentID : "capture:" + contentID
            if let card = materializedAXCard(in: view, rowID: rowID),
               let match = visit(card.object, depth: 0) { return (match, metrics) }
            // No broad fallback: a missing card stays a failure instead of
            // manufacturing offscreen rows through accessibility enumeration.
            return (nil, metrics)
        }
        if let match = visit(view, depth: 0) { return (match, metrics) }
        for child in NSAccessibility.unignoredChildren(from: [view]) {
            if let match = visit(child, depth: 0) { return (match, metrics) }
        }
        return (nil, metrics)
    }

    @MainActor private static func node(in view: NSView, id: String) throws -> SearchWindowAXNode {
        let started = ProcessInfo.processInfo.systemUptime
        var totalVisited = 0
        var maximumChildCount = 0
        var sample: [String] = []
        for _ in 0..<7 {
            let (result, metrics) = lookupNode(in: view, id: id)
            totalVisited += metrics.visited
            maximumChildCount = max(maximumChildCount, metrics.maximumChildCount)
            if sample.isEmpty { sample = metrics.sample }
            if let result {
                let duration = ProcessInfo.processInfo.systemUptime - started
                if duration >= 0.25 {
                    phase(String(format: "slow AX lookup id=%@ duration=%.3fs nodes=%d maxChildren=%d",
                                 id, duration, totalVisited, maximumChildCount))
                }
                return result
            }
            settle(0.1)
        }
        let duration = ProcessInfo.processInfo.systemUptime - started
        throw NSError(domain: "SearchWindowTests", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Missing \(id) after \(String(format: "%.3f", duration))s and \(totalVisited) AX nodes (max children \(maximumChildCount)). Fixture AX: \(sample.joined(separator: "; "))"])
    }

    @MainActor private static func labeledNode(in view: NSView, prefix: String) throws -> SearchWindowAXNode {
        var available: [SearchWindowAXNode] = []
        for _ in 0..<7 {
            available = nodes(in: view)
            if let result = available.first(where: { $0.label?.hasPrefix(prefix) == true && $0.press() }) {
                return result
            }
            settle(0.1)
        }
        throw NSError(domain: "SearchWindowTests", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "Missing pressable label beginning \(prefix). Labels: \(available.compactMap(\.label).prefix(100).joined(separator: "; "))"])
    }

    @MainActor private static func press(_ view: NSView, id: String) throws {
        let result = try node(in: view, id: id).press()
        try expect(result, "\(id) exposes a native press action")
    }

    @MainActor private static func sendKey(_ application: NSApplication, window: NSWindow,
                                           code: UInt16, characters: String,
                                           modifiers: NSEvent.ModifierFlags = []) {
        window.makeKey()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil,
                                         characters: characters, charactersIgnoringModifiers: characters,
                                         isARepeat: false, keyCode: code)!
            application.sendEvent(event)
        }
        settle()
    }

    @MainActor private static func resize(_ window: NSWindow, hosting: NSView, width: CGFloat,
                                          height: CGFloat = boardHeight) {
        let size = NSSize(width: width, height: height)
        window.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        settle(0.28)
    }

    @MainActor private static func expectNativeHostingWidth(_ expected: CGFloat, window: NSWindow,
                                                             hosting: NSView, context: String) throws {
        hosting.layoutSubtreeIfNeeded()
        let hostingBounds = hosting.bounds.width
        let hostingFrame = hosting.frame.width
        let visible = hosting.visibleRect.width
        let content = window.contentLayoutRect.width
        let tolerance: CGFloat = 0.75
        try expect(hosting.window === window && window.contentView === hosting
                   && abs(hostingBounds - expected) <= tolerance
                   && abs(hostingFrame - expected) <= tolerance
                   && abs(visible - expected) <= tolerance
                   && abs(content - expected) <= tolerance,
                   "\(context) keeps the real native host at \(Int(expected)) points; bounds=\(hostingBounds), frame=\(hostingFrame), visible=\(visible), content=\(content)")
    }

    @MainActor private static func visibleColumnIDs(in hosting: NSView, window: NSWindow) -> [String] {
        let windowFrame = window.frame.insetBy(dx: -2, dy: -2)
        return nodes(in: hosting).compactMap { candidate -> (String, CGFloat)? in
            guard let id = candidate.identifier, id.hasPrefix("search-date-column-"),
                  candidate.frame.width > 1, candidate.frame.height > 1,
                  candidate.frame.intersects(windowFrame) else { return nil }
            return (String(id.dropFirst("search-date-column-".count)), candidate.frame.minX)
        }.reduce(into: [String: CGFloat]()) { values, pair in
            if values[pair.0] == nil { values[pair.0] = pair.1 }
        }.sorted { $0.value < $1.value }.map { $0.key }
    }

    @MainActor private static func nativeTables(in view: NSView) -> [NSTableView] {
        var result: [NSTableView] = []
        func visit(_ current: NSView) {
            if let table = current as? NSTableView, !table.isHiddenOrHasHiddenAncestor,
               table.visibleRect.width > 0, table.visibleRect.height > 0 { result.append(table) }
            for child in current.subviews { visit(child) }
        }
        visit(view)
        return result
    }

    @MainActor private static func nativeViewports(in view: NSView) -> [WorkspaceLazyViewportView] {
        var result: [WorkspaceLazyViewportView] = []
        func visit(_ current: NSView) {
            if let viewport = current as? WorkspaceLazyViewportView,
               !viewport.isHiddenOrHasHiddenAncestor, let scroll = viewport.scrollView,
               scroll.visibleRect.width > 0, scroll.visibleRect.height > 0 { result.append(viewport) }
            for child in current.subviews { visit(child) }
        }
        visit(view)
        return result
    }

    @MainActor private static func viewportGeometry(in hosting: NSView) -> String {
        nativeViewports(in: hosting).map { viewport in
            let frame = viewport.convert(viewport.bounds, to: hosting)
            let clip = viewport.scrollView?.contentView
            return "column=\(NSStringFromRect(frame)), clip=\(clip.map { NSStringFromRect($0.bounds) } ?? "nil"), materialized=\(viewport.materializedRows.count), anchor=\(String(describing: WorkspaceZoomScrollAnchors.remember(near: viewport)))"
        }.joined(separator: "; ")
    }

    /// Scroll the actual native clip inside a materialized row. Reading these
    /// existing marker frames never asks SwiftUI to construct hidden rows.
    @MainActor private static func scroll(_ viewport: WorkspaceLazyViewportView, to id: String,
                                          offset: CGFloat = 37, announcesUserGesture: Bool = true) throws {
        guard let scroll = viewport.scrollView, let frame = viewport.materializedRows[id] else {
            throw NSError(domain: "SearchWindowTests", code: 15,
                          userInfo: [NSLocalizedDescriptionKey: "The target row \(id) is not materialized in its native viewport"])
        }
        if announcesUserGesture {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        }
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: frame.minY + offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        if announcesUserGesture {
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
    }

    @MainActor private static func editableTextView(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.isEditable, !text.isHiddenOrHasHiddenAncestor { return text }
        for child in view.subviews {
            if let result = editableTextView(in: child) { return result }
        }
        return nil
    }

    @MainActor private static func popupButton(in view: NSView, containing title: String) -> NSPopUpButton? {
        nodes(in: view).compactMap { candidate in
            (candidate.object as? NSPopUpButton) ?? ((candidate.object as? NSCell)?.controlView as? NSPopUpButton)
        }.first { $0.window === view.window && $0.item(withTitle: title) != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    @MainActor private static func popover(containing id: String) -> (NSWindow, NSView)? {
        for window in NSApplication.shared.windows where window.isVisible {
            guard let content = window.contentView else { continue }
            if nodes(in: content).contains(where: { $0.identifier == id }) { return (window, content) }
        }
        return nil
    }

    @MainActor private static func responderDescription(_ responder: NSResponder?) -> String {
        guard let responder else { return "nil" }
        return "\(String(describing: type(of: responder)))#\(ObjectIdentifier(responder))"
    }

    @MainActor private static func matchingWindowDiagnostics(_ application: NSApplication,
                                                               id: String) -> String {
        application.windows.filter(\.isVisible).map { candidate in
            let matches = candidate.contentView.map { content in
                nodes(in: content).filter { $0.identifier == id }.map {
                    "\($0.identifier ?? "-")/\($0.label ?? "-")@\(NSStringFromRect($0.frame))"
                }
            } ?? []
            return "\(String(describing: type(of: candidate)))#\(candidate.windowNumber)"
                + " key=\(candidate.isKeyWindow) main=\(candidate.isMainWindow)"
                + " frame=\(NSStringFromRect(candidate.frame))"
                + " first=\(responderDescription(candidate.firstResponder)) matches=\(matches)"
        }.joined(separator: "; ")
    }

    @MainActor private static func snapshot(_ view: NSView, to url: URL, scale: Int = 2) throws -> [String: Any] {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let width = Int(view.bounds.width.rounded())
        let height = Int(view.bounds.height.rounded())
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
                                            pixelsHigh: height * scale, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw NSError(domain: "SearchWindowTests", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Could not allocate Search evidence bitmap"])
        }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SearchWindowTests", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Could not encode Search evidence bitmap"])
        }
        try png.write(to: url, options: .atomic)
        return ["file": url.lastPathComponent, "logicalWidth": width, "logicalHeight": height,
                "pixelWidth": bitmap.pixelsWide, "pixelHeight": bitmap.pixelsHigh, "pixelScale": scale]
    }

    @MainActor private static func fixturePNG() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 10, pixelsHigh: 10,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw NSError(domain: "SearchWindowTests", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "Could not create the local 10x10 photo fixture"])
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(calibratedRed: 0.10, green: 0.52, blue: 0.48, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 10, height: 10).fill()
        NSColor(calibratedRed: 0.98, green: 0.76, blue: 0.25, alpha: 1).setFill()
        NSRect(x: 2, y: 2, width: 6, height: 6).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SearchWindowTests", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "Could not encode the local photo fixture"])
        }
        return data
    }

    @MainActor private static func makeFixture(root: URL, defaults: UserDefaults) async throws -> SearchWindowFixture {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: Date()).addingTimeInterval(12 * 60 * 60)
        let days = (0..<6).map { calendar.date(byAdding: .day, value: -$0, to: today)! }
        var dated: [Capture] = []
        for index in 0..<6 {
            let receipt: CaptureReceiptContext = index.isMultiple(of: 2)
                ? .automatic(.automaticClipboard, sourceApplicationName: "Fictional Editor",
                             sourceApplicationBundleIdentifier: "example.fixture.editor")
                : .manual
            let capture = Capture(capturedAt: days[index].addingTimeInterval(TimeInterval(index * 61)),
                                  kind: index == 2 ? .task : .text,
                                  originalText: "\(commonQuery) fictional receipt \(index)",
                                  title: "Asterism planning record \(index) — a deliberately long fictional title that proves two-line search cards remain readable and do not hide the project",
                                  receipt: receipt)
            capture.projectName = index == 1 ? "Beta Studio" : "Alpha Project"
            capture.comment = index == 3 ? "Comment-only phrase copper aurora" : ""
            if index == 2 {
                var planning = TaskPlanning()
                planning.priority = .high
                planning.checklist = [TaskChecklistItem(text: "zephyr launch checklist"),
                                      TaskChecklistItem(text: "confirm fictional handoff", isCompleted: true)]
                capture.setTaskPlanning(planning)
            }
            dated.append(capture)
        }

        let stressDay = days[5]
        let stress = (0..<2_000).map { index -> Capture in
            let capture = Capture(capturedAt: stressDay.addingTimeInterval(TimeInterval(1_000 + index)),
                                  kind: .text,
                                  originalText: "\(viewportQuery) \(index)",
                                  title: String(format: "Viewport receipt %04d", index))
            capture.projectName = "Alpha Project"
            return capture
        }
        let columnViewportCaptures = (0..<3).flatMap { dayIndex in
            (0..<50).map { rowIndex -> Capture in
                let capture = Capture(capturedAt: days[dayIndex].addingTimeInterval(TimeInterval(5_000 + rowIndex * 30)),
                                      kind: .text,
                                      originalText: "\(columnViewportQuery) day \(dayIndex) row \(rowIndex)",
                                      title: "Independent column \(dayIndex) row \(rowIndex)")
                capture.projectName = "Alpha Project"
                return capture
            }
        }
        do {
            let repository = try CaptureRepository(root: root)
            try repository.save(dated + stress + columnViewportCaptures)
        }

        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let photo = try await store.importData(fixturePNG(), filename: "Fictional local color reference.png",
                                               at: days[1].addingTimeInterval(4_000),
                                               receipt: .manual, projectName: "Beta Studio")
        photo.title = "Beta Studio local photo — a long title whose only requested phrase comes from its local extracted text"
        photo.indexedText = "ultraviolet OCR only phrase global needle"
        photo.contentIndexState = "ready"
        photo.contentIndexVersion = ContentIndexService.currentVersion
        try store.save(captures: [photo])

        let settings = AutoCaptureSettings(defaults: defaults)
        let autoCapture = AutoCaptureService(settings: settings, input: InputService(store: store),
                                             pasteboardProvider: { fatalError("Search window QA must not read the clipboard") },
                                             sourceApplicationProvider: { nil })
        let previews = PreviewService(store: store, defaults: defaults)
        previews.process([photo])
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: SearchWindowReminderClient()),
                             robotPlacement: RobotPlacementSettings(defaults: defaults),
                             autoCapture: autoCapture,
                             quickAccessSettings: QuickAccessSettings(defaults: defaults))
        // This suite exercises chronological columns, paging and keyboard
        // restoration. SmartSearchUITests separately exercises the default
        // ranked mode and the actual controls for switching between them.
        state.searchBestMatches = false
        state.libraryProject = "Alpha Project"
        state.openLibrary()
        state.openNewNote()
        state.back()
        state.newTaskDraft.destination = ComposerDestination(projectName: "Alpha Project")
        try state.workspace.setSnippetName("studio codename marigold", for: dated[4].id)
        try state.workspace.setScratchpad(text: "nebula notebook observations for the fictional Alpha launch",
                                          project: "Alpha Project")
        guard let note = state.workspace.scratchpads.first(where: { $0.projectName == "Alpha Project" }) else {
            throw NSError(domain: "SearchWindowTests", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "The isolated project note was not persisted"])
        }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        for _ in 0..<15 where photo.previewState != "ready" { settle(0.08) }
        return SearchWindowFixture(root: root, defaults: defaults, store: store, previews: previews,
                                   autoCapture: autoCapture, state: state, theme: theme,
                                   datedCaptures: dated, task: dated[2], photo: photo, note: note,
                                   stressDay: stressDay)
    }

    @MainActor private static func checkGlobalMatching(_ fixture: SearchWindowFixture) throws {
        let state = fixture.state
        state.updateGlobalSearch("ultraviolet OCR only phrase")
        try expect(state.route == .search && state.searchProject == nil && !state.searchUnfiledOnly,
                   "A search opened from Alpha is global")
        try expect(state.searchDateGroups.flatMap(\.captureEntries).map(\.id) == [fixture.photo.id],
                   "Local extracted text finds the Beta photo even while Alpha remains the Library destination")
        try expect(state.libraryProject == "Alpha Project"
                   && state.newNoteProject == "Alpha Project"
                   && state.newTaskDraft.destination == ComposerDestination(projectName: "Alpha Project"),
                   "Global Search leaves Library and composer destinations unchanged")

        state.updateGlobalSearch("zephyr launch checklist")
        try expect(state.searchDateGroups.flatMap(\.captureEntries).contains(where: { $0.id == fixture.task.id }),
                   "Task checklist text is globally searchable")
        state.updateGlobalSearch("studio codename marigold")
        try expect(state.searchDateGroups.flatMap(\.captureEntries).contains(where: { $0.id == fixture.datedCaptures[4].id }),
                   "A saved snippet alias is globally searchable")
        state.updateGlobalSearch("")
        try expect(state.searchDateGroups.reduce(0) { $0 + $1.matchCount } == state.store.captures.count + 1,
                   "An empty Search deliberately browses every active capture plus the project note")
        state.updateGlobalSearch("Asterism planning record")
        try expect(state.searchDateGroups.flatMap(\.captureEntries).count == 6,
                   "Mixed long titles remain searchable across all six receipt dates")
    }

    @MainActor private static func checkProjectSearchEntry(_ fixture: SearchWindowFixture,
                                                            hosting: NSView, window: NSWindow) async throws {
        let state = fixture.state
        phase("entry.step prepare scoped Search state")
        state.updateGlobalSearch("project entry refinement seed")
        state.selectSearchProject("Alpha Project")
        state.filter = .tasks
        state.searchSource = "Fictional Editor"
        state.setSearchDay(fixture.datedCaptures[2].capturedAt)
        state.showSearchContext = true
        state.workspace.mode = .collection
        state.libraryProject = "Alpha Project"
        phase("entry.step mount Alpha Project workspace")
        state.openLibrary()
        phase("entry.step resize Project workspace to 736")
        resize(window, hosting: hosting, width: 736)
        phase("entry.step await Project workspace mount")
        try await waitForNativeUI(100)
        let workspaceID = fixture.theme.workspaceStyle.usesOrbitBehavior ? "orbit-project-board" : "project-workspace"
        phase("entry.step lookup \(workspaceID)")
        try expect((try node(in: hosting, id: workspaceID)).frame.width > 0,
                   "The Alpha project workspace is mounted for its native Search entry")
        try expect(!nodes(in: hosting).contains { ["project-search", "explorer-search"].contains($0.identifier ?? "") },
                   "Projects uses the shared header Search without a duplicate inner global Search control")
        let noteDestination = state.newNoteProject
        let taskDestination = state.newTaskDraft.destination
        phase("entry.step focus the permanent Project search field")
        let searchNode = try node(in: hosting, id: "global-search")
        let searchFrame = searchNode.frame
        func queryField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == BoardView.searchPlaceholder { return field }
            return view.subviews.lazy.compactMap { queryField(in: $0) }.first
        }
        guard let field = queryField(in: hosting) else {
            throw NSError(domain: "SearchWindowTests", code: 37,
                userInfo: [NSLocalizedDescriptionKey: "The shared search control must be its real native text field"])
        }
        window.makeKeyAndOrderFront(nil)
        field.selectText(nil)
        try await waitForNativeUI()
        try expect(field.currentEditor() is NSTextView, "The permanent Project search field takes native editing focus")
        sendKey(NSApp, window: window, code: 36, characters: "\r")
        phase("entry.step native Return submitted; await Search mount")
        try await waitForNativeUI()
        let activeSearch = try node(in: hosting, id: "global-search")
        try expect(queryField(in: hosting) === field && abs(activeSearch.frame.minX - searchFrame.minX) <= 1
            && abs(activeSearch.frame.minY - searchFrame.minY) <= 1
            && abs(activeSearch.frame.width - searchFrame.width) <= 1,
                   "Project Search retains the same native field and its fixed header position")
        phase("entry.step assert global Search state")
        try expect(state.route == .search && state.searchProject == nil && !state.searchUnfiledOnly
                   && state.filter == .all && state.searchSource == nil && state.searchScope == .all
                   && !state.showSearchContext,
                   "Project Search opens a fresh global Search instead of inheriting project refinements")
        try expect(state.libraryProject == "Alpha Project" && state.workspace.selectedProject == "Alpha Project"
                   && state.newNoteProject == noteDestination && state.newTaskDraft.destination == taskDestination,
                   "Project Search keeps the Alpha Library and capture destinations unchanged")
    }

    @MainActor private static func checkPagingAndResponsiveColumns(_ fixture: SearchWindowFixture,
                                                                    hosting: NSView, window: NSWindow) throws {
        let state = fixture.state
        state.updateGlobalSearch(commonQuery)
        state.searchDateAnchor = nil
        state.searchSelectedResultID = nil
        resize(window, hosting: hosting, width: 380)
        try expectNativeHostingWidth(380, window: window, hosting: hosting, context: "Compact Search")
        let groups = state.searchDateGroups
        try expect(groups.count == 6 && groups.map(\.day) == groups.map(\.day).sorted(by: >),
                   "Date board groups six real saved days newest first")
        let newest = groups[0].day
        if state.searchDateAnchor == nil { state.searchDateAnchor = newest; settle() }
        try expect(visibleColumnIDs(in: hosting, window: window) == [newest],
                   "A 380-point window presents one real date column")
        // Full BoardView follows BoardResizeGeometry's 380-point content
        // minimum; the adjacent 400-point width checks compact reflow too.
        resize(window, hosting: hosting, width: 400)
        try expectNativeHostingWidth(400, window: window, hosting: hosting, context: "400-point Search")
        try expect(visibleColumnIDs(in: hosting, window: window).count == 1,
                   "The Search content remains one bounded column at a supported 400-point width")
        resize(window, hosting: hosting, width: 380)
        try expectNativeHostingWidth(380, window: window, hosting: hosting, context: "Restored compact Search")

        try press(hosting, id: "search-older-dates")
        let pagedAnchor = groups[1].day
        try expect(state.searchDateAnchor == pagedAnchor, "Older paging advances by the visible one-column page")
        resize(window, hosting: hosting, width: 736)
        try expectNativeHostingWidth(736, window: window, hosting: hosting, context: "Two-column Search")
        try expect(state.searchDateAnchor == pagedAnchor
                   && visibleColumnIDs(in: hosting, window: window) == Array(groups[1...2].map(\.day)),
                   "A 736-point resize keeps the exact anchor and presents two dates")
        let twoColumns = nativeViewports(in: hosting)
        try expect(twoColumns.count == 2 && Set(twoColumns.compactMap { $0.scrollView.map(ObjectIdentifier.init) }).count == 2,
                   "Each visible two-column date owns an independent native scroll viewport")
        resize(window, hosting: hosting, width: 1_060)
        try expectNativeHostingWidth(1_060, window: window, hosting: hosting, context: "Three-column Search")
        try expect(state.searchDateAnchor == pagedAnchor
                   && visibleColumnIDs(in: hosting, window: window) == Array(groups[1...3].map(\.day)),
                   "A 1060-point resize keeps the exact anchor and presents three dates")
        let threeColumns = nativeViewports(in: hosting)
        try expect(threeColumns.count == 3 && Set(threeColumns.compactMap { $0.scrollView.map(ObjectIdentifier.init) }).count == 3,
                   "All three visible date columns bind to distinct bounded scroll viewports")
        resize(window, hosting: hosting, width: 380)
        try expectNativeHostingWidth(380, window: window, hosting: hosting, context: "Shrunk Search")
        try expect(state.searchDateAnchor == pagedAnchor
                   && visibleColumnIDs(in: hosting, window: window) == [pagedAnchor],
                   "Shrinking does not snap the date anchor to a page boundary")
        try press(hosting, id: "search-newer-dates")
        try expect(state.searchDateAnchor == newest, "Newer paging returns to the newest date")
    }

    @MainActor private static func checkCaptureRouting(_ fixture: SearchWindowFixture,
                                                        hosting: NSView, window: NSWindow) async throws {
        let state = fixture.state
        resize(window, hosting: hosting, width: 380)
        state.updateGlobalSearch(commonQuery)
        state.searchDateAnchor = state.searchDateGroups[0].day
        state.searchSelectedResultID = nil
        try await waitForNativeUI()
        let capture = fixture.datedCaptures[0]
        let query = state.query
        let anchor = state.searchDateAnchor
        try press(hosting, id: "search-select-\(capture.id.uuidString)")
        try await waitForNativeUI()
        try expect(state.route == .detail && state.selectedCapture?.id == capture.id && state.detailFocus == nil,
                   "An ordinary compact Search content action opens capture Preview")
        try press(hosting, id: "board-back")
        try await waitForNativeUI()
        try expect(state.route == .search && state.query == query && state.searchDateAnchor == anchor
                   && state.searchSelectedResultID == "capture:\(capture.id.uuidString)",
                   "Back restores the compact Search query, date and selected result")

        state.searchSelectedResultID = nil
        resize(window, hosting: hosting, width: 1_060)
        try await waitForNativeUI()
        let scope = (project: state.searchProject, unfiled: state.searchUnfiledOnly,
                     filter: state.filter, source: state.searchSource, content: state.searchScope)
        let historyIndex = state.navigationHistory.index
        try press(hosting, id: "search-select-\(capture.id.uuidString)")
        try await waitForNativeUI()
        try expect(state.route == .detail && state.selectedCapture?.id == capture.id && state.detailFocus == nil
                   && state.searchSelectedResultID == "capture:\(capture.id.uuidString)",
                   "An ordinary expanded Search content action opens the same in-app capture Preview")
        try expect((try node(in: hosting, id: "detail-pane-preview")).frame.width > 200,
                   "Wide Search opens the mounted production Detail content pane immediately")
        try expect(state.libraryProject == "Alpha Project"
                   && state.newNoteProject == "Alpha Project"
                   && state.newTaskDraft.destination == ComposerDestination(projectName: "Alpha Project"),
                   "Capture preview does not replace the Library or composer destination")
        try press(hosting, id: "board-back")
        try await waitForNativeUI()
        try expect(state.route == .search && state.query == query && state.searchDateAnchor == anchor
                   && state.searchSelectedResultID == "capture:\(capture.id.uuidString)"
                   && state.searchProject == scope.project && state.searchUnfiledOnly == scope.unfiled
                   && state.filter == scope.filter && state.searchSource == scope.source && state.searchScope == scope.content
                   && state.navigationHistory.index == historyIndex,
                   "Real Back restores expanded Search query, date, scope, selection and history position")
        try expect((try node(in: hosting, id: "search-preview")).frame.width > 200,
                   "The restored wide Search selection still exposes its production inspector")
    }

    @MainActor private static func checkIndependentColumnViewports(_ fixture: SearchWindowFixture,
                                                                    hosting: NSView, window: NSWindow) async throws {
        let state = fixture.state
        resize(window, hosting: hosting, width: 1_060)
        state.updateGlobalSearch(columnViewportQuery)
        let groups = state.searchDateGroups
        try expect(groups.count == 3 && groups.allSatisfy { $0.items.count == 50 },
                   "The independent viewport fixture has fifty rows on each of three dates")
        state.searchDateAnchor = groups[0].day
        state.searchColumnScrollIDs.removeAll()
        try await waitForNativeUI(400)
        let columns = nativeViewports(in: hosting).sorted {
            $0.convert($0.bounds, to: hosting).minX < $1.convert($1.bounds, to: hosting).minX
        }
        try expect(columns.count == 3, "Three date columns expose three independent native clip views")
        var remembered: [String: String] = [:]
        for index in groups.indices {
            let targetRows = [12, 25, 38]
            let target = groups[index].items[targetRows[index]].id
            state.searchColumnScrollIDs[groups[index].day] = target
            try await waitForNativeUI(650)
            try scroll(columns[index], to: target)
            try await waitForNativeUI(180)
            guard let actual = WorkspaceZoomScrollAnchors.remember(near: columns[index]) else {
                throw NSError(domain: "SearchWindowTests", code: 16,
                              userInfo: [NSLocalizedDescriptionKey: "The real date viewport has no visible row marker"])
            }
            try expect(actual.itemID == target && abs(actual.offset - 37) < 2,
                       "Column \(index + 1) reports the intended row \(target)+37; actual=\(actual), geometry=\(viewportGeometry(in: hosting))")
            try expect(state.searchColumnScrollIDs[groups[index].day] == actual.itemID,
                       "Column \(index + 1) remembers its actual first visible row; geometry \(viewportGeometry(in: hosting))")
            for (day, id) in remembered {
                try expect(state.searchColumnScrollIDs[day] == id,
                           "Scrolling column \(index + 1) does not overwrite another date's viewport")
            }
            remembered[groups[index].day] = actual.itemID
        }
        try expect(Set(remembered.values).count == 3,
                   "Three date columns retain three independent presentation IDs")
    }

    /// Exercise the real mounted column's deferred native bounds callback.
    /// Refining the query in that gap must invalidate the old binding, without
    /// asking a variable-height native table to remeasure itself from layout.
    @MainActor private static func checkDeferredViewportResetRace(_ fixture: SearchWindowFixture,
                                                                  hosting: NSView, window: NSWindow) async throws {
        let state = fixture.state
        resize(window, hosting: hosting, width: 380)
        state.updateGlobalSearch(columnViewportQuery)
        guard let group = state.searchDateGroups.first else { return }
        state.searchDateAnchor = group.day
        let target = group.items[12].id
        state.searchColumnScrollIDs[group.day] = target
        try await waitForNativeUI(650)
        guard let viewport = nativeViewports(in: hosting).first, let clip = viewport.scrollView?.contentView else {
            throw NSError(domain: "SearchWindowTests", code: 17,
                          userInfo: [NSLocalizedDescriptionKey: "The deferred-race fixture has no real native Search viewport"])
        }
        try scroll(viewport, to: target)
        try await waitForNativeUI(120)
        try expect(clip.postsBoundsChangedNotifications,
                   "The real bounded viewport installs its native bounds observer")

        let changedRow = group.items[13].id
        state.searchColumnScrollIDs.removeAll()
        try scroll(viewport, to: changedRow, offset: 0, announcesUserGesture: false)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        try expect(state.searchColumnScrollIDs.isEmpty,
                   "Native bounds notifications defer Search state writes beyond the current layout turn")
        try await waitForNativeUI(120)
        try expect(state.searchColumnScrollIDs[group.day] == changedRow,
                   "The real deferred viewport callback remembers the changed first visible row")

        state.searchColumnScrollIDs.removeAll()
        let revision = state.searchPositionRevision
        try scroll(viewport, to: target, offset: 0, announcesUserGesture: false)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        state.query = "viewport deferred reset replacement"
        try expect(state.searchPositionRevision == revision &+ 1 && state.searchColumnScrollIDs.isEmpty,
                   "Changing Search words synchronously clears position and advances its generation")
        try await waitForNativeUI(180)
        try expect(state.searchColumnScrollIDs.isEmpty,
                   "A deferred old-column callback cannot repopulate position after the query reset")
    }

    @MainActor private static func checkResultKeyboard(_ fixture: SearchWindowFixture,
                                                        hosting: NSView, window: NSWindow,
                                                        application: NSApplication) async throws {
        guard !skipsKeyboardVerification else { return }
        let state = fixture.state
        resize(window, hosting: hosting, width: 380)
        state.updateGlobalSearch(columnViewportQuery)
        guard let group = state.searchDateGroups.first else { return }
        state.searchDateAnchor = group.day
        let index = 15 // Deliberately cross a lazy-group boundary in both directions.
        let target = group.items[index]
        state.searchColumnScrollIDs[group.day] = target.id
        try await waitForNativeUI(650)
        guard let capture = target.captureEntry?.capture,
              let nextCapture = group.items[index + 1].captureEntry?.capture,
              let viewport = nativeViewports(in: hosting).first else { return }
        try scroll(viewport, to: target.id)
        try await waitForNativeUI(120)
        let control = try node(in: hosting, id: "search-select-\(nextCapture.id.uuidString)")
        try expect(control.requestFocus(), "A real Search result accepts native keyboard focus")
        try await waitForNativeUI(100)
        let beforeUp = WorkspaceZoomScrollAnchors.remember(near: viewport)
        try expect(state.searchColumnScrollIDs[group.day] == target.id && beforeUp?.itemID == target.id
                   && abs((beforeUp?.offset ?? -100) - 37) < 2,
                   "The following card has native focus while the preceding row remains clipped and is the observed position")
        sendKey(application, window: window, code: 126, characters: "\u{f700}")
        try await waitForNativeUI(650)
        guard let targetFrame = viewport.materializedRows[target.id], let clip = viewport.scrollView?.contentView else {
            throw NSError(domain: "SearchWindowTests", code: 18,
                          userInfo: [NSLocalizedDescriptionKey: "Same-ID keyboard reveal lost its actual target row"])
        }
        try expect(state.searchSelectedResultID == target.id && state.searchColumnScrollIDs[group.day] == target.id
                   && targetFrame.minY >= clip.bounds.minY - 0.5,
                   "Up reveals the preceding card's heading even when its ID already equals the observed viewport position")
        sendKey(application, window: window, code: 125, characters: "\u{f701}")
        try await waitForNativeUI(650)
        let next = group.items[index + 1]
        try expect(state.route == .search && state.searchSelectedResultID == next.id
                   && nativeViewports(in: hosting).first?.materializedRows[next.id] != nil,
                   "Down moves focus and selection to a materialized result across a lazy-group boundary")
        sendKey(application, window: window, code: 126, characters: "\u{f700}")
        try await waitForNativeUI(450)
        try expect(state.searchSelectedResultID == target.id,
                   "Up returns keyboard selection to the preceding result across the group boundary")
        sendKey(application, window: window, code: 36, characters: "\r")
        try await waitForNativeUI(150)
        try expect(state.route == .detail && state.selectedCapture?.id == capture.id,
                   "Return opens the keyboard-selected Search result's actual capture")
        try press(hosting, id: "board-back")
        try await waitForNativeUI(650)
        try expect(state.route == .search && state.searchSelectedResultID == target.id,
                   "Back retains the keyboard-selected result after native Return activation")
    }

    @MainActor private static func checkNoteRouting(_ fixture: SearchWindowFixture,
                                                     hosting: NSView, window: NSWindow) async throws {
        let state = fixture.state
        resize(window, hosting: hosting, width: 736)
        state.updateGlobalSearch("nebula notebook")
        state.searchDateAnchor = state.searchDateGroups.first?.day
        try await waitForNativeUI()
        let query = state.query
        let anchor = state.searchDateAnchor
        _ = try labeledNode(in: hosting, prefix: "Open Alpha Project notes")
        try await waitForNativeUI()
        try expect(state.route == .searchNote && state.selectedSearchNote?.projectName == "Alpha Project",
                   "A project-note result opens the editable Search note route")
        try expect((try node(in: hosting, id: "workspace-scratchpad")).frame.height >= 100,
                   "Search notes use the native autosaving scratchpad editor")
        guard let editor = editableTextView(in: hosting) else {
            throw NSError(domain: "SearchWindowTests", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "Search note has no native editable text view"])
        }
        let edited = "nebula notebook observations — saved through the native editor"
        _ = window.makeFirstResponder(editor)
        editor.insertText(edited, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await waitForNativeUI(100)
        try expect(state.workspace.scratchpad(project: "Alpha Project") == edited,
                   "Typing in the Search note editor autosaves to the displayed note context")
        try press(hosting, id: "board-back")
        try await waitForNativeUI()
        try expect(state.route == .search && state.query == query && state.searchDateAnchor == anchor
                   && state.searchSelectedResultID == "note:project:Alpha Project",
                   "Back returns to the same note result and date position")
        try expect(state.libraryProject == "Alpha Project"
                   && state.newNoteProject == "Alpha Project"
                   && state.newTaskDraft.destination == ComposerDestination(projectName: "Alpha Project"),
                   "Editing a Search note leaves capture and composer destinations unchanged")
    }

    /// macOS may render a SwiftUI menu picker as a virtual AXPopUpButton
    /// backed by a native focus proxy. Verify both AX focus and the resulting
    /// own-window first responder instead of requiring one implementation class.
    @MainActor private static func focusProjectFilter(in popover: (NSWindow, NSView)) async throws -> NSView {
        if let popup = popupButton(in: popover.1, containing: "All projects") {
            try expect(popover.0.makeFirstResponder(popup), "Keyboard focus enters the native Project filter")
            return popup
        }
        let target = try node(in: popover.1, id: "search-project-picker")
        try expect(target.role == "AXPopUpButton" && target.frame.width > 0 && target.frame.height > 0
            && popover.0.frame.insetBy(dx: -1, dy: -1).contains(target.frame),
            "The Project picker is an accessible, visible control inside Search filters")
        try expect(target.requestFocus(), "The virtual Project picker exposes AppKit's keyboard-focus request")
        for _ in 0..<20 {
            try await waitForNativeUI(20)
            if try node(in: popover.1, id: "search-project-picker").focused,
               (popover.0.firstResponder as? NSView)?.window === popover.0 { break }
        }
        let focused = try node(in: popover.1, id: "search-project-picker")
        guard focused.focused, let responder = popover.0.firstResponder as? NSView,
              responder.window === popover.0 else {
            throw NSError(domain: "SearchWindowTests", code: 16,
                userInfo: [NSLocalizedDescriptionKey: "Project popup must obtain actual AX focus and a native first responder in its own popover; AXFocused=\(focused.focused), responder=\(responderDescription(popover.0.firstResponder)), role=\(focused.role)"])
        }
        return responder
    }

    @MainActor private static func openBubbleProjectMenu(in filterView: NSView) async throws {
        try press(filterView, id: "search-project-picker")
        // The popover mounts its nested SwiftUI menu on the main actor. Wait
        // for a visible project choice, leaving that actor available between reads.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            try await waitForNativeUI(40)
            if let menu = lookupNode(in: filterView, id: "bubble-action-menu").0,
               menu.label == "Choose a project",
               let first = lookupNode(in: filterView, id: "Choose a project-choice-all").0,
               first.role == "AXButton", first.frame.width > 0, first.frame.height > 0 { return }
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw NSError(domain: "SearchWindowTests", code: 17,
                      userInfo: [NSLocalizedDescriptionKey: "The Project button did not present its visible All projects choice in Search filters"])
    }

    @MainActor private static func checkFilterKeyboard(_ filterPopover: (NSWindow, NSView),
                                                        hosting: NSView, state: AppState,
                                                        application: NSApplication) async throws {
        application.activate(ignoringOtherApps: true)
        filterPopover.0.makeKey()
        if try node(in: filterPopover.1, id: "search-project-picker").role == "AXButton" {
            func sendMenuKey(_ code: UInt16, _ chars: String) async throws {
                guard let key = application.keyWindow else {
                    throw NSError(domain: "SearchWindowTests", code: 17,
                                  userInfo: [NSLocalizedDescriptionKey: "Search filters need a key window to receive physical keys"])
                }
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: key.windowNumber,
                    context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
                application.postEvent(event, atStart: false)
                try await waitForNativeUI(200)
            }
            func keyContext() -> String {
                let key = application.keyWindow
                return "target=\(filterPopover.0.windowNumber) key=\(key?.windowNumber.description ?? "nil")"
                    + " responder=\(responderDescription(filterPopover.0.firstResponder))"
                    + " menu=\(lookupNode(in: filterPopover.1, id: "bubble-action-menu").0 != nil)"
                    + " filters=\(popover(containing: "search-filters-popover")?.0.windowNumber.description ?? "nil")"
            }
            try await openBubbleProjectMenu(in: filterPopover.1)
            let keyBefore = keyContext()
            try await sendMenuKey(125, "\u{f701}")
            try await sendMenuKey(36, "\r")
            try expect(lookupNode(in: filterPopover.1, id: "bubble-action-menu").0 == nil
                       && filterPopover.0.isVisible && state.searchUnfiledOnly,
                       "Down and Return choose a Bubble project while retaining the parent Search filters (before: \(keyBefore), after: \(keyContext()))")
            try await openBubbleProjectMenu(in: filterPopover.1)
            try await sendMenuKey(53, "\u{1b}")
            try expect(lookupNode(in: filterPopover.1, id: "bubble-action-menu").0 == nil
                       && filterPopover.0.isVisible && state.searchUnfiledOnly,
                       "Escape dismisses only the open project choices")
            try await sendMenuKey(53, "\u{1b}")
            try await waitForNativeUI(240)
            try expect(popover(containing: "search-filters-popover") == nil, "Escape dismisses the parent Search filters")
            try press(hosting, id: "search-filters")
            try await waitForNativeUI(180)
            guard let reopened = popover(containing: "search-filters-popover") else {
                throw NSError(domain: "SearchWindowTests", code: 17,
                              userInfo: [NSLocalizedDescriptionKey: "Search filters should reopen for the default button"])
            }
            try expect(reopened.0.isVisible, "The Search form is open before default Return")
            try await sendMenuKey(36, "\r")
            try await waitForNativeUI(240)
            try expect(popover(containing: "search-filters-popover") == nil, "Return activates Done in the Bubble Search filters")
            keyboardNavigationVerification = "Down and Return select a project and Escape dismisses its own menu"
            return
        }
        let usesVirtualPicker = popupButton(in: filterPopover.1, containing: "All projects") == nil
        let firstFilter = try await focusProjectFilter(in: filterPopover)
        try await waitForNativeUI()
        let chosenWindow = "\(String(describing: type(of: filterPopover.0)))#\(filterPopover.0.windowNumber)"
        let keyBeforeTab = application.keyWindow.map { "\(String(describing: type(of: $0)))#\($0.windowNumber)" } ?? "nil"
        let beforeTab = filterPopover.0.firstResponder
        let responderWindow = (beforeTab as? NSView)?.window
        let keyWindow = application.keyWindow
        let focusDiagnostics = "active=\(application.isActive), chosen=\(chosenWindow)"
            + " canBecomeKey=\(filterPopover.0.canBecomeKey), isKey=\(filterPopover.0.isKeyWindow),"
            + " key=\(keyBeforeTab), keyCanBecome=\(keyWindow?.canBecomeKey.description ?? "nil"),"
            + " responder=\(responderDescription(beforeTab)),"
            + " responderWindow=\(responderWindow.map { "\(String(describing: type(of: $0)))#\($0.windowNumber)" } ?? "nil"),"
            + " parent=\(filterPopover.0.parent.map { "\(String(describing: type(of: $0)))#\($0.windowNumber)" } ?? "nil")"
        try expect(application.isActive && keyWindow != nil && responderWindow === filterPopover.0,
                   "Search filter keyboard checks have active native focus. \(focusDiagnostics)")
        let fullKeyboardAccess = application.isFullKeyboardAccessEnabled
        let nextValidKeyView = firstFilter.nextValidKeyView
        sendKey(application, window: keyWindow!, code: 48, characters: "\t")
        let afterTab = filterPopover.0.firstResponder
        let keyAfterTab = application.keyWindow.map { "\(String(describing: type(of: $0)))#\($0.windowNumber)" } ?? "nil"
        let tabDiagnostics = "\(focusDiagnostics), fullKeyboardAccess=\(fullKeyboardAccess),"
            + " nextKeyView=\(responderDescription(firstFilter.nextKeyView)),"
            + " nextValidKeyView=\(responderDescription(nextValidKeyView)),"
            + " afterTab=\(responderDescription(afterTab)), keyAfterTab=\(keyAfterTab),"
            + " keyResponder=\(responderDescription(application.keyWindow?.firstResponder)),"
            + " visible windows=[\(matchingWindowDiagnostics(application, id: "search-filters-popover"))]"
        if fullKeyboardAccess {
            try expect(afterTab != nil && afterTab !== beforeTab && (afterTab as? NSView)?.window === filterPopover.0,
                       "Tab advances between native controls inside Search filters. \(tabDiagnostics)")
        } else {
            // AppKit excludes popup/button controls from the Tab loop when the
            // user's Keyboard Navigation preference is off. Verify that native
            // behavior without changing the preference or fabricating a loop.
            let nativeFocusRetained: Bool
            if usesVirtualPicker {
                nativeFocusRetained = try node(in: filterPopover.1, id: "search-project-picker").focused
            } else {
                nativeFocusRetained = !firstFilter.canBecomeKeyView && nextValidKeyView == nil
            }
            try expect(nativeFocusRetained
                       && afterTab === beforeTab && (afterTab as? NSView)?.window === filterPopover.0
                       && popover(containing: "search-filters-popover")?.0 === filterPopover.0,
                       "Tab respects disabled Keyboard Navigation and retains Search filter focus. \(tabDiagnostics)")
        }
        sendKey(application, window: application.keyWindow ?? keyWindow!, code: 53, characters: "\u{1b}")
        try await waitForNativeUI()
        let afterEscape = filterPopover.0.firstResponder
        let keyAfterEscape = application.keyWindow.map { "\(String(describing: type(of: $0)))#\($0.windowNumber)" } ?? "nil"
        var stillPresented = popover(containing: "search-filters-popover")
        for _ in 0..<6 where stillPresented != nil {
            try await waitForNativeUI()
            stillPresented = popover(containing: "search-filters-popover")
        }
        var escapeDiagnostics = ""
        if let stillPresented {
            let diagnosticDirectory = evidenceRoot().appendingPathComponent("diagnostics", isDirectory: true)
            try? FileManager.default.createDirectory(at: diagnosticDirectory, withIntermediateDirectories: true)
            let popoverScreenshot = diagnosticDirectory.appendingPathComponent("search-filter-escape-selected-window@2x.png")
            let boardScreenshot = diagnosticDirectory.appendingPathComponent("search-filter-escape-board@2x.png")
            var screenshotResults: [String] = []
            do {
                _ = try snapshot(filterPopover.1, to: popoverScreenshot)
                screenshotResults.append(popoverScreenshot.path)
            } catch { screenshotResults.append("selected window failed: \(error)") }
            do {
                _ = try snapshot(hosting, to: boardScreenshot)
                screenshotResults.append(boardScreenshot.path)
            } catch { screenshotResults.append("board failed: \(error)") }
            let stillNodes = nodes(in: stillPresented.1).filter {
                $0.identifier != nil || $0.label != nil
            }.prefix(80).map {
                "\($0.identifier ?? "-")/\($0.label ?? "-")@\(NSStringFromRect($0.frame))"
            }.joined(separator: "; ")
            escapeDiagnostics = " chosen=\(chosenWindow), key before Tab=\(keyBeforeTab), after Tab=\(keyAfterTab),"
                + " after Escape=\(keyAfterEscape), responders before=\(responderDescription(beforeTab)),"
                + " afterTab=\(responderDescription(afterTab)), afterEscape=\(responderDescription(afterEscape)),"
                + " still=\(String(describing: type(of: stillPresented.0)))#\(stillPresented.0.windowNumber),"
                + " visible windows=[\(matchingWindowDiagnostics(application, id: "search-filters-popover"))],"
                + " still AX=[\(stillNodes)], screenshots=\(screenshotResults)"
        }
        try expect(stillPresented == nil,
                   "Escape closes the Search filter popover.\(escapeDiagnostics)")

        try press(hosting, id: "search-filters")
        try await waitForNativeUI(100)
        guard let returnPopover = popover(containing: "search-filters-popover") else {
            throw NSError(domain: "SearchWindowTests", code: 17,
                          userInfo: [NSLocalizedDescriptionKey: "Search filters did not reopen for the native Return action"])
        }
        returnPopover.0.makeKey()
        _ = try await focusProjectFilter(in: returnPopover)
        try await waitForNativeUI()
        try expect(application.isActive && (returnPopover.0.firstResponder as? NSView)?.window === returnPopover.0,
                   "Return starts with active native focus inside Search filters")
        sendKey(application, window: application.keyWindow ?? returnPopover.0, code: 36, characters: "\r")
        try await waitForNativeUI()
        var returnStillPresented = popover(containing: "search-filters-popover")
        for _ in 0..<6 where returnStillPresented != nil {
            try await waitForNativeUI()
            returnStillPresented = popover(containing: "search-filters-popover")
        }
        try expect(returnStillPresented == nil,
                   "Return activates the native Done button in Search filters. "
                   + matchingWindowDiagnostics(application, id: "search-filters-popover"))
        keyboardNavigationVerification = fullKeyboardAccess
            ? "Tab traversed native controls with Keyboard Navigation enabled"
            : "Tab retained filter focus with Keyboard Navigation disabled"
    }

    @MainActor private static func closeFilterUsingDone(_ filterPopover: (NSWindow, NSView)) async throws {
        _ = try labeledNode(in: filterPopover.1, prefix: "Done")
        try await waitForNativeUI()
        var stillPresented = popover(containing: "search-filters-popover")
        for _ in 0..<6 where stillPresented != nil {
            try await waitForNativeUI()
            stillPresented = popover(containing: "search-filters-popover")
        }
        try expect(stillPresented == nil, "The native Done action closes Search filters")
    }

    /// Native control-action coverage supplements, and never replaces, the
    /// unchanged focus/Tab/Escape/Return checks above. Explicit state changes
    /// below are solely the external-update cases, not user-selection evidence.
    @MainActor private static func checkNativeProjectMenu(_ fixture: SearchWindowFixture,
                                                           hosting: NSView, window: NSWindow,
                                                           application: NSApplication) async throws {
        let state = fixture.state
        let originalWorkspace = state.workspace.snapshot
        let originalDarkMode = fixture.theme.darkModeEnabled
        let query = state.query
        let libraryProject = state.libraryProject
        let noteProject = state.newNoteProject
        let taskDestination = state.newTaskDraft.destination
        let longName = "Fictional " + String(repeating: "very long project name ", count: 6) + "end"
        let insertedName = "Aardvark mounted insertion"
        for name in ["All projects", "Unfiled", longName, insertedName] {
            try expect(!state.allProjectNames.contains(name), "Project menu edge-case fixture starts without \(name)")
        }
        for name in ["All projects", "Unfiled", longName] {
            try state.workspace.createProject(name: name, colorHex: "7568D8")
        }
        try await waitForNativeUI()

        func openFilters() async throws -> (NSWindow, NSView) {
            try press(hosting, id: "search-filters")
            for _ in 0..<8 {
                try await waitForNativeUI(80)
                if let result = popover(containing: "search-filters-popover") { return result }
            }
            throw NSError(domain: "SearchWindowTests", code: 18,
                userInfo: [NSLocalizedDescriptionKey: "Project control-action fixture requires the actual Search filter popover"])
        }
        func nativePopup(_ presented: (NSWindow, NSView)) throws -> NSPopUpButton {
            guard let popup = popupButton(in: presented.1, containing: "All projects") else {
                throw NSError(domain: "SearchWindowTests", code: 19,
                    userInfo: [NSLocalizedDescriptionKey: "Project filter must expose its actual NSPopUpButton for control-action checks"])
            }
            try expect(popup.window === presented.0 && popup.isDescendant(of: presented.1)
                       && !popup.isHiddenOrHasHiddenAncestor && popup.isEnabled,
                       "Project action targets the enabled native control in its own visible popover")
            return popup
        }
        func assertChoices(_ popup: NSPopUpButton) throws {
            try expect(popup.itemArray.map(\.title) == ["All projects", "Unfiled"] + state.allProjectNames,
                       "Project menu retains both built-in scopes and every project in the existing order")
            let values = popup.itemArray.compactMap { $0.representedObject as? String }
            try expect(values == ["all", "unfiled"] + state.allProjectNames.map { "project:" + $0 }
                       && Set(values).count == values.count,
                       "Project menu identities distinguish same-titled built-in scopes and projects")
            try expect(popup.itemArray.allSatisfy { $0.isEnabled && $0.image != nil },
                       "Every project scope retains its enabled native menu item and folder/tray symbol")
        }
        func choose(_ value: String, popup: NSPopUpButton, expectedProject: String?,
                    unfiled: Bool) async throws {
            guard let item = popup.itemArray.first(where: { ($0.representedObject as? String) == value }),
                  let action = popup.action, popup.target != nil else {
                throw NSError(domain: "SearchWindowTests", code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "Missing real Project control action for \(value)"])
            }
            // Exercise the real control's selected item and target/action;
            // no test calls the coordinator or Search selection setter here.
            popup.select(item)
            try expect(application.sendAction(action, to: popup.target, from: popup),
                       "Native Project control dispatches its own action for \(value)")
            try await waitForNativeUI()
            try expect(state.searchProject == expectedProject && state.searchUnfiledOnly == unfiled
                       && (popup.selectedItem?.representedObject as? String) == value,
                       "Native Project action applies the exact \(value) scope")
            try expect(state.query == query && state.libraryProject == libraryProject
                       && state.newNoteProject == noteProject && state.newTaskDraft.destination == taskDestination,
                       "Native Project action keeps Search words and unrelated filing destinations")
        }

        func restore() async throws {
            state.selectSearchProject(nil)
            try state.workspace.save(originalWorkspace)
            fixture.theme.setDarkMode(originalDarkMode)
            resize(window, hosting: hosting, width: 736)
            try await waitForNativeUI()
            try expect(state.query == query && state.searchProject == nil && !state.searchUnfiledOnly,
                       "Project menu fixtures restore the unfiltered Search context for the original acceptance checks")
        }
        let presented = try await openFilters()
        if fixture.theme.workspaceStyle.usesRoundedSurfaces {
            func optionID(_ value: String) -> String { "Choose a project-choice-" + value }
            func assertOptions(in view: NSView, stage: String) throws {
                let items = nodes(in: view).filter { $0.role == "AXButton" && $0.identifier?.hasPrefix(optionID("")) == true }
                let values = ["all", "unfiled"] + state.allProjectNames.map { "project:" + $0 }
                try expect(items.map(\.identifier) == values.map(optionID),
                           "Bubble Project choices retain their sort order and unique identifiers for colliding titles (\(stage)); expected \(values.map(optionID)), actual \(items.compactMap(\.identifier))")
            }
            func select(_ value: String, project: String?, unfiled: Bool, in view: NSView) async throws {
                try await openBubbleProjectMenu(in: view)
                try press(view, id: optionID(value))
                try await waitForNativeUI(200)
                try expect(lookupNode(in: view, id: "bubble-action-menu").0 == nil
                           && state.searchProject == project && state.searchUnfiledOnly == unfiled
                           && state.query == query && state.libraryProject == libraryProject
                           && state.newNoteProject == noteProject && state.newTaskDraft.destination == taskDestination,
                           "An accessible Bubble Project action closes once and applies the exact scope " + value)
            }
            try await openBubbleProjectMenu(in: presented.1)
            try assertOptions(in: presented.1, stage: "initial choices")
            try expect(try node(in: presented.1, id: optionID("all")).label == node(in: presented.1, id: optionID("project:All projects")).label,
                       "The built-in All projects and same-named saved project have separate controls")
            try press(presented.1, id: optionID("all"))
            try await waitForNativeUI(200)
            for (value, project, unfiled) in [("project:Beta Studio", "Beta Studio" as String?, false),
                                              ("unfiled", nil, true), ("project:All projects", "All projects", false),
                                              ("project:Unfiled", "Unfiled", false), ("all", nil, false)] {
                try await select(value, project: project, unfiled: unfiled, in: presented.1)
                if project == "Beta Studio" {
                    let matches = state.searchDateGroups.flatMap(\.captureEntries)
                    try expect(!matches.isEmpty && matches.allSatisfy { $0.capture.projectName == project },
                               "Selecting the Beta Bubble filters the actual Search results")
                }
            }
            state.selectSearchProject("Beta Studio")
            let externalRevision = state.searchPositionRevision
            try state.workspace.createProject(name: insertedName, colorHex: "7568D8")
            try await openBubbleProjectMenu(in: presented.1)
            try assertOptions(in: presented.1, stage: "after project insertion")
            var removed = state.workspace.snapshot
            for name in [insertedName, "All projects", "Beta Studio"] {
                removed.scratchpads.removeValue(forKey: WorkspaceSnapshot.projectKey(name))
                removed.projectColors?.removeValue(forKey: name)
            }
            try state.workspace.save(removed)
            try await waitForNativeUI(170)
            try assertOptions(in: presented.1, stage: "after mounted project removal")
            try expect(state.searchPositionRevision == externalRevision && state.searchProject == "Beta Studio",
                       "Live insertion and removal preserve the selection without sending a filtering action")
            try press(presented.1, id: optionID("all"))
            try await waitForNativeUI(200)
            try await closeFilterUsingDone(presented)
            let renders = evidenceRoot().appendingPathComponent("renders", isDirectory: true)
            try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
            for dark in [false, true] {
                fixture.theme.setDarkMode(dark)
                for width in [380, 400] {
                    resize(window, hosting: hosting, width: CGFloat(width))
                    let compact = try await openFilters()
                    try await select("project:" + longName, project: longName, unfiled: false, in: compact.1)
                    let frame = try node(in: compact.1, id: "search-project-picker").frame
                    try expect(frame.width >= 80 && frame.height >= 16 && compact.0.frame.insetBy(dx: -1, dy: -1).contains(frame),
                               "The selected long project remains usable inside the compact Bubble filter")
                    try await openBubbleProjectMenu(in: compact.1)
                    let longOption = try node(in: compact.1, id: optionID("project:" + longName))
                    try expect(longOption.label == longName && longOption.frame.width <= compact.0.frame.width,
                               "The Bubble choice exposes the complete title without extending outside its menu")
                    var record = try snapshot(compact.1, to: renders.appendingPathComponent(
                        "search-project-picker-long-\(dark ? "dark" : "light")-\(width)@2x.png"))
                    record["appearance"] = dark ? "dark" : "light"
                    record["boardWidth"] = width
                    record["selectedFullTitle"] = longName
                    record["nativeControlFrame"] = NSStringFromRect(frame)
                    record["surface"] = "Bubble Search project menu with long title"
                    projectPickerScreenshots.append(record)
                    try press(compact.1, id: optionID("all"))
                    try await waitForNativeUI(200)
                    try await closeFilterUsingDone(compact)
                }
            }
            try await restore()
            return
        }
        let popup = try nativePopup(presented)
        try assertChoices(popup)
        try expect(popup.itemArray.filter { $0.title == "All projects" }.count == 2
                   && popup.itemArray.filter { $0.title == "Unfiled" }.count == 2,
                   "The native menu actually contains both pairs of colliding display titles")
        try await choose("project:Beta Studio", popup: popup, expectedProject: "Beta Studio", unfiled: false)
        let betaMatches = state.searchDateGroups.flatMap(\.captureEntries)
        try expect(!betaMatches.isEmpty && betaMatches.allSatisfy { $0.capture.projectName == "Beta Studio" },
                   "The native project action changes actual Search results to the selected project")
        try await choose("unfiled", popup: popup, expectedProject: nil, unfiled: true)
        try await choose("all", popup: popup, expectedProject: nil, unfiled: false)
        try await choose("project:All projects", popup: popup, expectedProject: "All projects", unfiled: false)
        try await choose("all", popup: popup, expectedProject: nil, unfiled: false)
        try await choose("project:Unfiled", popup: popup, expectedProject: "Unfiled", unfiled: false)
        try await choose("unfiled", popup: popup, expectedProject: nil, unfiled: true)

        let unchangedMenu = popup.menu
        // The native control must also follow selection changes made elsewhere.
        state.selectSearchProject("Beta Studio")
        let externalRevision = state.searchPositionRevision
        try await waitForNativeUI()
        try expect(try nativePopup(presented) === popup && popup.menu === unchangedMenu
                   && (popup.selectedItem?.representedObject as? String) == "project:Beta Studio"
                   && state.searchPositionRevision == externalRevision && !state.searchUnfiledOnly,
                   "External selection updates the same native control without rebuilding choices or emitting a second action")
        let oldIndex = popup.indexOfSelectedItem
        try state.workspace.createProject(name: insertedName, colorHex: "7568D8")
        try await waitForNativeUI()
        try assertChoices(popup)
        try expect(try nativePopup(presented) === popup && popup.indexOfSelectedItem != oldIndex
                   && (popup.selectedItem?.representedObject as? String) == "project:Beta Studio"
                   && state.searchProject == "Beta Studio" && state.searchPositionRevision == externalRevision,
                   "A live sorted insertion changes indices while preserving selected project identity and the mounted control")

        var removed = state.workspace.snapshot
        for name in [insertedName, "All projects"] {
            removed.scratchpads.removeValue(forKey: WorkspaceSnapshot.projectKey(name))
            removed.projectColors?.removeValue(forKey: name)
        }
        try state.workspace.save(removed)
        try await waitForNativeUI()
        try assertChoices(popup)
        try expect(try nativePopup(presented) === popup
                   && (popup.selectedItem?.representedObject as? String) == "project:Beta Studio"
                   && popup.itemArray.allSatisfy { ($0.representedObject as? String) != "project:All projects" },
                   "Mounted removal discards stale project choices without losing the selected project or its native control")

        try await choose("project:Unfiled", popup: popup, expectedProject: "Unfiled", unfiled: false)
        removed = state.workspace.snapshot
        removed.scratchpads.removeValue(forKey: WorkspaceSnapshot.projectKey("Unfiled"))
        removed.projectColors?.removeValue(forKey: "Unfiled")
        try state.workspace.save(removed)
        try await waitForNativeUI()
        try assertChoices(popup)
        try expect(popup.selectedItem == nil && state.searchProject == "Unfiled" && !state.searchUnfiledOnly,
                   "External removal of the selected item does not fabricate an All projects or Unfiled action")
        try await choose("all", popup: popup, expectedProject: nil, unfiled: false)
        try await closeFilterUsingDone(presented)

        let renderDirectory = evidenceRoot().appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: renderDirectory, withIntermediateDirectories: true)
        for dark in [false, true] {
            fixture.theme.setDarkMode(dark)
            // These popovers are attached to a full Board; keep its minimum
            // content width of 380 points instead of an unsupported 320-point host.
            for width in [380, 400] {
                resize(window, hosting: hosting, width: CGFloat(width))
                try await waitForNativeUI()
                let compact = try await openFilters()
                let compactPopup = try nativePopup(compact)
                try await choose("project:" + longName, popup: compactPopup, expectedProject: longName, unfiled: false)
                let frame = compactPopup.convert(compactPopup.bounds, to: compact.1)
                let screenFrame = compact.0.convertToScreen(compactPopup.convert(compactPopup.bounds, to: nil))
                let label = nodes(in: compact.1).first { $0.role == "AXStaticText" && $0.label == "Project" }
                try expect(frame.width >= 80 && frame.height >= 16
                           && compact.1.bounds.insetBy(dx: -1, dy: -1).contains(frame)
                           && compact.0.frame.insetBy(dx: -1, dy: -1).contains(screenFrame),
                           "The long-name native Project control remains usable and inside the \(width)-point board's filter popover")
                try expect(label != nil && label!.frame.maxX <= screenFrame.minX + 1
                           && abs(label!.frame.midY - screenFrame.midY) <= 4,
                           "The Project label remains beside and vertically aligned with the long-name control")
                try expect(compactPopup.selectedItem?.title == longName
                           && compactPopup.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (dark ? .darkAqua : .aqua),
                           "The native menu retains the entire long title and follows the app's chosen appearance")
                var record = try snapshot(compact.1, to: renderDirectory.appendingPathComponent(
                    "search-project-picker-long-\(dark ? "dark" : "light")-\(width)@2x.png"))
                record["appearance"] = dark ? "dark" : "light"
                record["boardWidth"] = width
                record["selectedFullTitle"] = longName
                record["nativeControlFrame"] = NSStringFromRect(frame)
                record["surface"] = "native Search Project menu with long title"
                projectPickerScreenshots.append(record)
                try await closeFilterUsingDone(compact)
            }
        }
        try await restore()
    }

    @MainActor private static func checkFilterReadability(_ fixture: SearchWindowFixture, hosting: NSView,
                                                         window: NSWindow) async throws {
        let state = fixture.state
        let originalTextSize = fixture.theme.textSize
        let originalWidth = hosting.bounds.width
        let query = state.query
        let project = state.searchProject
        let source = state.searchSource
        let scope = state.searchScope
        let filter = state.filter
        let aiFilter = state.searchAIWorkFilter
        defer {
            fixture.theme.setTextSize(originalTextSize)
            resize(window, hosting: hosting, width: originalWidth)
        }
        var summaryHeights: [CGFloat] = []
        for textSize in [DaBinTextSize.standard, .extraLarge] {
            fixture.theme.setTextSize(textSize)
            resize(window, hosting: hosting, width: 400)
            try await waitForNativeUI(100)
            try expectNativeHostingWidth(400, window: window, hosting: hosting,
                                         context: "Search filters at \(textSize.rawValue)% text")
            let row = try node(in: hosting, id: "search-active-filters").frame
            try expect(row.width > 0 && row.height >= 28
                       && window.frame.insetBy(dx: -1, dy: -1).contains(row),
                       "The active-filter viewport stays inside the real 400-point window at \(textSize.rawValue)% text")
            for id in ["search-chip-project", "search-chip-type", "search-chip-source", "search-chip-date",
                       "search-chip-ai-tool", "search-chip-mcp-server"] {
                let chip = try node(in: hosting, id: id).frame
                try expect(chip.width >= 28 && chip.height >= 28
                           && chip.minY >= row.minY - 1 && chip.maxY <= row.maxY + 1,
                           "\(id) retains its complete native hit target within the filter row at \(textSize.rawValue)% text")
            }
            summaryHeights.append(try node(in: hosting, id: "search-scope-summary").frame.height)
            try expect(state.query == query && state.searchProject == project && state.searchSource == source
                       && state.searchScope == scope && state.filter == filter && state.searchAIWorkFilter == aiFilter,
                       "Changing Search readability preserves every selected refinement and the query")
        }
        try expect(summaryHeights.count == 2 && summaryHeights[1] > summaryHeights[0],
                   "The actual Search summary text grows when the reader selects 140% text")
        try press(hosting, id: "search-chip-project")
        try await waitForNativeUI()
        try expect(state.searchProject == nil && state.query == query && state.searchSource == source
                   && state.searchScope == scope && state.filter == filter && state.searchAIWorkFilter == aiFilter,
                   "A native chip press at 400 points and 140% text removes only its project refinement")
        state.selectSearchProject(project)
        try await waitForNativeUI()
    }

    @MainActor private static func checkFilters(_ fixture: SearchWindowFixture, hosting: NSView,
                                                 window: NSWindow, application: NSApplication) async throws {
        let state = fixture.state
        resize(window, hosting: hosting, width: 736)
        state.updateGlobalSearch(commonQuery)
        try await waitForNativeUI()
        try press(hosting, id: "search-filters")
        try await waitForNativeUI(100)
        var filterPopover: (NSWindow, NSView)?
        for _ in 0..<8 where filterPopover == nil {
            filterPopover = popover(containing: "search-filters-popover")
            try await waitForNativeUI()
        }
        guard let filterPopover else {
            throw NSError(domain: "SearchWindowTests", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "The production Search filter popover did not open"])
        }
        for id in ["search-project-picker", "search-type-picker", "search-source-picker", "search-ai-tool-picker",
                   "search-mcp-server-picker", "search-date-mode"] {
            try expect((try node(in: filterPopover.1, id: id)).frame.width > 0,
                       "\(id) is present in the native Search filter popover")
        }
        if skipsKeyboardVerification { try await closeFilterUsingDone(filterPopover) }
        else { try await checkFilterKeyboard(filterPopover, hosting: hosting, state: state, application: application) }
        try await checkNativeProjectMenu(fixture, hosting: hosting, window: window, application: application)

        state.selectSearchProject("Alpha Project")
        state.filter = .tasks
        state.searchSource = "Fictional Editor"
        state.searchAIWorkFilter = AIWorkFilter(tool: "Claude", mcpServer: "fictional-editor")
        state.setSearchDay(fixture.datedCaptures[2].capturedAt)
        state.showSearchContext = true
        try await waitForNativeUI()
        for id in ["search-chip-project", "search-chip-type", "search-chip-source", "search-chip-date",
                   "search-chip-ai-tool", "search-chip-mcp-server"] {
            try expect((try node(in: hosting, id: id)).frame.width > 0, "\(id) is a visible removable refinement chip")
        }
        try await checkFilterReadability(fixture, hosting: hosting, window: window)
        let query = state.query
        try press(hosting, id: "search-clear-filters")
        try await waitForNativeUI()
        try expect(state.query == query && state.searchProject == nil && !state.searchUnfiledOnly
                   && state.filter == .all && state.searchSource == nil && state.searchScope == .all
                   && !state.showSearchContext,
                   "Clear filters retains the words and clears every visible refinement")
        try expect(!state.searchAIWorkFilter.isActive, "Clear filters removes both AI refinements")
    }

    @MainActor private static func checkRecyclingAndLiveInsertion(_ fixture: SearchWindowFixture,
                                                                   hosting: NSView, window: NSWindow) async throws {
        let state = fixture.state
        phase("recycling.step mount 2000-row Search query")
        resize(window, hosting: hosting, width: 380)
        state.updateGlobalSearch(viewportQuery)
        guard let group = state.searchDateGroups.first else {
            throw NSError(domain: "SearchWindowTests", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "The 2000-row viewport fixture did not match"])
        }
        state.searchDateAnchor = group.day
        try await waitForNativeUI(400)
        let columns = nativeViewports(in: hosting)
        try expect(columns.count == 1 && group.items.count == 2_000,
                   "A 2000-result day retains all logical results in one native scroll viewport")
        let viewport = columns[0]
        let realizedCount = viewport.materializedRows.count
        try expect(realizedCount > 0 && realizedCount < 80,
                   "The bounded lazy column realizes a limited set of real card surfaces (\(realizedCount) of 2000)")
        let visibleIDs = viewport.materializedRows.filter { _, frame in
            frame.intersects(viewport.scrollView?.contentView.bounds ?? .zero)
        }.keys
        var visibleAXResults = 0
        for id in visibleIDs {
            if materializedAXCard(in: hosting, rowID: id) != nil { visibleAXResults += 1 }
        }
        try expect(visibleAXResults > 0 && visibleAXResults < 80 && viewport.materializedRows.count < 80,
                   "Visible-card accessibility is reachable without materializing the archive")

        phase("recycling.step materialize real row 1000 then scroll within the card")
        let target = group.items[1_000].id
        state.searchColumnScrollIDs[group.day] = target
        try await waitForNativeUI(650)
        try scroll(viewport, to: target)
        try await waitForNativeUI(180)
        guard let before = WorkspaceZoomScrollAnchors.remember(near: viewport) else {
            throw NSError(domain: "SearchWindowTests", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "The bounded Search viewport did not expose its actual visible row"])
        }
        let remembered = before.itemID
        try expect(remembered == target && abs(before.offset - 37) < 2,
                   "Deep row navigation reaches the requested real card and preserves an intra-card reading offset")
        try expect(state.searchColumnScrollIDs[group.day] == remembered && viewport.materializedRows.count < 80,
                   "Native scrolling remembers the deep visible row while keeping card realization bounded")
        state.searchSelectedResultID = remembered
        let dateAnchor = state.searchDateAnchor
        phase("recycling.step save live matching capture")
        _ = try fixture.store.capture(text: "\(viewportQuery) live insertion", at: fixture.stressDay.addingTimeInterval(10_000),
                                      projectName: "Alpha Project")
        try await waitForNativeUI(650)
        let afterInsertion = WorkspaceZoomScrollAnchors.remember(near: viewport)
        phase("viewport diagnostic after insertion: \(viewportGeometry(in: hosting))")
        try expect(state.searchDateAnchor == dateAnchor && state.searchSelectedResultID == remembered,
                   "A live matching save keeps the date anchor and selected presentation ID")
        try expect(state.searchColumnScrollIDs[group.day] == remembered
                   && afterInsertion?.itemID == remembered && abs((afterInsertion?.offset ?? -100) - before.offset) < 2,
                   "A live matching save preserves the exact row and within-card reading offset")
        try expect(state.searchDateGroups.first(where: { $0.day == group.day })?.items.count == 2_001,
                   "The held viewport receives the new matching result")

        let capturePrefix = "capture:"
        guard remembered.hasPrefix(capturePrefix),
              let rememberedID = UUID(uuidString: String(remembered.dropFirst(capturePrefix.count))) else {
            throw NSError(domain: "SearchWindowTests", code: 13,
                          userInfo: [NSLocalizedDescriptionKey: "The remembered viewport row is not a capture presentation ID"])
        }
        phase("recycling.step open deep visible Search result")
        try press(hosting, id: "search-select-\(rememberedID.uuidString)")
        try await waitForNativeUI()
        try expect(state.route == .detail, "A visible card in the deep bounded viewport opens compact details")
        phase("recycling.step press Back from deep detail")
        try press(hosting, id: "board-back")
        try await waitForNativeUI(800)
        try expect(state.route == .search && state.searchColumnScrollIDs[group.day] == remembered,
                   "Back from a deeply scrolled result preserves the exact stored row ID")
        guard let restoredViewport = nativeViewports(in: hosting).first,
              let restored = WorkspaceZoomScrollAnchors.remember(near: restoredViewport) else {
            throw NSError(domain: "SearchWindowTests", code: 14,
                          userInfo: [NSLocalizedDescriptionKey: "The bounded date viewport did not return after capture details"])
        }
        try expect(restored.itemID == remembered && abs(restored.offset - before.offset) < 2,
                   "Back restores the same native card and its exact within-card reading position")
        try expect(restoredViewport.materializedRows.count < 80,
                   "Deep Back restoration keeps the number of native card surfaces bounded")

        // A user's first scroll takes priority over still-pending lazy reveal.
        let pending = state.searchDateGroups.first(where: { $0.day == group.day })!.items[1_800].id
        state.searchColumnScrollIDs[group.day] = pending
        try await Task.sleep(for: .milliseconds(5))
        guard let interruptedViewport = nativeViewports(in: hosting).first,
              interruptedViewport.scrollView != nil,
              let userRow = interruptedViewport.materializedRows.sorted(by: { $0.value.minY < $1.value.minY })
                .first(where: { $0.key != pending && $0.value.width > 1 && $0.value.height > 20 }) else {
            throw NSError(domain: "SearchWindowTests", code: 19,
                          userInfo: [NSLocalizedDescriptionKey: "The navigation-interruption fixture has no actual materialized row"])
        }
        try scroll(interruptedViewport, to: userRow.key, offset: 11)
        guard let userAnchor = WorkspaceZoomScrollAnchors.remember(near: interruptedViewport) else {
            throw NSError(domain: "SearchWindowTests", code: 20,
                          userInfo: [NSLocalizedDescriptionKey: "The user's interrupted native viewport has no readable anchor"])
        }
        try await waitForNativeUI(250)
        let afterUserScroll = WorkspaceZoomScrollAnchors.remember(near: interruptedViewport)
        try expect(afterUserScroll?.itemID == userAnchor.itemID
                   && abs((afterUserScroll?.offset ?? -100) - userAnchor.offset) < 2,
                   "Native user scrolling cancels a pending deep reveal and preserves its within-card offset; before=\(userAnchor), after=\(String(describing: afterUserScroll)), position=\(state.searchColumnScrollIDs), geometry=\(viewportGeometry(in: hosting))")

        // Legacy wheel events can report didLive without willStart or didEnd.
        let legacyPending = state.searchDateGroups.first(where: { $0.day == group.day })!.items[1_500].id
        state.searchColumnScrollIDs[group.day] = legacyPending
        try await Task.sleep(for: .milliseconds(5))
        guard let legacyViewport = nativeViewports(in: hosting).first,
              let legacyScroll = legacyViewport.scrollView,
              let legacyRow = legacyViewport.materializedRows.sorted(by: { $0.value.minY < $1.value.minY })
                .first(where: { $0.key != legacyPending && $0.value.width > 1 && $0.value.height > 20 }) else {
            throw NSError(domain: "SearchWindowTests", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "The legacy-wheel interruption fixture has no actual materialized row"])
        }
        try scroll(legacyViewport, to: legacyRow.key, offset: 13, announcesUserGesture: false)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: legacyScroll)
        let legacyAnchor = WorkspaceZoomScrollAnchors.remember(near: legacyViewport)
        try await waitForNativeUI(250)
        let afterLegacyScroll = WorkspaceZoomScrollAnchors.remember(near: legacyViewport)
        try expect(legacyAnchor != nil && afterLegacyScroll?.itemID == legacyAnchor?.itemID
                   && abs((afterLegacyScroll?.offset ?? -100) - (legacyAnchor?.offset ?? 100)) < 2,
                   "An unbracketed legacy wheel event cancels pending navigation and preserves its within-card offset")
    }

    @MainActor private static func benchmarkSearch(root: URL, defaults: UserDefaults) throws -> [String: Any] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = calendar.startOfDay(for: Date()).addingTimeInterval(10 * 60 * 60)
        let captures = (0..<5_000).map { index -> Capture in
            let text = index.isMultiple(of: 17) ? "perf beacon matching record \(index)" : "fictional archive record \(index)"
            let capture = Capture(capturedAt: day.addingTimeInterval(TimeInterval(index % 3_000)),
                                  kind: .text, originalText: text, title: "Performance fixture \(index)")
            capture.projectName = index.isMultiple(of: 3) ? "Alpha Project" : "Beta Studio"
            return capture
        }
        let seedStart = ProcessInfo.processInfo.systemUptime
        do { try CaptureRepository(root: root).save(captures) }
        let seedSeconds = ProcessInfo.processInfo.systemUptime - seedStart
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let autoCapture = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults),
                                             input: InputService(store: store),
                                             pasteboardProvider: { fatalError("Search benchmark must not read the clipboard") },
                                             sourceApplicationProvider: { nil })
        defer { autoCapture.shutdown(); previews.shutdown() }
        let state = AppState(store: store, previews: previews,
                             reminders: ReminderService(store: store, client: SearchWindowReminderClient()),
                             robotPlacement: RobotPlacementSettings(defaults: defaults),
                             autoCapture: autoCapture,
                             quickAccessSettings: QuickAccessSettings(defaults: defaults))
        defer { state.shutdownNotificationPresentation(); store.cancelArchiveRepair() }
        state.updateGlobalSearch("perf beacon")
        let coldStart = ProcessInfo.processInfo.systemUptime
        let coldGroups = state.searchDateGroups
        let coldSeconds = ProcessInfo.processInfo.systemUptime - coldStart
        let warmStart = ProcessInfo.processInfo.systemUptime
        var checksum = 0
        for _ in 0..<500 { checksum += state.searchDateGroups.count }
        let warmSeconds = ProcessInfo.processInfo.systemUptime - warmStart
        let matches = coldGroups.reduce(0) { $0 + $1.matchCount }
        try expect(store.captures.count == 5_000 && matches == 295 && checksum == coldGroups.count * 500,
                   "The 5000-record benchmark returns every expected match and 500 stable cached reads")
        try expect(coldSeconds < 12 && warmSeconds < 3,
                   "Cold and cached Search stay within a generous native QA budget")
        return ["records": 5_000, "matches": matches, "repositoryBatchSeconds": seedSeconds,
                "coldSearchSeconds": coldSeconds, "cachedReadCount": 500,
                "cached500Seconds": warmSeconds,
                "cachedAverageMicroseconds": warmSeconds * 1_000_000 / 500]
    }

    @MainActor private static func renderEvidence(_ fixture: SearchWindowFixture, hosting: NSView,
                                                   window: NSWindow, renders: URL) async throws -> [[String: Any]] {
        var records: [[String: Any]] = []
        let state = fixture.state
        for appearance in ["light", "dark"] {
            fixture.theme.setDarkMode(appearance == "dark")
            state.updateGlobalSearch(commonQuery)
            state.searchDateAnchor = state.searchDateGroups.first?.day
            state.searchSelectedResultID = nil
            // Full Board screenshots start at the actual 380-point content minimum.
            for width in [380, 400, 736, 1_060] {
                resize(window, hosting: hosting, width: CGFloat(width))
                try await waitForNativeUI()
                try expectNativeHostingWidth(CGFloat(width), window: window, hosting: hosting,
                                             context: "\(appearance.capitalized) evidence render")
                let name = "global-date-search-\(appearance)-\(width)x\(Int(boardHeight))@2x.png"
                var record = try snapshot(hosting, to: renders.appendingPathComponent(name))
                record["appearance"] = appearance
                record["query"] = commonQuery
                record["visibleDates"] = visibleColumnIDs(in: hosting, window: window)
                records.append(record)
            }
            resize(window, hosting: hosting, width: 380, height: 520)
            try await waitForNativeUI()
            let shortName = "global-date-search-compact-short-\(appearance)-380x520@2x.png"
            var shortRecord = try snapshot(hosting, to: renders.appendingPathComponent(shortName))
            shortRecord["appearance"] = appearance
            shortRecord["query"] = commonQuery
            shortRecord["visibleDates"] = visibleColumnIDs(in: hosting, window: window)
            records.append(shortRecord)

            state.searchSelectedResultID = "capture:" + fixture.datedCaptures[0].id.uuidString
            resize(window, hosting: hosting, width: 1_060)
            try await waitForNativeUI(100)
            let previewName = "global-date-search-selected-preview-\(appearance)-1060x\(Int(boardHeight))@2x.png"
            var previewRecord = try snapshot(hosting, to: renders.appendingPathComponent(previewName))
            previewRecord["appearance"] = appearance
            previewRecord["query"] = commonQuery
            previewRecord["selectedResult"] = state.searchSelectedResultID ?? ""
            records.append(previewRecord)

            state.searchSelectedResultID = nil
            resize(window, hosting: hosting, width: 736)
            try await waitForNativeUI()
            try press(hosting, id: "search-filters")
            try await waitForNativeUI(100)
            var filterPopover: (NSWindow, NSView)?
            for _ in 0..<8 where filterPopover == nil {
                filterPopover = popover(containing: "search-filters-popover")
                try await waitForNativeUI()
            }
            guard let filterPopover else {
                throw NSError(domain: "SearchWindowTests", code: 15,
                              userInfo: [NSLocalizedDescriptionKey: "Could not open filters for visual evidence"])
            }
            let filterName = "global-date-search-filters-popover-\(appearance)@2x.png"
            var filterRecord = try snapshot(filterPopover.1, to: renders.appendingPathComponent(filterName))
            filterRecord["appearance"] = appearance
            filterRecord["surface"] = "native Search filters popover"
            records.append(filterRecord)
            try await closeFilterUsingDone(filterPopover)

            state.updateGlobalSearch("nebula notebook")
            state.openSearchNote(fixture.note)
            resize(window, hosting: hosting, width: 736)
            try await waitForNativeUI(100)
            let noteName = "global-date-search-note-editor-\(appearance)-736x\(Int(boardHeight))@2x.png"
            var noteRecord = try snapshot(hosting, to: renders.appendingPathComponent(noteName))
            noteRecord["appearance"] = appearance
            noteRecord["surface"] = "editable Search note route"
            records.append(noteRecord)
            state.back()
            try await waitForNativeUI()

            state.updateGlobalSearch("ultraviolet OCR only phrase")
            state.searchDateAnchor = state.searchDateGroups.first?.day
            state.searchSelectedResultID = nil
            resize(window, hosting: hosting, width: 380)
            try await waitForNativeUI(100)
            let photoName = "global-date-search-local-photo-\(appearance)-380x\(Int(boardHeight))@2x.png"
            var photoRecord = try snapshot(hosting, to: renders.appendingPathComponent(photoName))
            photoRecord["appearance"] = appearance
            photoRecord["query"] = "local indexed-text fixture"
            records.append(photoRecord)
        }
        return records
    }

    private static func evidenceRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["DABIN_SEARCH_QA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let repository = FileManager.default.fileExists(atPath: current.appendingPathComponent("native/Sources/DaBin").path)
            ? current : current.deletingLastPathComponent()
        return repository.appendingPathComponent("docs/qa/global-date-search-2026-10-03", isDirectory: true)
    }

    @MainActor private static func prepareQAResultSentinel() throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"], !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try writeQAResult(passed: false, error: "incomplete: Search QA did not reach a terminal result")
    }

    @MainActor private static func writeQAResult(passed: Bool, error: String? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_RESULT_PATH"], !path.isEmpty else { return }
        var result: [String: Any] = [
            "passed": passed,
            "checks": checks,
            "keyboardVerification": passed
                ? keyboardVerificationReceipt
                : (skipsKeyboardVerification
                    ? "not run: desktop focus unavailable"
                    : "failed or incomplete: strict keyboard verification required")
        ]
        if let error { result["error"] = error }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor private static func runTests(application: NSApplication) async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("DaBinSearchWindow-\(UUID().uuidString)", isDirectory: true)
        let fixtureRoot = temporary.appendingPathComponent("fixture", isDirectory: true)
        let benchmarkRoot = temporary.appendingPathComponent("benchmark", isDirectory: true)
        let suite = "DaBinSearchWindow.\(UUID().uuidString)"
        let benchmarkSuite = "DaBinSearchBenchmark.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let benchmarkDefaults = UserDefaults(suiteName: benchmarkSuite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            benchmarkDefaults.removePersistentDomain(forName: benchmarkSuite)
            try? FileManager.default.removeItem(at: temporary)
        }

        phase("fixture: create isolated records")
        let fixture = try await makeFixture(root: fixtureRoot, defaults: defaults)
        defer {
            fixture.state.shutdownNotificationPresentation()
            fixture.autoCapture.shutdown()
            fixture.previews.shutdown()
            fixture.store.cancelArchiveRepair()
        }

        phase("matching: indexed text, checklist, snippets and empty browse")
        try checkGlobalMatching(fixture)
        phase("window: mount and activate native Board")
        let initialSize = NSSize(width: 380, height: boardHeight)
        let hosting = NSHostingView(rootView: BoardView(state: fixture.state, theme: fixture.theme)
            .environment(\.displayScale, 2))
        hosting.frame = NSRect(origin: .zero, size: initialSize)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        let window = DaBinPanel(contentRect: NSRect(x: 90, y: 90, width: initialSize.width, height: initialSize.height),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await waitForNativeUI(150)

        let accessibilityActivation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibilityActivation == .success,
                   "Own-process accessibility activation succeeds (AX error \(accessibilityActivation.rawValue))")
        try await waitForNativeUI()
        for _ in 0..<10 where !(application.isActive && application.keyWindow === window) {
            application.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await waitForNativeUI(100)
        }
        if !skipsKeyboardVerification {
            let key = application.keyWindow.map { "\(String(describing: type(of: $0)))#\($0.windowNumber)" } ?? "nil"
            try expect(application.isActive && application.keyWindow === window,
                       "The isolated Search QA app becomes active with its production panel key; active=\(application.isActive), key=\(key), panelIsKey=\(window.isKeyWindow), canBecomeKey=\(window.canBecomeKey), visible=\(window.isVisible)")
        }

        phase("entry: Project workspace Search is global")
        try await checkProjectSearchEntry(fixture, hosting: hosting, window: window)
        phase("paging: responsive one, two and three date columns")
        try checkPagingAndResponsiveColumns(fixture, hosting: hosting, window: window)
        phase("viewport: independent native date columns")
        try await checkIndependentColumnViewports(fixture, hosting: hosting, window: window)
        phase("viewport: stale deferred write invalidation")
        try await checkDeferredViewportResetRace(fixture, hosting: hosting, window: window)
        phase("routing: compact details and expanded preview")
        try await checkCaptureRouting(fixture, hosting: hosting, window: window)
        phase("keyboard: result navigation across lazy groups and Return activation")
        try await checkResultKeyboard(fixture, hosting: hosting, window: window, application: application)
        phase("routing: editable project note and Back")
        try await checkNoteRouting(fixture, hosting: hosting, window: window)
        phase("filters: controls, keyboard or explicit Done, chips and clear")
        try await checkFilters(fixture, hosting: hosting, window: window, application: application)
        phase("recycling: 2000 rows, live insertion and detail restoration")
        try await checkRecyclingAndLiveInsertion(fixture, hosting: hosting, window: window)

        phase("evidence: light and dark native renders")
        let qa = evidenceRoot()
        let renders = qa.appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
        let screenshots = try await renderEvidence(fixture, hosting: hosting, window: window, renders: renders)
        phase("performance: 5000-record cold and cached Search")
        let timings = try benchmarkSearch(root: benchmarkRoot, defaults: benchmarkDefaults)
        try JSONSerialization.data(withJSONObject: timings, options: [.prettyPrinted, .sortedKeys])
            .write(to: qa.appendingPathComponent("timings.json"), options: .atomic)
        let manifest: [String: Any] = [
            "description": "Native chronological global Search at compact and expanded widths, using only generated fictional local fixtures.",
            "privacy": "Temporary private archives, generated text and a code-drawn 10x10 PNG. No clipboard, network, personal archive or external app content.",
            "dateCount": 6,
            "stressResultCount": 2_000,
            "keyboardVerification": keyboardVerificationReceipt,
            "screenshots": screenshots,
            "projectPickerScreenshots": projectPickerScreenshots,
            "timings": timings
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: qa.appendingPathComponent("manifest.json"), options: .atomic)
        if skipsKeyboardVerification {
            print("PASS: \(checks) native global Search window, routing, paging, filter, note, recycling, render and performance checks. Keyboard verification excluded: desktop focus unavailable.")
        } else {
            print("PASS: \(checks) native global Search checks; keyboard verification \(keyboardVerificationReceipt).")
        }
        phase("complete")
    }

    /// Run the asynchronous fixture inside AppKit's sustained event loop so
    /// activation, key-window routing, native focus, Tab and Escape are real.
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let watchdog = DispatchWorkItem {
            let message = "SearchWindowTests failed: watchdog timed out after 180 seconds\n"
            message.withCString { pointer in
                _ = Darwin.write(STDERR_FILENO, pointer, strlen(pointer))
            }
            Darwin._exit(124)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 180, execute: watchdog)
        Task { @MainActor in
            do {
                try prepareQAResultSentinel()
                try await runTests(application: application)
                try writeQAResult(passed: true)
                watchdog.cancel()
                application.terminate(nil)
            } catch {
                watchdog.cancel()
                let failure = String(describing: error)
                var resultWriteFailure: String?
                do { try writeQAResult(passed: false, error: failure) }
                catch { resultWriteFailure = String(describing: error) }
                let resultSuffix = resultWriteFailure.map { "; result sentinel write failed: \($0)" } ?? ""
                let message = "SearchWindowTests failed: \(failure)\(resultSuffix)\n"
                FileHandle.standardError.write(Data(message.utf8))
                Darwin.exit(EXIT_FAILURE)
            }
        }
        application.run()
    }
}
