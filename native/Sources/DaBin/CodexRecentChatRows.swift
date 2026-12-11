import SwiftUI

struct CodexRecentChatRows: View {
    let choices: [CodexChatReview]
    let review: (CodexChatReview) -> Void

    var body: some View {
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("Recent chats to review")
                    .daBinFont(13, weight: .semibold).accessibilityAddTraits(.isHeader)
                ForEach(choices) { choice in
                    Button { review(choice) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "bubble.left").foregroundStyle(Palette.muted)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: choice.chat.title)
                                    .daBinFont(13, weight: .medium).lineLimit(1)
                                Text(verbatim: choice.workspaceName + " · " + choice.chat.updatedAt.formatted(.relative(presentation: .named)))
                                    .daBinFont(11).foregroundStyle(Palette.muted).lineLimit(1)
                                if let destination = choice.destination {
                                    Label("DaBin project: \(destination)", systemImage: "folder")
                                        .daBinFont(11).foregroundStyle(Palette.muted).lineLimit(1)
                                } else {
                                    Text("Choose a DaBin project")
                                        .daBinFont(11).foregroundStyle(Palette.muted)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                        }.padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(minHeight: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(DaBinMenuRowButtonStyle(highlighted: false, grouped: true))
                    .accessibilityHint("Review this chat before adding it to the import")
                    .accessibilityIdentifier("codex-review-chat-" + choice.chat.id)
                }
            }.accessibilityIdentifier("codex-recent-chats")
        }
    }
}
