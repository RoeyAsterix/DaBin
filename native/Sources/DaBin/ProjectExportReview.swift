import AppKit
import SwiftUI

struct ExportReviewRow: Identifiable, Sendable {
    let id: String
    let title: String
    let filename: String
    let detail: String
    let approval: String?
    let problem: String?
}

struct ProjectExportPreparation: Sendable {
    let document: ProjectWorkspaceExportDocument
    let rows: [ExportReviewRow]
    var isReady: Bool { !rows.isEmpty && rows.allSatisfy { $0.problem == nil } }
}

/// The user's selected files and their private byte snapshots travel together.
struct ReviewedFileExport: Sendable {
    let entries: [ShelfExportEntry]
    let snapshots: [OutgoingFileSnapshot]
    let rows: [ExportReviewRow]
}

/// Export review is hosted by AppKit rather than the board's SwiftUI tree.
/// Capture its appearance at the command boundary so the review keeps the user's
/// active theme, accent, text size and light/dark mode instead of assuming defaults.
struct ExportReviewAppearance: ViewModifier {
    var workspaceStyle: WorkspaceStyle = EnvironmentValues().daBinWorkspaceStyle
    var accent: Color = ThemeSettings.accentColor(for: ThemeSettings.defaultHex)
    var colorScheme: ColorScheme = .light
    var textSize: DaBinTextSize = .standard

    func body(content: Content) -> some View {
        content.environment(\.daBinWorkspaceStyle, workspaceStyle)
            .environment(\.daBinAccent, accent)
            .environment(\.colorScheme, colorScheme)
            .daBinTextSize(textSize)
    }
}

@MainActor enum ProjectExportReview {
    typealias ReviewDocument = @MainActor (ProjectWorkspaceExportDocument) async throws -> ProjectWorkspaceExportDocument?

    private static func presentingWorkspace() -> NSWindow? {
        // Accessibility can invoke Export without making the nonactivating
        // workspace key. Never attach its review to a robot, menu or save panel.
        if let workspace = NSApp.keyWindow as? DailyCapturePanel, workspace.isVisible { return workspace }
        // orderedWindows is the scripting list and omits panels such as the workspace.
        return NSApp.windows.first { $0 is DailyCapturePanel && $0.isVisible }
    }

    static func present(_ document: ProjectWorkspaceExportDocument, appearance: ExportReviewAppearance? = nil) async throws -> ProjectWorkspaceExportDocument? {
        let appearance = appearance ?? ExportReviewAppearance()
        let parent = presentingWorkspace()
        let prepared = try await ProjectWorkspaceExport.prepareForReview(document)
        try Task.checkCancellation()
        let summary = document.scope.title + " · " + (document.project ?? "Across projects")
        let accepted = try await confirm(parent: parent, title: "Review export", scope: summary,
            rows: prepared.rows, brief: prepared.document.summary,
            includedDetails: "Includes each listed file, Project.md and a manifest with the selected task and capture details.", appearance: appearance)
        return accepted ? prepared.document : nil
    }

    static func files(_ entries: [ShelfExportEntry], scope: String, appearance: ExportReviewAppearance? = nil) async throws -> ReviewedFileExport? {
        let appearance = appearance ?? ExportReviewAppearance()
        let parent = presentingWorkspace()
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            var staged: [ShelfExportEntry] = []
            var snapshots: [OutgoingFileSnapshot] = []
            var rows: [ExportReviewRow] = []
            for (index, entry) in entries.enumerated() {
                try Task.checkCancellation()
                var problem: String?
                do {
                    try Task.checkCancellation()
                    if let source = entry.source {
                        let expected = try entry.expected ?? OriginalFileStorage.verify(source)
                        try Task.checkCancellation()
                        let snapshot = try OutgoingFileSnapshot.prepare(source: source, filename: entry.name, expected: expected)
                        snapshots.append(snapshot)
                        staged.append(ShelfExportEntry(name: entry.name, source: snapshot.url, text: nil, expected: expected))
                    } else { staged.append(entry) }
                } catch is CancellationError { throw CancellationError() }
                catch { problem = "Saved copy unavailable. " + error.localizedDescription }
                rows.append(ExportReviewRow(id: String(index), title: entry.name, filename: entry.name,
                    detail: entry.source == nil ? "Saved text" : "Saved copy", approval: nil, problem: problem))
            }
            return ReviewedFileExport(entries: staged, snapshots: snapshots, rows: rows)
        }
        let prepared = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        let brief = ([scope, ""] + prepared.rows.map { $0.filename + " — " + ($0.problem ?? $0.detail) }).joined(separator: "\n")
        let accepted = try await confirm(parent: parent, title: "Review export", scope: scope,
            rows: prepared.rows, brief: brief, includedDetails: "The ZIP includes exactly the files listed here.", appearance: appearance)
        return accepted ? prepared : nil
    }

    static func confirm(parent: NSWindow?, title: String, scope: String,
                        rows: [ExportReviewRow], brief: String, includedDetails: String,
                        appearance: ExportReviewAppearance? = nil) async throws -> Bool {
        let appearance = appearance ?? ExportReviewAppearance()
        try Task.checkCancellation()
        guard let parent, parent.isVisible, parent.attachedSheet == nil else {
            throw ShelfExportError.failed("Open the workspace and close its current dialog to review this export.")
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 500),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = title
        panel.appearance = NSAppearance(named: appearance.colorScheme == .dark ? .darkAqua : .aqua)
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 360, height: 340)
        panel.contentView = NSHostingView(rootView: ExportReviewContent(title: title, scope: scope,
            rows: rows, brief: brief, includedDetails: includedDetails, copy: { try WorkspaceClipboard.write($0) },
            finish: { accepted in parent.endSheet(panel, returnCode: accepted ? .OK : .cancel) }).modifier(appearance))
        let cancellation = ReviewSheetCancellation(parent: parent, panel: panel)
        defer { panel.contentView = nil }
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            let result: Bool = await withCheckedContinuation { continuation in
                parent.beginSheet(panel) { response in
                    panel.contentView = nil
                    panel.close()
                    continuation.resume(returning: response == .OK)
                }
            }
            try Task.checkCancellation()
            return result
        }, onCancel: {
            Task { @MainActor in cancellation.cancel() }
        })
    }
}

/// A cancellation belongs only to its own sheet; a later dialog is never closed.
@MainActor private final class ReviewSheetCancellation {
    private weak var parent: NSWindow?
    private weak var panel: NSWindow?
    init(parent: NSWindow, panel: NSWindow) { self.parent = parent; self.panel = panel }
    func cancel() {
        guard let parent, let panel, parent.attachedSheet === panel else { return }
        parent.endSheet(panel, returnCode: .cancel)
    }
}

@MainActor struct ExportReviewContent: View {
    let title: String
    let scope: String
    let rows: [ExportReviewRow]
    let brief: String
    let includedDetails: String
    let copy: (String) throws -> Void
    let finish: (Bool) -> Void
    @State private var copied = false
    @State private var error: String?
    private var ready: Bool { !rows.isEmpty && rows.allSatisfy { $0.problem == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            Text(scope).font(.callout).foregroundStyle(Palette.muted)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title).font(.headline).textSelection(.enabled)
                            Text(row.filename).font(.caption).foregroundStyle(Palette.muted).textSelection(.enabled)
                            if let approval = row.approval {
                                Label(approval, systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(Palette.completed)
                            }
                            Label(row.problem ?? row.detail,
                                  systemImage: row.problem == nil ? "doc" : "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(row.problem == nil ? Palette.muted : Palette.task)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(Palette.soft, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("export-review-item-" + row.id)
                    }
                    Text(includedDetails).font(.caption).foregroundStyle(Palette.muted)
                    DisclosureGroup("Brief and included details") {
                        Text(verbatim: brief).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.accessibilityIdentifier("export-review-brief")
                }.padding(.trailing, 4)
            }
            if !ready {
                Text("Resolve the unavailable copies, then reopen this review.")
                    .font(.callout).foregroundStyle(Palette.task)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Palette.task) }
            HStack {
                Button(copied ? "Brief copied" : "Copy brief") {
                    do { try copy(brief); copied = true; error = nil }
                    catch { self.error = error.localizedDescription }
                }.accessibilityIdentifier("export-review-copy")
                Spacer()
                Button("Cancel") { finish(false) }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("export-review-cancel")
                Button { finish(true) } label: {
                    ViewThatFits(in: .horizontal) {
                        Text("Export included items").fixedSize()
                        Text("Export").fixedSize()
                    }
                }.keyboardShortcut(.defaultAction)
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(!ready).accessibilityLabel("Export included items")
                    .accessibilityIdentifier("export-review-confirm")
            }.buttonStyle(DaBinActionButtonStyle(compact: true))
        }.padding(18).frame(minWidth: 340, minHeight: 320)
            .background(Palette.surface)
            .accessibilityIdentifier("export-review")
    }
}
