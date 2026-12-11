import SwiftUI

/// One quiet grouping treatment for every Settings page, using theme tokens.
struct SettingsSectionSurface: ViewModifier {
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.colorSchemeContrast) private var contrast
    private var radius: CGFloat {
        switch style {
        case .classic, .devin: 10
        case .orbit: 16
        case .bubble: 22
        }
    }
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(contrast == .increased ? Palette.muted : Palette.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}
