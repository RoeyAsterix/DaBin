import AppKit
import Foundation

/// Supplies native destination callbacks without driving the system cursor or
/// accessing the user's clipboard. No actual drag source application is opened.
@MainActor private final class DropFixture: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation = NSPoint(x: 36, y: 44)
    var draggedImageLocation = NSPoint.zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
    func slideDraggedImage(to screenPoint: NSPoint) { }
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() { }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions,
        for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) { }
}

@MainActor private final class DropNotificationClient: ReminderNotificationClient {
    var permissionRequests = 0
    var additions = 0
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { permissionRequests += 1; return false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { additions += 1 }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

@main struct RobotDropTests {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "DaBinRobotDropTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor private static func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(condition(), message)
    }
    @MainActor private static func board(_ items: [NSPasteboardItem]) throws -> NSPasteboard {
        let result = NSPasteboard(name: .init("DaBin.RobotDropTests.\(UUID().uuidString)"))
        result.clearContents()
        if !items.isEmpty { try expect(result.writeObjects(items), "Private drop fixture writes") }
        return result
    }
    @MainActor private static func item(_ text: String, type: NSPasteboard.PasteboardType = .string) -> NSPasteboardItem {
        let result = NSPasteboardItem()
        result.setString(text, forType: type)
        return result
    }
    private static func point(_ corner: ScreenCorner, screen: NSScreen) -> NSPoint {
        NSPoint(x: corner.isRight ? screen.frame.maxX - 1 : screen.frame.minX + 1,
                y: corner.isTop ? screen.frame.maxY - 1 : screen.frame.minY + 1)
    }

    /// A visible recording sign is part of the destination. Bounding-box union
    /// alone is insufficient: transparent gaps and the physical camera must
    /// remain pass-through even when the wider sign expands hover tracking.
    @MainActor private static func recordingSignTargets(pasteboard: NSPasteboard) throws {
        func sample(_ rect: CGRect, matching predicate: (CGPoint) -> Bool) -> CGPoint? {
            guard rect.width > 0, rect.height > 0 else { return nil }
            for row in 0..<32 { for column in 0..<32 {
                let point = CGPoint(x: rect.minX + rect.width * (CGFloat(column) + 0.5) / 32,
                                    y: rect.minY + rect.height * (CGFloat(row) + 0.5) / 32)
                if predicate(point) { return point }
            } }
            return nil
        }
        func verify(_ robot: RobotView, host: NSView, bodyRegions: [CGRect], camera: CGRect?, label: String) throws {
            robot.setProjectRecording(projectName: "Fictional launch project", color: .systemPurple, isEnabled: true)
            robot.layoutSubtreeIfNeeded()
            let board = robot.recordingSignFrame
            let signPoint = sample(board) { point in
                robot.bounds.contains(point) && !bodyRegions.contains { $0.contains(point) }
                    && camera?.contains(point) != true
            }
            try expect(robot.recordingSignIsVisible && board.width > 0 && signPoint != nil,
                "\(label) fixture exposes readable sign pixels outside the robot's prior body target")
            guard let signPoint else { return }
            try expect(robot.containsInteraction(signPoint)
                && robot.hitTest(robot.convert(signPoint, to: host)) === robot,
                "\(label) visible sign outside the body reaches the real robot input destination")
            try expect(robot.interactionBounds.contains(board) && robot.hoverBounds.contains(board),
                "\(label) hover and pointer bounds include the entire visible project sign")
            var drops = 0
            robot.onDrop = { _ in drops += 1 }
            let drag = DropFixture(pasteboard)
            drag.draggingLocation = robot.convert(signPoint, to: nil)
            try expect(robot.draggingEntered(drag) == .copy && robot.prepareForDragOperation(drag)
                && robot.performDragOperation(drag) && drops == 1,
                "\(label) native destination callbacks accept one copied item on the visible sign")
            robot.concludeDragOperation(drag)

            let margin = CGPoint(x: robot.bounds.minX + 0.5, y: robot.bounds.minY + 0.5)
            let outside = CGPoint(x: robot.bounds.maxX + 1, y: robot.bounds.midY)
            var rejected = [margin, outside]
            if let camera { rejected.append(CGPoint(x: camera.midX, y: camera.midY)) }
            let gap = sample(robot.interactionBounds.intersection(robot.bounds)) { point in
                !bodyRegions.contains { $0.contains(point) } && !board.contains(point)
                    && camera?.contains(point) != true
            }
            if let gap { rejected.append(gap) }
            if camera == nil {
                try expect(gap != nil, "The corner sign fixture includes a transparent gap inside the combined bounding box")
            }
            for point in rejected {
                try expect(!robot.containsInteraction(point)
                    && robot.hitTest(robot.convert(point, to: host)) == nil,
                    "\(label) excludes transparent gaps, panel margins, outside coordinates and camera hardware")
                drag.draggingLocation = robot.convert(point, to: nil)
                try expect(robot.draggingUpdated(drag).isEmpty && !robot.prepareForDragOperation(drag)
                    && !robot.performDragOperation(drag) && drops == 1,
                    "\(label) cannot receive a drop on excluded pixels")
            }
            robot.setProjectRecording(projectName: nil, color: nil, isEnabled: false)
            try expect(!robot.recordingSignIsVisible && !robot.containsInteraction(signPoint)
                && robot.hitTest(robot.convert(signPoint, to: host)) == nil,
                "\(label) removes the sign-only input area as soon as recording is disabled")
        }

        let cornerHost = NSView(frame: CGRect(x: 0, y: 0, width: 144, height: 112))
        let corner = RobotView(frame: cornerHost.bounds, reduceMotion: { true })
        cornerHost.addSubview(corner)
        defer { corner.stopFeedback() }
        corner.cornerCharacterFrame = CGRect(x: 36, y: 20, width: 72, height: 88)
        corner.present(from: .right)
        try verify(corner, host: cornerHost, bodyRegions: [corner.cornerCharacterFrame!], camera: nil, label: "Corner")

        let layout = QuietOrbitLayout(cameraIsland: CGRect(x: 690, y: 950, width: 132, height: 32),
            displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982))!
        let offset = CGPoint(x: 0, y: RobotProjectSignView.preferredSize.height)
        let orbitHost = NSView(frame: CGRect(origin: .zero,
            size: CGSize(width: layout.panelFrame.width, height: layout.panelFrame.height + offset.y)))
        let orbit = RobotView(frame: orbitHost.bounds, reduceMotion: { true })
        orbitHost.addSubview(orbit)
        defer { orbit.stopFeedback() }
        for perch in QuietOrbitPerch.allCases {
            orbit.present(from: .top)
            orbit.orbitContentOffset = offset
            orbit.configureOrbit(layout, perch: perch)
            let regions = layout.interactionRegions(for: perch, local: true)
                .map { $0.offsetBy(dx: offset.x, dy: offset.y) }
            let camera = layout.cameraFrameInPanel.offsetBy(dx: offset.x, dy: offset.y)
            try verify(orbit, host: orbitHost, bodyRegions: regions, camera: camera, label: "Island \(perch.rawValue)")
        }
    }

    @MainActor static func main() async throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.finishLaunching()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinRobotDropTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("ArchiveFixture"))
        let input = InputService(store: store, stagingRoot: root.appendingPathComponent("Promises"))
        let robot = RobotView(frame: NSRect(x: 11, y: 17, width: 72, height: 88))
        var dropCount = 0
        var dragStates: [Bool] = []
        var batches: [([Capture], [String])] = []
        robot.onDragState = { dragStates.append($0) }
        robot.onDrop = { pasteboard in dropCount += 1; input.receive(pasteboard) }
        input.onResult = { batches.append(($0, $1)) }
        input.onBusy = { robot.isSaving = $0 }

        // The decorative NSImageView and badge must never intercept a drop.
        for local in [NSPoint(x: 2, y: 2), NSPoint(x: 35, y: 44), NSPoint(x: 54, y: 72), NSPoint(x: 70, y: 86)] {
            let parentPoint = NSPoint(x: robot.frame.minX + local.x, y: robot.frame.minY + local.y)
            try expect(robot.hitTest(parentPoint) === robot, "Robot owns hit testing at \(local)")
        }
        try expect(robot.hitTest(NSPoint(x: robot.frame.minX - 1, y: robot.frame.midY)) == nil, "Outside robot remains transparent to mouse hit testing")

        let text = "A fictional paragraph dragged from another app.\nSecond line remains intact."
        let textBoard = try board([item(text)]); defer { textBoard.releaseGlobally() }
        let textDrag = DropFixture(textBoard)
        try expect(robot.draggingEntered(textDrag) == .copy, "Text enters as copy")
        try expect(dragStates.last == true, "Text hover retains robot")
        try expect(robot.draggingUpdated(textDrag) == .copy, "Text remains accepted while moving")
        try expect(store.captures.isEmpty && dropCount == 0, "Hover does not capture data")
        try expect(robot.prepareForDragOperation(textDrag), "Text drop prepares")
        try expect(robot.performDragOperation(textDrag), "Text drop dispatches")
        robot.concludeDragOperation(textDrag)
        try expect(dragStates.last == false, "Completed text drop releases drag hold")
        try await wait("Text is durably received") { batches.count == 1 && !input.isBusy }
        try expect(dropCount == 1 && batches[0].0.count == 1 && batches[0].1.isEmpty, "One text drop produces one success")
        let textCapture = try unwrap(batches[0].0.first, "Text capture exists")
        try expect(textCapture.kind == .text && textCapture.originalText == text, "Dragged text keeps exact original content")
        try expect(textCapture.sourceFilePath == nil && textCapture.sourceURL == nil, "Plain dragged text does not invent provenance")
        let textArchive = try unwrap(store.archiveURL(for: textCapture), "Text archive exists")
        try expect(try String(contentsOf: textArchive.appendingPathComponent("Content.txt"), encoding: .utf8) == text, "Text original is saved in dated archive")
        try expect(FileManager.default.fileExists(atPath: textArchive.appendingPathComponent("Capture.json").path), "Text metadata sidecar exists")

        // A copy destination must leave a Finder-style file source untouched.
        let source = root.appendingPathComponent("Fictional document.pdf")
        let original = Data("%PDF-1.4\nDaBin fictional drag test\n%%EOF\n".utf8)
        try original.write(to: source)
        let sourceDate = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let fileBoard = try board([item(source.absoluteString, type: .fileURL)]); defer { fileBoard.releaseGlobally() }
        let fileDrag = DropFixture(fileBoard)
        fileDrag.draggingSourceOperationMask = [.copy, .move]
        try expect(robot.draggingEntered(fileDrag) == .copy, "File source offering copy and move is accepted as copy")
        try expect(robot.prepareForDragOperation(fileDrag) && robot.performDragOperation(fileDrag), "File drops on robot")
        robot.concludeDragOperation(fileDrag)
        try await wait("File import finishes") { batches.count == 2 && !input.isBusy }
        try expect(dropCount == 2 && batches[1].0.count == 1 && batches[1].1.isEmpty, "One file drop produces one success")
        let fileCapture = try unwrap(batches[1].0.first, "File capture exists")
        try expect(fileCapture.kind == .pdf && fileCapture.originalFilename == source.lastPathComponent, "Dropped PDF keeps its filename and type")
        try expect(fileCapture.sourceFilePath == source.standardizedFileURL.path, "Dropped file records its explicit source path")
        let managed = try unwrap(store.managedURL(for: fileCapture), "Managed original exists")
        try expect(managed != source && managed.path.hasPrefix(store.root.path + "/Unfiled/"), "Dropped file is copied into project and date folders")
        try expect(try Data(contentsOf: managed) == original, "Archived file retains exact bytes")
        try expect(try Data(contentsOf: source) == original, "Source file retains exact bytes")
        try expect(try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == sourceDate, "Copy does not change source modification date")
        let reopened = try CaptureStore(root: store.root)
        try expect(reopened.captures.count == 2 && Set(reopened.captures.map(\.id)) == Set(store.captures.map(\.id)), "Both robot drops survive reopening the store")

        let unsupportedBoard = try board([item("unsupported", type: .init("org.dabin.test.unsupported"))])
        defer { unsupportedBoard.releaseGlobally() }
        let unsupported = DropFixture(unsupportedBoard)
        try expect(robot.draggingEntered(unsupported).isEmpty, "Unknown representation is rejected on entry")
        try expect(robot.draggingUpdated(unsupported).isEmpty, "Unknown representation stays rejected")
        try expect(!robot.prepareForDragOperation(unsupported), "Unknown representation cannot prepare")
        try expect(!robot.performDragOperation(unsupported), "Unknown representation cannot dispatch")
        let emptyBoard = try board([]); defer { emptyBoard.releaseGlobally() }
        let empty = DropFixture(emptyBoard)
        try expect(robot.draggingEntered(empty).isEmpty && !robot.performDragOperation(empty), "Empty drag is rejected")
        textDrag.draggingSourceOperationMask = .move
        try expect(robot.draggingEntered(textDrag).isEmpty, "Move-only source is rejected instead of moving content")
        try expect(!robot.prepareForDragOperation(textDrag) && !robot.performDragOperation(textDrag), "Move-only source cannot dispatch")

        textDrag.draggingSourceOperationMask = .copy
        _ = robot.draggingEntered(textDrag)
        textDrag.draggingSourceOperationMask = .move
        try expect(robot.draggingUpdated(textDrag).isEmpty && dragStates.last == false, "Modifier/source mask change withdraws acceptance and hold")
        try expect(!robot.performDragOperation(textDrag), "A source changed to move cannot dispatch")
        textDrag.draggingSourceOperationMask = .copy
        _ = robot.draggingEntered(textDrag)
        robot.draggingExited(textDrag)
        try expect(dragStates.last == false, "Leaving robot clears accepted drag hold")
        _ = robot.draggingEntered(textDrag)
        robot.draggingEnded(textDrag)
        try expect(dragStates.last == false, "Cancelled drag clears accepted drag hold")
        _ = robot.draggingEntered(textDrag)
        robot.concludeDragOperation(nil)
        try expect(dragStates.last == false, "Concluding without drag info clears accepted drag hold")
        robot.onDrop = nil
        try expect(robot.draggingEntered(textDrag).isEmpty && !robot.prepareForDragOperation(textDrag) && !robot.performDragOperation(textDrag), "Robot without capture handler never claims successful drop")
        try expect(dropCount == 2 && batches.count == 2 && store.captures.count == 2 && !input.isBusy, "All rejected and cancelled drags leave archive untouched")

        let islandHost = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 190))
        let islandRobot = RobotView(frame: NSRect(x: 11, y: 17, width: 232, height: 150), reduceMotion: { true })
        islandHost.addSubview(islandRobot)
        islandRobot.climbFromIsland()
        var islandDrops = 0
        var islandDragActive = false
        islandRobot.onDrop = { _ in islandDrops += 1 }
        islandRobot.onDragState = { islandDragActive = $0 }
        let centralPoint = NSPoint(x: islandRobot.interactionBounds.midX, y: islandRobot.interactionBounds.midY)
        let marginPoint = NSPoint(x: 4, y: islandRobot.bounds.midY)
        try expect(islandRobot.isIslandStage
                   && islandRobot.subviews.first?.frame == islandRobot.bounds
                   && islandRobot.interactionBounds == NSRect(x: 52, y: 20, width: 128, height: 130),
                   "Island artwork gets the full wide stage with a stable central interaction target")
        try expect(islandRobot.hitTest(islandRobot.convert(centralPoint, to: islandHost)) === islandRobot
                   && islandRobot.hitTest(islandRobot.convert(marginPoint, to: islandHost)) == nil,
                   "An island body owns its hits while transparent animation margins reject them")
        let islandDrag = DropFixture(textBoard)
        islandDrag.draggingLocation = islandRobot.convert(centralPoint, to: nil)
        try expect(islandRobot.draggingEntered(islandDrag) == .copy && islandDragActive,
                   "The visible central island robot accepts supported copied content")
        islandDrag.draggingLocation = islandRobot.convert(marginPoint, to: nil)
        try expect(islandRobot.draggingUpdated(islandDrag).isEmpty && !islandDragActive
                   && !islandRobot.prepareForDragOperation(islandDrag)
                   && !islandRobot.performDragOperation(islandDrag) && islandDrops == 0,
                   "Moving into transparent island margins withdraws a drag and cannot capture on release")
        islandDrag.draggingLocation = islandRobot.convert(centralPoint, to: nil)
        try expect(islandRobot.draggingEntered(islandDrag) == .copy
                   && islandRobot.performDragOperation(islandDrag) && islandDrops == 1 && !islandDragActive,
                   "Returning to the central target dispatches exactly one copy and clears drag state")
        islandRobot.setFrameSize(NSSize(width: 72, height: 88))
        islandRobot.present(from: .right)
        try expect(!islandRobot.isIslandStage && islandRobot.interactionBounds == islandRobot.bounds
                   && islandRobot.subviews.first?.frame == islandRobot.bounds.insetBy(dx: 4, dy: 4),
                   "Returning to corner mode restores compact artwork and the original full drop target")
        islandRobot.stopFeedback()

        // Real native hit testing and destination callbacks around all seven
        // Quiet Orbit poses, using a fictional camera and private pasteboard.
        let orbitLayout = QuietOrbitLayout(cameraIsland: NSRect(x: 690, y: 950, width: 132, height: 32),
                                           displayFrame: NSRect(x: 0, y: 0, width: 1512, height: 982))!
        let orbitHost = NSView(frame: NSRect(origin: .zero, size: orbitLayout.panelFrame.size))
        let orbitRobot = RobotView(frame: orbitHost.bounds, reduceMotion: { true })
        orbitHost.addSubview(orbitRobot)
        var orbitDrops = 0
        orbitRobot.onDrop = { _ in orbitDrops += 1 }
        for perch in QuietOrbitPerch.allCases {
            orbitRobot.configureOrbit(orbitLayout, perch: perch)
            let region = orbitLayout.interactionRegions(for: perch, local: true).first!
            let targetPoint = NSPoint(x: region.midX, y: region.midY)
            try expect(orbitRobot.containsInteraction(targetPoint)
                       && orbitRobot.hitTest(targetPoint) === orbitRobot,
                       "\(perch.rawValue) has a usable native drop/click destination")
            let hardware = orbitLayout.cameraFrameInPanel
            let hardwarePoint = NSPoint(x: hardware.midX, y: hardware.midY)
            try expect(!orbitRobot.containsInteraction(hardwarePoint)
                       && orbitRobot.hitTest(hardwarePoint) == nil,
                       "\(perch.rawValue) never blocks the physical camera")
            let transfer = DropFixture(textBoard)
            transfer.draggingLocation = targetPoint
            try expect(orbitRobot.draggingEntered(transfer) == .copy
                       && orbitRobot.performDragOperation(transfer),
                       "\(perch.rawValue) accepts supported native text drops")
            orbitRobot.concludeDragOperation(transfer)
        }
        try expect(orbitDrops == QuietOrbitPerch.allCases.count,
                   "Each Orbit drop reaches the handler exactly once")
        orbitRobot.configureOrbit(orbitLayout, perch: .bottom)
        let receiptBadge = try unwrap(orbitRobot.subviews.compactMap { $0 as? NSTextField }.first,
                                     "Orbit receipt indicator exists")
        let originalReceiptFrame = receiptBadge.frame
        orbitRobot.relocateOrbit(to: .right)
        try await Task.sleep(for: .milliseconds(200))
        orbitRobot.digest(success: true)
        try expect(orbitRobot.orbitPerch == .right && !receiptBadge.isHidden
                   && receiptBadge.frame != originalReceiptFrame
                   && receiptBadge.frame.intersects(orbitRobot.bodyBounds.insetBy(dx: -4, dy: -4)),
                   "A capture receipt stays beside the robot after its perch changes")
        orbitRobot.stopFeedback()
        orbitRobot.configureOrbit(orbitLayout, perch: .bottom)
        orbitRobot.relocateOrbit(to: .right)
        orbitRobot.isSaving = true
        try await Task.sleep(for: .milliseconds(200))
        try expect(orbitRobot.orbitPerch == .bottom
                   && orbitRobot.subviews.first?.frame == orbitLayout.robotFrame(for: .bottom, local: true),
                   "A save interrupts relocation and preserves its usable destination")
        orbitRobot.isSaving = false
        var staleRetreatFired = false
        orbitRobot.retreatOrbit { staleRetreatFired = true }
        orbitRobot.revealOrbit(in: orbitLayout, at: .left)
        try await Task.sleep(for: .milliseconds(200))
        try expect(!staleRetreatFired && orbitRobot.isPresented && orbitRobot.orbitPerch == .left,
                   "A new approach cancels an old retreat without hiding the robot")
        orbitRobot.stopFeedback()

        // The compositor may move the artwork, but a user's fixed pointer must
        // continue to hit the same target throughout a reveal and its retreat.
        let movingRobot = RobotView(frame: orbitHost.bounds, reduceMotion: { false })
        orbitHost.addSubview(movingRobot)
        defer { movingRobot.stopFeedback(); movingRobot.removeFromSuperview() }
        movingRobot.presentCompanion(from: .top, orbit: orbitLayout, perch: .bottom)
        let steadyBounds = movingRobot.interactionBounds
        let steadyRegion = orbitLayout.interactionRegions(for: .bottom, local: true).first!
        let steadyPoint = CGPoint(x: steadyRegion.midX, y: steadyRegion.midY)
        let hardwarePoint = CGPoint(x: orbitLayout.cameraFrameInPanel.midX, y: orbitLayout.cameraFrameInPanel.midY)
        func checkSteadyTarget(_ context: String) throws {
            try expect(movingRobot.interactionBounds == steadyBounds
                       && movingRobot.containsInteraction(steadyPoint)
                       && movingRobot.hitTest(movingRobot.convert(steadyPoint, to: orbitHost)) === movingRobot,
                       "\(context) retains the same usable native target")
            try expect(!movingRobot.containsInteraction(hardwarePoint)
                       && movingRobot.hitTest(movingRobot.convert(hardwarePoint, to: orbitHost)) == nil,
                       "\(context) never intercepts the camera housing")
            let margin = CGPoint(x: movingRobot.bounds.minX + 1, y: movingRobot.bounds.minY + 1)
            try expect(movingRobot.hitTest(movingRobot.convert(margin, to: orbitHost)) == nil,
                       "\(context) leaves transparent animation margins pass-through")
        }
        var companion = RobotCompanionEncounter()
        let companionSamples: [(CGFloat?, TimeInterval, RobotCompanionEncounter.Phase)] = [
            (0.1, 0, .peeking), (1, 0.1, .climbing), (1, 0.3, .reaching),
            (nil, 0.94, .watching), (nil, 1.04, .retreating)
        ]
        for (proximity, time, phase) in companionSamples {
            let snapshot = companion.update(proximity: proximity, pointer: CGPoint(x: 0.8, y: -0.6), at: time)
            try expect(snapshot.phase == phase, "The native target fixture visits companion \(phase.rawValue)")
            movingRobot.updateCompanion(snapshot)
            movingRobot.layoutSubtreeIfNeeded()
            try checkSteadyTarget("Companion \(phase.rawValue)")
        }
        movingRobot.revealOrbit(in: orbitLayout, at: .bottom)
        try checkSteadyTarget("Initial reveal")
        try await Task.sleep(for: .milliseconds(100))
        try checkSteadyTarget("Moving reveal")
        var finishedRetreat = false
        movingRobot.retreatOrbit { finishedRetreat = true }
        try checkSteadyTarget("Initial retreat")
        try await Task.sleep(for: .milliseconds(100))
        try checkSteadyTarget("Moving retreat")
        var movingDrops = 0
        var movingPastes = 0
        movingRobot.onDrop = { _ in movingDrops += 1 }
        movingRobot.onPaste = { movingPastes += 1 }
        let movingTransfer = DropFixture(textBoard)
        movingTransfer.draggingLocation = movingRobot.convert(steadyPoint, to: nil)
        try expect(movingRobot.draggingEntered(movingTransfer) == .copy
                   && movingRobot.performDragOperation(movingTransfer) && movingDrops == 1,
                   "A supported drop remains usable during retreat and dispatches exactly once")
        movingRobot.concludeDragOperation(movingTransfer)
        let pasteEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 501, windowNumber: 0, context: nil, characters: "v", charactersIgnoringModifiers: "v",
            isARepeat: false, keyCode: 9)!
        try expect(movingRobot.handlePasteShortcut(pasteEvent)
                   && movingRobot.handlePasteShortcut(pasteEvent) && movingPastes == 1,
                   "Moving companion paste uses its injected handler once without reading the general clipboard")
        movingRobot.revealOrbit(in: orbitLayout, at: .bottom)
        try await Task.sleep(for: .milliseconds(500))
        try expect(!finishedRetreat && movingRobot.isPresented,
                   "Interaction followed by renewed approach invalidates the former retreat completion")
        try checkSteadyTarget("Renewed approach")
        movingRobot.stopFeedback()

        try recordingSignTargets(pasteboard: textBoard)

        // A first-open board has no saved placement yet. Revealing its robot at
        // another corner must not re-anchor the board when the import resizes it.
        if let initialScreen = NSScreen.main {
            let placementSuite = "DaBinRobotDropTests.\(UUID().uuidString)"
            let preferences = UserDefaults(suiteName: placementSuite)!
            defer { preferences.removePersistentDomain(forName: placementSuite) }
            let freshStore = try CaptureStore(root: root.appendingPathComponent("UnplacedBoardFixture"))
            let freshInput = InputService(store: freshStore)
            let freshPreviews = PreviewService(store: freshStore)
            let freshReminders = ReminderService(store: freshStore, client: DropNotificationClient())
            let freshState = AppState(store: freshStore, previews: freshPreviews, reminders: freshReminders)
            freshState.robotPlacement.setExternalCorner(.bottomRight)
            let freshController = CornerController(state: freshState, input: freshInput, placementDefaults: preferences, animateRobotTransitions: false)
            defer { freshController.dismiss(); freshController.bin.orderOut(nil); freshController.board.orderOut(nil); freshPreviews.cancelNetwork() }
            freshController.reveal(on: initialScreen, corner: .bottomRight)
            freshController.openDaily()
            let initialFrame = freshController.board.frame
            let initialTopLeft = NSPoint(x: initialFrame.minX, y: initialFrame.maxY)
            try expect(preferences.object(forKey: CornerController.boardPlacementKey) == nil, "Initial automatic board placement is not persisted")
            let targetScreen = NSScreen.screens.first(where: { $0 !== initialScreen }) ?? initialScreen
            freshState.robotPlacement.setExternalCorner(.topLeft)
            try await Task.sleep(for: .milliseconds(70))
            freshController.pollPointer(at: point(.topLeft, screen: targetScreen), pressedMouseButtons: 1)
            try expect(freshController.bin.isVisible && freshController.board.frame == initialFrame, "Opposite-corner reveal leaves the unplaced board where it opened")
            _ = freshController.robot.draggingEntered(textDrag)
            try expect(freshController.robot.performDragOperation(textDrag), "Opposite-corner drop reaches unplaced board's handler")
            freshController.robot.concludeDragOperation(textDrag)
            try await wait("Opposite-corner drop persists") { freshStore.captures.count == 1 && !freshInput.isBusy }
            // Waiting for an actual size change proves the debounced publication
            // ran, rather than checking the old frame before resizeBoard executes.
            try await wait("Capture publication resizes the initially empty board") {
                freshController.board.frame.height != initialFrame.height
            }
            let afterDrop = freshController.board.frame
            try expect(NSPoint(x: afterDrop.minX, y: afterDrop.maxY) == initialTopLeft, "Opposite-corner capture resize preserves original board top-left")
            try expect(initialScreen.visibleFrame.contains(afterDrop), "Opposite-display robot capture keeps board on its original screen")
            try expect(preferences.object(forKey: CornerController.boardPlacementKey) == nil, "Robot reveal and capture resize do not create a saved user placement")
        }

        // Exercise the real controller's robot callback and pointer policy while
        // a Daily board is open. All storage and preferences remain isolated.
        let notifications = DropNotificationClient()
        let previews = PreviewService(store: store)
        let reminders = ReminderService(store: store, client: notifications)
        let state = AppState(store: store, previews: previews, reminders: reminders)
        let controller = CornerController(state: state, input: input, placementDefaults: nil, animateRobotTransitions: false)
        defer { controller.dismiss(); controller.bin.orderOut(nil); controller.board.orderOut(nil); previews.cancelNetwork() }
        try expect(!NSScreen.screens.isEmpty, "Corner drag checks require an attached screen")
        for (index, screen) in NSScreen.screens.enumerated() {
            let away = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            for corner in ScreenCorner.allCases {
                state.robotPlacement.setExternalCorner(corner)
                try await Task.sleep(for: .milliseconds(70))
                controller.openDaily()
                let start = Date().addingTimeInterval(10)
                controller.pollPointer(at: away, now: start, pressedMouseButtons: 0)
                controller.pollPointer(at: point(corner, screen: screen), now: start, pressedMouseButtons: 0)
                try expect(!controller.bin.isVisible && controller.board.isVisible, "Screen \(index) \(corner): ordinary hover preserves board-only presence")
                controller.pollPointer(at: point(corner, screen: screen), now: start, pressedMouseButtons: 1)
                try expect(controller.bin.isVisible && controller.board.isVisible, "Screen \(index) \(corner): held drag reveals robot alongside Daily")
                try expect(controller.bin.frame == CornerGeometry.robotFrame(corner: corner, visible: screen.visibleFrame), "Screen \(index) \(corner): correct corner robot receives drop")
                try expect(!controller.bin.isKeyWindow, "Screen \(index) \(corner): drag reveal does not steal keyboard focus")
                _ = controller.robot.draggingEntered(textDrag)
                controller.pollPointer(at: away, now: start.addingTimeInterval(2), pressedMouseButtons: 1)
                try expect(controller.bin.isVisible, "Screen \(index) \(corner): active drag holds robot visible")
                controller.robot.draggingEnded(textDrag)
                controller.pollPointer(at: away, now: start.addingTimeInterval(4), pressedMouseButtons: 0)
                try expect(!controller.bin.isVisible && controller.board.isVisible, "Screen \(index) \(corner): cancelled drag retreats while board stays open")
            }
        }
        if let screen = NSScreen.screens.first {
            let away = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            state.robotPlacement.setExternalCorner(.topLeft)
            try await Task.sleep(for: .milliseconds(70))
            controller.openDaily()
            controller.pollPointer(at: point(.topLeft, screen: screen), pressedMouseButtons: 1)
            _ = controller.robot.draggingEntered(textDrag)
            try expect(controller.robot.performDragOperation(textDrag), "Controller wiring accepts direct robot drop")
            controller.robot.concludeDragOperation(textDrag)
            try await wait("Controller-wired drop reaches archive") { store.captures.count == 3 && !input.isBusy }
            try expect(controller.bin.isVisible && controller.board.isVisible, "Robot remains for digestion feedback when Daily is open")
            controller.pollPointer(at: away, now: Date(), pressedMouseButtons: 0)
            try expect(controller.bin.isVisible, "Digestion feedback survives immediate cursor exit")
            controller.pollPointer(at: away, now: Date().addingTimeInterval(5), pressedMouseButtons: 0)
            try expect(!controller.bin.isVisible && controller.board.isVisible, "Robot retreats after digestion without closing Daily")
            state.onBoardDragStarted?(controller.board.frame.origin)
            controller.pollPointer(at: point(.topLeft, screen: screen), pressedMouseButtons: 1)
            try expect(!controller.bin.isVisible, "Moving DaBin's own header to a corner does not summon robot")
        }
        try expect(notifications.permissionRequests == 0 && notifications.additions == 0, "Drop tests never request notifications or schedule reminders")

        // Movement events must refresh the small native input region before a
        // following click, independently of the slower approach/retreat clock.
        // Controller input uses real allowed island placement. Raw renderer
        // fixtures above retain synthetic housing coverage on every host.
        state.robotPlacement.setHome(.cameraIsland)
        try await Task.sleep(for: .milliseconds(70))
        if let screen = NSScreen.screens.first(where: {
            CornerGeometry.cameraIslandRect(on: $0) != nil
                && state.robotPlacement.target(on: $0, preferred: .cameraIsland) == .cameraIsland
        }), let housing = CornerGeometry.cameraIslandRect(on: screen) {
            controller.reveal(on: screen, target: .cameraIsland)
            let layout = QuietOrbitLayout(cameraIsland: housing, displayFrame: screen.frame)!
            controller.bin.setFrame(layout.panelFrame, display: true)
            controller.robot.frame = CGRect(origin: .zero, size: layout.panelFrame.size)
            controller.robot.presentCompanion(from: .top, orbit: layout, perch: .bottom)
            controller.robot.updateCompanion(.init(phase: .peeking, progress: 0.22,
                                                   pointer: CGPoint(x: 0.4, y: -0.2)))
            let targetRegion = layout.interactionRegions(for: .bottom, local: true).first!
            let targetLocal = CGPoint(x: targetRegion.midX, y: targetRegion.midY)
            let marginLocal = CGPoint(x: 1, y: 1)
            let hardwareLocal = CGPoint(x: layout.cameraFrameInPanel.midX, y: layout.cameraFrameInPanel.midY)
            func screenPoint(_ local: CGPoint) -> NSPoint {
                controller.bin.convertPoint(toScreen: controller.robot.convert(local, to: nil))
            }
            let targetPoint = screenPoint(targetLocal)
            let marginPoint = screenPoint(marginLocal)
            let hardwarePoint = screenPoint(hardwareLocal)
            try expect(controller.robot.containsInteraction(targetLocal)
                       && !controller.robot.containsInteraction(marginLocal)
                       && !controller.robot.containsInteraction(hardwareLocal),
                       "The immediate pointer fixture distinguishes the robot, transparent margin and physical housing")
            let progressBeforeSample = controller.robot.companionProgress
            let moodBeforeSample = controller.robot.mood
            let targetBeforeSample = controller.robot.interactionBounds
            let frameBeforeSample = controller.bin.frame
            var pointerSamples: [NSPoint] = []
            controller.onPointerSample = { pointerSamples.append($0) }
            controller.bin.ignoresMouseEvents = true
            controller.sampleCompanionPointer(at: targetPoint)
            try expect(!controller.bin.ignoresMouseEvents && pointerSamples == [targetPoint],
                       "A movement sample immediately makes the actual robot clickable and forwards the exact point to the save-sign coordinator")
            controller.sampleCompanionPointer(at: marginPoint)
            try expect(controller.bin.ignoresMouseEvents && pointerSamples == [targetPoint, marginPoint],
                       "A movement sample immediately restores transparent margins while still forwarding pointer position")
            controller.sampleCompanionPointer(at: targetPoint)
            try expect(!controller.bin.ignoresMouseEvents,
                       "Returning to the actual robot restores click acceptance without waiting for a polling tick")
            controller.sampleCompanionPointer(at: hardwarePoint)
            try expect(controller.bin.ignoresMouseEvents
                       && pointerSamples == [targetPoint, marginPoint, targetPoint, hardwarePoint],
                       "The housing stays pass-through and every movement sample reaches save-sign coordination once")
            try expect(controller.robot.companionProgress == progressBeforeSample
                       && controller.robot.mood == moodBeforeSample
                       && controller.robot.interactionBounds == targetBeforeSample
                       && controller.bin.frame == frameBeforeSample,
                       "Immediate input samples leave the approach clock, pose, fixed target and panel placement unchanged")
            controller.shutdown()
            try expect(controller.isShutDown && controller.onPointerSample == nil,
                       "Shutdown clears the coordinator callback and marks pointer monitoring disposed")
            var latePointerSamples = 0
            controller.onPointerSample = { _ in latePointerSamples += 1 }
            controller.bin.ignoresMouseEvents = false
            controller.sampleCompanionPointer(at: marginPoint)
            try expect(latePointerSamples == 0 && !controller.bin.ignoresMouseEvents,
                       "A queued movement sample after shutdown cannot call a replacement observer or change native click acceptance")
            controller.onPointerSample = nil
        } else if let screen = NSScreen.screens.first {
            controller.reveal(on: screen, target: .cameraIsland)
            try expect(controller.companionRevealTarget == .corner(state.robotPlacement.externalCorner)
                       && controller.robot.orbitLayout == nil && controller.bin.isVisible,
                       "A host without a physical island preserves the configured corner fallback")
            print("NOT VERIFIED: native controller island input needs a connected physical camera-island display; synthetic renderer hit-region checks ran separately.")
            controller.shutdown()
            try expect(controller.isShutDown && !controller.bin.isVisible && !controller.board.isVisible,
                       "The fallback-only fixture closes every owned panel")
        }
        print("PASS: \(checks) robot drop checks (private pasteboards, isolated archive, native destination callbacks and corner panels)")
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw NSError(domain: "DaBinRobotDropTests", code: 2,
            userInfo: [NSLocalizedDescriptionKey: message]) }
        return value
    }
}
