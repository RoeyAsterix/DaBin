import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum TimelinePrimaryAction: String, CaseIterable, Identifiable {
    case add, search, exportDay, notifications, settings

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .add: return "plus"
        case .search: return "magnifyingglass"
        case .exportDay: return "square.and.arrow.up"
        case .notifications: return "bell"
        case .settings: return "gearshape"
        }
    }

    var label: String {
        switch self {
        case .add: return "Add task"
        case .search: return "Search captures, Command K"
        case .exportDay: return "Export Day"
        case .notifications: return "Notifications"
        case .settings: return "Settings and options"
        }
    }

    var tooltipLabel: String {
        switch self {
        case .add: return "Add task"
        case .search: return "Search"
        case .exportDay: return "Export"
        case .notifications: return "Notifications"
        case .settings: return "Settings"
        }
    }
}

enum DayExportDestinationSelection: Equatable {
    case selected(URL)
    case cancelled
}

enum DayExportSaveOutcome: Equatable {
    case saved(URL)
    case cancelled
    case failed(String)
    case nothingToExport
}

enum TimelineExportPeriod: String, Equatable {
    case day, week

    var title: String { rawValue.capitalized }
}

/// Timeline reports intentionally include the complete receipt history. Keep
/// that scope visible before copying or saving, distinct from selected-file ZIPs.
enum TimelineTextReportScope {
    static let title = "All projects · all types"
    static let explanation = "Includes captures hidden by filters. Original files are not included."
}

struct TimelineTextReportScopeDisclosure: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(TimelineTextReportScope.title).font(.system(size: 11, weight: .semibold))
            Text(TimelineTextReportScope.explanation).font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("timeline-text-report-scope")
    }
}

protocol TimelineTextExportDocument {
    var actionCount: Int { get }
    var text: String { get }
    var filename: String { get }
    var utf8Data: Data { get }
    var exportPeriod: TimelineExportPeriod { get }
}

extension DayExportDocument: TimelineTextExportDocument {
    var exportPeriod: TimelineExportPeriod { .day }
}

extension WeekExportDocument: TimelineTextExportDocument {
    var exportPeriod: TimelineExportPeriod { .week }
}

enum DayExportActionFeedback: Equatable {
    case copied(TimelineExportPeriod)
    case saved(TimelineExportPeriod)
    case failed(String)

    var symbol: String {
        switch self {
        case .copied, .saved: return "checkmark"
        case .failed: return "exclamationmark.triangle"
        }
    }

    var message: String {
        switch self {
        case .copied(let period): return "\(period.title) copied."
        case .saved(let period): return "\(period.title) downloaded."
        case .failed(let message): return message
        }
    }
}

/// Owns transient export UI state and isolates pasteboard, panel and file IO so
/// the same outcomes can be exercised without touching a user's clipboard.
@MainActor
final class DayExportActionController: ObservableObject {
    typealias PasteboardWriter = (String) -> Bool
    typealias DestinationChooser = (TimelineExportPeriod, String) -> DayExportDestinationSelection
    typealias FileWriter = (Data, URL) throws -> Void
    typealias AccessibilityAnnouncer = (String) -> Void

    @Published var isPresented = false
    @Published private(set) var feedback: DayExportActionFeedback? {
        didSet {
            invalidateSuccessfulDismissal()
            feedbackPresentation.present(feedback)
        }
    }
    /// Expiry affects only the message, not the outcome or export/retry actions.
    var visibleFeedback: DayExportActionFeedback? { feedbackPresentation.visibleMessage }
    var feedbackRevision: UInt { feedbackPresentation.revision }

    private let pasteboardWriter: PasteboardWriter
    private let destinationChooser: DestinationChooser
    private let fileWriter: FileWriter
    private let accessibilityAnnouncer: AccessibilityAnnouncer
    private let feedbackPresentation = TransientMessagePresentation<DayExportActionFeedback>()
    private var feedbackObservation: AnyCancellable?
    private var dismissalTask: Task<Void, Never>?
    private var dismissalGeneration: UInt = 0
    private var outsideClickMonitor: Any?

    init(pasteboardWriter: @escaping PasteboardWriter,
         destinationChooser: @escaping DestinationChooser,
         fileWriter: @escaping FileWriter,
         accessibilityAnnouncer: @escaping AccessibilityAnnouncer = { _ in }) {
        self.pasteboardWriter = pasteboardWriter
        self.destinationChooser = destinationChooser
        self.fileWriter = fileWriter
        self.accessibilityAnnouncer = accessibilityAnnouncer
        feedbackObservation = feedbackPresentation.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    deinit {
        dismissalTask?.cancel()
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
    }

    static func live() -> DayExportActionController {
        DayExportActionController(pasteboardWriter: { text in
            AppClipboard.writeString(text)
        }, destinationChooser: { period, filename in
            let panel = NSSavePanel()
            panel.title = "Export \(period.rawValue) text report"
            panel.prompt = "Export"
            panel.message = TimelineTextReportScope.title + ". " + TimelineTextReportScope.explanation
            panel.nameFieldStringValue = filename
            panel.allowedContentTypes = [.plainText]
            panel.allowsOtherFileTypes = false
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            guard panel.runModal() == .OK, let url = panel.url else { return .cancelled }
            return .selected(url)
        }, fileWriter: { data, url in
            try data.write(to: url, options: .atomic)
        }, accessibilityAnnouncer: { message in
            AccessibilityAnnouncement.post(message)
        })
    }

    func togglePresentation() {
        if isPresented { dismiss() } else { present() }
    }

    func present() {
        invalidateSuccessfulDismissal()
        feedback = nil
        isPresented = true
        let presentingWindow = NSApplication.shared.currentEvent?.windowNumber
            ?? NSApplication.shared.keyWindow?.windowNumber
        installOutsideClickMonitor(for: presentingWindow)
    }

    func updatePresentation(_ presented: Bool) {
        if presented { present() } else { dismiss() }
    }

    func dismiss() {
        invalidateSuccessfulDismissal()
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        isPresented = false
        feedback = nil
    }

    @discardableResult
    func copy<Document: TimelineTextExportDocument>(_ document: Document) -> Bool {
        invalidateSuccessfulDismissal()
        feedback = nil
        guard document.actionCount > 0 else { return false }
        if pasteboardWriter(document.text) {
            feedback = .copied(document.exportPeriod)
            accessibilityAnnouncer(feedback!.message)
            dismissAfterFeedback()
            return true
        }
        feedback = .failed("Couldn’t copy this \(document.exportPeriod.rawValue).")
        accessibilityAnnouncer(feedback!.message)
        return false
    }

    @discardableResult
    func save<Document: TimelineTextExportDocument>(_ document: Document) -> DayExportSaveOutcome {
        invalidateSuccessfulDismissal()
        feedback = nil
        guard document.actionCount > 0 else { return .nothingToExport }
        switch destinationChooser(document.exportPeriod, document.filename) {
        case .cancelled:
            return .cancelled
        case .selected(let url):
            do {
                try fileWriter(document.utf8Data, url)
                feedback = .saved(document.exportPeriod)
                accessibilityAnnouncer(feedback!.message)
                dismissAfterFeedback()
                return .saved(url)
            } catch {
                let message = "Couldn’t export this \(document.exportPeriod.rawValue): \(error.localizedDescription)"
                feedback = .failed(message)
                accessibilityAnnouncer(message)
                return .failed(message)
            }
        }
    }

    private func dismissAfterFeedback() {
        invalidateSuccessfulDismissal()
        let receipt = dismissalGeneration
        dismissalTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.15)) } catch { return }
            guard !Task.isCancelled, let self, self.dismissalGeneration == receipt else { return }
            self.dismissalTask = nil
            self.dismiss()
        }
    }

    private func invalidateSuccessfulDismissal() {
        dismissalGeneration &+= 1
        dismissalTask?.cancel()
        dismissalTask = nil
    }

    private func installOutsideClickMonitor(for presentingWindowNumber: Int?) {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        guard let presentingWindowNumber else { return }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .rightMouseUp]
        ) { [weak self] event in
            if event.windowNumber == presentingWindowNumber {
                // Dispatch after the click so its intended board control still
                // receives the event. Clicking the trigger again therefore
                // closes the popover instead of immediately reopening it.
                DispatchQueue.main.async { self?.dismiss() }
            }
            return event
        }
    }
}

@MainActor
struct TimelineExportButton: View {
    @ObservedObject var state: AppState
    @ObservedObject var controller: DayExportActionController

    init(state: AppState, controller: DayExportActionController) {
        self.state = state
        self.controller = controller
    }

    private var presentation: Binding<Bool> {
        Binding(get: { controller.isPresented }, set: { controller.updatePresentation($0) })
    }

    var body: some View {
        AccentIconButton(symbol: TimelinePrimaryAction.exportDay.symbol,
                         label: state.route == .weekly ? "Download or copy a day or week" : TimelinePrimaryAction.exportDay.label,
                         tooltip: TimelineTooltipDescriptor(
                            id: "primary-tooltip-exportDay",
                            text: state.route == .weekly ? "Export day or week" : TimelinePrimaryAction.exportDay.tooltipLabel,
                            index: 2,
                            itemCount: TimelinePrimaryAction.allCases.count
                         ),
                         selected: controller.isPresented,
                         accessibilityIdentifier: "timeline-action-export-day") {
            controller.togglePresentation()
        }
        .daBinPopover(isPresented: presentation, arrowEdge: .bottom) {
            if state.route == .weekly {
                WeeklyExportPopover(state: state, controller: controller) { message in
                    state.reportFailure(message)
                }
                .hoverTooltips()
            } else {
                DayExportPopover(state: state, controller: controller) { message in
                    state.reportFailure(message)
                }
                .hoverTooltips()
            }
        }
        .onChange(of: state.selectedDay) { _, _ in
            if state.route == .daily { controller.dismiss() }
        }
        .onChange(of: state.weeklyDays) { _, _ in controller.dismiss() }
        .onDisappear { controller.dismiss() }
    }
}

@MainActor
private struct DayExportPopover: View {
    enum Choice: Hashable { case copy, file }

    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    @ObservedObject var controller: DayExportActionController
    let reportFailure: (String) -> Void
    @FocusState private var focusedChoice: Choice?

    private var document: DayExportDocument {
        DayExportDocument.make(captures: state.store.captures,
                               selectedDate: state.selectedDay)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Text report · \(document.day)")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            TimelineTextReportScopeDisclosure()

            exportChoice(title: "Copy Day", symbol: "doc.on.doc", choice: .copy,
                         shortcut: "1", shortcutModifiers: .command,
                         shortcutLabel: "⌘1") {
                copySelectedDay()
            }
            exportChoice(title: "Export Text File", symbol: "doc.text", choice: .file,
                         shortcut: "2", shortcutModifiers: .command,
                         shortcutLabel: "⌘2") {
                let outcome = controller.save(currentDocument())
                if case .failed(let message) = outcome { reportFailure(message) }
            }

            if document.isEmpty {
                Text("Nothing to export.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
                    .accessibilityLabel("Nothing to export")
            } else if let feedback = controller.visibleFeedback {
                HStack(spacing: 6) {
                    Image(systemName: feedback.symbol)
                        .foregroundStyle(feedbackColor(feedback))
                        .accessibilityHidden(true)
                    Text(feedback.message)
                }
                .font(.system(size: 11, weight: .medium))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .frame(width: 226)
        .onAppear {
            guard !document.isEmpty else { return }
            DispatchQueue.main.async { focusedChoice = .copy }
        }
        .onExitCommand { controller.dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Export day actions")
    }

    private func exportChoice(title: String, symbol: String, choice: Choice,
                              shortcut: KeyEquivalent, shortcutModifiers: EventModifiers,
                              shortcutLabel: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer(minLength: 0)
                Text(shortcutLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(focusedChoice == choice ? accent.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(focusedChoice == choice ? accent : .clear, lineWidth: 1.25)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DaBinMenuRowButtonStyle())
        .keyboardShortcut(shortcut, modifiers: shortcutModifiers)
        .focused($focusedChoice, equals: choice)
        .disabled(document.isEmpty)
        .buddyHelp(title)
        .accessibilityLabel(title)
        .accessibilityHint(document.isEmpty ? "Nothing to export" :
            (choice == .copy ? "Copies this complete day as plain text. " : "Saves this complete day as a UTF-8 text file. ")
                + TimelineTextReportScope.title + ". " + TimelineTextReportScope.explanation)
    }

    private func feedbackColor(_ feedback: DayExportActionFeedback) -> Color {
        if case .failed = feedback { return Palette.task }
        return .green
    }

    private func currentDocument() -> DayExportDocument {
        DayExportDocument.make(captures: state.store.captures,
                               selectedDate: state.selectedDay)
    }

    private func copySelectedDay() {
        controller.copy(currentDocument())
    }
}

@MainActor
struct WeeklyExportPopover: View {
    enum Choice: Hashable { case copyDay, downloadDay, copyWeek, downloadWeek }

    @Environment(\.daBinAccent) private var accent
    @ObservedObject var state: AppState
    @ObservedObject var controller: DayExportActionController
    let reportFailure: (String) -> Void
    @FocusState private var focusedChoice: Choice?

    private var daySelection: Binding<Date> {
        Binding(get: { state.weeklyActionDay }, set: { state.selectWeeklyActionDay($0) })
    }

    /// Derive documents from the observed selection every time the popover
    /// updates. A value captured when the popover first opened would export the
    /// wrong day after the user changed the day picker in place.
    private var dayDocument: DayExportDocument {
        DayExportDocument.make(captures: state.store.captures,
                               selectedDate: state.weeklyActionDay)
    }

    private var weekDocument: WeekExportDocument {
        WeekExportDocument.make(captures: state.store.captures,
                                selectedDays: state.weeklyDays)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Day & week text reports")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            TimelineTextReportScopeDisclosure()

            WeeklyDayPicker(days: state.weeklyDays, selection: daySelection)

            exportChoice(title: "Copy Day", symbol: "doc.on.doc", choice: .copyDay,
                         disabled: dayDocument.isEmpty,
                         shortcut: "1", shortcutModifiers: .command, shortcutLabel: "⌘1",
                         hint: "Copies the selected day as plain text") {
                copySelectedDay()
            }
            exportChoice(title: "Download Day", symbol: "doc.text", choice: .downloadDay,
                         disabled: dayDocument.isEmpty,
                         shortcut: "2", shortcutModifiers: .command, shortcutLabel: "⌘2",
                         hint: "Saves the selected day as a UTF-8 text file") {
                downloadSelectedDay()
            }

            Divider()

            exportChoice(title: "Copy Week", symbol: "doc.on.doc.fill", choice: .copyWeek,
                         disabled: weekDocument.isEmpty,
                         shortcut: "7", shortcutModifiers: .command, shortcutLabel: "⌘7",
                         hint: "Copies every selected date as plain text, including filtered captures") {
                copyDisplayedWeek()
            }
            exportChoice(title: "Download Week", symbol: "doc.text.fill", choice: .downloadWeek,
                         disabled: weekDocument.isEmpty,
                         shortcut: "8", shortcutModifiers: .command, shortcutLabel: "⌘8",
                         hint: "Saves every selected date as a UTF-8 text file, including filtered captures") {
                downloadDisplayedWeek()
            }

            if dayDocument.isEmpty || weekDocument.isEmpty {
                Text(emptyMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
                    .accessibilityLabel(emptyMessage)
            }

            if let feedback = controller.visibleFeedback {
                HStack(spacing: 6) {
                    Image(systemName: feedback.symbol)
                        .foregroundStyle(feedbackColor(feedback))
                        .accessibilityHidden(true)
                    Text(feedback.message)
                }
                .font(.system(size: 11, weight: .medium))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .frame(width: 242)
        .onAppear {
            guard !dayDocument.isEmpty || !weekDocument.isEmpty else { return }
            DispatchQueue.main.async {
                focusedChoice = dayDocument.isEmpty ? .copyWeek : .copyDay
            }
        }
        .onExitCommand { controller.dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Download or copy day and week actions")
    }

    private var emptyMessage: String {
        if weekDocument.isEmpty { return "Nothing to download this week." }
        return "Nothing to download on the selected day."
    }

    private func report(_ outcome: DayExportSaveOutcome) {
        if case .failed(let message) = outcome { reportFailure(message) }
    }

    // Evaluate the scope at activation time. Native keyboard equivalents can
    // retain their registered action while the Picker changes in place, so an
    // action must never close over the document from an earlier body render.
    private func copySelectedDay() {
        controller.copy(DayExportDocument.make(captures: state.store.captures,
                                               selectedDate: state.weeklyActionDay))
    }

    private func downloadSelectedDay() {
        report(controller.save(DayExportDocument.make(captures: state.store.captures,
                                                      selectedDate: state.weeklyActionDay)))
    }

    private func copyDisplayedWeek() {
        controller.copy(WeekExportDocument.make(captures: state.store.captures,
                                                selectedDays: state.weeklyDays))
    }

    private func downloadDisplayedWeek() {
        report(controller.save(WeekExportDocument.make(captures: state.store.captures,
                                                       selectedDays: state.weeklyDays)))
    }

    private func exportChoice(title: String, symbol: String, choice: Choice,
                              disabled: Bool, shortcut: KeyEquivalent,
                              shortcutModifiers: EventModifiers, shortcutLabel: String,
                              hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer(minLength: 0)
                Text(shortcutLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(focusedChoice == choice ? accent.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(focusedChoice == choice ? accent : .clear, lineWidth: 1.25)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DaBinMenuRowButtonStyle())
        .keyboardShortcut(shortcut, modifiers: shortcutModifiers)
        .focused($focusedChoice, equals: choice)
        .disabled(disabled)
        .buddyHelp(title)
        .accessibilityLabel(title)
        .accessibilityHint(disabled ? "Nothing to download" : hint)
    }

    private func feedbackColor(_ feedback: DayExportActionFeedback) -> Color {
        if case .failed = feedback { return Palette.task }
        return .green
    }
}
