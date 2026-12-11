import Foundation

enum MCPCatalogError: LocalizedError {
    case unavailable, access, response, limits, legacyRequired
    var errorDescription: String? {
        switch self {
        case .unavailable: "Review this connection in its source app."
        case .access: "This server requires authorization. Open its source app to continue."
        case .response, .legacyRequired: "The server did not return a supported tool catalog."
        case .limits: "The server’s response exceeds the catalog preview limit."
        }
    }
}

/// A one-shot, anonymous tool-name preview. Configuration never supplies requests, headers,
/// executable paths or credentials. No API surface in this client can invoke an MCP tool.
enum MCPToolCatalog {
    static let modernVersion = "2026-07-28"
    static let version = "2025-11-25"
    static let maximumBytes = 512 * 1024
    struct Reply {
        let result: [String: Any]
        var session: String?
    }
    typealias Send = (URLRequest, Int?) async throws -> Reply

    static func list(endpoint: URL) async throws -> [String] {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: MCPAnonymousTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await list(endpoint: endpoint) { request, id in
            try await MCPAnonymousTransport.read(request, expecting: id, using: session)
        }
    }

    static func list(endpoint: URL, send: Send) async throws -> [String] {
        guard MCPServerDeclaration.publicCatalogs.contains(endpoint.absoluteString) else { throw MCPCatalogError.unavailable }
        var sessionID: String?
        var negotiated: String? = modernVersion
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        func rpc(_ method: String, id: Int?, params: [String: Any]? = nil) async throws -> Reply {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw MCPCatalogError.limits }
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            request.setValue(negotiated, forHTTPHeaderField: "MCP-Protocol-Version")
            var object: [String: Any] = ["jsonrpc": "2.0", "method": method]
            object["id"] = id
            var parameters = params
            if negotiated == modernVersion {
                request.setValue(method, forHTTPHeaderField: "Mcp-Method")
                parameters = params ?? [:]
                parameters?["_meta"] = ["io.modelcontextprotocol/protocolVersion": modernVersion,
                                         "io.modelcontextprotocol/clientInfo": ["name":"DaBin", "version":"1"],
                                         "io.modelcontextprotocol/clientCapabilities": [:] as [String: Any]] as [String: Any]
            }
            object["params"] = parameters
            request.httpBody = try JSONSerialization.data(withJSONObject: object)
            return try await send(request, id)
        }
        // Contemporary servers accept a stateless list. Older implementations expect
        // initialize/initialized first. Never retry an auth refusal or a modern protocol error.
        let firstPage: Reply?
        do {
            firstPage = try await rpc("tools/list", id: 1000, params: [:])
        } catch MCPCatalogError.legacyRequired {
            negotiated = nil
            let initial = try await rpc("initialize", id: 1, params: [
                "protocolVersion": version, "capabilities": [:] as [String: Any],
                "clientInfo": ["name": "DaBin", "version": "1"]])
            guard let selected = initial.result["protocolVersion"] as? String,
                  [version, "2025-06-18", "2025-03-26"].contains(selected),
                  let capabilities = initial.result["capabilities"] as? [String: Any] else { throw MCPCatalogError.response }
            if let token = initial.session {
                guard !token.isEmpty, token.utf8.count <= 256, token.utf8.allSatisfy({ 33...126 ~= $0 }) else { throw MCPCatalogError.response }
                sessionID = token
            }
            negotiated = selected
            _ = try await rpc("notifications/initialized", id: nil)
            guard capabilities["tools"] is [String: Any] else { return [] }
            firstPage = nil
        }
        var names = Set<String>()
        var seenCursors = Set<String>()
        var cursor: String?
        for page in 0..<8 {
            let reply: Reply
            if page == 0, let firstPage { reply = firstPage }
            else {
                let id = (negotiated == modernVersion ? 1000 : 2) + page
                reply = try await rpc("tools/list", id: id, params: cursor.map { ["cursor": $0] } ?? [:])
            }
            guard let tools = reply.result["tools"] as? [[String: Any]], tools.count <= 1024 else { throw MCPCatalogError.response }
            for tool in tools {
                if let name = tool["name"] as? String, MCPConfiguration.validName(name) { names.insert(name) }
            }
            guard names.count <= 1024 else { throw MCPCatalogError.limits }
            guard let next = reply.result["nextCursor"] else { return names.sorted() }
            guard let next = next as? String, !next.isEmpty, next.utf8.count <= 1024, seenCursors.insert(next).inserted else { throw MCPCatalogError.response }
            cursor = next
        }
        throw MCPCatalogError.limits
    }
}

final class MCPAnonymousTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let systemTLS = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(systemTLS ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    static func read(_ request: URLRequest, expecting id: Int?, using session: URLSession) async throws -> MCPToolCatalog.Reply {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw MCPCatalogError.response }
        if [401, 403].contains(http.statusCode) { throw MCPCatalogError.access }
        if [400, 404, 405].contains(http.statusCode),
           request.value(forHTTPHeaderField: "MCP-Protocol-Version") == MCPToolCatalog.modernVersion {
            var errorBody = Data()
            for try await byte in bytes {
                guard errorBody.count < 8192 else { throw MCPCatalogError.response }
                errorBody.append(byte)
            }
            if let envelope = try? JSONSerialization.jsonObject(with: errorBody) as? [String: Any],
               let error = envelope["error"] as? [String: Any], let code = error["code"] as? Int {
                if code == -32022, let info = error["data"] as? [String: Any],
                   let versions = info["supported"] as? [String],
                   !Set(versions).isDisjoint(with: [MCPToolCatalog.version, "2025-06-18", "2025-03-26"]) {
                    throw MCPCatalogError.legacyRequired
                }
                if (-32099 ... -32020).contains(code) || (http.statusCode == 404 && code == -32601) {
                    throw MCPCatalogError.response
                }
            }
            throw MCPCatalogError.legacyRequired
        }
        guard (200..<300).contains(http.statusCode) else { throw MCPCatalogError.response }
        guard let id else { return .init(result: [:]) }
        guard response.expectedContentLength <= MCPToolCatalog.maximumBytes else { throw MCPCatalogError.limits }
        let sse = http.mimeType == "text/event-stream"
        guard sse || http.mimeType == "application/json" else { throw MCPCatalogError.response }

        func result(_ data: Data) -> MCPToolCatalog.Reply? {
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  message["jsonrpc"] as? String == "2.0", message["id"] as? Int == id,
                  let result = message["result"] as? [String: Any] else { return nil }
            return .init(result: result, session: http.value(forHTTPHeaderField: "Mcp-Session-Id"))
        }
        var total = 0
        var buffer = Data()
        var event = Data()
        for try await byte in bytes {
            total += 1
            guard total <= MCPToolCatalog.maximumBytes else { throw MCPCatalogError.limits }
            if sse, byte == 10 {
                if buffer.last == 13 { buffer.removeLast() }
                if buffer.isEmpty {
                    if let reply = result(event) { return reply }
                    event.removeAll(keepingCapacity: true)
                } else if buffer.starts(with: "data:".utf8) {
                    var field = buffer.dropFirst(5)
                    if field.first == 32 { field = field.dropFirst() }
                    event.append(contentsOf: field)
                    event.append(10)
                }
                buffer.removeAll(keepingCapacity: true)
            } else { buffer.append(byte) }
        }
        guard let reply = result(sse ? event : buffer) else { throw MCPCatalogError.response }
        return reply
    }
}
