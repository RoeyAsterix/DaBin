import CryptoKit
import Foundation

/// Source paths identify artifacts within a workspace. Only inline snapshot bytes
/// can become saved originals. Nothing in the receipt grants filesystem access.
struct AIWorkReceipt: Decodable, Sendable {
    struct Output: Decodable, Sendable {
        let id: String
        let path: String
        let operation: String
        let contentBase64: Data?
        let verification: OriginalVerification?

        private enum CodingKeys: String, CodingKey { case id, path, operation, contentBase64 }

        init(id: String, path: String, operation: String, content: Data?) {
            self.id = id
            self.path = path
            self.operation = operation
            contentBase64 = content
            verification = content.map(OriginalVerification.forBytes)
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            path = try values.decode(String.self, forKey: .path)
            operation = try values.decode(String.self, forKey: .operation)
            contentBase64 = try values.decodeIfPresent(Data.self, forKey: .contentBase64)
            verification = contentBase64.map(OriginalVerification.forBytes)
        }
    }

    static let maximumBytes = 16 * 1_024 * 1_024
    let schemaVersion: Int
    let source: String
    let workspace: String
    let threadID: String
    let threadTitle: String
    let parentThreadID: String?
    var turnID: String
    let occurredAt: Date
    let prompt: String
    var outputs: [Output]
    var assistantReply: String? = nil
    var mcpServers: [String]? = nil
    var figmaEditorLocation: String? = nil

    // Only the native reader can establish that a previously skipped completion was recovered.
    var recoveredCompletionAfterCommentary = false
    // Source-only evidence. Imported JSON cannot declare arbitrary files to be delivered.
    var deliveredOutputIDs: Set<String>?
    var newlyLinkedOutputIDs: Set<String> = []
    var precedingPrompts: [String]?
    // A narrower scan can start in the middle of the two prior prompts already saved for a card.
    var precedingContextIsDateLimited = false
    var recordedInputNames: [String]?

    var deliverableOutputs: [Output] {
        guard source == "Codex" else { return outputs }
        return outputs.filter { output in
            guard output.operation != "deleted" else { return false }
            if let deliveredOutputIDs { return deliveredOutputIDs.contains(output.id) }
            // Receipt-folder imports can verify recorded file changes, but cannot
            // authenticate a source's claim that a bare reference was a handoff.
            return output.operation != "referenced" && AIWorkMetadata.isDeliverablePath(output.path)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, source, workspace, threadID, threadTitle, parentThreadID, turnID, occurredAt
        case prompt, outputs, assistantReply, mcpServers, figmaEditorLocation
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw invalid("The AI work receipt is too large.") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let input = try decoder.singleValueContainer().decode(String.self)
            guard input.utf8.count <= 40, input.hasSuffix("Z") else { throw invalid("Invalid AI work date.") }
            let dateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: input.contains("."))
            return try dateFormat.parse(input)
        }
        var receipt = try decoder.decode(Self.self, from: data)
        try receipt.validate()
        if let servers = receipt.mcpServers { receipt.mcpServers = AIWorkMetadata.normalizedMCPServers(servers) }
        return receipt
    }

    func validate() throws {
        guard schemaVersion == 1, outputs.count <= 128, provenance(for: nil).isValid,
              Set(outputs.map(\.id)).count == outputs.count else { throw Self.invalid("Invalid AI work receipt.") }
        var snapshotBytes = 0
        for output in outputs {
            snapshotBytes += output.contentBase64?.count ?? 0
            guard provenance(for: output).isValid, snapshotBytes <= 10 * 1_024 * 1_024,
                  output.operation != "deleted" || output.contentBase64 == nil else {
                throw Self.invalid("Invalid AI work output.")
            }
        }
    }

    func provenance(for output: Output?) -> AIWorkMetadata {
        AIWorkMetadata(source: source, workspace: workspace, threadID: threadID, threadTitle: threadTitle,
                       parentThreadID: parentThreadID, turnID: turnID, occurredAt: occurredAt, prompt: prompt,
                       outputID: output?.id, path: output?.path, operation: output?.operation,
                       snapshotSHA256: output?.verification?.sha256, assistantReply: assistantReply, mcpServers: mcpServers,
                       figmaEditorLocation: figmaEditorLocation,
                       codexDelivery: output.flatMap { deliveredOutputIDs?.contains($0.id) }, precedingPrompts: precedingPrompts, recordedInputNames: recordedInputNames)
    }

    private static func invalid(_ message: String) -> CaptureStoreError { .invalidOriginal(message) }
}

struct AIWorkMetadata: Codable, Hashable, Sendable {
    let source: String
    let workspace: String
    let threadID: String
    var threadTitle: String
    let parentThreadID: String?
    let turnID: String
    let occurredAt: Date
    let prompt: String
    let outputID: String?
    let path: String?
    let operation: String?
    var snapshotSHA256: String? = nil
    var assistantReply: String? = nil
    var mcpServers: [String]? = nil
    var figmaEditorLocation: String? = nil

    var codexDelivery: Bool? = nil
    var precedingPrompts: [String]? = nil
    var followingPrompt: String? = nil
    /// Names explicitly attached to the producing prompt. These are labels, never file permissions.
    var recordedInputNames: [String]? = nil
    /// User-authored links to exact DaBin captures, independent of the importing tool.
    var confirmedInputIDs: [UUID]? = nil

    static func inputNames(_ paths: [String]) -> [String]? {
        var seen = Set<String>()
        var names: [String] = []
        for path in paths {
            guard path.utf8.count <= 4096, !path.contains("://"), !path.hasPrefix("data:") else { continue }
            let name = (path.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            guard !name.isEmpty, name != ".", name != "..", name != "/", name.utf8.count <= 255,
                  name.rangeOfCharacter(from: .controlCharacters) == nil, seen.insert(name).inserted else { continue }
            names.append(name)
            if names.count == 64 { break }
        }
        return names.isEmpty ? nil : names
    }

    var isCodexDeliverable: Bool {
        guard source == "Codex", let path, operation != "deleted" else { return false }
        return codexDelivery ?? (operation == "referenced" || Self.isDeliverablePath(path))
    }

    // A file explicitly presented by the agent can be of any type. For uncited
    // filesystem changes, only infer user-facing outputs and skip working directories.
    static func isDeliverablePath(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/")
        guard let name = parts.last, canPresentCodexFile(path),
              !parts.dropLast().contains(where: { workingDirectories.contains(String($0)) }),
              !workingFiles.contains(String(name)) else { return false }
        return deliverableExtensions.contains((String(name) as NSString).pathExtension)
    }

    static func canPresentCodexFile(_ path: String) -> Bool {
        path.split(separator: "/").allSatisfy { !$0.hasPrefix(".") }
    }

    private static let workingDirectories: Set<String> = [
        "build", "builds", "node_modules", "deriveddata", "vendor", "target", "__pycache__",
        "src", "sources", "resources", "scripts", "tests", "test", "testdata", "fixtures", "coverage",
        "cache", "caches", "logs", "tmp"
    ]
    private static let workingFiles: Set<String> = [
        "readme.md", "agents.md", "claude.md", "changelog.md", "contributing.md", "license.txt"
    ]
    private static let deliverableExtensions: Set<String> = [
        "pdf", "doc", "docx", "odt", "rtf", "md", "txt", "pages", "epub", "ppt", "pptx", "key", "odp",
        "xls", "xlsx", "numbers", "ods", "csv", "tsv", "png", "jpg", "jpeg", "gif", "webp", "heic", "tif",
        "tiff", "svg", "avif", "psd", "ai", "fig", "sketch", "mp4", "mov", "webm", "mp3", "m4a", "wav",
        "aiff", "flac", "zip", "html", "htm", "ipynb", "stl", "obj", "glb", "usdz", "blend"
    ]

    /// Titles can change, and legacy receipts omitted the assistant's reply. Keep the
    /// original capture immutable and reject contradictory versions of the same exchange.
    func matchesTurn(_ other: Self) -> Bool {
        source == other.source && workspace == other.workspace && threadID == other.threadID
            && parentThreadID == other.parentThreadID && turnID == other.turnID
            && (occurredAt == other.occurredAt || source == "Figma Make")
            && prompt == other.prompt
            && (assistantReply == nil || other.assistantReply == nil || assistantReply == other.assistantReply)
    }

    func matchesReceipt(_ other: Self) -> Bool {
        matchesTurn(other) && outputID == other.outputID && path == other.path
            && operation == other.operation && snapshotSHA256 == other.snapshotSHA256
    }

    static let maximumMCPServers = 64

    static func validMCPServer(_ name: String) -> Bool {
        let alphanumerics = CharacterSet.alphanumerics
        guard !name.isEmpty, name.utf8.count <= 128,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        var hasAlphanumeric = false
        for scalar in name.unicodeScalars {
            if alphanumerics.contains(scalar) {
                hasAlphanumeric = true
            } else if scalar != " " && scalar != "." && scalar != "_" && scalar != "-" {
                return false
            }
        }
        return hasAlphanumeric
    }

    static func normalizedMCPServers(_ names: [String]) -> [String] {
        let trimmed = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Array(Set(trimmed.filter(validMCPServer)).sorted().prefix(maximumMCPServers))
    }

    static let maximumReplyBytes = 128 * 1024

    var sourceConversationURL: URL? { codexConversationURL ?? claudeConversationURL }
    var sourceDeliverableURL: URL? { figmaDeliverableURL }

    /// Navigation never depends on whether a historical file was retained locally.
    /// Use the provider's recorded identity rather than parsing arbitrary links from a prompt.
    var originalSourceURL: URL? { sourceDeliverableURL ?? sourceConversationURL }

    var claudeConversationURL: URL? {
        Self.conversationURL(source: source, workspace: workspace, threadID: threadID, provider: "Claude")
    }

    var figmaDeliverableURL: URL? {
        guard source == "Figma Make" else { return nil }
        if let figmaEditorLocation, let file = FigmaMakeImport.editorFile(figmaEditorLocation), file.key == threadID {
            return file.locationURL
        }
        return FigmaMakeImport.editorURL(for: threadID)
    }

    var codexConversationURL: URL? {
        Self.conversationURL(source: source, workspace: workspace, threadID: threadID, provider: "Codex")
    }

    static func conversationURL(source: String, workspace: String, threadID: String, provider: String) -> URL? {
        guard source == provider, threadID.utf8.count == 36, let id = UUID(uuidString: threadID) else { return nil }
        if provider == "Codex" { return URL(string: "codex://threads/" + id.uuidString.lowercased()) }
        if provider == "Claude", workspace == "/Claude" {
            return URL(string: "https://claude.ai/chat/" + id.uuidString.lowercased())
        }
        return nil
    }

    var isFigmaLinkOnly: Bool {
        source == "Figma Make" && FigmaMakeImport.editorURL(for: threadID)?.absoluteString == prompt
    }

    /// The displayed and exported original for a saved Make link, including its node and version.
    var figmaLinkCardURL: String? {
        guard path == nil, isFigmaLinkOnly else { return nil }
        return figmaDeliverableURL?.absoluteString
    }

    static func validReply(_ text: String) -> Bool {
        text.utf8.count <= maximumReplyBytes && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isValid: Bool {
        guard hasValidSource, workspace.hasPrefix("/"), workspace.utf8.count <= 4096,
              workspace == "/" || Self.validRelativePath(String(workspace.dropFirst())),
              Self.identifier(threadID), Self.identifier(turnID),
              parentThreadID.map(Self.identifier) ?? true, parentThreadID != threadID,
              !threadTitle.isEmpty, threadTitle.utf8.count <= 1024,
              threadTitle.rangeOfCharacter(from: .controlCharacters) == nil,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= 128 * 1024,
              occurredAt.timeIntervalSinceReferenceDate.isFinite else { return false }
        if let assistantReply, !Self.validReply(assistantReply) { return false }
        if let figmaEditorLocation, figmaDeliverableURL?.absoluteString != figmaEditorLocation { return false }
        if let precedingPrompts, precedingPrompts.count > 2 || !precedingPrompts.allSatisfy(Self.validReply) { return false }
        if let followingPrompt, !Self.validReply(followingPrompt) { return false }
        if let mcpServers, mcpServers.count > Self.maximumMCPServers || !mcpServers.allSatisfy(Self.validMCPServer) {
            return false
        }
        if let snapshotSHA256 {
            guard path != nil, operation != "deleted", operation != "referenced", snapshotSHA256.utf8.count == 64,
                  snapshotSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        }
        if let outputID, let path, let operation {
            return Self.identifier(outputID) && Self.validRelativePath(path)
                && (source == "Codex" ? ["created", "updated", "deleted", "referenced"].contains(operation) : operation == "saved")
        }
        return outputID == nil && path == nil && operation == nil
    }

    private var hasValidSource: Bool {
        switch source {
        case "Codex": return true
        case "Claude": return workspace == "/Claude"
        case "Figma Make": return workspace == "/Figma Make"
        default: return false
        }
    }

    /// Length-delimited UTF-8 makes paths and source-provided IDs unambiguous.
    /// A missing output (prompt-only turn) has a distinct identity from every file.
    var captureID: UUID {
        var hash = SHA256()
        let fields = ["DaBin AI receipt v1", source, workspace, threadID, turnID] + (outputID.map { [$0] } ?? [])
        for field in fields {
            hash.update(data: Data("\(field.utf8.count):".utf8))
            hash.update(data: Data(field.utf8))
        }
        var bytes = Array(hash.finalize().prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func identifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 && value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func validRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 4096, !path.contains("\\"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255
        }
    }
}
