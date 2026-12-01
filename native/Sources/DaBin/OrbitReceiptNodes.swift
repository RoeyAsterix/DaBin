import SwiftUI

/// The connection occupies its own gutter; text and hit targets stay inside the nodes.
struct OrbitLiquidBridge: View {
    let tint: Color
    var spread: CGFloat = 0.32

    private struct Neck: Shape {
        var spread: CGFloat
        var animatableData: CGFloat { get { spread } set { spread = newValue } }

        func path(in rect: CGRect) -> Path {
            let left = rect.width * 0.5 * (1 - spread), right = rect.width - left
            var path = Path()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: rect.width, y: 0))
            path.addCurve(to: CGPoint(x: rect.width, y: rect.height),
                          control1: CGPoint(x: right, y: 0), control2: CGPoint(x: right, y: rect.height))
            path.addLine(to: CGPoint(x: 0, y: rect.height))
            path.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: left, y: rect.height),
                          control2: CGPoint(x: left, y: 0))
            path.closeSubpath()
            return path
        }
    }

    var body: some View {
        Neck(spread: spread)
            .fill(LinearGradient(colors: [tint.opacity(0.46), tint.opacity(0.28)], startPoint: .top, endPoint: .bottom))
            .overlay(Neck(spread: spread).stroke(tint.opacity(0.28), lineWidth: 0.7))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

@MainActor struct OrbitReceiptNodes<Output: View>: View {
    let state: AppState
    @ObservedObject var capture: Capture
    let work: AIWorkMetadata
    let tint: Color
    var previewFirst = false
    var showsPrompt = true
    @ViewBuilder let output: Output
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var readingPrompt = false

    var body: some View {
        let group = "orbit-receipt-" + capture.id.uuidString
        let hasPrompt = showsPrompt && work.cardPrompt != nil
        OrbitConnectedThread(id: group, tint: tint, enabled: hasPrompt) {
        VStack(alignment: .leading, spacing: 10) {
            if previewFirst { outputNode.orbitThreadEndpoint(group: group, id: "file", role: .output) }
            if showsPrompt, let prompt = work.cardPrompt {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { readingPrompt.toggle() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "bubble.left.and.text.bubble.right")
                            Text("Prompt").fontWeight(.semibold)
                            Text(verbatim: work.source).lineLimit(1)
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.down").rotationEffect(.degrees(readingPrompt ? 180 : 0))
                        }.font(.caption).foregroundStyle(Palette.muted)
                        Text(verbatim: readingPrompt ? work.prompt : prompt)
                            .font(.callout).lineLimit(readingPrompt ? 8 : previewFirst ? 1 : 2).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain).accessibilityLabel("Producing prompt, " + prompt)
                .accessibilityValue(readingPrompt ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("orbit-receipt-prompt-" + capture.id.uuidString)
                .orbitThreadEndpoint(group: group, id: "prompt", role: .prompt)
            }
            if !previewFirst { outputNode.orbitThreadEndpoint(group: group, id: "file", role: .output) }
            if let task = linkedTask {
                Button { state.openCaptureDetails(task.id, focus: "task") } label: {
                    Label(task.title, systemImage: task.isCompleted ? "checkmark.circle.fill" : "checklist")
                        .font(.caption.weight(.medium)).lineLimit(2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(tint.opacity(0.13), in: Capsule())
                }.buttonStyle(.plain)
                    .accessibilityLabel("Open linked task " + task.title)
                    .accessibilityIdentifier("orbit-receipt-task-" + task.id.uuidString)
                    .orbitThreadEndpoint(group: group, id: "task-" + task.id.uuidString, role: .output)
            }
        }
        }
    }

    private var outputNode: some View {
        output.padding(previewFirst ? 0 : 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(previewFirst ? 0 : 0.075), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var linkedTask: Capture? {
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
            if !work.prompt.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Producing prompt").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                    AIWorkMessageText(text: work.prompt, style: .producingPrompt)
                }.accessibilityElement(children: .contain)
                    .accessibilityIdentifier("orbit-inspector-prompt-" + capture.id.uuidString)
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
