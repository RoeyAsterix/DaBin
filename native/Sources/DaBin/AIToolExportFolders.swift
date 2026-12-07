import Foundation
import Combine

/// Each optional link remembers one user-picked export folder. Loading preferences
/// reads only the display name and bookmark bytes. Disk access starts on request.
@MainActor
final class AIToolExportFolders: ObservableObject {
    private struct Link: Codable {
        let id: UUID
        let name: String
        let bookmark: Data
        let identity: Identity?
        let providerName: String?
    }
    private struct Identity: Codable, Equatable {
        let volume: String
        let file: UInt64

        init?(_ values: URLResourceValues) {
            guard let volume = values.volumeUUIDString,
                  let file = values.allValues[.fileIdentifierKey] as? NSNumber else { return nil }
            self.volume = volume
            self.file = file.uint64Value
        }
    }
    private static let key = "DaBin.aiTools.exportFolders.v1"
    var onLinkChanged: ((AIToolProvider) -> Void)?
    private let defaults: UserDefaults?
    @Published private var links: [String: Link]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        links = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Link].self, from: $0) } ?? [:]
    }

    /// Keep explicit links available when the application is removed, renamed,
    /// or on-device model discovery is turned off. Raw IDs never derive from titles.
    var connectedProviders: [AIToolProvider] {
        links.compactMap { key, link in
            if let known = AIToolProvider.allCases.first(where: { $0.rawValue == key && $0.supportsExportFolder }) {
                return known
            }
            guard key.hasPrefix("app:"), let title = link.providerName,
                  let app = AIToolProvider.discoveredApp(bundleIdentifier: String(key.dropFirst(4)), name: title),
                  app.rawValue == key else { return nil }
            return app
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.rawValue < $1.rawValue : order == .orderedAscending
        }
    }

    func name(for provider: AIToolProvider) -> String? { links[provider.rawValue]?.name }
    func id(for provider: AIToolProvider) -> UUID? { links[provider.rawValue]?.id }
    func sourceIdentity(for provider: AIToolProvider) -> String? {
        guard let link = links[provider.rawValue] else { return nil }
        guard let identity = link.identity else { return link.id.uuidString }
        return identity.volume + "/" + String(identity.file)
    }
    func isConnected(_ provider: AIToolProvider) -> Bool { id(for: provider) != nil }

    func connect(_ selected: URL, to provider: AIToolProvider) throws {
        guard provider.supportsExportFolder, selected.isFileURL else {
            throw CaptureStoreError.invalidOriginal("Choose an export folder for this tool.")
        }
        if case let .discovered(bundleID, name) = provider {
            guard let valid = AIToolProvider.discoveredApp(bundleIdentifier: bundleID, name: name),
                  valid.rawValue == provider.rawValue, valid.title == name else {
                throw CaptureStoreError.invalidOriginal("Choose an installed tool with a valid application identifier.")
            }
        }
        let granted = selected.startAccessingSecurityScopedResource()
        defer { if granted { selected.stopAccessingSecurityScopedResource() } }
        let identity = try directoryIdentity(selected)
        let bookmark = try selected.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                 includingResourceValuesForKeys: nil, relativeTo: nil)
        var updated = links
        updated[provider.rawValue] = Link(id: UUID(), name: selected.lastPathComponent, bookmark: bookmark,
                                          identity: identity, providerName: provider.title)
        try persist(updated)
        onLinkChanged?(provider)
    }

    func disconnect(_ provider: AIToolProvider) throws {
        var updated = links
        updated.removeValue(forKey: provider.rawValue)
        try persist(updated)
        onLinkChanged?(provider)
    }

    func withFolder<T>(for provider: AIToolProvider, perform: @MainActor (URL) async throws -> T) async throws -> T {
        let access = try accessFolder(for: provider)
        defer { withExtendedLifetime(access) {} }
        return try await perform(access.url)
    }

    final class Access {
        let url: URL
        fileprivate init(url: URL) { self.url = url }
        deinit { url.stopAccessingSecurityScopedResource() }
    }

    func accessFolder(for provider: AIToolProvider) throws -> Access {
        guard let link = links[provider.rawValue] else {
            throw CaptureStoreError.invalidOriginal("Connect an export folder first.")
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: link.bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              !stale, url.startAccessingSecurityScopedResource() else {
            throw CaptureStoreError.invalidOriginal("Choose the export folder again to restore access.")
        }
        let access = Access(url: url)
        let current = try directoryIdentity(url)
        if let expected = link.identity, expected != current {
            throw CaptureStoreError.invalidOriginal("The linked folder has changed. Choose it again to restore access.")
        }
        return access
    }

    private func directoryIdentity(_ url: URL) throws -> Identity? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let values = try fresh.resourceValues(forKeys: [.isDirectoryKey, .isAliasFileKey, .isSymbolicLinkKey, .isPackageKey,
                                                         .fileIdentifierKey, .volumeUUIDStringKey])
        guard values.isDirectory == true, values.isAliasFile != true, values.isSymbolicLink != true, values.isPackage != true else {
            throw CaptureStoreError.invalidOriginal("Choose a regular folder containing your exported files.")
        }
        return Identity(values)
    }

    private func persist(_ updated: [String: Link]) throws {
        let data = try JSONEncoder().encode(updated)
        defaults?.set(data, forKey: Self.key)
        links = updated
    }

    /// File picker navigation is unrestricted by macOS; constrain accepted items
    /// to the chosen folder, even when an intermediate directory is a symlink.
    static func contains(_ file: URL, in folder: URL) -> Bool {
        guard file.isFileURL else { return false }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let path = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return path.count > root.count && path.starts(with: root)
    }
}

struct AIToolExportImportResult {
    var saved = 0
    var alreadySaved = 0
    var failures: [String] = []
    var interruption: String?
}
