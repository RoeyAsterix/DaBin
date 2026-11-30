import SwiftUI

extension CaptureFilter {
    /// `.all` remains the persisted, unfiltered state; it needs no separate chip.
    static let selectableTypes: [CaptureFilter] = [.text, .links, .files, .media, .tasks]
    static let orbitTypes: [CaptureFilter] = [.all, .files, .pdfs, .images, .text, .links, .voice]

    func toggled(from current: CaptureFilter) -> CaptureFilter {
        current == self ? .all : self
    }

    var buddySymbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .text: return "text.alignleft"
        case .links: return "link"
        case .files: return "doc.text"
        case .media: return "photo.on.rectangle.angled"
        case .tasks: return "checkmark.circle"
        case .pdfs: return "doc.richtext"
        case .images: return "photo"
        case .voice: return "waveform"
        }
    }
}

@MainActor
struct CaptureFilterStrip: View {
    @Binding var selection: CaptureFilter
    var spacing: CGFloat = 10
    var showsTasks = true
    var body: some View {
        HStack(spacing: spacing) {
            ForEach(CaptureFilter.selectableTypes.filter { showsTasks || $0 != .tasks }) { filter in
                filterButton(filter)
                    .accessibilityActions {
                        if selection == filter {
                            Button("Clear type filter") { selection = .all }
                        }
                    }
            }
            if selection != .all {
                BuddyIconButton(symbol: "xmark.circle", title: "Clear type filter",
                    tooltipID: "filter-tooltip-clear") { selection = .all }
                    .accessibilityIdentifier("capture-filter-clear")
            }
        }.fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .contain).accessibilityLabel("Capture filters")
            .daBinTutorialAnchor(.captureFilters)
    }

    private func filterButton(_ filter: CaptureFilter) -> some View {
        BuddyIconButton(symbol: filter.buddySymbol,
            title: filter.title,
            isActive: selection == filter, tooltipID: "filter-tooltip-\(filter.rawValue)") {
                selection = filter.toggled(from: selection)
            }
            .accessibilityIdentifier("capture-filter-\(filter.rawValue)")
            .accessibilityAddTraits(selection == filter ? .isSelected : [])
            .accessibilityValue(selection == filter ? "Selected" : "")
    }
}
