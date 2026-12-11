import AppKit
import SwiftUI

private struct DaBinAccentKey: EnvironmentKey {
    static let defaultValue = ThemeSettings.accentColor(for: ThemeSettings.defaultHex)
}

enum WorkspaceStyle: String, Codable, CaseIterable, Identifiable {
    case orbit, classic, bubble, devin
    static let defaultStyle = Self.devin
    var id: Self { self }
    var title: String { self == .devin ? "DAVin" : rawValue.capitalized }
    var usesRoundedSurfaces: Bool { self != .classic }
    var usesOrbitBehavior: Bool { self == .orbit || self == .devin }
}

/// The percentage applies to text only. Workspace magnification owns card and window geometry.
enum DaBinTextSize: Int, Codable, CaseIterable, Identifiable {
    case small = 90, standard = 100, large = 120, extraLarge = 140
    var id: Self { self }

    func points(_ base: CGFloat) -> CGFloat { base * CGFloat(rawValue) / 100 }

    func font(_ base: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: points(base), weight: weight, design: design)
    }
}

private struct DaBinTextSizeKey: EnvironmentKey {
    static let defaultValue = DaBinTextSize.standard
}

private struct DaBinFont: ViewModifier {
    @Environment(\.daBinTextSize) private var textSize
    let base: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(textSize.font(base, weight: weight, design: design))
    }
}

extension View {
    func daBinFont(_ base: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(DaBinFont(base: base, weight: weight, design: design))
    }

    func daBinTextSize(_ size: DaBinTextSize) -> some View {
        environment(\.daBinTextSize, size)
            .transformEnvironment(\.workspaceZoom) { $0.textSize = size }
            .transformEnvironment(\.font) { font in
                if font == nil, size != .standard { font = size.font(NSFont.systemFontSize) }
            }
    }
}

private struct WorkspaceStyleKey: EnvironmentKey {
    #if DABIN_BUBBLE_QA
    // Standalone UI fixtures inherit the same style as the local board.
    static let defaultValue = WorkspaceStyle.bubble
    #else
    static let defaultValue = WorkspaceStyle.defaultStyle
    #endif
}

extension EnvironmentValues {
    var daBinTextSize: DaBinTextSize {
        get { self[DaBinTextSizeKey.self] }
        set { self[DaBinTextSizeKey.self] = newValue }
    }

    var daBinWorkspaceStyle: WorkspaceStyle {
        get { self[WorkspaceStyleKey.self] }
        set { self[WorkspaceStyleKey.self] = newValue }
    }

    var daBinAccent: Color {
        get { self[DaBinAccentKey.self] }
        set { self[DaBinAccentKey.self] = newValue }
    }
}

enum ThemePreset: String, CaseIterable, Identifiable {
    case purple, blue, teal, green, rose, amber

    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var hex: String {
        switch self {
        case .purple: return ThemeSettings.defaultHex
        case .blue: return "386A9A"
        case .teal: return "287875"
        case .green: return "47763E"
        case .rose: return "A34D73"
        case .amber: return "956515"
        }
    }
    var swatch: Color { ThemeSettings.color(for: hex) }
}

/// An appearance preference only; changing it never rewrites captured content.
@MainActor
final class ThemeSettings: ObservableObject {
    nonisolated static let defaultSearchHighlightHex = "F0CC64"
    nonisolated static let searchHighlightKey = "DaBin.searchHighlight.v1"
    nonisolated static let defaultHex = "6D5387"
    nonisolated static let devInDefaultHex = "3FB950"
    nonisolated static let devInLightHex = "1A7F37"
    nonisolated static let defaultsKey = "DaBin.themeColor.v1"
    nonisolated static let defaultBoardOpacity = 1.0
    nonisolated static let minimumBoardOpacity = 0.35
    nonisolated static let maximumBoardOpacity = 1.0
    nonisolated static let boardOpacityKey = "DaBin.boardOpacity.v1"
    nonisolated static let darkModeKey = "DaBin.darkMode.v1"
    nonisolated static let showTooltipsKey = "DaBin.showTooltips.v1"

    nonisolated static let textSizeKey = "DaBin.textSize.v1"
    nonisolated static let workspaceStyleKey = "DaBin.workspaceStyle.v2"
    nonisolated static let legacyWorkspaceStyleKey = "DaBin.workspaceStyle.v1"
    nonisolated static let appearanceProfilesKey = "DaBin.workspaceAppearances.v1"
    nonisolated static let savedThemesKey = "DaBin.savedThemes.v1"
    nonisolated static let activeSavedThemeKey = "DaBin.activeSavedTheme.v1"
    nonisolated static let localBubbleThemeEnabled =
        Bundle.main.object(forInfoDictionaryKey: "DaBinLocalBubbleTheme") as? Bool == true

    var availableWorkspaceStyles: [WorkspaceStyle] { [.devin, .orbit, .classic] + (offersBubbleStyle ? [.bubble] : []) }
    let offersBubbleStyle: Bool
    @Published private(set) var textSize: DaBinTextSize
    @Published private(set) var workspaceStyle: WorkspaceStyle
    @Published private(set) var searchHighlightHex: String
    @Published private(set) var selectedHex: String
    @Published private(set) var boardOpacity: Double
    @Published private(set) var darkModeEnabled: Bool
    @Published private(set) var showTooltips: Bool
    @Published private(set) var savedThemes: [SavedThemeSnapshot]
    @Published private(set) var activeSavedThemeID: UUID?
    private let defaults: UserDefaults
    private let legacyAppearance: ThemeAppearanceValues

    convenience init(defaults: UserDefaults = .standard, systemDarkMode: Bool? = nil) {
        #if DABIN_BUBBLE_QA
        // Only the test binary seeds the local persona. An explicit style or
        // capability fixture below can still exercise Classic and persistence.
        self.init(defaults: defaults, systemDarkMode: systemDarkMode, offersBubbleStyle: true)
        if defaults.object(forKey: Self.workspaceStyleKey) == nil && defaults.object(forKey: Self.legacyWorkspaceStyleKey) == nil { workspaceStyle = .bubble }
        #else
        self.init(defaults: defaults, systemDarkMode: systemDarkMode, offersBubbleStyle: Self.localBubbleThemeEnabled)
        #endif
    }

    init(defaults: UserDefaults = .standard, systemDarkMode: Bool? = nil,
         offersBubbleStyle: Bool) {
        self.defaults = defaults
        self.offersBubbleStyle = offersBubbleStyle
        let base = Self.readLegacyAppearance(defaults, systemDarkMode: systemDarkMode ?? Self.currentSystemDarkMode)
        let profiles = Self.readProfiles(defaults)
        legacyAppearance = profiles["_legacy"] ?? base
        let initialStyle: WorkspaceStyle
        if let stored = defaults.string(forKey: Self.workspaceStyleKey),
           let choice = WorkspaceStyle(rawValue: stored), choice != .bubble || offersBubbleStyle {
            initialStyle = choice
        } else if defaults.object(forKey: Self.workspaceStyleKey) == nil,
                  let legacy = defaults.string(forKey: Self.legacyWorkspaceStyleKey).flatMap(WorkspaceStyle.init(rawValue:)),
                  legacy == .classic || legacy == .orbit {
            initialStyle = legacy
        } else {
            initialStyle = WorkspaceStyle.defaultStyle
        }
        workspaceStyle = initialStyle
        showTooltips = defaults.object(forKey: Self.showTooltipsKey) as? Bool ?? true
        let values: ThemeAppearanceValues
        let requestedStyle = defaults.string(forKey: Self.workspaceStyleKey).flatMap(WorkspaceStyle.init(rawValue:))
        if initialStyle == .devin && profiles[WorkspaceStyle.devin.rawValue] == nil {
            values = Self.devInAppearance
        } else if let requestedStyle, requestedStyle != initialStyle {
            values = profiles[initialStyle.rawValue] ?? legacyAppearance
        } else if initialStyle == .devin {
            values = Self.readLegacyAppearance(defaults, systemDarkMode: true, fallbackHex: Self.devInDefaultHex)
        } else {
            values = base
        }
        textSize = values.textSize
        searchHighlightHex = values.searchHighlightHex
        selectedHex = values.hex
        boardOpacity = values.boardOpacity
        darkModeEnabled = values.darkModeEnabled
        let loadedThemes = Self.readSavedThemes(defaults) ?? []
        savedThemes = loadedThemes
        let current = values.snapshot(for: initialStyle)
        activeSavedThemeID = defaults.string(forKey: Self.activeSavedThemeKey).flatMap(UUID.init(uuidString:)).flatMap { id in
            loadedThemes.first(where: { $0.id == id && $0.appearance == current })?.id
        }
    }

    var selection: Color { Self.color(for: selectedHex) }
    var accent: Color { Self.accentColor(for: selectedHex) }

    var searchHighlightColor: Color { Self.color(for: searchHighlightHex) }
    func setSearchHighlightColor(_ color: Color) {
        guard let hex = NSColor(color).opaqueSRGBHex else { return }
        setSearchHighlightHex(hex)
    }
    @discardableResult func setSearchHighlightHex(_ value: String) -> Bool {
        guard let hex = Self.normalizedHex(value) else { return false }
        if searchHighlightHex != hex { searchHighlightHex = hex; clearSavedSelection() }
        defaults.set(hex, forKey: Self.searchHighlightKey)
        persistAppearance()
        return true
    }

    func select(_ preset: ThemePreset) { setHex(preset.hex) }

    func setTextSize(_ size: DaBinTextSize) {
        guard size != textSize else { return }
        textSize = size
        defaults.set(size.rawValue, forKey: Self.textSizeKey)
        clearSavedSelection()
        persistAppearance()
    }

    func setWorkspaceStyle(_ style: WorkspaceStyle) {
        guard availableWorkspaceStyles.contains(style) else { return }
        guard workspaceStyle != style else { clearSavedSelection(); return }
        persistAppearance()
        let next = appearanceSnapshot(for: style)
        workspaceStyle = style
        defaults.set(style.rawValue, forKey: Self.workspaceStyleKey)
        apply(next)
        clearSavedSelection()
        persistAppearance()
    }

    func setBoardOpacity(_ value: Double) {
        guard value.isFinite else { return }
        let clamped = min(Self.maximumBoardOpacity, max(Self.minimumBoardOpacity, value))
        if boardOpacity != clamped { boardOpacity = clamped; clearSavedSelection() }
        defaults.set(clamped, forKey: Self.boardOpacityKey)
        persistAppearance()
    }

    /// The user's preference remains stored while macOS temporarily requests
    /// solid surfaces for readability.
    nonisolated static func effectiveBoardOpacity(preferred: Double,
                                                  reduceTransparency: Bool) -> Double {
        reduceTransparency ? maximumBoardOpacity
            : min(maximumBoardOpacity, max(minimumBoardOpacity, preferred))
    }

    func setDarkMode(_ enabled: Bool) {
        if darkModeEnabled != enabled { darkModeEnabled = enabled; clearSavedSelection() }
        defaults.set(enabled, forKey: Self.darkModeKey)
        persistAppearance()
    }

    func setShowTooltips(_ enabled: Bool) {
        if showTooltips != enabled { showTooltips = enabled }
        defaults.set(enabled, forKey: Self.showTooltipsKey)
    }

    /// Stores an opaque sRGB choice even when the color picker supplies a different color space.
    func setColor(_ color: Color) { setColor(NSColor(color)) }

    func setColor(_ color: NSColor) {
        guard let hex = color.opaqueSRGBHex else { return }
        setHex(hex)
    }

    @discardableResult
    func setHex(_ value: String) -> Bool {
        guard let normalized = Self.normalizedHex(value) else { return false }
        if selectedHex != normalized { selectedHex = normalized; clearSavedSelection() }
        defaults.set(normalized, forKey: Self.defaultsKey)
        persistAppearance()
        return true
    }

    /// Reading a tile does not apply it or create preferences.
    func appearanceSnapshot(for style: WorkspaceStyle) -> ThemeAppearanceSnapshot {
        if style == workspaceStyle {
            return ThemeAppearanceSnapshot(style: style, hex: selectedHex, darkModeEnabled: darkModeEnabled,
                                           boardOpacity: boardOpacity, textSize: textSize, searchHighlightHex: searchHighlightHex)
        }
        let values = Self.readProfiles(defaults)[style.rawValue]
            ?? (style == .devin ? Self.devInAppearance : legacyAppearance)
        return values.snapshot(for: style)
    }

    @discardableResult
    func saveCurrentTheme(named name: String) throws -> SavedThemeSnapshot {
        let normalized = try Self.normalizedThemeName(name)
        guard var themes = Self.readSavedThemes(defaults) else { throw ThemeSnapshotError.unavailableStorage }
        guard !themes.contains(where: { Self.themeNameKey($0.name) == Self.themeNameKey(normalized) }) else {
            throw ThemeSnapshotError.duplicateName
        }
        var id = UUID()
        while themes.contains(where: { $0.id == id }) { id = UUID() }
        let saved = SavedThemeSnapshot(id: id, name: normalized, appearance: appearanceSnapshot(for: workspaceStyle))
        themes.append(saved)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        defaults.set(try encoder.encode(themes), forKey: Self.savedThemesKey)
        // Saving also makes an inherited system appearance explicit, so the
        // active named theme restores exactly after the system mode changes.
        defaults.set(workspaceStyle.rawValue, forKey: Self.workspaceStyleKey)
        apply(saved.appearance)
        persistAppearance()
        savedThemes = themes
        activeSavedThemeID = saved.id
        defaults.set(saved.id.uuidString, forKey: Self.activeSavedThemeKey)
        return saved
    }

    func selectSavedTheme(id: UUID) throws {
        guard let themes = Self.readSavedThemes(defaults) else { throw ThemeSnapshotError.unavailableStorage }
        guard let saved = themes.first(where: { $0.id == id }) else { throw ThemeSnapshotError.missingTheme }
        guard availableWorkspaceStyles.contains(saved.style) else { throw ThemeSnapshotError.unsupportedStyle }
        persistAppearance()
        workspaceStyle = saved.style
        defaults.set(saved.style.rawValue, forKey: Self.workspaceStyleKey)
        apply(saved.appearance)
        persistAppearance()
        savedThemes = themes
        activeSavedThemeID = saved.id
        defaults.set(saved.id.uuidString, forKey: Self.activeSavedThemeKey)
    }

    /// Removing a saved copy never changes the appearance currently on screen.
    func removeSavedTheme(id: UUID) throws {
        guard var themes = Self.readSavedThemes(defaults) else { throw ThemeSnapshotError.unavailableStorage }
        guard let index = themes.firstIndex(where: { $0.id == id }) else { throw ThemeSnapshotError.missingTheme }
        themes.remove(at: index)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        defaults.set(try encoder.encode(themes), forKey: Self.savedThemesKey)
        savedThemes = themes
        if activeSavedThemeID == id { clearSavedSelection() }
    }

    nonisolated static func normalizedThemeName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
        let forbidden: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                      0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF]
        guard !name.isEmpty, name.count <= 60, name.utf8.count <= 240,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || forbidden.contains($0.value) }),
              name.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) && $0.properties.generalCategory != .format }) else {
            throw ThemeSnapshotError.invalidName
        }
        return name
    }

    private func apply(_ appearance: ThemeAppearanceSnapshot) {
        searchHighlightHex = appearance.searchHighlightHex
        defaults.set(searchHighlightHex, forKey: Self.searchHighlightKey)
        selectedHex = appearance.hex
        darkModeEnabled = appearance.darkModeEnabled
        boardOpacity = appearance.boardOpacity
        textSize = appearance.textSize
        defaults.set(selectedHex, forKey: Self.defaultsKey)
        defaults.set(darkModeEnabled, forKey: Self.darkModeKey)
        defaults.set(boardOpacity, forKey: Self.boardOpacityKey)
        defaults.set(textSize.rawValue, forKey: Self.textSizeKey)
    }

    private func clearSavedSelection() {
        if activeSavedThemeID != nil { activeSavedThemeID = nil }
        defaults.removeObject(forKey: Self.activeSavedThemeKey)
    }

    private func persistAppearance() {
        var profiles = Self.readProfiles(defaults)
        profiles[workspaceStyle.rawValue] = ThemeAppearanceValues(appearanceSnapshot(for: workspaceStyle))
        if profiles["_legacy"] == nil { profiles["_legacy"] = legacyAppearance }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(profiles) { defaults.set(data, forKey: Self.appearanceProfilesKey) }
    }

    private static var devInAppearance: ThemeAppearanceValues {
        ThemeAppearanceValues(hex: devInDefaultHex, darkModeEnabled: true,
                              boardOpacity: defaultBoardOpacity, textSize: .standard)
    }

    private static func readLegacyAppearance(_ defaults: UserDefaults, systemDarkMode: Bool,
                                             fallbackHex: String = defaultHex) -> ThemeAppearanceValues {
        let hex = normalizedHex(defaults.string(forKey: defaultsKey) ?? "") ?? fallbackHex
        let saved = defaults.object(forKey: boardOpacityKey) as? NSNumber
        let opacity = saved.flatMap { value -> Double? in
            value.doubleValue.isFinite && (minimumBoardOpacity...maximumBoardOpacity).contains(value.doubleValue)
                ? value.doubleValue : nil
        } ?? defaultBoardOpacity
        return ThemeAppearanceValues(hex: hex,
            darkModeEnabled: defaults.object(forKey: darkModeKey) as? Bool ?? systemDarkMode,
            boardOpacity: opacity,
            textSize: (defaults.object(forKey: textSizeKey) as? Int).flatMap(DaBinTextSize.init(rawValue:)) ?? .standard,
            searchHighlightHex: normalizedHex(defaults.string(forKey: searchHighlightKey) ?? "") ?? defaultSearchHighlightHex)
    }

    private static func readProfiles(_ defaults: UserDefaults) -> [String: ThemeAppearanceValues] {
        guard let data = defaults.data(forKey: appearanceProfilesKey),
              let values = try? JSONDecoder().decode([String: ThemeAppearanceValues].self, from: data) else { return [:] }
        return values.filter { _, value in
            normalizedHex(value.hex) == value.hex && normalizedHex(value.searchHighlightHex) == value.searchHighlightHex && value.boardOpacity.isFinite
                && (minimumBoardOpacity...maximumBoardOpacity).contains(value.boardOpacity)
        }
    }

    private static func themeNameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Refuse to replace an unreadable/future collection with an empty list.
    private static func readSavedThemes(_ defaults: UserDefaults) -> [SavedThemeSnapshot]? {
        guard defaults.object(forKey: savedThemesKey) != nil else { return [] }
        guard let data = defaults.data(forKey: savedThemesKey),
              let themes = try? JSONDecoder().decode([SavedThemeSnapshot].self, from: data) else { return nil }
        var ids = Set<UUID>(), names = Set<String>()
        for theme in themes {
            guard (try? normalizedThemeName(theme.name)) == theme.name,
                  ids.insert(theme.id).inserted, names.insert(themeNameKey(theme.name)).inserted,
                  normalizedHex(theme.hex) == theme.hex,
                  normalizedHex(theme.appearance.searchHighlightHex) == theme.appearance.searchHighlightHex, theme.boardOpacity.isFinite,
                  (minimumBoardOpacity...maximumBoardOpacity).contains(theme.boardOpacity) else { return nil }
        }
        return themes
    }

    nonisolated static func normalizedHex(_ value: String) -> String? {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("#") { candidate.removeFirst() }
        guard candidate.utf8.count == 6,
              candidate.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return candidate.uppercased()
    }

    nonisolated static func color(for hex: String) -> Color {
        Color(nsColor: RGB(hex: normalizedHex(hex) ?? defaultHex).color)
    }

    private static var currentSystemDarkMode: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    nonisolated static func accentColor(for hex: String) -> Color {
        Color(nsColor: accentNSColor(for: hex))
    }

    // Reuse the dynamic color object across card layout passes. A new dynamic
    // NSColor compares by identity and can spuriously restart tint animations.
    // Foundation permits concurrent access to NSCache.
    private nonisolated(unsafe) static let accentCache: NSCache<NSString, NSColor> = {
        let cache = NSCache<NSString, NSColor>()
        cache.countLimit = 128
        return cache
    }()

    nonisolated static func accentNSColor(for hex: String) -> NSColor {
        let normalized = normalizedHex(hex) ?? defaultHex
        let key = normalized as NSString
        if let color = accentCache.object(forKey: key) { return color }
        let light = resolvedAccentColor(for: normalized, dark: false)
        let dark = resolvedAccentColor(for: normalized, dark: true)
        let color = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
        accentCache.setObject(color, forKey: key)
        return color
    }

    /// Text accents also sit on selection/focus fills. Check the foreground
    /// against that blended fill, not just the underlying solid surface: a
    /// color that barely passes on an unselected card can disappear on focus.
    nonisolated static func resolvedAccentColor(for hex: String, dark: Bool) -> NSColor {
        let normalized = normalizedHex(hex) ?? defaultHex
        let mapped = normalized == devInDefaultHex ? (dark ? devInDefaultHex : devInLightHex)
            : normalized == defaultHex && dark ? "AB92C6" : normalized
        let source = RGB(hex: mapped)
        let background = RGB(hex: dark ? "2D2A30" : "F3F1F5")
        func readable(_ candidate: RGB) -> Bool {
            let selectedBackground = background.mixed(with: candidate, amount: 0.16)
            // Leave a small margin above 4.5 for display-color conversion.
            return candidate.contrast(with: selectedBackground) >= 4.6
        }
        guard !readable(source) else { return source.color }
        let destination = RGB(hex: dark ? "FFFFFF" : "000000")
        var lower = 0.0
        var upper = 1.0
        // Mix only as much white or black as needed; this retains the chosen hue.
        for _ in 0..<24 {
            let midpoint = (lower + upper) / 2
            if readable(source.mixed(with: destination, amount: midpoint)) {
                upper = midpoint
            } else {
                lower = midpoint
            }
        }
        return source.mixed(with: destination, amount: upper).color
    }
}

extension NSColor {
    /// Project and theme colors share an opaque, eight-bit sRGB representation on disk.
    var opaqueSRGBHex: String? {
        guard let rgb = usingColorSpace(.sRGB) else { return nil }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        guard components.allSatisfy(\.isFinite) else { return nil }
        let bytes = components.map { Int((max(0, min(1, $0)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }
}

extension ProjectColorChoice {
    /// A project chip keeps the user's exact background in either appearance.
    /// Pick whichever opaque foreground has the stronger sRGB contrast.
    static func textColor(for hex: String) -> NSColor {
        let background = RGB(hex: hex)
        let black = RGB(hex: "000000")
        let white = RGB(hex: "FFFFFF")
        return background.contrast(with: black) >= background.contrast(with: white) ? black.color : white.color
    }
}

private struct RGB {
    let red: Double
    let green: Double
    let blue: Double

    init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0
        red = Double((value >> 16) & 255) / 255
        green = Double((value >> 8) & 255) / 255
        blue = Double(value & 255) / 255
    }

    private init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    private var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(with other: RGB) -> Double {
        (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
    }

    func mixed(with other: RGB, amount: Double) -> RGB {
        RGB(red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount)
    }
}
