import AppKit
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class TimestampReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Inspect only the public accessibility methods of our own fixture windows.
@MainActor private struct TimestampAXNode {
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
        [value("accessibilityLabel"), value("accessibilityTitle"), value("accessibilityValue"),
         attribute("AXTitle"), attribute("AXDescription"), attribute("AXValue")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var stringValue: String {
        (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? ""
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var children: [Any] {
        var children: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(name) as? [Any] { children += values }
        }
        if let values = attribute("AXChildren") as? [Any] { children += values }
        if let view = object as? NSView { children += view.subviews }
        return children
    }
}

@MainActor private struct TimestampSearchCardFixture: View {
    @ObservedObject var state: AppState
    let item: SearchDateItem
    @FocusState private var selected: String?

    var body: some View {
        SearchResultCard(state: state, item: item, expanded: true, focus: $selected)
    }
}

/// No user archive, clipboard, global pointer events, external applications or
/// app activation. UI checks use offscreen production views with their real AX
/// geometry, including compact cards and the detail date navigation button.
@main @MainActor private final class CaptureTimestampPresentationTests: NSObject, NSApplicationDelegate {
    private static let bubble = EnvironmentValues().daBinWorkspaceStyle.usesRoundedSurfaces
    private static var checks = 0
    private var result = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = CaptureTimestampPresentationTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(Int32(delegate.result))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch {
                result = 1
                fputs("Capture timestamp presentation QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: CaptureTimestampPresentationTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else {
            throw NSError(domain: "CaptureTimestampPresentationTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private static func nodes(_ view: NSView) -> [TimestampAXNode] {
        view.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>()
        var result: [TimestampAXNode] = []
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = TimestampAXNode(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    private static func settle(_ view: NSView) async {
        for _ in 0..<4 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(35))
        }
    }

    private static func find(_ view: NSView, id: String) async throws -> TimestampAXNode {
        for _ in 0..<8 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            await settle(view)
        }
        throw NSError(domain: "CaptureTimestampPresentationTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Missing native timestamp \(id): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))"])
    }

    private static func withView<V: View>(_ root: V, size: NSSize,
                                         body: (NSView, NSWindow) async throws -> Void) async throws {
        let hosting = NSHostingView(rootView: root.frame(width: size.width, height: size.height, alignment: .topLeading))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil)
        await settle(hosting)
        // SwiftUI's virtual AX tree materializes only after an own-process
        // hierarchy request. Leave the main actor free to answer that request.
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success, "Own-process timestamp accessibility initializes")
        await settle(hosting)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow,
                   "Timestamp fixtures stay offscreen and non-key")
        try await body(hosting, window)
    }

    private static func assertReceipt(_ capture: Capture, in view: NSView, window: NSWindow,
                                      category: String, context: String, fontSize: CGFloat = 11) async throws -> CGFloat {
        let time = try await find(view, id: "capture-receipt-time-\(capture.id.uuidString)")
        let kind = try await find(view, id: "capture-receipt-category-\(capture.id.uuidString)")
        let receipt = captureReceiptText(capture, includeWeekday: bubble)
        try expect(time.label == receipt, "\(context): full original capture date and clock are exposed")
        try expect(kind.label == category, "\(context): category remains alongside the receipt")
        let frames = [time.frame, kind.frame]
        try expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 }, "\(context): timestamp and category are rendered")
        let sameLine = time.frame.minY < kind.frame.maxY && kind.frame.minY < time.frame.maxY
        try expect(sameLine ? time.frame.maxX <= kind.frame.minX + 1 : kind.frame.maxY <= time.frame.minY + 1,
                   "\(context): date and time precede the category without overlap: \(frames)")
        try expect(frames.allSatisfy { $0.minX >= window.frame.minX - 1 && $0.maxX <= window.frame.maxX + 1
            && $0.minY >= window.frame.minY - 1 && $0.maxY <= window.frame.maxY + 1 },
                   "\(context): timestamp and category fit inside the visible compact fixture: \(frames)")
        // AX exposes full strings even when Text visually truncates. Comparing
        // the real frame against the complete string's wrapped glyph height
        // catches a clipped one-line date or a two-line receipt that needs more.
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        let displayedReceipt = bubble ? captureClock(capture) : receipt
        let completeHeight = (displayedReceipt as NSString).boundingRect(
            with: NSSize(width: time.frame.width + 0.5, height: 1_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        try expect(time.frame.height + 1 >= completeHeight,
                   "\(context): complete date/time has enough rendered height, not a clipped line (\(time.frame), required \(completeHeight))")
        return time.frame.height
    }

    private static func assertTarget(_ view: NSView, window: NSWindow, id: String,
                                     context: String) async throws -> TimestampAXNode {
        let node = try await find(view, id: id)
        try expect(node.frame.width >= 31.5 && node.frame.height >= 31.5,
                   "\(context): actual native control retains a 32-point target: \(node.frame)")
        try expect(node.frame.minX >= window.frame.minX - 1 && node.frame.maxX <= window.frame.maxX + 1
            && node.frame.minY >= window.frame.minY - 1 && node.frame.maxY <= window.frame.maxY + 1,
                   "\(context): control fits the narrow visible fixture: \(node.frame)")
        return node
    }

    /// Daily hosts expanded collections in a vertical ScrollView. Keep this
    /// fixture's viewport bounded and bring each actual native target into it
    /// before applying the same full-containment checks as compact cards.
    private static func reveal(_ id: String, in view: NSView, window: NSWindow) async throws {
        func scrollView(in root: NSView) -> NSScrollView? {
            if let scroll = root as? NSScrollView { return scroll }
            return root.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        guard let scroll = scrollView(in: view), let document = scroll.documentView else {
            throw NSError(domain: "CaptureTimestampPresentationTests", code: 11,
                userInfo: [NSLocalizedDescriptionKey: "Expanded batch fixture must expose its real native vertical scroll view"])
        }
        let target = try await find(view, id: id)
        let originalFrame = target.frame
        let rectangle = document.convert(window.convertFromScreen(originalFrame), from: nil)
        let previousOrigin = scroll.contentView.bounds.origin
        _ = document.scrollToVisible(rectangle.insetBy(dx: 0, dy: -4))
        scroll.reflectScrolledClipView(scroll.contentView)
        await settle(view)
        let revealed = try await find(view, id: id)
        try expect(abs(scroll.contentView.bounds.minX - previousOrigin.x) < 1,
                   "Revealing a batch target must not hide horizontal overflow by scrolling sideways")
        fputs("TIMESTAMP_SCROLL target=\(id) before=\(String(describing: originalFrame)) after=\(String(describing: revealed.frame)) viewport=\(String(describing: window.frame)) document=\(String(describing: document.bounds)) origin=\(String(describing: scroll.contentView.bounds.origin))\n", stderr)
    }

    private static func checkCollectionsAndSearch(_ state: AppState, evidence: URL) async throws {
        let stamp = date("2026-09-30T22:17:00Z")
        let zone = TimeZone(secondsFromGMT: 10_800)!
        let first = try await state.store.importData(Data("Fictional first batch original".utf8),
            filename: "Fictional first batch.dat", at: stamp, timeZone: zone)
        let second = try await state.store.importData(Data("Fictional second batch original".utf8),
            filename: "Fictional second batch.dat", at: stamp, timeZone: zone)
        for item in [first, second] { try state.store.setMinimized(item, minimized: true) }
        guard let batch = CaptureCardGroup.cards(from: [first, second]).first else {
            throw NSError(domain: "CaptureTimestampPresentationTests", code: 6)
        }
        let automatic = (0..<4).map { index in
            Capture(capturedAt: stamp.addingTimeInterval(Double(index * 60)), timeZone: zone, kind: .text,
                    originalText: "Fictional hourly observation \(index)", title: "Fictional hourly observation \(index)",
                    receipt: .automatic(.automaticClipboard, actionID: UUID(), sourceApplicationName: "Fixture App",
                                        sourceApplicationBundleIdentifier: "com.dabin.fixture"))
        }
        guard case .automaticHour(let hour)? = HourlyCaptureFeed.cards(from: automatic, filter: .all,
            today: stamp, calendarTimeZone: zone).first else {
            throw NSError(domain: "CaptureTimestampPresentationTests", code: 7)
        }
        let body = "Fictional orbit observations " + String(repeating: "with useful matching context and decisions ", count: 12)
        let searchCapture = try state.store.capture(text: body, at: stamp, timeZone: zone,
            projectName: "Fictional long project name for responsive search action wrapping")[0]
        let searchItem = SearchDateItem.capture(SearchEntry(capture: searchCapture, isMatch: true, indexedTextMatch: nil))
        let note = WorkspaceScratchpad(text: body,
            projectName: "Fictional long project notes for responsive actions", updatedAt: stamp)
        let noteItem = SearchDateItem.note(note)
        let original = (searchCapture.capturedAt, searchCapture.captureDay, searchCapture.originalText, searchCapture.projectName)

        for width in [CGFloat(260), CGFloat(380)] {
            for factor in [CGFloat(1), CGFloat(2)] {
                let zoom = WorkspaceZoomLayout(factor: factor)
                let suffix = "\(Int(width))-\(Int(factor * 100))"
                let size = NSSize(width: width, height: 550)
                try await withView(ScrollView {
                    GroupedCaptureCard(state: state, group: batch, compact: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }.environment(\.workspaceZoom, zoom), size: size) { view, window in
                    let summary = try await assertTarget(view, window: window, id: "collection-batch-summary", context: "Batch expand \(suffix)")
                    // The native summary Button combines its label children.
                    // Its exact action label supplies the batch category, and
                    // its value must retain the complete original receipt.
                    try expect(summary.label == "Expand batch items", "Batch category remains accessible on its actual expansion action")
                    try expect(summary.stringValue == "\(batch.captures.count) captures, \(captureReceiptText(first))",
                               "Collapsed batch \(suffix) exposes its exact count and complete saved date/clock")
                    _ = try await assertTarget(view, window: window, id: "capture-more-batch-\(first.id.uuidString)", context: "Batch More \(suffix)")
                    try snapshot(view, to: evidence.appendingPathComponent("batch-\(suffix).png"))
                    try expect(summary.press(), "Collapsed batch expands through its real native control")
                    await settle(view)
                    try expect([first, second].allSatisfy { !$0.isMinimized },
                               "Batch expansion changes each persisted presentation flag")
                    let childLabel = "Open \(CaptureCardPreviewPolicy.title(second))"
                    // Expanded preview-led groups can exceed the bounded feed
                    // viewport. Reveal the real target just as Daily does;
                    // retain full width/height and no-sideways-scroll checks.
                    try await reveal("capture-compact-open-\(second.id.uuidString)", in: view, window: window)
                    guard let child = nodes(view).first(where: {
                        $0.identifier == "capture-compact-open-\(second.id.uuidString)"
                    }) else {
                        throw NSError(domain: "CaptureTimestampPresentationTests", code: 9,
                            userInfo: [NSLocalizedDescriptionKey: "Missing compact expanded native item \(childLabel)"])
                    }
                    try expect(child.label == childLabel && child.stringValue.contains(captureReceiptText(second))
                        && child.stringValue.contains(captureTypeLabel(second.kind)),
                               "Compact expanded item exposes its exact full title/category and original date/clock")
                    try expect(child.frame.width >= 31.5 && child.frame.height >= 31.5,
                               "Compact expanded item keeps its real native 32-point activation target")
                    try expect(child.frame.minX >= window.frame.minX - 1 && child.frame.maxX <= window.frame.maxX + 1
                        && child.frame.minY >= window.frame.minY - 1 && child.frame.maxY <= window.frame.maxY + 1,
                               "Compact expanded item \(suffix) remains inside the narrow/high-zoom fixture: \(child.frame), viewport \(window.frame)")
                    try snapshot(view, to: evidence.appendingPathComponent("batch-compact-expanded-\(suffix).png"))
                }
                try await withView(ScrollView {
                    GroupedCaptureCard(state: state, group: batch)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }.environment(\.workspaceZoom, zoom), size: NSSize(width: width, height: 680)) { view, window in
                    // Use the non-primary child: the group header legitimately
                    // reuses the primary receipt with its Batch category.
                    try snapshot(view, to: evidence.appendingPathComponent("batch-expanded-before-scroll-\(suffix).png"))
                    try await reveal("capture-receipt-time-\(second.id.uuidString)", in: view, window: window)
                    _ = try await assertReceipt(second, in: view, window: window, category: captureTypeLabel(second.kind),
                        context: "Expanded batch child \(suffix)", fontSize: zoom.fontSize(11))
                    try await reveal("capture-more-batch-\(first.id.uuidString)", in: view, window: window)
                    _ = try await assertTarget(view, window: window,
                        id: "capture-more-batch-\(first.id.uuidString)", context: "Expanded batch overflow \(suffix)")
                    try snapshot(view, to: evidence.appendingPathComponent("batch-expanded-\(suffix).png"))
                    // The collapse action now lives in overflow; verify its
                    // shared publication preserves the original receipt.
                    state.toggleMinimized(batch.captures)
                    await settle(view)
                    try expect([first, second].allSatisfy(\.isMinimized),
                               "Batch Collapse returns every member to the saved summary state")
                    let restored = try await find(view, id: "collection-batch-summary")
                    try expect(restored.stringValue == "\(batch.captures.count) captures, \(captureReceiptText(first))",
                               "Collapsing preserves the exact saved receipt and count")
                }
                try await withView(HourlyCaptureCard(state: state, group: hour, compact: true)
                    .environment(\.workspaceZoom, zoom), size: size) { view, window in
                    let summary = try await assertTarget(view, window: window, id: "collection-hour-summary", context: "Hour expand \(suffix)")
                    let title = hour.displaysDate ? hour.summaryTitle
                        : "\(prettyDay(hour.id.captureDay, includeWeekday: false)) · \(hour.summaryTitle)"
                    try expect(summary.label == "Expand actions, \(title)",
                               "Combined hourly summary exposes its exact action, original local date and complete hour range")
                    try expect(summary.stringValue == hour.captureCountLabel,
                               "Combined hourly summary exposes its exact visible capture count")
                    try snapshot(view, to: evidence.appendingPathComponent("hour-\(suffix).png"))
                }
                state.openSearch()
                state.query = "orbit"
                state.searchSelectedResultID = nil
                try await withView(TimestampSearchCardFixture(state: state, item: searchItem)
                    .environment(\.workspaceZoom, zoom), size: size) { view, window in
                    let open = try await assertTarget(view, window: window, id: "search-select-\(searchCapture.id.uuidString)", context: "Search content \(suffix)")
                    try expect(open.label.contains("orbit") || nodes(view).contains { $0.label.contains("orbit") },
                               "Search \(suffix) preserves actual matching content")
                    _ = try await assertTarget(view, window: window, id: "search-more-\(searchItem.id)", context: "Search overflow \(suffix)")
                    try snapshot(view, to: evidence.appendingPathComponent("search-capture-\(suffix).png"))
                    try expect(open.press(), "Search content opens with a native primary action")
                    await settle(view)
                    try expect(state.route == .detail && state.selectedCapture?.id == searchCapture.id,
                               "Ordinary search content opens in-app detail and retains original identity")
                }
                state.openSearch()
                try await withView(TimestampSearchCardFixture(state: state, item: noteItem)
                    .environment(\.workspaceZoom, zoom), size: size) { view, window in
                    _ = try await assertTarget(view, window: window, id: "search-more-\(noteItem.id)", context: "Search note overflow \(suffix)")
                    guard let open = nodes(view).first(where: { $0.label.hasPrefix("Open \(note.projectName!) notes, edited") }) else {
                        throw NSError(domain: "CaptureTimestampPresentationTests", code: 10,
                            userInfo: [NSLocalizedDescriptionKey: "Missing content-first project note action"])
                    }
                    try expect(open.stringValue.contains("orbit"), "Note content remains available before secondary actions")
                    try snapshot(view, to: evidence.appendingPathComponent("search-note-\(suffix).png"))
                    try expect(open.press(), "Ordinary note content opens its existing in-app destination")
                    await settle(view)
                    try expect(state.route == .searchNote && state.selectedSearchNote?.projectName == note.projectName,
                               "Note Edit opens the existing note destination")
                }
            }
        }
        try expect(searchCapture.capturedAt == original.0 && searchCapture.captureDay == original.1
            && searchCapture.originalText == original.2 && searchCapture.projectName == original.3,
                   "Card selection and navigation preserve original content, receipt and project")
        try expect([first, second].allSatisfy(\.isMinimized), "Geometry checks never alter saved batch presentation")
    }

    private static func snapshot(_ view: NSView, rect: NSRect? = nil, to url: URL) throws {
        let bounds = (rect ?? view.bounds).intersection(view.bounds).integral
        guard !bounds.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(domain: "CaptureTimestampPresentationTests", code: 3)
        }
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CaptureTimestampPresentationTests", code: 4)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func checkNamedCards(_ state: AppState, evidence: URL) async throws {
        let stamp = date("2026-11-10T12:00:00Z")
        let zone = TimeZone(secondsFromGMT: 7_200)!
        let body = "Compare the two card stocks under natural light. Mark the preferred finish and send a print-ready proof by noon."
        let task = try state.store.createTask(text: body, at: stamp, timeZone: zone,
            planning: TaskPlanning(checklist: [
                TaskChecklistItem(text: "Compare card finishes", isCompleted: true),
                TaskChecklistItem(text: "Send the proof to the printer")]), projectName: "Brand identity")
        try state.store.renameCaption(task, to: "Approve the first print proof")
        let caption = try state.store.capture(text: "The printer recommends uncoated stock for the invitation.",
            at: stamp, timeZone: zone, projectName: "Brand identity")[0]
        let selection = CaptionSelection()

        for (item, name) in [(caption, "caption"), (task, "task")] {
            for width in [CGFloat(250), 400, 760] {
                let card = CaptureRow(state: state, capture: item, featured: false)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.captionSelection, selection).preferredColorScheme(.light)
                try await withView(card, size: NSSize(width: width, height: 550)) { view, window in
                    let suffix = item.id.uuidString
                    let headingID = "capture-open-title-" + suffix
                    if item === caption && width == 250 {
                        try expect(!nodes(view).contains { $0.identifier == headingID },
                                   "An automatic title creates no header on an ordinary text capture")
                        try state.store.renameCaption(caption, to: "Paper stock for the invitations")
                        await settle(view)
                    }
                    let heading = try await find(view, id: headingID)
                    let select = try await find(view, id: "caption-select-" + suffix)
                    let project = try await find(view, id: "capture-project-picker-" + suffix)
                    let clock = try await find(view, id: "capture-receipt-time-" + suffix)
                    let frame = try await find(view, id: "capture-card-" + suffix).frame
                    try expect(heading.role == "AXButton" && heading.label == "Open " + item.title
                        && heading.frame.width > 0 && (bubble ? !select.frame.intersects(heading.frame) : select.frame.maxX <= heading.frame.minX + 1
                        && heading.frame.minY < select.frame.maxY && select.frame.minY < heading.frame.maxY),
                        "The upper-left selection circle precedes the author's full \(name) title at \(width) points")
                    // The accessibility frame may include the 2-point outer margin, depending on the task drop target.
                    let inset = bubble ? DaBinBubbleShape.contentInsets(for: .card) : EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
                    try expect(abs(select.frame.minX - frame.minX - inset.leading) <= 1
                        && ((inset.top - 0.5)...(inset.top + 2.5)).contains(frame.maxY - select.frame.maxY),
                        "A named card keeps selection at its top-left padding at \(width) points: selector=\(select.frame) card=\(frame)")
                    try expect(clock.label == captureReceiptText(item, includeWeekday: bubble) && captureClock(item) == "14:00",
                               "The footer displays the saved day and time after a title edit")
                    let sameLine = project.frame.minY < clock.frame.maxY && clock.frame.minY < project.frame.maxY
                    if width >= 400 {
                        try expect(sameLine && project.frame.maxX <= clock.frame.minX + 1,
                                   "The timestamp sits to the right of Brand identity when both fit")
                    } else {
                        try expect(sameLine && project.frame.maxX <= clock.frame.minX + 1,
                                   "A short project and the date stay adjacent even in a narrow grid column")
                        try expect(project.frame.width >= (bubble ? 80 : 116) && clock.frame.height < 32,
                                   "A 250-point card preserves room for the short project and at most two lines of date/time: project=\(project.frame), date=\(clock.frame)")
                    }
                    try expect([project, clock, heading, select].allSatisfy {
                        frame.insetBy(dx: -1, dy: -1).contains($0.frame)
                    }, "Title, selection, project and captured date fit inside the \(name) card")
                    let crop = view.convert(window.convertFromScreen(frame), from: nil)
                    try snapshot(view, rect: crop, to: evidence.appendingPathComponent("\(name)-named-\(Int(width)).png"))
                }
            }
        }
    }

    private static func run() async throws {
        let originalZone = NSTimeZone.default
        defer { NSTimeZone.default = originalZone }
        let cases: [(String, String, String, Int, String)] = [
            ("2026-09-30T22:17:00Z", "2026-10-01", "Asia/Jerusalem", 10_800, "01:17"),
            ("2026-11-01T05:45:00Z", "2026-11-01", "America/New_York", -14_400, "01:45"),
            ("2026-11-01T06:45:00Z", "2026-11-01", "America/New_York", -18_000, "01:45"),
            ("2026-09-30T20:44:00Z", "2026-10-01", "Asia/Kolkata", 19_800, "02:14")
        ]
        for (stamp, day, zoneID, offset, clock) in cases {
            let capture = Capture(capturedAt: date(stamp), kind: .text, originalText: "Timestamp fixture",
                                  title: "Timestamp fixture", captureDay: day, captureTimeZoneID: zoneID,
                                  captureUTCOffsetSeconds: offset)
            let original = (capture.capturedAt, capture.captureDay, capture.captureTimeZoneID, capture.captureUTCOffsetSeconds)
            for viewingZone in ["Pacific/Auckland", "America/Los_Angeles", "UTC"] {
                NSTimeZone.default = TimeZone(identifier: viewingZone)!
                try expect(captureClock(capture) == clock, "Receipt clock uses its saved offset after travel: \(stamp)/\(viewingZone)")
                try expect(captureReceiptText(capture) == "\(prettyDay(day, includeWeekday: false)) · \(clock)",
                           "Card receipt uses original capture day and time")
                try expect(captureReceiptText(capture, includeWeekday: true) == "\(prettyDay(day)) · \(clock)",
                           "Detail receipt retains its weekday and original clock")
            }
            capture.title = "Edited title"; capture.comment = "Edited later"; capture.projectName = "Edited project"
            capture.updatedAt = date("2026-12-30T23:59:00Z")
            try expect(captureReceiptText(capture).hasSuffix(" · \(clock)"), "Receipt never uses an edit timestamp")
            try expect(capture.capturedAt == original.0 && capture.captureDay == original.1
                       && capture.captureTimeZoneID == original.2 && capture.captureUTCOffsetSeconds == original.3,
                       "Presentation preserves every immutable receipt field")
        }
        NSTimeZone.default = originalZone

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinTimestampQA-\(UUID().uuidString)")
        let suite = "DaBinTimestampQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let capture = try store.capture(text: "Original capture receipt", at: date("2026-09-30T22:17:00Z"),
                                        timeZone: TimeZone(secondsFromGMT: 10_800)!)[0]
        let autoCapture = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Timestamp QA must not access the clipboard") }, sourceApplicationProvider: { nil })
        defer { autoCapture.shutdown() }
        let state = AppState(store: store, previews: PreviewService(store: store, defaults: defaults),
            reminders: ReminderService(store: store, client: TimestampReminderClient()), autoCapture: autoCapture)
        let evidence = ProcessInfo.processInfo.environment["DABIN_TIMESTAMP_QA_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/qa/capture-timestamp-density", isDirectory: true)
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        try await checkNamedCards(state, evidence: evidence)
        var smallestCardHeight: CGFloat = .greatestFiniteMagnitude

        for width in [CGFloat(260), CGFloat(380)] {
            for kind in [CaptureKind.text, .task, .pdf] {
                let item = Capture(capturedAt: capture.capturedAt, kind: kind, originalText: "Timestamp fixture",
                                   title: "Timestamp fixture", captureDay: capture.captureDay,
                                   captureTimeZoneID: capture.captureTimeZoneID,
                                   captureUTCOffsetSeconds: capture.captureUTCOffsetSeconds)
                item.isMinimized = true
                try await withView(CaptureRow(state: state, capture: item, featured: false), size: NSSize(width: width, height: 450)) { view, window in
                    let height = try await assertReceipt(item, in: view, window: window,
                        category: captureTypeLabel(kind), context: "\(kind.rawValue) card at \(Int(width))")
                    smallestCardHeight = min(smallestCardHeight, height)
                    try snapshot(view, to: evidence.appendingPathComponent("card-\(kind.rawValue)-\(Int(width)).png"))
                }
            }
            try await withView(WorkspaceItemCard(state: state, workspace: state.workspace, capture: capture),
                               size: NSSize(width: width, height: 450)) { view, window in
                _ = try await assertReceipt(capture, in: view, window: window,
                    category: captureTypeLabel(capture.kind), context: "Project card at \(Int(width))")
                try snapshot(view, to: evidence.appendingPathComponent("project-card-\(Int(width)).png"))
            }
        }

        try await checkCollectionsAndSearch(state, evidence: evidence)

        for width in [CGFloat(260), CGFloat(380), CGFloat(900)] {
            state.openCapture(capture.id)
            guard let draft = state.selectedDraft else { throw NSError(domain: "CaptureTimestampPresentationTests", code: 5) }
            try await withView(DetailScreen(state: state, capture: capture, draft: draft),
                               size: NSSize(width: width, height: 680)) { view, window in
                let time = try await find(view, id: "detail-captured-at")
                try expect(time.label == "Captured \(prettyDay(capture.captureDay)) at \(captureClock(capture))",
                           "Detail exposes full original capture date and clock at \(Int(width))")
                try expect(time.frame.height > 0 && time.frame.height <= max(32, smallestCardHeight + 4),
                           "Detail keeps the complete timestamp as compact secondary metadata: \(time.frame.height)")
                try expect(time.frame.minX >= window.frame.minX - 1 && time.frame.maxX <= window.frame.maxX + 1
                    && time.frame.minY >= window.frame.minY && time.frame.maxY <= window.frame.maxY,
                           "Compact detail timestamp fits the viewport at \(Int(width))")
                try snapshot(view, to: evidence.appendingPathComponent("detail-\(Int(width)).png"))
                state.filter = .media
                try expect(time.press(), "The compact detail timestamp preserves its native day-navigation action")
                await settle(view)
                try expect(state.route == .daily && state.filter == .all
                    && CaptureCalendar.dayString(state.selectedDay) == capture.captureDay,
                           "Clicking capture date returns to the original day, not today or the edit date")
            }
        }
        print("Capture timestamp presentation QA passed: \(checks) checks; original receipt formatting, narrow/high-zoom collection and search actions, compact date-before-category cards, enlarged detail date navigation. Evidence: \(evidence.path)")
    }
}
