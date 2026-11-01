import AppKit
import Combine

/// Controls only where the small robot waits. Capture data and the movable
/// Daily window position are deliberately outside this preference.
@MainActor
final class RobotPlacementSettings: ObservableObject {
    nonisolated static let defaultsKey = "DaBin.robotHome.v1"
    nonisolated static let externalCornerDefaultsKey = "DaBin.externalRobotCorner.v1"

    @Published private(set) var home: RobotHome
    @Published private(set) var externalCorner: ScreenCorner
    private let defaults: UserDefaults?

    /// Passing nil creates an isolated, non-persisting default for tests and
    /// previews. The production composition root supplies its shared defaults.
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        home = defaults?.string(forKey: Self.defaultsKey).flatMap(RobotHome.init(rawValue:)) ?? .corners
        externalCorner = defaults?.string(forKey: Self.externalCornerDefaultsKey)
            .flatMap(ScreenCorner.init(rawValue:)) ?? .topRight
    }

    func setHome(_ value: RobotHome) {
        if home != value { home = value }
        defaults?.set(value.rawValue, forKey: Self.defaultsKey)
    }

    func setExternalCorner(_ value: ScreenCorner) {
        if externalCorner != value { externalCorner = value }
        defaults?.set(value.rawValue, forKey: Self.externalCornerDefaultsKey)
    }

    var policy: RobotPlacementPolicy { RobotPlacementPolicy(home: home, externalCorner: externalCorner) }

    func targets(on screen: NSScreen) -> [RobotRevealTarget] {
        policy.targets(hasCameraIsland: CornerGeometry.cameraIslandRect(on: screen) != nil,
                       isBuiltIn: Self.isBuiltIn(screen))
    }

    func target(on screen: NSScreen, preferred: RobotRevealTarget? = nil) -> RobotRevealTarget {
        policy.target(hasCameraIsland: CornerGeometry.cameraIslandRect(on: screen) != nil,
                      isBuiltIn: Self.isBuiltIn(screen), preferred: preferred)
    }

    func target(on screen: AutoCaptureRobotScreen, preferred: RobotRevealTarget? = nil) -> RobotRevealTarget {
        policy.target(hasCameraIsland: AutoCaptureRobotGeometry.cameraIsland(on: screen) != nil,
                      isBuiltIn: screen.isBuiltIn, preferred: preferred)
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return false
        }
        return CGDisplayIsBuiltin(number.uint32Value) != 0
    }
}
