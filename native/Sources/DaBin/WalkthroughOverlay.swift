import SwiftUI

@MainActor
struct DaBinTutorialOverlay: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var tutorial: DaBinTutorialController
    let state: AppState
    let anchors: [DaBinTutorialTarget: [Anchor<CGRect>]]
    let reduceMotion: Bool
    @Environment(\.daBinAccent) private var accent
    @State private var replayNumber = 0
    @State private var bubbleHeight: CGFloat = 206

    private var step: DaBinTutorialStep { tutorial.step }
    private var beat: WalkthroughBeat { tutorial.displayBeat }

    private struct Playback: Equatable {
        let step: DaBinTutorialStep
        let replayNumber: Int
        let reduceMotion: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            let origin = resolvedFocus(currentTargets, in: geometry)
            let destination = resolvedFocus([.demonstrationDestination], in: geometry)
            let focus = beat == .result ? destination ?? origin : origin
            let layout = DaBinTutorialStageLayout(container: geometry.size, focus: focus, cardHeight: bubbleHeight)
            let speaker = layout.robotCenter(in: geometry.size)
            let beside = focus.map { layout.demonstrationCenter(for: $0, in: geometry.size) } ?? speaker
            let position = beat == .before ? speaker : beside
            ZStack {
                Color.clear.contentShape(Rectangle()).onTapGesture { }.accessibilityHidden(true)
                DaBinTutorialScrim(focus: focus)
                    .fill(Color.black.opacity(0.36), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false).accessibilityHidden(true)
                if let focus {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(accent, lineWidth: 2)
                        .frame(width: focus.width, height: focus.height)
                        .position(x: focus.midX, y: focus.midY)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                WalkthroughRobotView(cue: .init(step: step, beat: beat, replay: replayNumber),
                                     reducedMotion: reduceMotion, facingLeft: (focus?.midX ?? position.x) < position.x)
                    .frame(width: layout.robotSize.width, height: layout.robotSize.height)
                    .position(position)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.48), value: position)
                    .allowsHitTesting(false).accessibilityHidden(true)
                walkthroughBubble(layout: layout, compact: geometry.size.height < 540)
                    .onGeometryChange(for: CGFloat.self) { bubble in
                        bubble.size.height
                    } action: { height in
                        if height > 0, abs(height - bubbleHeight) > 0.5 { bubbleHeight = height }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: layout.cardAlignment)
                    .padding(layout.margin)
                    .zIndex(1)
            }
            .task(id: Playback(step: step, replayNumber: replayNumber, reduceMotion: reduceMotion)) {
                // Chapter changes and replays cancel the old sequence, including rapid Back/Next.
                let chapter = step
                if reduceMotion {
                    tutorial.show(.result, for: chapter)
                    return
                }
                tutorial.show(.before, for: chapter)
                do {
                    try await Task.sleep(for: .milliseconds(650))
                    tutorial.show(.action, for: chapter)
                    try await Task.sleep(for: .milliseconds(1350))
                    tutorial.show(.result, for: chapter)
                } catch { /* The previous chapter has been closed, replaced or replayed. */ }
            }
        }
        // The tour sits above the board's normal tooltip layer. Resolve its
        // help here so it remains visible above the scrim and obeys Settings.
        .hoverTooltips()
    }

    private var currentTargets: [DaBinTutorialTarget] {
        if step == .appearance {
            if beat == .before { return [.settingsButton] + step.targetCandidates }
            if beat == .action { return [.expandWindow] + step.targetCandidates }
        }
        guard beat == .action else { return step.targetCandidates }
        switch step {
        case .week: return [.captureFilters] + step.targetCandidates
        case .automation: return [.automaticCapture] + step.targetCandidates
        default: return step.targetCandidates
        }
    }

    private func resolvedFocus(_ candidates: [DaBinTutorialTarget], in geometry: GeometryProxy) -> CGRect? {
        let visible = CGRect(origin: .zero, size: geometry.size).insetBy(dx: 6, dy: 6)
        for target in candidates {
            for anchor in anchors[target] ?? [] {
                let raw = geometry[anchor]
                guard !raw.isNull, !raw.isInfinite, raw.width.isFinite, raw.height.isFinite else { continue }
                let clipped = raw.intersection(visible)
                guard clipped.width > 2, clipped.height > 2 else { continue }
                return clipped.insetBy(dx: -3, dy: -3).intersection(visible)
            }
        }
        return nil
    }

    private func replay() {
        if reduceMotion {
            switch beat {
            case .result:
                tutorial.show(.before, for: step)
                tutorial.speakCurrentStep()
            case .before: tutorial.show(.action, for: step)
            case .action: tutorial.show(.result, for: step)
            }
        } else {
            tutorial.show(.before, for: step)
            replayNumber += 1
            tutorial.speakCurrentStep()
        }
    }

    private func walkthroughBubble(layout: DaBinTutorialStageLayout, compact: Bool) -> some View {
        let demo = WalkthroughScene(step: step, beat: beat, reduceMotion: reduceMotion)
        let replayLabel = reduceMotion && beat != .result ? "Next example step" : "Replay example"
        return VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(spacing: 8) {
                Text(step.isFirstJob ? "One job · Fictional example" : "Explore DaBin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                Text("\(tutorial.chapterIndex + 1) / \(tutorial.stepCount)")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Palette.muted)
                    .accessibilityLabel("Step \(tutorial.chapterIndex + 1) of \(tutorial.stepCount)")
                Spacer(minLength: 4)
                Button(action: replay) {
                    Image(systemName: reduceMotion && beat != .result ? "forward.frame" : "arrow.counterclockwise")
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buddyHelp(replayLabel, id: "tutorial-replay-tooltip").accessibilityLabel(replayLabel)
                .accessibilityIdentifier("tutorial-replay")
                Button(action: tutorial.toggleNarration) {
                    Image(systemName: tutorial.narrationEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buddyHelp(tutorial.narrationEnabled ? "Turn off spoken explanations" : "Hear DaBin explain this step",
                           id: "tutorial-narration-tooltip")
                .accessibilityLabel("Spoken explanations")
                .accessibilityValue(tutorial.narrationEnabled ? "On" : "Off")
                .accessibilityIdentifier("tutorial-narration")
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text(tutorial.message)
                    .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            if compact {
                // The same example is visible in the spotlight; retain its complete VoiceOver description.
                HStack(spacing: 6) {
                    demo.recordingIndicator
                    Text(demo.accessibilityDescription)
                        .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(2)
                }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel("Walkthrough example")
                    .accessibilityValue(demo.accessibilityDescription)
                    .accessibilityIdentifier("tutorial-demo")
            } else {
                demo.id(step)
            }
            Divider()
            if tutorial.completesFirstJob {
                Button("Explore all features") { tutorial.exploreFeatures(in: state) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("tutorial-explore-features")
            }
            HStack(spacing: 8) {
                Button("Exit") { tutorial.finish(in: state) }
                    .buttonStyle(.plain).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("tutorial-exit")
                Spacer(minLength: 4)
                Button("Back") { tutorial.goBack(in: state) }
                    .disabled(!tutorial.canGoBack)
                    .accessibilityIdentifier("tutorial-back")
                Button(tutorial.isLastStep ? "Finish" : "Next") { tutorial.advance(in: state) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("tutorial-next")
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: layout.cardWidth, alignment: .leading)
        .background {
            if workspaceStyle.usesRoundedSurfaces {
                DaBinBubbleSurface(tint: accent, role: .card)
            } else {
                RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Palette.surface)
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Palette.line))
            }
        }
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("DaBin tutorial")
        .accessibilityHint("Use Next and Back to explore the examples. Press Escape to exit.")
        .accessibilityIdentifier("dabin-tutorial-overlay")
    }
}

private struct DaBinTutorialScrim: Shape {
    let focus: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if let focus { path.addRoundedRect(in: focus, cornerSize: CGSize(width: 9, height: 9)) }
        return path
    }
}

struct DaBinTutorialStageLayout {
    let margin: CGFloat
    let gap: CGFloat
    let robotSize: CGSize
    let cardWidth: CGFloat
    let panelAtBottom: Bool
    let clusterAtLeading: Bool
    private let card: CGRect

    var cardAlignment: Alignment {
        if panelAtBottom { return clusterAtLeading ? .bottomLeading : .bottomTrailing }
        return clusterAtLeading ? .topLeading : .topTrailing
    }

    init(container: CGSize, focus: CGRect?, cardHeight: CGFloat = 206) {
        let compact = container.width < 560 || container.height < 540
        let margin: CGFloat = compact ? 9 : 16
        let gap: CGFloat = compact ? 4 : 8
        let size: CGFloat = compact ? 65 : 76
        robotSize = CGSize(width: size, height: size)
        self.margin = margin
        self.gap = gap
        cardWidth = max(1, min(compact ? 322 : 354, container.width - 2 * margin - gap - size))

        // Top/bottom alone puts the instructions over tall controls. Compare the four actual
        // card rectangles against the visible target, then choose the opposite side in a tie.
        let right = container.width - margin - cardWidth
        let bottom = max(margin, container.height - margin - cardHeight)
        let focusPoint = focus.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        let farX = focusPoint.x > container.width / 2 ? margin : right
        let farY = focusPoint.y < container.height / 2 ? bottom : margin
        let points = [CGPoint(x: farX, y: farY),
                      CGPoint(x: farX == margin ? right : margin, y: farY),
                      CGPoint(x: farX, y: farY == margin ? bottom : margin),
                      CGPoint(x: farX == margin ? right : margin, y: farY == margin ? bottom : margin)]
        let width = cardWidth
        let cards = points.map { CGRect(origin: $0, size: CGSize(width: width, height: cardHeight)) }
        let chosen = cards.min { Self.overlap($0, focus) < Self.overlap($1, focus) } ?? .zero
        card = chosen
        clusterAtLeading = chosen.minX == margin
        panelAtBottom = chosen.minY == bottom
    }

    func robotCenter(in container: CGSize) -> CGPoint {
        let half = robotSize.width / 2
        return CGPoint(x: clusterAtLeading ? card.maxX + gap + half : card.minX - gap - half,
                       y: card.minY + min(half + 2, card.height / 2))
    }

    func demonstrationCenter(for focus: CGRect, in container: CGSize) -> CGPoint {
        let area = CGRect(origin: .zero, size: container).insetBy(dx: margin, dy: margin)
        let half = robotSize.width / 2
        // Stand beside the target first, so the pointing hand faces the control. Near the
        // window edge, try the opposite side, then above/below, before accepting any overlap.
        let right = CGPoint(x: focus.maxX + half + 2, y: focus.midY)
        let left = CGPoint(x: focus.minX - half - 2, y: focus.midY)
        let above = CGPoint(x: focus.midX, y: focus.minY - half - 2)
        let below = CGPoint(x: focus.midX, y: focus.maxY + half + 2)
        let positions = focus.midX < area.midX ? [right, left, below, above] : [left, right, below, above]
        let candidates = positions.map { point in
            CGPoint(x: min(max(point.x, area.minX + half), area.maxX - half),
                    y: min(max(point.y, area.minY + half), area.maxY - half))
        }
        let home = robotCenter(in: container)
        // A short window can leave all four adjacent poses underneath the card. The
        // reserved strip beside it also supplies a clear view of the highlighted target.
        let safeStrip = [home, CGPoint(x: home.x, y: area.midY),
                         CGPoint(x: home.x, y: area.maxY - half), CGPoint(x: home.x, y: area.minY + half)]
        func frame(at point: CGPoint) -> CGRect {
            CGRect(x: point.x - half, y: point.y - half, width: robotSize.width, height: robotSize.height)
        }
        let clearOfCoach = (candidates + safeStrip).filter {
            Self.overlap(frame(at: $0), card.insetBy(dx: -gap, dy: -gap)) < 0.01
        }
        return clearOfCoach.min { Self.overlap(frame(at: $0), focus) < Self.overlap(frame(at: $1), focus) } ?? home
    }

    private static func overlap(_ a: CGRect, _ b: CGRect?) -> CGFloat {
        guard let b else { return 0 }
        let intersection = a.intersection(b)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}
