import Foundation
import SwiftUI

/// Prompts and replies remain selectable verbatim. Offer a separate file action
/// only when the destination, rather than its visible Markdown label, is a Google file.
struct GoogleWorkspaceChatFile: Identifiable, Sendable {
    let url: URL
    let title: String?
    var id: String { url.absoluteString }

    private struct Literal {
        let stem: String
        let suffix: Substring
    }

    static func files(in text: String) -> [Self] {
        guard text.localizedCaseInsensitiveContains("google.com"),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let prefix = "DaBinFile" + UUID().uuidString.replacingOccurrences(of: "-", with: "") + "X"
        guard let placeholder = try? NSRegularExpression(pattern: prefix + "([0-9]+)Z") else { return [] }
        var tokens: [Literal] = []
        var input = ""
        var start = text.startIndex
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard !Task.isCancelled else { return [] }
            guard match.url?.host?.lowercased() == "docs.google.com",
                  var range = Range(match.range, in: text) else { continue }
            // Preserve Markdown destinations and angle autolinks for Foundation. It resolves
            // escaped punctuation, HTML entities, titles and balanced parentheses in the URL.
            var preceding = text[..<range.lowerBound]
            while preceding.last?.isWhitespace == true { preceding = preceding.dropLast() }
            if preceding.hasSuffix("<") || preceding.hasSuffix("](") || preceding.hasSuffix("]:") { continue }
            // A trailing semicolon that completes an entity belongs to a literal pasted URL.
            if range.upperBound < text.endIndex, text[range.upperBound] == ";",
               text[range].range(of: #"&(?:#[xX][a-fA-F0-9]+|#[0-9]+|[A-Za-z][A-Za-z0-9]+)$"#,
                                 options: .regularExpression) != nil {
                range = range.lowerBound..<text.index(after: range.upperBound)
            }
            let raw = text[range]
            // Leave potential closing emphasis outside the opaque URL. Markdown
            // can consume its own delimiters; any characters still visible belong to the file link.
            var end = raw.endIndex
            if let last = raw.last, last == "*" || last == "_" || last == "`" {
                while end > raw.startIndex && raw[raw.index(before: end)] == last { raw.formIndex(before: &end) }
            }
            let marker = prefix + String(tokens.count) + "Z"
            tokens.append(Literal(stem: String(raw[..<end]), suffix: raw[end...]))
            input += text[start..<range.lowerBound] + marker
            start = end
        }
        input += text[start...]
        guard let formatted = try? AttributedString(markdown: input,
            options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return [] }
        var result: [Self] = []
        var seen = Set<String>()
        func append(_ literal: String, title: String? = nil) {
            guard let url = URL(string: literal), GoogleWorkspaceFile(url: url) != nil,
                  seen.insert(url.absoluteString).inserted else { return }
            result.append(Self(url: url, title: title == literal ? nil : title))
        }
        func entries(in string: String) -> [(Range<String.Index>, Literal)] {
            placeholder.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap { match in
                guard let range = Range(match.range, in: string), let digits = Range(match.range(at: 1), in: string),
                      let index = Int(string[digits]), tokens.indices.contains(index) else { return nil }
                return (range, tokens[index])
            }
        }
        for run in formatted.runs {
            if Task.isCancelled { return [] }
            let label = String(formatted.characters[run.range])
            if let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self] {
                let target = link.absoluteString
                var restored = label
                for (span, file) in entries(in: label).reversed() { restored.replaceSubrange(span, with: file.stem) }
                append(target, title: restored)
            } else if run[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self]?.contains(.code) != true {
                for (range, token) in entries(in: label) {
                    // A closing emphasis marker can split the visible suffix into a different style run.
                    let following = label[range.upperBound...].prefix(token.suffix.count)
                        + String(formatted.characters[run.range.upperBound...].prefix(token.suffix.count))
                    let suffix = zip(token.suffix, following).prefix(while: { $0 == $1 }).map(\.0)
                    append(token.stem + String(suffix))
                }
            }
        }
        return result
    }
}

struct GoogleWorkspaceChatLinks: View {
    let text: String
    @Environment(\.openURL) private var openURL
    @State private var failedURL: URL?
    @State private var loadedText: String?
    @State private var files: [GoogleWorkspaceChatFile] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if loadedText == text {
                ForEach(Array(files.enumerated()), id: \.element.id) { index, item in
                    if let file = GoogleWorkspaceFile(url: item.url) {
                        let name = item.title ?? file.product.displayName
                        Button {
                            openURL(item.url) { accepted in
                                failedURL = accepted ? nil : item.url
                                if !accepted {
                                    AccessibilityNotification.Announcement("macOS couldn’t open the link in your browser.").post()
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                GoogleWorkspaceArtwork(product: file.product)
                                    .frame(width: 22, height: 27).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: name).daBinFont(13, weight: .semibold).lineLimit(2)
                                    Text(verbatim: item.title == nil ? item.url.absoluteString : file.product.displayName)
                                        .daBinFont(11).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                                }
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Palette.muted)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Palette.soft, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title.map { "Open " + $0 + " in " + file.product.displayName }
                            ?? "Open in " + file.product.displayName)
                        .accessibilityIdentifier("google-chat-file-" + String(index))
                        .buddyHelp(item.url.absoluteString)
                        if failedURL == item.url {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("macOS couldn’t open the link in your browser.")
                                    .daBinFont(12).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("google-chat-browser-error")
                                Button("Dismiss") { failedURL = nil }
                                    .controlSize(.small)
                                    .accessibilityLabel("Dismiss browser error")
                                    .accessibilityIdentifier("google-chat-dismiss-browser-error")
                            }
                        }
                    }
                }
            }
        }
        .task(id: text) {
            failedURL = nil
            let input = text
            let parse = Task.detached(priority: .userInitiated) { GoogleWorkspaceChatFile.files(in: input) }
            let matches = await withTaskCancellationHandler { await parse.value } onCancel: { parse.cancel() }
            guard !Task.isCancelled else { return }
            files = matches
            loadedText = input
        }
    }
}
