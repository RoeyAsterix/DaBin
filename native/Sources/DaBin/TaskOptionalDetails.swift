import SwiftUI

/// Disclosure only changes presentation. Draft values stay in their existing
/// owner; validation can keep the relevant controls visible until corrected.
@MainActor
struct TaskOptionalDetails<Content: View>: View {
    let title: String
    let symbol: String
    let summary: String
    let identifier: String
    var needsAttention = false
    /// Readers with native editor or Undo state can opt into stable lifetime.
    /// Collapsing only removes their layout and interaction, not their state.
    var preservesContent = false
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { isExpanded || needsAttention }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? (workspaceStyle.usesRoundedSurfaces ? 6 : 10) : 0) {
            Button {
                let animation = workspaceStyle.usesRoundedSurfaces
                    ? (expanded ? DaBinBubbleMotion.release : DaBinBubbleMotion.settle)
                    : .easeInOut(duration: 0.16)
                withAnimation(reduceMotion ? nil : animation) { isExpanded = !expanded }
            } label: {
                HStack(alignment: .center, spacing: 9) {
                    Image(systemName: symbol).foregroundStyle(accent).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.foreground)
                        Text(summary).font(.system(size: 11)).foregroundStyle(Palette.muted)
                            .lineLimit(2).frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, alignment: .leading)
                    }
                    Image(systemName: workspaceStyle == .classic && expanded ? "chevron.up" : "chevron.down")
                        .rotationEffect(.degrees(workspaceStyle.usesRoundedSurfaces && expanded ? 180 : 0))
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
                }
                .padding(.horizontal, workspaceStyle.usesRoundedSurfaces ? 9 : 0)
                .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, minHeight: 36, alignment: .leading)
                .background { if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control, highlighted: expanded) } }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title)
                .accessibilityValue((expanded ? "Expanded. " : "Collapsed. ") + summary)
                .accessibilityHint(needsAttention ? "Correct the highlighted details before saving" : "Show or hide optional details")
                .accessibilityIdentifier(identifier)
            if preservesContent {
                content()
                    .frame(height: expanded ? nil : 0, alignment: .top)
                    .clipped().opacity(expanded ? 1 : 0)
                    .disabled(!expanded).allowsHitTesting(expanded)
                    .accessibilityHidden(!expanded)
            } else if expanded { content().transition(.opacity) }
        }.padding(workspaceStyle.usesRoundedSurfaces ? 0 : 11)
            .background {
                if workspaceStyle == .classic {
                    RoundedRectangle(cornerRadius: 12).fill(Palette.surface.opacity(0.65))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 0.8))
                }
            }
    }
}
