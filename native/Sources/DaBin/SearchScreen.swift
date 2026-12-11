import AppKit
import SwiftUI

/// Only the visible date page owns list and preview views.
@MainActor
struct SearchScreen: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @ObservedObject var state: AppState
    var example: WalkthroughExample? = nil
    @Environment(\.daBinAccent) private var accent
    @FocusState private var focusedResult: String?
    @State private var imageSearchRetry: UInt = 0
    @State private var filterChipsHeight: CGFloat = 28
    private var isBrowsing: Bool { state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private static func resultCount(_ count: Int, browsing: Bool) -> String {
        let noun: String
        if browsing { noun = count == 1 ? "saved item" : "saved items" }
        else { noun = count == 1 ? "match" : "matches" }
        return "\(count.formatted()) \(noun)"
    }

    static func summary(results: Int, dates: Int, browsing: Bool) -> String {
        "\(resultCount(results, browsing: browsing)) · \(dates.formatted()) \(dates == 1 ? "date" : "dates")"
    }

    private var hasFilters: Bool {
        state.filter != .all || state.searchProject != nil || state.searchUnfiledOnly
            || state.searchSource != nil || state.searchAIWorkFilter.isActive || state.searchScope != .all || !state.smartSearch.facets.isEmpty
    }
    var body: some View {
        if let example {
            walkthroughResults(example)
        } else {
            searchBoard.environment(\.daBinSearchTerms, state.searchHighlightTerms)
                .task(id: state.imageSearchRequestKey + "-" + String(imageSearchRetry)) {
                    await state.imageSearch?.search(state.searchHighlightTerms.joined(separator: " "), items: state.imageSearchItems)
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in imageSearchRetry &+= 1 }
                .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in imageSearchRetry &+= 1 }
        }
    }

    // Use the same query and excerpt logic as live search. These cards are
    // read-only and never register scroll history or selection in AppState.
    private func walkthroughResults(_ example: WalkthroughExample) -> some View {
        let groups = CaptureSearch.groups(captures: example.captures, query: example.query, filter: example.searchFilter,
                                          includeContext: false, includeEmptyQuery: true)
        let total = groups.reduce(0) { $0 + $1.entries.count }
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(Self.resultCount(total, browsing: example.query.isEmpty)) · \(example.searchFilter == .tasks ? "Tasks" : "All types")")
                .daBinFont(12).foregroundStyle(Palette.muted)
                .accessibilityIdentifier("search-scope-summary")
                .daBinTutorialAnchor(.demonstrationDestination)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groups, id: \.day) { group in
                        Text(prettyDay(group.day)).daBinFont(12, weight: .semibold).foregroundStyle(Palette.muted)
                        ForEach(group.entries) { entry in
                            WalkthroughReceiptRow(capture: entry.capture,
                                excerpt: SearchResultExcerpt.make(entry: entry, query: example.query)?.text) { EmptyView() }
                                .accessibilityIdentifier("search-result-" + SearchDateItem.capture(entry).id)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 16).padding(.vertical, 9)
            .accessibilityElement(children: .contain).accessibilityLabel("Search saved DaBin content")
    }

    private var searchBoard: some View {
        let groups = state.searchDateGroups
        let total = groups.reduce(0) { $0 + $1.matchCount }
        return GeometryReader { layout in
            let contentWidth = max(0, layout.size.width - 24)
            let capture = state.selectedSearchCapture
            let showsPreview = contentWidth >= 1_000 && capture != nil
            let previewWidth = showsPreview ? min(380, contentWidth * 0.32) : 0
            let boardWidth = max(0, contentWidth - previewWidth - (showsPreview ? 12 : 0))
            let ranked = !isBrowsing && state.searchBestMatches && !state.showSearchContext
            let datePage = SearchDateBoard.page(groups: groups, anchorDay: state.searchDateAnchor, width: boardWidth)
            let visibleGroups = ranked ? [SearchDateGroup(day: "best-matches", items: state.rankedSearchItems)] : datePage.groups
            let page = datePage
            VStack(spacing: 0) {
                resultsToolbar(total: total, dates: groups.count, page: groups.isEmpty || ranked ? nil : page, width: contentWidth)
                if hasFilters { filterChips }
                if state.smartSearch.queryWasLimited {
                    Text("Search uses the first 32 terms and 4,096 characters. Shorten the query for a more specific result.")
                        .daBinFont(11).foregroundStyle(Palette.muted).padding(.horizontal, 12).padding(.vertical, 4)
                }
                if let imageSearch = state.imageSearch { LocalImageSearchControls(service: imageSearch) }
                if let suggestion = state.searchSpellingSuggestion {
                    HStack(spacing: 4) {
                        Text("No text matches. Try")
                        Button(suggestion) { state.query = suggestion }.buttonStyle(.link)
                        Spacer(minLength: 0)
                    }.daBinFont(12).padding(.horizontal, 12).padding(.vertical, 8)
                        .accessibilityIdentifier("search-spelling-suggestion")
                }
                if let index = state.contentIndex, index.isBusy {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text("Reading text locally · \(index.pendingCount) remaining")
                        Spacer(minLength: 0)
                    }.daBinFont(11).foregroundStyle(Palette.muted)
                        .padding(.horizontal, 12).padding(.bottom, 4).accessibilityElement(children: .combine)
                }
                if groups.isEmpty {
                    EmptyMessage(symbol: isBrowsing ? "tray" : "magnifyingglass",
                        title: isBrowsing ? "Your saved work will appear here" : "Nothing found yet",
                        message: state.contentIndex?.isBusy == true
                            ? "Results update as local text extraction finishes."
                            : (state.imageSearch?.pending ?? 0) > 0 ? "Image results update as the local image index is prepared."
                            : hasFilters ? "Remove a filter or try another word."
                            : isBrowsing ? "Capture a file, a link or a thought. Come back here to find it."
                            : "Try a word from the content, project, comment or checklist.")
                } else {
                    GeometryReader { geometry in
                        CaptionSelectionScope(state: state,
                            captures: visibleGroups.flatMap(\.captureEntries).map(\.capture),
                            contextID: "search-" + (page.anchorDay ?? "empty") + "-" + state.query,
                            showsSelectionPrompt: false) {
                            HStack(spacing: 12) {
                                HStack(alignment: .top, spacing: 10) {
                                    ForEach(visibleGroups) { group in
                                        SearchDateColumn(state: state, group: group, expanded: ranked || contentWidth >= 1_000,
                                                         focus: $focusedResult)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                }.frame(width: boardWidth)
                                if showsPreview, let capture {
                                    VStack(spacing: 0) {
                                        HStack {
                                            Text("Preview").daBinFont(12, weight: .semibold).foregroundStyle(Palette.muted)
                                            Spacer()
                                            Button { state.searchSelectedResultID = nil } label: { Image(systemName: "xmark") }
                                                .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                                                .accessibilityLabel("Close preview")
                                        }.padding(.horizontal, 12).padding(.top, 2)
                                        ExplorerInspector(state: state, workspace: state.workspace, capture: capture,
                                                          height: max(200, geometry.size.height - 32), compactHeader: true)
                                    }.frame(width: previewWidth)
                                        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line, lineWidth: 0.7))
                                        .accessibilityElement(children: .contain).accessibilityLabel("Selected capture preview")
                                        .accessibilityIdentifier("search-preview")
                                }
                            }
                        }
                        .onAppear { if state.searchDateAnchor == nil { state.searchDateAnchor = page.anchorDay } }
                        .onChange(of: page.anchorDay) { _, day in
                            if state.searchDateAnchor == nil { state.searchDateAnchor = day }
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 6)
                }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Search saved DaBin content")
    }

    private var resultOrderControls: some View {
        HStack(spacing: 3) {
            Button("Best matches") { state.searchBestMatches = true }
                .buttonStyle(DaBinActionButtonStyle(selected: state.searchBestMatches && !state.showSearchContext, compact: true, toolbar: true))
                .disabled(state.showSearchContext)
                .accessibilityValue(state.searchBestMatches && !state.showSearchContext ? "Selected" : "Not selected")
                .accessibilityIdentifier("search-order-best")
                .buddyHelp(state.showSearchContext ? "Turn off nearby context to sort by match" : "Show the strongest title and filename matches first")
            Button("By date") { state.searchBestMatches = false }
                .buttonStyle(DaBinActionButtonStyle(selected: !state.searchBestMatches || state.showSearchContext, compact: true, toolbar: true))
                .accessibilityValue(!state.searchBestMatches || state.showSearchContext ? "Selected" : "Not selected")
                .accessibilityIdentifier("search-order-date")
        }.daBinFont(11).fixedSize().accessibilityElement(children: .contain)
            .accessibilityLabel("Result order").accessibilityIdentifier("search-result-order")
    }

    private func resultsToolbar(total: Int, dates: Int, page: SearchDatePage?, width: CGFloat) -> some View {
        let wrapsDates = width < 620 && !isBrowsing && page != nil
        return VStack(spacing: 1) {
            HStack(spacing: 6) {
                Text(page == nil ? Self.summary(results: total, dates: dates, browsing: isBrowsing)
                                : Self.resultCount(total, browsing: isBrowsing))
                    .daBinFont(11).foregroundStyle(Palette.muted).lineLimit(1)
                    .accessibilityLabel(Self.summary(results: total, dates: dates, browsing: isBrowsing))
                    .accessibilityIdentifier("search-scope-summary")
                Spacer(minLength: 0)
                if !isBrowsing { resultOrderControls }
                if let page, !wrapsDates { dateNavigation(page) }
                if hasFilters {
                    Button { state.clearSearchFilters() } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                        .accessibilityLabel("Clear filters").buddyHelp("Clear all search filters")
                        .accessibilityIdentifier("search-clear-filters")
                }
            }
            if wrapsDates, let page { dateNavigation(page).frame(maxWidth: .infinity, alignment: .trailing) }
        }.padding(.horizontal, 12).padding(.vertical, 2)
    }

    private var filterChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(state.smartSearch.facets) { facet in
                    chip(facet.label, symbol: "sparkle.magnifyingglass", id: facet.id) {
                        state.query = state.smartSearch.removing(facet)
                    }
                }
                if state.searchProject != nil || state.searchUnfiledOnly {
                    chip(state.searchUnfiledOnly ? "Unfiled" : state.searchProject!, symbol: "folder", id: "project") {
                        state.selectSearchProject(nil)
                    }
                }
                if state.filter != .all {
                    chip(state.filter.tooltipLabel, symbol: SearchFiltersControl.symbol(state.filter), id: "type") { state.filter = .all }
                }
                if state.searchScope != .all {
                    chip(state.searchScopeTitle, symbol: "calendar", id: "date") { state.searchAllDates() }
                }
                if let source = state.searchSource {
                    chip(source, symbol: "app", id: "source") { state.searchSource = nil }
                }
                if state.searchAIWorkFilter.onlyAIWork {
                    chip("AI work only", symbol: "sparkles", id: "ai-work") { state.searchAIWorkFilter.onlyAIWork = false }
                }
                if let tool = state.searchAIWorkFilter.tool {
                    chip(tool, symbol: "sparkles", id: "ai-tool", aiTool: tool) { state.searchAIWorkFilter.tool = nil }
                }
                if state.searchAIWorkFilter.approvedOnly {
                    chip("Approved versions", symbol: "checkmark.seal", id: "approved-versions") { state.searchAIWorkFilter.approvedOnly = false }
                }
                if let server = state.searchAIWorkFilter.mcpServer {
                    chip(server, symbol: "puzzlepiece.extension", id: "mcp-server") { state.searchAIWorkFilter.mcpServer = nil }
                }
            }.padding(.horizontal, 12)
                // Let enlarged button labels set the viewport's height while
                // its width remains the board's horizontal scroll boundary.
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { height in
                    if height > 0 { filterChipsHeight = height }
                }
        }.scrollIndicators(.hidden).frame(height: max(28, filterChipsHeight))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("search-active-filters")
            .padding(.bottom, 3)
    }

    private func chip(_ title: String, symbol: String, id: String, aiTool: String? = nil, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 5) {
                if let aiTool { AIWorkSourceIcon(source: aiTool, size: 14) }
                else { Image(systemName: symbol) }
                Text(title).lineLimit(1)
                Image(systemName: "xmark").daBinFont(8, weight: .semibold)
            }
        }.buttonStyle(DaBinActionButtonStyle(selected: true, compact: true, toolbar: true))
            .accessibilityLabel("Remove \(id) filter: \(title)").accessibilityIdentifier("search-chip-\(id)")
            .buddyHelp("Remove \(title) filter")
    }

    private func dateNavigation(_ page: SearchDatePage) -> some View {
        HStack(spacing: 3) {
            Text(page.rangeLabel).daBinFont(11).foregroundStyle(Palette.muted).monospacedDigit().lineLimit(1)
                .accessibilityIdentifier("search-date-page-label")
            Button { state.searchDateAnchor = page.newerAnchor } label: { Image(systemName: "chevron.left") }
                .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                .accessibilityLabel("Newer dates")
                .disabled(!page.hasNewer).accessibilityIdentifier("search-newer-dates")
            Button { state.searchDateAnchor = page.olderAnchor } label: { Image(systemName: "chevron.right") }
                .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                .accessibilityLabel("Older dates")
                .disabled(!page.hasOlder).accessibilityIdentifier("search-older-dates")
        }
    }
}

@MainActor
private struct SearchDateColumn: View {
    @ObservedObject var state: AppState
    let group: SearchDateGroup
    let expanded: Bool
    var focus: FocusState<String?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(group.day == "best-matches" ? "Best matches" : group.isUndated ? "Undated" : prettyDay(group.day))
                    .daBinFont(13, weight: .semibold, design: .rounded).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("\(group.matchCount.formatted())").daBinFont(11).monospacedDigit().foregroundStyle(Palette.muted)
            }.padding(.horizontal, 5).padding(.bottom, 3)
            let hasVisual = group.items.contains { $0.captureEntry?.isVisualMatch == true }
            let hasLiteral = group.items.contains { $0.captureEntry?.isVisualMatch != true }
            Text(group.day == "best-matches"
                 ? hasVisual ? (hasLiteral ? "Text matches, then closest visual matches" : "Closest visual matches first")
                     : "Title and filename matches first · then newest"
                 : "Saved · notes use edited date").daBinFont(10).foregroundStyle(Palette.muted)
                .padding(.horizontal, 5).padding(.bottom, 8)
            let rows = Dictionary(uniqueKeysWithValues: group.items.map { ($0.id, $0) })
            let revision = state.searchPositionRevision
            BoundedLazyColumn(rowIDs: group.items.map(\.id),
                position: Binding(get: { state.searchColumnScrollIDs[group.day] }, set: { id in
                    // Native viewport callbacks are deferred out of layout. A
                    // query refinement must invalidate an older column's write.
                    guard state.route == .search, state.searchPositionRevision == revision,
                          let id, rows[id] != nil else { return }
                    if state.searchColumnScrollIDs[group.day] != id { state.searchColumnScrollIDs[group.day] = id }
                }), contextID: "search-\(revision)-\(group.day)",
                historyAnchor: state.searchColumnViewports[group.day], store: state.store,
                onAnchor: { anchor in
                    guard state.route == .search, state.searchPositionRevision == revision else { return }
                    state.searchColumnViewports[group.day] = anchor
                }, revealID: focus.wrappedValue.flatMap { rows[$0] != nil ? $0 : nil }) { id in
                    if let item = rows[id] {
                        SearchResultCard(state: state, item: item, expanded: expanded, focus: focus)
                            .padding(.bottom, 10)
                            .onMoveCommand { direction in
                                guard direction == .up || direction == .down,
                                      let index = group.items.firstIndex(where: { $0.id == (focus.wrappedValue ?? item.id) }) else { return }
                                let next = min(group.items.count - 1, max(0, index + (direction == .down ? 1 : -1)))
                                let id = group.items[next].id
                                focus.wrappedValue = id
                                state.searchSelectedResultID = id
                                state.searchColumnScrollIDs[group.day] = id
                            }
                            .onKeyPress(.return) {
                                guard state.route == .search else { return .ignored }
                                focus.wrappedValue = item.id
                                state.searchSelectedResultID = item.id
                                switch item {
                                case .capture(let entry): state.openCapture(entry.capture.id)
                                case .note(let note): state.openSearchNote(note)
                                }
                                return .handled
                            }
                    }
                }
                .id(revision)

        }.accessibilityElement(children: .contain).accessibilityLabel("\(group.isUndated ? "Undated" : prettyDay(group.day)), \(group.matchCount.formatted()) \(group.matchCount == 1 ? "result" : "results")")
            .accessibilityIdentifier("search-date-column-\(group.day)")
    }
}


/// A real AppKit popup keeps the Search project filter in the native responder
/// chain on macOS versions that render SwiftUI menu pickers as virtual AX nodes.
/// Its ordinary keyboard behavior follows the user's Keyboard Navigation setting.
@MainActor
private struct SearchProjectMenu: NSViewRepresentable {
    @Environment(\.daBinTextSize) private var textSize
    let projects: [String]
    @Binding var selection: String

    fileprivate struct Choice: Equatable {
        let value: String
        let title: String
        let symbol: String
    }
    private var choices: [Choice] {
        [Choice(value: "all", title: "All projects", symbol: "folder"),
         Choice(value: "unfiled", title: "Unfiled", symbol: "tray")]
            + projects.map { Choice(value: "project:" + $0, title: $0, symbol: "folder") }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .regular
        button.font = .systemFont(ofSize: textSize.points(12))
        button.cell?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setAccessibilityLabel("Project")
        button.setAccessibilityIdentifier("search-project-picker")
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        let font = NSFont.systemFont(ofSize: textSize.points(12))
        if button.font != font { button.font = font }
        let next = choices
        if context.coordinator.choices != next {
            let menu = NSMenu()
            menu.identifier = DaBinMenuArtwork.pickerID
            menu.autoenablesItems = false
            for choice in next {
                let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
                item.representedObject = choice.value
                item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
                menu.addItem(item)
            }
            button.menu = menu
            context.coordinator.choices = next
        }
        // Values, not titles, distinguish a project named "All projects" or
        // "Unfiled" from the corresponding built-in scope.
        if let index = next.firstIndex(where: { $0.value == selection }) {
            if button.indexOfSelectedItem != index { button.selectItem(at: index) }
        } else {
            button.select(nil)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        return CGSize(width: min(proposal.width ?? intrinsic.width, intrinsic.width), height: intrinsic.height)
    }

    static func dismantleNSView(_ button: NSPopUpButton, coordinator: Coordinator) {
        button.target = nil
        button.action = nil
    }

    @MainActor final class Coordinator: NSObject {
        var parent: SearchProjectMenu
        fileprivate var choices: [Choice] = []
        init(parent: SearchProjectMenu) { self.parent = parent }
        @objc func choose(_ sender: NSPopUpButton) {
            guard let value = sender.selectedItem?.representedObject as? String,
                  choices.contains(where: { $0.value == value }) else { return }
            parent.selection = value
        }
    }
}

/// Deliberate refinements live in one popover, with named chips on the board.
@MainActor
struct SearchFiltersControl: View {
    @Environment(\.daBinWorkspaceStyle) private var style
    @ObservedObject var state: AppState
    var iconOnly = false
    @Environment(\.daBinAccent) private var accent
    @State private var presented = false
    private enum Dates: String, CaseIterable { case all = "All dates", day = "One day", week = "One week", range = "Between dates" }
    private var dateChoice: Dates {
        switch state.searchScope { case .all: .all; case .day: .day; case .week: .week; case .range: .range }
    }
    private var projects: [String] { state.allProjectNames }
    private var sources: [String] { Set(state.store.captures.filter { $0.deletedAt == nil }.compactMap(WorkspaceQuery.sourceName)).sorted() }

    var body: some View {
        Button { presented.toggle() } label: {
            if iconOnly { Image(systemName: "line.3.horizontal.decrease") }
            else { Label("Filters", systemImage: "line.3.horizontal.decrease") }
        }.buttonStyle(DaBinActionButtonStyle(selected: presented, iconOnly: iconOnly, compact: true, toolbar: true)).fixedSize()
            .accessibilityLabel("Filters")
            .buddyHelp("Narrow by project, type, date, source app or AI work").accessibilityIdentifier("search-filters")
            .daBinPopover(isPresented: $presented, arrowEdge: .bottom, returnClosesForm: true) { controls.hoverTooltips() }
    }

    private var projectSelection: Binding<String> {
        Binding(get: {
            state.searchUnfiledOnly ? "unfiled" : state.searchProject.map { "project:" + $0 } ?? "all"
        }, set: { value in
            if value == "unfiled" { state.searchUnfiledProject() }
            else { state.selectSearchProject(value.hasPrefix("project:") ? String(value.dropFirst(8)) : nil) }
        })
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Filter saved items").daBinFont(15, weight: .semibold, design: .rounded).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Text("Project").fixedSize()
                if style.usesRoundedSurfaces {
                    DaBinMenu(.projectChoice) {
                        SearchProjectChoices(state: state, selection: projectSelection)
                    } label: {
                        Label(SearchProjectChoices.name(projectSelection.wrappedValue), systemImage: "folder")
                            .lineLimit(1).daBinFont(13, weight: .medium)
                            .padding(.horizontal, 9).padding(.vertical, 4).frame(minHeight: 28)
                    }
                    .accessibilityLabel("Project").accessibilityValue(SearchProjectChoices.name(projectSelection.wrappedValue))
                    .accessibilityIdentifier("search-project-picker")
                } else { SearchProjectMenu(projects: projects, selection: projectSelection) }
            }
            HStack(spacing: 8) {
                Text("Type")
                CaptureFilterStrip(selection: $state.filter, spacing: 2)
            }.accessibilityElement(children: .contain)
                .accessibilityLabel("Type, \(state.filter == .all ? "no type filter" : state.filter.title)")
                .accessibilityIdentifier("search-type-picker")
            DaBinChoiceMenu("Source app", heading: .source, selection: Binding(get: { state.searchSource ?? "" }, set: { state.searchSource = $0.isEmpty ? nil : $0 }), values: [""] + sources, symbol: "app") { $0.isEmpty ? "All apps" : $0 }
                .accessibilityIdentifier("search-source-picker")
            AIWorkFilterControls(filter: $state.searchAIWorkFilter,
                                 servers: AIWorkFilter.availableServers(in: state.store.captures, tool: state.searchAIWorkFilter.tool),
                                 idPrefix: "search")
            Divider()
            DaBinChoiceMenu("Saved date", heading: .date, selection: Binding(get: { dateChoice }, set: { choice in
                switch choice {
                case .all: state.searchAllDates()
                case .day: state.setSearchDay(state.searchDay)
                case .week: state.setSearchWeek(ending: state.searchWeekEndingDay)
                case .range: state.setSearchRange(start: state.searchRangeStartDay, end: state.searchRangeEndDay)
                }
            }), values: Dates.allCases, symbol: "calendar", name: \.rawValue)
                .accessibilityIdentifier("search-date-mode")
            dateInputs
            Text(state.searchScopeTitle).daBinFont(11).foregroundStyle(Palette.muted)
                .accessibilityIdentifier("search-date-selection")
            Text("Saved on this Mac. Captures keep their original date; notes use their last edit.")
                .daBinFont(11).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            BuddyActionFlow(spacing: 6) {
                Button("Clear filters") { state.clearSearchFilters() }
                    .buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityIdentifier("search-clear-filters")
                Button("Done") { presented = false }
                    .buttonStyle(DaBinActionButtonStyle(compact: true)).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("search-filters-done")
            }
        }.pickerStyle(.menu).daBinFont(12).padding(16).frame(width: 320)
            .foregroundStyle(Palette.foreground).tint(accent).background {
                if style.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
                else { Palette.surface }
            }
            .environment(\.opaqueBubbleMenuFaces, true)
            .onExitCommand { presented = false }
            .accessibilityElement(children: .contain).accessibilityLabel("Search filters").accessibilityIdentifier("search-filters-popover")
            .daBinFormMenuHost()
    }

    @ViewBuilder private var dateInputs: some View {
        switch dateChoice {
        case .all: EmptyView()
        case .day:
            DaBinDateField(title: "Day", selection: Binding(get: { state.searchDay }, set: { state.setSearchDay($0) }),
                           id: "search-day")
        case .week:
            DaBinDateField(title: "Week ending", selection: Binding(get: { state.searchWeekEndingDay }, set: { state.setSearchWeek(ending: $0) }),
                           id: "search-week-ending")
            Text("Seven days, including the end date.").daBinFont(11).foregroundStyle(Palette.muted)
        case .range:
            DaBinDateField(title: "From", selection: Binding(get: { state.searchRangeStartDay }, set: { state.setSearchRangeStart($0) }),
                           id: "search-range-start")
            DaBinDateField(title: "Through", selection: Binding(get: { state.searchRangeEndDay }, set: { state.setSearchRangeEnd($0) }),
                           id: "search-range-end")
            Text("Both dates are included.").daBinFont(11).foregroundStyle(Palette.muted)
        }
    }

    static func symbol(_ filter: CaptureFilter) -> String {
        filter.buddySymbol
    }
}

/// The form's choice page can outlive its original view value. Observe the
/// current workspace here so creating, renaming or removing a project while
/// this menu is open never leaves stale options or changes the chosen scope.
private struct SearchProjectChoices: View {
    @ObservedObject var state: AppState
    @Binding var selection: String

    static func name(_ value: String) -> String {
        if value == "all" { return "All projects" }
        if value == "unfiled" { return "Unfiled" }
        return String(value.dropFirst("project:".count))
    }

    var body: some View {
        ForEach(["all", "unfiled"] + state.allProjectNames.map { "project:" + $0 }, id: \.self) { value in
            DaBinMenuAction { selection = value } label: {
                HStack(spacing: 8) {
                    Label(Self.name(value), systemImage: "folder")
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark").daBinFont(12, weight: .semibold)
                        .foregroundStyle(Palette.foreground).opacity(value == selection ? 1 : 0)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityAddTraits(value == selection ? .isSelected : [])
            .accessibilityIdentifier("Choose a project-choice-" + value)
        }
    }
}
