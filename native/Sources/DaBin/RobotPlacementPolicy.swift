import Foundation

enum ScreenCorner: String, CaseIterable, Identifiable, Sendable {
    case bottomLeft, bottomRight, topLeft, topRight
    var id: String { rawValue }
    var isRight: Bool { self == .bottomRight || self == .topRight }
    var isTop: Bool { self == .topLeft || self == .topRight }
    var title: String {
        switch self {
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        }
    }
}

enum RobotRevealTarget: Equatable, Sendable {
    case corner(ScreenCorner)
    case cameraIsland
}

enum RobotHome: String, CaseIterable, Identifiable, Sendable {
    // Keep existing stored values so an upgrade preserves the user's choice.
    case corners
    case cameraIsland
    case both

    var id: String { rawValue }
    var title: String {
        switch self {
        case .corners: return "Corners"
        case .cameraIsland: return "Camera island"
        case .both: return "Both"
        }
    }
}

/// Shared by hover, keyboard access, recording, save feedback and reminders.
/// Screen facts are values so a display change cannot silently select a home
/// forbidden by the current preference. Both enables either approach location;
/// it does not create another independent copy of the robot.
struct RobotPlacementPolicy: Equatable {
    let home: RobotHome
    let externalCorner: ScreenCorner

    func targets(hasCameraIsland: Bool, isBuiltIn: Bool) -> [RobotRevealTarget] {
        guard isBuiltIn else { return [.corner(externalCorner)] }
        switch home {
        case .corners:
            return ScreenCorner.allCases.map(RobotRevealTarget.corner)
        case .cameraIsland:
            return [hasCameraIsland ? .cameraIsland : .corner(externalCorner)]
        case .both:
            return (hasCameraIsland ? [.cameraIsland] : [])
                + ScreenCorner.allCases.map(RobotRevealTarget.corner)
        }
    }

    func target(hasCameraIsland: Bool, isBuiltIn: Bool,
                preferred: RobotRevealTarget? = nil) -> RobotRevealTarget {
        let allowed = targets(hasCameraIsland: hasCameraIsland, isBuiltIn: isBuiltIn)
        if let preferred, allowed.contains(preferred) { return preferred }
        if allowed.contains(.cameraIsland) { return .cameraIsland }
        if allowed.contains(.corner(.topRight)) { return .corner(.topRight) }
        return .corner(externalCorner)
    }
}
