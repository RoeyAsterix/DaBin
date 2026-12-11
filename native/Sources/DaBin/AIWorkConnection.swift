import Foundation

struct AIWorkProjectSelection: Codable, Equatable, Sendable {
    let workspace: String
    let threadIDs: Set<String>?
    var destination: String?
    let since: Date?
    var until: Date? = nil
    var fileTypes: Set<AIWorkFileType>? = nil

    func includesFile(path: String, nittyGrittyEnabled: Bool) -> Bool {
        !nittyGrittyEnabled || fileTypes?.contains(AIWorkFileType.type(for: path)) != false
    }

    func includes(threadID: String, date: Date) -> Bool {
        (threadIDs?.contains(threadID) ?? true) && CodexImportWindow(since: since, until: until).contains(date)
    }
}

struct AIWorkConnection: Codable, Sendable {
    let bookmark: Data?
    let workspace: String
    let since: Date?
    var paused: Bool
    // Existing bookmarks refer to exported receipts and must retain that scope.
    var source: Source?
    var projects: [AIWorkProjectSelection]?
    var usesHistory: Bool { source == .codexSessions }
    var hasSelectedChats: Bool { projects?.contains { $0.threadIDs?.isEmpty != true } ?? true }

    enum Source: String, Codable { case codexSessions }
}
