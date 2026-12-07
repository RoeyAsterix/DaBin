import Foundation

@main
enum MCPConnectionTests {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func require(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(description: reason) }
    }

    static func main() async throws {
        try configFixtures()
        try reviewFixtures()
        try fileFixtures()
        try await catalogFixtures()
        try await transportFixtures()
        print("PASS MCP host configuration discovery, secrets, file bounds, project evidence, anonymous catalog protocol, and denial paths")
    }

    static func reviewFixtures() throws {
        let link = MCPConfigurationLink(id: UUID(), host: .cursor, fileName: "mcp.json", bookmark: Data(),
                                        selectedPath: "/fictional/Acme/.cursor/mcp.json")
        let declarations = (0..<256).map { MCPServerDeclaration(name: "Server-" + String($0), endpoint: nil, disabled: $0 == 100) }
        let review = MCPConfigurationReview(link: link, servers: declarations, error: nil)
        try require(review.matching("cÚrsor")?.servers.count == 256, "Host search lost servers")
        try require(review.matching("acme")?.servers.count == 256, "Project folder search")
        try require(review.matching("SERVER-100")?.servers.map(\.name) == ["Server-100"], "Find a server beyond the first page")
        try require(review.matching("absent") == nil, "Unrelated configuration matched")
        func sample(_ turn: String, _ seconds: Double, source: String = "Codex", project: String = "Acme",
                    output: String? = nil, servers: [String] = ["docs"]) -> Capture {
            let work = AIWorkMetadata(source: source, workspace: "/workspace", threadID: "launch", threadTitle: "Launch review",
                                      parentThreadID: nil, turnID: turn, occurredAt: Date(timeIntervalSince1970: seconds),
                                      prompt: "Review " + turn, outputID: output, path: nil, operation: nil, mcpServers: servers)
            let capture = Capture(kind: .ai, title: turn, aiWork: work)
            capture.projectName = project
            return capture
        }
        let monday = sample("Monday", 10), friday = sample("Friday", 50)
        let elsewhere = sample("Monday", 10, project: "Other")
        let alias = sample("Tuesday", 20, source: "Claude")
        let trash = sample("Trash", 100)
        trash.deletedAt = Date()
        let outputs = (0..<20).map { sample("Monday", 10, output: String($0)) }
        let captures = outputs + [alias, elsewhere, monday, friday, trash, sample("Wrong server", 30, servers: ["Docs"])]
        let history = MCPRecordedExchanges(captures: captures, server: "docs", host: .codex, project: "Acme")
        try require(history.sameSource.map(\.id) == [friday.id, monday.id] && history.otherSources.map(\.id) == [alias.id],
                    "Group one row per real turn and project, prefer prompt, order by date and separate aliases")
        try require(history.sameSource.filter { $0.matches("MONDAY") }.map(\.id) == [monday.id], "Filter by prompt")
        try require(!history.sameSource.contains(where: { $0.matches("Other") }), "Search leaked another project")
        let broad = MCPRecordedExchanges(captures: captures, server: "docs", host: .cursor, project: nil)
        try require(broad.sameSource.isEmpty && broad.otherSources.count == 4
                    && broad.otherSources.filter { $0.matches("Other") }.map(\.id) == [elsewhere.id],
                    "All projects keeps separate destinations and does not attribute other hosts")
        let one = MCPRecordedExchanges(captures: outputs, server: "docs", host: .codex, project: "Acme")
        let reversed = MCPRecordedExchanges(captures: Array(outputs.reversed()), server: "docs", host: .codex, project: "Acme")
        try require(one.count == 1 && one.sameSource[0].id == reversed.sameSource[0].id, "Stable output-only exchange")
    }

    static func configFixtures() throws {
        let publicURL = "https://learn.microsoft.com/api/mcp"
        let json = """
        {"mcpServers":{
           "Learn":{"url":"\(publicURL)"},
           "Credentialed":{"url":"\(publicURL)","headers":{"Authorization":"secret"}},
           "Local":{"command":"/never/execute","args":["secret"],"env":{"TOKEN":"secret"}},
           "Off":{"url":"\(publicURL)","disabled":true},
           "NestedPath":{"url":"https://learn.microsoft.com/api/mcp/secret"},
           "Query":{"url":"https://learn.microsoft.com/api/mcp?access_token=secret"},
           "Redirect":{"url":"https://example.com/mcp"},
           "Loopback":{"url":"https://127.0.0.1/mcp"},
           "Bad/name":{}}, "other":{"nested":{"mcpServers":{"Fake":{}}}}}
        """
        let names = try MCPConfiguration.declarations(in: Data(json.utf8), host: .claude)
        try require(names.count == 8 && names.filter { $0.endpoint != nil }.map(\.name) == ["Learn"], "Unexpected live catalog offer")
        try require(names.first { $0.name == "Off" }?.disabled == true, "Lost disabled state")
        try require(!String(describing: names).contains("secret"), "Retained a secret")
        let vscode = "{ // a comment\n servers: { Docs: { type: 'http', url: '\(publicURL)', }, }, }"
        let editors = try MCPConfiguration.declarations(in: Data(vscode.utf8), host: .vscode)
        try require(editors.count == 1 && editors[0].endpoint?.absoluteString == publicURL, "VS Code JSONC")
        let raw = #"""
        [other]
        description = """
        [mcp_servers.fake]
        """
        example = [
          "[mcp_servers.alsoFake]"
        ]
        [mcp_servers."with space"] # documentation
        url = "https://learn.microsoft.com/api/mcp"
        [mcp_servers."with space".http_headers]
        Authorization = "secret"
        [mcp_servers.docs]
        url = "https://learn.microsoft.com/api/mcp"
        [mcp_servers.off]
        enabled = false
        [mcp_servers.env_only.env]
        token = "secret"
        """#
        let codex = try MCPConfiguration.declarations(in: Data(raw.utf8), host: .codex)
        try require(codex.map(\.name) == ["docs","env_only","off","with space"], "False or missing TOML declaration")
        try require(codex.filter { $0.endpoint != nil }.map(\.name) == ["docs"], "TOML credentials eligible")
        try require(codex.first { $0.name == "off" }?.disabled == true, "Disabled TOML declaration")
        try require(!MCPRecordedUse.matches(server: "A", selectedProject: "one", recordedProject: "two", deleted: false, names: ["A"]), "Cross-project link")
        try require(!MCPRecordedUse.matches(server: "A", selectedProject: "one", recordedProject: "one", deleted: true, names: ["A"]), "Deleted link")
        try require(!MCPRecordedUse.matches(server: "A", selectedProject: nil, recordedProject: "one", deleted: false, names: ["B"]), "Unused server")
        try require(MCPRecordedUse.matches(server: "A", selectedProject: "one", recordedProject: "one", deleted: false, names: ["A"]), "Missing exact evidence")
        try require(MCPHost.claude.recordedSource == "Claude" && MCPHost.cursor.recordedSource == nil, "Host evidence mismatch")
        let home = URL(fileURLWithPath: "/tmp/test-home", isDirectory: true)
        try require(MCPHost.codex.candidate(home: home, codexHome: "/tmp/custom").path == "/tmp/custom/config.toml", "Codex home override")
        try require(MCPHost.vscode.candidate(home: home, codexHome: nil).lastPathComponent == "mcp.json", "VS Code location")
        do {
            _ = try MCPConfiguration.declarations(in: Data("{".utf8), host: .claude)
            throw Failure(description: "Malformed JSON accepted")
        } catch MCPConfigError.format {}
    }

    static func fileFixtures() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("dabin-mcp-fixture-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("mcp.json")
        try Data(#"{"mcpServers":{"local":{"command":"never-run"}}}"#.utf8).write(to: file)
        try require(try MCPConfiguration.read(file, host: .cursor).count == 1, "File read")
        let suite = "dabin-mcp-test-" + UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        let grant = try MCPConfigurationAccess.makeLink(host: .cursor, selected: file, id: UUID())
        try MCPConfigurationAccess.save([grant], to: settings)
        let restored = MCPConfigurationAccess.load(from: settings)
        try require(restored.count == 1 && restored[0].id == grant.id, "Read-only grant lost on restart")
        let first = MCPConfigurationAccess.review(restored[0])
        try require(first.error == nil && first.servers.map(\.name) == ["local"], "Approved grant did not resolve")
        try Data(#"{"mcpServers":{"different":{"command":"never-run"}}}"#.utf8).write(to: file)
        try require(MCPConfigurationAccess.review(restored[0]).servers.map(\.name) == ["different"], "Configuration edits went stale")
        try MCPConfigurationAccess.save([], to: settings)
        try require(MCPConfigurationAccess.load(from: settings).isEmpty, "Forget retained the grant")
        try Data(repeating: 32, count: MCPConfiguration.byteLimit + 1).write(to: file)
        do { _ = try MCPConfiguration.read(file, host: .cursor); throw Failure(description: "Oversized file accepted") }
        catch MCPConfigError.oversized {}
        try fm.removeItem(at: file)
        let target = root.appendingPathComponent("replacement")
        try Data("{}".utf8).write(to: target)
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        do { _ = try MCPConfiguration.read(file, host: .cursor); throw Failure(description: "Linked file accepted") }
        catch MCPConfigError.unreadable {}
    }

    static func catalogFixtures() async throws {
        let endpoint = URL(string: "https://learn.microsoft.com/api/mcp")!
        var methods: [String] = []
        let names = try await MCPToolCatalog.list(endpoint: endpoint) { request, id in
            try require(request.url == endpoint && request.httpMethod == "POST", "Unexpected destination")
            for header in ["Cookie", "Authorization", "Proxy-Authorization"] {
                try require(request.value(forHTTPHeaderField: header) == nil, "Sent credentials")
            }
            let object = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let method = object["method"] as! String
            methods.append(method)
            if id == 1000 { throw MCPCatalogError.legacyRequired }
            if id == 1 {
                return .init(result: ["protocolVersion": MCPToolCatalog.version, "capabilities": ["tools": [:] as [String:Any]]], session: "session1")
            }
            try require(request.value(forHTTPHeaderField: "Mcp-Session-Id") == "session1", "Negotiated session lost")
            try require(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == MCPToolCatalog.version, "Negotiated version lost")
            if id == nil { return .init(result: [:]) }
            if id == 2 { return .init(result: ["tools":[["name":"one","description":"untrusted"]], "nextCursor":"second"]) }
            return .init(result: ["tools":[["name":"two"],["name":"one"]]])
        }
        try require(methods == ["tools/list","initialize","notifications/initialized","tools/list","tools/list"] && names == ["one","two"], "Unexpected tool execution or bad pagination")
        var modernCalls = 0
        let modern = try await MCPToolCatalog.list(endpoint: endpoint) { request, id in
            modernCalls += 1
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let params = body["params"] as! [String:Any]
            let meta = params["_meta"] as! [String:Any]
            try require(meta["io.modelcontextprotocol/protocolVersion"] as? String == MCPToolCatalog.modernVersion &&
                        request.value(forHTTPHeaderField: "Mcp-Method") == "tools/list" &&
                        request.value(forHTTPHeaderField: "MCP-Protocol-Version") == MCPToolCatalog.modernVersion &&
                        request.value(forHTTPHeaderField: "Mcp-Session-Id") == nil, "Stateless negotiation")
            return .init(result: ["tools":[["name":"current"]]])
        }
        try require(modern == ["current"] && modernCalls == 1, "Modern handshake-free listing")
        for url in ["http://localhost/mcp", "https://learn.microsoft.com/api/mcp?credential=redacted", "https://unknown.test/mcp"] {
            do {
                _ = try await MCPToolCatalog.list(endpoint: URL(string: url)!) { _, _ in throw Failure(description: "Request sent") }
                throw Failure(description: "Unknown endpoint accepted")
            } catch MCPCatalogError.unavailable {}
        }
        do {
            _ = try await MCPToolCatalog.list(endpoint: endpoint) { _, id in
                if id == 1 { return .init(result: ["protocolVersion": MCPToolCatalog.version, "capabilities": ["tools":[:]]]) }
                return .init(result: ["tools": [], "nextCursor": "same"])
            }
            throw Failure(description: "Cursor loop accepted")
        } catch MCPCatalogError.response {}
    }
    static func transportFixtures() async throws {
        // Fixture protocol uses a synthetic HTTPS host. Every byte is produced in process.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let server = URL(string: "https://catalog.fixture.invalid/")!
        let reply = try await MCPAnonymousTransport.read(URLRequest(url: server.appendingPathComponent("sse")), expecting: 2, using: session)
        try require(reply.result["tools"] is [[String:Any]], "SSE catalog response not decoded")
        do {
            _ = try await MCPAnonymousTransport.read(URLRequest(url: server.appendingPathComponent("response")), expecting: 3, using: session)
            throw Failure(description: "Wrong JSON-RPC request ID accepted")
        } catch MCPCatalogError.response {}
        do {
            _ = try await MCPAnonymousTransport.read(URLRequest(url: server.appendingPathComponent("auth")), expecting: 2, using: session)
            throw Failure(description: "401 accepted")
        } catch MCPCatalogError.access {}
    }
}

private final class CatalogFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "catalog.fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let event = url.lastPathComponent == "sse"
        let json = #"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"fixture"}]}}"#
        let body = event ? "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\r\n\r\ndata: " + json + "\r\n\r\n" : json
        let response = HTTPURLResponse(url: url, statusCode: url.lastPathComponent == "auth" ? 401 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type":event ? "text/event-stream" : "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
