@testable import DaBinTestCore
import AppKit
import Foundation
import PDFKit
import QuartzCore
import SwiftUI

/// Adapted from design/onepager/ExportGuide.swift. Only fictional native UI is
/// rendered; none of the live application's services/windows are controlled.
@MainActor private final class ScreenshotNotificationClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { fatalError("Screenshot export cannot request permission") }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { fatalError("Screenshot export cannot deliver notifications") }
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor private final class ScreenshotWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor private final class ScreenshotCanvas: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(red: 0.94, green: 0.97, blue: 0.96, alpha: 1).setFill()
        bounds.fill()
    }
}

@main @MainActor private final class ExportScreenshots: NSObject, NSApplicationDelegate {
    private var result: Int32 = 0
    private var records: [[String: Any]] = []

    static func main() {
        let app = NSApplication.shared, delegate = ExportScreenshots()
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(delegate.result)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do { try await run() }
            catch { result = 1; fputs("App Store screenshot export failed: \(error)\n", stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private func run() async throws {
        guard CommandLine.arguments.count == 2 else { throw failure("Pass the screenshot output directory") }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinStoreScreenshot-\(UUID().uuidString)", isDirectory: true)
        let suite = "DaBin.StoreScreenshot.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw failure("Isolated preferences unavailable") }
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        defaults.set(false, forKey: PreviewService.linkPreviewPreference)
        let store = try CaptureStore(root: root, repairArchiveOnOpen: false)
        let today = Calendar.current.startOfDay(for: Date())
        func stamp(_ day: Int, _ hour: Int) -> Date {
            Calendar.current.date(byAdding: .hour, value: hour,
                to: Calendar.current.date(byAdding: .day, value: day, to: today)!)!
        }
        let zone = TimeZone.current, project = "Coastal studio"
        var recordsToSeed: [Capture] = []
        func media(_ bytes: Data, filename: String, kind: CaptureKind = .image,
                   at date: Date, projectName: String? = nil, parent: Capture? = nil) throws -> Capture {
            let id = UUID()
            let path = "Originals/\(id.uuidString)/\(CaptureClassifier.storageFilename(filename))"
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            let capture = Capture(id: id, capturedAt: date, timeZone: zone, kind: kind,
                attachmentRelativePath: path, originalFilename: filename,
                contentType: kind == .pdf ? "com.adobe.pdf" : "public.png", byteCount: Int64(bytes.count),
                title: filename, parentTaskID: parent?.id)
            capture.projectName = projectName ?? parent?.projectName
            recordsToSeed.append(capture); return capture
        }
        func text(_ value: String, title: String? = nil, at date: Date, projectName: String? = nil,
                  planning: TaskPlanning? = nil) -> Capture {
            let capture = Capture(capturedAt: date, timeZone: zone, kind: planning == nil ? .text : .task,
                originalText: value, title: title ?? value)
            capture.projectName = projectName; capture.setTaskPlanning(planning)
            recordsToSeed.append(capture); return capture
        }
        let trail = try media(landscapePNG(), filename: "Coastal trail.png", at: stamp(0, 13), projectName: project)
        try makePreview(trail, title: "Coastal trail inspiration", root: root, alternate: false)
        let water = try media(landscapePNG(alternate: true), filename: "Morning by the water.png",
            at: stamp(0, 12), projectName: project)
        try makePreview(water, title: "Morning by the coast", root: root, alternate: true)
        _ = text("Coastal studio ideas\nA calm place to gather: warm timber, soft light, and room to create.",
            title: "A place for good ideas", at: stamp(0, 10), projectName: project)
        var planning = TaskPlanning()
        planning.plannedDay = CaptureCalendar.dayString(today)
        planning.deadline = stamp(1, 16); planning.effortMinutes = 25; planning.priority = .medium
        planning.checklist = [TaskChecklistItem(text: "Choose the coastal palette", isCompleted: true),
            TaskChecklistItem(text: "Sketch the welcome corner"), TaskChecklistItem(text: "Share the first concept")]
        var imagePlan = planning; imagePlan.order = 0
        trail.setConvertedToTask(true); trail.setTaskPlanning(imagePlan)
        trail.title = "Shape the coastal studio concept"
        planning.order = 1
        _ = text("Prepare the coastal concept notes", at: stamp(0, 8), projectName: project, planning: planning)
        var secondPlan = TaskPlanning()
        secondPlan.plannedDay = CaptureCalendar.dayString(today); secondPlan.deadline = stamp(0, 17)
        _ = text("Choose materials for the reading nook", at: stamp(0, 7), projectName: project, planning: secondPlan)
        var completedPlan = TaskPlanning()
        completedPlan.plannedDay = CaptureCalendar.dayString(stamp(-2, 0)); completedPlan.deadline = stamp(-2, 15)
        completedPlan.completedAt = stamp(-2, 16)
        let completed = text("Gather coastal references", at: stamp(-2, 14), projectName: project, planning: completedPlan)
        completed.isCompleted = true
        let attachment = try media(landscapePNG(alternate: true), filename: "Coastal moodboard.png", at: stamp(-2, 13), parent: completed)
        try makePreview(attachment, title: "Coastal moodboard", root: root, alternate: true)
        let pdf = try media(projectPDF(), filename: "Coastal studio brief.pdf", kind: .pdf, at: stamp(0, 11), projectName: project)
        pdf.title = "Coastal studio brief"; try makePDFPreview(pdf, root: root)
        let sketch = try media(sketchPNG(), filename: "Coastal space sketch.png", at: stamp(-3, 10), projectName: project)
        sketch.title = "A corner to slow down"; try setThumbnail(sketch, bytes: sketchPNG(), root: root)
        let inboxImage = try media(landscapePNG(alternate: true), filename: "A place to wander.png", at: stamp(0, 14))
        try makePreview(inboxImage, title: "A place to wander", root: root, alternate: true)
        _ = text("A little room to explore\nTry the riverside path and bring a notebook.", title: "An idea for the weekend", at: stamp(0, 13))
        // Seed all fictional metadata in one transaction. Screenshot export
        // does not repeat archive-maintenance writes for every mock card.
        try CaptureRepository(root: root).save(recordsToSeed)
        try store.refresh()
        guard store.captures.count == recordsToSeed.count,
              store.captures.filter({ $0.attachmentRelativePath != nil }).allSatisfy({ store.managedURL(for: $0) != nil }) else {
            throw failure("The fictional archive did not retain every original file")
        }

        let previews = PreviewService(store: store, defaults: defaults)
        let auto = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { fatalError("Screenshot export cannot read the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: ScreenshotNotificationClient()),
            robotPlacement: RobotPlacementSettings(defaults: defaults), autoCapture: auto,
            captureClipboard: CaptureClipboardService(writer: { _ in fatalError("Screenshot export cannot write the clipboard") }),
            quickAccessSettings: QuickAccessSettings(defaults: defaults), workspaceZoom: WorkspaceZoomSettings(defaults: defaults))
        defer { state.shutdownNotificationPresentation(); state.focusSessions.shutdown(); auto.shutdown(); previews.shutdown(); store.cancelArchiveRepair() }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false)
        theme.setBoardOpacity(1); theme.setDarkMode(false); theme.select(.teal); theme.setShowTooltips(false)
        state.isBoardVisible = true
        try state.workspace.setProjectColor(hex: "198F91", for: project)
        try state.workspace.setProjectColor(hex: "BE7952", for: "Weekend ideas")
        let rich = try richNote()

        state.openInbox(); state.clearNewNoteDraft(); state.status = nil
        state.workspaceZoom.setFactor(0.75)
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__01_CAPTURE.png",
            headline: "Keep the useful bits.", subtitle: "Capture ideas, images and files in one calm place.", output: output)

        state.workspaceZoom.reset()
        state.clearNewNoteDraft(); state.openLibrary(); state.libraryProject = project
        state.workspace.mode = .collection; state.workspace.selectedCaptureID = trail.id
        state.workspace.explorerShowsDailyFiles = false; state.status = nil
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__02_PROJECTS.png",
            headline: "A home for every project.", subtitle: "Bring previews, tasks and editable notes together.", output: output)

        state.showReminders(); state.libraryProject = project; state.todayPlanningScope = "today"; state.status = nil
        state.workspaceZoom.setFactor(0.75)
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__03_TASKS.png",
            headline: "Turn saved ideas into action.", subtitle: "Plan your day, see deadlines and keep the original with the task.", output: output)

        state.workspaceZoom.reset()
        state.openWeekly(); state.selectedDay = today; state.weekEndingDay = today; state.filter = .all; state.status = nil
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__04_WEEK.png",
            headline: "See your week at a glance.", subtitle: "Browse saved work by day, with search always close by.", output: output)

        state.openLibrary(); state.libraryProject = project; state.status = nil
        var selected = ProjectNavigationPresentation()
        selected.selectedIDs = ["capture:" + trail.id.uuidString, "capture:" + water.id.uuidString]
        selected.selectionAnchor = "capture:" + trail.id.uuidString
        state.projectPresentation[project] = selected
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__05_SELECT.png",
            headline: "Select a few. Do more at once.", subtitle: "Copy, export, archive or delete the cards you choose.", output: output)
        state.projectPresentation[project] = ProjectNavigationPresentation()

        try state.workspace.setScratchpad(note: WorkspaceScratchpad(text: rich.string, projectName: project, updatedAt: stamp(-4, 9), richTextRTFD: RichNoteDocument.encode(rich)))
        state.openSearch(); state.query = "coastal"; state.searchSelectedResultID = "capture:" + trail.id.uuidString; state.status = nil
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__06_SEARCH.png",
            headline: "Find the thought you saved.", subtitle: "Search captures, tasks and project notes across your local archive.", output: output)

        state.openSearchNote(state.workspace.scratchpadNote(project: project)); state.status = nil
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__07_NOTES.png",
            headline: "Make room for the whole idea.", subtitle: "Write, format, drop in images and draw. Your notes save locally.", output: output)

        state.openCapture(trail.id); state.detailFocus = nil; state.status = nil
        guard let draft = state.selectedDraft else { throw failure("Fictional image draft missing") }
        try await render(state, theme: theme, filename: "DABIN__APP_STORE__08_EXPANDED.png",
            headline: "Give the details more space.", subtitle: "Open a larger view to read, zoom and work with your saved files.", output: output,
            extended: (trail, draft))

        try JSONSerialization.data(withJSONObject: [
            "status": "NATIVE_FICTIONAL_SCREENSHOTS",
            "fixturePrivacy": "Temporary fictional archive and isolated preference domain; own offscreen non-key windows; no actual clipboard, network, permission, notification or global-input access.",
            "renderMethod": "Current production BoardView/RobotAppFrameView and CaptureExtendedScreen rendered natively at2x. Marketing text/backdrop are outside the app. Native UI is not repainted.",
            "assets": records
        ], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("native-renders.json"), options: .atomic)
        print("PASS: \(records.count) fictional native App Store screenshots exported")
    }

    private func failure(_ text: String) -> NSError {
        NSError(domain: "DaBinStoreScreenshot", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func makePreview(_ capture: Capture, title: String, root: URL, alternate: Bool) throws {
        capture.title = title
        capture.previewDescription = "A quiet path, a bright morning, and a little room to wander."
        let path = "Previews/\(capture.id.uuidString)/thumbnail.png"
        let thumbnail = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
        try landscapePNG(alternate: alternate).write(to: thumbnail, options: .atomic)
        capture.thumbnailRelativePath = path; capture.previewState = "ready"
    }

    private func setThumbnail(_ capture: Capture, bytes: Data, root: URL) throws {
        let path = "Previews/\(capture.id.uuidString)/thumbnail.png"
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
        capture.thumbnailRelativePath = path; capture.previewState = "ready"
    }

    private func makePDFPreview(_ capture: Capture, root: URL) throws {
        guard let url = try? storeURL(capture, root: root), let pdf = PDFDocument(url: url), let page = pdf.page(at: 0) else {
            throw failure("Fictional PDF preview unavailable")
        }
        let image = page.thumbnail(of: NSSize(width: 760, height: 1000), for: .mediaBox)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let bytes = bitmap.representation(using: .png, properties: [:]) else { throw failure("PDF thumbnail failed") }
        try setThumbnail(capture, bytes: bytes, root: root)
    }

    private func storeURL(_ capture: Capture, root: URL) throws -> URL {
        guard let path = capture.attachmentRelativePath else { throw failure("No fictional attachment") }
        return root.appendingPathComponent(path)
    }

    private func richNote() throws -> NSAttributedString {
        let document = NSMutableAttributedString(string: "Coastal studio • notebook\n", attributes: [
            .font: NSFont.systemFont(ofSize: 25, weight: .semibold), .foregroundColor: NSColor.textColor])
        document.append(NSAttributedString(string: "A welcoming space for making, reading and slowing down.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.textColor]))
        document.append(NSAttributedString(string: "THE FEELING\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.systemTeal]))
        document.append(NSAttributedString(string: "• Warm timber, a quiet palette and plenty of natural light.\n• A window seat to catch the morning sun.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.textColor]))
        document.append(try RichNoteDocument.imageAttachment(data: sketchPNG()))
        document.append(NSAttributedString(string: "\nEarly sketch — room to let the idea grow.", attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        return document
    }

    private func sketchPNG() throws -> Data {
        let size = NSSize(width: 900, height: 390)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 390,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw failure("Sketch allocation failed") }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor(red: 0.98, green: 0.97, blue: 0.93, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
        let ink = NSColor(red: 0.17, green: 0.39, blue: 0.36, alpha: 1)
        func line(_ points: [CGPoint], width: CGFloat = 3) {
            let path = NSBezierPath(); path.move(to: points[0]); points.dropFirst().forEach { path.line(to: $0) }
            path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round; ink.setStroke(); path.stroke()
        }
        NSColor(red: 0.81, green: 0.91, blue: 0.87, alpha: 1).setFill(); NSRect(x: 160, y: 85, width: 430, height: 195).fill()
        line([CGPoint(x: 110,y: 65), CGPoint(x: 110,y: 310), CGPoint(x: 650,y: 310), CGPoint(x: 650,y: 65), CGPoint(x: 110,y: 65)])
        line([CGPoint(x: 270,y: 160), CGPoint(x: 270,y: 285), CGPoint(x: 490,y: 285), CGPoint(x: 490,y: 160), CGPoint(x: 270,y: 160)])
        line([CGPoint(x: 380,y: 160), CGPoint(x: 380,y: 285)]); line([CGPoint(x: 270,y: 220), CGPoint(x: 490,y: 220)])
        line([CGPoint(x: 220,y: 110), CGPoint(x: 545,y: 110), CGPoint(x: 545,y: 145), CGPoint(x: 220,y: 145), CGPoint(x: 220,y: 110)])
        line([CGPoint(x: 240,y: 110), CGPoint(x: 240,y: 72)]); line([CGPoint(x: 525,y: 110), CGPoint(x: 525,y: 72)])
        line([CGPoint(x: 610,y: 65), CGPoint(x: 610,y: 170)]); line([CGPoint(x: 610,y: 145), CGPoint(x: 570,y: 185)])
        line([CGPoint(x: 610,y: 125), CGPoint(x: 640,y: 160)])
        for rect in [NSRect(x: 555,y: 170,width: 40,height: 30), NSRect(x: 615,y: 150,width: 40,height: 30), NSRect(x: 590,y: 170,width: 40,height: 36)] {
            NSColor(red: 0.47, green: 0.67, blue: 0.50, alpha: 1).setFill(); NSBezierPath(ovalIn: rect).fill()
        }
        let font = NSFont(name: "Noteworthy", size: 22) ?? NSFont.systemFont(ofSize: 22)
        ("morning light" as NSString).draw(at: CGPoint(x: 685,y: 240), withAttributes: [.font: font, .foregroundColor: ink])
        line([CGPoint(x: 750,y: 224), CGPoint(x: 720,y: 197), CGPoint(x: 515,y: 230)], width: 2)
        ("a quiet corner" as NSString).draw(at: CGPoint(x: 685,y: 105), withAttributes: [.font: font, .foregroundColor: ink])
        guard let bytes = bitmap.representation(using: .png, properties: [:]) else { throw failure("Sketch encoding failed") }; return bytes
    }

    private func projectPDF() throws -> Data {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        view.wantsLayer = true; view.layer?.backgroundColor = NSColor.white.cgColor
        func text(_ value: String, size: CGFloat, y: CGFloat, bold: Bool = false) {
            let label = NSTextField(wrappingLabelWithString: value)
            label.font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            label.textColor = NSColor(red: 0.12, green: 0.27, blue: 0.25, alpha: 1)
            label.frame = NSRect(x: 48, y: y, width: 516, height: size > 25 ? 70 : 65); view.addSubview(label)
        }
        text("COASTAL STUDIO / CONCEPT 01", size: 11, y: 695, bold: true)
        text("Room to create.", size: 38, y: 620, bold: true)
        text("A calm neighbourhood studio for makers, readers and good conversations.", size: 18, y: 553)
        let image = NSImageView(frame: NSRect(x: 48, y: 265, width: 516, height: 280))
        image.image = NSImage(data: try landscapePNG(alternate: true)); image.imageScaling = .scaleAxesIndependently; view.addSubview(image)
        text("THE DIRECTION", size: 12, y: 186, bold: true)
        text("Natural materials. Warm light. Simple, useful spaces.\nA little room to explore, and a reason to stay awhile.", size: 16, y: 132)
        text("Fictional project brief • Created for DaBin screenshots", size: 10, y: 32)
        view.layoutSubtreeIfNeeded(); return view.dataWithPDF(inside: view.bounds)
    }

    private func label(_ text: String, size: CGFloat, bold: Bool, frame: CGRect, wrap: Bool = false) -> NSTextField {
        let view = wrap ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        view.font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        view.textColor = NSColor(red: 0.10, green: 0.22, blue: 0.21, alpha: 1)
        view.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail; view.maximumNumberOfLines = wrap ? 0 : 1
        view.frame = frame
        return view
    }

    private func render(_ state: AppState, theme: ThemeSettings, filename: String,
                        headline: String, subtitle: String, output: URL,
                        extended: (Capture, CaptureDraft)? = nil) async throws {
        let canvas = ScreenshotCanvas(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor(red: 0.94, green: 0.97, blue: 0.96, alpha: 1).cgColor
        // Image cards need their title, receipt and project beneath the preview.
        // Use a real taller window for Capture and Tasks; never repaint the UI.
        let tallCardLayout = filename == "DABIN__APP_STORE__01_CAPTURE.png"
            || filename == "DABIN__APP_STORE__03_TASKS.png"
        if tallCardLayout {
            canvas.addSubview(label(headline, size: 36, bold: true,
                frame: CGRect(x: 55, y: 95, width: 310, height: 180), wrap: true))
            canvas.addSubview(label(subtitle, size: 18, bold: false,
                frame: CGRect(x: 55, y: 300, width: 310, height: 145), wrap: true))
        } else {
            canvas.addSubview(label(headline, size: 34, bold: true, frame: CGRect(x: 60, y: 10, width: 1040, height: 44)))
            canvas.addSubview(label(subtitle, size: 17, bold: false, frame: CGRect(x: 60, y: 63, width: 1040, height: 26)))
        }
        let mascot = RobotCharacterView(frame: tallCardLayout ? CGRect(x: 120, y: 535, width: 150, height: 183)
            : CGRect(x: 1145, y: 0, width: 72, height: 88), reduceMotion: { true })
        canvas.addSubview(mascot)
        let export = DayExportActionController(pasteboardWriter: { _ in false }, destinationChooser: { _, _ in .cancelled }, fileWriter: { _, _ in })
        let content: AnyView
        if let (capture, draft) = extended {
            content = AnyView(CaptureExtendedScreen(state: state, capture: capture, draft: draft, theme: theme,
                zoom: state.captureZoomState(for: capture), onClose: {}))
        } else { content = AnyView(BoardView(state: state, theme: theme, dayExportController: export)) }
        let hosting = NSHostingView(rootView: content.environment(\.displayScale, 2)
            .transaction { $0.animation = nil; $0.disablesAnimations = true })
        hosting.sizingOptions = []
        if extended != nil {
            try await renderExtendedWindow(hosting: hosting, canvas: canvas, mascot: mascot,
                state: state, filename: filename, headline: headline, subtitle: subtitle, output: output)
            return
        }
        let frame = RobotAppFrameView(contentView: hosting)
        let contentSize = tallCardLayout ? CGSize(width: 790, height: 700) : CGSize(width: 1160, height: 615)
        let boardSize = RobotAppFrameView.outerSize(forContentSize: contentSize)
        frame.frame = CGRect(origin: tallCardLayout ? CGPoint(x: 420, y: 30)
            : CGPoint(x: (1280 - boardSize.width) / 2, y: 108), size: boardSize)
        canvas.addSubview(frame)
        let window = ScreenshotWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 1280, height: 800),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isOpaque = true
        window.backgroundColor = NSColor(red: 0.94, green: 0.97, blue: 0.96, alpha: 1)
        window.contentView = canvas
        CornerController.applyBoardAppearance(darkMode: false, to: window, frame: frame, hosting: hosting)
        window.orderFront(nil)
        frame.cancelTransition(open: true); frame.viewDidChangeBackingProperties()
        mascot.send(.reveal(.right)); mascot.viewDidChangeBackingProperties()
        defer {
            mascot.stopMotion(); frame.setVisible(false); window.orderOut(nil)
            window.contentView = nil; window.close()
        }
        for _ in 0..<10 { canvas.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100)) }
        for scroll in scrollViews(in: hosting) {
            guard let document = scroll.documentView else { continue }
            let top = document.isFlipped ? CGFloat(0) : max(0, document.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: top)); scroll.reflectScrolledClipView(scroll.contentView)
        }
        for _ in 0..<6 { canvas.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100)) }
        canvas.displayIfNeeded(); CATransaction.flush()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2560, pixelsHigh: 1600,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw failure("RGBA snapshot allocation failed") }
        bitmap.bitmapData?.initialize(repeating: 0, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        bitmap.size = canvas.bounds.size
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Native PNG encoding failed") }
        try png.write(to: output.appendingPathComponent(filename), options: .atomic)
        records.append(["file": filename, "width": 2560, "height": 1600, "pixelScale": 2, "nativeBuffer": "RGBA",
            "exportConversion": "Opaque RGB export only; no resizing or repainting native UI", "route": extended == nil ? String(describing: state.route) : "extended", "headline": headline, "subtitle": subtitle,
            "nativeBoardRectFromTopLeft": [frame.frame.minX, frame.frame.minY, frame.frame.width, frame.frame.height],
            "nativeContentSize": [contentSize.width, contentSize.height], "mascot": "Canonical production Quiet Orbit RobotCharacterView",
            "fixtureCaptures": state.store.captures.count, "autoCaptureEnabled": state.autoCapture.settings.isEnabled,
            "websitePreviewsEnabled": state.previews.enabled,
            "fixtureImageProvenance": "Original code-drawn landscapes, architectural sketch and PDF; no personal/third-party imagery."])
    }

    /// Expanded View uses the production window's standard macOS titlebar,
    /// rather than the robot frame used by the compact board. Cache that native
    /// frame at 2×, then place it on the marketing canvas without scaling it.
    private func renderExtendedWindow(hosting: NSView, canvas: ScreenshotCanvas, mascot: RobotCharacterView,
                                      state: AppState, filename: String, headline: String, subtitle: String,
                                      output: URL) async throws {
        let contentSize = NSSize(width: 1160, height: 615)
        let native = ScreenshotWindow(contentRect: NSRect(x: -12_000, y: -12_000,
            width: contentSize.width, height: contentSize.height),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        native.isReleasedWhenClosed = false; native.title = "DaBin Extended View"
        native.appearance = NSAppearance(named: .aqua); native.contentView = hosting
        native.orderFront(nil)
        let window = ScreenshotWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 1280, height: 800),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isOpaque = true
        window.backgroundColor = NSColor(red: 0.94, green: 0.97, blue: 0.96, alpha: 1)
        window.contentView = canvas; window.orderFront(nil)
        mascot.send(.reveal(.right)); mascot.viewDidChangeBackingProperties()
        defer {
            mascot.stopMotion(); native.orderOut(nil); native.contentView = nil; native.close()
            window.orderOut(nil); window.contentView = nil; window.close()
        }
        for _ in 0..<16 { hosting.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100)) }
        guard let frame = hosting.superview,
              let nativeBitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int((frame.bounds.width * 2).rounded()), pixelsHigh: Int((frame.bounds.height * 2).rounded()),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw failure("Native Expanded View frame unavailable") }
        nativeBitmap.bitmapData?.initialize(repeating: 0, count: nativeBitmap.bytesPerRow * nativeBitmap.pixelsHigh)
        nativeBitmap.size = frame.bounds.size; frame.layoutSubtreeIfNeeded(); frame.displayIfNeeded()
        frame.cacheDisplay(in: frame.bounds, to: nativeBitmap)
        let image = NSImage(size: frame.bounds.size); image.addRepresentation(nativeBitmap)
        let placement = NSRect(x: (1280 - frame.bounds.width) / 2, y: 126,
            width: frame.bounds.width, height: frame.bounds.height)
        guard canvas.bounds.contains(placement) else { throw failure("Expanded View does not fit the marketing canvas") }
        let imageView = NSImageView(frame: placement)
        imageView.image = image; imageView.imageScaling = .scaleNone; canvas.addSubview(imageView)
        for _ in 0..<3 { canvas.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(80)) }
        canvas.displayIfNeeded(); CATransaction.flush()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2560, pixelsHigh: 1600,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw failure("Expanded screenshot allocation failed") }
        bitmap.bitmapData?.initialize(repeating: 0, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        bitmap.size = canvas.bounds.size; canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Expanded PNG encoding failed") }
        try png.write(to: output.appendingPathComponent(filename), options: .atomic)
        records.append(["file": filename, "width": 2560, "height": 1600, "pixelScale": 2, "nativeBuffer": "RGBA",
            "exportConversion": "Opaque RGB export only; standard native macOS window snapshot placed at original size, without resizing/repainting app controls",
            "route": "extended", "headline": headline, "subtitle": subtitle,
            "nativeBoardRectFromTopLeft": [placement.minX, placement.minY, placement.width, placement.height],
            "nativeContentSize": [contentSize.width, contentSize.height],
            "windowChrome": "Standard NSWindow titlebar and masks from production CaptureExtendedWindowController",
            "mascot": "Canonical production Quiet Orbit RobotCharacterView", "fixtureCaptures": state.store.captures.count,
            "autoCaptureEnabled": state.autoCapture.settings.isEnabled, "websitePreviewsEnabled": state.previews.enabled,
            "fixtureImageProvenance": "Original code-drawn landscape; no personal/third-party imagery."])
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func landscapePNG(alternate: Bool = false) throws -> Data {
        let size = CGSize(width: 1000, height: 650)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw failure("Landscape fixture allocation failed") }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor(red: alternate ? 0.86 : 0.87, green: 0.96, blue: alternate ? 0.99 : 0.94, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor(red: 0.99, green: 0.77, blue: 0.40, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: alternate ? 165 : 720, y: 450, width: 100, height: 100)).fill()
        func hill(_ color: NSColor, _ points: [CGPoint]) {
            let path = NSBezierPath(); path.move(to: points[0])
            for point in points.dropFirst() { path.line(to: point) }
            path.close(); color.setFill(); path.fill()
        }
        hill(NSColor(red: 0.47, green: 0.70, blue: 0.64, alpha: 1), [CGPoint(x: 0,y: 0), CGPoint(x: 0,y: 340), CGPoint(x: 250,y: 520), CGPoint(x: 540,y: 310), CGPoint(x: 770,y: 430), CGPoint(x: 1000,y: 280), CGPoint(x: 1000,y: 0)])
        hill(NSColor(red: 0.22, green: 0.53, blue: 0.46, alpha: 1), [CGPoint(x: 0,y: 0), CGPoint(x: 0,y: 190), CGPoint(x: 240,y: 300), CGPoint(x: 550,y: 190), CGPoint(x: 810,y: 290), CGPoint(x: 1000,y: 180), CGPoint(x: 1000,y: 0)])
        hill(NSColor(red: 0.12, green: 0.36, blue: 0.32, alpha: 1), [CGPoint(x: 0,y: 0), CGPoint(x: 0,y: 100), CGPoint(x: 330,y: 180), CGPoint(x: 640,y: 80), CGPoint(x: 1000,y: 130), CGPoint(x: 1000,y: 0)])
        if alternate {
            NSColor(red: 0.30, green: 0.68, blue: 0.73, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 1000, height: 135).fill()
            NSColor.white.withAlphaComponent(0.35).setStroke()
            for y in [CGFloat(25), CGFloat(65), CGFloat(100)] {
                let wave = NSBezierPath(); wave.move(to: CGPoint(x: 120, y: y)); wave.line(to: CGPoint(x: 830, y: y))
                wave.lineWidth = 3; wave.stroke()
            }
        } else {
            let trail = NSBezierPath(); trail.move(to: CGPoint(x: 515,y: 0))
            trail.curve(to: CGPoint(x: 650,y: 190), controlPoint1: CGPoint(x: 280,y: 135), controlPoint2: CGPoint(x: 660,y: 120))
            trail.lineWidth = 38; NSColor(red: 0.96, green: 0.87, blue: 0.65, alpha: 1).setStroke(); trail.stroke()
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Landscape PNG failed") }
        return png
    }
}
