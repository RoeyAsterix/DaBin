import SwiftUI

@MainActor
struct CaptionTitleEditor: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var draft: CaptureDraft
    let fontSize: CGFloat
    @Environment(\.daBinAccent) private var accent
    @State private var isFocused = false

    private var title: Binding<String> {
        Binding(get: {
            if draft.hasTitleChanges { return draft.title }
            return CaptureCardPreviewPolicy.isFilenameTitle(capture) ? "" : capture.title
        }, set: { draft.setCaptionTitleInput($0, for: capture) })
    }

    var body: some View {
        HStack(spacing: 6) {
            CaptureTitleField(text: title, fontSize: fontSize, isFocused: $isFocused,
                              placeholder: "Name this caption",
                              mode: .caption(submit: {
                                  !draft.hasTitleChanges || state.renameCaption(capture, to: draft.title)
                              }, cancel: {
                                  draft.discardTitleEdit(from: capture)
                              }))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NavigationEditorRegion(target: .detailTitle))
            Button { isFocused = true } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isFocused ? accent : Palette.muted)
            .accessibilityLabel("Edit caption title")
            .accessibilityIdentifier("caption-title-edit")
            .buddyHelp("Edit caption title")
        }
        .padding(.vertical, 2)
        .overlay(alignment: .bottom) {
            if isFocused {
                Rectangle().fill(accent.opacity(0.6)).frame(height: 1).allowsHitTesting(false)
            }
        }
        .onAppear { isFocused = state.detailFocus == "caption-title" }
        .onChange(of: state.detailFocus) { _, focus in isFocused = focus == "caption-title" }
    }
}
