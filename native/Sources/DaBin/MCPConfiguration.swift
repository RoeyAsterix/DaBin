import Darwin
import Foundation

enum MCPHost: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex, claude, cursor, vscode, windsurf
    var id: Self { self }
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Desktop"
        case .cursor: "Cursor"
        case .vscode: "VS Code"
        case .windsurf: "Windsurf"
        }
    }
    var bundleID: String {
        switch self {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .vscode: "com.microsoft.VSCode"
        case .windsurf: "com.exafunction.windsurf"
        }
    }
    private var configurationPath: String {
        switch self {
        case .codex: ".codex/config.toml"
        case .claude: "Library/Application Support/Claude/claude_desktop_config.json"
        case .cursor: ".cursor/mcp.json"
        case .vscode: "Library/Application Support/Code/User/mcp.json"
        case .windsurf: ".codeium/windsurf/mcp_config.json"
        }
    }
    func candidate(home: URL, codexHome: String?) -> URL {
        if self == .codex, let codexHome, codexHome.hasPrefix("/") {
            return URL(fileURLWithPath: codexHome, isDirectory: true).appendingPathComponent("config.toml")
        }
        return home.appendingPathComponent(configurationPath)
    }
    func accepts(_ file: URL) -> Bool {
        file.isFileURL && file.lastPathComponent == (configurationPath as NSString).lastPathComponent
    }
}

struct MCPServerDeclaration: Identifiable, Equatable, Sendable {
    let name: String
    let endpoint: URL?
    let disabled: Bool
    var id: String { name }

    // Only anonymous HTTPS endpoints with conventional paths can be offered directly.
    // Configuration values can contain tokens in arbitrary places, including URL paths.
    static func anonymousEndpoint(_ config: [String: Any]) -> URL? {
        let benignKeys: Set<String> = ["type", "url", "serverUrl", "enabled", "disabled"]
        guard Set(config.keys).isSubset(of: benignKeys),
              config["type"] == nil || config["type"] as? String == "http",
              let raw = (config["url"] ?? config["serverUrl"]) as? String,
              publicCatalogs.contains(raw)
        else { return nil }
        return URL(string: raw)
    }

    // Direct review supports these published, credential-free catalogs. Other configurations
    // still appear in discovery and are available through their original host.
    static let publicCatalogs: Set<String> = [
        "https://learn.microsoft.com/api/mcp", "https://mcp.deepwiki.com/mcp", "https://mcp.context7.com/mcp"
    ]
}

enum MCPConfigError: LocalizedError {
    case unreadable, oversized, format, tooMany, stale
    var errorDescription: String? {
        switch self {
        case .unreadable: "Choose the host’s readable configuration file."
        case .oversized: "This configuration exceeds the 1 MB review limit."
        case .format: "DaBin could not read this configuration format."
        case .tooMany: "This configuration contains too many servers to review."
        case .stale: "Choose the configuration again to renew access."
        }
    }
}

enum MCPConfiguration {
    static let byteLimit = 1024 * 1024

    // Probe fixed filenames only. No directory enumeration or configuration contents are needed.
    static func suggestions() -> [MCPHost: URL] {
        guard let path = getpwuid(getuid())?.pointee.pw_dir else { return [:] }
        let home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        let custom = ProcessInfo.processInfo.environment["CODEX_HOME"]
        var result: [MCPHost: URL] = [:]
        for host in MCPHost.allCases {
            let url = host.candidate(home: home, codexHome: custom)
            var s = stat()
            if lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG { result[host] = url }
        }
        return result
    }

    static func read(_ file: URL, host: MCPHost) throws -> [MCPServerDeclaration] {
        guard host.accepts(file) else { throw MCPConfigError.format }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw MCPConfigError.unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { throw MCPConfigError.unreadable }
        guard metadata.st_size <= byteLimit else { throw MCPConfigError.oversized }
        let data = try handle.read(upToCount: byteLimit + 1) ?? Data()
        guard data.count <= byteLimit else { throw MCPConfigError.oversized }
        return try declarations(in: data, host: host)
    }

    static func declarations(in data: Data, host: MCPHost) throws -> [MCPServerDeclaration] {
        guard data.count <= byteLimit else { throw MCPConfigError.oversized }
        if host == .codex { return try MCPCodexDeclarations.parse(data) }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: host == .vscode ? [.json5Allowed] : []) as? [String: Any] else {
            throw MCPConfigError.format
        }
        let value = root[host == .vscode ? "servers" : "mcpServers"]
        guard let value else { return [] }
        guard let servers = value as? [String: Any] else { throw MCPConfigError.format }
        guard servers.count <= 256 else { throw MCPConfigError.tooMany }
        return servers.compactMap { name, value -> MCPServerDeclaration? in
            guard validName(name), let config = value as? [String: Any] else { return nil }
            let disabled = config["disabled"] as? Bool == true || config["enabled"] as? Bool == false
            let endpoint = disabled ? nil : MCPServerDeclaration.anonymousEndpoint(config)
            return MCPServerDeclaration(name: name, endpoint: endpoint, disabled: disabled)
        }.sorted { $0.name < $1.name }
    }

    static func validName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, name.first != " ", name.last != " " else { return false }
        var hasLetterOrNumber = false
        for scalar in name.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                hasLetterOrNumber = true
            default:
                guard scalar == " " || scalar == "." || scalar == "_" || scalar == "-" else { return false }
            }
        }
        return hasLetterOrNumber
    }
}

extension MCPHost {
    // These two importers record actual host usage. Aliases in different hosts can
    // point to entirely different servers, even when their configured names match.
    var recordedSource: String? {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        default: nil
        }
    }
}

enum MCPRecordedUse {
    static func matches(server: String, selectedProject: String?, recordedProject: String?, deleted: Bool,
                        names: [String]?) -> Bool {
        !deleted && (selectedProject == nil || selectedProject == recordedProject) && names?.contains(server) == true
    }
}
