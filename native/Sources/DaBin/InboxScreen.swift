import SwiftUI

@MainActor
struct InboxScreen: View {
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    @State private var cardMenus = BubbleCardMenuContinuity()
    var example: WalkthroughExample? = nil
    var tourStep: DaBinTutorialStep? = nil
    var tourBeat: WalkthroughBeat = .before
    @Environment(\.daBinAccent) private var accent
    var body: some View {
        if let example {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if tourStep == .capture {
                        Label("Drop on the island or corner", systemImage: "tray.and.arrow.down")
                            .frame(maxWidth: .infinity).padding(10)
                            .background(accent.opacity(tourBeat == .action ? 0.15 : 0.05), in: RoundedRectangle(cornerRadius: 9))
                            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(accent, style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
                            .daBinTutorialAnchor(.sampleDropZone)
                    }
                    let receipts = tourStep == .capture ? Array(example.captures.reversed()) : [example.proof]
                    ForEach(receipts.filter { !$0.isTask }) { capture in
                        WalkthroughReceiptRow(capture: capture) {
                            if tourStep == .captureActions {
                                CaptureControls(state: state, capture: capture, includesRemoval: true)
                                    .disabled(true).daBinTutorialAnchor(.captureActions)
                            }
                        }
                        .accessibilityIdentifier("walkthrough-inbox-" + capture.id.uuidString)
                        .daBinTutorialAnchor(.sampleDragSource, when: tourStep == .dragOut)
                        .daBinTutorialAnchor(.demonstrationDestination, when: tourStep != .dragOut && capture.id == example.proof.id)
                    }
                    if tourStep == .captureActions && example.proof.isTask {
                        Label("Find the proof in Tasks", systemImage: "checkmark.circle")
                            .font(.callout).foregroundStyle(accent)
                    }
                    if tourStep == .dragOut {
                        HStack {
                            Label("Mail draft", systemImage: "envelope")
                            Spacer()
                            if tourBeat == .result {
                                Label(example.proof.originalFilename ?? example.proof.title, systemImage: "paperclip")
                                    .foregroundStyle(accent)
                            }
                        }
                        .font(.callout).padding(10)
                        .background(Palette.soft, in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("walkthrough-mail-draft")
                        .daBinTutorialAnchor(.demonstrationDestination)
                    }
                }.padding(.horizontal, 14).frame(maxWidth: 860).frame(maxWidth: .infinity)
            }.padding(.top, 12).daBinTutorialAnchor(.captureFeed)
        } else {
            inbox
        }
    }

    private var inbox: some View {
        let visibleCaptures = state.inboxCaptions
        return CaptionSelectionScope(state: state, captures: visibleCaptures, contextID: "inbox",
                              showsSelectionPrompt: workspaceStyle == .classic) {
            Group {
                if visibleCaptures.isEmpty {
                    GeometryReader { viewport in
                        ScrollView {
                            EmptyMessage(symbol: "tray", title: state.captionFilter == .all && !state.timelineAIWorkFilter.isActive ? "Room for your next idea" : "No matching items",
                                         message: state.timelineAIWorkFilter.isActive ? "Change the AI filters to see other captures." : "Drop text, links or files here. Use + to create a task, or browse your captions by Day and Week.")
                                .frame(minHeight: viewport.size.height)
                        }
                    }
                } else {
                    GeometryReader { viewport in
                        // The zoom gesture retains its starting logical width, so
                        // changing columns cannot displace a card during a pinch.
                        let columnCount = visibleCaptures.count > 1 && zoom.logicalWidth(viewport.size.width) >= 800 ? 2 : 1
                        let gap = zoom.value(8)
                        // Derive the track from the window, outside the scroller.
                        // The side insets accommodate a legacy scrollbar without
                        // narrowing the artwork and changing whether it needs to scroll.
                        let trackWidth = min(viewport.size.width, zoom.value(columnCount == 2 ? 1120 : 860))
                        let columnWidth = max(1, (trackWidth - 36 - CGFloat(columnCount - 1) * gap) / CGFloat(columnCount))
                        let columns = Array(repeating: GridItem(.fixed(columnWidth), spacing: gap, alignment: .topLeading), count: columnCount)
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVGrid(columns: columns, spacing: gap) {
                                    ForEach(Array(visibleCaptures.enumerated()), id: \.element.id) { index, item in
                                        CaptureRow(state: state, capture: item, featured: false, compactCaptionLayout: true)
                                            .environment(\.bubbleStackIndex, index)
                                            .id("capture:" + item.id.uuidString)
                                    }
                                }
                                .padding(.bottom, 14).frame(maxWidth: .infinity)
                            }
                            .bubbleMenuGrid(cardMenus)
                            .background {
                                WorkspaceScrollHistory(anchor: state.workspaceViewport, contextID: "inbox",
                                    onAnchor: { state.workspaceViewport = $0 }).allowsHitTesting(false).accessibilityHidden(true)
                            }
                            .onAppear { if let anchor = state.workspaceViewport { proxy.scrollTo(anchor.itemID, anchor: .top) } }
                            .onChange(of: state.navigationRestorationRevision) { _, _ in
                                if let anchor = state.workspaceViewport { proxy.scrollTo(anchor.itemID, anchor: .top) }
                            }
                        }
                    }
                }
            }.padding(.top, 12).daBinTutorialAnchor(.captureFeed)
        }
    }
}

/// Compact, read-only presentation of the tour's receipts. No file URL, drag
/// provider or archive action is needed to illustrate the sample print.
@MainActor
struct WalkthroughReceiptRow<Accessory: View>: View {
    let capture: Capture
    var excerpt: String? = nil
    var selected = false
    var highlightProject = false
    @ViewBuilder var accessory: Accessory

    var body: some View {
        let category = capture.isTask ? "Task" : capture.voiceMetadata != nil ? "Voice caption" : captureTypeLabel(capture.kind)
        VStack(alignment: .leading, spacing: 6) {
            CaptureCardHeader(state: nil, capture: capture) {
                CaptionSelectionMark(selected: selected)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(selected ? "Selected: \(capture.title)" : "Not selected: \(capture.title)")
                    .accessibilityIdentifier("walkthrough-select-" + capture.id.uuidString)
            } actions: {
                Image(systemName: "ellipsis").foregroundStyle(Palette.muted).accessibilityHidden(true)
            }
            if capture.kind == .image {
                if capture.captureOrigin == .automaticScreenshot {
                    HStack(spacing: 4) {
                        ForEach([Color.indigo, .blue, .teal], id: \.self) { swatch in
                            RoundedRectangle(cornerRadius: 4).fill(swatch)
                        }
                    }.frame(height: 48).accessibilityHidden(true)
                } else {
                    WalkthroughProofThumbnail().frame(maxWidth: .infinity).frame(height: 74)
                }
            }
            if let excerpt = excerpt ?? capture.originalText ?? capture.voiceMetadata?.searchableText, !excerpt.isEmpty {
                Text(excerpt).font(.caption).foregroundStyle(Palette.foreground).lineLimit(3)
            }
            ProjectReceiptLayout {
                ProjectChipLabel(name: capture.projectName, colorHex: WorkspaceStore.defaultProjectColorHex)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("walkthrough-project-" + capture.id.uuidString)
                    .daBinTutorialAnchor(.sampleProjectChip, when: highlightProject)
                CaptureReceiptView(capture: capture, category: category, showsCategory: false)
            }
            BuddyActionFlow(spacing: 6) {
                CaptureReceiptCategory(capture: capture, category: category)
                accessory
            }
        }.padding(10)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line) }
            .allowsHitTesting(false)
            .accessibilityElement(children: .contain)
    }
}
