import CryptoKit
import Foundation

/// Reads a user-selected consumer Claude export. Only visible human/assistant text is imported.
enum ClaudeChatImport {
    static let maximumExportBytes = 64 * 1_024 * 1_024
    static let maximumFileBytes = 10 * 1_024 * 1_024
    static let source = "Claude"
    static let workspace = "/Claude"

    struct Conversation: Identifiable, Sendable {
        let id: String
        let title: String
        let exchanges: [AIWorkReceipt]
    }

    struct Preview: Sendable {
        let conversations: [Conversation]
        let skippedReplies: Int
    }

    private struct Chat: Decodable {
        let uuid: String?
        let name: String?
        let chat_messages: [Message]?
    }

    private struct Message: Decodable {
        struct Block: Decodable {
            let type: String?
            let text: String?
            let mcpServer: String?

            private enum CodingKeys: String, CodingKey { case type, text, name, serverName = "server_name" }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                type = try fields.decodeIfPresent(String.self, forKey: .type)
                text = type == "text" ? try fields.decodeIfPresent(String.self, forKey: .text) : nil
                let name = (try? fields.decode(String.self, forKey: .name)) ?? ""
                if type == "mcp_tool_use", !name.isEmpty {
                    mcpServer = try? fields.decode(String.self, forKey: .serverName)
                } else if type == "tool_use", name.hasPrefix("mcp__"), name.utf8.count <= 512,
                          let separator = name.dropFirst(5).range(of: "__"), separator.upperBound < name.endIndex {
                    mcpServer = String(name[name.index(name.startIndex, offsetBy: 5)..<separator.lowerBound])
                } else {
                    mcpServer = nil
                }
            }
        }
        let uuid: String?
        let parent_message_uuid: String?
        let sender: String?
        let created_at: String?
        let text: String?
        let content: [Block]?
        private struct AttachedName: Decodable {
            let value: String?
            enum Keys: String, CodingKey { case file_name, filename }
            init(from decoder: Decoder) throws {
                let fields = try? decoder.container(keyedBy: Keys.self)
                value = (try? fields?.decode(String.self, forKey: .file_name))
                    ?? (try? fields?.decode(String.self, forKey: .filename))
            }
        }
        private struct AttachedList: Decodable {
            let names: [String]
            init(from decoder: Decoder) throws {
                names = ((try? [AttachedName](from: decoder)) ?? []).compactMap(\.value)
            }
        }
        private let attachments: AttachedList?
        private let files: AttachedList?
        var inputNames: [String]? {
            AIWorkMetadata.inputNames((attachments?.names ?? []) + (files?.names ?? []))
        }

        var visibleText: String? {
            // New exports distinguish public text from thinking, tool calls and tool results.
            let value: String?
            if let content, !content.isEmpty {
                value = content.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n\n")
            } else {
                value = text
            }
            guard let value, value.utf8.count <= AIWorkMetadata.maximumReplyBytes else { return nil }
            let display = value.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\r" || $0 == "\t"
            }
            let trimmed = String(display).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    static func open(_ url: URL) async throws -> Preview {
        try await Task.detached(priority: .userInitiated) {
            let data = try readSelectedFile(url, limit: maximumExportBytes)
            if url.pathExtension.lowercased() == "zip" {
                let json: Data
                do {
                    json = try LocalDOCXTextExtractor.readRootMember(named: "conversations.json", from: data, limit: maximumExportBytes)
                } catch {
                    throw problem("Open the ZIP in Finder, then choose its conversations.json file in DaBin.")
                }
                return try parse(json)
            }
            return try parse(data)
        }.value
    }

    static func parse(_ data: Data) throws -> Preview {
        guard data.count <= maximumExportBytes else { throw problem("Choose a conversations.json file up to 64 MB.") }
        guard let chats = try? JSONDecoder().decode([Chat].self, from: data) else {
            throw problem("Choose conversations.json from your Claude data export, or its original ZIP.")
        }
        var result: [Conversation] = []
        var skipped = 0
        var chatIDs = Set<String>()
        for chat in chats {
            try Task.checkCancellation()
            guard let threadID = chat.uuid, validIdentifier(threadID), let messages = chat.chat_messages else { continue }
            guard chatIDs.insert(threadID).inserted else { throw problem("This export contains duplicate conversation IDs.") }
            let title = cleanTitle(chat.name)
            var byID: [String: Message] = [:]
            for message in messages {
                guard let id = message.uuid, validIdentifier(id) else { continue }
                guard byID.updateValue(message, forKey: id) == nil else { throw problem("This export contains duplicate message IDs in a conversation.") }
            }
            var lastHuman: Message?
            var exchanges: [AIWorkReceipt] = []
            for message in messages {
                switch message.sender {
                case "human":
                    lastHuman = message
                case "assistant":
                    // A recorded parent is authoritative, including when replies from different
                    // branches are interleaved. Older, linear exports have no parent field.
                    let human = message.parent_message_uuid.map { byID[$0] } ?? lastHuman
                    lastHuman = nil
                    guard let human, human.sender == "human", let prompt = human.visibleText,
                          let reply = message.visibleText, let id = message.uuid, validIdentifier(id),
                          let timestamp = message.created_at, let date = date(timestamp) else {
                        skipped += 1
                        continue
                    }
                    let servers = AIWorkMetadata.normalizedMCPServers(message.content?.compactMap(\.mcpServer) ?? [])
                    var receipt = AIWorkReceipt(schemaVersion: 1, source: source, workspace: workspace,
                        threadID: threadID, threadTitle: title, parentThreadID: nil, turnID: id,
                        occurredAt: date, prompt: prompt, outputs: [], assistantReply: reply,
                        mcpServers: servers.isEmpty ? nil : servers)
                    receipt.recordedInputNames = human.inputNames
                    try receipt.validate()
                    exchanges.append(receipt)
                default:
                    lastHuman = nil
                }
            }
            if !exchanges.isEmpty {
                result.append(Conversation(id: threadID, title: title, exchanges: exchanges.sorted {
                    ($0.occurredAt, $0.turnID) < ($1.occurredAt, $1.turnID)
                }))
            }
        }
        guard chats.isEmpty || !chatIDs.isEmpty else {
            throw problem("This JSON file does not contain a Claude conversation export.")
        }
        result.sort { left, right in
            let a = left.exchanges.last!.occurredAt, b = right.exchanges.last!.occurredAt
            return a == b ? left.id < right.id : a > b
        }
        return Preview(conversations: result, skippedReplies: skipped)
    }

    /// The user explicitly identifies the exchange and the downloaded file version.
    /// The content in a message or a filename mentioned in a reply never grants file access.
    static func attachmentReceipt(for work: AIWorkMetadata, file: URL) async throws -> AIWorkReceipt {
        try await Task.detached(priority: .userInitiated) {
            guard work.source == source, work.workspace == workspace, work.isValid else {
                throw problem("Choose an exchange imported from Claude chat.")
            }
            let name = file.lastPathComponent
            let bytes = try readSelectedFile(file, limit: maximumFileBytes)
            let id = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
            let output = AIWorkReceipt.Output(id: id, path: name, operation: "saved", content: bytes)
            var receipt = AIWorkReceipt(schemaVersion: 1, source: source, workspace: workspace,
                threadID: work.threadID, threadTitle: work.threadTitle, parentThreadID: work.parentThreadID,
                turnID: work.turnID, occurredAt: work.occurredAt, prompt: work.prompt,
                outputs: [output], assistantReply: work.assistantReply, mcpServers: work.mcpServers)
            receipt.recordedInputNames = work.recordedInputNames
            try receipt.validate()
            return receipt
        }.value
    }

    private static func cleanTitle(_ input: String?) -> String {
        let normalized = (input ?? "").components(separatedBy: .controlCharacters)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var title = ""
        var count = 0
        for scalar in normalized.unicodeScalars {
            count += scalar.utf8.count
            guard count <= 1024 else { break }
            title.unicodeScalars.append(scalar)
        }
        return title.isEmpty ? "Claude conversation" : title
    }

    private static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 &&
            value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.whitespacesAndNewlines)) == nil
    }

    private static func date(_ value: String) -> Date? {
        guard value.utf8.count <= 40 else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }

    private static func readSelectedFile(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL else { throw problem("Choose a file on this Mac.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            return try LocalMetadataReader.read(url, maximumBytes: limit)
        } catch LocalMetadataReader.ReadError.tooLarge, LocalMetadataReader.ReadError.grewBeyondLimit {
            throw problem(limit == maximumFileBytes ? "Choose a downloaded file up to 10 MB." :
                "Open the ZIP in Finder and choose conversations.json. DaBin can read up to 64 MB at a time.")
        } catch LocalMetadataReader.ReadError.changed {
            throw problem("The file changed while DaBin was reading it. Choose it again.")
        } catch {
            throw problem("DaBin could not read the selected file. Choose a local file and try again.")
        }
    }

    private static func problem(_ message: String) -> CaptureStoreError { .invalidOriginal(message) }
}

