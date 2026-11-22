import Foundation

/// A user-selected Make file link and optional export. The file key identifies the
/// DaBin thread even when Figma renames the document or adds sharing parameters.
struct FigmaMakeImport: Sendable {
    let link: String
    var title = ""
    var prompt = ""
    var reply = ""
    var occurredAt = Date()
    var usesExplicitTime = false
    var file: URL?
    var mcpServerNames = ""

    private static let maximumFileBytes = 10 * 1024 * 1024

    struct EditorFile: Equatable {
        let key: String
        let title: String
        let url: URL
        let locationURL: URL
    }

    static func editorFile(_ value: String) -> EditorFile? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count <= 8192,
              let components = URLComponents(string: input, encodingInvalidCharacters: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), ["figma.com", "www.figma.com"].contains(host),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443 else { return nil }
        let parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard (3...5).contains(parts.count), parts[0].isEmpty, parts[1] == "make",
              parts.count != 5 || parts[4].isEmpty else { return nil }
        let key = String(parts[2])
        guard let url = editorURL(for: key) else { return nil }
        let slug = parts.count >= 4 ? (String(parts[3]).removingPercentEncoding ?? "") : ""
        let cleanedTitle = slug.replacingOccurrences(of: "-", with: " ")
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Carry only location identifiers supplied by Figma. Sharing tokens, arbitrary
        // query values and URL fragments do not belong in a portable project export.
        let query = components.queryItems ?? []
        let locators = ["node-id", "version-id"].compactMap { name -> URLQueryItem? in
            let matches = query.filter { $0.name == name }
            guard matches.count == 1, let value = matches[0].value, value.utf8.count <= 128 else { return nil }
            let pattern = name == "node-id" ? #"\A[0-9]+[-:][0-9]+\z"# : #"\A[0-9]+\z"#
            guard value.range(of: pattern, options: .regularExpression) != nil else { return nil }
            return matches[0]
        }
        return EditorFile(key: key, title: cleanedTitle.isEmpty || cleanedTitle.utf8.count > 1024
                          ? "Figma Make file" : cleanedTitle, url: url,
                          locationURL: locators.isEmpty ? url : url.appending(queryItems: locators))
    }

    static func editorURL(for key: String) -> URL? {
        guard !key.isEmpty, key.utf8.count <= 128,
              key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) })
        else { return nil }
        return URL(string: "https://www.figma.com/make/" + key)
    }

    func receipt() throws -> AIWorkReceipt {
        guard let editor = Self.editorFile(link) else {
            throw CaptureStoreError.invalidOriginal("Paste the Figma Make editor link from the address bar. It starts with https://www.figma.com/make/.")
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.utf8.count <= 1024, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CaptureStoreError.invalidOriginal("Use a shorter title on a single line.")
        }
        let suppliedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : prompt
        let suppliedReply = reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : reply
        guard suppliedPrompt.utf8.count <= 128 * 1024, suppliedReply.utf8.count <= AIWorkMetadata.maximumReplyBytes else {
            throw CaptureStoreError.invalidOriginal("Keep each prompt and reply under 128 KiB.")
        }
        guard occurredAt.timeIntervalSince1970.isFinite,
              (0...253_402_300_799).contains(occurredAt.timeIntervalSince1970) else {
            throw CaptureStoreError.invalidOriginal("Choose a valid date for this exchange.")
        }
        let date = usesExplicitTime ? Date(timeIntervalSince1970: floor(occurredAt.timeIntervalSince1970 / 60) * 60) : occurredAt
        let output = try file.map(Self.snapshot)
        // Figma doesn't supply a turn ID for a manually selected exchange. Separate
        // a user-specified event time from the incidental time of clicking Save.
        let event = usesExplicitTime ? String(Int64(date.timeIntervalSince1970)) : ""
        let content = [editor.key, suppliedPrompt, suppliedReply, output?.path ?? "",
                       output?.verification?.sha256 ?? "", event]
        let turnID = "saved-" + OriginalVerification.forBytes(try JSONEncoder().encode(content)).sha256
        let names = mcpServerNames.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard names.allSatisfy(AIWorkMetadata.validMCPServer), Set(names).count <= AIWorkMetadata.maximumMCPServers else {
            throw CaptureStoreError.invalidOriginal("Enter up to 64 MCP server names separated by commas. Use letters, numbers, spaces, periods, hyphens or underscores.")
        }
        let servers = AIWorkMetadata.normalizedMCPServers(names)
        let receipt = AIWorkReceipt(schemaVersion: 1, source: "Figma Make", workspace: "/Figma Make",
                                    threadID: editor.key, threadTitle: name.isEmpty ? editor.title : name,
                                    parentThreadID: nil, turnID: turnID, occurredAt: date,
                                    prompt: suppliedPrompt.isEmpty ? editor.url.absoluteString : suppliedPrompt,
                                    outputs: output.map { [$0] } ?? [],
                                    assistantReply: suppliedReply.isEmpty ? nil : suppliedReply,
                                    mcpServers: servers.isEmpty ? nil : servers,
                                    figmaEditorLocation: editor.locationURL == editor.url ? nil : editor.locationURL.absoluteString)
        try receipt.validate()
        return receipt
    }

    private static func snapshot(_ url: URL) throws -> AIWorkReceipt.Output {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let content: Data
        do {
            content = try LocalMetadataReader.read(url, maximumBytes: maximumFileBytes)
        } catch LocalMetadataReader.ReadError.tooLarge, LocalMetadataReader.ReadError.grewBeyondLimit {
            throw CaptureStoreError.invalidOriginal("Choose an exported file up to 10 MiB, or remove the file to save the link and prompt.")
        } catch {
            throw CaptureStoreError.invalidOriginal("DaBin couldn’t read that export. Choose a local file and try again.")
        }
        return AIWorkReceipt.Output(id: "export", path: url.lastPathComponent, operation: "saved", content: content)
    }
}
