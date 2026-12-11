import AppKit
import Combine
import Foundation

enum BoardRoute: Equatable {
    case inbox, daily, weekly, library, search, searchNote, detail, reminders, settings, newTask, newNote, trash
}

enum BoardTimelineMode: Hashable {
    case daily, weekly
}

enum WeeklyExpansionDirection: Equatable { case left, right }

struct AppStatusMessage: Equatable {
    enum Severity { case success, warning, error }
    let text: String
    let severity: Severity
    let reminderCaptureID: UUID?
    let taskConversionCaptureID: UUID?

    init(text: String, severity: Severity, reminderCaptureID: UUID? = nil, taskConversionCaptureID: UUID? = nil) {
        self.text = text
        self.severity = severity
        self.reminderCaptureID = reminderCaptureID
        self.taskConversionCaptureID = taskConversionCaptureID
    }

    var symbol: String {
        switch severity {
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "exclamationmark.circle"
        }
    }
}

private struct SearchCacheKey: Equatable {
    let query: String
    let filter: CaptureFilter
    let scope: CaptureSearchScope
    let context: Bool
    let project: String?
    let unfiledOnly: Bool
    let source: String?
    let aiWork: AIWorkFilter
    let timeZoneIdentifier: String
    let revision: UInt
    let snippetRevision: UInt
}

private struct SearchDateCacheKey: Equatable {
    let captures: SearchCacheKey
    let noteRevision: UInt
}

@MainActor
final class AppState: ObservableObject {
    /// Ephemeral reading position; no capture or workspace schema change.
    var orbitBoardReadingState = OrbitBoardReadingState()

    let store: CaptureStore
    let previews: PreviewService
    let contentIndex: ContentIndexService?
    let reminders: ReminderService
    let updates: SoftwareUpdateService
    let robotPlacement: RobotPlacementSettings
    let autoCapture: AutoCaptureService
    let captureClipboard: CaptureClipboardService
    weak var projectShortcutSelection: CaptionSelection?
    var projectShortcutSelectionRoute: BoardRoute?
    let quickAccessSettings: QuickAccessSettings
    let workspaceZoom: WorkspaceZoomSettings
    let workspace: WorkspaceStore
    lazy var explorerInput: ExplorerCaptureController = {
        let input = ExplorerCaptureController(state: self, input: manualInput)
        input.onResult = { [weak self] captures, project in
            guard let self, self.route == .library, self.workspace.mode == .collection,
                  self.libraryProject == project, let first = captures.first else { return }
            self.workspace.selectedCaptureID = first.id
        }
        input.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        return input
    }()
    let clipboardRetention: ClipboardRetentionService
    let focusSessions: TaskFocusCoordinator
    let voiceTranscription: VoiceTranscriptionController
    let voiceRecording: VoiceRecordingCoordinator
    let aiWorkSync: AIWorkSyncController
    let reMarkableSync: ReMarkableSyncController
    @Published var showingVoiceRecording = false
    var onMinimizeRecording: (() -> Void)?
    @Published private(set) var lastConvertedCaptureID: UUID?
    private var lastConversionParentID: UUID?
    private let draftArchive: DraftArchive
    @Published private(set) var draftPersistenceError: String?
    private var hasPendingDraftPersistence = false
    private let manualInput: InputService
    /// The floating robot has its own feedback callbacks, but accepted drops
    /// share the workspace's import guards and pending-project lifecycle.
    weak var robotInput: InputService?
    lazy var shelfInput = InputService(store: store)
    @Published var isShelfFileImporting = false
    private let folderOpener: (URL) -> Bool
    let newTaskDraft = NewTaskDraft()
    @Published var newNoteText = "" {
        didSet {
            // Replacing all text briefly yields an empty value. Keep the
            // draft's destination until it is saved or explicitly canceled.
            if !newNoteText.isEmpty && newNoteDestination == nil {
                newNoteDestination = ComposerDestination(projectName: route == .inbox ? libraryProject : composerProjectContext)
            }
        }
    }
    @Published private var newNoteDestination: ComposerDestination?
    var newNoteProject: String? { newNoteDestination?.projectName }
    var quickCaptureProject: String? {
        // A draft owns its destination, including an explicit Unfiled choice.
        if let destination = newNoteDestination { return destination.projectName }
        return libraryProject
    }
    var quickCapturePlaceholder: String { "An Idea/Task for \(quickCaptureProject ?? "Unfiled")" }
    var newTaskProject: String? { newTaskDraft.destination?.projectName }
    @Published private var libraryProjectStorage: String? {
        didSet { if libraryProjectStorage != oldValue { captureNavigationRevision &+= 1 } }
    }
    var libraryProject: String? {
        get { libraryProjectStorage }
        set {
            guard newValue != libraryProjectStorage else { return }
            guard newValue.map({ !workspace.isProjectArchived($0) }) ?? true else { return }
            do {
                try workspace.selectProject(newValue, unfiledOnly: workspace.explorerUnfiledOnly)
                libraryProjectStorage = newValue
            } catch { reportFailure(error.localizedDescription) }
        }
    }
    @Published var todayPlanningScope = "today"
    @Published var taskPaneSelectionID: UUID?
    @Published var collapsedTaskProjectKeys: Set<String> = []
    @Published var workspaceViewport: NavigationViewportAnchor?
    @Published var projectPresentation: [String: ProjectNavigationPresentation] = [:]
    @Published private(set) var navigationHistory = NavigationHistory()
    @Published var navigationWindowInteractionBlocked = false
    @Published var navigationValidationBlocked = false
    @Published private(set) var navigationRestorationRevision: UInt = 0
    private(set) var navigationTransitionRevision: UInt = 0
    var onCaptureNavigationFocus: (() -> String?)?
    var onRestoreNavigationFocus: ((String?) -> Void)?
    private var navigationFocusTarget: String?
    private var navigationDepth = 0
    private var isRestoringNavigation = false
    private var projectRenames: [String: String] = [:]
    @Published var libraryPinnedOnly = false
    @Published var showSearchContext = false {
        didSet { if showSearchContext != oldValue { resetSearchPosition() } }
    }
    @Published var globalSearchFocusRequest = 0
    @Published private(set) var isArchiveOperationRunning = false
    @Published private var isFileImporting = false
    var isImporting: Bool { isFileImporting || manualInput.isBusy || robotInput?.isBusy == true || explorerInput.isBusy || shelfInput.isBusy || isShelfFileImporting || aiWorkSync.isImportingSelectedWork || aiWorkSync.exportWatch.activeImports > 0 }
    @Published private var undoRemovalIDs: [UUID] = []
    @Published private var undoScratchpadRemovalID: UUID?
    private var removalReturnWarning: (revision: UInt, message: AppStatusMessage)?
    @Published var route: BoardRoute = .inbox {
        didSet {
            if route != oldValue {
                captureNavigationRevision &+= 1
                closeAIWorkThread()
            }
            if route != .daily && route != .reminders { isDailyDropTargeted = false }
            if route != .weekly { weeklySearchActionsPresented = false }
        }
    }
    @Published var selectedDay = Date() {
        didSet { if selectedDay != oldValue { captureNavigationRevision &+= 1 } }
    }
    @Published var weekEndingDay = Date()
    @Published private(set) var customWeeklyDays: [Date]?
    @Published var weeklyExpansionDirection: WeeklyExpansionDirection = .right
    @Published var filter: CaptureFilter = .all {
        didSet {
            if filter != oldValue {
                captureNavigationRevision &+= 1
                resetSearchPosition()
            }
        }
    }
    @Published var searchBestMatches = true {
        didSet {
            guard searchBestMatches != oldValue, !searchBestMatches, let selected = searchSelectedResultID else { return }
            searchDateAnchor = searchDateGroups.first { $0.items.contains { $0.id == selected } }?.day ?? searchDateAnchor
        }
    }
    @Published var query = "" {
        didSet { if query != oldValue { resetSearchPosition() } }
    }
    @Published var searchProject: String? {
        didSet {
            let changed = searchProject != oldValue || searchUnfiledOnly
            searchUnfiledOnly = false
            if changed { resetSearchPosition() }
        }
    }
    @Published private(set) var searchUnfiledOnly = false
    @Published var searchSource: String? {
        didSet { if searchSource != oldValue { resetSearchPosition() } }
    }
    @Published var searchAIWorkFilter = AIWorkFilter() {
        didSet { if searchAIWorkFilter != oldValue { resetSearchPosition() } }
    }
    @Published private(set) var searchScope: CaptureSearchScope = .all {
        didSet { if searchScope != oldValue { resetSearchPosition() } }
    }
    @Published private(set) var searchDay = Date()
    @Published private(set) var searchWeekEndingDay = Date()
    @Published private(set) var searchRangeStartDay = Date()
    @Published private(set) var searchRangeEndDay = Date()
    @Published var weeklySearchActionsPresented = false
    @Published var settingsCategory: SettingsCategory = .aiTools
    @Published var selectedCapture: Capture?
    @Published private(set) var aiWorkThreadCaptureID: UUID?
    @Published private(set) var aiWorkThreadBackRequest: UInt = 0
    @Published var showingProjectManagement = false
    @Published private(set) var projectManagementBackRequest: UInt = 0
    @Published var managedProjectName: String?
    @Published var showingArchivedCards = false
    @Published var pendingCardManagement: CardManagementRequest?
    @Published var pendingRemoval: Capture?
    @Published var pendingScratchpadRemoval: WorkspaceScratchpad?
    @Published private(set) var removingCaptureID: UUID?
    @Published private(set) var captureLayoutRevision: UInt = 0
    @Published var status: AppStatusMessage? {
        didSet {
            if let status {
                notificationSource = .status
                notifications.present(status)
            } else if notificationSource == .status {
                notificationSource = nil
                notifications.dismiss()
            }
        }
    }
    let notifications = TransientMessagePresentation<AppStatusMessage>()
    private enum NotificationSource { case status, storeError }
    private var notificationSource: NotificationSource?
    var notificationMessage: AppStatusMessage? { notifications.visibleMessage }
    @Published var detailFocus: String?
    @Published var selectedDraft: CaptureDraft?
    @Published var dailyScrollID: CaptureFeedCardID?
    @Published var searchScrollID: UUID?
    /// The leftmost date currently presented by the chronological Search board.
    /// It is search-session state, so resizing and result-detail round trips do
    /// not jump back to the newest day.
    @Published var searchDateAnchor: String?
    /// Search result IDs are presentation IDs (for example capture:<UUID> and
    /// note:<project key>) because captures and scratchpads share one board.
    @Published var searchSelectedResultID: String?
    /// Resizing Search resolves its preview through the live store index, not
    /// a fresh archive scan and UUID string allocation for every saved card.
    var selectedSearchCapture: Capture? {
        guard let identity = searchSelectedResultID, identity.hasPrefix("capture:"),
              let id = UUID(uuidString: String(identity.dropFirst(8))),
              let capture = store.currentCapture(id: id), capture.deletedAt == nil else { return nil }
        return capture
    }
    /// Each date column retains its own vertical position while paging or
    /// opening a result. Values use the same presentation IDs as selection.
    @Published var searchColumnScrollIDs: [String: String] = [:]
    @Published var searchColumnViewports: [String: NavigationViewportAnchor] = [:]
    @Published var weeklyColumnViewports: [String: NavigationViewportAnchor] = [:]
    private(set) var searchPositionRevision: UInt = 0
    @Published private(set) var selectedSearchNote: WorkspaceScratchpad?
    @Published private(set) var expandedAutomaticHours: Set<AutomaticHourKey> = []
    @Published var isBoardVisible = false
    @Published private(set) var isTutorialPresented = false
    @Published var isDailyDropTargeted = false
    private(set) var captureNavigationRevision: UInt = 0
    @Published private(set) var capturePresentationRevision: UInt = 0
    private var attachmentReturnTaskID: UUID?
    var onDismiss: (() -> Void)?
    var onTaskCompleted: (() -> Void)?
    var onTaskTimerExpired: (([Capture]) -> Void)?
    weak var workspaceWindowSizing: (any WorkspaceWindowSizing)?
    var onToggleExpandedWindow: (() -> Void)?
    var onOpenExtendedCapture: ((Capture, CaptureDraft) -> Void)?
    var onCapturePreviewZoomChanged: ((UUID, CapturePreviewZoomChange) -> Void)?
    var onBoardDragStarted: ((CGPoint) -> Void)?
    var onBoardDragEnded: ((CGPoint) -> Void)?
    var onTutorialEscape: (() -> Bool)?
    var consumeFirstJobIntro: (() -> Bool)?
    private var origin: BoardRoute = .daily
    @Published private(set) var orbitSearchDestination: BoardRoute?
    private(set) var searchSessionRevision: UInt = 0
    private var nextSearchSessionRevision: UInt = 0
    private var searchReturnRoute: BoardRoute = .daily
    private var searchSessionEnded = false
    private var searchReturnFilter: CaptureFilter = .all
    private var searchReturnCreationRoute: BoardRoute = .inbox
    private var searchReturnAuxiliaryRoute: BoardRoute = .inbox
    private var searchReturnCaptureID: UUID?
    private struct SearchDetailContext {
        let captureID: UUID
        let origin: BoardRoute
        let attachmentReturnTaskID: UUID?
        let focus: String?
    }
    private var searchDetailContext: SearchDetailContext?
    private var creationReturnRoute: BoardRoute = .inbox
    private var auxiliaryReturnRoute: BoardRoute = .inbox
    private var drafts: [UUID: CaptureDraft] = [:]
    private var draftSubscriptions: [UUID: Set<AnyCancellable>] = [:]
    private var draftAccessOrder: [UUID] = []
    private static let cleanDraftCacheLimit = 100
    private struct CapturePreviewEntry {
        let primaryID: UUID
        let state: CaptureZoomState
        var storeRevision: UInt
    }
    private var capturePreviewZooms: [UUID: CapturePreviewEntry] = [:]
    private var capturePreviewZoomOrder: [UUID] = []

    /// Keep lightweight per-item reading state, never decoded originals. History
    /// restoration reuses it; an ordinary fresh card open explicitly starts Fit.
    func captureZoomState(for capture: Capture) -> CaptureZoomState {
        let id = capture.id
        let primary = CaptureCardPreviewPolicy.primaryReadingCapture(store: store, capture: capture)
        if var existing = capturePreviewZooms[id], existing.primaryID == primary.id,
           existing.state.allowsMagnification == primary.kind.supportsPreviewZoom {
            existing.storeRevision = captureStoreRevision
            capturePreviewZooms[id] = existing
            return existing.state
        }
        capturePreviewZooms[id]?.state.onUserZoom = nil
        let zoom = CaptureZoomState(settings: workspaceZoom, allowsMagnification: primary.kind.supportsPreviewZoom)
        zoom.onUserZoom = { [weak self, weak zoom] change in
            guard let self, let zoom, self.selectedCapture?.id == id,
                  self.activeCapturePreviewZoom === zoom else { return }
            self.onCapturePreviewZoomChanged?(id, change)
        }
        if capturePreviewZooms[id] == nil { capturePreviewZoomOrder.append(id) }
        capturePreviewZooms[id] = CapturePreviewEntry(primaryID: primary.id, state: zoom, storeRevision: captureStoreRevision)
        if capturePreviewZoomOrder.count > 100 {
            let evicted = capturePreviewZoomOrder.removeFirst()
            capturePreviewZooms.removeValue(forKey: evicted)?.state.onUserZoom = nil
        }
        return zoom
    }

    var activeCapturePreviewZoom: CaptureZoomState? {
        guard route == .detail, let capture = selectedCapture else { return nil }
        // Gesture updates are frequent. Resolve task attachments again only
        // after a store change could have replaced the displayed original.
        if let entry = capturePreviewZooms[capture.id], entry.storeRevision == captureStoreRevision {
            return entry.state
        }
        return captureZoomState(for: capture)
    }
    private var subscriptions = Set<AnyCancellable>()
    private var reminderServiceFeedback: (captureID: UUID, message: String?)?
    @Published private(set) var currentDayKey = CaptureCalendar.dayString(Date())
    private var boardTimeZone = TimeZone.current
    let captureTimelineCache = CaptureTimelineCache()
    @Published var timelineAIWorkFilter = AIWorkFilter()
    private var captureStoreRevision: UInt = 0
    let imageSearch: LocalImageSearchController?
    private var searchCacheKey: SearchCacheKey?
    private var searchCache: [SearchGroup] = []
    private var searchDateCacheKey: SearchDateCacheKey?
    private var searchDateCache: [SearchDateGroup] = []

    init(store: CaptureStore, previews: PreviewService, contentIndex: ContentIndexService? = nil,
         imageSearch: LocalImageSearchController? = nil,
         reminders: ReminderService,
         updates: SoftwareUpdateService? = nil, robotPlacement: RobotPlacementSettings? = nil,
         autoCapture: AutoCaptureService? = nil,
         captureClipboard: CaptureClipboardService? = nil,
         quickAccessSettings: QuickAccessSettings? = nil,
         workspaceZoom: WorkspaceZoomSettings? = nil,
         reMarkableSync: ReMarkableSyncController? = nil,
         aiWorkSync: AIWorkSyncController? = nil,
         manualInput: InputService? = nil,
         focusSessions: TaskFocusCoordinator? = nil,
         voiceRecordingDefaults: UserDefaults? = nil,
         voiceRecorder: VoiceAudioRecorder? = nil,
         folderOpener: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.imageSearch = imageSearch
        self.store = store
        self.previews = previews
        self.contentIndex = contentIndex
        self.reminders = reminders
        self.updates = updates ?? SoftwareUpdateService()
        self.robotPlacement = robotPlacement ?? RobotPlacementSettings(defaults: nil)
        self.autoCapture = autoCapture ?? AutoCaptureService(
            settings: AutoCaptureSettings(defaults: nil), input: InputService(store: store))
        self.captureClipboard = captureClipboard ?? CaptureClipboardService()
        self.quickAccessSettings = quickAccessSettings ?? QuickAccessSettings(defaults: nil)
        self.workspaceZoom = workspaceZoom ?? WorkspaceZoomSettings(defaults: nil)
        self.workspace = store.workspace
        self.clipboardRetention = ClipboardRetentionService(store: store, workspace: self.workspace)
        self.focusSessions = focusSessions ?? TaskFocusCoordinator(store: store)
        self.voiceTranscription = VoiceTranscriptionController(store: store)
        self.voiceRecording = VoiceRecordingCoordinator(store: store, transcription: voiceTranscription,
                                                       recorder: voiceRecorder, defaults: voiceRecordingDefaults)
        self.aiWorkSync = aiWorkSync ?? AIWorkSyncController(store: store)
        self.reMarkableSync = reMarkableSync ?? ReMarkableSyncController(store: store)
        self.draftArchive = DraftArchive(root: store.root)
        self.libraryProjectStorage = self.workspace.selectedProject
        self.manualInput = manualInput ?? InputService(store: store)
        self.folderOpener = folderOpener
        self.aiWorkSync.$isImportingSelectedWork.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        self.aiWorkSync.exportWatch.isProjectAvailable = { [weak self] name in
            guard let self, !workspace.isProjectArchived(name) else { return false }
            return workspace.allProjectNames.contains(name) || store.captures.contains { $0.projectName == name }
        }
        self.aiWorkSync.exportWatch.$activeImports.map { $0 > 0 }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        // Elapsed time and model progress are observed only by their own views;
        // the workspace/robot need state transitions, not periodic redraws.
        voiceRecording.$phase.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        voiceRecording.onSaved = { [weak self] capture in
            self?.status = AppStatusMessage(text: capture.isTask ? "Voice task saved locally." : "Voice caption saved locally.", severity: .success)
        }
        self.clipboardRetention.additionalProtectedCaptureIDs = { [weak self] in
            guard let self else { return [] }
            return Set(self.drafts.compactMap { $0.value.hasRecoverableEdits ? $0.key : nil })
        }
        self.clipboardRetention.onWillTrash = { [weak previews, weak contentIndex] capture in
            await previews?.cancel(for: capture.id)
            await contentIndex?.cancel(for: capture.id)
        }
        self.focusSessions.onExpired = { [weak self] captures in
            guard let self else { return }
            for capture in captures { self.drafts[capture.id]?.adoptImmediateTiming(from: capture, schedule: false, duration: false) }
            if self.isBoardVisible {
                self.status = AppStatusMessage(text: captures.count == 1 ? "Time’s up. Your task stays open." : "\(captures.count) focus sessions finished. Tasks stay open.", severity: .success)
            }
            self.onTaskTimerExpired?(captures)
        }
        self.focusSessions.onFailure = { [weak self] message in self?.reportFailure(message) }
        restoreDrafts()
        $newNoteText.combineLatest($newNoteDestination).dropFirst()
            .handleEvents(receiveOutput: { [weak self] _ in self?.hasPendingDraftPersistence = true })
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.flushPendingDraftsForWindowInteraction() }.store(in: &subscriptions)
        newTaskDraft.objectWillChange
            .handleEvents(receiveOutput: { [weak self] _ in self?.hasPendingDraftPersistence = true })
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.flushPendingDraftsForWindowInteraction() }.store(in: &subscriptions)
        workspace.$pendingScratchpadNotes.dropFirst()
            .removeDuplicates()
            .handleEvents(receiveOutput: { [weak self] _ in self?.hasPendingDraftPersistence = true })
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.flushPendingDraftsForWindowInteraction() }.store(in: &subscriptions)
        self.aiWorkSync.onSelectedActivity = { [weak self] captures, acceptedAt in
            if let first = captures.first, first.aiWork != nil {
                self?.recordAgentAction(first, kind: .imported, at: acceptedAt)
            } else {
                self?.recordManualFiles(captures, at: acceptedAt)
            }
        }
        self.manualInput.onBusy = { [weak self] _ in self?.objectWillChange.send() }
        notifications.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        store.$error.sink { [weak self] error in
            guard let self else { return }
            if let error {
                self.notificationSource = .storeError
                self.notifications.present(AppStatusMessage(text: error, severity: .error))
            } else if self.notificationSource == .storeError {
                self.notificationSource = nil
                self.notifications.dismiss()
            }
        }.store(in: &subscriptions)
        if let imageSearch {
            Publishers.CombineLatest3(imageSearch.$revision, imageSearch.$ready, imageSearch.$requestRevision).dropFirst().sink { [weak self] _ in
                self?.searchCacheKey = nil; self?.searchDateCacheKey = nil; self?.objectWillChange.send()
            }.store(in: &subscriptions)
        }
        store.objectWillChange.sink { [weak self] _ in
            self?.captureTimelineCache.invalidate()
            self?.captureStoreRevision &+= 1
            self?.imageSearch?.reconcile { [weak self] in Set(self?.store.captures.filter { $0.deletedAt == nil }.map(\.id) ?? []) }
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        workspace.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        contentIndex?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        reminders.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        self.autoCapture.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        self.autoCapture.settings.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        newTaskDraft.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        // Navigation availability changes at gesture boundaries. Typography
        // ticks are observed by the workspace environment itself; forwarding
        // each tick here rebuilds every unrelated AppState observer while a
        // coupled native resize is measuring its table rows.
        self.workspaceZoom.$isInteracting.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        workspace.$snapshot.map(\.activeProjectShortcuts).removeDuplicates()
            .sink { [weak quickAccessSettings = self.quickAccessSettings] in quickAccessSettings?.updateProjectBindings($0) }
            .store(in: &subscriptions)
        self.quickAccessSettings.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
    }

    var desktopLayoutInputs: DesktopLayoutInputs {
        let timeline = route == .daily || route == .weekly || route == .reminders
        // A persisted attachment change can replace the active detail reader
        // and must reconcile its temporary zoom-coupled window geometry.
        let captureDependent = timeline || route == .detail
        return DesktopLayoutInputs(route: route, filter: filter, project: libraryProject,
            unfiledOnly: workspace.explorerUnfiledOnly,
            expandedHours: route == .daily ? expandedAutomaticHours : [],
            quietMode: quickAccessSettings.quietMode,
            dates: route == .weekly ? weeklyDays : [selectedDay], currentDay: currentDayKey,
            captureRevision: captureDependent ? captureStoreRevision : 0,
            visibilityRevision: timeline ? workspace.cardVisibilityRevision : 0,
            layoutRevision: captureDependent ? captureLayoutRevision : 0,
            selectedCaptureID: route == .detail ? selectedCapture?.id : nil,
            timelineFilter: timelineAIWorkFilter, notificationVisible: notificationMessage != nil,
            composerReminderEnabled: route == .newTask && newTaskDraft.reminderEnabled,
            taskScope: route == .reminders ? todayPlanningScope : "",
            zoomInteracting: workspaceZoom.isInteracting)
    }

    var dayKey: String { CaptureCalendar.dayString(selectedDay) }

    func dismissNotification() { notifications.dismiss() }

    func shutdownNotificationPresentation() {
        notifications.shutdown()
        reminders.shutdownPresentation()
        clipboardRetention.feedback.shutdown()
        for draft in drafts.values { draft.feedback.shutdown() }
    }

    /// Marking happens before debounce, so native drag/resize can protect the
    /// latest edits without waiting for another run-loop turn. The same gate
    /// lets an already queued debounce skip a completed interaction flush.
    func flushPendingDraftsForWindowInteraction() {
        guard hasPendingDraftPersistence else { return }
        persistDrafts()
    }

    func persistDrafts() {
        trimCleanDrafts()
        var snapshot = DraftArchiveSnapshot()
        snapshot.note = newNoteText
        snapshot.noteDestination = newNoteDestination
        let pendingNotes = workspace.pendingScratchpadNotes
        snapshot.pendingScratchpads = pendingNotes.isEmpty ? nil : workspace.pendingScratchpads
        snapshot.pendingScratchpadNotes = pendingNotes.isEmpty ? nil : pendingNotes
        snapshot.task = ComposerSnapshot(text: newTaskDraft.text, planning: newTaskDraft.planning,
            reminderEnabled: newTaskDraft.reminderEnabled, reminderMode: newTaskDraft.reminderMode.rawValue,
            countdownHours: newTaskDraft.countdownHours, countdownMinutes: newTaskDraft.countdownMinutes,
            reminderDate: newTaskDraft.reminderDate,
            destination: newTaskDraft.destination ?? ComposerDestination(projectName: composerProjectContext),
            pendingChecklistText: newTaskDraft.pendingChecklistText,
            projectWasChosen: newTaskDraft.projectWasChosen)
        snapshot.details = drafts.compactMap { id, draft in
            guard draft.hasRecoverableEdits else { return nil }
            return DetailDraftSnapshot(captureID: id, title: draft.hasTitleChanges ? draft.title : nil,
                committedTitle: draft.hasTitleChanges ? draft.committedTitleForRecovery : nil,
                comment: draft.comment, planning: draft.planning,
                committedPlanning: draft.committedPlanningForRecovery,
                committedReminderRevision: draft.committedReminderRevisionForRecovery,
                reminderEnabled: draft.reminderEnabled, reminderMode: draft.reminderMode.rawValue,
                countdownHours: draft.countdownHours, countdownMinutes: draft.countdownMinutes, reminderDate: draft.reminderDate,
                commentComposer: draft.commentComposer, editingCommentID: draft.editingCommentID,
                pendingChecklistText: draft.pendingChecklistText)
        }
        do {
            try draftArchive.save(snapshot)
            hasPendingDraftPersistence = false
            draftPersistenceError = nil
        } catch {
            hasPendingDraftPersistence = true
            draftPersistenceError = "Drafts are still in memory. \(error.localizedDescription)"
        }
    }

    private func restoreDrafts() {
        guard let snapshot = draftArchive.load() else { draftPersistenceError = draftArchive.recoveryError; return }
        // Current sidecars include the full draft with its edit date. Only
        // pass the plain entry on its own when recovering a legacy draft.
        workspace.restorePendingScratchpads((snapshot.pendingScratchpads ?? [:]).filter {
            snapshot.pendingScratchpadNotes?[$0.key] == nil
        })
        workspace.restorePendingScratchpadNotes(snapshot.pendingScratchpadNotes ?? [:])
        // Older recovery files followed the selected Workspace project. Keep
        // that destination on migration and disclose it in the composer.
        newNoteDestination = snapshot.note.isEmpty ? nil :
            recoveringComposerDestination(snapshot.noteDestination)
        newNoteText = snapshot.note
        newTaskDraft.destination = recoveringComposerDestination(snapshot.task.destination)
        newTaskDraft.projectWasChosen = snapshot.task.projectWasChosen ?? false
        newTaskDraft.text = snapshot.task.text
        newTaskDraft.planning = snapshot.task.planning
        newTaskDraft.pendingChecklistText = snapshot.task.pendingChecklistText ?? ""
        newTaskDraft.reminderEnabled = snapshot.task.reminderEnabled
        newTaskDraft.reminderMode = ReminderScheduleMode(rawValue: snapshot.task.reminderMode) ?? .date
        newTaskDraft.countdownHours = snapshot.task.countdownHours
        newTaskDraft.countdownMinutes = snapshot.task.countdownMinutes
        newTaskDraft.reminderDate = snapshot.task.reminderDate
        // An inherited destination alone is not an authored draft; an explicit
        // choice is retained even when the user has not entered text yet.
        if !newTaskDraft.hasChanges { newTaskDraft.destination = nil }
        for saved in snapshot.details {
            guard let capture = store.captures.first(where: { $0.id == saved.captureID }) else { continue }
            let draft = CaptureDraft(capture: capture)
            if let proposed = saved.title {
                // Legacy sidecars included every displayed title; only tasks were editable.
                // A newer authored title wins over an older pending rename.
                if let baseline = saved.committedTitle {
                    if baseline == capture.title || (!capture.hasCustomTitle && !capture.isTask) {
                        draft.setCaptionTitleInput(proposed, for: capture)
                    }
                } else if capture.isTask { draft.title = proposed }
            }
            draft.comment = saved.comment
            draft.commentComposer = saved.commentComposer ?? ""
            draft.editingCommentID = saved.editingCommentID
            draft.pendingChecklistText = saved.pendingChecklistText ?? ""
            draft.restorePlanning(saved.planning, baseline: saved.committedPlanning, from: capture)
            // Clear and Snooze commit before the debounced draft sidecar. A
            // stale sidecar must not turn that successful action back into an
            // unsaved reminder edit. Legacy drafts retain their pending values.
            if saved.committedReminderRevision == nil || saved.committedReminderRevision == capture.reminderRevision {
                draft.reminderEnabled = saved.reminderEnabled
                draft.reminderMode = ReminderScheduleMode(rawValue: saved.reminderMode) ?? .date
                draft.countdownHours = saved.countdownHours; draft.countdownMinutes = saved.countdownMinutes
                draft.reminderDate = saved.reminderDate
            }
            drafts[saved.captureID] = draft
            draftAccessOrder.append(saved.captureID)
            observeDraft(draft, id: saved.captureID)
        }
    }

    private func recoveringComposerDestination(_ saved: ComposerDestination?) -> ComposerDestination {
        let destination = saved ?? ComposerDestination(projectName: libraryProject)
        if let project = destination.projectName, workspace.snapshot.projectDeletionDates?[project] != nil,
           !allProjectNames.contains(project) {
            return ComposerDestination(projectName: nil)
        }
        return destination
    }

    private func observeDraft(_ draft: CaptureDraft, id: UUID) {
        var observers = Set<AnyCancellable>()
        draft.objectWillChange.sink { [weak self, weak draft] _ in
            guard let self, let draft, let id = self.lastConvertedCaptureID,
                  self.drafts[id] === draft else { return }
            self.objectWillChange.send()
        }.store(in: &observers)
        draft.objectWillChange
            .handleEvents(receiveOutput: { [weak self] _ in self?.hasPendingDraftPersistence = true })
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.flushPendingDraftsForWindowInteraction() }.store(in: &observers)
        draftSubscriptions[id] = observers
    }

    private func touchDraft(_ id: UUID) {
        guard draftAccessOrder.last != id else { return }
        draftAccessOrder.removeAll { $0 == id }
        draftAccessOrder.append(id)
    }

    private func retireDraft(_ id: UUID) {
        // A removed publisher must not leave a debounce or subscription alive
        // for the rest of the application session.
        draftSubscriptions.removeValue(forKey: id)
        drafts[id]?.feedback.shutdown()
        drafts.removeValue(forKey: id)
        draftAccessOrder.removeAll { $0 == id }
    }

    /// A soft limit retires only disposable clean editors. Authored work,
    /// history and independently retained editors may exceed the cache limit.
    private func trimCleanDrafts() {
        guard drafts.count > Self.cleanDraftCacheLimit else { return }
        var protected = Set(navigationHistory.entries.compactMap(\.selectedCaptureID))
        for id in [selectedCapture?.id, workspace.selectedCaptureID,
                   taskPaneSelectionID, lastConvertedCaptureID] {
            if let id { protected.insert(id) }
        }
        for id in draftAccessOrder where drafts.count > Self.cleanDraftCacheLimit {
            guard !protected.contains(id), drafts[id]?.hasRecoverableEdits == false,
                  drafts[id]?.hasUnresolvedValidation == false,
                  // Do not bind the draft to a local reference before this
                  // check. Task panes and extended editors retain their draft
                  // independently; dropping its observers would lose edits.
                  isKnownUniquelyReferenced(&drafts[id]) else { continue }
            retireDraft(id)
        }
    }
    var activeCaptures: [Capture] {
        let visibility = CardArchiveVisibility(workspace: workspace, records: store.captures)
        return store.captures.filter { $0.showsWorkspaceCard && !visibility.isArchived($0) }
    }
    var activeCaptions: [Capture] { activeCaptures.filter { !$0.isTask } }
    /// Search and navigation history can carry a Tasks filter onto Captions.
    var captionFilter: CaptureFilter { filter == .tasks ? .all : filter }
    var inboxCaptions: [Capture] {
        capturesInSelectedProject(activeCaptions).filter {
            $0.parentTaskID == nil && !$0.isCompleted
            && !workspace.processedInboxIDs.contains($0.id)
            && captionFilter.includes($0) && timelineAIWorkFilter.matches($0)
        }.sorted { $0.capturedAt > $1.capturedAt }
    }
    var dailyCaptures: [Capture] { captures(for: selectedDay) }
    var weeklyDays: [Date] {
        customWeeklyDays ?? WeeklyDateSelection.trailingWeek(ending: weekEndingDay)
    }
    var isCustomWeekSelection: Bool { customWeeklyDays != nil }
    /// Keep the selected calendar range intact while showing only receipt
    /// dates with matching cards. Task carryover never changes receipt history.
    var weeklyVisibleDays: [Date] { weeklyCaptureSnapshot.visibleDays.map(\.date) }
    var weeklyActiveDays: [Date] { weeklyCaptureSnapshot.activeDays }

    func allCaptures(for day: Date) -> [Capture] {
        let key = CaptureCalendar.dayString(day)
        return activeCaptures.filter {
            $0.captureDay == key || isTaskAtTop($0, dayKey: key)
        }.sorted {
            let lhsAtTop = isTaskAtTop($0, dayKey: key), rhsAtTop = isTaskAtTop($1, dayKey: key)
            if lhsAtTop != rhsAtTop { return lhsAtTop }
            return $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt
        }
    }
    func captures(for day: Date) -> [Capture] { allCaptures(for: day).filter { filter.includes($0) } }
    var allCapturesForDay: [Capture] { allCaptures(for: selectedDay) }
    func isTaskAtTop(_ capture: Capture) -> Bool {
        isTaskAtTop(capture, on: selectedDay)
    }
    func isTaskAtTop(_ capture: Capture, on day: Date) -> Bool {
        isTaskAtTop(capture, dayKey: CaptureCalendar.dayString(day))
    }
    private func isTaskAtTop(_ capture: Capture, dayKey: String) -> Bool {
        guard capture.isTask, !capture.isCompleted, capture.captureDay <= dayKey else { return false }
        if let reminder = capture.reminderAt {
            // Match the local day shown by the reminder label, including tasks
            // created on that day. A reminder replaces automatic daily carryover.
            return CaptureCalendar.dayString(reminder) == dayKey
        }
        return capture.captureDay < dayKey
    }

    func refreshCurrentDay(at now: Date = Date()) {
        let zone = TimeZone.current
        let nextDay = CaptureCalendar.dayString(now, timeZone: zone)
        guard nextDay != currentDayKey || zone != boardTimeZone else { return }
        let zoneChange = BoardCalendarZoneChange(from: boardTimeZone, to: zone, now: now)
        let selectedKey = CaptureCalendar.dayString(selectedDay, timeZone: boardTimeZone)
        let endingKey = CaptureCalendar.dayString(weekEndingDay, timeZone: boardTimeZone)
        if selectedKey == currentDayKey || selectedKey > nextDay {
            selectedDay = now
            if selectedKey != nextDay { dailyScrollID = nil }
        } else if let zoneChange {
            selectedDay = zoneChange.day(selectedDay)
        }
        if let customWeeklyDays {
            if let zoneChange {
                let days = zoneChange.days(customWeeklyDays)
                self.customWeeklyDays = days
                if let last = days.last { weekEndingDay = last }
            }
        } else if endingKey == currentDayKey || endingKey > nextDay {
            weekEndingDay = now
        } else if let zoneChange {
            weekEndingDay = zoneChange.day(weekEndingDay)
        }
        if let zoneChange { navigationHistory.rebaseBoardDays(for: zoneChange) }
        boardTimeZone = zone
        if nextDay != currentDayKey { currentDayKey = nextDay }
    }

    /// Results may change without user intent while extraction or capture
    /// indexing finishes. Only a changed query or refinement calls this helper;
    /// store revisions deliberately leave the user's board position intact.
    private func resetSearchPosition() {
        searchPositionRevision &+= 1
        searchDateAnchor = nil
        searchSelectedResultID = nil
        searchColumnScrollIDs.removeAll(keepingCapacity: true)
        searchColumnViewports.removeAll(keepingCapacity: true)
        searchScrollID = nil
    }

    private var currentSearchCacheKey: SearchCacheKey {
        SearchCacheKey(query: query + "\u{0}" + CaptureCalendar.dayString(Date()), filter: filter, scope: searchScope, context: showSearchContext,
                       project: searchProject, unfiledOnly: searchUnfiledOnly,
                       source: searchSource, aiWork: searchAIWorkFilter, timeZoneIdentifier: TimeZone.current.identifier,
                       revision: captureStoreRevision, snippetRevision: workspace.snippetSearchRevision)
    }

    private var parsedSearchKey = ""
    private var parsedSearchValue: SmartSearchQuery?
    var smartSearch: SmartSearchQuery {
        let key = query + "-" + String(captureStoreRevision) + "-" + CaptureCalendar.dayString(Date()) + "-" + TimeZone.current.identifier
        if key == parsedSearchKey, let value = parsedSearchValue { return value }
        let value = SmartSearchQuery(query, projects: Array(Set(store.captures.compactMap(\.projectName))))
        parsedSearchKey = key; parsedSearchValue = value
        return value
    }
    var imageSearchRequestKey: String {
        query + "-" + String(captureStoreRevision) + "-" + String(imageSearch?.enabled ?? false) + "-" + String(imageSearch?.ready ?? false) + "-" + String(imageSearch?.requestRevision ?? 0)
    }
    var imageSearchItems: [LocalImageSearchItem] {
        guard imageSearch?.enabled == true else { return [] }
        return store.captures.compactMap { capture in
            guard capture.deletedAt == nil, CaptureFilter.images.includes(capture),
                  let file = CapturePreviewFileReference.original(store: store, capture: capture) else { return nil }
            return LocalImageSearchItem(id: capture.id, file: file)
        }
    }
    var searchHighlightTerms: [String] { smartSearch.matchingTerms }
    var rankedSearchItems: [SearchDateItem] {
        let terms = searchHighlightTerms
        func score(_ item: SearchDateItem) -> Double {
            switch item {
            case .capture(let entry): return SmartSearchRanking.relevanceScore(
                metadataScore: SmartSearchRanking.score(title: entry.capture.title, filename: entry.capture.originalFilename ?? "", terms: terms),
                visualSimilarity: entry.isVisualMatch ? (imageSearch?.hits[entry.id] ?? 0) : nil)
            case .note(let note): return SmartSearchRanking.relevanceScore(metadataScore:
                SmartSearchRanking.score(title: note.projectName ?? "Notes", filename: "", terms: terms))
            }
        }
        return searchDateGroups.flatMap(\.items).filter(\.isMatch).map { ($0, score($0)) }.sorted { leftPair, rightPair in
            let (left, a) = leftPair, (right, b) = rightPair
            return a == b ? (left.timestamp == right.timestamp ? left.id < right.id : left.timestamp > right.timestamp) : a > b
        }.map(\.0)
    }
    var searchSpellingSuggestion: String? {
        guard !query.isEmpty, searchDateGroups.isEmpty, smartSearch.facets.isEmpty else { return nil }
        return SmartSearchRanking.suggestion(terms: searchHighlightTerms,
            vocabulary: store.captures.filter { $0.deletedAt == nil }.prefix(4_000).map { $0.title + " " + ($0.originalFilename ?? "") })
    }

    var searchGroups: [SearchGroup] {
        let key = currentSearchCacheKey
        if searchCacheKey == key { return searchCache }
        let parsed = smartSearch
        let capturesByID = Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, $0) })
        // A task owns its attachments' project. Resolve against the live parent
        // rather than trusting a child's organization snapshot after a move.
        let effectiveProjects = Dictionary(uniqueKeysWithValues: store.captures.map { capture in
            let parent = capture.parentTaskID.flatMap { capturesByID[$0] }
            let project = parent?.isTask == true ? parent?.projectName : capture.projectName
            return (capture.id, project ?? "")
        })
        let eligible = store.captures.filter { capture in
            let project = effectiveProjects[capture.id] ?? ""
            return capture.showsWorkspaceCard && (searchProject == nil || project == searchProject)
                && (parsed.project == nil || project == parsed.project)
                && (parsed.type?.includes(capture) ?? true) && parsed.date.includes(captureDay: capture.captureDay)
                && (!searchUnfiledOnly || project.isEmpty)
                && (searchSource == nil || WorkspaceQuery.sourceName(capture) == searchSource)
                && searchAIWorkFilter.matches(capture)
        }
        var groups = CaptureSearch.groups(captures: eligible, query: query, filter: filter,
                             scope: searchScope, includeContext: showSearchContext,
                             includeEmptyQuery: true,
                             additionalText: Dictionary(workspace.snapshot.snippetNames.compactMap {
                                 guard let id = UUID(uuidString: $0.key) else { return nil }; return (id, $0.value)
                             }, uniquingKeysWith: { first, _ in first }),
                             effectiveProjectNames: effectiveProjects, terms: parsed.matchingTerms)
        if let imageSearch, imageSearch.enabled, imageSearch.matchedQuery == parsed.matchingTerms.joined(separator: " "), !parsed.matchingTerms.isEmpty {
            let existing = Set(groups.flatMap(\.entries).filter(\.isMatch).map(\.id))
            let visual = eligible.filter { $0.deletedAt == nil && !existing.contains($0.id) && imageSearch.hits[$0.id] != nil
                && filter.includes($0) && searchScope.includes(captureDay: $0.captureDay) }
            var entries = Dictionary(uniqueKeysWithValues: groups.map { ($0.day, $0.entries) })
            for capture in visual {
                // An adjacent context card can become a visual hit without duplicating its identity.
                entries[capture.captureDay, default: []].removeAll { $0.id == capture.id }
                entries[capture.captureDay, default: []].append(SearchEntry(capture: capture, isMatch: true,
                    indexedTextMatch: nil, isVisualMatch: true))
            }
            groups = entries.keys.sorted(by: >).map { SearchGroup(day: $0, entries: entries[$0]!.sorted {
                $0.capture.capturedAt == $1.capture.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capture.capturedAt < $1.capture.capturedAt
            }) }
        }
        searchCacheKey = key
        searchCache = groups
        return groups
    }

    /// Captures and project scratchpads share the chronological Search board.
    /// The model keeps notes on their edited day and captures on their immutable
    /// receipt day while preserving match/context semantics.
    var searchDateGroups: [SearchDateGroup] {
        let captureGroups = searchGroups
        let key = SearchDateCacheKey(captures: currentSearchCacheKey, noteRevision: workspace.noteSearchRevision)
        if searchDateCacheKey == key { return searchDateCache }
        let groups = SearchDateBoard.groups(captureGroups: captureGroups, notes: searchScratchpads,
                                            includeContext: showSearchContext)
        searchDateCacheKey = key
        searchDateCache = groups
        return groups
    }

    var searchScratchpads: [WorkspaceScratchpad] {
        let parsed = smartSearch
        let words = parsed.matchingTerms
        guard parsed.type == nil || parsed.type == .text else { return [] }
        guard searchSource == nil, !searchAIWorkFilter.isActive, filter == .all || filter == .text else { return [] }
        return workspace.scratchpads.filter { note in
            guard (searchProject == nil || note.projectName == searchProject),
                  (parsed.project == nil || note.projectName == parsed.project),
                  parsed.date.includes(captureDay: CaptureCalendar.dayString(note.updatedAt)),
                  !searchUnfiledOnly || note.projectName == nil,
                  searchScope.includes(captureDay: CaptureCalendar.dayString(note.updatedAt)) else { return false }
            guard !words.isEmpty else { return true }
            let searchableText = CaptureSearch.normalized(note.text + " " + (note.projectName ?? ""))
            return words.allSatisfy { searchableText.contains($0) }
        }
    }
    var searchScopeTitle: String {
        switch searchScope {
        case .all:
            return "All dates"
        case .day(let day):
            return prettyDay(day)
        case .week(let days):
            let ordered = days.sorted()
            guard let first = ordered.first, let last = ordered.last else { return "Selected week" }
            if first == last { return prettyDay(first) }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            if let start = TaskPlanningPolicy.date(for: first, calendar: calendar),
               let end = TaskPlanningPolicy.date(for: last, calendar: calendar),
               calendar.dateComponents([.day], from: start, to: end).day != ordered.count - 1 {
                return "\(ordered.count) selected days"
            }
            return "\(prettyDay(first, includeWeekday: false))–\(prettyDay(last, includeWeekday: false))"
        case .range(let start, let end):
            let first = min(start, end), last = max(start, end)
            if first == last { return prettyDay(first) }
            return "\(prettyDay(first, includeWeekday: false))–\(prettyDay(last, includeWeekday: false))"
        }
    }

    /// The day used by Weekly's day-scoped Search and Export actions. Keep a
    /// preserved in-range selection; after range navigation, fall back to the
    /// visible week end so the action never silently targets an off-screen day.
    var weeklyActionDay: Date {
        let selectedKey = CaptureCalendar.dayString(selectedDay)
        return weeklyDays.first(where: { CaptureCalendar.dayString($0) == selectedKey })
            ?? weeklyDays.last
            ?? weekEndingDay
    }
    var hasUnsavedDrafts: Bool {
        workspace.hasUnsavedChanges || !newNoteText.isEmpty || newTaskDraft.hasChanges || drafts.values.contains { $0.hasRecoverableEdits }
    }

    /// Active receipts keep their original capture date, independent of task
    /// scheduling and the filters on other workspaces.
    func receiptCaptures(for day: Date) -> [Capture] {
        receiptCaptures(dayKey: CaptureCalendar.dayString(day))
    }
    private func receiptCaptures(dayKey key: String) -> [Capture] {
        return activeCaptures.filter { $0.captureDay == key }
            .sorted { $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt }
    }
    var currentTodayCaptures: [Capture] { receiptCaptures(dayKey: currentDayKey) }
    static func todayReceiptItemID(_ id: UUID) -> String { "today-receipt:" + id.uuidString }
    var todayTimelineCaptures: [Capture] { dailyCaptureSnapshot.captures }
    var allProjectNames: [String] {
        let byID = Dictionary(uniqueKeysWithValues: store.captures.map { ($0.id, $0) })
        let names = store.captures.compactMap { capture -> String? in
            if let parent = capture.parentTaskID.flatMap({ byID[$0] }) { return parent.projectName }
            return capture.projectName
        }
        let namesInWorkspace = workspace.snapshot.scratchpads.values.compactMap(\.projectName)
        return workspace.snapshot.orderedProjectNames(Set(names).union(namesInWorkspace))
    }
    var projectNames: [String] { allProjectNames.filter { !workspace.isProjectArchived($0) } }
    var libraryCaptures: [Capture] {
        activeCaptures.filter {
            $0.parentTaskID == nil && (libraryProject == nil || $0.projectName == libraryProject)
                && (!libraryPinnedOnly || $0.isPinned) && filter.includes($0)
        }.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt
        }
    }
    var followUpCaptures: [Capture] {
        activeCaptures.filter { ($0.isTask && !$0.isCompleted) || ($0.reminderAt != nil && !($0.isTask && $0.isCompleted)) }
            .sorted {
                let lhs = $0.reminderAt ?? .distantFuture, rhs = $1.reminderAt ?? .distantFuture
                if lhs != rhs { return lhs < rhs }
                return $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt > $1.capturedAt
            }
    }
    var canUndoRemoval: Bool {
        if let id = undoScratchpadRemovalID { return workspace.canRestoreDeletedScratchpad(id: id) }
        return store.trashedCaptures.contains { undoRemovalIDs.contains($0.id) }
    }

    func setTutorialPresented(_ presented: Bool) { isTutorialPresented = presented }

    func openLibrary() { navigate(to: .library) }

    /// The Projects tab is a way back to the lobby, including from saved Notes
    /// and a project's Contents. History can still restore those exact views.
    func openProjects() {
        guard !isNavigationBlocked,
              route != .library || workspace.mode != .collection || !workspace.showsOrbitProjectBoard else { return }
        beginNavigation(); defer { endNavigation() }
        workspace.mode = .collection
        guard workspace.mode == .collection else { return }
        workspace.showsOrbitProjectBoard = true
        route = .library
    }

    func openInbox() { navigate(to: .inbox) }
    func showTrash() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        if !returnRouteChain(from: route).contains(where: { $0 == .settings || $0 == .trash }) { auxiliaryReturnRoute = route }
        route = .trash
    }

    func openDaily() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        refreshCurrentDay()
        selectedDay = Date()
        filter = .all
        dailyScrollID = nil
        route = .daily
    }

    func openWeekly() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        if customWeeklyDays == nil { weekEndingDay = min(selectedDay, Date()) }
        route = .weekly
    }

    var timelineMode: BoardTimelineMode { route == .weekly ? .weekly : .daily }

    /// Inbox owns capture triage and both calendar presentations. Keep the
    /// routes distinct so search, detail return paths and window sizing survive.
    var isInboxRoute: Bool { route == .inbox || route == .daily || route == .weekly }

    /// Search, editors and Settings retain the originating tab's highlight.
    /// The same three tab buttons stay mounted while their content changes.
    var primaryBoardRoute: BoardRoute {
        let chain = returnRouteChain(from: route)
        let context = chain.contains(.search) ? [searchPresentationRoute] : chain
        if context.contains(.library) { return .library }
        if context.contains(.reminders) { return .reminders }
        return .inbox
    }

    /// Keep Search attached to the workspace that opened it, including after
    /// a result replaces the live detail, composer or Settings return slots.
    var searchPresentationRoute: BoardRoute {
        var visited: [BoardRoute] = []
        var current = searchReturnRoute
        while !visited.contains(current) {
            visited.append(current)
            switch current {
            case .detail: current = searchDetailContext?.origin ?? .inbox
            case .newTask, .newNote: current = searchReturnCreationRoute
            case .settings, .trash: current = searchReturnAuxiliaryRoute
            case .search, .searchNote: return .inbox
            default: return current
            }
        }
        return .inbox
    }

    /// Search retains its independent project refinement through detail,
    /// notes, Settings and composers until the user returns to a primary tab.
    var usesSearchProjectContext: Bool { returnRouteChain(from: route).contains(.search) }

    func selectTimelineMode(_ mode: BoardTimelineMode) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        switch (route, mode) {
        case (.inbox, .weekly), (.daily, .weekly):
            openWeekly()
        case (.inbox, .daily), (.weekly, .daily):
            route = .daily
        default:
            break
        }
    }

    func selectWeeklyDay(_ day: Date) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        selectedDay = min(day, Date())
        dailyScrollID = nil
        route = .daily
    }

    func selectWeeklyActionDay(_ day: Date) {
        let key = CaptureCalendar.dayString(day)
        guard let selected = weeklyDays.first(where: { CaptureCalendar.dayString($0) == key }) else { return }
        selectedDay = selected
    }

    func setWeekEndingDay(_ day: Date) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        customWeeklyDays = nil
        weekEndingDay = min(day, Date())
    }

    /// Apply the picker atomically. A rejected empty, oversized or future
    /// selection leaves the existing board and its scroll context untouched.
    @discardableResult
    func setWeeklyDays(_ days: [Date]) -> Bool {
        guard !isNavigationBlocked else { return false }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented, let selection = WeeklyDateSelection(days: days),
              let last = selection.days.last else { return false }
        customWeeklyDays = selection.days
        weekEndingDay = last
        return true
    }

    func moveWeek(_ amount: Int) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        if let days = customWeeklyDays {
            guard let selection = WeeklyDateSelection(days: days),
                  let shifted = selection.shifted(weeks: amount) else { return }
            customWeeklyDays = shifted.days
            if let last = shifted.days.last { weekEndingDay = last }
            return
        }
        let delta = amount.multipliedReportingOverflow(by: 7)
        guard !delta.overflow,
              let end = Calendar.current.date(byAdding: .day, value: delta.partialValue, to: weekEndingDay) else { return }
        setWeekEndingDay(end)
    }

    func showCurrentWeek() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        refreshCurrentDay()
        let today = Date()
        selectedDay = today
        customWeeklyDays = nil
        weekEndingDay = today
        route = .weekly
    }

    /// Follow existing return slots without looping if an older route was
    /// already replaced. Search remains one session across temporary pages.
    private func returnRouteChain(from start: BoardRoute) -> [BoardRoute] {
        var visited: [BoardRoute] = []
        var current = start
        while !visited.contains(current) {
            visited.append(current)
            switch current {
            case .detail: current = origin
            case .searchNote: current = .search
            case .settings, .trash: current = auxiliaryReturnRoute
            case .newTask, .newNote: current = creationReturnRoute
            default: return visited
            }
        }
        return visited
    }

    func openSearch() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        // Returning to Search from a result is part of the same search session.
        // Keep the original working context instead of creating a detail/search loop.
        // This also applies to composers and auxiliary pages over that result.
        let returnChain = returnRouteChain(from: route)
        if searchSessionEnded || !returnChain.contains(.search) {
            nextSearchSessionRevision &+= 1
            searchSessionRevision = nextSearchSessionRevision
            if !returnChain.contains(.search) {
                searchReturnRoute = route
                searchReturnFilter = filter
                searchReturnCreationRoute = creationReturnRoute
                searchReturnAuxiliaryRoute = auxiliaryReturnRoute
                searchReturnCaptureID = workspace.selectedCaptureID
                searchDetailContext = returnChain.contains(.detail) ? selectedCapture.map {
                    SearchDetailContext(captureID: $0.id, origin: origin,
                        attachmentReturnTaskID: attachmentReturnTaskID, focus: detailFocus)
                } : nil
            }
            // A newly opened Search is global regardless of the project,
            // timeline, source or type currently visible. Those views remain
            // untouched so Back restores the exact originating context and
            // capture/composer destinations do not change.
            orbitSearchDestination = nil
            clearSearchRefinements()
            selectedSearchNote = nil
            resetSearchPosition()
        }
        searchSessionEnded = false
        weeklySearchActionsPresented = false
        if returnChain.contains(.search) {
            selectedSearchNote = nil
            if route != .search { navigationHistory.returnToPreviousSearch() }
        }
        route = .search
    }

    /// A general command starts a global search, or refocuses the current
    /// session without broadening its deliberate refinements.
    func performSearchCommand() {
        guard !isNavigationBlocked else { return }
        guard !isTutorialPresented else { return }
        closeAIWorkThread()
        openSearch()
        globalSearchFocusRequest &+= 1
    }

    /// Normal window close ends refinements; occlusion, resizing and result
    /// navigation do not. Keep the original Back destination for the next
    /// search command even when the hidden window still has a Search route.
    func endSearchSession() { searchSessionEnded = true }

    /// Results are live. Return keeps deliberate refinements.
    func submitSearch() {
        guard !isTutorialPresented, route == .search else { return }
        globalSearchFocusRequest &+= 1
    }

    func searchAllDates() {
        searchScope = .all
    }

    /// Keep the current words while removing every deliberate refinement.
    func searchEverything() {
        guard !isTutorialPresented else { return }
        openSearch()
        clearSearchFilters()
        globalSearchFocusRequest &+= 1
    }

    func openSavedAIWork(source: String, project: String?, unfiledOnly: Bool = false) {
        guard !isNavigationBlocked, !isTutorialPresented,
              project.map(projectNames.contains) ?? true else { return }
        beginNavigation(); defer { endNavigation() }
        searchEverything()
        query = ""
        searchAIWorkFilter.tool = source
        if let project { selectSearchProject(project) }
        else if unfiledOnly { searchUnfiledProject() }
    }

    /// Clear visible chips, preserving literal query words and navigation.
    /// This is used by the filters UI inside an existing search session.
    func clearSearchFilters() {
        let parsed = smartSearch
        if !parsed.facets.isEmpty { query = parsed.withoutFacets }
        clearSearchRefinements()
    }

    private func clearSearchRefinements() {
        // Assigning nil also exits the distinct Unfiled refinement through the
        // searchProject observer without touching the selected Library project.
        searchProject = nil
        searchSource = nil
        searchAIWorkFilter = AIWorkFilter()
        filter = .all
        searchScope = .all
        showSearchContext = false
    }

    func selectSearchProject(_ project: String?) {
        searchProject = project
    }

    func searchUnfiledProject() {
        if searchProject != nil { searchProject = nil }
        guard !searchUnfiledOnly else { return }
        searchUnfiledOnly = true
        resetSearchPosition()
    }

    func setSearchDay(_ day: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        searchDay = calendar.startOfDay(for: day)
        searchScope = .day(CaptureCalendar.dayString(day, timeZone: timeZone))
    }

    func setSearchWeek(ending day: Date, calendar: Calendar = .current) {
        var civilCalendar = Calendar(identifier: .gregorian)
        civilCalendar.timeZone = calendar.timeZone
        let end = civilCalendar.startOfDay(for: day)
        searchWeekEndingDay = end
        let days = (-6...0).compactMap { civilCalendar.date(byAdding: .day, value: $0, to: end) }
        searchScope = .week(Set(days.map { CaptureCalendar.dayString($0, timeZone: civilCalendar.timeZone) }))
    }

    func setSearchRange(start: Date, end: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        searchRangeStartDay = calendar.startOfDay(for: min(start, end))
        searchRangeEndDay = calendar.startOfDay(for: max(start, end))
        searchScope = .range(startDay: CaptureCalendar.dayString(searchRangeStartDay, timeZone: timeZone),
                             endDay: CaptureCalendar.dayString(searchRangeEndDay, timeZone: timeZone))
    }

    /// Editing one field keeps the chosen endpoint in that field. If it crosses
    /// the other boundary, move that boundary along instead of swapping labels.
    func setSearchRangeStart(_ day: Date, timeZone: TimeZone = .current) {
        setSearchRange(start: day, end: max(day, searchRangeEndDay), timeZone: timeZone)
    }

    func setSearchRangeEnd(_ day: Date, timeZone: TimeZone = .current) {
        setSearchRange(start: min(searchRangeStartDay, day), end: day, timeZone: timeZone)
    }

    /// Orbit shows global results above the chosen section. A tab click while
    /// searching changes where clearing the field lands without losing filters.
    func selectOrbitDestination(_ destination: BoardRoute) {
        guard !isNavigationBlocked, !isTutorialPresented else { return }
        if route == .search, !query.isEmpty {
            orbitSearchDestination = destination
        } else if destination == .library {
            openProjects()
        } else {
            if destination == .reminders { refreshCurrentDay() }
            navigate(to: destination)
        }
    }

    func updateOrbitSearch(_ text: String) {
        guard !isNavigationBlocked, !isTutorialPresented else { return }
        if route == .search, !query.isEmpty, text.isEmpty, let destination = orbitSearchDestination {
            query = ""
            orbitSearchDestination = nil
            _ = moveInHistory(forward: false)
            selectOrbitDestination(destination)
        } else {
            // Clearing an ordinary search leaves its real field editor ready for
            // the next keystroke. Projects keeps its existing return-to-project behavior.
            updateGlobalSearch(text)
        }
    }

    func updateGlobalSearch(_ text: String) {
        guard route == .search || !isNavigationBlocked else { return }
        guard !isTutorialPresented else { return }
        // SwiftUI can write a field's empty display value when it mounts or
        // loses focus. Navigating between views must not initiate a search.
        guard route == .search || !text.isEmpty else { return }
        if route != .search { openSearch() }
        // A cleared search from Projects returns through the same history as
        // Back, including the project, selected card, filters, and scroll.
        let returnsToProjects = route == .search && searchReturnRoute == .library
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        query = returnsToProjects ? "" : text
        if returnsToProjects { moveInHistory(forward: false) }
    }

    func openSearch(day: Date) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        openSearch()
        setSearchDay(day)
    }

    func openSearch(week days: [Date]) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        openSearch()
        if let end = days.max() { searchWeekEndingDay = end }
        searchScope = .week(Set(days.map { CaptureCalendar.dayString($0) }))
    }

    /// Open an editable scratchpad result without changing the Library project,
    /// Workspace selection, or any capture/composer destination. Back returns
    /// to the same Search session and chronological board position.
    func openSearchNote(_ note: WorkspaceScratchpad) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard route == .search else { return }
        searchSelectedResultID = SearchDateItem.note(note).id
        navigationHistory.updateCurrent(navigationSnapshot())
        selectedSearchNote = note
        route = .searchNote
    }
    func showReminders() { refreshCurrentDay(); navigate(to: .reminders) }
    /// Keep Settings exports tied to the view that opened it.
    var settingsReturnRoute: BoardRoute { auxiliaryReturnRoute }

    func showSettings(_ category: SettingsCategory = .aiTools) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        if !returnRouteChain(from: route).contains(where: { $0 == .settings || $0 == .trash }) { auxiliaryReturnRoute = route }
        settingsCategory = category
        route = .settings
    }

    func toggleAutoCaptureFromHeader() {
        guard !isTutorialPresented else { return }
        let settings = autoCapture.settings
        if settings.isEnabled {
            autoCapture.setPaused(!settings.isPaused)
        } else {
            showSettings(.capture)
        }
    }

    private var composerProjectContext: String? {
        let chain = returnRouteChain(from: route)
        // A fresh composer follows the project displayed by global Search.
        // Existing drafts retain their own destination in openNewTask/Note.
        if usesSearchProjectContext { return searchProject }
        return chain.contains(where: { [.library, .reminders, .inbox, .daily, .weekly].contains($0) })
            ? libraryProject : nil
    }

    func openNewTask() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        if !newTaskDraft.hasChanges || newTaskDraft.destination == nil {
            newTaskDraft.destination = ComposerDestination(projectName: composerProjectContext)
        }
        if !returnRouteChain(from: route).contains(where: { $0 == .newTask || $0 == .newNote }) { creationReturnRoute = route }
        status = nil
        newTaskDraft.message = nil
        route = .newTask
    }

    /// This changes only the draft, never the project being browsed or searched.
    func chooseNewTaskProject(_ project: String?) throws {
        guard project.map({ !workspace.isProjectArchived($0) }) ?? true else {
            throw WorkspaceError.unavailable("Restore this project before adding a new task to it.")
        }
        newTaskDraft.destination = ComposerDestination(projectName: project)
        newTaskDraft.projectWasChosen = true
    }

    func openNewNote() {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard !isTutorialPresented else { return }
        if newNoteDestination == nil || (newNoteText.isEmpty && !returnRouteChain(from: route).contains(.newNote)) {
            newNoteDestination = ComposerDestination(projectName: composerProjectContext)
        }
        if !returnRouteChain(from: route).contains(where: { $0 == .newTask || $0 == .newNote }) { creationReturnRoute = route }
        status = nil
        route = .newNote
    }
    func clearNewNoteDraft() {
        newNoteText = ""
        newNoteDestination = nil
    }
    func cancelNewNote() {
        beginNavigation(); defer { endNavigation() }
        clearNewNoteDraft()
        persistDrafts()
        route = creationReturnRoute
    }
    func saveNewNote() {
        beginNavigation(); defer { endNavigation() }
        do {
            let saved = try store.createNote(text: newNoteText, projectName: newNoteProject)
            clearNewNoteDraft()
            persistDrafts()
            route = creationReturnRoute
            didCapture([saved])
        } catch { reportFailure("Could not save the note: \(error.localizedDescription)") }
    }

    func pasteClipboard(from pasteboard: NSPasteboard = .general) {
        guard !isTutorialPresented, !isImporting, !isArchiveOperationRunning else { return }
        if route == .library, workspace.mode == .collection {
            explorerInput.paste(project: libraryProject, from: pasteboard)
            return
        }
        let navigation = captureNavigationRevision
        receiveBoardCapture(from: pasteboard) { [weak self] captures, _ in
            guard let self else { return }
            if !captures.isEmpty, self.captureNavigationRevision == navigation,
               self.route != .inbox && self.route != .reminders { self.openDaily() }
        }
    }

    /// Board intake follows the visible working project. Capture it before
    /// asynchronous file promises begin; browsing another project cannot
    /// retarget the accepted batch. The shared input also remaps pending
    /// deliveries when their project is renamed, moved or archived.
    /// Passive robot capture and Search's independent refinement stay separate.
    private var boardCaptureProject: String? {
        switch route {
        case .inbox, .daily, .weekly, .reminders, .library: return libraryProject
        default: return nil
        }
    }

    func receiveBoardCapture(from pasteboard: NSPasteboard,
                             completion: @escaping ([Capture], [String]) -> Void) {
        // Native Day/Tasks drops can arrive while another accepted batch is
        // still materializing. InputService owns their independent busy state.
        guard !isTutorialPresented, !isArchiveOperationRunning else { return }
        let destination = boardCaptureProject
        manualInput.receive(pasteboard, projectName: destination, completion: { [weak self] captures, failures in
            guard let self else { return }
            self.recordManualFiles(captures)
            completion(captures, failures)
            self.reportCaptureResult(captures, errors: failures)
        })
    }

    func importFiles() {
        guard !isTutorialPresented, !isImporting, !isArchiveOperationRunning else { return }
        if route == .library, workspace.mode == .collection {
            explorerInput.chooseFiles(project: libraryProject)
            return
        }
        let destination = boardCaptureProject
        let picker = NSOpenPanel()
        picker.title = "Add files to DaBin"
        picker.prompt = "Add files"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        let urls = picker.urls
        let receivedAt = Date()
        let navigation = captureNavigationRevision
        isFileImporting = true
        Task {
            var saved: [Capture] = [], failures: [String] = []
            for url in urls {
                do { saved.append(try await store.importFile(url, at: receivedAt, projectName: destination)) }
                catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            isFileImporting = false
            if !saved.isEmpty, captureNavigationRevision == navigation,
               route != .inbox && route != .reminders { openDaily() }
            recordManualFiles(saved)
            reportCaptureResult(saved, errors: failures)
        }
    }

    func canReceiveTaskAttachments(to task: Capture) -> Bool {
        !isTutorialPresented && !showingProjectManagement && !isImporting
            && !isArchiveOperationRunning && store.canAttach(to: task)
    }

    /// A native drop preserves DaBin identities; ordinary Paste continues to
    /// import clipboard content as a new attachment through its existing path.
    @discardableResult
    func receiveTaskAttachments(_ pasteboard: NSPasteboard, to task: Capture) -> Bool {
        guard canReceiveTaskAttachments(to: task) else { return false }
        return explorerInput.receive(pasteboard, attachingTo: task)
    }

    @discardableResult
    func receiveTaskAttachments(_ providers: [NSItemProvider], to task: Capture) -> Bool {
        guard canReceiveTaskAttachments(to: task), !providers.isEmpty, providers.count <= 1_000 else { return false }
        do { try store.validateAttachmentDestination(task) }
        catch { reportFailure(error.localizedDescription); return false }
        if providers.contains(where: ExplorerTransfer.containsInternalReference) {
            return explorerInput.receive(providers, attachingTo: task)
        }
        manualInput.receiveProviders(providers, attachingTo: task) { [weak self] captures, failures in
            self?.finishTaskAttachments(captures, failures: failures)
        }
        return true
    }

    func pasteAttachments(to task: Capture, from pasteboard: NSPasteboard = .general) {
        guard task.isTask, !isImporting, !isArchiveOperationRunning else { return }
        manualInput.receive(pasteboard, attachingTo: task, completion: { [weak self] captures, failures in
            self?.finishTaskAttachments(captures, failures: failures)
        })
    }

    func importTaskAttachments(to task: Capture) {
        guard task.isTask, !isImporting, !isArchiveOperationRunning else { return }
        let picker = NSOpenPanel()
        picker.title = "Add files to task"
        picker.prompt = "Attach"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        let urls = picker.urls
        isFileImporting = true
        Task {
            var saved: [Capture] = [], failures: [String] = []
            for url in urls {
                do { saved.append(try await store.importFile(url, parentTask: task)) }
                catch { failures.append(error.localizedDescription) }
            }
            isFileImporting = false
            finishTaskAttachments(saved, failures: failures)
        }
    }

    private func finishTaskAttachments(_ captures: [Capture], failures: [String]) {
        previews.process(captures)
        contentIndex?.process(captures)
        captureLayoutRevision &+= 1
        if !failures.isEmpty { reportFailure(failures.joined(separator: "\n")) }
        else if !captures.isEmpty {
            status = AppStatusMessage(text: "Added \(captures.count) \(captures.count == 1 ? "item" : "items") to task.", severity: .success)
        }
    }

    func togglePinned(_ capture: Capture) {
        do { try store.setOrganization(capture, pinned: !capture.isPinned, projectName: capture.projectName) }
        catch { reportFailure("Could not update the pin: \(error.localizedDescription)") }
    }
    func assignProject(_ capture: Capture, name: String?) {
        do { try store.setOrganization(capture, pinned: capture.isPinned, projectName: name) }
        catch { reportFailure("Could not update the project: \(error.localizedDescription)") }
    }
    func completeFollowUp(_ capture: Capture) {
        if capture.isTask { if !capture.isCompleted { toggleTaskCompletion(capture) }; return }
        do {
            try store.update(capture, comment: capture.comment, reminderAt: nil, reminderTimeZoneID: nil)
            drafts[capture.id]?.adoptSavedReminder(from: capture)
            clearReminderFeedback(for: capture)
            Task { await reminders.clearForCapture(capture.id) }
        } catch { reportFailure("Could not complete this follow-up: \(error.localizedDescription)") }
    }
    func snoozeFollowUp(_ capture: Capture) {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400)
        let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        do {
            try store.update(capture, comment: capture.comment, reminderAt: morning, reminderTimeZoneID: TimeZone.current.identifier)
            drafts[capture.id]?.adoptSavedReminder(from: capture)
            Task { await saveReminderAndReport(for: capture) }
        } catch { reportFailure("Could not snooze this follow-up: \(error.localizedDescription)") }
    }

    func cancelNewTask() {
        beginNavigation(); defer { endNavigation() }
        newTaskDraft.reset()
        persistDrafts()
        route = creationReturnRoute
    }

    func saveNewTask() {
        beginNavigation(); defer { endNavigation() }
        guard !newTaskDraft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            newTaskDraft.message = "Give your task a name."
            newTaskDraft.validationFailed = true
            return
        }
        let committedPlanning: TaskPlanning
        do { committedPlanning = try ChecklistDraftPolicy.committing(newTaskDraft.pendingChecklistText, to: newTaskDraft.planning) }
        catch { newTaskDraft.message = error.localizedDescription; newTaskDraft.validationFailed = true; return }
        let reminder: Date?
        do {
            reminder = newTaskDraft.reminderEnabled ? try ReminderSchedule.resolve(
                mode: newTaskDraft.reminderMode, date: newTaskDraft.reminderDate,
                hours: newTaskDraft.countdownHours, minutes: newTaskDraft.countdownMinutes, now: Date()) : nil
        } catch { newTaskDraft.message = error.localizedDescription; newTaskDraft.validationFailed = true; return }
        if let reminder, reminder <= Date() {
            newTaskDraft.message = "Choose a reminder time in the future."
            newTaskDraft.validationFailed = true
            return
        }
        guard committedPlanning.isValid else {
            newTaskDraft.message = "Check the task dates, estimate, and checklist before saving."
            newTaskDraft.validationFailed = true
            return
        }
        newTaskDraft.validationFailed = false
        do {
            let project = newTaskProject
            let capture = try store.createTask(text: newTaskDraft.text, reminderAt: reminder,
                reminderTimeZoneID: reminder == nil ? nil : TimeZone.current.identifier,
                planning: committedPlanning, projectName: project)
            newTaskDraft.reset()
            persistDrafts()
            route = creationReturnRoute
            status = AppStatusMessage(text: project.map { "Task saved in \($0)." } ?? "Task saved to Tasks.", severity: .success)
            if reminder != nil {
                Task { await saveReminderAndReport(for: capture) }
            }
        } catch {
            newTaskDraft.message = "Could not add this task: \(error.localizedDescription)"
        }
    }

    func convertToTask(_ capture: Capture, openDetails: Bool = false) {
        guard removingCaptureID != capture.id else { return }
        do {
            let wasTask = capture.isTask
            let previousParent = capture.parentTaskID
            try store.convertToTask(capture)
            guard !wasTask else { return }
            captureLayoutRevision &+= 1
            // Drop the converted card's scroll target as it leaves Captions.
            dailyScrollID = nil
            lastConvertedCaptureID = capture.id
            lastConversionParentID = previousParent
            status = AppStatusMessage(text: "Moved to Tasks.", severity: .success, taskConversionCaptureID: capture.id)
            if openDetails { openCapture(capture.id, focus: "task") }
            else if route == .detail && selectedCapture?.id == capture.id { detailFocus = "task" }
        } catch {
            reportFailure("Couldn’t turn this capture into a task: \(error.localizedDescription)")
        }
    }

    var canUndoTaskConversion: Bool {
        guard let id = lastConvertedCaptureID, let capture = store.captures.first(where: { $0.id == id }) else { return false }
        return capture.convertedToTask && !capture.isCompleted && (capture.taskPlanning == nil || capture.taskPlanning == TaskPlanning())
            && store.attachments(for: capture).isEmpty
            && conversionDraftAllowsUndo(capture)
    }

    private func conversionDraftAllowsUndo(_ capture: Capture) -> Bool {
        guard let draft = drafts[capture.id] else { return true }
        return draft.planning == TaskPlanning() && draft.title == capture.title && draft.pendingChecklistText.isEmpty
    }

    func undoTaskConversion() {
        guard let id = lastConvertedCaptureID, let capture = store.captures.first(where: { $0.id == id }) else { return }
        // An unfinished task draft is work too; do not silently discard it.
        guard conversionDraftAllowsUndo(capture) else {
            reportFailure("Save or discard task edits before undoing the conversion."); return
        }
        do {
            try store.undoTaskConversion(capture, previousParentID: lastConversionParentID)
            lastConvertedCaptureID = nil; lastConversionParentID = nil
            captureLayoutRevision &+= 1
            status = AppStatusMessage(text: "Kept as a capture.", severity: .success)
        } catch { reportFailure(error.localizedDescription) }
    }

    private func projectConversionDraftAllowsUndo(_ receipt: ProjectTaskConversionReceipt) -> Bool {
        !receipt.captureIDs.contains { id in
            guard let draft = drafts[id] else { return false }
            return draft.hasChanges || !draft.commentComposer.isEmpty || draft.editingCommentID != nil
        }
    }

    func canUndoProjectTaskConversion(_ receipt: ProjectTaskConversionReceipt) -> Bool {
        projectConversionDraftAllowsUndo(receipt) && store.canUndoProjectTaskConversion(receipt)
    }

    /// Bulk undo must also respect unfinished detail edits, not just saved
    /// metadata. Reordering the project does not invalidate this receipt.
    @discardableResult
    func undoProjectTaskConversion(_ receipt: ProjectTaskConversionReceipt) -> Bool {
        guard projectConversionDraftAllowsUndo(receipt) else {
            reportFailure("Save or discard task edits before undoing the conversion.")
            return false
        }
        do {
            try store.undoProjectTaskConversion(receipt)
            captureLayoutRevision &+= 1
            status = AppStatusMessage(text: "Kept as captures.", severity: .success)
            return true
        } catch { reportFailure(error.localizedDescription); return false }
    }

    func convertProjectItemsToTasks(_ captures: [Capture]) throws -> ProjectTaskConversionReceipt {
        let receipt = try store.convertProjectItemsToTasks(captures)
        if !receipt.isEmpty { captureLayoutRevision &+= 1 }
        return receipt
    }

    @discardableResult
    func configureTaskFocus(_ capture: Capture, hours: Int, minutes: Int, start: Bool = false, at now: Date = Date()) -> Bool {
        guard let duration = TaskFocusSession.duration(hours: hours, minutes: minutes) else {
            reportFailure("Choose a duration from 1 minute to 168 hours. Minutes must be 0–59."); return false
        }
        let session = TaskFocusSession(remainingSeconds: TimeInterval(duration * 60),
            endAt: start ? now.addingTimeInterval(TimeInterval(duration * 60)) : nil)
        return commitTaskFocus(capture, session: session, duration: duration)
    }

    @discardableResult
    func toggleTaskFocus(_ capture: Capture, at now: Date = Date()) -> Bool {
        guard let duration = capture.taskPlanning?.effortMinutes, !capture.isCompleted else { return false }
        let session = capture.taskPlanning?.focusSession ?? TaskFocusSession(remainingSeconds: TimeInterval(duration * 60))
        return commitTaskFocus(capture, session: session.isRunning && session.remaining(at: now) > 0
            ? session.paused(at: now) : session.started(at: now, durationMinutes: duration))
    }

    @discardableResult
    func resetTaskFocus(_ capture: Capture) -> Bool {
        guard let duration = capture.taskPlanning?.effortMinutes else { return false }
        return commitTaskFocus(capture, session: TaskFocusSession(remainingSeconds: TimeInterval(duration * 60)))
    }

    @discardableResult
    private func commitTaskFocus(_ capture: Capture, session: TaskFocusSession, duration: Int? = nil) -> Bool {
        do {
            try store.setTaskFocus(capture, session: session, durationMinutes: duration)
            drafts[capture.id]?.adoptImmediateTiming(from: capture, schedule: false, duration: duration != nil)
            return true
        } catch { reportFailure("Could not save the focus session: \(error.localizedDescription)"); return false }
    }

    @discardableResult
    func scheduleTask(_ capture: Capture, day: String?, time: String? = nil) -> Bool {
        do {
            try store.planTask(capture, on: day, time: time)
            drafts[capture.id]?.adoptImmediateTiming(from: capture, schedule: true, duration: false)
            return true
        } catch { reportFailure("Could not save the work schedule: \(error.localizedDescription)"); return false }
    }

    func setTaskChecklistItem(_ capture: Capture, itemID: UUID, completed: Bool) {
        guard capture.isTask, var planning = capture.taskPlanning,
              let index = planning.checklist.firstIndex(where: { $0.id == itemID }),
              planning.checklist[index].isCompleted != completed else { return }
        planning.checklist[index].isCompleted = completed
        do {
            try store.setTaskPlanning(capture, planning: planning)
            drafts[capture.id]?.adoptImmediateChecklistCompletion(itemID: itemID, completed: completed)
            persistDrafts()
        } catch {
            reportFailure("Could not update the step: \(error.localizedDescription)")
        }
    }

    func toggleTaskCompletion(_ capture: Capture) {
        guard capture.isTask else { return }
        do {
            let successor = try store.setTaskCompleted(capture, completed: !capture.isCompleted)
            drafts[capture.id]?.adoptSavedPlanning(from: capture)
            if capture.isCompleted {
                clearReminderFeedback(for: capture); onTaskCompleted?()
                if let project = capture.projectName, let at = capture.taskPlanning?.completedAt {
                    remember(.completed, project: project, title: "Completed “" + capture.title + "”", ids: [capture.id], at: at)
                }
            }
            objectWillChange.send()
            Task {
                if capture.isCompleted { await reminders.clearForCapture(capture.id) }
                else { await saveReminderAndReport(for: capture) }
                if let successor, successor.reminderAt != nil { await saveReminderAndReport(for: successor) }
            }
        } catch {
            reportFailure("Could not update the task: \(error.localizedDescription)")
        }
    }

    func toggleMinimized(_ capture: Capture) {
        guard removingCaptureID != capture.id else { return }
        do {
            try store.setMinimized(capture, minimized: !capture.isMinimized)
            captureLayoutRevision &+= 1
        }
        catch { reportFailure("Could not resize this capture: \(error.localizedDescription)") }
    }

    func toggleMinimized(_ captures: [Capture]) {
        let current = captures.filter { capture in
            store.captures.contains(where: { $0 === capture })
        }
        guard !current.isEmpty, removingCaptureID == nil else { return }
        let minimized = !current.allSatisfy(\.isMinimized)
        do {
            for capture in current where capture.isMinimized != minimized {
                try store.setMinimized(capture, minimized: minimized)
            }
            captureLayoutRevision &+= 1
        } catch {
            reportFailure("Could not resize this batch: \(error.localizedDescription)")
        }
    }

    func isHourlyGroupExpanded(_ key: AutomaticHourKey) -> Bool {
        expandedAutomaticHours.contains(key)
    }

    func toggleHourlyGroup(_ key: AutomaticHourKey) {
        if expandedAutomaticHours.remove(key) == nil { expandedAutomaticHours.insert(key) }
        captureLayoutRevision &+= 1
    }

    @discardableResult
    func copyCapturesToClipboard(_ captures: [Capture]) -> Bool {
        let currentIDs = Set(store.captures.map(\.id))
        guard !captures.isEmpty, captures.allSatisfy({ currentIDs.contains($0.id) }) else {
            reportFailure("Couldn’t copy this action because it is no longer in the archive.")
            return false
        }
        do {
            try captureClipboard.copy(captures, managedURL: store.managedURL(for:))
            return true
        } catch {
            reportFailure("Couldn’t copy this action: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func copySearchNote(_ note: WorkspaceScratchpad) -> Bool {
        do {
            try captureClipboard.copyNote(workspace.scratchpadNote(project: note.projectName))
            return true
        } catch {
            reportFailure("Couldn’t copy this note: \(error.localizedDescription)")
            return false
        }
    }

    func requestScratchpadRemoval(_ note: WorkspaceScratchpad) {
        guard !isNavigationBlocked, removingCaptureID == nil else { return }
        let current = workspace.scratchpadNote(project: note.projectName)
        guard !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pendingScratchpadRemoval = current
    }

    @discardableResult
    func confirmScratchpadRemoval() -> Bool {
        guard let note = pendingScratchpadRemoval else { return false }
        pendingScratchpadRemoval = nil
        guard removingCaptureID == nil, !isArchiveOperationRunning else {
            reportFailure("Wait for the current archive operation before removing notes."); return false
        }
        guard workspace.scratchpadNote(project: note.projectName) == note else {
            reportFailure("These notes changed while deletion was being confirmed. Review them and try again.")
            return false
        }
        do {
            let receipt = try workspace.trashScratchpad(project: note.projectName)
            undoScratchpadRemovalID = receipt.id; undoRemovalIDs = []
            if route == .searchNote, selectedSearchNote?.projectName == note.projectName {
                beginNavigation(); defer { endNavigation() }
                selectedSearchNote = nil; route = .library; workspaceViewport = nil
            }
            reconcileNavigationHistory()
            status = AppStatusMessage(text: "Notes moved to Recently Deleted. You can undo this.", severity: .success)
            return true
        } catch { reportFailure("Couldn’t remove these notes: \(error.localizedDescription)"); return false }
    }

    @discardableResult
    func restoreScratchpad(_ receipt: WorkspaceDeletedScratchpad) -> Bool {
        guard removingCaptureID == nil, !isArchiveOperationRunning else { return false }
        do {
            try workspace.restoreDeletedScratchpad(id: receipt.id)
            if route == .searchNote, selectedSearchNote?.projectName == receipt.note.projectName {
                selectedSearchNote = workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey(receipt.note.projectName)]
            }
            if undoScratchpadRemovalID == receipt.id { undoScratchpadRemovalID = nil }
            reconcileNavigationHistory()
            status = AppStatusMessage(text: "Notes restored to \(receipt.note.projectName ?? "Unfiled").", severity: .success)
            return true
        } catch { reportFailure("Couldn’t restore these notes: \(error.localizedDescription)"); return false }
    }

    @discardableResult
    func permanentlyDeleteScratchpad(_ receipt: WorkspaceDeletedScratchpad) -> Bool {
        guard removingCaptureID == nil, !isArchiveOperationRunning else { return false }
        do {
            try workspace.permanentDeleteScratchpad(id: receipt.id)
            if undoScratchpadRemovalID == receipt.id { undoScratchpadRemovalID = nil }
            status = AppStatusMessage(text: "Note permanently deleted.", severity: .success)
            return true
        } catch { reportFailure("Couldn’t permanently delete this note: \(error.localizedDescription)"); return false }
    }

    func requestRemoval(_ capture: Capture) {
        guard !hasWorkspaceNavigationBlocker, !workspaceZoom.isInteracting,
              removingCaptureID == nil else { return }
        guard capture.deletedAt == nil, let current = store.captures.first(where: { $0.id == capture.id }) else {
            reportFailure("This card is no longer in the active archive.")
            return
        }
        pendingRemoval = current
    }

    func confirmRemoval() {
        guard let capture = pendingRemoval else { return }
        pendingRemoval = nil
        Task { await removeCapture(capture) }
    }

    func removalDiscardsEdits(_ capture: Capture) -> Bool {
        store.captureFamily(for: capture).contains { drafts[$0.id]?.hasRecoverableEdits == true }
    }

    /// Quiesce background writes before moving the record to Recently Deleted.
    /// Its files and annotations stay available until explicit permanent removal.
    func removeCapture(_ capture: Capture) async {
        guard removingCaptureID == nil else { return }
        guard store.captures.contains(where: { $0 === capture }) else {
            reportFailure("This card changed or was removed. Select it again before deleting it.")
            return
        }
        removingCaptureID = capture.id
        defer { removingCaptureID = nil }
        let family = store.captureFamily(for: capture)
        let familyIDs = Set(family.map(\.id))
        for item in family {
            await contentIndex?.cancel(for: item.id)
            await previews.cancel(for: item.id)
        }
        // Cancellation can yield while the user visits another page. Only
        // restore a destination if the removed detail is still being shown.
        let removesDisplayedDetail = route == .detail && selectedCapture.map { familyIDs.contains($0.id) } == true
        var removalParent: NavigationSnapshot?
        if removesDisplayedDetail {
            var parent = navigationSnapshot()
            let taskID = attachmentReturnTaskID.flatMap { id in
                !familyIDs.contains(id) && store.captures.contains(where: { $0.id == id }) ? id : nil
            }
            parent.route = taskID == nil ? (origin == .detail ? .inbox : origin) : .detail
            parent.selectedCaptureID = taskID
            parent.workspace.selectedID = taskID
            parent.focus = taskID == nil ? nil : "task"
            parent.focusTarget = nil
            parent.workspaceViewport = nil
            parent.returnContext.attachmentTaskID = nil
            removalParent = parent
        }
        do {
            guard Set(store.captureFamily(for: capture).map(\.id)) == familyIDs else {
                throw ProjectManagementError.invalid("The task’s attachments changed. Select the card again before deleting it.")
            }
            try store.moveToTrash(capture)
            undoRemovalIDs = [capture.id]
            undoScratchpadRemovalID = nil
            captureLayoutRevision &+= 1
            for item in family { retireDraft(item.id); clearReminderFeedback(for: item) }
            if let pendingID = pendingRemoval?.id, familyIDs.contains(pendingID) { pendingRemoval = nil }
            // Removing an action can dissolve a four-action summary, so a prior
            // feed anchor may no longer exist.
            dailyScrollID = nil
            if let scrollID = searchScrollID, familyIDs.contains(scrollID) { searchScrollID = nil }
            if let selectedID = selectedCapture?.id, familyIDs.contains(selectedID) {
                selectedCapture = nil
                selectedDraft = nil
                detailFocus = nil
            }
            var survivingHistory = reconciledNavigationHistory(navigationHistory)
            var returnWarning: String?
            if removesDisplayedDetail, let destination = survivingHistory.current ?? removalParent {
                // Trash has committed. Restore the surviving destination only
                // after its entire workspace scope commits as well.
                survivingHistory.updateCurrent(destination)
                do {
                    try workspace.restoreNavigationScope(project: destination.project, presentation: destination.workspace)
                    navigationHistory = survivingHistory
                    restoreNavigation(destination, workspaceCommitted: true)
                } catch {
                    // Never claim the trash operation rolled back or leave a
                    // deleted Detail mounted. Keep the actual persisted scope;
                    // a distinct surviving parent remains reachable with Back.
                    route = .library
                    selectedCapture = nil; selectedDraft = nil; detailFocus = nil
                    workspaceViewport = nil; navigationFocusTarget = nil
                    navigationTransitionRevision &+= 1
                    let fallback = navigationSnapshot()
                    let canRetryWithBack = !destination.hasSameDestination(as: fallback)
                    survivingHistory.visit(fallback)
                    navigationHistory = survivingHistory
                    returnWarning = "Moved to Recently Deleted, but couldn’t restore the previous workspace. "
                        + error.localizedDescription + (canRetryWithBack ? " Use Back to try again." : " Your current project was kept.")
                }
            } else { navigationHistory = survivingHistory }
            let removalStatus = AppStatusMessage(text: returnWarning ?? "Moved to Recently Deleted. You can undo this.",
                                                severity: returnWarning == nil ? .success : .warning)
            if returnWarning != nil {
                removalReturnWarning = ((removalReturnWarning?.revision ?? 0) &+ 1, removalStatus)
            }
            status = removalStatus
            for item in family { await reminders.clearForCapture(item.id) }
        } catch {
            reportFailure("Could not remove this capture: \(error.localizedDescription)")
            previews.process(family)
            contentIndex?.process(family)
        }
    }

    func removeCaptures(_ captures: [Capture]) async {
        let ids = Set(captures.map(\.id))
        guard !ids.isEmpty, removingCaptureID == nil else { return }
        let previouslyTrashed = Set(store.trashedCaptures.map(\.id))
        var batchReturnWarning: AppStatusMessage?
        for capture in captures where store.captures.contains(where: { $0 === capture }) {
            let previousWarning = removalReturnWarning?.revision
            await removeCapture(capture)
            if removalReturnWarning?.revision != previousWarning {
                batchReturnWarning = removalReturnWarning?.message
            }
        }
        let remaining = store.captures.filter { ids.contains($0.id) }
        let newlyRemoved = store.trashedCaptures.filter { ids.contains($0.id) && !previouslyTrashed.contains($0.id) }.map(\.id)
        if !newlyRemoved.isEmpty { undoRemovalIDs = newlyRemoved }
        if remaining.isEmpty && newlyRemoved.isEmpty {
            status = AppStatusMessage(text: "These items were already removed.", severity: .warning)
        } else if remaining.isEmpty {
            status = batchReturnWarning ?? AppStatusMessage(text: "Moved \(ids.count) items to Recently Deleted.", severity: .success)
        } else if status?.severity != .error {
            reportFailure("Could not remove every item in this batch.")
        }
    }

    private struct RestoredReminderAttempt {
        let captureID: UUID
        let revision: Int
        let date: Date
    }

    private struct CaptureRestoreOutcome {
        var reminders: [RestoredReminderAttempt] = []
        var error: String? = nil
    }

    func restoreCapture(_ capture: Capture) async {
        if let outcome = await restoreCaptureOutcome(capture) {
            presentCaptureRestoreOutcomes([outcome])
        }
    }

    /// Restoring saved content commits before notification scheduling, which
    /// can fail independently or yield while the user changes a reminder.
    private func restoreCaptureOutcome(_ capture: Capture) async -> CaptureRestoreOutcome? {
        guard removingCaptureID == nil, !isArchiveOperationRunning else { return nil }
        removingCaptureID = capture.id
        defer { removingCaptureID = nil }
        do {
            try store.restoreFromTrash(capture)
            guard let restored = store.captures.first(where: { $0.id == capture.id }) else {
                throw CaptureStoreError.invalidOriginal("The restored record could not be found.")
            }
            undoRemovalIDs.removeAll { $0 == capture.id }
            captureLayoutRevision &+= 1
            let family = store.captureFamily(for: restored)
            previews.process(family)
            contentIndex?.process(family)
            var outcome = CaptureRestoreOutcome()
            for item in family {
                if let due = item.reminderAt, due > Date(), !(item.isTask && item.isCompleted) {
                    outcome.reminders.append(RestoredReminderAttempt(captureID: item.id,
                        revision: item.reminderRevision, date: due))
                    await reminders.saveReminder(for: item)
                }
            }
            return outcome
        } catch { return CaptureRestoreOutcome(error: error.localizedDescription) }
    }

    /// A batch reports once, so a later success cannot erase an earlier failure.
    /// Recheck reminder ownership here instead of retaining an obsolete warning
    /// from before a later item's permission or scheduling request completed.
    private func presentCaptureRestoreOutcomes(_ outcomes: [CaptureRestoreOutcome]) {
        guard !outcomes.isEmpty else { return }
        let failures = outcomes.compactMap(\.error)
        let restoredCount = outcomes.count - failures.count
        let now = Date()
        let pending = outcomes.flatMap(\.reminders).compactMap { attempt -> Capture? in
            guard let capture = store.captures.first(where: { $0.id == attempt.captureID }),
                  capture.reminderRevision == attempt.revision, capture.reminderAt == attempt.date,
                  attempt.date > now, !(capture.isTask && capture.isCompleted),
                  ["denied", "pending", "failed"].contains(capture.notificationState) else { return nil }
            return capture
        }
        var messages: [String] = []
        if restoredCount > 0 {
            messages.append(restoredCount == 1 ? "Capture restored to its original date and project."
                : "Captures restored to their original dates and projects.")
        }
        if !failures.isEmpty {
            messages.append(failures.count == 1 ? "Could not restore one capture: \(failures[0])"
                : "Could not restore \(failures.count) captures: \(failures.joined(separator: "; "))")
        }
        if !pending.isEmpty {
            messages.append(pending.count == 1 ? "One reminder needs attention."
                : "\(pending.count) reminders need attention.")
            if pending.contains(where: { $0.notificationState == "denied" }) {
                messages.append("Enable DaBin notifications in System Settings to receive alerts.")
            }
            if pending.contains(where: { $0.notificationState != "denied" }) {
                messages.append("Open the restored captures to retry their reminders.")
            }
        }
        let reminderID = failures.isEmpty && pending.count == 1 ? pending.first?.id : nil
        status = AppStatusMessage(text: messages.joined(separator: " "),
            severity: !failures.isEmpty ? .error : pending.isEmpty ? .success : .warning,
            reminderCaptureID: reminderID)
        if let reminderID { reminderServiceFeedback = (reminderID, reminders.status) }
    }

    func undoLastRemoval() async {
        if let id = undoScratchpadRemovalID {
            if let receipt = workspace.deletedScratchpads.first(where: { $0.id == id }) { restoreScratchpad(receipt) }
            return
        }
        let ids = undoRemovalIDs
        var outcomes: [CaptureRestoreOutcome] = []
        for id in ids {
            if let capture = store.trashedCaptures.first(where: { $0.id == id }),
               let outcome = await restoreCaptureOutcome(capture) { outcomes.append(outcome) }
        }
        presentCaptureRestoreOutcomes(outcomes)
    }

    func permanentlyRemoveCapture(_ capture: Capture) async {
        guard removingCaptureID == nil, !isArchiveOperationRunning,
              store.trashedCaptures.contains(where: { $0 === capture }) else { return }
        removingCaptureID = capture.id
        defer { removingCaptureID = nil }
        let family = store.captureFamily(for: capture, includingTrashed: true)
        for item in family {
            await contentIndex?.cancel(for: item.id)
            await previews.cancel(for: item.id)
        }
        do {
            let result = try store.permanentlyRemove(capture)
            undoRemovalIDs.removeAll { $0 == capture.id }
            status = AppStatusMessage(text: result.warning ?? "Capture permanently deleted.",
                                     severity: result.cleanupPending ? .warning : .success)
            for item in family { await reminders.clearForCapture(item.id) }
        } catch { reportFailure("Could not permanently remove this capture: \(error.localizedDescription)") }
    }

    func exportArchiveBackup() {
        guard !workspace.hasUnsavedChanges else { reportFailure("Save or retry the scratchpad before backing up."); return }
        guard !isArchiveOperationRunning, !isImporting, removingCaptureID == nil else { return }
        let picker = NSSavePanel()
        picker.title = "Back up your DaBin archive"
        picker.prompt = "Create backup"
        picker.message = "Includes your captures, original files, projects, notes, reminders and Recently Deleted. Choose a local folder for a private backup."
        picker.nameFieldStringValue = "DaBin-\(CaptureCalendar.dayString(Date())).dabinbackup"
        picker.canCreateDirectories = true
        guard picker.runModal() == .OK, let url = picker.url else { return }
        isArchiveOperationRunning = true
        defer { isArchiveOperationRunning = false }
        do {
            try store.exportBackup(to: url)
            status = AppStatusMessage(text: "Backup saved to \(url.lastPathComponent).", severity: .success)
        } catch { reportFailure("Could not create the backup: \(error.localizedDescription)") }
    }

    func restoreArchiveBackup() {
        guard !workspace.hasUnsavedChanges else { reportFailure("Save or retry the scratchpad before restoring a backup."); return }
        guard !isArchiveOperationRunning, !isImporting, removingCaptureID == nil else { return }
        let picker = NSOpenPanel()
        picker.title = "Restore a DaBin backup"
        picker.prompt = "Restore backup"
        picker.message = "Choose a .dabinbackup folder. Missing captures are added; existing captures are never overwritten."
        if aiWorkSync.connection != nil {
            picker.message += " AI work will disconnect during restore. Reconnect it to resume importing."
        }
        if reMarkableSync.isConnected {
            picker.message += " reMarkable will disconnect during restore; reconnect its folder afterward to resume syncing."
        }
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.treatsFilePackagesAsDirectories = true
        guard picker.runModal() == .OK, let url = picker.url else { return }
        isArchiveOperationRunning = true
        defer { isArchiveOperationRunning = false }
        aiWorkSync.disconnect()
        reMarkableSync.disconnect()
        do {
            let result = try store.restoreBackup(from: url)
            captureLayoutRevision &+= 1
            // A committed restore may still own a recovery receipt. Preserve
            // its exact metadata until startup verifies and retires that receipt.
            if !store.hasPendingManagementRecovery {
                previews.process(store.captures)
                contentIndex?.process(store.captures)
                Task { [weak self] in
                    guard let self, !self.store.hasPendingManagementRecovery else { return }
                    await self.reminders.reconcile()
                }
            }
            if let warning = result.warning {
                status = AppStatusMessage(text: warning, severity: .warning)
            } else {
                status = AppStatusMessage(text: "Restored \(result.addedCount) captures; \(result.existingCount) already present.", severity: .success)
            }
        } catch { reportFailure("Could not restore the backup: \(error.localizedDescription)") }
    }

    func openAIWorkThread(_ id: UUID, recordReview: Bool = true) {
        guard !isNavigationBlocked, aiWorkThreadCaptureID != id, store.currentCapture(id: id)?.aiWork != nil else { return }
        aiWorkThreadCaptureID = id
        if recordReview, let item = store.currentCapture(id: id) { recordAgentAction(item, kind: .reviewed) }
    }

    func closeAIWorkThread() {
        if aiWorkThreadCaptureID != nil { aiWorkThreadCaptureID = nil }
    }

    @discardableResult
    func handleAIWorkThreadBack() -> Bool {
        guard aiWorkThreadCaptureID != nil else { return false }
        aiWorkThreadBackRequest &+= 1
        return true
    }

    func openCapture(_ id: UUID, focus: String? = nil) {
        guard !isNavigationBlocked, !isTutorialPresented else { return }
        if focus == nil, let item = store.currentCapture(id: id), item.aiWork != nil, !item.isTask {
            if route == .search { searchSelectedResultID = "capture:" + id.uuidString }
            openAIWorkThread(id)
            return
        }
        openCaptureDetails(id, focus: focus)
    }

    func openCaptureDetails(_ id: UUID, focus: String? = nil) {
        guard !isNavigationBlocked else { return }
        guard !isTutorialPresented else { return }
        guard let capture = store.currentCapture(id: id) else {
            reportFailure("This capture could not be found.")
            return
        }
        beginNavigation(); defer { endNavigation() }
        if route == .search {
            searchSelectedResultID = "capture:" + id.uuidString
            navigationHistory.updateCurrent(navigationSnapshot())
        }
        if route == .detail, let current = selectedCapture, current.isTask, capture.parentTaskID == current.id {
            attachmentReturnTaskID = current.id
        } else { attachmentReturnTaskID = nil }
        if route == .search || !returnRouteChain(from: route).contains(.detail) { origin = route }
        let previousID = selectedCapture?.id
        selectedCapture = capture
        workspace.selectedCaptureID = id
        selectedDraft = detailDraft(for: capture)
        // An explicit section request starts in that pane. History restoration
        // assigns its saved viewport separately and never comes through here.
        if route == .detail, let focus, detailFocus != focus {
            workspaceViewport = nil
        }
        detailFocus = focus
        route = .detail
        let preview = captureZoomState(for: capture)
        if let previousID, previousID != id, !preview.allowsMagnification {
            // A fitted reader cannot issue a zoom command. Retire any window
            // enlargement borrowed by the previous media before displaying it.
            onCapturePreviewZoomChanged?(id, CapturePreviewZoomChange(
                previousRelativeScale: 1, relativeScale: 1, isFit: true))
        }
        if focus == nil {
            // Deliver Fit after ownership transfers to Detail, including a
            // rapid return before the controller's layout debounce fires.
            preview.reset()
            workspaceViewport = nil
            capturePresentationRevision &+= 1
        }
    }

    /// Both task layouts edit one recoverable draft for each capture.
    func detailDraft(for capture: Capture) -> CaptureDraft {
        if let draft = drafts[capture.id] {
            if !draft.hasTitleChanges, draft.title != capture.title { draft.discardTitleEdit(from: capture) }
            touchDraft(capture.id)
            trimCleanDrafts()
            return draft
        }
        let draft = CaptureDraft(capture: capture)
        drafts[capture.id] = draft
        touchDraft(capture.id)
        observeDraft(draft, id: capture.id)
        trimCleanDrafts()
        return draft
    }

    func openExtendedCapture(_ id: UUID) {
        guard !isNavigationBlocked else { return }
        guard !isTutorialPresented else { return }
        if selectedCapture?.id != id || route != .detail { openCaptureDetails(id) }
        guard route == .detail, let capture = selectedCapture, capture.id == id,
              let draft = selectedDraft else { return }
        onOpenExtendedCapture?(capture, draft)
    }

    @discardableResult
    func postDetailComment(_ capture: Capture, draft: CaptureDraft) -> Bool {
        guard !draft.commentComposer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard draft.comment == capture.comment else {
            draft.message = "Save your recovered comment edit before posting a new comment."
            draft.hasError = true
            return false
        }
        do {
            if let id = draft.editingCommentID {
                try store.updateComment(capture, id: id, text: draft.commentComposer)
            } else {
                _ = try store.appendComment(capture, text: draft.commentComposer)
            }
            draft.adoptSavedComments(from: capture)
            persistDrafts()
            return true
        } catch {
            draft.message = "Could not save the comment: \(error.localizedDescription)"
            draft.hasError = true
            return false
        }
    }

    @discardableResult
    func setDetailReminder(_ capture: Capture, date: Date?) -> Bool {
        do {
            try store.update(capture, comment: capture.comment, reminderAt: date,
                             reminderTimeZoneID: date == nil ? nil : TimeZone.current.identifier)
            drafts[capture.id]?.adoptSavedReminder(from: capture)
            drafts[capture.id]?.message = date == nil ? "Reminder removed." : "Reminder saved."
            drafts[capture.id]?.hasError = false
            if date == nil { clearReminderFeedback(for: capture) }
            Task {
                if date == nil { await reminders.clearForCapture(capture.id) }
                else { await saveReminderAndReport(for: capture) }
            }
            return true
        } catch {
            let message = "Could not update this reminder: \(error.localizedDescription)"
            drafts[capture.id]?.message = message
            drafts[capture.id]?.hasError = true
            reportFailure(message)
            return false
        }
    }

    var canGoBack: Bool {
        aiWorkThreadCaptureID != nil || navigationHistory.canGoBack
            || (navigationHistory.entries.isEmpty && route == .detail && selectedCapture != nil)
    }
    var canGoForward: Bool { navigationHistory.canGoForward }
    private var hasWorkspaceNavigationBlocker: Bool { hasWorkspaceNavigationBlocker(allowArchivedCards: false) }
    private func hasWorkspaceNavigationBlocker(allowArchivedCards: Bool) -> Bool {
        isTutorialPresented || pendingRemoval != nil || pendingScratchpadRemoval != nil || pendingCardManagement != nil
            || showingProjectManagement || (showingArchivedCards && !allowArchivedCards) || store.hasPendingManagementRecovery
            || isArchiveOperationRunning || isDailyDropTargeted
            || navigationWindowInteractionBlocked || navigationValidationBlocked
    }
    /// The archive sheet owns its card controls. Its own presentation blocks
    /// navigation behind it, while every other admission guard still applies.
    func cardSelectionIsBlocked(insideArchivedCards: Bool = false) -> Bool {
        hasWorkspaceNavigationBlocker(allowArchivedCards: insideArchivedCards)
            || (route == .detail && selectedDraft?.hasUnresolvedValidation == true)
            || (route == .newTask && newTaskDraft.hasUnresolvedValidation)
            || workspaceZoom.isInteracting
    }
    var isWorkspaceInputBlocked: Bool {
        hasWorkspaceNavigationBlocker
            || (route == .detail && selectedDraft?.hasUnresolvedValidation == true)
            || (route == .newTask && newTaskDraft.hasUnresolvedValidation)
    }
    var isNavigationBlocked: Bool { isWorkspaceInputBlocked || workspaceZoom.isInteracting }
    var navigationInputBlocked: Bool { isNavigationBlocked }

    /// The single navigation command path. Native input adds responder/modal
    /// protection; views use these same methods and enabled state.
    func back() {
        if handleProjectManagementBack() { return }
        if handleAIWorkThreadBack() { return }
        moveInHistory(forward: false)
    }
    func forward() { moveInHistory(forward: true) }

    /// Explicit recovery can leave an invalid Detail draft without applying it.
    /// Ordinary history and route commands keep their validation gate.
    var canKeepDetailDraftAndGoBack: Bool {
        guard route == .detail, selectedDraft?.hasUnresolvedValidation == true, canGoBack,
              navigationDepth == 0, !hasWorkspaceNavigationBlocker, !workspaceZoom.isInteracting else { return false }
        let window = NSApp?.keyWindow
        return window?.attachedSheet == nil && window?.sheetParent == nil && NSApp?.modalWindow == nil
            && (window?.firstResponder as? NSTextView)?.hasMarkedText() != true
            && NSEvent.pressedMouseButtons & 1 == 0
    }

    @discardableResult
    func keepDetailDraftAndGoBack() -> Bool {
        guard canKeepDetailDraftAndGoBack else { return false }
        persistDrafts()
        guard draftPersistenceError == nil else { return false }
        return moveInHistory(forward: false, keepingInvalidDetailDraft: true)
    }

    func navigate(to destination: BoardRoute) {
        guard !isNavigationBlocked, destination != route else { return }
        beginNavigation(); defer { endNavigation() }
        route = destination
    }

    @discardableResult
    func navigateProject(_ project: String?, unfiledOnly: Bool = false, openContents: Bool = false) -> Bool {
        guard !isNavigationBlocked, project.map({ !workspace.isProjectArchived($0) }) ?? true else { return false }
        let previousWorkspace = navigationSnapshot().workspace
        let previousUnfiledOnly = workspace.explorerUnfiledOnly
        do { try workspace.selectProject(project, unfiledOnly: unfiledOnly) }
        catch { reportFailure(error.localizedDescription); return false }
        beginNavigation(previousWorkspace: previousWorkspace); defer { endNavigation() }
        if let previous = libraryProjectStorage, previous != project, projectPresentation[previous]?.resumeBatch != nil {
            projectPresentation[previous]?.resumeBatch = nil
        }
        libraryProjectStorage = project
        if openContents { workspace.showsOrbitProjectBoard = false }
        if workspace.explorerUnfiledOnly != previousUnfiledOnly { captureNavigationRevision &+= 1 }
        return true
    }

    func navigateWorkspaceMode(_ mode: WorkspaceMode) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        workspace.mode = mode
    }

    /// Nestable so an explicit date action that opens Search records one visit.
    func beginNavigation(previousWorkspace: NavigationWorkspacePresentation? = nil) {
        guard !isRestoringNavigation else { return }
        if navigationDepth == 0 {
            closeAIWorkThread()
            navigationTransitionRevision &+= 1
            WorkspaceZoomViewport.flushHistory()
            navigationFocusTarget = onCaptureNavigationFocus?()
            var current = navigationSnapshot()
            if let previousWorkspace { current.workspace = previousWorkspace }
            navigationHistory.updateCurrent(current)
        }
        navigationDepth += 1
    }

    func endNavigation() {
        guard !isRestoringNavigation, navigationDepth > 0 else { return }
        navigationDepth -= 1
        if navigationDepth == 0 {
            navigationFocusTarget = nil
            var destination = navigationSnapshot()
            if navigationHistory.current?.hasSameDestination(as: destination) == false {
                workspaceViewport = nil
                destination.workspaceViewport = nil
                if destination.route == .weekly {
                    weeklyColumnViewports = [:]
                    destination.weeklyColumnViewports = [:]
                }
            }
            navigationHistory.visit(destination)
            trimCleanDrafts()
        }
    }

    @discardableResult
    private func moveInHistory(forward: Bool, keepingInvalidDetailDraft: Bool = false) -> Bool {
        if keepingInvalidDetailDraft {
            guard !forward, canKeepDetailDraftAndGoBack else { return false }
        } else {
            guard !isNavigationBlocked, navigationDepth == 0 else { return false }
        }
        WorkspaceZoomViewport.flushHistory()
        let previousFocusTarget = navigationFocusTarget
        navigationFocusTarget = onCaptureNavigationFocus?()
        var nextHistory = navigationHistory
        // A system/direct-open detail has one known parent. Never fabricate a
        // next day or a Forward destination at an otherwise empty root.
        if nextHistory.entries.isEmpty, route == .detail {
            var parent = navigationSnapshot()
            parent.route = origin == .detail ? .inbox : origin
            parent.selectedCaptureID = nil
            parent.focus = nil
            nextHistory.updateCurrent(parent)
            nextHistory.visit(navigationSnapshot())
        } else { nextHistory.updateCurrent(navigationSnapshot()) }
        nextHistory = reconciledNavigationHistory(nextHistory)
        guard let snapshot = forward ? nextHistory.forward() : nextHistory.back() else { return false }
        do { try workspace.restoreNavigationScope(project: snapshot.project, presentation: snapshot.workspace) }
        catch {
            navigationFocusTarget = previousFocusTarget
            reportFailure(error.localizedDescription)
            return false
        }
        navigationHistory = nextHistory
        restoreNavigation(snapshot, workspaceCommitted: true)
        return true
    }

    /// Call only after a successful rename. Projects currently use exact names
    /// as identity; never guess which new project replaced a missing name.
    func projectWasRenamed(from oldName: String, to newName: String) {
        guard oldName != newName else { return }
        projectRenames[oldName] = newName
        if let presentation = projectPresentation.removeValue(forKey: oldName) {
            projectPresentation[newName] = presentation
        }
        if libraryProject == oldName { libraryProject = newName }
        if searchProject == oldName { searchProject = newName }
        reconcileNavigationHistory()
    }

    func reconcileNavigationHistory() {
        navigationHistory = reconciledNavigationHistory(navigationHistory)
    }

    private func reconciledNavigationHistory(_ history: NavigationHistory) -> NavigationHistory {
        // Resolve the live archive once per command, not once per history
        // entry. A hundred visits over a large archive remain one linear scan.
        let captures = store.captures
        let byID = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0) })
        let captureIDs = Set(byID.keys)
        // Empty scratchpad markers retain project identity, not a live note
        // destination. Effective pending text determines what the user sees.
        let pendingNotes = workspace.pendingScratchpadNotes
        let noteKeys = Set(workspace.snapshot.scratchpads.keys).union(pendingNotes.keys).filter { key in
            let text = pendingNotes[key]?.text ?? workspace.snapshot.scratchpads[key]?.text ?? ""
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var projectItemIDs: [String: Set<String>] = [:]
        let visibility = CardArchiveVisibility(workspace: workspace, records: captures)
        for capture in captures where !visibility.isArchived(capture) {
            let parent = capture.parentTaskID.flatMap { byID[$0] }
            let project = parent == nil ? capture.projectName : parent?.projectName
            projectItemIDs[WorkspaceSnapshot.projectKey(project), default: []].insert(ProjectWorkspaceIdentity.capture(capture.id))
        }
        for key in noteKeys {
            let text = pendingNotes[key]?.text ?? workspace.snapshot.scratchpads[key]?.text ?? ""
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !workspace.isNoteArchived(project: workspace.snapshot.scratchpads[key]?.projectName) {
                projectItemIDs[key, default: []].insert("note:" + key)
            }
        }
        let reconciliation = NavigationReconciliation(captureIDs: captureIDs,
            projects: Set(allProjectNames), activeProjects: Set(projectNames),
            presentationIDs: Set(captureIDs.map(ProjectWorkspaceIdentity.capture)).union(noteKeys.map { "note:" + $0 }),
            todayReceiptIDs: Set(captures.filter { $0.captureDay == currentDayKey && !visibility.isArchived($0) }.map { Self.todayReceiptItemID($0.id) }),
            noteKeys: noteKeys, projectItemIDs: projectItemIDs, projectRenames: projectRenames)
        var result = history
        result.reconcile { reconciliation.resolve($0) }
        return result
    }

    private func navigationSnapshot() -> NavigationSnapshot {
        var result = NavigationSnapshot()
        result.route = route; result.project = libraryProject
        result.selectedCaptureID = selectedCapture?.id
        result.selectedNoteProjectKey = selectedSearchNote.map { WorkspaceSnapshot.projectKey($0.projectName) }
        result.day = selectedDay; result.weekEndingDay = weekEndingDay; result.weeklyDays = customWeeklyDays
        result.timelineAIWorkFilter = timelineAIWorkFilter
        result.filter = filter; result.pinnedOnly = libraryPinnedOnly
        result.query = String(query.prefix(2_000)); result.searchProject = searchProject
        result.searchSessionRevision = searchSessionRevision
        result.searchUnfiledOnly = searchUnfiledOnly; result.searchSource = searchSource
        result.searchAIWorkFilter = searchAIWorkFilter
        result.searchScope = searchScope; result.searchDay = searchDay
        result.searchWeekEndingDay = searchWeekEndingDay; result.searchRangeStartDay = searchRangeStartDay
        result.searchRangeEndDay = searchRangeEndDay; result.searchContext = showSearchContext
        result.dailyScrollID = dailyScrollID; result.searchScrollID = searchScrollID
        result.searchDateAnchor = searchDateAnchor; result.searchSelectedResultID = searchSelectedResultID
        result.searchColumnScrollIDs = searchColumnScrollIDs; result.expandedHours = expandedAutomaticHours
        result.searchColumnViewports = searchColumnViewports; result.weeklyColumnViewports = weeklyColumnViewports
        result.focus = detailFocus; result.focusTarget = navigationFocusTarget
        result.workspace = NavigationWorkspacePresentation(mode: workspace.mode,
            selectedID: workspace.selectedCaptureID, source: workspace.sourceApplication,
            dateFilter: workspace.dateFilter, selectedDateRange: workspace.selectedDateRange, originFilter: workspace.originFilter,
            snippetsOnly: workspace.snippetsOnly, unfiledOnly: workspace.explorerUnfiledOnly,
            grouping: workspace.explorerGrouping, query: workspace.explorerQuery,
            dailyFiles: workspace.explorerShowsDailyFiles, showsOrbitProjectBoard: workspace.showsOrbitProjectBoard)
        result.workspaceViewport = workspaceViewport; result.todayPlanningScope = todayPlanningScope
        result.projectPresentation = libraryProject.flatMap { projectPresentation[$0] }
        result.returnContext = NavigationReturnContext(origin: origin, attachmentTaskID: attachmentReturnTaskID,
            creation: creationReturnRoute, auxiliary: auxiliaryReturnRoute, search: searchReturnRoute,
            searchFilter: searchReturnFilter, searchCreation: searchReturnCreationRoute,
            searchAuxiliary: searchReturnAuxiliaryRoute, searchCaptureID: searchReturnCaptureID,
            searchDetailID: searchDetailContext?.captureID, searchDetailOrigin: searchDetailContext?.origin ?? .daily,
            searchDetailAttachmentID: searchDetailContext?.attachmentReturnTaskID, searchDetailFocus: searchDetailContext?.focus)
        return result
    }

    private func restoreNavigation(_ snapshot: NavigationSnapshot, workspaceCommitted: Bool) {
        isRestoringNavigation = true
        defer {
            isRestoringNavigation = false
            navigationTransitionRevision &+= 1
            navigationRestorationRevision &+= 1
            onRestoreNavigationFocus?(snapshot.focusTarget)
        }
        precondition(workspaceCommitted)
        libraryProjectStorage = snapshot.project
        libraryPinnedOnly = snapshot.pinnedOnly
        selectedDay = snapshot.day; weekEndingDay = snapshot.weekEndingDay; customWeeklyDays = snapshot.weeklyDays
        timelineAIWorkFilter = snapshot.timelineAIWorkFilter
        filter = snapshot.filter
        if snapshot.belongsToSearchSession {
            searchSessionRevision = snapshot.searchSessionRevision
            query = snapshot.query; searchProject = snapshot.searchProject
            searchUnfiledOnly = snapshot.searchUnfiledOnly; searchSource = snapshot.searchSource
            searchAIWorkFilter = snapshot.searchAIWorkFilter
            searchScope = snapshot.searchScope; searchDay = snapshot.searchDay
            searchWeekEndingDay = snapshot.searchWeekEndingDay; searchRangeStartDay = snapshot.searchRangeStartDay
            searchRangeEndDay = snapshot.searchRangeEndDay; showSearchContext = snapshot.searchContext
            // Restore positions last: refinement observers intentionally clear them.
            searchScrollID = snapshot.searchScrollID
            searchDateAnchor = snapshot.searchDateAnchor; searchSelectedResultID = snapshot.searchSelectedResultID
            searchColumnScrollIDs = snapshot.searchColumnScrollIDs
            searchColumnViewports = snapshot.searchColumnViewports
        }
        dailyScrollID = snapshot.dailyScrollID; expandedAutomaticHours = snapshot.expandedHours
        weeklyColumnViewports = snapshot.weeklyColumnViewports
        workspaceViewport = snapshot.workspaceViewport; todayPlanningScope = snapshot.todayPlanningScope
        if let project = snapshot.project, let presentation = snapshot.projectPresentation { projectPresentation[project] = presentation }
        selectedCapture = snapshot.selectedCaptureID.flatMap { id in store.captures.first { $0.id == id } }
        selectedDraft = selectedCapture.flatMap { drafts[$0.id] }
        selectedSearchNote = snapshot.selectedNoteProjectKey.flatMap { workspace.snapshot.scratchpads[$0] }
        detailFocus = snapshot.focus; navigationFocusTarget = snapshot.focusTarget
        let context = snapshot.returnContext
        origin = context.origin; attachmentReturnTaskID = context.attachmentTaskID
        creationReturnRoute = context.creation; auxiliaryReturnRoute = context.auxiliary
        searchReturnRoute = context.search; searchReturnFilter = context.searchFilter
        searchReturnCreationRoute = context.searchCreation; searchReturnAuxiliaryRoute = context.searchAuxiliary
        searchReturnCaptureID = context.searchCaptureID
        searchDetailContext = context.searchDetailID.map { SearchDetailContext(captureID: $0,
            origin: context.searchDetailOrigin, attachmentReturnTaskID: context.searchDetailAttachmentID,
            focus: context.searchDetailFocus) }
        route = snapshot.route
    }

    /// Keep an open project in place after a robot drop. Timeline routes use
    /// their existing reveal command; project cards have their own filters and
    /// viewport, so resetting only the timeline would still hide this receipt.
    func revealRobotCapture(_ capture: Capture) {
        guard !isNavigationBlocked else { return }
        guard route == .library, workspace.mode == .collection,
              let project = libraryProject, capture.projectName == project else {
            showCaptureDay(capture)
            return
        }
        let previousWorkspace = navigationSnapshot().workspace
        var revealedWorkspace = previousWorkspace
        if !workspace.includesDate(capture.captureDay) {
            revealedWorkspace.selectedDateRange = nil
            revealedWorkspace.dateFilter = .anytime
        }
        if let source = revealedWorkspace.source, WorkspaceQuery.sourceName(capture) != source {
            revealedWorkspace.source = nil
        }
        if !revealedWorkspace.originFilter.includes(capture.captureOrigin) { revealedWorkspace.originFilter = .all }
        // The lobby reads workspace filters; the Contents view below reads its
        // project presentation. Commit both reveal paths before showing success.
        do { try workspace.restoreNavigationScope(project: project, presentation: revealedWorkspace) }
        catch { reportFailure(error.localizedDescription); return }
        beginNavigation(previousWorkspace: previousWorkspace); defer { endNavigation() }
        if !filter.includes(capture) { filter = .all }
        var presentation = projectPresentation[project] ?? ProjectNavigationPresentation()
        let type = ProjectWorkspaceFilter(rawValue: presentation.filterRawValue) ?? .all
        if !type.includes(.capture(capture)) { presentation.filterRawValue = ProjectWorkspaceFilter.all.rawValue }
        if !(presentation.selectedDateRange?.includes(day: capture.captureDay)
             ?? presentation.dateFilter.includes(capture.captureDay)) {
            presentation.selectedDateRange = nil
            presentation.dateFilter = .anytime
        }
        let identity = ProjectWorkspaceIdentity.capture(capture.id)
        presentation.selectedIDs = [identity]
        presentation.selectionAnchor = identity
        presentation.focusedID = identity
        presentation.viewport = NavigationViewportAnchor(itemID: identity)
        projectPresentation[project] = presentation
    }

    func showCaptureDay(_ capture: Capture) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        let archived = workspace.isCaptureArchived(capture, in: store.captures)
        if !archived && (libraryProject != nil || workspace.explorerUnfiledOnly) {
            let project = store.explorerProject(for: capture)
            if project != libraryProject {
                guard navigateProject(project, unfiledOnly: project == nil) else { return }
            }
        }
        let calendar = Calendar.current
        selectedDay = ProjectDateSelection.date(for: capture.captureDay, calendar: calendar)
            .map { calendar.startOfDay(for: $0) } ?? capture.capturedAt
        if !timelineAIWorkFilter.matches(capture) { timelineAIWorkFilter = AIWorkFilter() }
        filter = .all
        route = .daily
        setDailyScrollTarget(capture)
        if case .automaticHour(let hour) = dailyScrollID {
            expandedAutomaticHours.insert(hour)
        }
        if archived {
            status = AppStatusMessage(text: "This capture is archived. Day shows active captures.",
                                      severity: .warning)
        }
    }

    func moveDay(_ amount: Int) {
        guard !isNavigationBlocked else { return }
        beginNavigation(); defer { endNavigation() }
        guard let day = Calendar.current.date(byAdding: .day, value: amount, to: selectedDay),
              Calendar.current.startOfDay(for: day) <= Calendar.current.startOfDay(for: Date()) else { return }
        selectedDay = day
        dailyScrollID = nil
    }

    func didCapture(_ captures: [Capture]) {
        guard !captures.isEmpty else { return }
        let days = Set(captures.map(\.captureDay)).sorted()
        status = AppStatusMessage(text: "Saved \(captures.count == 1 ? "capture" : "\(captures.count) captures") · \(days.joined(separator: ", "))", severity: .success)
        previews.process(captures)
        contentIndex?.process(captures)
    }

    func didAutoCapture(_ captures: [Capture]) {
        guard !captures.isEmpty else { return }
        // The passive robot confirms automatic saves. Keep the board calm while
        // still scheduling local previews and publishing the live feed update.
        previews.process(captures)
        contentIndex?.process(captures)
        objectWillChange.send()
        Task { [weak self] in _ = await self?.clipboardRetention.cleanup() }
    }

    func retryContentIndex(_ capture: Capture) {
        contentIndex?.retry(capture)
    }

    func rebuildContentIndex() {
        guard let contentIndex else { return }
        Task {
            if await contentIndex.rebuildAll() {
                status = AppStatusMessage(text: "Rebuilding local text search in the background.", severity: .success)
            } else {
                status = AppStatusMessage(text: "Local text search is already running.", severity: .warning)
            }
        }
    }

    func reportFailure(_ message: String) {
        status = AppStatusMessage(text: message, severity: .error)
    }

    func reportCaptureResult(_ captures: [Capture], errors: [String]) {
        didCapture(captures)
        guard !errors.isEmpty else { return }
        let summary = (captures.isEmpty ? "Couldn’t save this capture. " : "Saved \(captures.count); some items failed. ") + errors.joined(separator: "\n")
        status = AppStatusMessage(text: summary, severity: captures.isEmpty ? .error : .warning)
    }

    /// The task form returns to Daily before macOS resolves notification permission.
    /// Keep failures visible there, even if the user never opens the task detail.
    func saveReminderAndReport(for capture: Capture) async {
        let revision = capture.reminderRevision
        let desiredDate = capture.reminderAt
        await reminders.saveReminder(for: capture)
        // A permission dialog or scheduling request may finish after a later
        // clear/edit/completion. Only the still-current request may show feedback.
        guard capture.reminderRevision == revision, capture.reminderAt == desiredDate,
              desiredDate != nil, !(capture.isTask && capture.isCompleted),
              store.captures.contains(where: { $0 === capture }) else { return }
        switch capture.notificationState {
        case "scheduled":
            status = AppStatusMessage(text: "Reminder scheduled.", severity: .success, reminderCaptureID: capture.id)
        case "denied", "pending":
            status = AppStatusMessage(text: "Reminder saved. Enable DaBin notifications in System Settings to receive alerts.", severity: .warning, reminderCaptureID: capture.id)
        case "failed":
            status = AppStatusMessage(text: "Reminder saved, but its notification could not be scheduled. Open the capture to retry.", severity: .error, reminderCaptureID: capture.id)
        default: return
        }
        reminderServiceFeedback = (capture.id, reminders.status)
    }

    private func clearReminderFeedback(for capture: Capture) {
        if status?.reminderCaptureID == capture.id { status = nil }
        if let feedback = reminderServiceFeedback, feedback.captureID == capture.id {
            // Do not erase service feedback that a newer operation replaced.
            if reminders.status == feedback.message { reminders.status = nil }
            reminderServiceFeedback = nil
        }
    }

    func saveDetail() {
        guard let capture = selectedCapture, let draft = selectedDraft else { return }
        saveDetail(capture: capture, draft: draft)
    }

    @discardableResult
    func renameCaption(_ capture: Capture, to title: String) -> Bool {
        let draft = drafts[capture.id]
        do {
            try store.renameCaption(capture, to: title)
            draft?.discardTitleEdit(from: capture)
            persistDrafts()
            return true
        } catch {
            if let draft {
                draft.validationIssue = .title
                draft.message = error.localizedDescription
                draft.hasError = true
            } else { reportFailure(error.localizedDescription) }
            return false
        }
    }

    func saveDetail(capture: Capture, draft: CaptureDraft) {
        guard store.captures.contains(where: { $0 === capture }) else {
            draft.message = "This capture is no longer available."
            draft.hasError = true
            return
        }
        var committedPlanning = draft.planning
        let editedTitle = draft.hasTitleChanges ? draft.title : nil
        if let editedTitle {
            do { _ = try capture.validatedTitle(editedTitle) }
            catch {
                draft.validationIssue = .title
                draft.message = error.localizedDescription
                draft.hasError = true
                return
            }
        }
        if capture.isTask {
            do { committedPlanning = try ChecklistDraftPolicy.committing(draft.pendingChecklistText, to: draft.planning) }
            catch { draft.validationIssue = .planning; draft.message = error.localizedDescription; draft.hasError = true; return }
            guard committedPlanning.isValid else {
                draft.validationIssue = .planning
                draft.message = "Check the task dates, estimate, and checklist before saving."
                draft.hasError = true
                return
            }
        }
        let resolvedReminder: Date?
        do { resolvedReminder = draft.reminderChanged ? try draft.resolvedReminder() : draft.reminder }
        catch { draft.validationIssue = .reminder; draft.message = error.localizedDescription; draft.hasError = true; return }
        if draft.reminderChanged, let reminder = resolvedReminder, reminder <= Date() {
            draft.validationIssue = .reminder
            draft.message = "Choose a reminder time in the future."
            draft.hasError = true
            return
        }
        draft.validationIssue = nil
        let changedReminder = draft.reminderChanged
        do {
            try store.update(capture, comment: draft.comment, reminderAt: resolvedReminder,
                             reminderTimeZoneID: resolvedReminder == nil ? nil : (changedReminder ? TimeZone.current.identifier : capture.reminderTimeZoneID),
                             planning: capture.isTask ? committedPlanning : nil, title: editedTitle)
            draft.adoptSavedReminder(from: capture)
            draft.title = capture.title
            if capture.isTask {
                draft.planning = committedPlanning
                draft.pendingChecklistText = ""
            }
            draft.adoptSavedPlanning(from: capture)
            draft.didSave()
            persistDrafts()
            if changedReminder {
                if capture.reminderAt == nil { clearReminderFeedback(for: capture) }
                Task {
                    if capture.reminderAt == nil { await reminders.clearForCapture(capture.id) }
                    else { await saveReminderAndReport(for: capture) }
                }
            }
        } catch {
            draft.message = "Could not save changes: \(error.localizedDescription)"
            draft.hasError = true
        }
    }

    func openOriginal(_ capture: Capture) {
        if capture.aiWork != nil {
            Task { await openAIWorkVersion(capture) }
            return
        }
        let url: URL?
        if let original = capture.originalURL, let parsed = URL(string: original),
           ["https", "http"].contains(parsed.scheme?.lowercased() ?? "") {
            url = parsed
        } else {
            url = store.managedURL(for: capture)
            if let file = url, !FileManager.default.fileExists(atPath: file.path) {
                reportFailure("The saved original is missing. Its capture and annotations are still available.")
                return
            }
        }
        guard let url else { reportFailure("No original file or link is available for this capture."); return }
        if !NSWorkspace.shared.open(url) { reportFailure("macOS could not open this original. Choose a compatible application in Finder.") }
    }

    /// External editors receive their own file. The expected size and digest are
    /// checked on that copy, before passing its URL to macOS.
    func openAIWorkVersion(_ capture: Capture, stagingRoot: URL? = nil,
                           open: ((URL) -> Bool)? = nil) async {
        let retention = AIWorkFileRetention(capture: capture)
        guard let work = capture.aiWork, let expected = retention.expectedVerification,
              let source = store.managedURL(for: capture), let filename = capture.originalFilename else {
            reportFailure(retention.afterVerification(false).detail)
            return
        }
        do {
            let staged = Task.detached(priority: .userInitiated) {
                try OutgoingFileSnapshot.prepare(source: source, filename: filename, stagingRoot: stagingRoot,
                                                  expected: expected)
            }
            let snapshot = try await withTaskCancellationHandler(operation: { try await staged.value },
                                                                  onCancel: { staged.cancel() })
            try Task.checkCancellation()
            guard store.currentCapture(id: capture.id)?.aiWork == work else {
                reportFailure("This capture is no longer available.")
                return
            }
            if let open {
                if !open(snapshot.url) { reportFailure("macOS could not open this copy of the saved version.") }
            } else if case .revealAfterOpenFailed = await AIWorkFileOpenPolicy.present(snapshot.url) {
                reportFailure("The saved copy could not be opened. Showing it in Finder.")
            }
        } catch is CancellationError { }
        catch {
            reportFailure(AIWorkFileRetention.unavailable.detail)
        }
    }

    /// Cards open the folder containing DaBin's preserved original. The import
    /// source may have moved or disappeared; the saved copy remains authoritative.
    func openOriginalFolder(_ capture: Capture) {
        guard capture.attachmentRelativePath != nil else {
            reportFailure("This capture has no original file.")
            return
        }
        showArchiveFolder(for: capture)
    }

    func showArchiveFolder(for capture: Capture? = nil) {
        do {
            let folder = try store.localArchiveFolderURL(for: capture)
            if !folderOpener(folder) { reportFailure("macOS could not open the local archive folder.") }
        } catch { reportFailure("Could not open the local archive: \(error.localizedDescription)") }
    }

    func showProjectFiles() {
        showProjectFiles(for: libraryProject, unfiledOnly: workspace.explorerUnfiledOnly)
    }

    func showProjectFiles(for project: String?, unfiledOnly: Bool) {
        do {
            let folder = project == nil && !unfiledOnly
                ? try store.localArchiveFolderURL() : try store.explorerFolderURL(project: project)
            if !folderOpener(folder) { reportFailure("Finder couldn’t open this project folder.") }
        } catch { reportFailure("Could not open project files: \(error.localizedDescription)") }
    }

    func retryReminder(_ capture: Capture) {
        Task { await saveReminderAndReport(for: capture) }
    }

    func setLinkPreviews(_ enabled: Bool) {
        previews.enabled = enabled
        if enabled { previews.process(store.captures.filter { $0.kind == .link && !$0.captureOrigin.isAutomatic }) }
        else { previews.cancelNetwork() }
        objectWillChange.send()
    }

    func setDailyScrollTarget(_ capture: Capture) {
        let card = dailyCaptureSnapshot.cards
            .first { $0.captures.contains(where: { $0.id == capture.id }) }
        dailyScrollID = card?.id
        guard route == .daily, let card else { return }
        // Materialize the lazy group first, then reveal the exact receipt even
        // when its card wraps onto a second line. A collapsed collection has
        // only its representative's marker until it is expanded.
        let marker = "capture:" + capture.id.uuidString
        let representative = card.captures.first.map { "capture:" + $0.id.uuidString }
        workspaceViewport = NavigationViewportAnchor(itemID: marker,
            neighbors: representative.flatMap { $0 == marker ? nil : [$0] } ?? [])
    }
}

// MARK: - Project and card organization

@MainActor extension AppState {
    func presentProjectManagement(project: String? = nil) {
        // The embedded manager leaves the editor and its draft in place. An unfinished
        // task's validation state must not prevent project archiving.
        guard !hasWorkspaceNavigationBlocker, !workspaceZoom.isInteracting else { return }
        closeAIWorkThread()
        managedProjectName = project ?? libraryProject
        showingProjectManagement = true
    }

    var canReturnFromProjectManagement: Bool {
        showingProjectManagement && !isArchiveOperationRunning && !workspaceZoom.isInteracting
    }

    /// The manager owns Back/Escape while visible: cancel its form first, then
    /// return to the mounted origin. Busy operations consume navigation safely.
    @discardableResult
    func handleProjectManagementBack() -> Bool {
        guard showingProjectManagement else { return false }
        if canReturnFromProjectManagement { projectManagementBackRequest &+= 1 }
        return true
    }

    func presentArchivedCards() {
        guard !isNavigationBlocked else { return }
        showingArchivedCards = true
    }

    func projectManagementItemCount(_ project: String) -> Int {
        ProjectWorkspaceContents.itemCount(in: project, captures: store.captures,
                                           scratchpad: workspace.scratchpad(project: project))
    }

    func projectDeletionDiscardsEdits(_ project: String) -> Bool {
        workspace.pendingScratchpadNotes[WorkspaceSnapshot.projectKey(project)] != nil
            || ProjectWorkspaceContents.captures(in: project, from: store.captures)
                .contains { drafts[$0.id]?.hasRecoverableEdits == true }
    }

    func projectDeletionMovesComposer(_ project: String) -> Bool {
        (!newNoteText.isEmpty && newNoteDestination?.projectName == project)
            || (newTaskDraft.hasChanges && newTaskDraft.destination?.projectName == project)
    }

    private func requireManagementAdmission(preservingDrafts: Bool = false) throws {
        guard !isImporting, !autoCapture.hasPendingInput, !clipboardRetention.isRunning,
              removingCaptureID == nil, !store.hasPendingManagementRecovery else {
            throw NSError(domain: "DaBin.Management", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Wait for the current save or cleanup to finish, then try again."])
        }
        guard preservingDrafts || !hasUnsavedDrafts else {
            throw NSError(domain: "DaBin.Management", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Save or discard your open drafts before organizing these items."])
        }
    }

    /// All awaits occur before the synchronous two-store commit. The final
    /// admission check and commit run in one MainActor turn.
    @discardableResult
    func manageProject(name: String, action: ProjectManagementAction) async throws -> ProjectManagementResult {
        guard !isArchiveOperationRunning, pendingRemoval == nil, pendingScratchpadRemoval == nil,
              pendingCardManagement == nil else { throw ArchiveBackupError.busy }
        // Deletion retires only drafts belonging to existing items in the
        // confirmed project. Other drafts can stay open during the transaction.
        let allowsDrafts = action.allowsOpenDrafts
        try requireManagementAdmission(preservingDrafts: allowsDrafts)
        if allowsDrafts { persistDrafts() }
        isArchiveOperationRunning = true
        defer { isArchiveOperationRunning = false }
        let affected = ProjectWorkspaceContents.captures(in: name, from: store.captures)
        let relocatesOriginals: Bool
        switch action {
        case .rename, .moveAll, .remove, .delete: relocatesOriginals = true
        case .archive, .restore: relocatesOriginals = false
        }
        if relocatesOriginals {
            for capture in affected {
                await previews.cancel(for: capture.id)
                await contentIndex?.cancel(for: capture.id)
            }
        }
        do {
            try Task.checkCancellation()
            try requireManagementAdmission(preservingDrafts: allowsDrafts)
            let result = try store.manageProject(name: name, action: action, workspace: workspace)
            reconcileManagedProject(result)
            captureLayoutRevision &+= 1
            if action == .delete { reconcileRemovedCards(Set(result.affectedCaptureIDs)) }
            if allowsDrafts { persistDrafts() }
            let message: String
            switch action {
            case .rename: message = "Project renamed."
            case .archive: message = "Project archived. Its content stays searchable."
            case .restore: message = "Project restored."
            case .moveAll: message = "All content moved to \(result.destinationProject ?? "Unfiled")."
            case .remove: message = "Project removed. Its content is kept in Unfiled."
            case .delete: message = "Project and contents moved to Recently Deleted."
            }
            status = AppStatusMessage(text: result.warning ?? message, severity: result.warning == nil ? .success : .warning)
            if action == .delete {
                for capture in affected { await reminders.clearForCapture(capture.id) }
            } else if relocatesOriginals && !store.hasPendingManagementRecovery {
                previews.process(affected); contentIndex?.process(affected)
            }
            return result
        } catch {
            if relocatesOriginals && !store.hasPendingManagementRecovery { previews.process(affected); contentIndex?.process(affected) }
            throw error
        }
    }

    func requestCardManagement(captures: [Capture], notes: [WorkspaceScratchpad] = [], action: CardManagementAction,
                               related: [Capture] = []) {
        guard !isArchiveOperationRunning, removingCaptureID == nil, pendingRemoval == nil,
              pendingScratchpadRemoval == nil, pendingCardManagement == nil else { return }
        let liveIDs = Set(store.captures.map(\.id))
        let chosen = Array(Dictionary(captures.filter { liveIDs.contains($0.id) }.map { ($0.id, $0) },
                                      uniquingKeysWith: { first, _ in first }).values)
        let ids = Set(chosen.map(\.id))
        let extras = related.filter { liveIDs.contains($0.id) && !ids.contains($0.id) }
        let allIDs = ids.union(extras.map(\.id))
        let uniqueNotes = Dictionary(notes.map { (WorkspaceSnapshot.projectKey($0.projectName), $0) },
                                     uniquingKeysWith: { first, _ in first }).values.sorted {
            WorkspaceSnapshot.projectKey($0.projectName) < WorkspaceSnapshot.projectKey($1.projectName)
        }
        let count = chosen.filter { $0.parentTaskID.map { !ids.contains($0) } ?? true }.count + uniqueNotes.count
        guard count > 0 else { return }
        pendingCardManagement = CardManagementRequest(captureIDs: allIDs,
            familyIDs: Set((chosen + extras).flatMap { store.captureFamily(for: $0) }.map(\.id)),
            notes: uniqueNotes, action: action, itemCount: count,
            versionCount: extras.filter { $0.aiWork?.operation != "referenced" }.count,
            referenceCount: extras.filter { $0.aiWork?.operation == "referenced" }.count)
    }

    func confirmCardManagement() {
        guard let request = pendingCardManagement else { return }
        pendingCardManagement = nil
        Task { await performCardManagement(request) }
    }

    private func requireSavedEditsForRemoval(_ ids: Set<UUID>) throws {
        if let edited = store.captures.first(where: { ids.contains($0.id) && drafts[$0.id]?.hasRecoverableEdits == true }) {
            throw ProjectManagementError.invalid("Open “\(CaptureCardPreviewPolicy.title(edited))” and save or discard its edits before deleting it.")
        }
    }

    /// Restore is reversible and needs no second confirmation in Archived cards.
    @discardableResult
    func restoreArchivedCards(captures: [Capture], notes: [WorkspaceScratchpad] = []) async -> Bool {
        let ids = Set(captures.map(\.id))
        let request = CardManagementRequest(captureIDs: ids,
            familyIDs: Set(captures.flatMap { store.captureFamily(for: $0) }.map(\.id)),
            notes: notes, action: .restore, itemCount: ids.count + notes.count)
        return await performCardManagement(request)
    }

    @discardableResult private func performCardManagement(_ request: CardManagementRequest) async -> Bool {
        guard !isArchiveOperationRunning else { return false }
        do { try requireManagementAdmission(preservingDrafts: true) }
        catch { reportFailure(error.localizedDescription); return false }
        isArchiveOperationRunning = true
        defer { isArchiveOperationRunning = false }
        let affected = store.captures.filter { request.familyIDs.contains($0.id) }
        if request.action == .trash {
            for capture in affected {
                await previews.cancel(for: capture.id)
                await contentIndex?.cancel(for: capture.id)
            }
        }
        do {
            try Task.checkCancellation()
            try requireManagementAdmission(preservingDrafts: true)
            if request.action == .trash { try requireSavedEditsForRemoval(request.familyIDs) }
            let current = store.captures.filter { request.captureIDs.contains($0.id) }
            guard Set(current.map(\.id)) == request.captureIDs,
                  Set(current.flatMap { store.captureFamily(for: $0) }.map(\.id)) == request.familyIDs else {
                throw NSError(domain: "DaBin.Management", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "The selected cards changed. Select them again to review the current items."])
            }
            let result = try store.manageCards(captureIDs: request.captureIDs, notes: request.notes,
                                               action: request.action, workspace: workspace)
            captureLayoutRevision &+= 1
            if request.action == .trash { reconcileRemovedCards(Set(result.affectedCaptureIDs)) }
            else { reconcileNavigationHistory() }
            let message: String
            switch request.action {
            case .archive: message = "Items archived. Restore them from Archived cards."
            case .restore: message = "Items restored."
            case .trash: message = "Items moved to Recently Deleted."
            }
            status = AppStatusMessage(text: result.warning ?? message, severity: result.warning == nil ? .success : .warning)
            if request.action == .trash {
                for capture in affected { await reminders.clearForCapture(capture.id) }
            }
            return true
        } catch {
            if request.action == .trash && !store.hasPendingManagementRecovery { previews.process(affected); contentIndex?.process(affected) }
            reportFailure(error.localizedDescription)
            return false
        }
    }

    private func reconcileRemovedCards(_ ids: Set<UUID>) {
        for id in ids { retireDraft(id) }
        // The legacy Undo restores one capture family or one note. Do not
        // advertise it for a mixed transaction that it could only partly undo.
        undoRemovalIDs = []
        undoScratchpadRemovalID = nil
        dailyScrollID = nil
        if let id = searchScrollID, ids.contains(id) { searchScrollID = nil }
        if let capture = selectedCapture, ids.contains(capture.id) {
            selectedCapture = nil; selectedDraft = nil; detailFocus = nil
            if route == .detail { route = .library }
        }
        if let note = selectedSearchNote,
           workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey(note.projectName)]?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            selectedSearchNote = nil
            if route == .searchNote { route = .search }
        }
        reconcileNavigationHistory()
    }

    private func reconcileManagedProject(_ result: ProjectManagementResult) {
        let source = result.sourceProject, destination = result.destinationProject
        libraryProjectStorage = workspace.selectedProject
        if result.action != .restore { explorerInput.invalidateUndoForManagedProject(source) }
        switch result.action {
        case .rename:
            if let destination {
                projectRenames[source] = destination
                if collapsedTaskProjectKeys.remove(WorkspaceSnapshot.projectKey(source)) != nil {
                    collapsedTaskProjectKeys.insert(WorkspaceSnapshot.projectKey(destination))
                }
                if let presentation = projectPresentation.removeValue(forKey: source) { projectPresentation[destination] = presentation }
                if searchProject == source { searchProject = destination }
            }
        case .remove, .delete:
            collapsedTaskProjectKeys.remove(WorkspaceSnapshot.projectKey(source))
            projectPresentation.removeValue(forKey: source)
            if searchProject == source { searchProject = nil }
        case .archive, .restore, .moveAll: break
        }
        switch result.action {
        case .rename, .moveAll, .remove, .delete:
            manualInput.remapPendingProject(from: source, to: destination)
            robotInput?.remapPendingProject(from: source, to: destination)
            if reMarkableSync.selectedProject == source { reMarkableSync.selectedProject = destination }
            aiWorkSync.remapDestination(from: source, to: destination)
            autoCapture.remapPendingProject(from: source, to: destination)
            shelfInput.remapPendingProject(from: source, to: destination)
            voiceRecording.remapPendingProject(from: source, to: destination)
            if result.action == .delete {
                if selectedSearchNote?.projectName == source { selectedSearchNote = nil; if route == .searchNote { route = .search } }
            } else { relocateProjectNote(from: source, to: destination) }
        case .archive:
            manualInput.remapPendingProject(from: source, to: nil)
            robotInput?.remapPendingProject(from: source, to: nil)
            if reMarkableSync.selectedProject == source { reMarkableSync.selectedProject = nil }
            aiWorkSync.remapDestination(from: source, to: nil)
            autoCapture.remapPendingProject(from: source, to: nil)
            shelfInput.remapPendingProject(from: source, to: nil)
            voiceRecording.remapPendingProject(from: source, to: nil)
        case .restore: break
        }
        if let note = selectedSearchNote {
            selectedSearchNote = workspace.snapshot.scratchpads[WorkspaceSnapshot.projectKey(note.projectName)]
        }
        if result.action == .archive || result.action == .restore {
            // Drafts retain their chosen project even when it is archived.
            // Do not retarget unrelated work or discard partially edited fields.
            if newNoteText.isEmpty { newNoteDestination = nil }
            if !newTaskDraft.hasChanges { newTaskDraft.destination = nil }
        } else if result.action == .delete {
            if newNoteDestination?.projectName == source {
                newNoteDestination = newNoteText.isEmpty ? nil : ComposerDestination(projectName: nil)
            }
            if newTaskDraft.destination?.projectName == source {
                newTaskDraft.destination = newTaskDraft.hasChanges ? ComposerDestination(projectName: nil) : nil
            }
        } else {
            newNoteDestination = nil; newTaskDraft.destination = nil
        }
        reconcileNavigationHistory()
        projectRenames.removeAll()
    }

    private func relocateProjectNote(from source: String, to destination: String?) {
        let oldKey = WorkspaceSnapshot.projectKey(source), newKey = WorkspaceSnapshot.projectKey(destination)
        func item(_ id: String) -> String { id == "note:" + oldKey ? "note:" + newKey : id }
        func anchor(_ value: NavigationViewportAnchor) -> NavigationViewportAnchor {
            NavigationViewportAnchor(itemID: item(value.itemID), offset: value.offset, neighbors: value.neighbors.map(item))
        }
        func presentation(_ value: ProjectNavigationPresentation) -> ProjectNavigationPresentation {
            var next = value
            next.selectedIDs = Set(next.selectedIDs.map(item)); next.selectionAnchor = next.selectionAnchor.map(item)
            next.previewedItemID = next.previewedItemID.map(item)
            next.focusedID = next.focusedID.map(item); next.viewport = next.viewport.map(anchor)
            return next
        }
        searchSelectedResultID = searchSelectedResultID.map(item)
        searchColumnScrollIDs = searchColumnScrollIDs.mapValues(item)
        searchColumnViewports = searchColumnViewports.mapValues(anchor)
        weeklyColumnViewports = weeklyColumnViewports.mapValues(anchor)
        workspaceViewport = workspaceViewport.map(anchor)
        projectPresentation = projectPresentation.mapValues(presentation)
        if selectedSearchNote?.projectName == source { selectedSearchNote = workspace.snapshot.scratchpads[newKey] }
        navigationHistory.reconcile { snapshot in
            var next = snapshot
            if next.selectedNoteProjectKey == oldKey { next.selectedNoteProjectKey = newKey }
            next.searchSelectedResultID = next.searchSelectedResultID.map(item)
            next.searchColumnScrollIDs = next.searchColumnScrollIDs.mapValues(item)
            next.searchColumnViewports = next.searchColumnViewports.mapValues(anchor)
            next.weeklyColumnViewports = next.weeklyColumnViewports.mapValues(anchor)
            next.workspaceViewport = next.workspaceViewport.map(anchor)
            next.projectPresentation = next.projectPresentation.map(presentation)
            return next
        }
    }
}
