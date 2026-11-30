import SwiftUI

/// Keep the preview's existing click/drag surface, with a separate reader
/// control beneath it. Its hit area never belongs to the image's drag rectangle.
/// The shared presenter opens only the saved image/PDF and
/// restores the lobby's focus without changing its window or reading position.
@MainActor struct ProjectLobbyMediaSurface<Content: View>: View {
    let state: AppState
    @ObservedObject var capture: Capture
    let ownerID: String
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @StateObject private var reader = TaskMediaFullScreenPresenter()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            if TaskMediaFullScreenPresenter.supports(capture),
               CapturePreviewFileReference.original(store: state.store, capture: capture) != nil {
                Button {
                    reader.show(store: state.store, capture: capture, from: reader.previewWindow,
                        colorScheme: colorScheme, accent: accent, workspaceStyle: workspaceStyle,
                        onOpenOriginal: { state.openOriginal(capture) })
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line, lineWidth: 0.6))
                }
                .buttonStyle(.plain).foregroundStyle(Palette.foreground)
                .accessibilityLabel("View full screen")
                .accessibilityIdentifier("project-preview-full-screen-" + ownerID)
                .buddyHelp("View full screen")
            }
        }
        .background(TaskPreviewWindowAnchor(presenter: reader)
            .frame(width: 0, height: 0).accessibilityHidden(true))
        .onDisappear { reader.close(restoreFocus: false) }
    }
}
