import SwiftUI

/// A predictable first page for capture actions on every card surface. Each
/// caller supplies its existing commands so draft ownership, copy feedback,
/// project selection and recoverable deletion keep their original behavior.
@MainActor struct CaptureActionMenuLayout<Primary: View, Editing: View, Organizing: View, Files: View, Removal: View>: View {
    let captureID: UUID
    var showsEditing = true
    var showsOrganizing = true
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let editing: () -> Editing
    @ViewBuilder let organizing: () -> Organizing
    @ViewBuilder let files: () -> Files
    @ViewBuilder let removal: () -> Removal

    var body: some View {
        primary()
        Divider()
        if showsEditing {
            DaBinMenu(.captureEditing) { editing() } label: {
                Label("Edit & plan", systemImage: "square.and.pencil")
            }.accessibilityIdentifier("capture-menu-edit-" + captureID.uuidString)
        }
        if showsOrganizing {
            DaBinMenu(.captureOrganizing) { organizing() } label: {
                Label("Organize", systemImage: "folder")
            }.accessibilityIdentifier("capture-menu-organize-" + captureID.uuidString)
        }
        DaBinMenu(.captureFiles) { files() } label: {
            Label("File & details", systemImage: "doc.text.magnifyingglass")
        }.accessibilityIdentifier("capture-menu-files-" + captureID.uuidString)
        removal()
    }
}
