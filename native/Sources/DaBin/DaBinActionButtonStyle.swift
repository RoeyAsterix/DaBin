import SwiftUI

/// One action-control family for tasks and their editors. Emphasis changes the
/// tint, never the target geometry, and leaves Button's native keyboard and
/// accessibility behavior intact. Completion switches and selection dots keep
/// their distinct meanings rather than looking like another command.
struct DaBinActionButtonStyle: ButtonStyle {
    enum Emphasis { case standard, primary }
    var emphasis: Emphasis = .standard
    var selected = false
    var iconOnly = false
    var compact = false
    var focused = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, emphasis: emphasis, selected: selected, iconOnly: iconOnly, compact: compact, focused: focused)
    }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let emphasis: Emphasis
        let selected: Bool
        let iconOnly: Bool
        let compact: Bool
        let focused: Bool
        @Environment(\.daBinAccent) private var accent
        @Environment(\.daBinWorkspaceStyle) private var style
        @Environment(\.workspaceZoom) private var zoom
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovered = false

        private var highlighted: Bool {
            enabled && (selected || emphasis == .primary || hovered || focused || configuration.isPressed)
        }

        var body: some View {
            configuration.label
                .font(.system(size: zoom.fontSize(12, minimum: 11, maximum: 15),
                              weight: emphasis == .primary || selected ? .semibold : .medium))
                .padding(.horizontal, iconOnly ? 0 : 10)
                .padding(.vertical, iconOnly ? 0 : 6)
                .frame(minWidth: iconOnly || compact ? 32 : 38, minHeight: iconOnly || compact ? 32 : 38)
                .foregroundStyle(Palette.foreground)
                .background {
                    if style.usesRoundedSurfaces {
                        DaBinBubbleSurface(tint: accent, role: .control,
                                           highlighted: highlighted,
                                           pressed: enabled && configuration.isPressed)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(accent.opacity(highlighted ? 0.16 : 0.055))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(contrast == .increased ? Color.primary : accent.opacity(highlighted ? 0.5 : 0.22),
                                                  lineWidth: contrast == .increased ? 1.5 : 0.75)
                            }
                    }
                }
                .overlay {
                    if enabled && focused {
                        RoundedRectangle(cornerRadius: style.usesRoundedSurfaces ? 10 : 8, style: .continuous)
                            .strokeBorder(contrast == .increased ? Color.primary : accent, lineWidth: 2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: style.usesRoundedSurfaces ? 10 : 8,
                                               style: .continuous))
                .opacity(enabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
                .onHover { hovered = $0 }
        }
    }
}

/// Shared card commands opt in only inside tasks; other card surfaces retain
/// their established appearance until they adopt the same control family.
private struct UnifiedTaskActionControlsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var unifiedTaskActionControls: Bool {
        get { self[UnifiedTaskActionControlsKey.self] }
        set { self[UnifiedTaskActionControlsKey.self] = newValue }
    }
}
extension View {
    @ViewBuilder func taskActionButtonStyle(unified: Bool, iconOnly: Bool) -> some View {
        if unified { buttonStyle(DaBinActionButtonStyle(iconOnly: iconOnly, compact: true)) }
        else { buttonStyle(.plain) }
    }
}

/// Menus own their real trigger button, so they must opt in at that boundary
/// instead of relying on a ButtonStyle applied outside their internal button.
struct DaBinActionMenuControl {
    var iconOnly = false
    var compact = false
    var selected = false
}
private struct DaBinActionMenuControlKey: EnvironmentKey {
    static let defaultValue: DaBinActionMenuControl? = nil
}
extension EnvironmentValues {
    var daBinActionMenuControl: DaBinActionMenuControl? {
        get { self[DaBinActionMenuControlKey.self] }
        set { self[DaBinActionMenuControlKey.self] = newValue }
    }
}
extension View {
    func daBinActionMenuStyle(iconOnly: Bool = false, compact: Bool = false, selected: Bool = false) -> some View {
        environment(\.daBinActionMenuControl,
                    DaBinActionMenuControl(iconOnly: iconOnly, compact: compact, selected: selected))
    }
}
