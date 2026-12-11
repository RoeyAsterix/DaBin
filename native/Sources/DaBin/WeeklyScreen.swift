import SwiftUI

private extension CaptureFilter {
    /// Keep acronyms readable when the filter is part of an empty-state sentence.
    var emptyStateName: String { self == .pdfs ? "PDFs" : title.lowercased() }
}

/// Fit the requested dates without making card controls narrower than 132pt.
struct WeeklyBoardLayout {
    let horizontalPadding: CGFloat
    let gap: CGFloat
    let columnWidth: CGFloat
    let contentWidth: CGFloat

    init(viewportWidth: CGFloat, dayCount: Int) {
        let width = viewportWidth.isFinite ? max(0, viewportWidth) : 0
        let count = max(1, dayCount)
        horizontalPadding = width < 1200 ? 8 : 16
        gap = width < 1200 ? 6 : 8
        // Manual Restore/resize can make the board much narrower than full
        // view. Keep its controls usable with a horizontal overflow fallback;
        // normal full view (976pt+) fits all seven columns without scrolling.
        columnWidth = min(680, max(132, (width - horizontalPadding * 2 - gap * CGFloat(count - 1)) / CGFloat(count)))
        contentWidth = max(width, columnWidth * CGFloat(count) + gap * CGFloat(count - 1) + horizontalPadding * 2)
    }
}

@MainActor
struct WeeklyScreen: View {
    @ObservedObject var state: AppState
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var selection = CaptionSelection()
    @State private var columnsSettled = false
    @State private var cardMenus = BubbleCardMenuContinuity()

    var body: some View {
        let snapshot = state.weeklyCaptureSnapshot
        let isBubble = workspaceStyle.usesRoundedSurfaces
        let days = isBubble ? snapshot.days : snapshot.visibleDays
        GeometryReader { geometry in
            let layout = WeeklyBoardLayout(viewportWidth: geometry.size.width, dayCount: days.count)
            let compact = isBubble && layout.contentWidth > geometry.size.width + 0.5
            let day = compact ? days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: state.selectedDay) }) ?? days.last : nil
            CaptionSelectionScope(state: state, captures: day?.captures ?? snapshot.visibleCaptures,
                                  contextID: "weekly-" + snapshot.days.map(\.id).joined(separator: ","),
                                  showsSelectionPrompt: workspaceStyle == .classic, selection: selection,
                                  retainedCaptures: day == nil ? nil : snapshot.visibleCaptures) {
                if let day {
                    compactWeek(days: days, selected: day, width: geometry.size.width)
                } else {
                    VStack(spacing: 0) {
                        if days.isEmpty {
                            EmptyMessage(symbol: "calendar",
                                title: state.timelineAIWorkFilter.isActive ? "No matching AI work in these days" :
                                    (state.filter == .all ? "No captures in these days" : "No \(state.filter.emptyStateName) in these days"),
                                message: "Try another filter or choose other dates.")
                                .accessibilityIdentifier("weekly-empty-state")
                        } else {
                            GeometryReader { board in columns(days, layout: layout, height: board.size.height) }
                        }
                        if !isBubble {
                            HStack {
                                Text("\(days.count) of \(state.weeklyDays.count) days shown")
                                Spacer(minLength: 8)
                                Text(days.isEmpty ? "Choose dates in the calendar" : "Select a day to open Daily")
                            }.font(.system(size: 11)).foregroundStyle(Palette.muted)
                                .padding(.horizontal, 17).padding(.vertical, 9)
                                .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                        }
                    }
                }
            }
            .onChange(of: day?.id) { old, new in
                // Switching tabs is a new day selection. A width change keeps
                // the user's checks so returning to the week restores them.
                if old != nil && new != nil { selection.clear() }
            }
        }
        .bubbleMenuGrid(cardMenus)
    }

    private func compactWeek(days: [WeeklyCaptureSnapshot.Day], selected: WeeklyCaptureSnapshot.Day, width: CGFloat) -> some View {
        VStack(spacing: 4) {
            WeeklyDayStrip(days: days, selection: selected.id, select: state.selectWeeklyActionDay)
            WeeklyDayColumn(state: state, snapshot: selected, columnWidth: max(0, width - 16), showsDailyAction: true)
                .id(selected.id)
        }
        .padding(8)
    }

    private func columns(_ days: [WeeklyCaptureSnapshot.Day], layout: WeeklyBoardLayout, height: CGFloat) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: layout.gap) {
                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    WeeklyDayColumn(state: state, snapshot: day, columnWidth: layout.columnWidth)
                        .frame(width: layout.columnWidth, height: max(0, height - 16))
                        .opacity(columnsSettled || reduceMotion ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18)
                            .delay(Double(state.weeklyExpansionDirection == .left ? days.count - 1 - index : index) * 0.02), value: columnsSettled)
                }
            }
            .padding(.horizontal, layout.horizontalPadding).padding(.vertical, 8)
            .frame(width: layout.contentWidth, alignment: .center)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("weekly-columns")
            .onAppear { columnsSettled = true }
        }.scrollIndicators(.automatic)
    }
}

/// On compact boards the seven dates stay in view while one day gets enough room for its cards.
struct WeeklyDayStrip: View {
    @Environment(\.daBinAccent) private var accent
    let days: [WeeklyCaptureSnapshot.Day]
    let selection: String
    let select: (Date) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(days) { day in
                let selected = day.id == selection
                Button { select(day.date) } label: {
                    VStack(spacing: 2) {
                        Text(day.date, format: .dateTime.weekday(.abbreviated))
                            .font(.system(size: 10, weight: .medium)).lineLimit(1)
                        Text(day.date, format: .dateTime.day())
                            .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                        Circle().fill(day.captures.isEmpty ? Color.clear : accent).frame(width: 4, height: 4)
                    }
                    .foregroundStyle(selected ? accent : Palette.foreground)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background {
                        if selected { DaBinBubbleSurface(tint: accent, role: .control, highlighted: true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(day.date.formatted(date: .complete, time: .omitted)), \(day.captures.count) captures")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("weekly-tab-" + day.id)
            }
        }
    }
}

@MainActor
private struct WeeklyDayColumn: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    let snapshot: WeeklyCaptureSnapshot.Day
    let columnWidth: CGFloat
    var showsDailyAction = false

    private var day: Date { snapshot.date }
    private var captures: [Capture] { snapshot.captures }
    private var cards: [CaptureFeedCard] { snapshot.cards }
    private var isToday: Bool { Calendar.current.isDateInToday(day) }
    private var isSelected: Bool { Calendar.current.isDate(day, inSameDayAs: state.selectedDay) }

    var body: some View {
        VStack(spacing: 0) {
            Button { state.selectWeeklyDay(day) } label: {
                HStack(alignment: .center, spacing: 7) {
                    if showsDailyAction {
                        Text(day, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(day, format: .dateTime.weekday(.abbreviated))
                                .font(.system(size: 11, weight: .semibold)).textCase(.uppercase)
                                .foregroundStyle(isToday ? accent : Palette.muted)
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(day, format: .dateTime.day()).font(.system(size: 23, weight: .medium, design: .rounded))
                                Text(day, format: .dateTime.month(.abbreviated)).font(.system(size: 11))
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if isToday {
                        Circle().fill(accent).frame(width: 5, height: 5).accessibilityHidden(true)
                    }
                    Text("\(captures.count)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Palette.muted).padding(.horizontal, 7).padding(.vertical, 4)
                        .background {
                            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .control) }
                            else { Capsule().fill(Palette.background.opacity(0.8)) }
                        }
                    if showsDailyAction {
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.muted).accessibilityHidden(true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).buddyHelp("Open \(day.formatted(date: .complete, time: .omitted))")
                .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted)), \(captures.count) captures, open Daily")
                .accessibilityIdentifier("weekly-day-" + CaptureCalendar.dayString(day))
            Rectangle().fill(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.line).frame(height: 0.5)
            if captures.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: state.filter == .tasks ? "checkmark" : "tray")
                        .font(.system(size: 18, weight: .light)).foregroundStyle(accent.opacity(0.55))
                        .accessibilityHidden(true)
                    Text(state.timelineAIWorkFilter.isActive ? "No matching AI work" :
                        (state.filter == .all ? "No captures" : "No \(state.filter.emptyStateName)"))
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            switch card {
                            case .capture(let captureCard):
                                if captureCard.isAIThreadDay {
                                    AIWorkDayCard(state: state, group: captureCard, compact: true,
                                                  narrowColumn: columnWidth - 12 < 195)
                                        .workspaceZoomItem("capture:" + captureCard.primary.id.uuidString)
                                        .environment(\.bubbleStackIndex, index)
                                        .id("capture:" + captureCard.primary.id.uuidString)
                                } else if captureCard.isImportedBatch {
                                    WeeklyCollectionCard(state: state, captures: captureCard.captures,
                                        title: "\(captureCard.captures.count) captures", subtitle: captureClock(captureCard.primary),
                                        isExpanded: !captureCard.isMinimized, isBatch: true, day: day,
                                        cardWidth: columnWidth - 12,
                                        toggle: { state.toggleMinimized(captureCard.captures) })
                                        .workspaceZoomItem("capture:" + captureCard.primary.id.uuidString)
                                        .environment(\.bubbleStackIndex, index)
                                        .id("capture:" + captureCard.primary.id.uuidString)
                                } else {
                                    WeeklyCaptureCard(state: state, capture: captureCard.primary,
                                                      taskAtTop: state.isTaskAtTop(captureCard.primary, on: day), cardWidth: columnWidth - 12)
                                        .environment(\.bubbleStackIndex, index)
                                        .id("capture:" + captureCard.primary.id.uuidString)
                                }
                            case .automaticHour(let group):
                                WeeklyCollectionCard(state: state, captures: group.captures,
                                    title: group.captureCountLabel, subtitle: group.id.rangeLabel + " · " + group.actionCountLabel,
                                    isExpanded: state.isHourlyGroupExpanded(group.id), isBatch: false, day: day, actions: group.actions,
                                    cardWidth: columnWidth - 12, toggle: { state.toggleHourlyGroup(group.id) })
                                    .workspaceZoomItem("capture:" + (group.captures.first?.id.uuidString ?? ""))
                                    .background {
                                        Color.clear.id("capture:" + (group.captures.first?.id.uuidString ?? ""))
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                    // New arrivals update the history anchor without replacing a pending confirmation.
                                    .environment(\.bubbleStackIndex, index)
                                    .id(card.id)
                            }
                        }
                    }.padding(6)
                }.scrollIndicators(.automatic)
                    .background {
                        WorkspaceScrollHistory(anchor: state.weeklyColumnViewports[CaptureCalendar.dayString(day)],
                            contextID: "weekly-" + CaptureCalendar.dayString(day),
                            onAnchor: { state.weeklyColumnViewports[CaptureCalendar.dayString(day)] = $0 })
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .onAppear {
                        if let anchor = state.weeklyColumnViewports[CaptureCalendar.dayString(day)] { proxy.scrollTo(anchor.itemID, anchor: .top) }
                    }
                    .onChange(of: state.navigationRestorationRevision) { _, _ in
                        if let anchor = state.weeklyColumnViewports[CaptureCalendar.dayString(day)] { proxy.scrollTo(anchor.itemID, anchor: .top) }
                    }
                }
            }
        }.background(workspaceStyle.usesRoundedSurfaces ? Color.clear : (isSelected ? accent.opacity(0.045) : Palette.soft.opacity(0.55)))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : (isSelected ? accent.opacity(0.32) : Palette.line.opacity(0.8)), lineWidth: 0.75))
    }
}

/// Collections use the same narrow cards when opened, rather than embedding a
/// full Daily row with fixed-width toolbars inside one seventh of the screen.
@MainActor
struct WeeklyCollectionCard: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    let captures: [Capture]
    let title: String
    let subtitle: String
    let isExpanded: Bool
    let isBatch: Bool
    let day: Date
    var actions: [AutomaticCaptureAction]? = nil
    let cardWidth: CGFloat
    let toggle: () -> Void
    @State private var confirmsRemoval = false
    @State private var removalCaptures: [Capture] = []

    private var hourIdentity: String {
        guard let capture = captures.first else { return "empty" }
        let key = AutomaticHourKey(capture: capture)
        return "\(key.captureDay)-\(key.hour)-\(key.utcOffsetSeconds)"
    }
    private var removalUnavailable: Bool { state.removingCaptureID != nil || state.isArchiveOperationRunning }

    private var projects: Set<String?> {
        Set(captures.map { ExplorerQuery.project(of: $0, in: state.store.captures) })
    }
    private var hasMixedProjects: Bool { projects.count > 1 }
    private var resolvedProject: String? { hasMixedProjects ? nil : (projects.first ?? nil) }
    private var expansionLabel: String {
        isExpanded ? (isBatch ? "Collapse batch items" : "Collapse actions")
            : (isBatch ? "Expand batch items" : "Expand actions")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                CaptionSelectionButton(state: state, captures: captures, isGroup: true,
                    groupID: isBatch ? "batch-" + (captures.first?.id.uuidString ?? "") : "hour-" + hourIdentity)
                Spacer(minLength: 0)
                ShelfPinButton(state: state, workspace: state.workspace, captures: captures,
                               groupID: isBatch ? "batch-" + (captures.first?.id.uuidString ?? "") : "hour-" + hourIdentity)
                collectionActions
            }
            if !isExpanded {
                Button(action: toggle) {
                    VStack(alignment: .leading, spacing: 6) {
                        CollectionPreviewMosaic(store: state.store, captures: captures, compact: true,
                                                height: min(140, max(72, cardWidth * 0.7)))
                        collectionMetadata
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(isBatch ? "Expand batch items" : "Expand actions, " + subtitle)
                    .accessibilityValue(title + ", " + subtitle)
                    .accessibilityIdentifier(isBatch ? "collection-batch-summary" : "collection-hour-summary")
                    .captureDragSource(state: state, captures: captures, label: title)
            }
            if isExpanded {
                if let actions {
                    ForEach(actions) { action in
                        ForEach(action.cards) { card in
                            if card.isImportedBatch {
                                ForEach(card.captures) { capture in childCard(capture) }
                            } else { childCard(card.primary) }
                        }
                        if action.captures.count > 1 {
                            HStack(spacing: 2) {
                                Text("\(captureClock(action.primary)) · \(action.captures.count) captures")
                                    .font(.system(size: 10)).foregroundStyle(Palette.muted)
                                Spacer(minLength: 0)
                                DaBinMenu(.selection) {
                                    DaBinMenuAction("Copy visible captures", systemImage: "doc.on.doc") {
                                        state.copyCapturesToClipboard(action.captures)
                                    }
                                } label: { moreLabel }
                                    .bubbleFloatingMenuSource("action-" + action.id.uuidString)
                                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                                    .accessibilityLabel("More actions for captures at \(captureClock(action.primary))")
                                    .accessibilityIdentifier("capture-more-action-\(action.id.uuidString)")
                            }
                        }
                    }
                } else {
                    ForEach(captures) { capture in childCard(capture) }
                }
                collectionMetadata
                    .captureDragSource(state: state, captures: captures, label: title)
            }
            HStack(alignment: .center, spacing: 2) {
                ProjectChipLabel(name: hasMixedProjects ? "Multiple projects" : resolvedProject,
                                 colorHex: resolvedProject.map { state.workspace.projectColorHex(for: $0) ?? WorkspaceStore.defaultProjectColorHex })
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line, lineWidth: 0.7))
            .alert("Delete \(removalCaptures.count) visible \(removalCaptures.count == 1 ? "capture" : "captures") from this \(isBatch ? "batch" : "hour")?", isPresented: $confirmsRemoval) {
                Button("Cancel", role: .cancel) { removalCaptures = [] }
                Button("Delete \(removalCaptures.count) visible \(removalCaptures.count == 1 ? "capture" : "captures")", role: .destructive) {
                    let selected = removalCaptures
                    removalCaptures = []
                    Task { await state.removeCaptures(selected) }
                }.disabled(removalUnavailable || removalCaptures.isEmpty)
            } message: {
                Text("Only these captures will move to Recently Deleted, where you can restore them. Hidden captures, other tasks and newly saved captures are kept. Files at their original locations are kept.")
            }
    }
    private var collectionMetadata: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(subtitle).font(.system(size: 10)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var moreLabel: some View {
        Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium))
            .frame(width: 32, height: 32).contentShape(Rectangle())
    }
    private var collectionActions: some View {
        DaBinMenu(.selection) {
            DaBinMenuAction(expansionLabel, systemImage: isExpanded ? "chevron.up" : "chevron.down", action: toggle)
            DaBinMenuAction("Copy visible captures", systemImage: "doc.on.doc") { state.copyCapturesToClipboard(captures) }
                .accessibilityIdentifier(CaptureCopyButton.accessibilityIdentifier(for: captures))
            CaptureCollectionOriginalFolders(state: state, captures: captures)
            DaBinMenuAction("Archive visible captures…", systemImage: "archivebox") {
                state.requestCardManagement(captures: captures, notes: [], action: .archive)
            }.disabled(removalUnavailable)
            if isBatch, let primary = captures.first {
                DaBinMenuAction(primary.comment.isEmpty ? "Add comment" : "Comments…", systemImage: "text.bubble") {
                    state.openCapture(primary.id, focus: "comment")
                }
                DaBinMenuAction(primary.reminderAt == nil ? "Add reminder" : "Edit reminder", systemImage: "bell") {
                    state.openCapture(primary.id, focus: "reminder")
                }
            }
            DaBinMenuAction("Delete \(captures.count) visible \(captures.count == 1 ? "capture" : "captures")…", systemImage: "trash", role: .destructive, action: requestRemoval)
                .disabled(removalUnavailable)
                .accessibilityIdentifier(isBatch ? "capture-trash-batch-" + (captures.first?.id.uuidString ?? "") : "capture-delete-hour-\(hourIdentity)")
        } label: { moreLabel }
            .bubbleFloatingMenuSource(isBatch ? "batch-" + (captures.first?.id.uuidString ?? "") : "hour-" + hourIdentity)
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions for \(title), \(subtitle)")
            .accessibilityIdentifier(isBatch ? "capture-more-batch-" + (captures.first?.id.uuidString ?? "") : "capture-more-hour-\(hourIdentity)")
    }
    private func requestRemoval() {
        guard !removalUnavailable else { return }
        let liveIDs = Set(state.store.captures.map(\.id))
        removalCaptures = captures.filter { liveIDs.contains($0.id) }
        guard !removalCaptures.isEmpty else { return }
        confirmsRemoval = true
    }
    private func childCard(_ capture: Capture) -> some View {
        WeeklyCaptureCard(state: state, capture: capture,
            taskAtTop: state.isTaskAtTop(capture, on: day), cardWidth: cardWidth - 12)
    }

}

@MainActor
private struct WeeklyCaptureCard: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    let taskAtTop: Bool
    let cardWidth: CGFloat
    @State private var showsFocus = false

    private var projectName: String? { ExplorerQuery.project(of: capture, in: state.store.captures) }

    var body: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle.usesRoundedSurfaces) { cardContent }
    }

    private var cardContent: some View {
        let compact = capture.isMinimized || cardWidth < 175
        let header = CaptureCardHeader(state: state, capture: capture, spacing: 2) {
            CaptionSelectionButton(state: state, captures: [capture])
        } actions: { CaptureControls(state: state, capture: capture, includesRemoval: true) }
        return Group {
            if workspaceStyle.usesRoundedSurfaces {
                BubbleCardFace(header: header) {
                    CaptureCardMedia(state: state, capture: capture, compact: compact)
                } details: {
                    CaptureCardContent(state: state, capture: capture, compact: compact, showsMedia: false)
                    cardMetadata
                }
            } else {
                VStack(alignment: .leading, spacing: capture.isTask ? 6 : 4) {
                    header
                    CaptureCardContent(state: state, capture: capture, compact: compact)
                    cardMetadata
                }
            }
        }.captureCardPadding(style: workspaceStyle, role: capture.isTask ? .task : .card, classic: 6).workspaceZoomItem("capture:" + capture.id.uuidString)
            .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, alignment: .leading)
            .captureCardOpenBackground(state: state, capture: capture)
            .projectCardBackground(workspace: state.workspace, projectName: projectName, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
            .projectCardFrame(workspace: state.workspace, projectName: projectName, activeProject: nil,
                              fallbackColor: taskAtTop ? accent.opacity(0.55) : Palette.line)
            .taskAttachmentDropTarget(state: state, task: capture)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("weekly-card-" + capture.id.uuidString)
            .daBinContextMenu(.capture) {
                CaptureActionMenuItems(state: state, capture: capture, includesRemoval: true)
            }
            .bubbleMenuCard(capture.id.uuidString)
    }
    @ViewBuilder private var cardMetadata: some View {
        CaptureProjectPriorityHeader(state: state, capture: capture,
                                    category: capture.isTask ? "Task" : captureTypeLabel(capture.kind)) {
            if capture.isTask { TaskStatusButton(state: state, capture: capture) }
        }
        if !capture.isTask {
            CaptionCardActions(state: state, capture: capture, showsPrimaryTitles: cardWidth >= 240)
        }
        CaptureConversionUndo(state: state, capture: capture)
    }

}
