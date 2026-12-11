import SwiftUI

enum OrbitWorkspaceTab: CaseIterable, Identifiable {
    case projects, tasks, captions

    var id: Self { self }
    var title: String {
        switch self {
        case .projects: "Projects"
        case .tasks: "Tasks"
        case .captions: "Captions"
        }
    }

    var symbol: String {
        switch self {
        case .projects: "folder"
        case .tasks: "checkmark.circle"
        case .captions: "tray"
        }
    }

    var accessibilityID: String {
        switch self {
        case .projects: "primary-workspace"
        case .tasks: "primary-today"
        case .captions: "primary-inbox"
        }
    }
}

/// Give the editable search field and project picker stable native identities
/// as the available width changes, including when an AI side reader opens.
struct OrbitQueryRow: Layout {
    var minimumSearchWidth: CGFloat
    private func pickerWidth(for width: CGFloat) -> CGFloat {
        let available = max(0, width)
        let searchAllowance = max(available * 0.28, available - spacing - minimumSearchWidth)
        return min(260, available * 0.40, searchAllowance)
    }
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 380
        let picker = pickerWidth(for: width)
        guard subviews.count == 2 else { return CGSize(width: width, height: 32) }
        let first = subviews[0].sizeThatFits(.init(width: picker, height: nil))
        let second = subviews[1].sizeThatFits(.init(width: max(0, width - picker - spacing), height: nil))
        return CGSize(width: width, height: max(first.height, second.height, 30))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let picker = pickerWidth(for: bounds.width)
        subviews[0].place(at: .init(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: picker, height: bounds.height))
        subviews[1].place(at: .init(x: bounds.minX + picker + spacing, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: max(0, bounds.width - picker - spacing), height: bounds.height))
    }
}

struct OrbitSectionTabs<Trailing: View>: View {
    @Environment(\.daBinWorkspaceStyle) private var style
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: OrbitWorkspaceTab?
    let selected: OrbitWorkspaceTab
    let activate: (OrbitWorkspaceTab) -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 3) {
            ForEach(OrbitWorkspaceTab.allCases) { tab in
                let active = tab == selected
                let activeInk = style == .devin ? Palette.foreground : accent
                Button { activate(tab) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label {
                            Text(tab.title)
                        } icon: {
                            Image(systemName: tab.symbol).daBinSymbolInk(active ? activeInk : Palette.muted)
                        }.fixedSize()
                        Text(tab.title).lineLimit(1)
                    }
                    .daBinFont(12, weight: active ? .semibold : .medium)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .foregroundStyle(active ? activeInk : Palette.muted)
                    .background(active && style != .devin ? accent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(alignment: .bottom) {
                        if active { Capsule().fill(style == .devin ? Palette.devTabIndicator : accent).frame(height: 2).padding(.horizontal, 4) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focused($focused, equals: tab)
                .accessibilityLabel(tab.title).accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier(tab.accessibilityID)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end]) { press in
                    let tabs = OrbitWorkspaceTab.allCases
                    guard let index = tabs.firstIndex(of: tab) else { return .ignored }
                    let target: OrbitWorkspaceTab
                    switch press.key {
                    case .home: target = .projects
                    case .end: target = .captions
                    case .leftArrow: target = tabs[(index + tabs.count - 1) % tabs.count]
                    default: target = tabs[(index + 1) % tabs.count]
                    }
                    activate(target)
                    focused = target
                    return .handled
                }
            }
            Divider().frame(height: 15).accessibilityHidden(true)
            trailing()
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
        .accessibilityElement(children: .contain).accessibilityLabel("Main views")
        .daBinTutorialAnchor(.mainViews)
    }
}

/// Dates and filters share a row whenever the filters' compact icons fit.
/// Measure that minimum before wrapping, rather than wrapping the entire
/// filter group just because its optional text labels exceed the space.
/// The group stays intact, so AI options can never become an orphan row.
struct OrbitCaptionToolbarLayout: Layout {
    var spacing: CGFloat = 3

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        guard subviews.count == 2 else {
            return subviews.map { CGRect(origin: .zero, size: $0.sizeThatFits(.init(width: width, height: nil))) }
        }
        let dates = subviews[0].sizeThatFits(.unspecified)
        let minimumFilters = subviews[1].sizeThatFits(.init(width: 0, height: nil))
        let remaining = width - dates.width - spacing
        if remaining >= minimumFilters.width {
            let filters = subviews[1].sizeThatFits(.init(width: remaining, height: nil))
            let height = max(dates.height, filters.height)
            return [CGRect(x: 0, y: (height - dates.height) / 2, width: dates.width, height: dates.height),
                    CGRect(x: dates.width + spacing, y: (height - filters.height) / 2,
                           width: filters.width, height: filters.height)]
        }
        let filters = subviews[1].sizeThatFits(.init(width: width, height: nil))
        return [CGRect(origin: .zero, size: dates),
                CGRect(x: 0, y: dates.height + spacing, width: filters.width, height: filters.height)]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil }
            ?? subviews.reduce(CGFloat(0)) { $0 + $1.sizeThatFits(.unspecified).width } + spacing
        return CGSize(width: width, height: frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in frames(width: bounds.width, subviews: subviews).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                 anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct OrbitCaptureFilters: View {
    @Binding var selection: CaptureFilter
    let aiActive: Bool
    let toggleAI: () -> Void

    var body: some View {
        // Each button retains its identity as labels yield to icons, keeping
        // every type available in one row at compact widths.
        HStack(spacing: 2) { controls }
        .accessibilityElement(children: .contain).accessibilityLabel("Capture filters")
        .daBinTutorialAnchor(.captureFilters)
    }

    @ViewBuilder private var controls: some View {
        ForEach(CaptureFilter.orbitTypes) { filter in
            chip(filter.title, symbol: filter.buddySymbol, active: filter == selection, id: "capture-filter-\(filter.rawValue)", helpID: "filter-tooltip-\(filter.rawValue)") {
                selection = filter.toggled(from: selection)
            }
        }
        if selection == .media || selection == .tasks {
            chip(selection.title, symbol: selection.buddySymbol, active: true, id: "capture-filter-\(selection.rawValue)", helpID: "filter-tooltip-\(selection.rawValue)") { selection = .all }
        }
        chip("AI", symbol: "sparkles", active: aiActive, id: "capture-filter-ai", helpID: "filter-tooltip-ai", perform: toggleAI)
    }

    private func chip(_ title: String, symbol: String, active: Bool, id: String, helpID: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            ViewThatFits(in: .horizontal) {
                Text(title).fixedSize()
                Image(systemName: symbol).frame(width: 14, height: 14)
            }
        }
        .buttonStyle(DaBinActionButtonStyle(selected: active, compact: true, toolbar: true)).accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : []).accessibilityIdentifier(id)
        .buddyHelp(title, id: helpID)
    }
}
