import SwiftUI

/// Shared artwork for completion buttons. The owning button keeps its saved
/// task action, keyboard focus and accessibility identity; this view holds no
/// optimistic state, so a failed save cannot display a completed task.
struct TaskCompletionSwitchLabel: View {
    let isCompleted: Bool
    var showsActionLabel = false
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private let completedGreen = Color(red: 0.13, green: 0.51, blue: 0.28)

    var body: some View {
        Group {
            if workspaceStyle == .bubble && showsActionLabel {
                // Measure both states so the hit target stays put when the task changes.
                ZStack {
                    Label("Complete", systemImage: "circle").opacity(isCompleted ? 0 : 1)
                    Label("Completed", systemImage: "checkmark.circle.fill").opacity(isCompleted ? 1 : 0)
                }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isCompleted ? Palette.completed : Palette.foreground)
                    .padding(.horizontal, 9).frame(minHeight: 32)
                    .background(DaBinBubbleSurface(tint: isCompleted ? completedGreen : accent, role: .control))
            } else {
                switchArtwork
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: isCompleted)
        .fixedSize()
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    private var switchArtwork: some View {
        ZStack {
            if workspaceStyle == .bubble {
                DaBinBubbleSurface(tint: isCompleted ? completedGreen : accent, role: .orb)
                Image(systemName: isCompleted ? "checkmark" : "circle")
                    .font(.system(size: isCompleted ? 13 : 10, weight: .semibold))
                    .foregroundStyle(isCompleted ? Palette.foreground : Palette.muted)
            } else {
                Capsule()
                    .fill(isCompleted ? completedGreen : Palette.muted.opacity(0.55))
                Capsule()
                    .fill(isCompleted ? completedGreen : Palette.soft)
                    .padding(contrast == .increased ? 2 : 1)
                ZStack {
                    Circle().fill(.white)
                        .shadow(color: .black.opacity(0.16), radius: 1.5, x: 0, y: 1)
                    Image(systemName: "xmark")
                        .foregroundStyle(Color(white: 0.38))
                        .opacity(isCompleted ? 0 : 1)
                    Image(systemName: "checkmark")
                        .foregroundStyle(completedGreen)
                        .opacity(isCompleted ? 1 : 0)
                }
                .font(.system(size: 10, weight: .bold))
                .frame(width: 20, height: 20)
                .offset(x: (isCompleted ? 1 : -1) * (workspaceStyle.usesOrbitBehavior ? 7 : 10))
            }
        }
        .frame(width: workspaceStyle == .bubble ? 26 : workspaceStyle.usesOrbitBehavior ? 37 : 46, height: workspaceStyle.usesOrbitBehavior ? 24 : 26)
        .transaction { transaction in
            // Project lists suppress layout animation. Allow only this fixed
            // artwork to animate its saved state, without animating the list.
            transaction.disablesAnimations = reduceMotion
            if reduceMotion { transaction.animation = nil }
        }
        .frame(width: workspaceStyle == .bubble ? 32 : workspaceStyle.usesOrbitBehavior ? 41 : 50, height: 32)
    }
}
