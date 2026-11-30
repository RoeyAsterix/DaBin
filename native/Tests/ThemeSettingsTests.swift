import AppKit
import SwiftUI

@main
struct ThemeSettingsTests {
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "DaBinThemeSettingsTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func luminance(_ color: NSColor) -> Double {
        let rgb = color.usingColorSpace(.sRGB)!
        func linear(_ value: CGFloat) -> Double {
            let value = Double(value)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return linear(rgb.redComponent) * 0.2126 + linear(rgb.greenComponent) * 0.7152 + linear(rgb.blueComponent) * 0.0722
    }

    private static func contrast(_ first: NSColor, _ second: NSColor) -> Double {
        let values = [luminance(first), luminance(second)]
        return (values.max()! + 0.05) / (values.min()! + 0.05)
    }

    private static func composite(_ foreground: NSColor, over background: NSColor, opacity: Double) -> NSColor {
        let foreground = foreground.usingColorSpace(.sRGB)!
        let background = background.usingColorSpace(.sRGB)!
        func blend(_ first: CGFloat, _ second: CGFloat) -> CGFloat {
            first * CGFloat(opacity) + second * CGFloat(1 - opacity)
        }
        return NSColor(srgbRed: blend(foreground.redComponent, background.redComponent),
                       green: blend(foreground.greenComponent, background.greenComponent),
                       blue: blend(foreground.blueComponent, background.blueComponent), alpha: 1)
    }

    private static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB)!
        return String(format: "%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }

    private static func resolved(_ color: NSColor, dark: Bool) -> NSColor {
        var result: NSColor!
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB)!
        }
        return result
    }

    @MainActor private static func checkCommandTextInsets() throws {
        let insets = DaBinBubbleShape.contentInsets(for: .command)
        // A wrapped project name grows vertically. Check the interior edge of
        // the painted rim across both the first and the last line of text.
        for size in [CGSize(width: 60, height: 28), CGSize(width: 138, height: 32),
                     CGSize(width: 130, height: 60), CGSize(width: 198, height: 340)] {
            for pressure: CGFloat in [0, 0.34, 1] {
                let rect = CGRect(origin: .zero, size: size)
                let interior = DaBinBubbleShape(role: .command, pressure: pressure).inset(by: 2.2).path(in: rect)
                for x in stride(from: insets.leading, through: size.width - insets.trailing, by: 1) {
                    for y in [insets.top, size.height - insets.bottom] {
                        try expect(interior.contains(CGPoint(x: x, y: y)), "Command text crosses the rim at \(x), \(y) in \(size)")
                    }
                }
            }
        }
    }

    @MainActor static func main() throws {
        try checkCommandTextInsets()
        let suiteName = "DaBin.ThemeSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = ThemeSettings(defaults: defaults, systemDarkMode: false)
        #if DABIN_BUBBLE_QA
        try expect(settings.offersBubbleStyle && settings.workspaceStyle == .bubble,
                   "A default board in the Bubble QA run really starts in Bubble")
        try expect(EnvironmentValues().daBinWorkspaceStyle == .bubble,
                   "Standalone UI fixtures use the same Bubble environment as the board")
        #endif
        try expect(settings.boardOpacity == ThemeSettings.defaultBoardOpacity,
                   "A new profile starts with a solid, readable board background")
        try expect(!settings.darkModeEnabled, "A new profile follows the supplied light system appearance")
        try expect(settings.selectedHex == "6D5387", "A new profile starts with the original purple")
        try expect(defaults.persistentDomain(forName: suiteName) == nil,
                   "Reading an unset preference does not create any persisted settings")

        try expect(settings.textSize == .standard && EnvironmentValues().daBinTextSize == .standard,
                   "An existing profile and an unconfigured view keep the standard font size")
        for size in DaBinTextSize.allCases {
            settings.setTextSize(size)
            let relaunched = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: true)
            try expect(relaunched.textSize == size, "Text size survives relaunch in either theme")
            let zoom = WorkspaceZoomLayout(factor: 2, textSize: size)
            let standard = WorkspaceZoomLayout(factor: 2)
            try expect(zoom.fontSize(14) == size.points(standard.fontSize(14))
                       && zoom.lineSpacing(3) == size.points(standard.lineSpacing(3))
                       && zoom.fontSize(14, maximum: 15) == size.points(15),
                       "The preference scales text and line spacing after workspace zoom caps")
            try expect(zoom.factor == standard.factor && zoom.columns(for: 1050) == standard.columns(for: 1050)
                       && zoom.value(120) == standard.value(120) && zoom.hitTarget(32) == standard.hitTarget(32),
                       "The same workspace geometry and hit targets apply to every text size")
        }
        for invalid in ["future value" as Any, 101] {
            defaults.set(invalid, forKey: ThemeSettings.textSizeKey)
            try expect(ThemeSettings(defaults: defaults, systemDarkMode: false).textSize == .standard,
                       "A malformed or unknown size falls back to standard")
        }
        settings.setTextSize(.standard)
        try expect(defaults.integer(forKey: ThemeSettings.textSizeKey) == 100,
                   "Choosing 100 percent restores and persists the standard size")

        let local = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        try expect(local.workspaceStyle == .orbit, "The redesigned workspace is the default")
        local.setWorkspaceStyle(.bubble)
        try expect(local.workspaceStyle == .bubble, "The local theme changes live")
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true).workspaceStyle == .bubble,
                   "Bubble is restored by the next local launch")
        let standard = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
        standard.setWorkspaceStyle(.bubble)
        try expect(standard.workspaceStyle == .orbit && defaults.string(forKey: ThemeSettings.workspaceStyleKey) == "bubble",
                   "An ordinary build ignores and preserves the local preview preference")
        local.setWorkspaceStyle(.classic)
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true).workspaceStyle == .classic,
                   "Returning to Classic is also persisted")
        defaults.set("unknown", forKey: ThemeSettings.workspaceStyleKey)
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true).workspaceStyle == .orbit,
                   "An unknown style falls back to Orbit")

        defaults.removeObject(forKey: ThemeSettings.workspaceStyleKey)
        for (legacy, expected) in [("classic", WorkspaceStyle.classic), ("bubble", .orbit)] {
            defaults.set(legacy, forKey: ThemeSettings.legacyWorkspaceStyleKey)
            let migrated = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
            try expect(migrated.workspaceStyle == expected && migrated.availableWorkspaceStyles == [.orbit, .classic],
                       "Legacy preferences resolve predictably in the Store build")
            migrated.setWorkspaceStyle(expected == .classic ? .orbit : .classic)
            let restored = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
            try expect(restored.workspaceStyle == migrated.workspaceStyle, "The newer choice wins across launches")
            defaults.removeObject(forKey: ThemeSettings.workspaceStyleKey)
        }
        defaults.removeObject(forKey: ThemeSettings.legacyWorkspaceStyleKey)

        try expect(settings.showTooltips,
                   "Tooltips start enabled without requiring a stored preference")
        settings.setShowTooltips(false)
        try expect(!settings.showTooltips && !defaults.bool(forKey: ThemeSettings.showTooltipsKey),
                   "Turning tooltips off updates the live and stored preference")
        try expect(!ThemeSettings(defaults: defaults, systemDarkMode: false).showTooltips,
                   "A disabled tooltip preference survives relaunch")
        settings.setShowTooltips(true)
        try expect(settings.showTooltips && ThemeSettings(defaults: defaults, systemDarkMode: false).showTooltips,
                   "Tooltips can be enabled again without changing the theme")
        defaults.set("invalid preference", forKey: ThemeSettings.showTooltipsKey)
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false).showTooltips,
                   "Malformed tooltip data falls back to enabled")
        settings.setShowTooltips(true)

        settings.setBoardOpacity(0.55)
        try expect(settings.boardOpacity == 0.55 && defaults.double(forKey: ThemeSettings.boardOpacityKey) == 0.55,
                   "Transparency control updates the live board and stored opacity")
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: true).boardOpacity == 0.55,
                   "Background opacity survives settings reinitialization")
        settings.setBoardOpacity(0.1)
        try expect(settings.boardOpacity == ThemeSettings.minimumBoardOpacity,
                   "Background opacity stays within the supported preference range")
        settings.setBoardOpacity(2)
        try expect(settings.boardOpacity == ThemeSettings.maximumBoardOpacity,
                   "Background opacity stays at or below fully opaque")
        settings.setBoardOpacity(.nan)
        try expect(settings.boardOpacity == ThemeSettings.maximumBoardOpacity,
                   "A non-finite opacity cannot corrupt the appearance preference")
        defaults.set("invalid opacity", forKey: ThemeSettings.boardOpacityKey)
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false).boardOpacity == ThemeSettings.defaultBoardOpacity,
                   "Malformed stored opacity falls back without affecting the archive")
        settings.setBoardOpacity(ThemeSettings.defaultBoardOpacity)
        try expect(ThemeSettings.effectiveBoardOpacity(preferred: 0.35, reduceTransparency: true) == 1,
                   "Reduce Transparency forces a solid board surface")
        try expect(ThemeSettings.effectiveBoardOpacity(preferred: 0.55, reduceTransparency: false) == 0.55,
                   "The stored opacity remains effective when Reduce Transparency is off")

        settings.setDarkMode(true)
        try expect(settings.darkModeEnabled && defaults.bool(forKey: ThemeSettings.darkModeKey),
                   "Dark mode toggle updates the live and stored appearance")
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false).darkModeEnabled,
                   "Dark mode survives settings reinitialization")
        settings.setDarkMode(false)
        try expect(!settings.darkModeEnabled && !ThemeSettings(defaults: defaults, systemDarkMode: true).darkModeEnabled,
                   "Turning dark mode off explicitly selects light mode")
        defaults.set("unrelated-value", forKey: "unrelated")
        for preset in ThemePreset.allCases {
            settings.select(preset)
            try expect(settings.selectedHex == preset.hex && defaults.string(forKey: ThemeSettings.defaultsKey) == preset.hex,
                       "\(preset.name) updates both live and stored choice")
            try expect(ThemeSettings(defaults: defaults).selectedHex == preset.hex,
                       "\(preset.name) survives settings reinitialization")
        }
        try expect(defaults.string(forKey: "unrelated") == "unrelated-value", "Choosing a theme preserves unrelated settings")
        try expect(settings.setHex(" #a1b2c3\n") && settings.selectedHex == "A1B2C3", "Custom hex normalizes surrounding whitespace, hash, and case")
        for invalid in ["", "#", "abc", "1234567", "11223344", "#GGHHII", "#12 456", "#１２３４５６"] {
            try expect(!settings.setHex(invalid) && settings.selectedHex == "A1B2C3",
                       "Malformed custom color does not replace the existing selection: \(invalid)")
        }
        try expect(defaults.string(forKey: ThemeSettings.defaultsKey) == "A1B2C3", "Rejected custom colors leave persisted selection unchanged")

        for invalid: Any in ["not a color", 42, ["hex": "123456"], true] {
            defaults.set(invalid, forKey: ThemeSettings.defaultsKey)
            let before = defaults.persistentDomain(forName: suiteName)! as NSDictionary
            try expect(ThemeSettings(defaults: defaults).selectedHex == ThemeSettings.defaultHex, "Malformed saved color falls back to purple")
            try expect(before.isEqual(to: defaults.persistentDomain(forName: suiteName)!), "Reading malformed saved color never rewrites preferences")
        }
        defaults.set("#abcdef", forKey: ThemeSettings.defaultsKey)
        try expect(ThemeSettings(defaults: defaults).selectedHex == "ABCDEF", "A valid previously saved custom color is normalized on load")
        settings.setColor(Color(red: 0.2, green: 0.4, blue: 0.6))
        try expect(settings.selectedHex == "336699", "SwiftUI color picker value is stored as sRGB")
        settings.setColor(NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.3))
        try expect(settings.selectedHex == "336699" && NSColor(settings.selection).alphaComponent == 1,
                   "Custom selection stays opaque even if a source supplies alpha")
        settings.setColor(NSColor(deviceWhite: 0.5, alpha: 1))
        try expect(ThemeSettings.normalizedHex(settings.selectedHex) != nil, "Grayscale color spaces can be stored")
        try expect(Set(defaults.persistentDomain(forName: suiteName)!.keys)
                   == [ThemeSettings.defaultsKey, ThemeSettings.boardOpacityKey, ThemeSettings.darkModeKey,
                       ThemeSettings.showTooltipsKey, ThemeSettings.textSizeKey, "unrelated"],
                   "Appearance changes store only their dedicated preferences")

        try expect(hex(ThemeSettings.resolvedAccentColor(for: ThemeSettings.defaultHex, dark: false)) == "6D5387", "Light default accent matches the original app")
        try expect(hex(ThemeSettings.resolvedAccentColor(for: ThemeSettings.defaultHex, dark: true)) == "B9A4CF",
                   "Dark default accent preserves its purple hue with readable selected-state contrast")
        let choices = ThemePreset.allCases.map(\.hex) + ["000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "888888", "F0F0FA"]
        for choice in choices {
            let adaptive = ThemeSettings.accentNSColor(for: choice)
            for dark in [false, true] {
                let color = ThemeSettings.resolvedAccentColor(for: choice, dark: dark)
                let surfaces = dark ? ["1D1C21", "252328", "2D2A30"] : ["FDFCFE", "FFFFFF", "F3F1F5"]
                for surface in surfaces {
                    let background = NSColor(ThemeSettings.color(for: surface))
                    try expect(contrast(color, background) >= 4.5 - 0.000001,
                               "\(choice) remains readable against \(surface)")
                    for opacity in [0.10, 0.13, 0.14, 0.16] {
                        let selectedBackground = composite(color, over: background, opacity: opacity)
                        try expect(contrast(color, selectedBackground) >= 4.5,
                                   "\(choice) text remains readable on the \(opacity) selected/focused fill over \(surface)")
                    }
                    // Pressed icon controls use a stronger fill and fade as a
                    // complete group. They still need recognizable symbols.
                    let pressedFill = composite(color, over: background, opacity: 0.20)
                    let pressedForeground = composite(color, over: background, opacity: 0.90)
                    let fadedPressedFill = composite(pressedFill, over: background, opacity: 0.90)
                    try expect(contrast(pressedForeground, fadedPressedFill) >= 3,
                               "\(choice) pressed icons remain recognizable over \(surface)")
                }
                try expect(hex(resolved(adaptive, dark: dark)) == hex(color),
                           "\(choice) dynamic accent resolves correctly in \(dark ? "dark" : "light") appearance")
            }
        }
        try expect(hex(resolved(ThemeSettings.accentNSColor(for: "invalid"), dark: true)) == "B9A4CF",
                   "Invalid helper input also resolves to the safe default")

        for dark in [false, true] {
            let colors: [(String, Color)] = [("primary", Palette.foreground), ("secondary", Palette.muted),
                                            ("task", Palette.task), ("completed", Palette.completed)]
            let surfaces: [(String, Color)] = [("board", Palette.background), ("card", Palette.surface), ("soft", Palette.soft)]
            for (name, color) in colors {
                for (surfaceName, surface) in surfaces {
                    try expect(contrast(resolved(NSColor(color), dark: dark), resolved(NSColor(surface), dark: dark)) >= 4.5,
                               "\(name) text is readable on the solid \(surfaceName) in \(dark ? "dark" : "light") appearance")
                }
            }
        }

        let robotSuiteName = "DaBin.RobotPlacementSettingsTests.\(UUID().uuidString)"
        let robotDefaults = UserDefaults(suiteName: robotSuiteName)!
        defer { robotDefaults.removePersistentDomain(forName: robotSuiteName) }
        let robotSettings = RobotPlacementSettings(defaults: robotDefaults)
        try expect(robotSettings.home == .corners && robotDefaults.persistentDomain(forName: robotSuiteName) == nil,
                   "A new profile uses corners without writing a preference")
        robotSettings.setHome(.cameraIsland)
        try expect(robotSettings.home == .cameraIsland
                   && robotDefaults.string(forKey: RobotPlacementSettings.defaultsKey) == RobotHome.cameraIsland.rawValue,
                   "Camera-island home updates the live and stored preference")
        try expect(RobotPlacementSettings(defaults: robotDefaults).home == .cameraIsland,
                   "Robot home survives settings reinitialization")
        robotDefaults.set("future-invalid-value", forKey: RobotPlacementSettings.defaultsKey)
        let malformedSnapshot = robotDefaults.persistentDomain(forName: robotSuiteName)! as NSDictionary
        try expect(RobotPlacementSettings(defaults: robotDefaults).home == .corners,
                   "An unknown robot home falls back safely to corners")
        try expect(malformedSnapshot.isEqual(to: robotDefaults.persistentDomain(forName: robotSuiteName)!),
                   "Reading an unknown robot home never rewrites preferences")
        let isolatedRobotSettings = RobotPlacementSettings(defaults: nil)
        isolatedRobotSettings.setHome(.cameraIsland)
        try expect(isolatedRobotSettings.home == .cameraIsland,
                   "An isolated robot preference supports previews without persistent defaults")
        print("PASS: \(checks) theme settings checks")
    }
}
