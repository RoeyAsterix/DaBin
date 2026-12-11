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
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    private var attachments: [Capture] { state.store.attachments(for: task) }

    var body: some View {
        CaptionSelectionScope(state: state, captures: attachments, contextID: "task-attachments-" + task.id.uuidString) {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Label("Attachments", systemImage: "paperclip").font(.system(size: 13, weight: .semibold))
                if !attachments.isEmpty { Text("\(attachments.count)").font(.system(size: 11)).foregroundStyle(Palette.muted) }
                Spacer(minLength: 0)
                Button { state.showVoiceRecording(parentTask: task) } label: { Image(systemName: "mic") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true)).accessibilityLabel("Record voice for this task")
                    .buddyHelp("Record voice for this task")
                    .disabled(state.isImporting).accessibilityIdentifier("task-record-voice")
                Button { state.pasteAttachments(to: task) } label: { Image(systemName: "doc.on.clipboard") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true)).accessibilityLabel("Paste into task")
                    .buddyHelp("Paste into task")
                    .disabled(state.isImporting).accessibilityIdentifier("task-paste-attachments")
                Button { state.importTaskAttachments(to: task) } label: { Image(systemName: "plus") }
                    .buttonStyle(DaBinActionButtonStyle(iconOnly: true)).accessibilityLabel("Add files to task")
                    .buddyHelp("Add files to task")
                    .disabled(state.isImporting).accessibilityIdentifier("task-add-attachments")
            }
            if attachments.isEmpty {
                Text("Drop files, images or captions anywhere in this task.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumCardWidth), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(attachments) { item in
                        let googleFile = GoogleWorkspaceFile(capture: item)
                        let hasFilenameTitle = CaptureCardPreviewPolicy.isFilenameTitle(item)
                        let title = googleFile != nil && hasFilenameTitle
                            ? CaptureCardPreviewPolicy.fallbackFilename(item) : CaptureCardPreviewPolicy.title(item)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                CaptionSelectionButton(state: state, captures: [item])
                                Spacer(minLength: 0)
                                CaptureControls(state: state, capture: item, includesRemoval: true)
                                    .daBinActionMenuStyle(iconOnly: true)
                            }
                            if let googleFile {
                                GoogleWorkspacePreview(store: state.store, capture: item, file: googleFile)
                                    .frame(height: thumbnailHeight)
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                    .captureDragSource(state: state, capture: item)
                            }
                            Button { state.openCapture(item.id) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    if googleFile == nil {
                                        Group {
                                            if CaptureCardPreviewPolicy.hasMedia(item) {
                                                CaptureCardThumbnail(store: state.store, capture: item)
                                            } else {
                                                CaptureThumbnail(store: state.store, capture: item)
                                            }
                                        }.frame(height: CaptureCardPreviewPolicy.usesCompactFileFallback(item) ? nil : thumbnailHeight)
                                            .clipShape(RoundedRectangle(cornerRadius: 9))
                                    }
                                    if googleFile != nil || !hasFilenameTitle {
                                        Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Open attachment \(title)")
                                .accessibilityIdentifier("task-open-attachment-" + item.id.uuidString)
                                .captureDragSource(state: state, capture: item)
                            CaptureOriginalFolderButton(state: state, capture: item)
                            HStack {
                                CaptureSourceIcon(capture: item, size: 14)
                                Text(captureClock(item)).font(.system(size: 10)).foregroundStyle(Palette.muted)
                                Spacer(minLength: 0)
                                CaptureTrashButton(state: state, capture: item)
                            }
                        }.padding(workspaceStyle.usesRoundedSurfaces ? 6 : 8)
                            .background {
                                if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
                                else { RoundedRectangle(cornerRadius: 11).fill(Palette.surface) }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("task-attachment-card-\(item.id.uuidString)")
                    }
                }
            }
        }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain).accessibilityLabel("Task attachments")
        }
    }
}
