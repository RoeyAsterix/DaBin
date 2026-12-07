import Foundation
import SwiftUI

/// Prompts and replies remain selectable verbatim. Offer a separate file action
/// only when the destination, rather than its visible Markdown label, is a Google file.
struct GoogleWorkspaceChatFile: Identifiable, Sendable {
    let url: URL
    let title: String?
    var id: String { url.absoluteString }

    static func files(in text: String) -> [Self] {
        guard text.localizedCaseInsensitiveContains("google.com"),
              let formatted = try? AttributedString(markdown: text,
                options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace)),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var result: [Self] = []
        var seen = Set<String>()
        func append(_ url: URL, title: String? = nil) {
            guard GoogleWorkspaceFile(url: url) != nil, seen.insert(url.absoluteString).inserted else { return }
            result.append(Self(url: url, title: title))
        }
        for run in formatted.runs {
            if Task.isCancelled { return [] }
            let label = String(formatted.characters[run.range])
            if let target = run[AttributeScopes.FoundationAttributes.LinkAttribute.self] {
                append(target, title: label == target.absoluteString ? nil : label)
            } else if run[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self]?.contains(.code) != true,
                      label.localizedCaseInsensitiveContains("google.com") {
                let range = NSRange(label.startIndex..., in: label)
                detector.enumerateMatches(in: label, range: range) { match, _, _ in
                    if let url = match?.url { append(url) }
                }
            }
        }
        return result
    }
}

struct GoogleWorkspaceChatLinks: View {
    let text: String
    @Environment(\.openURL) private var openURL
    @State private var loadedText: String?
    @State private var files: [GoogleWorkspaceChatFile] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if loadedText == text {
                ForEach(Array(files.enumerated()), id: \.element.id) { index, item in
                    if let file = GoogleWorkspaceFile(url: item.url) {
                        let name = item.title ?? file.product.displayName
                        Button { openURL(item.url) } label: {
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
                    }
                }
            }
        }
        .task(id: text) {
            let input = text
            let parse = Task.detached(priority: .userInitiated) { GoogleWorkspaceChatFile.files(in: input) }
            let matches = await withTaskCancellationHandler { await parse.value } onCancel: { parse.cancel() }
            guard !Task.isCancelled else { return }
            files = matches
            loadedText = input
        }
    }
}
