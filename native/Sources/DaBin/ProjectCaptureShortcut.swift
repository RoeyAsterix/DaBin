import AppKit

/// The source is resolved when the chord is pressed. A selection left behind
/// in DaBin must never replace the clipboard while another app is frontmost.
enum ProjectShortcutSource: Equatable {
    case clipboard, workspace, unavailable

    @MainActor static func current(board: NSWindow) -> Self {
        guard NSApp.isActive else { return .clipboard }
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier { return .clipboard }
        guard NSApp.modalWindow == nil, board.attachedSheet == nil else { return .unavailable }
        guard board.isVisible, board.isKeyWindow else {
            return NSApp.keyWindow == nil ? .clipboard : .unavailable
        }
        if let editor = board.firstResponder as? NSTextView, editor.isEditable { return .unavailable }
        if board.firstResponder is NSTextField { return .unavailable }
        return .workspace
    }
}

extension WorkspaceSnapshot {
    var activeProjectShortcuts: [String: GlobalShortcutBinding] {
        guard let shortcuts = projectShortcuts, !shortcuts.isEmpty else { return [:] }
        let archived = Set(archivedProjects ?? [])
        return shortcuts.filter { !archived.contains($0.key) }
    }
}

@MainActor extension AppState {
    func setProjectShortcut(_ binding: GlobalShortcutBinding?, for project: String) throws {
        guard !isArchiveOperationRunning, allProjectNames.contains(project) else {
            throw ProjectManagementError.missingProject(project)
        }
        var next = workspace.snapshot
        var shortcuts = next.projectShortcuts ?? [:]
        if let binding {
            guard !workspace.isProjectArchived(project) else { throw ProjectManagementError.archivedDestination(project) }
            if let error = quickAccessSettings.projectShortcutError(binding, project: project, configured: shortcuts) {
                throw ProjectManagementError.invalid(error)
            }
            // Older projects can be known only through their captures. Anchor
            // the binding to the same persistent identity as the project color.
            let key = WorkspaceSnapshot.projectKey(project)
            if next.scratchpads[key] == nil {
                next.scratchpads[key] = WorkspaceScratchpad(text: "", projectName: project, updatedAt: Date())
            }
        }
        shortcuts[project] = binding
        next.projectShortcuts = shortcuts.isEmpty ? nil : shortcuts
        if next != workspace.snapshot { try workspace.save(next) }
    }

    func fileFromProjectShortcut(to project: String, source: ProjectShortcutSource,
                                 pasteboard: NSPasteboard = .general) {
        guard source != .unavailable, quickAccessSettings.isEnabled, !quickAccessSettings.isEditingShortcut,
              !isTutorialPresented, !isArchiveOperationRunning, !store.hasPendingManagementRecovery,
              workspace.snapshot.projectShortcuts?[project] != nil, !workspace.isProjectArchived(project) else { return }
        guard !isImporting, removingCaptureID == nil else {
            reportFailure("Wait for the current save to finish, then try the project shortcut again.")
            return
        }
        if source == .workspace {
            guard !isNavigationBlocked, !showingVoiceRecording else { return }
            guard let ids = selectedCapturesForProjectShortcut() else {
                reportFailure("Choose captions, tasks or files to use a project shortcut. Project notes stay with their project.")
                return
            }
            if !ids.isEmpty {
                explorerInput.fileCaptures(ids, to: project)
                return
            }
        }
        guard InputService.canReceive(pasteboard) || pasteboard.types?.contains(ExplorerTransfer.pasteboardType) == true else {
            reportFailure("Copy text, a link, an image or a file before pressing the shortcut for “\(project)”.")
            return
        }
        explorerInput.paste(project: project, from: pasteboard)
    }

    private func selectedCapturesForProjectShortcut() -> [UUID]? {
        if let selection = projectShortcutSelection, !selection.isArchivedContext,
           projectShortcutSelectionRoute == route, !selection.selectedIDs.isEmpty {
            return selection.selectedIDs.sorted { $0.uuidString < $1.uuidString }
        }
        if route == .detail, let capture = selectedCapture { return [capture.id] }
        if route == .library, workspace.mode == .collection, let project = libraryProject,
           let presentation = projectPresentation[project] {
            let selected = presentation.selectedIDs.sorted()
            let captures = selected.compactMap { item -> UUID? in
                guard item.hasPrefix("capture:") else { return nil }
                return UUID(uuidString: String(item.dropFirst(8)))
            }
            return captures.count == selected.count ? captures : nil
        }
        return []
    }
}
