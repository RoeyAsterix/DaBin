import Foundation

struct CodexVisibleMessage: Identifiable, Hashable, Sendable {
    enum Role: String, Hashable, Sendable { case user, assistant }
    let id: String
    let role: Role
    let text: String
    let date: Date?
}

/// Merges copies of the same rollout while retaining original ordering for events with equal times.
struct CodexVisibleHistory {
    static let maximumMessages = 10_000
    static let maximumBytes = 16 * 1024 * 1024
    static var tooLarge: CaptureStoreError {
        .invalidOriginal("This chat is too large to display in full. You can still search its saved exchanges.")
    }

    private(set) var messages: [CodexVisibleMessage] = []
    private var indices: [String: Int] = [:]
    private var bytes = 0

    mutating func append(_ event: CodexVisibleMessage) throws {
        if let index = indices[event.id] {
            let prior = messages[index]
            guard prior.role == event.role, prior.text == event.text else {
                throw CaptureStoreError.invalidOriginal("Two local copies of this chat disagree about the same message.")
            }
            return
        }
        let size = event.text.utf8.count
        guard messages.count < Self.maximumMessages, size <= Self.maximumBytes - bytes else { throw Self.tooLarge }
        indices[event.id] = messages.count
        bytes += size
        messages.append(event)
    }

    var chronological: [CodexVisibleMessage] {
        messages.enumerated().sorted { a, b in
            let first = a.element.date ?? .distantPast
            let second = b.element.date ?? .distantPast
            return first == second ? a.offset < b.offset : first < second
        }.map(\.element)
    }
}
