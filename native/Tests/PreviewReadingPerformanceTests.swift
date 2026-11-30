import AppKit
import Darwin
import Foundation

@MainActor private final class ReadingPerformanceNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// The timer captures this main-actor owner, keeping every pasteboard access
/// on the main actor without asserting NSPasteboard itself is Sendable.
@MainActor private final class ReadingPerformancePasteboardOwner {
    let pasteboard = NSPasteboard(name: .init("DaBin.ReadingPerformance.\(UUID())"))
}

private final class ReadingPerformancePinch: NSEvent {
    weak var target: NSWindow?
    let point: CGPoint
    let eventPhase: NSEvent.Phase
    let delta: CGFloat
    let stamp = ProcessInfo.processInfo.systemUptime
    init(window: NSWindow, point: CGPoint, phase: NSEvent.Phase, magnification: CGFloat) {
        target = window; self.point = point; eventPhase = phase; delta = magnification; super.init()
    }
    required init?(coder: NSCoder) { fatalError("Unused fictional fixture decoder") }
    override var type: NSEvent.EventType { .magnify }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: CGPoint { point }
    override var phase: NSEvent.Phase { eventPhase }
    override var momentumPhase: NSEvent.Phase { [] }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var magnification: CGFloat { delta }
    override var timestamp: TimeInterval { stamp }
    override var hasPreciseScrollingDeltas: Bool { true }
}


/// Independent native TextKit2 geometry oracle. Query only a native viewport
/// line/selected character, without requesting a legacy compatibility manager.
@MainActor private enum NativeReaderGeometry {
    static func range(_ range: NSRange, content: NSTextContentStorage) -> NSTextRange? {
        let start = content.documentRange.location
        guard let a = content.location(start, offsetBy: range.location),
              let b = content.location(start, offsetBy: NSMaxRange(range)) else { return nil }
        return NSTextRange(location: a, end: b)
    }
    static func rect(_ range: NSRange, reader: NSTextView) -> CGRect? {
        guard let manager = reader.textLayoutManager, let content = reader.textContentStorage,
              let nativeRange = self.range(range, content: content) else { return nil }
        manager.ensureLayout(for: nativeRange)
        var result: CGRect?
        manager.enumerateTextSegments(in: nativeRange, type: .standard, options: []) { _, frame, _, _ in
            result = result.map { $0.union(frame) } ?? frame; return true
        }
        return result?.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }
    static func anchor(_ reader: NSTextView, character: Int? = nil) -> (Int, CGFloat)? {
        guard let manager = reader.textLayoutManager, let content = reader.textContentStorage,
              let storage = content.textStorage, storage.length > 0 else { return nil }
        var index = character
        if index == nil {
            let point = CGPoint(x: reader.textContainerOrigin.x,
                                y: max(reader.textContainerOrigin.y, reader.visibleRect.minY))
            let hit = reader.characterIndexForInsertion(at: point)
            guard reader.textLayoutManager === manager, hit != NSNotFound else { return nil }
            index = hit
        }
        guard let index else { return nil }
        let safe = min(max(0, index), storage.length - 1)
        guard let frame = rect(NSRange(location: safe, length: 1), reader: reader) else { return nil }
        return (safe, frame.minY - reader.visibleRect.minY)
    }
}

/// Diagnostic local profile, using real native reading surfaces and the real
/// AutoCaptureService poller with one private pasteboard. Its timing boundary
/// matches the existing two-layout-flush budget; animation completion is timed
/// separately and is never relabeled as input-to-display latency.
@main @MainActor private final class PreviewReadingPerformanceTests: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private static var failures: [String] = []
    private static var checks = 0
    static func main() {
        let app = NSApplication.shared
        let delegate = PreviewReadingPerformanceTests()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await Self.run(); result = 0 }
            catch { fputs("Preview reading performance QA failed: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: PreviewReadingPerformanceTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { failures.append(message) }
    }
    private static func pause(_ milliseconds: Int) async {
        await Task.yield(); try? await Task.sleep(for: .milliseconds(milliseconds))
    }
    private static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))]
    }
    private static func rss() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.resident_size : 0
    }
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
    private static func textReader(in view: NSView) -> NSTextView? {
        if let reader = view as? NSTextView, reader.accessibilityIdentifier() == "capture-preview-text-body" { return reader }
        return view.subviews.lazy.compactMap { textReader(in: $0) }.first
    }
    private static func imageInputs(in view: NSView) -> [CaptureZoomInteractionView] {
        (view as? CaptureZoomInteractionView).map { [$0] } ?? view.subviews.flatMap { imageInputs(in: $0) }
    }
    private static func imageRecipient(_ surface: CaptureZoomInteractionView, in window: NSWindow) -> (CGPoint, Bool) {
        let visible = surface.visibleRect.intersection(surface.bounds)
        guard surface.window === window, !visible.isNull, !visible.isEmpty,
              visible.minX.isFinite, visible.minY.isFinite, visible.maxX.isFinite, visible.maxY.isFinite else {
            return (.zero, false)
        }
        let point = surface.convert(CGPoint(x: visible.midX, y: visible.midY), to: nil)
        guard let root = window.contentView else { return (point, false) }
        let hitPoint = root.superview.map { $0.convert(point, from: nil) } ?? point
        return (point, root.hitTest(hitPoint) === surface)
    }
    private static func imageInput(in view: NSView, window: NSWindow, zoom: CaptureZoomState) -> CaptureZoomInteractionView? {
        imageInputs(in: view).first {
            $0.window === window && $0.zoom === zoom && !$0.isHiddenOrHasHiddenAncestor
                && $0.visibleRect.width > 1 && $0.visibleRect.height > 1 && imageRecipient($0, in: window).1
        }
    }
    private static func imageDiagnostics(in view: NSView, window: NSWindow, zoom: CaptureZoomState) -> [[String: Any]] {
        imageInputs(in: view).map { surface in
            let recipient = imageRecipient(surface, in: window)
            return ["windowMatches": surface.window === window, "zoomOwnerMatches": surface.zoom === zoom,
                    "hidden": surface.isHiddenOrHasHiddenAncestor, "bounds": NSStringFromRect(surface.bounds),
                    "visibleRect": NSStringFromRect(surface.visibleRect), "hitRecipient": recipient.1,
                    "pointInWindow": NSStringFromPoint(recipient.0), "appActive": NSApp.isActive,
                    "windowKey": window.isKeyWindow, "appKeyWindowMatches": NSApp.keyWindow === window]
        }
    }
    private struct ReadingAnchor {
        let character: Int
        let relativeY: CGFloat
    }
    private static func anchor(in reader: NSTextView, character: Int? = nil) -> ReadingAnchor? {
        NativeReaderGeometry.anchor(reader, character: character).map {
            ReadingAnchor(character: $0.0, relativeY: $0.1)
        }
    }
    private static func selectVisibleReadingSample(in reader: NSTextView) async -> Bool {
        guard let scroll = reader.enclosingScrollView,
              let storage = reader.textContentStorage?.textStorage, storage.length >= 24 else { return false }
        let clip = scroll.contentView
        var target = clip.bounds
        target.origin.y = max(0, (reader.bounds.height - target.height) * 0.5)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
        let point = CGPoint(x: reader.textContainerInset.width + 12, y: reader.visibleRect.midY)
        let index = reader.characterIndexForInsertion(at: point)
        guard index != NSNotFound, index > 0, index < storage.length else { return false }
        let selection = NSRange(location: index, length: min(24, storage.length - index))
        reader.setSelectedRange(selection)

        // TextKit estimates the full height until it has laid out this region.
        // Allow the native viewport to settle before timing the input, including
        // after navigation and changes to the coupled window preference.
        var previous: ReadingAnchor?
        var stableSamples = 0
        for _ in 0..<50 {
            await pause(20)
            scroll.layoutSubtreeIfNeeded()
            guard let current = anchor(in: reader) else { return false }
            if let previous, previous.character == current.character,
               abs(previous.relativeY - current.relativeY) <= 0.5 {
                stableSamples += 1
                if stableSamples >= 3 { return reader.selectedRange() == selection && clip.bounds.minY > 0 }
            } else {
                stableSamples = 0
            }
            previous = current
        }
        return false
    }

    private static func png(_ index: Int) throws -> Data {
        guard let context = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8,
            bytesPerRow: 3_200, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "ReadingPerformance", code: 1)
        }
        context.setFillColor(CGColor(red: 0.22, green: 0.35, blue: 0.55, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        context.setFillColor(CGColor(red: 0.9, green: 0.65, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 40, y: 40, width: CGFloat(80 + index * 7), height: 120))
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ReadingPerformance", code: 2)
        }
        return data
    }

    private static func run() async throws {
        check(percentile((1...30).map(Double.init), 0.95) == 29
              && percentile([], 0.95) == 0,
              "p95 uses the declared nearest-rank statistic, including small samples")
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("DaBin-ReadingPerformance-\(UUID())", isDirectory: true)
        let suite = "DaBin.ReadingPerformance.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let output = ProcessInfo.processInfo.environment["DABIN_PREVIEW_READING_QA_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("build/qa/preview-reading-performance", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let pasteboardOwner = ReadingPerformancePasteboardOwner()
        let board = pasteboardOwner.pasteboard
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite); try? files.removeItem(at: root) }
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let previews = PreviewService(store: store, defaults: defaults)
        let manualInput = InputService(store: store, stagingRoot: root.appendingPathComponent("Staging"))
        let settings = AutoCaptureSettings(defaults: defaults)
        settings.setClipboardEnabled(true); settings.setScreenshotsEnabled(false)
        var privatePasteboardReads = 0
        // These private-board arrivals model an external app. The preview
        // window stays key to exercise reading gestures during ingestion.
        let auto = AutoCaptureService(settings: settings, input: manualInput,
            pasteboardProvider: { privatePasteboardReads += 1; return board },
            sourceApplicationProvider: { AutoCaptureSourceApplication(name: "Fictional reading profile", bundleIdentifier: "invalid.example.dabin-reading-qa") },
            ownsClipboardInteraction: { false },
            pollInterval: 0.35)
        let workspace = WorkspaceZoomSettings(defaults: defaults)
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ReadingPerformanceNotifications()), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Reading profile must not copy to any system pasteboard") }),
            workspaceZoom: workspace, manualInput: manualInput, folderOpener: { _ in false })
        defer { auto.shutdown(); previews.shutdown(); state.shutdownNotificationPresentation(); state.focusSessions.shutdown(); store.cancelArchiveRepair() }
        let tail = "\nEND OF FICTIONAL READING PERFORMANCE TEXT."
        let paragraph = "Fictional local reading paragraph: preserve the selected words, current line, and complete captured content while resizing this desktop preview.\n"
        let text = String(String(repeating: paragraph, count: 1_100).prefix(128 * 1_024 - tail.count)) + tail
        let textCapture = try store.capture(text: text)[0]
        let imageCapture = try await store.importData(png(0), filename: "Fictional-reading-profile.png")
        let initialIDs = Set(store.captures.map(\.id))
        guard let screen = NSScreen.screens.first else { throw NSError(domain: "ReadingPerformance", code: 3,
            userInfo: [NSLocalizedDescriptionKey: "A native display is required for the real controller profile"]) }
        let controller = CornerController(state: state, input: manualInput, placementDefaults: defaults,
            theme: ThemeSettings(defaults: defaults, systemDarkMode: false),
            animateRobotTransitions: false, robotReduceMotion: { true })
        controller.startWindowObservation()
        defer { controller.shutdown() }
        let resizePreview = state.onCapturePreviewZoomChanged
        var ownerRequests = 0
        var lastOwnerChange: CapturePreviewZoomChange?
        state.onCapturePreviewZoomChanged = { id, change in
            ownerRequests += 1; lastOwnerChange = change; resizePreview?(id, change)
        }
        var committedIDs = Set<UUID>(), captureErrors: [String] = []
        auto.onCommitted = { action in committedIDs.formUnion(action.captures.map(\.id)); state.didAutoCapture(action.captures) }
        auto.onFailure = { captureErrors.append($0) }
        controller.reveal(on: screen, corner: .topRight)
        let warmStarted = ProcessInfo.processInfo.systemUptime
        state.openCapture(textCapture.id); controller.showBoard(immediate: true)
        for _ in 0..<100 {
            controller.board.contentView?.layoutSubtreeIfNeeded()
            if textReader(in: controller.captureHostingView)?.string == text { break }
            await pause(30)
        }
        let warmMilliseconds = (ProcessInfo.processInfo.systemUptime - warmStarted) * 1_000
        check(textReader(in: controller.captureHostingView)?.string == text, "The full 128 KiB text is mounted before profiling")
        await pause(400)
        auto.start()
        check(auto.isRunning && auto.isClipboardRunning && !auto.isScreenshotsRunning && !settings.isScreenshotsEnabled,
            "The real .35s clipboard poller starts against only the private pasteboard; screenshots stay off")

        var phase = "idle", intervals: [Double] = [], zoomIntervals: [Double] = []
        var intervalsByPhase: [String: [Double]] = [:]
        var resourceSamples: [[String: Any]] = []
        var lastTick = ProcessInfo.processInfo.systemUptime, lastResource = lastTick
        let maximumSamples = 10_000
        let baselineRSS = rss(), startingCPU = cpuSeconds(), started = lastTick
        var peakRSS = baselineRSS, writes = 0
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in MainActor.assumeIsolated {
            let now = ProcessInfo.processInfo.systemUptime, elapsed = (now - lastTick) * 1_000
            lastTick = now
            if intervals.count < maximumSamples {
                intervals.append(elapsed); intervalsByPhase[phase, default: []].append(elapsed)
                if phase.hasPrefix("zoom") { zoomIntervals.append(elapsed) }
            }
            if now - lastResource >= 0.25 {
                lastResource = now
                let memory = rss(); peakRSS = max(peakRSS, memory)
                if resourceSamples.count < 512 {
                    resourceSamples.append(["elapsedSeconds": now - started, "rssBytes": memory,
                        "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
                        "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled])
                }
            }
        } }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let arrivals = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated {
            let board = pasteboardOwner.pasteboard
            do {
                board.clearContents()
                let accepted = writes.isMultiple(of: 2)
                    ? board.setString("Fictional profile receipt \(writes), isolated live clipboard input.", forType: .string)
                    : board.setData(try png(writes), forType: .png)
                check(accepted, "Fictional arrival \(writes) reaches the private pasteboard")
                if accepted { writes += 1 }
            } catch { captureErrors.append("Fixture pasteboard write failed: \(error)") }
        } }
        RunLoop.main.add(arrivals, forMode: .common)
        defer { arrivals.invalidate() }

        var measurements: [[String: Any]] = []
        var imageInputDiagnostics: [[String: Any]] = []
        var inputTimes: [Double] = [], navigationTimes: [Double] = []
        var expectedPreviewSession: CapturePreviewWindowSession?
        func measure(_ label: String, zoom: CaptureZoomState, change: () -> Void) async {
            let reader = textReader(in: controller.captureHostingView)
            let oldAnchor = reader.flatMap { anchor(in: $0) }
            if reader != nil {
                check(oldAnchor != nil, "The actual native TextKit2 reader has a visible character anchor before each text input")
            }
            let oldSelection = reader?.selectedRange()
            let oldIdentity = reader.map(ObjectIdentifier.init)
            let beforeOwner = ownerRequests, factor = workspace.factor
            // Own the expected baseline independently of the controller's
            // pending queue. Clamped growth must still reverse to this frame.
            if zoom.isEnabled && workspace.resizeWindowWithZoom, let id = state.selectedCapture?.id {
                if expectedPreviewSession?.captureID != id || zoom.mode == .fit {
                    expectedPreviewSession = CapturePreviewWindowSession(captureID: id, frame: controller.board.frame,
                                                                          relativeScale: zoom.relativeWindowScale)
                }
            } else { expectedPreviewSession = nil }
            let beforeFrameApplications = controller.boardFrameApplicationCount
            let phasePrefix = zoom.isEnabled ? "zoom " : "fixed text "
            let oldScale = zoom.scale
            phase = phasePrefix + label
            let before = ProcessInfo.processInfo.systemUptime
            change()
            let changed = ProcessInfo.processInfo.systemUptime
            controller.board.contentView?.layoutSubtreeIfNeeded()
            let firstLayout = ProcessInfo.processInfo.systemUptime
            await pause(1)
            let resumed = ProcessInfo.processInfo.systemUptime
            controller.board.contentView?.layoutSubtreeIfNeeded()
            let completed = ProcessInfo.processInfo.systemUptime
            check(!WorkspaceZoomWindowRendering.hasPendingFrame(for: controller.board),
                "\(label) input-to-layout measurement includes its completed native preview frame")
            let continuousFrameExpected = zoom.isEnabled && workspace.resizeWindowWithZoom && lastOwnerChange?.isContinuous == true
            let expectedFrame = continuousFrameExpected
                ? expectedPreviewSession?.frame(relativeScale: zoom.relativeWindowScale, visible: screen.visibleFrame) : nil
            func frameMatches(_ expected: CGRect) -> Bool {
                let actual = controller.board.frame
                // AppKit outward-rounds native window frames to whole points.
                let tolerance: CGFloat = 1.000_001
                return abs(actual.minX - expected.minX) <= tolerance && abs(actual.minY - expected.minY) <= tolerance
                    && abs(actual.width - expected.width) <= tolerance && abs(actual.height - expected.height) <= tolerance
            }
            if continuousFrameExpected {
                check(expectedFrame.map(frameMatches) == true,
                    "\(label) reaches its independently predicted native frame before the input stopwatch ends, not merely a drained queue")
            }
            let milliseconds = (completed - before) * 1_000
            if zoom.isEnabled { inputTimes.append(milliseconds) }
            let currentRSS = rss()
            peakRSS = max(peakRSS, currentRSS)
            var entry: [String: Any] = ["operation": label, "milliseconds": milliseconds,
                "coupled": workspace.resizeWindowWithZoom, "ownerRequests": ownerRequests - beforeOwner,
                "workspaceFactorBefore": factor, "workspaceFactorAfter": workspace.factor,
                "previewScale": zoom.scale, "rssBytes": currentRSS,
                "changeMilliseconds": (changed - before) * 1_000,
                "firstLayoutMilliseconds": (firstLayout - changed) * 1_000,
                "schedulingWaitMilliseconds": (resumed - firstLayout) * 1_000,
                "secondLayoutMilliseconds": (completed - resumed) * 1_000]
            entry["continuousFrameExpected"] = continuousFrameExpected
            entry["nativeFrameAtCompletion"] = NSStringFromRect(controller.board.frame)
            entry["nativeFrameApplications"] = controller.boardFrameApplicationCount - beforeFrameApplications
            if let expectedFrame { entry["expectedNativeFrame"] = NSStringFromRect(expectedFrame) }
            if zoom.isEnabled {
                check(ownerRequests == beforeOwner + 1 && workspace.factor == factor,
                    "\(label) has exactly one preview owner and never changes workspace scale")
            } else {
                check(ownerRequests == beforeOwner && workspace.factor == factor && zoom.scale == oldScale,
                    "\(label) leaves the fixed text reader and the workspace at the original scale")
            }
            if let oldAnchor, let oldSelection, let oldIdentity {
                let current = textReader(in: controller.captureHostingView)
                let newAnchor = current.flatMap { anchor(in: $0, character: oldAnchor.character) }
                entry["readerRetained"] = current.map(ObjectIdentifier.init) == oldIdentity
                entry["selectionRetained"] = current?.selectedRange() == oldSelection
                entry["anchorCharacter"] = oldAnchor.character
                entry["anchorRelativeYBefore"] = oldAnchor.relativeY
                entry["anchorRelativeYAfter"] = newAnchor?.relativeY ?? -1_000_000
                check(current.map(ObjectIdentifier.init) == oldIdentity && current?.selectedRange() == oldSelection,
                    "\(label) retains the native text view and selected text")
                check(newAnchor.map { abs($0.relativeY - oldAnchor.relativeY) <= 2 } == true,
                    "\(label) retains the visible text character within two points")
            }
            // Deferred coupled layout belongs to this zoom too. Retain its
            // timer intervals without extending the input-to-layout stopwatch.
            phase = phasePrefix + "settling " + label
            let settlingStarted = ProcessInfo.processInfo.systemUptime
            await pause(100)
            controller.board.contentView?.layoutSubtreeIfNeeded()
            phase = "validation"
            if let expectedFrame {
                check(frameMatches(expectedFrame), "\(label) retains its completed native frame after deferred layout settles")
                entry["nativeFrameAfterSettle"] = NSStringFromRect(controller.board.frame)
            }
            if let oldAnchor, let oldSelection, let oldIdentity {
                let current = textReader(in: controller.captureHostingView)
                let settledAnchor = current.flatMap { anchor(in: $0, character: oldAnchor.character) }
                entry["postSettleReaderRetained"] = current.map(ObjectIdentifier.init) == oldIdentity
                entry["postSettleSelectionRetained"] = current?.selectedRange() == oldSelection
                entry["postSettleAnchorRelativeY"] = settledAnchor?.relativeY ?? -1_000_000
                entry["postSettleDelayMilliseconds"] = 100
                entry["postSettleActualMilliseconds"] = (ProcessInfo.processInfo.systemUptime - settlingStarted) * 1_000
                check(current.map(ObjectIdentifier.init) == oldIdentity && current?.selectedRange() == oldSelection,
                    "\(label) retains the native reader and selected text after deferred coupled layout settles")
                check(settledAnchor.map { abs($0.relativeY - oldAnchor.relativeY) <= 2 } == true,
                    "\(label) retains the visible character after deferred coupled layout settles")
            }
            measurements.append(entry)
        }

        var cycle = 0, imageCycles = 0
        while (ProcessInfo.processInfo.systemUptime - started < 30 || cycle < 10)
            && ProcessInfo.processInfo.systemUptime - started < 90 {
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            if cycle < 10 && elapsed >= Double(cycle) * 3 {
                phase = "navigation"
                let navigationStarted = ProcessInfo.processInfo.systemUptime
                if state.route != .detail || state.selectedCapture?.id != textCapture.id { state.openCapture(textCapture.id) }
                controller.board.contentView?.layoutSubtreeIfNeeded(); await pause(60)
                navigationTimes.append((ProcessInfo.processInfo.systemUptime - navigationStarted) * 1_000)
                workspace.resizeWindowWithZoom = cycle >= 5
                if let reader = textReader(in: controller.captureHostingView) {
                    let selectionReady = await selectVisibleReadingSample(in: reader)
                    check(selectionReady, "The native reader has a settled mid-document selection before cycle \(cycle)")
                } else { check(false, "Text cycle \(cycle) has its actual native reading view") }
                let zoom = state.captureZoomState(for: textCapture)
                let point = CGPoint(x: zoom.viewportSize.width * 0.5, y: zoom.viewportSize.height * 0.5)
                await measure("text-in-\(cycle)", zoom: zoom) { zoom.zoom(by: 1.25, anchor: point) }
                await measure("text-out-\(cycle)", zoom: zoom) { zoom.zoom(by: 0.8, anchor: point) }

                if cycle.isMultiple(of: 2) {
                    phase = "navigation"
                    let beforeImage = ProcessInfo.processInfo.systemUptime
                    state.openCapture(imageCapture.id)
                    let imageZoom = state.captureZoomState(for: imageCapture)
                    for _ in 0..<40 where imageInput(in: controller.captureHostingView, window: controller.board, zoom: imageZoom) == nil {
                        controller.board.contentView?.layoutSubtreeIfNeeded()
                        await pause(20)
                    }
                    navigationTimes.append((ProcessInfo.processInfo.systemUptime - beforeImage) * 1_000)
                    NSApp.activate(ignoringOtherApps: true)
                    controller.board.makeKeyAndOrderFront(nil)
                    for _ in 0..<100 where !NSApp.isActive || !controller.board.isKeyWindow {
                        await pause(10)
                    }
                    imageInputDiagnostics.append(["cycle": imageCycles,
                        "appActive": NSApp.isActive, "windowKey": controller.board.isKeyWindow,
                        "appKeyWindowMatches": NSApp.keyWindow === controller.board,
                        "navigationBlocked": state.isWorkspaceInputBlocked,
                        "surfaces": imageDiagnostics(in: controller.captureHostingView, window: controller.board, zoom: imageZoom)])
                    check(NSApp.isActive && controller.board.isKeyWindow && NSApp.keyWindow === controller.board,
                        "Image cycle \(imageCycles) has an active application and actual own-process key window")
                    if NSApp.isActive && controller.board.isKeyWindow && NSApp.keyWindow === controller.board,
                       let surface = imageInput(in: controller.captureHostingView, window: controller.board, zoom: imageZoom) {
                        // Thirty actual scale changes keep the performance budget comparable.
                        // The blocked text attempts are measured separately.
                        for attempt in 0..<3 {
                            let center = imageRecipient(surface, in: controller.board).0
                            let beforePinch = imageZoom.scale
                            await measure("image-pinch-\(imageCycles)-\(attempt)", zoom: imageZoom) {
                                surface.magnify(with: ReadingPerformancePinch(window: controller.board, point: center,
                                    phase: .began, magnification: 0.25))
                                surface.magnify(with: ReadingPerformancePinch(window: controller.board, point: center,
                                    phase: .ended, magnification: 0))
                            }
                            check(imageZoom.scale > beforePinch && controller.captureHostingView.workspaceInput.owner == nil,
                                "Image cycle \(imageCycles) changes the real preview scale and releases its native child owner")
                            await measure("image-fit-\(imageCycles)-\(attempt)", zoom: imageZoom) { imageZoom.fitToScreen() }
                            await pause(Int((CornerController.filterResizeDuration + 0.1) * 1_000))
                        }
                    } else { check(false, "Image cycle \(imageCycles) mounts its real native pinch surface") }
                    state.back(); await pause(80)
                    check(state.selectedCapture?.id == textCapture.id && state.route == .detail,
                        "Image Back restores the existing text reading visit")
                    imageCycles += 1
                }
                cycle += 1
            }
            phase = "idle"
            await pause(20)
        }
        arrivals.invalidate(); phase = "final capture drain"
        for _ in 0..<100 where committedIDs.count < writes { await pause(30) }
        auto.shutdown()
        await pause(700)
        timer.invalidate()
        let runSeconds = ProcessInfo.processInfo.systemUptime - started
        let settledRSS = rss(), cpu = cpuSeconds() - startingCPU
        peakRSS = max(peakRSS, settledRSS)
        let p95Input = percentile(inputTimes, 0.95), p95Zoom = percentile(zoomIntervals, 0.95)
        check(cycle == 10 && imageCycles == 5, "The bounded profile completes ten text cycles and five image cycles")
        check(inputTimes.count == 30 && !zoomIntervals.isEmpty, "Every expected preview input and native run-loop samples are measured")
        check(p95Input <= 50, "Synthetic preview input-to-layout p95 \(p95Input) ms exceeds the unchanged 50 ms budget")
        check(p95Zoom <= 33, "Active zoom native main-runloop p95 \(p95Zoom) ms exceeds the unchanged 33 ms budget")
        check(writes >= 10 && committedIDs.count == writes && captureErrors.isEmpty,
            "Every fictional private clipboard arrival commits once without a capture error")
        check(Set(store.captures.map(\.id)) == initialIDs.union(committedIDs), "Preview reading and real polling retain every generated capture")
        check(privatePasteboardReads > writes && !auto.isRunning && !auto.isScreenshotsRunning,
            "The actual poller reads only its injected private board and fully stops")
        let reopened = try CaptureStore(root: root, repairArchiveOnOpen: false)
        defer { reopened.cancelArchiveRepair() }
        check(Set(reopened.captures.map(\.id)) == Set(store.captures.map(\.id)), "All fictional arrivals remain durable after repository reopen")
        let phaseMetrics = intervalsByPhase.keys.sorted().map { name -> [String: Any] in
            let values = intervalsByPhase[name] ?? []
            return ["phase": name, "count": values.count, "p95Milliseconds": percentile(values, 0.95), "maximumMilliseconds": values.max() ?? 0]
        }
        let report: [String: Any] = [
            "percentileMethod": "nearest-rank: ceil(p * count) - 1",
            "workload": "128KiB complete native text, real controller, private-pasteboard AutoCaptureService, generated image",
            "durationSeconds": runSeconds, "requestedDurationSeconds": 30, "textUTF8Bytes": text.utf8.count,
            "textUTF16Length": (text as NSString).length, "warmTextOpenMilliseconds": warmMilliseconds,
            "textCycles": cycle, "imageCycles": imageCycles, "inputSamples": inputTimes.count, "blockedTextSamples": measurements.count - inputTimes.count,
            "inputToLayoutP95Milliseconds": p95Input, "inputToLayoutMaximumMilliseconds": inputTimes.max() ?? 0,
            "steadyZoomTimerP95Milliseconds": p95Zoom, "wholeRunTimerP95Milliseconds": percentile(intervals, 0.95),
            "activeZoomTimerSamples": zoomIntervals.count,
            "wholeRunTimerMaximumMilliseconds": intervals.max() ?? 0, "timerSamples": intervals.count,
            "timerIntervalsByPhase": phaseMetrics, "inputs": measurements, "ownerRequests": ownerRequests,
            "imageInputDiagnostics": imageInputDiagnostics,
            "navigationP95Milliseconds": percentile(navigationTimes, 0.95), "navigationMilliseconds": navigationTimes,
            "rssBaselineBytes": baselineRSS, "rssPeakBytes": peakRSS, "rssSettledBytes": settledRSS,
            "rssSettledGrowthBytes": Int64(settledRSS) - Int64(baselineRSS), "resourceSamples": resourceSamples,
            "processCPUSeconds": cpu, "processCPUPercentOneCore": cpu / max(0.001, runSeconds) * 100,
            "privatePasteboardWrites": writes, "privatePasteboardReads": privatePasteboardReads,
            "automaticCommittedCaptures": committedIDs.count, "captureErrors": captureErrors,
            "pollIntervalSeconds": 0.35, "screenshotsEnabled": settings.isScreenshotsEnabled,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "processors": ProcessInfo.processInfo.processorCount, "physicalMemoryBytes": ProcessInfo.processInfo.physicalMemory,
            "backingScale": controller.board.backingScaleFactor,
            "performanceGates": ["inputToLayoutP95MaximumMilliseconds": 50, "steadyZoomTimerP95MaximumMilliseconds": 33,
                "passed": inputTimes.count == 30 && !zoomIntervals.isEmpty && p95Input <= 50 && p95Zoom <= 33],
            "checks": checks, "failures": failures,
            "limitations": ["Synthetic window-local input; no physical driver or input-to-display timestamps",
                "Input timing includes two native layout flushes around a1ms scheduling yield; intentional discrete animation completion is awaited separately",
                "Native run-loop phase labels describe callback delivery and may include preceding operations",
                "Navigation durations include explicit settling waits and readiness polling; they are not input-to-display measurements",
                "128KiB text is a bounded diagnostic corpus, not unlimited-document certification",
                "RSS includes generated captures, preview caches, native text layout and bounded measurement arrays",
                "Power/thermal readings are provenance; this is not a lowest-supported-Mac or battery-energy validation"]]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("performance.json"))
        print("Preview reading profile: \(checks) checks, \(inputTimes.count) inputs, \(writes) private-board arrivals; input p95 \(p95Input) ms, zoom runloop p95 \(p95Zoom) ms; report: \(output.path)")
        if !failures.isEmpty { throw NSError(domain: "ReadingPerformance", code: 4,
            userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "; ")]) }
    }
}
