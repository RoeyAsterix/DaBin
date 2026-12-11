import CoreGraphics
import Foundation

/// Reactions retain their facing and small movement below the camera. These
/// names describe pointer approach, never permission to enter the menu bar.
enum QuietOrbitPerch: String, CaseIterable {
    case upperLeft = "upper-left"
    case left
    case lowerLeft = "lower-left"
    case bottom
    case lowerRight = "lower-right"
    case right
    case upperRight = "upper-right"

    var isMirrored: Bool {
        self == .upperLeft || self == .left || self == .lowerLeft
    }

    fileprivate var referenceVisibleOffset: CGPoint {
        // Widen horizontal reactions by one quarter while keeping the same
        // robot size, vertical clearance and tucked positions.
        switch self {
        case .upperLeft: return CGPoint(x: -22.5, y: 0)
        case .left: return CGPoint(x: -15, y: 3)
        case .lowerLeft: return CGPoint(x: -7.5, y: 6)
        case .bottom: return CGPoint(x: 0, y: 9)
        case .lowerRight: return CGPoint(x: 7.5, y: 6)
        case .right: return CGPoint(x: 15, y: 3)
        case .upperRight: return CGPoint(x: 22.5, y: 0)
        }
    }

    fileprivate var referenceHiddenOffset: CGPoint {
        switch self {
        case .upperLeft: return CGPoint(x: -4, y: 0)
        case .left: return CGPoint(x: -3, y: 0)
        case .lowerLeft: return CGPoint(x: -1, y: 0)
        case .bottom: return .zero
        case .lowerRight: return CGPoint(x: 1, y: 0)
        case .right: return CGPoint(x: 3, y: 0)
        case .upperRight: return CGPoint(x: 4, y: 0)
        }
    }
}

/// Value-only mapping from the Quiet Orbit reference's y-down coordinates to
/// macOS screen and panel coordinates. A verified housing is required; callers
/// retain the existing corner placement when initialization returns nil.
struct QuietOrbitLayout: Equatable {
    static let referenceCameraSize = CGSize(width: 144, height: 34)
    static let rendererCanvasSize = CGSize(width: 64, height: 78)
    /// The native vector renderer uses transparent padding above its head.
    static let rendererArtworkBounds = CGRect(x: 6, y: 20, width: 56, height: 45)
    static let minimumInteractionSize: CGFloat = 44
    static let pointerDwell: TimeInterval = 0.15
    /// Existing island stage dimensions leave room for signs and finite
    /// reactions. Transparent margins remain outside the actual input target.
    static let stageSize = CGSize(width: 232, height: 150)
    static let artworkClearance: CGFloat = 8

    let cameraIsland: CGRect
    let displayFrame: CGRect
    let usableFrame: CGRect

    init?(cameraIsland: CGRect, displayFrame: CGRect, visibleFrame: CGRect? = nil,
          safeAreaTop: CGFloat = 0) {
        guard Self.isFinite(cameraIsland), Self.isFinite(displayFrame),
              cameraIsland.size.width > 0, cameraIsland.size.height > 0,
              displayFrame.size.width > 0, displayFrame.size.height > 0,
              safeAreaTop.isFinite, safeAreaTop >= 0 else { return nil }
        let camera = cameraIsland.standardized
        let display = displayFrame.standardized
        guard !display.isEmpty, camera.width >= 24, camera.height >= 8,
              display.contains(camera),
              abs(camera.maxY - display.maxY) <= 1 else { return nil }
        self.cameraIsland = camera
        self.displayFrame = display
        let rawVisible = visibleFrame ?? display
        guard Self.isFinite(rawVisible), rawVisible.size.width > 0, rawVisible.size.height > 0 else { return nil }
        let visible = rawVisible.intersection(display)
        guard Self.isFinite(visible), !visible.isEmpty, !visible.isNull else { return nil }
        let safeBottom = display.maxY - min(safeAreaTop, display.height)
        let top = min(min(camera.minY, visible.maxY), safeBottom)
        guard top > visible.minY else { return nil }
        usableFrame = CGRect(x: visible.minX, y: visible.minY, width: visible.width,
                             height: top - visible.minY)
    }

    /// Every drawable pixel and input region lives below the whole menu-bar
    /// band, even when it is taller than the physical notch or auto-hidden.
    /// Hidden/entering poses may be outside this window; WindowServer clips
    /// them rather than drawing them beside the island over app shortcuts.
    var panelFrame: CGRect {
        let top = floor(usableFrame.maxY)
        let size = CGSize(width: min(Self.stageSize.width, usableFrame.width),
                          height: min(Self.stageSize.height, max(0, top - ceil(usableFrame.minY))))
        let x = floor(cameraIsland.midX - size.width / 2)
        return CGRect(x: min(max(x, usableFrame.minX), usableFrame.maxX - size.width),
                      y: top - size.height, width: size.width, height: size.height)
    }

    var menuBarFrame: CGRect {
        CGRect(x: displayFrame.minX, y: usableFrame.maxY, width: displayFrame.width,
               height: displayFrame.maxY - usableFrame.maxY)
    }

    var cameraFrameInPanel: CGRect { local(cameraIsland) }

    /// Physical artwork footprint, useful as the source for app expansion.
    func visibleRobotFrame(for perch: QuietOrbitPerch, hidden: Bool = false,
                           local: Bool = false) -> CGRect {
        let offset = hidden ? perch.referenceHiddenOffset : perch.referenceVisibleOffset
        // Exact reference fragment bounds after translate(128, -10) scale(.36).
        let referenceSize = CGSize(width: 47.88, height: 38.52)
        let xScale = cameraIsland.width / Self.referenceCameraSize.width
        let yScale = cameraIsland.height / Self.referenceCameraSize.height
        let artScale = min(xScale, yScale)
        let size = CGSize(width: referenceSize.width * artScale,
                          height: referenceSize.height * artScale)
        let targetHeight = max(size.height, Self.minimumInteractionSize)
        let center = CGPoint(x: cameraIsland.midX + offset.x * artScale,
                             y: hidden ? cameraIsland.minY + size.height / 2
                                : usableFrame.maxY - targetHeight / 2
                                    - (Self.artworkClearance + offset.y) * artScale)
        var frame = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                           width: size.width, height: size.height)
        if hidden {
            // Reference fingers can cross the housing edge by two units. Fully
            // tucked native poses must leave no clickable or visible sliver.
            frame.origin.x = min(max(frame.minX, cameraIsland.minX), cameraIsland.maxX - frame.width)
            frame.origin.y = max(frame.minY, cameraIsland.minY)
        }
        return local ? self.local(frame) : frame
    }

    /// The 64 × 78 native renderer canvas, positioned so its visible parts align
    /// with the physical footprint. AppKit's view coordinates are y-up while
    /// the character layer's design coordinates are explicitly y-down.
    func robotFrame(for perch: QuietOrbitPerch, hidden: Bool = false,
                    local: Bool = false) -> CGRect {
        rendererFrame(for: visibleRobotFrame(for: perch, hidden: hidden), mirrored: perch.isMirrored, local: local)
    }

    func rendererFrame(for physical: CGRect, mirrored: Bool, local: Bool) -> CGRect {
        let scale = physical.width / Self.rendererArtworkBounds.width
        let artworkMinimumX = mirrored
            ? Self.rendererCanvasSize.width - Self.rendererArtworkBounds.maxX
            : Self.rendererArtworkBounds.minX
        let frame = CGRect(x: physical.minX - artworkMinimumX * scale,
                           y: physical.maxY + Self.rendererArtworkBounds.minY * scale
                                - Self.rendererCanvasSize.height * scale,
                           width: Self.rendererCanvasSize.width * scale,
                           height: Self.rendererCanvasSize.height * scale)
        return local ? self.local(frame) : frame
    }

    /// A small robot is still easy to click or drop onto. Subtract the real
    /// camera and clip to the physical display, so neither transparent panel
    /// margins nor the housing itself can become invisible input blockers.
    func interactionRegions(for perch: QuietOrbitPerch,
                            minimumTargetSize: CGFloat = Self.minimumInteractionSize,
                            local: Bool = false) -> [CGRect] {
        interactionRegions(for: visibleRobotFrame(for: perch), minimumTargetSize: minimumTargetSize, local: local)
    }

    func interactionRegions(for physical: CGRect, minimumTargetSize: CGFloat = Self.minimumInteractionSize,
                            local: Bool) -> [CGRect] {
        let minimum = minimumTargetSize.isFinite ? max(0, minimumTargetSize) : Self.minimumInteractionSize
        let size = CGSize(width: max(physical.width, minimum), height: max(physical.height, minimum))
        let target = CGRect(x: physical.midX - size.width / 2, y: physical.midY - size.height / 2,
                            width: size.width, height: size.height).intersection(panelFrame)
        guard !target.isNull, !target.isEmpty else { return [] }
        return [local ? self.local(target) : target]
    }

    func containsInteraction(_ point: CGPoint, perch: QuietOrbitPerch,
                             local: Bool = false) -> Bool {
        let camera = local ? cameraFrameInPanel : cameraIsland
        guard !camera.contains(point) else { return false }
        return interactionRegions(for: perch, local: local).contains { $0.contains(point) }
    }

    /// Pointer thresholds are reference-normalized, not display pixels. Upper
    /// and lower approaches select reactions inside the same safe underside lane.
    func perch(at screenPoint: CGPoint) -> QuietOrbitPerch {
        guard screenPoint.x.isFinite, screenPoint.y.isFinite else { return .bottom }
        let x = (screenPoint.x - cameraIsland.midX) * Self.referenceCameraSize.width / cameraIsland.width
        let y = (cameraIsland.maxY - screenPoint.y) * Self.referenceCameraSize.height / cameraIsland.height
        if abs(x) < 35 { return .bottom }
        if y < 22 { return x < 0 ? .upperLeft : .upperRight }
        if y > 38 && abs(x) < 80 { return x < 0 ? .lowerLeft : .lowerRight }
        return x < 0 ? .left : .right
    }

    private func local(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: -panelFrame.minX, dy: -panelFrame.minY)
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
         rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
    }

}

/// Event-driven dwell; there is no idle patrol or periodic location sampling.
/// A newer candidate always replaces the pending destination. The owner can
/// cancel on capture, opening, display changes, pointer exit, or shutdown.
struct QuietOrbitPerchDwell: Equatable {
    private(set) var current: QuietOrbitPerch
    private(set) var pending: QuietOrbitPerch?
    private(set) var pendingSince: TimeInterval?

    init(current: QuietOrbitPerch = .bottom) { self.current = current }

    @discardableResult
    mutating func observe(_ candidate: QuietOrbitPerch, at time: TimeInterval) -> QuietOrbitPerch? {
        guard time.isFinite else { return nil }
        guard candidate != current else { cancel(); return nil }
        if candidate != pending || pendingSince.map({ time < $0 }) == true {
            pending = candidate
            pendingSince = time
            return nil
        }
        return commit(at: time)
    }

    @discardableResult
    mutating func commit(at time: TimeInterval) -> QuietOrbitPerch? {
        guard time.isFinite, let pending, let pendingSince,
              time >= pendingSince + QuietOrbitLayout.pointerDwell else { return nil }
        current = pending
        cancel()
        return current
    }

    mutating func cancel() {
        pending = nil
        pendingSince = nil
    }

    mutating func reset(to perch: QuietOrbitPerch = .bottom) {
        current = perch
        cancel()
    }
}

/// A measured, centered route beneath one camera. Approach still controls the
/// facing and hand reactions without moving onto either side of the menu bar.
struct QuietOrbitEdgeRoute {
    struct Pose {
        let perch: QuietOrbitPerch
        let artwork: CGRect
        let tuckedArtwork: CGRect
    }

    private struct Stop {
        let contact: CGPoint
        let distance: CGFloat
        let pose: Pose
    }
    private let stops: [Stop]

    init(layout: QuietOrbitLayout) {
        let camera = layout.cameraIsland
        var result: [Stop] = []
        for perch in QuietOrbitPerch.allCases {
            let artwork = layout.visibleRobotFrame(for: perch)
            let contact = CGPoint(x: min(camera.maxX, max(camera.minX, artwork.midX)),
                                  y: min(camera.maxY, max(camera.minY, artwork.midY)))
            // Pace the character by its visible path. A hand's short trip
            // around a corner can sweep the torso through a much longer arc.
            let distance = result.last.map { stop in
                stop.distance + hypot(artwork.midX - stop.pose.artwork.midX,
                                      artwork.midY - stop.pose.artwork.midY)
            } ?? 0
            result.append(Stop(contact: contact, distance: distance, pose: Pose(
                perch: perch, artwork: artwork, tuckedArtwork: layout.visibleRobotFrame(for: perch, hidden: true))))
        }
        stops = result
    }

    func distance(for perch: QuietOrbitPerch) -> CGFloat {
        stops.first(where: { $0.pose.perch == perch })!.distance
    }

    func nearestDistance(to point: CGPoint) -> CGFloat {
        var nearest = CGFloat.infinity
        var distance: CGFloat = 0
        for (start, end) in zip(stops, stops.dropFirst()) {
            let dx = end.contact.x - start.contact.x, dy = end.contact.y - start.contact.y
            let contactLengthSquared = dx * dx + dy * dy
            guard contactLengthSquared > 0 else { continue }
            let projection = ((point.x - start.contact.x) * dx + (point.y - start.contact.y) * dy) / contactLengthSquared
            let fraction = min(1, max(0, projection))
            let gap = hypot(point.x - start.contact.x - fraction * dx, point.y - start.contact.y - fraction * dy)
            if gap < nearest {
                nearest = gap
                distance = start.distance + fraction * (end.distance - start.distance)
            }
        }
        return distance
    }

    func pose(at distance: CGFloat) -> Pose {
        for (start, end) in zip(stops, stops.dropFirst()) where distance <= end.distance {
            if distance <= start.distance { return start.pose }
            if distance == end.distance { return end.pose }
            let fraction = min(1, max(0, (distance - start.distance) / max(0.001, end.distance - start.distance)))
            func interpolate(_ a: CGRect, _ b: CGRect) -> CGRect {
                a.offsetBy(dx: (b.minX - a.minX) * fraction, dy: (b.minY - a.minY) * fraction)
            }
            return Pose(perch: fraction < 0.5 ? start.pose.perch : end.pose.perch,
                        artwork: interpolate(start.pose.artwork, end.pose.artwork),
                        tuckedArtwork: interpolate(start.pose.tuckedArtwork, end.pose.tuckedArtwork))
        }
        return stops[stops.count - 1].pose
    }
}
