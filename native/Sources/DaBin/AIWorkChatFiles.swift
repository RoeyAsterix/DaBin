import SwiftUI

/// A chat's retained outputs, including files from collapsed exchanges.
@MainActor struct AIWorkChatFiles: View {
    let state: AppState
    let history: AIWorkThreadHistory
    let openPreview: (UUID) -> Void

    var body: some View {
        let files = history.files
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Files").daBinFont(16, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                    Text(files.count.formatted()).foregroundStyle(Palette.muted)
                }
                if files.isEmpty {
                    Text("No files were saved in this chat.").foregroundStyle(Palette.muted)
                }
                ForEach(files) { item in
                    AIWorkChatFileRow(state: state, item: item, version: history.version(for: item)) {
                        openPreview(item.id)
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-chat-files")
    }
}

@MainActor private struct AIWorkChatFileRow: View {
    let state: AppState
    @ObservedObject var item: Capture
    let version: Int?
    let openPreview: () -> Void

    var body: some View {
        let retention = AIWorkFileRetention(capture: item)
        VStack(alignment: .leading, spacing: 6) {
            Button(action: openPreview) {
                Label(item.originalFilename ?? item.aiWork?.cardHeading ?? item.title, systemImage: "doc")
                    .daBinFont(13, weight: .semibold).lineLimit(2).truncationMode(.middle)
                    .frame(minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ai-chat-file-open-" + item.id.uuidString)
            .buddyHelp("Open file details")

            HStack(spacing: 6) {
                Text(retention.label).buddyHelp(retention.detail)
                if let version { Text("Version \(version)") }
                Text(item.capturedAt, format: .dateTime.month(.abbreviated).day())
            }
            .daBinFont(11)
            .foregroundStyle(Palette.muted)

            AIWorkCardDownload(state: state, capture: item)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-chat-file-row-" + item.id.uuidString)
    }
}
