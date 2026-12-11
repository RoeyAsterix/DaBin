import SwiftUI

/// A single set of buttons keeps keyboard focus and accessibility identities
/// stable when resizing the window or changing DaBin's text size.
struct SettingsSectionNavigation: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focused: SettingsCategory?
    @State private var hovered: SettingsCategory?
    let selected: SettingsCategory
    var sidebar = false
    let choose: (SettingsCategory) -> Void

    private var cornerRadius: CGFloat {
        switch style {
        case .classic: 6
        case .devin: 6
        case .orbit: 9
        case .bubble: 15
        }
    }

    var body: some View {
        let layout = sidebar ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(SettingsTabLayout())
        layout {
            ForEach(SettingsCategory.allCases) { category in
                VStack(alignment: .leading, spacing: 5) {
                if sidebar, let group = category.groupTitle {
                    Text(group).daBinFont(11, weight: .semibold).foregroundStyle(Palette.muted)
                        .padding(.horizontal, 10).padding(.top, category == .aiTools ? 3 : 14)
                        .accessibilityAddTraits(.isHeader)
                }
                let current = category == selected
                Button {
                    choose(category)
                    focused = category
                } label: {
                    HStack(spacing: sidebar ? 9 : 5) {
                        Image(systemName: category.symbol)
                            .daBinFont(13, weight: .medium)
                            .foregroundStyle(current ? accent : Palette.muted)
                            .frame(width: 17)
                            .accessibilityHidden(true)
                        Text(category.title).daBinFont(12, weight: .semibold)
                            .foregroundStyle(Palette.foreground).lineLimit(1)
                            .fixedSize(horizontal: sidebar, vertical: true)
                        if sidebar {
                            Spacer(minLength: 0)
                            if current { Image(systemName: "chevron.right").daBinFont(10, weight: .semibold).foregroundStyle(accent) }
                        }
                    }
                    .fixedSize(horizontal: !sidebar, vertical: true)
                    .padding(.horizontal, sidebar ? 10 : 4)
                    .frame(maxWidth: .infinity, minHeight: sidebar ? 40 : 36)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        if current {
                            shape.fill(accent.opacity(contrast == .increased ? 0.18 : 0.10))
                            shape.strokeBorder(accent.opacity(contrast == .increased ? 1 : 0.35), lineWidth: 1)
                            if contrast == .increased {
                                shape.strokeBorder(Palette.foreground, lineWidth: 1.5)
                            }
                        } else if hovered == category {
                            shape.fill(Palette.muted.opacity(0.10))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(true, interactions: .edit)
                .focused($focused, equals: category)
                .onHover { inside in
                    if inside { hovered = category }
                    else if hovered == category { hovered = nil }
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { press in
                    let tabs = SettingsCategory.allCases
                    // macOS delivers key repeats to the button that received the first press.
                    guard let index = tabs.firstIndex(of: focused ?? selected) else { return .ignored }
                    let next: SettingsCategory
                    switch press.key {
                    case .home: next = tabs[tabs.startIndex]
                    case .end: next = tabs[tabs.count - 1]
                    case .upArrow: next = tabs[(index + tabs.count - 1) % tabs.count]
                    case .leftArrow: next = tabs[(index + tabs.count + (layoutDirection == .rightToLeft ? 1 : -1)) % tabs.count]
                    case .rightArrow: next = tabs[(index + tabs.count + (layoutDirection == .rightToLeft ? -1 : 1)) % tabs.count]
                    default: next = tabs[(index + 1) % tabs.count]
                    }
                    choose(next)
                    focused = next
                    return .handled
                }
                .accessibilityLabel(category.title)
                .accessibilityValue(current ? "Selected" : "Not selected")
                .accessibilityHint(category.summary)
                .accessibilityAddTraits(current ? .isSelected : [])
                .accessibilityIdentifier("settings-tab-" + category.rawValue)
                .daBinTutorialAnchor(.storageCategory, when: category == .storage)
                }
            }
        }
        .padding(sidebar ? 6 : 3)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: cornerRadius + 3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius + 3, style: .continuous)
                .strokeBorder(contrast == .increased ? Palette.muted : Palette.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
        .accessibilityIdentifier("settings-categories")
    }
}

/// Use the fewest balanced rows that fit the full labels. Spare width is
/// shared within each row so the first and last tabs align with the content.
private struct SettingsTabLayout: Layout {
    private let spacing: CGFloat = 2

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    private func rowWidth(_ sizes: ArraySlice<CGSize>) -> CGFloat {
        sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
    }

    private func rows(for sizes: [CGSize], width: CGFloat) -> [Range<Int>] {
        guard !sizes.isEmpty else { return [] }
        for count in 1...sizes.count {
            var start = 0
            let rows = (0..<count).map { row in
                let length = sizes.count / count + (row < sizes.count % count ? 1 : 0)
                defer { start += length }
                return start..<(start + length)
            }
            if rows.allSatisfy({ rowWidth(sizes[$0]) <= width }) { return rows }
        }
        return sizes.indices.map { $0..<($0 + 1) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache sizes: inout [CGSize]) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? rowWidth(sizes[...])
        let rowCount = rows(for: sizes, width: width).count
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: width, height: CGFloat(rowCount) * height + CGFloat(max(0, rowCount - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache sizes: inout [CGSize]) {
        let height = sizes.map(\.height).max() ?? 0
        var y = bounds.minY
        for row in rows(for: sizes, width: bounds.width) {
            let extra = (bounds.width - rowWidth(sizes[row])) / CGFloat(row.count)
            var x = bounds.minX
            for index in row {
                let width = max(0, sizes[index].width + extra)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: .init(width: width, height: height))
                x += width + spacing
            }
            y += height + spacing
        }
    }
}
