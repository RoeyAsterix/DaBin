import AppKit
import QuartzCore

/// A transient image of our own clipped robot, in the exact screen coordinates
/// where the user clicked. No desktop pixels or user captures enter this image.
struct RobotPerchHandoff {
    let image: CGImage
    let screenFrame: CGRect
}

@MainActor
final class RobotView: NSView {
    private static let interactionTooltip = "Click to open DaBin · drop here · hover then ⌃V or ⌘V to paste"
    var showTooltips = true {
        didSet { toolTip = showTooltips ? Self.interactionTooltip : nil }
    }
    var onPaste: (() -> Void)?
    var onDaily: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onDrop: ((NSPasteboard) -> Void)?
    /// Check admission both during hover and at release, so a workspace
    /// operation cannot turn an accepted-looking drop into a silent no-op.
    var canAcceptDrop: (() -> Bool)?
    var onDragState: ((Bool) -> Void)?
    var onFocus: (() -> Void)?
    var onHoverChange: (() -> Void)?
    private let character: RobotCharacterView
    private let indicator = NSTextField(labelWithString: "")
    private let recordingSign: RobotProjectSignView
    /// The controller can reserve a readable board without scaling the robot.
    var cornerCharacterFrame: CGRect? {
        didSet { needsLayout = true; layoutSubtreeIfNeeded(); updateTrackingAreas() }
    }
    /// Extra stage space leaves the physical camera and its mouse targets fixed.
    var orbitContentOffset = CGPoint.zero {
        didSet { needsLayout = true; layoutSubtreeIfNeeded(); updateTrackingAreas() }
    }
    var recordingProjectName: String? { recordingSign.projectName }
    var recordingStatusLabel: String? { recordingSign.projectName == nil ? nil : recordingSign.statusText }
    var recordingSignIsVisible: Bool { !recordingSign.isHidden }
    var recordingSignFrame: CGRect { recordingSign.boardFrame }
    var recordingSignFontSize: CGFloat { recordingSign.fontSize }
    var recordingShowsVoiceRecorder: Bool { recordingSign.isVoiceRecording }
    var recordingReelsAreSpinning: Bool { recordingSign.recordingReelsAreSpinning }
    private var feedbackTask: Task<Void, Never>?
    private var hoverTrackingArea: NSTrackingArea?
    private var lastPasteEvent: NSEvent?
    private(set) var orbitLayout: QuietOrbitLayout?
    private(set) var orbitPerch: QuietOrbitPerch = .bottom
    private var requestedOrbitPerch: QuietOrbitPerch = .bottom
    private(set) var isOrbitRetreating = false
    private var orbitGeneration: UInt64 = 0
    private var orbitTask: Task<Void, Never>?
    private let orbitMask = CAShapeLayer()
    private let reduceMotion: RobotCharacterView.ReduceMotionProvider
    private var companionEntrance: RobotEntrance?
    private(set) var companionProgress: CGFloat = 0
    private var companionPointer = CGPoint.zero
    private var edgeRoute: QuietOrbitEdgeRoute?
    private var edgeDistance: CGFloat = 0
    private var edgePose: QuietOrbitEdgeRoute.Pose?
    private var edgeSampleTime: TimeInterval?
    private var edgeStride: CGFloat = 0
    private(set) var isPresented = false
    private(set) var isIslandStage = false
    private var bodyInteractionRegions: [NSRect] {
        if let orbitLayout {
            if let edgePose {
                var artwork = edgePose.artwork
                if character.layer?.animation(forKey: "robot.edge-travel") != nil,
                   let visible = character.layer?.presentation() {
                    artwork = artwork.offsetBy(dx: visible.frame.minX - character.frame.minX,
                                               dy: visible.frame.minY - character.frame.minY)
                }
                return orbitLayout.interactionRegions(for: artwork, local: true).map(offsetOrbitFrame)
            }
            return orbitLayout.interactionRegions(for: orbitPerch, local: true).map(offsetOrbitFrame)
        }
        if let cornerCharacterFrame { return [cornerCharacterFrame] }
        return [CornerGeometry.robotInteractionFrame(in: bounds, target: isIslandStage ? .cameraIsland : .corner(.topRight))]
    }
    var interactionBounds: NSRect {
        let body = bodyInteractionRegions.reduce(NSRect.null) { $0.union($1) }
        let stable = recordingSignIsVisible ? body.union(recordingSignFrame) : body
        let plate = recordingSign.visibleBoardBounds
        return plate.isEmpty ? stable : stable.union(recordingSign.convert(plate, to: self))
    }
    var bodyBounds: NSRect {
        if let orbitLayout {
            let artwork = edgePose?.artwork ?? orbitLayout.visibleRobotFrame(for: orbitPerch)
            return offsetOrbitFrame(artwork.offsetBy(dx: -orbitLayout.panelFrame.minX, dy: -orbitLayout.panelFrame.minY))
        }
        if let cornerCharacterFrame { return cornerCharacterFrame }
        return CornerGeometry.robotBodyFrame(in: bounds, target: isIslandStage ? .cameraIsland : .corner(.topRight))
    }
    var transitionBodyBounds: NSRect {
        if orbitLayout != nil, companionEntrance != nil, let layer,
           let visible = character.companionArtworkFrame(in: layer) {
            return visible
        }
        let rendererFrame = character.layer?.presentation()?.frame ?? character.frame
        return RobotCharacterView.transitionArtworkFrame(in: rendererFrame,
            mirrored: orbitLayout != nil && orbitPerch.isMirrored)
    }
    func perchHandoff() -> RobotPerchHandoff? {
        guard isPresented, let orbitLayout, let window, let root = layer else { return nil }
        let source = root.presentation() ?? root
        // Include reaching hands at the hardware lip and the moving renderer,
        // even on a click during its initial peek. Keep all allocations bounded.
        let renderer = character.layer?.presentation()?.frame ?? character.frame
        let camera = offsetOrbitFrame(orbitLayout.cameraFrameInPanel)
        let crop = renderer.union(transitionBodyBounds).insetBy(dx: -12, dy: -12)
            .intersection(bounds).integral
        let scale = min(3, max(1, window.backingScaleFactor))
        guard !crop.isEmpty, crop.width.isFinite, crop.height.isFinite,
              crop.width * scale <= 768, crop.height * scale <= 768 else { return nil }
        let width = Int(ceil(crop.width * scale)), height = Int(ceil(crop.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -crop.minX, y: -crop.minY)
        // The panel deliberately hides the robot behind the camera. Preserve
        // that cutout even when this bitmap moves to a separate stage layer.
        context.addRect(bounds)
        context.addRect(camera)
        context.clip(using: .evenOdd)
        source.render(in: context)
        guard let image = context.makeImage() else { return nil }
        return RobotPerchHandoff(image: image, screenFrame: window.convertToScreen(convert(crop, to: nil)))
    }

    var hoverBounds: NSRect { isIslandStage || cornerCharacterFrame != nil || recordingSignIsVisible ? interactionBounds : bounds.insetBy(dx: 4, dy: 4) }
    var mood: RobotMood { character.mood }
    var currentReceiptReaction: RobotReceiptReaction? { character.currentReceiptReaction }
    var motionState: RobotMotionState { character.motionState }
    var hasActiveAmbientMotion: Bool { character.hasActiveAmbientMotion }
    var isSaving = false {
        didSet {
            if isSaving && !oldValue { clearFeedback() }
            updateIndicator()
            if isSaving { companionEntrance = nil; companionProgress = 0; settleOrbitForCapture() }
            if isSaving != oldValue { character.send(.saving(isSaving)) }
        }
    }
    private var isOverDrop = false { didSet { updateIndicator() } }
    private var feedback: String?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame frameRect: NSRect, reduceMotion: @escaping RobotCharacterView.ReduceMotionProvider = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }) {
        self.reduceMotion = reduceMotion
        let sign = RobotProjectSignView(reduceMotion: reduceMotion)
        recordingSign = sign
        // A held-prop pose has one rigid body. The whole native stage can still
        // reveal/retreat together, while a greeting or digest cannot pull the
        // robot's shoulders away from its hands and board.
        character = RobotCharacterView(frame: frameRect.insetBy(dx: 4, dy: 4), reduceMotion: {
            reduceMotion() || sign.projectName != nil
        })
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        addSubview(character)
        addSubview(recordingSign)
        indicator.frame = NSRect(x: 43, y: 61, width: 25, height: 22)
        indicator.font = .systemFont(ofSize: 14, weight: .semibold)
        indicator.alignment = .center
        indicator.textColor = .white
        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = NSColor(calibratedRed: 0.42, green: 0.31, blue: 0.55, alpha: 1).cgColor
        indicator.layer?.cornerRadius = 10
        indicator.isHidden = true
        addSubview(indicator)
        registerForDraggedTypes(InputService.dragTypes)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("DaBin purple robot")
        setAccessibilityHelp("Click once or press Return to open DaBin, even while the robot moves. Drop onto him, or hover and press Control V or Command V to paste. Escape hides DaBin.")
        toolTip = Self.interactionTooltip
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        if let orbitLayout {
            if orbitTask == nil { character.frame = orbitFrame(in: orbitLayout) }
            orbitMask.frame = bounds
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(offsetOrbitFrame(orbitLayout.cameraFrameInPanel))
            orbitMask.path = path
            orbitMask.fillRule = .evenOdd
            layer?.mask = orbitMask
        } else {
            layer?.mask = nil
            character.frame = cornerCharacterFrame ?? (isIslandStage ? bounds : bounds.insetBy(dx: 4, dy: 4))
        }
        recordingSign.frame = bounds
        updateRecordingSignAttachment()
        if let orbitLayout {
            indicator.font = .systemFont(ofSize: 11, weight: .semibold)
            let body = bodyBounds
            var badge = NSRect(x: orbitPerch.isMirrored ? body.minX - 10 : body.maxX - 7,
                               y: body.minY - 3, width: 18, height: 18)
            badge.origin.x = min(max(badge.minX, 0), max(0, bounds.width - badge.width))
            badge.origin.y = min(max(badge.minY, 0), max(0, bounds.height - badge.height))
            let camera = offsetOrbitFrame(orbitLayout.cameraFrameInPanel)
            if badge.intersects(camera) {
                badge.origin.y = max(0, camera.minY - badge.height - 2)
            }
            indicator.frame = badge
            indicator.layer?.cornerRadius = 9
        } else {
            indicator.font = .systemFont(ofSize: 14, weight: .semibold)
            indicator.layer?.cornerRadius = 10
            indicator.frame = isIslandStage
            ? NSRect(x: bodyBounds.maxX - 22, y: bodyBounds.maxY - 23, width: 25, height: 22)
            : NSRect(x: (cornerCharacterFrame?.minX ?? 0) + 43,
                     y: (cornerCharacterFrame?.minY ?? 0) + 61, width: 25, height: 22)
        }
    }

    /// Monitoring holds a project sign. Audio holds a recorder, which remains
    /// visible with still reels when paused; pausing monitoring removes its sign.
    func setProjectRecording(projectName: String?, color: NSColor?, isEnabled: Bool,
                             isPaused: Bool = false, statusText: String? = nil,
                             isVoiceRecording: Bool = false) {
        if isEnabled && (!isPaused || isVoiceRecording) && projectName != nil, companionEntrance != nil {
            companionEntrance = nil; companionProgress = 0
            character.send(.reveal(.top))
        }
        recordingSign.configure(projectName: isEnabled ? projectName : nil, color: color,
                                isPaused: isPaused, statusText: statusText, isVoiceRecording: isVoiceRecording)
        character.refreshMotionPreference()
        character.setNativeArmsHidden(recordingSign.projectName != nil)
        let destination = recordingSign.projectName.map {
            ", \(recordingSign.statusText.lowercased()) \($0)"
        } ?? ""
        setAccessibilityLabel("DaBin purple robot" + destination)
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateTrackingAreas()
    }

    private func offsetOrbitFrame(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: orbitContentOffset.x, dy: orbitContentOffset.y)
    }

    private func updateRecordingSignAttachment(rendererFrame: CGRect? = nil,
                                               duration: TimeInterval = 0) {
        guard recordingSign.projectName != nil else { recordingSign.isHidden = true; return }
        recordingSign.isHidden = !isPresented
        character.setNativeArmsHidden(true)
        let renderer = rendererFrame ?? character.frame
        let mirrored = orbitLayout != nil && orbitPerch.isMirrored
        let artwork = RobotCharacterView.transitionArtworkFrame(in: renderer, mirrored: mirrored)
        let size = recordingSign.preferredSize(maximumWidth:
            min(RobotProjectSignView.preferredSize.width, max(0, bounds.width - 8)))
        var board = CGRect(x: min(max(4, artwork.midX - size.width / 2), max(4, bounds.width - size.width - 4)),
                           y: max(4, artwork.minY - size.height + 3), width: size.width, height: size.height)
        if let orbitLayout {
            let camera = offsetOrbitFrame(orbitLayout.cameraFrameInPanel)
            if board.intersects(camera) { board.origin.y = max(4, camera.minY - size.height - 2) }
        }
        let scale = min(renderer.width / 64, renderer.height / 78)
        // These are the canonical vector renderer's shoulder anchors, transformed
        // into y-up stage coordinates. Only their positions mirror, never text.
        let shoulderY = renderer.midY + (39 - 40.58) * scale
        let offset = 19.74 * scale
        let left = CGPoint(x: renderer.midX - offset, y: shoulderY)
        let right = CGPoint(x: renderer.midX + offset, y: shoulderY)
        recordingSign.updateAttachment(boardFrame: board, leftShoulder: left, rightShoulder: right,
                                       armWidth: max(2.4, 4.62 * scale), duration: duration)
    }

    // The artwork and badge are decoration. Keep one stable destination around
    // the robot, while the extra island animation space stays click-through.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard containsInteraction(localPoint), super.hitTest(point) != nil else { return nil }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: hoverBounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        hoverTrackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        updatePointerMotion(for: event)
        onHoverChange?()
    }
    override func mouseMoved(with event: NSEvent) {
        updatePointerMotion(for: event)
    }
    override func mouseExited(with event: NSEvent) {
        if companionEntrance == nil { character.send(.hover(false)) }
        onHoverChange?()
    }

    override func mouseDown(with event: NSEvent) {
        // AppKit's click count includes clicks made before this target appeared.
        // A retry must open too; hiding the robot on open rejects queued repeats.
        requestOpen()
    }

    @discardableResult
    private func requestOpen() -> Bool {
        guard isPresented, !isHidden, let window, window.isVisible, let onDaily else { return false }
        onFocus?()
        window.makeKey()
        window.makeFirstResponder(self)
        onDaily()
        return true
    }

    private func updatePointerMotion(for event: NSEvent) {
        if companionEntrance != nil {
            companionPointer = normalizedPointer(for: event)
            applyCompanionPose()
        } else {
            character.send(.hover(containsInteraction(convert(event.locationInWindow, from: nil)), pointer: normalizedPointer(for: event)))
        }
    }

    override func keyDown(with event: NSEvent) {
        if handlePasteShortcut(event) { return }
        if event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == " " { requestOpen() }
        else if event.keyCode == 53 {
            if let onDismiss { onDismiss() }
            else { window?.orderOut(nil) }
        }
        else { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handlePasteShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    static func isPasteShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard modifiers == .control || modifiers == .command else { return false }
        // Some layouts report Control-V as its literal control character.
        return event.charactersIgnoringModifiers?.lowercased() == "v" ||
            (modifiers == .control && event.characters == "\u{16}")
    }

    @discardableResult
    func handlePasteShortcut(_ event: NSEvent) -> Bool {
        guard Self.isPasteShortcut(event) else { return false }
        // Consume repeats without capturing, and share one path with Edit > Paste.
        // AppKit can route the same event through more than one responder method.
        guard !event.isARepeat else { return true }
        if let lastPasteEvent,
           lastPasteEvent === event ||
           (lastPasteEvent.timestamp == event.timestamp &&
            lastPasteEvent.windowNumber == event.windowNumber &&
            lastPasteEvent.keyCode == event.keyCode &&
            lastPasteEvent.modifierFlags == event.modifierFlags) { return true }
        lastPasteEvent = event
        onPaste?()
        return true
    }

    @objc func paste(_ sender: Any?) {
        if let event = NSApp.currentEvent, handlePasteShortcut(event) { return }
        onPaste?()
    }
    @objc private func showDaily(_ sender: Any?) { requestOpen() }
    override func accessibilityPerformPress() -> Bool { requestOpen() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let paste = menu.addItem(withTitle: "Paste into DaBin", action: #selector(paste(_:)), keyEquivalent: "")
        paste.target = self
        paste.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        let daily = menu.addItem(withTitle: "Open Daily", action: #selector(showDaily(_:)), keyEquivalent: "")
        daily.target = self
        daily.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
        let theme = ThemeSettings()
        menu.insertItem(.sectionHeader(title: DaBinMenuHeading.robotActions.title), at: 0)
        DaBinMenuArtwork.apply(to: menu, accent: ThemeSettings.accentNSColor(for: theme.selectedHex),
                              dark: theme.darkModeEnabled, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                              bubble: theme.workspaceStyle.usesRoundedSurfaces)
        return menu
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropTarget(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropTarget(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { setDropActive(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        updateDropTarget(sender) == .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setDropActive(false) }
        guard acceptsDrop(sender), let onDrop else { return false }
        // Read the representations synchronously while AppKit still owns the
        // transfer. InputService then imports them asynchronously into the archive.
        onDrop(sender.draggingPasteboard)
        return true
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { setDropActive(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setDropActive(false) }

    private func acceptsDrop(_ sender: NSDraggingInfo) -> Bool {
        containsInteraction(convert(sender.draggingLocation, from: nil))
            && onDrop != nil && (canAcceptDrop?() ?? true)
            && sender.draggingSourceOperationMask.contains(.copy)
            && InputService.canReceive(sender.draggingPasteboard)
    }

    private func updateDropTarget(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = acceptsDrop(sender)
        setDropActive(accepted)
        return accepted ? .copy : []
    }

    private func setDropActive(_ active: Bool) {
        guard isOverDrop != active else { return }
        isOverDrop = active
        if active {
            clearFeedback()
            recordingSign.cancelSavedReaction()
            companionEntrance = nil; companionProgress = 0; settleOrbitForCapture()
        }
        character.send(.acceptedDrag(active))
        onDragState?(active)
    }

    func present(from entrance: RobotEntrance) {
        companionEntrance = nil
        cancelOrbitTransition()
        orbitLayout = nil
        edgeRoute = nil; edgePose = nil; edgeSampleTime = nil; edgeStride = 0
        character.setArtworkMirrored(false)
        configureIslandStage(false)
        isPresented = true
        character.send(.reveal(entrance))
        updateRecordingSignAttachment()
    }

    func hideCharacter() {
        clearFeedback()
        recordingSign.cancelSavedReaction()
        companionEntrance = nil
        companionProgress = 0
        cancelOrbitTransition()
        isPresented = false
        character.send(.hide)
        recordingSign.isHidden = true
    }

    @discardableResult
    func peekFromIsland() -> TimeInterval {
        configureIslandStage(true)
        isPresented = true
        let duration = character.playIslandPeek()
        updateRecordingSignAttachment()
        return duration
    }

    func climbFromIsland() {
        if let orbitLayout {
            revealOrbit(in: orbitLayout, at: orbitPerch)
            return
        }
        configureIslandStage(true)
        isPresented = true
        _ = character.playIslandClimb()
        updateRecordingSignAttachment()
    }

    private func configureIslandStage(_ enabled: Bool) {
        isIslandStage = enabled
        character.configureIslandStage(enabled)
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateTrackingAreas()
    }

    func refreshMotionPreference() {
        if reduceMotion() {
            character.layer?.removeAnimation(forKey: "robot.edge-travel")
            recordingSign.cancelSavedReaction()
        }
        if companionEntrance != nil { applyCompanionPose() }
        else { character.refreshMotionPreference() }
    }

    /// Entry and retreat keep their target. A pointer tracing the edge can
    /// lead the fully emerged character without moving the native panel.
    func presentCompanion(from entrance: RobotEntrance, orbit: QuietOrbitLayout? = nil,
                          perch: QuietOrbitPerch = .bottom) {
        if let orbit {
            configureOrbit(orbit, perch: perch)
            let route = QuietOrbitEdgeRoute(layout: orbit)
            edgeRoute = route
            edgeDistance = route.distance(for: perch)
            character.frame = orbitFrame(in: orbit)
        } else { present(from: entrance) }
        companionEntrance = orbit != nil ? perch.companionEntrance : entrance
        companionProgress = 0
        companionPointer = .zero
        isPresented = true
        applyCompanionPose(immediate: orbit != nil)
    }

    func updateCompanion(_ snapshot: RobotCompanionEncounter.Snapshot,
                         following screenPoint: CGPoint? = nil, at time: TimeInterval? = nil) {
        guard companionEntrance != nil else { return }
        companionProgress = snapshot.progress
        companionPointer = snapshot.pointer
        edgeStride = 0
        if let time, time.isFinite {
            let delta = min(0.15, max(0, time - (edgeSampleTime ?? time)))
            edgeSampleTime = time
            if let screenPoint, snapshot.progress >= 0.55, !reduceMotion() {
                followIslandEdge(toward: screenPoint, elapsed: delta)
            }
        }
        applyCompanionPose()
    }

    private func followIslandEdge(toward point: CGPoint, elapsed: TimeInterval) {
        guard let route = edgeRoute, let layout = orbitLayout,
              point.x.isFinite, point.y.isFinite, elapsed > 0 else { return }
        let remaining = route.nearestDistance(to: point) - edgeDistance
        guard abs(remaining) > 0.4 else { return }
        let step = min(abs(remaining) * (1 - exp(-7 * elapsed)), 125 * elapsed)
        let displacement = remaining < 0 ? -step : step
        edgeDistance += displacement
        let pose = route.pose(at: edgeDistance)
        edgePose = pose
        orbitPerch = pose.perch
        requestedOrbitPerch = pose.perch
        companionEntrance = pose.perch.companionEntrance
        edgeStride = sin(edgeDistance * .pi / 12) * min(1, step / 4)
        character.setArtworkMirrored(pose.perch.isMirrored)
        // Animate the drawing between the existing pointer clock's samples.
        // Read the presented layer for a click or reversal midway through this leg.
        let underway = character.layer?.animation(forKey: "robot.edge-travel") != nil
        let start = underway ? (character.layer?.presentation()?.frame.origin ?? character.frame.origin) : character.frame.origin
        character.frame = orbitFrame(in: layout)
        let end = character.frame.origin
        let travel = CABasicAnimation(keyPath: "position")
        travel.isAdditive = true
        travel.fromValue = NSValue(point: CGPoint(x: start.x - end.x, y: start.y - end.y))
        travel.toValue = NSValue(point: .zero)
        travel.duration = min(0.12, elapsed)
        travel.timingFunction = CAMediaTimingFunction(name: .linear)
        character.layer?.add(travel, forKey: "robot.edge-travel")
        updateTrackingAreas()
    }

    private func orbitFrame(in layout: QuietOrbitLayout, hidden: Bool = false) -> CGRect {
        guard let edgePose else {
            return offsetOrbitFrame(layout.robotFrame(for: orbitPerch, hidden: hidden, local: true))
        }
        let artwork = hidden ? edgePose.tuckedArtwork : edgePose.artwork
        return offsetOrbitFrame(layout.rendererFrame(for: artwork, mirrored: orbitPerch.isMirrored, local: true))
    }

    private func applyCompanionPose(immediate: Bool = false) {
        guard let entrance = companionEntrance else { return }
        var pointer = companionPointer
        var grip: CGPoint?
        var islandTuckOffset: CGPoint?
        if let orbitLayout {
            let camera = offsetOrbitFrame(orbitLayout.cameraFrameInPanel)
            let renderer = character.frame
            let scale = min(renderer.width / 64, renderer.height / 78)
            if scale > 0 {
                // The renderer stays at its clickable perch. Convert the tucked
                // frame into its mirrored, y-down artwork coordinate system.
                let tucked = orbitFrame(in: orbitLayout, hidden: true)
                let dx = (tucked.midX - renderer.midX) / scale
                islandTuckOffset = CGPoint(x: orbitPerch.isMirrored ? -dx : dx,
                                           y: (renderer.midY - tucked.midY) / scale)
                let gripOffset: CGFloat = entrance == .top ? (orbitPerch.isMirrored ? 20 : -20) * scale : 0
                // A taller menu bar can end below the measured housing. The
                // first eyes and gripping hand belong to the usable edge,
                // never to the reserved pixels above this native stage.
                let lipY = min(camera.minY, bounds.maxY)
                let contact = CGPoint(x: min(camera.maxX, max(camera.minX, renderer.midX + gripOffset)),
                                      y: min(camera.maxY, max(lipY, renderer.midY)))
                let designX = 32 + (contact.x - renderer.midX) / scale
                grip = CGPoint(x: orbitPerch.isMirrored ? 64 - designX : designX,
                               y: 39 - (contact.y - renderer.midY) / scale)
            }
            if orbitPerch.isMirrored { pointer.x = -pointer.x }
        }
        let reduced = reduceMotion()
        character.applyCompanionPose(revealProgress: companionProgress, pointer: pointer,
            entrance: entrance, expressionOnly: reduced, duration: immediate || reduced ? 0 : 0.12,
            gripPoint: grip, islandTuckOffset: islandTuckOffset, edgeStride: edgeStride)
    }

    func stopFeedback() {
        companionEntrance = nil
        cancelOrbitTransition()
        clearFeedback()
        recordingSign.cancelSavedReaction()
        isSaving = false; isOverDrop = false
        isPresented = false
        character.stopMotion()
        recordingSign.isHidden = true
        updateIndicator()
    }

    func digest(success: Bool, partial: Bool = false, content: RobotReceiptContent = .caption) {
        companionEntrance = nil; companionProgress = 0
        clearFeedback()
        feedback = success ? (partial ? "!" : "✓") : "!"
        updateIndicator()
        character.send(.result(success ? (partial ? .partialSuccess : .success) : .failure), receiptContent: content)
        if success && !partial {
            if recordingSign.projectName != nil && !recordingSign.isVoiceRecording {
                recordingSign.playSavedReaction(content: content)
            }
        } else {
            recordingSign.cancelSavedReaction()
        }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: success ? (partial ? "Some captures saved; some items failed" : "Capture saved") : "Capture failed",
            .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.3))
            guard let self, !Task.isCancelled else { return }
            self.feedbackTask = nil
            self.feedback = nil
            self.character.send(.feedbackExpired)
            self.updateIndicator()
        }
    }

    private func clearFeedback() {
        feedbackTask?.cancel()
        feedbackTask = nil
        feedback = nil
        updateIndicator()
    }

    /// Only the small usable target accepts input; measured hardware is excluded.
    func containsInteraction(_ localPoint: NSPoint) -> Bool {
        guard bounds.contains(localPoint) else { return false }
        if let orbitLayout, offsetOrbitFrame(orbitLayout.cameraFrameInPanel).contains(localPoint) { return false }
        // The board is visible artwork too. Test the separate regions so the
        // transparent space between robot and board never steals desktop input.
        return bodyInteractionRegions.contains { $0.contains(localPoint) }
            || (recordingSignIsVisible && recordingSignFrame.contains(localPoint))
            || recordingSign.containsVisibleBoard(recordingSign.convert(localPoint, from: self))
    }

    func configureOrbit(_ layout: QuietOrbitLayout, perch: QuietOrbitPerch) {
        edgeRoute = nil; edgePose = nil; edgeSampleTime = nil; edgeStride = 0
        companionEntrance = nil
        cancelOrbitTransition()
        orbitLayout = layout
        orbitPerch = perch
        requestedOrbitPerch = perch
        isIslandStage = true
        character.configureIslandStage(false)
        character.configureQuietOrbit(true)
        character.setArtworkMirrored(perch.isMirrored)
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateTrackingAreas()
    }

    func revealOrbit(in layout: QuietOrbitLayout, at perch: QuietOrbitPerch) {
        configureOrbit(layout, perch: perch)
        isPresented = true
        character.send(.reveal(.top))
        character.frame = offsetOrbitFrame(layout.robotFrame(for: perch, hidden: !reduceMotion(), local: true))
        character.alphaValue = reduceMotion() ? 0 : 1
        updateRecordingSignAttachment()
        recordingSign.alphaValue = character.alphaValue
        animateOrbit(to: offsetOrbitFrame(layout.robotFrame(for: perch, local: true)), alpha: 1,
                     duration: reduceMotion() ? 0.15 : 0.48)
    }

    /// Duck behind the housing before moving to a deliberate new perch.
    func relocateOrbit(to perch: QuietOrbitPerch) {
        guard let layout = orbitLayout, perch != requestedOrbitPerch, !isSaving, !isOverDrop else { return }
        cancelOrbitTransition()
        edgePose = nil
        requestedOrbitPerch = perch
        let generation = orbitGeneration
        let oldPerch = orbitPerch
        let reduced = reduceMotion()
        animateOrbit(to: reduced ? character.frame : offsetOrbitFrame(layout.robotFrame(for: oldPerch, hidden: true, local: true)),
                     alpha: 0, duration: reduced ? 0.15 : 0.32)
        orbitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(reduced ? 0.15 : 0.32))
            guard let self, !Task.isCancelled, self.orbitGeneration == generation else { return }
            self.orbitTask = nil
            self.orbitPerch = perch
            self.character.setArtworkMirrored(perch.isMirrored)
            self.character.frame = self.offsetOrbitFrame(layout.robotFrame(for: perch, hidden: !reduced, local: true))
            self.updateRecordingSignAttachment()
            self.animateOrbit(to: self.offsetOrbitFrame(layout.robotFrame(for: perch, local: true)), alpha: 1,
                              duration: reduced ? 0.15 : 0.48)
            // Receipt feedback is laid out by the destination view, rather
            // than by its animated character. Keep that badge attached to the
            // new perch before the next save exposes it.
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
            self.updateTrackingAreas()
        }
    }

    func retreatOrbit(completion: @escaping () -> Void) {
        guard let layout = orbitLayout, !isOrbitRetreating else { return }
        cancelOrbitTransition()
        isOrbitRetreating = true
        let generation = orbitGeneration
        let duration = reduceMotion() ? 0.15 : 0.44
        animateOrbit(to: reduceMotion() ? character.frame : offsetOrbitFrame(layout.robotFrame(for: orbitPerch, hidden: true, local: true)),
                     alpha: 0, duration: duration)
        orbitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled, self.orbitGeneration == generation else { return }
            self.orbitTask = nil
            self.isOrbitRetreating = false
            self.isPresented = false
            self.character.send(.hide)
            self.recordingSign.isHidden = true
            completion()
        }
    }

    private func animateOrbit(to frame: NSRect, alpha: CGFloat, duration: TimeInterval) {
        updateRecordingSignAttachment(rendererFrame: frame, duration: duration)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            character.animator().frame = frame
            character.animator().alphaValue = alpha
            recordingSign.animator().alphaValue = alpha
        }
    }

    private func cancelOrbitTransition() {
        orbitGeneration &+= 1
        orbitTask?.cancel(); orbitTask = nil
        isOrbitRetreating = false
        character.layer?.removeAllAnimations()
        character.alphaValue = 1
        recordingSign.cancelAttachmentMotion()
        recordingSign.alphaValue = 1
    }

    private func settleOrbitForCapture() {
        guard let layout = orbitLayout else { return }
        cancelOrbitTransition()
        requestedOrbitPerch = orbitPerch
        character.frame = orbitFrame(in: layout)
        updateRecordingSignAttachment()
    }

    private func normalizedPointer(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let area = interactionBounds
        guard area.width > 0, area.height > 0 else { return .zero }
        return CGPoint(x: min(1, max(-1, (point.x - area.midX) / (area.width / 2))),
                       y: min(1, max(-1, (area.midY - point.y) / (area.height / 2))))
    }

    private func updateIndicator() {
        indicator.stringValue = feedback ?? (isSaving ? "…" : (isOverDrop ? "↓" : ""))
        indicator.isHidden = indicator.stringValue.isEmpty
        needsDisplay = true
    }
}


private extension QuietOrbitPerch {
    // Every island approach emerges beneath the safe edge. Mirroring still
    // selects the gripping hand, without putting the first eyes beside the bar.
    var companionEntrance: RobotEntrance { .top }
}
