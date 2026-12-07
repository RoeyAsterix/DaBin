import Foundation

struct MCPConfigurationLink: Identifiable, Codable, Sendable {
    let id: UUID
    let host: MCPHost
    let fileName: String
    let bookmark: Data
    let selectedPath: String
}

struct MCPConfigurationReview: Identifiable, Sendable {
    var id: UUID { link.id }
    let link: MCPConfigurationLink
    let servers: [MCPServerDeclaration]
    let error: String?

    /// Match the selected configuration first so a host or project-folder query reveals its servers.
    func matching(_ term: String) -> Self? {
        if term.isEmpty || link.host.title.localizedStandardContains(term)
            || link.selectedPath.localizedStandardContains(term) { return self }
        let filtered = servers.filter { $0.name.localizedStandardContains(term) }
        return filtered.isEmpty ? nil : Self(link: link, servers: filtered, error: error)
    }
}

/// Persist only the user's file grant. Re-read the declarations on review so deleted or
/// disabled servers and rotated configurations cannot leave stale connection offers.
enum MCPConfigurationAccess {
    static let defaultsKey = "DaBin.aiTools.mcpConfigurationFiles.v1"

    static func load(from defaults: UserDefaults) -> [MCPConfigurationLink] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([MCPConfigurationLink].self, from: data)) ?? []
    }

    static func save(_ links: [MCPConfigurationLink], to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(links), forKey: defaultsKey)
    }

    static func makeLink(host: MCPHost, selected: URL, id: UUID) throws -> MCPConfigurationLink {
        let started = selected.startAccessingSecurityScopedResource()
        defer { if started { selected.stopAccessingSecurityScopedResource() } }
        _ = try MCPConfiguration.read(selected, host: host)
        let data = try selected.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                            includingResourceValuesForKeys: nil, relativeTo: nil)
        return .init(id: id, host: host, fileName: selected.lastPathComponent, bookmark: data,
                     selectedPath: selected.standardizedFileURL.path)
    }

    static func review(_ link: MCPConfigurationLink) -> MCPConfigurationReview {
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: link.bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale, url.startAccessingSecurityScopedResource() else { throw MCPConfigError.stale }
            defer { url.stopAccessingSecurityScopedResource() }
            return .init(link: link, servers: try MCPConfiguration.read(url, host: link.host), error: nil)
        } catch {
            let explanation = (error as? MCPConfigError)?.localizedDescription ?? MCPConfigError.stale.localizedDescription
            return .init(link: link, servers: [], error: explanation)
        }
    }
}
