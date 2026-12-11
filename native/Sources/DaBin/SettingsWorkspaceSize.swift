import SwiftUI

/// Only the board controller owns the native window, display bounds and saved frame.
@MainActor protocol WorkspaceWindowSizing: AnyObject {
    var currentWorkspaceSize: CGSize { get }
    var defaultWorkspaceSize: CGSize? { get }
    @discardableResult func setDefaultWorkspaceSize(_ size: CGSize) -> CGSize?
    func clearDefaultWorkspaceSize()
}

@MainActor
struct SettingsWorkspaceSize: View {
    weak var sizing: (any WorkspaceWindowSizing)?
    @State private var width = ""
    @State private var height = ""
    @State private var savedSize: CGSize?

    private var requestedSize: CGSize? {
        guard let width = Int(width.trimmingCharacters(in: .whitespacesAndNewlines)),
              let height = Int(height.trimmingCharacters(in: .whitespacesAndNewlines)),
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Workspace size").daBinFont(18, weight: .semibold, design: .rounded)
                Spacer()
                if savedSize != nil {
                    Button("Reset") {
                        sizing?.clearDefaultWorkspaceSize()
                        loadSize()
                    }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityLabel("Reset default workspace size")
                    .accessibilityIdentifier("settings-workspace-size-reset")
                }
            }
            HStack(spacing: 12) {
                dimensionField("Width", value: $width)
                dimensionField("Height", value: $height)
            }
            if requestedSize == nil {
                Text("Enter whole numbers greater than zero for width and height.")
                    .daBinFont(12).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-workspace-size-validation")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { sizeActions }
                VStack(alignment: .leading, spacing: 6) { sizeActions }
            }
            if let savedSize {
                Text("DaBin opens at \(Int(savedSize.width.rounded())) × \(Int(savedSize.height.rounded())) pt, fitted to your display.")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            } else {
                Text("Choose the size DaBin opens at, or resize the window and save its current size.")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            }
        }
        .onAppear { loadSize() }
        .onSubmit { apply(requestedSize) }
    }

    @ViewBuilder private var sizeActions: some View {
        Button("Apply size") { apply(requestedSize) }
            .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
            .disabled(requestedSize == nil)
            .accessibilityHint("Resizes the workspace and sets its opening dimensions")
            .accessibilityIdentifier("settings-workspace-size-apply")
        Button("Use current size as default") { apply(sizing?.currentWorkspaceSize) }
            .buttonStyle(DaBinActionButtonStyle(compact: true))
            .accessibilityIdentifier("settings-workspace-size-use-current")
            .daBinTutorialAnchor(.demonstrationDestination)
    }

    private func dimensionField(_ title: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).daBinFont(12)
            HStack(spacing: 4) {
                TextField(title, text: value).textFieldStyle(.roundedBorder).daBinFont(14)
                    .accessibilityLabel("\(title) in points")
                    .accessibilityIdentifier("settings-workspace-size-\(title.lowercased())")
                Text("pt").daBinFont(12).foregroundStyle(Palette.muted)
            }
        }
    }

    private func loadSize() {
        guard let sizing else { return }
        savedSize = sizing.defaultWorkspaceSize
        let size = savedSize ?? sizing.currentWorkspaceSize
        width = String(Int(size.width.rounded()))
        height = String(Int(size.height.rounded()))
    }

    private func apply(_ size: CGSize?) {
        guard let size, sizing?.setDefaultWorkspaceSize(size) != nil else { return }
        loadSize()
    }
}
