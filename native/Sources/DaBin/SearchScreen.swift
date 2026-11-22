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
            || state.searchSource != nil || state.searchAIWorkFilter.isActive || state.searchScope != .all
    }
    private var selectedCapture: Capture? {
        guard let id = state.searchSelectedResultID else { return nil }
        return state.store.captures.first { $0.deletedAt == nil && "capture:" + $0.id.uuidString == id }
    }

    var body: some View {
        if let example {
            walkthroughResults(example)
        } else {
            searchBoard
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
                .font(.system(size: 12)).foregroundStyle(Palette.muted)
                .accessibilityIdentifier("search-scope-summary")
                .daBinTutorialAnchor(.demonstrationDestination)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groups, id: \.day) { group in
                        Text(prettyDay(group.day)).font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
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
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(Self.summary(results: total, dates: groups.count, browsing: isBrowsing))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("search-scope-summary")
                Spacer(minLength: 0)
                if hasFilters {
                    Button("Clear filters") { state.clearSearchFilters() }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
                        .accessibilityIdentifier("search-clear-filters")
                }
            }.padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 7)
            if hasFilters { filterChips }
            if let index = state.contentIndex, index.isBusy {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Reading text locally · \(index.pendingCount) remaining")
                    Spacer(minLength: 0)
                }.font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .padding(.horizontal, 16).padding(.bottom, 7).accessibilityElement(children: .combine)
            }
            if groups.isEmpty {
                EmptyMessage(symbol: isBrowsing ? "tray" : "magnifyingglass",
                    title: isBrowsing ? "Your saved work will appear here" : "Nothing found yet",
                    message: state.contentIndex?.isBusy == true
                        ? "Results update as local text extraction finishes."
                        : hasFilters ? "Remove a filter or try another word."
                        : isBrowsing ? "Capture a file, a link or a thought. Come back here to find it."
                        : "Try a word from the content, project, comment or checklist.")
            } else {
                GeometryReader { geometry in
                    let capture = selectedCapture
                    let showsPreview = geometry.size.width >= 1_000 && capture != nil
                    let previewWidth = showsPreview ? min(380, geometry.size.width * 0.32) : 0
                    let boardWidth = max(0, geometry.size.width - previewWidth - (showsPreview ? 12 : 0))
                    let page = SearchDateBoard.page(groups: groups, anchorDay: state.searchDateAnchor, width: boardWidth)
                    CaptionSelectionScope(state: state,
                        captures: page.groups.flatMap(\.captureEntries).map(\.capture),
                        contextID: "search-" + (page.anchorDay ?? "empty") + "-" + state.query) {
                    HStack(spacing: 12) {
                        VStack(spacing: 8) {
                            dateNavigation(page)
                            HStack(alignment: .top, spacing: 10) {
                                ForEach(page.groups) { group in
                                    SearchDateColumn(state: state, group: group, expanded: geometry.size.width >= 1_000,
                                                     focus: $focusedResult)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                        }.frame(width: boardWidth)
                        if showsPreview, let capture {
                            VStack(spacing: 0) {
                                HStack {
                                    Text("Preview").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                                    Spacer()
                                    SmallIcon(symbol: "xmark", label: "Close preview", size: 28) { state.searchSelectedResultID = nil }
                                }.padding(.horizontal, 14).padding(.top, 4)
                                ExplorerInspector(state: state, workspace: state.workspace, capture: capture,
                                                  height: max(200, geometry.size.height - 32), compactHeader: true)
                            }.frame(width: previewWidth)
                                .background(workspaceStyle == .bubble ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(workspaceStyle == .bubble ? .clear : Palette.line, lineWidth: 0.7))
                                .accessibilityElement(children: .contain).accessibilityLabel("Selected capture preview")
                                .accessibilityIdentifier("search-preview")
                        }
                    }
                    }
                    .onAppear { if state.searchDateAnchor == nil { state.searchDateAnchor = page.anchorDay } }
                    .onChange(of: page.anchorDay) { _, day in
                        if state.searchDateAnchor == nil { state.searchDateAnchor = day }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 10)
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Search saved DaBin content")
    }

    private var filterChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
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
            }.padding(.horizontal, 16)
        }.scrollIndicators(.hidden).frame(height: 32).padding(.bottom, 5)
    }

    private func chip(_ title: String, symbol: String, id: String, aiTool: String? = nil, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 5) {
                if let aiTool { AIWorkSourceIcon(source: aiTool, size: 14) }
                else { Image(systemName: symbol) }
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
            }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).frame(height: 27)
                .background(accent.opacity(0.09), in: Capsule())
                .overlay(Capsule().strokeBorder(accent.opacity(0.25), lineWidth: 0.7))
        }.buttonStyle(.plain).foregroundStyle(accent)
            .accessibilityLabel("Remove \(id) filter: \(title)").accessibilityIdentifier("search-chip-\(id)")
            .buddyHelp("Remove \(title) filter")
    }

    private func dateNavigation(_ page: SearchDatePage) -> some View {
        HStack(spacing: 5) {
            Text(page.rangeLabel).font(.system(size: 11)).foregroundStyle(Palette.muted).monospacedDigit()
                .accessibilityIdentifier("search-date-page-label")
            Spacer(minLength: 0)
            SmallIcon(symbol: "chevron.left", label: "Newer dates", size: 28) { state.searchDateAnchor = page.newerAnchor }
                .disabled(!page.hasNewer).accessibilityIdentifier("search-newer-dates")
            SmallIcon(symbol: "chevron.right", label: "Older dates", size: 28) { state.searchDateAnchor = page.olderAnchor }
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
                Text(group.isUndated ? "Undated" : prettyDay(group.day))
                    .font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("\(group.matchCount.formatted())").font(.system(size: 11)).monospacedDigit().foregroundStyle(Palette.muted)
            }.padding(.horizontal, 5).padding(.bottom, 3)
            Text("Saved · notes use edited date").font(.system(size: 10)).foregroundStyle(Palette.muted)
                .padding(.horizontal, 5).padding(.bottom, 8)
            ScrollViewReader { proxy in
                List {
                    ForEach(group.items) { item in
                        SearchResultCard(state: state, item: item, expanded: expanded, focus: focus)
                            .id(item.id).listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                            .listRowSeparator(.hidden).listRowBackground(Color.clear)
                            .onMoveCommand { direction in
                                guard direction == .up || direction == .down,
                                      let index = group.items.firstIndex(where: { $0.id == (focus.wrappedValue ?? item.id) }) else { return }
                                let next = min(group.items.count - 1, max(0, index + (direction == .down ? 1 : -1)))
                                let id = group.items[next].id
                                focus.wrappedValue = id
                                state.searchSelectedResultID = id
                                state.searchColumnScrollIDs[group.day] = id
                                proxy.scrollTo(id, anchor: .center)
                            }
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
                    .background {
                        ZStack {
                            SearchColumnViewport(state: state, day: group.day, rowIDs: group.items.map(\.id))
                            // Reuse Explorer's bounded native insertion guard:
                            // a new capture should not move the card being read.
                            ExplorerViewport(store: state.store, rowIDs: group.items.map(\.id),
                                context: ExplorerViewportContext(project: state.searchProject,
                                    unfiledOnly: state.searchUnfiledOnly, dailyFiles: false, query: state.query,
                                    filter: state.filter.rawValue, pinnedOnly: false, dateFilter: state.searchScopeTitle,
                                    source: state.searchSource, origin: "all", grouping: group.day, selectedID: nil,
                                    aiWork: state.searchAIWorkFilter),
                                historyAnchor: state.searchColumnViewports[group.day],
                                onHistoryAnchor: { state.searchColumnViewports[group.day] = $0 })
                        }
                    }
                    .onAppear {
                        let saved = state.searchColumnScrollIDs[group.day]
                        if let saved, group.items.contains(where: { $0.id == saved }) { proxy.scrollTo(saved, anchor: .top) }
                    }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("\(group.isUndated ? "Undated" : prettyDay(group.day)), \(group.matchCount.formatted()) \(group.matchCount == 1 ? "result" : "results")")
            .accessibilityIdentifier("search-date-column-\(group.day)")
    }
}


/// A real AppKit popup keeps the Search project filter in the native responder
/// chain on macOS versions that render SwiftUI menu pickers as virtual AX nodes.
/// Its ordinary keyboard behavior follows the user's Keyboard Navigation setting.
@MainActor
private struct SearchProjectMenu: NSViewRepresentable {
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
        button.font = .systemFont(ofSize: 12)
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
    @Environment(\.daBinAccent) private var accent
    @State private var presented = false
    private enum Dates: String, CaseIterable { case all = "All dates", day = "One day", week = "One week", range = "Date range" }
    private var dateChoice: Dates {
        switch state.searchScope { case .all: .all; case .day: .day; case .week: .week; case .range: .range }
    }
    private var projects: [String] { state.allProjectNames }
    private var sources: [String] { Set(state.store.captures.filter { $0.deletedAt == nil }.compactMap(WorkspaceQuery.sourceName)).sorted() }

    var body: some View {
        Button { presented.toggle() } label: {
            Label("Filters", systemImage: "line.3.horizontal.decrease")
                .font(.system(size: 12, weight: .medium)).padding(.horizontal, 8).frame(minHeight: 32)
                 .background {
                    if style == .bubble { DaBinBubbleSurface(tint: accent, role: .control) }
                    else { RoundedRectangle(cornerRadius: 9).fill(accent.opacity(presented ? 0.13 : 0.06)) }
                }
        }.buttonStyle(.plain).foregroundStyle(accent).fixedSize()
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
            Text("Filter saved items").font(.system(size: 15, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Text("Project").fixedSize()
                if style == .bubble {
                    DaBinChoiceMenu("Project", heading: .projectChoice, selection: projectSelection,
                        values: ["all", "unfiled"] + projects.map { "project:" + $0 }, symbol: "folder",
                        showsTitle: false) {
                        if $0 == "all" { return "All projects" }
                        if $0 == "unfiled" { return "Unfiled" }
                        return String($0.dropFirst("project:".count))
                    }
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
            Text(state.searchScopeTitle).font(.system(size: 11)).foregroundStyle(Palette.muted)
                .accessibilityIdentifier("search-date-selection")
            Text("Saved on this Mac. Captures keep their original date; notes use their last edit.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Clear filters") { state.clearSearchFilters() }
                    .readerButtonStyle(.automatic).accessibilityIdentifier("search-clear-filters")
                Spacer()
                Button("Done") { presented = false }
                    .readerButtonStyle(.automatic).keyboardShortcut(.defaultAction)
            }
        }.pickerStyle(.menu).font(.system(size: 12)).padding(16).frame(width: 288)
            .foregroundStyle(Palette.foreground).tint(accent).background {
                if style == .bubble { DaBinBubbleSurface(tint: accent, role: .card) }
                else { Palette.surface }
            }
            .onExitCommand { presented = false }
            .accessibilityElement(children: .contain).accessibilityLabel("Search filters").accessibilityIdentifier("search-filters-popover")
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
            Text("Seven days, including the end date.").font(.system(size: 11)).foregroundStyle(Palette.muted)
        case .range:
            DaBinDateField(title: "From", selection: Binding(get: { state.searchRangeStartDay }, set: { state.setSearchRange(start: $0, end: state.searchRangeEndDay) }),
                           id: "search-range-start")
            DaBinDateField(title: "Through", selection: Binding(get: { state.searchRangeEndDay }, set: { state.setSearchRange(start: state.searchRangeStartDay, end: $0) }),
                           id: "search-range-end")
            Text("Both dates are included.").font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
    }

    static func symbol(_ filter: CaptureFilter) -> String {
        switch filter {
        case .all: "square.grid.2x2"
        case .text: "text.alignleft"
        case .links: "link"
        case .files: "doc.text"
        case .media: "photo.on.rectangle"
        case .tasks: "checkmark"
        }
    }
}
