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
    static func pickerWidth(for width: CGFloat) -> CGFloat {
        min(260, max(0, width * 0.40))
    }
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 380
        let picker = Self.pickerWidth(for: width)
        guard subviews.count == 2 else { return CGSize(width: width, height: 32) }
        let first = subviews[0].sizeThatFits(.init(width: picker, height: nil))
        let second = subviews[1].sizeThatFits(.init(width: max(0, width - picker - spacing), height: nil))
        return CGSize(width: width, height: max(first.height, second.height, 30))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let picker = Self.pickerWidth(for: bounds.width)
        subviews[0].place(at: .init(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: picker, height: bounds.height))
        subviews[1].place(at: .init(x: bounds.minX + picker + spacing, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: max(0, bounds.width - picker - spacing), height: bounds.height))
    }
}

struct OrbitSectionTabs<Trailing: View>: View {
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
                Button { activate(tab) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label(tab.title, systemImage: tab.symbol).fixedSize()
                        Text(tab.title).lineLimit(1)
                    }
                    .daBinFont(12, weight: active ? .semibold : .medium)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .foregroundStyle(active ? accent : Palette.muted)
                    .background(active ? accent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(alignment: .bottom) {
                        if active { Capsule().fill(accent).frame(height: 2).padding(.horizontal, 4) }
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

struct OrbitCaptureFilters: View {
    @Environment(\.daBinAccent) private var accent
    @Binding var selection: CaptureFilter
    let aiActive: Bool
    let toggleAI: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { controls }.fixedSize(horizontal: true, vertical: false)
            // The entire list remains reachable with keyboard and horizontal scrolling
            // at increased text sizes. The leading file filters stay in place.
            ScrollView(.horizontal) { HStack(spacing: 2) { controls } }
                .scrollIndicators(.automatic)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Capture filters")
        .daBinTutorialAnchor(.captureFilters)
    }

    @ViewBuilder private var controls: some View {
        ForEach(CaptureFilter.orbitTypes) { filter in
            chip(filter.title, active: filter == selection, id: "capture-filter-\(filter.rawValue)", helpID: "filter-tooltip-\(filter.rawValue)") {
                selection = filter.toggled(from: selection)
            }
        }
        if selection == .media || selection == .tasks {
            chip(selection.title, active: true, id: "capture-filter-\(selection.rawValue)", helpID: "filter-tooltip-\(selection.rawValue)") { selection = .all }
        }
        chip("AI", active: aiActive, id: "capture-filter-ai", helpID: "filter-tooltip-ai", perform: toggleAI)
    }

    private func chip(_ title: String, active: Bool, id: String, helpID: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).daBinFont(11, weight: active ? .bold : .medium).fixedSize()
                .padding(.horizontal, 6).frame(minHeight: 25)
                .foregroundStyle(active ? accent : Palette.muted)
                .background(active ? accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : []).accessibilityIdentifier(id)
        .buddyHelp(title, id: helpID)
    }
}
