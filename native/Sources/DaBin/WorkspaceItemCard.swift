import SwiftUI

@MainActor
struct WorkspaceItemCard: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var workspace: WorkspaceStore
    @ObservedObject var capture: Capture
    var showsInspector = false
    @Environment(\.daBinAccent) private var accent
    @State private var namingSnippet = false
    @State private var snippetName = ""
    @State private var snippetError: String?
    @FocusState private var snippetNameFocused: Bool
    @State private var copied = false
    @State private var copyGeneration = 0

    private var alias: String? { workspace.snippetName(for: capture.id) }
    private var onShelf: Bool { workspace.shelfCaptureIDs.contains(capture.id) }
    private var hasFile: Bool { capture.attachmentRelativePath != nil }
    private var isSelected: Bool { workspace.selectedCaptureID == capture.id }
    private var projectName: String? { ExplorerQuery.project(of: capture, in: state.store.captures) }

    var body: some View {
        CaptureCardWidthLayout(fitsContent: workspaceStyle.usesRoundedSurfaces) { cardContent }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            CaptureCardHeader(state: state, capture: capture,
                              open: openContent, select: { workspace.selectedCaptureID = capture.id }) {
                CaptionSelectionButton(state: state, captures: [capture])
            } actions: {
                DaBinMenu(.capture) { itemActions(includesRemoval: true, includesCardButtons: true) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium))
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .foregroundStyle(Palette.muted).accessibilityLabel("Actions for \(capture.title)")
                    .accessibilityIdentifier("workspace-more-\(capture.id.uuidString)").buddyHelp("Item actions")
            }
            CaptureCardContent(state: state, capture: capture, compact: capture.isMinimized,
                snippetName: alias, openIdentifier: "workspace-item-\(capture.id.uuidString)",
                open: openContent, select: { workspace.selectedCaptureID = capture.id })
            CaptureProjectPriorityHeader(state: state, capture: capture, category: capture.isTask ? (capture.isCompleted ? "Completed" : "Task") : captureTypeLabel(capture.kind)) {
                if capture.isTask { TaskStatusButton(state: state, capture: capture) }
            }
            CaptureConversionUndo(state: state, capture: capture)
        }.captureCardPadding(style: workspaceStyle, role: capture.isTask ? .task : .card, classic: 12)
            .captureCardOpenBackground(state: state, capture: capture, open: openContent,
                                      select: { workspace.selectedCaptureID = capture.id })
            .workspaceZoomItem("capture:" + capture.id.uuidString)
            .projectCardBackground(workspace: workspace, projectName: projectName, cornerRadius: 12, bubbleRole: capture.isTask ? .task : .card, completed: capture.isCompleted)
            .projectCardFrame(workspace: workspace, projectName: projectName, activeProject: state.libraryProject,
                              cornerRadius: 12, fallbackColor: isSelected ? accent.opacity(0.55) : Palette.line,
                              fallbackWidth: isSelected ? 1 : 0.7)
            .daBinContextMenu(.capture) { itemActions(includesRemoval: true, includesCardButtons: true) }
            .taskAttachmentDropTarget(state: state, task: capture)
            .sheet(isPresented: $namingSnippet, onDismiss: resetSnippetNaming) { snippetNamingForm }
    }

    private func openContent() {
        workspace.selectedCaptureID = capture.id
        let opensConversation = capture.aiWork?.path != nil && !capture.isTask
        if opensConversation || !CaptureCardInteraction.previewsInInspector(showsInspector) { state.openCapture(capture.id) }
    }

    @ViewBuilder private func itemActions(includesRemoval: Bool, includesCardButtons: Bool) -> some View {
        CaptureActionMenuLayout(captureID: capture.id) {
            if includesCardButtons {
                DaBinMenuAction("Copy", systemImage: "doc.on.doc") { copy() }
            }
            if capture.isTask {
                DaBinMenuAction(capture.isCompleted ? "Mark incomplete" : "Complete task", systemImage: "checkmark.circle") { state.toggleTaskCompletion(capture) }
            } else if includesCardButtons {
                DaBinMenuAction("Make task", systemImage: "checkmark.circle") { state.convertToTask(capture) }
            }
        } editing: {
            DaBinMenuAction("Comment", systemImage: "text.bubble") { state.openCapture(capture.id, focus: "comment") }
            DaBinMenuAction("Reminder", systemImage: "bell") { state.openCapture(capture.id, focus: "reminder") }
            if capture.isTask {
                CaptureTaskFocusMenuItems(state: state, capture: capture)
            } else if capture.parentTaskID == nil {
                TaskAttachmentMenu(state: state, capture: capture)
            }
        } organizing: {
            CaptureReturnToInboxMenuItem(state: state, capture: capture)
            if includesCardButtons {
                DaBinMenuAction(onShelf ? "Remove from shelf; keep capture" : "Add to shelf", systemImage: onShelf ? "tray" : "tray.and.arrow.down") { toggleShelf() }
            }
            if WorkspaceQuery.plainText(capture) != nil {
                DaBinMenuAction(alias == nil ? "Save as snippet…" : "Rename snippet…", systemImage: "text.badge.star") {
                    snippetName = alias ?? String(capture.title.prefix(60))
                    snippetError = nil
                    namingSnippet = true
                }
            }
            if alias != nil {
                DaBinMenuAction("Remove snippet name", systemImage: "text.badge.minus") {
                    do { try workspace.setSnippetName(nil, for: capture.id) }
                    catch { state.reportFailure(error.localizedDescription) }
                }
            }
            DaBinMenuAction(capture.isMinimized ? "Expand capture" : "Minimize capture", systemImage: capture.isMinimized ? "chevron.down" : "chevron.up") { state.toggleMinimized(capture) }
        } files: {
            DaBinMenuAction("Open details", systemImage: "rectangle.and.text.magnifyingglass") { workspace.selectedCaptureID = capture.id; state.openCaptureDetails(capture.id) }
            if hasFile || capture.kind == .link {
                DaBinMenuAction("Open in default app", systemImage: "arrow.up.forward.square") { state.openOriginal(capture) }
            }
            if hasFile {
                DaBinMenuAction("Reveal saved file", systemImage: "folder") {
                    guard let url = state.store.managedURL(for: capture) else { state.reportFailure("The saved original is unavailable. Your capture details are still kept."); return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                DaBinMenuAction("Copy saved file path", systemImage: "link") {
                    do { try WorkspaceClipboard.copyManagedPath(capture, store: state.store); markCopied() }
                    catch { state.reportFailure(error.localizedDescription) }
                }
            }
            if WorkspaceQuery.plainText(capture) != nil {
                DaBinMenuAction("Copy as plain text", systemImage: "text.alignleft") {
                    do { try WorkspaceClipboard.copyPlainText(capture); markCopied(); state.status = AppStatusMessage(text: "Plain text copied. Paste it into your working app.", severity: .success) }
                    catch { state.reportFailure(error.localizedDescription) }
                }
            }
            DaBinMenuAction("Source and file details", systemImage: "info.circle") { state.openCapture(capture.id, focus: "details") }
        } removal: {
            if includesRemoval {
                Divider()
                DaBinMenuAction("Move to Recently Deleted…", systemImage: "trash", role: .destructive) { state.requestRemoval(capture) }
            }
        }
    }

    private func copy() { if state.copyCapturesToClipboard([capture]) { markCopied() } }
    private func markCopied() {
        copied = true; copyGeneration &+= 1
        let generation = copyGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if generation == copyGeneration { copied = false }
        }
    }
    private func toggleShelf() {
        do { try workspace.setOnShelf([capture.id], included: !onShelf) }
        catch { state.reportFailure(error.localizedDescription) }
    }
    private var snippetNamingForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(alias == nil ? "Save as snippet" : "Rename snippet")
                .font(.system(size: 17, weight: .semibold))
            Text("Give this reusable content a name. Its original capture stays intact and is searchable.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Snippet name", text: $snippetName)
                .textFieldStyle(.roundedBorder).focused($snippetNameFocused).frame(minHeight: 32)
                .accessibilityLabel("Snippet name")
                .accessibilityIdentifier("workspace-snippet-name-\(capture.id.uuidString)")
                .onSubmit(saveSnippet)
            if let snippetError {
                Text(snippetError).font(.system(size: 12)).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("workspace-snippet-error-\(capture.id.uuidString)")
            }
            HStack(spacing: 8) {
                Button(role: .cancel) { namingSnippet = false } label: {
                    Text("Cancel").frame(minHeight: 32).contentShape(Rectangle())
                }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("workspace-snippet-cancel-\(capture.id.uuidString)")
                Spacer(minLength: 0)
                Button(action: saveSnippet) {
                    Text(snippetError == nil ? "Save" : "Retry save").frame(minHeight: 32).contentShape(Rectangle())
                }.buttonStyle(.borderedProminent).tint(accent).keyboardShortcut(.defaultAction)
                    .disabled(snippetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("workspace-snippet-save-\(capture.id.uuidString)")
            }
        }.padding(20).frame(width: 320)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workspace-snippet-editor-\(capture.id.uuidString)")
            .onAppear { snippetNameFocused = true }
            .onChange(of: snippetName) { _, _ in snippetError = nil }
    }

    private func resetSnippetNaming() {
        snippetName = ""
        snippetError = nil
        snippetNameFocused = false
    }

    private func saveSnippet() {
        guard namingSnippet, !snippetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try workspace.setSnippetName(snippetName, for: capture.id)
            state.status = AppStatusMessage(text: "Snippet saved. Find it in Projects → Clipboard → Snippets.", severity: .success)
            namingSnippet = false
        } catch {
            snippetError = "Couldn’t save this snippet name: " + error.localizedDescription
            state.reportFailure(error.localizedDescription)
        }
    }
}
