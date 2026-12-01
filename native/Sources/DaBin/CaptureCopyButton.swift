import SwiftUI

@MainActor
struct CaptureCopyButton: View {
    @Environment(\.daBinAccent) private var accent
    @Environment(\.unifiedTaskActionControls) private var unifiedControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Used only to dispatch the copy action. Listening to the entire archive
    // here invalidates every retained copy button whenever any capture arrives.
    let state: AppState
    let captures: [Capture]
    var compact = false
    var showsTitle = false

    @State private var copied = false
    @State private var feedbackGeneration = 0

    static func captureDescription(for captures: [Capture]) -> String {
        if captures.count == 1 {
            let title = captures[0].title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? "capture" : title
        }
        return "\(captures.count) captured items"
    }

    static func accessibilityIdentifier(for captures: [Capture]) -> String {
        if captures.count == 1 {
            return "capture-copy-\(captures[0].id.uuidString)"
        }
        return "capture-copy-batch-\(captures[0].id.uuidString)"
    }

    static func accessibilityLabel(for captures: [Capture], copied: Bool) -> String {
        let description = captureDescription(for: captures)
        return copied ? "Copied \(description)" : "Copy \(description) to clipboard"
    }

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if showsTitle { Text(copied ? "Copied" : "Copy") }
            }
                .font(unifiedControls ? nil : .system(size: compact ? 11 : 12, weight: .medium))
                .padding(.horizontal, unifiedControls ? 0 : showsTitle ? 8 : 0)
                .frame(minWidth: unifiedControls ? nil : 32, minHeight: unifiedControls ? nil : 32)
                .background {
                    if !unifiedControls {
                        RoundedRectangle(cornerRadius: compact ? 6 : 7, style: .continuous)
                            .fill(accent.opacity(copied ? 0.2 : 0.11))
                    }
                }
                .contentShape(Rectangle())
        }
        .taskActionButtonStyle(unified: unifiedControls, iconOnly: !showsTitle)
        .foregroundStyle(accent)
        .buddyHelp(copied ? "Copied" : "Copy to clipboard")
        .accessibilityLabel(Self.accessibilityLabel(for: captures, copied: copied))
        .accessibilityHint("Copies the captured content from DaBin's local archive")
        .accessibilityValue(copied ? "Copied" : "Ready")
        .accessibilityIdentifier(Self.accessibilityIdentifier(for: captures))
    }

    private func copy() {
        guard state.copyCapturesToClipboard(captures) else { return }
        feedbackGeneration &+= 1
        let generation = feedbackGeneration
        if reduceMotion {
            copied = true
        } else {
            withAnimation(.easeOut(duration: 0.14)) { copied = true }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.25))
            guard generation == feedbackGeneration else { return }
            if reduceMotion {
                copied = false
            } else {
                withAnimation(.easeIn(duration: 0.14)) { copied = false }
            }
        }
    }
}
