import SwiftUI

/// Displays only the user-facing messages returned by the currently granted Codex source.
@MainActor
struct CodexVisibleChatView: View {
    let load: () async throws -> [CodexVisibleMessage]
    let close: () -> Void
    var title: String? = nil
    var scopeDescription: String? = nil

    @FocusState private var findFocused: Bool
    @State private var messages: [CodexVisibleMessage]?
    @State private var error: String?
    @State private var reload = 0
    @State private var revision = 0
    @State private var query = ""
    @State private var matches: [Int] = []
    @State private var matchIndex = 0
    @State private var completedSearch: SearchKey?
    @State private var contextIndex = 0

    private let pageSize = 50
    private struct SearchKey: Equatable {
        let revision: Int
        let phrase: String
    }

    var body: some View {
        let search = SearchKey(revision: revision, phrase: query.trimmingCharacters(in: .whitespacesAndNewlines))
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button(action: close) { Label("Back", systemImage: "chevron.backward") }
                        .buttonStyle(DaBinActionButtonStyle(compact: true)).keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Back from full Codex chat")
                        .accessibilityIdentifier("codex-original-close")
                    Spacer(minLength: 3)
                    AIWorkSourceIcon(source: "Codex", size: 19).accessibilityHidden(true)
                    Text(scopeDescription == nil ? "Full Codex chat" : "Codex chat").daBinFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
                    Button { reload += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
                        .accessibilityLabel("Refresh chat").accessibilityIdentifier("codex-original-refresh")
                }
                if let title {
                    Text(verbatim: title).daBinFont(13, weight: .medium).lineLimit(2)
                        .accessibilityIdentifier("codex-original-title")
                }
                if let scopeDescription {
                    Text(scopeDescription).daBinFont(11).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("codex-original-date-scope")
                }
                if let messages, !messages.isEmpty {
                    HStack(spacing: 6) {
                        Button { findFocused = true } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                            .accessibilityLabel("Find in original chat")
                        TextField("Find in original chat", text: $query).textFieldStyle(.roundedBorder)
                            .focused($findFocused).accessibilityIdentifier("codex-original-find")
                            .onSubmit { if completedSearch == search { moveMatch(by: 1) } }
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).accessibilityLabel("Clear search")
                                .accessibilityIdentifier("codex-original-clear")
                        }
                    }
                }
            }.padding(14)
            Divider()
            if let error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(error).textSelection(.enabled)
                    Button("Try again") { reload += 1 }
                }.padding(14)
                Spacer()
            } else if let messages {
                if messages.isEmpty {
                    Text(scopeDescription == nil ? "No visible messages are available in this chat." : "No visible exchanges fall within these import dates. Change the date range in Connect or import to include more history.")
                        .foregroundStyle(.secondary).padding(14)
                    Spacer()
                } else if search.phrase.isEmpty {
                    conversation(messages)
                } else if completedSearch != search {
                    ProgressView("Finding messages…").controlSize(.small).padding(14)
                    Spacer()
                } else if matches.indices.contains(matchIndex), messages.indices.contains(matches[matchIndex]) {
                    match(messages[matches[matchIndex]], phrase: search.phrase)
                } else {
                    Text("No matching messages").foregroundStyle(.secondary).padding(14)
                    Spacer()
                }
            } else {
                ProgressView("Reading Codex history…").controlSize(.small).padding(14)
                Spacer()
            }
        }
        .buttonStyle(DaBinActionButtonStyle(compact: true))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("codex-original-chat")
        .task(id: reload) {
            messages = nil
            error = nil
            do {
                let result = try await load()
                try Task.checkCancellation()
                contextIndex = 0
                messages = result
                revision += 1
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .task(id: search) {
            guard !search.phrase.isEmpty, let messages else { completedSearch = nil; return }
            do {
                try await Task.sleep(for: .milliseconds(100))
                let work = Task.detached(priority: .userInitiated) {
                    let documents = messages.map { AIWorkThreadHistory.MessagePair(prompt: $0.text, reply: nil) }
                    return try AIWorkThreadHistory.MessagePair.matches(in: documents, query: search.phrase)
                }
                let indices = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                matches = indices
                matchIndex = 0
                completedSearch = search
            } catch {
                // The reader closed or the query changed while this search was running.
            }
        }
    }

    private func conversation(_ messages: [CodexVisibleMessage]) -> some View {
        let index = min(contextIndex, messages.count - 1)
        let first = index / pageSize * pageSize
        let end = min(first + pageSize, messages.count)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(messages.count > pageSize
                     ? "Messages \(first + 1)–\(end) of \(messages.count)"
                     : "\(messages.count) " + (messages.count == 1 ? "message" : "messages"))
                    .daBinFont(12).foregroundStyle(.secondary)
                Spacer(minLength: 3)
                if messages.count > pageSize {
                    Button { contextIndex = max(0, first - pageSize) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous messages").accessibilityIdentifier("codex-original-page-previous")
                        .disabled(first == 0)
                    Button { contextIndex = end } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Next messages").accessibilityIdentifier("codex-original-page-next")
                        .disabled(end == messages.count)
                }
            }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 7)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 17) {
                        ForEach(messages[first..<end], id: \.id) { message in
                            row(message).id(message.id)
                        }
                    }.padding(14)
                }
                .onAppear { proxy.scrollTo(messages[index].id, anchor: .top) }
            }.id(first)
        }
    }

    private func match(_ message: CodexVisibleMessage, phrase: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text("Match \(matchIndex + 1) of \(matches.count)").daBinFont(12).foregroundStyle(.secondary)
                Button { moveMatch(by: -1) } label: { Image(systemName: "chevron.up") }
                    .accessibilityLabel("Previous matching message").accessibilityIdentifier("codex-original-match-previous")
                    .disabled(matches.count < 2)
                Button { moveMatch(by: 1) } label: { Image(systemName: "chevron.down") }
                    .accessibilityLabel("Next matching message").accessibilityIdentifier("codex-original-match-next")
                    .disabled(matches.count < 2)
                Spacer(minLength: 3)
                Button("Show in chat") { contextIndex = matches[matchIndex]; query = "" }
                    .buttonStyle(.link).accessibilityIdentifier("codex-original-context")
            }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 7)
            ScrollView { row(message, query: phrase).padding(14) }.id(message.id)
        }
    }

    private func row(_ message: CodexVisibleMessage, query: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            AIWorkSpeaker(user: message.role == .user, source: "Codex",
                          timestamp: message.date?.formatted(date: .abbreviated, time: .shortened))
            AIWorkMessageText(text: message.text, query: query).frame(maxWidth: 660, alignment: .leading).padding(.leading, 25)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func moveMatch(by step: Int) {
        if !matches.isEmpty { matchIndex = (matchIndex + step + matches.count) % matches.count }
    }
}
