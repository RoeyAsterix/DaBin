// Standalone QA-core probe. Never construct the default CaptureStore or AppDelegate.
// Compiled by release_performance.py, not part of the shipped application.
import AppKit
import Darwin
import CoreData
import Foundation

@MainActor private final class PerformanceNotifications: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .allowed }
    func requestAuthorization() async throws -> Bool { throw ProbeFailure("Unexpected notification permission request") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { throw ProbeFailure("Unexpected notification scheduling") }
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}
private struct ProbeFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
private final class PerformanceWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PerformanceCountingDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var depth = 0
    private var writes = 0
    private func begin() { lock.lock(); if depth == 0 { writes += 1 }; depth += 1 }
    private func end() { depth -= 1; lock.unlock() }
    override func set(_ value: Any?, forKey key: String) {
        begin(); defer { end() }; super.set(value, forKey: key)
    }
    override func removeObject(forKey key: String) {
        begin(); defer { end() }; super.removeObject(forKey: key)
    }
    override func set(_ value: Bool, forKey key: String) {
        begin(); defer { end() }; super.set(value, forKey: key)
    }
    override func set(_ value: Int, forKey key: String) {
        begin(); defer { end() }; super.set(value, forKey: key)
    }
    override func set(_ value: Float, forKey key: String) {
        begin(); defer { end() }; super.set(value, forKey: key)
    }
    override func set(_ value: Double, forKey key: String) {
        begin(); defer { end() }; super.set(value, forKey: key)
    }
    override func set(_ value: URL?, forKey key: String) {
        begin(); defer { end() }; super.set(value, forKey: key)
    }
    var mutationCount: Int { lock.lock(); defer { lock.unlock() }; return writes }
}
@MainActor private final class PerformanceIdleCounters {
    var providerCalls = 0
    var captureCallbacks = 0
    var failures = 0
    var metadataSaves = 0
    var activationEvents = 0
}

@main @MainActor private final class ReleasePerformanceProbe: NSObject, NSApplicationDelegate {
    private var exitCode: Int32 = 0
    private var token = ""
    private var samples: [[String: Any]] = []
    private var settings: [String: Any] = [:]
    static func main() {
        let app = NSApplication.shared
        let delegate = ReleasePerformanceProbe()
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.exitCode)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await run() }
            catch { exitCode = 1; emit(["event": "error", "error": String(describing: error)]) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private func emit(_ fields: [String: Any]) {
        var value = fields
        value["token"] = token; value["pid"] = ProcessInfo.processInfo.processIdentifier
        value["monotonicSeconds"] = ProcessInfo.processInfo.systemUptime
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        print(line); fflush(stdout)
    }
    private func integer(_ key: String) throws -> Int {
        guard let value = settings[key] as? Int, value > 0 else { throw ProbeFailure("Missing positive setting: \(key)") }
        return value
    }
    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    private func resourceSample() throws -> [String: Any] {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw ProbeFailure("getrusage failed") }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS, info.phys_footprint > 0, info.resident_size > 0,
              usage.ru_maxrss > 0 else { throw ProbeFailure("Physical memory counters unavailable") }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let value: [String: Any] = ["monotonicSeconds": ProcessInfo.processInfo.systemUptime,
            "cpuSeconds": cpu, "residentBytes": info.resident_size, "footprintBytes": info.phys_footprint,
            "peakResidentBytes": usage.ru_maxrss, "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled]
        samples.append(value)
        return value
    }
    /// The coordinator's own Auto Capture stays disabled: it owns the general
    /// clipboard. This additional service measures only injected private-board
    /// polling, not enabled coordinator/presenter or screenshot integration.
    private func privateClipboardIdle(store: CaptureStore, records: Int) async throws -> [String: Any] {
        let domain = "com.dabin.release-performance.clipboard." + UUID().uuidString
        guard let defaults = PerformanceCountingDefaults(suiteName: domain) else {
            throw ProbeFailure("Private clipboard preferences unavailable")
        }
        let board = NSPasteboard(name: .init(domain))
        defer { defaults.removePersistentDomain(forName: domain); board.releaseGlobally() }
        defaults.set(true, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.clipboardEnabledKey)
        defaults.set(false, forKey: AutoCaptureSettings.screenshotsEnabledKey)
        defaults.set(false, forKey: AutoCaptureSettings.pausedKey)
        // Positive control for the exact public mutation counter used below.
        func calibrate(_ label: String, _ work: () -> Void) throws {
            let before = defaults.mutationCount
            work()
            guard defaults.mutationCount == before + 1 else { throw ProbeFailure("Preference counter calibration failed: " + label) }
        }
        let calibrationKey = "measurement-calibration"
        try calibrate("string") { defaults.set("fixture", forKey: calibrationKey) }
        try calibrate("data") { defaults.set(Data([0x44]), forKey: calibrationKey) }
        try calibrate("array") { defaults.set(["fixture"], forKey: calibrationKey) }
        try calibrate("bool") { defaults.set(true, forKey: calibrationKey) }
        try calibrate("integer") { defaults.set(1, forKey: calibrationKey) }
        try calibrate("float") { defaults.set(Float(1.25), forKey: calibrationKey) }
        try calibrate("double") { defaults.set(Double(1.25), forKey: calibrationKey) }
        try calibrate("URL") { defaults.set(URL(fileURLWithPath: "/private/synthetic-unused"), forKey: calibrationKey) }
        try calibrate("remove") { defaults.removeObject(forKey: calibrationKey) }
        board.clearContents()
        guard board.setString("Private synthetic idle fixture", forType: .string) else { throw ProbeFailure("Private clipboard seed failed") }
        let stableChangeCount = board.changeCount
        let counters = PerformanceIdleCounters()
        let input = InputService(store: store)
        let service = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: input,
            pasteboardProvider: { counters.providerCalls += 1; return board }, sourceApplicationProvider: { nil })
        service.onCommitted = { _ in counters.captureCallbacks += 1 }
        service.onFailure = { _ in counters.failures += 1 }
        defer { service.shutdown() }
        service.start()
        let cooldownStart = ProcessInfo.processInfo.systemUptime
        try await pause(20)
        let cooldownElapsed = ProcessInfo.processInfo.systemUptime - cooldownStart
        guard service.isRunning, service.isClipboardRunning, !service.isScreenshotsRunning,
              service.settings.isEnabled, !service.settings.isPaused, !input.isBusy,
              board.changeCount == stableChangeCount, store.captures.count == records else {
            throw ProbeFailure("Private clipboard idle setup did not settle")
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func semanticIdentity() throws -> Data {
            try encoder.encode((store.captures + store.trashedCaptures).map(CaptureSnapshot.init).sorted { $0.id.uuidString < $1.id.uuidString })
        }
        let beforeIdentity = try semanticIdentity()
        let providerStart = counters.providerCalls, mutationStart = defaults.mutationCount
        let capturesStart = counters.captureCallbacks, failuresStart = counters.failures
        let saves = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextDidSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { counters.metadataSaves += 1 }
        }
        let activations = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { _ in MainActor.assumeIsolated { counters.activationEvents += 1 } }
        defer { NotificationCenter.default.removeObserver(saves); NSWorkspace.shared.notificationCenter.removeObserver(activations) }
        var observed = [try resourceSample()]
        var pollCounts = [0]
        for _ in 0..<120 {
            try await pause(1)
            guard service.isRunning, service.isClipboardRunning, !service.isScreenshotsRunning,
                  service.settings.isEnabled, !service.settings.isPaused, !input.isBusy,
                  board.changeCount == stableChangeCount, store.captures.count == records else {
                throw ProbeFailure("Private clipboard polling or isolation changed")
            }
            observed.append(try resourceSample())
            pollCounts.append(counters.providerCalls - providerStart)
        }
        let mutations = defaults.mutationCount - mutationStart
        let captureCallbacks = counters.captureCallbacks - capturesStart
        let failures = counters.failures - failuresStart
        let identityUnchanged = try semanticIdentity() == beforeIdentity
        guard mutations == 0, counters.metadataSaves == 0, captureCallbacks == 0, failures == 0,
              identityUnchanged else { throw ProbeFailure("Stable private clipboard changed model/preferences or reported failure") }
        // Stop outside measurement and prove that the actual timer stays stopped.
        service.shutdown()
        let stoppedCalls = counters.providerCalls
        try await pause(0.8)
        guard !service.isRunning, !input.isBusy, counters.providerCalls == stoppedCalls else {
            throw ProbeFailure("Private clipboard polling continued after shutdown")
        }
        return ["status": "complete", "scope": "private-clipboard-service-component",
            "records": records, "pollIntervalSeconds": 0.35, "cooldownSeconds": cooldownElapsed,
            "samples": observed, "providerCallsBySample": pollCounts,
            "privatePasteboard": true, "stableChangeCount": true, "screenshotsEnabled": false,
            "coordinatorAutoCaptureEnabled": false, "metadataUnchanged": identityUnchanged,
            "preferenceMutations": mutations, "preferenceCounterCalibrated": true, "metadataSaveCount": counters.metadataSaves,
            "captureCallbacks": captureCallbacks, "serviceErrors": failures,
            "activationEvents": counters.activationEvents, "shutdownVerified": true]
    }

    private func uuid(_ index: Int, seed: Int) -> UUID {
        UUID(uuidString: String(format: "%08x-0000-4000-8000-%012x", seed, index + 1))!
    }
    private func png() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 320 * 4, bitsPerPixel: 32),
              let bytes = bitmap.bitmapData else { throw ProbeFailure("PNG fixture allocation failed") }
        for y in 0..<200 { for x in 0..<320 {
            let offset = y * bitmap.bytesPerRow + x * 4
            bytes[offset] = UInt8(x % 256); bytes[offset + 1] = UInt8(y % 256)
            bytes[offset + 2] = 128; bytes[offset + 3] = 255
        } }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ProbeFailure("PNG fixture encoding failed") }
        return data
    }
    private func seed(root: URL, records: Int, seed: Int, epoch: Int) throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw ProbeFailure("Refusing to seed an existing archive") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let image = try png()
        var captures: [Capture] = []
        for index in 0..<records {
            let id = uuid(index, seed: seed)
            let cohort = String(format: "cohort%03d", index % 97)
            let text = "Synthetic performance \(cohort) record \(index). " + String(repeating: "Fictional content only. ", count: 12)
            let kind: CaptureKind = [.text, .task, .link, .image, .document][index % 5]
            var relative: String?
            var filename: String?
            var thumbnail: String?
            if kind == .image || kind == .document {
                filename = kind == .image ? "fixture.png" : "fixture.txt"
                relative = "Originals/\(id.uuidString)/\(filename!)"
                let url = root.appendingPathComponent(relative!)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (kind == .image ? image : Data(text.utf8)).write(to: url)
                thumbnail = "Previews/\(id.uuidString)/thumbnail.png"
                let preview = root.appendingPathComponent(thumbnail!)
                try FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
                try image.write(to: preview)
            }
            let capture = Capture(id: id, capturedAt: Date(timeIntervalSince1970: Double(epoch - index * 60)),
                timeZone: TimeZone(secondsFromGMT: 0)!, kind: kind,
                originalURL: kind == .link ? "https://example.invalid/fixture/\(index)" : nil,
                originalText: text, attachmentRelativePath: relative, originalFilename: filename,
                title: "Synthetic \(cohort) \(index)")
            capture.projectName = index % 3 == 0 ? "Alpha" : "Beta"
            capture.previewState = "ready"; capture.thumbnailRelativePath = thumbnail
            capture.contentIndexState = "ready"; capture.contentIndexVersion = ContentIndexService.currentVersion
            capture.indexedText = text
            captures.append(capture)
        }
        // Capture's normal initializer stamps creation time. Normalize only this
        // synthetic snapshot before saving so input bytes are reproducible.
        let encoded = try JSONEncoder().encode(captures.map(CaptureSnapshot.init))
        var values = try JSONSerialization.jsonObject(with: encoded) as! [[String: Any]]
        for index in values.indices {
            values[index]["createdAt"] = values[index]["capturedAt"]
            values[index]["updatedAt"] = values[index]["capturedAt"]
        }
        let stable = try JSONDecoder().decode([CaptureSnapshot].self, from: JSONSerialization.data(withJSONObject: values))
        try CaptureRepository(root: root).save(stable.map(Capture.init(snapshot:)))
        emit(["event": "seeded", "records": records, "seed": seed])
    }
    private func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let requestPath = env["DABIN_RELEASE_PERF_REQUEST"], let expectedToken = env["DABIN_RELEASE_PERF_TOKEN"],
              expectedToken.count == 32 else { throw ProbeFailure("Owned request/token required; no default archive fallback") }
        let requestURL = URL(fileURLWithPath: requestPath).standardizedFileURL
        let request = try JSONSerialization.jsonObject(with: Data(contentsOf: requestURL)) as! [String: Any]
        guard request["token"] as? String == expectedToken, request["protocol"] as? Int == 1,
              let operation = request["operation"] as? String,
              let rootPath = request["archive"] as? String,
              let configured = request["settings"] as? [String: Any] else { throw ProbeFailure("Invalid owned request") }
        token = expectedToken; settings = configured
        let owner = requestURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: rootPath).standardizedFileURL
        guard owner.lastPathComponent.hasPrefix("dabin-release-perf-"),
              root.deletingLastPathComponent().resolvingSymlinksInPath() == owner,
              root.lastPathComponent.hasPrefix("synthetic-"),
              !((try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false),
              let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: owner.appendingPathComponent("owner.json"))) as? [String: Any],
              marker["token"] as? String == token else { throw ProbeFailure("Archive is outside the owned synthetic directory") }
        let records = try integer("records"), seedValue = try integer("seed")
        guard records == 5_000 || records == 10_000 else { throw ProbeFailure("Unsupported fixture size") }
        if operation == "seed" { try seed(root: root, records: records, seed: seedValue, epoch: integer("epochSeconds")); return }
        guard ["launch", "measure", "hold"].contains(operation) else { throw ProbeFailure("Unsupported operation") }
        let domain = "com.dabin.release-performance." + token + "." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: domain) else { throw ProbeFailure("Isolated preferences unavailable") }
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(false, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(false, forKey: AutoCaptureSettings.clipboardEnabledKey)
        defaults.set(false, forKey: AutoCaptureSettings.screenshotsEnabledKey)
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        guard store.captures.count == records, store.captures.allSatisfy({ $0.id == uuid(Int($0.title.split(separator: " ").last!)!, seed: seedValue) }) else {
            throw ProbeFailure("Synthetic archive identity/count mismatch")
        }
        let coordinator = ApplicationCoordinator(store: store, defaults: defaults,
            notificationClient: PerformanceNotifications(), applicationEvents: NotificationCenter(), workspaceEvents: NotificationCenter())
        defer { coordinator.shutdown() }
        coordinator.start(installMenu: false, installStatusItem: false, pointerPosition: { NSPoint(x: -100_000, y: -100_000) })
        guard !coordinator.autoCapture.settings.isEnabled else { throw ProbeFailure("Capture unexpectedly enabled") }
        var window: PerformanceWindow?
        func makeBoard() {
            coordinator.state.openLibrary(); coordinator.state.navigateProject("Alpha")
            let hosting = DailyCaptureHostingView(state: coordinator.state, theme: coordinator.theme)
            let frame = RobotAppFrameView(contentView: hosting)
            let fixture = PerformanceWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 940, height: 750),
                styleMask: [.borderless], backing: .buffered, defer: false)
            fixture.isReleasedWhenClosed = false; fixture.sharingType = .none
            fixture.contentView = frame; frame.autoresizingMask = [.width, .height]
            fixture.orderFront(nil); frame.setVisible(true); coordinator.state.isBoardVisible = true
            frame.layoutSubtreeIfNeeded(); frame.displayIfNeeded(); window = fixture
        }
        func closeBoard() {
            (window?.contentView as? RobotAppFrameView)?.setVisible(false)
            coordinator.state.isBoardVisible = false
            window?.orderOut(nil); window?.contentView = nil; window?.close(); window = nil
        }
        defer { closeBoard() }
        makeBoard()
        guard window?.contentView?.bounds.width ?? 0 > 0, !NSApp.isActive, NSApp.keyWindow == nil else {
            throw ProbeFailure("Nonactivating native layout prerequisite failed")
        }
        _ = try resourceSample()
        emit(["event": "ready", "records": records, "readiness": "composition-and-layout-only",
              "displayCount": NSScreen.screens.count, "backingScale": window?.backingScaleFactor ?? 0])
        if operation == "launch" { emit(["event": "complete", "samples": samples]); return }
        closeBoard()
        let settleDeadline = ProcessInfo.processInfo.systemUptime + Double(try integer("settleTimeoutSeconds"))
        while coordinator.pendingStartupDerivativeCount > 0 || store.pendingArchiveRepairCount > 0 || coordinator.contentIndex.pendingCount > 0 {
            guard ProcessInfo.processInfo.systemUptime < settleDeadline else { throw ProbeFailure("Startup work did not drain") }
            _ = try resourceSample(); try await pause(1)
        }
        guard store.error == nil, store.captures.allSatisfy({ !coordinator.previews.needsPreview(for: $0) }) else {
            throw ProbeFailure("Synthetic derivatives/archive are not settled")
        }
        try await pause(Double(try integer("cooldownSeconds")))
        if operation == "hold" {
            emit(["event": "idle-ready", "resource": try resourceSample()])
            for _ in 0..<(try integer("holdSeconds")) {
                try await pause(1); emit(["event": "heartbeat", "resource": try resourceSample()])
            }
            emit(["event": "complete", "samples": samples]); return
        }
        func idle() async throws -> [[String: Any]] {
            var result = [try resourceSample()]
            for _ in 0..<(try integer("idleSeconds")) { try await pause(1); result.append(try resourceSample()) }
            return result
        }
        let initialIdle = try await idle()
        var searches: [[String: Any]] = []
        for cohort in 0..<(try integer("searchSamples")) {
            let query = String(format: "cohort%03d", cohort)
            let start = ProcessInfo.processInfo.systemUptime
            coordinator.state.updateGlobalSearch(query)
            let groups = coordinator.state.searchDateGroups
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let actual = Set(groups.flatMap(\.captureEntries).filter(\.isMatch).map(\.id))
            let expected = Set((0..<records).filter { $0 % 97 == cohort }.map { uuid($0, seed: seedValue) })
            guard actual == expected else { throw ProbeFailure("Search UUID result mismatch: \(query)") }
            let cachedStart = ProcessInfo.processInfo.systemUptime
            var checksum = 0
            let reads = try integer("cachedReadsPerSample")
            for _ in 0..<reads { checksum += coordinator.state.searchDateGroups.reduce(0) { $0 + $1.matchCount } }
            let cached = (ProcessInfo.processInfo.systemUptime - cachedStart) * 1000 / Double(reads)
            guard checksum == expected.count * reads else { throw ProbeFailure("Cached search mismatch") }
            searches.append(["query": query, "coldMilliseconds": elapsed, "cachedMeanMilliseconds": cached,
                "matches": actual.count, "exactUUIDSetVerified": true, "cachedReads": reads])
            _ = try resourceSample()
        }
        var cycles: [[String: Any]] = []
        for index in 0..<(try integer("memoryCycles")) {
            makeBoard(); try await pause(0.25); closeBoard(); try await pause(0.25)
            cycles.append(["cycle": index + 1, "resource": try resourceSample()])
        }
        try await pause(Double(try integer("cooldownSeconds")))
        let finalIdle = try await idle()
        guard store.captures.count == records, !NSApp.isActive, NSApp.keyWindow == nil else { throw ProbeFailure("Fixture isolation changed") }
        // Freeze previous phase samples; the additional component cannot change
        // existing launch/search/off-idle/memory observations or their gates.
        let originalSamples = samples
        guard !coordinator.autoCapture.settings.isEnabled else { throw ProbeFailure("Coordinator clipboard must stay disabled") }
        let privateClipboard = try await privateClipboardIdle(store: store, records: records)
        guard !coordinator.autoCapture.settings.isEnabled, !NSApp.isActive, NSApp.keyWindow == nil else {
            throw ProbeFailure("Component phase changed coordinator or window isolation")
        }
        emit(["event": "complete", "searches": searches, "initialIdle": initialIdle, "finalIdle": finalIdle,
            "cycles": cycles, "samples": originalSamples, "records": records, "privateClipboardIdle": privateClipboard])
    }
}
