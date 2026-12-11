import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ScratchpadView: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.workspaceZoom) private var zoom
    @ObservedObject var state: AppState
    @ObservedObject var workspace: WorkspaceStore
    var noteContext: WorkspaceScratchpad? = nil
    @Environment(\.daBinAccent) private var accent
    @StateObject private var editor = RichNoteEditorSession()
    @State private var message: String?
    @StateObject private var successPresentation = TransientMessagePresentation<String>()
    @State private var savedCaptureID: UUID?
    @State private var savedDocument: WorkspaceScratchpad?
    @State private var pendingDeletion: WorkspaceScratchpad?
    @State private var drawingPresented = false
    @State private var linkPresented = false
    @State private var link = ""
    @FocusState private var linkFocused: Bool
    @State private var savingCopy = false
    @State private var saveGeneration = UUID()

    private var project: String? {
        if let noteContext { return noteContext.projectName }
        return state.libraryProject
    }
    private var note: WorkspaceScratchpad { workspace.scratchpadNote(project: project) }
    private var text: String { note.text }
    private var pending: Bool { workspace.pendingScratchpadNotes[WorkspaceSnapshot.projectKey(project)] != nil }
    private var hasContent: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(project.map { "\($0) notes" } ?? "Scratchpad", systemImage: "note.text")
                    .font(.system(size: zoom.fontSize(17), weight: .semibold, design: .rounded)).lineLimit(1)
                    .buddyHelp(project.map { "\($0) notes" } ?? "Scratchpad")
                Spacer(minLength: 0)
                Label(pending ? (workspace.error == nil ? "Saving…" : "Not saved") : "Autosaved",
                      systemImage: pending ? "clock" : "checkmark.circle")
                    .font(.system(size: 11)).foregroundStyle(pending ? Palette.task : Palette.muted).fixedSize()
                    .accessibilityLabel(pending ? "Scratchpad has unsaved changes" : "Scratchpad saved locally")
                    .accessibilityIdentifier("workspace-scratchpad-save-status")
            }
            HStack(spacing: 8) {
                Button("Save note", systemImage: "square.and.arrow.down") { saveNote(asTask: false) }
                    .disabled(!hasContent || savingCopy)
                    .accessibilityIdentifier("scratchpad-save-copy")
                    .buddyHelp("Save a visual PDF copy to your captures. The editable note stays here.")
                Button("Make task", systemImage: "checkmark.circle") { saveNote(asTask: true) }
                    .disabled(!hasContent || savingCopy)
                    .accessibilityIdentifier("scratchpad-make-task")
                Spacer(minLength: 0)
                DaBinMenu(.note) {
                    DaBinMenuAction("Export editable note…", systemImage: "square.and.arrow.up") { exportNote() }.disabled(!hasContent)
                    DaBinMenuAction("Find in note", systemImage: "magnifyingglass") { editor.find() }
                    if pending { DaBinMenuAction("Retry save", systemImage: "arrow.clockwise") { flush() } }
                    Divider()
                    DaBinMenuAction("Delete notes…", systemImage: "trash", role: .destructive) { pendingDeletion = note }
                        .disabled(!hasContent).accessibilityIdentifier("scratchpad-delete")
                } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32) }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Note options")
                    .accessibilityIdentifier("note-options")
            }.font(.system(size: 12)).tint(accent)
            formattingToolbar
            RichNoteEditor(note: note, session: editor, onChange: { text, data in
                workspace.stageScratchpad(text: text, richTextRTFD: data, project: project)
                message = nil; successPresentation.dismiss()
            }, onError: { error in
                message = "Couldn’t save this change. " + error.localizedDescription
            }, onEndEditing: { flush() })
                .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(workspaceStyle.usesRoundedSurfaces ? .clear : Palette.line, lineWidth: 0.75))
                .frame(minHeight: 120, maxHeight: .infinity)
            if let message = message ?? successPresentation.visibleMessage {
                Text(message).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Write, paste or drop images and files. Saved on this Mac.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.background)
        .onChange(of: project) { _, _ in
            flush(); saveGeneration = UUID(); savingCopy = false
            savedCaptureID = nil; savedDocument = nil; message = nil
        }
        .onDisappear { flush(); saveGeneration = UUID(); savingCopy = false; successPresentation.dismiss() }
        .sheet(isPresented: $drawingPresented) {
            NoteDrawingView { data in
                do { return editor.insert(try RichNoteDocument.imageAttachment(data: data)) }
                catch { message = error.localizedDescription; return false }
            }
        }
        .alert("Delete these notes?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { document in
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
            Button("Delete notes", role: .destructive) {
                pendingDeletion = nil
                let current = workspace.scratchpadNote(project: document.projectName)
                guard current.text == document.text, current.richTextRTFD == document.richTextRTFD else {
                    state.reportFailure("The notes changed. Review them and choose Delete again."); return
                }
                flush()
                state.requestScratchpadRemoval(document); state.confirmScratchpadRemoval()
                message = nil; savedCaptureID = nil; savedDocument = nil
            }
        } message: { _ in Text("The notes move to Recently Deleted, where you can restore them.") }
    }

    private var linkEditor: some View {
        let destination = ScratchpadLinkDestination.url(for: link)
        let isEmpty = link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Text("Add a link").font(.headline)
            TextField("https://example.com", text: $link)
                .textFieldStyle(.roundedBorder).focused($linkFocused)
                .accessibilityLabel("Link address").accessibilityIdentifier("note-link-address")
                .onSubmit(addLink)
            Text(verbatim: isEmpty || destination != nil
                ? "Use a website address or a mailto: email link."
                : "Enter a complete http:// or https:// address, or mailto:name@example.com.")
                .font(.system(size: 12)).foregroundStyle(isEmpty || destination != nil ? Palette.muted : Palette.task)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("note-link-guidance")
            HStack(spacing: 8) {
                Button("Cancel") { linkPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(DaBinActionButtonStyle(compact: true))
                    .accessibilityIdentifier("note-link-cancel")
                Spacer(minLength: 4)
                Button("Add link", action: addLink)
                    .buttonStyle(DaBinActionButtonStyle(emphasis: .primary, compact: true))
                    .disabled(destination == nil).accessibilityIdentifier("note-link-add")
            }
        }.padding(14).frame(width: 286)
            .onAppear { linkFocused = true }
    }

    private func addLink() {
        guard let url = ScratchpadLinkDestination.url(for: link) else { return }
        if editor.hasSelection { editor.apply([.link: url]) }
        else if !editor.insert(NSAttributedString(string: link.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  attributes: [.link: url])) { return }
        linkPresented = false
    }

    private var formattingToolbar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 2) {
                    DaBinMenu(.formatting) {
                        DaBinMenuAction("Title") { editor.font(style: .title1) }
                        DaBinMenuAction("Heading") { editor.font(style: .title2) }
                        DaBinMenuAction("Body") { editor.font(size: 15) }
                        Divider()
                        ForEach([11, 13, 15, 18, 24, 32], id: \.self) { value in DaBinMenuAction("\(value) pt") { editor.font(size: CGFloat(value)) } }
                        DaBinMenuAction("Fonts…") { editor.focus(); NSFontManager.shared.orderFrontFontPanel(nil) }
                    } label: { Image(systemName: "textformat.size").frame(width: 30, height: 32) }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Text style and font")
                        .accessibilityIdentifier("note-text-style")
                    tool("bold", "Bold", "note-bold") { editor.perform(NSSelectorFromString("toggleBoldface:")) }
                    tool("italic", "Italic", "note-italic") { editor.perform(NSSelectorFromString("toggleItalics:")) }
                    tool("underline", "Underline", "note-underline") { editor.perform(NSSelectorFromString("underline:")) }
                    DaBinMenu(.paragraph) {
                        DaBinMenuAction("Left") { editor.perform(NSSelectorFromString("alignLeft:")) }
                        DaBinMenuAction("Center") { editor.perform(NSSelectorFromString("alignCenter:")) }
                        DaBinMenuAction("Right") { editor.perform(NSSelectorFromString("alignRight:")) }
                        DaBinMenuAction("Justified") { editor.perform(NSSelectorFromString("alignJustified:")) }
                        Divider()
                        DaBinMenuAction("Bullet list") { editor.list("• ") }
                        DaBinMenuAction("Numbered list") { editor.numberedList() }
                        DaBinMenuAction("Checklist") { editor.list("☐ ") }
                        DaBinMenuAction("Indent") { editor.indent(by: 20) }
                        DaBinMenuAction("Outdent") { editor.indent(by: -20) }
                    } label: { Image(systemName: "list.bullet").frame(width: 30, height: 32) }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Paragraphs and lists")
                        .accessibilityIdentifier("note-paragraphs")
                    DaBinMenu(.color) {
                        ForEach(["Default", "Red", "Orange", "Green", "Blue", "Purple"], id: \.self) { name in
                            DaBinMenuAction(name) { editor.apply([.foregroundColor: Self.ink(name)]) }
                        }
                        Divider()
                        DaBinMenuAction("Highlight") { editor.apply([.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35)]) }
                        DaBinMenuAction("Remove highlight") { editor.apply([.backgroundColor: NSColor.clear]) }
                        DaBinMenuAction("Strikethrough") { editor.apply([.strikethroughStyle: NSUnderlineStyle.single.rawValue]) }
                    } label: { Image(systemName: "paintpalette").frame(width: 30, height: 32) }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Text color and highlight")
                    tool("link", "Add link", "note-link") { link = ""; linkPresented = true }
                        .daBinPopover(isPresented: $linkPresented) { linkEditor }
                    tool("photo.badge.plus", "Add images or files", "note-add-attachment") { editor.attachFiles() }
                    tool("pencil.tip.crop.circle", "Draw", "note-draw") { drawingPresented = true }
                }
            }
            // Keep recovery actions visible even when formatting tools need
            // horizontal scrolling in a narrow project panel.
            Divider().frame(height: 18)
            HStack(spacing: 2) {
                tool("arrow.uturn.backward", "Undo", "note-undo") { editor.undo() }
                tool("arrow.uturn.forward", "Redo", "note-redo") { editor.redo() }
            }.fixedSize()
        }
        .padding(.horizontal, 4).background(workspaceStyle.usesRoundedSurfaces ? Color.clear : Palette.soft, in: RoundedRectangle(cornerRadius: 8))
        // Give the toolbar its own accessibility node so its identifier does
        // not replace the individual actions outside the scroll view.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-formatting-toolbar")
    }

    private func tool(_ symbol: String, _ title: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 30, height: 32) }
            .buttonStyle(.plain).accessibilityLabel(title).accessibilityIdentifier(id).buddyHelp(title)
    }
    private static func ink(_ name: String) -> NSColor {
        switch name { case "Red": return .systemRed; case "Orange": return .systemOrange; case "Green": return .systemGreen
        case "Blue": return .systemBlue; case "Purple": return .systemPurple; default: return .textColor }
    }
    private func flush() {
        do { try workspace.flushPendingScratchpads(); state.persistDrafts() }
        catch { message = "Not saved. " + error.localizedDescription; state.persistDrafts() }
    }
    private func exportNote() {
        flush()
        let document = note
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(project ?? "DaBin") Notes.rtfd"
        panel.allowedContentTypes = [.rtfd]; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let attributed = try document.richTextRTFD.map(RichNoteDocument.read)
                ?? RichNoteDocument.decode(nil, fallback: document.text)
            let wrapper = try attributed.fileWrapper(from: NSRange(location: 0, length: attributed.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        } catch { message = error.localizedDescription }
    }
    private func saveNote(asTask: Bool) {
        guard !savingCopy else { return }
        flush()
        let document = note
        let generation = saveGeneration
        savingCopy = true
        Task { @MainActor in
            defer { if saveGeneration == generation { savingCopy = false } }
            do {
                let capture: Capture
                if let savedDocument, savedDocument.projectName == document.projectName,
                   savedDocument.text == document.text, savedDocument.richTextRTFD == document.richTextRTFD,
                   let id = savedCaptureID, let existing = state.store.captures.first(where: { $0.id == id }) {
                    capture = existing
                } else if document.richTextRTFD != nil {
                    let pdf = try RichNoteDocument.pdf(document)
                    capture = try await state.store.importData(pdf, filename: "\(document.projectName ?? "DaBin") Notes.pdf", projectName: document.projectName)
                    state.didCapture([capture])
                } else {
                    capture = try state.store.createNote(text: document.text, projectName: document.projectName)
                    state.didCapture([capture])
                }
                let current = saveGeneration == generation
                if current { savedCaptureID = capture.id; savedDocument = document }
                if asTask {
                    if capture.isTask { if current { state.openCapture(capture.id, focus: "task") } }
                    else { state.convertToTask(capture, openDetails: current) }
                } else if current {
                    message = nil; successPresentation.present("Saved a copy. Your editable note is still here.")
                    workspace.selectedCaptureID = capture.id
                }
            } catch {
                if saveGeneration == generation { message = "Couldn’t save this note. " + error.localizedDescription }
                else { state.reportFailure(error.localizedDescription) }
            }
        }
    }
}


/// A note link needs a real destination, not just a URL scheme. Validation is
/// local and never opens a website or checks whether an address exists.
enum ScratchpadLinkDestination {
    static func url(for value: String) -> URL? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let host = components.host, !host.isEmpty,
                  host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        case "mailto":
            let parts = components.path.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        default: return nil
        }
        return components.url
    }
}
