import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private final class AutoCapturePrivateTextProvider: NSObject, NSPasteboardItemDataProvider {
    private(set) var requests = 0
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        requests += 1
        item.setString("Fictional privacy-marked clipboard text", forType: type)
    }
}

private actor ScreenshotDescriptorCloseReceipt {
    private(set) var results: [Int32] = []
    func record(_ result: Int32) { results.append(result) }
}

@MainActor
private final class FakeScreenshotMonitor: ScreenshotFolderMonitoring {
    private struct ActivitySample {
        let application: AutoCaptureSourceApplication?
        let projectName: String?
    }

    var sourceApplicationAtDirectoryActivity: (() -> AutoCaptureSourceApplication?)?
    var projectAtDirectoryActivity: (() -> String?)?
    var onNewScreenshot: ((URL, AutoCaptureSourceApplication?, String?) -> Void)?
    var onFailure: ((Error) -> Void)?
    private(set) var isRunning = false
    var startError: Error?
    private var activitySample: ActivitySample?

    func start() throws {
        if let startError { throw startError }
        isRunning = true
    }

    func stop() {
        isRunning = false
        activitySample = nil
    }

    func beginActivity() {
        guard isRunning, activitySample == nil else { return }
        activitySample = ActivitySample(application: sourceApplicationAtDirectoryActivity?(),
                                        projectName: projectAtDirectoryActivity?())
    }

    func emitSettled(_ url: URL) {
        guard isRunning else { return }
        let application = activitySample?.application
        let projectName = activitySample?.projectName
        activitySample = nil
        onNewScreenshot?(url, application, projectName)
    }

    func emit(_ url: URL) {
        beginActivity()
        emitSettled(url)
    }

    func fail(_ error: Error) { if isRunning { onFailure?(error) } }
}

@main
struct AutoCaptureServiceTests {
    @MainActor private static var checks = 0

    @MainActor
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "DaBinAutoCaptureServiceTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    @MainActor
    private static func waitUntil(timeout: TimeInterval = 3,
                                  _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "DaBinAutoCaptureServiceTests", code: 999,
                      userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for an automatic capture."])
    }

    private static func temporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DaBin-AutoCapture-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func pngData(red: CGFloat = 0.45) throws -> Data {
        guard let context = CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "DaBinAutoCaptureServiceTests", code: 2)
        }
        context.setFillColor(CGColor(red: red, green: 0.25, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        guard let painted = context.makeImage() else {
            throw NSError(domain: "DaBinAutoCaptureServiceTests", code: 3)
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "DaBinAutoCaptureServiceTests", code: 4)
        }
        CGImageDestinationAddImage(destination, painted, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "DaBinAutoCaptureServiceTests", code: 5)
        }
        return data as Data
    }

    @discardableResult
    private static func writeString(_ value: String, to pasteboard: NSPasteboard) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        return pasteboard.changeCount
    }

    @discardableResult
    private static func writePNG(_ data: Data, to pasteboard: NSPasteboard) -> Int {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }

    @MainActor
    private static func migrationChecks() throws {
        let suiteName = "DaBin.AutoCaptureMigration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fresh = AutoCaptureSettings(defaults: defaults)
        try expect(!fresh.isClipboardEnabled && !fresh.isScreenshotsEnabled && !fresh.isEnabled,
                   "Fresh installs leave both channels off")

        defaults.set(true, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.pausedKey)
        defaults.set(["com.example.private"], forKey: AutoCaptureSettings.exclusionsKey)
        defaults.set(Data("kept bookmark".utf8), forKey: AutoCaptureSettings.screenshotFolderBookmarkKey)
        defaults.set(true, forKey: AutoCaptureSettings.privacyExplanationAcknowledgedKey)
        let legacy = AutoCaptureSettings(defaults: defaults)
        try expect(legacy.isClipboardEnabled && legacy.isScreenshotsEnabled && legacy.isPaused
                   && legacy.status == .paused,
                   "An existing enabled legacy preference preserves both sources and pause")
        try expect(legacy.screenshotFolderBookmark == Data("kept bookmark".utf8)
                   && legacy.isExcluded(bundleIdentifier: "com.example.private")
                   && legacy.hasAcknowledgedPrivacyExplanation,
                   "Migration preserves authorization, exclusions and privacy acknowledgement")
        try expect(defaults.bool(forKey: AutoCaptureSettings.clipboardEnabledKey)
                   && defaults.bool(forKey: AutoCaptureSettings.screenshotsEnabledKey),
                   "Legacy choices migrate durably only once")
        legacy.setScreenshotsEnabled(false)
        let restored = AutoCaptureSettings(defaults: defaults)
        try expect(restored.isClipboardEnabled && !restored.isScreenshotsEnabled && restored.isPaused,
                   "A later channel choice overrides the legacy aggregate enabled value")

        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(false, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(true, forKey: AutoCaptureSettings.pausedKey)
        let disabled = AutoCaptureSettings(defaults: defaults)
        try expect(!disabled.isEnabled && !disabled.isClipboardEnabled
                   && !disabled.isScreenshotsEnabled && !disabled.isPaused
                   && !defaults.bool(forKey: AutoCaptureSettings.pausedKey),
                   "Legacy disabled state never opts into a channel and clears stale pause")

        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: AutoCaptureSettings.enabledKey)
        defaults.set(false, forKey: AutoCaptureSettings.clipboardEnabledKey)
        let partial = AutoCaptureSettings(defaults: defaults)
        try expect(!partial.isClipboardEnabled && !partial.isScreenshotsEnabled,
                   "An explicit channel preference prevents missing keys from inheriting legacy opt-in")
    }

    @MainActor
    private static func independentChannelChecks() async throws {
        let suiteName = "DaBin.AutoCaptureChannels.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let root = try temporaryDirectory("IndependentChannels")
        defer { try? FileManager.default.removeItem(at: root) }
        let screenshots = try temporaryDirectory("IndependentScreenshots")
        defer { try? FileManager.default.removeItem(at: screenshots) }
        let board = NSPasteboard(name: .init("DaBin.AutoCaptureChannels.\(UUID().uuidString)"))
        defer { board.clearContents() }
        writeString("Already on clipboard", to: board)
        let store = try CaptureStore(root: root)
        let settings = AutoCaptureSettings(defaults: defaults)
        let monitor = FakeScreenshotMonitor()
        var clipboardReads = 0
        var folderResolutions = 0
        var staleBookmark = false
        let service = AutoCaptureService(
            settings: settings, input: InputService(store: store),
            pasteboardProvider: { clipboardReads += 1; return board },
            sourceApplicationProvider: { AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes") },
            screenshotMonitorFactory: { _ in monitor },
            bookmarkCreator: { Data($0.path.utf8) },
            bookmarkResolver: { _ in folderResolutions += 1; return (screenshots, staleBookmark) },
            pollInterval: 60, clipboardImageDelay: .milliseconds(160)
        )
        defer { service.shutdown() }
        service.setClipboardEnabled(true)
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning
                   && folderResolutions == 0 && clipboardReads == 1 && store.captures.isEmpty,
                   "Clipboard alone starts without folder access and seeds the existing content")
        writeString("Clipboard without any folder grant", to: board)
        service.pollNow()
        try await waitUntil { store.captures.count == 1 }

        service.setScreenshotsEnabled(true)
        try expect(service.isRunning && service.isClipboardRunning && !service.isScreenshotsRunning
                   && service.screenshotStatus == .permissionRequired,
                   "Missing screenshot access leaves clipboard capture active")
        writeString("Clipboard while screenshots wait for access", to: board)
        service.pollNow()
        try await waitUntil { store.captures.count == 2 }
        service.setClipboardEnabled(false)
        let readsBeforeScreenshotOnly = clipboardReads
        try expect(!service.isRunning && settings.status == .permissionRequired,
                   "Screenshot-only mode waits for its grant")
        try service.authorizeScreenshotFolder(screenshots)
        try expect(service.isScreenshotsRunning && !service.isClipboardRunning
                   && clipboardReads == readsBeforeScreenshotOnly,
                   "Screenshot-only capture starts without touching clipboard")
        service.applicationDidActivate(AutoCaptureSourceApplication(name: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop"))
        service.applicationDidActivate(AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes"))
        service.pollNow()
        try expect(clipboardReads == readsBeforeScreenshotOnly,
                   "App activation and explicit polling cannot read a disabled clipboard channel")
        let imageURL = screenshots.appendingPathComponent("independent.png")
        try pngData(red: 0.73).write(to: imageURL)
        monitor.emit(imageURL)
        try await waitUntil { store.captures.count == 3 }
        try expect(store.captures.first(where: { $0.captureOrigin == .automaticScreenshot }) != nil,
                   "Screenshot-only capture commits a screenshot receipt")

        monitor.emit(imageURL)
        let obsoleteScreenshotCallback = monitor.onNewScreenshot
        service.setScreenshotsEnabled(false)
        service.setScreenshotsEnabled(true)
        obsoleteScreenshotCallback?(imageURL, nil, nil)
        try await Task.sleep(for: .milliseconds(180))
        try expect(store.captures.count == 3,
                   "Disabling and immediately restarting screenshots cancels pending events and obsolete callbacks")

        service.setClipboardEnabled(true)
        writePNG(try pngData(red: 0.37), to: board)
        service.pollNow()
        service.setClipboardEnabled(false)
        try await Task.sleep(for: .milliseconds(260))
        try expect(store.captures.count == 3 && service.isScreenshotsRunning,
                   "Disabling clipboard cancels its delayed image while screenshots stay selected and active")
        writeString("Copied while clipboard channel was off", to: board)
        service.setClipboardEnabled(true)
        service.pollNow()
        try await Task.sleep(for: .milliseconds(80))
        try expect(store.captures.count == 3,
                   "Enabling clipboard again seeds its counter rather than importing content from while off")

        monitor.emit(imageURL)
        writeString("Clipboard survives screenshot permission loss", to: board)
        service.pollNow()
        monitor.fail(NSError(domain: "DaBinChannels", code: 1))
        try await waitUntil { store.captures.count == 4 }
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning
                   && service.screenshotStatus == .permissionRevoked
                   && store.captures.contains(where: { $0.originalText == "Clipboard survives screenshot permission loss" }),
                   "Screenshot failure cancels its pending commit without canceling queued clipboard work")

        staleBookmark = true
        service.shutdown()
        service.start()
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning
                   && service.screenshotStatus == .permissionRevoked,
                   "A stale bookmark on relaunch does not prevent clipboard startup")
        staleBookmark = false
        monitor.startError = NSError(domain: "DaBinChannels", code: 2)
        service.shutdown()
        service.start()
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning,
                   "A screenshot monitor startup failure leaves clipboard running")
        monitor.startError = nil
        try service.authorizeScreenshotFolder(screenshots)
        try expect(service.isScreenshotsRunning && service.isClipboardRunning,
                   "Choosing a new folder recovers screenshots alongside clipboard")
        service.removeScreenshotFolderAuthorization()
        try expect(service.isClipboardRunning && !service.isScreenshotsRunning
                   && service.screenshotStatus == .permissionRequired,
                   "Removing folder access does not disable clipboard or forget selected sources")
        service.pause()
        service.setScreenshotsEnabled(false)
        service.setScreenshotsEnabled(true)
        try expect(settings.isPaused && !service.isRunning,
                   "Changing selected channels while paused does not resume either channel")
        writeString("Copied while all selected sources paused", to: board)
        service.resume()
        service.pollNow()
        try await Task.sleep(for: .milliseconds(80))
        try expect(store.captures.count == 4 && service.isClipboardRunning,
                   "Shared resume reseeds clipboard even when screenshots are degraded")
        writeString("Clipboard work survives changing screenshot selection", to: board)
        service.pollNow()
        let readsBeforeUnrelatedChange = clipboardReads
        service.setScreenshotsEnabled(false)
        try await waitUntil { store.captures.count == 5 }
        try expect(clipboardReads == readsBeforeUnrelatedChange && service.isClipboardRunning,
                   "Changing screenshot selection neither cancels pending clipboard work nor reseeds clipboard")
        try service.authorizeScreenshotFolder(screenshots)
        service.setScreenshotsEnabled(true)
        monitor.emit(imageURL)
        service.setClipboardEnabled(false)
        try await waitUntil { store.captures.count == 6 }
        try expect(service.isScreenshotsRunning && !service.isClipboardRunning,
                   "Disabling clipboard preserves a screenshot already waiting to commit")
        service.setClipboardEnabled(true)
        let fallbackImage = try pngData(red: 0.21)
        try fallbackImage.write(to: imageURL)
        writePNG(fallbackImage, to: board)
        service.pollNow()
        monitor.emit(imageURL)
        service.setScreenshotsEnabled(false)
        try await waitUntil { store.captures.count == 7 }
        try expect(store.captures.filter { $0.captureOrigin == .automaticClipboard && $0.kind == .image }.count == 1,
                   "Canceling a screenshot before commit preserves its pending clipboard representation")
        service.setEnabled(false)
        try expect(!settings.isEnabled && !settings.isClipboardEnabled && !settings.isScreenshotsEnabled
                   && !service.isRunning && !settings.isPaused,
                   "Explicit master disable stops and clears both choices")
        service.setEnabled(true)
        try expect(!service.isRunning && !settings.isEnabled,
                   "A later master enable cannot resurrect disabled source choices")
    }

    @MainActor
    private static func ownClipboardInteractionChecks() async throws {
        let root = try temporaryDirectory("OwnClipboardInteractions")
        defer { try? FileManager.default.removeItem(at: root) }
        let suiteName = "DaBin.OwnClipboardInteractions.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let board = NSPasteboard(name: .init("DaBin.OwnClipboardInteractions.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let store = try CaptureStore(root: root)
        let input = InputService(store: store)
        let settings = AutoCaptureSettings(defaults: defaults, ownBundleIdentifier: "com.dabin.mac")
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 240, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        window.contentView = editor
        var ownsInteraction = false
        var source = AutoCaptureSourceApplication(name: "Fictional editor", bundleIdentifier: "com.example.editor")
        let service = AutoCaptureService(
            settings: settings, input: input, pasteboardProvider: { board },
            // A nonactivating DaBin panel can own the keyboard while macOS
            // still reports the external application as frontmost.
            sourceApplicationProvider: { source },
            ownsClipboardInteraction: { ownsInteraction },
            pollInterval: 60, clipboardImageDelay: .milliseconds(120)
        )
        defer { service.shutdown() }
        var saved: [AutoCaptureSavedAction] = []
        var failures: [String] = []
        service.onSaved = { saved.append($0) }
        service.onFailure = { failures.append($0) }
        service.setClipboardEnabled(true)

        ownsInteraction = true
        let provider = AutoCapturePrivateTextProvider()
        let nativeSelection = NSPasteboardItem()
        try expect(nativeSelection.setDataProvider(provider, forTypes: [.string]),
                   "The native-copy fixture supplies text lazily")
        board.clearContents()
        try expect(board.writeObjects([nativeSelection]), "A native selection publishes on the isolated pasteboard")
        service.pollNow()
        service.pollNow()
        try expect(provider.requests == 0 && store.captures.isEmpty && !input.isBusy,
                   "DaBin keyboard ownership suppresses native selection copies before reading their payload even with another app frontmost")
        ownsInteraction = false
        service.clipboardInteractionDidEnd()
        service.pollNow()
        try expect(provider.requests == 0 && store.captures.isEmpty && !input.isBusy,
                   "Ending DaBin interaction cannot replay a copy already ignored while its panel owned the keyboard")

        // No timer tick occurs between Copy and leaving the app. The focus-loss
        // callback must consume this exact counter synchronously.
        ownsInteraction = true
        writePNG(try pngData(red: 0.31), to: board)
        ownsInteraction = false
        service.clipboardInteractionDidEnd()
        service.pollNow()
        try await Task.sleep(for: .milliseconds(180))
        try expect(store.captures.isEmpty && !input.isBusy && !service.hasPendingInput,
                   "A native image copied immediately before leaving DaBin never enters automatic capture")

        ownsInteraction = true
        editor.string = "Copied inside DaBin before a fast app switch"
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        // Copy declares the editor's advertised types before asking for their
        // data. NSTextView advertises legacy type names here; substituting the
        // equivalent modern .string makes writeSelection return false on macOS.
        let selectionTypes = editor.writablePasteboardTypes
        board.declareTypes(selectionTypes, owner: nil)
        try expect(editor.writeSelection(to: board, types: selectionTypes),
                   "The native editor writes its advertised selection types to the isolated board")
        try expect(board.string(forType: .string) == editor.string,
                   "The native selection preserves the selected text through its standard plain-text representation")
        try expect(!AppClipboard.isFromDaBin(board),
                   "An ordinary native text selection bypasses explicit DaBin copy markers")
        ownsInteraction = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        // This external copy deliberately precedes the first subsequent poll.
        // A broad ignore-next-poll flag would incorrectly discard it.
        writeString("A genuine external copy immediately after leaving DaBin", to: board)
        service.pollNow()
        try await waitUntil { store.captures.count == 1 }
        try expect(store.captures[0].originalText == "A genuine external copy immediately after leaving DaBin"
                   && store.captures[0].captureOrigin == .automaticClipboard && saved.count == 1,
                   "The native focus-loss observer consumes DaBin's copy synchronously and preserves an external copy before the next poll")

        source = AutoCaptureSourceApplication(name: "DaBin", bundleIdentifier: "com.dabin.mac")
        service.applicationDidActivate(source)
        ownsInteraction = true
        writeString("Copied from an activating DaBin window", to: board)
        ownsInteraction = false
        service.clipboardInteractionDidEnd()
        source = AutoCaptureSourceApplication(name: "Fictional editor", bundleIdentifier: "com.example.editor")
        writeString("The first external copy after an activating DaBin window", to: board)
        // Deliberately omit the external activation notification: the polling
        // fallback must respect the already consumed native focus boundary.
        service.pollNow()
        try await waitUntil { store.captures.count == 2 }
        try expect(store.captures.contains {
            $0.originalText == "The first external copy after an activating DaBin window"
                && $0.captureOrigin == .automaticClipboard
        } && saved.count == 2,
                   "The first external copy survives a missed activation notification after an excluded DaBin window loses focus")

        try expect(AppClipboard.writeString("Intentionally copied from a DaBin card", to: board),
                   "The card-copy fixture publishes the app-origin marker")
        service.pollNow()
        service.pollNow()
        try expect(store.captures.count == 2 && !input.isBusy && !service.hasPendingInput,
                   "An explicit DaBin copy remains excluded after focus has already returned to an external app")
        // Source-link context menus must remain excluded even after focus has
        // returned to an external app, just like ordinary explicit card Copy.
        for link in ["codex://threads/019abcd1-1c2d-73ef-8c1e-123456789abc",
                     "https://claude.ai/chat/019abcd1-1c2d-73ef-8c1e-123456789abc",
                     "https://www.figma.com/make/ReaderFixture"] {
            guard let url = URL(string: link) else { throw CaptureClipboardError.noContent }
            try expect(AIWorkOriginalAction.copyOriginalLink(url, to: board)
                && board.string(forType: .URL) == link && AppClipboard.isFromDaBin(board),
                "Copy original link preserves its native URL and DaBin origin")
            service.pollNow()
            service.pollNow()
            try expect(store.captures.count == 2 && !input.isBusy && !service.hasPendingInput,
                       "Copying an original AI link never automatically creates another capture")
        }
        writeString("Intentionally copied from a DaBin card", to: board)
        service.pollNow()
        try await waitUntil { store.captures.count == 3 }
        try expect(store.captures.contains {
            $0.captureOrigin == .automaticClipboard && $0.originalText == "Intentionally copied from a DaBin card"
        } && saved.count == 3,
                   "An external copy of identical text is captured once because exclusion tracks origin rather than a content blacklist or cooldown")
        try expect(AppClipboard.writeString("Intentionally copied from a DaBin card", to: board),
                   "The explicit manual-paste fixture republishes its app origin")
        service.pollNow()
        input.receive(board)
        try await waitUntil { store.captures.count == 4 }
        try expect(store.captures.contains {
            $0.captureOrigin == .manual && $0.originalText == "Intentionally copied from a DaBin card"
        }, "A user can still intentionally paste and save DaBin-marked content")
        try expect(settings.isClipboardEnabled && !settings.isPaused && service.isClipboardRunning
                   && failures.isEmpty && saved.count == 3,
                   "Ignoring internal copies leaves recording active and emits no automatic save or failure feedback")

        source = AutoCaptureSourceApplication(name: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop")
        service.applicationDidActivate(source)
        ownsInteraction = true
        writeString("Copied in DaBin over an excluded external application", to: board)
        ownsInteraction = false
        service.clipboardInteractionDidEnd()
        let excludedProvider = AutoCapturePrivateTextProvider()
        let excludedSelection = NSPasteboardItem()
        try expect(excludedSelection.setDataProvider(excludedProvider, forTypes: [.string]),
                   "The excluded external fixture advertises its payload lazily")
        board.clearContents()
        try expect(board.writeObjects([excludedSelection]), "The excluded external application copies after DaBin relinquishes keyboard ownership")
        source = AutoCaptureSourceApplication(name: "Fictional editor", bundleIdentifier: "com.example.editor")
        service.applicationDidActivate(source)
        service.pollNow()
        service.pollNow()
        try expect(excludedProvider.requests == 0 && store.captures.count == 4 && !input.isBusy,
                   "Leaving a nonactivating DaBin panel preserves the underlying application's privacy exclusion through a copy-then-switch before polling")
        writeString("Allowed external copy after a protected application handoff", to: board)
        service.pollNow()
        try await waitUntil { store.captures.count == 5 }
        try expect(store.captures.contains {
            $0.captureOrigin == .automaticClipboard
                && $0.originalText == "Allowed external copy after a protected application handoff"
        } && saved.count == 4 && excludedProvider.requests == 0 && failures.isEmpty,
                   "Preserving an external privacy exclusion does not suppress the next genuine allowed copy")
    }

    @MainActor
    private static func privacyMarkerAndPendingExclusionChecks() async throws {
        let root = try temporaryDirectory("PrivacyMarkers")
        defer { try? FileManager.default.removeItem(at: root) }
        let screenshots = try temporaryDirectory("PendingExclusions")
        defer { try? FileManager.default.removeItem(at: screenshots) }
        let board = NSPasteboard(name: .init("DaBin.AutoCapturePrivacy.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let store = try CaptureStore(root: root)
        let input = InputService(store: store)
        let suiteName = "DaBin.AutoCapturePrivacySettings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AutoCaptureSettings(defaults: defaults)
        let monitor = FakeScreenshotMonitor()
        let sourceID = "com.example.capture-privacy-fixture"
        let service = AutoCaptureService(
            settings: settings, input: input, pasteboardProvider: { board },
            sourceApplicationProvider: { .init(name: "Fictional allowed app", bundleIdentifier: sourceID) },
            screenshotMonitorFactory: { _ in monitor },
            bookmarkResolver: { _ in (screenshots, false) },
            pollInterval: 60, clipboardImageDelay: .milliseconds(120)
        )
        defer { service.shutdown() }
        var failures: [String] = []
        service.onFailure = { failures.append($0) }
        service.setClipboardEnabled(true)
        let markers = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                       "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
                       AppClipboard.originType.rawValue]
        for marker in markers {
            let provider = AutoCapturePrivateTextProvider()
            let marked = NSPasteboardItem()
            try expect(marked.setDataProvider(provider, forTypes: [.string]), "Private fixture advertises lazy text")
            marked.setData(Data(), forType: .init(marker))
            let ordinary = NSPasteboardItem()
            ordinary.setString("An ordinary companion item in a marked action", forType: .string)
            board.clearContents()
            // The marked item is deliberately second: no first-item payload
            // may be loaded before the whole action's advertised types are checked.
            try expect(board.writeObjects([ordinary, marked]), "A multi-item privacy fixture is published")
            service.pollNow()
            service.pollNow()
            try expect(provider.requests == 0 && !input.isBusy && store.captures.isEmpty,
                       "\(marker) skips the whole action before payload materialization or import")
        }
        try expect(failures.isEmpty, "Respecting a clipboard privacy marker is not reported as a capture failure")
        writeString("An ordinary copy after a marked action", to: board)
        service.pollNow()
        try await waitUntil { store.captures.count == 1 }
        try expect(store.captures[0].originalText == "An ordinary copy after a marked action",
                   "A consumed privacy-marked change does not suppress later ordinary copies")

        let provider = AutoCapturePrivateTextProvider()
        let manuallySelected = NSPasteboardItem()
        manuallySelected.setDataProvider(provider, forTypes: [.string])
        manuallySelected.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        board.writeObjects([manuallySelected])
        service.pollNow()
        input.receive(board)
        try await waitUntil { store.captures.count == 2 }
        try expect(provider.requests > 0 && store.captures.contains {
            $0.captureOrigin == .manual && $0.originalText == "Fictional privacy-marked clipboard text"
        }, "An explicit manual paste remains an intentional save of a marked item")

        writeString("An observed copy excluded before commit", to: board)
        service.pollNow()
        try expect(input.isBusy, "An ordinary observed copy is awaiting its asynchronous commit")
        settings.setApplication(bundleIdentifier: sourceID, excluded: true)
        try await waitUntil { !input.isBusy }
        try expect(store.captures.count == 2, "Adding an application exclusion cancels its pending clipboard commit")
        settings.setApplication(bundleIdentifier: sourceID, excluded: false)
        service.pollNow()
        try expect(!input.isBusy && store.captures.count == 2,
                   "Removing an exclusion cannot replay an already consumed pending copy")

        settings.setScreenshotFolderBookmark(Data("fictional folder grant".utf8))
        service.setScreenshotsEnabled(true)
        let image = try pngData(red: 0.31)
        let imageURL = screenshots.appendingPathComponent("Fictional pending screenshot.png")
        try image.write(to: imageURL)
        monitor.emit(imageURL)
        settings.setApplication(bundleIdentifier: sourceID, excluded: true)
        try await waitUntil { !input.isBusy }
        try expect(store.captures.count == 2, "Adding an exclusion also cancels its pending screenshot commit")
        settings.setApplication(bundleIdentifier: sourceID, excluded: false)
        writePNG(image, to: board)
        service.pollNow()
        settings.setApplication(bundleIdentifier: sourceID, excluded: true)
        try await Task.sleep(for: .milliseconds(200))
        try expect(!input.isBusy && store.captures.count == 2,
                   "An exclusion added during duplicate-image delay prevents the delayed clipboard save")
    }

    @MainActor
    private static func screenshotBaselineFailureChecks() async throws {
        let folder = try temporaryDirectory("BaselineFailure")
        defer { try? FileManager.default.removeItem(at: folder) }
        let receipt = ScreenshotDescriptorCloseReceipt()
        let injected = NSError(domain: "DaBinSyntheticDirectoryRead", code: 1)
        var failBaseline = true
        let monitor = ScreenshotFolderMonitor(
            folder: folder,
            directoryContentsReader: { _, _ in
                if failBaseline { throw injected }
                return []
            },
            descriptorCloseObserver: { result in Task { await receipt.record(result) } }
        )
        func waitForClosures(_ count: Int) async throws {
            let deadline = Date().addingTimeInterval(3)
            while await receipt.results.count < count && Date() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let results = await receipt.results
            try expect(results.count == count && results.allSatisfy { $0 == 0 },
                       "Every owned descriptor closes successfully after baseline failure or stop")
        }
        for count in 1...4 {
            do {
                try monitor.start()
                throw NSError(domain: "DaBinExpectedBaselineFailure", code: 1)
            } catch let error as NSError {
                try expect(error.domain == injected.domain && error.code == injected.code,
                           "Synthetic directory failure is retained after opening the watcher")
            }
            try expect(!monitor.isRunning, "A failed baseline never starts screenshot monitoring")
            try await waitForClosures(count)
        }
        failBaseline = false
        try monitor.start()
        try expect(monitor.isRunning, "The same watcher recovers after a temporary directory-read failure")
        monitor.stop()
        try await waitForClosures(5)
        try expect(!monitor.isRunning, "Stopping the recovered watcher releases its owned source")
    }

    @MainActor
    private static func screenshotFolderReplacementChecks() async throws {
        let root = try temporaryDirectory("FolderReplacement")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let selected = root.appendingPathComponent("Selected", isDirectory: true)
        let foreign = root.appendingPathComponent("Foreign", isDirectory: true)
        let alias = root.appendingPathComponent("ParentAlias", isDirectory: true)
        try files.createDirectory(at: selected, withIntermediateDirectories: false)
        try files.createDirectory(at: foreign, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: alias, withDestinationURL: root)
        let monitor = ScreenshotFolderMonitor(folder: alias.appendingPathComponent("Selected", isDirectory: true),
                                              settleDelay: .milliseconds(20))
        defer { monitor.stop() }
        var emitted: [URL] = []
        monitor.onNewScreenshot = { url, _, _ in emitted.append(url) }
        try monitor.start()
        try expect(monitor.isRunning, "A normal selected directory reached through a parent alias is supported")
        monitor.stop()
        try files.moveItem(at: selected, to: root.appendingPathComponent("Original", isDirectory: true))
        try files.createSymbolicLink(at: selected, withDestinationURL: foreign)
        try pngData(red: 0.61).write(to: foreign.appendingPathComponent("Fictional foreign image.png"))
        do {
            try monitor.start()
            throw NSError(domain: "DaBinExpectedLeafLinkRejection", code: 1)
        } catch ScreenshotFolderMonitorError.symbolicLink { }
        try await Task.sleep(for: .milliseconds(80))
        try expect(!monitor.isRunning && emitted.isEmpty,
                   "Restart rereads the selected leaf and rejects its replacement link without reporting foreign files")
    }

    @MainActor
    static func main() async throws {
        try migrationChecks()
        try await independentChannelChecks()
        try await ownClipboardInteractionChecks()
        try await privacyMarkerAndPendingExclusionChecks()
        try await screenshotBaselineFailureChecks()
        try await screenshotFolderReplacementChecks()
        let suiteName = "DaBin.AutoCaptureServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let privateBoard = NSPasteboard(name: .init("DaBin.AutoCaptureTests.\(UUID().uuidString)"))
        privateBoard.clearContents()
        writeString("Content already copied before launch", to: privateBoard)
        var pasteboardProviderCalls = 0
        let root = try temporaryDirectory("Archive")
        defer { try? FileManager.default.removeItem(at: root) }
        let screenshotFolder = try temporaryDirectory("Screenshots")
        defer { try? FileManager.default.removeItem(at: screenshotFolder) }
        let store = try CaptureStore(root: root)
        let input = InputService(store: store)
        let settings = AutoCaptureSettings(defaults: defaults, ownBundleIdentifier: "com.dabin.mac")
        var source = AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes")
        var selectedProject: String?
        let fakeMonitor = FakeScreenshotMonitor()
        let service = AutoCaptureService(
            settings: settings,
            input: input,
            pasteboardProvider: {
                pasteboardProviderCalls += 1
                return privateBoard
            },
            sourceApplicationProvider: { source },
            screenshotMonitorFactory: { _ in fakeMonitor },
            bookmarkCreator: { Data($0.path.utf8) },
            bookmarkResolver: { _ in (screenshotFolder, false) },
            pollInterval: 60,
            clipboardImageDelay: .milliseconds(180),
            duplicateInterval: 2
        )
        service.projectProvider = { selectedProject }

        try expect(!settings.isEnabled && !settings.isPaused && settings.status == .disabled,
                   "Auto Capture defaults off and unpaused")
        try expect(!settings.hasAcknowledgedPrivacyExplanation,
                   "The privacy explanation starts unacknowledged")
        settings.acknowledgePrivacyExplanation()
        try expect(settings.hasAcknowledgedPrivacyExplanation
                   && defaults.bool(forKey: AutoCaptureSettings.privacyExplanationAcknowledgedKey),
                   "First-enable privacy acknowledgement is durable")
        try expect(defaults.object(forKey: AutoCaptureSettings.enabledKey) == nil,
                   "Acknowledging privacy does not silently opt in")
        try expect(settings.isExcluded(bundleIdentifier: "com.bitwarden.desktop")
                   && settings.isExcluded(bundleIdentifier: "com.dabin.mac"),
                   "Password managers and DaBin are excluded by default")
        service.start()
        try expect(pasteboardProviderCalls == 0 && !service.isRunning && !fakeMonitor.isRunning,
                   "Starting while disabled does not touch the clipboard or folder monitor")
        service.setEnabled(true)
        try expect(!service.isRunning && !settings.isEnabled,
                   "Master enable cannot select channels on the user's behalf")
        service.setScreenshotsEnabled(true)
        try expect(!service.isRunning && settings.isEnabled && settings.status == .permissionRequired,
                   "Screenshot-only opt-in exposes missing folder access without reading clipboard")
        service.setEnabled(false)

        settings.setScreenshotFolderBookmark(Data("fixture-bookmark".utf8))
        settings.setClipboardEnabled(true)
        settings.setScreenshotsEnabled(true)
        service.start()
        try expect(service.isRunning && fakeMonitor.isRunning && settings.status == .monitoring,
                   "The explicit opt-in starts both monitors")
        try expect(pasteboardProviderCalls == 1 && store.captures.isEmpty,
                   "Startup reads only changeCount and never imports existing clipboard contents")
        service.pollNow()
        try await Task.sleep(for: .milliseconds(80))
        try expect(store.captures.isEmpty, "The seeded clipboard value remains ignored")

        var savedActions: [AutoCaptureSavedAction] = []
        var committedActions: [AutoCaptureSavedAction] = []
        var failures: [String] = []
        service.onCommitted = { committedActions.append($0) }
        service.onSaved = { action in
            // The callback must never run before the committed capture is visible.
            if action.captures.allSatisfy({ saved in store.captures.contains(where: { $0.id == saved.id }) }) {
                savedActions.append(action)
            }
        }
        service.onFailure = { failures.append($0) }
        selectedProject = "Launch project"
        writeString("A private automatic clipboard fixture", to: privateBoard)
        service.pollNow()
        // Navigation after observation must not redirect an event already queued
        // through the asynchronous import pipeline.
        selectedProject = "Different project"
        try await waitUntil { savedActions.count == 1 }
        try expect(committedActions.count == 1,
                   "A fully saved action updates the feed and success channel once")
        let clipboardCapture = try XCTUnwrap(savedActions.first?.captures.first)
        try expect(clipboardCapture.captureOrigin == .automaticClipboard
                   && clipboardCapture.automaticActionID == savedActions[0].actionID,
                   "Clipboard imports keep one durable automatic action receipt")
        try expect(clipboardCapture.sourceApplicationName == "Notes"
                   && clipboardCapture.sourceApplicationBundleIdentifier == "com.apple.Notes",
                   "The available source application is stored on the capture")
        try expect(clipboardCapture.projectName == "Launch project"
                   && savedActions[0].projectName == "Launch project",
                   "Auto Capture snapshots the selected project when the copy is observed")
        selectedProject = nil
        try expect(settings.isEnabled && defaults.bool(forKey: AutoCaptureSettings.enabledKey),
                   "Enabled state is persisted")
        try expect(AutoCaptureSettings(defaults: defaults, ownBundleIdentifier: "com.dabin.mac").status == .ready,
                   "A persisted monitoring status relaunches as ready rather than falsely active")

        let countBeforeShutdown = store.captures.count
        service.shutdown()
        writeString("Copied after the application began terminating", to: privateBoard)
        service.pollNow()
        fakeMonitor.emit(screenshotFolder.appendingPathComponent("ignored-after-shutdown.png"))
        try await Task.sleep(for: .milliseconds(100))
        try expect(!service.isRunning && !fakeMonitor.isRunning && settings.status == .ready,
                   "Termination shutdown stops clipboard polling and the screenshot-folder monitor")
        try expect(store.captures.count == countBeforeShutdown,
                   "No automatic action can commit after termination shutdown")
        service.start()
        try expect(service.isRunning && fakeMonitor.isRunning && settings.status == .monitoring,
                   "The shutdown fixture can restart without changing the persisted Auto Capture preference")
        service.pollNow()
        try await Task.sleep(for: .milliseconds(80))
        try expect(store.captures.count == countBeforeShutdown,
                   "Restart after shutdown seeds the clipboard counter instead of importing intervening content")

        // InputService schedules its work on the main actor. Pausing immediately
        // after observation invalidates the commit guard before durable storage.
        let countBeforePause = store.captures.count
        writeString("Must be cancelled before commit", to: privateBoard)
        service.pollNow()
        service.setPaused(true)
        try await Task.sleep(for: .milliseconds(150))
        try expect(store.captures.count == countBeforePause && savedActions.count == 1,
                   "Pause immediately blocks an observed but uncommitted action")
        try expect(!service.isRunning && settings.isPaused && settings.status == .paused,
                   "Paused state is visible and persisted")
        service.setPaused(false)
        service.pollNow()
        try await Task.sleep(for: .milliseconds(80))
        try expect(store.captures.count == countBeforePause,
                   "Resume reseeds changeCount instead of importing clipboard contents copied while paused")

        source = AutoCaptureSourceApplication(name: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop")
        writeString("Excluded secret fixture", to: privateBoard)
        service.pollNow()
        try await Task.sleep(for: .milliseconds(100))
        try expect(store.captures.count == countBeforePause
                   && settings.status == .sourceApplicationExcluded("Bitwarden"),
                   "Excluded applications consume the counter without loading or saving their content")
        source = AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes")
        service.pollNow()
        try await Task.sleep(for: .milliseconds(60))
        try expect(store.captures.count == countBeforePause,
                   "An excluded copy is not imported after switching applications")

        source = AutoCaptureSourceApplication(name: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop")
        service.applicationDidActivate(source)
        writeString("Excluded copy followed by an immediate app switch", to: privateBoard)
        source = AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes")
        service.applicationDidActivate(source)
        service.pollNow()
        try await Task.sleep(for: .milliseconds(80))
        try expect(store.captures.count == countBeforePause,
                   "Leaving an excluded app reseeds the counter before the next poll")

        writeString("Capture after resume", to: privateBoard)
        service.pollNow()
        try await waitUntil { savedActions.count == 2 }
        try expect(settings.status == .monitoring, "Successful polling restores the monitoring status")

        let excludedScreenshotURL = screenshotFolder.appendingPathComponent("Excluded source screenshot.png")
        try pngData(red: 0.2).write(to: excludedScreenshotURL, options: .atomic)
        let actionsBeforeExcludedScreenshot = savedActions.count
        source = AutoCaptureSourceApplication(name: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop")
        fakeMonitor.beginActivity()
        source = AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes")
        fakeMonitor.emitSettled(excludedScreenshotURL)
        try await Task.sleep(for: .milliseconds(120))
        try expect(savedActions.count == actionsBeforeExcludedScreenshot
                   && committedActions.count == actionsBeforeExcludedScreenshot
                   && settings.status == .sourceApplicationExcluded("Bitwarden"),
                   "Screenshot exclusion uses the app sampled at directory activity, not the app active after settling")

        let firstCopiedFile = root.appendingPathComponent("Auto Capture first file.txt")
        let secondCopiedFile = root.appendingPathComponent("Auto Capture second file.pdf")
        try Data("first copied file".utf8).write(to: firstCopiedFile)
        try Data("second copied file".utf8).write(to: secondCopiedFile)
        privateBoard.clearContents()
        try expect(privateBoard.writeObjects([firstCopiedFile as NSURL, secondCopiedFile as NSURL]),
                   "The automatic file fixture publishes native NSURL readers")
        let actionsBeforeFiles = savedActions.count
        service.pollNow()
        // The system board can change immediately after polling. Import must use
        // the frozen content plus retained native transfer readers from above.
        privateBoard.clearContents()
        try await waitUntil { savedActions.count == actionsBeforeFiles + 1 }
        let copiedFileAction = savedActions.last!
        try expect(copiedFileAction.captures.compactMap(\.sourceFilePath)
                   == [firstCopiedFile.standardizedFileURL.path, secondCopiedFile.standardizedFileURL.path],
                   "Automatic native file copies retain access and preserve Finder item order")
        let copiedFileCards = CaptureCardGroup.cards(from: copiedFileAction.captures)
        try expect(copiedFileAction.captures.count == 2
                   && Set(copiedFileAction.captures.compactMap(\.automaticActionID)) == [copiedFileAction.actionID]
                   && copiedFileCards.count == 1 && copiedFileCards[0].captures.count == 2,
                   "Files copied together remain one automatic action and caption card")

        let screenshotData = try pngData()
        let screenshotURL = screenshotFolder.appendingPathComponent("Screen Shot fixture.png")
        try screenshotData.write(to: screenshotURL, options: .atomic)
        let actionsBeforeDedupe = savedActions.count
        selectedProject = "Screenshot observation project"
        writePNG(screenshotData, to: privateBoard)
        service.pollNow()
        fakeMonitor.beginActivity()
        selectedProject = "Later project"
        fakeMonitor.emitSettled(screenshotURL)
        try await waitUntil { savedActions.count == actionsBeforeDedupe + 1 }
        try await Task.sleep(for: .milliseconds(350))
        try expect(savedActions.count == actionsBeforeDedupe + 1,
                   "Clipboard and screenshot-folder versions of one image create one action")
        let screenshotAction = savedActions.last!
        try expect(screenshotAction.origin == .automaticScreenshot
                   && screenshotAction.captures.first?.captureOrigin == .automaticScreenshot
                   && screenshotAction.projectName == "Screenshot observation project"
                   && screenshotAction.captures.first?.projectName == "Screenshot observation project",
                   "The file-backed screenshot wins dedupe without changing the project sampled at directory activity")
        selectedProject = nil

        let successCount = savedActions.count
        fakeMonitor.emit(screenshotFolder.appendingPathComponent("missing.png"))
        try await waitUntil { !failures.isEmpty }
        try expect(savedActions.count == successCount,
                   "A failed import never triggers the success callback or robot contract")
        try expect(committedActions.count == successCount,
                   "An action with no durable captures does not update the feed callback")

        let partialSource = root.appendingPathComponent("automatic-partial.txt")
        try Data("durable partial fixture".utf8).write(to: partialSource)
        let missingSource = root.appendingPathComponent("automatic-missing.txt")
        let validItem = NSPasteboardItem()
        validItem.setString(partialSource.absoluteString, forType: .fileURL)
        let missingItem = NSPasteboardItem()
        missingItem.setString(missingSource.absoluteString, forType: .fileURL)
        privateBoard.clearContents()
        try expect(privateBoard.writeObjects([validItem, missingItem]),
                   "The mixed automatic fixture writes to its private pasteboard")
        let failuresBeforePartial = failures.count
        service.pollNow()
        try await waitUntil { committedActions.count == successCount + 1 && failures.count > failuresBeforePartial }
        try expect(savedActions.count == successCount,
                   "A partly failed action updates durable content without triggering success confirmation")
        try expect(committedActions.last?.captures.count == 1,
                   "The durable subset of a partly failed action remains visible in the feed")

        let failuresBeforeRevocation = failures.count
        fakeMonitor.fail(NSError(domain: "DaBinRevokedFolderFixture", code: 1,
                                 userInfo: [NSLocalizedDescriptionKey: "Folder access revoked."]))
        try await waitUntil { !service.isScreenshotsRunning && failures.count > failuresBeforeRevocation }
        try expect(settings.isEnabled && service.isClipboardRunning && service.isRunning
                   && settings.status == .monitoring && service.screenshotStatus == .permissionRevoked,
                   "A lost screenshot-folder grant stops only screenshots and keeps clipboard active")

        let captureCountBeforeDisable = store.captures.count
        service.setEnabled(false)
        writeString("Copied after disable", to: privateBoard)
        service.pollNow()
        fakeMonitor.emit(screenshotURL)
        try await Task.sleep(for: .milliseconds(100))
        try expect(store.captures.count == captureCountBeforeDisable && settings.status == .disabled,
                   "Disabling immediately prevents both clipboard and screenshot actions")
        try expect(!defaults.bool(forKey: AutoCaptureSettings.enabledKey)
                   && !defaults.bool(forKey: AutoCaptureSettings.pausedKey),
                   "Turning Auto Capture off persists a clean disabled state")

        // Exercise the concrete directory watcher separately: its baseline must
        // ignore existing images and emit only a later file.
        let monitorFolder = try temporaryDirectory("MonitorBaseline")
        defer { try? FileManager.default.removeItem(at: monitorFolder) }
        try screenshotData.write(to: monitorFolder.appendingPathComponent("existing.png"), options: .atomic)
        let concreteMonitor = ScreenshotFolderMonitor(folder: monitorFolder, settleDelay: .milliseconds(60))
        var monitorSource = AutoCaptureSourceApplication(name: "Notes", bundleIdentifier: "com.apple.Notes")
        var monitorProject = "Initial screenshot project"
        var sourceSampleCount = 0
        var monitoredNames: [String] = []
        var monitoredSourceBundleIdentifiers: [String: String] = [:]
        var monitoredProjects: [String: String] = [:]
        concreteMonitor.sourceApplicationAtDirectoryActivity = {
            sourceSampleCount += 1
            return monitorSource
        }
        concreteMonitor.projectAtDirectoryActivity = { monitorProject }
        concreteMonitor.onNewScreenshot = { url, application, projectName in
            monitoredNames.append(url.lastPathComponent)
            monitoredSourceBundleIdentifiers[url.lastPathComponent] = application?.bundleIdentifier
            monitoredProjects[url.lastPathComponent] = projectName
        }
        try concreteMonitor.start()
        try await Task.sleep(for: .milliseconds(100))
        try expect(monitoredNames.isEmpty, "Screenshot monitoring baselines existing files")
        try pngData(red: 0.8).write(to: monitorFolder.appendingPathComponent("new.png"), options: .atomic)
        try await waitUntil { sourceSampleCount > 0 }
        monitorSource = AutoCaptureSourceApplication(name: "Preview", bundleIdentifier: "com.apple.Preview")
        monitorProject = "Later screenshot project"
        try await waitUntil { monitoredNames.contains("new.png") }
        try expect(monitoredNames == ["new.png"]
                   && monitoredSourceBundleIdentifiers["new.png"] == "com.apple.Notes"
                   && monitoredProjects["new.png"] == "Initial screenshot project",
                   "A complete screenshot emits once with the app and project sampled at the first directory activity")

        let partialData = try pngData(red: 0.62)
        let splitIndex = partialData.count / 2
        let partialURL = monitorFolder.appendingPathComponent("partial.png")
        try Data(partialData.prefix(splitIndex)).write(to: partialURL)
        try await Task.sleep(for: .milliseconds(240))
        try expect(!monitoredNames.contains("partial.png"),
                   "A stable-size file is not emitted while ImageIO still reports an incomplete decode")

        let partialHandle = try FileHandle(forWritingTo: partialURL)
        _ = try partialHandle.seekToEnd()
        try partialHandle.write(contentsOf: Data(partialData.suffix(from: splitIndex)))
        try partialHandle.close()
        try await waitUntil { monitoredNames.contains("partial.png") }
        try expect(monitoredNames.filter { $0 == "partial.png" }.count == 1,
                   "An incomplete screenshot emits once after its size stabilizes and decoding completes")

        let namesBeforePDF = monitoredNames
        let pdfURL = monitorFolder.appendingPathComponent("not-a-screenshot.pdf")
        try Data("%PDF-1.4\n% ignored by screenshot monitoring\n%%EOF\n".utf8).write(to: pdfURL)
        try await Task.sleep(for: .milliseconds(240))
        try expect(monitoredNames == namesBeforePDF,
                   "The screenshot folder monitor ignores new PDF documents")
        concreteMonitor.stop()

        privateBoard.clearContents()
        print("PASS: \(checks) auto-capture service checks")
    }
}

private func XCTUnwrap<T>(_ value: T?) throws -> T {
    guard let value else {
        throw NSError(domain: "DaBinAutoCaptureServiceTests", code: 998,
                      userInfo: [NSLocalizedDescriptionKey: "Expected a non-nil test value."])
    }
    return value
}
