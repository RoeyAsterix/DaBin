import AppKit
import ApplicationServices
import Foundation
import SwiftUI

@MainActor private final class CollectionFixtureWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    // This fixture is deliberately taller than the physical display so the
    // expanded production card can be captured without scrolling or clipping.
    // Only our offscreen test window bypasses AppKit's visible-screen limit.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Test-only physical layout receipt, independent of an ignored AX group's
/// content-union frame. It mounts behind the production view and owns no UI.
@MainActor private final class CollectionFixtureGeometry {
    weak var view: NSView?
}
@MainActor private struct CollectionFixtureGeometryView: NSViewRepresentable {
    let geometry: CollectionFixtureGeometry
    var identifier: String? = nil
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityIdentifier(identifier)
        geometry.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        view.setAccessibilityIdentifier(identifier)
        geometry.view = view
    }
}

@MainActor private final class CollectionFixtureReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Uses the exact weekly collection view and re-evaluates the same expansion
/// inputs as WeeklyDayColumn when the isolated state changes.
@MainActor private struct WeeklyCollectionFixture: View {
    @ObservedObject var state: AppState
    let batch: CaptureCardGroup
    var hour: AutomaticHourGroup? = nil
    let width: CGFloat
    @StateObject private var selection = CaptionSelection()

    var body: some View {
        Group {
            if let hour {
                WeeklyCollectionCard(state: state, captures: hour.captures, title: hour.captureCountLabel,
                    subtitle: hour.id.rangeLabel + " · " + hour.actionCountLabel,
                    isExpanded: state.isHourlyGroupExpanded(hour.id), isBatch: false, day: state.selectedDay,
                    actions: hour.actions, cardWidth: width, toggle: { state.toggleHourlyGroup(hour.id) })
            } else {
                WeeklyCollectionCard(state: state, captures: batch.captures, title: "\(batch.captures.count) captures",
                    subtitle: captureClock(batch.primary), isExpanded: !batch.isMinimized, isBatch: true,
                    day: state.selectedDay, cardWidth: width, toggle: { state.toggleMinimized(batch.captures) })
            }
        }.environment(\.captionSelection, selection)
    }
}

/// Public accessibility selectors, restricted to controls in our own windows.
@MainActor private struct WorkspaceFileSurface: View {
    enum Location: String, CaseIterable { case explorer, workspace, search }
    let state: AppState
    let capture: Capture
    let location: Location
    @FocusState private var explorerFocus: UUID?
    @FocusState private var searchFocus: String?

    @ViewBuilder var body: some View {
        switch location {
        case .explorer:
            ExplorerCaptureRow(state: state, workspace: state.workspace, capture: capture, focus: $explorerFocus) {
                state.workspace.selectedCaptureID = capture.id
            }
        case .workspace:
            WorkspaceItemCard(state: state, workspace: state.workspace, capture: capture)
        case .search:
            SearchResultCard(state: state, item: .capture(SearchEntry(capture: capture, isMatch: true, indexedTextMatch: nil)),
                             expanded: true, focus: $searchFocus)
        }
    }
}

@MainActor private struct CollectionAXNode {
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
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var valueText: String {
        (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? ""
    }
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
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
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

/// Actual production cards rendered at native 2x. Every original, thumbnail,
/// preference and receipt is fictional and lives in this fixture's temp store.
/// No user archive, external application, clipboard, global event or network.
@main @MainActor private final class CollectionCardPresentationTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static var reports: [[String: Any]] = []
    private var result: Int32 = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = CollectionCardPresentationTests()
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
            catch { result = 1; fputs("Collection presentation QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: CollectionCardPresentationTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "CollectionCardPresentationTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }
    private static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private static func checkSelectionAndGeometry() throws {
        let kinds: [CaptureKind] = [.text, .file, .video, .pdf, .image, .document, .link, .task]
        let items = kinds.enumerated().map { index, kind in
            Capture(capturedAt: date("2026-10-01T14:00:00Z"), kind: kind,
                    originalText: "Fictional selection \(index)", title: "Selection \(index)")
        }
        let selection = CollectionPreviewSelection(captures: items + [items[2], items[0]])
        try expect(selection.totalCount == 8 && selection.omittedCount == 4,
                   "Selection counts unique captures, not duplicate references or action receipts")
        try expect(selection.previews.map(\.id) == [items[2], items[4], items[3], items[5]].map(\.id),
                   "Four actual previews prefer visual types and preserve input order within each priority")
        try expect(Set(selection.previews.map(\.id)).count == CollectionPreviewSelection.maximumCount,
                   "Preview maximum is four distinct captures")
        for count in 0...4 {
            let subset = Array(items.prefix(count))
            let selected = CollectionPreviewSelection(captures: subset)
            try expect(selected.previews.count == count && selected.totalCount == count && selected.omittedCount == 0,
                       "Small and empty collections do not invent preview contents")
        }
        for compact in [false, true] {
            let height = CollectionPreviewLayout.previewHeight(compact: compact)
            try expect(height == (compact ? 112 : 144), "Nominal collection previews keep a compact readable budget")
            for factor in [CGFloat(0.75), 1, 2] {
                let zoomed = CollectionPreviewLayout.previewHeight(compact: compact, zoom: WorkspaceZoomLayout(factor: factor))
                try expect(zoomed > 0 && zoomed <= (compact ? 152 : 192),
                           "Collection zoom keeps a finite bounded preview instead of doubling dead space")
                try expect(zoomed == min(compact ? 152 : 192, height * factor),
                           "Zoom still enlarges collection artwork up to the responsive cap")
            }
            for factor in [CGFloat(0.75), 1, 2] {
                let zoom = WorkspaceZoomLayout(factor: factor)
                for count in 1...4 {
                    let twoRows = count > 2
                    let nominal: CGFloat = twoRows ? (compact ? 132 : 144) : (compact ? 72 : 80)
                    let maximum: CGFloat = twoRows ? (compact ? 144 : 160) : (compact ? 88 : 96)
                    let fallbackHeight = CollectionPreviewLayout.previewHeight(compact: compact, zoom: zoom,
                        count: count, hasThumbnail: false)
                    try expect(fallbackHeight == max(nominal, min(maximum, nominal * factor)),
                               "No-thumbnail previews use useful count-aware heights, including a readable minimum")
                    try expect(CollectionPreviewLayout.previewHeight(compact: compact, zoom: zoom,
                        count: count, hasThumbnail: true) == CollectionPreviewLayout.previewHeight(compact: compact, zoom: zoom),
                               "Actual media keeps the original zoom-responsive artwork budget")
                    for width in [CGFloat(172), 236, 318] {
                        let layout = CollectionPreviewMosaicLayout(count: count,
                            size: CGSize(width: width, height: fallbackHeight), compact: compact, fallbackOnly: true)
                        let titleFont = NSFont.systemFont(ofSize: zoom.fontSize(10), weight: .semibold)
                        let iconFont = NSFont.systemFont(ofSize: zoom.fontSize(11), weight: .medium)
                        let requiredHeight = 14 + 4 + (iconFont.ascender - iconFont.descender + iconFont.leading)
                            + 2 * (titleFont.ascender - titleFont.descender + titleFont.leading)
                        try expect(layout.frames.allSatisfy { $0.height >= requiredHeight && $0.height >= 64 },
                                   "Every generic tile fits its icon, two filename lines and padding: \(count), \(factor), \(requiredHeight)")
                        if count == 3 {
                            try expect(layout.frames.allSatisfy { abs($0.height - layout.frames[0].height) < 0.01 }
                                && layout.frames[2].width == width,
                                "A three-file fallback has two equal-height rows instead of a vacant media hero")
                        }
                    }
                }
            }
            for width in [CGFloat(1), 20, 172, 318, 618] {
                for count in 1...4 {
                    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                    let layout = CollectionPreviewMosaicLayout(count: count, size: bounds.size, compact: compact)
                    try expect(layout.frames.count == count, "Mosaic has exactly one tile per selected capture")
                    try expect(layout.frames.allSatisfy { $0.width > 0 && $0.height > 0 && bounds.contains($0) },
                               "Every narrow/normal tile is positive and contained: \(width), \(count)")
                    for left in layout.frames.indices {
                        for right in layout.frames.indices where right > left {
                            let intersection = layout.frames[left].intersection(layout.frames[right])
                            try expect(intersection.isNull || intersection.isEmpty,
                                       "Mosaic tiles never overlap at any supported width")
                        }
                    }
                }
            }
            for size in [CGSize.zero, CGSize(width: -1, height: 152), CGSize(width: 200, height: 0),
                         CGSize(width: CGFloat.infinity, height: 152), CGSize(width: 200, height: CGFloat.nan)] {
                try expect(CollectionPreviewMosaicLayout(count: 4, size: size, compact: compact).frames.isEmpty,
                           "Invalid geometry has no unsafe or nonfinite tiles")
            }
            try expect(CollectionPreviewMosaicLayout(count: 0, size: CGSize(width: 200, height: height), compact: compact).frames.isEmpty,
                       "Empty collection has no fabricated tile")
            try expect(CollectionPreviewMosaicLayout(count: 20, size: CGSize(width: 200, height: height), compact: compact).frames.count == 4,
                       "Geometry enforces the same four-preview bound as selection")
        }
    }

    private static func nodes(_ view: NSView) -> [CollectionAXNode] {
        view.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>()
        var result: [CollectionAXNode] = []
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 50, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = CollectionAXNode(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func settle(_ view: NSView) async {
        // The production hourly action uses an explicit 200ms withAnimation.
        // Let that transaction finish before inspecting static AX/render bounds.
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(35)) }
    }
    private static func find(_ view: NSView, id: String? = nil, label: String? = nil) async throws -> CollectionAXNode {
        for _ in 0..<8 {
            if let node = nodes(view).first(where: { node in
                if let id { return node.identifier == id }
                return node.label == label
            }) { return node }
            await settle(view)
        }
        throw failure("Missing collection control \(id ?? label ?? "unknown"): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))")
    }

    private static func withCard<V: View>(_ card: V, width: CGFloat, dark: Bool,
                                         body: (NSView, NSWindow) async throws -> Void) async throws {
        let size = NSSize(width: width + 24, height: 2_400)
        let geometry = CollectionFixtureGeometry()
        let selection = CaptionSelection()
        let root = VStack(alignment: .leading, spacing: 0) {
            card.fixedSize(horizontal: false, vertical: true).frame(width: width)
                // A SwiftUI identifier on the production subtree can propagate
                // into rebuilt summary buttons after collapse. Measure the
                // fixture through its own native marker, preserving child AX.
                .background(CollectionFixtureGeometryView(geometry: geometry,
                    identifier: "fixture-collection-card").allowsHitTesting(false))
        }
        .padding(12)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Palette.background)
        .environment(\.displayScale, 2)
        .environment(\.captionSelection, selection)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
        .environment(\.daBinTooltipsEnabled, false)
        .preferredColorScheme(dark ? .dark : .light)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = CollectionFixtureWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                                             styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        hosting.appearance = appearance
        window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil)
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height), display: true)
        await settle(hosting)
        let activated = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activated == .success, "Own-process collection AX initializes")
        await settle(hosting)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow, "Fictional collection windows remain offscreen and non-key")
        try expect(abs(hosting.bounds.height - size.height) < 1 && abs(hosting.bounds.width - size.width) < 1,
                   "Tall offscreen fixture keeps its requested content size instead of physical-screen constraints")
        try await body(hosting, window)
    }

    private static func snapshot(_ view: NSView, window: NSWindow, to url: URL) async throws -> NSBitmapImageRep {
        let card = try await find(view, id: "fixture-collection-card")
        let actual = view.convert(window.convertFromScreen(card.frame), from: nil)
        print("Collection snapshot geometry: file=\(url.lastPathComponent), window=\(window.frame), content=\(window.contentView?.frame ?? .zero), hosting.frame=\(view.frame), hosting.bounds=\(view.bounds), flipped=\(view.isFlipped), cardAX=\(card.frame), converted=\(actual)")
        try expect(actual.width > 100 && actual.height > 100 && view.bounds.insetBy(dx: -1, dy: -1).contains(actual),
                   "Actual card is visible and fully contained before rendering: \(actual)")
        let rect = actual.intersection(view.bounds).integral
        let bitmap = try render(view, in: rect)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Collection PNG encoding failed") }
        try png.write(to: url, options: .atomic)
        try expect(bitmap.pixelsWide == Int(rect.width * 2) && bitmap.pixelsHigh == Int(rect.height * 2),
                   "Evidence is an actual native 2x card, not a scaled screenshot")
        return bitmap
    }

    private static func render(_ view: NSView, in rect: NSRect) throws -> NSBitmapImageRep {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2),
            pixelsHigh: Int(rect.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw failure("Native collection bitmap allocation failed")
        }
        bitmap.size = rect.size
        view.cacheDisplay(in: rect, to: bitmap)
        return bitmap
    }

    private struct PixelMetrics {
        let fraction: Double
        let bounds: CGRect
        var width: CGFloat { bounds.width }
        var height: CGFloat { bounds.height }
        let neutralBrightness: Double
    }
    private static func pixels(_ bitmap: NSBitmapImageRep, stride step: Int = 4) -> PixelMetrics {
        var samples = 0, vivid = 0, neutral = 0
        var brightness: Double = 0
        var minX = bitmap.pixelsWide, maxX = -1, minY = bitmap.pixelsHigh, maxY = -1
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: step) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: step) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                let delta = (channels.max() ?? 0) - (channels.min() ?? 0)
                samples += 1
                if delta > 0.38 && (channels.max() ?? 0) > 0.60 {
                    vivid += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                } else if delta < 0.10 {
                    neutral += 1; brightness += Double(channels.reduce(0, +) / 3)
                }
            }
        }
        let bounds = vivid == 0 ? CGRect.zero : CGRect(x: CGFloat(minX) / 2, y: CGFloat(minY) / 2,
            width: CGFloat(maxX - minX + step) / 2, height: CGFloat(maxY - minY + step) / 2)
        return PixelMetrics(fraction: Double(vivid) / Double(max(1, samples)), bounds: bounds,
            neutralBrightness: brightness / Double(max(1, neutral)))
    }

    @MainActor private final class MenuProbe {
        var menus: [NSMenu] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 2
    }

    private static func click(_ target: CollectionAXNode, in view: NSView, window: NSWindow) async throws {
        let frame = target.interactionFrame
        try expect(!frame.isEmpty && window.frame.insetBy(dx: -1, dy: -1).contains(frame),
                   "The pointer target belongs to the fixture window")
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        let stamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: stamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: stamp + 0.02,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw failure("Cannot create owned card click")
        }
        NSApp.postEvent(up, atStart: true); window.sendEvent(down)
        if let remaining = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber, "Mouse release belongs only to its fixture")
            window.sendEvent(remaining)
        }
        await settle(view)
    }

    private static func collectionMenu(_ view: NSView, window: NSWindow, id: String, containing title: String) async throws -> NSMenu {
        let target = try await find(view, id: id)
        try expect(target.interactionFrame.width >= 31.5 && target.interactionFrame.height >= 31.5,
                   "Collection overflow retains a native 32-point collapse/management target")
        let probe = MenuProbe()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: nil) { note in
                guard let menu = note.object as? NSMenu else { return }
                MainActor.assumeIsolated { probe.menus.append(menu) }
            }
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                probe.menus.forEach { $0.cancelTrackingWithoutAnimation() }
                if ProcessInfo.processInfo.systemUptime >= probe.deadline,
                   let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                    NSApp.postEvent(escape, atStart: true)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common); RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); NotificationCenter.default.removeObserver(observer) }
        try await click(target, in: view, window: window)
        guard let menu = probe.menus.first(where: { $0.items.contains { $0.title == title } }) else {
            throw failure("Actual collection overflow must expose \(title)")
        }
        return menu
    }

    private static func collapseBatch(_ view: NSView, window: NSWindow, primary: Capture) async throws {
        let menu = try await collectionMenu(view, window: window, id: "capture-more-batch-\(primary.id.uuidString)",
                                             containing: "Collapse batch items")
        guard let item = menu.items.first(where: { $0.title == "Collapse batch items" }) else {
            throw failure("Batch collapse action disappeared")
        }
        try expect(item.isEnabled && item.action != nil, "Native overflow collapse remains actionable")
        menu.performActionForItem(at: menu.index(of: item)); await settle(view)
    }

    private static func checkWeekly(state: AppState, batch: CaptureCardGroup, hour: AutomaticHourGroup,
                                    output: URL) async throws {
        let hourIdentity = "\(hour.id.captureDay)-\(hour.id.hour)-\(hour.id.utcOffsetSeconds)"
        for width in [CGFloat(200), 350] { for dark in [false, true] { for isBatch in [true, false] {
            let kind = isBatch ? "batch" : "hour"
            let identity = isBatch ? "batch-\(batch.primary.id.uuidString)" : "hour-\(hourIdentity)"
            let captures = isBatch ? batch.captures : hour.captures
            let moreID = "capture-more-" + identity
            let fixture = WeeklyCollectionFixture(state: state, batch: batch, hour: isBatch ? nil : hour, width: width)
            try await withCard(fixture, width: width, dark: dark) { view, window in
                let summary = try await find(view, id: "collection-\(kind)-summary")
                let more = try await find(view, id: moreID)
                let selection = try await find(view, id: "caption-select-group-" + identity)
                let card = try await find(view, id: "fixture-collection-card")
                let pin = try await find(view, id: "shelf-pin-" + identity)
                for target in [summary, selection, pin, more] {
                    let frame = target.interactionFrame
                    try expect(frame.width > 0 && frame.height > 0 && card.frame.insetBy(dx: -1, dy: -1).contains(frame),
                               "The weekly collection keeps the actual accessible target inside its card: \(target.identifier ?? target.label)")
                }
                try expect(selection.frame.minX <= card.frame.minX + 7
                    && selection.frame.maxY >= card.frame.maxY - 7
                    && selection.frame.minY >= summary.frame.maxY - 1
                    && !summary.frame.intersects(selection.frame),
                    "Weekly collections always expose selection above content at the upper-left")
                try expect(abs(selection.frame.midY - more.interactionFrame.midY) <= 1
                    && selection.frame.maxX <= more.interactionFrame.minX,
                    "Weekly selection and overflow keep distinct upper-corner targets")
                let visible = nodes(view).filter { $0.frame.width > 0 && $0.frame.height > 0 }
                for id in [CaptureCopyButton.accessibilityIdentifier(for: captures),
                           "capture-trash-batch-\(batch.primary.id.uuidString)", "collection-original-folders"] {
                    try expect(!visible.contains { $0.identifier == id },
                               "Weekly secondary copy, delete and folder actions remain in overflow")
                }
                let filename = "weekly-\(kind)-collapsed-\(Int(width))-\(dark ? "dark" : "light")@2x.png"
                let bitmap = try await snapshot(view, window: window, to: output.appendingPathComponent(filename))
                let metric = pixels(bitmap)
                try expect(metric.fraction > 0.08 && metric.width > width * 0.5,
                           "Weekly compact collections retain actual recognizable image pixels")
                reports.append(["file": filename, "widthPoints": width, "heightPoints": bitmap.size.height,
                                "vividPixelFraction": metric.fraction, "surface": "WeeklyCollectionCard"])
                if width == 200 && !dark {
                    let selectionBefore = state.selectedCapture?.id
                    try expect(selection.press(), "Weekly collection selection activates independently")
                    await settle(view)
                    try expect((isBatch ? batch.isMinimized : !state.isHourlyGroupExpanded(hour.id))
                        && state.selectedCapture?.id == selectionBefore,
                        "Selecting a weekly collection neither expands it nor opens a detail page")
                    let deselect = try await find(view, id: "caption-select-group-" + identity)
                    try expect(deselect.valueText == "Selected" && deselect.press(), "Weekly group selection can be cleared independently")
                    await settle(view)
                    let expand = try await find(view, id: "collection-\(kind)-summary")
                    try expect(expand.press(), "Weekly preview opens its actual saved collection")
                    await settle(view)
                    try expect(isBatch ? !batch.isMinimized : state.isHourlyGroupExpanded(hour.id),
                               "Weekly expansion updates the production presentation state")
                    let collapseTitle = isBatch ? "Collapse batch items" : "Collapse actions"
                    let menu = try await collectionMenu(view, window: window, id: moreID, containing: collapseTitle)
                    for title in [collapseTitle, "Copy visible captures", "Archive visible captures…",
                                  "Delete \(captures.count) visible captures…"] {
                        try expect(menu.items.contains { $0.title == title && $0.isEnabled },
                                   "Weekly overflow preserves the actionable \(title) command")
                    }
                    if isBatch {
                        let commentTitle = captures.first?.comment.isEmpty == false ? "Comments…" : "Add comment"
                        let reminderTitle = captures.first?.reminderAt == nil ? "Add reminder" : "Edit reminder"
                        try expect(menu.items.contains { $0.title == commentTitle && $0.isEnabled && $0.action != nil }
                            && menu.items.contains { $0.title == reminderTitle && $0.isEnabled && $0.action != nil },
                                   "Weekly batch comment and reminder entry points match the saved fixture and remain actionable in overflow")
                    }
                    _ = try await snapshot(view, window: window,
                        to: output.appendingPathComponent("weekly-\(kind)-expanded-200-light@2x.png"))
                    guard let collapse = menu.items.first(where: { $0.title == collapseTitle }), collapse.action != nil else {
                        throw failure("Weekly collapse must be a native actionable menu item")
                    }
                    menu.performActionForItem(at: menu.index(of: collapse)); await settle(view)
                    try expect(isBatch ? batch.isMinimized : !state.isHourlyGroupExpanded(hour.id),
                               "Weekly overflow returns to the original collapsed collection")
                }
            }
        } } }
    }

    private static func assertCollapsed(_ view: NSView, window: NSWindow, kind: String, width: CGFloat,
                                        dark: Bool, count: String, time: String, output: URL) async throws -> Double {
        let summary = try await find(view, id: kind == "hour" ? "collection-hour-summary" : "collection-batch-summary")
        try expect(summary.frame.width > width * 0.75 && summary.frame.height >= 32,
                   "The entire compact summary is a readable accessible expansion target")
        let semantics = summary.label + " " + summary.valueText
        try expect(semantics.contains(count) && semantics.contains(time), "Collection count and original capture time are exposed: \(semantics)")
        try expect(kind == "hour" ? summary.label.hasPrefix("Expand actions,") : summary.label == "Expand batch items",
                   "Collection expansion preserves its established accessible action")
        let expectedHeight = CollectionPreviewLayout.previewHeight(compact: width == 200)
        try expect(summary.frame.height >= expectedHeight && summary.frame.height <= expectedHeight + 100,
                   "Compact collection summary preserves count/time without an oversized blank preview: \(summary.frame)")
        let card = try await find(view, id: "fixture-collection-card")
        try expect(card.frame.width >= width - 1 && card.frame.width <= width + 1,
                   "Collection fits the requested weekly/normal width without horizontal overflow")
        guard let choose = nodes(view).first(where: { $0.identifier?.hasPrefix("caption-select-group-") == true }) else {
            throw failure("Collapsed \(kind) collection must always expose its selection target")
        }
        try expect(choose.frame.minX <= card.frame.minX + 13
            && choose.frame.maxY >= card.frame.maxY - 13
            && choose.frame.minY >= summary.frame.maxY - 1
            && choose.frame.width >= 31.5 && choose.frame.height >= 31.5,
            "Collapsed daily collections keep a full-size selection target at the upper-left")
        for suffix in ["count", "time"] {
            if let metadata = nodes(view).first(where: { $0.identifier == "collection-\(kind)-\(suffix)" }) {
                try expect(metadata.frame.width > 0 && metadata.frame.height >= 9 && card.frame.insetBy(dx: -1, dy: -1).contains(metadata.frame),
                           "Visible collection \(suffix) glyphs fit the card")
            }
        }
        // Combined button AX intentionally hides decorative thumbnail children.
        // Validate real cached-image pixels rather than requiring those children.
        let filename = "\(kind)-collapsed-\(Int(width))-\(dark ? "dark" : "light")@2x.png"
        let bitmap = try await snapshot(view, window: window, to: output.appendingPathComponent(filename))
        let metric = pixels(bitmap)
        try expect(metric.fraction > 0.10 && metric.width > width * 0.55 && metric.height > expectedHeight * 0.55,
                   "Real colored previews span most of the collection, not a small decorative icon: \(metric)")
        reports.append(["file": filename, "widthPoints": width, "heightPoints": bitmap.size.height,
                        "previewHeightPoints": expectedHeight, "vividPixelFraction": metric.fraction,
                        "vividExtentWidthPoints": metric.width, "vividExtentHeightPoints": metric.height,
                        "neutralBrightness": metric.neutralBrightness, "count": count, "receipt": time])
        return metric.neutralBrightness
    }

    private static func assertFallbackCollapsed(_ view: NSView, window: NSWindow, kind: String,
        width: CGFloat, dark: Bool, factor: CGFloat, captures: [Capture], store: CaptureStore, count: String,
        receipt: String, filename: String, output: URL) async throws {
        let summary = try await find(view, id: kind == "hour" ? "collection-hour-summary" : "collection-batch-summary")
        let semantics = summary.label + " " + summary.valueText
        try expect(semantics.contains(count) && semantics.contains(receipt),
                   "Generic summaries retain the exact full count and saved date/clock receipt: \(semantics)")
        try expect(kind == "hour" ? summary.label.hasPrefix("Expand actions,") : summary.label == "Expand batch items",
                   "Fallback contents keep the same established expansion destination")
        let card = try await find(view, id: "fixture-collection-card")
        try expect(abs(card.frame.width - width) < 1 && card.frame.insetBy(dx: -1, dy: -1).contains(summary.frame),
                   "Fallback summary and its visible labels stay inside the narrow native card")
        try expect(summary.frame.width > width * 0.75 && summary.frame.height >= 32,
                   "Fallback collection has a full-width native expansion target of at least 32pt")
        let selected = CollectionPreviewSelection(captures: captures)
        try expect(selected.previews.allSatisfy { CapturePreviewFileReference.thumbnail(store: store, capture: $0) == nil },
                   "The rendered generic fixtures have no canonical thumbnail reference")
        let compact = width == 200
        let expectedHeight = CollectionPreviewLayout.previewHeight(compact: compact,
            zoom: WorkspaceZoomLayout(factor: factor), count: selected.previews.count, hasThumbnail: false)
        try expect(summary.frame.height >= expectedHeight && summary.frame.height <= expectedHeight + 100,
                   "Generic collection uses its compact content budget while preserving the count/receipt and omitted badge")
        if selected.previews.count <= 2 {
            try expect(expectedHeight <= (compact ? 88 : 96),
                       "One-row filename fallbacks no longer reserve a media-height blank region")
        }
        let bitmap = try await snapshot(view, window: window, to: output.appendingPathComponent(filename))
        reports.append(["file": filename, "widthPoints": width, "heightPoints": bitmap.size.height,
            "previewHeightPoints": expectedHeight, "zoomFactor": factor, "dark": dark,
            "previewCount": selected.previews.count, "omittedCount": selected.omittedCount,
            "count": count, "receipt": receipt, "content": "Synthetic .dat files without thumbnail references",
            "filenameVisibilityProof": "Native 2x PNG plus icon/two-line font geometry minimum; no OCR claims"])
    }

    private static func fixturePNG(index: Int) throws -> Data {
        let width = 600, height = 420
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Generic fixture image allocation failed")
        }
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.04, 0.78, 0.93), (0.94, 0.09, 0.55), (0.97, 0.64, 0.04)]
        let color = colors[index % colors.count]
        context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        context.fill(CGRect(x: 70, y: 70, width: 90 + index * 35, height: 90))
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw failure("Generic fixture image encoding failed")
        }
        return data
    }

    private static func immutableSnapshots(_ captures: [Capture], allowingPresentation: Bool) throws -> [UUID: Data] {
        try Dictionary(uniqueKeysWithValues: captures.map { capture in
            let encoded = try JSONEncoder().encode(CaptureSnapshot(capture))
            var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            if allowingPresentation { object.removeValue(forKey: "isMinimized"); object.removeValue(forKey: "updatedAt") }
            return (capture.id, try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
        })
    }
    private static func originalBytes(_ captures: [Capture], store: CaptureStore) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for capture in captures {
            for url in [store.managedURL(for: capture), store.previewURL(for: capture)].compactMap({ $0 }) {
                result[url.path] = try Data(contentsOf: url)
            }
        }
        return result
    }

    /// Day uses CaptureRow's preview-led branch, unlike the weekly collection
    /// summary. Selection must stay above the media without covering its pixels.
    private static func checkCompactCaptionSelection(output: URL) async throws {
        // This cohort must not enter the independent collection suite's saved
        // identity set: expansion there is required to create/delete nothing.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCaptionSelectionQA-\(UUID().uuidString)")
        let suite = "DaBinCaptionSelectionQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Caption selection QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: CollectionFixtureReminders()),
            robotPlacement: RobotPlacementSettings(defaults: nil), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Caption selection QA must not copy personal data") }),
            quickAccessSettings: QuickAccessSettings(defaults: nil))
        defer {
            state.shutdownNotificationPresentation(); state.focusSessions.shutdown()
            previews.shutdown(); auto.shutdown(); store.cancelArchiveRepair()
        }
        let png = try fixturePNG(index: 0)
        let image = try await state.store.importData(png, filename: "Fictional selection poster.png", projectName: "Card selection")
        let page = NSTextField(labelWithString: "Fictional contract proof")
        page.frame = NSRect(x: 0, y: 0, width: 360, height: 240)
        let pdf = try await state.store.importData(page.dataWithPDF(inside: page.bounds), filename: "Fictional contract proof.pdf", projectName: "Card selection")
        let text = try state.store.createNote(text: "Check the final artwork and send the client a proof.", projectName: "Card selection")
        for capture in [image, pdf] {
            guard let thumbnail = await PreviewService.writeThumbnail(png, root: state.store.root, id: capture.id) else {
                throw failure("The caption selection fixture needs its own local thumbnail")
            }
            capture.thumbnailRelativePath = thumbnail; capture.previewState = "ready"
            try state.store.save(captures: [capture])
        }
        let captures = [image, pdf, text]
        let before = try immutableSnapshots(captures, allowingPresentation: false)
        let bytes = try originalBytes(captures, store: state.store)
        let cases: [(WorkspaceStyle, CGFloat, Bool)] = [(.orbit, 320, false), (.orbit, 400, true), (.orbit, 760, true),
                                                       (.devin, 400, true), (.devin, 760, false),
                                                       (.bubble, 320, false), (.bubble, 760, true),
                                                       (.classic, 320, false), (.classic, 760, true)]
        for (style, width, dark) in cases {
            let cards = VStack(alignment: .leading, spacing: 12) {
                ForEach(captures) { capture in
                    CaptureRow(state: state, capture: capture, featured: false, compactCaptionLayout: true)
                }
            }.environment(\.daBinWorkspaceStyle, style)
            try await withCard(cards, width: width, dark: dark) { view, window in
                for capture in captures {
                    let id = capture.id.uuidString
                    let card = try await find(view, id: "capture-card-" + id)
                    let select = try await find(view, id: "caption-select-" + id)
                    try expect(select.interactionFrame.width >= 31.5 && select.interactionFrame.height >= 31.5,
                               "Every caption keeps its 32-point selection target")
                    try expect(card.frame.insetBy(dx: -1, dy: -1).contains(select.frame)
                        && select.frame.minX - card.frame.minX <= 24 && card.frame.maxY - select.frame.maxY <= 24,
                               "Image, PDF and text selectors sit at the card's upper-left corner in \(style.title)")
                    var previewBeforeSelection: NSRect?
                    if capture.kind == .image || capture.kind == .pdf {
                        _ = try await find(view, id: "card-media-ready-" + id)
                        let media = try await find(view, id: "card-media-open-" + id)
                        let title = try await find(view, id: "caption-file-identity-" + id)
                        let receipt = try await find(view, id: "capture-project-priority-" + id)
                        try expect(select.frame.minY >= media.frame.maxY + 2 && title.frame.maxY <= media.frame.minY - 2,
                                   "The selector stays above the full preview and the filename appears below it")
                        try expect(!title.frame.intersects(receipt.frame) && card.frame.insetBy(dx: -1, dy: -1).contains(title.frame),
                                   "The filename and receipt each have a distinct readable frame")
                        // The image and PDF fixtures share a 600 × 420 thumbnail.
                        // A wide card centers it once it reaches the 230-point height limit.
                        let inset = style.usesRoundedSurfaces ? DaBinBubbleShape.contentInsets(for: .card).leading : 8
                        let expectedWidth = min(card.frame.width - 2 * inset, 230 * 600.0 / 420)
                        let hit = media.interactionFrame
                        try expect(expectedWidth > 0 && abs(hit.width - expectedWidth) <= 2
                            && abs(hit.height - expectedWidth * 420 / 600) <= 2
                            && abs(hit.midX - card.frame.midX) <= 2,
                            "The \(style.title) \(Int(width))-point card centers its fitted preview: expected width \(expectedWidth), hit \(hit), card \(card.frame)")
                        previewBeforeSelection = hit.offsetBy(dx: -card.frame.minX, dy: -card.frame.minY)
                        try expect(receipt.frame.maxY <= media.frame.minY - 2,
                                   "Project, date and time stay in the receipt below the preview")
                    }
                    let route = state.route
                    try expect(select.press(), "The top-left selector is a real independent action")
                    await settle(view)
                    let selected = try await find(view, id: "caption-select-" + id)
                    try expect(selected.valueText == "Selected" && state.route == route,
                               "Selection changes the selection state without opening or editing the card")
                    if let before = previewBeforeSelection {
                        let selectedCard = try await find(view, id: "capture-card-" + id)
                        let selectedMedia = try await find(view, id: "card-media-open-" + id)
                        let after = selectedMedia.interactionFrame.offsetBy(dx: -selectedCard.frame.minX, dy: -selectedCard.frame.minY)
                        try expect(abs(before.minX - after.minX) <= 1 && abs(before.minY - after.minY) <= 1
                            && abs(before.width - after.width) <= 1 && abs(before.height - after.height) <= 1,
                            "Selecting the card preserves the preview's hit area and position: before \(before), after \(after)")
                    }
                    try expect(selected.press(), "The same target also deselects the card")
                    await settle(view)
                    let deselected = try await find(view, id: "caption-select-" + id)
                    try expect(deselected.valueText == "Not selected",
                               "Deselect restores the original state")
                    _ = try await find(view, id: CaptureCopyButton.accessibilityIdentifier(for: [capture]))
                    _ = try await find(view, id: "capture-trash-" + id)
                    _ = try await find(view, id: "capture-more-" + id)
                }
                _ = try await snapshot(view, window: window,
                    to: output.appendingPathComponent("caption-select-top-left-\(style.rawValue)-\(Int(width))-\(dark ? "dark" : "light")@2x.png"))
            }
        }
        try expect(try immutableSnapshots(captures, allowingPresentation: false) == before,
                   "Selection and responsive layout do not mutate image, PDF or text records")
        try expect(try originalBytes(captures, store: state.store) == bytes,
                   "Selection keeps every original and thumbnail byte unchanged")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        try expect(Set(reopened.captures.map(\.id)) == Set(captures.map(\.id)),
                   "The isolated selection cohort creates or deletes no captures during interaction")
        try await checkGoogleWorkspaceCards(state: state, output: output)
    }

    private static func briefThumbnail() throws -> Data {
        let size = NSSize(width: 600, height: 360)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor(srgbRed: 0.92, green: 0.10, blue: 0.53, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 38, y: 274, width: 100, height: 15)).fill()
        func line(_ text: String, y: CGFloat, size: CGFloat, bold: Bool = false) {
            (text as NSString).draw(at: NSPoint(x: 38, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
                .foregroundColor: NSColor(srgbRed: 0.15, green: 0.18, blue: 0.22, alpha: 1)
            ])
        }
        line("Fictional brand review", y: 302, size: 16)
        line("Review brief", y: 203, size: 42, bold: true)
        line("Revise the launch materials for client review.", y: 153, size: 20)
        line("Deliverables", y: 91, size: 17, bold: true)
        line("Homepage · Product overview · Direction deck", y: 58, size: 17)
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Could not draw the fixture brief") }
        return png
    }

    private static func slideThumbnail() throws -> Data {
        let size = NSSize(width: 800, height: 450)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(srgbRed: 0.07, green: 0.18, blue: 0.23, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor(srgbRed: 0.22, green: 0.60, blue: 0.66, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 478, y: 0, width: 322, height: 450)).fill()
        NSColor(srgbRed: 1, green: 0.73, blue: 0.24, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 559, y: 192, width: 198, height: 198)).fill()
        let coast = NSBezierPath()
        coast.move(to: NSPoint(x: 478, y: 72))
        coast.curve(to: NSPoint(x: 800, y: 201), controlPoint1: NSPoint(x: 616, y: 210), controlPoint2: NSPoint(x: 690, y: 105))
        coast.line(to: NSPoint(x: 800, y: 0)); coast.line(to: NSPoint(x: 478, y: 0)); coast.close()
        NSColor(srgbRed: 0.12, green: 0.32, blue: 0.35, alpha: 1).setFill(); coast.fill()
        func line(_ text: String, y: CGFloat, font: NSFont, color: NSColor = .white) {
            (text as NSString).draw(at: NSPoint(x: 42, y: y), withAttributes: [.font: font, .foregroundColor: color])
        }
        line("FIELDWORK STUDIO", y: 378, font: .systemFont(ofSize: 16, weight: .semibold))
        line("Coastal", y: 226, font: .systemFont(ofSize: 68, weight: .semibold))
        line("field guide", y: 149, font: .systemFont(ofSize: 68, weight: .semibold))
        line("Visual direction · Spring collection", y: 68, font: .systemFont(ofSize: 20))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Could not draw the fixture slide") }
        return png
    }

    private static func checkGoogleWorkspaceCards(state: AppState, output: URL) async throws {
        let output = ProcessInfo.processInfo.environment["DABIN_GOOGLE_CARD_QA_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? output.appendingPathComponent("google-workspace")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let project = "Fictional brand review"
        try state.workspace.createProject(name: project, colorHex: "745BC0")
        let examples = [
            ("Google Docs", "Review brief", "document/d/brief/edit?tab=t.3#heading=h.review"),
            ("Google Sheets", "Launch budget", "spreadsheets/d/budget/edit?resourcekey=0-a%2Bb#gid=741"),
            ("Google Slides", "Direction deck", "presentation/d/deck/edit?slide=id.p8#slide=id.p8")
        ]
        var items: [(capture: Capture, product: String, url: String)] = []
        for (product, title, path) in examples {
            let url = "https://docs.google.com/" + path
            let capture = try state.store.capture(text: url, projectName: project)[0]
            capture.title = title; capture.hasCustomTitle = true
            if product == "Google Docs" {
                guard let saved = await PreviewService.writeThumbnail(try briefThumbnail(), root: state.store.root, id: capture.id) else {
                    throw failure("Could not create the local Docs thumbnail")
                }
                capture.thumbnailRelativePath = saved; capture.previewState = "ready"
            }
            try state.store.save(captures: [capture])
            items.append((capture, product, url))
        }
        let captured = items.map(\.capture)
        let originals = try originalBytes(captured, store: state.store)
        let originalRecords = try immutableSnapshots(captured, allowingPresentation: false)
        var opened: [String] = []
        let opener = OpenURLAction { url in opened.append(url.absoluteString); return .handled }

        for example in items {
            let id = example.capture.id.uuidString
            for width in [CGFloat(320), 660] {
                state.route = .inbox; state.selectedCapture = nil
                let style: WorkspaceStyle = width == 320 ? .orbit : .devin
                let card = CaptureRow(state: state, capture: example.capture, featured: false, compactCaptionLayout: true)
                    .environment(\.daBinWorkspaceStyle, style).environment(\.openURL, opener)
                try await withCard(card, width: width, dark: style == .devin) { view, window in
                    let button = try await find(view, id: "google-workspace-open-" + id)
                    let title = try await find(view, id: "caption-file-identity-" + id)
                    let select = try await find(view, id: "caption-select-" + id)
                    let controls = [CaptureCopyButton.accessibilityIdentifier(for: [example.capture]), "capture-more-" + id, "capture-trash-" + id]
                    try expect(button.label.contains(example.product) && title.label.contains(example.capture.title),
                               "The preview names its Google product and the separate title names the saved card")
                    try expect(button.frame.width > 30 && button.frame.height > 30 && !button.frame.intersects(title.frame),
                               "Google preview and local detail use separate readable hit areas")
                    for controlID in controls {
                        let control = try await find(view, id: controlID)
                        try expect(control.frame.width > 0 && !button.frame.intersects(control.frame),
                                   "\(controlID) stays available outside the external action")
                    }
                    let name = example.product.replacingOccurrences(of: "Google ", with: "").lowercased()
                    _ = try await snapshot(view, window: window, to: output.appendingPathComponent("caption-\(name)-\(Int(width))@2x.png"))
                    let rect = view.convert(window.convertFromScreen(button.frame), from: nil).integral
                    let bitmap = try render(view, in: rect)
                    var markerPixels = 0
                    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 6) {
                        for x in stride(from: 0, to: bitmap.pixelsWide, by: 6) {
                            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                            let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                            let matches = switch example.product {
                            case "Google Docs": r > 0.72 && g < 0.30 && b > 0.36 // pink rule on the saved brief
                            case "Google Sheets": r < 0.35 && g > 0.45 && b < g // green file artwork
                            default: r > 0.75 && g > 0.5 && b < 0.35 // yellow file artwork
                            }
                            if matches { markerPixels += 1 }
                        }
                    }
                    try expect(markerPixels >= 8, "\(example.product) renders its cached brief or its own offline file artwork")
                    let count = opened.count
                    try await click(button, in: view, window: window)
                    try expect(Array(opened.dropFirst(count)) == [example.url] && state.route == .inbox,
                               "A real preview click dispatches exactly the original \(example.product) URL once")
                    try await click(select, in: view, window: window)
                    let selected = try await find(view, id: "caption-select-" + id)
                    try expect(selected.valueText == "Selected" && state.route == .inbox && opened.count == count + 1,
                               "The selector toggles only bulk selection")
                    try await click(title, in: view, window: window)
                    try expect(state.route == .detail && state.selectedCapture?.id == example.capture.id && opened.count == count + 1,
                               "Clicking the title opens DaBin details without launching the Google file again")
                }
            }
        }
        try expect(try originalBytes(captured, store: state.store) == originals
                   && immutableSnapshots(captured, allowingPresentation: false) == originalRecords,
                   "Opening and selecting Google cards preserve records and thumbnail bytes")
        for (location, example) in zip(WorkspaceFileSurface.Location.allCases, items) {
            let card = WorkspaceFileSurface(state: state, capture: example.capture, location: location)
                .environment(\.daBinWorkspaceStyle, .orbit).environment(\.openURL, opener)
            try await withCard(card, width: 400, dark: false) { view, window in
                let action = try await find(view, id: "google-workspace-open-" + example.capture.id.uuidString)
                let count = opened.count
                try await click(action, in: view, window: window)
                try expect(Array(opened.dropFirst(count)) == [example.url], "\(location.rawValue) dispatches the same exact file")
            }
        }
        let savedSheet = items[1]
        var originalFileOpens = 0
        for extended in [false, true] {
            let surface = extended
                ? AnyView(ExtendedCaptureCanvas(store: state.store, capture: savedSheet.capture, zoom: CaptureZoomState(),
                                                onOpenOriginal: { originalFileOpens += 1 }))
                : AnyView(DetailPreview(store: state.store, capture: savedSheet.capture, height: 210,
                                        onOpenOriginal: { originalFileOpens += 1 }))
            try await withCard(surface.frame(height: 210).environment(\.openURL, opener), width: 400, dark: false) { view, _ in
                let button = try await find(view, id: "google-workspace-open-" + savedSheet.capture.id.uuidString)
                let count = opened.count
                try expect(button.press(), "The detail and extended inspector expose an accessible Sheets action")
                await settle(view)
                try expect(Array(opened.dropFirst(count)) == [savedSheet.url] && originalFileOpens == 0,
                           "Detail and extended inspector each dispatch the exact sheet tab without opening a local original")
            }
        }
        state.libraryProject = project
        let board = OrbitProjectBoard(state: state).frame(height: 1_400)
            .environment(\.daBinWorkspaceStyle, .orbit).environment(\.openURL, opener)
        try await withCard(board, width: 660, dark: false) { view, window in
            for example in items {
                let button = try await find(view, id: "google-workspace-open-" + example.capture.id.uuidString)
                let count = opened.count
                try await click(button, in: view, window: window)
                try expect(Array(opened.dropFirst(count)) == [example.url], "The Projects board routes its matching Google file")
            }
        }
        let slideURL = "https://docs.google.com/presentation/d/coastal-field-guide/edit?usp=sharing#slide=id.cover"
        let slide = try state.store.capture(text: slideURL, projectName: project)[0]
        slide.title = "Coastal field guide"; slide.hasCustomTitle = true
        guard let savedSlide = await PreviewService.writeThumbnail(try slideThumbnail(), root: state.store.root, id: slide.id) else {
            throw failure("Could not save the local Slides cover")
        }
        slide.thumbnailRelativePath = savedSlide; slide.previewState = "ready"
        try state.store.save(captures: [slide])
        let slideCard = CaptureRow(state: state, capture: slide, featured: false, compactCaptionLayout: true)
            .environment(\.daBinWorkspaceStyle, .orbit).environment(\.openURL, opener)
        try await withCard(slideCard, width: 400, dark: false) { view, window in
            let action = try await find(view, id: "google-workspace-open-" + slide.id.uuidString)
            let rect = view.convert(window.convertFromScreen(action.frame), from: nil).integral
            let bitmap = try render(view, in: rect)
            var tealCoverPixels = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if c.redComponent < 0.35 && c.greenComponent > 0.45 && c.blueComponent > 0.5 { tealCoverPixels += 1 }
                }
            }
            try expect(tealCoverPixels > 75 && action.label.contains("Google Slides"),
                       "The real Slides control displays the local cover independently of its gold product mark")
            _ = try await snapshot(view, window: window, to: output.appendingPathComponent("slides-cover-400@2x.png"))
            let count = opened.count
            try await click(action, in: view, window: window)
            try expect(Array(opened.dropFirst(count)) == [slideURL], "The slide cover opens its exact saved slide fragment")
        }
        let shortcutURL = "https://docs.google.com/spreadsheets/d/shortcut/edit?usp=drive_link#gid=8"
        let shortcutBytes = try JSONSerialization.data(withJSONObject: ["url": shortcutURL])
        let shortcut = try await state.store.importData(shortcutBytes, filename: "Cost estimate.gsheet")
        let shortcutCard = CaptureRow(state: state, capture: shortcut, featured: false, compactCaptionLayout: true)
            .environment(\.openURL, opener)
        try await withCard(shortcutCard, width: 320, dark: false) { view, window in
            let button = try await find(view, id: "google-workspace-open-" + shortcut.id.uuidString)
            let count = opened.count
            try await click(button, in: view, window: window)
            for _ in 0..<8 where opened.count == count { await settle(view) }
            try expect(Array(opened.dropFirst(count)) == [shortcutURL], "A real file-card click resolves the preserved .gsheet")
            guard let source = state.store.managedURL(for: shortcut) else { throw failure("Lost owned shortcut") }
            try expect(try Data(contentsOf: source) == shortcutBytes, "External activation preserves the shortcut bytes")
        }
        let ordinary = ["https://example.org/studio-brief", "https://docs.google.com.example.org/document/d/decoy/edit"]
        for literal in ordinary {
            let capture = try state.store.capture(text: literal, projectName: project)[0]
            let card = CaptureRow(state: state, capture: capture, featured: false, compactCaptionLayout: true)
                .environment(\.openURL, opener)
            try await withCard(card, width: 320, dark: false) { view, _ in
                try expect(!nodes(view).contains { $0.identifier?.hasPrefix("google-workspace-open-") == true },
                           "Ordinary and deceptive links keep their existing capture presentation")
            }
        }
        let deckSection = items[2].url + "_review_"
        let chat = """
        Review [the brief](\(items[0].url)) and [Budget](\(items[1].url)).
        Deck: \(deckSection)
        Same budget again: \(items[1].url)
        [https://docs.google.com/document/d/misleading/edit](https://example.org)
        \(ordinary[1])
        """
        let message = AIWorkMessageText(text: chat).environment(\.openURL, opener).environment(\.daBinWorkspaceStyle, .orbit)
        for width in [CGFloat(320), 660] {
            try await withCard(message, width: width, dark: false) { view, window in
                let ids = Set(nodes(view).compactMap(\.identifier).filter { $0.hasPrefix("google-chat-file-") })
                try expect(ids == ["google-chat-file-0", "google-chat-file-1", "google-chat-file-2"],
                           "Only unique, recognized markdown destinations and bare file links produce chat actions")
                let count = opened.count
                for index in items.indices {
                    let action = try await find(view, id: "google-chat-file-" + String(index))
                    try expect(action.label.contains(items[index].product), "The chat action announces its Google product")
                    try await click(action, in: view, window: window)
                }
                try expect(Array(opened.dropFirst(count)) == [items[0].url, items[1].url, deckSection],
                           "Chat opens the exact destinations, including the complete slide fragment, once in message order")
                _ = try await snapshot(view, window: window, to: output.appendingPathComponent("chat-files-\(Int(width))@2x.png"))
            }
        }
        var attempts: [String] = []
        var accepts = false
        let alternateOpener = OpenURLAction { url in
            attempts.append(url.absoluteString)
            return accepts ? .handled : .discarded
        }
        try await withCard(AIWorkMessageText(text: deckSection).environment(\.openURL, alternateOpener),
                           width: 320, dark: false) { view, window in
            let errorID = "google-chat-browser-error"
            let fileButtonID = "google-chat-file-0"
            try await click(try await find(view, id: fileButtonID), in: view, window: window)
            _ = try await find(view, id: errorID)
            let dismiss = try await find(view, id: "google-chat-dismiss-browser-error")
            try await click(dismiss, in: view, window: window)
            try expect(!nodes(view).contains { $0.identifier == errorID }, "The browser error can be dismissed")
            try await click(try await find(view, id: fileButtonID), in: view, window: window)
            _ = try await find(view, id: errorID)
            accepts = true
            let retry = try await find(view, id: fileButtonID)
            try expect(retry.press(), "The same chat action supports an accessibility retry")
            await settle(view)
            try expect(attempts == Array(repeating: deckSection, count: 3) && !nodes(view).contains { $0.identifier == errorID },
                       "A successful retry opens the original file and clears the error")
        }
        print("Google Workspace UI screenshots: \(output.path)")
    }

    private static func run() async throws {
        try checkSelectionAndGeometry()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCollectionQA-\(UUID().uuidString)")
        let suite = "DaBinCollectionQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let zone = TimeZone(secondsFromGMT: 0)!
        let pngs = try (0..<3).map { try fixturePNG(index: $0) }
        var automatic: [Capture] = []
        var batch: [Capture] = []
        func receipt(_ origin: CaptureOrigin, _ action: UUID) -> CaptureReceiptContext {
            .automatic(origin, actionID: action, sourceApplicationName: "Fixture Studio", sourceApplicationBundleIdentifier: "com.dabin.fixture")
        }
        func image(_ index: Int, name: String, at: Date, receipt: CaptureReceiptContext) async throws -> Capture {
            let capture = try await store.importData(pngs[index], filename: name, at: at, timeZone: zone, receipt: receipt)
            guard let thumbnail = await PreviewService.writeThumbnail(pngs[index], root: root, id: capture.id) else {
                throw failure("Own local thumbnail could not be written")
            }
            capture.thumbnailRelativePath = thumbnail; capture.previewState = "ready"
            try store.save(captures: [capture])
            return capture
        }
        let first = UUID(), second = UUID(), third = UUID(), fourth = UUID()
        automatic.append(try await image(0, name: "Cyan study.png", at: date("2026-10-01T14:06:00Z"), receipt: receipt(.automaticScreenshot, first)))
        automatic.append(try await image(1, name: "Magenta study.png", at: date("2026-10-01T14:06:00Z"), receipt: receipt(.automaticScreenshot, first)))
        automatic.append(try await store.importData(Data("Fictional measured file A".utf8), filename: "Measurements.bin",
            at: date("2026-10-01T14:12:00Z"), timeZone: zone, receipt: receipt(.automaticClipboard, second)))
        automatic += try store.capture(text: "Studio note: compare the three colored samples.", at: date("2026-10-01T14:18:00Z"),
            timeZone: zone, receipt: receipt(.automaticClipboard, third))
        automatic.append(try await image(2, name: "Golden study.png", at: date("2026-10-01T14:24:00Z"), receipt: receipt(.automaticClipboard, fourth)))
        automatic += try store.capture(text: "Final fictional note: keep the originals unchanged.", at: date("2026-10-01T14:24:00Z"),
            timeZone: zone, receipt: receipt(.automaticClipboard, fourth))
        let batchAt = date("2026-10-01T16:20:00Z")
        for index in 0..<3 { batch.append(try await image(index, name: "Batch sample \(index + 1).png", at: batchAt, receipt: .manual)) }
        for index in 0..<2 {
            batch.append(try await store.importData(Data("Fictional batch file \(index)".utf8), filename: "Batch record \(index + 1).bin", at: batchAt, timeZone: zone))
        }
        var fallbackBatches: [[Capture]] = []
        for count in [2, 3, 4, 5] {
            let at = date("2026-10-01T18:00:00Z").addingTimeInterval(Double(count * 60))
            var captures: [Capture] = []
            for index in 0..<count {
                captures.append(try await store.importData(Data("Fictional generic record \(count)-\(index)".utf8),
                    filename: "Fictional sample \(index + 1).dat", at: at, timeZone: zone))
            }
            fallbackBatches.append(captures)
        }
        var fallbackAutomatic: [Capture] = []
        for index in 0..<4 {
            fallbackAutomatic.append(try await store.importData(Data("Fictional automatic record \(index)".utf8),
                filename: "Fictional sample \(index + 1).dat", at: date("2026-10-01T13:00:00Z").addingTimeInterval(Double(index * 60)),
                timeZone: zone, receipt: receipt(.automaticClipboard, UUID())))
        }
        let allFallback = fallbackBatches.flatMap { $0 } + fallbackAutomatic
        try expect(allFallback.allSatisfy { $0.originalFilename?.hasSuffix(".dat") == true
            && CapturePreviewFileReference.thumbnail(store: store, capture: $0) == nil },
            "Generic native fixtures are actual local .dat captures without placeholder thumbnail references")
        for capture in automatic + batch + allFallback { try store.setMinimized(capture, minimized: true) }
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Collection QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        defer { previews.shutdown(); auto.shutdown() }
        let state = AppState(store: store, previews: previews, reminders: ReminderService(store: store, client: CollectionFixtureReminders()),
            robotPlacement: RobotPlacementSettings(defaults: nil), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Collection expansion must not write the clipboard") }),
            quickAccessSettings: QuickAccessSettings(defaults: nil))
        state.selectedDay = date("2026-10-01T12:00:00Z")
        let groups = HourlyCaptureFeed.cards(from: automatic, filter: .all, today: state.selectedDay, calendarTimeZone: zone)
        guard groups.count == 1, case .automaticHour(let hour) = groups[0],
              let batchGroup = CaptureCardGroup.cards(from: batch).first else { throw failure("Fictional collection fixtures did not group") }
        try expect(hour.totalActionCount == 4 && hour.totalCaptureCount == 6 && batchGroup.captures.count == 5,
                   "Fixtures contain multi-capture actions and an actual five-file batch")
        let all = automatic + batch + allFallback
        let baseline = try immutableSnapshots(all, allowingPresentation: true)
        let hourlyBaseline = try immutableSnapshots(automatic, allowingPresentation: false)
        let fallbackHourlyBaseline = try immutableSnapshots(fallbackAutomatic, allowingPresentation: false)
        let fallbackHours = HourlyCaptureFeed.cards(from: fallbackAutomatic, filter: .all,
            today: state.selectedDay, calendarTimeZone: zone)
        guard fallbackHours.count == 1, case .automaticHour(let fallbackHour) = fallbackHours[0] else {
            throw failure("Generic automatic fixtures did not group into one hour")
        }
        try expect(fallbackHour.totalActionCount == 4 && fallbackHour.totalCaptureCount == 4,
                   "Generic hourly preview represents four distinct real capture actions")
        let bytes = try originalBytes(all, store: store)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/qa/collection-card-presentation", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await checkCompactCaptionSelection(output: output)
        let hourTime = "\(prettyDay(hour.id.captureDay, includeWeekday: false)) · \(hour.id.rangeLabel)"
        var brightness: [String: Double] = [:]
        for width in [CGFloat(200), 350] {
            for dark in [false, true] {
                try await withCard(HourlyCaptureCard(state: state, group: hour, compact: width == 200), width: width, dark: dark) { view, window in
                    let value = try await assertCollapsed(view, window: window, kind: "hour", width: width, dark: dark,
                        count: "6 captures", time: hourTime, output: output)
                    brightness["hour-\(Int(width))-\(dark)"] = value
                }
                try await withCard(GroupedCaptureCard(state: state, group: batchGroup, compact: width == 200), width: width, dark: dark) { view, window in
                    let value = try await assertCollapsed(view, window: window, kind: "batch", width: width, dark: dark,
                        count: "5 captures", time: captureReceiptText(batchGroup.primary), output: output)
                    brightness["batch-\(Int(width))-\(dark)"] = value
                    try expect(!nodes(view).contains { $0.label == "Show items" || $0.label == "Show batch items" },
                               "Minimized batch has no redundant second expansion control")
                }
            }
            for kind in ["hour", "batch"] {
                try expect((brightness["\(kind)-\(Int(width))-false"] ?? 0) - (brightness["\(kind)-\(Int(width))-true"] ?? 0) > 0.20,
                           "Actual light and dark card pixels exercise distinct native themes")
            }
        }
        for width in [CGFloat(200), 260] {
            for dark in [false, true] {
                for factor in [CGFloat(1), 2] {
                    for captures in fallbackBatches {
                        guard let group = CaptureCardGroup.cards(from: captures).first, group.isImportedBatch else {
                            throw failure("Generic file captures did not retain their real batch grouping")
                        }
                        try await withCard(GroupedCaptureCard(state: state, group: group, compact: width == 200)
                            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor)), width: width, dark: dark) { view, window in
                            try await assertFallbackCollapsed(view, window: window, kind: "batch", width: width, dark: dark,
                                factor: factor, captures: captures, store: store, count: "\(captures.count) captures",
                                receipt: captureReceiptText(group.primary),
                                filename: "fallback-batch-\(captures.count)-\(Int(width))-\(dark ? "dark" : "light")-zoom\(Int(factor * 100))@2x.png", output: output)
                            let expand = try await find(view, id: "collection-batch-summary")
                            try expect(expand.press(), "Generic batch opens through its actual native summary action")
                            await settle(view)
                            try expect(captures.allSatisfy { !$0.isMinimized }, "Generic expansion exposes every actual saved file")
                            try await collapseBatch(view, window: window, primary: group.primary)
                            await settle(view)
                            try expect(captures.allSatisfy(\.isMinimized), "Generic batch returns to its persisted collapsed state")
                            _ = try await find(view, id: "collection-batch-summary")
                        }
                    }
                    let fallbackReceipt = "\(prettyDay(fallbackHour.id.captureDay, includeWeekday: false)) · \(fallbackHour.id.rangeLabel)"
                    try await withCard(HourlyCaptureCard(state: state, group: fallbackHour, compact: width == 200)
                        .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor)), width: width, dark: dark) { view, window in
                        try await assertFallbackCollapsed(view, window: window, kind: "hour", width: width, dark: dark,
                            factor: factor, captures: fallbackAutomatic, store: store, count: "4 captures", receipt: fallbackReceipt,
                            filename: "fallback-hour-4-\(Int(width))-\(dark ? "dark" : "light")-zoom\(Int(factor * 100))@2x.png", output: output)
                        let expand = try await find(view, id: "collection-hour-summary")
                        try expect(expand.press(), "Generic hour opens through its actual native summary action")
                        await settle(view)
                        try expect(state.isHourlyGroupExpanded(fallbackHour.id), "Generic hourly expansion exposes its real saved actions")
                        let collapse = try await find(view, label: "Collapse actions")
                        try expect(collapse.frame.width >= 32 && collapse.frame.height >= 32,
                                   "Generic expanded hour retains a visible 32pt return target")
                        try expect(collapse.press(), "Generic hour returns through the actual native collapse action")
                        await settle(view)
                        try expect(!state.isHourlyGroupExpanded(fallbackHour.id), "Generic hour restores its compact summary")
                    }
                }
            }
        }
        // Weekly summaries pass an explicit 72pt budget. Generic rows may
        // grow to their useful filename minimum; real media must stay exact.
        for width in [CGFloat(200), 260] {
            for dark in [false, true] {
                for factor in [CGFloat(1), 2] {
                    for captures in fallbackBatches where captures.count >= 3 {
                        let selected = CollectionPreviewSelection(captures: captures)
                        let compact = width == 200
                        let expectedGrid = CollectionPreviewLayout.previewHeight(compact: compact,
                            zoom: WorkspaceZoomLayout(factor: factor), count: selected.previews.count, hasThumbnail: false)
                        let card = VStack(alignment: .leading, spacing: 4) {
                            Text("Explicit weekly fallback").font(.system(size: 12)).frame(height: 40)
                            CollectionPreviewMosaic(store: store, captures: captures, compact: compact, height: 72)
                        }.accessibilityElement(children: .contain)
                            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
                        try await withCard(card, width: width, dark: dark) { view, window in
                            let mosaic = try await find(view, id: "collection-preview-mosaic")
                            let frame = try await find(view, id: "fixture-collection-card")
                            try expect(mosaic.frame.width > 0 && frame.frame.insetBy(dx: -1, dy: -1).contains(mosaic.frame),
                                       "Explicit weekly generic preview remains inside its actual native card")
                            if selected.omittedCount == 0 {
                                try expect(abs(mosaic.frame.height - expectedGrid) < 1,
                                           "Explicit 72pt generic grid grows only to its count-aware useful filename budget")
                            } else {
                                try expect(mosaic.frame.height >= expectedGrid + 10 && mosaic.frame.height <= expectedGrid + 24,
                                           "Omitted generic count has its own natural band without covering or shrinking filename rows")
                            }
                            let filename = "fallback-explicit72-\(captures.count)-\(Int(width))-\(dark ? "dark" : "light")-zoom\(Int(factor * 100))@2x.png"
                            let bitmap = try await snapshot(view, window: window, to: output.appendingPathComponent(filename))
                            reports.append(["file": filename, "widthPoints": width, "heightPoints": bitmap.size.height,
                                "previewHeightPoints": mosaic.frame.height, "gridHeightPoints": expectedGrid,
                                "requestedHeightPoints": 72, "zoomFactor": factor, "dark": dark,
                                "previewCount": selected.previews.count, "omittedCount": selected.omittedCount,
                                "content": "Synthetic .dat explicit weekly preview; native height and full screenshot"])
                        }
                    }
                }
            }
        }
        for omitted in [false, true] {
            let mediaCaptures = omitted ? batch : Array(batch.prefix(4))
            for factor in [CGFloat(1), 2] {
                let geometry = CollectionFixtureGeometry()
                let card = VStack(alignment: .leading, spacing: 4) {
                    Text("Explicit weekly media").font(.system(size: 12)).frame(height: 40)
                    CollectionPreviewMosaic(store: store, captures: mediaCaptures, compact: true, height: 72)
                        .background(CollectionFixtureGeometryView(geometry: geometry)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true))
                }.accessibilityElement(children: .contain)
                    .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor))
                try await withCard(card, width: 200, dark: false) { view, window in
                    let mosaic = try await find(view, id: "collection-preview-mosaic")
                    let fixture = try await find(view, id: "fixture-collection-card")
                    let selected = CollectionPreviewSelection(captures: mediaCaptures)
                    let provenance: [[String: Any]] = selected.previews.map { capture in
                        let reference = CapturePreviewFileReference.thumbnail(store: store, capture: capture)
                        return ["id": capture.id.uuidString, "kind": capture.kind.rawValue,
                            "title": capture.title, "canonicalThumbnail": reference?.relativePath ?? "none",
                            "thumbnailFileExists": reference.map { FileManager.default.fileExists(atPath:
                                $0.root.appendingPathComponent($0.relativePath).path) } ?? false]
                    }
                    let diagnostic: [String: Any] = ["requestedGridHeightPoints": 72, "zoomFactor": factor,
                        "omittedCount": selected.omittedCount,
                        "mosaicAXFrame": NSStringFromRect(mosaic.frame), "fixtureAXFrame": NSStringFromRect(fixture.frame),
                        "nativeGeometryFrame": NSStringFromRect(geometry.view?.frame ?? .zero),
                        "nativeGeometryBounds": NSStringFromRect(geometry.view?.bounds ?? .zero),
                        "nativeGeometryMounted": geometry.view?.window === window, "selectedCaptures": provenance]
                    let diagnosticName = "media-explicit72-mixed\(mediaCaptures.count)-zoom\(Int(factor * 100))-diagnostic.json"
                    try JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys])
                        .write(to: output.appendingPathComponent(diagnosticName), options: .atomic)
                    print("Collection explicit media diagnostic: \(diagnostic), file=\(output.appendingPathComponent(diagnosticName).path)")
                    let filename = "media-explicit72-mixed\(mediaCaptures.count)-200-light-zoom\(Int(factor * 100))@2x.png"
                    _ = try await snapshot(view, window: window, to: output.appendingPathComponent(filename))
                    try expect(selected.previews.count == 4 && selected.omittedCount == (omitted ? 1 : 0)
                        && selected.previews.filter { CapturePreviewFileReference.thumbnail(store: store, capture: $0) != nil }.count == 3,
                        "Explicit media fixtures have three real thumbnail references and one actual file fallback")
                    guard let native = geometry.view else { throw failure("Explicit media native geometry is absent") }
                    try expect(native.window === window && abs(native.bounds.width - 200) < 1,
                               "Explicit media artwork is mounted at its actual native requested width")
                    if omitted {
                        try expect(native.bounds.height >= 72 + 10 && native.bounds.height <= 72 + 24,
                                   "Mixed collection's omitted count adds its natural band above the 72pt grid")
                    } else {
                        try expect(abs(native.bounds.height - 72) < 1,
                                   "Actual thumbnail-backed weekly artwork preserves its explicit 72pt physical height at both zooms")
                    }
                    let nativeScreenFrame = window.convertToScreen(native.convert(native.bounds, to: nil))
                    try expect(fixture.frame.insetBy(dx: -1, dy: -1).contains(nativeScreenFrame)
                        && mosaic.frame.insetBy(dx: -1, dy: -1).contains(nativeScreenFrame),
                        "The physical artwork fits the card and is covered by the mosaic accessibility description")
                    // SwiftUI may include the uncropped image in the ignored children's AX union.
                    // Render past the cell edges to detect visible overflow from the real thumbnails.
                    let mediaRect = view.convert(window.convertFromScreen(nativeScreenFrame), from: nil)
                    let padded = mediaRect.insetBy(dx: -12, dy: -24).integral
                    let artwork = pixels(try render(view, in: padded), stride: 1)
                    let grid = CGRect(x: mediaRect.minX - padded.minX, y: mediaRect.maxY - padded.minY - 72,
                                      width: mediaRect.width, height: 72)
                    try expect(artwork.fraction > 0.08 && artwork.width > grid.width * 0.5
                        && artwork.height > grid.height * 0.5 && grid.contains(artwork.bounds),
                        "Actual thumbnail pixels appear in the 72pt grid and never spill into its surrounding padding or label")
                    let rows = CollectionPreviewMosaicLayout(count: 4, size: CGSize(width: 200, height: 72), compact: true)
                    let row = rows.frames[3]
                    let zoom = WorkspaceZoomLayout(factor: factor)
                    let titleFontSize = min(zoom.fontSize(10), max(9.5, (row.height - 6) / 2.6))
                    let titleFont = NSFont.systemFont(ofSize: titleFontSize, weight: .semibold)
                    let textWidth = row.width - 6 - zoom.fontSize(11) - 4
                    let filenameBounds = NSAttributedString(string: selected.previews[3].title, attributes: [.font: titleFont])
                        .boundingRect(with: CGSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
                    try expect(titleFontSize >= 10 && filenameBounds.height + 6 <= row.height,
                               "Actual mixed-file title fits two readable native font lines inside its 34pt row at both zooms")
                    reports.append(["file": filename, "gridHeightPoints": 72, "nativeBodyHeightPoints": native.bounds.height,
                        "mosaicAXHeightPoints": mosaic.frame.height, "renderedArtwork": NSStringFromRect(artwork.bounds),
                        "expectedGridInPaddedRender": NSStringFromRect(grid), "omittedCount": selected.omittedCount,
                        "requestedHeightPoints": 72, "zoomFactor": factor, "content": "Three actual synthetic thumbnails and one file fallback",
                        "tightFallbackFontPoints": titleFontSize, "filenameHeightPoints": filenameBounds.height,
                        "diagnostic": diagnosticName])
                }
            }
        }
        for dark in [false, true] {
            try await withCard(HourlyCaptureCard(state: state, group: hour), width: 650, dark: dark) { view, window in
                let expand = try await find(view, id: "collection-hour-summary")
                try expect(expand.press(), "Accessible full-preview activation opens the hourly collection")
                await settle(view)
                try expect(state.isHourlyGroupExpanded(hour.id), "Hourly expansion state is real, not only a changed label")
                let collapse = try await find(view, label: "Collapse actions")
                try expect(collapse.frame.width > 0 && collapse.frame.height > 0,
                           "Expanded hour offers a visible accessible collapse action")
                _ = try await snapshot(view, window: window, to: output.appendingPathComponent("hour-expanded-650-\(dark ? "dark" : "light")@2x.png"))
                try expect(try immutableSnapshots(automatic, allowingPresentation: false) == hourlyBaseline,
                           "Opening an hour changes no saved capture, receipt or edit timestamp")
                try expect(collapse.press(), "Hourly collection can be collapsed through its real control")
                await settle(view)
                try expect(!state.isHourlyGroupExpanded(hour.id), "Hourly collection restores its summary state")
                _ = try await find(view, id: "collection-hour-summary")
            }
            try await withCard(GroupedCaptureCard(state: state, group: batchGroup), width: 650, dark: dark) { view, window in
                let expand = try await find(view, id: "collection-batch-summary")
                try expect(expand.press(), "Accessible full-preview activation opens the batch")
                await settle(view)
                try expect(batch.allSatisfy { !$0.isMinimized }, "Batch expansion changes every member's presentation flag")
                _ = try await find(view, id: "capture-more-batch-\(batchGroup.primary.id.uuidString)")
                try expect(!nodes(view).contains { $0.identifier == "collection-batch-summary" || $0.identifier == "collection-preview-mosaic" },
                           "Expanded batch shows item details without a duplicate overview mosaic")
                let reopened = try CaptureStore(root: root)
                try expect(reopened.captures.filter { Set(batch.map(\.id)).contains($0.id) }.allSatisfy { !$0.isMinimized },
                           "Existing batch expansion semantics persist in the isolated archive")
                _ = try await snapshot(view, window: window, to: output.appendingPathComponent("batch-expanded-650-\(dark ? "dark" : "light")@2x.png"))
                try await collapseBatch(view, window: window, primary: batchGroup.primary)
                await settle(view)
                try expect(batch.allSatisfy(\.isMinimized), "Batch returns to the minimized preview-led overview")
                _ = try await find(view, id: "collection-batch-summary")
            }
        }
        try await checkWeekly(state: state, batch: batchGroup, hour: hour, output: output)
        try expect(try immutableSnapshots(all, allowingPresentation: true) == baseline,
                   "Only established batch presentation flags/edit times change; identities, titles, originals, receipts and history survive")
        try expect(try immutableSnapshots(automatic, allowingPresentation: false) == hourlyBaseline,
                   "Repeated hourly expansion and collapse remain entirely transient")
        try expect(try immutableSnapshots(fallbackAutomatic, allowingPresentation: false) == fallbackHourlyBaseline,
                   "Generic hourly opening/return never alters saved receipts, contents or edit timestamps")
        try expect(try originalBytes(all, store: store) == bytes, "All original and thumbnail file bytes remain untouched")
        let reopened = try CaptureStore(root: root)
        try expect(Set(reopened.captures.map(\.id)) == Set(all.map(\.id)), "No expansion creates or deletes saved captures")
        try expect(reopened.captures.filter { Set((batch + fallbackBatches.flatMap { $0 }).map(\.id)).contains($0.id) }.allSatisfy(\.isMinimized),
                   "All final collapsed media and generic batch states remain persisted")
        let report: [String: Any] = ["checksPassed": checks, "fixtures": reports,
            "privacy": "Fictional temporary archive/preferences; local geometric images; own-process offscreen non-key AX; no clipboard/network/global input",
            "renderMethod": "Production HourlyCaptureCard, GroupedCaptureCard and WeeklyCollectionCard in native 2x NSHostingViews",
            "hourActionCount": hour.totalActionCount, "hourCaptureCount": hour.totalCaptureCount, "batchCaptureCount": batch.count,
            "fallbackBatchCounts": fallbackBatches.map(\.count), "fallbackHourCaptureCount": fallbackAutomatic.count]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("collection-card-presentation-report.json"), options: .atomic)
        print("PASS: \(checks) collection selection, layout, native preview, theme, AX expansion and data preservation checks. \(output.path)")
    }
}
