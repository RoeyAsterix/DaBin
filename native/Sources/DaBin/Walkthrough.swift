import AVFoundation
import SwiftUI

enum DaBinTutorialStep: String, CaseIterable, Identifiable {
    case createProject, capture, automation, dragOut, captureActions, today, voice
    case projects, remarkable, search, filter, day, week, appearance, finish

    static let ordered = allCases
    var id: String { rawValue }

    var destination: BoardRoute {
        switch self {
        case .createProject, .projects: return .library
        case .capture, .dragOut, .captureActions: return .inbox
        case .automation, .remarkable, .appearance, .finish: return .settings
        case .today, .voice: return .reminders
        case .search, .filter: return .search
        case .day: return .daily
        case .week: return .weekly
        }
    }

    var title: String {
        switch self {
        case .createProject: return "Give this job a home"
        case .capture: return "Drop the proof on me"
        case .automation: return "Let me catch the next copy"
        case .dragOut: return "Send the proof to Mail"
        case .captureActions: return "Make the proof a task"
        case .today: return "Set an approval reminder"
        case .voice: return "Keep the client’s exact words"
        case .projects: return "File the loose reference"
        case .remarkable: return "Bring the sketchbook off the tablet"
        case .search: return "What was that ink called?"
        case .filter: return "Find just the task"
        case .day: return "Revisit Tuesday’s captures"
        case .week: return "See the week’s task history"
        case .appearance: return "Make the workspace fit"
        case .finish: return "Choose where to find me"
        }
    }

    var message: String {
        switch self {
        case .createProject:
            return "Let’s get a sample print proof approved. Open the project picker, choose New project, enter Print studio, then choose Create project."
        case .capture:
            return "Drag a file, image, link or text to my camera island or screen corner. When I appear, drop it on me. Here’s the print proof in Captions."
        case .automation:
            return "The eye starts Auto Capture. Clipboard saves text, links, images and files you copy in other apps. Enable Screenshots and pick a folder to catch new shots there."
        case .dragOut:
            return "Drag the proof card into a Mail draft to attach the image. Drag text, links or files into other Mac apps that accept them. Your original stays in DaBin."
        case .captureActions:
            return "Open the proof to read comments below its preview. Back on the card, choose More → Turn into task. Its image stays with the task."
        case .today:
            return "Choose Add reminder on the task and pick Wednesday at 10. When I bring out the clock, click me or the clock to open the task."
        case .voice:
            return "Choose + → Voice recording for Mac audio and optional mic. Stop & save, then choose Transcribe in English. Download the model once to transcribe on your Mac."
        case .projects:
            return "File the reference in Print studio. Pin the card to keep it on your Shelf. For repeated saves, give the project a shortcut in Manage projects."
        case .remarkable:
            return "At the bottom of Settings → Storage, choose a project and connect the reMarkable companion’s local folder or a folder of exported PDFs. Choose View notes to open the copies."
        case .search:
            return "Type “blue ink” in the search field on any tab. I’ll find those words in the proof and the voice memo. Search includes text recognized in supported saved images and documents."
        case .filter:
            return "Keep “blue ink” in the search field and choose the Tasks filter. Only the proof task remains. You can also narrow results by project, date or source."
        case .day:
            return "Open Captions and choose Day. Pick Tuesday on the calendar to see what you dropped or copied, with each item’s original time."
        case .week:
            return "Choose Week to see your saved items by day. Filter to Tasks and the proof appears on Tuesday, the day you captured it. Its reminder is still Wednesday."
        case .appearance:
            return "In Settings, open Appearance to choose colors and a window size. Resize DaBin to fit your desk, then use the current dimensions as your default."
        case .finish:
            return "In Settings → Buddy, pick the island, a corner, or either on approach. Choose a corner for external displays. Double-click my head to tuck me away. Click me to reopen."
        }
    }

    var symbol: String {
        switch self {
        case .createProject: return "folder.badge.plus"
        case .capture: return "tray.and.arrow.down"
        case .automation: return "eye"
        case .dragOut: return "arrow.up.forward.square"
        case .captureActions: return "checklist"
        case .today: return "bell"
        case .voice: return "waveform"
        case .projects: return "folder"
        case .remarkable: return "book.closed"
        case .search: return "magnifyingglass"
        case .filter: return "line.3.horizontal.decrease.circle"
        case .day: return "calendar.day.timeline.left"
        case .week: return "calendar"
        case .appearance: return "paintpalette"
        case .finish: return "face.smiling"
        }
    }

    var targetCandidates: [DaBinTutorialTarget] {
        switch self {
        case .createProject: return [.projectPicker, .routeBody]
        case .projects: return [.sampleProjectChip, .projectPicker, .routeBody]
        case .capture: return [.sampleDropZone, .captureFeed, .routeBody]
        case .automation: return [.recordControl, .automaticCapture, .routeBody]
        case .dragOut: return [.sampleDragSource, .captureFeed, .routeBody]
        case .captureActions: return [.captureActions, .captureFeed, .routeBody]
        case .today: return [.sampleReminder, .todayControls, .routeBody]
        case .voice: return [.createMenu, .mainViews]
        case .remarkable: return [.notebookImport, .routeBody]
        case .search: return [.searchField, .routeBody]
        case .filter: return [.searchFilters, .searchField, .routeBody]
        case .day: return [.timelineModes, .calendarPicker, .routeBody]
        case .week: return [.calendarPicker, .captureFilters, .timelineModes, .routeBody]
        case .appearance: return [.appearance, .routeBody]
        case .finish: return [.robotHome, .routeBody]
        }
    }
}

@MainActor
final class DaBinTutorialController: ObservableObject {
    @Published private(set) var isPresented = false
    @Published private(set) var stepIndex = 0
    @Published private(set) var narrationEnabled = false
    @Published private(set) var displayBeat: WalkthroughBeat = .before
    private var speaker: AVSpeechSynthesizer?
    private var returnRoute: BoardRoute?
    private var returnSearchDateAnchor: String?
    private var returnDropTargeted = false
    private var returnWeeklySearchActionsPresented = false

    var step: DaBinTutorialStep { DaBinTutorialStep.ordered[stepIndex] }
    var stepCount: Int { DaBinTutorialStep.ordered.count }
    var canGoBack: Bool { stepIndex > 0 }
    var isLastStep: Bool { stepIndex == stepCount - 1 }

    func start(in state: AppState) {
        if !isPresented {
            returnRoute = state.route
            returnSearchDateAnchor = state.searchDateAnchor
            returnDropTargeted = state.isDailyDropTargeted
            returnWeeklySearchActionsPresented = state.weeklySearchActionsPresented
        }
        stepIndex = 0
        isPresented = true
        state.setTutorialPresented(true)
        presentCurrentStep(in: state)
    }

    func goBack(in state: AppState) {
        guard isPresented, stepIndex > 0 else { return }
        stepIndex -= 1
        presentCurrentStep(in: state)
    }

    func advance(in state: AppState) {
        guard isPresented else { return }
        guard !isLastStep else { finish(in: state); return }
        stepIndex += 1
        presentCurrentStep(in: state)
    }

    func finish(in state: AppState) {
        guard isPresented else { return }
        narrationEnabled = false
        speaker?.stopSpeaking(at: .immediate)
        speaker = nil
        let destination = returnRoute ?? .settings
        let searchDateAnchor = returnSearchDateAnchor
        let dropTargeted = returnDropTargeted
        isPresented = false
        returnRoute = nil
        state.setTutorialPresented(false)
        state.route = destination
        state.searchDateAnchor = searchDateAnchor
        state.isDailyDropTargeted = dropTargeted
        state.weeklySearchActionsPresented = returnWeeklySearchActionsPresented
    }

    func restoreCurrentStep(in state: AppState) {
        applyCurrentStep(in: state)
    }

    func show(_ beat: WalkthroughBeat, for chapter: DaBinTutorialStep) {
        guard isPresented, step == chapter, displayBeat != beat else { return }
        displayBeat = beat
    }

    private func presentCurrentStep(in state: AppState) {
        displayBeat = .before
        applyCurrentStep(in: state)
        if narrationEnabled { speakCurrentStep() }
        else { AccessibilityAnnouncement.post("\(step.title). \(step.message)") }
    }

    func toggleNarration() {
        guard isPresented else { return }
        narrationEnabled.toggle()
        if narrationEnabled { speakCurrentStep() }
        else { speaker?.stopSpeaking(at: .immediate) }
    }

    func speakCurrentStep() {
        guard isPresented, narrationEnabled else { return }
        let synthesizer = speaker ?? AVSpeechSynthesizer()
        speaker = synthesizer
        synthesizer.stopSpeaking(at: .immediate)
        let explanation = AVSpeechUtterance(string: "\(step.title). \(step.message)")
        explanation.voice = AVSpeechSynthesisVoice(language: "en-US")
        synthesizer.speak(explanation)
    }

    private func applyCurrentStep(in state: AppState) {
        state.route = step.destination
        state.isDailyDropTargeted = step == .capture
    }
}
