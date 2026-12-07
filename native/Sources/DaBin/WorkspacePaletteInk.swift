import SwiftUI

/// Resolve in each view's environment so different theme previews can coexist in one window.
struct WorkspacePaletteInk: ShapeStyle, Hashable {
    private let light: Color
    private let dark: Color
    private let devLight: Color
    private let devDark: Color

    init(light: UInt32, dark: UInt32, devLight: UInt32? = nil, devDark: UInt32? = nil) {
        self.light = Self.color(light)
        self.dark = Self.color(dark)
        self.devLight = devLight.map(Self.color) ?? self.light
        self.devDark = devDark.map(Self.color) ?? self.dark
    }

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let isDark = environment.colorScheme == .dark
        let ink = environment.daBinWorkspaceStyle == .devin
            ? (isDark ? devDark : devLight)
            : (isDark ? dark : light)
        return ink.resolve(in: environment)
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
