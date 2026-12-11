import SwiftUI

/// Keep the preview's existing click/drag surface, with a separate reader
/// control over its lower-right corner. The reader owns its own hit target,
/// so its click is never interpreted as opening or dragging the image.
/// The shared presenter opens only the saved image/PDF and
/// restores the lobby's focus without changing its window or reading position.
@MainActor struct ProjectLobbyMediaSurface<Content: View>: View {
    let state: AppState
    @ObservedObject var capture: Capture
    let ownerID: String
    let drag: NativeCardDrag
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @StateObject private var reader = TaskMediaFullScreenPresenter()

    private var showsReader: Bool {
        TaskMediaFullScreenPresenter.supports(capture)
            && CapturePreviewFileReference.original(store: state.store, capture: capture) != nil
    }

    var body: some View {
        content()
        .overlay(alignment: .bottomTrailing) {
            if showsReader {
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
                .padding(6)
            }
        }
        .background {
            GeometryReader { geometry in
                // The independent reader button and its inset belong to the
                // reader, even when a press moves slightly before release.
                let excluded = showsReader ? [CGRect(x: max(0, geometry.size.width - 46),
                    y: max(0, geometry.size.height - 46), width: 46, height: 46)] : []
                Color.clear.nativeContentDrag(identity: drag.identity, label: capture.title, excluding: excluded,
                    items: drag.items, onError: { state.reportFailure($0.localizedDescription) }, onEnd: drag.ended)
            }
        }
        .background(TaskPreviewWindowAnchor(presenter: reader)
            .frame(width: 0, height: 0).accessibilityHidden(true))
        // Fill the card row after positioning the reader and its drag exclusion on the media.
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { reader.close(restoreFocus: false) }
    }
}
