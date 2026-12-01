import SwiftUI

/// One consistent route to the saved original across every card surface.
/// File validation happens when pressed, never while laying out a scrolling list.
@MainActor
struct CaptureOriginalFolderButton: View {
    @Environment(\.unifiedTaskActionControls) private var unifiedControls
    let state: AppState
    @ObservedObject var capture: Capture
    var compact = false

    var body: some View {
        if capture.attachmentRelativePath != nil {
            Button { state.openOriginalFolder(capture) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                    if !compact { Text("Original folder").lineLimit(1) }
                }
                .font(unifiedControls ? nil : .system(size: 11, weight: .medium))
                .padding(.horizontal, unifiedControls || compact ? 0 : 6)
                .frame(minWidth: unifiedControls ? nil : 32, minHeight: unifiedControls ? nil : 32)
                .contentShape(Rectangle())
            }
            .taskActionButtonStyle(unified: unifiedControls, iconOnly: compact).foregroundStyle(Palette.muted)
            .accessibilityLabel("Open original folder for \(capture.title)")
            .accessibilityIdentifier("capture-original-folder-\(capture.id.uuidString)")
            .buddyHelp("Open original folder · Find the saved file in Finder")
        }
    }
}
