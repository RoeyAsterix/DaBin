import AppKit
import SwiftUI

/// Tasks and reminder-only follow-ups share one readable document. Only the
/// outer page scrolls; controls preserve the original capture's capabilities.
@MainActor
struct TaskDetailContent: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var draft: CaptureDraft
    var validationRevision: UInt = 0
    var previewReloadRevision: UInt = 0
    var paneFocus: Binding<String?>? = nil
    @Environment(\.workspaceZoom) private var zoom
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @State private var titleFocused = false
    @State private var expanded: Set<CapturePageSection> = []
    @State private var localFocusRequest: String?
    @State private var showsFullSource = false
    @State private var copiedText = false
    @State private var showsAllRecognizedText = false
    @State private var completedFollowUpHere = false

    private var currentFocus: String? {
        get {
            if let paneFocus { return paneFocus.wrappedValue }
            return state.detailFocus
        }
        nonmutating set {
            if let paneFocus { paneFocus.wrappedValue = newValue }
            else { state.detailFocus = newValue }
        }
    }

    private var primary: Capture {
        CaptureCardPreviewPolicy.primaryReadingCapture(store: state.store, capture: capture)
    }
    private var title: Binding<String> {
        Binding(get: {
            draft.title == capture.title ? CaptureCardPreviewPolicy.editableTitle(capture) : draft.title
        }, set: { value in
            // Focusing and leaving an unnamed image task must not replace its
            // stored import name with an empty edit.
            guard !value.isEmpty || draft.title != capture.title
                    || !CaptureCardPreviewPolicy.editableTitle(capture).isEmpty else { return }
            draft.title = value; draft.message = nil
        })
    }
    private var reminderSummary: String {
        guard draft.reminderEnabled else { return "Add a reminder" }
        if draft.reminderMode == .date {
            return draft.reminderDate.formatted(date: .abbreviated, time: .shortened)
        }
        return "In \(draft.countdownHours)h \(draft.countdownMinutes)m"
    }

    var body: some View {
        GeometryReader { geometry in
            let inset = DetailLayout.taskInset(width: geometry.size.width, style: workspaceStyle)
            let width = max(0, geometry.size.width - 2 * inset)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: workspaceStyle.usesRoundedSurfaces ? 8 : 14) {
                        heading.id("task-title")
                            .workspaceZoomItem(TaskDetailScrollAnchor.heading(capture.id))
                        sourceContent(width: width).id("capture-preview")
                            .workspaceZoomItem(TaskDetailScrollAnchor.preview(capture.id))
                        if let origin = capture.taskPlanning?.assistanceOrigin {
                            AssistanceTaskSourceView(state: state, task: capture, origin: origin)
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            // One conversation follows the description, with
                            // its input ready for the next comment.
                            CaptureDetailPanels(state: state, capture: capture, draft: draft,
                                selection: .constant(.comments), showsTabs: false, inlineComments: true,
                                compactComments: true, persistentCommentComposer: capture.isTask)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("detail-pane-comments")
                                .id("task-comments")
                                .workspaceZoomItem(TaskDetailScrollAnchor.section(capture.id, "comments"))
                            section(.reminder, symbol: "bell", summary: reminderSummary) {
                                CaptureDetailPanels(state: state, capture: capture, draft: draft,
                                    selection: .constant(.reminder), showsTabs: false, isActive: expanded.contains(.reminder))
                            }
                            if capture.isTask {
                                section(.task, symbol: "checklist", title: "Plan & steps",
                                        summary: TaskPlanningSummary.text(draft.planning, pendingStep: draft.pendingChecklistText)) {
                                    TaskPlanningEditor(planning: $draft.planning,
                                        pendingChecklistText: $draft.pendingChecklistText, showsFocusDuration: false)
                                    if let project = capture.projectName {
                                        ProjectFollowUpPicker(state: state, task: capture, project: project, selection: $draft.planning.followUpTaskID)
                                    }
                                    if let previous = capture.taskPlanning?.previousOccurrenceID {
                                        Button("Previous occurrence", systemImage: "arrow.counterclockwise") {
                                            state.openCapture(previous)
                                        }.buttonStyle(DaBinActionButtonStyle())
                                    }
                                }
                                TaskAttachmentsView(state: state, task: capture,
                                    minimumCardWidth: min(220, max(125, width * 0.3)), thumbnailHeight: 140)
                                    .id("task-attachments")
                                    .workspaceZoomItem(TaskDetailScrollAnchor.attachments(capture.id))
                                    .accessibilityIdentifier("task-attachments-section")
                            }
                            if ContentIndexService.isEligible(capture.kind) {
                                section(.text, symbol: "text.viewfinder", title: "Recognized text",
                                        summary: "Read or copy text from this capture") { recognizedText }
                            }
                            section(.details, symbol: "info.circle", summary: "Source, capture history and original file") {
                                if capture.isTask {
                                    Label(captureReceiptText(capture, includeWeekday: true), systemImage: "calendar")
                                        .foregroundStyle(Palette.muted)
                                        .accessibilityIdentifier("detail-captured-at")
                                } else {
                                    Button { state.showCaptureDay(capture) } label: {
                                        Label(captureReceiptText(capture, includeWeekday: true), systemImage: "calendar")
                                    }.buttonStyle(DaBinActionButtonStyle())
                                        .accessibilityIdentifier("detail-captured-at")
                                        .accessibilityLabel("Show original capture day")
                                }
                                CaptureSourceView(capture: capture)
                                CaptureTrailView(state: state, capture: capture, compact: false)
                                if capture.kind != .task {
                                    CaptureOriginalFolderButton(state: state, capture: capture)
                                    Button("Open original", systemImage: "arrow.up.forward.square") {
                                        state.openOriginal(capture)
                                    }.buttonStyle(DaBinActionButtonStyle())
                                }
                            }
                        }.accessibilityElement(children: .contain)
                            .accessibilityIdentifier("task-detail-sections")
                    }
                    .frame(width: width, alignment: .leading)
                    .padding(.vertical, workspaceStyle.usesRoundedSurfaces ? 7 : 16).frame(maxWidth: .infinity)
                }
                .taskAttachmentDropTarget(state: state, task: capture)
                .accessibilityIdentifier("task-detail-scroll")
                .background {
                    if paneFocus == nil {
                        WorkspaceScrollHistory(anchor: state.workspaceViewport,
                            contextID: "task-detail-" + capture.id.uuidString,
                            onAnchor: { state.workspaceViewport = $0 })
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .onAppear {
                    expanded = Set(draft.taskDetailExpandedSections.compactMap(CapturePageSection.init(rawValue:))
                        .filter { $0 != .comments && ($0 != .task || capture.isTask) })
                    revealFocus(using: proxy, scroll: paneFocus != nil || state.workspaceViewport == nil)
                }
                .onChange(of: expanded) { _, sections in
                    draft.taskDetailExpandedSections = Set(sections.map(\.rawValue))
                }
                .onChange(of: currentFocus) { _, focus in
                    if let localFocusRequest, localFocusRequest == focus {
                        self.localFocusRequest = nil
                    } else { revealFocus(using: proxy) }
                }
                .onChange(of: state.navigationRestorationRevision) { _, _ in
                    if paneFocus == nil { revealFocus(using: proxy, scroll: false) }
                }
                .onChange(of: validationRevision) { _, _ in revealFocus(using: proxy) }
                .onChange(of: previewReloadRevision) { _, _ in draft.taskPreviewAspect = nil }
                .onChange(of: draft.editingCommentID) { _, id in
                    if id != nil {
                        Task { @MainActor in
                            await Task.yield()
                            proxy.scrollTo("task-comment-composer", anchor: .top)
                        }
                    }
                }
            }
        }
        .environment(\.unifiedTaskActionControls, true)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Tasks and reminder-only captures keep a separate saved-content
            // drag handle, leaving title editing and text selection untouched.
            if workspaceStyle == .classic || !capture.isTask { captureHandle }
            HStack(alignment: .top, spacing: 9) {
                if capture.isTask {
                    TaskStatusButton(state: state, capture: capture)
                    CaptureTitleField(text: title, fontSize: zoom.fontSize(23, maximum: 28),
                        isFocused: $titleFocused, placeholder: "Name this task")
                        .background(NavigationEditorRegion(target: .detailTitle))
                        .accessibilityIdentifier("detail-title")
                    if workspaceStyle.usesRoundedSurfaces {
                        Image(systemName: "hand.draw").font(.system(size: 12))
                            .foregroundStyle(Palette.muted).frame(width: 32, height: 32)
                            .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                            .accessibilityLabel("Drag saved task")
                            .accessibilityIdentifier("detail-task-caption")
                            .captureDragSource(state: state, capture: capture)
                            .buddyHelp("Drag the saved content into another app")
                    }
                } else {
                    if capture.reminderAt != nil || completedFollowUpHere { followUpCompletion }
                    CaptionTitleEditor(state: state, capture: capture, draft: draft,
                                       fontSize: zoom.fontSize(23, maximum: 28))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("detail-follow-up-title")
                }
            }
            .padding(.vertical, 2)
            .overlay(alignment: .bottom) {
                if capture.isTask && titleFocused {
                    Rectangle().fill(accent.opacity(0.5)).frame(height: 1).allowsHitTesting(false)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(capture.isTask ? "detail-task-heading" : "detail-follow-up-heading")
    }

    private var captureHandle: some View {
        Text(capture.isTask ? (capture.isCompleted ? "Completed task" : "Task") : capture.voiceMetadata != nil ? "Voice caption" : captureTypeLabel(capture.kind))
            .font(.system(size: zoom.fontSize(11, maximum: 12))).foregroundStyle(Palette.muted)
            .padding(.vertical, 3)
            .accessibilityIdentifier(capture.isTask ? "detail-task-caption" : "detail-follow-up-caption")
            .accessibilityHint("Drag the saved content into another app")
            .captureDragSource(state: state, capture: capture)
            .buddyHelp("Drag the saved content into another app")
    }

    private var followUpCompletion: some View {
        Button {
            state.completeFollowUp(capture)
            completedFollowUpHere = capture.reminderAt == nil
        } label: {
            Image(systemName: capture.reminderAt == nil ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 21)).foregroundStyle(capture.reminderAt == nil ? accent : Palette.muted)
                .frame(width: 32, height: 32)
                .background { if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .orb) } }
                .contentShape(workspaceStyle.usesRoundedSurfaces ? AnyShape(Circle()) : AnyShape(Rectangle()))
        }.buttonStyle(.plain).disabled(capture.reminderAt == nil)
            .accessibilityLabel(capture.reminderAt == nil ? "Follow-up completed" : "Complete follow-up")
            .accessibilityHint("Clear this capture's reminder without turning it into a task")
            .accessibilityIdentifier("detail-follow-up-complete")
            .buddyHelp(capture.reminderAt == nil ? "Follow-up completed" : "Complete follow-up")
    }

    private func retainedPreviewAspect(for source: Capture) -> Binding<CGFloat?> {
        // Thumbnail job status can change after the original has decoded; it
        // does not change the original's proportions or invalidate its layout.
        let key = [source.id.uuidString, source.kind.rawValue,
                   source.attachmentRelativePath ?? ""].joined(separator: "|")
        return Binding(get: {
            draft.taskPreviewAspect?.source == key ? draft.taskPreviewAspect?.aspect : nil
        }, set: { aspect in
            guard let aspect, aspect.isFinite, aspect > 0 else { return }
            draft.taskPreviewAspect = (source: key, aspect: aspect)
        })
    }

    @ViewBuilder private func sourceContent(width: CGFloat) -> some View {
        let source = primary
        if source.aiWork?.path != nil {
            VStack(alignment: .leading, spacing: 9) {
                BuddyActionFlow(spacing: 10) {
                    AIWorkApprovalControl(state: state, capture: source)
                    AIWorkHandoffButton(state: state, item: source,
                        version: source.aiWork.flatMap { state.store.aiWorkThreadHistory(for: $0).version(for: source) })
                }.buttonStyle(DaBinActionButtonStyle(compact: true))
                if let approved = source.aiApproval {
                    Text("Approved " + approved.approvedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                AIWorkFilePreview(state: state, item: source,
                    version: source.aiWork.flatMap { state.store.aiWorkThreadHistory(for: $0).version(for: source) },
                    expanded: true, openPreview: {})
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("task-ai-saved-version")
        } else if source.voiceMetadata != nil {
            VoiceCaptionDetailView(state: state, capture: source)
        } else if CaptureCardPreviewPolicy.hasMedia(source) {
            TaskAttachmentPreview(store: state.store, capture: source,
                                  height: workspaceStyle.usesRoundedSurfaces ? min(300, max(132, width * 0.60)) : min(400, max(180, width * 0.65)),
                                  onOpenOriginal: { state.openOriginal(source) },
                                  retainedMediaAspect: retainedPreviewAspect(for: source))
                .id(source.id.uuidString + "-" + String(previewReloadRevision))
                .accessibilityIdentifier("detail-pane-preview")
        } else {
            let text = source.originalText ?? source.originalURL ?? ""
            // A task title is editable content. A reminder-only capture keeps
            // its complete original readable even when its heading matches.
            if !text.isEmpty && (!capture.isTask || source.id != capture.id || (text != capture.title && text != draft.title)) {
                VStack(alignment: .leading, spacing: 10) {
                ClickableWebText(text: showsFullSource ? text : String(text.prefix(4_000))).font(.system(size: zoom.fontSize(14, maximum: 17)))
                    .lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: workspaceStyle.usesRoundedSurfaces ? nil : .infinity, alignment: .leading)
                    .captureCardPadding(style: workspaceStyle, role: .card, classic: 14)
                    .background {
                        if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
                        else { RoundedRectangle(cornerRadius: 12).fill(Palette.soft) }
                    }
                    .accessibilityIdentifier("task-source-text")
                if text.count > 4_000 {
                    HStack {
                        Button(showsFullSource ? "Show less" : "Show full text") { showsFullSource.toggle() }
                            .accessibilityIdentifier("task-source-expand")
                        Button("Copy full text", systemImage: "doc.on.doc") {
                            state.copyCapturesToClipboard([source])
                        }.accessibilityIdentifier("task-source-copy")
                    }.buttonStyle(DaBinActionButtonStyle()).font(.system(size: 12))
                }
                if source.kind == .link {
                    Button("Open link", systemImage: "arrow.up.forward.square") { state.openOriginal(source) }
                        .buttonStyle(DaBinActionButtonStyle()).accessibilityIdentifier("task-source-open-link")
                }
                }
            }
        }
    }

    private func section<Content: View>(_ section: CapturePageSection, symbol: String,
                                       title: String? = nil, summary: String,
                                       @ViewBuilder content: @escaping () -> Content) -> some View {
        TaskOptionalDetails(title: title ?? section.title, symbol: symbol, summary: summary,
            identifier: "detail-section-" + section.rawValue,
            needsAttention: needsAttention(section), preservesContent: true,
            isExpanded: Binding(get: { expanded.contains(section) }, set: { value in
                if value { expanded.insert(section) } else { expanded.remove(section) }
                let destination = value ? section : CapturePageSection.allCases.first(where: { expanded.contains($0) }) ?? .preview
                if currentFocus != destination.focus {
                    localFocusRequest = destination.focus
                    currentFocus = destination.focus
                }
            })) {
                VStack(alignment: .leading, spacing: 10) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail-pane-" + section.rawValue)
            }
            .id("task-" + section.rawValue)
            .workspaceZoomItem(TaskDetailScrollAnchor.section(capture.id, section.rawValue))
    }

    private func needsAttention(_ section: CapturePageSection) -> Bool {
        guard draft.hasUnresolvedValidation else { return false }
        return (section == .task && draft.validationIssue == .planning)
            || (section == .reminder && draft.validationIssue == .reminder)
    }

    private func revealFocus(using proxy: ScrollViewProxy, scroll: Bool = true) {
        titleFocused = capture.isTask && currentFocus == "title"
        let requested = CapturePageSection.from(focus: currentFocus) ?? .preview
        let section = requested == .recap || (requested == .task && !capture.isTask) ? .preview : requested
        if section != .preview && section != .comments { expanded.insert(section) }
        guard scroll else { return }
        let target = titleFocused || section == .preview ? "task-title"
            : section == .comments ? "task-comment-composer" : "task-" + section.rawValue
        // Let the disclosure lay out its controls before revealing the target.
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(target, anchor: .top)
        }
    }

    @ViewBuilder private var recognizedText: some View {
        if !capture.indexedText.isEmpty {
            Text(showsAllRecognizedText ? capture.indexedText : String(capture.indexedText.prefix(2_000))).font(.system(size: 14)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("recognized-text-body")
            if capture.indexedText.count > 2_000 {
                Button(showsAllRecognizedText ? "Show less" : "Show all text") { showsAllRecognizedText.toggle() }
                    .buttonStyle(DaBinActionButtonStyle()).accessibilityIdentifier("recognized-text-toggle")
            }
            Button(copiedText ? "Copied" : "Copy text", systemImage: "doc.on.doc") {
                if AppClipboard.writeString(capture.indexedText) { copiedText = true }
                else { state.reportFailure("Searchable text could not be copied.") }
            }.buttonStyle(DaBinActionButtonStyle()).accessibilityIdentifier("recognized-text-copy")
        } else {
            Text(capture.contentIndexState == "indexing" ? "Recognizing text on this Mac…" : "No readable text found")
                .font(.system(size: 12)).foregroundStyle(Palette.muted)
        }
        if let message = capture.contentIndexError {
            Text(message).font(.system(size: 12)).foregroundStyle(Palette.muted)
        }
        if state.contentIndex != nil && capture.contentIndexCanRetry {
            Button("Try text recognition again") { state.retryContentIndex(capture) }
                .buttonStyle(DaBinActionButtonStyle())
        }
    }
}
