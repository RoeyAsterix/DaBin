import AppKit
import SwiftUI

extension View {
    /// One attachment destination per task surface. The passive background
    /// locates native editors without taking clicks or starting a drag itself.
    @MainActor
    func taskAttachmentDropTarget(state: AppState, task: Capture, cornerRadius: CGFloat = 12) -> some View {
        modifier(TaskAttachmentDropModifier(state: state, task: task, cornerRadius: cornerRadius))
    }
}

@MainActor
struct TaskAttachmentMenu: View {
    @ObservedObject var state: AppState
    let capture: Capture

    var body: some View {
        let tasks = state.store.attachmentMenuTasks
        DaBinMenu(.taskChoice) {
            ForEach(tasks) { task in
                DaBinMenuAction(task.title + " · " + (task.projectName ?? "Unfiled"), systemImage: "paperclip") {
                    guard !task.isCompleted else {
                        state.reportFailure("This task was completed. Choose an open task.")
                        return
                    }
                    do {
                        try state.store.attachCapture(capture, to: task)
                        state.status = AppStatusMessage(text: "Attached to \(task.title).", severity: .success)
                    } catch { state.reportFailure(error.localizedDescription) }
                }
                .accessibilityIdentifier("task-attachment-destination-" + capture.id.uuidString + "-" + task.id.uuidString)
            }
        } label: { Label("Attach to task", systemImage: "paperclip") }
            .disabled(tasks.isEmpty)
    }
}

@MainActor
enum TaskAttachmentDropPolicy {
    // Keep internal identities explicit without broadening unrelated shelf
    // intake, which also uses TaskAttachmentTypes for public file/text types.
    static let acceptedTypeIdentifiers = [ExplorerTransfer.captureType] + TaskAttachmentTypes.identifiers

    /// Drop routing follows the pointer, not whichever editor still owns focus.
    /// Native text fields retain their normal text/file-drop behavior.
    static func isOverEditableText(at windowPoint: NSPoint, in root: NSView) -> Bool {
        guard !root.isHiddenOrHasHiddenAncestor,
              root.bounds.intersection(root.visibleRect).contains(root.convert(windowPoint, from: nil)) else { return false }
        if let text = root as? NSTextView, text.isEditable { return true }
        if let field = root as? NSTextField, field.isEditable && field.isEnabled { return true }
        return root.subviews.contains { isOverEditableText(at: windowPoint, in: $0) }
    }
}

@MainActor
private final class TaskAttachmentDropFeedback: ObservableObject {
    @Published private(set) var isTargeted = false
    weak var region: TaskAttachmentDropRegionView?

    func setTargeted(_ value: Bool) {
        if isTargeted != value { isTargeted = value }
    }

    func acceptsLocation(_ location: CGPoint) -> Bool {
        guard let region, let window = region.window,
              window.attachedSheet == nil, !region.isHiddenOrHasHiddenAncestor,
              region.bounds.intersection(region.visibleRect).contains(location) else { return false }
        guard let root = window.contentView else { return false }
        return !TaskAttachmentDropPolicy.isOverEditableText(at: region.convert(location, to: nil), in: root)
    }
}

@MainActor
private final class TaskAttachmentDropRegionView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private struct TaskAttachmentDropRegion: NSViewRepresentable {
    let feedback: TaskAttachmentDropFeedback
    func makeNSView(context: Context) -> TaskAttachmentDropRegionView {
        let view = TaskAttachmentDropRegionView()
        view.setAccessibilityElement(false)
        feedback.region = view
        return view
    }
    func updateNSView(_ view: TaskAttachmentDropRegionView, context: Context) { feedback.region = view }
}

@MainActor
private struct TaskAttachmentDropModifier: ViewModifier {
    @ObservedObject var state: AppState
    @ObservedObject var task: Capture
    let cornerRadius: CGFloat
    @Environment(\.daBinAccent) private var accent
    @StateObject private var feedback = TaskAttachmentDropFeedback()

    func body(content: Content) -> some View {
        let enabled = state.canReceiveTaskAttachments(to: task)
        content
            .background {
                if task.isTask { TaskAttachmentDropRegion(feedback: feedback) }
            }
            .onDrop(of: enabled ? TaskAttachmentDropPolicy.acceptedTypeIdentifiers : [],
                    delegate: TaskAttachmentDropDelegate(state: state, task: task, feedback: feedback))
            .overlay(alignment: .topTrailing) {
                if enabled && feedback.isTargeted {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(accent.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(accent, lineWidth: 2))
                        .overlay(alignment: .topTrailing) {
                            Label("Attach to task", systemImage: "paperclip")
                                .font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .foregroundStyle(accent).background(Palette.surface, in: Capsule())
                                .padding(8)
                        }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onChange(of: enabled) { _, value in if !value { feedback.setTargeted(false) } }
            .onDisappear { feedback.setTargeted(false) }
    }
}

@MainActor
private struct TaskAttachmentDropDelegate: DropDelegate {
    let state: AppState
    let task: Capture
    let feedback: TaskAttachmentDropFeedback

    func validateDrop(info: DropInfo) -> Bool {
        state.canReceiveTaskAttachments(to: task)
            && info.hasItemsConforming(to: TaskAttachmentDropPolicy.acceptedTypeIdentifiers)
            && feedback.acceptsLocation(info.location)
    }

    func dropEntered(info: DropInfo) { feedback.setTargeted(validateDrop(info: info)) }
    func dropExited(info: DropInfo) { feedback.setTargeted(false) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let accepted = validateDrop(info: info)
        feedback.setTargeted(accepted)
        return DropProposal(operation: accepted ? .copy : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { feedback.setTargeted(false) }
        guard validateDrop(info: info) else { return false }
        return state.receiveTaskAttachments(info.itemProviders(for: TaskAttachmentDropPolicy.acceptedTypeIdentifiers), to: task)
    }
}
