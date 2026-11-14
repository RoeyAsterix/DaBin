import SwiftUI

/// Hover and press feedback for rows inside a DaBin popover. The button keeps
/// its native keyboard, focus and accessibility behavior.
struct DaBinMenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.daBinAccent) private var accent
        @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background {
                    if workspaceStyle == .bubble {
                        // Keep content on the workspace behind this floating row
                        // from showing through its label. Only the light changes.
                        DaBinBubbleSurface(tint: accent, role: .control,
                                          highlighted: isHovered, pressed: configuration.isPressed)
                            .brightness(enabled && (isHovered || configuration.isPressed) ? 0.065 : 0)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(accent.opacity(enabled ? highlightOpacity : 0))
                    }
                }
                .scaleEffect(configuration.isPressed && !reduceMotion && workspaceStyle == .classic ? 0.985 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }

        private var highlightOpacity: Double {
            if configuration.isPressed { return 0.19 }
            return isHovered ? 0.11 : 0
        }
    }
}
