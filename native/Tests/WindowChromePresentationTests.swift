import AppKit
import ApplicationServices
import Combine
import Foundation
import QuartzCore
import SwiftUI

@MainActor private final class ChromeFixtureWindow: NSWindow {
    var fixtureScale: CGFloat = 2
    override var backingScaleFactor: CGFloat { fixtureScale }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
@MainActor private final class ChromeFixtureReminders: ReminderNotificationClient {
    var writes = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { writes += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { writes += 1 }
    func removePending(_ identifiers: [String]) { writes += identifiers.count }
    func removeDelivered(_ identifiers: [String]) { writes += identifiers.count }
}

/// The standard fixture uses offscreen own-window input. The optional routing
/// fixture posts marked wheel events only over its checked pair of test windows.
private final class ChromeFixtureMagnify: NSEvent {
    weak var panel: NSWindow?
    let location: CGPoint
    init(window: NSWindow, location: CGPoint) { panel = window; self.location = location; super.init() }
    required init?(coder: NSCoder) { fatalError("Unused fixture decoder") }
    override var type: NSEvent.EventType { .magnify }
    override var window: NSWindow? { panel }
    override var windowNumber: Int { panel?.windowNumber ?? 0 }
    override var locationInWindow: CGPoint { location }
    override var phase: NSEvent.Phase { [] }
    override var momentumPhase: NSEvent.Phase { [] }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var magnification: CGFloat { 0.12 }
}


@main @MainActor private final class WindowChromePresentationTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private static var evidence: [[String: Any]] = []
    private var result: Int32 = 1
    static func main() {
        let app = NSApplication.shared, delegate = WindowChromePresentationTests()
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
            catch { result = 1; fputs("Window chrome QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: WindowChromePresentationTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func failure(_ text: String) -> NSError {
        NSError(domain: "WindowChromePresentationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
    private static func expect(_ value: @autoclosure () -> Bool, _ text: String) throws {
        checks += 1
        guard value() else { throw failure(text) }
    }
    private static func settle(_ view: NSView) async {
        for _ in 0..<4 { view.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(35)) }
        view.displayIfNeeded(); CATransaction.flush()
    }
    private static var handles: [BoardResizeGeometry.Edge] {
        [.left, .right, .bottom, .top, [.left, .top], [.right, .top], [.left, .bottom], [.right, .bottom]]
    }
    private static func point(_ edge: BoardResizeGeometry.Edge, in rect: CGRect) -> CGPoint {
        CGPoint(x: edge.contains(.left) ? rect.minX : edge.contains(.right) ? rect.maxX : rect.midX,
                y: edge.contains(.bottom) ? rect.minY : edge.contains(.top) ? rect.maxY : rect.midY)
    }
    private static func inward(_ edge: BoardResizeGeometry.Edge, distance: CGFloat) -> CGPoint {
        CGPoint(x: edge.contains(.left) ? distance : edge.contains(.right) ? -distance : 0,
                y: edge.contains(.bottom) ? distance : edge.contains(.top) ? -distance : 0)
    }
    private static func geometryChecks() throws {
        try expect(BoardResizeGeometry.innerGrabWidth == 6 && BoardResizeGeometry.cornerReach == 12,
                   "Visible edge padding has a six-point grip and corners retain twelve-point padding reach")
        for bounds in [CGRect(x: 0, y: 0, width: 400, height: 550), CGRect(x: -37, y: 54, width: 1220, height: 850)] {
            let content = RobotAppFrameView.contentRect(in: bounds)
            let flip = CGAffineTransform(translationX: 0, y: content.midY * 2).scaledBy(x: 1, y: -1)
            let paintedEdge = BoardWindowContour(bubble: true).path(in: content)
            try expect(pathMatches(BoardWindowChrome.revealPath(in: content, bubble: true), paintedEdge.applying(flip).cgPath)
                       && !pathMatches(paintedEdge.cgPath, BoardWindowChrome.shape.path(in: content).cgPath),
                       "The asymmetrical Bubble shoulders line up with the native reveal at compact and expanded sizes")
            let regions = BoardResizeGeometry.edgeRegions(in: bounds) + BoardResizeGeometry.cornerRegions(in: bounds)
            try expect(regions.count == 9 && regions.allSatisfy { !$0.rect.isEmpty && bounds.contains($0.rect) },
                       "Five edge bands and four corner grips stay inside offset native bounds")
            for edge in handles {
                let visiblePoint = point(edge, in: content), shallow = inward(edge, distance: 5.5)
                let inside = CGPoint(x: visiblePoint.x + shallow.x, y: visiblePoint.y + shallow.y)
                let outer = CGPoint(x: visiblePoint.x - shallow.x, y: visiblePoint.y - shallow.y)
                for candidate in [visiblePoint, inside, outer] {
                    try expect(BoardResizeGeometry.interactionEdge(at: candidate, in: bounds) == edge,
                               "Visible handle \(edge.rawValue) accepts exact, shallow-inner and shallow-outer hits: \(candidate)")
                    try expect(regions.contains { $0.edge == edge && $0.rect.contains(candidate) },
                               "Hit-tested handle is represented by the same native cursor-region geometry")
                }
                if edge.rawValue.nonzeroBitCount == 2 {
                    let deeper = inward(edge, distance: 11)
                    try expect(BoardResizeGeometry.interactionEdge(at: CGPoint(x: visiblePoint.x + deeper.x, y: visiblePoint.y + deeper.y), in: bounds) == edge,
                               "Rounded corner \(edge.rawValue) remains grabbable eleven points inside without covering header controls")
                    let physical = point(edge, in: bounds.insetBy(dx: 0.5, dy: 0.5))
                    try expect(BoardResizeGeometry.interactionEdge(at: physical, in: bounds) == edge,
                               "Physical outer corner \(edge.rawValue) keeps both resize axes")
                }
            }
            for candidate in [CGPoint(x: content.minX + 7, y: content.midY), CGPoint(x: content.maxX - 7, y: content.midY),
                              CGPoint(x: content.midX, y: content.minY + 7), CGPoint(x: content.midX, y: content.maxY - 7)] {
                try expect(BoardResizeGeometry.interactionEdge(at: candidate, in: bounds).isEmpty,
                           "Controls beyond the shallow grip padding keep their ordinary hit area")
            }
            let drag = BoardResizeGeometry.dragRegion(in: bounds)
            try expect(!drag.isEmpty && BoardResizeGeometry.interactionEdge(at: CGPoint(x: drag.midX, y: drag.midY), in: bounds).isEmpty,
                       "Chrome movement has an independent nonoverlapping drag band")
            for candidate in [CGPoint(x: bounds.minX - 0.1, y: bounds.midY), CGPoint(x: bounds.maxX + 0.1, y: bounds.midY),
                              CGPoint(x: CGFloat.nan, y: bounds.midY), CGPoint(x: bounds.midX, y: CGFloat.infinity)] {
                try expect(BoardResizeGeometry.interactionEdge(at: candidate, in: bounds).isEmpty,
                           "Resize rejects out-of-window and nonfinite points")
            }
        }
        for bounds in [CGRect.zero, CGRect(x: 3, y: -8, width: 10, height: 10)] {
            try expect(BoardResizeGeometry.edgeRegions(in: bounds).isEmpty && BoardResizeGeometry.cornerRegions(in: bounds).isEmpty,
                       "Invalid/tiny surfaces do not install phantom cursor or resize regions")
        }
    }
    private static func event(_ type: NSEvent.EventType, screen: CGPoint, window: NSWindow, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
            timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
    }
    private static func screenPoint(_ local: CGPoint, view: NSView, window: NSWindow) -> CGPoint {
        window.convertPoint(toScreen: view.convert(local, to: nil))
    }
    private static func interactionChecks() async throws {
        guard let display = NSScreen.screens.first(where: {
            $0.visibleFrame.width >= 520 && $0.visibleFrame.height >= 650
        }) else { throw failure("A display large enough for the supported compact board is required") }
        let visible = display.visibleFrame
        let compact = CGRect(x: floor(visible.midX - 200), y: floor(visible.midY - 275), width: 400, height: 550)
        let content = NSView(frame: .zero)
        let button = NSButton(title: "Fictional content control", target: nil, action: nil)
        content.addSubview(button)
        let frame = RobotAppFrameView(contentView: content)
        let window = ChromeFixtureWindow(contentRect: compact, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isOpaque = false; window.backgroundColor = .clear
        window.contentView = frame; frame.autoresizingMask = [.width, .height]
        window.orderFront(nil); frame.setVisible(true)
        defer { frame.cancelWindowInteraction(); window.orderOut(nil); window.contentView = nil; window.close() }
        var starts = 0, ends = 0, changes = 0, dragEnds = 0, toggles = 0
        frame.onResizeStarted = { starts += 1 }
        frame.onResize = { rect in changes += 1; window.setFrame(rect, display: true) }
        frame.onResizeEnded = { ends += 1 }
        frame.onDragStarted = { _ in }
        frame.onDragEnded = { _ in dragEnds += 1 }
        frame.onToggleExpanded = { toggles += 1 }
        await settle(frame)
        try expect(!window.isKeyWindow && !window.canBecomeKey && window.screen != nil,
                   "Direct-event fixture has a measured display but cannot steal keyboard focus")
        for (name, original) in [("compact", compact), ("expanded-safe-area", visible)] {
            for edge in handles {
                window.setFrame(original, display: true); frame.layoutSubtreeIfNeeded()
                let contentRect = RobotAppFrameView.contentRect(in: frame.bounds)
                let local = point(edge, in: contentRect), start = screenPoint(local, view: frame, window: window)
                let delta = inward(edge, distance: name == "compact" ? -24 : 24)
                let end = CGPoint(x: start.x + delta.x, y: start.y + delta.y)
                let expected = BoardResizeGeometry.resized(original, edge: edge, delta: delta, visible: visible)
                let hit = frame.superview.map { frame.convert(local, to: $0) } ?? local
                try expect(frame.hitTest(hit) === frame, "\(name) visible handle \(edge.rawValue) routes native hit testing to resize")
                let shallow = inward(edge, distance: 5.5)
                var probes = [CGPoint(x: local.x + shallow.x, y: local.y + shallow.y),
                              CGPoint(x: local.x - shallow.x, y: local.y - shallow.y)]
                if edge.rawValue.nonzeroBitCount == 2 {
                    probes.append(point(edge, in: frame.bounds.insetBy(dx: 0.5, dy: 0.5)))
                }
                for probe in probes {
                    let hit = frame.superview.map { frame.convert(probe, to: $0) } ?? probe
                    try expect(frame.hitTest(hit) === frame, "\(name) shallow/physical grip \(edge.rawValue) is an actual native hit target: \(probe)")
                }
                let initialStarts = starts, initialEnds = ends, initialChanges = changes
                frame.mouseDown(with: event(.leftMouseDown, screen: start, window: window))
                frame.mouseDragged(with: event(.leftMouseDragged, screen: end, window: window))
                try expect(window.frame == expected && window.frame != original && changes == initialChanges + 1,
                           "\(name) handle \(edge.rawValue) actually resizes: actual=\(window.frame), expected=\(expected)")
                try expect((!edge.contains(.left) || window.frame.maxX == original.maxX)
                    && (!edge.contains(.right) || window.frame.minX == original.minX)
                    && (!edge.contains(.top) || window.frame.minY == original.minY)
                    && (!edge.contains(.bottom) || window.frame.maxY == original.maxY),
                    "\(name) handle \(edge.rawValue) retains every opposite anchor")
                frame.mouseUp(with: event(.leftMouseUp, screen: end, window: window))
                try expect(starts == initialStarts + 1 && ends == initialEnds + 1, "Native resize begins and releases exactly once")
                frame.mouseDragged(with: event(.leftMouseDragged, screen: CGPoint(x: end.x + 80, y: end.y + 80), window: window))
                try expect(window.frame == expected, "Released handle ignores stale drag events")
            }
        }
        window.setFrame(compact, display: true); frame.layoutSubtreeIfNeeded()
        button.frame = CGRect(x: 14, y: content.bounds.height - 50, width: 140, height: 28)
        let controlPoint = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: frame)
        let controlHit = frame.superview.map { frame.convert(controlPoint, to: $0) } ?? controlPoint
        try expect(frame.hitTest(controlHit) === button, "Enlarged edge/corner grips leave padded content controls clickable")
        let close = NSButton(title: "Fictional close", target: nil, action: nil)
        close.frame = CGRect(x: content.bounds.width - 40, y: content.bounds.height - 34, width: 28, height: 28)
        let project = NSButton(title: "Fictional project", target: nil, action: nil)
        project.frame = CGRect(x: 12, y: content.bounds.height - 38, width: 124, height: 32)
        content.addSubview(close); content.addSubview(project)
        for (control, probe) in [(close, CGPoint(x: close.bounds.maxX - 1, y: close.bounds.maxY - 1)),
                                 (project, CGPoint(x: project.bounds.minX + 1, y: project.bounds.maxY - 1))] {
            let local = control.convert(probe, to: frame)
            let hit = frame.superview.map { frame.convert(local, to: $0) } ?? local
            try expect(BoardResizeGeometry.interactionEdge(at: local, in: frame.bounds).isEmpty
                && frame.hitTest(hit) === control,
                "Header control's outward top corner retains its complete padded click area: \(control.title), \(local)")
        }
        let band = BoardResizeGeometry.dragRegion(in: frame.bounds), local = CGPoint(x: band.midX, y: band.midY)
        let start = screenPoint(local, view: frame, window: window), end = CGPoint(x: start.x + 18, y: start.y - 14)
        frame.mouseDown(with: event(.leftMouseDown, screen: start, window: window))
        frame.mouseDragged(with: event(.leftMouseDragged, screen: end, window: window))
        frame.mouseUp(with: event(.leftMouseUp, screen: end, window: window))
        try expect(window.frame == compact.offsetBy(dx: 18, dy: -14) && dragEnds == 1,
                   "Reserved robot chrome still moves the window and releases normally")
        let moved = window.frame
        frame.mouseDown(with: event(.leftMouseDown, screen: screenPoint(local, view: frame, window: window), window: window, clicks: 2))
        try expect(toggles == 1 && window.frame == moved, "Chrome double-click still dispatches expansion once without beginning a move")
        frame.onResize = nil; frame.onDragStarted = nil
        let decorative = CGPoint(x: frame.bounds.midX, y: frame.bounds.maxY - 1)
        let decorativeHit = frame.superview.map { frame.convert(decorative, to: $0) } ?? decorative
        try expect(frame.hitTest(decorativeHit) == nil,
                   "Unconfigured decorative robot chrome remains click-through")
    }

    private static func layers(_ layer: CALayer?) -> [CALayer] {
        guard let layer else { return [] }
        return [layer] + (layer.sublayers ?? []).flatMap { layers($0) } + layers(layer.mask)
    }
    private static func named(_ name: String, in layer: CALayer?) throws -> CALayer {
        guard let result = layers(layer).first(where: { $0.name == name }) else { throw failure("Missing actual chrome layer \(name)") }
        return result
    }
    private static func pathRecords(_ path: CGPath) -> [(Int, [CGFloat])] {
        var result: [(Int, [CGFloat])] = []
        path.applyWithBlock { item in
            let element = item.pointee, count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            result.append((Int(element.type.rawValue), (0..<count).flatMap { [element.points[$0].x, element.points[$0].y] }))
        }
        return result
    }
    private static func pathMatches(_ actual: CGPath?, _ expected: CGPath) -> Bool {
        guard let actual else { return false }
        let a = pathRecords(actual), b = pathRecords(expected)
        return a.count == b.count && zip(a, b).allSatisfy { lhs, rhs in
            lhs.0 == rhs.0 && lhs.1.count == rhs.1.count
                && zip(lhs.1, rhs.1).allSatisfy { abs($0 - $1) < 0.000_01 }
        }
    }
    private static func bitmap(_ view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        guard let result = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { throw failure("Native chrome bitmap allocation failed") }
        result.size = size; view.cacheDisplay(in: view.bounds, to: result)
        return result
    }
    private static func save(_ bitmap: NSBitmapImageRep, filename: String, output: URL) throws {
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Native chrome PNG encoding failed") }
        try data.write(to: output.appendingPathComponent(filename), options: .atomic)
    }
    private static func maskPixels(_ mask: CAShapeLayer, scale: CGFloat) throws -> (bitmap: NSBitmapImageRep, fractional: [Int]) {
        let size = mask.bounds.size, width = Int(size.width * scale), height = Int(size.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let path = mask.path else {
            throw failure("Actual reveal mask could not be rendered")
        }
        context.scaleBy(x: scale, y: scale)
        mask.render(in: context)
        guard let image = context.makeImage() else { throw failure("Actual reveal mask image could not be read") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = size
        var fractional = [Int](repeating: 0, count: 4)
        let reach = Int(ceil((BoardWindowChrome.cornerRadius + 6) * scale))
        for corner in 0..<4 {
            for dy in 0..<reach {
                for dx in 0..<reach {
                    let x = corner % 2 == 0 ? dx : width - 1 - dx
                    let y = corner < 2 ? dy : height - 1 - dy
                    let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
                    if alpha > 0.02 && alpha < 0.98 { fractional[corner] += 1 }
                    // Curves are symmetric, so CG/bitmap vertical orientation
                    // does not affect this corner sample's expected coverage.
                    let p = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                    let probes = [CGPoint(x: p.x - 1.5, y: p.y), CGPoint(x: p.x + 1.5, y: p.y),
                                  CGPoint(x: p.x, y: p.y - 1.5), CGPoint(x: p.x, y: p.y + 1.5)]
                    if probes.allSatisfy({ path.contains($0) }) {
                        try expect(alpha > 0.95, "Continuous mask has no transparent gaps inside corner \(corner): \(p), alpha=\(alpha)")
                    } else if probes.allSatisfy({ !path.contains($0) }) {
                        try expect(alpha < 0.05, "Continuous mask has no opaque square steps outside corner \(corner): \(p), alpha=\(alpha)")
                    }
                }
            }
            try expect(fractional[corner] > 4, "Native \(Int(scale))x corner \(corner) has antialiased curve coverage, not a hard square/stair-step")
        }
        return (bitmap, fractional)
    }

    /// Compare the mounted SwiftUI content away from the robot layers. Tiny
    /// time/caret differences shouldn't count as a successful theme change.
    private static func changedPixelRatio(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh,
              a.bitsPerPixel == 32, b.bitsPerPixel == 32,
              let first = a.bitmapData, let second = b.bitmapData else {
            throw failure("Expected equally sized RGBA theme screenshots")
        }
        var changed = 0, compared = 0
        for y in stride(from: 40, to: a.pixelsHigh - 40, by: 3) {
            for x in stride(from: 16, to: a.pixelsWide - 16, by: 3) {
                let left = y * a.bytesPerRow + x * 4, right = y * b.bytesPerRow + x * 4
                if (0..<4).contains(where: { abs(Int(first[left + $0]) - Int(second[right + $0])) > 12 }) {
                    changed += 1
                }
                compared += 1
            }
        }
        return Double(changed) / Double(max(1, compared))
    }

    /// Exercise controls in the same mounted compact board that supplies the screenshot.
    /// Looking only under this host avoids operating any real desktop application.
    private static func bubbleControl(in view: NSView, named name: String, role: NSAccessibility.Role = .button) async throws -> NSObject {
        func find() -> NSObject? {
            var seen = Set<ObjectIdentifier>()
            func inspect(_ value: Any) -> NSObject? {
                guard let object = value as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return nil }
                func read(_ key: String) -> Any? {
                    let selector = NSSelectorFromString(key)
                    return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
                }
                if ["accessibilityIdentifier", "accessibilityLabel", "accessibilityTitle"].contains(where: {
                    (read($0) as? String) == name
                }), (read("accessibilityRole") as? String) == role.rawValue {
                    return object
                }
                for child in (read("accessibilityChildren") as? [Any] ?? []) + ((object as? NSView)?.subviews ?? []) {
                    if let match = inspect(child) { return match }
                }
                return nil
            }
            return inspect(view)
        }
        for _ in 0..<4 {
            if let found = find() { return found }
            await settle(view)
        }
        throw failure("Missing compact Bubble control: " + name)
    }

    private static func pressBubbleControl(_ name: String, in view: NSView) async throws {
        let control = try await bubbleControl(in: view, named: name)
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard control.responds(to: selector) else { throw failure("Missing press action: " + name) }
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        try expect(unsafeBitCast(control.method(for: selector), to: Press.self)(control, selector), "Activate " + name)
        await settle(view)
    }

    private static func styleChecks(state: AppState, defaults: UserDefaults, task: Capture, output: URL) async throws {
        defaults.set(WorkspaceStyle.classic.rawValue, forKey: ThemeSettings.workspaceStyleKey)
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: true)
        try expect(theme.workspaceStyle == .classic, "Local Bubble support starts with Classic")
        theme.setDarkMode(true)
        let hosting = NSHostingView(rootView: BoardView(state: state, theme: theme)
            .environment(\.displayScale, 1).transaction { $0.animation = nil; $0.disablesAnimations = true })
        let frame = RobotAppFrameView(contentView: hosting)
        let window = ChromeFixtureWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 400, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.fixtureScale = 1; window.isReleasedWhenClosed = false; window.isOpaque = false
        window.backgroundColor = .clear; window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = frame; frame.autoresizingMask = [.width, .height]
        window.orderFront(nil); frame.setVisible(true)
        let chromeSubscription = theme.$workspaceStyle.sink { frame.setBubbleChromeEnabled($0 == .bubble) }
        defer { chromeSubscription.cancel(); window.orderOut(nil); window.contentView = nil; window.close() }

        let bounds = window.frame
        func snapshot(_ name: String) async throws -> NSBitmapImageRep {
            await settle(frame)
            let pixels = try bitmap(frame, scale: 1)
            try expect(frame.contentView === hosting && window.contentView === frame && window.frame == bounds
                && hosting.frame == hosting.superview?.bounds && pixels.pixelsWide == 400 && pixels.pixelsHigh == 480,
                       "The \(name) workspace uses the same compact window and hosting view")
            try save(pixels, filename: name + ".png", output: output)
            return pixels
        }
        state.openDaily()
        _ = try await snapshot("classic-captions")
        theme.setWorkspaceStyle(.bubble)
        _ = try await snapshot("bubble-captions")
        theme.setDarkMode(false)
        CornerController.applyBoardAppearance(darkMode: false, to: window, frame: frame, hosting: hosting)
        _ = try await snapshot("bubble-captions-light")
        state.openWeekly()
        _ = try await snapshot("bubble-week-light")
        state.openDaily()
        theme.setDarkMode(true)
        CornerController.applyBoardAppearance(darkMode: true, to: window, frame: frame, hosting: hosting)
        guard let container = hosting.superview, let mask = container.layer?.mask as? CAShapeLayer,
              let leftArm = try named("robotFrame.leftArm", in: frame.layer) as? CAShapeLayer,
              let rightArm = try named("robotFrame.rightArm", in: frame.layer) as? CAShapeLayer else {
            throw failure("Missing Bubble window mask or robot arms")
        }
        try expect(pathMatches(mask.path, BoardWindowChrome.revealPath(in: hosting.bounds, bubble: true))
                   && !leftArm.isHidden && !rightArm.isHidden && leftArm.opacity == 1 && rightArm.opacity == 1,
                   "Switching the mounted board keeps both arms visible and uses the Bubble clip immediately")
        try expect(leftArm.frame.midX < container.frame.minX && rightArm.frame.midX > container.frame.maxX,
                   "Robot hands sit outside the reading surface")
        window.setContentSize(CGSize(width: 950, height: 625))
        await settle(frame)
        try expect(pathMatches(mask.path, BoardWindowChrome.revealPath(in: hosting.bounds, bubble: true))
                   && rightArm.frame.midX > container.frame.maxX, "Resize keeps the Bubble rim and hands attached")
        window.setFrame(bounds, display: false)
        await settle(frame)
        theme.setWorkspaceStyle(.classic)
        state.openCapture(task.id)
        guard let draft = state.selectedDraft else { throw failure("The selected task should mount its local draft") }
        let originalText = task.originalText, savedTitle = task.title
        let editedTitle = "Review the proof on ivory stock"
        draft.title = editedTitle
        draft.commentComposer = "Check the ink density."
        let classic = try await snapshot("classic-task")
        theme.setWorkspaceStyle(.bubble)
        let bubble = try await snapshot("bubble-task")
        // SwiftUI publishes the mounted window's accessibility children lazily.
        let activation = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(activation == .success, "Own-process compact board accessibility initializes")
        await settle(hosting)
        try await pressBubbleControl("Project", in: hosting)
        _ = try await bubbleControl(in: hosting, named: "Close project menu")
        _ = try await snapshot("bubble-task-project-menu")
        try await pressBubbleControl("Close project menu", in: hosting)
        try await pressBubbleControl("task-focus-duration-" + task.id.uuidString, in: hosting)
        _ = try await bubbleControl(in: hosting, named: "Close focus duration")
        _ = try await snapshot("bubble-task-focus-controls")
        try await pressBubbleControl("Close focus duration", in: hosting)
        let outline = try named("robotFrame.outline", in: frame.layer)
        let persisted = ThemeSettings(defaults: defaults, offersBubbleStyle: true)
        try expect(theme.workspaceStyle == .bubble && persisted.workspaceStyle == .bubble && outline.isHidden,
                   "Bubble persists and the hosted window drops its external metal rim")
        func expectDraft() throws {
            try expect(state.route == .detail && state.selectedCapture?.id == task.id && state.selectedDraft === draft
                && draft.title == editedTitle && draft.commentComposer == "Check the ink density."
                && task.originalText == originalText && task.title == savedTitle,
                       "Switching styles preserves the unsaved detail draft, the original capture and current route")
        }
        try expectDraft()
        let difference = try changedPixelRatio(classic, bubble)
        try expect(difference > 0.06, "The mounted task changes appearance when switching to Bubble (\(difference))")
        theme.setWorkspaceStyle(.classic)
        let returned = try await snapshot("restored-classic-task")
        try expectDraft()
        let restoredDifference = try changedPixelRatio(classic, returned)
        try expect(!outline.isHidden && restoredDifference < 0.025 && pathMatches(mask.path, BoardWindowChrome.path(in: hosting.bounds))
                   && ThemeSettings(defaults: defaults, offersBubbleStyle: true).workspaceStyle == .classic,
                   "Switching back restores the Classic task artwork, chrome and saved preference (\(restoredDifference))")
        evidence.append(["file": "bubble-task.png", "classic": "classic-task.png",
                         "classicDifference": difference, "restoreDifference": restoredDifference,
                         "width": 400, "height": 480])
    }

    private static func bounds(of control: NSObject) -> CGRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        typealias Frame = @convention(c) (AnyObject, Selector) -> CGRect
        return unsafeBitCast(control.method(for: selector), to: Frame.self)(control, selector)
    }

    /// Keep one production header and its open export submenu mounted through
    /// expansion and restoration. Reopening per size would lose the regression.
    private static func responsiveHeader(window: NSWindow, host: NSView, state: AppState) async throws {
        let compact = window.frame
        func rect(_ id: String, role: NSAccessibility.Role = .button) async throws -> CGRect {
            bounds(of: try await bubbleControl(in: host, named: id, role: role))
        }
        func tabs() async throws -> [CGRect] {
            var result: [CGRect] = []
            for id in ["primary-workspace", "primary-today", "primary-inbox"] { result.append(try await rect(id)) }
            return result
        }
        func contained(_ frame: CGRect) -> Bool {
            !frame.isEmpty && window.frame.insetBy(dx: -1, dy: -1).contains(frame)
        }

        func verifyToolbar(search: CGRect) async throws -> CGRect {
            let settings = try await rect("board-settings")
            let record = try await rect("timeline-auto-capture")
            let create = try await rect("timeline-action-add")
            let projectControl = try await bubbleControl(in: host, named: "workspace-project-picker")
            let project = bounds(of: projectControl)
            let labelSelector = NSSelectorFromString("accessibilityLabel")
            let projectLabel = projectControl.responds(to: labelSelector)
                ? (projectControl.perform(labelSelector)?.takeUnretainedValue() as? String ?? "") : ""
            try expect(projectLabel.contains("Project")
                       && state.libraryProject.map({ projectLabel.contains($0) }) == true,
                       "The stable project picker announces its current selected project: \(projectLabel)")
            try expect(contained(settings) && settings.minX >= search.maxX && abs(settings.midY - search.midY) <= 3
                       && settings.maxX > window.frame.maxX - 32 && abs(settings.midY - record.midY) > 20,
                       "Settings ends the Search row at \(window.frame.width) pt: \(settings), \(search)")
            try expect(contained(project) && project.minX >= record.maxX - 1 && project.maxX <= create.minX + 1
                       && abs(project.midY - record.midY) <= 3,
                       "The selected project stays legible between Record and New: \(project), \(record), \(create)")
            return project
        }

        try expect(state.navigateProject("Juniper Coffee"), "Select a project for the header fixture")
        await settle(host)
        let compactSearch = try await rect("global-search", role: .textField)
        let compactProject = try await verifyToolbar(search: compactSearch)
        let compactTabs = try await tabs()
        try await pressBubbleControl("board-more", in: host)
        try await pressBubbleControl(DaBinMenuHeading.timelineExport.rawValue, in: host)
        let compactAction = try await rect("Copy selected week")
        let compactOpener = try await rect("board-more")
        try expect(contained(compactAction), "The nested export action fits the compact board")

        window.setContentSize(CGSize(width: 1040, height: 650))
        await settle(host)
        let wideTabs = try await tabs()
        let wideSearch = try await rect("global-search", role: .textField)
        let wideProject = try await verifyToolbar(search: wideSearch)
        try expect(wideProject.width > 200 && wideProject.width > compactProject.width,
                   "The expanded project picker has room for long names: \(compactProject) to \(wideProject)")
        let wideOpener = try await rect("board-more")
        let wideAction = try await rect("Copy selected week")
        let parent = try await rect(DaBinMenuHeading.timelineExport.rawValue)
        try expect(wideSearch.width - compactSearch.width > (window.frame.width - compact.width) * 0.8,
                   "Search grows with the available workspace: \(compactSearch) to \(wideSearch)")
        try expect(wideTabs.allSatisfy(contained) && wideTabs[0].minX < window.frame.minX + 30
                   && wideTabs[2].maxX > window.frame.maxX - 30
                   && zip(wideTabs, wideTabs.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 },
                   "The main tab targets span the expanded board without overlapping: \(wideTabs)")
        try expect(contained(wideAction) && contained(parent) && parent.maxX <= wideAction.minX + 1
                   && wideAction.midX > compactAction.midX + (wideOpener.midX - compactOpener.midX) * 0.65,
                   "The open submenu moves with its trailing trigger and shares the expanded panel with its parent: \(parent), \(wideAction)")

        window.setFrame(compact, display: true)
        await settle(host)
        let restoredAction = try await rect("Copy selected week")
        let restoredTabs = try await tabs()
        try expect(contained(restoredAction) && abs(restoredAction.midX - compactAction.midX) < 2
                   && restoredTabs == compactTabs && state.route == .daily,
                   "Restoring the compact board preserves the submenu and its originating view")
        try await pressBubbleControl("board-more", in: host)
        try expect(state.navigateProject(nil), "Restore all projects before exercising the card menus")
        await settle(host)
        let recordFrame = try await rect("timeline-auto-capture")
        state.autoCapture.setClipboardEnabled(true)
        defer { state.autoCapture.setClipboardEnabled(false) }
        await settle(host)
        let running = try await rect("Pause Auto Capture")
        try expect(state.autoCapture.isRunning && running == recordFrame,
                   "The live recording control keeps its target in the toolbar")
        try await pressBubbleControl("timeline-auto-capture", in: host)
        let paused = try await rect("Resume Auto Capture")
        try expect(state.autoCapture.settings.isPaused && !state.autoCapture.isRunning && paused == recordFrame,
                   "The recording button pauses the local fixture and keeps its position")
        try await pressBubbleControl("timeline-auto-capture", in: host)
        let resumed = try await rect("Pause Auto Capture")
        try expect(state.autoCapture.isRunning && resumed == recordFrame,
                   "The same button resumes recording without shifting the toolbar")
    }

    private static func responsiveProjectPicker(window: NSWindow, host: NSView, state: AppState) async throws {
        for index in 1...12 {
            try state.workspace.createProject(name: "Menu resize sample \(index)", colorHex: "7168DB")
        }
        state.openDaily()
        window.setContentSize(CGSize(width: 400, height: 430))
        await settle(host)
        try await pressBubbleControl("workspace-project-picker", in: host)

        func projectSearch(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityIdentifier() == "project-picker-search" { return field }
            return view.subviews.lazy.compactMap { projectSearch(in: $0) }.first
        }
        func measure() async throws -> CGFloat {
            guard let field = projectSearch(in: host) else { throw failure("The active project menu lost its search field") }
            let search = window.convertToScreen(field.convert(field.bounds, to: nil))
            let firstAction = bounds(of: try await bubbleControl(in: host, named: "project-picker-new"))
            let importAction = bounds(of: try await bubbleControl(in: host, named: "project-picker-import-codex"))
            let choices = bounds(of: try await bubbleControl(in: host, named: "project-picker-choices", role: .scrollArea))
            let lastAction = bounds(of: try await bubbleControl(in: host, named: "project-picker-archived"))
            let content = bounds(of: try await bubbleControl(in: host, named: "timeline-date"))
            try expect(window.frame.contains(search) && window.frame.contains(lastAction)
                       && lastAction.minY >= content.maxY - 1 && firstAction.maxY < search.minY,
                       "Project search and footer commands stay visible above content at \(window.frame.size): \(search), \(lastAction), \(content)")
            try expect(window.frame.contains(choices) && !choices.isEmpty
                       && window.frame.contains(importAction) && firstAction.minY >= importAction.maxY - 1
                       && importAction.minY >= lastAction.maxY - 1,
                       "The project menu keeps room for a full choice and its Codex import command at \(window.frame.size)")
            return search.minY - firstAction.maxY
        }
        let short = try await measure()
        let previousExpand = state.onToggleExpandedWindow
        defer { state.onToggleExpandedWindow = previousExpand }
        state.onToggleExpandedWindow = { window.setContentSize(CGSize(width: 950, height: 760)) }
        let expand = bounds(of: try await bubbleControl(in: host, named: "window-expand"))
        let pointer = CGPoint(x: expand.midX, y: expand.midY)
        NSApp.postEvent(event(.leftMouseDown, screen: pointer, window: window), atStart: false)
        NSApp.postEvent(event(.leftMouseUp, screen: pointer, window: window), atStart: false)
        await settle(host)
        try expect(window.frame.size == CGSize(width: 950, height: 760),
                   "The Expand button handles a native pointer click while the project menu is open")
        let tall = try await measure()
        try expect(tall > short + 100, "A tall board exposes more project choices in the open menu: \(short) to \(tall)")
        guard let field = projectSearch(in: host), window.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView, let lastProject = state.projectNames.last else {
            throw failure("The open project search needs its own native field editor for arrow-key navigation")
        }
        func key(_ code: UInt16, _ text: String) {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            editor.interpretKeyEvents([key])
        }
        for _ in 0..<(state.projectNames.count + 2) {
            key(125, "\u{f701}")
            try await Task.sleep(for: .milliseconds(25))
        }
        await settle(host)
        func expectLastProjectVisible() async throws {
            let row = bounds(of: try await bubbleControl(in: host, named: "Project " + lastProject))
            let viewport = bounds(of: try await bubbleControl(in: host, named: "project-picker-choices", role: .scrollArea))
            try expect(!row.isEmpty && viewport.insetBy(dx: -1, dy: -1).contains(row),
                       "The last keyboard-highlighted project fits its scroll viewport at \(window.frame.size): \(row) in \(viewport)")
        }
        try await expectLastProjectVisible()
        window.setContentSize(CGSize(width: 420, height: 430))
        await settle(host)
        let narrow = try await measure()
        try expect(tall > narrow + 100, "Shrinking restores a compact choices area that accommodates the highlighted name")
        try await expectLastProjectVisible()
        key(36, "\r")
        await settle(host)
        try expect(state.libraryProject == lastProject, "Return opens the same keyboard-selected project after shrinking")
        try await pressBubbleControl("workspace-project-picker", in: host)
        try await pressBubbleControl("project-picker-manage", in: host)
        try expect(state.showingProjectManagement, "The compact project command still opens the manager after live resizing")
        state.handleProjectManagementBack()
    }

    private static func responsiveCardMenu(window: NSWindow, host: NSView, state: AppState) async throws {
        let compact = window.frame
        window.setContentSize(CGSize(width: 720, height: 650))
        await settle(host)
        var rightCard: String?
        for capture in state.store.captures {
            let id = "capture-more-" + capture.id.uuidString
            if let control = try? await bubbleControl(in: host, named: id), bounds(of: control).midX > window.frame.midX {
                rightCard = id
                break
            }
        }
        guard let rightCard else { throw failure("Missing a capture in the second daily column") }
        try await pressBubbleControl(rightCard, in: host)
        let captureID = String(rightCard.dropFirst("capture-more-".count))
        try await pressBubbleControl("capture-menu-organize-" + captureID, in: host)
        try await pressBubbleControl("capture-project-menu-" + captureID, in: host)
        func projectOption() async throws -> CGRect {
            bounds(of: try await bubbleControl(in: host, named: "Unfiled"))
        }
        let initial = try await projectOption()
        try expect(!initial.isEmpty && initial.minX >= window.frame.midX && initial.maxX <= window.frame.maxX,
                   "The open project submenu belongs to the second capture column: \(initial)")

        window.setContentSize(CGSize(width: 920, height: 650))
        await settle(host)
        let expanded = try await projectOption()
        try expect(expanded.minX >= window.frame.midX && expanded.maxX <= window.frame.maxX
                   && expanded.midX - initial.midX >= 95,
                   "Resizing keeps the chosen card submenu inside its moving column: \(initial) to \(expanded)")
        try await pressBubbleControl(rightCard, in: host)
        window.setFrame(compact, display: true)
        await settle(host)
    }

    /// The actual board owns these pickers and sheets. The archive, app state,
    /// saved preferences and export writer are all isolated to this test.
    private static func secondaryControls(state: AppState, defaults: UserDefaults, output: URL) async throws {
        let theme = ThemeSettings(defaults: defaults, offersBubbleStyle: true)
        theme.setWorkspaceStyle(.bubble)
        theme.setDarkMode(true)
        var copiedExports = 0
        let export = DayExportActionController(pasteboardWriter: { _ in copiedExports += 1; return true },
            destinationChooser: { _, _ in .cancelled }, fileWriter: { _, _ in })
        let tutorial = DaBinTutorialController()
        let host = NSHostingView(rootView: BoardView(state: state, theme: theme, dayExportController: export, tutorial: tutorial)
            .environment(\.displayScale, 1).transaction { $0.animation = nil; $0.disablesAnimations = true })
        let win = ChromeFixtureWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 400, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        win.fixtureScale = 1
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.orderFront(nil)
        defer { win.orderOut(nil); win.contentView = nil; win.close() }

        let accessibility = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "Own-process accessibility activates for secondary screens")
        func snap(_ name: String, _ view: NSView) async throws {
            await settle(view)
            try save(try bitmap(view, scale: 1), filename: "bubble-" + name + ".png", output: output)
        }
        func sheet(_ id: String) async throws -> NSView {
            for _ in 0..<8 {
                if let view = win.attachedSheet?.contentView { return view }
                await settle(host)
            }
            throw failure("Missing board sheet: " + id)
        }
        state.openDaily()
        await settle(host)
        try expect(win.contentView?.bounds.size == CGSize(width: 400, height: 480),
                   "Hosting the board must preserve the requested compact window, including room for its open menu: \(win.frame)")
        try await responsiveHeader(window: win, host: host, state: state)
        try await responsiveCardMenu(window: win, host: host, state: state)
        win.setContentSize(CGSize(width: 380, height: 480))
        await settle(host)
        let search = try await bubbleControl(in: host, named: "global-search", role: .textField)
        let searchFrame = bounds(of: search)
        let forward = try await bubbleControl(in: host, named: "board-forward")
        try expect(searchFrame.width >= 100 && searchFrame.minX >= bounds(of: forward).maxX
                   && win.frame.insetBy(dx: -1, dy: -1).contains(searchFrame),
                   "The Search text and history buttons fit a 380-point board together")
        state.updateGlobalSearch("Compact search")
        await settle(host)
        let populated = try await bubbleControl(in: host, named: "global-search", role: .textField)
        let clear = try await bubbleControl(in: host, named: "Clear search")
        try expect(bounds(of: populated) == searchFrame && bounds(of: clear).minX >= searchFrame.maxX,
                   "Typing retains the compact search field's position and leaves room for its Clear button")
        state.openDaily()
        await settle(host)
        let add = try await bubbleControl(in: host, named: "timeline-action-add")
        let addFrame = bounds(of: add)
        try expect(addFrame.width >= 28 && addFrame.height >= 28,
                   "The Plus orb keeps its full accessible target in the compact header")
        let boardBeforeCalendar = win.frame
        let visibleBeforeCalendar = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        try await pressBubbleControl("timeline-date", in: host)
        // Date forms retain their natural calendar size in an owned native
        // popover. They are no longer inline children of the compact board.
        var calendarSurface: (NSWindow, NSView, NSObject)?
        for _ in 0..<8 where calendarSurface == nil {
            for candidate in NSApp.windows where candidate !== win && candidate.isVisible
                && !visibleBeforeCalendar.contains(ObjectIdentifier(candidate)) {
                guard let content = candidate.contentView,
                      let today = try? await bubbleControl(in: content, named: "calendar-today") else { continue }
                calendarSurface = (candidate, content, today)
                break
            }
            if calendarSurface == nil { await settle(host) }
        }
        guard let (calendarWindow, calendarContent, today) = calendarSurface else {
            throw failure("The date trigger must open its owned calendar surface with a Today action")
        }
        let calendarBounds = calendarWindow.convertToScreen(calendarContent.convert(calendarContent.bounds, to: nil))
        let todayFrame = bounds(of: today)
        let calendarGeometry: [String: Any] = [
            "boardBefore": NSStringFromRect(boardBeforeCalendar), "boardAfter": NSStringFromRect(win.frame),
            "calendarWindow": NSStringFromRect(calendarWindow.frame), "calendarContent": NSStringFromRect(calendarBounds),
            "calendarLocalBounds": NSStringFromRect(calendarContent.bounds), "todayAXFrame": NSStringFromRect(todayFrame),
            "todayAXType": String(describing: type(of: today)),
            "boardUnchanged": win.frame == boardBeforeCalendar,
            "todayContained": calendarBounds.insetBy(dx: -1, dy: -1).contains(todayFrame),
            "todayHeightAtLeast32": todayFrame.height >= 32]
        try JSONSerialization.data(withJSONObject: calendarGeometry, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("bubble-calendar-geometry.json"))
        try await snap("calendar", calendarContent)
        print("Calendar geometry: \(calendarGeometry)")
        try expect(win.frame == boardBeforeCalendar,
                   "Opening the calendar preserves the board frame: before=\(boardBeforeCalendar), after=\(win.frame)")
        try expect(!todayFrame.isEmpty && calendarBounds.insetBy(dx: -1, dy: -1).contains(todayFrame),
                   "Today fits its actual calendar content: today=\(todayFrame), content=\(calendarBounds), window=\(calendarWindow.frame)")
        try expect(todayFrame.height >= 32,
                   "Today retains its shared 32-point target: frame=\(todayFrame), type=\(type(of: today))")
        try await pressBubbleControl("calendar-today", in: calendarContent)
        for _ in 0..<8 where calendarWindow.isVisible { await settle(host) }
        try expect(state.route == .daily && Calendar.current.isDateInToday(state.selectedDay)
                   && !calendarWindow.isVisible && win.frame == boardBeforeCalendar,
                   "Today dismisses the calendar and selects its day without resizing the same board")

        try await pressBubbleControl("timeline-action-add", in: host)
        try await snap("new-capture-menu", host)
        try await pressBubbleControl("new-menu-voice", in: host)
        let voice = try await sheet("voice")
        _ = try await bubbleControl(in: voice, named: "voice-start")
        try expect(!state.voiceRecording.hasActiveSession, "Opening voice controls does not start audio capture")
        try await snap("voice-setup", voice)
        try await pressBubbleControl("voice-panel-close", in: voice)
        try expect(!state.showingVoiceRecording, "Close voice returns to the compact board")

        state.showSettings()
        await settle(host)
        for category in SettingsCategory.allCases {
            let tab = try await bubbleControl(in: host, named: "settings-tab-" + category.rawValue)
            let frame = bounds(of: tab)
            try expect(frame.width >= 32 && frame.height >= 32 && win.frame.contains(frame),
                       "Every Settings category keeps a 32-point target inside the compact Bubble board")
            try await pressBubbleControl("settings-tab-" + category.rawValue, in: host)
            try await snap("settings-" + category.rawValue, host)
        }
        try await pressBubbleControl("settings-tab-storage", in: host)
        _ = try await bubbleControl(in: host, named: "settings-backup-archive")
        _ = try await bubbleControl(in: host, named: "settings-restore-archive")
        try await pressBubbleControl("settings-copy-day", in: host)
        try expect(copiedExports == 1, "Bubble settings dispatches the selected day export to the isolated writer exactly once")
        try await pressBubbleControl("settings-archived-cards", in: host)
        let archive = try await sheet("archived cards")
        try await snap("archived-cards", archive)
        try await pressBubbleControl("archived-cards-done", in: archive)
        try expect(!state.showingArchivedCards, "The archived list closes without changing the archive")
        try await pressBubbleControl("settings-tab-buddy", in: host)
        let originalHome = state.robotPlacement.home
        let nextHome = RobotHome.allCases.first { $0 != originalHome }!
        try await pressBubbleControl("settings-robot-home", in: host)
        try await snap("settings-robot-home-menu", host)
        try await pressBubbleControl(nextHome.title, in: host)
        try expect(state.robotPlacement.home == nextHome, "The floating picker persists its typed selection")
        state.robotPlacement.setHome(originalHome)

        tutorial.start(in: state)
        await settle(host)
        try await snap("walkthrough", host)
        _ = try await bubbleControl(in: host, named: "tutorial-next")
        try await pressBubbleControl("tutorial-exit", in: host)
        try expect(!tutorial.isPresented && !win.isKeyWindow, "Walkthrough exits without claiming the desktop keyboard")
        try await responsiveProjectPicker(window: win, host: host, state: state)
    }

    /// Optional native WindowServer regression. The receiver is an opaque test
    /// window immediately behind the real panel. Before posting each wheel,
    /// verify both the recipient and the first opaque fallback are ours.
    private static func windowServerScroll(state: AppState, theme: ThemeSettings) async throws {
        guard CGPreflightPostEventAccess(), let screen = NSScreen.screens.first else {
            throw failure("Native window routing requires an unlocked GUI and permission to post test events")
        }
        let size = RobotAppFrameView.outerSize(forContentSize: CGSize(width: 380, height: 430))
        let area = screen.visibleFrame
        let rect = CGRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 66,
                          width: size.width, height: size.height)
        let receiver = NSWindow(contentRect: rect.insetBy(dx: -18, dy: -18), styleMask: .borderless,
                                backing: .buffered, defer: false)
        receiver.isOpaque = true
        receiver.backgroundColor = .darkGray
        let board = DailyCapturePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        let host = DailyCaptureHostingView(state: state, theme: theme)
        let frame = RobotAppFrameView(contentView: host)
        board.isOpaque = false
        board.backgroundColor = .clear
        board.becomesKeyOnlyIfNeeded = false
        board.captureHostingView = host
        board.contentView = frame
        frame.setBubbleChromeEnabled(true)
        frame.setVisible(true)
        for win in [receiver, board] {
            win.isReleasedWhenClosed = false
            win.hasShadow = false
            win.level = .screenSaver
            win.hidesOnDeactivate = false
            win.orderFrontRegardless()
        }
        defer {
            board.orderOut(nil); receiver.orderOut(nil)
            board.contentView = nil; board.close(); receiver.close()
        }
        await settle(host)
        var delivered: [(Int, CGPoint)] = []
        let marker: Int64 = 0x444142494e
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker {
                delivered.append((e.windowNumber, e.locationInWindow))
            }
            return e
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }

        func sendWheel(at point: CGPoint, expected: NSWindow, delta: Int32 = -24, flags: CGEventFlags = []) async throws {
            let physicalPoint = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] else {
                throw failure("Cannot check window ownership before test input")
            }
            let stack = rows.filter { row in
                guard let r = row[kCGWindowBounds as String] as? NSDictionary,
                      let b = CGRect(dictionaryRepresentation: r) else { return false }
                return b.contains(physicalPoint) && (row[kCGWindowAlpha as String] as? Double ?? 0) > 0
            }
            let firstHit = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            let frontID = board.frame.contains(point) ? board.windowNumber : receiver.windowNumber
            guard let front = stack.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == frontID }),
                  let back = stack.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == receiver.windowNumber }),
                  front <= back, stack[front...back].allSatisfy({ $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }),
                  [board.windowNumber, receiver.windowNumber].contains(firstHit) else {
                throw failure("Both the frontmost hittable surface and its opaque fallback must belong to this fixture")
            }
            let origin = delivered.count
            guard let event = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .privateState),
                                      units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else {
                throw failure("Native scroll creation failed")
            }
            event.location = physicalPoint
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.post(tap: .cghidEventTap)
            for _ in 0..<30 where delivered.count == origin { try await Task.sleep(for: .milliseconds(15)) }
            try expect(delivered.count == origin + 1 && delivered.last?.0 == expected.windowNumber,
                       "Wheel at \(point) reached \(delivered.last?.0 ?? -1); expected \(expected.windowNumber); board=\(board.windowNumber), underlay=\(receiver.windowNumber)")
        }

        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        func scrollPosition() -> [CGFloat] { scrollViews(host).map { $0.contentView.bounds.minY } }
        let outside = CGPoint(x: rect.minX - 8, y: rect.midY)
        try await sendWheel(at: outside, expected: receiver)
        let points = [CGPoint(x: rect.minX + 2, y: rect.midY), CGPoint(x: rect.midX, y: rect.maxY - 2),
                      CGPoint(x: rect.maxX - 2, y: rect.minY + 2),
                      CGPoint(x: rect.minX + 16, y: rect.midY)]
        for point in points { try await sendWheel(at: point, expected: board) }
        let center = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.38)
        let old = scrollPosition()
        for _ in 0..<3 { try await sendWheel(at: center, expected: board, delta: -66) }
        await settle(host)
        try expect(zip(old, scrollPosition()).contains { abs($0 - $1) > 1 },
                   "A real wheel scrolls the mounted captions list while the panel is non-key")
        let factorBeforeWheel = state.workspaceZoom.factor
        try await sendWheel(at: center, expected: board, delta: 24, flags: .maskCommand)
        await settle(host)
        try expect(state.workspaceZoom.factor > factorBeforeWheel,
                   "A real Command-wheel changes the pointed-to board's zoom while another window has keyboard focus")
        let factorBeforePinch = state.workspaceZoom.factor
        // AppKit exposes no public constructor for a hardware trackpad pinch.
        // Dispatch its recorded event shape into the panel that WindowServer
        // selected above; independently assert actual zoom and keyboard ownership.
        board.sendEvent(ChromeFixtureMagnify(window: board, location: board.convertPoint(fromScreen: center)))
        await settle(host)
        try expect(state.workspaceZoom.factor > factorBeforePinch,
                   "The non-key panel admits a pointer-local magnify event through its normal sendEvent route")
        try expect(!board.isKeyWindow && delivered.filter { $0.0 == receiver.windowNumber }.count == 1,
                   "Only the outside positive control scrolls the underlying window; the board does not take keyboard focus")
        evidence.append(["test": "WindowServer scroll routing", "boardWindow": board.windowNumber,
                         "underlyingWindow": receiver.windowNumber, "deliveredWindowIDs": delivered.map { $0.0 },
                         "initialScrollPositions": old, "finalScrollPositions": scrollPosition(),
                         "initialZoom": factorBeforeWheel, "commandWheelZoom": factorBeforePinch,
                         "syntheticPinchZoom": state.workspaceZoom.factor, "boardTookKeyboardFocus": board.isKeyWindow])
        print("WindowServer wheel ownership: board \(board.windowNumber), underlay \(receiver.windowNumber), \(delivered.count) actual deliveries")
    }

    private static func visualChecks(output: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinChromeQA-\(UUID().uuidString)")
        let suite = "DaBinChromeQA.\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        _ = try store.capture(text: "Use warm ivory.", projectName: "Field Notes")
        // Captions no longer displays tasks. Keep two actual captions in the
        // fixture so the responsive card menu can exercise its second column.
        _ = try store.capture(text: "Leave room for the title.", projectName: "Field Notes")
        let proof = try store.createTask(text: "Review the proof", projectName: "Juniper Coffee")
        _ = try store.appendComment(proof, text: "Check the wordmark on uncoated stock.")
        let previews = PreviewService(store: store, defaults: defaults), client = ChromeFixtureReminders()
        let fixtureClipboard = NSPasteboard(name: .init("DaBinChromeQA." + UUID().uuidString))
        defer { fixtureClipboard.releaseGlobally() }
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fixtureClipboard }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: client), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Chrome QA must not write the clipboard") }))
        defer { state.shutdownNotificationPresentation(); state.focusSessions.shutdown(); auto.shutdown(); previews.shutdown() }
        if ProcessInfo.processInfo.environment["DABIN_WINDOW_SERVER_SCROLL_QA"] == "1" {
            for i in 0..<30 { _ = try store.capture(text: "Fictional scroll item \(i)", projectName: "Input fixture") }
            let inputTheme = ThemeSettings(defaults: defaults, offersBubbleStyle: true)
            inputTheme.setWorkspaceStyle(.bubble)
            state.workspaceZoom.isZoomEnabled = true
            state.workspaceZoom.isEnabled = true
            state.workspaceZoom.reset()
            inputTheme.setBoardOpacity(ThemeSettings.minimumBoardOpacity)
            state.openInbox(); state.isBoardVisible = true
            try await windowServerScroll(state: state, theme: inputTheme)
            return
        }
        try state.workspace.setProjectColor(hex: "558F71", for: "Juniper Coffee")
        try state.workspace.setProjectColor(hex: "A97742", for: "Field Notes")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let baseline = try store.captures.map { try encoder.encode(CaptureSnapshot($0)) }
        state.openDaily(); state.isBoardVisible = true
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        theme.setBoardOpacity(1); theme.setShowTooltips(false)
        try expect(BoardWindowChrome.cornerRadius == 21 && BoardWindowChrome.rimWidth == 2.25,
                   "Shared board chrome uses the agreed continuous corner and thin rim")
        for size in [CGSize(width: 380, height: 500), CGSize(width: 1200, height: 800)] {
            for dark in [false, true] {
                theme.setDarkMode(dark)
                for scale in [CGFloat(1), CGFloat(2)] {
                    let name = "\(Int(size.width))x\(Int(size.height))-\(dark ? "dark" : "light")@\(Int(scale))x"
                    let export = DayExportActionController(pasteboardWriter: { _ in false }, destinationChooser: { _, _ in .cancelled }, fileWriter: { _, _ in })
                    let hosting = NSHostingView(rootView: BoardView(state: state, theme: theme, dayExportController: export)
                        .environment(\.displayScale, scale).transaction { $0.animation = nil; $0.disablesAnimations = true })
                    let frame = RobotAppFrameView(contentView: hosting), outer = RobotAppFrameView.outerSize(forContentSize: size)
                    frame.frame = CGRect(origin: .zero, size: outer)
                    let window = ChromeFixtureWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: outer.width, height: outer.height),
                        styleMask: [.borderless], backing: .buffered, defer: false)
                    window.fixtureScale = scale; window.isReleasedWhenClosed = false; window.isOpaque = false; window.backgroundColor = .clear
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); hosting.appearance = window.appearance
                    window.contentView = frame; frame.autoresizingMask = [.width, .height]
                    window.orderFront(nil); frame.setVisible(true); frame.viewDidChangeBackingProperties()
                    defer { window.orderOut(nil); window.contentView = nil; window.close() }
                    await settle(frame)
                    guard let container = hosting.superview, let reveal = container.layer?.mask as? CAShapeLayer,
                          let outline = try named("robotFrame.outline", in: frame.layer) as? CAShapeLayer,
                          let rim = try named("robotFrame.continuousRim", in: frame.layer) as? CAShapeLayer else {
                        throw failure("Actual Board content/mask/outline/rim are not mounted")
                    }
                    let content = RobotAppFrameView.contentRect(in: frame.bounds)
                    try expect(pathMatches(reveal.path, BoardWindowChrome.path(in: container.bounds))
                        && pathMatches(reveal.path, BoardWindowChrome.shape.path(in: container.bounds).cgPath),
                        "\(name): native reveal mask exactly matches the SwiftUI continuous board shape")
                    try expect(container.layer?.cornerRadius == 0 && container.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.alphaComponent == 0,
                               "\(name): no mismatched circular clip or opaque host backing hides user transparency")
                    try expect(pathMatches(outline.path, BoardWindowChrome.path(in: content, outset: 0.75))
                        && pathMatches(rim.path, BoardWindowChrome.rimPath(in: content)) && rim.fillRule == .evenOdd && rim.mask == nil,
                        "\(name): finishing outline and thin hollow rim ride the identical shared continuous curve")
                    let customRoots: [CALayer] = [try named("robotFrame.outline", in: frame.layer),
                        try named("robotFrame.continuousRim", in: frame.layer), reveal]
                    let custom: [CALayer] = customRoots.reduce(into: []) { result, root in
                        result.append(contentsOf: layers(root))
                    }
                    try expect(custom.allSatisfy { $0.contentsScale == scale && $0.rasterizationScale == scale && $0.allowsEdgeAntialiasing && !$0.shouldRasterize },
                               "\(name): custom vectors and masks track backing scale without rasterizing the interactive board")
                    let pixels = try maskPixels(reveal, scale: scale)
                    let full = try bitmap(frame, scale: scale)
                    try expect(full.pixelsWide == Int(outer.width * scale) && full.pixelsHigh == Int(outer.height * scale)
                        && window.frame.maxX < 0 && !window.isKeyWindow, "\(name): actual Board PNG has the requested density in an offscreen non-key fixture")
                    try save(full, filename: "board-\(name).png", output: output)
                    try save(pixels.bitmap, filename: "content-mask-\(name).png", output: output)
                    let oldPath = reveal.path
                    window.fixtureScale = scale == 1 ? 2 : 1
                    frame.viewDidChangeBackingProperties()
                    try expect(custom.allSatisfy { $0.contentsScale == window.fixtureScale && $0.rasterizationScale == window.fixtureScale }
                        && pathMatches(reveal.path, oldPath!), "Backing-scale notification updates vectors immediately without changing corner geometry")
                    evidence.append(["file": "board-\(name).png", "maskFile": "content-mask-\(name).png",
                        "contentWidth": size.width, "contentHeight": size.height, "scale": scale,
                        "fractionalAlphaPixelsByCorner": pixels.fractional])
                }
            }
        }
        try await styleChecks(state: state, defaults: defaults, task: proof, output: output)
        try await secondaryControls(state: state, defaults: defaults, output: output)
        let after = try store.captures.map { try encoder.encode(CaptureSnapshot($0)) }
        try expect(after == baseline && client.writes == 0, "Window/corner presentation preserves full fictional capture originals and never requests notification access")
    }

    private static func run() async throws {
        try geometryChecks()
        try await interactionChecks()
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/qa/window-chrome/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await visualChecks(output: output)
        let report: [String: Any] = ["checks": checks, "fixtures": evidence,
            "privacy": "Fictional isolated captures/preferences, own non-key windows, direct native events, no global cursor, clipboard, network or desktop capture."]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"), options: .atomic)
        print("PASS: \(checks) window chrome checks; visible/physical resize grips, direct native drags, smooth shared corner masks and 1x/2x appearance. Evidence: \(output.path)")
    }
}
