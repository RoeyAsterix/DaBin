import SwiftUI

/// Daily stays a chronological, row-major feed as the window grows. A bounded
/// card width makes room for neighbours without stretching captions across the
/// display; zoom gently increases that width while native text stays sharp.
struct DailyGridLayout {
    let columnCount: Int
    let columnWidth: CGFloat
    let spacing: CGFloat
    let horizontalPadding: CGFloat

    init(width: CGFloat, zoom: WorkspaceZoomLayout, retainedColumns: Int? = nil) {
        let width = width.isFinite ? max(0, width) : 0
        horizontalPadding = min(24, max(12, zoom.value(16)))
        spacing = min(18, max(12, zoom.value(12)))
        let available = max(0, width - 2 * horizontalPadding)
        let minimum = max(280, 300 * sqrt(zoom.factor))
        columnCount = min(5, max(1, retainedColumns ?? Int((available + spacing) / (minimum + spacing))))
        columnWidth = max(0, (available - CGFloat(columnCount - 1) * spacing) / CGFloat(columnCount))
    }

    var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top), count: columnCount)
    }
}

@MainActor
struct DailyScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var state: AppState
    @State private var restingColumnCount: Int?
    @State private var cardMenus = BubbleCardMenuContinuity()

    var body: some View {
        let day = state.dailyCaptureSnapshot
        let receipts = day.allCaptures
        let cards = day.cards
        CaptionSelectionScope(state: state, captures: day.captures,
                              contextID: "daily-" + CaptureCalendar.dayString(state.selectedDay),
                              showsSelectionPrompt: workspaceStyle == .classic) {
        VStack(spacing: 0) {
            if cards.isEmpty {
                VStack(spacing: 4) {
                    Spacer(minLength: 0)
                    BoredRobotView(isActive: state.isBoardVisible && !reduceMotion).frame(width: 56, height: 68)
                    Text(state.timelineAIWorkFilter.isActive ? "No matching AI work on this day" :
                        (receipts.isEmpty ? "Catch something worth keeping" : "No \(state.captionFilter.title.lowercased()) on this day"))
                        .font(.system(size: 14, weight: .medium))
                    if state.timelineAIWorkFilter.isActive {
                        Button("Clear AI filters") { state.timelineAIWorkFilter = AIWorkFilter() }
                            .buttonStyle(DaBinActionButtonStyle(compact: true))
                            .accessibilityIdentifier("daily-clear-ai-filters")
                    } else if receipts.isEmpty {
                        Text("Drop a file here, paste from the clipboard, or write a note.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
                        Button("New note") { state.openNewNote() }
                            .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                            .accessibilityIdentifier("daily-new-note").padding(.top, 8)
                    } else {
                        Button("Show all captures") { state.filter = .all }
                            .buttonStyle(DaBinActionButtonStyle(compact: true))
                            .accessibilityIdentifier("daily-show-all-captures")
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 16).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    let layout = DailyGridLayout(width: geometry.size.width, zoom: zoom,
                        retainedColumns: zoom.isInteracting ? restingColumnCount : nil)
                    // Pack small neighbours by their actual width on a narrow board.
                    // On a wide board, a change of media type must not start a new row.
                    let compactBubbles = workspaceStyle.usesRoundedSurfaces && layout.columnCount == 1
                    let bubbleRows = compactBubbles ? BubbleDayRows(cards: cards, columns: 1) : nil
                    ScrollView {
                        Group {
                            if let bubbleRows {
                                LazyVStack(alignment: .leading, spacing: 7) {
                                    ForEach(bubbleRows.rows) { row in
                                        BuddyActionFlow(spacing: 7, topAligned: true) {
                                            ForEach(Array(row.cards.enumerated()), id: \.element.id) { offset, card in
                                                dailyCard(card, index: row.start + offset)
                                                    .modifier(BubbleFeedCardWidth(maximum: 400 * sqrt(zoom.factor)))
                                            }
                                        }
                                        .id(row.id)
                                    }
                                }.scrollTargetLayout()
                            } else {
                                LazyVGrid(columns: layout.columns, alignment: .leading,
                                          spacing: workspaceStyle.usesRoundedSurfaces ? 8 : max(0, layout.spacing - 12)) {
                                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                                        dailyCard(card, index: index)
                                            .frame(maxWidth: .infinity, alignment: .topLeading)
                                            .id(card.id)
                                    }
                                }.scrollTargetLayout()
                            }
                        }
                        .padding(.horizontal, workspaceStyle.usesRoundedSurfaces ? 14 : layout.horizontalPadding)
                        .padding(.top, workspaceStyle.usesRoundedSurfaces ? 3 : 0)
                        .padding(.bottom, 8)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("daily-grid")
                    }
                    .bubbleMenuGrid(cardMenus)
                    .scrollPosition(id: scrollAnchor(rows: bubbleRows), anchor: .top)
                    // Reflow once when a pinch settles, rather than moving
                    // cards between columns on every magnification event.
                    .onChange(of: layout.columnCount, initial: true) { _, count in
                        if !zoom.isInteracting { restingColumnCount = count }
                    }
                    .background {
                        WorkspaceScrollHistory(anchor: state.workspaceViewport,
                            contextID: "daily-" + CaptureCalendar.dayString(state.selectedDay),
                            onAnchor: { state.workspaceViewport = $0 })
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
        }
        }
    }

    private func scrollAnchor(rows: BubbleDayRows?) -> Binding<CaptureFeedCardID?> {
        guard let rows else { return $state.dailyScrollID }
        return Binding(get: { rows.anchor(for: state.dailyScrollID) }, set: { row in
            // Preserve an explicit jump to a particular item within this row.
            // A transient nil while SwiftUI materializes a destination must
            // not discard an explicit jump. Manual scrolling saves the first
            // visible capture, independent of the lazy row's oldest-member ID.
            if let row, row != rows.anchor(for: state.dailyScrollID) {
                state.dailyScrollID = rows.firstItem(inRow: row)
            }
        })
    }

    private func dailyCard(_ card: CaptureFeedCard, index: Int?) -> some View {
        feedCard(card)
            .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, alignment: .topLeading)
            .environment(\.bubbleStackIndex, index)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("daily-card-" + (card.captures.first?.id.uuidString ?? ""))
    }

    @ViewBuilder private func feedCard(_ card: CaptureFeedCard) -> some View {
        switch card {
        case .capture(let captureCard):
            if captureCard.isAIThreadDay {
                AIWorkDayCard(state: state, group: captureCard)
                    .workspaceZoomItem("capture:" + captureCard.primary.id.uuidString)
            } else if captureCard.isImportedBatch {
                GroupedCaptureCard(state: state, group: captureCard)
                    .workspaceZoomItem("capture:" + captureCard.primary.id.uuidString)
            } else {
                CaptureRow(state: state, capture: captureCard.primary, featured: false, compactCaptionLayout: true)
            }
        case .automaticHour(let group):
            HourlyCaptureCard(state: state, group: group)
                .workspaceZoomItem("capture:" + (group.captures.first?.id.uuidString ?? ""))
        }
    }

}

private struct BubbleFeedCardWidth: ViewModifier {
    let maximum: CGFloat

    func body(content: Content) -> some View {
        CaptureCardWidthLayout(fitsContent: true) {
            content.frame(maxWidth: maximum, alignment: .leading)
        }
    }
}
