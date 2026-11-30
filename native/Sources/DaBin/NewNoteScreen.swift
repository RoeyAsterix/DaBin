import SwiftUI

@MainActor
struct NewNoteScreen: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @FocusState private var textFocused: Bool
    @Environment(\.daBinAccent) private var accent
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Catch a thought").font(.system(size: zoom.fontSize(20), weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            TextEditor(text: $state.newNoteText).font(.system(size: zoom.fontSize(14))).lineSpacing(zoom.lineSpacing(4)).scrollContentBackground(.hidden)
                .background(NavigationEditorRegion(target: .newNote))
                .padding(workspaceStyle.usesRoundedSurfaces ? 6 : 12).frame(minHeight: 80).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line, lineWidth: 0.75))
                .focused($textFocused).accessibilityLabel("New note text")
                .accessibilityIdentifier("new-note-text")
            HStack {
                Label(state.newNoteProject ?? "Captions", systemImage: state.newNoteProject == nil ? "tray" : "folder")
                    .font(.system(size: zoom.fontSize(12))).foregroundStyle(Palette.muted).lineLimit(2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Save note to \(state.newNoteProject ?? "Captions")")
                    .accessibilityIdentifier("new-note-destination")
                    .buddyHelp("Save note to \(state.newNoteProject ?? "Captions")")
                Spacer(minLength: 0)
                Button("Cancel") { state.cancelNewNote() }.buttonStyle(.bordered)
                Button("Save note") { state.saveNewNote() }.buttonStyle(.borderedProminent)
                    .tint(accent).accessibilityIdentifier("new-note-save")
                    .disabled(state.newNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }.frame(maxWidth: zoom.value(860)).padding(16).frame(maxWidth: .infinity)
            .onAppear { textFocused = true }
    }
}
