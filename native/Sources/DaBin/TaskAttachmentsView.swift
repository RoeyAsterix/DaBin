import SwiftUI
import UniformTypeIdentifiers

enum TaskAttachmentTypes {
    static let identifiers = [UTType.fileURL.identifier, UTType.url.identifier, UTType.image.identifier,
        UTType.pdf.identifier, UTType.movie.identifier, UTType.text.identifier, UTType.data.identifier]
}

@MainActor
struct TaskAttachmentsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var task: Capture
    var minimumCardWidth: CGFloat = 125
    var thumbnailHeight: CGFloat = 100
    @Environment(\.daBinAccent) private var accent
    private var attachments: [Capture] { state.store.attachments(for: task) }

    var body: some View {
        CaptionSelectionScope(state: state, captures: attachments, contextID: "task-attachments-" + task.id.uuidString) {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Label("Attachments", systemImage: "paperclip").font(.system(size: 13, weight: .semibold))
                if !attachments.isEmpty { Text("\(attachments.count)").font(.system(size: 11)).foregroundStyle(Palette.muted) }
                Spacer(minLength: 0)
                BuddyIconButton(symbol: "mic", title: "Record voice for this task") { state.showVoiceRecording(parentTask: task) }
                    .disabled(state.isImporting).accessibilityIdentifier("task-record-voice")
                BuddyIconButton(symbol: "doc.on.clipboard", title: "Paste into task") { state.pasteAttachments(to: task) }
                    .disabled(state.isImporting).accessibilityIdentifier("task-paste-attachments")
                BuddyIconButton(symbol: "plus", title: "Add files to task") { state.importTaskAttachments(to: task) }
                    .disabled(state.isImporting).accessibilityIdentifier("task-add-attachments")
            }
            if attachments.isEmpty {
                Text("Drop files, images or captions anywhere in this task.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).padding(.vertical, 12)
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumCardWidth), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(attachments) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                CaptionSelectionButton(state: state, captures: [item])
                                Spacer(minLength: 0)
                                CaptureControls(state: state, capture: item, includesRemoval: true)
                            }
                            Button { state.openCapture(item.id) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Group {
                                        if CaptureCardPreviewPolicy.hasMedia(item) {
                                            CaptureCardThumbnail(store: state.store, capture: item)
                                        } else {
                                            CaptureThumbnail(store: state.store, capture: item)
                                        }
                                    }.frame(height: thumbnailHeight).clipShape(RoundedRectangle(cornerRadius: 9))
                                    if !CaptureCardPreviewPolicy.isFilenameTitle(item) {
                                        Text(CaptureCardPreviewPolicy.title(item)).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Open attachment \(CaptureCardPreviewPolicy.title(item))")
                                .accessibilityIdentifier("task-open-attachment-" + item.id.uuidString)
                                .captureDragSource(state: state, capture: item)
                            CaptureOriginalFolderButton(state: state, capture: item)
                            HStack {
                                CaptureSourceIcon(capture: item, size: 14)
                                Text(captureClock(item)).font(.system(size: 10)).foregroundStyle(Palette.muted)
                                Spacer(minLength: 0)
                                CaptureTrashButton(state: state, capture: item)
                            }
                        }.padding(8).background(Palette.surface, in: RoundedRectangle(cornerRadius: 11))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("task-attachment-card-\(item.id.uuidString)")
                    }
                }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: attachments.isEmpty ? [4, 4] : [])))
            .accessibilityElement(children: .contain).accessibilityLabel("Task attachments")
        }
    }
}
