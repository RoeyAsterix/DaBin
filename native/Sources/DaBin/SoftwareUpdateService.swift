import AppKit
import Combine
import CryptoKit
import Foundation
import Darwin
import Security

enum SoftwareUpdatePhase: Equatable {
    case idle
    case checking
    case updateAvailable
    case downloading
    case installerOpened
    case upToDate
    case failed
    case storeManaged
}

struct SoftwareUpdateAsset: Codable, Equatable {
    let name: String
    let url: URL
    let bytes: Int64
    let sha256: String
}

struct SoftwareReleaseManifest: Codable, Equatable {
    let schemaVersion: Int
    let bundleIdentifier: String
    let version: String
    let buildNumber: String
    let architecture: String
    let minimumMacOS: String
    let sourceFingerprint: String
    let releasePageURL: URL
    let asset: SoftwareUpdateAsset

    func validate() throws {
        guard schemaVersion == 1 else { throw SoftwareUpdateError.message("This update feed uses an unsupported format.") }
        guard bundleIdentifier == SoftwareUpdateConfiguration.bundleIdentifier else {
            throw SoftwareUpdateError.message("The release is for a different application.")
        }
        guard SoftwareUpdateConfiguration.numericVersion(version),
              let build = Int(buildNumber), build > 0 else {
            throw SoftwareUpdateError.message("The release has an invalid version.")
        }
        guard architecture == "arm64" else {
            throw SoftwareUpdateError.message("The release is not for Apple Silicon.")
        }
        guard SoftwareUpdateConfiguration.numericVersion(minimumMacOS),
              SoftwareUpdateConfiguration.compareVersions(minimumMacOS, SoftwareUpdateConfiguration.currentMacOS) <= 0 else {
            throw SoftwareUpdateError.message("This update needs a newer version of macOS.")
        }
        guard sourceFingerprint.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw SoftwareUpdateError.message("The release source fingerprint is invalid.")
        }
        let expectedName = "DaBin-\(version)-Update.zip"
        guard asset.name == expectedName, asset.bytes > 0, asset.bytes <= SoftwareUpdateConfiguration.maximumAssetBytes,
              asset.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw SoftwareUpdateError.message("The release package description is invalid.")
        }
        try SoftwareUpdateConfiguration.validateReleaseAssetURL(asset.url, version: version, name: expectedName)
        try SoftwareUpdateConfiguration.validateReleasePageURL(releasePageURL, version: version)
    }
}

enum SoftwareUpdateError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

enum SoftwareUpdateConfiguration {
    static let bundleIdentifier = "com.dabin.mac"
    static let repositoryOwner = "RoeyAsterix"
    static let repositoryName = "DaBin"
    static let manifestKey = "DaBinUpdateManifestURL"
    static let helperBundleIdentifier = "com.dabin.mac.updater.local"
    static let maximumManifestBytes = 64 * 1024
    static let maximumAssetBytes: Int64 = 1_073_741_824
    static let latestReleasePageURL = URL(
        string: "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/latest"
    )!

    static var currentMacOS: String {
        let value = ProcessInfo.processInfo.operatingSystemVersion
        return "\(value.majorVersion).\(value.minorVersion).\(value.patchVersion)"
    }

    static func manifestURL(bundle: Bundle = .main) -> URL? {
        let expected = "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/latest/download/DaBin-update.json"
        guard let value = bundle.object(forInfoDictionaryKey: manifestKey) as? String else {
            return URL(string: expected)
        }
        guard let url = URL(string: value) else { return nil }
        return url.absoluteString == expected ? url : nil
    }

    static func numericVersion(_ value: String) -> Bool {
        guard value.range(of: "^[0-9]+(?:\\.[0-9]+){0,2}$", options: .regularExpression) != nil else { return false }
        return value.split(separator: ".").allSatisfy { Int($0) != nil }
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? -1 : 1 }
        }
        return 0
    }

    static func validateReleaseAssetURL(_ url: URL, version: String, name: String) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host?.lowercased() == "github.com",
              components.port == nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path == "/\(repositoryOwner)/\(repositoryName)/releases/download/v\(version)/\(name)" else {
            throw SoftwareUpdateError.message("The update package is not hosted by DaBin’s GitHub release channel.")
        }
    }

    static func validateReleasePageURL(_ url: URL, version: String) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host?.lowercased() == "github.com",
              components.port == nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path == "/\(repositoryOwner)/\(repositoryName)/releases/tag/v\(version)" else {
            throw SoftwareUpdateError.message("The release page is not part of DaBin’s GitHub repository.")
        }
    }

    static func isTrustedTransferURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", components.port == nil,
              components.user == nil, components.password == nil, components.fragment == nil,
              let host = components.host?.lowercased() else { return false }
        // GitHub's release CDN uses signed query parameters. Allow those, but
        // never arbitrary githubusercontent subdomains or an HTTPS port override.
        return ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"].contains(host)
    }

    static func validateGitHubResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, isTrustedTransferURL(url) else {
            throw SoftwareUpdateError.message("GitHub did not return a trusted update response.")
        }
    }
}

/// Reject an untrusted redirect before URLSession contacts its destination.
/// Checking only the final response cannot undo a request already sent there.
final class SoftwareUpdateRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, SoftwareUpdateConfiguration.isTrustedTransferURL(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

struct SoftwareUpdateTransport {
    let loadData: (URL) async throws -> (Data, URLResponse)
    /// The returned temporary file is owned by the caller, which removes it after use.
    let download: (URL, Int64) async throws -> (URL, URLResponse)

    /// Keep the manifest's existing limit at the receive boundary, before an
    /// entire response can become Data. The session retains the redirect guard.
    /// The injected closures above remain available to service-level fixtures.
    static func boundedManifest(from url: URL, session: URLSession) async throws -> (Data, URLResponse) {
        guard SoftwareUpdateConfiguration.isTrustedTransferURL(url) else {
            throw SoftwareUpdateError.message("The update request is outside DaBin’s HTTPS GitHub release channel.")
        }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(from: url)
        return try await withTaskCancellationHandler {
            // Stop the actual transfer on oversize, invalid response, stream
            // error or early exit. Cancellation after headers also stops it.
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            try SoftwareUpdateConfiguration.validateGitHubResponse(response)
            let limit = SoftwareUpdateConfiguration.maximumManifestBytes
            guard response.expectedContentLength <= Int64(limit) else {
                throw SoftwareUpdateError.message("The update description is unexpectedly large.")
            }
            var data = Data()
            data.reserveCapacity(limit)
            for try await byte in bytes {
                try Task.checkCancellation()
                // Unknown or incorrect Content-Length never bypasses this
                // delivered-byte check. Reject before appending the excess byte.
                guard data.count < limit else {
                    throw SoftwareUpdateError.message("The update description is unexpectedly large.")
                }
                data.append(byte)
            }
            try Task.checkCancellation()
            return (data, response)
        } onCancel: {
            bytes.task.cancel()
        }
    }

    /// Bound the bytes written to disk even when Content-Length is absent or
    /// misleading. The manifest size is independently checked again with SHA-256
    /// before the downloaded file is copied into the update cache.
    static func boundedArchive(from url: URL, expectedBytes: Int64, session: URLSession,
                               temporaryDirectory: URL = FileManager.default.temporaryDirectory) async throws -> (URL, URLResponse) {
        guard SoftwareUpdateConfiguration.isTrustedTransferURL(url) else {
            throw SoftwareUpdateError.message("The update download is outside DaBin’s HTTPS GitHub release channel.")
        }
        guard expectedBytes > 0, expectedBytes <= SoftwareUpdateConfiguration.maximumAssetBytes else {
            throw SoftwareUpdateError.message("The update package has an invalid size limit.")
        }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(from: url)
        return try await withTaskCancellationHandler {
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            try SoftwareUpdateConfiguration.validateGitHubResponse(response)
            guard response.expectedContentLength <= expectedBytes else {
                throw SoftwareUpdateError.message("The update package exceeds its published size.")
            }
            let temporary = temporaryDirectory.appendingPathComponent("DaBin-download-\(UUID().uuidString).zip")
            let descriptor = temporary.path.withCString {
                Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            }
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var succeeded = false
            defer {
                try? handle.close()
                if !succeeded { try? FileManager.default.removeItem(at: temporary) }
            }
            let chunkBytes = 64 * 1024
            var buffer = Data()
            buffer.reserveCapacity(chunkBytes)
            var received: Int64 = 0
            for try await byte in bytes {
                guard received < expectedBytes else {
                    try Task.checkCancellation()
                    throw SoftwareUpdateError.message("The update package exceeds its published size.")
                }
                received += 1
                buffer.append(byte)
                if buffer.count == chunkBytes {
                    // onCancel stops URLSession immediately. Check again before
                    // each bounded disk write, without an atomic task-state
                    // lookup for every byte of a potentially 1 GiB archive.
                    try Task.checkCancellation()
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try Task.checkCancellation()
            guard received == expectedBytes else {
                throw SoftwareUpdateError.message("The update package is smaller than its published size.")
            }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            try handle.close()
            succeeded = true
            return (temporary, response)
        } onCancel: {
            bytes.task.cancel()
        }
    }

    static func live() -> SoftwareUpdateTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 180
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration,
                                 delegate: SoftwareUpdateRedirectGuard(), delegateQueue: nil)
        return SoftwareUpdateTransport(
            loadData: { url in
                guard SoftwareUpdateConfiguration.isTrustedTransferURL(url) else {
                    throw SoftwareUpdateError.message("The update request is outside DaBin’s HTTPS GitHub release channel.")
                }
                return try await boundedManifest(from: url, session: session)
            },
            download: { url, expectedBytes in
                try await boundedArchive(from: url, expectedBytes: expectedBytes, session: session)
            }
        )
    }
}

#if DABIN_DIRECT_UPDATES
@MainActor
final class SoftwareUpdateService: ObservableObject {
    typealias HelperValidator = (URL) throws -> Void
    typealias InstallerLauncher = (URL, URL) async throws -> Void

    @Published private(set) var phase: SoftwareUpdatePhase = .idle
    @Published private(set) var availableRelease: SoftwareReleaseManifest?
    @Published private(set) var message = "Updates are checked only when you choose."

    let currentVersion: String
    let currentBuild: String
    let isDirectChannel: Bool

    private let manifestURL: URL?
    private let transport: SoftwareUpdateTransport
    private let updatesDirectory: URL
    private let updateCache: DailyArchive
    private let helperURL: URL
    private let validateHelper: HelperValidator
    private let launchInstaller: InstallerLauncher
    private var operation: Task<Void, Never>?
    private var operationID = UUID()
    private var downloadedArchive: URL?

    convenience init(bundle: Bundle = .main) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/DaBin Update.app")
        self.init(
            currentVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0",
            currentBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
            manifestURL: SoftwareUpdateConfiguration.manifestURL(bundle: bundle),
            transport: .live(),
            updatesDirectory: support.appendingPathComponent("DaBin/Updates", isDirectory: true),
            helperURL: helper,
            validateHelper: Self.validateBundledHelper,
            launchInstaller: Self.openInstaller
        )
    }

    init(currentVersion: String, currentBuild: String, manifestURL: URL?,
         transport: SoftwareUpdateTransport, updatesDirectory: URL, helperURL: URL,
         validateHelper: @escaping HelperValidator,
         launchInstaller: @escaping InstallerLauncher) {
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.manifestURL = manifestURL
        self.transport = transport
        self.updatesDirectory = updatesDirectory.standardizedFileURL
        self.updateCache = DailyArchive(root: updatesDirectory.standardizedFileURL.deletingLastPathComponent())
        self.helperURL = helperURL.standardizedFileURL
        self.validateHelper = validateHelper
        self.launchInstaller = launchInstaller
        isDirectChannel = manifestURL != nil
        if manifestURL == nil {
            phase = .failed
            message = "The direct update channel is not configured in this build."
        }
    }

    var isBusy: Bool { phase == .checking || phase == .downloading }
    var canCheck: Bool { isDirectChannel && !isBusy }
    var canInstall: Bool { phase == .updateAvailable && availableRelease != nil }
    var releasePageURL: URL? {
        availableRelease?.releasePageURL
            ?? (isDirectChannel ? SoftwareUpdateConfiguration.latestReleasePageURL : nil)
    }
    var versionLabel: String { "DaBin \(currentVersion) (\(currentBuild))" }

    func checkForUpdates() {
        guard canCheck, let manifestURL else { return }
        begin { [weak self] identifier in
            guard let self else { return }
            self.phase = .checking
            self.message = "Checking GitHub Releases…"
            self.availableRelease = nil
            self.downloadedArchive = nil
            do {
                let (data, response) = try await self.transport.loadData(manifestURL)
                try Task.checkCancellation()
                guard data.count <= SoftwareUpdateConfiguration.maximumManifestBytes else {
                    throw SoftwareUpdateError.message("The update description is unexpectedly large.")
                }
                try SoftwareUpdateConfiguration.validateGitHubResponse(response)
                let release = try JSONDecoder().decode(SoftwareReleaseManifest.self, from: data)
                try release.validate()
                guard self.operationID == identifier else { return }
                guard let build = Int(release.buildNumber), let installed = Int(self.currentBuild),
                      SoftwareUpdateConfiguration.numericVersion(self.currentVersion) else {
                    throw SoftwareUpdateError.message("The installed DaBin version could not be compared safely.")
                }
                if build > installed && SoftwareUpdateConfiguration.compareVersions(release.version, self.currentVersion) < 0 {
                    throw SoftwareUpdateError.message("The update feed tried to offer an older DaBin version.")
                }
                if build > installed {
                    self.availableRelease = release
                    self.phase = .updateAvailable
                    self.message = "DaBin \(release.version) is ready to download."
                } else {
                    self.phase = .upToDate
                    self.message = "You’re up to date with DaBin \(self.currentVersion)."
                }
            } catch is CancellationError {
                if self.operationID == identifier { self.phase = .idle; self.message = "Update check cancelled." }
            } catch {
                if self.operationID == identifier { self.fail(error) }
            }
        }
    }

    func downloadAndInstall() {
        guard canInstall, let release = availableRelease else { return }
        begin { [weak self] identifier in
            guard let self else { return }
            self.phase = .downloading
            self.message = "Downloading and verifying DaBin \(release.version)…"
            do {
                let archive = try await self.download(release)
                try Task.checkCancellation()
                try self.validateHelper(self.helperURL)
                guard self.operationID == identifier else { return }
                self.downloadedArchive = archive
                let handoffURL = try DaBinUpdateHandoff.create(package: archive,
                                                               sha256: release.asset.sha256,
                                                               in: self.updatesDirectory)
                do {
                    try await self.launchInstaller(self.helperURL, handoffURL)
                } catch {
                    try? FileManager.default.removeItem(at: handoffURL)
                    throw error
                }
                guard self.operationID == identifier else { return }
                self.phase = .installerOpened
                self.message = "The verified installer is open. Choose Update to continue."
            } catch is CancellationError {
                if self.operationID == identifier {
                    self.phase = .updateAvailable
                    self.message = "Download cancelled. DaBin \(release.version) is still available."
                }
            } catch {
                if self.operationID == identifier { self.fail(error) }
            }
        }
    }

    func cancel() {
        operationID = UUID()
        operation?.cancel()
        operation = nil
    }

    private func begin(_ work: @escaping (UUID) async -> Void) {
        operation?.cancel()
        let identifier = UUID()
        operationID = identifier
        operation = Task { [weak self] in
            await work(identifier)
            if self?.operationID == identifier { self?.operation = nil }
        }
    }

    private func fail(_ error: Error) {
        phase = .failed
        message = error.localizedDescription
    }

    private func download(_ release: SoftwareReleaseManifest) async throws -> URL {
        let directoryName = updatesDirectory.lastPathComponent
        try updateCache.ensureDirectory(directoryName)
        let destinationRelative = "\(directoryName)/\(release.asset.name)"
        let destination = try updateCache.safeURL(destinationRelative)
        if try Self.matches(release.asset, file: destination) { return destination }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }

        let (temporary, response) = try await transport.download(release.asset.url, release.asset.bytes)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try SoftwareUpdateConfiguration.validateGitHubResponse(response)
        try Task.checkCancellation()
        guard try Self.matches(release.asset, file: temporary) else {
            throw SoftwareUpdateError.message("The downloaded update did not match its published size and SHA-256 checksum.")
        }
        let partialRelative = "\(directoryName)/.\(release.asset.name).\(UUID().uuidString).partial"
        let partial = try updateCache.safeURL(partialRelative)
        defer { try? FileManager.default.removeItem(at: partial) }
        try FileManager.default.copyItem(at: temporary, to: partial)
        guard try Self.matches(release.asset, file: partial) else {
            throw SoftwareUpdateError.message("The verified update changed while it was saved.")
        }
        _ = try updateCache.safeURL(partialRelative)
        _ = try updateCache.safeURL(destinationRelative)
        try FileManager.default.moveItem(at: partial, to: destination)
        return destination
    }

    static func sha256(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw SoftwareUpdateError.message("The update download is not a normal file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            guard !data.isEmpty else { return false }
            hasher.update(data: data)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func matches(_ asset: SoftwareUpdateAsset, file: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == asset.bytes else { return false }
        return try sha256(file) == asset.sha256
    }

    private static func validateBundledHelper(_ url: URL) throws {
        let info = url.appendingPathComponent("Contents/Info.plist")
        guard let dictionary = NSDictionary(contentsOf: info) as? [String: Any],
              dictionary["CFBundleIdentifier"] as? String == SoftwareUpdateConfiguration.helperBundleIdentifier else {
            throw SoftwareUpdateError.message("The built-in DaBin installer is missing or has the wrong identity.")
        }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw SoftwareUpdateError.message("The built-in DaBin installer is not a normal application.")
        }
        try DaBinUpdatePublisherTrust.validate(url, identifier: SoftwareUpdateConfiguration.helperBundleIdentifier)
    }

    private static func openInstaller(_ url: URL, handoffURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = true
            configuration.allowsRunningApplicationSubstitution = false
            // App Sandbox deliberately strips OpenConfiguration.arguments.
            // A document-open event is the supported cross-application handoff and
            // carries the verified package path and checksum to the exact helper.
            NSWorkspace.shared.open([handoffURL], withApplicationAt: url,
                                    configuration: configuration) { application, error in
                if let error { continuation.resume(throwing: error) }
                else if application == nil {
                    continuation.resume(throwing: SoftwareUpdateError.message("macOS could not open the DaBin installer."))
                } else { continuation.resume() }
            }
        }
    }
}
#else
@MainActor
final class SoftwareUpdateService: ObservableObject {
    @Published private(set) var phase: SoftwareUpdatePhase = .storeManaged
    @Published private(set) var availableRelease: SoftwareReleaseManifest?
    @Published private(set) var message = "Updates for this build are delivered through the Mac App Store."
    let currentVersion: String
    let currentBuild: String
    let isDirectChannel = false
    var isBusy: Bool { false }
    var canCheck: Bool { false }
    var canInstall: Bool { false }
    var releasePageURL: URL? { nil }
    var versionLabel: String { "DaBin \(currentVersion) (\(currentBuild))" }

    init(bundle: Bundle = .main) {
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    func checkForUpdates() {}
    func downloadAndInstall() {}
    func cancel() {}
}
#endif
