import SwiftUI

/// A read-only example inside the robot's speech card. Its project, dates and
/// records come from the tour fixture, even when the user's workspace is empty.
@MainActor
struct WalkthroughScene: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let step: DaBinTutorialStep
    let beat: WalkthroughBeat
    private let example: WalkthroughExample
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private let motionOverride: Bool?
    private var reduceMotion: Bool { motionOverride ?? systemReduceMotion }

    init(step: DaBinTutorialStep, beat: WalkthroughBeat, reduceMotion: Bool? = nil) {
        self.motionOverride = reduceMotion
        self.step = step
        self.beat = beat
        self.example = WalkthroughExample(step: step, beat: beat)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: step.symbol)
                Text(context)
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Palette.muted)
            scene
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 82)
        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line) }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Walkthrough example")
        .accessibilityValue(accessibilityDescription)
        .accessibilityIdentifier("tutorial-demo")
    }

    private var proofTitle: String { example.proof.title }
    private var project: String { WalkthroughExample.projectName }
    private var result: Bool { beat == .result }
    private var acting: Bool { beat == .action }

    private var context: String {
        switch step {
        case .findApproved: return "Search · Approved versions"
        case .openApproved: return "Monday · Saved proposal.pdf"
        case .followUp: return "Task · Monday’s saved copy"
        case .createProject: return "Projects · Project picker"
        case .capture: return "Finder → DaBin"
        case .automation: return "Settings · Auto Capture"
        case .dragOut: return "DaBin → Mail"
        case .captureActions: return "Captions · More"
        case .today: return "Tasks · Reminder"
        case .voice: return "Voice recording · Sample"
        case .projects: return "Projects · Move a card"
        case .remarkable: return "Storage · reMarkable notebooks"
        case .search: return "Search"
        case .filter: return "Search · Filters"
        case .day: return beat == .before ? "Day · Mon 11 May" : "Day · Tue 12 May"
        case .week: return result ? "Week · Media" : "Week · 11–17 May"
        case .appearance: return "Settings · Appearance"
        case .finish: return "Settings · Buddy"
        }
    }

    @ViewBuilder private var scene: some View {
        switch step {
        case .findApproved:
            entry(symbol: "magnifyingglass", title: beat == .before ? "Remember a prompt" : WalkthroughApprovedJob.prompt,
                  detail: result ? "Approved · Saved copy · Monday" : "Find last week’s proposal")
        case .openApproved:
            entry(symbol: "doc.checkmark", title: "proposal.pdf · Monday", detail: "Approved · Saved copy · £1,200")
        case .followUp:
            entry(symbol: result ? "checklist" : "plus.circle", title: result ? "Send the agreed proposal" : "Make task",
                  detail: "Monday’s copy stays attached")
        case .createProject:
            if result {
                HeaderProjectChipLabel(title: project, colorHex: WorkspaceStore.defaultProjectColorHex,
                                       unfiled: false, highlighted: false)
            } else if acting {
                entry(symbol: "pencil", title: project, detail: "Create project")
            } else {
                pill("New project", symbol: "folder.badge.plus")
            }
        case .capture:
            if result { proofRow(title: proofTitle, detail: "Saved to " + project) }
            else { transferScene(destination: "Island or corner", symbol: "tray.and.arrow.down") }
        case .automation:
            HStack(spacing: 8) {
                recordingIndicator
                switch beat {
                case .before: textStack("Auto Capture is off", detail: "Choose Record to set it up")
                case .action: textStack("Auto Capture is on", detail: "Clipboard and screenshot folder")
                case .result:
                    textStack("Paused · Two captures saved",
                              detail: example.copiedFile.title + " · " + example.screenshot.title)
                }
            }
        case .dragOut:
            if result { proofRow(title: proofTitle, detail: "Attached to the Mail draft") }
            else { transferScene(destination: "Mail draft", symbol: "envelope") }
        case .captureActions:
            if acting { pill(workspaceStyle.usesRoundedSurfaces ? "Make task" : "Turn into task", symbol: "checklist", selected: true) }
            else { proofRow(title: proofTitle, detail: result ? "Task · Original preview" : "Caption · More") }
        case .today:
            if beat == .before { pill("Add reminder", symbol: "bell.badge") }
            else { entry(symbol: result ? "bell.fill" : "calendar", title: "Wednesday, 13 May",
                         detail: result ? "Reminder set for 10 AM" : "10 AM") }
        case .voice:
            switch beat {
            case .before: pill("Meeting assistant", symbol: "plus.circle")
            case .action:
                HStack(spacing: 8) {
                    recordingIndicator
                    textStack("Recording Mac audio and mic", detail: "Stop & save")
                }
            case .result: entry(symbol: "text.bubble", title: example.voice.title,
                                detail: "“" + (example.voice.voiceMetadata?.transcript ?? "") + "”")
            }
        case .projects:
            if acting { pill(project, symbol: "folder", selected: true) }
            else { entry(symbol: "text.alignleft", title: example.paper.title,
                         detail: example.paper.projectName ?? "Unfiled") }
        case .remarkable:
            switch beat {
            case .before: entry(symbol: "book.closed", title: "New notes go to", detail: project)
            case .action: pill("Connect local folder…", symbol: "folder.badge.plus", selected: true)
            case .result: entry(symbol: "doc.richtext", title: example.notebook.title, detail: "PDF · " + project)
            }
        case .search, .filter:
            searchScene
        case .day:
            if beat == .before {
                entry(symbol: "calendar", title: "Monday, 11 May", detail: example.paper.title)
            } else if acting {
                pill("Tuesday, 12 May", symbol: "calendar", selected: true)
            } else {
                entry(symbol: "photo", title: example.screenshot.title, detail: captureReceiptText(example.screenshot))
            }
        case .week:
            weekScene
        case .appearance:
            if beat == .before {
                entry(symbol: "gearshape", title: "Make DaBin your own", detail: "Open Settings → Appearance")
            } else if acting {
                entry(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand the workspace",
                      detail: workspaceStyle.usesRoundedSurfaces ? "More room for tabs and submenus" : "More room for projects and Search")
            } else {
                entry(symbol: "macwindow", title: "Use current size as default", detail: "Reopen at this size")
            }
        case .finish:
            if result {
                entry(symbol: "cursorarrow.click", title: "Tucked away", detail: "Click DaBin to reopen")
            } else {
                entry(symbol: "display", title: acting ? "Either on approach" : "Robot location",
                      detail: acting ? "Preferred external corner" : "Camera island or screen corner")
            }
        }
    }

    /// Paint the same indicator as the toolbar inside the example, leaving any
    /// real recording and its status in the toolbar untouched.
    @ViewBuilder var recordingIndicator: some View {
        if step == .automation || step == .voice {
            AutoRecordIndicator(mode: step == .voice ? .audio : .autoCapture,
                presentation: AutoRecordPresentation(runtimeIsRunning: acting, isEnabled: beat != .before,
                    isPaused: step == .automation && result, isVisible: true, reduceMotion: reduceMotion))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }

    // Both transfers carry the same proof thumbnail across the two endpoints.
    private func transferScene(destination: String, symbol: String) -> some View {
        GeometryReader { geometry in
            let width: CGFloat = min(98, geometry.size.width * 0.54)
            let destinationX = geometry.size.width - width / 2
            let centerY = geometry.size.height / 2
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(destination).lineLimit(1)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(accent)
            .opacity(acting ? 0 : 1)
            .frame(width: width, height: 36)
            .background(accent.opacity(acting ? 0.13 : 0.04), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(accent, style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            .position(x: destinationX, y: centerY)
            WalkthroughProofThumbnail()
                .frame(width: 36, height: 30)
                .position(x: acting ? destinationX : 18, y: centerY)
                // Animate the proof's transfer inside the example. The coach itself can
                // change corners when the next chapter or highlighted control appears.
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.27), value: acting)
        }
        .clipped()
    }

    private var searchScene: some View {
        let results = example.searchResults
        let count = results.count == 1 ? "1 result" : "\(results.count) results"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                Text(example.query.isEmpty ? "Search everything" : example.query)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !example.query.isEmpty { Text(count).foregroundStyle(Palette.muted) }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 6).frame(height: 22)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(acting ? accent : Palette.line) }
            if step == .filter && beat != .before {
                Label(result ? "Tasks · " + proofTitle : "Choose Tasks", systemImage: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(accent).lineLimit(1)
            } else if !example.query.isEmpty {
                Text(results.map(\.title).joined(separator: " · "))
                    .font(.system(size: 10)).foregroundStyle(Palette.muted).lineLimit(1)
            }
        }
    }

    private var weekScene: some View {
        HStack(spacing: 3) {
            ForEach(example.week.days) { day in
                VStack(spacing: 3) {
                    Text(day.date, format: .dateTime.weekday(.narrow))
                        .font(.system(size: 9, weight: .medium))
                    Text(day.date, format: .dateTime.day())
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    Circle().fill(day.captures.isEmpty ? Color.clear : accent).frame(width: 4, height: 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .background(result && !day.captures.isEmpty ? accent.opacity(0.15) : Palette.surface,
                            in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }

    private func proofRow(title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            WalkthroughProofThumbnail().frame(width: 35, height: 35)
            textStack(title, detail: detail)
        }
    }

    private func textStack(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(detail).font(.system(size: 10)).foregroundStyle(Palette.muted).lineLimit(1)
        }
    }

    private func entry(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                .foregroundStyle(accent).frame(width: 32)
            textStack(title, detail: detail)
        }
    }

    private func pill(_ title: String, symbol: String, selected: Bool = false) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            Text(title).lineLimit(1)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(selected ? accent : Palette.foreground)
        .padding(.horizontal, 5).frame(minHeight: 24)
        .background(selected ? accent.opacity(0.12) : Palette.surface, in: RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? accent : Palette.line) }
    }

    var accessibilityDescription: String {
        switch step {
        case .findApproved: return phrase("A client needs last week’s approved proposal.", "Search for keep the proposal to two pages and filter to approved versions.", "Monday’s approved proposal has a saved copy.")
        case .openApproved: return phrase("The source file changed on Tuesday.", "Open Monday’s saved copy.", "The retained proposal still says 1,200 pounds. Tuesday’s changed file is separate.")
        case .followUp: return phrase("Start from Monday’s approved card.", "Make a task and add a reminder.", "Send the agreed proposal keeps Monday’s exact copy and prompt attached.")
        case .createProject: return phrase("Click the whole project button.", "Name the project Print studio and choose a color.", "The purple project button now says Print studio.")
        case .capture: return phrase("A print proof is ready in Finder.", "Drop the proof on DaBin at its island or corner.", "The proof is saved in Print studio.")
        case .automation: return phrase("The idle Record button shows a dot.", "The red eye is catching copies and screenshots.", "Paused. The copied PDF and screenshot stay in the project.")
        case .dragOut: return phrase("The proof is ready to drag.", "Drag the card into a Mail draft.", "The draft has a copy of the proof.")
        case .captureActions: return phrase("The image is still a caption.", "Make a task from the card’s More menu.", "The task keeps its image preview.")
        case .today: return phrase("Open the task’s reminder.", "Pick Wednesday, 13 May, at 10 AM.", "DaBin will remind you at 10 AM.")
        case .voice: return phrase("Choose Meeting assistant from +.", "The red ear shows that Mac audio and the microphone are recording.", "English transcript: “" + WalkthroughExample.voiceQuote + "”")
        case .projects: return phrase("Paper sizes is unfiled.", "Choose Print studio on the card.", "Paper sizes is filed in Print studio.")
        case .remarkable: return phrase("Choose where new notebook copies go.", "Choose a companion library or PDF export folder.", "View notes finds the saved sketchbook. Disconnecting keeps the copy.")
        case .search: return phrase("Search is available on every tab.", "Type “blue ink”.", "The proof and voice memo both match.")
        case .filter: return phrase("Two items match “blue ink”.", "Choose the Tasks filter.", "Only the proof task remains.")
        case .day: return phrase("Monday shows the paper reference.", "Choose Tuesday in the date picker.", "Tuesday shows the copied PDF and screenshot.")
        case .week: return phrase("The week starts on Monday, 11 May.", "Choose the \(workspaceStyle.usesOrbitBehavior ? "Images" : "Media") filter in Week.", "The screenshot appears on Tuesday.")
        case .appearance: return phrase("Open Settings, then choose Appearance.", "The expand arrows give the workspace more room.", "Use current size as default remembers your dimensions.")
        case .finish: return phrase("Choose where DaBin appears.", "Choose either location on approach and an external corner.", "Double-click my head to tuck me away. Click me to reopen.")
        }
    }

    private func phrase(_ before: String, _ action: String, _ outcome: String) -> String {
        switch beat {
        case .before: return before
        case .action: return action
        case .result: return outcome
        }
    }
}

/// The proof is the same small, self-authored print wherever it appears in the tour.
struct WalkthroughProofThumbnail: View {
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let blue = Color(red: 0.13, green: 0.27, blue: 0.61)
            context.fill(Path(bounds), with: .color(Color(red: 0.97, green: 0.94, blue: 0.83)))
            // Paint the same print at every card width; leave the extra paper around it.
            let width = min(size.width, size.height * 2.1)
            let height = width / 2.1
            let origin = CGPoint(x: (size.width - width) / 2, y: (size.height - height) / 2)
            for index in 0..<3 {
                let x = origin.x + width * (0.15 + CGFloat(index) * 0.2)
                let oval = CGRect(x: x, y: origin.y + height * 0.17,
                                  width: width * 0.30, height: height * 0.66)
                context.stroke(Path(ellipseIn: oval), with: .color(blue), lineWidth: max(1, height * 0.08))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.black.opacity(0.1)) }
        .accessibilityHidden(true)
    }
}


/// Mirrors the Storage controls with sample data. A tour never opens the folder
/// picker, reads a connected library, or starts an actual import.
struct WalkthroughNotebookImport: View {
    let beat: WalkthroughBeat

    var body: some View {
        let notebook = WalkthroughExample(step: .remarkable, beat: beat).notebook
        VStack(alignment: .leading, spacing: 10) {
            Label("reMarkable notebooks", systemImage: "book.closed")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
            HStack {
                Text("New notes go to")
                Spacer()
                Label(WalkthroughExample.projectName, systemImage: "folder")
            }
            if beat == .result {
                Label(notebook.title, systemImage: "doc.richtext").font(.headline)
                    .accessibilityIdentifier("tutorial-notebook-receipt")
                    .daBinTutorialAnchor(.demonstrationDestination)
                Text("Saved PDF · " + WalkthroughExample.projectName)
                    .font(.caption).foregroundStyle(Palette.muted)
                Text("View notes").foregroundStyle(Palette.foreground)
            } else {
                Label("Connect local folder…", systemImage: "folder.badge.plus")
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Palette.soft, in: RoundedRectangle(cornerRadius: 6))
                    .daBinTutorialAnchor(.notebookImport)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
