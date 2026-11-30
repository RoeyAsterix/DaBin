import SwiftUI

private struct DaBinTooltipsEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// A visual preference only. Accessibility labels never depend on this value.
    var daBinTooltipsEnabled: Bool {
        get { self[DaBinTooltipsEnabledKey.self] }
        set { self[DaBinTooltipsEnabledKey.self] = newValue }
    }
}

@MainActor
private struct BuddyHelpModifier: ViewModifier {
    @Environment(\.daBinTooltipsEnabled) private var enabled
    @Environment(\.isEnabled) private var controlEnabled
    @Environment(\.timelineTooltipController) private var controller
    @Environment(\.hoverTooltipActiveID) private var visibleTooltipID
    @State private var generatedID = UUID().uuidString
    @State private var hovered = false
    let title: String
    var explicitID: String?
    var isFocused: Bool

    private var id: String { explicitID ?? generatedID }
    private var descriptor: TimelineTooltipDescriptor {
        TimelineTooltipDescriptor(id: id, text: title, index: 0, itemCount: 1)
    }
    private var publishesAnchor: Bool {
        HoverTooltipAnchorPolicy.shouldPublish(id: id, visibleID: visibleTooltipID,
            enabled: enabled, controlEnabled: controlEnabled, hovered: hovered, focused: isFocused)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let controller {
            content
                .accessibilityHint(title)
                // Idle lazy rows do not contribute bounds to the board's
                // global overlay. Hover/focus publishes before the dwell
                // finishes; the visible descriptor keeps explicit QA/show
                // requests working without materializing every row's anchor.
                .anchorPreference(key: HoverTooltipAnchorKey.self, value: .bounds) {
                    publishesAnchor ? [id: $0] : [:]
                }
                .onHover { hovered = $0; update(controller) }
                .onChange(of: isFocused) { _, _ in update(controller) }
                .onChange(of: enabled) { _, _ in update(controller) }
                .onChange(of: controlEnabled) { _, _ in update(controller) }
                .onChange(of: title) { _, _ in update(controller) }
                .onDisappear { controller.end(id: id) }
                .simultaneousGesture(TapGesture().onEnded { controller.activate(id: id) })
        } else if enabled {
            content.accessibilityHint(title).help(title)
        } else {
            content.accessibilityHint(title)
        }
    }

    private func update(_ controller: TimelineTooltipController) {
        // The root and descendants receive the same preference. Synchronize
        // before beginning so re-enabling under a stationary pointer works
        // regardless of SwiftUI's parent/child change-delivery order.
        controller.setEnabled(enabled)
        if enabled && controlEnabled && (hovered || isFocused) {
            controller.begin(descriptor, immediate: isFocused && !hovered)
        } else {
            controller.end(id: id)
        }
    }
}

extension View {
    /// Applies hover help while preserving the control's own accessibility semantics.
    @MainActor
    func buddyHelp(_ title: String, id: String? = nil, isFocused: Bool = false) -> some View {
        modifier(BuddyHelpModifier(title: title, explicitID: id, isFocused: isFocused))
    }
}

/// One compact icon vocabulary for capture actions and supporting controls.
@MainActor
struct BuddyIconButton: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.timelineTooltipController) private var tooltipController
    let symbol: String
    let title: String
    var visualLabel: String? = nil
    var isActive = false
    var tooltipID: String? = nil
    let action: () -> Void
    @State private var hovered = false
    @State private var helpID = UUID().uuidString
    @FocusState private var focused: Bool

    private var effectiveTooltipID: String { tooltipID ?? helpID }

    var body: some View {
        Button {
            tooltipController?.activate(id: effectiveTooltipID)
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .renderingMode(.template)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                if let visualLabel {
                    Text(visualLabel).font(.system(size: zoom.fontSize(13), weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, visualLabel == nil ? 0 : 8)
            .padding(.vertical, visualLabel == nil ? 0 : 5)
            .frame(minWidth: 32, minHeight: 32)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(BuddyIconButtonStyle(accent: accent, isActive: isActive,
                                          hovered: hovered, focused: focused, showsText: visualLabel != nil))
        .focused($focused)
        .onHover { hovered = $0 }
        .buddyHelp(title, id: effectiveTooltipID, isFocused: focused)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityRemoveTraits(isActive ? [] : .isSelected)
    }
}

/// Keep one set of labeled actions alive while moving whole buttons onto new
/// rows. Center each row's mixed-height labels and controls without changing
/// their native hit regions or mounting duplicate responsive alternatives.
struct BuddyActionFlow: Layout {
    var spacing: CGFloat = 6
    var topAligned = false

    struct Cache {
        var idealSizes: [CGSize]
        var fittedIdealSizes: [CGSize?]
        var width: CGFloat?
        var spacing: CGFloat?
        var frames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(idealSizes: subviews.map { $0.sizeThatFits(.unspecified) },
              fittedIdealSizes: Array(repeating: nil, count: subviews.count))
    }

    private func frames(width: CGFloat, subviews: Subviews, cache: inout Cache) -> [CGRect] {
        if cache.width == width && cache.spacing == spacing { return cache.frames }
        var result: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        var rowStart = 0
        func alignRow() {
            guard !topAligned else { return }
            for index in rowStart..<result.count {
                result[index].origin.y += (rowHeight - result[index].height) / 2
            }
        }
        for index in subviews.indices {
            let ideal = cache.idealSizes[index]
            let size: CGSize
            if ideal.width <= width, let measured = cache.fittedIdealSizes[index] {
                size = measured
            } else {
                size = subviews[index].sizeThatFits(.init(width: min(width, ideal.width), height: nil))
                if ideal.width <= width { cache.fittedIdealSizes[index] = size }
            }
            if x > 0 && x + size.width > width {
                alignRow()
                rowStart = result.count
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            result.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing; rowHeight = max(rowHeight, size.height)
        }
        alignRow()
        cache.width = width
        cache.spacing = spacing
        cache.frames = result
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let intrinsic = cache.idealSizes.reduce(CGFloat(0)) { $0 + $1.width }
            + spacing * CGFloat(max(0, subviews.count - 1))
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? intrinsic
        return CGSize(width: width, height: frames(width: width, subviews: subviews, cache: &cache).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (index, frame) in frames(width: bounds.width, subviews: subviews, cache: &cache).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                 anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct BuddyIconButtonStyle: ButtonStyle {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.isEnabled) private var enabled
    let accent: Color
    let isActive: Bool
    let hovered: Bool
    let focused: Bool
    var showsText = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle((isActive ? accent : Palette.muted).opacity(enabled ? 1 : 0.38))
            .background {
                if workspaceStyle.usesRoundedSurfaces {
                    if showsText || isActive || hovered || focused || configuration.isPressed {
                        DaBinBubbleSurface(tint: accent, role: showsText ? .control : .orb,
                                          highlighted: hovered || focused || isActive, pressed: configuration.isPressed)
                            .padding(showsText ? 1 : 3)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(!enabled ? Color.clear : configuration.isPressed ? Palette.line
                                                : isActive || hovered ? Palette.soft : Color.clear)
                }
            }
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.85), lineWidth: 1.5)
                }
            }
    }
}
