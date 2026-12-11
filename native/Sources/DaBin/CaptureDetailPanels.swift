import SwiftUI

/// Both detail presentations edit the same recoverable draft and saved thread.
enum CaptureDetailSection: String, CaseIterable { case comments, reminder }

@MainActor
struct CaptureDetailPanels: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var draft: CaptureDraft
    @Binding var selection: CaptureDetailSection
    var showsTabs = true
    var isActive = true
    /// Inline readers show the saved conversation before its composer.
    var inlineComments = false
    var addCommentIdentifier = "detail-section-comments"
    /// Compact capture readers keep the heading and Add comment action together.
    var compactComments = false
    /// Task comments are one conversation with a ready-to-write input. Other
    /// capture readers retain their recoverable, collapsible composer.
    var persistentCommentComposer = false
    @State private var pendingCommentDeletion: CaptureCommentEntry?
    @State private var undoCommentRemovalReceipt: CaptureCommentRemovalReceipt?
    @State private var showsCommentComposer = false
    @FocusState private var commentComposerFocused: Bool
    @State private var composerFocusRequest: UUID?

    private var composerVisible: Bool { persistentCommentComposer || !inlineComments || showsCommentComposer }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsTabs {
                HStack(spacing: 6) {
                    tab(.comments, title: "Comments · \(capture.commentCount)", subtitle: nil, icon: "text.bubble")
                    tab(.reminder, title: "Reminder", subtitle: reminderLabel, icon: "alarm")
                }.accessibilityElement(children: .contain).accessibilityLabel("Capture sections")
            }
            if selection == .comments { comments } else { reminder }
        }
        .alert("Delete this comment?", isPresented: Binding(
            get: { pendingCommentDeletion != nil }, set: { if !$0 { pendingCommentDeletion = nil } }
        ), presenting: pendingCommentDeletion) { entry in
            Button("Cancel", role: .cancel) { pendingCommentDeletion = nil }
                .accessibilityIdentifier("cancel-delete-comment")
            Button("Delete comment", role: .destructive) {
                deleteSavedComment(entry.id)
                pendingCommentDeletion = nil
            }.accessibilityIdentifier("confirm-delete-comment-" + entry.id.uuidString)
        } message: { entry in
            Text(draft.editingCommentID == entry.id
                ? "Undo can restore this comment. Your unfinished edit will stay in the composer as a new comment."
                : "Undo can restore this comment. The capture and its other comments stay saved.")
        }
        .onAppear { restoreCommentComposer() }
        .onChange(of: capture.id) { _, _ in
            pendingCommentDeletion = nil; undoCommentRemovalReceipt = nil
            restoreCommentComposer()
        }
        .onChange(of: draft.editingCommentID) { _, id in
            if inlineComments, id != nil { showsCommentComposer = true }
        }
        .onChange(of: isActive) { _, active in
            if !active { commentComposerFocused = false }
        }
        .onChange(of: state.detailFocus) { _, focus in
            if focus == "comment", isActive, inlineComments || showsTabs { requestCommentFocus() }
            else if selection == .comments { commentComposerFocused = false }
            guard showsTabs else { return }
            if focus == "comment" { selection = .comments }
            if focus == "reminder" { selection = .reminder }
        }
    }

    private var reminderLabel: String {
        guard let date = capture.reminderAt else { return "Not scheduled" }
        if capture.isReminderAcknowledged { return "Acknowledged" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func tab(_ section: CaptureDetailSection, title: String, subtitle: String?, icon: String) -> some View {
        Button { selection = section } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: zoom.fontSize(13, maximum: 15), weight: .semibold))
                    if let subtitle { Text(subtitle).font(.system(size: zoom.fontSize(10, maximum: 12))).lineLimit(2) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: 11))
            .background(selection == section ? accent.opacity(0.14) : Palette.soft,
                        in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(
                selection == section ? accent.opacity(0.7) : Palette.line, lineWidth: 1))
        }
        .buttonStyle(.plain).foregroundStyle(selection == section ? accent : Palette.foreground)
        .accessibilityLabel(title + (subtitle.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(selection == section ? .isSelected : [])
        .accessibilityIdentifier("capture-tab-\(section.rawValue)")
        .buddyHelp(section == .comments ? "Read and add comments" : "Schedule, snooze or remove this reminder")
    }

    private var comments: some View {
        VStack(alignment: .leading, spacing: inlineComments && workspaceStyle == .classic ? 12 : 8) {
            if inlineComments {
                // The Extended reader's selected tab already names this conversation.
                if !showsTabs {
                    HStack(spacing: 7) {
                        Label("Comments", systemImage: "text.bubble")
                            .font(.system(size: zoom.fontSize(compactComments ? 13 : 14, maximum: 16), weight: .semibold))
                        if capture.commentCount > 0 {
                            Text("\(capture.commentCount)")
                                .font(.system(size: zoom.fontSize(12, maximum: 14), weight: .medium)).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 0)
                        if compactComments, !composerVisible { addCommentButton }
                    }.foregroundStyle(Palette.foreground)
                }
                commentHistory
                commentRemovalFeedback
            }
            if draft.comment != capture.comment {
                Text("Recovered comment edit").font(.system(size: zoom.fontSize(12, maximum: 14), weight: .semibold))
                TextEditor(text: $draft.comment).frame(minHeight: 80)
                    .background(NavigationEditorRegion(target: .recoveredComment, isActive: isActive))
                    .accessibilityLabel("Recovered capture comment")
                Text("Save changes to apply this earlier edit.")
                    .font(.system(size: zoom.fontSize(11, maximum: 13))).foregroundStyle(Palette.muted)
            }
            // Keep the native editor mounted so selection and Undo survive
            // layout changes, including a capture reader closing its composer.
            commentComposer
                .id("task-comment-composer")
                .frame(height: composerVisible ? nil : 0, alignment: .top)
                .clipped().opacity(composerVisible ? 1 : 0)
                .disabled(!composerVisible).allowsHitTesting(composerVisible)
                .accessibilityHidden(!composerVisible)
            if inlineComments, !composerVisible, !compactComments { addCommentButton }
            if !inlineComments {
                commentRemovalFeedback
                commentHistory
            }
        }.padding(.vertical, inlineComments ? (compactComments ? 2 : 8) : 0)
            .accessibilityElement(children: .contain).accessibilityIdentifier("capture-comment-thread")
    }

    private var addCommentButton: some View {
        Button(action: requestCommentFocus) {
            Label(draft.commentComposer.isEmpty ? "Add comment" : "Continue comment", systemImage: "plus.bubble")
        }.buttonStyle(DaBinActionButtonStyle(compact: compactComments))
            .accessibilityIdentifier(addCommentIdentifier)
            .accessibilityHint("Write a comment below the saved conversation")
    }

    private var commentComposer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !persistentCommentComposer || draft.editingCommentID != nil {
                Text(draft.editingCommentID == nil ? "New comment" : "Edit comment")
                    .font(.system(size: zoom.fontSize(12, maximum: 14), weight: .semibold))
            }
            TextEditor(text: $draft.commentComposer)
                .focused($commentComposerFocused)
                .task(id: composerFocusRequest) {
                    // The editor stays mounted while collapsed. Give SwiftUI
                    // a layout turn to enable it before requesting the caret.
                    guard composerFocusRequest != nil, isActive, composerVisible else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    commentComposerFocused = true
                }
                .background(NavigationEditorRegion(target: .commentComposer, isActive: isActive && composerVisible))
                .font(.system(size: zoom.fontSize(14, maximum: 16))).scrollContentBackground(.hidden)
                .padding(7).frame(minHeight: persistentCommentComposer ? 84 : 80, maxHeight: 150)
                .overlay(alignment: .topLeading) {
                    if persistentCommentComposer, draft.commentComposer.isEmpty {
                        Text("Write a comment…")
                            .font(.system(size: zoom.fontSize(14, maximum: 16))).foregroundStyle(Palette.muted)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .background {
                    if persistentCommentComposer || workspaceStyle == .classic {
                        RoundedRectangle(cornerRadius: 11).fill(Palette.soft)
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(
                                commentComposerFocused ? accent.opacity(0.75) : Palette.line, lineWidth: 1))
                    }
                }
                .accessibilityLabel(draft.editingCommentID == nil ? "Write a comment" : "Edit comment text")
                .accessibilityHint("Post with Command-Return. Unposted text is kept as a draft.")
                .accessibilityIdentifier("capture-comment-composer")
            BuddyActionFlow(spacing: 8) {
                if draft.editingCommentID != nil {
                    Button { draft.commentComposer = ""; draft.editingCommentID = nil } label: {
                        Text("Cancel edit")
                    }
                        .buttonStyle(DaBinActionButtonStyle())
                        .accessibilityIdentifier("capture-cancel-comment-edit")
                }
                if inlineComments, !persistentCommentComposer {
                    Button {
                        commentComposerFocused = false
                        showsCommentComposer = false
                        state.persistDrafts()
                    } label: {
                        Text("Close")
                    }.buttonStyle(DaBinActionButtonStyle())
                        .accessibilityIdentifier("capture-close-comment-composer")
                        .buddyHelp("Close the editor and keep your draft")
                }
                Button {
                    if state.postDetailComment(capture, draft: draft), inlineComments, !persistentCommentComposer {
                        commentComposerFocused = false
                        showsCommentComposer = false
                    }
                } label: {
                    Label(draft.editingCommentID == nil ? "Post comment" : "Save comment", systemImage: "arrow.up.circle.fill")
                }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary))
                    .disabled(draft.commentComposer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(isActive && composerVisible && commentComposerFocused
                        ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .accessibilityIdentifier("capture-post-comment")
                    .buddyHelp("Post the comment (⌘Return)")
            }
        }
    }

    private func requestCommentFocus() {
        if inlineComments { showsCommentComposer = true }
        composerFocusRequest = UUID()
    }

    private func restoreCommentComposer() {
        if isActive, state.detailFocus == "comment", selection == .comments {
            requestCommentFocus()
        }
        guard inlineComments else { return }
        showsCommentComposer = !draft.commentComposer.isEmpty
            || draft.editingCommentID != nil || state.detailFocus == "comment"
    }

    @ViewBuilder private var commentRemovalFeedback: some View {
        if undoCommentRemovalReceipt != nil {
            HStack(spacing: 8) {
                Text("Comment deleted").font(.system(size: zoom.fontSize(12, maximum: 14))).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                Button(action: undoCommentRemoval) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }.buttonStyle(DaBinActionButtonStyle())
                    .disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
                    .accessibilityLabel("Undo comment deletion")
                    .accessibilityIdentifier("capture-undo-comment-delete")
            }
        }
    }

    @ViewBuilder private var commentHistory: some View {
        if !inlineComments, !capture.commentThread.isEmpty {
            Divider()
            Text("Comments · \(capture.commentCount)")
                .font(.system(size: zoom.fontSize(12, maximum: 14), weight: .semibold))
        }
        if capture.commentThread.isEmpty && !compactComments && !persistentCommentComposer {
            Text(inlineComments ? "Add context, decisions, or updates." : "Keep a thought or the next step here.")
                .font(.system(size: zoom.fontSize(12, maximum: 14))).foregroundStyle(Palette.muted)
        }
        ForEach(capture.commentThread) { entry in
            HStack(alignment: .top, spacing: 10) {
                if inlineComments, !persistentCommentComposer {
                    Image(systemName: "text.bubble.fill")
                        .font(.system(size: 12)).foregroundStyle(accent)
                        .frame(width: 28, height: 28)
                        .background(accent.opacity(0.1), in: Circle())
                        .padding(.top, 2).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(entry.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? "Saved comment")
                            .font(.system(size: zoom.fontSize(11, maximum: 13))).foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if persistentCommentComposer || workspaceStyle == .classic { Spacer(minLength: 4) }
                        Button {
                            draft.editingCommentID = entry.id
                            draft.commentComposer = entry.text
                            requestCommentFocus()
                        } label: { Image(systemName: "pencil").frame(width: 32, height: 32).contentShape(Rectangle()) }
                        .buttonStyle(DaBinActionButtonStyle(iconOnly: true))
                        .disabled(!draft.commentComposer.isEmpty && draft.editingCommentID != entry.id)
                        .accessibilityLabel("Edit comment")
                        .accessibilityIdentifier("edit-comment-\(entry.id.uuidString)")
                        .buddyHelp("Edit this comment")
                        Button { pendingCommentDeletion = entry } label: {
                            Image(systemName: "trash").frame(width: 32, height: 32).contentShape(Rectangle())
                        }.buttonStyle(DaBinActionButtonStyle(iconOnly: true))
                            .disabled(state.removingCaptureID != nil || state.isArchiveOperationRunning)
                            .accessibilityLabel("Delete comment")
                            .accessibilityHint("Confirm deletion; Undo can restore this comment")
                            .accessibilityIdentifier("delete-comment-" + entry.id.uuidString)
                            .buddyHelp("Delete this comment")
                    }
                    Text(entry.text).font(.system(size: zoom.fontSize(14, maximum: 16)))
                        .lineSpacing(zoom.lineSpacing(3)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: persistentCommentComposer || !workspaceStyle.usesRoundedSurfaces ? .infinity : nil,
                               alignment: .leading)
                        .accessibilityIdentifier("capture-comment-text-" + entry.id.uuidString)
                }
            }
            .padding(workspaceStyle.usesRoundedSurfaces ? 7 : 10)
            .background {
                if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
                else { RoundedRectangle(cornerRadius: 11).fill(Palette.soft) }
            }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("capture-comment-card-" + entry.id.uuidString)
        }
    }

    private func deleteSavedComment(_ id: UUID) {
        guard draft.comment == capture.comment else {
            commentActionFailed("Save your recovered comment edit before deleting a comment.")
            return
        }
        do {
            let receipt = try state.store.removeComment(capture, id: id)
            adoptCommentsPreservingComposer(removing: id)
            undoCommentRemovalReceipt = receipt
            finishCommentAction("Comment deleted. Undo is available here.")
        } catch { commentActionFailed("Could not delete the comment: " + error.localizedDescription) }
    }

    private func undoCommentRemoval() {
        guard let receipt = undoCommentRemovalReceipt else { return }
        guard draft.comment == capture.comment else {
            commentActionFailed("Save your recovered comment edit before restoring a comment.")
            return
        }
        do {
            _ = try state.store.restoreComment(capture, receipt: receipt)
            adoptCommentsPreservingComposer()
            undoCommentRemovalReceipt = nil
            finishCommentAction("Comment restored.")
        } catch {
            // The same receipt remains available for retry after a failed save.
            commentActionFailed("Could not restore the comment: " + error.localizedDescription)
        }
    }

    private func adoptCommentsPreservingComposer(removing id: UUID? = nil) {
        let composer = draft.commentComposer
        let editingID = draft.editingCommentID
        draft.adoptSavedComments(from: capture)
        draft.commentComposer = composer
        // Deleting the comment currently being edited keeps its exact typed
        // text as a new reply. A different edit keeps its original owner.
        draft.editingCommentID = editingID == id ? nil : editingID
    }

    private func finishCommentAction(_ message: String) {
        state.persistDrafts()
        if let error = state.draftPersistenceError { commentActionFailed(error) }
        else {
            draft.message = message
            draft.hasError = false
            state.status = AppStatusMessage(text: message, severity: .success)
        }
    }

    private func commentActionFailed(_ message: String) {
        draft.message = message
        draft.hasError = true
        state.reportFailure(message)
    }

    private var reminder: some View {
        VStack(alignment: .leading, spacing: 8) {
            ReminderClockEditor(enabled: $draft.reminderEnabled, mode: $draft.reminderMode,
                date: $draft.reminderDate, hours: $draft.countdownHours, minutes: $draft.countdownMinutes)
            if capture.reminderAt != nil {
                Text("Saved · \(reminderLabel)")
                    .font(.system(size: zoom.fontSize(11, minimum: 11, maximum: 13))).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture-reminder-saved-summary")
            }
            if draft.reminderEnabled || draft.reminderChanged || capture.reminderAt != nil {
            BuddyActionFlow {
                Button {
                    do {
                        let date = draft.reminderChanged ? try draft.resolvedReminder() : draft.reminder
                        if state.setDetailReminder(capture, date: date) {
                            draft.adoptSavedReminder(from: capture)
                            draft.message = date == nil ? "Reminder removed." : "Reminder saved."
                        }
                    } catch { draft.message = error.localizedDescription; draft.hasError = true }
                } label: {
                    Label("Apply reminder", systemImage: "checkmark")
                }.buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(!draft.reminderChanged).accessibilityIdentifier("capture-save-reminder")
                    .accessibilityLabel("Apply reminder")
                    .accessibilityHint("Save only the reminder; other draft changes stay pending")
                if capture.reminderAt != nil {
                    DaBinMenu(.reminder) {
                        DaBinMenuAction("In 10 minutes") { snooze(minutes: 10) }
                        DaBinMenuAction("In 1 hour") { snooze(minutes: 60) }
                        DaBinMenuAction("Tomorrow morning") { state.snoozeFollowUp(capture) }
                    } label: {
                        Label("Snooze", systemImage: "zzz")
                    }.menuStyle(.button).buttonStyle(DaBinActionButtonStyle(compact: true))
                        .daBinActionMenuStyle(compact: true).menuIndicator(.hidden).fixedSize()
                        .accessibilityIdentifier("capture-snooze-reminder")
                    Button { state.setDetailReminder(capture, date: nil) } label: {
                        Label("Remove", systemImage: "bell.slash")
                    }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityLabel("Remove reminder")
                        .accessibilityIdentifier("capture-remove-reminder")
                }
            }.foregroundStyle(accent)
            }
            if capture.isTask && capture.isCompleted {
                Label("Reminders pause while this task is completed.", systemImage: "bell.slash")
                    .font(.system(size: reminderControlFont)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = state.reminders.visibleStatus {
                Text(message).font(.system(size: reminderControlFont)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if (!capture.isTask || !capture.isCompleted), let date = capture.reminderAt, date > Date(),
               !["scheduled", "delivered"].contains(capture.notificationState) {
                Button { state.retryReminder(capture) } label: {
                    Label("Retry notification", systemImage: "bell.badge")
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("capture-retry-reminder")
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("capture-reminder-panel")
    }

    private var reminderControlFont: CGFloat { zoom.fontSize(13, minimum: 12, maximum: 15) }
    private func snooze(minutes: Int) { state.setDetailReminder(capture, date: Date().addingTimeInterval(Double(minutes) * 60)) }
}
