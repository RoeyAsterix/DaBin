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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { isExpanded || needsAttention }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 8 : 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { isExpanded = !expanded }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(needsAttention ? Palette.task : accent)
                        .frame(width: 24, height: 24)
                        .background((needsAttention ? Palette.task : accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            heading.fixedSize()
                            summaryLabel.lineLimit(1).fixedSize()
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            heading
                            summaryLabel.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(TaskDisclosureButtonStyle(tint: needsAttention ? Palette.task : accent, expanded: expanded))
                .accessibilityLabel(title)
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
        }
    }

    private var heading: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.foreground)
    }

    private var summaryLabel: some View {
        Text(summary).font(.system(size: 11)).foregroundStyle(Palette.muted)
            .multilineTextAlignment(.leading)
    }
}

/// These are document section rows rather than another layer of action pills.
/// The entire row remains a native Button, including keyboard activation.
private struct TaskDisclosureButtonStyle: ButtonStyle {
    let tint: Color
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 6).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(tint.opacity(isEnabled && (hovering || configuration.isPressed) ? 0.09 : expanded ? 0.035 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Palette.line.opacity(0.55)).frame(height: 0.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}
