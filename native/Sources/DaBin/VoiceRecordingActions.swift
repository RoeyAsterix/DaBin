import Foundation

@MainActor extension AppState {
    func showVoiceRecording(parentTask: Capture? = nil) {
        guard !isNavigationBlocked else { return }
        if !voiceRecording.hasActiveSession {
            voiceRecording.prepare(project: usesSearchProjectContext ? searchProject : libraryProject, parentTask: parentTask)
        }
        showingVoiceRecording = true
    }

    func showActiveVoiceRecording() { showingVoiceRecording = true }
}
