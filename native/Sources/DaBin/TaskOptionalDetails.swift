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
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { isExpanded || needsAttention }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 10 : 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { isExpanded = !expanded }
            } label: {
                HStack(alignment: .center, spacing: 9) {
                    Image(systemName: symbol).foregroundStyle(accent).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.foreground)
                        Text(summary).font(.system(size: 11)).foregroundStyle(Palette.muted)
                            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
                }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title)
                .accessibilityValue((expanded ? "Expanded. " : "Collapsed. ") + summary)
                .accessibilityHint(needsAttention ? "Correct the highlighted details before saving" : "Show or hide optional details")
                .accessibilityIdentifier(identifier)
            if expanded { content().transition(.opacity) }
        }.padding(11).background(Palette.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 0.8))
    }
}
