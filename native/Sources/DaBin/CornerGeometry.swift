import AppKit

enum CornerGeometry {
    /// Reserve the labeled navigation and search header before sizing the
    /// receipt feed. Longer lists scroll inside the screen's available space.
    @MainActor static func dailyPanelHeight(for state: AppState) -> CGFloat {
        let extra: CGFloat = state.notificationMessage != nil ? 45 : 0
        let feed = state.dailyCaptureSnapshot.cards
        guard !feed.isEmpty else { return 380 + extra }
        let featuredID = feed.lazy.compactMap { item -> CaptureCardGroup? in
            if case .capture(let card) = item { return card }
            return nil
        }.first { !$0.isImportedBatch && !$0.isAIThreadDay && !$0.primary.isMinimized
            && $0.primary.thumbnailRelativePath != nil }?.primary.id

        func cardHeight(_ card: CaptureCardGroup, includesSingleFrameSpacing: Bool = true) -> CGFloat {
            if card.isAIThreadDay { return card.captures.contains { $0.aiWork?.path != nil } ? 230 : 114 }
            if card.isImportedBatch {
                if card.isMinimized { return CollectionPreviewLayout.previewHeight(compact: false) + 170 }
                var height = CGFloat(92 + card.captures.count * 58)
                if !card.primary.comment.isEmpty { height += 30 }
                if card.primary.reminderAt != nil { height += 22 }
                return height
            }
            let capture = card.primary
            let promoted = state.isTaskAtTop(capture)
            // Top-level single-caption cards include six points of breathing
            // room on each side of their rounded frame. Automatic-hour actions
            // supply their own outer card and omit this spacing.
            let frameSpacing: CGFloat = includesSingleFrameSpacing ? 12 : 0
            // The minimized row still keeps its action controls inside the
            // frame, so reserve enough room for the complete rounded bottom
            // edge above the board footer.
            var height: CGFloat = (capture.isMinimized ? 112 : 118) + frameSpacing
            if promoted { height += 32 }
            if capture.isMinimized {
                if capture.isTask { height += 12 }
                return height
            }
            let featured = capture.id == featuredID
            let titleSize: CGFloat = featured ? 19.55 : 16.1
            let timestampWidth: CGFloat = capture.isTask ? (capture.isCompleted ? 98 : 66) : 44
            let thumbnailWidth: CGFloat = !featured && capture.kind != .text && capture.kind != .task ? 67 : 0
            let contentWidth: CGFloat = 348 - (promoted ? 20 : 0)
            let titleWidth = max(100, contentWidth - timestampWidth - 11 - thumbnailWidth)
            let titleFont = NSFont.systemFont(ofSize: titleSize, weight: .medium)
            let lineHeight = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
            let titleHeight = measuredTextHeight(capture.title.isEmpty ? "Untitled capture" : capture.title,
                                                font: titleFont, width: titleWidth, maximumLines: 3)
            height += max(0, titleHeight - lineHeight)
            if !capture.previewDescription.isEmpty {
                height += measuredTextHeight(capture.previewDescription, font: .systemFont(ofSize: 12),
                                             width: titleWidth, maximumLines: 2) + 4
            }
            if !capture.comment.isEmpty {
                height += measuredTextHeight(capture.comment, font: .systemFont(ofSize: 12),
                                             width: contentWidth, maximumLines: 2) + 7
            }
            if capture.reminderAt != nil { height += 22 }
            if capture.kind == .link && !promoted { height += 18 }
            return height
        }

        let maximum: CGFloat = 560
        var height: CGFloat = 235 + (featuredID == nil ? 0 : 125) + extra
        // Rows beyond the window's height cap scroll; measuring their text
        // cannot change the frame. Expanded clipboard hours can hold many rows.
        for item in feed {
            switch item {
            case .capture(let card):
                height += cardHeight(card)
            case .automaticHour(let group):
                if state.isHourlyGroupExpanded(group.id) {
                    height += 58
                    for action in group.actions {
                        height += 34
                        for card in action.cards {
                            height += cardHeight(card, includesSingleFrameSpacing: false)
                            if height >= maximum { return maximum }
                        }
                    }
                } else {
                    height += CollectionPreviewLayout.previewHeight(compact: false) + 134
                }
            }
            if height >= maximum { return maximum }
        }
        return max(380, height)
    }

    private static func measuredTextHeight(_ text: String, font: NSFont, width: CGFloat, maximumLines: Int) -> CGFloat {
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let bounds = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: font])
        return min(CGFloat(maximumLines) * lineHeight, max(lineHeight, ceil(bounds.height)))
    }

    static func corner(at point: NSPoint, in frame: NSRect, threshold: CGFloat = 9) -> ScreenCorner? {
        guard frame.insetBy(dx: -1, dy: -1).contains(point) else { return nil }
        let left = point.x <= frame.minX + threshold
        let right = point.x >= frame.maxX - threshold
        let bottom = point.y <= frame.minY + threshold
        let top = point.y >= frame.maxY - threshold
        if left && bottom { return .bottomLeft }
        if right && bottom { return .bottomRight }
        if left && top { return .topLeft }
        if right && top { return .topRight }
        return nil
    }

    /// The physical camera cutout is the gap between macOS' two usable menu-bar
    /// areas. Display names and model lists are intentionally not used.
    static func cameraIslandRect(frame: NSRect, safeAreaTop: CGFloat,
                                 auxiliaryLeft: NSRect?, auxiliaryRight: NSRect?) -> NSRect? {
        guard safeAreaTop.isFinite, safeAreaTop > 0,
              let left = auxiliaryLeft, let right = auxiliaryRight,
              left.maxX.isFinite, right.minX.isFinite,
              right.minX - left.maxX >= 24 else { return nil }
        let bottom = max(frame.minY, frame.maxY - safeAreaTop)
        let candidate = NSRect(x: left.maxX, y: bottom,
                               width: right.minX - left.maxX,
                               height: min(safeAreaTop, frame.height))
        guard candidate.width > 0, candidate.height > 0,
              frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: candidate.midX, y: candidate.midY)) else { return nil }
        return candidate
    }

    static func cameraIslandRect(on screen: NSScreen) -> NSRect? {
        cameraIslandRect(frame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                         auxiliaryLeft: screen.auxiliaryTopLeftArea,
                         auxiliaryRight: screen.auxiliaryTopRightArea)
    }

    static func cameraIslandTriggerFrame(on screen: NSScreen) -> NSRect? {
        cameraIslandRect(on: screen).map {
            cameraIslandTriggerFrame(cameraIsland: $0, visible: screen.visibleFrame)
        }
    }

    static func cameraIslandTriggerFrame(cameraIsland: NSRect, visible: NSRect) -> NSRect {
        let bottom = min(cameraIsland.minY, visible.maxY)
        return cameraIsland.union(NSRect(x: cameraIsland.minX, y: bottom - 12,
                                         width: cameraIsland.width, height: 12))
    }

    static func revealTarget(at point: NSPoint, on screen: NSScreen, home: RobotHome,
                             externalCorner: ScreenCorner = .topRight) -> RobotRevealTarget? {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let targets = RobotPlacementPolicy(home: home, externalCorner: externalCorner).targets(
            hasCameraIsland: cameraIslandRect(on: screen) != nil,
            isBuiltIn: displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false)
        if targets.contains(.cameraIsland), cameraIslandTriggerFrame(on: screen)?.contains(point) == true {
            return .cameraIsland
        }
        guard let corner = corner(at: point, in: screen.frame), targets.contains(.corner(corner)) else { return nil }
        return .corner(corner)
    }

    static func robotFrame(corner: ScreenCorner, visible: NSRect) -> NSRect {
        let size = NSSize(width: min(72, visible.width), height: min(88, visible.height))
        return NSRect(x: corner.isRight ? visible.maxX - size.width - 3 : visible.minX + 3,
                      y: corner.isTop ? visible.maxY - size.height - 3 : visible.minY + 3,
                      width: size.width, height: size.height)
    }

    static func robotFrame(cameraIsland: NSRect, visible: NSRect) -> NSRect {
        let size = NSSize(width: min(232, visible.width), height: min(150, visible.height))
        // Borderless NSWindows resolve their origin to whole display points.
        // Match that placement up front so geometry and the actual panel agree.
        let idealX = floor(cameraIsland.midX - size.width / 2)
        return NSRect(x: min(max(idealX, visible.minX), visible.maxX - size.width),
                      y: max(visible.minY, min(visible.maxY, cameraIsland.minY) - size.height),
                      width: size.width, height: size.height)
    }

    /// Island choreography has room to swing, but its transparent side margins
    /// must never become a larger mouse or drop destination.
    static func robotInteractionFrame(in stage: NSRect, target: RobotRevealTarget) -> NSRect {
        guard target == .cameraIsland else { return stage }
        let size = NSSize(width: min(128, stage.width), height: min(130, stage.height))
        return NSRect(x: stage.midX - size.width / 2, y: stage.maxY - size.height,
                      width: size.width, height: size.height)
    }

    /// Board expansion starts at the central body, not at the swept animation
    /// envelope. This also keeps its initial placement below the visible body.
    static func robotBodyFrame(in stage: NSRect, target: RobotRevealTarget) -> NSRect {
        guard target == .cameraIsland else { return stage }
        let size = NSSize(width: min(88, stage.width), height: min(108, stage.height))
        let topInset = min(8, max(0, stage.height - size.height))
        return NSRect(x: stage.midX - size.width / 2, y: stage.maxY - topInset - size.height,
                      width: size.width, height: size.height)
    }

    static func robotFrame(target: RobotRevealTarget, on screen: NSScreen) -> NSRect {
        switch target {
        case .corner(let corner): return robotFrame(corner: corner, visible: screen.visibleFrame)
        case .cameraIsland:
            if let island = cameraIslandRect(on: screen) {
                return QuietOrbitLayout(cameraIsland: island, displayFrame: screen.frame,
                    visibleFrame: screen.visibleFrame, safeAreaTop: screen.safeAreaInsets.top)?.panelFrame ?? .zero
            }
            return robotFrame(cameraIsland: NSRect(x: screen.frame.midX, y: screen.visibleFrame.maxY,
                                                  width: 0, height: 0), visible: screen.visibleFrame)
        }
    }

    static func robotTransitionStageFrame(source: NSRect, destination: NSRect,
                                          handoff: NSRect?, outset: CGFloat,
                                          allowedFrame: NSRect?) -> NSRect {
        let union = destination.union(source).union(handoff ?? source)
            .insetBy(dx: -outset, dy: -outset).integral
        guard let allowedFrame else { return union }
        let clipped = union.intersection(allowedFrame)
        return clipped.isNull || clipped.isEmpty ? .zero : clipped
    }

    static func panelFrame(robot: NSRect, visible: NSRect, corner: ScreenCorner, preferredHeight: CGFloat = 500) -> NSRect {
        let width = min(400, max(280, visible.width - 16))
        let height = min(preferredHeight, max(240, visible.height - 16))
        var frame = NSRect(x: corner.isRight ? robot.maxX - width : robot.minX,
                           y: corner.isTop ? robot.minY - height - 6 : robot.maxY + 6,
                           width: min(width, visible.width), height: min(height, visible.height))
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return frame
    }

    static func panelFrame(robot: NSRect, visible: NSRect, target: RobotRevealTarget,
                           preferredHeight: CGFloat = 500) -> NSRect {
        guard target == .cameraIsland else {
            if case .corner(let corner) = target {
                return panelFrame(robot: robot, visible: visible, corner: corner, preferredHeight: preferredHeight)
            }
            return panelFrame(robot: robot, visible: visible, corner: .bottomRight, preferredHeight: preferredHeight)
        }
        let width = min(400, max(280, visible.width - 16))
        let height = min(preferredHeight, max(240, visible.height - 16))
        var frame = NSRect(x: robot.midX - width / 2, y: robot.minY - height - 6,
                           width: min(width, visible.width), height: min(height, visible.height))
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return frame
    }

    /// Keep the header at the user's chosen point when the board changes height.
    static func movedPanelFrame(topLeft: NSPoint, visible: NSRect, preferredHeight: CGFloat) -> NSRect {
        let size = panelFrame(robot: .zero, visible: visible, corner: .bottomLeft, preferredHeight: preferredHeight).size
        return NSRect(x: min(max(topLeft.x, visible.minX), visible.maxX - size.width),
                      y: min(max(topLeft.y - size.height, visible.minY), visible.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// A filtered board keeps its header still. Extra content scrolls when
    /// there is no more room below the header on this display.
    static func filterPanelFrame(current: NSRect, visible: NSRect, preferredHeight: CGFloat) -> NSRect {
        let width = min(max(0, current.width), max(0, visible.width))
        let top = min(max(current.maxY, visible.minY), visible.maxY)
        let height = min(max(0, preferredHeight), max(0, top - visible.minY))
        return NSRect(x: min(max(current.minX, visible.minX), visible.maxX - width),
                      y: top - height, width: width, height: height)
    }

    static func shouldAnimateFilterTransition(from previous: BoardRoute?, to next: BoardRoute,
                                             previousFilter: CaptureFilter?, filter: CaptureFilter,
                                             visible: Bool, reduceMotion: Bool) -> Bool {
        visible && !reduceMotion && previous == next && (next == .daily || next == .search)
            && previousFilter != nil && previousFilter != filter
    }

    /// Open away from the closest display edge. The compact board's edge stays
    /// fixed whenever the display has enough room for the expanded view.
    static func weeklyExpansionDirection(compact: NSRect, visible: NSRect) -> WeeklyExpansionDirection {
        let leftRoom = max(0, compact.minX - visible.minX)
        let rightRoom = max(0, visible.maxX - compact.maxX)
        return leftRoom > rightRoom ? .left : .right
    }

    static func compactTopLeft(weeklyFrame: NSRect, compactWidth: CGFloat, direction: WeeklyExpansionDirection) -> NSPoint {
        NSPoint(x: direction == .left ? weeklyFrame.maxX - compactWidth : weeklyFrame.minX,
                y: weeklyFrame.maxY)
    }

    static func shouldAnimateWeeklyTransition(from previous: BoardRoute?, to next: BoardRoute,
                                             visible: Bool, reduceMotion: Bool) -> Bool {
        visible && !reduceMotion && previous != nil && previous != next && (previous == .weekly || next == .weekly)
    }
}
