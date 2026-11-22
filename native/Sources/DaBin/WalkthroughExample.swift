import Foundation

enum WalkthroughBeat: CaseIterable {
    case before, action, result
}

/// Reconstruct one fictional job at the requested step. Back and Replay work
/// without touching a store, clipboard, recording session or user's settings.
struct WalkthroughExample {
    static let projectName = "Print studio"
    static let otherProject = "Stationery"
    static let proofTitle = "Blue ink proof"
    static let noteTitle = "Press notes"
    static let noteText = "Use uncoated paper for the final run."
    static let voiceTitle = "Press check"
    static let voiceQuote = "Keep the blue ink."

    let paper: Capture
    let proof: Capture
    let copiedFile: Capture
    let screenshot: Capture
    let notebook: Capture
    let voice: Capture
    let captures: [Capture]
    let projectCreated: Bool
    let query: String
    let searchFilter: CaptureFilter
    let historyFilter: CaptureFilter
    let selectedIDs: Set<UUID>

    init(step: DaBinTutorialStep, beat: WalkthroughBeat) {
        let prior = DaBinTutorialStep.ordered.prefix { $0 != step }
        func finished(_ chapter: DaBinTutorialStep) -> Bool {
            prior.contains(chapter) || (step == chapter && beat == .result)
        }
        projectCreated = finished(.createProject)

        paper = Capture(id: Self.id(1), capturedAt: Self.date(11), kind: .text,
                        originalText: "The invitation fits an A6 envelope.", title: "Paper sizes")
        if finished(.projects) { paper.projectName = Self.projectName }

        proof = Capture(id: Self.id(2), capturedAt: Self.date(12), kind: .image,
                        originalFilename: "blue-ink-proof.png", contentType: "public.png", title: Self.proofTitle)
        proof.hasCustomTitle = true
        proof.previewDescription = "Blue ink on uncoated paper"
        proof.indexedText = "Compare the blue ink on uncoated paper."
        proof.projectName = Self.projectName
        if finished(.captureActions) {
            proof.setConvertedToTask(true)
            let due = Self.date(13, hour: 12)
            proof.setTaskPlanning(TaskPlanning(plannedDay: CaptureCalendar.dayString(due), deadline: due))
        }
        if finished(.today) { proof.reminderAt = Self.date(13, hour: 10) }

        copiedFile = Capture(id: Self.id(4), capturedAt: Self.date(12, hour: 13), kind: .pdf,
            originalFilename: "Paper specification.pdf", contentType: "com.adobe.pdf", title: "Paper specification",
            receipt: .automatic(.automaticClipboard, actionID: Self.id(14), sourceApplicationName: "Finder"))
        copiedFile.projectName = Self.projectName
        screenshot = Capture(id: Self.id(5), capturedAt: Self.date(12, hour: 14), kind: .image,
            originalFilename: "Paper swatches.png", contentType: "public.png", title: "Paper swatches",
            receipt: .automatic(.automaticScreenshot, actionID: Self.id(15)))
        screenshot.projectName = Self.projectName

        voice = Capture(id: Self.id(3), capturedAt: Self.date(13), kind: .file, contentType: "public.mpeg-4-audio",
                        title: Self.voiceTitle)
        voice.projectName = Self.projectName
        voice.hasCustomTitle = true
        var recording = VoiceCaptionMetadata(recordingID: voice.id, duration: 3, sources: [.macAudio, .microphone])
        if finished(.voice) {
            recording.transcriptState = .ready
            recording.transcript = Self.voiceQuote
            voice.indexedText = recording.searchableText
        }
        voice.setVoiceMetadata(recording)

        notebook = Capture(id: Self.id(6), capturedAt: Self.date(13, hour: 11), kind: .pdf,
            originalFilename: "Notebook.pdf", contentType: "com.adobe.pdf", title: "Press-room sketchbook",
            receipt: CaptureReceiptContext(origin: .manual, automaticActionID: nil,
                sourceApplicationName: "reMarkable", sourceApplicationBundleIdentifier: "com.remarkable.desktop"))
        notebook.hasCustomTitle = true
        notebook.projectName = Self.projectName

        var saved = [paper]
        if finished(.capture) { saved.append(proof) }
        if finished(.automation) { saved.append(contentsOf: [copiedFile, screenshot]) }
        if finished(.voice) { saved.append(voice) }
        if finished(.remarkable) { saved.append(notebook) }
        captures = saved
        selectedIDs = step == .projects && beat == .action ? [paper.id] : []

        switch step {
        case .findApproved: query = beat == .before ? "" : (beat == .action ? "keep the proposal" : WalkthroughApprovedJob.prompt)
        case .search: query = beat == .before ? "" : (beat == .action ? "blue" : "blue ink")
        case .filter: query = "blue ink"
        default: query = ""
        }
        searchFilter = step == .filter && beat == .result ? .tasks : .all
        historyFilter = step == .week && beat == .result ? .media : .all
    }

    var projectOrder: [String] { projectCreated ? [Self.projectName, Self.otherProject] : [Self.otherProject] }

    var searchResults: [Capture] {
        CaptureSearch.groups(captures: captures, query: query, filter: searchFilter, includeContext: false)
            .flatMap { $0.entries.map(\.capture) }
    }

    var week: WeeklyCaptureSnapshot {
        WeeklyCaptureSnapshot(captures: captures, days: (11...17).map { Self.date($0) }, filter: historyFilter) { !$0.isTask }
    }

    var todayTasks: [Capture] { TaskPlanningPolicy.today(captures, at: Self.date(13)) }

    // Stable identifiers and local civil dates keep every replay identical, including across time zones.
    private static func id(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "4D41432D-4441-4249-8000-%012d", suffix))!
    }

    private static func date(_ day: Int, hour: Int = 12) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: day, hour: hour))!
    }
}
