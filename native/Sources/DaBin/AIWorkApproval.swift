import SwiftUI

/// A user's decision about one immutable capture. It is never supplied by an imported receipt.
struct AIWorkApproval: Codable, Hashable, Sendable {
    let approvedAt: Date
    let reason: String?

    init(at date: Date = Date(), reason: String = "") {
        approvedAt = date
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reason = text.isEmpty ? nil : text
    }

    var isValid: Bool { approvedAt.timeIntervalSinceReferenceDate.isFinite && (reason?.count ?? 0) <= 2_000 }
}

extension AIWorkMetadata {
    var canApproveVersion: Bool {
        operation != "deleted" && (source == "Codex" ? isCodexDeliverable : path != nil || sourceDeliverableURL != nil)
    }
}

/// Approval belongs to the user's decision. Retention belongs to the recorded
/// bytes, and is deliberately derived without consulting a mutable source file.
enum AIWorkFileRetention: Equatable, Sendable {
    case notAFile, referenceOnly, savedCopy(OriginalVerification), unavailable

    @MainActor init(capture: Capture) {
        guard let work = capture.aiWork else { self = .notAFile; return }
        // A Figma editor URL is navigation context even on a saved link or
        // prompt-only exchange. Only output/attachment evidence denotes a file.
        guard work.path != nil || work.outputID != nil || work.snapshotSHA256 != nil
                || capture.attachmentRelativePath != nil else { self = .notAFile; return }
        guard work.isValid else { self = .unavailable; return }
        guard let digest = work.snapshotSHA256 else { self = .referenceOnly; return }
        guard capture.attachmentRelativePath != nil,
              let size = capture.byteCount, size >= 0, size <= Int64(AIWorkReceipt.maximumBytes),
              capture.originalFilename?.isEmpty == false else { self = .unavailable; return }
        self = .savedCopy(OriginalVerification(byteCount: size, sha256: digest))
    }

    var expectedVerification: OriginalVerification? {
        if case .savedCopy(let expected) = self { return expected }
        return nil
    }

    var hasSavedCopy: Bool { expectedVerification != nil }
    var isFileOutput: Bool { self != .notAFile }

    var label: String {
        switch self {
        case .notAFile: return "Saved conversation"
        case .referenceOnly: return "Reference only"
        case .savedCopy: return "Saved copy"
        case .unavailable: return "Saved copy unavailable"
        }
    }

    var detail: String {
        switch self {
        case .notAFile: return "The recorded conversation is saved in DaBin."
        case .referenceOnly: return "The exact file from this exchange was not retained. Its prompt and file reference are saved."
        case .savedCopy: return "DaBin retains this exchange's file and checks its contents before opening or exporting it."
        case .unavailable: return "The saved file is missing or could not be verified. Its prompt, history and approval remain available."
        }
    }

    func afterVerification(_ available: Bool?) -> Self {
        hasSavedCopy && available == false ? .unavailable : self
    }
}

/// Reuses the preview's read result. Rendering a card never adds another file hash.
@MainActor struct AIWorkRetentionLabel: View {
    @ObservedObject var capture: Capture
    var verified: Bool?
    var showsExplanation = false

    var body: some View {
        let retention = AIWorkFileRetention(capture: capture).afterVerification(verified)
        let checking = retention.hasSavedCopy && verified == nil
        if retention != .notAFile {
            VStack(alignment: .leading, spacing: 3) {
                Label(checking ? "Checking saved copy…" : retention.label,
                      systemImage: retention.hasSavedCopy ? "doc.badge.checkmark" : "doc.badge.ellipsis")
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if showsExplanation {
                    Text(checking ? "Verifying the retained file for this exchange." : retention.detail)
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(Palette.muted)
            .accessibilityIdentifier("ai-file-retention-" + capture.id.uuidString)
            .help(retention.detail)
        }
    }
}

@MainActor struct AIWorkApprovalControl: View {
    let state: AppState
    @ObservedObject var capture: Capture
    var showsButtonBorder = false
    @Environment(\.unifiedTaskActionControls) private var unifiedControls
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing = false
    @State private var original: AIWorkApproval?
    @State private var reason = ""
    @State private var error: String?
    @State private var retentionVerified: Bool?

    var body: some View {
        if capture.aiWork?.canApproveVersion == true {
            styledDecision
                .accessibilityIdentifier("ai-version-approval-" + capture.id.uuidString)
                .popover(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(original == nil ? "Approve this version" : "Version approval").font(.headline)
                    AIWorkRetentionLabel(capture: capture, verified: retentionVerified, showsExplanation: true)
                    if let original {
                        Text(original.approvedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Reason (optional)", text: $reason, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("ai-approval-reason")
                    if let error { Text(error).font(.caption).foregroundStyle(Palette.task) }
                    if unifiedControls { approvalActions.buttonStyle(DaBinActionButtonStyle(compact: true)) }
                    else { approvalActions }
                }.padding(14).frame(width: 320)
                    .task {
                        guard let file = AIWorkConversationFile(store: state.store, item: capture) else {
                            retentionVerified = false
                            return
                        }
                        let available = await AIWorkConversationRenderer.shared.hasVerifiedContents(for: file)
                        guard !Task.isCancelled else { return }
                        retentionVerified = available
                    }
            }
        }
    }

    private var approvalActions: some View {
        HStack {
            if original != nil {
                Button("Remove approval", role: .destructive) { commit(nil) }
                    .accessibilityIdentifier("ai-approval-remove")
            }
            Spacer()
            Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
            Button(original == nil ? "Approve" : "Save") {
                commit(AIWorkApproval(at: original?.approvedAt ?? Date(), reason: reason))
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("ai-approval-save")
        }
    }

    private var isApproved: Bool { capture.aiApproval != nil }
    private var showsControlFace: Bool { unifiedControls || showsButtonBorder }

    @ViewBuilder private var styledDecision: some View {
        if unifiedControls {
            decisionButton
                .buttonStyle(DaBinActionButtonStyle(selected: isApproved, compact: true))
                .environment(\.daBinAccent, isApproved ? Palette.completed : accent)
        } else if showsButtonBorder {
            decisionButton.buttonStyle(.bordered)
                .tint(isApproved ? Palette.completed : nil)
        } else {
            decisionButton.buttonStyle(.plain).font(.caption)
        }
    }

    private var decisionButton: some View {
        Button {
            original = capture.aiApproval
            reason = original?.reason ?? ""
            error = nil
            retentionVerified = nil
            editing = true
        } label: {
            // Measure both labels so confirming a version cannot move adjacent commands.
            ZStack {
                Label("Approve", systemImage: "checkmark.seal").opacity(isApproved ? 0 : 1)
                Label("Approved", systemImage: "checkmark.seal.fill").opacity(isApproved ? 1 : 0)
            }
            .fontWeight(.medium)
            .foregroundStyle(isApproved ? Palette.completed : (showsControlFace ? Palette.foreground : accent))
        }
        .accessibilityLabel(isApproved ? "Approved" : "Approve")
        .accessibilityHint(isApproved ? "Edit or remove approval for this version" : "Review and approve this version")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isApproved)
    }

    private func commit(_ approval: AIWorkApproval?) {
        do {
            try state.saveProjectApproval(approval, for: capture, replacing: original)
            editing = false
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor struct AIWorkApprovalBadge: View {
    let state: AppState
    let displayed: Capture
    let approved: Capture
    var compactControl = false

    var body: some View {
        Button {
            state.openAIWorkThread(approved.id)
        } label: {
            Label(displayed.id == approved.id ? "Approved" : "Approved revision", systemImage: "checkmark.seal.fill")
                .foregroundStyle(Palette.completed)
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .labelStyle(CardActionLabelStyle(iconOnly: compactControl))
        .buttonStyle(DaBinActionButtonStyle(iconOnly: compactControl, compact: true))
        .foregroundStyle(Palette.completed)
        .accessibilityLabel(displayed.id == approved.id ? "Approved" : "Approved revision")
        .buddyHelp("Open the approved revision")
        .accessibilityHint("Open the approved revision")
        .accessibilityIdentifier("ai-approved-version-" + approved.id.uuidString)
    }
}
