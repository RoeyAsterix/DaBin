import SwiftUI

/// Hover and press feedback for rows inside a DaBin popover. The button keeps
/// its native keyboard, focus and accessibility behavior.
struct DaBinMenuRowButtonStyle: ButtonStyle {
    var highlighted = false
    var grouped = false

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, highlighted: highlighted, grouped: grouped)
    }

    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        let highlighted: Bool
        let grouped: Bool
        @Environment(\.daBinAccent) private var accent
        @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background {
                    if workspaceStyle.usesRoundedSurfaces {
                        let active = enabled && (highlighted || isHovered || configuration.isPressed)
                        if grouped {
                            BubbleMenuRowFill(tint: accent, highlighted: active, pressed: configuration.isPressed)
                        } else {
                            DaBinBubbleSurface(tint: accent, role: .command,
                                               highlighted: active, pressed: configuration.isPressed)
                        }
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


/// The menu supplies the opaque Bubble surface; only the row under the pointer
/// or keyboard selection adds a second contour.
struct BubbleMenuRowFill: View {
    let tint: Color
    let highlighted: Bool
    var pressed = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        shape.fill(tint.opacity(highlighted ? (pressed ? 0.24 : scheme == .dark ? 0.20 : 0.12) : 0))
            .overlay {
                if highlighted {
                    shape.strokeBorder(contrast == .increased ? Color.primary : tint.opacity(0.36),
                                       lineWidth: contrast == .increased ? 1.5 : 0.75)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
