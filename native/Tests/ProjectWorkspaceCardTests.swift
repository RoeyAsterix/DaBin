import AppKit
import ApplicationServices
import Darwin
import Foundation
import PDFKit
import SwiftUI

// Also permits verifying these cards against a retained, source-bound QA
// module while unrelated work is actively changing the shared source tree.
#if canImport(DaBinTestCore)
@testable import DaBinTestCore
#endif

@MainActor private final class ProjectCardFixtureWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class ProjectCardNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@MainActor private final class ProjectCardActions {
    var opened = 0
    var selected = 0
    var detailed = 0
}

@MainActor private final class ProjectCardAvailability: ObservableObject {
    @Published var isEnabled = true
}

@MainActor private struct ProjectCardFixture: View {
    @ObservedObject var state: AppState
    let item: ProjectWorkspaceItem
    let compact: Bool
    let actions: ProjectCardActions
    var previewFocused = false
    var threadControls = false
    @State private var selected = false
    @FocusState private var focus: String?

    var body: some View {
        ProjectWorkspaceCard(state: state, item: item, selected: selected, compact: compact,
            color: ProjectColorChoice.color(for: "7568D8"), focus: $focus, previewFocused: previewFocused,
            onToggleInlineThread: threadControls && item.capture?.aiWork != nil ? {} : nil,
            open: { actions.opened += 1 },
            select: { selected.toggle(); actions.selected += 1 },
            details: { actions.detailed += 1 }, makeTask: {}, drag: { [] })
    }
}

@MainActor private struct ProjectCardComparison: View {
    let state: AppState
    let items: [ProjectWorkspaceItem]
    let compact: Bool
    let actions: ProjectCardActions
    @ObservedObject var availability: ProjectCardAvailability
    var cardWidth: CGFloat = 320
    var previewFocused = false
    var threadControls = false

    var body: some View {
        let columns = compact ? 1 : min(3, items.count)
        let rows = (items.count + columns - 1) / columns
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        if index < items.count {
                            ProjectCardFixture(state: state, item: items[index], compact: compact, actions: actions,
                                               previewFocused: previewFocused, threadControls: threadControls)
                                .frame(width: cardWidth)
                        }
                    }
                }
            }
        }.padding(12).background(Palette.background).disabled(!availability.isEnabled)
    }
}

@MainActor private struct ProjectCardAX {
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
    // Native menu titles can expose attributed text on newer macOS versions.
    static func plainText(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { Self.plainText($0) }.first { !$0.isEmpty } ?? ""
    }
    var valueText: String { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? "" }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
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
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let values = value(name) as? [Any] { result += values }
        }
        if let values = attribute("AXChildren") as? [Any] { result += values }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

/// Production cards with fictional local data, offscreen non-key windows and
/// injected open/clipboard/notification behavior. Never reads the user's archive.
@main @MainActor private final class ProjectWorkspaceCardTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result: Int32 = 1

    static func main() {
        let app = NSApplication.shared
        let delegate = ProjectWorkspaceCardTests()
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
            catch { result = 1; fputs("Project card QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: ProjectWorkspaceCardTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "ProjectWorkspaceCardTests", code: checks, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        guard try condition() else { throw failure(message) }
    }
    private static func settle(_ view: NSView) async throws {
        let started = ContinuousClock.now
        for _ in 0..<6 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(35)) }
        try expect(ContinuousClock.now - started < .seconds(4), "Card updates leave the run loop responsive")
    }
    private static func nodes(_ view: NSView) -> [ProjectCardAX] {
        var result: [ProjectCardAX] = [], seen = Set<ObjectIdentifier>()
        func visit(_ candidate: Any, depth: Int) {
            guard depth < 45, let object = candidate as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ProjectCardAX(object: object); result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }
    private static func find(_ id: String, in view: NSView) async throws -> ProjectCardAX {
        for _ in 0..<6 {
            if let node = nodes(view).first(where: { $0.identifier == id && $0.frame.width > 0 && $0.frame.height > 0 }) { return node }
            try await settle(view)
        }
        throw failure("Missing visible card control \(id): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))")
    }

    private static func bitmap(_ view: NSView, rect: NSRect? = nil) throws -> NSBitmapImageRep {
        let bounds = (rect ?? view.bounds).integral
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
            pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw failure("Could not allocate fictional card image")
        }
        bitmap.size = bounds.size; view.cacheDisplay(in: bounds, to: bitmap)
        return bitmap
    }

    private static func saveFixture(_ view: NSView, name: String, output: URL) throws {
        guard let png = try bitmap(view).representation(using: .png, properties: [:]) else {
            throw failure("Could not encode fictional card image")
        }
        let destination = output.appendingPathComponent(name + "@2x.png")
        try png.write(to: destination, options: .atomic)
        print("FIXTURE: \(destination.path)")
    }

    private static func syntheticPNG() throws -> Data {
        guard let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 2_400,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Could not allocate synthetic thumbnail")
        }
        context.setFillColor(CGColor(red: 0.10, green: 0.70, blue: 0.84, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        context.setFillColor(CGColor(red: 0.97, green: 0.65, blue: 0.12, alpha: 1))
        context.fill(CGRect(x: 80, y: 60, width: 200, height: 250))
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw failure("Could not encode synthetic thumbnail")
        }
        return data
    }

    private static func syntheticPDF() throws -> Data {
        // The valid local PDFPage fixture also used by CaptureCardPreviewTests;
        // no generated thumbnail is supplied to the card under test.
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 300, height: 420), flipped: false) { bounds in
            NSColor.white.setFill(); bounds.fill()
            NSColor.systemPurple.setFill(); bounds.insetBy(dx: 20, dy: 20).fill()
            return true
        }
        guard let page = PDFPage(image: image) else { throw failure("Cannot create the fictional PDF page") }
        document.insert(page, at: 0)
        guard let data = document.dataRepresentation() else { throw failure("Cannot encode the fictional PDF") }
        return data
    }

    private static func checkPDFPreview(_ item: ProjectWorkspaceItem, in view: NSView) async throws {
        let preview = try await find("project-preview-" + item.id, in: view)
        guard let window = view.window else { throw failure("PDF card needs its isolated window") }
        let rect = view.convert(window.convertFromScreen(preview.frame), from: nil)
        try expect(view.bounds.insetBy(dx: -1, dy: -1).contains(rect), "The whole PDF preview fits its native fixture")
        var purple = 0, samples = 0
        for attempt in 0..<6 {
            let image = try bitmap(view, rect: rect)
            purple = 0; samples = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: image.pixelsWide, by: 4) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    samples += 1
                    if color.redComponent > 0.35 && color.blueComponent > 0.55 && color.greenComponent < 0.55 { purple += 1 }
                }
            }
            if Double(purple) / Double(max(1, samples)) > 0.20 { break }
            if attempt < 5 { try await settle(view) }
        }
        try expect(Double(purple) / Double(max(1, samples)) > 0.20,
                   "The PDF card renders the saved purple page across its preview, not a filename/icon/blank fallback")
        if let capture = item.capture {
            try expect(!nodes(view).contains { $0.identifier == "card-filename-" + capture.id.uuidString },
                "A project card with actual PDF pixels does not append an automatic filename row")
        }
    }

    private static func checkImagePreview(_ item: ProjectWorkspaceItem, in view: NSView) async throws {
        let preview = try await find("project-preview-" + item.id, in: view)
        guard let window = view.window else { throw failure("Image preview needs its isolated window") }
        let rect = view.convert(window.convertFromScreen(preview.frame), from: nil).intersection(view.bounds)
        try expect(rect.width > 0 && rect.height > 0, "Synthetic image preview remains on the card")
        var cyan = 0, orange = 0
        for attempt in 0..<6 {
            let image = try bitmap(view, rect: rect)
            cyan = 0; orange = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: image.pixelsWide, by: 4) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
                    if r < 0.30 && g > 0.55 && b > 0.65 { cyan += 1 }
                    if r > 0.80 && g > 0.45 && g < 0.80 && b < 0.30 { orange += 1 }
                }
            }
            if cyan > 30 && orange > 15 { break }
            if attempt < 5 { try await settle(view) }
        }
        try expect(cyan > 30 && orange > 15,
                   "Real saved image colors remain visible, including for image tasks (cyan \(cyan), orange \(orange))")
        if let capture = item.capture {
            try expect(!nodes(view).contains { $0.identifier == "card-filename-" + capture.id.uuidString },
                "A project card with actual image pixels keeps its preview after task conversion without a filename row")
        }
    }

    private static func withFixture(state: AppState, items: [ProjectWorkspaceItem], compact: Bool,
                                    dark: Bool, actions: ProjectCardActions, width: CGFloat? = nil, factor: CGFloat = 1,
                                    availability: ProjectCardAvailability? = nil,
                                    workspaceStyle: WorkspaceStyle? = nil,
                                    previewFocused: Bool = false, textSize: DaBinTextSize = .standard, threadControls: Bool = false,
                                    operation: (NSView) async throws -> Void) async throws {
        let columns = compact ? 1 : min(3, items.count)
        let rows = (items.count + columns - 1) / columns
        let cardWidth = width ?? (compact ? 296 : 320)
        // Media now leads each natural-height card. The old 190/340pt fixture
        // rows clipped its footer; only the offscreen backing window grows.
        // Actual content height and containment remain checked independently.
        let rowHeight = factor > 1 ? 640 : (compact ? 360 : 480)
        let size = CGSize(width: CGFloat(columns) * cardWidth + CGFloat(columns - 1) * 12 + 24,
                          height: CGFloat(rows * rowHeight + (rows - 1) * 12 + 24))
        let root = ProjectCardComparison(state: state, items: items, compact: compact, actions: actions,
                                         availability: availability ?? ProjectCardAvailability(), cardWidth: cardWidth,
                                         previewFocused: previewFocused, threadControls: threadControls)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .daBinBubbleMenuHost()
            .environment(\.daBinWorkspaceStyle, workspaceStyle ?? EnvironmentValues().daBinWorkspaceStyle)
            .environment(\.daBinTooltipsEnabled, false).environment(\.displayScale, 2)
            .environment(\.workspaceZoom, WorkspaceZoomLayout(factor: factor, textSize: textSize))
            .daBinTextSize(textSize)
            .preferredColorScheme(dark ? .dark : .light)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size); hosting.sizingOptions = []
        let window = ProjectCardFixtureWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.appearance = appearance; hosting.appearance = appearance; window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        window.orderFront(nil)
        try await settle(hosting)
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success && window.frame.maxX < 0 && !window.isKeyWindow && !window.isMainWindow,
                   "Only own-process offscreen, non-key card fixtures initialize")
        try await settle(hosting)
        try await operation(hosting)
    }

    private static let bubble = EnvironmentValues().daBinWorkspaceStyle.usesRoundedSurfaces

    private static func checkLobbyReadability(state: AppState, output: URL) async throws {
        let capture = try state.store.createTask(text: "Review the final artwork and confirm the print deadline",
            planning: TaskPlanning(priority: .high),
            projectName: "Fictional international print campaign and production review")
        let item = ProjectWorkspaceItem.capture(capture)
        let originalPlan = capture.taskPlanning
        let actions = ProjectCardActions()
        for style in WorkspaceStyle.allCases {
            for width: CGFloat in [260, 700] {
                for dark in [false, true] {
                    try await withFixture(state: state, items: [item], compact: false, dark: dark,
                        actions: actions, width: width, factor: 2, workspaceStyle: style,
                        previewFocused: true, textSize: .extraLarge) { view in
                        let card = try await find("project-card-" + item.id, in: view)
                        let footer = try await find("project-card-footer-" + item.id, in: view)
                        let project = try await find("project-task-project-" + item.id, in: view)
                        let receipt = try await find("project-receipt-" + item.id, in: view)
                        let select = try await find("project-select-" + item.id, in: view)
                        let more = try await find("project-more-" + item.id, in: view)
                        let controls = try await find("project-card-controls-" + item.id, in: view)
                        let title = try await heading(capture, in: view)
                        let bounds = card.frame.insetBy(dx: -1, dy: -1)
                        try expect([footer, project, receipt, select, more, controls, title].allSatisfy { bounds.contains($0.frame) },
                            "Enlarged lobby text and independent controls fit the card in every theme")
                        try expect(footer.frame.insetBy(dx: -1, dy: -1).contains(project.frame)
                            && footer.frame.insetBy(dx: -1, dy: -1).contains(receipt.frame)
                            && !project.frame.intersects(receipt.frame),
                            "Full saved date and project share a bounded footer without colliding at 140% text")
                        let sameLine = project.frame.minY < receipt.frame.maxY && receipt.frame.minY < project.frame.maxY
                        try expect(sameLine ? project.frame.maxX <= receipt.frame.minX + 1 : receipt.frame.maxY <= project.frame.minY + 1,
                            "The saved date follows its project, wrapping beneath it only when needed")
                        try expect((receipt.label + receipt.valueText).contains(captureReceiptText(capture))
                            && (project.label + project.valueText).contains(capture.projectName!),
                            "Wrapped lobby metadata retains its complete saved date and project")
                        try expect(select.frame.minX - card.frame.minX <= 24
                            && card.frame.maxY - select.frame.maxY <= 24
                            && !select.frame.intersects(title.frame) && !more.frame.intersects(title.frame)
                            && footer.frame.maxY <= controls.frame.minY + 1,
                            "Selection remains upper-left while commands stay separate from title and receipt")
                        try saveFixture(view,
                            name: "project-lobby-readable-\(style.rawValue)-\(Int(width))-text140-zoom200-\(dark ? "dark" : "light")",
                            output: output)
                    }
                }
            }
        }
        try expect(capture.taskPlanning == originalPlan && !capture.isCompleted
            && actions.opened == 0 && actions.selected == 0 && actions.detailed == 0,
            "Changing card scale and theme does not invoke actions or mutate the task")
    }

    private static func openTarget(_ item: ProjectWorkspaceItem, in view: NSView) async throws -> ProjectCardAX {
        let body = "project-details-" + item.id
        if bubble, let capture = item.capture, !nodes(view).contains(where: { $0.identifier == body }) {
            return try await find("capture-open-title-" + capture.id.uuidString, in: view)
        }
        return try await find(body, in: view)
    }

    private static func heading(_ capture: Capture, in view: NSView) async throws -> ProjectCardAX {
        // Titles are now native open/drag targets in both appearances.
        try await find("capture-open-title-" + capture.id.uuidString, in: view)
    }

    // A single line and its 32-point hit target are different heights. Count
    // the separated bands of glyphs in the title's actual light/dark render.
    private static func renderedTitleLines(_ heading: ProjectCardAX, in view: NSView, dark: Bool) throws -> Int {
        guard let window = view.window else { throw failure("Missing window for rendered title") }
        let rect = view.convert(window.convertFromScreen(heading.frame), from: nil).intersection(view.bounds)
        guard !rect.isEmpty else { throw failure("Title is outside its fixture") }
        let image = try bitmap(view, rect: rect)
        let minimumBand = max(1, Int(4 * CGFloat(image.pixelsHigh) / rect.height))
        var lines = 0, consecutiveRows = 0
        for y in 0..<image.pixelsHigh {
            var inkPixels = 0
            for x in 0..<image.pixelsWide {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let isInk = dark ? min(color.redComponent, color.greenComponent, color.blueComponent) > 0.65
                                 : max(color.redComponent, color.greenComponent, color.blueComponent) < 0.42
                if isInk { inkPixels += 1 }
                if inkPixels >= 3 { break }
            }
            consecutiveRows = inkPixels >= 3 ? consecutiveRows + 1 : 0
            if consecutiveRows == minimumBand { lines += 1 }
        }
        return lines
    }

    private static func checkRoles(_ items: [ProjectWorkspaceItem], in view: NSView, compact: Bool) async throws {
        guard let window = view.window else { throw failure("Card role needs its fixture window") }
        let bounds = window.convertToScreen(view.bounds).insetBy(dx: -1, dy: -1)
        for item in items {
            let badge = try await find("project-kind-" + item.id, in: view)
            let role = ProjectCardRole(item: item)
            try expect(badge.label == role.title, "Accessible role is explicit: \(role.title), not color alone")
            let status = item.capture?.isTask == true ? (item.capture?.isCompleted == true ? "Completed" : "To do") : ""
            // SwiftUI static labels may omit AXValue or repeat the label. The
            // preview and actionable completion control must expose task state
            // independently below; do not require a native control-only value.
            try expect(badge.valueText.isEmpty || badge.valueText == status || badge.valueText == role.title,
                       "Role badge never exposes a conflicting state: '\(badge.valueText)' for \(role.title)")
            try expect(bounds.contains(badge.frame), "Role badge fits \(compact ? "320-point compact" : "grid") fixture")
            let select = try await find("project-select-" + item.id, in: view)
            try expect(!badge.frame.intersects(select.frame), "Role badge does not overlap the independent selection target")
            let preview = nodes(view).first { $0.identifier == "project-preview-" + item.id }
            let details = try await openTarget(item, in: view)
            let more = try await find("project-more-" + item.id, in: view)
            let receipt = try await find("project-receipt-" + item.id, in: view)
            let card = try await find("project-card-" + item.id, in: view)
            if let capture = item.capture, capture.hasCustomTitle || capture.kind == .task {
                let heading = try await heading(capture, in: view)
                let usablePlacement = bubble ? !heading.frame.intersects(select.frame)
                    : select.frame.maxX <= heading.frame.minX + 1 && heading.frame.minY < select.frame.maxY && select.frame.minY < heading.frame.maxY
                try expect((heading.label == capture.title || heading.valueText == capture.title || heading.label == "Open " + capture.title)
                    && heading.role == "AXButton"
                    && card.frame.insetBy(dx: -1, dy: -1).contains(heading.frame)
                    && heading.frame.width > 0 && usablePlacement,
                    "The project card begins with its selection circle followed by its full accessible title")
            } else {
                try expect(select.frame.minX <= card.frame.minX + 13,
                           "A project card with no entered title keeps selection at its leading edge")
            }
            try expect(bubble ? !select.frame.intersects(details.frame) : select.frame.minY >= (preview?.frame.maxY ?? details.frame.maxY) - 1,
                       "Project selection is always visible before the card content")
            try expect(abs(select.frame.midY - more.frame.midY) <= 1
                && select.frame.maxX <= more.frame.minX,
                "Selection and overflow remain independent in the upper corners")
            for control in [select, details, more] + [preview].compactMap({ $0 }) {
                try expect(control.frame.width >= 31.5 && control.frame.height >= 31.5 && bounds.contains(control.frame),
                           "Compact title, selection, preview and native More retain 32-point targets: \(control.identifier ?? control.label), \(control.frame) inside \(bounds)")
            }
            for control in [select, more] + [preview].compactMap({ $0 }) {
                try expect(!details.frame.intersects(control.frame), "Details remains independent from selection, preview and More")
            }
            try expect(details.frame.maxY > receipt.frame.maxY && bounds.contains(receipt.frame),
                       "Title leads the full original receipt without truncating its date")
            if let capture = item.capture {
                let expected = captureReceiptText(capture) + " · " + (capture.kind == .text ? "Text" : captureTypeLabel(capture.kind))
                try expect(receipt.label == expected || receipt.valueText == expected,
                           "Compact metadata exposes the complete saved date/time and category: expected=\(expected), label=\(receipt.label), value=\(receipt.valueText)")
                if capture.projectName != nil {
                    let project = try await find("project-task-project-" + item.id, in: view)
                    let sameLine = project.frame.minY < receipt.frame.maxY && receipt.frame.minY < project.frame.maxY
                    try expect(sameLine ? project.frame.maxX <= receipt.frame.minX + 1 : receipt.frame.maxY <= project.frame.minY + 1,
                               "The capture receipt follows its project inside the project card footer")
                }
            }
            if let preview {
                let card = try await find("project-card-" + item.id, in: view)
                if bubble {
                    let limit: CGFloat = compact ? 65 : 87
                    try expect(preview.frame.height >= 32 && preview.frame.height <= limit
                        && preview.frame.width <= 165 && card.frame.insetBy(dx: -1, dy: -1).contains(preview.frame),
                        "The content-sized picture is a reachable target inside the project Bubble")
                    try expect(!preview.frame.intersects(details.frame) && !preview.frame.intersects(receipt.frame),
                        "Media and its caption have separate open targets and fit around metadata")
                } else {
                    try expect(preview.frame.height >= 99 && preview.frame.height <= (compact ? 151 : 300),
                               "Real media retains a bounded, recognizable preview in both layouts")
                    try expect(preview.frame.minY >= details.frame.maxY - 1,
                               "The creative precedes its content label and receipt")
                    try expect(preview.frame.width >= card.frame.width - 25
                        && preview.frame.height > details.frame.height && preview.frame.height > receipt.frame.height,
                               "Media spans the card and remains its largest individual content region")
                    if !compact {
                        try expect(preview.frame.height >= card.frame.height * 0.5,
                                   "The standard media preview occupies at least half of the actual card, independent of fixture height")
                    }
                }
            } else {
                try expect(item.capture.map(CaptureCardPreviewPolicy.hasMedia) != true,
                           "Only text content omits the media surface; no decorative task-icon substitute")
            }
            if item.capture?.isTask == true {
                let toggle = try await find("project-task-toggle-" + item.id, in: view)
                try expect(toggle.label == (item.capture?.isCompleted == true ? "Reopen task" : "Complete task"),
                           "Only tasks have the correct actionable completion state")
                if let capture = item.capture, let taskPriority = capture.taskPlanning?.priority,
                   taskPriority != .none {
                    let project = try await find("project-task-project-" + item.id, in: view)
                    let priority = try await find("task-priority-tag-" + capture.id.uuidString, in: view)
                    let sameLine = receipt.frame.minY < priority.frame.maxY && priority.frame.minY < receipt.frame.maxY
                    try expect(sameLine ? receipt.frame.maxX <= priority.frame.minX + 1 : priority.frame.maxY <= receipt.frame.minY + 1,
                               "Task priority follows the receipt in the project card footer")
                    try expect(!project.frame.intersects(priority.frame) && bounds.contains(priority.frame),
                               "Project and priority stay separate and fully inside the card at compact widths")
                    if compact, [CaptureKind.text, .task].contains(capture.kind) {
                        let details = try await openTarget(item, in: view)
                        let frames = "project=\(project.frame), priority=\(priority.frame), title=\(details.frame)"
                        try expect(project.frame.width >= 60,
                                   "Compact project name retains readable room beside even the longer Medium priority label: \(frames)")
                        let card = try await find("project-task-content-" + item.id, in: view)
                        let metadata = project.frame.union(priority.frame)
                        try expect(card.frame.insetBy(dx: -1, dy: -1).contains(metadata)
                            && metadata.maxY <= details.frame.minY + 1,
                                   "Secondary project and priority metadata stay below the content and inside its readable width: \(frames)")
                    }
                }
            } else {
                try expect(!nodes(view).contains { $0.identifier == "project-task-toggle-" + item.id },
                           "Notes and captures do not inherit a task completion control")
            }
        }
    }

    /// Regress the actual lobby controls, including retained/current files,
    /// approved task states and long filenames. Inspect real AX target geometry
    /// rather than comparing the view against its own spacing constants.
    private static func checkCompactFileActions(state: AppState, png: Data, output: URL) async throws {
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Card review",
            threadID: UUID().uuidString.lowercased(), threadTitle: "Fictional card review", parentThreadID: nil,
            turnID: "layout", occurredAt: Date(), prompt: "Prepare the local product review files.", outputs: [
                .init(id: "image", path: "exports/Product artwork.png", operation: "created", content: png),
                .init(id: "reference", path: "exports/International production schedule and supplier feedback.docx", operation: "referenced", content: nil),
                .init(id: "task", path: "exports/Approved cover artwork.png", operation: "created", content: png)
            ])
        let files = try await state.store.importAIWork(receipt, projectName: "Fictional studio")
        guard let picture = files.first(where: { $0.aiWork?.outputID == "image" }),
              let reference = files.first(where: { $0.aiWork?.outputID == "reference" }),
              let task = files.first(where: { $0.aiWork?.outputID == "task" }) else { throw failure("Missing card-layout fixtures") }
        try state.store.convertToTask(task)
        try state.store.setAIApproval(AIWorkApproval(at: Date(), reason: "Reviewed locally"), for: task, replacing: nil)
        let items = [picture, reference, task].map(ProjectWorkspaceItem.capture)
        let before = files.map { ($0.id, $0.isTask, $0.isCompleted, AIWorkFileRetention(capture: $0).expectedVerification) }
        var report: [[String: Any]] = []
        for style in WorkspaceStyle.allCases {
            for dark in [false, true] {
                for (width, factor, textSize): (CGFloat, CGFloat, DaBinTextSize) in [
                    (260, 1, .standard), (320, 1, .standard), (520, 1, .standard), (260, 2, .extraLarge)
                ] {
                    let actions = ProjectCardActions()
                    try await withFixture(state: state, items: items, compact: false, dark: dark,
                        actions: actions, width: width, factor: factor, workspaceStyle: style,
                        previewFocused: true, textSize: textSize, threadControls: true) { view in
                        var cardFrames: [NSRect] = []
                        for capture in [picture, reference, task] {
                            let item = ProjectWorkspaceItem.capture(capture), id = capture.id.uuidString
                            let card = try await find("project-card-" + item.id, in: view)
                            let controls = try await find("project-card-controls-" + item.id, in: view)
                            let title = try await find((CaptureCardPreviewPolicy.cardTitle(capture) != nil ? "capture-open-title-" : "orbit-file-name-") + id, in: view)
                            let footer = try await find("project-card-footer-" + item.id, in: view)
                            let preview = try await find("project-preview-" + item.id, in: view)
                            var ids = ["ai-download-file-" + id, "ai-card-chat-" + id,
                                       "ai-original-file-" + id, "orbit-file-thread-toggle-" + id,
                                       (capture.isTask ? "project-ai-open-task-" : "project-ai-make-task-") + id]
                            if capture.id != reference.id { ids.append("ai-drag-file-" + id) }
                            if capture.isTask {
                                ids.append("project-task-toggle-" + item.id)
                                ids.append("ai-approved-version-" + id)
                            }
                            var targets: [ProjectCardAX] = []
                            for id in ids { targets.append(try await find(id, in: view)) }
                            let bounds = card.frame.insetBy(dx: -1, dy: -1)
                            try expect([controls,title,footer,preview].allSatisfy { bounds.contains($0.frame) },
                                "Every card region fits at \(style.rawValue) \(width), \(textSize.rawValue)% text")
                            try expect(targets.allSatisfy { $0.frame.width >= 30 && $0.frame.height >= 30
                                && controls.frame.insetBy(dx: -1,dy: -1).contains($0.frame) },
                                "Compact file commands retain independent native mouse and keyboard targets")
                            for (index,target) in targets.enumerated() {
                                for other in targets.dropFirst(index + 1) {
                                    try expect(!target.frame.insetBy(dx: 0.5,dy: 0.5).intersects(other.frame),
                                        "Card action targets never collide, including when the row wraps")
                                    if abs(target.frame.midY - other.frame.midY) < 12 {
                                        try expect(abs(target.frame.midY - other.frame.midY) < 1,
                                            "Mixed file, drag, task and thread controls share the row center")
                                    }
                                }
                            }
                            let select = try await find("project-select-" + item.id, in: view)
                            if textSize == .extraLarge {
                                try expect(title.frame.width >= card.frame.width - 32 && title.frame.maxY <= select.frame.minY - 2,
                                    "Enlarged narrow filenames receive a full-width line below the header controls")
                            }
                            let project = try await find("project-task-project-" + item.id, in: view)
                            let date = try await find("project-receipt-" + item.id, in: view)
                            if textSize == .extraLarge {
                                try expect(date.frame.maxY <= project.frame.minY && date.frame.width >= footer.frame.width - 1,
                                    "Large dates use their own readable footer line instead of a narrow column")
                            }
                            let physical = view.convert(view.window!.convertFromScreen(card.frame), from: nil)
                            try expect(view.bounds.insetBy(dx: -1,dy: -1).contains(physical),
                                "Visual fixture includes the complete card, including enlarged text and footer")
                            try expect(controls.frame.maxY <= title.frame.minY + 1
                                && preview.frame.maxY <= controls.frame.minY + 1
                                && footer.frame.maxY <= preview.frame.minY + 1,
                                "Filename, actions, saved content and receipt stay in a clear reading order")
                            try expect(controls.frame.height <= (capture.isTask ? 70 : 34),
                                "Common file actions occupy one compact row, wrapping only at narrow widths")
                            try expect(targets.allSatisfy { !$0.label.isEmpty },
                                "Icon commands keep descriptive accessibility names")
                            cardFrames.append(card.frame)
                            report.append(["style":style.rawValue,"dark":dark,"width":width,
                                "zoom":factor,"textPercent":textSize.rawValue,"task":capture.isTask,
                                "actionAreaHeight":controls.frame.height,"targets":targets.map { ["label":$0.label,
                                    "frame":NSStringFromRect($0.frame)] }])
                        }
                        guard let window = view.window, let union = cardFrames.reduce(nil as NSRect?, { $0?.union($1) ?? $1 }) else {
                            throw failure("Missing card frame for visual review")
                        }
                        let crop = view.convert(window.convertFromScreen(union), from: nil).insetBy(dx: -12,dy: -12).intersection(view.bounds)
                        let bitmap = try bitmap(view, rect: crop)
                        let name = "file-actions-\(style.rawValue)-\(Int(width))-text\(textSize.rawValue)-\(dark ? "dark" : "light")@2x.png"
                        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
                        try expect(actions.opened == 0 && actions.selected == 0 && actions.detailed == 0,
                            "Passive card review never invokes file or task operations")
                    }
                }
            }
        }
        try expect(zip(before,files).allSatisfy { before,after in
            before.0 == after.id && before.1 == after.isTask && before.2 == after.isCompleted && before.3 == AIWorkFileRetention(capture: after).expectedVerification
        }, "All card renders preserve source identity, task state and original verification")
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys])
            .write(to: output.appendingPathComponent("file-action-geometry.json"))
    }

    private static func checkAIFileCards(state: AppState, png: Data) async throws {
        let prompt = "Turn the approved sketch into a cover for the trail guide."
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Codex", workspace: "/Projects/Trail",
            threadID: UUID().uuidString.lowercased(), threadTitle: "Trail guide", parentThreadID: nil,
            turnID: "cover", occurredAt: Date(), prompt: prompt, outputs: [
                .init(id: "image", path: "exports/Trail cover.png", operation: "created", content: png),
                .init(id: "slides", path: "exports/Trail slides.pptx", operation: "referenced", content: nil)
            ])
        let captures = try await state.store.importAIWork(receipt, projectName: "Trail guide")
        guard let image = captures.first(where: { $0.aiWork?.outputID == "image" }),
              let slides = captures.first(where: { $0.aiWork?.outputID == "slides" }) else {
            throw failure("Missing AI file card fixtures")
        }
        for style in [WorkspaceStyle.classic, .bubble, .orbit] {
            let actions = ProjectCardActions()
            try await withFixture(state: state, items: [.capture(image), .capture(slides)],
                                  compact: false, dark: false, actions: actions, workspaceStyle: style) { view in
                let picture = try await find("ai-card-file-" + image.id.uuidString, in: view)
                let promptID = (style == .orbit ? "orbit-receipt-prompt-" : "ai-card-prompt-") + slides.id.uuidString
                let fallback = try await find(promptID, in: view)
                let imageSurface = try await find("project-preview-" + ProjectWorkspaceItem.capture(image).id, in: view)
                let referenceSurface = try await find("project-preview-" + ProjectWorkspaceItem.capture(slides).id, in: view)
                let imageID = ProjectWorkspaceItem.capture(image).id
                let card = try await find("project-card-" + imageID, in: view)
                let selection = try await find("project-select-" + imageID, in: view)
                let pin = try await find("shelf-pin-" + image.id.uuidString, in: view)
                let more = try await find("project-more-" + imageID, in: view)
                try expect(selection.frame.width >= 32 && selection.frame.height >= 32
                    && pin.frame.width >= 30 && pin.frame.height >= 32
                    && more.frame.width >= 32 && more.frame.height >= 32
                    && [selection, pin, more].allSatisfy {
                        card.frame.insetBy(dx: -1, dy: -1).contains($0.frame)
                            && $0.frame.minY >= imageSurface.frame.maxY - 1
                    }
                    && selection.frame.maxX <= pin.frame.minX + 1 && pin.frame.maxX <= more.frame.minX + 1
                    && !selection.frame.intersects(pin.frame) && !selection.frame.intersects(more.frame)
                    && !pin.frame.intersects(more.frame),
                    "\(style.rawValue) keeps AI selection, Shelf pin and More in separate full-size top-header targets above the preview")
                let shelfBefore = state.workspace.shelfCaptureIDs
                var shelfAfter = shelfBefore
                if !shelfAfter.insert(image.id).inserted { shelfAfter.remove(image.id) }
                try expect(pin.press(), "\(style.rawValue) exposes an actionable AI Shelf pin")
                try await settle(view)
                try expect(state.workspace.shelfCaptureIDs == shelfAfter
                    && WorkspaceStore(root: state.store.root).shelfCaptureIDs == shelfAfter
                    && actions.opened == 0 && actions.selected == 0 && actions.detailed == 0,
                    "The AI Shelf pin durably toggles only its own capture without opening, selecting or inspecting it")
                let unpin = try await find("shelf-pin-" + image.id.uuidString, in: view)
                try expect(unpin.press(), "The AI Shelf pin can restore its prior membership")
                try await settle(view)
                try expect(state.workspace.shelfCaptureIDs == shelfBefore
                    && WorkspaceStore(root: state.store.root).shelfCaptureIDs == shelfBefore
                    && actions.opened == 0 && actions.selected == 0 && actions.detailed == 0,
                    "Restoring AI Shelf membership keeps every other card and callback unchanged")
                try expect(picture.label.contains("Trail cover.png") && picture.frame.height > 0
                           && imageSurface.frame.insetBy(dx: -2, dy: -2).contains(picture.frame)
                           && referenceSurface.label.contains("Trail slides.pptx"),
                           "The saved image leads with an accessible visual preview and both files retain accessible names")
                if style == .orbit {
                    let referenceCard = try await find("project-card-" + ProjectWorkspaceItem.capture(slides).id, in: view)
                    let promptText = try await find(promptID + "-text", in: view)
                    try expect((promptText.label == prompt || promptText.valueText == prompt)
                               && referenceCard.frame.insetBy(dx: -2, dy: -2).contains(fallback.frame)
                               && !referenceSurface.frame.intersects(fallback.frame)
                               && fallback.frame.minY >= referenceSurface.frame.maxY - 1,
                               "Orbit shows the exact producing prompt above its reference preview in a separate connected node")
                    try expect(!nodes(view).contains { $0.identifier == promptID + "-expand" }
                               && actions.opened == 0 && actions.selected == 0 && actions.detailed == 0,
                               "A fully visible short prompt needs no redundant expansion control and leaves file actions untouched")
                    let imagePrompt = try await find("orbit-receipt-prompt-" + image.id.uuidString, in: view)
                    let imagePromptText = try await find("orbit-receipt-prompt-" + image.id.uuidString + "-text", in: view)
                    try expect((imagePromptText.label == prompt || imagePromptText.valueText == prompt)
                               && !imageSurface.frame.intersects(imagePrompt.frame)
                               && imagePrompt.frame.minY >= imageSurface.frame.maxY - 1,
                               "Orbit connects the same exact prompt above the retained visual file without covering its preview")
                } else {
                    try expect(fallback.label.contains(prompt)
                               && referenceSurface.frame.insetBy(dx: -2, dy: -2).contains(fallback.frame),
                               "Classic and Bubble references without saved preview bytes show their producing prompt inside the preview")
                }
                let imageName = try await find("ai-card-name-" + image.id.uuidString, in: view)
                let referenceName = try await find("ai-card-name-" + slides.id.uuidString, in: view)
                // SwiftUI static text exposes its contents as AXValue on macOS;
                // labelled controls may instead use AXTitle or AXDescription.
                try expect((imageName.label == "Trail cover.png" || imageName.valueText == "Trail cover.png")
                           && (referenceName.label == "Trail slides.pptx" || referenceName.valueText == "Trail slides.pptx"),
                           "Both visual and reference cards show their filename")
                try expect(picture.frame.minY >= imageName.frame.maxY - 2,
                           "The saved visual preview appears above its filename")
                try expect(!nodes(view).contains { $0.identifier == "ai-card-prompt-" + image.id.uuidString },
                           "The saved visual preview takes priority over duplicate prompt text")
                try expect(!nodes(view).contains(where: { $0.identifier == "ai-card-file-" + slides.id.uuidString }),
                           "A reference card never substitutes a different file for its preview")
                let currentImage = try await find("project-preview-" + ProjectWorkspaceItem.capture(image).id, in: view)
                let currentReference = try await find("project-preview-" + ProjectWorkspaceItem.capture(slides).id, in: view)
                try expect(currentImage.press() && currentReference.press(),
                           "Both retained and reference AI previews keep their independent content-opening actions")
                try expect(actions.opened == 2 && actions.selected == 0 && actions.detailed == 0,
                           "Opening either AI preview calls its intended content action once without selection or inspector changes")
                guard let original = state.store.managedURL(for: image) else { throw failure("The retained AI original disappeared") }
                try expect(try Data(contentsOf: original) == png && state.store.managedURL(for: slides) == nil,
                           "Prompt and preview interactions preserve exact retained bytes and never invent a saved reference copy")
            }
        }
    }

    private static func run() async throws {
        let fullAXTitle = "Fictional project — שלום / 日本語"
        try expect(ProjectCardAX.plainText(fullAXTitle) == fullAXTitle
            && ProjectCardAX.plainText(NSAttributedString(string: fullAXTitle)) == fullAXTitle
            && ProjectCardAX.plainText(NSNull()) == nil,
            "AX label extraction preserves complete plain and attributed titles without inventing non-text labels")
        let watchdog = DispatchWorkItem {
            FileHandle.standardError.write(Data("FAIL: Project card QA exceeded 90 seconds\n".utf8)); _exit(124)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 90, execute: watchdog)
        defer { watchdog.cancel() }

        for kind in CaptureKind.allCases {
            let capture = Capture(kind: kind, originalText: "Fictional captured original", title: "Fictional \(kind.rawValue)")
            let expected: ProjectCardRole = kind == .task ? .task : .capture
            try expect(ProjectCardRole(item: .capture(capture)) == expected,
                       "Unconverted \(kind.rawValue) has its actual semantic role")
            capture.setConvertedToTask(true)
            try expect(ProjectCardRole(item: .capture(capture)) == .task,
                       "Task status takes precedence over original \(kind.rawValue) content type")
            try expect(capture.kind == kind, "Role classification never mutates immutable capture kind")
        }
        for origin in CaptureOrigin.allCases {
            let receipt = CaptureReceiptContext(origin: origin, automaticActionID: origin.isAutomatic ? UUID() : nil,
                                                sourceApplicationName: nil, sourceApplicationBundleIdentifier: nil)
            let capture = Capture(kind: .text, originalText: "Fictional copied words", title: "Fictional text", receipt: receipt)
            try expect(ProjectCardRole(item: .capture(capture)) == .capture,
                       "\(origin.rawValue) text is not falsely inferred to be an editable project note")
        }
        let note = WorkspaceScratchpad(text: "Launch notes\nKeep the introduction friendly.\nUse the latest artwork.",
                                       projectName: "Fictional launch", updatedAt: Date(timeIntervalSince1970: 1_791_000_000))
        try expect(ProjectCardRole(item: .note(note)) == .note, "The explicit editable project scratchpad is a note")
        try expect([ProjectCardRole.task.title, ProjectCardRole.note.title, ProjectCardRole.capture.title] == ["Task", "Note", "Capture"],
                   "User-facing role labels remain short and distinct")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinProjectCardQA-\(UUID().uuidString)")
        let suite = "DaBinProjectCardQA.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Project card QA must not read the clipboard") }, sourceApplicationProvider: { nil })
        var openedFolders: [URL] = []
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ProjectCardNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Project card QA must not write the clipboard") }),
            folderOpener: { openedFolders.append($0); return true })
        defer { previews.shutdown(); auto.shutdown(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        let task = try store.createTask(text: "Review the launch artwork", planning: TaskPlanning(priority: .high, checklist: [
            TaskChecklistItem(text: "Check the final colors", isCompleted: true),
            TaskChecklistItem(text: "Approve the cover")]), projectName: note.projectName)
        let text = try store.capture(text: "A useful captured paragraph stays a capture, even when it is text.", projectName: note.projectName)[0]
        try store.renameCaption(text, to: "Feedback from the print shop")
        let automatic = try store.capture(text: "Fictional automatically copied research. Keep this source text intact.",
            receipt: .automatic(.automaticClipboard), projectName: note.projectName)[0]
        let png = try syntheticPNG()
        let imageTask = try await store.importData(png, filename: "Fictional artwork to review.png", projectName: note.projectName)
        let imageCapture = try await store.importData(png, filename: "Fictional saved reference.png", projectName: note.projectName)
        for image in [imageTask, imageCapture] {
            guard let thumbnail = await PreviewService.writeThumbnail(png, root: root, id: image.id) else {
                throw failure("Could not save the fictional local thumbnail")
            }
            image.thumbnailRelativePath = thumbnail; image.previewState = "ready"
            try store.save(captures: [image])
        }
        guard let originalURL = store.managedURL(for: imageTask) else { throw failure("Synthetic image has no managed original") }
        let originalBytes = try Data(contentsOf: originalURL)
        let imageItem = ProjectWorkspaceItem.capture(imageTask)
        let actions = ProjectCardActions()
        let output = ProcessInfo.processInfo.environment["DABIN_PROJECT_WORKSPACE_CARD_QA_OUTPUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build/qa/project-workspace-card/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["DABIN_PROJECT_CARD_READABILITY_ONLY"] == "1" {
            try await checkLobbyReadability(state: state, output: output)
            return
        }
        try await checkCompactFileActions(state: state, png: png, output: output)
        try await checkLobbyReadability(state: state, output: output)
        try await checkAIFileCards(state: state, png: png)

        try await withFixture(state: state, items: [imageItem], compact: false, dark: false, actions: actions) { view in
            try await checkRoles([imageItem], in: view, compact: false)
            try await checkImagePreview(imageItem, in: view)
            let select = try await find("project-select-" + imageItem.id, in: view)
            try expect(select.press(), "Independent card selection activates")
            try await settle(view)
            let selected = try await find("project-select-" + imageItem.id, in: view)
            try expect(selected.valueText == "Selected" && actions.selected == 1 && actions.opened == 0 && actions.detailed == 0,
                       "Selection does not open the original, navigate to details, or convert the capture")
            try expect(!imageTask.isTask, "Selecting a capture does not make it a task")
            try store.convertToTask(imageTask)
            try await settle(view)
            try await checkRoles([imageItem], in: view, compact: false)
            try await checkImagePreview(imageItem, in: view)
            try expect(imageTask.kind == .image && imageTask.isTask, "Live task conversion preserves the image's original kind")
            let complete = try await find("project-task-toggle-" + imageItem.id, in: view)
            try expect(complete.press(), "Task completion uses the real AppState action")
            try await settle(view)
            try expect(imageTask.isCompleted, "The injected isolated store persists task completion")
            try await checkRoles([imageItem], in: view, compact: false)
            try saveFixture(view, name: "completed-image-task-light", output: output)
            let reopen = try await find("project-task-toggle-" + imageItem.id, in: view)
            try expect(reopen.press(), "Completed image task can be reopened")
            try await settle(view)
            try expect(!imageTask.isCompleted, "Reopening restores the task's To do state")
            try await checkRoles([imageItem], in: view, compact: false)
            let preview = try await find("project-preview-" + imageItem.id, in: view)
            try expect(preview.press(), "Image-task preview retains its independent content-opening action")
            try expect(actions.opened == 1 && actions.selected == 1 && actions.detailed == 0,
                       "Opening the preview does not toggle selection or completion")
        }

        #if DABIN_BUBBLE_QA
        let noteActions = ProjectCardActions()
        let noteItem = ProjectWorkspaceItem.note(note)
        try await withFixture(state: state, items: [noteItem], compact: true, dark: false, actions: noteActions) { view in
            let more = try await find("project-more-" + noteItem.id, in: view)
            try expect(more.press(), "The compact project note opens its actions")
            _ = try await find("bubble-action-menu", in: view)
            guard let edit = nodes(view).first(where: { $0.role == "AXButton" && $0.label == "Edit project notes" }) else {
                throw failure("The in-board menu must expose the project note editor action")
            }
            try expect(edit.press(), "The in-board edit action accepts native activation")
            try await settle(view)
            try expect(noteActions.detailed == 1 && noteActions.opened == 0 && noteActions.selected == 0
                && !nodes(view).contains(where: { $0.identifier == "bubble-action-menu" }),
                "Editing closes the menu and calls the note editor once (detail \(noteActions.detailed), open \(noteActions.opened), selected \(noteActions.selected), menu \(nodes(view).filter { $0.identifier == "bubble-action-menu" }.count))")
        }
        #endif

        let previewActions = ProjectCardActions()
        let previewAvailability = ProjectCardAvailability()
        try await withFixture(state: state, items: [imageItem], compact: false, dark: false,
                              actions: previewActions, availability: previewAvailability) { view in
            let previewID = "project-preview-" + imageItem.id
            let preview = try await find(previewID, in: view)
            try expect(preview.role == "AXButton" && preview.press(),
                "The containing project preview exposes a real default button action")
            try await settle(view)
            try expect(previewActions.opened == 1 && previewActions.selected == 0 && previewActions.detailed == 0,
                "An accessible project preview opens exactly once without selection or inspector callbacks")
            previewAvailability.isEnabled = false
            try await settle(view)
            let disabled = try await find(previewID, in: view)
            _ = disabled.press()
            try await settle(view)
            try expect(previewActions.opened == 1 && previewActions.selected == 0 && previewActions.detailed == 0,
                "The actual disabled SwiftUI environment blocks project preview accessibility activation")
            previewAvailability.isEnabled = true
            try await settle(view)
            let reenabled = try await find(previewID, in: view)
            try expect(reenabled.press(), "The same project preview becomes actionable again after re-enabling")
            try await settle(view)
            try expect(previewActions.opened == 2 && previewActions.selected == 0 && previewActions.detailed == 0,
                "The re-enabled project preview opens once and keeps its independent action ownership")
        }

        let items: [ProjectWorkspaceItem] = [.capture(task), .note(note), .capture(text),
                                             imageItem, .capture(imageCapture), .capture(automatic)]
        for dark in [false, true] {
            for compact in [false, true] {
                try await withFixture(state: state, items: items, compact: compact, dark: dark, actions: actions) { view in
                    try await checkRoles(items, in: view, compact: compact)
                    try await checkImagePreview(imageItem, in: view)
                    try await checkImagePreview(.capture(imageCapture), in: view)
                    try saveFixture(view, name: "project-types-\(compact ? "compact-320" : "grid")-\(dark ? "dark" : "light")", output: output)
                }
            }
        }
        let pdfBytes = try syntheticPDF()
        let pdfCapture = try await store.importData(pdfBytes, filename: "Fictional page with a deliberately long secondary filename.pdf",
                                                   projectName: note.projectName)
        let pdfItem = ProjectWorkspaceItem.capture(pdfCapture)
        try expect(pdfCapture.kind == .pdf && pdfCapture.thumbnailRelativePath == nil,
                   "PDF card fixtures exercise the real local original without a prebuilt thumbnail")
        for compact in [false, true] { for dark in [false, true] {
            let width: CGFloat = compact ? 260 : 480
            try await withFixture(state: state, items: [pdfItem], compact: compact, dark: dark,
                                  actions: ProjectCardActions(), width: width) { view in
                try await checkRoles([pdfItem], in: view, compact: compact)
                try await checkPDFPreview(pdfItem, in: view)
                try saveFixture(view, name: "project-real-pdf-\(Int(width))-\(compact ? "compact" : "standard")-\(dark ? "dark" : "light")", output: output)
            }
        } }
        guard let pdfURL = store.managedURL(for: pdfCapture) else { throw failure("Fictional PDF original disappeared") }
        try expect(try Data(contentsOf: pdfURL) == pdfBytes && PDFDocument(data: pdfBytes)?.pageCount == 1,
                   "Rendering every PDF card preserves the complete valid saved original")
        let shortTask = try store.createTask(text: "Send the estimate", planning: TaskPlanning(priority: .medium), projectName: note.projectName)
        let longTask = try store.createTask(text: "Review the complete launch presentation and confirm the final artwork with the client before sending",
            planning: TaskPlanning(priority: .low, checklist: [
                TaskChecklistItem(text: "Review the opening slides"),
                TaskChecklistItem(text: "Confirm the client's changes")]), projectName: note.projectName)
        let denseTasks: [ProjectWorkspaceItem] = [.capture(shortTask), .capture(task), .capture(longTask)]
        let denseActions = ProjectCardActions()
        for dark in [false, true] {
            try await withFixture(state: state, items: denseTasks, compact: false, dark: dark, actions: denseActions) { view in
                try await checkRoles(denseTasks, in: view, compact: false)
                let short = try await find("project-task-content-" + denseTasks[0].id, in: view)
                let checklist = try await find("project-task-content-" + denseTasks[1].id, in: view)
                let long = try await find("project-task-content-" + denseTasks[2].id, in: view)
                try expect(short.frame.height < 175 && short.frame.height >= (bubble ? 60 : 100),
                           "A short project task uses less than 175 points while preserving independent controls")
                let shortBody = try await openTarget(denseTasks[0], in: view)
                let checklistBody = try await find("project-details-" + denseTasks[1].id, in: view)
                // The empty body keeps a 32-point open/drag target. A two-line
                // checklist needs only the additional height beyond that target.
                try expect(checklistBody.frame.height > shortBody.frame.height && checklist.frame.contains(checklistBody.frame),
                           "Both checklist lines fit inside the naturally sized card body")
                let shortHeading = try await heading(shortTask, in: view)
                let longHeading = try await heading(longTask, in: view)
                let shortLines = try renderedTitleLines(shortHeading, in: view, dark: dark)
                let longLines = try renderedTitleLines(longHeading, in: view, dark: dark)
                try expect(shortLines == 1 && longLines == 2 && long.frame.contains(longHeading.frame),
                           "Project task titles render one short line and two long lines inside the card; found \(shortLines) and \(longLines)")
                try expect(long.frame.height < 270, "Long-title task stays denser than the previous fixed 284-point tile")
                let select = try await find("project-select-" + denseTasks[0].id, in: view)
                let details = shortBody
                let toggle = try await find("project-task-toggle-" + denseTasks[0].id, in: view)
                try expect(!details.frame.intersects(select.frame) && !details.frame.intersects(toggle.frame),
                           "Task text has its own open/drag surface without covering selection or completion")
                try expect(!nodes(view).contains { $0.identifier == "project-preview-" + denseTasks[0].id },
                           "A short text task has no redundant icon or empty media tile")
                try saveFixture(view, name: "project-tasks-content-height-\(dark ? "dark" : "light")", output: output)
                if !dark {
                    try expect(details.press(), "Task content remains actionable")
                    try await settle(view)
                    try expect(denseActions.opened == 1 && denseActions.detailed == 0 && denseActions.selected == 0,
                               "Ordinary task text opens the same in-app content path as media")
                }
            }
        }
        let compactActions = ProjectCardActions()
        try await withFixture(state: state, items: [.capture(shortTask)], compact: true, dark: false, actions: compactActions) { view in
            let item = ProjectWorkspaceItem.capture(shortTask)
            try saveFixture(view, name: "project-task-compact-medium-light", output: output)
            try await checkRoles([item], in: view, compact: true)
            let details = try await openTarget(item, in: view)
            let select = try await find("project-select-" + item.id, in: view)
            try expect(!details.frame.intersects(select.frame)
                && !nodes(view).contains { $0.identifier == "project-preview-" + item.id },
                       "Compact task content is readable text with independent selection, not an icon")
            try expect(details.press(), "Compact task text opens its content")
            try await settle(view)
            try expect(compactActions.opened == 1 && compactActions.detailed == 0 && compactActions.selected == 0,
                       "Compact ordinary opening does not invoke selection or inspector-only routing")
        }
        let responsiveTask = try store.createTask(text: "Review the full fictional presentation and approve the final artwork for the client",
            planning: TaskPlanning(priority: .high), projectName: "A long fictional client project name for narrow cards")
        let responsiveItem = ProjectWorkspaceItem.capture(responsiveTask)
        let responsivePlan = responsiveTask.taskPlanning
        for width in [CGFloat(260), 320] {
            for compact in [false, true] {
                try await withFixture(state: state, items: [responsiveItem], compact: compact, dark: width == 260,
                                      actions: ProjectCardActions(), width: width, factor: 2) { view in
                    let fixtureName = "project-responsive-\(Int(width))-zoom200-\(compact ? "compact" : "grid")"
                    // Keep the native evidence even if a subsequent AX/geometry
                    // assertion fails. Content groups may expose the union of
                    // readable children rather than decorative outer padding.
                    try saveFixture(view, name: fixtureName, output: output)
                    try await checkRoles([responsiveItem], in: view, compact: compact)
                    let inner = try await find("project-task-content-" + responsiveItem.id, in: view)
                    let outer = nodes(view).first {
                        $0.identifier == "project-card-" + responsiveItem.id
                            && $0.frame.width > 0 && $0.frame.height > 0
                    }
                    guard let window = view.window else { throw failure("Responsive card needs its own fixture window") }
                    let viewport = window.convertToScreen(view.convert(view.bounds, to: nil))
                    let measured = outer?.frame ?? inner.frame
                    print("RESPONSIVE_CARD: \(fixtureName), requestedWidth=\(width), inner=\(inner.frame), outer=\(outer?.frame ?? .zero), viewport=\(viewport)")
                    func rectValues(_ rect: NSRect) -> [Double] {
                        [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
                    }
                    try JSONSerialization.data(withJSONObject: [
                        "requestedWidthPoints": width, "zoomFactor": 2,
                        "innerAXFrame": rectValues(inner.frame),
                        "outerAXFrame": outer.map { rectValues($0.frame) } ?? [],
                        "fixtureViewport": rectValues(viewport),
                        "heightCapPoints": 420,
                        "measurement": outer == nil ? "Inner accessible content union" : "Outer accessible card"
                    ], options: [.prettyPrinted, .sortedKeys])
                        .write(to: output.appendingPathComponent(fixtureName + "-geometry.json"), options: .atomic)
                    try expect(inner.frame.width >= 32 && inner.frame.width <= width + 1
                        && viewport.insetBy(dx: -1, dy: -1).contains(inner.frame),
                               "Responsive inner AX content is positive and contained within the requested card/viewport: \(inner.frame)")
                    try expect(measured.width >= 32 && measured.width <= width + 1
                        && measured.height < 420 && viewport.insetBy(dx: -1, dy: -1).contains(measured),
                               "Readable multiline task content and its independent footer fit the 200% narrow viewport: \(measured)")
                }
            }
        }
        try expect(responsiveTask.taskPlanning == responsivePlan && !responsiveTask.isCompleted,
                   "Responsive card layout does not mutate planning, priority or completion")
        try expect(try Data(contentsOf: originalURL) == originalBytes && originalBytes == png,
                   "Classification, rendering, conversion and completion preserve every original image byte")
        try expect(text.kind == .text && !text.isTask && automatic.kind == .text && !automatic.isTask,
                   "Presentation does not convert either manual or automatic captured text")
        try expect(actions.opened == 1 && actions.selected == 1 && actions.detailed == 0,
                   "Passive light/dark and compact rendering invokes no capture actions")
        // Keep one native card alive while membership changes. Observation
        // belongs to the enclosing browser in production; the isolated fixture
        // observes AppState so it receives those same committed store changes.
        let attachmentTask = try store.createTask(text: "Review changing synthetic attachments")
        let attachmentItem = ProjectWorkspaceItem.capture(attachmentTask)
        let attachmentActions = ProjectCardActions()
        state.openLibrary()
        try await withFixture(state: state, items: [attachmentItem], compact: false, dark: false,
                              actions: attachmentActions) { view in
            let previewID = "project-preview-" + attachmentItem.id
            let empty = try await openTarget(attachmentItem, in: view)
            try expect(empty.press() && attachmentActions.opened == 1,
                       "An initially unattached task opens its own readable content")
            let base = Date(timeIntervalSince1970: 1_800_000_000)
            let first = try await store.importData(png, filename: "first-live-child.png", at: base,
                parentTask: attachmentTask)
            let second = try await store.importData(png, filename: "second-live-child.png", at: base.addingTimeInterval(1),
                parentTask: attachmentTask)
            try await settle(view)
            try await checkImagePreview(attachmentItem, in: view)
            let menu = try await find("card-attachments-" + attachmentTask.id.uuidString, in: view)
            do {
                try expect(menu.label.contains("2 files"), "All attachments remain available through the compact count menu")
            } catch {
                let attachments = store.attachments(for: attachmentTask).map { $0.id.uuidString }
                let matching = nodes(view).filter { $0.identifier == "card-attachments-" + attachmentTask.id.uuidString }
                    .map { "\(type(of: $0.object)): role=\($0.role), label=\($0.label), value=\($0.valueText), frame=\(NSStringFromRect($0.frame))" }
                let failure = error as NSError
                throw NSError(domain: failure.domain, code: failure.code,
                    userInfo: [NSLocalizedDescriptionKey: "\(failure.localizedDescription); storeAttachmentIDs=\(attachments); selectedNode=\(type(of: menu.object)), label=\(menu.label), role=\(menu.role), frame=\(NSStringFromRect(menu.frame)); matchingNodes=\(matching)"])
            }
            let firstPreview = try await find(previewID, in: view)
            try expect(firstPreview.press() && attachmentActions.opened == 2,
                       "The primary attachment preview opens the parent task content page")
            let retainedPreview = try await find(previewID, in: view)
            try store.moveToTrash(first)
            try expect(retainedPreview.press() && attachmentActions.opened == 3,
                       "A retained preview continues opening the parent when membership changes")
            try await settle(view)
            try expect(CaptureCardPreviewPolicy.primaryCapture(store: store, capture: attachmentTask) === second,
                       "Removing the primary child reveals the surviving attachment without changing original bytes")
            try store.moveToTrash(second)
            try await settle(view)
            try expect(!nodes(view).contains { $0.identifier == "card-attachments-" + attachmentTask.id.uuidString },
                       "Removing every attachment removes its count menu")
            let trashed = store.trashedCaptures.first { $0.id == first.id }!
            try store.restoreFromTrash(trashed)
            let restored = store.captures.first { $0.id == first.id }!
            try await settle(view)
            try expect(CaptureCardPreviewPolicy.primaryCapture(store: store, capture: attachmentTask) === restored && restored !== first,
                       "A restored attachment preview resolves the new current capture instance")
            try store.convertToTask(restored)
            try await settle(view)
            try expect(!nodes(view).contains { $0.identifier == previewID },
                       "Promoting the last child returns the parent to real text content")
            try expect(attachmentActions.selected == 0 && attachmentActions.detailed == 0,
                       "Attachment changes and content opening leave selection and inspector callbacks untouched")
        }
        let formatted = NSMutableAttributedString(string: "Formatted project note\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor.systemRed])
        formatted.append(try RichNoteDocument.imageAttachment(data: png))
        let richNote = WorkspaceScratchpad(text: formatted.string, projectName: "Fictional rich note",
            updatedAt: Date(timeIntervalSince1970: 1_791_000_000), richTextRTFD: try RichNoteDocument.encode(formatted))
        let richItem = ProjectWorkspaceItem.note(richNote)
        for compact in [false, true] {
            let richActions = ProjectCardActions()
            try await withFixture(state: state, items: [richItem], compact: compact, dark: false,
                                  actions: richActions) { view in
                try await checkRoles([richItem], in: view, compact: compact)
                let previews = nodes(view).compactMap { $0.object as? NSTextView }
                    .filter { $0.string == richNote.text }
                guard let preview = previews.first, let storage = preview.textStorage else {
                    throw failure("Rich note cards must render their native formatted document")
                }
                try expect(!preview.isEditable && !preview.isSelectable,
                           "The card preview stays read-only; its existing button owns opening and drag")
                let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                try expect(font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
                           "Rich note cards preserve text formatting instead of showing only plain extracted text")
                let ink = (storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
                let red = NSColor.systemRed.usingColorSpace(.sRGB)!
                try expect(ink.map { abs($0.redComponent - red.redComponent) < 0.05
                    && abs($0.greenComponent - red.greenComponent) < 0.05
                    && abs($0.blueComponent - red.blueComponent) < 0.05 } == true,
                    "Rich note previews preserve explicit user ink colors")
                var attachments: [NSTextAttachment] = []
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                    if let attachment = value as? NSTextAttachment { attachments.append(attachment) }
                }
                try expect(attachments.count == 1, "Rich note cards show their embedded image")
                try expect(attachments.allSatisfy { ($0.attachmentCell?.cellSize().width ?? $0.bounds.width) <= 220 },
                           "Actual reloaded attachment cells fit the preview width, even when RTFD omits bounds")
                guard let layout = preview.layoutManager, let container = preview.textContainer else {
                    throw failure("The native rich preview must have a laid-out text container")
                }
                layout.ensureLayout(for: container)
                let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: "Formatted project note".utf16.count),
                                              actualCharacterRange: nil)
                let firstLine = layout.boundingRect(forGlyphRange: glyphs, in: container)
                    .offsetBy(dx: preview.textContainerOrigin.x, dy: preview.textContainerOrigin.y)
                try expect(firstLine.width > 40 && firstLine.height > 10
                    && preview.visibleRect.insetBy(dx: -1, dy: -1).contains(firstLine),
                    "The actual first-line glyphs remain visible at the top of the bounded preview")
                let visiblePreview = view.convert(preview.visibleRect, from: preview)
                let pixels = try bitmap(view, rect: visiblePreview)
                var redPixels = 0, cyanPixels = 0
                for y in 0..<pixels.pixelsHigh { for x in 0..<pixels.pixelsWide {
                    guard let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.7 && color.greenComponent < 0.4 && color.blueComponent < 0.5 { redPixels += 1 }
                    if color.redComponent < 0.3 && color.greenComponent > 0.55 && color.blueComponent > 0.6 { cyanPixels += 1 }
                } }
                try expect(redPixels > 20 && cyanPixels > 20,
                           "Rendered preview pixels show both the first red text and embedded cyan image, rather than clipped image alone")
                let open = try await find("project-details-" + richItem.id, in: view)
                try expect(open.press(), "The rich preview opens through the original card action")
                try await settle(view)
                try expect(richActions.opened == 1 && richActions.selected == 0 && richActions.detailed == 0,
                           "Opening a rich preview does not select or route to a different action")
                try expect(RichNoteDocument.decode(richNote.richTextRTFD, fallback: richNote.text).string == formatted.string,
                           "Rendering a note leaves its saved content intact")
                try saveFixture(view, name: "rich-note-\(compact ? "compact" : "grid")", output: output)
            }
        }
        print("PASS: \(checks) project card checks; Task/Note/Capture semantics, real live task updates, rich note previews, light/dark/grid/320-point compact fixtures, original previews and independent selection; no personal archive, clipboard, network, or external opening.")
    }
}
