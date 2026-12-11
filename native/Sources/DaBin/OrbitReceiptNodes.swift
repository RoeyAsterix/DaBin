import SwiftUI

/// A compact, readable brief shared by project files and their saved history.
/// Only short text is measured twice; longer prompts expand on explicit request.
@MainActor struct OrbitPromptCard: View {
    let prompt: String
    let source: String
    let tint: Color
    let identifier: String
    var title = "Your prompt"
    var receipt: String? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = text.prefix(360)
        let hasMore = prefix.endIndex != text.endIndex
        let display = expanded ? prompt : !hasMore ? text : String(prefix) + "…"
        let message = Text(verbatim: display).daBinFont(14).foregroundStyle(Palette.foreground).lineSpacing(3)
        let clipsLines = !hasMore && visibleHeight > 0 && fullHeight > visibleHeight + 0.5
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label(title, systemImage: "text.bubble").daBinFont(11, weight: .semibold)
                    .foregroundStyle(tint).lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: source).daBinFont(10, weight: .medium).foregroundStyle(Palette.muted)
                    .lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Palette.surface.opacity(0.65), in: Capsule())
            }
            if text.isEmpty {
                Text("No producing prompt was saved for this exchange.")
                    .daBinFont(13).foregroundStyle(Palette.muted)
            } else {
                message.lineLimit(expanded ? nil : 3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { visibleHeight = $0 }
                    .background(alignment: .topLeading) {
                        if !hasMore && !expanded {
                            message.fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullHeight = $0 }
                                .hidden().accessibilityHidden(true)
                        }
                    }
                    .accessibilityIdentifier(identifier + "-text")
                    // Selectable native text can retain its old accessibility
                    // value after an excerpt changes. Refresh only the text
                    // layer, preserving the prompt and selected file's state.
                    .id(expanded)
                if hasMore || clipsLines || expanded {
                    Button(expanded ? "Show less" : "Read more") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
                    }
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier(identifier + "-expand")
                }
            }
            if let receipt {
                Text(verbatim: receipt).daBinFont(11).foregroundStyle(Palette.muted)
            }
        }
        .padding(11).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(scheme == .dark ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(tint.opacity(0.22), lineWidth: 0.7).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

@MainActor struct OrbitReceiptNodes<Output: View>: View {
    let state: AppState
    @ObservedObject var capture: Capture
    let work: AIWorkMetadata
    let tint: Color
    var unframedOutput = false
    var showsPrompt = true
    var showsLinkedTask = true
    @ViewBuilder let output: Output

    var body: some View {
        let group = "orbit-receipt-" + capture.id.uuidString
        let hasPrompt = showsPrompt && work.cardPrompt != nil
        OrbitConnectedThread(id: group, tint: tint, enabled: hasPrompt) {
        VStack(alignment: .leading, spacing: 10) {
            if hasPrompt {
                OrbitPromptCard(prompt: work.prompt, source: work.source, tint: tint,
                                identifier: "orbit-receipt-prompt-" + capture.id.uuidString)
                    .id(capture.id)
                    .orbitThreadEndpoint(group: group, id: "prompt", role: .prompt)
            }
            outputNode.orbitThreadEndpoint(group: group, id: "file", role: .output)
            if showsLinkedTask, let task = OrbitReceiptLinkedTask.task(for: capture, in: state) {
                OrbitReceiptLinkedTask(state: state, capture: capture, tint: tint)
                    .orbitThreadEndpoint(group: group, id: "task-" + task.id.uuidString, role: .output)
            }
        }
        }
    }

    private var outputNode: some View {
        output.padding(unframedOutput ? 0 : 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(unframedOutput ? 0 : 0.075), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

}

/// The same linked task can sit in a card's toolbar or in its connected receipt.
@MainActor struct OrbitReceiptLinkedTask: View {
    let state: AppState
    @ObservedObject var capture: Capture
    let tint: Color

    var body: some View {
        if let task = Self.task(for: capture, in: state) {
            Button { state.openCaptureDetails(task.id, focus: "task") } label: {
                Label(task.title, systemImage: task.isCompleted ? "checkmark.circle.fill" : "checklist")
                    .font(.caption.weight(.medium)).lineLimit(2)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(tint.opacity(0.13), in: Capsule())
            }.buttonStyle(.plain)
                .accessibilityLabel("Open linked task " + task.title)
                .accessibilityIdentifier("orbit-receipt-task-" + task.id.uuidString)
        }
    }

    static func task(for capture: Capture, in state: AppState) -> Capture? {
        if capture.isTask { return capture }
        guard let id = capture.parentTaskID, let task = state.store.currentCapture(id: id),
              task.isTask, task.deletedAt == nil else { return nil }
        return task
    }
}


/// Every message and approval is read from the selected receipt. The same
/// verified renderer used by its conversation supplies the file and its status.
@MainActor struct OrbitProjectReceiptInspector: View {
    let state: AppState
    @ObservedObject var capture: Capture
    let work: AIWorkMetadata
    let previewHeight: CGFloat

    var body: some View {
        let version = state.store.aiWorkThreadHistory(for: work).version(for: capture)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(verbatim: work.source)
                if let version { Text("Version \(version)") }
                Spacer(minLength: 4)
                Button { state.openAIWorkThread(capture.id) } label: {
                    Label("Open thread", systemImage: "bubble.left.and.text.bubble.right")
                }.buttonStyle(.link)
            }.font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
            if !work.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                OrbitPromptCard(prompt: work.prompt, source: work.source,
                    tint: ThemeSettings.accentColor(for: state.workspace.projectColorHex(for: capture.projectName)
                        ?? WorkspaceStore.defaultProjectColorHex),
                    identifier: "orbit-inspector-prompt-" + capture.id.uuidString)
                    .id(capture.id)
            }
            if let approval = capture.aiApproval {
                VStack(alignment: .leading, spacing: 3) {
                    AIWorkApprovalBadge(state: state, displayed: capture, approved: capture)
                    if let reason = approval.reason {
                        Text(verbatim: reason).font(.callout).textSelection(.enabled)
                            .accessibilityIdentifier("orbit-inspector-approval-reason-" + capture.id.uuidString)
                    }
                }
            }
            if AIWorkFileRetention(capture: capture).isFileOutput {
                AIWorkFilePreview(state: state, item: capture, version: version, expanded: true,
                                  openPreview: { state.openAIWorkThread(capture.id) },
                                  maximumMediaHeight: previewHeight)
                    .captureDragSource(state: state, capture: capture)
            }
            if let reply = work.assistantReply, !reply.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recorded reply").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                    AIWorkMessageText(text: reply, style: .reply)
                }.accessibilityElement(children: .contain)
                    .accessibilityIdentifier("orbit-inspector-reply-" + capture.id.uuidString)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-inspector-receipt-" + capture.id.uuidString)
    }
}
