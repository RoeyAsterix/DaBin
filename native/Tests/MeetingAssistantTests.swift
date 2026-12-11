import Foundation

@main @MainActor
struct MeetingAssistantTests {
    static func main() async throws {
        try checkConversationAnalysis()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinMeeting-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("fictional.m4a")
        try Data("Fixture original bytes".utf8).write(to: fixture)
        let archive = root.appendingPathComponent("Archive")
        let store = try CaptureStore(root: archive)
        let start = ISO8601DateFormatter().date(from: "2026-12-08T23:59:56Z")!
        let zone = TimeZone(secondsFromGMT: 0)!
        let evidence = "I'll send the final PDF by 2026-12-17."
        let note = MeetingNote(text: "Reference https://example.com/blue?proof=1", seconds: 7)
        let action = MeetingFollowUp(title: "Send final PDF", evidence: evidence, seconds: 18)
        let recap = MeetingRecap(summary: "The board settled the print budget.", decisions: ["Blue cover approved"], followUps: [action])
        var voice = VoiceCaptionMetadata(duration: 120, sources: [.macAudio, .microphone])
        voice.transcript = "Maya: The blue cover is approved. Daniel: " + evidence
        voice.segments = [.init(startTime: 0, endTime: 7, text: "The blue cover is approved."),
                          .init(startTime: 18, endTime: 23, text: evidence)]
        voice.transcriptState = .ready
        voice.meeting = MeetingNotes(language: .english, notes: [note], recap: recap)
        let capture = try await store.importVoiceCaption(fixture, metadata: voice, title: "Design review", at: start,
                                                        timeZone: zone, projectName: "Printing", parentTask: nil)
        let duplicate = try await store.importVoiceCaption(fixture, metadata: voice, title: "Duplicate", at: start,
                                                          timeZone: zone, projectName: "Printing", parentTask: nil)
        try expect(capture === duplicate && capture.captureDay == "2026-12-08", "Recovery does not duplicate the meeting or move it to the processing date")
        let groups = ExplorerQuery.sections(store.captures, grouping: .date)
        try expect(groups.count == 1 && groups.first?.id == "2026-12-08" && groups.first?.captures.count == 1,
                   "The date grouping includes the meeting once on its original day")
        try expect(capture.indexedText.contains("print budget") && capture.indexedText.contains("proof=1") && capture.indexedText.contains(evidence),
                   "Recap, links in notes and transcript use the normal search index")
        try expect(voice.searchableText == voice.transcript, "The searchable transcript remains unchanged for evidence validation")
        let input = MeetingRecapInput(metadata: voice, meeting: voice.meeting!)
        try expect(input.passages.last?.seconds == 18 && input.passages.last?.text == evidence,
                   "The draft preserves transcript evidence and its recording position")
        try expect(MeetingCommitments.literalTitle(in: "Daniel: I'll send the final PDF by next Tuesday.") == "Send the final PDF",
                   "Literal commitments are retained even if the note model misses them")
        try expect(MeetingCommitments.literalTitle(in: "We could send a video someday.") == nil
                   && MeetingCommitments.isCompletedDecision("We decided to use the blue cover."),
                   "Discussion and completed decisions are not literal follow-ups")
        try expect(MeetingCommitments.clauses("העיצוב אושר אני אשלח את הקובץ אני אבדוק את הכתובת").count == 3,
                   "A Hebrew transcript without punctuation still separates commitments")
        let links = DetectedWebLinks.urls(in: [note.text + ". www.example.org and file:///private/meeting.pdf",
                                               "https://example.com/blue?proof=1", "https://user:secret@example.com"])
        try expect(links.map(\.host) == ["example.com", "www.example.org"], "Deduplicated web links exclude file URLs and credential-bearing links")
        let attributed = DetectedWebLinks.attributed("עברית " + note.text)
        let attributedLinks = attributed?.runs.compactMap { $0[AttributeScopes.FoundationAttributes.LinkAttribute.self] }
        try expect(attributedLinks?.first?.absoluteString == "https://example.com/blue?proof=1",
                   "Clickable link attributes preserve a URL in Hebrew text")
        let selectedReminder = Date().addingTimeInterval(3_600)
        let deadline = AssistanceTaskDeadline.stated(in: evidence, timeZone: zone)
        let task = try MeetingTaskCreation.create(action, title: "Send the press PDF", deadline: deadline,
                                                   reminder: selectedReminder, source: capture, store: store)
        let retry = try MeetingTaskCreation.create(action, title: "Retried draft", deadline: nil, reminder: nil, source: capture, store: store)
        try expect(task === retry && task.projectName == "Printing" && task.title == "Send the press PDF"
                   && task.reminderAt == selectedReminder && task.taskPlanning?.deadline == deadline
                   && task.taskPlanning?.assistanceOrigin?.sourceID == capture.id,
                   "Review creates one task with its project, provenance, deadline and reminder")
        try expect(!capture.isTask && capture.captureDay == "2026-12-08", "Creating a follow-up leaves the original meeting in Captions")
        try VoiceTranscriptionController(store: store).saveEditedTranscript("Corrected transcript", for: capture)
        try expect(capture.voiceMetadata?.meeting?.recapNeedsRefresh == true, "Transcript correction flags the saved recap for refresh")
        do {
            _ = try MeetingTaskCreation.create(action, title: "Stale task", deadline: nil, reminder: nil, source: capture, store: store)
            throw TestFailure.assertion("Stale evidence must prevent task creation")
        } catch is CaptureStoreError {}
        let restored = try CaptureStore(root: archive)
        try expect(restored.currentCapture(id: capture.id)?.voiceMetadata?.meeting?.recap == recap,
                   "Meeting notes and recap survive an archive reopen")
        try expect(restored.currentCapture(id: task.id)?.reminderAt == selectedReminder, "The task reminder survives reopen")
        try await checkMeetingTitles(store: store, archive: archive, file: fixture, date: start, zone: zone)
        try await checkActionIdentity(store: store, archive: archive, file: fixture, date: start, zone: zone)
        if ProcessInfo.processInfo.environment["DABIN_QA_MEETING_MODEL"] == "1" {
            try await checkLocalModel(store: store, archive: archive, file: fixture, date: start, zone: zone)
        }
        print("PASS: conversation analysis, titles, owners, dates, cancellation, task provenance, bilingual evidence, edits, rollback and archive reopen")
    }

    /// Opt in on a Mac with the on-device model installed. No downloaded fixture,
    /// personal archive, microphone permission or live meeting is needed.
    private static func checkLocalModel(store: CaptureStore, archive: URL, file: URL, date: Date, zone: TimeZone) async throws {
        let original = [
            "Today we need to settle the Cedar journal cover.",
            "We approved the blue cover because it was more legible.",
            "The printer needs a high-resolution PDF.",
            "I'll send it to the printer by next Tuesday.",
            "I'll confirm the supplier's address tomorrow.",
            "We could make a video eventually."
        ]
        var voice = VoiceCaptionMetadata(duration: 120, sources: [.macAudio])
        voice.meeting = MeetingNotes(allowsAutomaticTitle: true)
        voice.transcript = original.joined(separator: "\n")
        voice.transcriptState = .ready
        voice.segments = original.enumerated().map { index, line in
            let start = Double(index * 12)
            return .init(startTime: start, endTime: start + 7, speaker: index == 3 ? "Speaker 2" : "Speaker 1", text: line)
        }
        let capture = try await store.importVoiceCaption(file, metadata: voice, title: "Meeting · test", at: date, timeZone: zone, projectName: "Journal")
        let assistant = MeetingAssistant(store: store)
        let count = store.captures.count
        assistant.queueRecap(for: capture)
        for _ in 0..<600 where assistant.activeID != nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let recap = capture.voiceMetadata?.meeting?.recap else {
            throw TestFailure.assertion(assistant.error ?? "No on-device draft from the automatic queue")
        }
        let words = capture.title.lowercased()
        try expect(recap.headline == capture.title && ["journal", "cover", "cedar"].contains(where: words.contains),
                   "Use a relevant headline on the saved caption")
        try expect(recap.followUps.count == 2 && recap.followUps.map(\.seconds) == [36, 48]
            && recap.followUps.map(\.owner) == ["Speaker 2", "Speaker 1"] && !recap.decisions.isEmpty,
                   "The live model keeps two commitments with the right owner and timestamp")
        try expect(count == store.captures.count, "Suggesting actions must not create tasks automatically")
        let task = try MeetingTaskCreation.create(recap.followUps[0], title: recap.followUps[0].title,
                                                  deadline: nil, reminder: nil, source: capture, store: store)
        let reopened = try CaptureStore(root: archive)
        try expect(reopened.currentCapture(id: task.id)?.taskPlanning?.assistanceOrigin?.evidence == original[3]
            && reopened.currentCapture(id: capture.id)?.voiceMetadata?.meeting?.recap == recap
            && reopened.currentCapture(id: capture.id)?.voiceMetadata?.transcript == voice.transcript,
                   "The generated action, original evidence, transcript and recap survive reopening")
        print("ON-DEVICE DRAFT\n" + recap.copyText)
    }

    private static func checkConversationAnalysis() throws {
        let transcript = [
            "Nora: We approved the blue cover.",
            "Daniel: I'll send it to the printer by next Tuesday.",
            "Please review the proof tomorrow at 3 pm.",
            "The printer needs a PDF.",
            "We might rent a camera.",
            "No decision was made.",
            "Sam, can you check the invoice by Friday?",
            "I already sent the estimate.",
            "I will not send the proposal.",
            "Nothing needs to happen yet."
        ]
        let passages = transcript.enumerated().map {
            MeetingRecapInput.Passage(text: $0.element, seconds: Double(10 * $0.offset), speaker: "Speaker 2")
        }
        let suggestions = [("1", "Approve cover"), ("2", "Send the PDF to the printer by next Tuesday"),
                           ("4", "Prepare PDF"), ("5", "Rent camera"), ("6", "No decision"), ("7", "Check invoice"),
                           ("8", "Send estimate"), ("9", "Send proposal"), ("10", "No action required"),
                           ("0", "Read mail"), ("999", "Send cheque")]
        let actions = MeetingDraft.actions(in: passages, english: transcript, suggestions: suggestions)
        try expect(actions.count == 3, "Reject decisions, background, speculation, negation, completed work and invented passage numbers")
        try expect(actions[0].title == "Send the PDF to the printer" && actions[0].context == "Daniel · by next Tuesday"
            && actions[0].evidence == transcript[1] && actions[0].seconds == 10, "Resolve it to the PDF and keep the exact quote, time and stated speaker")
        try expect(actions[1].owner == nil && actions[1].duePhrase == "tomorrow at 3 pm", "The person making a request is not its assignee")
        try expect(actions[2].owner == "Sam" && actions[2].duePhrase == "by Friday", "A direct request names its recipient")
        try expect(MeetingCommitments.owner(in: "I'll call Daniel.", speaker: "Speaker 4") == "Speaker 4"
            && MeetingCommitments.owner(in: "I'll call Daniel.", speaker: nil) == nil, "Do not invent a speaker identity from an object")
        try expect(MeetingCommitments.deadline(in: "אני אשלח את הקובץ עד יום חמישי.") == "עד יום חמישי", "The Hebrew deadline is left in its original language")
        try expect(MeetingCommitments.clauses("Daniel: I'll send it tomorrow.").count == 1, "Keep the owner attached to a first-person commitment")
        try expect(MeetingDraft.heading("Meeting summary") == nil && MeetingDraft.heading("  invoice\nreview  ") == "Invoice review",
                   "Sanitize titles and reject generic labels")
        try expect(!MeetingDraft.outcomeTerms(in: "The booking is confirmed").isSubset(of: MeetingDraft.outcomeTerms(in: "I'll book the booth by Friday.")),
                   "An intention must not become a completed booking")
        let spoken = "Today we're reviewing the checkout release, we decided to postpone the launch until the tax calculation is fixed, I'll send the invoice to finance by Friday, I'll check the payment form tomorrow, we could redesign the website someday."
        var recorded = VoiceCaptionMetadata(duration: 15, sources: [.macAudio])
        recorded.transcript = spoken
        recorded.segments = [.init(startTime: 0, endTime: 14.8, speaker: "Speaker 1", text: spoken)]
        let clauses = MeetingRecapInput(metadata: recorded, meeting: MeetingNotes()).passages
        let extracted = MeetingDraft.actions(in: clauses, english: clauses.map(\.text), suggestions: [])
        try expect(clauses.count == 5 && extracted.map(\.title) == ["Send the invoice to finance", "Check the payment form"]
            && extracted.map(\.duePhrase) == ["by Friday", "tomorrow"] && extracted.allSatisfy({ spoken.contains($0.evidence) }),
                   "A single speech segment can contain decisions, several commitments and an unrelated suggestion")
        try checkNamedAssignments()
        let oldJSON = Data(#"{"summary":"Earlier notes","followUps":[],"decisions":[]}"#.utf8)
        let legacy = try JSONDecoder().decode(MeetingRecap.self, from: oldJSON)
        try expect(legacy.isValid && legacy.headline == nil, "Read old recaps without new fields")
        var combined = [MeetingFollowUp]()
        for action in actions + actions { MeetingDraft.insert(action, into: &combined) }
        try expect(combined.count == 3, "Repeated transcript passages cannot create duplicate actions")
        MeetingDraft.retract("Actually, don't review the proof.", from: &combined)
        try expect(combined.count == 2 && !combined.contains(actions[1]), "Retract a cancelled action without dismissing unrelated work")
        var other = actions[2]
        other.owner = "Lily"
        other.id = UUID()
        MeetingDraft.insert(other, into: &combined)
        try expect(combined.count == 3, "Identical actions assigned to different people remain separate")
        var voice = VoiceCaptionMetadata(duration: 120, sources: [.macAudio])
        voice.segments = [.init(startTime: 60, endTime: 65, speaker: "Speaker 3", text: "I'll call Daniel.")]
        voice.editedTranscript = "I will send the estimate."
        let revised = MeetingRecapInput(metadata: voice, meeting: MeetingNotes())
        try expect(revised.passages.count == 1 && revised.passages.first?.seconds == nil && revised.passages.first?.speaker == nil,
                   "Edited text cannot inherit stale timestamps or speakers")
    }

    private static func checkNamedAssignments() throws {
        let english = "We discussed the website launch, we decided to postpone the launch until Sunday, Dana will send the presentation by Tuesday, John will check the website tomorrow."
        let hebrew = "דיברנו על השקת האתר החלטנו לדחות את ההשקה ליום ראשון דנה תשלח את המצגת עד יום שלישי יוסי יבדוק את האתר מחר"
        let translation = MeetingCommitments.clauses(english).map(String.init)
        for text in [english, hebrew] {
            var voice = VoiceCaptionMetadata(duration: 25, sources: [.macAudio])
            voice.transcript = text
            voice.segments = [.init(startTime: 8, endTime: 24, speaker: "Speaker 1", text: text)]
            let lines = MeetingRecapInput(metadata: voice, meeting: MeetingNotes()).passages
            let actions = MeetingDraft.actions(in: lines, english: translation, suggestions: [])
            let names = text == english ? ["Dana", "John"] : ["דנה", "יוסי"]
            let deadlines = text == english ? ["by Tuesday", "tomorrow"] : ["עד יום שלישי", "מחר"]
            try expect(lines.count == 4 && actions.map(\.owner) == names && actions.map(\.duePhrase) == deadlines
                && actions.map(\.title) == ["Send the presentation", "Check the website"]
                && actions.allSatisfy { $0.seconds == 8 && text.contains($0.evidence) },
                "Joined assignments keep their original names, dates and source positions independent of translation")
        }
        for phrase in ["Maybe Dana will send the file", "אולי דנה תשלח את הקובץ", "\u{200F}אם דנה תשלח את הקובץ", "לא החלטנו לאשר"] {
            try expect(MeetingCommitments.clauses(phrase).count == 1 && MeetingCommitments.isSpeculative(phrase),
                "A suggestion or negation must stay attached to its statement")
        }
    }

    private static func checkMeetingTitles(store: CaptureStore, archive: URL, file: URL, date: Date, zone: TimeZone) async throws {
        let line = "Daniel: I'll send the quote by Friday."
        let second = "Nora: I'll send the quote by Friday."
        var voice = VoiceCaptionMetadata(duration: 70, sources: [.macAudio])
        voice.transcript = line + "\n" + second
        voice.transcriptState = .ready
        voice.meeting = MeetingNotes(allowsAutomaticTitle: true)
        let capture = try await store.importVoiceCaption(file, metadata: voice, title: "Meeting · date", at: date,
                                                         timeZone: zone, projectName: "Launch")
        let action = MeetingFollowUp(title: "Send the quote", evidence: line, seconds: 5, owner: "Daniel", duePhrase: "by Friday")
        let other = MeetingFollowUp(title: "Send the quote", evidence: second, seconds: 8, owner: "Nora", duePhrase: "by Friday")
        let recap = MeetingRecap(summary: "Two quotes are due this week.", decisions: ["Keep the deadline."],
                                 followUps: [action, other], headline: "Supplier quote review")
        var draft = voice
        draft.meeting?.recap = recap
        store.failureInjector = { if $0 == .beforeMetadataSave { throw CaptureStoreError.importVerificationFailed } }
        do {
            try store.updateVoiceMetadata(draft, for: capture)
            throw TestFailure.assertion("Failed write unexpectedly succeeded")
        } catch is CaptureStoreError {}
        store.failureInjector = nil
        try expect(capture.title == "Meeting · date" && capture.voiceMetadata == voice && !capture.indexedText.contains("Supplier quote review"),
                   "A failed save rolls back headline, recap and search index together")
        try store.updateVoiceMetadata(draft, for: capture)
        try expect(capture.title == recap.headline && CaptureCardPreviewPolicy.cardTitle(capture) == recap.headline
            && capture.indexedText.contains("Supplier quote review"), "The generated headline reaches the caption, card and search")
        try expect(recap.copyText.contains("Action items") && recap.copyText.contains("Daniel · by Friday") && recap.copyText.contains("Keep the deadline."),
                   "Copy recap includes actions and decisions")
        let taskA = try MeetingTaskCreation.create(action, title: action.title, deadline: nil, reminder: nil, source: capture, store: store)
        let taskB = try MeetingTaskCreation.create(other, title: other.title, deadline: nil, reminder: nil, source: capture, store: store)
        try expect(taskA.id != taskB.id && taskB.taskPlanning?.assistanceOrigin?.meetingOwner == "Nora", "Different owners can create distinct tasks")
        try store.renameCaption(capture, to: "My supplier call")
        draft.meeting?.recap?.headline = "New suggested heading"
        try store.updateVoiceMetadata(draft, for: capture)
        let reopened = try CaptureStore(root: archive)
        try expect(reopened.currentCapture(id: capture.id)?.title == "My supplier call"
            && reopened.currentCapture(id: capture.id)?.voiceMetadata == draft, "Refreshing never overrides a manual rename, even across restart")
        voice.recordingID = UUID()
        voice.meeting?.allowsAutomaticTitle = false
        let titled = try await store.importVoiceCaption(file, metadata: voice, title: "Manually named recording", at: date, timeZone: zone, projectName: nil)
        voice.meeting?.recap = recap
        try store.updateVoiceMetadata(voice, for: titled)
        try expect(titled.title == "Manually named recording", "Keep a title typed before recording")
    }

    private static func checkActionIdentity(store: CaptureStore, archive: URL, file: URL, date: Date, zone: TimeZone) async throws {
        let evidence = "I'll send the sample and book the review."
        let first = MeetingFollowUp(title: "Send the sample", evidence: evidence, seconds: 3)
        let second = MeetingFollowUp(title: "Book the review", evidence: evidence, seconds: 3)
        let third = MeetingFollowUp(title: first.title, evidence: "Send the sample to another vendor.", seconds: 20)
        var voice = VoiceCaptionMetadata(duration: 70, sources: [.macAudio])
        voice.transcript = evidence + "\n" + third.evidence
        voice.transcriptState = .ready
        let summary = "Review the samples with the new vendor."
        voice.meeting = MeetingNotes(recap: MeetingRecap(summary: summary, decisions: [], followUps: [first, second, third]))
        let source = try await store.importVoiceCaption(file, metadata: voice, title: "Samples", at: date,
                                                        timeZone: zone, projectName: "Printing")
        let firstTask = try MeetingTaskCreation.create(first, title: "Edited title", deadline: nil, reminder: nil, source: source, store: store)
        let partial = MeetingTaskCreation.linkedTasks(source: source, store: store)
        try expect(partial.count == 1 && partial[first.id] === firstTask, "Shared evidence or shared wording must not claim another action")
        let secondTask = try MeetingTaskCreation.create(second, title: second.title, deadline: nil, reminder: nil, source: source, store: store)
        let thirdTask = try MeetingTaskCreation.create(third, title: third.title, deadline: nil, reminder: nil, source: source, store: store)
        let expected = [firstTask.id, secondTask.id, thirdTask.id]
        try expect(Set(expected).count == 3, "Three distinct assignments create three tasks")
        var refreshed = [third, first, second]
        for i in refreshed.indices { refreshed[i].id = UUID() }
        voice.meeting?.recap?.followUps = refreshed
        try store.updateVoiceMetadata(voice, for: source)
        let reopened = try CaptureStore(root: archive)
        guard let recording = reopened.currentCapture(id: source.id) else { throw TestFailure.assertion("Missing meeting") }
        let links = MeetingTaskCreation.linkedTasks(source: recording, store: reopened)
        try expect(refreshed.compactMap { links[$0.id]?.id } == [thirdTask.id, firstTask.id, secondTask.id],
                   "A reordered draft with new IDs relinks the right tasks after restart")
        try store.moveToTrash(secondTask)
        try expect(MeetingTaskCreation.linkedTasks(source: source, store: store)[refreshed[2].id] == nil,
                   "A deleted task cannot consume the action")
        guard let trashed = store.trashedCaptures.first(where: { $0.id == secondTask.id }) else {
            throw TestFailure.assertion("Missing archived copy of the task")
        }
        try store.restoreFromTrash(trashed)
        try expect(MeetingTaskCreation.linkedTasks(source: source, store: store)[refreshed[2].id]?.id == secondTask.id,
                   "Restoring the deleted copy restores its action link")
        voice.meeting?.recap?.followUps = []
        try store.updateVoiceMetadata(voice, for: source)
        for title in ["  ", String(repeating: "a", count: 101)] {
            do {
                _ = try MeetingTaskCreation.createFromSummary(summary, title: title, deadline: nil, reminder: nil, source: source, store: store)
                throw TestFailure.assertion("Invalid summary task title accepted")
            } catch is CaptureStoreError {}
        }
        let manual = try MeetingTaskCreation.createFromSummary(summary, title: "  לבדוק את הדוגמאות  ", deadline: nil,
                                                               reminder: nil, source: source, store: store)
        try expect(manual.title == "לבדוק את הדוגמאות" && manual.projectName == "Printing"
            && manual.taskPlanning?.assistanceOrigin?.sourceID == source.id && manual.taskPlanning?.assistanceOrigin?.evidence == summary,
            "A task written from a summary keeps the meeting and its project")
        do {
            _ = try MeetingTaskCreation.createFromSummary("Old summary", title: "Review", deadline: nil, reminder: nil, source: source, store: store)
            throw TestFailure.assertion("Obsolete summary accepted")
        } catch is CaptureStoreError {}
    }

    private enum TestFailure: Error { case assertion(String) }

    private static func expect(_ value: @autoclosure () -> Bool, _ failure: String) throws {
        guard value() else { throw TestFailure.assertion(failure) }
    }
}
