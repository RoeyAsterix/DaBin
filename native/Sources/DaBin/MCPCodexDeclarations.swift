import Foundation

/// Reads the table-based mcp_servers format documented by Codex. Other TOML settings can
/// contain multiline strings or arrays that look like declaration headers; skip those lexically.
enum MCPCodexDeclarations {
    static func parse(_ data: Data) throws -> [MCPServerDeclaration] {
        guard let text = String(data: data, encoding: .utf8) else { throw MCPConfigError.format }
        let table = try NSRegularExpression(pattern: #"^\[\s*mcp_servers\s*\.\s*(?:"([^"\\]+)"|'([^']+)'|([A-Za-z0-9_-]+))\s*(\]|\.)"#)
        var active: String?
        var definitions: [String: [String: Any]] = [:]
        var lexer = TOMLLineState()
        for line in text.components(separatedBy: .newlines) {
            let topLevel = lexer.atTopLevel
            let clean = lexer.stripComment(line).trimmingCharacters(in: .whitespaces)
            guard topLevel, !clean.isEmpty else { continue }
            if clean.first == "[" {
                active = nil
                let ns = clean as NSString
                guard let match = table.firstMatch(in: clean, range: NSRange(location: 0, length: ns.length)),
                      let key = (1...3).compactMap({ match.range(at: $0) }).first(where: { $0.location != NSNotFound })
                else { continue }
                let name = ns.substring(with: key)
                guard MCPConfiguration.validName(name) else { continue }
                if ns.substring(with: match.range(at: 4)) == "." {
                    // A nested auth/env/headers table precludes direct review.
                    definitions[name, default: [:]]["nested"] = true
                } else if NSMaxRange(match.range) == ns.length {
                    active = name
                    if definitions[name] == nil { definitions[name] = [:] }
                }
                guard definitions.count <= 256 else { throw MCPConfigError.tooMany }
            } else if let name = active {
                guard let equal = clean.firstIndex(of: "=") else { definitions[name]?["unknown"] = true; continue }
                let key = clean[..<equal].trimmingCharacters(in: .whitespaces)
                let value = clean[clean.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "url" where value.count >= 2 && (value.first == "\"" || value.first == "'") && value.first == value.last:
                    definitions[name]?["url"] = String(value.dropFirst().dropLast())
                case "enabled" where value == "true" || value == "false": definitions[name]?["enabled"] = value == "true"
                default: definitions[name]?["unknown"] = true
                }
            }
        }
        guard lexer.atTopLevel else { throw MCPConfigError.format }
        return definitions.map { name, fields in
            let disabled = fields["enabled"] as? Bool == false
            return MCPServerDeclaration(name: name, endpoint: disabled ? nil : MCPServerDeclaration.anonymousEndpoint(fields),
                                        disabled: disabled)
        }.sorted { $0.name < $1.name }
    }

    private struct TOMLLineState {
        var triple: Character?
        var depth = 0
        var atTopLevel: Bool { triple == nil && depth == 0 }

        mutating func stripComment(_ line: String) -> Substring {
            var single: Character?
            var i = line.startIndex
            while i < line.endIndex {
                let c = line[i]
                let next = line.index(after: i)
                if c == "\\", triple == "\"" || single == "\"" {
                    i = next == line.endIndex ? next : line.index(after: next)
                    continue
                }
                if c == "\"" || c == "'" {
                    let count = line[i...].prefix(5).prefix(while: { $0 == c }).count
                    if triple == c, count >= 3 {
                        triple = nil
                        i = line.index(i, offsetBy: min(count, 5))
                        continue
                    }
                    if triple == nil, single == nil, count >= 3 {
                        triple = c
                        i = line.index(i, offsetBy: 3)
                        continue
                    }
                    if triple == nil {
                        if single == c { single = nil } else if single == nil { single = c }
                    }
                } else if triple == nil, single == nil {
                    if c == "#" { return line[..<i] }
                    if c == "[" || c == "{" { depth += 1 }
                    if c == "]" || c == "}" { depth = max(0, depth - 1) }
                }
                i = next
            }
            return line[...]
        }
    }
}
