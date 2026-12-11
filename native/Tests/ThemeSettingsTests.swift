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

    @MainActor private static func expectThemeFailure(_ expected: ThemeSnapshotError,
                                                     _ operation: () throws -> Void) throws {
        var caught: ThemeSnapshotError?
        do { try operation() } catch { caught = error as? ThemeSnapshotError }
        try expect(caught == expected, "Expected saved-theme failure \(expected), got \(String(describing: caught))")
    }

    @MainActor private static func checkThemeSnapshots() throws {
        let suiteName = "DaBin.ThemeSnapshotsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fresh = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
        try expect(fresh.workspaceStyle == .devin && fresh.availableWorkspaceStyles == [.devin, .orbit, .classic],
                   "DAVin is the default and appears first in both catalogs without enabling Bubble")
        try expect(WorkspaceStyle.devin.title == "DAVin" && WorkspaceStyle.devin.usesOrbitBehavior
                   && WorkspaceStyle.orbit.usesOrbitBehavior && !WorkspaceStyle.classic.usesOrbitBehavior
                   && !WorkspaceStyle.bubble.usesOrbitBehavior,
                   "DAVin names its theme while sharing only Orbit's workspace behavior")
        let initialDev = fresh.appearanceSnapshot(for: .devin)
        try expect(initialDev.hex == "3FB950" && initialDev.darkModeEnabled
                   && initialDev.textSize == .standard && initialDev.boardOpacity == 1,
                   "The first DAVin preview uses developer green and dark mode")
        try expect(defaults.persistentDomain(forName: suiteName) == nil,
                   "Reading built-in previews neither applies them nor writes preferences")
        let existingApplication = NSApp
        defaults.set(true, forKey: ThemeSettings.darkModeKey)
        let withoutSystemOverride = ThemeSettings(defaults: defaults, offersBubbleStyle: false)
        try expect(withoutSystemOverride.darkModeEnabled && NSApp === existingApplication,
                   "Loading an explicit mode without a supplied system override neither traps without NSApp nor creates an application")
        defaults.removePersistentDomain(forName: suiteName)
        fresh.setDarkMode(false)
        let inherited = try fresh.saveCurrentTheme(named: "First light")
        let inheritedRelaunch = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: false)
        try expect(inheritedRelaunch.activeSavedThemeID == inherited.id && !inheritedRelaunch.darkModeEnabled
                   && inheritedRelaunch.appearanceSnapshot(for: .devin) == inherited.appearance,
                   "Saving an inherited light theme preserves it even after macOS changes to dark")

        defaults.removePersistentDomain(forName: suiteName)
        defaults.set("classic", forKey: ThemeSettings.workspaceStyleKey)
        defaults.set("A1B2C3", forKey: ThemeSettings.defaultsKey)
        defaults.set(false, forKey: ThemeSettings.darkModeKey)
        defaults.set(0.6, forKey: ThemeSettings.boardOpacityKey)
        defaults.set(120, forKey: ThemeSettings.textSizeKey)
        defaults.set(false, forKey: ThemeSettings.showTooltipsKey)
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: true)
        let classic = theme.appearanceSnapshot(for: .classic)
        theme.setWorkspaceStyle(.devin)
        try expect(theme.appearanceSnapshot(for: .devin) == initialDev && !theme.showTooltips,
                   "Entering DAVin does not inherit the legacy light profile or change global tooltips")
        theme.setDarkMode(false)
        theme.setHex("2468AC")
        theme.setBoardOpacity(0.75)
        theme.setTextSize(.extraLarge)
        let customizedDev = theme.appearanceSnapshot(for: .devin)
        theme.setWorkspaceStyle(.classic)
        try expect(theme.appearanceSnapshot(for: .classic) == classic,
                   "Returning to Classic restores every pre-existing appearance choice")
        theme.setWorkspaceStyle(.orbit)
        try expect(theme.selectedHex == classic.hex && theme.darkModeEnabled == classic.darkModeEnabled
                   && theme.boardOpacity == classic.boardOpacity && theme.textSize == classic.textSize,
                   "A first Orbit visit uses the preserved legacy baseline, not the last DAVin profile")
        theme.setHex("965C30")
        let orbit = theme.appearanceSnapshot(for: .orbit)
        theme.setWorkspaceStyle(.devin)
        try expect(theme.appearanceSnapshot(for: .devin) == customizedDev,
                   "Switching back restores DAVin's explicit light override and custom appearance")
        let relaunched = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: true)
        try expect(relaunched.appearanceSnapshot(for: .devin) == customizedDev
                   && relaunched.appearanceSnapshot(for: .classic) == classic
                   && relaunched.appearanceSnapshot(for: .orbit) == orbit,
                   "All three style-specific profiles survive relaunch independently")

        let saved = try relaunched.saveCurrentTheme(named: "  Cafe\u{301} green  ")
        try expect(saved.name == "Café green" && saved.appearance == customizedDev
                   && relaunched.activeSavedThemeID == saved.id,
                   "Named themes trim and normalize a real independent appearance snapshot")
        relaunched.setHex("123456")
        relaunched.setDarkMode(true)
        try expect(relaunched.activeSavedThemeID == nil && relaunched.savedThemes.first == saved,
                   "Editing an appearance clears its active name without modifying the saved copy")
        let second = try relaunched.saveCurrentTheme(named: "Night green")
        try expect(second.id != saved.id && second.appearance != saved.appearance,
                   "A second named theme has its own stable identity and independent appearance")
        try relaunched.selectSavedTheme(id: saved.id)
        try expect(relaunched.appearanceSnapshot(for: .devin) == saved.appearance
                   && relaunched.activeSavedThemeID == saved.id && !relaunched.showTooltips,
                   "Selecting a saved theme restores exactly its appearance, excluding global help preferences")
        let restored = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: true)
        try expect(restored.savedThemes == [saved, second] && restored.activeSavedThemeID == saved.id,
                   "Snapshots, order, IDs and active selection survive relaunch")
        restored.setWorkspaceStyle(.devin)
        try expect(restored.activeSavedThemeID == nil && restored.appearanceSnapshot(for: .devin) == saved.appearance,
                   "Choosing the same built-in style clears a saved-theme selection without changing its appearance")
        let beforeInvalid = defaults.persistentDomain(forName: suiteName)! as NSDictionary
        try expectThemeFailure(.duplicateName) { _ = try restored.saveCurrentTheme(named: "CAFÉ GREEN") }
        for name in ["", "   ", "\nline", "two\nlines", "tab\there", "\u{202E}name", "\u{200B}", String(repeating: "a", count: 61)] {
            try expectThemeFailure(.invalidName) { _ = try restored.saveCurrentTheme(named: name) }
        }
        try expectThemeFailure(.missingTheme) { try restored.selectSavedTheme(id: UUID()) }
        try expectThemeFailure(.missingTheme) { try restored.removeSavedTheme(id: UUID()) }
        try expect(beforeInvalid.isEqual(to: defaults.persistentDomain(forName: suiteName)!),
                   "Rejected names and missing identities leave all stored preferences unchanged")
        try restored.selectSavedTheme(id: saved.id)
        let applied = restored.appearanceSnapshot(for: .devin)
        try restored.removeSavedTheme(id: second.id)
        try expect(restored.savedThemes == [saved] && restored.activeSavedThemeID == saved.id
                   && restored.appearanceSnapshot(for: .devin) == applied,
                   "Removing another saved theme preserves both the active snapshot and current appearance")
        try restored.removeSavedTheme(id: saved.id)
        try expect(restored.savedThemes.isEmpty && restored.activeSavedThemeID == nil
                   && restored.appearanceSnapshot(for: .devin) == applied,
                   "Removing the active snapshot leaves its applied appearance intact")
        let afterRemoval = ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: true)
        try expect(afterRemoval.savedThemes.isEmpty && afterRemoval.activeSavedThemeID == nil
                   && afterRemoval.appearanceSnapshot(for: .devin) == applied
                   && afterRemoval.availableWorkspaceStyles == [.devin, .orbit, .classic, .bubble],
                   "Removal persists without removing built-ins or resetting style preferences")

        // More than 100 independent snapshots remains a valid collection, not
        // an artificial lock-out that makes later saving or removal impossible.
        let many = (0..<101).map { SavedThemeSnapshot(id: UUID(), name: "Theme \($0)", appearance: applied) }
        defaults.set(try JSONEncoder().encode(many), forKey: ThemeSettings.savedThemesKey)
        let manyLoaded = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        let extra = try manyLoaded.saveCurrentTheme(named: "One more")
        try expect(manyLoaded.savedThemes.count == 102 && manyLoaded.savedThemes.last?.id == extra.id,
                   "A valid large collection can still be read and extended")
        try manyLoaded.removeSavedTheme(id: many[50].id)
        try expect(manyLoaded.savedThemes.count == 101 && !manyLoaded.savedThemes.contains(where: { $0.id == many[50].id }),
                   "Removal works by identity in a large saved collection")

        defaults.removeObject(forKey: ThemeSettings.savedThemesKey)
        manyLoaded.setWorkspaceStyle(.bubble)
        let bubble = try manyLoaded.saveCurrentTheme(named: "Local Bubble")
        let store = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
        let gatedBefore = defaults.persistentDomain(forName: suiteName)! as NSDictionary
        try expect(store.savedThemes == [bubble] && store.workspaceStyle == .devin,
                   "Store builds retain local-only snapshots but fall back to an available workspace")
        try expectThemeFailure(.unsupportedStyle) { try store.selectSavedTheme(id: bubble.id) }
        try expect(gatedBefore.isEqual(to: defaults.persistentDomain(forName: suiteName)!),
                   "Selecting an unavailable style never mutates its stored snapshot or preferences")

        let malformed = [Data("not JSON".utf8),
            Data("[{\"id\":\"\(UUID().uuidString)\",\"name\":\"Future\",\"appearance\":{\"style\":\"future\",\"hex\":\"123456\",\"darkModeEnabled\":false,\"boardOpacity\":1,\"textSize\":100}}]".utf8),
            try JSONEncoder().encode([bubble, bubble])]
        for data in malformed {
            defaults.set(data, forKey: ThemeSettings.savedThemesKey)
            let protected = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
            try expect(protected.savedThemes.isEmpty && defaults.data(forKey: ThemeSettings.savedThemesKey) == data,
                       "Unreadable, unknown-style and duplicate-ID collections remain byte-for-byte preserved")
            try expectThemeFailure(.unavailableStorage) { _ = try protected.saveCurrentTheme(named: "Replacement") }
            try expectThemeFailure(.unavailableStorage) { try protected.selectSavedTheme(id: bubble.id) }
            try expectThemeFailure(.unavailableStorage) { try protected.removeSavedTheme(id: bubble.id) }
            try expect(defaults.data(forKey: ThemeSettings.savedThemesKey) == data,
                       "Save, select and removal cannot overwrite a malformed or future collection")
        }
    }

    @MainActor private static func checkWorkspacePalette() throws {
        func resolvedHex(_ color: Color, style: WorkspaceStyle, dark: Bool) -> String {
            var environment = EnvironmentValues()
            environment.daBinWorkspaceStyle = style
            environment.colorScheme = dark ? .dark : .light
            let value = color.resolve(in: environment)
            return String(format: "%02X%02X%02X", Int((value.red * 255).rounded()),
                          Int((value.green * 255).rounded()), Int((value.blue * 255).rounded()))
        }
        try expect(resolvedHex(Palette.background, style: .devin, dark: true) == "0D1117"
                   && resolvedHex(Palette.surface, style: .devin, dark: true) == "151B23",
                   "DAVin resolves its developer-dark board and card surfaces in its own environment")
        try expect(resolvedHex(Palette.background, style: .devin, dark: false) == "FFFFFF"
                   && resolvedHex(Palette.surface, style: .devin, dark: false) == "FFFFFF",
                   "DAVin's explicit light appearance resolves to white surfaces")
        try expect(resolvedHex(Palette.devLink, style: .devin, dark: true) == "58A6FF"
                   && resolvedHex(Palette.devLink, style: .devin, dark: false) == "0969DA",
                   "DAVin links resolve their intended blue in each appearance")
        try expect(resolvedHex(Palette.surface, style: .orbit, dark: true) == "252328"
                   && resolvedHex(Palette.background, style: .orbit, dark: true) == "1D1C21"
                   && resolvedHex(Palette.surface, style: .classic, dark: false) == "FFFFFF",
                   "Theme-specific palettes do not change Orbit or Classic surfaces")
    }

    @MainActor static func main() throws {
        try checkCommandTextInsets()
        try checkThemeSnapshots()
        try checkWorkspacePalette()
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
        #if DABIN_BUBBLE_QA
        try expect(!settings.darkModeEnabled && settings.selectedHex == "6D5387", "The explicit Bubble fixture keeps its legacy appearance")
        #else
        try expect(settings.workspaceStyle == .devin && EnvironmentValues().daBinWorkspaceStyle == .devin
                   && settings.darkModeEnabled && settings.selectedHex == ThemeSettings.devInDefaultHex,
                   "A fresh workspace uses the dark green DAVin appearance even when macOS is light")
        #endif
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
        try expect(local.workspaceStyle == .devin, "DAVin is the default workspace")
        local.setWorkspaceStyle(.bubble)
        try expect(local.workspaceStyle == .bubble, "The local theme changes live")
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true).workspaceStyle == .bubble,
                   "Bubble is restored by the next local launch")
        let standard = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
        standard.setWorkspaceStyle(.bubble)
        try expect(standard.workspaceStyle == .devin && defaults.string(forKey: ThemeSettings.workspaceStyleKey) == "bubble",
                   "An ordinary build ignores and preserves the local preview preference")
        local.setWorkspaceStyle(.classic)
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true).workspaceStyle == .classic,
                   "Returning to Classic is also persisted")
        defaults.set("unknown", forKey: ThemeSettings.workspaceStyleKey)
        try expect(ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true).workspaceStyle == .devin,
                   "An unknown style falls back to DAVin")

        defaults.removeObject(forKey: ThemeSettings.workspaceStyleKey)
        for (legacy, expected) in [("classic", WorkspaceStyle.classic), ("orbit", .orbit), ("bubble", .devin)] {
            defaults.set(legacy, forKey: ThemeSettings.legacyWorkspaceStyleKey)
            let migrated = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
            try expect(migrated.workspaceStyle == expected && migrated.availableWorkspaceStyles == [.devin, .orbit, .classic],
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
            try expect(ThemeSettings(defaults: defaults).selectedHex == (settings.workspaceStyle == .devin ? ThemeSettings.devInDefaultHex : ThemeSettings.defaultHex), "Malformed saved color falls back to the selected theme’s built-in accent")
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
                       ThemeSettings.showTooltipsKey, ThemeSettings.textSizeKey, ThemeSettings.appearanceProfilesKey,
                       ThemeSettings.searchHighlightKey, "unrelated"],
                   "Appearance changes store only their dedicated preferences")

        try expect(hex(ThemeSettings.resolvedAccentColor(for: ThemeSettings.defaultHex, dark: false)) == "6D5387", "Light default accent matches the original app")
        try expect(hex(ThemeSettings.resolvedAccentColor(for: ThemeSettings.defaultHex, dark: true)) == "B9A4CF",
                   "Dark default accent preserves its purple hue with readable selected-state contrast")
        let choices = ThemePreset.allCases.map(\.hex) + [ThemeSettings.devInDefaultHex, "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "888888", "F0F0FA"]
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
