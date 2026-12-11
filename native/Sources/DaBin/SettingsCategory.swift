import Foundation

/// Stable identifiers keep saved navigation and tutorial destinations intact.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case aiTools, capture, buddy, appearance, access, storage, privacy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .aiTools: "AI Tools"
        case .access: "Controls"
        default: rawValue.capitalized
        }
    }
    var summary: String {
        switch self {
        case .aiTools: "Connect your tools, review imports and manage local models."
        case .capture: "Choose what DaBin saves and how long clipboard items stay."
        case .buddy: "Choose your robot's home and keep interruptions comfortable."
        case .appearance: "Make the workspace, text and search highlights your own."
        case .access: "Set up zoom, shortcuts, notifications and app updates."
        case .storage: "Find saved items, export your work and protect your archive."
        case .privacy: "Control external previews and see how your data is handled."
        }
    }
    var symbol: String {
        switch self {
        case .capture: "tray"
        case .aiTools: "sparkles"
        case .buddy: "face.smiling"
        case .appearance: "paintpalette"
        case .access: "keyboard"
        case .storage: "archivebox"
        case .privacy: "checkmark.shield"
        }
    }
    var groupTitle: String? {
        switch self {
        case .aiTools: "Tools & capture"
        case .buddy: "Your workspace"
        case .storage: "Data & privacy"
        default: nil
        }
    }
    static func category(for target: DaBinTutorialTarget?) -> Self? {
        switch target {
        case .settingsTutorial: .access
        case .robotHome: .buddy
        case .recordControl, .automaticCapture: .capture
        case .appearance: .appearance
        case .notebookImport, .storageActions: .storage
        default: nil
        }
    }
}
