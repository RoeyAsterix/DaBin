import Foundation

@main
struct MCPWorkspaceDiscoveryTests {
    static func main() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent("DaBin-MCP-workspace-" + UUID().uuidString)
        let root = parent.appendingPathComponent("Project", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: parent) }
        for path in [".codex/config.toml", ".cursor/mcp.json", ".vscode/mcp.json", "nested/.cursor/mcp.json"] {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Invalid content is intentional: identifying a candidate requires no config parse.
            try Data([0xff]).write(to: url)
        }
        let initial = try MCPWorkspaceConfiguration.find(in: root)
        precondition(initial.map(\.host) == [.codex, .cursor, .vscode])
        precondition(initial.map(\.relativePath) == [".codex/config.toml", ".cursor/mcp.json", ".vscode/mcp.json"])
        let outside = parent.appendingPathComponent("private")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let file = outside.appendingPathComponent("mcp.json")
        try Data("{}".utf8).write(to: file)
        let cursor = root.appendingPathComponent(".cursor")
        let vscodeFile = root.appendingPathComponent(".vscode/mcp.json")
        try fm.removeItem(at: cursor)
        try fm.createSymbolicLink(at: cursor, withDestinationURL: outside)
        try fm.removeItem(at: vscodeFile)
        try fm.createSymbolicLink(at: vscodeFile, withDestinationURL: file)
        let safe = try MCPWorkspaceConfiguration.find(in: root)
        precondition(safe.map(\.host) == [.codex])
        let alias = parent.appendingPathComponent("project-alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        do {
            _ = try MCPWorkspaceConfiguration.find(in: alias)
            preconditionFailure("Project scan should reject a symbolic-link root")
        } catch MCPConfigError.unreadable {}
        print("PASS project MCP discovery finds three documented locations, ignores nested configurations, and rejects linked roots, folders and files.")
    }
}
