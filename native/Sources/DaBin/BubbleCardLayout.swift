import SwiftUI

/// One mount for the selection button, thumbnail, reading column and action rail.
/// Under a narrow proposal the reading area gets its own row. Preview, title
/// and buttons always occupy separate rectangles, including after zoom changes.
struct BubbleCardLayout: Layout {
    var maximumWidth: CGFloat
    var zoomFactor: CGFloat = 1
    private let gap: CGFloat = 6

    struct Cache {
        var ideal: [CGSize]
        var naturalWidth: CGFloat
        var zoomFactor: CGFloat?
        var measurements: [(width: CGFloat, frames: [CGRect])] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let widths = ideal.map(\.width).filter { $0 > 0 }
        return Cache(ideal: ideal, naturalWidth: widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * gap)
    }

    private func frames(width proposedWidth: CGFloat?, views: Subviews, cache: inout Cache) -> [CGRect] {
        guard views.count == 4 else { return [] }
        let limit = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil } ?? maximumWidth
        let width = min(maximumWidth, limit, cache.naturalWidth)
        if cache.zoomFactor != zoomFactor {
            cache.measurements.removeAll(keepingCapacity: true)
            cache.zoomFactor = zoomFactor
        }
        if let measured = cache.measurements.first(where: { $0.width == width }) { return measured.frames }
        let ideal = cache.ideal
        let select = ideal[0], tools = ideal[3]
        let leading = select.width > 0 ? select.width + gap : 0
        let trailing = tools.width > 0 ? tools.width + gap : 0
        let hasPreview = ideal[1].width > 0
        let between = max(0, width - leading - trailing)
        let baseCopy = min(104, ideal[2].width)
        let basePreview = hasPreview ? min(54, ideal[1].width / zoomFactor) + gap : 0
        let baseInterior = between < baseCopy + basePreview ? width : between
        let basePreviewWidth = baseInterior < baseCopy + basePreview
            ? baseInterior : min(max(0, baseInterior - baseCopy - gap), baseInterior * 0.44)
        // Scale from the same card's unzoomed thumbnail. Reflow the reading
        // column before a larger font can squeeze a zoomed image smaller.
        let preferredPreview = min(ideal[1].width, basePreviewWidth * zoomFactor)
        let minimumCopy = min(104 * max(1, zoomFactor), ideal[2].width)
        let adjacentWidth = minimumCopy + (hasPreview ? preferredPreview + gap : 0)
        let stack = between < adjacentWidth
        let interiorWidth = stack ? width : between
        let interiorX = stack ? 0 : leading
        let interiorY = stack ? max(select.height, tools.height) + gap : 0
        let separatePreview = hasPreview && interiorWidth < adjacentWidth
        let previewWidth = min(preferredPreview, interiorWidth)
        let image = views[1].sizeThatFits(.init(width: previewWidth, height: nil))
        let offset = hasPreview && !separatePreview ? image.width + gap : 0
        let copy = views[2].sizeThatFits(.init(width: max(0, interiorWidth - offset), height: nil))
        let copyY = interiorY + (separatePreview ? image.height + gap : 0)
        let frames = [
            CGRect(origin: .zero, size: select),
            CGRect(origin: CGPoint(x: interiorX, y: interiorY), size: image),
            CGRect(origin: CGPoint(x: interiorX + offset, y: copyY), size: copy),
            CGRect(origin: CGPoint(x: max(0, width - tools.width), y: 0), size: tools)
        ]
        if cache.measurements.count == 4 { cache.measurements.removeFirst() }
        cache.measurements.append((width, frames))
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let frames = frames(width: proposal.width, views: subviews, cache: &cache)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, views: subviews, cache: &cache)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Only layout metrics change during a pinch. Keep the existing action buttons,
/// focus bindings and previews when the card receives a new zoom proposal.
private struct ZoomedBubbleCardLayout<Content: View>: View {
    @Environment(\.workspaceZoom) private var zoom
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        BubbleCardLayout(maximumWidth: 380 * sqrt(zoom.factor), zoomFactor: zoom.factor) { content }
    }
}

/// The classic header and the Bubble face share the real title, drag source,
/// shelf pin and More actions. Empty preview/selection slots consume no space.
@MainActor struct BubbleCardFace<Selection: View, Actions: View, Media: View, Details: View>: View {
    let header: CaptureCardHeader<Selection, Actions>
    @ViewBuilder let media: () -> Media
    @ViewBuilder let details: () -> Details

    var body: some View {
        ZoomedBubbleCardLayout {
            VStack(spacing: 0) { header.selection() }.fixedSize()
            VStack(spacing: 0) { media() }
            VStack(alignment: .leading, spacing: 4) {
                header.identityLabel
                details()
            }
            VStack(spacing: 0) {
                header.actions()
                header.shelfPin
            }.fixedSize()
        }
    }
}

/// Keep SwiftUI's lazy scrolling while packing a bounded number of neighbours
/// by their measured widths. Media and collection cards start a fresh run in
/// compact windows. Feed identity and order always come from the archive.
struct BubbleDayRows {
    struct Row: Identifiable {
        let id: CaptureFeedCardID
        let start: Int
        let cards: ArraySlice<CaptureFeedCard>
    }

    let rows: [Row]
    private let rowIndex: [CaptureFeedCardID: Int]

    @MainActor init(cards: [CaptureFeedCard], columns: Int) {
        let runs = BubbleCardPacking.ranges(count: cards.count, columns: columns) {
            Self.canShareCompactRow(cards[$0])
        }
        rows = runs.map { run in
            Row(id: cards[run.upperBound - 1].id, start: run.lowerBound, cards: cards[run])
        }
        var indexes: [CaptureFeedCardID: Int] = [:]
        indexes.reserveCapacity(cards.count)
        for (index, row) in rows.enumerated() {
            for item in row.cards { indexes[item.id] = index }
        }
        rowIndex = indexes
    }

    func anchor(for id: CaptureFeedCardID?) -> CaptureFeedCardID? {
        id.flatMap { rowIndex[$0] }.map { rows[$0].id }
    }

    func firstItem(inRow id: CaptureFeedCardID) -> CaptureFeedCardID? {
        rowIndex[id].flatMap { rows[$0].cards.first?.id }
    }

    @MainActor private static func canShareCompactRow(_ card: CaptureFeedCard) -> Bool {
        guard case let .capture(group) = card, !group.isImportedBatch, !group.isAIThreadDay else { return false }
        let item = group.primary
        return !item.isTask && (item.kind == .text || item.kind == .link)
    }
}

/// Build stable lazy groups backward from the oldest item. Within each group
/// the native layout measures real widths and wraps cards that will not fit.
enum BubbleCardPacking {
    static func ranges(count: Int, columns: Int, compactAt: (Int) -> Bool) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var end = count
        while end > 0 {
            let oldest = end - 1
            let compact = compactAt(oldest)
            let limit = min(5, max(1, columns)) * (compact ? 2 : 1)
            var start = oldest
            while start > 0, end - start < limit, compactAt(start - 1) == compact { start -= 1 }
            runs.append(start..<end)
            end = start
        }
        return runs.reversed()
    }
}
