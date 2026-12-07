import Foundation

/// A value copy of appearance only. Capture data and global help preferences
/// never belong to a named theme.
struct ThemeAppearanceSnapshot: Codable, Equatable {
    let style: WorkspaceStyle
    let hex: String
    let darkModeEnabled: Bool
    let boardOpacity: Double
    let textSize: DaBinTextSize
}

struct SavedThemeSnapshot: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let appearance: ThemeAppearanceSnapshot

    var style: WorkspaceStyle { appearance.style }
    var hex: String { appearance.hex }
    var darkModeEnabled: Bool { appearance.darkModeEnabled }
    var boardOpacity: Double { appearance.boardOpacity }
    var textSize: DaBinTextSize { appearance.textSize }
}

enum ThemeSnapshotError: LocalizedError, Equatable {
    case invalidName, duplicateName, unavailableStorage
    case missingTheme, unsupportedStyle

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Use a theme name of 1–60 characters without line breaks or control characters."
        case .duplicateName: return "A saved theme already has this name. Choose another name."
        case .unavailableStorage: return "Saved themes could not be read. Their stored data has been kept unchanged."
        case .missingTheme: return "This saved theme is no longer available."
        case .unsupportedStyle: return "This theme’s workspace style is not available in this version of DaBin."
        }
    }
}

/// Dictionary keys retain unsupported styles without asking their enum decoder
/// to understand a newer workspace. These values contain no content or paths.
struct ThemeAppearanceValues: Codable, Equatable {
    let hex: String
    let darkModeEnabled: Bool
    let boardOpacity: Double
    let textSize: DaBinTextSize

    init(hex: String, darkModeEnabled: Bool, boardOpacity: Double, textSize: DaBinTextSize) {
        self.hex = hex
        self.darkModeEnabled = darkModeEnabled
        self.boardOpacity = boardOpacity
        self.textSize = textSize
    }

    init(_ snapshot: ThemeAppearanceSnapshot) {
        self.init(hex: snapshot.hex, darkModeEnabled: snapshot.darkModeEnabled,
                  boardOpacity: snapshot.boardOpacity, textSize: snapshot.textSize)
    }

    func snapshot(for style: WorkspaceStyle) -> ThemeAppearanceSnapshot {
        ThemeAppearanceSnapshot(style: style, hex: hex, darkModeEnabled: darkModeEnabled,
                                boardOpacity: boardOpacity, textSize: textSize)
    }
}
