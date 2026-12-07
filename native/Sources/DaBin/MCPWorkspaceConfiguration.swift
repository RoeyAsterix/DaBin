import Darwin
import Foundation

struct MCPWorkspaceConfiguration: Identifiable, Equatable, Sendable {
    let host: MCPHost
    let file: URL
    let relativePath: String
    var id: URL { file }

    /// Only check project-level declarations at documented locations. This pass
    /// reads metadata and never enters a linked directory or opens a config file.
    static func find(in root: URL) throws -> [Self] {
        guard root.isFileURL else { throw MCPConfigError.unreadable }
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let rootFD = open(root.path, directoryFlags)
        guard rootFD >= 0 else { throw MCPConfigError.unreadable }
        defer { close(rootFD) }

        let candidates: [(MCPHost, String, String)] = [
            (.codex, ".codex", "config.toml"),
            (.cursor, ".cursor", "mcp.json"),
            (.vscode, ".vscode", "mcp.json")
        ]
        var matches: [Self] = []
        for (host, directory, filename) in candidates {
            try Task.checkCancellation()
            let fd = openat(rootFD, directory, directoryFlags)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var metadata = stat()
            guard fstatat(fd, filename, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                  metadata.st_mode & S_IFMT == S_IFREG else { continue }
            let path = directory + "/" + filename
            matches.append(Self(host: host, file: root.appendingPathComponent(path), relativePath: path))
        }
        return matches
    }
}
