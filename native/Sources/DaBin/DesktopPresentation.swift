import Foundation

/// Cheap inputs to native geometry. Text drafts, caret moves, recording elapsed
/// time and status-message text do not belong to the window's layout identity.
struct DesktopLayoutInputs: Equatable {
    let route: BoardRoute
    let filter: CaptureFilter
    let project: String?
    let unfiledOnly: Bool
    let expandedHours: Set<AutomaticHourKey>
    let quietMode: Bool
    let dates: [Date]
    let currentDay: String
    let captureRevision: UInt
    let visibilityRevision: UInt
    let layoutRevision: UInt
    let selectedCaptureID: UUID?
    let timelineFilter: AIWorkFilter
    let notificationVisible: Bool
    let composerReminderEnabled: Bool
    let taskScope: String
    let zoomInteracting: Bool
}

/// The recording sign and capture lifetime gates share one native
/// invalidation key, including transitions whose visible sign is unchanged. Building it never reads clipboard contents or media data.
struct DesktopRecordingInputs: Equatable {
    let project: String?
    let colorHex: String?
    let enabled: Bool
    let paused: Bool
    let status: String?
    let voice: Bool
    let reducedMotion: Bool
    let captureEnabled: Bool
    let captureRunning: Bool
}
